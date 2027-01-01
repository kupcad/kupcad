//! One negative fixture per rule of the checker: a valid body, broken in one way, and the
//! rule that must name it first.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const types = @import("types.zig");
const Body = @import("body.zig").Body;
const euler = @import("euler.zig");
const check = @import("check.zig");
const cover = @import("cover.zig");
const traverse_mod = @import("traverse.zig");
const body_json = @import("../io/body_json.zig");
const malformed = @import("../fixtures/malformed.zig");
const Affine = @import("../math/mat.zig").Affine;
const test_moves = @import("../test_moves.zig");
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// Find gs's sliver (the locus_solids session on 6e619eb1), in its face's plane, its
/// corners from (2, 2): `GS_A`, where the hull's corner met the edge kept on its own line,
/// `GS_B`, the edge's end, and `GS_C`; the side from `GS_A` to `GS_B` on a line through
/// `GS_B` along `GS_AB`, 1.18e-5 off `GS_A` in the plane, moved by each of
/// `GS_AB_SHIFTS` across itself (8.8e-6 to 1.8e-5 off `GS_A`), the side from `GS_B` to
/// `GS_C` on the line `GS_BC_U` across, 1.87e-5 off both, and the third side through its
/// corners. A strip 9.5e-6 wide by its corners; by its curves, the first side crossing
/// the third, it measures 1.3e-10 to -4.1e-10 (the find's -5.1e-11) against a limit of
/// 8.1e-10.
const GS_A = Vec3{ -2e-5, 1e-5, 0 };
const GS_B = Vec3{ 4.86600946172e-5, 1.1343938002e-6, 0 };
const GS_C = Vec3{ 4.86598849747e-5, 2.36037873025e-5, 0 };
const GS_AB = Vec3{ 0.955336489125606, -0.29552020666133955, 0 };
const GS_BC_U: f64 = 3e-5;
const GS_AB_SHIFTS = [_]f64{ 0, -3e-6, 3e-6, 6e-6 };
/// How far off unit an axis is made in the orthonormal rule's test: past the 64 ulps of
/// `geometry.orthonormal` a hundredfold.
const ORTHONORMAL_OFF: f64 = 1e-12;
/// How far along x and along y the malformed corpus's `vertices_too_close` puts its second
/// vertex from the corner at the origin: 1e-6 from it.
const TOO_CLOSE_STEP: f64 = 1e-6 / std.math.sqrt2;
/// Where a second vertex is put beside a square's corner `VERTEX_FAR` from the origin
/// (`besideCorner`), in bands past the zone at that size.
const VERTEX_FAR: f64 = 1e5;
const VERTEX_SHARES = [_]f64{ -3, -0.8, 0, 0.8, 3 };
/// The radius a pole's point circle is given in the malformed corpus's
/// `degenerate_edge_not_point`: its edges' ends within `xsect` (2e-5) of the pole, twice it
/// apart.
const DEGENERATE_SPREAD: f64 = 1.5e-5;
/// The tetrahedron under the sliver: its apex this far below the sliver's corners'
/// middle, so its sides are long and no slivers (`gsSliver`).
const GS_APEX_DEPTH: f64 = 1;
/// The zone the tetrahedron is built at, the sliver a face there, before it is checked
/// at the tests' (`gsSliver`).
const GS_BUILD_ZONE: f64 = 1e-6;
/// Where the sliver is moved far out (`gsSliver`).
const GS_FAR = Vec3{ 3e5, -3e5, 3e5 };
/// The sheet the hole tests reshape (`holedSheet`): a square, built with a triangular
/// hole, both reshaped after.
const HOLED_OUTER = [_]vec.Vec2{ .{ -4, -4 }, .{ 4, -4 }, .{ 4, 4 }, .{ -4, 4 } };
const HOLED_HOLE = [_]vec.Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 0, 1 } };
/// Find kv's hole (the locus_solids session on 5b18f1fc), from its first corner: a
/// triangle 1.18e-5, 4.6e-5 and 4.8e-5 on its sides, area 2.7e-10 by its corners against
/// a limit of 5.3e-10; its first side's line moved `KV_SIDE_SHIFT` across itself (to the
/// loop's right, into the hole), within the zone of its corners: by its curves the hole
/// measures +1.6e-10, by its corners -2.7e-10 (the find's +4.4e-11 and -2.7e-10).
const KV_HOLE = [_]vec.Vec2{ .{ 0, 0 }, .{ 1.1316e-5, 3.227e-6 }, .{ 0, 4.7805e-5 } };
const KV_SIDE_SHIFT: f64 = -9e-6;
/// The review's needle: a hole of sides 1 and longer, its tip 1e-7 off the first side's
/// line (area 5e-8 against a limit of 2e-5).
const NEEDLE_HOLE = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 1e-7 } };
/// A strip narrower than the zone (6e-6 wide, area 1.2e-5 against a limit of 2e-5) and a
/// hole in it within its own limit.
const STRIP_OUTER = [_]vec.Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 6e-6 }, .{ 0, 6e-6 } };
const STRIP_HOLE = [_]vec.Vec2{ .{ 0.5, 1e-6 }, .{ 1.5, 1e-6 }, .{ 1, 5e-6 } };
/// A hole past its limit (area 1 against a limit of 3.2e-5).
const WIDE_HOLE = [_]vec.Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 0, 0 } };
/// The turns the tests of a face the zone wide put it in, a golden angle apart, and how far
/// from the origin, in the scale's units.
const TIE_TURNS = 12;
const TIE_STEP: f64 = 2.399963;
const TIE_FAR = [_]f64{ 0, 1, 1e3 };
/// The widths those faces are drawn at, in zones, and what each is: a millionth either side
/// is clear of the band within a unit of the origin.
const TIE_WIDTHS = [_]struct { zones: f64, code: ?check.Rule }{
    .{ .zones = 1 - 1e-6, .code = .sliver_face },
    .{ .zones = 1, .code = .at_tolerance },
    .{ .zones = 1 + std.math.floatEps(f64), .code = .at_tolerance },
    .{ .zones = 1 + 1e-6, .code = null },
};
/// A hole as find kv's, half a zone wide by its corners, and its first side's shifts between
/// which it passes, as wide the other way by its curves, the zone.
const TIE_HOLE = [_]vec.Vec2{ .{ 1, 0 }, .{ 0, 0 }, .{ 0.5, 1e-5 } };
const TIE_HOLE_MIRRORED = [_]vec.Vec2{ .{ 1, 0 }, .{ 0, 0 }, .{ 0.5, -1e-5 } };
const TIE_SHIFTS = [2]f64{ -1.4e-5, -1.6e-5 };
/// A step from the last shift passed back inside the tie's band, 64 ulps at a size of some units.
const TIE_INWARD: f64 = 2e-14;
/// A hole whose corners lie on one line to rounding (area 5e-15 by them, within its
/// rounding), wound backwards by them; its first side's line moved `FLAT_SIDE_SHIFT`
/// across itself, so that by its curves it measures backwards past rounding, within its
/// limit.
const FLAT_HOLE = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 1e-14 } };
const FLAT_SIDE_SHIFT: f64 = -1e-6;
/// A lens hole (`lensSheet`): the chord from (-1, 0) to (1, 0) and an arc over it, built
/// `LENS_BUILT_SAGITTA` high, then made `LENS_SAGITTA` high (area 8e-6 against a limit of
/// 2e-5, within it).
const LENS_BUILT_SAGITTA: f64 = 0.5;
const LENS_SAGITTA: f64 = 6e-6;

pub const MALFORMED = [_]Malformed{
    // What the reader refuses
    .{ .name = "point_index_past_table", .what = "a vertex naming point 99 of a table of four", .breaks = pointPastTable, .rule = .index_out_of_range, .refused = true },
    .{ .name = "version_unknown", .what = "a body in a format version the reader does not know", .edit = .{ "\"version\": 1", "\"version\": 99" }, .refused = true },
    .{ .name = "curve_kind_unknown", .what = "an edge on a curve of a kind no table holds", .edit = .{ "\"kind\": \"line\"", "\"kind\": \"helix\"" }, .refused = true },
    .{ .name = "tag_parent_itself", .what = "a tag row split from itself: every walk up the table round for ever", .edit = .{ "\"tags\": []", "\"tags\": [{ \"op\": 1, \"source\": \"split\", \"a\": 1, \"b\": 0 }]" }, .refused = true },
    .{ .name = "tag_parent_past_table", .what = "a tag row merged from row 7 of a table of one", .edit = .{ "\"tags\": []", "\"tags\": [{ \"op\": 1, \"source\": \"merged\", \"a\": 7, \"b\": 1 }]" }, .refused = true },
    .{ .name = "point_not_finite", .what = "a vertex's point not a number", .breaks = pointNotFinite, .level = .geometric, .rule = .not_finite, .refused = true },
    .{ .name = "computed_at_negative", .what = "a vertex computed at a size below none", .breaks = computedBelowNone, .level = .geometric, .rule = .not_positive, .refused = true },
    .{ .name = "not_orthonormal", .what = "a face's plane with no normal: every point on it, the body of no volume", .breaks = planeNoNormal, .level = .geometric, .rule = .not_orthonormal, .refused = true },
    // Structural
    .{ .name = "next_prev_not_reciprocal", .what = "a coedge whose next's prev is another", .breaks = nextPrevNotReciprocal, .rule = .next_prev_not_reciprocal },
    .{ .name = "partner_not_reciprocal", .what = "a coedge whose partner is not its own", .breaks = partnerNotReciprocal, .rule = .partner_not_reciprocal },
    .{ .name = "partner_same_sense", .what = "partners running their edge the same way", .breaks = partnerSameSense, .rule = .partner_same_sense },
    .{ .name = "loop_not_connected", .what = "an edge's vertices swapped: its loops do not connect", .breaks = loopNotConnected, .rule = .loop_not_connected },
    .{ .name = "loop_not_closed", .what = "a loop whose second coedge is its own next and prev", .breaks = loopNotClosed, .rule = .loop_not_closed },
    .{ .name = "loop_empty", .what = "a loop with neither coedges nor a vertex", .breaks = loopEmpty, .rule = .loop_empty },
    .{ .name = "coedge_loop_disagrees", .what = "a coedge naming another loop than the one it runs in", .breaks = coedgeLoopDisagrees, .rule = .coedge_loop_disagrees },
    .{ .name = "edge_three_coedges", .what = "an edge a third coedge names (its partner then on another edge)", .breaks = edgeThreeCoedges, .rule = .partner_not_reciprocal },
    .{ .name = "degenerate_edge_vertices", .what = "an edge flagged degenerate between two vertices", .breaks = degenerateEdgeVertices, .rule = .degenerate_edge_vertices },
    .{ .name = "edge_range_reversed", .what = "an edge's range the wrong way round", .breaks = edgeRangeReversed, .rule = .edge_range_reversed },
    .{ .name = "vertex_coedge_not_leaving", .what = "a vertex naming a coedge that arrives at it", .breaks = vertexCoedgeNotLeaving, .rule = .vertex_coedge_not_leaving },
    .{ .name = "vertex_coedge_missing", .what = "a vertex its edges use naming no coedge", .breaks = vertexCoedgeMissing, .rule = .vertex_coedge_missing },
    .{ .name = "shell_list_not_closed", .what = "the body's one shell next after itself: its list of shells never ends", .breaks = shellListNotClosed, .rule = .shell_list_not_closed },
    .{ .name = "shell_kind_disagrees", .what = "a solid's shell, one face taken away, marked a sheet's: the body bounds no volume", .breaks = openShellAsSheet, .rule = .shell_kind_disagrees },
    .{ .name = "face_shell_disagrees", .what = "a face naming a shell whose list it is not in", .breaks = faceShellDisagrees, .rule = .face_shell_disagrees },
    .{ .name = "loop_face_disagrees", .what = "a loop naming another face than the one it bounds", .breaks = loopFaceDisagrees, .rule = .loop_face_disagrees },
    .{ .name = "face_without_loop", .what = "a face with no loop", .breaks = faceWithoutLoop, .rule = .face_without_loop },
    .{ .name = "face_shell_count", .what = "a face in no shell's list", .breaks = faceShellCount, .rule = .face_shell_count },
    .{ .name = "unreached", .what = "two edges on an edge's line, their coedges a cycle of their own naming its loop, which never reaches them", .breaks = danglingCycle, .rule = .unreached },
    .{ .name = "euler_poincare", .what = "an extra face of one vertex loop: V − E + F − (L − F) − 2(S − G) off", .breaks = eulerPoincare, .rule = .euler_poincare },
    // Orientation and geometric
    .{ .name = "open_edge_in_closed_shell", .what = "an edge with one coedge in a closed shell", .breaks = openEdgeInClosedShell, .level = .geometric, .rule = .open_edge_in_closed_shell },
    .{ .name = "vertex_off_curve", .what = "a vertex moved a tenth off its edges' lines", .breaks = vertexOffCurve, .level = .geometric, .rule = .vertex_off_curve },
    .{ .name = "degenerate_edge_not_point", .what = "a sphere's south pole a circle of radius 1.5e-5: its edges' ends within reach of the pole, 3e-5 apart", .base = .sphere, .breaks = degenerateEdgeNotPoint, .level = .geometric, .rule = .degenerate_edge_not_point },
    .{ .name = "edge_too_short", .what = "a unit tetrahedron under a zone of 0.6: its edges shorter than twice it", .breaks = edgeTooShort, .level = .geometric, .rule = .edge_too_short },
    .{ .name = "too_large_for_zone", .what = "a unit tetrahedron under a zone of 1e-13, below its coordinates' spacing", .breaks = tooLargeForZone, .level = .geometric, .rule = .too_large_for_tolerance },
    .{ .name = "too_large_far_out", .what = "the tetrahedron moved a thousand kilometres out at a zone of 1e-5", .breaks = tooLargeFarOut, .level = .geometric, .rule = .too_large_for_tolerance },
    .{ .name = "gap_too_large", .what = "a vertex's gap a hundred times the zone", .breaks = gapTooLarge, .level = .geometric, .rule = .gap_too_large },
    .{ .name = "gap_order", .what = "an edge's gap half the zone, its start vertex's as large and its end vertex's none", .breaks = gapOrder, .level = .geometric, .rule = .gap_order },
    .{ .name = "seam_not_flagged", .what = "a cylinder's seam edge not flagged one", .base = .cylinder, .breaks = seamNotFlagged, .level = .geometric, .rule = .seam_flag },
    .{ .name = "crease_flagged_seam", .what = "an edge between two planes flagged a seam: the length rule and the nearest features would leave it out", .breaks = creaseFlaggedSeam, .level = .geometric, .rule = .seam_flag },
    .{ .name = "seam_a_crease", .what = "a cylinder's seam edge flagged one, but a crease", .base = .cylinder, .breaks = seamACrease, .level = .geometric, .rule = .seam_flag },
    .{ .name = "edge_off_surface", .what = "a face's plane moved a hundredth off its edges", .breaks = edgeOffSurface, .level = .geometric, .rule = .edge_off_surface },
    .{ .name = "pcurve_off_edge", .what = "a cylinder's bottom circle's pcurve moved a tenth up its side", .base = .cylinder, .breaks = pcurveOffEdge, .level = .geometric, .rule = .pcurve_off_edge },
    .{ .name = "loop_winding", .what = "a face flipped alone: its loop runs the wrong way for its sense", .breaks = loopWinding, .level = .geometric, .rule = .loop_winding },
    .{ .name = "shell_inside_out", .what = "the whole shell turned inside out: every local rule holds, its volume is negative", .breaks = shellInsideOut, .level = .geometric, .rule = .shell_inside_out },
    .{ .name = "vertices_too_close", .what = "a second vertex 1e-6 from the first, a lone vertex loop in the face beside it", .breaks = verticesTooClose, .level = .geometric, .rule = .vertices_too_close },
    // Global
    .{ .name = "hole_outside_outer", .what = "a plate's hole moved out of its outer loop, its points and lines together", .base = .plate, .breaks = holeOutsideOuter, .level = .global, .rule = .hole_outside_outer },
};

/// A tetrahedron: the smallest closed solid, by Euler operators.
pub fn tetrahedron(allocator: std.mem.Allocator) !Body {
    var b = Body.init(allocator, tol);
    errdefer b.deinit();
    const pts = [4]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    var p: [4]geometry.PointIndex = undefined;
    for (pts, 0..) |q, i| p[i] = try b.geometry.addPoint(allocator, q);
    // Planes: bottom (z = 0, normal −z), front (y = 0), left (x = 0) and the slant
    const bottom = try b.geometry.addPlane(allocator, .{ .frame = geometry.Frame.init(pts[0], vec.Y3, vec.neg(vec.Z3)) });
    const front = try b.geometry.addPlane(allocator, .{ .frame = geometry.Frame.init(pts[0], vec.X3, vec.neg(vec.Y3)) });
    const left = try b.geometry.addPlane(allocator, .{ .frame = geometry.Frame.init(pts[0], vec.neg(vec.Y3), vec.neg(vec.X3)) });
    const slant_n = vec.normalized(.{ 1, 1, 1 }).?;
    const slant = try b.geometry.addPlane(allocator, .{ .frame = geometry.Frame.fromAxis(pts[1], slant_n) });
    const line = struct {
        fn make(body: *Body, a: Vec3, c: Vec3) !euler.EdgeGeometry {
            const ref = try body.geometry.addLine(body.allocator, curves.Line.through(a, c).?);
            return .{ .curve = ref, .t0 = 0, .t1 = vec.distance(a, c) };
        }
    }.make;
    const start = try euler.mvfs(&b, p[0], bottom, true, .outer);
    const s1 = try euler.mevSpur(&b, start.loop, .none, start.vertex, p[1], try line(&b, pts[0], pts[1]));
    const s2 = try euler.mevSpur(&b, start.loop, s1.out, s1.vertex, p[2], try line(&b, pts[1], pts[2]));
    // Close the bottom triangle 0 1 2 with the edge 0 → 2; the lamina's other face, on
    // the front's plane, takes the loop 2 1 0 (back to 2)
    const m = try euler.mef(&b, s1.out, s2.back, try line(&b, pts[0], pts[2]), front, true);
    // The apex: a spur from vertex 0 in that loop, after the coedge ending at 0 (1 → 0)
    const apex = try euler.mevSpur(&b, m.loop, s1.back, start.vertex, p[3], try line(&b, pts[0], pts[3]));
    // The edge 1 → 3: the old face keeps 1 0 3 (the front), the new face takes the rest
    // (3 0 2 1), on the left's plane
    const rest = try euler.mef(&b, s1.back, apex.back, try line(&b, pts[1], pts[3]), left, true);
    // The edge 3 → 2: the rest keeps 3 0 2 (the left), the new face takes 2 1 3 (the slant)
    _ = try euler.mef(&b, startingIn(&b, rest.loop, apex.vertex), startingIn(&b, rest.loop, s2.vertex), try line(&b, pts[3], pts[2]), slant, true);
    turnOutward(&b);
    return b;
}

/// Every loop run the other way, the senses with them, the vertices' coedges following:
/// the Euler sequences of these tests lay their loops clockwise seen from outside, and
/// the checker wants them counter-clockwise (the face to the left of each coedge).
pub fn turnOutward(b: *Body) void {
    for (b.coedges.items) |*c| {
        if (c.tombstone) continue;
        std.mem.swap(types.CoedgeIndex, &c.next, &c.prev);
        c.same_sense = !c.same_sense;
    }
    for (b.vertices.items) |*v| {
        if (v.tombstone or v.coedge == .none) continue;
        const partner = b.coedge(v.coedge).partner;
        if (partner != .none) v.coedge = partner;
    }
}

/// The coedge of `loop` starting at `v`.
fn startingIn(b: *const Body, loop: types.LoopIndex, v: types.VertexIndex) types.CoedgeIndex {
    for (b.coedges.items, 0..) |c, i| {
        if (c.tombstone or c.loop != loop) continue;
        if (b.coedgeStart(types.CoedgeIndex.of(i)) == v) return types.CoedgeIndex.of(i);
    }
    unreachable;
}

fn expectRule(body: *const Body, level: check.Level, rule: check.Rule) !void {
    var report = try check.run(testing.allocator, body, level);
    defer report.deinit(testing.allocator);
    if (report.first()) |f| {
        try testing.expectEqual(rule, f.code);
    } else {
        std.debug.print("expected {s}, found nothing\n", .{@tagName(rule)});
        return error.TestExpectedRule;
    }
}

test "a tetrahedron passes every rule" {
    var b = try tetrahedron(testing.allocator);
    defer b.deinit();
    try testing.expectEqual(@as(usize, 4), b.counts().vertices);
    try testing.expectEqual(@as(usize, 6), b.counts().edges);
    try testing.expectEqual(@as(usize, 4), b.counts().faces);
    var report = try check.run(testing.allocator, &b, .geometric);
    defer report.deinit(testing.allocator);
    if (report.first()) |f| {
        var buf: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try f.format(&w);
        std.debug.print("checker: {s}\n", .{w.buffered()});
    }
    try testing.expect(report.ok());
}

/// A body broken in one way, the rule that must name it, and its place in the malformed
/// corpus (fixtures/malformed.zig): the defects this file builds in code, each also a file
/// a reader takes in (M4's exit; research/opengeometry.md §6, OpenGeometry's verdicts).
pub const Malformed = struct {
    name: []const u8,
    /// The defect in words, the verdict file's `what`.
    what: []const u8,
    base: Base = .tetrahedron,
    /// The break, in code; null for a defect only a file can carry (`edit`).
    breaks: ?*const fn (*Body) anyerror!void = null,
    /// An edit of the body's JSON text: the defect only a file can carry.
    edit: ?[2][]const u8 = null,
    level: check.Level = .structural,
    /// The checker's first finding on the body broken in code; null for an `edit` case.
    rule: ?check.Rule = null,
    /// The reader refuses the file (`body_json.Error.Malformed`), the verdict instead of a
    /// finding: an index past its table, a version or a kind it does not know.
    refused: bool = false,
};

const Base = enum { tetrahedron, plate, sphere, cylinder };

fn baseBody(base: Base) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    return switch (base) {
        .tetrahedron => tetrahedron(testing.allocator),
        .plate => plate(),
        .sphere => primitives.sphere(testing.allocator, tol, 1, &diag),
        .cylinder => primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag),
    };
}

/// A 10 × 10 plate with a 2 × 2 hole, by the even-odd fill.
fn plate() !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const outer = [_]vec.Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]vec.Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    return @import("../construct/primitives.zig").polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
}

fn pointPastTable(b: *Body) !void {
    b.vertex(types.VertexIndex.of(0)).point = geometry.PointIndex.of(99);
}

fn pointNotFinite(b: *Body) !void {
    // A NaN passed every rule written `measured > limit` and the reader took it (the
    // research review, 2026-11-14): the reader refuses it, the checker names it
    b.geometry.points.items[@backingInt(b.vertex(types.VertexIndex.of(0)).point)][0] = std.math.nan(f64);
}

fn computedBelowNone(b: *Body) !void {
    b.vertex(types.VertexIndex.of(0)).computed_at = -1;
}

fn planeNoNormal(b: *Body) !void {
    // Every vertex at distance 0 from it: no rule that measures by the frame sees it (the
    // audit of 2026-12-06, G3)
    b.geometry.planes.items[0].frame.z = vec.ZERO3;
}

fn nextPrevNotReciprocal(b: *Body) !void {
    const c = types.CoedgeIndex.of(0);
    b.coedge(b.coedge(c).next).prev = b.coedge(c).prev;
}

fn partnerNotReciprocal(b: *Body) !void {
    b.coedge(types.CoedgeIndex.of(0)).partner = types.CoedgeIndex.of(3);
}

fn partnerSameSense(b: *Body) !void {
    const c = b.coedge(types.CoedgeIndex.of(0));
    b.coedge(c.partner).same_sense = c.same_sense;
}

fn loopNotConnected(b: *Body) !void {
    const e = b.edge(types.EdgeIndex.of(0));
    std.mem.swap(types.VertexIndex, &e.start, &e.end);
}

fn loopNotClosed(b: *Body) !void {
    const second = b.coedge(b.loop(types.LoopIndex.of(0)).first).next;
    b.coedge(second).next = second;
    b.coedge(second).prev = second;
}

fn loopEmpty(b: *Body) !void {
    const extra = try b.addLoop(.{ .face = types.FaceIndex.of(0) });
    b.appendLoop(types.FaceIndex.of(0), extra);
}

fn coedgeLoopDisagrees(b: *Body) !void {
    b.coedge(types.CoedgeIndex.of(0)).loop = types.LoopIndex.of(1);
}

fn edgeThreeCoedges(b: *Body) !void {
    // The count rule itself needs a loop that connects, which three coedges of one edge
    // never do: the moved coedge's partner on another edge is named first
    b.coedge(types.CoedgeIndex.of(2)).edge = types.EdgeIndex.of(0);
}

fn degenerateEdgeVertices(b: *Body) !void {
    b.edge(types.EdgeIndex.of(0)).flags.degenerate = true;
}

fn edgeRangeReversed(b: *Body) !void {
    b.edge(types.EdgeIndex.of(0)).t1 = -1;
}

fn vertexCoedgeNotLeaving(b: *Body) !void {
    const v = b.vertex(types.VertexIndex.of(0));
    v.coedge = b.coedge(v.coedge).partner;
}

fn vertexCoedgeMissing(b: *Body) !void {
    b.vertex(types.VertexIndex.of(0)).coedge = .none;
}

fn openShellAsSheet(b: *Body) !void {
    // Every closed-shell rule skips a shell by its own kind (the audit of 2026-12-06, E5)
    try takeFace(b, types.FaceIndex.of(0));
    b.shell(b.first_shell).kind = .sheet;
}

/// Face `f` taken out of its shell, its coedges and loops with it, its edges left on the
/// faces beyond: the shell open there.
fn takeFace(b: *Body, f: types.FaceIndex) !void {
    const s = b.face(f).shell;
    var loops = traverse_mod.Loops.init(b, f);
    while (try loops.next()) |l| {
        var gone: std.ArrayList(types.CoedgeIndex) = .empty;
        defer gone.deinit(testing.allocator);
        var it = traverse_mod.Coedges.init(b, l);
        while (try it.next()) |c| try gone.append(testing.allocator, c);
        for (gone.items) |c| {
            const p = b.coedge(c).partner;
            b.coedge(p).partner = .none;
            b.edge(b.coedge(c).edge).coedge = p;
            b.coedge(c).tombstone = true;
        }
        b.loop(l).tombstone = true;
    }
    for (b.coedges.items, 0..) |c, i| {
        if (c.tombstone) continue;
        const v = b.coedgeStart(types.CoedgeIndex.of(i));
        if (b.coedge(b.vertex(v).coedge).tombstone) b.vertex(v).coedge = types.CoedgeIndex.of(i);
    }
    b.removeFace(s, f);
    b.face(f).flags.tombstone = true;
}

fn shellListNotClosed(b: *Body) !void {
    b.shell(b.first_shell).next_in_body = b.first_shell;
}

fn degenerateEdgeNotPoint(b: *Body) !void {
    // Each end of a pole's edge is 1.5e-5 from the pole, within `xsect` (2e-5), so no
    // vertex is off its curve; the ends are 3e-5 apart, no point
    for (b.edges.items) |e| {
        if (e.flags.tombstone or !e.flags.degenerate) continue;
        b.geometry.circles.items[e.curve.index].r = DEGENERATE_SPREAD;
        return;
    }
    return error.TestNoDegenerateEdge;
}

fn pcurveOffEdge(b: *Body) !void {
    // The pcurve of a level-1 rule lifts within `approx`; this one a tenth off
    b.geometry.lines2.items[0].o[1] += 0.1;
}

fn faceShellDisagrees(b: *Body) !void {
    const extra = try b.addShell(.{});
    b.face(types.FaceIndex.of(0)).shell = extra;
}

fn loopFaceDisagrees(b: *Body) !void {
    b.loop(types.LoopIndex.of(0)).face = types.FaceIndex.of(1);
}

fn faceWithoutLoop(b: *Body) !void {
    b.face(types.FaceIndex.of(0)).first_loop = .none;
}

fn faceShellCount(b: *Body) !void {
    const f = types.FaceIndex.of(0);
    b.removeFace(b.face(f).shell, f);
}

fn danglingCycle(b: *Body) !void {
    // Every index live and in range, the cycle closes and connects, each edge has one
    // coedge: what only a walk from the shells sees (the audit of 2026-12-06, E4)
    const e0 = b.edge(types.EdgeIndex.of(0)).*;
    try addDanglingCycle(b, e0, b.coedge(e0.coedge).loop);
}

/// Two edges on `e`'s curve and range, between its vertices, their coedges a cycle of
/// their own naming `loop`: dangling edges in no face.
fn addDanglingCycle(b: *Body, e: types.Edge, loop: types.LoopIndex) !void {
    const ea = try b.addEdge(.{ .curve = e.curve, .t0 = e.t0, .t1 = e.t1, .start = e.start, .end = e.end });
    const eb = try b.addEdge(.{ .curve = e.curve, .t0 = e.t0, .t1 = e.t1, .start = e.start, .end = e.end });
    const ca = try b.addCoedge(.{ .edge = ea, .same_sense = true, .loop = loop });
    const cb = try b.addCoedge(.{ .edge = eb, .same_sense = false, .loop = loop });
    b.coedge(ca).next = cb;
    b.coedge(ca).prev = cb;
    b.coedge(cb).next = ca;
    b.coedge(cb).prev = ca;
    b.edge(ea).coedge = ca;
    b.edge(eb).coedge = cb;
}

fn eulerPoincare(b: *Body) !void {
    // A face of one vertex loop on an existing vertex: every reference holds, the count
    // does not
    const extra_face = try b.addFace(.{ .surface = geometry.SurfaceRef.of(.plane, 0), .shell = types.ShellIndex.of(0) });
    b.appendFace(types.ShellIndex.of(0), extra_face);
    const extra_loop = try b.addLoop(.{ .face = extra_face, .vertex = types.VertexIndex.of(0) });
    b.appendLoop(extra_face, extra_loop);
}

fn openEdgeInClosedShell(b: *Body) !void {
    // Both coedges forget their partner, which the structural rules allow (a sheet edge
    // has one coedge); the orientation rule wants two in a closed shell
    const c = types.CoedgeIndex.of(0);
    const p = b.coedge(c).partner;
    b.coedge(c).partner = .none;
    b.coedge(p).partner = .none;
}

fn vertexOffCurve(b: *Body) !void {
    b.geometry.points.items[0] = .{ 0.1, 0, 0 };
}

fn edgeTooShort(b: *Body) !void {
    b.tol = Tolerance.fromZone(0.6);
}

fn tooLargeForZone(b: *Body) !void {
    b.tol = Tolerance.fromZone(1e-13);
}

fn tooLargeFarOut(b: *Body) !void {
    for (b.geometry.points.items) |*p| p[0] += 1e9;
    for (b.geometry.planes.items) |*pl| pl.frame.origin[0] += 1e9;
    for (b.geometry.lines.items) |*line| line.o[0] += 1e9;
}

fn gapTooLarge(b: *Body) !void {
    b.vertex(types.VertexIndex.of(0)).gap = 1e-3;
}

fn gapOrder(b: *Body) !void {
    // The end's, not only the start's (the rule read the start alone until 2026-11-15)
    const e = b.edge(types.EdgeIndex.of(0));
    e.gap = tol.zone / 2;
    b.vertex(e.start).gap = tol.zone / 2;
}

fn firstSeam(b: *Body) *types.Edge {
    return for (b.edges.items) |*e| {
        if (e.flags.seam) break e;
    } else unreachable;
}

fn seamNotFlagged(b: *Body) !void {
    firstSeam(b).flags.seam = false;
}

fn creaseFlaggedSeam(b: *Body) !void {
    const e = b.edge(types.EdgeIndex.of(0));
    e.flags.seam = true;
    e.regularity = .g1;
}

fn seamACrease(b: *Body) !void {
    firstSeam(b).regularity = .c0;
}

fn edgeOffSurface(b: *Body) !void {
    b.geometry.planes.items[0].frame.origin = .{ 0, 0, 0.01 };
}

fn loopWinding(b: *Body) !void {
    b.face(types.FaceIndex.of(0)).same_sense = false;
}

fn shellInsideOut(b: *Body) !void {
    for (b.faces.items) |*f| f.same_sense = !f.same_sense;
    for (b.coedges.items) |*c| {
        std.mem.swap(types.CoedgeIndex, &c.next, &c.prev);
        c.same_sense = !c.same_sense;
    }
    for (b.vertices.items) |*v| v.coedge = b.coedge(v.coedge).partner;
}

fn verticesTooClose(b: *Body) !void {
    // A lone vertex loop of the first face, 1e-6 in from its corner at the origin: reached
    // from the shells, so the vertex is held to every rule (`unreached`)
    const p = try b.geometry.addPoint(b.allocator, .{ TOO_CLOSE_STEP, TOO_CLOSE_STEP, 0 });
    const v = try b.addVertex(.{ .point = p });
    const f = types.FaceIndex.of(0);
    const outer = b.face(f).first_loop;
    const lone = try b.addLoop(.{ .face = f, .vertex = v, .next_in_face = b.loop(outer).next_in_face });
    b.loop(outer).next_in_face = lone;
}

fn holeOutsideOuter(b: *Body) !void {
    // The even-odd fill makes two faces of two outlines apart (no hole outside an outer
    // loop can be built); a hole moved out afterwards, its points and lines together, so
    // every local rule still holds, is what level 2 names
    const hole = b.loop(b.face(types.FaceIndex.of(0)).first_loop).next_in_face;
    const away = Vec3{ 20, 20, 0 };
    var it = traverse_mod.Coedges.init(b, hole);
    while (try it.next()) |c| {
        const start = b.coedgeStart(c);
        b.geometry.points.items[@backingInt(b.vertex(start).point)] = vec.add(b.point(start), away);
        const line = &b.geometry.lines.items[b.edge(b.coedge(c).edge).curve.index];
        line.o = vec.add(line.o, away);
    }
}

/// The case's body broken in code.
fn brokenBody(case: Malformed) !Body {
    var b = try baseBody(case.base);
    errdefer b.deinit();
    if (case.breaks) |breaks| try breaks(&b);
    return b;
}

/// The case's file: the broken body as JSON, edited when the case says.
fn caseText(case: Malformed) ![]u8 {
    var b = try brokenBody(case);
    defer b.deinit();
    const text = try body_json.dump(testing.allocator, &b);
    const edit = case.edit orelse return text;
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, edit[0]) != null);
    return std.mem.replaceOwned(u8, testing.allocator, text, edit[0], edit[1]);
}

/// The case's verdict file.
fn verdictText(case: Malformed) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    const w = &out.writer;
    if (case.refused) {
        try w.print("{f}", .{std.json.fmt(.{ .what = case.what, .reader = "refuses" }, .{ .whitespace = .indent_2 })});
    } else {
        try w.print("{f}", .{std.json.fmt(.{ .what = case.what, .level = @tagName(case.level), .first = @tagName(case.rule.?) }, .{ .whitespace = .indent_2 })});
    }
    try w.writeByte('\n');
    return out.toOwnedSlice();
}

/// A verdict file, read.
const Verdict = struct { what: []const u8, reader: ?[]const u8 = null, level: ?[]const u8 = null, first: ?[]const u8 = null };

test "checker: each malformed case, broken in code, is named first by its rule" {
    for (MALFORMED) |case| {
        const rule = case.rule orelse continue;
        errdefer std.debug.print("case {s}: {s}\n", .{ case.name, case.what });
        var b = try brokenBody(case);
        defer b.deinit();
        try expectRule(&b, case.level, rule);
    }
}

test "checker: live entities no walk from the shells reaches are named, on a solid and on a sheet" {
    // The audit of 2026-12-06, E4: the rules walk shells, faces, loops and coedges, so
    // what none of them reaches passed every rule. Each break below leaves every index
    // live and in range and every reached loop closed
    const Break = struct {
        fn cycleOnEdge(b: *Body, which: u32) !void {
            const e = b.edge(types.EdgeIndex.of(which)).*;
            try addDanglingCycle(b, e, b.coedge(e.coedge).loop);
        }
        fn cycleOnFirst(b: *Body) !void {
            try cycleOnEdge(b, 0);
        }
        fn cycleOnLast(b: *Body) !void {
            var last: u32 = 0;
            for (b.edges.items, 0..) |e, i| if (!e.flags.tombstone) {
                last = @intCast(i);
            };
            try cycleOnEdge(b, last);
        }
        /// A hole's loop taken out of its face's list, still naming the face
        fn holeUnlinked(b: *Body) !void {
            const f = types.FaceIndex.of(0);
            const first = b.face(f).first_loop;
            const hole = b.loop(first).next_in_face;
            if (hole == .none) return error.TestNoHole;
            b.loop(first).next_in_face = b.loop(hole).next_in_face;
            b.loop(hole).next_in_face = .none;
        }
        /// A live vertex in no edge and no loop
        fn vertexAlone(b: *Body) !void {
            const p = try b.geometry.addPoint(b.allocator, .{ 0.25, 0.25, 0.25 });
            _ = try b.addVertex(.{ .point = p });
        }
        /// A live shell in no list, of no faces
        fn shellUnlinked(b: *Body) !void {
            _ = try b.addShell(.{ .kind = b.shell(b.first_shell).kind });
        }
    };
    const cases = [_]struct { base: Base, breaks: *const fn (*Body) anyerror!void }{
        .{ .base = .tetrahedron, .breaks = Break.cycleOnFirst },
        .{ .base = .tetrahedron, .breaks = Break.cycleOnLast },
        .{ .base = .tetrahedron, .breaks = Break.shellUnlinked },
        .{ .base = .plate, .breaks = Break.cycleOnFirst },
        .{ .base = .plate, .breaks = Break.cycleOnLast },
        .{ .base = .plate, .breaks = Break.holeUnlinked },
        .{ .base = .plate, .breaks = Break.shellUnlinked },
        .{ .base = .tetrahedron, .breaks = Break.vertexAlone },
        .{ .base = .plate, .breaks = Break.vertexAlone },
    };
    for (cases, 0..) |case, k| {
        errdefer std.debug.print("case {d}\n", .{k});
        var b = try baseBody(case.base);
        defer b.deinit();
        var whole = try check.run(testing.allocator, &b, .global);
        defer whole.deinit(testing.allocator);
        try testing.expect(whole.ok());
        try case.breaks(&b);
        for ([_]check.Level{ .structural, .geometric, .global }) |level| try expectRule(&b, level, .unreached);
    }
}

test "checker: a shell's kind the body's kind does not hold is named, open or closed, solid or sheet" {
    // The audit of 2026-12-06, E5: a solid is outer and void shells, a sheet open sheets
    // (§5.2); the closed-shell rules skip a shell by its own kind, the consumers read the
    // body's
    const Break = struct {
        fn openAsSheet(b: *Body) !void {
            try openShellAsSheet(b);
        }
        /// Each face of the tetrahedron in turn: the open shell wherever it is open
        fn openAtLast(b: *Body) !void {
            try takeFace(b, types.FaceIndex.of(3));
            b.shell(b.first_shell).kind = .sheet;
        }
        fn closedAsSheet(b: *Body) !void {
            b.shell(b.first_shell).kind = .sheet;
        }
        fn solidCalledSheet(b: *Body) !void {
            b.kind = .sheet;
        }
        fn sheetCalledSolid(b: *Body) !void {
            b.kind = .solid;
        }
        fn sheetShellOuter(b: *Body) !void {
            b.shell(b.first_shell).kind = .outer;
        }
        fn sheetShellVoid(b: *Body) !void {
            b.shell(b.first_shell).kind = .void;
        }
    };
    const cases = [_]struct { base: Base, breaks: *const fn (*Body) anyerror!void }{
        .{ .base = .tetrahedron, .breaks = Break.openAsSheet },
        .{ .base = .tetrahedron, .breaks = Break.openAtLast },
        .{ .base = .tetrahedron, .breaks = Break.closedAsSheet },
        .{ .base = .tetrahedron, .breaks = Break.solidCalledSheet },
        .{ .base = .plate, .breaks = Break.sheetCalledSolid },
        .{ .base = .plate, .breaks = Break.sheetShellOuter },
        .{ .base = .plate, .breaks = Break.sheetShellVoid },
    };
    for (cases, 0..) |case, k| {
        errdefer std.debug.print("case {d}\n", .{k});
        var b = try baseBody(case.base);
        defer b.deinit();
        try case.breaks(&b);
        for ([_]check.Level{ .structural, .geometric, .global }) |level| try expectRule(&b, level, .shell_kind_disagrees);
    }
    // The open tetrahedron as what it is, a sheet's shell in a sheet: no kind rule
    var open = try tetrahedron(testing.allocator);
    defer open.deinit();
    try openShellAsSheet(&open);
    open.kind = .sheet;
    var report = try check.run(testing.allocator, &open, .structural);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
}

test "checker: a surface or curve on axes not orthonormal is named; every primitive turned, mirrored and far is not" {
    // The audit of 2026-12-06, G3: a unit box whose planes have no normal passed the
    // checker and measured a volume of 0
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const transform = @import("../construct/transform.zig");
    {
        var box = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
        defer box.deinit();
        for (box.geometry.planes.items) |*plane| plane.frame.z = vec.ZERO3;
        for ([_]check.Level{ .geometric, .global }) |level| try expectRule(&box, level, .not_orthonormal);
    }
    const turn = Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        turn,
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(GS_FAR),
        Affine.translate(GS_FAR).compose(&turn.compose(&Affine.mirror(vec.Y3))),
    };
    var made = [_]Body{
        try primitives.box(testing.allocator, tol, 1, 2, 3, false, &diag),
        try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag),
        try primitives.cone(testing.allocator, tol, 1, 0, 2, false, &diag),
        try primitives.sphere(testing.allocator, tol, 1, &diag),
        try primitives.torus(testing.allocator, tol, 3, 1, &diag),
    };
    defer for (&made) |*b| b.deinit();
    for (&made, 0..) |*b, k| for (moves, 0..) |move, m| {
        errdefer std.debug.print("body {d}, move {d}\n", .{ k, m });
        var moved = try transform.transform(testing.allocator, b, &move, .{}, &diag);
        defer moved.deinit();
        var report = try check.run(testing.allocator, &moved, .global);
        defer report.deinit(testing.allocator);
        try testing.expect(report.ok());
        // Each record of it a hair off unit: named
        for (moved.geometry.planes.items) |*plane| plane.frame.x = vec.scale(plane.frame.x, 1 + ORTHONORMAL_OFF);
        for (moved.geometry.cylinders.items) |*c| c.frame.z = vec.scale(c.frame.z, 1 + ORTHONORMAL_OFF);
        for (moved.geometry.cones.items) |*c| c.frame.y = vec.scale(c.frame.y, 1 - ORTHONORMAL_OFF);
        for (moved.geometry.spheres.items) |*c| c.frame.z = vec.scale(c.frame.z, 1 - ORTHONORMAL_OFF);
        for (moved.geometry.tori.items) |*c| c.frame.x = vec.scale(c.frame.x, 1 + ORTHONORMAL_OFF);
        try expectRule(&moved, .geometric, .not_orthonormal);
    };
}

test "checker: UV boxes outside a cylinder's domain, and one that wraps" {
    var b = try tetrahedron(testing.allocator);
    defer b.deinit();
    // A UV box outside the domain, and one that wraps: on a cylinder
    const cyl = try b.geometry.addCylinder(testing.allocator, .{ .frame = geometry.Frame.world, .r = 1 });
    b.face(types.FaceIndex.of(0)).surface = cyl;
    b.face(types.FaceIndex.of(0)).uv_box = .{ .min = .{ -1, 0 }, .max = .{ 1, 1 } };
    var report = try check.run(testing.allocator, &b, .geometric);
    defer report.deinit(testing.allocator);
    var found = false;
    for (report.findings.items) |f| found = found or f.code == .uv_box_outside_domain;
    try testing.expect(found);
    b.face(types.FaceIndex.of(0)).uv_box = .{ .min = .{ 0, 0 }, .max = .{ 7, 1 } };
    var report2 = try check.run(testing.allocator, &b, .geometric);
    defer report2.deinit(testing.allocator);
    found = false;
    for (report2.findings.items) |f| found = found or f.code == .uv_box_wraps;
    try testing.expect(found);
}

test "checker: a UV box past its surface's seam by up to twice the zone along the surface is an end at the seam, farther is outside the domain, on any radius (find nk: by 1e-5 rad, a tenth of the zone on a radius of 0.1 and ten on one of 100)" {
    const primitives = @import("../construct/primitives.zig");
    const PI = std.math.pi;
    for ([_]f64{ 0.1, 1, 100 }) |r| for ([_]struct { zones: f64, ok: bool }{ .{ .zones = 1, .ok = true }, .{ .zones = 1.9, .ok = true }, .{ .zones = 2.1, .ok = false }, .{ .zones = 20, .ok = false } }) |case| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        for ([_]bool{ false, true }) |tube| {
            errdefer std.debug.print("radius {d}, {d} zones, a tube's {}\n", .{ r, case.zones, tube });
            var b = if (tube) try primitives.torus(testing.allocator, tol, 3 * r, r, &diag) else try primitives.cylinder(testing.allocator, tol, r, r, false, &diag);
            defer b.deinit();
            const k: usize = @intFromBool(tube);
            for ([_]bool{ false, true }) |far| {
                const face = for (b.faces.items) |*f| {
                    if (f.surface.kind != .plane and (if (far) f.uv_box.max[k] == 2 * PI else f.uv_box.min[k] == 0)) break f;
                } else return error.TestUnexpectedResult;
                const kept = face.uv_box;
                defer face.uv_box = kept;
                if (far) face.uv_box.max[k] += case.zones * tol.zone / r else face.uv_box.min[k] -= case.zones * tol.zone / r;
                var report = try check.run(testing.allocator, &b, .geometric);
                defer report.deinit(testing.allocator);
                const outside = for (report.findings.items) |f| {
                    if (f.code == .uv_box_outside_domain) break true;
                } else false;
                try testing.expectEqual(!case.ok, outside);
            }
        }
    };
}

test "checker: an edge that stops along its curve short of its vertex, or runs past it, is named, but for a gap recorded and the rounding (find sa: a tenth of the zone and more passed, the solid open there)" {
    const primitives = @import("../construct/primitives.zig");
    const test_helpers = @import("../test_helpers.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]f64{ 1, 100 }) |r| {
        var b = try primitives.cylinder(testing.allocator, tol, r, r, false, &diag);
        defer b.deinit();
        for (b.edges.items, 0..) |*e, i| for ([_]f64{ 0.1, -0.1, 0.9, -0.9, 0.015, -0.015 }) |zones| for ([_]bool{ false, true }) |end| {
            errdefer std.debug.print("radius {d}, edge {d}, {d} zones, end {}\n", .{ r, i, zones, end });
            const kept = e.*;
            defer e.* = kept;
            const by = zones * tol.zone / @as(f64, if (e.curve.kind == .line) 1 else r);
            if (end) e.t1 += by else e.t0 += by;
            try expectRule(&b, .geometric, .vertex_off_curve);
            // Recorded, it is the gap's
            const v = b.vertex(if (end) e.end else e.start);
            v.gap = @abs(zones) * tol.zone;
            defer v.gap = 0;
            try test_helpers.expectValid(&b);
        };
        for (b.edges.items) |*e| {
            const kept = e.*;
            defer e.* = kept;
            // A rounding here, and the most of any place the tolerance takes, 0.0142 zones
            e.t1 += 4 * std.math.floatEps(f64) * e.t1;
            try test_helpers.expectValid(&b);
            e.t1 += 0.0135 * tol.zone / @as(f64, if (e.curve.kind == .line) 1 else r);
            try test_helpers.expectValid(&b);
        }
    }
}

test "checker: a whole ellipse is as long as a whole circle of its size, wherever the two halves it is in meet" {
    const primitives = @import("../construct/primitives.zig");
    const sew = @import("../construct/sew.zig");
    // Of radius 1, its half so many times the shortest edge at the zone (by seven chords, 0.8 %
    // short, the one 1.004 times it was too short; find qi)
    for ([_]f64{ 0.5, 0.95, 0.996, 1.004, 1.05, 1.5 }) |share| for ([_]bool{ false, true }) |oval| for ([_]f64{ 1, 0.5 }) |b_over_a| for ([_]f64{ 0, 0.7, 2 }) |from| {
        if (!oval and b_over_a != 1) continue;
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var b = try primitives.Builder.init(testing.allocator, tol, .sheet, &diag);
        defer b.deinit();
        const g = &b.body.geometry;
        const curve = if (oval) try g.addEllipse(testing.allocator, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = 1, .b = b_over_a }) else try g.addCircle(testing.allocator, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 1 });
        const half = from + std.math.pi;
        const ends = [2]types.VertexIndex{ try b.vertex(g.curve(curve).eval(from)), try b.vertex(g.curve(curve).eval(half)) };
        const edges = [_]sew.EdgeSpec{
            .{ .start = ends[0], .end = ends[1], .curve = curve, .t0 = from, .t1 = half, .forward = true },
            .{ .start = ends[1], .end = ends[0], .curve = curve, .t0 = half, .t1 = from + 2 * std.math.pi, .forward = true },
        };
        const plane = try b.plane(geometry.Frame.world, &.{});
        var sheet = try b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -1, -1 }, .max = .{ 1, 1 } } }}, .sheet);
        defer sheet.deinit();
        const long = @import("integrals.zig").arcLength(g.curve(curve), 0, std.math.pi).?;
        sheet.tol = Tolerance.fromZone(long / (2 * share));
        var report = try check.run(testing.allocator, &sheet, .geometric);
        defer report.deinit(testing.allocator);
        errdefer std.debug.print("share {d}, an ellipse {}, {d}, from {d}\n", .{ share, oval, b_over_a, from });
        const short = for (report.findings.items) |found| {
            if (found.code == .edge_too_short) break true;
        } else false;
        try testing.expectEqual(share < 1, short);
        if (b_over_a == 1) try testing.expectApproxEqAbs(std.math.pi, long, 1e-15);
    };
}

test "malformed corpus: each file is its case's body and verdict, as the table makes them" {
    const update = @import("test_paths").update_snapshots;
    if (update and builtin.cpu.arch == .wasm32) return error.SkipZigTest;
    try testing.expectEqual(MALFORMED.len, malformed.NAMES.len);
    for (MALFORMED, malformed.CASES) |case, file| {
        errdefer std.debug.print("case {s}: rerun with -Dupdate-snapshots and review the diff\n", .{case.name});
        try testing.expectEqualStrings(case.name, file.name);
        const text = try caseText(case);
        defer testing.allocator.free(text);
        const verdict = try verdictText(case);
        defer testing.allocator.free(verdict);
        if (update) {
            for ([_][]const u8{ ".json", ".verdict.json" }, [_][]const u8{ text, verdict }) |ext, data| {
                const path = try std.mem.concat(testing.allocator, u8, &.{ @import("test_paths").locus_dir, "/src/fixtures/malformed/", case.name, ext });
                defer testing.allocator.free(path);
                var out = try std.Io.Dir.cwd().createFile(testing.io, path, .{});
                defer out.close(testing.io);
                try out.writeStreamingAll(testing.io, data);
            }
            continue;
        }
        try testing.expectEqualStrings(file.body, text);
        try testing.expectEqualStrings(file.verdict, verdict);
    }
}

test "malformed corpus: each file, read, is refused or named first as its verdict says" {
    // The data alone: the file read as a host's would be, and its verdict file's word
    for (malformed.CASES) |file| {
        errdefer std.debug.print("case {s}\n", .{file.name});
        const parsed = try std.json.parseFromSlice(Verdict, testing.allocator, file.verdict, .{});
        defer parsed.deinit();
        const verdict = parsed.value;
        try testing.expect(verdict.what.len > 0);
        if (verdict.reader) |reader| {
            try testing.expectEqualStrings("refuses", reader);
            try testing.expectError(error.Malformed, body_json.load(testing.allocator, file.body));
            continue;
        }
        var body = try body_json.load(testing.allocator, file.body);
        defer body.deinit();
        const level = std.meta.stringToEnum(check.Level, verdict.level.?) orelse return error.TestUnexpectedResult;
        const rule = std.meta.stringToEnum(check.Rule, verdict.first.?) orelse return error.TestUnexpectedResult;
        try expectRule(&body, level, rule);
    }
}

test "global rules: two faces on one plane are a warning, not a failure" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    // A plate with a hole passes, no warning (the hole moved out of it is the malformed
    // corpus's `hole_outside_outer`)
    const outer = [_]vec.Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]vec.Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var holed = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
    defer holed.deinit();
    var report = try check.run(testing.allocator, &holed, .global);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
    try testing.expectEqual(@as(usize, 0), report.warnings());

    // A pyramid whose base is two coplanar triangles on one plane record
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 10, 0, 0 }, .{ 10, 10, 0 }, .{ 0, 10, 0 }, .{ 5, 5, 10 } };
    const tris = [_][3]u32{ .{ 0, 3, 2 }, .{ 0, 2, 1 }, .{ 0, 1, 4 }, .{ 1, 2, 4 }, .{ 2, 3, 4 }, .{ 3, 0, 4 } };
    var pyramid = try primitives.polyhedron(testing.allocator, tol, &pts, &tris, &diag);
    defer pyramid.deinit();
    var r2 = try check.run(testing.allocator, &pyramid, .global);
    defer r2.deinit(testing.allocator);
    try testing.expect(r2.ok());
    try testing.expectEqual(@as(usize, 1), r2.warnings());
    try testing.expectEqual(check.Rule.redundant_topology, r2.findings.items[0].code);
    // The split cylinder and sphere are not: their shared edges are seams
    var sphere = try primitives.sphere(testing.allocator, tol, 2, &diag);
    defer sphere.deinit();
    var r3 = try check.run(testing.allocator, &sphere, .global);
    defer r3.deinit(testing.allocator);
    try testing.expect(r3.ok());
    try testing.expectEqual(@as(usize, 0), r3.warnings());
}

test "global rules: the pcurves of every curved primitive and of a rounded extrusion lie in their boxes and join; a box too small and a pcurve astray are named" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const sweep = @import("../construct/sweep.zig");
    var cylinder = try primitives.cylinder(testing.allocator, tol, 3, 5, false, &diag);
    defer cylinder.deinit();
    var cone = try primitives.cone(testing.allocator, tol, 3, 1, 5, false, &diag);
    defer cone.deinit();
    var sphere = try primitives.sphere(testing.allocator, tol, 3, &diag);
    defer sphere.deinit();
    var torus = try primitives.torus(testing.allocator, tol, 5, 1, &diag);
    defer torus.deinit();
    const Arc = primitives.OutlineArc;
    const stadium = [_]primitives.OutlineEdge{
        .{ .a = .{ -2, -1 }, .b = .{ 2, -1 } },
        .{ .a = .{ 2, -1 }, .b = .{ 2, 1 }, .arc = Arc{ .c = .{ 2, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ 2, 1 }, .b = .{ -2, 1 } },
        .{ .a = .{ -2, 1 }, .b = .{ -2, -1 }, .arc = Arc{ .c = .{ -2, 0 }, .r = 1, .ccw = true } },
    };
    var slot = try primitives.outlines(testing.allocator, tol, &.{&stadium}, &diag);
    defer slot.deinit();
    var slab = try sweep.extrude(testing.allocator, &slot, .{ 0, 0, 2 }, .{}, &diag);
    defer slab.deinit();
    // The stadium on the positive side of an axis along y through (−5, 0, 0)
    var ring = sweep.revolve(testing.allocator, &slot, .{ -5, 0, 0 }, .{ 0, 1, 0 }, std.math.pi, .{}, &diag) catch |err| {
        std.debug.print("revolve: {s} {f}\n", .{ @errorName(err), diag });
        return err;
    };
    defer ring.deinit();
    for ([_]*const Body{ &cylinder, &cone, &sphere, &torus, &slab, &ring }) |body| {
        var report = try check.run(testing.allocator, body, .global);
        defer report.deinit(testing.allocator);
        if (report.first()) |f| std.debug.print("checker: {f}\n", .{f});
        try testing.expect(report.ok());
    }

    // The cylinder's first side face given a UV box of a quarter turn: its pcurves leave
    // it, the box inside the domain, without wrap: a level-1 rule, which a made solid is held to
    {
        var small = try cylinder.clone(testing.allocator);
        defer small.deinit();
        for (small.faces.items) |*f| {
            if (f.surface.kind != .cylinder) continue;
            f.uv_box.max[0] = f.uv_box.min[0] + std.math.pi / 2.0;
            break;
        }
        try expectRule(&small, .geometric, .pcurve_outside_box);
    }
    // The bottom circle's pcurve moved up by 1.2 zones: within the lift's slack once the
    // edges and vertices carry a gap of a zone, but a zone and a fifth from the seams'
    // pcurves it should meet (the coedge after it is named, at level 1 too)
    {
        var astray = try cylinder.clone(testing.allocator);
        defer astray.deinit();
        astray.geometry.lines2.items[0].o[1] += 1.2 * tol.zone;
        for (astray.edges.items) |*e| e.gap = tol.zone;
        for (astray.vertices.items) |*v| v.gap = tol.zone;
        try expectRule(&astray, .geometric, .pcurves_disjoint);
    }
}

test "geometric rules: a loop that starts at an edge with no pcurve has no joint there to measure, wherever it starts (find qo)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    // The last pcurve was measured against the second edge's, the first with one: an edge apart
    for (0..4) |k| {
        errdefer std.debug.print("edge {d}\n", .{k});
        var body = try primitives.cylinder(testing.allocator, tol, 3, 5, false, &diag);
        defer body.deinit();
        const side = for (body.faces.items) |face| {
            if (face.surface.kind == .cylinder) break face;
        } else return error.NoSide;
        const loop = body.loop(side.first_loop);
        for (0..k) |_| loop.first = body.coedge(loop.first).next;
        body.coedge(loop.first).pcurve = .none;
        var report = try check.run(testing.allocator, &body, .geometric);
        defer report.deinit(testing.allocator);
        for (report.findings.items) |f| try testing.expect(f.code != .pcurves_disjoint);
    }
}

test "geometric rules: pcurves a turn past their face's box, which lift onto their edges and join, are named, and no producer passes the body on (find nd: a leaning disc so made measured 4.18879 for 3.14159)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const sweep = @import("../construct/sweep.zig");
    const transform = @import("../construct/transform.zig");
    var cylinder = try primitives.cylinder(testing.allocator, tol, 3, 5, false, &diag);
    defer cylinder.deinit();
    var torus = try primitives.torus(testing.allocator, tol, 5, 1, &diag);
    defer torus.deinit();
    var disc = try primitives.circle(testing.allocator, tol, 1, &diag);
    defer disc.deinit();
    var leaning = try sweep.extrude(testing.allocator, &disc, .{ 0.5, 0.2, 1 }, .{}, &diag);
    defer leaning.deinit();
    var named: usize = 0;
    for ([_]*const Body{ &cylinder, &torus, &leaning }) |body| for (0..body.faces.items.len) |fi| for (0..2) |k| for ([_]f64{ -1, 1 }) |way| {
        const surface = body.geometry.surface(body.faces.items[fi].surface);
        const domain = if (k == 0) surface.domainU() else surface.domainV();
        if (body.faces.items[fi].surface.kind == .plane or !domain.periodic) continue;
        errdefer std.debug.print("face {d} of {d}, direction {d}, {d} turns: {f}\n", .{ fi, body.faces.items.len, k, way, diag });
        // Every pcurve of the face, each a record of its own
        var turned = try body.clone(testing.allocator);
        defer turned.deinit();
        for (turned.coedges.items) |*c| {
            if (c.tombstone or turned.loop(c.loop).face != types.FaceIndex.of(fi)) continue;
            var line = turned.geometry.lines2.items[c.pcurve.index];
            line.o[k] += way * domain.span();
            c.pcurve = try turned.geometry.addLine2(testing.allocator, line);
        }
        // Nothing else is wrong with it by the level's other rules
        var report = try check.run(testing.allocator, &turned, .geometric);
        defer report.deinit(testing.allocator);
        try testing.expect(!report.ok());
        for (report.findings.items) |f| try testing.expectEqual(check.Rule.pcurve_outside_box, f.code);
        diag.clear();
        try testing.expectError(error.NotValid, transform.transform(testing.allocator, &turned, &Affine.translate(.{ 1, 2, 3 }), .{}, &diag));
        try testing.expectEqual(check.Rule.pcurve_outside_box, diag.first().?.code);
        named += 1;
    };
    // The cylinder's and the leaning disc's two sides one way, the torus's four both ways
    try testing.expectEqual(@as(usize, 2 * (2 + 2 + 4 * 2)), named);
}

/// What the tests of a pole's pcurve do to a degenerate edge's: moved along itself by a share
/// of the zone where the face is widest or by whole turns, turned round, drawn as the one
/// point of UV it starts at, drawn that share as long from its start or its end, or left out, its neighbours joined.
const PoleFault = union(enum) { zones: f64, turns: f64, reversed, one_point, length: f64, tail: f64, left_out };

/// `body` with the degenerate edge of coedge `at` put wrong, `radius` the face's largest.
fn poleAstray(body: *const Body, at: usize, radius: f64, fault: PoleFault) !Body {
    var b = try body.clone(testing.allocator);
    errdefer b.deinit();
    const c = b.coedges.items[at];
    if (fault == .left_out) {
        b.coedges.items[@backingInt(c.prev)].next = c.next;
        b.coedges.items[@backingInt(c.next)].prev = c.prev;
        b.loops.items[@backingInt(c.loop)].first = c.next;
        for (b.vertices.items) |*v| {
            if (v.coedge == types.CoedgeIndex.of(at)) v.coedge = c.next;
        }
        b.edges.items[@backingInt(c.edge)].flags.tombstone = true;
        b.coedges.items[at].tombstone = true;
        return b;
    }
    const e = b.edge(c.edge);
    var line = b.geometry.lines2.items[c.pcurve.index];
    const from = if (c.same_sense) e.t0 else e.t1;
    const to = if (c.same_sense) e.t1 else e.t0;
    const start = line.eval(from);
    const end = line.eval(to);
    switch (fault) {
        .zones => |n| line.o[0] += n * b.tol.zone / radius,
        .turns => |n| line.o[0] += n * 2 * std.math.pi,
        .reversed => line = .{ .o = .{ end[0] + line.d[0] * from, end[1] }, .d = .{ -line.d[0], line.d[1] } },
        .one_point => line = .{ .o = start, .d = .{ 0, 0 } },
        .length => |share| line = .{ .o = .{ start[0] - line.d[0] * share * from, start[1] }, .d = .{ line.d[0] * share, line.d[1] } },
        .tail => |share| line = .{ .o = .{ end[0] - line.d[0] * share * to, end[1] }, .d = .{ line.d[0] * share, line.d[1] } },
        .left_out => unreachable,
    }
    b.coedges.items[at].pcurve = try b.geometry.addLine2(testing.allocator, line);
    return b;
}

test "geometric rules: a pole's or an apex's pcurve off its neighbours by more than the zone where the face is widest is named, a degenerate edge left out too, and no move passes the body on (find nq: a sphere's pole a turn along measured half its volume)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const sweep = @import("../construct/sweep.zig");
    const transform = @import("../construct/transform.zig");
    const wrong = [_]PoleFault{ .{ .zones = 2 }, .{ .zones = -2 }, .{ .zones = 1e4 }, .{ .turns = 1 }, .{ .turns = -1 }, .reversed, .one_point, .{ .length = 0.5 }, .left_out };
    // At the largest the parametric tolerance, taken as radians, is a thousand zones
    for ([_]f64{ 1e-2, 2, 1000 }) |r| {
        var sphere = try primitives.sphere(testing.allocator, tol, r, &diag);
        defer sphere.deinit();
        var cone = try primitives.cone(testing.allocator, tol, r, 0, 1.5 * r, false, &diag);
        defer cone.deinit();
        const half_disc = [_]primitives.OutlineEdge{
            .{ .a = .{ 0, -r }, .b = .{ 0, r }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } },
            .{ .a = .{ 0, r }, .b = .{ 0, -r } },
        };
        var profile = try primitives.outlines(testing.allocator, tol, &.{&half_disc}, &diag);
        defer profile.deinit();
        var slice = try sweep.revolve(testing.allocator, &profile, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 0.7, .{}, &diag);
        defer slice.deinit();
        for ([_]*const Body{ &sphere, &cone, &slice }, 0..) |body, n| {
            var poles: usize = 0;
            for (body.coedges.items, 0..) |c, i| {
                if (c.tombstone or !body.edge(c.edge).flags.degenerate) continue;
                poles += 1;
                for (wrong) |fault| {
                    errdefer std.debug.print("radius {d}, body {d}, coedge {d}, {any}: {f}\n", .{ r, n, i, fault, diag });
                    var astray = try poleAstray(body, i, r, fault);
                    defer astray.deinit();
                    var report = try check.run(testing.allocator, &astray, .geometric);
                    defer report.deinit(testing.allocator);
                    const code = (report.first() orelse return error.TestNothingNamed).code;
                    // One so far along that its loop turns over is named by the winding first
                    const over = fault == .turns or (fault == .zones and fault.zones == 1e4);
                    try testing.expect(code == .pcurve_outside_box or code == .pcurves_disjoint or (over and code == .loop_winding));
                    // A turn along, it is off its box as well as off its neighbours
                    if (fault == .turns and code != .loop_winding) try testing.expectEqual(check.Rule.pcurve_outside_box, code);
                    diag.clear();
                    try testing.expectError(error.NotValid, transform.transform(testing.allocator, &astray, &Affine.translate(.{ 1, 2, 3 }), .{}, &diag));
                }
                // Under the zone where the face is widest it is where its neighbours are
                for ([_]f64{ 0.5, -0.5 }) |zones| {
                    var near = try poleAstray(body, i, r, .{ .zones = zones });
                    defer near.deinit();
                    var report = try check.run(testing.allocator, &near, .global);
                    defer report.deinit(testing.allocator);
                    try testing.expect(report.ok());
                }
            }
            // The sphere's two sides' poles, the cone's two sides' apexes, the slice's poles
            try testing.expectEqual(([_]usize{ 4, 2, 2 })[n], poles);
        }
    }
}

test "geometric rules: a pole's pcurve run round the other way to its neighbour's place a period on is named, the face's box the whole turn (find nq)" {
    // A slice of a ball from 0 to 2.5 rad, its box widened to the whole turn, and a pole's
    // pcurve from its start to 2π past or short of its end: on a period of its neighbour, in
    // the box, its loop still the right way round
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const half_disc = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, -2 }, .b = .{ 0, 2 }, .arc = .{ .c = .{ 0, 0 }, .r = 2, .ccw = true } },
        .{ .a = .{ 0, 2 }, .b = .{ 0, -2 } },
    };
    var profile = try primitives.outlines(testing.allocator, tol, &.{&half_disc}, &diag);
    defer profile.deinit();
    var slice = try @import("../construct/sweep.zig").revolve(testing.allocator, &profile, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 2.5, .{}, &diag);
    defer slice.deinit();
    for (slice.faces.items) |*f| {
        if (f.surface.kind != .plane) f.uv_box = .{ .min = .{ 0, f.uv_box.min[1] }, .max = .{ 2 * std.math.pi, f.uv_box.max[1] } };
    }
    var sound = try check.run(testing.allocator, &slice, .global);
    defer sound.deinit(testing.allocator);
    try testing.expect(sound.ok());
    var named: usize = 0;
    for (slice.coedges.items, 0..) |c, i| {
        if (c.tombstone or !slice.edge(c.edge).flags.degenerate) continue;
        const e = slice.edge(c.edge);
        const from = if (c.same_sense) e.t0 else e.t1;
        const to = if (c.same_sense) e.t1 else e.t0;
        const line = slice.geometry.lines2.items[c.pcurve.index];
        const start = line.eval(from);
        const end = line.eval(to);
        // The end at 0 is at 2π too
        for ([_][2]f64{ .{ start[0], if (end[0] < 0.1) 2 * std.math.pi else end[0] }, .{ if (start[0] < 0.1) 2 * std.math.pi else start[0], end[0] } }) |to_u| {
            if (to_u[0] == start[0] and to_u[1] == end[0]) continue;
            errdefer std.debug.print("coedge {d}, u from {d} to {d}\n", .{ i, to_u[0], to_u[1] });
            var round = try slice.clone(testing.allocator);
            defer round.deinit();
            const along = (to_u[1] - to_u[0]) / (to - from);
            round.coedges.items[i].pcurve = try round.geometry.addLine2(testing.allocator, .{ .o = .{ to_u[0] - along * from, start[1] }, .d = .{ along, 0 } });
            var report = try check.run(testing.allocator, &round, .geometric);
            defer report.deinit(testing.allocator);
            try testing.expectEqual(check.Rule.pcurves_disjoint, (report.first() orelse return error.TestNothingNamed).code);
            named += 1;
        }
    }
    try testing.expectEqual(2, named);
}

test "geometric rules: a piece of a seam drawn at the surface's other end of its turn is named, the face's box the whole turn (nq's rule away from a pole: a cylinder so drawn passed and measured 3.14 for 6.28)" {
    // Half a cylinder or a quarter of a torus, its box widened to the whole turn, one edge at the
    // seam split and a piece of it drawn a turn on: on its edge, in its box, a period from its
    // neighbours, and too short to turn the loop over
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const transform = @import("../construct/transform.zig");
    const turn = 2 * std.math.pi;
    var cylinder = try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag);
    defer cylinder.deinit();
    var torus = try primitives.torus(testing.allocator, tol, 5, 1, &diag);
    defer torus.deinit();
    var named: usize = 0;
    for ([_]*const Body{ &cylinder, &torus }) |body| for (body.faces.items, 0..) |face, fi| for (0..2) |k| for ([_]f64{ 0.1, 0.9 }) |share| {
        const surface = body.geometry.surface(face.surface);
        if (!(if (k == 0) surface.domainU() else surface.domainV()).periodic) continue;
        for (0..body.coedges.items.len) |at| {
            const c = body.coedges.items[at];
            if (body.loop(c.loop).face != types.FaceIndex.of(fi)) continue;
            const line = body.geometry.lines2.items[c.pcurve.index];
            // Along the other direction, at 0 or a turn
            const shift: f64 = if (line.d[k] != 0) continue else if (line.o[k] == 0) turn else if (line.o[k] == turn) -turn else continue;
            errdefer std.debug.print("face {d} of {d}, direction {d}, coedge {d}, share {d}: {f}\n", .{ fi, body.faces.items.len, k, at, share, diag });
            var astray = try body.clone(testing.allocator);
            defer astray.deinit();
            const e = astray.edge(c.edge).*;
            const t = e.t0 + share * (e.t1 - e.t0);
            const point = try astray.geometry.addPoint(testing.allocator, astray.geometry.curve(e.curve).eval(t));
            _ = try euler.mevSplitEdge(&astray, .of(at), t, point);
            const box = &astray.faces.items[fi].uv_box;
            box.min[k] = 0;
            box.max[k] = turn;
            {
                var sound = try check.run(testing.allocator, &astray, .global);
                defer sound.deinit(testing.allocator);
                try testing.expect(sound.ok());
            }
            // The shorter of the two pieces
            const piece = for (astray.coedges.items) |*other| {
                if (other.pcurve.isNone() or !std.meta.eql(other.pcurve, c.pcurve) or other.loop != c.loop) continue;
                const part = astray.edge(other.edge);
                if (part.t1 - part.t0 < 0.5 * (e.t1 - e.t0)) break other;
            } else return error.TestNoPiece;
            var moved = line;
            moved.o[k] += shift;
            piece.pcurve = try astray.geometry.addLine2(testing.allocator, moved);
            var report = try check.run(testing.allocator, &astray, .geometric);
            defer report.deinit(testing.allocator);
            try testing.expectEqual(check.Rule.pcurves_disjoint, (report.first() orelse return error.TestNothingNamed).code);
            diag.clear();
            try testing.expectError(error.NotValid, transform.transform(testing.allocator, &astray, &Affine.translate(.{ 1, 2, 3 }), .{}, &diag));
            named += 1;
        }
    };
    // Each side of the cylinder has one edge at the seam, each of the torus's four one a direction
    try testing.expectEqual(@as(usize, 2 * (2 + 4 * 2)), named);
}

test "geometric rules: a pole or an apex holds its pcurve to its neighbours', drawn off the axis or its face's own apex beside it, by part of the zone, though the zone is a radian or more there (find nw: from 1/π of the zone on, a pcurve moved or shortened by most of a radian passed)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const sweep = @import("../construct/sweep.zig");
    // The last three in the box: named at the joint with one neighbour alone, after it or before
    const wrong = [_]PoleFault{ .{ .zones = 2 }, .{ .zones = -2 }, .{ .zones = 3e4 }, .reversed, .one_point, .left_out, .{ .length = 0.5 }, .{ .length = 0.95 }, .{ .tail = 0.95 } };
    for ([_]f64{ 0, 0.2, 0.4, 0.99 }) |share| for ([_]f64{ 0.7, std.math.pi, 2 * std.math.pi }) |angle| for (0..3) |kind| {
        const x = share * tol.zone;
        // A ball less a hair at its poles, and a double cone twice, both of radius 2
        const h = @sqrt(4 - x * x);
        const outline: []const primitives.OutlineEdge = switch (kind) {
            0 => &.{ .{ .a = .{ x, -h }, .b = .{ x, h }, .arc = .{ .c = .{ 0, 0 }, .r = 2, .ccw = true } }, .{ .a = .{ x, h }, .b = .{ x, -h } } },
            else => &.{ .{ .a = .{ x, -1 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ x, 1 } }, .{ .a = .{ x, 1 }, .b = .{ x, -1 } } },
        };
        var profile = try primitives.outlines(testing.allocator, tol, &.{outline}, &diag);
        defer profile.deinit();
        var body = try sweep.revolve(testing.allocator, &profile, .{ 0, 0, 0 }, .{ 0, 1, 0 }, angle, .{}, &diag);
        defer body.deinit();
        // The sweep puts an apex of its cones on the axis; one read, or left by an operation, may
        // lie beside its vertex, as far as a pcurve may off its edge
        if (kind == 2) {
            const beside = @min(share, 0.45) * tol.zone;
            for (body.geometry.cones.items) |*cone| cone.r += beside;
            for (body.edges.items) |*e| e.off_face = beside;
        }
        var poles: usize = 0;
        for (body.coedges.items, 0..) |c, i| {
            if (c.tombstone or !body.edge(c.edge).flags.degenerate) continue;
            poles += 1;
            for (wrong) |fault| {
                errdefer std.debug.print("{d} of the zone, angle {d}, kind {d}, coedge {d}, {any}\n", .{ share, angle, kind, i, fault });
                var astray = try poleAstray(&body, i, 2, fault);
                defer astray.deinit();
                var report = try check.run(testing.allocator, &astray, .geometric);
                defer report.deinit(testing.allocator);
                const code = (report.first() orelse return error.TestNothingNamed).code;
                try testing.expectEqual(@as(check.Rule, if (fault == .zones) .pcurve_outside_box else .pcurves_disjoint), code);
            }
            for ([_]f64{ 0.5, -0.5 }) |zones| {
                var near = try poleAstray(&body, i, 2, .{ .zones = zones });
                defer near.deinit();
                var report = try check.run(testing.allocator, &near, .global);
                defer report.deinit(testing.allocator);
                try testing.expect(report.ok());
            }
        }
        try testing.expectEqual(@as(usize, if (angle > 6) 4 else 2), poles);
    };
}

test "geometric rules: sound poles and apexes are no finding, scaled, far, turned, mirrored and read back (find nq's rule)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const transform = @import("../construct/transform.zig");
    const json = @import("../io/body_json.zig");
    var sphere = try primitives.sphere(testing.allocator, tol, 2, &diag);
    defer sphere.deinit();
    var cone = try primitives.cone(testing.allocator, tol, 0, 2, 3, true, &diag);
    defer cone.deinit();
    const maps = [_]Affine{
        Affine.scaleBy(.{ 0.01, 0.01, 0.01 }),
        Affine.scaleBy(.{ 100, 100, 100 }),
        Affine.translate(.{ 3e4, -7e4, 1.1e4 }),
        Affine.rotate(vec.normalized(.{ 0.3, 0.5, 0.9 }).?, 2.1),
        Affine.mirror(vec.normalized(.{ 0.3, -0.5, 0.2 }).?),
    };
    for ([_]*const Body{ &sphere, &cone }) |body| for (maps, 0..) |first, i| for (maps, 0..) |second, j| {
        errdefer std.debug.print("maps {d} and {d}: {f}\n", .{ i, j, diag });
        var once = try transform.transform(testing.allocator, body, &first, .{}, &diag);
        defer once.deinit();
        var twice = try transform.transform(testing.allocator, &once, &second, .{}, &diag);
        defer twice.deinit();
        const text = try json.dump(testing.allocator, &twice);
        defer testing.allocator.free(text);
        var back = try json.load(testing.allocator, text);
        defer back.deinit();
        var report = try check.run(testing.allocator, &back, .global);
        defer report.deinit(testing.allocator);
        try testing.expect(report.ok());
    };
}

test "geometric rules: pcurves a turn past their face's box are named beside a size alone, which hides no fault: the body is refused as invalid, not as too small" {
    // A cylinder at a zone of its height: its ends' vertices within the zone, its caps
    // slivers, sizes alone
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    var body = try primitives.cylinder(testing.allocator, tol, 3, 5, false, &diag);
    defer body.deinit();
    body.tol = Tolerance.fromZone(5.1);
    var small = try check.run(testing.allocator, &body, .geometric);
    defer small.deinit(testing.allocator);
    try testing.expect(!small.ok() and small.onlySizes());
    try testing.expectEqual(error.Degenerate, small.refusedAs(small.refusal().?));
    for (body.geometry.lines2.items) |*line| line.o[0] += 2 * std.math.pi;
    var turned = try check.run(testing.allocator, &body, .geometric);
    defer turned.deinit(testing.allocator);
    try testing.expectEqual(small.first().?.code, turned.first().?.code);
    try testing.expectEqual(error.NotValid, turned.refusedAs(turned.refusal().?));
}

test "check: a planar face narrower than the zone is a sliver, its edges long and its vertices apart" {
    // A tetrahedron on a triangle 1 long and 1.5e-5 high: its base is a sliver (area
    // 7.5e-6 against the zone times half its perimeter, 1e-5), which no rule of edges or
    // vertices sees: its edges are long, its corners apart, its third corner beyond the
    // zone of the opposite edge
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0.5, 1.5e-5, 0 }, .{ 0.5, -0.3, 1 } };
    const triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };
    // The builder checks what it makes, so the sliver is refused as it is built: the input's
    // size (`Degenerate`), as the boolean refuses a sliver of its result
    try testing.expectError(error.Degenerate, @import("../construct/primitives.zig").polyhedron(testing.allocator, tol, &points, &triangles, &diag));
    const first = diag.first().?;
    try testing.expectEqual(@import("../diagnostics.zig").Code.sliver_face, first.code);
    try testing.expectApproxEqRel(@as(f64, 7.5e-6), first.measured, 1e-6);
}

test "check: a sliver of a body scaled small is a sliver, as it is at full size" {
    // The audit of 2026-11-22 (kind 6, item 12): "a face of no area" was one under the
    // parametric tolerance squared, 1e-10, which a body's scale does not change (`param`
    // is relative): scaled by 1e-3, a sliver 1e-3 long and 1.5e-8 high (area 7.5e-12, zone
    // 1e-8) had no area, and the sliver rule passed it
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };
    for ([_]f64{ 1, 1e-3, 1e-1, 1e2 }) |scale| {
        errdefer std.debug.print("scale {e}\n", .{scale});
        const t = tol.scaled(scale);
        var points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0.5, 1.5e-5, 0 }, .{ 0.5, -0.3, 1 } };
        for (&points) |*p| p.* = vec.scale(p.*, scale);
        try testing.expectError(error.Degenerate, @import("../construct/primitives.zig").polyhedron(testing.allocator, t, &points, &triangles, &diag));
        const first = diag.first().?;
        try testing.expectEqual(@import("../diagnostics.zig").Code.sliver_face, first.code);
        try testing.expectApproxEqRel(7.5e-6 * scale * scale, first.measured, 1e-6);
        diag.deinit();
        diag = Diagnostics.init(testing.allocator);
    }
}

/// Find gs's sliver (`GS_A` …) as the base of a tetrahedron moved by `move`, its first
/// side's line moved `shift` across itself: built at `GS_BUILD_ZONE`, where it is a face,
/// then its first two sides put on their lines and the body taken at the tests' zone.
fn gsSliver(move: *const Affine, shift: f64) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const middle = vec.scale(vec.add(vec.add(GS_A, GS_B), GS_C), 1.0 / 3.0);
    const points = [_]Vec3{ move.point(GS_A), move.point(GS_B), move.point(GS_C), move.point(vec.add(middle, .{ 0, 0, -GS_APEX_DEPTH })) };
    // The base outward up, the sides out; a mirror turns each the other way round
    const kept = [_][3]u32{ .{ 0, 1, 2 }, .{ 1, 0, 3 }, .{ 2, 1, 3 }, .{ 0, 2, 3 } };
    var triangles = kept;
    if (move.determinant() < 0) for (&triangles) |*t| std.mem.swap(u32, &t[1], &t[2]);
    var b = try @import("../construct/primitives.zig").polyhedron(testing.allocator, Tolerance.fromZone(GS_BUILD_ZONE), &points, &triangles, &diag);
    errdefer b.deinit();
    const across = Vec3{ -GS_AB[1], GS_AB[0], 0 };
    try putOnLine(&b, points[0], points[1], move.point(vec.addScaled(GS_B, across, shift)), move.vector(GS_AB));
    try putOnLine(&b, points[1], points[2], move.point(.{ GS_BC_U, 0, 0 }), move.vector(vec.Y3));
    b.tol = tol;
    // The boolean's record of the lines it kept
    cover.tests.recordOff(&b);
    return b;
}

/// The edge of `b` between the vertices at `p` and `q` put on the line through `o` along
/// `d`, its parameters its ends' feet.
fn putOnLine(b: *Body, p: Vec3, q: Vec3, o: Vec3, d: Vec3) !void {
    for (b.edges.items) |*e| {
        if (e.flags.tombstone) continue;
        const start = b.point(e.start);
        const end = b.point(e.end);
        if (!((std.meta.eql(start, p) and std.meta.eql(end, q)) or (std.meta.eql(start, q) and std.meta.eql(end, p)))) continue;
        const along = vec.normalized(if (vec.dot(d, vec.sub(end, start)) < 0) vec.neg(d) else d).?;
        const line: curves.Line = .{ .o = o, .d = along };
        e.curve = try b.geometry.addLine(b.allocator, line);
        e.t0 = line.project(start);
        e.t1 = line.project(end);
        return;
    }
    return error.TestEdgeNotFound;
}

test "check: an outer loop narrower than the zone whose sides' lines cross inside it is a sliver, not wound backwards, turned, mirrored and far" {
    // Find gs (the locus_solids session on 6e619eb1): a boolean's triangle 2.2e-5 across
    // at its wide end, each side on its source's line within the tolerance of its corners
    // (D28), the first side's line 1.18e-5 off the corner it leaves, crossing the third
    // side 2.3e-5 on. Its loop measured by its curves -5.1e-11, read as wound backwards
    // (`loop_winding`, a fault) though the face is a sliver, narrower than the zone
    // (`sliver_face`, refused by design) whichever way its loop measures. Each of the
    // first side's lines (`GS_AB_SHIFTS`, the second's measures forward): a sliver and no
    // winding, in place, turned by quarter turns about the face's normal, mirrored and far
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.rotate(vec.Z3, 3 * std.math.pi / 2.0),
        Affine.mirror(vec.X3),
        Affine.translate(GS_FAR),
        Affine.translate(GS_FAR).compose(&Affine.mirror(vec.X3)),
    };
    for (GS_AB_SHIFTS) |shift| for (moves, 0..) |move, m| {
        errdefer std.debug.print("the first side's line moved {e}, move {d}\n", .{ shift, m });
        var b = try gsSliver(&move, shift);
        defer b.deinit();
        var report = try check.run(testing.allocator, &b, .geometric);
        defer report.deinit(testing.allocator);
        var slivers: usize = 0;
        for (report.findings.items) |f| {
            if (f.severity != .failure) continue;
            errdefer std.debug.print("{t} {any}: {e} against {e}\n", .{ f.code, f.entity, f.measured, f.threshold });
            try testing.expectEqual(check.Rule.sliver_face, f.code);
            slivers += 1;
        }
        try testing.expectEqual(1, slivers);
    };
}

/// The signed area of a polygon's corners about +z.
fn cornersArea(points: []const Vec3) f64 {
    var area: f64 = 0;
    for (points, 0..) |p, i| {
        const q = points[(i + 1) % points.len];
        area += (p[0] * q[1] - q[0] * p[1]) / 2;
    }
    return area;
}

/// Loop `l`'s corners moved to `to` in its order, turned the way its corners ran (the
/// other way when `backwards`), each side on the line through its corners; the first
/// side's line then moved `shift` across itself toward the loop's left.
fn reshapeLoop(b: *Body, l: types.LoopIndex, to: []const vec.Vec2, backwards: bool, shift: f64) !void {
    var coedges: [4]types.CoedgeIndex = undefined;
    var was: [4]Vec3 = undefined;
    var n: usize = 0;
    var it = traverse_mod.Coedges.init(b, l);
    while (try it.next()) |c| : (n += 1) {
        coedges[n] = c;
        was[n] = b.point(b.coedgeStart(c));
    }
    try testing.expectEqual(to.len, n);
    var points: [4]Vec3 = undefined;
    for (to, 0..) |p, i| points[i] = .{ p[0], p[1], 0 };
    if ((cornersArea(points[0..n]) > 0) != ((cornersArea(was[0..n]) > 0) != backwards)) std.mem.reverse(Vec3, points[1..n]);
    for (coedges[0..n], points[0..n]) |c, p| b.geometry.points.items[@backingInt(b.vertex(b.coedgeStart(c)).point)] = p;
    for (coedges[0..n], 0..) |c, i| {
        const start = b.point(b.coedgeStart(c));
        const end = b.point(b.coedgeEnd(c));
        const d = vec.normalized(vec.sub(end, start)).?;
        const left = Vec3{ -d[1], d[0], 0 };
        const off: f64 = if (i == 0) shift else 0;
        try putOnLine(b, start, end, vec.addScaled(start, left, off), d);
    }
}

/// `HOLED_OUTER` with the hole `HOLED_HOLE`, a sheet, its outer loop reshaped to `outer`
/// and its hole to `hole` (`reshapeLoop`).
fn holedSheet(outer: []const vec.Vec2, hole: []const vec.Vec2, backwards: bool, shift: f64) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    var b = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &HOLED_OUTER, &HOLED_HOLE }, &diag);
    errdefer b.deinit();
    try testing.expectEqual(1, b.faces.items.len);
    var loops = traverse_mod.Loops.init(&b, types.FaceIndex.of(0));
    const outer_loop = (try loops.next()).?;
    const hole_loop = (try loops.next()).?;
    try reshapeLoop(&b, outer_loop, outer, false, 0);
    try reshapeLoop(&b, hole_loop, hole, backwards, shift);
    return b;
}

/// How many failures of `rule` the checker finds in `b` at level 1.
fn countRule(b: *const Body, rule: check.Rule) !usize {
    var report = try check.run(testing.allocator, b, .geometric);
    defer report.deinit(testing.allocator);
    var n: usize = 0;
    for (report.findings.items) |f| n += @intFromBool(f.severity == .failure and f.code == rule);
    return n;
}

test "check: a hole wound backwards is wound backwards, past its limit and as a needle with long sides within it" {
    // The review of find kv's fix: a hole within the sliver limit of no area is not
    // passed for its size alone. A triangle 2 wide and 1 high, and the needle of sides 1
    // and longer, its tip 1e-7 off the first side's line (5e-8 against a limit of 2e-5),
    // each wound backwards by its corners and by its curves alike: `loop_winding`; the
    // right way round, none
    for ([_][]const vec.Vec2{ &WIDE_HOLE, &NEEDLE_HOLE }) |hole| {
        for ([_]bool{ true, false }) |backwards| {
            errdefer std.debug.print("hole {any}, backwards {}\n", .{ hole, backwards });
            var b = try holedSheet(&HOLED_OUTER, hole, backwards, 0);
            defer b.deinit();
            try testing.expectEqual(@as(usize, @intFromBool(backwards)), try countRule(&b, .loop_winding));
        }
    }
}

test "check: a hole narrower than the zone whose side's line crosses it, its corners the right way round, is not wound backwards (find kv)" {
    // Find kv's hole (the locus_solids session on 5b18f1fc): a section's triangle, each
    // side on its face's trace within the tolerance of its corners (D28); its first side
    // on a line `KV_SIDE_SHIFT` into the hole. By its corners it runs the
    // right way round, by its curves the other: the lines' rounding, no fault. The hole
    // counterpart of gs's outer loop; with the side on its corners' line, none either
    var b = try holedSheet(&HOLED_OUTER, &KV_HOLE, false, KV_SIDE_SHIFT);
    defer b.deinit();
    try testing.expectEqual(0, try countRule(&b, .loop_winding));
    var on_corners = try holedSheet(&HOLED_OUTER, &KV_HOLE, false, 0);
    defer on_corners.deinit();
    try testing.expectEqual(0, try countRule(&on_corners, .loop_winding));
}

test "check: a face narrower than the zone holding a hole wound backwards is a sliver still" {
    // A strip 6e-6 wide with a hole within its own limit, wound backwards by its corners
    // and its curves: the face's area counts the hole the wrong way, its limit the hole's
    // perimeter, and the face is named a sliver either way round; backwards, the hole
    // wound backwards too
    for ([_]bool{ true, false }) |backwards| {
        errdefer std.debug.print("backwards {}\n", .{backwards});
        var b = try holedSheet(&STRIP_OUTER, &STRIP_HOLE, backwards, 0);
        defer b.deinit();
        try testing.expectEqual(1, try countRule(&b, .sliver_face));
        try testing.expectEqual(@as(usize, @intFromBool(backwards)), try countRule(&b, .loop_winding));
    }
}

/// A triangle over a unit base whose area is `zones` zones times half its perimeter, times
/// `scale`, turned by `turn` about the origin, mirrored first or not, `far` off, its outline
/// begun at corner `start`; the finding its sheet at `t` is refused with, null for made.
fn tiedTriangle(zones: f64, scale: f64, turn: f64, mirrored: bool, far: f64, start: usize, t: Tolerance) !?check.Rule {
    const zone = zones * tol.zone;
    var h = 2 * zone;
    // Its area, h/2, is the zone times half of 1 + 2·√(1/4 + h²)
    for (0..8) |_| h = zone * (1 + 2 * @sqrt(0.25 + h * h));
    const drawn = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 0.5, if (mirrored) -h else h } };
    var corners: [3]vec.Vec2 = undefined;
    for (0..3) |i| {
        const k = (start + i) % 3;
        const p = drawn[if (mirrored) 2 - k else k];
        corners[i] = .{ scale * (p[0] * @cos(turn) - p[1] * @sin(turn) + far), scale * (p[0] * @sin(turn) + p[1] * @cos(turn) - far) };
    }
    var edges: [3]@import("../construct/primitives.zig").OutlineEdge = undefined;
    for (&edges, 0..) |*e, i| e.* = .{ .a = corners[i], .b = corners[(i + 1) % 3] };
    return outlineRefusal(&edges, t);
}

/// A disc of radius `zones` zones in two arcs, the seam's point at `turn` and the second
/// `sweep` round from it, `far` off; as `tiedTriangle`.
fn tiedDisc(zones: f64, turn: f64, sweep: f64, far: f64, t: Tolerance) !?check.Rule {
    const r = zones * t.zone;
    const c: vec.Vec2 = .{ far * t.zone / tol.zone, 0 };
    const a: vec.Vec2 = .{ c[0] + r * @cos(turn), c[1] + r * @sin(turn) };
    const b: vec.Vec2 = .{ c[0] + r * @cos(turn + sweep), c[1] + r * @sin(turn + sweep) };
    return outlineRefusal(&.{
        .{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = true } },
        .{ .a = b, .b = a, .arc = .{ .c = c, .r = r, .ccw = true } },
    }, t);
}

/// What the sheet of one outline is refused with, always as too small (`Degenerate`); null
/// where it is made.
fn outlineRefusal(edges: []const @import("../construct/primitives.zig").OutlineEdge, t: Tolerance) !?check.Rule {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = @import("../construct/primitives.zig").outlines(testing.allocator, t, &.{edges}, &diag) catch |err| {
        try testing.expectEqual(error.Degenerate, err);
        return diag.first().?.code;
    };
    sheet.deinit();
    return null;
}

test "check: a face the zone wide to rounding is refused at the tolerance, by its turn, mirror, first corner, seam, scale and place alike (finds nr, no)" {
    // By the plain comparison the triangle was made in 120 of 240 turns and a sliver in the
    // others, and a disc of a radius of one zone and an ulp made or a sliver by its seam
    for (TIE_WIDTHS) |width| for ([_]f64{ 1, 100, 0.01 }) |scale| for (TIE_FAR) |far| for (0..TIE_TURNS) |k| {
        // A thousand units out the band is wider than a millionth of the zone
        const want: ?check.Rule = if (far > 1) .at_tolerance else width.code;
        const turn = TIE_STEP * @as(f64, @floatFromInt(k));
        errdefer std.debug.print("{d} zones wide, scale {d}, {d} off, turn {d}\n", .{ width.zones, scale, far, k });
        const t = tol.scaled(scale);
        for ([_]bool{ false, true }) |mirrored| try testing.expectEqual(want, try tiedTriangle(width.zones, scale, turn, mirrored, far, k % 3, t));
        for ([_]f64{ std.math.pi, 2.6 }) |sweep| try testing.expectEqual(want, try tiedDisc(width.zones, turn, sweep, far, t));
    };
}

test "check: an outer loop run backwards at the sliver rule's limit is a sliver and not wound backwards, in every turn" {
    // Within the limit its sign is no sense (find gs), at it to rounding too: the windings
    // read the sliver rule's own verdict
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (0..TIE_TURNS) |k| {
        errdefer std.debug.print("turn {d}: {f}\n", .{ k, diag });
        const turn = TIE_STEP * @as(f64, @floatFromInt(k));
        const h = 2 * tol.zone * (1 + 2 * tol.zone * 2 * tol.zone);
        const p = [_]vec.Vec2{ .{ 0, 0 }, .{ @cos(turn), @sin(turn) }, .{ 0.5 * @cos(turn) - h * @sin(turn), 0.5 * @sin(turn) + h * @cos(turn) } };
        const edges = [_]@import("../construct/primitives.zig").OutlineEdge{ .{ .a = p[0], .b = p[1] }, .{ .a = p[1], .b = p[2] }, .{ .a = p[2], .b = p[0] } };
        var b = try @import("../construct/primitives.zig").outlines(testing.allocator, Tolerance.fromZone(GS_BUILD_ZONE), &.{&edges}, &diag);
        defer b.deinit();
        b.tol = tol;
        try testing.expectEqual(1, try countRule(&b, .at_tolerance));
        b.face(types.FaceIndex.of(0)).same_sense = !b.face(types.FaceIndex.of(0)).same_sense;
        try testing.expectEqual(0, try countRule(&b, .loop_winding));
        try testing.expectEqual(1, try countRule(&b, .sliver_face));
    }
}

test "check: a hole wound backwards by its curves alone at its limit to rounding is refused at the tolerance, neither passed nor a fault" {
    // A hole as find kv's (`TIE_HOLE`), its first side's line moved until the hole, the right way round by its
    // corners, is as wide the other way by its curves as the rule passes: the last it does not
    // name as wound backwards is at the tolerance, the body too small and not invalid
    var passed, var named = TIE_SHIFTS;
    for (0..60) |_| {
        const middle = (passed + named) / 2;
        var b = try holedSheet(&HOLED_OUTER, &TIE_HOLE, false, middle);
        defer b.deinit();
        if (try countRule(&b, .loop_winding) == 0) passed = middle else named = middle;
    }
    try testing.expect(named != TIE_SHIFTS[1]);
    var b = try holedSheet(&HOLED_OUTER, &TIE_HOLE, false, passed);
    defer b.deinit();
    var report = try check.run(testing.allocator, &b, .geometric);
    defer report.deinit(testing.allocator);
    try testing.expectEqual(check.Rule.at_tolerance, report.refusal().?.code);
    try testing.expectEqual(error.Degenerate, report.refusedAs(report.refusal().?));
    // Its mirror image is at its limit the right way round by its curves, and backwards by its
    // corners alone: no finding
    const within = passed + TIE_INWARD;
    for ([_]bool{ false, true }) |mirrored| {
        var tied = if (mirrored) try holedSheet(&HOLED_OUTER, &TIE_HOLE_MIRRORED, true, -within) else try holedSheet(&HOLED_OUTER, &TIE_HOLE, false, within);
        defer tied.deinit();
        try testing.expectEqual(@intFromBool(!mirrored), try countRule(&tied, .at_tolerance));
        try testing.expectEqual(0, try countRule(&tied, .loop_winding));
    }
    // The right way round by both readings a hole at its limit is no finding
    const h = 2 * tol.zone;
    var sound = try holedSheet(&HOLED_OUTER, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 0.5, h } }, false, 0);
    defer sound.deinit();
    var none = try check.run(testing.allocator, &sound, .geometric);
    defer none.deinit(testing.allocator);
    try testing.expect(none.ok());
}

test "check: a hole whose corners lie on one line to rounding, wound backwards by its curves within its limit, runs neither way" {
    // Its corners measure nothing to rounding (`cornerMeasure`'s `none`), a sign of no
    // sense: the hole is the lines' rounding, though its curves and its corners read it
    // the same way round
    var b = try holedSheet(&HOLED_OUTER, &FLAT_HOLE, true, FLAT_SIDE_SHIFT);
    defer b.deinit();
    try testing.expectEqual(0, try countRule(&b, .loop_winding));
}

/// `HOLED_OUTER` with a lens hole, a sheet: the chord from (-1, 0) to (1, 0) and an arc
/// over it `LENS_BUILT_SAGITTA` high, then the arc's circle made the one through the
/// chord's ends `sagitta` high, the same way round; given as an ellipse of equal axes when
/// `as_ellipse`; its face turned over when `flipped` (every loop then wound backwards).
/// The caller frees it; `hole` is its hole's loop.
fn lensSheet(sagitta: f64, as_ellipse: bool, flipped: bool, hole: *types.LoopIndex) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const built_r = (1 + LENS_BUILT_SAGITTA * LENS_BUILT_SAGITTA) / (2 * LENS_BUILT_SAGITTA);
    const outer = [_]primitives.OutlineEdge{
        .{ .a = HOLED_OUTER[0], .b = HOLED_OUTER[1] },
        .{ .a = HOLED_OUTER[1], .b = HOLED_OUTER[2] },
        .{ .a = HOLED_OUTER[2], .b = HOLED_OUTER[3] },
        .{ .a = HOLED_OUTER[3], .b = HOLED_OUTER[0] },
    };
    const lens = [_]primitives.OutlineEdge{
        .{ .a = .{ -1, 0 }, .b = .{ 1, 0 } },
        .{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = .{ .c = .{ 0, LENS_BUILT_SAGITTA - built_r }, .r = built_r, .ccw = true } },
    };
    var b = try primitives.outlines(testing.allocator, tol, &.{ &outer, &lens }, &diag);
    errdefer b.deinit();
    try testing.expectEqual(1, b.faces.items.len);
    var loops = traverse_mod.Loops.init(&b, types.FaceIndex.of(0));
    _ = (try loops.next()).?;
    hole.* = (try loops.next()).?;
    const r = (1 + sagitta * sagitta) / (2 * sagitta);
    var arcs: usize = 0;
    var it = traverse_mod.Coedges.init(&b, hole.*);
    while (try it.next()) |c| {
        const e = b.edge(b.coedge(c).edge);
        if (b.geometry.curve(e.curve) != .circle) continue;
        arcs += 1;
        const was = b.geometry.curve(e.curve).circle;
        const circle: curves.Circle = .{ .c = .{ 0, sagitta - r, 0 }, .x = was.x, .y = was.y, .r = r };
        const angle = struct {
            fn of(k: curves.Circle, p: Vec3) f64 {
                const d = vec.sub(p, k.c);
                return std.math.atan2(vec.dot(d, k.y), vec.dot(d, k.x));
            }
        }.of;
        e.t0 = angle(circle, b.point(e.start));
        e.t1 = angle(circle, b.point(e.end));
        while (e.t1 <= e.t0) e.t1 += 2 * std.math.pi;
        try testing.expect(e.t1 - e.t0 < std.math.pi);
        e.curve = if (as_ellipse)
            try b.geometry.addEllipse(b.allocator, .{ .c = circle.c, .x = circle.x, .y = circle.y, .a = r, .b = r })
        else
            try b.geometry.addCircle(b.allocator, circle);
    }
    try testing.expectEqual(1, arcs);
    if (flipped) b.face(types.FaceIndex.of(0)).same_sense = !b.face(types.FaceIndex.of(0)).same_sense;
    return b;
}

/// How many times the checker finds loop `l` of `b` wound backwards, at level 1.
fn windingsOf(b: *const Body, l: types.LoopIndex) !usize {
    var report = try check.run(testing.allocator, b, .geometric);
    defer report.deinit(testing.allocator);
    var n: usize = 0;
    for (report.findings.items) |f| n += @intFromBool(f.severity == .failure and f.code == .loop_winding and f.entity.kind == .loop and f.entity.index == @backingInt(l));
    return n;
}

test "check: a lens hole within its limit is read by its arc's segment, wound backwards only when it is, and an ellipse's by its curve alone" {
    // The review of find kv's fix: a lens of a chord and an arc 6e-6 high, within its
    // limit. Its corners are the chord's two ends: by them it measures nothing but its
    // arc's segment (`cornerMeasure`), which reads it the way its curves do, the right
    // way round and, the face turned over, backwards (`loop_winding`). Its arc given as
    // an ellipse of equal axes, whose bulge no chord reads, is judged by its curves alone:
    // backwards turned over, and never passed for a corner polygon of no area
    for ([_]bool{ false, true }) |as_ellipse| for ([_]bool{ false, true }) |flipped| {
        errdefer std.debug.print("ellipse {}, turned over {}\n", .{ as_ellipse, flipped });
        var hole: types.LoopIndex = undefined;
        var b = try lensSheet(LENS_SAGITTA, as_ellipse, flipped, &hole);
        defer b.deinit();
        try testing.expectEqual(@as(usize, @intFromBool(flipped)), try windingsOf(&b, hole));
    };
}

test "check: find kv's hole with a side given as a spline or an ellipse is read by its corners as with a line, wound backwards by its curves alone and not named (find qi)" {
    for ([_]bool{ false, true }) |backwards| {
        errdefer std.debug.print("backwards by its corners too {}\n", .{backwards});
        var b = try holedSheet(&HOLED_OUTER, if (backwards) &WIDE_HOLE else &KV_HOLE, backwards, if (backwards) 0 else KV_SIDE_SHIFT);
        defer b.deinit();
        const hole = b.loop(b.face(types.FaceIndex.of(0)).first_loop).next_in_face;
        var it = traverse_mod.Coedges.init(&b, hole);
        while (try it.next()) |c| {
            const e = b.edge(b.coedge(c).edge);
            const curve = b.geometry.curve(e.curve);
            var points: [2]vec.Vec4 = undefined;
            for (&points, [_]f64{ e.t0, e.t1 }) |*q, t| q.* = vec.weighted(curve.eval(t), 1);
            e.curve = try b.geometry.addNurbsCurve(b.allocator, .{ .degree = 1, .knots = &.{ e.t0, e.t0, e.t1, e.t1 }, .points = &points });
        }
        try testing.expectEqual(@intFromBool(backwards), try countRule(&b, .loop_winding));
    }
}

test "check: a hole by the rim of an ellipse is in its outer loop, and one in a round hole is in another, where four chords a side say neither (find qi)" {
    const primitives = @import("../construct/primitives.zig");
    // An eighth of a half turn along, where the chords of four samples a half lie 0.924 out
    const u = std.math.pi / 8.0;
    for ([_]bool{ false, true }) |in_hole| for ([_]bool{ false, true }) |oval| for ([_]f64{ 0.95, 1, 1.05 }) |out| {
        errdefer std.debug.print("in a hole {}, an ellipse {}, {d} out\n", .{ in_hole, oval, out });
        // At 1 the triangle is outside the rim but for the corner its loop starts at, which an
        // ellipse's rim holds to rounding (find st)
        if (out == 1 and !oval) continue;
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const disc: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true };
        const round = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = disc }, .{ .a = .{ -1, 0 }, .b = .{ 1, 0 }, .arc = disc } };
        // Built where the even-odd rule makes it a hole of the face, then moved
        const built: vec.Vec2 = if (in_hole) .{ 2, 2 } else .{ 0, 0 };
        const corners = [3]vec.Vec2{ built, .{ built[0] + 0.01, built[1] }, .{ built[0], built[1] + 0.01 } };
        const small = [_]primitives.OutlineEdge{ .{ .a = corners[0], .b = corners[1] }, .{ .a = corners[1], .b = corners[2] }, .{ .a = corners[2], .b = corners[0] } };
        const square = [_]primitives.OutlineEdge{
            .{ .a = HOLED_OUTER[0], .b = HOLED_OUTER[1] },
            .{ .a = HOLED_OUTER[1], .b = HOLED_OUTER[2] },
            .{ .a = HOLED_OUTER[2], .b = HOLED_OUTER[3] },
            .{ .a = HOLED_OUTER[3], .b = HOLED_OUTER[0] },
        };
        var b = try primitives.outlines(testing.allocator, tol, if (in_hole) &.{ &square, &round, &small } else &.{ &round, &small }, &diag);
        defer b.deinit();
        try testing.expectEqual(1, b.faces.items.len);
        const away: Vec3 = .{ out * @cos(u) - built[0], out * @sin(u) - built[1], 0 };
        var loops = traverse_mod.Loops.init(&b, types.FaceIndex.of(0));
        while (try loops.next()) |l| {
            var it = traverse_mod.Coedges.init(&b, l);
            const moved = while (try it.next()) |c| {
                if (b.geometry.curve(b.edge(b.coedge(c).edge).curve) != .line or @abs(b.point(b.coedgeStart(c))[0]) > 3) break false;
            } else true;
            it = traverse_mod.Coedges.init(&b, l);
            while (try it.next()) |c| {
                const e = b.edge(b.coedge(c).edge);
                if (moved) {
                    if (vec.distance(b.point(b.coedgeStart(c)), .{ built[0], built[1], 0 }) == 0) b.loops.items[@backingInt(l)].first = c;
                    const at = b.vertex(b.coedgeStart(c)).point;
                    b.geometry.points.items[@backingInt(at)] = vec.add(b.geometry.point(at), away);
                    const line = &b.geometry.lines.items[e.curve.index];
                    line.o = vec.add(line.o, away);
                } else if (oval and e.curve.kind == .circle) {
                    const circle = b.geometry.curve(e.curve).circle;
                    e.curve = try b.geometry.addEllipse(b.allocator, .{ .c = circle.c, .x = circle.x, .y = circle.y, .a = circle.r, .b = circle.r });
                }
            }
        }
        var report = try check.run(testing.allocator, &b, .global);
        defer report.deinit(testing.allocator);
        var named: usize = 0;
        for (report.findings.items) |f| if (f.severity == .failure) {
            try testing.expectEqual(check.Rule.hole_outside_outer, f.code);
            named += 1;
        };
        const sound = if (in_hole) out >= 1 else out < 1;
        try testing.expectEqual(@intFromBool(!sound), named);
    };
}

test "check: a vertex the zone from another to rounding is refused at the tolerance, the body too small and no fault, however it is turned (find ri)" {
    for (0..8) |k| for (VERTEX_SHARES) |share| {
        errdefer std.debug.print("turned {d} eighths, {d} bands past the zone\n", .{ k, share });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const w = 0.8 * @as(f64, @floatFromInt(k));
        const along: vec.Vec2 = .{ @cos(w), @sin(w) };
        const across: vec.Vec2 = .{ -@sin(w), @cos(w) };
        var corners = [4]vec.Vec2{ .{ VERTEX_FAR, 0 }, .{ VERTEX_FAR, 1 }, .{ VERTEX_FAR - 1, 1 }, .{ VERTEX_FAR - 1, 0 } };
        for (&corners) |*q| {
            const x, const y = q.*;
            q.* = .{ x * along[0] + y * across[0], x * along[1] + y * across[1] };
        }
        var b = try @import("../construct/primitives.zig").polygon(testing.allocator, tol, &corners, &diag);
        defer b.deinit();
        const off = tol.zone + share * canonical.roundingAt(VERTEX_FAR);
        const step = vec.scale2(vec.sub2(across, along), off / std.math.sqrt2);
        const v = try b.addVertex(.{ .point = try b.geometry.addPoint(b.allocator, .{ corners[0][0] + step[0], corners[0][1] + step[1], 0 }) });
        const f = types.FaceIndex.of(0);
        b.loop(b.face(f).first_loop).next_in_face = try b.addLoop(.{ .face = f, .vertex = v });
        var report = try check.run(testing.allocator, &b, .geometric);
        defer report.deinit(testing.allocator);
        if (share > 1) {
            try testing.expect(report.ok());
            continue;
        }
        const found = report.refusal().?;
        try testing.expectEqual(if (share < -1) diagnostics.Code.vertices_too_close else .at_tolerance, found.code);
        try testing.expectEqual(.vertex, found.entity.kind);
        try testing.expectEqual(error.Degenerate, report.refusedAs(found));
        if (share >= -1) try testing.expect(std.mem.startsWith(u8, found.label, "the distance between two vertices, the zone,"));
    };
}

/// The findings of `body` at the geometric level by an edge's distance off its face, null where
/// it passes; any other finding is an error.
fn offFaceFindings(body: *const Body) !?usize {
    var report = try check.run(testing.allocator, body, .geometric);
    defer report.deinit(testing.allocator);
    if (report.ok()) return null;
    for (report.findings.items) |f| try testing.expectEqual(check.Rule.edge_off_surface, f.code);
    return report.findings.items.len;
}

/// The body with every edge's record of how far it lies off its faces set to `off`.
fn withRecords(body: *Body, off: f64) *Body {
    for (body.edges.items) |*e| e.off_face = off;
    return body;
}

test "check: an edge off its face is held to what was recorded of it and the rounding, not to the tolerance, in every placement: a line and a circle off a plane, circles off a cylinder (the sister rule of an edge's ends)" {
    const primitives = @import("../construct/primitives.zig");
    const transform = @import("../construct/transform.zig");
    const band = canonical.largestBand(tol);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 3, 2, 1, false, &diag);
    defer box.deinit();
    var can = try primitives.cylinder(testing.allocator, tol, 3, 1, false, &diag);
    defer can.deinit();
    const Bend = enum { box_top, can_top, can_side };
    for (test_moves.MOVES) |move| for ([_]Bend{ .box_top, .can_top, .can_side }) |bend| {
        // Off by half the band and by two, and by a part of the zone, on no record, and on one a
        // band and a half short, half a band short, and whole
        for ([_]f64{ 0.5 * band, 2 * band, 0.3 * tol.zone }) |off| for ([_]f64{ off, 1.5 * band, 0.5 * band, 0 }) |short| {
            const known = @max(off - short, 0);
            errdefer std.debug.print("{t}, {s}: off {e}, recorded {e}\n", .{ bend, move.name, off, known });
            var body = try transform.transform(testing.allocator, if (bend == .box_top) &box else &can, &move.affine, .{}, &diag);
            defer body.deinit();
            switch (bend) {
                .box_top, .can_top => for (body.geometry.planes.items) |*plane| {
                    const top = move.affine.point(.{ 0, 0, 1 });
                    if (@abs(plane.height(top)) > 0.5 or @abs(plane.height(move.affine.point(.{ 1, 1, 1 }))) > 0.5) continue;
                    if (@abs(plane.height(move.affine.point(.{ 1, 0, 1 }))) > 0.5) continue;
                    plane.frame.origin = vec.addScaled(plane.frame.origin, plane.frame.z, off);
                },
                .can_side => body.geometry.cylinders.items[0].r += off,
            }
            const found = try offFaceFindings(withRecords(&body, known));
            try testing.expectEqual(off - known <= band, found == null);
        };
    };
}

test "check: a record of how far an edge lies off its face is no licence past the tolerance, and a body's own fault is named before an unrecorded distance" {
    const primitives = @import("../construct/primitives.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 3, 2, 1, false, &diag);
    defer box.deinit();
    for (box.geometry.planes.items) |*plane| if (plane.frame.origin[2] == 1) {
        plane.frame.origin[2] += 1.5 * tol.xsect;
    };
    try testing.expect((try offFaceFindings(withRecords(&box, 2 * tol.xsect))) != null);
    // Less off, and an edge's end off its vertex besides: that first
    for (box.geometry.planes.items) |*plane| if (plane.frame.origin[2] > 1) {
        plane.frame.origin[2] = 1 + 0.3 * tol.zone;
    };
    box.edges.items[0].t1 += 0.1;
    var report = try check.run(testing.allocator, withRecords(&box, 0), .geometric);
    defer report.deinit(testing.allocator);
    try testing.expectEqual(diagnostics.Code.vertex_off_curve, report.first().?.code);
    try testing.expectEqual(diagnostics.Code.edge_off_surface, report.findings.items[report.findings.items.len - 1].code);
}

test "check: a plane leaning from an edge's line is found by the line's end, past the checker's samples, and what a maker says of an edge is no more than it measures" {
    const primitives = @import("../construct/primitives.zig");
    const band = canonical.largestBand(tol);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // The top's plane through its corners at x = 0, `high` over those at x = 3
    const high = 0.4 * tol.zone;
    var box = try primitives.box(testing.allocator, tol, 3, 2, 1, false, &diag);
    defer box.deinit();
    for (box.geometry.planes.items) |*plane| {
        if (plane.frame.origin[2] != 1) continue;
        const z = vec.normalized(vec.Vec3{ -high / 3, 0, 1 }).?;
        const up: f64 = if (plane.frame.z[2] > 0) 1 else -1;
        plane.frame = geometry.Frame.init(.{ 0, 0, 1 }, vec.Y3, vec.scale(z, up));
    }
    // The last sample lies a fourteenth of the edge short of its end
    for ([_]f64{ 0.94 * high, high - 2 * band, high - band / 2, high }) |known| {
        errdefer std.debug.print("recorded {e} of {e}\n", .{ known, high });
        _ = withRecords(&box, known);
        // The edge up there wholly, which its samples tell of, recorded: the two leading up to it
        for (box.edges.items) |*e| {
            if (box.point(e.start)[0] == 3 and box.point(e.end)[0] == 3) e.off_face = high;
        }
        try testing.expectEqual(high - known <= band, (try offFaceFindings(&box)) == null);
    }
    // Said to lie on it, half as far off as it does, and farther
    for ([_]f64{ 0, high / 2, 2 * high }) |said| {
        try cover.coverBody(withRecords(&box, said), .declared, &diag);
        var most: f64 = 0;
        for (box.edges.items) |e| most = @max(most, e.off_face);
        try testing.expectApproxEqAbs(@min(said, high), most, 1e-15);
        try testing.expectEqual(said >= high, (try offFaceFindings(&box)) == null);
    }
}

test "cover: an edge's record is how far it lies off its face, not how far its pcurve lies beside it along the face, and is measured where it has no pcurve" {
    const primitives = @import("../construct/primitives.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const off = 0.3 * tol.zone;
    for ([_]bool{ false, true }) |beside| {
        var can = try primitives.cylinder(testing.allocator, tol, 3, 1, false, &diag);
        defer can.deinit();
        if (beside) {
            // Every pcurve turned about the axis by that much, its edges where they were
            for (can.geometry.lines2.items) |*l| l.o[0] += off / 3;
        } else {
            can.geometry.cylinders.items[0].r += off;
            for (can.coedges.items) |*c| c.pcurve = .none;
        }
        try cover.coverBody(&can, .accepted, &diag);
        var most: f64 = 0;
        for (can.edges.items) |e| most = @max(most, e.off_face);
        try testing.expectApproxEqAbs(if (beside) 0 else off, most, 1e-12);
    }
}

test "check: an edge split keeps on both its pieces the record of how far it lies off its faces" {
    const primitives = @import("../construct/primitives.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 3, 2, 1, false, &diag);
    defer box.deinit();
    for (box.geometry.planes.items) |*plane| if (plane.frame.origin[2] == 1) {
        plane.frame.origin[2] += 0.3 * tol.zone;
    };
    cover.tests.recordOff(&box);
    const split: types.EdgeIndex = for (box.edges.items, 0..) |e, i| {
        if (e.off_face > 0) break .of(i);
    } else unreachable;
    const e = box.edge(split).*;
    const t = (e.t0 + e.t1) / 2;
    const point = try box.geometry.addPoint(testing.allocator, box.geometry.curve(e.curve).eval(t));
    _ = try euler.mevSplitEdge(&box, e.coedge, t, point);
    try testing.expectEqual(null, try offFaceFindings(&box));
}

test "check: a face the zone wide to rounding and an edge the minimum feature size long are named by what is at its limit, not as lying near another entity (find nw)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const z = tol.zone;
    const legs = (2 + @sqrt(2.0)) * z;
    const narrow = [_][]const vec.Vec2{
        // Its area the zone times half its perimeter; two sides twice the zone long
        &.{ .{ 0, 0 }, .{ legs, 0 }, .{ 0, legs } },
        &.{ .{ 0, 0 }, .{ 2 * z, 0 }, .{ 2 * z, 1 }, .{ 0, 1 } },
    };
    for (narrow, [_][]const u8{ "the width of a face, the zone, is at a limit of the tolerance to within rounding", "the length of an edge, the minimum feature size, is at a limit of the tolerance to within rounding" }, 0..) |loop, want, i| {
        diag.clear();
        try testing.expectError(error.Degenerate, primitives.polygon(testing.allocator, tol, loop, &diag));
        const f = diag.first().?;
        try testing.expectEqual(check.Rule.at_tolerance, f.code);
        try testing.expectEqual(@as(@import("../diagnostics.zig").EntityKind, if (i == 0) .face else .edge), f.entity.kind);
        var buf: [@import("../diagnostics.zig").MAX_FINDING_BYTES]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "{f}", .{f});
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(std.mem.startsWith(u8, text, want));
        try testing.expect(std.mem.indexOf(u8, text, "another entity") == null);
    }
}

test "check: a loop with a spline side winds the way its whole curve does, wherever four samples of it fall" {
    // A C whose outline is one spline but for a short line: four samples of it all lie on the
    // inner side, which runs clockwise, and by them the sound face read as wound backwards and
    // its turned one passed
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try @import("../construct/test_bodies.zig").cSheet(testing.allocator, tol, &diag);
    defer sheet.deinit();
    for (test_moves.MOVES) |move| for ([_]bool{ false, true }) |flipped| {
        errdefer std.debug.print("{s}, turned over {}\n", .{ move.name, flipped });
        var b = try @import("../construct/transform.zig").transform(testing.allocator, &sheet, &move.affine, .{}, &diag);
        defer b.deinit();
        const face = b.face(types.FaceIndex.of(0));
        if (flipped) face.same_sense = !face.same_sense;
        try testing.expectEqual(@as(usize, @intFromBool(flipped)), try windingsOf(&b, face.first_loop));
    };
}

test "check: how far an arc lies off a plane is where it bulges, not at its ends" {
    // A disc's cap leaned about the line through its two vertices: its arcs leave the plane by up
    // to the radius times the angle, their ends by nothing
    var b = try @import("../construct/primitives.zig").cylinder(testing.allocator, tol, 2, 1, false, @constCast(&Diagnostics.init(testing.allocator)));
    defer b.deinit();
    const lean = 1e-7;
    var measured: usize = 0;
    for (b.coedges.items, 0..) |c, i| {
        const face = b.face(b.loop(c.loop).face);
        if (face.surface.kind != .plane) continue;
        const frame = &b.geometry.planes.items[face.surface.index].frame;
        const up = frame.z[2];
        frame.* = geometry.Frame.init(frame.origin, vec.X3, .{ 0, up * @sin(lean), up * @cos(lean) });
        try testing.expectApproxEqAbs(2 * lean, check.offFace(&b, .of(i)), 1e-3 * lean);
        measured += 1;
    }
    try testing.expectEqual(4, measured);
}

test "check: a strip of no length has no width" {
    try testing.expectEqual(0, check.stripWidth(0, 0));
    try testing.expectEqual(0.5, check.stripWidth(1, 4));
}

test "check: a loop with a side no rule can measure has no area, not one of nothing" {
    // A weight whose square is no number
    var b = try plate();
    defer b.deinit();
    const l = b.faces.items[0].first_loop;
    const e = b.edge(b.coedge(b.loop(l).first).edge);
    const points = [3]vec.Vec4{ vec.weighted(b.point(e.start), 1), .{ 1e200, 1e200, 0, 1e200 }, vec.weighted(b.point(e.end), 1) };
    try testing.expectApproxEqAbs(100, @abs(check.loopArea(&b, l, vec.Z3).?), 1e-9);
    e.curve = try b.geometry.addNurbsCurve(b.allocator, .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = &points });
    e.t0 = 0;
    e.t1 = 1;
    try testing.expectEqual(null, check.loopArea(&b, l, vec.Z3));
}

test "checker: a number of an edge or of its curve that is none is named, each of them" {
    for (0..4) |which| for ([_]f64{ std.math.nan(f64), std.math.inf(f64) }) |bad| {
        // A range that ends nowhere is the wrong way round too, and named so, at level 0
        if (which == 0 and std.math.isNan(bad)) continue;
        errdefer std.debug.print("number {d}, {d}\n", .{ which, bad });
        var b = try tetrahedron(testing.allocator);
        defer b.deinit();
        const e = &b.edges.items[0];
        switch (which) {
            0 => e.t1 = bad,
            1 => e.gap = bad,
            2 => e.off_face = bad,
            else => b.geometry.lines.items[e.curve.index].o[1] = bad,
        }
        try expectRule(&b, .geometric, .not_finite);
    };
}

test "checker: a loop of a vertex alone is no hole to place, at every level" {
    // A face mid-construction: the operators leave such a loop until an edge grows from it
    var b = try plate();
    defer b.deinit();
    const v = try b.addVertex(.{ .point = try b.geometry.addPoint(b.allocator, .{ 7, 7, 0 }) });
    const hole = b.loop(b.faces.items[0].first_loop).next_in_face;
    b.loop(hole).next_in_face = try b.addLoop(.{ .face = .of(0), .vertex = v });
    var report = try check.run(testing.allocator, &b, .global);
    defer report.deinit(testing.allocator);
    try testing.expect(report.ok());
}

test "checker: a UV box past a whole turn is named in either direction that turns, and not in one that has ends" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const turn = 2 * std.math.pi;
    var torus = try primitives.torus(testing.allocator, tol, 5, 2, &diag);
    defer torus.deinit();
    var sphere = try primitives.sphere(testing.allocator, tol, 2, &diag);
    defer sphere.deinit();
    var spline = try @import("../construct/test_bodies.zig").curveSheet(testing.allocator, tol, .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, .points = &.{ .{ 4, 0, 0, 1 }, .{ 3.5, 1, 0, 1 }, .{ 0.5, 1, 0, 1 }, .{ 0, 0, 0, 1 } } }, &diag);
    defer spline.deinit();
    // Each end of the box past the domain's by `past` of the zone: within an end at a seam's
    // limit, twice it, and together past a turn by more than the zone or not
    for ([_]struct { f64, bool }{ .{ 0.4, false }, .{ 1.5, true } }) |case| {
        const past, const wraps = case;
        for (0..2) |k| {
            var b = try torus.clone(testing.allocator);
            defer b.deinit();
            const box = &b.faces.items[0].uv_box;
            // The circles at the box's middle, half a turn round the tube: 3 across, and 2 round it
            const radius: f64 = if (k == 0) 3 else 2;
            if (k == 0) {
                box.min[1] = 0;
                box.max[1] = turn;
            }
            box.min[k] = -past * tol.zone / radius;
            box.max[k] = turn + past * tol.zone / radius;
            try testing.expectEqual(@intFromBool(wraps), try countRule(&b, .uv_box_wraps));
            try testing.expectEqual(0, try countRule(&b, .uv_box_outside_domain));
        }
        // Along a spline is none either, nor round it: an extrusion's side ends where its spline does
        var wall = try @import("../construct/sweep.zig").extrude(testing.allocator, &spline, .{ 0, 0, 1 }, .{}, &diag);
        defer wall.deinit();
        const side = for (wall.faces.items) |*f| {
            if (f.surface.kind == .extrusion) break f;
        } else unreachable;
        const surface = wall.geometry.surface(side.surface);
        const half = (side.uv_box.min[0] + side.uv_box.max[0]) / 2;
        const ends = [2]f64{ side.uv_box.min[0], side.uv_box.max[0] };
        side.uv_box.min[0] = ends[0] - past * tol.zone / vec.length(surface.sample(ends[0], 0).du);
        side.uv_box.max[0] = ends[1] + past * tol.zone / vec.length(surface.sample(ends[1], 0).du);
        // As fast at its ends as in its middle, or the zone is worth another width there
        try testing.expect(vec.length(surface.sample(half, 0).du) >= vec.length(surface.sample(ends[0], 0).du));
        try testing.expectEqual(0, try countRule(&wall, .uv_box_wraps));
        // From pole to pole is no turn
        var b = try sphere.clone(testing.allocator);
        defer b.deinit();
        const box = &b.faces.items[0].uv_box;
        box.min[1] = -std.math.pi / 2.0 - past * tol.zone / 2;
        box.max[1] = std.math.pi / 2.0 + past * tol.zone / 2;
        var report = try check.run(testing.allocator, &b, .global);
        defer report.deinit(testing.allocator);
        try testing.expect(report.ok());
    }
}

test "global rules: a pcurve off its edge by more than the tolerance at an end alone is named, and a coedge gone is not read" {
    // A seam's pcurve leaned about its middle: at the edge's end a twentieth past the tolerance, at
    // level 1's last sample, a seventh of half the edge in, a tenth within it
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]struct { f64, bool }{ .{ 1.05, true }, .{ 0.95, false } }) |case| for ([_]bool{ false, true }) |gone| {
        const off, const wrong = case;
        errdefer std.debug.print("{d} of the tolerance off, the coedge gone {}\n", .{ off, gone });
        var b = try @import("../construct/primitives.zig").cylinder(testing.allocator, tol, 1, 2, false, &diag);
        defer b.deinit();
        const at = for (b.coedges.items, 0..) |c, i| {
            if (!c.pcurve.isNone() and b.geometry.lines2.items[c.pcurve.index].d[0] == 0) break i;
        } else unreachable;
        const c = b.coedges.items[at];
        const line = b.geometry.lines2.items[c.pcurve.index];
        const leaned = try b.geometry.addLine2(b.allocator, .{ .o = .{ line.o[0] - off * tol.approx, line.o[1] }, .d = .{ off * tol.approx, 1 } });
        if (gone) {
            var other = c;
            other.pcurve = leaned;
            other.tombstone = true;
            try b.coedges.append(b.allocator, other);
        } else {
            b.coedges.items[at].pcurve = leaned;
        }
        var first = try check.run(testing.allocator, &b, .geometric);
        defer first.deinit(testing.allocator);
        try testing.expect(first.ok());
        var report = try check.run(testing.allocator, &b, .global);
        defer report.deinit(testing.allocator);
        try testing.expectEqual(if (wrong and !gone) @as(?check.Rule, .pcurve_off_edge) else null, if (report.first()) |f| f.code else null);
    };
}

test "geometric rules: a pcurve that leaves its face's box between its ends is named, its ends in it" {
    // A rim's pcurve bowed below the box, as far as the edge's own gap lets it lift off the rim
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]struct { f64, bool }{ .{ 1.2, true }, .{ 0.8, false } }) |case| {
        const bow, const wrong = case;
        var b = try @import("../construct/primitives.zig").cylinder(testing.allocator, tol, 1, 2, false, &diag);
        defer b.deinit();
        for (b.edges.items) |*e| e.gap = tol.zone;
        for (b.vertices.items) |*v| v.gap = tol.zone;
        const c = &b.coedges.items[0];
        const e = b.edge(c.edge);
        const line = b.geometry.lines2.items[c.pcurve.index];
        try testing.expectEqual(0, line.d[1]);
        // A parabola as deep as half its middle point
        const points = [3]Vec3{ .{ line.eval(e.t0)[0], 0, 1 }, .{ line.eval((e.t0 + e.t1) / 2)[0], -2 * bow * tol.zone, 1 }, .{ line.eval(e.t1)[0], 0, 1 } };
        c.pcurve = try b.geometry.addNurbs2(b.allocator, .{ .degree = 2, .knots = &.{ e.t0, e.t0, e.t0, e.t1, e.t1, e.t1 }, .points = &points });
        var report = try check.run(testing.allocator, &b, .geometric);
        defer report.deinit(testing.allocator);
        try testing.expectEqual(if (wrong) @as(?check.Rule, .pcurve_outside_box) else null, if (report.first()) |f| f.code else null);
    }
}

test "geometric rules: near an apex, but at no point of the surface, two pcurves join within the tolerance along the surface there" {
    // A cone cut a hundredth of its radius across: its edges record a gap of half the zone, and the
    // top rim's pcurve starts half the zone round it from the side's, fifty zones of the wide end
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const r = 0.01;
    for ([_]struct { f64, bool }{ .{ 0.5, false }, .{ 1.1, true } }) |case| {
        const zones, const wrong = case;
        var b = try @import("../construct/primitives.zig").cone(testing.allocator, tol, 1, r, 1, false, &diag);
        defer b.deinit();
        for (b.edges.items) |*e| e.gap = tol.zone;
        for (b.vertices.items) |*v| v.gap = tol.zone;
        // The pcurve of each side's rim up there
        for (b.coedges.items) |*c| {
            if (c.pcurve.isNone()) continue;
            const line = b.geometry.lines2.items[c.pcurve.index];
            if (line.d[1] != 0 or line.o[1] == 0) continue;
            const e = b.edge(c.edge);
            // Turned in from either end, inside the face's box
            const in = zones * tol.zone / r;
            const half = (e.t1 - e.t0) / 2;
            const middle = line.eval(e.t0 + half)[0];
            const d = line.d[0] * (half - in) / half;
            c.pcurve = try b.geometry.addLine2(b.allocator, .{ .o = .{ middle - d * (e.t0 + half), line.o[1] }, .d = .{ d, 0 } });
        }
        var report = try check.run(testing.allocator, &b, .geometric);
        defer report.deinit(testing.allocator);
        try testing.expectEqual(if (wrong) @as(?check.Rule, .pcurves_disjoint) else null, if (report.first()) |f| f.code else null);
    }
}

test "check: a hole its curves say bounds nothing is not named at its limit, whatever its corners measure" {
    // A strip a hair over the zone wide, its long sides' lines both along its middle: by its curves
    // it runs neither way, its area of their rounding, and by its corners it is as wide as the
    // rule passes, the right way round
    const w = tol.zone / (1 - tol.zone);
    var drawn: usize = 0;
    for (0..12) |k| {
        var b = try stripHole(w);
        defer b.deinit();
        const l = b.loop(b.faces.items[0].first_loop).next_in_face;
        const middle = w / 2;
        for (b.geometry.lines.items) |*line| {
            if (@abs(line.d[0]) > 0.5 and @abs(line.o[1]) < 1e-3) line.o[1] = if (line.o[1] < middle) middle else middle + (@as(f64, @floatFromInt(k)) - 6) * 2e-21;
        }
        const area = check.loopArea(&b, l, vec.Z3).?;
        if (!(area > 0)) continue;
        drawn += 1;
        errdefer std.debug.print("area {e}\n", .{area});
        var report = try check.run(testing.allocator, &b, .geometric);
        defer report.deinit(testing.allocator);
        for (report.findings.items) |f| if (f.code == .at_tolerance or f.code == .loop_winding) try testing.expect(f.entity.kind == .edge);
    }
    try testing.expect(drawn > 0);
}

/// A sheet 8 across with a hole from (0, 0) to (1, `w`), built at a finer tolerance.
fn stripHole(w: f64) !Body {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const hole = [_]vec.Vec2{ .{ 0, 0 }, .{ 0, w }, .{ 1, w }, .{ 1, 0 } };
    var b = try @import("../construct/primitives.zig").polygonsEvenOdd(testing.allocator, Tolerance.fromZone(GS_BUILD_ZONE), &.{ &HOLED_OUTER, &hole }, &diag);
    b.tol = tol;
    return b;
}

test "check: the numbers a body's features are computed from are its live curves' and surfaces', none of an entity gone or of a point's" {
    const far = 3e6;
    var box = try tetrahedron(testing.allocator);
    defer box.deinit();
    const own = check.computedAt(&box);
    try testing.expect(own < 100);
    // A line through a point far along it, and a plane by one far over it: where they are, and no
    // vertex is
    for ([_]enum { line, line_gone, line_point, plane, plane_gone }{ .line, .line_gone, .line_point, .plane, .plane_gone }) |case| {
        errdefer std.debug.print("{t}\n", .{case});
        var b = try box.clone(testing.allocator);
        defer b.deinit();
        switch (case) {
            .line, .line_gone, .line_point => {
                const line = try b.geometry.addLine(b.allocator, .{ .o = .{ far, 0, 0 }, .d = vec.X3 });
                var e = b.edges.items[0];
                e.curve = line;
                e.flags.tombstone = case == .line_gone;
                e.flags.degenerate = case == .line_point;
                _ = try b.addEdge(e);
            },
            .plane, .plane_gone => {
                const plane = try b.geometry.addPlane(b.allocator, .{ .frame = geometry.Frame.init(.{ far, 0, 0 }, vec.X3, vec.Z3) });
                var f = b.faces.items[0];
                f.surface = plane;
                f.flags.tombstone = case == .plane_gone;
                _ = try b.addFace(f);
            },
        }
        const size = check.computedAt(&b);
        if (case == .line or case == .plane) try testing.expect(size >= far) else try testing.expectEqual(own, size);
    }
}

test "geometric rules: an edge that runs the other arc of its circle, its ends where they were, is named, its faces' boxes the whole turn" {
    // On its curve, on its faces and in their boxes all the way; where it starts on the side, its
    // pcurve is a turn from its neighbours': a period apart, so nothing named it, and a cylinder
    // measured half its volume
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const turn = 2 * std.math.pi;
    var cylinder = try primitives.cylinder(testing.allocator, tol, 1, 2, false, &diag);
    defer cylinder.deinit();
    var cone = try primitives.cone(testing.allocator, tol, 2, 1, 3, false, &diag);
    defer cone.deinit();
    var apex = try primitives.cone(testing.allocator, tol, 2, 0, 3, false, &diag);
    defer apex.deinit();
    for ([_]*const Body{ &cylinder, &cone, &apex }) |body| for (body.edges.items, 0..) |was, i| {
        if (was.curve.kind != .circle or was.flags.degenerate) continue;
        var b = try body.clone(testing.allocator);
        defer b.deinit();
        for (b.faces.items) |*f| if (f.surface.kind != .plane) {
            f.uv_box.min[0] = 0;
            f.uv_box.max[0] = turn;
        };
        var sound = try check.run(testing.allocator, &b, .global);
        defer sound.deinit(testing.allocator);
        try testing.expect(sound.ok());
        const e = b.edge(.of(i));
        e.* = .{ .curve = was.curve, .t0 = was.t1, .t1 = was.t0 + turn, .start = was.end, .end = was.start, .coedge = was.coedge, .flags = was.flags, .regularity = was.regularity, .tag = was.tag };
        for (b.coedges.items) |*c| if (c.edge == types.EdgeIndex.of(i)) {
            c.same_sense = !c.same_sense;
        };
        var report = try check.run(testing.allocator, &b, .geometric);
        defer report.deinit(testing.allocator);
        try testing.expect(!report.ok());
    };
}

test "geometric rules: a pcurve that runs before the first knot of the spline its face is swept from is named, the face's volume asked with it" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const sweep = @import("../construct/sweep.zig");
    var spline = try poleSheet(&diag);
    defer spline.deinit();
    for ([_]bool{ false, true }) |turned| for ([_]f64{ -3, -0.5, 0.5, 3 }) |by| {
        errdefer std.debug.print("turned {any}, by {d}\n", .{ turned, by });
        var body = if (turned)
            try sweep.revolve(testing.allocator, &spline, vec.ZERO3, vec.Y3, 2, .{}, &diag)
        else
            try sweep.extrude(testing.allocator, &spline, .{ 0, 0, 1 }, .{}, &diag);
        defer body.deinit();
        for (body.coedges.items) |c| {
            const kind = body.face(body.loop(c.loop).face).surface.kind;
            if (kind == .extrusion) body.geometry.lines2.items[c.pcurve.index].o[0] += by;
            if (kind == .revolution) body.geometry.lines2.items[c.pcurve.index].o[1] += by;
        }
        var report = try check.run(testing.allocator, &body, .geometric);
        defer report.deinit(testing.allocator);
        try testing.expect(!report.ok());
    };
}

/// A sheet with a side on the y axis and one a spline from there, which starts slowly: its first
/// control points a twentieth apart. The caller frees it.
fn poleSheet(diag: *Diagnostics) !Body {
    const primitives = @import("../construct/primitives.zig");
    var sheet = try primitives.outlines(testing.allocator, tol, &.{&.{ .{ .a = .{ 0, 0 }, .b = .{ 3, 3 } }, .{ .a = .{ 3, 3 }, .b = .{ 0, 3 } }, .{ .a = .{ 0, 3 }, .b = .{ 0, 0 } } }}, diag);
    errdefer sheet.deinit();
    for (sheet.edges.items) |*e| {
        const a = sheet.point(e.start);
        const b = sheet.point(e.end);
        if (!(@abs(b[0] - a[0]) > 1 and @abs(b[1] - a[1]) > 1)) continue;
        const bend: Vec3 = .{ 0.05, 0, 0 };
        const up = a[0] == 0;
        const ends = if (up) [2]Vec3{ a, b } else [2]Vec3{ b, a };
        const points = [_]vec.Vec4{ .{ 0, 0, 0, 1 }, vec.weighted(bend, 1.5), .{ 3, 3, 0, 1 } };
        try testing.expectEqual(vec.ZERO3, ends[0]);
        const turned = [_]vec.Vec4{ points[2], points[1], points[0] };
        e.curve = try sheet.geometry.addNurbsCurve(testing.allocator, .{ .degree = 2, .knots = &.{ 0, 0, 0, 1, 1, 1 }, .points = if (up) &points else &turned });
        e.t0 = 0;
        e.t1 = 1;
    }
    return sheet;
}

test "structural rules: a coedge's pcurve and the curve a surface is swept from, past their tables, are named and not read" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const sweep = @import("../construct/sweep.zig");
    var spline = try poleSheet(&diag);
    defer spline.deinit();
    for ([_]bool{ false, true }) |turned| {
        var body = if (turned)
            try sweep.revolve(testing.allocator, &spline, vec.ZERO3, vec.Y3, 2, .{}, &diag)
        else
            try sweep.extrude(testing.allocator, &spline, .{ 0, 0, 1 }, .{}, &diag);
        defer body.deinit();
        var lost = try body.clone(testing.allocator);
        defer lost.deinit();
        for (lost.coedges.items) |*c| {
            if (!c.pcurve.isNone()) c.pcurve.index = 99;
        }
        try expectRule(&lost, .geometric, .index_out_of_range);
        const from = if (turned) &body.geometry.revolutions.items[0].curve else &body.geometry.extrusions.items[0].curve;
        from.index = 99;
        try expectRule(&body, .geometric, .index_out_of_range);
    }
}

test "geometric rules: a pole's or an apex's edge with no pcurve is named" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    for ([_]bool{ false, true }) |cone| {
        const whole = if (cone) try primitives.cone(testing.allocator, tol, 2, 0, 3, false, &diag) else try primitives.sphere(testing.allocator, tol, 2, &diag);
        defer @constCast(&whole).deinit();
        var poles: usize = 0;
        for (whole.coedges.items, 0..) |c, i| {
            if (!whole.edge(c.edge).flags.degenerate) continue;
            poles += 1;
            var body = try whole.clone(testing.allocator);
            defer body.deinit();
            body.coedges.items[i].pcurve = .none;
            try testing.expectEqual(1, try countRule(&body, .pcurve_missing));
        }
        try testing.expect(poles > 0);
    }
}

test "geometric rules: a curved face turned inside out is named with a pcurve of it lost too" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    const sweep = @import("../construct/sweep.zig");
    // Its side a cylinder about the axis the shell is measured from: no volume tells its sense
    var profile = try primitives.outlines(testing.allocator, tol, &.{&.{ .{ .a = .{ 1, 0 }, .b = .{ 3, 0 } }, .{ .a = .{ 3, 0 }, .b = .{ 3, 2 } }, .{ .a = .{ 3, 2 }, .b = .{ 1, 2 } }, .{ .a = .{ 1, 2 }, .b = .{ 1, 0 } } }}, &diag);
    defer profile.deinit();
    for ([_]f64{ 2, 2 * std.math.pi }) |angle| {
        var whole = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer whole.deinit();
        for (whole.coedges.items, 0..) |c, i| {
            const f = whole.loop(c.loop).face;
            if (whole.face(f).surface.kind != .cylinder) continue;
            for ([_]bool{ false, true }) |turned| {
                errdefer std.debug.print("angle {d}, coedge {d}, turned {any}\n", .{ angle, i, turned });
                var body = try whole.clone(testing.allocator);
                defer body.deinit();
                body.coedges.items[i].pcurve = .none;
                if (turned) body.face(f).same_sense = !body.face(f).same_sense;
                try testing.expectEqual(@intFromBool(turned), try countRule(&body, .loop_winding));
                var report = try check.run(testing.allocator, &body, .global);
                defer report.deinit(testing.allocator);
                try testing.expectEqual(!turned, report.ok());
            }
        }
    }
}

test "geometric rules: a pole's edge that is no circle but a point's width of a line, its one vertex within reach of both its ends, is a point" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const primitives = @import("../construct/primitives.zig");
    var body = try primitives.sphere(testing.allocator, tol, 2, &diag);
    defer body.deinit();
    // A file may hold one: a tenth of a zone long, past what an end may miss its vertex by along
    // its curve, which a point has no way along
    const long = 0.1 * tol.zone;
    for (body.edges.items) |*e| {
        if (!e.flags.degenerate) continue;
        const p = body.point(e.start);
        e.curve = try body.geometry.addNurbsCurve(testing.allocator, .{ .degree = 1, .knots = &.{ e.t0, e.t0, e.t1, e.t1 }, .points = &.{ .{ p[0] - long / 2, p[1], p[2], 1 }, .{ p[0] + long / 2, p[1], p[2], 1 } } });
    }
    var report = try check.run(testing.allocator, &body, .global);
    defer report.deinit(testing.allocator);
    if (report.first()) |f| std.debug.print("{t}\n", .{f.code});
    try testing.expect(report.ok());
}

test "geometric rules: a pole's pcurve off along a spline that runs slowest there by what its edge's gap says is no finding, though as much is far where the spline runs fastest" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var spline = try poleSheet(&diag);
    defer spline.deinit();
    var body = try @import("../construct/sweep.zig").revolve(testing.allocator, &spline, vec.ZERO3, vec.Y3, 2, .{}, &diag);
    defer body.deinit();
    const side = for (body.faces.items) |f| {
        if (f.surface.kind == .revolution) break f;
    } else return error.TestNoSplineFace;
    const surface = body.geometry.surface(side.surface);
    var poles: usize = 0;
    for (body.coedges.items) |c| {
        const e = body.edge(c.edge);
        if (!e.flags.degenerate or body.face(body.loop(c.loop).face).surface.kind != .revolution) continue;
        poles += 1;
        const line = &body.geometry.lines2.items[c.pcurve.index];
        // Half a zone there, over ten zones at the spline's other end
        const slow = vec.length(surface.sample(0, line.o[1]).dv);
        try testing.expect(slow * 20 < vec.length(surface.sample(0, side.uv_box.max[1]).dv));
        line.o[1] += 0.5 * tol.zone / slow;
        e.gap = tol.zone;
        body.vertex(e.start).gap = tol.zone;
    }
    try testing.expectEqual(1, poles);
    var report = try check.run(testing.allocator, &body, .global);
    defer report.deinit(testing.allocator);
    if (report.first()) |f| std.debug.print("{t}\n", .{f.code});
    try testing.expect(report.ok());
}
