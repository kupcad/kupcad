//! One geometry arena's records added after another's (`Geometry.append`): every kind of curve,
//! surface and parameter curve is found there as it was, those that name records or pool ranges of
//! their own arena too (NURBS, and an extrusion's or a revolution's generator of any kind).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const types = @import("types.zig");
const Geometry = @import("arena.zig").Geometry;
const Frame = types.Frame;
const Vec4 = vec.Vec4;

/// The references of what `filled` put in an arena.
const Held = struct {
    points: [2]types.PointIndex,
    curves: [4]types.CurveRef,
    /// The five closed forms, a NURBS patch, and an extrusion and a revolution of each curve.
    surfaces: [6 + 2 * 4]types.SurfaceRef,
    pcurves: [4]types.PCurveRef,
};

/// `rounds` of every kind, no two records alike, and none like another `seed`'s; the references
/// are the last round's.
fn filled(g: *Geometry, seed: f64, rounds: usize) !Held {
    const a = talloc.allocator();
    var held: Held = undefined;
    for (0..rounds) |k| {
        const x = seed + @as(f64, @floatFromInt(k));
        const frame = Frame.fromAxis(.{ x, 2 * x, 1 }, vec.Y3);
        const knots = [_]f64{ x, x, x, x + 1, x + 1, x + 1 };
        const across = [_]f64{ -x, -x, 1, 1 };
        var points: [6]Vec4 = undefined;
        for (&points, 0..) |*p, i| p.* = .{ x, @floatFromInt(i), -x, 1 };
        for (&held.points, 0..) |*p, i| p.* = try g.addPoint(a, .{ x, @floatFromInt(i), 0 });
        held.curves = .{
            try g.addLine(a, .{ .o = .{ x, 0, 0 }, .d = vec.X3 }),
            try g.addCircle(a, .{ .c = frame.origin, .x = vec.X3, .y = vec.Z3, .r = x }),
            try g.addEllipse(a, .{ .c = frame.origin, .x = vec.X3, .y = vec.Z3, .a = 2 * x, .b = x }),
            try g.addNurbsCurve(a, .{ .degree = 2, .knots = &knots, .points = points[0..3] }),
        };
        held.surfaces[0..6].* = .{
            try g.addPlane(a, .{ .frame = frame }),
            try g.addCylinder(a, .{ .frame = frame, .r = x }),
            try g.addCone(a, .{ .frame = frame, .r = x, .half_angle = 0.5 }),
            try g.addSphere(a, .{ .frame = frame, .r = x }),
            try g.addTorus(a, .{ .frame = frame, .major = 3 * x, .minor = x }),
            try g.addNurbsSurface(a, .{ .degree_u = 2, .degree_v = 1, .knots_u = &knots, .knots_v = &across, .count_u = 3, .count_v = 2, .points = &points }),
        };
        for (held.curves, 0..) |curve, i| {
            held.surfaces[6 + 2 * i] = try g.addExtrusion(a, curve, .{ 0, x, 1 });
            held.surfaces[6 + 2 * i + 1] = try g.addRevolution(a, curve, frame);
        }
        const flat = [_]vec.Vec3{ .{ x, 0, 1 }, .{ x, 1, 1 }, .{ x, 2, 1 } };
        held.pcurves = .{
            try g.addLine2(a, .{ .o = .{ x, 0 }, .d = .{ 1, 0 } }),
            try g.addCircle2(a, .{ .c = .{ x, 1 }, .r = x }),
            try g.addNurbs2(a, .{ .degree = 2, .knots = &knots, .points = &flat }),
            .none,
        };
    }
    return held;
}

test "arena: an arena's records added after another's are found as they were, each kind, whatever records and pools they name, and the first's left as they are" {
    talloc.begin();
    defer talloc.end();
    const a = talloc.allocator();
    var one: Geometry = .empty;
    defer one.deinit(a);
    var other: Geometry = .empty;
    defer other.deinit(a);
    const own = try filled(&one, 1, 3);
    const held = try filled(&other, 100, 2);
    var before = try one.clone(a);
    defer before.deinit(a);
    // Added twice, the second time to an arena that holds the like already
    for (0..2) |_| {
        const at = try one.append(a, &other);
        for (held.points) |p| try testing.expectEqual(other.point(p), one.point(at.point(p)));
        for (held.curves) |c| try testing.expectEqualDeep(other.curve(c), one.curve(at.curve(c)));
        for (held.surfaces) |s| {
            errdefer std.debug.print("{any}\n", .{s});
            try testing.expectEqualDeep(other.surface(s), one.surface(at.surface(s)));
        }
        for (held.pcurves[0..3]) |c| try testing.expectEqualDeep(other.pcurve(c), one.pcurve(at.pcurve(c)));
        // No curve stays none
        try testing.expect(at.pcurve(held.pcurves[3]).isNone());
        for (own.points) |p| try testing.expectEqual(before.point(p), one.point(p));
        for (own.curves) |c| try testing.expectEqualDeep(before.curve(c), one.curve(c));
        for (own.surfaces) |s| try testing.expectEqualDeep(before.surface(s), one.surface(s));
        for (own.pcurves[0..3]) |c| try testing.expectEqualDeep(before.pcurve(c), one.pcurve(c));
    }
}
