//! Every kind of face the kernel makes, measured against a closed form: planes, cylinders,
//! cones, spheres, tori, extrusions and revolutions of ellipses and splines, and a NURBS
//! surface; full and part turns, holes, voids and thin walls, ordinary and extreme sizes, in
//! every move; and what is hard for a rule: ellipses all but flat, cusps, uneven knots and
//! weights. Each volume and area is held to two things: it is off by no more than the error
//! the measure gives, and that error is what `topology/integrals.zig` promises. So a measure
//! that is off and says so fails as one that is off silently does.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Compensated = @import("../math/area.zig").Compensated;
const curves = @import("../geometry/curves.zig");
const nurbs = @import("../geometry/nurbs.zig");
const Affine = @import("../math/mat.zig").Affine;
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const traverse = @import("../topology/traverse.zig");
const integrals = @import("../topology/integrals.zig");
const primitives = @import("../construct/primitives.zig");
const sew = @import("../construct/sew.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const test_moves = @import("../test_moves.zig");
const mass = @import("mass.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const a = testing.allocator;
const tol = Tolerance.fromZone(1e-5);
const EPS = std.math.floatEps(f64);
const PI = std.math.pi;
/// What a volume's bound may be, as a share of the zone over the area, and an area's of itself.
const ZONE_SHARE = 1.01e-6;
const AREA_SHARE = 1e-11;
/// The rounding a bound may count, in ulps of the farthest coordinate: over the area for a
/// volume, along the edges for an area.
const ULPS = 64;
/// How far a closed form's own value may be off, in ulps of it.
const FORM_ULPS = 16;
const SIZES = [_]f64{ 1e-2, 1, 1e3, 1e6 };
/// The spans of the wavy splines: one, few and as many as a traced outline has.
const SPANS = [_]usize{ 1, 7, 40, 252 };
/// A ring this much thinner than its radius: 1e9 (find pk).
const RING_RADIUS: f64 = 1e6;
const RING_WALL: f64 = 1e-3;

/// A cap's radius, how far along its plane the point that names it lies, and the ulps of that the
/// plane is known to.
const CAP_RADIUS: f64 = 0.01;
const CAP_NAMED: f64 = 4e6;
const ROUND_FAR = 4;

/// Half the chord of a lens, and how far its arc rises off it: a radius of 1e6, 5e3 and 12.5.
const LENS_HALF: f64 = 10;
const LENS_RISES = [_]f64{ 5e-5, 1e-2, 5 };

/// What a body measures, and the length its free-form faces' control points round along
/// (`integrals.foldLength`); how thick it is, over which the folds change its volume; and how far
/// out a centre lies that its faces are computed from, where that is past its corners.
const Form = struct { volume: f64, area: f64, folds: f64 = 0, thick: f64 = 0, reach: f64 = 0 };

/// How much flatter than long the thinnest ellipse here is, and how many times apart the most
/// uneven weights and knots are.
const FLATTEST: f64 = 1e-6;
const UNEVEN = [_]f64{ 1e2, 1e6, 1e12 };

/// Turned askew, in place and far out.
fn askew() [2]Affine {
    const turn = Affine.rotate(vec.normalized(.{ 0.3, -0.7, 0.5 }).?, 0.9);
    return .{ turn, Affine.translate(test_moves.FAR).compose(&turn) };
}

/// `body` measured in every move, and askew.
fn expect(body: *const Body, form: Form) !void {
    try expectMoved(body, form, &(test_moves.AFFINES ++ askew()));
}

fn expectMoved(body: *const Body, form: Form, moves: []const Affine) !void {
    for (moves, 0..) |move, i| {
        errdefer std.debug.print("move {d}\n", .{i});
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        var moved = try transform.transform(a, body, &move, .{}, &diag);
        defer moved.deinit();
        try expectInPlace(&moved, form);
    }
}

fn expectInPlace(body: *const Body, form: Form) !void {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    const got = try mass.mass(body, .{}, &diag);
    errdefer std.debug.print("volume {e} for {e}, bound {e}; area {e} for {e}, bound {e}\n", .{ got.volume, form.volume, got.volume_error, got.area, form.area, got.area_error });
    try testing.expect(@abs(got.volume - form.volume) <= got.volume_error + FORM_ULPS * EPS * @abs(form.volume));
    try testing.expect(@abs(got.area - form.area) <= got.area_error + FORM_ULPS * EPS * form.area);
    var far: f64 = form.reach;
    for (0..body.vertices.items.len) |v| far = @max(far, vec.length(body.point(.of(v))));
    // A body's size too, where its corners are fewer than its faces' reach
    far += @sqrt(form.area);
    var edges: f64 = 0;
    for (body.edges.items) |e| edges += 2 * check.edgeLength(body, e);
    try testing.expect(got.volume_error <= (ZONE_SHARE * tol.zone + ULPS * EPS * far) * form.area + ULPS * EPS * far * form.folds * form.thick);
    try testing.expect(got.area_error <= AREA_SHARE * form.area + ULPS * EPS * far * (edges + form.folds));
}

/// The perimeter of an ellipse by the arithmetic–geometric mean, which no quadrature is in.
fn ellipsePerimeter(long: f64, short: f64) f64 {
    var x = long;
    var y = short;
    var sum = (long * long + short * short) / 2;
    var power: f64 = 0.5;
    while (@abs(x - y) > 4 * EPS * x) {
        const c = (x - y) / 2;
        const mean = (x + y) / 2;
        y = @sqrt(x * y);
        x = mean;
        power *= 2;
        sum -= power * c * c;
    }
    return 2 * PI * sum / x;
}

test "accuracy: planes: boxes and prisms with holes, upright and leaning, at every size" {
    for (SIZES) |s| {
        errdefer std.debug.print("size {e}\n", .{s});
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        var box = try primitives.box(a, tol, 2 * s, 3 * s, 4 * s, false, &diag);
        defer box.deinit();
        try expect(&box, .{ .volume = 24 * s * s * s, .area = 52 * s * s });
        const outer = [_]Vec2{ .{ 0, 0 }, .{ 4 * s, 0 }, .{ 4 * s, 4 * s }, .{ 0, 4 * s } };
        const hole = [_]Vec2{ .{ s, s }, .{ 2 * s, s }, .{ 2 * s, 3 * s }, .{ s, 3 * s } };
        var sheet = try primitives.polygonsEvenOdd(a, tol, &.{ &outer, &hole }, &diag);
        defer sheet.deinit();
        // Leaning along x: the sides along y are √2 longer
        var prism = try sweep.extrude(a, &sheet, .{ s, 0, s }, .{}, &diag);
        defer prism.deinit();
        try expect(&prism, .{ .volume = 14 * s * s * s, .area = (28 + 10 + 12 * std.math.sqrt2) * s * s });
    }
}

test "accuracy: cylinders, cones, spheres and tori at every size" {
    for (SIZES) |s| {
        errdefer std.debug.print("size {e}\n", .{s});
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        const cube = s * s * s;
        const square = s * s;
        var cylinder = try primitives.cylinder(a, tol, s, 3 * s, false, &diag);
        defer cylinder.deinit();
        try expect(&cylinder, .{ .volume = 3 * PI * cube, .area = 8 * PI * square });
        var cone = try primitives.cone(a, tol, 3 * s, 0, 4 * s, false, &diag);
        defer cone.deinit();
        try expect(&cone, .{ .volume = 12 * PI * cube, .area = 24 * PI * square });
        var frustum = try primitives.cone(a, tol, 5 * s, 2 * s, 4 * s, false, &diag);
        defer frustum.deinit();
        try expect(&frustum, .{ .volume = 52 * PI * cube, .area = (29 + 35) * PI * square });
        var sphere = try primitives.sphere(a, tol, s, &diag);
        defer sphere.deinit();
        try expect(&sphere, .{ .volume = 4 * PI / 3.0 * cube, .area = 4 * PI * square });
        var torus = try primitives.torus(a, tol, 3 * s, s, &diag);
        defer torus.deinit();
        try expect(&torus, .{ .volume = 6 * PI * PI * cube, .area = 12 * PI * PI * square });
    }
}

test "accuracy: part turns of a square ring, and a ring's void in a cylinder" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    const corners = [_]Vec2{ .{ 3, 0 }, .{ 5, 0 }, .{ 5, 1 }, .{ 3, 1 } };
    var square = try primitives.polygon(a, tol, &corners, &diag);
    defer square.deinit();
    for ([_]f64{ 0.01, 0.1, 3, 6.2, 2 * PI }) |angle| {
        errdefer std.debug.print("angle {d}\n", .{angle});
        var ring = try sweep.revolve(a, &square, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer ring.deinit();
        const caps: f64 = if (angle < 6.25) 4 else 0;
        try expect(&ring, .{ .volume = 8 * angle, .area = 24 * angle + caps });
    }
    // A square ring's void inside a cylinder
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
    const hole = [_]Vec2{ .{ 1, 1 }, .{ 2, 1 }, .{ 2, 2 }, .{ 1, 2 } };
    var sheet = try primitives.polygonsEvenOdd(a, tol, &.{ &outer, &hole }, &diag);
    defer sheet.deinit();
    var hollow = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
    defer hollow.deinit();
    try testing.expectEqual(2, hollow.shells.items.len);
    try expect(&hollow, .{ .volume = 61 * PI, .area = 76 * PI });
}

test "accuracy: a ring a thousandth thick and a million in radius, in every placement (find pk: tilted it measured up to seven times its volume)" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    const r = RING_RADIUS;
    const w = RING_WALL;
    const corners = [_]Vec2{ .{ r, 0 }, .{ r + w, 0 }, .{ r + w, w }, .{ r, w } };
    var square = try primitives.polygon(a, tol, &corners, &diag);
    defer square.deinit();
    // The width the corners came to, `r + w` rounded
    const wide = corners[1][0] - r;
    for ([_]f64{ 3, 2 * PI }) |angle| {
        errdefer std.debug.print("angle {d}\n", .{angle});
        var ring = try sweep.revolve(a, &square, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer ring.deinit();
        const middle = angle * (r + wide / 2);
        const caps: f64 = if (angle < 6) 2 * wide * w else 0;
        try expect(&ring, .{ .volume = middle * wide * w, .area = 2 * middle * (wide + w) + caps });
    }
}

/// What a lens measures turned by `angle` about its chord, `2·LENS_HALF` long, its arc `rise` off
/// it: by a rule over the arc's angle, a point's distance from the chord a product, not the
/// difference of two radii. Of a part turn the two caps too.
fn lensForm(rise: f64, angle: f64) Form {
    const nodes = [5]f64{ -0.9061798459386640, -0.5384693101056831, 0, 0.5384693101056831, 0.9061798459386640 };
    const weights = [5]f64{ 0.2369268850561891, 0.4786286704993665, 0.5688888888888889, 0.4786286704993665, 0.2369268850561891 };
    const PARTS = 64;
    const r = lensRadius(rise);
    const half = 2 * std.math.atan(rise / LENS_HALF);
    var volume: Compensated = .{};
    var wall: Compensated = .{};
    var cap: Compensated = .{};
    for (0..PARTS) |k| for (nodes, weights) |x, w| {
        const at = half * ((2 * @as(f64, @floatFromInt(k)) + 1 + x) / PARTS - 1);
        const off = 2 * r * @sin((half + at) / 2) * @sin((half - at) / 2);
        const step = r * half / PARTS * w;
        volume.add(off * off / 2 * @cos(at) * step);
        wall.add(off * step);
        cap.add(off * @cos(at) * step);
    };
    const caps = if (angle < 6.25) 2 * cap.value() else 0;
    return .{ .volume = angle * volume.value(), .area = angle * wall.value() + caps, .reach = r };
}

fn lensRadius(rise: f64) f64 {
    return (LENS_HALF * LENS_HALF + rise * rise) / (2 * rise);
}

test "accuracy: a cap whose plane is named by a point far along it is measured as by one beside it (its circles' heights over it were steps of the far point's rounding, and a disc of 0.01 was refused)" {
    const r = CAP_RADIUS;
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var upright = try primitives.cylinder(a, tol, r, r, false, &diag);
    defer upright.deinit();
    var body = try transform.transform(a, &upright, &askew()[0], .{}, &diag);
    defer body.deinit();
    for (body.geometry.planes.items) |*plane| {
        const frame = &plane.frame;
        frame.origin = vec.addScaled(vec.addScaled(frame.origin, frame.x, CAP_NAMED), frame.y, 0.7 * CAP_NAMED);
    }
    const got = try mass.mass(&body, .{}, &diag);
    const area = 4 * PI * r * r;
    // The planes themselves are known to the far point's rounding
    const known = ROUND_FAR * EPS * CAP_NAMED * area;
    try testing.expectApproxEqAbs(PI * r * r * r, got.volume, got.volume_error + known);
    try testing.expect(got.volume_error <= ZONE_SHARE * tol.zone * area);
}

test "accuracy: a lens turned about its chord, its arc's radius up to a million (a torus whose centre lies past the axis: its rounding, taken by the difference of its radii, was none, and it was halved until refused)" {
    for (LENS_RISES) |rise| for ([_]f64{ 2, 2 * PI }) |angle| {
        errdefer std.debug.print("rise {e}, angle {d}\n", .{ rise, angle });
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        const r = lensRadius(rise);
        const low: Vec2 = .{ 0, -LENS_HALF };
        const high: Vec2 = .{ 0, LENS_HALF };
        const outline = [_]primitives.OutlineEdge{ .{ .a = low, .b = high, .arc = .{ .c = .{ rise - r, 0 }, .r = r, .ccw = true } }, .{ .a = high, .b = low } };
        var sheet = try primitives.outlines(a, tol, &.{&outline}, &diag);
        defer sheet.deinit();
        var lens = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer lens.deinit();
        try expect(&lens, lensForm(rise, angle));
    };
}

test "accuracy: an ellipse extruded, upright and flat, and turned about a line beside it" {
    for ([_]f64{ 1, 0.5, 0.01 }) |short| for (SIZES[1..]) |s| {
        errdefer std.debug.print("half axes 1 and {d}, size {e}\n", .{ short, s });
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        var disc = try test_bodies.ellipseDisc(a, tol, vec.X3, vec.Y3, s, short * s, 0.4, 2.5, &diag);
        defer disc.deinit();
        const around = ellipsePerimeter(s, short * s);
        const area = PI * short * s * s;
        var prism = try sweep.extrude(a, &disc, .{ 0, 0, 2 * s }, .{}, &diag);
        defer prism.deinit();
        try expect(&prism, .{ .volume = 2 * s * area, .area = 2 * area + 2 * s * around });
        // Pappus: the middle of the outline and of the region is the ellipse's own
        for ([_]f64{ 2, 2 * PI }) |angle| {
            var ring = try sweep.revolve(a, &disc, .{ -3 * s, 0, 0 }, vec.Y3, angle, .{}, &diag);
            defer ring.deinit();
            const caps = if (angle < 6) 2 * area else 0;
            try expect(&ring, .{ .volume = 3 * s * angle * area, .area = 3 * s * angle * around + caps });
        }
    };
}

/// The area under `test_bodies.longSplineSheet`'s spline and its length: exactly, but for
/// rounding, by a rule for polynomials of its degree, and by the same rule over ever finer
/// parts.
fn splineForm(sheet: *const Body, spans: usize) [2]f64 {
    const nodes = [5]f64{ -0.9061798459386640, -0.5384693101056831, 0, 0.5384693101056831, 0.9061798459386640 };
    const weights = [5]f64{ 0.2369268850561891, 0.4786286704993665, 0.5688888888888889, 0.4786286704993665, 0.2369268850561891 };
    const PARTS = 64;
    const curve = for (sheet.edges.items) |e| {
        if (e.curve.kind == .nurbs) break sheet.geometry.curve(e.curve);
    } else unreachable;
    var area: Compensated = .{};
    var length: Compensated = .{};
    for (0..spans * PARTS) |k| for (nodes, weights) |x, w| {
        const s = curve.sample((@as(f64, @floatFromInt(k)) + (1 + x) / 2) / PARTS);
        area.add(-s.p[1] * s.d1[0] * w / 2 / PARTS);
        length.add(vec.length(s.d1) * w / 2 / PARTS);
    };
    return .{ area.value(), length.value() };
}

test "accuracy: a wavy spline of up to 252 spans extruded and turned (find pf: 40 spans measured 0.1 % off, 250 spans 3 %)" {
    // A move of 252 spans takes the longest here: the few that round differently
    const moves = [_]Affine{ .identity, .mirror(vec.X3) } ++ askew();
    for (SPANS) |spans| {
        errdefer std.debug.print("{d} spans\n", .{spans});
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        var sheet = try test_bodies.longSplineSheet(a, tol, spans, &diag);
        defer sheet.deinit();
        const area, const length = splineForm(&sheet, spans);
        const folds: f64 = @floatFromInt(spans + 3);
        // A cap's folds each reach across the sheet, a wall's up the prism or round the ring
        const caps_folds = 2 * 20 * folds;
        var prism = try sweep.extrude(a, &sheet, .{ 0, 0, 2 }, .{}, &diag);
        defer prism.deinit();
        try expectMoved(&prism, .{ .volume = 2 * area, .area = 2 * area + 2 * (length + 20), .folds = 2 * folds + caps_folds, .thick = 2 }, &moves);
        // The outline is its own mirror image about x = 20 when its control points are odd
        if (spans % 2 == 1) continue;
        for ([_]f64{ 0.5, 2 * PI }) |angle| {
            var ring = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
            defer ring.deinit();
            const caps = if (angle < 6) 2 * area else 0;
            try expectMoved(&ring, .{ .volume = 20 * angle * area, .area = 20 * angle * (length + 20) + caps, .folds = 30 * angle * folds + if (angle < 6) caps_folds else 0, .thick = 6 }, &moves);
        }
    }
}

/// `body`'s first shell marked a void, and named by the checker: whatever its shape, what it is
/// wound like is known.
fn expectKnownInsideOut(body: *const Body) !void {
    var marked = try body.clone(a);
    defer marked.deinit();
    marked.shells.items[0].kind = .void;
    var report = try check.run(a, &marked, .global);
    defer report.deinit(a);
    for (report.findings.items) |f| if (f.code == .shell_inside_out) return;
    return error.TestExpectedInsideOut;
}

test "accuracy: an ellipse as flat as a millionth, its wall and its ring measured and known inside out (refused in 590 placements of 600 from a ten-thousandth, the shell's sense lost)" {
    for ([_]f64{ 1e-3, 1e-4, FLATTEST }) |flat| for ([_]f64{ 1e2, 1e4 }) |s| {
        errdefer std.debug.print("{e} flat, size {e}\n", .{ flat, s });
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        var disc = try test_bodies.ellipseDisc(a, tol, vec.X3, vec.Y3, s, flat * s, 0.4, 2.5, &diag);
        defer disc.deinit();
        const around = ellipsePerimeter(s, flat * s);
        const area = PI * flat * s * s;
        var prism = try sweep.extrude(a, &disc, .{ 0, 0, 2 * s }, .{}, &diag);
        defer prism.deinit();
        try expect(&prism, .{ .volume = 2 * s * area, .area = 2 * area + 2 * s * around });
        try expectKnownInsideOut(&prism);
        // Its ends are cut at, not halved down to
        _ = try mass.mass(&prism, .{ .limits = .{ .subdivision_depth = 3 } }, &diag);
        var ring = try sweep.revolve(a, &disc, .{ -3 * s, 0, 0 }, vec.Y3, 2 * PI, .{}, &diag);
        defer ring.deinit();
        try expect(&ring, .{ .volume = 6 * PI * s * area, .area = 6 * PI * s * around });
        try expectKnownInsideOut(&ring);
    };
}

/// The length of the unit circle's quarter is known, and the area between it and its chord.
fn expectQuarter(curve: nurbs.Curve) !void {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    try testing.expectApproxEqRel(PI / 2.0, integrals.arcLength(.{ .nurbs = curve }, curve.domain().t0, curve.domain().t1).?, 1e-12);
    var sheet = try test_bodies.curveSheet(a, tol, curve, &diag);
    defer sheet.deinit();
    const area = PI / 4.0 - 0.5;
    const around = PI / 2.0 + std.math.sqrt2;
    const folds: f64 = @floatFromInt(4 * curve.points.len);
    var prism = try sweep.extrude(a, &sheet, .{ 0, 0, 2 }, .{}, &diag);
    defer prism.deinit();
    try expect(&prism, .{ .volume = 2 * area, .area = 2 * area + 2 * around, .folds = folds });
    try expectKnownInsideOut(&prism);
}

test "accuracy: a circle's quarter by weights up to a trillion apart and knots as uneven, the parameter's whole way spent in a millionth of its span" {
    const w = std.math.sqrt1_2;
    for (UNEVEN) |k| for ([_]f64{ k, 1 / k }) |g| {
        errdefer std.debug.print("weights {e} apart\n", .{g});
        // The parameter's own fractional change: the points stay, the weights go up as powers
        const points = [3]vec.Vec4{ .{ 1, 0, 0, 1 }, .{ w * g, w * g, 0, w * g }, .{ 0, g * g, 0, g * g } };
        const curve: nurbs.Curve = .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &points };
        try expectQuarter(curve);
        // Even weights, and knots put in, one near the end of the span or near its start
        const even = [3]vec.Vec4{ .{ 1, 0, 0, 1 }, .{ w, w, 0, w }, .{ 0, 1, 0, 1 } };
        const whole: nurbs.CurveData = .{ .degree = 2, .knots = @constCast(curve.knots), .points = @constCast(&even) };
        var cut = try whole.refineKnots(a, if (g > 1) &.{ 1 / k, 0.5, 0.7 } else &.{ 0.3, 0.5, 1 - 1 / k });
        defer cut.deinit(a);
        try expectQuarter(cut.view());
    };
}

test "accuracy: a curve that leaves along one leg of its control points and is taken by a weight far on is cut at both, where its speed changes over" {
    // Weights of 1e-6, 1e-8, 1e-5 and 1e10: by the weights alone the last takes the whole from the
    // first at 5e-6 of the way, and the curve is long done with its first leg by then
    const points = [4]vec.Vec4{ .{ 0, 0, 0, 1e-6 }, .{ 0, 1e-8, 0, 1e-8 }, .{ 2e-5, 1e-5, 0, 1e-5 }, .{ 3e10, 0, 0, 1e10 } };
    const curve: nurbs.Curve = .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, .points = &points };
    const whole = integrals.arcLength(.{ .nurbs = curve }, 0, 1).?;
    // By rules over stretches a sixteenth the length of the one before, down from the end
    var sum: Compensated = .{};
    var high: f64 = 1;
    for (0..100) |_| {
        const low = high * 0.75;
        sum.add(integrals.arcLength(.{ .nurbs = curve }, low, high).?);
        high = low;
    }
    sum.add(integrals.arcLength(.{ .nurbs = curve }, 0, high).?);
    try testing.expectApproxEqRel(sum.value(), whole, 1e-13);
}

test "accuracy: a cusp and a curve that nearly has one, its wall and its caps" {
    // By halving alone the rules agree by accident with the cusp where the last two have it, the
    // lengths 3e-7 and 7e-7 off
    for ([_]f64{ 0.5, 0.334, 0.998 }) |m| for ([_]f64{ 0, 1e-9, 1e-3 }) |e| {
        errdefer std.debug.print("off a cusp by {e}, to {d} past it\n", .{ e, m });
        // (s², s³ + e s) from s = 1 to −m, a cusp at the origin where e is none, by its blossom
        var points: [4]vec.Vec4 = undefined;
        for (&points, 0..) |*q, k| {
            var s: [3]f64 = @splat(1);
            for (s[0..k]) |*x| x.* = -m;
            q.* = .{ (s[0] * s[1] + s[0] * s[2] + s[1] * s[2]) / 3, s[0] * s[1] * s[2] + e * (s[0] + s[1] + s[2]) / 3, 0, 1 };
        }
        const curve: nurbs.Curve = .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, .points = &points };
        const back = (m * m * (1 + e) + m * m * m + e * m) / 2;
        const area = back - (1 + m * m * m * m * m) / 10 + e * (1 + m * m * m) / 6;
        const length = cuspLength(e, 1) + cuspLength(e, m);
        try testing.expectApproxEqRel(length, integrals.arcLength(.{ .nurbs = curve }, 0, 1).?, 1e-13);
        // The chord back crosses the shortest
        if (m < 0.5) continue;
        const chord = std.math.hypot(1 - m * m, 1 + e + m * m * m + e * m);
        const whole: nurbs.CurveData = .{ .degree = 3, .knots = @constCast(curve.knots), .points = @constCast(curve.points) };
        var cut = try whole.refineKnots(a, &.{0.3});
        defer cut.deinit(a);
        for ([_]nurbs.Curve{ curve, cut.view() }) |c| {
            var diag = Diagnostics.init(a);
            defer diag.deinit();
            errdefer std.debug.print("{f}\n", .{diag});
            var sheet = try test_bodies.curveSheet(a, tol, c, &diag);
            defer sheet.deinit();
            var prism = try sweep.extrude(a, &sheet, .{ 0, 0, 2 }, .{}, &diag);
            defer prism.deinit();
            try expect(&prism, .{ .volume = 2 * area, .area = 2 * area + 2 * (length + chord), .folds = @floatFromInt(8 * c.points.len) });
            try expectKnownInsideOut(&prism);
        }
    };
}

/// Places a curve turns round at, by its parameter: alone, two or more in a span, all but one place,
/// and by an end or a knot at 0.3 (just past it no rule sees one).
const TURNS = [_][]const f64{
    &.{0.5},             &.{ 0.3, 0.6 },          &.{ 0.31, 0.32 },    &.{ 0.5, 0.5001 },                     &.{ 0.5, 0.50000001 },
    &.{ 0.2, 0.4, 0.7 }, &.{ 0.001, 0.5, 0.999 }, &.{ 1e-4, 0.3002 },  &.{ 0.2999, 0.3001 },                  &.{ 0.1, 0.301, 0.302, 0.9995 },
    &.{ 0.4, 0.4 },      &.{ 0.5, 0.5, 0.5 },     &.{ 0.7, 0.7, 0.2 }, &.{ 0.1, 0.25, 0.4, 0.55, 0.7, 0.85 },
};

test "accuracy: a curve that runs to and fro is as long as its runs, however many turns a span has, how near one another or a knot" {
    for (TURNS) |turns| for ([_]Vec3{ .{ 1, 0, 0 }, .{ 0.6, -0.8, 0 }, .{ 2e3, 1e3, -2e3 } }) |along| {
        errdefer std.debug.print("turning at {any}, along {any}\n", .{ turns, along });
        // Its speed is the product of t − r: that polynomial's powers, integrated
        var powers: [8]f128 = @splat(0);
        powers[0] = 1;
        for (turns, 1..) |r, n| {
            var k = n + 1;
            while (k > 0) : (k -= 1) powers[k - 1] = (if (k > 1) powers[k - 2] else 0) - r * powers[k - 1];
        }
        const p = turns.len + 1;
        var whole: [8]f128 = @splat(0);
        for (1..p + 1) |k| whole[k] = powers[k - 1] / @as(f128, @floatFromInt(k));
        // The Bézier points of a polynomial: Σᵢ C(j, i) / C(p, i) of its powers
        var points: [8]vec.Vec4 = undefined;
        for (0..p + 1) |j| {
            var x: f128 = 0;
            var share: f128 = 1;
            for (0..j + 1) |i| {
                x += share * whole[i];
                share = share * @as(f128, @floatFromInt(j - i)) / @as(f128, @floatFromInt(p - i));
                if (i == p) break;
            }
            const at = vec.scale(along, @floatCast(x));
            points[j] = .{ at[0], at[1], at[2], 1 };
        }
        var knots: [16]f64 = @splat(1);
        @memset(knots[0 .. p + 1], 0);
        const curve: nurbs.Curve = .{ .degree = @intCast(p), .knots = knots[0 .. 2 * p + 2], .points = points[0 .. p + 1] };
        var stops: [8]f64 = undefined;
        stops[0] = 0;
        @memcpy(stops[1..p], turns);
        stops[p] = 1;
        std.mem.sort(f64, stops[0 .. p + 1], {}, std.sort.asc(f64));
        var length: f128 = 0;
        for (stops[0..p], stops[1 .. p + 1]) |from, to| length += @abs(polynomial(&whole, to) - polynomial(&whole, from));
        const want = vec.length(along) * @as(f64, @floatCast(length));
        // The points' own rounding besides, where the runs are far shorter than the points are apart
        const rounding = 64 * EPS * vec.length(along);
        const data: nurbs.CurveData = .{ .degree = curve.degree, .knots = @constCast(curve.knots), .points = @constCast(curve.points) };
        var cut = try data.refineKnots(a, &.{0.3});
        defer cut.deinit(a);
        for ([_]nurbs.Curve{ curve, cut.view() }) |c| {
            try testing.expectApproxEqAbs(want, integrals.arcLength(.{ .nurbs = c }, 0, 1).?, AREA_SHARE * want + rounding);
        }
    };
}

test "accuracy: weights up to 1e60 apart, the curve all but at rest in many places of a span, are measured, however many pieces that takes (256 were kept, and written past)" {
    const curves_of = [_][]const [3]f64{
        &.{ .{ 2, 0.32, -52.5 }, .{ 0, 0.91, 0.5 }, .{ 0, 0.65, -3.4 }, .{ 0, -0.37, 36.7 }, .{ 0, -0.16, -13.7 } },
        &.{ .{ 0.79, -0.43, -32.3 }, .{ 0.89, 0.66, 37.4 }, .{ 0.67, -0.9, 55.3 }, .{ -0.85, 0.08, -27.6 }, .{ -0.08, 0.5, -57.3 }, .{ -0.22, 0.5, -58.4 } },
    };
    const PARTS = 100;
    for (curves_of) |drawn| {
        var points: [6]vec.Vec4 = undefined;
        for (points[0..drawn.len], drawn) |*q, d| q.* = vec.weighted(.{ d[0], d[1], 0 }, std.math.pow(f64, 10, d[2]));
        var knots: [12]f64 = @splat(1);
        @memset(knots[0..drawn.len], 0);
        const curve: curves.Curve = .{ .nurbs = .{ .degree = @intCast(drawn.len - 1), .knots = knots[0 .. 2 * drawn.len], .points = points[0..drawn.len] } };
        var sum: Compensated = .{};
        for (0..PARTS) |i| sum.add(integrals.arcLength(curve, @as(f64, @floatFromInt(i)) / PARTS, @as(f64, @floatFromInt(i + 1)) / PARTS).?);
        try testing.expectApproxEqRel(sum.value(), integrals.arcLength(curve, 0, 1).?, 1e-13);
    }
}

fn polynomial(powers: *const [8]f128, t: f128) f128 {
    var sum: f128 = 0;
    var k: usize = powers.len;
    while (k > 0) : (k -= 1) sum = sum * t + powers[k - 1];
    return sum;
}

/// The length of `(s², s³ + e s)` from 0 to `end`: closed for a cusp, or by ever finer parts
/// towards 0.
fn cuspLength(e: f64, end: f64) f64 {
    if (e == 0) return (std.math.pow(f64, 4 + 9 * end * end, 1.5) - 8) / 27;
    const nodes = [5]f64{ -0.9061798459386640, -0.5384693101056831, 0, 0.5384693101056831, 0.9061798459386640 };
    const weights = [5]f64{ 0.2369268850561891, 0.4786286704993665, 0.5688888888888889, 0.4786286704993665, 0.2369268850561891 };
    const PARTS = 32;
    var sum: Compensated = .{};
    var high = end;
    for (0..60) |k| {
        const low = if (k == 59) 0 else high / 2;
        const half = (high - low) / 2 / PARTS;
        for (0..PARTS) |i| for (nodes, weights) |x, w| {
            const s = low + half * (@as(f64, @floatFromInt(2 * i + 1)) + x);
            sum.add(w * half * std.math.hypot(2 * s, 3 * s * s + e));
        };
        high = low;
    }
    return sum.value();
}

test "accuracy: arcs without an image are measured on the turn they run on, whatever a move rounds (a half turn's was up to 1.6 times its area)" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    const corners = [_]Vec2{ .{ 3, 0 }, .{ 5, 0 }, .{ 5, 1 }, .{ 4, 1 } };
    var sheet = try primitives.polygon(a, tol, &corners, &diag);
    defer sheet.deinit();
    for ([_]f64{ 1, PI, 6 }) |angle| for (0..2) |arc| {
        errdefer std.debug.print("angle {d}, arc {d}\n", .{ angle, arc });
        var ring = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer ring.deinit();
        // One arc of each curved face, as a boolean's cut leaves it
        for (0..ring.faces.items.len) |f| {
            if (ring.faces.items[f].surface.kind == .plane) continue;
            var loops = traverse.Loops.init(&ring, .of(f));
            while (try loops.next()) |l| {
                var passed: usize = 0;
                var it = traverse.Coedges.init(&ring, l);
                while (try it.next()) |c| {
                    if (ring.edge(ring.coedge(c).edge).curve.kind == .line) continue;
                    passed += 1;
                    if (passed <= arc) continue;
                    ring.coedge(c).pcurve = .none;
                    // The checker takes the round's end by the loop's first
                    ring.loop(l).first = ring.coedge(c).next;
                    break;
                }
            }
        }
        // The profile's moment about the axis: a square from 4 to 5 and a triangle from 3 to 4
        const moment = 4.5 + 0.5 * (11.0 / 3.0);
        const walls = 8.0 + 5 + 4.5 + 3.5 * std.math.sqrt2;
        try expect(&ring, .{ .volume = moment * angle, .area = walls * angle + 3 });
    };
}

test "accuracy: a ring turned with a cone, a torus and a ball for walls measures the same with any of its images gone" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // On the axis, where a ball's side ends at a pole, and beside it, where an arc's is a torus's;
    // far out, where that wall is a line of the torus's own only if it is known for one
    for ([_]f64{ 0, 2, 5e3 }) |x| for ([_]f64{ 1, 3.3, 6 }) |angle| {
        const arc: primitives.OutlineArc = .{ .c = .{ x, 0 }, .r = 3, .ccw = true };
        const edges = [_]primitives.OutlineEdge{ .{ .a = .{ x, 0 }, .b = .{ x + 3, 0 } }, .{ .a = .{ x + 3, 0 }, .b = .{ x, 3 }, .arc = arc }, .{ .a = .{ x, 3 }, .b = .{ x, 0 } } };
        var sheet = try primitives.outlines(a, tol, &.{&edges}, &diag);
        defer sheet.deinit();
        var whole = try sweep.revolve(a, &sheet, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer whole.deinit();
        // The quarter disc's area and its moment about the axis; its walls
        const area = 9 * PI / 4.0;
        const moment = area * x + 9;
        const walls = 3 * PI / 2.0 * x + 9 + 3 * x + ((x + 3) * (x + 3) - x * x) / 2;
        for (0..3) |every| for (test_moves.AFFINES ++ askew(), 0..) |move, m| {
            errdefer std.debug.print("{d} off the axis, turned {d}, every {d}, move {d}\n", .{ x, angle, every + 1, m });
            var moved = try transform.transform(a, &whole, &move, .{}, &diag);
            defer moved.deinit();
            for (moved.coedges.items, 0..) |*c, i| {
                if (i % (every + 1) == 0 and !moved.edge(c.edge).flags.degenerate) c.pcurve = .none;
            }
            try expectInPlace(&moved, .{ .volume = moment * angle, .area = walls * angle + 2 * area });
        };
    };
}

/// Takes every image of `body` away.
fn forgetImages(body: *Body) void {
    for (body.coedges.items) |*c| c.pcurve = .none;
}

fn expectTurnRefused(body: *const Body) !void {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    try testing.expectError(error.LimitExceeded, mass.mass(body, .{}, &diag));
    try testing.expectEqualStrings("how far round an edge without an image steps or ends", diag.first().?.label);
}

test "accuracy: where the turn an edge without an image runs on cannot be told, the measure is refused, not taken on another" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // A step over a quarter turn: a ball's circles by its pole, a hundredth of a radian off it
    var ball = try primitives.sphere(a, tol, 5, &diag);
    defer ball.deinit();
    for (ball.geometry.spheres.items) |*s| {
        const turn = Affine.rotate(vec.Y3, 0.01);
        s.frame = .init(s.frame.origin, turn.vector(s.frame.x), turn.vector(s.frame.z));
    }
    forgetImages(&ball);
    try expectTurnRefused(&ball);
    // A loop that ends a turn on from where it began: a wall between two whole circles
    const HEIGHT = 2;
    var b = try primitives.Builder.init(a, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    var circles: [2][2]sew.EdgeSpec = undefined;
    for (&circles, [_]f64{ 0, HEIGHT }) |*pair, z| {
        const v = try b.vertex(.{ 1, 0, z });
        const curve = try b.body.geometry.addCircle(a, .{ .c = .{ 0, 0, z }, .x = vec.X3, .y = vec.Y3, .r = 1 });
        for (pair, [_]bool{ true, false }) |*e, forward| e.* = .{ .start = v, .end = v, .curve = curve, .t0 = 0, .t1 = 2 * PI, .forward = forward };
    }
    const floor = try b.facingPlane(.init(vec.ZERO3, vec.X3, vec.neg(vec.Z3)), &.{});
    const roof = try b.plane(.init(.{ 0, 0, HEIGHT }, vec.X3, vec.Z3), &.{});
    const side = try b.body.geometry.addCylinder(a, .{ .frame = .world, .r = 1 });
    const box: @import("../geometry/types.zig").Box2 = .{ .min = .{ -1, -1 }, .max = .{ 1, 1 } };
    _ = try sew.sew(&b.body, &.{
        .{ .surface = floor.surface, .same_sense = floor.same_sense, .loops = &.{.{ .edges = circles[0][1..] }}, .uv_box = box },
        .{ .surface = roof, .loops = &.{.{ .edges = circles[1][0..1] }}, .uv_box = box },
        .{ .surface = side, .loops = &.{ .{ .edges = circles[0][0..1] }, .{ .edges = circles[1][1..] } }, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 2 * PI, HEIGHT } } },
    }, .outer);
    try expectTurnRefused(&b.body);
    b.body.deinit();
    // An image that starts a turn on from where the edge before it, without one, ends
    var can = try primitives.cylinder(a, tol, 1, HEIGHT, false, &diag);
    defer can.deinit();
    const wall = for (can.faces.items, 0..) |f, i| {
        if (f.surface.kind == .cylinder) break i;
    } else unreachable;
    var loops = traverse.Loops.init(&can, .of(wall));
    var it = traverse.Coedges.init(&can, (try loops.next()).?);
    while (try it.next()) |c| {
        if (can.edge(can.coedge(c).edge).curve.kind == .line) continue;
        can.coedge(c).pcurve = .none;
        const next = can.coedge(can.coedge(c).next);
        const image = can.geometry.pcurve(next.pcurve).line2;
        next.pcurve = try can.geometry.addLine2(a, .{ .o = .{ image.o[0] + 2 * PI, image.o[1] }, .d = image.d });
        break;
    }
    try expectTurnRefused(&can);
}

/// `e` run the other way.
fn backwards(e: sew.EdgeSpec) sew.EdgeSpec {
    var out = e;
    out.start = e.end;
    out.end = e.start;
    out.forward = !e.forward;
    return out;
}

test "accuracy: the ribbons of a face of many edges off it share one allowance, so the promise is kept however many there are" {
    const SPLIT = 12;
    const HIGH = 0.5;
    const OFF = 4e-6;
    // Swinging hard over: no rule is exact on it
    const swinging = [_]f64{ 1, 4e3, 1, 6e3, 2, 3e3, 1, 5e3, 1 };
    var points: [2][swinging.len]vec.Vec4 = undefined;
    for (swinging, 0..) |w, i| {
        const x = 20 - 40 * @as(f64, @floatFromInt(i)) / (swinging.len - 1);
        const y: f64 = if (i == 0 or i == swinging.len - 1) 0 else if (i % 2 == 0) 20 else 24;
        points[0][i] = .{ x * w, y * w, 0, w };
        points[1][i] = .{ x * w, (y + OFF) * w, 0, w };
    }
    const knots = [_]f64{ 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 6, 6, 6 };
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var b = try primitives.Builder.init(a, tol, .solid, &diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const g = &b.body.geometry;
    const curve: nurbs.Curve = .{ .degree = 3, .knots = &knots, .points = &points[0] };
    var low: [SPLIT + 1]sew.EdgeSpec = undefined;
    var high: [SPLIT + 1]sew.EdgeSpec = undefined;
    for ([_]*[SPLIT + 1]sew.EdgeSpec{ &low, &high }, [_]f64{ 0, HIGH }) |ring, z| {
        var lifted = points[0];
        for (&lifted) |*q| q[2] = z * q[3];
        const ref = try g.addNurbsCurve(a, .{ .degree = 3, .knots = &knots, .points = &lifted });
        const image = try g.addLine2(a, .{ .o = .{ 0, z }, .d = .{ 1, 0 } });
        const first = try b.vertex(vec.add(curve.eval(0), .{ 0, 0, z }));
        var from = first;
        for (ring[0..SPLIT], 0..) |*e, k| {
            const t1 = 6 * @as(f64, @floatFromInt(k + 1)) / SPLIT;
            const to = try b.vertex(vec.add(curve.eval(t1), .{ 0, 0, z }));
            e.* = .{ .start = from, .end = to, .curve = ref, .t0 = 6 * @as(f64, @floatFromInt(k)) / SPLIT, .t1 = t1, .pcurve = image };
            from = to;
        }
        ring[SPLIT] = try b.straight(from, first);
    }
    // Up at the spline's start and at its end; the floor's and the roof's sides
    const up = [2]sew.EdgeSpec{ try b.straight(low[0].start, high[0].start), try b.straight(low[SPLIT].start, high[SPLIT].start) };
    var under: [SPLIT + 1]sew.EdgeSpec = undefined;
    for (0..SPLIT + 1) |k| under[k] = backwards(low[SPLIT - k]);
    // The wall: along the floor, up, back under the roof and down
    var wall: [2 * SPLIT + 2]sew.EdgeSpec = undefined;
    wall[0..SPLIT].* = low[0..SPLIT].*;
    wall[SPLIT] = up[1];
    for (0..SPLIT) |k| wall[SPLIT + 1 + k] = backwards(high[SPLIT - 1 - k]);
    wall[2 * SPLIT + 1] = backwards(up[0]);
    for ([_]usize{ 2 * SPLIT + 1, SPLIT }, [_]f64{ 0, 6 }) |k, u| wall[k].pcurve = try g.addLine2(a, .{ .o = .{ u, -wall[k].t0 }, .d = .{ 0, 1 } });
    const chord = [4]sew.EdgeSpec{ low[SPLIT], up[0], backwards(high[SPLIT]), backwards(up[1]) };
    for ([_][]sew.EdgeSpec{ &under, &high }) |ring| for (ring) |*e| {
        e.pcurve = .none;
    };
    const generator = try g.addNurbsCurve(a, .{ .degree = 3, .knots = &knots, .points = &points[1] });
    const box: @import("../geometry/types.zig").Box2 = .{ .min = .{ -40, -40 }, .max = .{ 40, 40 } };
    _ = try sew.sew(&b.body, &.{
        .{ .surface = try g.addPlane(a, .{ .frame = .init(.{ 0, 0, -OFF }, vec.X3, vec.neg(vec.Z3)) }), .loops = &.{.{ .edges = &under }}, .uv_box = box },
        .{ .surface = try g.addPlane(a, .{ .frame = .init(.{ 0, 0, HIGH + OFF }, vec.X3, vec.Z3) }), .loops = &.{.{ .edges = &high }}, .uv_box = box },
        .{ .surface = try g.addPlane(a, .{ .frame = .init(vec.ZERO3, vec.X3, vec.neg(vec.Y3)) }), .loops = &.{.{ .edges = &chord }}, .uv_box = box },
        .{ .surface = try g.addExtrusion(a, generator, vec.Z3), .loops = &.{.{ .edges = &wall }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 6, HIGH } } },
    }, .outer);
    const got = try mass.mass(&b.body, .{}, &diag);
    errdefer std.debug.print("volume {e}, bound {e}; area {e}\n", .{ got.volume, got.volume_error, got.area });
    // Between the caps' planes, and the wall's own way off its rims
    var sheet = try test_bodies.curveSheet(a, tol, curve, &diag);
    defer sheet.deinit();
    const area = (try mass.mass(&sheet, .{}, &diag)).area;
    try testing.expectApproxEqAbs(area * HIGH, got.volume, 2 * OFF * got.area);
    // The wall's strips a quarter of what is promised, and all its ribbons together as much: each
    // edge's as much again was five times that
    const wall_area = got.area - 2 * area - 40 * HIGH;
    try testing.expect(got.volume_error <= 2 * (ZONE_SHARE / 4.0) * tol.zone * wall_area + 8 * EPS * 40 * got.area);
    b.body.deinit();
}

test "accuracy: a number the geometry does not give is refused, never returned" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    var box = try primitives.box(a, tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    box.geometry.planes.items[0].frame.z = @splat(std.math.nan(f64));
    try testing.expectError(error.LimitExceeded, mass.mass(&box, .{}, &diag));
    try testing.expect(try integrals.shellSense(&box, .of(0), .{}, &diag) == .unmeasured);
}

test "accuracy: a measure whose rounding alone is past the promise is refused by its shell, by how much" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    var sheet = try test_bodies.longSplineSheet(a, tol, 7, &diag);
    defer sheet.deinit();
    var prism = try sweep.extrude(a, &sheet, .{ 0, 0, 2 }, .{}, &diag);
    defer prism.deinit();
    // A cap's plane a million off its edges: the ribbons down to it round by as many ulps
    for (prism.faces.items) |f| if (f.surface.kind == .plane) {
        const frame = &prism.geometry.planes.items[f.surface.index].frame;
        if (@abs(frame.z[2]) < 0.5) continue;
        frame.origin[2] += 1e6;
        break;
    };
    try testing.expectError(error.LimitExceeded, mass.mass(&prism, .{}, &diag));
    const found = diag.first().?;
    try testing.expectEqual(.limit_exceeded, found.code);
    try testing.expectEqual(.shell, found.entity.kind);
    try testing.expect(std.math.isFinite(found.measured) and found.measured > found.threshold);
}

/// What lies between `curve` and its chord, taken there and back: two faces on one outline, a
/// closed shell of nothing; or the first face alone. Not checked, as a measure's reader finds it.
fn lamina(curve: nurbs.Curve, closed: bool, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(a, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const range = curve.domain();
    var out: [2][2]sew.EdgeSpec = undefined;
    const start = try b.vertex(curve.eval(range.t0));
    const end = try b.vertex(curve.eval(range.t1));
    out[0][0] = .{ .start = start, .end = end, .curve = try b.body.geometry.addNurbsCurve(a, curve), .t0 = range.t0, .t1 = range.t1 };
    out[0][1] = try b.straight(end, start);
    for (out[0], 0..) |e, i| {
        out[1][1 - i] = e;
        out[1][1 - i].start = e.end;
        out[1][1 - i].end = e.start;
        out[1][1 - i].forward = !e.forward;
    }
    const top = try b.plane(.world, &.{});
    const under = try b.facingPlane(.init(vec.ZERO3, vec.X3, vec.neg(vec.Z3)), &.{});
    const box: @import("../geometry/types.zig").Box2 = .{ .min = .{ -40, -40 }, .max = .{ 40, 40 } };
    const faces = [2]sew.FaceSpec{
        .{ .surface = top, .loops = &.{.{ .edges = &out[0] }}, .uv_box = box },
        .{ .surface = under.surface, .same_sense = under.same_sense, .loops = &.{.{ .edges = &out[1] }}, .uv_box = box },
    };
    _ = try sew.sew(&b.body, faces[0..if (closed) 2 else 1], if (closed) .outer else .sheet);
    return b.body;
}

test "accuracy: a shell within its error has no sign, and one past the promise besides is said to be unmeasured, not passed" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    var sheet = try test_bodies.longSplineSheet(a, tol, 7, &diag);
    defer sheet.deinit();
    const wave = for (sheet.edges.items) |e| {
        if (e.curve.kind == .nurbs) break sheet.geometry.curve(e.curve).nurbs;
    } else unreachable;
    var flat = try lamina(wave, true, &diag);
    defer flat.deinit();
    for ([_]Affine{.identity} ++ askew(), 0..) |move, i| {
        errdefer std.debug.print("move {d}\n", .{i});
        // Moved by hand: a move checks what it made, and a solid that encloses nothing is no solid
        try testing.expectError(error.Degenerate, transform.transform(a, &flat, &move, .{}, &diag));
        try testing.expectEqual(.below_feature_size, diag.findings.items[diag.findings.items.len - 1].code);
        var moved = try flat.clone(a);
        defer moved.deinit();
        const g = &moved.geometry;
        for (g.points.items) |*p| p.* = move.point(p.*);
        for (g.point4_pool.items) |*q| q.* = vec.weighted(move.point(vec.project4(q.*)), q[3]);
        for (g.lines.items) |*l| l.* = .{ .o = move.point(l.o), .d = move.vector(l.d) };
        for (g.planes.items) |*p| p.frame = .init(move.point(p.frame.origin), move.vector(p.frame.x), move.vector(p.frame.z));
        try testing.expectEqual(true, (try integrals.shellSense(&moved, .of(0), .{}, &diag)).none > 0);
        // Halved too little for the promise: how far the volume may be from nothing nobody knows
        switch (try integrals.shellSense(&moved, .of(0), .{ .limits = .{ .subdivision_depth = 0 } }, &diag)) {
            .unmeasured => |f| try testing.expectEqual(.limit_exceeded, f.code),
            .outward, .inward, .none => return error.TestExpectedUnmeasured,
        }
        // Neither way round, so no void and nothing inside out
        try primitives.markVoids(&moved, &diag);
        try testing.expectEqual(.outer, moved.shell(.of(0)).kind);
        // Passed until the checker named a closed shell that encloses nothing
        var report = try check.run(a, &moved, .geometric);
        defer report.deinit(a);
        const named = for (report.findings.items) |f| {
            if (f.code == .below_feature_size and f.entity.kind == .shell) break true;
        } else false;
        try testing.expect(named);
    }
}

test "accuracy: a loop and a shell of an edge no rule can measure are named by the checker and refused as voids, not passed" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    // A weight whose square is no number
    const points = [3]vec.Vec4{ .{ 2, 0, 0, 1 }, .{ 1e200, 1e200, 0, 1e200 }, .{ 0, 0, 0, 1 } };
    const curve: nurbs.Curve = .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &points };
    var sheet = try lamina(curve, false, &diag);
    defer sheet.deinit();
    var solid = try lamina(curve, true, &diag);
    defer solid.deinit();
    var named: [2]bool = @splat(false);
    for ([_]*const Body{ &sheet, &solid }) |body| {
        var report = try check.run(a, body, .global);
        defer report.deinit(a);
        for (report.findings.items) |f| if (f.code == .limit_exceeded) {
            if (f.entity.kind == .loop) named[0] = true;
            if (f.entity.kind == .face or f.entity.kind == .shell) named[1] = true;
        };
    }
    try testing.expectEqual([2]bool{ true, true }, named);
    try testing.expectError(error.LimitExceeded, primitives.markVoids(&solid, &diag));
}

test "accuracy: a face one side of which no rule can measure is named so, and no sliver by the loops that are left" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    // A weight whose square is no number, and a hole in the face
    const points = [3]vec.Vec4{ .{ 2, 0, 0, 1 }, .{ 1e200, 1e200, 0, 1e200 }, .{ 0, 0, 0, 1 } };
    const corners = [4]Vec3{ .{ 0.9, 0.1, 0 }, .{ 0.9, 0.3, 0 }, .{ 1.1, 0.3, 0 }, .{ 1.1, 0.1, 0 } };
    var b = try primitives.Builder.init(a, tol, .sheet, &diag);
    defer b.deinit();
    defer b.body.deinit();
    const right = try b.vertex(.{ 2, 0, 0 });
    const left = try b.vertex(vec.ZERO3);
    const curve = try b.body.geometry.addNurbsCurve(a, .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &points });
    const outer = [2]sew.EdgeSpec{ .{ .start = right, .end = left, .curve = curve, .t0 = 0, .t1 = 1 }, try b.straight(left, right) };
    var at: [4]@import("../topology/types.zig").VertexIndex = undefined;
    for (&at, corners) |*v, p| v.* = try b.vertex(p);
    var hole: [4]sew.EdgeSpec = undefined;
    for (&hole, 0..) |*e, k| e.* = try b.straight(at[k], at[(k + 1) % 4]);
    const plane = try b.plane(.world, &.{});
    _ = try sew.sew(&b.body, &.{.{ .surface = plane, .loops = &.{ .{ .edges = &outer }, .{ .edges = &hole } }, .uv_box = .{ .min = .{ -40, -40 }, .max = .{ 40, 40 } } }}, .sheet);
    var report = try check.run(a, &b.body, .global);
    defer report.deinit(a);
    var unmeasured = false;
    for (report.findings.items) |f| {
        try testing.expect(f.code != .sliver_face);
        if (f.code == .limit_exceeded and f.entity.kind == .loop) unmeasured = true;
    }
    try testing.expect(unmeasured);
}

/// The area of `z = xy·k` over the rectangle [0, x] × [0, y], by Simpson's rule in `x` over the
/// closed form in `y`.
fn saddleArea(x: f64, y: f64, k: f64) f64 {
    const N = 2048;
    var sum: f64 = 0;
    for (0..N + 1) |i| {
        const at = x * @as(f64, @floatFromInt(i)) / N;
        // ∫ √(1 + k²y² + k²x²) dx over the other side
        const c = 1 + k * k * at * at;
        const root = @sqrt(c + k * k * y * y);
        const line = y * root / 2 + c / (2 * k) * std.math.asinh(k * y / @sqrt(c));
        sum += line * @as(f64, if (i == 0 or i == N) 1 else if (i % 2 == 1) 4 else 2);
    }
    return sum * x / N / 3;
}

test "accuracy: a NURBS surface: a box under a saddle" {
    for ([_]f64{ 1, 2, -1.5 }) |lift| {
        errdefer std.debug.print("lifted {d}\n", .{lift});
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        var body = try test_bodies.patchTopBox(a, tol, lift, &diag);
        defer body.deinit();
        const top = saddleArea(2, 3, lift / 6);
        const form: Form = .{ .volume = 6 * (16 + lift) / 4, .area = 6 + 8 + 12 + 2 * (4 + lift / 2) + 3 * (4 + lift / 2) + top, .folds = 2 * @sqrt(top) };
        try expect(&body, form);
        // The same patch by weights that only change how its parameters run
        const patch = body.geometry.surface(for (body.faces.items) |f| {
            if (f.surface.kind == .nurbs) break f.surface;
        } else unreachable).nurbs;
        for (@constCast(patch.points), [4]f64{ 1, 100, 1e-3, 0.1 }) |*q, w| q.* = vec.scale4(q.*, w);
        try expectMoved(&body, form, &([_]Affine{.identity} ++ askew()));
    }
}

test "accuracy: a NURBS surface whose rows' weights change over at more places than are kept is refused by its face, one with fewer measured" {
    // Along each row its weight hands over three times, each place `STEP` times nearer the row's
    // start than the last, and each row's nearer than the row's before
    const STEP = 2.1;
    const MOST = 10;
    const ALONG = 4;
    const BINOMIAL = [ALONG]f64{ 1, 3, 3, 1 };
    for ([_]usize{ 3, MOST }) |rows| {
        errdefer std.debug.print("{d} rows\n", .{rows});
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        var body = try test_bodies.patchTopBox(a, tol, 0, &diag);
        defer body.deinit();
        var points: [ALONG * MOST]vec.Vec4 = undefined;
        for (0..rows) |i| {
            var weight: f64 = 1;
            for (0..ALONG) |j| {
                if (j > 0) weight *= BINOMIAL[j - 1] / BINOMIAL[j] * std.math.pow(f64, STEP, @floatFromInt((ALONG - 1) * i + ALONG - j));
                points[j * rows + i] = vec.weighted(.{ 2 * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(rows - 1)), @floatFromInt(j), 4 }, weight);
            }
        }
        var knots: [2 * MOST]f64 = @splat(1);
        @memset(knots[0..rows], 0);
        const net = try body.geometry.addNurbsSurface(a, .{ .degree_u = @intCast(rows - 1), .degree_v = ALONG - 1, .knots_u = knots[0 .. 2 * rows], .knots_v = &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, .count_u = @intCast(rows), .count_v = ALONG, .points = points[0 .. ALONG * rows] });
        for (body.faces.items) |*f| {
            if (f.surface.kind != .nurbs) continue;
            f.surface = net;
            // Its sides are the net's: their images its box's, whatever pace they run at
            var it = traverse.Coedges.init(&body, f.first_loop);
            while (try it.next()) |c| {
                const e = body.edge(body.coedge(c).edge);
                const curve = body.geometry.curve(e.curve);
                const from = curve.eval(e.t0);
                const way = vec.scale(vec.sub(curve.eval(e.t1), from), 1 / (e.t1 - e.t0));
                const d: Vec2 = .{ way[0] / 2, way[1] / 3 };
                body.coedge(c).pcurve = try body.geometry.addLine2(a, .{ .o = .{ from[0] / 2 - d[0] * e.t0, from[1] / 3 - d[1] * e.t0 }, .d = d });
            }
        }
        if (rows < MOST) {
            const got = try mass.mass(&body, .{}, &diag);
            try testing.expectApproxEqAbs(24, got.volume, got.volume_error + 24 * FORM_ULPS * EPS);
            continue;
        }
        try testing.expectError(error.LimitExceeded, mass.mass(&body, .{}, &diag));
        try testing.expectEqualStrings("the places the weights of a face's surface change over at", diag.first().?.label);
    }
}

test "accuracy: a conic's bulge and moment by the series are the closed forms' where both hold, and a spline's half circle has a circle's" {
    // Either side of the place the one gives way to the other, and far below by its first term
    for ([_]f64{ 0.7, 0.75, 1, 1.5 }) |x| {
        const s = @sin(x);
        const closed = s - s * s * s / 3 - x * @cos(x);
        try testing.expectApproxEqRel(closed, integrals.segmentMoment(x), 1e-13);
        try testing.expectApproxEqRel(-closed, integrals.segmentMoment(-x), 1e-13);
    }
    const below = std.math.nextAfter(f64, 0.7, 0);
    try testing.expectApproxEqRel(integrals.segmentMoment(0.7), integrals.segmentMoment(below), 1e-13);
    try testing.expectApproxEqRel(2.0 / 15.0 * 1e-40, integrals.segmentMoment(1e-8), 1e-14);
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    // A quarter of a unit circle as a rational quadratic
    const w = std.math.sqrt1_2;
    const spline: curves.Curve = .{ .nurbs = .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &.{ .{ 1, 0, 0, 1 }, .{ w, w, 0, w }, .{ 0, 1, 0, 1 } } } };
    const circle: curves.Curve = .{ .circle = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 1 } };
    const free = try integrals.bulge(spline, 0, 1, vec.Z3, 0, &diag);
    const closed = try integrals.bulge(circle, 0, PI / 2.0, vec.Z3, 0, &diag);
    try testing.expectApproxEqAbs(PI / 4.0 - 0.5, closed.area, 1e-15);
    try testing.expectApproxEqAbs(closed.area, free.area, 1e-14);
    for (closed.moment, free.moment) |x, y| try testing.expectApproxEqAbs(x, y, 1e-14);
    try testing.expectApproxEqAbs(PI / 2.0, integrals.arcLength(spline, 0, 1).?, 1e-14);
    try testing.expectApproxEqAbs(PI / 2.0, integrals.arcLength(circle, 0, PI / 2.0).?, 1e-15);
    const ellipse: curves.Curve = .{ .ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = 3, .b = 0.02 } };
    try testing.expectApproxEqRel(ellipsePerimeter(3, 0.02), integrals.arcLength(ellipse, 1, 1 + 2 * PI).?, 1e-12);
}

test "accuracy: a measure that does not come to its promise within the limit is refused by its face, never returned" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    // A flat ellipse's side, whose speed two rules agree on only after some halvings
    var disc = try test_bodies.ellipseDisc(a, tol, vec.X3, vec.Y3, 100, 0.1, 0.4, 2.5, &diag);
    defer disc.deinit();
    var prism = try sweep.extrude(a, &disc, .{ 0, 0, 1 }, .{}, &diag);
    defer prism.deinit();
    _ = try mass.mass(&prism, .{}, &diag);
    try testing.expectError(error.LimitExceeded, mass.mass(&prism, .{ .limits = .{ .subdivision_depth = 1 } }, &diag));
    const found = diag.first().?;
    try testing.expectEqual(.limit_exceeded, found.code);
    try testing.expectEqual(.face, found.entity.kind);
    // Which way it is wound needs no more than the bound, which the volume is far past
    try testing.expect(try integrals.shellSense(&prism, .of(0), .{ .limits = .{ .subdivision_depth = 1 } }, &diag) == .outward);
}

test "accuracy: a face turned askew takes no more halvings than in place, its sides along the strips but for rounding" {
    var diag = Diagnostics.init(a);
    defer diag.deinit();
    var body = try test_bodies.patchTopBox(a, tol, 2, &diag);
    defer body.deinit();
    for ([_]Affine{.identity} ++ askew()) |move| {
        var moved = try transform.transform(a, &body, &move, .{}, &diag);
        defer moved.deinit();
        _ = try mass.mass(&moved, .{ .limits = .{ .subdivision_depth = 4 } }, &diag);
    }
}
