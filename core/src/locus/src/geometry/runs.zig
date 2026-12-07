//! The fewest runs a chain of pieces joins into: the boolean's chains of line edges
//! (`boolean/simplify.zig`, §7.4 step 7), written for any chain the caller can ask of
//! (audit W's DRY: a sketch's boundary cycles are the same decision, W1), D28's one
//! decision in one place. The caller says whether a line holds a run of its pieces
//! (`Hold`); the rest is decided here, exactly, by a
//! dynamic programme over the chain's vertices: the least count of runs to each vertex, a
//! run ending there from any vertex before it that a line holds it to; of ways as few, the
//! one whose runs stray least from their lines in all. Geometry alone decides how many
//! pieces the chain keeps and which vertices stay, never the order the vertices are
//! numbered in, where the chain starts, nor where it is placed:
//!
//! - A greedy walk (a run grown a piece at a time from the chain's first vertex, or
//!   Douglas–Peucker's split at the vertex farthest from the chord) decides by the order it
//!   meets the pieces, and holding is not hereditary (a run of four pieces can be one line
//!   while its first three are not): finds cd, cm, dj and fn in 3D; audit W's W1 and W4
//!   in the plane (a side's pieces merged from the cycle's first half-edge kept a vertex
//!   more started at one vertex, or mirrored, or its hull turned a quarter).
//! - A run held only to rounding (`at_tolerance`) is refused when the count depends on it,
//!   counted either way; else the count without it is taken. Two ways as few and as near
//!   their lines to rounding leave the vertices kept to the rounding: refused too.
//! - A closed chain with no vertex to start from (`decideClosed`) is decided over every
//!   start a run can cover: every way round it has a run through its vertex 0 or a vertex
//!   there, so the ends of the runs through vertex 0 are every start a best way can have.
//!   Not from its least vertex in coordinates, which a turn of the frame moves (W4).
//!
//! OCCT's `ShapeUpgrade_UnifySameDomain` merges only edges of one curve (`MergeSubSeq`), so
//! it has no order to decide; this is the order-free equivalent at a tolerance.

const std = @import("std");
const canonical = @import("canonical.zig");
const Comparison = canonical.Comparison;

/// How far the points a run's line holds lie off it, summed over the runs a way along a
/// chain takes, and the rounding of that sum (each measure's D27 band added).
pub const Stray = struct {
    sum: f64 = 0,
    band: f64 = 0,

    pub fn plus(self: Stray, other: Stray) Stray {
        return .{ .sum = self.sum + other.sum, .band = self.band + other.band };
    }

    pub fn add(self: *Stray, c: Comparison) void {
        self.sum += c.measured;
        self.band += c.band;
    }

    /// The two sums compared, as one at the other to rounding (a tie of two ways).
    pub fn against(self: Stray, other: Stray) Comparison {
        return .{ .measured = other.sum, .limit = self.sum, .band = self.band + other.band };
    }

    fn tiedWith(self: Stray, other: Stray) bool {
        const c = self.against(other);
        return @abs(c.measured - c.limit) <= c.band;
    }
};

/// Whether a line holds the pieces from vertex `lo` to `hi` of a chain: held on a line
/// (`Line`, the caller's), apart, or at the tolerance to rounding. `apart_beyond`: apart,
/// and so is every run that contains this one (the caller knows a bound no longer run
/// can meet), so the programme looks no farther back.
pub fn Hold(comptime Line: type) type {
    return union(enum) { held: Held(Line), apart, apart_beyond, at_tolerance: Comparison };
}

/// A run held: the line it is joined on, and how far the points that line holds stray
/// from it.
pub fn Held(comptime Line: type) type {
    return struct { line: Line, stray: Stray = .{} };
}

/// Vertices `lo` to `hi` of a chain become one piece on `line`.
pub fn Run(comptime Line: type) type {
    return struct { lo: usize, hi: usize, line: Line };
}

/// Why a chain's runs are refused: the count hangs on a run held only to rounding, or two
/// ways as few lie as near their lines to rounding. `piece` is a piece of the run or way
/// in question, in the caller's numbering.
pub const Refusal = struct { reason: enum { count_at_rounding, tied }, comparison: Comparison, piece: usize };

/// The runs of an open chain of `n` pieces, vertices 0 to `n`, into `runs` (a piece left
/// alone is no run); `ctx.holdRun(lo, hi)` says whether a line holds vertices `lo` to `hi`.
/// Null, or why it is refused.
pub fn decide(comptime Line: type, allocator: std.mem.Allocator, n: usize, ctx: anytype, runs: *std.ArrayList(Run(Line))) !?Refusal {
    if (n < 2) return null;
    var best = try programme(Line, allocator, ctx, 0, n, true);
    defer best.deinit(allocator);
    if (best.refusal()) |r| return r;
    try runs.appendSlice(allocator, best.runs.items);
    return null;
}

/// The runs of a closed chain of `n` pieces, its vertices numbered round it from 0 (vertex
/// `k + n` is vertex `k`), into `runs`, each from a vertex `lo` below `n` to `hi` below
/// `2n`; never the whole chain, which would be a closed piece (D7). `ctx.holdRun(lo, hi)` is
/// asked for `hi` below `2n` and fewer than `n` pieces. Null, or why it is refused.
pub fn decideClosed(comptime Line: type, allocator: std.mem.Allocator, n: usize, ctx: anytype, runs: *std.ArrayList(Run(Line))) !?Refusal {
    if (n < 3) return null;
    // The starts a best way can have: vertex 0 (a way with a vertex there), and the ends of
    // every run through it that a line holds, to rounding too
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(allocator);
    try starts.append(allocator, 0);
    reach: for (n + 1..2 * n - 1) |hi| {
        var lo = n;
        while (lo > hi + 1 - n) {
            lo -= 1;
            switch (try ctx.holdRun(lo, hi)) {
                .held, .at_tolerance => {
                    try starts.append(allocator, lo);
                    try starts.append(allocator, hi - n);
                },
                .apart => {},
                .apart_beyond => if (lo == n - 1) break :reach else break,
            }
        }
    }
    std.mem.sort(usize, starts.items, {}, std.sort.asc(usize));
    var count: usize = 0;
    for (starts.items) |s| {
        if (count > 0 and starts.items[count - 1] == s) continue;
        starts.items[count] = s;
        count += 1;
    }
    const distinct = starts.items[0..count];
    // The best way from each start, the best of those, and the least count to rounding
    var ways = try allocator.alloc(Way(Line), distinct.len);
    var made: usize = 0;
    defer {
        for (ways[0..made]) |*w| w.deinit(allocator);
        allocator.free(ways);
    }
    for (distinct, 0..) |s, k| {
        ways[k] = try programme(Line, allocator, ctx, s, n, false);
        made += 1;
    }
    var best: usize = 0;
    var with: usize = 0;
    for (ways, 0..) |w, k| {
        if (w.count < ways[best].count or (w.count == ways[best].count and w.stray.sum < ways[best].stray.sum)) best = k;
        if (w.with < ways[with].with) with = k;
    }
    const b = &ways[best];
    if (ways[with].with != b.count) return .{ .reason = .count_at_rounding, .comparison = ways[with].rounding.?.comparison, .piece = ways[with].rounding.?.piece % n };
    if (b.tied) |t| return .{ .reason = .tied, .comparison = t.comparison, .piece = t.piece % n };
    // Another way as few, as near its lines to rounding, that keeps other vertices
    const kept = try allocator.alloc(bool, 2 * n);
    defer allocator.free(kept);
    keptVertices(Line, b, n, kept[0..n]);
    for (ways, 0..) |*w, k| {
        if (k == best or w.count != b.count or !b.stray.tiedWith(w.stray)) continue;
        keptVertices(Line, w, n, kept[n..]);
        if (!std.mem.eql(bool, kept[0..n], kept[n..])) return .{ .reason = .tied, .comparison = b.stray.against(w.stray), .piece = distinct[k] % n };
    }
    try runs.appendSlice(allocator, b.runs.items);
    return null;
}

/// The vertices of a closed chain of `n` pieces way `w` keeps, round from vertex 0.
fn keptVertices(comptime Line: type, w: *const Way(Line), n: usize, out: []bool) void {
    @memset(out, true);
    for (w.runs.items) |r| {
        for (r.lo + 1..r.hi) |k| out[k % n] = false;
    }
}

/// The best way along a chain from a start: its count of pieces, the least count were the
/// runs held to rounding taken too, how far its runs stray, and its runs; a tie with
/// another way as few along the way, and the first run held to rounding met.
fn Way(comptime Line: type) type {
    return struct {
        count: usize,
        with: usize,
        stray: Stray,
        tied: ?Mark,
        rounding: ?Mark,
        runs: std.ArrayList(Run(Line)),

        fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            self.runs.deinit(allocator);
        }

        fn refusal(self: *const @This()) ?Refusal {
            if (self.with != self.count) return .{ .reason = .count_at_rounding, .comparison = self.rounding.?.comparison, .piece = self.rounding.?.piece };
            if (self.tied) |t| return .{ .reason = .tied, .comparison = t.comparison, .piece = t.piece };
            return null;
        }
    };
}

/// A comparison at rounding, and a piece of the run or way it is of.
const Mark = struct { comparison: Comparison, piece: usize };

/// A way to a vertex (`programme`): from vertex `from`, the count of pieces to it, the line
/// its last run is joined on (null: the last piece kept alone) and how far its runs stray.
fn Step(comptime Line: type) type {
    return struct { from: usize, count: usize, line: ?Line, stray: Stray };
}

/// The dynamic programme over the `n` pieces from vertex `base`: the least count of
/// pieces to each vertex, without the runs held to rounding and with them; the vertex
/// each least way (without) comes from, and its line; how far the chosen runs to it stray
/// in all, and whether another way there as few strays as far to rounding. `whole`: a run
/// of all `n` pieces may be taken (not round a closed chain).
fn programme(comptime Line: type, allocator: std.mem.Allocator, ctx: anytype, base: usize, n: usize, whole: bool) !Way(Line) {
    const least = try allocator.alloc(usize, 2 * (n + 1));
    defer allocator.free(least);
    const without = least[0 .. n + 1];
    const with = least[n + 1 ..];
    const from = try allocator.alloc(usize, n + 1);
    defer allocator.free(from);
    const line = try allocator.alloc(?Line, n + 1);
    defer allocator.free(line);
    const stray = try allocator.alloc(Stray, n + 1);
    defer allocator.free(stray);
    const tied = try allocator.alloc(?Mark, n + 1);
    defer allocator.free(tied);
    const holds = try allocator.alloc(Hold(Line), n + 1);
    defer allocator.free(holds);
    var steps: std.ArrayList(Step(Line)) = .empty;
    defer steps.deinit(allocator);
    without[0] = 0;
    with[0] = 0;
    stray[0] = .{};
    tied[0] = null;
    var rounding: ?Mark = null;
    for (1..n + 1) |j| {
        with[j] = with[j - 1] + 1;
        // Whether a line holds each run to `j`, asked from the nearest start back until
        // none farther can hold, then taken from the farthest
        var first = j - 1;
        while (first > 0) {
            const i = first - 1;
            if (!whole and i == 0 and j == n) break;
            holds[i] = try ctx.holdRun(base + i, base + j);
            if (holds[i] == .apart_beyond) break;
            first = i;
        }
        // Every way to vertex `j`: the last piece alone, or a run held
        steps.clearRetainingCapacity();
        try steps.append(allocator, .{ .from = j - 1, .count = without[j - 1] + 1, .line = null, .stray = stray[j - 1] });
        for (first..j - 1) |i| {
            switch (holds[i]) {
                .held => |held| {
                    try steps.append(allocator, .{ .from = i, .count = without[i] + 1, .line = held.line, .stray = stray[i].plus(held.stray) });
                    with[j] = @min(with[j], with[i] + 1);
                },
                .apart, .apart_beyond => {},
                .at_tolerance => |c| {
                    with[j] = @min(with[j], with[i] + 1);
                    if (rounding == null) rounding = .{ .comparison = c, .piece = base + i };
                },
            }
        }
        var best = steps.items[0];
        for (steps.items[1..]) |w| {
            if (w.count < best.count or (w.count == best.count and w.stray.sum < best.stray.sum)) best = w;
        }
        without[j] = best.count;
        from[j] = best.from;
        line[j] = best.line;
        stray[j] = best.stray;
        tied[j] = tied[best.from];
        for (steps.items) |w| {
            if (w.from == best.from or w.count != best.count) continue;
            if (best.stray.tiedWith(w.stray)) tied[j] = .{ .comparison = best.stray.against(w.stray), .piece = base + w.from };
        }
    }
    var way: Way(Line) = .{ .count = without[n], .with = with[n], .stray = stray[n], .tied = tied[n], .rounding = rounding, .runs = .empty };
    errdefer way.deinit(allocator);
    var j = n;
    while (j > 0) : (j = from[j]) {
        if (line[j]) |held| try way.runs.append(allocator, .{ .lo = base + from[j], .hi = base + j, .line = held });
    }
    return way;
}
