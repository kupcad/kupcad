const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const types = @import("types.zig");
const curves = @import("curves.zig");
const surfaces = @import("surfaces.zig");
const nurbs = @import("nurbs.zig");
const test_helpers = @import("../test_helpers.zig");
const expectVec = test_helpers.expectVec;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Frame = types.Frame;
const Surface = surfaces.Surface;
const Box2 = types.Box2;

const H: f64 = 1e-6;
const H2: f64 = 1e-4;
const PI = std.math.pi;
/// Angles a patch's box may start at, before the turn, in it and past it.
const BOX_STARTS = [_]f64{ -5, -PI, -0.3, 0, 2.6, 5.9, 9 };
/// Directions a planar curve in z = const is swept along askew, leaning every way, steep
/// and shallow.
/// The thin triangles of the frame test: random ones this many, their third corner this far
/// off the line of the first two (as a share of that side), placed up to `THIN_FAR` out.
const THIN_TRIANGLES: usize = 2000;
const THIN_HEIGHTS = [_]f64{ 1e-3, 1e-5, 1e-7 };
const THIN_FAR: f64 = 3e5;
const SKEW_DIRECTIONS = [_]Vec3{ .{ 1, 0, 1 }, .{ -1, 0, 1 }, .{ 0, 1, 1 }, .{ 0, -1, 1 }, .{ 1, 1, 1 }, .{ 2, 0, 1 }, .{ 1, 0, 0.5 }, .{ 1, 0, -1 }, .{ 1, 0, 3 }, .{ -3, 2, 0.4 } };

/// Derivatives against central differences, the normal unit and along `du × dv`.
fn expectContract(s: Surface, u: f64, v: f64) !void {
    const smp = s.sample(u, v);
    try expectVec(s.eval(u, v), smp.p, 1e-12);
    const du = vec.scale(vec.sub(s.eval(u + H, v), s.eval(u - H, v)), 1.0 / (2.0 * H));
    const dv = vec.scale(vec.sub(s.eval(u, v + H), s.eval(u, v - H)), 1.0 / (2.0 * H));
    try expectVec(du, smp.du, 1e-6);
    try expectVec(dv, smp.dv, 1e-6);
    const duu = vec.scale(vec.add(vec.sub(s.eval(u + H2, v), vec.scale(s.eval(u, v), 2.0)), s.eval(u - H2, v)), 1.0 / (H2 * H2));
    const dvv = vec.scale(vec.add(vec.sub(s.eval(u, v + H2), vec.scale(s.eval(u, v), 2.0)), s.eval(u, v - H2)), 1.0 / (H2 * H2));
    try expectVec(duu, smp.duu, 1e-5);
    try expectVec(dvv, smp.dvv, 1e-5);
    const duv = vec.scale(vec.sub(vec.sub(s.eval(u + H2, v + H2), s.eval(u + H2, v - H2)), vec.sub(s.eval(u - H2, v + H2), s.eval(u - H2, v - H2))), 1.0 / (4.0 * H2 * H2));
    try expectVec(duv, smp.duv, 1e-5);
    const n = s.normal(u, v);
    try testing.expectApproxEqAbs(@as(f64, 1), vec.length(n), 1e-12);
    if (vec.normalized(vec.cross(smp.du, smp.dv))) |cross| try expectVec(cross, n, 1e-9);
}

/// A point on the surface projects back to its parameters; one off it projects to the
/// nearest point (the tangents perpendicular to the way there).
fn expectProjection(s: Surface, u: f64, v: f64, off: Vec3) !void {
    const on = s.eval(u, v);
    const uv = s.project(on, 1e-12, 50);
    try testing.expectApproxEqAbs(u, uv[0], 1e-9);
    try testing.expectApproxEqAbs(v, uv[1], 1e-9);
    const p = vec.add(on, off);
    const foot = s.project(p, 1e-12, 50);
    const smp = s.sample(foot[0], foot[1]);
    const to = vec.sub(p, smp.p);
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(smp.du, to), 1e-7 * (1 + vec.length(smp.du)) * (1 + vec.length(to)));
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(smp.dv, to), 1e-7 * (1 + vec.length(smp.dv)) * (1 + vec.length(to)));
}

/// The box holds every sample of the patch.
fn expectBounds(s: Surface, box: Box2) !void {
    const b = s.bounds(box);
    var i: usize = 0;
    while (i <= 20) : (i += 1) {
        var j: usize = 0;
        while (j <= 20) : (j += 1) {
            const u = box.min[0] + (box.max[0] - box.min[0]) * @as(f64, @floatFromInt(i)) / 20.0;
            const v = box.min[1] + (box.max[1] - box.min[1]) * @as(f64, @floatFromInt(j)) / 20.0;
            try testing.expect(b.inflated(1e-9).contains(s.eval(u, v)));
        }
    }
}

const tilted = Frame.init(.{ 1, 2, 3 }, vec.normalized(.{ 1, -1, 0 }).?, vec.normalized(.{ 1, 1, 1 }).?);

test "Plane: the contract" {
    const s = Surface{ .plane = .{ .frame = tilted } };
    try expectContract(s, 0.3, -2);
    try expectProjection(s, 1.5, -0.5, vec.scale(tilted.z, 3));
    try expectBounds(s, .{ .min = .{ -1, -1 }, .max = .{ 2, 3 } });
    try testing.expectApproxEqAbs(@as(f64, 3), s.plane.height(vec.addScaled(tilted.origin, tilted.z, 3)), 1e-12);
    const b = s.bounds(.{ .min = .{ 0, 0 }, .max = .{ 1, 1 } });
    try testing.expect(b.contains(tilted.toWorld(.{ 0.5, 0.5, 0 })));
}

test "Cylinder: the contract, the seam, and tight bounds" {
    const s = Surface{ .cylinder = .{ .frame = tilted, .r = 2 } };
    try expectContract(s, 0.3, -2);
    try expectContract(s, 4.0, 1);
    try expectProjection(s, 1.0, 2.0, vec.scale(s.normal(1.0, 2.0), 3));
    // Past the seam the angle wraps into [0, 2π)
    const uv = s.project(s.eval(types.TWO_PI - 0.1, 1), 1e-12, 50);
    try testing.expectApproxEqAbs(types.TWO_PI - 0.1, uv[0], 1e-9);
    try expectBounds(s, .{ .min = .{ 0, -1 }, .max = .{ PI, 1 } });
    // An upright cylinder's half face: the box is exact
    const upright = Surface{ .cylinder = .{ .frame = Frame.world, .r = 2 } };
    const b = upright.bounds(.{ .min = .{ 0, 0 }, .max = .{ PI, 5 } });
    try expectVec(.{ -2, 0, 0 }, b.min, 1e-12);
    try expectVec(.{ 2, 2, 5 }, b.max, 1e-12);
    try testing.expect(s.isPeriodicU() and !s.isPeriodicV());
}

test "Cone: the contract, the apex, and the generator projection" {
    const cone = surfaces.Cone{ .frame = tilted, .r = 2, .half_angle = 0.4 };
    const s = Surface{ .cone = cone };
    try expectContract(s, 0.3, 1);
    try expectContract(s, 3.0, -1);
    try expectProjection(s, 2.0, 1.5, vec.scale(s.normal(2.0, 1.5), 1));
    try expectBounds(s, .{ .min = .{ 0, -1 }, .max = .{ PI, 3 } });
    // The apex is where the radius vanishes
    try testing.expectApproxEqAbs(@as(f64, 0), cone.radiusAt(cone.apexV()), 1e-12);
    try expectVec(cone.eval(0, cone.apexV()), cone.eval(2, cone.apexV()), 1e-12);
    // The normal is perpendicular to the generator direction and to the ring
    const smp = s.sample(1, 1);
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(s.normal(1, 1), smp.dv), 1e-12);
    try testing.expect(s.isPeriodicU());
}

test "Sphere: the contract, the poles, the box of an octant" {
    const s = Surface{ .sphere = .{ .frame = tilted, .r = 3 } };
    try expectContract(s, 0.3, 0.2);
    try expectContract(s, 4.0, -1.2);
    try expectProjection(s, 1.0, 0.5, vec.scale(s.normal(1.0, 0.5), 2));
    try expectBounds(s, .{ .min = .{ 0, -PI / 2.0 }, .max = .{ PI, PI / 2.0 } });
    // At the poles the normal is still the axis
    try expectVec(tilted.z, s.normal(1.0, PI / 2.0), 1e-12);
    try expectVec(vec.neg(tilted.z), s.normal(2.0, -PI / 2.0), 1e-12);
    // An octant of the unit sphere at the origin: exactly the unit cube's corner
    const unit = Surface{ .sphere = .{ .frame = Frame.world, .r = 1 } };
    const b = unit.bounds(.{ .min = .{ 0, 0 }, .max = .{ PI / 2.0, PI / 2.0 } });
    try expectVec(.{ 0, 0, 0 }, b.min, 1e-12);
    try expectVec(.{ 1, 1, 1 }, b.max, 1e-12);
    // A patch straddling the x extreme: the interior extreme is found
    const c = unit.bounds(.{ .min = .{ -0.0, -0.5 }, .max = .{ 0.5, 0.5 } });
    try testing.expectApproxEqAbs(@as(f64, 1), c.max[0], 1e-12);
    // Wherever the turn is started (find ms): only the first turn's extremes were found
    for (BOX_STARTS) |from| try expectBounds(s, .{ .min = .{ from, -0.5 }, .max = .{ from + 4, 1.2 } });
    try testing.expect(!s.isPeriodicV());
}

test "Torus: the contract and the box of a patch" {
    const s = Surface{ .torus = .{ .frame = tilted, .major = 5, .minor = 1 } };
    try expectContract(s, 0.3, 0.2);
    try expectContract(s, 4.0, 4.0);
    try expectProjection(s, 1.0, 0.5, vec.scale(s.normal(1.0, 0.5), 0.5));
    try expectBounds(s, .{ .min = .{ 0, 0 }, .max = .{ PI, PI } });
    try expectBounds(s, .{ .min = .{ PI, PI }, .max = .{ types.TWO_PI, types.TWO_PI } });
    // A whole torus at the origin: the box is exact
    const flat = Surface{ .torus = .{ .frame = Frame.world, .major = 5, .minor = 1 } };
    const b = flat.bounds(.{ .min = .{ 0, 0 }, .max = .{ types.TWO_PI, types.TWO_PI } });
    try expectVec(.{ -6, -6, -1 }, b.min, 1e-12);
    try expectVec(.{ 6, 6, 1 }, b.max, 1e-12);
    // Wherever its turns are started
    for (BOX_STARTS) |from| {
        const c = flat.bounds(.{ .min = .{ from, -from }, .max = .{ from + types.TWO_PI, types.TWO_PI - from } });
        try expectVec(.{ -6, -6, -1 }, c.min, 1e-12);
        try expectVec(.{ 6, 6, 1 }, c.max, 1e-12);
        try expectBounds(s, .{ .min = .{ from, from - 1 }, .max = .{ from + 2, from + 3 } });
    }
    try testing.expect(s.isPeriodicU() and s.isPeriodicV());
}

test "Extrusion: a circle along a direction is a cylinder" {
    const circle = curves.Circle.inPlane(.{ 1, 2, 3 }, vec.Z3, 2);
    const s = Surface{ .extrusion = .{ .curve = .{ .circle = circle }, .d = vec.Z3 } };
    const cyl = Surface{ .cylinder = .{ .frame = Frame.init(.{ 1, 2, 3 }, circle.x, vec.Z3), .r = 2 } };
    var u: f64 = 0;
    while (u < types.TWO_PI) : (u += 0.5) {
        try expectVec(cyl.eval(u, 1.5), s.eval(u, 1.5), 1e-12);
        try expectVec(cyl.normal(u, 1.5), s.normal(u, 1.5), 1e-12);
    }
    try expectContract(s, 0.7, 2);
    try expectProjection(s, 1.0, 2.0, vec.scale(s.normal(1.0, 2.0), 3));
    try expectBounds(s, .{ .min = .{ 0, -1 }, .max = .{ 2, 4 } });
    const b = s.bounds(.{ .min = .{ 0, 0 }, .max = .{ types.TWO_PI, 5 } });
    try expectVec(.{ -1, 0, 3 }, b.min, 1e-12);
    try expectVec(.{ 3, 4, 8 }, b.max, 1e-12);
}

test "Extrusion: a circle or an ellipse swept askew projects every point of its surface to its own parameters, however the direction leans (the seed moved into the generator's plane)" {
    // A disc of radius 2 swept along (1, 0, 1) had the checker find its side 3.02 off its
    // own bottom edge: the seed moved a point square to the direction, not into the
    // circle's plane, and the refinement settled on the far side of the circle
    const circle = curves.Circle.inPlane(.{ 1, 2, 3 }, vec.Z3, 2);
    const ellipse = curves.Ellipse{ .c = .{ -1, 0, 2 }, .x = vec.X3, .y = vec.Y3, .a = 3, .b = 1 };
    for ([_]curves.Curve{ .{ .circle = circle }, .{ .ellipse = ellipse } }) |curve| {
        for (SKEW_DIRECTIONS) |direction| {
            errdefer std.debug.print("{s} along {any}\n", .{ @tagName(curve), direction });
            const s = Surface{ .extrusion = .{ .curve = curve, .d = vec.normalized(direction).? } };
            var u: f64 = 0.05;
            while (u < types.TWO_PI) : (u += 0.3) {
                for ([_]f64{ -1, 0, 2.5 }) |v| try expectProjection(s, u, v, vec.scale(s.normal(u, v), 0.1));
            }
        }
    }
}

test "Revolution: a line about the axis is a cone, a semicircle a sphere, with the generator off the axis plane" {
    // The generator from (1, 0, 0) to (3, 0, 4) about z
    const gen = curves.Line.through(.{ 1, 0, 0 }, .{ 3, 0, 4 }).?;
    const s = Surface{ .revolution = .{ .curve = .{ .line = gen }, .frame = Frame.world } };
    const len = vec.distance(.{ 1, 0, 0 }, .{ 3, 0, 4 });
    try expectVec(.{ 0, 2, 2 }, s.eval(PI / 2.0, len / 2.0), 1e-12);
    try expectContract(s, 1.0, 2.0);
    try expectContract(s, 4.5, 0.5);
    // The matching cone: radius 1 at v = 0, half-angle atan(2/4)
    const cone = Surface{ .cone = .{ .frame = Frame.world, .r = 1, .half_angle = std.math.atan(@as(f64, 0.5)) } };
    try expectVec(cone.eval(1.0, 2.0), s.eval(1.0, 2.0 * @cos(std.math.atan(@as(f64, 0.5))) / @cos(std.math.atan(@as(f64, 0.5)))), 1e-9);
    try expectVec(cone.normal(1.0, 2.0), s.normal(1.0, 2.0), 1e-9);
    try expectProjection(s, 1.0, 2.0, vec.scale(s.normal(1.0, 2.0), 1));
    try expectBounds(s, .{ .min = .{ 0, 0 }, .max = .{ PI, len } });

    // A generator at angle 1 rad about the axis: the surface's u is measured from there
    const off = curves.Circle{ .c = .{ 4 * @cos(1.0), 4 * @sin(1.0), 0 }, .x = .{ @cos(1.0), @sin(1.0), 0 }, .y = vec.Z3, .r = 1 };
    const torus = Surface{ .revolution = .{ .curve = .{ .circle = off }, .frame = Frame.init(vec.ZERO3, off.x, vec.Z3) } };
    const exact = Surface{ .torus = .{ .frame = Frame.world, .major = 4, .minor = 1 } };
    try expectVec(exact.eval(1.0 + 0.3, 0.7), torus.eval(0.3, 0.7), 1e-12);
    try expectContract(torus, 0.3, 0.7);
    try expectProjection(torus, 0.3, 0.7, vec.scale(torus.normal(0.3, 0.7), 0.4));
    try expectBounds(torus, .{ .min = .{ 0, 0 }, .max = .{ 2, 3 } });

    // At the axis (a pole) the normal is still unit, along the axis
    const meridian = curves.Circle{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Z3, .r = 3 };
    const sphere = Surface{ .revolution = .{ .curve = .{ .circle = meridian }, .frame = Frame.world } };
    try expectVec(vec.Z3, sphere.normal(0.5, PI / 2.0), 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 3), vec.length(sphere.eval(2.0, 1.0)), 1e-12);
}

test "Revolution: a place is found on the generator's side of the axis the frame says, its first point on the axis or past it" {
    // An ellipse about a centre on the axis, whose parameter 0 is a pole, and one about a centre
    // past the axis, whose parameter 0 is on the far side; the part at x > 0 of each
    const poles = curves.Ellipse{ .c = vec.ZERO3, .x = vec.Z3, .y = vec.X3, .a = 3, .b = 1 };
    const lens = curves.Ellipse{ .c = .{ -0.5, 0, 0 }, .x = vec.neg(vec.X3), .y = vec.Z3, .a = 1, .b = 2 };
    for ([_]curves.Ellipse{ poles, lens }, [_][2]f64{ .{ 0.1, PI - 0.1 }, .{ PI - 1, PI + 1 } }) |oval, part| {
        const s = Surface{ .revolution = .{ .curve = .{ .ellipse = oval }, .frame = Frame.world } };
        for (0..9) |i| for (0..9) |k| {
            const u = 0.3 + 0.7 * @as(f64, @floatFromInt(i));
            const v = part[0] + (part[1] - part[0]) * @as(f64, @floatFromInt(k)) / 8;
            const uv = s.project(s.eval(u, v), 1e-12, 50);
            try testing.expectApproxEqAbs(u, uv[0], 1e-9);
            try testing.expectApproxEqAbs(v, uv[1], 1e-9);
        };
    }
}

/// The NURBS form of the patch lies on the surface, and the box's corners are its corners.
fn expectNurbsOnSurface(s: Surface, box: Box2) !void {
    var data = try s.toNurbs(testing.allocator, box);
    defer data.deinit(testing.allocator);
    try testing.expect(data.view().isValid());
    const n = Surface{ .nurbs = data.view() };
    var i: usize = 0;
    while (i <= 8) : (i += 1) {
        var j: usize = 0;
        while (j <= 8) : (j += 1) {
            const u = box.min[0] + (box.max[0] - box.min[0]) * @as(f64, @floatFromInt(i)) / 8.0;
            const v = box.min[1] + (box.max[1] - box.min[1]) * @as(f64, @floatFromInt(j)) / 8.0;
            const p = n.eval(u, v);
            const foot = s.project(p, 1e-12, 50);
            try testing.expectApproxEqAbs(@as(f64, 0), vec.distance(p, s.eval(foot[0], foot[1])), 1e-9);
        }
    }
    try expectVec(s.eval(box.min[0], box.min[1]), n.eval(box.min[0], box.min[1]), 1e-9);
    try expectVec(s.eval(box.max[0], box.max[1]), n.eval(box.max[0], box.max[1]), 1e-9);
    try expectVec(s.eval(box.min[0], box.max[1]), n.eval(box.min[0], box.max[1]), 1e-9);
}

test "toNurbs: every kind's NURBS form lies on it" {
    const box = Box2{ .min = .{ 0.2, -0.5 }, .max = .{ 2.0, 1.1 } };
    try expectNurbsOnSurface(.{ .plane = .{ .frame = tilted } }, box);
    try expectNurbsOnSurface(.{ .cylinder = .{ .frame = tilted, .r = 2 } }, box);
    try expectNurbsOnSurface(.{ .cone = .{ .frame = tilted, .r = 2, .half_angle = 0.4 } }, box);
    try expectNurbsOnSurface(.{ .sphere = .{ .frame = tilted, .r = 3 } }, box);
    try expectNurbsOnSurface(.{ .torus = .{ .frame = tilted, .major = 5, .minor = 1 } }, .{ .min = .{ 0.2, 0.5 }, .max = .{ 2.0, 4.0 } });
    const circle = curves.Circle.inPlane(.{ 1, 2, 3 }, vec.Z3, 2);
    try expectNurbsOnSurface(.{ .extrusion = .{ .curve = .{ .circle = circle }, .d = vec.Z3 } }, box);
    const gen = curves.Line.through(.{ 1, 0, 0 }, .{ 3, 0, 4 }).?;
    try expectNurbsOnSurface(.{ .revolution = .{ .curve = .{ .line = gen }, .frame = Frame.world } }, .{ .min = .{ 0.2, 0.5 }, .max = .{ 2.0, 3.0 } });
    var ell = try nurbs.ellipseArc(testing.allocator, vec.ZERO3, vec.X3, vec.Y3, 4, 2, 0, std.math.pi);
    defer ell.deinit(testing.allocator);
    var swept = try nurbs.extrusion(testing.allocator, ell.view(), vec.Z3, 0, 5);
    defer swept.deinit(testing.allocator);
    // Inside its domain, [0, π] × [0, 5]
    try expectNurbsOnSurface(.{ .nurbs = swept.view() }, .{ .min = .{ 0.2, 0.5 }, .max = .{ 2.0, 4.0 } });
    // A curve's NURBS form, through the union
    const c = curves.Curve{ .ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = 4, .b = 2 } };
    var arc = try c.toNurbs(testing.allocator, 0.5, 2.5);
    defer arc.deinit(testing.allocator);
    try expectVec(c.eval(0.5), arc.view().eval(0.5), 1e-12);
    try expectVec(c.eval(2.5), arc.view().eval(2.5), 1e-12);
    var sub = try (curves.Curve{ .nurbs = arc.view() }).toNurbs(testing.allocator, 1.0, 2.0);
    defer sub.deinit(testing.allocator);
    try expectVec(arc.view().eval(1.5), sub.view().eval(1.5), 1e-12);
}

test "NURBS surface: the contract through the union" {
    var circle = try nurbs.circleArc(testing.allocator, vec.ZERO3, vec.X3, vec.Y3, 2, 0, types.TWO_PI);
    defer circle.deinit(testing.allocator);
    var cyl = try nurbs.extrusion(testing.allocator, circle.view(), vec.Z3, 0, 5);
    defer cyl.deinit(testing.allocator);
    const s = Surface{ .nurbs = cyl.view() };
    try expectContract(s, 0.7, 2);
    try expectContract(s, 3.5, 4);
    try expectProjection(s, 1.0, 2.0, vec.scale(s.normal(1.0, 2.0), 3));
    try expectBounds(s, .{ .min = .{ 0, 0 }, .max = .{ 3, 5 } });
    try testing.expect(!s.isPeriodicU());
}

test "Frame.init: a reference direction nearly square to the axis is made square, one exactly square kept bit for bit" {
    // The audit of 2026-12-06, G3: a hull's thin triangle's frame, its edge's direction
    // against the normal crossed from it, was 375 ulps from orthonormal and refused
    var prng = std.Random.DefaultPrng.init(0x6d3);
    const random = prng.random();
    var raw_off: usize = 0;
    for (THIN_HEIGHTS) |height| for (0..THIN_TRIANGLES) |_| {
        var p: [3]Vec3 = undefined;
        const at: Vec3 = .{ (random.float(f64) * 2 - 1) * THIN_FAR, (random.float(f64) * 2 - 1) * THIN_FAR, (random.float(f64) * 2 - 1) * THIN_FAR };
        const side: Vec3 = vec.normalized(.{ random.float(f64) * 2 - 1, random.float(f64) * 2 - 1, random.float(f64) * 2 - 1 }) orelse continue;
        const off = vec.normalized(vec.cross(side, .{ random.float(f64), random.float(f64), random.float(f64) })) orelse continue;
        p[0] = at;
        p[1] = vec.addScaled(at, side, 1 + random.float(f64));
        p[2] = vec.addScaled(vec.addScaled(at, side, random.float(f64)), off, height);
        // As the hull and polyhedron build a face's frame
        const n = vec.normalized(vec.cross(vec.sub(p[1], p[0]), vec.sub(p[2], p[0]))) orelse continue;
        const x = vec.normalized(vec.sub(p[1], p[0])).?;
        const raw: Frame = .{ .origin = p[0], .x = x, .y = vec.cross(n, x), .z = n };
        raw_off += @intFromBool(!types.orthonormal(raw.skew()));
        const f = Frame.init(p[0], x, n);
        errdefer std.debug.print("skew {e}\n", .{f.skew()});
        try testing.expect(types.orthonormal(f.skew()));
        try testing.expect(vec.dot(f.x, x) > 0.999);
    };
    // The case the test is for: some of them were off as built
    try testing.expect(raw_off > 0);
    // Exactly square: kept as given, bit for bit
    const exact = [_][2]Vec3{
        .{ vec.X3, vec.Z3 },
        .{ vec.neg(vec.Y3), vec.neg(vec.X3) },
        .{ vec.normalized(.{ 1, -1, 0 }).?, vec.normalized(.{ 1, 1, 1 }).? },
        .{ vec.perpendicular(vec.normalized(.{ 0.3, -2, 5 }).?), vec.normalized(.{ 0.3, -2, 5 }).? },
    };
    for (exact) |pair| {
        if (vec.dot(pair[0], pair[1]) != 0) continue;
        const f = Frame.init(vec.ZERO3, pair[0], pair[1]);
        try testing.expectEqual(pair[0], f.x);
        try testing.expectEqual(vec.cross(pair[1], pair[0]), f.y);
    }
    try testing.expectEqual(vec.X3, Frame.init(vec.ZERO3, vec.X3, vec.Z3).x);
}

test "Extrusion: a spline swept askew projects every point of its surface to its own place, however high (its place is sought as seen along the direction)" {
    const points = [_]vec.Vec4{ .{ 0, 0, 0, 1 }, .{ 1, 3, 0, 1 }, .{ 2, -3, 0, 1 }, .{ 3, 3, 0, 1 }, .{ 4, -3, 0, 1 }, .{ 5, 0, 0, 1 } };
    const curve: nurbs.Curve = .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 2, 3, 3, 3, 3 }, .points = &points };
    for ([_]Vec3{ vec.Z3, .{ 0.6, 0, 0.8 }, .{ -0.8, 0, 0.6 } }) |d| {
        const side: surfaces.Extrusion = .{ .curve = .{ .nurbs = curve }, .d = d };
        for ([_]f64{ -20, -1, 0, 1, 5, 20 }) |height| for (0..31) |i| {
            const t = @as(f64, @floatFromInt(i)) / 10;
            const p = side.eval(t, height);
            const uv = side.project(p, 1e-9, 50);
            try testing.expect(vec.distance(side.eval(uv[0], uv[1]), p) <= 1e-8);
        };
    }
}

/// Parts of a curve, in shares of the whole, and how high a part swept along is.
const SWEPT_PARTS = [_][2]f64{ .{ 0, 0.5 }, .{ 0.2, 0.75 }, .{ 0.4, 1 } };
const SWEPT_HIGH: f64 = 1.3;
/// The samples of a curve, and the thirds about the least of them, a distance is sought by.
const SWEPT_SAMPLES: usize = 200;
const SWEPT_THIRDS: usize = 70;

/// The least distance from `p` to the segments `SWEPT_HIGH` long along `d` from the curve between
/// `from` and `to`: about every sample no farther than those beside it.
fn sweptDistance(curve: curves.Curve, d: Vec3, from: f64, to: f64, p: Vec3) f64 {
    const Swept = struct {
        fn at(c: curves.Curve, way: Vec3, t: f64, q: Vec3) f64 {
            const foot = c.eval(t);
            return vec.distance(vec.addScaled(foot, way, std.math.clamp(vec.dot(vec.sub(q, foot), way), 0, SWEPT_HIGH)), q);
        }
    };
    const step = (to - from) / @as(f64, @floatFromInt(SWEPT_SAMPLES));
    var best = std.math.inf(f64);
    for (0..SWEPT_SAMPLES + 1) |k| {
        const t = from + step * @as(f64, @floatFromInt(k));
        var lo = @max(from, t - step);
        var hi = @min(to, t + step);
        const here = Swept.at(curve, d, t, p);
        best = @min(best, here);
        if (Swept.at(curve, d, lo, p) < here or Swept.at(curve, d, hi, p) < here) continue;
        for (0..SWEPT_THIRDS) |_| {
            const a = lo + (hi - lo) / 3;
            const b = hi - (hi - lo) / 3;
            if (Swept.at(curve, d, a, p) < Swept.at(curve, d, b, p)) hi = b else lo = a;
        }
        best = @min(best, Swept.at(curve, d, (lo + hi) / 2, p));
    }
    return best;
}

test "Extrusion: the nearest place of a part swept askew is found where the curve's nearest is under the point past the part's ends, or is not the nearest seen along the direction" {
    // The gap to a hollow half an ellipse round swept askew was 0.398 where it is 0.307, and to a
    // half disc 0.3 of its size too much (the review of m5-far, 2027-01-02)
    const points = [_]vec.Vec4{ .{ 2, 0, 0, 1 }, .{ 1.5, 3, 0, 1 }, .{ 2, -4, 0, 2 }, .{ -0.4, 3, 0, 1 }, .{ -1, -3, 0, 1 }, .{ -2, 0, 0, 1 } };
    const grid = 5;
    for ([_]curves.Curve{
        .{ .circle = curves.Circle.inPlane(vec.ZERO3, vec.Z3, 2) },
        .{ .ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = 2, .b = 1 } },
        .{ .ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.neg(vec.Y3), .a = 0.5, .b = 2 } },
        .{ .nurbs = .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 2, 3, 3, 3, 3 }, .points = &points } },
    }) |curve| for (SKEW_DIRECTIONS ++ [_]Vec3{vec.Z3}) |direction| for (SWEPT_PARTS) |part| {
        const d = vec.normalized(direction).?;
        const s: Surface = .{ .extrusion = .{ .curve = curve, .d = d } };
        const whole = curve.domain();
        const from = part[0] * whole.span();
        const to = part[1] * whole.span();
        var inside: usize = 0;
        for (0..grid) |i| for (0..grid) |j| for (0..grid) |k| {
            const share: Vec3 = .{ @floatFromInt(i), @floatFromInt(j), @floatFromInt(k) };
            const p = vec.addScaled(.{ share[0] - 1.9, share[1] - 2.1, 0 }, d, 0.4 * share[2] - 0.1);
            const want = sweptDistance(curve, d, from, to, p);
            // At an edge of the part, or at the place found in it
            var got = std.math.inf(f64);
            errdefer std.debug.print("{s} along {any} from {d} to {d}, the point {any}: {d} where it is {d}\n", .{ @tagName(curve), direction, from, to, p, got, want });
            for ([_]f64{ 0, SWEPT_HIGH }) |high| {
                const q = vec.addScaled(p, d, -high);
                got = @min(got, vec.distance(curve.eval(curve.projectWithin(q, from, to, 1e-10, 64)), q));
            }
            for ([_]f64{ from, to }) |t| {
                const a = curve.eval(t);
                got = @min(got, vec.distance(vec.addScaled(a, d, std.math.clamp(vec.dot(vec.sub(p, a), d), 0, SWEPT_HIGH)), p));
            }
            if (s.projectWithin(p, .{ .min = .{ from, 0 }, .max = .{ to, SWEPT_HIGH } }, 1e-10, 64)) |uv| {
                try testing.expect(uv[0] >= from and uv[0] <= to and uv[1] >= 0 and uv[1] <= SWEPT_HIGH);
                const own = vec.distance(s.eval(uv[0], uv[1]), p);
                if (own < got - 1e-9) inside += 1;
                got = @min(got, own);
            }
            // Each a place of the part, so none is nearer than the nearest
            try testing.expect(got <= want + 1e-9);
            // And of the whole, all along
            const uv = s.project(p, 1e-10, 64);
            try testing.expect(vec.distance(s.eval(uv[0], uv[1]), p) <= want + 1e-9);
        };
        try testing.expect(inside > 0);
    };
}

test "Surface.widest: the most du is long between two v, at an end or at a turn of the tube between them, a lens's tube past the axis too" {
    const f = Frame.world;
    const pi = std.math.pi;
    const kinds = [_]Surface{
        .{ .cylinder = .{ .frame = f, .r = 2 } },
        .{ .cone = .{ .frame = f, .r = 1, .half_angle = 0.4 } },
        .{ .sphere = .{ .frame = f, .r = 3 } },
        .{ .torus = .{ .frame = f, .major = 5, .minor = 1 } },
        .{ .torus = .{ .frame = f, .major = 1, .minor = 3 } },
        .{ .torus = .{ .frame = f, .major = -1, .minor = 3 } },
    };
    const N = 4000;
    for (kinds) |s| for ([_][2]f64{ .{ -pi / 2.0, pi / 2.0 }, .{ -1.5, -0.2 }, .{ 0.3, 1.2 }, .{ -0.1, 1.4 }, .{ 1, 4 }, .{ 0, 2 * pi }, .{ 2, 3 }, .{ 3.2, 6 } }) |v| {
        if (s == .sphere and v[1] > 2) continue;
        var most: f64 = 0;
        for (0..N + 1) |k| most = @max(most, vec.length(s.sample(0.7, v[0] + (v[1] - v[0]) * @as(f64, @floatFromInt(k)) / N).du));
        const widest = s.widest(v[0], v[1]).?;
        try testing.expect(widest >= most - 1e-12 and widest <= most + 1e-5);
    };
    try testing.expectEqual(null, (Surface{ .plane = .{ .frame = f } }).widest(0, 1));
}

/// `curve`, a line, a conic or a NURBS of at most two points kept in `points`, given in `f`'s
/// coordinates, in the world's.
fn curveIn(f: Frame, curve: curves.Curve, points: *[2]vec.Vec4) curves.Curve {
    return switch (curve) {
        .line => |c| .{ .line = .{ .o = f.toWorld(c.o), .d = f.toWorldDir(c.d) } },
        .circle => |c| .{ .circle = .{ .c = f.toWorld(c.c), .x = f.toWorldDir(c.x), .y = f.toWorldDir(c.y), .r = c.r } },
        .ellipse => |c| .{ .ellipse = .{ .c = f.toWorld(c.c), .x = f.toWorldDir(c.x), .y = f.toWorldDir(c.y), .a = c.a, .b = c.b } },
        .nurbs => |c| spline: {
            for (c.points, points[0..c.points.len]) |from, *to| to.* = vec.weighted(f.toWorld(vec.project4(from)), from[3]);
            break :spline .{ .nurbs = .{ .degree = c.degree, .knots = c.knots, .points = points[0..c.points.len] } };
        },
    };
}

test "Revolution: how far the generator's range lies off the half-plane its frame names, out of its plane or past the axis, of every kind, in place and askew, a range of any length" {
    const spline = nurbs.Curve{ .degree = 1, .knots = &.{ 0, 0, 1, 1 }, .points = &.{ .{ -0.25, 0.1, 0, 1 }, .{ 2, 0, 1, 1 } } };
    // In the frame's coordinates, x the side and z the axis
    for ([_]struct { curve: curves.Curve, range: [2]f64, off: f64 }{
        .{ .curve = .{ .line = .{ .o = .{ 1, 0, 0 }, .d = .{ 0, 0, 1 } } }, .range = .{ 0, 5 }, .off = 0 },
        .{ .curve = .{ .line = .{ .o = .{ 1, 0, 0 }, .d = .{ -1, 0, 0 } } }, .range = .{ 0, 1.5 }, .off = 0.5 },
        .{ .curve = .{ .circle = .{ .c = .{ 2, 0, 0 }, .x = vec.X3, .y = vec.Z3, .r = 2.5 } }, .range = .{ -1, 1 }, .off = 0 },
        .{ .curve = .{ .circle = .{ .c = .{ 2, 0, 0 }, .x = vec.X3, .y = vec.Z3, .r = 2.5 } }, .range = .{ 3, 4 }, .off = 0.5 },
        .{ .curve = .{ .ellipse = .{ .c = .{ 2, -0.5, 0 }, .x = vec.X3, .y = vec.Y3, .a = 1, .b = 0.25 } }, .range = .{ 0, 2 * PI }, .off = 0.75 },
        .{ .curve = .{ .ellipse = .{ .c = .{ 2, 0.5, 0 }, .x = vec.X3, .y = vec.Y3, .a = 1, .b = 0.25 } }, .range = .{ -1e300, 1e300 }, .off = 0.75 },
        .{ .curve = .{ .nurbs = spline }, .range = .{ 0, 1 }, .off = 0.25 },
    }, 0..) |case, k| for ([_]Frame{ Frame.world, tilted }) |frame| {
        errdefer std.debug.print("case {d}\n", .{k});
        var points: [2]vec.Vec4 = undefined;
        const s = surfaces.Revolution{ .curve = curveIn(frame, case.curve, &points), .frame = frame };
        try testing.expectApproxEqAbs(case.off, @max(s.offHalfPlane(case.range[0], case.range[1]), 0), 1e-12);
    };
}
