//! The hull's own refusals and its one repair (construct/hull.zig): a point the hull passed
//! by at the zone of a face to rounding (`Quickhull.passedAtBand`), a point of the hull on
//! the line of its neighbours to rounding (`straightThrough`), and a point on a straight
//! run of the boundary dropped from both its faces. The two other refusals, "a face of the
//! hull touching itself" (`singular_vertex`) and a cycle that does not close or keeps fewer
//! than three points (`loop_not_closed`), are guards no input was found to reach: a face's
//! triangles meet a point in one fan on a convex hull, and a point dropped from a face is
//! one of two sides along a line both its faces hold, so a face keeps its corners. A point
//! within the zone of the hull of the others is a corner only as one of the initial
//! tetrahedron's (quickhull keeps those whatever their height), which is how the tests
//! below put a point on an edge.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const check = @import("../topology/check.zig");
const mass = @import("../measure/mass.zig");
const hull = @import("hull.zig");
const talloc = @import("../test_alloc.zig");
const moves = @import("../test_moves.zig");
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// The box whose corners the tests take: [0, BOX]³.
const BOX = 10.0;
const FAR: Vec3 = .{ 3e5, -3e5, 3e5 };
/// The moves of the point-on-an-edge tests: in place, turned about x (twice), mirrored in
/// x, y and z, far out, and far out turned and mirrored. The turns are about x, and a mirror
/// in x makes the least x the most, so the point listed first stays alone at the least or
/// the most x: one of the initial tetrahedron's, a corner of the hull whatever its height.
const EDGE_MOVES = [_]Affine{
    Affine.identity,
    Affine.rotate(vec.X3, 0.3),
    Affine.rotate(vec.X3, std.math.pi / 2.0),
    Affine.mirror(vec.X3),
    Affine.mirror(vec.Y3),
    Affine.mirror(vec.Z3),
    Affine.translate(FAR),
    Affine.translate(FAR).compose(&Affine.rotate(vec.X3, 0.3).compose(&Affine.mirror(vec.Y3))),
};
/// The moves of the point-over-a-face test: the shared list (`test_moves.AFFINES`) and a
/// turn of 0.7 about (1, 2, 3). Turned a quarter about z, and far out turned and mirrored,
/// the first tetrahedron's corners are every other corner of the box, and the point was
/// measured against its face along the top's diagonal alone, within the zone: passed by,
/// the box made, where elsewhere it was refused (the audit of 2026-12-06, batch 8a).
const FACE_MOVES = moves.AFFINES ++ [_]Affine{Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7)};
/// Where the point over the top's middle is, in bands under the zone: half a band under
/// and half over (the zone to rounding either side, refused), three under (clear, passed
/// by). Half a band over, quickhull took it for a corner, a ninth vertex, made (batch 8a).
const FACE_BANDS = [_]f64{ 0.5, -0.5, 3 };
/// How far a point off the middle of the box's bottom edge along x, out along the bisector
/// of its two faces, lies from the edge's line, in zones: within the zone (dropped), and
/// the zone (to rounding, refused).
const EDGE_WITHIN = 0.5;
/// The labels of the hull's two `at_tolerance` refusals (hull.zig).
const ON_LINE_LABEL = "a point of the hull on the line of its neighbours or not, the tolerance to rounding";
const OVER_FACE_LABEL = "a point within the zone of a face of the hull or outside it, the zone to rounding";

/// The box's corners after `extra`, every point moved by `move`.
fn boxAnd(extra: Vec3, move: *const Affine) [9]Vec3 {
    var pts: [9]Vec3 = undefined;
    pts[0] = move.point(extra);
    var n: usize = 1;
    for ([_]f64{ 0, BOX }) |x| for ([_]f64{ 0, BOX }) |y| for ([_]f64{ 0, BOX }) |z| {
        pts[n] = move.point(.{ x, y, z });
        n += 1;
    };
    return pts;
}

/// The point off the middle of the box's bottom edge along y (x = z = 0), `zones` zones
/// out from its line along the bisector of the faces x = 0 and z = 0.
fn offEdge(zones: f64) Vec3 {
    const out = zones * tol.zone / @sqrt(2.0);
    return .{ -out, BOX / 2, -out };
}

/// The hull of `pts` made: valid, the box's eight corners, twelve edges and six faces, its
/// volume to the zone over its area (a face's plane may be the record of a triangle through
/// a point the hull passed by or dropped, within the zone of the box's).
fn expectBox(pts: []const Vec3) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = try hull.hull(talloc.allocator(), tol, pts, &diag);
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    const c = made.counts();
    try testing.expectEqual(@as(usize, 8), c.vertices);
    try testing.expectEqual(@as(usize, 12), c.edges);
    try testing.expectEqual(@as(usize, 6), c.faces);
    try testing.expectApproxEqAbs(BOX * BOX * BOX, (try mass.mass(&made, .{}, &diag)).volume, tol.zone * 6 * BOX * BOX);
}

/// The hull of `pts` refused `at_tolerance` with `label`.
fn expectAtTolerance(pts: []const Vec3, label: []const u8) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    if (hull.hull(talloc.allocator(), tol, pts, &diag)) |made| {
        var body = made;
        body.deinit();
        std.debug.print("made, not refused\n", .{});
        return error.TestExpectedError;
    } else |err| try testing.expectEqual(error.Degenerate, err);
    const finding = diag.first().?;
    try testing.expectEqual(.at_tolerance, finding.code);
    try testing.expectEqualStrings(label, finding.label);
}

test "hull: a corner of the hull on a straight run of its boundary, within the tolerance of its neighbours' line, is dropped from both its faces, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (EDGE_MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d}\n", .{m});
        try expectBox(&boxAnd(offEdge(EDGE_WITHIN), &move));
    }
}

test "hull: a corner of the hull the tolerance from its neighbours' line to rounding is refused at_tolerance, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (EDGE_MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d}\n", .{m});
        try expectAtTolerance(&boxAnd(offEdge(1), &move), ON_LINE_LABEL);
    }
}

test "hull: a point at the zone over a face to rounding, under it or over it, is refused at_tolerance, and clear of the band under it passed by, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    for (FACE_MOVES, 0..) |move, m| {
        // The band where the point is
        const top = move.point(.{ BOX / 2, BOX / 2, BOX });
        const band = canonical.Comparison.distance(0, tol.zone, canonical.magnitude(&.{top})).band;
        for (FACE_BANDS) |bands| {
            errdefer std.debug.print("move {d}, {d} bands under the zone\n", .{ m, bands });
            const pts = boxAnd(.{ BOX / 2, BOX / 2, BOX + tol.zone - bands * band }, &move);
            if (bands < 1) try expectAtTolerance(&pts, OVER_FACE_LABEL) else try expectBox(&pts);
        }
    }
}
