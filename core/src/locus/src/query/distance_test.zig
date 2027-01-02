//! The gap between solids on their exact geometry: boxes apart along an axis and across a
//! corner, a box and a cylinder (the exact gap, not the polygons'), two spheres, a pin in
//! a hollow, touching and crossing solids, the search cap; and the triangle and segment
//! distances the search and the overlap rules stand on, against brute force.

const std = @import("std");
const talloc = @import("../test_alloc.zig");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const curves = @import("../geometry/curves.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const sweeps = @import("../construct/sweep.zig");
const sweep_test = @import("../construct/sweep_test.zig");
const bruteDistance = @import("../geometry/curves_test.zig").bruteDistance;
const tessellate = @import("../mesh/tessellate.zig");
const test_exact = @import("../test_exact.zig");
const distance = @import("distance.zig");
const canonical = @import("../geometry/canonical.zig");
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
const CLOSE = 1e-7;
/// Find im's two edges (`overlap.nearest`'s pair): one sloping 2e-9 over its length 2, the
/// other parallel to it to rounding (the solve's denominator rounds to 0) under one half,
/// their nearest points the second's inner end (its second) and the first's middle.
const IM_FIRST = [2]Vec3{ .{ 2.000019998000057, 4.000019999999943, 2.5 }, .{ 4.000019998000057, 4.0000200019999435, 2.5 } };
const IM_SECOND = [2]Vec3{ .{ 4.000019999000077, 3.9999800000000567, 2.5 }, .{ 3.000020000000057, 3.9999800000000567, 2.5 } };
/// The lengths and widths of the thin triangles a point's distance is read from, the draws
/// of each, and what each distance is good to, in zones (find D6).
const THIN_LONG = [_]f64{ 1e3, 1e4, 1e5, 1e6 };
const THIN_WIDE = [_]f64{ 1e-4, 1e-2, 1 };
const THIN_CASES = 60;
const THIN_CLOSE = 1e-3;
/// Their least distance: the second's inner end against the first.
const IM_LEAST: f64 = 4.000099988665795e-5;
/// Segments drawn against brute force, and the samples along each.
const SEGMENT_PAIRS: usize = 300;
const SEGMENT_SAMPLES: usize = 200;
/// Troughs half an ellipse round, their semi-axes, and where in them the ball of `BALL` is, over
/// either: nearer the half of the ellipse that is not there.
const TROUGHS = [_][2]f64{ .{ 2, 1 }, .{ 3, 2.5 }, .{ 20, 4 } };
const IN_TROUGH = [_][2]f64{ .{ 0, 0.1 }, .{ 0.15, 0.1 }, .{ -0.1, 0.05 } };
const BALL: f64 = 0.02;
/// Large circles a short segment lies over, its lengths in zones, and the segments asked of each.
const OVER_RADII = [_]f64{ 1e3, 5e4, 1e6 };
const OVER_LONG = [_]f64{ 2, 10, 100 };
const OVER_PAIRS = 200;
/// Circles a segment is asked along the axis of: a hole of 1.9 zones across, and larger.
const AXIS_RADII = [_]f64{ 0.95e-5, 1e-3, 1, 250 };
/// How far a parallel pair's second segment starts from the first's start, at most along
/// each axis, and how far its end is tilted off parallel for a nearly parallel pair.
const SEGMENT_OFFSET: f64 = 1e-4;
const SEGMENT_TILT: f64 = 1e-9;
/// Pairs of arcs nearest a quarter turn from where their angles start.
const QUARTER_PAIRS: usize = 300;
/// The rounding a segment distance may lie above brute force or its points' distance by.
const SEGMENT_CLOSE: f64 = 1e-12;
/// Arcs in parallel planes drawn against brute force, the samples along each, and how far
/// below the samples' least the exact one may lie (a sample's step's bow and offset).
const ARC_PAIRS: usize = 150;
const ARC_SAMPLES: usize = 4000;
const ARC_SLACK: f64 = 2e-3;
/// The arcs askew: pairs of whole circles and of arcs, in planes at an angle from
/// `ASKEW_LEAST` of a radian up, the sizes and distances from a few zones up; and how near the
/// least of `ASKEW_SAMPLES` places of the one, each polished along it, the answer is.
const ASKEW_PAIRS: usize = 400;
const ASKEW_SAMPLES: usize = 256;
const ASKEW_POLISH: usize = 60;
const ASKEW_LEAST: f64 = 1e-7;
const ASKEW_CLOSE: f64 = 1e-11;
/// Circles beside a circle of each of these radii, their own from as large down by as many
/// decades (from a kilometre to a zone, in millimetres), the pairs drawn of each, and how near
/// the search's answer theirs is, over the larger radius: a few roundings of a coordinate.
const RATIO_RADII = [_]f64{ 1, 1e4 };
const RATIO_DECADES: usize = 9;
const RATIO_PAIRS: usize = 24;
const RATIO_CLOSE: f64 = 1e-15;
/// Segments far longer than the circle they pass, the circles' radii in zones, the pairs drawn
/// of each kind (`LongPass`), and how near a search about the circle the answer is, over the
/// segment's length and the radius: a rounding or two of a coordinate.
const LONG_LENGTHS = [_]f64{ 1, 100, 1e4 };
const LONG_RADII = [_]f64{ 1.05, 3, 100, 1e4 };
const LONG_PAIRS: usize = 12;
const LONG_CLOSE: f64 = 1e-15;
/// How far the search's own last step is from the least, over what it searched, at most.
const LONG_POLISHED: f64 = 1e-12;
const LongPass = enum { askew, from_its_end, past_its_end, through_the_axis, along_the_axis, level, in_the_plane, nearly_level, tangent, through_the_circle, halved_by_the_centre };

/// A body moved, with its mesh at `resolution`.
const Meshed = struct {
    body: Body,
    mesh: tessellate.Mesh,
    resolution: tolerance.Resolution,

    fn of(body: Body, offset: Vec3, resolution: tolerance.Resolution) !Meshed {
        return moved(body, &mat.Affine.translate(offset), resolution);
    }

    fn moved(body: Body, move: *const mat.Affine, resolution: tolerance.Resolution) !Meshed {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var original = body;
        defer original.deinit();
        var placed = try transform.transform(talloc.allocator(), &original, move, .{}, &diag);
        errdefer placed.deinit();
        const mesh = try tessellate.tessellate(talloc.allocator(), &placed, resolution, .{}, &diag);
        return .{ .body = placed, .mesh = mesh, .resolution = resolution };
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

test "distance: a ball in a trough half an ellipse round, swept or turned, is as far from its bottom as it is over it, not as from its rims, the ellipse's nearest place on the half that is not there" {
    const moves = [_]mat.Affine{ mat.Affine.identity, mat.Affine.rotate(vec.normalized(.{ 1, 2, -0.5 }).?, 1.1), mat.Affine.mirror(vec.X3) };
    for (TROUGHS) |semi| for (IN_TROUGH) |share| for (moves) |move| for ([_]bool{ false, true }) |turned| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("semi-axes {any}, the ball at {any}, turned {}: {f}\n", .{ semi, share, turned, diag });
        // The lower half, from its right end round to its left, the solid under it
        const out: f64 = 3 * semi[0];
        const half: curves.Curve = .{ .ellipse = .{ .c = .{ out, 0, 0 }, .x = vec.X3, .y = .{ 0, -1, 0 }, .a = semi[0], .b = semi[1] } };
        const centre: Vec3 = .{ out + share[0] * semi[0], share[1] * semi[1], 0 };
        var sheet = try sweep_test.arcSheet(half, 0, std.math.pi, &.{ .{ out - semi[0], -3 * semi[1], 0 }, .{ out + semi[0], -3 * semi[1], 0 } }, &diag);
        defer sheet.deinit();
        const long = 8 * semi[1];
        const solid = if (turned) try sweeps.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 1.5 * std.math.pi, .{}, &diag) else try sweeps.extrude(talloc.allocator(), &sheet, .{ 0, 0, long }, .{}, &diag);
        // Off the turned trough's ends, its ball a quarter turn on
        const over: mat.Affine = if (turned) mat.Affine.rotate(vec.Y3, 0.5 * std.math.pi) else mat.Affine.translate(.{ 0, 0, long / 2 });
        var trough = try Meshed.moved(solid, &move, .{});
        defer trough.deinit();
        const at = move.compose(&mat.Affine.translate(over.point(centre)));
        var ball = try Meshed.moved(try primitives.sphere(talloc.allocator(), tol, BALL, &diag), &at, .{});
        defer ball.deinit();
        const want = bruteDistance(half, 0, std.math.pi, centre, 512) - BALL;
        try testing.expectApproxEqAbs(want, try gap(&trough, &ball, 1000), CLOSE);
        try testing.expectApproxEqAbs(want, try gap(&ball, &trough, 1000), CLOSE);
    };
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

test "distance: a point over a long thin triangle is as far from it as it lies over it, not by a normal rounded from the corner given first (find D6)" {
    // Crossed at a far corner, 1e5 long and 1e-4 wide: up to 58 zones off
    var prng = std.Random.DefaultPrng.init(0xd6);
    const random = prng.random();
    for (THIN_LONG) |long| for (THIN_WIDE) |wide| for (0..THIN_CASES) |_| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = mat.Affine.rotate(axis, 3 * random.float(f64));
        const u = random.float(f64);
        // Over the middle of the triangle's width where it stands
        const t = [3]Vec3{ m.point(.{ 0, 0, 0 }), m.point(.{ long, 0, 0 }), m.point(.{ long * u, wide, 0 }) };
        const high = 4e-5 * random.float(f64);
        const s = 0.1 + 0.8 * random.float(f64);
        const across = wide * (if (s < u) s / u else (1 - s) / (1 - u));
        const p = m.point(.{ long * s, across / 2, high });
        for ([_][3]usize{ .{ 0, 1, 2 }, .{ 1, 2, 0 }, .{ 2, 1, 0 } }) |order| {
            const got = vec.distance(p, distance.closestOnTriangle(p, .{ t[order[0]], t[order[1]], t[order[2]] }));
            // The coordinates' own rounding, 1e-10 at 1e6, is under it
            if (!(@abs(got - high) <= THIN_CLOSE * tol.zone)) {
                std.debug.print("{any} {any} {any}: {e} for {e}\n", .{ t, order, p, got, high });
                return error.TestUnexpectedResult;
            }
        }
    };
}

test "distance: the place two triangles cross at is on both, however long and thin they are, whichever corner is first (find on)" {
    var prng = std.Random.DefaultPrng.init(0x6f6e);
    const random = prng.random();
    for (THIN_LONG) |long| for (THIN_WIDE) |wide| for (0..THIN_CASES) |_| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = mat.Affine.rotate(axis, 3 * random.float(f64));
        const u = random.float(f64);
        const t = [3]Vec3{ m.point(.{ 0, 0, 0 }), m.point(.{ long, 0, 0 }), m.point(.{ long * u, wide, 0 }) };
        const s = 0.1 + 0.8 * random.float(f64);
        const across = wide * (if (s < u) s / u else (1 - s) / (1 - u));
        const at: Vec3 = .{ long * s, across / 2, 0 };
        // One side of the other triangle goes through the middle of the first's width there
        const way: Vec3 = .{ 0.02 * random.floatNorm(f64) * wide, 0.1 * wide * (random.float(f64) - 0.5), 0.5 + random.float(f64) };
        const o = [3]Vec3{ m.point(vec.addScaled(at, way, -random.float(f64) - 0.1)), m.point(vec.addScaled(at, way, random.float(f64) + 0.1)), m.point(vec.add(at, .{ 0, 30 * wide, 9 })) };
        for ([_][3]usize{ .{ 0, 1, 2 }, .{ 1, 2, 0 }, .{ 2, 1, 0 } }) |order| {
            const near = distance.triangleTriangle(.{ t[order[0]], t[order[1]], t[order[2]] }, o);
            try testing.expectEqual(@as(f64, 0), near.distance);
            const off: f64 = @floatCast(@max(@abs(test_exact.height(t, near.p)), @abs(test_exact.height(o, near.p))));
            if (!(off <= THIN_CLOSE * tol.zone)) {
                std.debug.print("{any} {any} {any}: {e} off\n", .{ t, order, o, off });
                return error.TestUnexpectedResult;
            }
        }
    };
}

test "distance: a segment beyond another's line is farther from it than that, near the origin and far out, nearly parallel, short or a point" {
    var prng = std.Random.DefaultPrng.init(0x9a17);
    const random = prng.random();
    const far = 8e-5;
    var beyond: usize = 0;
    var measured_far: usize = 0;
    for (0..200_000) |i| {
        const at: Vec3 = if (i % 2 == 0) @splat(0) else .{ 1e5, -7e4, 3e4 };
        const length = std.math.pow(f64, 10, 4 * random.float(f64) - 4);
        var p: [4]Vec3 = undefined;
        for (&p) |*q| q.* = .{ at[0] + length * random.floatNorm(f64), at[1] + length * random.floatNorm(f64), at[2] + length * random.floatNorm(f64) };
        // The second along the first, about the limit off it
        if (i % 3 == 0) for (p[2..], p[0..2]) |*q, on| {
            q.* = .{ on[0] + 2 * far * random.floatNorm(f64), on[1] + 2 * far * random.floatNorm(f64), on[2] + 2 * far * random.floatNorm(f64) };
        };
        if (i % 7 == 0) p[3] = p[2];
        if (i % 11 == 0) p[1] = p[0];
        const near = distance.segmentSegment(p[0], p[1], p[2], p[3]).distance;
        if (near > far) measured_far += 1;
        if (!distance.beyondLine(p[0], p[1], p[2], p[3], far)) continue;
        beyond += 1;
        try testing.expect(near > far * (1 - 1e-5));
    }
    // It passes over most of what is far, or it would be no use
    try testing.expect(beyond * 10 > measured_far * 7);
}

test "distance: a segment or a circle beyond a circle is farther from its every arc than that, about one axis and beside it, level and leaning, near the origin and far out (find ux)" {
    var prng = std.Random.DefaultPrng.init(0xc13c);
    const random = prng.random();
    const far = 8e-5;
    var beyond = [2]usize{ 0, 0 };
    var measured_far = [2]usize{ 0, 0 };
    for (0..60_000) |i| {
        const at: Vec3 = if (i % 2 == 0) @splat(0) else .{ 1e5, -7e4, 3e4 };
        const turn = mat.Affine.rotate(vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?, 3 * random.float(f64));
        const size = std.math.pow(f64, 10, 4 * random.float(f64) - 3);
        const hair = 3 * far * random.floatNorm(f64);
        // Each about one axis or beside it, its radius the other's by a hair or its own
        var circles: [2]curves.Circle = undefined;
        for (&circles, 0..) |*c, k| {
            const aside = if (k == 1 and i % 3 == 0) size * random.floatNorm(f64) else if (k == 1 and i % 3 == 1) hair else 0;
            const up = if (k == 0) 0 else if (i % 5 < 2) 2 * far * random.floatNorm(f64) else if (i % 5 == 2) size * random.floatNorm(f64) else 0;
            const lean = if (k == 1 and i % 7 == 0) mat.Affine.rotate(.{ 1, 0, 0 }, if (i % 14 == 0) 1e-9 else random.float(f64)) else mat.Affine.identity;
            const r = if (k == 1 and i % 4 != 0) @abs(circles[0].r + if (i % 4 == 1) hair else 0) else size * (0.1 + random.float(f64));
            c.* = .{
                .c = vec.add(at, turn.point(.{ aside, 0, up })),
                .x = turn.vector(lean.vector(.{ 1, 0, 0 })),
                .y = turn.vector(lean.vector(.{ 0, 1, 0 })),
                .r = @max(r, 1e-4),
            };
        }
        const from = 6 * random.float(f64);
        const a: distance.Arc = .{ .circle = circles[0], .from = from, .to = from + 6 * random.float(f64) };
        const b: distance.Arc = .{ .circle = circles[1], .from = from, .to = from + 0.1 + 6 * random.float(f64) };
        // A segment from one place about the second's to another
        const p = b.circle.eval(b.from);
        const q = if (i % 3 == 0) vec.addScaled(p, b.circle.normal(), size) else b.circle.eval(b.to);
        const near = [2]f64{ distance.arcArc(a, b), distance.arcSegment(a, p, q) };
        const passed = [2]bool{ distance.beyondCircles(a.circle, b.circle, far), distance.beyondCircle(a.circle, p, q, far) };
        for (near, passed, 0..) |d, over, k| {
            if (d > far) measured_far[k] += 1;
            if (!over) continue;
            beyond[k] += 1;
            errdefer std.debug.print("case {d}, {s}: {e}, {any}\n", .{ i, if (k == 0) "circles" else "a segment", d, circles });
            try testing.expect(d > far * (1 - 1e-4));
        }
    }
    for (beyond, measured_far) |over, away| try testing.expect(over * 10 > away * 4);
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

test "distance: an arc and a segment or another arc in parallel planes, against brute force" {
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
        const exact_arcs = distance.arcArc(a, b);
        const exact_segment = distance.arcSegment(a, p, q);
        try testing.expect(exact_arcs <= arcs + SEGMENT_CLOSE and exact_arcs >= arcs - ARC_SLACK);
        try testing.expect(exact_segment <= segment + SEGMENT_CLOSE and exact_segment >= segment - ARC_SLACK);
    }
}

/// The least distance from `at(t)`, over `[from, to]`, to `a`: sampled, each sample's
/// neighbourhood searched by thirds.
fn sampledLeast(a: distance.Arc, context: anytype, comptime at: fn (@TypeOf(context), f64) Vec3, from: f64, to: f64) f64 {
    var least = std.math.inf(f64);
    const step = (to - from) / ASKEW_SAMPLES;
    for (0..ASKEW_SAMPLES + 1) |k| {
        const t = from + step * @as(f64, @floatFromInt(k));
        var lo = @max(from, t - step);
        var hi = @min(to, t + step);
        for (0..ASKEW_POLISH) |_| {
            const m = lo + (hi - lo) / 3;
            const n = hi - (hi - lo) / 3;
            if (vec.distance(a.nearest(at(context, m)), at(context, m)) <= vec.distance(a.nearest(at(context, n)), at(context, n))) hi = n else lo = m;
        }
        for ([_]f64{ t, lo, hi }) |x| least = @min(least, vec.distance(a.nearest(at(context, x)), at(context, x)));
    }
    return least;
}

test "distance: an arc and a segment or another arc in planes at any angle, against a search along the one (find nc)" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(0x6e63);
    const random = prng.random();
    const Along = struct {
        fn segment(ends: [2]Vec3, s: f64) Vec3 {
            return vec.lerp(ends[0], ends[1], s);
        }
        fn arc(b: distance.Arc, t: f64) Vec3 {
            return b.circle.eval(t);
        }
    };
    for (0..ASKEW_PAIRS) |k| {
        errdefer std.debug.print("pair {d}\n", .{k});
        const size = std.math.pow(f64, 10, -5 * random.float(f64));
        var a = randomArc(random, 0);
        var b = randomArc(random, 0);
        for ([_]*distance.Arc{ &a, &b }) |c| {
            c.circle.c = vec.scale(c.circle.c, size);
            c.circle.r *= size;
        }
        // Leant about a line in the plane, from square to it down to all but level
        const lean = if (k % 4 == 0) std.math.pi / 2.0 else ASKEW_LEAST * std.math.pow(f64, 10, 7 * random.float(f64));
        const turn = mat.Affine.rotate(vec.normalized(.{ random.float(f64) - 0.5, random.float(f64) - 0.5, 0 }).?, lean);
        b.circle.c = vec.add(b.circle.c, .{ 0, 0, size * 0.1 * random.float(f64) });
        b.circle.x = turn.vector(b.circle.x);
        b.circle.y = turn.vector(b.circle.y);
        const ends = [2]Vec3{ b.circle.eval(b.from), vec.scale(.{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 }, 4 * size) };
        const near = distance.arcArc(a, b);
        const close = ASKEW_CLOSE * size;
        const reach = @min(sampledLeast(a, b, Along.arc, b.from, b.to), sampledLeast(b, a, Along.arc, a.from, a.to));
        try testing.expectApproxEqAbs(reach, near, close);
        try testing.expectApproxEqAbs(near, distance.arcArc(b, a), close);
        try testing.expectApproxEqAbs(sampledLeast(a, ends, Along.segment, 0, 1), distance.arcSegment(a, ends[0], ends[1]), close);
    }
}

test "distance: two arcs nearest a quarter turn from where the one's angle starts are as near as a search finds, however the frame rounds it" {
    // The turn is asked in two halves, which meet there: a place the rounding puts past the end of both was in
    // neither, and the arcs were read as far apart as the next one
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(0x9a47e2);
    const random = prng.random();
    const Along = struct {
        fn arc(b: distance.Arc, t: f64) Vec3 {
            return b.circle.eval(t);
        }
    };
    for (0..QUARTER_PAIRS) |k| {
        errdefer std.debug.print("pair {d}\n", .{k});
        // Each its own mirror image across the plane x = 0, in a frame turned anyhow
        const turn = mat.Affine.rotate(vec.normalized(.{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 }).?, 3 * random.float(f64));
        var pair: [2]distance.Arc = undefined;
        for (&pair, [_]f64{ 1, 1 + 2 * random.float(f64) }, 0..) |*a, r, i| {
            const lean = 3 * random.float(f64);
            const c: Vec3 = if (i == 0) vec.ZERO3 else .{ 0, 4 * random.float(f64) - 2, 2 * random.float(f64) };
            const y: Vec3 = if (random.boolean()) .{ 0, @cos(lean), @sin(lean) } else .{ 0, -@cos(lean), -@sin(lean) };
            // Ends clear of the places a quarter from the start
            a.* = .{ .circle = .{ .c = turn.point(c), .x = turn.vector(vec.X3), .y = turn.vector(y), .r = r }, .from = 0.2, .to = std.math.tau - 0.3 * random.float(f64) };
        }
        const a, const b = pair;
        const reach = @min(sampledLeast(a, b, Along.arc, b.from, b.to), sampledLeast(b, a, Along.arc, a.from, a.to));
        try testing.expectApproxEqAbs(reach, distance.arcArc(a, b), ASKEW_CLOSE);
    }
}

test "distance: a segment along a circle's axis is the radius from it, or from its arc, at the centre, wherever its ends are" {
    // Every point of the circle is as near then, and `Stationary`'s sum is 0 all along
    for (AXIS_RADII) |r| for ([_]Vec3{ vec.Z3, vec.X3, .{ 0.6, 0, 0.8 }, .{ 0.36, 0.48, 0.8 } }) |n| for ([_]f64{ 2 * std.math.pi, std.math.pi, 0.3 }) |span| for ([_]Vec3{ vec.ZERO3, .{ 3, -2, 1 } }) |c| {
        errdefer std.debug.print("radius {d}, normal {any}, arc of {d}, about {any}\n", .{ r, n, span, c });
        const a: distance.Arc = .{ .circle = .inPlane(c, n, r), .from = 1, .to = 1 + span };
        const ends = [2]Vec3{ vec.addScaled(c, n, -7), vec.addScaled(c, n, 4) };
        for ([_][2]Vec3{ ends, .{ ends[1], ends[0] } }) |way| {
            const near = distance.segmentArc(way[0], way[1], a);
            try testing.expectApproxEqAbs(r, near.distance, SEGMENT_CLOSE * (1 + r));
            try testing.expectEqual(near.distance, vec.distance(near.p, near.q));
            try testing.expectApproxEqAbs(@as(f64, 0), vec.distance(near.p, c), 1e-7 * (1 + r));
        }
        // An end past the centre is the nearest place
        const beside = distance.arcSegment(a, vec.addScaled(c, n, r), vec.addScaled(c, n, 3 * r));
        try testing.expectApproxEqAbs(@sqrt(2.0) * r, beside, SEGMENT_CLOSE * (1 + r));
    };
}

test "distance: a segment of a few zones over a large circle, level to rounding, is as near it as a search finds, to rounding" {
    var prng = std.Random.DefaultPrng.init(0x746f);
    const random = prng.random();
    const Along = struct {
        fn segment(ends: [2]Vec3, s: f64) Vec3 {
            return vec.lerp(ends[0], ends[1], s);
        }
    };
    for (OVER_RADII) |r| for (OVER_LONG) |zones| for (0..OVER_PAIRS) |k| {
        const n = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const a: distance.Arc = .{ .circle = .inPlane(.{ r * random.float(f64), -r * random.float(f64), 0 }, n, r), .from = 0, .to = std.math.pi };
        // Through a place over the circle, any way in its plane but for less than the rounding
        const at = vec.addScaled(a.circle.eval(3 * random.float(f64)), n, tol.zone * random.float(f64));
        const turn = 2 * std.math.pi * random.float(f64);
        const lean = canonical.roundingAt(r) * (random.float(f64) - 0.5);
        const way = vec.scale(vec.add(vec.scale(a.circle.x, @cos(turn)), vec.scale(a.circle.y, @sin(turn))), zones * tol.zone);
        const ends = [2]Vec3{ vec.addScaled(vec.addScaled(at, way, -random.float(f64)), n, lean), vec.addScaled(at, way, random.float(f64)) };
        errdefer std.debug.print("radius {d}, {d} zones long, pair {d}: {any} {any}\n", .{ r, zones, k, a, ends });
        const near = distance.arcSegment(a, ends[0], ends[1]);
        try testing.expectApproxEqAbs(sampledLeast(a, ends, Along.segment, 0, 1), near, canonical.roundingAt(r));
    };
}

test "distance: a segment far longer than the circle it passes is as near it as a search about the circle finds, whichever way round and mirrored to the last bit (find nz: read from its first end, up to thousands of zones too far)" {
    var prng = std.Random.DefaultPrng.init(0x6e7a);
    const random = prng.random();
    const Along = struct {
        fn line(ray: [2]Vec3, u: f64) Vec3 {
            return vec.addScaled(ray[0], ray[1], u);
        }
        fn mirrored(v: Vec3) Vec3 {
            return .{ -v[0], v[1], v[2] };
        }
        fn direction(r: std.Random) Vec3 {
            return vec.normalized(.{ r.float(f64) - 0.5, r.float(f64) - 0.5, r.float(f64) - 0.5 }).?;
        }
    };
    for (std.enums.values(LongPass)) |pass| for (LONG_LENGTHS) |length| for (LONG_RADII) |zones| for (0..LONG_PAIRS) |k| {
        errdefer std.debug.print("{t}, {d} long, radius {d} zones, pair {d}\n", .{ pass, length, zones, k });
        const r = zones * tol.zone;
        const off = (0.2 + 3 * random.float(f64)) * tol.zone;
        const n = Along.direction(random);
        const x = vec.normalized(vec.cross(n, Along.direction(random))).?;
        const whole = k % 3 != 0;
        const from = 6 * random.float(f64);
        const a: distance.Arc = .{ .circle = .{ .c = vec.scale(Along.direction(random), 3 * random.float(f64)), .x = x, .y = vec.cross(n, x), .r = r }, .from = from, .to = from + if (whole) 2 * std.math.pi else 0.01 + 6 * random.float(f64) };
        const c = a.circle.c;
        // A place of the segment near the circle, its direction, and how far along it that is
        const on = a.circle.eval(6 * random.float(f64));
        const out = vec.normalized(vec.sub(on, c)).?;
        const free = Along.direction(random);
        const level = vec.normalized(vec.cross(n, free)).?;
        const way: Vec3 = switch (pass) {
            .askew, .from_its_end, .past_its_end, .through_the_axis, .through_the_circle, .halved_by_the_centre => free,
            .along_the_axis => n,
            .level, .in_the_plane => level,
            .nearly_level => vec.normalized(vec.addScaled(level, n, std.math.pow(f64, 10, -3 - 13 * random.float(f64)))).?,
            .tangent => vec.cross(n, out),
        };
        const beside = vec.addScaled(c, vec.cross(n, level), 2 * r * random.float(f64));
        const place: Vec3 = switch (pass) {
            .askew => vec.addScaled(on, vec.normalized(vec.cross(way, Along.direction(random))).?, off),
            .from_its_end, .past_its_end, .tangent => vec.addScaled(on, Along.direction(random), off),
            .through_the_axis => vec.addScaled(c, n, 2 * r * (random.float(f64) - 0.5)),
            .along_the_axis => vec.addScaled(on, out, off - 1.7 * tol.zone),
            .level, .nearly_level => vec.addScaled(beside, n, off),
            .in_the_plane => beside,
            .through_the_circle => on,
            // Both ends as near the centre, often to the last bit
            .halved_by_the_centre => vec.addScaled(c, vec.normalized(vec.cross(way, out)).?, r + off),
        };
        const part: f64 = switch (pass) {
            .from_its_end => 0,
            .past_its_end => -0.1 * random.float(f64),
            .halved_by_the_centre => 0.5,
            else => random.float(f64),
        };
        const ends = [2]Vec3{ vec.addScaled(place, way, -part * length), vec.addScaled(place, way, (1 - part) * length) };
        const near = distance.arcSegment(a, ends[0], ends[1]);
        try testing.expectEqual(near, distance.arcSegment(a, ends[1], ends[0]));
        const across: distance.Arc = .{ .circle = .{ .c = Along.mirrored(c), .x = Along.mirrored(a.circle.x), .y = Along.mirrored(a.circle.y), .r = r }, .from = a.from, .to = a.to };
        try testing.expectEqual(near, distance.arcSegment(across, Along.mirrored(ends[0]), Along.mirrored(ends[1])));
        // Searched about the segment's point nearest the centre, as far to each side as any
        // place of it is nearest the circle at
        const run = vec.sub(ends[1], ends[0]);
        const long = vec.length(run);
        const unit = vec.scale(run, 1 / long);
        const foot = std.math.clamp(vec.dot(vec.sub(c, ends[0]), unit), 0, long);
        const middle = vec.addScaled(ends[0], unit, foot);
        const reach = 2.5 * (r + vec.distance(c, middle));
        const searched = sampledLeast(a, [2]Vec3{ middle, unit }, Along.line, @max(-foot, -reach), @min(long - foot, reach));
        const close = LONG_CLOSE * (length + r + 3);
        // Where the two cross the search ends a step's polish from the crossing
        try testing.expect(near <= searched + close and near >= searched - close - LONG_POLISHED * reach);
    };
}

test "distance: two circles that are each other's mirror image, as a part turn's caps' are, are nearest where they face each other (find nc)" {
    // Discs of radius `r`, their centres `off` and `r` from the axis, the caps `turn` apart: the
    // nearest places are the ones nearest the axis, on the mirror plane of both circles, where a
    // squared equation has a double root
    for ([_]f64{ 1e-5, 4e-5, 1 }) |r| for ([_]f64{ 1.2e-5, 3e-5, 0.5 }) |off| for ([_]f64{ 0.3, 1, 2, 3 }) |turn| for ([_]f64{ 0, 0.7, 2.5 }) |seam| {
        errdefer std.debug.print("radius {e}, {e} off the axis, turned {d}, the seam at {d}\n", .{ r, off, turn, seam });
        const x: Vec3 = .{ @cos(seam), @sin(seam), 0 };
        const y: Vec3 = .{ -@sin(seam), @cos(seam), 0 };
        const map = mat.Affine.rotate(vec.Y3, turn);
        const c: Vec3 = .{ off + r, 0, 0 };
        const a: distance.Arc = .{ .circle = .{ .c = c, .x = x, .y = y, .r = r }, .from = 0, .to = 2 * std.math.pi };
        const b: distance.Arc = .{ .circle = .{ .c = map.point(c), .x = map.vector(x), .y = map.vector(y), .r = r }, .from = 0, .to = 2 * std.math.pi };
        try testing.expectApproxEqAbs(2 * off * @sin(turn / 2), distance.arcArc(a, b), 1e-14 * (r + off) + 1e-19);
    };
}

test "distance: a small circle beside a large one is as near it whichever is given first, and equal circles as near in both orders, to the last bit (find nc's review)" {
    var prng = std.Random.DefaultPrng.init(0x7261);
    const random = prng.random();
    const Along = struct {
        fn arc(b: distance.Arc, t: f64) Vec3 {
            return b.circle.eval(t);
        }
    };
    for (RATIO_RADII) |radius| for (0..RATIO_DECADES + 1) |decade| for (0..RATIO_PAIRS) |k| {
        const small = radius / std.math.pow(f64, 10, @floatFromInt(decade));
        errdefer std.debug.print("radii {e} and {e}, pair {d}\n", .{ radius, small, k });
        // The small circle straight out from a point of the large one, at any angle or its plane
        // square to the large one's way there, the least distance about `off`
        const off = small * random.float(f64);
        const lean = mat.Affine.rotate(vec.normalized(.{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 }).?, 3 * random.float(f64));
        const seam = 6 * random.float(f64);
        const a: distance.Arc = .{ .circle = .{ .c = .{ random.float(f64) * radius, 0, 0 }, .x = lean.vector(.{ @cos(seam), @sin(seam), 0 }), .y = lean.vector(.{ -@sin(seam), @cos(seam), 0 }), .r = radius }, .from = 0, .to = 2 * std.math.pi };
        const t = 6 * random.float(f64);
        const way = vec.sub(a.circle.eval(t + std.math.pi / 2.0), a.circle.c);
        const out = vec.normalized(vec.cross(way, .{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 })).?;
        const across = if (k % 3 == 0) vec.cross(vec.normalized(way).?, out) else vec.normalized(vec.cross(out, .{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 })).?;
        const sweep: f64 = if (k % 2 == 0) 2 * std.math.pi else 1 + 5 * random.float(f64);
        const b: distance.Arc = .{ .circle = .{ .c = vec.addScaled(a.circle.eval(t), out, off + small), .x = out, .y = across, .r = small }, .from = 0.4, .to = 0.4 + sweep };
        const near = distance.arcArc(a, b);
        try testing.expectEqual(near, distance.arcArc(b, a));
        const reach = sampledLeast(a, b, Along.arc, b.from, b.to);
        try testing.expectApproxEqAbs(reach, near, RATIO_CLOSE * radius);
    };
}

test "distance: two equal circles about one axis, all but level with each other, are as near as they lean (find nc's review)" {
    var prng = std.Random.DefaultPrng.init(0x6c65);
    const random = prng.random();
    const Along = struct {
        fn arc(b: distance.Arc, t: f64) Vec3 {
            return b.circle.eval(t);
        }
    };
    for ([_]f64{ 1, 100, 1e3, 1e4 }) |radius| for ([_]f64{ 1e-2, 0.3, 0.9, 0.999 }) |lean| for (0..RATIO_PAIRS) |k| {
        // Leant by a part of their gap, so that they do not meet
        const off = (0.5 + 3 * random.float(f64)) * tol.zone;
        errdefer std.debug.print("radius {e}, {e} apart, leant {d} of it, pair {d}\n", .{ radius, off, lean, k });
        const placed = mat.Affine.rotate(vec.normalized(.{ random.float(f64) - 0.5, random.float(f64) - 0.5, random.float(f64) - 0.5 }).?, 3 * random.float(f64));
        const about = 6 * random.float(f64);
        const map = mat.Affine.translate(.{ 0, 0, off }).compose(&mat.Affine.rotate(.{ @cos(about), @sin(about), 0 }, lean * off / radius));
        const sweep: f64 = if (k % 2 == 0) 2 * std.math.pi else std.math.pi;
        const a: distance.Arc = .{ .circle = .{ .c = vec.ZERO3, .x = placed.vector(vec.X3), .y = placed.vector(vec.Y3), .r = radius }, .from = 0, .to = sweep };
        const b: distance.Arc = .{ .circle = .{ .c = placed.point(map.point(vec.ZERO3)), .x = placed.vector(map.vector(vec.X3)), .y = placed.vector(map.vector(vec.Y3)), .r = radius }, .from = 0.4, .to = 0.4 + sweep };
        const near = distance.arcArc(a, b);
        try testing.expectEqual(near, distance.arcArc(b, a));
        const reach = @min(sampledLeast(a, b, Along.arc, b.from, b.to), sampledLeast(b, a, Along.arc, a.from, a.to));
        try testing.expectApproxEqAbs(reach, near, RATIO_CLOSE * radius);
    };
}

test "distance: two circles of nearly one that cross are no distance apart, on any radius, and as far apart as their planes in parallel ones" {
    // By the squares of the radii too: a crossing's place along the circles moves the distance by
    // its square, so this holds what `arcArc` answers, not where it takes the crossing (`meeting_test`)
    for ([_]f64{ 1, 1e4, 1e5 }) |r| for ([_]f64{ 1.5, 7, 300 }) |zones| for ([_]f64{ 0, 0.5, -0.9 }) |share| for ([_]f64{ 0, 3e-5 }) |height| for ([_]f64{ 0, 0.7, 2.5 }) |turn| {
        errdefer std.debug.print("radius {e}, {d} zones apart, the radii {d} of it, {e} up, turned {d}\n", .{ r, zones, share, height, turn });
        const apart = zones * tol.zone;
        const x: Vec3 = .{ @cos(turn), @sin(turn), 0 };
        const y: Vec3 = .{ -@sin(turn), @cos(turn), 0 };
        const a: distance.Arc = .{ .circle = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = r }, .from = 0, .to = 2 * std.math.pi };
        const b: distance.Arc = .{ .circle = .{ .c = vec.addScaled(vec.scale(vec.Z3, height), x, apart), .x = y, .y = vec.neg(x), .r = r + share * apart }, .from = 0, .to = 2 * std.math.pi };
        const rounding = canonical.roundingAt(r);
        try testing.expectApproxEqAbs(height, distance.arcArc(a, b), rounding);
        try testing.expectApproxEqAbs(height, distance.arcArc(b, a), rounding);
    };
}
