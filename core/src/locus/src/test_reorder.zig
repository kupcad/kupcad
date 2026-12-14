//! A 2D operation's inputs reordered (only tests import it): the same drawing given in a
//! seeded shuffled order, so the operation must end as it did, its result the same up to
//! renumbering (the audit of 2026-12-14, §5; the 3D move is test_renumber.zig). What moves:
//!
//! - the order of the input sheets where the operation reads none (a union's and an
//!   intersection's sheets, a difference's after its first, a hull's), and of an overlay's
//!   inputs, never a swap of operands that do not commute;
//! - each sheet's loops: its faces (each an outer loop) and each face's holes in a
//!   shuffled order, each loop started at a shuffled edge (`test_renumber.renumbered`,
//!   which also stores the sheet's entities in a shuffled order);
//! - an outline's or an overlay input's rings: their order, each started at a shuffled
//!   edge, and an outline run the other way round where the fill reads no winding (the
//!   even-odd rule of `primitives.outlines`);
//! - a whole circle of an overlay input, given as two half arcs or four quarter arcs,
//!   given split the other way at the same seam (the smooth vertices a split adds carry
//!   no geometry, `Overlay.Joint`).
//!
//! Every draw takes 32-bit indices, so a seed shuffles alike on every target (wasm32's
//! `usize` drew another order, as the renumbered move learned).

const std = @import("std");
const vec = @import("math/vec.zig");
const Body = @import("topology/body.zig").Body;
const overlay = @import("sketch/overlay.zig");
const test_renumber = @import("test_renumber.zig");
const talloc = @import("test_alloc.zig");
const Vec2 = vec.Vec2;
const InputEdge = overlay.InputEdge;
const testing = std.testing;

/// How many seeds the tests below reorder each input by.
const SEEDS = 16;
/// A whole circle's splits the move swaps between: two half arcs and four quarter arcs.
const HALVES = 2;
const QUARTERS = 4;
/// The tests' circle and polygon.
const CIRCLE_C = Vec2{ 1.25, -0.5 };
const CIRCLE_R: f64 = 1.5;
const SQUARE = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } };

/// The order of `n` inputs, from a seed: `from[j]` is the input given j-th. With
/// `first_fixed` the first stays first (a difference's minuend).
pub fn inputOrder(allocator: std.mem.Allocator, n: usize, first_fixed: bool, seed: u64) ![]u32 {
    var prng = std.Random.DefaultPrng.init(seed);
    const from = try allocator.alloc(u32, n);
    for (from, 0..) |*f, i| f.* = @intCast(i);
    const start: usize = @intFromBool(first_fixed and n > 0);
    prng.random().shuffleWithIndex(u32, from[start..], u32);
    return from;
}

/// A sheet reordered: its faces, each face's holes and each loop's start shuffled, its
/// entities stored in a shuffled order (`test_renumber.renumbered`). The caller frees it.
pub fn sheet(allocator: std.mem.Allocator, body: *const Body, seed: u64) !Body {
    return test_renumber.renumbered(allocator, body, seed);
}

/// Rings reordered, owning their edges: `rings[k]` is a slice of `edges`.
pub const Rings = struct {
    edges: []InputEdge,
    rings: [][]const InputEdge,

    pub fn deinit(self: Rings, allocator: std.mem.Allocator) void {
        allocator.free(self.edges);
        allocator.free(self.rings);
    }
};

/// Closed `rings` (outlines, each edge ending where the next starts) in a seeded order,
/// each started at a seeded edge, and, with `reversible`, a seeded half of them run the
/// other way round (each edge's ends swapped, an arc's sense with them): what an outline
/// fill that reads no winding takes as the same drawing.
pub fn rings(allocator: std.mem.Allocator, given: []const []const InputEdge, reversible: bool, seed: u64) !Rings {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var total: usize = 0;
    for (given) |r| total += r.len;
    const edges = try allocator.alloc(InputEdge, total);
    errdefer allocator.free(edges);
    const out = try allocator.alloc([]const InputEdge, given.len);
    errdefer allocator.free(out);
    const from = try allocator.alloc(u32, given.len);
    defer allocator.free(from);
    for (from, 0..) |*f, i| f.* = @intCast(i);
    random.shuffleWithIndex(u32, from, u32);
    var at: usize = 0;
    for (from, out) |k, *ring| {
        const r = given[k];
        const reversed = reversible and random.boolean();
        placeRing(r, edges[at..][0..r.len], random, reversed);
        ring.* = edges[at..][0..r.len];
        at += r.len;
    }
    return .{ .edges = edges, .rings = out };
}

/// `ring` into `out` started at an edge `random` draws, run the other way when `reversed`.
fn placeRing(ring: []const InputEdge, out: []InputEdge, random: std.Random, reversed: bool) void {
    const n: u32 = @intCast(ring.len);
    if (n == 0) return;
    const start = random.uintLessThan(u32, n);
    for (out, 0..) |*e, i| {
        const k: u32 = @intCast(i);
        e.* = if (reversed) flipped(ring[(start + n - 1 - k % n) % n]) else ring[(start + k) % n];
    }
}

/// An edge run the other way: its ends swapped, an arc's sense with them.
pub fn flipped(e: InputEdge) InputEdge {
    var f: InputEdge = .{ .a = e.b, .b = e.a };
    if (e.arc) |arc| f.arc = .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw };
    return f;
}

/// An overlay's inputs reordered, owning their edges: input j of the reordered overlay is
/// input `from[j]` of the given one; `resplit` when a whole circle is split the other way
/// (its smooth vertices then lie where the other split puts them: where they lie is the
/// split's choice, not the shape's, `Overlay.Joint`).
pub const Inputs = struct {
    edges: []InputEdge,
    inputs: [][]const InputEdge,
    from: []u32,
    resplit: bool = false,

    pub fn deinit(self: Inputs, allocator: std.mem.Allocator) void {
        allocator.free(self.edges);
        allocator.free(self.inputs);
        allocator.free(self.from);
    }
};

/// An overlay's `inputs` (each a list of edges in the order given) reordered: the inputs
/// in a seeded order; each input's rings (its runs of edges, each ending where the next
/// starts, closed where the run returns to its start) in a seeded order, each closed one
/// started at a seeded edge; and each whole circle given as two half arcs or four quarter
/// arcs, as `arrangementCircle` draws them, split the other way. The overlay reads each
/// input's winding, so no ring runs the other way. A run that does not close is kept as
/// given (where it starts is part of what it is).
pub fn inputs(allocator: std.mem.Allocator, given: []const []const InputEdge, seed: u64) !Inputs {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    // A circle split in quarters takes twice its halves' edges: room for every edge twice
    var room: usize = 0;
    for (given) |g| room += 2 * g.len;
    const edges = try allocator.alloc(InputEdge, room);
    errdefer allocator.free(edges);
    const out = try allocator.alloc([]const InputEdge, given.len);
    errdefer allocator.free(out);
    const from = try allocator.alloc(u32, given.len);
    errdefer allocator.free(from);
    for (from, 0..) |*f, i| f.* = @intCast(i);
    random.shuffleWithIndex(u32, from, u32);
    var runs: std.ArrayList([2]u32) = .empty;
    defer runs.deinit(allocator);
    var at: usize = 0;
    var any_resplit = false;
    for (from, out) |k, *input| {
        const g = given[k];
        // The input's runs, as [start, end) in its edges
        runs.clearRetainingCapacity();
        var s: usize = 0;
        while (s < g.len) {
            var e = s;
            while (e + 1 < g.len and !samePoint(g[e].b, g[s].a) and samePoint(g[e + 1].a, g[e].b)) e += 1;
            try runs.append(allocator, .{ @intCast(s), @intCast(e + 1) });
            s = e + 1;
        }
        random.shuffleWithIndex([2]u32, runs.items, u32);
        const input_start = at;
        for (runs.items) |run| {
            const ring = g[run[0]..run[1]];
            const closed = samePoint(ring[ring.len - 1].b, ring[0].a);
            if (!closed) {
                @memcpy(edges[at..][0..ring.len], ring);
                at += ring.len;
                continue;
            }
            var split: [QUARTERS]InputEdge = undefined;
            const n_split = resplit(ring, &split);
            any_resplit = any_resplit or n_split != null;
            const placed = if (n_split) |n| split[0..n] else ring;
            placeRing(placed, edges[at..][0..placed.len], random, false);
            at += placed.len;
        }
        input.* = edges[input_start..at];
    }
    return .{ .edges = edges, .inputs = out, .from = from, .resplit = any_resplit };
}

/// A whole circle `ring`, given as `arrangementCircle` draws it (two half arcs or four
/// quarter arcs from its east point, either sense, started at any of them), split the
/// other way into `out`: how many edges; null for any other ring.
fn resplit(ring: []const InputEdge, out: *[QUARTERS]InputEdge) ?usize {
    if (ring.len != HALVES and ring.len != QUARTERS) return null;
    const arc = ring[0].arc orelse return null;
    for (ring) |e| {
        const other = e.arc orelse return null;
        if (!std.meta.eql(other, arc)) return null;
    }
    // The ring as drawn, from its east point
    var drawn: [QUARTERS]InputEdge = undefined;
    arrangementCircle(arc.c, arc.r, ring.len, arc.ccw, drawn[0..ring.len]);
    const start = for (0..ring.len) |i| {
        if (sameEdge(ring[i], drawn[0])) break i;
    } else return null;
    for (0..ring.len) |i| if (!sameEdge(ring[(start + i) % ring.len], drawn[i])) return null;
    const n: usize = if (ring.len == HALVES) QUARTERS else HALVES;
    arrangementCircle(arc.c, arc.r, n, arc.ccw, out[0..n]);
    return n;
}

/// A whole circle about `c` of radius `r` as `out.len` arcs from its east point, running
/// `ccw` or not: the overlay fuzzer's circles (fuzz_test.zig `arrangementRing`), point for
/// point.
pub fn arrangementCircle(c: Vec2, r: f64, parts: usize, ccw: bool, out: []InputEdge) void {
    var at: [QUARTERS]Vec2 = undefined;
    for (0..parts) |i| {
        const angle = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(parts));
        at[i] = .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
    }
    for (0..parts) |i| {
        const from = if (ccw) i else parts - i;
        const to = if (ccw) i + 1 else parts - i - 1;
        out[i] = .{ .a = at[from % parts], .b = at[to % parts], .arc = .{ .c = c, .r = r, .ccw = ccw } };
    }
}

fn samePoint(p: Vec2, q: Vec2) bool {
    return p[0] == q[0] and p[1] == q[1];
}

fn sameEdge(e: InputEdge, f: InputEdge) bool {
    return samePoint(e.a, f.a) and samePoint(e.b, f.b) and std.meta.eql(e.arc, f.arc);
}

/// A seed from the inputs' geometry, alike on every target: the bits of every edge's ends,
/// circle and sense, in the order given, and `tag` (what the operation is).
pub fn edgesSeed(given: []const []const InputEdge, tag: u64) u64 {
    var h = std.hash.Wyhash.init(tag);
    for (given) |g| {
        h.update(std.mem.asBytes(&@as(u64, g.len)));
        for (g) |e| hashEdge(&h, e);
    }
    return h.final();
}

fn hashEdge(h: *std.hash.Wyhash, e: InputEdge) void {
    const arc = e.arc orelse overlay.Arc{ .c = .{ 0, 0 }, .r = 0, .ccw = false };
    const words = [_]u64{ @bitCast(e.a[0]), @bitCast(e.a[1]), @bitCast(e.b[0]), @bitCast(e.b[1]), @bitCast(arc.c[0]), @bitCast(arc.c[1]), @bitCast(arc.r), @intFromBool(arc.ccw), @intFromBool(e.arc != null) };
    h.update(std.mem.sliceAsBytes(&words));
}

/// A seed from bodies' geometry, alike on every target: the bits of their live vertices'
/// points, in storage order, and `tag`.
pub fn bodiesSeed(bodies: []const *const Body, tag: u64) u64 {
    var h = std.hash.Wyhash.init(tag);
    for (bodies) |b| {
        h.update(std.mem.asBytes(&@as(u64, b.vertices.items.len)));
        for (b.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            const p = b.point(.of(i));
            const words = [_]u64{ @bitCast(p[0]), @bitCast(p[1]), @bitCast(p[2]) };
            h.update(std.mem.sliceAsBytes(&words));
        }
    }
    return h.final();
}

test "reordered: a square and a circle's rings, reordered by several seeds, are the same edges, each ring closed, started anywhere and run either way" {
    talloc.begin();
    defer talloc.end();
    var square: [SQUARE.len]InputEdge = undefined;
    for (&square, 0..) |*e, i| e.* = .{ .a = SQUARE[i], .b = SQUARE[(i + 1) % SQUARE.len] };
    var circle: [HALVES]InputEdge = undefined;
    arrangementCircle(CIRCLE_C, CIRCLE_R, HALVES, true, &circle);
    const given = [_][]const InputEdge{ &square, &circle };
    for (0..SEEDS) |seed| {
        const r = try rings(talloc.allocator(), &given, true, seed);
        defer r.deinit(talloc.allocator());
        try testing.expectEqual(given.len, r.rings.len);
        var seen: [given.len]bool = @splat(false);
        for (r.rings) |ring| {
            // Closed, head to tail
            for (ring, 0..) |e, i| try testing.expect(samePoint(e.b, ring[(i + 1) % ring.len].a));
            // Each edge one of a given ring's, either way round
            const k: usize = if (ring.len == square.len) 0 else 1;
            seen[k] = true;
            for (ring) |e| {
                var found = false;
                for (given[k]) |g| found = found or sameEdge(e, g) or sameEdge(flipped(e), g);
                try testing.expect(found);
            }
        }
        try testing.expectEqual([given.len]bool{ true, true }, seen);
    }
}

test "reordered: an overlay's inputs, reordered by several seeds, keep each input's edges as given, a circle split the other way at its seam" {
    talloc.begin();
    defer talloc.end();
    var square: [SQUARE.len]InputEdge = undefined;
    for (&square, 0..) |*e, i| e.* = .{ .a = SQUARE[i], .b = SQUARE[(i + 1) % SQUARE.len] };
    var halves: [HALVES]InputEdge = undefined;
    arrangementCircle(CIRCLE_C, CIRCLE_R, HALVES, false, &halves);
    var quarters: [QUARTERS]InputEdge = undefined;
    arrangementCircle(CIRCLE_C, CIRCLE_R, QUARTERS, true, &quarters);
    const first = square ++ halves;
    const given = [_][]const InputEdge{ &first, &quarters };
    for (0..SEEDS) |seed| {
        const r = try inputs(talloc.allocator(), &given, seed);
        defer r.deinit(talloc.allocator());
        for (r.inputs, r.from) |input, k| {
            // The square as given, started anywhere; each circle split the other way
            const want: usize = if (k == 0) square.len + QUARTERS else HALVES;
            try testing.expectEqual(want, input.len);
            var arcs: usize = 0;
            for (input) |e| arcs += @intFromBool(e.arc != null);
            try testing.expectEqual(if (k == 0) @as(usize, QUARTERS) else HALVES, arcs);
            for (input) |e| if (e.arc == null) {
                var found = false;
                for (square) |g| found = found or sameEdge(e, g);
                try testing.expect(found);
            };
        }
        // One seed's order is every target's
        const again = try inputs(talloc.allocator(), &given, seed);
        defer again.deinit(talloc.allocator());
        try testing.expectEqualSlices(u32, r.from, again.from);
    }
}
