//! Welding points as a set (`weld_set.weld`): the components and where they stand follow
//! the points, never the order they came in; a component not within the radius of one
//! point is refused.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const weld_set = @import("weld_set.zig");
const Vec3 = vec.Vec3;

const ZONE: f64 = 1e-5;
/// Far out, where D27's band is large but under the zone.
const FAR: Vec3 = .{ 3e5, -3e5, 0 };

/// Welds `points` (the first `fixed` fixed) with nothing appended before; the places, by
/// point.
fn placesOf(points: []const Vec3, fixed: usize) ![]Vec3 {
    const allocator = talloc.allocator();
    const of = try allocator.alloc(u32, points.len);
    defer allocator.free(of);
    var out: std.ArrayList(Vec3) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, points[0..fixed]);
    try weld_set.weld(allocator, points, fixed, ZONE, 0, of, &out);
    const places = try allocator.alloc(Vec3, points.len);
    for (places, of) |*p, o| p.* = out.items[o];
    return places;
}

test "weld_set: points within the zone of each other stand at the centre of their smallest circle, the same in every order they come in; one alone keeps its own; at 3e5 alike" {
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        // Three points in a chain 0.6 zones apart (one component, its ends 0.6 zones from
        // the middle), and one 5 zones off alone
        const base = [_]Vec3{ .{ 0, 0, 0 }, .{ 0.6 * ZONE, 0, 0 }, .{ 1.2 * ZONE, 0, 0 }, .{ 0.6 * ZONE, 5 * ZONE, 0 } };
        var points: [base.len]Vec3 = undefined;
        for (&points, base) |*p, b| p.* = vec.add(at, b);
        const orders = [_][base.len]usize{ .{ 0, 1, 2, 3 }, .{ 2, 1, 0, 3 }, .{ 3, 1, 2, 0 }, .{ 1, 3, 0, 2 } };
        var first: ?[base.len]Vec3 = null;
        for (orders) |order| {
            var given: [base.len]Vec3 = undefined;
            for (&given, order) |*g, k| g.* = points[k];
            const places = try placesOf(&given, 0);
            defer talloc.allocator().free(places);
            // Back in the points' own order
            var by_point: [base.len]Vec3 = undefined;
            for (order, places) |k, p| by_point[k] = p;
            if (first) |f| {
                for (f, by_point) |x, y| try testing.expectEqual(x, y);
            } else first = by_point;
        }
        const f = first.?;
        try testing.expectEqual(f[0], f[1]);
        try testing.expectEqual(f[0], f[2]);
        try testing.expectApproxEqAbs(points[1][0], f[0][0], 1e-12 * @max(1, @abs(at[0])));
        try testing.expectEqual(points[3], f[3]);
    }
}

test "weld_set: a chain of points each within the zone of the next, its ends past the zone of where it would stand, is refused, never chain-merged; one that fits is welded" {
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| for ([_]bool{ false, true }) |reversed| {
        // 0, 0.9, 1.8, 2.7 zones: the middle 1.35 zones from either end
        var chain: [4]Vec3 = undefined;
        for (&chain, 0..) |*p, k| p.* = vec.add(at, .{ 0.9 * ZONE * @as(f64, @floatFromInt(if (reversed) 3 - k else k)), 0, 0 });
        try testing.expectError(error.NotOnePoint, placesOf(&chain, 0));
        // 0, 0.9, 1.8: the ends 0.9 zones from the middle
        const places = try placesOf(chain[0..3], 0);
        defer talloc.allocator().free(places);
        for (places) |p| try testing.expectEqual(places[0], p);
    };
}

test "weld_set: an earlier stage's nearest point within the zone stands for a new one, either of two as near, and one at the zone from a second is no refusal (find la); a new one within the zone of none welds only with others of none" {
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| {
        const fixed = [_]Vec3{ at, vec.add(at, .{ 1.5 * ZONE, 0, 0 }) };
        // A new point 0.4 zones from the first: the first, unmoved
        {
            const points = [_]Vec3{ fixed[0], fixed[1], vec.add(at, .{ -0.4 * ZONE, 0, 0 }) };
            const places = try placesOf(&points, 2);
            defer talloc.allocator().free(places);
            try testing.expectEqual(fixed[0], places[2]);
            try testing.expectEqual(fixed[1], places[1]);
        }
        // One as near both to rounding (a crossing midway between two corners): one of them,
        // unmoved. Which decides nothing: the overlay cuts the crossing's edges at both
        {
            const points = [_]Vec3{ fixed[0], fixed[1], vec.add(at, .{ 0.75 * ZONE, 0, 0 }) };
            const places = try placesOf(&points, 2);
            defer talloc.allocator().free(places);
            try testing.expect(std.meta.eql(places[2], fixed[0]) or std.meta.eql(places[2], fixed[1]));
            try testing.expectEqual(fixed[0], places[0]);
            try testing.expectEqual(fixed[1], places[1]);
        }
        // One 0.5 zones from the first and at the zone from the second to rounding: the first
        {
            const points = [_]Vec3{ fixed[0], fixed[1], vec.add(at, .{ 0.5 * ZONE, 0, 0 }) };
            const places = try placesOf(&points, 2);
            defer talloc.allocator().free(places);
            try testing.expectEqual(fixed[0], places[2]);
        }
        // Two new ones in a chain from the first, the farther 1.6 zones from it: the nearer
        // is the fixed point, the farther its own, never chained onto it
        {
            const points = [_]Vec3{ fixed[0], vec.add(at, .{ 0, 5 * ZONE, 0 }), vec.add(at, .{ 0, -0.8 * ZONE, 0 }), vec.add(at, .{ 0, -1.6 * ZONE, 0 }) };
            const places = try placesOf(&points, 2);
            defer talloc.allocator().free(places);
            try testing.expectEqual(fixed[0], places[2]);
            try testing.expectEqual(points[3], places[3]);
        }
        // One nearer the second of two within the zone of it: the second
        {
            const points = [_]Vec3{ fixed[0], fixed[1], vec.add(at, .{ 0.8 * ZONE, 0, 0 }) };
            const places = try placesOf(&points, 2);
            defer talloc.allocator().free(places);
            try testing.expectEqual(fixed[1], places[2]);
        }
        // Two fixed points within the zone of each other are the earlier stage's, not joined
        {
            const points = [_]Vec3{ fixed[0], vec.add(at, .{ 0.5 * ZONE, 0, 0 }) };
            const places = try placesOf(&points, 2);
            defer talloc.allocator().free(places);
            try testing.expectEqual(points[1], places[1]);
        }
    }
}

test "weld_set: two components standing within the zone of each other once welded are joined; two points the zone apart to rounding refused" {
    // Two points 0.9 zones apart, and a third 1.05 zones from each, 0.95 from their middle:
    // joined once the pair stands at its middle, the three within the zone of one point
    const h = @sqrt(1.05 * 1.05 - 0.45 * 0.45);
    const points = [_]Vec3{ .{ -0.45 * ZONE, 0, 0 }, .{ 0.45 * ZONE, 0, 0 }, .{ 0, h * ZONE, 0 } };
    const places = try placesOf(&points, 0);
    defer talloc.allocator().free(places);
    for (places) |p| try testing.expectEqual(places[0], p);
    try testing.expectError(error.AtTolerance, placesOf(&.{ .{ 0, 0, 0 }, .{ ZONE, 0, 0 } }, 0));
}

test "weld_set: a point and a copy of another to rounding stand where the two points do, the middle, near and far, mirrored and in every order; three stand at their smallest circle's centre (the find ij)" {
    // Find ij: an arc's moved end computed two ways, 2e-17 apart at (5, 0) and the same bits
    // 2e5 out, welded with a bevel's end 7.6e-6 off: at the centroid the vertex stood a
    // third of the way in place and halfway moved. A copy to rounding moves the smallest
    // circle by its rounding alone
    const close = 1e-14;
    for ([_]Vec3{ .{ 5, 0, 0 }, FAR }) |at| for ([_]f64{ 1, -1 }) |mirror| {
        const a = vec.add(at, .{ mirror * 0.42 * ZONE, 0.63 * ZONE, 0 });
        const b = vec.add(at, .{ mirror * 0.7 * ZONE, 0.05 * ZONE, 0 });
        // `b`'s copy a few ulps off it
        const b_copy: Vec3 = .{ std.math.nextAfter(f64, std.math.nextAfter(f64, b[0], std.math.inf(f64)), std.math.inf(f64)), std.math.nextAfter(f64, b[1], -std.math.inf(f64)), 0 };
        const middle = vec.scale(vec.add(a, b), 0.5);
        for ([_][3]Vec3{ .{ a, b, b_copy }, .{ b_copy, a, b }, .{ b, b_copy, a } }) |points| {
            const places = try placesOf(&points, 0);
            defer talloc.allocator().free(places);
            for (places) |p| {
                try testing.expectEqual(places[0], p);
                try testing.expectApproxEqAbs(middle[0], p[0], close * @max(1, @abs(at[0])));
                try testing.expectApproxEqAbs(middle[1], p[1], close * @max(1, @abs(at[1])));
            }
        }
    };
    // An acute triangle stands at its circumcentre, an obtuse one at its longest side's
    // middle, each point within the zone of it
    const acute = [_]Vec3{ .{ 0, 0, 0 }, .{ 0.9 * ZONE, 0, 0 }, .{ 0.4 * ZONE, 0.75 * ZONE, 0 } };
    const acute_places = try placesOf(&acute, 0);
    defer talloc.allocator().free(acute_places);
    const c = acute_places[0];
    try testing.expectApproxEqAbs(vec.distance(c, acute[0]), vec.distance(c, acute[1]), 1e-19);
    try testing.expectApproxEqAbs(vec.distance(c, acute[0]), vec.distance(c, acute[2]), 1e-19);
    const obtuse = [_]Vec3{ .{ 0, 0, 0 }, .{ 1.2 * ZONE, 0, 0 }, .{ 0.5 * ZONE, 0.15 * ZONE, 0 } };
    const obtuse_places = try placesOf(&obtuse, 0);
    defer talloc.allocator().free(obtuse_places);
    try testing.expectApproxEqAbs(0.6 * ZONE, obtuse_places[0][0], 1e-19);
    try testing.expectApproxEqAbs(0, obtuse_places[0][1], 1e-19);
}

test "weld_set: points are grouped through any two within the radius, however wide the chain, numbered by their least" {
    for ([_]Vec3{ vec.ZERO3, FAR }) |at| for ([_]bool{ false, true }) |reversed| {
        const along = [_]f64{ 0, 0.75 * ZONE, 1.5 * ZONE, 2.25 * ZONE, 9 * ZONE, 9.9 * ZONE };
        var points: [along.len]Vec3 = undefined;
        for (along, 0..) |x, k| points[if (reversed) along.len - 1 - k else k] = vec.add(at, .{ x, 0, 0 });
        var of: [along.len]u32 = undefined;
        try weld_set.groupWithin(talloc.allocator(), &points, ZONE, &of);
        try testing.expectEqualSlices(u32, if (reversed) &.{ 0, 0, 1, 1, 1, 1 } else &.{ 0, 0, 0, 0, 1, 1 }, &of);
    };
}
