//! The tests of D27's refusals, site by site (the mutation sweep of 2026-12-07, class R): a
//! decision of the paves within rounding of its limit is refused `at_tolerance`, because a
//! placement rounds it either way. Each case puts one measure at its limit to rounding, as
//! the edge matrix's `1` does, and runs it through `test_moves`' moves (in place, turned,
//! mirrored, far out at 3e5) either way round: read without the band, the measure falls
//! within its limit in some frames and past it in others, and the solid is made in one and
//! refused or made otherwise in another; with the band it is refused alike in every frame.
//! Read as the same or as apart at the band, every frame would be made alike, so the test
//! asks for the refusal itself: that is the decision D27 makes there.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const transform = @import("../construct/transform.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const test_moves = @import("../test_moves.zig");
const hull_mod = @import("../construct/hull.zig");
const test_helpers = @import("../test_helpers.zig");
const matrix = @import("matrix_test.zig");
const section = @import("section.zig");
const primitives = @import("../construct/primitives.zig");
const check = @import("../topology/check.zig");
const sweep = @import("../construct/sweep.zig");
const canonical = @import("../geometry/canonical.zig");
const Vec3 = vec.Vec3;
const Affine = @import("../math/mat.zig").Affine;
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
/// The frames every family here runs its case in: the test moves and the scale moves
/// (`test_moves.WITH_SCALES`), a built solid's tolerance scaled with the move
/// (`Move.tolerance`), a moved one's by `transform`.
const FRAMES = test_moves.WITH_SCALES;
const OPS = [_]pipeline.Op{ .@"union", .intersection, .difference };
/// A measure's limit to rounding, nudged by less than a rounding of the models in place
/// (D27's band at their size, 64 ulps of 2 to 4: 2.8e-14 to 5.7e-14) either way: within
/// the band in every frame, while read exactly each nudge falls on its own side in place,
/// and far out (3e5, a rounding of 6e-11) the rounding decides the side.
const NUDGES = [_]f64{ -5e-15, 0, 5e-15 };

/// The box and the tetrahedron of the test of a vertex inside a face by its distance from
/// the face's boundary and on the boundary by its foot (`pave.Filler.featureSize`): the
/// tetrahedron's apex half a tolerance (`WITHIN_LIFT`) over the box's top, its foot the
/// tolerance from the top's edge x = 2, so the apex is 1.12 tolerances from the edge.
const WITHIN_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 2, 2, 1 } };
const WITHIN_LIFT: f64 = 0.5;
const WITHIN_BASE = [3]Vec3{ .{ 1.5, 0.5, 2 }, .{ 1.5, 1.5, 2 }, .{ 2.5, 1, 2 } };

/// The box and the tetrahedron of the test of a vertex the tolerance over a face
/// (`pave.Filler.onPlane`): the apex over the middle of the box's top, the base above it.
const ON_PLANE_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 2, 2, 1 } };
const ON_PLANE_APEX: Vec3 = .{ 1, 1, 1 };
const ON_PLANE_BASE = [3]Vec3{ .{ 0.5, 0.5, 2 }, .{ 1.5, 0.5, 2 }, .{ 1, 1.5, 2 } };

/// The tetrahedra of the test of two vertices the tolerance apart (`pave.Filler.firstMerged`):
/// two sharp apexes pointing at each other across the direction `MERGED_ACROSS`, each
/// clear of the other's faces (its foot on their planes past the apex), so only the
/// vertices' distance decides.
const MERGED_BASE = [3]Vec3{ .{ -1, -0.3, -0.3 }, .{ -1, 0.3, -0.3 }, .{ -1, 0, 0.3 } };
const MERGED_ACROSS: Vec3 = .{ 0.6, 0.8, 0 };

/// The tetrahedra of the test of a vertex at the bound of an edge's end's strip
/// (`pave.Filler.along`, degeneracy's "a vertex on an edge at its end's strip to rounding"
/// at either end): an edge on the z axis from 0 to 1, its faces tilted so the other's apex,
/// `STRIP_OFF` from the edge and the tolerance along it from an end, is clear of them, and
/// the other's base away from that end.
const STRIP_EDGE = [4]Vec3{ .{ 0, 0, 1 }, .{ 0, 0, 0 }, .{ 1, 0, 0.5 }, .{ 0, 1, 0.5 } };
const STRIP_OFF: f64 = -1.5e-5;

/// The plate and the tetrahedron of the test of an edge too short to split
/// (`pave.Filler.along`'s `short`): a plate four tolerances thick, its upright edges the
/// two end strips and twice the tolerance between them long, the tetrahedron's apex on
/// one's middle.
const SHORT_PLATE = [2]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 0 } };
const SHORT_BASE = [3]Vec3{ .{ 2, 1.5, -1 }, .{ 1.5, 2, -1 }, .{ 2, 2, 1 } };

/// The box and the prism of the test of a warning at the tolerance (`pave.Filler.nearlyCoplanar`):
/// the prism a square turned 45° about z (`COPLANAR_SQUARE`, its sides parallel to none of
/// the box's), from `COPLANAR_BOTTOM` up to the tolerance over the box's top, its corner
/// 50 tolerances from the box's side: within reach of the warning's pairs (100 tolerances),
/// and of no other decision.
const COPLANAR_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 1 } };
const COPLANAR_SQUARE = [4][2]f64{ .{ 1.001, 0.5 }, .{ 1.401, 0.1 }, .{ 1.801, 0.5 }, .{ 1.401, 0.9 } };
const COPLANAR_BOTTOM: f64 = 0.5;

/// The finer box of the test of two faces hinged on gapped merged vertices (the edge
/// matrix's "face along a gapped solid"): its bottom the tolerance under the gapped box's
/// top, turned about x through its front edge (`RUN_PIVOT`), which crosses the gapped top's
/// front edge. `RUN_TURN`: the turn of the boxes of the family of a gapped edge's line on a
/// plane (`LINE_BOX`).
const RUN_BOX = [2]Vec3{ .{ 0.5, -0.5, 0 }, .{ 1.5, 1, 1 } };
/// The gapped box's top (`matrix.gapped`).
const RUN_TOP: f64 = 1;
const RUN_PIVOT: Vec3 = .{ 1, 0, 0 };
const RUN_TURN: f64 = 1e-6;
/// The gapped box's zones (`matrix.gapped`: its top's front corners moved down by `RUN_MISSES`
/// of its zone and carrying that gap), the finer box at the first.
const RUN_ZONES = [_]f64{ 1e-5, 1e-4 };
const RUN_MISSES = [_]f64{ 0.5, 0.9 };
/// The wide box of the family of a gapped edge's line on a plane
/// (`incidence.Decider.lineOnPlane`): across the gapped box's whole top in x, so the run
/// along the top's front edge is that edge between its two gapped corners, its bottom
/// `LINE_BOTTOM` tolerances under the top's plane, turned `RUN_TURN` about x through its
/// front edge.
const LINE_BOX = [2]Vec3{ .{ -0.5, -0.5, 0 }, .{ 2.5, 1, 1 } };
const LINE_BOTTOM: f64 = 0.8;
/// How far, in tolerances, the family's line heights lie either side of each limit: far
/// past D27's band in every frame, and under the corners' gaps.
const LINE_STEP: f64 = 0.01;

/// The finer box turned farther, for the test of two faces hinged on merged vertices
/// (`pave.Filler.hingedWithin`): at the finer zone the planes lie the tolerance apart at a
/// gapped corner to rounding, while the front edge's line keeps clear of the run's limit.
const HINGE_TURN: f64 = 5e-5;

/// The operand of the test of two features of one operand twice the tolerance apart
/// (`pipeline.featureSize`): the union of two boxes side by side, `PAIR_GAP_TOLERANCES`
/// tolerances apart across x, one body of two solids; and a box apart from it, the other
/// operand.
const PAIR_FIRST = [2]Vec3{ .{ 0, 0, 0 }, .{ 1, 1, 1 } };
const PAIR_SECOND_SIZE: Vec3 = .{ 1, 1, 1 };
const PAIR_GAP_TOLERANCES: f64 = 2;
const PAIR_OTHER = [2]Vec3{ .{ 0, 2, 0 }, .{ 1, 3, 1 } };
/// The corners of the pair's two facing sides (`PAIR_FIRST`'s at x = 1, the second box's
/// at x = 1 and the gap), by their place across: each in turn given a gap of the zone in
/// the test of pairs at one distance with different limits.
const PAIR_FACING = [4][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } };

/// The operands of the test of a point within reach of two merged vertices that are apart
/// (`pave.Filler.oneOf`, the audit of 2026-12-06/07's W8): a unit box whose edge along x
/// at y = z = 0 is cut by a strip at 45°, its ends `CUT_WIDTHS` across (each under twice
/// the tolerance, so a point by the middle of an end is within the tolerance of both its
/// corners, and over the tolerance, so the corners are apart), and a tetrahedron outside
/// it whose apex lies `CUT_APEX_OFF` off the middle of the strip's end at x = 0, away
/// from the box, its base `CUT_BASE` past it.
const CUT_WIDTHS = [_]f64{ 3e-5, 3.4e-5, 3.8e-5 };
const CUT_APEX_OFF: f64 = 3e-6;
const CUT_BASE = [3]Vec3{ .{ -1, -0.5, -0.5 }, .{ -1, 0.8, -0.3 }, .{ -1, -0.3, 0.8 } };
/// The cut box's corners (`cutBox`, the strip's four first, its width `d` along y and z)
/// and its triangles, each counter-clockwise seen from outside.
const CUT_TRIANGLES = [_][3]u32{ .{ 0, 2, 3 }, .{ 0, 3, 1 }, .{ 1, 5, 6 }, .{ 1, 6, 4 }, .{ 1, 4, 0 }, .{ 3, 2, 7 }, .{ 3, 7, 9 }, .{ 3, 9, 8 }, .{ 0, 4, 7 }, .{ 0, 7, 2 }, .{ 1, 3, 8 }, .{ 1, 8, 5 }, .{ 4, 6, 9 }, .{ 4, 9, 7 }, .{ 5, 8, 9 }, .{ 5, 9, 6 } };

/// The box of the test of a vertex the zone from a slicing plane (`section.Section.sideOf`),
/// sliced the zone under its top.
const SLICE_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 2, 2, 1 } };

/// The hull of the test of a section's outline left open by two faces each within the zone
/// across (`section.closedOutline`): a block 4 by 2 by 2 whose front comes to an upright
/// edge over (2, −2/3) from `KINK_APEX` up, and under it two faces narrowing to that edge's
/// foot from three corners of the base, the middle one `KINK_OUT` out of the line of the
/// other two (a corner of the hull, the faces two). At height z each face is
/// (`KINK_APEX` − z) / 2 across along that line, its trace off the line by `KINK_OUT` times
/// (`KINK_APEX` − z), a rise that lengthens the trace by 8e-15 at the zone across.
const KINK_OUT: f64 = 2e-5;
const KINK_APEX: f64 = 1;
const KINK = [_]Vec3{
    // The base, the front's three middle corners third to fifth
    .{ 0, 2, 0 },
    .{ 0, 0, 0 },
    .{ 1.5, -0.5, 0 },
    .{ 2, -0.5 - KINK_OUT, 0 },
    .{ 2.5, -0.5, 0 },
    .{ 4, 0, 0 },
    .{ 4, 2, 0 },
    // The upright edge's foot, and the top
    .{ 2, -2.0 / 3.0, KINK_APEX },
    .{ 0, 2, 2 },
    .{ 0, 0, 2 },
    .{ 2, -2.0 / 3.0, 2 },
    .{ 4, 0, 2 },
    .{ 4, 2, 2 },
};
/// How far under the zone across each thin face is sliced where its trace, rise and all,
/// is within the zone in every frame (dropped): the open ends twice that under the
/// intersection tolerance, 3e-14 to 5e-14, within D27's band at the section's size (64
/// ulps of 4: 5.7e-14). In place the traces' switch (`samePoint`) lies at 8e-15 to
/// 8.5e-15; these and `KINK_KEPT` keep at least 6e-15 clear of it on either side.
const KINK_UNDERS = [_]f64{ 1.5e-14, 2e-14, 2.5e-14 };
/// How far under the zone across each thin face is sliced where its trace is past the zone
/// by its rise in place (kept): the overlay's limit instead, the neighbours' curves the
/// zone apart. Far out the coordinates' rounding drops the traces whatever these are.
const KINK_KEPT = [_]f64{ 0, 2e-15 };
/// The section's overlay refusal of two curves the zone apart to rounding, as
/// `section.overlayError` labels it (a literal there): the overlay's band refusal, which
/// reports no measure.
const SECTION_OVERLAY_LABEL = "two curves of a section the zone apart to within rounding, touching or not,";

/// The box and the regular tetrahedron of the test of crossings as steep merged as a set
/// (`pave.Filler.ballsOf`): the apex `BALLS_LIFT` over the box's top, its base `BALLS_DEPTH`
/// under the apex and spread so the three edges cross the top the tolerance from one
/// another.
const BALLS_BOX = [2]Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 1 } };
const BALLS_APEX: Vec3 = .{ 2.1, 2.05, 1 };
const BALLS_LIFT: f64 = 3e-5;
const BALLS_DEPTH: f64 = 2;

/// The operands of the tests of an edge passing beside another's end (`pave.Filler.crossingOf`,
/// read to the segments' ends): `matrix.gapped`'s box with its corners at y = 0, z = 1
/// dropped and gapped `BESIDE_GAP` zones, so its upright edge at x = y = 0 has the gap at its
/// top and none at its bottom corner, the origin; and a wedge whose ridge runs along
/// `BESIDE_RIDGE`, square to that edge, through the point `d` from the corner along
/// `-BESIDE_AWAY` (out of the box, past its corner), lifted `lift` in z: the ridge's nearest
/// point on the upright edge's line at the corner, a hair before it or past it. Its faces
/// open `2·BESIDE_HALF_OPEN` away from the box (each the bisector's `BESIDE_HALF_OPEN` off,
/// so the corner is farther than the tolerance from their planes), `BESIDE_DEPTH` deep and
/// `BESIDE_HALF_LENGTH` along the ridge either way. At `BESIDE_DISTANCES`: within vertex–edge's
/// reach of the corner (the tolerance, 2e-5), past it and within the two edges' (the
/// tolerance and the upright edge's gap, 3e-5), and past both; `BESIDE_LIFTS` before the
/// end (up the edge) and past it, by roundings and by more.
const BESIDE_GAP: f64 = 1;
const BESIDE_AWAY: Vec3 = .{ std.math.sqrt1_2, std.math.sqrt1_2, 0 };
const BESIDE_RIDGE: Vec3 = .{ 1.0 / std.math.sqrt(3.0), -1.0 / std.math.sqrt(3.0), 1.0 / std.math.sqrt(3.0) };
const BESIDE_SIDE: Vec3 = .{ -1.0 / std.math.sqrt(6.0), 1.0 / std.math.sqrt(6.0), 2.0 / std.math.sqrt(6.0) };
const BESIDE_HALF_OPEN: f64 = 75.0 * std.math.pi / 180.0;
const BESIDE_DEPTH: f64 = 0.5;
const BESIDE_HALF_LENGTH: f64 = 1;
const BESIDE_AT: f64 = 2.25e-5;
/// Vertex–edge's reach of the corner (the tolerance) and the two edges' (and the upright
/// edge's gap).
const BESIDE_CORNER_REACH: f64 = 2e-5;
const BESIDE_EDGES_REACH: f64 = 3e-5;
const BESIDE_DISTANCES = [_]f64{ 1.75e-5, 2.25e-5, 2.75e-5, 3.25e-5 };
const BESIDE_LIFTS = [_]f64{ -2e-6, -1e-12, -1e-15, 0, 1e-15, 1e-12, 2e-6 };

/// The hull of the test of a corner the zone from its neighbours' line (`canonical.sameLine`,
/// the hull's `straightThrough`): a prism with a roof at 45° either side of its ridge along
/// x, and a point over the ridge's middle (the last, lifted by the test). Off the ridge
/// along z alone, the point is no extreme along x in any move, but in place the farthest
/// from the line of the two the hull starts from, so a corner of its first tetrahedron.
const ROOF = [_]Vec3{ .{ 0, -1, 0 }, .{ 2, -1, 0 }, .{ 2, 1, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 1 }, .{ 2, -1, 1 }, .{ 2, 1, 1 }, .{ 0, 1, 1 }, .{ 0, 0, 2 }, .{ 2, 0, 2 }, .{ 1, 0, 2 } };

/// The wedge of the test of a face crossing the slicing plane at the angular tolerance
/// (`planar_faces.parallelPlanes`, `section.Section.steepEnough`): a block `TILT_SPAN`
/// across x and 1 deep, its top through (0, y, `TILT_HEIGHT`) sloped along x, sliced there.
const TILT_SPAN: f64 = 1;
const TILT_HEIGHT: f64 = 1;
/// D27's band of an angle (`1 − cos`, of size 1: 64 ulps, 1.4e-14), nudged within it.
const ANGLE_NUDGES = [_]f64{ -5e-15, 0, 5e-15 };

/// The chain of the test of a coplanar group's plane pressing a face the tolerance from a
/// feature (`Provenance.brought`, `reachOf`; find gh, "a coplanar group's plane that takes
/// a face the tolerance from a feature to within rounding"): two plates at zone
/// `PRESS_PLATE_ZONE` joined, the second turned a quarter about z through `PRESS_MIDDLE`,
/// then a hull. The first plate's side and the hull's are one coplanar group whose plane,
/// the first plate's, takes the hull's side the tolerance less 2.4e-16 from the second
/// plate's side, where that plate's corner edge crosses the hull's side's edge.
const PRESS_PLATE_ZONE: f64 = 1e-4;
const PRESS_FIRST = [2]Vec3{ .{ 2, 2, 2 }, .{ 52, 102, 4 } };
const PRESS_FIRST_MOVE: Vec3 = .{ -1e-4, 1, 5e-5 };
const PRESS_SECOND = [2]Vec3{ .{ -98, 2, 1 }, .{ 2, 52, 4 } };
const PRESS_SECOND_MOVE: Vec3 = .{ 1e-4, -1e-4, -2e-2 };
const PRESS_MIDDLE: Vec3 = .{ 2, 2, 2 };
const PRESS_HULL = [_]Vec3{ .{ 3, 1, 0 }, .{ 2, 4, 1 }, .{ 3, 2, 2 }, .{ 2, 1, 4 }, .{ 2, 0, 2 }, .{ 4, 2, 4 } };
const PRESS_HULL_MOVE: Vec3 = .{ -2e-4, 2e-2, -1e-4 };
/// The second plate's shifts in x about the find's, within D27's band at the chain's size
/// (64 ulps of 64 to 128: 1.8e-12).
const PRESS_SHIFTS = [_]f64{ 0, 1e-14, -1e-14 };

/// The pyramid of the test of a plane holding a face's corner the zone off it
/// (`canonical.planeHolds`, the interner's, which shares one plane record between
/// coplanar faces): its base two triangles, the second's corner `RAISED` lifted off the
/// first's plane. A boolean's result takes its records from its operands (D28) and asks
/// the interner nothing; a construction asks it of every face.
const PYRAMID = [_]Vec3{ .{ 0, 0, 0 }, .{ 10, 0, 0 }, .{ 10, 10, 0 }, .{ 0, 10, 0 }, .{ 5, 5, 10 } };
const PYRAMID_TRIANGLES = [_][3]u32{ .{ 0, 3, 2 }, .{ 0, 2, 1 }, .{ 0, 1, 4 }, .{ 1, 2, 4 }, .{ 2, 3, 4 }, .{ 3, 0, 4 } };
const RAISED: usize = 1;

/// The most points and triangles a polyhedron of these tests has.
const POLYHEDRON_POINTS: usize = 8;
const POLYHEDRON_TRIANGLES: usize = 12;

/// The profile of the test of a revolve's caps the zone apart at its reach: a square off
/// the y axis, turned about it short of a half turn by the angle whose sine at the
/// profile's largest radius is the zone. Its caps, through the axis, are decided as a
/// set, each holding points of it at that radius (`sweep.capHolds`), which
/// `canonical.planeHolds` holds within the zone or not. Before find ky they held no
/// corners and `samePlane`'s key decided them alone, measured at the profile's first
/// vertex, radius 1.
const KEY_PROFILE = [_]vec.Vec2{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } };

/// The spike of the test of a plane set's link at the zone (`intern_set.planes`, which
/// links two faces when either's own plane holds every corner of the other): a cone from a
/// diamond in z = 0 to the first point, far along the x axis, the diamond's second
/// triangle turned up about the x axis so its corner `SPIKE_RAISED`, its origin, is the
/// zone off the first's plane. Built in the test of `canonical.samePlane`'s third
/// comparison, the origin's, which a face asked for one at a time measured at the key
/// point's size (64), not the corner's (2).
const SPIKE = [_]Vec3{ .{ 64, 0, 1 }, .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 1, -2, 0 }, .{ 1, 2, 0 } };
const SPIKE_TRIANGLES = [_][3]u32{ .{ 1, 2, 3 }, .{ 4, 2, 1 }, .{ 3, 2, 0 }, .{ 1, 3, 0 }, .{ 4, 1, 0 }, .{ 2, 4, 0 } };
const SPIKE_RAISED: usize = 4;

/// The profile, axis and turn of the test of two caps at the angular tolerance (once
/// `canonical.samePlane`'s first comparison alone): a right triangle with an edge on the y
/// axis, turned about it short of a half turn so its caps, through the axis, are the
/// angular tolerance from one plane, their reach 1 then lying 0.014 off each other's
/// plane. The key point, the profile's first corner, is on the axis.
const HALF_TURN_PROFILE = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } };
const HALF_TURN_AXIS: Vec3 = .{ 0, 1, 0 };

/// The cone of the tests of a line apart from another by one measure alone (the line set's,
/// `intern_set.lines`): a cone from a notched polygon in z = 0 to the first point. The
/// notch leaves two edges on the line y = 1, from x = 0 to 1 and from x = 3 to 4
/// (`NOTCH_FIRST`, `NOTCH_SECOND`), which each test moves off it.
const NOTCH = [_]Vec3{ .{ 0, 0, 2 }, .{ 0, 0, 0 }, .{ 4, 0, 0 }, .{ 4, 1, 0 }, .{ 3, 1, 0 }, .{ 2, 0.5, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 } };
const NOTCH_TRIANGLES = [_][3]u32{
    .{ 5, 7, 6 }, .{ 5, 1, 7 }, .{ 5, 2, 1 }, .{ 5, 3, 2 }, .{ 5, 4, 3 },
    .{ 1, 2, 0 }, .{ 2, 3, 0 }, .{ 3, 4, 0 }, .{ 4, 5, 0 }, .{ 5, 6, 0 },
    .{ 6, 7, 0 }, .{ 7, 1, 0 },
};
const NOTCH_FIRST: usize = 4;
const NOTCH_SECOND: usize = 3;
/// The apex over the line y = 1 at x = 3 (the angle's test), and its height.
const NOTCH_TILT_X: f64 = 3;
const NOTCH_HEIGHT: f64 = 2;
/// The angle's test: the far edge through (3, 1) at the slope of the angular tolerance,
/// each end `j` steps of `NOTCH_GRID` across the line and `m` along it from there (so
/// within 6.2e-6 of the kept line): the best ratios `j / m` with `m` under 2^23 whose
/// `1 − cos` is the tolerance less 4.6e-15, plus 1.3e-16, and plus 4.7e-15. The grid is a
/// coordinate's rounding far out (2^-34 at 3e5), so every move places the ends exactly
/// and the angle, of an edge under 1e-3 long, is the same in every frame to the band of
/// an angle.
const NOTCH_GRID: f64 = 0x1p-34;
const NOTCH_STEPS = [_][2]f64{ .{ 7439266, 105215 }, .{ 6038239, 85400 }, .{ 5104221, 72190 } };

/// The prism and the tetrahedron of the test of a face's own blocks ending at a pave apart in
/// its plane (`pave.Filler.sectionsApart`): the prism's top a quadrilateral with a corner of
/// 45° at the origin's top, its front edge along x and its other edge there along (1, 1),
/// its face under that edge leaning in by `APART_LEAN` of its height so a point over the
/// front edge is farther from its plane than from the edge in the top's plane. The
/// tetrahedron's apex `APART_LIFT` of the tolerance over the front edge, √2 tolerances
/// from the corner (the tolerance from the other edge in the top's plane), its base
/// `APART_BASE` above it, away from the corner.
const APART_TOP = [4]Vec3{ .{ 0, 0, 1 }, .{ 3, 0, 1 }, .{ 3, 2, 1 }, .{ 2, 2, 1 } };
const APART_LEAN: f64 = 0.25;
const APART_LIFT: f64 = 0.5;
const APART_BASE = [3]Vec3{ .{ 0.5, -0.4, 1 }, .{ 0.5, 0.4, 1 }, .{ 1, 0, 1 } };

/// The knife and the tetrahedron of the test of a block's stretch within reach of a knife
/// pair ending at the reach of where they meet (`pave.Filler.knifeBlocks`): a wedge
/// `KNIFE_OPEN` thick at its back x = 1, its top and bottom meeting at the knife edge on the
/// y axis from 0 to 1 at an angle within the angular tolerance, the knife edge's ends given
/// the gap `KNIFE_GAP` of the zone (so vertex–edge's limit, the tolerance and both gaps, is
/// past the block's reach). The tetrahedron's edge along y over the knife's top, the
/// tolerance from the knife edge along `KNIFE_TOWARD`, `KNIFE_SPAN` along it; its other
/// corners `KNIFE_FAR` from its first end, past the knife edge, whose edges cross over the
/// knife edge within the tolerance of it.
const KNIFE_OPEN: f64 = 0.01;
const KNIFE_GAP: f64 = 0.5;
const KNIFE_TOWARD: Vec3 = .{ 0.6, 0, 0.8 };
const KNIFE_SPAN = [2]f64{ 0.25, 0.75 };
const KNIFE_FAR = [2]Vec3{ .{ -1, 0.25, 0.2 }, .{ -1, 0.25, -1 } };
/// The wedge's corners, the knife edge's first, and its triangles wound outward.
const KNIFE_CORNERS = [_]Vec3{ .{ 0, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 0, KNIFE_OPEN / 2.0 }, .{ 1, 1, KNIFE_OPEN / 2.0 }, .{ 1, 0, -KNIFE_OPEN / 2.0 }, .{ 1, 1, -KNIFE_OPEN / 2.0 } };
const KNIFE_TRIANGLES = [_][3]u32{ .{ 0, 3, 1 }, .{ 0, 2, 3 }, .{ 0, 5, 4 }, .{ 0, 1, 5 }, .{ 2, 5, 3 }, .{ 2, 4, 5 }, .{ 0, 4, 2 }, .{ 1, 3, 5 } };

/// The prism and the tilted box of the test of a face's boundary within reach of a section
/// through a corner off the other face (`pave.Filler.alongBoundary`): a unit square
/// extruded up to z = 1, its front edge from u (0, 0) to w (1, 0) dented into the top at
/// `DENT_AT` along it (a reflex corner, the tolerance in from the chord u–w). The box's
/// bottom, its normal `DENT_TILT` from z toward −y, lies `DENT_UNDER` tolerances from u and
/// w (on it by their distance) and `DENT_UNDER` + sin(`DENT_TILT`) tolerances from the
/// dent (off it); the box spans `DENT_ACROSS` along x, `DENT_UP` along its bottom across
/// x and `DENT_DEPTH` deep, so its edges keep far from the prism.
const DENT_AT: f64 = 0.25;
const DENT_UNDER: f64 = 0.5;
const DENT_TILT: f64 = std.math.pi / 3.0;
const DENT_ACROSS = [2]f64{ -1, 2 };
const DENT_UP = [2]f64{ -1, 1 };
const DENT_DEPTH: f64 = 1;

/// The two tetrahedra of the test of a vertex the tolerance over a face of its own body
/// (`planar_faces.onPlaneOf`, the overlap rules' end of an edge on a face's plane): one
/// body of two solids, the first's top `NEAR_TOP`, the second's apex over its middle and its
/// base above, and their triangles wound outward.
const NEAR_TOP = [3]Vec3{ .{ 0, 0, 0 }, .{ 4, 0, 0 }, .{ 0, 4, 0 } };
const NEAR_BOTTOM: Vec3 = .{ 1, 1, -2 };
const NEAR_APEX: Vec3 = .{ 1, 1, 0 };
const NEAR_BASE = [3]Vec3{ .{ 0, 0, 2 }, .{ 2, 0, 2 }, .{ 0, 2, 2 } };
const NEAR_TRIANGLES = [_][3]u32{ .{ 0, 1, 2 }, .{ 0, 3, 1 }, .{ 0, 2, 3 }, .{ 1, 3, 2 }, .{ 4, 6, 5 }, .{ 4, 5, 7 }, .{ 4, 7, 6 }, .{ 5, 6, 7 } };
/// The two tetrahedra of the test of two points whose place along two faces' line hangs on
/// the angular tolerance (`planar_faces.Along.steepPair`, the overlap rules' `meet`): one
/// body of two solids. The first's top in z = 0 (`STEEP_FIRST`, its corner `STEEP_FIRST[1]`
/// the second's), its edge from `STEEP_FIRST[0]` along the x axis `STEEP_ACROSS` off it in y;
/// the second's front in y = 0 (`STEEP_SECOND`), its bottom edge on the x axis from
/// `STEEP_SECOND[0]` to the origin, lying on the first's top. The first's corner by the
/// origin stands `STEEP_ACROSS` across the faces' line from the origin and back along it
/// by the angular tolerance's sine of that; their triangles wound outward.
const STEEP_FIRST = [4]Vec3{ .{ -4, 0, 0 }, .{ 0, 0, 0 }, .{ -2, -3, 0 }, .{ -2, -1, -2 } };
const STEEP_SECOND = [4]Vec3{ .{ -3, 0, 0 }, .{ 0, 0, 0 }, .{ -1.5, 0, 2 }, .{ -1.5, -1, 1 } };
const STEEP_ACROSS: f64 = 1.5e-5;
const STEEP_TRIANGLES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 }, .{ 4, 6, 5 }, .{ 4, 5, 7 }, .{ 4, 7, 6 }, .{ 5, 6, 7 } };
/// The box and the block of the test of a run's far vertex the tolerance off the line of
/// its first edge (`simplify.lineHolds`): the block against the box's end x = 1, its far end
/// at x = 2 moved by `BENT_WAY` scaled to put its corners the tolerance off the box's long
/// edges' lines, `1/√2` of it off each of the box's faces. The box twice as long, so the
/// block's lines are twice the tolerance off the box's far corners.
const BENT_BOX = [2]Vec3{ .{ -1, 0, 0 }, .{ 1, 1, 1 } };
const BENT_END: f64 = 2;
const BENT_WAY: Vec3 = .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 };

/// The notched polygon of the finding below: two edges on y = 1, from x = 4 to 3 and from
/// x = 1 to 0, its corner (1, 1) the one lifted.
const NOTCH_POLYGON = [_]vec.Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 1 }, .{ 3, 1 }, .{ 2, 0.5 }, .{ 1, 1 }, .{ 0, 1 } };
const NOTCH_POLYGON_LIFTED: usize = 5;
/// The notched polygon with a second notch: three edges on y = 1, x 6 to 5, 4 to 3 and 1
/// to 0, its corner (1, 1) the one lifted; its notches' sides on four lines of their own.
const COMB_POLYGON = [_]vec.Vec2{ .{ 0, 0 }, .{ 6, 0 }, .{ 6, 1 }, .{ 5, 1 }, .{ 4.5, 0.5 }, .{ 4, 1 }, .{ 3, 1 }, .{ 2, 0.5 }, .{ 1, 1 }, .{ 0, 1 } };
const COMB_POLYGON_LIFTED: usize = 8;
/// The lifts of the family, in zones: within the zone (one line), past it (two), and the
/// zone itself nudged by `NUDGES` (at the tolerance).
const SHEET_LIFTS_WITHIN = [_]f64{ 0.3, 0.5, 0.9 };
const SHEET_LIFT_PAST: f64 = 1.2;
/// How far the sheets of the family above are extruded, along z (out of their plane in
/// every move, which keeps them in the xy plane but for a mirror in z).
const SHEET_RISE: Vec3 = .{ 0, 0, 1 };

/// Which band refusal of a section `expectKinkRefused` takes: the outline's alone, or either
/// it or the overlay's, the overlay's in place.
const KinkRefusal = enum { outline, either };

/// One operation of a case in one frame: made (with how many warnings of the code a test
/// watches), or refused with a code.
const Outcome = struct {
    code: ?diagnostics.Code,
    /// The refusal's label (a literal of the kernel's), which names the decision refused
    label: []const u8 = "",
    measured: f64 = 0,
    threshold: f64 = 0,
    warned: usize = 0,

    pub fn format(self: Outcome, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.code) |c| return w.print("refused {s}: {s} ({e} against {e})", .{ @tagName(c), self.label, self.measured, self.threshold });
        try w.print("made, warned {d}", .{self.warned});
    }
};

/// `a op b`, made or refused, counting the warnings `watched`.
fn outcomeOf(a: *const Body, b: *const Body, op: pipeline.Op, watched: ?diagnostics.Code) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var made = pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            const f = diag.first().?;
            return .{ .code = f.code, .label = f.label, .measured = f.measured, .threshold = f.threshold };
        },
    };
    made.deinit();
    return .{ .code = null, .warned = if (watched) |c| test_helpers.warned(&diag, c) else 0 };
}

/// `body` placed by move `m` of `FRAMES`.
fn placed(body: *const Body, m: usize) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &FRAMES[m].affine, .{}, &diag);
}

/// The kink hull `body` (`KINK`) sliced at `height` under every move of `FRAMES`: refused
/// `at_tolerance` in every frame by one of the two band refusals it can reach, the
/// outline's (`section.closedOutline`: threshold the frame's intersection tolerance, the
/// ends' distance within its band at the section's size, and far out past the band in
/// place, so the refusal there rests on the band growing with the size) or the overlay's
/// (`SECTION_OVERLAY_LABEL`, threshold 0). For `.outline` the outline's in every frame; for
/// `.either` the overlay's in place, and in an exact move (a mirror, a scale by a power of
/// two) the same one as its base, only a turned or moved frame taking either. Every
/// frame's outcome is printed before the test fails.
fn expectKinkRefused(body: *const Body, height: f64, want: KinkRefusal) !void {
    var outcomes: [FRAMES.len]Outcome = undefined;
    var outlines: [FRAMES.len]bool = undefined;
    var differing: usize = 0;
    // The band in place: the section's size, the points' and the plane's largest coordinate
    var in_place_scale = @abs(height);
    for (KINK) |p| in_place_scale = @max(in_place_scale, canonical.magnitude(&.{p}));
    const in_place_band = canonical.Comparison.distance(0, tol.xsect, in_place_scale).band;
    for (FRAMES, &outcomes, &outlines, 0..) |move, *got, *outline, m| {
        var moved = try placed(body, m);
        defer moved.deinit();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const z = move.affine.point(.{ 0, 0, height })[2];
        got.* = if (section.slice(talloc.allocator(), &moved, z, .{}, &diag)) |made| blk: {
            var sheet = made;
            sheet.deinit();
            break :blk .{ .code = null };
        } else |err| switch (err) {
            error.OutOfMemory => return err,
            else => .{ .code = diag.first().?.code, .label = diag.first().?.label, .measured = diag.first().?.measured, .threshold = diag.first().?.threshold },
        };
        // The section's size: the moved points' and the plane's largest coordinate
        var scale = @abs(z);
        for (KINK) |p| scale = @max(scale, canonical.magnitude(&.{move.affine.point(p)}));
        const xsect = move.tolerance(tol).xsect;
        const off = @abs(got.measured - xsect);
        const far = move.base == test_moves.FAR_BASE;
        outline.* = got.threshold == xsect and off <= canonical.Comparison.distance(0, xsect, scale).band and (!far or off > in_place_band);
        const overlay = got.threshold == 0 and std.mem.eql(u8, got.label, SECTION_OVERLAY_LABEL);
        const allowed = switch (want) {
            .outline => outline.*,
            .either => if (m == 0) overlay else if (move.exact() and move.base != m) outline.* == outlines[move.base] and (outline.* or overlay) else outline.* or overlay,
        };
        if (got.code != .at_tolerance or !allowed) differing += 1;
    }
    if (differing == 0) return;
    for (FRAMES, outcomes) |move, got| std.debug.print("{s}: {f}\n", .{ move.name, got });
    return error.TestExpectedAtTolerance;
}

/// Each of `ops` of `a` and `b`, and of `b` and `a`, under every move of `FRAMES`:
/// refused `at_tolerance` in every frame. Every frame's outcome is printed before the test
/// fails, so a band read otherwise shows the frames it is made in.
fn expectAtToleranceEverywhere(a: *const Body, b: *const Body, ops: []const pipeline.Op) !void {
    return expectRefusedEverywhere(a, b, ops, .at_tolerance);
}

/// Each of `ops` of `a` and `b`, and of `b` and `a`, under every move of `FRAMES`:
/// refused with `code` in every frame. Every frame's outcome is printed before the test
/// fails.
fn expectRefusedEverywhere(a: *const Body, b: *const Body, ops: []const pipeline.Op, code: diagnostics.Code) !void {
    var outcomes: [OPS.len][FRAMES.len][2]Outcome = undefined;
    var differing: usize = 0;
    for (ops, 0..) |op, i| for (0..FRAMES.len) |m| {
        var ma = try placed(a, m);
        defer ma.deinit();
        var mb = try placed(b, m);
        defer mb.deinit();
        for ([2]bool{ false, true }, 0..) |swapped, s| {
            const got = if (swapped) try outcomeOf(&mb, &ma, op, null) else try outcomeOf(&ma, &mb, op, null);
            outcomes[i][m][s] = got;
            if (got.code != code) differing += 1;
        }
    };
    if (differing == 0) return;
    for (ops, 0..) |op, i| for (FRAMES, 0..) |move, m| for (0..2) |s| {
        std.debug.print("{s}, {s}{s}: {f}\n", .{ @tagName(op), move.name, if (s == 1) ", swapped" else "", outcomes[i][m][s] });
    };
    return if (code == .at_tolerance) error.TestExpectedAtTolerance else error.TestExpectedRefusal;
}

/// `body` sliced at `height` under every move of `FRAMES` (each keeps the planes
/// of constant z, so the plane moves with the body): refused `at_tolerance` in every frame.
/// Every frame's outcome is printed before the test fails.
fn expectSliceAtToleranceEverywhere(body: *const Body, height: f64) !void {
    var outcomes: [FRAMES.len]Outcome = undefined;
    var differing: usize = 0;
    for (FRAMES, &outcomes, 0..) |move, *got, m| {
        var moved = try placed(body, m);
        defer moved.deinit();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        got.* = if (section.slice(talloc.allocator(), &moved, move.affine.point(.{ 0, 0, height })[2], .{}, &diag)) |made| blk: {
            var sheet = made;
            sheet.deinit();
            break :blk .{ .code = null };
        } else |err| switch (err) {
            error.OutOfMemory => return err,
            else => .{ .code = diag.first().?.code, .measured = diag.first().?.measured, .threshold = diag.first().?.threshold },
        };
        if (got.code != .at_tolerance) differing += 1;
    }
    if (differing == 0) return;
    for (FRAMES, outcomes) |move, got| std.debug.print("{s}: {f}\n", .{ move.name, got });
    return error.TestExpectedAtTolerance;
}

/// Each of `ops` of `a` and `b`, and of `b` and `a`, under every move of `FRAMES`:
/// made with no warning `code`, in every frame. Every frame's outcome is printed before
/// the test fails.
fn expectMadeUnwarnedEverywhere(a: *const Body, b: *const Body, ops: []const pipeline.Op, code: diagnostics.Code) !void {
    var outcomes: [OPS.len][FRAMES.len][2]Outcome = undefined;
    var differing: usize = 0;
    for (ops, 0..) |op, i| for (0..FRAMES.len) |m| {
        var ma = try placed(a, m);
        defer ma.deinit();
        var mb = try placed(b, m);
        defer mb.deinit();
        for ([2]bool{ false, true }, 0..) |swapped, s| {
            const got = if (swapped) try outcomeOf(&mb, &ma, op, code) else try outcomeOf(&ma, &mb, op, code);
            outcomes[i][m][s] = got;
            if (got.code != null or got.warned != 0) differing += 1;
        }
    };
    if (differing == 0) return;
    for (ops, 0..) |op, i| for (FRAMES, 0..) |move, m| for (0..2) |s| {
        std.debug.print("{s}, {s}{s}: {f}\n", .{ @tagName(op), move.name, if (s == 1) ", swapped" else "", outcomes[i][m][s] });
    };
    return error.TestUnexpectedResult;
}

test "band: a vertex inside a face, its foot the reach from the face's boundary to rounding, is refused wherever it lies and either way round" {
    // `pave.Filler.featureSize`: a vertex inside a face by its distance from the face's
    // boundary (the apex 1.12 tolerances from the top's edge) is on the boundary by its foot
    // on the face's plane, within reach of it (`below_feature_size`), or not (a touch).
    // Read exactly, the foot a third of a rounding past the reach is clear of it in place,
    // and the rounding 3e5 out puts it within (`below_feature_size`)
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(WITHIN_BOX[0], WITHIN_BOX[1]);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the foot nudged {e}\n", .{nudge});
        const apex: Vec3 = .{ WITHIN_BOX[1][0] - tol.xsect - nudge, 1, WITHIN_BOX[1][2] + WITHIN_LIFT * tol.xsect };
        var tetrahedron = try helpers.tetrahedron(apex, WITHIN_BASE[0], WITHIN_BASE[1], WITHIN_BASE[2]);
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&box, &tetrahedron, &OPS);
    }
}

test "band: three crossings as steep, the tolerance from one another to rounding, are refused as a set wherever they lie and either way round" {
    // `pave.Filler.ballsOf`: a regular tetrahedron's three edges cross a box's top as steep,
    // so their crossings merge as a set or not (the audit of 2026-12-06, A4). Read exactly,
    // the crossings a rounding under the tolerance apart merge in place, the intersection's
    // apex one vertex (`below_feature_size` for the edges about it), and stay three far out
    // (made)
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(BALLS_BOX[0], BALLS_BOX[1]);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the crossings nudged {e}\n", .{nudge});
        // The crossings lie `BALLS_LIFT / BALLS_DEPTH` of the spread from the apex's foot,
        // each √3 times that from the others
        const spread = (tol.xsect + nudge) * BALLS_DEPTH / (@sqrt(3.0) * BALLS_LIFT);
        const apex = vec.add(BALLS_APEX, .{ 0, 0, BALLS_LIFT });
        const across = spread * @sqrt(3.0) / 2.0;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const corners = [_]Vec3{ apex, vec.add(apex, .{ spread, 0, -BALLS_DEPTH }), vec.add(apex, .{ -spread / 2.0, across, -BALLS_DEPTH }), vec.add(apex, .{ -spread / 2.0, -across, -BALLS_DEPTH }) };
        var tetrahedron = try hull_mod.hull(talloc.allocator(), tol, &corners, &diag);
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&box, &tetrahedron, &OPS);
    }
}

test "band: a vertex on an edge at the bound of either end's strip to rounding is refused wherever it lies and either way round" {
    // `pave.Filler.along`: a vertex on an edge with its foot in an end's strip is refused
    // (`edge_too_short`), past it a pave. Each end's strip is its own decision (the
    // edge's start and end), so the apex goes to either end. Read exactly, the foot on
    // the strip's bound in place is out of the strip, a pave the faces about the apex
    // refuse (`below_feature_size`), and in it far out
    talloc.begin();
    defer talloc.end();
    var edge = try helpers.tetrahedron(STRIP_EDGE[0], STRIP_EDGE[1], STRIP_EDGE[2], STRIP_EDGE[3]);
    defer edge.deinit();
    for ([_]bool{ false, true }) |top| for (NUDGES) |nudge| {
        errdefer std.debug.print("at the top end {}, the foot nudged {e}\n", .{ top, nudge });
        // At the top the case is the bottom's mirrored in z about the edge's middle
        const z = if (top) 1 - tol.xsect - nudge else tol.xsect + nudge;
        const away: f64 = if (top) 0 else 1;
        var tetrahedron = try helpers.tetrahedron(.{ STRIP_OFF, 0, z }, .{ -1, -1, 0.5 }, .{ -1, 0.5, away }, .{ -0.5, -1, away });
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&edge, &tetrahedron, &.{ .@"union", .difference });
    };
}

test "band: an edge as long as its two end strips and twice the tolerance to rounding, a vertex on its middle, is refused wherever it lies and either way round" {
    // `pave.Filler.along`'s `short`: a pave on an edge no longer than its ends' strips and
    // twice the tolerance would leave a piece too short to be an edge (`edge_too_short`).
    // Read exactly, the plate four tolerances thick is too short in place a rounding under
    // it, and made far out
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the edge nudged {e}\n", .{nudge});
        var plate = try helpers.box(SHORT_PLATE[0], vec.add(SHORT_PLATE[1], .{ 0, 0, 4 * tol.xsect + nudge }));
        defer plate.deinit();
        var tetrahedron = try helpers.tetrahedron(.{ SHORT_PLATE[1][0], SHORT_PLATE[1][1], 2 * tol.xsect }, SHORT_BASE[0], SHORT_BASE[1], SHORT_BASE[2]);
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&plate, &tetrahedron, &OPS);
    }
}

test "band: two parallel faces the tolerance apart to rounding are not warned of, wherever they lie and either way round" {
    // `pave.Filler.nearlyCoplanar`: a warning (`nearly_coplanar`) for parallel faces farther
    // apart than the tolerance and within a hundred of it. A warning refuses nothing, so at
    // the tolerance to rounding is within it (`incidence.holds`), as the checker takes it,
    // and none is given. Read exactly, the tops a rounding past the tolerance apart are
    // warned of in place and not far out
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(COPLANAR_BOX[0], COPLANAR_BOX[1]);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the tops nudged {e}\n", .{nudge});
        const top = COPLANAR_BOX[1][2] + tol.xsect + nudge;
        var corners: [2 * COPLANAR_SQUARE.len]Vec3 = undefined;
        for (COPLANAR_SQUARE, 0..) |c, i| {
            corners[i] = .{ c[0], c[1], COPLANAR_BOTTOM };
            corners[COPLANAR_SQUARE.len + i] = .{ c[0], c[1], top };
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var prism = try hull_mod.hull(talloc.allocator(), tol, &corners, &diag);
        defer prism.deinit();
        try expectMadeUnwarnedEverywhere(&box, &prism, &OPS, .nearly_coplanar);
    }
}

test "band: a face boundary's run on a plane by its ends' reach, its line the tolerance and its ends' larger gap off the plane to rounding, is refused wherever it lies and either way round" {
    // `pave.Filler.runOnPlane`: a run of a face's boundary that a section takes, its ends on
    // the other face by their reach (a gap's), lies on that face's plane by its line within
    // the tolerance and its ends' larger gap (`incidence.Decider.lineOnPlane`), or is
    // refused (`below_feature_size`). The gapped box's front edge, with no gap, its line
    // lifted to the tolerance and its corners' gap over the wide box's bottom, nudged by
    // `NUDGES`. Read exactly, the run is held or refused by the nudge in place and by the
    // coordinates' rounding far out. Its line was the tolerance alone off the plane, held by
    // the edge's own gap, until the audit of 2026-12-14's O3-d (Leo, 2026-12-18)
    talloc.begin();
    defer talloc.end();
    for (RUN_ZONES) |zone| for (RUN_MISSES) |miss| {
        const t = Tolerance.fromZone(zone);
        const under = RUN_TOP - LINE_BOTTOM * t.xsect;
        var box = try matrix.tiltedBox(RUN_ZONES[0], vec.add(LINE_BOX[0], .{ 0, 0, under }), vec.add(LINE_BOX[1], .{ 0, 0, under }), vec.add(RUN_PIVOT, .{ 0, 0, under }), vec.X3, RUN_TURN);
        defer box.deinit();
        for (NUDGES) |nudge| {
            errdefer std.debug.print("the gapped box at the zone {e}, its corners {d} of it down, the line nudged {e}\n", .{ zone, miss, nudge });
            var gapped = try liftedGapped(zone, miss, t.xsect + miss * zone - LINE_BOTTOM * t.xsect + nudge);
            defer gapped.deinit();
            try expectAtToleranceEverywhere(&gapped, &box, &OPS);
        }
    };
}

/// `matrix.gapped`'s box with the line of every edge at y = 0 with both ends under its top
/// (`RUN_TOP`) lifted `lift` in z: the top's front edge (the edge with no gap between
/// corners carrying gaps, its line within the tolerance of its faces), the bottom's front
/// edge too, and the two front uprights, lifted along themselves; refused when the
/// checker does not pass it.
fn liftedGapped(zone: f64, miss: f64, lift: f64) !Body {
    var body = try matrix.gapped(zone, miss);
    errdefer body.deinit();
    for (body.edges.items) |e| {
        if (e.flags.tombstone or e.curve.kind != .line) continue;
        const a = body.point(e.start);
        const b = body.point(e.end);
        if (a[1] != 0 or b[1] != 0 or a[2] >= RUN_TOP or b[2] >= RUN_TOP) continue;
        body.geometry.lines.items[e.curve.index].o[2] += lift;
    }
    var report = try check.run(talloc.allocator(), &body, .global);
    defer report.deinit(talloc.allocator());
    if (report.first() != null) return error.NotBuilt;
    return body;
}

test "band: a gapped edge's line over a plane its ends are on, either side of the tolerance and of its ends' reach, is decided by its ends' gaps wherever it lies and either way round, and what is made passes the checker" {
    // `incidence.Decider.lineOnPlane`, the one reading of an edge's line on a plane (the
    // audit of 2026-12-14, S4/O3-d): the gapped box's top front edge, with no gap, between
    // corners carrying gaps of `RUN_MISSES` of the zone, its line lifted so it lies the
    // tolerance and the ends' larger gap from the wide box's bottom, less and more a step,
    // and a step either side of the tolerance alone. The corners are on the bottom by their
    // reach. Read by the edge's own gap (the paves' runOnPlane), the line a step past the
    // tolerance was refused `below_feature_size` where the edge's ends held it, a line made
    // at a tie between them held it (`pipeline.Provenance.madeHolds`), and the result,
    // its edge's gap grown to the height (`cover.coverEdge`), passed the checker. Made
    // within the ends' reach and valid, refused past it, alike in every frame either way
    // round
    talloc.begin();
    defer talloc.end();
    for (RUN_ZONES) |zone| for (RUN_MISSES) |miss| {
        const t = Tolerance.fromZone(zone);
        const g = miss * zone;
        const under = RUN_TOP - LINE_BOTTOM * t.xsect;
        var box = try matrix.tiltedBox(RUN_ZONES[0], vec.add(LINE_BOX[0], .{ 0, 0, under }), vec.add(LINE_BOX[1], .{ 0, 0, under }), vec.add(RUN_PIVOT, .{ 0, 0, under }), vec.X3, RUN_TURN);
        defer box.deinit();
        const limit = t.xsect + g;
        const step = LINE_STEP * t.xsect;
        for ([_]f64{ t.xsect - step, t.xsect + step, limit - step, limit + step }) |height| {
            errdefer std.debug.print("the gapped box at the zone {e}, its corners {d} of it down, its front line {e} over the bottom\n", .{ zone, miss, height });
            var gapped = try liftedGapped(zone, miss, height - LINE_BOTTOM * t.xsect);
            defer gapped.deinit();
            const expected: ?diagnostics.Code = if (height < limit) null else .below_feature_size;
            for (0..FRAMES.len) |m| {
                var ma = try placed(&gapped, m);
                defer ma.deinit();
                var mb = try placed(&box, m);
                defer mb.deinit();
                for (OPS) |op| for ([2]bool{ false, true }) |swapped| {
                    errdefer std.debug.print("{s}, {s}{s}\n", .{ @tagName(op), FRAMES[m].name, if (swapped) ", swapped" else "" });
                    var diag = Diagnostics.init(talloc.allocator());
                    defer diag.deinit();
                    var made = pipeline.boolean(talloc.allocator(), if (swapped) &mb else &ma, if (swapped) &ma else &mb, op, .{}, &diag, null) catch |err| switch (err) {
                        error.OutOfMemory => return err,
                        else => {
                            const f = diag.first().?;
                            errdefer std.debug.print("refused {s}: {s} ({e} against {e})\n", .{ @tagName(f.code), f.label, f.measured, f.threshold });
                            try testing.expectEqual(expected, @as(?diagnostics.Code, f.code));
                            continue;
                        },
                    };
                    defer made.deinit();
                    try testing.expectEqual(expected, null);
                    var report = try check.run(talloc.allocator(), &made, .global);
                    defer report.deinit(talloc.allocator());
                    if (report.first()) |f| {
                        std.debug.print("made, the checker: {f}\n", .{f});
                        return error.TestUnexpectedResult;
                    }
                };
            }
        }
    };
}

test "band: a vertex the tolerance over a face to rounding is refused wherever it lies and either way round" {
    // `pave.Filler.onPlane`: a vertex within its reach of a face's plane, inside the face,
    // touches it; past it the solids are apart. Read exactly, the apex touches the top or
    // not by the nudge in place and by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(ON_PLANE_BOX[0], ON_PLANE_BOX[1]);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the apex nudged {e}\n", .{nudge});
        var tetrahedron = try helpers.tetrahedron(vec.add(ON_PLANE_APEX, .{ 0, 0, tol.xsect + nudge }), ON_PLANE_BASE[0], ON_PLANE_BASE[1], ON_PLANE_BASE[2]);
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&box, &tetrahedron, &OPS);
    }
}

test "band: two vertices the tolerance apart to rounding are refused wherever they lie and either way round" {
    // `pave.Filler.firstMerged`: an operand's vertex within the tolerance and both gaps of a
    // merged vertex is that vertex; past it two. Read exactly, the apexes are one or two by
    // the nudge in place and by the coordinates' rounding far out. Read as apart, the apex
    // is the tolerance from the other's edges' lines clamped at their ends, and vertex–edge
    // refuses it at its own band: that mutant is masked here, the others not
    talloc.begin();
    defer talloc.end();
    var first = try helpers.tetrahedron(vec.ZERO3, MERGED_BASE[0], MERGED_BASE[1], MERGED_BASE[2]);
    defer first.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the apexes nudged {e}\n", .{nudge});
        // The second the first turned a half about z, its apex moved the tolerance across
        const apex = vec.scale(MERGED_ACROSS, tol.xsect + nudge);
        var base: [3]Vec3 = undefined;
        for (MERGED_BASE, &base) |p, *q| q.* = vec.add(apex, .{ -p[0], -p[1], p[2] });
        var second = try helpers.tetrahedron(apex, base[0], base[1], base[2]);
        defer second.deinit();
        try expectAtToleranceEverywhere(&first, &second, &OPS);
    }
}

/// The unit box with its edge along x at y = z = 0 cut by a strip at 45° whose ends are
/// `width` across (`CUT_TRIANGLES`).
fn cutBox(width: f64) !Body {
    const d = width / @sqrt(2.0);
    const corners = [_]Vec3{ .{ 0, d, 0 }, .{ 0, 0, d }, .{ 1, d, 0 }, .{ 1, 0, d }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 0, 1, 1 }, .{ 1, 1, 0 }, .{ 1, 0, 1 }, .{ 1, 1, 1 } };
    return helpers.polyhedron(&corners, &CUT_TRIANGLES);
}

test "band: a point within the tolerance of two vertices of an operand that are apart never reaches the merge, the operand refused below its feature size wherever it lies and either way round (W8)" {
    // `pave.Filler.oneOf` decides a point one with two or more merged vertices as a set
    // (P4, ebf96049): two apart, the point one with both, are refused below_feature_size;
    // before, the least index was taken (the audit of 2026-12-06/07, W8). For an operand's
    // own vertices (vertex–vertex, no gaps) the case cannot be reached: the two must be
    // under twice the tolerance apart for a point to lie within the tolerance of both,
    // and a straight edge between them puts each within that of a face at the other it is
    // not on (a vertex has three faces, two of them along the edge), which the operand's
    // minimum feature size refuses first (`pipeline.featureSize`, twice the tolerance),
    // whatever the frame. Merged vertices one with each other (`oneOf`'s nearest) would
    // need balls placed apart and then joined by a crossing, which the edge–edge rule
    // refuses first (a fair try: two tetrahedra with short edges 4.02e-5 to 4.4e-5 long,
    // their ends merged pairwise, turned 40° to 70° about each other, 1440 booleans, all
    // refused `edge_too_short` before any weld; with `oneOf` counted, 2026-12-23, the edge
    // matrix's full tier enters it in 90 cases of six families, every one refused by its
    // pair rule, never the nearest, the cases pinned by its outcome file; the solids finds
    // and the fast tier never). Pinned here: a box cut along an edge by
    // a strip whose ends are 3e-5 to 3.8e-5 across, a tetrahedron's apex by the middle of
    // an end, is refused `below_feature_size` in every frame and either way round
    talloc.begin();
    defer talloc.end();
    for (CUT_WIDTHS) |width| {
        errdefer std.debug.print("the strip {e} across\n", .{width});
        var cut = try cutBox(width);
        defer cut.deinit();
        const d = width / @sqrt(2.0);
        var tetrahedron = try helpers.tetrahedron(.{ -CUT_APEX_OFF, d / 2, d / 2 }, CUT_BASE[0], CUT_BASE[1], CUT_BASE[2]);
        defer tetrahedron.deinit();
        try expectRefusedEverywhere(&cut, &tetrahedron, &OPS, .below_feature_size);
    }
}

test "band: an operand's two solids twice the tolerance apart to rounding are refused wherever it lies and either way round" {
    // `pipeline.featureSize`: an operand's features that do not meet, nearer than twice the
    // tolerance, are below its minimum feature size (`below_feature_size`) before any
    // interference. Read exactly, the boxes a rounding under twice the tolerance apart are
    // refused in place and pass far out
    talloc.begin();
    defer talloc.end();
    var other = try helpers.box(PAIR_OTHER[0], PAIR_OTHER[1]);
    defer other.deinit();
    var first = try helpers.box(PAIR_FIRST[0], PAIR_FIRST[1]);
    defer first.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the boxes nudged {e}\n", .{nudge});
        const lo: Vec3 = .{ PAIR_FIRST[1][0] + PAIR_GAP_TOLERANCES * tol.xsect + nudge, PAIR_FIRST[0][1], PAIR_FIRST[0][2] };
        var second = try helpers.box(lo, vec.add(lo, PAIR_SECOND_SIZE));
        defer second.deinit();
        var pair = try helpers.sound(&first, &second, .@"union");
        defer pair.deinit();
        try testing.expectEqual([2]usize{ 2, 0 }, helpers.shellKinds(&pair));
        try expectAtToleranceEverywhere(&pair, &other, &OPS);
    }
}

test "band: an operand's pairs at one distance, one at its limit to rounding and one a gap inside its own, are refused below the feature size whatever its numbering" {
    // `pipeline.featureSize` over `overlap.nearest`: the union of two boxes twice the
    // tolerance apart to rounding, one corner of their facing sides given a gap of the
    // zone. Every pair across is as far apart; the pairs of that corner have a limit the
    // zone larger, clearly within, the rest are at theirs to rounding. Decided by the
    // nearest pair alone, the operand was refused `below_feature_size` or `at_tolerance`
    // by which pair its numbering asked first: the union taken one way round or the other
    // (the audit of order and direction, 2026-12-10). The pair farthest inside its limit
    // decides, alike every way round and in every frame
    talloc.begin();
    defer talloc.end();
    var other = try helpers.box(PAIR_OTHER[0], PAIR_OTHER[1]);
    defer other.deinit();
    var first = try helpers.box(PAIR_FIRST[0], PAIR_FIRST[1]);
    defer first.deinit();
    const across = PAIR_FIRST[1][0] + PAIR_GAP_TOLERANCES * tol.xsect;
    const lo: Vec3 = .{ across, PAIR_FIRST[0][1], PAIR_FIRST[0][2] };
    var second = try helpers.box(lo, vec.add(lo, PAIR_SECOND_SIZE));
    defer second.deinit();
    for ([2]f64{ PAIR_FIRST[1][0], across }) |x| for (PAIR_FACING) |yz| for ([2]bool{ false, true }) |swapped| {
        errdefer std.debug.print("the corner at x {e}, y {d}, z {d} gapped, the union {s}\n", .{ x, yz[0], yz[1], if (swapped) "the other way round" else "in order" });
        var pair = if (swapped) try helpers.sound(&second, &first, .@"union") else try helpers.sound(&first, &second, .@"union");
        defer pair.deinit();
        const corner: Vec3 = .{ x, yz[0], yz[1] };
        var gapped: usize = 0;
        for (pair.vertices.items, 0..) |*v, i| if (!v.tombstone and std.meta.eql(pair.point(.of(i)), corner)) {
            v.gap = tol.zone;
            gapped += 1;
        };
        try testing.expectEqual(@as(usize, 1), gapped);
        for (0..FRAMES.len) |m| {
            errdefer std.debug.print("  {s}\n", .{FRAMES[m].name});
            var moved_pair = try placed(&pair, m);
            defer moved_pair.deinit();
            var moved_other = try placed(&other, m);
            defer moved_other.deinit();
            for ([2]bool{ false, true }) |operands_swapped| {
                const got = if (operands_swapped) try outcomeOf(&moved_other, &moved_pair, .@"union", null) else try outcomeOf(&moved_pair, &moved_other, .@"union", null);
                errdefer std.debug.print("  {f}\n", .{got});
                try testing.expectEqual(@as(?diagnostics.Code, .below_feature_size), got.code);
            }
        }
    };
}

test "band: a box's corners the zone from a slicing plane to rounding are refused wherever it lies" {
    // `section.Section.sideOf`: a vertex within the zone of the slicing plane is on it, past
    // it on its side. Read exactly, the top's corners are on the plane or over it by the
    // nudge in place and by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(SLICE_BOX[0], SLICE_BOX[1]);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the plane nudged {e}\n", .{nudge});
        try expectSliceAtToleranceEverywhere(&box, SLICE_BOX[1][2] - tol.zone - nudge);
    }
}

test "band: a section's outline left open by two faces each within the zone across, its open ends the intersection tolerance apart to rounding, is refused wherever it lies" {
    // `section.closedOutline`: the ends a section's pieces leave open within the
    // intersection tolerance of one another are features below the minimum feature size,
    // past it an outline left open. A face within the zone across at the plane traces no
    // piece (`Section.piece`, by `Tolerance.samePoint`: a plain limit at the zone with no
    // band of its own), so the hull's two thin faces leave their neighbours' pieces ending
    // twice that apart, the outline's limit to rounding. Read exactly, the ends are nearer
    // than the tolerance in every frame near the origin (`below_feature_size`); far out
    // the coordinates' rounding (8e-11 in the ends' distance) could put them either side. Sliced where the faces'
    // traces are the zone to rounding (`samePoint`'s limit), the traces are kept in place,
    // turned, mirrored and scaled, and the overlay refuses the neighbours' curves the zone
    // apart; far out the coordinates' rounding (8e-11) drops them whatever the slice, and
    // the outline refuses, its ends the tolerance less 8e-11 apart, within its band there
    // (4e-9). Which comparison reports hangs on the frame there, through the unbanded
    // `samePoint`; the outcome does not: `at_tolerance` by one of the two band refusals in
    // every frame (the M4 closing band cases, 2026-12-22)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var kink = try hull_mod.hull(talloc.allocator(), tol, &KINK, &diag);
    defer kink.deinit();
    for (KINK_UNDERS) |under| {
        errdefer std.debug.print("each face {e} under the zone across, its trace dropped\n", .{under});
        const height = KINK_APEX - 2 * (tol.zone - under);
        // The outline's comparison in every frame; in place the open ends under the tolerance
        try expectKinkRefused(&kink, height, .outline);
        var sheet = section.slice(talloc.allocator(), &kink, height, .{}, &diag) catch |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expect(diag.first().?.measured < tol.xsect);
            diag.clear();
            continue;
        };
        sheet.deinit();
        return error.TestExpectedError;
    }
    for (KINK_KEPT) |under| {
        errdefer std.debug.print("each face {e} under the zone across, its trace kept in place\n", .{under});
        try expectKinkRefused(&kink, KINK_APEX - 2 * (tol.zone - under), .either);
    }
}

test "band: two faces hinged on gapped merged vertices, their planes the tolerance apart at one to rounding, are refused wherever they lie and either way round" {
    // `pave.Filler.hingedWithin`: two faces of the operands a hair from parallel sharing
    // merged vertices hinge on them only where their planes lie within the tolerance of each
    // other at every one; farther apart at one, the vertices are on both by their gaps and
    // the faces are not (`below_feature_size`). The runOnPlane case's box turned
    // `HINGE_TURN`, at the finer zone: the planes the tolerance apart at a gapped corner
    talloc.begin();
    defer talloc.end();
    const zone = RUN_ZONES[0];
    for (RUN_MISSES) |miss| {
        errdefer std.debug.print("the gapped box's corners {d} of the zone down\n", .{miss});
        const under = RUN_TOP - Tolerance.fromZone(zone).xsect;
        var gapped = try matrix.gapped(zone, miss);
        defer gapped.deinit();
        var box = try matrix.tiltedBox(zone, vec.add(RUN_BOX[0], .{ 0, 0, under }), vec.add(RUN_BOX[1], .{ 0, 0, under }), vec.add(RUN_PIVOT, .{ 0, 0, under }), vec.X3, HINGE_TURN);
        defer box.deinit();
        try expectAtToleranceEverywhere(&gapped, &box, &OPS);
    }
}

/// The wedge of the tests of an edge beside another's end (`BESIDE_RIDGE` …), its ridge `d`
/// past the box's corner and lifted `lift`.
fn besideWedge(d: f64, lift: f64) !Body {
    const p = vec.add(vec.scale(BESIDE_AWAY, -d), .{ 0, 0, lift });
    const across = [2]Vec3{
        vec.add(vec.scale(BESIDE_AWAY, -@cos(BESIDE_HALF_OPEN)), vec.scale(BESIDE_SIDE, @sin(BESIDE_HALF_OPEN))),
        vec.add(vec.scale(BESIDE_AWAY, -@cos(BESIDE_HALF_OPEN)), vec.scale(BESIDE_SIDE, -@sin(BESIDE_HALF_OPEN))),
    };
    var points: [6]Vec3 = undefined;
    for ([2]f64{ -BESIDE_HALF_LENGTH, BESIDE_HALF_LENGTH }, 0..) |along, i| {
        const on_ridge = vec.addScaled(p, BESIDE_RIDGE, along);
        points[3 * i] = on_ridge;
        for (across, 1..) |way, j| points[3 * i + j] = vec.addScaled(on_ridge, way, BESIDE_DEPTH);
    }
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return hull_mod.hull(talloc.allocator(), tol, &points, &diag);
}

/// Each operation of `a` and `b`, either way round, under every move of `FRAMES`:
/// mirrored exactly as unmirrored, turned and far out as in place or refused
/// `at_tolerance`. Every frame's outcomes, `a` first.
fn expectAlikeEverywhere(a: *const Body, b: *const Body) ![FRAMES.len][OPS.len][2]Outcome {
    var outcomes: [FRAMES.len][OPS.len][2]Outcome = undefined;
    for (0..FRAMES.len) |m| {
        var ma = try placed(a, m);
        defer ma.deinit();
        var mb = try placed(b, m);
        defer mb.deinit();
        for (OPS, 0..) |op, i| {
            outcomes[m][i] = .{ try outcomeOf(&ma, &mb, op, null), try outcomeOf(&mb, &ma, op, null) };
        }
    }
    for (FRAMES, 0..) |move, m| for (0..OPS.len) |i| for (0..2) |s| {
        const got = outcomes[m][i][s];
        const base = outcomes[move.base][i][s];
        const alike = got.code == base.code and (move.exact() or got.code != null or got.warned == base.warned);
        if (alike or (!move.exact() and got.code == .at_tolerance)) continue;
        std.debug.print("{s}, {s}{s}: {f}; its base {f}\n", .{ @tagName(OPS[i]), move.name, if (s == 1) ", swapped" else "", got, base });
        return error.TestExpectedAlike;
    };
    return outcomes;
}

test "band: an edge passing square beside another's end with no gap, the two edges' reach apart, its foot at the end, a rounding before or past it, is refused alike wherever it lies and either way round" {
    talloc.begin();
    defer talloc.end();
    // The wedge's ridge 2.25e-5 from the box's corner, its nearest point on the upright
    // edge at the corner: apart from the corner (vertex–edge's reach, 2e-5) and within the
    // two edges' reach (3e-5, the upright edge's gap 1e-5) of the edge, in its end's strip.
    // Edge–edge read the lines' crossing past either segment's end as no meeting: refused
    // `edge_too_short` with the crossing at the end and a rounding before it, made a
    // rounding past it in place and refused far out (3e5), where the placement's rounding
    // takes it to the end. Each segment is read to its ends as along it
    // (`incidence.segmentsNearest`, as vertex–edge reads one, find ih): refused in every
    // frame
    var box = try matrix.gapped(tol.zone, BESIDE_GAP);
    defer box.deinit();
    for ([_]f64{ -1e-15, 0, 1e-15 }) |lift| {
        errdefer std.debug.print("lifted {e}\n", .{lift});
        var wedge = try besideWedge(BESIDE_AT, lift);
        defer wedge.deinit();
        const outcomes = try expectAlikeEverywhere(&box, &wedge);
        for (outcomes, 0..) |frame, m| for (frame) |sides| for (sides) |outcome| {
            errdefer std.debug.print("{s}: {f}\n", .{ FRAMES[m].name, outcome });
            try testing.expectEqual(@as(?diagnostics.Code, .edge_too_short), outcome.code);
        };
    }
}

test "band: an edge passing square beside another's end with no gap, nearer and farther, before, at and past the end, is decided alike wherever it lies and either way round" {
    talloc.begin();
    defer talloc.end();
    // The family about the case above: the ridge within vertex–edge's reach of the corner,
    // within the two edges', and past both (`BESIDE_DISTANCES`), lifted before and past the
    // end by roundings and by more (`BESIDE_LIFTS`): each alike in every frame either way
    // round; refused in the end's strip between the two reaches, else made
    var box = try matrix.gapped(tol.zone, BESIDE_GAP);
    defer box.deinit();
    for (BESIDE_DISTANCES) |d| for (BESIDE_LIFTS) |lift| {
        errdefer std.debug.print("{e} beside the corner, lifted {e}\n", .{ d, lift });
        var wedge = try besideWedge(d, lift);
        defer wedge.deinit();
        const in_place = (try expectAlikeEverywhere(&box, &wedge))[0];
        // On the edge's end strip between the two reaches, else made
        const expected: ?diagnostics.Code = if (d > BESIDE_CORNER_REACH and d <= BESIDE_EDGES_REACH) .edge_too_short else null;
        for (in_place) |sides| for (sides) |outcome| try testing.expectEqual(expected, outcome.code);
    };
}

/// The hull of `points` placed by every move of `FRAMES`: refused `at_tolerance`
/// in every frame. Every frame's outcome is printed before the test fails.
fn expectHullAtToleranceEverywhere(points: []const Vec3) !void {
    var outcomes: [FRAMES.len]Outcome = undefined;
    var differing: usize = 0;
    var placed_points: [16]Vec3 = undefined;
    for (FRAMES, &outcomes) |move, *got| {
        for (points, placed_points[0..points.len]) |p, *q| q.* = move.affine.point(p);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        got.* = if (hull_mod.hull(talloc.allocator(), move.tolerance(tol), placed_points[0..points.len], &diag)) |made| blk: {
            var body = made;
            body.deinit();
            break :blk .{ .code = null };
        } else |err| switch (err) {
            error.OutOfMemory => return err,
            else => .{ .code = diag.first().?.code, .measured = diag.first().?.measured, .threshold = diag.first().?.threshold },
        };
        if (got.code != .at_tolerance) differing += 1;
    }
    if (differing == 0) return;
    for (FRAMES, outcomes) |move, got| std.debug.print("{s}: {f}\n", .{ move.name, got });
    return error.TestExpectedAtTolerance;
}

test "band: a hull's corner the zone from its neighbours' line to rounding is refused wherever it is built" {
    // `canonical.sameLine` (the hull's `straightThrough`): a corner of the hull within the
    // zone of the line of its neighbours on the boundary is on it, dropped; past it a
    // corner. A point over a roof's ridge the zone off its line, within the zone of both
    // roof faces. Read exactly, it is on the line or not by the nudge in place and by the
    // coordinates' rounding far out. A corner of the hull's first tetrahedron in place,
    // mirrored and far out, it was refused at the line; turned a quarter or a half about z
    // it was passed by, its heights over the roof faces 0.71 zones, and the hull made
    // without it: a point passed by is now a corner by its distance from the hull, the
    // zone from the ridge to rounding refused (`Quickhull.passedOutside`)
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the point nudged {e}\n", .{nudge});
        var points = ROOF;
        points[ROOF.len - 1][2] += tol.zone + nudge;
        try expectHullAtToleranceEverywhere(&points);
    }
}

test "band: a face crossing the slicing plane at the angular tolerance to rounding is refused wherever it lies" {
    // `planar_faces.parallelPlanes` (`section.Section.steepEnough`): a face crossing the plane
    // parallel to it within the angular tolerance is within the tolerance of it over a strip
    // wider than the tolerance (`below_feature_size`); past the angle it crosses along a
    // line. The top's `1 − cos` to the plane at the tolerance and a nudge within the band.
    // The angle moves with the normals alone, which a move rounds by a turn's few ulps; read
    // exactly, a nudge decides it one way or the other in every frame alike, as the band
    // takes it whichever way it rounds
    talloc.begin();
    defer talloc.end();
    for (ANGLE_NUDGES) |nudge| {
        errdefer std.debug.print("1 - cos nudged {e}\n", .{nudge});
        const c = 1 - (tol.angle + nudge);
        const slope = @sqrt(1 - c * c) / c;
        const rise = TILT_SPAN * slope;
        var corners: [8]Vec3 = undefined;
        for ([_]f64{ -TILT_SPAN, TILT_SPAN }, 0..) |x, i| for ([_]f64{ 0, 1 }, 0..) |y, j| {
            corners[4 * i + 2 * j] = .{ x, y, 0 };
            corners[4 * i + 2 * j + 1] = .{ x, y, TILT_HEIGHT + std.math.sign(x) * rise };
        };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var wedge = try hull_mod.hull(talloc.allocator(), tol, &corners, &diag);
        defer wedge.deinit();
        try expectSliceAtToleranceEverywhere(&wedge, TILT_HEIGHT);
    }
}

test "band: a coplanar group's plane taking a face the tolerance from a feature to rounding is refused wherever it lies and either way round" {
    // `Provenance.brought` (`reachOf`): a plane chosen for a coplanar group takes each face
    // of it within the tolerance of a feature of the other operand (pressed), or keeps it
    // apart; at the tolerance to rounding, where it would change the plane chosen, refused.
    // Find gh read it outside in place and on the boundary mirrored. Read exactly, the
    // crossing lies the tolerance less 2.4e-16 from the second plate's side in place and
    // 9.5e-12 past it far out
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const plate_tol = Tolerance.fromZone(PRESS_PLATE_ZONE);
    var first_drawn = try helpers.boxAt(plate_tol, PRESS_FIRST[0], PRESS_FIRST[1]);
    defer first_drawn.deinit();
    var first = try transform.transform(talloc.allocator(), &first_drawn, &Affine.translate(PRESS_FIRST_MOVE), .{}, &diag);
    defer first.deinit();
    var second_drawn = try helpers.boxAt(plate_tol, PRESS_SECOND[0], PRESS_SECOND[1]);
    defer second_drawn.deinit();
    var hull_drawn = try hull_mod.hull(talloc.allocator(), tol, &PRESS_HULL, &diag);
    defer hull_drawn.deinit();
    var hull = try transform.transform(talloc.allocator(), &hull_drawn, &Affine.translate(PRESS_HULL_MOVE), .{}, &diag);
    defer hull.deinit();
    for (PRESS_SHIFTS) |shift| {
        errdefer std.debug.print("the second plate shifted {e}\n", .{shift});
        const place = Affine.translate(vec.add(PRESS_SECOND_MOVE, .{ shift, 0, 0 })).compose(&Affine.rotateAbout(PRESS_MIDDLE, vec.Z3, std.math.pi / 2.0));
        var second = try transform.transform(talloc.allocator(), &second_drawn, &place, .{}, &diag);
        defer second.deinit();
        var joined = try helpers.sound(&first, &second, .@"union");
        defer joined.deinit();
        // The union keeps the group's faces either way round; the intersection keeps none
        // of the pressed face, made alike, as is the hull less the plates
        try expectAtToleranceEverywhere(&joined, &hull, &.{.@"union"});
    }
}

/// `primitives.polyhedron` of `points` and `triangles` placed by every move of
/// `FRAMES` (a mirror's triangles turned round): refused `at_tolerance` in every
/// frame. Every frame's outcome is printed before the test fails.
fn expectPolyhedronAtToleranceEverywhere(points: []const Vec3, triangles: []const [3]u32) !void {
    var outcomes: [FRAMES.len]Outcome = undefined;
    var differing: usize = 0;
    var placed_points: [POLYHEDRON_POINTS]Vec3 = undefined;
    var placed_triangles: [POLYHEDRON_TRIANGLES][3]u32 = undefined;
    for (FRAMES, &outcomes) |move, *got| {
        for (points, placed_points[0..points.len]) |p, *q| q.* = move.affine.point(p);
        for (triangles, placed_triangles[0..triangles.len]) |t, *u| u.* = if (move.mirrored) .{ t[0], t[2], t[1] } else t;
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        got.* = if (primitives.polyhedron(talloc.allocator(), move.tolerance(tol), placed_points[0..points.len], placed_triangles[0..triangles.len], &diag)) |made| blk: {
            var body = made;
            body.deinit();
            break :blk .{ .code = null };
        } else |err| switch (err) {
            error.OutOfMemory => return err,
            else => .{ .code = diag.first().?.code, .label = diag.first().?.label, .measured = diag.first().?.measured, .threshold = diag.first().?.threshold },
        };
        if (got.code != .at_tolerance) differing += 1;
    }
    if (differing == 0) return;
    for (FRAMES, outcomes) |move, got| std.debug.print("{s}: {f}\n", .{ move.name, got });
    return error.TestExpectedAtTolerance;
}

test "band: a face's corner the zone off a coplanar face's plane to rounding is refused wherever it is built" {
    // `canonical.planeHolds`: the interner gives a face a kept plane that holds every one of
    // its corners within the zone, else a plane of its own. The pyramid's second base
    // triangle's corner the zone under the first's plane: one record or two. Read exactly,
    // one by the nudge in place and by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the corner nudged {e}\n", .{nudge});
        var points = PYRAMID;
        points[RAISED][2] = -(tol.zone + nudge);
        try expectPolyhedronAtToleranceEverywhere(&points, &PYRAMID_TRIANGLES);
    }
}

test "band: a revolve's caps the zone apart at the profile's reach to rounding are refused wherever they are built" {
    // `canonical.planeHolds`: a partial turn's caps, through its axis, are decided as a
    // set, each holding points of it at the profile's largest radius (`sweep.capHolds`),
    // whose height over the other cap is the most any point of the face has. Turned short
    // of a half turn by the angle whose sine there is the zone and a nudge within the
    // band: one record or two by the nudge in every frame alike. Before find ky this test
    // held `samePlane`'s key alone, measured at the profile's first vertex (radius 1),
    // the caps holding nothing; that key is a kept guard now (canonical_test.zig holds
    // it), and caps the zone apart at radius 1 are two zones apart at their reach
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var profile = try primitives.polygon(talloc.allocator(), tol, &KEY_PROFILE, &diag);
    defer profile.deinit();
    // The profile's reach: its vertices' largest distance from the y axis, the profile
    // lying in z = 0 with straight edges alone
    var reach: f64 = 0;
    for (profile.vertices.items) |v| {
        if (!v.tombstone) reach = @max(reach, @abs(profile.geometry.point(v.point)[0]));
    }
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the reach's height nudged {e}\n", .{nudge});
        const tilt = std.math.asin((tol.zone + nudge) / reach);
        try expectRevolveEverywhere(&profile, vec.ZERO3, HALF_TURN_AXIS, std.math.pi - tilt, .at_tolerance);
    }
}

test "band: a plane set's link, a face's corner the zone off another's plane to rounding, is refused wherever it is built" {
    // `intern_set.planes`: two faces are linked when either's own plane holds every corner
    // of the other within the zone. The polyhedron's faces are decided together, so
    // `canonical.samePlane`'s origin, which a face asked for one at a time compared at the
    // key point's size, is no longer asked of them; the caps and sectors still asked one at
    // a time put their origins on one another's planes or measure them as the key does, so
    // the origin's comparison alone may be beyond any construction's reach. The second
    // triangle's corner the zone off the first's plane: read exactly, one record or two by
    // the nudge in place and by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the corner nudged {e}\n", .{nudge});
        var points = SPIKE;
        points[SPIKE_RAISED][2] = tol.zone + nudge;
        try expectPolyhedronAtToleranceEverywhere(&points, &SPIKE_TRIANGLES);
    }
}

/// The revolve of `profile` about the axis through `origin` along `axis` by `angle`,
/// placed by every move of `FRAMES` (a mirror's axis reversed, so the turn is
/// the unmoved one's mirrored and the profile on the side of the axis it turns from):
/// refused `expected` in every frame, or made for null. Every frame's outcome is printed
/// before the test fails.
fn expectRevolveEverywhere(profile: *const Body, origin: Vec3, axis: Vec3, angle: f64, expected: ?diagnostics.Code) !void {
    var outcomes: [FRAMES.len]Outcome = undefined;
    var differing: usize = 0;
    for (FRAMES, &outcomes, 0..) |move, *got, m| {
        var moved = try placed(profile, m);
        defer moved.deinit();
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const along = move.affine.vector(axis);
        got.* = if (sweep.revolve(talloc.allocator(), &moved, move.affine.point(origin), if (move.mirrored) vec.neg(along) else along, angle, .{}, &diag)) |made| blk: {
            var body = made;
            body.deinit();
            break :blk .{ .code = null };
        } else |err| switch (err) {
            error.OutOfMemory => return err,
            else => .{ .code = diag.first().?.code, .label = diag.first().?.label, .measured = diag.first().?.measured, .threshold = diag.first().?.threshold },
        };
        if (got.code != expected) differing += 1;
    }
    if (differing == 0) return;
    for (FRAMES, outcomes) |move, got| std.debug.print("{s}: {f}\n", .{ move.name, got });
    return error.TestExpectedOutcome;
}

test "band: a revolve's caps at the angular tolerance from one plane to rounding are made wherever they are built" {
    // A revolve's caps, through its axis, short of a half turn by the angle whose `1 − cos`
    // is the angular tolerance and a nudge within the band. Before find ky the caps held no
    // corners and `canonical.samePlane`'s angle decided them alone, refused `at_tolerance`
    // here; one record within it left the end cap's edges 0.02 off at a radius of 2
    // (`gap_too_large`). They are asked with their reach now (`canonical.planeHolds`):
    // 0.014 off each other's plane at a reach of 1, far past the zone, two planes in every
    // frame. The angle alone is a kept guard, which canonical_test.zig holds
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var profile = try primitives.polygon(talloc.allocator(), tol, &HALF_TURN_PROFILE, &diag);
    defer profile.deinit();
    for (ANGLE_NUDGES) |nudge| {
        errdefer std.debug.print("1 - cos nudged {e}\n", .{nudge});
        const short = std.math.acos(1 - (tol.angle + nudge));
        try expectRevolveEverywhere(&profile, vec.ZERO3, HALF_TURN_AXIS, std.math.pi - short, null);
    }
}

/// `NOTCH` with its key point over the kept line at `x`.
fn notchAt(x: f64) [NOTCH.len]Vec3 {
    var points = NOTCH;
    points[0] = .{ x, 1, NOTCH_HEIGHT };
    return points;
}

test "band: a line set's link, an edge's end the zone off another's line to rounding, is refused wherever it is built" {
    // `intern_set.lines`: two straight pieces are linked when either's own line holds both
    // ends of the other within the zone. The polyhedron's edges are decided together, so
    // `canonical.sameLine`'s key, which a piece asked for one at a time compared from the
    // interner's first point, is no longer asked of them; the hull's edges and the
    // primitives' lines, still asked one at a time, are never parallel within the zone of
    // one another, and the hull's straight runs measure the key from a point on both lines,
    // so the key's comparison alone may be beyond any construction's reach. The far edge's
    // second end the zone off the near edge's line, whose own tilted line misses the near
    // edge by two zones and more: read exactly, one record or two by the nudge in place and
    // by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the end nudged {e}\n", .{nudge});
        var points = NOTCH;
        points[NOTCH_SECOND][1] += tol.zone + nudge;
        try expectPolyhedronAtToleranceEverywhere(&points, &NOTCH_TRIANGLES);
    }
}

test "band: a line at the angular tolerance alone from a kept line to rounding is refused wherever it is built" {
    // `canonical.sameLine`'s angle: the far edge shortened to 1e-3 about (3, 1) and tilted
    // there so its `1 − cos` to the kept line is the angular tolerance and a nudge within
    // the band, its ends within 6.2e-6 of the kept line and the key point over its middle.
    // Read exactly, one record or two by the nudge in every frame alike
    talloc.begin();
    defer talloc.end();
    for (NOTCH_STEPS) |steps| {
        errdefer std.debug.print("the far edge's steps {d} along, {d} across\n", .{ steps[0], steps[1] });
        var points = notchAt(NOTCH_TILT_X);
        const half: Vec3 = .{ steps[0] * NOTCH_GRID, steps[1] * NOTCH_GRID, 0 };
        points[NOTCH_FIRST] = vec.sub(.{ NOTCH_TILT_X, 1, 0 }, half);
        points[NOTCH_SECOND] = vec.add(.{ NOTCH_TILT_X, 1, 0 }, half);
        try expectPolyhedronAtToleranceEverywhere(&points, &NOTCH_TRIANGLES);
    }
}

test "band: a pave lifted over a face's edge, the tolerance from the face's other edge in its plane to rounding, is refused wherever it lies and either way round" {
    // `pave.Filler.sectionsApart`: a face's own block ending at a pave the boolean made is
    // measured in the face's plane against the face's other blocks, within the tolerance
    // of one refused (`below_feature_size`), past it made. The apex is on the front edge
    // (vertex–edge) and on the top by its lift, and clear in space of the corner, the
    // other edge and the leaning face's plane; in the top's plane it lies the tolerance
    // from the other edge, both blocks of the front edge hinged on it or on the corner
    // measured so. Read exactly, the blocks are apart or within by the nudge in place and
    // by the rounding far out
    talloc.begin();
    defer talloc.end();
    var corners: [2 * APART_TOP.len]Vec3 = undefined;
    for (APART_TOP, 0..) |c, i| {
        corners[i] = c;
        // The bottom's corners on the top's sides' planes at z = 0: the leaning face's
        // along the front edge and the back one
        const lean: f64 = if (c[0] == APART_TOP[1][0]) 0 else 2 * APART_LEAN;
        corners[APART_TOP.len + i] = .{ c[0] + lean, c[1], 0 };
    }
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var prism = try hull_mod.hull(talloc.allocator(), tol, &corners, &diag);
    defer prism.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the apex nudged {e}\n", .{nudge});
        const apex: Vec3 = .{ @sqrt(2.0) * (tol.xsect + nudge), 0, APART_TOP[0][2] + APART_LIFT * tol.xsect };
        var tetrahedron = try helpers.tetrahedron(apex, vec.add(apex, APART_BASE[0]), vec.add(apex, APART_BASE[1]), vec.add(apex, APART_BASE[2]));
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&prism, &tetrahedron, &OPS);
    }
}

test "band: an edge within reach of a knife's two faces, its ends the reach from the knife edge to rounding, is refused wherever it lies and either way round" {
    // `pave.Filler.knifeBlocks`: a pave block within reach of two faces facing apart at an
    // angle within the angular tolerance must end within its reach of where they meet,
    // past it refused (`below_feature_size`). The tetrahedron's edge over the knife's top,
    // within reach of both planes over the knife, ends the tolerance from the knife edge:
    // on it by vertex–edge (its limit grown by the knife edge's gap), and the block's
    // stretch ends there at the reach. Its other edges cross the knife edge nearer, ending
    // their stretches within reach. Read exactly, the ends are within or past by the nudge
    // in place and by the rounding far out
    talloc.begin();
    defer talloc.end();
    var knife = try helpers.polyhedron(&KNIFE_CORNERS, &KNIFE_TRIANGLES);
    defer knife.deinit();
    for (knife.vertices.items) |*v| {
        if (knife.geometry.points.items[@backingInt(v.point)][0] == 0) v.gap = KNIFE_GAP * tol.zone;
    }
    var report = try check.run(talloc.allocator(), &knife, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.first() == null);
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the edge nudged {e}\n", .{nudge});
        const first = vec.add(vec.scale(KNIFE_TOWARD, tol.xsect + nudge), .{ 0, KNIFE_SPAN[0], 0 });
        const second = vec.add(vec.scale(KNIFE_TOWARD, tol.xsect + nudge), .{ 0, KNIFE_SPAN[1], 0 });
        var tetrahedron = try helpers.tetrahedron(first, second, vec.add(first, KNIFE_FAR[0]), vec.add(first, KNIFE_FAR[1]));
        defer tetrahedron.deinit();
        try expectAtToleranceEverywhere(&knife, &tetrahedron, &OPS);
    }
}

test "band: a face's boundary within reach of a section through a corner off the other face, the corner the reach from the section to rounding, is refused wherever it lies and either way round" {
    // `pave.Filler.alongBoundary`: a section piece between two merged vertices on a face's
    // boundary, its middle within reach of it, is joined along the boundary by a run whose
    // every vertex between keeps within the vertices' reach of the piece (here the
    // tolerance: u and w carry no gap); through a vertex off the other face, the run is
    // reported and the piece refused beside the face (`below_feature_size`, find ex). The
    // top's piece with the box's bottom runs from u to w, the top's boundary from u to w
    // through the dent, the dent off the bottom (so not in the line's order, and u–w is
    // asked); the loop's other way leaves the piece at once, so no walk is clean and the
    // band alone decides. Read exactly, the dent within reach is refused
    // `below_feature_size` and past it made, by the nudge in place and by the rounding far
    // out
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The bottom's normal, out of the box, and its direction across x
    const out: Vec3 = .{ 0, -@sin(DENT_TILT), @cos(DENT_TILT) };
    const up: Vec3 = .{ 0, @cos(DENT_TILT), @sin(DENT_TILT) };
    const at = vec.add(vec.scale(out, DENT_UNDER * tol.xsect), vec.Z3);
    var corners: [8]Vec3 = undefined;
    for (DENT_ACROSS, 0..) |a, i| for (DENT_UP, 0..) |b, j| for ([_]f64{ 0, DENT_DEPTH }, 0..) |t, l| {
        corners[4 * i + 2 * j + l] = vec.add(at, vec.add(vec.scale(vec.X3, a), vec.add(vec.scale(up, b), vec.scale(out, t))));
    };
    var box = try hull_mod.hull(talloc.allocator(), tol, &corners, &diag);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the dent nudged {e}\n", .{nudge});
        var outline = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ DENT_AT, tol.xsect + nudge }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, &diag);
        defer outline.deinit();
        var prism = try sweep.extrude(talloc.allocator(), &outline, vec.Z3, .{}, &diag);
        defer prism.deinit();
        try expectAtToleranceEverywhere(&prism, &box, &OPS);
    }
}

test "band: a vertex the tolerance over a face of its own body to rounding is refused wherever the polyhedron is built" {
    // `planar_faces.planeVerdict` (`onPlaneOf`, the overlap rules' `crossings`): an edge's
    // end within its reach of a face's plane, its foot in the face, is on the face, past
    // it not. The second tetrahedron's apex over the first's top: its features nearer
    // than the minimum feature size, the rules run on the body (`overlap.refuseMade`).
    // Read exactly, the apex touches the top or not by the nudge in place and by the
    // coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the apex nudged {e}\n", .{nudge});
        const points = [_]Vec3{ NEAR_TOP[0], NEAR_TOP[1], NEAR_TOP[2], NEAR_BOTTOM, vec.add(NEAR_APEX, .{ 0, 0, tol.xsect + nudge }), NEAR_BASE[0], NEAR_BASE[1], NEAR_BASE[2] };
        try expectPolyhedronAtToleranceEverywhere(&points, &NEAR_TRIANGLES);
    }
}

test "band: two corners whose place along two faces' line hangs on the angular tolerance to rounding are refused wherever the polyhedron is built" {
    // `planar_faces.Along.steepPair`: two points of two faces' line whose separation lies
    // across it within the angular tolerance's sine are at one place along it, past it at
    // two; at it to rounding, refused where the pieces asked hang on it (`Along.places`,
    // fz). The first's corner by the origin and the origin, both on both faces, at the sine
    // to rounding: at two places the second's far corner on the line and the origin are
    // no neighbours, at one they are. Read exactly, the pair is one place or two by the
    // nudge in place and by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the corner nudged {e}\n", .{nudge});
        var points: [STEEP_FIRST.len + STEEP_SECOND.len]Vec3 = STEEP_FIRST ++ STEEP_SECOND;
        points[0][1] = STEEP_ACROSS;
        points[1] = .{ -(tol.angleSine() * STEEP_ACROSS + nudge), STEEP_ACROSS, 0 };
        try expectPolyhedronAtToleranceEverywhere(&points, &STEEP_TRIANGLES);
    }
}

test "band: a run's far vertex the tolerance off its first edge's line to rounding is refused wherever it lies and either way round" {
    // `simplify.lineHolds`: a run of edges end to end, in one pair of faces, joins on a
    // line of its edges that holds every vertex within the tolerance and its gap. The
    // union's long edges each run on from the box's edge into the block's, bent at x = 1:
    // the box's line holds the block's far corner at the tolerance, the block's line holds
    // the box's far corner past it. Read exactly, the run is joined or kept bent by the
    // nudge in place and by the coordinates' rounding far out
    talloc.begin();
    defer talloc.end();
    var box = try helpers.box(BENT_BOX[0], BENT_BOX[1]);
    defer box.deinit();
    for (NUDGES) |nudge| {
        errdefer std.debug.print("the far end nudged {e}\n", .{nudge});
        const shift = vec.scale(BENT_WAY, tol.xsect + nudge);
        var corners: [8]Vec3 = undefined;
        for (0..2) |j| for (0..2) |k| {
            const y: f64 = @floatFromInt(j);
            const z: f64 = @floatFromInt(k);
            corners[2 * j + k] = .{ BENT_BOX[1][0], y, z };
            corners[4 + 2 * j + k] = vec.add(.{ BENT_END, y, z }, shift);
        };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var block = try hull_mod.hull(talloc.allocator(), tol, &corners, &diag);
        defer block.deinit();
        try expectAtToleranceEverywhere(&box, &block, &.{.@"union"});
    }
}

/// A sheet made, with how many line records, or refused with a code.
const SheetLines = struct { code: ?diagnostics.Code, lines: usize };

/// `NOTCH_POLYGON` with its corner lifted by `lift`, placed by `move` in its plane: the
/// number of line records made, or the refusal's code.
fn notchPolygon(move: test_moves.Move, lift: f64) !SheetLines {
    return liftedPolygon(&NOTCH_POLYGON, NOTCH_POLYGON_LIFTED, move, lift);
}

/// A solid made, with how many line and plane records, or refused with a code.
const SolidRecords = struct { code: ?diagnostics.Code, lines: usize, planes: usize };

/// `polygon` with its corner `lifted` lifted by `lift` in y, placed by `move` in its plane
/// and extruded by `SHEET_RISE` moved alike: the solid's line and plane records, or the
/// refusal's code.
fn extrudedPolygon(polygon: []const vec.Vec2, lifted: usize, move: test_moves.Move, lift: f64) !SolidRecords {
    const allocator = talloc.allocator();
    const points = try allocator.dupe(vec.Vec2, polygon);
    defer allocator.free(points);
    points[lifted][1] += lift;
    for (points) |*p| {
        const q = move.affine.point(.{ p[0], p[1], 0 });
        p.* = .{ q[0], q[1] };
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = primitives.polygon(allocator, move.tolerance(tol), points, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .code = diag.first().?.code, .lines = 0, .planes = 0 },
    };
    defer sheet.deinit();
    var made = sweep.extrude(allocator, &sheet, move.affine.vector(SHEET_RISE), .{}, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .code = diag.first().?.code, .lines = 0, .planes = 0 },
    };
    defer made.deinit();
    return .{ .code = null, .lines = made.geometry.lines.items.len, .planes = made.geometry.planes.items.len };
}

/// `polygon` with its corner `lifted` lifted by `lift` in y, placed by `move` in its plane:
/// the number of line records made, or the refusal's code.
fn liftedPolygon(polygon: []const vec.Vec2, lifted: usize, move: test_moves.Move, lift: f64) !SheetLines {
    const allocator = talloc.allocator();
    const points = try allocator.dupe(vec.Vec2, polygon);
    defer allocator.free(points);
    points[lifted][1] += lift;
    for (points) |*p| {
        const q = move.affine.point(.{ p[0], p[1], 0 });
        p.* = .{ q[0], q[1] };
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var made = primitives.polygon(allocator, move.tolerance(tol), points, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .{ .code = diag.first().?.code, .lines = 0 },
    };
    defer made.deinit();
    return .{ .code = null, .lines = made.geometry.lines.items.len };
}

test "band: a sheet's two edges on one line, one's end lifted, are one line record or two alike mirrored" {
    // A sheet asks for each edge's line once, and the interner shares a kept line with an
    // edge whose ends it holds. Which of the two edges is kept follows the overlay's order,
    // which a mirror changes: lifted half the zone, the far edge's line holds the near
    // edge's ends in place (one record) while mirrored the near edge's tilted line is kept
    // and misses the far edge's ends by 1.5 zones (two); lifted the zone, refused in place
    // and made mirrored
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ tol.zone / 2, tol.zone }) |lift| {
        errdefer std.debug.print("lifted {e}\n", .{lift});
        const in_place = try notchPolygon(FRAMES[0], lift);
        for (FRAMES) |move| {
            errdefer std.debug.print("{s}\n", .{move.name});
            const got = try notchPolygon(move, lift);
            try testing.expectEqual(in_place.code, got.code);
            try testing.expectEqual(in_place.lines, got.lines);
        }
    }
}

test "band: a sheet's edges on one line, one's end lifted within the zone, past it and at it, are one line, two, or refused, alike in every frame" {
    // The family of the test above: the lift within the zone (one record for the edges on
    // y = 1), past it (the lifted edge's own), and at the zone to rounding (refused, D27),
    // for two edges on the line and for three (the two on it exactly one line to rounding,
    // the first's), under every move
    talloc.begin();
    defer talloc.end();
    const Case = struct { polygon: []const vec.Vec2, lifted: usize, within: usize, past: usize };
    const cases = [_]Case{
        .{ .polygon = &NOTCH_POLYGON, .lifted = NOTCH_POLYGON_LIFTED, .within = 6, .past = 7 },
        .{ .polygon = &COMB_POLYGON, .lifted = COMB_POLYGON_LIFTED, .within = 8, .past = 9 },
    };
    for (cases) |case| {
        errdefer std.debug.print("{d} corners\n", .{case.polygon.len});
        var lifts: [SHEET_LIFTS_WITHIN.len + 1 + NUDGES.len]f64 = undefined;
        var expected: [lifts.len]?usize = undefined;
        for (SHEET_LIFTS_WITHIN, 0..) |zones, i| {
            lifts[i] = zones * tol.zone;
            expected[i] = case.within;
        }
        lifts[SHEET_LIFTS_WITHIN.len] = SHEET_LIFT_PAST * tol.zone;
        expected[SHEET_LIFTS_WITHIN.len] = case.past;
        for (NUDGES, SHEET_LIFTS_WITHIN.len + 1..) |nudge, i| {
            lifts[i] = tol.zone + nudge;
            expected[i] = null;
        }
        for (lifts, expected) |lift, lines| {
            errdefer std.debug.print("lifted {e}\n", .{lift});
            for (FRAMES) |move| {
                errdefer std.debug.print("{s}\n", .{move.name});
                const got = try liftedPolygon(case.polygon, case.lifted, move, lift);
                if (lines) |n| {
                    try testing.expectEqual(@as(?diagnostics.Code, null), got.code);
                    try testing.expectEqual(n, got.lines);
                } else try testing.expectEqual(@as(?diagnostics.Code, .at_tolerance), got.code);
            }
        }
    }
}

test "band: a sheet's edges on one line, one's end lifted, extruded: their caps' lines and their sides' planes are one record or two alike in every frame" {
    // The extrusion asked the interner for each cap edge's line, each upright's and each
    // side's plane one at a time, the first kept, in the order of the sheet's coedges,
    // which a mirror reverses: the notch lifted half a zone, extruded, had 19 lines and 8
    // planes in place and 21 and 9 mirrored in x (the near edge's tilted line and side
    // plane kept first, the far edge's ends 1.5 zones off them). Within the zone the edges
    // on y = 1 share a line in each cap and a plane for their sides; past it each keeps
    // its own
    talloc.begin();
    defer talloc.end();
    const Case = struct { polygon: []const vec.Vec2, lifted: usize, within: [2]usize, past: [2]usize };
    const cases = [_]Case{
        .{ .polygon = &NOTCH_POLYGON, .lifted = NOTCH_POLYGON_LIFTED, .within = .{ 19, 8 }, .past = .{ 21, 9 } },
        .{ .polygon = &COMB_POLYGON, .lifted = COMB_POLYGON_LIFTED, .within = .{ 26, 10 }, .past = .{ 28, 11 } },
    };
    for (cases) |case| {
        errdefer std.debug.print("{d} corners\n", .{case.polygon.len});
        var lifts: [SHEET_LIFTS_WITHIN.len + 1]f64 = undefined;
        var expected: [lifts.len][2]usize = undefined;
        for (SHEET_LIFTS_WITHIN, 0..) |zones, i| {
            lifts[i] = zones * tol.zone;
            expected[i] = case.within;
        }
        lifts[SHEET_LIFTS_WITHIN.len] = SHEET_LIFT_PAST * tol.zone;
        expected[SHEET_LIFTS_WITHIN.len] = case.past;
        for (lifts, expected) |lift, records| {
            errdefer std.debug.print("lifted {e}\n", .{lift});
            for (FRAMES) |move| {
                errdefer std.debug.print("{s}\n", .{move.name});
                const got = try extrudedPolygon(case.polygon, case.lifted, move, lift);
                try testing.expectEqual(@as(?diagnostics.Code, null), got.code);
                try testing.expectEqual(records[0], got.lines);
                try testing.expectEqual(records[1], got.planes);
            }
        }
    }
}
