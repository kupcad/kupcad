//! The gap between solids on their exact geometry: boxes apart along an axis and across a
//! corner, a box and a cylinder (the exact gap, not the polygons'), two spheres, a pin in
//! a hollow, touching and crossing solids, the search cap; and the triangle and segment
//! distances the search and the overlap rules stand on, against brute force.

const std = @import("std");
const talloc = @import("../test_alloc.zig");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const tessellate = @import("../mesh/tessellate.zig");
const distance = @import("distance.zig");
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
const CLOSE = 1e-7;
/// Find im's two edges (`overlap.nearest`'s pair): one sloping 2e-9 over its length 2, the
/// other parallel to it to rounding (the solve's denominator rounds to 0) under one half,
/// their nearest points the second's inner end (its second) and the first's middle.
const IM_FIRST = [2]Vec3{ .{ 2.000019998000057, 4.000019999999943, 2.5 }, .{ 4.000019998000057, 4.0000200019999435, 2.5 } };
const IM_SECOND = [2]Vec3{ .{ 4.000019999000077, 3.9999800000000567, 2.5 }, .{ 3.000020000000057, 3.9999800000000567, 2.5 } };
/// Their least distance: the second's inner end against the first.
const IM_LEAST: f64 = 4.000099988665795e-5;
/// Segments drawn against brute force, and the samples along each.
const SEGMENT_PAIRS: usize = 300;
const SEGMENT_SAMPLES: usize = 200;
/// How far a parallel pair's second segment starts from the first's start, at most along
/// each axis, and how far its end is tilted off parallel for a nearly parallel pair.
const SEGMENT_OFFSET: f64 = 1e-4;
const SEGMENT_TILT: f64 = 1e-9;
/// The rounding a segment distance may lie above brute force or its points' distance by.
const SEGMENT_CLOSE: f64 = 1e-12;
/// Arcs in parallel planes drawn against brute force, the samples along each, and how far
/// below the samples' least the exact one may lie (a sample's step's bow and offset).
const ARC_PAIRS: usize = 150;
const ARC_SAMPLES: usize = 4000;
const ARC_SLACK: f64 = 2e-3;

/// A body moved by `offset`, with its mesh at `resolution`.
const Meshed = struct {
    body: Body,
    mesh: tessellate.Mesh,
    resolution: tolerance.Resolution,

    fn of(body: Body, offset: Vec3, resolution: tolerance.Resolution) !Meshed {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var original = body;
        defer original.deinit();
        var moved = try transform.transform(talloc.allocator(), &original, &mat.Affine.translate(offset), .{}, &diag);
        errdefer moved.deinit();
        const mesh = try tessellate.tessellate(talloc.allocator(), &moved, resolution, .{}, &diag);
        return .{ .body = moved, .mesh = mesh, .resolution = resolution };
    }

    fn deinit(self: *Meshed) void {
        self.mesh.deinit(talloc.allocator());
        self.body.deinit();
    }

    fn part(self: *const Meshed) distance.Part {
        return .{ .body = &self.body, .mesh = &self.mesh, .resolution = self.resolution };
    }
};

fn gap(a: *const Meshed, b: *const Meshed, search: f64) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return distance.minGap(talloc.allocator(), a.part(), b.part(), search, .{}, &diag);
}

fn box(size: f64, offset: Vec3) !Meshed {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return Meshed.of(try primitives.box(talloc.allocator(), tol, size, size, size, false, &diag), offset, .{});
}

test "distance: boxes apart along an axis, across an edge and a corner; the search caps it; touching and crossing are 0" {
    var a = try box(1, .{ 0, 0, 0 });
    defer a.deinit();
    var b = try box(1, .{ 150, 0, 0 });
    defer b.deinit();
    try testing.expectApproxEqAbs(@as(f64, 149), try gap(&a, &b, 1000), CLOSE);
    try testing.expectEqual(@as(f64, 50), try gap(&a, &b, 50));
    var c = try box(1, .{ 4, 5, 0 });
    defer c.deinit();
    try testing.expectApproxEqAbs(@as(f64, 5), try gap(&a, &c, 100), CLOSE);
    var d = try box(1, .{ 3, 3, 3 });
    defer d.deinit();
    try testing.expectApproxEqAbs(@sqrt(12.0), try gap(&a, &d, 100), CLOSE);
    var touching = try box(1, .{ 1, 0, 0 });
    defer touching.deinit();
    try testing.expectEqual(@as(f64, 0), try gap(&a, &touching, 100));
    var crossing = try box(1, .{ 0.5, 0, 0 });
    defer crossing.deinit();
    try testing.expectEqual(@as(f64, 0), try gap(&a, &crossing, 100));
}

test "distance: curved parts on their exact surfaces, not their polygons" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A cylinder of radius 3 beside a box 2 away from its axis's nearest polygon side: at
    // 7 a turn the polygon's flat is r·cos(π/7) from the axis, the circle r
    const coarse: tolerance.Resolution = .{ .segments = 7 };
    var cyl = try Meshed.of(try primitives.cylinder(talloc.allocator(), tol, 3, 5, false, &diag), .{ 0, 0, 0 }, coarse);
    defer cyl.deinit();
    var b = try Meshed.of(try primitives.box(talloc.allocator(), tol, 2, 2, 2, false, &diag), .{ -6, -1, 1 }, coarse);
    defer b.deinit();
    try testing.expectApproxEqAbs(@as(f64, 1), try gap(&cyl, &b, 100), CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 1), try gap(&b, &cyl, 100), CLOSE);
    // Two spheres: centre distance less the radii
    var s1 = try Meshed.of(try primitives.sphere(talloc.allocator(), tol, 2, &diag), .{ 0, 0, 0 }, .{});
    defer s1.deinit();
    var s2 = try Meshed.of(try primitives.sphere(talloc.allocator(), tol, 1, &diag), .{ 3, 4, 2 }, .{});
    defer s2.deinit();
    try testing.expectApproxEqAbs(@sqrt(29.0) - 3, try gap(&s1, &s2, 100), CLOSE);
    // A cylinder's flat cap above a sphere
    var cap = try Meshed.of(try primitives.cylinder(talloc.allocator(), tol, 1, 1, false, &diag), .{ 0.3, 0.2, 2.5 }, .{});
    defer cap.deinit();
    try testing.expectApproxEqAbs(@as(f64, 0.5), try gap(&s1, &cap, 100), CLOSE);
    // A small sphere inside a big one: the gap between their surfaces
    var inner = try Meshed.of(try primitives.sphere(talloc.allocator(), tol, 0.5, &diag), .{ 0.5, 0, 0 }, .{});
    defer inner.deinit();
    try testing.expectApproxEqAbs(@as(f64, 1), try gap(&s1, &inner, 100), CLOSE);
}

test "distance: the triangle distances against brute force on random pairs" {
    var prng = std.Random.DefaultPrng.init(0xd157);
    const random = prng.random();
    for (0..300) |_| {
        var a: [3]Vec3 = undefined;
        var b: [3]Vec3 = undefined;
        for (&a) |*p| p.* = .{ random.float(f64) * 4, random.float(f64) * 4, random.float(f64) * 4 };
        for (&b) |*p| p.* = .{ random.float(f64) * 4 + 1, random.float(f64) * 4, random.float(f64) * 4 };
        const near = distance.triangleTriangle(a, b);
        // Brute force over barycentric grids: never below the answer (but within a grid
        // cell of it)
        const n = 40;
        var brute = std.math.inf(f64);
        for (0..n + 1) |i| for (0..n + 1 - i) |j| {
            const u = @as(f64, @floatFromInt(i)) / n;
            const v = @as(f64, @floatFromInt(j)) / n;
            const p = vec.add(vec.add(vec.scale(a[0], 1 - u - v), vec.scale(a[1], u)), vec.scale(a[2], v));
            const q = distance.closestOnTriangle(p, b);
            brute = @min(brute, vec.distance(p, q));
        };
        try testing.expect(near.distance <= brute + SEGMENT_CLOSE);
        try testing.expect(brute - near.distance <= 0.25);
        try testing.expectApproxEqAbs(near.distance, vec.distance(near.p, near.q), 1e-12);
    }
}

test "distance: two segments parallel to rounding are measured at their nearest ends, whichever end each starts at, whichever is given first, mirrored alike" {
    // Find im: RTCD's solve, its denominator rounded to 0, took the first segment's start
    // and measured from there, 4.0002e-5 from the second's outer end instead of 4.0001e-5
    // from its inner one, by which end the edge started at
    const mirrors = [_]mat.Affine{ mat.Affine.identity, mat.Affine.mirror(vec.X3), mat.Affine.mirror(vec.Y3), mat.Affine.mirror(vec.Z3) };
    for (mirrors) |m| {
        const a = [2]Vec3{ m.point(IM_FIRST[0]), m.point(IM_FIRST[1]) };
        const b = [2]Vec3{ m.point(IM_SECOND[0]), m.point(IM_SECOND[1]) };
        for (0..8) |order| {
            const x = if (order & 1 == 0) a else .{ a[1], a[0] };
            const y = if (order & 2 == 0) b else .{ b[1], b[0] };
            const near = if (order & 4 == 0) distance.segmentSegment(x[0], x[1], y[0], y[1]) else distance.segmentSegment(y[0], y[1], x[0], x[1]);
            errdefer std.debug.print("mirror {any}, order {d}: {any}\n", .{ m, order, near });
            try testing.expectEqual(IM_LEAST, near.distance);
            // The nearest point of the second segment its inner end
            const on_second = if (order & 4 == 0) near.q else near.p;
            try testing.expectEqual(b[1], on_second);
            try testing.expectEqual(near.distance, vec.distance(near.p, near.q));
        }
    }
}

test "distance: the segment distances against brute force on random pairs, crossing, skew, parallel and nearly parallel" {
    var prng = std.Random.DefaultPrng.init(0x5e65);
    const random = prng.random();
    for (0..SEGMENT_PAIRS) |k| {
        const p1: Vec3 = .{ random.float(f64) * 4, random.float(f64) * 4, random.float(f64) * 4 };
        const q1: Vec3 = .{ random.float(f64) * 4, random.float(f64) * 4, random.float(f64) * 4 };
        // Two in three the second segment parallel to the first, one of them nearly
        // (`SEGMENT_TILT` off), shifted
        const parallel = k % 3 != 0;
        const off: Vec3 = .{ random.float(f64) * 2 - 1, random.float(f64) * 2 - 1, random.float(f64) * 2 - 1 };
        const p2 = if (parallel) vec.add(p1, vec.scale(off, SEGMENT_OFFSET)) else Vec3{ random.float(f64) * 4, random.float(f64) * 4, random.float(f64) * 4 };
        const along = random.float(f64) * 2 - 0.5;
        const tilt: Vec3 = if (k % 3 == 2) .{ SEGMENT_TILT, -SEGMENT_TILT, 0 } else vec.ZERO3;
        const q2 = if (parallel) vec.add(vec.add(p2, vec.scale(vec.sub(q1, p1), along)), tilt) else Vec3{ random.float(f64) * 4, random.float(f64) * 4, random.float(f64) * 4 };
        const near = distance.segmentSegment(p1, q1, p2, q2);
        // Brute force: samples of each against the other's nearest point (its ends among
        // them, where a parallel pair is nearest), never below the answer to rounding
        var brute = std.math.inf(f64);
        for (0..SEGMENT_SAMPLES + 1) |i| {
            const u = @as(f64, @floatFromInt(i)) / SEGMENT_SAMPLES;
            const on_first = vec.lerp(p1, q1, u);
            const on_second = vec.lerp(p2, q2, u);
            brute = @min(brute, vec.distance(on_first, distance.segmentSegment(p2, q2, on_first, on_first).p));
            brute = @min(brute, vec.distance(on_second, distance.segmentSegment(p1, q1, on_second, on_second).p));
        }
        errdefer std.debug.print("pair {d}: {any} {any} {any} {any}: {any}, brute {e}\n", .{ k, p1, q1, p2, q2, near, brute });
        try testing.expect(near.distance <= brute + SEGMENT_CLOSE);
        try testing.expectApproxEqAbs(near.distance, vec.distance(near.p, near.q), SEGMENT_CLOSE);
        // Either order, either direction: the same to the last bit
        try testing.expectEqual(near.distance, distance.segmentSegment(q2, p2, q1, p1).distance);
    }
}

/// A random arc in the plane `z = height`: its centre within 2 of the origin, its radius
/// from 0.2 to 1.7, its normal up or down, its range a random start and sweep (whole turns
/// among them).
fn randomArc(random: std.Random, height: f64) distance.Arc {
    const up = random.boolean();
    const turn = random.float(f64) * 2 * std.math.pi;
    const x: Vec3 = .{ @cos(turn), @sin(turn), 0 };
    const y: Vec3 = if (up) .{ -@sin(turn), @cos(turn), 0 } else .{ @sin(turn), -@cos(turn), 0 };
    const from = (random.float(f64) - 0.5) * 4 * std.math.pi;
    const sweep = if (random.uintLessThan(u8, 5) == 0) 2 * std.math.pi else random.float(f64) * 2 * std.math.pi;
    return .{ .circle = .{ .c = .{ (random.float(f64) - 0.5) * 4, (random.float(f64) - 0.5) * 4, height }, .x = x, .y = y, .r = 0.2 + random.float(f64) * 1.5 }, .from = from, .to = from + sweep };
}

fn arcSample(a: distance.Arc, k: usize) Vec3 {
    return a.circle.eval(a.from + (a.to - a.from) * @as(f64, @floatFromInt(k)) / ARC_SAMPLES);
}

test "distance: an arc and a segment or another arc in parallel planes, against brute force; askew, unmeasured" {
    talloc.begin();
    defer talloc.end();
    // `overlap.nearest`'s closed forms (the audit of curved edges): never above the samples'
    // least, and within their step of it
    var prng = std.Random.DefaultPrng.init(0xa2c5);
    const random = prng.random();
    for (0..ARC_PAIRS) |_| {
        const h = (random.float(f64) - 0.5) * 0.2;
        const a = randomArc(random, 0);
        const b = randomArc(random, h);
        const p: Vec3 = .{ (random.float(f64) - 0.5) * 4, (random.float(f64) - 0.5) * 4, h };
        const q: Vec3 = .{ (random.float(f64) - 0.5) * 4, (random.float(f64) - 0.5) * 4, h };
        var arcs = std.math.inf(f64);
        var segment = std.math.inf(f64);
        for (0..ARC_SAMPLES + 1) |i| {
            const pa = arcSample(a, i);
            for (0..ARC_SAMPLES / 40 + 1) |j| arcs = @min(arcs, vec.distance(pa, arcSample(b, j * 40)));
            segment = @min(segment, vec.distance(pa, vec.lerp(p, q, @as(f64, @floatFromInt(i)) / ARC_SAMPLES)));
            segment = @min(segment, vec.distance(a.nearest(vec.lerp(p, q, @as(f64, @floatFromInt(i)) / ARC_SAMPLES)), vec.lerp(p, q, @as(f64, @floatFromInt(i)) / ARC_SAMPLES)));
        }
        // The second arc's every sample against the first's nearest point too
        for (0..ARC_SAMPLES + 1) |j| arcs = @min(arcs, vec.distance(arcSample(b, j), a.nearest(arcSample(b, j))));
        const exact_arcs = distance.arcArc(a, b).?;
        const exact_segment = distance.arcSegment(a, p, q).?;
        try testing.expect(exact_arcs <= arcs + SEGMENT_CLOSE and exact_arcs >= arcs - ARC_SLACK);
        try testing.expect(exact_segment <= segment + SEGMENT_CLOSE and exact_segment >= segment - ARC_SLACK);
    }
    // Askew: a segment rising off the arc's plane, an arc in a plane at an angle
    const flat = randomArc(random, 0);
    try testing.expectEqual(@as(?f64, null), distance.arcSegment(flat, .{ 0, 0, 0 }, .{ 1, 0, 1e-3 }));
    var tilted = flat;
    tilted.circle.y = vec.normalized(.{ flat.circle.y[0], flat.circle.y[1], 1e-3 }).?;
    tilted.circle.x = vec.normalized(vec.cross(tilted.circle.y, vec.cross(flat.circle.x, flat.circle.y))).?;
    try testing.expectEqual(@as(?f64, null), distance.arcArc(flat, tilted));
}
