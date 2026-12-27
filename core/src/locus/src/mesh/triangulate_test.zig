//! The triangulator on squares, convex and concave polygons, holes, collinear and level
//! vertices, stars, and what it refuses; every result checked for the triangle count, the
//! area, the winding, the constraint edges and the Delaunay condition.

const std = @import("std");
const talloc = @import("../test_alloc.zig");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const triangulate = @import("triangulate.zig");
const canonical = @import("../geometry/canonical.zig");
const Vec2 = vec.Vec2;
const Polygon = triangulate.Polygon;

/// How close the triangles' area is to the polygon's, relative.
const CLOSE = 1e-12;
/// A cap of the 2D chain fuzzer's extrusion (2026-11-21, bw), its chorded outline as the
/// tessellator gave it: two arcs leave (2, 0) (the seventh point) 7.1° apart, curving the
/// same way, the flatter one's single chord to (1.109, 0.164) crossing the other's chord
/// from (1.80, 0.035) 0.2 from the vertex; the region between the chords is wound twice.
const CROSSED_CAP = [_]Vec2{ .{ 6, 0 }, .{ 4, 3 }, .{ 3.75, 3.1666666666666665 }, .{ 2.6, 2.4000000000000004 }, .{ 1.1903200733589268, 0.2854801100383906 }, .{ 1.8014947190130184, 0.03496997149489123 }, .{ 2, 0 }, .{ 1.1093541668271576, 0.16403125024073617 }, .{ 1, 0 }, .{ 1, 0.20871215252208009 }, .{ 0.23223304703363068, 0.7322330470336313 }, .{ -0.5, 2.5000000000000004 }, .{ 0.23223304703363135, 4.267766952966369 }, .{ 1, 4.7912878474779195 }, .{ 1, 5 }, .{ 0.8483011093985733, 4.945976220173328 }, .{ -0.7087485216717395, 3.8712224601329233 }, .{ -1.5879845232121115, 2.195978223631126 }, .{ -1.5879845232121124, 0.30402177636887695 }, .{ -0.7087485216717413, -1.371222460132921 }, .{ 0.8483011093985715, -2.4459762201733284 }, .{ 2.726463064002831, -2.674026369513976 }, .{ 4.495473072646427, -2.0031293672431496 }, .{ 5.75007226123078, -0.5869796313957469 } };
/// One ring round a square whose closing edges dip through its first edge and come back
/// up, crossing it twice far from any vertex.
const BOW_TIE = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 }, .{ 2, -1 }, .{ 2, 1 } };
/// A square's loop bridged to a hole (find cp's face): round the square from (0, 0), along
/// the bridge from (0, 4) to the hole's corner (1, 3), clockwise round the hole and back
/// along the bridge; vertex 3 and vertex 4 each passed twice.
const KEYHOLE_POINTS = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 }, .{ 1, 3 }, .{ 2, 3 }, .{ 2, 1 }, .{ 1, 1 } };
const KEYHOLE_LOOP = [_]u32{ 0, 1, 2, 3, 4, 5, 6, 7, 4, 3 };
/// The keyhole's region: the square less the hole.
const KEYHOLE_AREA: f64 = 16 - 2;
/// A square 10 a side with a notch from its top whose tip stands `TOUCH_LIFTS` over the
/// middle of its bottom edge (find cw's touch: a point of the rings inside another of
/// their edges, a few ulps to the region's side of it), and a hole whose lowest corner
/// stands so over that edge. The band a point that near is refused within is D27's at
/// the rings' coordinates: 64 ulps of 10, 1.4e-13.
const TOUCH_SQUARE: f64 = 10;
/// Within the band, the touch refused (one exactly on the edge, and below it, through it).
const TOUCH_LIFTS_REFUSED = [_]f64{ 0, 1e-15, 1e-14, 1e-13, -1e-15 };
/// Past it, the polygon triangulated.
const TOUCH_LIFTS_MESHED = [_]f64{ 1e-12, 1e-9, 1e-6 };
/// Find dq's face (the overlap rules' triangulation of a solids chain's result, the first
/// sessions on 05c27278): one triangle, its base 8.9e-4 wide and its apex 0.66 over it, of
/// area 2.9e-4; and the family about it: the base's widths, the apex's offsets along the
/// base's line, and the moves of the whole.
const SLIVER = [_]Vec2{ .{ 8.774965413038618, 4.996003610813204e-16 }, .{ 8.189034666444151, 0.6623949587393234 }, .{ 8.774079144190706, 1.1102230246251565e-16 } };
const SLIVER_BASES = [_]f64{ 1e-6, 8.86e-4, 1e-2 };
const SLIVER_APEX_OFFSETS = [_]f64{ -0.586, 0, 3 };
const SLIVER_MOVES = [_]Vec2{ .{ 0, 0 }, .{ 1e3, -1e3 }, .{ -8.77, 0 } };
/// The comparison of the crossing check with a scan over every pair of edges (the audit of
/// 2026-12-07): random rings of at most `CHECK_POINTS_MOST` points; and a point some bands
/// (D27's at the rings' coordinates) beside an edge, the edge flat, steep, diagonal and a
/// hair either side of it, the point through the edge, on it, within the band, at it and
/// past it, at the edge's middle, inside its end by and past it by bands, in place and far.
const CHECK_RANDOM_RINGS: usize = 3000;
const CHECK_POINTS_MOST: usize = 14;
const CHECK_ANGLES = [_]f64{ 0, 0.5, std.math.pi / 4.0 - 1e-9, std.math.pi / 4.0, std.math.pi / 4.0 + 1e-9, 1.2, std.math.pi / 2.0, 2.4 };
const CHECK_LIFTS = [_]f64{ -1, 0, 0.5, 0.99, 1, 1.01, 1.5, 2, 3 };
/// Along the edge from its middle: units, and bands beyond.
const CHECK_ALONG = [_][2]f64{ .{ 0, 0 }, .{ 4, -0.5 }, .{ 4, -1 }, .{ 4, -1.5 }, .{ 4, -3 }, .{ 4, 0.5 }, .{ -4, 1 }, .{ -4, 2 } };
const CHECK_OFFSETS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -2e5 } };
/// Steps of the point near a diagonal edge's end, along and across, over two bands.
const CHECK_END_STEPS: usize = 200;
/// The touch case's points: a rectangle and a triangle.
const TOUCHING_POINTS = 7;
/// Find kb's face (the overlap rules' reading of a union's face in its plane, the
/// locus_solids session on aef0aa4f): the face runs up a step's edge from its fifth-last
/// point to the first and back down the step's other edge to the second, on one line
/// (x = 2.498 exactly), the second 3e-14 below the fifth-last, within D27's band of it.
const KB_FACE = [_]Vec2{ .{ 2.498, 0.0000000000000049453638771845835 }, .{ 2.498, -0.2499849990000197 }, .{ 2.498, -0.5000049990000198 }, .{ 3.498, -0.5000049990000198 }, .{ 3.498, 1.2500160009999801 }, .{ 3, 1.25001600099998 }, .{ 3, 1.6782607152651607 }, .{ 1.1686700000000187, 1.4166450009999723 }, .{ 1.1686700000000187, 2.0833150009999915 }, .{ 1.3591557142857387, 2.7500150010000106 }, .{ 0.498, 2.7500150010000106 }, .{ 0.498, 1.7500300000000053 }, .{ 0, 1.7500300000000002 }, .{ 0, 0 }, .{ 0.498, 0.000000000000004834341574722068 }, .{ 0.498, -0.24998499899998966 }, .{ 2.498, -0.24998499899998966 } };
/// Find kb's family: a notch's side up to a tip and back down along it past the notch's
/// corner by each of these (the far end beyond the corner, at it, within D27's band of it
/// either way, past the band, and short of the corner), and the tip moved off the line
/// across by each of `FOLD_TIP_OFFSETS`, the region then a wedge.
const FOLD_PASTS = [_]f64{ 0, 1e-15, 3e-14, 1e-13, 1e-3, -1e-15, -3e-14, -1e-3 };
const FOLD_TIP_OFFSETS = [_]f64{ 1e-15, 1e-12, 1e-6, 1e-3 };
/// The fold's points (`foldRing`).
const FOLD_POINTS = 10;
/// Find oc's faces: a square with so many holes along a side, a unit apart, of so many sides
/// of radius `HOLES_RADIUS`, whose triangles' areas summed in order missed the square's less
/// the holes' by more than the bound from most first points and orders of the holes.
const HOLES_FACES = [_]struct { side: usize, sides: usize }{ .{ .side = 16, .sides = 12 }, .{ .side = 20, .sides = 12 }, .{ .side = 24, .sides = 6 } };
const HOLES_RADIUS: f64 = 0.3;

/// The rings' signed area (`math/area.zig`, each ring about its first point).
fn polygonArea(polygon: Polygon) f64 {
    return @import("../math/area.zig").ofRings(polygon.points, polygon.starts).value;
}

/// The winding of the rings about `p`: non-zero inside the region.
fn winding(polygon: Polygon, p: Vec2) i32 {
    var w: i32 = 0;
    for (0..polygon.rings()) |r| {
        const ring = polygon.ring(r);
        for (ring, 0..) |a, i| {
            const b = ring[(i + 1) % ring.len];
            if (a[1] <= p[1]) {
                if (b[1] > p[1] and predicates.orient2d(a, b, p) > 0) w += 1;
            } else if (b[1] <= p[1] and predicates.orient2d(a, b, p) < 0) w -= 1;
        }
    }
    return w;
}

/// Every triangle counter-clockwise, of positive area, its centroid inside the region, the
/// triangles together as large as the polygon and as many as n + 2h − 2; every ring edge
/// among the triangles' edges; and no point strictly inside any triangle's circumcircle
/// that the triangle can see across an unconstrained edge (the constrained Delaunay
/// condition, checked the slow way).
fn expectTriangulation(polygon: Polygon, triangles: []const [3]u32) !void {
    const points = polygon.points;
    // n + 2h − 2 triangles for a simple polygon; a weakly simple one (a point repeated)
    // has fewer or more by two per touching point
    var repeated = false;
    for (points, 0..) |p, i| for (points[0..i]) |q| if (p[0] == q[0] and p[1] == q[1]) {
        repeated = true;
    };
    if (!repeated) try testing.expectEqual(points.len + 2 * (polygon.rings() - 1) - 2, triangles.len);
    var area: f64 = 0;
    var edges: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    defer edges.deinit(talloc.allocator());
    for (triangles) |t| {
        const a = points[t[0]];
        const b = points[t[1]];
        const c = points[t[2]];
        const turn = predicates.orient2d(a, b, c);
        try testing.expect(turn > 0);
        area += turn / 2;
        const centroid = vec.scale2(vec.add2(vec.add2(a, b), c), 1.0 / 3.0);
        try testing.expect(winding(polygon, centroid) != 0);
        for (0..3) |i| {
            // A touching point may be named by any of its passages
            const key = edgeKey(firstAt(points, t[i]), firstAt(points, t[(i + 1) % 3]));
            const entry = try edges.getOrPut(talloc.allocator(), key);
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
        }
    }
    try testing.expectApproxEqRel(polygonArea(polygon), area, CLOSE);
    for (0..polygon.rings()) |r| {
        const first = polygon.starts[r];
        const last = polygon.starts[r + 1] - 1;
        for (first..last + 1) |i| {
            const j: u32 = if (i == last) first else @intCast(i + 1);
            try testing.expectEqual(@as(?u32, 1), edges.get(edgeKey(firstAt(points, @intCast(i)), firstAt(points, j))));
        }
    }
    // Delaunay: for every pair of triangles across an unconstrained edge, the fourth
    // point is not strictly inside the circumcircle of the other three
    for (triangles, 0..) |t, ti| {
        for (triangles[ti + 1 ..]) |s| {
            for (0..3) |i| for (0..3) |j| {
                const p = t[i];
                const q = t[(i + 1) % 3];
                if (s[j] != q or s[(j + 1) % 3] != p) continue;
                if (isRingEdge(polygon, p, q)) continue;
                const r = t[(i + 2) % 3];
                const d = s[(j + 2) % 3];
                try testing.expect(predicates.incircle(points[p], points[q], points[r], points[d]) <= 0);
            };
        }
    }
}

/// The first point at the place of point `i`: what the triangles name a touching point by.
fn firstAt(points: []const Vec2, i: u32) u32 {
    for (points[0..i], 0..) |p, k| if (p[0] == points[i][0] and p[1] == points[i][1]) return @intCast(k);
    return i;
}

fn edgeKey(a: u32, b: u32) u64 {
    return (@as(u64, @min(a, b)) << 32) | @max(a, b);
}

fn isRingEdge(polygon: Polygon, a: u32, b: u32) bool {
    for (0..polygon.rings()) |r| {
        const first = polygon.starts[r];
        const last = polygon.starts[r + 1] - 1;
        for (first..last + 1) |i| {
            const j: u32 = if (i == last) first else @intCast(i + 1);
            const fi = firstAt(polygon.points, @intCast(i));
            const fj = firstAt(polygon.points, j);
            if ((fi == a and fj == b) or (fi == b and fj == a)) return true;
        }
    }
    return false;
}

fn expectPolygon(points: []const Vec2, starts: []const u32) !void {
    const polygon: Polygon = .{ .points = points, .starts = starts };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("polygon of {d} points in {d} rings: {f}\n", .{ points.len, starts.len - 1, &diag });
    const triangles = try triangulate.triangulate(talloc.allocator(), polygon, &diag);
    defer talloc.allocator().free(triangles);
    try expectTriangulation(polygon, triangles);
}

fn expectRefused(points: []const Vec2, starts: []const u32, code: @import("../diagnostics.zig").Code) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectError(error.InvalidInput, triangulate.triangulate(talloc.allocator(), .{ .points = points, .starts = starts }, &diag));
    try testing.expectEqual(code, diag.first().?.code);
}

test "triangulate: a square is two triangles, a triangle one" {
    try expectPolygon(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } }, &.{ 0, 4 });
    try expectPolygon(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 5, 7 } }, &.{ 0, 3 });
}

test "triangulate: a regular polygon's triangulation is Delaunay, whichever diagonals the sweep drew" {
    var points: [16]Vec2 = undefined;
    for (&points, 0..) |*p, i| {
        const a = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 16;
        p.* = .{ 5 * @cos(a), 5 * @sin(a) };
    }
    try expectPolygon(&points, &.{ 0, 16 });
}

test "triangulate: an L, a comb and a star, their reflex corners split and merged" {
    try expectPolygon(&.{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 5 }, .{ 5, 5 }, .{ 5, 20 }, .{ 0, 20 } }, &.{ 0, 6 });
    // A comb: teeth up, every tooth's gap a merge vertex below two split vertices
    try expectPolygon(&.{ .{ 0, 0 }, .{ 14, 0 }, .{ 14, 10 }, .{ 12, 10 }, .{ 12, 3 }, .{ 10, 3 }, .{ 10, 10 }, .{ 8, 10 }, .{ 8, 3 }, .{ 6, 3 }, .{ 6, 10 }, .{ 4, 10 }, .{ 4, 3 }, .{ 2, 3 }, .{ 2, 10 }, .{ 0, 10 } }, &.{ 0, 16 });
    var star: [20]Vec2 = undefined;
    for (&star, 0..) |*p, i| {
        const a = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 20;
        const r: f64 = if (i % 2 == 0) 10 else 4;
        p.* = .{ r * @cos(a), r * @sin(a) };
    }
    try expectPolygon(&star, &.{ 0, 20 });
}

test "triangulate: a hole, and a hole with a hole's worth of islands around it" {
    // A square with a square hole: 8 points, 1 hole, 8 triangles
    try expectPolygon(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 3, 3 }, .{ 3, 7 }, .{ 7, 7 }, .{ 7, 3 } }, &.{ 0, 4, 8 });
    // Three holes in a row, one a triangle
    try expectPolygon(&.{
        .{ 0, 0 },  .{ 30, 0 }, .{ 30, 10 }, .{ 0, 10 },
        .{ 2, 2 },  .{ 2, 8 },  .{ 8, 8 },   .{ 8, 2 },
        .{ 12, 2 }, .{ 15, 8 }, .{ 18, 2 },  .{ 22, 3 },
        .{ 22, 7 }, .{ 28, 7 }, .{ 28, 3 },
    }, &.{ 0, 4, 8, 11, 15 });
}

test "triangulate: collinear and level vertices, horizontal edges, a flat vertex on each side" {
    // A square with the midpoint of each side a vertex: flat vertices, three collinear points
    try expectPolygon(&.{ .{ 0, 0 }, .{ 5, 0 }, .{ 10, 0 }, .{ 10, 5 }, .{ 10, 10 }, .{ 5, 10 }, .{ 0, 10 }, .{ 0, 5 } }, &.{ 0, 8 });
    // A staircase: every edge horizontal or vertical, many vertices level with each other
    try expectPolygon(&.{ .{ 0, 0 }, .{ 30, 0 }, .{ 30, 10 }, .{ 20, 10 }, .{ 20, 20 }, .{ 10, 20 }, .{ 10, 30 }, .{ 0, 30 } }, &.{ 0, 8 });
    // A hole whose top is level with a notch of the outer ring
    try expectPolygon(&.{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 10 }, .{ 15, 10 }, .{ 15, 8 }, .{ 12, 8 }, .{ 12, 10 }, .{ 0, 10 }, .{ 3, 3 }, .{ 3, 8 }, .{ 8, 8 }, .{ 8, 3 } }, &.{ 0, 8, 12 });
}

test "triangulate: weakly simple polygons: an hourglass pinched at a point, a hole touching the outer ring, a slit as one loop" {
    // An hourglass: one ring through its waist twice, two lobes of one triangle each
    try expectPolygon(&.{ .{ 0, 10 }, .{ 5, 5 }, .{ 0, 0 }, .{ 10, 0 }, .{ 5, 5 }, .{ 10, 10 } }, &.{ 0, 6 });
    // A square with a triangular hole whose corner is the square's corner
    try expectPolygon(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 0, 0 }, .{ 3, 6 }, .{ 6, 3 } }, &.{ 0, 4, 7 });
    // The same hole as one loop through the corner twice, as the overlay's boundary walk
    // writes a hole that touches the outer loop
    try expectPolygon(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 0, 0 }, .{ 3, 6 }, .{ 6, 3 } }, &.{ 0, 7 });
    // A square split by a slit from the left side to a point of the right side: two
    // lobes touching at that point, as one loop
    try expectPolygon(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 5 }, .{ 10, 10 }, .{ 0, 10 }, .{ 0, 6 }, .{ 10, 5 }, .{ 0, 4 } }, &.{ 0, 8 });
    // Two squares touching at a corner, as two rings
    try expectPolygon(&.{ .{ 0, 0 }, .{ 5, 0 }, .{ 5, 5 }, .{ 0, 5 }, .{ 5, 5 }, .{ 10, 5 }, .{ 10, 10 }, .{ 5, 10 } }, &.{ 0, 4, 8 });
}

test "triangulate: a thin quadrilateral gets the Delaunay diagonal, the other being illegal" {
    // The sweep draws no diagonal in a convex quadrilateral; the stack walk joins the top
    // and the bottom, which is the illegal diagonal here: the flip must happen
    const points = [_]Vec2{ .{ 0, 0 }, .{ 10, -1 }, .{ 20, 0 }, .{ 10, 1 } };
    const polygon: Polygon = .{ .points = &points, .starts = &.{ 0, 4 } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const triangles = try triangulate.triangulate(talloc.allocator(), polygon, &diag);
    defer talloc.allocator().free(triangles);
    try expectTriangulation(polygon, triangles);
    // Both triangles hold the short diagonal (1, 3)
    for (triangles) |t| {
        var has_1 = false;
        var has_3 = false;
        for (t) |v| {
            if (v == 1) has_1 = true;
            if (v == 3) has_3 = true;
        }
        try testing.expect(has_1 and has_3);
    }
}

test "triangulate: the same polygon twice gives the same triangles" {
    const points = [_]Vec2{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 10 }, .{ 15, 10 }, .{ 15, 8 }, .{ 12, 8 }, .{ 12, 10 }, .{ 0, 10 }, .{ 3, 3 }, .{ 3, 8 }, .{ 8, 8 }, .{ 8, 3 } };
    const polygon: Polygon = .{ .points = &points, .starts = &.{ 0, 8, 12 } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const first = try triangulate.triangulate(talloc.allocator(), polygon, &diag);
    defer talloc.allocator().free(first);
    const second = try triangulate.triangulate(talloc.allocator(), polygon, &diag);
    defer talloc.allocator().free(second);
    try testing.expectEqualSlices([3]u32, first, second);
}

test "triangulate: what is not a simple polygon is refused, saying what" {
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    try expectRefused(&square, &.{ 0, 3, 4 }, .ring_too_small);
    try expectRefused(&square, &.{ 1, 4 }, .ring_starts);
    try expectRefused(&square, &.{ 0, 3 }, .ring_starts);
    try expectRefused(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 0 }, .{ 0, 10 } }, &.{ 0, 4 }, .not_simple);
    try expectRefused(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, std.math.nan(f64) }, .{ 0, 10 } }, &.{ 0, 4 }, .not_finite);
    // A bow tie: its rings cross
    try expectRefused(&.{ .{ 0, 0 }, .{ 10, 10 }, .{ 10, 0 }, .{ 0, 10 } }, &.{ 0, 4 }, .not_simple);
    // A hole outside its outer ring
    try expectRefused(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 20, 2 }, .{ 20, 8 }, .{ 28, 8 }, .{ 28, 2 } }, &.{ 0, 4, 8 }, .not_simple);
    // A notch from the top whose tip lies on the ring's own edge, below or beside it: no
    // passage through one point, so nothing to reweave; the triangles crossed the edge,
    // their count and signed area the polygon's all the same (the fuzzer, 2026-11-16: a
    // face's notch reaching an arc's chord)
    try expectRefused(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 6, 10 }, .{ 5, 0 }, .{ 4, 10 }, .{ 0, 10 } }, &.{ 0, 7 }, .not_simple);
    try expectRefused(&.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 4, 10 }, .{ 10, 5 }, .{ 2, 10 }, .{ 0, 10 } }, &.{ 0, 7 }, .not_simple);
}

test "triangulate: allocation failure anywhere leaves nothing allocated" {
    const points = [_]Vec2{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 10 }, .{ 15, 10 }, .{ 15, 8 }, .{ 12, 8 }, .{ 12, 10 }, .{ 0, 10 }, .{ 3, 3 }, .{ 3, 8 }, .{ 8, 8 }, .{ 8, 3 } };
    const polygon: Polygon = .{ .points = &points, .starts = &.{ 0, 8, 12 } };
    try testing.checkAllAllocationFailures(talloc.allocator(), struct {
        fn run(allocator: std.mem.Allocator, p: Polygon) !void {
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            const triangles = try triangulate.triangulate(allocator, p, &diag);
            allocator.free(triangles);
        }
    }.run, .{polygon});
}

/// `triangulateWith(polygon, extra)`: `used` of the extra points are inserted (each at
/// three triangles at least, adding two), the rest left out; the triangles are
/// counter-clockwise, cover the polygon exactly, hold each ring edge once and are
/// Delaunay across every other edge.
fn expectInserted(points: []const Vec2, starts: []const u32, extra: []const Vec2, used: usize) !void {
    const polygon: Polygon = .{ .points = points, .starts = starts };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const triangles = try triangulate.triangulateWith(talloc.allocator(), polygon, extra, &diag);
    defer talloc.allocator().free(triangles);
    const all = try talloc.allocator().alloc(Vec2, points.len + extra.len);
    defer talloc.allocator().free(all);
    @memcpy(all[0..points.len], points);
    @memcpy(all[points.len..], extra);
    try testing.expectEqual(points.len + 2 * (polygon.rings() - 1) - 2 + 2 * used, triangles.len);
    const degree = try talloc.allocator().alloc(usize, all.len);
    defer talloc.allocator().free(degree);
    @memset(degree, 0);
    var area: f64 = 0;
    var edges: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    defer edges.deinit(talloc.allocator());
    for (triangles) |t| {
        const turn = predicates.orient2d(all[t[0]], all[t[1]], all[t[2]]);
        try testing.expect(turn > 0);
        area += turn / 2;
        for (0..3) |i| {
            degree[t[i]] += 1;
            const entry = try edges.getOrPut(talloc.allocator(), edgeKey(t[i], t[(i + 1) % 3]));
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
        }
    }
    try testing.expectApproxEqRel(polygonArea(polygon), area, CLOSE);
    var inserted: usize = 0;
    for (degree[points.len..]) |d| {
        if (d > 0) inserted += 1;
        try testing.expect(d == 0 or d >= 3);
    }
    try testing.expectEqual(used, inserted);
    for (0..polygon.rings()) |r| {
        const first = polygon.starts[r];
        const last = polygon.starts[r + 1] - 1;
        for (first..last + 1) |i| {
            const j: u32 = if (i == last) first else @intCast(i + 1);
            try testing.expectEqual(@as(?u32, 1), edges.get(edgeKey(@intCast(i), j)));
        }
    }
    for (triangles, 0..) |t, ti| {
        for (triangles[ti + 1 ..]) |s| {
            for (0..3) |i| for (0..3) |j| {
                const p = t[i];
                const q = t[(i + 1) % 3];
                if (s[j] != q or s[(j + 1) % 3] != p) continue;
                if (p < points.len and q < points.len and isRingEdge(polygon, p, q)) continue;
                try testing.expect(predicates.incircle(all[p], all[q], all[t[(i + 2) % 3]], all[s[(j + 2) % 3]]) <= 0);
            };
        }
    }
}

test "triangulateWith: a point inside a triangle splits it in three, one on a diagonal splits both sides, the rest are left out" {
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    try expectInserted(&square, &.{ 0, 4 }, &.{.{ 3, 6 }}, 1);
    // The base triangulation's diagonal runs from (0, 0) to (10, 10) or the other way:
    // the centre is on either
    try expectInserted(&square, &.{ 0, 4 }, &.{.{ 5, 5 }}, 1);
    try expectInserted(&square, &.{ 0, 4 }, &.{ .{ 5, 5 }, .{ 2, 2 }, .{ 8, 2 } }, 3);
    // Outside, on a ring's edge, at a vertex, not finite
    try expectInserted(&square, &.{ 0, 4 }, &.{ .{ 15, 5 }, .{ 5, 0 }, .{ 0, 0 }, .{ 10, 10 } }, 0);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectError(error.InvalidInput, triangulate.triangulateWith(talloc.allocator(), .{ .points = &square, .starts = &.{ 0, 4 } }, &.{.{ std.math.nan(f64), 1 }}, &diag));
}

test "triangulateWith: a grid of points in a square is a Delaunay grid; points in a hole are left out" {
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    var grid: [25]Vec2 = undefined;
    for (0..5) |i| for (0..5) |j| {
        grid[i * 5 + j] = .{ 1.5 + 1.75 * @as(f64, @floatFromInt(i)), 1.5 + 1.75 * @as(f64, @floatFromInt(j)) };
    };
    try expectInserted(&square, &.{ 0, 4 }, &grid, 25);
    const pierced = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 4, 4 }, .{ 4, 6 }, .{ 6, 6 }, .{ 6, 4 } };
    try expectInserted(&pierced, &.{ 0, 4, 8 }, &.{ .{ 5, 5 }, .{ 4.5, 5.5 }, .{ 2, 2 }, .{ 8, 8 } }, 2);
}

test "triangulateWith: random points in a square are inserted in any order and the result is Delaunay" {
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    var prng = std.Random.DefaultPrng.init(0x7e55);
    const random = prng.random();
    for (0..20) |_| {
        var extra: [40]Vec2 = undefined;
        for (&extra) |*p| p.* = .{ random.float(f64) * 10, random.float(f64) * 10 };
        try expectInserted(&square, &.{ 0, 4 }, &extra, extra.len);
    }
}

test "triangulate: the area refusal reports areas of any size or sign" {
    // The fuzzer's find (2026-11-12): the refusal scaled both areas by 10⁶ into integers,
    // which panicked for an area past 2⁶⁴ / 10⁶ or below zero. A polygon pinched at a
    // point (so the triangles are not counted) with a hole outside its outer ring is
    // refused by its area: once at a scale of 10¹¹, once with a hole larger than the
    // ring, so the polygon's area is negative
    const huge = [_]Vec2{ .{ 0, 0 }, .{ 1e12, 0 }, .{ 5e11, 5e11 }, .{ 1e12, 1e12 }, .{ 0, 1e12 }, .{ 5e11, 5e11 }, .{ 2e12, 2e11 }, .{ 2e12, 8e11 }, .{ 2.8e12, 8e11 }, .{ 2.8e12, 2e11 } };
    const negative = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 5, 5 }, .{ 10, 10 }, .{ 0, 10 }, .{ 5, 5 }, .{ 20, 2 }, .{ 20, 8 }, .{ 40, 8 }, .{ 40, 2 } };
    const expected = [_]f64{ 5e23 - 4.8e23, 50 - 120 };
    for ([_][]const Vec2{ &huge, &negative }, expected) |points, area| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.InvalidInput, triangulate.triangulate(talloc.allocator(), .{ .points = points, .starts = &.{ 0, 6, 10 } }, &diag));
        const finding = diag.first().?;
        try testing.expectEqual(.not_simple, finding.code);
        try testing.expectApproxEqRel(area, finding.threshold, 1e-9);
        try testing.expect(finding.measured != finding.threshold);
    }
}

test "triangulate: a polygon far from the origin is triangulated as near it" {
    // The polygon's area, which the triangles' must match, summed about the origin: a
    // sliver 1e7 out summed terms of 1e14 to an area of 0, and the polygon was refused as
    // not simple. About each ring's first point; a square with a hole there too
    const at = Vec2{ 1e7, 1e7 };
    const sliver = [_]Vec2{ at, vec.add2(at, .{ 1, 0 }), vec.add2(at, .{ 0.5, 0.01 }) };
    try expectPolygon(&sliver, &.{ 0, 3 });
    var holed: [8]Vec2 = undefined;
    for ([_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 4, 4 }, .{ 4, 6 }, .{ 6, 6 }, .{ 6, 4 } }, &holed) |p, *q| q.* = vec.add2(at, p);
    try expectPolygon(&holed, &.{ 0, 4, 8 });
}

/// Point `p` turned `quarter` quarter turns about the origin, then mirrored in the y axis
/// when `mirrored`: exact.
fn moved(p: Vec2, quarter: usize, mirrored: bool) Vec2 {
    var q = p;
    for (0..quarter) |_| {
        const turned: Vec2 = .{ -q[1], q[0] };
        q = turned;
    }
    return if (mirrored) .{ -q[0], q[1] } else q;
}

test "triangulate: rings whose edges cross, the region between them wound twice, are refused in every quarter turn, mirrored or not" {
    // The 2D chain fuzzer's find (2026-11-21, bw): the sweep ran through the crossing and
    // covered the twice-wound region twice, the triangles' count, signed area and ring
    // sides all the polygon's (once with a triangle of no area across three points left
    // out and counted: a diagonal through a vertex), and the tessellator never refined
    // the arcs; the extrusion's mesh had a side used once
    var points: [CROSSED_CAP.len]Vec2 = undefined;
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ quarter, mirrored });
        // A mirror turns the ring clockwise: it is read backwards, the region kept on its left
        for (CROSSED_CAP, 0..) |p, k| points[if (mirrored) CROSSED_CAP.len - 1 - k else k] = moved(p, quarter, mirrored);
        try expectRefused(&points, &.{ 0, CROSSED_CAP.len }, .not_simple);
    };
    // Two edges crossing far from any vertex, as a bow tie: refused as well
    try expectRefused(&BOW_TIE, &.{ 0, BOW_TIE.len }, .not_simple);
}

/// `splitSlits` of the loop `ids` (and `steps`), as the rings of vertices it makes.
fn expectSplit(ids: []const u32, steps: ?[]const u32, rings: []const []const u32) !void {
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(talloc.allocator());
    var starts: std.ArrayList(u32) = .empty;
    defer starts.deinit(talloc.allocator());
    try triangulate.splitSlits(talloc.allocator(), ids, steps, &order, &starts);
    try testing.expectEqual(rings.len, starts.items.len);
    for (rings, 0..) |ring, r| {
        const to = if (r + 1 < starts.items.len) starts.items[r + 1] else order.items.len;
        const got = order.items[starts.items[r]..to];
        try testing.expectEqual(ring.len, got.len);
        for (ring, got) |v, k| try testing.expectEqual(v, ids[k]);
    }
}

test "triangulate: a loop's slits taken out split it into the rings either side, a spur's tip left out" {
    // A bridge to a hole: the square and the hole, the loop's continuation first
    try expectSplit(&KEYHOLE_LOOP, null, &.{ &.{ 3, 0, 1, 2 }, &.{ 4, 5, 6, 7 } });
    // A spur out to a point and back, of one step and of two: its tip goes, the rest is one
    // ring
    try expectSplit(&.{ 0, 1, 2, 3, 4, 3 }, null, &.{&.{ 3, 0, 1, 2 }});
    try expectSplit(&.{ 0, 1, 2, 3, 4, 5, 4, 3 }, null, &.{&.{ 3, 0, 1, 2 }});
    // A slit across the face from one side (vertex 0) to the other (3): the face whole
    try expectSplit(&.{ 0, 1, 2, 3, 0, 3, 4, 5 }, null, &.{&.{ 3, 4, 5, 0, 1, 2 }});
    // A loop through a point twice with no step run both ways (a pinch) is one ring
    try expectSplit(&.{ 0, 1, 2, 0, 3, 4 }, null, &.{&.{ 0, 1, 2, 0, 3, 4 }});
    // Along two edges between the same two vertices (a lens), and a pole's step from a
    // vertex to itself: no slit
    try expectSplit(&.{ 0, 1, 2, 3, 2, 1 }, &.{ 7, 8, 9, 10, 11, 12 }, &.{&.{ 0, 1, 2, 3, 2, 1 }});
    try expectSplit(&.{ 0, 0, 1, 2 }, null, &.{&.{ 0, 0, 1, 2 }});
    // A lens of two edges each one chord is a ring of two points, left to the caller (the
    // tessellator refines such a face's arcs)
    try expectSplit(&.{ 0, 1 }, &.{ 7, 8 }, &.{&.{ 0, 1 }});
    // A cylinder's loop: the bottom circle, up the seam, the top circle back, down the seam.
    // The seam run both ways is its two sides, apart in the face's parameters: marked, the
    // loop is whole; taken for a slit, it would fall apart into the two circles
    const seam = triangulate.NOT_A_SLIT;
    const cylinder = [_]u32{ 0, 10, 11, 0, 1, 20, 21, 1 };
    try expectSplit(&cylinder, &.{ 1, 1, 1, seam, 2, 2, 2, seam }, &.{&cylinder});
    try expectSplit(&cylinder, &.{ 1, 1, 1, 5, 2, 2, 2, 5 }, &.{ &.{ 0, 10, 11 }, &.{ 1, 20, 21 } });
}

test "triangulate: a face's loop bridged to a hole triangulates once its bridge is taken out, refused as it was" {
    // Find cp: the triangulator rightly refuses a bridge's two passages along one segment,
    // which leave no wedge to reweave; split, the square and its hole triangulate to the
    // region's area
    var points: [KEYHOLE_LOOP.len]Vec2 = undefined;
    for (KEYHOLE_LOOP, &points) |v, *p| p.* = KEYHOLE_POINTS[v];
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectError(error.InvalidInput, triangulate.triangulate(talloc.allocator(), .{ .points = &points, .starts = &.{ 0, points.len } }, &diag));
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(talloc.allocator());
    var starts: std.ArrayList(u32) = .empty;
    defer starts.deinit(talloc.allocator());
    try triangulate.splitSlits(talloc.allocator(), &KEYHOLE_LOOP, null, &order, &starts);
    var rings: [KEYHOLE_LOOP.len]Vec2 = undefined;
    for (order.items, 0..) |k, i| rings[i] = KEYHOLE_POINTS[KEYHOLE_LOOP[k]];
    try starts.append(talloc.allocator(), @intCast(order.items.len));
    const polygon: Polygon = .{ .points = rings[0..order.items.len], .starts = starts.items };
    try testing.expectApproxEqAbs(KEYHOLE_AREA, polygonArea(polygon), CLOSE);
    const triangles = try triangulate.triangulate(talloc.allocator(), polygon, &diag);
    defer talloc.allocator().free(triangles);
    var area: f64 = 0;
    for (triangles) |t| area += vec.cross2(vec.sub2(polygon.points[t[1]], polygon.points[t[0]]), vec.sub2(polygon.points[t[2]], polygon.points[t[0]])) / 2;
    try testing.expectApproxEqAbs(KEYHOLE_AREA, area, CLOSE * KEYHOLE_AREA);
}

/// The notched square (or, `as_hole`, the square with a triangular hole) of the touch
/// tests, the tip `lift` over the bottom edge's middle, turned `quarter` quarter turns and
/// mirrored when `mirrored`, each ring read backwards when mirrored so that the region
/// stays on its left; `points` and `starts` filled, the counts returned.
fn touchPolygon(lift: f64, as_hole: bool, quarter: usize, mirrored: bool, points: *[7]Vec2, starts: *[3]u32) struct { points: usize, starts: usize } {
    const t = TOUCH_SQUARE;
    const notched = [_]Vec2{ .{ 0, 0 }, .{ t, 0 }, .{ t, t }, .{ 0.6 * t, t }, .{ 0.5 * t, lift }, .{ 0.4 * t, t }, .{ 0, t } };
    const square = [_]Vec2{ .{ 0, 0 }, .{ t, 0 }, .{ t, t }, .{ 0, t } };
    const hole = [_]Vec2{ .{ 0.5 * t, lift }, .{ 0.4 * t, 0.5 * t }, .{ 0.6 * t, 0.5 * t } };
    const rings: []const []const Vec2 = if (as_hole) &.{ &square, &hole } else &.{&notched};
    var at: usize = 0;
    for (rings, 0..) |ring, r| {
        starts[r] = @intCast(at);
        for (ring, 0..) |p, k| points[at + (if (mirrored) ring.len - 1 - k else k)] = moved(p, quarter, mirrored);
        at += ring.len;
    }
    starts[rings.len] = @intCast(at);
    return .{ .points = at, .starts = rings.len + 1 };
}

test "triangulate: a point of the rings inside another of their edges, to within rounding of it, is refused, past it triangulated, in every quarter turn, mirrored or not (fuzz find cw)" {
    // The 2D chain fuzzer's find (2026-11-22, cw): a crescent between two nested arcs, the
    // outer arc's one chord passing through the inner arc's top to 2.5e-17. Exactly on the
    // chord the ring sides refuse the polygon; a few ulps to the region's side of it the
    // polygon is simple to the exact turns, and was meshed with a triangle across the
    // touch of no area in 3D. Within D27's band of an edge a point touches it, and the
    // polygon is refused so that the tessellator refines the arcs; a notch's tip and a
    // hole's corner alike
    var points: [7]Vec2 = undefined;
    var starts: [3]u32 = undefined;
    for ([_]bool{ false, true }) |as_hole| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        for (TOUCH_LIFTS_REFUSED) |lift| {
            errdefer std.debug.print("refused: lift {e}, as a hole {}, quarter turns {d}, mirrored {}\n", .{ lift, as_hole, quarter, mirrored });
            const n = touchPolygon(lift, as_hole, quarter, mirrored, &points, &starts);
            try expectRefused(points[0..n.points], starts[0..n.starts], .not_simple);
        }
        for (TOUCH_LIFTS_MESHED) |lift| {
            errdefer std.debug.print("meshed: lift {e}, as a hole {}, quarter turns {d}, mirrored {}\n", .{ lift, as_hole, quarter, mirrored });
            const n = touchPolygon(lift, as_hole, quarter, mirrored, &points, &starts);
            try expectPolygon(points[0..n.points], starts[0..n.starts]);
        }
    };
}

test "triangulateWith: points on the sides of triangles turned any way round, the sides beyond them kept paired" {
    // A point on a side splits the two triangles the side lies between. Each keeps a side
    // beyond the point, and the triangle across that side must be told its new place in
    // the split one's corners. It was not: with the side the point lies on not the first
    // of its triangle, the neighbour kept the old place, and a later point on a side
    // there read a wrong corner across: the triangle (0, 7, 0), a corner twice (found
    // writing the audit's tests, 2026-11-22). A square's centre, then a point on each
    // spoke from it, in every order of the four
    const square = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const spokes = [_]Vec2{ .{ 0.25, 0.75 }, .{ 0.75, 0.25 }, .{ 0.25, 0.25 }, .{ 0.75, 0.75 } };
    for (0..4) |first| for (0..4) |second| for (0..4) |third| for (0..4) |fourth| {
        if (first == second or first == third or first == fourth or second == third or second == fourth or third == fourth) continue;
        errdefer std.debug.print("order {d} {d} {d} {d}\n", .{ first, second, third, fourth });
        try expectInserted(&square, &.{ 0, 4 }, &.{ .{ 0.5, 0.5 }, spokes[first], spokes[second], spokes[third], spokes[fourth] }, 5);
    };
}

test "triangulateWith: a corner the least double off the origin, its flips decided exactly and ended" {
    // The audit of 2026-11-22 (kind 9, B3): the Delaunay flips end because `incircle` is
    // exact, and it was exact only for coordinates the least double is far below; a
    // corner that far off the origin squares to nothing in the lift. The square with its
    // first corner so, either side, and points inside: triangulated, Delaunay
    const hair = std.math.floatTrueMin(f64);
    for ([_]Vec2{ .{ hair, hair }, .{ -hair, hair }, .{ hair, -hair }, .{ -hair, -hair }, .{ 0, hair } }) |corner| {
        errdefer std.debug.print("corner {any}\n", .{corner});
        const square = [_]Vec2{ corner, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
        try expectInserted(&square, &.{ 0, 4 }, &.{ .{ 0.5, 0.5 }, .{ 0.25, 0.75 }, .{ 0.75, 0.25 }, .{ 0.25, 0.25 } }, 4);
    }
}

test "triangulate: a long thin strip, turned, and a plate with a hole, scaled up, are triangulated whatever their size" {
    // The audit of 2026-11-22 (kind 6, item 8): the triangles' area was held to the
    // polygon's within 1e-9 of it, or of 1 under 1, and the polygon's own sum rounds by
    // its products: a strip 1e5 long and 0.01 wide, turned 0.3, was refused as not simple
    const sides = 200;
    for ([_][2]f64{ .{ 1e4, 0.05 }, .{ 2000, 5e-4 }, .{ 1e5, 0.2 }, .{ 1e5, 0.01 }, .{ 1e6, 1 } }) |size| for ([_]f64{ 0, 0.3, 1.1 }) |turn| {
        const u = Vec2{ @cos(turn), @sin(turn) };
        const n = Vec2{ -u[1], u[0] };
        var points: [2 * sides]Vec2 = undefined;
        for (0..sides) |i| {
            const along = size[0] * @as(f64, @floatFromInt(i)) / (sides - 1);
            points[i] = vec.scale2(u, along);
            points[2 * sides - 1 - i] = vec.addScaled2(vec.scale2(u, along), n, size[1]);
        }
        errdefer std.debug.print("strip {any}, turned {d}\n", .{ size, turn });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{&diag});
        const triangles = try triangulate.triangulate(talloc.allocator(), .{ .points = &points, .starts = &.{ 0, 2 * sides } }, &diag);
        defer talloc.allocator().free(triangles);
        try testing.expectEqual(@as(usize, 2 * sides - 2), triangles.len);
    };
    for ([_]f64{ 1, 1e3, 1e5, 1e7 }) |scale| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } }) |at| {
        var holed: [8]Vec2 = undefined;
        for ([_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 }, .{ 4, 4 }, .{ 4, 6 }, .{ 6, 6 }, .{ 6, 4 } }, &holed) |p, *q| q.* = vec.add2(at, vec.scale2(p, scale));
        errdefer std.debug.print("plate scaled {e} at {any}\n", .{ scale, at });
        try expectPolygon(&holed, &.{ 0, 4, 8 });
    };
}

test "triangulate: a sliver triangle is held to its area by its turn's products, whichever corner it is turned about (find dq)" {
    // The triangles' area was held to the polygon's by 64 ulps of |orient2d| summed; a
    // turn is the difference of two products about its third corner and rounds by them,
    // and a sliver's are far greater than it: find dq's triangle, its turn's products
    // 0.39 and its area 2.9e-4, was refused as not simple by 1.3e-17. Its corners in each
    // order round, mirrored, and the family: bases from 1e-6 to 1e-2 wide, the apex over
    // the base or off along its line, moved
    try expectSliver(&SLIVER);
    for (SLIVER_BASES) |base| for (SLIVER_APEX_OFFSETS) |offset| for (SLIVER_MOVES) |at| {
        errdefer std.debug.print("base {e}, apex offset {d}, at {any}\n", .{ base, offset, at });
        const x0 = SLIVER[0][0];
        try expectSliver(&.{ vec.add2(at, .{ x0, 0 }), vec.add2(at, .{ x0 + offset, SLIVER[1][1] }), vec.add2(at, .{ x0 - base, 0 }) });
    };
}

/// `triangle` (counter-clockwise) triangulated as one triangle from each corner, and
/// mirrored in x (its order reversed).
fn expectSliver(triangle: *const [3]Vec2) !void {
    for (0..3) |first| for ([2]bool{ false, true }) |mirrored| {
        var points: [3]Vec2 = undefined;
        for (&points, 0..) |*p, k| {
            const q = triangle[(first + (if (mirrored) 3 - k else k)) % 3];
            p.* = if (mirrored) .{ -q[0], q[1] } else q;
        }
        errdefer std.debug.print("{any}, from corner {d}, mirrored {}\n", .{ triangle, first, mirrored });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{&diag});
        const triangles = try triangulate.triangulate(talloc.allocator(), .{ .points = &points, .starts = &.{ 0, 3 } }, &diag);
        defer talloc.allocator().free(triangles);
        try testing.expectEqual(@as(usize, 1), triangles.len);
    };
}

test "triangulate: the crossing check's sweeps refuse exactly what asking every pair of edges refuses, crossings and touches to the band, steep, flat and diagonal, near an edge's end, far out and in every quarter turn (the audit of 2026-12-07)" {
    talloc.begin();
    defer talloc.end();
    // Shamos–Hoey for crossings and the edges near each point for touches stand for a scan
    // over every pair (`meet` asked of each, as the grid of boxes asked every pair sharing a
    // cell): random rings on a coarse grid (many cross, touch at points or run along each
    // other) and fine (few do); and a point some bands beside an edge's inside or past its
    // end, the edge at every angle and moved far, each turned a quarter three times
    var prng = std.Random.DefaultPrng.init(20261207);
    const random = prng.random();
    var points: [CHECK_POINTS_MOST]Vec2 = undefined;
    var refused: [2]usize = .{ 0, 0 };
    for (0..CHECK_RANDOM_RINGS) |round| {
        const n = 3 + random.uintLessThan(usize, CHECK_POINTS_MOST - 3);
        for (points[0..n]) |*p| {
            p.* = if (round % 2 == 0)
                .{ @floatFromInt(random.uintLessThan(u32, 6)), @floatFromInt(random.uintLessThan(u32, 6)) }
            else
                .{ random.float(f64) * 10, random.float(f64) * 10 };
        }
        // Two rings when there are points enough for both
        const split = if (n >= 6 and round % 3 == 0) n / 2 else n;
        const two = [_]u32{ 0, @intCast(split), @intCast(n) };
        const one = [_]u32{ 0, @intCast(n) };
        const starts: []const u32 = if (split < n) &two else &one;
        if (!validRings(points[0..n], starts)) continue;
        refused[@intFromBool(try expectCheckAsScan(.{ .points = points[0..n], .starts = starts }))] += 1;
    }
    for (CHECK_ANGLES) |angle| for (CHECK_LIFTS) |lift| for (CHECK_ALONG) |along| for (CHECK_OFFSETS) |offset| {
        var touching: [TOUCHING_POINTS]Vec2 = undefined;
        touchingRings(&touching, angle, lift, along, offset);
        const starts = [_]u32{ 0, 4, TOUCHING_POINTS };
        refused[@intFromBool(try expectCheckAsScan(.{ .points = &touching, .starts = &starts }))] += 1;
        for (0..3) |_| {
            for (&touching) |*p| p.* = .{ -p[1], p[0] };
            refused[@intFromBool(try expectCheckAsScan(.{ .points = &touching, .starts = &starts }))] += 1;
        }
    };
    // At an end of a diagonal edge, a point a hair either side of the band along it and
    // across it: the band's edge where a sweep's height alone may not hold the edge
    for ([_]f64{ std.math.pi / 4.0, 3 * std.math.pi / 4.0 }) |angle| for (0..CHECK_END_STEPS) |i| for (0..CHECK_END_STEPS) |j| {
        const step = 2.0 / @as(f64, @floatFromInt(CHECK_END_STEPS));
        const along: [2]f64 = .{ 4, -@as(f64, @floatFromInt(i)) * step };
        const lift = @as(f64, @floatFromInt(j)) * step;
        var touching: [TOUCHING_POINTS]Vec2 = undefined;
        touchingRings(&touching, angle, lift, along, .{ 0, 0 });
        const starts = [_]u32{ 0, 4, TOUCHING_POINTS };
        refused[@intFromBool(try expectCheckAsScan(.{ .points = &touching, .starts = &starts }))] += 1;
    };
    // Both verdicts were met, many times each
    try testing.expect(refused[0] > 100 and refused[1] > 100);
}

/// Rings the check takes: three points or more each, no point twice in a row.
fn validRings(points: []const Vec2, starts: []const u32) bool {
    for (starts[0 .. starts.len - 1], starts[1..]) |a, b| {
        if (b < a + 3) return false;
        for (a..b) |i| {
            const j = if (i + 1 == b) a else i + 1;
            if (points[i][0] == points[j][0] and points[i][1] == points[j][1]) return false;
        }
    }
    return true;
}

/// Whether the sweeps find a pair of `polygon`'s edges that cross or touch, having
/// checked that they do exactly when the scan over every pair finds one.
fn expectCheckAsScan(polygon: Polygon) !bool {
    const swept = try triangulate.crossingPair(talloc.allocator(), polygon, true);
    const scanned = try triangulate.crossingPair(talloc.allocator(), polygon, false);
    if ((swept == null) != (scanned == null)) {
        std.debug.print("the sweeps found {any} where the scan found {any}: {any} {any}\n", .{ swept, scanned, polygon.points, polygon.starts });
        return error.TestUnexpectedResult;
    }
    return swept != null;
}

/// A rectangle 8 by 6 whose bottom edge runs at `angle` about `offset`, and a triangle in
/// it whose tip stands `lift` bands off that edge's line (D27's at the rectangle's
/// coordinates), `along` from its middle (units, then bands further).
fn touchingRings(out: *[TOUCHING_POINTS]Vec2, angle: f64, lift: f64, along: [2]f64, offset: Vec2) void {
    const c = @cos(angle);
    const s = @sin(angle);
    const corners = [4]Vec2{ .{ -4, 0 }, .{ 4, 0 }, .{ 4, 6 }, .{ -4, 6 } };
    for (corners, out[0..4]) |k, *p| p.* = .{ offset[0] + c * k[0] - s * k[1], offset[1] + s * k[0] + c * k[1] };
    var size: f64 = 0;
    for (out[0..4]) |p| size = @max(size, @abs(p[0]), @abs(p[1]));
    const band = canonical.Comparison.distance(0, 0, size).band;
    const tip: Vec2 = .{ along[0] + along[1] * band, lift * band };
    const triangle = [3]Vec2{ tip, .{ tip[0] + 1, tip[1] + 2 }, .{ tip[0] - 1, tip[1] + 2 } };
    for (triangle, out[4..]) |k, *p| p.* = .{ offset[0] + c * k[0] - s * k[1], offset[1] + s * k[0] + c * k[1] };
}

/// Whether `ring` is triangulated (`expectPolygon`) or refused not simple, alike in every
/// quarter turn, mirrored or not, stored from each of its points: true when triangulated.
fn expectAlikeFromEveryPoint(ring: []const Vec2) !bool {
    var buf: [KB_FACE.len]Vec2 = undefined;
    const points = buf[0..ring.len];
    const starts = [_]u32{ 0, @intCast(ring.len) };
    var made: ?bool = null;
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (0..ring.len) |first| {
        // A mirror turns the ring clockwise: it is read backwards, the region kept on its left
        for (ring, 0..) |p, k| {
            const at = (k + ring.len - first) % ring.len;
            points[if (mirrored) ring.len - 1 - at else at] = moved(p, quarter, mirrored);
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const this = if (triangulate.triangulate(talloc.allocator(), .{ .points = points, .starts = &starts }, &diag)) |triangles| blk: {
            defer talloc.allocator().free(triangles);
            try expectTriangulation(.{ .points = points, .starts = &starts }, triangles);
            break :blk true;
        } else |err| blk: {
            try testing.expectEqual(error.InvalidInput, err);
            try testing.expectEqual(.not_simple, diag.first().?.code);
            break :blk false;
        };
        errdefer std.debug.print("quarter turns {d}, mirrored {}, stored from point {d}: triangulated {}, before {?}\n", .{ quarter, mirrored, first, this, made });
        if (made) |before| try testing.expectEqual(before, this);
        made = this;
    };
    return made.?;
}

/// A rectangle with a notch whose right side runs up from its corner (2.5, -0.25) to a tip
/// `tip_off` right of (2.5, 0) and back down to `past` below the corner, then on down the
/// rectangle's side.
fn foldRing(past: f64, tip_off: f64) [FOLD_POINTS]Vec2 {
    return .{ .{ 0, 0 }, .{ 0.5, 0 }, .{ 0.5, -0.25 }, .{ 2.5, -0.25 }, .{ 2.5 + tip_off, 0 }, .{ 2.5, -0.25 - past }, .{ 2.5, -0.5 }, .{ 3.5, -0.5 }, .{ 3.5, 1.25 }, .{ 0, 1.25 } };
}

test "triangulate: a ring turning back on itself along one line, its far end within rounding of a point it passed, is refused from whichever point it is stored, in every quarter turn, mirrored or not (find kb)" {
    // The locus_solids session on aef0aa4f (kb): a union's face along a step 3e-5 high, the
    // step's two edges one line in the face's plane, one's far end 3e-14 inside the other,
    // within D27's band of its end (`insideTo`: the ring through one point twice, which
    // `reweave` never sees twice). A turn was never asked, and the sweep partitioned the
    // fold by where the ring was stored: 34 triangles for 15 stored from the tip, made
    // stored from any other point; the overlap rules refused the union in place and made
    // it mirrored, its loop stored from another coedge. Two passages along one segment, a
    // fold is refused exactly, as a bridge's are (find cp)
    talloc.begin();
    defer talloc.end();
    try testing.expect(!try expectAlikeFromEveryPoint(&KB_FACE));
}

test "triangulate: a notch's side up to a tip and back down past its corner, at it, within rounding of it either way, past it and short, refused from every point; the tip moved off the line, a wedge, decided alike (find kb's family)" {
    talloc.begin();
    defer talloc.end();
    for (FOLD_PASTS) |past| {
        errdefer std.debug.print("folded {e} past the corner\n", .{past});
        const ring = foldRing(past, 0);
        try testing.expect(!try expectAlikeFromEveryPoint(&ring));
    }
    // Off the line, the ring is simple or touches by the exact turns and D27's band: a
    // wedge whose far end lies well past the corner made, far down within the band of the
    // corner refused (a point within the band of an edge), whatever the first point
    for (FOLD_TIP_OFFSETS) |off| for ([_]f64{ 1e-3, 3e-14 }) |past| {
        errdefer std.debug.print("the tip {e} off the line, {e} past the corner\n", .{ off, past });
        const ring = foldRing(past, off);
        const made = try expectAlikeFromEveryPoint(&ring);
        // A corner within the band of the wedge's far side is a touch
        const touches = past == 1e-3 and off <= 1e-12;
        try testing.expectEqual(!touches, made);
    };
}

/// How a square's holes are stored (`holesFace`).
const HolesStored = struct {
    /// The point each hole is stored from, and whether the outer ring comes last and the
    /// holes backwards.
    first: usize = 0,
    backwards: bool = false,
    quarter: usize = 0,
    mirrored: bool = false,
    /// One hole more inside the first, its size to the holes': a hole twice (1), or one in it.
    inside_first: ?f64 = null,
};

/// The square with `side` by `side` holes of `sides` sides, its rings appended to `points` and
/// `starts`.
fn holesFace(side: usize, sides: usize, stored: HolesStored, points: *std.ArrayList(Vec2), starts: *std.ArrayList(u32)) !void {
    const allocator = talloc.allocator();
    const holes = side * side + @intFromBool(stored.inside_first != null);
    const w: f64 = @floatFromInt(side);
    const outer = [_]Vec2{ .{ -1, -1 }, .{ w, -1 }, .{ w, w }, .{ -1, w } };
    try starts.append(allocator, 0);
    for (0..holes + 1) |i| {
        const ring = if (stored.backwards) holes - i else i;
        const n = if (ring == 0) outer.len else sides;
        const hole = if (ring > side * side) 1 else ring;
        const size = if (ring > side * side) stored.inside_first.? * HOLES_RADIUS else HOLES_RADIUS;
        for (0..n) |k| {
            const at = (stored.first + (if (stored.mirrored) n - k else k)) % n;
            var p: Vec2 = if (ring == 0) outer[at] else p: {
                const t = -2 * std.math.pi * @as(f64, @floatFromInt(at)) / @as(f64, @floatFromInt(sides));
                break :p .{ @as(f64, @floatFromInt((hole - 1) / side)) + size * @cos(t), @as(f64, @floatFromInt((hole - 1) % side)) + size * @sin(t) };
            };
            if (stored.mirrored) p[0] = -p[0];
            for (0..stored.quarter) |_| {
                const q = p;
                p = .{ -q[1], q[0] };
            }
            try points.append(allocator, p);
        }
        try starts.append(allocator, @intCast(points.items.len));
    }
}

test "triangulate: a square with hundreds of holes is triangulated whatever each ring's first point, the holes' order, a quarter turn or a mirror, and refused with a hole twice or a hole in a hole (find oc)" {
    // The areas were held to each other by 64 ulps of their products' size and summed in
    // order, which rounds with the number of triangles: 332.99999999996993 against
    // 333.0000000000073 at 20 by 20 holes, and the union of a plate with these was refused,
    // its export too. At 16 by 16 the answer hung on where the holes were stored from
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for (HOLES_FACES) |face| for ([_]HolesStored{ .{}, .{ .first = 5, .backwards = true }, .{ .quarter = 1 }, .{ .first = 2, .mirrored = true }, .{ .inside_first = 1 }, .{ .inside_first = 0.5, .backwards = true } }) |stored| {
        errdefer std.debug.print("{any}, {any}\n", .{ face, stored });
        var points: std.ArrayList(Vec2) = .empty;
        defer points.deinit(allocator);
        var starts: std.ArrayList(u32) = .empty;
        defer starts.deinit(allocator);
        try holesFace(face.side, face.sides, stored, &points, &starts);
        if (stored.inside_first != null) {
            try expectRefused(points.items, starts.items, .not_simple);
            continue;
        }
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{&diag});
        const triangles = try triangulate.triangulate(allocator, .{ .points = points.items, .starts = starts.items }, &diag);
        defer allocator.free(triangles);
        try testing.expectEqual(points.items.len + 2 * face.side * face.side - 2, triangles.len);
    };
}
