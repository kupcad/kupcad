//! The arcs either side of a thin wall's end (`edges.Twins`): which two are, and that both are cut
//! at one another's places wherever a chord of the one could reach the other.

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
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const OutlineEdge = primitives.OutlineEdge;

const tol = tolerance.Tolerance.fromZone(1e-5);
const DEGREE: f64 = std.math.pi / 180.0;
/// How near a ray through a point of the one arc a point of the other is on it, as an angle.
const ON_RAY: f64 = 1e-9;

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

test "twins: two arcs that leave a vertex within 45° curving one way, the centre of the tighter well inside the flatter's circle" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const flat: Arc = .{ .way = 0, .r = 10 };
    const Case = struct { other: Arc, twins: bool };
    for ([_]Case{
        .{ .other = .{ .way = 30 * DEGREE, .r = 4 }, .twins = true },
        .{ .other = .{ .way = 60 * DEGREE, .r = 4 }, .twins = false },
        .{ .other = .{ .way = 30 * DEGREE, .r = 4, .left = false }, .twins = false },
        .{ .other = .{ .way = 5 * DEGREE, .r = 3 }, .twins = true },
        // From a centre beside the flatter's circle, one ray may meet that twice
        .{ .other = .{ .way = 5 * DEGREE, .r = 0.05 }, .twins = false },
    }) |case| {
        errdefer std.debug.print("{any}\n", .{case.other});
        var body = try bodyOf(&.{ flat.edge(0, 0.6), line(flat.at(0.6), case.other.at(0.5)), case.other.edge(0.5, 0) }, &diag);
        defer body.deinit();
        var twins: std.ArrayList(edges.Twins) = .empty;
        defer twins.deinit(talloc.allocator());
        try edges.twinsOf(talloc.allocator(), &body, &twins);
        try testing.expectEqual(@as(usize, @intFromBool(case.twins)), twins.items.len);
        if (case.twins) try testing.expectEqual(case.other.r, body.geometry.curve(body.edge(types.EdgeIndex.of(twins.items[0].tight.edge)).curve).circle.r);
    }
}

/// The angles round `centre` of the points of the edges on circles of radius `r`, their ends among
/// them: a circle is split at its seam.
fn anglesOf(body: *const Body, points: *const edges.EdgePoints, r: f64, centre: Vec2, zero: f64, out: *std.ArrayList(f64)) !void {
    for (body.edges.items, 0..) |e, i| {
        const curve = body.geometry.curve(e.curve);
        if (curve != .circle or curve.circle.r != r) continue;
        for (points.of(types.EdgeIndex.of(i))) |p| try out.append(talloc.allocator(), @mod(std.math.atan2(p[1] - centre[1], p[0] - centre[0]) - zero, 2 * std.math.pi));
    }
    std.mem.sort(f64, out.items, {}, std.sort.asc(f64));
}

/// Every point of the arcs of radius `flat` before the angle `far` round the centre of `tight`, from
/// its start, has one of `tight` on its ray, and there are `least` or more.
fn expectCutAlike(body: *const Body, points: *const edges.EdgePoints, tight: Arc, flat: f64, far: f64, least: usize) !void {
    const c = tight.centre();
    const zero = std.math.atan2(tight.from[1] - c[1], tight.from[0] - c[0]);
    var own: std.ArrayList(f64) = .empty;
    defer own.deinit(talloc.allocator());
    var its: std.ArrayList(f64) = .empty;
    defer its.deinit(talloc.allocator());
    try anglesOf(body, points, tight.r, c, zero, &own);
    try anglesOf(body, points, flat, c, zero, &its);
    errdefer std.debug.print("own {any}\nits {any}\n", .{ own.items, its.items });
    // Round the other way the angles run down from a whole turn
    var asked: usize = 0;
    for (its.items) |angle| {
        const on = if (tight.left) angle else 2 * std.math.pi - angle;
        if (on >= far) continue;
        asked += 1;
        for (own.items) |x| {
            if (@abs(x - angle) <= ON_RAY) break;
        } else return error.TestUnexpectedResult;
    }
    try testing.expect(asked >= least);
}

/// No chord of one circle passes through a chord of another: the polylines meet at the vertices alone.
fn expectApart(body: *const Body, points: *const edges.EdgePoints) !void {
    for (body.edges.items, 0..) |e, i| for (body.edges.items[i + 1 ..], i + 1..) |f, j| {
        const a = body.geometry.curve(e.curve);
        const b = body.geometry.curve(f.curve);
        if (a != .circle or b != .circle or e.curve.eql(f.curve)) continue;
        const its = points.of(types.EdgeIndex.of(i));
        const others = points.of(types.EdgeIndex.of(j));
        for (its[0 .. its.len - 1], its[1..]) |p, q| for (others[0 .. others.len - 1], others[1..]) |s, u| {
            if (side(p, q, s) * side(p, q, u) < 0 and side(s, u, p) * side(s, u, q) < 0) {
                std.debug.print("circles of radius {d} and {d} cross: {any} {any}, {any} {any}\n", .{ a.circle.r, b.circle.r, p, q, s, u });
                return error.TestUnexpectedResult;
            }
        };
    };
}

/// Which side of the line from `p` to `q` the point `s` is on: 0 on it to rounding.
fn side(p: Vec3, q: Vec3, s: Vec3) f64 {
    const across = (q[0] - p[0]) * (s[1] - p[1]) - (q[1] - p[1]) * (s[0] - p[0]);
    return if (@abs(across) <= 1e-12 * vec.distance(p, q)) 0 else std.math.sign(across);
}

fn cutAsTwins(body: *const Body, pairs: usize, diag: *Diagnostics) !edges.EdgePoints {
    var twins: std.ArrayList(edges.Twins) = .empty;
    defer twins.deinit(talloc.allocator());
    try edges.twinsOf(talloc.allocator(), body, &twins);
    try testing.expectEqual(pairs, twins.items.len);
    for (twins.items) |*pair| pair.matched = true;
    return edges.discretizeRefined(talloc.allocator(), body, .{ .segments = 40 }, null, twins.items, .none, null, diag);
}

test "twins: an arc is cut at the places of its twin on every piece of the twin's circle" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // Nowhere farther from the flatter than its chords bow
    const tight: Arc = .{ .way = 0.1 * DEGREE, .r = 9.99 };
    const flat: Arc = .{ .way = 0, .r = 10 };
    // The flatter's circle in three pieces, as a seam or a boolean leaves it
    var body = try bodyOf(&.{ flat.edge(0, 0.2), flat.edge(0.2, 0.5), flat.edge(0.5, 0.8), line(flat.at(0.8), tight.at(1.2)), tight.edge(1.2, 0) }, &diag);
    defer body.deinit();
    var points = try cutAsTwins(&body, 1, &diag);
    defer points.deinit(talloc.allocator());
    try expectCutAlike(&body, &points, tight, flat.r, 0.7, 8);
    try expectApart(&body, &points);
}

test "twins: two arcs are cut alike only where their chords could meet" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const flat: Arc = .{ .way = 0, .r = 10 };
    for ([_]f64{ 0.01, 0.1, 1, 8, 30, 44 }) |way| for ([_]f64{ 1, 4, 6, 9, 9.9, 9.999 }) |r| {
        errdefer std.debug.print("{d}° r {d}\n", .{ way, r });
        const tight: Arc = .{ .way = way * DEGREE, .r = r };
        var body = try bodyOf(&.{ flat.edge(0, 0.8), line(flat.at(0.8), tight.at(1.2)), tight.edge(1.2, 0) }, &diag);
        defer body.deinit();
        var points = try cutAsTwins(&body, 1, &diag);
        defer points.deinit(talloc.allocator());
        try expectApart(&body, &points);
    };
}

/// The circles of the test below, each crossing every other.
const RING = 9;

test "twins: circles that cross one another in a ring hand on no more places than their chords need (find sr)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The nightly's drawing of circles, 2026-12-30: 12,600 points on one arc and a minute's mesh
    var circles: [RING][2]OutlineEdge = undefined;
    var contours: [RING][]const OutlineEdge = undefined;
    for (&circles, &contours, 0..) |*circle, *contour, k| {
        const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / RING;
        const arc: Arc = .{ .from = .{ @cos(turn), @sin(turn) }, .way = 0, .r = 10 + 0.05 * @as(f64, @floatFromInt(k)) };
        circle.* = .{ arc.edge(0, std.math.pi), arc.edge(std.math.pi, 2 * std.math.pi) };
        contour.* = circle;
    }
    var body = try primitives.outlines(talloc.allocator(), tol, &contours, &diag);
    defer body.deinit();
    var plain = try edges.discretize(talloc.allocator(), &body, .{ .segments = 40 }, &diag);
    defer plain.deinit(talloc.allocator());
    var twins: std.ArrayList(edges.Twins) = .empty;
    defer twins.deinit(talloc.allocator());
    try edges.twinsOf(talloc.allocator(), &body, &twins);
    try testing.expect(twins.items.len >= RING);
    for (twins.items) |*pair| pair.matched = true;
    var points = try edges.discretizeRefined(talloc.allocator(), &body, .{ .segments = 40 }, null, twins.items, .none, null, &diag);
    defer points.deinit(talloc.allocator());
    errdefer std.debug.print("{d} points, {d} with no arc matched, {d} pairs\n", .{ points.points.len, plain.points.len, twins.items.len });
    try testing.expect(points.points.len <= 2 * plain.points.len);
    try expectApart(&body, &points);
}

test "twins: an arc with a twin at each end hands the places of the one on to the other" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const flat: Arc = .{ .way = 0, .r = 10 };
    const first: Arc = .{ .way = 8 * DEGREE, .r = 6 };
    // From the far end back, inside too
    const last: Arc = .{ .from = flat.at(1), .way = 1 + std.math.pi - 8 * DEGREE, .r = 5, .left = false };
    var body = try bodyOf(&.{ flat.edge(0, 1), last.edge(0, 1.4), line(last.at(1.4), first.at(1.3)), first.edge(1.3, 0) }, &diag);
    defer body.deinit();
    var points = try cutAsTwins(&body, 2, &diag);
    defer points.deinit(talloc.allocator());
    try expectApart(&body, &points);
}
