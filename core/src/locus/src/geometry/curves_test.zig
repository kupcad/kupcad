const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const types = @import("types.zig");
const curves = @import("curves.zig");
const test_helpers = @import("../test_helpers.zig");
const expectVec = test_helpers.expectVec;
const Vec3 = vec.Vec3;
const Curve = curves.Curve;

/// The finite-difference step for checking derivatives, and the larger one for second
/// differences (rounding error grows as 1/H²).
const H: f64 = 1e-6;
const H2: f64 = 1e-4;
const DERIV_TOL: f64 = 1e-6;
/// How many roundings `segmentTerm` may be off by, relative.
const SEGMENT_ROUNDINGS: f128 = 16;
/// How many points of a circle its largest coordinate is sought at, and by how much of its
/// size the greatest found may fall short of the greatest there is (`1 − cos(π/N)`) or
/// pass it (a rounding).
const REACH_SAMPLES: usize = 4096;
const REACH_SHORT: f64 = 1e-6;
const REACH_ROUNDING: f64 = 1e-15;

/// Checks a curve's derivatives against central differences at `t`.
fn expectDerivatives(curve: Curve, t: f64) !void {
    const s = curve.sample(t);
    try expectVec(curve.eval(t), s.p, 1e-12);
    const d1 = vec.scale(vec.sub(curve.eval(t + H), curve.eval(t - H)), 1.0 / (2.0 * H));
    try expectVec(d1, s.d1, DERIV_TOL);
    const d2 = vec.scale(vec.add(vec.sub(curve.eval(t + H2), vec.scale(curve.eval(t), 2.0)), curve.eval(t - H2)), 1.0 / (H2 * H2));
    try expectVec(d2, s.d2, 1e-6);
}

test "Line: through two points, parameterized by length, projected by dot product" {
    const line = curves.Line.through(.{ 1, 2, 3 }, .{ 1, 2, 8 }).?;
    try testing.expectEqual(Vec3{ 0, 0, 1 }, line.d);
    try expectVec(.{ 1, 2, 8 }, line.eval(5), 0);
    try testing.expectEqual(@as(f64, 5), line.project(.{ 7, 7, 8 }));
    try testing.expectEqual(@as(?curves.Line, null), curves.Line.through(.{ 1, 2, 3 }, .{ 1, 2, 3 }));
    const c = Curve{ .line = line };
    try testing.expect(std.math.isInf(c.domain().t0));
    try expectDerivatives(c, 2.5);
    const box = c.bounds(-1, 2);
    try expectVec(.{ 1, 2, 2 }, box.min, 0);
    try expectVec(.{ 1, 2, 5 }, box.max, 0);
}

test "Line: drawn through two given points, known everywhere; through two found, centred, known between them alone and alike either way" {
    const a: Vec3 = .{ 1, 2, 3 };
    const b: Vec3 = .{ 1, 2, 8 };
    try testing.expectEqual(@as(?[2]f64, null), curves.Line.through(a, b).?.known);
    const ab = curves.Line.centred(a, b).?;
    const ba = curves.Line.centred(b, a).?;
    try testing.expectEqual(@as(?[2]f64, .{ -2.5, 2.5 }), ab.known);
    try testing.expectEqual(ab.known, ba.known);
    try testing.expectEqual(ab.o, ba.o);
    try expectVec(b, ab.eval(2.5), 0);
    try expectVec(b, ba.eval(-2.5), 0);
    try testing.expectEqual(@as(?curves.Line, null), curves.Line.centred(a, a));
}

test "Circle: points at radius, derivatives, projection with the angle wrapped, extremes in the box" {
    const circle = curves.Circle.inPlane(.{ 1, 1, 0 }, vec.Z3, 2);
    try expectVec(.{ 3, 1, 0 }, circle.eval(0), 1e-15);
    try expectVec(.{ 1, 3, 0 }, circle.eval(std.math.pi / 2.0), 1e-15);
    try expectVec(vec.Z3, circle.normal(), 1e-15);
    const c = Curve{ .circle = circle };
    try expectDerivatives(c, 0.7);
    try expectDerivatives(c, 4.0);
    // Projection: the angle of the nearest point, in [0, 2π)
    try testing.expectApproxEqAbs(@as(f64, 3.0 * std.math.pi / 2.0), c.project(.{ 1, -10, 5 }, 1e-9, 50), 1e-12);
    try testing.expectEqual(@as(f64, 0), c.project(.{ 1, 1, 7 }, 1e-9, 50)); // on the axis
    // The box of a quarter arc from 0 to π/2 is the quadrant; of the arc 0..π the half disc
    const quarter = c.bounds(0, std.math.pi / 2.0);
    try expectVec(.{ 1, 1, 0 }, quarter.min, 1e-15);
    try expectVec(.{ 3, 3, 0 }, quarter.max, 1e-15);
    const half = c.bounds(0, std.math.pi);
    try expectVec(.{ -1, 1, 0 }, half.min, 1e-15);
    try expectVec(.{ 3, 3, 0 }, half.max, 1e-15);
    const full = c.bounds(0, types.TWO_PI);
    try expectVec(.{ -1, -1, 0 }, full.min, 1e-15);
    try expectVec(.{ 3, 3, 0 }, full.max, 1e-15);
}

test "Circle: a tilted circle's box has the exact extremes" {
    // About the axis (1, 1, 1)/√3 with radius 1: each axis reaches ±√(2/3)
    const n = vec.normalized(.{ 1, 1, 1 }).?;
    const circle = curves.Circle.inPlane(vec.ZERO3, n, 1);
    const box = (Curve{ .circle = circle }).bounds(0, types.TWO_PI);
    const reach = @sqrt(2.0 / 3.0);
    try expectVec(.{ -reach, -reach, -reach }, box.min, 1e-12);
    try expectVec(.{ reach, reach, reach }, box.max, 1e-12);
}

test "Ellipse: points, derivatives, projection by Newton from the affine seed, box" {
    const e = curves.Ellipse{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = 4, .b = 2 };
    const c = Curve{ .ellipse = e };
    try expectVec(.{ 4, 0, 0 }, c.eval(0), 0);
    try expectVec(.{ 0, 2, 0 }, c.eval(std.math.pi / 2.0), 1e-15);
    try expectDerivatives(c, 1.1);
    // The nearest point to (4, 2, 0): not at the seed angle (atan2(1, 1) = π/4) but a little
    // towards x; Newton lands where the tangent is perpendicular to the way to the target
    const t = c.project(.{ 4, 2, 0 }, 1e-12, 50);
    const s = c.sample(t);
    try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(s.d1, vec.sub(s.p, .{ 4, 2, 0 })), 1e-9);
    try testing.expect(t < std.math.pi / 4.0);
    // A point on the ellipse is its own nearest, at the seed exactly
    const on = c.eval(2.3);
    try testing.expectApproxEqAbs(@as(f64, 2.3), c.project(on, 1e-12, 50), 1e-9);
    const box = c.bounds(0, types.TWO_PI);
    try expectVec(.{ -4, -2, 0 }, box.min, 1e-12);
    try expectVec(.{ 4, 2, 0 }, box.max, 1e-12);
}

test "PCurve: lines and circles in UV, and a NURBS pcurve, through the union" {
    const pcurves = @import("pcurves.zig");
    const line = pcurves.PCurve{ .line2 = pcurves.Line2.through(.{ 0, 0 }, .{ 3, 4 }).? };
    try testing.expectApproxEqAbs(@as(f64, 0.6), line.line2.d[0], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 0.8), line.line2.d[1], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 5), line.line2.project(.{ 3, 4 }), 1e-15);
    const at = line.sample(5);
    try testing.expectApproxEqAbs(@as(f64, 3), at.p[0], 1e-15);
    try testing.expectEqual(line.line2.d, at.d1);
    const circle = pcurves.PCurve{ .circle2 = .{ .c = .{ 1, 1 }, .r = 2 } };
    try testing.expect(circle.domain().periodic);
    const s = circle.sample(std.math.pi / 2.0);
    try testing.expectApproxEqAbs(@as(f64, 1), s.p[0], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 3), s.p[1], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, -2), s.d1[0], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 3.0 * std.math.pi / 2.0), circle.circle2.project(.{ 1, -5 }), 1e-15);
    const quarter = circle.bounds(0, std.math.pi / 2.0);
    try testing.expectApproxEqAbs(@as(f64, 1), quarter.min[0], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 3), quarter.max[1], 1e-15);
    // A quadratic NURBS pcurve: the parabola through (0,0), (1,2), (2,0)
    const knots = [_]f64{ 0, 0, 0, 1, 1, 1 };
    const points = [_]Vec3{ .{ 0, 0, 1 }, .{ 1, 2, 1 }, .{ 2, 0, 1 } };
    const para = pcurves.PCurve{ .nurbs2 = .{ .degree = 2, .knots = &knots, .points = &points } };
    try testing.expect(para.nurbs2.isValid());
    const mid = para.sample(0.5);
    try testing.expectApproxEqAbs(@as(f64, 1), mid.p[0], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 1), mid.p[1], 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 2), mid.d1[0], 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0), mid.d1[1], 1e-12);
    const box = para.bounds(0, 1);
    try testing.expect(box.contains(.{ 1, 1 }) and box.max[1] >= 1);
}

test "Domain: fit wraps a periodic parameter and clamps a bounded one" {
    const periodic = types.Domain{ .t0 = 0, .t1 = types.TWO_PI, .periodic = true };
    try testing.expectApproxEqAbs(@as(f64, 1), periodic.fit(1 + types.TWO_PI * 3), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, types.TWO_PI - 1), periodic.fit(-1), 1e-12);
    try testing.expectEqual(@as(f64, 0), periodic.fit(types.TWO_PI));
    const bounded = types.Domain{ .t0 = -1, .t1 = 1 };
    try testing.expectEqual(@as(f64, 1), bounded.fit(5));
    try testing.expectEqual(@as(f64, -1), bounded.fit(-5));
    try testing.expectEqual(@as(f64, 0.5), bounded.fit(0.5));
}

test "Box3 and Frame: the small shared types" {
    var box = types.Box3.empty;
    try testing.expect(box.isEmpty());
    box.grow(.{ 1, 2, 3 });
    box.grow(.{ -1, 5, 0 });
    try testing.expect(!box.isEmpty());
    try expectVec(.{ -1, 2, 0 }, box.min, 0);
    try expectVec(.{ 1, 5, 3 }, box.max, 0);
    try testing.expectEqual(@as(f64, 3), box.extent());
    try testing.expect(box.contains(.{ 0, 3, 1 }));
    try testing.expect(!box.contains(.{ 0, 3, 4 }));
    try testing.expect(box.overlaps(.{ .min = .{ 1, 5, 3 }, .max = .{ 2, 6, 4 } }));
    try testing.expect(!box.overlaps(.{ .min = .{ 1.1, 5, 3 }, .max = .{ 2, 6, 4 } }));
    const sum = types.Box3.sum(box, .{ .min = .{ 0, 0, 0 }, .max = .{ 0, 0, 10 } });
    try expectVec(.{ 1, 5, 13 }, sum.max, 0);

    const frame = types.Frame.fromAxis(.{ 1, 1, 1 }, vec.Z3);
    try expectVec(vec.X3, frame.x, 0);
    try expectVec(vec.Y3, frame.y, 0);
    const p = frame.toWorld(.{ 1, 2, 3 });
    try expectVec(.{ 2, 3, 4 }, p, 0);
    try expectVec(.{ 1, 2, 3 }, frame.toLocal(p), 0);
    try testing.expectEqual(@as(f64, 0), types.angleOf(0, 0));
    try testing.expectApproxEqAbs(@as(f64, 3.0 * std.math.pi / 2.0), types.angleOf(0, -1), 1e-15);
}

test "inTurn: a range is in the turn its middle is in, its ends at the seam to rounding either side of it" {
    const TAU = types.TWO_PI;
    // Starting at the seam, read there or a turn on, a rounding before it or after
    for ([_]f64{ 0, 1e-15, -1e-15, TAU, TAU - 1e-15, -TAU, 3 * TAU }) |from| {
        const range = types.inTurn(from, from + 1);
        try testing.expectApproxEqAbs(@as(f64, 0), range[0], 1e-14);
        try testing.expectApproxEqAbs(@as(f64, 1), range[1], 1e-14);
    }
    // Ending there
    for ([_]f64{ 0, 1e-15, -1e-15, TAU, TAU + 1e-15, -TAU }) |to| {
        const range = types.inTurn(to - 1, to);
        try testing.expectApproxEqAbs(TAU - 1, range[0], 1e-14);
        try testing.expectApproxEqAbs(TAU, range[1], 1e-14);
    }
    // A whole turn, and a range already in its turn, kept to the bit
    try testing.expectEqual([2]f64{ 0, TAU }, types.inTurn(0, TAU));
    try testing.expectEqual([2]f64{ 0.3, 6.1 }, types.inTurn(0.3, 6.1));
}

test "atOrAfter: a periodic parameter is moved to its first value from a range's start on, wherever the range starts" {
    const TAU = types.TWO_PI;
    for ([_]f64{ 0, -0.5, -TAU, 1, TAU, 3 * TAU + 1 }) |from| for ([_]f64{ 0, 1, 5.98, 6.2, -0.3, -TAU - 1, 2 * TAU }) |t| {
        const at = types.atOrAfter(t, from);
        try testing.expect(at >= from - 1e-14 and at < from + TAU);
        try testing.expectApproxEqAbs(@cos(t), @cos(at), 1e-14);
        try testing.expectApproxEqAbs(@sin(t), @sin(at), 1e-14);
    };
    // One already there, kept to the bit
    try testing.expectEqual(@as(f64, 0.7), types.atOrAfter(0.7, 0));
    try testing.expectEqual(@as(f64, -0.3), types.atOrAfter(-0.3, -0.5));
}

/// The least distance from `p` to `curve` between `from` and `to`, by brute force: at the ends, and
/// about every one of `n` samples no farther than those beside it by golden-section search.
pub fn bruteDistance(curve: Curve, from: f64, to: f64, p: Vec3, n: usize) f64 {
    const step = (to - from) / @as(f64, @floatFromInt(n));
    var best = @min(vec.distance(curve.eval(from), p), vec.distance(curve.eval(to), p));
    for (0..n + 1) |k| {
        const t = from + step * @as(f64, @floatFromInt(k));
        const d = vec.distance(curve.eval(t), p);
        best = @min(best, d);
        var lo = @max(from, t - step);
        var hi = @min(to, t + step);
        if (vec.distance(curve.eval(lo), p) < d or vec.distance(curve.eval(hi), p) < d) continue;
        for (0..80) |_| {
            const m1 = lo + (hi - lo) * 0.381966;
            const m2 = hi - (hi - lo) * 0.381966;
            if (vec.distance(curve.eval(m1), p) < vec.distance(curve.eval(m2), p)) hi = m2 else lo = m1;
        }
        best = @min(best, vec.distance(curve.eval((lo + hi) / 2), p));
    }
    return best;
}

test "curves: an ellipse's nearest point is its nearest, inside or outside, thin up to 100 to 1" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-11-22 (kind 7, site 8): Newton from the point's angle through the
    // ellipse's map to a circle stopped where the tangent is square to the way to the
    // point, which the farthest point is too: an ellipse 100 to 1 and the point (5, 0)
    // gave the end of the minor axis's opposite, 95 away, where the nearest is under 1
    const grid = 24;
    for ([_][2]f64{ .{ 2, 1 }, .{ 8, 1 }, .{ 20, 1 }, .{ 100, 1 }, .{ 1, 30 } }) |axes| {
        const e: curves.Ellipse = .{ .c = .{ 1, -2, 3 }, .x = vec.X3, .y = vec.Y3, .a = axes[0], .b = axes[1] };
        const curve: Curve = .{ .ellipse = e };
        const reach = 1.5 * @max(axes[0], axes[1]);
        for (0..grid + 1) |i| for (0..grid + 1) |j| for ([_]f64{ 0, 0.7 }) |lift| {
            const u = -reach + 2 * reach * @as(f64, @floatFromInt(i)) / grid;
            const v = -reach + 2 * reach * @as(f64, @floatFromInt(j)) / grid;
            const p: Vec3 = .{ e.c[0] + u, e.c[1] + v, e.c[2] + lift };
            const want = bruteDistance(curve, 0, types.TWO_PI, p, 4096);
            const t = curve.project(p, 1e-12, 64);
            errdefer std.debug.print("axes {any}, the point {any}: t {d}\n", .{ axes, p, t });
            try testing.expectApproxEqAbs(want, vec.distance(curve.eval(t), p), 1e-9 * reach);
        };
    }
}

/// How far off an ellipse's major axis, over its minor semi-axis, and how far along it.
const BESIDE_AXIS = [_]f64{ 1e-3, 1e-6, 1e-9, 1e-12, 1e-15, 1e-17, 0 };
const ALONG_AXIS = [_]f64{ 0, 0.3, 1.2, 1.45 };

test "curves: a point just beside an ellipse's major axis has its nearest place there, as one on it has (the reading lost the digits of how far beside it)" {
    // On the axis the nearest places are where the cosine is a u / (a² − b²), either side; a point
    // `v` beside it moves the nearer by `v` at most over how the ellipse turns there
    for ([_]bool{ false, true }) |swap| for (BESIDE_AXIS) |beside| for (ALONG_AXIS) |along| for ([_]f64{ 1, -1 }) |side| {
        // On the axis itself no side is the point's
        if (beside == 0 and side < 0) continue;
        errdefer std.debug.print("{e} beside the axis, {d} along it, swapped {}, side {d}\n", .{ beside, along, swap, side });
        const e: curves.Ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = if (swap) 1 else 2, .b = if (swap) 2 else 1 };
        const cos = 2 * along / 3;
        const sin = @sqrt(1 - cos * cos);
        const p: Vec3 = if (swap) .{ side * beside, along, 0 } else .{ along, side * beside, 0 };
        for ([_]?f64{ e.project(p), e.projectOther(p) }, [_]f64{ side, -side }) |t, to| {
            const q = e.eval(t.?);
            const want: Vec3 = if (swap) .{ to * sin, 2 * cos, 0 } else .{ 2 * cos, to * sin, 0 };
            try expectVec(want, q, 30 * beside + 1e-14);
        }
    };
}

/// How far off an ellipse's minor axis, and how far along it, over its minor semi-axis.
const BESIDE_MINOR = [_]f64{ 1e-3, 1e-9, 1e-17, 1e-23, 1e-25, 1e-100, 1e-300, 0 };
const ALONG_MINOR = [_]f64{ 1e-9, 0.1, 1, 1.5, 2.9 };

test "curves: a point just beside an ellipse's minor axis has its other place across the major one, as one on it has (found none nearer than 1e-24 to it)" {
    // Within the centre of curvature, 3 along the axis of an ellipse 2 by 1, both of the axis's ends
    // are places no farther than those beside them
    for ([_]bool{ false, true }) |swap| for (BESIDE_MINOR) |beside| for (ALONG_MINOR) |along| for ([_]f64{ 1, -1 }) |side| {
        errdefer std.debug.print("{e} beside the axis, {d} along it, swapped {}, side {d}\n", .{ beside, along, swap, side });
        const e: curves.Ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = if (swap) 1 else 2, .b = if (swap) 2 else 1 };
        const p: Vec3 = if (swap) .{ side * along, beside, 0 } else .{ beside, side * along, 0 };
        for ([_]?f64{ e.project(p), e.projectOther(p) }, [_]f64{ side, -side }) |t, to| {
            const want: Vec3 = if (swap) .{ to, 0, 0 } else .{ 0, to, 0 };
            try expectVec(want, e.eval(t.?), 50 * beside + 1e-14);
        }
    };
}

/// Where a part of a curve starts and how long it is, in shares of the whole.
const PART_STARTS = [_]f64{ 0, 0.1, 0.3, 0.55, 0.8 };
const PART_LENGTHS = [_]f64{ 0.05, 0.3, 0.6, 0.95, 1 };
/// A spline that folds.
const FOLDED = [_]vec.Vec4{ .{ 0, 0, 0, 1 }, .{ 3, 0, 0, 1 }, .{ -1, 1, 0.5, 1 }, .{ 2, 2, 0, 1 }, .{ 0, 3, 0, 1 }, .{ 3, 3, 0, 1 } };
const FOLDED_KNOTS = [_]f64{ 0, 0, 0, 0, 1.0 / 3.0, 2.0 / 3.0, 1, 1, 1, 1 };

test "curves: the nearest place on a part of a curve is the nearest of that part, the whole curve's nearest off it or not: circles, ellipses and a spline that folds" {
    // A point 0.47 from a part of an ellipse was read 0.85 from it, the part's nearer end, the
    // whole ellipse's nearest place being off the part (the review of m5-crown, 2027-01-01)
    const grid = 8;
    const centre: Vec3 = .{ 1, -2, 3 };
    for ([_]Curve{
        .{ .circle = .{ .c = centre, .x = vec.X3, .y = vec.Y3, .r = 2 } },
        .{ .ellipse = .{ .c = centre, .x = vec.X3, .y = vec.Y3, .a = 2, .b = 1 } },
        .{ .ellipse = .{ .c = centre, .x = vec.X3, .y = vec.Y3, .a = 1, .b = 2.5 } },
        .{ .ellipse = .{ .c = centre, .x = vec.X3, .y = vec.Y3, .a = 20, .b = 1 } },
        .{ .nurbs = .{ .degree = 3, .knots = &FOLDED_KNOTS, .points = &FOLDED } },
    }, 0..) |curve, kind| for (PART_STARTS) |start| for (PART_LENGTHS) |length| {
        const whole = curve.domain();
        const from = start * whole.span();
        const to = if (whole.periodic) from + length * whole.span() else @min(whole.t1, from + length * whole.span());
        const box = curve.bounds(whole.t0, whole.t1);
        const middle = vec.lerp(box.min, box.max, 0.5);
        const size = vec.scale(vec.sub(box.max, box.min), 0.7);
        for (0..grid + 1) |i| for (0..grid + 1) |j| for ([_]f64{ 0, 0.4 }) |lift| {
            const p: Vec3 = .{ middle[0] + size[0] * (2 * @as(f64, @floatFromInt(i)) / grid - 1), middle[1] + size[1] * (2 * @as(f64, @floatFromInt(j)) / grid - 1), middle[2] + lift };
            const t = curve.projectWithin(p, from, to, 1e-10, 64);
            errdefer std.debug.print("curve {d} from {d} to {d}, the point {any}: t {d}\n", .{ kind, from, to, p, t });
            try testing.expect(t >= from and t <= to);
            try testing.expectApproxEqAbs(bruteDistance(curve, from, to, p, 128), vec.distance(curve.eval(t), p), 1e-9);
        };
    };
}

test "segment term: an arc's sweep less its sine, exact to a few roundings from 1e-7 of a radian to a whole turn, either way round (find ll)" {
    // Against its own series in f128, summed until it adds nothing
    const Exact = struct {
        fn of(sweep: f64) f128 {
            const x: f128 = sweep;
            var term: f128 = x * x * x / 6;
            var sum: f128 = 0;
            var n: f128 = 4;
            while (sum + term != sum) : (n += 2) {
                sum += term;
                term = -term * x * x / (n * (n + 1));
            }
            return sum;
        }
    };
    var exponent: f64 = -7;
    while (exponent <= 0.75) : (exponent += 0.01) {
        const sweep = std.math.pow(f64, 10, exponent);
        for ([_]f64{ sweep, -sweep }) |x| {
            const want = Exact.of(x);
            const off = @abs(@as(f128, curves.segmentTerm(x)) - want) / @abs(want);
            try testing.expect(off <= SEGMENT_ROUNDINGS * std.math.floatEps(f64));
        }
    }
    try testing.expectEqual(2 * std.math.pi, curves.segmentTerm(2 * std.math.pi) + @sin(@as(f64, 2 * std.math.pi)));
}

test "Circle and Ellipse: the coordinate reach is the largest coordinate of their points, however their plane lies, and adds nothing along their own axis" {
    const frames = [_][2]Vec3{
        .{ vec.X3, vec.Y3 },
        .{ vec.Y3, vec.Z3 },
        .{ .{ 0.6, 0, 0.8 }, .{ 0, -1, 0 } },
        .{ .{ 1.0 / 3.0, 2.0 / 3.0, 2.0 / 3.0 }, .{ 2.0 / 3.0, 1.0 / 3.0, -2.0 / 3.0 } },
    };
    for (frames) |f| for ([_]Vec3{ .{ 0, 0, 0 }, .{ 3, -40, 7 }, .{ -5, 2, 900 } }) |c| for ([_][2]f64{ .{ 2, 2 }, .{ 50, 50 }, .{ 50, 3 }, .{ 3, 50 } }) |semi| {
        const ellipse: curves.Ellipse = .{ .c = c, .x = f[0], .y = f[1], .a = semi[0], .b = semi[1] };
        var most: f64 = 0;
        for (0..REACH_SAMPLES) |i| for (ellipse.eval(2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, REACH_SAMPLES))) |x| {
            most = @max(most, @abs(x));
        };
        const reach = ellipse.coordinateReach();
        try testing.expect(reach >= most * (1 - REACH_ROUNDING) and reach <= most * (1 + REACH_SHORT));
        if (semi[0] != semi[1]) continue;
        const circle: curves.Circle = .{ .c = c, .x = f[0], .y = f[1], .r = semi[0] };
        try testing.expectEqual(reach, circle.coordinateReach());
    };
    // Along its own axis a circle never moves
    const high: curves.Circle = .{ .c = .{ 0, 0, 9.9e6 }, .x = vec.X3, .y = vec.Y3, .r = 2e5 };
    try testing.expectEqual(@as(f64, 9.9e6), high.coordinateReach());
    // A radius that is no number is no reach within the guard
    const none: curves.Circle = .{ .c = .{ 1, 2, 3 }, .x = vec.X3, .y = vec.Y3, .r = std.math.nan(f64) };
    try testing.expect(std.math.isNan(none.coordinateReach()));
}
