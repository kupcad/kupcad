//! The overlay on the corpus the plan names: squares overlapping, touching, nested, sharing
//! part of an edge, three edges through one point, a bow tie, circles with squares and
//! with each other, tangent circles; each case checked by its faces' windings and areas.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const test_reorder = @import("../test_reorder.zig");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const incidence = @import("../geometry/incidence.zig");
const trig = @import("../math/trig.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const overlay = @import("overlay.zig");
const test_helpers = @import("../test_helpers.zig");
const oracle = @import("../boolean/oracle_test.zig");
const canonical = @import("../geometry/canonical.zig");
const movedPoint = test_helpers.movedPoint;
const Overlay = overlay.Overlay;
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;

/// The island family (the test of an island beside a circle in each quarter turn): the
/// circle, the islands' radius, and the shift after the turn, the numbers of the find it
/// was built around (the overlay fuzz target, 2026-11-19, bj).
const FAMILY_CIRCLE_CENTRE: Vec2 = .{ 3.25, 2.25 };
const FAMILY_CIRCLE_RADIUS: f64 = 3;
const FAMILY_ISLAND_RADIUS: f64 = 0.25;
const FAMILY_SHIFT: Vec2 = .{ 0.5, -1 };
/// The quarter turns of a whole turn, and the inputs of the family (the islands, the circle).
const QUARTER_TURNS: usize = 4;
const FAMILY_INPUTS: usize = 2;
/// The comparison of the nesting search with the scan of every segment (the audit of
/// 2026-12-07): rounds of random segments, lines and arcs on a coarse grid (so they share
/// ends, tie at crossings and touch the ray at vertices) or anywhere, and rays per round.
const NEST_ROUNDS: usize = 400;
const NEST_SEGMENTS_MOST: usize = 40;
const NEST_RAYS: usize = 12;
/// The comparison of the broad phase's sweeps with the scans they replace (the audit of
/// 2026-12-07): rounds of random boxes and points, coarse (ties of every bound) or fine.
const BROAD_ROUNDS: usize = 300;
const BROAD_BOXES_MOST: usize = 60;
/// How far inside a face its probe point is taken (`probeOf`), and the share of that
/// every circle must keep from it for the point to be in the face.
const PROBE_INSET: f64 = 1e-3;
const PROBE_CLEAR: f64 = 0.999;
/// How near the areas of a face in two turns of one arrangement are.
const TURNED_AREA_CLOSE: f64 = 1e-9;
/// Where a circle's four arcs end, as directions from its centre: its extremes, or its
/// lattice points (3, 4, 5), which no quarter turn brings to an extreme.
const EXTREME_ENDS = [QUARTER_TURNS]Vec2{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
const LATTICE_ENDS = [QUARTER_TURNS]Vec2{ .{ 4, -3 }, .{ 3, 4 }, .{ -4, 3 }, .{ -3, -4 } };
const LATTICE_HYPOTENUSE: f64 = 5;

/// The hair family (the test of an arc one of whose ends is the least double off an
/// extreme of its circle about the origin): the hair; the radii, whose product with the
/// hair rounds to nothing (0.25), ties and rounds to nothing (0.5) and is the hair (1);
/// the arc's other end as a direction from the centre before the quarter turn, a lattice
/// point or the opposite extreme (the arc then half the circle and a hair, its turn a
/// product with the hair: the nightly of 2026-11-22, db); and the probes, as shares of
/// the radius, at heights whose crossings of the circle are 6.8° or more from every end
/// of the family.
const HAIR: f64 = std.math.floatTrueMin(f64);
const HAIR_RADII = [_]f64{ 0.25, 0.5, 1 };
const HAIR_OTHER_ENDS = [_]Vec2{ .{ 0.6, -0.8 }, .{ 0, -1 } };
const HAIR_PROBE_HEIGHTS = [_]f64{ -0.5, 0.5 };
const HAIR_PROBE_XS = [_]f64{ -2, 0, 2 };

/// The stub family (the tests of an arc piece within the zone of its chord): the arc's
/// radius; the angles of the stub a line cuts off its end, each within the zone of its
/// chord (`√(8·zone/r)`, 4.5e-3 at this radius, is the most), the second the find's (the
/// nightly of 2026-11-20, bm); the angle of an arc past the zone of its chord; and the
/// angle the rest of the arc runs through.
const STUB_RADIUS: f64 = 4;
const STUB_ANGLES = [_]f64{ 3e-4, 1.2e-3, 4e-3 };
const STUB_PAST_CHORD: f64 = 1e-2;
/// How far the centre of the stub family's second circle (the outline's other arc, through
/// the first arc's ends) lies from the first's, across the line between those ends.
const STUB_SECOND_OFFSET: f64 = 2;

/// The grazing joins family (the test of two pies of one radius about corners a hair apart,
/// find ey): the corner, the radius, the start and end directions of the first pie (a join
/// at a corner of two lines) and of the second (a join at a cusp, its radial edge where
/// the two circles cross), the distances between the corners along the direction square
/// to the second's start (the find's 7.1e-5 among them), the moves (a turn and a shift as
/// the 2D chain fuzzer moves a sheet whole, the find's last), and how near each move's
/// area comes to the area in place.
const GRAZING_CORNER: Vec2 = .{ 5, 6 };
const GRAZING_RADIUS: f64 = 1.5;
const GRAZING_FIRST = [2]Vec2{ .{ 0.9701425001453318, 0.24253562503633322 }, .{ -0.9486832980505135, 0.31622776601683794 } };
const GRAZING_SECOND = [2]Vec2{ .{ 0.4472135954999579, 0.8944271909999159 }, .{ -0.4472135954999579, -0.8944271909999159 } };
const GRAZING_APART = [_]f64{ 7.0977e-5, 3e-5, 1.5e-4, 1e-3 };
const GRAZING_MOVES = [_]struct { angle: f64, shift: Vec2 }{
    .{ .angle = 0, .shift = .{ 0, 0 } },
    .{ .angle = PI / 2.0, .shift = .{ 0, 0 } },
    .{ .angle = 0.3, .shift = .{ 1e5, -2e5 } },
    .{ .angle = PI / 4.0, .shift = .{ 2e6, -3e6 } },
};
const GRAZING_AREA_CLOSE: f64 = 1e-6;
/// The seam crossing family (the test of a small circle crossing a larger one inside it by
/// a hair where both are split, find fi's family): the larger circle, the point the
/// smaller touches it at from inside (both split there and opposite it, as an outline
/// draws a circle), the smaller's radius, how far its centre is moved out across the
/// touch (a crossing whose two points are clear of the zone apart), and how far about the
/// touch the crossings and the split points lie (the half chord is 3.5e-4 and 1.1e-3).
const SEAM_CROSS_CENTRE: Vec2 = .{ 7.5, 4 };
const SEAM_CROSS_RADIUS: f64 = 3;
const SEAM_CROSS_SMALL: f64 = 0.5;
const SEAM_CROSS_DEPTHS = [_]f64{ 1e-7, 1e-6 };
const SEAM_CROSS_NEAR: f64 = 2e-3;
const STUB_REST: f64 = 1;
/// The crossing family (the audit of 2026-12-14, K4): segments crossing off the grid, each
/// pair once inside both, and a circle each crosses once or twice, given as three arcs
/// between points on it exactly (so no reorder splits it otherwise); the frames (four
/// quarter turns, mirrored and not), the reorder seeds (whose low bits also flip the
/// shapes), and room for the vertices.
const K4_LINES = [_][2]Vec2{
    .{ .{ 0.1, 0.3 }, .{ 2.7, 1.9 } },
    .{ .{ 0.4, 2.2 }, .{ 2.3, 0.1 } },
    .{ .{ -1.3, 0.35 }, .{ 2.9, 0.7 } },
};
const K4_CENTRE: Vec2 = .{ 1, 0.75 };
const K4_RADIUS: f64 = 1.25;
const K4_ARCS = [_]Vec2{ .{ 0.75, 1 }, .{ -1, 0.75 }, .{ 0, -1.25 } };
const K4_FRAMES: usize = 2 * QUARTER_TURNS;
const K4_SEEDS: u64 = 16;
const K4_POINTS_MOST: usize = 24;

/// The triple point family (the tests of three curves crossing pairwise within a zone or so
/// of one another, the locus target's overlay find of 2026-11-21, cb): two arcs whose
/// circles cross at about (2.5821, 4.3678), each with the chord back to its start, and a
/// triangle one of whose sides is the line from `TRIPLE_LINE_FROM` to `TRIPLE_LINE_TO`,
/// which passes that crossing 1.24 zones off and crosses each arc there within the zone of
/// the other: the cuts put each such crossing on the other arc, and each arc's piece from
/// the circles' crossing ran to a vertex 0.9 of the zone off its own circle.
const TRIPLE_ARC_A = overlay.InputEdge{ .a = .{ 3, 3.75 }, .b = .{ 1.2500000000000002, 2 }, .arc = .{ .c = .{ 1.6875, 3.3125 }, .r = 1.383496476323666, .ccw = true } };
const TRIPLE_ARC_B = overlay.InputEdge{ .a = .{ 0.25, 2.5 }, .b = .{ 2.5, 4.75 }, .arc = .{ .c = .{ 0.8125, 4.1875 }, .r = 1.7787811838447134, .ccw = true } };
const TRIPLE_LINE_FROM: Vec2 = .{ 0.75, 3.5 };
const TRIPLE_LINE_TO: Vec2 = .{ 5.5, 5.75 };
/// The triangle's third corner, far from the crossings.
const TRIPLE_CORNER: Vec2 = .{ 5.5, 1 };
/// The line's shifts in y: its distance from the circles' crossing about -2.3, -0.1,
/// 0.5, 0.9, 1.1, 1.24 (the find's), 1.3, 1.4, 2 and 3.9 zones, so that every crossing,
/// the two with the line only, or none lies within the zone of the third curve.
const TRIPLE_LINE_SHIFTS = [_]f64{ -2.5e-5, -1.4e-5, -8e-6, -4e-6, -1.5e-6, 0, 6e-7, 1.7e-6, 8e-6, 3e-5 };

/// The tangent family (the tests of an island beside two circles internally tangent at
/// their lowest points, the overlay welding them at one vertex a rounding off the smaller
/// circle's lowest point): the numbers of the overlay fuzz target's nightly find of
/// 2026-11-22 (da). The larger circle as four quarter arcs, its lowest vertex a rounding
/// west of its lowest point; the smaller circle's centres and radii, the find's (each a
/// rounding off (2.25, 2.5) and 2.5, so its lowest point is 8.9e-16 below the larger's)
/// and the exact ones; the island, its west vertex a rounding above the tangent height as
/// `r·sin π` puts it, and the heights of that vertex the family draws.
const TANGENT_LARGE_CENTRE: Vec2 = .{ 2.25, 3 };
const TANGENT_LARGE_RADIUS: f64 = 3;
const TANGENT_LARGE_ENDS = [QUARTER_TURNS]Vec2{ .{ 5.25, 3 }, .{ 2.25, 6 }, .{ -0.75, 3.0000000000000004 }, .{ 2.2499999999999996, 0 } };
const TANGENT_SMALL_CENTRES = [_]Vec2{ .{ 2.2500000000000004, 2.4999999999999996 }, .{ 2.25, 2.5 } };
const TANGENT_SMALL_RADII = [_]f64{ 2.5000000000000004, 2.5 };
const TANGENT_ISLAND_CENTRE: Vec2 = .{ 4.250000000000001, 0 };
const TANGENT_ISLAND_RADIUS: f64 = 0.25;
const TANGENT_ISLAND_RISES = [_]f64{ 3.061616997868383e-17, 0, -3.061616997868383e-17, 4.440892098500626e-16 };

/// The lowest-point family (the tests of an island whose ray runs through a circle's
/// lowest point, a vertex of the circle and of a polygon a rounding off that point): the
/// circle, as the find had it (the overlay fuzz target, 2026-11-20, bo); the vertex's
/// place from the lowest point, in steps of the doubles there (8.9e-16 along x, 4.4e-16
/// along y: the find's welded vertex was 2 east and 9 up); where the polygon's sides come
/// to the vertex from above and leave it to below, from the lowest point; its last
/// corner; and the island, east of the circle on the lowest point's height.
const LOWEST_CENTRE: Vec2 = .{ 4.500000000000001, 3 };
const LOWEST_RADIUS: f64 = 0.25;
const LOWEST_X_STEP: f64 = 0x1p-50;
const LOWEST_Y_STEP: f64 = 0x1p-51;
const LOWEST_X_STEPS = [_]f64{ -2, 0, 2 };
const LOWEST_Y_STEPS = [_]f64{ -4, 0, 4, 9 };
const LOWEST_FROM = [_]Vec2{ .{ 1.5, 3 }, .{ -1.5, 3 } };
const LOWEST_TO = [_]Vec2{ .{ -1, -2 }, .{ -2, -1 }, .{ 1, -2 } };
const LOWEST_LAST: Vec2 = .{ 4.5, -1 };
const LOWEST_ISLAND: Vec2 = .{ 1.5, 0 };
const LOWEST_ISLAND_RADIUS: f64 = 0.25;
/// Find ds's tangent cluster (`tangentCluster`): the tangency, the larger and smaller
/// circles' radii, the crossing circle's radius and its centre's offset east of the line,
/// how far the line runs each way; the crossings' rises along the line (the find's
/// 0.0247, where the two circles are 7.8e-6 apart, nearer the tangency and farther, where
/// they are a zone apart and more) and the shifts (none, and far out).
const CLUSTER_TANGENCY: Vec2 = .{ 0, 4.75 };
const CLUSTER_LARGE: f64 = 3.25;
const CLUSTER_SMALL: f64 = 3;
const CLUSTER_CROSS_R: f64 = 2.3717082451262845;
const CLUSTER_CROSS_DX: f64 = 2;
const CLUSTER_LINE: f64 = 1;
const CLUSTER_RISES = [_]f64{ 0.024754878398197, 0.015, 0.02, 0.028, 0.035, 0.05 };
const CLUSTER_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
/// Find dz (the overlay fuzz target on 9015ab26): its arrangement as drawn, three inputs;
/// at (2.5, 3) a line of the second input tangent to its circle about (3.875, 4.375) and
/// across the third input's circle about (3.875, 1.625), with a line of the third.
const DZ_INPUTS = [_][]const overlay.InputEdge{
    &.{
        .{ .a = .{ 0.25, 0.5 }, .b = .{ -0.25, 0.5 }, .arc = .{ .c = .{ 5e-324, 0.5 }, .r = 0.25, .ccw = true } },
        .{ .a = .{ -0.25, 0.5 }, .b = .{ 0.25, 0.5 }, .arc = .{ .c = .{ 5e-324, 0.5 }, .r = 0.25, .ccw = true } },
        .{ .a = .{ 4.0, 0.25 }, .b = .{ 3.5, 0.25000000000000006 }, .arc = .{ .c = .{ 3.75, 0.25 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 3.5, 0.25000000000000006 }, .b = .{ 4.0, 0.25 }, .arc = .{ .c = .{ 3.75, 0.25 }, .r = 0.25, .ccw = false } },
    },
    &.{
        .{ .a = .{ 5.25, 5.75 }, .b = .{ 3.75, 5.75 }, .arc = .{ .c = .{ 4.5, 5.0 }, .r = 1.0606601717798212, .ccw = false } },
        .{ .a = .{ 3.75, 5.75 }, .b = .{ 3.0, 1.0 }, .arc = .{ .c = .{ 1.0, 3.75 }, .r = 3.400367627183861, .ccw = true } },
        .{ .a = .{ 3.0, 1.0 }, .b = .{ 3.25, 1.0 }, .arc = .{ .c = .{ 3.125, 1.0625 }, .r = 0.13975424859373686, .ccw = false } },
        .{ .a = .{ 3.25, 1.0 }, .b = .{ 3.25, 2.25 }, .arc = .{ .c = .{ 3.875, 1.625 }, .r = 0.8838834764831844, .ccw = false } },
        .{ .a = .{ 3.25, 2.25 }, .b = .{ 0.5, 5.0 } },
        .{ .a = .{ 0.5, 5.0 }, .b = .{ 0.7500000000000001, 2.0 } },
        .{ .a = .{ 0.7500000000000001, 2.0 }, .b = .{ 5.25, 3.0 } },
        .{ .a = .{ 5.25, 3.0 }, .b = .{ 5.25, 5.75 }, .arc = .{ .c = .{ 3.875, 4.375 }, .r = 1.9445436482630056, .ccw = false } },
        .{ .a = .{ 3.2500000000000004, 5.0 }, .b = .{ 3.75, 5.5 } },
        .{ .a = .{ 3.75, 5.5 }, .b = .{ 1.5, 3.25 } },
        .{ .a = .{ 1.5, 3.25 }, .b = .{ 0.75, 1.0 }, .arc = .{ .c = .{ 1.6875, 1.9375 }, .r = 1.3258252147247767, .ccw = false } },
        .{ .a = .{ 0.75, 1.0 }, .b = .{ 0.5, 5.75 } },
        .{ .a = .{ 0.5, 5.75 }, .b = .{ 4.5, 4.0 }, .arc = .{ .c = .{ 2.9375, 5.875 }, .r = 2.4407030237208294, .ccw = true } },
        .{ .a = .{ 4.5, 4.0 }, .b = .{ 0.0, 0.25 }, .arc = .{ .c = .{ 3.1875, 1.0 }, .r = 3.274546724357434, .ccw = false } },
        .{ .a = .{ 0.0, 0.25 }, .b = .{ 0.0, 3.75 }, .arc = .{ .c = .{ -1.75, 2.0 }, .r = 2.4748737341529163, .ccw = false } },
        .{ .a = .{ 0.0, 3.75 }, .b = .{ 3.2500000000000004, 5.0 } },
    },
    &.{
        .{ .a = .{ 1.5, 1.0 }, .b = .{ 0.0, 0.25 }, .arc = .{ .c = .{ 0.9375, 0.25 }, .r = 0.9375, .ccw = false } },
        .{ .a = .{ 0.0, 0.25 }, .b = .{ 5e-324, 5.25 } },
        .{ .a = .{ 5e-324, 5.25 }, .b = .{ 2.5, 5.5 }, .arc = .{ .c = .{ 1.375, 4.125 }, .r = 1.776583800443987, .ccw = true } },
        .{ .a = .{ 2.5, 5.5 }, .b = .{ 2.5, 0.25 } },
        .{ .a = .{ 2.5, 0.25 }, .b = .{ 5.5, 4.75 } },
        .{ .a = .{ 5.5, 4.75 }, .b = .{ 5.75, 2.75 } },
        .{ .a = .{ 5.75, 2.75 }, .b = .{ 6.000000000000001, 1.0 }, .arc = .{ .c = .{ 5.4375, 1.8124999999999998 }, .r = 0.9882117688026187, .ccw = true } },
        .{ .a = .{ 6.000000000000001, 1.0 }, .b = .{ 1.5, 1.0 } },
        .{ .a = .{ 1.5, 1.0 }, .b = .{ 5.75, 1.0 } },
        .{ .a = .{ 5.75, 1.0 }, .b = .{ 5.75, 3.25 } },
        .{ .a = .{ 5.75, 3.25 }, .b = .{ 2.5000000000000004, 0.25 }, .arc = .{ .c = .{ 5.625, 0.12500000000000022 }, .r = 3.127499000799201, .ccw = true } },
        .{ .a = .{ 2.5000000000000004, 0.25 }, .b = .{ 5.25, 0.25 }, .arc = .{ .c = .{ 3.875, 1.6249999999999998 }, .r = 1.9445436482630052, .ccw = false } },
        .{ .a = .{ 5.25, 0.25 }, .b = .{ 3.25, 5.75 }, .arc = .{ .c = .{ 1.5, 2.0 }, .r = 4.138236339311712, .ccw = true } },
        .{ .a = .{ 3.25, 5.75 }, .b = .{ 0.25, 4.75 }, .arc = .{ .c = .{ 2.0, 4.5 }, .r = 1.7677669529663689, .ccw = false } },
        .{ .a = .{ 0.25, 4.75 }, .b = .{ 2.25, 0.25 }, .arc = .{ .c = .{ 0.125, 2.0 }, .r = 2.752839443193155, .ccw = false } },
        .{ .a = .{ 2.25, 0.25 }, .b = .{ 1.5, 1.0 }, .arc = .{ .c = .{ 2.25, 1.0 }, .r = 0.75, .ccw = true } },
    },
};
/// The moves it is taken through: the find's turn (the crossing on the circle's ray
/// exactly), in each quarter turn, a hair off it, and its shifts.
const DZ_TURNS = [_]f64{ 0.7853981633974483, 0.7853981633974483 + 1e-12, 0.7853981633974483 - 1e-9, 0 };
const DZ_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 1e5, -2e5 }, .{ 3e5, -3e5 } };
/// Find eb (the overlay's ReleaseSafe session on 9015ab26), reduced to the four rings it
/// needs, two inputs: two circles tangent outside at (3.75, 3.5), radii 1 and 1.75, the
/// line x = 3.75 tangent to both there and a line through it, each a ring's; and two
/// arcs of a third ring ending there. The find's move (a hair's turn, 2e6 out) welds the
/// tangency 9.4e-6 off both circles, the smaller's piece from it ending 1.5e-5 outside
/// the larger's circle. The family's turns (none, the find's hair either way and twice
/// it, a tenth of it, 0.3, a quarter and a half turn past the hair) and shifts (none, the
/// find's either way, 3e5).
const EB_INPUTS = [_][]const overlay.InputEdge{
    &.{
        .{ .a = .{ 3.75, 3.5 }, .b = .{ 2.75, 4.5 }, .arc = .{ .c = .{ 2.75, 3.5 }, .r = 1, .ccw = false } },
        .{ .a = .{ 2.75, 4.5 }, .b = .{ 0.7500000000000001, 2.5 }, .arc = .{ .c = .{ 2.75, 2.5 }, .r = 2, .ccw = true } },
        .{ .a = .{ 0.7500000000000001, 2.5 }, .b = .{ 5.5, 1.75 } },
        .{ .a = .{ 5.5, 1.75 }, .b = .{ 3.75, 3.5 }, .arc = .{ .c = .{ 5.5, 3.5 }, .r = 1.75, .ccw = false } },
        .{ .a = .{ 3.75, 6 }, .b = .{ 3.75, 0.5 } },
        .{ .a = .{ 3.75, 0.5 }, .b = .{ 5.75, 5.75 } },
        .{ .a = .{ 5.75, 5.75 }, .b = .{ 3.5, 4.25 }, .arc = .{ .c = .{ 5.375, 3.875 }, .r = 1.9121323175972944, .ccw = false } },
        .{ .a = .{ 3.5, 4.25 }, .b = .{ 4.25, 3.5 }, .arc = .{ .c = .{ 4.25, 4.25 }, .r = 0.75, .ccw = true } },
        .{ .a = .{ 4.25, 3.5 }, .b = .{ 2, 1.25 }, .arc = .{ .c = .{ 4.25, 1.25 }, .r = 2.25, .ccw = false } },
        .{ .a = .{ 2, 1.25 }, .b = .{ 1, 1.25 } },
        .{ .a = .{ 1, 1.25 }, .b = .{ 3.75, 6 }, .arc = .{ .c = .{ 0, 5 }, .r = 3.881043674065006, .ccw = true } },
    },
    &.{
        .{ .a = .{ 0, 0 }, .b = .{ 4.9406564584124654e-324, 6 } },
        .{ .a = .{ 4.9406564584124654e-324, 6 }, .b = .{ 3.5, 2 } },
        .{ .a = .{ 3.5, 2 }, .b = .{ 0.75, 2.25 } },
        .{ .a = .{ 0.75, 2.25 }, .b = .{ 3.7500000000000004, 3.5 }, .arc = .{ .c = .{ 1.625, 4.375 }, .r = 2.2980970388562794, .ccw = true } },
        .{ .a = .{ 3.7500000000000004, 3.5 }, .b = .{ 0, 0 }, .arc = .{ .c = .{ 3.625, -0.12500000000000022 }, .r = 3.627154532136727, .ccw = false } },
        .{ .a = .{ 5.75, 5.5 }, .b = .{ 2.2500000000000004, 2 } },
        .{ .a = .{ 2.2500000000000004, 2 }, .b = .{ 3.75, 6 }, .arc = .{ .c = .{ 1, 4.75 }, .r = 3.0207614933986435, .ccw = true } },
        .{ .a = .{ 3.75, 6 }, .b = .{ 2.25, 1 } },
        .{ .a = .{ 2.25, 1 }, .b = .{ 5.25, 6 } },
        .{ .a = .{ 5.25, 6 }, .b = .{ 2, 2 }, .arc = .{ .c = .{ 5.625, 2.375 }, .r = 3.6443449342783127, .ccw = true } },
        .{ .a = .{ 2, 2 }, .b = .{ 2.2500000000000004, 2 } },
        .{ .a = .{ 2.2500000000000004, 2 }, .b = .{ 5.75, 5.5 } },
    },
};
const EB_TURN: f64 = 1e-6;
const EB_SHIFT: Vec2 = .{ 2e6, -3e6 };
const EB_TURNS = [_]f64{ 0, EB_TURN, -EB_TURN, 2 * EB_TURN, EB_TURN / 10, 0.3, PI / 2.0 + EB_TURN, PI + EB_TURN };
const EB_SHIFTS = [_]Vec2{ .{ 0, 0 }, EB_SHIFT, .{ -EB_SHIFT[0], -EB_SHIFT[1] }, .{ 3e5, -3e5 } };

/// Find hy's tangent lens (`tangentLens`): a side along the x axis through the vertex
/// `LENS_VERTEX`, and an arc leaving the vertex along it, about a centre `LENS_RADIUS`
/// above, to an end `LENS_ALONG` east, moved `LENS_IN` zones off its circle towards the
/// side (the find's 0.006 and 0.9: its end within the zone of the side, the piece through
/// its ends dipping under the side and back over it); the region over the arc closed by
/// `LENS_TOP` and `LENS_WEST`; a third region's corner on the side `LENS_BEFORE` short of
/// the arc's end (the find's 3.2e-5: the side runs to it along the axis and then up to
/// the arc's end, so the arc is no one edge with a line between its ends), its other
/// corners `LENS_BELOW` under it and `LENS_SPREAD` either side; the shifts (none, and
/// far out).
const LENS_VERTEX: Vec2 = .{ 4, 1 };
const LENS_RADIUS: f64 = 1;
const LENS_ALONG = [_]f64{ 0.003, 0.0045, 0.006, 0.008 };
const LENS_IN = [_]f64{ 0, 0.5, 0.7, 0.9, 0.95, 0.99 };
const LENS_BEFORE = [_]f64{ 3.2e-5, 2e-4 };
const LENS_TOP: f64 = 0.5;
const LENS_WEST: f64 = 0.5;
const LENS_BELOW: f64 = 0.3;
const LENS_SPREAD: f64 = 0.1;
const LENS_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };

/// The opposite-ways family (the test of curves leaving a vertex the opposite ways along
/// the x axis, one put in a half by where it parts from the axis, find ga): drawn about
/// the vertex with the tangent along the x axis, then turned by a tilt and moved to
/// `AXIS_VERTEX`. An arc of radius `AXIS_ARC_RADIUS` leaving west, bending up (about a
/// centre above the vertex), through `AXIS_ARC_SWEEP`; leaving east (`AxisEast`), a line
/// tilted down by half the tilt (so half of it up once turned), `AXIS_LINE_LENGTH` long or
/// `AXIS_SHORT_LENGTH`, or an arc of radius `AXIS_SHORT_RADIUS` tangent to the first
/// outside, bending down, `AXIS_SHORT_LENGTH` long (as the find's round join was: a curve
/// that short is sampled no farther, its sample its middle); and a line leaving south.
/// Two regions, the first above the curve leaving east (bounded by it, `AXIS_TOP` and the
/// west arc), the second below it (by the south line, `AXIS_SOUTH` long, and the corner
/// `AXIS_SIDE`). The tilts (the west arc's first sample, 100 zones along, under the axis
/// within the zone, parting from it above (1e-3, 1.5e-3, 2e-3) or below (3e-3, 1e-2),
/// and clear of it (3e-2));
/// the moves (a turn about the origin, then a shift, as the 2D chain fuzzer moves a sheet
/// whole: the find's 0.3 and (1000, -2000) among them; a half turn brings the curves back
/// along the axis the other way round).
const AXIS_VERTEX: Vec2 = .{ 1.5, 0.5 };
const AXIS_ARC_RADIUS: f64 = 2.5;
const AXIS_ARC_SWEEP: f64 = 0.5;
const AXIS_LINE_LENGTH: f64 = 2;
const AXIS_SHORT_RADIUS: f64 = 1.5;
const AXIS_SHORT_LENGTH: f64 = 2e-3;
const AXIS_SOUTH: f64 = 2;
const AXIS_TOP: Vec2 = .{ 2, 2 };
const AXIS_SIDE: Vec2 = .{ 2, -1 };
const AxisEast = enum { line, short_line, short_arc };
const AXIS_TILTS = [_]f64{ 1e-3, 1.5e-3, 2e-3, 3e-3, 1e-2, 3e-2 };
const AXIS_MOVES = [_]struct { angle: f64, shift: Vec2 }{
    .{ .angle = 0, .shift = .{ 0, 0 } },
    .{ .angle = 0, .shift = .{ 3.6e6, 0 } },
    .{ .angle = 1e-6, .shift = .{ 2e6, -3e6 } },
    .{ .angle = 0.3, .shift = .{ 1000, -2000 } },
    .{ .angle = PI / 4.0, .shift = .{ 2e6, -3e6 } },
    .{ .angle = -PI / 4.0, .shift = .{ -3e6, 2e6 } },
    .{ .angle = PI / 2.0, .shift = .{ 0, 0 } },
    .{ .angle = PI, .shift = .{ 0, 0 } },
    .{ .angle = PI, .shift = .{ 3.6e6, 0 } },
};
/// How near a moved region's area comes to its area in place.
const AXIS_AREA_CLOSE: f64 = 1e-6;

/// Where a circle's four arcs end: at its extremes exactly; at its extremes as their
/// angles' cosine and sine give them (`angled`: as the fuzzer and a caller working in
/// angles draw an arc, an end a rounding to one side of the extreme, 3.25 − 5.5e-16 for
/// 3.25); or at its lattice points.
const Ends = enum { extremes, angled, lattice };

/// A case of the island family: what the island's line passes through (the ray from its
/// leftmost point to −x, which `nestCycles` places it by), where the circle's arcs end,
/// and the island's centre from the circle's as the overlay is given them.
const IslandLineCase = struct {
    name: []const u8,
    ends: Ends,
    island: Vec2,
};

const ISLAND_LINE_CASES = [_]IslandLineCase{
    .{ .name = "the circle's lowest point, no arc's end there", .ends = .lattice, .island = .{ 2.25, -FAMILY_CIRCLE_RADIUS } },
    .{ .name = "the circle's lowest point, two arcs' end", .ends = .extremes, .island = .{ 2.25, -FAMILY_CIRCLE_RADIUS } },
    .{ .name = "the circle's lowest point, two arcs' end a rounding off it", .ends = .angled, .island = .{ 2.25, -FAMILY_CIRCLE_RADIUS } },
    .{ .name = "the circle's highest point, no arc's end there", .ends = .lattice, .island = .{ 2.25, FAMILY_CIRCLE_RADIUS } },
    .{ .name = "the circle's highest point, two arcs' end", .ends = .extremes, .island = .{ 2.25, FAMILY_CIRCLE_RADIUS } },
    .{ .name = "the circle's highest point, two arcs' end a rounding off it", .ends = .angled, .island = .{ 2.25, FAMILY_CIRCLE_RADIUS } },
    .{ .name = "an arc's end where the circle crosses the line, the island outside", .ends = .lattice, .island = .{ 3.5, endOf(.lattice, 0, FAMILY_CIRCLE_RADIUS)[1] } },
    .{ .name = "an arc's end where the circle crosses the line, the island inside", .ends = .lattice, .island = .{ 0, endOf(.lattice, 2, FAMILY_CIRCLE_RADIUS)[1] } },
    .{ .name = "the circle's east and west points, arcs' ends, the island outside", .ends = .extremes, .island = .{ 3.5, 0 } },
    .{ .name = "the circle's east and west points, arcs' ends, the island inside", .ends = .extremes, .island = .{ 1, 0 } },
    .{ .name = "the circle's east and west points, arcs' ends a rounding off them, the island outside", .ends = .angled, .island = .{ 3.5, 0 } },
    .{ .name = "the circle's east and west points, arcs' ends a rounding off them, the island inside", .ends = .angled, .island = .{ 1, 0 } },
    .{ .name = "the circle between its arcs' ends, the island outside", .ends = .lattice, .island = .{ 3.5, 0.5 } },
    .{ .name = "the circle between its arcs' ends, the island inside", .ends = .lattice, .island = .{ 1, 0.5 } },
};

/// The west family (the audit of 2026-12-06, D1, found by an arranged-pieces search): a
/// vertex, a line leaving it west along the x axis, and an arc leaving it west whose
/// stored circle (radius 29.9, centre above, the vertex welded 5.1e-6 over it) runs
/// 5.1e-6 under the axis all along the piece, rising 1.5e-10 from the circle's point
/// under the vertex; the piece's far end 1.04e-5 under the axis, past the zone of the
/// line, so nothing is cut or merged.
const WEST_VERTEX: Vec2 = .{ 1.757865777227559, 1.8177430038445552 };
const WEST_LINE_END: Vec2 = .{ 1.7545726801856587, 1.8177430038445552 };
const WEST_ARC: overlay.InputEdge = .{ .a = WEST_VERTEX, .b = .{ 1.7576742518663346, 1.8177326074429425 }, .arc = .{ .c = .{ 1.7578666849919695, 31.759377194371545 }, .r = 29.94163933487607, .ccw = false } };
const WEST_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };

/// The double tangency family (find ic): a point where a line, or a circle of its own
/// radius beyond it, touches a circle whose radius is a rounded square root, √11.25
/// (the line a rounding inside it, its roots 8.4e-8 apart; the circles crossing by
/// the rounding), and a second line through it touches a second circle of radius 1.25; how
/// near the point the arrangement has its one vertex there, and the shifts it is moved by.
const IC_TOUCH: Vec2 = .{ 4.5, 3.75 };
const IC_ROUNDED_CENTRE: Vec2 = .{ 3, 6.75 };
const IC_BEYOND_CENTRE: Vec2 = .{ 6, 0.75 };
const IC_ROUNDED_RADIUS: f64 = 3.3541019662496847;
const IC_EXACT_CENTRE: Vec2 = .{ 5.75, 3.75 };
const IC_EXACT_RADIUS: f64 = 1.25;
const IC_NEAR: f64 = 1e-3;
const IC_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
/// How far apart the touches of find ic's family are moved (`IC_TOUCH`'s two pairs), in
/// zones: the audit's W5 probe's, and either side of it.
const IC_APART = [_]f64{ 0.3, 0.5, 0.8 };

const ARRANGED = [_]struct { v: Vec2, curves: [5]ArrangedCurve }{
    .{ .v = .{ 3.9010188172676057, 8.187130150446563 }, .curves = .{
        .{ .b = .{ 3.9008038178025624, 8.187119985465955 }, .arc = .{ .c = .{ 3.9010168677756987, 8.541776083984322 }, .r = 0.3546514167650756, .ccw = false } },
        .{ .b = .{ 3.9012802764300525, 8.18713015044574 } },
        .{ .b = .{ 3.9015820021682472, 8.18713014777079 } },
        .{ .b = .{ 3.8979953822365885, 8.187130150446563 } },
        .{ .b = .{ 3.8528723735973562, 8.186627722557407 }, .arc = .{ .c = .{ 3.9010258938550315, 5.866289621114108 }, .r = 2.3208382641901366, .ccw = true } },
    } },
    .{ .v = .{ 1.757865777227559, 1.8177430038445552 }, .curves = .{
        .{ .b = .{ 1.7634200914083473, 1.8177430042484257 } },
        .{ .b = .{ 1.7545726801856587, 1.8177430038445552 } },
        .{ .b = .{ 1.7576742518663346, 1.8177326074429425 }, .arc = .{ .c = .{ 1.7578666849919695, 31.759377194371545 }, .r = 29.94163933487607, .ccw = false } },
        .{ .b = .{ 1.7582201628262886, 1.8177430038445552 } },
        .{ .b = .{ 1.7579078639421253, 1.8177424843252898 }, .arc = .{ .c = .{ 1.72567793917846, 18.89563065094357 }, .r = 17.07791847726222, .ccw = true } },
    } },
    .{ .v = .{ 29339.919505799327, 260855.92547671453 }, .curves = .{
        .{ .b = .{ 29339.918923152207, 260855.92547459377 }, .arc = .{ .c = .{ 29339.919506044294, 260856.22130276324 }, .r = 0.29582903389286797, .ccw = false } },
        .{ .b = .{ 29339.919546311845, 260855.92548782539 }, .arc = .{ .c = .{ 29339.919505622845, 260853.43822859955 }, .r = 2.487254024042928, .ccw = false } },
        .{ .b = .{ 29339.921151423856, 260855.92547671453 } },
        .{ .b = .{ 29339.918233691533, 260855.9254760388 } },
        .{ .b = .{ 29339.91901338439, 260855.9254756733 }, .arc = .{ .c = .{ 29339.919505799327, 260855.80904043542 }, .r = 0.11643627911621511, .ccw = true } },
    } },
};

/// Find hy's stored circle, the audit's D2: radius 1e4 through the vertex at the
/// origin, its lowest point at x = 0.15, counter-clockwise, under the x axis from the
/// vertex to x = 0.3, 1.1e-6 under it at most; the arc's far end 0.4 along, raised by
/// `rise` within the zone.
const HY_STORED: overlay.Arc = .{ .c = .{ 0.15, 9999.999998875 }, .r = 1e4, .ccw = true };
const HY_STORED_END: f64 = 0.4;

/// Find jf's three circles (the 2D chain fuzzer's find jf on ac081269, a union shrunk 0.5
/// with round joins): an arc of the sheet about (−2, 4), the band's offset of another about
/// (1, 4) and a round join's circle about (0, 3 − √3), crossing pairwise 1.06 to 1.18 zones
/// apart near (0.4854, 1.3879). The join's radius grown `JF_JOIN_STEPS` zones puts each
/// crossing about 2 or 1.4 zones off the circle it is not on (cut nowhere), 0.9 to 1 zones
/// (every crossing cut onto the third circle), within the zone of the other two (welded,
/// or at one point), or as in the find (0): two crossings within the zone of the third
/// circle and the first 1.025 zones off it. Each turned every `1/JF_TURNS` of a turn (the
/// find's frame had the x axis through the first crossing between each of its two pieces'
/// tangent and its chord), mirrored, shifted by `JF_SHIFTS`, and given in either order.
const JF_CENTRES = [3]Vec2{ .{ -2, 4 }, .{ 1, 4 }, .{ 0, 1.2679491924311228 } };
const JF_RADII = [3]f64{ 3.605551275463989, 2.6622776601683795, 0.5 };
const JF_JOIN_STEPS = [_]f64{ -3, -2.5, -2, -1.5, -1, -0.5, 0, 0.5, 1 };
const JF_TURNS: usize = 24;
const JF_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
/// The seam family (finds jn, jo): one circle given twice, by two inputs or by one, each
/// copy in halves or quarters, the second's split started on the first's ends, a quarter
/// turn on or an eighth: the
/// circle's directions from its centre by eighths, the extremes exact; how many eighths a
/// split starts on; the circle (jn's), and the shifts after the turn (jn's the second).
const JN_EIGHTHS: usize = 8;
const JN_STARTS = [_]usize{ 0, 2, 1 };
const JN_PARTS = [_]usize{ 2, 4 };
const JN_CENTRE: Vec2 = .{ 6, 4.5 };
const JN_RADIUS: f64 = 2;
const JN_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 1e5, -2e5 } };
/// The seam review's family (the review of 2026-12-15, cases A to G): a circle given twice,
/// each copy split in 2, 3 or 4 arcs, the second's split started on the first's or an
/// eighth or a quarter turn on, by one input or two, the whole turned by twelfths of a
/// half turn, mirrored and shifted far out; with a triangle touching the circle an eighth
/// turn round from the first copy's start, or none (case D). The triangle's side along
/// the tangent reaches `SEAM_SIDE` either side of the touch, its far corner `SEAM_APEX`
/// out from the centre in radii.
const SEAM_SPLITS = [_]usize{ 2, 3, 4 };
const SEAM_OFFSETS = [_]f64{ 0, 0.25 * PI, 0.5 * PI };
const SEAM_TURNS: usize = 24;
const SEAM_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const SEAM_SIDE: f64 = 1.5;
const SEAM_APEX: f64 = 2.5;
/// The review's families of 2026-12-15 (`CopyShape`): their frames, turned by twelfths of a
/// half turn and a tenth of a radian more (no turn an exact quarter), mirrored or not,
/// shifted or not; the random rounds; the seams' distances from a touch, in zones (iw's
/// mechanism); the seams' distances from two circles' crossing, in zones, and the
/// distance of seams far from it, in radians.
const COPY_TURNS: usize = 24;
const COPY_TURN_OFF: f64 = 0.1;
const COPY_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const COPY_FRAMES: usize = COPY_TURNS * 2 * COPY_SHIFTS.len;
const COPY_ROUNDS: usize = 300;
const COPY_ROUND_SEED: u64 = 0x5eed;
const COPY_GRID: usize = 24;
const NEAR_TOUCH_ZONES = [_]f64{ 0, 1.5, 3, 10, 100, 300, 600, 2000 };
const NEAR_CROSSING_ZONES = [_]f64{ 0, 0.2, 0.4, 0.45 };
const FAR_FROM_CROSSING: f64 = 1;
/// The touch-at-a-seam family (finds jv, jw): a circle and another touching it outside,
/// given twice; the touch's angle about the first; how far a seam not at the touch is
/// turned from it; every how many of the review's frames are taken.
const TOUCH_FIRST: Vec2 = .{ 1.75, 2.5 };
const TOUCH_FIRST_RADIUS: f64 = 1;
const TOUCH_SECOND_RADIUS: f64 = 0.5;
const TOUCH_ANGLE: f64 = PI / 2.0;
const TOUCH_SEAM_OFF: f64 = 0.4;
const TOUCH_FRAME_STEP: usize = 3;
/// The whole-arc family: the gaps, in radians on the unit circle, of an arc closing the
/// circle with one of nearly a whole turn (within the zone, welded; and past it), the
/// angles the gap starts at, and how far a second input's circle crossing it is offset;
/// the radii, in zones, of circles given so whose diameter is within the zone (nothing)
/// and the zone exactly (refused, D27).
const WHOLE_GAPS = [_]f64{ 2e-6, 5e-6, 8e-6, 2e-5 };
const WHOLE_STARTS = [_]f64{ 0, 0.7, PI / 2.0 };
const WHOLE_CROSSING: Vec2 = .{ 1.2, 0.3 };
const WHOLE_SPECK_RADIUS: f64 = 0.4;
/// The seam review's families (2026-12-15, `SeamShape`): every how many of the review's
/// frames are taken; where a seam far from every feature is put (radians past the
/// feature's); the angle of the half disc's corner; the distances, in zones, of a seam
/// near a touch; the radius of the circle touching the unit one (and how far the touch's
/// vertex may lie from it); the stress family's
/// rounds, seed, seam offsets (in zones, then radians), and where its touch and its
/// other feature lie on the unit circle.
const SEAM_FRAME_STEP: usize = 3;
/// How far inside a face the seam families count its windings, and how far from every
/// circle that point must be to be counted.
const SEAM_PROBE_INSET: f64 = 2e-5;
const SEAM_PROBE_CLEAR: f64 = 0.9e-5;
const SEAM_FAR: f64 = 0.37 * PI;
const SEAM_CORNER: f64 = 0.3;
const SEAM_NEAR_ZONES = [_]f64{ 0, 0.3, 0.6, 0.9, 1.4, -1.6, 3, 1e5 };
const SEAM_TOUCH_RADIUS: f64 = 0.4;
/// How far the touch vertex may lie from where the circles touch: their rounding, 3e5 out.
const SEAM_TOUCH_SLACK: f64 = 1e-9;
const SEAM_ROUNDS: usize = 4000;
const SEAM_SEED: u64 = 0xfeed_0002;
const SEAM_OFF_ZONES = [_]f64{ 0, 0.5, -0.5, 0.9, 1.4, -1.6, 5, -5, 20, -20 };
const SEAM_OFF_ANGLES = [_]f64{ 0.3, 1.9 };
const SEAM_TOUCH_AT: f64 = 0.7;
const SEAM_FEATURE_AT: f64 = 0.7 + 1.1;
const WHOLE_AT_ZONE_RADIUS: f64 = 0.5;

/// The line-tangent family (touch or crossing of a line and a circle, Leo 2026-12-15): the
/// turns of its frames (`k·π/12` and one of 1 rad), their shifts; where on the unit circle
/// a triangle's side is tangent to it, half that side's length and the apex's height from
/// it (outside the disc or into it); the circle's seam at the tangent point or this far
/// past it; the side's place, signed, in the band of the frame (`canonical.roundingAt` of
/// its size): a crossing (negative) or a gap within a quarter band of it, a touch; then
/// four bands deep, two crossings; and gaps in zones, a touch within the zone.
const LT_TURNS: usize = 24;
const LT_ODD_TURN: f64 = 1;
const LT_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const LT_FRAMES: usize = (LT_TURNS + 1) * 2 * LT_SHIFTS.len;
const LT_TOUCH_AT: f64 = 0.7;
const LT_SIDE: f64 = 0.8;
const LT_APEX: f64 = 0.9;
const LT_SEAM_FAR: f64 = 1.9;
const LT_TOUCHES = [_]struct { bands: f64, zones: f64 }{ .{ .bands = 0, .zones = 0 }, .{ .bands = 0.25, .zones = 0 }, .{ .bands = -0.25, .zones = 0 }, .{ .bands = 0, .zones = 0.5 }, .{ .bands = 0, .zones = 0.9 } };
const LT_PAST_BAND: f64 = -4;
/// How near the touch a vertex counts as its (two crossings four bands deep, 3e5 out, are
/// 3.7e-4 apart).
const LT_NEAR: f64 = 1e-3;
const LT_REORDER_STEP: usize = 4;

/// A closed polygon as one input's edges, in the order given (counter-clockwise for a
/// region, clockwise for a hole).
fn polygon(o: *Overlay, points: []const Vec2) !void {
    for (points, 0..) |p, i| try o.addEdge(.{ .a = p, .b = points[(i + 1) % points.len] });
}

/// A circle as two counter-clockwise half arcs.
fn circle(o: *Overlay, c: Vec2, r: f64) !void {
    const east = Vec2{ c[0] + r, c[1] };
    const west = Vec2{ c[0] - r, c[1] };
    try o.addEdge(.{ .a = east, .b = west, .arc = .{ .c = c, .r = r, .ccw = true } });
    try o.addEdge(.{ .a = west, .b = east, .arc = .{ .c = c, .r = r, .ccw = true } });
}

/// `expectPlanarMap`, and the arrangement again with its inputs reordered the same map up
/// to renumbering (`oracle.expectReorderedOverlay`).
pub fn expectPlanar(o: *const Overlay) !void {
    try expectPlanarMap(o);
    try oracle.expectReorderedOverlay(o);
}

/// The arrangement is a planar map whose labels are consistent: Euler's formula over its
/// vertices, edges, bounded faces and connected components (`V − E + F = C`), and across
/// every edge the windings differ by what the inputs contributed to it.
pub fn expectPlanarMap(o: *const Overlay) !void {
    const n = o.points.items.len;
    var used = try talloc.allocator().alloc(bool, n);
    defer talloc.allocator().free(used);
    @memset(used, false);
    // The components by union-find over the edges
    var parent = try talloc.allocator().alloc(u32, n);
    defer talloc.allocator().free(parent);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    for (o.edges.items) |e| {
        used[e.a] = true;
        used[e.b] = true;
        parent[root(parent, e.a)] = root(parent, e.b);
    }
    var vertices: i64 = 0;
    var components: i64 = 0;
    for (used, 0..) |u, i| {
        vertices += @intFromBool(u);
        components += @intFromBool(u and root(parent, @intCast(i)) == i);
    }
    try testing.expectEqual(components, vertices - @as(i64, @intCast(o.edges.items.len)) + @as(i64, @intCast(o.faces.items.len)));
    for (o.edges.items, 0..) |e, ei| {
        const left = o.leftOf(@intCast(2 * ei));
        const right = o.leftOf(@intCast(2 * ei + 1));
        for (0..o.inputs) |input| {
            var want: i32 = 0;
            for (o.contributions.items[e.first_contribution..][0..e.contributions]) |c| {
                if (c.input == input) want += if (c.along) 1 else -1;
            }
            const wl: i32 = if (left == overlay.UNBOUNDED) 0 else o.windingOf(left, @intCast(input));
            const wr: i32 = if (right == overlay.UNBOUNDED) 0 else o.windingOf(right, @intCast(input));
            errdefer std.debug.print("edge {d}: ({d}, {d}) -> ({d}, {d}){s}, input {d}: faces {d} | {d}, windings {d} | {d}\n", .{ ei, o.point(e.a)[0], o.point(e.a)[1], o.point(e.b)[0], o.point(e.b)[1], if (e.arc == null) "" else " (an arc)", input, left, right, wl, wr });
            try testing.expectEqual(want, wl - wr);
        }
    }
}

fn root(parent: []u32, v: u32) u32 {
    var r = v;
    while (parent[r] != r) r = parent[r];
    return r;
}

/// The faces with the given windings for inputs 0 and 1, and their total area.
fn areaWhere(o: *const Overlay, w0: i32, w1: ?i32) struct { faces: usize, area: f64 } {
    var faces: usize = 0;
    var area: f64 = 0;
    for (o.faces.items, 0..) |f, i| {
        if (o.windingOf(@intCast(i), 0) != w0) continue;
        if (w1) |w| if (o.windingOf(@intCast(i), 1) != w) continue;
        faces += 1;
        area += o.cycles.items[f.outer].area;
        for (o.holesOf(@intCast(i))) |h| area += o.cycles.items[h].area;
    }
    return .{ .faces = faces, .area = area };
}

/// End `k` of a circle of radius `r` about the origin whose four arcs end at `ends`.
fn endOf(ends: Ends, k: usize, r: f64) Vec2 {
    return switch (ends) {
        .extremes => vec.scale2(EXTREME_ENDS[k], r),
        .angled => .{ r * @cos(@as(f64, @floatFromInt(k)) * PI / 2.0), r * @sin(@as(f64, @floatFromInt(k)) * PI / 2.0) },
        .lattice => vec.scale2(LATTICE_ENDS[k], r / LATTICE_HYPOTENUSE),
    };
}

/// A counter-clockwise circle as four arcs between its `ends`.
fn fourArcs(c: Vec2, r: f64, ends: Ends) [QUARTER_TURNS]overlay.InputEdge {
    var arcs: [QUARTER_TURNS]overlay.InputEdge = undefined;
    for (&arcs, 0..) |*arc, k| arc.* = .{ .a = vec.add2(c, endOf(ends, k, r)), .b = vec.add2(c, endOf(ends, (k + 1) % QUARTER_TURNS, r)), .arc = .{ .c = c, .r = r, .ccw = true } };
    return arcs;
}

/// Edge `e` moved as `movedPoint` moves its ends and its arc's centre.
fn movedEdge(e: overlay.InputEdge, turn: Vec2, shift: Vec2) overlay.InputEdge {
    var moved: overlay.InputEdge = .{ .a = movedPoint(e.a, turn, shift), .b = movedPoint(e.b, turn, shift) };
    if (e.arc) |arc| moved.arc = .{ .c = movedPoint(arc.c, turn, shift), .r = arc.r, .ccw = arc.ccw };
    return moved;
}

/// A whole circle of an input, for the count `expectDiscWindings` makes of its own.
const Disc = struct {
    input: u32,
    c: Vec2,
    r: f64,
    ccw: bool = true,
};

/// A point `PROBE_INSET` inside face `f`: left of the middle of its outer cycle's longest
/// half-edge.
fn probeOf(o: *const Overlay, f: overlay.Face) Vec2 {
    return probeInset(o, f, PROBE_INSET);
}

/// `probeOf`, `inset` inside.
fn probeInset(o: *const Overlay, f: overlay.Face, inset: f64) Vec2 {
    var probe: Vec2 = undefined;
    var longest: f64 = -1;
    for (o.halvesOf(f.outer)) |h| {
        const a = o.point(o.origin(h));
        const b = o.point(o.target(h));
        if (o.arcOf(h)) |arc| {
            const sweep = overlay.arcSweep(a, b, arc);
            if (arc.r * sweep <= longest) continue;
            longest = arc.r * sweep;
            const start = trig.atan2(a[1] - arc.c[1], a[0] - arc.c[0]);
            const angle = if (arc.ccw) start + sweep / 2 else start - sweep / 2;
            // Left of a counter-clockwise arc is toward its centre
            const r = if (arc.ccw) arc.r - inset else arc.r + inset;
            probe = .{ arc.c[0] + r * @cos(angle), arc.c[1] + r * @sin(angle) };
            continue;
        }
        const length = vec.distance2(a, b);
        if (length <= longest) continue;
        longest = length;
        const along = vec.scale2(vec.sub2(b, a), 1 / length);
        probe = vec.add2(vec.scale2(vec.add2(a, b), 0.5), vec.scale2(vec.perp2(along), inset));
    }
    return probe;
}

/// Every face's winding of every input against a count of its own, for an arrangement of
/// whole circles: at a point just inside the face (`probeOf`, every circle further from
/// it than the way it was stepped in by, so it is in the face), an input winds once for
/// each of its counter-clockwise circles the point is inside, once back for each
/// clockwise one, told by the point's distance from their centres: no ray, no arc piece,
/// nothing the overlay nests or labels by.
fn expectDiscWindings(o: *const Overlay, discs: []const Disc) !void {
    for (o.faces.items, 0..) |f, fi| {
        const p = probeOf(o, f);
        for (discs) |d| try testing.expect(@abs(vec.distance2(p, d.c) - d.r) > PROBE_CLEAR * PROBE_INSET);
        for (0..o.inputs) |k| {
            var want: i32 = 0;
            for (discs) |d| {
                if (d.input == k and vec.distance2(p, d.c) < d.r) want += if (d.ccw) 1 else -1;
            }
            errdefer std.debug.print("face {d} at ({d}, {d}): input {d}\n", .{ fi, p[0], p[1], k });
            try testing.expectEqual(want, o.windingOf(@intCast(fi), @intCast(k)));
        }
    }
}

/// A face of the island family by what a turn leaves it: its windings and its area.
const TurnedFace = struct {
    windings: [FAMILY_INPUTS]i32,
    area: f64,

    fn lessThan(_: void, x: TurnedFace, y: TurnedFace) bool {
        for (x.windings, y.windings) |wx, wy| if (wx != wy) return wx < wy;
        return x.area < y.area;
    }
};

/// The faces of `o` as `TurnedFace`s, in an order no turn changes.
fn turnedFaces(o: *const Overlay, faces: *std.ArrayList(TurnedFace)) !void {
    faces.clearRetainingCapacity();
    for (o.faces.items, 0..) |f, fi| {
        var face: TurnedFace = .{ .windings = undefined, .area = o.cycles.items[f.outer].area };
        for (&face.windings, 0..) |*w, k| w.* = o.windingOf(@intCast(fi), @intCast(k));
        for (o.holesOf(@intCast(fi))) |h| face.area += o.cycles.items[h].area;
        try faces.append(talloc.allocator(), face);
    }
    std.mem.sort(TurnedFace, faces.items, {}, TurnedFace.lessThan);
}

test "overlay: two squares overlapping at a corner: four faces, the right windings and areas" {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 1, 1 }, .{ 3, 1 }, .{ 3, 3 }, .{ 1, 3 } });
    try o.run();
    try testing.expectEqual(@as(usize, 3), o.faces.items.len);
    try testing.expectApproxEqAbs(@as(f64, 1), areaWhere(&o, 1, 1).area, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 3), areaWhere(&o, 1, 0).area, 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 3), areaWhere(&o, 0, 1).area, 1e-12);
    // The crossing points are vertices: 8 corners + 2
    try testing.expectEqual(@as(usize, 10), o.points.items.len);
}

test "overlay: squares touching along an edge, sharing part of an edge, and one inside another" {
    // Touching: the shared edge carries both inputs, against each other
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 2, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 2, 2 } });
        try o.run();
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
        try testing.expectEqual(@as(usize, 7), o.edges.items.len);
        try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&o, 1, 0).area, 1e-12);
        try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&o, 0, 1).area, 1e-12);
    }
    // Part of an edge shared: the overlap is cut at the ends inside the other
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 2, 1 }, .{ 4, 1 }, .{ 4, 3 }, .{ 2, 3 } });
        try o.run();
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
        try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&o, 1, 0).area, 1e-12);
        try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&o, 0, 1).area, 1e-12);
        // The cuts at (2, 1) and (2, 2) are corners already: 8 vertices, and the shared
        // piece (2,1)–(2,2) is one edge of two contributions
        try testing.expectEqual(@as(usize, 8), o.points.items.len);
        var shared: usize = 0;
        for (o.edges.items) |e| shared += @intFromBool(e.contributions == 2);
        try testing.expectEqual(@as(usize, 1), shared);
    }
    // Nested: the inner square is a hole of the outer's face in input 0 and a face in 1
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 1, 1 }, .{ 3, 1 }, .{ 3, 3 }, .{ 1, 3 } });
        try o.run();
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
        const ring = areaWhere(&o, 1, 0);
        try testing.expectEqual(@as(usize, 1), ring.faces);
        try testing.expectApproxEqAbs(@as(f64, 12), ring.area, 1e-12);
        try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&o, 1, 1).area, 1e-12);
        // A clockwise inner outline is a hole of input 0's region: winding 0 there
        var h = Overlay.init(talloc.allocator(), tol);
        defer h.deinit();
        _ = try h.addInput();
        try polygon(&h, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
        try polygon(&h, &.{ .{ 1, 1 }, .{ 1, 3 }, .{ 3, 3 }, .{ 3, 1 } });
        try h.run();
        try testing.expectApproxEqAbs(@as(f64, 12), areaWhere(&h, 1, null).area, 1e-12);
        try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&h, 0, null).area, 1e-12);
    }
}

test "overlay: three edges through one point, a corner on an edge, and a bow tie by even-odd" {
    // A diamond whose corner lies on a square's edge: the corner is one vertex of degree 3
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 4, 2 }, .{ 6, 0 }, .{ 8, 2 }, .{ 6, 4 } });
        try o.run();
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
        try testing.expectApproxEqAbs(@as(f64, 16), areaWhere(&o, 1, 0).area, 1e-12);
        try testing.expectApproxEqAbs(@as(f64, 8), areaWhere(&o, 0, 1).area, 1e-12);
        try testing.expectEqual(@as(usize, 8), o.points.items.len);
        // Two squares crossing at a point on both outlines: three edges meet there
        var x = Overlay.init(talloc.allocator(), tol);
        defer x.deinit();
        _ = try x.addInput();
        try polygon(&x, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
        _ = try x.addInput();
        try polygon(&x, &.{ .{ 1, 2 }, .{ 3, 0 }, .{ 5, 2 }, .{ 3, 4 } });
        try x.run();
        try testing.expectApproxEqAbs(@as(f64, 0.5), areaWhere(&x, 1, 1).area, 1e-12);
    }
    // A bow tie: one outline crossing itself; even-odd and non-zero agree here (windings
    // 1 and −1), and the crossing is a vertex
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } });
        try o.run();
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
        try testing.expectApproxEqAbs(@as(f64, 1), areaWhere(&o, 1, null).area, 1e-12);
        try testing.expectApproxEqAbs(@as(f64, 1), areaWhere(&o, -1, null).area, 1e-12);
        try testing.expectEqual(@as(usize, 5), o.points.items.len);
    }
}

test "overlay: a circle through a square, two circles overlapping, and two tangent" {
    // A circle of radius 1 about the square's corner: a quarter inside
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
        _ = try o.addInput();
        try circle(&o, .{ 0, 0 }, 1);
        try o.run();
        try testing.expectApproxEqAbs(PI / 4.0, areaWhere(&o, 1, 1).area, 1e-12);
        try testing.expectApproxEqAbs(4 - PI / 4.0, areaWhere(&o, 1, 0).area, 1e-12);
        try testing.expectApproxEqAbs(3 * PI / 4.0, areaWhere(&o, 0, 1).area, 1e-12);
    }
    // Two unit circles a unit apart: the lens is 2π/3 − √3/2
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try circle(&o, .{ 0, 0 }, 1);
        _ = try o.addInput();
        try circle(&o, .{ 1, 0 }, 1);
        try o.run();
        const lens = 2 * PI / 3.0 - @sqrt(3.0) / 2.0;
        try testing.expectApproxEqAbs(lens, areaWhere(&o, 1, 1).area, 1e-12);
        try testing.expectApproxEqAbs(PI - lens, areaWhere(&o, 1, 0).area, 1e-12);
        try testing.expectEqual(@as(usize, 3), o.faces.items.len);
    }
    // Tangent circles: one vertex shared, no overlap, each a face of its own
    {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try circle(&o, .{ 0, 0 }, 1);
        _ = try o.addInput();
        try circle(&o, .{ 2, 0 }, 1);
        try o.run();
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
        try testing.expectApproxEqAbs(PI, areaWhere(&o, 1, 0).area, 1e-12);
        try testing.expectApproxEqAbs(PI, areaWhere(&o, 0, 1).area, 1e-12);
        // The touch, and each circle's one vertex more opposite it
        try testing.expectEqual(@as(usize, 3), try usedVertices(&o));
    }
}

test "overlay: the boundary of a union, a difference and an intersection as cycles" {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 1, 1 }, .{ 3, 1 }, .{ 3, 3 }, .{ 1, 3 } });
    try o.run();
    var halves = std.ArrayList(u32).empty;
    defer halves.deinit(talloc.allocator());
    var starts = std.ArrayList(u32).empty;
    defer starts.deinit(talloc.allocator());
    const keep = try talloc.allocator().alloc(bool, o.faces.items.len);
    defer talloc.allocator().free(keep);
    // Union: one cycle of eight half-edges
    for (keep, 0..) |*k, i| k.* = o.windingOf(@intCast(i), 0) != 0 or o.windingOf(@intCast(i), 1) != 0;
    try o.boundary(keep, &halves, &starts);
    try testing.expectEqual(@as(usize, 2), starts.items.len);
    try testing.expectEqual(@as(usize, 8), halves.items.len);
    // Difference: six half-edges; intersection: four
    for (keep, 0..) |*k, i| k.* = o.windingOf(@intCast(i), 0) != 0 and o.windingOf(@intCast(i), 1) == 0;
    try o.boundary(keep, &halves, &starts);
    try testing.expectEqual(@as(usize, 6), halves.items.len);
    for (keep, 0..) |*k, i| k.* = o.windingOf(@intCast(i), 0) != 0 and o.windingOf(@intCast(i), 1) != 0;
    try o.boundary(keep, &halves, &starts);
    try testing.expectEqual(@as(usize, 4), halves.items.len);
    // Every cycle closes: each half-edge's target is the next one's origin
    for (halves.items, 0..) |h, i| {
        const next = if (i + 1 < halves.items.len) halves.items[i + 1] else halves.items[0];
        try testing.expectEqual(o.target(h), o.origin(next));
    }
}

test "overlay: a ray at a vertex's height where a line meets an arc counts the vertex as the line does" {
    // The fuzzer's find (2026-11-08): the arc about (4, 2) ends at (3, 2), whose height
    // from its angle is 2 − 1.2e-16, rounded to the double below 2; a ray at that very
    // height (a probe point computed the same way) saw the line above it and the arc not,
    // so a cycle of no area "contained" the point and the outer boundary nested in it
    const a = Vec2{ 3.006310156317969, 1.8878371961692268 };
    const b = Vec2{ 3, 2 };
    const arc: overlay.Arc = .{ .c = .{ 4, 2 }, .r = 1, .ccw = false };
    const p = Vec2{ -1.00004, 1.9999999999999998 };
    try testing.expect(overlay.arcCrossings(a, b, arc, p));
    try testing.expect(!overlay.arcCrossings(a, b, arc, .{ -1.00004, 2 }));
    try testing.expect(!overlay.arcCrossings(a, b, arc, .{ 3.5, 1.9999999999999998 }));
}

test "overlay: a hole is nested by the ray from its leftmost vertex, through a vertex on the ray" {
    // A square with a vertex on its left side at the ray's height, a diamond hole whose
    // bottom vertex lies on the ray with two edges up from it, and a triangle hole to
    // the right: the ray from the triangle's leftmost vertex meets the diamond's bottom
    // vertex first, where the more clockwise of the two edges up bounds the region east
    // of it, the square's; the diamond's inside is a face of its own with no holes
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 0, 0 }, .{ 6, 0 }, .{ 6, 6 }, .{ 0, 6 }, .{ 0, 2 } });
    try polygon(&o, &.{ .{ 1, 2 }, .{ 0.5, 3 }, .{ 1, 4 }, .{ 1.5, 3 } });
    try polygon(&o, &.{ .{ 3, 2 }, .{ 3, 4 }, .{ 5, 3 } });
    try o.run();
    try testing.expectEqual(@as(usize, 3), o.faces.items.len);
    for (o.faces.items, 0..) |f, i| {
        const area = o.cycles.items[f.outer].area;
        const holes = o.holesOf(@intCast(i)).len;
        if (area > 30) try testing.expectEqual(@as(usize, 2), holes) else try testing.expectEqual(@as(usize, 0), holes);
    }
}

test "overlay: a line just missing an arc's circle, within the zone of the arc's end, is cut again on its pieces" {
    // The fuzzer's find of 2026-11-10: a band line of an offset was tangent to a join's
    // circle, floating point said it missed, and the arc's end lay within the zone of the
    // line. Cut at that end, the line's piece ran through it and so crossed the arc a few
    // hundred zones on, with no vertex there: the map was not planar and nothing was
    // labelled right. Here a sector of the unit circle up to 89.75°, and a quad whose
    // near side is the line at distance 1 + 1e-9 along 89.6°: the sector's end is 3.4e-6
    // from that line, the line misses the circle by 1e-9
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    const end_angle = 89.75 * PI / 180.0;
    const tangent_angle = 89.6 * PI / 180.0;
    const end = Vec2{ @cos(end_angle), @sin(end_angle) };
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 1, 0 }, .b = end, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } });
    try o.addEdge(.{ .a = end, .b = .{ 0, 0 } });
    try o.addEdge(.{ .a = .{ 0, 0 }, .b = .{ 1, 0 } });
    const n = Vec2{ @cos(tangent_angle), @sin(tangent_angle) };
    const u = Vec2{ -n[1], n[0] };
    const foot = vec.scale2(n, 1 + 1e-9);
    const a = vec.addScaled2(foot, u, 0.5);
    const b = vec.addScaled2(foot, u, -0.5);
    _ = try o.addInput();
    try polygon(&o, &.{ a, b, vec.addScaled2(b, n, 0.5), vec.addScaled2(a, n, 0.5) });
    try o.run();
    try expectPlanar(&o);
    // The sector and the quad do not overlap; the line through the welded end takes a
    // sliver's worth of area from the sector, within the zone along its length
    const sector = areaWhere(&o, 1, 0);
    const quad = areaWhere(&o, 0, 1);
    try testing.expectApproxEqAbs(end_angle / 2.0, sector.area, 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 0.5), quad.area, 1e-5);
    try testing.expectEqual(@as(usize, 0), areaWhere(&o, 1, 1).faces);
}

test "overlay: a line tangent to a circle meets it at one vertex, which cuts the line and the arc" {
    // A unit disc and a square whose bottom side y = 1 touches it at (0, 1), between the
    // arc's ends: the touch is a vertex (the exact discriminant says tangent, never a miss
    // or two crossings a rounding apart) shared by the side and the upper arc, so the
    // square's four sides become five edges and the circle two, from the touch round to its
    // west point and back: the halves' east end, joining two arcs of the circle and nothing
    // else, is no vertex of the map once the touch cuts the circle (`Joint`, smooth)
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try circle(&o, .{ 0, 0 }, 1);
    _ = try o.addInput();
    try polygon(&o, &.{ .{ -1, 1 }, .{ 1, 1 }, .{ 1, 3 }, .{ -1, 3 } });
    try o.run();
    try expectPlanar(&o);
    try testing.expectEqual(@as(usize, 7), o.edges.items.len);
    var touch: usize = 0;
    for (o.points.items) |p| touch += @intFromBool(vec.distance2(.{ p[0], p[1] }, .{ 0, 1 }) <= tol.zone);
    try testing.expectEqual(@as(usize, 1), touch);
    try testing.expectEqual(@as(usize, 0), areaWhere(&o, 1, 1).faces);
    try testing.expectApproxEqAbs(PI, areaWhere(&o, 1, 0).area, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 4), areaWhere(&o, 0, 1).area, 1e-9);
    // The same with the tangent a hair outside the circle, and half the zone outside:
    // within the zone, a touch all the same (coincidence first, D16; the exact sign said a
    // miss); twice the zone outside, none, and the map is planar all the same
    for ([_]f64{ std.math.nextAfter(f64, 1.0, 2.0), 1 + tol.zone / 2, 1 + 2 * tol.zone }) |above| {
        var o2 = Overlay.init(talloc.allocator(), tol);
        defer o2.deinit();
        _ = try o2.addInput();
        try circle(&o2, .{ 0, 0 }, 1);
        _ = try o2.addInput();
        try polygon(&o2, &.{ .{ -1, above }, .{ 1, above }, .{ 1, 3 }, .{ -1, 3 } });
        try o2.run();
        try expectPlanar(&o2);
        const touches = above - 1 <= tol.zone;
        try testing.expectEqual(@as(usize, if (touches) 7 else 6), o2.edges.items.len);
    }
}

test "overlay: a hole whose leftmost vertex is a circle's centre, the ray through the circle's tangency with a line" {
    // The grown sheet of the fuzzer's chain (offset_test.zig): the ray from the hole's
    // leftmost vertex passes exactly through the point where a join arc touches a band's
    // side, so the two crossings are one point. A hair above the ray the arc is east of
    // the line, so the arc's side (inside the circle) is the region the hole lies in.
    // Here: a region whose boundary runs up x = −1 to the circle's west point, round the
    // circle of radius 1 about the origin, and down again, with a triangle hole whose
    // leftmost vertex is the origin
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    // The outer loop, counter-clockwise: the band below, the circle above
    try o.addEdge(.{ .a = .{ -1, -3 }, .b = .{ 3, -3 } });
    try o.addEdge(.{ .a = .{ 3, -3 }, .b = .{ 3, 0 } });
    try o.addEdge(.{ .a = .{ 3, 0 }, .b = .{ 1, 0 } });
    try o.addEdge(.{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } });
    try o.addEdge(.{ .a = .{ -1, 0 }, .b = .{ -1, -3 } });
    // The hole, clockwise, its leftmost vertex the circle's centre
    try polygon(&o, &.{ .{ 0, 0 }, .{ 0.5, 0.3 }, .{ 0.5, -0.3 } });
    try o.run();
    try expectPlanar(&o);
    const region = areaWhere(&o, 1, null);
    try testing.expectEqual(@as(usize, 1), region.faces);
    try testing.expectApproxEqAbs(4 * 3 + PI / 2.0 - 0.15, region.area, 1e-9);
}

test "overlay: two arcs meeting a rounding above the ray, where their circles cross at its height, fan down from it" {
    // The fuzzer's find (2026-11-12, an offset's result intersected with its source): the
    // circles of radius √4.5 about (1.5, 0.5) and (1.5, −1.5) cross at (1.5 + √3.5, −0.5),
    // welded to a vertex a rounding above. A region east of both circles has its dents
    // meet there, and a sliver west of it touches it there. The ray from the second
    // input's leftmost vertex, at height −0.5 exactly, meets the region's arc and the
    // sliver's at one exact x; below the vertex the region's arc is the nearer, so the
    // second input lies in the region (taking every tie as a fan up put it in the plane)
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    const r = 2.1213203435596424;
    const v = Vec2{ 3.3708286933869704, -0.4999999999999998 };
    _ = try o.addInput();
    // The region, counter-clockwise, its dents clockwise arcs
    try o.addEdge(.{ .a = v, .b = .{ 3.566037735849056, -1.0188679245283017 }, .arc = .{ .c = .{ 1.5, -1.5 }, .r = r, .ccw = false } });
    try o.addEdge(.{ .a = .{ 3.566037735849056, -1.0188679245283017 }, .b = .{ 7, -1.5 } });
    try o.addEdge(.{ .a = .{ 7, -1.5 }, .b = .{ 7, 1 } });
    try o.addEdge(.{ .a = .{ 7, 1 }, .b = .{ 3.6213203435596424, 0.5 } });
    try o.addEdge(.{ .a = .{ 3.6213203435596424, 0.5 }, .b = v, .arc = .{ .c = .{ 1.5, 0.5 }, .r = r, .ccw = false } });
    // The sliver, counter-clockwise
    try o.addEdge(.{ .a = v, .b = .{ 3, 0 }, .arc = .{ .c = .{ 1.5, -1.5 }, .r = r, .ccw = true } });
    try o.addEdge(.{ .a = .{ 3, 0 }, .b = .{ 3.2926829268292686, -0.6341463414634141 } });
    try o.addEdge(.{ .a = .{ 3.2926829268292686, -0.6341463414634141 }, .b = v, .arc = .{ .c = .{ 1.5, 0.5 }, .r = r, .ccw = true } });
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 4, -0.5 }, .{ 5, -0.8 }, .{ 6, -0.5 }, .{ 5, 0 } });
    try o.run();
    try expectPlanar(&o);
    const both = areaWhere(&o, 1, 1);
    try testing.expectEqual(@as(usize, 1), both.faces);
    try testing.expectApproxEqAbs(@as(f64, 0.8), both.area, 1e-12);
    try testing.expectEqual(@as(usize, 0), areaWhere(&o, 0, 1).faces);
}

test "overlay: a hole's ray through a circle's lowest point, an extreme and no vertex, passes the circle by" {
    // The overlay fuzz target's find (2026-11-12): a component's leftmost vertex at y = 1,
    // and to its west a circle of radius 0.5 about (0.5, 1.5) whose lowest point is at
    // y = 1 exactly, between its two arcs' ends at (0, 1.5) and (1, 1.5). The ray meets the
    // circle's two pieces at x = 0.5, level and opposite, a tie at no vertex; a hair above,
    // the east piece is nearer and the region east of it is outside the circle. The bend
    // chose the west piece and nested the component inside the circle, offsetting all its
    // labels by the circle's winding
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 1, 1.5 }, .b = .{ 0, 1.5 }, .arc = .{ .c = .{ 0.5, 1.5 }, .r = 0.5, .ccw = false } });
    try o.addEdge(.{ .a = .{ 0, 1.5 }, .b = .{ 1, 1.5 }, .arc = .{ .c = .{ 0.5, 1.5 }, .r = 0.5, .ccw = false } });
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 1.75, 1 }, .{ 3, 0 }, .{ 4, 1 }, .{ 3, 2 } });
    try o.run();
    try expectPlanar(&o);
    // The diamond is outside the circle: wound by its own input alone
    const diamond = areaWhere(&o, 0, 1);
    try testing.expectEqual(@as(usize, 1), diamond.faces);
    try testing.expectApproxEqAbs(@as(f64, 2.25), diamond.area, 1e-12);
    try testing.expectEqual(@as(usize, 0), areaWhere(&o, 1, 1).faces + areaWhere(&o, -1, 1).faces);
}

test "overlay: a hole's ray through an arc's lowest point, the arc's west piece ending straight above it" {
    // The overlay fuzz target's find (2026-11-13), reduced: a circle whose leftmost vertex
    // is at y = 1, and to its west a three-quarter arc, clockwise about (0.25, 3.5) from
    // its east point down through its lowest point (0.25, 1) and round to its top (0.25, 6),
    // closed by a line. Its west piece runs from the lowest point to the top straight
    // above it, so the direction it leaves the lowest point by, taken from the way to its
    // top, was east, the east piece's own: the tie went to the west piece and the circle
    // was nested inside the arc's region, its labels offset by that winding
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 2.75, 3.5 }, .b = .{ 0.25, 6 }, .arc = .{ .c = .{ 0.25, 3.5 }, .r = 2.5, .ccw = false } });
    try o.addEdge(.{ .a = .{ 0.25, 6 }, .b = .{ 2.75, 3.5 } });
    _ = try o.addInput();
    try circle(&o, .{ 2, 1 }, 0.25);
    try o.run();
    try expectPlanar(&o);
    // The circle is outside the arc's region: wound by its own input alone
    const disc = areaWhere(&o, 0, 1);
    try testing.expectEqual(@as(usize, 1), disc.faces);
    try testing.expectApproxEqAbs(PI * 0.25 * 0.25, disc.area, 1e-9);
    try testing.expectEqual(@as(usize, 0), areaWhere(&o, 1, 1).faces + areaWhere(&o, -1, 1).faces);
}

test "overlay: an island's ray through a circle's lowest point, the circle's vertex a rounding west of it, passes the circle by" {
    // The overlay fuzz target's find (the nightly of 2026-11-19, run 44568960243, bj), as
    // the fuzzer drew it and moved it whole, a quarter turn and (0.5, -1): a small circle
    // about (0.5, -0.75), an island touching nothing, and to its west a circle of radius 3
    // about (-1.75, 2.25) whose lowest point (-1.75, -0.75) is on the island's ray, with
    // the vertex its two lower arcs end at turned to (-1.7500000000000004,
    // -0.7499999999999999), a rounding west of that point and above. The arc leaving the
    // vertex has a piece 4.4e-16 wide down to the lowest point, on the west half; its
    // side was told by the cosine of its middle's angle, a rounding of straight down, and
    // read east (its twin half-edge read it west): the piece tied the true east piece on
    // the ray, level and now the same way, and the bend chose it, nesting the island
    // inside the circle with its labels offset by the circle's winding
    const quarter: Vec2 = .{ @cos(PI / 2.0), @sin(PI / 2.0) };
    const shift: Vec2 = .{ 0.5, -1 };
    const drawn = [_][]const overlay.InputEdge{
        &.{
            .{ .a = .{ 0.5, 0 }, .b = .{ 0, 0.00000000000000003061616997868383 }, .arc = .{ .c = .{ 0.25, 0 }, .r = 0.25, .ccw = false } },
            .{ .a = .{ 0, 0.00000000000000003061616997868383 }, .b = .{ 0.5, 0 }, .arc = .{ .c = .{ 0.25, 0 }, .r = 0.25, .ccw = false } },
            .{ .a = .{ 4.5, 1.75 }, .b = .{ 0.5, 1.7500000000000002 }, .arc = .{ .c = .{ 2.5, 1.75 }, .r = 2, .ccw = true } },
            .{ .a = .{ 0.5, 1.7500000000000002 }, .b = .{ 4.5, 1.75 }, .arc = .{ .c = .{ 2.5, 1.75 }, .r = 2, .ccw = true } },
        },
        &.{
            .{ .a = .{ 6.25, 2.25 }, .b = .{ 3.25, 5.25 }, .arc = .{ .c = .{ 3.25, 2.25 }, .r = 3, .ccw = true } },
            .{ .a = .{ 3.25, 5.25 }, .b = .{ 0.25, 2.2500000000000004 }, .arc = .{ .c = .{ 3.25, 2.25 }, .r = 3, .ccw = true } },
            .{ .a = .{ 0.25, 2.2500000000000004 }, .b = .{ 3.2499999999999996, -0.75 }, .arc = .{ .c = .{ 3.25, 2.25 }, .r = 3, .ccw = true } },
            .{ .a = .{ 3.2499999999999996, -0.75 }, .b = .{ 6.25, 2.25 }, .arc = .{ .c = .{ 3.25, 2.25 }, .r = 3, .ccw = true } },
        },
        &.{
            .{ .a = .{ 7.75, 0.25 }, .b = .{ 1.75, 0.2500000000000004 }, .arc = .{ .c = .{ 4.75, 0.25 }, .r = 3, .ccw = false } },
            .{ .a = .{ 1.75, 0.2500000000000004 }, .b = .{ 7.75, 0.25 }, .arc = .{ .c = .{ 4.75, 0.25 }, .r = 3, .ccw = false } },
            .{ .a = .{ 4, 5.25 }, .b = .{ 1.0000000000000002, 8.25 }, .arc = .{ .c = .{ 1, 5.25 }, .r = 3, .ccw = true } },
            .{ .a = .{ 1.0000000000000002, 8.25 }, .b = .{ -2, 5.25 }, .arc = .{ .c = .{ 1, 5.25 }, .r = 3, .ccw = true } },
            .{ .a = .{ -2, 5.25 }, .b = .{ 0.9999999999999994, 2.25 }, .arc = .{ .c = .{ 1, 5.25 }, .r = 3, .ccw = true } },
            .{ .a = .{ 0.9999999999999994, 2.25 }, .b = .{ 4, 5.25 }, .arc = .{ .c = .{ 1, 5.25 }, .r = 3, .ccw = true } },
        },
    };
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for (drawn) |edges| {
        _ = try o.addInput();
        for (edges) |e| try o.addEdge(movedEdge(e, quarter, shift));
    }
    try o.run();
    try expectPlanar(&o);
    // The island is the one clockwise circle of the first input and outside every other
    // circle: one face wound -1 by its own input, and by no other
    var islands: usize = 0;
    for (o.faces.items, 0..) |f, fi| {
        if (o.windingOf(@intCast(fi), 0) != -1) continue;
        islands += 1;
        try testing.expectApproxEqAbs(PI * 0.25 * 0.25, o.cycles.items[f.outer].area, 1e-9);
        try testing.expectEqual(@as(i32, 0), o.windingOf(@intCast(fi), 1));
        try testing.expectEqual(@as(i32, 0), o.windingOf(@intCast(fi), 2));
    }
    try testing.expectEqual(@as(usize, 1), islands);
}

test "overlay: an island beside a circle, its line through the circle's lowest or highest point, an arc's end or between, is labelled alike in each quarter turn" {
    // The cases about the find above (Leo, 2026-11-19: a line through a circle's lowest or
    // highest point or an arc's end, across the quarter turns, is where angle sorting,
    // tangent splitting and interval ordering turn over, and a matrix of them around a
    // confirmed find costs no refusal elsewhere). An island is placed by the ray from its
    // leftmost point to −x (`nestCycles`): each case names what of the circle is on that
    // line, with the island east of the circle or inside it. Four islands stand about the
    // circle, each a quarter turn on from the last, so that every quarter turn of the
    // whole arrangement (turned as the fuzzer turns one, by the rounded cosine and sine,
    // then shifted) brings one of them onto the line named and leaves the others north,
    // west and south of it, their rays clear of the circle or across it elsewhere. The
    // islands' own arcs end each way the circle's may (`Ends`: the leftmost point a vertex
    // at the extreme, one a rounding off it, or an arc's west extreme between its ends).
    // Every face's winding of both inputs is held against a count of its
    // own (`expectDiscWindings`), and the faces of the four turns are the same faces
    for (ISLAND_LINE_CASES) |case| for (std.enums.values(Ends)) |island_ends| {
        errdefer std.debug.print("on the island's line: {s}; the islands' arcs end at their {s}\n", .{ case.name, @tagName(island_ends) });
        try expectTurnsAlike(case, island_ends);
    };
}

/// One case of the island family with the islands' arcs ending at `island_ends`, in each
/// quarter turn: planar, every face's windings as `expectDiscWindings` counts them, and
/// the faces those of the arrangement unturned.
fn expectTurnsAlike(case: IslandLineCase, island_ends: Ends) !void {
    var first: std.ArrayList(TurnedFace) = .empty;
    defer first.deinit(talloc.allocator());
    var faces: std.ArrayList(TurnedFace) = .empty;
    defer faces.deinit(talloc.allocator());
    for (0..QUARTER_TURNS) |q| {
        errdefer std.debug.print("quarter turn {d}\n", .{q});
        const angle = @as(f64, @floatFromInt(q)) * PI / 2.0;
        const turn: Vec2 = .{ @cos(angle), @sin(angle) };
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var discs: [QUARTER_TURNS + 1]Disc = undefined;
        _ = try o.addInput();
        var from_circle = case.island;
        for (discs[0..QUARTER_TURNS]) |*disc| {
            const c = vec.add2(FAMILY_CIRCLE_CENTRE, from_circle);
            for (fourArcs(c, FAMILY_ISLAND_RADIUS, island_ends)) |e| try o.addEdge(movedEdge(e, turn, FAMILY_SHIFT));
            disc.* = .{ .input = 0, .c = movedPoint(c, turn, FAMILY_SHIFT), .r = FAMILY_ISLAND_RADIUS };
            from_circle = vec.perp2(from_circle);
        }
        _ = try o.addInput();
        for (fourArcs(FAMILY_CIRCLE_CENTRE, FAMILY_CIRCLE_RADIUS, case.ends)) |e| try o.addEdge(movedEdge(e, turn, FAMILY_SHIFT));
        discs[QUARTER_TURNS] = .{ .input = 1, .c = movedPoint(FAMILY_CIRCLE_CENTRE, turn, FAMILY_SHIFT), .r = FAMILY_CIRCLE_RADIUS };
        try o.run();
        try expectPlanar(&o);
        try expectDiscWindings(&o, &discs);
        try turnedFaces(&o, if (q == 0) &first else &faces);
        if (q == 0) continue;
        try testing.expectEqual(first.items.len, faces.items.len);
        for (first.items, faces.items) |want, found| {
            try testing.expectEqual(want.windings, found.windings);
            try testing.expectApproxEqAbs(want.area, found.area, TURNED_AREA_CLOSE);
        }
    }
}

test "overlay: an arc from the least double east of its circle's highest point round to its east point is crossed as its three quarters are" {
    // The overlay fuzz target's find (the session on 9fb6daae, 2026-11-20, bk): the arc
    // about (0, 1.25) of radius 0.25 from (5e-324, 1.5), the least double east of the
    // circle's highest point, counter-clockwise to (0.25, 1.25): over the top, down the
    // west half, through the lowest point and up to the east point. `orient2d` of the
    // highest point against the first end is 0.25 times 5e-324, which rounds to nothing,
    // so the end read as on the highest point's radius and no cut was made there; the
    // piece from that end to the lowest point, the west half, was then told east by its
    // end's x. A ray at a height above the centre crossed the quarter the arc leaves out,
    // and one below it crossed the east half twice
    const a = Vec2{ HAIR, 1.5 };
    const b = Vec2{ 0.25, 1.25 };
    const arc: overlay.Arc = .{ .c = .{ 0, 1.25 }, .r = 0.25, .ccw = true };
    // From inside, above the centre: the east quarter there is not the arc's
    try testing.expect(!overlay.arcCrossings(a, b, arc, .{ -0.1, 1.3 }));
    // The fuzzer's point, inside and below the centre: the east half once
    try testing.expect(overlay.arcCrossings(a, b, arc, .{ 0.22589695592558076, 1.14407165014239 }));
    // From the west, outside: the west half alone above the centre, both halves below it
    try testing.expect(overlay.arcCrossings(a, b, arc, .{ -1, 1.3 }));
    try testing.expect(!overlay.arcCrossings(a, b, arc, .{ -1, 1.2 }));
}

test "overlay: an arc with an end the least double off an extreme of its circle, either side of it, is crossed as its turn has it in each quarter turn" {
    // The cases about the find above: the end the least double east or west of the
    // highest or lowest point (where the product with the radius underflows, ties or
    // survives) and, a quarter turn on, above or below the east or west point; the arc
    // leaving that end or arriving at it, either way round. Each ray's crossings are held
    // against a count by the angles of the circle's two points at its height
    for (HAIR_RADII) |r| for (HAIR_OTHER_ENDS) |other_end| for (0..QUARTER_TURNS) |q| for ([_]f64{ HAIR, -HAIR }) |hair| for ([_]bool{ true, false }) |leaves| for ([_]bool{ true, false }) |ccw| {
        errdefer std.debug.print("radius {d}, other end {any}, quarter turn {d}, the end {e} off the extreme, the arc {s} it, {s}\n", .{ r, other_end, q, hair, if (leaves) "leaving" else "arriving at", if (ccw) "counter-clockwise" else "clockwise" });
        var near = Vec2{ hair, r };
        var other = vec.scale2(other_end, r);
        for (0..q) |_| {
            near = vec.perp2(near);
            other = vec.perp2(other);
        }
        const a = if (leaves) near else other;
        const b = if (leaves) other else near;
        const arc: overlay.Arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = ccw };
        for (HAIR_PROBE_HEIGHTS) |height| for (HAIR_PROBE_XS) |x| {
            const p = Vec2{ x * r, height * r };
            errdefer std.debug.print("the ray from ({d}, {d})\n", .{ p[0], p[1] });
            try testing.expectEqual(crossingsByAngle(a, b, arc, p), overlay.arcCrossings(a, b, arc, p));
        };
    };
}

/// Whether the ray from `p` to +x crosses the arc an odd number of times, by the angles
/// about the centre of the circle's two points at `p`'s height against the arc's turn: a
/// count of the test's own, for rays whose crossings are well clear of the arc's ends.
fn crossingsByAngle(a: Vec2, b: Vec2, arc: overlay.Arc, p: Vec2) bool {
    const start = std.math.atan2(a[1] - arc.c[1], a[0] - arc.c[0]);
    const end = std.math.atan2(b[1] - arc.c[1], b[0] - arc.c[0]);
    const sweep = @mod(if (arc.ccw) end - start else start - end, 2 * PI);
    const dy = p[1] - arc.c[1];
    const half = @sqrt(arc.r * arc.r - dy * dy);
    var odd = false;
    for ([_]f64{ -half, half }) |dx| {
        if (arc.c[0] + dx <= p[0]) continue;
        const at = std.math.atan2(dy, dx);
        const along = @mod(if (arc.ccw) at - start else start - at, 2 * PI);
        if (along < sweep) odd = !odd;
    }
    return odd;
}

test "overlay: a cycle that runs each of its edges both ways bounds nothing, whatever its area's rounding" {
    // The overlay fuzz target's find (2026-11-12): three collinear points, one a rounding
    // off the grid, closed into a ring of no area. Its cycle runs both edges each way; the
    // area's sum rounded to 2e-16 and made it a face, and Euler's formula counted a
    // component too many. A slit standing alone and a tree of three edges likewise
    for ([_][]const Vec2{
        &.{ .{ 0.5, 2 }, .{ 1.2500000000000002, 2 }, .{ 4, 2 } },
        &.{ .{ 0.1, 0.3 }, .{ 2.7, 1.9 }, .{ 0.1, 0.3 } },
    }) |ring| {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        for (ring, 0..) |a, i| {
            const b = ring[(i + 1) % ring.len];
            if (a[0] != b[0] or a[1] != b[1]) try o.addEdge(.{ .a = a, .b = b });
        }
        try o.run();
        try expectPlanar(&o);
        try testing.expectEqual(@as(usize, 0), o.faces.items.len);
    }
    // A tree of three edges, traced there and back (an input is closed)
    var tree = Overlay.init(talloc.allocator(), tol);
    defer tree.deinit();
    _ = try tree.addInput();
    for ([_][2]Vec2{ .{ .{ 0, 0 }, .{ 1, 0 } }, .{ .{ 1, 0 }, .{ 2, 1 } }, .{ .{ 1, 0 }, .{ 2, -1 } } }) |e| {
        try tree.addEdge(.{ .a = e[0], .b = e[1] });
        try tree.addEdge(.{ .a = e[1], .b = e[0] });
    }
    try tree.run();
    try expectPlanar(&tree);
    try testing.expectEqual(@as(usize, 0), tree.faces.items.len);
}

/// The overlay fuzz target's find of 2026-11-12, as its arrangement printed it.
fn bisectedCircle(o: *Overlay) !void {
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 2.25, 0.75 }, .b = .{ 0.25, 0.7500000000000001 }, .arc = .{ .c = .{ 1.25, 0.75 }, .r = 1, .ccw = true } });
    try o.addEdge(.{ .a = .{ 0.25, 0.7500000000000001 }, .b = .{ 2.25, 0.75 }, .arc = .{ .c = .{ 1.25, 0.75 }, .r = 1, .ccw = true } });
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 2.25, 0.5 }, .b = .{ 6.000000000000001, 0.75 } });
    try o.addEdge(.{ .a = .{ 6.000000000000001, 0.75 }, .b = .{ 4, 4 }, .arc = .{ .c = .{ 3.375, 1.3749999999999996 }, .r = 2.6983791431153636, .ccw = true } });
    try o.addEdge(.{ .a = .{ 4, 4 }, .b = .{ 5.5, 1.25 }, .arc = .{ .c = .{ 3.375, 1.875 }, .r = 2.2150056433336687, .ccw = false } });
    try o.addEdge(.{ .a = .{ 5.5, 1.25 }, .b = .{ 0.25, 0.75 }, .arc = .{ .c = .{ 2.75, 2.3125 }, .r = 2.948119103767689, .ccw = false } });
    try o.addEdge(.{ .a = .{ 0.25, 0.75 }, .b = .{ 2.75, 0.75 } });
    try o.addEdge(.{ .a = .{ 2.75, 0.75 }, .b = .{ 3.5, 3.25 } });
    try o.addEdge(.{ .a = .{ 3.5, 3.25 }, .b = .{ 0.75, 1 } });
    try o.addEdge(.{ .a = .{ 0.75, 1 }, .b = .{ 2.25, 0.5 } });
}

test "overlay: a circle's west extreme a rounding from the vertex its arcs leave is that vertex" {
    // The overlay fuzz target's find (2026-11-12): a circle in two halves meeting at
    // (0.25, 0.75 + 1 ulp), its west extreme one rounding below, and a ring whose line
    // runs through both its vertices and whose arc leaves the same vertex. Taken from the
    // extreme, the ray crossed that arc a rounding to the west (its radius rounded), and
    // the component's outer boundary was nested as a hole of one of its own faces: every
    // label 0. From the vertex, the edges leaving it meet the ray where it starts
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    try bisectedCircle(&o);
    try o.run();
    try expectPlanar(&o);
    // The circle wound once over all of its disc
    try testing.expectApproxEqAbs(@as(f64, PI), areaWhere(&o, 1, null).area, 1e-9);
}

test "overlay: a ray a rounding above a vertex an arc and a line leave orders them as the overlay did" {
    // The overlay fuzz target's find (2026-11-12): a small circle's leftmost vertex one
    // ulp above the height of a vertex (2.75, 0.25) that a line and an arc leave upward;
    // at that height the arc's exact crossing (its radius rounded, its welded end a
    // rounding off its circle) fell west of the line's, the circle was nested in the wrong
    // region and labelled −1 for the polygon it lies outside of
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 0.5, 2 }, .b = .{ 1.5, 4 }, .arc = .{ .c = .{ 0.5, 3.25 }, .r = 1.25, .ccw = true } });
    try o.addEdge(.{ .a = .{ 1.5, 4 }, .b = .{ 0.5, 2 }, .arc = .{ .c = .{ 0.5, 3.25 }, .r = 1.25, .ccw = false } });
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 4, 0.25 }, .b = .{ 3.5, 0.25000000000000006 }, .arc = .{ .c = .{ 3.75, 0.25 }, .r = 0.25, .ccw = false } });
    try o.addEdge(.{ .a = .{ 3.5, 0.25000000000000006 }, .b = .{ 4, 0.25 }, .arc = .{ .c = .{ 3.75, 0.25 }, .r = 0.25, .ccw = false } });
    for ([_][2]Vec2{ .{ .{ 4.5, 1 }, .{ 4.25, 0.75 } }, .{ .{ 4.25, 0.75 }, .{ 4, 1 } }, .{ .{ 4, 1 }, .{ 4.25, 1.25 } }, .{ .{ 4.25, 1.25 }, .{ 4.5, 1 } } }) |e| {
        try o.addEdge(.{ .a = e[0], .b = e[1], .arc = .{ .c = .{ 4.25, 1 }, .r = 0.25, .ccw = false } });
    }
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 2.75, 0.25 }, .b = .{ 3.5, 6 } });
    try o.addEdge(.{ .a = .{ 3.5, 6 }, .b = .{ 0, 5.5 }, .arc = .{ .c = .{ 2, 4 }, .r = 2.5, .ccw = true } });
    try o.addEdge(.{ .a = .{ 0, 5.5 }, .b = .{ 2.75, 0.25 }, .arc = .{ .c = .{ 0.0625, 2.1875 }, .r = 3.313089570174643, .ccw = false } });
    try o.addEdge(.{ .a = .{ 0, 3.25 }, .b = .{ 1.75, 0.5 } });
    try o.addEdge(.{ .a = .{ 1.75, 0.5 }, .b = .{ 2, 3.25 }, .arc = .{ .c = .{ 0.5, 2 }, .r = 1.9525624189766635, .ccw = false } });
    try o.addEdge(.{ .a = .{ 2, 3.25 }, .b = .{ 1, 3.25 } });
    try o.addEdge(.{ .a = .{ 1, 3.25 }, .b = .{ 6, 4 } });
    try o.addEdge(.{ .a = .{ 6, 4 }, .b = .{ 1.75, 2 }, .arc = .{ .c = .{ 4.375, 1.9375 }, .r = 2.6257439422000006, .ccw = true } });
    try o.addEdge(.{ .a = .{ 1.75, 2 }, .b = .{ 3.25, 1.25 } });
    try o.addEdge(.{ .a = .{ 3.25, 1.25 }, .b = .{ 1.25, 0.5 } });
    try o.addEdge(.{ .a = .{ 1.25, 0.5 }, .b = .{ 0, 3.25 } });
    try o.run();
    try expectPlanar(&o);
    // The faces inside the small circle (every vertex of their outer cycle in its box):
    // wound once by it, clockwise, and not at all by the polygon east of which it lies
    var inside: usize = 0;
    for (o.faces.items, 0..) |f, i| {
        const in_box = for (o.halvesOf(f.outer)) |h| {
            const p = o.point(o.origin(h));
            if (p[0] < 3.5 - 1e-9 or p[0] > 4 + 1e-9 or p[1] < -1e-9 or p[1] > 0.5 + 1e-9) break false;
        } else true;
        if (!in_box) continue;
        inside += 1;
        try testing.expectEqual(@as(i32, -1), o.windingOf(@intCast(i), 1));
        try testing.expectEqual(@as(i32, 0), o.windingOf(@intCast(i), 2));
    }
    try testing.expectEqual(@as(usize, 1), inside);
}

test "overlay: two arcs between the same vertices within the zone of each other are one edge, the lens between them no region" {
    // Over a chord 0.02 long, circles of radius 2.5 and 2.2 bow 2e-5 and 2.27e-5: each
    // past the zone of the chord, the two 2.7e-6 apart
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    const a = Vec2{ 0, 0 };
    const b = Vec2{ 0.02, 0 };
    const r1 = 2.5;
    const r2 = 2.2;
    try o.addEdge(.{ .a = a, .b = b, .arc = .{ .c = .{ 0.01, @sqrt(r1 * r1 - 1e-4) }, .r = r1, .ccw = true } });
    try o.addEdge(.{ .a = b, .b = a, .arc = .{ .c = .{ 0.01, @sqrt(r2 * r2 - 1e-4) }, .r = r2, .ccw = false } });
    try o.run();
    try testing.expectEqual(@as(usize, 1), o.edges.items.len);
    try testing.expectEqual(@as(u32, 2), o.edges.items[0].contributions);
    try testing.expectEqual(@as(usize, 0), o.faces.items.len);
    try expectPlanar(&o);
}

/// The point of the stub family's circle, about the origin, at `angle`.
fn onStubCircle(angle: f64) Vec2 {
    return .{ STUB_RADIUS * @cos(angle), STUB_RADIUS * @sin(angle) };
}

test "overlay: an arc piece within the zone of its chord keeps its circle, cut off at either end of its arc, run either way" {
    // The nightly's find (2026-11-20, bm): the piece of an arc of radius 4.1 between its
    // end and a vertex 0.0012 rad along it was taken for its chord, a line 6e-4 rad off
    // the circle's tangent at the end. A circle of two arcs, one starting the stub short
    // of the point to +x of the centre or ending the stub past it, and a square with a
    // side along the radius through that point, which cuts the stub off: the circle's
    // four pieces are arcs, the square's six are lines. The outline's other arc is of
    // another circle through the first arc's ends, so each end is a plain vertex, an
    // outline's corner: an arc of the same circle there would make it smooth (`Joint`),
    // joining two arcs and no end of the curve, and the arcs would be merged across it,
    // no stub made, which this test is about (made smooth once welded, not at the given
    // bits: its ends given one ulp apart made it plain until the audit of 2026-12-14)
    for (STUB_ANGLES) |stub| {
        for ([_]bool{ false, true }) |at_end| {
            for ([_]bool{ true, false }) |ccw| {
                errdefer std.debug.print("a stub of {d} rad at the arc's {s}, the circle run {s}\n", .{ stub, if (at_end) "end" else "start", if (ccw) "counter-clockwise" else "clockwise" });
                var o = Overlay.init(talloc.allocator(), tol);
                defer o.deinit();
                _ = try o.addInput();
                const start: f64 = if (at_end) stub - PI else -stub;
                const ends = [_]Vec2{ onStubCircle(start), onStubCircle(start + PI) };
                // The other arc's circle: its centre across the chord on the first arc's side
                const second = vec.scale2(.{ -ends[0][1], ends[0][0] }, STUB_SECOND_OFFSET / STUB_RADIUS);
                const second_radius = vec.distance2(second, ends[0]);
                for (ends, 0..) |end, k| {
                    const to = ends[1 - k];
                    const c: Vec2 = if (k == 0) .{ 0, 0 } else second;
                    const r = if (k == 0) STUB_RADIUS else second_radius;
                    try o.addEdge(if (ccw) .{ .a = end, .b = to, .arc = .{ .c = c, .r = r, .ccw = true } } else .{ .a = to, .b = end, .arc = .{ .c = c, .r = r, .ccw = false } });
                }
                _ = try o.addInput();
                const corners = [_]Vec2{ .{ STUB_RADIUS - 1, 0 }, .{ STUB_RADIUS + 1, 0 }, .{ STUB_RADIUS + 1, 1 }, .{ STUB_RADIUS - 1, 1 } };
                for (corners, 0..) |corner, k| try o.addEdge(.{ .a = corner, .b = corners[(k + 1) % corners.len] });
                try o.run();
                try expectPlanar(&o);
                var arcs: usize = 0;
                for (o.edges.items) |e| arcs += @intFromBool(e.arc != null);
                try testing.expectEqual(@as(usize, 10), o.edges.items.len);
                try testing.expectEqual(@as(usize, 4), arcs);
            }
        }
    }
}

test "overlay: an arc within the zone of the line between its ends is one edge with it, the line's; past the zone, the lens between them is a face" {
    for (STUB_ANGLES ++ [_]f64{STUB_PAST_CHORD}) |angle| {
        errdefer std.debug.print("an arc of {d} rad\n", .{angle});
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        const a = onStubCircle(-angle);
        const b = onStubCircle(0);
        try o.addEdge(.{ .a = a, .b = b, .arc = .{ .c = .{ 0, 0 }, .r = STUB_RADIUS, .ccw = true } });
        try o.addEdge(.{ .a = b, .b = a });
        try o.run();
        try expectPlanar(&o);
        if (angle == STUB_PAST_CHORD) {
            try testing.expectEqual(@as(usize, 2), o.edges.items.len);
            try testing.expectEqual(@as(usize, 1), o.faces.items.len);
            continue;
        }
        try testing.expectEqual(@as(usize, 1), o.edges.items.len);
        try testing.expectEqual(@as(u32, 2), o.edges.items[0].contributions);
        try testing.expect(o.edges.items[0].arc == null);
        try testing.expectEqual(@as(usize, 0), o.faces.items.len);
    }
}

test "overlay: arcs bowing either side of the line between their ends, each within the zone of it, are one edge with it" {
    // Two lenses on one chord, an arc and the line each, the second's circle the first's
    // mirrored in the line: the arcs are farther apart than either is from the line, 1.6
    // zones at the most, and the line takes both, whichever of them is given first
    for (STUB_ANGLES) |angle| {
        for ([_]bool{ true, false }) |first_line_first| {
            for ([_]bool{ true, false }) |second_line_first| {
                errdefer std.debug.print("arcs of {d} rad, the line given first in the first lens: {}, in the second: {}\n", .{ angle, first_line_first, second_line_first });
                var o = Overlay.init(talloc.allocator(), tol);
                defer o.deinit();
                const a = onStubCircle(-angle);
                const b = onStubCircle(0);
                const mirrored = vec.add2(a, b);
                const lenses = [_][2]overlay.InputEdge{
                    .{ .{ .a = b, .b = a }, .{ .a = a, .b = b, .arc = .{ .c = .{ 0, 0 }, .r = STUB_RADIUS, .ccw = true } } },
                    .{ .{ .a = a, .b = b }, .{ .a = b, .b = a, .arc = .{ .c = mirrored, .r = STUB_RADIUS, .ccw = true } } },
                };
                for (lenses, [_]bool{ first_line_first, second_line_first }) |lens, line_first| {
                    _ = try o.addInput();
                    try o.addEdge(lens[if (line_first) 0 else 1]);
                    try o.addEdge(lens[if (line_first) 1 else 0]);
                }
                try o.run();
                try expectPlanar(&o);
                try testing.expectEqual(@as(usize, 1), o.edges.items.len);
                try testing.expectEqual(@as(u32, 4), o.edges.items[0].contributions);
                try testing.expect(o.edges.items[0].arc == null);
                try testing.expectEqual(@as(usize, 0), o.faces.items.len);
            }
        }
    }
}

test "overlay: a ring doubling back along a tangent circle, a line crossing both arcs where they are within the zone, is planar" {
    // The nightly's find (run 43525003122, locus): the arcs of two internally tangent
    // circles meet at (4.5, 4.25), the ring turning back there; the line's crossings with
    // both, 0.0165 from it, weld to one vertex, and both arcs cut there made two edges
    // between the same vertices, a lens of area 1.9e-8 the map counted as a cycle
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 0, 4.25 }, .b = .{ 4.5, 4.25 }, .arc = .{ .c = .{ 2.25, 5.375 }, .r = 2.5155764746872635, .ccw = true } });
    try o.addEdge(.{ .a = .{ 4.5, 4.25 }, .b = .{ 0.5, 4.25 }, .arc = .{ .c = .{ 2.5, 5.25 }, .r = 2.23606797749979, .ccw = false } });
    try o.addEdge(.{ .a = .{ 0.5, 4.25 }, .b = .{ 1, 3.5 }, .arc = .{ .c = .{ 1.125, 4.125 }, .r = 0.6373774391990981, .ccw = true } });
    try o.addEdge(.{ .a = .{ 1, 3.5 }, .b = .{ 5.750000000000001, 4.5 } });
    try o.addEdge(.{ .a = .{ 5.750000000000001, 4.5 }, .b = .{ 5.75, 6 } });
    try o.addEdge(.{ .a = .{ 5.75, 6 }, .b = .{ 0, 4.25 }, .arc = .{ .c = .{ 3.75, 2.25 }, .r = 4.25, .ccw = true } });
    try o.run();
    try expectPlanar(&o);
}

test "overlay: circles missing each other by less than the zone touch at one vertex on both; by more, meet nowhere; by the zone, refused" {
    // A circle inside another, 1e-6 short of it at the top, where neither has an end. The
    // meeting test on the square-rooted distance with the zone's slack took them as
    // touching there and cut both at a point on neither (the radical line's foot); the
    // exact signs alone (D26) then said nested, which left a touch of two circles on the
    // grid to the rounding of their radii (the nightly, 2026-11-16). Coincidence first
    // (D16, Leo 2026-11-16): within the zone they touch, at one vertex midway between
    // them, within the zone of both
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try circle(&o, .{ 0, 0 }, 2);
    _ = try o.addInput();
    try circle(&o, .{ 0, 1 }, 1 - 1e-6);
    try o.run();
    try testing.expectEqual(@as(usize, 5), o.points.items.len);
    // At the top: each circle keeps the seam farthest from the touch, at its bottom
    // (`Overlay.mergeSmooth`)
    var at_top: usize = 0;
    for (o.points.items) |p| if (@abs(p[0]) < 0.5 and p[1] > 1.5) {
        at_top += 1;
        try testing.expect(@abs(vec.length2(.{ p[0], p[1] }) - 2) <= tol.zone);
        try testing.expect(@abs(vec.distance2(.{ p[0], p[1] }, .{ 0, 1 }) - (1 - 1e-6)) <= tol.zone);
    };
    try testing.expectEqual(@as(usize, 1), at_top);
    try expectPlanar(&o);
    // Twice the zone short: nested, no vertex at the top
    var apart = Overlay.init(talloc.allocator(), tol);
    defer apart.deinit();
    _ = try apart.addInput();
    try circle(&apart, .{ 0, 0 }, 2);
    _ = try apart.addInput();
    try circle(&apart, .{ 0, 1 }, 1 - 2 * tol.zone);
    try apart.run();
    try testing.expectEqual(@as(usize, 4), apart.points.items.len);
    try expectPlanar(&apart);
    // The zone short to rounding: refused (D27)
    var at = Overlay.init(talloc.allocator(), tol);
    defer at.deinit();
    _ = try at.addInput();
    try circle(&at, .{ 0, 0 }, 2);
    _ = try at.addInput();
    try circle(&at, .{ 0, 1 }, 1 - tol.zone);
    try testing.expectError(error.AtTolerance, at.run());
}

test "overlay: a line tangent to an arc at their shared vertex, far out, meets it there only" {
    // The sheet rule's first run (2026-11-16, the plain chain run): a face of a union of
    // an offset sheet, turned 0.014 rad and moved 2e6 out, its line tangent to its arc at
    // their vertex. The touch's place along them moves by √(2·r·δ) for a rounding δ of the
    // line (5e-5 at 2e6), and the overlay cut both 2.26e-5 from the vertex, a point the
    // sheet does not have. Two curves that never part beyond the zone between their shared
    // vertex and a meeting meet once, at the vertex. The face as it came
    const a = Vec2{ 2000002.1381644835, -2999996.402944513 };
    const v = Vec2{ 2000001.9573746538, -2999996.972016436 };
    const b = Vec2{ 2000002.2701891724, -2999996.33661458 };
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try o.addEdge(.{ .a = a, .b = v });
    try o.addEdge(.{ .a = v, .b = b, .arc = .{ .c = .{ 2000004.2177559903, -2999997.690122426 }, .r = 2.3717082451262845, .ccw = false } });
    try o.addEdge(.{ .a = b, .b = a, .arc = .{ .c = .{ 2000003.9996, -2999999.9434328717 }, .r = 4, .ccw = true } });
    try o.run();
    try testing.expectEqual(@as(usize, 3), o.points.items.len);
    try testing.expectEqual(@as(usize, 3), o.edges.items.len);
    try expectPlanar(&o);
}

test "overlay: two arcs crossing at a shared vertex and again 5.8e-3 on, a lens 9.2e-6 thick between, are cut at both" {
    // The overlay target's find (2026-11-16, on 7a1bfb5e), the arrangement as it came:
    // taking a meeting the curves reach from a shared vertex within the zone for that
    // vertex's own left the second crossing uncut, and the map was not planar. Only a
    // meeting within rounding of the vertex's contact is it; the lens is merged as before
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 2, 2.75 }, .b = .{ 3.75, 0.75 } });
    try o.addEdge(.{ .a = .{ 3.75, 0.75 }, .b = .{ 0.75, 0.75 } });
    try o.addEdge(.{ .a = .{ 0.75, 0.75 }, .b = .{ 3.75, 5.5 }, .arc = .{ .c = .{ 4.625, 1.625 }, .r = 3.972562145517676, .ccw = true } });
    try o.addEdge(.{ .a = .{ 3.75, 5.5 }, .b = .{ 5, 2.5 } });
    try o.addEdge(.{ .a = .{ 5, 2.5 }, .b = .{ 4.75, 5.5 } });
    try o.addEdge(.{ .a = .{ 4.75, 5.5 }, .b = .{ 1, 1.75 }, .arc = .{ .c = .{ 1.9375, 4.5625 }, .r = 2.9646353064078554, .ccw = false } });
    try o.addEdge(.{ .a = .{ 1, 1.75 }, .b = .{ 2, 1.5 }, .arc = .{ .c = .{ 1.5625, 1.875 }, .r = 0.5762215285808054, .ccw = false } });
    try o.addEdge(.{ .a = .{ 2, 1.5 }, .b = .{ 2, 2.75 } });
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 7.5, 3.75 }, .b = .{ 3.5, 3.7500000000000004 }, .arc = .{ .c = .{ 5.5, 3.75 }, .r = 2, .ccw = true } });
    try o.addEdge(.{ .a = .{ 3.5, 3.7500000000000004 }, .b = .{ 7.5, 3.75 }, .arc = .{ .c = .{ 5.5, 3.75 }, .r = 2, .ccw = true } });
    _ = try o.addInput();
    try o.addEdge(.{ .a = .{ 3.75, 3.75 }, .b = .{ 0.75, 3.5 } });
    try o.addEdge(.{ .a = .{ 0.75, 3.5 }, .b = .{ 4.75, 2.5 } });
    try o.addEdge(.{ .a = .{ 4.75, 2.5 }, .b = .{ 0, 4.75 } });
    try o.addEdge(.{ .a = .{ 0, 4.75 }, .b = .{ 3.75, 3.75 } });
    try o.addEdge(.{ .a = .{ 4, 4.5 }, .b = .{ 6, 5.25 } });
    try o.addEdge(.{ .a = .{ 6, 5.25 }, .b = .{ 1.7500000000000002, 5.75 } });
    try o.addEdge(.{ .a = .{ 1.7500000000000002, 5.75 }, .b = .{ 2, 1.5 } });
    try o.addEdge(.{ .a = .{ 2, 1.5 }, .b = .{ 5, 1.75 }, .arc = .{ .c = .{ 3.625, 0.125 }, .r = 2.1286732957408003, .ccw = false } });
    try o.addEdge(.{ .a = .{ 5, 1.75 }, .b = .{ 2.75, 2.25 } });
    try o.addEdge(.{ .a = .{ 2.75, 2.25 }, .b = .{ 4, 4.5 } });
    try o.run();
    try expectPlanar(&o);
}

test "overlay: two circles on the grid touching inside, their radii square roots, meet at one vertex" {
    // The nightly's find (2026-11-16, run 43773180777, locus): radii √11.25 and √0.3125,
    // centres √7.8125 apart, their difference: touching inside at (3.6, 6.8). The radii
    // rounded, the exact sign said nested, no vertex was made there, and a sheet's face
    // between the arcs touched itself where it had none
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try circle(&o, .{ 3, 3.5 }, @sqrt(11.25));
    _ = try o.addInput();
    try circle(&o, .{ 3.5, 6.25 }, @sqrt(0.3125));
    try o.run();
    var at_touch: usize = 0;
    for (o.points.items) |p| at_touch += @intFromBool(vec.distance2(.{ p[0], p[1] }, .{ 3.6, 6.8 }) <= tol.zone);
    try testing.expectEqual(@as(usize, 1), at_touch);
    try expectPlanar(&o);
}

test "overlay: circles touching exactly meet at one vertex, crossing at two" {
    // Internally tangent (centres 1.25 apart, radii 3 and 1.75), the touch at (2.4, 1.8)
    // where neither has an end; and a pair crossing near tangency
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try circle(&o, .{ 0, 0 }, 3);
    _ = try o.addInput();
    try circle(&o, .{ 0.75, 1 }, 1.75);
    try o.run();
    var at_touch: usize = 0;
    for (o.points.items) |p| at_touch += @intFromBool(vec.distance2(.{ p[0], p[1] }, .{ 1.8, 2.4 }) <= tol.zone);
    try testing.expectEqual(@as(usize, 1), at_touch);
    try expectPlanar(&o);
}

test "overlay: a sliver far from the origin is a face, its area as near the origin" {
    // A cycle's signed area summed about the world's origin: a sliver 1e7 out summed
    // terms of 1e14 to an area of 0, and a cycle of no area is no face. About a point
    // of the cycle the sum is as near as anywhere else (D27's rule: from a local point)
    const sliver = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 0.5, 0.01 } };
    var areas: [2]f64 = undefined;
    for ([_]Vec2{ .{ 0, 0 }, .{ 1e7, 1e7 } }, &areas) |at, *area| {
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        var ring: [3]Vec2 = undefined;
        for (sliver, &ring) |p, *q| q.* = vec.add2(p, at);
        try polygon(&o, &ring);
        try o.run();
        try expectPlanar(&o);
        try testing.expectEqual(@as(usize, 1), o.faces.items.len);
        area.* = areaWhere(&o, 1, null).area;
    }
    // The far sliver's apex is where its coordinates round it, 1.9e-9 at most
    try testing.expectApproxEqAbs(@as(f64, 0.005), areas[0], 1e-15);
    try testing.expectApproxEqAbs(areas[0], areas[1], 1e-9);
}

test "overlay: a vertex the zone from coincident sides given either way round is on both or neither, at the zone to rounding refused" {
    // A point measured against a line from the given edge's start is 1.00000000003e-5
    // from it one way round and 9.99999999997e-6 the other (the zone 1e-5): two triangles
    // sharing that side, each giving it its own way, had it cut on one and not the other,
    // the side kept whole beside its two pieces through the point, a sliver face one zone
    // wide between them. Measured by one measure either way, the exact turn over the
    // side's length: at the zone to rounding refused (D27), a hair either side cut on both
    // or on neither
    const a = Vec2{ 0.5488586922664005, 2.483174774363169 };
    const b = Vec2{ 5.959108785343814, 4.628549545013987 };
    const at = Vec2{ 3.57730011599369, 3.684080446739448 };
    const along = vec.scale2(vec.sub2(b, a), 1 / vec.distance2(a, b));
    const away = Vec2{ -along[1], along[0] };
    // The point's side of the line, and the way from the line to it
    const out = vec.scale2(away, std.math.sign(vec.dot2(vec.sub2(at, a), away)));
    for ([_]f64{ 0, -2e-6, 2e-6 }) |nudge| {
        errdefer std.debug.print("the point moved {e} off the line\n", .{nudge});
        const p = vec.addScaled2(at, out, nudge);
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try polygon(&o, &.{ a, b, .{ 3, 6 } });
        _ = try o.addInput();
        try polygon(&o, &.{ b, a, .{ 3, 1 } });
        // A small triangle with a corner on the point, reaching away from the side (its
        // normal toward the point, (b − a) turned a quarter left), crossing nothing
        try polygon(&o, &.{ p, vec.add2(p, vec.add2(vec.scale2(away, 0.5), vec.scale2(along, 0.1))), vec.add2(p, vec.add2(vec.scale2(away, 0.5), vec.scale2(along, -0.1))) });
        if (nudge == 0) {
            try testing.expectError(error.AtTolerance, o.run());
            continue;
        }
        try o.run();
        try expectPlanar(&o);
        // The side is one edge from end to end or two through the point, never both
        var ends: [3]u32 = undefined;
        for ([_]Vec2{ a, b, p }, &ends) |q, *v| v.* = for (0..o.points.items.len) |i| {
            if (vec.distance2(o.point(@intCast(i)), q) <= tol.zone) break @intCast(i);
        } else unreachable;
        var between: [3]usize = @splat(0);
        for (o.edges.items) |e| for ([_][2]u32{ .{ ends[0], ends[1] }, .{ ends[0], ends[2] }, .{ ends[2], ends[1] } }, &between) |pair, *n| {
            n.* += @intFromBool((e.a == pair[0] and e.b == pair[1]) or (e.a == pair[1] and e.b == pair[0]));
        };
        errdefer std.debug.print("edges a–b {d}, a–p {d}, p–b {d}\n", .{ between[0], between[1], between[2] });
        const want: [3]usize = if (nudge < 0) .{ 0, 1, 1 } else .{ 1, 0, 0 };
        try testing.expectEqualSlices(usize, &want, &between);
    }
}

/// Exactly one face is wound by the first input, the island's disc of radius `r`, once:
/// its windings by the two inputs after it are `second` and `third`.
fn expectIslandWindings(o: *const Overlay, r: f64, second: i32, third: i32) !void {
    var islands: usize = 0;
    for (o.faces.items, 0..) |f, fi| {
        if (o.windingOf(@intCast(fi), 0) == 0) continue;
        islands += 1;
        try testing.expectEqual(@as(i32, 1), o.windingOf(@intCast(fi), 0));
        try testing.expectApproxEqAbs(PI * r * r, o.cycles.items[f.outer].area, 1e-9);
        try testing.expectEqual(second, o.windingOf(@intCast(fi), 1));
        try testing.expectEqual(third, o.windingOf(@intCast(fi), 2));
    }
    try testing.expectEqual(@as(usize, 1), islands);
}

test "overlay: an island's ray through a circle's lowest point, a line's vertex with the circle a rounding east of it and above, places the island east of the line" {
    // The overlay fuzz target's find (2026-11-20, bo), reduced: a small circle about
    // (6, 2.75), an island touching nothing; to its west a circle of radius 0.25 about
    // (4.5, 3) whose lowest point (4.5, 2.75) is on the island's ray, and a triangle whose
    // side ran through that point, welded with the circle at (4.500000000000003,
    // 2.750000000000004): 1.8e-15 east of the lowest point and 4e-15 over the ray. The
    // circle's arc into that vertex has a piece down its west half to the lowest point
    // and one 4e-15 high up to the vertex; the side crosses the ray 2e-16 west of the
    // lowest point. About the vertex the side is east of the arc; by the exact crossings
    // it is west of the lowest point, and the arc's west piece, which does not end at the
    // vertex, was ordered that way: the side beat the east piece, the west piece beat the
    // side, the east piece the west, and the island was placed outside the triangle. The
    // find's side ran from (6.000000000000001, 5.75) down to (3.5000000000000004, 0.75),
    // its crossing with the circle built from the upper end. Built from the foot of the
    // circle's centre (`meeting.LineCircle`, find rb) it lands nearer that point, so the side here is
    // another, whose crossing is as the find's was: a double east of the lowest point and
    // one over the ray, the side 2e-16 west of the lowest point on the ray
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    try circle(&o, .{ 6, 2.75 }, 0.25);
    _ = try o.addInput();
    try polygon(&o, &.{ .{ 6.125000000000001, 4.21875 }, .{ -2, -3.125 }, .{ 9, -3.125 } });
    _ = try o.addInput();
    try circle(&o, LOWEST_CENTRE, LOWEST_RADIUS);
    try o.run();
    try expectPlanar(&o);
    // As the find had it: the welded vertex east of the lowest point and over the ray
    const welded: Vec2 = .{ 4.500000000000002, 2.7500000000000004 };
    var found = false;
    for (o.points.items) |p| found = found or (p[0] == welded[0] and p[1] == welded[1]);
    try testing.expect(found);
    // The island is inside the triangle and outside the circle
    try expectIslandWindings(&o, 0.25, 1, 0);
}

test "overlay: an island's ray through a circle's lowest point, a vertex of the circle and of a polygon a rounding off that point any way, places the island by the polygon's sides" {
    // The cases about the find above: the circle's two lower arcs end at a vertex a few
    // doubles from its lowest point, either side of it or straight over it, under the
    // ray, on it and over it, and that vertex is a corner of a polygon whose side comes
    // to it from above, from either side, and leaves it down to the west, steep or
    // shallow, or to the east. The island is east of the circle, inside the polygon,
    // its ray along the lowest point's height: the arcs' pieces at the lowest point and
    // the side leaving the vertex downward meet the ray within a rounding of each
    // other, and the island is inside the polygon whichever of them is the nearer
    const lowest: Vec2 = .{ LOWEST_CENTRE[0], LOWEST_CENTRE[1] - LOWEST_RADIUS };
    const east: Vec2 = .{ LOWEST_CENTRE[0] + LOWEST_RADIUS, LOWEST_CENTRE[1] };
    const west: Vec2 = .{ LOWEST_CENTRE[0] - LOWEST_RADIUS, LOWEST_CENTRE[1] };
    const arc: overlay.Arc = .{ .c = LOWEST_CENTRE, .r = LOWEST_RADIUS, .ccw = true };
    for (LOWEST_X_STEPS) |dx| for (LOWEST_Y_STEPS) |dy| for (LOWEST_FROM) |from| for (LOWEST_TO) |to| {
        errdefer std.debug.print("the vertex {d} doubles east of the lowest point and {d} up, the side from ({d}, {d}) to ({d}, {d})\n", .{ dx, dy, from[0], from[1], to[0], to[1] });
        const at: Vec2 = .{ lowest[0] + dx * LOWEST_X_STEP, lowest[1] + dy * LOWEST_Y_STEP };
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        try circle(&o, vec.add2(lowest, LOWEST_ISLAND), LOWEST_ISLAND_RADIUS);
        _ = try o.addInput();
        try polygon(&o, &.{ vec.add2(lowest, from), at, vec.add2(lowest, to), vec.add2(lowest, LOWEST_LAST) });
        _ = try o.addInput();
        try o.addEdge(.{ .a = east, .b = west, .arc = arc });
        try o.addEdge(.{ .a = west, .b = at, .arc = arc });
        try o.addEdge(.{ .a = at, .b = east, .arc = arc });
        try o.run();
        try expectPlanar(&o);
        try expectIslandWindings(&o, LOWEST_ISLAND_RADIUS, 1, 0);
    };
}

/// The triple point family's arrangement, its line shifted `shift` in y, turned `quarter`
/// quarter turns about the origin after a mirror in the y axis when `mirrored`: exact moves,
/// so the map must be the same in each.
fn triplePoint(o: *Overlay, shift: f64, quarter: usize, mirrored: bool) !void {
    const turn = EXTREME_ENDS[quarter];
    const line_from: Vec2 = .{ TRIPLE_LINE_FROM[0], TRIPLE_LINE_FROM[1] + shift };
    const line_to: Vec2 = .{ TRIPLE_LINE_TO[0], TRIPLE_LINE_TO[1] + shift };
    const rings = [_][]const overlay.InputEdge{
        &.{ TRIPLE_ARC_A, .{ .a = TRIPLE_ARC_A.b, .b = TRIPLE_ARC_A.a } },
        &.{ TRIPLE_ARC_B, .{ .a = TRIPLE_ARC_B.b, .b = TRIPLE_ARC_B.a } },
        &.{ .{ .a = line_from, .b = line_to }, .{ .a = line_to, .b = TRIPLE_CORNER }, .{ .a = TRIPLE_CORNER, .b = line_from } },
    };
    for (rings) |ring| {
        _ = try o.addInput();
        for (ring) |e| {
            var m = if (mirrored) mirroredEdge(e) else e;
            m = movedEdge(m, turn, .{ 0, 0 });
            try o.addEdge(m);
        }
    }
}

/// Edge `e` mirrored in the y axis: its ends and centre's x negated, its arc run the other
/// way round.
fn mirroredEdge(e: overlay.InputEdge) overlay.InputEdge {
    var m: overlay.InputEdge = .{ .a = .{ -e.a[0], e.a[1] }, .b = .{ -e.b[0], e.b[1] } };
    if (e.arc) |arc| m.arc = .{ .c = .{ -arc.c[0], arc.c[1] }, .r = arc.r, .ccw = !arc.ccw };
    return m;
}

test "overlay: three curves crossing pairwise a zone apart, two crossings on the third curve, are planar" {
    // The locus target's overlay find (its first ReleaseSafe session, 2026-11-21, cb): two
    // arcs crossing at v, a line 1.24 zones from v crossing each 0.9 of the zone from the
    // other's circle. The cuts put each of those crossings on the other arc, so each arc's
    // piece from v, 1.3 zones long, ran to a vertex 0.9 of the zone off its own circle; the
    // order about v went by the circles' tangents there, 44° the other way round from the
    // pieces' ends, and the cycles were walked as a map of genus one (V - E + F short by 2)
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    try triplePoint(&o, 0, 0, false);
    try o.run();
    try expectPlanar(&o);
}

test "overlay: three curves crossing pairwise near one point, the line moved through every regime, are planar alike in each quarter turn and mirrored" {
    for (TRIPLE_LINE_SHIFTS) |shift| {
        var first: ?[3]usize = null;
        for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("line shifted {e}, quarter turns {d}, mirrored {}\n", .{ shift, quarter, mirrored });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try triplePoint(&o, shift, quarter, mirrored);
            try o.run();
            try expectPlanar(&o);
            const counts = [3]usize{ o.points.items.len, o.edges.items.len, o.faces.items.len };
            if (first) |f| try testing.expectEqual(f, counts) else first = counts;
        };
    }
}

/// Find jf's circles (`JF_CENTRES`), the join's radius grown `step` zones, each a circle of
/// its own input in two counter-clockwise halves (the inputs the other way round when
/// `reversed`), mirrored in the y axis when `mirrored`, then turned by `turn` and shifted by
/// `shift`.
fn jfCircles(o: *Overlay, step: f64, turn: Vec2, shift: Vec2, mirrored: bool, reversed: bool) !void {
    for (0..JF_CENTRES.len) |k| {
        const i = if (reversed) JF_CENTRES.len - 1 - k else k;
        const c = JF_CENTRES[i];
        const r = if (i == JF_CENTRES.len - 1) JF_RADII[i] + step * tol.zone else JF_RADII[i];
        const east = Vec2{ c[0] + r, c[1] };
        const west = Vec2{ c[0] - r, c[1] };
        _ = try o.addInput();
        for ([_]overlay.InputEdge{
            .{ .a = east, .b = west, .arc = .{ .c = c, .r = r, .ccw = true } },
            .{ .a = west, .b = east, .arc = .{ .c = c, .r = r, .ccw = true } },
        }) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, turn, shift));
    }
}

test "overlay: three circles crossing pairwise near one point, the third's radius through every regime, are planar alike turned all round, mirrored, far out and in either order (find jf's family)" {
    talloc.begin();
    defer talloc.end();
    // Find jf: in the find's frame the first crossing's two pieces, 1.13 and 1.18 zones long
    // and each ending on the other's circle, left it by their circles' tangents 54° the other
    // way round from their chords, and the x axis through it lay between: each was put in
    // its half by its stored circle (`Leaving.upperHalf`), the two in the halves opposite
    // their chords', while the order within a half reads their samples (`endSide`: each end
    // within the zone of the other's circle), a map of genus one in 48 of the 192 frames. A
    // piece within the zone of the axis goes in its half as `endSide` reads it against a
    // line along the axis as long as it, the samples deciding where that does not. Each
    // step's frames are alike: the same faces. At the step of -2 every crossing lies within
    // the zone of the third circle and none of another: the three short pieces between them,
    // 1.0 to 1.1 zones long, were cut at each other's ends in every pass and redrawn from
    // their copies, bowing by a millionth of a zone, to one side and then to the other, and
    // the passes never settled (`TooMany`). The first mean of one of the three bows by less
    // than its circle rounds, so it is a line (`bowsPastRounding`), and the vertex beside it is not
    // between its ends (`between`): both are needed, and the third pass has nothing to cut
    for (JF_JOIN_STEPS) |step| {
        var first: ?usize = null;
        for (0..JF_TURNS) |k| for ([_]bool{ false, true }) |mirrored| for (JF_SHIFTS) |shift| for ([_]bool{ false, true }) |reversed| {
            errdefer std.debug.print("the join grown {d} zones, turned {d}/{d}, mirrored {}, shifted {any}, reversed {}\n", .{ step, k, JF_TURNS, mirrored, shift, reversed });
            const angle = 2 * PI * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(JF_TURNS));
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try jfCircles(&o, step, .{ @cos(angle), @sin(angle) }, shift, mirrored, reversed);
            try o.run();
            try expectPlanar(&o);
            if (first) |faces| try testing.expectEqual(faces, o.faces.items.len) else first = o.faces.items.len;
        };
    }
}

/// The tangent family's arrangement: the larger circle (input 0, counter-clockwise), the
/// smaller of variant `small` (input 1, clockwise) and the island with its west vertex
/// `rise` above the tangent height (input 2, clockwise), mirrored in the y axis when
/// `mirrored`, then turned `quarter` quarter turns: exact moves. Its discs, moved alike,
/// into `discs`.
fn tangentCircles(o: *Overlay, small: usize, rise: f64, quarter: usize, mirrored: bool, discs: *[3]Disc) !void {
    const turn = EXTREME_ENDS[quarter];
    const sc = TANGENT_SMALL_CENTRES[small];
    const sr = TANGENT_SMALL_RADII[small];
    const small_east: Vec2 = .{ sc[0] + sr, sc[1] };
    const small_top: Vec2 = .{ sc[0], sc[1] + sr };
    const island_east: Vec2 = .{ TANGENT_ISLAND_CENTRE[0] + TANGENT_ISLAND_RADIUS, TANGENT_ISLAND_CENTRE[1] };
    const island_west: Vec2 = .{ TANGENT_ISLAND_CENTRE[0] - TANGENT_ISLAND_RADIUS, rise };
    const large_arc: overlay.Arc = .{ .c = TANGENT_LARGE_CENTRE, .r = TANGENT_LARGE_RADIUS, .ccw = true };
    const small_arc: overlay.Arc = .{ .c = sc, .r = sr, .ccw = false };
    const island_arc: overlay.Arc = .{ .c = TANGENT_ISLAND_CENTRE, .r = TANGENT_ISLAND_RADIUS, .ccw = false };
    var large: [QUARTER_TURNS]overlay.InputEdge = undefined;
    for (&large, 0..) |*e, k| e.* = .{ .a = TANGENT_LARGE_ENDS[k], .b = TANGENT_LARGE_ENDS[(k + 1) % QUARTER_TURNS], .arc = large_arc };
    const rings = [_][]const overlay.InputEdge{
        &large,
        &.{ .{ .a = small_east, .b = small_top, .arc = small_arc }, .{ .a = small_top, .b = small_east, .arc = small_arc } },
        &.{ .{ .a = island_east, .b = island_west, .arc = island_arc }, .{ .a = island_west, .b = island_east, .arc = island_arc } },
    };
    for (rings) |ring| {
        _ = try o.addInput();
        for (ring) |e| {
            const m = if (mirrored) mirroredEdge(e) else e;
            try o.addEdge(movedEdge(m, turn, .{ 0, 0 }));
        }
    }
    const placed = [3]Disc{
        .{ .input = 0, .c = TANGENT_LARGE_CENTRE, .r = TANGENT_LARGE_RADIUS },
        .{ .input = 1, .c = sc, .r = sr, .ccw = false },
        .{ .input = 2, .c = TANGENT_ISLAND_CENTRE, .r = TANGENT_ISLAND_RADIUS, .ccw = false },
    };
    for (placed, discs) |d, *out| {
        const c: Vec2 = if (mirrored) .{ -d.c[0], d.c[1] } else d.c;
        // A mirror turns a circle the other way round
        out.* = .{ .input = d.input, .c = movedPoint(c, turn, .{ 0, 0 }), .r = d.r, .ccw = d.ccw != mirrored };
    }
}

test "overlay: an island beside two circles tangent at their lowest points, welded a rounding off the smaller's, is nested by the welded vertex's order" {
    // The overlay fuzz target's nightly find (2026-11-22, da): two circles internally
    // tangent at their lowest points, the smaller's 8.9e-16 below the larger's, welded at
    // the larger's lowest vertex 4.4e-16 west of both; an island's west vertex 3.1e-17
    // above that height. The nesting ray from the island crossed both circles a rounding
    // above the welded vertex, where the smaller circle, exactly, is east of the larger,
    // and the island was nested between them, inside the larger circle. The overlay's order
    // about the welded vertex, which both arcs end at past their lowest points, has the
    // smaller inside the larger; the island lies outside both
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    var discs: [3]Disc = undefined;
    try tangentCircles(&o, 0, TANGENT_ISLAND_RISES[0], 0, false, &discs);
    try o.run();
    try expectPlanar(&o);
    try expectDiscWindings(&o, &discs);
}

test "overlay: an island beside two tangent circles is labelled by its discs in each quarter turn, mirrored, about the tangent height" {
    // The cases about the find above: the smaller circle a rounding off and exact, the
    // island's west vertex a rounding above, at, below and a few roundings above the tangent
    // height, in each quarter turn (the half turn has the circles tangent at their highest
    // points and the ray a rounding below the welded vertex: the same find moved whole, dc)
    // and mirrored. Every face's windings against the discs' own count
    for (0..TANGENT_SMALL_CENTRES.len) |small| for (TANGENT_ISLAND_RISES) |rise| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("smaller circle {d}, island vertex {e} up, quarter turn {d}, mirrored {}\n", .{ small, rise, quarter, mirrored });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var discs: [3]Disc = undefined;
        try tangentCircles(&o, small, rise, quarter, mirrored, &discs);
        try o.run();
        try expectPlanar(&o);
        try expectDiscWindings(&o, &discs);
    };
}

/// The tangent cluster's arrangement (find ds): two circles tangent inside at their west
/// points, the smaller given as two arcs from that point, the larger through it, the line
/// through that point tangent to both, and a circle crossing all three
/// where the two tangent ones are within the zone of each other, `rise` along the line
/// from the tangency: the smaller circle's crossing welded onto the larger's, its piece
/// from the tangency turned by that. Mirrored in the y axis when `mirrored`, turned
/// `quarter` quarter turns, then shifted by `shift`.
fn tangentCluster(o: *Overlay, rise: f64, quarter: usize, mirrored: bool, shift: Vec2) !void {
    const v = CLUSTER_TANGENCY;
    const small: Vec2 = .{ v[0] + CLUSTER_SMALL, v[1] };
    const large: Vec2 = .{ v[0] + CLUSTER_LARGE, v[1] };
    // The crossing circle through the line at `rise`, its centre to the east of it
    const cross_r = CLUSTER_CROSS_R;
    const cross_c: Vec2 = .{ v[0] + CLUSTER_CROSS_DX, v[1] + rise - @sqrt(cross_r * cross_r - CLUSTER_CROSS_DX * CLUSTER_CROSS_DX) };
    const top: Vec2 = .{ v[0], v[1] + CLUSTER_LINE };
    const bottom: Vec2 = .{ v[0], v[1] - CLUSTER_LINE };
    const corner: Vec2 = .{ v[0] - CLUSTER_LINE, v[1] };
    const rings = [_][]const overlay.InputEdge{
        &.{ .{ .a = .{ small[0] + CLUSTER_SMALL, small[1] }, .b = v, .arc = .{ .c = small, .r = CLUSTER_SMALL, .ccw = true } }, .{ .a = v, .b = .{ small[0] + CLUSTER_SMALL, small[1] }, .arc = .{ .c = small, .r = CLUSTER_SMALL, .ccw = true } } },
        &.{ .{ .a = .{ large[0], large[1] + CLUSTER_LARGE }, .b = .{ large[0], large[1] - CLUSTER_LARGE }, .arc = .{ .c = large, .r = CLUSTER_LARGE, .ccw = true } }, .{ .a = .{ large[0], large[1] - CLUSTER_LARGE }, .b = .{ large[0], large[1] + CLUSTER_LARGE }, .arc = .{ .c = large, .r = CLUSTER_LARGE, .ccw = true } } },
        &.{ .{ .a = .{ cross_c[0] + cross_r, cross_c[1] }, .b = .{ cross_c[0] - cross_r, cross_c[1] }, .arc = .{ .c = cross_c, .r = cross_r, .ccw = true } }, .{ .a = .{ cross_c[0] - cross_r, cross_c[1] }, .b = .{ cross_c[0] + cross_r, cross_c[1] }, .arc = .{ .c = cross_c, .r = cross_r, .ccw = true } } },
        &.{ .{ .a = top, .b = corner }, .{ .a = corner, .b = bottom }, .{ .a = bottom, .b = top } },
    };
    for (rings) |ring| {
        _ = try o.addInput();
        for (ring) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
    }
}

test "overlay: a line tangent to two circles tangent inside at a vertex, crossed where the circles are within the zone, is planar (find ds)" {
    // The overlay's ReleaseSafe session on 05c27278 (ds): circles of radii 3 and 3.25
    // tangent inside at (0, 4.75), the line x = 0 tangent to both there, and a circle
    // crossing all three 0.0247 up, where the two are 7.8e-6 apart: the smaller's crossing
    // is welded onto the larger's, so the smaller's piece from the tangency runs to a
    // vertex 8e-6 off its circle, its tangent turned 3.2e-4 rad left. 100 zones along it
    // lay 1.5e-7 left of the line, from 4e-3 on to its end on the right: the order about
    // the tangency put it left, and the map had genus one (V - E + F short by 2). Curves
    // within the zone of each other where sampled are ordered where they part
    // (`Leaving.at`)
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    try tangentCluster(&o, CLUSTER_RISES[0], 0, false, .{ 0, 0 });
    try o.run();
    try expectPlanar(&o);
}

test "overlay: the tangent cluster crossed nearer and farther from the tangency is planar alike in each quarter turn and mirrored, and far out" {
    for (CLUSTER_RISES) |rise| for (CLUSTER_SHIFTS) |shift| {
        var first: ?[3]usize = null;
        for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("crossed {d} up, shifted ({d}, {d}), quarter turns {d}, mirrored {}\n", .{ rise, shift[0], shift[1], quarter, mirrored });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try tangentCluster(&o, rise, quarter, mirrored, shift);
            try o.run();
            try expectPlanar(&o);
            const counts = [3]usize{ try usedVertices(&o), o.edges.items.len, o.faces.items.len };
            if (first) |f| try testing.expectEqual(f, counts) else first = counts;
        };
    };
}

/// Find hy's lens, the side's region input 0, the arc's input 1 and the corner's input 2
/// (`LENS_VERTEX`).
fn tangentLens(o: *Overlay, along: f64, in: f64, before: f64, quarter: usize, mirrored: bool, shift: Vec2) !void {
    const v = LENS_VERTEX;
    const r = LENS_RADIUS;
    const end: Vec2 = .{ v[0] + along, v[1] + r - @sqrt(r * r - along * along) - in * tol.zone };
    const side = [_]Vec2{ .{ v[0] - 1, v[1] - 1 }, .{ v[0] + 1, v[1] - 1 }, .{ v[0] + 1, v[1] }, v, .{ v[0] - 1, v[1] } };
    const over = [_]overlay.InputEdge{
        .{ .a = v, .b = end, .arc = .{ .c = .{ v[0], v[1] + r }, .r = r, .ccw = true } },
        .{ .a = end, .b = .{ end[0], v[1] + LENS_TOP } },
        .{ .a = .{ end[0], v[1] + LENS_TOP }, .b = .{ v[0] - LENS_WEST, v[1] + LENS_TOP } },
        .{ .a = .{ v[0] - LENS_WEST, v[1] + LENS_TOP }, .b = v },
    };
    _ = try o.addInput();
    for (side, 0..) |p, i| {
        const e: overlay.InputEdge = .{ .a = p, .b = side[(i + 1) % side.len] };
        try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
    }
    _ = try o.addInput();
    for (over) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
    const corner: Vec2 = .{ end[0] - before, v[1] };
    const under = [_]Vec2{ corner, .{ corner[0] - LENS_SPREAD, v[1] - LENS_BELOW }, .{ corner[0] + LENS_SPREAD, v[1] - LENS_BELOW } };
    _ = try o.addInput();
    for (under, 0..) |p, i| {
        const e: overlay.InputEdge = .{ .a = p, .b = under[(i + 1) % under.len] };
        try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
    }
}

test "overlay: an arc leaving a vertex along a side, tangent to it, its end welded within the zone of the side, is put in its half by its circle: planar alike in each quarter turn and mirrored, and far out (find hy)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find hy on 4756264c: an offset's band arc of radius 1 tangent
    // to the sheet's side at a vertex, cut 0.006 on at a vertex welded 9.1e-6 off its
    // circle towards the side. The piece through its ends left the vertex under the side
    // and crossed back over it by its middle, within the zone of the axis all the way, so
    // its half was its middle sample's rounding: put under the side at the vertex and over
    // it at its end, the lens between them was walked twisted and the offset's windings
    // went wrong across 399 edges; the shrunk sheet held area outside the sheet. A curve
    // that never parts from the axis by the zone is put in its half by its stored circle
    // (`Leaving.upperHalf`), as `endSide` reads it against the curves it leaves with
    for (LENS_ALONG) |along| for (LENS_IN) |in| for (LENS_BEFORE) |before| for (LENS_SHIFTS) |shift| {
        var first: ?[3]usize = null;
        for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("arc's end {d} along, {d} zones in, the corner {d} short of it, shifted ({d}, {d}), quarter turns {d}, mirrored {}\n", .{ along, in, before, shift[0], shift[1], quarter, mirrored });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try tangentLens(&o, along, in, before, quarter, mirrored, shift);
            try o.run();
            try expectPlanar(&o);
            const counts = [3]usize{ o.points.items.len, o.edges.items.len, o.faces.items.len };
            if (first) |f| try testing.expectEqual(f, counts) else first = counts;
        };
    };
}

test "overlay: a circle cut twice on one ray from its centre is cut once there, its piece between the cuts their chord (find dz)" {
    talloc.begin();
    defer talloc.end();
    // Find dz: at (2.5, 3) a line tangent to one circle crosses another, and a line of
    // that circle's input crosses there too. Turned π/4 and shifted (1e5, −2e5), the
    // rounding made the tangent line cut its circle twice, 1.46e-5 apart, both cuts the
    // zone of the second circle and on the ray from its centre through the crossing
    // exactly; so the second circle was cut at both. Its piece between them, as an arc
    // with ends on one ray, read as a whole turn (`arcSpan`), was cut again at every
    // vertex of the circle, and the faces inside it took in the disc: the third input's
    // windings weighed 16.04 against its area's 4.17. The piece is its chord
    // (`Overlay.piece`, `oneRay`). In each quarter turn, a hair off the ray, mirrored and
    // shifted, the arrangement is planar and its windings weigh the inputs' areas
    for (DZ_TURNS) |base| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| for (DZ_SHIFTS) |shift| {
        const angle = base + @as(f64, @floatFromInt(quarter)) * PI / 2.0;
        errdefer std.debug.print("turned {d}, mirrored {}, shifted ({d}, {d})\n", .{ angle, mirrored, shift[0], shift[1] });
        const turn: Vec2 = .{ @cos(angle), @sin(angle) };
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var areas: [DZ_INPUTS.len]f64 = @splat(0);
        var lengths: [DZ_INPUTS.len]f64 = @splat(0);
        for (DZ_INPUTS, &areas, &lengths) |edges, *area, *length| {
            _ = try o.addInput();
            var from: ?Vec2 = null;
            for (edges) |e| {
                const m = movedEdge(if (mirrored) mirroredEdge(e) else e, turn, shift);
                try o.addEdge(m);
                const f = from orelse m.a;
                from = f;
                area.* += greenTerm(m, f) / 2;
                length.* += if (m.arc) |arc| arc.r * overlay.arcSweep(m.a, m.b, arc) else vec.distance2(m.a, m.b);
            }
        }
        try o.run();
        try expectPlanar(&o);
        for (areas, lengths, 0..) |own, length, k| {
            var weighed: f64 = 0;
            for (o.faces.items, 0..) |f, fi| {
                var area = o.cycles.items[f.outer].area;
                for (o.holesOf(@intCast(fi))) |h| area += o.cycles.items[h].area;
                weighed += @as(f64, @floatFromInt(o.windingOf(@intCast(fi), @intCast(k)))) * area;
            }
            errdefer std.debug.print("input {d}: its area {d}, the faces' windings weigh {d}\n", .{ k, own, weighed });
            try testing.expectApproxEqAbs(own, weighed, 2 * tol.zone * length + 1e-9 * @max(@abs(own), 1));
        }
    };
}

/// Twice the signed area edge `e` sweeps about `from` (Green's theorem on the edge as
/// given: its chord's triangle and, for an arc, its segment).
fn greenTerm(e: overlay.InputEdge, from: Vec2) f64 {
    var twice = overlay.chordTerm(e.a, e.b, from);
    if (e.arc) |arc| {
        const theta = overlay.arcSweep(e.a, e.b, arc);
        const segment = arc.r * arc.r * (theta - @sin(theta));
        twice += if (arc.ccw) segment else -segment;
    }
    return twice;
}

/// Find eb's arrangement (`EB_INPUTS`), mirrored in the y axis when `mirrored`, turned by
/// `angle` about the origin and shifted, as the fuzzer moves an arrangement whole.
fn ebArrangement(o: *Overlay, angle: f64, shift: Vec2, mirrored: bool) !void {
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    for (EB_INPUTS) |edges| {
        _ = try o.addInput();
        for (edges) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, turn, shift));
    }
}

test "overlay: a piece of one of two circles tangent outside, its vertex welded off both, ends outside the other and is ordered so (find eb)" {
    // Find eb: turned a hair and moved 2e6 out, the circles' tangency is welded 9.4e-6 off
    // both, and from there the smaller's piece, 4.3e-3 long, ends 1.5e-5 outside the
    // larger's circle, past the zone: cut nowhere on it, so on its right. The circles
    // through the pieces' ends (`throughEnds`), which the samples follow, crossed before
    // the piece ended, and the samples, within the zone of each other as far as they go,
    // put the piece on the larger's left: a map of genus one (V - E + F short by 2). Two
    // pieces not parted are told by the shorter's end against the longer's stored circle,
    // the cut test's own question (`endSide`)
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    try ebArrangement(&o, EB_TURN, EB_SHIFT, false);
    try o.run();
    try expectPlanar(&o);
}

test "overlay: the tangent circles of find eb, turned by hairs and quarter turns, mirrored and moved far out, are planar" {
    talloc.begin();
    defer talloc.end();
    for (EB_TURNS) |angle| for (EB_SHIFTS) |shift| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("turned {d}, shifted ({d}, {d}), mirrored {}\n", .{ angle, shift[0], shift[1], mirrored });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        try ebArrangement(&o, angle, shift, mirrored);
        try o.run();
        try expectPlanar(&o);
    };
}

test "overlay: two pies of one radius about corners a hair apart, their arcs crossing at a grazing angle by a radial edge's end, are planar and as large wherever they are, mirrored or not" {
    // The 2D chain fuzzer's find ey on 73d5d8ee: an offset's round joins at two corners
    // 7.1e-5 apart, one closing a cusp; their circles, of one radius, crossed at 4.7e-5 rad
    // 6.3e-5 from the cusp join's radial edge's end, and, the sheet moved 3.6e6 out, the
    // arcs leaving the crossing that way were within their samples' rounding of each
    // other: equal bends read as one curve, unordered (`leavingSide`), and the faces
    // between were walked into the outer boundary, 1.5 of area lost. Equal bends of two
    // circles are told apart by their tangents (`tangentOrder`). Each distance apart,
    // each move, mirrored or not: planar, and the pies' union the area it has in place
    for (GRAZING_APART) |apart| for ([_]bool{ false, true }) |mirrored| {
        const away = vec.scale2(vec.perp2(GRAZING_SECOND[0]), -apart);
        const centres = [2]Vec2{ GRAZING_CORNER, vec.add2(GRAZING_CORNER, away) };
        const ends = [2][2]Vec2{ GRAZING_FIRST, GRAZING_SECOND };
        var in_place: f64 = 0;
        for (GRAZING_MOVES, 0..) |move, m| {
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            const turn: Vec2 = .{ @cos(move.angle), @sin(move.angle) };
            for (centres, ends) |c, e| {
                _ = try o.addInput();
                const a = vec.addScaled2(c, e[0], GRAZING_RADIUS);
                const b = vec.addScaled2(c, e[1], GRAZING_RADIUS);
                var pie = [3]overlay.InputEdge{
                    .{ .a = c, .b = a },
                    .{ .a = a, .b = b, .arc = .{ .c = c, .r = GRAZING_RADIUS, .ccw = true } },
                    .{ .a = b, .b = c },
                };
                if (mirrored) {
                    var turned: [3]overlay.InputEdge = undefined;
                    // Mirrored, then run the other way round: a region still
                    for (pie, 0..) |edge, k| {
                        const m_edge = mirroredEdge(edge);
                        turned[2 - k] = .{ .a = m_edge.b, .b = m_edge.a, .arc = if (m_edge.arc) |arc| .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw } else null };
                    }
                    pie = turned;
                }
                for (pie) |edge| try o.addEdge(movedEdge(edge, turn, move.shift));
            }
            try o.run();
            errdefer std.debug.print("{e} apart, mirrored {}, move {d}\n", .{ apart, mirrored, m });
            try expectPlanar(&o);
            var area: f64 = 0;
            for (o.faces.items, 0..) |f, i| {
                if (o.windingOf(@intCast(i), 0) == 0 and o.windingOf(@intCast(i), 1) == 0) continue;
                area += o.cycles.items[f.outer].area;
                for (o.holesOf(@intCast(i))) |h| area += o.cycles.items[h].area;
            }
            if (m == 0) in_place = area;
            try testing.expectApproxEqAbs(in_place, area, GRAZING_AREA_CLOSE);
        }
    };
}

test "overlay: a small circle crossing a larger one inside it by a hair where both are split is cut at both crossings wherever it is, either order, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    // Find fi's family (offset_test): circles drawn as two half arcs split at their
    // leftmost and rightmost points, a disc inside a circle crossing it by 1e-7 at the
    // leftmost points, welded into one vertex. In place the crossings 3.5e-4 either side
    // were taken for that vertex's own meeting (`sameMeeting`): the stretch of an arc from
    // the vertex was measured from the vertex, which lay on the other circle, and not from
    // its own circle's point there, 1e-7 off it, and the arcs crossed where the map had no
    // vertex, a pinch in place and two cusps turned a quarter. Each depth, each move,
    // either order, mirrored or not: planar, both crossings. The two circles' seams there
    // decide nothing: each is joined on its own circle (`Overlay.joinArcs`), no vertex, and
    // the lens 1e-7 thick between the crossings is one edge (welded into one plain vertex,
    // two circles' seams were a third vertex between the crossings until the review of
    // 2026-12-15)
    for (SEAM_CROSS_DEPTHS) |depth| for ([_]bool{ false, true }) |small_first| for ([_]bool{ false, true }) |mirrored| {
        const touch: Vec2 = .{ SEAM_CROSS_CENTRE[0] - SEAM_CROSS_RADIUS, SEAM_CROSS_CENTRE[1] };
        const small: Vec2 = .{ touch[0] + SEAM_CROSS_SMALL - depth, touch[1] };
        const rings = [2]struct { c: Vec2, r: f64 }{ .{ .c = SEAM_CROSS_CENTRE, .r = SEAM_CROSS_RADIUS }, .{ .c = small, .r = SEAM_CROSS_SMALL } };
        for (GRAZING_MOVES, 0..) |move, m| {
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            const turn: Vec2 = .{ @cos(move.angle), @sin(move.angle) };
            for (0..2) |k| {
                const ring = rings[if (small_first) 1 - k else k];
                _ = try o.addInput();
                const east: Vec2 = .{ ring.c[0] + ring.r, ring.c[1] };
                const west: Vec2 = .{ ring.c[0] - ring.r, ring.c[1] };
                for ([2][2]Vec2{ .{ east, west }, .{ west, east } }) |ends| {
                    var e: overlay.InputEdge = .{ .a = ends[0], .b = ends[1], .arc = .{ .c = ring.c, .r = ring.r, .ccw = true } };
                    if (mirrored) e = mirroredEdge(e);
                    try o.addEdge(movedEdge(e, turn, move.shift));
                }
            }
            try o.run();
            errdefer std.debug.print("{e} deep, the small circle first {}, mirrored {}, move {d}\n", .{ depth, small_first, mirrored, m });
            try expectPlanar(&o);
            const at = movedPoint(if (mirrored) .{ -touch[0], touch[1] } else touch, turn, move.shift);
            // The vertices about the touch an edge ends at: the crossings
            var used = try talloc.allocator().alloc(bool, o.points.items.len);
            defer talloc.allocator().free(used);
            @memset(used, false);
            for (o.edges.items) |e| {
                used[e.a] = true;
                used[e.b] = true;
            }
            var near: usize = 0;
            for (used, 0..) |u, v| near += @intFromBool(u and vec.distance2(o.point(@intCast(v)), at) <= SEAM_CROSS_NEAR);
            try testing.expectEqual(@as(usize, 2), near);
        }
    };
}

/// The opposite-ways family's two regions (`AXIS_VERTEX`) with the east curve given,
/// tilted by `tilt` about the vertex, mirrored in the y axis when asked, then
/// turned by `angle` about the origin and shifted, each an input.
fn axisRegions(o: *Overlay, east: AxisEast, tilt: f64, mirrored: bool, angle: f64, shift: Vec2, areas: *[2]f64) !void {
    const t: Vec2 = .{ 0, 0 };
    const above: Vec2 = .{ 0, AXIS_ARC_RADIUS };
    const below: Vec2 = .{ 0, -AXIS_SHORT_RADIUS };
    // The west arc runs clockwise from the vertex, the bottom of its circle
    const west_angle = -PI / 2.0 - AXIS_ARC_SWEEP;
    const west_end = vec.addScaled2(above, .{ @cos(west_angle), @sin(west_angle) }, AXIS_ARC_RADIUS);
    const east_angle = PI / 2.0 - AXIS_SHORT_LENGTH / AXIS_SHORT_RADIUS;
    const down: Vec2 = .{ @cos(-tilt / 2), @sin(-tilt / 2) };
    const east_end: Vec2 = switch (east) {
        .line => vec.scale2(down, AXIS_LINE_LENGTH),
        .short_line => vec.scale2(down, AXIS_SHORT_LENGTH),
        .short_arc => vec.addScaled2(below, .{ @cos(east_angle), @sin(east_angle) }, AXIS_SHORT_RADIUS),
    };
    const east_arc: ?overlay.Arc = if (east == .short_arc) .{ .c = below, .r = AXIS_SHORT_RADIUS, .ccw = false } else null;
    const back_arc: ?overlay.Arc = if (east == .short_arc) .{ .c = below, .r = AXIS_SHORT_RADIUS, .ccw = true } else null;
    const regions = [2][4]overlay.InputEdge{
        .{
            .{ .a = t, .b = east_end, .arc = east_arc },
            .{ .a = east_end, .b = AXIS_TOP },
            .{ .a = AXIS_TOP, .b = west_end },
            .{ .a = west_end, .b = t, .arc = .{ .c = above, .r = AXIS_ARC_RADIUS, .ccw = true } },
        },
        .{
            .{ .a = t, .b = .{ 0, -AXIS_SOUTH } },
            .{ .a = .{ 0, -AXIS_SOUTH }, .b = AXIS_SIDE },
            .{ .a = AXIS_SIDE, .b = east_end },
            .{ .a = east_end, .b = t, .arc = back_arc },
        },
    };
    const tilted: Vec2 = .{ @cos(tilt), @sin(tilt) };
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    for (regions, areas) |region, *area| {
        _ = try o.addInput();
        area.* = 0;
        var from: ?Vec2 = null;
        for (region) |e| {
            const drawn = movedEdge(e, tilted, AXIS_VERTEX);
            const m = movedEdge(if (mirrored) mirroredEdge(drawn) else drawn, turn, shift);
            try o.addEdge(m);
            const f = from orelse m.a;
            from = f;
            area.* += greenTerm(m, f) / 2;
        }
    }
}

test "overlay: curves leaving a vertex the opposite ways along the x axis, one in its half by where it parts from the axis, are ordered by that half wherever they are, mirrored or not (find ga)" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find ga on 42ba0dd6: an offset's band, moved whole (turned
    // 0.3, 1000 out), had at one vertex the outer arc of an arc's sweep (radius 2.5)
    // leaving west 1.3e-3 rad under the x axis, bending up, a round join's arc (radius
    // 1.5, 1.85e-3 long) tangent to it outside leaving east 1.3e-3 rad over it, bending
    // down, and the join's radial line leaving south. The west arc's sample 100 zones
    // along was within the zone of the axis, under it, and the half it was put in was
    // read where it parted from the axis farther along, above (`Leaving.upperHalf`); in
    // that half the side between it and the east arc was read again by the first
    // samples, under the axis, and put the west arc first: the order about the vertex was
    // the other way round, the band's windings went wrong by one over half the band, 4.8
    // of area lost. Each tilt, each east curve, each move, mirrored or not: planar, each
    // region's area what its edges bound and what it is in place
    for (AXIS_TILTS) |tilt| for (std.enums.values(AxisEast)) |east| for ([_]bool{ false, true }) |mirrored| {
        var in_place: [2]f64 = undefined;
        for (AXIS_MOVES, 0..) |move, m| {
            errdefer std.debug.print("tilt {e}, the east curve {s}, mirrored {}, move {d}\n", .{ tilt, @tagName(east), mirrored, m });
            const areas = try axisWeighed(east, tilt, mirrored, move.angle, move.shift);
            if (m == 0) in_place = areas;
            try testing.expectApproxEqAbs(in_place[0], areas[0], AXIS_AREA_CLOSE);
            try testing.expectApproxEqAbs(in_place[1], areas[1], AXIS_AREA_CLOSE);
        }
    };
}

/// The opposite-ways family's regions as `axisRegions` draws and moves them, overlaid:
/// planar, and each input's windings weighing the faces to the area its edges bound;
/// those weighed areas.
fn axisWeighed(east: AxisEast, tilt: f64, mirrored: bool, angle: f64, shift: Vec2) ![2]f64 {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    var own: [2]f64 = undefined;
    try axisRegions(&o, east, tilt, mirrored, angle, shift, &own);
    try o.run();
    try expectPlanar(&o);
    var weighed: [2]f64 = @splat(0);
    for (own, &weighed, 0..) |area, *w, k| {
        for (o.faces.items, 0..) |f, fi| {
            var face_area = o.cycles.items[f.outer].area;
            for (o.holesOf(@intCast(fi))) |h| face_area += o.cycles.items[h].area;
            w.* += @as(f64, @floatFromInt(o.windingOf(@intCast(fi), @intCast(k)))) * face_area;
        }
        errdefer std.debug.print("input {d}: its area {d}, the faces' windings weigh {d}\n", .{ k, area, w.* });
        try testing.expectApproxEqAbs(area, w.*, AXIS_AREA_CLOSE);
    }
    return weighed;
}

/// The places in the order about `v` (`overlay.sortAbout`) of the curves `ls`, every
/// two of them told apart (`orderAbout` neither `along_same` nor `along_opposite`).
fn ranksAbout(v: Vec2, ls: []const overlay.Leaving, ranks: []usize) !void {
    for (ls, 0..) |x, i| for (ls[i + 1 ..]) |y| {
        const turn = overlay.orderAbout(v, x, y);
        if (turn == .along_same or turn == .along_opposite) return error.TestUnexpectedResult;
    };
    var places: [8]u32 = undefined;
    try overlay.sortAbout(testing.allocator, v, ls, places[0..ls.len]);
    for (places[0..ls.len], 0..) |k, place| ranks[k] = place;
}

/// Whether the curves ranked `ranks` run counter-clockwise in the order of their indices
/// (one of its rotations), or clockwise when `reversed`.
fn cyclicIn(ranks: []const usize, reversed: bool) bool {
    const n = ranks.len;
    for (0..n) |k| {
        const step = (ranks[(k + 1) % n] + n - ranks[k]) % n;
        if (step != (if (reversed) n - 1 else 1)) return false;
    }
    return true;
}

test "overlay: an arc leaving west under a line along the x axis, its stored circle under it, is ordered after the line, in each quarter turn, mirrored and far out (the audit of 2026-12-06, D1)" {
    // `Leaving.upperHalf` put an arc that does not part from the axis by its middle in its
    // half by its stored circle's rise from the circle's point under the vertex: the
    // vertex welded off the circle, that rose 1.5e-10 while the circle lay 5.1e-6 under
    // the axis all along, and the arc went into the upper half, the line on the axis
    // west into the lower; the side between the two, by the arc's end past the zone under
    // the line (`endSide`), put the line first. Counter-clockwise the line, the arc, a
    // line south: the order in each quarter turn, its reverse mirrored
    for (WEST_SHIFTS) |shift| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("shifted ({d}, {d}), quarter turns {d}, mirrored {}\n", .{ shift[0], shift[1], quarter, mirrored });
        const turn = EXTREME_ENDS[quarter];
        const line_edge: overlay.InputEdge = .{ .a = WEST_VERTEX, .b = WEST_LINE_END };
        const south_edge: overlay.InputEdge = .{ .a = WEST_VERTEX, .b = .{ WEST_VERTEX[0], WEST_VERTEX[1] - 1 } };
        var ls: [3]overlay.Leaving = undefined;
        var v: Vec2 = undefined;
        for ([_]overlay.InputEdge{ line_edge, WEST_ARC, south_edge }, &ls) |e, *l| {
            const m = movedEdge(if (mirrored) mirroredEdge(e) else e, turn, shift);
            v = m.a;
            l.* = overlay.leaving(m.a, m.b, m.arc, tol.zone);
        }
        var ranks: [3]usize = undefined;
        try ranksAbout(v, &ls, &ranks);
        try testing.expect(cyclicIn(&ranks, mirrored));
    };
}

test "overlay: regions either side of the west family's line and arc are planar, in each quarter turn, mirrored and far out" {
    talloc.begin();
    defer talloc.end();
    const v = WEST_VERTEX;
    const top: Vec2 = .{ v[0] - 1.6e-3, v[1] + 3e-3 };
    const b_down: Vec2 = .{ WEST_ARC.b[0], WEST_ARC.b[1] - 3e-3 };
    const east_down: Vec2 = .{ v[0] + 2e-3, v[1] - 3e-3 };
    // A triangle on the line over it, and a quad on the arc under it, each counter-clockwise
    const over = [_]overlay.InputEdge{ .{ .a = WEST_LINE_END, .b = v }, .{ .a = v, .b = top }, .{ .a = top, .b = WEST_LINE_END } };
    const under = [_]overlay.InputEdge{ WEST_ARC, .{ .a = WEST_ARC.b, .b = b_down }, .{ .a = b_down, .b = east_down }, .{ .a = east_down, .b = v } };
    for (WEST_SHIFTS) |shift| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("shifted ({d}, {d}), quarter turns {d}, mirrored {}, inputs swapped {}\n", .{ shift[0], shift[1], quarter, mirrored, swapped });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        const inputs = if (swapped) [2][]const overlay.InputEdge{ &under, &over } else [2][]const overlay.InputEdge{ &over, &under };
        for (inputs) |edges| {
            _ = try o.addInput();
            for (edges) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
        }
        try o.run();
        try expectPlanar(&o);
        try testing.expectEqual(@as(usize, 2), o.faces.items.len);
    };
}

/// Five curves leaving one vertex nearly along the x axis, either way, each a dangling
/// edge of its own input (the audit of 2026-12-06, D1: the arranged-pieces search, seed
/// 4243, the configurations it found ordered other than mirrored; the west family is
/// the second): lines, and arcs whose centres and far ends lie up to 0.6 zones off.
const ArrangedCurve = struct { b: Vec2, arc: ?overlay.Arc = null };

/// The inputs of each half-edge leaving vertex 0 of `o`, in the overlay's order about
/// it: a bit for each of the `n` inputs, input `i` as `n − 1 − i` when `reversed`.
fn inputsAboutFirst(o: *const Overlay, n: usize, reversed: bool, out: []u32) usize {
    const halves = o.out.items[o.out_start.items[0]..o.out_start.items[1]];
    for (halves, 0..) |h, k| {
        const e = o.edges.items[h / 2];
        out[k] = 0;
        for (o.contributions.items[e.first_contribution..][0..e.contributions]) |c| {
            const i: usize = if (reversed) n - 1 - c.input else c.input;
            out[k] |= @as(u32, 1) << @intCast(i);
        }
    }
    return halves.len;
}

test "overlay: curves leaving a vertex nearly along the x axis either way are ordered as their mirror image reversed, in each quarter turn and their inputs reversed (the audit of 2026-12-06, D1)" {
    talloc.begin();
    defer talloc.end();
    for (ARRANGED, 0..) |case, c| {
        var in_place: [8]u32 = undefined;
        var n: usize = 0;
        for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |reversed| {
            errdefer std.debug.print("case {d}, quarter turns {d}, mirrored {}, inputs reversed {}\n", .{ c, quarter, mirrored, reversed });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            for (0..case.curves.len) |k| {
                _ = try o.addInput();
                const curve = case.curves[if (reversed) case.curves.len - 1 - k else k];
                const e: overlay.InputEdge = .{ .a = case.v, .b = curve.b, .arc = curve.arc };
                try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], .{ 0, 0 }));
            }
            try o.run();
            // Each curve by its own index, whichever input it went in as
            var order: [8]u32 = undefined;
            const m = inputsAboutFirst(&o, case.curves.len, reversed, &order);
            if (quarter == 0 and !mirrored and !reversed) {
                n = m;
                in_place = order;
                continue;
            }
            try testing.expectEqual(n, m);
            // A rotation of the order in place, reversed where mirrored
            var any = false;
            for (0..n) |shift| {
                var same = true;
                for (0..n) |k| {
                    const at = if (mirrored) n - 1 - k else k;
                    if (in_place[(k + shift) % n] != order[at]) same = false;
                }
                if (same) any = true;
            }
            try testing.expect(any);
        };
    }
}

fn hyStoredEnd(rise: f64) Vec2 {
    const dx = HY_STORED_END - HY_STORED.c[0];
    return .{ HY_STORED_END, HY_STORED.c[1] - @sqrt(HY_STORED.r * HY_STORED.r - dx * dx) + rise };
}

test "overlay: an arc that never parts from the x axis, its far end raised through the zone, is ordered by its stored circle against a line 1° off the axis, mirrored the other way (the audit of 2026-12-06, D2)" {
    // `Leaving.upperHalf` put an arc whose first sample (then on the circle through its
    // welded ends) lay within its rounding of the axis in its half by its bend, and one
    // whose sample lay a rounding off it, by the same stored circle: the opposite halves.
    // The order about a vertex reads no axis now (`orderAbout`), and an arc's samples lie
    // on its stored circle, which raising its far end within the zone does not move: the
    // stored circle lies under the axis by 1.1e-6 at most, and the line leaving 1° over
    // east is counter-clockwise of the arc for every rise; mirrored in y, clockwise
    const v: Vec2 = .{ 0, 0 };
    for ([_]f64{ -0.9, -0.5, 0, 0.5, 0.9 }) |zones| for ([_]bool{ false, true }) |mirrored| {
        const r = zones * tol.zone;
        errdefer std.debug.print("rise {e}, mirrored in y {}\n", .{ r, mirrored });
        const end = hyStoredEnd(r);
        const flip: f64 = if (mirrored) -1 else 1;
        const arc: overlay.Arc = .{ .c = .{ HY_STORED.c[0], flip * HY_STORED.c[1] }, .r = HY_STORED.r, .ccw = !mirrored };
        const a = overlay.leaving(v, .{ end[0], flip * end[1] }, arc, tol.zone);
        const line = overlay.leaving(v, .{ @cos(0.0175), flip * @sin(0.0175) }, null, tol.zone);
        if (mirrored) {
            try testing.expectEqual(overlay.Turn.ccw, overlay.orderAbout(v, line, a));
        } else {
            try testing.expectEqual(overlay.Turn.ccw, overlay.orderAbout(v, a, line));
        }
    };
}

test "overlay: more inputs than it numbers is refused TooMany" {
    // `MAX_INPUTS` inputs, each numbered; the next refused before anything is drawn (the
    // sketch boolean's `limit_exceeded`)
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for (0..overlay.MAX_INPUTS) |_| _ = try o.addInput();
    try testing.expectError(error.TooMany, o.addInput());
}

test "overlay: the turn at a corner is the tangents' cross within a quarter turn, and at a cusp the side the curves bend to, mirrored the opposite" {
    // Arriving along +x at the origin from (−1, 0)
    const v: Vec2 = .{ 0, 0 };
    const a: Vec2 = .{ -1, 0 };
    const t1: Vec2 = .{ 1, 0 };
    const half = @sqrt(0.5);
    for ([_]f64{ 1, -1 }) |s| {
        errdefer std.debug.print("mirrored in y: {}\n", .{s < 0});
        // Lines: a turn left, right, and straight on, the cross of the tangents
        try testing.expectApproxEqAbs(s * half, overlay.turnAt(v, a, null, t1, .{ 1, s }, null, .{ half, s * half }, tol), 1e-15);
        try testing.expectApproxEqAbs(-s * half, overlay.turnAt(v, a, null, t1, .{ 1, -s }, null, .{ half, -s * half }, tol), 1e-15);
        try testing.expectEqual(@as(f64, 0), overlay.turnAt(v, a, null, t1, .{ 1, 0 }, null, .{ 1, 0 }, tol));
        // A cusp: an arc leaving back along −x, bending up (or down mirrored) to a quarter
        // of its circle: a half turn to the side it bends to, which the tangents (their
        // cross 0) cannot tell
        const cusp: overlay.Arc = .{ .c = .{ 0, s * 0.5 }, .r = 0.5, .ccw = s < 0 };
        try testing.expectEqual(s, overlay.turnAt(v, a, null, t1, .{ -0.5, s * 0.5 }, cusp, .{ -1, 0 }, tol));
        // Arriving along that arc's reverse, tangent to +x at the origin, and on along +x:
        // straight on, however the arc bends
        const back: overlay.Arc = .{ .c = cusp.c, .r = cusp.r, .ccw = !cusp.ccw };
        try testing.expectEqual(@as(f64, 0), overlay.turnAt(v, .{ -0.5, s * 0.5 }, back, .{ 1, 0 }, .{ 1, 0 }, null, .{ 1, 0 }, tol));
    }
}

/// A counter-clockwise circle as two arcs, from its highest point and its lowest.
fn twoArcs(c: Vec2, r: f64) [2]overlay.InputEdge {
    const top: Vec2 = .{ c[0], c[1] + r };
    const bottom: Vec2 = .{ c[0], c[1] - r };
    return .{ .{ .a = top, .b = bottom, .arc = .{ .c = c, .r = r, .ccw = true } }, .{ .a = bottom, .b = top, .arc = .{ .c = c, .r = r, .ccw = true } } };
}

test "overlay: two lines through one point, each touching a circle there, one radius a rounded square root, or the first line a circle touching it, meet at one vertex, the touch: alike in each quarter turn, mirrored, far out, the inputs either order (find ic)" {
    // The overlay's ReleaseSafe session on b2ca647d (ic): a line touching a circle of
    // radius √11.25 rounded, a rounding inside it, crossed it twice 8.4e-8 apart, and the
    // first root alone was kept, 4.2e-8 off the touch. Welded there before any other
    // pair's vertex, it cut the second line, which touches a circle of radius 1.25 at the
    // same point, 3.8e-8 off its own line: the piece through it crossed that circle 3e-4
    // either side, two vertices more than mirrored, where the circles' crossing was
    // welded first. Two roots within the zone are one touch at their middle (welded as a
    // set, `weldCrossings`). Two circles crossing by the rounding of their radii are the same
    // touch, their two crossings either side of it
    const touch_tangent = [_]Vec2{ .{ 3, 3 }, .{ 5, 2 }, .{ 5, 4 } };
    const along_side = [_]Vec2{ .{ 2, 2.5 }, .{ IC_TOUCH[0], 2.5 }, .{ IC_TOUCH[0], 5.5 }, .{ 2, 5.5 } };
    var triangle: [touch_tangent.len]overlay.InputEdge = undefined;
    for (&triangle, 0..) |*e, i| e.* = .{ .a = touch_tangent[i], .b = touch_tangent[(i + 1) % touch_tangent.len] };
    var square: [along_side.len]overlay.InputEdge = undefined;
    for (&square, 0..) |*e, i| e.* = .{ .a = along_side[i], .b = along_side[(i + 1) % along_side.len] };
    const rounded = twoArcs(IC_ROUNDED_CENTRE, IC_ROUNDED_RADIUS);
    const exact = twoArcs(IC_EXACT_CENTRE, IC_EXACT_RADIUS);
    const beyond = twoArcs(IC_BEYOND_CENTRE, IC_ROUNDED_RADIUS);
    for ([_][]const overlay.InputEdge{ &triangle, &beyond }, [_][]const u8{ "a line", "a circle" }) |toucher, name| {
        const rings = [_][]const overlay.InputEdge{ &rounded, toucher, &square, &exact };
        var first: ?[3]usize = null;
        for (IC_SHIFTS) |shift| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |reversed| {
            errdefer std.debug.print("touched by {s}, shifted ({d}, {d}), quarter turns {d}, mirrored {}, inputs reversed {}\n", .{ name, shift[0], shift[1], quarter, mirrored, reversed });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            for (0..rings.len) |k| {
                _ = try o.addInput();
                for (rings[if (reversed) rings.len - 1 - k else k]) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
            }
            try o.run();
            try expectPlanar(&o);
            const touch = movedPoint(if (mirrored) Vec2{ -IC_TOUCH[0], IC_TOUCH[1] } else IC_TOUCH, EXTREME_ENDS[quarter], shift);
            var near: usize = 0;
            for (o.points.items) |p| near += @intFromBool(vec.distance2(.{ p[0], p[1] }, touch) < IC_NEAR);
            try testing.expectEqual(@as(usize, 1), near);
            const counts = [3]usize{ try usedVertices(&o), o.edges.items.len, o.faces.items.len };
            if (first) |f| try testing.expectEqual(f, counts) else first = counts;
        };
    }
}

test "overlay: two pairs' crossings within the zone of each other weld at their middle, whichever pair the broad phase meets first: find ic's touches moved apart, alike in each quarter turn, mirrored, far out, the inputs either order (audit 2026-12-07, W5)" {
    // Find ic's family, the triangle (its side the tangent of the rounded circle) moved
    // `IC_APART` zones out along the circle's normal at the touch: its touch, the middle of
    // its two roots, and the square side's touch of the exact circle are crossings of two
    // pairs that far apart. The welder kept whichever the broad phase met first, by the
    // boxes' least x, which a mirror reverses, and the piece through it crossed the other
    // circle twice: 16 vertices in 24 of the 32 cases against 18. Welded as a set, the
    // touches stand at their middle, and the counts are one
    for (IC_APART) |apart| {
        const d = apart * tol.zone;
        const n = vec.normalized2(vec.sub2(IC_TOUCH, IC_ROUNDED_CENTRE)).?;
        var touch_tangent = [_]Vec2{ .{ 3, 3 }, .{ 5, 2 }, .{ 5, 4 } };
        for (&touch_tangent) |*p| p.* = vec.addScaled2(p.*, n, d);
        const along_side = [_]Vec2{ .{ 2, 2.5 }, .{ IC_TOUCH[0], 2.5 }, .{ IC_TOUCH[0], 5.5 }, .{ 2, 5.5 } };
        var triangle: [touch_tangent.len]overlay.InputEdge = undefined;
        for (&triangle, 0..) |*e, i| e.* = .{ .a = touch_tangent[i], .b = touch_tangent[(i + 1) % touch_tangent.len] };
        var square: [along_side.len]overlay.InputEdge = undefined;
        for (&square, 0..) |*e, i| e.* = .{ .a = along_side[i], .b = along_side[(i + 1) % along_side.len] };
        const rounded = twoArcs(IC_ROUNDED_CENTRE, IC_ROUNDED_RADIUS);
        const exact = twoArcs(IC_EXACT_CENTRE, IC_EXACT_RADIUS);
        const rings = [_][]const overlay.InputEdge{ &rounded, &triangle, &square, &exact };
        var first: ?[3]usize = null;
        for (IC_SHIFTS) |shift| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |reversed| {
            errdefer std.debug.print("{d} zones apart, shift ({d}, {d}), quarter {d}, mirrored {}, reversed {}\n", .{ apart, shift[0], shift[1], quarter, mirrored, reversed });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            for (0..rings.len) |k| {
                _ = try o.addInput();
                for (rings[if (reversed) rings.len - 1 - k else k]) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], shift));
            }
            try o.run();
            try expectPlanar(&o);
            const counts = [3]usize{ try usedVertices(&o), o.edges.items.len, o.faces.items.len };
            if (first) |f| try testing.expectEqualSlices(usize, &f, &counts) else first = counts;
        };
    }
}

test "overlay: the nesting search keeps the hit the scan of every segment keeps, the same in every bit, on random lines and arcs sharing ends and slots, from vertices and arcs' extremes (the audit of 2026-12-07)" {
    // `nestCycles` takes a hole's ray's nearest crossing from a search of the segments
    // nearest the vertex first; `consider`'s order is not assumed a total order, so the
    // search must keep what the scan in segment order keeps, or refuse where it does: random segments, crossing or
    // not, many sharing ends and slots, rays from their ends and from arcs' west extremes
    var prng = std.Random.DefaultPrng.init(20261207);
    const random = prng.random();
    var segments: [NEST_SEGMENTS_MOST]overlay.Segment = undefined;
    var found: usize = 0;
    var refused: usize = 0;
    for (0..NEST_ROUNDS) |round| {
        const n = 1 + random.uintLessThan(usize, NEST_SEGMENTS_MOST);
        const coarse = round % 2 == 0;
        for (segments[0..n]) |*s| {
            const a = randomPoint(random, coarse);
            var b = randomPoint(random, coarse);
            if (a[0] == b[0] and a[1] == b[1]) b[0] += 1;
            var arc: ?overlay.Arc = null;
            if (random.boolean()) {
                // A circle through both ends, its centre off their middle
                const mid = vec.lerp2(a, b, 0.5);
                const across: Vec2 = .{ a[1] - b[1], b[0] - a[0] };
                const c = vec.addScaled2(mid, across, (random.float(f64) - 0.5) * 2);
                arc = .{ .c = c, .r = vec.distance2(c, a), .ccw = random.boolean() };
            }
            s.* = .{ .a = a, .b = b, .arc = arc, .cycle = random.uintLessThan(u32, 6), .beyond = random.uintLessThan(u32, 6), .slot_a = randomSlot(random), .slot_b = randomSlot(random) };
        }
        for (0..NEST_RAYS) |k| {
            const s = segments[random.uintLessThan(usize, n)];
            var v = if (k % 2 == 0) s.a else s.b;
            var v_at: overlay.Crossing = .{ .point = v[0] };
            if (k % 3 == 0) if (s.arc) |arc| {
                v = .{ arc.c[0] - arc.r, arc.c[1] };
                v_at = .{ .arc = .{ .c = arc.c, .r = arc.r, .side = .west } };
            };
            // Refused alike where the crossings have no nearest (`nearestOf`)
            const scan = overlay.nearestByScan(talloc.allocator(), segments[0..n], v, v_at, tol.zone, 0);
            const search = overlay.nearestBySearch(talloc.allocator(), segments[0..n], v, v_at, tol.zone, 0);
            const scan_hit = scan catch |err| {
                try testing.expectError(err, search);
                refused += 1;
                continue;
            };
            const search_hit = try search;
            try testing.expectEqual(scan_hit == null, search_hit == null);
            if (scan_hit) |hit| {
                found += 1;
                try testing.expect(std.meta.eql(hit, search_hit.?));
            }
        }
    }
    try testing.expect(found > NEST_ROUNDS);
    // Random segments cross each other, as no arrangement's do: a few rays have no nearest
    try testing.expect(refused < found);
}

fn randomPoint(random: std.Random, coarse: bool) Vec2 {
    if (coarse) return .{ @floatFromInt(random.uintLessThan(u32, 8)), @floatFromInt(random.uintLessThan(u32, 8)) };
    return .{ random.float(f64) * 8, random.float(f64) * 8 };
}

fn randomSlot(random: std.Random) u32 {
    return if (random.uintLessThan(u32, 4) == 0) overlay.NO_SLOT else random.uintLessThan(u32, 4);
}

test "overlay: the broad phase's sweeps ask the pairs the scans along x asked, in the same order, boxes against boxes and against vertices (the audit of 2026-12-07)" {
    // The scans: each box by least x against those after it while their least x is within
    // its reach, and against the vertices by x within its reach, each filtered by y; the
    // sweeps with an interval tree on y must give those pairs in that order
    var prng = std.Random.DefaultPrng.init(20261207);
    const random = prng.random();
    var boxes: [BROAD_BOXES_MOST]Overlay.Box = undefined;
    var points: [BROAD_BOXES_MOST]vec.Vec3 = undefined;
    var total: usize = 0;
    for (0..BROAD_ROUNDS) |round| {
        const n = 1 + random.uintLessThan(usize, BROAD_BOXES_MOST);
        const coarse = round % 2 == 0;
        const reach: f64 = if (coarse) 0.5 else 0.01;
        for (boxes[0..n], points[0..n]) |*b, *p| {
            const a = randomPoint(random, coarse);
            const c = randomPoint(random, coarse);
            b.* = .{ .min = .{ @min(a[0], c[0]), @min(a[1], c[1]) }, .max = .{ @max(a[0], c[0]), @max(a[1], c[1]) } };
            const q = randomPoint(random, coarse);
            p.* = .{ q[0], q[1], 0 };
        }
        var order: [BROAD_BOXES_MOST]u32 = undefined;
        for (order[0..n], 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, order[0..n], @as([]const Overlay.Box, boxes[0..n]), Overlay.byMinX);
        var by_x: [BROAD_BOXES_MOST]u32 = undefined;
        for (by_x[0..n], 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, by_x[0..n], @as([]const vec.Vec3, points[0..n]), Overlay.byPointX);
        var lo: [BROAD_BOXES_MOST]f64 = undefined;
        var hi: [BROAD_BOXES_MOST]f64 = undefined;
        for (order[0..n], lo[0..n], hi[0..n]) |i, *l, *h| {
            l.* = boxes[i].min[1] - reach;
            h.* = boxes[i].max[1] + reach;
        }
        // The scans
        var expected: std.ArrayList([2]u32) = .empty;
        defer expected.deinit(talloc.allocator());
        for (order[0..n], 0..) |i, k| for (order[k + 1 .. n], k + 1..) |j, l| {
            if (boxes[j].min[0] > boxes[i].max[0] + reach) break;
            if (boxes[j].min[1] > boxes[i].max[1] + reach or boxes[j].max[1] < boxes[i].min[1] - reach) continue;
            try expected.append(talloc.allocator(), .{ @intCast(k), @intCast(l) });
        };
        var pairs = try Overlay.boxPairs(talloc.allocator(), order[0..n], boxes[0..n], lo[0..n], hi[0..n], reach, &.{});
        defer pairs.deinit(talloc.allocator());
        try testing.expectEqualSlices([2]u32, expected.items, pairs.items);
        total += pairs.items.len;
        expected.clearRetainingCapacity();
        for (order[0..n], 0..) |i, k| {
            const box = boxes[i];
            for (by_x[0..n], 0..) |v, r| {
                const p = points[v];
                if (p[0] < box.min[0] - reach or p[0] > box.max[0] + reach) continue;
                if (p[1] < box.min[1] - reach or p[1] > box.max[1] + reach) continue;
                try expected.append(talloc.allocator(), .{ @intCast(k), @intCast(r) });
            }
        }
        var near = try Overlay.vertexPairs(talloc.allocator(), order[0..n], boxes[0..n], lo[0..n], hi[0..n], reach, points[0..n], by_x[0..n], &.{});
        defer near.deinit(talloc.allocator());
        try testing.expectEqualSlices([2]u32, expected.items, near.items);
        total += near.items.len;
    }
    try testing.expect(total > BROAD_ROUNDS * 10);
}

test "overlay: the broad phase leaves out of its lines' pairs those apart by more than twice its reach alone, and nothing of an arc's (find sa)" {
    var prng = std.Random.DefaultPrng.init(20261230);
    const random = prng.random();
    const allocator = talloc.allocator();
    var left: usize = 0;
    for (0..BROAD_ROUNDS) |round| {
        // Long slanted lines, whose boxes hold others beside them; one in five no line
        const n = BROAD_BOXES_MOST;
        const reach: f64 = if (round % 2 == 0) 0.5 else 0.01;
        var lines: [n][2]Vec2 = undefined;
        var boxes: [n]Overlay.Box = undefined;
        var points: [n]vec.Vec3 = undefined;
        for (&lines, &boxes, &points) |*l, *b, *p| {
            l.* = .{ randomPoint(random, round % 4 == 0), randomPoint(random, round % 4 == 0) };
            b.* = .{ .min = .{ @min(l[0][0], l[1][0]), @min(l[0][1], l[1][1]) }, .max = .{ @max(l[0][0], l[1][0]), @max(l[0][1], l[1][1]) } };
            const q = randomPoint(random, false);
            p.* = .{ q[0], q[1], 0 };
        }
        var order: [n]u32 = undefined;
        var by_x: [n]u32 = undefined;
        for (&order, &by_x, 0..) |*o, *v, i| {
            o.* = @intCast(i);
            v.* = @intCast(i);
        }
        std.mem.sort(u32, &order, @as([]const Overlay.Box, &boxes), Overlay.byMinX);
        std.mem.sort(u32, &by_x, @as([]const vec.Vec3, &points), Overlay.byPointX);
        var lo: [n]f64 = undefined;
        var hi: [n]f64 = undefined;
        var given: [n]?[2]Vec2 = undefined;
        for (order, &lo, &hi, &given) |i, *l, *h, *g| {
            l.* = boxes[i].min[1] - reach;
            h.* = boxes[i].max[1] + reach;
            g.* = if (i % 5 == 0) null else lines[i];
        }
        for ([_]bool{ false, true }) |vertices| {
            var all = if (vertices) try Overlay.vertexPairs(allocator, &order, &boxes, &lo, &hi, reach, &points, &by_x, &.{}) else try Overlay.boxPairs(allocator, &order, &boxes, &lo, &hi, reach, &.{});
            defer all.deinit(allocator);
            var kept = if (vertices) try Overlay.vertexPairs(allocator, &order, &boxes, &lo, &hi, reach, &points, &by_x, &given) else try Overlay.boxPairs(allocator, &order, &boxes, &lo, &hi, reach, &given);
            defer kept.deinit(allocator);
            var k: usize = 0;
            for (all.items) |pair| {
                if (k < kept.items.len and std.meta.eql(kept.items[k], pair)) {
                    k += 1;
                    continue;
                }
                left += 1;
                const p = given[pair[0]].?;
                const q: [2]Vec2 = if (vertices) @splat(points[by_x[pair[1]]][0..2].*) else given[pair[1]].?;
                // Two segments that do not cross are as near as an end of one is to the other
                try testing.expect((predicates.orient2d(p[0], p[1], q[0]) > 0) == (predicates.orient2d(p[0], p[1], q[1]) > 0) or (predicates.orient2d(q[0], q[1], p[0]) > 0) == (predicates.orient2d(q[0], q[1], p[1]) > 0));
                for (q) |end| try testing.expect(incidence.segmentDistance2(p[0], p[1], end) > 2 * reach - 1e-12);
                for (p) |end| try testing.expect(incidence.segmentDistance2(q[0], q[1], end) > 2 * reach - 1e-12);
            }
            try testing.expectEqual(kept.items.len, k);
        }
    }
    try testing.expect(left > BROAD_ROUNDS * 10);
}

/// Curves leaving one vertex nearly along a line through it, either way, each a dangling
/// edge of its own input, lines and arcs whose centres lie up to 0.6 zones off the circle
/// through the vertex and their far ends, ends up to 1.2 zones off the line (a search of
/// 20,000 such stars, seed 4243, 2026-12-15): each a star the half test by the x axis
/// ordered otherwise in some turned frame (the audit of 2026-12-14, D1-1).
const AXIS_FREE = [_]struct { v: Vec2, curves: []const ArrangedCurve }{
    .{ .v = .{ -4.967125392468182, -0.39787368777309595 }, .curves = &.{
        .{ .b = .{ -4.971055497654601, -0.39787025969458406 } },
        .{ .b = .{ -4.950074971630941, -0.3978699915971755 }, .arc = .{ .c = .{ -4.953141650898544, -25.57508782584375 }, .r = 25.177214435985356, .ccw = false } },
        .{ .b = .{ -4.967148671990396, -0.3978814606059034 } },
        .{ .b = .{ -4.9671482792623465, -0.39786429542642326 }, .arc = .{ .c = .{ -5.245920006073001, -1.0772044395275628 }, .r = 0.7343101775737828, .ccw = true } },
        .{ .b = .{ -4.95858100031763, -0.39788380659530254 }, .arc = .{ .c = .{ -4.963674979270647, -1.0902929762429945 }, .r = 0.6924320816599739, .ccw = false } },
    } },
    .{ .v = .{ 0.42787504039746294, -8.794849424713698 }, .curves = &.{
        .{ .b = .{ 0.401609997269219, -8.794856761286367 } },
        .{ .b = .{ 0.4278984426029063, -8.794840450402317 } },
        .{ .b = .{ 0.4900161369500859, -8.794859852531252 }, .arc = .{ .c = .{ 0.44474960080910003, -93.35887460229368 }, .r = 84.5640322071845, .ccw = false } },
        .{ .b = .{ 0.44014695740867066, -8.7948492693698 } },
        .{ .b = .{ 0.3967267668128834, -8.794852955569842 }, .arc = .{ .c = .{ 0.3592948916762161, 458.85208385673224 }, .r = 467.64693934169406, .ccw = false } },
    } },
    .{ .v = .{ 0.6161358410154327, -9.132269179301494 }, .curves = &.{
        .{ .b = .{ 0.6115440529312796, -9.132257795946813 }, .arc = .{ .c = .{ 0.6143367245374196, -8.931935648845192 }, .r = 0.20034002378674498, .ccw = false } },
        .{ .b = .{ 0.6161255223597841, -9.132264798579037 }, .arc = .{ .c = .{ 19.280087128985432, 34.83009448169522 }, .r = 47.760160450952526, .ccw = false } },
        .{ .b = .{ 0.6149079803996749, -9.132269968190483 }, .arc = .{ .c = .{ 0.6151248428490046, -8.515777690429537 }, .r = 0.6164934741515764, .ccw = false } },
    } },
    .{ .v = .{ -2.598187370325531, -9.049839439152601 }, .curves = &.{
        .{ .b = .{ -2.6153447943516936, -9.049844887264575 }, .arc = .{ .c = .{ -2.603202537055028, -20.28600852926485 }, .r = 11.23616421473642, .ccw = true } },
        .{ .b = .{ -2.656943995906424, -9.049837306028968 }, .arc = .{ .c = .{ -2.6068369604024593, 561.8498296279743 }, .r = 570.8996734708439, .ccw = false } },
        .{ .b = .{ -2.647541875167915, -9.049848899432881 } },
    } },
    .{ .v = .{ 6.71121801452728, 8.481921615942806 }, .curves = &.{
        .{ .b = .{ 6.713031654279709, 8.481923784746993 } },
        .{ .b = .{ 6.7112257869577725, 8.481930938447594 }, .arc = .{ .c = .{ 6.9742000487486475, 8.262670515884516 }, .r = 0.3423899342921805, .ccw = false } },
        .{ .b = .{ 6.702115991826308, 8.481910528232683 }, .arc = .{ .c = .{ 6.708063993126222, 7.336337761465284 }, .r = 1.1455903484828722, .ccw = true } },
        .{ .b = .{ 6.710063054179778, 8.481923643053975 }, .arc = .{ .c = .{ 6.416312239789023, -159.21130252935592 }, .r = 167.69347764798067, .ccw = true } },
    } },
    .{ .v = .{ 3.002537448102238, -1.48420389530732 }, .curves = &.{
        .{ .b = .{ 3.008524939191854, -1.4842125044115249 }, .arc = .{ .c = .{ 3.0059765437245014, -1.1738500286120923 }, .r = 0.31037801890989775, .ccw = true } },
        .{ .b = .{ 3.0025060417079907, -1.484213358632095 }, .arc = .{ .c = .{ 2.823873853726642, -0.8913104218049027 }, .r = 0.6192267956397818, .ccw = false } },
        .{ .b = .{ 3.004428204161882, -1.4842083596614601 }, .arc = .{ .c = .{ 3.0029186826092538, -1.7239083833454432 }, .r = 0.23970761978399785, .ccw = false } },
        .{ .b = .{ 3.0106060193338586, -1.4841963349744656 }, .arc = .{ .c = .{ 3.0043964288605305, 0.841711757658011 }, .r = 2.3259167900513904, .ccw = true } },
        .{ .b = .{ 3.0025273607148564, -1.484210509018235 }, .arc = .{ .c = .{ 210.60578898718896, -318.12557648304386 }, .r = 378.63025571709085, .ccw = true } },
    } },
    .{ .v = .{ 5.4322942330205715, -7.810863728210576 }, .curves = &.{
        .{ .b = .{ 5.432261839044289, -7.810858646735508 } },
        .{ .b = .{ 5.4322859079986845, -7.810875430105404 } },
        .{ .b = .{ 5.422218371626748, -7.810868977571428 } },
        .{ .b = .{ 5.432262877599239, -7.810872547757523 }, .arc = .{ .c = .{ 55.67254395061966, -186.42602396465014 }, .r = 185.54638037930792, .ccw = true } },
        .{ .b = .{ 5.426984750613287, -7.810856707272122 }, .arc = .{ .c = .{ 5.4303742979623, -7.251987671111416 }, .r = 0.5588751658526778, .ccw = false } },
    } },
    .{ .v = .{ -7.072366897746796, 2.5633819409405123 }, .curves = &.{
        .{ .b = .{ -7.012938014451277, 2.563385092378756 } },
        .{ .b = .{ -7.071815120353996, 2.5633927018839646 } },
        .{ .b = .{ -7.070901759005127, 2.5633703460833925 }, .arc = .{ .c = .{ -7.057537205903811, 4.3448329629714015 }, .r = 1.7815172731342481, .ccw = true } },
        .{ .b = .{ -7.064790546925079, 2.563373287534418 }, .arc = .{ .c = .{ -7.069335362425076, 1.902552859503103 }, .r = 0.6608340349452867, .ccw = false } },
    } },
    .{ .v = .{ 9.91445502982556, 7.37020723586369 }, .curves = &.{
        .{ .b = .{ 10.006440049439945, 7.370216126932401 }, .arc = .{ .c = .{ 9.952362004134804, 91.01578482266791 }, .r = 83.64558378003034, .ccw = true } },
        .{ .b = .{ 9.914440230851435, 7.37021463674102 } },
        .{ .b = .{ 9.98186388483986, 7.370199546969861 }, .arc = .{ .c = .{ 9.895849183286368, -451.18468990976174 }, .r = 458.5548993995096, .ccw = false } },
    } },
    .{ .v = .{ -3.650878910507045, -9.739935816726833 }, .curves = &.{
        .{ .b = .{ -3.650899804222047, -9.739938234213238 } },
        .{ .b = .{ -3.5955850433181604, -9.739925256115423 }, .arc = .{ .c = .{ -3.6285271135223502, 17.96999652521076 }, .r = 27.709943939111632, .ccw = true } },
        .{ .b = .{ -3.64276924421616, -9.739937549134366 } },
    } },
    .{ .v = .{ 5.468594804486935, 4.274607008788043 }, .curves = &.{
        .{ .b = .{ 5.560969126344597, 4.274606614194476 }, .arc = .{ .c = .{ 5.5147266382787254, -8.302883177559119 }, .r = 12.577578988053162, .ccw = false } },
        .{ .b = .{ 5.468624973789424, 4.274616043845446 }, .arc = .{ .c = .{ 6.635299851327352, 0.3788776305665683 }, .r = 4.0666836685400325, .ccw = false } },
        .{ .b = .{ 5.4717454361942925, 4.274606290851912 }, .arc = .{ .c = .{ 5.47013575335923, 4.131271868737865 }, .r = 0.1433392051920923, .ccw = false } },
        .{ .b = .{ 5.422481547960128, 4.27461633115852 } },
        .{ .b = .{ 5.468761688026916, 4.274608073898935 } },
    } },
    .{ .v = .{ 5.339117944923768, 7.064914429344952 }, .curves = &.{
        .{ .b = .{ 5.29472827072938, 7.064903608537669 }, .arc = .{ .c = .{ 5.3212028705024, -10.490573101869945 }, .r = 17.555494798223414, .ccw = true } },
        .{ .b = .{ 5.340161190594616, 7.0649047913448895 } },
        .{ .b = .{ 5.339103335439724, 7.0649041804921335 }, .arc = .{ .c = .{ -200.47413489450668, 300.44656623406246 }, .r = 358.3739513478532, .ccw = false } },
        .{ .b = .{ 5.335726727506329, 7.064914601464056 } },
    } },
    .{ .v = .{ 6.527279239520983, -7.976303153407567 }, .curves = &.{
        .{ .b = .{ 6.527262335009309, -7.976311189917224 } },
        .{ .b = .{ 6.533372538974967, -7.9762994697067935 } },
        .{ .b = .{ 6.526128328317827, -7.976306103725775 } },
        .{ .b = .{ 6.527311652045121, -7.976306056166143 } },
        .{ .b = .{ 6.535295552233743, -7.976314807698536 }, .arc = .{ .c = .{ 6.530184041840934, -8.733506710943525 }, .r = 0.7572089147725835, .ccw = false } },
    } },
    .{ .v = .{ 6.840576043060464, 6.743017737442781 }, .curves = &.{
        .{ .b = .{ 6.843346088371158, 6.743017838425087 }, .arc = .{ .c = .{ 6.838959173273873, 89.25005327757273 }, .r = 82.50703113926924, .ccw = true } },
        .{ .b = .{ 6.761432714626337, 6.743010315789436 }, .arc = .{ .c = .{ 6.801164631502071, 5.0350894850143275 }, .r = 1.7083865118608301, .ccw = true } },
        .{ .b = .{ 6.851013835246954, 6.7430131549253804 }, .arc = .{ .c = .{ 6.841746985854111, -2.475295295806371 }, .r = 9.21831357899715, .ccw = false } },
    } },
    .{ .v = .{ -7.35677085522259, -7.436807796924607 }, .curves = &.{
        .{ .b = .{ -7.3591247187299, -7.4368114268301095 }, .arc = .{ .c = .{ -7.533386492982306, 106.32843371888929 }, .r = 113.76537308496874, .ccw = false } },
        .{ .b = .{ -7.363259783722735, -7.43681847268264 }, .arc = .{ .c = .{ -7.359352464531871, -7.838514920027866 }, .r = 0.4017211118678182, .ccw = true } },
        .{ .b = .{ -7.357135887568427, -7.436807310867162 } },
        .{ .b = .{ -7.430244481465344, -7.436813606791295 }, .arc = .{ .c = .{ -7.393480828784459, -7.7359212648472 }, .r = 0.3013553714569166, .ccw = true } },
    } },
    .{ .v = .{ -6.276829255204365, -4.181630161431105 }, .curves = &.{
        .{ .b = .{ -6.274064547899393, -4.181619575442892 }, .arc = .{ .c = .{ -6.571649045742485, 73.17753710762899 }, .r = 77.35973463728487, .ccw = true } },
        .{ .b = .{ -6.27355264359344, -4.181638860939433 }, .arc = .{ .c = .{ -6.275650721687141, -4.356512317841262 }, .r = 0.17488850426180508, .ccw = false } },
        .{ .b = .{ -6.269531095824469, -4.181622059266071 }, .arc = .{ .c = .{ -6.313956184245008, 32.546093141970395 }, .r = 36.72774522537708, .ccw = true } },
        .{ .b = .{ -6.266428464324852, -4.181622722022538 } },
        .{ .b = .{ -6.264009357631959, -4.181629463407762 }, .arc = .{ .c = .{ -6.271065509328945, 7.644567713810036 }, .r = 11.826193820265456, .ccw = true } },
    } },
    .{ .v = .{ -4.470473689616345, -7.203575043767608 }, .curves = &.{
        .{ .b = .{ -4.469906449893567, -7.203575223307837 } },
        .{ .b = .{ -4.470495256646293, -7.20356515356381 } },
        .{ .b = .{ -4.443307806892347, -7.203563188794796 }, .arc = .{ .c = .{ -4.46099155108418, 2.2022362440143612 }, .r = 9.405816607556432, .ccw = true } },
        .{ .b = .{ -4.470323720908367, -7.203586208312765 } },
        .{ .b = .{ -4.388816785685435, -7.20356671391194 }, .arc = .{ .c = .{ -4.431739376056258, 13.285971324317707 }, .r = 20.489581737034236, .ccw = true } },
    } },
};
/// The turns of `AXIS_FREE`'s stars: by 24ths of a whole turn, about the origin.
const AXIS_FREE_TURNS: usize = 24;

/// The inputs of each half-edge leaving the vertex of `o` nearest `v` (a bit each), in the
/// overlay's order about it, reversed when `reversed`, from the least: two rotations of one
/// cyclic order alike; how many.
fn orderAboutNearest(o: *const Overlay, v: Vec2, reversed: bool, out: []u32) usize {
    var nearest: u32 = 0;
    for (0..o.points.items.len) |k| {
        if (vec.distance2(o.point(@intCast(k)), v) < vec.distance2(o.point(nearest), v)) nearest = @intCast(k);
    }
    const halves = o.out.items[o.out_start.items[nearest]..o.out_start.items[nearest + 1]];
    for (halves, 0..) |h, k| {
        const e = o.edges.items[h / 2];
        out[k] = 0;
        for (o.contributions.items[e.first_contribution..][0..e.contributions]) |c| out[k] |= @as(u32, 1) << @intCast(c.input);
    }
    if (reversed) std.mem.reverse(u32, out[0..halves.len]);
    // From the least, so that two rotations of one order are equal
    const least = std.mem.indexOfMin(u32, out[0..halves.len]);
    std.mem.rotate(u32, out[0..halves.len], least);
    return halves.len;
}

test "overlay: curves leaving a vertex nearly along one line are ordered alike turned by 24ths and mirrored, or refused alike (the audit of 2026-12-14, D1-1)" {
    talloc.begin();
    defer talloc.end();
    for (AXIS_FREE, 0..) |case, c| {
        var first: ?[8]u32 = null;
        var first_n: usize = 0;
        var first_err: ?anyerror = null;
        var seen = false;
        for (0..AXIS_FREE_TURNS) |k| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("star {d}, turned {d}/{d}, mirrored {}\n", .{ c, k, AXIS_FREE_TURNS, mirrored });
            const angle = 2 * PI * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(AXIS_FREE_TURNS));
            const turn: Vec2 = .{ @cos(angle), @sin(angle) };
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            for (case.curves) |curve| {
                _ = try o.addInput();
                const e: overlay.InputEdge = .{ .a = case.v, .b = curve.b, .arc = curve.arc };
                try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, turn, .{ 0, 0 }));
            }
            const moved_v = movedEdge(.{ .a = if (mirrored) Vec2{ -case.v[0], case.v[1] } else case.v, .b = .{ 0, 0 } }, turn, .{ 0, 0 }).a;
            var order: [8]u32 = undefined;
            var n: usize = 0;
            var err: ?anyerror = null;
            if (o.run()) {
                n = orderAboutNearest(&o, moved_v, mirrored, &order);
            } else |e| {
                if (e == error.OutOfMemory) return e;
                err = e;
            }
            if (!seen) {
                seen = true;
                first_err = err;
                first_n = n;
                first = order;
                continue;
            }
            try testing.expectEqual(first_err, err);
            if (err != null) continue;
            try testing.expectEqual(first_n, n);
            try testing.expectEqualSlices(u32, first.?[0..n], order[0..n]);
        };
    }
}

/// The places about `v` of the curves `ls` sorted from the curve `first` (`sortAbout` on
/// the list rotated to start there), by each curve's own index; false where refused.
fn sortedFrom(v: Vec2, ls: []const overlay.Leaving, first: usize, out: []u32) !bool {
    const n = ls.len;
    var rotated: [8]overlay.Leaving = undefined;
    for (0..n) |k| rotated[k] = ls[(k + first) % n];
    var places: [8]u32 = undefined;
    overlay.sortAbout(testing.allocator, v, rotated[0..n], places[0..n]) catch |err| {
        if (err == error.AtTolerance) return false;
        return err;
    };
    for (places[0..n], out[0..n]) |p, *o| o.* = @intCast((p + first) % n);
    return true;
}

/// `order` (`n` curves) rotated to start at curve 0, reversed first when `reversed`.
fn fromCurveZero(order: []u32, reversed: bool) void {
    if (reversed) std.mem.reverse(u32, order);
    std.mem.rotate(u32, order, std.mem.indexOfScalar(u32, order, 0).?);
}

test "overlay: the order about a vertex of curves leaving it nearly along one line is one cyclic order from every first curve, turned by 24ths and mirrored, or refused in every frame (the audit of 2026-12-14, D1-1)" {
    // The half test by the x axis (`Leaving.upperHalf`, the opposite-ways rule) ordered
    // each of these stars otherwise in some turned frame: the half a curve was put in and
    // its place within the half were two readings. One predicate between the curves alone
    // (`orderAbout`), sorted from any of them (`sortAbout`), is one cyclic order in every
    // frame, whichever curve the sort starts from; where no cyclic order holds every pair's
    // reading, refused in every frame
    for (AXIS_FREE, 0..) |case, c| {
        const n = case.curves.len;
        var in_place: ?[8]u32 = null;
        var refused: ?bool = null;
        for (0..AXIS_FREE_TURNS) |k| for ([_]bool{ false, true }) |mirrored| for (0..n) |first| {
            errdefer std.debug.print("star {d}, turned {d}/{d}, mirrored {}, sorted from curve {d}\n", .{ c, k, AXIS_FREE_TURNS, mirrored, first });
            const angle = 2 * PI * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(AXIS_FREE_TURNS));
            const turn: Vec2 = .{ @cos(angle), @sin(angle) };
            var ls: [8]overlay.Leaving = undefined;
            var v: Vec2 = undefined;
            for (case.curves, ls[0..n]) |curve, *l| {
                const e: overlay.InputEdge = .{ .a = case.v, .b = curve.b, .arc = curve.arc };
                const m = movedEdge(if (mirrored) mirroredEdge(e) else e, turn, .{ 0, 0 });
                v = m.a;
                l.* = overlay.leaving(m.a, m.b, m.arc, tol.zone);
            }
            var order: [8]u32 = undefined;
            const made = try sortedFrom(v, ls[0..n], first, &order);
            if (refused) |r| try testing.expectEqual(r, !made) else refused = !made;
            if (!made) continue;
            fromCurveZero(order[0..n], mirrored);
            if (in_place) |p| try testing.expectEqualSlices(u32, p[0..n], order[0..n]) else in_place = order;
        };
    }
}

/// The lone circles of the smooth-run family: a centre off the grid, a radius, and the
/// numbers of arcs each is given in.
const LONE_CENTRE: Vec2 = .{ 0.3, 0.2 };
const LONE_RADIUS: f64 = 1.25;
const LONE_PARTS = [_]usize{ 2, 3, 4, 8 };

test "overlay: a lone circle given in arcs, started at any of them, either way round, turned by quarters and mirrored, is cut at its own least and greatest points by x, wherever its arcs were (the reordered-inputs oracle's island family)" {
    talloc.begin();
    defer talloc.end();
    // A circle's smooth vertices decide nothing, but a whole circle keeps two, and which
    // two was the joins' visiting order's: the arcs started elsewhere kept other quarter
    // points, beside each other one way and apart the other. Where its arcs were cut is no
    // vertex at all (`Overlay.joinArcs`): the two are the circle's own (`Overlay.Anchors`)
    var edges: [8]overlay.InputEdge = undefined;
    for (LONE_PARTS) |parts| for (0..parts) |start| for ([_]bool{ true, false }) |ccw| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("{d} arcs, started at {d}, ccw {}, quarter turns {d}, mirrored {}\n", .{ parts, start, ccw, quarter, mirrored });
        for (0..parts) |k| {
            const at = (start + k) % parts;
            const from = 2 * PI * @as(f64, @floatFromInt(at)) / @as(f64, @floatFromInt(parts));
            const to = 2 * PI * @as(f64, @floatFromInt((at + 1) % parts)) / @as(f64, @floatFromInt(parts));
            const a: Vec2 = .{ LONE_CENTRE[0] + LONE_RADIUS * @cos(from), LONE_CENTRE[1] + LONE_RADIUS * @sin(from) };
            const b: Vec2 = .{ LONE_CENTRE[0] + LONE_RADIUS * @cos(to), LONE_CENTRE[1] + LONE_RADIUS * @sin(to) };
            const e: overlay.InputEdge = if (ccw) .{ .a = a, .b = b, .arc = .{ .c = LONE_CENTRE, .r = LONE_RADIUS, .ccw = true } } else .{ .a = b, .b = a, .arc = .{ .c = LONE_CENTRE, .r = LONE_RADIUS, .ccw = false } };
            edges[if (ccw) k else parts - 1 - k] = movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], .{ 0, 0 });
        }
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        for (edges[0..parts]) |e| try o.addEdge(e);
        try o.run();
        try expectPlanar(&o);
        try testing.expectEqual(@as(usize, 2), o.edges.items.len);
        for (o.edges.items) |e| for ([_]u32{ e.a, e.b }) |v| {
            const c = edges[0].arc.?.c;
            const p = o.point(v);
            try testing.expect(std.meta.eql(p, .{ c[0] - LONE_RADIUS, c[1] }) or std.meta.eql(p, .{ c[0] + LONE_RADIUS, c[1] }));
        };
    };
}

/// Whether `p` is before `q` by x, then y.
fn lefterOrLower(p: Vec2, q: Vec2) bool {
    return p[0] < q[0] or (p[0] == q[0] and p[1] < q[1]);
}

test "overlay: a circle given twice by one input, either way round, each copy in halves or in quarters, another input along it, is one map however it is split, turned by quarters and mirrored (find jm's replay reordered)" {
    talloc.begin();
    defer talloc.end();
    // The reordered-inputs oracle on jm's replay: split in quarters, the copies' welded
    // seams were plain vertices where an input's runs met more than once, one at each
    // quarter point; in halves at two: a vertex and an edge more one way than the other.
    // Every copy's arcs end at each seam of the circle (`Overlay.cutAt`) and are merged
    // once for the circle (`Overlay.mergeSmooth`), so the split decides nothing
    var copies: [8]overlay.InputEdge = undefined;
    const circle_ccw: overlay.Arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true };
    const along = [_]overlay.InputEdge{ .{ .a = .{ -1, 0 }, .b = .{ 0, 1 }, .arc = circle_ccw }, .{ .a = .{ 0, 1 }, .b = .{ -1, 0 } } };
    for ([_]bool{ false, true }) |same_way| {
        var reference: ?[3]usize = null;
        for ([_]usize{ 2, 4 }) |first_parts| for ([_]usize{ 2, 4 }) |second_parts| for (0..QUARTER_TURNS) |quarter| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("same way {}, the copies in {d} and {d} arcs, quarter turns {d}, mirrored {}\n", .{ same_way, first_parts, second_parts, quarter, mirrored });
            var n: usize = 0;
            for ([_]usize{ first_parts, second_parts }, [_]bool{ true, same_way }) |parts, ccw| {
                test_reorder.arrangementCircle(.{ 0, 0 }, 1, parts, ccw, copies[n..][0..parts]);
                n += parts;
            }
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            for ([_][]const overlay.InputEdge{ copies[0..n], &along }) |input| {
                _ = try o.addInput();
                for (input) |e| try o.addEdge(movedEdge(if (mirrored) mirroredEdge(e) else e, EXTREME_ENDS[quarter], .{ 0, 0 }));
            }
            try o.run();
            try expectPlanar(&o);
            const counts = [3]usize{ try usedVertices(&o), o.edges.items.len, o.faces.items.len };
            if (reference) |r| try testing.expectEqual(r, counts) else reference = counts;
        };
    }
}

/// How many vertices of `o` an edge ends at.
fn usedVertices(o: *const Overlay) !usize {
    const used = try talloc.allocator().alloc(bool, o.points.items.len);
    defer talloc.allocator().free(used);
    @memset(used, false);
    for (o.edges.items) |e| {
        used[e.a] = true;
        used[e.b] = true;
    }
    return std.mem.count(bool, used, &.{true});
}

/// Line `i` of `K4_LINES` (`K4_LINES.len`: the circle) in frame `frame` (`k4Moved`), run
/// the other way when `flipped` (the circle's arcs each flipped, in the reverse order),
/// into `out`: how many edges.
fn k4Shape(i: usize, frame: usize, flipped: bool, out: *[K4_ARCS.len]overlay.InputEdge) usize {
    if (i < K4_LINES.len) {
        const l = K4_LINES[i];
        const e: overlay.InputEdge = .{ .a = l[0], .b = l[1] };
        out[0] = k4Moved(if (flipped) test_reorder.flipped(e) else e, frame);
        return 1;
    }
    for (0..K4_ARCS.len) |k| {
        const a = vec.add2(K4_CENTRE, K4_ARCS[k]);
        const b = vec.add2(K4_CENTRE, K4_ARCS[(k + 1) % K4_ARCS.len]);
        const e: overlay.InputEdge = .{ .a = a, .b = b, .arc = .{ .c = K4_CENTRE, .r = K4_RADIUS, .ccw = true } };
        out[if (flipped) K4_ARCS.len - 1 - k else k] = k4Moved(if (flipped) test_reorder.flipped(e) else e, frame);
    }
    return K4_ARCS.len;
}

/// Edge `e` in frame `frame` of `K4_FRAMES`: mirrored in the y axis from the fourth on,
/// then turned by quarters (exact moves).
fn k4Moved(e: overlay.InputEdge, frame: usize) overlay.InputEdge {
    const m = if (frame >= QUARTER_TURNS) mirroredEdge(e) else e;
    return movedEdge(m, EXTREME_ENDS[frame % QUARTER_TURNS], .{ 0, 0 });
}

/// The vertices of `o` an edge ends at, sorted by x then y, into `out`; how many.
fn usedPoints(o: *const Overlay, out: []Vec2) usize {
    var n: usize = 0;
    for (0..o.points.items.len) |v| {
        const used = for (o.edges.items) |e| {
            if (e.a == v or e.b == v) break true;
        } else false;
        if (!used) continue;
        out[n] = o.point(@intCast(v));
        n += 1;
    }
    std.mem.sort(Vec2, out[0..n], {}, struct {
        fn less(_: void, p: Vec2, q: Vec2) bool {
            return lefterOrLower(p, q);
        }
    }.less);
    return n;
}

/// The overlay of `inputs` (open segments: no map to check, `expectPlanarMap`), run, its
/// used vertices into `out` (`usedPoints`); how many.
fn k4Points(inputs: []const []const overlay.InputEdge, out: []Vec2) !usize {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for (inputs) |edges| {
        _ = try o.addInput();
        for (edges) |e| try o.addEdge(e);
    }
    try o.run();
    return usedPoints(&o, out);
}

test "overlay: where two lines, or a line and a circle, cross is the same point to the bit whichever is given first and whichever way each runs, turned by quarters and mirrored (the audit of 2026-12-14, K4)" {
    talloc.begin();
    defer talloc.end();
    // A crossing was built from the first edge's ends, `a + (b − a)·t`: given the other
    // first, or run the other way, its bits differed, and a decision at the band of a
    // vertex built from it could go either way by the order the inputs came in. Built
    // from each segment's lesser end by x then y, and the segments in the order of those
    // ends, it is the one point in each frame
    for (0..K4_FRAMES) |frame| for (0..K4_LINES.len) |i| for (i + 1..K4_LINES.len + 1) |j| {
        var reference: [K4_POINTS_MOST]Vec2 = undefined;
        var reference_n: ?usize = null;
        for ([_]bool{ false, true }) |swapped| for ([_]bool{ false, true }) |flip_i| for ([_]bool{ false, true }) |flip_j| {
            errdefer std.debug.print("frame {d}, shapes {d} and {d}, swapped {}, flipped {} {}\n", .{ frame, i, j, swapped, flip_i, flip_j });
            var first: [K4_ARCS.len]overlay.InputEdge = undefined;
            var second: [K4_ARCS.len]overlay.InputEdge = undefined;
            const p = first[0..k4Shape(i, frame, flip_i, &first)];
            const q = second[0..k4Shape(j, frame, flip_j, &second)];
            const inputs = if (swapped) [2][]const overlay.InputEdge{ q, p } else [2][]const overlay.InputEdge{ p, q };
            var points: [K4_POINTS_MOST]Vec2 = undefined;
            const n = try k4Points(&inputs, &points);
            if (reference_n) |rn| {
                try testing.expectEqual(rn, n);
                try testing.expectEqualSlices(Vec2, reference[0..rn], points[0..n]);
            } else {
                reference_n = n;
                reference = points;
            }
        };
    };
}

test "overlay: three lines and a circle crossing pairwise are the same vertices to the bit with the inputs reordered and run either way, turned by quarters and mirrored (the audit of 2026-12-14, K4)" {
    talloc.begin();
    defer talloc.end();
    // The pairs above together, the inputs in seeded orders, the circle started at a
    // seeded arc (`test_reorder.inputs`) and each shape run the other way by a bit of the
    // seed: each crossing is built from the same segments' ends in the same order,
    // whichever input came first and whichever way each runs
    for (0..K4_FRAMES) |frame| {
        var shapes: [K4_LINES.len + 1][K4_ARCS.len]overlay.InputEdge = undefined;
        var given: [K4_LINES.len + 1][]const overlay.InputEdge = undefined;
        for (&shapes, &given, 0..) |*s, *g, i| g.* = s[0..k4Shape(i, frame, false, s)];
        var reference: [K4_POINTS_MOST]Vec2 = undefined;
        const reference_n = try k4Points(&given, &reference);
        for (0..K4_SEEDS) |seed| {
            errdefer std.debug.print("frame {d}, seed {d}\n", .{ frame, seed });
            for (&shapes, &given, 0..) |*s, *g, i| g.* = s[0..k4Shape(i, frame, (seed >> @intCast(i)) & 1 == 1, s)];
            const reordered = try test_reorder.inputs(talloc.allocator(), &given, seed);
            defer reordered.deinit(talloc.allocator());
            try testing.expect(!reordered.resplit);
            var points: [K4_POINTS_MOST]Vec2 = undefined;
            const n = try k4Points(reordered.inputs, &points);
            try testing.expectEqualSlices(Vec2, reference[0..reference_n], points[0..n]);
        }
    }
}

/// Direction `k` of `JN_EIGHTHS` from a circle's centre, counter-clockwise from +x, the
/// extremes exact.
fn jnDirection(k: usize) Vec2 {
    const h = @sqrt(0.5);
    const all = [JN_EIGHTHS]Vec2{ .{ 1, 0 }, .{ h, h }, .{ 0, 1 }, .{ -h, h }, .{ -1, 0 }, .{ -h, -h }, .{ 0, -1 }, .{ h, -h } };
    return all[k % JN_EIGHTHS];
}

test "overlay: one circle given twice, by two inputs or by one, in halves or quarters split at other points, either way round, in either order, turned by quarters, mirrored and far out, is one circle cut where every copy's arcs are (finds jn, jo)" {
    talloc.begin();
    defer talloc.end();
    // Halves at east and west and quarters at the extremes: turned a quarter, the halves'
    // run kept its two ends and the quarters' run its least and greatest by x, the other
    // two; a smooth vertex cut no arc, so the halves passed the quarters' kept vertices
    // uncut and the map was not planar (Euler's count −1 for 2, find jn on aef0aa4f); one
    // input's two copies alike, a face's label −1 for 1 (find jo). A kept vertex of a
    // circle is a vertex of every arc of it (`Overlay.cutAt`). Turned by eighths: at 45°
    // the least and greatest by x, then y, are other seams again (jr). One input's copies
    // the other way round cancel, the circle's label 0 (jr's small circle)
    for ([_]bool{ false, true }) |one_input| for (JN_STARTS) |start| for (JN_PARTS) |first_parts| for (JN_PARTS) |second_parts| for ([_]bool{ true, false }) |second_ccw| for ([_]bool{ false, true }) |swapped| for (0..JN_EIGHTHS) |eighth| for ([_]bool{ false, true }) |mirrored| for (JN_SHIFTS) |shift| {
        errdefer std.debug.print("one input {}, start {d} eighths, parts {d} and {d}, second ccw {}, swapped {}, turned {d} eighths, mirrored {}, shift {any}\n", .{ one_input, start, first_parts, second_parts, second_ccw, swapped, eighth, mirrored, shift });
        try expectSeamCase(one_input, start, .{ first_parts, second_parts }, second_ccw, swapped, eighth, mirrored, shift);
    };
}

/// One case of the seam family (finds jn, jo): the circle given twice, by two inputs or
/// by one (`one_input`), the first copy counter-clockwise from east in `parts[0]` arcs,
/// the second `start` eighths on in `parts[1]`, `second_ccw` or not, given second first
/// when `swapped`, then turned `eighth` eighths and shifted: one circle, two vertices, one
/// face, labelled by each input's copies, whatever the splits and the frame.
fn expectSeamCase(one_input: bool, start: usize, parts: [2]usize, second_ccw: bool, swapped: bool, eighth: usize, mirrored: bool, shift: Vec2) !void {
    var given: [2][4]overlay.InputEdge = undefined;
    for (parts, [2]usize{ 0, start }, [2]bool{ true, second_ccw }, 0..) |n, from, ccw, k| {
        const step = JN_EIGHTHS / n;
        for (0..n) |i| {
            const a = vec.add2(JN_CENTRE, vec.scale2(jnDirection(from + i * step), JN_RADIUS));
            const b = vec.add2(JN_CENTRE, vec.scale2(jnDirection(from + (i + 1) * step), JN_RADIUS));
            const e: overlay.InputEdge = if (ccw) .{ .a = a, .b = b, .arc = .{ .c = JN_CENTRE, .r = JN_RADIUS, .ccw = true } } else .{ .a = b, .b = a, .arc = .{ .c = JN_CENTRE, .r = JN_RADIUS, .ccw = false } };
            const m = movedEdge(if (mirrored) mirroredEdge(e) else e, jnDirection(eighth), shift);
            given[k][i] = m;
        }
    }
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for (0..2) |n| {
        const k = if (swapped) 1 - n else n;
        if (n == 0 or !one_input) _ = try o.addInput();
        for (given[k][0..parts[k]]) |e| try o.addEdge(e);
    }
    try o.run();
    try expectPlanar(&o);
    try testing.expectEqual(@as(usize, 2), try usedVertices(&o));
    try testing.expectEqual(@as(usize, 2), o.edges.items.len);
    try testing.expectEqual(@as(usize, 1), o.faces.items.len);
    // Either way round the circle is the outline of each input's disc, or of its hole
    const windings = [2]i32{ if (mirrored) -1 else 1, if (second_ccw != mirrored) 1 else -1 };
    if (one_input) {
        try testing.expectEqual(windings[0] + windings[1], o.windingOf(0, 0));
    } else for (0..2) |n| try testing.expectEqual(windings[if (swapped) 1 - n else n], o.windingOf(0, @intCast(n)));
}

test "overlay: one circle given twice, split in 2, 3 or 4 arcs at other points, by one input or two, either way round, with a triangle touching it or none, turned by twelfths of a half turn, mirrored and far out, is one circle every input labels whole (the seam review, cases A to G)" {
    talloc.begin();
    defer talloc.end();
    // A: halves against quarters, two inputs; B: one input's halves and quarters; C: two
    // inputs' halves at east and west and at north and south (each input labelled half
    // the disc); D: C with a triangle touching it; E: one input's counter-clockwise halves
    // and clockwise quarters; F: halves against thirds; G: the same halves twice. Seams
    // decide nothing: every arc of the circle ends at each of them (`Overlay.cutAt`), and
    // they are merged away but two, or one beside a plain vertex (`mergeSmooth`)
    for (SEAM_SPLITS) |first| for (SEAM_SPLITS) |second| for (SEAM_OFFSETS) |offset| for ([_]bool{ false, true }) |one_input| for ([_]bool{ true, false }) |second_ccw| for ([_]bool{ false, true }) |touched| for (0..SEAM_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| for (SEAM_SHIFTS) |shift| {
        errdefer std.debug.print("splits {d} and {d}, offset {d}, one input {}, second ccw {}, touched {}, turned {d} twelfths, mirrored {}, shift {any}\n", .{ first, second, offset, one_input, second_ccw, touched, turn, mirrored, shift });
        try expectSeamReviewCase(.{ first, second }, offset, one_input, second_ccw, touched, @as(f64, @floatFromInt(turn)) * PI / 12, mirrored, shift);
    };
}

/// The point at `angle` on the seam review's circle, mirrored in x when `mirrored`, then
/// shifted.
fn seamPoint(angle: f64, mirrored: bool, shift: Vec2) Vec2 {
    const x = JN_CENTRE[0] + JN_RADIUS * @cos(angle);
    const y = JN_CENTRE[1] + JN_RADIUS * @sin(angle);
    return .{ (if (mirrored) -x else x) + shift[0], y + shift[1] };
}

/// One case of the seam review's family: see its test.
fn expectSeamReviewCase(splits: [2]usize, offset: f64, one_input: bool, second_ccw: bool, touched: bool, turn: f64, mirrored: bool, shift: Vec2) !void {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    const centre: Vec2 = .{ (if (mirrored) -JN_CENTRE[0] else JN_CENTRE[0]) + shift[0], JN_CENTRE[1] + shift[1] };
    var discs: [2]Disc = undefined;
    for (splits, [2]f64{ turn, turn + offset }, [2]bool{ true, second_ccw }, 0..) |n, start, ccw, k| {
        if (k == 0 or !one_input) _ = try o.addInput();
        // Counter-clockwise before the mirror, which turns it about
        const runs_ccw = ccw != mirrored;
        discs[k] = .{ .input = @intCast(o.inputs - 1), .c = centre, .r = JN_RADIUS, .ccw = runs_ccw };
        for (0..n) |i| {
            const from = seamPoint(start + 2 * PI * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n)), mirrored, shift);
            const to = seamPoint(start + 2 * PI * @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(n)), mirrored, shift);
            try o.addEdge(if (ccw) .{ .a = from, .b = to, .arc = .{ .c = centre, .r = JN_RADIUS, .ccw = runs_ccw } } else .{ .a = to, .b = from, .arc = .{ .c = centre, .r = JN_RADIUS, .ccw = runs_ccw } });
        }
    }
    // The triangle touching the circle an eighth turn round, its side along the tangent
    var corners: [3]Vec2 = undefined;
    if (touched) {
        const at = turn + 0.25 * PI;
        const u: Vec2 = .{ @cos(at), @sin(at) };
        const t: Vec2 = .{ -u[1], u[0] };
        const touch = vec.add2(JN_CENTRE, vec.scale2(u, JN_RADIUS));
        const local = [3]Vec2{ vec.add2(touch, vec.scale2(t, -SEAM_SIDE)), vec.add2(JN_CENTRE, vec.scale2(u, SEAM_APEX * JN_RADIUS)), vec.add2(touch, vec.scale2(t, SEAM_SIDE)) };
        _ = try o.addInput();
        for (local, &corners) |p, *c| c.* = .{ (if (mirrored) -p[0] else p[0]) + shift[0], p[1] + shift[1] };
        for (0..3) |i| {
            const a = corners[if (mirrored) 2 - i else i];
            const b = corners[if (mirrored) (4 - i) % 3 else (i + 1) % 3];
            try o.addEdge(.{ .a = a, .b = b });
        }
    }
    try o.run();
    try expectPlanar(&o);
    // One circle: two vertices of its own, or one beside the touch
    try testing.expectEqual(@as(usize, if (touched) 6 else 2), o.edges.items.len);
    try testing.expectEqual(@as(usize, if (touched) 5 else 2), try usedVertices(&o));
    try testing.expectEqual(@as(usize, if (touched) 2 else 1), o.faces.items.len);
    // Every face labelled by the circles' own count, and the triangle's inside it
    for (o.faces.items, 0..) |f, fi| {
        const p = probeOf(&o, f);
        for (0..o.inputs) |k| {
            var want: i32 = 0;
            for (discs) |d| {
                if (d.input == k and vec.distance2(p, d.c) < d.r) want += if (d.ccw) 1 else -1;
            }
            if (touched and k == o.inputs - 1 and insideTriangle(p, corners)) want = 1;
            errdefer std.debug.print("face {d} at ({d}, {d}): input {d}\n", .{ fi, p[0], p[1], k });
            try testing.expectEqual(want, o.windingOf(@intCast(fi), @intCast(k)));
        }
    }
}

/// Whether `p` is strictly inside the triangle `t`, either way round.
fn insideTriangle(p: Vec2, t: [3]Vec2) bool {
    var sides: [3]f64 = undefined;
    for (0..3) |i| sides[i] = vec.cross2(vec.sub2(t[(i + 1) % 3], t[i]), vec.sub2(p, t[i]));
    return (sides[0] > 0 and sides[1] > 0 and sides[2] > 0) or (sides[0] < 0 and sides[1] < 0 and sides[2] < 0);
}

test "overlay: a circle in halves or quarters given by two inputs, one with a triangle's corner at its west point, in either order, turned by twelfths of a half turn and mirrored, is one map with the same vertices however given (the K6 case)" {
    talloc.begin();
    defer talloc.end();
    // The circle has one plain vertex, the triangle's corner, and keeps one of its seams
    // besides: chosen per input's run beside it, opposite its own vertex, which a
    // reordering of the inputs moved (the reordered-inputs oracle, `ReorderedVertexMoved`);
    // now the circle's, opposite the plain vertex (`mergeSmooth`)
    for ([_]usize{ 2, 4 }) |first| for ([_]usize{ 2, 4 }) |second| for ([_]bool{ false, true }) |swapped| for (0..SEAM_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("splits {d} and {d}, swapped {}, turned {d} twelfths, mirrored {}\n", .{ first, second, swapped, turn, mirrored });
        const angle = @as(f64, @floatFromInt(turn)) * PI / 12;
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (0..2) |n| {
            const k = if (swapped) 1 - n else n;
            _ = try o.addInput();
            const parts = if (k == 0) first else second;
            for (0..parts) |i| {
                const a = seamPoint(angle + 2 * PI * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(parts)), mirrored, .{ 0, 0 });
                const b = seamPoint(angle + 2 * PI * @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(parts)), mirrored, .{ 0, 0 });
                const c: Vec2 = .{ if (mirrored) -JN_CENTRE[0] else JN_CENTRE[0], JN_CENTRE[1] };
                try o.addEdge(.{ .a = a, .b = b, .arc = .{ .c = c, .r = JN_RADIUS, .ccw = !mirrored } });
            }
            if (k != 1) continue;
            // The triangle out from the west point, a corner at it
            const west = seamPoint(angle + PI, mirrored, .{ 0, 0 });
            const out = vec.sub2(west, seamPoint(angle, mirrored, .{ 0, 0 }));
            const across: Vec2 = .{ -out[1], out[0] };
            const tri = [3]Vec2{ west, vec.add2(vec.add2(west, vec.scale2(out, 0.5)), vec.scale2(across, 0.25)), vec.add2(vec.add2(west, vec.scale2(out, 0.5)), vec.scale2(across, -0.25)) };
            for (0..3) |i| try o.addEdge(.{ .a = tri[i], .b = tri[(i + 1) % 3] });
        }
        try o.run();
        try expectPlanar(&o);
    };
}

/// A frame of the review's families: turned, mirrored in x first, then shifted.
const CopyFrame = struct { turn: f64, mirrored: bool, shift: Vec2 };

fn copyMove(p: Vec2, f: CopyFrame) Vec2 {
    const q: Vec2 = if (f.mirrored) .{ -p[0], p[1] } else p;
    return movedPoint(q, .{ @cos(f.turn), @sin(f.turn) }, f.shift);
}

/// Every frame of the review's families (`COPY_FRAMES`).
fn copyFrames(out: *[COPY_FRAMES]CopyFrame) void {
    var i: usize = 0;
    for (0..COPY_TURNS) |t| for ([_]bool{ false, true }) |m| for (COPY_SHIFTS) |shift| {
        out[i] = .{ .turn = @as(f64, @floatFromInt(t)) * PI / 12 + COPY_TURN_OFF, .mirrored = m, .shift = shift };
        i += 1;
    };
}

/// An arrangement of the review's families as it is given, its circles and polygons kept
/// to count each face's windings by (`expectWindings`).
const CopyShape = struct {
    o: *Overlay,
    frame: CopyFrame,
    circles: [8]Disc = undefined,
    nc: usize = 0,
    polys: [4][8]Vec2 = undefined,
    poly_len: [4]usize = .{ 0, 0, 0, 0 },
    poly_input: [4]u32 = undefined,
    np: usize = 0,

    /// A whole circle given in arcs between the angles `angles` (ascending, in the frame
    /// before the move), counter-clockwise or not.
    fn circleAt(s: *CopyShape, input: u32, c: Vec2, r: f64, angles: []const f64, ccw: bool) !void {
        const fc = copyMove(c, s.frame);
        const runs = ccw != s.frame.mirrored;
        s.circles[s.nc] = .{ .input = input, .c = fc, .r = r, .ccw = runs };
        s.nc += 1;
        for (angles, 0..) |a0, i| {
            const a1 = angles[(i + 1) % angles.len];
            const p = copyMove(.{ c[0] + r * @cos(a0), c[1] + r * @sin(a0) }, s.frame);
            const q = copyMove(.{ c[0] + r * @cos(a1), c[1] + r * @sin(a1) }, s.frame);
            const arc: overlay.Arc = .{ .c = fc, .r = r, .ccw = runs };
            try s.o.addEdge(if (ccw) .{ .a = p, .b = q, .arc = arc } else .{ .a = q, .b = p, .arc = arc });
        }
    }

    fn poly(s: *CopyShape, input: u32, pts: []const Vec2) !void {
        for (pts, 0..) |p, i| s.polys[s.np][i] = copyMove(p, s.frame);
        s.poly_len[s.np] = pts.len;
        s.poly_input[s.np] = input;
        const fp = s.polys[s.np][0..pts.len];
        for (fp, 0..) |p, i| try s.o.addEdge(.{ .a = p, .b = fp[(i + 1) % fp.len] });
        s.np += 1;
    }

    fn polyWinding(pts: []const Vec2, p: Vec2) i32 {
        var w: i32 = 0;
        for (pts, 0..) |a, i| {
            const b = pts[(i + 1) % pts.len];
            const cr = vec.cross2(vec.sub2(b, a), vec.sub2(p, a));
            if (a[1] <= p[1]) {
                if (b[1] > p[1] and cr > 0) w += 1;
            } else if (b[1] <= p[1] and cr < 0) w -= 1;
        }
        return w;
    }

    /// Every face's windings against the shape's own count at a point inside it.
    fn expectWindings(s: *const CopyShape) !void {
        const o = s.o;
        for (o.faces.items, 0..) |f, fi| {
            const p = probeOf(o, f);
            for (0..o.inputs) |k| {
                var want: i32 = 0;
                for (s.circles[0..s.nc]) |d| {
                    if (d.input == k and vec.distance2(p, d.c) < d.r) want += if (d.ccw) 1 else -1;
                }
                for (0..s.np) |j| {
                    if (s.poly_input[j] == k) want += polyWinding(s.polys[j][0..s.poly_len[j]], p);
                }
                errdefer std.debug.print("face {d} at ({d}, {d}): input {d}\n", .{ fi, p[0], p[1], k });
                try testing.expectEqual(want, o.windingOf(@intCast(fi), @intCast(k)));
            }
        }
    }
};

const CopyCounts = struct { v: usize, e: usize, f: usize };

fn copyCounts(o: *Overlay) !CopyCounts {
    return .{ .v = try usedVertices(o), .e = o.edges.items.len, .f = o.faces.items.len };
}

test "overlay: one circle given three times, by three inputs or one, in unequal arcs at seven seams or at shared ones, either way round, in every frame, is one circle (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    const sets = [_][3][]const f64{
        .{ &.{ 0.3, 3.0 }, &.{ 1.1, 4.4 }, &.{ 2.0, 3.7, 5.5 } },
        .{ &.{ 0.0, PI }, &.{ 0.5, 2.6, 4.2 }, &.{ 0.2, 1.0, 1.9, 3.3, 6.0 } },
        // Seams the copies share
        .{ &.{ 0.0, PI }, &.{ 0.0, PI / 2.0, PI, 1.5 * PI }, &.{ 0.0, 1.0, PI, 4.0, 5.0 } },
    };
    for (sets, 0..) |set, si| for ([_]bool{ false, true }) |one_input| for ([_][3]bool{ .{ true, true, true }, .{ true, false, true }, .{ false, true, false } }) |senses| for (frames) |fr| {
        errdefer std.debug.print("set {d} one input {} senses {any} frame {any}\n", .{ si, one_input, senses, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        for (set, senses, 0..) |angles, ccw, k| {
            if (k == 0 or !one_input) _ = try o.addInput();
            try s.circleAt(@intCast(o.inputs - 1), JN_CENTRE, JN_RADIUS, angles, ccw);
        }
        try o.run();
        try expectPlanar(&o);
        try s.expectWindings();
        try testing.expectEqual(CopyCounts{ .v = 2, .e = 2, .f = 1 }, try copyCounts(&o));
    };
}

test "overlay: a circle's seam exactly where a triangle's side crosses it, the triangle the circle's input's or another's, in every frame (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var first: ?CopyCounts = null;
    for ([_]bool{ false, true }) |same_input| for ([_]usize{ 2, 3, 4 }) |parts| for (frames) |fr| {
        errdefer std.debug.print("same input {} parts {d} frame {any}\n", .{ same_input, parts, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        _ = try o.addInput();
        var angles: [4]f64 = undefined;
        for (0..parts) |i| angles[i] = 2 * PI * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(parts));
        try s.circleAt(0, .{ 0, 0 }, 1, angles[0..parts], true);
        // A seam at (1, 0), a triangle's side through it at 45°
        if (!same_input) _ = try o.addInput();
        try s.poly(@intCast(o.inputs - 1), &.{ .{ 0.5, -0.5 }, .{ 1.6, -0.3 }, .{ 1.5, 0.5 } });
        try o.run();
        try expectPlanar(&o);
        try s.expectWindings();
        const c = try copyCounts(&o);
        if (first == null) first = c;
        if (!same_input) try testing.expectEqual(first.?, c);
    };
}

test "overlay: a circle shorter than the zone at a point of another circle's, of its input or another, decides nothing, in every frame (find jq's family)" {
    talloc.begin();
    defer talloc.end();
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    for ([_]f64{ 0, 2e-6, 4e-6 }) |tiny| for ([_]bool{ false, true }) |same_input| for ([_]f64{ 0, PI / 2.0, 0.7 }) |at| for (frames) |fr| {
        errdefer std.debug.print("tiny {d} same input {} at {d} frame {any}\n", .{ tiny, same_input, at, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        _ = try o.addInput();
        try s.circleAt(0, .{ 0, 0 }, 1, &.{ 0, PI }, true);
        if (!same_input) _ = try o.addInput();
        // The tiny circle centred at a point of the big one, given in halves
        const c: Vec2 = .{ @cos(at), @sin(at) };
        const fc = copyMove(c, fr);
        const e = copyMove(.{ c[0] + tiny, c[1] }, fr);
        const w = copyMove(.{ c[0] - tiny, c[1] }, fr);
        const arc: overlay.Arc = .{ .c = fc, .r = tiny, .ccw = !fr.mirrored };
        try o.addEdge(.{ .a = e, .b = w, .arc = arc });
        try o.addEdge(.{ .a = w, .b = e, .arc = arc });
        try o.run();
        try expectPlanar(&o);
        try s.expectWindings();
        try testing.expectEqual(CopyCounts{ .v = 2, .e = 2, .f = 1 }, try copyCounts(&o));
    };
}

test "overlay: two circles welded to one given the opposite ways, a square's side tangent at a seam, in every frame, either first (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var first: ?CopyCounts = null;
    for ([_]usize{ 2, 3, 4 }) |parts| for ([_]bool{ false, true }) |swap| for (frames) |fr| {
        errdefer std.debug.print("parts {d} swap {} frame {any}\n", .{ parts, swap, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        var angles: [4]f64 = undefined;
        for (0..parts) |i| angles[i] = 2 * PI * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(parts));
        for (0..2) |n| {
            const k = if (swap) 1 - n else n;
            _ = try o.addInput();
            if (k == 0) try s.circleAt(@intCast(n), .{ 0, 0 }, 1, &.{ 0, PI }, true) else try s.circleAt(@intCast(n), .{ 1e-15, -1e-15 }, 1, angles[0..parts], false);
        }
        _ = try o.addInput();
        // A square, its left side on x = 1, tangent at the seam (1, 0)
        try s.poly(2, &.{ .{ 1, -0.5 }, .{ 2, -0.5 }, .{ 2, 0.5 }, .{ 1, 0.5 } });
        try o.run();
        try expectPlanar(&o);
        try s.expectWindings();
        const c = try copyCounts(&o);
        if (first == null) first = c;
        try testing.expectEqual(first.?, c);
    };
}

test "overlay: a circle touched inside, the inner circle's seams a few zones to thousands either side of the touch, either way round, in every frame, is one map labelled by both (iw's mechanism, the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    // The inner circle's one vertex of its own is the touch; kept at its seam farthest from
    // the touch, the seam was still within the zone of the unit circle where every seam lay
    // near the touch, and the pieces about the touch misread (4 edges, no face). The vertex
    // it keeps stands opposite the touch (`Overlay.mergeSmooth`). The counts are compared
    // in place alone: far out the touch rounds to a crossing or not as the frame rounds,
    // its points `√(2rδ)` apart, past the zone, as the fuzzer's moved arrangements read it
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var first: ?CopyCounts = null;
    const touch: f64 = 2.0;
    const inner_radius: f64 = 0.5;
    // The inner circle's seams at the touch exactly (none zones: split there and opposite),
    // and the unit circle's too, or not (find jt: a circle touched inside exactly at the
    // other's seam, 45° turned and 3.6e6 out)
    for (NEAR_TOUCH_ZONES) |zones| for ([_]bool{ false, true }) |outer_at_touch| for ([_]bool{ true, false }) |ccw| for (frames) |fr| {
        errdefer std.debug.print("seams {d} zones from the touch, the unit circle's at it {}, ccw {}, frame {any}\n", .{ zones, outer_at_touch, ccw, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        _ = try o.addInput();
        try s.circleAt(0, .{ 0, 0 }, 1, if (outer_at_touch) &.{ touch - PI, touch } else &.{ 0, PI }, true);
        _ = try o.addInput();
        const c: Vec2 = .{ (1 - inner_radius) * @cos(touch), (1 - inner_radius) * @sin(touch) };
        const d = zones * tol.zone / inner_radius;
        try s.circleAt(1, c, inner_radius, if (zones == 0) &.{ touch - PI, touch } else &.{ touch - d, touch + d }, ccw);
        o.run() catch |err| switch (err) {
            // Far out, the touch is at the zone to rounding (D27)
            error.AtTolerance => if (fr.shift[0] != 0) continue else return err,
            else => return err,
        };
        try expectPlanar(&o);
        try s.expectWindings();
        if (fr.shift[0] != 0) continue;
        const counts = try copyCounts(&o);
        if (first == null) first = counts;
        try testing.expectEqual(first.?, counts);
    };
}

test "overlay: two circles crossing, each split near the crossing or at it, by two inputs cross at the crossing's own place, by one within the zone of it, as with their seams far (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    // Welded together and read plain, two inputs' seams of the two circles 0.45 zones
    // either side of the crossing were one vertex at their middle, and the crossing welded
    // onto it, 2.25e-6 off its place: an input's seams are no vertices
    // (`Overlay.joinArcs`). One input's ends of its two circles welded are its
    // boundary meeting itself, a vertex of its own the crossing within the zone welds onto
    // (find jw: a sheet's two circles touching at a vertex of the sheet, which far out
    // the touch alone read as two crossings)
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    const crossing: Vec2 = .{ 0.5, @sqrt(3.0) / 2.0 };
    for ([_]bool{ false, true }) |two_inputs| for (frames) |fr| {
        var reference: ?Vec2 = null;
        for ([_]?f64{null} ++ NEAR_CROSSING_ZONES) |near| {
            errdefer std.debug.print("seams {?d} zones from the crossing, two inputs {}, frame {any}\n", .{ near, two_inputs, fr });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            var s: CopyShape = .{ .o = &o, .frame = fr };
            const d = if (near) |zones| zones * tol.zone else FAR_FROM_CROSSING;
            _ = try o.addInput();
            try s.circleAt(0, .{ 0, 0 }, 1, &.{ PI / 3.0 + d, PI / 3.0 + d + PI }, true);
            if (two_inputs) _ = try o.addInput();
            try s.circleAt(@intCast(o.inputs - 1), .{ 1, 0 }, 1, &.{ 2.0 * PI / 3.0 - d, 2.0 * PI / 3.0 - d + PI }, true);
            try o.run();
            try expectPlanar(&o);
            try s.expectWindings();
            // The vertex nearest the crossing, at its bits as the seams far placed it
            const x = copyMove(crossing, fr);
            var best: ?Vec2 = null;
            for (o.edges.items) |e| for ([_]u32{ e.a, e.b }) |v| {
                const p = o.point(v);
                if (best == null or vec.distance2(p, x) < vec.distance2(best.?, x)) best = p;
            };
            if (reference) |r| {
                if (two_inputs) try testing.expectEqual(r, best.?) else try testing.expect(vec.distance2(r, best.?) <= tol.zone);
            } else reference = best.?;
        }
    };
}

test "overlay: one input round a circle k times in n arcs, alone or with a second input's halves, in every frame, labels it k times (laps, the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    const centre: Vec2 = .{ 1, 2 };
    const radius: f64 = 1.5;
    for ([_][2]usize{ .{ 2, 3 }, .{ 2, 5 }, .{ 3, 4 }, .{ 3, 7 }, .{ 2, 7 } }) |kn| for ([_]bool{ false, true }) |second| for ([_]bool{ true, false }) |ccw| for (frames) |fr| {
        const k = kn[0];
        const n = kn[1];
        errdefer std.debug.print("k {d} n {d} second {} ccw {} frame {any}\n", .{ k, n, second, ccw, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        _ = try o.addInput();
        const c = copyMove(centre, fr);
        const runs = ccw != fr.mirrored;
        for (0..n) |i| {
            const a0 = 0.3 + 2 * PI * @as(f64, @floatFromInt(k * i)) / @as(f64, @floatFromInt(n));
            const a1 = 0.3 + 2 * PI * @as(f64, @floatFromInt(k * (i + 1))) / @as(f64, @floatFromInt(n));
            const p = copyMove(.{ centre[0] + radius * @cos(a0), centre[1] + radius * @sin(a0) }, fr);
            const q = copyMove(.{ centre[0] + radius * @cos(a1), centre[1] + radius * @sin(a1) }, fr);
            const arc: overlay.Arc = .{ .c = c, .r = radius, .ccw = runs };
            try o.addEdge(if (ccw) .{ .a = p, .b = q, .arc = arc } else .{ .a = q, .b = p, .arc = arc });
        }
        var s: CopyShape = .{ .o = &o, .frame = fr };
        for (0..k) |_| {
            s.circles[s.nc] = .{ .input = 0, .c = c, .r = radius, .ccw = runs };
            s.nc += 1;
        }
        if (second) {
            _ = try o.addInput();
            try s.circleAt(1, centre, radius, &.{ 1.0, 1.0 + PI }, true);
        }
        try o.run();
        try expectPlanar(&o);
        try s.expectWindings();
        try testing.expectEqual(CopyCounts{ .v = 2, .e = 2, .f = 1 }, try copyCounts(&o));
    };
}

test "overlay: random circles given again and again in random arcs, by random inputs, with a touching triangle or one whose side crosses at a seam, is one map in a sample of frames (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(COPY_ROUND_SEED);
    const random = prng.random();
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    for (0..COPY_ROUNDS) |round| {
        var copies: [4][6]f64 = undefined;
        var parts: [4]usize = undefined;
        var input_of: [4]u32 = undefined;
        var sense: [4]bool = undefined;
        const ncopies = 1 + random.uintLessThan(usize, 4);
        const ninputs = 1 + random.uintLessThan(u32, 3);
        for (0..ncopies) |k| {
            parts[k] = 2 + random.uintLessThan(usize, 5);
            // On a grid of 24ths, so seams coincide often
            var used: [COPY_GRID]bool = @splat(false);
            var n: usize = 0;
            while (n < parts[k]) {
                const g = random.uintLessThan(usize, COPY_GRID);
                if (used[g]) continue;
                used[g] = true;
                n += 1;
            }
            n = 0;
            for (used, 0..) |u, g| if (u) {
                copies[k][n] = 2 * PI * @as(f64, @floatFromInt(g)) / COPY_GRID;
                n += 1;
            };
            input_of[k] = random.uintLessThan(u32, ninputs);
            sense[k] = random.boolean();
        }
        // None, a touching triangle, or one whose side crosses at a seam
        const extra = random.uintLessThan(u8, 3);
        const g_extra = 2 * PI * @as(f64, @floatFromInt(random.uintLessThan(usize, COPY_GRID))) / COPY_GRID;
        var reference: ?CopyCounts = null;
        for (frames, 0..) |fr, fi| {
            if (fi % 7 != round % 7) continue;
            errdefer std.debug.print("round {d} copies {d} parts {any} inputs {any} senses {any} extra {d} at {d} frame {any}\n", .{ round, ncopies, parts[0..ncopies], input_of[0..ncopies], sense[0..ncopies], extra, g_extra, fr });
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            var s: CopyShape = .{ .o = &o, .frame = fr };
            for (0..ninputs) |i| {
                _ = try o.addInput();
                for (0..ncopies) |k| if (input_of[k] == i) try s.circleAt(input_of[k], .{ 0, 0 }, 1, copies[k][0..parts[k]], sense[k]);
            }
            _ = try o.addInput();
            const u: Vec2 = .{ @cos(g_extra), @sin(g_extra) };
            const t: Vec2 = .{ -u[1], u[0] };
            switch (extra) {
                1 => try s.poly(ninputs, &.{ vec.add2(u, vec.scale2(t, -0.7)), vec.scale2(u, 2.5), vec.add2(u, vec.scale2(t, 0.7)) }),
                2 => try s.poly(ninputs, &.{ vec.sub2(u, vec.scale2(vec.add2(u, t), 0.4)), vec.add2(u, vec.scale2(vec.add2(u, t), 0.4)), vec.add2(vec.scale2(u, 1.6), vec.scale2(t, -0.6)) }),
                else => {},
            }
            o.run() catch |err| switch (err) {
                // Far out, a touch is at the zone to rounding (D27)
                error.AtTolerance => if (extra == 1 and fr.shift[0] != 0) continue else return err,
                else => return err,
            };
            try expectPlanar(&o);
            try s.expectWindings();
            const c = try copyCounts(&o);
            if (reference == null) reference = c;
            try testing.expectEqual(reference.?, c);
        }
    }
}

test "overlay: a circle touched outside by another given twice, a seam of either, of both or of none at the touch, the copies by one input or two or the first's, split in 2, 3 or 4, either way round, in place and in a sample of frames (finds jv, jw)" {
    talloc.begin();
    defer talloc.end();
    // jv, in place: the touch a seam of the first circle and of one copy of the second;
    // the copy's seam cut the other copy there in the pass it gave way to the first's seam
    // at the touch, and the other copy's pieces ended at it 2.2e-16 off the touch, a face
    // labelled 0 for 2 (a cut at a smooth vertex gone that pass moves to the vertex it
    // went to, `Overlay.yieldSmooth`). jw, far out: one input's two circles' ends at the
    // touch, welded circle by circle, read by the touch alone as two crossings 1.4e-5 apart
    // (one input's ends of two circles are its own vertex, a corner, `Overlay.joinArcs`)
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    const second: Vec2 = vec.add2(TOUCH_FIRST, vec.scale2(.{ @cos(TOUCH_ANGLE), @sin(TOUCH_ANGLE) }, TOUCH_FIRST_RADIUS + TOUCH_SECOND_RADIUS));
    for (0..3) |layout| for (0..8) |seams| for ([_]usize{ 2, 3, 4 }) |parts| for ([_]bool{ true, false }) |first_ccw| for ([_]bool{ true, false }) |second_ccw| for (0..frames.len / TOUCH_FRAME_STEP + 1) |fi| {
        const fr: CopyFrame = if (fi == 0) .{ .turn = 0, .mirrored = false, .shift = .{ 0, 0 } } else frames[(fi - 1) * TOUCH_FRAME_STEP];
        errdefer std.debug.print("layout {d} seams {b:0>3} parts {d} first ccw {} second ccw {} frame {any}\n", .{ layout, seams, parts, first_ccw, second_ccw, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        // The inputs of the first circle, the second's first copy and its second copy
        const inputs: [3]u32 = switch (layout) {
            0 => .{ 0, 0, 1 },
            1 => .{ 0, 1, 1 },
            else => .{ 0, 0, 0 },
        };
        // Each input's circles after it is opened, the edges going to the last opened
        for (0..inputs[2] + 1) |input| {
            _ = try o.addInput();
            for (inputs, 0..) |of, which| {
                if (of != input) continue;
                var angles: [4]f64 = undefined;
                if (which == 0) {
                    const start = if (seams & 1 != 0) TOUCH_ANGLE else TOUCH_ANGLE + TOUCH_SEAM_OFF;
                    for (0..4) |i| angles[i] = start + 2 * PI * @as(f64, @floatFromInt(i)) / 4;
                    try s.circleAt(@intCast(input), TOUCH_FIRST, TOUCH_FIRST_RADIUS, &angles, first_ccw);
                    continue;
                }
                const at_touch = seams & (@as(usize, 1) << @intCast(which)) != 0;
                const start = if (at_touch) TOUCH_ANGLE + PI else TOUCH_ANGLE + PI + TOUCH_SEAM_OFF * @as(f64, @floatFromInt(which));
                for (0..parts) |i| angles[i] = start + 2 * PI * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(parts));
                try s.circleAt(@intCast(input), second, TOUCH_SECOND_RADIUS, angles[0..parts], second_ccw);
            }
        }
        o.run() catch |err| switch (err) {
            // Far out, the touch is at the zone to rounding (D27)
            error.AtTolerance => if (fr.shift[0] != 0) continue else return err,
            else => return err,
        };
        try expectPlanar(&o);
        try s.expectWindings();
    };
}

/// How a whole-arc family's circle is given: its near-whole arc alone (the gap left open,
/// welded shut), or the short arc closing it given before or after it.
const WholeClosing = enum { open, short_first, short_last };
/// The whole-arc family's second input: none, a circle in halves crossing the first, or
/// that circle given as the first is (a near-whole arc and the same closing).
const WholeOther = enum { none, crossing, crossing_whole };

/// A circle of input `input` about `c` given as one arc of a whole turn less `gap` from
/// `start` (in the frame before the move), closed as `closing` says.
fn wholeArcCircle(s: *CopyShape, input: u32, c: Vec2, r: f64, start: f64, gap: f64, closing: WholeClosing, ccw: bool) !void {
    const added = s.o.added.items.len;
    try s.circleAt(input, c, r, if (closing == .short_first) &.{ start, start + gap } else &.{ start + gap, start + 2 * PI }, ccw);
    // Left open: the short arc taken back out
    if (closing == .open) _ = s.o.added.orderedRemove(added + 1);
}

test "overlay: a circle given as an arc of nearly a whole turn, open or closed by an arc shorter than the zone, is the whole circle, the short arc first or last, either way round, alone, crossed or crossing one given so, in every frame (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    // The two arcs' ends weld into one vertex, and each arc was dropped as nothing for
    // that: the circle gone, no edge. An arc whose ends weld is nothing or a whole circle
    // by how far it was given to turn (`Overlay.addRun`)
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    for (WHOLE_GAPS) |gap| for (WHOLE_STARTS) |start| for (std.enums.values(WholeClosing)) |closing| for ([_]bool{ true, false }) |ccw| for (std.enums.values(WholeOther)) |other| for (frames) |fr| {
        // Left open past the zone, the arc is no closed boundary
        if (closing == .open and gap > tol.zone) continue;
        errdefer std.debug.print("gap {d} at {d}, {t}, ccw {}, {t}, frame {any}\n", .{ gap, start, closing, ccw, other, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        _ = try o.addInput();
        try wholeArcCircle(&s, 0, .{ 0, 0 }, 1, start, gap, closing, ccw);
        if (other != .none) {
            _ = try o.addInput();
            if (other == .crossing) try s.circleAt(1, WHOLE_CROSSING, 1, &.{ 0, PI }, true);
            if (other == .crossing_whole) try wholeArcCircle(&s, 1, WHOLE_CROSSING, 1, start, gap, closing, ccw);
        }
        try o.run();
        try expectPlanar(&o);
        try s.expectWindings();
        const counts = try copyCounts(&o);
        if (other == .none) try testing.expectEqual(CopyCounts{ .v = 2, .e = 2, .f = 1 }, counts);
        if (other != .none) try testing.expectEqual(@as(usize, 3), counts.f);
    };
    // A circle so whose diameter is within the zone is nothing, a point; at the zone to
    // rounding it is refused (D27)
    for ([_]f64{ WHOLE_SPECK_RADIUS, WHOLE_AT_ZONE_RADIUS }) |zones| for (std.enums.values(WholeClosing)) |closing| for ([_]bool{ true, false }) |ccw| for (frames) |fr| {
        errdefer std.debug.print("radius {d} zones, {t}, ccw {}, frame {any}\n", .{ zones, closing, ccw, fr });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        var s: CopyShape = .{ .o = &o, .frame = fr };
        _ = try o.addInput();
        const r = zones * tol.zone;
        try wholeArcCircle(&s, 0, .{ 0.5, 0.25 }, r, WHOLE_STARTS[1], 0.01, closing, ccw);
        if (zones == WHOLE_AT_ZONE_RADIUS) {
            try testing.expectError(error.AtTolerance, o.run());
            continue;
        }
        try o.run();
        try expectPlanar(&o);
        try testing.expectEqual(@as(usize, 0), o.edges.items.len);
    };
}

/// The seam review's families (2026-12-15): a shape given in local coordinates by input,
/// each circle and triangle kept to count windings by, run in a frame (`CopyFrame`) and an
/// order of its inputs. Two runs of one shape, its seams near a feature and far from every
/// one (`SEAM_FAR`), must give one map, or both be refused.
const SeamShape = struct {
    edges: [6][32]overlay.InputEdge = undefined,
    counts: [6]usize = @splat(0),
    n: usize = 0,
    discs: [8]Disc = undefined,
    nd: usize = 0,
    tris: [2][3]Vec2 = undefined,
    tri_input: [2]u32 = undefined,
    tri_cw: [2]bool = @splat(false),
    nt: usize = 0,

    fn input(s: *SeamShape) u32 {
        s.n += 1;
        return @intCast(s.n - 1);
    }

    fn edge(s: *SeamShape, k: u32, e: overlay.InputEdge) void {
        s.edges[k][s.counts[k]] = e;
        s.counts[k] += 1;
    }

    /// A whole circle about `c` in arcs between `angles` (ascending), its ends at radius
    /// `ends` (the circle's own where it is `r`).
    fn circleEnds(s: *SeamShape, k: u32, c: Vec2, r: f64, angles: []const f64, ccw: bool, ends: f64) void {
        for (angles, 0..) |a0, i| {
            const a1 = angles[(i + 1) % angles.len];
            const p: Vec2 = .{ c[0] + ends * @cos(a0), c[1] + ends * @sin(a0) };
            const q: Vec2 = .{ c[0] + ends * @cos(a1), c[1] + ends * @sin(a1) };
            const arc: overlay.Arc = .{ .c = c, .r = r, .ccw = ccw };
            s.edge(k, if (ccw) .{ .a = p, .b = q, .arc = arc } else .{ .a = q, .b = p, .arc = arc });
        }
        s.discs[s.nd] = .{ .input = k, .c = c, .r = r, .ccw = ccw };
        s.nd += 1;
    }

    /// A whole circle in `parts` equal arcs from `start`.
    fn circle(s: *SeamShape, k: u32, c: Vec2, r: f64, start: f64, parts: usize, ccw: bool) void {
        var angles: [8]f64 = undefined;
        for (0..parts) |i| angles[i] = start + 2 * PI * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(parts));
        s.circleEnds(k, c, r, angles[0..parts], ccw, r);
    }

    /// A triangle, counter-clockwise.
    fn tri(s: *SeamShape, k: u32, t: [3]Vec2) void {
        s.triTurning(k, t, false);
    }

    /// A triangle, clockwise where `cw` (a hole, winding −1 inside).
    fn triTurning(s: *SeamShape, k: u32, t: [3]Vec2, cw: bool) void {
        const turn = vec.cross2(vec.sub2(t[1], t[0]), vec.sub2(t[2], t[0]));
        const ccw: [3]Vec2 = if (turn > 0) t else .{ t[0], t[2], t[1] };
        for (ccw, 0..) |p, i| {
            const q = ccw[(i + 1) % 3];
            s.edge(k, if (cw) .{ .a = q, .b = p } else .{ .a = p, .b = q });
        }
        s.tris[s.nt] = ccw;
        s.tri_input[s.nt] = k;
        s.tri_cw[s.nt] = cw;
        s.nt += 1;
    }

    /// The shape in frame `fr`, its inputs in `order`, run; null where refused, with the
    /// refusal.
    fn run(s: *const SeamShape, o: *Overlay, fr: CopyFrame, order: []const u32) !?anyerror {
        for (order) |k| {
            _ = try o.addInput();
            for (s.edges[k][0..s.counts[k]]) |e| {
                var m: overlay.InputEdge = .{ .a = copyMove(e.a, fr), .b = copyMove(e.b, fr) };
                if (e.arc) |arc| m.arc = .{ .c = copyMove(arc.c, fr), .r = arc.r, .ccw = arc.ccw != fr.mirrored };
                try o.addEdge(m);
            }
        }
        o.run() catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return @as(?anyerror, err);
        };
        return null;
    }

    /// Every face's windings against the shape's own count at a point just inside it
    /// (`SEAM_PROBE_INSET`, as near as a sliver's width), the faces whose point lies within
    /// `SEAM_PROBE_CLEAR` of a circle or a triangle's side left out (a sliver's point may
    /// not be in it).
    fn expectWindings(s: *const SeamShape, o: *const Overlay, fr: CopyFrame, order: []const u32) !void {
        for (o.faces.items, 0..) |f, fi| {
            const p = probeInset(o, f, SEAM_PROBE_INSET);
            var clear = true;
            for (s.discs[0..s.nd]) |d| {
                if (@abs(vec.distance2(p, copyMove(d.c, fr)) - d.r) < SEAM_PROBE_CLEAR) clear = false;
            }
            for (s.tris[0..s.nt]) |t| for (t, 0..) |a, i| {
                const pa = copyMove(a, fr);
                const pb = copyMove(t[(i + 1) % 3], fr);
                const along = vec.sub2(pb, pa);
                const at = std.math.clamp(vec.dot2(vec.sub2(p, pa), along) / vec.dot2(along, along), 0, 1);
                if (vec.distance2(p, vec.addScaled2(pa, along, at)) < SEAM_PROBE_CLEAR) clear = false;
            };
            if (!clear) continue;
            for (order, 0..) |k, slot| {
                var want: i32 = 0;
                for (s.discs[0..s.nd]) |d| {
                    if (d.input == k and vec.distance2(p, copyMove(d.c, fr)) < d.r) want += if (d.ccw) 1 else -1;
                }
                for (s.tris[0..s.nt], s.tri_input[0..s.nt], s.tri_cw[0..s.nt]) |t, ti, cw| {
                    if (ti != k) continue;
                    var moved: [3]Vec2 = undefined;
                    for (t, &moved) |q, *m| m.* = copyMove(q, fr);
                    if (CopyShape.polyWinding(&moved, p) != 0) want += if (cw) -1 else 1;
                }
                if (fr.mirrored) want = -want;
                errdefer std.debug.print("face {d} at ({d}, {d}): input {d}\n", .{ fi, p[0], p[1], k });
                try testing.expectEqual(want, o.windingOf(@intCast(fi), @intCast(slot)));
            }
        }
    }
};

/// What a run of a seam family gave: refused, or its counts.
const SeamOutcome = union(enum) { refused: anyerror, counts: CopyCounts };

/// Runs `s` and checks it: planar, the reordered-inputs oracle where `reorder`, the
/// windings by count.
fn seamRun(s: *const SeamShape, fr: CopyFrame, order: []const u32, reorder: bool) !SeamOutcome {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    if (try s.run(&o, fr, order)) |err| return .{ .refused = err };
    if (reorder) try expectPlanar(&o) else try expectPlanarMap(&o);
    try s.expectWindings(&o, fr, order);
    return .{ .counts = try copyCounts(&o) };
}

/// The order `0, 1, …` of `n` inputs, reversed where `reversed`.
fn seamOrder(buf: *[6]u32, n: usize, reversed: bool) []const u32 {
    for (0..n) |i| buf[i] = @intCast(if (reversed) n - 1 - i else i);
    return buf[0..n];
}

/// A half disc of the unit circle about the origin, from `angle` round to its opposite
/// and back along the diameter: an outline with arc corners at both.
fn halfDisc(s: *SeamShape, k: u32, angle: f64) void {
    const from: Vec2 = .{ @cos(angle), @sin(angle) };
    const to: Vec2 = .{ @cos(angle + PI), @sin(angle + PI) };
    s.edge(k, .{ .a = from, .b = to, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } });
    s.edge(k, .{ .a = to, .b = from });
}

test "overlay: an outline's arc corner stays where its input put it, whatever another input's seams of its circle near it, a chord of the zone from it to rounding or not, either way round, either order, in a sample of frames (the review of 2026-12-15, case A)" {
    talloc.begin();
    defer talloc.end();
    // Read vertex by vertex, every class plain where one was short: the corner's class
    // short, the other input's seam beside it was made plain, welded with the corner at
    // their middle, and the corner moved by half the seam's distance
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    const chord = 2 * std.math.asin(tol.zone / 2);
    var order_buf: [6]u32 = undefined;
    for ([_]f64{ 0, 0.3 * tol.zone, 0.6 * tol.zone, 0.9 * tol.zone, chord - 1e-15, chord, chord + 1e-15, 3 * tol.zone, -0.6 * tol.zone }) |delta| for ([_]bool{ true, false }) |ccw| for ([_]bool{ false, true }) |reversed| for (0..COPY_FRAMES / SEAM_FRAME_STEP) |f| {
        const fr = frames[f * SEAM_FRAME_STEP];
        errdefer std.debug.print("seam {e} from the corner, ccw {}, reversed {}, frame {any}\n", .{ delta, ccw, reversed, fr });
        var s: SeamShape = .{};
        halfDisc(&s, s.input(), SEAM_CORNER);
        s.circleEnds(s.input(), .{ 0, 0 }, 1, &.{ SEAM_CORNER + delta, SEAM_CORNER + delta + PI }, ccw, 1);
        const order = seamOrder(&order_buf, s.n, reversed);
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        if (try s.run(&o, fr, order)) |err| return err;
        try expectPlanar(&o);
        try testing.expectEqual(CopyCounts{ .v = 2, .e = 3, .f = 2 }, try copyCounts(&o));
        const corner = copyMove(.{ @cos(SEAM_CORNER), @sin(SEAM_CORNER) }, fr);
        var found = false;
        for (o.points.items) |q| found = found or (q[0] == corner[0] and q[1] == corner[1]);
        try testing.expect(found);
    };
}

/// The seam families' triangle with its corner at `x` and sides at ±45° from −x.
fn seamCorner(s: *SeamShape, k: u32, x: Vec2) void {
    const d1: Vec2 = .{ @cos(PI / 4.0), @sin(PI / 4.0) };
    const d2: Vec2 = .{ @cos(-PI / 4.0), @sin(-PI / 4.0) };
    s.tri(k, .{ x, vec.addScaled2(x, d2, 0.3), vec.addScaled2(x, d1, 0.3) });
}

test "overlay: a seam gives way only to a point on its circle: a corner or two lines' crossing 1.3 zones inside a circle given off it or by copies welded, the seams at it or far, in a sample of frames (the review of 2026-12-15, case B)" {
    talloc.begin();
    defer talloc.end();
    // Within the zone of the seam point alone, which lies off its circle by as much as half
    // the zone, the seam gave way to a corner 1.3 zones inside the circle, and the map
    // changed with where the seam was
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var order_buf: [6]u32 = undefined;
    const welded = 1 + 0.45 * tol.zone;
    for (0..3) |case| for ([_]bool{ false, true }) |reversed| for (0..COPY_FRAMES / SEAM_FRAME_STEP) |f| {
        const fr = frames[f * SEAM_FRAME_STEP];
        var outcomes: [2]SeamOutcome = undefined;
        for ([_]f64{ 0, SEAM_FAR }, &outcomes) |seam, *out| {
            errdefer std.debug.print("case B{d}, seam at {d}, reversed {}, frame {any}\n", .{ case + 1, seam, reversed, fr });
            var s: SeamShape = .{};
            switch (case) {
                0 => {
                    // The circle's ends given half the zone inside it
                    s.circleEnds(s.input(), .{ 0, 0 }, 1, &.{ seam, seam + PI }, true, 1 - 0.5 * tol.zone);
                    seamCorner(&s, s.input(), .{ 1 - 1.3 * tol.zone, 0 });
                },
                1 => {
                    // Copies of radius 1 and 1 + 0.9 zones, welded to 1 + 0.45
                    s.circle(s.input(), .{ 0, 0 }, 1, seam, 2, true);
                    s.circle(s.input(), .{ 0, 0 }, 1 + 0.9 * tol.zone, 1, 2, true);
                    seamCorner(&s, s.input(), .{ welded - 1.3 * tol.zone, 0 });
                },
                else => {
                    // Two triangles' sides crossing there
                    s.circle(s.input(), .{ 0, 0 }, 1, seam, 2, true);
                    s.circle(s.input(), .{ 0, 0 }, 1 + 0.9 * tol.zone, 1, 2, true);
                    const x: Vec2 = .{ welded - 1.3 * tol.zone, 0 };
                    const d1: Vec2 = .{ @cos(PI / 4.0), @sin(PI / 4.0) };
                    const d2: Vec2 = .{ @cos(-PI / 4.0), @sin(-PI / 4.0) };
                    s.tri(s.input(), .{ vec.addScaled2(x, d1, -0.2), vec.addScaled2(x, d1, 0.3), vec.addScaled2(x, .{ -1, 0 }, 0.3) });
                    s.tri(s.input(), .{ vec.addScaled2(x, d2, -0.2), vec.addScaled2(x, .{ -1, 0 }, 0.31), vec.addScaled2(x, d2, 0.3) });
                },
            }
            out.* = try seamRun(&s, fr, seamOrder(&order_buf, s.n, reversed), true);
        }
        errdefer std.debug.print("case B{d}, reversed {}, frame {any}: {any} against far {any}\n", .{ case + 1, reversed, fr, outcomes[0], outcomes[1] });
        try testing.expectEqual(outcomes[1], outcomes[0]);
    };
}

test "overlay: one input's or two inputs' two circles touching, their seams at the touch, near it or far, give one map, the touch where it is, in a sample of frames (the review of 2026-12-15, case C)" {
    talloc.begin();
    defer talloc.end();
    // One input's seams of two circles within the zone of each other were one plain vertex,
    // welded at their middle: the touch moved by half a seam's distance, and seams 1.4 and
    // 1.6 zones either side made a vertex of their own 1.02 zones from it
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var order_buf: [6]u32 = undefined;
    const touch_at: f64 = 0.7;
    const u: Vec2 = .{ @cos(touch_at), @sin(touch_at) };
    for (SEAM_NEAR_ZONES) |a_off| for (SEAM_NEAR_ZONES) |b_off| for ([_]bool{ true, false }) |one| for ([_]bool{ false, true }) |inside| for (0..COPY_FRAMES / (4 * SEAM_FRAME_STEP)) |f| {
        const fr = frames[(4 * f + @as(usize, @intFromBool(one)) + 2 * @as(usize, @intFromBool(inside))) * SEAM_FRAME_STEP % COPY_FRAMES];
        errdefer std.debug.print("A's seam {d} zones, B's {d}, one input {}, inside {}, frame {any}\n", .{ a_off, b_off, one, inside, fr });
        var s: SeamShape = .{};
        const a = s.input();
        s.circle(a, .{ 0, 0 }, 1, touch_at + a_off * tol.zone, 2, true);
        const b = if (one) a else s.input();
        const r = SEAM_TOUCH_RADIUS;
        const cb = vec.scale2(u, if (inside) 1 - r else 1 + r);
        s.circle(b, cb, r, (if (inside) touch_at else touch_at + PI) + b_off * tol.zone, 2, true);
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        const order = seamOrder(&order_buf, s.n, false);
        if (try s.run(&o, fr, order)) |err| return err;
        try expectPlanar(&o);
        try s.expectWindings(&o, fr, order);
        try testing.expectEqual(CopyCounts{ .v = 3, .e = 4, .f = 2 }, try copyCounts(&o));
        // The touch where the circles touch, not moved toward a seam
        const touch = copyMove(u, fr);
        var nearest: f64 = std.math.inf(f64);
        for (o.edges.items) |e| for ([2]u32{ e.a, e.b }) |v| {
            nearest = @min(nearest, vec.distance2(o.point(v), touch));
        };
        try testing.expect(nearest <= SEAM_TOUCH_SLACK);
    };
}

test "overlay: one circle given twice in halves, by one input or two, the copy's seams a chord of the zone on to rounding, nearer or twice as far, is never refused for the seams, in a sample of frames (the review of 2026-12-15, case D)" {
    talloc.begin();
    defer talloc.end();
    // Welded as a set, the seams at the zone of each other to rounding were refused
    // (D27), where seams far apart built: a refusal decided by seams alone
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var order_buf: [6]u32 = undefined;
    const chord = 2 * std.math.asin(tol.zone / 2);
    for ([_]f64{ chord, chord * (1 + 1e-7), chord * (1 - 1e-7), chord + 1e-15, chord - 1e-15, 2 * chord }) |delta| for ([_]bool{ false, true }) |one| for (0..COPY_FRAMES / SEAM_FRAME_STEP) |f| {
        const fr = frames[f * SEAM_FRAME_STEP];
        errdefer std.debug.print("seams {e} apart, one input {}, frame {any}\n", .{ delta, one, fr });
        var s: SeamShape = .{};
        const a = s.input();
        s.circle(a, .{ 0, 0 }, 1, 0.3, 2, true);
        s.circle(if (one) a else s.input(), .{ 0, 0 }, 1, 0.3 + delta, 2, true);
        const out = try seamRun(&s, fr, seamOrder(&order_buf, s.n, false), true);
        try testing.expectEqual(SeamOutcome{ .counts = .{ .v = 2, .e = 2, .f = 1 } }, out);
    };
}

test "overlay: two circles touching inside exactly, by two inputs or one, either way round, are one touch in every frame, never two crossings a rounding deep (the review of 2026-12-15, case E; find jw's mechanism)" {
    talloc.begin();
    defer talloc.end();
    // Turned 3.665 rad, mirrored and 3e5 out, the circles crossed by a rounding at two
    // points 1.24e-5 apart, where every other frame gave one touch
    var frames: [COPY_FRAMES + 1]CopyFrame = undefined;
    copyFrames(frames[0..COPY_FRAMES]);
    frames[COPY_FRAMES] = .{ .turn = 3.665191429188092, .mirrored = true, .shift = .{ 3e5, -2.1e5 } };
    var order_buf: [6]u32 = undefined;
    const touch_at: f64 = 0.7;
    const u: Vec2 = .{ @cos(touch_at), @sin(touch_at) };
    for ([_]bool{ false, true }) |one| for ([_]bool{ true, false }) |ccw| for (frames) |fr| {
        errdefer std.debug.print("one input {}, ccw {}, frame {any}\n", .{ one, ccw, fr });
        var s: SeamShape = .{};
        const a = s.input();
        s.circle(a, .{ 0, 0 }, 1, touch_at + 1.9, 2, ccw);
        s.circle(if (one) a else s.input(), vec.scale2(u, 1 - SEAM_TOUCH_RADIUS), SEAM_TOUCH_RADIUS, touch_at + 0.3, 2, ccw);
        const out = try seamRun(&s, fr, seamOrder(&order_buf, s.n, false), true);
        try testing.expectEqual(SeamOutcome{ .counts = .{ .v = 3, .e = 4, .f = 2 } }, out);
    };
}

/// One draw of the seam stress family: copies of the unit circle, each by a new input or
/// the first's, its seams at the touch or the other feature less or more an offset; a
/// circle touching it outside or inside, or none; a third feature: none, a triangle's side
/// through the touch or the feature, a small circle at the feature of 5 or 0.4 zones, or a
/// triangle's side tangent to the circle at the touch.
const SeamDraw = struct {
    copies: usize,
    new_input: [3]bool,
    at_touch: [3]bool,
    off: [3]f64,
    parts: [3]usize,
    ccw: [3]bool,
    touch: usize,
    b_off: f64,
    b_parts: usize,
    b_ccw: bool,
    third: usize,

    fn draw(random: std.Random) SeamDraw {
        var d: SeamDraw = undefined;
        d.copies = 1 + random.uintLessThan(usize, 3);
        for (0..3) |i| {
            d.new_input[i] = random.boolean();
            d.at_touch[i] = random.boolean();
            d.off[i] = seamOff(random);
            d.parts[i] = 2 + random.uintLessThan(usize, 6);
            d.ccw[i] = random.boolean();
        }
        d.touch = random.uintLessThan(usize, 3);
        d.b_off = seamOff(random);
        d.b_parts = 2 + random.uintLessThan(usize, 3);
        d.b_ccw = random.boolean();
        d.third = random.uintLessThan(usize, 6);
        return d;
    }

    fn seamOff(random: std.Random) f64 {
        const k = random.uintLessThan(usize, SEAM_OFF_ZONES.len + SEAM_OFF_ANGLES.len);
        return if (k < SEAM_OFF_ZONES.len) SEAM_OFF_ZONES[k] * tol.zone else SEAM_OFF_ANGLES[k - SEAM_OFF_ZONES.len];
    }

    /// The shape, its seams as drawn or every one far from every feature (`SEAM_FAR`).
    fn shape(d: SeamDraw, far: bool) SeamShape {
        var s: SeamShape = .{};
        var first: u32 = 0;
        for (0..d.copies) |i| {
            const k = if (i == 0 or d.new_input[i]) s.input() else first;
            if (i == 0) first = k;
            const start = if (far) SEAM_TOUCH_AT + SEAM_FAR + 0.1 * @as(f64, @floatFromInt(i)) else (if (d.at_touch[i]) SEAM_TOUCH_AT else SEAM_FEATURE_AT) + d.off[i];
            s.circle(k, .{ 0, 0 }, 1, start, if (far) 2 else d.parts[i], d.ccw[i]);
        }
        const u: Vec2 = .{ @cos(SEAM_TOUCH_AT), @sin(SEAM_TOUCH_AT) };
        if (d.touch != 0) {
            const r = SEAM_TOUCH_RADIUS;
            const at = if (d.touch == 1) SEAM_TOUCH_AT + PI else SEAM_TOUCH_AT;
            s.circle(s.input(), vec.scale2(u, if (d.touch == 1) 1 + r else 1 - r), r, at + (if (far) SEAM_FAR else d.b_off), if (far) 2 else d.b_parts, d.b_ccw);
        }
        switch (d.third) {
            0 => {},
            1, 2 => {
                const at = if (d.third == 1) SEAM_TOUCH_AT else SEAM_FEATURE_AT;
                const q: Vec2 = .{ @cos(at), @sin(at) };
                const along: Vec2 = .{ -q[1], q[0] };
                const dir = vec.add2(vec.scale2(along, @cos(PI / 3.0)), vec.scale2(q, @sin(PI / 3.0)));
                s.tri(s.input(), .{ vec.addScaled2(q, dir, -1.3), vec.addScaled2(q, dir, 1.3), vec.addScaled2(vec.addScaled2(q, dir, 0.2), vec.perp2(dir), 1.7) });
            },
            3, 4 => {
                const q: Vec2 = .{ @cos(SEAM_FEATURE_AT), @sin(SEAM_FEATURE_AT) };
                s.circle(s.input(), q, @as(f64, if (d.third == 3) 5 else 0.4) * tol.zone, SEAM_FEATURE_AT + 0.25, 2, true);
            },
            else => {
                const along: Vec2 = .{ -u[1], u[0] };
                s.tri(s.input(), .{ vec.addScaled2(u, along, -0.8), vec.addScaled2(u, along, 0.8), vec.addScaled2(u, u, 0.9) });
            },
        }
        return s;
    }
};

test "overlay: the seam stress family: copies of a circle, a circle touching it, a third feature, seams near the touch or the feature or far, in random frames and orders, give one map or are both refused (the review of 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    // Seams decide nothing: the same shape with every seam far from every feature is the
    // same map, or both are refused (149 of 16000 refused by seams alone and 46 maps
    // changed on d1b5e5d6)
    var frames: [COPY_FRAMES]CopyFrame = undefined;
    copyFrames(&frames);
    var prng = std.Random.DefaultPrng.init(SEAM_SEED);
    const random = prng.random();
    var order_buf: [6]u32 = undefined;
    for (0..SEAM_ROUNDS) |round| {
        const d = SeamDraw.draw(random);
        const fr = frames[random.uintLessThan(usize, COPY_FRAMES)];
        const near = d.shape(false);
        const far = d.shape(true);
        for (0..near.n) |i| order_buf[i] = @intCast(i);
        const order = order_buf[0..near.n];
        random.shuffle(u32, order);
        errdefer std.debug.print("round {d}: {any}, frame {any}, order {any}\n", .{ round, d, fr, order });
        const got = try seamRun(&near, fr, order, round % 4 == 0);
        const want = try seamRun(&far, fr, order, false);
        switch (want) {
            .refused => try testing.expect(got == .refused),
            .counts => try testing.expectEqual(want, got),
        }
    }
}

/// Every frame of the line-tangent family (`LT_FRAMES`): turned `k·π/12` or 1 rad,
/// mirrored or not, shifted.
fn ltFrames(out: *[LT_FRAMES]CopyFrame) void {
    var i: usize = 0;
    for (0..LT_TURNS + 1) |t| for ([_]bool{ false, true }) |m| for (LT_SHIFTS) |shift| {
        const turn = if (t == LT_TURNS) LT_ODD_TURN else @as(f64, @floatFromInt(t)) * PI / 12;
        out[i] = .{ .turn = turn, .mirrored = m, .shift = shift };
        i += 1;
    };
}

/// D27's band for the line-tangent shape in frame `fr`, at least (the shape's coordinates
/// are its shift and up to 1 more; the meeting's band is at most three times this).
fn ltBand(fr: CopyFrame) f64 {
    return canonical.roundingAt(@max(@abs(fr.shift[0]), @abs(fr.shift[1])) + 1);
}

/// The unit circle in two arcs, its seam at the tangent point or far from it, and a
/// triangle (clockwise where `cw`, by another input) whose side lies `off` outside the
/// circle (inside where negative) square to the tangent point's radius, its apex away from
/// the disc or into it.
fn ltShape(off: f64, into: bool, at_seam: bool, cw: bool) SeamShape {
    var s: SeamShape = .{};
    s.circle(s.input(), .{ 0, 0 }, 1, if (at_seam) LT_TOUCH_AT else LT_TOUCH_AT + LT_SEAM_FAR, 2, true);
    const u: Vec2 = .{ @cos(LT_TOUCH_AT), @sin(LT_TOUCH_AT) };
    const along = vec.perp2(u);
    const foot = vec.scale2(u, 1 + off);
    s.triTurning(s.input(), .{ vec.addScaled2(foot, along, -LT_SIDE), vec.addScaled2(foot, along, LT_SIDE), vec.addScaled2(foot, u, if (into) -LT_APEX else LT_APEX) }, cw);
    return s;
}

/// The vertices of a run of `s` within `LT_NEAR` of the tangent point, its counts, or its
/// refusal; checked planar (with the reordered oracle where `reorder`) and by windings.
fn ltRun(s: *const SeamShape, fr: CopyFrame, order: []const u32, reorder: bool) !struct { near: usize, counts: CopyCounts } {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    if (try s.run(&o, fr, order)) |err| return err;
    if (reorder) try expectPlanar(&o) else try expectPlanarMap(&o);
    try s.expectWindings(&o, fr, order);
    const at = copyMove(.{ @cos(LT_TOUCH_AT), @sin(LT_TOUCH_AT) }, fr);
    var used = try talloc.allocator().alloc(bool, o.points.items.len);
    defer talloc.allocator().free(used);
    @memset(used, false);
    for (o.edges.items) |e| {
        used[e.a] = true;
        used[e.b] = true;
    }
    var near: usize = 0;
    for (used, 0..) |u, v| near += @intFromBool(u and vec.distance2(o.point(@intCast(v)), at) <= LT_NEAR);
    return .{ .near = near, .counts = try copyCounts(&o) };
}

test "overlay: a line tangent to a circle, crossing it by a rounding or missing it within the zone, is one touch in every frame, either order, either way round, the circle's seam there or far; crossing it by more is two crossings where they are the zone apart (Leo 2026-12-15)" {
    talloc.begin();
    defer talloc.end();
    // Touch or crossing is one decision for a circle and a curve (`arcArc`, `lineArc`):
    // the line's crossings a rounding deep were two crossings 1.08e-5 apart 3e5 out where
    // a gap as small was one touch
    var frames: [LT_FRAMES]CopyFrame = undefined;
    ltFrames(&frames);
    var order_buf: [6]u32 = undefined;
    var run: usize = 0;
    for ([_]bool{ false, true }) |into| for ([_]bool{ false, true }) |at_seam| for ([_]bool{ false, true }) |cw| {
        var want: ?CopyCounts = null;
        for (LT_TOUCHES) |place| for ([_]bool{ false, true }) |reversed| for (frames) |fr| {
            const off = place.bands * ltBand(fr) + place.zones * tol.zone;
            errdefer std.debug.print("off {e} (bands {d}, zones {d}), into {}, at seam {}, cw {}, reversed {}, frame {any}\n", .{ off, place.bands, place.zones, into, at_seam, cw, reversed, fr });
            const s = ltShape(off, into, at_seam, cw);
            const got = try ltRun(&s, fr, seamOrder(&order_buf, s.n, reversed), run % LT_REORDER_STEP == 0);
            run += 1;
            try testing.expectEqual(@as(usize, 1), got.near);
            if (want) |w| try testing.expectEqual(w, got.counts) else want = got.counts;
        };
        // Four bands deep: two crossings, welded to one only where within the zone
        for ([_]bool{ false, true }) |reversed| for (frames) |fr| {
            const depth = -LT_PAST_BAND * ltBand(fr);
            errdefer std.debug.print("past the band: {e} deep, into {}, at seam {}, cw {}, reversed {}, frame {any}\n", .{ depth, into, at_seam, cw, reversed, fr });
            const s = ltShape(-depth, into, at_seam, cw);
            const got = try ltRun(&s, fr, seamOrder(&order_buf, s.n, reversed), run % LT_REORDER_STEP == 0);
            run += 1;
            const apart = 2 * @sqrt(2 * depth);
            try testing.expectEqual(@as(usize, if (apart > tol.zone) 2 else 1), got.near);
        };
    };
}

test "overlay: a whole circle's vertices are its easternmost and westernmost points, to the last bit" {
    // Its west taken across the centre from its east lay a bit off for one radius in nine (49 first),
    // and a seam a bit off flipped a corner exactly the zone from it to `at_tolerance`
    for (1..2000) |whole| {
        const r: f64 = @floatFromInt(whole);
        errdefer std.debug.print("radius {d}\n", .{r});
        const arc: overlay.Arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true };
        var o = Overlay.init(testing.allocator, tol);
        defer o.deinit();
        _ = try o.addInput();
        // Split north and south, so that neither is an end given
        try o.addEdge(.{ .a = .{ 0, r }, .b = .{ 0, -r }, .arc = arc });
        try o.addEdge(.{ .a = .{ 0, -r }, .b = .{ 0, r }, .arc = arc });
        try o.run();
        for (o.points.items) |p| if (p[1] == 0) try testing.expectEqual(r, @abs(p[0]));
        for ([_]f64{ -r, r }) |x| {
            var found = false;
            for (o.points.items) |p| found = found or (p[0] == x and p[1] == 0);
            try testing.expect(found);
        }
    }
}
