//! Straight pieces whose lines may be one, decided as a set (docs/architecture.md §5.1): a
//! sheet's edges. The interner shares a line one piece at a time, the first kept, by a
//! relation that is one-sided (the kept line must hold the new piece's ends, never the new
//! line the kept piece's), so which of two pieces is asked first decides whether they are
//! one line, and the overlay's order, which a mirror changes, asked: a notch's two edges
//! on one line, one end lifted half the zone, were one record in place (the far edge's line
//! kept, holding the near edge's ends) and two mirrored (the near edge's tilted line kept,
//! the far edge's ends 1.5 zones off it), and lifted the zone, refused in place and made
//! mirrored (2026-12-09).
//!
//! Here two pieces are linked when either's own line holds the other
//! (`canonical.holdsPiece`: parallel within the angle, both ends within the zone), the
//! links joined into groups, each decided once with every member's ends held, as OCCT's
//! `BOPTools_AlgoTools::MakeVertex` makes one vertex of a connected group and the hull's
//! face asks for its plane once with all its corners: of the members' lines that hold the
//! whole group, the one nearest its ends (the least largest offset, as a run's line is
//! chosen, `simplify.hold`); where two or more are as near to the rounding at the largest
//! coordinate the tolerance takes (`canonical.tieToRounding`; every exactly collinear
//! group), the line through the group's two farthest ends (site 32's rule, D28; OCCT's
//! `ShapeUpgrade_UnifySameDomain` `MergeSubSeq`), refused `at_tolerance` where it does not
//! hold them. A group no member's line holds whole keeps each member's own line, alike in
//! every order (OCCT shares a curve between edges only by construction). A link at the
//! tolerance to rounding between two groups, and a group whose line hangs on a comparison
//! at it, are refused `at_tolerance` (D27): one computation would join them, another not.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const bvh = @import("bvh.zig");
const Vec3 = vec.Vec3;
const Line = curves.Line;
const Box3 = geometry.Box3;

/// How far from the least and the greatest of a group's ends along its line, in reaches
/// (the zone and the largest band), its two farthest ends lie: every end lies within a
/// reach of the line, so a pair with an end farther in is shorter than the extremes'
/// (`farthest`).
const EXTREME_REACHES: f64 = 4;

pub const Error = error{
    OutOfMemory,
    /// A link or a group's line at the tolerance to rounding (`Lines.refused` says what was
    /// measured).
    AtTolerance,
};

/// A piece from its first end to its second, the two distinct.
pub const Piece = [2]Vec3;

/// The lines of a set of pieces, decided at once (`decide`).
pub const Lines = struct {
    /// One line per group decided one, and one per piece of every other.
    lines: std.ArrayList(Line) = .empty,
    /// Each piece's line, an index into `lines`; lines in the order of the pieces that
    /// first take them.
    of: std.ArrayList(u32) = .empty,
    /// What the last `AtTolerance` measured.
    refused: ?canonical.Comparison = null,

    pub fn deinit(self: *Lines, allocator: std.mem.Allocator) void {
        self.lines.deinit(allocator);
        self.of.deinit(allocator);
        self.* = undefined;
    }

    /// The lines of `pieces` at `tol`, replacing any decided before.
    pub fn decide(self: *Lines, allocator: std.mem.Allocator, tol: Tolerance, pieces: []const Piece) Error!void {
        self.lines.clearRetainingCapacity();
        self.of.clearRetainingCapacity();
        self.refused = null;
        const n = pieces.len;
        try self.of.resize(allocator, n);
        if (n == 0) return;
        const own = try allocator.alloc(Line, n);
        defer allocator.free(own);
        for (pieces, own) |p, *l| l.* = Line.through(p[0], p[1]).?;
        const root = try allocator.alloc(u32, n);
        defer allocator.free(root);
        for (root, 0..) |*r, i| r.* = @intCast(i);
        var at_band: std.ArrayList(AtBand) = .empty;
        defer at_band.deinit(allocator);
        try link(allocator, tol, pieces, own, root, &at_band);
        for (root, 0..) |*r, i| r.* = componentOf(root, @intCast(i));
        // A link at the tolerance between two groups: whether they are one hangs on it
        for (at_band.items) |x| {
            if (root[x.a] != root[x.b]) return self.refuse(x.at);
        }
        // Each group's members, by its least member (its root), then by index
        const members = try allocator.alloc(u32, n);
        defer allocator.free(members);
        for (members, 0..) |*m, i| m.* = @intCast(i);
        std.mem.sort(u32, members, @as([]const u32, root), byGroup);
        // Each group's line, by its root: one line, or none (each member its own)
        const decided = try allocator.alloc(?Line, n);
        defer allocator.free(decided);
        @memset(decided, null);
        var candidates: std.ArrayList(Candidate) = .empty;
        defer candidates.deinit(allocator);
        var lo: usize = 0;
        while (lo < n) {
            var hi = lo + 1;
            while (hi < n and root[members[hi]] == root[members[lo]]) hi += 1;
            if (hi - lo > 1) {
                const group: Group = .{ .members = members[lo..hi], .pieces = pieces, .own = own, .tol = tol };
                decided[root[members[lo]]] = switch (try group.decide(allocator, &candidates)) {
                    .separate => null,
                    .one => |line| line,
                    .refused => |at| return self.refuse(at),
                };
            }
            lo = hi;
        }
        // The lines in the order of the pieces first taking them
        const index_of = try allocator.alloc(u32, n);
        defer allocator.free(index_of);
        @memset(index_of, std.math.maxInt(u32));
        for (0..n) |i| {
            const g = root[i];
            if (decided[g]) |line| {
                if (index_of[g] == std.math.maxInt(u32)) {
                    index_of[g] = @intCast(self.lines.items.len);
                    try self.lines.append(allocator, line);
                }
                self.of.items[i] = index_of[g];
            } else {
                self.of.items[i] = @intCast(self.lines.items.len);
                try self.lines.append(allocator, own[i]);
            }
        }
    }

    fn refuse(self: *Lines, at: canonical.Comparison) Error {
        self.refused = at;
        return error.AtTolerance;
    }
};

/// A link at the tolerance to rounding: piece `a`'s line holding piece `b` only to it.
const AtBand = struct { a: u32, b: u32, at: canonical.Comparison };

/// `line` holding piece `piece` of direction `d` (`canonical.holdsPiece`), at the size of
/// their coordinates.
fn holds(line: Line, piece: Piece, d: Vec3, tol: Tolerance) [3]canonical.Comparison {
    return canonical.holdsPiece(line, d, piece[0], piece[1], canonical.magnitude(&.{ line.o, piece[0], piece[1] }), tol);
}

/// Joins every two pieces one of whose lines holds the other (`root`, union-find, the
/// lesser root standing for both), and lists the holdings at the tolerance to rounding.
/// Each piece's line is asked of the pieces whose boxes, grown by the zone and the largest
/// band, it passes through over the whole set's box: a piece within that of the line has
/// such a box.
fn link(allocator: std.mem.Allocator, tol: Tolerance, pieces: []const Piece, own: []const Line, root: []u32, at_band: *std.ArrayList(AtBand)) Error!void {
    const n = pieces.len;
    const reach = tol.zone + canonical.largestBand(tol);
    const boxes = try allocator.alloc(Box3, n);
    defer allocator.free(boxes);
    var all = Box3.empty;
    for (pieces, boxes) |p, *box| {
        box.* = Box3.ofPoint(p[0]);
        box.grow(p[1]);
        all = all.merge(box.*);
    }
    var tree = try bvh.Bvh.build(allocator, boxes);
    defer tree.deinit(allocator);
    var near: std.ArrayList(u32) = .empty;
    defer near.deinit(allocator);
    try near.ensureTotalCapacity(allocator, n);
    for (own, 0..) |line, i| {
        // The line's parameters over the set's box: the least and greatest of its corners'
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (0..8) |k| {
            const corner: Vec3 = .{
                if (k & 1 == 0) all.min[0] else all.max[0],
                if (k & 2 == 0) all.min[1] else all.max[1],
                if (k & 4 == 0) all.min[2] else all.max[2],
            };
            const t = line.project(corner);
            lo = @min(lo, t);
            hi = @max(hi, t);
        }
        near.clearRetainingCapacity();
        tree.querySegment(line.o, line.d, lo - reach, hi + reach, reach, &near, collect);
        std.mem.sort(u32, near.items, {}, std.sort.asc(u32));
        for (near.items) |j| {
            if (j == i) continue;
            switch (canonical.verdict(&holds(line, pieces[j], own[j].d, tol))) {
                .same => unite(root, @intCast(i), j),
                .apart => {},
                .at_tolerance => |c| try at_band.append(allocator, .{ .a = @intCast(i), .b = j, .at = c }),
            }
        }
    }
}

/// `link`'s visit: each piece met, into a list with room for every piece.
fn collect(near: *std.ArrayList(u32), item: u32) bool {
    near.appendAssumeCapacity(item);
    return true;
}

fn componentOf(root: []u32, k: u32) u32 {
    var r = k;
    while (root[r] != r) r = root[r];
    return r;
}

/// Joins the groups of `a` and `b`, the lesser root standing for both.
fn unite(root: []u32, a: u32, b: u32) void {
    const ra = componentOf(root, a);
    const rb = componentOf(root, b);
    if (ra != rb) root[@max(ra, rb)] = @min(ra, rb);
}

/// Pieces by their group (`root`, its least piece), then by index.
fn byGroup(root: []const u32, a: u32, b: u32) bool {
    if (root[a] != root[b]) return root[a] < root[b];
    return a < b;
}

/// A member's line as the group's (`Group.line`): its verdict over every member, how far
/// the farthest end lies off it, and that distance's band.
const Candidate = struct { member: u32, verdict: canonical.Verdict, stray: f64, band: f64 };

/// What a group's lines come to (`Group.decide`).
const Decision = union(enum) { separate, one: Line, refused: canonical.Comparison };

/// Pieces joined by their lines (`link`), decided at once.
const Group = struct {
    members: []const u32,
    pieces: []const Piece,
    own: []const Line,
    tol: Tolerance,

    /// The group's one line; separate where no member's line holds the whole group (each
    /// member keeps its own); refused where the choice hangs on a comparison at the
    /// tolerance to rounding, or the line through the farthest ends a tie names does not
    /// hold the group.
    fn decide(self: Group, allocator: std.mem.Allocator, candidates: *std.ArrayList(Candidate)) Error!Decision {
        candidates.clearRetainingCapacity();
        for (self.members) |c| try candidates.append(allocator, self.measure(c, self.own[c]));
        // The nearest of the members' lines holding the group
        var nearest: ?Candidate = null;
        for (candidates.items) |c| {
            if (c.verdict == .same and (nearest == null or c.stray < nearest.?.stray)) nearest = c;
        }
        const best = nearest orelse {
            for (candidates.items) |c| switch (c.verdict) {
                .at_tolerance => |at| return .{ .refused = at },
                else => {},
            };
            return .separate;
        };
        // A line holding the group only to rounding that may lie as near: which line the
        // group takes hangs on that rounding
        for (candidates.items) |c| switch (c.verdict) {
            .at_tolerance => |at| if (c.stray - c.band <= best.stray or canonical.tieToRounding(self.tol, c.stray, best.stray)) return .{ .refused = at },
            else => {},
        };
        const other = for (candidates.items) |c| {
            if (c.member != best.member and c.verdict == .same and canonical.tieToRounding(self.tol, c.stray, best.stray)) break c;
        } else return .{ .one = self.own[best.member] };
        // A tie no measure breaks: the line through the group's two farthest ends, which
        // must hold it as a member's line does
        const ends = self.farthest(self.own[best.member].d);
        const through = Line.centred(ends[0], ends[1]).?;
        return switch (self.measure(best.member, through).verdict) {
            .same => .{ .one = through },
            .at_tolerance => |at| .{ .refused = at },
            .apart => .{ .refused = canonical.Comparison.distance(other.stray, best.stray, canonical.magnitude(&.{ ends[0], ends[1] })) },
        };
    }

    /// `l` as the group's line, its verdict over every member (`member` the one it is
    /// measured as, for the record).
    fn measure(self: Group, member: u32, l: Line) Candidate {
        var tally: canonical.Tally = .{};
        var stray: f64 = 0;
        var band: f64 = 0;
        for (self.members) |m| {
            const held = holds(l, self.pieces[m], self.own[m].d, self.tol);
            for (held) |c| tally.add(c);
            for (held[1..]) |c| if (c.measured > stray) {
                stray = c.measured;
                band = c.band;
            };
        }
        return .{ .member = member, .verdict = tally.verdict(), .stray = stray, .band = band };
    }

    /// The group's two ends farthest apart, from among those within `EXTREME_REACHES` of
    /// the least and the greatest along `d`, the direction of a line holding every end
    /// within a reach: a pair with an end farther in is shorter than those two by more
    /// than the reach across can add (every end in a strip two reaches wide). A group
    /// spanning less than twice that takes every end on both sides.
    fn farthest(self: Group, d: Vec3) [2]Vec3 {
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (self.members) |m| for (self.pieces[m]) |p| {
            lo = @min(lo, vec.dot(p, d));
            hi = @max(hi, vec.dot(p, d));
        };
        const margin = EXTREME_REACHES * (self.tol.zone + canonical.largestBand(self.tol));
        const every = hi - lo <= 2 * margin;
        var best: f64 = -1;
        var ends: [2]Vec3 = undefined;
        for (self.members) |a| for (self.pieces[a]) |p| {
            if (!every and vec.dot(p, d) > lo + margin) continue;
            for (self.members) |b| for (self.pieces[b]) |q| {
                if (!every and vec.dot(q, d) < hi - margin) continue;
                const length = vec.distance(p, q);
                if (length > best) {
                    best = length;
                    ends = .{ p, q };
                }
            };
        };
        return ends;
    }
};
