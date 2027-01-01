//! The pairs the overlap rules ask of a body (`overlap.zig`): of a mesh, those of its triangles that
//! pass through each other and no others, and of its faces about a corner those that may be folded
//! back, each counted against a count of the case's own.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const work = @import("../work.zig");
const talloc = @import("../test_alloc.zig");
const exact = @import("../test_exact.zig");
const diagnostics = @import("../diagnostics.zig");
const primitives = @import("../construct/primitives.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);

/// A box 2 by 2 by 1, its top a fan about its last point, and two tetrahedra.
const BOX = [_]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 2, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 1 }, .{ 2, 0, 1 }, .{ 2, 2, 1 }, .{ 0, 2, 1 } };
const FAN = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 }, .{ 4, 5, 8 }, .{ 5, 6, 8 }, .{ 6, 7, 8 }, .{ 7, 4, 8 } };
const TWO = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 }, .{ 4, 6, 5 }, .{ 4, 5, 7 }, .{ 4, 7, 6 }, .{ 5, 6, 7 } };
/// How many of each are drawn, and how near two features of one may come before it is passed over:
/// far past the rules' reach, which would ask pairs of their own.
const MESHES = 150;
const MESH_CLEAR = 1e-3;
/// How many sides the double pyramid has.
const PYRAMID_SIDES = [_]u32{ 7, 20, 50 };

/// Where the segment from `p` to `q` passes through triangle `t`, strictly inside both: how near its
/// boundary or the segment's ends, as a share; null where it does not.
fn through(t: [3]Vec3, p: Vec3, q: Vec3) ?f128 {
    const hp = exact.height(t, p);
    const hq = exact.height(t, q);
    if ((hp > 0) == (hq > 0)) return null;
    const s = hp / (hp - hq);
    var x: [3]f128 = undefined;
    for (&x, p, q) |*c, a, b| c.* = a + s * (@as(f128, b) - a);
    // Its shares of the three corners, by the areas opposite them
    var shares: [3]f128 = undefined;
    var total: f128 = 0;
    const n = vec.cross(vec.sub(t[1], t[0]), vec.sub(t[2], t[0]));
    for (&shares, 0..) |*share, k| {
        const a = t[(k + 1) % 3];
        const b = t[(k + 2) % 3];
        const u = [3]f128{ a[0] - x[0], a[1] - x[1], a[2] - x[2] };
        const v = [3]f128{ b[0] - x[0], b[1] - x[1], b[2] - x[2] };
        share.* = n[0] * (u[1] * v[2] - u[2] * v[1]) + n[1] * (u[2] * v[0] - u[0] * v[2]) + n[2] * (u[0] * v[1] - u[1] * v[0]);
        total += share.*;
    }
    var least: f128 = @min(s, 1 - s);
    for (shares) |share| {
        if (share <= 0) return null;
        least = @min(least, share / total);
    }
    return least;
}

/// How many pairs of `triangles` pass through each other, and how far from doing it otherwise; null
/// where one is too near to say.
fn crossings(points: []const Vec3, triangles: []const [3]u32) ?u64 {
    var count: u64 = 0;
    for (triangles, 0..) |x, i| for (triangles[i + 1 ..]) |y| {
        const t = [3]Vec3{ points[x[0]], points[x[1]], points[x[2]] };
        const u = [3]Vec3{ points[y[0]], points[y[1]], points[y[2]] };
        var crosses = false;
        for ([_][2][3]Vec3{ .{ t, u }, .{ u, t } }, [_][2][3]u32{ .{ x, y }, .{ y, x } }) |pair, names| for (0..3) |k| {
            const from = names[1][k];
            const to = names[1][(k + 1) % 3];
            // An edge from a corner of the other leaves it there
            if (std.mem.indexOfScalar(u32, &names[0], from) != null or std.mem.indexOfScalar(u32, &names[0], to) != null) continue;
            const clear = through(pair[0], pair[1][k], pair[1][(k + 1) % 3]) orelse continue;
            if (clear < MESH_CLEAR) return null;
            crosses = true;
        };
        count += @intFromBool(crosses);
    };
    // Corners and edges apart as well
    for (triangles) |x| for (triangles) |y| for (0..3) |i| for (0..3) |j| {
        const a = [2]u32{ x[i], x[(i + 1) % 3] };
        const b = [2]u32{ y[j], y[(j + 1) % 3] };
        if (a[0] == b[0] or a[0] == b[1] or a[1] == b[0] or a[1] == b[1]) continue;
        if (exact.segments(.{ points[a[0]], points[a[1]], points[b[0]], points[b[1]] }) < MESH_CLEAR) return null;
    };
    for (points, 0..) |p, v| for (triangles) |t| {
        if (std.mem.indexOfScalar(u32, &t, @intCast(v)) != null) continue;
        if (@abs(exact.height(.{ points[t[0]], points[t[1]], points[t[2]] }, p)) < MESH_CLEAR) return null;
    };
    return count;
}

test "overlap: of a mesh thrown about the faces' rule is asked of each pair of triangles that pass through each other and of no other, and it is refused where there is one" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(0x5e1f);
    const random = prng.random();
    var asked = [2]u32{ 0, 0 };
    for (0..2 * MESHES) |k| {
        var points: [9]Vec3 = undefined;
        for (&points) |*p| p.* = .{ random.float(f64), random.float(f64), random.float(f64) };
        var fan = FAN;
        var two = TWO;
        const triangles: [][3]u32 = if (k % 2 == 0) &fan else &two;
        if (k % 2 == 0) {
            // The box's corners a little off and the fan's middle anywhere about it
            for (points[0..8], BOX) |*p, corner| p.* = vec.addScaled(corner, p.*, 0.3);
            points[8] = .{ 4 * points[8][0] - 1, 4 * points[8][1] - 1, 2.5 * points[8][2] - 0.5 };
        } else for ([_][]Vec3{ points[0..4], points[4..8] }) |q| {
            if (vec.dot(vec.sub(q[3], q[0]), vec.cross(vec.sub(q[1], q[0]), vec.sub(q[2], q[0]))) < 0) std.mem.swap(Vec3, &q[0], &q[1]);
        }
        const used = points[0..if (k % 2 == 0) 9 else 8];
        // Each triangle from any of its corners on
        for (triangles) |*t| std.mem.rotate(u32, t, random.uintLessThan(u32, 3));
        const count = crossings(used, triangles) orelse continue;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("mesh {d}, {d} crossings: {any} {any} {f}\n", .{ k, count, used, triangles, diag });
        work.reset();
        if (primitives.polyhedron(talloc.allocator(), tol, used, triangles, &diag)) |made| {
            var body = made;
            defer body.deinit();
            try testing.expectEqual(0, count);
        } else |err| {
            try testing.expectEqual(error.NotValid, err);
            try testing.expectEqual(diagnostics.Code.faces_intersect, diag.first().?.code);
            try testing.expect(count > 0);
        }
        try testing.expectEqual(count, work.read(.pair_rules));
        asked[@intFromBool(count > 0)] += 1;
    }
    // Enough of both
    try testing.expect(asked[0] > MESHES / 4 and asked[1] > MESHES / 2);
}

test "overlap: of the faces about a double pyramid's apexes none is asked against the others there for a fold, whichever of its corners are listed first" {
    talloc.begin();
    defer talloc.end();
    for (PYRAMID_SIDES) |n| for (0..3) |order| {
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(talloc.allocator());
        // The apexes listed first, in the middle and last
        const first: u32 = switch (order) {
            0 => 0,
            1 => n / 2,
            else => n,
        };
        const apexes = [2]Vec3{ .{ 0, 0, 1 }, .{ 0, 0, -1 } };
        for (0..n) |i| {
            if (i == first) try points.appendSlice(talloc.allocator(), &apexes);
            const angle = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
            try points.append(talloc.allocator(), .{ @cos(angle), @sin(angle), 0 });
        }
        if (first == n) try points.appendSlice(talloc.allocator(), &apexes);
        var triangles: std.ArrayList([3]u32) = .empty;
        defer triangles.deinit(talloc.allocator());
        for (0..n) |k| {
            const i: u32 = @intCast(k);
            const a = if (i < first) i else i + 2;
            const next = (i + 1) % n;
            const b = if (next < first) next else next + 2;
            try triangles.append(talloc.allocator(), .{ a, b, first });
            try triangles.append(talloc.allocator(), .{ b, a, first + 1 });
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} sides, order {d}: {f}\n", .{ n, order, diag });
        work.reset();
        var body = try primitives.polyhedron(talloc.allocator(), tol, points.items, triangles.items, &diag);
        defer body.deinit();
        // Each face at the one of its corners that is neither its apex nor the other left out, about
        // which there are four
        try testing.expectEqual(2 * n * 4, work.read(.fold_pairs));
    };
}
