//! A plane against each surface kind: a plane across, along and beside another; a cylinder
//! along the normal (a circle), lying in the plane (two lines, one at its crown) and tilted
//! (an ellipse), and lying tilted within the zone over the region; a cone along its axis and
//! across it (refused), and beside its apex; a sphere cut, and at its poles; a torus cut
//! through its tube (its inner circle however small), at its crown and across its axis
//! (refused); an axis a rounding off the normal cut as the normal, and a cone or a torus
//! leaning within the zone in the circle it has there; every axis the zone off along or
//! across to rounding refused. Whether a plane at a crown
//! crosses a face is `boolean/section_test.zig`'s.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const curve_surface = @import("curve_surface.zig");
const surface_surface = @import("surface_surface.zig");
const test_helpers = @import("../test_helpers.zig");
const expectVec = test_helpers.expectVec;
const Plane = curve_surface.Plane;
const Frame = geometry.Frame;
const Surface = surfaces.Surface;
const Trace = surface_surface.Trace;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
const CLOSE = 1e-9;
/// How near its size a circle 1e-9 under a crown comes: the plane's height's rounding, 9e-16,
/// over that depth.
const CROWN_CLOSE = 1e-6;
/// The size of the region every case is cut over.
const EXTENT = 20;
/// A lying cylinder's tilt out of the plane: within the zone over `EXTENT`.
const TILT: f64 = 4e-7;
/// A flat cone's half-angle (its tangent 10) and a steep one's (its tangent a thousandth).
const FLAT_HALF_ANGLE: f64 = 1.4711276743037347;
const STEEP_HALF_ANGLE: f64 = 1e-3;

/// The region every case is cut over, on a solid of its own size.
fn regionAt(height: f64) surface_surface.Region {
    return .{ .near = .{ 0, 0, height }, .extent = EXTENT, .scale = EXTENT };
}

fn traceAt(surface: Surface, height: f64) !Trace {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    return surface_surface.planeSurface(Plane.level(height), surface, regionAt(height), tol, &diag);
}

fn expectRefused(surface: Surface, height: f64) !void {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.NotImplemented, surface_surface.planeSurface(Plane.level(height), surface, regionAt(height), tol, &diag));
    try testing.expectEqual(.not_implemented, diag.first().?.code);
}

/// A circle turning counter-clockwise seen from above, about `c` of radius `r`.
fn expectCircle(c: Vec3, r: f64, curve: curves.Curve) !void {
    const circle = curve.circle;
    try expectVec(c, circle.c, CLOSE);
    try testing.expectApproxEqAbs(r, circle.r, CLOSE);
    try expectVec(vec.Z3, circle.normal(), CLOSE);
}

test "planeSurface: a plane across another is a line in both; parallel ones coincide or miss" {
    const wall: Surface = .{ .plane = .{ .frame = Frame.fromAxis(.{ 3, 0, 0 }, vec.normalized(.{ 1, 1, 0 }).?) } };
    const cut = try traceAt(wall, 4);
    try testing.expectEqual(.curves, cut.kind);
    const line = cut.curves[0].line;
    try testing.expectApproxEqAbs(@as(f64, 4), line.o[2], CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 0), line.d[2], CLOSE);
    // On the wall: (p − (3, 0, 0))·n = 0
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(vec.sub(line.o, .{ 3, 0, 0 }), vec.normalized(.{ 1, 1, 0 }).?), CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(line.d, .{ 1, 1, 0 }), CLOSE);
    const floor: Surface = .{ .plane = .{ .frame = Frame.fromAxis(.{ 5, 5, 2 }, vec.neg(vec.Z3)) } };
    try testing.expectEqual(.coincident, (try traceAt(floor, 2)).kind);
    try testing.expectEqual(.none, (try traceAt(floor, 2.5)).kind);
}

test "planeSurface: a cylinder is a circle along the normal, two lines lying in the plane, an ellipse tilted" {
    const standing: Surface = .{ .cylinder = .{ .frame = Frame.fromAxis(.{ 1, 2, -3 }, vec.Z3), .r = 4 } };
    const ring = try traceAt(standing, 6);
    try testing.expectEqual(@as(u8, 1), ring.count);
    try expectCircle(.{ 1, 2, 6 }, 4, ring.curves[0]);
    // Its axis along x at height 2, radius 1: generators at y = ±√(1 − 0.5²) for height 2.5
    const lying: Surface = .{ .cylinder = .{ .frame = Frame.fromAxis(.{ 0, 0, 2 }, vec.X3), .r = 1 } };
    const two = try traceAt(lying, 2.5);
    try testing.expectEqual(@as(u8, 2), two.count);
    var ys: [2]f64 = undefined;
    for (two.slice(), &ys) |curve, *y| {
        try testing.expectApproxEqAbs(@as(f64, 2.5), curve.line.o[2], CLOSE);
        try expectVec(vec.X3, .{ @abs(curve.line.d[0]), curve.line.d[1], curve.line.d[2] }, CLOSE);
        y.* = curve.line.o[1];
    }
    std.mem.sort(f64, &ys, {}, std.sort.asc(f64));
    try testing.expectApproxEqAbs(-@sqrt(0.75), ys[0], CLOSE);
    try testing.expectApproxEqAbs(@sqrt(0.75), ys[1], CLOSE);
    // At its crown and past it, the crown's own generator twice: whether the face is
    // crossed there is the section's to say (`boolean/section.zig`)
    for ([_]f64{ 3, 3.5, 1 }) |height| for ((try traceAt(lying, height)).slice()) |curve| {
        try testing.expectApproxEqAbs(@as(f64, 0), curve.line.o[1], CLOSE);
    };
    // Tilted a sixth of a turn from the normal: an ellipse of semi-axes r / cos 60° and r
    const tilted: Surface = .{ .cylinder = .{ .frame = Frame.fromAxis(.{ 0, 0, 0 }, .{ 0, @sin(PI / 3.0), @cos(PI / 3.0) }), .r = 1 } };
    const ellipse = (try traceAt(tilted, 0)).curves[0].ellipse;
    try testing.expectApproxEqAbs(@as(f64, 2), ellipse.a, CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 1), ellipse.b, CLOSE);
    try expectVec(vec.Z3, ellipse.normal(), CLOSE);
    // Every point of it on the cylinder: its distance from the axis is the radius
    for (0..8) |k| {
        const p = curves.Curve.eval(.{ .ellipse = ellipse }, @as(f64, @floatFromInt(k)) * PI / 4.0);
        const axis: Vec3 = .{ 0, @sin(PI / 3.0), @cos(PI / 3.0) };
        try testing.expectApproxEqAbs(@as(f64, 1), vec.length(vec.sub(p, vec.scale(axis, vec.dot(p, axis)))), CLOSE);
        try testing.expectApproxEqAbs(@as(f64, 0), p[2], CLOSE);
    }
}

test "planeSurface: a cylinder tilted within the zone over the region lies in the plane: two lines along its axis" {
    const lying: Surface = .{ .cylinder = .{ .frame = Frame.fromAxis(.{ 0, 0, 2 }, .{ @cos(TILT), 0, @sin(TILT) }), .r = 1 } };
    try testing.expectEqual(@as(u8, 2), (try traceAt(lying, 3 - 3e-5)).count);
}

test "planeSurface: an axis a rounding off the normal (a solid turned a right angle) is cut as the normal" {
    const rounded: Vec3 = vec.normalized(.{ 6.123233995736766e-17, 0, 1 }).?;
    const cyl: Surface = .{ .cylinder = .{ .frame = Frame.fromAxis(.{ 0, 0, 0 }, rounded), .r = 2 } };
    const cut = try traceAt(cyl, 5);
    try expectCircle(.{ 0, 0, 5 }, 2, cut.curves[0]);
    const lying: Surface = .{ .cylinder = .{ .frame = Frame.fromAxis(.{ 0, 0, 0 }, vec.normalized(.{ 1, 0, 6.123233995736766e-17 }).?), .r = 2 } };
    try testing.expectEqual(@as(u8, 2), (try traceAt(lying, 1)).count);
}

test "planeSurface: a cone along its axis is a circle, a point at its apex; across its axis it waits for M5" {
    // Radius 2 at its frame's origin, widening upward by tan 30° per unit of height
    const cone: Surface = .{ .cone = .{ .frame = Frame.fromAxis(.{ 0, 0, 1 }, vec.Z3), .r = 2, .half_angle = PI / 6.0 } };
    const cut = try traceAt(cone, 4);
    try expectCircle(.{ 0, 0, 4 }, 2 + 3 * @tan(PI / 6.0), cut.curves[0]);
    const apex = 1.0 - 2.0 / @tan(PI / 6.0);
    try expectCircle(.{ 0, 0, apex }, 0, (try traceAt(cone, apex)).curves[0]);
    const tilted: Surface = .{ .cone = .{ .frame = Frame.fromAxis(.{ 0, 0, 1 }, vec.X3), .r = 2, .half_angle = PI / 6.0 } };
    try expectRefused(tilted, 1);
}

test "planeSurface: a cone beside its apex is cut in its circle, however small (audit C4)" {
    // Radius 2 at height 1, a flat cone (half-angle `FLAT_HALF_ANGLE`, the trace widening
    // tenfold its height over the apex) and a steep one (`STEEP_HALF_ANGLE`, a
    // thousandth)
    for ([_]f64{ FLAT_HALF_ANGLE, STEEP_HALF_ANGLE }) |half_angle| {
        const cone: Surface = .{ .cone = .{ .frame = Frame.fromAxis(.{ 0, 0, 1 }, vec.Z3), .r = 2, .half_angle = half_angle } };
        const apex = 1 - 2 / @tan(half_angle);
        for ([_]f64{ 3e-6, 9e-6, 1.1e-5, 2e-5 }) |over| try expectCircle(.{ 0, 0, apex + over }, over * @tan(half_angle), (try traceAt(cone, apex + over)).curves[0]);
    }
}

test "planeSurface: a torus's inner circle is cut however small its radius (audit C10)" {
    // Major radius 1 + 9e-6, minor 1: at 1e-3 off its middle plane the inner circle's
    // radius is 9.5e-6, under the zone
    const ring: Surface = .{ .torus = .{ .frame = Frame.fromAxis(.{ 0, 0, 0 }, vec.Z3), .major = 1 + 9e-6, .minor = 1 } };
    const cut = try traceAt(ring, 1e-3);
    try testing.expectEqual(@as(u8, 2), cut.count);
    try expectCircle(.{ 0, 0, 1e-3 }, 1 + 9e-6 - @sqrt(1 - 1e-6), cut.curves[1]);
}

test "planeSurface: a sphere is cut in a circle, a point at its poles and beyond" {
    const ball: Surface = .{ .sphere = .{ .frame = Frame.fromAxis(.{ 1, -1, 2 }, vec.Z3), .r = 5 } };
    try expectCircle(.{ 1, -1, 5 }, 4, (try traceAt(ball, 5)).curves[0]);
    try expectCircle(.{ 1, -1, -1 }, 4, (try traceAt(ball, -1)).curves[0]);
    for ([_]f64{ 7, -3, 7.1 }) |height| try expectCircle(.{ 1, -1, height }, 0, (try traceAt(ball, height)).curves[0]);
    // A shallow cap's circle to all its digits, by the product of the chord's two parts
    const deep = 1e-9;
    try testing.expectApproxEqRel(@sqrt(deep * (10 - deep)), (try traceAt(ball, 7 - deep)).curves[0].circle.r, CROWN_CLOSE);
}

test "planeSurface: a torus along its axis is two circles, one at its crown; across it waits for M5" {
    const ring: Surface = .{ .torus = .{ .frame = Frame.fromAxis(.{ 0, 0, 1 }, vec.Z3), .major = 5, .minor = 1 } };
    const middle = try traceAt(ring, 1);
    try testing.expectEqual(@as(u8, 2), middle.count);
    try expectCircle(.{ 0, 0, 1 }, 6, middle.curves[0]);
    try expectCircle(.{ 0, 0, 1 }, 4, middle.curves[1]);
    const upper = try traceAt(ring, 1.5);
    try expectCircle(.{ 0, 0, 1.5 }, 5 + @sqrt(0.75), upper.curves[0]);
    try expectCircle(.{ 0, 0, 1.5 }, 5 - @sqrt(0.75), upper.curves[1]);
    for ((try traceAt(ring, 2)).slice()) |curve| try expectCircle(.{ 0, 0, 2 }, 5, curve);
    const standing: Surface = .{ .torus = .{ .frame = Frame.fromAxis(.{ 0, 0, 1 }, vec.X3), .major = 5, .minor = 1 } };
    try expectRefused(standing, 1);
}

/// How the leaning surfaces lean: the planes' tilts, within the zone over `EXTENT`, and the
/// ways round the axis they are tilted.
const LEANS = [_]f64{ 1e-7, 4.9e-7 };
const LEAN_WAYS = 7;
/// Shallow cones' slopes, radius 2 at the origin, and how far a point of the circle may be
/// from the cone's own trace, relative to the radius: the square of the lean over the slope.
const LEAN_SLOPES = [_]f64{ 0.001, -0.01, 0.3, -5 };

test "planeSurface: a cone or a torus leaning within the zone is cut in the circle its surface has there, off the axis by the lean over the slope (find lo)" {
    for (LEANS) |lean| for (0..LEAN_WAYS) |i| for ([_]f64{ 1, -1 }) |over| {
        const way = @as(f64, @floatFromInt(i)) * 2 * PI / LEAN_WAYS;
        const axis: Vec3 = .{ @sin(lean) * @cos(way), @sin(lean) * @sin(way), over * @cos(lean) };
        const frame = Frame.fromAxis(.{ 1, -2, 3 }, axis);
        for (LEAN_SLOPES) |slope| {
            const cone: Surface = .{ .cone = .{ .frame = frame, .r = 2, .half_angle = std.math.atan(1 / slope) } };
            const cut = try traceAt(cone, 3 + 0.2 * slope);
            errdefer std.debug.print("lean {e}, way {d}, over {d}, slope {d}: {any}\n", .{ lean, way, over, slope, cut.curves[0] });
            const square = lean / slope * lean / slope;
            // About the axis where its own centre is there within the zone
            const middle = frame.toLocal(cut.curves[0].circle.c);
            const aside = std.math.hypot(middle[0], middle[1]);
            const own = @abs(2.2 * lean / slope);
            try testing.expect(if (own > tol.zone) aside > tol.zone else aside <= CLOSE);
            for (0..8) |k| {
                const p = frame.toLocal(cut.curves[0].circle.eval(@as(f64, @floatFromInt(k)) * PI / 4.0));
                try testing.expectApproxEqAbs(@abs(2 + p[2] / slope), std.math.hypot(p[0], p[1]), 4 * square + CLOSE + if (own > tol.zone) 0 else own);
            }
        }
        const ring: Surface = .{ .torus = .{ .frame = frame, .major = 5, .minor = 1 } };
        for ([_]f64{ -0.99, 0.3, 0.9 }) |height| {
            const cut = try traceAt(ring, 3 + height);
            for (cut.slice()) |curve| for (0..8) |k| {
                const p = frame.toLocal(curve.circle.eval(@as(f64, @floatFromInt(k)) * PI / 4.0));
                errdefer std.debug.print("lean {e}, way {d}, over {d}, height {d}, point {any}\n", .{ lean, way, over, height, p });
                // The square of the lean's lift over the crown's depth to 3/2
                const centre = frame.toLocal(curve.circle.c);
                const axis_own = if (std.math.hypot(centre[0], centre[1]) > CLOSE) 0 else 6 * lean;
                try testing.expectApproxEqAbs(@as(f64, 1), std.math.hypot(std.math.hypot(p[0], p[1]) - 5, p[2]), CLOSE + axis_own);
            };
        }
    };
}

test "planeSurface: a leaning cone's or torus's trace lies no farther from its circle than it says, however near the crown (find lr's review)" {
    // Half what the circle's radii are apart by was given for how far the trace lies from it: a
    // torus's is farthest between the ways measured, 1.2 times as far half a zone under its crown
    for ([_]f64{ 0.1, 0.5, 1 }) |lean| for ([_][2]f64{ .{ 9, 0.5 }, .{ 7, 3 }, .{ 5.001, 4.999 } }) |size| for ([_]f64{ 0.51, 0.7, 1, 2, 10, 1e4 }) |under| {
        errdefer std.debug.print("leaning {d} zones, radii {any}, {d} zones under the crown\n", .{ lean, size, under });
        const sin = lean * 0.999 * tol.zone / EXTENT;
        const cos = @sqrt((1 - sin) * (1 + sin));
        const surface: Surface = .{ .torus = .{ .frame = Frame.fromAxis(vec.ZERO3, .{ -sin, 0, cos }), .major = size[0], .minor = size[1] } };
        const height = size[1] - under * tol.zone;
        const cut = try traceAt(surface, height);
        for (cut.slice(), cut.aside[0..2], [_]f64{ 1, -1 }) |curve, aside, way| for (0..64) |i| {
            // Where the plane's line in the half plane of the axis at this angle meets the tube:
            // `w cos + ρ sin cos t = height`
            const t = 2 * PI * @as(f64, @floatFromInt(i)) / 64;
            const line = Vec2{ sin * @cos(t), cos };
            const len = vec.length2(line);
            const h = (height - size[0] * line[0]) / len;
            const half = @sqrt((size[1] - h) * (size[1] + h));
            const rho = size[0] + (h * line[0] + way * half * line[1]) / len;
            const w = (h * line[1] - way * half * line[0]) / len;
            const p = vec.add(vec.scale(.{ cos, 0, sin }, rho * @cos(t)), vec.add(.{ 0, rho * @sin(t), 0 }, vec.scale(.{ -sin, 0, cos }, w)));
            try testing.expectApproxEqAbs(height, p[2], CLOSE);
            const off = @abs(vec.distance(p, curve.circle.c) - curve.circle.r);
            errdefer std.debug.print("{e} off, {e} said\n", .{ off, aside });
            try testing.expect(off <= aside + CLOSE);
        };
    };
    for ([_]f64{ STEEP_HALF_ANGLE, PI / 6.0, FLAT_HALF_ANGLE }) |half_angle| {
        const sin = 0.999 * tol.zone / EXTENT;
        const cos = @sqrt((1 - sin) * (1 + sin));
        const cut = try traceAt(.{ .cone = .{ .frame = Frame.fromAxis(vec.ZERO3, .{ -sin, 0, cos }), .r = 3, .half_angle = half_angle } }, 0);
        const circle = cut.curves[0].circle;
        for (0..64) |i| {
            const t = 2 * PI * @as(f64, @floatFromInt(i)) / 64;
            const w = -3 * sin * @cos(t) / (cos + @tan(half_angle) * sin * @cos(t));
            const rho = 3 + w * @tan(half_angle);
            const p = vec.add(vec.scale(.{ cos, 0, sin }, rho * @cos(t)), vec.add(.{ 0, rho * @sin(t), 0 }, vec.scale(.{ -sin, 0, cos }, w)));
            try testing.expectApproxEqAbs(@as(f64, 0), p[2], CLOSE);
            try testing.expect(@abs(vec.distance(p, circle.c) - circle.r) <= cut.aside[0] + CLOSE);
        }
    }
}

test "planeSurface: an axis tilted from the normal or the plane by the zone over the region, to rounding, is refused, at the solid's size (find lq)" {
    // Compared with the zone alone, the tilt was within it or past it by how the frame's sines
    // rounded: a circle or two lines in one frame, an ellipse or a conic refused in another
    const Kind = enum { standing, lying, cone, torus, plane };
    for ([_]f64{ 1, 1e4 }) |out| for (std.enums.values(Kind)) |kind| for ([_]f64{ 0, 0.7, 2.9 }) |turn| for ([_]f64{ -2.5, -0.5, 0, 0.5, 2.5 }) |share| {
        errdefer std.debug.print("{t} turned {d}, {d} bands past the zone at a solid {d} times the region\n", .{ kind, turn, share, out });
        const scale = EXTENT * out;
        const sin = (tol.zone + share * canonical.roundingAt(scale)) / EXTENT;
        const cos = @sqrt((1 - sin) * (1 + sin));
        const level: Vec3 = .{ @cos(turn), @sin(turn), 0 };
        const upright = vec.add(vec.scale(level, sin), vec.scale(vec.Z3, cos));
        const flat = vec.add(vec.scale(level, cos), vec.scale(vec.Z3, sin));
        const surface: Surface = switch (kind) {
            .standing => .{ .cylinder = .{ .frame = Frame.fromAxis(vec.ZERO3, upright), .r = 2 } },
            .lying => .{ .cylinder = .{ .frame = Frame.fromAxis(vec.ZERO3, flat), .r = 2 } },
            .cone => .{ .cone = .{ .frame = Frame.fromAxis(vec.ZERO3, upright), .r = 2, .half_angle = PI / 6.0 } },
            .torus => .{ .torus = .{ .frame = Frame.fromAxis(vec.ZERO3, upright), .major = 4, .minor = 1 } },
            .plane => .{ .plane = .{ .frame = Frame.fromAxis(vec.ZERO3, upright) } },
        };
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const cut = surface_surface.planeSurface(Plane.level(0.5), surface, .{ .near = .{ 0, 0, 0.5 }, .extent = EXTENT, .scale = scale }, tol, &diag);
        if (@abs(share) < 1) {
            try testing.expectError(error.Degenerate, cut);
            try testing.expectEqual(.at_tolerance, diag.first().?.code);
        } else if (share > 0 and (kind == .cone or kind == .torus)) {
            try testing.expectError(error.NotImplemented, cut);
        } else {
            const made = try cut;
            switch (kind) {
                .plane => try testing.expectEqual(if (share < 0) Trace.Kind.none else .curves, made.kind),
                .standing => try testing.expect((made.curves[0] == .circle) == (share < 0)),
                .lying => try testing.expect((made.curves[0] == .line) == (share < 0)),
                .cone, .torus => try testing.expect(made.curves[0] == .circle),
            }
        }
    };
}

test "planeSurface: a short sector's trace lies no farther from its circle than it says, leaning many zones over its ring or cone (the audit of 2026-12-25)" {
    // The circle was read from the trace all the way round, whose far side the plane passed over
    for ([_][2]f64{ .{ 91, 3.7 }, .{ 257, 34 }, .{ 13, 0.8 } }) |size| for ([_]f64{ 0.03, 0.4, 2 }) |angle| for (0..LEAN_WAYS) |i| for ([_]f64{ 1, 3, 50, 1e4 }) |under| {
        errdefer std.debug.print("radii {any}, {d} round, way {d}, {d} zones under the crown\n", .{ size, angle, i, under });
        const from = @as(f64, @floatFromInt(i)) * 2 * PI / LEAN_WAYS;
        const extent = 2 * (size[0] + size[1]) * @sin(angle / 2) + size[1];
        const sin = 0.95 * tol.zone / extent;
        const cos = @sqrt((1 - sin) * (1 + sin));
        // Leaning towards the axis's x, the sector starting `from` round from it
        const surface: Surface = .{ .torus = .{ .frame = Frame.fromAxis(vec.ZERO3, .{ -sin, 0, cos }), .major = size[0], .minor = size[1] } };
        const e = Vec3{ cos, 0, sin };
        const frame = surface.torus.frame;
        const start = std.math.atan2(vec.dot(e, frame.y), vec.dot(e, frame.x)) + from;
        const height = size[1] + size[0] * sin * @cos(from + angle / 2) - under * tol.zone;
        var region = regionAt(height);
        region.extent = extent;
        region.round = .{ start, start + angle };
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const cut = try surface_surface.planeSurface(Plane.level(height), surface, region, tol, &diag);
        for (cut.slice(), cut.aside[0..2], [_]f64{ 1, -1 }) |curve, aside, way| {
            var worst: f64 = 0;
            const missed = for (0..33) |k| {
                const t = from + angle * @as(f64, @floatFromInt(k)) / 32;
                const line = Vec2{ sin * @cos(t), cos };
                const len = vec.length2(line);
                const h = (height - size[0] * line[0]) / len;
                // The plane is over the tube there: the sector's crown is not all past it
                if (@abs(h) >= size[1]) break true;
                const half = @sqrt((size[1] - h) * (size[1] + h));
                const rho = size[0] + (h * line[0] + way * half * line[1]) / len;
                const w = (h * line[1] - way * half * line[0]) / len;
                const p = vec.add(vec.scale(e, rho * @cos(t)), vec.add(.{ 0, rho * @sin(t), 0 }, vec.scale(.{ -sin, 0, cos }, w)));
                worst = @max(worst, @abs(vec.distance(p, curve.circle.c) - curve.circle.r));
            } else false;
            if (missed) continue;
            errdefer std.debug.print("{e} off, {e} said\n", .{ worst, aside });
            try testing.expect(worst <= aside + 100 * CLOSE);
        }
    };
}
