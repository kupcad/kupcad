const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const primitives = @import("../construct/primitives.zig");
const check = @import("check.zig");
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

test "cover: a spline whose own end is past its vertex, on a slant, is put on the vertex as one that stops short of it is, at either end, and where its range stops an ulp or a few before it" {
    const knots = [_]f64{ 0, 0, 0, 1, 1, 1 };
    for ([_]f64{ -0.95, -0.5, -0.05, 0.05, 0.5, 0.95 }) |zones| for ([_]f64{ 0, 0.5, 1.4 }) |slope| for ([_]usize{ 0, 2 }) |end| for ([_]f64{ 0, 1, 8 }) |ulps| {
        // Its end leg along (1, slope), its vertex beside the end square to an axis along y
        var points = [3]vec.Vec4{ vec.weighted(.{ 2, 3, 0 }, 1), vec.weighted(.{ 1, slope, 0 }, 1.5), vec.weighted(vec.ZERO3, 2) };
        if (end == 0) std.mem.swap(vec.Vec4, &points[0], &points[2]);
        const curve: curves.Curve = .{ .nurbs = .{ .degree = 2, .knots = &knots, .points = &points } };
        var at = [2]Vec3{ curve.eval(0), curve.eval(1) };
        const vertex: Vec3 = .{ zones * ZONE, 0, 0 };
        at[end / 2] = vertex;
        const short = ulps * std.math.floatEps(f64);
        const range: [2]f64 = if (end == 0) .{ short, 1 } else .{ 0, 1 - short };
        const ends = cover.splineEndsAtVertices(curve.nurbs, &points, range, at);
        try testing.expectEqual([2]f64{ 0, 1 }, ends);
        for (ends, at) |t, p| try testing.expect(vec.distance(curve.eval(t), p) <= canonical.roundingAt(4));
    };
}

test "cover: an end where the curve stands still is left where it is" {
    // Two control points at one place: no speed there, and no way along it
    const knots = [_]f64{ 0, 0, 0, 1, 1, 1 };
    const points = [_]vec.Vec4{ .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 1 }, .{ 2, 0, 0, 1 } };
    const curve: curves.Curve = .{ .nurbs = .{ .degree = 2, .knots = &knots, .points = &points } };
    try testing.expectEqual([2]f64{ 0, 1 }, cover.endsAtVertices(curve, .{ 0, 1 }, .{ .{ -0.5 * ZONE, 0, 0 }, .{ 2, 0, 0 } }));
}

test "cover: a spline's end at its vertex to rounding keeps its control point bit for bit" {
    const knots = [_]f64{ 0, 0, 0, 1, 1, 1 };
    const given = [_]vec.Vec4{ .{ 0, 0, 0, 1 }, .{ 1, 1, 0, 1 }, .{ 2, 0, 0, 1 } };
    var points = given;
    const curve: curves.Curve = .{ .nurbs = .{ .degree = 2, .knots = &knots, .points = &points } };
    const ends = cover.splineEndsAtVertices(curve.nurbs, &points, .{ 0, 1 }, .{ .{ 0, 1e-16, 0 }, .{ std.math.nextAfter(f64, 2, 3), 0, 0 } });
    try testing.expectEqual([2]f64{ 0, 1 }, ends);
    try testing.expectEqual(given, points);
}

test "cover: a move that finds an edge farther off its faces than it was records the rounding it had there as none, on a sheet's boundary too" {
    // A square's plane beside its edges by part of the rounding, none to record, and after the move
    // by more than that, which the move did not decide: the record stays none, for the checker
    var diag = diagnostics.Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const tol = Tolerance.fromZone(ZONE);
    const rounding = check.offUnrecorded(tol);
    var was = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, &diag);
    defer was.deinit();
    was.geometry.planes.items[0].frame.origin[2] = 0.5 * rounding;
    var now = try was.clone(testing.allocator);
    defer now.deinit();
    now.geometry.planes.items[0].frame.origin[2] = 3 * rounding;
    try cover.coverBody(&now, .{ .moved = .{ .from = &was, .factor = 1 } }, &diag);
    for (now.edges.items) |e| try testing.expectEqual(0, e.off_face);
    // And where it was that far already, and said so, the distance is its record still
    try cover.coverBody(&now, .accepted, &diag);
    for (now.edges.items) |e| try testing.expectApproxEqRel(3 * rounding, e.off_face, 1e-9);
    var again = try now.clone(testing.allocator);
    defer again.deinit();
    try cover.coverBody(&again, .{ .moved = .{ .from = &now, .factor = 1 } }, &diag);
    for (again.edges.items) |e| try testing.expectApproxEqRel(3 * rounding, e.off_face, 1e-9);
}
