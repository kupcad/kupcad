//! An arc is cut wherever a point of another edge lies between it and its chord (`apart.zig`), so no
//! two polylines cross, and no more often.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const types = @import("../topology/types.zig");
const primitives = @import("../construct/primitives.zig");
const edges = @import("edges.zig");
const tessellate = @import("tessellate.zig");
const sweep = @import("../construct/sweep.zig");
const sketch = @import("../sketch/boolean.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const OutlineEdge = primitives.OutlineEdge;

const tol = tolerance.Tolerance.fromZone(1e-5);
const DEGREE: f64 = std.math.pi / 180.0;

/// An arc that leaves `from` in the direction `way`, curving to the left or the right of it.
const Arc = struct {
    from: Vec2 = .{ 0, 0 },
    way: f64,
    r: f64,
    left: bool = true,

    fn side(self: Arc) f64 {
        return if (self.left) 1 else -1;
    }

    fn centre(self: Arc) Vec2 {
        const k = self.side() * self.r;
        return .{ self.from[0] - k * @sin(self.way), self.from[1] + k * @cos(self.way) };
    }

    /// The place `turn` on.
    fn at(self: Arc, turn: f64) Vec2 {
        const c = self.centre();
        const k = self.side() * self.r;
        const way = self.way + self.side() * turn;
        return .{ c[0] + k * @sin(way), c[1] - k * @cos(way) };
    }

    /// The stretch from `a` on to `b`, or back.
    fn edge(self: Arc, a: f64, b: f64) OutlineEdge {
        return .{ .a = self.at(a), .b = self.at(b), .arc = .{ .c = self.centre(), .r = self.r, .ccw = self.left == (b > a) } };
    }
};

fn bodyOf(outline: []const OutlineEdge, diag: *Diagnostics) !Body {
    return primitives.outlines(talloc.allocator(), tol, &.{outline}, diag);
}

fn line(a: Vec2, b: Vec2) OutlineEdge {
    return .{ .a = a, .b = b };
}

/// Two chords of different curves that pass through one another, by their edges.
fn crossing(body: *const Body, points: *const edges.EdgePoints) ?[2]usize {
    for (body.edges.items, 0..) |e, i| for (body.edges.items[i + 1 ..], i + 1..) |f, j| {
        if (e.curve.eql(f.curve)) continue;
        const its = points.of(types.EdgeIndex.of(i));
        const others = points.of(types.EdgeIndex.of(j));
        for (its[0 .. its.len - 1], its[1..]) |p, q| for (others[0 .. others.len - 1], others[1..]) |s, u| {
            if (side(p, q, s) * side(p, q, u) < 0 and side(s, u, p) * side(s, u, q) < 0) return .{ i, j };
        };
    };
    return null;
}

/// The polylines meet at the vertices alone.
fn expectApart(body: *const Body, points: *const edges.EdgePoints) !void {
    const crossed = crossing(body, points) orelse return;
    std.debug.print("edges {d} and {d} cross\n", .{ crossed[0], crossed[1] });
    return error.TestUnexpectedResult;
}

/// Which side of the line from `p` to `q` the point `s` is on: 0 within a tenth of the zone of it, as
/// two arcs' chords are beside a vertex the two leave all but alike.
fn side(p: Vec3, q: Vec3, s: Vec3) f64 {
    const across = (q[0] - p[0]) * (s[1] - p[1]) - (q[1] - p[1]) * (s[0] - p[0]);
    return if (@abs(across) <= 0.1 * tol.zone * vec.distance(p, q)) 0 else std.math.sign(across);
}

/// The circles of `coarse` in steps of their own, every other's halved twice: its points come inside
/// their chords.
fn fineBut(body: *const Body, coarse: []const f64) ![]u8 {
    const doublings = try talloc.allocator().alloc(u8, body.edges.items.len);
    for (body.edges.items, doublings) |e, *d| {
        const curve = body.geometry.curve(e.curve);
        d.* = if (curve == .circle and std.mem.findScalar(f64, coarse, curve.circle.r) != null) 0 else 2;
    }
    return doublings;
}

/// Each arc at its own points.
fn uncut(body: *const Body, doublings: []const u8, diag: *Diagnostics) !edges.EdgePoints {
    return edges.discretizeRefined(talloc.allocator(), body, .{ .segments = 40 }, doublings, null, .none, null, diag);
}

/// Every arc cut to clear the others.
fn cutApart(body: *const Body, doublings: ?[]const u8, diag: *Diagnostics) !edges.EdgePoints {
    const all = try talloc.allocator().alloc(bool, body.edges.items.len);
    defer talloc.allocator().free(all);
    @memset(all, true);
    const none = try talloc.allocator().alloc(bool, body.edges.items.len);
    defer talloc.allocator().free(none);
    @memset(none, false);
    return edges.discretizeRefined(talloc.allocator(), body, .{ .segments = 40 }, doublings, .{ .asked = all, .thin = none }, .none, null, diag);
}

test "apart: an arc is cut over the points inside its chord past the seam of its circle too" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The coarse circle is split at its seam, here at the vertex and a little past it: the piece
    // whose chord comes inside the finer one is the first or the second
    for ([_]f64{ 0, 0.01 }) |to_seam| {
        errdefer std.debug.print("the seam {d} rad on\n", .{to_seam});
        const start = 90 * DEGREE - to_seam;
        const coarse: Arc = .{ .way = start, .r = 10 };
        const fine: Arc = .{ .way = start + 1 * DEGREE, .r = 9.9 };
        var body = try bodyOf(&.{ coarse.edge(0, 0.8), line(coarse.at(0.8), fine.at(0.5)), fine.edge(0.5, 0) }, &diag);
        defer body.deinit();
        const doublings = try talloc.allocator().alloc(u8, body.edges.items.len);
        defer talloc.allocator().free(doublings);
        for (body.edges.items, doublings) |e, *d| {
            const curve = body.geometry.curve(e.curve);
            d.* = if (curve == .circle and curve.circle.r == fine.r) 2 else 0;
        }
        var plain = try edges.discretizeRefined(talloc.allocator(), &body, .{ .segments = 40 }, doublings, null, .none, null, &diag);
        defer plain.deinit(talloc.allocator());
        try testing.expect(crossing(&body, &plain) != null);
        var points = try cutApart(&body, doublings, &diag);
        defer points.deinit(talloc.allocator());
        try expectApart(&body, &points);
    }
}

test "apart: the chords of two arcs that leave a vertex at any slight angle do not cross" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const flat: Arc = .{ .way = 0, .r = 10 };
    var crossed: usize = 0;
    for ([_]f64{ 0.01, 0.1, 1, 8, 30, 44 }) |way| for ([_]f64{ 1, 4, 6, 9, 9.9, 9.999 }) |r| {
        errdefer std.debug.print("{d}° r {d}\n", .{ way, r });
        const tight: Arc = .{ .way = way * DEGREE, .r = r };
        var body = try bodyOf(&.{ flat.edge(0, 0.8), line(flat.at(0.8), tight.at(1.2)), tight.edge(1.2, 0) }, &diag);
        defer body.deinit();
        const doublings = try fineBut(&body, &.{flat.r});
        defer talloc.allocator().free(doublings);
        var plain = try uncut(&body, doublings, &diag);
        defer plain.deinit(talloc.allocator());
        crossed += @intFromBool(crossing(&body, &plain) != null);
        var points = try cutApart(&body, doublings, &diag);
        defer points.deinit(talloc.allocator());
        try expectApart(&body, &points);
    };
    // Uncut, some do
    try testing.expect(crossed > 0);
}

/// The circles of the test below, each crossing every other.
const RING = 9;

test "apart: circles that cross one another in a ring, or all in one point, are cut no more often than their chords need (find sr)" {
    talloc.begin();
    defer talloc.end();
    // The nightly's drawing of circles, 2026-12-30: 12,600 points on one arc and a minute's mesh; and
    // its review's, points 2e-9 apart about the one the circles share
    for ([_]bool{ false, true }) |in_one_point| {
        errdefer std.debug.print("in one point: {}\n", .{in_one_point});
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var circles: [RING][2]OutlineEdge = undefined;
        var contours: [RING][]const OutlineEdge = undefined;
        for (&circles, &contours, 0..) |*circle, *contour, k| {
            const i: f64 = @floatFromInt(k);
            const turn = 2 * std.math.pi * i / RING;
            const arc: Arc = if (in_one_point) .{ .way = 0.6 * i / RING, .r = 3 + 12 * @mod(0.618 * i, 1) } else .{ .from = .{ @cos(turn), @sin(turn) }, .way = 0, .r = 10 + 0.05 * i };
            circle.* = .{ arc.edge(0, std.math.pi), arc.edge(std.math.pi, 2 * std.math.pi) };
            contour.* = circle;
        }
        var body = try primitives.outlines(talloc.allocator(), tol, &contours, &diag);
        defer body.deinit();
        const doublings = try fineBut(&body, &.{ circles[0][0].arc.?.r, circles[4][0].arc.?.r });
        defer talloc.allocator().free(doublings);
        var plain = try uncut(&body, doublings, &diag);
        defer plain.deinit(talloc.allocator());
        var points = try cutApart(&body, doublings, &diag);
        defer points.deinit(talloc.allocator());
        errdefer std.debug.print("{d} points, {d} with no arc cut\n", .{ points.points.len, plain.points.len });
        try testing.expect(crossing(&body, &plain) != null);
        try testing.expect(points.points.len <= 2 * plain.points.len);
        try expectApart(&body, &points);
    }
}

test "apart: an arc cut over one arc is itself inside another, which is cut in its turn" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const flat: Arc = .{ .way = 0, .r = 10 };
    const first: Arc = .{ .way = 3 * DEGREE, .r = 6 };
    // From the far end back, inside too
    const last: Arc = .{ .from = flat.at(1), .way = 1 + std.math.pi - 3 * DEGREE, .r = 5, .left = false };
    var body = try bodyOf(&.{ flat.edge(0, 1), last.edge(0, 1.4), line(last.at(1.4), first.at(1.3)), first.edge(1.3, 0) }, &diag);
    defer body.deinit();
    const doublings = try fineBut(&body, &.{flat.r});
    defer talloc.allocator().free(doublings);
    var plain = try uncut(&body, doublings, &diag);
    defer plain.deinit(talloc.allocator());
    try testing.expect(crossing(&body, &plain) != null);
    var points = try cutApart(&body, doublings, &diag);
    defer points.deinit(talloc.allocator());
    try expectApart(&body, &points);
}

test "apart: an arc clears a hole that shares no vertex with it by one cut over each corner beside it" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A chord of the rim comes 0.03 inside it, midway between two points of its grid, where a
    // triangle has a side and a half disc its two corners
    const rim: Arc = .{ .way = 0, .r = 10 };
    const mid = std.math.pi / 40.0;
    const circle = [_]OutlineEdge{ rim.edge(0, std.math.pi), rim.edge(std.math.pi, 2 * std.math.pi) };
    const inner: Arc = .{ .from = .{ 0, 0.01 }, .way = 0, .r = 9.99 };
    const corners = [_]Vec2{ inner.at(mid - 0.02), inner.at(mid + 0.02), .{ 1, 3 } };
    const hole = [_]OutlineEdge{ line(corners[0], corners[1]), line(corners[1], corners[2]), line(corners[2], corners[0]) };
    const half = [_]OutlineEdge{ inner.edge(3 * mid, 3 * mid + std.math.pi), line(inner.at(3 * mid + std.math.pi), inner.at(3 * mid)) };
    for ([_][]const OutlineEdge{ &hole, &half }, [_]usize{ 2, 4 }) |inside, most| {
        errdefer std.debug.print("a hole of {d} edges\n", .{inside.len});
        var body = try primitives.outlines(talloc.allocator(), tol, &.{ &circle, inside }, &diag);
        defer body.deinit();
        var plain = try edges.discretize(talloc.allocator(), &body, .{ .segments = 40 }, &diag);
        defer plain.deinit(talloc.allocator());
        try testing.expect(crossing(&body, &plain) != null);
        var points = try cutApart(&body, null, &diag);
        defer points.deinit(talloc.allocator());
        errdefer std.debug.print("{d} points, {d} with no arc cut\n", .{ points.points.len, plain.points.len });
        try expectApart(&body, &points);
        try testing.expect(points.points.len > plain.points.len and points.points.len <= plain.points.len + most);
    }
}

test "apart: a chord that comes inside a cusp's point beside the vertex is cut there, in a preview too" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A row of discs: one has a point 3e-7 from where it crosses the next, a part of the zone, and a
    // preview's edges are cut no finer for being doubled
    var discs: [4][2]OutlineEdge = undefined;
    var contours: [4][]const OutlineEdge = undefined;
    for (&discs, &contours, 0..) |*disc, *contour, k| {
        const x = 0.05 * @as(f64, @floatFromInt(k));
        const from: Vec2 = .{ x + 10 * @cos(0.1), 10 * @sin(0.1) };
        const rim: Arc = .{ .from = from, .way = 0.1 + std.math.pi / 2.0, .r = 10 };
        disc.* = .{ rim.edge(0, std.math.pi), rim.edge(std.math.pi, 2 * std.math.pi) };
        contour.* = disc;
    }
    var sheet = try primitives.outlines(talloc.allocator(), tol, &contours, &diag);
    defer sheet.deinit();
    var budget = tessellate.Budget.unbounded;
    budget.points_per_edge = 32;
    var mesh = try tessellate.tessellateWithin(talloc.allocator(), &sheet, .{ .segments = 1000 }, budget, .{}, &diag);
    defer mesh.deinit(talloc.allocator());
    for (mesh.faces) |face| try testing.expect(face.status == .ok and !face.spikes_pruned);
}

test "apart: the two arcs of a thin crescent are cut over one another's points, not doubled until its wall is right" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var discs: [2]Body = undefined;
    var made: usize = 0;
    defer for (discs[0..made]) |*d| d.deinit();
    for (&discs, [_]f64{ 10, 10.02 }, [_]f64{ 0, 0.05 }) |*disc, r, x| {
        const rim: Arc = .{ .from = .{ x, -r }, .way = 0, .r = r };
        disc.* = try bodyOf(&.{ rim.edge(0, std.math.pi), rim.edge(std.math.pi, 2 * std.math.pi) }, &diag);
        made += 1;
    }
    var crescent = try sketch.boolean(talloc.allocator(), &.{ &discs[0], &discs[1] }, .difference, .{}, &diag);
    defer crescent.deinit();
    var body = try sweep.extrude(talloc.allocator(), &crescent, .{ 0, 0, 5 }, .{}, &diag);
    defer body.deinit();
    var mesh = try tessellate.tessellate(talloc.allocator(), &body, .{ .segments = 12 }, .{}, &diag);
    defer mesh.deinit(talloc.allocator());
    errdefer std.debug.print("{d} triangles\n", .{mesh.triangles.len});
    // 92; doubled, 468
    try testing.expect(mesh.walls_off == null and mesh.triangles.len < 200);
}
