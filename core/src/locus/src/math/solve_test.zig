const std = @import("std");
const testing = std.testing;
const vec = @import("vec.zig");
const mat = @import("mat.zig");
const solve = @import("solve.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// An unknown of the solver held by no bound.
const FREE = [2]f64{ -std.math.inf(f64), std.math.inf(f64) };
/// Where projections onto the unit square start: its ends, a rounding inside them, and within.
const BOX_STARTS = [_]f64{ 0, std.math.floatEps(f64), 0.4, 1 - std.math.floatEps(f64) / 2.0, 1 };
/// Where their targets are along each side of a skewed patch, 1 its length.
const BOX_TARGETS = [_]f64{ -1.5, -0.3, 0.25, 0.7, 1.1, 2.2 };
/// How far from level the slope at a nearest point may be.
const BOX_SLOPE: f64 = 1e-6;
/// How near an end is at it.
const BOX_END: f64 = 1e-12;

test "solve.newtonScalar: the square root of two, and a flat function is singular" {
    const Sqrt = struct {
        fn f(_: void, t: f64) solve.Scalar {
            return .{ .f = t * t - 2.0, .df = 2.0 * t };
        }
    };
    const r = solve.newtonScalar({}, Sqrt.f, 1.0, .{ 0, 10 }, 1e-14, 1e-15, 50);
    try testing.expectEqual(solve.Outcome.converged, r.outcome);
    try testing.expectApproxEqAbs(@sqrt(2.0), r.t, 1e-14);

    const Flat = struct {
        fn f(_: void, _: f64) solve.Scalar {
            return .{ .f = 1.0, .df = 0.0 };
        }
    };
    try testing.expectEqual(solve.Outcome.singular, solve.newtonScalar({}, Flat.f, 1.0, .{ 0, 10 }, 1e-14, 1e-15, 50).outcome);

    const Slow = struct {
        fn f(_: void, t: f64) solve.Scalar {
            // f = (t − 3)³: Newton converges linearly; few steps don't reach 1e-14
            const d = t - 3.0;
            return .{ .f = d * d * d, .df = 3.0 * d * d };
        }
    };
    try testing.expectEqual(solve.Outcome.exhausted, solve.newtonScalar({}, Slow.f, 10.0, .{ 0, 100 }, 1e-30, 0, 3).outcome);
}

const Circle = struct {
    r: f64,
    fn sample(self: Circle, t: f64) solve.CurveSample {
        return .{
            .p = .{ self.r * @cos(t), self.r * @sin(t), 0 },
            .d1 = .{ -self.r * @sin(t), self.r * @cos(t), 0 },
            .d2 = .{ -self.r * @cos(t), -self.r * @sin(t), 0 },
        };
    }
};

test "solve.projectToCurve: the nearest point of a circle, wrapping around its seam" {
    const circle = Circle{ .r = 5 };
    const domain = solve.CurveDomain{ .range = .{ 0, 2 * std.math.pi }, .periodic = true };
    const r = solve.projectToCurve(circle, Circle.sample, .{ 10, 10, 3 }, 0.5, domain, 1e-12, 1e-12, 50);
    try testing.expectEqual(solve.Outcome.converged, r.outcome);
    try testing.expectApproxEqAbs(std.math.pi / 4.0, r.t, 1e-12);
    try testing.expectApproxEqAbs(@sqrt(200.0) - 5.0, @sqrt(r.distance * r.distance - 9.0), 1e-9);
    // A target near the seam from a start on the other side
    const s = solve.projectToCurve(circle, Circle.sample, .{ 5, -0.1, 0 }, 6.0, domain, 1e-12, 1e-12, 50);
    try testing.expectEqual(solve.Outcome.converged, s.outcome);
    try testing.expectApproxEqAbs(2 * std.math.pi + std.math.atan2(@as(f64, -0.1), @as(f64, 5)), s.t, 1e-9);
    // A target at the centre: every point is nearest, the tangent test (2) passes at once
    const c = solve.projectToCurve(circle, Circle.sample, .{ 0, 0, 0 }, 1.0, domain, 1e-12, 1e-12, 50);
    try testing.expectEqual(solve.Outcome.converged, c.outcome);
    try testing.expectApproxEqAbs(@as(f64, 5), c.distance, 1e-12);
}

test "solve.projectToCurve: a start beside the farthest point goes to the nearest one (Newton's own step went to the farthest)" {
    const circle = Circle{ .r = 5 };
    const domain = solve.CurveDomain{ .range = .{ 0, 2 * std.math.pi }, .periodic = true };
    for ([_]f64{ 1.6, 2.5, 3, 3.1, 3.2, 4, 4.7 }) |start| for ([_]f64{ 5, 5.001, 10, 1e4 }) |out| {
        const r = solve.projectToCurve(circle, Circle.sample, .{ out, 0, 0 }, start, domain, 1e-9, 1e-9, 50);
        try testing.expectEqual(solve.Outcome.converged, r.outcome);
        try testing.expectApproxEqAbs(out - 5, r.distance, 1e-8);
    };
}

test "solve.projectToCurve: no step goes farther from the target (a quarter turn from the nearest point Newton's own went past it)" {
    const circle = Circle{ .r = 5 };
    const domain = solve.CurveDomain{ .range = .{ 0, 2 * std.math.pi }, .periodic = true };
    for ([_]f64{ 1.2, 1.4, 1.5, 4.8, 5 }) |start| for ([_]f64{ 5.001, 10, 1e4 }) |out| {
        const target: Vec3 = .{ out, 0, 0 };
        var before = vec.distance(circle.sample(start).p, target);
        for (1..20) |steps| {
            const r = solve.projectToCurve(circle, Circle.sample, target, start, domain, 1e-9, 1e-9, @intCast(steps));
            // To the rounding of a place `out` from the origin
            try testing.expect(r.distance <= before + 1e-11);
            before = r.distance;
        }
    };
}

const Sphere = struct {
    r: f64,
    fn sample(self: Sphere, u: f64, v: f64) solve.SurfaceSample {
        const cu = @cos(u);
        const su = @sin(u);
        const cv = @cos(v);
        const sv = @sin(v);
        return .{
            .p = .{ self.r * cv * cu, self.r * cv * su, self.r * sv },
            .du = .{ -self.r * cv * su, self.r * cv * cu, 0 },
            .dv = .{ -self.r * sv * cu, -self.r * sv * su, self.r * cv },
            .duu = .{ -self.r * cv * cu, -self.r * cv * su, 0 },
            .duv = .{ self.r * sv * su, -self.r * sv * cu, 0 },
            .dvv = .{ -self.r * cv * cu, -self.r * cv * su, -self.r * sv },
        };
    }
};

test "solve.projectToSurface: the nearest point of a sphere" {
    const sphere = Sphere{ .r = 2 };
    const domain = solve.SurfaceDomain{
        .u = .{ .range = .{ 0, 2 * std.math.pi }, .periodic = true },
        .v = .{ .range = .{ -std.math.pi / 2.0, std.math.pi / 2.0 } },
    };
    const target = Vec3{ 3, 3, 3 };
    const r = solve.projectToSurface(sphere, Sphere.sample, target, .{ 0.5, 0.5 }, domain, 1e-12, 1e-12, 50);
    try testing.expectEqual(solve.Outcome.converged, r.outcome);
    try testing.expectApproxEqAbs(std.math.pi / 4.0, r.uv[0], 1e-9);
    try testing.expectApproxEqAbs(std.math.atan(@as(f64, 1.0 / @sqrt(2.0))), r.uv[1], 1e-9);
    try testing.expectApproxEqAbs(@sqrt(27.0) - 2.0, r.distance, 1e-9);
}

test "solve.projectToSurface: no step goes farther from the target (beside the farthest point Newton's own went to it)" {
    const sphere = Sphere{ .r = 5 };
    const domain = solve.SurfaceDomain{ .u = .{ .range = .{ 0, 2 * std.math.pi }, .periodic = true }, .v = .{ .range = .{ -std.math.pi / 2.0, std.math.pi / 2.0 } } };
    for ([_]Vec2{ .{ 0.5, 0.2 }, .{ 1.4, 0.1 }, .{ 2, 1 }, .{ 3, 0.1 }, .{ 3.2, -0.3 }, .{ 4.5, -1.2 } }) |start| for ([_]f64{ 5, 5.001, 10, 1e4 }) |out| {
        const target: Vec3 = .{ out, 0, 0 };
        const before = vec.distance(sphere.sample(start[0], start[1]).p, target);
        for ([_]u32{ 1, 2, 5, 50 }) |steps| {
            const r = solve.projectToSurface(sphere, Sphere.sample, target, start, domain, 1e-9, 1e-9, steps);
            try testing.expect(r.distance <= before);
            // From this side of the sphere, the nearest point
            if (start[0] < 1.5 and steps == 50) try testing.expectApproxEqAbs(out - 5, r.distance, 1e-8);
        }
    };
}

test "solve.projectToSurface: past the end of a skewed patch the nearest point is the end's own, from any start" {
    // S(u, v) = u·a + v·b over the unit square, a and b 37° apart, either way along each
    const Skewed = struct {
        a: Vec3,
        b: Vec3,
        o: Vec3,
        fn sample(self: @This(), u: f64, v: f64) solve.SurfaceSample {
            return .{ .p = vec.addScaled(vec.addScaled(self.o, self.a, u), self.b, v), .du = self.a, .dv = self.b, .duu = vec.ZERO3, .duv = vec.ZERO3, .dvv = vec.ZERO3 };
        }
    };
    const domain: solve.SurfaceDomain = .{ .u = .{ .range = .{ 0, 1 } }, .v = .{ .range = .{ 0, 1 } } };
    const a: Vec3 = .{ 1, 0, 0 };
    const b: Vec3 = .{ 0.8, 0.6, 0 };
    // Beside the edge u = 1: its foot at v = 0.58, where the plane's own foot has v = 0.5
    const target: Vec3 = .{ 1.5, 0.3, 0.2 };
    for ([_]bool{ false, true }) |back_u| for ([_]bool{ false, true }) |back_v| {
        const patch: Skewed = .{
            .a = if (back_u) vec.neg(a) else a,
            .b = if (back_v) vec.neg(b) else b,
            .o = vec.add(if (back_u) a else vec.ZERO3, if (back_v) b else vec.ZERO3),
        };
        for (BOX_STARTS) |u| for (BOX_STARTS) |v| {
            const r = solve.projectToSurface(patch, Skewed.sample, target, .{ u, v }, domain, 1e-12, 1e-12, 50);
            try testing.expectEqual(solve.Outcome.converged, r.outcome);
            try testing.expectApproxEqAbs(@as(f64, if (back_u) 0 else 1), r.uv[0], 1e-12);
            try testing.expectApproxEqAbs(@as(f64, if (back_v) 0.42 else 0.58), r.uv[1], 1e-9);
        };
    };
}

test "solve.projectToSurface: the nearest point of a skewed patch, inside it, past an end or past a corner, is found from any start, a rounding inside an end too" {
    // S(u, v) = u·a + v·b over the unit square. Judged by the slopes
    // there: none along a parameter inside, and one at its end pushed out or level
    const Patch = struct {
        a: Vec3,
        b: Vec3,
        target: Vec3,
        fn sample(self: @This(), u: f64, v: f64) solve.SurfaceSample {
            return .{ .p = vec.addScaled(vec.scale(self.a, u), self.b, v), .du = self.a, .dv = self.b, .duu = vec.ZERO3, .duv = vec.ZERO3, .dvv = vec.ZERO3 };
        }
        fn expectNearest(self: @This(), uv: [2]f64) !void {
            const r = vec.sub(self.sample(uv[0], uv[1]).p, self.target);
            for ([_]Vec3{ self.a, self.b }, uv) |along, t| {
                try testing.expect(t >= 0 and t <= 1);
                const slope = vec.dot(along, r);
                if (t < 1 - BOX_END) try testing.expect(slope > -BOX_SLOPE);
                if (t > BOX_END) try testing.expect(slope < BOX_SLOPE);
            }
        }
    };
    const domain: solve.SurfaceDomain = .{ .u = .{ .range = .{ 0, 1 } }, .v = .{ .range = .{ 0, 1 } } };
    for ([_]Vec3{ .{ 0.8, 0.6, 0 }, .{ -0.8, 0.6, 0 }, .{ 2.9, 0.7, 0 } }) |b| for (BOX_TARGETS) |s| for (BOX_TARGETS) |t| {
        const a: Vec3 = .{ 1, 0, 0 };
        const patch: Patch = .{ .a = a, .b = b, .target = vec.add(vec.addScaled(vec.scale(a, s), b, t), .{ 0, 0, 0.2 }) };
        for (BOX_STARTS) |u| for (BOX_STARTS) |v| {
            errdefer std.debug.print("b {any}, the target at {d}, {d}, from {d}, {d}\n", .{ b, s, t, u, v });
            const r = solve.projectToSurface(patch, Patch.sample, patch.target, .{ u, v }, domain, 1e-12, 1e-12, 50);
            try patch.expectNearest(r.uv);
        };
    };
}

test "solve.levenbergMarquardt: nothing is asked outside bounds nearer than the difference step, or that are one" {
    const Asked = struct {
        width: f64,
        outside: *usize,
        fn residuals(self: @This(), x: *const [2]f64, out: *[2]f64) void {
            if (!(x[0] >= 1 and x[0] <= 1 + self.width)) self.outside.* += 1;
            out.* = .{ x[0] + x[1] - 3, x[1] - 1.5 };
        }
    };
    for ([_]f64{ 0, 1e-12, 3e-8, 9e-8 }) |width| for ([_]f64{ 0, 0.4, 1 }) |share| {
        var outside: usize = 0;
        var x = [2]f64{ 1 + share * width, 0 };
        _ = solve.levenbergMarquardt(2, 2, Asked{ .width = width, .outside = &outside }, Asked.residuals, &x, &.{ .{ 1, 1 + width }, FREE }, 1e-12, 1e-14, 100);
        try testing.expectEqual(0, outside);
        // Held at its upper bound, 1, the other between the 2 and the 1.5 the two ask
        try testing.expectApproxEqAbs(1 + width, x[0], 1e-12);
        try testing.expectApproxEqAbs(1.75, x[1], 1e-6);
    };
}

test "solve.levenbergMarquardt: where a circle meets a line, and a circle fitted to points" {
    const Meet = struct {
        radius: f64,
        fn residuals(self: @This(), x: *const [2]f64, out: *[2]f64) void {
            out[0] = x[0] * x[0] + x[1] * x[1] - self.radius * self.radius;
            out[1] = x[1] - x[0];
        }
    };
    var xy = [2]f64{ 1.0, 0.5 };
    const r = solve.levenbergMarquardt(2, 2, Meet{ .radius = 5 }, Meet.residuals, &xy, &@splat(FREE), 1e-10, 1e-14, 100);
    try testing.expectEqual(solve.Outcome.converged, r.outcome);
    try testing.expectApproxEqAbs(5.0 / @sqrt(2.0), xy[0], 1e-7);
    try testing.expectApproxEqAbs(5.0 / @sqrt(2.0), xy[1], 1e-7);

    // Six points on the circle of centre (3, −2), radius 4: fit (cx, cy, r) from a guess
    const Fit = struct {
        fn residuals(_: void, x: *const [3]f64, out: *[6]f64) void {
            for (0..6) |i| {
                const a = @as(f64, @floatFromInt(i)) * 1.0;
                const px = 3.0 + 4.0 * @cos(a);
                const py = -2.0 + 4.0 * @sin(a);
                out[i] = @sqrt((px - x[0]) * (px - x[0]) + (py - x[1]) * (py - x[1])) - x[2];
            }
        }
    };
    var guess = [3]f64{ 0, 0, 1 };
    const f = solve.levenbergMarquardt(3, 6, {}, Fit.residuals, &guess, &@splat(FREE), 1e-9, 1e-12, 200);
    try testing.expectEqual(solve.Outcome.converged, f.outcome);
    try testing.expectApproxEqAbs(@as(f64, 3), guess[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, -2), guess[1], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 4), guess[2], 1e-6);
}

test "solve.levenbergMarquardt: a step past a bound ends at it and comes back, and nothing is asked outside" {
    // Two unknowns within [0, 1] and at least 0, the functions still past the first's bounds as a
    // clamped curve is; `asked_outside` when they are asked there
    const Held = struct {
        what: enum { overshoot, along_bound },
        asked_outside: *bool,
        fn residuals(self: @This(), x: *const [2]f64, out: *[2]f64) void {
            if (x[0] < 0 or x[0] > 1 or x[1] < 0) self.asked_outside.* = true;
            const u = std.math.clamp(x[0], 0, 1);
            out.* = switch (self.what) {
                // Newton's first step from 0.1 is to 4.5, where the slope is gone
                .overshoot => .{ u * u - 0.9, x[1] - u },
                // The least squares at u = 1 are at v = 2.2; the free ones, clamped, at v = 2
                .along_bound => .{ u + 2 * x[1] - 6, u - x[1] },
            };
        }
    };
    const bounds = [2][2]f64{ .{ 0, 1 }, .{ 0, FREE[1] } };
    var outside = false;
    for ([_]f64{ 0.1, 0.5, 1 }) |start| {
        var x = [2]f64{ start, 0.3 };
        const met = solve.levenbergMarquardt(2, 2, Held{ .what = .overshoot, .asked_outside = &outside }, Held.residuals, &x, &bounds, 1e-10, 0, 100);
        try testing.expectEqual(solve.Outcome.converged, met.outcome);
        try testing.expectApproxEqAbs(@sqrt(0.9), x[0], 1e-9);
        x = .{ start, 0.3 };
        _ = solve.levenbergMarquardt(2, 2, Held{ .what = .along_bound, .asked_outside = &outside }, Held.residuals, &x, &bounds, 1e-10, 0, 100);
        try testing.expectApproxEqAbs(1, x[0], 1e-6);
        try testing.expectApproxEqAbs(2.2, x[1], 1e-6);
    }
    try testing.expect(!outside);
}

test "solve.jacobiSymmetric3: known eigenvalues, ordered, with orthonormal vectors" {
    // A matrix with eigenvalues 1, 2, 3 (diagonal in a rotated frame)
    const m = mat.Mat3{ 2, 0, 1, 0, 2, 0, 1, 0, 2 }; // eigenvalues 1, 2, 3
    const e = solve.jacobiSymmetric3(&m, 1e-15, 32);
    try testing.expectApproxEqAbs(@as(f64, 1), e.values[0], 1e-14);
    try testing.expectApproxEqAbs(@as(f64, 2), e.values[1], 1e-14);
    try testing.expectApproxEqAbs(@as(f64, 3), e.values[2], 1e-14);
    for (e.vectors, e.values) |v, lambda| {
        try testing.expectApproxEqAbs(@as(f64, 1), vec.length(v), 1e-14);
        // M·v = λ·v
        const mv = mat.apply3(&m, v);
        for (0..3) |k| try testing.expectApproxEqAbs(lambda * v[k], mv[k], 1e-13);
    }
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(e.vectors[0], e.vectors[1]), 1e-14);
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(e.vectors[1], e.vectors[2]), 1e-14);
}

test "solve.fitPlaneNormal: the plane z = x + y, and a line has none" {
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 10, 0, 10 }, .{ 0, 10, 10 }, .{ 10, 10, 20 } };
    const n = solve.fitPlaneNormal(&pts, 1e-12).?;
    const expected = vec.normalized(.{ 1, 1, -1 }).?;
    try testing.expectApproxEqAbs(@as(f64, 1), @abs(vec.dot(n, expected)), 1e-12);
    const line = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 1 }, .{ 2, 2, 2 }, .{ 3, 3, 3 } };
    try testing.expectEqual(@as(?Vec3, null), solve.fitPlaneNormal(&line, 1e-12));
    try testing.expectEqual(@as(?Vec3, null), solve.fitPlaneNormal(pts[0..2], 1e-12));
}
