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
const Tolerance = @import("../tolerance.zig").Tolerance;
const work = @import("../work.zig");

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

    /// Two ways as near their lines to this placement's rounding: a tie a caller refuses
    /// (`decide`, `decideClosed`), D27's band.
    fn tiedWith(self: Stray, other: Stray) bool {
        const c = self.against(other);
        return @abs(c.measured - c.limit) <= c.band;
    }

    /// Two ways as near their lines for a choice that refuses nothing (the sketch's
    /// middles, `spansOf`, `spansClosed`): to the rounding at the largest coordinate the
    /// tolerance takes (`canonical.tieToRounding`), so alike wherever the chain lies. At
    /// this placement's band (`tiedWith`), a square cap's two ways round a corner, whose
    /// runs on to the far ends of the offset lines 4.5 and 1.4 long put their strays
    /// 6.5e-11 apart, were two ways at (5, 3), the band 1.4e-13, and one tie at
    /// (1000, −2000), the band 2.8e-11 a measure: the cap's ends kept in place and their
    /// middles moved, and the sheet grown 1.5 bevelled was 0.041 larger moved (the 2D
    /// chain fuzzer's find ik, 2026-12-09).
    fn tiesWith(self: Stray, other: Stray, tol: Tolerance) bool {
        return canonical.tieToRounding(tol, self.sum, other.sum);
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
    var best = try programme(Line, allocator, ctx, 0, n, true, null);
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
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(allocator);
    try closedStarts(allocator, n, ctx, &starts);
    const distinct = starts.items;
    var round = try Round(Line).from(allocator, n, ctx, distinct);
    defer round.deinit(allocator);
    const ways = round.ways;
    const best = round.best;
    const b = &ways[best];
    if (round.uncounted()) |refusal| return refusal;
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

/// The first vertex of a closed chain of `n` pieces that no run passes, if there is one: a run
/// past it holds its two pieces, and no line that may be longer does. Every way round has a
/// vertex there, so the ways from it are all the ways: one programme. From the ends of the runs
/// through vertex 0 it is one for each, and an outline whose flat side of hundreds of points
/// happened to have vertex 0 in it took 20 s (2,600 points; find sa).
fn corner(n: usize, ctx: anytype) !?usize {
    for (1..n + 1) |k| {
        work.add(.runs_holds, 1);
        if (try ctx.holdRun(k - 1, k + 1) == .apart_beyond) return k % n;
    }
    return null;
}

/// The starts a best way round a closed chain of `n` pieces can have (`decideClosed`):
/// vertex 0 (a way with a vertex there), and the ends of every run through it that a line
/// holds, to rounding too; in order, each once.
fn closedStarts(allocator: std.mem.Allocator, n: usize, ctx: anytype, starts: *std.ArrayList(usize)) !void {
    try starts.append(allocator, 0);
    reach: for (n + 1..2 * n - 1) |hi| {
        var lo = n;
        while (lo > hi + 1 - n) {
            lo -= 1;
            work.add(.runs_holds, 1);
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
    starts.shrinkRetainingCapacity(count);
}

/// Each vertex's least count of pieces and its stray, along a chain from one end
/// (`programme`'s `trace`).
const Trace = struct { count: []usize, stray: []Stray };

/// Where a best way keeps its vertices, for a caller that takes ways tied to rounding to
/// their middle (the sketch's cycles, Leo 2026-12-07) rather than refusing them: of the
/// ways as few and as near their lines to rounding as the best, the vertex each keeps
/// `k`-th lies between `first` and `last` (one vertex where every such way keeps it).
pub const Span = struct { first: usize, last: usize };

/// The spans of an open chain of `n` pieces from vertex `base` to `base + n` (`Span`),
/// into `spans`, the first `base` and the last `base + n`: a vertex lies on a best way
/// when the least count to it from each end adds to the least in all and their strays to
/// the least to rounding, and the `k`-th a way keeps is one whose least count from the
/// start is `k`. So whichever end the chain is walked from, the spans are the same. The
/// strays tie for `tol` (`Stray.tiesWith`: a span is a choice, its middle refusing
/// nothing). The earliest way and the latest (each span's first, each its last) must each
/// be held, run by run; else refused, as a count that hangs on a run held to rounding is.
/// `whole`: a run of all `n` pieces may be taken (not round a closed chain).
pub fn spansOf(comptime Line: type, allocator: std.mem.Allocator, n: usize, ctx: anytype, base: usize, whole: bool, tol: Tolerance, spans: *std.ArrayList(Span)) !?Refusal {
    const counts = try allocator.alloc(usize, 2 * (n + 1));
    defer allocator.free(counts);
    const strays = try allocator.alloc(Stray, 2 * (n + 1));
    defer allocator.free(strays);
    const ahead: Trace = .{ .count = counts[0 .. n + 1], .stray = strays[0 .. n + 1] };
    const back: Trace = .{ .count = counts[n + 1 ..], .stray = strays[n + 1 ..] };
    var way = try programme(Line, allocator, ctx, base, n, whole, ahead);
    defer way.deinit(allocator);
    if (way.with != way.count) return way.refusal();
    var backward = try programme(Line, allocator, Reversed(@TypeOf(ctx)){ .ctx = ctx, .end = base + n }, 0, n, whole, back);
    defer backward.deinit(allocator);
    const total = ahead.count[n];
    const best = ahead.stray[n];
    const start = spans.items.len;
    for (0..n + 1) |j| {
        const through = ahead.stray[j].plus(back.stray[n - j]);
        if (ahead.count[j] + back.count[n - j] != total) continue;
        if (!through.tiesWith(best, tol)) continue;
        const k = ahead.count[j];
        if (spans.items.len - start == k) try spans.append(allocator, .{ .first = base + j, .last = base + j }) else spans.items[start + k].last = base + j;
    }
    // The earliest way and the latest, run by run
    const made = spans.items[start..];
    for (made[0 .. made.len - 1], made[1..]) |a, b| {
        for ([2][2]usize{ .{ a.first, b.first }, .{ a.last, b.last } }) |run| {
            if (run[1] - run[0] < 2) continue;
            switch (try ctx.holdRun(run[0], run[1])) {
                .held => {},
                .at_tolerance => |c| return .{ .reason = .tied, .comparison = c, .piece = run[0] },
                .apart, .apart_beyond => return .{ .reason = .tied, .comparison = best.against(best), .piece = run[0] },
            }
        }
    }
    return null;
}

/// The spans of a closed chain of `n` pieces (`spansOf`), from a vertex every best way
/// keeps, round to it again (`base + n`); the ways from each start a best way can have
/// (`closedStarts`), the best of them and those as near to rounding. With no vertex every
/// best way keeps, from the first of a span they agree on (`Rounds.paired`), if there is one:
/// an exactly regular fine polygon, whose every way can be turned a step onto another as good,
/// has none, no span told from the next, and is refused.
pub fn spansClosed(comptime Line: type, allocator: std.mem.Allocator, n: usize, ctx: anytype, tol: Tolerance, spans: *std.ArrayList(Span)) !?Refusal {
    if (n < 3) {
        for (0..n + 1) |k| try spans.append(allocator, .{ .first = k, .last = k });
        return null;
    }
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(allocator);
    if (try corner(n, ctx)) |k| try starts.append(allocator, k) else try closedStarts(allocator, n, ctx, &starts);
    var round = try Round(Line).from(allocator, n, ctx, starts.items);
    defer round.deinit(allocator);
    const ways = round.ways;
    const best = round.best;
    if (round.uncounted()) |refusal| return refusal;
    // The vertices every best way keeps: those every best start's spans keep alone
    const always = try allocator.alloc(bool, n);
    defer allocator.free(always);
    @memset(always, true);
    var found: std.ArrayList(Span) = .empty;
    defer found.deinit(allocator);
    var rounds: Rounds = .{ .n = n };
    defer rounds.deinit(allocator);
    for (ways, starts.items) |w, s| {
        if (w.count != ways[best].count or !ways[best].stray.tiesWith(w.stray, tol)) continue;
        found.clearRetainingCapacity();
        if (try spansOf(Line, allocator, n, ctx, s, false, tol, &found)) |r| return .{ .reason = r.reason, .comparison = r.comparison, .piece = r.piece % n };
        const alone = try allocator.alloc(bool, n);
        defer allocator.free(alone);
        @memset(alone, false);
        for (found.items) |sp| {
            if (sp.first == sp.last) alone[sp.first % n] = true;
        }
        for (always, alone) |*a, b| a.* = a.* and b;
        try rounds.add(allocator, found.items);
    }
    const anchor = std.mem.indexOfScalar(bool, always, true) orelse {
        if (try rounds.paired(allocator, ctx, tol, spans)) return null;
        // Another best way, its stray against the best's
        const other = for (ways, 0..) |w, k| {
            if (k != best and w.count == ways[best].count and ways[best].stray.tiesWith(w.stray, tol)) break w;
        } else ways[best];
        return .{ .reason = .tied, .comparison = ways[best].stray.against(other.stray), .piece = starts.items[best] % n };
    };
    return spansOf(Line, allocator, n, ctx, anchor, false, tol, spans);
}

/// The best ways round a closed chain of `n` pieces with no vertex they all keep, each as its
/// spans (`Span`), and which spans of them are one. A fine circle shrunk has at each corner of its
/// band two vertices, each within the zone of the corner's other side: to keep the first of
/// every two is as good as to keep the second, by the circle's symmetry, and to keep some of each
/// is worse, so the two ways share none, and it was refused from about 1,200 sides on (find se).
const Rounds = struct {
    n: usize,
    /// How many spans a way has, and the ways' spans, way after way, each way's in order from
    /// vertex 0 on (a span's first below `n`).
    count: usize = 0,
    spans: std.ArrayList(Span) = .empty,

    const Item = struct { span: Span, way: usize };

    fn deinit(self: *Rounds, allocator: std.mem.Allocator) void {
        self.spans.deinit(allocator);
    }

    /// The way of `spans`, from a vertex round to it again; not one it has already.
    fn add(self: *Rounds, allocator: std.mem.Allocator, spans: []const Span) !void {
        const from = self.spans.items.len;
        for (spans[0 .. spans.len - 1]) |s| {
            const first = s.first % self.n;
            try self.spans.append(allocator, .{ .first = first, .last = first + (s.last - s.first) });
        }
        self.count = spans.len - 1;
        const way = self.spans.items[from..];
        std.mem.sort(Span, way, {}, before);
        var k: usize = 0;
        while (k < from) : (k += self.count) {
            for (self.spans.items[k..][0..self.count], way) |a, b| {
                if (!std.meta.eql(a, b)) break;
            } else return self.spans.shrinkRetainingCapacity(from);
        }
    }

    fn before(_: void, a: Span, b: Span) bool {
        return if (a.first != b.first) a.first < b.first else a.last < b.last;
    }

    /// The spans the ways have together, into `spans`, round from one of them to it again:
    /// one of each way's in each, next to each other round the chain, whose middles hold the
    /// pieces between them; of such pairings the one whose spans are the shortest in all, which
    /// moves the vertices least. False when there is none, or two are as short to rounding.
    fn paired(self: *const Rounds, allocator: std.mem.Allocator, ctx: anytype, tol: Tolerance, spans: *std.ArrayList(Span)) !bool {
        if (self.count < 2) return false;
        const ways = self.spans.items.len / self.count;
        const items = try allocator.alloc(Item, self.spans.items.len);
        defer allocator.free(items);
        for (items, self.spans.items, 0..) |*item, s, i| item.* = .{ .span = s, .way = i / self.count };
        std.mem.sort(Item, items, {}, struct {
            fn lessThan(_: void, a: Item, b: Item) bool {
                return if (std.meta.eql(a.span, b.span)) a.way < b.way else before({}, a.span, b.span);
            }
        }.lessThan);
        const seen = try allocator.alloc(usize, ways);
        defer allocator.free(seen);
        const one = try allocator.alloc(Span, self.count);
        defer allocator.free(one);
        var chosen: ?usize = null;
        var least: f64 = std.math.inf(f64);
        var tied = false;
        for (0..ways) |offset| {
            if (!self.group(items, offset, seen, one) or !self.holds(ctx, one)) continue;
            var length: f64 = 0;
            for (one) |s| length += ctx.lengthOf(s);
            if (chosen != null and canonical.tieToRounding(tol, length, least)) tied = true else if (length < least) {
                chosen = offset;
                tied = false;
            }
            least = @min(least, length);
        }
        if (tied) return false;
        _ = self.group(items, chosen orelse return false, seen, one);
        // From one that does not pass vertex 0: at most one does
        const start: usize = if (one[0].last <= self.n) 0 else 1;
        for (0..self.count + 1) |k| try spans.append(allocator, self.round(one, start + k));
        const base = spans.items[spans.items.len - self.count - 1].first;
        if (base >= self.n) for (spans.items[spans.items.len - self.count - 1 ..]) |*s| {
            s.* = .{ .first = s.first - self.n, .last = s.last - self.n };
        };
        return true;
    }

    /// The `k`-th of `one` round the chain, numbered on past `n`.
    fn round(self: *const Rounds, one: []const Span, k: usize) Span {
        const s = one[k % one.len];
        const on = self.n * (k / one.len);
        return .{ .first = s.first + on, .last = s.last + on };
    }

    /// Each `ways` items from `offset` on as one span, into `one`: false when a way has two in
    /// one, or two of them meet.
    fn group(self: *const Rounds, items: []const Item, offset: usize, seen: []usize, one: []Span) bool {
        @memset(seen, std.math.maxInt(usize));
        for (one, 0..) |*s, k| {
            for (0..seen.len) |i| {
                const at = offset + k * seen.len + i;
                const item = items[at % items.len];
                const on = self.n * (at / items.len);
                if (seen[item.way] == k) return false;
                seen[item.way] = k;
                const span: Span = .{ .first = item.span.first + on, .last = item.span.last + on };
                s.* = if (i == 0) span else .{ .first = s.first, .last = @max(s.last, span.last) };
            }
        }
        for (0..one.len) |k| if (one[k].last >= self.round(one, k + 1).first) return false;
        return true;
    }

    /// Whether the middle of each span and of the next hold what lies between them, as the caller
    /// draws them (`ctx.middlesHold`).
    fn holds(self: *const Rounds, ctx: anytype, one: []const Span) bool {
        for (0..one.len) |k| if (!ctx.middlesHold(one[k], self.round(one, k + 1))) return false;
        return true;
    }
};

/// A chain walked from its other end: run `lo` to `hi` is the caller's from `end − hi` to
/// `end − lo`.
fn Reversed(comptime Ctx: type) type {
    return struct {
        ctx: Ctx,
        end: usize,

        pub fn holdRun(self: @This(), lo: usize, hi: usize) @typeInfo(@TypeOf(Ctx.holdRun)).@"fn".return_type.? {
            return self.ctx.holdRun(self.end - hi, self.end - lo);
        }
    };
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

/// The best way round a closed chain of `n` pieces from each of `starts`, the best of those (the
/// fewest pieces, then the least stray) and the one of the least count to rounding.
fn Round(comptime Line: type) type {
    return struct {
        n: usize,
        ways: []Way(Line),
        best: usize = 0,
        with: usize = 0,

        fn from(allocator: std.mem.Allocator, n: usize, ctx: anytype, starts: []const usize) !@This() {
            const ways = try allocator.alloc(Way(Line), starts.len);
            var made: usize = 0;
            errdefer {
                for (ways[0..made]) |*w| w.deinit(allocator);
                allocator.free(ways);
            }
            for (starts, ways) |s, *w| {
                w.* = try programme(Line, allocator, ctx, s, n, false, null);
                made += 1;
            }
            var self: @This() = .{ .n = n, .ways = ways };
            for (ways, 0..) |w, k| {
                const b = ways[self.best];
                if (w.count < b.count or (w.count == b.count and w.stray.sum < b.stray.sum)) self.best = k;
                if (w.with < ways[self.with].with) self.with = k;
            }
            return self;
        }

        fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            for (self.ways) |*w| w.deinit(allocator);
            allocator.free(self.ways);
        }

        /// The refusal where some way is of fewer pieces but for a comparison at rounding.
        fn uncounted(self: *const @This()) ?Refusal {
            if (self.ways[self.with].with == self.ways[self.best].count) return null;
            return .{ .reason = .count_at_rounding, .comparison = self.ways[self.with].rounding.?.comparison, .piece = self.ways[self.with].rounding.?.piece % self.n };
        }
    };
}

/// A comparison at rounding, and a piece of the run or way it is of.
const Mark = struct { comparison: Comparison, piece: usize };

/// A way to a vertex (`programme`): from vertex `from`, the count of pieces to it, the line
/// its last run is joined on (null: the last piece kept alone) and how far its runs stray.
fn Step(comptime Line: type) type {
    return struct {
        from: usize,
        count: usize,
        line: ?Line,
        stray: Stray,

        fn before(_: void, a: @This(), b: @This()) bool {
            return a.from < b.from;
        }
    };
}

/// The dynamic programme over the `n` pieces from vertex `base`: the least count of
/// pieces to each vertex, without the runs held to rounding and with them; the vertex
/// each least way (without) comes from, and its line; how far the chosen runs to it stray
/// in all, and whether another way there as few strays as far to rounding. `whole`: a run
/// of all `n` pieces may be taken (not round a closed chain). `trace`: each vertex's
/// least count and its stray, written.
fn programme(comptime Line: type, allocator: std.mem.Allocator, ctx: anytype, base: usize, n: usize, whole: bool, trace: ?Trace) !Way(Line) {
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
    // The vertices before `j`, those of the least count (`with`) first, then in order
    var order: std.ArrayList(usize) = try .initCapacity(allocator, n + 1);
    defer order.deinit(allocator);
    var steps: std.ArrayList(Step(Line)) = .empty;
    defer steps.deinit(allocator);
    without[0] = 0;
    with[0] = 0;
    stray[0] = .{};
    tied[0] = null;
    var rounding: ?Mark = null;
    order.appendAssumeCapacity(0);
    // No run from before `first` can hold any more; the vertices of `order` before `dead` are such
    var first: usize = 0;
    var dead: usize = 0;
    for (1..n + 1) |j| {
        // Every way to vertex `j` as few as the fewest: the last piece alone, or a run held. Asked
        // from the vertices of the least count on, until none left can give as few: a side of a
        // thousand points under the zone off its line is one run from its start, and every run
        // inside it was asked for, each measuring all it passes (find ti)
        steps.clearRetainingCapacity();
        try steps.append(allocator, .{ .from = j - 1, .count = without[j - 1] + 1, .line = null, .stray = stray[j - 1] });
        with[j] = with[j - 1] + 1;
        var fewest = steps.items[0].count;
        while (dead < order.items.len and order.items[dead] < first) dead += 1;
        for (order.items[dead..]) |i| {
            if (with[i] + 1 > fewest) break;
            if (i < first or i + 1 == j or (!whole and i == 0 and j == n)) continue;
            if (without[i] + 1 > fewest and with[i] + 1 >= with[j]) continue;
            work.add(.runs_holds, 1);
            switch (try ctx.holdRun(base + i, base + j)) {
                .held => |held| {
                    try steps.append(allocator, .{ .from = i, .count = without[i] + 1, .line = held.line, .stray = stray[i].plus(held.stray) });
                    fewest = @min(fewest, without[i] + 1);
                    with[j] = @min(with[j], with[i] + 1);
                },
                .apart => {},
                .apart_beyond => first = i + 1,
                .at_tolerance => |c| {
                    with[j] = @min(with[j], with[i] + 1);
                    if (rounding == null) rounding = .{ .comparison = c, .piece = base + i };
                },
            }
        }
        // From the nearest vertex, then from the farthest on: of two ways alike the first
        std.mem.sortUnstable(Step(Line), steps.items[1..], {}, Step(Line).before);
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
        var at = order.items.len;
        while (at > dead and with[order.items[at - 1]] > with[j]) at -= 1;
        order.insertAssumeCapacity(at, j);
    }
    if (trace) |t| {
        @memcpy(t.count, without);
        @memcpy(t.stray, stray);
    }
    var way: Way(Line) = .{ .count = without[n], .with = with[n], .stray = stray[n], .tied = tied[n], .rounding = rounding, .runs = .empty };
    errdefer way.deinit(allocator);
    var j = n;
    while (j > 0) : (j = from[j]) {
        if (line[j]) |held| try way.runs.append(allocator, .{ .lo = base + from[j], .hi = base + j, .line = held });
    }
    return way;
}
