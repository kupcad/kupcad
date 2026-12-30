//! The points a polygon holds, asked by rows (`within.Rows`), against every edge asked of each
//! (`within.holdsOne`).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const triangulate = @import("triangulate.zig");
const within = @import("within.zig");
const Vec2 = vec.Vec2;

/// How near a ring's edge a point is the edge's, as a mesh asks: 1e-9 of the size, and coarser,
/// where many points are.
const NEARS = [_]f64{ 0, 1e-9, 1e-3, 0.3 };
const CORNERS = 24;
const POINTS = 400;

test "within: the points a polygon holds, asked by rows, are those every edge asked of each says: rings of all shapes, points on their corners, their lines and beside them" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(0x73);
    const random = prng.random();
    var inside: usize = 0;
    var outside: usize = 0;
    for (0..200) |case| for (NEARS) |near| {
        errdefer std.debug.print("case {d} near {e}\n", .{ case, near });
        // Two rings of a grid's points (level and upright edges, corners at one height) or of any,
        // crossing one another as they fall: the rule is the even-odd one
        var ring: [2 * CORNERS]Vec2 = undefined;
        for (&ring) |*p| p.* = if (case % 2 == 0)
            .{ @floatFromInt(random.uintLessThan(u32, 6)), @floatFromInt(random.uintLessThan(u32, 6)) }
        else
            .{ 6 * random.float(f64), 6 * random.float(f64) };
        const starts = [_]u32{ 0, CORNERS, 2 * CORNERS };
        const polygon: triangulate.Polygon = .{ .points = &ring, .starts = &starts };
        var points: [POINTS]Vec2 = undefined;
        for (&points, 0..) |*p, i| {
            const a = ring[random.uintLessThan(usize, ring.len)];
            const b = ring[random.uintLessThan(usize, ring.len)];
            p.* = switch (i % 5) {
                0 => .{ 7 * random.float(f64) - 0.5, 7 * random.float(f64) - 0.5 },
                1 => a,
                2 => .{ a[0], b[1] },
                3 => .{ a[0] + (random.float(f64) - 0.5) * 4 * near, b[1] + (random.float(f64) - 0.5) * 4 * near },
                else => vec.lerp2(a, b, random.float(f64)),
            };
        }
        var holds: [POINTS]bool = undefined;
        try within.holdsEach(allocator, polygon, &points, near, &holds);
        for (points, holds) |p, held| {
            errdefer std.debug.print("at {any}\n", .{p});
            try testing.expectEqual(within.holdsOne(polygon, p, near), held);
            if (held) inside += 1 else outside += 1;
        }
    };
    try testing.expect(inside > POINTS and outside > POINTS);
}
