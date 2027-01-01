//! Plane sections: a box at every kind of height (inside, on its bottom, on its top,
//! beside it); a cylinder, a sphere, a cone and a torus cut in exact circles and touched
//! (nothing); a cylinder lying down cut in lines and touched along its side; a plate with
//! a hole; a stepped solid of revolution at its step; a groove's floor (two faces rising
//! from one edge, which cancel); a tetrahedron by its corners; turned solids whose slices'
//! areas integrate to their volumes; two parts; a tab two zones wide, its end face a
//! side face no point of which is past the zone; a capped ball beside its rim's vertex; balls
//! cut flat just over their lowest point, a corner or the flat side's rim beside the plane; plates
//! and lying cylinders with a notch, a step or a hole beside the plane, and a round rim of a
//! dimple or a dome; cones
//! and tori tilted within the zone; and the refusals (a tilted cylinder's
//! ellipse, a free-form face, a sheet, a height that is not a number). Every section is
//! checked.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Affine = @import("../math/mat.zig").Affine;
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const canonical = @import("../geometry/canonical.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const transform = @import("../construct/transform.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const hull = @import("../construct/hull.zig");
const section = @import("section.zig");
const surface_surface = @import("../intersect/surface_surface.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const degeneracy = @import("degeneracy_test.zig");
const oracle = @import("oracle_test.zig");
const sketch_query = @import("../sketch/query.zig");
const point_in_body = @import("../query/point_in_body.zig");
const FaceIndex = @import("../query/index.zig").FaceIndex;
const test_helpers = @import("../test_helpers.zig");
const smooth_mod = @import("../topology/smooth.zig");
const test_renumber = @import("../test_renumber.zig");
const areaOf = test_helpers.areaOf;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// Exact areas agree to rounding.
const EXACT = 1e-9;
/// The plate with a neck: half its width, the radius of its bowed side, and how far past the
/// zone the neck is, in the band at that circle's reach.
const NECK_PLATE = 10;
const NECK_RADIUS = 1e5;
const NECK_SHARE = 0.3;
/// A bar so long, its end about the origin cut off, leaning so and turned so many ways about z, sliced
/// the zone under its highest corner, more or less by such shares of what the bar's size rounds by.
const FAR_BAR: f64 = 1e4;
const FAR_BAR_LEAN: f64 = 0.7;
const FAR_BAR_TURNS = 12;
const FAR_BAR_SHARES_WITHIN = [_]f64{ -0.001, 0, 0.001 };
const FAR_BAR_SHARES_PAST = [_]f64{ -3, 3 };
/// The lines a tab runs between, out of a unit square below the upper one to x = 3 (find
/// cc's, 2026-11-22: a sheet with a strip 2e-5 wide, extruded): 2e-5 apart, two zones,
/// to rounding, so the trace across the tab's end face has its middle the zone from both
/// its edges, at the find's coordinates and others (their extrusion refused at the
/// tolerance since Option A); 1e-10 wider, made; and 3e-5 apart, past two zones.
const TAB_LINES = [_][2]f64{ .{ 4.99998, 5 }, .{ 0.99998, 1 }, .{ 6.99998, 7 }, .{ 4.99997, 4.99999 }, .{ 4.99996, 4.99998 }, .{ 4.99998, 5.00001 }, .{ 4.9999799999, 5 }, .{ 0.9999799999, 1 } };
/// How far the tabbed square is extruded, and the heights it is sliced at.
const TAB_EXTRUSION: f64 = 3;
/// How deep under a round surface's crown the crown family slices: 0.3, 0.6 and 0.9 zones
/// (touches), then 1.5 and 3 zones.
const CROWN_DEPTHS = [_]f64{ 3e-6, 6e-6, 9e-6, 1.5e-5, 3e-5 };
/// The zone to rounding, as roundings of it (1e-11 of the zone each, about a band at the
/// family's sizes): where the probe of the section-path audit left sections open.
const CROWN_ROUNDINGS = [_]f64{ -7, -5, -3, 0, 3, 5, 7 };
/// The crown family's moves, each keeping the plane's height: in place, turned about z,
/// mirrored in x and in y, and far out in x and y.
const CROWN_MOVES = [_]Affine{ Affine.identity, Affine.rotate(vec.Z3, 0.3), Affine.mirror(vec.X3), Affine.mirror(vec.Y3), Affine.translate(.{ 1e4, -2e4, 0 }) };
const TAB_HEIGHTS = [_]f64{ 0, 0.5, 1.11, 1.5, 2.9 };
/// The slopes (degrees) of a wedge's face to the slicing plane under 30°, where a vertex
/// on the plane within the zone lies farther than the intersection tolerance from the
/// face's trace (its height over the sine), and how far that vertex is over the slicing
/// height (in zones, under it negative).
/// Find ea's shallow bottom (the solids oracle's slice on 9015ab26): a pentagonal prism to
/// z = 1 whose bottom rises along y at `SHALLOW_TILTS` (within the angular tolerance, at
/// most 1e-4 rad; past it, 0.02), its corner at `SHALLOW_CORNER` a zone's half under the
/// slicing height, on the plane by the zone and 0.05 from the bottom's trace there.
const SHALLOW_BOTTOM = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1.2, 0.55 }, .{ 1, 1 }, .{ 0, 1 } };
const SHALLOW_CORNER: usize = 2;
const SHALLOW_TILTS = [_]struct { slope: f64, refused: bool }{ .{ .slope = 1e-4, .refused = true }, .{ .slope = 6.3e-5, .refused = true }, .{ .slope = 0.02, .refused = false } };
/// A sphere's wedge (a unit half disc on the y axis, its arc bulging to +x, revolved by
/// -1 about y) whose half disc in z = 0 is tilted about a line square to (1, 1, 0) across
/// its arc's bulge, `BULGE_PIVOTS` from the centre (past the chord between the arc's
/// 45° point's neighbours, the poles and the seam's vertex at 0.71), by each of
/// `BULGE_TILTS` (rad; within the angular tolerance, the bulge over the plane beyond the
/// zone and every vertex under it, or the other way) and `BULGE_STEEP` (past it), and
/// moved by `BULGE_MOVES` (each keeps the plane z = 0 on itself); sliced at 0.
const BULGE_PIVOTS = [_]f64{ 0.85, 0.9 };
const BULGE_TILTS = [_]f64{ 1e-3, -1e-3, 5e-4 };
const BULGE_STEEP: f64 = 0.05;
const BULGE_MOVES = [_]Affine{ Affine.identity, Affine.rotate(vec.Z3, PI / 2.0), Affine.mirror(vec.X3), Affine.mirror(vec.Y3), Affine.translate(.{ 3e5, -3e5, 0 }) };
const WEDGE_SLOPES = [_]f64{ 10, 20, 29 };
const WEDGE_RISES = [_]f64{ 0.4, 0.6, 0.9, -0.4, -0.6, -0.9 };
/// The height a wedge is sliced at.
const WEDGE_HEIGHT: f64 = 0.5;
/// Find ed (the solids oracle's slice on 42feb869, locus_solids), as the fuzzer drew it:
/// a plate 3 intersection tolerances thick about z = 4.5, less a hull whose top edge lies
/// in the plate's mid-plane across it, so the difference has a groove in the plate's
/// bottom up to a ridge at 4.5; sliced at 4.4999922, 7.8e-6 under the ridge, and a point
/// of the plate beside the groove.
const ED_PLATE = [2]Vec3{ .{ 1, 2, 4 - 3e-5 }, .{ 3, 3, 4 + 3e-5 } };
const ED_PLATE_MOVE: Vec3 = .{ 0, 0, 0.5 };
const ED_HULL = [_]Vec3{ .{ 1, 1, 1 }, .{ 3, 1, 0 }, .{ 1, 3, 3 }, .{ 2, 3, 4 }, .{ 4, 0, 0 }, .{ 1, 1, 4 } };
const ED_HULL_MOVE: Vec3 = .{ 0, 0.5, 0.5 };
const ED_HULL_NUDGE: Vec3 = .{ -5e-6, 0, 0 };
const ED_HEIGHT: f64 = 4.499992199999999;
const ED_POINT: Vec2 = .{ 1.42, 2.1299999999999994 };
/// The family about ed: a plate 6e-5 thick about z = 0, 2 by 1, less a prism whose ridge
/// lies in the plate's mid-plane, skewed across it, its walls falling at 45° and at 51°
/// (`RIDGE_FEET`, the feet's offsets in x a unit down), so that sliced under the ridge
/// within the zone the walls' traces lie at different distances from it; the depths under
/// the ridge it is sliced at (the find's 7.8e-6 among them) and a height over it; and the
/// moves in the plane (quarter turns, far out), each mirrored too.
const RIDGE_PLATE = [2]Vec3{ .{ 0, 0, -3e-5 }, .{ 2, 1, 3e-5 } };
const RIDGE_ENDS = [2]Vec3{ .{ 0.5, -1, 0 }, .{ 1, 2, 0 } };
const RIDGE_FEET = [2]f64{ -1, 0.8 };
const RIDGE_HEIGHTS = [_]f64{ -2e-6, -5e-6, -7.8e-6, -9.5e-6, 5e-6 };
const RIDGE_SHIFTS = [_]Vec3{ .{ 0, 0, 0 }, .{ 3e5, -2e5, 0 } };
/// Find ee (the solids oracle's slice on 4aaaef51, locus_solids), as the fuzzer drew it: a
/// plate 3 intersection tolerances thick, 1 square, its bottom at z = 1, united with a
/// plate 2.5 tolerances thick, 4 by 1, whose top lies 5e-6 over that bottom where the two
/// overlap, a strip 2e-3 wide; sliced at 0.99999385, 6.15e-6 under the upper's bottom and
/// 1.1e-5 under the lower's top, and a point of the lower plate only.
const EE_UPPER = [2]Vec3{ .{ 2, 2, 1 - 3e-5 }, .{ 3, 3, 1 + 3e-5 } };
const EE_UPPER_MOVES = [2]Vec3{ .{ 0, 0, 1e-5 }, .{ 2e-5, 2e-3, 2e-5 } };
const EE_LOWER = [2]Vec3{ .{ 0, 3, 1 - 2.5e-5 }, .{ 4, 4, 1 + 2.5e-5 } };
const EE_LOWER_NUDGE: Vec3 = .{ 0, 1.9999999943156583e-5, -2.000000005684342e-5 };
const EE_HEIGHT: f64 = 0.9999938499999641;
const EE_POINT: Vec2 = .{ 3.312, 3.024986239999971 };
/// The union of the two plates' footprints: the lower's 4, the upper's 1 less the
/// strip's 0.00198.
const EE_AREA: f64 = 4.99802;
/// The family about ee: a plate 5e-5 thick about z = 0, 4 by 1, and over it a plate 6e-5
/// thick, 1 by 1.002, overlapping it along a strip 2e-3 wide, its bottom `PARALLEL_OVERLAPS`
/// under the lower's top; sliced `PARALLEL_DEPTHS` under the upper's bottom (within the
/// zone of it, the lower's top past the zone over the plane); moved as the ridge family is.
const PARALLEL_LOWER = [2]Vec3{ .{ 0, 0, -2.5e-5 }, .{ 4, 1, 2.5e-5 } };
const PARALLEL_UPPER = [2]Vec2{ .{ 1, 0.998 }, .{ 2, 2 } };
const PARALLEL_UPPER_THICKNESS: f64 = 6e-5;
const PARALLEL_OVERLAPS = [_]f64{ 4e-6, 5e-6 };
const PARALLEL_DEPTHS = [_]f64{ 7e-6, 9e-6 };
/// The probes: a point of the lower plate only, of the strip where they overlap, of
/// neither and of the upper only (the plane within the zone under its bottom's vertices,
/// the section holds the solid just above; the union gave the bottom the lower top's plane,
/// D28, its vertices `PARALLEL_OVERLAPS` under it, and the solid measures from that plane:
/// outside, past the zone; on the boundary as far as the solid knows that face,
/// `oracle.knownNear`); and how near the far-moved areas agree (the coordinates' rounding
/// at 3e5 over the outline).
const PARALLEL_PROBES = [_]Vec2{ .{ 3.3, 0.5 }, .{ 1.5, 0.999 }, .{ 0.5, 1.5 }, .{ 1.5, 1.5 } };
const PARALLEL_AREA_SLACK: f64 = 1e-6;
/// Find hp's family: the plate's tilts about its low end (within the angular tolerance) and
/// the slicing plane's heights over that end, in zones (its corners there within the zone
/// under it).
const HP_TILTS = [_]f64{ 1e-6, 1e-5 };
const HP_OVER = [_]f64{ 0.3, 0.6, 0.9 };
/// Find it's family (the locus_solids session on 21e4f795): a plate over `HOLED_PLATE` with a
/// hole through it over `HOLED_HOLE`, 2e-4 to 6e-4 behind its front edge, turned about
/// that edge (`HOLED_PIVOT`) by each of `HOLED_TURNS` so that its bottom falls away behind
/// it (parallel to the plane within the angular tolerance, 1e-4 to 0.01, and past it, 0.015
/// to 0.05), sliced at `HOLED_HEIGHTS` about the edge: the front edge and the hole's front
/// corners within the zone of the plane, its back corners on it or under it, the bottom's
/// back beyond it under the plane. The example past the angle (`HOLED_STEEP_TURN`, sliced
/// `HOLED_STEEP_HEIGHT` about the edge) and its probes, in the plate's own frame: between
/// the hole and the front edge, in the hole, and past the front edge.
const HOLED_PLATE = [2]Vec3{ .{ 0, 0, 0 }, .{ 10, 1, 0.1 } };
const HOLED_HOLE = [2]Vec3{ .{ 4, 1 - 6e-4, -1 }, .{ 6, 1 - 2e-4, 1 } };
const HOLED_PIVOT: Vec3 = .{ 0, 1, 0 };
const HOLED_TURNS = [_]f64{ 1e-4, 1e-3, 5e-3, 0.01, 0.015, 0.02, 0.05 };
const HOLED_HEIGHTS = [_]f64{ -5e-6, -3e-6, 5e-6 };
const HOLED_STEEP_TURN: f64 = 0.02;
const HOLED_STEEP_HEIGHT: f64 = -5e-6;
const HOLED_PROBES = [_]struct { p: Vec2, inside: bool }{
    .{ .p = .{ 5, 1 - 1e-4 }, .inside = true },
    .{ .p = .{ 5, 1 - 4e-4 }, .inside = false },
    .{ .p = .{ 5, 1 + 1e-4 }, .inside = false },
};
/// Find ez (the solids oracle's slice on 73d5d8ee, locus.2), as the fuzzer drew it: a plate
/// 3 intersection tolerances thick, drawn 3 by 2 about z = 1, turned a quarter about z
/// through the grid's middle and moved to 2 by 3 about z = 2, less a box turned about y
/// through the grid's middle by the angular tolerance less D27's band, within it, its top's
/// edge on the plate's side x = 3 at z = 2, the top rising into the plate: a notch under
/// that edge and a wedge over it. Sliced at 1.9999922, 7.8e-6 under the edge (on the plane,
/// within the zone), and a point of the notch.
const EZ_PLATE = [2]Vec3{ .{ 1, 2, 1 - 3e-5 }, .{ 4, 4, 1 + 3e-5 } };
const EZ_PLATE_MOVE: Vec3 = .{ 1, 1, 1 };
const EZ_BOX = [2]Vec3{ .{ 1, 3, 1 }, .{ 2, 4, 2 } };
const EZ_TURN: f64 = 0.014142253476507214;
const EZ_BOX_MOVES = [2]Vec3{ .{ 1, 0, 0 }, .{ 0, 1.9999999943156583e-5, 0 } };
const EZ_GRID_MIDDLE: Vec3 = .{ 2, 2, 2 };
const EZ_HEIGHT: f64 = 1.9999921999999999;
const EZ_POINT: Vec2 = .{ 2.6560000000000006, 3.5359999999999996 };
/// The plate's section less the notch, 1.0001 by 1 (the box's far side 1e-4 short of x = 2
/// by its turn).
const EZ_AREA: f64 = 4.99989988;
/// The family about ez, a step: an extruded block, 2 by 2 in x and z and 1 deep, its lower
/// right quarter cut away up to a face leaving the step's edge at x = z = 0 at `STEP_SLOPES`
/// (over the plane, a bottom rising from the edge; under it, falling; within the angular
/// tolerance, and steep), sliced `STEP_HEIGHTS` about the edge (on the plane, within the
/// zone), each section the block's left half (1) or all of it (2), as with a steep face.
const STEP_SLOPES = [_]f64{ 5e-3, 1e-3, -5e-3, -1e-3, 0.05, -0.05 };
const STEP_HEIGHTS = [_]f64{ -7.8e-6, -3e-6, 3e-6 };
const STEP_DEPTH: f64 = 1;
/// The step's bottom at the angular tolerance to rounding (`1 − cos` of its angle to the
/// plane, the tolerance and a hair either way within D27's band), and the heights it is
/// sliced at about its edge (through it, and within the zone either way).
const BAND_ANGLES = [_]f64{ tol.angle, tol.angle * (1 + 1e-11), tol.angle * (1 - 1e-11) };
const BAND_STEP_HEIGHTS = [_]f64{ 0, -7.8e-6, -3e-6, 3e-6 };
/// The family about ez, the find's notch: its box turned by `NOTCH_TURNS` (the find's, within
/// the angular tolerance, and one past it) and nudged along y by `NOTCH_NUDGES` (the find's
/// among them), sliced `STEP_HEIGHTS` about its top's edge on the plate's side at z = 2,
/// moved as the ridge family is; the plate's section area, and a probe in the notch (moved
/// with the box).
const NOTCH_TURNS = [_]f64{ EZ_TURN, 5e-3, 1e-3, 0.05 };
const NOTCH_NUDGES = [_]f64{ EZ_BOX_MOVES[1][1], 0, -2e-5, 0.5 };
const NOTCH_EDGE_HEIGHT: f64 = 2;
const NOTCH_PLATE_AREA: f64 = 6;
const NOTCH_PROBE: Vec2 = .{ 2.5, 3.5 };
/// Find ff (the solids oracle's slice on 3b5e72da, locus.2), as the fuzzer drew it: a plate
/// 2.5 intersection tolerances thick about z = 1 at a zone of 1e-4, 4 by 1, less a hull at
/// a zone of 1e-5 whose edge pierces the plate's side y = 2 1.75e-4 over its bottom, within
/// the intersection tolerance: the paves put that corner on the bottom's edge, its gap
/// 7.8e-5, 7.4e-5 off the plane of the hull's face sloping 19.5° beside it. Sliced at
/// 0.999935, the plane crossing that face where it is 1.6e-4 across, and a point of the
/// plate.
const FF_PLATE = [2]Vec3{ .{ 0, 2, 1 - 2.5e-4 }, .{ 4, 3, 1 + 2.5e-4 } };
const FF_PLATE_NUDGE: Vec3 = .{ 5e-5, 5e-5, 0 };
const FF_ZONE: f64 = 1e-4;
const FF_HULL = [_]Vec3{ .{ 1, 1, 0 }, .{ 4, 0, 1 }, .{ 3, 3, 1 }, .{ 4, 2, 1 }, .{ 2, 2, 1 } };
const FF_HULL_MOVE: Vec3 = .{ 0, 0, 0.5 };
const FF_HULL_NUDGE: Vec3 = .{ -2.0000000005684343e-4, 1.999999999431566e-4, 0 };
const FF_HEIGHT: f64 = 0.999935;
const FF_POINT: Vec2 = .{ 0.8400499999999999, 2.12998909999999 };
/// The plate's section, 4 by 1, and how near a section's area is held to it: the zone
/// along the plate's side, 4 long (the plane crosses the edges from the corner on the
/// bottom's edge, 3.5e-5 off the side's plane by its gap, within the zone of the side, and
/// the outline runs through those crossings, D28; the notch's own share is 3e-8).
const FF_PLATE_AREA: f64 = 4;
const FF_AREA_SLACK: f64 = FF_ZONE * 4;
/// The family about ff: the hull nudged along y by `FF_NUDGES` (the find's among them),
/// moving where its edge pierces the plate's side from 1.25e-4 to 1.95e-4 over the bottom,
/// within the intersection tolerance, and sliced at `FF_HEIGHTS`, each past the zone from
/// the corner on the bottom's edge, moved as the ridge family is; a point of the hull's
/// section off the plate.
const FF_NUDGES = [_]f64{ FF_HULL_NUDGE[1], 2.6e-4, 3e-4, 1.6e-4 };
const FF_HEIGHTS = [_]f64{ FF_HEIGHT, 0.99994, 0.99996, 0.99999, 1.00005 };
const FF_HULL_POINT: Vec2 = .{ 2.1, 1.2 };
/// Find fv (the 2D chain fuzzer, locus.1 on 634fd16f, run 67571), as the fuzzer drew it: a
/// sheet of three rings crossing and touching themselves (`~` an arc, `c` clockwise),
/// extruded 4 and turned a right angle about x, sliced where the oracle slices (0.37 up its
/// box, z 0.4219), 9.8e-6 over a corner where two of its regions touch, an arc and a
/// line of one, a line and an arc of the other: a point of the material beside it.
const FV_RINGS = [_][]const test_bodies.RingPoint{
    &.{ .{ .p = .{ 3, 3 } }, .{ .p = .{ 1, 3 } }, .{ .p = .{ 0, 6 } }, .{ .p = .{ 3, 5 } }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 1, 3 }, .bulge = 1, .ccw = false }, .{ .p = .{ 0, 5 } }, .{ .p = .{ 1, 1 }, .bulge = -0.5 } },
    &.{ .{ .p = .{ 3, 4 } }, .{ .p = .{ 4, 6 } }, .{ .p = .{ 2, 3 }, .bulge = 1 }, .{ .p = .{ 2, 5 } }, .{ .p = .{ 0, 0 } } },
    &.{ .{ .p = .{ 3, 3 }, .bulge = 0.5 }, .{ .p = .{ 1, 4 }, .bulge = 1 }, .{ .p = .{ 0, 2 }, .bulge = -0.5 }, .{ .p = .{ 6, 2 } }, .{ .p = .{ 5, 6 } }, .{ .p = .{ 0, 2 } }, .{ .p = .{ 5, 2 }, .bulge = 0.5, .ccw = false }, .{ .p = .{ 1, 6 } } },
};
const FV_EXTRUSION: f64 = 4;
const FV_POINT: Vec2 = .{ -0.30973826285407613, -3.48 };
/// The family about fv: a sheet's corner at the origin, a region left of it bounded by an
/// arc of radius `CORNER_RADIUS` leaving the corner `CORNER_SLOPES` degrees over the
/// horizontal for `CORNER_SPAN`, then out to x = `CORNER_LEFT` and back by a line from
/// `CORNER_FOOT`; alone, or with a region right of it touching it at the corner, a line up
/// to `TOUCHING_TOP`, down to the end of an arc of radius `TOUCHING_RADIUS` coming in to the
/// corner `TOUCHING_SLOPE` degrees under the horizontal over `TOUCHING_SPAN`. Extruded
/// `CORNER_DEPTH`, stood up (the sheet's y up) by a turn about x or about z then y, and
/// sliced `CORNER_HEIGHTS` from the corner (within the zone, where the arcs cross the
/// plane past the zone from it, and past the zone), turned, mirrored and moved far as the
/// ridge family is. The section's area is the sheet's width at that height times the
/// depth, within `CORNER_AREA_SLACK` (the corner's slit is the zone's, the arcs' crossings
/// at most 5.5e-5 from the corner); a point of each region by the corner.
const CORNER_SLOPES = [_]f64{ 20, 35, 60 };
const CORNER_RADIUS: f64 = 2;
const CORNER_SPAN: f64 = 30;
const CORNER_LEFT: f64 = -2;
const CORNER_FOOT: Vec2 = .{ -2, -1 };
const TOUCHING_TOP: Vec2 = .{ 1, 1 };
const TOUCHING_RADIUS: f64 = 1.5;
const TOUCHING_SLOPE: f64 = 25;
const TOUCHING_SPAN: f64 = 50;
const CORNER_HEIGHTS = [_]f64{ 9.8e-6, 5e-6, -5e-6, -9.8e-6, 2e-5, -2e-5 };
const CORNER_DEPTH: f64 = 1;
const CORNER_AREA_SLACK: f64 = 1e-4;
const CORNER_PROBE_OFFSET: f64 = 0.01;
/// The family about a curved edge's end off its vertex (the audit of one question answered
/// in two places, 2026-12-11): `cornerSheet`'s left region with its arc's circle moved
/// `OFF_CORNER_OFFSETS` along the radius through the corner, so the corner lies that far
/// outside it (inside, negative) and the arc's own end that far from the corner, extruded,
/// stood up and sliced `OFF_CORNER_HEIGHTS` from the corner: past the zone from the corner
/// and within it of the arc's end, on the side the arc's end lies.
const OFF_CORNER_SLOPES = [_]f64{ 10, 20, 35, 60 };
const OFF_CORNER_OFFSETS = [_]f64{ -6e-6, 6e-6 };
const OFF_CORNER_HEIGHTS = [_]f64{ 1.1e-5, 1.4e-5 };
/// The find: the arc leaving the corner at 20°, the corner 6e-6 inside its circle, sliced
/// 1.4e-5 over the corner.
const OFF_CORNER_FIND = .{ .slope = 20, .off = -6e-6, .height = 1.4e-5 };
/// The crown case: the arc leaving the corner level, at its circle's crown, the corner
/// `CROWN_CORNER_OFF` outside the circle, sliced `CROWN_CORNER_HEIGHTS` under the corner:
/// the crown within the zone of the plane, the corner past it.
const CROWN_CORNER_OFF: f64 = 3e-6;
const CROWN_CORNER_HEIGHTS = [_]f64{ -1.1e-5, -1.2e-5 };
/// The other way about: the corner `CROWN_INSIDE_OFF` from the crown, inside the circle,
/// sliced `CROWN_INSIDE_HEIGHTS` under the corner: the corner within the zone of the plane,
/// the crown past it.
const CROWN_INSIDE_OFF: f64 = -6e-6;
const CROWN_INSIDE_HEIGHTS = [_]f64{ -5e-6, -8e-6 };
/// An arc of radius `FAR_CROWN_RADIUS` leaving its corner level, at its crown, sliced the
/// zone less `FAR_CROWN_SHORT` under the corner: on the plane by the solid's coordinates,
/// the zone from it to rounding by the circle centre's.
const FAR_CROWN_RADIUS: f64 = 1e4;
const FAR_CROWN_SHORT: f64 = 1e-12;

/// A keel: a prism whose bottom is an edge along x, its sides rising `KEEL_SLOPES` across
/// y a unit of height, sliced over the edge where its section is a strip the zone wide
/// past `KEEL_WIDTHS` (the strip's two corners at each end the zone apart, past it or
/// less), and moved up z by `KEEL_RISES`: the section's points are computed among the
/// solid's coordinates, the height's too, which their (x, y) understate up the z axis.
const KEEL_SLOPES = [_]f64{ 0.05, 0.2 };
const KEEL_WIDTHS = [_]f64{ -1e-11, -3e-12, -1e-12, 1e-12, 3e-12, 1e-11 };
const KEEL_RISES = [_]f64{ 3e5, 1e6, 3.6e6 };

/// The whole-circle family (the audit of 2026-12-06's C1): a sphere of radius
/// `WHOLE_RADIUS` turned `WHOLE_TURNS` about x (its seam meridian then reaches `5·cos a`,
/// under 4.9 for each turn but π/2), sliced at `WHOLE_HEIGHTS`, over the seam (its face's
/// trace without marks) and across it (one mark, the seam's crossing), in each of
/// `WHOLE_MOVES`, every one keeping the plane's heights as a set: in place, turned about z,
/// mirrored in x, y and z, and moved far out in x and y.
const WHOLE_RADIUS: f64 = 5;
const WHOLE_TURNS = [_]f64{ 0.4, 0.5, 1, PI / 2.0, 2, -1 };
const WHOLE_HEIGHTS = [_]f64{ 4.9, -4.9, 4.5, -4.5, 1, -1 };
const WHOLE_MOVES = [_]Affine{ Affine.identity, Affine.rotate(vec.Z3, 0.7), Affine.mirror(vec.X3), Affine.mirror(vec.Y3), Affine.mirror(vec.Z3), Affine.translate(.{ 3e5, -2e5, 0 }) };

/// The tilted lying cylinder family (the audit of 2026-12-06's C2): a cylinder of radius
/// `TILT_RADIUS` and length `TILT_LENGTH` laid along −y, its axis tilted `TILT_TILTS` up
/// (within `inPlane` over its box: the crown rises at most 8e-6 along it), sliced at
/// `TILT_DEPTHS` under its top and over its bottom at its near end, in each of
/// `TILT_MOVES` (in place, turned about z, mirrored in x, y and z, moved far out in x and
/// y).
const TILT_RADIUS: f64 = 2;
const TILT_LENGTH: f64 = 10;
const TILT_TILTS = [_]f64{ 8e-7, -8e-7, 4e-7, -4e-7, 1e-7, -1e-7, 0 };
const TILT_DEPTHS = [_]f64{ 4e-6, 5e-6, 8e-6, 1.5e-5, 3e-5 };
/// The quadrilateral's area against the slice's, relative: the depths above leave out the
/// tilt's square.
const TILT_AREA_SLACK: f64 = 1e-6;
const TILT_MOVES = [_]struct { move: Affine, flips: bool }{
    .{ .move = Affine.identity, .flips = false },
    .{ .move = Affine.rotate(vec.Z3, 0.3), .flips = false },
    .{ .move = Affine.mirror(vec.X3), .flips = false },
    .{ .move = Affine.mirror(vec.Y3), .flips = false },
    .{ .move = Affine.mirror(vec.Z3), .flips = true },
    .{ .move = Affine.translate(.{ 3e5, -2e5, 0 }), .flips = false },
};
/// The small circles of batch 4's open item (the audit of 2026-12-06): a 45° cone of
/// radius 1 under an apex 1 up sliced `CIRCLE_DEPTHS` under its apex (a circle a few zones
/// across, and one through the middle), tori whose hole is `CIRCLE_HOLES` across its middle
/// each side of the axis sliced `CIRCLE_TORUS_HEIGHT` off it, each in `CIRCLE_MOVES`: turned
/// about z (a hair, a seam's crossing a zone and a half from the sheet's seam, and wide),
/// mirrored, moved far.
const CIRCLE_DEPTHS = [_]f64{ 1.1e-5, 1.5e-5, 2e-5, 3e-5, 5e-5, 0.5 };
const CIRCLE_HOLES = [_]f64{ 1.15e-5, 2e-5, 3.45e-5 };
const CIRCLE_TORUS_HEIGHT: f64 = 1e-4;
const CIRCLE_MOVES = [_]Affine{
    Affine.identity,
    Affine.rotate(vec.Z3, 1e-6),
    Affine.rotate(vec.Z3, 3e-5),
    Affine.rotate(vec.Z3, 0.3),
    Affine.rotate(vec.Z3, 1),
    Affine.rotate(vec.Z3, PI / 2.0 + 1e-5),
    Affine.rotate(vec.Z3, 3),
    Affine.mirror(vec.X3),
    Affine.rotate(vec.Z3, 0.7).compose(&Affine.mirror(vec.Y3)),
    Affine.translate(.{ 3e5, -2e5, 0 }),
};
/// The turns about z the lying cylinder's outcome is the same under (`ownExtent`): its box
/// in the world's axes wider each time, its box in its own frame the same.
const TILT_TURNS = [_]f64{ 0.3, 1, 2.5, -0.7 };
/// Wheels far wider than long, radius and length, laid as the family's cylinder: their ends'
/// heights apart, in zones, and the heights they are sliced at, in radii.
const WHEELS = [_][2]f64{ .{ 78.3, 36.5 }, .{ 50, 1 }, .{ 2, 0.01 } };
const WHEEL_TILTS = [_]f64{ 0.25, 0.9, -0.9, 1.1 };
const WHEEL_HEIGHTS = [_]f64{ 0, 0.4, -0.97 };
/// How far apart two points of the family's cylinder and cone can be, and of its ring of radii
/// `TILT_LENGTH` and `TILT_RADIUS`.
const TILT_ROUND_SIZE: f64 = @sqrt(4 * TILT_RADIUS * TILT_RADIUS + TILT_LENGTH * TILT_LENGTH);
const TILT_RING_SIZE: f64 = 2 * @sqrt((TILT_LENGTH + TILT_RADIUS) * (TILT_LENGTH + TILT_RADIUS) + TILT_RADIUS * TILT_RADIUS);
/// The ring's tube drawn in so many arcs, from such angles, and leaning by such shares of the
/// zone from end to end (find ms).
const RING_PARTS = [_]usize{ 2, 3, 5 };
const RING_STARTS = [_]f64{ 0, 0.7, 2.6 };
const RING_LEANS = [_]f64{ 0.95, 1.05 };

/// The apex family (the audit of 2026-12-06's C4): a flat cone of radius `APEX_RADIUS`
/// under an apex `APEX_HEIGHT` up, sliced `APEX_DEPTHS` under the apex (within the zone,
/// then past it, its trace's radius ten times that), in each of `APEX_MOVES`: turned about
/// z (which way the face's seams lie), mirrored in x, y and z (upside down, sliced as far
/// over the apex), moved far out in x and y.
const APEX_RADIUS: f64 = 10;
const APEX_HEIGHT: f64 = 1;
const APEX_DEPTHS = [_]f64{ 3e-6, 5e-6, 8e-6, 9.9e-6, 1.01e-5, 1.5e-5, 3e-5 };
const APEX_MOVES = [_]struct { move: Affine, flips: bool }{
    .{ .move = Affine.identity, .flips = false },
    .{ .move = Affine.rotate(vec.Z3, 0.3), .flips = false },
    .{ .move = Affine.rotate(vec.Z3, 1), .flips = false },
    .{ .move = Affine.mirror(vec.X3), .flips = false },
    .{ .move = Affine.mirror(vec.Y3), .flips = false },
    .{ .move = Affine.mirror(vec.Z3), .flips = true },
    .{ .move = Affine.translate(.{ 3e5, -2e5, 0 }), .flips = false },
};
/// The disc's area against the slice's, relative: its circle is cut in arcs exactly, at
/// the coordinates of the cone moved far out.
const APEX_AREA_SLACK: f64 = 1e-6;

/// The narrow ring family (the audit of 2026-12-06's C10): tori of minor radius 1 whose
/// hole is `NARROW_GAPS` across its middle each side of the axis, under the zone, sliced at
/// `NARROW_HEIGHTS` either side of the middle, where the inner circle's radius is under the
/// zone or about it, in each of `CROWN_MOVES`.
const NARROW_GAPS = [_]f64{ 7e-6, 9e-6, 1e-5 };
const NARROW_HEIGHTS = [_]f64{ 1e-4, 5e-4, 1e-3, 1.5e-3, 0.5 };
/// A tetrahedron leaning off its base, its three slanted edges crossing `SKEW_HEIGHT`:
/// interpolated from the edge's start, each crossing differs in its last bits in x or y as
/// the edge runs up or down (find kr's class, an outline's vertex). Its triangles listed
/// as `SKEW_TRIANGLES` and again in reverse order, each from its second corner, make the
/// same solid with every edge running the other way.
const SKEW_POINTS = [_]Vec3{ .{ 0.13, 0.27, 0.11 }, .{ 6.71, 0.53, 0.37 }, .{ 0.41, 5.93, 0.29 }, .{ 0.17, 0.61, 6.43 } };
const SKEW_TRIANGLES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 0, 3, 2 } };
const SKEW_APEX: usize = 3;
const SKEW_HEIGHT: f64 = 3.5;
/// The seeds the family renumbers the tetrahedron by (`test_renumber`).
const SKEW_SEEDS = 4;

/// The section of `body` at `height`, checked as a sheet: valid, on `z = 0`.
fn sliced(body: *const Body, height: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try section.slice(talloc.allocator(), body, height, .{}, &diag);
    errdefer sheet.deinit();
    try testing.expectEqual(.sheet, sheet.kind);
    var report = try check.run(talloc.allocator(), &sheet, .geometric);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| {
        var buf: [256]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try f.format(&w);
        std.debug.print("checker: {s}\n", .{w.buffered()});
    }
    try testing.expect(report.ok());
    for (sheet.geometry.points.items) |p| try testing.expectEqual(@as(f64, 0), p[2]);
    return sheet;
}

/// The section's area at `height`, against `want` (relative), and its face count.
fn expectSection(body: *const Body, height: f64, want: f64, faces: usize) !void {
    var sheet = try sliced(body, height);
    defer sheet.deinit();
    try testing.expectEqual(faces, sheet.counts().faces);
    if (want == 0) return testing.expect(sheet.isEmpty());
    try testing.expectApproxEqRel(want, try areaOf(&sheet), EXACT);
}

/// How many of the section's edges are arcs (its circles cut exact, not as polygons).
fn arcs(body: *const Body, height: f64) !usize {
    var sheet = try sliced(body, height);
    defer sheet.deinit();
    var n: usize = 0;
    for (sheet.edges.items) |e| n += @intFromBool(e.curve.kind == .circle);
    return n;
}

fn turned(body: *const Body, affine: Affine) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return transform.transform(talloc.allocator(), body, &affine, .{}, &diag);
}

fn expectRefused(body: *const Body, height: f64, err: diagnostics.Error) !diagnostics.Finding {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectError(err, section.slice(talloc.allocator(), body, height, .{}, &diag));
    return diag.first().?;
}

test "slice: a box inside, on its bottom (its bottom square), on its top and beside it (nothing)" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 10, 4, 6, false, &diag);
    defer box.deinit();
    try expectSection(&box, 3, 40, 1);
    try expectSection(&box, 0, 40, 1);
    try expectSection(&box, 1e-12, 40, 1);
    try expectSection(&box, 6, 0, 0);
    try expectSection(&box, -1, 0, 0);
    try expectSection(&box, 7, 0, 0);
    // The square is the box's own: its corners
    var sheet = try sliced(&box, 2);
    defer sheet.deinit();
    try testing.expectEqual(@as(usize, 4), sheet.counts().vertices);
    for (sheet.geometry.points.items) |p| {
        try testing.expect(p[0] == 0 or p[0] == 10);
        try testing.expect(p[1] == 0 or p[1] == 4);
    }
}

test "slice: a cylinder, a sphere, a cone and a torus are cut in exact circles; touching them gives nothing" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 5, 10, false, &diag);
    defer cyl.deinit();
    try expectSection(&cyl, 3, 25 * PI, 1);
    try expectSection(&cyl, 0, 25 * PI, 1);
    try expectSection(&cyl, 10, 0, 0);
    try testing.expect(try arcs(&cyl, 3) >= 1);
    var ball = try primitives.sphere(talloc.allocator(), tol, 5, &diag);
    defer ball.deinit();
    try expectSection(&ball, 3, 16 * PI, 1);
    try expectSection(&ball, -3, 16 * PI, 1);
    try expectSection(&ball, 0, 25 * PI, 1);
    try expectSection(&ball, 5, 0, 0);
    try expectSection(&ball, -5, 0, 0);
    try testing.expect(try arcs(&ball, 1) >= 1);
    var cone = try primitives.cone(talloc.allocator(), tol, 5, 2, 6, false, &diag);
    defer cone.deinit();
    try expectSection(&cone, 2, 16 * PI, 1);
    var spike = try primitives.cone(talloc.allocator(), tol, 3, 0, 6, false, &diag);
    defer spike.deinit();
    try expectSection(&spike, 4, PI, 1);
    try expectSection(&spike, 6, 0, 0);
    var ring = try primitives.torus(talloc.allocator(), tol, 5, 1, &diag);
    defer ring.deinit();
    try expectSection(&ring, 0, 20 * PI, 1);
    try expectSection(&ring, 0.5, 20 * PI * @sqrt(0.75), 1);
    try expectSection(&ring, 1, 0, 0);
    try expectSection(&ring, -1, 0, 0);
}

test "slice: a cylinder lying down is cut in a band between two lines, and touched along its sides gives nothing" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 2, 10, false, &diag);
    defer cyl.deinit();
    // Turned a right angle about x: its axis along −y, its side from z = −2 to 2
    var lying = try turned(&cyl, Affine.rotate(vec.X3, PI / 2.0));
    defer lying.deinit();
    try expectSection(&lying, 0, 40, 1);
    try expectSection(&lying, 1, 20 * @sqrt(3.0), 1);
    try expectSection(&lying, -1.5, 20 * @sqrt(1.75), 1);
    try expectSection(&lying, 2, 0, 0);
    try expectSection(&lying, -2, 0, 0);
}

test "slice: within the zone of a round face's crown the plane touches it, the face's edges too: nothing, past the zone the exact band, disc or ring; a lying cylinder, a sphere and a torus, turned, mirrored and far" {
    // A plane within the zone of a round surface's crown touches it (a sliver thinner than
    // the zone, of no area just above the plane), and a vertex within the zone of it lies
    // on it; the face's curved edges crossed it at their two roots, `√(2·r·zone)` apart: a
    // lying cylinder of radius 2 sliced 5.65e-6 inside its lowest generator had its end
    // arcs cross the plane 9.5e-3 apart while the cylinder between them was touched, and
    // the section was left open (the locus session's find ho on 44d304b3). A turn within
    // the zone is one touch (`Section.cutBy`). At depths `CROWN_DEPTHS` under
    // each crown, the solid moved by each of `CROWN_MOVES`: nothing within the zone, the
    // exact band, disc or ring past it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 2, 10, false, &diag);
    defer cyl.deinit();
    var lying = try turned(&cyl, Affine.rotate(vec.X3, PI / 2.0));
    defer lying.deinit();
    var ball = try primitives.sphere(talloc.allocator(), tol, 5, &diag);
    defer ball.deinit();
    var ring = try primitives.torus(talloc.allocator(), tol, 5, 1, &diag);
    defer ring.deinit();
    for (CROWN_MOVES, 0..) |move, m| {
        var moved_lying = try turned(&lying, move);
        defer moved_lying.deinit();
        var moved_ball = try turned(&ball, move);
        defer moved_ball.deinit();
        var moved_ring = try turned(&ring, move);
        defer moved_ring.deinit();
        for (CROWN_DEPTHS) |depth| {
            errdefer std.debug.print("move {d}, {e} under the crown\n", .{ m, depth });
            const touch = depth <= tol.zone;
            // The band between the lying cylinder's two lines, 10 long, at its top and bottom
            const band = 10 * 2 * @sqrt(2 * 2 * depth - depth * depth);
            try expectSection(&moved_lying, 2 - depth, if (touch) 0 else band, if (touch) 0 else 1);
            try expectSection(&moved_lying, -(2 - depth), if (touch) 0 else band, if (touch) 0 else 1);
            // The sphere's disc at its poles
            const disc = PI * (2 * 5 * depth - depth * depth);
            try expectSection(&moved_ball, 5 - depth, if (touch) 0 else disc, if (touch) 0 else 1);
            try expectSection(&moved_ball, -(5 - depth), if (touch) 0 else disc, if (touch) 0 else 1);
            // The torus's ring between circles 5 ± s at its crown
            const ring_area = 20 * PI * @sqrt(2 * depth - depth * depth);
            try expectSection(&moved_ring, 1 - depth, if (touch) 0 else ring_area, if (touch) 0 else 1);
        }
    }
}

test "slice: a plane the zone from a round face's crown is a touch or a crossing by one decision for the face and its edges: refused to rounding, decided past it; turned, mirrored and far (section-path audit)" {
    // The section-path audit of 2026-12-05: the surface's trace (`planeSurface`) and its
    // edges' crossings (`conicPlane`) each decided a touch at the zone, without D27's band
    // and from different origins: a lying cylinder 1e-5 less three to seven roundings under
    // its top was touched by its surface and crossed by its end arcs 0.0126 apart, and the
    // section was left open (`loop_not_closed`). One decision (`Section.turnSide`). At
    // the zone to rounding (`CROWN_ROUNDINGS` of it) refused `at_tolerance`; a ten-thousandth
    // of it either way decided: under it nothing, over it a section
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 2, 10, false, &diag);
    defer cyl.deinit();
    var lying = try turned(&cyl, Affine.rotate(vec.X3, PI / 2.0));
    defer lying.deinit();
    var ball = try primitives.sphere(talloc.allocator(), tol, 5, &diag);
    defer ball.deinit();
    var ring = try primitives.torus(talloc.allocator(), tol, 5, 1, &diag);
    defer ring.deinit();
    for (CROWN_MOVES, 0..) |move, m| {
        var moved_lying = try turned(&lying, move);
        defer moved_lying.deinit();
        var moved_ball = try turned(&ball, move);
        defer moved_ball.deinit();
        var moved_ring = try turned(&ring, move);
        defer moved_ring.deinit();
        const bodies = [_]*const Body{ &moved_lying, &moved_lying, &moved_ball, &moved_ball, &moved_ring };
        const crowns = [_]f64{ 2, -2, 5, -5, 1 };
        for (bodies, crowns, 0..) |body, crown_at, k| {
            for (CROWN_ROUNDINGS) |roundings| {
                const depth = tol.zone * (1 + roundings * 1e-11);
                const z = if (crown_at > 0) crown_at - depth else crown_at + depth;
                errdefer std.debug.print("move {d}, crown {d}, {d} roundings of the zone deep\n", .{ m, k, roundings });
                var d2 = Diagnostics.init(talloc.allocator());
                defer d2.deinit();
                var cut = section.slice(talloc.allocator(), body, z, .{}, &d2) catch |e| {
                    try testing.expectEqual(error.Degenerate, e);
                    try testing.expectEqual(diagnostics.Code.at_tolerance, d2.first().?.code);
                    continue;
                };
                cut.deinit();
            }
            // A ten-thousandth of the zone either way, past the band at every move: decided
            for ([_]f64{ 1 - 1e-4, 1 + 1e-4 }) |share| {
                const depth = tol.zone * share;
                const z = if (crown_at > 0) crown_at - depth else crown_at + depth;
                errdefer std.debug.print("move {d}, crown {d}, {d} of the zone deep\n", .{ m, k, share });
                var cut = try sliced(body, z);
                defer cut.deinit();
                try testing.expectEqual(@as(usize, if (share < 1) 0 else 1), cut.counts().faces);
            }
        }
    }
}

test "slice: a plate with a hole is a face with a hole; a stepped solid at its step is its upper part" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var square = try primitives.square(talloc.allocator(), tol, 10, 10, true, &diag);
    defer square.deinit();
    var hole = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer hole.deinit();
    const sketch_boolean = @import("../sketch/boolean.zig");
    var plate_sheet = try sketch_boolean.boolean(talloc.allocator(), &.{ &square, &hole }, .difference, .{}, &diag);
    defer plate_sheet.deinit();
    var plate = try sweep.extrude(talloc.allocator(), &plate_sheet, .{ 0, 0, 3 }, .{}, &diag);
    defer plate.deinit();
    try expectSection(&plate, 1.5, 100 - 4 * PI, 1);
    var sheet = try sliced(&plate, 1.5);
    defer sheet.deinit();
    try testing.expectEqual(@as(usize, 2), sheet.counts().loops);
    // A step: radius 4 up to 2, radius 2 up to 5, revolved about y and stood up
    var profile = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 2, 2 }, .{ 2, 5 }, .{ 0, 5 } }, &diag);
    defer profile.deinit();
    var lathe = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
    defer lathe.deinit();
    var stepped = try turned(&lathe, Affine.rotate(vec.X3, PI / 2.0));
    defer stepped.deinit();
    try expectSection(&stepped, 1, 16 * PI, 1);
    try expectSection(&stepped, 2, 4 * PI, 1);
    try expectSection(&stepped, 0, 16 * PI, 1);
    try expectSection(&stepped, 5, 0, 0);
}

test "slice: two faces rising from one edge on the plane (a groove's floor) cancel; above it they bound a band" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var profile = try primitives.polygon(talloc.allocator(), tol, &.{ .{ -5, 2 }, .{ 0, 0 }, .{ 5, 2 }, .{ 5, 5 }, .{ -5, 5 } }, &diag);
    defer profile.deinit();
    var prism = try sweep.extrude(talloc.allocator(), &profile, .{ 0, 0, 10 }, .{}, &diag);
    defer prism.deinit();
    // The profile's y up: its floor the edge along y = 0 at the valley
    var groove = try turned(&prism, Affine.rotate(vec.X3, PI / 2.0));
    defer groove.deinit();
    try expectSection(&groove, 0, 0, 0);
    try expectSection(&groove, 1, 50, 1);
    try expectSection(&groove, 2, 100, 1);
    try expectSection(&groove, 4, 100, 1);
}

test "slice: a tetrahedron by its corners: its base, a scaled triangle, its apex" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const points = [_]Vec3{ .{ 0, 0, 0 }, .{ 6, 0, 0 }, .{ 0, 6, 0 }, .{ 0, 0, 6 } };
    const triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 0, 3, 2 } };
    var tetra = try primitives.polyhedron(talloc.allocator(), tol, &points, &triangles, &diag);
    defer tetra.deinit();
    try expectSection(&tetra, 0, 18, 1);
    try expectSection(&tetra, 3, 4.5, 1);
    try expectSection(&tetra, 4, 2, 1);
    try expectSection(&tetra, 6, 0, 0);
}

/// The volume by Simpson's rule over `n` slices between `low` and `high`.
fn integrated(body: *const Body, low: f64, high: f64, n: usize) !f64 {
    const step = (high - low) / @as(f64, @floatFromInt(n));
    var sum: f64 = 0;
    for (0..n + 1) |k| {
        var sheet = try sliced(body, low + step * @as(f64, @floatFromInt(k)));
        defer sheet.deinit();
        const weight: f64 = if (k == 0 or k == n) 1 else if (k % 2 == 1) 4 else 2;
        sum += weight * (if (sheet.isEmpty()) 0 else try areaOf(&sheet));
    }
    return sum * step / 3;
}

test "slice: the areas of a turned box's and a turned sphere's slices integrate to their volumes" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 4, 5, 6, true, &diag);
    defer box.deinit();
    var tilted = try turned(&box, Affine.rotateXyzDegrees(30, 40, 10));
    defer tilted.deinit();
    const bounds = try @import("../topology/bbox.zig").bodyBounds(&tilted);
    // The area is piecewise quadratic in the height: Simpson's rule is exact on each piece,
    // and the pieces' ends cost little at this count
    try testing.expectApproxEqRel(@as(f64, 120), try integrated(&tilted, bounds.min[2], bounds.max[2], 120), 1e-3);
    var ball = try primitives.sphere(talloc.allocator(), tol, 3, &diag);
    defer ball.deinit();
    var moved = try turned(&ball, Affine.translate(.{ 1, 2, 3 }).compose(&Affine.rotateXyzDegrees(20, 70, 0)));
    defer moved.deinit();
    try testing.expectApproxEqRel(4.0 / 3.0 * PI * 27.0, try integrated(&moved, 0, 6, 12), EXACT);
    // Each of those heights meets the sphere's seam, so each face's trace has a mark there;
    // turned 1 rad about x the seam reaches 3·cos 1 ≈ 1.62 alone, and the slices beyond it
    // are whole circles without marks (the audit of 2026-12-06's C1: refused, open)
    var lying = try turned(&ball, Affine.translate(.{ 1, 2, 3 }).compose(&Affine.rotate(vec.X3, 1)));
    defer lying.deinit();
    try testing.expectApproxEqRel(4.0 / 3.0 * PI * 27.0, try integrated(&lying, 0, 6, 12), EXACT);
}

test "slice: two parts are two faces" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var two = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } }, &.{ .{ 5, 0 }, .{ 8, 0 }, .{ 8, 3 }, .{ 5, 3 } } }, &diag);
    defer two.deinit();
    var blocks = try sweep.extrude(talloc.allocator(), &two, .{ 0, 0, 4 }, .{}, &diag);
    defer blocks.deinit();
    try expectSection(&blocks, 2, 13, 2);
}

test "slice: a tilted cylinder's ellipse, a free-form face, a sheet and a height that is not a number are refused" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, 2, 10, false, &diag);
    defer cyl.deinit();
    var tilted = try turned(&cyl, Affine.rotate(vec.X3, PI / 6.0));
    defer tilted.deinit();
    const ellipse = try expectRefused(&tilted, 3, error.NotImplemented);
    try testing.expectEqual(.not_implemented, ellipse.code);
    try testing.expectEqual(.face, ellipse.entity.kind);
    // Below the box's free-form top only its flat sides are cut
    var patch = try test_bodies.patchTopBox(talloc.allocator(), tol, 1, &diag);
    defer patch.deinit();
    try expectSection(&patch, 2, 6, 1);
    const free = try expectRefused(&patch, 4.2, error.NotImplemented);
    try testing.expectEqual(.face, free.entity.kind);
    var square = try primitives.square(talloc.allocator(), tol, 1, 1, false, &diag);
    defer square.deinit();
    _ = try expectRefused(&square, 0, error.InvalidInput);
    _ = try expectRefused(&cyl, std.math.nan(f64), error.InvalidInput);
}

test "slice: an empty solid's section is empty" {
    var empty = Body.empty(talloc.allocator(), tol);
    defer empty.deinit();
    try expectSection(&empty, 0, 0, 0);
}

test "slice: a box tilted the zone each way across its bottom and top, at them: its bottom square, and nothing" {
    // On the plane is decided once per vertex: the bottom's corners all lie within the
    // zone of z = 0, so the bottom lies in the plane though its box is 1.8e-5 tall. By that
    // box the bottom was not in the plane while its edges, their ends within the zone,
    // were, and the section at the bottom was empty
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 10, 4, 6, false, &diag);
    defer box.deinit();
    // Tilted about x through the middle of the box: its faces' long sides 0.9e-5 under
    // and over their planes' middle heights
    var tilted = try turned(&box, Affine.rotateAbout(.{ 5, 2, 3 }, vec.X3, 4.5e-6));
    defer tilted.deinit();
    var bottom = try sliced(&tilted, 0);
    defer bottom.deinit();
    try testing.expectEqual(@as(usize, 1), bottom.counts().faces);
    try testing.expectApproxEqRel(@as(f64, 40), try areaOf(&bottom), 1e-9);
    try expectSection(&tilted, 6, 0, 0);
}

/// Point `p` turned `quarter` quarter turns about the origin, then mirrored in the y axis
/// when `mirrored`: exact.
fn quarterTurned(p: Vec2, quarter: usize, mirrored: bool) Vec2 {
    var q = p;
    for (0..quarter) |_| {
        const turned_once: Vec2 = .{ -q[1], q[0] };
        q = turned_once;
    }
    return if (mirrored) .{ -q[0], q[1] } else q;
}

test "slice: a side face two zones wide (a tab's end) bounds the section at every height, turned and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The 2D chain fuzzer's find cc (2026-11-22): the trace across the tab's end face, its
    // middle the zone from both the face's edges, was taken for the face's boundary and
    // dropped, and the section's outline left open: no area at every height but the
    // bottom (there the bottom edges bound it). A piece between two of the points where a
    // face's boundary meets the plane is in the face or out of it whole: decided by the
    // face's loops. A tab exactly the intersection tolerance wide (two zones) to rounding is
    // refused (`at_tolerance`, D27): as a sheet, its end edge the minimum feature size long
    // to rounding (the checker's edge-length rule, a verdict since find ky's review), and
    // when extruded, the rules the sweep runs on what it made asking whether its end face's
    // middle is within reach of a wall's edge (Option A); a tab a hair wider is made and
    // sliced
    var made: usize = 0;
    for (TAB_LINES) |lines| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("tab between {d} and {d}, quarter turns {d}, mirrored {}\n", .{ lines[0], lines[1], quarter, mirrored });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const low = lines[1] - 1;
        const drawn = [_]Vec2{ .{ 0, low }, .{ 1, low }, .{ 1, lines[0] }, .{ 3, lines[0] }, .{ 3, lines[1] }, .{ 0, lines[1] } };
        var points: [drawn.len]Vec2 = undefined;
        // Mirrored, the outline taken backwards, so it runs counter-clockwise still
        for (drawn, 0..) |p, i| points[if (mirrored) drawn.len - 1 - i else i] = quarterTurned(p, quarter, mirrored);
        var sheet = primitives.polygon(talloc.allocator(), tol, &points, &diag) catch |e| {
            if (e != error.Degenerate or diag.first().?.code != .at_tolerance) return e;
            try testing.expect(@abs(@abs(lines[1] - lines[0]) - tol.xsect) < 1e-12);
            continue;
        };
        defer sheet.deinit();
        const want = try areaOf(&sheet);
        var solid = sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, TAB_EXTRUSION }, .{}, &diag) catch |e| {
            if (e != error.Degenerate or diag.first().?.code != .at_tolerance) return e;
            try testing.expect(@abs(@abs(lines[1] - lines[0]) - tol.xsect) < 1e-12);
            continue;
        };
        defer solid.deinit();
        made += 1;
        for (TAB_HEIGHTS) |z| {
            errdefer std.debug.print("at {d}\n", .{z});
            try expectSection(&solid, z, want, 1);
        }
    };
    try testing.expect(made >= 3 * 4 * 2);
}

/// The area of the convex section of the tetrahedron of corners `corners` at height `z`:
/// its edges' crossings of the plane, taken about their centroid.
fn tetrahedronSection(corners: [4]Vec3, z: f64) f64 {
    var points: [6]Vec2 = undefined;
    var n: usize = 0;
    for (0..4) |i| for (i + 1..4) |j| {
        const a = corners[i];
        const b = corners[j];
        if ((a[2] - z) * (b[2] - z) >= 0) continue;
        const t = (z - a[2]) / (b[2] - a[2]);
        points[n] = .{ a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]) };
        n += 1;
    };
    var c: Vec2 = .{ 0, 0 };
    for (points[0..n]) |p| c = .{ c[0] + p[0] / @as(f64, @floatFromInt(n)), c[1] + p[1] / @as(f64, @floatFromInt(n)) };
    const Around = struct {
        c: Vec2,
        fn less(self: @This(), p: Vec2, q: Vec2) bool {
            return std.math.atan2(p[1] - self.c[1], p[0] - self.c[0]) < std.math.atan2(q[1] - self.c[1], q[0] - self.c[0]);
        }
    };
    std.mem.sort(Vec2, points[0..n], Around{ .c = c }, Around.less);
    var twice: f64 = 0;
    for (0..n) |i| {
        const p = points[i];
        const q = points[(i + 1) % n];
        twice += p[0] * q[1] - q[0] * p[1];
    }
    return @abs(twice) / 2;
}

test "slice: a vertex on the plane within the zone, on a face at under 30° to it, bounds that face's trace, turned and mirrored" {
    talloc.begin();
    defer talloc.end();
    // A tetrahedron with a face at `WEDGE_SLOPES` to the slicing plane, one corner of it
    // `WEDGE_RISES` zones over the height (on the plane, `sideOf`), one over it and one
    // under: the face's trace runs from that corner to the crossing of the other two's
    // edge. The corner lies its height over the sine of the slope from the trace, past the
    // intersection tolerance under 30°, and was dropped as a mark, the face's trace left
    // with one: the outline open at the corner (the audit of decisions made twice,
    // 2026-11-22). A point the cuts put on the plane is the face's mark, not measured again
    for (WEDGE_SLOPES) |degrees| for (WEDGE_RISES) |rise| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("slope {d}°, corner {d} zones over, quarter turns {d}, mirrored {}\n", .{ degrees, rise, quarter, mirrored });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const slope = @tan(degrees * PI / 180);
        const v_z = WEDGE_HEIGHT + rise * tol.zone;
        const drawn = [4]Vec3{ .{ 0, 0, v_z }, .{ 1, 1, v_z + slope }, .{ -1, 1, v_z - slope }, .{ 0, 0.5, WEDGE_HEIGHT - 1 } };
        var corners: [4]Vec3 = undefined;
        for (drawn, 0..) |p, i| {
            const q = quarterTurned(.{ p[0], p[1] }, quarter, mirrored);
            corners[i] = .{ q[0], q[1], p[2] };
        }
        var solid = try hull.hull(talloc.allocator(), tol, &corners, &diag);
        defer solid.deinit();
        var sheet = try sliced(&solid, WEDGE_HEIGHT);
        defer sheet.deinit();
        try testing.expectEqual(@as(usize, 1), sheet.counts().faces);
        // The corner taken onto the plane moves the section by under its height
        try testing.expectApproxEqRel(tetrahedronSection(corners, WEDGE_HEIGHT), try areaOf(&sheet), 1e-3);
    };
}

test "slice: a face crossing the plane parallel to it within the angular tolerance is refused below the feature size (find ea)" {
    // Find ea: a wedge 6e-5 thick, its bottom 6.3e-5 rad off the slicing plane, sliced
    // across it. Two of the bottom's corners lay within the zone of the plane (on it), 0.12
    // from the bottom's trace: the faces rising from them put the section's boundary at
    // the corners, the bottom at its trace, and the outline was left open, no area, where
    // the solid holds material. A face crossing the plane parallel to it within the angular
    // tolerance lies within the zone of the plane over a strip no outline holds consistently
    // (`Section.steepEnough`). Here a pentagonal prism whose bottom rises along y, its
    // corner the zone's half under the plane: refused, turned and mirrored; past the
    // angular tolerance, sliced
    for (SHALLOW_TILTS) |tilt| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("slope {d}, quarter turns {d}, mirrored {}\n", .{ tilt.slope, quarter, mirrored });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const at = tilt.slope * SHALLOW_BOTTOM[SHALLOW_CORNER][1] + tol.zone / 2;
        var points: [2 * SHALLOW_BOTTOM.len]Vec3 = undefined;
        for (SHALLOW_BOTTOM, 0..) |p, i| {
            const q = quarterTurned(p, quarter, mirrored);
            points[i] = .{ q[0], q[1], tilt.slope * p[1] };
            points[SHALLOW_BOTTOM.len + i] = .{ q[0], q[1], 1 };
        }
        var prism = try hull.hull(talloc.allocator(), tol, &points, &diag);
        defer prism.deinit();
        if (tilt.refused) {
            try testing.expectError(error.Degenerate, section.slice(talloc.allocator(), &prism, at, .{}, &diag));
            try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
            continue;
        }
        var cut = try section.slice(talloc.allocator(), &prism, at, .{}, &diag);
        defer cut.deinit();
        // The solid just above the plane: the bottom below it, where y < at / slope, to
        // the strip the corner on the plane by the zone moves the outline across (the zone
        // over the slope, along the prism's width)
        try testing.expectApproxEqAbs(clippedArea(&SHALLOW_BOTTOM, at / tilt.slope), try areaOf(&cut), tol.zone / tilt.slope * 1.2);
    };
}

test "slice: a planar face crossing the plane parallel to it within the angular tolerance between its vertices, by its arc's bulge, is refused below the feature size, turned, mirrored and far (the audit of curved edges)" {
    // `steepEnough` read a face's crossing of the plane off its vertices, as for a face of
    // straight edges, whose heights are extreme at its corners. A face with an arc is
    // extreme where the arc turns too: a sphere's wedge's half disc tilted 1e-3 rad about a
    // line across its bulge, its poles and seam vertex under the plane and the bulge over
    // it beyond the zone, crosses the plane within the angle and was traced (made), where
    // find ea's rule refuses a face of straight edges so (`Section.steepEnough`). Past the
    // angular tolerance it is traced and made
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const half = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, -1 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ 0, 1 }, .b = .{ 0, -1 } },
    };
    var profile = try primitives.outlines(talloc.allocator(), tol, &.{&half}, &diag);
    defer profile.deinit();
    var wedge = try sweep.revolve(talloc.allocator(), &profile, vec.ZERO3, vec.Y3, -1, .{}, &diag);
    defer wedge.deinit();
    const across = vec.normalized(.{ -1, 1, 0 }).?;
    for (BULGE_PIVOTS) |at| for (BULGE_TILTS ++ [_]f64{BULGE_STEEP}) |tilt| for (BULGE_MOVES, 0..) |move, m| {
        errdefer std.debug.print("pivot {d}, tilt {d}, move {d}: {f}\n", .{ at, tilt, m, diag });
        diag.clear();
        const pivot = vec.scale(vec.normalized(.{ 1, 1, 0 }).?, at);
        var tilted = try turned(&wedge, move.compose(&Affine.rotateAbout(pivot, across, tilt)));
        defer tilted.deinit();
        const cut = section.slice(talloc.allocator(), &tilted, 0, .{}, &diag);
        if (tilt == BULGE_STEEP) {
            var made = try cut;
            defer made.deinit();
            try testing.expect(try areaOf(&made) > 0);
            continue;
        }
        try testing.expectError(error.Degenerate, cut);
        try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    };
}

test "slice: a plate's bottom parallel to the plane within the angle, a notched end's corners within the zone under it, rises from its edges in the plane, not a trace between their run's ends (find hp)" {
    // Find hp: a plate's bottom 1e-6 rad off the slicing plane, four corners at its low end
    // within the zone of the plane (2.8e-5 under it at a zone of 1e-4) along three edges in
    // the plane and its far end beyond the zone over it. The bottom rises from its edges in
    // the plane (`Section.risingEdges`, find ez's rule), but its trace's piece between the run's two
    // ends, not one edge, was kept: 50 long, it cancelled the side's piece and left the
    // outline open. The piece between a run's ends is the run (`Section.runs`). Here a
    // plate 100 long with a notch in its low end (a run of five edges in the plane), its
    // bottom tilted `HP_TILTS` about that end, sliced `HP_OVER` zones over it: made, the
    // section holding what the solid holds, turned, mirrored and moved far
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outline = try primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 100, 50 }, .{ 99.5, 50 }, .{ 99.5, 51 }, .{ 100, 51 }, .{ 100, 100 }, .{ 0, 100 } }, &diag);
    defer outline.deinit();
    var plate = try sweep.extrude(talloc.allocator(), &outline, .{ 0, 0, 2 }, .{}, &diag);
    defer plate.deinit();
    for (HP_TILTS) |tilt| {
        var tilted = try turned(&plate, Affine.rotateAbout(.{ 100, 0, 0 }, vec.Y3, tilt));
        defer tilted.deinit();
        for (HP_OVER) |over| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("tilt {e}, {d} zones over the low end, quarter turns {d}, mirrored {}, shifted {any}\n", .{ tilt, over, quarter, mirrored, shift });
            _ = try placedArea(&tilted, placement(quarter, mirrored, shift), over * tol.zone);
        };
    }
}

/// The area of the convex polygon `ring` where y is below `y_max` (one clip, shoelace).
fn clippedArea(ring: []const Vec2, y_max: f64) f64 {
    var clipped: [2 * SHALLOW_BOTTOM.len]Vec2 = undefined;
    var n: usize = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        if (p[1] <= y_max) {
            clipped[n] = p;
            n += 1;
        }
        if ((p[1] < y_max) != (q[1] < y_max)) {
            const t = (y_max - p[1]) / (q[1] - p[1]);
            clipped[n] = .{ p[0] + t * (q[0] - p[0]), y_max };
            n += 1;
        }
    }
    var twice: f64 = 0;
    for (clipped[0..n], 0..) |p, i| {
        const q = clipped[(i + 1) % n];
        twice += p[0] * q[1] - q[0] * p[1];
    }
    return @abs(twice) / 2;
}

test "slice: a groove's walls falling from a ridge on the plane within the zone give nothing, whichever is nearer the ridge (find ed)" {
    // Find ed: the plate less the hull keeps a groove in its bottom up to the hull's ridge
    // in the plate's mid-plane, and the section 7.8e-6 under the ridge has the ridge on
    // the plane: the solid just above it is the whole plate. Each wall falling from the
    // ridge traced a piece between the ridge's ends, which was the ridge when its middle
    // lay within the zone of it in 3D: 1.0e-5 from one wall's, 1.05e-5 from the other's,
    // so one wall bounded the section and its other side was lost, the plate's point beside
    // the groove inside the solid and outside the section. A piece between the two ends of
    // the face's edge on the plane is that edge, by record (`Section.cutOf`)
    const t = tolerance.Tolerance.fromZone(1e-5);
    var drawn = try helpers.boxAt(t, ED_PLATE[0], ED_PLATE[1]);
    defer drawn.deinit();
    var plate = try helpers.moved(&drawn, ED_PLATE_MOVE);
    defer plate.deinit();
    var tool = try degeneracy.fuzzHullPlaced(&ED_HULL, vec.Z3, 0, null, ED_HULL_MOVE, ED_HULL_NUDGE);
    defer tool.deinit();
    var grooved = try helpers.sound(&plate, &tool, .difference);
    defer grooved.deinit();
    var sheet = try sliced(&grooved, ED_HEIGHT);
    defer sheet.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expect(try sketch_query.contains(&sheet, ED_POINT, 0, &diag));
    try testing.expectEqual(@as(usize, 1), sheet.counts().faces);
    try testing.expectApproxEqRel(@as(f64, 2), try areaOf(&sheet), EXACT);
}

test "slice: the family about ed, a ridge's walls at two slopes, sliced under it within the zone and over it, turned, mirrored and moved far" {
    var plate = try helpers.box(RIDGE_PLATE[0], RIDGE_PLATE[1]);
    defer plate.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var points: [6]Vec3 = undefined;
    for (RIDGE_ENDS, 0..) |end, i| {
        points[3 * i] = end;
        for (RIDGE_FEET, 0..) |foot, k| points[3 * i + 1 + k] = vec.add(end, .{ foot, 0, -1 });
    }
    var prism = try hull.hull(talloc.allocator(), tol, &points, &diag);
    defer prism.deinit();
    var grooved = try helpers.sound(&plate, &prism, .difference);
    defer grooved.deinit();
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| for (RIDGE_HEIGHTS) |height| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}, shifted {any}, sliced at {e}\n", .{ quarter, mirrored, shift, height });
        var place = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * PI / 2.0));
        if (mirrored) place = place.compose(&Affine.mirror(vec.X3));
        var moved = try turned(&grooved, place);
        defer moved.deinit();
        // The ridge on the plane: the solid just above it, the whole plate
        try expectSection(&moved, height, 2, 1);
    };
}

test "slice: a plate's top a hair over the plane, under another plate's walls on it, holds the plate under them (find ee)" {
    // Find ee: the upper plate's bottom and the lower's top 5e-6 apart are one plane where
    // the plates overlap, and the section 6.15e-6 under that bottom has it on the plane,
    // the lower's top 1.1e-5 over it. The upper's walls rise from their bottom edges on the
    // plane, and the lower's top, parallel to the plane within the angular tolerance, rises
    // from the same edges facing up, the lower plate under it: its side holds material
    // too. Decided by its normal's tilt, it took no part, the upper's walls bounded the
    // section across the lower plate, which was lost. A face parallel to the plane bounds
    // the section by its vertices' sides of the plane (`Section.risingEdges`)
    const t = tolerance.Tolerance.fromZone(1e-5);
    var drawn_upper = try helpers.boxAt(t, EE_UPPER[0], EE_UPPER[1]);
    defer drawn_upper.deinit();
    var moved_upper = try helpers.moved(&drawn_upper, EE_UPPER_MOVES[0]);
    defer moved_upper.deinit();
    var upper = try helpers.moved(&moved_upper, EE_UPPER_MOVES[1]);
    defer upper.deinit();
    var drawn_lower = try helpers.boxAt(t, EE_LOWER[0], EE_LOWER[1]);
    defer drawn_lower.deinit();
    var lower = try helpers.moved(&drawn_lower, EE_LOWER_NUDGE);
    defer lower.deinit();
    var joined = try helpers.sound(&upper, &lower, .@"union");
    defer joined.deinit();
    var sheet = try sliced(&joined, EE_HEIGHT);
    defer sheet.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expect(try sketch_query.contains(&sheet, EE_POINT, 0, &diag));
    try testing.expectEqual(@as(usize, 1), sheet.counts().faces);
    try testing.expectApproxEqAbs(EE_AREA, try areaOf(&sheet), PARALLEL_AREA_SLACK);
}

test "slice: the family about ee, a plate on another a hair into it, sliced within the zone under it, agrees with the solid turned, mirrored and moved far" {
    // Each section holds the probes the solid holds (a probe on its boundary, within the
    // zone, skipped; one they disagree on within the band the solid knows a face to, the
    // upper's bottom given the lower top's plane, D28), and its area is the same in every
    // placement
    var lower = try helpers.box(PARALLEL_LOWER[0], PARALLEL_LOWER[1]);
    defer lower.deinit();
    for (PARALLEL_OVERLAPS) |overlap| for (PARALLEL_DEPTHS) |depth| {
        const bottom = PARALLEL_LOWER[1][2] - overlap;
        var upper = try helpers.box(.{ PARALLEL_UPPER[0][0], PARALLEL_UPPER[0][1], bottom }, .{ PARALLEL_UPPER[1][0], PARALLEL_UPPER[1][1], bottom + PARALLEL_UPPER_THICKNESS });
        defer upper.deinit();
        var joined = try helpers.sound(&upper, &lower, .@"union");
        defer joined.deinit();
        var area: ?f64 = null;
        for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("overlap {e}, {e} under the upper's bottom, quarter turns {d}, mirrored {}, shifted {any}\n", .{ overlap, depth, quarter, mirrored, shift });
            var place = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * PI / 2.0));
            if (mirrored) place = place.compose(&Affine.mirror(vec.X3));
            var moved = try turned(&joined, place);
            defer moved.deinit();
            const z = bottom - depth;
            var sheet = try sliced(&moved, z);
            defer sheet.deinit();
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var index = try FaceIndex.build(talloc.allocator(), &moved, &diag);
            defer index.deinit(talloc.allocator());
            for (PARALLEL_PROBES) |probe| {
                const p = place.point(.{ probe[0], probe[1], z });
                const place_of = try point_in_body.classify(talloc.allocator(), &moved, &index, p, .{}, &diag);
                if (place_of == .boundary) continue;
                if ((place_of == .inside) == try sketch_query.contains(&sheet, .{ p[0], p[1] }, 0, &diag)) continue;
                errdefer std.debug.print("the probe {any}: the solid says {t}, the section the other\n", .{ probe, place_of });
                try testing.expect(try oracle.knownNear(&moved, p, &diag));
            }
            const got = try areaOf(&sheet);
            if (area) |want| try testing.expectApproxEqAbs(want, got, PARALLEL_AREA_SLACK) else area = got;
        };
    };
}

test "slice: a plate less a box whose top is turned within the angular tolerance from the plate's side keeps the notch (find ez)" {
    // Find ez: the box's top edge lies on the plate's side 7.8e-6 over the plane, the
    // top rising from it into the plate within the angular tolerance, a bottom over the
    // plane, and the plate's side rising from the same edge. Each face rising from an edge
    // on the plane bounds the section, the two bounds cancelling (the wedge over the notch
    // is a sliver just above the plane); the parallel top, rising facing down, took no part,
    // and the side's bound closed the notch out of the plate across the edge. A face
    // parallel to the plane leans as a face rising from the edge facing its way does
    // (`Section.risingEdges`)
    const t = tolerance.Tolerance.fromZone(1e-5);
    var drawn_plate = try helpers.boxAt(t, EZ_PLATE[0], EZ_PLATE[1]);
    defer drawn_plate.deinit();
    var turned_plate = try helpers.turned(&drawn_plate, EZ_GRID_MIDDLE, vec.Z3, PI / 2.0);
    defer turned_plate.deinit();
    var plate = try helpers.moved(&turned_plate, EZ_PLATE_MOVE);
    defer plate.deinit();
    var drawn_box = try helpers.boxAt(t, EZ_BOX[0], EZ_BOX[1]);
    defer drawn_box.deinit();
    var turned_box = try helpers.turned(&drawn_box, EZ_GRID_MIDDLE, vec.Y3, EZ_TURN);
    defer turned_box.deinit();
    var moved_box = try helpers.moved(&turned_box, EZ_BOX_MOVES[0]);
    defer moved_box.deinit();
    var box = try helpers.moved(&moved_box, EZ_BOX_MOVES[1]);
    defer box.deinit();
    var notched = try helpers.sound(&plate, &box, .difference);
    defer notched.deinit();
    var sheet = try sliced(&notched, EZ_HEIGHT);
    defer sheet.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expect(!try sketch_query.contains(&sheet, EZ_POINT, 0, &diag));
    try testing.expectEqual(@as(usize, 1), sheet.counts().faces);
    try testing.expectApproxEqAbs(EZ_AREA, try areaOf(&sheet), PARALLEL_AREA_SLACK);
}

/// The placements of the families about ed, ee and ez: `quarter` quarter turns about z,
/// mirrored in x when `mirrored`, then shifted by `shift`.
fn placement(quarter: usize, mirrored: bool, shift: Vec3) Affine {
    var place = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * PI / 2.0));
    if (mirrored) place = place.compose(&Affine.mirror(vec.X3));
    return place;
}

/// `solid` placed by `place`, sliced at `height` (moved with it): the section holds what
/// the solid holds (`oracle.expectSliceHolds`); its area.
fn placedArea(solid: *const Body, place: Affine, height: f64) !f64 {
    var moved = try turned(solid, place);
    defer moved.deinit();
    const z = place.point(.{ 0, 0, height })[2];
    var sheet = try sliced(&moved, z);
    defer sheet.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var index = try FaceIndex.build(talloc.allocator(), &moved, &diag);
    defer index.deinit(talloc.allocator());
    try oracle.expectSliceHolds(&moved, &index, &sheet, z, &diag);
    return areaOf(&sheet);
}

test "slice: the family about ez, a step whose bottom leaves its edge on the plane within the angular tolerance, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // A bottom rising from the edge over the plane bounds the section with its other side
    // on the bound's left, cancelling the wall's bound there (the block's left half); one
    // falling from it under the plane bounds nothing, the wall's bound alone (all of it). As
    // a steep bottom does. Before: the rising bottom gave nothing, the wall's bound alone
    // and nothing else bounding the left half, an empty section; the falling one gave a
    // second bound, and the overlay kept the left half only
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (STEP_SLOPES) |slope| {
        var profile = try primitives.polygon(talloc.allocator(), tol, &.{ .{ -1, -1 }, .{ 0, -1 }, .{ 0, 0 }, .{ 1, slope }, .{ 1, 1 }, .{ -1, 1 } }, &diag);
        defer profile.deinit();
        var prism = try sweep.extrude(talloc.allocator(), &profile, .{ 0, 0, STEP_DEPTH }, .{}, &diag);
        defer prism.deinit();
        // The profile's y up
        var step = try turned(&prism, Affine.rotate(vec.X3, PI / 2.0));
        defer step.deinit();
        const want: f64 = if (slope > 0) 1 else 2;
        for (STEP_HEIGHTS) |height| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("slope {d}, sliced {e} about the edge, quarter turns {d}, mirrored {}, shifted {any}\n", .{ slope, height, quarter, mirrored, shift });
            try testing.expectApproxEqAbs(want, try placedArea(&step, placement(quarter, mirrored, shift), height), PARALLEL_AREA_SLACK);
        };
    }
}

test "slice: the family about ez, a plate less a box whose top rises from the plate's side within the angular tolerance, either way round, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The difference's section is the plate's less the notch, the intersection's the
    // notch, either way round: their areas add up to the plate's, the probe in the notch
    // in the intersection's only, and each section holds what its solid holds. Before, the
    // side's bound alone along the edge, unbalanced: the notch held or not by placement
    const t = tolerance.Tolerance.fromZone(1e-5);
    var drawn_plate = try helpers.boxAt(t, EZ_PLATE[0], EZ_PLATE[1]);
    defer drawn_plate.deinit();
    var turned_plate = try helpers.turned(&drawn_plate, EZ_GRID_MIDDLE, vec.Z3, PI / 2.0);
    defer turned_plate.deinit();
    var plate = try helpers.moved(&turned_plate, EZ_PLATE_MOVE);
    defer plate.deinit();
    var drawn_box = try helpers.boxAt(t, EZ_BOX[0], EZ_BOX[1]);
    defer drawn_box.deinit();
    for (NOTCH_TURNS) |turn| for (NOTCH_NUDGES) |nudge| {
        var turned_box = try helpers.turned(&drawn_box, EZ_GRID_MIDDLE, vec.Y3, turn);
        defer turned_box.deinit();
        var box = try helpers.moved(&turned_box, vec.add(EZ_BOX_MOVES[0], .{ 0, nudge, 0 }));
        defer box.deinit();
        var notched = try helpers.sound(&plate, &box, .difference);
        defer notched.deinit();
        var notch = try helpers.sound(&plate, &box, .intersection);
        defer notch.deinit();
        var swapped = try helpers.sound(&box, &plate, .intersection);
        defer swapped.deinit();
        const probe: Vec2 = .{ NOTCH_PROBE[0], NOTCH_PROBE[1] + nudge };
        for (STEP_HEIGHTS) |above| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("turned {d}, nudged {e}, sliced {e} about the edge, quarter turns {d}, mirrored {}, shifted {any}\n", .{ turn, nudge, above, quarter, mirrored, shift });
            const place = placement(quarter, mirrored, shift);
            const height = NOTCH_EDGE_HEIGHT + above;
            const left = try placedArea(&notched, place, height);
            const taken = try placedArea(&notch, place, height);
            try testing.expectApproxEqAbs(taken, try placedArea(&swapped, place, height), PARALLEL_AREA_SLACK);
            try testing.expectApproxEqAbs(NOTCH_PLATE_AREA, left + taken, PARALLEL_AREA_SLACK);
            try expectProbe(&notched, place, probe, height, false);
            try expectProbe(&notch, place, probe, height, true);
        };
    };
}

/// Whether `solid`'s section at `height`, both placed by `place`, holds `probe`, as `want`.
fn expectProbe(solid: *const Body, place: Affine, probe: Vec2, height: f64, want: bool) !void {
    var moved = try turned(solid, place);
    defer moved.deinit();
    const p = place.point(.{ probe[0], probe[1], height });
    var sheet = try sliced(&moved, p[2]);
    defer sheet.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectEqual(want, try sketch_query.contains(&sheet, .{ p[0], p[1] }, 0, &diag));
}

/// Find ff's plate, as the fuzzer placed it.
fn ffPlate() !Body {
    var drawn = try helpers.boxAt(tolerance.Tolerance.fromZone(FF_ZONE), FF_PLATE[0], FF_PLATE[1]);
    defer drawn.deinit();
    return helpers.moved(&drawn, FF_PLATE_NUDGE);
}

test "slice: a plate less a hull whose corner the paves put on the plate's bottom edge, off the hull's face, keeps the plate (find ff)" {
    // Find ff: the hull's edge pierces the plate's side within the intersection tolerance
    // over its bottom, and the paves merge that corner onto the bottom's edge, 7.4e-5 off
    // the plane of the hull's sloping face (D28, within its gap). The plane crosses that
    // face's edges at points 5.4e-5 off its plane, and its trace on the face's plane runs
    // 1.6e-4 from them across a face 1.6e-4 wide there: the trace's middle lay outside the
    // face by its loops, the piece between the two crossings was dropped and the outline
    // left open, an empty section. A piece is kept by the middle of the piece the section
    // gives, between its two marks (`Section.middle`)
    var plate = try ffPlate();
    defer plate.deinit();
    var hull_body = try degeneracy.fuzzHullPlaced(&FF_HULL, vec.Z3, 0, null, FF_HULL_MOVE, FF_HULL_NUDGE);
    defer hull_body.deinit();
    var notched = try helpers.sound(&plate, &hull_body, .difference);
    defer notched.deinit();
    var sheet = try sliced(&notched, FF_HEIGHT);
    defer sheet.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expect(try sketch_query.contains(&sheet, FF_POINT, 0, &diag));
    try testing.expectEqual(@as(usize, 1), sheet.counts().faces);
    try testing.expectApproxEqAbs(FF_PLATE_AREA, try areaOf(&sheet), FF_AREA_SLACK);
}

test "slice: the family about ff, a plate less a hull whose corner the paves put on the plate's bottom edge, and the hull less the plate, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The plate less the hull's section is the plate's less the notch, the hull less the
    // plate's the hull's less the plate's footprint, the find's point in the first only and
    // the hull's point in the second only, and each section holds what its solid holds.
    // Before, the sloping face's piece was kept by its trace's middle, outside the face
    // where the face is narrower than its edges' crossings lie off the trace: the outline
    // open, the section empty. (The two operands' intersection, the notch, is a sliver whose
    // section the sketch refuses below the minimum feature size)
    var plate = try ffPlate();
    defer plate.deinit();
    for (FF_NUDGES) |nudge| {
        var hull_body = try degeneracy.fuzzHullPlaced(&FF_HULL, vec.Z3, 0, null, FF_HULL_MOVE, .{ FF_HULL_NUDGE[0], nudge, 0 });
        defer hull_body.deinit();
        var notched = try helpers.sound(&plate, &hull_body, .difference);
        defer notched.deinit();
        var bitten = try helpers.sound(&hull_body, &plate, .difference);
        defer bitten.deinit();
        for (FF_HEIGHTS) |height| {
            var whole = try sliced(&hull_body, height);
            defer whole.deinit();
            const hull_area = try areaOf(&whole);
            for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
                errdefer std.debug.print("nudged {e}, sliced at {d}, quarter turns {d}, mirrored {}, shifted {any}\n", .{ nudge, height, quarter, mirrored, shift });
                const place = placement(quarter, mirrored, shift);
                try testing.expectApproxEqAbs(FF_PLATE_AREA, try placedArea(&notched, place, height), FF_AREA_SLACK);
                try testing.expectApproxEqAbs(hull_area, try placedArea(&bitten, place, height), FF_AREA_SLACK);
                try expectProbe(&notched, place, FF_POINT, height, true);
                try expectProbe(&bitten, place, FF_POINT, height, false);
                try expectProbe(&notched, place, FF_HULL_POINT, height, false);
                try expectProbe(&bitten, place, FF_HULL_POINT, height, true);
            };
        }
    }
}

test "slice: a sheet's regions touching at a corner just under the plane, an arc leaving it, extruded and stood up, keeps the material by the corner (find fv)" {
    // Find fv: the corner 9.8e-6 under the plane is on it, and the faces of the two solids
    // touching along its ruling give two bounds there that cancel. The arc rising from it
    // at 35° crosses the plane 1.7e-5 from the corner, past the zone: that crossing was
    // another mark on the arc's cylinder and its cap, and the cylinder's sliver between
    // the crossing and the ruling a third bound, the material from the corner to the
    // regions' far sides lost. A curved edge's root in its on-plane end's contact is that
    // end (`Section.cutBy`), as a straight edge's is
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try test_bodies.ringSheet(talloc.allocator(), tol, &FV_RINGS, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, FV_EXTRUSION }, .{}, &diag);
    defer solid.deinit();
    var lying = try turned(&solid, Affine.rotate(vec.X3, PI / 2.0));
    defer lying.deinit();
    try oracle.expectSliced(&lying);
    var index = try FaceIndex.build(talloc.allocator(), &lying, &diag);
    defer index.deinit(talloc.allocator());
    const z = index.box.min[2] + oracle.SLICE_AT * index.box.size()[2];
    var cut = try sliced(&lying, z);
    defer cut.deinit();
    try testing.expect(try sketch_query.contains(&cut, FV_POINT, 0, &diag));
}

/// The family about fv's sheet: the region left of the corner, and with `touching` the
/// one right of it, for an arc leaving the corner `slope` degrees over the horizontal.
fn cornerSheet(slope: f64, touching: bool) !Body {
    return offCornerSheet(slope, 0, touching);
}

/// `cornerSheet` with its arc's circle moved `off` along the radius through the corner,
/// away from it: the corner `off` outside the circle (inside, negative), within the zone,
/// as an outline's arc may end.
fn offCornerSheet(slope: f64, off: f64, touching: bool) !Body {
    const lean = slope * PI / 180.0;
    // The arc's centre under the corner, its radius square to the arc's way out of it
    const centre: Vec2 = .{ -(CORNER_RADIUS + off) * @sin(lean), -(CORNER_RADIUS + off) * @cos(lean) };
    const end_angle = PI / 2.0 - lean + CORNER_SPAN * PI / 180.0;
    const top: Vec2 = .{ centre[0] + CORNER_RADIUS * @cos(end_angle), centre[1] + CORNER_RADIUS * @sin(end_angle) };
    const left = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = top, .arc = .{ .c = centre, .r = CORNER_RADIUS, .ccw = true } },
        .{ .a = top, .b = .{ CORNER_LEFT, top[1] } },
        .{ .a = .{ CORNER_LEFT, top[1] }, .b = CORNER_FOOT },
        .{ .a = CORNER_FOOT, .b = .{ 0, 0 } },
    };
    const fall = TOUCHING_SLOPE * PI / 180.0;
    const touching_centre: Vec2 = .{ -TOUCHING_RADIUS * @sin(fall), -TOUCHING_RADIUS * @cos(fall) };
    const start_angle = PI / 2.0 - fall - TOUCHING_SPAN * PI / 180.0;
    const low: Vec2 = .{ touching_centre[0] + TOUCHING_RADIUS * @cos(start_angle), touching_centre[1] + TOUCHING_RADIUS * @sin(start_angle) };
    const right = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = TOUCHING_TOP },
        .{ .a = TOUCHING_TOP, .b = low },
        .{ .a = low, .b = .{ 0, 0 }, .arc = .{ .c = touching_centre, .r = TOUCHING_RADIUS, .ccw = true } },
    };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const both = [_][]const primitives.OutlineEdge{ &left, &right };
    return primitives.outlines(talloc.allocator(), tol, if (touching) &both else both[0..1], &diag);
}

/// The width of the family's sheet at height `y` by the corner: from x = `CORNER_LEFT` to
/// the corner, or with `touching` to the right region's line down from `TOUCHING_TOP`.
fn cornerWidth(touching: bool, y: f64) f64 {
    if (!touching) return -CORNER_LEFT;
    const fall = TOUCHING_SLOPE * PI / 180.0;
    const start_angle = PI / 2.0 - fall - TOUCHING_SPAN * PI / 180.0;
    const low: Vec2 = .{ -TOUCHING_RADIUS * @sin(fall) + TOUCHING_RADIUS * @cos(start_angle), -TOUCHING_RADIUS * @cos(fall) + TOUCHING_RADIUS * @sin(start_angle) };
    const along = (TOUCHING_TOP[1] - y) / (TOUCHING_TOP[1] - low[1]);
    return TOUCHING_TOP[0] + along * (low[0] - TOUCHING_TOP[0]) - CORNER_LEFT;
}

test "slice: the family about fv, a sheet's corner where an arc leaves it, alone or touching another region, stood up, sliced by the corner, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // Each section holds what its solid holds (`oracle.expectSliceHolds`), its area is
    // the sheet's width at that height times the depth, and it holds a point of each region
    // beside the corner. Before, a corner within the zone of the plane and an arc crossing
    // the plane past the zone from it split the arc's faces there, a third bound by the
    // corner: material lost by the corner, or kept outside it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const stand = [_]Affine{ Affine.rotate(vec.X3, PI / 2.0), Affine.rotate(vec.Y3, -PI / 2.0).compose(&Affine.rotate(vec.Z3, -PI / 2.0)) };
    for (CORNER_SLOPES) |slope| for ([_]bool{ false, true }) |touching| {
        var sheet = try cornerSheet(slope, touching);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
        defer solid.deinit();
        for (CORNER_HEIGHTS) |height| for (stand, 0..) |up, way| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("arc at {d} degrees, touching {}, sliced {e} from the corner, stood up {d}, quarter turns {d}, mirrored {}, shifted {any}\n", .{ slope, touching, height, way, quarter, mirrored, shift });
            const place = placement(quarter, mirrored, shift).compose(&up);
            var moved = try turned(&solid, place);
            defer moved.deinit();
            const z = place.point(.{ 0, height, 0 })[2];
            var cut = try sliced(&moved, z);
            defer cut.deinit();
            var index = try FaceIndex.build(talloc.allocator(), &moved, &diag);
            defer index.deinit(talloc.allocator());
            try oracle.expectSliceHolds(&moved, &index, &cut, z, &diag);
            try testing.expectApproxEqAbs(cornerWidth(touching, height) * CORNER_DEPTH, try areaOf(&cut), CORNER_AREA_SLACK);
            for ([_]f64{ -CORNER_PROBE_OFFSET, CORNER_PROBE_OFFSET }) |x| {
                if (x > 0 and !touching) continue;
                const p = place.point(.{ x, height, CORNER_DEPTH / 2.0 });
                try testing.expect(try sketch_query.contains(&cut, .{ p[0], p[1] }, 0, &diag));
            }
        };
    };
}

/// `solid` placed by `place` and sliced `height` over the corner (the sheet's y, stood
/// up): made, valid, and holding what the solid holds (`oracle.expectSliceHolds`). Its area.
fn cornerSliceArea(solid: *const Body, place: Affine, height: f64) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var moved = try turned(solid, place);
    defer moved.deinit();
    const z = place.point(.{ 0, height, 0 })[2];
    var cut = try sliced(&moved, z);
    defer cut.deinit();
    var index = try FaceIndex.build(talloc.allocator(), &moved, &diag);
    defer index.deinit(talloc.allocator());
    try oracle.expectSliceHolds(&moved, &index, &cut, z, &diag);
    return areaOf(&cut);
}

/// `cornerSliceArea`, the area said by the oracle alone.
fn expectCornerSlice(solid: *const Body, place: Affine, height: f64) !void {
    _ = try cornerSliceArea(solid, place, height);
}

test "slice: an arc ending off its circle by the corner, the corner past the zone from the plane and the arc's end within it, crosses where its vertex says (the one-question audit)" {
    // The arc's end, on its circle 5.6e-6 over the corner, lies 8.4e-6 under the plane
    // 1.4e-5 over the corner: by the curve's end the arc crossed the plane at the corner,
    // while the corner, off the plane, made its other edge cross 1.4e-5 from it, and the
    // section's outline was left open (`loop_not_closed`). An end is on the plane by its
    // vertex alone (`Section.sideOf`, `Section.cutBy`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try offCornerSheet(OFF_CORNER_FIND.slope, OFF_CORNER_FIND.off, false);
    defer sheet.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
    defer solid.deinit();
    try expectCornerSlice(&solid, Affine.rotate(vec.X3, PI / 2.0), OFF_CORNER_FIND.height);
}

test "slice: the family about an arc ending off its circle by the corner, alone or touching another region, sliced where the corner and the arc's end lie either side of the zone, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const up = Affine.rotate(vec.X3, PI / 2.0);
    for (OFF_CORNER_SLOPES) |slope| for (OFF_CORNER_OFFSETS) |off| for ([_]bool{ false, true }) |touching| {
        var sheet = try offCornerSheet(slope, off, touching);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
        defer solid.deinit();
        // On the side of the corner the arc's end lies: over it when the corner lies
        // inside the circle
        const side: f64 = if (off < 0) 1 else -1;
        for (OFF_CORNER_HEIGHTS) |height| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("arc at {d} degrees {e} off the corner, touching {}, sliced {e} from it, quarter turns {d}, mirrored {}, shifted {any}\n", .{ slope, off, touching, side * height, quarter, mirrored, shift });
            try expectCornerSlice(&solid, placement(quarter, mirrored, shift).compose(&up), side * height);
        };
    };
}

test "slice: an arc leaving the corner at its crown, the crown within the zone of the plane and the corner past it, leaves the plane with the corner (the one-question audit, the crown case)" {
    // The corner 3e-6 outside the arc's circle, at its crown, sliced 1.1e-5 under the
    // corner: the crown 8e-6 over the plane was a touch of the arc and of the cylinder it
    // swept, along their edge at the corner, while the corner was off the plane and its
    // other edge crossed it 1.1e-5 from it, and the outline was left open. The corner's
    // verdict overrules the touch at its end (`Section.cutBy`): the arc and
    // the cylinder cross the plane where they do, 5.7e-3 from the corner (Leo, 2026-12-11)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try offCornerSheet(0, CROWN_CORNER_OFF, false);
    defer sheet.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
    defer solid.deinit();
    try expectCornerSlice(&solid, Affine.rotate(vec.X3, PI / 2.0), CROWN_CORNER_HEIGHTS[0]);
}

test "slice: the family about an arc leaving the corner at its crown, alone or touching another region, sliced where the crown is within the zone of the plane and the corner past it, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const up = Affine.rotate(vec.X3, PI / 2.0);
    for ([_]bool{ false, true }) |touching| {
        var sheet = try offCornerSheet(0, CROWN_CORNER_OFF, touching);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
        defer solid.deinit();
        for (CROWN_CORNER_HEIGHTS) |height| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("touching {}, sliced {e} from the corner, quarter turns {d}, mirrored {}, shifted {any}\n", .{ touching, height, quarter, mirrored, shift });
            try expectCornerSlice(&solid, placement(quarter, mirrored, shift).compose(&up), height);
        };
    }
}

test "slice: an arc leaving the corner at its crown, the corner within the zone of the plane and the crown past it, closes its outline, turned, mirrored and moved far (find le's review)" {
    // The corner 6e-6 inside the arc's circle on the plane 5e-6 under it, the crown 1.1e-5
    // over it: the arc and the cylinder it swept cross the plane 6.6e-3 from the corner,
    // the corner on the plane besides (`Section.cutBy`; that crossing itself is
    // `curve_surface_test`'s)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const up = Affine.rotate(vec.X3, PI / 2.0);
    for ([_]bool{ false, true }) |touching| {
        var sheet = try offCornerSheet(0, CROWN_INSIDE_OFF, touching);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
        defer solid.deinit();
        for (CROWN_INSIDE_HEIGHTS) |height| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("touching {}, sliced {e} from the corner, quarter turns {d}, mirrored {}, shifted {any}\n", .{ touching, height, quarter, mirrored, shift });
            // The arc's region only touches the plane at the corner; the other's is as wide
            // as at any height by it
            const want = if (touching) (cornerWidth(true, height) + CORNER_LEFT) * CORNER_DEPTH else 0;
            try testing.expectApproxEqAbs(want, try cornerSliceArea(&solid, placement(quarter, mirrored, shift).compose(&up), height), CORNER_AREA_SLACK);
        };
    }
}

test "slice: a lying cylinder and its end arcs touch the plane at a corner their crown is at, the corner on the plane and the crown the zone from it to rounding at the far centre (find le's class)" {
    // The corner is on the plane by the solid's own coordinates (`Section.sideOf`); asked
    // again at the circle centre's, 1e4 off, the crown was the zone from the plane to
    // rounding, and the slice refused `at_tolerance`, by the arc and by the cylinder
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const centre: Vec2 = .{ 0, -FAR_CROWN_RADIUS };
    const top: Vec2 = .{ CORNER_LEFT, @sqrt(FAR_CROWN_RADIUS * FAR_CROWN_RADIUS - CORNER_LEFT * CORNER_LEFT) - FAR_CROWN_RADIUS };
    const outline = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = top, .arc = .{ .c = centre, .r = FAR_CROWN_RADIUS, .ccw = true } },
        .{ .a = top, .b = CORNER_FOOT },
        .{ .a = CORNER_FOOT, .b = .{ 0, 0 } },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, CORNER_DEPTH }, .{}, &diag);
    defer solid.deinit();
    const up = Affine.rotate(vec.X3, PI / 2.0);
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ quarter, mirrored });
        // Touched there: nothing over the plane but within the zone of it
        try testing.expectApproxEqAbs(0, try cornerSliceArea(&solid, placement(quarter, mirrored, vec.ZERO3).compose(&up), -(tol.zone - FAR_CROWN_SHORT)), CORNER_AREA_SLACK);
    };
}

test "slice: the family about a step whose bottom leaves its edge on the plane at the angular tolerance to rounding, read both ways, turned, mirrored and moved far" {
    talloc.begin();
    defer talloc.end();
    // The bottom at the angular tolerance's own angle to the plane (1 − cos of it the
    // tolerance, and a hair either way within D27's band) bounds alike by its slope and by
    // its vertices: rising, the left half; falling, nothing beside the wall's bound. Before,
    // the slice was refused at_tolerance in every frame, whatever the bottom gave
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (BAND_ANGLES) |angle| for ([_]f64{ 1, -1 }) |way| {
        const c = 1 - angle;
        const slope = way * @sqrt(1 - c * c) / c;
        var profile = try primitives.polygon(talloc.allocator(), tol, &.{ .{ -1, -1 }, .{ 0, -1 }, .{ 0, 0 }, .{ 1, slope }, .{ 1, 1 }, .{ -1, 1 } }, &diag);
        defer profile.deinit();
        var prism = try sweep.extrude(talloc.allocator(), &profile, .{ 0, 0, STEP_DEPTH }, .{}, &diag);
        defer prism.deinit();
        // The profile's y up
        var step = try turned(&prism, Affine.rotate(vec.X3, PI / 2.0));
        defer step.deinit();
        const want: f64 = if (slope > 0) 1 else 2;
        for (BAND_STEP_HEIGHTS) |height| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| {
            errdefer std.debug.print("1 - cos {e}, slope {e}, sliced {e} about the edge, quarter turns {d}, mirrored {}, shifted {any}\n", .{ angle, slope, height, quarter, mirrored, shift });
            try testing.expectApproxEqAbs(want, try placedArea(&step, placement(quarter, mirrored, shift), height), PARALLEL_AREA_SLACK);
        };
    };
}

/// A slice's outcome: its counts, or the refusal's finding.
const SliceOutcome = union(enum) { made: [2]usize, refused: diagnostics.Code };

fn sliceOutcome(body: *const Body, height: f64) !SliceOutcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = section.slice(talloc.allocator(), body, height, .{}, &diag) catch |err| switch (err) {
        error.Degenerate, error.InvalidInput => return .{ .refused = diag.first().?.code },
        else => return err,
    };
    defer sheet.deinit();
    return .{ .made = .{ sheet.counts().faces, sheet.counts().edges } };
}

test "slice: a keel's strip the zone wide to past rounding is decided at the solid's coordinates' size, moved up z, turned and mirrored as in place or refused" {
    talloc.begin();
    defer talloc.end();
    // The class-A sweep (2026-11-29): the overlay took the section's bands at its points'
    // (x, y) alone, though every point is computed among the solid's coordinates, z among
    // them (an edge's crossing by its ends' heights). Up the z axis the crossings move by
    // that rounding while the band stayed at (x, y)'s: a strip the zone and 1e-12 wide,
    // 3.6e6 up, was welded across (an empty section) where in place its corners were kept
    // (`edge_too_short`), and one 1e-12 under the zone wide, 3e5 up, kept where in place
    // it was welded. Moved up or turned, as in place or refused at the tolerance
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KEEL_SLOPES) |slope| for (KEEL_WIDTHS) |width| {
        // The height over the bottom edge where the strip is the zone and `width` wide
        const over = (tol.zone + width) / (2 * slope);
        const points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -slope, 1 }, .{ 0, slope, 1 }, .{ 1, -slope, 1 }, .{ 1, slope, 1 } };
        var keel = try hull.hull(talloc.allocator(), tol, &points, &diag);
        defer keel.deinit();
        const plain = try sliceOutcome(&keel, over);
        for (KEEL_RISES) |rise| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("slope {e}, width {e} past the zone, risen {e}, quarter turns {d}, mirrored {}: in place {any}\n", .{ slope, width, rise, quarter, mirrored, plain });
            var place = Affine.translate(.{ 0, 0, rise }).compose(&Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * PI / 2.0));
            if (mirrored) place = place.compose(&Affine.mirror(vec.X3));
            var moved = try turned(&keel, place);
            defer moved.deinit();
            const outcome = try sliceOutcome(&moved, rise + over);
            if (outcome == .refused and outcome.refused == .at_tolerance) continue;
            try testing.expectEqualDeep(plain, outcome);
        };
    };
}

test "slice: a face whose trace is a whole circle, with no mark or one, is cut in its disc: a sphere turned about x over its seam and across it, turned, mirrored and moved far (audit C1)" {
    // A face whose trace circle meets none of its edges, or only its seam, is run as one
    // piece from its mark round to it (or from 0 to 2π), in two halves: each half's way was
    // decided at its own middle, a quarter turn from where the face's direction was taken,
    // the dot product a rounding, and the halves ran against each other: a sphere turned
    // 0.4, 0.5, 1 or 2 rad about x, sliced at ±4.9, was refused `loop_not_closed`. One way
    // for the whole piece (`Section.circleChain`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ball = try primitives.sphere(talloc.allocator(), tol, WHOLE_RADIUS, &diag);
    defer ball.deinit();
    for (WHOLE_TURNS) |a| {
        var lying = try turned(&ball, Affine.rotate(vec.X3, a));
        defer lying.deinit();
        for (WHOLE_MOVES, 0..) |move, m| {
            var moved = try turned(&lying, move);
            defer moved.deinit();
            for (WHOLE_HEIGHTS) |h| {
                errdefer std.debug.print("turned {d} about x, move {d}, at {d}\n", .{ a, m, h });
                try expectSection(&moved, h, PI * (WHOLE_RADIUS * WHOLE_RADIUS - h * h), 1);
            }
        }
    }
}

test "slice: a lying cylinder tilted within the zone over its length is cut where both its ends cross, nothing where neither does, refused where one does; turned, mirrored and moved far (audit C2)" {
    talloc.begin();
    defer talloc.end();
    // `planeCylinder` took a cylinder tilted so that no point moves past the zone as lying
    // in the plane and decided touch or cross once, at its frame's origin, while each end
    // arc decided at its own height: one end touched, the other crossed, and the outline
    // was left open (`loop_not_closed`), tilt 8e-7 and the plane 4e-6 under the top at the
    // near end. Decided at the face's region's two ends along the axis: both crossing, the
    // quadrilateral between the end arcs' crossings; neither, nothing; one, refused
    // `below_feature_size` (the plane crosses the face along part of it)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, TILT_RADIUS, TILT_LENGTH, false, &diag);
    defer cyl.deinit();
    for (TILT_TILTS) |tilt| {
        var lying = try turned(&cyl, Affine.rotate(vec.X3, PI / 2.0 - tilt));
        defer lying.deinit();
        for (TILT_MOVES, 0..) |placed, m| {
            var moved = try turned(&lying, placed.move);
            defer moved.deinit();
            for (TILT_DEPTHS) |depth| for ([_]f64{ 1, -1 }) |side| {
                errdefer std.debug.print("tilt {e}, move {d}, {e} inside the crown on side {d}\n", .{ tilt, m, depth, side });
                // The crown's depth under the plane at the near end and the far one
                const ends = [2]f64{ depth, depth + side * TILT_LENGTH * tilt };
                const crosses = [2]bool{ ends[0] > tol.zone, ends[1] > tol.zone };
                const z = side * (TILT_RADIUS - depth) * @as(f64, if (placed.flips) -1 else 1);
                var d2 = Diagnostics.init(talloc.allocator());
                defer d2.deinit();
                var sheet = section.slice(talloc.allocator(), &moved, z, .{}, &d2) catch |e| {
                    try testing.expectEqual(error.Degenerate, e);
                    // Refused where one end crosses and the other does not
                    try testing.expectEqual(diagnostics.Code.below_feature_size, d2.first().?.code);
                    try testing.expect(crosses[0] != crosses[1]);
                    continue;
                };
                sheet.deinit();
                try testing.expect(crosses[0] == crosses[1]);
                if (!crosses[0]) {
                    try expectSection(&moved, z, 0, 0);
                } else {
                    // The end arcs' chords, `TILT_LENGTH` apart along the axis
                    var w: [2]f64 = undefined;
                    for (ends, &w) |d, *width| width.* = 2 * @sqrt(2 * TILT_RADIUS * d - d * d);
                    var cut = try sliced(&moved, z);
                    defer cut.deinit();
                    try testing.expectEqual(@as(usize, 1), cut.counts().faces);
                    try testing.expectApproxEqRel(TILT_LENGTH * @cos(tilt) * (w[0] + w[1]) / 2, try areaOf(&cut), TILT_AREA_SLACK);
                }
            };
        }
    }
}

test "slice: a cone sliced near its apex touches it within the zone of the apex's height and is cut in its disc past it, whichever way it is turned, mirrored or moved (audit C4)" {
    // `planeCone` took the apex as touched where the trace's radius was within the zone,
    // while the apex vertex lay on the plane by its height (`sideOf`, D27's band): for a
    // flat cone the two differ tenfold, the apex on the plane and the trace a circle past
    // the zone, the face's only marks the apex, and the section was empty, open or its arcs
    // off their circle by the cone's turn about its axis. One decision, by the apex's height
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cone = try primitives.cone(talloc.allocator(), tol, APEX_RADIUS, 0, APEX_HEIGHT, false, &diag);
    defer cone.deinit();
    for (APEX_MOVES, 0..) |placed, m| {
        var moved = try turned(&cone, placed.move);
        defer moved.deinit();
        for (APEX_DEPTHS) |depth| {
            errdefer std.debug.print("move {d}, {e} under the apex\n", .{ m, depth });
            const z = (APEX_HEIGHT - depth) * @as(f64, if (placed.flips) -1 else 1);
            if (depth <= tol.zone) {
                try expectSection(&moved, z, 0, 0);
                continue;
            }
            const r = APEX_RADIUS / APEX_HEIGHT * depth;
            var cut = try sliced(&moved, z);
            defer cut.deinit();
            try testing.expectEqual(@as(usize, 1), cut.counts().faces);
            try testing.expectApproxEqRel(PI * r * r, try areaOf(&cut), APEX_AREA_SLACK);
        }
        // The apex the zone from the plane to rounding: refused or decided; a thousandth
        // of the zone either way, past the band 3e5 out, decided
        for (CROWN_ROUNDINGS) |roundings| {
            const z = (APEX_HEIGHT - tol.zone * (1 + roundings * 1e-11)) * @as(f64, if (placed.flips) -1 else 1);
            var d2 = Diagnostics.init(talloc.allocator());
            defer d2.deinit();
            var cut = section.slice(talloc.allocator(), &moved, z, .{}, &d2) catch |e| {
                try testing.expectEqual(error.Degenerate, e);
                try testing.expectEqual(diagnostics.Code.at_tolerance, d2.first().?.code);
                continue;
            };
            cut.deinit();
        }
        for ([_]f64{ 1 - 1e-3, 1 + 1e-3 }) |share| {
            errdefer std.debug.print("move {d}, {d} of the zone under the apex\n", .{ m, share });
            var cut = try sliced(&moved, (APEX_HEIGHT - tol.zone * share) * @as(f64, if (placed.flips) -1 else 1));
            defer cut.deinit();
            try testing.expectEqual(@as(usize, if (share < 1) 0 else 1), cut.counts().faces);
        }
    }
}

test "slice: a torus whose inner circle's radius is under the zone is cut in its ring, or refused for its short edges, never left open; turned, mirrored and moved far (audit C10)" {
    talloc.begin();
    defer talloc.end();
    // `planeTorus` dropped an inner circle of radius within the zone, while the tube's edges
    // crossed the plane there, marks the outer circle took: a torus of radius 1 + 9e-6 and
    // tube 1 sliced at 1e-3 (inner circle 9.5e-6) was refused `loop_not_closed`. The inner
    // circle is the trace wherever the tube is crossed (`crown`), however small. In place
    // the exact ring; moved, the ring or the sheet's refusal of an edge under the minimum
    // feature size (the hole's circle, under it across, is cut in more arcs turned about
    // z: a separate rule, the sheet's, not this decision)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (NARROW_GAPS) |gap| {
        // A hole that narrow is refused by its maker (td): made at a tolerance it is no feature
        // too small for, then read at the slice's
        var ring = try primitives.torus(talloc.allocator(), @TypeOf(tol).fromZone(tol.zone / 10), 1 + gap, 1, &diag);
        defer ring.deinit();
        ring.tol = tol;
        for (CROWN_MOVES, 0..) |move, m| {
            var moved = try turned(&ring, move);
            defer moved.deinit();
            for (NARROW_HEIGHTS) |h| for ([_]f64{ h, -h }) |z| {
                errdefer std.debug.print("gap {e}, move {d}, at {d}\n", .{ gap, m, z });
                const s = @sqrt(1 - h * h);
                const outer = 1 + gap + s;
                const inner = 1 + gap - s;
                var d2 = Diagnostics.init(talloc.allocator());
                defer d2.deinit();
                var cut = section.slice(talloc.allocator(), &moved, z, .{}, &d2) catch |e| {
                    try testing.expect(m != 0);
                    try testing.expectEqual(error.Degenerate, e);
                    try testing.expectEqual(diagnostics.Code.below_feature_size, d2.first().?.code);
                    continue;
                };
                cut.deinit();
                try expectSection(&moved, z, PI * (outer * outer - inner * inner), 1);
            };
        }
    }
}

test "slice: a lying cylinder tilted within the zone over its length has the same section however it is turned about z (the audit of 2026-12-06, batch 4's open item)" {
    talloc.begin();
    defer talloc.end();
    // The judgement of a cylinder lying in the plane took the face's box in the world's
    // axes, which grows as the body is turned: tilted 8e-7, the cylinder was cut in two
    // lines in place and refused as an ellipse turned 0.3 about z. Its box in its own frame
    // is the same in every turn (`surface_surface.ownExtent`), and so is the outcome
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cyl = try primitives.cylinder(talloc.allocator(), tol, TILT_RADIUS, TILT_LENGTH, false, &diag);
    defer cyl.deinit();
    for (TILT_TILTS) |tilt| {
        var lying = try turned(&cyl, Affine.rotate(vec.X3, PI / 2.0 - tilt));
        defer lying.deinit();
        for (TILT_DEPTHS) |depth| for ([_]f64{ 1, -1 }) |side| {
            const z = side * (TILT_RADIUS - depth);
            const want = try tiltOutcome(&lying, z);
            for (TILT_TURNS) |turn| for ([_]bool{ false, true }) |mirror| {
                errdefer std.debug.print("tilt {e}, {e} inside the crown on side {d}, turned {d}, mirrored {}\n", .{ tilt, depth, side, turn, mirror });
                const move = if (mirror) Affine.rotate(vec.Z3, turn).compose(&Affine.mirror(vec.Y3)) else Affine.rotate(vec.Z3, turn);
                var moved = try turned(&lying, move);
                defer moved.deinit();
                const got = try tiltOutcome(&moved, z);
                try testing.expectEqual(want.code, got.code);
                try testing.expectApproxEqRel(want.area, got.area, TILT_AREA_SLACK);
            };
        };
    }
}

test "slice: a wheel lying in the plane within the zone over its length is cut however wide it is, turned or mirrored" {
    // Read over how far apart its points can be, its diameter and all, a wheel whose ends were a
    // quarter of the zone apart in height was refused as an ellipse. Moved along its axis a
    // cylinder is itself, so only the ends' heights tell (`surface_surface.inPlane`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (WHEELS) |size| {
        const r, const long = size;
        var wheel = try primitives.cylinder(talloc.allocator(), tol, r, long, false, &diag);
        defer wheel.deinit();
        for (WHEEL_TILTS) |zones| for (TILT_TURNS) |turn| for ([_]bool{ false, true }) |mirror| for (WHEEL_HEIGHTS) |height| {
            errdefer std.debug.print("radius {d}, length {d}, its ends {d} zones apart, turned {d}, mirrored {}, at {d} radii\n", .{ r, long, zones, turn, mirror, height });
            const tilt = std.math.asin(zones * tol.zone / long);
            const move = if (mirror) Affine.rotate(vec.Z3, turn).compose(&Affine.mirror(vec.Y3)) else Affine.rotate(vec.Z3, turn);
            var moved = try turned(&wheel, move.compose(&Affine.rotate(vec.X3, PI / 2.0 - tilt)));
            defer moved.deinit();
            const z = height * r;
            const got = try tiltOutcome(&moved, z);
            try testing.expectEqual(@as(?diagnostics.Code, if (zones > 1) .not_implemented else null), got.code);
            if (zones > 1) continue;
            // As wide at each end as the end's circle is at the plane's height
            var width: f64 = 0;
            for ([_]f64{ 0, long * @sin(tilt) }) |up| {
                const over = (z - up) / @cos(tilt);
                width += @sqrt((r - over) * (r + over));
            }
            try testing.expectApproxEqRel(width * long / @cos(tilt), got.area, TILT_AREA_SLACK);
        };
    }
}

test "slice: a face's axis tilted by the zone over the face, from the plane or its normal, to rounding, is refused, and past the band cut or not, alike in every frame (find lq)" {
    // Compared with the zone alone, a tilt at it was within it or past it by how the frame's sines
    // rounded: a cylinder was cut in lines in one frame and in an ellipse, refused
    // `not_implemented`, in another
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cylinder = try primitives.cylinder(talloc.allocator(), tol, TILT_RADIUS, TILT_LENGTH, false, &diag);
    defer cylinder.deinit();
    var cone = try primitives.cone(talloc.allocator(), tol, TILT_RADIUS, 1, TILT_LENGTH, false, &diag);
    defer cone.deinit();
    var torus = try primitives.torus(talloc.allocator(), tol, TILT_LENGTH, TILT_RADIUS, &diag);
    defer torus.deinit();
    const Case = struct { solid: *const Body, z: f64, size: f64, lying: bool = false };
    for ([_]Case{
        .{ .solid = &cylinder, .z = 0.5 * TILT_LENGTH, .size = TILT_ROUND_SIZE },
        .{ .solid = &cylinder, .z = 0.5 * TILT_RADIUS, .size = TILT_LENGTH, .lying = true },
        .{ .solid = &cone, .z = 0.5 * TILT_LENGTH, .size = TILT_ROUND_SIZE },
        .{ .solid = &torus, .z = 0.5 * TILT_RADIUS, .size = TILT_RING_SIZE },
    }, 0..) |case, which| for ([_]f64{ -3, 0, 3 }) |share| for (TILT_TURNS) |turn| for ([_]bool{ false, true }) |mirror| {
        errdefer std.debug.print("case {d}, {d} bands past the zone, turned {d}, mirrored {}\n", .{ which, share, turn, mirror });
        const angle = (tol.zone + share * canonical.roundingAt(TILT_ROUND_SIZE)) / case.size;
        const stand = Affine.rotate(vec.X3, if (case.lying) angle + PI / 2.0 else angle);
        const move = if (mirror) Affine.rotate(vec.Z3, turn).compose(&Affine.mirror(vec.Y3)) else Affine.rotate(vec.Z3, turn);
        var moved = try turned(case.solid, move.compose(&stand));
        defer moved.deinit();
        const got = try tiltOutcome(&moved, case.z);
        const want: ?diagnostics.Code = if (share < 0) null else if (share > 0) .not_implemented else .at_tolerance;
        try testing.expectEqual(want, got.code);
    };
}

test "slice: a leaning ring is cut or not by how far apart its points are, wherever its seams are (find ms)" {
    // Read over the largest of its faces, a ring in halves was cut where the same ring in thirds
    // was refused, and the other way about by the angle its tube was drawn from
    talloc.begin();
    defer talloc.end();
    for (RING_PARTS) |parts| for (RING_STARTS) |start| {
        var outline: [RING_PARTS[RING_PARTS.len - 1]]primitives.OutlineEdge = undefined;
        const center: Vec2 = .{ TILT_LENGTH, 0 };
        for (outline[0..parts], 0..) |*e, i| {
            var ends: [2]Vec2 = undefined;
            for (&ends, 0..) |*end, k| {
                const angle = start + 2 * PI * @as(f64, @floatFromInt((i + k) % parts)) / @as(f64, @floatFromInt(parts));
                end.* = .{ center[0] + TILT_RADIUS * @cos(angle), TILT_RADIUS * @sin(angle) };
            }
            e.* = .{ .a = ends[0], .b = ends[1], .arc = .{ .c = center, .r = TILT_RADIUS, .ccw = true } };
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{outline[0..parts]}, &diag);
        defer sheet.deinit();
        var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer ring.deinit();
        for (RING_LEANS) |lean| {
            errdefer std.debug.print("{d} parts from {d}, leaning {d} of the zone\n", .{ parts, start, lean });
            var leaning = try turned(&ring, Affine.rotate(vec.X3, PI / 2.0 + lean * tol.zone / TILT_RING_SIZE));
            defer leaning.deinit();
            const got = try tiltOutcome(&leaning, 0.5 * TILT_RADIUS);
            try testing.expectEqual(@as(?diagnostics.Code, if (lean < 1) null else .not_implemented), got.code);
        }
    };
}

/// A slice's outcome: the section's area, or the code it was refused with.
fn tiltOutcome(body: *const Body, z: f64) !struct { area: f64 = 0, code: ?diagnostics.Code = null } {
    var d2 = Diagnostics.init(talloc.allocator());
    defer d2.deinit();
    var sheet = section.slice(talloc.allocator(), body, z, .{}, &d2) catch return .{ .code = d2.first().?.code };
    defer sheet.deinit();
    return .{ .area = if (sheet.isEmpty()) 0 else try areaOf(&sheet) };
}

test "slice: a circle cut whole from a cone or a torus is two halves at the sheet's seam, made alike however the solid is turned, mirrored or moved (the audit of 2026-12-06, batch 4's open item)" {
    // The sheet kept the vertices a whole circle came with, the solid's seams' crossings and
    // the overlay's cuts, and merged arcs down to whichever two its walk ended at: a quarter
    // turn apart or one a hair from the seam, its short arc refused `edge_too_short` at one
    // turn and made at another. A whole circle is now its two halves at the seam
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cone = try primitives.cone(talloc.allocator(), tol, 1, 0, 1, false, &diag);
    defer cone.deinit();
    for (CIRCLE_MOVES, 0..) |move, m| {
        var moved = try turned(&cone, move);
        defer moved.deinit();
        for (CIRCLE_DEPTHS) |depth| {
            errdefer std.debug.print("cone, move {d}, {e} under the apex\n", .{ m, depth });
            var cut = try sliced(&moved, 1 - depth);
            defer cut.deinit();
            try testing.expectEqual(@as(usize, 1), cut.counts().faces);
            try testing.expectEqual(@as(usize, 2), cut.counts().edges);
            try testing.expectApproxEqRel(PI * depth * depth, try areaOf(&cut), APEX_AREA_SLACK);
        }
    }
    for (CIRCLE_HOLES) |hole| {
        var ring = try primitives.torus(talloc.allocator(), tol, 1 + hole, 1, &diag);
        defer ring.deinit();
        const s = @sqrt(1 - CIRCLE_TORUS_HEIGHT * CIRCLE_TORUS_HEIGHT);
        const outer = 1 + hole + s;
        const inner = 1 + hole - s;
        for (CIRCLE_MOVES, 0..) |move, m| {
            var moved = try turned(&ring, move);
            defer moved.deinit();
            for ([_]f64{ CIRCLE_TORUS_HEIGHT, -CIRCLE_TORUS_HEIGHT }) |z| {
                errdefer std.debug.print("torus, hole {e}, move {d}, at {d}\n", .{ hole, m, z });
                var cut = try sliced(&moved, z);
                defer cut.deinit();
                try testing.expectEqual(@as(usize, 1), cut.counts().faces);
                try testing.expectEqual(@as(usize, 4), cut.counts().edges);
                try testing.expectApproxEqRel(PI * (outer * outer - inner * inner), try areaOf(&cut), APEX_AREA_SLACK);
            }
        }
    }
}

test "slice: a plate's bottom on one side of the plane, its front edge and a hole's corners within the zone of it, has no trace, turned, mirrored and moved far (find it)" {
    talloc.begin();
    defer talloc.end();
    // Find it: a sliver's bottom 1e-6 rad off the plane, its front edge and a hole's floor
    // within the zone over it and its back under it. The bottom meets the plane only along
    // its edges and at its vertices on it, but its trace lay 85 behind its front, the gaps
    // along it between the hole's corners and the front's ends were pieces, and the
    // outline was left open by 99. A planar face is traced only where its boundary crosses
    // the plane (`Section.face`). Here the bottom turned 1e-4 to 0.05 rad, the hole 2e-4
    // behind the front (before, left open: `loop_not_closed`), and past the angular
    // tolerance its edges on the plane bound by its vertices (`Section.risingEdges`);
    // flipped over, a top rising from them. The section is the plate less the hole, 1/cos
    // wide, to the strip the zone over the slope's sine the front's vertices move it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try helpers.boxAt(tol, HOLED_PLATE[0], HOLED_PLATE[1]);
    defer plate.deinit();
    var hole = try helpers.boxAt(tol, HOLED_HOLE[0], HOLED_HOLE[1]);
    defer hole.deinit();
    var holed = try helpers.sound(&plate, &hole, .difference);
    defer holed.deinit();
    const width = HOLED_PLATE[1][0] - HOLED_PLATE[0][0];
    const depth = HOLED_PLATE[1][1] - HOLED_PLATE[0][1];
    const hole_area = (HOLED_HOLE[1][0] - HOLED_HOLE[0][0]) * (HOLED_HOLE[1][1] - HOLED_HOLE[0][1]);
    for (HOLED_TURNS) |turn| {
        var tilted = try turned(&holed, Affine.rotateAbout(HOLED_PIVOT, vec.X3, turn));
        defer tilted.deinit();
        const want = (width * depth - hole_area) / @cos(turn);
        const slack = width * tol.zone / @sin(turn) + PARALLEL_AREA_SLACK;
        for (HOLED_HEIGHTS) |height| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (RIDGE_SHIFTS) |shift| for ([_]bool{ false, true }) |flipped| {
            errdefer std.debug.print("turned {e}, sliced {e} about the front edge, quarter turns {d}, mirrored {}, shifted {any}, flipped {}\n", .{ turn, height, quarter, mirrored, shift, flipped });
            var place = placement(quarter, mirrored, shift);
            if (flipped) place = place.compose(&Affine.mirror(vec.Z3));
            try testing.expectApproxEqAbs(want, try placedArea(&tilted, place, height), slack);
        };
    }
}

test "slice: a plate's bottom past the angular tolerance falling from its edges on the plane by its vertices, a hole's front floor edge among them, bounds nothing there, its wall the hole's side (find it's open case)" {
    // The open case of find it: the plate with a hole 2e-4 to 6e-4 behind its front edge,
    // turned 0.02 rad about that edge (past the angular tolerance, 1 − cos 2e-4 against
    // 1e-4), sliced 5e-6 under the edge. The front edge, 5e-6 over the plane, and the hole's
    // corners, 1e-6 over it and 7e-6 under it, lie on it by the zone; the bottom's back,
    // 0.02 under, under it. By its slope the bottom rose from the hole's
    // front floor edge toward the front, within the zone of the plane all the way, and its
    // bound cancelled the hole's front wall's: the outline was left open by 2 (by 6 before
    // find it's rule). Its zone over the slope's sine, 5e-4, spans the hole's floor: there
    // the slope says nothing (OCCT's near-parallel planes widen the tolerance to tol/sin a
    // for the same reason). The face's side is its vertices' (`Section.risingEdges`), on
    // and under: it falls from every edge on the plane, and the section is the plate less
    // the hole
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try helpers.boxAt(tol, HOLED_PLATE[0], HOLED_PLATE[1]);
    defer plate.deinit();
    var hole = try helpers.boxAt(tol, HOLED_HOLE[0], HOLED_HOLE[1]);
    defer hole.deinit();
    var holed = try helpers.sound(&plate, &hole, .difference);
    defer holed.deinit();
    var tilted = try turned(&holed, Affine.rotateAbout(HOLED_PIVOT, vec.X3, HOLED_STEEP_TURN));
    defer tilted.deinit();
    var cut = try sliced(&tilted, HOLED_STEEP_HEIGHT);
    defer cut.deinit();
    try testing.expectEqual(@as(usize, 1), cut.counts().faces);
    try testing.expectEqual(@as(usize, 2), cut.counts().loops);
    var index = try FaceIndex.build(talloc.allocator(), &tilted, &diag);
    defer index.deinit(talloc.allocator());
    try oracle.expectSliceHolds(&tilted, &index, &cut, HOLED_STEEP_HEIGHT, &diag);
    for (HOLED_PROBES) |probe| {
        errdefer std.debug.print("the probe {any}\n", .{probe.p});
        try testing.expectEqual(probe.inside, try sketch_query.contains(&cut, probe.p, 0, &diag));
    }
}

/// Find kn's union: a plate (`KN_PLATE`) and a block over it beside the plate's side
/// (`KN_BLOCK_X` by y from 1 to the side less each of `KN_GAPS`, up to `KN_BLOCK_TOP`), its
/// bottom each of `KN_UNDER` under the plate's top: within the intersection tolerance, so
/// the union bends the plate's top edge down through the block's bottom corners, the edge
/// still on the plate's own line. Sliced each of `KN_DEPTHS` under the block's bottom (its
/// corners on the plane by the zone; the plate's top edge's line two zones over the plane
/// and more from 1.5e-5 + 6e-6 on), in each of `KN_MOVES` (the find's two turns, about z
/// and about y, about the block's corner; mirrors, in z the plate's bottom edge bent up and
/// sliced just over the corners, the block under the plane; far out), either order. The block 9e-6 from the plate
/// and 1.8e-5 under its top (`KN_REFUSED`) is refused `edge_too_short` either order.
const KN_PLATE = [2]Vec3{ .{ 1, 3, 1.99995 }, .{ 3, 4, 2.00001 } };
const KN_BLOCK_X = [2]f64{ 1.98, 2.6 };
const KN_BLOCK_TOP: f64 = 2.00005;
const KN_GAPS = [_]f64{ 0, 5e-6, 9e-6 };
const KN_UNDER = [_]f64{ 1.2e-5, 1.5e-5, 1.8e-5 };
const KN_DEPTHS = [_]f64{ 3e-6, 6e-6, 9.9e-6 };
const KN_PIVOT = Vec3{ 1.98, 3, 2 };
/// The gap and the depth under the plate's top of the union refused (`KN_GAPS`, `KN_UNDER`).
const KN_REFUSED = [2]f64{ 9e-6, 1.8e-5 };
const KN_MOVES = [_]Affine{ Affine.identity, Affine.rotateAbout(KN_PIVOT, vec.Z3, 0.014142253477512098), Affine.rotateAbout(KN_PIVOT, vec.Y3, 1e-9), Affine.mirror(vec.X3), Affine.mirror(vec.Y3), Affine.mirror(vec.Z3), Affine.translate(.{ 1e4, -2e4, 0 }) };
/// The section's area against the plate's and the block's: the strip of the gap and the
/// plate's top edge bent down by the tolerance.
const KN_AREA_SLACK = 1e-4;

test "slice: the family about kn, a plate's top edge bent down through a block's bottom corners beside it, sliced under the corners within the zone, keeps the plate's bound along them (find kn)" {
    talloc.begin();
    defer talloc.end();
    // Find kn: the plate's top face, its edge along the block bent down 1.5e-5 to the
    // block's corners but on the plate's line, was passed by the section 9.9e-6 under the
    // corners by its box, the edges' curves' alone, more than two zones over the plane;
    // the corners lay on it, the block's side rose from the edge between them, and the
    // plate's top, which rises from it too, gave no bound to cancel it: the outline open
    // by the block's width (before, 180 of the 288 left open, `loop_not_closed`). A face's
    // box takes in its vertices (`bbox.faceBounds`). The section is the plate and the
    // block. The union of the block 9e-6 from the plate and 1.8e-5 under its top is
    // refused (`edge_too_short`), the plate's side's edge to the block's corner; every
    // other union is made
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try helpers.boxAt(tol, KN_PLATE[0], KN_PLATE[1]);
    defer plate.deinit();
    const plate_area = (KN_PLATE[1][0] - KN_PLATE[0][0]) * (KN_PLATE[1][1] - KN_PLATE[0][1]);
    var refused: usize = 0;
    for (KN_GAPS) |gap| for (KN_UNDER) |under| {
        const bottom = KN_PLATE[1][2] - under;
        var block = try helpers.boxAt(tol, .{ KN_BLOCK_X[0], 1, bottom }, .{ KN_BLOCK_X[1], KN_PLATE[0][1] - gap, KN_BLOCK_TOP });
        defer block.deinit();
        const want = plate_area + (KN_BLOCK_X[1] - KN_BLOCK_X[0]) * (KN_PLATE[0][1] - gap - 1);
        for ([_]bool{ false, true }) |swapped| {
            errdefer std.debug.print("gap {e}, under {e}, swapped {}\n", .{ gap, under, swapped });
            const operands = if (swapped) [2]*const Body{ &block, &plate } else [2]*const Body{ &plate, &block };
            if (gap == KN_REFUSED[0] and under == KN_REFUSED[1]) {
                try testing.expectError(error.TooSmallEdge, pipeline.boolean(talloc.allocator(), operands[0], operands[1], .@"union", .{}, &diag, null));
                try testing.expectEqual(diagnostics.Code.edge_too_short, diag.first().?.code);
                refused += 1;
                diag.clear();
                continue;
            }
            var joined = try pipeline.boolean(talloc.allocator(), operands[0], operands[1], .@"union", .{}, &diag, null);
            defer joined.deinit();
            for (KN_DEPTHS) |depth| for (KN_MOVES, 0..) |move, m| {
                errdefer std.debug.print("sliced {e} under the block, move {d}\n", .{ depth, m });
                // Mirrored in z the block lies under the plane, its top on it: the solid
                // just over the plane is the plate's alone
                const flipped = move.point(.{ 0, 0, 1 })[2] < 0;
                try testing.expectApproxEqAbs(if (flipped) plate_area else want, try placedArea(&joined, move, bottom - depth), KN_AREA_SLACK);
            };
        }
    };
    try testing.expectEqual(@as(usize, 2), refused);
}

test "slice: an edge's crossing of the plane is the same to the last bit whichever way the edge runs and however the solid is numbered (find kr's class)" {
    talloc.begin();
    defer talloc.end();
    // Interpolated from the edge's start, the crossings differ in their last bits
    var differ: usize = 0;
    for (SKEW_POINTS[0..SKEW_APEX]) |p| {
        const top = SKEW_POINTS[SKEW_APEX];
        const h0 = p[2] - SKEW_HEIGHT;
        const h1 = top[2] - SKEW_HEIGHT;
        const up = vec.lerp(p, top, h0 / (h0 - h1));
        const down = vec.lerp(top, p, h1 / (h1 - h0));
        differ += @intFromBool(up[0] != down[0] or up[1] != down[1]);
    }
    try testing.expect(differ > 0);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var reversed: [SKEW_TRIANGLES.len][3]u32 = undefined;
    for (&reversed, 0..) |*r, i| {
        const t = SKEW_TRIANGLES[SKEW_TRIANGLES.len - 1 - i];
        r.* = .{ t[1], t[2], t[0] };
    }
    var tetra = try primitives.polyhedron(talloc.allocator(), tol, &SKEW_POINTS, &SKEW_TRIANGLES, &diag);
    defer tetra.deinit();
    var other = try primitives.polyhedron(talloc.allocator(), tol, &SKEW_POINTS, &reversed, &diag);
    defer other.deinit();
    // Every edge of the one runs the other way in the other
    for (tetra.edges.items) |e| {
        const ends = [2]Vec3{ tetra.point(e.start), tetra.point(e.end) };
        for (other.edges.items) |o| {
            if (std.meta.eql(other.point(o.start), ends[0])) try testing.expect(!std.meta.eql(other.point(o.end), ends[1]));
        }
    }
    var sheet = try sliced(&tetra, SKEW_HEIGHT);
    defer sheet.deinit();
    const want = try test_renumber.sortedPoints(&sheet);
    defer talloc.allocator().free(want);
    try testing.expectEqual(@as(usize, SKEW_APEX), want.len);
    var bodies: [1 + SKEW_SEEDS]Body = undefined;
    bodies[0] = try other.clone(talloc.allocator());
    for (bodies[1..], 0..) |*b, seed| b.* = try test_renumber.renumberedChecked(if (seed % 2 == 0) &tetra else &other, seed, .geometric);
    defer for (&bodies) |*b| b.deinit();
    for (&bodies) |*b| {
        var got_sheet = try sliced(b, SKEW_HEIGHT);
        defer got_sheet.deinit();
        const got = try test_renumber.sortedPoints(&got_sheet);
        defer talloc.allocator().free(got);
        try testing.expectEqualSlices(Vec3, want, got);
    }
}

/// Find lk's family: planes within a few zones of a curve's crown and of the corners beside
/// it. The radii, the arc's two ends in reaches of the crown (`√(2·r·zone)` along it, where
/// the arc is the zone under it), how far outside the circle the first corner is, the
/// plane's height over the crown of an arc bulging up (under it of one bulging down), and
/// the moves each case takes one after another.
const LK_RADII = [_]f64{ 0.05, 2, 100, 1e4 };
const LK_ARCS = [_][2]f64{ .{ -1.2, 6 }, .{ -0.9, 6 }, .{ -1e-6, 6 }, .{ 0, 1.7 }, .{ 0.5, 6 }, .{ -0.95, 0.95 }, .{ -1.3, 1.1 } };
const LK_OFFS = [_]f64{ 0, -6e-6, 3e-6 };
const LK_PLANES = [_]f64{ -3e-5, -1.35e-5, -1.1e-5, -8e-6, 5e-6, 1.2e-5 };
const LK_MOVES = [_]Vec3{ .{ 0, 0, 0 }, .{ 3e5, -3e5, 0 } };
/// How far a section's area may lie from its bounds, per unit of depth: its four corners
/// each welded within the zone.
const LK_WELD: f64 = 4 * 1e-5;
/// How near its exact width a section comes where no corner and no crown is within the zone
/// of the plane: the rounding of a height 3e5 out over the slope beside a crown.
const LK_EXACT: f64 = 1e-5;
/// The turned solids' profile: how far its crown lies from the axis, and the part of a turn.
const LK_MAJOR: f64 = 5;
const LK_TURN: f64 = 1.5;

/// A sheet's top bounded by one arc of radius `r`, its crown at the origin, from `from` to
/// `to` along it from the crown, to the left; the first corner `off` outside the circle. Its
/// widths are worked out from the circle alone.
const LkTop = struct {
    r: f64,
    from: f64,
    to: f64,
    off: f64 = 0,
    /// Bulging up, the sheet under its crown; else down, the sheet under a hollow.
    convex: bool = true,

    /// How far the arc is from its crown's height `past` along it.
    fn drop(self: LkTop, past: f64) f64 {
        const s = @sin(past / self.r / 2);
        return 2 * self.r * s * s;
    }

    fn corner(self: LkTop, past: f64, off: f64) Vec2 {
        const way: f64 = if (self.convex) -1 else 1;
        return .{ -(self.r - way * off) * @sin(past / self.r), way * self.drop(past) + off * @cos(past / self.r) };
    }

    fn sheet(self: LkTop) !Body {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const a = self.corner(self.from, self.off);
        const b = self.corner(self.to, 0);
        const outline = [_]primitives.OutlineEdge{
            .{ .a = a, .b = b, .arc = .{ .c = .{ 0, if (self.convex) -self.r else self.r }, .r = self.r, .ccw = self.convex } },
            .{ .a = b, .b = .{ b[0], -1 } },
            .{ .a = .{ b[0], -1 }, .b = .{ a[0], -1 } },
            .{ .a = .{ a[0], -1 }, .b = a },
        };
        return primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    }

    /// `∫ (x + at) dx` over where the top is over height `h` (`at` 0 and `moment` false: its
    /// width), the arc's chord at that height cut to its ends.
    fn over(self: LkTop, h: f64, moment: bool) f64 {
        const lo = -self.r * @sin(self.to / self.r);
        const hi = -self.r * @sin(self.from / self.r);
        const deep = if (self.convex) -h else h;
        const chord = if (deep <= 0) 0 else @sqrt(deep * (2 * self.r - deep));
        const l = std.math.clamp(-chord, lo, hi);
        const g = std.math.clamp(chord, lo, hi);
        const all = part(lo, hi, moment);
        // Where nothing of the arc is as deep, a hollow's top is over the plane throughout
        if (self.convex) return if (deep <= 0) 0 else part(l, g, moment);
        return if (deep <= 0) all else all - part(l, g, moment);
    }

    fn part(a: f64, b: f64, moment: bool) f64 {
        return if (moment) (b - a) * ((a + b) / 2 + LK_MAJOR) else b - a;
    }

    /// Whether a corner or the crown is within the zone of height `h`, or beside it to
    /// rounding.
    fn near(self: LkTop, h: f64) bool {
        const reach = 1.001 * tol.zone;
        if (@abs(self.corner(self.from, self.off)[1] - h) <= reach or @abs(self.corner(self.to, 0)[1] - h) <= reach) return true;
        return self.from < 0 and self.to > 0 and @abs(h) <= reach;
    }

    /// `got`, the section of this top's solid at `h` (its depth 1, or turned about an axis
    /// `LK_MAJOR` from the crown by `angle`), is the solid's within the zone in height: no
    /// less than the exact section the zone higher and no more than the one the zone lower,
    /// the corner's offset added; and the exact one where nothing is within the zone.
    fn expect(self: LkTop, got: f64, h: f64, angle: ?f64) !void {
        const moment = angle != null;
        const by = angle orelse 1;
        const reach: f64 = if (moment) LK_MAJOR + 1 else 1;
        const slack = tol.zone + @abs(self.off);
        errdefer std.debug.print("area {e}, exact {e}, the zone higher {e} and lower {e}\n", .{ got, by * self.over(h, moment), by * self.over(h + slack, moment), by * self.over(h - slack, moment) });
        try testing.expect(got >= by * (self.over(h + slack, moment) - LK_WELD * reach));
        try testing.expect(got <= by * (self.over(h - slack, moment) + LK_WELD * reach));
        // A corner off the circle ends its edges there, and the arc on the circle
        if (self.off == 0 and !self.near(h)) try testing.expectApproxEqAbs(by * self.over(h, moment), got, LK_EXACT * by * reach);
    }
};

/// The area of `solid`, its sheet's y stood up, moved by `move` and turned over or not,
/// sliced at the sheet's height `h`.
fn lkArea(solid: *const Body, move: Affine, over: bool, h: f64) !f64 {
    var place = move;
    if (over) place = place.compose(&Affine.mirror(vec.Z3));
    place = place.compose(&Affine.rotate(vec.X3, PI / 2.0));
    var moved = try turned(solid, place);
    defer moved.deinit();
    var cut = try sliced(&moved, place.point(.{ 0, h, 0 })[2]);
    defer cut.deinit();
    return areaOf(&cut);
}

/// The family's arc of radius `r`, ends in reaches.
fn lkTop(r: f64, ends: [2]f64, off: f64, convex: bool) LkTop {
    const reach = @sqrt(2 * r * tol.zone);
    return .{ .r = r, .from = ends[0] * reach, .to = ends[1] * reach, .off = off, .convex = convex };
}

test "slice: the family about lk, planes beside the crown of an arc bulging up or down and its corners, over and under the solid, turned, mirrored and far: closed, within the zone in height of the exact section" {
    // Each face decided again where its edges cross the plane and which side of it a crown
    // lies, the arc by its circle's scale, the cylinder by its own, a piece by a point of it:
    // the outline was left open, or the strip lost. One cut an edge, read by both faces, and
    // the pieces the chain between them (`Section.cutOf`, `Section.crossing`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var case: usize = 0;
    for (LK_RADII) |r| for (LK_ARCS) |ends| for (LK_OFFS) |off| for ([_]bool{ true, false }) |convex| {
        const top = lkTop(r, ends, off, convex);
        var sheet = try top.sheet();
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer solid.deinit();
        for (LK_PLANES) |under| for ([_]bool{ false, true }) |over| {
            const h = if (convex) under else -under;
            case += 1;
            const move = placement(case % 4, case % 3 == 0, LK_MOVES[case % LK_MOVES.len]);
            errdefer std.debug.print("radius {d}, ends {any} reaches, corner {e} outside, convex {}, plane {e}, over {}, case {d}\n", .{ r, ends, off, convex, h, over, case });
            try top.expect(try lkArea(&solid, move, over, h), h, null);
        };
    };
}

test "slice: the family about lk turned about an axis, whole and in part: a torus's crown and its profile's corner beside the plane, the ring no more than the zone in height off" {
    // A torus asked its crown with no word of its vertices while its profile's arc had
    // them: its section came out the whole disc, 78.5 for 6.4e-2 of ring, nothing said
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var case: usize = 0;
    for ([_]f64{ 0.05, 2, 100 }) |r| for (LK_ARCS) |ends| for ([_]bool{ true, false }) |convex| {
        const top = lkTop(r, ends, if (case % 2 == 0) 0 else -6e-6, convex);
        var sheet = try top.sheet();
        defer sheet.deinit();
        for ([_]f64{ LK_TURN, 2 * PI }) |angle| {
            var solid = try sweep.revolve(talloc.allocator(), &sheet, .{ -LK_MAJOR, 0, 0 }, vec.Y3, angle, .{}, &diag);
            defer solid.deinit();
            for (LK_PLANES) |under| {
                const h = if (convex) under else -under;
                case += 1;
                errdefer std.debug.print("radius {d}, ends {any} reaches, convex {}, turned {d}, plane {e}, case {d}\n", .{ r, ends, convex, angle, h, case });
                try top.expect(try lkArea(&solid, placement(case % 4, case % 3 == 0, LK_MOVES[case % LK_MOVES.len]), case % 2 == 0, h), h, angle);
            }
        }
    };
}

test "slice: a crown past the zone over the plane is kept at its whole width, one within it is a touch, at every radius (lk's thin strip)" {
    // The strip under a crown `d` over the plane is `2√(2·r·d)` wide: 0.9 for a circle of
    // radius 1e4 at the zone. It is dropped to the zone in height and no farther: a first
    // fix gave the crown the side of a corner beside it and lost one 2.87e-5 high and 1.2
    // wide
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LK_RADII) |r| for ([_][2]f64{ .{ -6, 6 }, .{ -0.99, 6 } }) |ends| {
        const top = lkTop(r, ends, 0, true);
        var sheet = try top.sheet();
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer solid.deinit();
        for ([_]f64{ 0.9, 0.99, 1.01, 1.1, 2.87 }) |zones| {
            const h = -zones * tol.zone;
            errdefer std.debug.print("radius {d}, ends {any} reaches, the crown {d} zones over the plane\n", .{ r, ends, zones });
            const got = try lkArea(&solid, Affine.identity, false, h);
            if (zones < 1) {
                try testing.expectEqual(@as(f64, 0), got);
            } else if (ends[0] == -6 or zones > 2) {
                try testing.expectApproxEqAbs(top.over(h, false), got, LK_EXACT);
            } else {
                // The corner within the zone of the plane, the strip from it
                try testing.expect(got >= top.over(h, false) - LK_EXACT);
            }
        }
    };
}

test "slice: a short arc standing on the plane, all of it within the zone, bounds the section straight, never by its circle; a round face no taller than the zone with its corners either side of it is cut (lk's review)" {
    // Drawn as an arc of the plane, the arc 0.3 wide at the crown of a circle of radius 1e4
    // gave 3.14e8 for 0.3, 3e5 out. The round face no taller than the zone was passed over,
    // a corner of it on the plane and one under it
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 2, 100, 1e4 }) |r| for ([_]struct { ends: [2]f64, h: f64, under: f64, over: f64 }{
        // All on the plane: the solid under it nothing, the one over it the whole width
        .{ .ends = .{ 0, 0.67 }, .h = -2e-6, .under = 0, .over = 1 },
        .{ .ends = .{ -0.67, 0.67 }, .h = -2e-6, .under = 0, .over = 1 },
        .{ .ends = .{ 0.72, 1.38 }, .h = -1.105e-5, .under = 0, .over = 1 },
        // Its corners on the plane and its crown past the zone over it, and its first corner
        // over the plane by 1.2 zones
        .{ .ends = .{ -0.89, 0.89 }, .h = -1.5e-5, .under = 1, .over = 1 },
        .{ .ends = .{ 0, 0.67 }, .h = -1.2e-5, .under = 1, .over = 1 },
    }) |case| for (LK_MOVES) |shift| {
        errdefer std.debug.print("radius {d}, ends {any} reaches, plane {e}, shift {any}\n", .{ r, case.ends, case.h, shift });
        const top = lkTop(r, case.ends, 0, true);
        var sheet = try top.sheet();
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer solid.deinit();
        const width = top.r * (@sin(top.to / top.r) - @sin(top.from / top.r));
        try testing.expectApproxEqAbs(case.under * width, try lkArea(&solid, Affine.translate(shift), false, case.h), LK_EXACT);
        try testing.expectApproxEqAbs(case.over * width, try lkArea(&solid, Affine.translate(shift), true, case.h), LK_EXACT);
    };
}

/// The poles of the wedges of a ball sliced beside its highest point: how far the pole is
/// from it, in reaches, and how high it is over the plane; and the wedges' angles, one a hair
/// over the half turn, its second round face 5e-6 across at the plane.
const LK_POLES = [_]f64{ 0, 0.5, 0.8, 1.2 };
const LK_CROWNS = [_]f64{ 5e-6, 1.2e-5, 1.5e-5, 3e-5 };
const LK_WEDGES = [_]f64{ 1.5, PI + 3e-3, 4.5 };
/// How many strips a wedge's disc is measured in, and how far that comes from its area.
const LK_STRIPS = 2000;
const LK_STRIPS_CLOSE: f64 = 2e-3;

/// The area of the disc of radius `rho` where both of `n·p ≥ d` hold, or either.
fn lkDisc(rho: f64, n: [2]Vec2, d: [2]f64, both: bool) f64 {
    var sum: f64 = 0;
    for (0..LK_STRIPS) |k| {
        const t = -PI / 2.0 + PI * (@as(f64, @floatFromInt(k)) + 0.5) / LK_STRIPS;
        const y = rho * @cos(t);
        // The strip at x, from −y to y, cut by each side
        var ends: [2][2]f64 = undefined;
        for (n, d, &ends) |side, least, *e| {
            const rest = least - side[0] * rho * @sin(t);
            e.* = .{ -y, y };
            if (side[1] > 0) e[0] = std.math.clamp(rest / side[1], -y, y) else if (side[1] < 0) e[1] = std.math.clamp(rest / side[1], -y, y) else if (rest > 0) e[0] = y;
        }
        const shared = @max(0, @min(ends[0][1], ends[1][1]) - @max(ends[0][0], ends[1][0]));
        sum += y * if (both) shared else ends[0][1] - ends[0][0] + ends[1][1] - ends[1][0] - shared;
    }
    return sum * PI / LK_STRIPS;
}

test "slice: a wedge of a ball, its pole beside the ball's highest point and the plane within a few zones of both, holds the wedge's own sector, turned and far (find lk)" {
    // The ball asked its crown with no word of the pole, on the plane beside it: the arcs of
    // the wedge's walls ended at the pole and the ball's circle did not
    // (`vertex_off_curve`), or the whole disc was filled
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 0.05, 2, 1e4 }) |r| {
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ 0, -r }, .b = .{ 0, r }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } },
            .{ .a = .{ 0, r }, .b = .{ 0, -r } },
        };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        for (LK_WEDGES) |angle| {
            var wedge = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, angle, .{}, &diag);
            defer wedge.deinit();
            for (LK_POLES, 0..) |pole, i| for (LK_CROWNS, 0..) |crown, j| for (0..4) |turn| {
                const lean = pole * @sqrt(2 * tol.zone / r);
                const spin = 0.4 + @as(f64, @floatFromInt(turn)) * PI / 2.0;
                const turned_by = Affine.rotate(vec.X3, lean).compose(&Affine.rotate(vec.Z3, spin)).compose(&Affine.rotate(vec.X3, PI / 2.0));
                errdefer std.debug.print("radius {d}, wedge {d}, pole {d} reaches off, crown {e} over, spun {d}\n", .{ r, angle, pole, crown, spin });
                var moved = try turned(&wedge, Affine.translate(LK_MOVES[(i + j + turn) % LK_MOVES.len]).compose(&turned_by));
                defer moved.deinit();
                var cut = try sliced(&moved, r - crown);
                defer cut.deinit();
                // The wedge's walls hold its axis: its first wall's inward side and its last's
                const walls = [2]Vec3{ turned_by.vector(.{ 0, 0, -1 }), turned_by.vector(.{ @sin(angle), 0, @cos(angle) }) };
                var areas: [2]f64 = undefined;
                for ([_]f64{ tol.zone, -tol.zone }, &areas) |up, *area| {
                    const deep = @max(crown - up, 0);
                    const h = r - deep;
                    area.* = lkDisc(@sqrt(deep * (2 * r - deep)), .{ .{ walls[0][0], walls[0][1] }, .{ walls[1][0], walls[1][1] } }, .{ -walls[0][2] * h, -walls[1][2] * h }, angle <= PI);
                }
                const rho = @sqrt(2 * r * (crown + tol.zone));
                const slack = LK_WELD * rho + LK_STRIPS_CLOSE * areas[1];
                const got = try areaOf(&cut);
                errdefer std.debug.print("area {e}, between {e} and {e}\n", .{ got, areas[0], areas[1] });
                try testing.expect(got >= areas[0] - slack and got <= areas[1] + slack);
            };
        }
    }
}

test "slice: a round face tilted within the zone, a corner beside its crown on the plane at one end and over it at the other, is cut from the one to where the other end's arc comes down (find lk)" {
    // The generator through the corners crosses the plane at the end on it, and its normal
    // beside the crown says neither side of it: taken for the other of the cylinder's two
    // lines, neither line had as many starts as ends (`Section.settleRulings`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tilt = 3e-6;
    for (LK_RADII) |r| for ([_]f64{ -0.1, 0.1 }) |from| {
        errdefer std.debug.print("radius {d}, the corner {d} reaches past the crown\n", .{ r, from });
        const top = lkTop(r, .{ from, 6 }, 0, true);
        var sheet = try top.sheet();
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer solid.deinit();
        var tilted = try turned(&solid, Affine.rotate(vec.X3, tilt));
        defer tilted.deinit();
        // The corner 0.85 zones over the plane at one end and 1.15 at the other
        const h = -top.drop(top.from) - tol.zone;
        const got = lkArea(&tilted, Affine.identity, false, h - tilt / 2.0) catch |err| {
            // The crown between them is over the plane at one end alone, with both of its
            // sides: crossed along part of its length
            try testing.expect(from < 0);
            try testing.expectEqual(error.Degenerate, err);
            continue;
        };
        const slack = tol.zone + tilt;
        try testing.expect(got >= top.over(h + slack, false) - LK_WELD and got <= top.over(h - slack, false) + LK_WELD);
    };
}

/// The capped balls (find lo): the ball's radii, how high over its centre each is cut flat,
/// in radii, the leans and spins that carry the rim's vertex round (`LO_LEANS` by
/// `LO_SPINS`), and how far from the vertex it is sliced, in zones. With each lean and spin
/// one of `LK_MOVES` and of the four quarter turns, mirrored or not.
const LO_RADII = [_]f64{ 0.05, 2, 100 };
const LO_CAPS = [_]f64{ -0.6, 0.25, 0.9 };
const LO_LEANS = 7;
const LO_SPINS = 8;
const LO_PLANES = [_]f64{ -3, -1.5, -0.9, -0.735, -0.6, -0.3, 0, 0.3, 0.6, 0.735, 0.9, 1.5, 3 };
/// How far from its place the section's outline may be drawn: a crossing moved to the rim's
/// vertex moves by the minimum feature size at most, and an arc it ends by √2 times that
/// (`Section.exactCut`, `Section.bent`).
const LO_MOVED: f64 = 1.01 * @sqrt(2.0) * 2e-5;

/// The area of the disc of radius `rho` less what lies past the line `d` from its centre.
fn loSegment(rho: f64, d: f64) f64 {
    const at = std.math.clamp(d, -rho, rho);
    return rho * rho * (PI - std.math.acos(at / rho)) + at * @sqrt(rho * rho - at * at);
}

/// The area at height `h` over its centre of the ball of radius `r` cut flat `cap` from its
/// centre along `n`.
fn loArea(r: f64, cap: f64, n: Vec3, h: f64) f64 {
    if (@abs(h) >= r) return 0;
    return loSegment(@sqrt((r - h) * (r + h)), (cap - n[2] * h) / @sqrt(n[0] * n[0] + n[1] * n[1]));
}

/// A ball of radius `r` cut flat at y = `cap`, revolved about y.
fn loBall(r: f64, cap: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const x = @sqrt(r * r - cap * cap);
    const outline = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, -r }, .b = .{ x, cap }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } },
        .{ .a = .{ x, cap }, .b = .{ 0, cap } },
        .{ .a = .{ 0, cap }, .b = .{ 0, -r } },
    };
    var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer half.deinit();
    return sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
}

test "slice: a capped ball beside its rim's vertex, in many orientations, planes 3 zones either side: made, the ball's segment, its outline within the bound of the ball's surface (find lo)" {
    // The sphere's circle starts from the rim's exact crossing and the cap's chord from the
    // rim's vertex. The rim between them was drawn unless the vertex was within the zone of
    // the circle too: under the minimum feature size, refused `edge_too_short`. The drawn
    // piece and the moved crossing are one measure now (`Section.exactCut`)
    talloc.begin();
    defer talloc.end();
    var case: usize = 0;
    for (LO_RADII) |r| for (LO_CAPS) |share| {
        const cap = share * r;
        const rim: Vec3 = .{ @sqrt(r * r - cap * cap), cap, 0 };
        var ball = try loBall(r, cap);
        defer ball.deinit();
        for (0..LO_LEANS) |i| for (0..LO_SPINS) |j| {
            const lean = 0.13 + 0.41 * @as(f64, @floatFromInt(i));
            const spin = 0.21 + 0.5 * @as(f64, @floatFromInt(j));
            case += 1;
            const shift = LK_MOVES[case % LK_MOVES.len];
            const turn = placement(case % 4, case % 3 == 0, vec.ZERO3).compose(&Affine.rotate(vec.X3, lean)).compose(&Affine.rotate(vec.Y3, spin));
            var moved = try turned(&ball, Affine.translate(shift).compose(&turn));
            defer moved.deinit();
            const n = turn.vector(vec.Y3);
            for (LO_PLANES) |zones| {
                errdefer std.debug.print("radius {d}, cap {d}, lean {d}, spin {d}, {d} zones off the vertex, case {d}\n", .{ r, cap, lean, spin, zones, case });
                const h = turn.point(rim)[2] + zones * tol.zone;
                var cut = try sliced(&moved, h);
                defer cut.deinit();
                const want = loArea(r, cap, n, h);
                // The section the zone higher or lower, and the outline moved by its bound
                const slack = @abs(loArea(r, cap, n, h + tol.zone) - want) + @abs(loArea(r, cap, n, h - tol.zone) - want) + 2 * PI * r * LO_MOVED;
                try testing.expectApproxEqAbs(want, try areaOf(&cut), slack);
                for (cut.edges.items) |e| {
                    if (e.flags.tombstone) continue;
                    const curve = cut.geometry.curve(e.curve);
                    for ([_]f64{ 0, 0.25, 0.5, 0.75, 1 }) |u| {
                        const p = vec.add(curve.eval(e.t0 + (e.t1 - e.t0) * u), .{ -shift[0], -shift[1], h });
                        const off = @max(vec.length(p) - r, vec.dot(n, p) - cap);
                        errdefer std.debug.print("a point {e} off the ball's surface\n", .{off});
                        try testing.expect(@abs(off) <= LO_MOVED);
                    }
                }
            }
        };
    };
}

/// The shallow cones (find lo): their slopes, radius 2 at the rim, how much of a turn they
/// are, their tilts and the ways they are tilted (`LO_WAYS` round the turn), and the heights
/// they are sliced at, in heights of the cone; and beside the rim, in zones (`LO_PLANES`).
const LO_SLOPES = [_]f64{ 0.003, 0.01, 0.1, 1 };
const LO_RIM: f64 = 2;
const LO_TURNS = [_]f64{ 2.2, 4.4, 2 * PI };
const LO_TILTS = [_]f64{ 5.3e-7, 1.43e-6, 1.71e-6 };
const LO_WAYS = 5;
const LO_HEIGHTS = [_]f64{ 0.15, 0.5, 0.85 };
/// How many strips of its angle a cone's section is measured in.
const LO_STRIPS = 2000;

/// The area over the turn `angle` of the section of a cone, `slope` steep and `LO_RIM` wide
/// at y = 0 under its apex, by the plane `n·p = d`, `n` near y: `ρ²/2` summed over the angle,
/// `ρ` where the plane meets each generator, none past the rim.
fn loConeArea(slope: f64, angle: f64, n: Vec3, d: f64) f64 {
    var sum: f64 = 0;
    for (0..LO_STRIPS) |k| {
        const u = angle * (@as(f64, @floatFromInt(k)) + 0.5) / LO_STRIPS;
        // From +x about +y, as `sweep.revolve` turns
        const level = n[0] * @cos(u) - n[2] * @sin(u);
        const rho = std.math.clamp((slope * LO_RIM * n[1] - d) / (slope * n[1] - level), 0, LO_RIM);
        sum += rho * rho / 2 * angle / LO_STRIPS;
    }
    return sum / @abs(n[1]);
}

test "slice: a shallow cone tilted within the zone is cut, on its generators by no more than the tilt lifts it, whole and in part, whichever way it leans (find lo)" {
    // Its circle about its axis is off its edges' crossings by the tilt over the slope times
    // the radius, 4e-4 at a slope of 0.01: refused `vertex_off_curve` in part. Its own
    // circle, where that one doesn't hold the crossings (`surface_surface.Lean`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var case: usize = 0;
    for (LO_SLOPES) |slope| for (LO_TURNS) |angle| {
        const top = slope * LO_RIM;
        const outline = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ LO_RIM, 0 } }, .{ .a = .{ LO_RIM, 0 }, .b = .{ 0, top } }, .{ .a = .{ 0, top }, .b = .{ 0, 0 } } };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        var cone = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer cone.deinit();
        for (LO_TILTS) |tilt| for (0..LO_WAYS) |way| {
            case += 1;
            const shift = LK_MOVES[case % LK_MOVES.len];
            const lean = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS).compose(&Affine.rotate(vec.X3, tilt)).compose(&Affine.rotate(vec.Z3, 0.7));
            const turn = placement(0, case % 2 == 0, vec.ZERO3).compose(&lean).compose(&Affine.rotate(vec.X3, PI / 2.0));
            var moved = try turned(&cone, Affine.translate(shift).compose(&turn));
            defer moved.deinit();
            const back = turn.inverse().?;
            // The slicing plane in the cone's own frame
            const n = back.vector(vec.Z3);
            for (LO_HEIGHTS) |share| {
                errdefer std.debug.print("slope {d}, turned {d}, tilt {e}, way {d}, {d} of the height, case {d}\n", .{ slope, angle, tilt, way, share, case });
                const h = turn.point(.{ 0, share * top, 0 })[2];
                var cut = try sliced(&moved, h);
                defer cut.deinit();
                const want = loConeArea(slope, angle, n, h);
                // What the tilt lifts the rim by, along the slope, and an arc's end's half zone
                const aside = tilt * LO_RIM / slope + tol.zone / 2.0;
                try testing.expectApproxEqAbs(want, try areaOf(&cut), LO_RIM * angle * aside);
                for (cut.edges.items) |e| {
                    if (e.flags.tombstone or e.curve.kind != .circle) continue;
                    const curve = cut.geometry.curve(e.curve);
                    for ([_]f64{ 0, 0.25, 0.5, 0.75, 1 }) |u| {
                        const p = back.point(vec.add(curve.eval(e.t0 + (e.t1 - e.t0) * u), .{ -shift[0], -shift[1], h }));
                        const off = @sqrt(p[0] * p[0] + p[2] * p[2]) - (top - p[1]) / slope;
                        errdefer std.debug.print("a point {e} off its generator\n", .{off});
                        try testing.expect(@abs(off) <= aside);
                    }
                }
            }
        };
    };
}

test "slice: two shallow frustums on one rim, its vertex beside the plane, planes 3 zones either side, tilted within the zone: within the zone in height of the exact section (find lo)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var case: usize = 0;
    for ([_]f64{ 0.01, 0.1, 1 }) |slope| for (LO_TURNS) |angle| {
        // Steep under the rim and shallow over it, the rim at y = 0
        const inner = LO_RIM / 2.0;
        const outline = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -1 }, .b = .{ inner, -1 } }, .{ .a = .{ inner, -1 }, .b = .{ LO_RIM, 0 } }, .{ .a = .{ LO_RIM, 0 }, .b = .{ inner, slope * inner } }, .{ .a = .{ inner, slope * inner }, .b = .{ 0, slope * inner } }, .{ .a = .{ 0, slope * inner }, .b = .{ 0, -1 } } };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer solid.deinit();
        for (LO_TILTS) |tilt| for (0..LO_WAYS) |way| for (LO_PLANES) |zones| for ([_]bool{ false, true }) |over| {
            case += 1;
            const lean = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS).compose(&Affine.rotate(vec.X3, tilt));
            var turn = placement(case % 4, case % 3 == 0, LK_MOVES[case % LK_MOVES.len]).compose(&lean);
            if (over) turn = turn.compose(&Affine.mirror(vec.Z3));
            turn = turn.compose(&Affine.rotate(vec.X3, PI / 2.0));
            errdefer std.debug.print("slope {d}, turned {d}, tilt {e}, way {d}, {d} zones off the vertex, over {}, case {d}\n", .{ slope, angle, tilt, way, zones, over, case });
            var moved = try turned(&solid, turn);
            defer moved.deinit();
            const z = turn.point(.{ LO_RIM, 0, 0 })[2] + zones * tol.zone;
            errdefer std.debug.print("refused {any}\n", .{tiltOutcome(&moved, z)});
            var cut = try sliced(&moved, z);
            defer cut.deinit();
            // The rim's height changes by the tilt over its width, the section by the zone
            const reach = (@abs(zones) + 1.01) * tol.zone + 2 * LO_RIM * tilt;
            const least = LO_RIM - reach / @min(slope, 1);
            const got = try areaOf(&cut);
            errdefer std.debug.print("area {d}\n", .{got});
            try testing.expect(got <= angle * LO_RIM * (LO_RIM + tol.zone) / 2.0);
            try testing.expect(got >= angle * least * least / 2.0 - LO_MOVED * 2 * LO_RIM);
        };
    };
}

/// The leaning tori (find lo): a tube of radius 1 about 3, a whole one and parts of it, cut
/// at these heights off its middle, in tubes.
const LO_TUBES = [_]f64{ -0.998, -0.5, 0.1, 0.6, 0.9, 0.998 };

test "slice: a torus tilted within the zone is cut, on its tube by no more than the tilt lifts it, whole and in part, whichever way it leans (find lo's class)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const major = 3;
    const outline = [_]primitives.OutlineEdge{
        .{ .a = .{ major + 1, 0 }, .b = .{ major - 1, 0 }, .arc = .{ .c = .{ major, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ major - 1, 0 }, .b = .{ major + 1, 0 }, .arc = .{ .c = .{ major, 0 }, .r = 1, .ccw = true } },
    };
    var disc = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer disc.deinit();
    var case: usize = 0;
    for (LO_TURNS) |angle| {
        var ring = try sweep.revolve(talloc.allocator(), &disc, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer ring.deinit();
        for ([_]f64{ 3e-7, 9e-7 }) |tilt| for (0..LO_WAYS) |way| for (LO_TUBES) |height| {
            case += 1;
            errdefer std.debug.print("turned {d}, tilt {e}, way {d}, {d} tubes up, case {d}\n", .{ angle, tilt, way, height, case });
            const shift = LK_MOVES[case % LK_MOVES.len];
            const lean = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS).compose(&Affine.rotate(vec.X3, tilt));
            const turn = placement(0, case % 2 == 0, vec.ZERO3).compose(&lean).compose(&Affine.rotate(vec.X3, PI / 2.0));
            var moved = try turned(&ring, Affine.translate(shift).compose(&turn));
            defer moved.deinit();
            var cut = try sliced(&moved, height);
            defer cut.deinit();
            const half = @sqrt(1 - height * height);
            const aside = tilt * (major + 1) * @abs(height) / half + tol.zone / 2.0;
            // Twice the major radius times the chord, the tilt changing it by its square
            try testing.expectApproxEqAbs(angle * major * 2 * half, try areaOf(&cut), angle * major * tol.zone / half);
            const back = turn.inverse().?;
            for (cut.edges.items) |e| {
                if (e.flags.tombstone or e.curve.kind != .circle) continue;
                const curve = cut.geometry.curve(e.curve);
                for ([_]f64{ 0, 0.25, 0.5, 0.75, 1 }) |u| {
                    const p = back.point(vec.add(curve.eval(e.t0 + (e.t1 - e.t0) * u), .{ -shift[0], -shift[1], height }));
                    const off = @abs(@sqrt(p[0] * p[0] + p[2] * p[2]) - major) - @sqrt(1 - p[1] * p[1]);
                    errdefer std.debug.print("a point {e} off its circle\n", .{off});
                    try testing.expect(@abs(off) <= aside);
                }
            }
        };
    }
}

/// How many turns about z a crown the zone from the plane is sliced at, where the solid
/// stands, a coordinate of its own size changing by √2 as it turns, and how far from the
/// zone the crown is, in the band read at its curve's reach (`curve_surface.curveScale`):
/// inside the band, and past it.
const LM_TURNS = 48;
const LM_AT: Vec3 = .{ 700, 0, 0 };
const LM_INSIDE = [_]f64{ -0.9, 0, 0.9 };
const LM_PAST = [_]f64{ -1.1, 1.1 };

test "slice: a crown the zone from the plane to rounding is refused, and past the band decided, alike at every turn: a ball, a lying cylinder and a torus far from the axis turned about (find lm)" {
    // The band was read at the largest coordinate of the crown's centre, which a turn moves,
    // and its circle's radius left out: refused at some turns and made at others
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const r = 300;
    // Its poles off its highest point, which is then the sphere's own (`Section.crownSides`)
    var poled = try primitives.sphere(talloc.allocator(), tol, r, &diag);
    defer poled.deinit();
    var ball = try turned(&poled, Affine.rotate(vec.X3, 1));
    defer ball.deinit();
    var upright = try primitives.cylinder(talloc.allocator(), tol, r, 4, false, &diag);
    defer upright.deinit();
    // Its generators' ends off the crown, which is then its end arcs' turn
    var lying = try turned(&upright, Affine.rotate(vec.X3, PI / 2.0).compose(&Affine.rotate(vec.Z3, 0.4)));
    defer lying.deinit();
    var ring = try primitives.torus(talloc.allocator(), tol, 2 * r, r, &diag);
    defer ring.deinit();
    for ([_]*const Body{ &ball, &lying, &ring }, [_]f64{ 0, 0, 2 * r }, 0..) |solid, major, s| {
        // How far the crown's circle reaches: the ring's seam points outward
        const reach = LM_AT[0] + major + r;
        for ([_][]const f64{ &LM_INSIDE, &LM_PAST }, 0..) |shares, past| for (shares) |share| for (0..LM_TURNS) |k| {
            const turn = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(k)) * 2 * PI / LM_TURNS + 0.01).compose(&Affine.translate(LM_AT));
            errdefer std.debug.print("solid {d}, {d} bands off the zone, turn {d}\n", .{ s, share, k });
            var moved = try turned(solid, turn);
            defer moved.deinit();
            const band = 64 * std.math.floatEps(f64) * reach;
            const got = try tiltOutcome(&moved, r - tol.zone - share * band);
            const refused_at = got.code == .at_tolerance;
            try testing.expect(got.code == null or refused_at);
            try testing.expectEqual(past == 0, refused_at);
            if (past == 1) try testing.expectEqual(share > 0, got.area > 0);
        };
    }
}

/// The balls sliced just over their lowest point (find lr): their radii, how high they are cut
/// flat, in radii, how far over the lowest point the plane is, in zones, and how far past
/// the plane a corner of a wedge of one lies, or the lowest point of the flat side's rim, in
/// zones. Each in the four quarter turns, mirrored or not, in place and far out, from under and
/// from over.
const LR_RADII = [_]f64{ 1, 40, 300 };
const LR_CAPS = [_]f64{ -0.6, 0.2, 0.7 };
const LR_PLANES = [_]f64{ 1.1, 1.6, 5 };
const LR_BESIDE = [_]f64{ -0.93, -0.8, -0.3, 0.3, 0.8, 0.93 };
/// How far beside a whole ball's lowest point its seam passes, in radii of the plane's circle.
const LR_SEAMS = [_]f64{ -0.7, 0.1, 0.5 };
/// How far inside the flat side a wedge's lowest point is, in radii of the plane's circle.
const LR_INSIDE = [_]f64{ -0.3, 0.1, 0.5, 0.7 };
/// The turn a wedge of a ball is.
const LR_TURN: f64 = 1.5;

/// The section of `ball` placed by `stand`, `height` over its centre, in each frame: made, every
/// point of its outline on the solid's surface (`off`, in the ball's own frame) within what a
/// crossing is moved by, and its area between `least` and `most`.
fn lrFrames(ball: *const Body, stand: Affine, height: f64, solid: anytype, least: f64, most: f64) !void {
    for (0..16) |k| {
        errdefer std.debug.print("frame {d}\n", .{k});
        const shift = LK_MOVES[k / 8];
        var turn = placement(k % 4, k % 8 >= 4, vec.ZERO3).compose(&stand);
        const over = k % 3 == 0;
        if (over) turn = Affine.mirror(vec.Z3).compose(&turn);
        // Stood on its head the ball's lowest point is its highest
        const h = if (over) -height else height;
        var moved = try turned(ball, Affine.translate(shift).compose(&turn));
        defer moved.deinit();
        errdefer std.debug.print("refused {any}\n", .{tiltOutcome(&moved, h)});
        var cut = try sliced(&moved, h);
        defer cut.deinit();
        const back = turn.inverse().?;
        for (cut.edges.items) |e| {
            if (e.flags.tombstone) continue;
            const curve = cut.geometry.curve(e.curve);
            for (0..17) |i| {
                const u = @as(f64, @floatFromInt(i)) / 16;
                const p = back.point(vec.add(curve.eval(e.t0 + (e.t1 - e.t0) * u), .{ -shift[0], -shift[1], h }));
                errdefer std.debug.print("a point {e} off the solid's surface\n", .{solid.off(p)});
                try testing.expect(@abs(solid.off(p)) <= LO_MOVED);
            }
        }
        const got = try areaOf(&cut);
        errdefer std.debug.print("area {e}, between {e} and {e}\n", .{ got, least, most });
        try testing.expect(got >= least and got <= most);
    }
}

/// A ball of radius `r` cut flat at y = `cap`, whole or a wedge of it from the wall z = 0 round to
/// the one `LR_TURN` from it.
const LrBall = struct {
    r: f64,
    cap: f64,
    wedge: bool = false,

    /// How far outside the solid's surface `p` is, inside it negative: the farthest of its faces'.
    fn off(self: LrBall, p: Vec3) f64 {
        const ball = @max(vec.length(p) - self.r, p[1] - self.cap);
        return if (self.wedge) @max(ball, @max(p[2], -p[0] * @sin(LR_TURN) - p[2] * @cos(LR_TURN))) else ball;
    }
};

test "slice: a ball cut flat just over its lowest point, the flat side's rim turning beside the plane, ends at the flat side, in every frame (find lr)" {
    // The rim, under the plane by less than the zone between its crossings, or over it by less
    // than the zone, crosses it nowhere, and the ball's circle was drawn between the seam's marks
    // past the flat side, 3e-3 for a radius of 26
    talloc.begin();
    defer talloc.end();
    for (LR_RADII) |r| for (LR_CAPS) |share| {
        const cap = share * r;
        var ball = try loBall(r, cap);
        defer ball.deinit();
        for (LR_PLANES) |planes| for (LR_BESIDE) |beside| for (LR_SEAMS) |seam| {
            errdefer std.debug.print("radius {d}, cap {d}, plane {d} zones over the lowest point, rim {d} over the plane, seam {d}\n", .{ r, share, planes, beside, seam });
            const h = planes * tol.zone - r;
            // The flat side's normal leans so that its rim's lowest point is `beside` zones over
            // the plane: at angle `t` from the vertical, `cap cos t - √(r² - cap²) sin t`
            const at = std.math.acos((h + beside * tol.zone) / r) - std.math.acos(share);
            // The seam beside the lowest point, between the ball's two faces: each has marks
            const spin = PI / 2.0 + seam * @sqrt(2 * planes * tol.zone / r);
            const stand = Affine.rotate(vec.X3, PI / 2.0 - at).compose(&Affine.rotate(vec.Y3, spin));
            const n = stand.vector(vec.Y3);
            const areas = [2]f64{ loArea(r, cap, n, h - tol.zone), loArea(r, cap, n, h + tol.zone) };
            const slack = 2 * PI * @sqrt(2 * r * (planes + 1) * tol.zone) * LO_MOVED;
            try lrFrames(&ball, stand, h, LrBall{ .r = r, .cap = cap }, @min(areas[0], areas[1]) - slack, @max(areas[0], areas[1]) + slack);
        };
    };
}

test "slice: a wedge of a ball cut flat just over its lowest point, a corner beside the plane, ends at its flat side and its wall, in every frame (find lr)" {
    // The marks of both edges at the corner lie at it, and the circle through them all was the
    // whole one through the corner, past the flat side: 4.78e-3 for 2.22e-3 at a radius of 40
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LR_RADII) |r| {
        const cap = 0.2 * r;
        const x = @sqrt(r * r - cap * cap);
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ r, 0 }, .b = .{ x, cap }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } },
            .{ .a = .{ x, cap }, .b = .{ 0, cap } },
            .{ .a = .{ 0, cap }, .b = .{ 0, 0 } },
            .{ .a = .{ 0, 0 }, .b = .{ r, 0 } },
        };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        var wedge = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, LR_TURN, .{}, &diag);
        defer wedge.deinit();
        for (LR_PLANES) |planes| for (LR_BESIDE) |beside| for (LR_INSIDE) |share| {
            errdefer std.debug.print("radius {d}, plane {d} zones over the lowest point, corner {d} over the plane, {d} inside the flat side\n", .{ r, planes, beside, share });
            const h = planes * tol.zone - r;
            const rho = @sqrt(2 * r * planes * tol.zone);
            const inside = share * rho;
            // How far along the flat side the corner is from the lowest point
            const along = 2 * r * (planes + beside) * tol.zone - inside * inside;
            if (along <= 0) continue;
            const y = cap - inside * x / r;
            const turn = @sqrt(along) / x;
            const k = @sqrt(r * r - y * y);
            const low = Vec3{ k * @cos(turn) / r, y / r, -k * @sin(turn) / r };
            const down = vec.neg(vec.Z3);
            const stand = Affine.rotate(vec.normalized(vec.cross(low, down)).?, std.math.acos(vec.dot(low, down)));
            // The flat side and the wall, by the normals into the solid
            const flat_side = stand.vector(.{ 0, -1, 0 });
            const wall = stand.vector(.{ 0, 0, -1 });
            var areas: [2]f64 = undefined;
            for ([_]f64{ -1, 1 }, &areas) |up, *area| {
                const z = h + up * tol.zone;
                area.* = lkDisc(@sqrt((r - z) * (r + z)), .{ .{ flat_side[0], flat_side[1] }, .{ wall[0], wall[1] } }, .{ -cap - flat_side[2] * z, -wall[2] * z }, true);
            }
            const slack = 2 * PI * rho * LO_MOVED + LK_STRIPS_CLOSE * @max(areas[0], areas[1]);
            try lrFrames(&wedge, stand, h, LrBall{ .r = r, .cap = cap, .wedge = true }, @min(areas[0], areas[1]) - slack, @max(areas[0], areas[1]) + slack);
        };
    }
}

/// The leaning solids whose trace is farther from a circle than an arc is bent by for a crossing
/// moved to its vertex (find lr's leaning slices): cones a tenth wide, their slopes, and tori
/// of a tube of 11 about 57, sliced this many zones under their crown; tilted by these shares
/// of what the zone lets them be, `LO_WAYS` ways.
const LR_SHALLOW = [_]f64{ 8e-4, 1.2e-3, 3e-3 };
const LR_WIDE: f64 = 0.11;
const LR_CROWNS = [_]f64{ 1.7, 2.5, 4, 8, 40 };
const LR_TUBE: f64 = 11;
const LR_MAJOR: f64 = 57;
const LR_LEANS = [_]f64{ 0.35, 0.6, 0.95 };
/// How far in height the outline may lie from a leaning face, in zones: the zone, and the
/// trace's own circle.
const LR_HEIGHT: f64 = 1.3;

/// Slices `solid`, turned about y, at each of `heights` along y, leaning each way by `tilt`, in
/// frames; made, every point of its outline as near the solid's surface as `LR_HEIGHT`, by `off`.
fn lrLeaning(solid: *const Body, tilt: f64, heights: []const f64, comptime off: fn (Vec3) f64) !void {
    for (0..LO_WAYS) |way| for (heights, 0..) |height, k| {
        errdefer std.debug.print("tilt {e}, way {d}, at {d}\n", .{ tilt, way, height });
        const shift = LK_MOVES[(way + k) % 2];
        const lean = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS).compose(&Affine.rotate(vec.X3, tilt));
        const turn = placement(k % 4, k % 3 == 0, vec.ZERO3).compose(&lean).compose(&Affine.rotate(vec.X3, PI / 2.0));
        const z = turn.point(.{ 0, height, 0 })[2];
        var moved = try turned(solid, Affine.translate(shift).compose(&turn));
        defer moved.deinit();
        errdefer std.debug.print("refused {any}\n", .{tiltOutcome(&moved, z)});
        var cut = try sliced(&moved, z);
        defer cut.deinit();
        try testing.expect(!cut.isEmpty());
        const back = turn.inverse().?;
        for (cut.edges.items) |e| {
            if (e.flags.tombstone or e.curve.kind != .circle) continue;
            const curve = cut.geometry.curve(e.curve);
            for (0..9) |i| {
                const p = back.point(vec.add(curve.eval(e.t0 + (e.t1 - e.t0) * @as(f64, @floatFromInt(i)) / 8), .{ -shift[0], -shift[1], z }));
                errdefer std.debug.print("a point {e} off its face\n", .{off(p)});
                try testing.expect(@abs(off(p)) <= LR_HEIGHT * tol.zone);
            }
        }
    };
}

test "slice: a shallow cone and a torus beside its crown, leaning within the zone, are cut where their trace is farther from a circle than a crossing is moved (find lr's leaning slices)" {
    // An end on the surface's own trace, or a vertex beside it, lay farther off the circle
    // than an arc was bent by, 2.7e-5 for 2.5e-5: refused `vertex_off_curve`
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    inline for (LR_SHALLOW) |slope| for (LO_TURNS) |angle| {
        errdefer std.debug.print("slope {d}, turned {d}\n", .{ slope, angle });
        const top = slope * LR_WIDE;
        const outline = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -0.1 }, .b = .{ LR_WIDE, -0.1 } }, .{ .a = .{ LR_WIDE, -0.1 }, .b = .{ LR_WIDE, 0 } }, .{ .a = .{ LR_WIDE, 0 }, .b = .{ 0, top } }, .{ .a = .{ 0, top }, .b = .{ 0, -0.1 } } };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        var cone = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer cone.deinit();
        const Off = struct {
            fn sloped(p: Vec3) f64 {
                const rho = @sqrt(p[0] * p[0] + p[2] * p[2]);
                // The rim's wall, and the cone over it
                return if (rho > LR_WIDE) rho - LR_WIDE else slope * (LR_WIDE - rho) - p[1];
            }
        };
        for (LR_LEANS) |share| try lrLeaning(&cone, share * tol.zone / (3 * LR_WIDE), &.{ 0.1 * top, 0.25 * top, 0.4 * top, 0.6 * top }, Off.sloped);
    };
    const tube = [_]primitives.OutlineEdge{
        .{ .a = .{ LR_MAJOR + LR_TUBE, 0 }, .b = .{ LR_MAJOR - LR_TUBE, 0 }, .arc = .{ .c = .{ LR_MAJOR, 0 }, .r = LR_TUBE, .ccw = true } },
        .{ .a = .{ LR_MAJOR - LR_TUBE, 0 }, .b = .{ LR_MAJOR + LR_TUBE, 0 }, .arc = .{ .c = .{ LR_MAJOR, 0 }, .r = LR_TUBE, .ccw = true } },
    };
    var disc = try primitives.outlines(talloc.allocator(), tol, &.{&tube}, &diag);
    defer disc.deinit();
    const Off = struct {
        fn torus(p: Vec3) f64 {
            return std.math.hypot(@sqrt(p[0] * p[0] + p[2] * p[2]) - LR_MAJOR, p[1]) - LR_TUBE;
        }
    };
    for (LO_TURNS) |angle| {
        errdefer std.debug.print("torus turned {d}\n", .{angle});
        var ring = try sweep.revolve(talloc.allocator(), &disc, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer ring.deinit();
        var heights: [LR_CROWNS.len]f64 = undefined;
        for (LR_CROWNS, &heights) |under, *h| h.* = LR_TUBE - under * tol.zone;
        for (LR_LEANS) |share| try lrLeaning(&ring, share * tol.zone / (3 * (LR_MAJOR + LR_TUBE)), &heights, Off.torus);
    }
}

/// Coaxial cones cut at one height (find lr's item (c)): the slopes of a saw's teeth, from its
/// axis out, up and down in turn, and its tilts, the middle one of which moves the circles
/// of those facing in 0.1, 0.5, 1.2 and 1.8 zones off the axis, one way.
const LR_TEETH = [_]f64{ 0.3, 2, 0.13, 2, 0.11, 2, 0.11 };
const LR_TILTS = [_]f64{ 4e-6, 7e-6, 9e-6 };
const LR_TOOTH: f64 = 0.01;

/// The saw of `LR_TEETH`, turned by `angle` about y.
fn lrSaw(angle: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outline: [LR_TEETH.len + 4]primitives.OutlineEdge = undefined;
    var points: [LR_TEETH.len + 4]Vec2 = undefined;
    var x: f64 = 0.02;
    points[0] = .{ x, 0 };
    for (LR_TEETH, 1..) |slope, i| {
        x += LR_TOOTH / slope;
        points[i] = .{ x, if (i % 2 == 1) LR_TOOTH else 0 };
    }
    points[LR_TEETH.len + 1] = .{ x, -0.05 };
    points[LR_TEETH.len + 2] = .{ 0, -0.05 };
    points[LR_TEETH.len + 3] = .{ 0, 0 };
    std.mem.reverse(Vec2, &points);
    for (&outline, points, 0..) |*e, a, i| e.* = .{ .a = a, .b = points[(i + 1) % points.len] };
    var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer half.deinit();
    return sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, angle, .{}, &diag);
}

test "slice: coaxial cones of many slopes cut at one height, leaning within the zone, keep the axis's centre where theirs is within the zone of it, whichever way they lean (find lr)" {
    // Each circle was about the axis where that held its own marks and about the surface's own
    // centre where not: centres in a row within the zone of each other, refused
    // `below_feature_size`, by where the edges crossed. The trace alone says now (`Lean.trace`)
    talloc.begin();
    defer talloc.end();
    for (LO_TURNS) |angle| {
        var saw = try lrSaw(angle);
        defer saw.deinit();
        const Off = struct {
            fn flank(p: Vec3) f64 {
                const rho = @sqrt(p[0] * p[0] + p[2] * p[2]);
                var from: f64 = 0.02;
                for (LR_TEETH, 1..) |slope, i| {
                    const to = from + LR_TOOTH / slope;
                    // The wall outside the last
                    if (i == LR_TEETH.len and @abs(rho - to) <= tol.zone) return rho - to;
                    if (rho <= to) return p[1] - if (i % 2 == 1) (rho - from) * slope else (to - rho) * slope;
                    from = to;
                }
                return std.math.inf(f64);
            }
        };
        for (LR_TILTS) |tilt| {
            errdefer std.debug.print("turned {d}\n", .{angle});
            try lrLeaning(&saw, tilt, &.{ 0.3 * LR_TOOTH, 0.4 * LR_TOOTH, 0.5 * LR_TOOTH }, Off.flank);
        }
    }
}

/// How many turns about z the whole saw is sliced at.
const LR_SPINS = 24;

test "slice: whole coaxial cones leaning within the zone end alike at every turn about the plane's normal (find lr)" {
    // Between the two seams each half of a circle is half a turn, to rounding: at some turns it
    // was cut in two and each half bent to a centre of its own, and the section refused
    // `below_feature_size`, made at the others. It guards that tie alone (`Section.round`'s
    // half a turn to rounding): the circles' shared centre is the test's above, and before that
    // was shared these passed
    talloc.begin();
    defer talloc.end();
    var saw = try lrSaw(2 * PI);
    defer saw.deinit();
    for (LR_TILTS) |tilt| for ([_]f64{ 0.3, 0.5, 0.7, 0.85 }) |share| for (0..LO_WAYS) |way| {
        const lean = Affine.rotate(vec.X3, tilt).compose(&Affine.rotate(vec.Z3, 0.3 + 1.1 * @as(f64, @floatFromInt(way)))).compose(&Affine.rotate(vec.X3, PI / 2.0));
        const z = lean.point(.{ 0, share * LR_TOOTH, 0 })[2];
        var first: ?@typeInfo(@typeInfo(@TypeOf(tiltOutcome)).@"fn".return_type.?).error_union.payload = null;
        for (0..LR_SPINS) |k| {
            errdefer std.debug.print("tilt {e}, at {d}, way {d}, spin {d}\n", .{ tilt, share, way, k });
            var moved = try turned(&saw, Affine.rotate(vec.Z3, 0.26 * @as(f64, @floatFromInt(k))).compose(&lean));
            defer moved.deinit();
            const got = try tiltOutcome(&moved, z);
            const want = first orelse got;
            first = want;
            try testing.expectEqual(want.code, got.code);
            try testing.expectApproxEqAbs(want.area, got.area, EXACT);
        }
    };
}

/// The plates sliced beside a notch's tip, a slot's floor or a hole's corner (find ly): their
/// plans, the outer side first, the tip at the origin; how thick they are; their tilts, the first
/// just past the angular tolerance; how the plan is turned about the tip first; and how far
/// past the plane the tip lies, in zones.
const LY_NOTCHED = [_]Vec2{ .{ -2, -2 }, .{ -0.7, -2 }, .{ 0, 0 }, .{ 0.4, -2 }, .{ 2, -2 }, .{ 2, 2 }, .{ -2, 2 } };
const LY_SLOTTED = [_]Vec2{ .{ -2, -2 }, .{ -0.1, -2 }, .{ -0.1, 0.0004 }, .{ 0, 0 }, .{ 0, -2 }, .{ 2, -2 }, .{ 2, 2 }, .{ -2, 2 } };
const LY_SQUARE = [_]Vec2{ .{ -2, -2 }, .{ 2, -2 }, .{ 2, 2 }, .{ -2, 2 } };
const LY_HOLE = [_]Vec2{ .{ 0, 0 }, .{ 0.5, -0.8 }, .{ -0.3, -0.9 } };
const LY_PLANS = [_][]const []const Vec2{ &.{&LY_NOTCHED}, &.{&LY_SLOTTED}, &.{ &LY_SQUARE, &LY_HOLE } };
const LY_THICK: f64 = 0.4;
const LY_TILTS = [_]f64{ 0.01416, 0.02, 0.2 };
const LY_TWISTS = [_]f64{ 0, 0.4 };
const LY_BESIDE = [_]f64{ -0.93, -0.5, 0.5, 0.93 };

/// A plate of plan `loops`, from z = 0 to `LY_THICK`.
const LyPlate = struct {
    loops: []const []const Vec2,

    /// How far outside the solid's surface `p` is, inside it negative.
    fn off(self: LyPlate, p: Vec3) f64 {
        var near = std.math.inf(f64);
        var in = false;
        for (self.loops) |loop| for (loop, 0..) |a, i| {
            const b = loop[(i + 1) % loop.len];
            const w = vec.sub2(b, a);
            const d = Vec2{ p[0] - a[0], p[1] - a[1] };
            const u = std.math.clamp(vec.dot2(d, w) / vec.dot2(w, w), 0, 1);
            near = @min(near, vec.length2(vec.sub2(d, vec.scale2(w, u))));
            if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + w[0] * (p[1] - a[1]) / w[1]) in = !in;
        };
        return @max(if (in) -near else near, @max(-p[2], p[2] - LY_THICK));
    }

    /// The area of its section by the plane `n·p = d`: the plan between the lines the plane
    /// meets its top and bottom in, over the plane's slope.
    fn area(self: LyPlate, n: Vec3, d: f64) f64 {
        var sum: f64 = 0;
        for (self.loops) |loop| {
            var points: [32]Vec2 = undefined;
            @memcpy(points[0..loop.len], loop);
            var count = loop.len;
            for ([_]f64{ 1, -1 }, [_]f64{ 0, LY_THICK }) |way, z| {
                // Where the plane is over the bottom, then under the top
                var cut: [32]Vec2 = undefined;
                var kept: usize = 0;
                for (0..count) |i| {
                    const a = points[i];
                    const b = points[(i + 1) % count];
                    const ha = way * ((d - n[0] * a[0] - n[1] * a[1]) / n[2] - z);
                    const hb = way * ((d - n[0] * b[0] - n[1] * b[1]) / n[2] - z);
                    if (ha >= 0) {
                        cut[kept] = a;
                        kept += 1;
                    }
                    if ((ha >= 0) != (hb >= 0)) {
                        cut[kept] = vec.add2(a, vec.scale2(vec.sub2(b, a), ha / (ha - hb)));
                        kept += 1;
                    }
                }
                points = cut;
                count = kept;
            }
            for (0..count) |i| sum += vec.cross2(points[i], points[(i + 1) % count]) / 2;
        }
        return sum / @abs(n[2]);
    }
};

test "slice: a plate tilted from just past the angular tolerance, a notch's tip, a slot's floor or a hole's corner beside the plane, keeps the bite, in every frame (find ly)" {
    // A tip over the plane by less than the zone adds no crossing, and the plate's trace was drawn
    // straight across the notch, up to 7e-4 past its tip
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LY_PLANS, 0..) |loops, which| {
        var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, loops, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, LY_THICK }, .{}, &diag);
        defer solid.deinit();
        const plate: LyPlate = .{ .loops = loops };
        for (LY_TILTS) |tilt| for (LY_TWISTS) |twist| for ([_]f64{ 0, LY_THICK }) |z| for ([_]f64{ -1, 1 }) |way| for (LY_BESIDE) |beside| {
            errdefer std.debug.print("plan {d}, tilt {d}, twist {d}, tip at {d}, way {d}, {d} zones past the plane\n", .{ which, tilt, twist, z, way, beside });
            const stand = Affine.rotate(vec.X3, way * tilt).compose(&Affine.rotate(vec.Z3, twist));
            const h = stand.point(.{ 0, 0, z })[2] - beside * tol.zone;
            const n = stand.inverse().?.vector(vec.Z3);
            const want = plate.area(n, h);
            // A vertex on the plane within the zone puts the trace this far aside, along the plate
            const slack = 8 * tol.zone / @sin(tilt) + 40 * LO_MOVED;
            try lrFrames(&solid, stand, h, plate, want - slack, want + slack);
        };
    }
}

/// The blocks under a lying cylinder with a step cut out of an end, or a slot through (find ly):
/// the radii, how far under the crown the plane is, in zones, how far past the plane the cut's
/// side is, in zones, and what the block leans by over its length, in zones.
const LY_RADII = [_]f64{ 1, 40, 300 };
const LY_PLANES = [_]f64{ 1.5, 4, 60 };
const LY_LEANS = [_]f64{ 0, 0.4 };
const LY_LONG: f64 = 3;
const LY_CUT = [2]f64{ 1, 2 };
const LY_LOW: f64 = -2;
const LY_HALF: f64 = 0.8;

const LyRoof = struct {
    r: f64,
    /// The sides of what is cut out, and where along the block it starts.
    x: [2]f64,
    z: f64,

    fn off(self: LyRoof, p: Vec3) f64 {
        const round = vec.length(.{ p[0], p[1] + self.r, 0 }) - self.r;
        const block = @max(@max(round, LY_LOW - p[1]), @max(@abs(p[0]) - LY_HALF, @max(-p[2], p[2] - LY_LONG)));
        const cut = @min(@min(p[0] - self.x[0], self.x[1] - p[0]), @min(p[2] - self.z, LY_CUT[1] - p[2]));
        return @max(block, cut);
    }

    /// The area of its section at `y`, level.
    fn area(self: LyRoof, y: f64) f64 {
        if (y >= 0) return 0;
        const half = @min(@sqrt(-y * (2 * self.r + y)), LY_HALF);
        const taken = @max(0, @min(self.x[1], half) - @max(self.x[0], -half));
        return 2 * half * LY_LONG - taken * (LY_CUT[1] - @max(self.z, 0));
    }
};

test "slice: a block under a lying cylinder, a step or a slot cut into it with a side beside the plane, keeps what is cut out, in every frame (find ly)" {
    // The side, over the plane by less than the zone and beside the crown, adds no crossing, and
    // the cylinder's trace was drawn from the end's crossing straight to a corner of the cut or past
    // the slot, 1.5e-2 aside for a radius of 200
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LY_RADII) |r| for (LY_PLANES) |under| for (LY_BESIDE) |beside| for ([_]f64{ -1, 1 }) |hand| for ([_]f64{ -0.3, 0.3 }) |wide| for ([_]bool{ false, true }) |step| {
        const height = -under * tol.zone;
        // The side `beside` zones over the plane, and the other over it or under it
        const y = @min(height + beside * tol.zone, 0);
        const side = hand * @sqrt(-y * (2 * r + y));
        const x = [2]f64{ @min(side, side + wide), @max(side, side + wide) };
        const roof: LyRoof = .{ .r = r, .x = x, .z = if (step) -1 else LY_CUT[0] };
        const w = LY_HALF;
        const plan = [_]Vec2{ .{ -w, 0 }, .{ -w, LY_LONG }, .{ w, LY_LONG }, .{ w, 0 } };
        const stepped = [_]Vec2{ .{ -w, 0 }, .{ -w, LY_LONG }, .{ w, LY_LONG }, .{ w, 0 }, .{ x[1], 0 }, .{ x[1], LY_CUT[1] }, .{ x[0], LY_CUT[1] }, .{ x[0], 0 } };
        const slot = [_]Vec2{ .{ x[0], LY_CUT[0] }, .{ x[1], LY_CUT[0] }, .{ x[1], LY_CUT[1] }, .{ x[0], LY_CUT[1] } };
        var solid = try test_bodies.roofBlock(talloc.allocator(), tol, r, LY_LOW, if (step) &.{&stepped} else &.{ &plan, &slot }, &diag);
        defer solid.deinit();
        for (LY_LEANS) |lean| {
            errdefer std.debug.print("radius {d}, plane {d} zones under the crown, side {d} past it at {d}, wide {d}, step {}, leaning {d}\n", .{ r, under, beside, side, wide, step, lean });
            const stand = Affine.rotate(vec.X3, lean * tol.zone / LY_LONG).compose(&Affine.rotate(vec.X3, PI / 2.0));
            const least = roof.area(height + (1 + lean) * tol.zone);
            const most = roof.area(height - (1 + lean) * tol.zone);
            try lrFrames(&solid, stand, height, roof, least - 20 * LO_MOVED, most + 20 * LO_MOVED);
        }
    };
}

/// The balls cut flat with a dimple in the flat side, or a dome on it: the rim's radii, how deep
/// the dimple is, in rims, the tilts of the flat side, the first just past the angular tolerance,
/// and the profile's outer radius, in rims.
const LY_RIMS = [_]f64{ 0.02, 1, 30 };
const LY_DEEP: f64 = 0.3;
const LY_RIM_TILTS = [_]f64{ 0.01416, 0.1, 1 };
const LY_OUTER: f64 = 1.5;

const LyDimple = struct {
    /// The ball's radius and its flat side's height; the small ball's centre's and radius.
    r: f64,
    cap: f64,
    y: f64,
    small: f64,
    dome: bool,

    fn of(rim: f64, dome: bool) LyDimple {
        const deep = LY_DEEP * rim;
        const cap = 2.5 * deep;
        const small = (rim * rim + deep * deep) / (2 * deep);
        return .{ .r = std.math.hypot(LY_OUTER * rim, cap), .cap = cap, .y = if (dome) cap + deep - small else cap - deep + small, .small = small, .dome = dome };
    }

    /// How far outside the solid's surface `p` is, inside it negative. The dome's ball counts
    /// from half its height under the flat side, inside the other there: the two overlap.
    fn off(self: LyDimple, p: Vec3) f64 {
        const ball = @max(vec.length(p) - self.r, p[1] - self.cap);
        const other = vec.length(.{ p[0], p[1] - self.y, p[2] }) - self.small;
        if (!self.dome) return @max(ball, -other);
        return @min(ball, @max(other, self.cap - (self.y + self.small - self.cap) / 2 - p[1]));
    }

    /// The area of its section at `h` over the ball's centre, `n` its axis there.
    fn area(self: LyDimple, n: Vec3, h: f64) f64 {
        const at = h - n[2] * self.y;
        const inner = if (self.dome) loArea(self.small, self.y - self.cap, vec.neg(n), at) else -loArea(self.small, self.cap - self.y, n, at);
        return loArea(self.r, self.cap, n, h) + inner;
    }
};

test "slice: a ball cut flat with a dimple or a dome, the rim turning beside the plane, is cut along the rim there, whatever its size and tilt, in every frame (find ly)" {
    // The rim's stretch within the zone of the plane is an ellipse seen from over the plane, and
    // was refused `not_implemented` where it bends by more than the zone; it is an arc to
    // under half a zone (`Circle.seenArc`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LY_RIMS) |rim| for ([_]bool{ false, true }) |dome| {
        const shape: LyDimple = .of(rim, dome);
        const tip = Vec2{ 0, if (dome) shape.y + shape.small else shape.y - shape.small };
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ 0, -shape.r }, .b = .{ LY_OUTER * rim, shape.cap }, .arc = .{ .c = .{ 0, 0 }, .r = shape.r, .ccw = true } },
            .{ .a = .{ LY_OUTER * rim, shape.cap }, .b = .{ rim, shape.cap } },
            .{ .a = .{ rim, shape.cap }, .b = tip, .arc = .{ .c = .{ 0, shape.y }, .r = shape.small, .ccw = dome } },
            .{ .a = tip, .b = .{ 0, -shape.r } },
        };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer solid.deinit();
        for (LY_RIM_TILTS) |tilt| for ([_]f64{ -1, 1 }) |way| for (LY_BESIDE) |beside| {
            errdefer std.debug.print("rim {d}, dome {}, tilt {d}, way {d}, {d} zones past the plane\n", .{ rim, dome, tilt, way, beside });
            const stand = Affine.rotate(vec.X3, PI / 2.0 - tilt).compose(&Affine.rotate(vec.Y3, 0.4));
            const h = shape.cap * @cos(tilt) + way * rim * @sin(tilt) - beside * tol.zone;
            const n = stand.vector(vec.Y3);
            const want = shape.area(n, h);
            // The flat side's trace by the zone, over the slope, and the outline by a crossing's move
            const slack = 4 * LY_OUTER * rim * tol.zone / @sin(tilt) + 20 * rim * LO_MOVED;
            try lrFrames(&solid, stand, h, shape, want - slack, want + slack);
        };
    };
}

/// The whole solids sliced beside a crown with a seam close by (find ma): their crown's radius,
/// how far the plane is under the crown, in zones, and how far over the plane the seam is, on
/// either side of the crown.
const MA_RADII = [_]f64{ 0.7, 30 };
const MA_PLANES = [_]f64{ 0.9, 1.01, 1.6, 4 };
const MA_SEAMS = [_]f64{ -3, -0.95, 0.3, 0.99, 1.05 };
const MA_LENGTH: f64 = 10;
/// The ring's own radius, in its tube's, and the part turned of the one that ends.
const MA_RING: f64 = 3;
const MA_PART: f64 = 1.3;
/// How much a slice's area may be off, over the crown's radius squared: its rounding over the
/// slope, `√(zone / r)` at the least.
const MA_SLACK: f64 = 1e-6;

/// The width a plane `over` zones under the crown of a circle of radius `r` cuts from it.
fn maWidth(r: f64, over: f64) f64 {
    const deep = over * tol.zone;
    return if (over <= 1) 0 else 2 * @sqrt(deep * (2 * r - deep));
}

/// The slice of `solid`, placed by `stand`, at `height`, turned, mirrored, from under and far
/// out: made, of area `want` within `slack`, in each.
fn maFrames(solid: *const Body, stand: Affine, height: f64, want: f64, slack: f64) !void {
    for (0..4) |k| {
        errdefer std.debug.print("frame {d}\n", .{k});
        const under = k % 2 == 1;
        var place = placement(k, k >= 2, LK_MOVES[k / 3]).compose(&stand);
        if (under) place = Affine.mirror(vec.Z3).compose(&place);
        const z = if (under) -height else height;
        var moved = try turned(solid, place);
        defer moved.deinit();
        errdefer std.debug.print("ended {any}, wanted {e}\n", .{ tiltOutcome(&moved, z), want });
        var cut = try sliced(&moved, z);
        defer cut.deinit();
        try testing.expectApproxEqAbs(want, if (cut.isEmpty()) 0 else try areaOf(&cut), slack);
    }
}

test "slice: a whole cylinder, tube, ball or ring beside its crown is the one area wherever its seam is, in every frame (find ma)" {
    // A seam's end within the zone of the plane was a corner on it, the crossing where the slice
    // ended: a lying cylinder of radius 1 sliced 1.01 zones under its crown, its seam 0.99 over
    // the plane, was 5.05e-3 wide for 8.94e-3, a ball lost all but 0.01 of its circle and a
    // tube's bore as much. A seam decides nothing (D7)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (MA_RADII) |r| {
        const slack = MA_SLACK * r * r * @max(1, 1 / r);
        var rod = try primitives.cylinder(talloc.allocator(), tol, r, MA_LENGTH, false, &diag);
        defer rod.deinit();
        var ball = try primitives.sphere(talloc.allocator(), tol, r, &diag);
        defer ball.deinit();
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ 2 * r, 0 }, .b = .{ -2 * r, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 2 * r, .ccw = true } },
            .{ .a = .{ -2 * r, 0 }, .b = .{ 2 * r, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 2 * r, .ccw = true } },
        };
        const bore = [_]primitives.OutlineEdge{
            .{ .a = .{ r, 0 }, .b = .{ -r, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = false } },
            .{ .a = .{ -r, 0 }, .b = .{ r, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = false } },
        };
        var annulus = try primitives.outlines(talloc.allocator(), tol, &.{ &outline, &bore }, &diag);
        defer annulus.deinit();
        var tube = try sweep.extrude(talloc.allocator(), &annulus, .{ 0, 0, MA_LENGTH }, .{}, &diag);
        defer tube.deinit();
        var disc = try primitives.circle(talloc.allocator(), tol, r, &diag);
        defer disc.deinit();
        for (MA_PLANES) |over| for (MA_SEAMS) |seam| for ([_]f64{ -1, 1 }) |way| {
            errdefer std.debug.print("radius {d}, the plane {d} zones under the crown, the seam {d} over it on side {d}\n", .{ r, over, seam, way });
            if (seam > over) continue;
            const h = r - over * tol.zone;
            const width = maWidth(r, over);
            // The seam's angle from the crown, and from +x, where the primitives have it
            const beside = way * std.math.acos(1 - (over - seam) * tol.zone / r);
            const lying = Affine.rotate(vec.X3, PI / 2.0).compose(&Affine.rotate(vec.Z3, PI / 2.0 + beside));
            {
                errdefer std.debug.print("a cylinder\n", .{});
                try maFrames(&rod, lying, h, MA_LENGTH * width, slack * MA_LENGTH);
                errdefer std.debug.print("a tube, at its bore's crown\n", .{});
                try maFrames(&tube, lying, h, MA_LENGTH * (2 * @sqrt((2 * r - h) * (2 * r + h)) - width), slack * MA_LENGTH);
            }
            // The ball's crown beside its pole, and beside its seam's meridian
            for ([_]Affine{ Affine.rotate(vec.X3, beside), Affine.rotate(vec.X3, beside).compose(&Affine.rotate(vec.Y3, 0.5 - PI / 2.0)) }) |stand| {
                errdefer std.debug.print("a ball\n", .{});
                try maFrames(&ball, stand, h, PI * width * width / 4, slack);
            }
            // The ring's crown a circle beside the one its profile's seam sweeps
            var placed = try turned(&disc, Affine.translate(.{ MA_RING * r, 0, 0 }).compose(&Affine.rotate(vec.Z3, PI / 2.0 + beside)));
            defer placed.deinit();
            for ([_]f64{ 2 * PI, MA_PART }) |part| {
                errdefer std.debug.print("a ring turned {d}\n", .{part});
                var ring = try sweep.revolve(talloc.allocator(), &placed, vec.ZERO3, vec.Y3, part, .{}, &diag);
                defer ring.deinit();
                try maFrames(&ring, Affine.rotate(vec.X3, PI / 2.0), h, part * MA_RING * r * width, slack * MA_RING);
            }
        };
    }
}

/// The balls and lens- and apple-shaped solids turned whole from an arc that ends on the axis: how
/// far the arc's centre is off the axis, a hair of rounding among them, where the arc is split
/// (null: not), by its angle about its centre, and the heights they are sliced at, in radii.
const POLE_OFFS = [_]f64{ -0.5, 0.5, -0.02, 0, 1e-16, -1e-16, 1e-13, -1e-13, 1e-9, -1e-9 };
const POLE_SPLITS = [_]?f64{ null, 0, 0.4 };
const POLE_RADII = [_]f64{ 1, 30 };
const POLE_HEIGHTS = [_]f64{ -0.7, -0.3, 0, 0.3, 0.7 };

test "slice: a solid turned whole from an arc that ends on the axis, its centre on it, off it or a hair off it, is cut in its disc or ring, in every frame (the review of 2026-12-25)" {
    // The pole of a lens's or an apple's tube has no circle about the axis and was taken for an
    // end of a part turned, so neither circle was in the patch; and a ball whose faces end 1e-13
    // short of its pole held no highest point. Each slice was empty, with nothing said
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (POLE_RADII) |r| for (POLE_OFFS) |share| for (POLE_SPLITS) |split| {
        // A hair off the axis is one, whatever the size
        const off = if (@abs(share) < 1e-3) share else share * r;
        errdefer std.debug.print("radius {d}, the centre {e} off the axis, split at {any}\n", .{ r, off, split });
        const end = @sqrt((r - off) * (r + off));
        const arc: primitives.OutlineArc = .{ .c = .{ off, 0 }, .r = r, .ccw = true };
        const wall: primitives.OutlineEdge = .{ .a = .{ 0, end }, .b = .{ 0, -end } };
        const at = if (split) |t| Vec2{ off + r * @cos(t), r * @sin(t) } else vec.ZERO2;
        const two = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -end }, .b = at, .arc = arc }, .{ .a = at, .b = .{ 0, end }, .arc = arc }, wall };
        const one = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -end }, .b = .{ 0, end }, .arc = arc }, wall };
        const outline: []const primitives.OutlineEdge = if (split == null) &one else &two;
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{outline}, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer solid.deinit();
        for (POLE_HEIGHTS) |height| {
            errdefer std.debug.print("at {d} radii\n", .{height});
            const h = height * r;
            const half = @sqrt((r - h) * (r + h));
            const inner = @max(0, off - half);
            const want = if (off + half <= 0) 0 else PI * ((off + half) * (off + half) - inner * inner);
            try maFrames(&solid, Affine.rotate(vec.X3, PI / 2.0), h, want, 1e-6 * r * r);
        }
    };
}

/// The balls stood on the circle their profile's split sweeps: where the arc's centre is off the
/// axis, by rounding, where round the circle the crown is, and how far past the circle, both of
/// them roundings.
const CROWN_OFFS = [_]f64{ 0, 1e-16, -1e-16, 1e-13 };
const CROWN_SPINS = 5;
const CROWN_PAST = [_]f64{ 0, 1.1e-16, -1.1e-16, 3e-16, -3e-16 };

test "slice: a ball stood with its highest point on a seam between two faces, by rounding past the ends of both, is cut in its disc, in every frame (the review of 2026-12-25)" {
    // In the loops of neither face the point was not the patch's, and with no bound of it over
    // the plane the slice was empty
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (POLE_RADII) |r| for (CROWN_OFFS) |off| {
        const end = @sqrt((r - off) * (r + off));
        const at = Vec2{ off + r, 0 };
        const arc: primitives.OutlineArc = .{ .c = .{ off, 0 }, .r = r, .ccw = true };
        const outline = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -end }, .b = at, .arc = arc }, .{ .a = at, .b = .{ 0, end }, .arc = arc }, .{ .a = .{ 0, end }, .b = .{ 0, -end } } };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer sheet.deinit();
        var ball = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer ball.deinit();
        for (0..CROWN_SPINS) |k| for (CROWN_PAST) |past| {
            const spin = @as(f64, @floatFromInt(k)) * 2 * PI / CROWN_SPINS;
            errdefer std.debug.print("radius {d}, the centre {e} off the axis, the crown {d} round and {e} past the seam\n", .{ r, off, spin, past });
            const stand = Affine.rotate(vec.X3, past).compose(&Affine.rotate(vec.Y3, spin));
            try maFrames(&ball, stand, 0.6 * r, PI * 0.64 * r * r, 1e-6 * r * r);
        };
    };
}

/// The rings squared off over and outside their tube: their radii, how far they lean, in zones
/// over the outer rim's radius, and how far under the rim's highest point the plane is, of the lean.
const RIM_RINGS = [_]Vec2{ .{ 5, 1 }, .{ 3.07, 2.53 } };
const RIM_LEANS = [_]f64{ 0, 0.05, 0.23, -0.23 };
const RIM_UNDER = [_]f64{ 0, 1e-14, 1e-13, 3e-13, 1e-12, 1e-10 };

test "slice: a ring's rim leaning within the zone, the plane through its highest point, runs round the hole and the outside once each, wherever the rim starts, in every frame (the review of 2026-12-25)" {
    // The rim is one closed strand, whose start is no place of the solid's: the bump over the plane
    // it started in was two, neither dropped, and the outer circle was drawn twice and the hole filled
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (RIM_RINGS) |radii| {
        const major, const minor = radii;
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ major, minor }, .b = .{ major + minor, 0 }, .arc = .{ .c = .{ major, 0 }, .r = minor, .ccw = true } },
            .{ .a = .{ major + minor, 0 }, .b = .{ major + minor, minor } },
            .{ .a = .{ major + minor, minor }, .b = .{ major, minor } },
        };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer sheet.deinit();
        var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer ring.deinit();
        const far = major + minor;
        for (RIM_LEANS) |zones| for (0..LO_WAYS) |way| for (RIM_UNDER) |under| {
            errdefer std.debug.print("radii {any}, leaning {d} zones, way {d}, {e} of it under\n", .{ radii, zones, way, under });
            const lean = zones * tol.zone;
            const spin = Affine.rotate(vec.Y3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS);
            const stand = Affine.rotate(vec.X3, PI / 2.0).compose(&Affine.rotate(vec.Z3, lean / far)).compose(&spin);
            const h = @abs(lean) * (1 - under);
            try maFrames(&ring, stand, h, PI * 4 * major * minor, 40 * tol.zone * far);
        };
    }
}

test "slice: a torus's face with a hole in it, its bounds round the tube too, is refused, never left out" {
    // No operation makes one before the curved booleans (M5): one of a ring's four faces given a
    // torus of its own, a hair thinner, is a hole in the face the other three are
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ring = try primitives.torus(talloc.allocator(), tol, 5, 1, &diag);
    defer ring.deinit();
    const faces = ring.faces.items;
    var own = ring.geometry.surface(faces[0].surface).torus;
    own.minor -= tol.approx / 100;
    faces[0].surface = try ring.geometry.addTorus(ring.allocator, own);
    // Its four edges are then no seams
    for (ring.edges.items) |*e| {
        e.flags.seam = smooth_mod.isSeam(&ring, e);
        e.regularity = if (e.flags.seam) .g1 else .c0;
    }
    try test_helpers.expectValid(&ring);
    for ([_]f64{ -0.5, 0.5, -0.95, 0.95 }) |h| {
        errdefer std.debug.print("at {d}\n", .{h});
        const finding = try expectRefused(&ring, h, error.NotImplemented);
        try testing.expectEqual(diagnostics.Code.not_implemented, finding.code);
    }
}

/// The plates with a tooth `width` wide over their edge and a slot `gap` wide beside it, whose far
/// corner, the origin, is beside the plane (`tangled`'s find): the widths, the tilts, and how the
/// plan is turned about the corner.
const SLOT_GAPS = [_]f64{ 6e-5, 2.5e-4, 5e-4 };
const SLOT_TEETH = [_]f64{ 2e-4, 1e-2 };
const SLOT_TILTS = [_]f64{ 0.01416, 0.02, 0.0526 };
const SLOT_TWISTS = [_]f64{ 1.36, 1.62, 2.4, 3.19, 4.5 };

test "slice: a plate with a slot narrower than the zone over its tilt, a corner of its mouth beside the plane, keeps the slot, in every frame (the audit of 2026-12-25)" {
    // The corner on the plane lies as far from the plate's trace as the zone over its slope, past
    // the slot's other wall, and the trace drawn through it filled the slot: a point of the
    // outline 3.9e-4 from the solid
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (SLOT_GAPS) |gap| for (SLOT_TEETH) |width| {
        const far = -gap - width;
        const plan = [_]Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 0 }, .{ 0, 0 }, .{ 0, -0.6 }, .{ -gap, -0.6 }, .{ -gap, 0.3 }, .{ far, 0.3 }, .{ far, -0.6 }, .{ -1, -0.4 } };
        const loops = [_][]const Vec2{&plan};
        var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &loops, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, LY_THICK }, .{}, &diag);
        defer solid.deinit();
        const plate: LyPlate = .{ .loops = &loops };
        for (SLOT_TILTS) |tilt| for (SLOT_TWISTS) |twist| for (LY_BESIDE) |beside| {
            errdefer std.debug.print("gap {d}, tooth {d}, tilt {d}, twist {d}, {d} zones past the plane\n", .{ gap, width, tilt, twist, beside });
            const stand = Affine.rotate(vec.X3, tilt).compose(&Affine.rotate(vec.Z3, twist));
            const h = -beside * tol.zone;
            const want = plate.area(stand.inverse().?.vector(vec.Z3), h);
            const slack = 8 * tol.zone / @sin(tilt) + 40 * LO_MOVED;
            try lrFrames(&solid, stand, h, plate, want - slack, want + slack);
        };
    };
}

/// Two plates with teeth beside where the plane, half a zone past the origin, cuts them, and their tilts.
const TURNED_PLANS = [_][]const Vec2{
    &.{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 0.5 }, .{ 0.00741, 4.24e-4 }, .{ 0.0066, -2.55e-4 }, .{ 0.005744, 2.956e-4 }, .{ 0.006407, -1.661e-4 }, .{ 0.006354, -0.2136 }, .{ -1, 0.5 } },
    &.{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 0.5 }, .{ 0.0169, -0.1544 }, .{ 0.006375, -1.54e-5 }, .{ 0.006404, 1.501e-4 }, .{ 0.006184, -2.796e-4 }, .{ 0.00584, 4.44e-4 }, .{ -1, 0.5 } },
};
const TURNED_TILT: f64 = -0.02;

test "slice: a plate whose corners beside the plane stand along its trace in another order than its edges cross it is cut where the plane cuts it, however it is turned (the review of 2026-12-26)" {
    // Between two such corners the trace was run backwards, a stretch 3e-5 long: a wedge of the
    // plate, all of it within the zone of the plane, taken out or put in, 8.6e-5 of 0.424
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (TURNED_PLANS, 0..) |plan, i| {
        errdefer std.debug.print("plan {d}\n", .{i});
        const loops = [_][]const Vec2{plan};
        var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &loops, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, LY_THICK }, .{}, &diag);
        defer solid.deinit();
        const plate: LyPlate = .{ .loops = &loops };
        const stand = Affine.rotate(vec.X3, TURNED_TILT);
        const h = -0.5 * tol.zone;
        const want = plate.area(stand.inverse().?.vector(vec.Z3), h);
        // Never from under: there other corners are the ones on the plane and not over it
        for (0..8) |k| {
            errdefer std.debug.print("frame {d}\n", .{k});
            var moved = try turned(&solid, placement(k % 4, k % 2 == 1, LK_MOVES[k / 4]).compose(&stand));
            defer moved.deinit();
            var cut = try sliced(&moved, h);
            defer cut.deinit();
            try testing.expectApproxEqAbs(want, try areaOf(&cut), 1e-6);
        }
    }
}

/// The plates with a row of teeth over a slot, their tips beside the plane, whose other wall the
/// plate's trace crosses: how many teeth, how far apart, how far each is over the wall and how
/// much farther than the one before, less than the zone.
const ROW_TEETH = [_]usize{ 1, 2, 3, 6 };
const ROW_STEPS = [_]f64{ 1e-4, 1e-3 };
const ROW_GAP: f64 = 4e-4;
const ROW_DRIFTS = [_]f64{ 0, 9e-6, -9e-6 };
const ROW_WALL: f64 = 0.01;

test "slice: a plate with a row of teeth beside a slot, each tip on the plane and within the zone of the line between its neighbours, keeps the slot, in every frame (the review of 2026-12-25)" {
    // Each tip was asked for only against its two neighbours: a line that ran out to the row over
    // 40 zones, along it and back, bent by less than the zone at each tip, and filled the slot
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (ROW_TEETH) |teeth| for (ROW_STEPS) |step| for (ROW_DRIFTS) |drift| {
        var plan: std.ArrayList(Vec2) = .empty;
        defer plan.deinit(talloc.allocator());
        try plan.appendSlice(talloc.allocator(), &.{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ -1, 0.3 }, .{ -0.1, 0.3 } });
        for (0..teeth) |k| {
            // From the row's far end to the one beside where the wall goes under the plane
            const i: f64 = @floatFromInt(teeth - 1 - k);
            const x = -0.01 - i * step;
            if (k > 0) try plan.append(talloc.allocator(), .{ x - step / 2, 1.5e-3 });
            try plan.append(talloc.allocator(), .{ x, -ROW_WALL * x + ROW_GAP + i * drift });
        }
        try plan.appendSlice(talloc.allocator(), &.{ .{ 0.25, 0.3 }, .{ 0.25, -0.25 * ROW_WALL }, .{ -1, ROW_WALL } });
        const loops = [_][]const Vec2{plan.items};
        var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &loops, &diag);
        defer sheet.deinit();
        var solid = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, LY_THICK }, .{}, &diag);
        defer solid.deinit();
        const plate: LyPlate = .{ .loops = &loops };
        for ([_]f64{ SLOT_TILTS[0], -SLOT_TILTS[0] }) |tilt| for ([_]f64{ 0, 0.5 }) |over| {
            errdefer std.debug.print("{d} teeth {d} apart, drifting {d}, tilt {d}, {d} zones over\n", .{ teeth, step, drift, tilt, over });
            const stand = Affine.rotate(vec.X3, tilt);
            const h = std.math.sign(tilt) * over * tol.zone;
            const want = plate.area(stand.inverse().?.vector(vec.Z3), h);
            const slack = 8 * tol.zone / @sin(@abs(tilt)) + 40 * LO_MOVED;
            try lrFrames(&solid, stand, h, plate, want - slack, want + slack);
        };
    };
}

/// The cones a plane only touches: their radii at the bottom and the top, how they are tipped from
/// upright, past where the zone lets a plane cut one along its axis, and how far past their
/// highest point the plane is, in zones.
const TOUCH_CONES = [_][2]f64{ .{ 2, 0 }, .{ 2, 0.7 }, .{ 0.7, 2 } };
const TOUCH_HEIGHT: f64 = 3;
const TOUCH_TIPS = [_]f64{ 0.02, 0.3, 1, PI / 2.0, 2.5 };
const TOUCH_PLANES = [_]f64{ -0.9, 0, 0.9, 1.5 };

test "slice: a cone the plane touches or passes within the zone of has no section, whichever way it is tipped, in every frame (the audit of 2026-12-25)" {
    // The plane's trace on a cone was asked for before whether it crosses the cone's face, and one
    // across its axis is a conic: refused `not_implemented` where the slice has nothing of it
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (TOUCH_CONES) |ends| {
        var cone = try primitives.cone(talloc.allocator(), tol, ends[0], ends[1], TOUCH_HEIGHT, false, &diag);
        defer cone.deinit();
        for (TOUCH_TIPS) |tip| for (TOUCH_PLANES) |past| for (0..8) |k| {
            errdefer std.debug.print("radii {any}, tipped {d}, {d} zones past, frame {d}\n", .{ ends, tip, past, k });
            const under = k % 2 == 1;
            var stand = placement(k % 4, k >= 4, LK_MOVES[k / 6]).compose(&Affine.rotate(vec.X3, tip)).compose(&Affine.rotate(vec.Z3, 0.3));
            // Its highest point: a rim's, or the apex
            const top = @max(ends[0] * @sin(tip), ends[1] * @sin(tip) + TOUCH_HEIGHT * @cos(tip));
            if (under) stand = Affine.mirror(vec.Z3).compose(&stand);
            const z = top + past * tol.zone;
            var moved = try turned(&cone, stand);
            defer moved.deinit();
            try expectSection(&moved, if (under) -z else z, 0, 0);
        };
    }
}

/// The short sectors of rings: their radii, how much of a turn they are, and how far under the crown
/// they are sliced, in zones; leaning by nearly all the zone lets a face as short, many times what
/// it lets the ring.
const SECTOR_RINGS = [_][3]f64{ .{ 13, 0.8, 0.0366 }, .{ 91, 3.7, 0.0621 }, .{ 257, 34, 0.03 } };
const SECTOR_PLANES = [_]f64{ 1.2, 2, 5, 40, 1e3 };
const SECTOR_LEAN: f64 = 0.9;

test "slice: a ring's short sector, leaning as far as the zone lets it, is cut on its surface beside its crown, whichever way it leans, in every frame (the audit of 2026-12-25)" {
    // Its circle was read from the whole ring's trace, whose other side the plane, leaning 17 zones
    // over the ring, passed over: 4.8e-3 off for 1.1e-3 said, and refused `vertex_off_curve`
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (SECTOR_RINGS) |ring| {
        const major, const minor, const angle = ring;
        // The top of the tube, `0.3` of its angle either side of the crown, and a block under it
        const at = Vec2{ minor * @sin(0.3), minor * @cos(0.3) };
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ major + at[0], at[1] }, .b = .{ major - at[0], at[1] }, .arc = .{ .c = .{ major, 0 }, .r = minor, .ccw = true } },
            .{ .a = .{ major - at[0], at[1] }, .b = .{ major - at[0], 0 } },
            .{ .a = .{ major - at[0], 0 }, .b = .{ major + at[0], 0 } },
            .{ .a = .{ major + at[0], 0 }, .b = .{ major + at[0], at[1] } },
        };
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer half.deinit();
        var sector = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer sector.deinit();
        const Off = struct {
            ring: [3]f64,
            at: Vec2,
            fn off(self: @This(), p: Vec3) f64 {
                const rho = @sqrt(p[0] * p[0] + p[2] * p[2]);
                const u = std.math.atan2(-p[2], p[0]);
                const tube = std.math.hypot(rho - self.ring[0], p[1]) - self.ring[1];
                const walls = @max(@abs(rho - self.ring[0]) - self.at[0], @max(-u, u - self.ring[2]) * rho);
                return @max(tube, walls);
            }
        };
        const wide = std.math.hypot(2 * at[0], (major + at[0]) * angle);
        const tilt = SECTOR_LEAN * tol.zone / std.math.hypot(wide, minor - at[1]);
        for (0..LO_WAYS) |way| for (SECTOR_PLANES) |under| {
            errdefer std.debug.print("ring {any}, way {d}, {d} zones under the crown\n", .{ ring, way, under });
            const lean = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS).compose(&Affine.rotate(vec.X3, tilt));
            const stand = lean.compose(&Affine.rotate(vec.X3, PI / 2.0));
            const h = stand.point(.{ major * @cos(angle / 2), minor - under * tol.zone, -major * @sin(angle / 2) })[2];
            try lrFrames(&sector, stand, h, Off{ .ring = ring, .at = at }, 0, std.math.inf(f64));
        };
    }
}

/// The solids turned from a disc, or what of it is on one side of the axis: how far its centre is
/// off the axis, its radius, and how much of a turn they are; how they are tipped from upright,
/// within the zone or by any angle; and how far past their highest point the plane is, in zones.
const TOP_RINGS = [_][3]f64{ .{ 5, 1, 2 * PI }, .{ 5, 1, 4.65 }, .{ 0.5, 1, 2 * PI }, .{ -0.5, 1, 2 * PI }, .{ 57, 11, 2 * PI } };
const TOP_TIPS = [_]f64{ 1e-6, 1e-5, 0.02, 0.3, 1, PI / 2.0, 2.5 };

test "slice: a ring, an apple or a lens the plane touches or passes within the zone of has no section, whichever way it is tipped, in every frame (the review of 2026-12-25)" {
    // Its highest point was known only along its axis, and tipped past that it was refused
    // `not_implemented`, for its trace, by a plane a zone and a half over it (the probes' `ring 90 8`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (TOP_RINGS) |ring| {
        const major, const minor, const turn = ring;
        var solid = try topRing(major, minor, turn, &diag);
        defer solid.deinit();
        for (TOP_TIPS) |tip| for (TOUCH_PLANES) |past| for (0..8) |k| {
            errdefer std.debug.print("radii {d} and {d}, turned {d}, tipped {d}, {d} zones past, frame {d}\n", .{ major, minor, turn, tip, past, k });
            // The middle of the turn is what is tipped up
            const upright = Affine.rotate(vec.Z3, (PI - turn) / 2).compose(&Affine.rotate(vec.X3, PI / 2.0));
            var stand = placement(k % 4, k >= 4, LK_MOVES[k / 6]).compose(&Affine.rotate(vec.X3, tip)).compose(&upright);
            // Its highest point: the tube's own, or of a lens tipped too little for that a pole
            const lean = @sin(tip);
            const top = if (major + minor * lean >= 0) major * lean + minor else @sqrt((minor - major) * (minor + major)) * @abs(@cos(tip));
            const under = k % 2 == 1;
            if (under) stand = Affine.mirror(vec.Z3).compose(&stand);
            const z = top + past * tol.zone;
            var moved = try turned(&solid, stand);
            defer moved.deinit();
            try expectSection(&moved, if (under) -z else z, 0, 0);
        };
    }
}

/// What of the disc of radius `minor` about `major` is on the side x > 0, turned about y by `turn`.
fn topRing(major: f64, minor: f64, turn: f64, diag: *Diagnostics) !Body {
    const arc: primitives.OutlineArc = .{ .c = .{ major, 0 }, .r = minor, .ccw = true };
    const far = Vec2{ major + minor, 0 };
    const whole = [_]primitives.OutlineEdge{ .{ .a = far, .b = .{ major - minor, 0 }, .arc = arc }, .{ .a = .{ major - minor, 0 }, .b = far, .arc = arc } };
    const end = if (major < minor) @sqrt((minor - major) * (minor + major)) else 0;
    const part = [_]primitives.OutlineEdge{ .{ .a = .{ 0, -end }, .b = far, .arc = arc }, .{ .a = far, .b = .{ 0, end }, .arc = arc }, .{ .a = .{ 0, end }, .b = .{ 0, -end } } };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{if (major < minor) &part else &whole}, diag);
    defer sheet.deinit();
    return sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, diag);
}

/// How far the rings lean, in zones over the box of a face, half of the ring, past one of which
/// no plane cuts them along their axis, and how far under their highest point they are sliced, in zones.
const TOP_LEANS = [_]f64{ 0.3, 0.7, 0.95 };
const TOP_UNDER = [_]f64{ 0.9, 1.1, 1.3, 1.7, 2.6 };
const TOP_STRIPS = 2000;

/// The area of a ring's section `over` under its highest point, leaning by `lean` over its radius:
/// the tube's width where it is over the plane, round the ring.
fn topArea(major: f64, minor: f64, lean: f64, over: f64) f64 {
    var sum: f64 = 0;
    for (0..TOP_STRIPS) |i| {
        const u = (@as(f64, @floatFromInt(i)) + 0.5) * 2 * PI / TOP_STRIPS;
        const deep = over - lean * (1 - @cos(u));
        if (deep > 0) sum += major * 2 * @sqrt(deep * (2 * minor - deep));
    }
    return sum * 2 * PI / TOP_STRIPS;
}

test "slice: a ring leaning within the zone is cut where its highest point is past the zone of the plane, not where its crown at the axis is, in every frame (the review of 2026-12-25)" {
    // Read at the axis, a ring whose one side stood 1.13 zones over the plane was only touched
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_][2]f64{ .{ 5, 1 }, .{ 12, 11.5 }, .{ 57, 11 } }) |radii| {
        const major, const minor = radii;
        var solid = try topRing(major, minor, 2 * PI, &diag);
        defer solid.deinit();
        for (TOP_LEANS) |zones| for (TOP_UNDER) |under| for (0..LO_WAYS) |way| {
            errdefer std.debug.print("radii {any}, leaning {d} zones, {d} zones under its highest point, way {d}\n", .{ radii, zones, under, way });
            const lean = zones * tol.zone * major / vec.length(.{ 2 * (major + minor), major + minor, 2 * minor });
            const turn = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(way)) * 2 * PI / LO_WAYS).compose(&Affine.rotate(vec.X3, lean / major));
            const stand = turn.compose(&Affine.rotate(vec.X3, PI / 2.0));
            const h = lean + minor - under * tol.zone;
            const least = topArea(major, minor, lean, (under - 1) * tol.zone);
            const most = if (under < 1) 0 else topArea(major, minor, lean, (under + 1) * tol.zone);
            try lrFrames(&solid, stand, h, LrRing{ .major = major, .minor = minor }, least, most);
        };
    }
}

/// How often a ring is turned and turned back, its axis along the plane's normal but for rounding,
/// and how much of its tube's angle, either side of its crown, is its face.
const LEVEL_TURNS = 40;
const LEVEL_CAP: f64 = 0.3;

test "slice: a ring rounded on top, its axis along the plane's normal to rounding, is cut beside its crown, in every frame (the random solids' find)" {
    // The way across the axis to its highest point was the normal less its part along the axis:
    // of two unit vectors alike to rounding a rounding along the axis too. The point was then none of
    // the face's, and the slice empty
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]Vec2{ .{ 5, 1 }, .{ 13, 0.8 } }) |radii| {
        const major, const minor = radii;
        const at = Vec2{ minor * @sin(LEVEL_CAP), minor * @cos(LEVEL_CAP) };
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ major + at[0], at[1] }, .b = .{ major - at[0], at[1] }, .arc = .{ .c = .{ major, 0 }, .r = minor, .ccw = true } },
            .{ .a = .{ major - at[0], at[1] }, .b = .{ major - at[0], 0 } },
            .{ .a = .{ major - at[0], 0 }, .b = .{ major + at[0], 0 } },
            .{ .a = .{ major + at[0], 0 }, .b = .{ major + at[0], at[1] } },
        };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer sheet.deinit();
        var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer ring.deinit();
        for (0..LEVEL_TURNS) |i| {
            errdefer std.debug.print("radii {any}, turn {d}\n", .{ radii, i });
            const by = 0.1 + @as(f64, @floatFromInt(i)) * 0.37;
            const there = Affine.rotate(vec.X3, by).compose(&Affine.rotate(vec.Y3, 2 * by));
            const back = Affine.rotate(vec.Y3, -2 * by).compose(&Affine.rotate(vec.X3, -by));
            const stand = back.compose(&there).compose(&Affine.rotate(vec.X3, PI / 2.0));
            const half = LEVEL_CAP / 2;
            try maFrames(&ring, stand, minor * @cos(half), 4 * PI * major * minor * @sin(half), 1e-6);
        }
    }
}

/// The rings whose hole is a hair wide: the holes' radii about a tube of `HAIR_TUBE`, how much of a
/// turn they are, where round the tube the two arcs of its circle meet, how far they lean, in
/// zones over the tube's radius, and how far under their crown the plane is, in zones.
const HAIR_TUBE: f64 = 17.6;
const HAIR_HOLES = [_]f64{ 1e-4, 1e-3 };
const HAIR_TURNS = [_]f64{ 0.3, 2.334, 4.7, 2 * PI };
const HAIR_SEAMS = [_]f64{ 0, 0.7, 2.6 };
const HAIR_LEANS = [_]f64{ 0.1, 0.2 };
const HAIR_UNDER = [_]f64{ 1.5, 10 };

test "slice: a ring with a hole a hair wide, whole and in part, leaning within the zone, is its own turn's strip under its crown and not the rest's, wherever its seam is, in every frame (the review of 2026-12-26)" {
    // Its trace's inner circle, moved by the lean, had its centre further from the axis than the hole's rim
    // is, and which way the section runs round it was told about that centre: 972.5 for 1.89
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HAIR_HOLES) |hole| for (HAIR_SEAMS) |seam| {
        const major = HAIR_TUBE + hole;
        const at = Vec2{ HAIR_TUBE * @cos(seam), HAIR_TUBE * @sin(seam) };
        const a = Vec2{ major + at[0], at[1] };
        const b = Vec2{ major - at[0], -at[1] };
        const arc: primitives.OutlineArc = .{ .c = .{ major, 0 }, .r = HAIR_TUBE, .ccw = true };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = a, .b = b, .arc = arc }, .{ .a = b, .b = a, .arc = arc } }}, &diag);
        defer sheet.deinit();
        for (HAIR_TURNS) |turn| {
            var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag);
            defer ring.deinit();
            for (HAIR_LEANS) |lean| for (HAIR_UNDER) |under| for (0..LO_WAYS) |way| {
                errdefer std.debug.print("hole {d}, seam {d}, turned {d}, leaning {d} zones, {d} under, way {d}\n", .{ hole, seam, turn, lean, under, way });
                const spin = Affine.rotate(vec.Y3, @as(f64, @floatFromInt(way)) * PI / LO_WAYS);
                const stand = Affine.rotate(vec.X3, PI / 2.0 + lean * tol.zone / HAIR_TUBE).compose(&spin);
                // Over it all the plane is as deep as its lean is there, twice the tube's radius out
                const slack = maWidth(HAIR_TUBE, under + 2 * lean) - maWidth(HAIR_TUBE, under - 2 * lean);
                try maFrames(&ring, stand, HAIR_TUBE - under * tol.zone, turn * major * maWidth(HAIR_TUBE, under), turn * major * slack);
            };
        }
    };
}

/// The rings squared off inside, a corner of their profile only touched by a wedge outside it: the
/// ring's radii, the corner's angle round the tube, where on the tube's top its arc is cut, how
/// far they lean, in zones over the corner's rim, and how far under it the plane is, in zones.
const PINCH_RINGS = [_]Vec2{ .{ 3, 1 }, .{ 7, 3 } };
const PINCH_CORNER: f64 = PI / 6.0;
const PINCH_SEAMS = [_]f64{ 0.7, 1.3, PI / 2.0 };
const PINCH_LEANS = [_]f64{ 0, 0.2, 0.33 };
const PINCH_UNDER = [_]f64{ -0.7, 0.3, 0.9 };

test "slice: a ring touched at its rim by another, the rim half on the plane and half over it, keeps its hole, wherever its seams are, in every frame (the review of 2026-12-26)" {
    // The rim's seams end at corners, for four of its edges meet there: the half in the plane was taken
    // as the ring's run there, and its other circle, with no mark, for no circle: 46.95 for 32.65
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (PINCH_RINGS) |radii| for (PINCH_SEAMS) |seam| {
        const major, const minor = radii;
        const corner = Vec2{ major + minor * @cos(PINCH_CORNER), minor * @sin(PINCH_CORNER) };
        const cut = Vec2{ major + minor * @cos(seam), minor * @sin(seam) };
        const low = Vec2{ major, -minor };
        const arc: primitives.OutlineArc = .{ .c = .{ major, 0 }, .r = minor, .ccw = true };
        const ring = [_]primitives.OutlineEdge{ .{ .a = corner, .b = cut, .arc = arc }, .{ .a = cut, .b = low, .arc = arc }, .{ .a = low, .b = corner } };
        const wedge = [_]Vec2{ corner, vec.add2(corner, .{ minor, -minor }), vec.add2(corner, .{ minor, -minor / 2 }) };
        const touching = [_]primitives.OutlineEdge{ .{ .a = wedge[0], .b = wedge[1] }, .{ .a = wedge[1], .b = wedge[2] }, .{ .a = wedge[2], .b = wedge[0] } };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &ring, &touching }, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag);
        defer solid.deinit();
        const inner = 2 * major - corner[0];
        const want = PI * (corner[0] - inner) * (corner[0] + inner);
        for (PINCH_LEANS) |zones| for (PINCH_UNDER) |under| for (0..8) |way| {
            errdefer std.debug.print("radii {any}, seam {d}, leaning {d} zones, {d} under, way {d}\n", .{ radii, seam, zones, under, way });
            const spin = Affine.rotate(vec.Y3, @as(f64, @floatFromInt(way)) * PI / 4.0);
            const stand = Affine.rotate(vec.X3, PI / 2.0 + zones * tol.zone / corner[0]).compose(&spin);
            try maFrames(&solid, stand, corner[1] - under * tol.zone, want, 40 * tol.zone * corner[0]);
        };
    };
}

/// The strips a plane cuts from a turned solid (`narrowProfile`): how wide, in zones, how much of a
/// turn, how far they lean, in zones over their radius, and how steep their two sides stand; the
/// profile is `NARROW_AT` from the axis.
const NARROW_WIDE = [_]f64{ 0.6, 0.98, 0.99, 1.01, 1.5, 1.99, 2.5 };
const NARROW_TURNS = [_]f64{ 0.02, 1.37, 2 * PI };
const NARROW_LEANS = [_]f64{ 0, 0.1, 0.2 };
const NARROW_AT: f64 = 2;
const NARROW_SLOPE: f64 = 10;

/// The profile of a ridge narrowing to its top, or of a groove to its floor, both at height 1.
fn narrowProfile(groove: bool) [7]Vec2 {
    const w = 1 / NARROW_SLOPE;
    if (groove) return .{ .{ 1, 0 }, .{ 3, 0 }, .{ 3, 2 }, .{ NARROW_AT + w, 2 }, .{ NARROW_AT, 1 }, .{ NARROW_AT - w, 2 }, .{ 1, 2 } };
    return .{ .{ 1, -1 }, .{ 3, -1 }, .{ 3, 0 }, .{ NARROW_AT + w, 0 }, .{ NARROW_AT, 1 }, .{ NARROW_AT - w, 0 }, .{ 1, 0 } };
}

test "slice: a ridge or a groove no wider than two zones at the plane is cut or refused below the feature size, never by a rule of the sheet's, in every frame (the review of 2026-12-26)" {
    // Its two arcs' ends stand on one ray from the axis: the edge between them was an arc of no
    // length, refused `edge_range_reversed` as a fault of the sheet, or `edge_too_short` or `sliver_face`
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var refused: usize = 0;
    for ([_]bool{ false, true }) |groove| for (NARROW_TURNS) |turn| {
        const profile = narrowProfile(groove);
        var outline: [profile.len]primitives.OutlineEdge = undefined;
        for (&outline, profile, 0..) |*e, p, i| e.* = .{ .a = p, .b = profile[(i + 1) % profile.len] };
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag);
        defer solid.deinit();
        for (NARROW_WIDE) |wide| for (NARROW_LEANS) |lean| for (0..16) |k| {
            errdefer std.debug.print("groove {}, turned {d}, {d} zones wide, leaning {d}, frame {d}\n", .{ groove, turn, wide, lean, k });
            const deep = wide / 2 * NARROW_SLOPE * tol.zone;
            const under = k % 4 >= 2;
            const spin = Affine.rotate(vec.Y3, @as(f64, @floatFromInt(k)) * 0.61);
            var place = placement(k % 4, k % 2 == 1, LK_MOVES[k / 8]).compose(&Affine.rotate(vec.X3, PI / 2.0 + lean * tol.zone / NARROW_AT)).compose(&spin);
            if (under) place = Affine.mirror(vec.Z3).compose(&place);
            const height = if (groove) 1 + deep else 1 - deep;
            var moved = try turned(&solid, place);
            defer moved.deinit();
            const got = try tiltOutcome(&moved, if (under) -height else height);
            errdefer std.debug.print("ended {any}\n", .{got});
            if (got.code) |code| {
                refused += 1;
                // One zone wide or two to rounding, somewhere along it, it may be either (D27)
                if (code != .at_tolerance or @min(@abs(wide - 1), @abs(wide - 2)) > lean) try testing.expectEqual(diagnostics.Code.below_feature_size, code);
                try testing.expect(wide <= 2);
                continue;
            }
            const strip = turn * NARROW_AT * wide * tol.zone;
            const want = if (groove) turn * (9 - 1) / 2 - strip else strip;
            // Its two sides may be welded: no strip. Leaning, it is wider on one side of the axis
            const leant = turn * NARROW_AT * 2 * lean / NARROW_SLOPE * tol.zone;
            const slack = leant + 1e-9 + strip * @as(f64, if (wide > 2) 1e-3 else 1);
            try testing.expectApproxEqAbs(want, got.area, slack);
        };
    };
    try testing.expect(refused > 0);
}

test "slice: a tilted hole's lip under which the plane passes is drawn straight while it bows less than the zone and bent past it, at the zone to rounding refused at the tolerance, in every frame (find nw)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]primitives.OutlineEdge{ .{ .a = .{ -3, -3 }, .b = .{ 3, -3 } }, .{ .a = .{ 3, -3 }, .b = .{ 3, 3 } }, .{ .a = .{ 3, 3 }, .b = .{ -3, 3 } }, .{ .a = .{ -3, 3 }, .b = .{ -3, -3 } } };
    const hole = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = false } }, .{ .a = .{ -1, 0 }, .b = .{ 1, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = false } } };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ &outer, &hole }, &diag);
    defer sheet.deinit();
    var plate = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 3 }, .{}, &diag);
    defer plate.deinit();
    const tilt = Affine.rotate(vec.X3, 0.6);
    // The hole's highest point, on the plate's upper face; the plane as far under it as the lip
    // over the plane bows by the zone, seen from over it, times each share
    const top = tilt.point(.{ 0, 1, 3 })[2];
    for ([_]f64{ 0.5, 0.999, 1, 1.001, 1.2 }, [_]?usize{ 4, 4, null, 6, 6 }) |share, edges| for (0..6) |k| {
        errdefer std.debug.print("{d} zones, frame {d}: {f}\n", .{ share, k, diag });
        var moved = try turned(&plate, Affine.rotate(vec.Z3, 0.61 * @as(f64, @floatFromInt(k))).compose(&tilt));
        defer moved.deinit();
        diag.clear();
        if (section.slice(talloc.allocator(), &moved, top - share * tol.zone * @tan(0.6), .{}, &diag)) |made| {
            var cut = made;
            defer cut.deinit();
            try testing.expectEqual(edges, cut.edges.items.len);
        } else |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
            try testing.expectEqual(edges, null);
        }
    };
}

test "slice: a pyramid's corner cut where the section is the zone wide to rounding is refused at the tolerance in every frame, at the origin and off it, naming no entity of the sheet's (finds nr, nv)" {
    // The section's right triangle has legs of 2 + √2 zones, so its area is the zone times half
    // its perimeter: the sheet's sliver rule at its limit. A hundredth of a zone under, a
    // feature too small; a hundredth over, a face
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };
    var pyramid = try primitives.polyhedron(talloc.allocator(), tol, &points, &triangles, &diag);
    defer pyramid.deinit();
    for ([_]struct { off: f64, code: ?diagnostics.Code }{ .{ .off = -0.01, .code = .below_feature_size }, .{ .off = 0, .code = .at_tolerance }, .{ .off = 0.01, .code = null } }) |cut| for ([_]Vec3{ vec.ZERO3, .{ 2, 1, 0 } }) |place| for (0..12) |k| {
        // At the origin the sheet is a few zones wide and its points the solid's still, rounded
        // at the solid's size
        errdefer std.debug.print("{d} zones off, at {any}, frame {d}\n", .{ cut.off, place, k });
        var moved = try turned(&pyramid, Affine.rotate(vec.Z3, 0.61 * @as(f64, @floatFromInt(k))).compose(&Affine.translate(place)));
        defer moved.deinit();
        diag.clear();
        const legs = (2 + @sqrt(2.0) + cut.off) * tol.zone;
        if (section.slice(talloc.allocator(), &moved, 1 - legs, .{}, &diag)) |made| {
            var sheet = made;
            sheet.deinit();
            try testing.expectEqual(cut.code, null);
        } else |err| {
            try testing.expectEqual(error.Degenerate, err);
            const f = diag.first().?;
            try testing.expectEqual(cut.code, f.code);
            try testing.expectEqual(.none, f.entity.kind);
        }
    };
}

const LrRing = struct {
    major: f64,
    minor: f64,

    fn off(self: LrRing, p: Vec3) f64 {
        return std.math.hypot(std.math.hypot(p[0], p[2]) - self.major, p[1]) - self.minor;
    }
};

/// A cone's height and radius, and how far past two zones a disc cut near its apex is, in bands
/// at the cone's size.
const DISC_CONES = [_][2]f64{ .{ 1, 0.05 }, .{ 100, 30 }, .{ 5000, 1000 } };
const DISC_SHARES = [_]f64{ -5, -1, 0, 1, 5 };

test "slice: a disc two zones across to the solid's rounding is refused at the tolerance, not as clearly too small or made (find ri)" {
    for (DISC_CONES) |size| for (DISC_SHARES) |share| {
        errdefer std.debug.print("a cone {d} high, {d} bands past two zones\n", .{ size[0], share });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var cone = try primitives.cone(testing.allocator, tol, size[1], 0, size[0], false, &diag);
        defer cone.deinit();
        const across = 2 * tol.zone + share * canonical.roundingAt(@max(size[0], size[1]));
        const made = section.slice(testing.allocator, &cone, size[0] - across / 2 * size[0] / size[1], .{}, &diag);
        if (share > 2) {
            var sheet = try made;
            sheet.deinit();
            continue;
        }
        try testing.expectError(error.Degenerate, made);
        try testing.expectEqual(if (share < -2) diagnostics.Code.below_feature_size else .at_tolerance, diag.first().?.code);
    };
}

test "slice: a neck the zone wide to the rounding of a far side's circle is refused at the tolerance, naming no vertex of the section (the review of find ri)" {
    // Between two notches' tips, which no edge joins, of a plate made at a finer tolerance. The
    // overlay reads the tips at the solid's size, apart; the section's check at the bowed
    // side's circle's reach, at the tolerance there
    talloc.begin();
    defer talloc.end();
    const fine = tolerance.Tolerance.fromZone(1e-6);
    for ([_]bool{ true, false }) |bowed| for (0..4) |k| {
        errdefer std.debug.print("bowed {}, turned {d}\n", .{ bowed, k });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const turn = Affine.rotate(vec.Z3, 0.7 * @as(f64, @floatFromInt(k)));
        const w = NECK_PLATE;
        const half = (tol.zone + NECK_SHARE * canonical.roundingAt(2 * NECK_RADIUS)) / 2;
        const drawn = [_]Vec3{ .{ w, -w, 0 }, .{ w, w, 0 }, .{ 1, w, 0 }, .{ 0, half, 0 }, .{ -1, w, 0 }, .{ -w, w, 0 }, .{ -w, -w, 0 }, .{ -1, -w, 0 }, .{ 0, -half, 0 }, .{ 1, -w, 0 } };
        var edges: [drawn.len]primitives.OutlineEdge = undefined;
        for (&edges, 0..) |*e, i| {
            const a = turn.point(drawn[i]);
            const b = turn.point(drawn[(i + 1) % drawn.len]);
            e.* = .{ .a = .{ a[0], a[1] }, .b = .{ b[0], b[1] } };
        }
        const centre = turn.point(.{ w - @sqrt(NECK_RADIUS * NECK_RADIUS - w * w), 0, 0 });
        if (bowed) edges[0].arc = .{ .c = .{ centre[0], centre[1] }, .r = NECK_RADIUS, .ccw = true };
        var sheet = try primitives.outlines(talloc.allocator(), fine, &.{&edges}, &diag);
        defer sheet.deinit();
        var plate = try sweep.extrude(talloc.allocator(), &sheet, vec.Z3, .{}, &diag);
        defer plate.deinit();
        const made = section.slice(talloc.allocator(), &plate, 0.5, .{ .tolerance = tol }, &diag);
        if (!bowed) {
            var section_sheet = try made;
            section_sheet.deinit();
            continue;
        }
        try testing.expectError(error.Degenerate, made);
        for (diag.findings.items) |f| {
            try testing.expectEqual(diagnostics.Code.at_tolerance, f.code);
            try testing.expectEqual(diagnostics.EntityKind.none, f.entity.kind);
        }
    };
}

test "slice: the end cut from a long bar, a corner the zone from the plane to what the bar's lines round by, is refused at the tolerance however it is turned, and past that decided alike (find pb's kin)" {
    // Read at the end's own size, the corner, computed on lines through the bar's far end, was on the
    // plane in some turns and off it in others: made in one, refused in the next
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const axis = vec.normalized(.{ 1, 2, 1 }).?;
    for (FAR_BAR_SHARES_WITHIN ++ FAR_BAR_SHARES_PAST) |share| {
        var first: ?diagnostics.Code = null;
        for (0..FAR_BAR_TURNS) |k| {
            errdefer std.debug.print("{d} bands off, turn {d}\n", .{ share, k });
            const move = Affine.rotate(vec.Z3, 0.5 * @as(f64, @floatFromInt(k))).compose(&Affine.rotate(axis, FAR_BAR_LEAN));
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            var long = try primitives.box(allocator, tol, FAR_BAR, 1, 1, false, &diag);
            defer long.deinit();
            var bar = try turned(&long, move.compose(&Affine.translate(.{ 3 - FAR_BAR, 0, 0 })));
            defer bar.deinit();
            var knife = try primitives.box(allocator, tol, 5, 6, 6, true, &diag);
            defer knife.deinit();
            var across = try turned(&knife, move);
            defer across.deinit();
            var end = try pipeline.boolean(allocator, &bar, &across, .intersection, .{}, &diag, null);
            defer end.deinit();
            var top: f64 = -std.math.inf(f64);
            for ([_]f64{ -2.5, 2.5 }) |x| for ([_]f64{ 0, 1 }) |y| for ([_]f64{ 0, 1 }) |z| {
                top = @max(top, move.point(.{ x, y, z })[2]);
            };
            const got = (try tiltOutcome(&end, top - tol.zone - share * canonical.roundingAt(FAR_BAR))).code;
            if (k == 0) first = got;
            try testing.expectEqual(first, got);
            if (@abs(share) < 1) try testing.expectEqual(.at_tolerance, got);
            if (@abs(share) > 1) try testing.expect(got != .at_tolerance);
        }
    }
}

/// How far from a refusal's limit a plane is, in D27's bands at the solid's farthest point: just
/// inside it and just past it, by more than the rounding of the heights.
const REACH_SHARES = [_]f64{ -1.03, -0.97, 0.97, 1.03 };

/// A body whose corners are at height `top` and whose farthest point from the origin is `reach` away.
const Reaching = struct { body: Body, top: f64, reach: f64 };

/// The solids a farthest point of every kind is on: a corner, an arc between its ends, an arc whose
/// far side the solid has not, a ball's, a ring's and a round wall's face, a ball's far side the
/// solid has not, a tip, and a foot farther than the far side of the ball over it.
const REACH_KINDS = 11;

fn reaching(kind: usize, diag: *Diagnostics) !Reaching {
    const allocator = talloc.allocator();
    const arc: primitives.OutlineArc = .{ .c = .{ 20, 0 }, .r = 3, .ccw = true };
    const reach: f64, var sheet: Body = switch (kind) {
        // A disc, its two arcs meeting nowhere near its farthest point
        0 => .{ 23, try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 20, 3 }, .b = .{ 20, -3 }, .arc = arc }, .{ .a = .{ 20, -3 }, .b = .{ 20, 3 }, .arc = arc } }}, diag) },
        // A dome away from the origin, and one towards it, whose circle reaches farther
        1 => .{ 23, try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 20, -3 }, .b = .{ 20, 3 }, .arc = arc }, .{ .a = .{ 20, 3 }, .b = .{ 18, 3 } }, .{ .a = .{ 18, 3 }, .b = .{ 18, -3 } }, .{ .a = .{ 18, -3 }, .b = .{ 20, -3 } } }}, diag) },
        2 => .{ std.math.hypot(@as(f64, 20.5), 3), try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 20, 3 }, .b = .{ 20, -3 }, .arc = arc }, .{ .a = .{ 20, -3 }, .b = .{ 20.5, -3 } }, .{ .a = .{ 20.5, -3 }, .b = .{ 20.5, 3 } }, .{ .a = .{ 20.5, 3 }, .b = .{ 20, 3 } } }}, diag) },
        // A bay cut from its far side, its circle reaching past it
        3 => .{ std.math.hypot(@as(f64, 22), 4), try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 18, -4 }, .b = .{ 22, -4 } }, .{ .a = .{ 22, -4 }, .b = .{ 22, -3 } }, .{ .a = .{ 22, -3 }, .b = .{ 22, 3 }, .arc = .{ .c = .{ 22, 0 }, .r = 3, .ccw = false } }, .{ .a = .{ 22, 3 }, .b = .{ 22, 4 } }, .{ .a = .{ 22, 4 }, .b = .{ 18, 4 } }, .{ .a = .{ 18, 4 }, .b = .{ 18, -4 } } }}, diag) },
        // A corner far out
        4 => .{ 20, try primitives.polygon(allocator, tol, &.{ .{ 0, 0 }, .{ 20, 0 }, .{ 1, 1 } }, diag) },
        else => .{ 0, try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 0, 0 }, .b = .{ 3, 0 } }, .{ .a = .{ 3, 0 }, .b = .{ 0, 3 }, .arc = .{ .c = .{ 0, 0 }, .r = 3, .ccw = true } }, .{ .a = .{ 0, 3 }, .b = .{ 0, 0 } } }}, diag) },
    };
    defer sheet.deinit();
    if (kind < 5) return .{ .body = try sweep.extrude(allocator, &sheet, vec.Z3, .{}, diag), .top = 1, .reach = std.math.hypot(reach, 1) };
    if (kind == 7) {
        // Part of a ring, its farthest point on its outside
        var tube = try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 5, -1 }, .b = .{ 5, 1 }, .arc = .{ .c = .{ 5, 0 }, .r = 1, .ccw = true } }, .{ .a = .{ 5, 1 }, .b = .{ 5, -1 } } }}, diag);
        defer tube.deinit();
        var part = try sweep.revolve(allocator, &tube, vec.ZERO3, vec.Y3, 2, .{}, diag);
        defer part.deinit();
        const stand = Affine.translate(.{ 4 * @cos(1.0), 4 * @sin(1.0), 0 }).compose(&Affine.rotate(vec.X3, PI / 2.0));
        return .{ .body = try turned(&part, stand), .top = 1, .reach = 10 };
    }
    if (kind == 9) {
        // A pointed block, no line or plane of it as far as its tip
        const points = [_]Vec3{ .{ 1, 0, 2 }, .{ 0, 1, 2 }, .{ -1, -1, 2 }, .{ 0.3, 0.2, -9 } };
        const triangles = [_][3]u32{ .{ 0, 1, 2 }, .{ 1, 0, 3 }, .{ 2, 1, 3 }, .{ 0, 2, 3 } };
        return .{ .body = try primitives.polyhedron(allocator, tol, &points, &triangles, diag), .top = 2, .reach = vec.length(points[3]) };
    }
    if (kind == 10) {
        // Part of a bullet: the ball's farthest point is on its face, and its foot is farther
        var profile = try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 0, -9 }, .b = .{ 3, -9 } }, .{ .a = .{ 3, -9 }, .b = .{ 3, 1 } }, .{ .a = .{ 3, 1 }, .b = .{ 0, 4 }, .arc = .{ .c = .{ 0, 1 }, .r = 3, .ccw = true } }, .{ .a = .{ 0, 4 }, .b = .{ 0, -9 } } }}, diag);
        defer profile.deinit();
        var part = try sweep.revolve(allocator, &profile, vec.ZERO3, vec.Y3, 2, .{}, diag);
        defer part.deinit();
        return .{ .body = try turned(&part, Affine.rotate(vec.X3, -PI / 2.0)), .top = 9, .reach = std.math.hypot(@as(f64, 9), 3) };
    }
    if (kind == 8) {
        // Part of a round wall, its farthest point between the ends of its rims
        var wall = try primitives.outlines(allocator, tol, &.{&.{ .{ .a = .{ 4, 0 }, .b = .{ 5, 0 } }, .{ .a = .{ 5, 0 }, .b = .{ 5, 1 } }, .{ .a = .{ 5, 1 }, .b = .{ 4, 1 } }, .{ .a = .{ 4, 1 }, .b = .{ 4, 0 } } }}, diag);
        defer wall.deinit();
        var part = try sweep.revolve(allocator, &wall, vec.ZERO3, vec.Y3, 2, .{}, diag);
        defer part.deinit();
        const stand = Affine.translate(.{ 4 * @cos(1.0), 4 * @sin(1.0), 0 }).compose(&Affine.rotate(vec.X3, PI / 2.0));
        return .{ .body = try turned(&part, stand), .top = 1, .reach = std.math.hypot(@as(f64, 9), 1) };
    }
    // An eighth of a ball, bulging away from the origin or towards it
    var eighth = try sweep.revolve(allocator, &sheet, vec.ZERO3, vec.Y3, PI / 2.0, .{}, diag);
    defer eighth.deinit();
    const out = Affine.mirror(vec.Z3);
    if (kind == 5) return .{ .body = try turned(&eighth, Affine.translate(.{ 2, 2, 2 }).compose(&out)), .top = 5, .reach = 2 * @sqrt(3.0) + 3 };
    return .{ .body = try turned(&eighth, Affine.translate(.{ 5, 5, 5 }).compose(&Affine.mirror(vec.X3)).compose(&Affine.mirror(vec.Y3))), .top = 5, .reach = 5 * @sqrt(3.0) };
}

test "slice: the size a corner's height is rounded at is how far the solid reaches: its farthest corner, or point of an arc, a ball or a ring, never one its circle or sphere alone has, in every frame" {
    // At its corners alone a dome is a size too small, and at its whole circle a bay too large:
    // a plane as near the band's edge is refused by the one and made by the other
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..REACH_KINDS) |kind| {
        var it = try reaching(kind, &diag);
        defer it.body.deinit();
        for (REACH_SHARES) |share| for (0..8) |k| {
            errdefer std.debug.print("kind {d}, {d} bands off, frame {d}\n", .{ kind, share, k });
            const under = k % 3 == 1;
            var place = placement(k % 4, k >= 4, vec.ZERO3);
            if (under) place = Affine.mirror(vec.Z3).compose(&place);
            var moved = try turned(&it.body, place);
            defer moved.deinit();
            const h = it.top - tol.zone - share * canonical.roundingAt(it.reach);
            const got = try tiltOutcome(&moved, if (under) -h else h);
            try testing.expectEqual(@abs(share) < 1, got.code == .at_tolerance);
        };
    }
}

/// The same as `maFrames` about the origin alone, for what is told apart by less than the rounding
/// of coordinates far out; to rounding of the solid's size.
fn nearFrames(solid: *const Body, stand: Affine, height: f64, want: f64, slack: f64) !void {
    for (0..8) |k| {
        errdefer std.debug.print("frame {d}\n", .{k});
        const under = k % 3 == 1;
        var place = placement(k % 4, k >= 4, vec.ZERO3).compose(&stand);
        if (under) place = Affine.mirror(vec.Z3).compose(&place);
        var moved = try turned(solid, place);
        defer moved.deinit();
        const got = try tiltOutcome(&moved, if (under) -height else height);
        errdefer std.debug.print("ended {any}, wanted {e}\n", .{ got, want });
        try testing.expectEqual(null, got.code);
        try testing.expectApproxEqAbs(want, got.area, slack);
    }
}

/// How far the pole of a wedge of a ball is from the ball's highest point, in zones, and where in
/// the wedge's turn that point is: within the zone of the pole, or of a wall past it.
const BESIDE_POLES = [_][2]f64{ .{ 0.3, 0 }, .{ 0.9, 0 }, .{ 0.3, 1 }, .{ 0.9, 1 }, .{ 0.9, BESIDE_TURN }, .{ 0.9, -2 }, .{ 3, 0.2 }, .{ 3, BESIDE_TURN - 0.2 } };
const BESIDE_TURN: f64 = 2;

test "slice: a wedge of a ball whose edge passes by the ball's highest point, the zone over the plane to rounding, has no section there, its pole on the plane, in every frame" {
    // The highest point is the edges' there, and they turn or end on the plane: asked of the face
    // too, it was refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 0.1, 1 }) |r| {
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = .{ 0, -r }, .b = .{ 0, r }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } }, .{ .a = .{ 0, r }, .b = .{ 0, -r } } }}, &diag);
        defer half.deinit();
        var wedge = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, BESIDE_TURN, .{}, &diag);
        defer wedge.deinit();
        for (BESIDE_POLES) |beside| for ([_]f64{ -0.5, 0, 0.5 }) |share| for ([_]f64{ 1, -1 }) |pole| {
            const zones, const at = beside;
            errdefer std.debug.print("radius {d}, the pole {d} zones off towards {d}, {d} bands\n", .{ r, zones, at, share });
            // The highest point at `at` of the wedge's turn, which goes from 0 to `BESIDE_TURN`
            const stand = Affine.rotate(vec.Y3, -zones * tol.zone / r).compose(&Affine.rotate(vec.Z3, -at * pole)).compose(&Affine.rotate(vec.X3, pole * PI / 2.0));
            try nearFrames(&wedge, stand, r - tol.zone + share * canonical.roundingAt(r), 0, 0);
        };
    }
}

test "slice: a ball, whole or cut flat, whose pole is the zone from the plane to rounding is cut in its disc: a pole is a point of it as any other, in every frame" {
    talloc.begin();
    defer talloc.end();
    for (POLE_RADII) |r| for ([_]f64{ -0.6, 0.4 }) |cap| for ([_]f64{ 0.4, 1.1, 2 }) |lean| for ([_]f64{ -0.6, 0, 0.6 }) |share| for ([_]f64{ -1, 1 }) |way| {
        errdefer std.debug.print("radius {d}, cut at {d}, leaning {d}, {d} bands\n", .{ r, cap, lean, share });
        var ball = try loBall(r, cap * r);
        defer ball.deinit();
        const stand = Affine.rotate(vec.X3, lean);
        const h = -stand.vector(vec.Y3)[2] * r + way * (tol.zone + share * canonical.roundingAt(r));
        try maFrames(&ball, stand, h, loArea(r, cap * r, stand.vector(vec.Y3), h), 1e-9 * r * r);
    };
}

test "slice: a ball cut flat, its highest and its lowest point both on the edge of one of its two faces, is cut once: the segment, not the disc, in every frame" {
    // Gathered with the first face, the second is not sliced again: alone it has no edge
    talloc.begin();
    defer talloc.end();
    for (POLE_RADII) |r| for (LO_CAPS) |cap| for ([_]f64{ 0, 1e-7, PI }) |spin| for ([_]f64{ -0.5, 0.1, 0.8 }) |h| {
        errdefer std.debug.print("radius {d}, cut at {d}, spun {e}, at {d}\n", .{ r, cap, spin, h });
        var ball = try loBall(r, cap * r);
        defer ball.deinit();
        const stand = Affine.rotate(vec.Y3, PI / 2.0 + spin);
        try maFrames(&ball, stand, h * r, loArea(r, cap * r, stand.vector(vec.Y3), h * r), 1e-9 * r * r);
    };
}

test "slice: part of a ring leaning steeply, the plane under its highest point and over its edges, is refused, not empty, whichever way it leans, in every frame" {
    // The highest point is where the ring leans to, which only the lean tells: read anywhere else, it
    // was none of the face's, and the slice empty
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 0, 0.8, 2.9 }) |from| for ([_]f64{ 0.2, 0.7, 1.2 }) |lean| for (0..4) |k| {
        errdefer std.debug.print("from {d}, leaning {d}, frame {d}\n", .{ from, lean, k });
        var ring = try topRing(5, 1, 2, &diag);
        defer ring.deinit();
        const under = k % 2 == 1;
        // The middle of the part to +x, then +x up
        var stand = placement(k, k >= 2, vec.ZERO3).compose(&Affine.rotate(vec.Z3, from)).compose(&Affine.rotate(vec.Y3, -lean)).compose(&Affine.rotate(vec.Z3, -1)).compose(&Affine.rotate(vec.X3, PI / 2.0));
        if (under) stand = Affine.mirror(vec.Z3).compose(&stand);
        var moved = try turned(&ring, stand);
        defer moved.deinit();
        const h = 5 * @sin(lean) + 1 - 3 * tol.zone;
        const f = try expectRefused(&moved, if (under) -h else h, error.NotImplemented);
        try testing.expectEqual(.not_implemented, f.code);
    };
}

test "slice: a rim's highest point the zone under the plane, or its lowest the zone over it, to rounding, decides nothing and is cut; the other way about it is a touch or a crossing, refused, in every frame" {
    // A highest point no higher than its neighbours crosses only past the zone over the plane, a
    // lowest one only under it; whichever side it is read on else, the cut is the same
    talloc.begin();
    defer talloc.end();
    for (POLE_RADII) |r| for (LO_CAPS) |cap| for ([_]f64{ 0.5, 1.3, 2.4 }) |lean| for ([_]f64{ 1, -1 }) |end| for ([_]f64{ 1, -1 }) |way| for ([_]f64{ -0.6, 0, 0.6 }) |share| {
        errdefer std.debug.print("radius {d}, cut at {d}, leaning {d}, its end {d}, the plane {d} of it, {d} bands\n", .{ r, cap, lean, end, way, share });
        var ball = try loBall(r, cap * r);
        defer ball.deinit();
        const stand = Affine.rotate(vec.X3, lean);
        const n = stand.vector(vec.Y3);
        const rim = cap * r * n[2] + end * r * @sqrt(1 - cap * cap) * @sqrt(1 - n[2] * n[2]);
        const h = rim + way * (tol.zone + share * canonical.roundingAt(r));
        // The plane over the rim's highest point, or under its lowest
        if (way == end) {
            try maFrames(&ball, stand, h, loArea(r, cap * r, n, h), 1e-9 * r * r);
            continue;
        }
        for (0..8) |k| {
            const under = k % 3 == 1;
            var place = placement(k % 4, k >= 4, vec.ZERO3).compose(&stand);
            if (under) place = Affine.mirror(vec.Z3).compose(&place);
            var moved = try turned(&ball, place);
            defer moved.deinit();
            try testing.expectEqual(.at_tolerance, (try tiltOutcome(&moved, if (under) -h else h)).code);
        }
    };
}

/// How far a rim's highest or lowest point is from the plane, in zones.
const BITE_ZONES = [_]f64{ -3, -1.4, -0.9, -0.3, -3e-6, 3e-6, 0.3, 0.9, 1.4, 3 };

test "slice: a ball cut flat, the rim's highest or lowest point beside the plane, is the disc less the bite the flat side takes, wherever the bite is, in every frame" {
    // Cut along its exact circle between two crossings a hair apart, the way round is told at one
    // of them: told elsewhere on the circle, the bite was the section, or nothing
    talloc.begin();
    defer talloc.end();
    for (POLE_RADII) |r| for (LO_CAPS) |cap| for ([_]f64{ 0, 0.8 }) |spin| for ([_]f64{ 0.5, 1.3, 2.4 }) |lean| for ([_]f64{ 1, -1 }) |end| for (BITE_ZONES) |zones| {
        errdefer std.debug.print("radius {d}, cut at {d}, spun {d}, leaning {d}, its end {d}, the plane {d} zones over it\n", .{ r, cap, spin, lean, end, zones });
        var ball = try loBall(r, cap * r);
        defer ball.deinit();
        const stand = Affine.rotate(vec.X3, lean).compose(&Affine.rotate(vec.Y3, spin));
        const n = stand.vector(vec.Y3);
        const h = cap * r * n[2] + end * r * @sqrt(1 - cap * cap) * @sqrt(1 - n[2] * n[2]) + zones * tol.zone;
        // A bite of a zone's height left out or kept: its width by the zone over the flat side's slope
        const bite = 2 * @sqrt(2 * r * 4 * tol.zone) * tol.zone * 4;
        const want = loArea(r, cap * r, n, h);
        // The bite alone, where the ball is on its other side, is a strip too narrow or none
        if (want > bite) try maFrames(&ball, stand, h, want, bite);
    };
}

/// The rings whose tube ends beside its crown: their radii; how far from the crown the end is, in the
/// tube's reach at the zone; how much of a turn they are; how far they lean, in zones over their
/// outer diameter; and how far under the crown the plane is, in zones.
const ENDED_RINGS = [_][2]f64{ .{ 5, 1 }, .{ 13, 4 } };
const ENDED_AT = [_]f64{ -1.6, -0.7, 0, 0.5, 1.37 };
const ENDED_TURNS = [_]f64{ 2 * PI, 1.4, 4.4 };
const ENDED_LEANS = [_]f64{ 0, 0.4, 0.9 };
const ENDED_UNDER = [_]f64{ 0.6, 1.2, 1.7, 4 };

/// A ring's upper half of its tube beyond its end `at` from its axis, or within it.
const EndedRing = struct {
    major: f64,
    minor: f64,
    at: f64,
    outside: bool,
    turn: f64,
    lean: f64,
    way: f64,

    /// What of the ring, leaning by `lean` over its major radius towards `way` of its turn, is
    /// over the plane `under` under its crown at the axis.
    fn area(self: EndedRing, under: f64) f64 {
        var sum: f64 = 0;
        for (0..TOP_STRIPS) |i| {
            const u = self.turn * (@as(f64, @floatFromInt(i)) + 0.5) / TOP_STRIPS;
            const deep = under + self.lean * @cos(u - self.way);
            if (deep <= 0) continue;
            const half = @sqrt(deep * (2 * self.minor - deep));
            const low = if (self.outside) @max(self.at, self.major - half) else self.major - half;
            const high = if (self.outside) self.major + half else @min(self.at, self.major + half);
            if (high > low) sum += (high - low) * (high + low) / 2;
        }
        return sum * self.turn / TOP_STRIPS;
    }
};

/// The ring's sheet: the tube's upper half beyond `at` or within it, squared off under it.
fn endedSheet(it: EndedRing, diag: *Diagnostics) !Body {
    const x = it.at - it.major;
    const p = Vec2{ it.at, @sqrt((it.minor - x) * (it.minor + x)) };
    const side = it.major + if (it.outside) it.minor else -it.minor;
    const arc: primitives.OutlineArc = .{ .c = .{ it.major, 0 }, .r = it.minor, .ccw = true };
    const low = -it.minor;
    const outline = if (it.outside) [_]primitives.OutlineEdge{
        .{ .a = .{ side, 0 }, .b = p, .arc = arc },
        .{ .a = p, .b = .{ p[0], low } },
        .{ .a = .{ p[0], low }, .b = .{ side, low } },
        .{ .a = .{ side, low }, .b = .{ side, 0 } },
    } else [_]primitives.OutlineEdge{
        .{ .a = p, .b = .{ side, 0 }, .arc = arc },
        .{ .a = .{ side, 0 }, .b = .{ side, low } },
        .{ .a = .{ side, low }, .b = .{ p[0], low } },
        .{ .a = .{ p[0], low }, .b = p },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&outline}, diag);
}

test "slice: a ring rounded up to beside its crown, or just past it, whole and in part, leaning within the zone, is cut within the zone in height, whichever way it leans, in every frame" {
    // With its rim at the crown to rounding, a mark there was on the outer circle of the ring's
    // trace or the inner one by that rounding, and the starts and ends on each not as many: refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var case: usize = 0;
    for (ENDED_RINGS) |radii| for (ENDED_AT) |share| for ([_]bool{ true, false }) |outside| for (ENDED_TURNS) |turn| {
        const major, const minor = radii;
        var it: EndedRing = .{ .major = major, .minor = minor, .at = major + share * @sqrt(2 * minor * tol.zone), .outside = outside, .turn = turn, .lean = 0, .way = 0 };
        var sheet = try endedSheet(it, &diag);
        defer sheet.deinit();
        var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag);
        defer ring.deinit();
        for (ENDED_LEANS) |zones| for (ENDED_UNDER) |under| for ([_]f64{ 0.4, 2, 4 }) |way| {
            errdefer std.debug.print("radii {any}, ended {d} reaches off, outside {}, turn {d}, leaning {d} zones to {d}, {d} zones under the crown\n", .{ radii, share, outside, turn, zones, way, under });
            it.lean = zones * tol.zone * major / (2 * (major + minor));
            it.way = way;
            // Its turn's `way` to +x, then +x up
            const stand = Affine.rotate(vec.Y3, -it.lean / major).compose(&Affine.rotate(vec.Z3, -way)).compose(&Affine.rotate(vec.X3, PI / 2.0));
            const least = it.area((under - 1) * tol.zone);
            const most = it.area((under + 1) * tol.zone);
            const slack = LK_STRIPS_CLOSE * most + 4 * PI * major * LO_MOVED;
            case += 1;
            const over = case % 2 == 0;
            var place = Affine.translate(LK_MOVES[case / 8 % 2]).compose(&placement(case % 4, case % 3 == 0, vec.ZERO3)).compose(&stand);
            if (over) place = Affine.mirror(vec.Z3).compose(&place);
            var moved = try turned(&ring, place);
            defer moved.deinit();
            const h = minor - under * tol.zone;
            const got = try tiltOutcome(&moved, if (over) -h else h);
            errdefer std.debug.print("ended {any}, between {e} and {e}\n", .{ got, least, most });
            try testing.expectEqual(null, got.code);
            try testing.expect(got.area >= least - slack and got.area <= most + slack);
        };
    };
}

/// Parts of a ring whose highest point is between their ends: how far from the crown their walls are,
/// in the tube's reach at the zone; how much of a turn they are; and how far under the crown the
/// plane is, in zones, past the zone of it there and within the zone at the ends.
const BOWED_AT = [_]f64{ -40, -1.21, 1.37, 40 };
const BOWED_TURNS = [_]f64{ 4.4, 5.2, 6 };
const BOWED_LEAN: f64 = 0.9;
const BOWED_UNDER = [_]f64{ 0.87, 0.93, 1.03 };

test "slice: a part of a ring leaning within the zone, its crown past the zone over the plane only between its ends, has its section, in every frame" {
    // No end of it crossed the plane by the shared readings, and it was left out unsaid; its wall on the
    // plane, a run of it took the only marks there were
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (ENDED_RINGS) |radii| for (BOWED_AT) |share| for (BOWED_TURNS) |turn| {
        const major, const minor = radii;
        const lean = BOWED_LEAN * tol.zone * major / (2 * (major + minor));
        const it: EndedRing = .{ .major = major, .minor = minor, .at = major + share * @sqrt(2 * minor * tol.zone), .outside = share < 0, .turn = turn, .lean = lean, .way = turn / 2 };
        var sheet = try endedSheet(it, &diag);
        defer sheet.deinit();
        var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag);
        defer ring.deinit();
        const stand = Affine.rotate(vec.Y3, -lean / major).compose(&Affine.rotate(vec.Z3, -it.way)).compose(&Affine.rotate(vec.X3, PI / 2.0));
        for (BOWED_UNDER) |under| {
            errdefer std.debug.print("radii {any}, ended {d} reaches off, turn {d}, {d} zones under the crown\n", .{ radii, share, turn, under });
            const least = it.area((under - 1) * tol.zone);
            const most = it.area((under + 1) * tol.zone);
            try nearFrames(&ring, stand, minor - under * tol.zone, (least + most) / 2, (most - least) / 2 + 4 * PI * major * LO_MOVED);
        }
    };
}

/// Parts of a ring whose crown is past the zone over the plane at one of their ends alone: how far from
/// the crown their walls are, in the tube's reach at the zone; how much of a turn they are; how far
/// under the crown the plane is, in zones, at their middle; and the turns they are asked in.
const ONE_END_AT = [_]f64{ -0.75, -0.6, 0.6, 0.75 };
const ONE_END_TURNS = [_]f64{ 1.3, 2.9 };
const ONE_END_UNDER = [_]f64{ 0.9, 1, 1.1 };
const ONE_END_SPINS = 8;

test "slice: a part of a ring leaning across its turn, its crown past the zone over the plane at one end alone, its wall within the zone of it, has its section, in every frame" {
    // The crown of the end on the plane parts the two circles of the ring's trace, and was asked of
    // the one it was on by what the ring leans, or by rounding: refused `below_feature_size` or made
    // by which, in one frame of six made and in five not (the review of the conditions' audit)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (ENDED_RINGS) |radii| for (ONE_END_AT) |share| for (ONE_END_TURNS) |turn| {
        const major, const minor = radii;
        const lean = BOWED_LEAN * tol.zone * major / (2 * (major + minor));
        const it: EndedRing = .{ .major = major, .minor = minor, .at = major + share * @sqrt(2 * minor * tol.zone), .outside = share < 0, .turn = turn, .lean = lean, .way = turn / 2 + PI / 2.0 };
        var sheet = try endedSheet(it, &diag);
        defer sheet.deinit();
        var ring = try sweep.revolve(talloc.allocator(), &sheet, vec.ZERO3, vec.Y3, turn, .{}, &diag);
        defer ring.deinit();
        for (0..ONE_END_SPINS) |spin| {
            const stand = Affine.rotate(vec.Z3, @floatFromInt(spin)).compose(&Affine.rotate(vec.Y3, -lean / major)).compose(&Affine.rotate(vec.Z3, -it.way)).compose(&Affine.rotate(vec.X3, PI / 2.0));
            for (ONE_END_UNDER) |under| {
                errdefer std.debug.print("radii {any}, ended {d} reaches off, turn {d}, {d} zones under the crown, turned {d}\n", .{ radii, share, turn, under, spin });
                const least = it.area((under - 1) * tol.zone);
                const most = it.area((under + 1) * tol.zone);
                try nearFrames(&ring, stand, minor - under * tol.zone, (least + most) / 2, (most - least) / 2 + 4 * PI * major * LO_MOVED);
            }
        }
    };
}

/// A block with a scoop along its top: where its two lips are, across it and in height in zones; how far
/// over them the scoop's axis is; the slope beside them, up to its ridge; how long it is, how far it
/// rises along its length, in zones, and how far from the plane its lips are.
const SCOOP_LIPS = [2]Vec2{ .{ 1.06, 0.228 }, .{ 1.8, 0.49 } };
const SCOOP_OVER: f64 = 1.2;
const SCOOP_RIDGE = Vec2{ 0.4, 0.05 };
const SCOOP_FOOT = [2]f64{ -2.4, 2.4 };
const SCOOP_DEEP: f64 = 2;
const SCOOP_LONG = [_]f64{ 0.17, 1 };
const SCOOP_RISES = [_]f64{ 0, 0.32, -0.32, 0.61, -0.61 };
const SCOOP_UNDER = [_]f64{ -0.37, 0.13, 0.25 };

test "slice: a block with a scoop whose two lips are on the plane, leaning within the zone, is cut up to the scoop, in every frame" {
    // Both ends of the scoop's end arcs are on the plane, and each of its two edges there lies in it or
    // not by where its ends are: a run taken with the other end of an arc had the slice refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a = Vec2{ SCOOP_LIPS[0][0], SCOOP_LIPS[0][1] * tol.zone };
    const b = Vec2{ SCOOP_LIPS[1][0], SCOOP_LIPS[1][1] * tol.zone };
    const c = Vec2{ (a[0] + b[0]) / 2 - SCOOP_OVER * (b[1] - a[1]) / (b[0] - a[0]), (a[1] + b[1]) / 2 + SCOOP_OVER };
    const low = [2]Vec2{ .{ SCOOP_FOOT[0], -SCOOP_DEEP }, .{ SCOOP_FOOT[1], -SCOOP_DEEP } };
    const outline = [_]primitives.OutlineEdge{
        .{ .a = b, .b = a, .arc = .{ .c = c, .r = std.math.hypot(a[0] - c[0], a[1] - c[1]), .ccw = false } },
        .{ .a = a, .b = SCOOP_RIDGE },
        .{ .a = SCOOP_RIDGE, .b = low[0] },
        .{ .a = low[0], .b = low[1] },
        .{ .a = low[1], .b = b },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    // Where the far side of the ridge is as high as the lips
    const left = SCOOP_RIDGE[0] - (SCOOP_RIDGE[0] - low[0][0]) * SCOOP_RIDGE[1] / (SCOOP_RIDGE[1] + SCOOP_DEEP);
    for (SCOOP_LONG) |long| {
        var block = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, long }, .{}, &diag);
        defer block.deinit();
        for (SCOOP_RISES) |rise| for (SCOOP_UNDER) |under| {
            errdefer std.debug.print("{d} long, rising {d} zones, {d} zones under its lips\n", .{ long, rise, under });
            const stand = Affine.rotate(vec.X3, PI / 2.0 - rise * tol.zone / long);
            // A zone in height is this much along the gentlest slope there, from the lip to the ridge
            const slope = SCOOP_RIDGE[1] / (a[0] - SCOOP_RIDGE[0]);
            try nearFrames(&block, stand, -under * tol.zone, (a[0] - left) * long, 4 * tol.zone / slope * (long + 1));
        };
    }
}

/// A roof's upper outline from left to right, `r` the radius of its domes: straight between two
/// points, or bent up by an arc whose centre is under `c`.
const RoofEdge = struct { a: Vec2, b: Vec2, c: ?Vec2 = null };

/// How long the roofs are; how wide their profiles, in the reach of a dome of `ROOF_R` at the zone;
/// how far they rise along their length, in zones; and how far under their domes' crown the plane
/// is, in zones.
const ROOF_R: f64 = 2;
const ROOF_LONG: f64 = 7;
const ROOF_KINDS = 7;
/// The teeth of the saws, their heights in zones over the domes' crown, and how far apart they are: two
/// neighbours past the angular tolerance from level.
const ROOF_TEETH = [2][5]f64{ .{ -0.431, -1.272, 1.633, 0.274, 1.168 }, .{ -3.033, 0.874, -0.187, 0.874, -2.063 } };
const ROOF_TOOTH: f64 = 5e-4;
const ROOF_MOST = 5;
const ROOF_REACH: f64 = @sqrt(2 * ROOF_R * 1e-5);
const ROOF_RISES = [_]f64{ 0, 0.35, 0.83, -0.83 };
const ROOF_UNDER = [_]f64{ -0.6, 0.6, 1.23, 1.7, 2.6, 5 };

/// A point of the dome over `c`, `x` from its middle.
fn onDome(c: Vec2, x: f64) Vec2 {
    return .{ c[0] + x, c[1] + @sqrt((ROOF_R - x) * (ROOF_R + x)) };
}

/// The roofs: a dome ended beside its crown, with a wall or a flat from there; two domes and the
/// valley between them; three; a dome with a slot in it; and two saws, higher by `share`.
fn roofOf(kind: usize, share: f64, held: *[ROOF_MOST]RoofEdge) []const RoofEdge {
    const x = share * ROOF_REACH;
    const c = Vec2{ 0, -ROOF_R };
    const side = Vec2{ 1.5, onDome(c, 1.5)[1] };
    const other = Vec2{ -1.5, side[1] };
    held.* = switch (kind) {
        0 => .{ .{ .a = onDome(c, x), .b = side, .c = c }, undefined, undefined, undefined, undefined },
        1 => .{ .{ .a = .{ -1, onDome(c, x)[1] }, .b = onDome(c, x) }, .{ .a = onDome(c, x), .b = side, .c = c }, undefined, undefined, undefined },
        2 => blk: {
            const d = @abs(x) + 0.1 * ROOF_REACH;
            const l = Vec2{ -d, -ROOF_R };
            const r = Vec2{ d, -ROOF_R };
            break :blk .{ .{ .a = onDome(l, -1), .b = .{ 0, onDome(l, d)[1] }, .c = l }, .{ .a = .{ 0, onDome(r, -d)[1] }, .b = onDome(r, 1), .c = r }, undefined, undefined, undefined };
        },
        3 => blk: {
            const d = 2 * (@abs(x) + 0.1 * ROOF_REACH);
            const l = Vec2{ -d, -ROOF_R };
            const r = Vec2{ d, -ROOF_R };
            break :blk .{ .{ .a = onDome(l, -1), .b = onDome(l, d / 2), .c = l }, .{ .a = onDome(c, -d / 2), .b = onDome(c, d / 2), .c = c }, .{ .a = onDome(r, -d / 2), .b = onDome(r, 1), .c = r }, undefined, undefined };
        },
        5, 6 => blk: {
            const teeth = ROOF_TEETH[kind - 5];
            for (held[0..4], teeth[0..4], teeth[1..], 0..) |*e, a, b, i| {
                const at = (@as(f64, @floatFromInt(i)) - 2) * ROOF_TOOTH;
                e.* = .{ .a = .{ at, (a + share) * tol.zone }, .b = .{ at + ROOF_TOOTH, (b + share) * tol.zone } };
            }
            break :blk held.*;
        },
        else => .{ .{ .a = other, .b = onDome(c, x), .c = c }, .{ .a = onDome(c, x), .b = .{ x + 0.0043, -0.5 } }, .{ .a = .{ x + 0.0043, -0.5 }, .b = onDome(c, x + 0.0087) }, .{ .a = onDome(c, x + 0.0087), .b = side, .c = c }, undefined },
    };
    return held[0..([_]usize{ 1, 2, 2, 3, 4, 4, 4 })[kind]];
}

/// How much of the roof's width is over the height `y`.
fn roofWidth(edges: []const RoofEdge, y: f64) f64 {
    var sum: f64 = 0;
    for (edges) |e| {
        var low = e.a[0];
        var high = e.b[0];
        if (e.c) |c| {
            const up = y - c[1];
            if (up >= ROOF_R) continue;
            const half = @sqrt((ROOF_R - up) * (ROOF_R + up));
            low = @max(low, c[0] - half);
            high = @min(high, c[0] + half);
        } else if (e.a[1] == e.b[1]) {
            if (y >= e.a[1]) continue;
        } else {
            const at = e.a[0] + (y - e.a[1]) / (e.b[1] - e.a[1]) * (e.b[0] - e.a[0]);
            if (e.b[1] > e.a[1]) low = @max(low, at) else high = @min(high, at);
        }
        sum += @max(0, high - low);
    }
    return sum;
}

/// The area of the roof, rising by `rise` over its length, over the height `y` at its middle.
fn roofArea(edges: []const RoofEdge, rise: f64, y: f64) f64 {
    var sum: f64 = 0;
    for (0..TOP_STRIPS) |i| sum += roofWidth(edges, y - rise * ((@as(f64, @floatFromInt(i)) + 0.5) / TOP_STRIPS - 0.5));
    return sum * ROOF_LONG / TOP_STRIPS;
}

/// The roof's solid, `ROOF_LONG` long along z.
fn roofBody(top: []const RoofEdge, diag: *Diagnostics) !Body {
    var outline: [ROOF_MOST + 3]primitives.OutlineEdge = undefined;
    // Along the top from right to left, then down and back under it
    for (top, 0..) |_, i| {
        const e = top[top.len - 1 - i];
        outline[i] = .{ .a = if (i > 0) outline[i - 1].b else e.b, .b = e.a, .arc = if (e.c) |c| .{ .c = c, .r = ROOF_R, .ccw = true } else null };
    }
    const l = outline[top.len - 1].b;
    const r = outline[0].a;
    const feet = [2]Vec2{ .{ l[0], -ROOF_R }, .{ r[0], -ROOF_R } };
    outline[top.len..][0..3].* = .{ .{ .a = l, .b = feet[0] }, .{ .a = feet[0], .b = feet[1] }, .{ .a = feet[1], .b = r } };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{outline[0 .. top.len + 3]}, diag);
    defer sheet.deinit();
    return sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, ROOF_LONG }, .{}, diag);
}

test "slice: a lying roof of domes ended by a wall, a flat, each other or a slot beside their crowns, or of a saw's teeth, rising within the zone, is cut within the zone in height; refused only where the plane leaves a dome along its length; in every frame" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var case: usize = 0;
    for (0..ROOF_KINDS) |kind| for (ENDED_AT) |share| {
        var held: [ROOF_MOST]RoofEdge = undefined;
        const top = roofOf(kind, share, &held);
        errdefer std.debug.print("roof {d}, ended {d} reaches off: {f}\n", .{ kind, share, diag });
        var roof = try roofBody(top, &diag);
        defer roof.deinit();
        for (ROOF_RISES) |zones| for (ROOF_UNDER) |under| for (0..3) |_| {
            errdefer std.debug.print("roof {d}, ended {d} reaches off, rising {d} zones, {d} zones under the crown\n", .{ kind, share, zones, under });
            const rise = zones * tol.zone;
            const h = -under * tol.zone;
            const least = roofArea(top, rise, h + tol.zone);
            const most = roofArea(top, rise, h - tol.zone);
            // Along −y, its middle over the origin, its end at z = 0 the higher
            const stand = Affine.rotate(vec.X3, PI / 2.0 + rise / ROOF_LONG).compose(&Affine.translate(.{ 0, 0, -ROOF_LONG / 2 }));
            case += 1;
            const over = case % 2 == 0;
            var place = Affine.translate(LK_MOVES[case / 8 % 2]).compose(&placement(case % 4, case % 3 == 0, vec.ZERO3)).compose(&stand);
            if (over) place = Affine.mirror(vec.Z3).compose(&place);
            var moved = try turned(&roof, place);
            defer moved.deinit();
            const got = try tiltOutcome(&moved, if (over) -h else h);
            errdefer std.debug.print("ended {any}, between {e} and {e}\n", .{ got, least, most });
            if (got.code) |code| {
                try testing.expectEqual(.below_feature_size, code);
                // A saw has no dome, and one whose corner is on the plane with its crown is cut to there
                try testing.expect(kind < 5 and @abs(under - 1) < @abs(zones) / 2);
                try testing.expect(kind > 0 or @abs(share) > 1 or under < 1);
                continue;
            }
            const slack = LK_STRIPS_CLOSE * most + 2 * ROOF_LONG * LO_MOVED;
            try testing.expect(got.area >= least - slack and got.area <= most + slack);
        };
    };
}

/// How far a rim lying in the plane leans, in zones over its radius, and where the plane is on it,
/// from its middle to its highest point, or a hair from that: the rim within the zone of it all round.
const LAIN_LEANS = [_]f64{ 0.2, 0.45 };
const LAIN_AT = [_]f64{ 0, 0.6, 1 - 1e-5, 1 + 1e-5, 1.1 };

test "slice: a ball cut flat, its flat side leaning in the plane within the zone, is the ball just over or just under it, wherever the plane passes, in every frame" {
    // Crossed exactly, the rim is over the plane for all but a hair of its turn, or for only that:
    // each is a stretch of its own, and only the hair is too short to draw
    talloc.begin();
    defer talloc.end();
    for (POLE_RADII) |r| for (LO_CAPS) |cap| for (LAIN_LEANS) |zones| for (LAIN_AT) |at| for ([_]f64{ 1, -1 }) |end| for (0..3) |i| {
        errdefer std.debug.print("radius {d}, cut at {d}, leaning {d} zones, the plane at {d} to end {d}, spun {d}\n", .{ r, cap, zones, at, end, i });
        var ball = try loBall(r, cap * r);
        defer ball.deinit();
        const rim = r * @sqrt(1 - cap * cap);
        const lean = zones * tol.zone / rim;
        const stand = Affine.rotate(vec.X3, PI / 2.0 + lean).compose(&Affine.rotate(vec.Y3, 0.9 * @as(f64, @floatFromInt(i))));
        const h = cap * r + end * at * zones * tol.zone;
        // From over it the ball is under the flat side: nothing, and from under it the whole disc
        var place = placement(i, i == 1, vec.ZERO3).compose(&stand);
        const slack = 2 * PI * rim * 2 * tol.zone * r / rim;
        for ([_]bool{ false, true }) |under| {
            if (under) place = Affine.mirror(vec.Z3).compose(&place);
            var moved = try turned(&ball, place);
            defer moved.deinit();
            const got = try tiltOutcome(&moved, if (under) -h else h);
            errdefer std.debug.print("under {}: ended {any}\n", .{ under, got });
            try testing.expectEqual(null, got.code);
            try testing.expectApproxEqAbs(if (under) PI * rim * rim else 0, got.area, slack);
        }
    };
}

test "slice: a ball or a ring the zone under the plane or over it, to rounding, has no section: only the point next to the plane is asked, and its side there decides nothing, in every frame" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..3) |kind| for ([_]f64{ -0.6, 0, 0.6 }) |share| for ([_]f64{ 1, -1 }) |end| {
        errdefer std.debug.print("solid {d}, {d} bands, end {d}\n", .{ kind, share, end });
        const radius: f64, const middle: f64 = ([_][2]f64{ .{ 2, 0 }, .{ 1, 0 }, .{ 1, 5 } })[kind];
        var solid = switch (kind) {
            0 => try primitives.sphere(talloc.allocator(), tol, radius, &diag),
            1 => try loBall(radius, -2 * tol.zone),
            else => try topRing(middle, radius, 2 * PI, &diag),
        };
        defer solid.deinit();
        const stand = Affine.rotate(vec.X3, PI / 2.0);
        // The half ball has its flat side up, its pole down
        if (kind == 1 and end > 0) continue;
        try maFrames(&solid, stand, end * (radius + tol.zone + share * canonical.roundingAt(middle + radius)), 0, 0);
    };
}

test "slice: a lying dome's crown the zone from the plane to rounding, a corner on the plane beside it, is a touch or a crossing and refused, whichever side the corner is on, in every frame" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ -0.7, -0.5, 0.3 }) |share| for ([_]f64{ -0.6, 0, 0.6 }) |bands| for (0..8) |k| {
        errdefer std.debug.print("ended {d} reaches off, {d} bands, frame {d}\n", .{ share, bands, k });
        var held: [ROOF_MOST]RoofEdge = undefined;
        var roof = try roofBody(roofOf(0, share, &held), &diag);
        defer roof.deinit();
        const under = k % 3 == 1;
        var place = placement(k % 4, k >= 4, vec.ZERO3).compose(&Affine.rotate(vec.X3, PI / 2.0));
        if (under) place = Affine.mirror(vec.Z3).compose(&place);
        var moved = try turned(&roof, place);
        defer moved.deinit();
        const h = -tol.zone + bands * canonical.roundingAt(ROOF_LONG);
        const got = try tiltOutcome(&moved, if (under) -h else h);
        try testing.expectEqual(if (share > 0) null else diagnostics.Code.at_tolerance, got.code);
    };
}

test "slice: a thin sector of a ring, an apple or a lens leaning across its turn is cut beside its crown, its own points no farther than the zone from level, in every frame" {
    // Its two faces are one part of a turn: read as the whole ring, it leans too far
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const turn: f64 = 0.3;
    for ([_][2]f64{ .{ 5, 1 }, .{ 20, 2 }, .{ 1, 3 } }) |radii| for ([_]f64{ 1.2, 1.6, 4 }) |under| for ([_]f64{ 0, 0.5, 0.95 }) |zones| {
        const major, const minor = radii;
        errdefer std.debug.print("radii {any}, {d} zones under, leaning {d}\n", .{ radii, under, zones });
        var ring = try topRing(major, minor, turn, &diag);
        defer ring.deinit();
        const in = @max(major - minor, 0);
        const out = major + minor;
        const across = @sqrt(out * out + in * in - 2 * out * in * @cos(turn));
        const it: EndedRing = .{ .major = major, .minor = minor, .at = 0, .outside = true, .turn = turn, .lean = zones * tol.zone * major / std.math.hypot(across, 2 * minor), .way = turn / 2 + PI / 2.0 };
        const stand = Affine.rotate(vec.Y3, -it.lean / major).compose(&Affine.rotate(vec.Z3, -it.way)).compose(&Affine.rotate(vec.X3, PI / 2.0));
        for (0..8) |k| {
            errdefer std.debug.print("frame {d}\n", .{k});
            const over = k % 3 == 1;
            var place = Affine.translate(LK_MOVES[k / 7]).compose(&placement(k % 4, k >= 4, vec.ZERO3)).compose(&stand);
            if (over) place = Affine.mirror(vec.Z3).compose(&place);
            var moved = try turned(&ring, place);
            defer moved.deinit();
            const h = minor - under * tol.zone;
            const got = try tiltOutcome(&moved, if (over) -h else h);
            errdefer std.debug.print("ended {any}\n", .{got});
            try testing.expectEqual(null, got.code);
            const slack = LK_STRIPS_CLOSE * it.area(under * tol.zone) + 4 * major * LO_MOVED;
            try testing.expect(got.area >= it.area((under - 1) * tol.zone) - slack and got.area <= it.area((under + 1) * tol.zone) + slack);
        }
    };
}

test "slice: a ball with a wedge missing from above, its edge through the ball's middle in the plane, is the whole disc: the wedge touches its circle at two places, in every frame" {
    // Between the places, each stretch of the circle is run as often as the other: whole
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (POLE_RADII) |r| {
        var half = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = .{ 0, -r }, .b = .{ 0, r }, .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } }, .{ .a = .{ 0, r }, .b = .{ 0, -r } } }}, &diag);
        defer half.deinit();
        for ([_]f64{ 3.6, 5, 6 }) |turn| for ([_]f64{ -0.4, 0, 0.6 }) |to| for ([_]f64{ -0.5, 0, 0.5 }) |zones| {
            errdefer std.debug.print("radius {d}, turned {d}, the wedge {d} of its half from upright, {d} zones\n", .{ r, turn, to, zones });
            var wedge = try sweep.revolve(talloc.allocator(), &half, vec.ZERO3, vec.Y3, turn, .{}, &diag);
            defer wedge.deinit();
            // The missing wedge's middle, `turn / 2 + PI` of the turn, up, or leaning, no wall of it down to the plane
            const stand = Affine.rotate(vec.Y3, PI / 2.0 - turn / 2 + to * (turn - PI) / 2);
            const h = zones * tol.zone;
            try maFrames(&wedge, stand, h, PI * (r - h) * (r + h), 40 * r * tol.zone);
        };
    }
}
