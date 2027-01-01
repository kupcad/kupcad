//! What a hull's merging keeps of its faces, asked anew of the triangles: the planes that hold each,
//! its corners, its area and its boundary, and that no two neighbours one plane holds are left two.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Affine = @import("../math/mat.zig").Affine;
const Quickhull = @import("hull.zig").Quickhull;
const hull_faces = @import("hull_faces.zig");
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// The sets of points drawn of each kind, and the most points of one.
const DRAWN = 200;
const MOST = 200;
/// How near two sums of a hull's lengths or areas are to be, relative.
const SUMS: f64 = 1e-9;

/// The sets of points whose triangles lie within parts of the zone of one plane: the rim of a top
/// with every corner up or down a part of it, corners all over such a top, a roof bent by so much
/// from one flat of many triangles to another, a top in strips each bent a little from the last, a
/// cone of a few zones' height, and a box with points by its edges.
const Kind = enum { rim, top, roof, strips, cone, box };

/// A set of `kind`, turned about.
fn drawn(random: std.Random, kind: Kind, room: *[MOST]Vec3) []const Vec3 {
    const n = 10 + random.uintLessThan(usize, 40);
    const size = 1 + 9 * random.float(f64);
    const noise = 1.5 * random.float(f64) * tol.zone;
    const bend = 2.5 * random.float(f64) * tol.zone / size;
    const over = (2 * random.float(f64) - 1) * size;
    const move = Affine.rotate(vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?, 3 * random.float(f64));
    var count: usize = 0;
    for (0..n) |i| {
        const at = std.math.tau * (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(n));
        const part = @sqrt(random.float(f64));
        const up = (2 * random.float(f64) - 1) * noise;
        const x = size * @cos(at);
        const y = size * @sin(at);
        const strip: f64 = @floatFromInt(i % 6);
        room[count] = switch (kind) {
            .rim => .{ x, y, size + up },
            .top => .{ x * part, y * part, size + up },
            .roof => .{ x, y, size - bend * @abs(x - over) },
            .strips => .{ strip * size / 4, size * random.float(f64), size - bend * strip * strip * size / 16 },
            .cone => .{ x, y, 0 },
            .box => boxed: {
                var p: Vec3 = undefined;
                const along = random.uintLessThan(usize, 3);
                for (&p, 0..) |*c, axis| {
                    c.* = if (random.boolean()) size else 0;
                    c.* = if (axis == along) size * random.float(f64) else c.* + 2 * up;
                }
                break :boxed p;
            },
        };
        if (kind == .cone or kind == .box) {
            count += 1;
            continue;
        }
        room[count + 1] = .{ room[count][0], room[count][1], 0 };
        count += 2;
    }
    if (kind == .roof) for ([_]f64{ -1, 1 }) |side| {
        room[count] = .{ over, side * size, size };
        count += 1;
    };
    if (kind == .cone) {
        room[count] = .{ 0, 0, (2 + 98 * random.float(f64)) * tol.zone };
        count += 1;
    }
    if (kind == .box) for (0..8) |i| {
        for (&room[count], 0..) |*c, axis| c.* = if (i >> @intCast(axis) & 1 == 1) size else 0;
        count += 1;
    };
    for (room[0..count]) |*p| p.* = move.point(p.*);
    return room[0..count];
}

/// The triangles of `qh` merged anew, each a face of its own before.
fn merged(qh: *Quickhull) !hull_faces.Merging {
    for (qh.faces.items, 0..) |*f, i| {
        f.plane = @intCast(i);
        f.next_in_plane = @intCast(i);
        f.kept_apart = false;
    }
    var merging: hull_faces.Merging = .{ .qh = qh, .allocator = talloc.allocator() };
    errdefer merging.deinit();
    try merging.run();
    return merging;
}

/// The corners of the triangles of `qh` whose face is `plane`.
fn cornersOf(qh: *const Quickhull, plane: u32, out: *std.AutoArrayHashMapUnmanaged(u32, void)) !void {
    out.clearRetainingCapacity();
    for (qh.faces.items, 0..) |f, t| {
        if (!f.disabled and f.plane == plane) for (qh.cornersOf(@intCast(t))) |v| try out.put(testing.allocator, v, {});
    }
}

/// How far the farthest of `corners` is off triangle `of`'s plane.
fn offOf(qh: *const Quickhull, corners: []const u32, of: u32) f64 {
    var off: f64 = 0;
    for (corners) |v| off = @max(off, @abs(qh.faces.items[of].through.height(qh.points[v])));
    return off;
}

/// Whether every triangle of face `plane` faces the way triangle `of` does.
fn faces(qh: *const Quickhull, plane: u32, of: u32) bool {
    for (qh.faces.items) |f| {
        if (!f.disabled and f.plane == plane and vec.dot(f.through.normal, qh.faces.items[of].through.normal) <= 0) return false;
    }
    return true;
}

/// How many of `corners` are in `either` of two.
fn shared(corners: []const u32, either: [2]*const std.AutoArrayHashMapUnmanaged(u32, void)) usize {
    var n: usize = 0;
    for (corners) |v| n += @intFromBool(either[0].contains(v) or either[1].contains(v));
    return n;
}

test "hull faces: two are kept apart only for a third folded back over them, with three corners in common" {
    var prng = std.Random.DefaultPrng.init(0xfa17);
    var room: [MOST]Vec3 = undefined;
    var sets: [3]std.AutoArrayHashMapUnmanaged(u32, void) = @splat(.empty);
    defer for (&sets) |*s| s.deinit(testing.allocator);
    var apart: usize = 0;
    for (std.enums.values(Kind)) |kind| for (0..2 * DRAWN) |k| {
        errdefer std.debug.print("{t} {d}\n", .{ kind, k });
        var qh = Quickhull.init(talloc.allocator(), drawn(prng.random(), kind, &room), 0, tol);
        defer qh.deinit();
        try qh.build();
        var merging = try merged(&qh);
        defer merging.deinit();
        for (merging.apart.items) |parts| {
            const planes = [2]u32{ merging.parts[parts[0]].planes.items[0].triangle, merging.parts[parts[1]].planes.items[0].triangle };
            for (planes, sets[0..2]) |plane, *set| try cornersOf(&qh, plane, set);
            // Not those one of which another face took since
            const grown = for (parts, planes) |part, plane| {
                var triangles: usize = 0;
                for (qh.faces.items) |f| triangles += @intFromBool(!f.disabled and f.plane == plane);
                if (triangles != merging.parts[part].triangles) break true;
            } else false;
            if (grown) continue;
            apart += 1;
            const normal = qh.faces.items[planes[0]].through.normal;
            const over = for (qh.faces.items, 0..) |f, plane| {
                if (f.disabled or f.plane != plane or vec.dot(f.through.normal, normal) >= 0) continue;
                try cornersOf(&qh, @intCast(plane), &sets[2]);
                if (shared(sets[2].keys(), .{ &sets[0], &sets[1] }) >= 3) break true;
            } else false;
            try testing.expect(over);
        }
    };
    try testing.expect(apart > DRAWN);
}

test "hull faces: what is kept of each face is what its triangles have, and neighbours one of their planes holds are one face, or kept apart" {
    var prng = std.Random.DefaultPrng.init(0xface);
    var room: [MOST]Vec3 = undefined;
    var mine: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer mine.deinit(testing.allocator);
    var theirs: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer theirs.deinit(testing.allocator);
    var listed: usize = 0;
    var full: usize = 0;
    for (std.enums.values(Kind)) |kind| for (0..DRAWN) |k| {
        errdefer std.debug.print("{t} {d}\n", .{ kind, k });
        const points = drawn(prng.random(), kind, &room);
        var qh = Quickhull.init(talloc.allocator(), points, 0, tol);
        defer qh.deinit();
        try qh.build();
        var merging = try merged(&qh);
        defer merging.deinit();
        for (qh.faces.items, 0..) |f, plane| {
            if (f.disabled or f.plane != plane) continue;
            try cornersOf(&qh, @intCast(plane), &mine);
            var triangles: usize = 0;
            var area: f64 = 0;
            var perimeter: f64 = 0;
            for (qh.faces.items, 0..) |other, t| {
                if (other.disabled or other.plane != plane) continue;
                triangles += 1;
                const c = qh.cornersOf(@intCast(t));
                const p = [3]Vec3{ qh.points[c[0]], qh.points[c[1]], qh.points[c[2]] };
                area += vec.length(vec.cross(vec.sub(p[1], p[0]), vec.sub(p[2], p[0]))) / 2;
                var edge = other.first;
                for (0..3) |i| {
                    const he = qh.half_edges.items[edge];
                    const across = qh.faces.items[qh.half_edges.items[he.opposite].face].plane;
                    edge = he.next;
                    if (across == plane) continue;
                    perimeter += vec.distance(p[i], p[(i + 1) % 3]);
                    // No plane of either holds both, or the two were kept apart
                    if (qh.faces.items[across].kept_apart and f.kept_apart) continue;
                    try cornersOf(&qh, across, &theirs);
                    for ([2]u32{ @intCast(plane), across }) |of| {
                        const off = @max(offOf(&qh, mine.keys(), of), offOf(&qh, theirs.keys(), of));
                        try testing.expect(off > qh.epsilon - 2 * qh.band or !faces(&qh, @intCast(plane), of) or !faces(&qh, across, of));
                    }
                }
            }
            // The one of its triangles' parts that has them all is the face's
            const part = for (qh.faces.items, merging.parts) |other, *part| {
                if (!other.disabled and other.plane == plane and part.triangles == triangles) break part;
            } else return error.TestUnexpectedResult;
            try testing.expectApproxEqRel(area, part.area, SUMS);
            try testing.expectApproxEqRel(perimeter, part.perimeter, SUMS);
            if (triangles >= hull_faces.LISTED) {
                listed += 1;
                try testing.expectEqual(mine.count(), part.corners.count());
                for (mine.keys()) |v| try testing.expect(part.corners.contains(v));
            }
            full += @intFromBool(part.planes.count == hull_faces.PLANES);
            try testing.expectEqual(plane, part.planes.items[0].triangle);
            var last: f64 = 0;
            for (part.planes.slice()) |held| {
                try testing.expectApproxEqAbs(offOf(&qh, mine.keys(), held.triangle), held.off, qh.band);
                try testing.expect(held.off >= last and held.off < qh.epsilon);
                last = held.off;
            }
        }
    };
    // Enough of both for the above to say something
    try testing.expect(listed > DRAWN and full > DRAWN / 2);
}

test "hull faces: of the planes that hold a face the nearest are kept, in order, those met first of planes as near" {
    var planes: hull_faces.Planes = .{};
    for ([_]f64{ 5, 3, 8, 3, 9, 4, 1, 7, 4 }, 0..) |off, i| planes.add(.{ .triangle = @intCast(i), .off = off });
    const want = [hull_faces.PLANES]hull_faces.Held{ .{ .triangle = 6, .off = 1 }, .{ .triangle = 1, .off = 3 }, .{ .triangle = 3, .off = 3 }, .{ .triangle = 5, .off = 4 } };
    try testing.expectEqualSlices(hull_faces.Held, &want, planes.slice());
}

test "hull faces: pairs are joined with a narrow face first, then the nearest to one plane, then as they were made, each before the next and not after it" {
    const Pair = hull_faces.Pair;
    const order = [_]Pair{
        .{ .narrow = true, .off = 2, .parts = .{ 7, 9 }, .triangles = .{ 1, 1 } },
        .{ .narrow = false, .off = 0, .parts = .{ 5, 6 }, .triangles = .{ 1, 1 } },
        .{ .narrow = false, .off = 1, .parts = .{ 2, 8 }, .triangles = .{ 1, 1 } },
        .{ .narrow = false, .off = 1, .parts = .{ 3, 4 }, .triangles = .{ 1, 1 } },
        .{ .narrow = false, .off = 1, .parts = .{ 3, 5 }, .triangles = .{ 1, 1 } },
        .{ .narrow = false, .off = 2, .parts = .{ 0, 1 }, .triangles = .{ 1, 1 } },
    };
    for (order, 0..) |x, i| for (order, 0..) |y, j| try testing.expectEqual(std.math.order(i, j), Pair.before({}, x, y));
}
