const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const cover = @import("cover.zig");
const Vec3 = vec.Vec3;

/// The model tolerance's zone, how far a sweep may move a vertex.
const ZONE: f64 = 1e-5;

test "cover: an arc's ends come to their vertices' feet to rounding, on a radius a few times the move too, and one at its vertex stays bit for bit" {
    for ([_]f64{ 4e-5, 1e-3, 1, 1e4 }) |r| for ([_]f64{ -0.9, 0, 0.9 }) |zones| for ([_]f64{ 1, 0.6 }) |flat| {
        const oval: curves.Curve = .{ .ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = r, .b = flat * r } };
        const range = [2]f64{ 0.3, 2 };
        const at = [2]Vec3{ vec.addScaled(oval.eval(range[0]), vec.normalized(oval.d1(range[0])).?, zones * ZONE), oval.eval(range[1]) };
        const ends = cover.endsAtVertices(oval, range, at);
        const left = vec.dot(vec.sub(at[0], oval.eval(ends[0])), vec.normalized(oval.d1(ends[0])).?);
        try testing.expect(@abs(left) <= 2 * canonical.roundingAt(r));
        try testing.expectEqual(range[1], ends[1]);
        if (zones == 0) try testing.expectEqual(range[0], ends[0]);
    };
}

test "cover: a spline has no point past its ends: one that stops short of its vertex is put on it, whatever its weights, and one trimmed inside ends inside" {
    const knots = [_]f64{ 0, 0, 0, 1, 1, 1 };
    for ([_]f64{ 1, 3 }) |weight| for ([_]f64{ 0, 0.4, 3 }) |cut| {
        var points: [3]vec.Vec4 = undefined;
        for (&points, [_]Vec3{ vec.ZERO3, .{ 1, 1, 0 }, .{ 2, 0, 0 } }) |*q, p| q.* = vec.weighted(p, weight);
        const curve: curves.Curve = .{ .nurbs = .{ .degree = 2, .knots = &knots, .points = &points } };
        // The end `cut` zones along before the curve's own, its vertex one zone past that end
        const speed = vec.length(curve.d1(1));
        const t1 = 1 - cut * ZONE / speed;
        const vertex = vec.addScaled(curve.eval(t1), vec.normalized(curve.d1(t1)).?, ZONE);
        const at = [2]Vec3{ vec.ZERO3, vertex };
        // Its own rule alone stops at the curve's end
        try testing.expect(cover.endsAtVertices(curve, .{ 0, t1 }, at)[1] <= 1);
        const ends = cover.splineEndsAtVertices(curve.nurbs, &points, .{ 0, t1 }, at);
        try testing.expectEqual(0, ends[0]);
        try testing.expectEqual(cut < 1, ends[1] == 1);
        try testing.expect(vec.distance(curve.eval(ends[1]), vertex) <= 1e-9);
        try testing.expectEqual(weight, points[2][3]);
    };
}
