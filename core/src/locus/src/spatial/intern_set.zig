//! What a construction knows together, decided together (docs/architecture.md §5.1): the
//! interner's set calls (`Interner.lineSet`, `Interner.planeSet`). The interner asked one
//! record at a time keeps the first that is the same, by a relation that is one-sided over
//! an extent (a kept line must hold the new piece's ends, a kept plane the new face's
//! corners, never the other way), so which is asked first decides whether two are one, and
//! the constructions ask in the order of loops a mirror reverses: a notch's two edges on
//! one line, one end lifted half the zone, were one record in place (the far edge's line
//! kept, holding the near edge's ends) and two mirrored in x (the near edge's tilted line
//! kept, the far edge's ends 1.5 zones off it); extruded, 19 lines and 8 planes in place and
//! 21 and 9 mirrored (2026-12-09).
//!
//! One rule for lines and planes (`Set`). Two items are linked when either's own record
//! holds the other (`canonical.holdsPiece` for a straight piece: parallel within the angle,
//! both ends within the zone; `holdsFace` for a planar face: parallel within the angle,
//! every corner within the zone), the links joined into groups, each decided once with
//! every member held, as OCCT's `BOPTools_AlgoTools::MakeVertex` makes one vertex of a
//! connected group and the hull's face asks for its plane once with all its corners: of
//! the members' own records that hold the whole group, the one nearest it (the least
//! largest distance, as a run's line is chosen, `simplify.hold`); where two or more are as
//! near to the rounding at the largest coordinate the tolerance takes
//! (`canonical.tieToRounding`) and are one record to that rounding over the group (every
//! exactly collinear or coplanar group), the least member's, the group in one place
//! whichever it takes (as `simplify.hold` takes the least record); where they are two
//! records, a tie no measure breaks, the one record the tie names whatever the order: for
//! lines the line through the group's two farthest ends (site 32's rule, D28; OCCT's
//! `ShapeUpgrade_UnifySameDomain` `MergeSubSeq`), for planes the middle plane, the tied
//! normals' sum through the corners' centroid (D28's third exception), refused
//! `at_tolerance` where it does not hold the group. A group no
//! member's record holds whole keeps each member's own, alike in every order (OCCT shares a
//! curve or a surface only by construction). A link at the tolerance to rounding between
//! two groups, and a group whose record hangs on a comparison at it, are refused
//! `at_tolerance` (D27): one computation would join them, another not.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const bvh = @import("bvh.zig");
const Vec3 = vec.Vec3;
const Line = curves.Line;
const Plane = surfaces.Plane;
const Frame = geometry.Frame;
const Box3 = geometry.Box3;

/// How far from the least and the greatest of a group's ends along its line, in reaches
/// (the zone and the largest band), its two farthest ends lie: every end lies within a
/// reach of the line, so a pair with an end farther in is shorter than the extremes'
/// (`farthest`).
const EXTREME_REACHES: f64 = 4;
/// How far past the zone the search for an item a record may hold reaches, in the largest
/// bands: one for the comparison's band, one for the search's own rounding.
const SEARCH_BANDS: f64 = 2;

pub const Error = error{
    OutOfMemory,
    /// A link or a group's record at the tolerance to rounding (`Decided.refused` says
    /// what was measured).
    AtTolerance,
};

/// A straight piece from its first end to its second, the two distinct.
pub const Piece = [2]Vec3;

/// A planar face asking for its plane: the plane of `frame` (`z` its unit normal) holding
/// `holds`, its corners (at least one).
pub const Face = struct { frame: Frame, holds: []const Vec3 };

/// A set's records, decided at once (`Set.decide`): one per group decided one, and one
/// per item of every other; each item's, an index into `records`, the records in the order
/// of the items that first take them.
pub fn Decided(comptime Record: type) type {
    return struct {
        records: std.ArrayList(Record) = .empty,
        of: std.ArrayList(u32) = .empty,
        /// What the last `AtTolerance` measured.
        refused: ?canonical.Comparison = null,

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.records.deinit(allocator);
            self.of.deinit(allocator);
            self.* = undefined;
        }
    };
}

/// The lines of `pieces` at `tol`, into `out` (replacing what it held).
pub fn lines(allocator: std.mem.Allocator, tol: Tolerance, pieces: []const Piece, out: *Decided(Line)) Error!void {
    return Set(LineKind).decide(allocator, tol, pieces, out);
}

/// The planes of `faces` at `tol`, into `out` (replacing what it held).
pub fn planes(allocator: std.mem.Allocator, tol: Tolerance, faces: []const Face, out: *Decided(Plane)) Error!void {
    return Set(PlaneKind).decide(allocator, tol, faces, out);
}

/// A record holding an item: its comparisons, and the largest distance of the item's
/// points from it with that distance's band.
const Held = struct {
    tally: canonical.Tally = .{},
    stray: f64 = 0,
    band: f64 = 0,

    fn distance(self: *Held, c: canonical.Comparison) void {
        self.tally.add(c);
        if (c.measured > self.stray) {
            self.stray = c.measured;
            self.band = c.band;
        }
    }
};

/// Straight pieces and their lines.
const LineKind = struct {
    const Item = Piece;
    const Record = Line;

    fn own(item: Item) Record {
        return Line.through(item[0], item[1]).?;
    }

    /// `line` holding `piece` of direction `d` (`canonical.holdsPiece`).
    fn holds(line: Record, piece: Item, d: Vec3, tol: Tolerance, held: *Held) void {
        const scale = canonical.magnitude(&.{ line.o, piece[0], piece[1] });
        const c = canonical.holdsPiece(line, d, piece[0], piece[1], scale, tol);
        held.tally.add(c[0]);
        held.distance(c[1]);
        held.distance(c[2]);
    }

    fn direction(record: Record) Vec3 {
        return record.d;
    }

    fn box(item: Item) Box3 {
        var b = Box3.ofPoint(item[0]);
        b.grow(item[1]);
        return b;
    }

    /// The items whose boxes, grown by `reach`, `line` passes through over the whole set's
    /// box `all`.
    fn near(tree: *const bvh.Bvh, all: Box3, line: Record, reach: f64, out: *std.ArrayList(u32)) void {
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
        tree.querySegment(line.o, line.d, lo - reach, hi + reach, reach, out, collect);
    }

    /// Whether lines `a` and `b` are one line over the group to rounding: `b` through `a`'s
    /// points at the group's two farthest ends (`canonical.tieToRounding`), as
    /// `simplify.sameLine` tells two records one.
    fn same(tol: Tolerance, items: []const Item, members: []const u32, a: Record, b: Record) bool {
        for (farthest(tol, items, members, a.d)) |end| {
            if (!canonical.tieToRounding(tol, canonical.lineOffset(b, a.eval(a.project(end))), 0)) return false;
        }
        return true;
    }

    /// The line a tie names: through the group's two farthest ends (`best` a line holding
    /// every end within a reach).
    fn tie(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, members: []const u32, tied: []const u32, best: Record) Error!Record {
        _ = allocator;
        _ = tied;
        const ends = farthest(tol, items, members, best.d);
        return Line.centred(ends[0], ends[1]).?;
    }

    /// The group's two ends farthest apart, from among those within `EXTREME_REACHES` of
    /// the least and the greatest along `d`, the direction of a line holding every end
    /// within a reach: a pair with an end farther in is shorter than those two by more
    /// than the reach across can add (every end in a strip two reaches wide). A group
    /// spanning less than twice that takes every end on both sides.
    fn farthest(tol: Tolerance, items: []const Item, members: []const u32, d: Vec3) [2]Vec3 {
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (members) |m| for (items[m]) |p| {
            lo = @min(lo, vec.dot(p, d));
            hi = @max(hi, vec.dot(p, d));
        };
        const margin = EXTREME_REACHES * (tol.zone + canonical.largestBand(tol));
        const every = hi - lo <= 2 * margin;
        var best: f64 = -1;
        var ends: [2]Vec3 = undefined;
        for (members) |a| for (items[a]) |p| {
            if (!every and vec.dot(p, d) > lo + margin) continue;
            for (members) |b| for (items[b]) |q| {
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

/// Planar faces and their planes.
const PlaneKind = struct {
    const Item = Face;
    const Record = Plane;

    fn own(item: Item) Record {
        return .{ .frame = item.frame };
    }

    /// `plane` holding the face `item` of normal `n`: parallel within the angle, and every
    /// corner within the zone (`canonical.planeHolds`).
    fn holds(plane: Record, item: Item, n: Vec3, tol: Tolerance, held: *Held) void {
        held.tally.add(canonical.Comparison.angle(1.0 - @abs(vec.dot(plane.frame.z, n)), tol.angle));
        for (item.holds) |p| held.distance(canonical.planeHolds(plane, p, tol));
    }

    fn direction(record: Record) Vec3 {
        return record.frame.z;
    }

    fn box(item: Item) Box3 {
        var b = Box3.empty;
        for (item.holds) |p| b.grow(p);
        return b;
    }

    /// The items whose boxes, grown by `reach`, `plane` passes through.
    fn near(tree: *const bvh.Bvh, all: Box3, plane: Record, reach: f64, out: *std.ArrayList(u32)) void {
        _ = all;
        tree.queryPlane(plane.frame.origin, plane.frame.z, reach, out, collect);
    }

    /// Whether planes `a` and `b` are one plane over the group to rounding: `b` through
    /// `a`'s point under every corner (`canonical.tieToRounding`).
    fn same(tol: Tolerance, items: []const Item, members: []const u32, a: Record, b: Record) bool {
        for (members) |m| for (items[m].holds) |p| {
            const on = vec.addScaled(p, a.frame.z, -a.height(p));
            if (!canonical.tieToRounding(tol, @abs(b.height(on)), 0)) return false;
        };
        return true;
    }

    /// The plane a tie names: the middle plane, the tied planes' normals summed, each turned
    /// the way `best`'s faces (the record faces as its faces ask it, which way a face takes
    /// it is its sense, `Builder.facingPlane`), through the centroid of the group's corners,
    /// each coordinate summed correctly rounded (`predicates.roundedSum`), so neither the
    /// members' order nor a mirror moves it.
    fn tie(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, members: []const u32, tied: []const u32, best: Record) Error!Record {
        _ = tol;
        var sum = vec.ZERO3;
        for (tied) |m| {
            const n = items[m].frame.z;
            sum = vec.add(sum, if (vec.dot(n, best.frame.z) < 0) vec.neg(n) else n);
        }
        const normal = vec.normalized(sum).?;
        var count: usize = 0;
        for (members) |m| count += items[m].holds.len;
        const values = try allocator.alloc(f64, count);
        defer allocator.free(values);
        const partials = try allocator.alloc(f64, count);
        defer allocator.free(partials);
        var centroid: Vec3 = undefined;
        for (0..3) |axis| {
            var k: usize = 0;
            for (members) |m| for (items[m].holds) |p| {
                values[k] = p[axis];
                k += 1;
            };
            centroid[axis] = predicates.roundedSum(values, partials) / @as(f64, @floatFromInt(count));
        }
        return .{ .frame = Frame.fromAxis(centroid, normal) };
    }
};

/// `near`'s visit: each item met, into a list with room for every item.
fn collect(out: *std.ArrayList(u32), item: u32) bool {
    out.appendAssumeCapacity(item);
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

/// Items by their group (`root`, its least item), then by index.
fn byGroup(root: []const u32, a: u32, b: u32) bool {
    if (root[a] != root[b]) return root[a] < root[b];
    return a < b;
}

/// A link at the tolerance to rounding: item `a`'s record holding item `b` only to it.
const AtBand = struct { a: u32, b: u32, at: canonical.Comparison };

/// A member's record as the group's: its verdict over every member, and how far the
/// farthest point lies off it, with that distance's band.
const Candidate = struct { member: u32, verdict: canonical.Verdict, stray: f64, band: f64 };

/// The one rule of a set of items of `Kind` (the module's doc).
fn Set(comptime Kind: type) type {
    return struct {
        const Item = Kind.Item;
        const Record = Kind.Record;
        /// What a group's records come to.
        const Decision = union(enum) { separate, one: Record, refused: canonical.Comparison };

        fn decide(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, out: *Decided(Record)) Error!void {
            out.records.clearRetainingCapacity();
            out.of.clearRetainingCapacity();
            out.refused = null;
            const n = items.len;
            try out.of.resize(allocator, n);
            if (n == 0) return;
            const own = try allocator.alloc(Record, n);
            defer allocator.free(own);
            for (items, own) |item, *r| r.* = Kind.own(item);
            const root = try allocator.alloc(u32, n);
            defer allocator.free(root);
            for (root, 0..) |*r, i| r.* = @intCast(i);
            var at_band: std.ArrayList(AtBand) = .empty;
            defer at_band.deinit(allocator);
            try link(allocator, tol, items, own, root, &at_band);
            for (root, 0..) |*r, i| r.* = componentOf(root, @intCast(i));
            // A link at the tolerance between two groups: whether they are one hangs on it
            for (at_band.items) |x| {
                if (root[x.a] != root[x.b]) return refuse(out, x.at);
            }
            // Each group's members, by its least member (its root), then by index
            const members = try allocator.alloc(u32, n);
            defer allocator.free(members);
            for (members, 0..) |*m, i| m.* = @intCast(i);
            std.mem.sort(u32, members, @as([]const u32, root), byGroup);
            // Each group's record, by its root: one record, or none (each member its own)
            const decided = try allocator.alloc(?Record, n);
            defer allocator.free(decided);
            @memset(decided, null);
            var candidates: std.ArrayList(Candidate) = .empty;
            defer candidates.deinit(allocator);
            var lo: usize = 0;
            while (lo < n) {
                var hi = lo + 1;
                while (hi < n and root[members[hi]] == root[members[lo]]) hi += 1;
                if (hi - lo > 1) {
                    decided[root[members[lo]]] = switch (try decideGroup(allocator, tol, items, own, members[lo..hi], &candidates)) {
                        .separate => null,
                        .one => |record| record,
                        .refused => |at| return refuse(out, at),
                    };
                }
                lo = hi;
            }
            // The records in the order of the items first taking them
            const index_of = try allocator.alloc(u32, n);
            defer allocator.free(index_of);
            @memset(index_of, std.math.maxInt(u32));
            for (0..n) |i| {
                const g = root[i];
                if (decided[g]) |record| {
                    if (index_of[g] == std.math.maxInt(u32)) {
                        index_of[g] = @intCast(out.records.items.len);
                        try out.records.append(allocator, record);
                    }
                    out.of.items[i] = index_of[g];
                } else {
                    out.of.items[i] = @intCast(out.records.items.len);
                    try out.records.append(allocator, own[i]);
                }
            }
        }

        fn refuse(out: *Decided(Record), at: canonical.Comparison) Error {
            out.refused = at;
            return error.AtTolerance;
        }

        /// `record` holding the item `m` of the set.
        fn holding(tol: Tolerance, items: []const Item, own: []const Record, record: Record, m: u32, held: *Held) void {
            Kind.holds(record, items[m], Kind.direction(own[m]), tol, held);
        }

        /// Joins every two items one of whose records holds the other (`root`, union-find,
        /// the lesser root standing for both), and lists the holdings at the tolerance to
        /// rounding. Each item's record is asked of the items whose boxes, grown by the
        /// search's reach, it passes through: an item it holds has such a box.
        fn link(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, own: []const Record, root: []u32, at_band: *std.ArrayList(AtBand)) Error!void {
            const n = items.len;
            const reach = tol.zone + SEARCH_BANDS * canonical.largestBand(tol);
            const boxes = try allocator.alloc(Box3, n);
            defer allocator.free(boxes);
            var all = Box3.empty;
            for (items, boxes) |item, *b| {
                b.* = Kind.box(item);
                all = all.merge(b.*);
            }
            var tree = try bvh.Bvh.build(allocator, boxes);
            defer tree.deinit(allocator);
            var near: std.ArrayList(u32) = .empty;
            defer near.deinit(allocator);
            try near.ensureTotalCapacity(allocator, n);
            for (own, 0..) |record, i| {
                near.clearRetainingCapacity();
                Kind.near(&tree, all, record, reach, &near);
                std.mem.sort(u32, near.items, {}, std.sort.asc(u32));
                for (near.items) |j| {
                    if (j == i) continue;
                    var held: Held = .{};
                    holding(tol, items, own, record, j, &held);
                    switch (held.tally.verdict()) {
                        .same => unite(root, @intCast(i), j),
                        .apart => {},
                        .at_tolerance => |c| try at_band.append(allocator, .{ .a = @intCast(i), .b = j, .at = c }),
                    }
                }
            }
        }

        /// `record` as the group's, its verdict over every member (`member` the one it is
        /// measured as).
        fn measure(tol: Tolerance, items: []const Item, own: []const Record, members: []const u32, member: u32, record: Record) Candidate {
            var held: Held = .{};
            for (members) |m| holding(tol, items, own, record, m, &held);
            return .{ .member = member, .verdict = held.tally.verdict(), .stray = held.stray, .band = held.band };
        }

        /// The group's one record; separate where no member's record holds the whole group
        /// (each member keeps its own); refused where the choice hangs on a comparison at
        /// the tolerance to rounding, or the record a tie names does not hold the group.
        fn decideGroup(allocator: std.mem.Allocator, tol: Tolerance, items: []const Item, own: []const Record, members: []const u32, candidates: *std.ArrayList(Candidate)) Error!Decision {
            candidates.clearRetainingCapacity();
            for (members) |c| try candidates.append(allocator, measure(tol, items, own, members, c, own[c]));
            // The nearest of the members' records holding the group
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
            // A record holding the group only to rounding that may lie as near: which
            // record the group takes hangs on that rounding
            for (candidates.items) |c| switch (c.verdict) {
                .at_tolerance => |at| if (c.stray - c.band <= best.stray or canonical.tieToRounding(tol, c.stray, best.stray)) return .{ .refused = at },
                else => {},
            };
            // The members whose records tie with the nearest
            var tied: std.ArrayList(u32) = .empty;
            defer tied.deinit(allocator);
            var other: ?Candidate = null;
            for (candidates.items) |c| {
                if (c.verdict != .same or !canonical.tieToRounding(tol, c.stray, best.stray)) continue;
                try tied.append(allocator, c.member);
                if (c.member != best.member and other == null) other = c;
            }
            const second = other orelse return .{ .one = own[best.member] };
            // Records one to rounding put the group in one place whichever it takes: no tie
            // of two, the least member's (as `simplify.hold` takes the least record)
            for (tied.items) |m| {
                if (!Kind.same(tol, items, members, own[best.member], own[m])) break;
            } else return .{ .one = own[tied.items[0]] };
            // A tie no measure breaks: the record it names, which must hold the group as a
            // member's does
            const named = try Kind.tie(allocator, tol, items, members, tied.items, own[best.member]);
            const held = measure(tol, items, own, members, best.member, named);
            return switch (held.verdict) {
                .same => .{ .one = named },
                .at_tolerance => |at| .{ .refused = at },
                .apart => .{ .refused = canonical.Comparison.distance(second.stray, best.stray, @max(second.stray, best.stray)) },
            };
        }
    };
}
