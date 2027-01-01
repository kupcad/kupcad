//! The first three phases alone on two boxes overlapping at a corner, `a` from 0 to 2 on
//! each axis and `b` from 1 to 3, whose answers are counted by hand: the paves (merged
//! vertices, crossings, section segments), the fragments each face splits into, and their
//! classes; and on two boxes sharing a plane, the coplanar pairs and the same-domain
//! classes.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const transform = @import("../construct/transform.zig");
const mat = @import("../math/mat.zig");
const in_face = @import("../query/in_face.zig");
const pave = @import("pave.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const imprint = @import("imprint.zig");
const classify = @import("classify.zig");
const about_edge = @import("about_edge.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const helpers = @import("pipeline_test.zig");
const pipeline = @import("pipeline.zig");
const check = @import("../topology/check.zig");
const cover = @import("../topology/cover.zig");
const traverse = @import("../topology/traverse.zig");
const primitives = @import("../construct/primitives.zig");
const hull_mod = @import("../construct/hull.zig");
const test_moves = @import("../test_moves.zig");
const box = helpers.box;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
/// The pieces and points of the test of a distance and a middle taken whichever end comes
/// first (the audit of 2026-12-06, A5): points where the plain measure from either end, or
/// the middle, differs in the last bits.
const PIECE_ENDS_CASES = [_]struct { a: Vec3, b: Vec3, q: Vec3 }{
    .{ .a = .{ 1.2655215935191253, 3.829305112804116, 2.5040981967326554 }, .b = .{ 3.9491466728434585, 2.1260897182916056, 2.715627159940058 }, .q = .{ 0.23027582495053697, 1.8392729533825625, 0.6859830526577319 } },
    .{ .a = .{ 2.556744201392837, 3.2989788739498866, 1.9494218324417274 }, .b = .{ 1.7288062108300661, 0.31112951261263516, 3.865598052302835 }, .q = .{ 2.7100884170343846, 2.8290367108248806, 1.8079238851008952 } },
    .{ .a = .{ 0.29260202660614604, 0.4830273923837783, 0.690752076754009 }, .b = .{ 3.4838985060564522, 0.29982696884730803, 1.0256211824090717 }, .q = .{ 3.5958854777967355, 0.004366262620369376, 2.8057070627536094 } },
};
/// The probes of the test of a sample at the tolerance from a partner face's boundary to
/// rounding (find ec): the first the intersection tolerance outside the partner's side
/// x = 1, then one inside the partner, one outside it, or none; and whether the samples put
/// the fragment inside the partner.
const PROBE_AT: Vec3 = .{ 1 - 2e-5, 2, 1 };
/// The angles, in radians, of the test of two lines' closest points across the band where
/// `|d|²|e|² − (d·e)²` was rounding (the audit of 2026-12-07): under it, through it (1e-10 to
/// 1.2e-7) and above it; and the angles the cross product's rounding takes for parallel.
const NEAR_PARALLEL_ANGLES = [_]f64{ 1e-11, 1e-10, 1e-9, 1e-8, 1e-7, 1.2e-7, 1e-6 };
const PARALLEL_TO_ROUNDING_ANGLES = [_]f64{ 0, 1e-16, 1e-15 };
/// Where the lines cross along the first, from its start (`d` is 2 long): near its start,
/// in its middle, past its end; and where along the second.
const CROSSING_ALONG = [_]f64{ 0x1p-10, 1, 6 };
const SECOND_ALONG = [_]f64{ 0x1p-10, 0.5, 3 };
const PROBE_CASES = [_]struct { next: ?Vec3, inside: bool }{
    .{ .next = .{ 2, 2, 1 }, .inside = true },
    .{ .next = .{ 0.5, 0.5, 1 }, .inside = false },
    .{ .next = null, .inside = false },
};
/// The rigid moves the probes and their boxes are taken through: a turn and a shift, and
/// the solids fuzzer's far move to 3e5.
const PROBE_MOVES = [_]struct { axis: Vec3, angle: f64, shift: Vec3 }{
    .{ .axis = .{ 0, 0, 1 }, .angle = 0, .shift = .{ 0, 0, 0 } },
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.3, .shift = .{ 0.5, -1, 2 } },
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.014142253476507214, .shift = .{ 1e5, -2e5, 3e5 } },
};
/// The paves' canary's misread, by find gm's distances at the tests' zone: the box's front
/// bottom edge along x put on a line `CANARY_LINE_OFF` (y, z) off its ends (a run joined on
/// one of its edges' lines, D28), and a hull's corner at `CANARY_CORNER`, beyond the
/// edge's reach of its segment (2.5e-5) and within it of its line (1.4e-5); the hull runs
/// from the corner to `CANARY_HULL`, away from the box, its faces at the corner steep to
/// the edge. `CANARY_APART`: the corner beyond reach of both (3.1e-5 and 2.3e-5); then
/// `CANARY_AT_REACH`, the line's reach from it exactly (D27).
const CANARY_LINE_OFF = [2]f64{ -1.5e-5, 0 };
const CANARY_CORNER: Vec3 = .{ 1, -2.2e-5, -1.2e-5 };
const CANARY_APART: Vec3 = .{ 1, -2.2e-5, -2.2e-5 };
const CANARY_AT_REACH: Vec3 = .{ 1, -1.5e-5, -2e-5 };
const CANARY_HULL = [_]Vec3{ .{ 1.15, -0.5, 0.26 }, .{ 0.7, -0.5, 0 }, .{ 1.15, -0.5, -0.26 } };
/// A crossing edge–face makes on a corner's edge, within reach of the corner's other edge
/// by that edge's gap alone (finds gt and gu): a hull's corner at the
/// origin `CROSSING_DEPTH` under a box's bottom, its edge up to the box crossing the bottom
/// at (0, −`across`, the depth), its edge to `along` (whose corner there carries a gap of
/// `CROSSING_GAP`) beyond reach of the crossing by its line and within reach and the gap
/// of its segment, and its third corner `CROSSING_THIRD`, its edge and its face with the
/// edge to `along` beyond reach of the crossing. The crossing's foot on the edge to `along`
/// in that edge's end strip (refused, `edge_too_short`), past it (a pave of the edge;
/// then within reach of two faces of the hull, by their edges, that meet nowhere near it,
/// `below_feature_size`), or the crossing beyond reach and the gap (neither: made).
const CROSSING_DEPTH: f64 = 2.2e-5;
const CROSSING_GAP: f64 = 5e-6;
const CROSSING_THIRD: Vec3 = .{ -1, 0.3, -0.6 };
const CROSSING_CASES = [_]struct { across: f64, along: Vec3, outcome: enum { strip, paved, apart } }{
    // 2.32e-5 from the edge, its foot 1.07e-5 along it
    .{ .across = 1.3e-5, .along = .{ 0.42, -0.9, -0.05 }, .outcome = .strip },
    // 2.30e-5 from the edge, its foot 2.51e-5 along it
    .{ .across = 2.6e-5, .along = .{ 0.26, -0.97, 0 }, .outcome = .paved },
    // 2.68e-5 from the edge
    .{ .across = 1.7e-5, .along = .{ 0.7, -0.7, -0.2 }, .outcome = .apart },
};
/// A pair at an edge's reach to rounding square to a side of the edge's box in the paves'
/// trees (the edge matrix's gapped-edge family): the box `BAND_BOX` from the origin, the
/// far corner of its front's top edge (along x) carrying `BAND_EDGE_GAP`, so the edge
/// reaches the tolerance and that gap; a hull's corner that reach from the edge's middle
/// (`BAND_ALONG`) along `way`, and `BAND_PAST` more (within D27's band at the solids' size,
/// 4: 5.7e-14), its body going on along `toward`; or a hull's face crossing the box's
/// upright front edge, or its top's side edge, at the corner without a gap, that reach from
/// the edge (the crossing rounded an ulp past the box's side), the face sloped off square
/// to the edge by `normal`, the hull on the side away from the corner.
const BAND_BOX: Vec3 = .{ 4, 4, 2 };
const BAND_ALONG = 2;
const BAND_EDGE_GAP: f64 = 5e-6;
const BAND_PAST: f64 = 2e-14;
const BAND_CORNERS = [_]struct { way: Vec3, toward: Vec3 }{
    .{ .way = .{ 0, -1, 0 }, .toward = .{ 0, -1, 1 } },
    .{ .way = .{ 0, 1, 0 }, .toward = .{ 0, 1, 1 } },
    .{ .way = .{ 0, 0, 1 }, .toward = .{ 0, -1, 1 } },
    .{ .way = .{ 0, 0, -1 }, .toward = .{ 0, -1, -1 } },
    // Along the bisector, well inside the box: refused before the trees reached the band
    .{ .way = .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 }, .toward = .{ 0, -1, 1 } },
};
const BAND_CROSSINGS = [_]struct { way: Vec3, normal: Vec3 }{
    .{ .way = .{ 0, 0, -1 }, .normal = .{ 0.3, 0.3, 1 } },
    .{ .way = .{ 0, 1, 0 }, .normal = .{ -0.3, 1, 0.3 } },
};
/// A box 4×4×2 whose top's plane record lies `lift` over its edges, the gaps grown over it
/// (`cover.coverBody`), and a tetrahedron's apex `LIFTED_APEX_UP` over that plane, inside
/// the top (`LIFTED_APEX_AT`), its base well over the box: by the checker the plane may lie
/// the tolerance and an edge's gap off the face's edges, 3e-5, so with the lift past 2.1e-5
/// the apex lies past twice the tolerance from the edges' box. Lifts within it and
/// past it; and the apex `LIFTED_APEX_PAST` over the plane, past the reach (its gap is
/// none), never on the top: the box prunes, the reach decides.
const LIFTS = [_]f64{ 0, 0.5e-5, 1.5e-5, 2.2e-5, 2.5e-5 };
const LIFTED_APEX_UP: f64 = 1.9e-5;
const LIFTED_APEX_PAST: f64 = 2.1e-5;
const LIFTED_APEX_AT = [2]f64{ 2, 2 };
const LIFTED_BASE = [_]Vec3{ .{ 1, 1, 3 }, .{ 3, 1, 3 }, .{ 2, 3, 3 } };
/// The same box with its top's plane record turned about the line x + y = 4 on it, its
/// corner at the origin `TILTED_CORNER` of the checker's limit over its edges (the
/// tolerance, every gap none) and the far corner as far under: the checker samples an
/// edge at the middles of seven equal parts, the nearest 1/14 of the edge from the corner,
/// so it passes up to 14/13 of the limit, where the corner is past the limit and the
/// limit's 7/6 bounds it (`bbox.Held.offSurface`). A tetrahedron's apex `TILTED_APEX_UP`
/// over that plane near the corner (`TILTED_APEX_AT`), its base out past the corner over
/// the box.
const TILTED_CORNER: f64 = 1.07;
const TILTED_APEX_UP: f64 = 1.9e-5;
const TILTED_APEX_AT = [2]f64{ 0.01, 0.01 };
const TILTED_BASE = [_]Vec3{ .{ -0.5, -0.5, 3 }, .{ 0.6, -0.3, 3 }, .{ -0.3, 0.6, 3 } };
/// Three merged vertices whose farthest pairs tie (`pave.lineThroughPoints`): a corner at
/// the origin, a vertex (gap 0) at (`TIED_ALONG`, `TIED_ACROSS`) and a crossing
/// (`TIED_CROSSING_GAP`) at (`TIED_ALONG` + shift, −`TIED_ACROSS`), the two 2.5e-5(1 + 4e-6)
/// apart, past the welding distance 2.5e-5. The crossing lies 2.5e-5(1 − 4e-6) off the
/// line from the corner to the other, within its reach; the other as far off the line to
/// the crossing, past its own reach 2e-5. The shifts: an exact tie, ulps of `TIED_ALONG`
/// either way, 1e-9 either way, each the longest pair to rounding.
const TIED_ALONG: f64 = 3.125e-3;
const TIED_ACROSS: f64 = 1.25e-5 * (1 + 4e-6);
const TIED_CROSSING_GAP: f64 = 5e-6;
const TIED_ULPS = [_]f64{ 0, 1, -1, 4, -4 };
const TIED_SHIFTS = [_]f64{ 1e-9, -1e-9 };
/// Three merged vertices whose two farthest pairs tie and both hold (the review of B2): a
/// corner at the origin, two vertices without gaps at (`MADE_ALONG` + shift,
/// ±`MADE_ACROSS`), 2.0002e-5 apart, past the welding distance 2e-5, each 1.9903e-5 off
/// the line from the corner to the other, within the tolerance: one line, the two spans
/// 0.2 rad apart. The shifts of the second as `TIED_ULPS` and `TIED_SHIFTS`, of `MADE_ALONG`.
const MADE_ALONG: f64 = 1e-4;
const MADE_ACROSS: f64 = 1.0001e-5;
/// A face's boundary read through its edges' merged ends (the audit of 2026-12-18, A2): a
/// box `MERGED_BOX` whose top's back edge runs from P0 at the origin to P1 =
/// `MERGED_GAPPED`, P1 carrying a gap of 0 or `MERGED_GAP`; a tetrahedron's apex Q at
/// `MERGED_Q` beside P0, outside the box (merged with P0 when there, the merged point
/// 9e-6 off P0 with that gap), and another's apex R at (`MERGED_R_X`, y, 0) under the
/// edge on the top, its body inside the box (`MERGED_VOID`, A − B a void touching the top
/// from inside) or crossing the box's back (`MERGED_CROSSING`). By the edge's own segment R
/// at y = −2.5e-5 and −2.9e-5 is within reach of it (the tolerance and P1's gap, 3e-5) and
/// by the merged one 3.4e-5 and 3.8e-5 from it, beyond reach: the paves made no pave of
/// the edge there while the face's placement put R on its boundary, neither pave nor
/// touch. −1.5e-5 is on the edge both ways, −3.5e-5 off it both ways.
const MERGED_BOX = [2]Vec3{ .{ 0, -10, -10 }, .{ 10, 0, 0 } };
const MERGED_GAPPED: Vec3 = .{ 10, 0, 0 };
const MERGED_GAPS = [_]f64{ 0, 1e-5 };
const MERGED_Q: Vec3 = .{ 0, 1.8e-5, 0 };
const MERGED_Q_BASE = [_]Vec3{ .{ -1, 1, 1 }, .{ -1.3, 0.8, 1.1 }, .{ -0.8, 1.2, 1.3 } };
const MERGED_R_X: f64 = 1e-4;
const MERGED_R_Y = [_]f64{ -1.5e-5, -2.5e-5, -2.9e-5, -3.5e-5 };
const MERGED_VOID = [_]Vec3{ .{ 1, -1, -1 }, .{ 1.3, -0.8, -1.1 }, .{ 0.8, -1.2, -1.3 } };
const MERGED_CROSSING = [_]Vec3{ .{ 2, -1, -1 }, .{ 2, -1.5, 1 }, .{ 1.5, -2.5, 0.2 } };
/// A probe (a fragment's sample) against the box's top where Q merges with P0 from inside
/// the top, at `MERGED_Q_INSIDE`: the merged corner moves the back edge 9e-6 into the top
/// at P0, with that gap, so `MERGED_PROBE`, 2.5e-5 inside the edge's own segment (past the
/// tolerance, P1's gap 0), is 1.6e-5 from the merged one, within its reach (2.9e-5).
const MERGED_Q_INSIDE: Vec3 = .{ 0, -1.8e-5, 0 };
const MERGED_PROBE: Vec3 = .{ 1e-4, -2.5e-5, 0 };
/// Where each run of the paves is; the refusal test reads it.
var stage: pave.Stage = .vertex_vertex;

/// The face of `body` facing along `normal`.
fn facing(body: *const Body, normal: Vec3) u32 {
    for (body.faces.items, 0..) |f, i| {
        if (f.flags.tombstone) continue;
        if (vec.dot(in_face.outwardNormal(body, types.FaceIndex.of(i), .{ 0, 0 }), normal) > 0.5) return @intCast(i);
    }
    unreachable;
}

test "paves: two boxes at a corner, sixteen vertices and six crossings, two section segments on each notched face" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer b.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var p = try pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &stage);
    defer p.deinit();
    // Each of the three edges of `b` from its corner inside `a` leaves through a face of
    // `a`, and each of `a`'s from its corner inside `b` enters through a face of `b`
    try testing.expectEqual(@as(usize, 16 + 6), p.points.items.len);
    var crossings: usize = 0;
    for (p.owners.items) |o| crossings += @intFromBool(o == 0);
    try testing.expectEqual(@as(usize, 6), crossings);
    // Every edge of `a` from (2, 2, 2) has one crossing inside it, at its middle
    var split: usize = 0;
    for (p.edge_paves[0]) |list| {
        if (list.items.len == 3) {
            split += 1;
            try testing.expectApproxEqAbs(@as(f64, 0.5), list.items[1].s, 1e-12);
        } else try testing.expectEqual(@as(usize, 2), list.items.len);
    }
    try testing.expectEqual(@as(usize, 3), split);
    // The faces of `a` at x, y, z = 2 each take two segments of `b`'s faces; the others none
    for ([_]Vec3{ vec.X3, vec.Y3, vec.Z3 }) |n| {
        try testing.expectEqual(@as(usize, 2), p.sections[0][facing(&a, n)].items.len);
        try testing.expectEqual(@as(usize, 0), p.sections[0][facing(&a, vec.neg(n))].items.len);
        try testing.expectEqual(@as(usize, 2), p.sections[1][facing(&b, vec.neg(n))].items.len);
    }
    try testing.expectEqual(@as(usize, 0), p.coplanar.items.len);

    // Imprinted: the three notched faces of each box in two, the rest whole
    var fragments = try imprint.run(testing.allocator, &p, .{}, &diag);
    defer fragments.deinit();
    try testing.expectEqual(@as(usize, 2 * (3 + 3 * 2)), fragments.items.items.len);
    // Classified: of each box, the three unit squares inside the other
    var fans = try about_edge.Fans.build(testing.allocator, &p);
    defer fans.deinit(testing.allocator);
    const twin_of = try classify.twins(testing.allocator, &fragments);
    defer testing.allocator.free(twin_of);
    var stats: classify.Stats = .{};
    const classes = try classify.run(testing.allocator, &p, &fans, &fragments, twin_of, .{}, true, &diag, &stats);
    defer testing.allocator.free(classes);
    var inside = [2]usize{ 0, 0 };
    for (fragments.items.items, classes) |f, c| {
        try testing.expect(c.class == .inside or c.class == .outside);
        inside[f.operand] += @intFromBool(c.class == .inside);
    }
    try testing.expectEqual([2]usize{ 3, 3 }, inside);
}

test "paves: boxes on one plane pair their faces there, and the shared part is the same domain" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer a.deinit();
    var b = try box(.{ 1, 1, 0 }, .{ 3, 3, 1 });
    defer b.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var p = try pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &stage);
    defer p.deinit();
    // Tops with tops and bottoms with bottoms; no side lies in another's plane
    try testing.expectEqual(@as(usize, 2), p.coplanar.items.len);
    var fragments = try imprint.run(testing.allocator, &p, .{}, &diag);
    defer fragments.deinit();
    var fans = try about_edge.Fans.build(testing.allocator, &p);
    defer fans.deinit(testing.allocator);
    const twin_of = try classify.twins(testing.allocator, &fragments);
    defer testing.allocator.free(twin_of);
    var stats: classify.Stats = .{};
    const classes = try classify.run(testing.allocator, &p, &fans, &fragments, twin_of, .{}, true, &diag, &stats);
    defer testing.allocator.free(classes);
    // Each top and bottom: the shared unit square, on the other's face facing the same way
    var same: usize = 0;
    for (classes) |c| {
        try testing.expect(c.class != .on_opposite);
        same += @intFromBool(c.class == .on_same);
        // A coincident piece names the face it lies on
        try testing.expectEqual(c.class == .on_same, c.partner != classify.NONE);
    }
    try testing.expectEqual(@as(usize, 4), same);
}

test "paves: a box resting on another meets it face to face, the same domain facing the other way" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 1 });
    defer a.deinit();
    var b = try box(.{ 0.5, 0.5, 1 }, .{ 1.5, 1.5, 2 });
    defer b.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var p = try pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &stage);
    defer p.deinit();
    try testing.expectEqual(@as(usize, 1), p.coplanar.items.len);
    // The resting box's corners lie on the top's face, inside it
    try testing.expectEqual(@as(usize, 16), p.points.items.len);
    var fragments = try imprint.run(testing.allocator, &p, .{}, &diag);
    defer fragments.deinit();
    var fans = try about_edge.Fans.build(testing.allocator, &p);
    defer fans.deinit(testing.allocator);
    const twin_of = try classify.twins(testing.allocator, &fragments);
    defer testing.allocator.free(twin_of);
    var stats: classify.Stats = .{};
    const classes = try classify.run(testing.allocator, &p, &fans, &fragments, twin_of, .{}, true, &diag, &stats);
    defer testing.allocator.free(classes);
    var opposite: usize = 0;
    for (classes) |c| opposite += @intFromBool(c.class == .on_opposite);
    // The square under the resting box, and the resting box's bottom
    try testing.expectEqual(@as(usize, 2), opposite);
}

test "paves: boxes overlapping along four edges have four common blocks; at a corner none" {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var b = try box(.{ 1, 0, 0 }, .{ 3, 2, 2 });
    defer b.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var p = try pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &stage);
    defer p.deinit();
    // Each of the four edges along x where y and z are 0 or 2: from x = 1 to 2 in both
    try testing.expectEqual(@as(usize, 4), p.common.items.len);
    for (p.common.items) |block| {
        try testing.expectApproxEqAbs(@as(f64, 1), vec.distance(p.point(block.vertices[0]), p.point(block.vertices[1])), 1e-12);
    }
    var c = try box(.{ 1, 1, 1 }, .{ 3, 3, 3 });
    defer c.deinit();
    var q = try pave.run(testing.allocator, &a, &c, tol, .{}, &diag, &stage);
    defer q.deinit();
    try testing.expectEqual(@as(usize, 0), q.common.items.len);
}

test "paves: an edge whose shrunk range is under twice the tolerance is not split, but refused" {
    // A slab three intersection tolerances thick, cut through the middle of its height:
    // each vertical edge would be split a tolerance and a half from either end
    const xsect = tol.xsect;
    var a = try box(.{ 0, 0, 0 }, .{ 1, 1, 3 * xsect });
    defer a.deinit();
    var b = try box(.{ 0.25, 0.25, 1.5 * xsect }, .{ 2, 2, 1 });
    defer b.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.TooSmallEdge, pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &stage));
    const f = diag.first().?;
    try testing.expectEqual(diagnostics.Code.edge_too_short, f.code);
    try testing.expectEqual(diagnostics.EntityKind.edge, f.entity.kind);
    // Refused in the class that would have split it, which the finding names
    try testing.expectEqual(pave.Stage.edge_face, stage);
    try testing.expect(std.mem.indexOf(u8, f.label, "(edge–face)") != null);
}

test "paves: a vertex between the zone and the tolerance of a face's edge is that edge's pave and on the face's boundary, not touching inside it" {
    // Vertex–edge made the apex a pave of the box's top edge (within the intersection
    // tolerance); vertex–face then decided the same incidence again at the zone and found
    // the apex inside the top face, a touch (the research review, 2026-11-14)
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    defer a.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const apex = Vec3{ 1, 1.5e-5, 2 };
    var b = try @import("../construct/hull.zig").hull(testing.allocator, tol, &.{ apex, .{ 0.5, 0.5, 3 }, .{ 1.5, 0.5, 3 }, .{ 1, 1, 3 } }, &diag);
    defer b.deinit();
    var phase: pave.Stage = .operands;
    var p = try pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &phase);
    defer p.deinit();
    // The apex's merged vertex
    var m: ?u32 = null;
    for (b.vertices.items, 0..) |v, i| {
        if (!v.tombstone and vec.distance(b.geometry.point(v.point), apex) == 0) m = p.vertex_of[1][i];
    }
    try testing.expect(m != null);
    // A pave of an edge of the box
    var paved = false;
    for (p.edge_paves[0]) |list| for (list.items) |x| {
        paved = paved or x.vertex == m.?;
    };
    try testing.expect(paved);
    // And no touch inside a face of the box
    for (p.touches.items) |t| try testing.expect(!(t.operand == 0 and t.vertex == m.?));
}

test "paves: two solids of an operand touching along a line meet there by their edges' copies, a face across the line's middle not refused" {
    // OCCT's buc60801 as a chain (the corpus port, 2026-11-14): a difference leaves two
    // solids touching along a line, each with its own edge there; the next cut, its face
    // across the line's middle, was refused (`below_feature_size`): the faces of the two
    // solids on either side of the vertex there meet at it only through the edges' copies
    var p = try box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer p.deinit();
    var q = try box(.{ 1, 1, 0 }, .{ 2, 2, 1 });
    defer q.deinit();
    var touching = try helpers.sound(&p, &q, .@"union");
    defer touching.deinit();
    try testing.expectEqual([2]usize{ 2, 0 }, helpers.shellKinds(&touching));
    var cut = try box(.{ -1, -1, 0.5 }, .{ 3, 3, 2 });
    defer cut.deinit();
    // The tops and the bottoms: two solids touching along the line, as they were
    for ([_]pipeline.Op{ .intersection, .difference }) |op| {
        var r = try helpers.sound(&touching, &cut, op);
        defer r.deinit();
        try testing.expectEqual([2]usize{ 2, 0 }, helpers.shellKinds(&r));
        try testing.expectApproxEqAbs(@as(f64, 1), try helpers.volume(&r), 1e-12);
    }
    // The union is one solid whose bottoms still touch along the line: a pinch, refused by
    // design, not a feature too small
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.Degenerate, pipeline.boolean(testing.allocator, &touching, &cut, .@"union", .{}, &diag, null));
    try testing.expectEqual(diagnostics.Code.pinched, diag.first().?.code);
}

test "paves: a fragment's sample the tolerance from a partner's boundary to rounding says nothing, the next sample decides, alike mirrored and moved (find ec)" {
    // Find ec (the nightly's locus_solids on 61054773): a fragment with no twin is checked
    // to be no region of a partner by samples inside it, its triangulation's centroids,
    // which a mirror changes. One sample lay 3.8e-14 past the tolerance from the partner's
    // boundary, within D27's band, and the union was refused `at_tolerance` in place and
    // made mirrored, where no sample lay there. A sample at the boundary to rounding says
    // nothing, as one on it does (`planar_faces.placed`)
    for (PROBE_MOVES) |move| for ([_]bool{ false, true }) |mirrored| for (PROBE_CASES) |case| {
        errdefer std.debug.print("turned {d} about {any}, shifted {any}, mirrored {}, next {any}\n", .{ move.angle, move.axis, move.shift, mirrored, case.next });
        var place = mat.Affine.translate(move.shift).compose(&mat.Affine.rotate(vec.normalized(move.axis).?, move.angle));
        if (mirrored) place = place.compose(&mat.Affine.mirror(.{ 1, 0, 0 }));
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var drawn_a = try box(.{ 0, 0, 0 }, .{ 4, 4, 1 });
        defer drawn_a.deinit();
        var drawn_b = try box(.{ 1, 1, 0 }, .{ 3, 3, 1 });
        defer drawn_b.deinit();
        var a = try transform.transform(testing.allocator, &drawn_a, &place, .{}, &diag);
        defer a.deinit();
        var b = try transform.transform(testing.allocator, &drawn_b, &place, .{}, &diag);
        defer b.deinit();
        var p = try pave.run(testing.allocator, &a, &b, tol, .{}, &diag, &stage);
        defer p.deinit();
        const up = place.vector(.{ 0, 0, 1 });
        const top_a = types.FaceIndex.of(facing(&a, up));
        const top_b = facing(&b, up);
        var samples: [2]Vec3 = undefined;
        samples[0] = place.point(PROBE_AT);
        // The first sample is at the boundary to rounding
        try testing.expect(try planar_faces.placed(&b, .own, types.FaceIndex.of(top_b), samples[0], 0, tol, &diag) == .at_tolerance);
        var n: usize = 1;
        if (case.next) |q| {
            samples[1] = place.point(q);
            n = 2;
        }
        const found = try classify.sameDomain(&p, &a, top_a, 1, samples[0..n], &.{top_b}, &diag);
        try testing.expectEqual(case.inside, found != null);
    };
}

/// The box from 0 to 2 with its front bottom edge (along x at y = z = 0) on a line
/// `CANARY_LINE_OFF` off its ends, its range the ends' feet; and that edge.
fn offLineBox() !struct { body: Body, edge: types.EdgeIndex } {
    var a = try box(.{ 0, 0, 0 }, .{ 2, 2, 2 });
    errdefer a.deinit();
    for (a.edges.items, 0..) |*edge, i| {
        if (edge.flags.tombstone) continue;
        const p0 = a.point(edge.start);
        const p1 = a.point(edge.end);
        if (p0[1] != 0 or p0[2] != 0 or p1[1] != 0 or p1[2] != 0) continue;
        // Run from the edge's start to its end, its range their feet
        const way: f64 = if (p1[0] < p0[0]) -1 else 1;
        const line: @import("../geometry/curves.zig").Line = .{ .o = .{ 0, CANARY_LINE_OFF[0], CANARY_LINE_OFF[1] }, .d = .{ way, 0, 0 } };
        edge.curve = try a.geometry.addLine(testing.allocator, line);
        edge.t0 = line.project(p0);
        edge.t1 = line.project(p1);
        return .{ .body = a, .edge = types.EdgeIndex.of(i) };
    }
    unreachable;
}

/// The hull from `corner` to `CANARY_HULL`.
fn cornerHull(corner: Vec3, diag: *Diagnostics) !Body {
    return @import("../construct/hull.zig").hull(testing.allocator, tol, &.{ corner, CANARY_HULL[0], CANARY_HULL[1], CANARY_HULL[2] }, diag);
}

/// Merged vertex of the hull's corner at `corner`.
fn cornerVertex(p: *const pave.Paves, b: *const Body, corner: Vec3) u32 {
    for (b.vertices.items, 0..) |v, i| {
        if (!v.tombstone and vec.distance(b.geometry.point(v.point), corner) == 0) return p.vertex_of[1][i];
    }
    unreachable;
}

test "paves' canary: a corner on an edge by its line and off it by its segment, read by the segment alone as gm's paves read it, is a misread it names" {
    var a = try offLineBox();
    defer a.body.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try cornerHull(CANARY_CORNER, &diag);
    defer b.deinit();
    var phase: pave.Stage = .operands;
    var p = try pave.run(testing.allocator, &a.body, &b, tol, .{}, &diag, &phase);
    defer p.deinit();
    const v = cornerVertex(&p, &b, CANARY_CORNER);
    // The paves put the corner on the edge, by its line: no misread
    const paves = &p.edge_paves[0][@backingInt(a.edge)];
    const at = for (paves.items, 0..) |x, i| {
        if (x.vertex == v) break i;
    } else return error.TestUnexpectedResult;
    try testing.expectEqual(@as(?pave.Misread, null), try p.misread());
    // The segment alone (the paves before 7f7e766e) reads it off: the pave it leaves out is
    // the misread, named with both readings
    const reach = tol.xsect + p.gaps.items[v];
    const segment = vec.distance(p.point(v), .{ 1, 0, 0 });
    try testing.expectEqual(@import("../geometry/canonical.zig").Verdict.apart, p.decide.within(segment, reach));
    _ = paves.orderedRemove(at);
    const m = (try p.misread()).?;
    try testing.expectEqual(v, m.vertex);
    try testing.expectEqual(@as(u1, 0), m.operand);
    try testing.expectEqual(a.edge, m.edge);
    try testing.expectApproxEqAbs(segment, m.segment, 1e-12);
    try testing.expectApproxEqAbs(@sqrt(0.7e-5 * 0.7e-5 + 1.2e-5 * 1.2e-5), m.line, 1e-12);
    try testing.expect(m.segment > m.reach and m.line < m.reach);
}

test "paves' canary: a corner beyond reach of an edge's line and its segment is no misread, at the line's reach to rounding and unpaved a misread never asked" {
    var a = try offLineBox();
    defer a.body.deinit();
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try cornerHull(CANARY_APART, &diag);
    defer b.deinit();
    var phase: pave.Stage = .operands;
    var p = try pave.run(testing.allocator, &a.body, &b, tol, .{}, &diag, &phase);
    defer p.deinit();
    const v = cornerVertex(&p, &b, CANARY_APART);
    // Off the edge, no pave of it, as the paves read it apart
    for (p.edge_paves[0][@backingInt(a.edge)].items) |x| try testing.expect(x.vertex != v);
    try testing.expectEqual(@as(?pave.Misread, null), try p.misread());
    // At the line's reach exactly (2e-5 off, 2.5e-5 from the segment), unpaved: the paves
    // refuse that when they ask it (D27), so left standing it was never asked
    p.points.items[v] = CANARY_AT_REACH;
    try testing.expect(p.decide.onEdgeOrLine(2.5e-5, 2e-5, 0, 0) == .at_tolerance);
    const m = (try p.misread()).?;
    try testing.expectEqual(v, m.vertex);
    try testing.expectEqual(a.edge, m.edge);
    try testing.expect(m.at_tolerance);
}

test "paves: an edge–face crossing on a corner's edge within reach of the corner's other edge by its gap is that edge's to decide, refused in its end strip, either way round and mirrored (finds gt, gu)" {
    // Edge–face tried its crossing against the other operand's edges alone, and only on
    // the face's boundary: the crossing was never asked against the corner's other edge,
    // and the paves' canary stopped the strip and the paved cases. Each case with the hull
    // either operand, and mirrored
    var bottom = try box(.{ -2, -2, CROSSING_DEPTH }, .{ 2, 2, 2 });
    defer bottom.deinit();
    for (CROSSING_CASES) |case| for ([_]f64{ 1, -1 }) |mirror| for ([_]bool{ false, true }) |hull_first| {
        errdefer std.debug.print("the crossing {e} across, the edge along {any}, mirrored {d}, the hull first {}\n", .{ case.across, case.along, mirror, hull_first });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const along: Vec3 = .{ mirror * case.along[0], case.along[1], case.along[2] };
        var hull = try @import("../construct/hull.zig").hull(testing.allocator, tol, &.{ .{ 0, 0, 0 }, .{ 0, -case.across / CROSSING_DEPTH, 1 }, along, .{ mirror * CROSSING_THIRD[0], CROSSING_THIRD[1], CROSSING_THIRD[2] } }, &diag);
        defer hull.deinit();
        for (hull.vertices.items) |*v| {
            if (!v.tombstone and std.meta.eql(hull.geometry.point(v.point), along)) v.gap = CROSSING_GAP;
        }
        const operands: [2]*const Body = if (hull_first) .{ &hull, &bottom } else .{ &bottom, &hull };
        var phase: pave.Stage = .operands;
        const run = pave.run(testing.allocator, operands[0], operands[1], tol, .{}, &diag, &phase);
        switch (case.outcome) {
            .strip => {
                try testing.expectError(error.TooSmallEdge, run);
                const f = diag.first().?;
                try testing.expectEqual(diagnostics.Code.edge_too_short, f.code);
                try testing.expectEqual(pave.Stage.edge_face, phase);
                try testing.expect(std.mem.indexOf(u8, f.label, "at a crossing of an edge and a face on it (edge–face)") != null);
                // The corner's edge to `along`
                const edge = hull.edge(types.EdgeIndex.of(f.entity.index));
                const ends = [2]Vec3{ hull.point(edge.start), hull.point(edge.end) };
                try testing.expect(std.meta.eql(ends[0], along) or std.meta.eql(ends[1], along));
                try testing.expect(std.meta.eql(ends[0], vec.ZERO3) or std.meta.eql(ends[1], vec.ZERO3));
            },
            .paved => {
                try testing.expectError(error.Degenerate, run);
                try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
                try testing.expectEqual(pave.Stage.face_face, phase);
            },
            .apart => {
                var p = try run;
                defer p.deinit();
                try testing.expectEqual(@as(?pave.Misread, null), try p.misread());
            },
        }
    };
}

test "paves: a corner or a crossing at a gapped edge's reach to rounding, past the edge's box square to its side, is refused at the tolerance, either way round and mirrored" {
    // The edge's box in the paves' trees was grown by the tolerance and its gap alone, so a
    // pair past the reach by less than D27's band square to the box's side was never asked
    // and made, where along the bisector, inside the box, it was refused (the edge
    // matrix's gapped-edge family, 2026-12-03). Each a hull's corner at the edge's reach
    // and past it within the band, or a crossing at the reach, the hull either operand
    const reach = tol.xsect + BAND_EDGE_GAP;
    for ([_]f64{ 1, -1 }) |mirror| {
        var edged = try box(if (mirror > 0) vec.ZERO3 else .{ -BAND_BOX[0], 0, 0 }, if (mirror > 0) BAND_BOX else .{ 0, BAND_BOX[1], BAND_BOX[2] });
        defer edged.deinit();
        for (edged.vertices.items) |*v| {
            const q = edged.geometry.point(v.point);
            if (q[1] == 0 and q[2] == BAND_BOX[2] and q[0] != 0) v.gap = BAND_EDGE_GAP;
        }
        for (0..BAND_CORNERS.len + BAND_CROSSINGS.len) |c| for ([_]f64{ 0, BAND_PAST }) |past| for ([_]bool{ false, true }) |hull_first| {
            errdefer std.debug.print("case {d}, {e} past the reach, mirrored {d}, the hull first {}\n", .{ c, past, mirror, hull_first });
            var diag = Diagnostics.init(testing.allocator);
            defer diag.deinit();
            var points: [4]Vec3 = undefined;
            const crossing = c >= BAND_CORNERS.len;
            if (!crossing) {
                const corner = BAND_CORNERS[c];
                const toward = vec.normalized(corner.toward).?;
                const side = vec.cross(toward, vec.X3);
                points[0] = vec.addScaled(.{ BAND_ALONG, 0, BAND_BOX[2] }, corner.way, reach + past);
                for (0..3) |k| {
                    const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 3;
                    points[k + 1] = vec.add(vec.add(points[0], toward), vec.add(vec.scale(vec.X3, 0.5 * @cos(turn)), vec.scale(side, 0.5 * @sin(turn))));
                }
            } else {
                const cross = BAND_CROSSINGS[c - BAND_CORNERS.len];
                const q = vec.addScaled(.{ 0, 0, BAND_BOX[2] }, cross.way, reach + past);
                const n = vec.normalized(cross.normal).?;
                const t1 = vec.normalized(vec.cross(n, vec.X3)).?;
                const t2 = vec.cross(n, t1);
                points[0] = vec.addScaled(q, n, if (vec.dot(cross.normal, cross.way) < 0) -1 else 1);
                for (0..3) |k| {
                    const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 3;
                    points[k + 1] = vec.add(q, vec.add(vec.scale(t1, 0.5 * @cos(turn)), vec.scale(t2, 0.5 * @sin(turn))));
                }
            }
            for (&points) |*q| q[0] *= mirror;
            var hull = try @import("../construct/hull.zig").hull(testing.allocator, tol, &points, &diag);
            defer hull.deinit();
            const operands: [2]*const Body = if (hull_first) .{ &hull, &edged } else .{ &edged, &hull };
            var phase: pave.Stage = .operands;
            try testing.expectError(error.Degenerate, pave.run(testing.allocator, operands[0], operands[1], tol, .{}, &diag, &phase));
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
            try testing.expectEqual(if (crossing) pave.Stage.edge_face else pave.Stage.vertex_edge, phase);
        };
    }
}

test "paves: a piece's distance from a point and its middle are the same to the last bit whichever end comes first, as the operands' order gives them (the audit of 2026-12-06, A5)" {
    // `alongBoundary` measured a ring vertex from the piece's end `u`, and `sectionOf` and
    // `blocksInside` took the middle from it: which end is `u` follows the merged
    // vertices' numbering and the faces' line, which swapping the operands changes, and
    // the measure from either end differs in the last bits (find co's class, which
    // `pointGap` fixed in a plane). Points where it does, then each moved far, mirrored in
    // x, y and z and turned a quarter
    // The plain measure and middle from the given end do differ there
    try testing.expect(fromStart(PIECE_ENDS_CASES[0].a, PIECE_ENDS_CASES[0].b, PIECE_ENDS_CASES[0].q) != fromStart(PIECE_ENDS_CASES[0].b, PIECE_ENDS_CASES[0].a, PIECE_ENDS_CASES[0].q));
    try testing.expect(!std.meta.eql(vec.lerp(PIECE_ENDS_CASES[2].a, PIECE_ENDS_CASES[2].b, 0.5), vec.lerp(PIECE_ENDS_CASES[2].b, PIECE_ENDS_CASES[2].a, 0.5)));
    const places = [_]mat.Affine{
        mat.Affine.identity,
        mat.Affine.translate(.{ 1e5, -2e5, 3e5 }),
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        mat.Affine.rotateAbout(.{ 2, 2, 0 }, vec.Z3, std.math.pi / 2.0),
    };
    for (PIECE_ENDS_CASES) |c| for (places) |place| {
        const a = place.point(c.a);
        const b = place.point(c.b);
        const q = place.point(c.q);
        try testing.expectEqual(incidence.segmentDistance(a, b, q), incidence.segmentDistance(b, a, q));
        try testing.expectEqual(pave.middle(a, b), pave.middle(b, a));
        try testing.expectApproxEqAbs(fromStart(a, b, q), incidence.segmentDistance(a, b, q), 1e-9);
    };
}

/// How far `q` lies from the segment from `p0` to `p1`, measured from `p0` whichever end
/// is lesser: the measure from the given end, which rounds by the order.
fn fromStart(p0: Vec3, p1: Vec3, q: Vec3) f64 {
    const d = vec.sub(p1, p0);
    const s = std.math.clamp(vec.dot(vec.sub(q, p0), d) / vec.lengthSq(d), 0, 1);
    return vec.distance(q, vec.addScaled(p0, d, s));
}

test "paves: two edges' closest points are their crossing to rounding at every angle down to the cross product's rounding, near and far from their ends, mirrored, far and either order (the audit of 2026-12-07)" {
    // The first line from `p` along (2, 0, 0), the second along (2, 2θ, 0) from where it
    // reaches the first at `x` after `u` of its length: every number exact, so the closest
    // points are (`x`/2, `u`) to the last bits whatever the angle. From the denominator
    // `|d|²|e|² − (d·e)²` they were null under 1e-10 rad and rounding noise up to 1.2e-7
    // (a crossing at 2 read at 1.93, the OCCT spec case's)
    const places = [_]struct { offset: Vec3, flip: Vec3 }{
        .{ .offset = .{ 0, 0, 0 }, .flip = .{ 1, 1, 1 } },
        .{ .offset = .{ 0, 0, 0 }, .flip = .{ -1, 1, 1 } },
        .{ .offset = .{ 0, 0, 0 }, .flip = .{ 1, -1, 1 } },
        .{ .offset = .{ 3e5, 0, -2e5 }, .flip = .{ 1, 1, 1 } },
        .{ .offset = .{ -3e5, 0, 2e5 }, .flip = .{ 1, -1, -1 } },
    };
    const band = canonical.roundingAt(1);
    for (places) |place| for (CROSSING_ALONG) |x| for (SECOND_ALONG) |u| {
        for (NEAR_PARALLEL_ANGLES) |theta| {
            const lines = nearParallel(place.offset, place.flip, theta, x, u);
            const s = x / 2;
            const p, const d, const q, const e = lines;
            const inside = s < 1 and u < 1;
            const c = incidence.commonPerpendicular(p, vec.add(p, d), q, vec.add(q, e));
            const back = incidence.commonPerpendicular(q, vec.add(q, e), p, vec.add(p, d));
            try testing.expectEqual(inside, c != null);
            try testing.expectEqual(inside, back != null);
            if (!inside) continue;
            for ([_][2]Vec3{ c.?, .{ back.?[1], back.?[0] } }) |feet| {
                try testing.expectApproxEqAbs(0, vec.distance(feet[0], vec.addScaled(p, d, s)), 2 * band * (1 + vec.length(p)));
                try testing.expectApproxEqAbs(0, vec.distance(feet[1], vec.addScaled(q, e, u)), 2 * band * (1 + vec.length(p)));
            }
        }
        // Parallel to the cross product's rounding: no crossing either way round
        for (PARALLEL_TO_ROUNDING_ANGLES) |theta| {
            const lines = nearParallel(place.offset, place.flip, theta, x, u);
            try testing.expect(incidence.parallelLines(lines[1], lines[3]) and incidence.parallelLines(lines[3], lines[1]));
            try testing.expect(incidence.commonPerpendicular(lines[0], vec.add(lines[0], lines[1]), lines[2], vec.add(lines[2], lines[3])) == null);
        }
    };
}

/// Two lines `p + s·d` and `q + t·e` (as `p, d, q, e`) at `theta` crossing at `x` along
/// the first's direction from `p` (the first's parameter `x`/2) and `u` along the second's,
/// in the plane z = 0, each coordinate times `flip` and plus `offset`, exact.
fn nearParallel(offset: Vec3, flip: Vec3, theta: f64, x: f64, u: f64) [4]Vec3 {
    const d: Vec3 = .{ 2, 0, 0 };
    const e: Vec3 = .{ 2, 2 * theta, 0 };
    const p: Vec3 = .{ 0, 0, 0 };
    const q: Vec3 = .{ x - u * e[0], -u * e[1], 0 };
    return .{ vec.add(times(p, flip), offset), times(d, flip), vec.add(times(q, flip), offset), times(e, flip) };
}

fn times(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] * b[0], a[1] * b[1], a[2] * b[2] };
}

/// `LIFTS`' box with its top's plane record `lift` over its edges, gaps grown to hold it.
fn liftedBox(lift: f64, diag: *Diagnostics) !Body {
    var a = try primitives.box(testing.allocator, tol, BAND_BOX[0], BAND_BOX[1], BAND_BOX[2], false, diag);
    errdefer a.deinit();
    for (a.faces.items) |f| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        const plane = &a.geometry.planes.items[f.surface.index];
        if (plane.frame.origin[2] == BAND_BOX[2] and @abs(plane.frame.z[2]) == 1) plane.frame.origin[2] += lift;
    }
    try cover.coverBody(&a, .declared, diag);
    cover.tests.recordOff(&a);
    return a;
}

/// A union's outcome as the paves found it: refused with its code, or made with its
/// vertex–face interferences and contacts.
const LiftedOutcome = union(enum) {
    refused: diagnostics.Code,
    made: struct { vertex_face: u32, contacts: usize },
};

/// `TILTED_CORNER`'s box moved by `move`, its top's plane then put through (2, 2, 2) at
/// height `corner`·(4 − x − y)/4 over the edges, as moved, every gap none: moved after the
/// plane was turned, `transform` would grow the gaps over the corner (`cover.coverBody`).
fn tiltedBox(corner: f64, move: *const mat.Affine, diag: *Diagnostics) !Body {
    const geometry = @import("../geometry/types.zig");
    var plain = try primitives.box(testing.allocator, tol, BAND_BOX[0], BAND_BOX[1], BAND_BOX[2], false, diag);
    defer plain.deinit();
    var a = try transform.transform(testing.allocator, &plain, move, .{}, diag);
    errdefer a.deinit();
    for (plain.faces.items) |f| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        const given = plain.geometry.planes.items[f.surface.index].frame;
        if (given.origin[2] != BAND_BOX[2] or @abs(given.z[2]) != 1) continue;
        // The moved plane's own axes, its normal turned with the moved corner's lift
        const moved = &a.geometry.planes.items[f.surface.index].frame;
        const n = vec.normalized(move.vector(.{ corner / 4, corner / 4, 1 })).?;
        const z = if (vec.dot(n, moved.z) < 0) vec.scale(n, -1) else n;
        // Handed as the moved frame is: a mirror leaves its y the other way round
        const handed: f64 = if (vec.dot(vec.cross(moved.z, moved.x), moved.y) < 0) -1 else 1;
        const turned = geometry.Frame.init(move.point(.{ 2, 2, BAND_BOX[2] }), moved.x, z);
        moved.* = .{ .origin = turned.origin, .x = turned.x, .y = vec.scale(turned.y, handed), .z = turned.z };
    }
    cover.tests.recordOff(&a);
    return a;
}

/// The union of `lifted`, moved by `move` already, and the tetrahedron of `points` moved
/// by it, as the paves found it; both operands and the result pass the checker.
fn apexUnion(lifted: *const Body, points: *const [4]Vec3, move: *const mat.Affine, apex_first: bool, diag: *Diagnostics) !LiftedOutcome {
    var given = try check.run(testing.allocator, lifted, .geometric);
    defer given.deinit(testing.allocator);
    for (given.findings.items) |finding| try testing.expect(finding.severity != .failure);
    var apex_in_place = try hull_mod.hull(testing.allocator, tol, points, diag);
    defer apex_in_place.deinit();
    var apex = try transform.transform(testing.allocator, &apex_in_place, move, .{}, diag);
    defer apex.deinit();
    const operands: [2]*const Body = if (apex_first) .{ &apex, lifted } else .{ lifted, &apex };
    var report = pipeline.Report.init(testing.allocator);
    defer report.deinit();
    var run_diag = Diagnostics.init(testing.allocator);
    defer run_diag.deinit();
    var result = pipeline.boolean(testing.allocator, operands[0], operands[1], .@"union", .{}, &run_diag, &report) catch return .{ .refused = run_diag.first().?.code };
    defer result.deinit();
    var made = try check.run(testing.allocator, &result, .geometric);
    defer made.deinit(testing.allocator);
    for (made.findings.items) |finding| try testing.expect(finding.severity != .failure);
    return .{ .made = .{ .vertex_face = report.interferences[3], .contacts = report.contacts.items.len } };
}

test "paves: a vertex over a face's plane within reach, the plane lying up to the tolerance and a gap off the face's edges, is found on the face, either way round, mirrored, turned and far (the audit of 2026-12-18, A1)" {
    // The paves' face boxes were the face's edges and vertices grown by twice the
    // tolerance: past a lift of the tolerance the apex, within reach of the top's plane,
    // was never asked against the top, and the union kept no touch there (no vertex–face
    // interference, no contact). Grown as the index grows its boxes (`bbox.Held`), every
    // lift finds the apex on the top
    try testing.expectEqual(@as(usize, 3), std.mem.indexOfScalar(pave.Stage, &pave.INTERFERENCES, .vertex_face).?);
    for (LIFTS) |lift| for ([_]f64{ LIFTED_APEX_UP, LIFTED_APEX_PAST }) |up| for ([_]bool{ false, true }) |apex_first| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var placed = try liftedBox(lift, &diag);
        defer placed.deinit();
        var points: [4]Vec3 = undefined;
        points[0] = .{ LIFTED_APEX_AT[0], LIFTED_APEX_AT[1], BAND_BOX[2] + lift + up };
        @memcpy(points[1..], &LIFTED_BASE);
        const found: u32 = if (up == LIFTED_APEX_UP) 1 else 0;
        for (test_moves.MOVES, 0..) |move, m| {
            errdefer std.debug.print("lift {e}, the apex {e} over, the apex first {}, move {d} ({s})\n", .{ lift, up, apex_first, m, move.name });
            var lifted = try transform.transform(testing.allocator, &placed, &move.affine, .{}, &diag);
            defer lifted.deinit();
            try testing.expectEqualDeep(LiftedOutcome{ .made = .{ .vertex_face = found, .contacts = found } }, try apexUnion(&lifted, &points, &move.affine, apex_first, &diag));
        }
    };
}

test "paves: a vertex over a face's plane within reach by its corner, which the checker's samples let lie 7/6 of the limit off the face's edges, is found on the face, either way round, mirrored, turned and far (the review of the audit of 2026-12-18, A1)" {
    // The checker reads a face's plane against its edges at the middles of seven parts, so
    // a corner may lie past the limit the boxes were grown by: 1.07 of it at the box's
    // top's corner, the apex 1.9e-5 over the plane there was past the box and never asked
    try testing.expectEqual(7, check.EDGE_SAMPLES);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const along = TILTED_CORNER * tol.xsect * (4 - TILTED_APEX_AT[0] - TILTED_APEX_AT[1]) / 4;
    var points: [4]Vec3 = undefined;
    points[0] = .{ TILTED_APEX_AT[0], TILTED_APEX_AT[1], BAND_BOX[2] + along + TILTED_APEX_UP };
    @memcpy(points[1..], &TILTED_BASE);
    for ([_]bool{ false, true }) |apex_first| for (test_moves.MOVES, 0..) |move, m| {
        errdefer std.debug.print("the apex first {}, move {d} ({s})\n", .{ apex_first, m, move.name });
        var tilted = try tiltedBox(TILTED_CORNER * tol.xsect, &move.affine, &diag);
        defer tilted.deinit();
        for (tilted.vertices.items) |v| try testing.expect(v.gap < 1e-9);
        try testing.expectEqualDeep(LiftedOutcome{ .made = .{ .vertex_face = 1, .contacts = 1 } }, try apexUnion(&tilted, &points, &move.affine, apex_first, &diag));
    };
}

test "paves: of three vertices whose two farthest pairs tie to rounding, one past its reach of the other pair's line decides one plane in every frame and order, the tie broken no way (the audit of 2026-12-18, B2)" {
    // The span was the farthest pair by `>`, an exact tie the pair whose points came first:
    // in place the line to the crossing (the other vertex off it: one plane), mirrored in
    // y the line to the other (the crossing within its reach: a line, a hinge)
    const ulp = std.math.nextAfter(f64, TIED_ALONG, std.math.inf(f64)) - TIED_ALONG;
    var shifts: [TIED_ULPS.len + TIED_SHIFTS.len]f64 = undefined;
    for (TIED_ULPS, 0..) |n, i| shifts[i] = n * ulp;
    @memcpy(shifts[TIED_ULPS.len..], &TIED_SHIFTS);
    const orders = [_][3]usize{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
    for (shifts) |shift| {
        const given = [3]Vec3{ .{ 0, 0, 0 }, .{ TIED_ALONG, TIED_ACROSS, 0 }, .{ TIED_ALONG + shift, -TIED_ACROSS, 0 } };
        const given_gaps = [3]f64{ 0, 0, TIED_CROSSING_GAP };
        for (test_moves.MOVES) |move| for (orders) |order| {
            errdefer std.debug.print("the crossing {e} along past the other, {s}, order {any}\n", .{ shift, move.name, order });
            var points: [3]Vec3 = undefined;
            var gaps: [3]f64 = undefined;
            for (order, 0..) |o, i| {
                points[i] = move.affine.point(given[o]);
                gaps[i] = given_gaps[o];
            }
            var diag = Diagnostics.init(testing.allocator);
            defer diag.deinit();
            try testing.expectEqual(@as(?Vec3, null), try pave.lineThroughPoints(testing.allocator, tol, canonical.magnitude(&points), &points, &gaps, &diag));
        };
    }
}

test "paves: of three vertices whose two farthest pairs tie to rounding and both hold, the line runs between them in every frame and order, and the two across it are one place along it (the review of the audit of 2026-12-18, B2)" {
    // The direction was the tied pair's whose points came first: 0.1 rad off the middle,
    // so the two across were two places along it, in one order in place and the other
    // mirrored
    const ulp = std.math.nextAfter(f64, MADE_ALONG, std.math.inf(f64)) - MADE_ALONG;
    var shifts: [TIED_ULPS.len + TIED_SHIFTS.len]f64 = undefined;
    for (TIED_ULPS, 0..) |n, i| shifts[i] = n * ulp;
    @memcpy(shifts[TIED_ULPS.len..], &TIED_SHIFTS);
    const orders = [_][3]usize{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 1, 0, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 }, .{ 2, 1, 0 } };
    const gaps = [3]f64{ 0, 0, 0 };
    for (shifts) |shift| {
        const given = [3]Vec3{ .{ 0, 0, 0 }, .{ MADE_ALONG, MADE_ACROSS, 0 }, .{ MADE_ALONG + shift, -MADE_ACROSS, 0 } };
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const middle = (try pave.lineThroughPoints(testing.allocator, tol, canonical.magnitude(&given), &given, &gaps, &diag)).?;
        // Between the two to rounding, whatever the shift: the shift turns the middle by
        // half of it over the length
        try testing.expect(vec.length(vec.cross(middle, vec.X3)) <= 1e-9 / MADE_ALONG);
        for (test_moves.MOVES) |move| for (orders) |order| {
            errdefer std.debug.print("the second {e} along past the first, {s}, order {any}\n", .{ shift, move.name, order });
            var points: [3]Vec3 = undefined;
            for (order, 0..) |o, i| points[i] = move.affine.point(given[o]);
            const scale = canonical.magnitude(&points);
            const line = (try pave.lineThroughPoints(testing.allocator, tol, scale, &points, &gaps, &diag)).?;
            // The middle moved, up to its sign, to the points' rounding over the length
            const expected = vec.normalized(move.affine.vector(middle)).?;
            try testing.expect(vec.length(vec.cross(line, expected)) <= canonical.roundingAt(scale) / MADE_ALONG);
            // The corner one place, the two across it another
            const along = planar_faces.Along.init(line, move.affine.vector(vec.Z3), move.affine.vector(vec.Z3), 0, tol);
            var items = [3]u32{ 0, 1, 2 };
            var starts: [2 * items.len + 1]usize = undefined;
            const places = along.places(u32, &items, @as([]const Vec3, &points), pointAt, anyPoint, tol.angleSine(), &starts);
            try testing.expectEqual(@as(usize, 2), places.groups);
        };
    }
}

/// Point `i` of `points` (`Along.places`' accessor).
fn pointAt(points: []const Vec3, i: u32) Vec3 {
    return points[i];
}

/// Every point can end a piece (`Along.places`' candidates).
fn anyPoint(_: []const Vec3, _: u32) bool {
    return true;
}

/// Box `MERGED_BOX`, its corner `MERGED_GAPPED` given `gap`, moved by `move`.
fn gappedBox(gap: f64, move: *const mat.Affine, diag: *Diagnostics) !Body {
    var placed = try box(MERGED_BOX[0], MERGED_BOX[1]);
    defer placed.deinit();
    for (placed.vertices.items) |*v| {
        if (!v.tombstone and std.meta.eql(placed.geometry.point(v.point), MERGED_GAPPED)) v.gap = gap;
    }
    return transform.transform(testing.allocator, &placed, move, .{}, diag);
}

/// The tetrahedron with apex R at (`MERGED_R_X`, `r_y`, 0) and `base` about it, and with
/// Q's beside the box's corner when `with_q` (their union), moved by `move`.
fn apexes(r_y: f64, base: *const [3]Vec3, with_q: bool, move: *const mat.Affine, diag: *Diagnostics) !Body {
    const r: Vec3 = .{ MERGED_R_X, r_y, 0 };
    var t2 = try helpers.tetrahedron(r, vec.add(r, base[0]), vec.add(r, base[1]), vec.add(r, base[2]));
    defer t2.deinit();
    if (!with_q) return transform.transform(testing.allocator, &t2, move, .{}, diag);
    const q = MERGED_Q;
    var t1 = try helpers.tetrahedron(q, vec.add(q, MERGED_Q_BASE[0]), vec.add(q, MERGED_Q_BASE[1]), vec.add(q, MERGED_Q_BASE[2]));
    defer t1.deinit();
    var both = try pipeline.boolean(testing.allocator, &t1, &t2, .@"union", .{}, diag, null);
    defer both.deinit();
    return transform.transform(testing.allocator, &both, move, .{}, diag);
}

/// Whether merged vertex `m` is a pave of an edge, or a lone vertex, of face `f` of
/// operand `k`.
fn pavedOnFace(p: *const pave.Paves, k: usize, f: types.FaceIndex, m: u32) !bool {
    const body = p.operands[k];
    var loops = traverse.Loops.init(body, f);
    while (try loops.next()) |l| {
        if (body.loop(l).vertex != .none and p.vertex_of[k][@backingInt(body.loop(l).vertex)] == m) return true;
        var it = traverse.Coedges.init(body, l);
        while (try it.next()) |c| for (p.edge_paves[k][@backingInt(body.coedge(c).edge)].items) |at| if (at.vertex == m) return true;
    }
    return false;
}

/// Every merged vertex the paves found on a face is either on its boundary or inside it, a
/// touch, never neither (the main assertion: a vertex the face's placement put on the
/// boundary by the edge's own segment, with no pave of the edge, was neither, A2); and on
/// the boundary as the paves record it (`Paves.boundary`, filled from the edges' paves, so
/// that comparison is a consistency check of the record). One exception the family does
/// not reach: the feature-size rule (`featureSizeAt`) asks every merged vertex against its
/// own operand's faces too, where vertex–edge and the canary skip a vertex against its own
/// operand's edges, so a merged vertex holding a vertex of an operand can read on the
/// boundary of a face of that operand with no pave there; that ends refused
/// (`below_feature_size`), never in a made result.
fn boundaryIsPaved(p: *const pave.Paves) !void {
    for (p.incidences.items) |on| {
        const k = on.face.operand;
        const f = types.FaceIndex.of(on.face.face);
        var bounding = false;
        for (p.boundary.items) |b| bounding = bounding or std.meta.eql(b, on);
        var touching = false;
        for (p.touches.items) |t| touching = touching or (t.operand == k and t.face == on.face.face and t.vertex == on.vertex);
        errdefer std.debug.print("merged vertex {d} on face {d} of operand {d}: on the boundary {}, a touch {}\n", .{ on.vertex, on.face.face, k, bounding, touching });
        try testing.expect(bounding != touching);
        try testing.expectEqual(bounding, try pavedOnFace(p, k, f, on.vertex));
    }
}

/// The merged vertex of operand `k`'s vertex nearest `at`.
fn mergedNear(p: *const pave.Paves, k: usize, at: Vec3) u32 {
    const body = p.operands[k];
    var best: u32 = pave.NONE;
    var nearest = std.math.inf(f64);
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const d = vec.distance(body.geometry.point(v.point), at);
        if (d < nearest) {
            nearest = d;
            best = p.vertex_of[k][i];
        }
    }
    return best;
}

test "paves: a vertex is on a face's boundary exactly where it is a pave of the face's edge, the edge read through its merged ends, by a corner merged a zone off or not, gapped or not, either way round, mirrored, turned and far (the audit of 2026-12-18, A2)" {
    // The face's placement read the top's back edge by its own ends, the paves by the
    // merged ones: R within reach of the own segment and beyond it of the merged one was
    // placed on the top's boundary with no pave of the edge, and no touch, and A − B's
    // void was refused only later, by the solid's fans. Read through the merged ends, R is
    // a touch of the top there, refused where it pinches A − B (`pinchedAtPoint`)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (MERGED_R_Y) |r_y| for (MERGED_GAPS) |gap| for ([_]bool{ false, true }) |with_q| for ([_]*const [3]Vec3{ &MERGED_VOID, &MERGED_CROSSING }) |base| for (test_moves.MOVES, 0..) |move, m| {
        errdefer std.debug.print("R at y {e}, the corner's gap {e}, Q {}, crossing {}, move {d} ({s})\n", .{ r_y, gap, with_q, base == &MERGED_CROSSING, m, move.name });
        // On the edge both ways, or by its own segment (within the gap's reach) where Q
        // does not move its end
        const on_edge = r_y == -1.5e-5 or (r_y != -3.5e-5 and gap != 0 and !with_q);
        var a = try gappedBox(gap, &move.affine, &diag);
        defer a.deinit();
        var b = try apexes(r_y, base, with_q, &move.affine, &diag);
        defer b.deinit();
        for ([2][2]*const Body{ .{ &a, &b }, .{ &b, &a } }, [_]u1{ 0, 1 }) |operands, box_at| {
            var reached: pave.Stage = .operands;
            var run_diag = Diagnostics.init(testing.allocator);
            defer run_diag.deinit();
            var p = try pave.run(testing.allocator, operands[0], operands[1], tol, .{}, &run_diag, &reached);
            defer p.deinit();
            try boundaryIsPaved(&p);
            // R on the box's top: on its boundary or a touch
            const r = mergedNear(&p, 1 - box_at, move.affine.point(.{ MERGED_R_X, r_y, 0 }));
            var bounding = false;
            for (p.boundary.items) |on| bounding = bounding or (on.vertex == r and on.face.operand == box_at);
            var touching = false;
            for (p.touches.items) |t| touching = touching or (t.vertex == r and t.operand == box_at);
            try testing.expectEqual(on_edge, bounding);
            try testing.expectEqual(!on_edge, touching);
        }
        for ([_]pipeline.Op{ .difference, .@"union", .intersection }) |op| for ([2][2]*const Body{ .{ &a, &b }, .{ &b, &a } }) |operands| {
            errdefer std.debug.print("{s}, the box first {}\n", .{ @tagName(op), operands[0] == &a });
            var run_diag = Diagnostics.init(testing.allocator);
            defer run_diag.deinit();
            // A − B's void touches the top from inside: pinched; the rest made
            const pinched = base == &MERGED_VOID and op == .difference and operands[0] == &a;
            var result = pipeline.boolean(testing.allocator, operands[0], operands[1], op, .{}, &run_diag, null) catch {
                try testing.expect(pinched);
                try testing.expectEqual(diagnostics.Code.pinched, run_diag.first().?.code);
                continue;
            };
            defer result.deinit();
            try testing.expect(!pinched);
            var made = try check.run(testing.allocator, &result, .geometric);
            defer made.deinit(testing.allocator);
            for (made.findings.items) |finding| try testing.expect(finding.severity != .failure);
        };
    };
}

test "paves: a probe against an operand's face reads the face's boundary through its merged ends while the paves are live, where a corner merged from inside the face moves its edge in, mirrored, turned and far (the review of the audit of 2026-12-18, A2)" {
    // `classify.sameDomain` and `pipeline.lyingOn` place a fragment's sample against the
    // other operand's face (`planar_faces.placed`): by the face's own vertices the probe was
    // inside the top, by the merged ones the paves decide by on its boundary, where it says
    // nothing and the next sample decides
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (test_moves.MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d} ({s})\n", .{ m, move.name });
        var a = try gappedBox(0, &move.affine, &diag);
        defer a.deinit();
        const q = MERGED_Q_INSIDE;
        var t_in_place = try helpers.tetrahedron(q, vec.add(q, MERGED_Q_BASE[0]), vec.add(q, MERGED_Q_BASE[1]), vec.add(q, MERGED_Q_BASE[2]));
        defer t_in_place.deinit();
        var t = try transform.transform(testing.allocator, &t_in_place, &move.affine, .{}, &diag);
        defer t.deinit();
        const n = move.affine.vector(.{ 0, 0, 1 });
        var top: ?types.FaceIndex = null;
        for (a.faces.items, 0..) |f, i| {
            if (f.flags.tombstone) continue;
            const frame = planar_faces.frameOf(&a, types.FaceIndex.of(@intCast(i))).?;
            if (vec.dot(frame.z, n) > 0.99 and @abs(vec.dot(vec.sub(move.affine.point(.{ 5, -5, 0 }), frame.origin), frame.z)) < 1e-6) top = types.FaceIndex.of(@intCast(i));
        }
        const probe = move.affine.point(MERGED_PROBE);
        var reached: pave.Stage = .operands;
        var run_diag = Diagnostics.init(testing.allocator);
        defer run_diag.deinit();
        var p = try pave.run(testing.allocator, &a, &t, tol, .{}, &run_diag, &reached);
        defer p.deinit();
        try testing.expect(p.vertex_of[0][@backingInt(cornerOf(&a, move.affine.point(.{ 0, 0, 0 })))] == p.vertex_of[1][@backingInt(cornerOf(&t, move.affine.point(q)))]);
        try testing.expectEqual(in_face.Placed.inside, try planar_faces.placed(&a, .own, top.?, probe, 0, tol, &diag));
        try testing.expectEqual(in_face.Placed.boundary, try planar_faces.placed(&a, p.boundaryOf(0), top.?, probe, 0, tol, &diag));
    }
}

/// `body`'s vertex nearest `at`.
fn cornerOf(body: *const Body, at: Vec3) types.VertexIndex {
    var best: usize = 0;
    var nearest = std.math.inf(f64);
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const d = vec.distance(body.geometry.point(v.point), at);
        if (d < nearest) {
            nearest = d;
            best = i;
        }
    }
    return types.VertexIndex.of(@intCast(best));
}

test "paves: crossings as near to rounding are taken the steeper first, of one sine the shorter edge's, and two are a tie only as near and as steep" {
    const Crossing = pave.Crossing;
    const Piercing = pave.Piercing;
    // The gap, the sine and the span, in the order wanted: the first three as near to rounding
    const noise = 1e-17;
    const wanted = [_][3]f64{ .{ 1e-6 + noise, 0.9, 7 }, .{ 1e-6, 0.5, 1 }, .{ 1e-6, 0.5, 4 }, .{ 2e-6, 1, 1 } };
    const at = struct {
        fn at(w: [3]f64, i: usize) Crossing {
            return .{ .ea = .of(i), .eb = .of(0), .gap = w[0], .mid = vec.ZERO3, .sine = w[1], .span = w[2], .at_a = undefined, .at_b = undefined, .verdict = .same };
        }
        fn through(w: [3]f64, i: usize) Piercing {
            return .{ .k = 0, .e = .of(i), .f = .of(0), .steep = w[1], .span = w[2] };
        }
    };
    // By gap, as they come: the run as near is the first three
    for ([_][4]usize{ .{ 0, 1, 2, 3 }, .{ 1, 2, 0, 3 }, .{ 2, 1, 0, 3 }, .{ 2, 0, 1, 3 } }) |order| {
        var crossings: [4]Crossing = undefined;
        for (order, &crossings) |i, *c| c.* = at.at(wanted[i], i);
        Crossing.steeperAsNear(&crossings, tol);
        for (crossings, 0..) |c, i| try testing.expectEqual(types.EdgeIndex.of(i), c.ea);
        // And so are an edge's crossings of a face, which have no gap between them
        var piercings: [3]Piercing = undefined;
        for (order[0..3], &piercings) |i, *c| c.* = at.through(wanted[i], i);
        std.mem.sort(Piercing, &piercings, {}, Piercing.steeper);
        for (piercings, 0..) |c, i| try testing.expectEqual(types.EdgeIndex.of(i), c.e);
    }
    const first = at.at(.{ 1e-6, 0.5, 1 }, 0);
    try testing.expect(at.at(.{ 1e-6 + noise, 0.5, 4 }, 1).tiedWith(first, tol));
    try testing.expect(!at.at(.{ 2e-6, 0.5, 1 }, 1).tiedWith(first, tol));
    try testing.expect(!at.at(.{ 1e-6, 0.6, 1 }, 1).tiedWith(first, tol));
}
