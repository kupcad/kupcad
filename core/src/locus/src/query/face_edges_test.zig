const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const types = @import("../topology/types.zig");
const in_face = @import("in_face.zig");
const face_edges = @import("face_edges.zig");
const bbox = @import("../topology/bbox.zig");
const transform = @import("../construct/transform.zig");
const mat = @import("../math/mat.zig");
const curves = @import("../geometry/curves.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// Corners of the outer ring and the hole, and points along each grid line.
const SIDES = 64;
const GRID = 41;
/// Triangles about one corner, past those whose edges a face keeps in trees.
const FAN = 40;
/// How far from the boundary distances are asked: some points well within, some beyond.
const REACH = 0.05;
/// How far the test of an edge's box moves its end vertex off its line, and how far short
/// of that vertex's foot its curve's range ends: within the tolerance together (zone 1e-5).
const KZ_OFF: f64 = 1.2e-5;
const KZ_SHORT: f64 = 1.2e-5;
/// How far off its plane the corners of a many-sided face are moved, in zones, and where about each
/// edge points are asked: along it, beside it and over it in zones.
const LIFTS = [_]f64{ 0, 1.5, -2.5, 3, -0.7 };
const ASKED_ALONG = [_]f64{ 0, 0.03, 0.5, 1 };
const ASKED_BESIDE = [_]f64{ -1.4, -0.8, 0, 0.8, 1.4 };
const ASKED_OVER = [_]f64{ -4, -2.4, -1.2, 0, 1.2, 2.4, 4 };

test "face edges: a 64-gon with a hole answers as in_face's scans, distances within the reach and where points lie" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var outer: [SIDES]Vec2 = undefined;
    var hole: [SIDES]Vec2 = undefined;
    for (&outer, &hole, 0..) |*o, *h, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / SIDES;
        o.* = .{ 3 * @cos(t), 2 * @sin(t) };
        // The hole clockwise, off centre
        h.* = .{ 0.5 + @cos(-t), 0.25 + 0.75 * @sin(-t) };
    }
    var sheet = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &hole }, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer solid.deinit();
    // The bottom face, with its hole
    var bottom: ?types.FaceIndex = null;
    for (solid.faces.items, 0..) |f, i| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        const loops = solid.loop(f.first_loop).next_in_face != .none;
        if (loops and solid.geometry.planes.items[f.surface.index].frame.origin[2] == 0) bottom = types.FaceIndex.of(i);
    }
    const f = bottom.?;
    var index = try face_edges.FaceEdges.build(testing.allocator, &solid, f, REACH, &diag);
    defer index.deinit(testing.allocator);
    try testing.expect(index.flat != null);
    var inside: usize = 0;
    var near: usize = 0;
    for (0..GRID) |i| for (0..GRID) |j| {
        // A grid over the face's box and past it, its lines through ring corners' heights too
        const p: Vec3 = .{ -3.5 + 7 * @as(f64, @floatFromInt(i)) / (GRID - 1), -2.5 + 5 * @as(f64, @floatFromInt(j)) / (GRID - 1), 0 };
        const uv = in_face.uvOf(&solid, f, p);
        const scanned = try in_face.boundaryDistance(&solid, f, p, &diag);
        const indexed = index.boundaryDistance(&solid, p, REACH);
        if (scanned <= REACH) {
            try testing.expectEqual(scanned, indexed);
            near += 1;
        } else try testing.expect(std.math.isInf(indexed));
        const place = try in_face.classify(&solid, f, p, uv, 0, &diag);
        try testing.expectEqual(place, try index.classify(&solid, p, uv, &diag));
        inside += @intFromBool(place == .inside);
    };
    // The grid reached all three answers' ground
    try testing.expect(inside > 0 and inside < GRID * GRID and near > 0);
    // And a ring's corners, exactly on the boundary
    for (outer[0..4]) |c| try testing.expectEqual(in_face.Place.boundary, try index.classify(&solid, .{ c[0], c[1], 0 }, in_face.uvOf(&solid, f, .{ c[0], c[1], 0 }), &diag));
}

test "face edges: a straight edge's box holds its line between its vertices' feet where its curve's range stops short of a foot (find kz's review)" {
    // The trees that pair a point with a face's edges read a straight edge as the paves do,
    // by the segment between its vertices' points or its line between their feet
    // (`FaceEdges.boundaryVerdict`); their box was the curve's range and the vertices. A
    // curve's end may lie off its vertex within the tolerance and the gaps, and the
    // vertex off the line, so a foot can lie past the range and outside that box: a box's
    // bottom edge turned a quarter of a right angle, its end vertex moved off the line
    // `KZ_OFF` and its range ending `KZ_SHORT` before that vertex's foot. The edge's box
    // (`bbox.edgeBounds`) holds the feet, the vertices and the curve's range
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var plain = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer plain.deinit();
    const turn = mat.Affine.rotate(vec.Z3, std.math.pi / 4.0);
    var body = try transform.transform(testing.allocator, &plain, &turn, .{}, &diag);
    defer body.deinit();
    var asked: usize = 0;
    for (body.edges.items, 0..) |*e, i| {
        if (e.flags.tombstone or body.geometry.curve(e.curve) != .line) continue;
        const line = body.geometry.curve(e.curve).line;
        const a = body.point(e.start);
        const b = body.point(e.end);
        // A bottom edge, not along an axis
        if (a[2] != 0 or b[2] != 0) continue;
        const across = vec.normalized(vec.cross(line.d, vec.Z3)).?;
        body.geometry.points.items[@backingInt(body.vertex(e.end).point)] = vec.addScaled(b, across, KZ_OFF);
        e.t1 = line.project(b) - KZ_SHORT;
        const end = body.point(e.end);
        const foot = line.eval(line.project(end));
        var short = line.bounds(e.t0, e.t1);
        short.grow(a);
        short.grow(end);
        // The curve's range and the vertices miss the foot by up to the smaller offset
        try testing.expect(!short.contains(foot));
        const box = bbox.edgeBounds(&body, .of(i));
        for ([_]Vec3{ a, end, foot, line.eval(e.t0), line.eval(e.t1) }) |p| try testing.expect(box.contains(p));
        asked += 1;
        break;
    }
    try testing.expectEqual(1, asked);
}

test "face edges: a many-sided face whose corners lie off its plane answers a ray by its trees as by the scan, by the sides it is drawn with too" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var ring: [SIDES]Vec2 = undefined;
    for (&ring, 0..) |*o, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / SIDES;
        o.* = .{ 3 * @cos(t), 2 * @sin(t) };
    }
    var sheet = try primitives.polygon(testing.allocator, tol, &ring, &diag);
    defer sheet.deinit();
    var level = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer level.deinit();
    // Askew, so that no box of an edge holds the side beside it by lying level with the face
    const turn = mat.Affine.rotate(.{ 0.36, 0.48, 0.8 }, 1.1);
    var solid = try transform.transform(testing.allocator, &level, &turn, .{}, &diag);
    defer solid.deinit();
    const up = turn.vector(vec.Z3);
    const f: types.FaceIndex = for (solid.faces.items, 0..) |face, i| {
        const plane = solid.geometry.planes.items[face.surface.index];
        if (@abs(plane.height(vec.ZERO3)) < tol.zone and @abs(vec.dot(plane.frame.z, up)) > 0.5) break types.FaceIndex.of(i);
    } else return error.NoFace;
    // As a boolean leaves them (D28): the corners off the plane, the edges' lines with them
    for (solid.vertices.items, 0..) |v, i| {
        const at = &solid.geometry.points.items[@backingInt(v.point)];
        if (@abs(vec.dot(at.*, up)) < tol.zone) at.* = vec.addScaled(at.*, up, LIFTS[i % LIFTS.len] * tol.zone);
    }
    for (solid.edges.items) |*e| {
        if (e.flags.tombstone) continue;
        const a = solid.point(e.start);
        const b = solid.point(e.end);
        solid.geometry.lines.items[e.curve.index] = curves.Line.through(a, b).?;
        e.t0 = 0;
        e.t1 = vec.distance(a, b);
    }
    var index = try face_edges.FaceEdges.buildForRays(testing.allocator, &solid, f, tol.zone, &diag);
    defer index.deinit(testing.allocator);
    try testing.expect(index.edges.len >= face_edges.INDEXED_AT_LEAST);
    var places: std.ArrayList(u32) = .empty;
    defer places.deinit(testing.allocator);
    var by_side: usize = 0;
    var off: usize = 0;
    for (index.edges) |e| {
        const a = solid.point(solid.edge(e).start);
        const b = solid.point(solid.edge(e).end);
        const beside = vec.normalized(vec.cross(up, vec.sub(b, a))).?;
        for (ASKED_ALONG) |share| for (ASKED_BESIDE) |x| for (ASKED_OVER) |y| {
            const p = vec.addScaled(vec.addScaled(vec.lerp(a, b, share), beside, x * tol.zone), up, y * tol.zone);
            const scanned = try in_face.atEdge(&solid, f, p, tol.zone, &diag);
            try testing.expectEqual(scanned, index.atEdge(&solid, p, tol.zone));
            off += @intFromBool(!scanned);
            if (scanned and !try in_face.nearEdge(&solid, f, p, tol.zone, &diag)) by_side += 1;
            // A segment no longer than the place itself passes every edge there
            try index.alongSegment(testing.allocator, p, up, 0, 1e-3 * tol.zone, &places);
            for (index.edges, 0..) |other, k| {
                if (!in_face.atSide(&solid, f, other, p, tol.zone) and in_face.boundaryEdgeDistance(&solid, other, p) > tol.zone) continue;
                try testing.expect(std.mem.indexOfScalar(u32, places.items, @intCast(2 * k + 1)) != null);
            }
        };
    }
    try testing.expect(by_side > 0 and off > 0);
}

test "face edges: triangles read as the one face they would be joined answer without the edges between them (find vc2)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // A fan about its first corner, and a triangle under it that is none of the face
    var points: [FAN + 3]Vec3 = undefined;
    var triangles: [2 * (FAN + 2)][3]u32 = undefined;
    points[0] = .{ 0, -1, 0 };
    for (points[1 .. FAN + 2], 0..) |*p, k| {
        const t = std.math.pi * @as(f64, @floatFromInt(k)) / FAN;
        p.* = .{ @cos(t), @sin(t), 0 };
    }
    points[FAN + 2] = .{ 0, 0, 1 };
    for (0..FAN) |k| triangles[k] = .{ 0, @intCast(k + 2), @intCast(k + 1) };
    for (0..FAN + 2) |k| triangles[FAN + k] = .{ @intCast(k), @intCast((k + 1) % (FAN + 2)), FAN + 2 };
    var solid = try primitives.polyhedron(testing.allocator, tol, &points, triangles[0 .. 2 * FAN + 2], &diag);
    defer solid.deinit();
    var faces: std.ArrayList(types.FaceIndex) = .empty;
    defer faces.deinit(testing.allocator);
    var set = try std.DynamicBitSetUnmanaged.initEmpty(testing.allocator, solid.faces.items.len);
    defer set.deinit(testing.allocator);
    for (solid.faces.items, 0..) |f, i| if (@abs(solid.geometry.planes.items[f.surface.index].frame.z[2]) > 1 - tol.angle) {
        try faces.append(testing.allocator, .of(i));
        set.set(i);
    };
    try testing.expectEqual(FAN, faces.items.len);
    var index = try face_edges.FaceEdges.buildJoined(testing.allocator, &solid, faces.items, &set, REACH, &diag);
    defer index.deinit(testing.allocator);
    // The outline alone: the arc's chords and the two sides
    try testing.expectEqual(FAN + 2, index.edges.len);
    const frame = solid.geometry.planes.items[solid.faces.items[@backingInt(faces.items[0])].surface.index].frame;
    for (points[2 .. FAN + 1]) |p| for ([_]f64{ 0.1, 0.5, 0.9, 1.1 }) |along| {
        // Along the edges between them
        const at = vec.lerp(points[0], p, along);
        const uv = frame.toLocal(at);
        try testing.expectEqual(along < 1, index.winds(.{ uv[0], uv[1] }).?);
        try testing.expect(index.boundaryDistance(&solid, at, tol.zone) > tol.zone);
    };
}
