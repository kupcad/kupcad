//! The fuzzers' finds as tests of their own: each find the solids fuzzer, the overlay's or
//! the sketch chains' found, rebuilt from its replay as the models it drew, with its
//! constants (`EI_*`, `HT_*`, …) and its family of neighbouring cases (turned, mirrored,
//! far out, either way round). The fuzz harness and targets, and the "Fuzz finds" list
//! of replay lines a plain run plays, stay in fuzz_test.zig, whose checks these share.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const vec = @import("math/vec.zig");
const tolerance = @import("tolerance.zig");
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const primitives = @import("construct/primitives.zig");
const query = @import("sketch/query.zig");
const overlay_mod = @import("sketch/overlay.zig");
const overlap = @import("sketch/overlap.zig");
const offset = @import("sketch/offset.zig");
const solid_overlap = @import("query/overlap.zig");
const transform = @import("construct/transform.zig");
const section = @import("boolean/section.zig");
const simplify = @import("boolean/simplify.zig");
const Affine = @import("math/mat.zig").Affine;
const test_moves = @import("test_moves.zig");
const test_renumber = @import("test_renumber.zig");
const test_reorder = @import("test_reorder.zig");
const sketch_boolean = @import("sketch/boolean.zig");
const sweep = @import("construct/sweep.zig");
const mass = @import("measure/mass.zig");
const solid_query = struct {
    const FaceIndex = @import("query/index.zig").FaceIndex;
    const raycast = @import("query/raycast.zig");
    const point_in_body = @import("query/point_in_body.zig");
};
const in_face = @import("query/in_face.zig");
const check = @import("topology/check.zig");
const canonical = @import("geometry/canonical.zig");
const types = @import("topology/types.zig");
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;
/// The families' moves (`test_moves`, `expectMovedAlike`): in place, a quarter and a half
/// turn about z, mirrored in x, y and z, far out, far out mirrored, far out turned and
/// mirrored.
const MOVES = test_moves.AFFINES;
const solid_boolean = struct {
    const pipeline = @import("boolean/pipeline.zig");
    const pave = @import("boolean/pave.zig");
    const trim = @import("boolean/trim.zig");
    const tests = @import("boolean/pipeline_test.zig");
    const step_corpus = @import("boolean/step_corpus.zig");
};
const oracle = @import("boolean/oracle_test.zig");
const degeneracy = @import("boolean/degeneracy_test.zig");
const solid_hull = @import("construct/hull.zig");
const sketch_hull = @import("sketch/hull.zig");
const hull_test = @import("sketch/hull_test.zig");
const overlap_test = @import("query/overlap_test.zig");
const expectSolid = oracle.expectSolid;
/// The fuzz harness's, which the finds' tests share with it.
const fuzz = @import("fuzz_test.zig");
const tol = fuzz.tol;
const SOLID_GRID = fuzz.SOLID_GRID;
const TURNS = fuzz.TURNS;
const TURN_AT_ANGLE = fuzz.TURN_AT_ANGLE;
const TURN_BAND = fuzz.TURN_BAND;
const TURN_AXES = fuzz.TURN_AXES;
const MOVE_SHIFTS = fuzz.MOVE_SHIFTS;
const GAP_XSECTS = fuzz.GAP_XSECTS;
const SOLID_REACH = fuzz.SOLID_REACH;
const expectLabels = fuzz.expectLabels;
const expectWeighed = fuzz.expectWeighed;
const greenTerm = fuzz.greenTerm;
const edgeLength = fuzz.edgeLength;
const clean = fuzz.clean;
const expectSound = fuzz.expectSound;
const expectMovedSheet = fuzz.expectMovedSheet;
const expectMovedStep = fuzz.expectMovedStep;
const test_helpers = @import("test_helpers.zig");
const areaOf = test_helpers.areaOf;
const expectSliced = fuzz.expectSliced;
const resultMoved = fuzz.resultMoved;
const boxFrom = fuzz.boxFrom;
const GapShape = fuzz.GapShape;

/// Find ei (the locus session on 5e73cbcd), as the solids fuzzer drew it: a plate
/// `EI_PLATE_XSECTS` intersection tolerances thick about z = 2 over `EI_PLATE` in x and y,
/// moved `EI_PLATE_MOVE` (the fuzzer's move and its z nudge), and the hull of `EI_HULL`
/// nudged `EI_HULL_NUDGE`. The plate's y at which its corner edge lies in the hull's face
/// (`EI_PLATE_Y_AT_FACE`; the find's y nudge, -2e-5, sets it 1.77e-5 off), the offsets the
/// tests set it at (`EI_CORNER_OFFSETS`, within the intersection tolerance), the rounding
/// the result's band may fall short of each by, and where the tests move it far.
const EI_PLATE = [2]vec.Vec3{ .{ 1, 3, 2 }, .{ 4, 4, 2 } };
const EI_PLATE_XSECTS: f64 = 3;
const EI_PLATE_MOVE: vec.Vec3 = .{ 1, 0, 1.9999999928945728e-5 };
const EI_HULL = [_]vec.Vec3{ .{ 4, 2, 4 }, .{ 2, 0, 1 }, .{ 1, 4, 3 }, .{ 3, 3, 3 }, .{ 4, 2, 1 }, .{ 2, 2, 4 }, .{ 3, 0, 0 }, .{ 1, 3, 2 } };
const EI_HULL_NUDGE: vec.Vec3 = .{ 1e-5, -5e-6, -2.000000005684342e-5 };
const EI_PLATE_Y_AT_FACE: f64 = 5e-6;
const EI_CORNER_OFFSETS = [_]f64{ 1.2e-5, 1.5e-5, 1.7677669529663688e-5, 1.95e-5 };
const EI_OFFSET_CLOSE: f64 = 1e-9;
const EI_FAR: vec.Vec3 = .{ 3e5, -3e5, 3e5 };
/// Find el (the locus_solids session on 5e73cbcd), as the solids fuzzer drew it: a plate
/// `EL_FIRST_XSECTS` intersection tolerances thick about z = 3 over `EL_FIRST`, nudged
/// `EL_FIRST_NUDGE` (its top at 3 + 1e-6), and one `EL_SECOND_XSECTS` thick over
/// `EL_SECOND`, nudged `EL_SECOND_NUDGE` in x and y, its bottom `EL_UNDER_TOP` under the
/// first's top (the find's 6e-6; its z nudge `EL_SECOND_Z_AT_TOP` less that), the two 1e-5
/// apart along y = 3: they touch along a line.
const EL_FIRST = [2]vec.Vec3{ .{ 1, 3, 3 }, .{ 4, 4, 3 } };
const EL_FIRST_XSECTS: f64 = 2.1;
const EL_FIRST_NUDGE: vec.Vec3 = .{ 1e-5, -1e-5, -2e-5 };
const EL_SECOND = [2]vec.Vec3{ .{ 2, 2, 3 }, .{ 4, 3, 3 } };
const EL_SECOND_XSECTS: f64 = 2.5;
const EL_SECOND_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -2.000000005684342e-5, 0 };
const EL_SECOND_Z_AT_TOP: f64 = 2.6e-5;
const EL_UNDER_TOP = [_]f64{ 2e-6, 6e-6, 1e-5, 1.5e-5 };
/// Find ep (the locus session on 621b9ee0), as the solids fuzzer drew it: the box over
/// `EP_BOX` turned by each of `EP_TURNS` (the find's 1e-6 first) about x through the grid's
/// middle, moved `EP_BOX_MOVE` and nudged `EP_BOX_NUDGE`; the plate over `EP_PLATE` turned
/// `EP_PLATE_TURN` about z through the middle, scaled `EP_PLATE_SCALE`, moved
/// `EP_PLATE_MOVE` and nudged `EP_PLATE_NUDGE`, lifted by each of `EP_LIFTS` (the find's 0
/// first). Their intersection is a wedge between the box's top and the plate's bottom,
/// about 2e-5 apart, their faces meeting by the tolerance at the plate's side edge; the
/// probe `EP_PROBE` lies past that edge between the two planes.
const EP_BOX = [2]vec.Vec3{ .{ 1, 1, 3 }, .{ 3, 4, 4 } };
const EP_TURNS = [_]f64{ 1e-6, 5e-7, 2e-6 };
const EP_BOX_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const EP_BOX_NUDGE: vec.Vec3 = .{ -2.0000000056843448e-5, 0, 0 };
const EP_PLATE = [2]vec.Vec3{ .{ -48, 2, 2 }, .{ 102, 102, 3 } };
const EP_PLATE_TURN: f64 = 0.3;
const EP_PLATE_SCALE: vec.Vec3 = .{ 0.5, 0.5, 2 };
const EP_PLATE_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const EP_PLATE_NUDGE: vec.Vec3 = .{ 0, 0, -2e-5 };
const EP_LIFTS = [_]f64{ 0, 1e-6, -1e-6, 5e-6, -5e-6 };
const EP_PROBE: vec.Vec3 = .{ 1.5999799999957902, 0.8030311810994064, 3.9999881399996298 };
/// Find eq (the locus_solids session on 621b9ee0), as the solids fuzzer drew it: the box
/// over `EQ_BOX` moved `EQ_BOX_MOVE` and nudged `EQ_BOX_NUDGE` (zone 1e-5), the plate over
/// `EQ_PLATE` at zone `EQ_PLATE_ZONE`, moved `EQ_PLATE_MOVE` and nudged `EQ_PLATE_NUDGE`, its
/// y nudge each of `EQ_PLATE_Y_NUDGES` (the find's first: its front 1.9e-4 before the box's,
/// within the tolerance; then nearer, and past it); the hull of `EQ_HULL` moved
/// `EQ_HULL_MOVE` and nudged `EQ_HULL_NUDGE`. The probes: under the plate and beside the
/// box, `EQ_PROBE_X` and `EQ_PROBE_Z`, at y `EQ_PROBE_YS` about the two fronts (the find's
/// first), outside the union by 0.83 and more.
const EQ_BOX = [2]vec.Vec3{ .{ 2, 2, 1 }, .{ 3, 3, 4 } };
const EQ_BOX_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const EQ_BOX_NUDGE: vec.Vec3 = .{ 0, -1e-5, -2.000000005684342e-5 };
const EQ_PLATE = [2]vec.Vec3{ .{ 2, 2, 3 }, .{ 52, 102, 4 } };
const EQ_PLATE_ZONE: f64 = 1e-4;
const EQ_PLATE_MOVE: vec.Vec3 = .{ 0, 0, 1 };
const EQ_PLATE_NUDGE: vec.Vec3 = .{ 2e-2, 0, 0 };
const EQ_PLATE_Y_NUDGES = [_]f64{ -2.000000014495072e-4, -1.9e-4, -1.5e-4, -1e-4, -2.2e-4 };
const EQ_HULL = [_]vec.Vec3{ .{ 4, 0, 3 }, .{ 3, 0, 1 }, .{ 3, 1, 3 }, .{ 4, 2, 1 } };
const EQ_HULL_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const EQ_HULL_NUDGE: vec.Vec3 = .{ 0, 2e-2, 5e-5 };
const EQ_PROBE_X: f64 = 4.334000000000001;
const EQ_PROBE_Z: f64 = 2.9164499999999993;
const EQ_PROBE_YS = [_]f64{ 1.9999211999985527, 1.99975, 1.99979, 1.99983, 1.99987, 1.99991, 1.99995, 1.99999, 2.00003 };
/// Find er (the locus session on 621b9ee0), as the solids fuzzer drew it: the plate
/// `ER_PLATE_XSECTS` intersection tolerances thick about z = 3 over `ER_PLATE` in x and y,
/// moved `ER_PLATE_MOVE`, united with the hull of `ER_HULL`; then the box over `ER_BOX`
/// moved `ER_BOX_MOVE` and nudged in y the intersection tolerance and `ER_BANDS` of D27's
/// band at its size (`ER_BAND`, 64 ulps of 5; the find's one band first), its edge's crossing
/// that far past the hull's corner. Moved by `ER_MOVES` before each mirror.
const ER_PLATE = [2]vec.Vec3{ .{ 1, 2, 3 }, .{ 4, 3, 3 } };
const ER_PLATE_XSECTS: f64 = 3;
const ER_PLATE_MOVE: vec.Vec3 = .{ 1, 0.5, 0 };
const ER_HULL = [_]vec.Vec3{ .{ 4, 3, 1 }, .{ 1, 2, 1 }, .{ 4, 4, 4 }, .{ 4, 0, 1 }, .{ 4, 4, 3 }, .{ 1, 1, 3 } };
const ER_BOX = [2]vec.Vec3{ .{ 3, 3, 0 }, .{ 4, 4, 4 } };
const ER_BOX_MOVE: vec.Vec3 = .{ 1, 0, -0.5 };
const ER_BAND: f64 = 64 * std.math.floatEps(f64) * 5;
const ER_BANDS = [_]f64{ 1, 0, 2, 0.5, 1.5, -1, 3 };
const ER_MOVES = [_]struct { axis: vec.Vec3, angle: f64, shift: vec.Vec3 }{
    .{ .axis = vec.Z3, .angle = 0, .shift = vec.ZERO3 },
    .{ .axis = vec.Z3, .angle = std.math.pi / 2.0, .shift = vec.ZERO3 },
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.3, .shift = .{ 3e5, -3e5, 3e5 } },
};
/// Find es (the locus session on 621b9ee0), as the solids fuzzer drew it: the box over
/// `ES_BOX` nudged `ES_BOX_NUDGE` (zone 1e-5), less the plate over `ES_PLATE` at zone
/// `ES_COARSE`, moved `ES_PLATE_MOVE` and nudged `ES_PLATE_NUDGE`; with the plate
/// `ES_GAP_XSECTS` tolerances thick about z = 3 over `ES_GAP`, at zone `ES_COARSE`, nudged
/// `ES_GAP_NUDGE` and in y `ES_BANDS` of D27's band at its size (`ES_BAND`, 64 ulps of 4; the
/// find's one first); with the box over `ES_LAST` turned `ES_LAST_TURN` about x through the
/// grid's middle, moved `ES_LAST_MOVE` and nudged `ES_LAST_NUDGE`. The chain moved whole by
/// `ES_MOVES` (the find's second), mirrored in x, y and z or not.
const ES_BOX = [2]vec.Vec3{ .{ 2, 2, 1 }, .{ 4, 3, 4 } };
const ES_BOX_NUDGE: vec.Vec3 = .{ 2e-3, 1e-5, 5e-6 };
const ES_COARSE: f64 = 1e-4;
const ES_PLATE = [2]vec.Vec3{ .{ 2, -48, 1 }, .{ 102, 52, 4 } };
const ES_PLATE_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const ES_PLATE_NUDGE: vec.Vec3 = .{ 0, 2e-2, 1e-4 };
const ES_GAP = [2]vec.Vec3{ .{ 3, 3, 3 }, .{ 4, 4, 3 } };
const ES_GAP_XSECTS: f64 = 2.5;
const ES_GAP_NUDGE: vec.Vec3 = .{ -1e-4, 2e-4, -1e-4 };
const ES_BAND: f64 = 64 * std.math.floatEps(f64) * 4;
const ES_BANDS = [_]f64{ 1, 0, 2, 0.5, 3 };
const ES_LAST = [2]vec.Vec3{ .{ 1, 0, 0 }, .{ 3, 1, 1 } };
const ES_LAST_TURN: f64 = 1e-6;
const ES_LAST_MOVE: vec.Vec3 = .{ 0, 0, 0.5 };
const ES_LAST_NUDGE: vec.Vec3 = .{ 5e-5, 0, 0 };
const ES_MOVES = [_]struct { axis: vec.Vec3, angle: f64, shift: vec.Vec3 }{
    .{ .axis = vec.Z3, .angle = 0, .shift = vec.ZERO3 },
    .{ .axis = .{ 1, 2, 3 }, .angle = 1e-6, .shift = .{ 0.5, -1, 2 } },
    .{ .axis = vec.Z3, .angle = std.math.pi / 2.0, .shift = vec.ZERO3 },
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.3, .shift = .{ 3e5, -3e5, 3e5 } },
};
/// Find et (the locus_solids session on 621b9ee0), its solids as boxes: the hull of
/// `ET_HULL` nudged `ET_HULL_NUDGE`, united with the box over `ET_BOX` (the find's thin
/// wall's outer box), whose top's back edge runs at a sine of 1/3 to one of the hull's
/// faces and crosses it at x = `ET_CROSSING`; then the box over `ET_CUT` whose top is in
/// the first box's top's plane and whose side x = `ET_CROSSING` + 3 · each of `ET_OFF_FACE`
/// crosses the edge where it lies that far off the hull's face (the find's 2.03e-5 first,
/// past the intersection tolerance; then on both sides of it).
const ET_HULL = [_]vec.Vec3{ .{ 0, 1, 2 }, .{ 2, 3, 0 }, .{ 2, 2, 4 }, .{ 4, 3, 4 }, .{ 2, 0, 2 }, .{ 2, 3, 3 }, .{ 2, 2, 0 } };
const ET_HULL_NUDGE: vec.Vec3 = .{ -2e-5, 2e-3, 0 };
const ET_BOX = [2]vec.Vec3{ .{ 2.25001, 0.5, -0.002 }, .{ 4.00004, 2.5, 3.998 } };
const ET_CROSSING: f64 = 2.99998;
const ET_CUT = [2]vec.Vec3{ .{ 1.25002, -0.002, -0.002 }, .{ ET_CROSSING, 2.998, 3.998 } };
const ET_OFF_FACE = [_]f64{ 2.0333333333e-5, 2.2e-5, 2.5e-5, 3e-5, 1.5e-5 };
/// Find eu (the nightly's locus target on 5b10f355, run 2065), as the fuzzer drew it: a
/// wall `EU_WALL_XSECTS[0]` tolerances thick about x = 2 joined with a box turned at the
/// angular tolerance and scaled, then a wall `EU_WALL_XSECTS[1]` thick, less the hull of
/// `EU_HULL` nudged `EU_HULL_NUDGE` and each of `EU_HULL_LIFTS` more in z: its apex at the
/// first wall's top back corner, 1e-5 over the top in the find, then 5e-6 lower and higher
/// and 5e-6 under it.
const EU_WALL_XSECTS = [2]f64{ 3, 2.1 };
const EU_WALL_NUDGE: vec.Vec3 = .{ 0, 2.000000005684342e-5, -1.9999999943156583e-5 };
const EU_BOX = [2]vec.Vec3{ .{ 3, 0, 0 }, .{ 4, 4, 3 } };
const EU_BOX_TURN: f64 = 0.014142253476507214;
const EU_BOX_SCALE: vec.Vec3 = .{ 0.5, 1, 0.5 };
const EU_BOX_MOVE: vec.Vec3 = .{ 0, 0, 0.5 };
const EU_BOX_NUDGE: vec.Vec3 = .{ -2.0000000057242512e-5, -1.999999994275749e-5, 0 };
const EU_SECOND_WALL_MOVE: vec.Vec3 = .{ 0.5, 0, -1 };
const EU_SECOND_WALL_NUDGE: vec.Vec3 = .{ 0, 2e-5, 0 };
const EU_HULL = [_]vec.Vec3{ .{ 2, 4, 4 }, .{ 3, 0, 0 }, .{ 3, 0, 3 }, .{ 4, 2, 3 }, .{ 0, 4, 1 }, .{ 0, 0, 2 }, .{ 1, 2, 3 } };
const EU_HULL_NUDGE: vec.Vec3 = .{ -1e-5, 5e-6, -1e-5 };
const EU_HULL_LIFTS = [_]f64{ 0, -5e-6, 5e-6, -1.5e-5 };
/// Find ev (the locus_solids session on 73d5d8ee, run 164113), as the fuzzer drew it:
/// the plate over `EV_PLATE` at zone `EV_COARSE`, turned `EV_PLATE_TURN` about z, moved
/// `EV_PLATE_MOVE` and nudged `EV_PLATE_NUDGE`, joined with the box over `EV_BOX` scaled
/// `EV_BOX_SCALE`, moved `EV_BOX_MOVE` and nudged `EV_BOX_NUDGE`; their union intersected
/// with the hull of `EV_HULL` moved `EV_HULL_MOVE` and nudged `EV_HULL_NUDGE`; that, with
/// the wall about `EV_WALL_AT` across `EV_WALL_LO` to `EV_WALL_HI`, 2.1 tolerances thick at
/// `EV_COARSE`, nudged `EV_WALL_NUDGE` and each of `EV_WALL_SIDES` more in x and
/// `EV_WALL_FRONTS` in y: its top in one plane with the hull's top to rounding, its front
/// 5e-5 before the box's in the find, then nearer, farther and behind it; its side
/// 3.1e-4 past the hull's corner in the find (a corner of the tops' region the zone
/// across), then farther, where the corner is no sliver.
const EV_COARSE: f64 = 1e-4;
const EV_PLATE = [2]vec.Vec3{ .{ -48, 2, 0 }, .{ 102, 102, 4 } };
const EV_PLATE_TURN: f64 = 0.014142253476507214;
const EV_PLATE_MOVE: vec.Vec3 = .{ 0.5, 0, 1 };
const EV_PLATE_NUDGE: vec.Vec3 = .{ 0, -5e-5, 0 };
const EV_BOX = [2]vec.Vec3{ .{ 1, 0, 3 }, .{ 4, 2, 4 } };
const EV_BOX_SCALE: vec.Vec3 = .{ 2, 0.5, 1 };
const EV_BOX_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const EV_BOX_NUDGE: vec.Vec3 = .{ -2e-2, 0, 2.0000000011368685e-4 };
const EV_HULL = [_]vec.Vec3{ .{ 2, 3, 1 }, .{ 3, 0, 4 }, .{ 3, 3, 4 }, .{ 1, 2, 1 }, .{ 2, 2, 4 }, .{ 3, 0, 1 }, .{ 1, 1, 3 } };
const EV_HULL_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const EV_HULL_NUDGE: vec.Vec3 = .{ -5e-5, 0, 1e-4 };
const EV_WALL_AT: vec.Vec3 = .{ 2, 3, 0 };
const EV_WALL_LO: vec.Vec3 = .{ 0, 1, 1 };
const EV_WALL_HI: vec.Vec3 = .{ 4, 4, 4 };
const EV_WALL_XSECTS: f64 = 2.1;
const EV_WALL_NUDGE: vec.Vec3 = .{ 5e-5, 0, 1e-4 };
const EV_WALL_FRONTS = [_]f64{ -5e-5, -2.5e-5, -7.5e-5, -1e-4, 2.5e-5 };
const EV_WALL_SIDES = [_]f64{ 0, 1e-4, 2e-4, 4e-4 };
/// Find ew (the locus_solids session on 73d5d8ee, run 156222), as the fuzzer drew it, all
/// at the tests' zone: the box over `EW_BOX` turned `EW_BOX_TURN` about `EW_BOX_AXIS`
/// through the grid's middle, scaled `EW_BOX_SCALE` and nudged `EW_BOX_NUDGE`, joined with
/// the box over `EW_SECOND` turned a quarter about x and nudged `EW_SECOND_NUDGE`; then the
/// wall about `EW_WALL_AT` across `EW_WALL_LO` to `EW_WALL_HI`, 3 tolerances thick, moved
/// `EW_WALL_MOVE` and nudged `EW_WALL_NUDGE` and each of `EW_WALL_LIFTS` more in z: the
/// second box's corner on the first box's bottom 1.5e-5 over the wall's bottom in the
/// find, then 1e-5 and 5e-6 over it, and 2.5e-5, past the tolerance.
const EW_BOX = [2]vec.Vec3{ .{ 0, 1, 0 }, .{ 4, 3, 3 } };
const EW_BOX_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const EW_BOX_TURN: f64 = 0.014142253476507214;
const EW_BOX_SCALE: vec.Vec3 = .{ 1, 1, 2 };
const EW_BOX_NUDGE: vec.Vec3 = .{ -1.9999999914198783e-5, -2e-3, 1.9999999914198783e-5 };
const EW_SECOND = [2]vec.Vec3{ .{ 0, 0, 0 }, .{ 3, 4, 3 } };
const EW_SECOND_NUDGE: vec.Vec3 = .{ 1e-5, 2e-5, 1.9999999943156583e-5 };
const EW_WALL_AT: vec.Vec3 = .{ 2, 1, 2 };
const EW_WALL_LO: vec.Vec3 = .{ 0, 0, 0 };
const EW_WALL_HI: vec.Vec3 = .{ 4, 4, 4 };
const EW_WALL_XSECTS: f64 = 3;
const EW_WALL_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const EW_WALL_NUDGE: vec.Vec3 = .{ 2.000000005684342e-5, 0, 5e-6 };
const EW_WALL_LIFTS = [_]f64{ 0, 5e-6, 1e-5, -1e-5 };
/// Find ex (the locus session on 73d5d8ee, run 146682), as the fuzzer drew it, all at the
/// tests' zone: the tetrahedron with a gap of 3 tolerances about `EX_TETRA_AT` nudged
/// `EX_TETRA_NUDGE`, joined with the hull of `EX_FIRST_HULL` scaled `EX_FIRST_SCALE` and
/// nudged `EX_FIRST_NUDGE`, less the hull of `EX_SECOND_HULL` moved `EX_SECOND_MOVE` and
/// nudged `EX_SECOND_NUDGE`; then the plate over `EX_PLATE` scaled `EX_PLATE_SCALE`, moved
/// `EX_PLATE_MOVE` and nudged `EX_PLATE_NUDGE` and each of `EX_PLATE_LIFTS` more in z: its
/// bottom 1.5e-5 under two corners of the joined hull's face and 2.5e-5 under the corner
/// between them in the find, then nearer and farther, and 1e-5 either way, where the paves
/// put all three corners on the bottom (the section the face's boundary) or none.
const EX_TETRA_AT: vec.Vec3 = .{ 1, 3, 4 };
const EX_TETRA_NUDGE: vec.Vec3 = .{ -1e-5, 1e-5, -2e-5 };
const EX_FIRST_HULL = [_]vec.Vec3{ .{ 1, 1, 2 }, .{ 3, 0, 3 }, .{ 0, 2, 2 }, .{ 1, 0, 4 }, .{ 1, 1, 4 }, .{ 0, 3, 1 }, .{ 0, 4, 3 }, .{ 0, 3, 4 } };
const EX_FIRST_SCALE: vec.Vec3 = .{ 2, 2, 0.5 };
const EX_FIRST_NUDGE: vec.Vec3 = .{ -2e-5, 5e-6, -5e-6 };
const EX_SECOND_HULL = [_]vec.Vec3{ .{ 4, 2, 1 }, .{ 2, 4, 1 }, .{ 4, 3, 4 }, .{ 1, 1, 3 }, .{ 0, 3, 4 }, .{ 4, 3, 3 }, .{ 0, 3, 2 }, .{ 1, 1, 3 } };
const EX_SECOND_MOVE: vec.Vec3 = .{ -1, -1, 0 };
const EX_SECOND_NUDGE: vec.Vec3 = .{ 0, 0, 5e-6 };
const EX_PLATE = [2]vec.Vec3{ .{ -98, 2, 2 }, .{ 52, 52, 4 } };
const EX_PLATE_SCALE: vec.Vec3 = .{ 0.5, 0.5, 0.5 };
const EX_PLATE_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const EX_PLATE_NUDGE: vec.Vec3 = .{ 2.0000000696331883e-5, 0, -2.0000000696331883e-5 };
const EX_PLATE_LIFTS = [_]f64{ 0, 2.5e-6, -2.5e-6, 5e-6, -5e-6, 1e-5, -1e-5 };
/// Find fe (the locus_solids session on 419c261b, run 302081), as the fuzzer drew it, at
/// the zone the plates' size gives (`FE_ZONE`): the plate over `FE_FIRST` moved
/// `FE_FIRST_MOVE` and nudged `FE_FIRST_NUDGE`; the plate over `FE_SECOND` turned `FE_TURN`
/// about `FE_AXIS` through the grid's middle, moved `FE_SECOND_MOVE` and nudged
/// `FE_SECOND_NUDGE` and each of `FE_LIFTS` more in z: its bottom over the first's top by
/// the intersection tolerance and 1.4e-12, the turn leaving it within the tolerance at
/// three corners of where the two overlap and 1.3e-8 past it at the fourth; then nearer
/// and farther, across the corners or past them all.
const FE_ZONE: f64 = 1e-4;
const FE_FIRST = [2]vec.Vec3{ .{ 2, -98, 2 }, .{ 52, 102, 3 } };
const FE_FIRST_MOVE: vec.Vec3 = .{ -0.5, 0, -1 };
const FE_FIRST_NUDGE: vec.Vec3 = .{ 0, 5e-5, 0 };
const FE_SECOND = [2]vec.Vec3{ .{ -98, 2, 2 }, .{ 102, 52, 3 } };
const FE_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FE_TURN: f64 = 1e-9;
const FE_SECOND_MOVE: vec.Vec3 = .{ -1, 0, 0 };
const FE_SECOND_NUDGE: vec.Vec3 = .{ 0, -2e-4, 2.0000000143529634e-4 };
const FE_LIFTS = [_]f64{ 0, -1e-8, 5e-9, -2e-8, 1e-8, -1e-7, 1e-7 };
/// Find fa (the locus session on 419c261b, run 67819), as the fuzzer drew it: the plate
/// over `FA_PLATE` scaled by a half, moved `FA_PLATE_MOVE` and nudged `FA_PLATE_NUDGE` at
/// a zone of 1e-4, joined with the box over `FA_BOX` turned 1e-6 about y through the
/// grid's middle and nudged `FA_BOX_NUDGE`, then with the hull of `FA_HULL` turned 0.3
/// about z and nudged `FA_HULL_NUDGE`, both at the tests' zone; then the plate over
/// `FA_CUTTER` turned `FA_CUTTER_TURN` (the angular tolerance less D27's band) about
/// `FA_CUTTER_AXIS`, scaled `FA_CUTTER_SCALE` and nudged `FA_CUTTER_NUDGE` and each of
/// `FA_CUTTER_LIFTS` more in z, at a zone of 1e-4: its top a hair off parallel to the
/// hull's, hinged on it at its front edge.
const FA_PLATE = [2]vec.Vec3{ .{ -98, -48, 0 }, .{ 102, 52, 2 } };
const FA_PLATE_MOVE: vec.Vec3 = .{ -1, 0, 0.5 };
const FA_PLATE_NUDGE: vec.Vec3 = .{ 0, 2e-4, 0 };
const FA_BOX = [2]vec.Vec3{ .{ 2, 1, 0 }, .{ 4, 3, 4 } };
const FA_BOX_NUDGE: vec.Vec3 = .{ 1.0000000005684345e-4, 2.5e-5, 1e-4 };
const FA_HULL = [_]vec.Vec3{ .{ 1, 4, 0 }, .{ 1, 3, 3 }, .{ 1, 0, 3 }, .{ 0, 1, 0 }, .{ 3, 1, 1 }, .{ 3, 2, 3 }, .{ 3, 3, 1 }, .{ 0, 4, 1 } };
const FA_HULL_NUDGE: vec.Vec3 = .{ -2.5e-5, 1e-4, -5e-5 };
const FA_CUTTER = [2]vec.Vec3{ .{ -48, 2, 0 }, .{ 102, 52, 3 } };
const FA_CUTTER_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FA_CUTTER_TURN: f64 = 0.014142253476507214;
const FA_CUTTER_SCALE: vec.Vec3 = .{ 1, 0.5, 1 };
const FA_CUTTER_NUDGE: vec.Vec3 = .{ 1e-4, -1e-4, -5e-5 };
const FA_CUTTER_LIFTS = [_]f64{ 0, 2e-5, -2e-5, 5e-5, -1e-4 };
/// Zones of a chain's solids drawn by size: a plate's.
const PLATE_ZONE: f64 = 1e-4;
/// Find fd (the locus_solids session on 419c261b, run 404245), as the fuzzer drew it: the
/// hull of `FD_HULL` turned `FD_HULL_TURN` (the angular tolerance and D27's band) about
/// `FD_HULL_AXIS` through the grid's middle, moved `FD_HULL_MOVE` and nudged
/// `FD_HULL_NUDGE`, less the box over `FD_BOX` turned a quarter of π about x, moved
/// `FD_BOX_MOVE` and nudged `FD_BOX_NUDGE`, both at the tests' zone; joined with the plate
/// over `FD_PLATE` moved `FD_PLATE_MOVE` and nudged `FD_PLATE_NUDGE` at a zone of 1e-4;
/// then the wall with a gap of `FD_WALL_XSECTS` tolerances about `FD_WALL_AT` across
/// `FD_WALL_LO` to `FD_WALL_HI`, turned a quarter of π about y, nudged `FD_WALL_NUDGE` and
/// each of `FD_WALL_SHIFTS` more in x, at a zone of 1e-4: its face along the plate's end
/// within 1.5e-4 of it beside their section.
const FD_HULL = [_]vec.Vec3{ .{ 0, 0, 2 }, .{ 1, 0, 0 }, .{ 3, 4, 1 }, .{ 1, 4, 3 }, .{ 0, 0, 1 }, .{ 1, 1, 3 }, .{ 3, 2, 3 }, .{ 4, 1, 2 } };
const FD_HULL_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FD_HULL_TURN: f64 = 0.014142253477512098;
const FD_HULL_MOVE: vec.Vec3 = .{ 1, 1e-15, 0 };
const FD_HULL_NUDGE: vec.Vec3 = .{ 0, -1.9999999928787438e-5, 2.0000000071212565e-5 };
const FD_BOX = [2]vec.Vec3{ .{ 2, 0, 2 }, .{ 4, 2, 4 } };
const FD_BOX_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const FD_BOX_NUDGE: vec.Vec3 = .{ 2.000000005684342e-5, 0, 1.9999999943156583e-5 };
const FD_PLATE = [2]vec.Vec3{ .{ 2, -48, 0 }, .{ 102, 2, 4 } };
const FD_PLATE_MOVE: vec.Vec3 = .{ 0, -1, -1 };
const FD_PLATE_NUDGE: vec.Vec3 = .{ 2e-4, 0, 0 };
const FD_WALL_AT: vec.Vec3 = .{ 2, 4, 4 };
const FD_WALL_LO: vec.Vec3 = .{ 3, 0, 2 };
const FD_WALL_HI: vec.Vec3 = .{ 4, 3, 3 };
const FD_WALL_XSECTS: f64 = 2.5;
const FD_WALL_NUDGE: vec.Vec3 = .{ 1e-4, -1e-4, 1e-4 };
const FD_WALL_SHIFTS = [_]f64{ 0, 2e-5, -2e-5, 5e-5, -5e-5 };
/// Find fb (the locus_solids session on 419c261b, run 230456), as the fuzzer drew it, all
/// at the tests' zone: the hull of `FB_HULL` scaled `FB_HULL_SCALE` and nudged
/// `FB_HULL_NUDGE`, joined with the wall with a gap of `FB_WALL_XSECTS` tolerances about
/// `FB_WALL_AT` across `FB_WALL_LO` to `FB_WALL_HI`, turned π about `FB_WALL_AXIS` through
/// the grid's middle and nudged `FB_WALL_NUDGE`; then the box over `FB_BOX` nudged
/// `FB_BOX_NUDGE` and each of `FB_BOX_SHIFTS` more: its corner 2.12e-5 off the hull's edge
/// along y in the find (1.5e-5 across in x and z), then farther, and nearer than the
/// tolerance.
const FB_HULL = [_]vec.Vec3{ .{ 1, 3, 0 }, .{ 2, 3, 1 }, .{ 3, 4, 2 }, .{ 0, 0, 0 }, .{ 0, 1, 3 }, .{ 0, 4, 0 }, .{ 4, 3, 0 }, .{ 0, 0, 1 } };
const FB_HULL_SCALE: vec.Vec3 = .{ 0.5, 2, 1 };
const FB_HULL_NUDGE: vec.Vec3 = .{ -1.9999999886313164e-5, -5e-6, 5e-6 };
const FB_WALL_AT: vec.Vec3 = .{ 4, 4, 0 };
const FB_WALL_LO: vec.Vec3 = .{ 1, 0, 0 };
const FB_WALL_HI: vec.Vec3 = .{ 2, 3, 4 };
const FB_WALL_XSECTS: f64 = 2.5;
const FB_WALL_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FB_WALL_NUDGE: vec.Vec3 = .{ -5e-6, -1.9999999926915505e-5, -2e-5 };
const FB_BOX = [2]vec.Vec3{ .{ 0, 1, 0 }, .{ 4, 4, 4 } };
const FB_BOX_NUDGE: vec.Vec3 = .{ -5e-6, -5e-6, -1e-5 };
const FB_BOX_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ -1e-6, 0, -1e-6 }, .{ -3e-6, 0, 0 }, .{ 0, 0, -3e-6 }, .{ 1e-6, 0, 1e-6 } };
/// Find fc (the locus session on 419c261b, run 108208), as the fuzzer drew it: the plate
/// over `FC_PLATE` nudged `FC_PLATE_NUDGE` at a zone of 1e-4, joined with the hull of
/// `FC_HULL` scaled `FC_HULL_SCALE`, moved `FC_HULL_MOVE` and nudged `FC_HULL_NUDGE` at the
/// tests' zone; then the plate over `FC_SECOND` nudged `FC_SECOND_NUDGE` and each of
/// `FC_SECOND_SHIFTS` more in x, at a zone of 1e-4: its end 3e-4 short of the hull's corner
/// at x = 2.0001 in the find, then nearer and farther.
const FC_PLATE = [2]vec.Vec3{ .{ 2, -48, 3 }, .{ 102, 52, 4 } };
const FC_PLATE_NUDGE: vec.Vec3 = .{ 2e-4, 2.000000014495072e-4, 2e-2 };
const FC_HULL = [_]vec.Vec3{ .{ 3, 2, 2 }, .{ 4, 1, 3 }, .{ 1, 3, 4 }, .{ 2, 2, 2 }, .{ 2, 3, 0 }, .{ 4, 3, 4 }, .{ 4, 0, 1 }, .{ 4, 0, 0 } };
const FC_HULL_SCALE: vec.Vec3 = .{ 0.5, 2, 1 };
const FC_HULL_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const FC_HULL_NUDGE: vec.Vec3 = .{ 1e-4, 0, 2e-4 };
const FC_SECOND = [2]vec.Vec3{ .{ -48, -98, 3 }, .{ 2, 102, 4 } };
const FC_SECOND_NUDGE: vec.Vec3 = .{ -2e-4, -2e-2, 2.000000014495072e-4 };
const FC_SECOND_SHIFTS = [_]f64{ 0, 2e-5, -2e-5, 5e-5, -5e-5 };
/// Find fg (the locus_solids session on 3b5e72da, run 118563), as the fuzzer drew it, all
/// at the tests' zone: the hull of `FG_HULL` (a point repeated) nudged `FG_HULL_NUDGE`,
/// joined with the wall with a gap of `FG_WALL_XSECTS` tolerances about `FG_WALL_AT` across
/// `FG_WALL_LO` to `FG_WALL_HI`, nudged `FG_WALL_NUDGE` and each of `FG_WALL_SHIFTS` more in
/// y; then the box over `FG_BOX` moved `FG_BOX_MOVE` and each of `FG_BOX_SHIFTS` more in x,
/// nudged `FG_BOX_NUDGE`: the wall's corner the tolerance and a band from the box's front in
/// the find, past the band's edge by a rounding of the gaps (the merge of the two apart, the
/// walk along the wall's side at the tolerance), its bottom along the side's boundary; then
/// a few roundings farther, within the band, and nearer and farther than the tolerance.
const FG_HULL = [_]vec.Vec3{ .{ 3, 0, 0 }, .{ 4, 1, 1 }, .{ 1, 3, 1 }, .{ 0, 2, 1 }, .{ 1, 4, 4 }, .{ 1, 3, 3 }, .{ 1, 3, 1 } };
const FG_HULL_NUDGE: vec.Vec3 = .{ 2e-5, -5e-6, 1.9999999943156583e-5 };
const FG_WALL_AT: vec.Vec3 = .{ 4, 3, 4 };
const FG_WALL_LO: vec.Vec3 = .{ 0, 0, 2 };
const FG_WALL_HI: vec.Vec3 = .{ 2, 4, 3 };
const FG_WALL_XSECTS: f64 = 2.1;
const FG_WALL_NUDGE: vec.Vec3 = .{ -1e-5, -2.000000005684372e-5, 0 };
const FG_WALL_SHIFTS = [_]f64{ 0, -1e-16, -2e-16, 1.1368684e-13, 1e-6, -1e-6 };
const FG_BOX_SHIFTS = [_]f64{ 0, -0.5 };
const FG_BOX = [2]vec.Vec3{ .{ 1, 1, 3 }, .{ 4, 2, 4 } };
const FG_BOX_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const FG_BOX_NUDGE: vec.Vec3 = .{ 1e-5, 0, 0 };
/// Find fh (the locus_solids session on 3b5e72da, session 1, run 226932), as the fuzzer
/// drew it: the plate over `FH_PLATE` moved `FH_PLATE_MOVE` and nudged `FH_PLATE_NUDGE` at
/// a zone of 1e-4, joined with the hull of `FH_HULL` nudged `FH_HULL_NUDGE` at the tests'
/// zone, its face in the plane of the plate's end; then the box over `FH_BOX` nudged
/// `FH_BOX_NUDGE`, each of `FH_BOX_SHIFTS` more in x and each of `FH_BOX_LIFTS` more in z,
/// at the tests' zone: its side 1e-4 beyond the hull's face in the find (in one plane with
/// it by the paves), then farther and nearer; its bottom 2.5e-4 under the hull's bottom
/// edge in the find, then nearer and farther.
const FH_PLATE = [2]vec.Vec3{ .{ 2, -98, 2 }, .{ 102, 102, 4 } };
const FH_PLATE_MOVE: vec.Vec3 = .{ 0, -0.5, -0.5 };
const FH_PLATE_NUDGE: vec.Vec3 = .{ 1e-4, 0, 0 };
const FH_HULL = [_]vec.Vec3{ .{ 2, 4, 1 }, .{ 2, 2, 1 }, .{ 2, 3, 2 }, .{ 1, 4, 4 } };
const FH_HULL_NUDGE: vec.Vec3 = .{ 1e-4, -1e-4, 2.0000000005684343e-4 };
const FH_BOX = [2]vec.Vec3{ .{ 2, 3, 1 }, .{ 4, 4, 2 } };
const FH_BOX_NUDGE: vec.Vec3 = .{ 2e-4, 2e-2, -5e-5 };
const FH_BOX_SHIFTS = [_]f64{ 0, 2e-5, -2e-5 };
const FH_BOX_LIFTS = [_]f64{ 0, -3e-5, -1e-4, 3e-5 };
/// Find fp (the locus session on cf0456b6, session 3, run 38767), as the fuzzer drew it,
/// all at the tests' zone: the hull of `FP_HULL` scaled `FP_HULL_SCALE`, moved
/// `FP_HULL_MOVE` and nudged `FP_HULL_NUDGE`, joined with the hull of `FP_OTHER_HULL` moved
/// `FP_OTHER_MOVE` and nudged `FP_OTHER_NUDGE`; then the box over `FP_BOX` nudged
/// `FP_BOX_NUDGE` (its side and the second hull's edge 2e-5 apart less a band, one common
/// block), each of `FP_BOX_SLIDES` more in y and each of `FP_BOX_LIFTS` more in z.
const FP_HULL = [_]vec.Vec3{ .{ 3, 1, 2 }, .{ 3, 0, 1 }, .{ 4, 0, 0 }, .{ 4, 1, 3 }, .{ 3, 1, 2 }, .{ 4, 1, 1 } };
const FP_HULL_SCALE: vec.Vec3 = .{ 1, 0.5, 1 };
const FP_HULL_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const FP_HULL_NUDGE: vec.Vec3 = .{ -1.9999999943156583e-5, 0, 2.000000005684342e-5 };
const FP_OTHER_HULL = [_]vec.Vec3{ .{ 0, 0, 4 }, .{ 3, 2, 2 }, .{ 0, 1, 1 }, .{ 0, 1, 3 }, .{ 4, 1, 2 }, .{ 2, 0, 4 } };
const FP_OTHER_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const FP_OTHER_NUDGE: vec.Vec3 = .{ -1.9999999943156583e-5, 0, 5e-6 };
const FP_BOX = [2]vec.Vec3{ .{ 0, 2, 3 }, .{ 3, 4, 4 } };
const FP_BOX_NUDGE: vec.Vec3 = .{ -2.000000005684342e-5, -1.9999999943156583e-5, -1.9999999943156583e-5 };
const FP_BOX_SLIDES = [_]f64{ 0, 5e-6, -5e-6 };
const FP_BOX_LIFTS = [_]f64{ 0, 1e-5 };
/// Find fo (the locus_solids session on cf0456b6, session 2, run 54846), as the fuzzer
/// drew it, at mixed zones: the hull of `FO_HULL` scaled `FO_HULL_SCALE` and nudged
/// `FO_HULL_NUDGE`, less the box over `FO_BOX` moved `FO_BOX_MOVE` and nudged
/// `FO_BOX_NUDGE`, less the wall about `FO_WALL_AT` across `FO_WALL_LO` to `FO_WALL_HI`
/// (`FO_WALL_XSECTS` thick at a zone of `FO_WALL_ZONE`) turned `FO_WALL_TURN` about
/// `FO_WALL_AXIS` through the grid's middle and nudged `FO_WALL_NUDGE`, less the top box
/// over `FO_TOP` nudged `FO_TOP_NUDGE`, then each of `FO_TOP_SHIFTS` more in x and each of
/// `FO_TOP_SLIDES` more in y: its side the find's 1.5 tolerances inside the hull's apex
/// over the first box's side, then nearer, past the apex and clear of it.
const FO_HULL = [_]vec.Vec3{ .{ 2, 1, 2 }, .{ 1, 0, 0 }, .{ 3, 1, 0 }, .{ 0, 1, 0 }, .{ 1, 0, 3 }, .{ 3, 3, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 } };
const FO_HULL_SCALE: vec.Vec3 = .{ 2, 2, 2 };
const FO_HULL_NUDGE: vec.Vec3 = .{ 1e-5, 5e-6, -2e-3 };
const FO_BOX = [2]vec.Vec3{ .{ 2, 2, 2 }, .{ 4, 4, 4 } };
const FO_BOX_MOVE: vec.Vec3 = .{ 0, 0, -1 };
const FO_BOX_NUDGE: vec.Vec3 = .{ -1e-5, -1e-5, 0 };
const FO_WALL_AT: vec.Vec3 = .{ 3, 3, 2 };
const FO_WALL_LO: vec.Vec3 = .{ 1, 1, 1 };
const FO_WALL_HI: vec.Vec3 = .{ 4, 4, 4 };
const FO_WALL_XSECTS: f64 = 2.1;
const FO_WALL_ZONE: f64 = 2e-5;
const FO_WALL_TURN: f64 = 0.014142253476507214;
const FO_WALL_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FO_WALL_NUDGE: vec.Vec3 = .{ -2e-5, 1e-5, 4e-5 };
const FO_TOP = [2]vec.Vec3{ .{ 0, 0, 3 }, .{ 4, 4, 4 } };
const FO_TOP_NUDGE: vec.Vec3 = .{ -3.9999999943156584e-5, 3.9999999943156584e-5, 0 };
const FO_TOP_SHIFTS = [_]f64{ 0, 1e-5, -1e-5, -1e-4 };
const FO_TOP_SLIDES = [_]f64{ 0, -4e-5 };
/// Find fr (the locus session on 634fd16f, session 3, run 5035), as the fuzzer drew it, all
/// at the tests' zone: the box over `FR_FIRST` turned `FR_FIRST_TURN` about z (the angular
/// tolerance less D27's band), moved `FR_FIRST_MOVE` and nudged `FR_FIRST_NUDGE`, cut to the
/// box over `FR_SECOND` moved `FR_SECOND_MOVE` and nudged `FR_SECOND_NUDGE`: a slab 1.99e-3
/// thin; joined with the box over `FR_THIRD` nudged `FR_THIRD_NUDGE` and each of
/// `FR_THIRD_SHIFTS` more in y. The slab's corner edge lies in the box's side, 5e-6 inside it
/// in the find (two solids touching along a line, the side holding the edge as a slit); then
/// 5e-6 outside it, on it, and 1e-5 and 1.5e-5 inside. The chain moved
/// whole in the find turned `FR_FIRST_TURN` about `FR_MOVE_AXIS`, shifted `FR_MOVE_SHIFT`.
const FR_FIRST = [2]vec.Vec3{ .{ 1, 2, 2 }, .{ 3, 3, 3 } };
const FR_FIRST_TURN: f64 = TURN_AT_ANGLE - TURN_BAND;
const FR_FIRST_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const FR_FIRST_NUDGE: vec.Vec3 = .{ -2.0000000057042968e-5, 0, -2e-3 };
const FR_SECOND = [2]vec.Vec3{ .{ 2, 2, 0 }, .{ 3, 4, 2 } };
const FR_SECOND_MOVE: vec.Vec3 = .{ 0, 0.5, 0 };
const FR_SECOND_NUDGE: vec.Vec3 = .{ -1.9999999936051155e-5, 0, -1e-5 };
const FR_THIRD = [2]vec.Vec3{ .{ 0, 2, 0 }, .{ 3, 3, 3 } };
const FR_THIRD_NUDGE: vec.Vec3 = .{ -1e-5, 0, 2e-5 };
const FR_THIRD_SHIFTS = [_]f64{ 5e-6, -5e-6, 0, 1e-5, 1.5e-5 };
const FR_MOVE_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FR_MOVE_SHIFT: vec.Vec3 = .{ 1e5, -2e5, 3e5 };
/// Find ft (the locus_solids session on 634fd16f, session 1, run 51290), as the fuzzer drew
/// it, at the tests' zone: the hull of `FT_HULL` turned `FT_HULL_TURN` about `FT_HULL_AXIS`
/// through the grid's middle and nudged `FT_HULL_NUDGE`, joined with the box over `FT_BOX`
/// nudged `FT_BOX_NUDGE`, less the hull of `FT_CUT` nudged `FT_CUT_NUDGE`; then with the box
/// over `FT_TOP` nudged `FT_TOP_NUDGE` (each of `FT_TOP_SLIDES` more in y and of
/// `FT_TOP_LIFTS` more in z). The top box's bottom edge along x lies 1e-5 inside the first
/// box's bottom and passes a corner of it 3.6e-5 away in the find, crossing the corner's two
/// edges of the bottom, at 76° and 34° to it, 4.4e-5 apart; slid, from 4e-5 to 2.5e-5 away,
/// and lifted, 6e-6 to 1.4e-5 inside.
const FT_HULL = [_]vec.Vec3{ .{ 1, 4, 2 }, .{ 2, 3, 1 }, .{ 4, 4, 2 }, .{ 4, 1, 4 }, .{ 2, 0, 4 }, .{ 1, 2, 2 }, .{ 0, 2, 1 }, .{ 0, 2, 4 } };
const FT_HULL_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const FT_HULL_TURN: f64 = std.math.pi / 4.0;
const FT_HULL_NUDGE: vec.Vec3 = .{ 2e-5, 2e-3, 1e-5 };
const FT_BOX = [2]vec.Vec3{ .{ 0, 2, 3 }, .{ 4, 4, 4 } };
const FT_BOX_NUDGE: vec.Vec3 = .{ 0, 2e-5, -1.9999999943156583e-5 };
const FT_CUT = [_]vec.Vec3{ .{ 4, 2, 4 }, .{ 1, 4, 1 }, .{ 3, 1, 3 }, .{ 4, 2, 3 }, .{ 4, 2, 4 }, .{ 1, 4, 2 }, .{ 1, 2, 0 } };
const FT_CUT_NUDGE: vec.Vec3 = .{ -1e-5, 5e-6, 1.9999999943156583e-5 };
const FT_TOP = [2]vec.Vec3{ .{ 1, 1, 3 }, .{ 4, 3, 4 } };
const FT_TOP_NUDGE: vec.Vec3 = .{ 0, 1e-5, -1e-5 };
const FT_TOP_SLIDES = [_]f64{ 0, 5e-6, 1e-5, -5e-6 };
const FT_TOP_LIFTS = [_]f64{ 0, -4e-6, 4e-6 };
/// Find ft's top box tilted about y through (2.5, 2, 3) by these angles, so its bottom
/// edge's gaps to the corner's two edges (1e-5 each, untilted) differ by the tilt times
/// their crossings' 4.4e-5 along x: 1e-13, 1e-12 and 1e-11, past D27's band at the
/// crossings' coordinates in place (64 ulps of 4, 5.7e-14) and within it 3e5 out (7e-9).
const FT_TOP_TILTS = [_]f64{ 0, 2.3e-9, -2.3e-9, 2.3e-8, -2.3e-8, 2.3e-7, -2.3e-7 };
/// Find fx (the locus_solids session on e40838c9, session 1, run 209925), as the fuzzer drew
/// it at the tests' zone, less the chain's first step (a plate 50 away, which took nothing
/// off): the plate with a gap of `FX_PLATE_XSECTS` tolerances about `FX_PLATE_AT` across
/// `FX_PLATE_LO` to `FX_PLATE_HI`, moved `FX_PLATE_MOVE`, with the hull of `FX_HULL` moved
/// `FX_HULL_MOVE` and nudged `FX_HULL_NUDGE`, each of `FX_HULL_SHIFTS` more in x and each of
/// `FX_HULL_LIFTS` more in z. The hull's apex, 1e-5 under the plate's top corner at
/// (2, 4) in the find, merged with it, and its three edges from there (one upright along
/// the plate's corner edge, two at 19 degrees to it) each pass the plate's bottom corner
/// within reach; shifted, the upright edge up to 1e-5 off the plate's corner edge or into
/// the plate, and 1e-4 off or in (the solids touching, made), and lifted, the apex from
/// 1.5e-5 under the top corner to 4e-5 over it.
const FX_PLATE_XSECTS: f64 = 3;
const FX_PLATE_AT: vec.Vec3 = .{ 0, 1, 3 };
const FX_PLATE_LO: vec.Vec3 = .{ 2, 2, 1 };
const FX_PLATE_HI: vec.Vec3 = .{ 4, 3, 3 };
const FX_PLATE_MOVE: vec.Vec3 = .{ 0, 1, 1 };
const FX_HULL = [_]vec.Vec3{ .{ 3, 4, 0 }, .{ 2, 3, 4 }, .{ 3, 2, 0 }, .{ 2, 3, 0 } };
const FX_HULL_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const FX_HULL_NUDGE: vec.Vec3 = .{ 0, 0, 2e-5 };
const FX_HULL_SHIFTS = [_]f64{ 0, 5e-6, -5e-6, 1e-5, 1e-4, -1e-4 };
const FX_HULL_LIFTS = [_]f64{ 0, -5e-6, 5e-6, 1e-5, 5e-5 };
/// Find fy (the locus_solids session on 42ba0dd6, session 2, run 17595), as the fuzzer drew
/// it at the tests' zone: the box over `FY_FIRST` moved `FY_FIRST_MOVE` and nudged
/// `FY_FIRST_NUDGE`, meeting the box over `FY_SECOND` turned a half turn about y through the
/// grid's middle, moved `FY_SECOND_MOVE` and nudged `FY_SECOND_NUDGE`; that and the box over
/// `FY_THIRD` nudged `FY_THIRD_NUDGE` and each of `FY_THIRD_LIFTS` in z. The intersection of
/// the first two is a box whose side at x = 3 (the turned box's, its normal 1.2e-16 off
/// square to the bottom's) the third box's side shares; the third's top lies over the
/// bottom by the tolerance and 5.7e-14 in the find (the band at the model's size), its
/// bottom's corners 1e-5 under its plane; lifted, the tolerance less the band, the
/// tolerance, and clear either side of it.
const FY_FIRST = [2]vec.Vec3{ .{ 0, 2, 0 }, .{ 3, 4, 4 } };
const FY_FIRST_MOVE: vec.Vec3 = .{ 0, -0.5, 1 };
const FY_FIRST_NUDGE: vec.Vec3 = .{ 1e-5, 0, 0 };
const FY_SECOND = [2]vec.Vec3{ .{ 2, 2, 2 }, .{ 4, 3, 3 } };
const FY_SECOND_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const FY_SECOND_NUDGE: vec.Vec3 = .{ 0, -2e-3, -1e-5 };
const FY_THIRD = [2]vec.Vec3{ .{ 2, 1, 0 }, .{ 3, 4, 1 } };
const FY_THIRD_NUDGE: vec.Vec3 = .{ 0, 5e-6, 0 };
const FY_THIRD_LIFTS = [_]f64{ 2.000000005684342e-5, 1.9999999943156583e-5, 2e-5, 1.5e-5, 2.5e-5 };
/// Find fz (the locus session on 42ba0dd6, session 2, run 25581), as the fuzzer drew it, all
/// at the tests' zone: the hull of `FZ_HULL` turned `FZ_HULL_TURN` about z and moved
/// `FZ_HULL_MOVE`; joined with the plate with a gap of `FZ_PLATE_XSECTS` tolerances about
/// `FZ_FIRST_AT` across `FZ_FIRST_LO` to `FZ_FIRST_HI`, turned each of `FZ_FIRST_TURNS`
/// about z, moved `FZ_FIRST_MOVE` and nudged `FZ_FIRST_NUDGE` and each of
/// `FZ_FIRST_SHIFTS` in y; then the step with the plate with such a gap about `FZ_SECOND_AT`
/// across `FZ_SECOND_LO` to `FZ_SECOND_HI`, moved `FZ_SECOND_MOVE`. The second plate's
/// corner edge, upright at (2, 2), lies on the hull's face at 45° and within reach of the
/// first plate's side, the side's plane 2e-5 less 7.3e-8 from it in the find: its ends
/// stand from square to the line of the two faces by the first plate's turn. The turns: the
/// find's (the angular tolerance's own angle), D27's band either way, and turns clear of it
/// either way; the shifts: the find's, the side 1e-5 nearer, and past reach.
const FZ_HULL = [_]vec.Vec3{ .{ 4, 2, 4 }, .{ 1, 0, 1 }, .{ 3, 4, 3 }, .{ 1, 0, 2 }, .{ 0, 0, 3 }, .{ 0, 1, 4 }, .{ 0, 2, 0 } };
const FZ_HULL_TURN: f64 = std.math.pi / 2.0;
const FZ_HULL_MOVE: vec.Vec3 = .{ 0.5, -1, 0 };
const FZ_PLATE_XSECTS: f64 = 2.1;
const FZ_FIRST_AT: vec.Vec3 = .{ 2, 2, 3 };
const FZ_FIRST_LO: vec.Vec3 = .{ 0, 0, 2 };
const FZ_FIRST_HI: vec.Vec3 = .{ 2, 2, 3 };
const FZ_FIRST_TURNS = [_]f64{ TURN_AT_ANGLE, TURN_AT_ANGLE - TURN_BAND, TURN_AT_ANGLE + TURN_BAND, 1e-2, 2e-2 };
const FZ_FIRST_MOVE: vec.Vec3 = .{ 0, 0, -0.5 };
const FZ_FIRST_NUDGE: vec.Vec3 = .{ -5e-6, 0, 0 };
const FZ_FIRST_SHIFTS = [_]f64{ -2.0000000035527437e-5, -1e-5, -3e-5 };
const FZ_SECOND_AT: vec.Vec3 = .{ 4, 2, 2 };
const FZ_SECOND_LO: vec.Vec3 = .{ 0, 2, 0 };
const FZ_SECOND_HI: vec.Vec3 = .{ 1, 4, 2 };
const FZ_SECOND_MOVE: vec.Vec3 = .{ 1, 0, 1 };
/// Find gb (the locus_solids session on 42ba0dd6, session 3, run 317490), as the fuzzer drew
/// it: the hull of `GB_HULL` nudged `GB_HULL_NUDGE` at the tests' zone, joined with the plate
/// over `GB_PLATE` at the zone `GB_ZONE`, scaled `GB_PLATE_SCALE` and nudged
/// `GB_PLATE_NUDGE`, the plate's top front edge on the hull's face at 45° (the two touching
/// along that line, an edge for each); then the step with the wall with a gap of
/// `GB_WALL_XSECTS` tolerances about `GB_WALL_AT` across `GB_WALL_LO` to `GB_WALL_HI` at that
/// zone, turned `GB_WALL_TURN` about y through the grid's middle, moved `GB_WALL_MOVE` and
/// nudged `GB_WALL_NUDGE` and each of `GB_WALL_LIFTS` in z. The wall's thin side lies in one
/// plane with the plate's end, 1e-4 off, its bottom edge 4e-4 under the plate's corner in
/// the find, across the plate's upright corner edge and the hull's edge from that corner,
/// within reach of both; then higher, toward the corner, and lower, past reach of the hull's
/// edge.
const GB_HULL = [_]vec.Vec3{ .{ 4, 1, 1 }, .{ 3, 1, 1 }, .{ 0, 1, 4 }, .{ 2, 1, 4 }, .{ 4, 0, 0 }, .{ 4, 2, 1 }, .{ 3, 4, 3 }, .{ 4, 3, 1 } };
const GB_HULL_NUDGE: vec.Vec3 = .{ 2e-5, -2.000000005684342e-5, 2.000000005684342e-5 };
const GB_ZONE: f64 = 1e-4;
const GB_PLATE = [2]vec.Vec3{ .{ -98, -98, 0 }, .{ 2, 2, 4 } };
const GB_PLATE_SCALE: vec.Vec3 = .{ 1, 0.5, 0.5 };
const GB_PLATE_NUDGE: vec.Vec3 = .{ -1e-4, -1e-4, 0 };
const GB_WALL_XSECTS: f64 = 3;
const GB_WALL_AT: vec.Vec3 = .{ 2, 1, 4 };
const GB_WALL_LO: vec.Vec3 = .{ 3, 0, 1 };
const GB_WALL_HI: vec.Vec3 = .{ 4, 3, 4 };
const GB_WALL_TURN: f64 = std.math.pi / 2.0;
const GB_WALL_MOVE: vec.Vec3 = .{ 1, -0.5, 0 };
const GB_WALL_NUDGE: vec.Vec3 = .{ 0, 0, -1e-4 };
const GB_WALL_LIFTS = [_]f64{ 0, 5e-5, -5e-5, 1e-4, -1e-4, 2e-4, -2e-4 };
/// Find gc (the locus_solids session on 42ba0dd6, session 1, run 213278), as the fuzzer
/// drew it: the box over `GC_BOX` turned `GC_BOX_TURN` about x through the grid's middle
/// and nudged `GC_BOX_NUDGE` and each of `GC_BOX_SHIFTS` in x, joined with the plate over
/// `GC_PLATE` at the zone `GC_PLATE_ZONE`, moved `GC_PLATE_MOVE` and nudged
/// `GC_PLATE_NUDGE`; less the box over `GC_NOTCH` turned an eighth of a turn about y,
/// moved `GC_NOTCH_MOVE` and nudged `GC_NOTCH_NUDGE`; then the step with the box over
/// `GC_CUT` moved `GC_CUT_MOVE` and nudged `GC_CUT_NUDGE` and each of `GC_CUT_SHIFTS` in x.
/// The box's side and the plate's at x = 2.0002 are one plane record facing apart (the
/// operand's two solids touching there, 1.8e-4 apart at the plate's tolerance of 2e-4),
/// and the cut's side faces as the plate's, 1e-4 off in the find and 5e-5 nearer and
/// farther; the box's side as in the find and 3e-5 nearer the plate's.
const GC_BOX = [2]vec.Vec3{ .{ 1, 1, 1 }, .{ 2, 4, 2 } };
const GC_BOX_TURN: f64 = 0.014142253478516982;
const GC_BOX_NUDGE: vec.Vec3 = .{ 0, 1e-5, -2e-5 };
const GC_BOX_SHIFTS = [_]f64{ 1.999999994295846e-5, 5e-5 };
const GC_PLATE = [2]vec.Vec3{ .{ 2, -48, 2 }, .{ 52, 102, 4 } };
const GC_PLATE_ZONE: f64 = 1e-4;
const GC_PLATE_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const GC_PLATE_NUDGE: vec.Vec3 = .{ 1.9999999855759826e-4, 0, -1e-4 };
const GC_NOTCH = [2]vec.Vec3{ .{ 2, 2, 0 }, .{ 3, 4, 3 } };
const GC_NOTCH_MOVE: vec.Vec3 = .{ 0, 0.5, 0 };
const GC_NOTCH_NUDGE: vec.Vec3 = .{ 2.0000000006394886e-4, 0, 2e-2 };
const GC_CUT = [2]vec.Vec3{ .{ 2, 1, 0 }, .{ 4, 4, 4 } };
const GC_CUT_MOVE: vec.Vec3 = .{ 0, 0, 1 };
const GC_CUT_NUDGE: vec.Vec3 = .{ 0, 2.0000000007105428e-4, 0 };
const GC_CUT_SHIFTS = [_]f64{ 1e-4, 5e-5, 1.5e-4 };
/// Find gd (the locus session on 42ba0dd6, session 1, run 105206), as the fuzzer drew it,
/// all at the tests' zone: the hull of `GD_HULL` turned `GD_TURN` about x through the
/// grid's middle, moved `GD_HULL_MOVE` and nudged `GD_HULL_NUDGE`; joined with the box over
/// `GD_BOX` turned a half turn about z, moved `GD_BOX_MOVE` and nudged `GD_BOX_NUDGE`; with
/// the wall with a gap of `GD_WALL_XSECTS` tolerances about `GD_WALL_AT` across
/// `GD_WALL_LO` to `GD_WALL_HI`, turned `GD_TURN` about y and nudged `GD_WALL_NUDGE`; then
/// the step with the box over `GD_LAST` nudged `GD_LAST_NUDGE` and each of
/// `GD_LAST_SHIFTS` in y. The union of the three touches itself at y = 1.00002 (two faces
/// facing apart, two records one plane to rounding), and the last box's side faces as one
/// of them, 1.5e-5 off in the find, 1e-5 off, on it and 2.5e-5 off.
const GD_HULL = [_]vec.Vec3{ .{ 4, 1, 4 }, .{ 2, 3, 1 }, .{ 3, 3, 1 }, .{ 4, 0, 4 }, .{ 3, 2, 0 }, .{ 1, 4, 0 }, .{ 4, 1, 2 }, .{ 0, 1, 1 } };
const GD_TURN: f64 = 0.3;
const GD_HULL_MOVE: vec.Vec3 = .{ 0, 1, 1e-15 };
const GD_HULL_NUDGE: vec.Vec3 = .{ 2e-5, 0, -2e-5 };
const GD_BOX = [2]vec.Vec3{ .{ 2, 3, 1 }, .{ 4, 4, 2 } };
const GD_BOX_MOVE: vec.Vec3 = .{ -1e-15, 0, 0 };
const GD_BOX_NUDGE: vec.Vec3 = .{ 2e-5, 2.000000002842171e-5, 2e-5 };
const GD_WALL_XSECTS: f64 = 2.1;
const GD_WALL_AT: vec.Vec3 = .{ 4, 4, 3 };
const GD_WALL_LO: vec.Vec3 = .{ 0, 1, 2 };
const GD_WALL_HI: vec.Vec3 = .{ 4, 3, 3 };
const GD_WALL_NUDGE: vec.Vec3 = .{ -2e-5, 2e-5, -2e-5 };
const GD_LAST = [2]vec.Vec3{ .{ 2, 1, 1 }, .{ 4, 3, 3 } };
const GD_LAST_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, 0, -5e-6 };
const GD_LAST_SHIFTS = [_]f64{ 5e-6, 1e-5, 2e-5, -5e-6 };
/// Find ge (the locus_solids session on 59ce02d1, session 3, run 46289), as the fuzzer drew
/// it, all at the tests' zone: the box over `GE_FIRST` turned a quarter turn about x through
/// the grid's middle and nudged `GE_FIRST_NUDGE`, and the box over `GE_SECOND` nudged
/// `GE_SECOND_NUDGE` and each of `GE_SECOND_LIFTS` in z, apart; that union and the box over
/// `GE_THIRD` moved `GE_THIRD_MOVE` and nudged `GE_THIRD_NUDGE` and each of
/// `GE_THIRD_SHIFTS` in x. The third box's side and bottom lie 1e-5 inside the first's, one
/// plane each to the tolerance, and the union's bottom edge along them is one edge from the
/// first box's corner to the second box's side, on the first box's line or the third's
/// (`simplify.hold`): the two as near the faces in the find, the first's nearer with the
/// third's side shifted. The second box's bottom and top edges cross that side's plane the
/// tolerance from the first box's line to rounding in the find (its bottom 2e-5 under it),
/// then either side within the band, nearer, farther and at the third box's bottom.
const GE_FIRST = [2]vec.Vec3{ .{ 3, 2, 2 }, .{ 4, 4, 4 } };
const GE_FIRST_NUDGE: vec.Vec3 = .{ 0, -1e-5, 1e-5 };
const GE_SECOND = [2]vec.Vec3{ .{ 3, 3, 2 }, .{ 4, 4, 4 } };
const GE_SECOND_NUDGE: vec.Vec3 = .{ 2e-5, 2e-5, -1e-5 };
const GE_SECOND_LIFTS = [_]f64{ 0, 1e-14, -1e-14, 5e-6, -5e-6, 1e-5 };
const GE_THIRD = [2]vec.Vec3{ .{ 2, 2, 2 }, .{ 4, 4, 4 } };
const GE_THIRD_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const GE_THIRD_NUDGE: vec.Vec3 = .{ -1e-5, 0, 2e-5 };
const GE_THIRD_SHIFTS = [_]f64{ 0, -5e-6 };
/// Find gf (the locus session on 59ce02d1, session 3, run 71685), as the fuzzer drew it: the
/// hull of `GF_HULL` turned `GF_HULL_TURN` about z through the grid's middle, scaled
/// `GF_HULL_SCALE`, moved `GF_HULL_MOVE` and nudged `GF_HULL_NUDGE` at the tests' zone;
/// joined with the plate over `GF_PLATE` at the zone `GF_COARSE`, turned `GF_PLATE_TURN`
/// about z, moved `GF_PLATE_MOVE` and nudged `GF_PLATE_NUDGE`; with the wall with a gap of
/// `GF_WALL_XSECTS` tolerances about `GF_WALL_AT` across `GF_WALL_LO` to `GF_WALL_HI` at that
/// zone, nudged `GF_WALL_NUDGE`; less the box over `GF_BOX` moved `GF_BOX_MOVE` and nudged
/// `GF_BOX_NUDGE` and each of `GF_BOX_SHIFTS` more in x, at the tests' zone. The box's top
/// lies in the plane of the plate's bottom and its side inside the wall (1.6e-4 from the
/// wall's face in the find, then nearer either face). Moved whole in the find turned
/// `GF_MOVE_TURN` about `GF_MOVE_AXIS`, shifted `GF_MOVE_SHIFT`.
const GF_HULL = [_]vec.Vec3{ .{ 4, 1, 2 }, .{ 1, 2, 3 }, .{ 4, 1, 0 }, .{ 3, 1, 4 }, .{ 3, 0, 0 }, .{ 3, 4, 0 }, .{ 1, 4, 2 }, .{ 3, 3, 4 } };
const GF_HULL_TURN: f64 = 0.014142253478516982;
const GF_HULL_SCALE: vec.Vec3 = .{ 0.5, 0.5, 0.5 };
const GF_HULL_MOVE: vec.Vec3 = .{ 0, 0, 0.5 };
const GF_HULL_NUDGE: vec.Vec3 = .{ 0, -1e-5, 0 };
const GF_COARSE: f64 = 1e-4;
const GF_PLATE = [2]vec.Vec3{ .{ -48, -98, 3 }, .{ 2, 52, 4 } };
const GF_PLATE_TURN: f64 = 0.014142253477512098;
const GF_PLATE_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const GF_PLATE_NUDGE: vec.Vec3 = .{ 0, 2.0000000140257e-4, 1.9999999859743003e-4 };
const GF_WALL_XSECTS: f64 = 2.1;
const GF_WALL_AT: vec.Vec3 = .{ 2, 1, 3 };
const GF_WALL_LO: vec.Vec3 = .{ 0, 0, 1 };
const GF_WALL_HI: vec.Vec3 = .{ 4, 4, 4 };
const GF_WALL_NUDGE: vec.Vec3 = .{ 5e-5, -5e-5, 2.0000000005684343e-4 };
const GF_BOX = [2]vec.Vec3{ .{ 0, 0, 1 }, .{ 2, 1, 3 } };
const GF_BOX_MOVE: vec.Vec3 = .{ 0, 0.5, 0 };
const GF_BOX_NUDGE: vec.Vec3 = .{ 2e-4, 0, 2.0000000004263257e-4 };
const GF_BOX_SHIFTS = [_]f64{ 0, 1e-5, 2e-5, -4e-5, -6e-5, 9e-5, -1e-4, 4e-5 };
const GF_MOVE_TURN: f64 = std.math.pi / 4.0;
const GF_MOVE_AXIS: vec.Vec3 = .{ 1, 0, 0 };
const GF_MOVE_SHIFT: vec.Vec3 = .{ 1000, -2000, 500 };
/// Find gg (the locus session on 59ce02d1, session 2, run 125756), as the solids fuzzer drew
/// it: the plate over `GG_FIRST` nudged `GG_FIRST_NUDGE` at the zone its size gives
/// (`GG_ZONE`), joined with the plate `GG_GAP_XSECTS` of that zone's intersection tolerances
/// thick about `GG_GAP_AT` across `GG_GAP_LO` to `GG_GAP_HI`, nudged `GG_GAP_NUDGE`; that
/// union and the hull of `GG_HULL` at the tests' zone, nudged `GG_HULL_NUDGE` and each of
/// `GG_HULL_SHIFTS` in y. The hull's face crosses the first plate's end (x = 2 less the
/// nudge) along y = 1 less 7e-13, the tolerance less that from the thin plate's side
/// (y = 0.9998), so the end's boundary there runs from the hull's vertex down its section
/// to the thin plate's top corner, along the plate's upright edge 4.2e-4 long, and back up
/// the section: then nearer within a band, at the tolerance, past it by a band, and well
/// within and beyond. The find's chain was moved whole turned a quarter about
/// `GG_MOVE_AXIS`, shifted `GG_MOVE_SHIFT`.
const GG_ZONE: f64 = 1e-4;
const GG_FIRST = [2]vec.Vec3{ .{ -98, -98, 0 }, .{ 2, 102, 3 } };
const GG_FIRST_NUDGE: vec.Vec3 = .{ -1.9999999855049283e-4, 0, 1.9999999855049283e-4 };
const GG_GAP_XSECTS: f64 = 2.1;
const GG_GAP_AT: vec.Vec3 = .{ 2, 0, 1 };
const GG_GAP_LO: vec.Vec3 = .{ 1, 1, 3 };
const GG_GAP_HI: vec.Vec3 = .{ 4, 4, 4 };
const GG_GAP_NUDGE: vec.Vec3 = .{ 5e-5, -2e-4, -2e-2 };
const GG_HULL = [_]vec.Vec3{ .{ 0, 2, 2 }, .{ 0, 3, 0 }, .{ 4, 0, 1 }, .{ 4, 4, 0 }, .{ 0, 4, 2 }, .{ 3, 4, 3 }, .{ 4, 4, 2 }, .{ 0, 2, 0 } };
const GG_HULL_NUDGE: vec.Vec3 = .{ 2.0000000005684343e-4, -2e-4, -1.999999999431566e-4 };
const GG_HULL_SHIFTS = [_]f64{ 0, -3e-11, 7e-13, 3e-11, -1e-9, -1e-6, 1e-6 };
const GG_MOVE_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const GG_MOVE_SHIFT: vec.Vec3 = .{ 1000, -2000, 500 };
/// Find gh (the locus session on 59ce02d1, session 1, run 89448), as the fuzzer drew it: the
/// plate over `GH_FIRST` moved `GH_FIRST_MOVE` and nudged `GH_FIRST_NUDGE`, joined with the
/// plate over `GH_SECOND` turned a quarter turn about z through the grid's middle and nudged
/// `GH_SECOND_NUDGE` and each of `GH_SECOND_SHIFTS` in x, both at the plates' zone; then the
/// step with the hull of `GH_HULL` nudged `GH_HULL_NUDGE` at the tests' zone. The first
/// plate's side at x = 1.9999 and the hull's at x = 1.9998 are one coplanar group, and the
/// first plate's plane, moving the group least, takes the hull's side the reach of the
/// second plate's side at x = 2.0001 (exactly the tolerance in the find, to rounding), where
/// the second plate's corner edge crosses the hull's side's edge; then within it, either
/// side within the band, and beyond it.
const GH_FIRST = [2]vec.Vec3{ .{ 2, 2, 2 }, .{ 52, 102, 4 } };
const GH_FIRST_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const GH_FIRST_NUDGE: vec.Vec3 = .{ -1e-4, 0, 5e-5 };
const GH_SECOND = [2]vec.Vec3{ .{ -98, 2, 1 }, .{ 2, 52, 4 } };
const GH_SECOND_NUDGE: vec.Vec3 = .{ 1e-4, -1e-4, -2e-2 };
const GH_SECOND_SHIFTS = [_]f64{ 0, 1e-14, -1e-14, -5e-5, 5e-5 };
const GH_HULL = [_]vec.Vec3{ .{ 3, 1, 0 }, .{ 2, 4, 1 }, .{ 3, 2, 2 }, .{ 2, 1, 4 }, .{ 2, 0, 2 }, .{ 4, 2, 4 } };
const GH_HULL_NUDGE: vec.Vec3 = .{ -2e-4, 2e-2, -1e-4 };
/// Find gi (the locus_solids session on 8536a304, session 3, run 44755), as the fuzzer drew
/// it at the tests' zone: the plate with a gap of `GI_PLATE_XSECTS` tolerances about
/// `GI_PLATE_AT` across `GI_PLATE_LO` to `GI_PLATE_HI`, nudged `GI_PLATE_NUDGE`, with the
/// hull of `GI_HULL` (a point drawn twice) nudged `GI_HULL_NUDGE`, each of `GI_HULL_SHIFTS`
/// more in x and each of `GI_HULL_LIFTS` more in z. The hull's corner at (1, 4, 0) lies
/// 1.5e-5 behind the plate's side at x = 1 in the find, and its edge toward (2, 4, 2) runs
/// through the side's top edge exactly, its edge toward (3, 0, 2) to the top edge within
/// reach: the piece of the side between them lies within the zone of the hull all over;
/// then the corner nearer the side and farther behind it, and the edges through the top
/// edge below and above it.
const GI_PLATE_XSECTS: f64 = 3;
const GI_PLATE_AT: vec.Vec3 = .{ 3, 0, 0 };
const GI_PLATE_LO: vec.Vec3 = .{ 0, 0, 2 };
const GI_PLATE_HI: vec.Vec3 = .{ 1, 4, 3 };
const GI_PLATE_NUDGE: vec.Vec3 = .{ -5e-6, 2e-3, -5e-6 };
const GI_HULL = [_]vec.Vec3{ .{ 2, 3, 0 }, .{ 3, 0, 2 }, .{ 2, 4, 2 }, .{ 0, 4, 3 }, .{ 1, 4, 0 }, .{ 0, 4, 3 } };
const GI_HULL_NUDGE: vec.Vec3 = .{ -2.000000005684342e-5, -2.000000005684342e-5, -5e-6 };
const GI_HULL_SHIFTS = [_]f64{ 0, 3e-6, -3e-6, 1e-5 };
const GI_HULL_LIFTS = [_]f64{ 0, 3e-6, -3e-6 };
/// Find gj (the locus_solids session on 8536a304, session 1, run 105065), as the fuzzer
/// drew it at the tests' zone: the box over `GJ_BOX` turned `GJ_BOX_TURN` about x through
/// the grid's middle and nudged `GJ_BOX_NUDGE`, with the hull of `GJ_HULL` nudged
/// `GJ_HULL_NUDGE`, each of `GJ_HULL_SHIFTS` more in x, each of `GJ_HULL_SLIDES` more in y
/// and each of `GJ_HULL_LIFTS` more in z. The hull's face at 45° to the box's side at x = 4
/// passes 1.06e-5 from the box's vertical edge there, and the hull's vertical edge lies
/// 1e-5 off the box's side, 2.5e-5 beside the box's edge, each edge in the other's face in
/// the find; then the hull nearer and farther in x, slid either way along y and lifted.
const GJ_BOX = [2]vec.Vec3{ .{ 2, 1, 2 }, .{ 4, 3, 4 } };
const GJ_BOX_TURN: f64 = 1e-6;
const GJ_BOX_NUDGE: vec.Vec3 = .{ -2.0000000056843434e-5, -2e-5, -1e-5 };
const GJ_HULL = [_]vec.Vec3{ .{ 1, 4, 1 }, .{ 2, 4, 1 }, .{ 3, 0, 1 }, .{ 1, 1, 1 }, .{ 4, 1, 4 }, .{ 0, 1, 3 }, .{ 4, 1, 1 } };
const GJ_HULL_NUDGE: vec.Vec3 = .{ -1e-5, 5e-6, -5e-6 };
const GJ_HULL_SHIFTS = [_]f64{ 0, 1e-6, -1e-6, 3e-6 };
const GJ_HULL_SLIDES = [_]f64{ 0, 1e-6, -3e-6 };
const GJ_HULL_LIFTS = [_]f64{ 0, 5e-6 };
/// Find gk (the locus_solids session on 18a39230, session 2, run 109675), as the fuzzer drew
/// it at the tests' zone: the hull of `GK_FIRST` moved `GK_FIRST_MOVE` and nudged
/// `GK_FIRST_NUDGE`; the wall with a gap of `GK_WALL_XSECTS` tolerances about `GK_WALL_AT`
/// across `GK_WALL_LO` to `GK_WALL_HI`, nudged `GK_WALL_NUDGE`; the box over `GK_BOX` moved
/// `GK_BOX_MOVE` and nudged `GK_BOX_NUDGE`, each of `GK_BOX_SHIFTS` more in y; the hull of
/// `GK_HULL` turned `GK_HULL_TURN` about `GK_HULL_AXIS` through the grid's middle and nudged
/// `GK_HULL_NUDGE`. The box's front lies the wall's front's distance less a hair past it and
/// its bottom as far past the first hull's top, so the box's bottom front edge and the
/// union's edge where the wall's front meets the hull's top lie on lines symmetric about
/// the two faces' planes, each 1e-5 off the other's face, a tie to rounding in the find;
/// then the box's front nearer and farther by rounding and by 1e-6.
const GK_FIRST = [_]vec.Vec3{ .{ 2, 1, 0 }, .{ 4, 3, 2 }, .{ 3, 1, 2 }, .{ 0, 3, 2 }, .{ 2, 1, 1 } };
const GK_FIRST_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const GK_FIRST_NUDGE: vec.Vec3 = .{ 0, 0, 1e-5 };
const GK_WALL_XSECTS: f64 = 3;
const GK_WALL_AT: vec.Vec3 = .{ 3, 2, 0 };
const GK_WALL_LO: vec.Vec3 = .{ 3, 1, 1 };
const GK_WALL_HI: vec.Vec3 = .{ 4, 4, 4 };
const GK_WALL_NUDGE: vec.Vec3 = .{ -2e-3, 1e-5, 5e-6 };
const GK_BOX = [2]vec.Vec3{ .{ 0, 1, 2 }, .{ 3, 4, 3 } };
const GK_BOX_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const GK_BOX_NUDGE: vec.Vec3 = .{ 0, 1.9999999943156583e-5, 1.9999999943156583e-5 };
const GK_BOX_SHIFTS = [_]f64{ 0, 1e-14, -1e-14, 1e-6, -1e-6 };
const GK_HULL = [_]vec.Vec3{ .{ 2, 1, 0 }, .{ 4, 0, 1 }, .{ 1, 3, 4 }, .{ 4, 2, 0 }, .{ 4, 0, 2 }, .{ 2, 0, 3 }, .{ 3, 0, 4 }, .{ 3, 0, 0 } };
const GK_HULL_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const GK_HULL_TURN: f64 = 1e-6;
const GK_HULL_NUDGE: vec.Vec3 = .{ -2.0000000056843444e-5, 1e-5, -1e-5 };
/// Find gm (the locus_solids session on 18a39230, session 3, run 152697), as the fuzzer drew
/// it at the tests' zone: the hull of `GM_FIRST` turned `GM_FIRST_TURN` about z through the
/// grid's middle and nudged `GM_FIRST_NUDGE`; the wall with a gap of `GM_WALL_XSECTS`
/// tolerances about `GM_WALL_AT` across `GM_WALL_LO` to `GM_WALL_HI`, nudged
/// `GM_WALL_NUDGE`; the box over `GM_BOX` nudged `GM_BOX_NUDGE`; the hull of `GM_HULL`
/// turned `GM_HULL_TURN` about z through the grid's middle, moved `GM_HULL_MOVE` and nudged
/// `GM_HULL_NUDGE`, each of `GM_HULL_SHIFTS` more in x and each of `GM_HULL_LIFTS` more in
/// z. The first hull's bottom lies 1.5e-5 over the box's, one plane, and the union's edge
/// along the wall's side at the bottom is joined on the first hull's line, 1.5e-5 over its
/// ends; the last hull's corner lies 2.5e-5 over the box's bottom, 2.5e-5 up the union's
/// upright edge from its bottom corner, 2.55e-5 from the bottom edge's ends' segment and
/// 1.1e-5 from its line in the find; then the corner along the edge to past its end's
/// strip, and lower and higher, to past the line's reach.
const GM_FIRST = [_]vec.Vec3{ .{ 3, 4, 1 }, .{ 1, 0, 1 }, .{ 1, 3, 4 }, .{ 2, 0, 2 }, .{ 4, 1, 4 }, .{ 1, 1, 1 }, .{ 1, 1, 1 }, .{ 1, 1, 3 } };
const GM_FIRST_TURN: f64 = 0.014142253478516982;
const GM_FIRST_NUDGE: vec.Vec3 = .{ -1e-5, -1e-5, 1e-5 };
const GM_WALL_XSECTS: f64 = 3;
const GM_WALL_AT: vec.Vec3 = .{ 4, 1, 4 };
const GM_WALL_LO: vec.Vec3 = .{ 1, 3, 0 };
const GM_WALL_HI: vec.Vec3 = .{ 2, 4, 2 };
const GM_WALL_NUDGE: vec.Vec3 = .{ 1.9999999943156156e-5, -5e-6, -1e-5 };
const GM_BOX = [2]vec.Vec3{ .{ 1, 0, 1 }, .{ 4, 4, 2 } };
const GM_BOX_NUDGE: vec.Vec3 = .{ -1e-5, 0, -5e-6 };
const GM_HULL = [_]vec.Vec3{ .{ 2, 0, 0 }, .{ 2, 3, 0 }, .{ 0, 1, 1 }, .{ 2, 0, 1 }, .{ 1, 1, 4 }, .{ 0, 3, 0 }, .{ 2, 0, 1 }, .{ 0, 4, 3 } };
const GM_HULL_TURN: f64 = std.math.pi / 2.0;
const GM_HULL_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const GM_HULL_NUDGE: vec.Vec3 = .{ -2.000000005684342e-5, 0, 2e-5 };
const GM_HULL_SHIFTS = [_]f64{ 0, -4e-6, -6.3e-5 };
const GM_HULL_LIFTS = [_]f64{ 0, -3e-6, 4e-6, 1.3e-5 };
/// gm's sibling, edge–edge (`pave.Filler.edgeEdge` meets two edges by the segments between
/// their ends): gm's chain to the box (`gmOperands`), whose union's bottom edge along the
/// wall's side keeps the first hull's line 1.5e-5 over its ends, and a wedge, the prism
/// whose ridge runs along each of `EE_RIDGES` through `EE_RIDGE_AT` `EE_RIDGE_HALF` either
/// way, its other long edges `EE_WEDGE_DEPTH` off the ridge, toward the edge or away from it,
/// and `EE_WEDGE_HALF_WIDTH` either side. Nudged `EE_NUDGE`, the ridge crosses the plane of
/// the wall's side on the edge's line; lifted by each of the ridge's lifts more, it passes
/// the edge's line at the lift times the cosine of the ridge's slope across the edge (0.71,
/// 0.45, 0.24) and the segment at that of 1.5e-5 more: within reach of both (the first
/// lift), at the segment's band (the second), within reach of the line alone (2.2e-5 to
/// 2.8e-5 from the segment, 1.1e-5 to 1.8e-5 from the line), at the line's band, and beyond
/// both. The first ridge's first line-alone lift crosses the side within reach of the line
/// (edge–face's crossing); the others cross both faces of the edge beyond reach of either,
/// edge–edge's alone.
const EE_RIDGES = [_]struct { dir: vec.Vec3, lifts: []const f64 }{
    .{ .dir = .{ 0, 1, 1 }, .lifts = &.{ 8e-6, 1.3284271247461905e-5, 1.6e-5, 2.4e-5, 2.8284271247461906e-5, 3.4e-5 } },
    .{ .dir = .{ 1, 1, 2 }, .lifts = &.{ 2.5e-5, 2.9721359549995804e-5, 3.7e-5, 4.47213595499958e-5, 5.5e-5 } },
    .{ .dir = .{ 0, 1, 4 }, .lifts = &.{ 5e-5, 6.746211251235322e-5, 7.5e-5, 8.246211251235322e-5, 9.5e-5 } },
};
const EE_RIDGE_AT: vec.Vec3 = .{ 3.1, 3, 1 };
const EE_RIDGE_HALF: f64 = 0.1;
const EE_WEDGE_DEPTH: f64 = 0.1;
const EE_WEDGE_HALF_WIDTH: f64 = 0.1;
const EE_NUDGE: vec.Vec3 = .{ 0, -5e-6, 1e-5 };
/// Find gl (the locus session on 18a39230, session 1, run 64865), as the fuzzer drew it at
/// the tests' zone: the wall with a gap of `GL_FIRST_XSECTS` tolerances about `GL_FIRST_AT`
/// across `GL_FIRST_LO` to `GL_FIRST_HI`, moved `GL_FIRST_MOVE` and nudged `GL_FIRST_NUDGE`;
/// the wall with a gap of `GL_SECOND_XSECTS` about `GL_SECOND_AT` across `GL_SECOND_LO` to
/// `GL_SECOND_HI`, moved `GL_SECOND_MOVE` and nudged `GL_SECOND_NUDGE`; the hull of `GL_HULL`
/// moved `GL_HULL_MOVE` and nudged `GL_HULL_NUDGE`, each of `GL_HULL_SLIDES` more in y; the
/// chain moved whole as the find was (`GL_TURN` about y, then shifted `GL_SHIFT`). The
/// second wall's corner edge runs 2e-3 down from the union's top, then a section 0.5 long
/// below it, to the hull's corner 1.94e-5 off the corner edge's line at a tolerance of
/// 2e-5 in the find; then the hull nearer, and farther by less and by more than the band
/// the wall's line carried 3e5 out when it was taken as known along the 2e-3 alone.
const GL_FIRST_XSECTS: f64 = 2.1;
const GL_FIRST_AT: vec.Vec3 = .{ 2, 3, 1 };
const GL_FIRST_LO: vec.Vec3 = .{ 1, 0, 0 };
const GL_FIRST_HI: vec.Vec3 = .{ 3, 4, 2 };
const GL_FIRST_MOVE: vec.Vec3 = .{ -1, -1, 0 };
const GL_FIRST_NUDGE: vec.Vec3 = .{ 0, 0, -2e-3 };
const GL_SECOND_XSECTS: f64 = 3;
const GL_SECOND_AT: vec.Vec3 = .{ 1, 1, 2 };
const GL_SECOND_LO: vec.Vec3 = .{ 2, 1, 1 };
const GL_SECOND_HI: vec.Vec3 = .{ 3, 3, 2 };
const GL_SECOND_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const GL_SECOND_NUDGE: vec.Vec3 = .{ -5e-6, 0, 1e-5 };
const GL_HULL = [_]vec.Vec3{ .{ 2, 3, 0 }, .{ 4, 4, 1 }, .{ 2, 3, 1 }, .{ 0, 1, 2 }, .{ 3, 4, 1 }, .{ 2, 2, 4 }, .{ 4, 2, 4 } };
const GL_HULL_MOVE: vec.Vec3 = .{ 0, 0, 0.5 };
const GL_HULL_NUDGE: vec.Vec3 = .{ 2e-5, -2.0000000063948848e-5, 0 };
const GL_HULL_SLIDES = [_]f64{ 0, 3e-6, -1e-6, -3e-6 };
const GL_TURN: f64 = std.math.pi / 4.0;
const GL_SHIFT: vec.Vec3 = .{ 1e5, -2e5, 3e5 };
/// Find gs (the locus_solids session on 6e619eb1, run 178698), as the fuzzer drew it at
/// the tests' zone: the wall with a gap of `GS_WALL_XSECTS` tolerances about `GS_WALL_AT`
/// across `GS_FIRST_LO` to `GS_FIRST_HI`, nudged `GS_FIRST_NUDGE`, less the wall about it
/// across `GS_SECOND_LO` to `GS_SECOND_HI`, turned `GS_TURN` about y through the grid's
/// middle and nudged `GS_SECOND_NUDGE`; then the hull of `GS_HULL`, turned as that wall,
/// scaled by `GS_HULL_SCALE`, moved `GS_HULL_MOVE` and nudged `GS_HULL_NUDGE`, each of
/// `GS_HULL_SHIFTS` more in x and each of `GS_HULL_LIFTS` more in z. The hull's corner
/// lies 1.28e-5 from the second wall's front top edge, which the difference keeps on its
/// own line, and the hull's face from that corner passes 2.02e-5 from the difference's
/// corner at the edge's end; then the corner nearer the edge and farther, and the face
/// nearer the corner and farther.
const GS_WALL_XSECTS: f64 = 3;
const GS_WALL_AT: vec.Vec3 = .{ 2, 3, 3 };
const GS_FIRST_LO: vec.Vec3 = .{ 0, 3, 1 };
const GS_FIRST_HI: vec.Vec3 = .{ 3, 4, 4 };
const GS_FIRST_NUDGE: vec.Vec3 = .{ 0, -1e-5, -2e-5 };
const GS_SECOND_LO: vec.Vec3 = .{ 1, 3, 1 };
const GS_SECOND_HI: vec.Vec3 = .{ 4, 4, 2 };
const GS_TURN: f64 = 0.3;
const GS_SECOND_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -5e-6, 1e-5 };
const GS_HULL = [_]vec.Vec3{ .{ 2, 2, 2 }, .{ 0, 2, 2 }, .{ 0, 3, 3 }, .{ 3, 3, 4 }, .{ 4, 3, 2 }, .{ 0, 0, 3 } };
const GS_HULL_SCALE: vec.Vec3 = .{ 1, 2, 1 };
const GS_HULL_MOVE: vec.Vec3 = .{ 0, -1, 0 };
const GS_HULL_NUDGE: vec.Vec3 = .{ -2e-5, 0, 1e-5 };
const GS_HULL_SHIFTS = [_]f64{ 0, -3e-6, 3e-6, 8e-6 };
const GS_HULL_LIFTS = [_]f64{ 0, -3e-6, 3e-6 };
/// Find gu (the locus_solids session on f3807c3a, run 89532), as the fuzzer drew it at the
/// tests' zone: the hull of `GU_HULL` moved `GU_HULL_MOVE` and nudged `GU_HULL_NUDGE`, with
/// the wall with a gap of `GU_WALL_XSECTS` tolerances about `GU_WALL_AT` across `GU_FIRST_LO`
/// to `GU_FIRST_HI`, moved `GU_FIRST_MOVE` and nudged `GU_FIRST_NUDGE`; then the wall about
/// it across `GU_SECOND_LO` to `GU_SECOND_HI`, turned `GU_TURN` about `GU_AXIS` through the
/// grid's middle, moved `GU_SECOND_MOVE` and nudged `GU_SECOND_NUDGE`, each of
/// `GU_SECOND_LIFTS` more in z (the chain's trim, which keeps neither half, left out). The
/// second wall's bottom crosses an edge of the union 2.24e-5 from its corner, beyond the
/// corner's reach, and 2.08e-5 from the corner's other edge, whose far end's gap is 5e-6,
/// its foot in that edge's end strip; then the bottom lower (the corner on it), higher
/// (the crossing farther from the edge, within reach and the gap) and higher again
/// (beyond both).
const GU_HULL = [_]vec.Vec3{ .{ 0, 2, 2 }, .{ 2, 0, 3 }, .{ 1, 0, 1 }, .{ 0, 1, 3 }, .{ 0, 2, 1 }, .{ 3, 0, 0 }, .{ 1, 2, 2 }, .{ 0, 4, 0 } };
const GU_HULL_MOVE: vec.Vec3 = .{ 0, 1e-5, -1 };
const GU_HULL_NUDGE: vec.Vec3 = .{ -1e-5, 5e-6, 0 };
const GU_WALL_XSECTS: f64 = 2.1;
const GU_WALL_AT: vec.Vec3 = .{ 2, 4, 2 };
const GU_FIRST_LO: vec.Vec3 = .{ 1, 0, 1 };
const GU_FIRST_HI: vec.Vec3 = .{ 4, 2, 4 };
const GU_FIRST_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const GU_FIRST_NUDGE: vec.Vec3 = .{ 0, 5e-6, 0 };
const GU_SECOND_LO: vec.Vec3 = .{ 1, 1, 1 };
const GU_SECOND_HI: vec.Vec3 = .{ 2, 4, 3 };
const GU_TURN: f64 = 1e-9;
const GU_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const GU_SECOND_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const GU_SECOND_NUDGE: vec.Vec3 = .{ -1e-5, 0, 1.999999995026201e-5 };
const GU_SECOND_LIFTS = [_]f64{ 0, -3e-6, 3e-6, 6e-6 };
/// Find ha (the locus session on 35e1aa5e, run 44077), as the fuzzer drew it: the plate
/// over `HA_FIRST_LO` to `HA_FIRST_HI` at the zone `HA_COARSE`, nudged `HA_FIRST_NUDGE`; less
/// the plate over `HA_SECOND_LO` to `HA_SECOND_HI` turned `HA_TURN` about `HA_AXIS` through
/// the grid's middle and nudged `HA_SECOND_NUDGE` (its corner over the first's end, a notch
/// 0.02 deep there); then with the hull of `HA_HULL` turned alike and nudged
/// `HA_HULL_NUDGE`, both at the tests' zone. The hull's face over x = 2 lies 0.0136 rad off
/// the plate's end (within the angular tolerance), hinged on it along the hull's edge from
/// the face's corner on the end to where the edge leaves the plate's front, and crosses
/// the end's plane at that corner: by their turn about the edge the face lies inside the
/// plate (1.06e-5 behind the end at most, its corners either side of it farther than the
/// tolerance, beyond the end), where the classification read it outside. Then the plate
/// alone with the hull turned by each of `HA_TURNS`, nudged by each of `HA_HULL_NUDGES`,
/// the plate at each of `HA_ZONES`.
const HA_COARSE: f64 = 1e-4;
const HA_FIRST_LO: vec.Vec3 = .{ 2, 2, 1 };
const HA_FIRST_HI: vec.Vec3 = .{ 52, 102, 3 };
const HA_FIRST_NUDGE: vec.Vec3 = .{ -1.9999999855049283e-4, -1.9999999855049283e-4, 2.000000014495072e-4 };
const HA_SECOND_LO: vec.Vec3 = .{ -48, 2, 3 };
const HA_SECOND_HI: vec.Vec3 = .{ 2, 52, 4 };
const HA_SECOND_NUDGE: vec.Vec3 = .{ 2.000000007388606e-4, 1.9999999926113943e-4, -2e-2 };
const HA_HULL = [_]vec.Vec3{ .{ 1, 0, 0 }, .{ 0, 1, 2 }, .{ 2, 2, 2 }, .{ 2, 2, 1 }, .{ 2, 1, 4 }, .{ 1, 4, 0 }, .{ 0, 4, 3 } };
const HA_HULL_NUDGE: vec.Vec3 = .{ -1.999999999432119e-4, 2e-4, -2e-4 };
const HA_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const HA_TURN: f64 = TURN_AT_ANGLE;
/// The turns of the family: the find's, it less D27's band, well within the angular
/// tolerance, and the find's the other way (the face in front of the end along the edge).
const HA_TURNS = [_]f64{ TURN_AT_ANGLE, TURN_AT_ANGLE - TURN_BAND, 1e-2, -TURN_AT_ANGLE };
/// The hull's nudges of the family: the find's, its corner 5e-5 behind and in front of
/// the plate's end, on the plate's front edge, and lower.
const HA_HULL_NUDGES = [_]vec.Vec3{ HA_HULL_NUDGE, .{ -1.5e-4, 2e-4, -2e-4 }, .{ -2.5e-4, 2e-4, -2e-4 }, .{ -2e-4, -2e-4, -2e-4 }, .{ -2e-4, 2e-4, 2e-4 } };
/// The plate's zones of the family: its own by its size, and the hull's.
const HA_ZONES = [_]f64{ HA_COARSE, 1e-5 };
/// Find gz (the locus_solids session on 35e1aa5e, run 94749), as the fuzzer drew it, all at
/// the tests' zone: the box over `GZ_FIRST` turned `GZ_FIRST_TURN` about `GZ_FIRST_AXIS`
/// through the grid's middle, moved `GZ_FIRST_MOVE` and nudged `GZ_FIRST_NUDGE`; with the
/// wall with a gap of `GZ_WALL_XSECTS` tolerances about `GZ_WALL_AT` across `GZ_WALL_LO` to
/// `GZ_WALL_HI` turned `GZ_WALL_TURN` about x, moved `GZ_WALL_MOVE` and nudged
/// `GZ_WALL_NUDGE`; less the hull of `GZ_HULL` turned `GZ_HULL_TURN` about x and nudged
/// `GZ_HULL_NUDGE`; then the box over `GZ_BOX` nudged `GZ_BOX_NUDGE` and each of
/// `GZ_BOX_SHIFTS` more in x. The box's side lies 1.5e-5 inside the wall's thin side
/// (6e-5 thick), one plane to the boolean, its front edge kept on its own line; then the
/// side 1.25e-5 and 1.75e-5 inside, and 1e-5 outside the wall's side (`gzChain`).
const GZ_FIRST = [2]vec.Vec3{ .{ 2, 1, 3 }, .{ 3, 4, 4 } };
const GZ_FIRST_TURN: f64 = 1e-6;
const GZ_FIRST_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const GZ_FIRST_MOVE: vec.Vec3 = .{ 0, 0, -1 };
const GZ_FIRST_NUDGE: vec.Vec3 = .{ 2e-3, -1.9999999943156576e-5, 0 };
const GZ_WALL_XSECTS: f64 = 3;
const GZ_WALL_AT: vec.Vec3 = .{ 3, 1, 2 };
const GZ_WALL_LO: vec.Vec3 = .{ 3, 1, 0 };
const GZ_WALL_HI: vec.Vec3 = .{ 4, 2, 3 };
const GZ_WALL_TURN: f64 = 0.3;
const GZ_WALL_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const GZ_WALL_NUDGE: vec.Vec3 = .{ 2.0000000042632993e-5, 0, -2e-5 };
const GZ_HULL = [_]vec.Vec3{ .{ 4, 2, 1 }, .{ 2, 4, 4 }, .{ 3, 4, 3 }, .{ 4, 1, 2 }, .{ 0, 1, 3 }, .{ 0, 3, 1 }, .{ 1, 4, 1 }, .{ 0, 3, 0 } };
const GZ_HULL_TURN: f64 = 0.014142253476507214;
const GZ_HULL_NUDGE: vec.Vec3 = .{ -2e-3, -1.999999994275749e-5, -1.999999994275749e-5 };
const GZ_BOX = [2]vec.Vec3{ .{ 0, 1, 0 }, .{ 3, 4, 4 } };
const GZ_BOX_NUDGE: vec.Vec3 = .{ 5e-6, -2e-5, 2e-3 };
const GZ_BOX_SHIFTS = [_]f64{ 0, -2.5e-6, 2.5e-6, -2.5e-5 };
/// Find hb (the locus session on 35e1aa5e, run 213795), its three boxes as the fuzzer drew
/// them, all at the tests' zone (the chain's hull, joined first, lies clear of them): the
/// box over `HB_FIRST` turned by each of `HB_TURNS` about x, moved `HB_FIRST_MOVE` and
/// nudged `HB_FIRST_NUDGE` and each of `HB_FIRST_SHIFTS` more in y, joined with the box over
/// `HB_SECOND` moved `HB_SECOND_MOVE` and nudged `HB_SECOND_NUDGE`; then the box over
/// `HB_THIRD` moved `HB_THIRD_MOVE` and nudged `HB_THIRD_NUDGE`, its top in the first two's
/// bottoms' plane. The first box's front edge runs over the third's front 4e-5 and the
/// shift behind it, and the union's bottom face has two corners across a mouth that wide,
/// the third box's and where the first's front edge meets the second's side; turned, the
/// first box's corners there take gaps of 5e-10 (`hbOperands`).
const HB_FIRST = [2]vec.Vec3{ .{ 0, 1, 1 }, .{ 4, 2, 4 } };
const HB_FIRST_MOVE: vec.Vec3 = .{ 0, 0, -0.5 };
const HB_FIRST_NUDGE: vec.Vec3 = .{ 2.000000005684342e-5, 2e-5, 0 };
const HB_SECOND = [2]vec.Vec3{ .{ 2, 1, 1 }, .{ 4, 4, 4 } };
const HB_SECOND_MOVE: vec.Vec3 = .{ -1, 0, -0.5 };
const HB_SECOND_NUDGE: vec.Vec3 = .{ 0, -2e-3, 0 };
const HB_THIRD = [2]vec.Vec3{ .{ 2, 1, 0 }, .{ 3, 2, 1 } };
const HB_THIRD_MOVE: vec.Vec3 = .{ 0, 0, -0.5 };
const HB_THIRD_NUDGE: vec.Vec3 = .{ 5e-6, -2.0000000042632566e-5, 0 };
/// The first box's turns: the find's, and none (no gaps).
const HB_TURNS = [_]f64{ 1e-9, 0 };
/// The first box's shifts in y: the find's; the mouth, unturned, past twice the tolerance
/// by a rounding, by D27's band in place to rounding (its middle the band from the
/// tolerance), by more than two bands, by the find's 1e-9, and by ten times that, past two
/// bands moved far.
const HB_FIRST_SHIFTS = [_]f64{ 0, 2e-14, 8e-14, 2e-13, 1e-9, 1e-8 };
/// Find hl (the locus session on 7221c762, run 201093), as the fuzzer drew it: the hull's
/// points, turned `HL_HULL_TURN` about (1, 2, 3); the chain moved whole by `HL_TURN` about z
/// and `HL_SHIFT`, the shift also scaled by each of `HL_SHIFT_SCALES`.
const HL_HULL = [_]vec.Vec3{ .{ 2, 4, 1 }, .{ 2, 4, 2 }, .{ 4, 2, 3 }, .{ 3, 2, 0 }, .{ 4, 2, 0 }, .{ 2, 1, 4 }, .{ 0, 3, 4 }, .{ 1, 1, 2 } };
const HL_HULL_TURN: f64 = 0.014142253477512098;
const HL_TURN: f64 = 1e-9;
const HL_SHIFT: vec.Vec3 = .{ 1e5, -2e5, 3e5 };
const HL_SHIFT_SCALES = [_]f64{ 0.3, 1, 3 };
/// Find hm (the locus session on 871cf560, run 234802), as the fuzzer drew it: the hull's
/// points, turned `HM_HULL_TURN` about z; the section's height, and the notch's tip it lies
/// under, and how far under the tip the family's sections lie.
const HM_HULL = [_]vec.Vec3{ .{ 3, 1, 0 }, .{ 4, 4, 1 }, .{ 1, 0, 0 }, .{ 3, 0, 3 }, .{ 1, 1, 4 }, .{ 3, 3, 3 }, .{ 3, 3, 3 } };
const HM_HULL_TURN: f64 = 0.014142253478516982;
const HM_HEIGHT: f64 = 1.48000035;
const HM_TIP: f64 = 1.4803572962467078;
const HM_BELOW_TIP = [_]f64{ HM_TIP - HM_HEIGHT, 1e-5, 1e-4, 2e-4, 5e-4, 1e-3, 3e-3 };
/// Find hn (the locus session on a6c2690d, run 159730), as the fuzzer drew it: the hull's
/// points (scaled 2 in x), and how far the second box slides along its edge on the line of
/// the first box's side: past the side's end as drawn, nearer, at it, and along it.
const HN_HULL = [_]vec.Vec3{ .{ 0, 3, 3 }, .{ 4, 4, 4 }, .{ 2, 3, 1 }, .{ 0, 4, 3 }, .{ 4, 2, 0 }, .{ 3, 0, 0 }, .{ 4, 4, 0 }, .{ 1, 0, 2 } };
const HN_SLIDES = [_]f64{ 0, -3e-5, -6.6e-5, -1e-4, 3e-5, 1e-4 };
/// Find hr (the locus_solids session on 019b9ad3, run 173177): the first plate's nudges in
/// y about the tolerance at its zone, 2e-4: as drawn, a band each way, and clear.
const HR_NUDGES = [_]f64{ -1.9999999853628197e-4, -2e-4, -1.99999999e-4, -2.00000001e-4, -1.9e-4, -2.1e-4 };
/// Find ht (the locus session on 6b2acd45, run 48754): the plate's nudges in x past the
/// fuzzer's.
const HT_NUDGES = [_]f64{ 0, 5e-6, -5e-6, 1e-5, -1e-5 };
/// Find hu (the locus session on 6b2acd45, run 69219), as the fuzzer drew it: the hull's
/// points, and the plate's turns about z: the fuzzer's (1 − cos at the angular tolerance), a
/// hair either way, and clearly either way.
const HU_HULL = [_]vec.Vec3{ .{ 2, 0, 4 }, .{ 2, 4, 0 }, .{ 2, 4, 0 }, .{ 4, 2, 2 }, .{ 4, 0, 3 }, .{ 4, 2, 1 } };
const HU_TURNS = [_]f64{ 0.014142253476507214, 0.014142253476507214 * (1 - 1e-9), 0.014142253476507214 * (1 + 1e-9), 0.0141, 0.0142 };
/// Find hv (the locus_solids session on 6b2acd45, run 232164), as the fuzzer drew it: the
/// hull's points, and how far under the plane the side's corners lie, in zones.
const HV_HULL = [_]vec.Vec3{ .{ 3, 4, 0 }, .{ 4, 3, 0 }, .{ 3, 2, 1 }, .{ 3, 4, 2 }, .{ 2, 4, 0 }, .{ 0, 3, 4 }, .{ 0, 4, 1 } };
const HV_UNDER = [_]f64{ 0.3, 0.6, 0.9 };
/// Find hw (the locus session on 6b2acd45, run 106847), as the fuzzer drew it: the two
/// hulls' points.
const HW_FIRST = [_]vec.Vec3{ .{ 3, 0, 0 }, .{ 1, 2, 3 }, .{ 2, 0, 0 }, .{ 4, 0, 1 }, .{ 4, 3, 2 }, .{ 1, 0, 3 }, .{ 0, 1, 3 } };
const HW_SECOND = [_]vec.Vec3{ .{ 1, 3, 1 }, .{ 3, 2, 4 }, .{ 3, 4, 1 }, .{ 4, 2, 2 }, .{ 4, 3, 1 }, .{ 2, 0, 1 }, .{ 1, 1, 2 }, .{ 2, 0, 4 } };
/// Find hx (the locus_solids session on 2726b34e, run 49451), as the fuzzer drew it: the
/// hull's points.
const HX_HULL = [_]vec.Vec3{ .{ 4, 0, 4 }, .{ 4, 2, 1 }, .{ 1, 3, 0 }, .{ 4, 2, 2 }, .{ 2, 0, 3 }, .{ 2, 0, 3 }, .{ 3, 0, 2 }, .{ 2, 1, 2 } };
/// Find hz (the locus_solids session on 4756264c, run 181423), as the fuzzer drew it, all
/// at the tests' zone: the hull's points and its turn about y; the move the chain was moved
/// whole by, `HZ_FAR_TURN` about z and shifted `HZ_FAR`; the cutter's shifts in x for the
/// family, its corner 7e-5 from the union's corner unshifted, the union's three edges from
/// there 0.014 rad apart, 4e-5 to 1.2e-3 nearer and farther.
const HZ_HULL = [_]vec.Vec3{ .{ 0, 3, 1 }, .{ 4, 1, 3 }, .{ 1, 4, 3 }, .{ 3, 3, 2 }, .{ 1, 4, 4 }, .{ 3, 0, 4 }, .{ 1, 0, 4 }, .{ 2, 3, 1 } };
const HZ_HULL_TURN = 0.014142253476507214;
const HZ_FAR_TURN = 0.014142253478516982;
const HZ_FAR: vec.Vec3 = .{ 0.5, -1, 2 };
const HZ_CUTTER_SHIFTS = [_]f64{ 4e-5, 0, -1e-4, -5e-4, -1.2e-3 };
/// Find ia (the locus session on 2726b34e, run 125693), as the fuzzer drew it, all at the
/// tests' zone: the first hull's points and the cutter's (a hull turned a quarter about
/// y); the move the chain's result was moved by, `IA_FAR_TURN` about x and shifted
/// `IA_FAR`; the cutter's nudge in x, its corner from the point (0, 2, 3) 1.1e-13 short of
/// the wall's middle plane, 2.5e-5 from both its sides, and for the family nudged a band
/// of the find's coordinates (6e-14) to 1e-12 either way and 1e-9 back: made with the
/// corner short of the middle, refused past it.
const IA_HULL = [_]vec.Vec3{ .{ 1, 2, 1 }, .{ 4, 2, 1 }, .{ 4, 2, 1 }, .{ 1, 0, 2 }, .{ 3, 3, 1 }, .{ 2, 4, 3 }, .{ 1, 3, 0 }, .{ 1, 4, 4 } };
const IA_CUTTER = [_]vec.Vec3{ .{ 3, 4, 2 }, .{ 0, 2, 3 }, .{ 4, 4, 3 }, .{ 1, 0, 4 }, .{ 1, 0, 4 }, .{ 2, 0, 1 }, .{ 4, 0, 1 }, .{ 2, 2, 0 } };
const IA_FAR_TURN = 1e-9;
const IA_FAR: vec.Vec3 = .{ 1e5, -2e5, 3e5 };
/// The wall's nudge: in x 6.3e-14 past the fuzzer's 2.000000005684342e-5, which left two of
/// the chain's features 5.7e-14 past the minimum feature size, D27's band at the largest
/// coordinate (4) and within it at the solids' length (find lg): refused `at_tolerance`.
const IA_WALL_NUDGE: vec.Vec3 = .{ 2.000000012e-5, 2e-5, 0 };
const IA_CUTTER_NUDGE = 1.9999999943156583e-5;
const IA_CUTTER_NUDGES = [_]f64{ IA_CUTTER_NUDGE, IA_CUTTER_NUDGE - 6e-14, IA_CUTTER_NUDGE + 6e-14, IA_CUTTER_NUDGE - 1e-13, IA_CUTTER_NUDGE + 1e-13, IA_CUTTER_NUDGE - 1e-12, IA_CUTTER_NUDGE + 1e-12, IA_CUTTER_NUDGE - 1e-9 };
/// Find ib (the locus_solids session on b2ca647d, run 10266), as the fuzzer drew it, all at
/// the tests' zone: the hull of `IB_HULL` nudged `IB_HULL_NUDGE`, its lowest corner in the
/// middle plane of the plate with a gap of `IB_PLATE_XSECTS` tolerances about `IB_PLATE_AT`
/// across `IB_PLATE_LO` to `IB_PLATE_HI`, nudged `IB_PLATE_NUDGE`, 2e-5 inside the plate's
/// side at y = 3 and 2.5e-5 under its top; for the family the hull shifted each of
/// `IB_HULL_SHIFTS` more in y (the corner from the tolerance to 3e-5 inside the side) and
/// the plate each of `IB_PLATE_LIFTS` more in z (the corner 2e-5 to 3e-5 under the top).
const IB_HULL = [_]vec.Vec3{ .{ 2, 2, 3 }, .{ 1, 4, 3 }, .{ 3, 3, 1 }, .{ 2, 4, 4 } };
const IB_HULL_NUDGE: vec.Vec3 = .{ 5e-6, 2.000000011368684e-5, 2e-3 };
const IB_PLATE_XSECTS: f64 = 2.5;
const IB_PLATE_AT: vec.Vec3 = .{ 4, 3, 1 };
const IB_PLATE_LO: vec.Vec3 = .{ 1, 3, 1 };
const IB_PLATE_HI: vec.Vec3 = .{ 4, 4, 4 };
const IB_PLATE_NUDGE: vec.Vec3 = .{ -1.9999999943156583e-5, 0, 2e-3 };
const IB_HULL_SHIFTS = [_]f64{ 0, -1e-5, -5e-6, 5e-6, 1e-5 };
const IB_PLATE_LIFTS = [_]f64{ 0, -5e-6, 5e-6 };
/// Find id (the locus session on b2ca647d, run 110360), as the fuzzer drew it, all at the
/// tests' zone: the hull of `ID_HULL` turned `ID_HULL_TURN` about z through the grid's
/// middle, scaled `ID_HULL_SCALE`, moved `ID_HULL_MOVE` and nudged `ID_HULL_NUDGE` (its
/// corner (2, 2, 2), the turn's centre, at (3, 1 + 5e-6, 1.998)), and the box over `ID_BOX`
/// turned a quarter about z and nudged `ID_BOX_NUDGE`: its side x = 3 through the hull's
/// corner, its front 2.5e-5 before it. The find moved the step whole by `ID_FAR_TURN`
/// about y and shifted it `ID_FAR`. For the family the hull shifted each of
/// `ID_HULL_SHIFTS` more in y (its corner 2e-5 to 3.5e-5 behind the box's front) and the
/// box each of `ID_BOX_SHIFTS` more in x (the side through the corner, before it and
/// behind it within the zone).
const ID_HULL = [_]vec.Vec3{ .{ 2, 1, 3 }, .{ 0, 0, 0 }, .{ 2, 2, 2 }, .{ 2, 0, 0 }, .{ 2, 0, 0 }, .{ 1, 2, 2 }, .{ 1, 0, 4 }, .{ 2, 1, 3 } };
const ID_HULL_TURN = TURN_AT_ANGLE - TURN_BAND;
const ID_HULL_SCALE: vec.Vec3 = .{ 2, 0.5, 1 };
const ID_HULL_MOVE: vec.Vec3 = .{ -1, 0, 0 };
const ID_HULL_NUDGE: vec.Vec3 = .{ 0, 5e-6, -2e-3 };
const ID_BOX = [2]vec.Vec3{ .{ 1, 1, 0 }, .{ 3, 3, 3 } };
const ID_BOX_NUDGE: vec.Vec3 = .{ 0, -1.9999999957367437e-5, -1.9999999957367437e-5 };
const ID_FAR_TURN = TURN_AT_ANGLE + TURN_BAND;
const ID_FAR = MOVE_SHIFTS[2];
const ID_HULL_SHIFTS = [_]f64{ 0, -5e-6, 5e-6, 1e-5 };
const ID_BOX_SHIFTS = [_]f64{ 0, -5e-6, 5e-6 };
/// Find hc (the locus session on e2f02498, run 763093), as the fuzzer drew it, all at the
/// tests' zone: the hull of `HC_HULL` nudged `HC_HULL_NUDGE`, its y each of
/// `HC_HULL_LIFTS`, joined with the box over `HC_BOX` scaled `HC_BOX_SCALE` and nudged
/// `HC_BOX_NUDGE`, the step moved whole `HC_FAR_TURN` about `HC_FAR_AXIS` and shifted
/// `HC_FAR`. The hull's face rising in y from its edge over the box's top (y = 2) meets the
/// top's plane along a line the hull's lift off that edge, the tolerance and 5.7e-14 in the
/// find: at the edge's reach to rounding all along the gap between the face's marks, 1.03
/// long (`hcOperands`). Then the hull lifted the tolerance exactly, 5.7e-14 less, and 1e-12
/// more, inside the band where the find's move takes it.
const HC_HULL = [_]vec.Vec3{ .{ 4, 3, 1 }, .{ 2, 3, 2 }, .{ 4, 2, 1 }, .{ 4, 3, 4 }, .{ 2, 3, 2 }, .{ 0, 2, 2 } };
const HC_HULL_NUDGE: vec.Vec3 = .{ -1e-5, 0, 2.000000011368684e-5 };
const HC_HULL_LIFTS = [_]f64{ 2.000000011368684e-5, 2e-5, 1.999999994315658e-5, 2.000000100000000e-5 };
const HC_BOX = [2]vec.Vec3{ .{ 3, 3, 0 }, .{ 4, 4, 4 } };
const HC_BOX_SCALE: vec.Vec3 = .{ 1, 0.5, 1 };
const HC_BOX_NUDGE: vec.Vec3 = .{ -2e-5, 0, -1.9999999943156583e-5 };
const HC_FAR_TURN: f64 = 1e-9;
const HC_FAR_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const HC_FAR: vec.Vec3 = .{ 1000, -2000, 500 };
/// Find hd (the locus_solids session on e2f02498, run 266899), as the fuzzer drew it, all
/// at the tests' zone: the plate with a gap of `HD_PLATE_XSECTS` tolerances about
/// `HD_PLATE_AT` across `HD_PLATE_LO` to `HD_PLATE_HI`, nudged `HD_PLATE_NUDGE`, joined
/// with the flat tetrahedron with a gap of each of `HD_TETRA_XSECTS` tolerances about
/// `HD_TETRA_AT`, turned `HD_TURN` about `HD_AXIS` through the grid's middle, moved
/// `HD_TETRA_MOVE` and nudged by each of `HD_TETRA_NUDGES` (the find's first). The union's
/// section at `oracle.SLICE_AT` of its height crosses the tetrahedron alone: a strip
/// 1.02e-5 to 1.04e-5 across and 1.4 long whose ends are cut 1.3e-4 rad off its sides
/// (`hdOperands`).
const HD_PLATE_AT: vec.Vec3 = .{ 3, 4, 1 };
const HD_PLATE_LO: vec.Vec3 = .{ 0, 2, 1 };
const HD_PLATE_HI: vec.Vec3 = .{ 3, 3, 3 };
const HD_PLATE_XSECTS: f64 = 3;
const HD_PLATE_NUDGE: vec.Vec3 = .{ 2e-5, 2e-5, 2e-5 };
const HD_TETRA_AT: vec.Vec3 = .{ 0, 2, 2 };
const HD_TETRA_LO: vec.Vec3 = .{ 1, 2, 2 };
const HD_TETRA_HI: vec.Vec3 = .{ 3, 4, 3 };
const HD_TETRA_XSECTS = [_]f64{ 2.1, 2.5, 3 };
const HD_TURN: f64 = 0.7853981633974483;
const HD_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const HD_TETRA_MOVE: vec.Vec3 = .{ 0, 0, -1 };
const HD_TETRA_NUDGES = [_]vec.Vec3{ .{ -1.999999997235156e-5, 2e-5, 0 }, .{ -2e-5, 2e-5, 0 }, .{ 0, 2e-5, 0 }, .{ -2e-5, 0, 0 }, .{ 2e-5, -2e-5, 0 } };
/// Find he (the locus session on 422ead98, run 140181), as the fuzzer drew it: the plate over
/// `HE_PLATE` at zone `HE_PLATE_ZONE`, moved `HE_PLATE_MOVE` and nudged `HE_PLATE_NUDGE`;
/// joined with the box over `HE_BOX`, moved `HE_BOX_MOVE` and nudged `HE_BOX_NUDGE`; less
/// the hull of `HE_HULL`, moved `HE_HULL_MOVE` and nudged `HE_HULL_NUDGE` (both at each of
/// `HE_ZONES`, the find's first); then the wall with a gap of `HE_WALL_XSECTS` tolerances
/// about the origin across `HE_WALL_LO` to `HE_WALL_HI` at the plate's zone, turned
/// `HE_WALL_TURN` about x through the grid's middle and nudged `HE_WALL_NUDGE` and each of
/// `HE_WALL_SHIFTS` more. The hull's corner at (-2e-4, 1.00005, 3) lies on the wall's side
/// (y = 1.00005), and where the side crosses the corner's edges near it one merged vertex
/// stands for the crossings 3.2e-4 and 3.0e-4 along two of them (`heChain`).
const HE_PLATE = [2]vec.Vec3{ .{ -48, -48, 3 }, .{ 52, 2, 4 } };
const HE_PLATE_ZONE: f64 = 1e-4;
const HE_PLATE_MOVE: vec.Vec3 = .{ 0, 0, 2e-5 };
const HE_PLATE_NUDGE: vec.Vec3 = .{ 1e-4, -2.0000000073896445e-4, -1e-4 };
const HE_BOX = [2]vec.Vec3{ .{ 3, 1, 3 }, .{ 4, 3, 4 } };
const HE_BOX_MOVE: vec.Vec3 = .{ 0, 0.5, 1 };
const HE_BOX_NUDGE: vec.Vec3 = .{ -1.9999999992894574e-4, 0, 0 };
const HE_HULL = [_]vec.Vec3{ .{ 3, 4, 0 }, .{ 4, 3, 2 }, .{ 0, 1, 2 }, .{ 3, 3, 4 }, .{ 3, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 2, 1 } };
const HE_HULL_MOVE: vec.Vec3 = .{ 0, 0, 1 };
const HE_HULL_NUDGE: vec.Vec3 = .{ -1.9999999992894574e-4, 5e-5, 0 };
const HE_ZONES = [_]f64{ 1e-5, 1e-4 };
const HE_WALL_XSECTS: f64 = 3;
const HE_WALL_LO: vec.Vec3 = .{ 1, 3, 0 };
const HE_WALL_HI: vec.Vec3 = .{ 4, 4, 4 };
const HE_WALL_TURN: f64 = std.math.pi;
const HE_WALL_NUDGE: vec.Vec3 = .{ -1e-4, 5e-5, 1e-4 };
const HE_WALL_SHIFTS = [_]vec.Vec3{ .{ 0, 0, 0 }, .{ 0, 2e-6, 0 }, .{ 0, -2e-6, 0 }, .{ 2e-5, 0, 0 }, .{ -2e-5, 0, 0 }, .{ 0, 0, 2e-5 } };
/// Find hg (the locus_solids session on 86fb10ff, run 116194), as the fuzzer drew it, all at
/// the tests' zone: the box over `HG_BOX` nudged `HG_BOX_NUDGE`; joined with the wall with a
/// gap of `HG_GAP_XSECTS` tolerances about `HG_WALL_AT` across `HG_WALL_LO` to `HG_WALL_HI`,
/// turned `HG_WALL_TURN` about y through the grid's middle, moved `HG_WALL_MOVE` and nudged
/// `HG_WALL_NUDGE`; less the hull of `HG_HULL` nudged `HG_HULL_NUDGE` and each of
/// `HG_HULL_SHIFTS` more; then the plate with a gap of `HG_GAP_XSECTS` tolerances about
/// `HG_PLATE_AT` across `HG_PLATE_LO` to `HG_PLATE_HI`, turned a half turn about z, moved
/// `HG_PLATE_MOVE` (the generator's extreme, the least subnormal: the nudge rounds it away)
/// and nudged `HG_PLATE_NUDGE` and each of `HG_PLATE_SHIFTS` more. The plate's side lies
/// 1.5e-5 beside the box's side (x = 1.00001), across the box's front edge, which keeps its
/// source's line (y = 2e-5) while the hull's corner at its lower end lies 1.5e-5 off it
/// (y = 5e-6): the side's boundary there is the line or the chord of its vertices
/// (`hgChain`). The plate's shifts put its side 1.5e-5 (the find's), 1e-5, 5e-6 and 1.8e-5
/// beside the box's and 1e-5 past it; the hull's put the corner 1.5e-5 and 1e-5 off the line.
const HG_BOX = [2]vec.Vec3{ .{ 1, 0, 2 }, .{ 2, 3, 4 } };
const HG_BOX_NUDGE: vec.Vec3 = .{ 1e-5, 2e-5, -1.9999999943156583e-5 };
const HG_GAP_XSECTS: f64 = 2.1;
const HG_WALL_AT: vec.Vec3 = .{ 1, 1, 1 };
const HG_WALL_LO: vec.Vec3 = .{ 3, 0, 0 };
const HG_WALL_HI: vec.Vec3 = .{ 4, 4, 2 };
const HG_WALL_TURN: f64 = 1e-6;
const HG_WALL_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const HG_WALL_NUDGE: vec.Vec3 = .{ 0, 2.000000005684342e-5, -2.000000005684342e-5 };
const HG_HULL = [_]vec.Vec3{ .{ 0, 0, 2 }, .{ 3, 1, 1 }, .{ 2, 0, 0 }, .{ 1, 0, 3 }, .{ 4, 4, 4 }, .{ 0, 4, 0 }, .{ 4, 3, 4 }, .{ 2, 3, 1 } };
const HG_HULL_NUDGE: vec.Vec3 = .{ 2e-5, 5e-6, -2e-3 };
const HG_HULL_SHIFTS = [_]vec.Vec3{ .{ 0, 0, 0 }, .{ 0, 5e-6, 0 } };
const HG_PLATE_AT: vec.Vec3 = .{ 1, 4, 3 };
const HG_PLATE_LO: vec.Vec3 = .{ 1, 2, 0 };
const HG_PLATE_HI: vec.Vec3 = .{ 3, 4, 4 };
const HG_PLATE_MOVE: vec.Vec3 = .{ 0, 0, std.math.floatTrueMin(f64) };
const HG_PLATE_NUDGE: vec.Vec3 = .{ -5e-6, -1.999999995736714e-5, 2.0000000042632864e-5 };
const HG_PLATE_SHIFTS = [_]vec.Vec3{ .{ 0, 0, 0 }, .{ 5e-6, 0, 0 }, .{ 1e-5, 0, 0 }, .{ -3e-6, 0, 0 }, .{ 2.5e-5, 0, 0 } };
/// Find fu (the locus_solids session on 634fd16f, session 3, run 148895), as the fuzzer drew
/// it, all at the tests' zone: the plate with a gap of `FU_PLATE_XSECTS` tolerances about
/// `FU_FIRST_AT` across `FU_FIRST_LO` to `FU_FIRST_HI`, moved `FU_FIRST_MOVE` and nudged
/// `FU_FIRST_NUDGE`, joined with the plate with such a gap about `FU_SECOND_AT` across
/// `FU_SECOND_LO` to `FU_SECOND_HI`, moved `FU_SECOND_MOVE` and nudged `FU_SECOND_NUDGE` and
/// each of `FU_SECOND_SHIFTS` in x; that union and the box over `FU_BOX` scaled
/// `FU_BOX_SCALE` and nudged `FU_BOX_NUDGE` and each of `FU_BOX_SHIFTS` in x. The second
/// plate's end and the box's side at x = 4 and the tolerance, one plane to 1.6e-13 in the
/// find, facing apart; the first plate's end at x = 4 faces the box's side, the tolerance and
/// 8.5e-14 from it and the tolerance less 7.1e-14 from the second plate's end's plane (a band
/// of 5.7e-14 at the model's size); then the second's end nearer and the box's side
/// farther: 1e-8 past the tolerance, the two planes still tied (`canonical.largestBand`),
/// and past the planes' tie.
const FU_PLATE_XSECTS: f64 = 3;
const FU_FIRST_AT: vec.Vec3 = .{ 3, 1, 2 };
const FU_FIRST_LO: vec.Vec3 = .{ 1, 2, 3 };
const FU_FIRST_HI: vec.Vec3 = .{ 4, 3, 4 };
const FU_FIRST_MOVE: vec.Vec3 = .{ 0, 0, 1 };
const FU_FIRST_NUDGE: vec.Vec3 = .{ 0, 1.9999999943156583e-5, 0 };
const FU_SECOND_AT: vec.Vec3 = .{ 4, 2, 4 };
const FU_SECOND_LO: vec.Vec3 = .{ 1, 2, 3 };
const FU_SECOND_HI: vec.Vec3 = .{ 4, 4, 4 };
const FU_SECOND_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const FU_SECOND_NUDGE: vec.Vec3 = .{ 0, 0, -2e-3 };
const FU_SECOND_SHIFTS = [_]f64{ 1.9999999928945728e-5, 1.9999999886313166e-5, 1.9e-5 };
const FU_BOX = [2]vec.Vec3{ .{ 2, 1, 2 }, .{ 3, 2, 4 } };
const FU_BOX_SCALE: vec.Vec3 = .{ 2, 2, 1 };
const FU_BOX_NUDGE: vec.Vec3 = .{ 0, 1e-5, -1e-5 };
const FU_BOX_SHIFTS = [_]f64{ 2.000000008526513e-5, 2.0000000113686838e-5, 2.001e-5, 2.5e-5, 3e-5 };
/// Find fw (the locus_solids session on e40838c9, session 3, run 302556), as the fuzzer
/// drew it, all at the tests' zone: the box over `FW_FIRST` scaled `FW_FIRST_SCALE`, moved
/// `FW_FIRST_MOVE` and nudged `FW_FIRST_NUDGE`; joined with the hull of `FW_HULL` moved
/// `FW_HULL_MOVE` and nudged `FW_HULL_NUDGE`, then with the box over `FW_SECOND` nudged
/// `FW_SECOND_NUDGE`; less the box over `FW_CUT` nudged `FW_CUT_NUDGE` and each of
/// `FW_CUT_SHIFTS` more in y. The hull's front (y = 2e-5) and the second box's (y = 1e-5)
/// put two merged vertices at y = 1.5e-5 on the cutter's bottom edge, its line at y = -5e-6:
/// the result's edge between them on that line, the tolerance less 2.8e-14 off the chord
/// its ends span in the find; then a band either way, 1e-6 within and past. The find's
/// chain was moved whole turned `FW_MOVE_TURN` about z, shifted `FW_MOVE_SHIFT`.
const FW_FIRST = [2]vec.Vec3{ .{ 2, 3, 0 }, .{ 4, 4, 1 } };
const FW_FIRST_SCALE: vec.Vec3 = .{ 0.5, 1, 1 };
const FW_FIRST_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const FW_FIRST_NUDGE: vec.Vec3 = .{ 1.9999999928945728e-5, 0, -2e-5 };
const FW_HULL = [_]vec.Vec3{ .{ 1, 0, 0 }, .{ 4, 1, 2 }, .{ 4, 0, 4 }, .{ 1, 4, 1 }, .{ 1, 0, 1 }, .{ 0, 2, 3 }, .{ 0, 3, 0 }, .{ 2, 2, 1 } };
const FW_HULL_MOVE: vec.Vec3 = .{ -0.5, 0, 0 };
const FW_HULL_NUDGE: vec.Vec3 = .{ 0, 1.9999999943156583e-5, -2e-3 };
const FW_SECOND = [2]vec.Vec3{ .{ 0, 0, 1 }, .{ 3, 4, 2 } };
const FW_SECOND_NUDGE: vec.Vec3 = .{ -2e-3, 1e-5, -2e-5 };
const FW_CUT = [2]vec.Vec3{ .{ 0, 0, 1 }, .{ 2, 4, 2 } };
const FW_CUT_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -5e-6, -2.000000005684342e-5 };
const FW_CUT_SHIFTS = [_]f64{ 0, 2.842170943040401e-14, -2.842170943040401e-14, 1e-6, -1e-6 };
const FW_MOVE_TURN: f64 = TURN_AT_ANGLE + TURN_BAND;
const FW_MOVE_SHIFT: vec.Vec3 = .{ 1000, -2000, 500 };
/// Find fq (the locus session on cf0456b6, session 1, run 38428), as the fuzzer drew it,
/// at the tests' zone: the box over `FQ_FIRST` turned π about z and nudged
/// `FQ_FIRST_NUDGE`, joined with the box over `FQ_SECOND` moved `FQ_SECOND_MOVE` and
/// nudged each of `FQ_SECOND_SHIFTS` in y. Their sides in one plane
/// (the tolerance less a band apart), their corners there the zone less a band apart in
/// the find: the welder's radius to rounding; then less four bands (welded), the zone
/// exactly, a band past it, 1.5e-5 and 2.5e-5.
const FQ_FIRST = [2]vec.Vec3{ .{ 1, 2, 3 }, .{ 2, 4, 4 } };
const FQ_FIRST_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, 1e-5, 0 };
const FQ_SECOND = [2]vec.Vec3{ .{ 2, 2, 1 }, .{ 3, 4, 3 } };
const FQ_SECOND_MOVE: vec.Vec3 = .{ -1, 0, 1 };
const FQ_SECOND_SHIFTS = [_]f64{ 1.9999999943156583e-5, 1.9999999772626332e-5, 2e-5, 2.0000000056843418e-5, 1.5e-5, 2.5e-5 };
/// Find fn (the locus_solids session on cf0456b6, session 3, run 60109), as the fuzzer drew
/// it, all at the tests' zone: the hull of `FN_HULL` nudged `FN_HULL_NUDGE`, joined with
/// the plate with a gap of `FN_PLATE_XSECTS` tolerances about `FN_PLATE_AT` across
/// `FN_PLATE_LO` to `FN_PLATE_HI` turned π about x, moved `FN_PLATE_MOVE` and nudged
/// `FN_PLATE_NUDGE`; less the wall with a gap of `FN_WALL_XSECTS` tolerances about
/// `FN_WALL_AT` across `FN_WALL_LO` to `FN_WALL_HI` nudged `FN_WALL_NUDGE`; joined with the
/// box over `FN_BOX` turned π about z and nudged `FN_BOX_NUDGE` and each of
/// `FN_BOX_SHIFTS` in y: its side 1e-5 beyond the wall's, one coplanar group, and the box's
/// plane the tolerance less D27's band from a corner of the group at y = 3 in the find
/// (the wall's plane holding it 1e-5 off); then less two and four bands, the tolerance to
/// a rounding, a band past it, well within and beyond. `FN_MOVE_TURN` is the find's turn of the chain moved whole,
/// about z, shifted `FN_MOVE_SHIFT`.
const FN_HULL = [_]vec.Vec3{ .{ 2, 0, 1 }, .{ 4, 2, 2 }, .{ 1, 0, 2 }, .{ 0, 2, 4 }, .{ 4, 4, 4 }, .{ 2, 2, 0 } };
const FN_HULL_NUDGE: vec.Vec3 = .{ -1.9999999943156583e-5, -2e-3, -2e-5 };
const FN_PLATE_XSECTS: f64 = 2.1;
const FN_PLATE_AT: vec.Vec3 = .{ 3, 0, 1 };
const FN_PLATE_LO: vec.Vec3 = .{ 3, 2, 2 };
const FN_PLATE_HI: vec.Vec3 = .{ 4, 4, 3 };
const FN_PLATE_MOVE: vec.Vec3 = .{ -1, 1, 0 };
const FN_PLATE_NUDGE: vec.Vec3 = .{ 0, 0, -2e-3 };
const FN_WALL_XSECTS: f64 = 3;
const FN_WALL_AT: vec.Vec3 = .{ 3, 2, 2 };
const FN_WALL_LO: vec.Vec3 = .{ 3, 1, 0 };
const FN_WALL_HI: vec.Vec3 = .{ 4, 3, 4 };
const FN_WALL_NUDGE: vec.Vec3 = .{ 5e-6, 1e-5, -2e-5 };
const FN_BOX = [2]vec.Vec3{ .{ 1, 1, 3 }, .{ 2, 3, 4 } };
const FN_BOX_NUDGE: vec.Vec3 = .{ 0, 0, -2.000000005684342e-5 };
const FN_BOX_SHIFTS = [_]f64{ 1.9999999943156583e-5, 1.9999999886313166e-5, 1.9999999772626332e-5, 2e-5, 2.0000000056843418e-5, 1.5e-5, 2.5e-5 };
const FN_MOVE_TURN: f64 = TURN_AT_ANGLE - TURN_BAND;
const FN_MOVE_SHIFT: vec.Vec3 = .{ 1000, -2000, 500 };
/// Find fl (the locus_solids session on cf0456b6, session 1, run 27462), as the fuzzer drew
/// it: the plate over `FL_FIRST` nudged `FL_FIRST_NUDGE`, joined with the plate over
/// `FL_SECOND` moved `FL_SECOND_MOVE` and nudged `FL_SECOND_NUDGE` (each of
/// `FL_SECOND_SHIFTS` more in y and `FL_SECOND_LIFTS` more in z), both at a zone of
/// `FL_PLATE_ZONE`; then with the hull of `FL_HULL` turned `FL_HULL_TURN` about z and nudged
/// `FL_HULL_NUDGE` at the tests' zone; then cut to the plate over `FL_CUTTER` turned each of
/// `FL_CUTTER_TURNS` about x, moved `FL_CUTTER_MOVE` and nudged `FL_CUTTER_NUDGE`, at the
/// plates' zone; all turns through the grid's middle. The plates' tops 1e-4 apart in the
/// find, their kept areas the same but for the nudges: one plane for both, which moves
/// their fragments by 5.0000032e-5 on the first's and 4.9999969e-5 on the second's. The
/// cutter's bottom meets the union's top at the angular tolerance less D27's band (the
/// find's turn) and at 1e-2, so the plane the top takes moves that edge by the planes'
/// distance over the angle. `FL_MOVE_TURN` is the find's turn of the chain moved whole,
/// about y, shifted `FL_MOVE_SHIFT`.
const FL_FIRST = [2]vec.Vec3{ .{ 52, -98, 3 }, .{ 102, 102, 4 } };
const FL_FIRST_NUDGE: vec.Vec3 = .{ 1e-4, 5e-5, 1e-4 };
const FL_SECOND = [2]vec.Vec3{ .{ -98, 52, 3 }, .{ 102, 102, 4 } };
const FL_SECOND_MOVE: vec.Vec3 = .{ -1, 0, 0 };
const FL_SECOND_NUDGE: vec.Vec3 = .{ 0, -5e-5, 2.000000014495072e-4 };
const FL_SECOND_SHIFTS = [_]f64{ 0, 2.5e-5, 5e-5 };
const FL_SECOND_LIFTS = [_]f64{ 0, -5e-5, 5e-5 };
const FL_PLATE_ZONE: f64 = 1e-4;
const FL_HULL = [_]vec.Vec3{ .{ 4, 4, 3 }, .{ 3, 0, 1 }, .{ 0, 3, 4 }, .{ 1, 1, 4 }, .{ 1, 0, 2 }, .{ 0, 4, 4 }, .{ 0, 0, 1 }, .{ 4, 3, 2 } };
const FL_HULL_TURN: f64 = TURN_AT_ANGLE - TURN_BAND;
const FL_HULL_NUDGE: vec.Vec3 = .{ -2e-2, -5e-5, 2e-4 };
const FL_CUTTER = [2]vec.Vec3{ .{ -98, 2, 3 }, .{ 2, 102, 4 } };
const FL_CUTTER_TURNS = [_]f64{ TURN_AT_ANGLE - TURN_BAND, 1e-2 };
const FL_CUTTER_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const FL_CUTTER_NUDGE: vec.Vec3 = .{ 0, 2e-4, 1e-4 };
const FL_MOVE_TURN: f64 = TURN_AT_ANGLE + TURN_BAND;
const FL_MOVE_SHIFT: vec.Vec3 = .{ 1e5, -2e5, 3e5 };
/// Find fk (the locus_solids session on c3df3d81, session 1, run 49136), as the fuzzer
/// drew it: the hull of `FK_HULL` nudged `FK_HULL_NUDGE` joined with the hull of
/// `FK_OTHER_HULL` moved `FK_OTHER_MOVE` and nudged `FK_OTHER_NUDGE`, then the box over
/// `FK_BOX` turned π about x through the grid's middle and nudged `FK_BOX_NUDGE`, each of
/// `FK_BOX_SHIFTS` more in x and each of `FK_BOX_LIFTS` more in z, all at the tests'
/// zone: its side in the plane of the first hull's edge in the find, then beyond it and
/// short of it; its bottom 6e-5 under the point where that edge pierces the second hull's
/// bottom in the find, then nearer, farther, and far enough for the sliver between them to
/// be past the tolerance.
const FK_HULL = [_]vec.Vec3{ .{ 0, 4, 3 }, .{ 2, 0, 2 }, .{ 2, 3, 0 }, .{ 1, 2, 3 } };
const FK_HULL_NUDGE: vec.Vec3 = .{ 5e-6, -5e-6, 2e-5 };
const FK_OTHER_HULL = [_]vec.Vec3{ .{ 3, 1, 3 }, .{ 0, 0, 1 }, .{ 2, 4, 0 }, .{ 4, 4, 1 }, .{ 4, 0, 3 } };
const FK_OTHER_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const FK_OTHER_NUDGE: vec.Vec3 = .{ -2e-5, 0, 1.9999999943156583e-5 };
const FK_BOX = [2]vec.Vec3{ .{ 1, 2, 1 }, .{ 2, 4, 3 } };
const FK_BOX_NUDGE: vec.Vec3 = .{ 5e-6, -5e-6, 2e-5 };
const FK_BOX_SHIFTS = [_]f64{ 0, 1e-5, -1e-5, 2e-5 };
const FK_BOX_LIFTS = [_]f64{ 0, 3e-5, -1e-5, -1e-4 };
/// Find fm (the locus session on cf0456b6, session 2, run 11010), as the fuzzer drew it,
/// all at the tests' zone: the hull of `FM_HULL` turned π about z, moved `FM_HULL_MOVE` and
/// nudged by one of `FM_HULL_NUDGES`; joined with the box over `FM_BOX` scaled
/// `FM_BOX_SCALE`, moved `FM_BOX_MOVE` and nudged `FM_BOX_NUDGE`, its bottom then one of
/// `FM_PIECES` lower; less the box over `FM_CUT` moved `FM_CUT_MOVE` and nudged
/// `FM_CUT_NUDGE`. The cut's edge along z at its corner by the first box's ends at a merged
/// vertex with the hull's corner, so the segment between its ends leans off its line; the
/// first box's corner 2.55e-5 from that edge is on it by the merged end's gap, its foot one
/// of `FM_PIECES` (each about the intersection tolerance) under the cut's top corner along
/// the line.
const FM_HULL = [_]vec.Vec3{ .{ 3, 2, 0 }, .{ 0, 0, 4 }, .{ 0, 0, 2 }, .{ 3, 2, 2 }, .{ 1, 1, 4 }, .{ 3, 1, 1 }, .{ 1, 1, 2 }, .{ 2, 0, 0 } };
const FM_HULL_MOVE: vec.Vec3 = .{ -1, 0, -1 };
const FM_HULL_NUDGES = [_]vec.Vec3{ .{ 0, 1e-5, 0 }, .{ 0, 5e-6, 0 } };
const FM_BOX = [2]vec.Vec3{ .{ 2, 3, 2 }, .{ 4, 4, 4 } };
const FM_BOX_SCALE: vec.Vec3 = .{ 0.5, 0.5, 1 };
const FM_BOX_MOVE: vec.Vec3 = .{ -1, 0, 0 };
const FM_BOX_NUDGE: vec.Vec3 = .{ 0, -5e-6, 0 };
const FM_CUT = [2]vec.Vec3{ .{ 0, 2, 0 }, .{ 1, 3, 3 } };
const FM_CUT_MOVE: vec.Vec3 = .{ 0, 0, -1 };
const FM_CUT_NUDGE: vec.Vec3 = .{ 5e-6, 2e-5, 0 };
/// The pieces of the cut's edge from its top corner to the first box's corner's foot: the
/// find's (the intersection tolerance less 1.1e-13, two bands at the largest coordinate; the
/// fuzzer's 5.7e-14, one, lies within the band at the solids' length, find lg), then about it by more and less than
/// the 4e-11 the segment between the edge's ends measured it longer.
const FM_PIECES = [_]f64{ 1.999999988631316e-5, 2e-5, 2e-5 - 1e-11, 2e-5 - 3e-11, 2e-5 - 1e-10, 2e-5 + 1e-11, 2e-5 + 1e-10 };
/// Find fj (the locus session on 3b5e72da, session 1, run 238596), as the fuzzer drew it,
/// all at the tests' zone: the box over `FJ_BOX` turned `FJ_BOX_TURN` about z, moved
/// `FJ_BOX_MOVE` and nudged `FJ_BOX_NUDGE`, each of `FJ_BOX_SHIFTS` more in x; joined with
/// the wall with a gap of `FJ_WALL_XSECTS` tolerances about `FJ_WALL_AT` across `FJ_WALL_LO`
/// to `FJ_WALL_HI`, nudged `FJ_WALL_NUDGE` and each of `FJ_WALL_LIFTS` more in z. The box's
/// side 1.8e-5 beyond the wall's (one plane to the overlap rules), its bottom edge over the
/// wall's top corner the zone to 2.84e-14 in the find, the corner 4e-6 inside the edge's
/// span; then the zone to a rounding, a little within and beyond it, and well within and
/// beyond; the box shifted so the corner is 6e-6 past the edge's end instead.
const FJ_BOX = [2]vec.Vec3{ .{ 0, 1, 2 }, .{ 1, 2, 4 } };
const FJ_BOX_TURN: f64 = 0.000001;
const FJ_BOX_MOVE: vec.Vec3 = .{ 1, 1, 0 };
const FJ_BOX_NUDGE: vec.Vec3 = .{ 0, 0, -1e-5 };
const FJ_BOX_SHIFTS = [_]f64{ 0, 1e-5 };
const FJ_WALL_AT: vec.Vec3 = .{ 1, 4, 1 };
const FJ_WALL_LO: vec.Vec3 = .{ 1, 0, 0 };
const FJ_WALL_HI: vec.Vec3 = .{ 4, 2, 2 };
const FJ_WALL_XSECTS: f64 = 2.5;
const FJ_WALL_NUDGE: vec.Vec3 = .{ -2e-5, -1.9999999971578292e-5, -1.9999999971578292e-5 };
const FJ_WALL_LIFTS = [_]f64{ 0, -2.8421709e-14, 1e-12, -1e-12, 5e-6, -5e-6 };
/// Find ej (the locus session on 5e73cbcd): a sketch chain's result with a corner 3.95e-10
/// past the zone from another edge's line, decided apart in place, read at the zone to
/// rounding moved whole (a turn of π/4, then a shift far out). The tests' sheet: a unit square
/// and a half-height one beside it, `EJ_PAST_ZONE` past the zone from it (the find's, and
/// farther), moved by `EJ_TURNS` about z, mirrored in x and y or not, then by each of
/// `EJ_SHIFTS`.
const EJ_PAST_ZONE = [_]f64{ 3.95e-10, 1e-9, 1e-8 };
const EJ_TURNS = [_]f64{ 0, std.math.pi / 2.0, std.math.pi, std.math.pi / 4.0 };
const EJ_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ 3e5, -3e5, 0 }, .{ 2e6, -3e6, 0 } };
/// Find ig (the locus session on b2ca647d, run 223991): three rings (`IG_RINGS`, each point
/// with the bulge of the arc to the next, none for a line, and whether it runs counter-
/// clockwise, as the chain fuzzer draws them) grown `IG_BEVEL` with bevels (the miter limit a
/// denormal) and `IG_ROUND` round, which leaves a round join's arc of radius 0.5 about
/// (4.00002, 2) crossing a line 4e-5 inside its circle at (4.49998, 1.99368). Turned by
/// `TURN_AT_ANGLE` (`1 − cos θ` the angular tolerance, 1e-4) the circle's seam lies on the
/// arc 5e-5 in, the zone from the line exactly. The family: turns about it (none, the seam
/// within the zone, at it less and more D27's band, past it, and far off), mirrored in x and
/// y or not, then shifted by `IG_SHIFTS` (none, the find's, and 1e3 out, where the bevel's
/// ends at the zone are refused at its band); areas within `IG_AREA_CLOSE` of the mirror's
/// in place: the welding's slack, as the test's mirrors differ by 2.3e-7. Points within the
/// zone are welded as a set (the audit of 2026-12-07, W2/W5), which moves the bevel's
/// cluster at the rings' crossing by under the zone, and turned 0.0135 the area differs
/// from in place by 6.7e-8 (Leo 2026-12-07; 1e-9 before).
const IgPoint = struct { p: Vec2, bulge: ?f64 = null, ccw: bool = false };
const IG_RINGS = [_][]const IgPoint{
    &.{ .{ .p = .{ 2, 3 }, .bulge = 1 }, .{ .p = .{ 3, 0 }, .bulge = -1 }, .{ .p = .{ 6, 3 }, .bulge = 0.5 }, .{ .p = .{ 2, 5 } }, .{ .p = .{ 5, 3 } } },
    &.{ .{ .p = .{ 2, 3 } }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 4, 2 } }, .{ .p = .{ 4, 5 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 4, 1 } }, .{ .p = .{ 3, 1 } } },
    &.{ .{ .p = .{ 0, 1 } }, .{ .p = .{ 5, 0 } }, .{ .p = .{ 5, 5 } }, .{ .p = .{ 5, 2 } }, .{ .p = .{ 5, 5 }, .bulge = -0.5 }, .{ .p = .{ 4, 0 } }, .{ .p = .{ 3, 4 }, .bulge = -0.5, .ccw = true } },
};
const IG_BEVEL: f64 = 2e-5;
const IG_ROUND: f64 = 0.5;
const IG_ROUND_LIMIT: f64 = 2;
const IG_TURNS = [_]f64{ 0, 0.0135, TURN_AT_ANGLE - TURN_BAND, TURN_AT_ANGLE, TURN_AT_ANGLE + TURN_BAND, 0.0142, 0.3 };
const IG_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ 0.5, -1, 0 }, .{ 1e3, -2e3, 0 } };
const IG_AREA_CLOSE: f64 = 3e-7;
/// Find ih (the locus_solids session, nightly run 48244459471): box − wall − box ∪ wall, as
/// the solids fuzzer drew them (`IH_BOXES`, `IH_WALLS`: each placed with no turn, moved and
/// nudged). The cut's upright edge ends at a corner with no gap, its other end merged with
/// a gap of 5e-6, and the last wall's edge crosses the corner's other edge 3e-5 from the
/// corner, 3.16e-5 from it with its foot on the upright edge at the corner exactly. The
/// family shifts the last wall by `IH_WALL_SHIFTS`: in x, the crossing nearer the corner and
/// farther; in z, its foot on the upright edge before the corner and past it.
const IhBox = struct { lo: vec.Vec3, hi: vec.Vec3, move: vec.Vec3, nudge: vec.Vec3 };
// Nudged two bands at the largest coordinate past the tolerance or within it: the fuzzer's
// one lies within the band at the solids' length (find lg).
const IH_BOXES = [2]IhBox{
    .{ .lo = .{ 1, 1, 0 }, .hi = .{ 3, 4, 3 }, .move = vec.ZERO3, .nudge = .{ -2.000000011368684e-5, -2.000000011368684e-5, -2e-5 } },
    .{ .lo = .{ 0, 1, 1 }, .hi = .{ 4, 3, 3 }, .move = .{ 0, -1, 0 }, .nudge = .{ 1.999999988631316e-5, 0, -1e-5 } },
};
const IhWall = struct { at: vec.Vec3, lo: vec.Vec3, hi: vec.Vec3, xsects: f64, nudge: vec.Vec3 };
const IH_WALLS = [2]IhWall{
    .{ .at = .{ 1, 1, 1 }, .lo = .{ 2, 0, 3 }, .hi = .{ 3, 4, 4 }, .xsects = 2.5, .nudge = .{ -2e-3, 2.000000011368684e-5, 1.999999988631316e-5 } },
    .{ .at = .{ 1, 0, 1 }, .lo = .{ 1, 2, 0 }, .hi = .{ 2, 4, 2 }, .xsects = 3, .nudge = .{ -2e-5, -1.999999988631316e-5, -1.999999988631316e-5 } },
};
/// A tetrahedron's tip beside the lower end of the cut's upright edge (`IH_CORNER`, no gap
/// there and 5e-6 at the other end): `IH_TIP_OFF` from it, past the reach of the corner
/// (2e-5) and within the edge's (2.5e-5), its foot before, at and past the end by
/// `IH_TIP_PASTS`, down; its other corners from the tip, away under the cavity's floor, so
/// that none of its edges is nearer the upright edge than the tip.
const IH_CORNER: vec.Vec3 = .{ 2.999979999999886, 2, 0.99999 };
const IH_TIP_OFF: f64 = 2.4e-5;
const IH_TIP_PASTS = [_]f64{ -1e-6, -1e-12, 0, 1e-12, 1e-6 };
const IH_TIP_BACK = [3]vec.Vec3{ .{ -1.5, 0.3, -0.8 }, .{ -1.5, -0.3, -0.8 }, .{ -1.5, 0, -0.3 } };
const IH_WALL_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ -5e-6, 0, 0 }, .{ -2.5e-6, 0, 0 }, .{ 2.5e-6, 0, 0 }, .{ 5e-6, 0, 0 }, .{ 0, 0, -2e-6 }, .{ 0, 0, -1e-12 }, .{ 0, 0, 1e-12 }, .{ 0, 0, 2e-6 } };
/// Find ii (the locus_solids session on 764f85d7, run 28321): box ∪ box as the solids
/// fuzzer drew them, the first (`II_FIRST`) turned `II_TURN` about x through the grid's
/// middle, moved `II_FIRST_MOVE` and nudged `II_FIRST_NUDGE` up, the second (`II_SECOND`)
/// moved `II_SECOND_MOVE` and nudged `II_SECOND_NUDGE` along x; the union moved whole by
/// `II_WHOLE_TURN` about y and `II_WHOLE_SHIFT`. The second's bottom lies under the first's
/// top and its side past the first's side each by its nudge, a sliver 2e-5 across: on the
/// first's back three vertices, the corner of the second's bottom and side between the two
/// others, joined by two edges each under the minimum feature size, one cluster. The family
/// sets each nudge at each of `II_NUDGES` (one plane within the tolerance, the find's, the
/// edges' length at the collapse's margin less and more `II_MARGIN_HAIR`, clearly long) and
/// the second's back `II_BACK_IN` short of the first's (a third short edge, a cluster of
/// four); the vertices of each union, moved back, the same to `II_SAME_POINT` (the
/// rounding of a move out to 3e5 and back; the find's two were 1.4e-5 apart).
const II_FIRST = [2]vec.Vec3{ .{ 2, 1, 0 }, .{ 3, 3, 1 } };
const II_TURN: f64 = 1e-9;
const II_FIRST_MOVE: vec.Vec3 = .{ 1, 0.5, 0 };
const II_FIRST_NUDGE: f64 = 2e-5;
const II_SECOND = [2]vec.Vec3{ .{ 2, 1, 0 }, .{ 3, 4, 1 } };
const II_SECOND_MOVE: vec.Vec3 = .{ 0, 0.5, 1 };
const II_SECOND_NUDGE: f64 = 2.0000000127897696e-5;
const II_WHOLE_TURN: f64 = 0.014142253477512098;
const II_WHOLE_SHIFT: vec.Vec3 = .{ 0.5, -1, 2 };
const II_MARGIN_HAIR: f64 = 1e-9;
/// The nudges, a margin one `null` at the collapse's margin (`iiNudge`) less, one more.
const II_NUDGES = [_]?f64{ 1.9e-5, II_SECOND_NUDGE, null, null, 2.5e-5 };
const II_BACK_IN: f64 = 2e-5;
const II_SAME_POINT: f64 = 1e-8;

/// Find il's family (the locus_overlay nightly run 48435490361): an outline's arc about
/// the origin of radius `IL_RADIUS` given in pieces joined at smooth vertices (`IL_RUNS`:
/// each run's first piece from `IL_START`, its pieces' turns in turns, closed back to the
/// start by a line where the run does not close), alone and crossed near the vertex
/// between its first two pieces by a line along the radius and by a whole circle of
/// radius `IL_CROSSER_RADIUS` given in halves, `IL_CROSSER_SLANT` off the radius, each
/// through the run's circle `IL_NEAR_ZONES` zones along it from that vertex; then every
/// placement of `IL_QUARTERS` quarter turns, mirrored in x or not, moved `IL_FAR` out or
/// not.
const IL_RADIUS: f64 = 1;
const IL_START: f64 = 0.3;
const IL_RUNS = [_][]const f64{
    // Near the find's (270° and 127°): 270° and 126°, lapping 36° past a full turn
    &.{ 0.75, 0.35 },
    // Lapping far past the start, and not at all
    &.{ 0.6, 0.6 },
    &.{ 0.5, 0.3 },
    // A whole circle in halves, and twice round in five pieces with no plain end
    &.{ 0.5, 0.5 },
    &.{ 0.4, 0.4, 0.4, 0.4, 0.4 },
};
const IL_NEAR_ZONES = [_]f64{ 0, 0.5, 3 };
const IL_CROSSER_RADIUS: f64 = 0.5;
const IL_CROSSER_SLANT: f64 = std.math.pi / 3.0;
/// How far the radial line reaches inside and outside the run's circle, in its radius.
const IL_LINE_REACH: f64 = 0.3;
/// How near a run's turns come to a whole number of turns to close where it starts.
const IL_CLOSES: f64 = 1e-9;
const IL_QUARTERS: usize = 4;
const IL_FAR: Vec2 = .{ 3e5, -3e5 };
/// Find iu (the locus_overlay session on f546061a, run 135111), as the overlay fuzzer drew
/// it: input 1's circle about (0.5, 3) of radius 0.5 in halves, its smooth vertex (0, 3)
/// exactly on input 2's arc about (2.25, 0) of radius 3.75, which crosses the circle there
/// and again at (144/193, 663/193). Moved whole as the fuzzer moved it (`IU_TURN`, then
/// `IU_SHIFT`), the two builds of the crossing at the smooth vertex fell either side of its
/// radius, each outside the half it was built with, and the map lost it: Euler's count 0
/// for two components.
const IU_ARRANGEMENT = [3][]const overlay_mod.InputEdge{
    &.{
        .{ .a = .{ 1.5, 0.75 }, .b = .{ 4.75, 2.75 } },
        .{ .a = .{ 4.75, 2.75 }, .b = .{ 2, 1 }, .arc = .{ .c = .{ 2.5, 3.25 }, .r = 2.3048861143232218, .ccw = false } },
        .{ .a = .{ 2, 1 }, .b = .{ 5.25, 1.75 } },
        .{ .a = .{ 5.25, 1.75 }, .b = .{ 2, 5 }, .arc = .{ .c = .{ 5.25, 5 }, .r = 3.25, .ccw = false } },
        .{ .a = .{ 2, 5 }, .b = .{ 1.5, 0.75 } },
        .{ .a = .{ 6, 0 }, .b = .{ 2.7500000000000004, 4.5 } },
        .{ .a = .{ 2.7500000000000004, 4.5 }, .b = .{ 3.25, 4.5 } },
        .{ .a = .{ 3.25, 4.5 }, .b = .{ 1.25, 0.75 } },
        .{ .a = .{ 1.25, 0.75 }, .b = .{ 4, 0.75 } },
        .{ .a = .{ 4, 0.75 }, .b = .{ 1.75, 4.25 }, .arc = .{ .c = .{ 1.125, 1.375 }, .r = 2.942150573984955, .ccw = true } },
        .{ .a = .{ 1.75, 4.25 }, .b = .{ 6, 0 } },
    },
    &.{
        .{ .a = .{ 6, 4.25 }, .b = .{ 5.5, 3.75 }, .arc = .{ .c = .{ 5.5, 4.25 }, .r = 0.5, .ccw = false } },
        .{ .a = .{ 5.5, 3.75 }, .b = .{ 5, 4.25 }, .arc = .{ .c = .{ 5.5, 4.25 }, .r = 0.5, .ccw = false } },
        .{ .a = .{ 5, 4.25 }, .b = .{ 5.5, 4.75 }, .arc = .{ .c = .{ 5.5, 4.25 }, .r = 0.5, .ccw = false } },
        .{ .a = .{ 5.5, 4.75 }, .b = .{ 6, 4.25 }, .arc = .{ .c = .{ 5.5, 4.25 }, .r = 0.5, .ccw = false } },
        .{ .a = .{ 1, 3 }, .b = .{ 0, 3 }, .arc = .{ .c = .{ 0.5, 3 }, .r = 0.5, .ccw = false } },
        .{ .a = .{ 0, 3 }, .b = .{ 1, 3 }, .arc = .{ .c = .{ 0.5, 3 }, .r = 0.5, .ccw = false } },
    },
    &.{
        .{ .a = .{ 3.2500000000000004, 1 }, .b = .{ 1, 4.5 } },
        .{ .a = .{ 1, 4.5 }, .b = .{ 5.500000000000001, 1.5 } },
        .{ .a = .{ 5.500000000000001, 1.5 }, .b = .{ 5e-324, 5 } },
        .{ .a = .{ 5e-324, 5 }, .b = .{ 6, 3.5 } },
        .{ .a = .{ 6, 3.5 }, .b = .{ 0.75, 2 } },
        .{ .a = .{ 0.75, 2 }, .b = .{ 3.2500000000000004, 1 } },
        .{ .a = .{ 4.5, 1.25 }, .b = .{ 4.5, 4 } },
        .{ .a = .{ 4.5, 4 }, .b = .{ 2.5000000000000004, 1.5 }, .arc = .{ .c = .{ 4.75, 1.7500000000000002 }, .r = 2.2638462845343543, .ccw = true } },
        .{ .a = .{ 2.5000000000000004, 1.5 }, .b = .{ 0, 1 } },
        .{ .a = .{ 0, 1 }, .b = .{ 6, 0 } },
        .{ .a = .{ 6, 0 }, .b = .{ 2.25, 3.75 }, .arc = .{ .c = .{ 2.25, 0 }, .r = 3.75, .ccw = false } },
        .{ .a = .{ 2.25, 3.75 }, .b = .{ 3.75, 2.75 } },
        .{ .a = .{ 3.75, 2.75 }, .b = .{ 4.5, 4.25 } },
        .{ .a = .{ 4.5, 4.25 }, .b = .{ 4.5, 1.25 }, .arc = .{ .c = .{ 3.75, 2.75 }, .r = 1.6770509831248424, .ccw = true } },
    },
};
const IU_TURN: f64 = std.math.pi / 4.0;
const IU_SHIFT: Vec2 = .{ 0.5, -1 };
/// Find iv (the locus session on f546061a, run 66130), as the overlay fuzzer drew it:
/// input 0's circle about (6, 3.5) of radius 0.25 in halves, its smooth vertex (5.75, 3.5)
/// exactly on input 1's arc about (4.875, 1.375) of radius √5.28125, which crosses the
/// circle there. Moved whole as the fuzzer moved it (`IV_TURN`, then `IU_SHIFT`), iu's
/// crossing lost, a face's winding −1 where the input's edges make it 1.
const IV_ARRANGEMENT = [3][]const overlay_mod.InputEdge{
    &.{
        .{ .a = .{ 6.25, 3.5 }, .b = .{ 5.75, 3.5 }, .arc = .{ .c = .{ 6, 3.5 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 5.75, 3.5 }, .b = .{ 6.25, 3.5 }, .arc = .{ .c = .{ 6, 3.5 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 3.75, 2.25 }, .b = .{ 2.75, 3.25 }, .arc = .{ .c = .{ 2.75, 2.25 }, .r = 1, .ccw = true } },
        .{ .a = .{ 2.75, 3.25 }, .b = .{ 1.75, 2.25 }, .arc = .{ .c = .{ 2.75, 2.25 }, .r = 1, .ccw = true } },
        .{ .a = .{ 1.75, 2.25 }, .b = .{ 2.75, 1.25 }, .arc = .{ .c = .{ 2.75, 2.25 }, .r = 1, .ccw = true } },
        .{ .a = .{ 2.75, 1.25 }, .b = .{ 3.75, 2.25 }, .arc = .{ .c = .{ 2.75, 2.25 }, .r = 1, .ccw = true } },
    },
    &.{
        .{ .a = .{ 4.000000000000001, 3.5 }, .b = .{ 2.75, 0.5 }, .arc = .{ .c = .{ 4.875, 1.3749999999999996 }, .r = 2.2980970388562794, .ccw = false } },
        .{ .a = .{ 2.75, 0.5 }, .b = .{ 1.75, 3.75 }, .arc = .{ .c = .{ 1.4375, 1.875 }, .r = 1.9008632907181937, .ccw = false } },
        .{ .a = .{ 1.75, 3.75 }, .b = .{ 4.75, 4.25 }, .arc = .{ .c = .{ 3.125, 4.75 }, .r = 1.7001838135919305, .ccw = true } },
        .{ .a = .{ 4.75, 4.25 }, .b = .{ 5.25, 3.5 }, .arc = .{ .c = .{ 4.625, 3.625 }, .r = 0.6373774391990981, .ccw = true } },
        .{ .a = .{ 5.25, 3.5 }, .b = .{ 4.000000000000001, 3.5 } },
        .{ .a = .{ 5, 5.5 }, .b = .{ 6, 1 }, .arc = .{ .c = .{ 6.625, 3.5 }, .r = 2.576941016011038, .ccw = false } },
        .{ .a = .{ 6, 1 }, .b = .{ 4.25, 1.25 }, .arc = .{ .c = .{ 5.1875, 1.5625 }, .r = 0.9882117688026185, .ccw = true } },
        .{ .a = .{ 4.25, 1.25 }, .b = .{ 5, 5.5 } },
    },
    &.{
        .{ .a = .{ 2.25, 6 }, .b = .{ 0.75, 2.75 }, .arc = .{ .c = .{ 2.3125, 4 }, .r = 2.000976324197765, .ccw = true } },
        .{ .a = .{ 0.75, 2.75 }, .b = .{ 0.25, 5.75 }, .arc = .{ .c = .{ -0.25, 4.125 }, .r = 1.7001838135919305, .ccw = true } },
        .{ .a = .{ 0.25, 5.75 }, .b = .{ 4.75, 5.5 }, .arc = .{ .c = .{ 2.5625, 6.75 }, .r = 2.5194555463432966, .ccw = false } },
        .{ .a = .{ 4.75, 5.5 }, .b = .{ 1.75, 3.25 } },
        .{ .a = .{ 1.75, 3.25 }, .b = .{ 2.25, 6 } },
        .{ .a = .{ 2.75, 3.25 }, .b = .{ 0.25, 5.25 }, .arc = .{ .c = .{ 1, 3.625 }, .r = 1.7897276329095442, .ccw = false } },
        .{ .a = .{ 0.25, 5.25 }, .b = .{ 4, 4.5 } },
        .{ .a = .{ 4, 4.5 }, .b = .{ 4.75, 0 } },
        .{ .a = .{ 4.75, 0 }, .b = .{ 2.75, 3.5 } },
        .{ .a = .{ 2.75, 3.5 }, .b = .{ 2.75, 3.25 } },
    },
};
const IV_TURN: f64 = std.math.pi / 2.0;
/// The family of finds iu and iv: a circle given in pieces (`IuSeam`) whose vertex lies
/// on a second curve (`IuCrosser`): the finds' own two pairs (iu's circle in halves and
/// the arc through its vertex, closed by its chord; iv's likewise), and the unit circle in
/// halves or quarters either way round, met at its west point by a circle crossing it
/// (3-4-5 triangles, exact) or touching it outside, at its north point (a vertex of the
/// quarters only) by a crossing circle, and at its west point by a crossing circle given
/// in halves split there (a vertex both circles end at, plain). Each crosser of the unit
/// circle also turned about its centre so the meeting lies `IU_NEAR_ZONES` zones along it
/// from the vertex (find iw: a touch inside off the vertex, the inner circle's own vertex
/// left within the zone of the outer one), and the unit circle's pieces turned by each of
/// `IU_SEAM_TURNS`, its vertices away from the meeting. Then every placement: mirrored in
/// x or not, turned by each of `IU_TURNS` (twenty-fourths of a turn, and the fuzzer's
/// turns) or an exact quarter turn (`IU_QUARTERS`), shifted by each of `IU_SHIFTS`, the
/// two in either order.
const IuSeam = struct { c: Vec2, r: f64, pieces: usize, ccw: bool, from: Vec2 };
const IuCrosser = struct { c: Vec2, r: f64, ccw: bool = true, arc: ?[2]Vec2 = null, split_at_meeting: bool = false, touch: bool = false };
/// A case of the family; `varied` for the unit circle's, drawn off the vertex and with
/// its pieces turned too.
const IuCase = struct { seam: IuSeam, crosser: IuCrosser, meets: Vec2, varied: bool };
const IU_CASES = blk: {
    var cases: []const IuCase = &.{
        // Find iu's pair, and find iv's
        .{ .seam = .{ .c = .{ 0.5, 3 }, .r = 0.5, .pieces = 2, .ccw = false, .from = .{ 1, 3 } }, .crosser = .{ .c = .{ 2.25, 0 }, .r = 3.75, .ccw = false, .arc = .{ .{ 6, 0 }, .{ 2.25, 3.75 } } }, .meets = .{ 0, 3 }, .varied = false },
        .{ .seam = .{ .c = .{ 6, 3.5 }, .r = 0.25, .pieces = 2, .ccw = false, .from = .{ 6.25, 3.5 } }, .crosser = .{ .c = .{ 4.875, 1.375 }, .r = IV_RADIUS, .ccw = false, .arc = .{ .{ 4, 3.5 }, .{ 2.75, 0.5 } } }, .meets = .{ 5.75, 3.5 }, .varied = false },
    };
    for ([_]usize{ 2, 4 }) |pieces| for ([_]bool{ true, false }) |ccw| {
        const seam: IuSeam = .{ .c = .{ 0, 0 }, .r = 1, .pieces = pieces, .ccw = ccw, .from = .{ 1, 0 } };
        cases = cases ++ [_]IuCase{
            .{ .seam = seam, .crosser = .{ .c = .{ 2, 4 }, .r = 5 }, .meets = .{ -1, 0 }, .varied = true },
            .{ .seam = seam, .crosser = .{ .c = .{ -3, 0 }, .r = 2, .touch = true }, .meets = .{ -1, 0 }, .varied = true },
            .{ .seam = seam, .crosser = .{ .c = .{ -0.5, 0 }, .r = 0.5, .touch = true }, .meets = .{ -1, 0 }, .varied = true },
            .{ .seam = seam, .crosser = .{ .c = .{ 4, 4 }, .r = 5 }, .meets = .{ 0, 1 }, .varied = true },
            .{ .seam = seam, .crosser = .{ .c = .{ 2, 4 }, .r = 5, .split_at_meeting = true }, .meets = .{ -1, 0 }, .varied = true },
        };
    };
    break :blk cases[0..cases.len].*;
};
/// Find iv's crossing circle's radius, √5.28125: through (4, 3.5), (2.75, 0.5) and the
/// circle's vertex (5.75, 3.5) exactly.
const IV_RADIUS: f64 = 2.2980970388562794;
const IU_NEAR_ZONES = [_]f64{ 0, 0.5, 3 };
/// The turns of the unit circle's pieces about its centre, in radians.
const IU_SEAM_TURNS = [_]f64{ 0, 0.3 };
/// Find iw (the family of iu, 2026-12-11): the unit circle in halves, clockwise, and a
/// circle of radius `IW_RADIUS` inside it touching it `IW_ZONES_OFF` zones along from its
/// west vertex, in halves from its east point; its west vertex is 1.5 zones from the
/// touch and 1.1e-10 inside the unit circle. The unit circle's halves joined at the west
/// vertex (joined then before the cuts), the piece of it leaving the touch was a half circle, sampled
/// 1e-3 along, and the inner circle's piece 1.5e-5 long, sampled at its middle: the
/// chords at those reaches put the unit circle clockwise of the inner one, and the map had
/// no face. Given counter-clockwise, the halves joined at the east vertex, both pieces
/// short, it was right. A whole circle with one vertex of its own keeps one smooth vertex,
/// opposite that vertex, its arcs merged at the rest once the cuts have settled
/// (`Overlay.mergeSmooth`).
const IW_RADIUS: f64 = 0.5;
const IW_ZONES_OFF: f64 = 3;
/// Find ix (the locus session on f546061a, run 148720): three rings grown 0.5 round and
/// shrunk 0.5 bevelled (`hull_test.ixSheet`), hulled, the chain moved whole by π/4 and
/// (0.5, −1). The hull in place, its area `IX_AREA`: a tangent from (0, 6) touches the
/// circle about (0.5, 1.5) of radius √12.5 exactly at (−2, 4), a vertex of four arcs where
/// a circle of radius √2 touches that one from inside.
const IX_AREA: f64 = 55.63495408493621;
/// Find iy (the locus session on 04578da9, run 36114): one ring grown 2e-5 round
/// (`hull_test.iySheet`), hulled, then grown 1 with miters (limit `IY_MITER`); the chain
/// moved whole by π and (1000, −2000). Its area in place `IY_AREA` (66.88 before the walk of
/// 2026-12-11: the corners' arcs of 2e-5, 5.9e-6 over their chords, are those chords now,
/// so grown with miters they are mitred, not round).
const IY_GROW: f64 = 1;
const IY_MITER: f64 = 3;
const IY_AREA: f64 = 66.92763109721247;
/// Find iz (the locus session on f546061a, run 179153): one ring of three arcs, its last
/// point its first (`hull_test.izSheet`), hulled twice, the chain moved whole by 0.3 and
/// (2e6, −3e6). The hull's area `IZ_AREA`; the ring's `IZ_SHEET_AREA`, which in place the
/// hull fell short of (2.01).
const IZ_AREA: f64 = 7.515506364079032;
const IZ_SHEET_AREA: f64 = 6.535071886466179;
/// Find ja (the locus.2 session on ab4a1be1, run 38094): one ring of three arcs
/// (`hull_test.jaSheet`), hulled twice, the chain moved whole by π/4 and (1000, −2000).
/// Its hull's area `JA_AREA`; `JA_TRIANGLE` the triangle of its three vertices, all the
/// moved hull kept.
const JA_AREA: f64 = 6.488855768795879;
const JA_TRIANGLE: f64 = 4.5;
/// Find jb (the locus.3 session on ab4a1be1, run 85196): a ring of four arcs hulled,
/// united and intersected with other rings, and hulled (`hull_test.jbSheet`, then the
/// hull), the chain moved whole by a turn of 1e-6 and (0.5, −1). The last hull's area
/// `JB_AREA`; the first's `JB_FIRST_AREA`, 10.28 moved before the fix.
const JB_AREA: f64 = 26.28099166067121;
const JB_FIRST_AREA: f64 = 30.205750411731106;
/// How near the moved chains' areas are to their own in place: the rounding where the
/// moves take them, well within the fuzzer's allowance (2.8e-4, 3.1e-4 and 5.7e-5).
const IXY_AREA_CLOSE: f64 = 1e-9;
const IU_TURN_STEPS: usize = 24;
const IU_TURNS = [_]f64{ 0.3, 1e-6 };
/// The exact quarter turns, by their cosine and sine.
const IU_QUARTERS = [_]Vec2{ .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
const IU_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 0.5, -1 }, .{ 1e3, -2e3 }, .{ 3e5, -3e5 } };
/// How far out a touch's count is compared: the move's rounding δ at the shift turns a
/// touch into two crossings √(2rδ) apart, past the zone 3e5 out (`expectArrangementMovedWhole`).
const IU_TOUCH_COUNTED_WITHIN: f64 = 1e4;
/// Find jc (the locus_overlay nightly on ab4a1be1, run 48785892673, run 114284 of its
/// worker), as the overlay fuzzer drew it: one input's ring from (5.25, 3.25) clockwise
/// round the circle about `JC_CENTRE` of radius `JC_RADIUS` to (4.25, 3.75), over a lens of
/// two arcs to (5.5, 3.75) and back, and round the circle on to its start. The circle's
/// two arcs make it whole, its one vertex of its own (4.25, 3.75), its smooth vertex
/// (5.25, 3.25). Placed opposite its own vertex (before `Overlay.mergeSmooth`), the smooth vertex
/// fell at the bits of the lens's other vertex, (5.5, 3.75), stood beside it, the circle
/// uncut there, and a face's winding read −1 for 1.
const JC_CENTRE: Vec2 = .{ 4.875, 3.75 };
const JC_RADIUS: f64 = 0.625;
const JC_RING = [_]overlay_mod.InputEdge{
    .{ .a = .{ 5.25, 3.25 }, .b = .{ 4.25, 3.75 }, .arc = .{ .c = JC_CENTRE, .r = JC_RADIUS, .ccw = false } },
    .{ .a = .{ 4.25, 3.75 }, .b = .{ 5.5, 3.75 }, .arc = .{ .c = .{ 4.875, 4.0625 }, .r = 0.6987712429686843, .ccw = false } },
    .{ .a = .{ 5.5, 3.75 }, .b = .{ 4.25, 3.75 }, .arc = .{ .c = .{ 4.875, 3.125 }, .r = 0.8838834764831844, .ccw = true } },
    .{ .a = .{ 4.25, 3.75 }, .b = .{ 5.25, 3.25 }, .arc = .{ .c = JC_CENTRE, .r = JC_RADIUS, .ccw = false } },
};
/// Find jc's family: the unit circle about the origin with one vertex of its own,
/// `JC_VERTEX`, given in two arcs from it round to a smooth vertex at each of `JC_SMOOTH`
/// and back, either way round; and a lens of two arcs from `JC_VERTEX` to a point `q` and
/// back, their centres off the middle of the two by `JC_LENS_BULGES` of half their
/// distance, square to it (find jc's lens, scaled). `q` is the circle's point opposite the
/// vertex, (1, 0); along the circle from there, and out and in along the radius, by each
/// of `JC_NEAR_ZONES` zones; or away from it (`JC_AWAY`: on the circle, and outside it).
/// Each drawn as one input's ring as the find was, that ring reversed, or the circle and
/// the lens as two inputs either first, then in every placement of iu's family.
const JC_VERTEX: Vec2 = .{ -1, 0 };
const JC_SMOOTH = [_]Vec2{ .{ 0.6, -0.8 }, .{ 0, 1 } };
const JC_LENS_BULGES = [2]f64{ 0.5, -1 };
const JC_NEAR_ZONES = [_]f64{ 0.5, 3 };
const JC_AWAY = [_]Vec2{ .{ 0.8, 0.6 }, .{ 1.5, 0 } };
/// The family's points `q`: the opposite point, each of `JC_NEAR_ZONES` along the circle,
/// out and in, and `JC_AWAY`.
const JC_Q_COUNT = 1 + 3 * JC_NEAR_ZONES.len + JC_AWAY.len;
/// The ways the family's circle and lens are given (`jcInputs`).
const JcOrder = enum { ring, ring_reversed, circle_first, lens_first };
/// Find jm (the locus session locus.2 on 9d121652, the M4 round of 2026-12-14), as the
/// overlay fuzzer drew it: input 0 the circle of radius 0.25 about (3, 0.25) given twice,
/// clockwise and counter-clockwise, each in two halves from its east end round to its
/// west and back, the copies' centres and ends 4e-16 apart; input 1 a ring tangent to it
/// at its west point and running along it from there counter-clockwise past its east end
/// to its top, and another ring touching it from outside there. At each copy's bits its
/// ends were smooth, and the east ends, welded, one smooth vertex of four halves: never
/// joined and cutting nothing, it stood as their end while input 1's arc passed it, and
/// the map was not planar (Euler's count −1 for one component).
const JM_C0: Vec2 = .{ 3.0000000000000004, 0.25 };
const JM_INPUTS = [2][]const overlay_mod.InputEdge{
    &.{
        .{ .a = .{ 3.2500000000000004, 0.25 }, .b = .{ 2.7500000000000004, 0.25000000000000006 }, .arc = .{ .c = JM_C0, .r = 0.25, .ccw = false } },
        .{ .a = .{ 2.7500000000000004, 0.25000000000000006 }, .b = .{ 3.2500000000000004, 0.25 }, .arc = .{ .c = JM_C0, .r = 0.25, .ccw = false } },
        .{ .a = .{ 3.25, 0.25 }, .b = .{ 2.75, 0.25000000000000006 }, .arc = .{ .c = .{ 3, 0.25 }, .r = 0.25, .ccw = true } },
        .{ .a = .{ 2.75, 0.25000000000000006 }, .b = .{ 3.25, 0.25 }, .arc = .{ .c = .{ 3, 0.25 }, .r = 0.25, .ccw = true } },
    },
    &.{
        .{ .a = .{ 2.75, 0.25 }, .b = .{ 0.75, 0.2500000000000001 }, .arc = .{ .c = .{ 1.75, 0.25 }, .r = 1, .ccw = false } },
        .{ .a = .{ 0.75, 0.2500000000000001 }, .b = .{ 2.75, 0.25 }, .arc = .{ .c = .{ 1.75, 0.25 }, .r = 1, .ccw = false } },
        .{ .a = .{ 2.7500000000000004, 0.25 }, .b = .{ 3.0000000000000004, 0.5 }, .arc = .{ .c = JM_C0, .r = 0.25, .ccw = true } },
        .{ .a = .{ 3.0000000000000004, 0.5 }, .b = .{ 1.75, 1.5 }, .arc = .{ .c = .{ 1.875, 0.3749999999999998 }, .r = 1.1319231422671776, .ccw = false } },
        .{ .a = .{ 1.75, 1.5 }, .b = .{ 2.75, 0 } },
        .{ .a = .{ 2.75, 0 }, .b = .{ 4.5, 4.75 }, .arc = .{ .c = .{ 1.25, 3.25 }, .r = 3.5794552658190883, .ccw = true } },
        .{ .a = .{ 4.5, 4.75 }, .b = .{ 1.7500000000000002, 4.25 } },
        .{ .a = .{ 1.7500000000000002, 4.25 }, .b = .{ 5.25, 0.75 } },
        .{ .a = .{ 5.25, 0.75 }, .b = .{ 3.25, 0 } },
        .{ .a = .{ 3.25, 0 }, .b = .{ 2.7500000000000004, 0.25 }, .arc = .{ .c = .{ 2.9375, 0.00000000000000011102230246251565 }, .r = 0.3125, .ccw = false } },
    },
};
/// Find jm's family: the unit circle about the origin given twice by one input, each copy
/// in two halves from its east end round to the opposite point and back, the second
/// copy's ends turned along the circle from the first's by each of `JM_NUDGE_ZONES`
/// zones (the same bits, a rounding, half a zone, and three zones, past the weld), either
/// way round to the first; the other input running along the circle past the east ends
/// (`JmAlong`).
const JM_NUDGE_ZONES = [_]f64{ 0, 4e-11, 0.5, 3 };
/// The other input of find jm's family: the circle's arc from its west point
/// counter-clockwise past its east to its top, closed by the chord back (the find's
/// ring), or from its south point to its top, closed by the diameter.
const JmAlong = enum { from_west, from_south };
/// One input's two arcs meeting at (0, 1), on the unit circle about the origin and on
/// one about `(O1B_CENTRE_OFFSETS · zone, 0)` of the radius reaching (0, 1): the same
/// circle (`canonical.sameCircle`) at every offset, its bits equal only at 0 and where a
/// placement rounds them together (the audit of 2026-12-14, O1-b).
const O1B_CENTRE_OFFSETS = [_]f64{ 0, 1e-7, 1e-6, 0.5 };
/// Find in (the locus_solids session on 38602144, run 184408), as the solids fuzzer drew
/// it: the box over `IN_BOX` turned `IN_TURN` about z through the grid's middle, and the
/// hull of `IN_HULL` moved `IN_HULL_MOVE` and nudged `IN_HULL_NUDGE`. The hull's edge from
/// (3, 4, 1) to (4, 4, 4), moved, runs under the box's side y = 4 by the y nudge and the
/// turn (2e-5 + 1e-9 at its lower end, + 2e-9 at its upper), its two ends on the box's
/// edges x = 3, z = 1 and x = 4, z = 4 that far from the box's corners (5e-6 off them by
/// the z nudge): the pieces of those edges between are 2e-5 and a hair long, past the end
/// strips (the tolerance) and within the margin past the minimum feature size simplify
/// collapses by (`canonical.largestBand`, 1.4e-7). The family's y nudges (`IN_Y_NUDGES`):
/// the find's, a hair and 1e-7 further (still in the margin), past the margin, well past
/// it, and inside the strips.
const IN_BOX = [2]vec.Vec3{ .{ 3, 3, 1 }, .{ 4, 4, 4 } };
const IN_TURN: f64 = 1e-9;
const IN_HULL = [_]vec.Vec3{ .{ 3, 4, 4 }, .{ 0, 2, 3 }, .{ 2, 0, 2 }, .{ 1, 0, 3 }, .{ 4, 3, 1 }, .{ 2, 4, 1 }, .{ 3, 3, 0 }, .{ 4, 1, 0 } };
const IN_HULL_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const IN_HULL_NUDGE: vec.Vec3 = .{ 0, -2e-5, -5e-6 };
const IN_Y_NUDGES = [_]f64{ -2e-5, -2e-5 - 1e-10, -2e-5 - 1e-7, -2e-5 - 3e-7, -2.5e-5, -1.9e-5 };

/// Find im (the locus_solids session on 38602144, run 145602), as the solids fuzzer drew
/// it: plate ∪ box ∪ box, then with a third box. The plate over `IM_PLATE` turned
/// `IM_TINY_TURN` about `IM_PLATE_AXIS` through the grid's middle, moved `IM_PLATE_MOVE`
/// and nudged `IM_PLATE_NUDGE`; the first box over `IM_FIRST` turned `IM_TINY_TURN` about
/// z, moved `IM_FIRST_MOVE` and nudged `IM_FIRST_NUDGE`; the second over `IM_SECOND`
/// nudged `IM_SECOND_NUDGE`; the third over `IM_LAST` turned `IM_LAST_TURN` about z and
/// nudged `IM_LAST_NUDGE`. The two boxes' union keeps the first's back bottom edge,
/// sloping 2e-9 along its length by the turn, 4.0001e-5 above the second's back edge
/// under it (the second's corner's gap 1e-9): the minimum feature size to rounding. The
/// family shifts the second box in y by each of `IM_SECOND_SHIFTS` (the find's, a hair
/// past either way, and clearly under and over the minimum).
const IM_PLATE = [2]vec.Vec3{ .{ 52, 2, 1 }, .{ 102, 52, 4 } };
const IM_PLATE_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const IM_TINY_TURN: f64 = 1e-9;
const IM_PLATE_MOVE: vec.Vec3 = .{ 0, 0, 1 };
const IM_PLATE_NUDGE: vec.Vec3 = .{ 0, -1.999999855049282e-5, 0 };
const IM_FIRST = [2]vec.Vec3{ .{ 2, 3, 3 }, .{ 4, 4, 4 } };
const IM_FIRST_MOVE: vec.Vec3 = .{ 0, 0, -0.5 };
const IM_FIRST_NUDGE: vec.Vec3 = .{ 2.000000005684342e-5, 1.9999999943156583e-5, 0 };
const IM_SECOND = [2]vec.Vec3{ .{ 3, 0, 2 }, .{ 4, 4, 4 } };
const IM_SECOND_NUDGE: vec.Vec3 = .{ 2.000000005684342e-5, -1.9999999943156583e-5, 5e-6 };
const IM_LAST = [2]vec.Vec3{ .{ 2, 0, 0 }, .{ 4, 2, 3 } };
const IM_LAST_TURN: f64 = 0.3;
const IM_LAST_NUDGE: vec.Vec3 = .{ 1.9999999936026808e-5, 2.0000000063973195e-5, 0 };
const IM_SECOND_SHIFTS = [_]f64{ 0, -2e-9, 2e-9, -5e-6, 5e-6 };

/// Find io (the locus session on 38602144, run 121563), as the solids fuzzer drew it:
/// ((hull ∪ box) ∪ wall) ∩ cutter. The hull of `IO_HULL` nudged `IO_HULL_NUDGE`; the box
/// over `IO_BOX` turned `IO_BOX_TURN` about y through the grid's middle and nudged
/// `IO_BOX_NUDGE`; the wall with a gap of `IO_WALL_XSECTS` intersection tolerances about
/// `IO_WALL_AT`, across `IO_WALL_LO` to `IO_WALL_HI`, nudged `IO_WALL_NUDGE`; the cutter
/// over `IO_CUTTER` scaled `IO_CUTTER_SCALE`, moved `IO_CUTTER_MOVE` and nudged
/// `IO_CUTTER_NUDGE`. The cutter's top and the box's, turned, are one plane to rounding
/// (`planar_faces.onePlane`), 5e-10 apart where a hull's edge runs 2.125e-5 over them; the
/// family turns the box by each of `IO_BOX_TURNS` and lifts the hull by each of
/// `IO_HULL_LIFTS`.
const IO_HULL = [_]vec.Vec3{ .{ 2, 2, 4 }, .{ 1, 1, 4 }, .{ 3, 3, 4 }, .{ 4, 3, 0 }, .{ 3, 4, 3 }, .{ 1, 2, 3 }, .{ 3, 4, 3 }, .{ 2, 4, 1 } };
const IO_HULL_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -1.9999999943156583e-5, 2.000000005684342e-5 };
const IO_BOX = [2]vec.Vec3{ .{ 3, 1, 1 }, .{ 4, 2, 2 } };
const IO_BOX_TURN: f64 = 1e-9;
const IO_BOX_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -2.000000005684342e-5, -1.9999999943156583e-5 };
const IO_WALL_AT: vec.Vec3 = .{ 2, 4, 1 };
const IO_WALL_LO: vec.Vec3 = .{ 2, 3, 1 };
const IO_WALL_HI: vec.Vec3 = .{ 3, 4, 2 };
const IO_WALL_XSECTS: f64 = 3;
const IO_WALL_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -2.000000005684342e-5, -5e-6 };
const IO_CUTTER = [2]vec.Vec3{ .{ 1, 0, 1 }, .{ 4, 2, 2 } };
const IO_CUTTER_SCALE: vec.Vec3 = .{ 1, 2, 1 };
const IO_CUTTER_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const IO_CUTTER_NUDGE: vec.Vec3 = .{ 0, -1.9999999928945728e-5, -2.0000000071054275e-5 };
const IO_BOX_TURNS = [_]f64{ IO_BOX_TURN, 0, 5e-10, 2e-9 };
const IO_HULL_LIFTS = [_]f64{ 0, 1e-6, -1e-6 };

/// Find ir (the locus_solids session on 8290e2b4, run 106427), as the solids fuzzer drew
/// it: (box − hull) ∩ hull. The box over `IR_BOX` nudged `IR_BOX_NUDGE`; the first hull, of
/// `IR_CUT`, nudged `IR_CUT_NUDGE`, its edge along y = 2e-5 crossing the box's bottom at a
/// corner of the difference's bottom 4e-5 from the bottom's front edge; the second hull, of
/// `IR_PROBE`, moved `IR_PROBE_MOVE` and nudged `IR_PROBE_NUDGE`, its face through
/// (1, −0.5, 4), (3, 0.5, 0) and (2, −0.5, 4) crossing the bottom at 76° midway between
/// the two, 1.94e-5 from each. The family shifts the second hull in y by each of
/// `IR_PROBE_SHIFTS` (its face nearer one of the two, or reaching one alone) and the first
/// in y by each of `IR_CUT_SHIFTS` (the corner farther from the edge).
const IR_BOX = [2]vec.Vec3{ .{ 1, 0, 2 }, .{ 4, 2, 3 } };
const IR_BOX_NUDGE: vec.Vec3 = .{ 1e-5, -2.000000005684342e-5, 2e-5 };
const IR_CUT = [_]vec.Vec3{ .{ 1, 1, 0 }, .{ 1, 0, 0 }, .{ 4, 0, 4 }, .{ 4, 2, 2 }, .{ 3, 1, 2 }, .{ 1, 3, 0 }, .{ 3, 4, 3 }, .{ 2, 4, 1 } };
const IR_CUT_NUDGE: vec.Vec3 = .{ 1e-5, 2.000000005684342e-5, 2e-3 };
const IR_PROBE = [_]vec.Vec3{ .{ 1, 0, 4 }, .{ 3, 1, 4 }, .{ 3, 1, 0 }, .{ 2, 4, 4 }, .{ 2, 0, 4 }, .{ 1, 3, 1 }, .{ 0, 3, 3 }, .{ 0, 3, 0 } };
const IR_PROBE_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const IR_PROBE_NUDGE: vec.Vec3 = .{ 2.000000005684342e-5, 0, 2e-5 };
const IR_PROBE_SHIFTS = [_]f64{ 0, -3e-7, 3e-7, -1e-6, 1e-6, -1.5e-5, 1.5e-5, -3e-5, 3e-5 };
const IR_CUT_SHIFTS = [_]f64{ 0, 1e-5, 3e-5 };
/// The normal of the second hull's face across the bottom, unnormalized: a point of the
/// bottom `dy` across the face's line on it lies |dy|·4/√17 from the face (76°).
const IR_PROBE_NORMAL: vec.Vec3 = .{ 0, 4, 1 };

/// Find iq (the locus session on 38602144, run 190010), as the solids fuzzer drew it:
/// ((box ∪ box) − hull) ∪ box. The first box over `IQ_FIRST` moved `IQ_FIRST_MOVE`; the
/// second over `IQ_SECOND` moved `IQ_SECOND_MOVE` and nudged `IQ_SECOND_NUDGE`, its side
/// the intersection tolerance off the first's plane y = 1; the hull of `IQ_HULL` scaled
/// `IQ_HULL_SCALE`, moved `IQ_HULL_MOVE` and nudged `IQ_HULL_NUDGE`; the last box over
/// `IQ_LAST` turned `IQ_LAST_TURN` about x through the grid's middle and moved
/// `IQ_LAST_MOVE`, its side y = 1 one plane to rounding with the first box's. The family
/// turns the last box by each of `IQ_LAST_TURNS` and moves the second box's side by each
/// of `IQ_SECOND_SHIFTS` more in y.
const IQ_FIRST = [2]vec.Vec3{ .{ 0, 1, 1 }, .{ 4, 3, 3 } };
const IQ_FIRST_MOVE: vec.Vec3 = .{ -1, 0, 0.5 };
const IQ_SECOND = [2]vec.Vec3{ .{ 3, 1, 1 }, .{ 4, 4, 4 } };
const IQ_SECOND_MOVE: vec.Vec3 = .{ 1, 0, 0 };
const IQ_SECOND_NUDGE: vec.Vec3 = .{ 0, 2e-5, -2e-5 };
const IQ_HULL = [_]vec.Vec3{ .{ 3, 1, 3 }, .{ 3, 4, 1 }, .{ 4, 0, 3 }, .{ 1, 4, 3 }, .{ 4, 4, 2 }, .{ 1, 3, 2 }, .{ 2, 0, 1 }, .{ 3, 3, 0 } };
const IQ_HULL_SCALE: vec.Vec3 = .{ 1, 2, 1 };
const IQ_HULL_MOVE: vec.Vec3 = .{ -1e-15, 0, 0.5 };
const IQ_HULL_NUDGE: vec.Vec3 = .{ 5e-6, -5e-6, 0 };
const IQ_LAST = [2]vec.Vec3{ .{ 2, 1, 1 }, .{ 4, 3, 3 } };
const IQ_LAST_TURN: f64 = 1e-9;
const IQ_LAST_MOVE: vec.Vec3 = .{ 0.5, 0, 0.5 };
const IQ_LAST_TURNS = [_]f64{ IQ_LAST_TURN, 0, -IQ_LAST_TURN, 5e-10, 2e-9 };
const IQ_SECOND_SHIFTS = [_]f64{ 0, -1e-9, 1e-9, -5e-6 };

/// Find jh (the locus_solids session on 66ff8931, 2026-12-11), as the solids fuzzer drew
/// it: (hull − hull) and a box. The first hull, of `JH_FIRST` nudged `JH_FIRST_NUDGE`, has
/// a corner at (1, 4, 3) less the nudge, its edges from there to (4, 1, 3) and to (3, 3, 1);
/// the second, of `JH_SECOND` moved `JH_SECOND_MOVE` and nudged `JH_SECOND_NUDGE`, lies
/// away from it; the box over `JH_BOX`, moved `JH_BOX_MOVE` and nudged `JH_BOX_NUDGE`, has
/// its side y = 4 a depth d under the corner, the intersection tolerance and D27's band
/// (5.7e-14). The first edge crosses that side (d, −d, 0) from the corner, a distance d
/// from the second edge with its foot d from that edge's end along it: the edge's reach
/// and its end's strip both, to rounding. The family shifts the box in y by each of
/// `JH_BOX_SHIFTS`, made or refused in place as `JH_IN_PLACE` says (by `oracle.OPS`; null
/// made).
const JH_FIRST = [_]vec.Vec3{ .{ 0, 4, 4 }, .{ 4, 1, 3 }, .{ 3, 3, 1 }, .{ 2, 0, 2 }, .{ 4, 2, 1 }, .{ 1, 4, 0 }, .{ 1, 4, 3 }, .{ 3, 0, 3 } };
const JH_FIRST_NUDGE: vec.Vec3 = .{ -2e-5, 0, -5e-6 };
const JH_SECOND = [_]vec.Vec3{ .{ 0, 2, 4 }, .{ 4, 3, 4 }, .{ 3, 2, 3 }, .{ 4, 3, 2 }, .{ 1, 2, 2 }, .{ 2, 0, 2 } };
const JH_SECOND_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const JH_SECOND_NUDGE: vec.Vec3 = .{ 0, 2e-3, -5e-6 };
const JH_BOX = [2]vec.Vec3{ .{ 0, 3, 0 }, .{ 2, 4, 4 } };
const JH_BOX_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const JH_BOX_NUDGE: vec.Vec3 = .{ 0, -2.000000005684342e-5, 2e-3 };
/// The box's shifts up in y: none (the find, d the tolerance and a band), a band up (d
/// the tolerance) and down (d the tolerance and two bands), 2e-13 and 1e-6 either way,
/// and 1e-5 down (d = 3e-5).
const JH_BOX_SHIFTS = [_]f64{ 0, 5.684342e-14, -5.684342e-14, 2e-13, -2e-13, 1e-6, -1e-6, -1e-5 };
/// `JH_BOX_SHIFTS`' outcomes in place, by `oracle.OPS`: d at the tolerance to rounding,
/// every operation refused `at_tolerance`; within it, the corner on the box's side, made;
/// beyond it by less than the zone, the union and the difference keeping a sliver of the
/// side under the corner (`sliver_face`), the intersection made; at 3e-5, made.
const JH_IN_PLACE = [JH_BOX_SHIFTS.len][3]?diagnostics.Code{
    .{ .at_tolerance, .at_tolerance, .at_tolerance },
    .{ .at_tolerance, .at_tolerance, .at_tolerance },
    .{ .sliver_face, null, .sliver_face },
    .{ null, null, null },
    .{ .sliver_face, null, .sliver_face },
    .{ null, null, null },
    .{ .sliver_face, null, .sliver_face },
    .{ null, null, null },
};
/// The most rings a find's sheet drawn as the chain fuzzer draws it has, and the most
/// points a ring of it (`ringsSheet`; the fuzzer's own most).
const CHAIN_MOST_RINGS = 3;
const CHAIN_MOST_POINTS = 8;

/// Find is (the locus session on 21e4f795, run 174608), as the chain fuzzer drew it: a
/// sheet of two rings meeting at (3, 4) (`IS_GROWN`, each point with the bulge of the arc to
/// the next, `IgPoint`) grown `IS_GROW` with square joins (the miter limit a denormal), its
/// side from (5, 1) to (3, 3) moved onto x + y = 6 − 2.83e-5; intersected with a ring through
/// (1, 1) twice (`IS_CUT`), whose arc about (1.5, −0.5) touches x + y = 6 at (4, 2). The
/// side cuts the arc 2e-5 inside its circle and the intersection keeps the lens between
/// them, 0.0229 long and `IS_LENS_ACROSS` across: past the zone, a face of the sheet, and
/// within the intersection tolerance, so its extrusion (`IS_HEIGHT`) laid its cap in its
/// flat side's plane by its arc.
const IS_GROWN = [_][]const IgPoint{
    &.{ .{ .p = .{ 5, 1 } }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 3, 3 } } },
    &.{ .{ .p = .{ 2, 1 } }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 5, 2 }, .bulge = -0.5, .ccw = true } },
};
const IS_CUT = [_][]const IgPoint{
    &.{ .{ .p = .{ 5, 0 }, .bulge = 1, .ccw = true }, .{ .p = .{ 1, 3 } }, .{ .p = .{ 1, 1 } }, .{ .p = .{ 2, 2 }, .bulge = -1, .ccw = true }, .{ .p = .{ 1, 1 } }, .{ .p = .{ 1, 2 } } },
};
const IS_GROW: f64 = 2e-5;
const IS_HEIGHT: f64 = 1;
/// The lens's arc's farthest from its side's plane, measured on the find's sheet.
const IS_LENS_ACROSS: f64 = 1.8535530082575136e-5;
const IS_LENS_CLOSE: f64 = 1e-12;
/// The family (`isLens`): a unit disc dipping under the top of `IS_SQUARE` by each of
/// `IS_THIN_DIPS` and `IS_WIDE_DIPS` zones, the two taken by each boolean either way round or the lens drawn as one ring of a
/// line and an arc, the inputs mirrored in x or y or not, turned by quarter turns (a quarter
/// puts the disc's seam, to +x of its centre, D7, inside the lens) and moved by
/// `IS_SHIFTS`. Within twice the zone (`IS_THIN_DIPS`, the find's 1.85 among them) every
/// boolean is refused and the drawn lens's extrusion too; past it, made and sound.
const IS_SQUARE = [_]Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 0 }, .{ -1, 0 } };
const IS_THIN_DIPS = [_]f64{ 1.6, 1.8535530082575136, 1.95 };
const IS_WIDE_DIPS = [_]f64{ 2.05, 2.5, 3, 3.9, 5 };
/// The family's dip at twice the zone, the limit of both rules, to rounding.
const IS_AT_DIP: f64 = 2;
const IS_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ 3e5, -3e5, 0 } };
/// The find's lens as the intersection kept it: the grown side's piece between its two
/// crossings with the arc, and the arc's circle (`IS_CUT`'s arc about (1.5, −0.5)).
const IS_LENS_ENDS = [2]Vec2{ .{ 3.991894255976973, 2.0080795475879487 }, .{ 4.008084708418593, 1.9918890616150668 } };
const IS_LENS_CENTRE: Vec2 = .{ 1.5, -0.5 };
const IS_LENS_RADIUS: f64 = 3.5355339059327378;
/// The two discs of find is's rule: apart by each of `IS_DISC_GAPS` zones (the first
/// `IS_DISC_NEAR` within twice the zone), or a disc of `IS_INNER_RADIUS` inside a unit one
/// that far from its rim, on the line of the big disc's seam (D7, to +x of its centre),
/// which quarter turns move off it.
const IS_DISC_GAPS = [_]f64{ 1.2, 1.6, 1.95, 2.05, 2.5, 4 };
const IS_DISC_NEAR = 3;
const IS_INNER_RADIUS: f64 = 0.5;
/// Find jf (the locus session on ac081269, run 111716), as the chain fuzzer drew it: a
/// sheet of three rings (`JF_FIRST`) united with one of two (`JF_SECOND`), shrunk
/// `JF_SHRINK` with round joins (the miter limit `JF_LIMIT`), its area `JF_AREA`. The
/// band's arc of the union about (−2, 4), the arc's offset about (1, 4) and a round join's
/// circle about (0, 3 − √3) cross pairwise 1.06 to 1.18 zones apart near (0.4854, 1.3879);
/// in place the band's map was walked with genus one and the shrunk sheet kept two pieces
/// outside the union, 21.03712 for 20.98763. The family moves the chain by each of
/// `JF_TURNS` (the overlay's failing frames lay within 11° of 0 and π; 0.3 clear of them)
/// and `JF_SHIFTS`, mirrored, the union either way round.
const JF_FIRST = [_][]const IgPoint{
    &.{ .{ .p = .{ 0, 1 }, .bulge = 1, .ccw = true }, .{ .p = .{ 3, 2 } }, .{ .p = .{ 1, 6 }, .bulge = -1 }, .{ .p = .{ 0, 1 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 4, 5 } }, .{ .p = .{ 0, 2 } } },
    &.{ .{ .p = .{ 1, 5 }, .bulge = -1, .ccw = true }, .{ .p = .{ 3, 3 }, .bulge = -0.5 }, .{ .p = .{ 1, 3 }, .bulge = 1 }, .{ .p = .{ 3, 1 } }, .{ .p = .{ 6, 1 } }, .{ .p = .{ 4, 3 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 4, 2 } } },
    &.{ .{ .p = .{ 1, 3 }, .bulge = -1, .ccw = true }, .{ .p = .{ 6, 2 }, .bulge = -0.5 }, .{ .p = .{ 0, 6 } }, .{ .p = .{ 6, 5 } }, .{ .p = .{ 6, 2 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 0, 0 } }, .{ .p = .{ 1, 6 }, .bulge = -0.5 }, .{ .p = .{ 4, 5 } } },
};
const JF_SECOND = [_][]const IgPoint{
    &.{ .{ .p = .{ 3, 5 } }, .{ .p = .{ 0, 1 } }, .{ .p = .{ 5, 6 } }, .{ .p = .{ 6, 6 } }, .{ .p = .{ 0, 5 } }, .{ .p = .{ 4, 1 }, .bulge = 1 }, .{ .p = .{ 3, 3 }, .bulge = -1, .ccw = true } },
    &.{ .{ .p = .{ 0, 5 } }, .{ .p = .{ 3, 4 }, .bulge = -1, .ccw = true }, .{ .p = .{ 1, 2 } }, .{ .p = .{ 6, 6 }, .bulge = -0.5 }, .{ .p = .{ 3, 0 } }, .{ .p = .{ 0, 3 } } },
};
const JF_SHRINK: f64 = -0.5;
const JF_LIMIT: f64 = 4;
const JF_AREA: f64 = 20.98763334750998;
const JF_TURNS = [_]f64{ 0, 0.1, 0.3, std.math.pi / 2.0, std.math.pi, 3.1 };
const JF_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ 0.5, -1, 0 }, .{ 1e3, -2e3, 0 } };
const JF_AREA_CLOSE: f64 = 1e-9;

/// Find it (the locus_solids session on 21e4f795, run 319416), as the solids fuzzer drew
/// it: (plate − plate) − hull. The first plate over `IT_PLATE` at zone `IT_PLATE_ZONE`,
/// turned `IT_TURN` about x through the grid's middle and nudged `IT_PLATE_NUDGE`; the
/// second over `IT_CUTTER` at that zone, nudged `IT_CUTTER_NUDGE`, leaving a sliver of the
/// first under its bottom, 4e-4 thick at its front and 5e-4 at its back; the hull of
/// `IT_HULL` (zone 1e-5) moved `IT_HULL_MOVE` and nudged `IT_HULL_NUDGE`, a hole through
/// the sliver. The family turns the first plate by each of `IT_TURNS` and lifts the
/// second's nudge by each of `IT_CUTTER_LIFTS` (the sliver thinner and thicker).
const IT_PLATE = [2]vec.Vec3{ .{ -98, -98, 0 }, .{ 102, 2, 3 } };
const IT_CUTTER = [2]vec.Vec3{ .{ -98, -98, 0 }, .{ 102, 2, 4 } };
const IT_PLATE_ZONE: f64 = 1e-4;
const IT_TURN: f64 = 1e-6;
const IT_PLATE_NUDGE: vec.Vec3 = .{ 0, 1e-4, -1.9999999855049283e-4 };
const IT_CUTTER_NUDGE: vec.Vec3 = .{ 0, 0, 1.9999999855049283e-4 };
const IT_HULL = [_]vec.Vec3{ .{ 0, 4, 1 }, .{ 4, 3, 3 }, .{ 3, 0, 4 }, .{ 0, 0, 4 }, .{ 4, 1, 3 }, .{ 2, 0, 0 }, .{ 4, 0, 0 }, .{ 4, 2, 4 } };
const IT_HULL_MOVE: vec.Vec3 = .{ 0, 0, -0.5 };
const IT_HULL_NUDGE: vec.Vec3 = .{ 5e-5, -5e-5, 0 };
const IT_TURNS = [_]f64{ IT_TURN, 1e-7, 1e-5 };
const IT_CUTTER_LIFTS = [_]f64{ 0, -5e-5, 5e-5, 1e-4 };

/// Find jg (the locus session on 40010b19, run 94300), as the chain fuzzer drew it: the
/// triangle `JG_RING` grown `JG_GROW` round (miter `JG_GROW_MITER`) and shrunk by
/// `JG_SHRINK` with miters (`JG_SHRINK_MITER`), its inradius 1: left is the triangle of
/// `JG_SMALL` (sides 6e-5, 8e-5, 1e-4), extruded `JG_HEIGHT`. The chain's query ray up
/// through it at `JG_RAY` passes its corner at (1.99998, 3.99996) 8.6e-6 off, 0.96e-6
/// outside its long side, within the zone of the corner's vertical edge from cap to cap.
const JG_RING = [_]Vec2{ .{ 5, 5 }, .{ 1, 5 }, .{ 1, 2 } };
const JG_GROW: f64 = 2e-5;
const JG_GROW_MITER: f64 = 1e-5;
const JG_SHRINK: f64 = -1;
const JG_SHRINK_MITER: f64 = 2;
const JG_HEIGHT: f64 = 2;
const JG_SMALL_AREA: f64 = 2.4e-9;
const JG_AREA_CLOSE: f64 = 1e-15;
const JG_RAY: Vec2 = .{ 1.9999873999999995, 3.99996435 };
/// The family: vertical rays at each side's ends and middle and horizontal ones along each
/// side at mid height, each `JG_ACROSS` zones across the side (negative outside), on
/// `JG_RING`'s prism and on the find's; within the zone the ray lies on the boundary.
const JG_ACROSS = [_]f64{ -1.5, -0.9, -0.5, 0, 0.5, 0.9, 1.5 };
/// How far past the prism a family's ray starts and ends.
const JG_REACH: f64 = 1;

/// Find jj (the locus session on 66ff8931, run 83393), as the chain fuzzer drew it: a sheet
/// of the two rings `JJ_RINGS` grown `JJ_GROW` with bevels (miter `JJ_MITER`), then hulled.
/// The grown sheet's arc about (3, 3) ended at its vertex (0, 5.00002), which the weld put
/// 8.906e-6 inside the circle; the bevel's end after it lay 4.571e-6 above that vertex
/// along the arc's end direction and 4.335e-6 under the circle's point there. The hull
/// ended the arc at the vertex, then ran to the bevel's end: a right turn of 10.4°, not
/// convex; fixed, its corner the arc's own end. Since find ky's review the sheet grown
/// `JJ_GROW` is refused at the tolerance: an edge of it 2.9e-18 longer than the minimum
/// feature size (the checker's edge-length rule, a verdict, D27). The hull is taken of the
/// rings grown `JJ_NEAR_GROW`, clear of that band.
const JJ_RINGS = [_][]const IgPoint{
    &.{ .{ .p = .{ 2, 5 } }, .{ .p = .{ 0, 5 }, .bulge = -1 }, .{ .p = .{ 5, 6 } }, .{ .p = .{ 0, 5 } }, .{ .p = .{ 2, 0 } } },
    &.{ .{ .p = .{ 2, 0 } }, .{ .p = .{ 3, 2 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 4, 2 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 0, 3 } }, .{ .p = .{ 2, 4 }, .bulge = -1 } },
};
const JJ_GROW: f64 = 2e-5;
const JJ_NEAR_GROW: f64 = 2.1e-5;
const JJ_MITER: f64 = 1e15;
/// The family round find la: `JJ_RINGS` offset by these, with each join, whole under every
/// move. The first is the find's (`JJ_NEAR_GROW`): a bevel's crossing midway between its two
/// corners to within 1.8e-11, a tie to rounding 3e5 out alone. How near each area is to the
/// one in place: a line three edges share (one of them 3 zones long, a miter's) stands up to
/// 0.4 zones off their vertices 3e5 out and 0.2 in place, the vertices the same, and the
/// area is the lines', 6.1e-6 apart at most; the zone along one unit.
const LA_OFFSETS = [_]f64{ JJ_NEAR_GROW, 1.9e-5, 2.05e-5, 2.2e-5, 2.5e-5, 3e-5, 1e-4, -2.1e-5, -2.5e-5, -3e-5, -1e-4 };
const LA_JOINS = [_]offset.Join{ .round, .miter, .bevel, .square };
const LA_AREA_CLOSE: f64 = 1e-5;
/// Find jk (the locus session), as the chain fuzzer drew it: the ring `JK_RING` grown
/// `JK_GROW` with mitres limited to `JK_MITER` (bevels), then hulled. The grown sheet's
/// corner `JK_CORNER` lies 2.084e-6 outside the circle of the arc about `JK_CENTRE` and
/// 0.0019° before the arc's range starts, 2.36e-5 from the arc's own end `JK_END` there:
/// no point of the arc. Bound to the whole circle, it lost the arc's directions and stood
/// above the arc's start alone, and the hull stepped down from it onto the arc, a right
/// turn of 5.07°. Its tangent lands 0.139° into the arc, at `JK_TANGENT`; the hull's area
/// is `JK_AREA`.
const JK_RING = [_][]const IgPoint{
    &.{ .{ .p = .{ 2, 6 } }, .{ .p = .{ 6, 2 } }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 5, 2 } }, .{ .p = .{ 1, 5 }, .bulge = -1 }, .{ .p = .{ 1, 6 } } },
};
const JK_GROW: f64 = 2e-5;
const JK_MITER: f64 = 1e-5;
const JK_CORNER: Vec2 = .{ 0.9999858393499343, 6.000017071067812 };
const JK_CENTRE: Vec2 = .{ 1.5, 5.5 };
const JK_END: Vec2 = .{ 0.9999706950749564, 5.999998978886382 };
const JK_TANGENT: Vec2 = .{ 0.9987747978347086, 5.998800141725732 };
const JK_AREA: f64 = 6.142970527939615;
/// How near the hull's corners lie to `JK_CORNER` and `JK_TANGENT`: the rounding at 6.
const JK_CORNER_CLOSE: f64 = 1e-12;
/// Find kd (the locus session on 69e5705e, run 10884), as the chain fuzzer drew it: a
/// sheet of the three rings `KD_RINGS` grown `KD_GROW` with mitres limited to `KD_MITER`
/// (squares), then hulled. The grown sheet's circle about `KD_CENTRE` holds two chains of
/// arcs 2.9e-5 apart, a line across the gap: the first ends at `KD_CORNER`, 1.34e-6
/// outside the circle, the second starts at `KD_START`, 7.5e-7 inside it. The corner lost
/// the whole circle's directions, the second chain's too, and stood above the gap alone:
/// where the second chain began the hull stepped down onto the circle, a right turn of
/// 2.6°. Its tangent to the second chain lands 0.062° past the chain's start, at
/// `KD_TANGENT`; the hull's area is `KD_AREA`.
const KD_RINGS = [_][]const IgPoint{
    &.{ .{ .p = .{ 3, 6 } }, .{ .p = .{ 6, 5 }, .bulge = -1, .ccw = true }, .{ .p = .{ 1, 1 } } },
    &.{ .{ .p = .{ 3, 6 } }, .{ .p = .{ 4, 4 }, .bulge = 1 }, .{ .p = .{ 3, 1 } }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 0, 6 } } },
    &.{ .{ .p = .{ 5, 5 } }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 3, 3 } }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 3, 6 } }, .{ .p = .{ 5, 4 } }, .{ .p = .{ 6, 1 } } },
};
const KD_GROW: f64 = 2e-5;
const KD_MITER: f64 = 1e-5;
const KD_CENTRE: Vec2 = .{ 5, 2 };
const KD_RADIUS: f64 = 2.23608797749979;
const KD_CORNER: Vec2 = .{ 5.999997050209582, -2.5334480829463906e-5 };
const KD_START: Vec2 = .{ 6.000022438024828, -1.0301861951020204e-5 };
const KD_TANGENT: Vec2 = .{ 6.002185993373096, 0.00107211790773154 };
const KD_AREA: f64 = 77.19159827462427;
/// How near the hull's corners lie to `KD_CORNER` and `KD_TANGENT`: the rounding at 7.
const KD_CORNER_CLOSE: f64 = 1e-12;

/// Find ji (the locus_solids session on 66ff8931, run 107197), as the solids fuzzer drew
/// it: ((wall ∪ hull) ∪ wall) with the box, either way round. The first wall with a gap
/// of `JI_FIRST_XSECTS` intersection tolerances about `JI_FIRST_AT` across `JI_FIRST_LO`
/// to `JI_FIRST_HI`, turned `JI_FIRST_TURN` about y, moved `JI_FIRST_MOVE`; the hull of
/// `JI_HULL` turned `JI_HULL_TURN` about x, moved `JI_HULL_MOVE`, nudged `JI_HULL_NUDGE`;
/// the second wall about `JI_SECOND_AT` across `JI_SECOND_LO` to `JI_SECOND_HI`, nudged
/// `JI_SECOND_NUDGE`; the box over `JI_BOX` moved `JI_BOX_MOVE`, nudged `JI_BOX_NUDGE`.
/// The box's top, 2e-5 under the first wall's, meets it at an edge on the wall's line,
/// the two planes 1e-6 rad apart, and the union's void has a face in the box's top's plane
/// past that face's far edges.
const JI_FIRST_AT: vec.Vec3 = .{ 2, 1, 2 };
const JI_FIRST_LO: vec.Vec3 = .{ 3, 1, 1 };
const JI_FIRST_HI: vec.Vec3 = .{ 4, 3, 2 };
const JI_FIRST_XSECTS: f64 = 2.5;
const JI_FIRST_TURN: f64 = 1e-6;
const JI_FIRST_MOVE: vec.Vec3 = .{ -0.5, 0, -1e-15 };
const JI_HULL = [_]vec.Vec3{ .{ 1, 4, 3 }, .{ 4, 3, 4 }, .{ 0, 0, 1 }, .{ 0, 3, 2 }, .{ 0, 0, 1 }, .{ 1, 4, 4 }, .{ 4, 2, 1 }, .{ 1, 3, 3 } };
const JI_HULL_TURN: f64 = 0.014142253476507214;
const JI_HULL_MOVE: vec.Vec3 = .{ -0.5, 0, 1 };
const JI_HULL_NUDGE: vec.Vec3 = .{ 0, -1.9999999928546637e-5, 0 };
const JI_SECOND_AT: vec.Vec3 = .{ 4, 4, 2 };
const JI_SECOND_LO: vec.Vec3 = .{ 3, 2, 1 };
const JI_SECOND_HI: vec.Vec3 = .{ 4, 4, 4 };
const JI_SECOND_NUDGE: vec.Vec3 = .{ -2.0000000056843776e-5, -1.9999999943156227e-5, -2e-3 };
const JI_BOX = [2]vec.Vec3{ .{ 1, 2, 1 }, .{ 3, 4, 2 } };
const JI_BOX_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const JI_BOX_NUDGE: vec.Vec3 = .{ 2e-5, 0, -1.999999995026201e-5 };
/// The family (`jiStep`): a low box and a high one over its edge, the high top lifted
/// each of `JI_STEP_LIFTS` over the low top's plane and turned each of `JI_STEP_TURNS`
/// about y through `JI_STEP_HINGE`, and a tower on the low top; `JI_STEP_POINTS` on the
/// low top's plane, in the tower's footprint (inside) and in the top.
const JI_STEP_LOW = [2]vec.Vec3{ .{ 0, 0, 0 }, .{ 2, 2, 1 } };
const JI_STEP_HIGH = [2]vec.Vec3{ .{ -2, 0, 0.25 }, .{ 0.5, 2, 1 } };
const JI_STEP_TOWER = [2]vec.Vec3{ .{ 1, 0.5, 0.5 }, .{ 1.5, 1.5, 2 } };
const JI_STEP_HINGE: vec.Vec3 = .{ 0.5, 1, 1 };
const JI_STEP_LIFTS = [_]f64{ 1.99e-5, 1.5e-5 };
const JI_STEP_TURNS = [_]f64{ 1e-6, -1e-6, 1e-7, 4e-6 };
const JI_STEP_POINTS = [_]vec.Vec3{ .{ 1.25, 1, 1 }, .{ 1.9, 0.25, 1 } };
/// How far over the low top's plane the family's points stand, in zones.
const JI_STEP_ZONES = [_]f64{ -5, 0, 5 };

/// Find jl (the locus_solids nightly on 1b7e0007), as the solids fuzzer drew it: the hull
/// of `JL_HULL` nudged `JL_HULL_NUDGE` ∪ the box over `JL_BOX` turned `JL_BOX_TURN` about
/// y, moved `JL_BOX_MOVE` and nudged `JL_BOX_NUDGE`. The hull's corner (1, 1, 1), nudged,
/// lies 2.5e-5 inside the box's side x = 1 and within the zone of its bottom; the hull's
/// bottom face, 35° off the box's, cuts a triangle of 2.9e-5 to 4.2e-5 sides off it, a
/// twin pair on two planes, which hold it 6.124e-6 and 6.000e-6 off at its farthest corner
/// and 1.225e-6 and 1.333e-6 at its centroid: within the largest band (1.42e-7) both. The
/// family shifts the box in x by each of `JL_BOX_SHIFTS` (the planes' farthest corners
/// apart by 1.24e-7 less about 0.31 of the shift), refused or made in place as
/// `JL_IN_PLACE` says.
const JL_HULL = [_]vec.Vec3{ .{ 0, 2, 2 }, .{ 1, 1, 1 }, .{ 1, 0, 3 }, .{ 0, 0, 1 } };
const JL_HULL_NUDGE: vec.Vec3 = .{ 2e-5, -1e-5, -5e-6 };
const JL_BOX = [2]vec.Vec3{ .{ 1, 1, 1 }, .{ 2, 4, 4 } };
const JL_BOX_TURN: f64 = 1e-6;
const JL_BOX_MOVE: vec.Vec3 = .{ 0, -0.5, 0 };
const JL_BOX_NUDGE: vec.Vec3 = .{ -5e-6, 0, 0 };
/// The box's shifts in x: none (the find, farthest corners 1.24e-7 apart, the centroid
/// tied too), −2e-8 and −5e-8 (1.30e-7 and 1.39e-7, still tied both ways), 5e-7 and
/// 8e-7 (farthest corners −2.9e-8 and −1.21e-7 apart, tied, the inner plane at the
/// centroid the box's), −1e-7 (1.55e-7, just past the band, the box's plane nearer),
/// 1e-6 (−1.82e-7, just past it the other way, the hull's plane nearer) and −1e-6
/// (4.30e-7).
const JL_BOX_SHIFTS = [_]f64{ 0, -2e-8, -5e-8, 5e-7, 8e-7, -1e-7, 1e-6, -1e-6 };
/// `JL_BOX_SHIFTS`' outcomes in place, by `oracle.OPS`: tied but by the operands' order,
/// the union and the intersection, which keep the triangle, refused `at_tolerance` and the
/// difference, which drops both copies, made; told apart, all made, but the intersection
/// with the box's copy kept, whose piece of the hull's corner is a sliver (`sliver_face`).
const JL_IN_PLACE = [JL_BOX_SHIFTS.len][3]?diagnostics.Code{
    .{ .at_tolerance, .at_tolerance, null },
    .{ .at_tolerance, .at_tolerance, null },
    .{ .at_tolerance, .at_tolerance, null },
    .{ null, .sliver_face, null },
    .{ null, .sliver_face, null },
    .{ null, .sliver_face, null },
    .{ null, null, null },
    .{ null, null, null },
};
/// Find kb's chain (the locus_solids session on aef0aa4f, run 305626): the hull, then three
/// walls (`GapShape.wall`, their gaps in intersection tolerances), each turned about y
/// through the grid's middle by its turn, moved and nudged as drawn: hull ∪ first ∪ second,
/// and the third.
const KB_HULL = [_]vec.Vec3{ .{ 3, 2, 0 }, .{ 2, 2, 0 }, .{ 2, 4, 4 }, .{ 4, 2, 4 }, .{ 2, 4, 1 }, .{ 4, 2, 2 }, .{ 1, 1, 3 }, .{ 3, 2, 2 } };
const KB_HULL_NUDGE: vec.Vec3 = .{ -2.000000005684342e-5, 2e-3, -1.9999999943156583e-5 };
const KB_WALLS = [3]struct { at: vec.Vec3, lo: vec.Vec3, hi: vec.Vec3, xsects: f64, turn: f64, move: vec.Vec3, nudge: vec.Vec3 }{
    .{ .at = .{ 3, 3, 3 }, .lo = .{ 3, 1, 0 }, .hi = .{ 4, 3, 3 }, .xsects = 3, .turn = std.math.pi / 2.0, .move = vec.ZERO3, .nudge = .{ 2e-5, -2e-3, 0 } },
    .{ .at = .{ 2, 3, 2 }, .lo = .{ 3, 0, 1 }, .hi = .{ 4, 3, 4 }, .xsects = 3, .turn = 1e-9, .move = .{ 0, 0.5, 0 }, .nudge = .{ 5e-6, 0, -1.9999999943156583e-5 } },
    .{ .at = .{ 2, 3, 1 }, .lo = .{ 3, 3, 2 }, .hi = .{ 4, 4, 4 }, .xsects = 2.1, .turn = 0, .move = .{ -0.5, 0, -1 }, .nudge = .{ 0, -2e-3, 0 } },
};
/// The third wall's shifts in z: none (the find, its bottom a step 3e-5 over the second
/// wall's top beside it, refused), down 1e-6 (a step of 2.9e-5, refused alike), up 1e-6
/// (a piece of an edge shorter than the tolerance, `edge_too_short`), down 2e-5 (a step
/// of 1e-5, within the tolerance, made) and up 7e-5 (1e-4, past twice it, made).
const KB_WALL_SHIFTS = [_]f64{ 0, -1e-6, 1e-6, -2e-5, 7e-5 };
/// The renumbering seeds of find kb's family (`test_renumber.renumberedChecked`).
const KB_SEEDS = [_]u64{ 1, 2, 3 };

/// Find ki (the locus_solids session on 69e5705e, run 367014), its last step as the solids
/// fuzzer drew it without the chain's first hull, which plays no part: the wall `KI_WALL`
/// (at, from, to; a gap of `KI_GAP_XSECTS`) turned `KI_WALL_TURN` about z and nudged
/// `KI_WALL_NUDGE` ∪ the hull of `KI_HULL` turned `KI_HULL_TURN` about `KI_HULL_AXIS`,
/// scaled `KI_HULL_SCALE` and nudged `KI_HULL_NUDGE`, then that union with the plate
/// `KI_PLATE` (a gap of `KI_GAP_XSECTS`) moved `KI_PLATE_MOVE` and nudged
/// `KI_PLATE_NUDGE`. The hull's corner from (2, 2, 2) lies on the wall's top, 1.1e-4 in
/// from its front edge, and the hull's edge from it down to that front edge lies in the
/// top's plane: the union keeps it twice, as a slit of the top and as the hull's edge,
/// the two solids touching along it. The hull's bottom face leaves it 0.0034 rad under
/// the top's plane about it, within the angular tolerance, and crosses that plane past
/// the wall's front.
const KI_GAP_XSECTS: f64 = 2.1;
const KI_WALL = [3]vec.Vec3{ .{ 3, 0, 0 }, .{ 1, 1, 0 }, .{ 2, 4, 2 } };
const KI_WALL_TURN: f64 = TURN_AT_ANGLE;
const KI_WALL_NUDGE: vec.Vec3 = .{ 2e-3, -2.0000000057041548e-5, 2e-5 };
const KI_HULL = [_]vec.Vec3{ .{ 3, 1, 2 }, .{ 3, 1, 2 }, .{ 2, 2, 4 }, .{ 2, 2, 2 }, .{ 1, 2, 2 }, .{ 3, 4, 4 }, .{ 3, 0, 2 } };
const KI_HULL_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const KI_HULL_TURN: f64 = TURN_AT_ANGLE;
const KI_HULL_SCALE: vec.Vec3 = .{ 1, 0.5, 1 };
const KI_HULL_NUDGE: vec.Vec3 = .{ 2e-3, -1e-5, 1.9999999943156075e-5 };
const KI_PLATE = [3]vec.Vec3{ .{ 3, 2, 1 }, .{ 3, 1, 0 }, .{ 4, 4, 2 } };
const KI_PLATE_MOVE: vec.Vec3 = .{ -0.5, 0, 0 };
const KI_PLATE_NUDGE: vec.Vec3 = .{ 0, -1e-5, 1e-5 };
/// A box far from find ki's union, which shares no point with it.
const KI_FAR = [2]vec.Vec3{ .{ 10, 10, 10 }, .{ 11, 11, 11 } };
/// Find ki's family: the hull's shift added to its nudge, with the step's outcome in place
/// (null for every operation made). The corner on the top (the find), 5e-6 and 1e-5 over
/// and under it (within the tolerance, the solids touching along the edge), 3e-5 over and
/// under it (past the tolerance: a gap and an overlap under the minimum feature size,
/// refused), 5e-5 nearer the top's front edge and 2e-4 farther in from it, 1e-5 past it
/// (the edge's end on the front edge), and 1e-3 along it.
const KI_CASES = [_]struct { shift: vec.Vec3, refused: ?diagnostics.Code }{
    .{ .shift = .{ 0, 0, 0 }, .refused = null },
    .{ .shift = .{ 0, 0, 5e-6 }, .refused = null },
    .{ .shift = .{ 0, 0, -5e-6 }, .refused = null },
    .{ .shift = .{ 0, 0, 1e-5 }, .refused = null },
    .{ .shift = .{ 0, 0, -1e-5 }, .refused = null },
    .{ .shift = .{ 0, 0, 3e-5 }, .refused = .below_feature_size },
    .{ .shift = .{ 0, 0, -3e-5 }, .refused = .below_feature_size },
    .{ .shift = .{ 0, -5e-5, 0 }, .refused = null },
    .{ .shift = .{ 0, 2e-4, 0 }, .refused = null },
    .{ .shift = .{ 0, -1.2e-4, 0 }, .refused = null },
    .{ .shift = .{ 1e-3, 0, 0 }, .refused = null },
};
/// The review of find ki's first commit: the block `KI_BLOCK` (from, to) less the prism
/// over the notch's bottom line `KI_NOTCH_LINE` (its ends) opening `KI_NOTCH_HALF` either
/// side at `KI_NOTCH_TOP` over the line: a V-notch whose two sides, one edge of the
/// block at its bottom, lie 0.005 rad off vertical, 0.01 apart, within the angular
/// tolerance (a crack: the block's material outside both, the empty sliver between).
/// With it, the prism on the same line whose faces fan out `KI_FAN` across and up (or
/// down) from it, 45° to 135° about the line: up, holding the notch, the intersection is
/// two lumps touching along the line; down, the difference leaves the notch's bottom a
/// line the block touches itself along.
const KI_BLOCK = [2]vec.Vec3{ .{ 0, 0, 0 }, .{ 4, 2, 2 } };
const KI_NOTCH_LINE = [2]vec.Vec3{ .{ 2, -1, 1 }, .{ 2, 3, 1 } };
const KI_NOTCH_TOP: f64 = 1.5;
const KI_NOTCH_HALF: f64 = 0.005 * KI_NOTCH_TOP;
const KI_FAN: f64 = 0.5;

/// Find ka (the locus_solids session on aef0aa4f, run 306037), as the solids fuzzer drew
/// its last step: the wall `KA_WALL` (a gap of `KA_GAP_XSECTS`) moved `KA_WALL_MOVE` and
/// nudged `KA_WALL_NUDGE` ∪ the hull of `KA_HULL` moved `KA_HULL_MOVE` and nudged
/// `KA_HULL_NUDGE`, then with the wall `KA_SECOND` turned `KA_SECOND_TURN` about z, moved
/// `KA_SECOND_MOVE` and nudged `KA_SECOND_NUDGE`. The hull's corner (2.5, 2e-5, 0.5) merges
/// onto the first wall's bottom front edge 1.5e-5 off it, a vertex of the union's front face
/// (y = 5e-6) 1.5e-5 off that face's plane and 3e-5 off the second wall's front (y = -1e-5),
/// its foot there exactly on the second wall's bottom edge.
const KA_GAP_XSECTS: f64 = 2.1;
const KA_WALL = [3]vec.Vec3{ .{ 3, 1, 1 }, .{ 0, 0, 1 }, .{ 3, 4, 3 } };
const KA_WALL_MOVE: vec.Vec3 = .{ 0, 1e-15, -0.5 };
const KA_WALL_NUDGE: vec.Vec3 = .{ 5e-6, 5e-6, 0 };
const KA_HULL = [_]vec.Vec3{ .{ 3, 3, 0 }, .{ 2, 4, 4 }, .{ 3, 0, 1 }, .{ 1, 0, 1 }, .{ 3, 4, 1 }, .{ 2, 0, 1 }, .{ 2, 3, 2 }, .{ 1, 1, 1 } };
const KA_HULL_MOVE: vec.Vec3 = .{ -0.5, 0, -0.5 };
const KA_HULL_NUDGE: vec.Vec3 = .{ 0, 1.9999999943156583e-5, 0 };
const KA_SECOND = [3]vec.Vec3{ .{ 3, 1, 4 }, .{ 0, 1, 1 }, .{ 2, 4, 3 } };
const KA_SECOND_TURN: f64 = std.math.pi;
const KA_SECOND_MOVE: vec.Vec3 = .{ 0, 0, -0.5 };
const KA_SECOND_NUDGE: vec.Vec3 = .{ -2.0000000042632566e-5, -1e-5, 0 };
/// The family's moves of the hull, added to its nudge: in y, the corner off the second
/// wall's front by 3e-5 (the find), 2.5e-5 and 1.5e-5 (within its reach), its foot on the
/// second wall's bottom edge; in z, the foot 5e-6 inside the second wall's front or 5e-6
/// below it, outside.
const KA_HULL_SHIFTS = [_]vec.Vec3{ .{ 0, 0, 0 }, .{ 0, -5e-6, 0 }, .{ 0, -1.5e-5, 0 }, .{ 0, 0, 5e-6 }, .{ 0, 0, -5e-6 }, .{ 0, -5e-6, 5e-6 } };
/// `KA_HULL_SHIFTS`' outcomes in place, every operation alike: refused
/// (`below_feature_size`) where the corner lies beyond reach of the second wall's front with
/// its foot within reach of that front's region (on its edge, 5e-6 inside or outside it),
/// made where it is within reach.
const KA_REFUSED_IN_PLACE = [KA_HULL_SHIFTS.len]bool{ true, true, false, true, true, true };
/// The renumberings' seeds (`test_renumber.renumberedChecked`) each case is asked again by.
const KA_RENUMBER_SEEDS = [_]u64{ 1, 2, 3 };

/// Find kg (the locus_solids smoke on 82c419e4, run 6822), as the solids fuzzer drew it: the
/// plate `KG_PLATE` (a gap of `KG_GAP_XSECTS`) moved `KG_PLATE_MOVE` and nudged
/// `KG_PLATE_NUDGE` ∪ the hull of `KG_HULL` scaled `KG_HULL_SCALE` and nudged
/// `KG_HULL_NUDGE`. The hull's corner (-2e-5, 3.99999, 1.000005) lies 3e-5 past the plate's
/// end (x = 1e-5) and 1e-5 inside its side (y = 3.99998), halfway up its 4.2e-5: the tip of
/// the hull's face there crosses the plate's corner edge, whose ends merge onto the tip's
/// two edges, one 1.7e-5 outside its edge in the face's plane.
const KG_GAP_XSECTS: f64 = 2.1;
const KG_PLATE = [3]vec.Vec3{ .{ 0, 4, 2 }, .{ 0, 3, 2 }, .{ 4, 4, 3 } };
const KG_PLATE_MOVE: vec.Vec3 = .{ 0, 0, -1 };
const KG_PLATE_NUDGE: vec.Vec3 = .{ 1e-5, -2.000000005684342e-5, 0 };
const KG_HULL = [_]vec.Vec3{ .{ 2, 0, 4 }, .{ 1, 2, 2 }, .{ 2, 3, 2 }, .{ 2, 1, 0 }, .{ 0, 2, 3 }, .{ 4, 0, 1 }, .{ 2, 3, 1 }, .{ 0, 2, 2 } };
const KG_HULL_SCALE: vec.Vec3 = .{ 2, 2, 0.5 };
const KG_HULL_NUDGE: vec.Vec3 = .{ -1.9999999886313164e-5, -1e-5, 5e-6 };
/// Find kg's family: the plate's gap (`GAP_XSECTS`, 2.1 the find's: 4.2e-5 thick, twice
/// the tolerance and a tenth) and the hull's shift added to its nudge, with the union's
/// outcome in place (null for made). The corner 3e-5 past the plate's end (the find), 2.5e-5
/// (the find's neighbour, which failed alike), 3.5e-5 and 4e-5 (twice the tolerance) past
/// it, 5e-6 across either way, and with the plate thinner (1.9, below twice the tolerance)
/// and thicker (2.5); last, 5e-5 past the end and 5e-6 across, every operation made.
const KG_CASES = [_]struct { xsects: f64, shift: vec.Vec3, union_refused: ?diagnostics.Code }{
    .{ .xsects = 2.1, .shift = .{ 0, 0, 0 }, .union_refused = .sliver_face },
    .{ .xsects = 2.1, .shift = .{ 5e-6, 0, 0 }, .union_refused = .sliver_face },
    .{ .xsects = 2.1, .shift = .{ -5e-6, 0, 0 }, .union_refused = .edge_too_short },
    .{ .xsects = 2.1, .shift = .{ -1e-5, 0, 0 }, .union_refused = .sliver_face },
    .{ .xsects = 2.1, .shift = .{ 0, 5e-6, 0 }, .union_refused = .sliver_face },
    .{ .xsects = 2.1, .shift = .{ 0, -5e-6, 0 }, .union_refused = .edge_too_short },
    .{ .xsects = 1.9, .shift = .{ 0, 0, 0 }, .union_refused = .below_feature_size },
    .{ .xsects = 2.5, .shift = .{ 0, 0, 0 }, .union_refused = .edge_too_short },
    .{ .xsects = 2.1, .shift = .{ -2e-5, 5e-6, 0 }, .union_refused = null },
};
/// Find kg's narrow tips: the hull scaled `x_scale` in x (2 the find's), which narrows its
/// faces' tips at the corner (their half-angle in plan atan(1 / `x_scale`), the corner
/// itself unmoved), and shifted `shift` more, with each operation's outcome in place (null
/// for made). Where the plate's corner edge crosses the tip, `past` from the corner (3e-5
/// less the shift in x), the tip is 2·`past`/`x_scale` wide in plan: under twice the
/// merged vertices' reach (2e-5), the merged vertices on its two edges may cross over and
/// the loop through them fold. Such a tip is refused before any chord across it is read
/// (`edge_too_short`, `below_feature_size`); a wider one has its chord read by
/// `pave.Filler.ringHolds`. Probed 2026-12-16, the corner 2e-5 to 7e-5 past and shifted
/// -1.5e-5 to 1e-5 across, x scale 3 to 8 under every move and 1.5 to 3.5 in place: none
/// failed, and no loop `ringHolds` read was folded.
const KG_TIP_CASES = [_]struct { x_scale: f64, shift: vec.Vec3, refused: [3]?diagnostics.Code }{
    // 2e-5 wide (3e-5 past), 1.5e-5, 1e-5 (its middle on the corner) and 1.5e-5 6e-5
    // past: refused
    .{ .x_scale = 3, .shift = .{ 0, 0, 0 }, .refused = .{ .edge_too_short, .edge_too_short, .edge_too_short } },
    .{ .x_scale = 4, .shift = .{ 0, 0, 0 }, .refused = .{ .edge_too_short, .edge_too_short, .edge_too_short } },
    .{ .x_scale = 6, .shift = .{ 0, -1e-5, 0 }, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
    .{ .x_scale = 8, .shift = .{ -3e-5, 0, 0 }, .refused = .{ .edge_too_short, .edge_too_short, .edge_too_short } },
    // 2.4e-5 to 4.7e-5 wide: the union's tip a sliver (twice the intersection's too),
    // the widest made
    .{ .x_scale = 2.5, .shift = .{ 0, 0, 0 }, .refused = .{ .sliver_face, null, null } },
    .{ .x_scale = 2.75, .shift = .{ -5e-6, 0, 0 }, .refused = .{ .sliver_face, null, null } },
    .{ .x_scale = 3, .shift = .{ -1e-5, 0, 0 }, .refused = .{ .sliver_face, null, null } },
    .{ .x_scale = 3, .shift = .{ -3e-5, 5e-6, 0 }, .refused = .{ .sliver_face, .sliver_face, null } },
    .{ .x_scale = 3.5, .shift = .{ -3e-5, 0, 0 }, .refused = .{ .sliver_face, .sliver_face, null } },
    .{ .x_scale = 3, .shift = .{ -4e-5, 0, 0 }, .refused = .{ null, null, null } },
};
/// The folded merged loops probe (the M5 entry gate, 2026-12-22): how kg's hull is
/// reshaped about its corner before the moves (`kgShapedOperands`): sheared in plan (y by
/// x, or x by y), turned about z, or tilted about x or y.
const KgShape = enum { shear_y, shear_x, turn, tilt_x, tilt_y };
/// The probe's kg tips beyond `KG_TIP_CASES`' one shape: the hull scaled `x_scale` in x,
/// shifted `shift` and reshaped `shape` by `by` (the shear's factor, or the angle in rad)
/// about its corner, each operation's outcome in place (null for made). Each has chords
/// across the tip read by `pave.Filler.ringHolds`, its merged vertices off the face's
/// own edges.
/// The third shifted 5e-8 across from where its probe drew it: there two edges lay 6.2e-9
/// inside the tolerance, past D27's band 3e5 out at the largest coordinate (4.3e-9) and
/// within it at the length (7.4e-9, find lg), refused there before the loops were read.
const KG_SHAPED_TIPS = [_]struct { shape: KgShape, by: f64, x_scale: f64, shift: vec.Vec3, refused: [3]?diagnostics.Code }{
    .{ .shape = .shear_y, .by = -0.6, .x_scale = 1.5, .shift = .{ -1e-5, -1e-5, 0 }, .refused = .{ null, null, null } },
    .{ .shape = .shear_x, .by = -0.3, .x_scale = 3, .shift = .{ -3e-5, 0, 0 }, .refused = .{ .sliver_face, .sliver_face, null } },
    .{ .shape = .turn, .by = -0.6, .x_scale = 2.5, .shift = .{ -1e-5, 5e-8, 0 }, .refused = .{ null, null, .sliver_face } },
    .{ .shape = .turn, .by = -0.3, .x_scale = 4, .shift = .{ -3e-5, -1e-5, 0 }, .refused = .{ .sliver_face, null, null } },
    .{ .shape = .tilt_x, .by = 0.15, .x_scale = 2, .shift = .{ -3e-5, 1e-5, 0 }, .refused = .{ null, null, null } },
    .{ .shape = .tilt_y, .by = 0.3, .x_scale = 2.5, .shift = .{ 0, 1e-5, 0 }, .refused = .{ .sliver_face, .sliver_face, .sliver_face } },
    .{ .shape = .shear_y, .by = 0.6, .x_scale = 2, .shift = .{ -1e-5, -1e-5, 0 }, .refused = .{ .at_tolerance, .at_tolerance, .at_tolerance } },
    .{ .shape = .tilt_y, .by = -0.15, .x_scale = 2.5, .shift = .{ -3e-5, 1e-5, 0 }, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
};
/// A block of a face's merged loops in the face's plane (`mergedFold`): its merged
/// vertices and their points.
const MergedBlock = struct { ends: [2]u32, at: [2]Vec2 };
/// The runs of the paves `expectLoopsUnfolded` checks the loops of: either way round and
/// renumbered by each of `KA_RENUMBER_SEEDS`.
const LOOP_RUNS = 2 + KA_RENUMBER_SEEDS.len;
const FOLD_PLATE_SIDE: f64 = 2;
const FoldTip = struct { tilt: f64, skew: f64, depth: f64, chord: f64, thick: f64, lift: f64, yaw: f64 };
/// The probe's oblique tips (`foldTipOperands`): a wedge's face in the plane x = 0, its tip
/// pointing into a plate through that plane, the plate's side y = `FOLD_PLATE_SIDE`
/// crossing the tip on a chord `chord` long. The tip's axis is tilted `tilt` (rad) from
/// -y toward +z, so the chord crosses it obliquely, and its two edges leave the axis at
/// (1 ± `skew`) times the half-angle the chord sets; the tip lies `depth` along its axis
/// past the plate's side. The plate is `thick` thick, its middle `lift` above the chord's,
/// so each of the chord's ends (the tip's edges crossing the side) lies within the merged
/// vertices' reach (2e-5) of a corner edge of the plate along the side: from on it to
/// 1.75e-5 from it. The wedge is turned `yaw` about the line x = 0, y = `FOLD_PLATE_SIDE`
/// (its face off the plate's normal). At a tilt of 1.25 the tip is 0.32 of the chord wide
/// across: a chord longer than the intersection tolerance across a tip narrower than
/// twice the merged vertices' reach. The cases at a tilt of 0 are controls, crossed
/// straight across. Each operation's outcome in place (null for made). The tip's
/// half-angle is found for the chord (`foldTipOperands`), each edge's tilt kept under a
/// right angle (`foldTipLimit`).
const FOLD_TIPS = [_]struct { tip: FoldTip, refused: [3]?diagnostics.Code }{
    .{ .tip = .{ .tilt = 1.25, .skew = 0, .depth = 1e-3, .chord = 7.5e-5, .thick = 6e-5, .lift = 0, .yaw = 0 }, .refused = .{ null, .sliver_face, null } },
    .{ .tip = .{ .tilt = 1.25, .skew = 0.6, .depth = 1e-3, .chord = 8.5e-5, .thick = 6e-5, .lift = 0, .yaw = 0.3 }, .refused = .{ null, null, null } },
    .{ .tip = .{ .tilt = 1, .skew = 0, .depth = 1e-3, .chord = 4.2e-5, .thick = 4.2e-5, .lift = 0, .yaw = 0.3 }, .refused = .{ null, .sliver_face, .sliver_face } },
    .{ .tip = .{ .tilt = 1, .skew = 0.6, .depth = 1e-3, .chord = 4.7e-5, .thick = 4.2e-5, .lift = 0, .yaw = 0 }, .refused = .{ null, .sliver_face, null } },
    .{ .tip = .{ .tilt = 0.5, .skew = 0, .depth = 1e-4, .chord = 3.7e-5, .thick = 4.2e-5, .lift = -1e-5, .yaw = 0.3 }, .refused = .{ null, null, null } },
    .{ .tip = .{ .tilt = 0.5, .skew = 0, .depth = 1e-4, .chord = 2.7e-5, .thick = 4.2e-5, .lift = -1e-5, .yaw = 0.3 }, .refused = .{ .sliver_face, .sliver_face, .sliver_face } },
    .{ .tip = .{ .tilt = 0, .skew = 0, .depth = 1e-3, .chord = 2.7e-5, .thick = 4.2e-5, .lift = -1e-5, .yaw = 0.3 }, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
    .{ .tip = .{ .tilt = 0, .skew = 0.6, .depth = 1e-4, .chord = 3.5e-5, .thick = 6e-5, .lift = -5e-6, .yaw = 0.3 }, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
};

/// Find kj (the locus_solids session on 0a049116, run 191684), as the solids fuzzer drew
/// it, at the zone of 1e-5: ((A ∪ W) ∪ H) with D. A, the box `KJ_A` moved `KJ_A_MOVE`
/// and nudged `KJ_A_NUDGE`; W, the wall `KJ_WALL` (at, from, to; a gap of
/// `KJ_GAP_XSECTS`) nudged `KJ_WALL_NUDGE`; H, the hull of `KJ_HULL` moved `KJ_HULL_MOVE`
/// and nudged `KJ_HULL_NUDGE`; D, the box `KJ_D` nudged `KJ_D_NUDGE`. The union's face
/// between A's top and W's side is a sliver 6e-5 wide from (2.99998, 2.998, 3) to
/// (3.00004, 3.998, 3.000005), its two long sides 6e-5 rad apart, and D's top edge leaves
/// the sliver's corner (2.99998, 3.998, 3) along one of them for 2e-3 past it, within the
/// tolerance of the sliver's plane and of the face under it, which faces apart.
const KJ_A = [2]vec.Vec3{ .{ 2, 1, 1 }, .{ 3, 4, 3 } };
const KJ_A_MOVE: vec.Vec3 = .{ 0, -1e-15, 0 };
const KJ_A_NUDGE: vec.Vec3 = .{ -2.000000005684342e-5, 0, -5e-6 };
const KJ_GAP_XSECTS: f64 = 3;
const KJ_WALL = [3]vec.Vec3{ .{ 3, 4, 4 }, .{ 2, 3, 3 }, .{ 3, 4, 4 } };
const KJ_WALL_NUDGE: vec.Vec3 = .{ 1e-5, -2e-3, 5e-6 };
const KJ_HULL = [_]vec.Vec3{ .{ 0, 2, 4 }, .{ 3, 0, 0 }, .{ 1, 3, 2 }, .{ 0, 4, 3 }, .{ 4, 1, 3 }, .{ 0, 4, 1 }, .{ 2, 0, 4 }, .{ 2, 2, 1 } };
const KJ_HULL_MOVE: vec.Vec3 = .{ 0, 1, 0 };
const KJ_HULL_NUDGE: vec.Vec3 = .{ 2e-5, 0, -2e-3 };
const KJ_D = [2]vec.Vec3{ .{ 0, 1, 0 }, .{ 3, 4, 3 } };
const KJ_D_NUDGE: vec.Vec3 = .{ -1e-5, 2e-3, 5e-6 };
/// Find kj's family: D shifted by each, with the union's outcome in place (null for
/// made). The find (D's side at x = 2.99999, merged onto the sliver's side at 2.99998);
/// onto that side exactly; 1e-12 either side of the find; 5e-6 out (its top edge over
/// the sliver); D's top 5e-6 lower (level with the sliver's corner) and 5e-4 and 1e-3
/// back along y (its edge's block past the corner shorter), all made; 1e-5 out (the
/// tolerance from A's side to rounding, `at_tolerance`); 3e-5 in (a piece of an edge
/// shorter than the tolerance, `edge_too_short`) and D's top 1e-5 higher (likewise).
const KJ_CASES = [_]struct { shift: vec.Vec3, union_refused: ?diagnostics.Code }{
    .{ .shift = .{ 0, 0, 0 }, .union_refused = null },
    .{ .shift = .{ -1e-5, 0, 0 }, .union_refused = null },
    .{ .shift = .{ 1e-12, 0, 0 }, .union_refused = null },
    .{ .shift = .{ -1e-12, 0, 0 }, .union_refused = null },
    .{ .shift = .{ 5e-6, 0, 0 }, .union_refused = null },
    .{ .shift = .{ 0, 0, -5e-6 }, .union_refused = null },
    .{ .shift = .{ 0, -5e-4, 0 }, .union_refused = null },
    .{ .shift = .{ 0, -1e-3, 0 }, .union_refused = null },
    .{ .shift = .{ 1e-5, 0, 0 }, .union_refused = .at_tolerance },
    .{ .shift = .{ -3e-5, 0, 0 }, .union_refused = .edge_too_short },
    .{ .shift = .{ 0, 0, 1e-5 }, .union_refused = .edge_too_short },
};
/// Find kj's knife window probe (the M5 entry gate, `kjKnife`): a prism extruded 1 in z
/// from a sheet whose outline runs from (1, 0) to its tip at the origin, on to a corner
/// `d` from the tip `KJ_KNIFE_ANGLE` rad below the x axis, straight down to y = -0.5 and
/// back by (1, -0.5). Its two sides through the tip are a knife's
/// (facing apart, `KJ_KNIFE_ANGLE` apart, within the angular tolerance), meeting along the
/// tip's edge, the lower one ending at the corner's edge. A
/// box's top edge runs along the lower side's bottom line from `KJ_KNIFE_SPAN[0]` to
/// `KJ_KNIFE_SPAN[1]` (from before the tip to deep inside the prism, its end clear of
/// every face), `KJ_KNIFE_LIFT` over the prism's bottom, the box outside the lower side.
const KJ_KNIFE_ANGLE: f64 = 1e-2;
const KJ_KNIFE_SPAN = [2]f64{ -0.5, 0.5 };
const KJ_KNIFE_LIFT: f64 = 5e-6;
/// What a knife probe's corner comes to (`KJ_KNIFE_CASES`): the sheet keeps no vertex at
/// the tip (the knife there thinner than the zone, the corner the tip); the boolean
/// refused by the operand's minimum feature size, naming the corner
/// (`pipeline.featureSize`); or decided as it lies, the box touching the prism along the
/// box's edge alone: the union a pinch, the intersection empty, the difference the prism.
const KjKnife = enum { tip_dropped, corner_refused, touching };
/// The corners' distances from the tip and what each comes to, with every operation's
/// outcome in every frame (null for made).
/// The corner lies `d`·sin(`KJ_KNIFE_ANGLE`) from the upper side's plane. From the
/// intersection tolerance (2e-5) to the merged reach with a gap of the zone (3e-5), and
/// out to 1e-3, 1e-5 from it, the knife is thinner than the zone at the corner and the
/// sheet drops the tip. From 1.5e-3 to 3.5e-3 (1.5e-5 to 3.5e-5
/// from the plane) the extrusion builds the corner, which opens past it (the first two were
/// refused, and made turned leaning about an axis, until find ue), within twice the tolerance
/// of the plane, and the boolean refuses it; past that the operands are taken. 1e-3 and 2e-3 lie 1.7e-5 (relative) under the zone and the tolerance from
/// the plane (9.99983e-6, 1.99997e-5): their pins stand on that side of each limit, and
/// M5's rule for clusters under the zone (refused, not merged; MILESTONES) would turn
/// `tip_dropped`'s made results into refusals.
const KJ_KNIFE_CASES = [_]struct { d: f64, is: KjKnife, refused: [3]?diagnostics.Code }{
    .{ .d = 2e-5, .is = .tip_dropped, .refused = .{ null, null, null } },
    .{ .d = 2.5e-5, .is = .tip_dropped, .refused = .{ null, null, null } },
    .{ .d = 3e-5, .is = .tip_dropped, .refused = .{ null, null, null } },
    .{ .d = 1e-3, .is = .tip_dropped, .refused = .{ null, null, null } },
    .{ .d = 1.5e-3, .is = .corner_refused, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
    .{ .d = 2e-3, .is = .corner_refused, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
    .{ .d = 3e-3, .is = .corner_refused, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
    .{ .d = 3.5e-3, .is = .corner_refused, .refused = .{ .below_feature_size, .below_feature_size, .below_feature_size } },
    .{ .d = 4.5e-3, .is = .touching, .refused = .{ .pinched, null, null } },
    .{ .d = 1e-2, .is = .touching, .refused = .{ .pinched, null, null } },
};
/// How near a knife probe's vertex lies to where it is built, and its refusal's distance
/// to the one worked out, in every frame: past the far frames' rounding, far under the
/// zone.
const KJ_KNIFE_NEAR: f64 = 1e-8;
/// Find kk (the locus session on d31792c1, run 14405): a sheet of two rings, the first's
/// edge from (2, 3) to (2, 0) an arc of bulge 1 clockwise (`kkEdge`), grown `KK_GROW` with
/// bevels (miter limit `KK_GROW_LIMIT`), shrunk `KK_SHRINK` with round joins (limit
/// `KK_SHRINK_LIMIT`) and extruded `KK_HEIGHT`: the shrunk sheet's arc on the circle about
/// (3.5, 1.5) runs up through its seam to its end on the line y = 1.50002, the
/// intersection tolerance above the seam, the arc leaving the line square.
const KK_RINGS = [2][]const Vec2{
    &.{ .{ 4, 1 }, .{ 5, 4 }, .{ 5, 4 }, .{ 2, 3 }, .{ 2, 0 }, .{ 2, 6 }, .{ 4, 0 }, .{ 3, 1 } },
    &.{ .{ 4, 4 }, .{ 3, 5 }, .{ 3, 5 }, .{ 6, 2 }, .{ 0, 2 }, .{ 1, 1 } },
};
/// The first ring's arc: the edge starting at this point, its bulge, clockwise.
const KK_ARC_EDGE = 3;
const KK_ARC_BULGE: f64 = 1;
const KK_GROW: f64 = 2e-5;
const KK_GROW_LIMIT: f64 = 1e-5;
const KK_SHRINK: f64 = -0.5;
const KK_SHRINK_LIMIT: f64 = 4;
const KK_HEIGHT: f64 = 5;
/// Find kk's family (`kkSheet`): a quarter disc about `KK_CENTRE` from its bottom up
/// through its seam to a line across it, the line's height over the centre in intersection
/// tolerances (the find's; within, past and either side of it to rounding and by a
/// thousandth); of the find's radius and a small one; in each frame of `KK_TURNS`,
/// `KK_SHIFTS` and mirrored or not, the seam at the line in place and mirrored in y alone;
/// and reordered by each of `KK_REORDER_SEEDS`.
const KK_CENTRE: Vec2 = .{ 3.5, 1.5 };
const KK_RADII = [_]f64{ 1.6213403435596425, 0.5 };
const KK_LINE_XSECTS = [_]f64{ 1, 0.75, 0.999, 1.001, 1.5, 3 };
const KK_TURNS = [_]f64{ 0, std.math.pi / 2.0, std.math.pi / 4.0 };
const KK_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const KK_REORDER_SEEDS = [_]u64{ 1, 2, 3 };
/// Find kl (the locus session on 22b27438, run 39534): two arcs of the sheet's rings,
/// on the circles about `KL_CENTRES` through `KL_TIPS`, crossing there at 7e-3 rad, a
/// lens 0.098 long between them (`klLens`), extruded `KL_HEIGHT`: the tighter circle's
/// grid point 1.3e-5 from each tip at every doubling.
const KL_CENTRES = [2]Vec2{ .{ 3.75, 5.5 }, .{ 3.5, 4.25 } };
const KL_TIPS = [2]Vec2{ .{ 4.25, 7.75 }, .{ 54.0 / 13.0, 101.0 / 13.0 } };
const KL_HEIGHT: f64 = 3;
/// Find kl's family (`klFamilyLens`): a lens `KL_CHORD` long on a circle of radius
/// `KL_RADIUS` about the origin and a flatter one crossing it at each of `KL_ANGLES`
/// (rad), its tip on the first circle each of `KL_NEAR_ZONES` zones past the circle's grid
/// point at angle 0 (the find's 1.3; at the zone, one more, a few), turned by each of
/// `KL_TURNS` after a mirror (none, in x, in y), shifted by each of `KL_SHIFTS` (in place
/// and far out, past 3e5), and in place unmirrored reordered by each of
/// `KL_REORDER_SEEDS`. The shifts stop at 1e6: past about 2e6 the wedge at the tip (the
/// zone times 3e-3 rad, 3e-8 across) lies within D27's band at its coordinates, a fold to
/// that placement, pruned from the caps alone, the body valid and its mesh open (4e6:
/// "expected 0, found -1"), a frame difference within the band left to M5 (the mesher's
/// prune shared with the sides, or the tip kept by its exact turn; architecture §9.1).
const KL_RADIUS: f64 = 2.3;
const KL_CHORD: f64 = 0.1;
const KL_ANGLES = [_]f64{ 3e-3, 7e-3, 1.4e-2 };
const KL_NEAR_ZONES = [_]f64{ 1.01, 1.3, 2, 5 };
const KL_TURNS = [_]f64{ 0, std.math.pi / 2.0, 0.3 };
const KL_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 }, .{ 1e6, 1e6 } };
const KL_REORDER_SEEDS = [_]u64{ 1, 2, 3 };
/// Find km (the locus session on af5c0bcc, run 127212): a sheet of one ring, arcs of
/// bulge 1 counter-clockwise and -1 clockwise and a line (`KM_RING`), grown `KM_GROW`
/// round (the round join at (3, 0) a circle of radius 2e-5 tangent to the second arc's
/// grown circle), grown `KM_CLOSE` round and shrunk as much (its seam at +x of (3, 0)
/// 6e-6 from that tangent point), then grown `KM_LAST` with bevels, miter limit
/// `KM_LAST_LIMIT`; moved whole by `KM_TURN` and `KM_SHIFT`.
const KM_RING = [_]IgPoint{ .{ .p = .{ 1, 2 }, .bulge = 1, .ccw = true }, .{ .p = .{ 3, 0 }, .bulge = -1 }, .{ .p = .{ 4, 2 } } };
const KM_GROW: f64 = 2e-5;
const KM_GROW_LIMIT: f64 = 1e-5;
const KM_CLOSE: f64 = 0.5;
const KM_CLOSE_LIMIT: f64 = 3;
const KM_LAST: f64 = 1;
const KM_LAST_LIMIT: f64 = 4;
const KM_TURN: f64 = 0.014142253478516982;
const KM_SHIFT: Vec2 = .{ 2000000, -3000000 };
/// The find's area at the end, in place.
const KM_AREA: f64 = 15.195227788481969;
/// Find km's family: the first growth at the find's and past it (2 and 3 zones of 1e-5),
/// each join at the end, in each frame of `KM_TURNS` and `KM_SHIFTS`, the areas within the
/// moved chain's welding slack (the zone along the last sheet's perimeter, about 15.2; the
/// find's frame was 2.1e-4 apart, the seam deciding its corner; 2.2e-3 at the most before
/// the fix, 7.7e-5 after). Grown 1.5 zones, a round join's circle under twice the zone,
/// the closed sheet's corners slide along it by the rounding that the far frames' growth
/// by 0.5 scales up (sub-zone, each sheet sound), its tangents by as much over its radius,
/// and a bevel, miter or square cap 1 out reads them (up to 7e-4 of area at 4e6 out, M5):
/// round joins alone, which no tangent decides.
const KM_GROWS = [_]f64{ 2e-5, 3e-5 };
const KM_SMALL_GROW: f64 = 1.5e-5;
const KM_TURNS = [_]f64{ 0, KM_TURN, 0.3, -std.math.pi / 2.0 };
const KM_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 1e5, -2e5 }, KM_SHIFT, .{ -4e6, 4e6 } };
const KM_AREA_CLOSE: f64 = 1.5e-4;
/// The find in place and in its frame, the seam deciding nothing: 7.9e-6 apart.
const KM_FIND_CLOSE: f64 = 2e-5;
/// The closed sheet the grown one, to the rounding of the far frames (1.2e-9 at 4e6 out),
/// and the find's area in place.
const KM_GROWN_CLOSE: f64 = 1e-7;
/// The review of find km's fix: sheets whose boundary is a whole circle through one real
/// vertex, a pinch (`KmPinch`): two unit discs touching at (1, 0), a disc of radius 2 less
/// a unit disc touching it inside at (-2, 0), a unit disc and a square tangent to it at
/// (1, 0); `KM_FRAME` less two unit discs touching at the origin, and `KM_FRAME` less a
/// unit disc with a disc of radius 0.5 in the hole touching it at (1, 0); each disc two
/// half circles. Offset by each of `KM_PINCH_DELTAS` with each join (miter limit
/// `KM_PINCH_LIMIT`), in each frame of `KM_TURNS` and `KM_SHIFTS`; the round joins' areas
/// exact (`KM_PINCH_AREAS`: unions of grown or shrunk discs, rounded rectangles, discs less
/// their lenses and segments, worked out by hand).
const KM_DISC = [_]IgPoint{ .{ .p = .{ 1, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ -1, 0 }, .bulge = 0, .ccw = true } };
const KM_DISC_RIGHT = [_]IgPoint{ .{ .p = .{ 3, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ 1, 0 }, .bulge = 0, .ccw = true } };
const KM_DISC_LARGE = [_]IgPoint{ .{ .p = .{ 2, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ -2, 0 }, .bulge = 0, .ccw = true } };
const KM_DISC_LEFT = [_]IgPoint{ .{ .p = .{ 0, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ -2, 0 }, .bulge = 0, .ccw = true } };
const KM_HOLE_RIGHT = [_]IgPoint{ .{ .p = .{ 2, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ 0, 0 }, .bulge = 0, .ccw = true } };
const KM_DISC_SMALL = [_]IgPoint{ .{ .p = .{ 1, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ 0, 0 }, .bulge = 0, .ccw = true } };
const KM_FRAME = [_]IgPoint{ .{ .p = .{ -3, -2 } }, .{ .p = .{ 3, -2 } }, .{ .p = .{ 3, 2 } }, .{ .p = .{ -3, 2 } } };
const KM_SQUARE = [_]IgPoint{ .{ .p = .{ 1, -1 } }, .{ .p = .{ 3, -1 } }, .{ .p = .{ 3, 1 } }, .{ .p = .{ 1, 1 } } };
const KM_PINCH_DELTAS = [_]f64{ 0.1, -0.1, -0.5 };
const KM_PINCH_LIMIT: f64 = 2;
const KM_PINCH_AREAS = [5][3]f64{
    .{ 7.47929616859202, 5.089380098815465, 1.5707963267948966 },
    .{ 11.309733552923255, 7.783119742646042, 2.9434796549166435 },
    .{ 8.460761782819256, 5.7846900494077325, 1.7853981633974483 },
    .{ 20.942035827720435, 14.560703831407979, 2.411574098901827 },
    .{ 24.44224692301887, 18.741327713730715, 7.9314165294229655 },
};
/// The round joins' areas exact to the chording of nothing (arcs are exact) but the
/// rounding; a frame's area its own in place, by any join, to the far frames' rounding.
const KM_PINCH_CLOSE: f64 = 1e-6;
/// The review of find kk's fix (`kkCrossingArc`): a unit disc's arc over a half turn from
/// its start, in degrees, to its end, closed by its chord (the first clear of the seam at
/// +x, the second through it), extruded `KK_HEIGHT`; a box's face through the arc's start
/// across the disc, `KK_BOX` in size, meeting the arc again inside it.
const KK_CROSSING_ARCS = [_][2]f64{ .{ 10, 350 }, .{ 200, 160 } };
const KK_BOX: vec.Vec3 = .{ 4, 1, 3 };
/// A unit disc's cap, its seams turned by each of `KK_SEAM_TURNS` about its centre, against
/// a box's face across the circle's +x side `KK_CIRCLE_GAPS` intersection tolerances out
/// (inside for a negative one), the box `KK_SIDE_BOX` in size.
const KK_SEAM_TURNS = [_]f64{ 0, 0.3, std.math.pi / 2.0 };
const KK_CIRCLE_GAPS = [_]f64{ 1, 0.5, 1.5, -0.5 };
const KK_SIDE_BOX: vec.Vec3 = .{ 1, 4, 3 };
/// The revolve review of find kk (`kkRing`): the square `KK_RING_SQUARE` stood up in the xz
/// plane, turned about the axis by each of `KK_RING_TURNS` (its split angles with it: the
/// find's at 0, π and a hair off, others clear) and revolved a full turn; against a box's
/// face across its rim at x = 2 or beside its caps' old split line y = 0, `KK_RING_GAPS`
/// intersection tolerances out (inside for a negative one), the box `KK_SIDE_BOX` or
/// `KK_LINE_BOX` in size.
const KK_RING_SQUARE = [_]Vec2{ .{ 1, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 } };
const KK_RING_TURNS = [_]f64{ 0, std.math.pi, 1e-9, 0.3, std.math.pi / 2.0 };
const KK_RING_GAPS = [_]f64{ 1, -0.5, 0.5, 1.5, 3 };
const KK_LINE_BOX: vec.Vec3 = .{ 0.6, 1, 3 };
const KK_LINE_X: f64 = 1.2;
/// The middle split probe (the M5 entry gate, from find kk's review, A2): `KK_RING_SQUARE`
/// stood up in the xz plane, turned about the axis from its place by an angle, then
/// revolved by each of `KK_PARTIAL_TURNS` (`kkPartialRing`). Past a half turn a partial
/// turn's planar sectors are split at its middle, half a turn on from its start: a turn
/// from 0 has a vertex of its caps' rim at (-2, 0), where the rim's circle touches the
/// plane x = -2. A box's face `KK_SIDE_BOX` in size lies on that plane's far side each of
/// `KK_SPLIT_GAPS` intersection tolerances from it: clear within (0.5), just within, at
/// and just past the tolerance by 1e-6 of it (2e-11: past the rounding at the model's size
/// and within the fixed numbers' `largestBand`), clear past it (1.5) and across the rim
/// (-0.5). The same turn from `KK_SPLIT_STARTS` puts the split 0.3 rad past the touching
/// point or 0.15 before it (the shortest turn's end then 0.2 rad past it), and the full
/// turn (`planeWhole`) has none: the caps' rim meets the face alike wherever the seam
/// lies.
const KK_PARTIAL_TURNS = [_]f64{ 1.1 * std.math.pi, 1.5 * std.math.pi, 1.9 * std.math.pi };
const KK_SPLIT_GAPS = [_]f64{ 0.5, 1 - 1e-6, 1, 1 + 1e-6, 1.5, -0.5 };
const KK_SPLIT_STARTS = [_]f64{ 0.3, -0.15 };
/// Find kx's family (`kkPartialRing`): the ring `KK_RING_SQUARE` and the square
/// `KK_DISC_SQUARE` with a side on the axis (its level lines sweep disc sectors, their
/// corner on the axis), each turned by `KK_PARTIAL_TURNS` either way (`KK_SPLIT_SIGNS`),
/// the middle split at the rim's touching point or `KK_SPLIT_STARTS` aside.
const KK_DISC_SQUARE = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 } };
const KK_SPLIT_PROFILES = [_][]const Vec2{ &KK_RING_SQUARE, &KK_DISC_SQUARE };
const KK_SPLIT_SIGNS = [_]f64{ 1, -1 };
/// Profiles touching the axis at a point (`kkTouching`): a triangle whose inner side runs
/// down to the axis at its bottom's inner end (a cone's apex there), and a square's corner
/// cut by an arc about a centre on the axis down to the bottom's inner end (a sphere's
/// pole there); for the cone, its inner end some zones from the axis (within, at to
/// rounding, past), the turn's angle, and what the revolve gives (null: made).
const KK_APEX_CASES = [_]struct { zones: f64, angle: f64, refused: ?diagnostics.Code }{
    .{ .zones = 0, .angle = 2 * std.math.pi, .refused = .pinched },
    .{ .zones = 0.99, .angle = 2 * std.math.pi, .refused = .pinched },
    .{ .zones = 1, .angle = 2 * std.math.pi, .refused = .at_tolerance },
    .{ .zones = 1.01, .angle = 2 * std.math.pi, .refused = null },
    .{ .zones = 0, .angle = std.math.pi / 2.0, .refused = null },
    .{ .zones = 0.99, .angle = std.math.pi / 2.0, .refused = null },
    .{ .zones = 1, .angle = std.math.pi / 2.0, .refused = .at_tolerance },
    // The apex 1.01e-5 off the axis, its caps a quarter turn apart there 1.43e-5 across
    // (the chord): within the intersection tolerance (`Turn.of`, find ky's review), refused
    // as that before its arc at the apex, as short, is made (`edge_too_short` before)
    .{ .zones = 1.01, .angle = std.math.pi / 2.0, .refused = .below_feature_size },
    .{ .zones = 1.3, .angle = std.math.pi / 2.0, .refused = .below_feature_size },
    .{ .zones = 1.5, .angle = std.math.pi / 2.0, .refused = null },
    .{ .zones = 0, .angle = 1.5 * std.math.pi, .refused = null },
    .{ .zones = 0.99, .angle = 1.5 * std.math.pi, .refused = null },
    .{ .zones = 1, .angle = 1.5 * std.math.pi, .refused = .at_tolerance },
    // The apex 1.01e-5 off the axis, its caps a quarter turn apart there 1.43e-5 across
    // (the chord): within the intersection tolerance at the profile's smallest radius off
    // the axis (`Turn.of`, find ky's review; Leo, 2026-12-22), made before; 1.3e-5 off,
    // 1.84e-5 across, as near (by the arc, 2.04e-5, it was past); 1.5e-5 off, 2.12e-5
    .{ .zones = 1.01, .angle = 1.5 * std.math.pi, .refused = .below_feature_size },
    .{ .zones = 1.3, .angle = 1.5 * std.math.pi, .refused = .below_feature_size },
    .{ .zones = 1.5, .angle = 1.5 * std.math.pi, .refused = null },
};

/// Find kc (the locus_overlay session on 69e5705e, run 191437): three inputs of rings of
/// lines and arcs (`KC_ARRANGEMENT`). Input 0's arcs about `KC_A_CENTRE` and `KC_B_CENTRE`
/// cross at `KC_CROSSING` (the overlay's vertex there), and its side from (1.5, 5.5) to
/// (4.25, 2.5) crosses each 2.2 zones from it: three crossings a zone or two apart, each
/// within the zone of the third curve and cutting it, none welded.
const KC_ARRANGEMENT = [3][]const overlay_mod.InputEdge{
    &.{
        .{ .a = .{ 0, 3.5 }, .b = .{ 2.75, 4 }, .arc = .{ .c = .{ 1.125, 5.125 }, .r = 1.976423537605237, .ccw = false } },
        .{ .a = .{ 2.75, 4 }, .b = .{ 1.5, 5.5 }, .arc = .{ .c = .{ 1.75, 4.4375 }, .r = 1.0915155747858112, .ccw = false } },
        .{ .a = .{ 1.5, 5.5 }, .b = .{ 4.25, 2.5 } },
        .{ .a = .{ 4.25, 2.5 }, .b = .{ 2.5, 3 }, .arc = .{ .c = .{ 3.5, 3.1875 }, .r = 1.0174262872562316, .ccw = true } },
        .{ .a = .{ 2.5, 3 }, .b = .{ 5, 5.5 } },
        .{ .a = .{ 5, 5.5 }, .b = .{ 0, 3.5 }, .arc = .{ .c = .{ 1.5, 7 }, .r = 3.8078865529319543, .ccw = false } },
        .{ .a = .{ 0, 0 }, .b = .{ 1.5, 0 } },
        .{ .a = .{ 1.5, 0 }, .b = .{ 5.5, 4.5 }, .arc = .{ .c = .{ 4.625, 1.25 }, .r = 3.365728004459065, .ccw = false } },
        .{ .a = .{ 5.5, 4.5 }, .b = .{ 2, 0.75 }, .arc = .{ .c = .{ 5.625, 0.875 }, .r = 3.627154532136727, .ccw = true } },
        .{ .a = .{ 2, 0.75 }, .b = .{ 5, 3 } },
        .{ .a = .{ 5, 3 }, .b = .{ 6, 6 } },
        .{ .a = .{ 6, 6 }, .b = .{ 0, 0 } },
    },
    &.{
        .{ .a = .{ 7.25, 1.5 }, .b = .{ 4.25, 4.5 }, .arc = .{ .c = .{ 4.25, 1.5 }, .r = 3, .ccw = true } },
        .{ .a = .{ 4.25, 4.5 }, .b = .{ 1.25, 1.5000000000000004 }, .arc = .{ .c = .{ 4.25, 1.5 }, .r = 3, .ccw = true } },
        .{ .a = .{ 1.25, 1.5000000000000004 }, .b = .{ 4.249999999999999, -1.5 }, .arc = .{ .c = .{ 4.25, 1.5 }, .r = 3, .ccw = true } },
        .{ .a = .{ 4.249999999999999, -1.5 }, .b = .{ 7.25, 1.5 }, .arc = .{ .c = .{ 4.25, 1.5 }, .r = 3, .ccw = true } },
        .{ .a = .{ 3.75, 3.75 }, .b = .{ 3.25, 0 } },
        .{ .a = .{ 3.25, 0 }, .b = .{ 3.75, 3.75 }, .arc = .{ .c = .{ 2.5625, 2 }, .r = 2.114865539461079, .ccw = false } },
        .{ .a = .{ 3.75, 3.75 }, .b = .{ 0, 4.25 }, .arc = .{ .c = .{ 1.625, 2.125 }, .r = 2.675116819879087, .ccw = false } },
        .{ .a = .{ 0, 4.25 }, .b = .{ 2, 4.5 } },
        .{ .a = .{ 2, 4.5 }, .b = .{ 1, 0 } },
        .{ .a = .{ 1, 0 }, .b = .{ 4.000000000000001, 6 }, .arc = .{ .c = .{ -0.49999999999999956, 4.5 }, .r = 4.743416490252569, .ccw = false } },
        .{ .a = .{ 4.000000000000001, 6 }, .b = .{ 2.25, 4.25 }, .arc = .{ .c = .{ 2.6875000000000004, 5.5625 }, .r = 1.3834964763236663, .ccw = true } },
        .{ .a = .{ 2.25, 4.25 }, .b = .{ 3.75, 3.75 } },
    },
    &.{
        .{ .a = .{ 5.25, 2 }, .b = .{ 5, 1.75 }, .arc = .{ .c = .{ 5, 2 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 5, 1.75 }, .b = .{ 4.75, 2 }, .arc = .{ .c = .{ 5, 2 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 4.75, 2 }, .b = .{ 5, 2.25 }, .arc = .{ .c = .{ 5, 2 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 5, 2.25 }, .b = .{ 5.25, 2 }, .arc = .{ .c = .{ 5, 2 }, .r = 0.25, .ccw = false } },
        .{ .a = .{ 6, 2 }, .b = .{ 5.25, 2.25 } },
        .{ .a = .{ 5.25, 2.25 }, .b = .{ 3.75, 0 }, .arc = .{ .c = .{ 5.625, 0.375 }, .r = 1.9121323175972944, .ccw = false } },
        .{ .a = .{ 3.75, 0 }, .b = .{ 6.000000000000001, 4.25 }, .arc = .{ .c = .{ 3.8125, 2.6875 }, .r = 2.688226645950821, .ccw = false } },
        .{ .a = .{ 6.000000000000001, 4.25 }, .b = .{ 5e-324, 2.75 } },
        .{ .a = .{ 5e-324, 2.75 }, .b = .{ 3.5000000000000004, 5.75 }, .arc = .{ .c = .{ 1.0000000000000002, 5.125 }, .r = 2.576941016011038, .ccw = true } },
        .{ .a = .{ 3.5000000000000004, 5.75 }, .b = .{ 2.7500000000000004, 0 } },
        .{ .a = .{ 2.7500000000000004, 0 }, .b = .{ 6, 2 } },
    },
};
const KC_A_CENTRE: Vec2 = .{ 1.125, 5.125 };
const KC_A_RADIUS: f64 = 1.976423537605237;
const KC_B_CENTRE: Vec2 = .{ 4.625, 1.25 };
const KC_B_RADIUS: f64 = 3.365728004459065;
const KC_CROSSING: Vec2 = .{ 2.8021892816668865, 4.079396770537834 };
/// Find kc's family: the two circles whole, by one input or two, and a triangle whose side
/// runs along one of `KC_SIDE_DIRECTIONS` (the find's, and one crossing the circles at
/// other angles) `KC_OFFSETS` zones either side of their crossing (the find's 2.24 among
/// them; 0 through it), `KC_SIDE_HALF` either way, its apex `KC_APEX` off it either side;
/// the frames' turns (`k·π/12` and 1 rad) and shifts; the reorder seeds of the in-place
/// frame (`oracle.expectReorderedArrangement`).
const KC_SIDE_DIRECTIONS = [_]Vec2{ .{ 2.75, -3 }, .{ 3, -1 } };
const KC_OFFSETS = [_]f64{ 0, 0.5, 0.9, 1.1, 1.5, 2, 2.24, 3, 4, 8 };
const KC_SIDE_HALF: f64 = 2;
const KC_APEX: f64 = 1.5;
const KC_TURNS: usize = 24;
const KC_ODD_TURN: f64 = 1;
const KC_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const KC_REORDER_SEEDS = [_]u64{ 1, 2, 3, 4, 5, 6 };
/// The tangent-pieces family (find kc's fix: a piece within the zone of its chord is
/// read as its chord): two inputs' rings each leaving `KC_TANGENT_AT` along an arc tangent
/// to +x there, of the radius and length given (`KC_TANGENT_PIECES`: within the zone of
/// its chord, `√(8·r·zone)`, or past it), its centre above or below, then square off it
/// `KC_TANGENT_OUT` and back to the vertex along a line `KC_TANGENT_BACK` off −x; and a
/// third input's triangle with a side through the vertex at `KC_TANGENT_THIRD` rad, or none.
const KC_TANGENT_AT: Vec2 = .{ 0.75, 0.25 };
const KcPiece = struct { r: f64, length: f64 };
const KC_TANGENT_PIECES = [_]KcPiece{
    .{ .r = 0.5, .length = 3e-3 },
    .{ .r = 0.5, .length = 2e-2 },
    .{ .r = 0.5, .length = 0.3 },
    .{ .r = 50, .length = 3e-3 },
    .{ .r = 50, .length = 2e-2 },
    .{ .r = 50, .length = 0.3 },
    .{ .r = 0.5005, .length = 4e-3 },
};
const KC_TANGENT_OUT: f64 = 1;
const KC_TANGENT_BACK: f64 = 0.4;
const KC_TANGENT_THIRD: f64 = 1.2;
const KC_TANGENT_THIRD_HALF: f64 = 0.6;
/// The lens family (a smoke session on find kc's fix's first commit): a circle of
/// `KC_LENS_RADIUS` below `KC_LENS_AT` and one of each of `KC_LENS_RADII` above it, crossing
/// at `KC_LENS_HALVES` either side of it; with the first radius each lens piece
/// within the zone of its chord (`√(2·r·zone)` the most), the lens within the zone (merged)
/// up to 2e-3 and 3e-3, past it at 3.3e-3 and 3.6e-3, past one chord's zone at 4e-3 and
/// both at 1e-2.
const KC_LENS_AT: Vec2 = .{ 0.75, 2.875 };
const KC_LENS_RADIUS: f64 = 0.7;
const KC_LENS_RADII = [_]f64{ 1.46, 50 };
const KC_LENS_HALVES = [_]f64{ 2e-3, 3e-3, 3.3e-3, 3.6e-3, 4e-3, 1e-2 };
/// The lens at the zone: two circles of `KC_LENS_EQUAL_RADII` each, their centres twice the
/// radius less the zone apart either side of `KC_LENS_AT`, each piece of their lens bowing
/// from its chord by the zone to rounding, one either side.
const KC_LENS_EQUAL_RADII = [_]f64{ 1, 0.7, 2.5 };

/// Find ke (the locus session on 69e5705e, run 28623, the reordered-inputs oracle): a sheet
/// grown 2e-5 with round joins, the band's three rings at the sheet's corner (2, 2), reduced
/// from its 138 (`KE_ARRANGEMENT`, one input as the offset gives them): a join's pie of
/// radius 2e-5 about the corner, a sweep of the arc about (2, 1) of radius 1 through the
/// corner, between it and radius 0.99998 (so the pie's circle touches that inner arc
/// outside, at (2, 1.99998)), and a sweep of the arc about (2.5, 1.5) whose outer arc cuts
/// the pie's. The pie's end at −149° lies 0.986 zones off the inner arc's circle and cuts
/// it; its other end is welded with the inner arc's, 0.32 zones from the touch. From that
/// vertex the inner arc's piece, 2.3 zones long, ends a zone above its circle, and the
/// pie's piece to the cut ends on its own: read on their circles they left the other way
/// round from their ends, a map of genus one (Euler's count 0 for one component), and the
/// labels' spanning tree went by the inputs' order (refused `edge_too_short` reordered,
/// made as given). Each piece lies within the zone of its chord, read as its chord since
/// find kc's fix (`overlay.oneToZone`, `orderAbout`).
const KE_ARRANGEMENT = [1][]const overlay_mod.InputEdge{&.{
    .{ .a = .{ 2, 2 }, .b = .{ 1.9999828501414858, 1.9999897100848913 } },
    .{ .a = .{ 1.9999828501414858, 1.9999897100848913 }, .b = .{ 2.0000063245553203, 1.999981026334039 }, .arc = .{ .c = .{ 2, 2 }, .r = 0.00002, .ccw = true } },
    .{ .a = .{ 2.0000063245553203, 1.999981026334039 }, .b = .{ 2, 2 } },
    .{ .a = .{ 2, 2 }, .b = .{ 1.999985857864376, 2.000014142135624 } },
    .{ .a = .{ 1.999985857864376, 2.000014142135624 }, .b = .{ 1.8877281585213157, 1.8537675462836414 }, .arc = .{ .c = .{ 2.5, 1.5 }, .r = 0.7071267811865476, .ccw = true } },
    .{ .a = .{ 1.8877281585213157, 1.8537675462836414 }, .b = .{ 1.8877454756943541, 1.8537575405094096 } },
    .{ .a = .{ 1.8877454756943541, 1.8537575405094096 }, .b = .{ 2, 2 }, .arc = .{ .c = .{ 2.5, 1.5 }, .r = 0.7071067811865476, .ccw = false } },
    .{ .a = .{ 1.8108330374954416, 1.9819449375075977 }, .b = .{ 1.8108368208346917, 1.9819252986088471 } },
    .{ .a = .{ 1.8108368208346917, 1.9819252986088471 }, .b = .{ 2, 1.9999799999999999 }, .arc = .{ .c = .{ 2, 1 }, .r = 0.99998, .ccw = false } },
    .{ .a = .{ 2, 1.9999799999999999 }, .b = .{ 2, 2 } },
    .{ .a = .{ 2, 2 }, .b = .{ 1.8108330374954416, 1.9819449375075977 }, .arc = .{ .c = .{ 2, 1 }, .r = 1, .ccw = true } },
}};
/// Find ke's family: ke's three rings rebuilt about `KE_CORNER` (the band's width and the
/// pie's radius `KE_WIDTH`), the swept arc of each of `KE_RADII` through the corner, its
/// centre below it, swept `KE_SWEEP_LENGTH` along it (`KE_SWEEP_MOST` rad at most), its
/// band inside it (the pie's circle touching the band's arc outside, ke's) or outside it
/// (touching inside, the pie turned up); the pie's far end `KE_OFF_ZONES` zones off the
/// band's arc's circle, just inside the zone and just outside it, and its near end
/// `KE_PIE_NEAR` off the touch's direction (ke's −71.6°: welded with the band's end); the
/// cutting sweep about the corner moved by `KE_CUTTER_CENTRE` (mirrored up for the inside
/// touch), from the corner's radius `KE_CUTTER_SPAN` rad on. One input, as the offset
/// gives them, or one each; in the kc families' frames, reordered.
const KE_CORNER: Vec2 = .{ 2, 2 };
const KE_WIDTH: f64 = 2e-5;
const KE_RADII = [_]f64{ 1, 0.25, 4 };
const KE_SWEEP_LENGTH: f64 = 0.19;
const KE_SWEEP_MOST: f64 = 0.6;
const KE_OFF_ZONES = [_]f64{ 0.5, 0.9, 0.986, 1.02, 1.1, 1.5 };
const KE_PIE_NEAR: f64 = 0.3217505543966422;
const KE_CUTTER_CENTRE: Vec2 = .{ 0.5, -0.5 };
const KE_CUTTER_SPAN: f64 = std.math.pi / 12.0;
/// The nesting's two readings (find ke's fix, its review): a face `KE_NEST_SQUARE` across
/// from the origin; an island whose top is an arc of `KE_NEST_RADIUS` bowing the zone from
/// its chord to rounding, the chord at `KE_NEST_AT` (so its outer boundary is a hole of the
/// face with that arc on top), its bottom `KE_NEST_DROP` below; and a second island east of
/// it, its leftmost vertex `KE_NEST_EAST` east of the arc's end and half a zone over the
/// chord, so its ray passes between the chord and the arc. Read on its circle the ray meets
/// the first island's hole, read as its chord the face's side: one face either way. The
/// second island's other corners `KE_NEST_ISLAND` east of its leftmost, half that either side.
const KE_NEST_SQUARE: f64 = 4;
const KE_NEST_AT: Vec2 = .{ 2, 2 };
const KE_NEST_RADIUS: f64 = 0.5;
const KE_NEST_DROP: f64 = 0.3;
const KE_NEST_EAST: f64 = 1e-3;
const KE_NEST_ISLAND: f64 = 0.2;
/// The nesting's two readings tested on its cycles alone (`overlay_mod.nestCycles`): the
/// frames it is read in, each a shift with or without a mirror across the chord's line
/// (which keeps the ray between the chord and the arc), and the turns of each cycle's start.
const KE_NEST_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };
const KE_NEST_STARTS = [_]usize{ 0, 1, 2 };

/// Find kp's family (`kpFolded`): two faces of one body folded on their shared edges, the
/// first in x = 0 over y 0.75 to 3.25, z 1.25 to 3, the second turned `KP_TILT` rad about
/// its edge at y = 0.75 (within the angular tolerance of the first) and reaching on to
/// z = 3.75, the two lying on each other. Their corners at y = 0.75 lie in both planes; the
/// corner they share at y = 3.25 lies `KP_CORNER_X` off the first's plane, within the
/// tolerance of both, at `KP_CORNER_Z` (at the height of the corner at y = 0.75, the find's
/// tie, a hair under and over it, within the rounding at the largest coordinate the
/// tolerance takes and so at the tie, and further under and over it); the first's own
/// corner there and the second's lie `KP_TILT · 2.5` = 3e-5 off the other's plane, past
/// the tolerance.
const KP_TILT: f64 = 1.2e-5;
const KP_CORNER_X = [_]f64{ -1.2e-5, -1.5e-5, -1.8e-5 };
const KP_CORNER_Z = [_]f64{ 1.25, 1.25 - 1e-9, 1.25 + 1e-9, 1.25 - 1e-3, 1.25 + 1e-3 };
/// How near a piece's end lies to the corner it is, moved far out included.
const KP_SAME_POINT: f64 = 1e-9;
/// The audit of find kp's fix (B1): offsets of the shared corner's height from the other
/// corner's, all within the rounding at the largest coordinate the tolerance takes
/// (`canonical.largestBand`), and the general turns the tie is read in, each other one
/// also shifted far out.
const KP_TIE_DZ = [_]f64{ 0, 1e-13, -1e-13, 1e-11, -1e-11 };
const KP_TIE_TURNS: usize = 60;
/// A run of marks closer along the faces' line than the band and longer than it (the review
/// of B1): a corner on the shared edge (`kpFolded`'s `between`) at y = 2, midway between the
/// planes there, `KP_CHAIN_STEP` above the corner at y = 0.75, and the shared corner at
/// x = −1.5e-5 that much above it again; the gap from the corner between to the corner at
/// y = 0.75, z = 3 lies inside both faces.
const KP_CHAIN_STEP: f64 = 1e-7;
const KP_CHAIN_BETWEEN: vec.Vec3 = .{ -KP_TILT * 1.25 / 2.0, 2, 1.25 + KP_CHAIN_STEP };

/// Find kv's chain (the locus_solids session on 5b18f1fc, run 291431), as the solids fuzzer
/// drew it: a wall with a gap of 3 tolerances moved and nudged; ∪ a hull turned about x,
/// moved and nudged; ∪ a second wall turned 0.3 about (1, 2, 3), moved and nudged; ∪ the
/// box `KV_BOX` turned 1e-9 rad about x and nudged. Its section at `KV_HEIGHT` (the
/// fuzzer's, `oracle.SLICE_AT` of the result's box) crosses a tunnel between the box's
/// end and the walls, a triangle 1.2e-5 to 4.8e-5 across there.
const KV_WALL_AT: vec.Vec3 = .{ 2, 0, 2 };
const KV_WALL_XSECTS: f64 = 3;
const KV_FIRST = [2]vec.Vec3{ .{ 3, 2, 2 }, .{ 4, 3, 4 } };
const KV_FIRST_MOVE: vec.Vec3 = .{ 1, 0, -0.5 };
const KV_FIRST_NUDGE: vec.Vec3 = .{ 0, -5e-6, 0 };
const KV_HULL = [_]vec.Vec3{ .{ 3, 0, 0 }, .{ 1, 1, 2 }, .{ 3, 0, 0 }, .{ 2, 1, 0 }, .{ 0, 0, 1 }, .{ 1, 1, 3 }, .{ 4, 2, 3 }, .{ 0, 0, 4 } };
const KV_HULL_TURN: f64 = 0.014142253476507214;
const KV_HULL_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const KV_HULL_NUDGE: vec.Vec3 = .{ 0, -5e-6, -2e-3 };
const KV_SECOND = [2]vec.Vec3{ .{ 1, 0, 0 }, .{ 3, 2, 3 } };
const KV_SECOND_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const KV_SECOND_TURN: f64 = 0.3;
const KV_SECOND_MOVE: vec.Vec3 = .{ 1, 0, 0.5 };
const KV_SECOND_NUDGE: vec.Vec3 = .{ 0, -2.000000005320166e-5, 0 };
const KV_BOX = [2]vec.Vec3{ .{ 1, 0, 0 }, .{ 3, 2, 2 } };
const KV_BOX_TURN: f64 = 1e-9;
const KV_BOX_NUDGE: vec.Vec3 = .{ 2.0000000042632566e-5, -5e-6, -5e-6 };
const KV_HEIGHT: f64 = 1.4497684358701621;
/// A case of find kv's family: the section's height `step` off the find's, and what the
/// section is there (null: made), in place and in every frame.
const KvCase = struct { step: f64, refused: ?diagnostics.Code };
/// The section's height stepped about the find's by tenths of the tolerance and a few
/// tolerances, the tunnel's triangle narrower and wider there: its short side under the
/// minimum feature size up to a tolerance off and 3 tolerances up, made 3 down and 10 off.
const KV_CASES = [_]KvCase{
    .{ .step = 0, .refused = .below_feature_size },
    .{ .step = -1e-6, .refused = .below_feature_size },
    .{ .step = 1e-6, .refused = .below_feature_size },
    .{ .step = -3e-6, .refused = .below_feature_size },
    .{ .step = 3e-6, .refused = .below_feature_size },
    .{ .step = -1e-5, .refused = .below_feature_size },
    .{ .step = 1e-5, .refused = .below_feature_size },
    .{ .step = -3e-5, .refused = null },
    .{ .step = 3e-5, .refused = .below_feature_size },
    .{ .step = -1e-4, .refused = null },
    .{ .step = 1e-4, .refused = null },
};
/// Find kw's chain (the locus_solids session on 776a5a2a, run 395510), as the solids
/// fuzzer drew it: a wall with a gap of 3 tolerances moved; − a wall with a gap of 2.5
/// moved and nudged down the tolerance; − a hull nudged; ∪ a wall turned a half about y,
/// moved and nudged in x the tolerance less D27's band at the fuzzer's scale (4). The last
/// wall's upright edge then lies that far beside a section's line down the first wall's
/// end, 1.75 to 2.25 high, and a run of two edges down it, through a vertex at 1.5, is
/// held by that line or at the tolerance by the band read at the line's origin.
const KW_FIRST_AT: vec.Vec3 = .{ 4, 2, 3 };
const KW_FIRST = [2]vec.Vec3{ .{ 1, 1, 1 }, .{ 3, 3, 2 } };
const KW_FIRST_XSECTS: f64 = 3;
const KW_FIRST_MOVE: vec.Vec3 = .{ -1, -1, 0.5 };
const KW_SECOND_AT: vec.Vec3 = .{ 3, 2, 4 };
const KW_SECOND = [2]vec.Vec3{ .{ 3, 0, 0 }, .{ 4, 2, 4 } };
const KW_SECOND_XSECTS: f64 = 2.5;
const KW_SECOND_MOVE: vec.Vec3 = .{ -1, -1, 0 };
const KW_SECOND_NUDGE: vec.Vec3 = .{ 0, 0, -2e-5 };
const KW_HULL = [_]vec.Vec3{ .{ 3, 4, 3 }, .{ 0, 1, 2 }, .{ 4, 0, 3 }, .{ 3, 3, 3 }, .{ 2, 4, 4 }, .{ 2, 2, 2 }, .{ 4, 1, 1 }, .{ 3, 4, 4 } };
const KW_HULL_NUDGE: vec.Vec3 = .{ -2e-3, 5e-6, -5e-6 };
const KW_THIRD_AT: vec.Vec3 = .{ 4, 1, 0 };
const KW_THIRD = [2]vec.Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 4 } };
const KW_THIRD_XSECTS: f64 = 3;
const KW_THIRD_TURN: f64 = std.math.pi;
const KW_THIRD_MOVE: vec.Vec3 = .{ 0, -1, 1e-5 };
/// The last wall's nudge in x: the tolerance less the band at the fuzzer's scale.
const KW_THIRD_NUDGE_X: f64 = -1.999999994315644e-5;
/// D27's band at the fuzzer's scale of the last wall (4): the find's nudge is the tolerance
/// less one.
const KW_BAND: f64 = 5.684341886080802e-14;
/// A case of find kw's family: the last wall's nudge in x, and whether its step is made
/// in place (every operation) or refused with `refused`.
const KwCase = struct { nudge_x: f64, refused: ?diagnostics.Code };
/// How many renumberings of the whole chain find kw's family asks of each case in place
/// (seeds 1 up): the section's merged vertices numbered either way round.
const KW_RENUMBERINGS: u64 = 64;
/// Find kw's family: the last wall's nudge in x stepped about the find's by D27's band and
/// by tenths of the tolerance, the run's far vertex that far inside, at and past the
/// section's line's reach: made a band or more inside it, at the tolerance within the band
/// of it, made a tenth past it (the wall's edge then clear of the run).
const KW_CASES = [_]KwCase{
    // The find's own: within the band at the solids' length since find lg, made before
    .{ .nudge_x = KW_THIRD_NUDGE_X, .refused = .at_tolerance },
    .{ .nudge_x = KW_THIRD_NUDGE_X - KW_BAND, .refused = .at_tolerance },
    // Between the band read at the section's line's middle and the one its ends would give:
    // with the line drawn from its first vertex, the lever the greater of the two ways, the
    // step is refused renumbered and made as stored (the find itself, since find lg the one
    // case here that shows it)
    .{ .nudge_x = KW_THIRD_NUDGE_X + 0.4 * KW_BAND, .refused = null },
    .{ .nudge_x = KW_THIRD_NUDGE_X + KW_BAND, .refused = null },
    .{ .nudge_x = KW_THIRD_NUDGE_X - 2 * KW_BAND, .refused = .at_tolerance },
    .{ .nudge_x = KW_THIRD_NUDGE_X + 2 * KW_BAND, .refused = null },
    .{ .nudge_x = -2e-5, .refused = .at_tolerance },
    .{ .nudge_x = -1.9e-5, .refused = null },
    .{ .nudge_x = -2.1e-5, .refused = null },
};

/// Find ky (the M5 entry gate's review): a partial turn's two caps, planes through the axis,
/// were one record by the angle alone when the turn lay within the angular tolerance
/// (0.0141 rad) of 0, π or 2π and the interner's keys lay on the axis (the profile's first
/// vertex there), and the end cap's edges, 0.02 off the start cap's plane at a radius of 2,
/// were refused `gap_too_large`. Its profiles, stood up in the xz plane (`kyRevolved`): the
/// square `KK_DISC_SQUARE` with a side on the axis; a triangle with a side on the axis,
/// listed from its top on the axis (the find's); a triangle touching the axis at its first
/// vertex, a level line from it (a cone's apex); and the ring `KK_RING_SQUARE` (its caps
/// apart by their keys before). Each reaches a radius of 2 (`KY_RADIUS`).
const KY_PROFILES = [_][]const Vec2{
    &KK_DISC_SQUARE,
    &.{ .{ 0, 1 }, .{ 0, 0 }, .{ 2, 0 } },
    &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 1, 1 } },
    &KK_RING_SQUARE,
};
const KY_RADIUS: f64 = 2;
/// The turns' places (0, π and 2π) and their distances from them, in radians, either side
/// (2π from below alone): within the angular tolerance's 0.0141 (the find's 0.01 and
/// 0.0141), just past it, and down to 1e-4, whose caps are 2e-4 apart at the radius, past
/// the intersection tolerance (from 0, the wedge past it; from 2π, the gap).
const KY_PLACES = [_]f64{ 0, std.math.pi, 2 * std.math.pi };
const KY_DISTANCES = [_]f64{ 0.01, 0.0141, 0.0142, 1e-3, 1e-4 };
/// Turns off a half turn by the caps' distance at `KY_RADIUS`, in zones: within
/// the zone the caps are one plane (two half-planes of it, back to back) and made; at it to
/// rounding refused (`at_tolerance`); just past it two planes, made.
const KY_HALF_CASES = [_]struct { zones: f64, refused: ?diagnostics.Code }{
    .{ .zones = 0.4, .refused = null },
    .{ .zones = 0.8, .refused = null },
    .{ .zones = 1, .refused = .at_tolerance },
    .{ .zones = 1.2, .refused = null },
};

/// The gap rule of find ky's review (`Turn.of`): a partial turn's caps, the chord across
/// the turn or its shortfall, whichever is less, at the profile's smallest radius off the
/// axis, for a wedge near 0 and a slot near 2π alike. The ring `KY_SLOT_RING` (1 to 2,
/// its least radius under its largest), the disc `KY_SLOT_DISC` (a side on the axis, its
/// least radius off the axis its largest, 2) and the lens `KY_SLOT_LENS` (a half disc of
/// radius 0.5 about (2, 0) facing the axis, nearest it at 1.5 inside its arc, no vertex
/// there: its wedge near 0 was made under the tolerance there, measured at 2 alone), each
/// with its least radius.
const KY_SLOT_RING = [_]primitives.OutlineEdge{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 2, 1 } }, .{ .a = .{ 2, 1 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } } };
const KY_SLOT_DISC = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 2, 1 } }, .{ .a = .{ 2, 1 }, .b = .{ 0, 1 } }, .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } } };
const KY_SLOT_LENS = [_]primitives.OutlineEdge{ .{ .a = .{ 2, -0.5 }, .b = .{ 2, 0.5 } }, .{ .a = .{ 2, 0.5 }, .b = .{ 2, -0.5 }, .arc = .{ .c = .{ 2, 0 }, .r = 0.5, .ccw = true } } };
const KY_SLOT_PROFILES = [_]struct { edges: []const primitives.OutlineEdge, least: f64 }{
    .{ .edges = &KY_SLOT_RING, .least = 1 },
    .{ .edges = &KY_SLOT_DISC, .least = 2 },
    .{ .edges = &KY_SLOT_LENS, .least = 1.5 },
};
/// The gap at the least radius, in intersection tolerances, and what the revolve gives
/// (null: made): within it below the feature size, at it to a nudge within D27's band at
/// the tolerance, past it made. Clear of the zone a turn near 2π is the full one by (the
/// disc's 0.5 of the tolerance at its reach).
const KY_SLOT_CASES = [_]struct { tolerances: f64, nudge: f64 = 0, refused: ?diagnostics.Code }{
    .{ .tolerances = 0.75, .refused = .below_feature_size },
    .{ .tolerances = 0.9, .refused = .below_feature_size },
    .{ .tolerances = 1, .nudge = -5e-15, .refused = .at_tolerance },
    .{ .tolerances = 1, .refused = .at_tolerance },
    .{ .tolerances = 1, .nudge = 5e-15, .refused = .at_tolerance },
    .{ .tolerances = 1.1, .refused = null },
    .{ .tolerances = 1.5, .refused = null },
    .{ .tolerances = 3, .refused = null },
};

/// Find lc: a disc of radius 1 about (1 + `past`, 0), its two arcs from (1 + `past`, -1)
/// to (1 + `past`, 1) and back, touching the axis at its middle (0 and 0.5e-5, within the
/// zone, a vertex on the axis where the outline splits its arcs at their turns), turned by
/// `LC_TURNS` either way: a partial turn's faces about that vertex are one fan, its caps
/// closing them (as a cone's apex, `KK_APEX_CASES`), a valid solid. Before, the two tori
/// either side of the vertex shared their degenerate director edge there, two coedges on
/// one degenerate edge, `NotValid` (`edge_coedge_count`).
const LC_OFFSETS = [_]f64{ 0, 0.5e-5 };
const LC_TURNS = [_]f64{ std.math.pi / 2.0, 0.3 };
/// Find lc's disc's neighbours (`lcRevolved`): its centre `past` beyond touching the axis
/// at and past the zone and the intersection tolerance, turned by `turn` either way, and
/// what the revolve gives in every frame (null: made). At the zone, 1 + 1e-5 less 1 is 1e-5
/// and 6.6e-17: the zone to the rounding of the disc's own size (`at_tolerance`), in place as
/// far out. In place it was read at the size of its nearest point, 1e-5, past the zone by that
/// band, and refused `below_feature_size` by the caps' chord there (`sweep.Turn.of`), until
/// find nr (2026-12-27: `ProfileFrame.scale`). Past it, the chord decides alike everywhere: a
/// quarter turn 3e-5 off, its chord 4.2e-5, made; 0.3 turns 2e-5 and 3e-5 off, chords of
/// 6e-6 and 9e-6, below the feature size; and a quarter turn 2e-5 off, its chord 2.8e-5,
/// made (find le: refused `at_tolerance` in place by the overlap rules before, its crown
/// asked again at the vertex there, `LE_PASTS`).
const LC_NEIGHBOURS = [_]struct { past: f64, turn: f64, code: ?diagnostics.Code }{
    .{ .past = 1e-5, .turn = std.math.pi / 2.0, .code = .at_tolerance },
    .{ .past = 1e-5, .turn = 0.3, .code = .at_tolerance },
    .{ .past = 2e-5, .turn = std.math.pi / 2.0, .code = null },
    .{ .past = 2e-5, .turn = 0.3, .code = .below_feature_size },
    .{ .past = 3e-5, .turn = std.math.pi / 2.0, .code = null },
    .{ .past = 3e-5, .turn = 0.3, .code = .below_feature_size },
};

/// Find le: find lc's disc (`lcRevolved`) about the intersection tolerance off the axis,
/// turned by `LE_TURNS` either way. Its caps' chord at the smallest radius off the axis,
/// `2·past·sin(turn / 2)`, decides alike in every frame (`sweep.Turn.of`): past the
/// intersection tolerance made, within it below the feature size. The quarter turn 2e-5
/// off (chord 2.83e-5) was refused `at_tolerance` in place by the overlap rules and made far
/// out: the arc's vertex at its crown, the tolerance from the end cap's plane, was put on
/// the plane by its own magnitude and its crown asked again at the circle's
/// (`curve_surface.conicPlane`).
const LE_PASTS = [_]f64{ 1.9e-5, 2e-5, 2.1e-5, 2.5e-5, 3e-5 };
const LE_TURNS = [_]f64{ std.math.pi / 2.0, 0.3, 1.2 };

/// Find lf: profiles whose one face passes a point on the axis twice, two fans of the face
/// meeting there (`lfRevolved`): an outer triangle from (0, 1) with a hole from (0, 1)
/// touching it there, the same as one loop through (0, 1) twice (the overlay makes both one
/// loop), and a square on the axis with a notch from (0, 1), where two of its edges run
/// along the axis. Turned partway (`LF_TURNS`) or fully, the solid touches itself at the
/// point, refused `pinched`; turned partway it was `NotValid` (`euler_poincare`, and
/// `edge_coedge_count` before find lc's fix), the notch turned fully too.
const LF_OUTER = [_]Vec2{ .{ 0, 1 }, .{ 2, -1 }, .{ 2, 3 } };
const LF_HOLE = [_]Vec2{ .{ 0, 1 }, .{ 1.5, 0.5 }, .{ 1.5, 1.5 } };
const LF_ONE_LOOP = [_]Vec2{ .{ 0, 1 }, .{ 2, -1 }, .{ 2, 3 }, .{ 0, 1 }, .{ 1.5, 1.5 }, .{ 1.5, 0.5 } };
const LF_SQUARE = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } };
const LF_NOTCH = [_]Vec2{ .{ 0, 1 }, .{ 1, 0.8 }, .{ 1, 1.2 } };
const LF_PINCHED = [_][]const []const Vec2{ &.{ &LF_OUTER, &LF_HOLE }, &.{&LF_ONE_LOOP}, &.{ &LF_SQUARE, &LF_NOTCH } };
const LF_TURNS = [_]f64{ std.math.pi / 2.0, 0.3, 4, 2 * std.math.pi };
/// Two faces meeting only at a point on the axis, each one fan there (`lfRevolved`): turned
/// partway, two solids touching at the point, each its own shell, made (as the boolean
/// passes two solids touching, `boolean/pipeline.zig`); turned fully, pinched.
const LF_APART = [_][]const Vec2{ &.{ .{ 0, 1 }, .{ 1, 0 }, .{ 1, 0.8 } }, &.{ .{ 0, 1 }, .{ 1, 1.2 }, .{ 1, 2 } } };

/// Two faces turned near a half turn (find ky's review): the squares `KY_PAIR_NEAR`
/// (radius 0.5 to 1) and `KY_PAIR_FAR` (2 to 3), listed either way. Asked one at a time,
/// the caps were decided by the interner's key alone, measured from its first point, a
/// vertex of whichever face came first: far first, the turn π ± asin(zone / 2) refused
/// `at_tolerance` in every frame, near first made. Decided as a set (`sweep.capHolds`), by
/// the far face's reach (3): the height there in zones (`KY_PAIR_CASES`) and what the
/// revolve gives either way round (null: made); and the find's turn (`KY_PAIR_FIND`, the
/// height the zone at a radius of 2), made.
const KY_PAIR_NEAR = [_]primitives.OutlineEdge{ .{ .a = .{ 0.5, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 1, 0 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ 0.5, 1 } }, .{ .a = .{ 0.5, 1 }, .b = .{ 0.5, 0 } } };
const KY_PAIR_FAR = [_]primitives.OutlineEdge{ .{ .a = .{ 2, 0 }, .b = .{ 3, 0 } }, .{ .a = .{ 3, 0 }, .b = .{ 3, 1 } }, .{ .a = .{ 3, 1 }, .b = .{ 2, 1 } }, .{ .a = .{ 2, 1 }, .b = .{ 2, 0 } } };
const KY_PAIR_REACH: f64 = 3;
const KY_PAIR_FIND: f64 = 2;
const KY_PAIR_CASES = [_]struct { zones: f64, nudge: f64 = 0, refused: ?diagnostics.Code }{
    .{ .zones = 0.5, .refused = null },
    .{ .zones = 1, .nudge = -5e-15, .refused = .at_tolerance },
    .{ .zones = 1, .refused = .at_tolerance },
    .{ .zones = 1, .nudge = 5e-15, .refused = .at_tolerance },
    .{ .zones = 1.5, .refused = null },
};

/// The checker's edge-length rule as a verdict (find ky's review): an edge the minimum
/// feature size (the intersection tolerance) long, by an extrusion of the unit square
/// `KY_EDGE_SQUARE`, whose sides are its height long; the length in tolerances, a nudge
/// within D27's band, and what the checker refuses (null: made; a height within it is
/// refused as the argument first, `not_positive`). A turn's arc that short is refused
/// before it is made, its caps as near (`Turn.of`); a rectangle that narrow is decided by
/// the sketch's overlay before the checker, by its placement (kept upright, dropped as no
/// area turned a quarter or a half), a find of its own.
/// How far past the minimum feature size the box of the far-out case is high: past D27's
/// band of its coordinates in place (64 ulps of 1, 1.4e-14), within it 3e5 out (3.7e-9).
const KY_EDGE_HAIR: f64 = 1e-12;
const KY_EDGE_SQUARE = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
const KY_EDGE_CASES = [_]struct { tolerances: f64, nudge: f64 = 0, refused: ?diagnostics.Code }{
    .{ .tolerances = 0.75, .refused = .edge_too_short },
    .{ .tolerances = 0.9, .refused = .edge_too_short },
    .{ .tolerances = 1, .nudge = -5e-15, .refused = .at_tolerance },
    .{ .tolerances = 1, .refused = .at_tolerance },
    .{ .tolerances = 1, .nudge = 5e-15, .refused = .at_tolerance },
    .{ .tolerances = 1.5, .refused = null },
    .{ .tolerances = 2, .refused = null },
};

/// Find nt (the locus_solids smoke on 4f718eec): a plate's top 2 by 1 and a chamfer `NT_WIDE`
/// wide along its end, the plate's bottom rising at `slope` to the corner of the two, and a
/// box from `NT_BOX` over them, its bottom at z = 0. The top lies `top` intersection
/// tolerances over that bottom, the chamfer's far edge `drop` times that under the top.
/// `shift`: the box moved, a unit down (its top there, the intersection keeping the plate's
/// faces) and over the plate's corner or not.
const NtCase = struct {
    slope: f64 = NT_SLOPE,
    top: f64,
    drop: f64 = 2,
    shift: vec.Vec3 = vec.ZERO3,
    /// By `oracle.OPS`: the code each is refused with, or made.
    refused: [oracle.OPS.len]?diagnostics.Code,
};
const NT_WIDE: f64 = 8e-5;
const NT_BOX = [2]vec.Vec3{ .{ 1, -1, 0 }, .{ 3, 2, 1 } };
const NT_UNDER: vec.Vec3 = .{ 0, 0, -1 };
const NT_UNDER_CORNER: vec.Vec3 = .{ -2, 0, -1 };
/// The find's: the bottom's angle to the box's bottom, and the nudges two of D27's bands
/// inside the tolerance.
const NT_SLOPE: f64 = 0.0085;
const NT_NUDGE: f64 = 1.999999987210231e-5;
/// The bottom at the angular tolerance to the box's bottom (`1 − cos`), to rounding.
const NT_SLOPE_AT = @sqrt(1.0 / ((1.0 - tol.angle) * (1.0 - tol.angle)) - 1.0);
const NT_MADE = [oracle.OPS.len]?diagnostics.Code{ null, null, null };
const NT_AT = [oracle.OPS.len]?diagnostics.Code{ .at_tolerance, .at_tolerance, .at_tolerance };
const NT_NEAR = [oracle.OPS.len]?diagnostics.Code{ .below_feature_size, .below_feature_size, .below_feature_size };
/// The plate less the box: its bottom, back and three sides, and the chamfer beside the top.
const NT_LEFT_FACES = 6;
const NT_CASES = [_]NtCase{
    // The find's own nudge, and less of it, the top and the chamfer's far edge both within
    // the tolerance of the box's bottom: refused, the two joined, until find vc2
    .{ .top = NT_NUDGE / tol.xsect, .refused = NT_MADE },
    .{ .top = 0.9, .refused = NT_MADE },
    .{ .top = 0.9, .drop = 1, .refused = NT_MADE },
    .{ .top = 0.25, .drop = 2.5, .refused = NT_MADE },
    // The chamfer's far edge past the tolerance: the top alone in the box's plane
    .{ .top = 0.9, .drop = 2.5, .refused = NT_MADE },
    // The top at the tolerance, and past it: the paves' question
    .{ .top = 1, .refused = NT_AT },
    .{ .top = 1.1, .refused = NT_MADE },
    // The bottom's angle within the angular tolerance, at it and past it: decided alike, its
    // corners on the top's edge and the chamfer's off one line by the tolerance over the slope, 18
    // tolerances at 0.1
    .{ .slope = 0.001, .top = 0.9, .refused = NT_MADE },
    .{ .slope = 0.0141, .top = 0.9, .refused = NT_MADE },
    .{ .slope = NT_SLOPE_AT, .top = 0.9, .refused = NT_MADE },
    .{ .slope = 0.0142, .top = 0.9, .refused = NT_MADE },
    .{ .slope = 0.1, .top = 0.9, .refused = NT_MADE },
    // The box under the plate's top, its own top there, past the corner, which the
    // intersection leaves out; and over the corner, where the paves refuse the box's top
    // itself (`heldToPlane`), or make it where no rule holds
    .{ .top = 0.9, .shift = NT_UNDER, .refused = NT_MADE },
    .{ .top = 0.9, .shift = NT_UNDER_CORNER, .refused = NT_NEAR },
    .{ .top = 0.25, .drop = 2.5, .shift = NT_UNDER_CORNER, .refused = NT_NEAR },
    .{ .slope = 0.1, .top = 0.9, .shift = NT_UNDER_CORNER, .refused = NT_MADE },
};
/// The solids beside the find's that must not be refused, each with the find's box:
/// a face going on from the top and its chamfer on their other side, falling 0.0085 rad from
/// the corner; a top one face of the hull's, a corner of it 3e-5 off the line of two others
/// with the bottom (within the zone of its plane: no chamfer); and two wedges on one bottom's
/// plane, their tops `NT_WEDGE_TOP` tolerances over and under the box's bottom, hinged on
/// lines `2 NT_WEDGE_TOP xsect / slope` apart.
const NT_BESIDE = [_]vec.Vec3{ .{ 0, 0, NT_NUDGE }, .{ 0, 1, NT_NUDGE }, .{ 2, 0, NT_NUDGE }, .{ 2, 1, NT_NUDGE }, .{ 2, -NT_WIDE, -NT_NUDGE }, .{ -2 * NT_NUDGE / NT_SLOPE, -NT_WIDE, -NT_NUDGE }, .{ -2, 1, NT_NUDGE - 2 * NT_SLOPE }, .{ -2, -NT_WIDE, NT_NUDGE - 2 * NT_SLOPE }, .{ -2, -NT_WIDE, -1 }, .{ -2, 1, -1 }, .{ 2, -NT_WIDE, -1 }, .{ 2, 1, -1 } };
const NT_ONE_TOP: f64 = 5e-6;
const NT_ONE_OFF: f64 = 3e-5;
const NT_ONE_CORNER = [_]vec.Vec3{ .{ 0, 0, NT_ONE_TOP }, .{ 0, 1, NT_ONE_TOP }, .{ NT_ONE_OFF, 1 + 2 * tol.xsect, NT_ONE_TOP - NT_ONE_OFF * NT_SLOPE }, .{ 2, 0, NT_ONE_TOP }, .{ 2, 1 + 2 * tol.xsect, NT_ONE_TOP }, .{ 2, 0, NT_ONE_TOP - 2 * NT_SLOPE }, .{ 2, 1 + 2 * tol.xsect, NT_ONE_TOP - 2 * NT_SLOPE } };
const NT_WEDGE_TOP: f64 = 0.3;
const NT_WEDGE_TRIANGLES = [_][3]u32{ .{ 0, 1, 4 }, .{ 0, 4, 3 }, .{ 1, 2, 5 }, .{ 1, 5, 4 }, .{ 0, 3, 5 }, .{ 0, 5, 2 }, .{ 0, 2, 1 }, .{ 3, 4, 5 } };
/// A wedge whose flat top, two faces on either side of x = 1.5 (left apart, as a polyhedron's
/// are), is hinged with its bottom along y = 0, under the find's box moved by `NT_HINGE_SHIFT`
/// clear of the hinge; the middle one of the hinge's corners, both faces' own, `off`
/// intersection tolerances off the line of the other two (at the bottom's slope): a hinge,
/// one whose chord's middle is at the tolerance of it to rounding, and one plane.
const NT_HINGE_TOP: f64 = 0.75;
const NT_HINGE_SHIFT: vec.Vec3 = .{ 0, 1.5, 0 };
const NT_HINGE_TRIANGLES = [_][3]u32{ .{ 0, 1, 4 }, .{ 0, 4, 3 }, .{ 1, 2, 5 }, .{ 1, 5, 4 }, .{ 0, 6, 7 }, .{ 0, 7, 1 }, .{ 1, 7, 2 }, .{ 0, 3, 6 }, .{ 2, 7, 5 }, .{ 3, 4, 6 }, .{ 4, 7, 6 }, .{ 4, 5, 7 } };
const NT_HINGE_CASES = [_]struct { off: f64, refused: [oracle.OPS.len]?diagnostics.Code }{
    .{ .off = 0, .refused = NT_MADE },
    .{ .off = 0.9, .refused = NT_MADE },
    // Past the tolerance, and the middle of the chord between the ends within it of the
    // hinge still: sound by the rules, up to 1.5 tolerances; there to rounding and past it, the two
    // faces are left apart (find vc2)
    .{ .off = 1.0 / @sqrt(1.0 + NT_SLOPE * NT_SLOPE), .refused = NT_MADE },
    .{ .off = 1.4, .refused = NT_MADE },
    .{ .off = 1.5 / @sqrt(1.0 + NT_SLOPE * NT_SLOPE), .refused = NT_MADE },
    .{ .off = 1.6, .refused = NT_MADE },
};
/// The review of find nt's first rule: solids no face of which is in a coplanar group, the
/// faces of a polyhedron on one plane record, which a boolean's simplification may join. The
/// wedge's top over z = 0 hinged along a chain, its corners past the ends' line by `offs`
/// tolerances at `NT_JOINED_AT` of its length (as many as it has; `NT_SLOPE` for the
/// bottom), with a post through it and with a box clear of it.
const NT_JOINED_AT = [_]f64{ 0.25, 0.5, 0.75 };
const NT_CLEAR = [2]vec.Vec3{ .{ 5, 5, 5 }, .{ 6, 6, 6 } };
const NT_POST = [2]vec.Vec3{ .{ 0.3, 0.4, -1 }, .{ 0.6, 0.6, 1 } };
const NT_JOINED_CASES = [_]struct { offs: [3]f64, refused: [oracle.OPS.len]?diagnostics.Code }{
    .{ .offs = .{ 0, 0, 0 }, .refused = NT_MADE },
    .{ .offs = .{ 0, 0.9, 0 }, .refused = NT_MADE },
    .{ .offs = .{ 0, 2, 0 }, .refused = NT_MADE },
    // The first corner a tolerance off the chord of the two strips beside it, to rounding: left apart
    .{ .offs = .{ 2, 2, 2 }, .refused = NT_MADE },
    .{ .offs = .{ 0, 40, 0 }, .refused = NT_MADE },
    // Every corner within the tolerance of the line, on either side of it: two of them are
    // farther than the tolerance from the chain between them
    .{ .offs = .{ 0.95, -0.95, 0.95 }, .refused = NT_MADE },
    .{ .offs = .{ 0.4, -0.4, 0.4 }, .refused = NT_MADE },
};
/// The review's plate, `NT_PLATE_SIDE` by it holes of `NT_PLATE_HOLE_SIDES` sides, and its
/// wedge, sound and clear of the plate, a hinge corner 0.8 tolerances off the line of the others.
const NT_PLATE_SIDE = 16;
const NT_PLATE_HOLE_SIDES = 12;
const NT_PLATE_HOLE_R: f64 = 0.3;
const NT_PLATE_THICK: f64 = 5;
const NT_PLATE_WEDGE_AT = [_]f64{0.35};
const NT_PLATE_WEDGE_OFF = [_]f64{0.8};
const NT_PLATE_WEDGE: vec.Vec3 = .{ 0, 0, -9 };
const NT_PLATE_WEDGE_FACES = 5;
/// The review's block, its top four triangles on one plane record, and the hull on it, its
/// bottom at `NT_SLOPE` hinged on a chain whose middle corner is `off` tolerances out.
const NT_SPLIT_CORNERS = [_]vec.Vec3{ .{ 0, -1, 0 }, .{ 1.5, -1, 0 }, .{ 3, -1, 0 }, .{ 0, 2, 0 }, .{ 1.5, 2, 0 }, .{ 3, 2, 0 }, .{ 0, -1, -1 }, .{ 3, -1, -1 }, .{ 0, 2, -1 }, .{ 3, 2, -1 } };
const NT_SPLIT_TRIANGLES = [_][3]u32{ .{ 0, 1, 4 }, .{ 0, 4, 3 }, .{ 1, 2, 5 }, .{ 1, 5, 4 }, .{ 0, 6, 1 }, .{ 1, 6, 7 }, .{ 1, 7, 2 }, .{ 2, 7, 9 }, .{ 2, 9, 5 }, .{ 0, 3, 8 }, .{ 0, 8, 6 }, .{ 3, 4, 8 }, .{ 4, 9, 8 }, .{ 4, 5, 9 }, .{ 6, 8, 9 }, .{ 6, 9, 7 } };
const NT_SPLIT_CASES = [_]struct { off: f64, refused: [oracle.OPS.len]?diagnostics.Code }{
    .{ .off = 10, .refused = NT_MADE },
    .{ .off = 2, .refused = NT_MADE },
    .{ .off = 0, .refused = NT_MADE },
};
/// Find nx (the fix of nt, its probe): a plate's top 1 by `length`, `top` over z = 0, a
/// chamfer `wide` along its end falling `drop`, within the zone of the top's plane, and the
/// under face at `slope` meeting the two at their corner: the hull gave the top and the
/// chamfer one face, the under face lying on it. Kept apart (find oa) they are a sound solid,
/// 200 zones thick or more at its end, the chamfer 157 wide.
const NxCase = struct { top: f64, drop: f64, wide: f64, slope: f64, length: f64 = 2 };
const NX_TOP: f64 = 3.5226260929731788e-6;
const NX_DROP: f64 = NX_TOP + 3.170915992999107e-6;
const NX_WIDE: f64 = 0.0015663249993013335;
const NX_SLOPE: f64 = 0.012294142411830513 / 2.0 + NX_TOP / 2.0;
const NX_CASES = [_]NxCase{
    .{ .top = NX_TOP, .drop = NX_DROP, .wide = NX_WIDE, .slope = NX_SLOPE },
    .{ .top = NX_TOP, .drop = NX_DROP, .wide = 10 * NX_WIDE, .slope = NX_SLOPE },
    .{ .top = NX_TOP, .drop = NX_DROP, .wide = NX_WIDE, .slope = 0.001 },
    .{ .top = 0, .drop = NX_DROP / 2, .wide = NX_WIDE, .slope = NX_SLOPE, .length = 1 },
    // The bottom's angle past the angular tolerance: the two faces have a line
    .{ .top = NX_TOP, .drop = NX_DROP, .wide = NX_WIDE, .slope = 0.0142 },
    // The chamfer a face of its own
    .{ .top = NX_TOP, .drop = 5e-5, .wide = NX_WIDE, .slope = NX_SLOPE },
};
/// Find lb's check (the locus_solids smoke on 13ca768f): the box from (2, 1, 2) to (4, 3, 3)
/// scaled (0.5, 1, 1), moved (0, 1, 1) and nudged `LB_BOX_NUDGE` along x, united with the
/// hull of `LB_HULL_POINTS` nudged `LB_HULL_NUDGE_X` along x, down y by the edge's length
/// and up z by `LB_HULL_UP`, turned about z (`LB_HULL_TURNS`) and mirrored or not. The hull
/// up by half the edge's length or more, the union keeps the edge: its cluster's merge is
/// refused. The length is the minimum feature size and `bands` of D27's bands at the
/// union's extent (`LB_EXTENT`, its corner (4, 4, 4)).
const LB_BOX_NUDGE: f64 = 2.000000005684342e-5;
const LB_HULL_POINTS = [_]vec.Vec3{ .{ 4, 4, 2 }, .{ 1, 3, 0 }, .{ 2, 4, 3 }, .{ 2, 1, 0 }, .{ 2, 4, 3 }, .{ 3, 4, 4 } };
const LB_HULL_NUDGE_X: f64 = 1.9999999943156583e-5;
const LB_HULL_UP: f64 = 1.1e-5;
const LB_EXTENT: f64 = 6.928;
const LB_HULL_TURNS = [_]f64{ 0, 0.3, std.math.pi / 2.0, 2.3 };
const LbHullWant = struct { err: ?anyerror = null, code: ?diagnostics.Code = null };
const LbHullCase = struct { bands: f64, want: LbHullWant };
/// The whole boolean: the paves refuse the edge themselves where it is clearly short, and
/// at the tolerance to their band, the checker's own (`check.extentOf`, find lg; at the
/// largest coordinate, 0.58 of it in place and up to 0.82 turned, an edge past it was left
/// for the checker and refused by design, where it was `NotValid`).
const LB_BOOLEAN_CASES = [_]LbHullCase{
    .{ .bands = -2, .want = .{ .err = error.TooSmallEdge, .code = .edge_too_short } },
    .{ .bands = -0.9, .want = .{ .err = error.Degenerate, .code = .at_tolerance } },
    .{ .bands = -0.5, .want = .{ .err = error.Degenerate, .code = .at_tolerance } },
    .{ .bands = 0.5, .want = .{ .err = error.Degenerate, .code = .at_tolerance } },
    .{ .bands = 0.9, .want = .{ .err = error.Degenerate, .code = .at_tolerance } },
    .{ .bands = 2, .want = .{} },
};
/// Simplification alone: the union made at a zone of `LB_FINE_ZONE`, whose minimum feature
/// size is past `LB_HULL_UP` and under the edge's length, then simplified and checked at
/// the default zone, so that no pave decides the edge first; `LB_CLEARLY_SHORT` bands is
/// 5e-6 under the minimum.
const LB_FINE_ZONE: f64 = 6e-6;
const LB_CLEARLY_SHORT: f64 = -5e-6 / canonical.roundingAt(LB_EXTENT);
const LB_SIMPLIFY_CASES = [_]LbHullCase{
    .{ .bands = LB_CLEARLY_SHORT, .want = .{ .err = error.TooSmallEdge, .code = .edge_too_short } },
    .{ .bands = -2, .want = .{ .err = error.TooSmallEdge, .code = .edge_too_short } },
    .{ .bands = -0.5, .want = .{ .err = error.TooSmallEdge, .code = .at_tolerance } },
    .{ .bands = 0.5, .want = .{ .err = error.TooSmallEdge, .code = .at_tolerance } },
    .{ .bands = 2, .want = .{} },
};

test "Fuzz overlay: the oracle on a nesting find of 2026-11-12, two arcs meeting a rounding above the ray" {
    // overlay_test.zig's case: a region whose dents meet at a vertex a rounding above
    // y = −0.5, a sliver touching it there, and a second input whose leftmost vertex lies
    // at y = −0.5. With its outside nested in the plane, the second input's face was
    // labelled outside the first's region, where a point inside it counts the first
    // input's edges once. (The other nesting find of that day, a lens beside two arcs'
    // lowest point, went wrong in the sketch builder's nesting of its boundary, after the
    // overlay: the sheet overlap rule sees that one.)
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    const r = 2.1213203435596424;
    const v: Vec2 = .{ 3.3708286933869704, -0.4999999999999998 };
    const inputs = [2][]const overlay_mod.InputEdge{
        &.{
            .{ .a = v, .b = .{ 3.566037735849056, -1.0188679245283017 }, .arc = .{ .c = .{ 1.5, -1.5 }, .r = r, .ccw = false } },
            .{ .a = .{ 3.566037735849056, -1.0188679245283017 }, .b = .{ 7, -1.5 } },
            .{ .a = .{ 7, -1.5 }, .b = .{ 7, 1 } },
            .{ .a = .{ 7, 1 }, .b = .{ 3.6213203435596424, 0.5 } },
            .{ .a = .{ 3.6213203435596424, 0.5 }, .b = v, .arc = .{ .c = .{ 1.5, 0.5 }, .r = r, .ccw = false } },
            .{ .a = v, .b = .{ 3, 0 }, .arc = .{ .c = .{ 1.5, -1.5 }, .r = r, .ccw = true } },
            .{ .a = .{ 3, 0 }, .b = .{ 3.2926829268292686, -0.6341463414634141 } },
            .{ .a = .{ 3.2926829268292686, -0.6341463414634141 }, .b = v, .arc = .{ .c = .{ 1.5, 0.5 }, .r = r, .ccw = true } },
        },
        &.{
            .{ .a = .{ 4, -0.5 }, .b = .{ 5, -0.8 } },
            .{ .a = .{ 5, -0.8 }, .b = .{ 6, -0.5 } },
            .{ .a = .{ 6, -0.5 }, .b = .{ 5, 0 } },
            .{ .a = .{ 5, 0 }, .b = .{ 4, -0.5 } },
        },
    };
    var own_area: [2]f64 = @splat(0);
    var perimeter: [2]f64 = @splat(0);
    for (inputs, 0..) |edges_k, k| {
        _ = try o.addInput();
        for (edges_k) |e| {
            try o.addEdge(e);
            own_area[k] += greenTerm(e, edges_k[0].a) / 2;
            perimeter[k] += edgeLength(e);
        }
    }
    try o.run();
    try expectWeighed(&o, &own_area, &perimeter);
    try expectLabels(&o, &inputs);
}

/// Runs the overlay of `inputs` and checks it against the oracle: each input's area weighed
/// by the faces' windings, each face labelled by a point in it.
fn expectOverlayOracle(inputs: []const []const overlay_mod.InputEdge) !void {
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    var own_area: [8]f64 = @splat(0);
    var perimeter: [8]f64 = @splat(0);
    for (inputs, 0..) |edges_k, k| {
        _ = try o.addInput();
        for (edges_k) |e| {
            try o.addEdge(e);
            own_area[k] += greenTerm(e, edges_k[0].a) / 2;
            perimeter[k] += edgeLength(e);
        }
    }
    try o.run();
    try expectWeighed(&o, own_area[0..inputs.len], perimeter[0..inputs.len]);
    try expectLabels(&o, inputs);
}

test "Fuzz overlay: an arc given in two pieces that lap past a full turn keeps both turns, not the lap alone (find il)" {
    // The locus_overlay nightly's find il (run 48435490361, run 241251 of its worker):
    // input 2's arc about (4.375, 1.375) given as 270° from (3.25, 1.75) to (4.75, 2.5)
    // and 127° on to (3.25, 1), the vertex between them smooth. Joined there into one
    // given edge, the arc from (3.25, 1.75) to (3.25, 1) was the 37° lap: the input's area
    // 3.6512 weighed −0.7667, a full circle short. Inputs 0 and 1 hold whole circles in
    // halves and quarters, which stay smooth.
    talloc.begin();
    defer talloc.end();
    const v0: Vec2 = .{ 5e-324, 1 };
    const c0: Vec2 = .{ 5e-324, 5.5 };
    const c2: Vec2 = .{ 4.375, 1.375 };
    const r2 = 1.1858541225631423;
    const inputs = [3][]const overlay_mod.InputEdge{
        &.{
            .{ .a = .{ 4.5, 2.75 }, .b = .{ 4.5, 5.5 } },
            .{ .a = .{ 4.5, 5.5 }, .b = v0, .arc = .{ .c = .{ 0, 5.5 }, .r = 4.5, .ccw = false } },
            .{ .a = v0, .b = .{ 2.75, 1.5 } },
            .{ .a = .{ 2.75, 1.5 }, .b = .{ 2.5, 3.5 }, .arc = .{ .c = .{ 3.625, 2.625 }, .r = 1.4252192813739224, .ccw = true } },
            .{ .a = .{ 2.5, 3.5 }, .b = .{ 3.25, 6 }, .arc = .{ .c = .{ 4.125, 4.375 }, .r = 1.845602882529175, .ccw = true } },
            .{ .a = .{ 3.25, 6 }, .b = .{ 4.5, 2.75 }, .arc = .{ .c = .{ 2.25, 3.75 }, .r = 2.462214450449026, .ccw = true } },
            .{ .a = .{ 0.25, 5.5 }, .b = .{ -4.592425496802574e-17, 5.25 }, .arc = .{ .c = c0, .r = 0.25, .ccw = false } },
            .{ .a = .{ -4.592425496802574e-17, 5.25 }, .b = .{ -0.25, 5.5 }, .arc = .{ .c = c0, .r = 0.25, .ccw = false } },
            .{ .a = .{ -0.25, 5.5 }, .b = .{ 1.5308084989341915e-17, 5.75 }, .arc = .{ .c = c0, .r = 0.25, .ccw = false } },
            .{ .a = .{ 1.5308084989341915e-17, 5.75 }, .b = .{ 0.25, 5.5 }, .arc = .{ .c = c0, .r = 0.25, .ccw = false } },
        },
        &.{
            .{ .a = .{ 6, 0 }, .b = .{ 5.5, 3.061616997868383e-17 }, .arc = .{ .c = .{ 5.75, 0 }, .r = 0.25, .ccw = true } },
            .{ .a = .{ 5.5, 3.061616997868383e-17 }, .b = .{ 6, 0 }, .arc = .{ .c = .{ 5.75, 0 }, .r = 0.25, .ccw = true } },
            .{ .a = .{ 5.75, 3 }, .b = .{ 1.25, 1.5 } },
            .{ .a = .{ 1.25, 1.5 }, .b = .{ 1.75, 5.5 }, .arc = .{ .c = .{ -0.5, 3.75 }, .r = 2.850438562747845, .ccw = true } },
            .{ .a = .{ 1.75, 5.5 }, .b = .{ 1.25, 2.75 }, .arc = .{ .c = .{ 2.1875, 4 }, .r = 1.5625, .ccw = true } },
            .{ .a = .{ 1.25, 2.75 }, .b = .{ 0, 1.75 }, .arc = .{ .c = .{ 0.875, 1.9375 }, .r = 0.8948638164547721, .ccw = false } },
            .{ .a = .{ 0, 1.75 }, .b = .{ 3, 3.25 } },
            .{ .a = .{ 3, 3.25 }, .b = .{ 5.75, 3 }, .arc = .{ .c = .{ 4.5, 4.5 }, .r = 1.9525624189766635, .ccw = true } },
        },
        &.{
            .{ .a = .{ 4.500000000000001, 0 }, .b = .{ 2.25, 4.5 }, .arc = .{ .c = .{ 4.5, 2.8125 }, .r = 2.8125, .ccw = false } },
            .{ .a = .{ 2.25, 4.5 }, .b = .{ 5.75, 1 } },
            .{ .a = .{ 5.75, 1 }, .b = .{ 1.25, 2 }, .arc = .{ .c = .{ 3, -0.75 }, .r = 3.2596012026013246, .ccw = true } },
            .{ .a = .{ 1.25, 2 }, .b = .{ 6, 3.75 }, .arc = .{ .c = .{ 3.1875, 4.0625 }, .r = 2.829807855667943, .ccw = true } },
            .{ .a = .{ 6, 3.75 }, .b = .{ 1, 0 } },
            .{ .a = .{ 1, 0 }, .b = .{ 0.75, 4.75 } },
            .{ .a = .{ 0.75, 4.75 }, .b = .{ 1.5, 4.25 }, .arc = .{ .c = .{ 1.375, 4.875 }, .r = 0.6373774391990981, .ccw = false } },
            .{ .a = .{ 1.5, 4.25 }, .b = .{ 4.500000000000001, 0 }, .arc = .{ .c = .{ 4.0625, 2.875 }, .r = 2.9080975310329604, .ccw = true } },
            .{ .a = .{ 1.5, 5.75 }, .b = .{ 1.75, 4.25 } },
            .{ .a = .{ 1.75, 4.25 }, .b = .{ 2.25, 3.5 } },
            .{ .a = .{ 2.25, 3.5 }, .b = .{ 4.750000000000001, 6 } },
            .{ .a = .{ 4.750000000000001, 6 }, .b = .{ 0.75, 2.5 } },
            .{ .a = .{ 0.75, 2.5 }, .b = .{ 3.25, 1.75 } },
            .{ .a = .{ 3.25, 1.75 }, .b = .{ 4.75, 2.5 }, .arc = .{ .c = c2, .r = r2, .ccw = true } },
            .{ .a = .{ 4.75, 2.5 }, .b = .{ 3.25, 1 }, .arc = .{ .c = c2, .r = r2, .ccw = true } },
            .{ .a = .{ 3.25, 1 }, .b = .{ 1.5, 5.75 } },
        },
    };
    try expectOverlayOracle(&inputs);
}

/// A placement of find il's family: mirrored in x, turned `quarters` quarter turns
/// exactly, moved by `at`.
const IlPlacement = struct {
    mirrored: bool,
    quarters: usize,
    at: Vec2,

    fn point(self: IlPlacement, p: Vec2) Vec2 {
        var q = p;
        if (self.mirrored) q[0] = -q[0];
        for (0..self.quarters) |_| {
            const was = q;
            q = .{ -was[1], was[0] };
        }
        return vec.add2(q, self.at);
    }

    fn edge(self: IlPlacement, e: overlay_mod.InputEdge) overlay_mod.InputEdge {
        var placed: overlay_mod.InputEdge = .{ .a = self.point(e.a), .b = self.point(e.b) };
        if (e.arc) |arc| placed.arc = .{ .c = self.point(arc.c), .r = arc.r, .ccw = arc.ccw != self.mirrored };
        return placed;
    }
};

fn ilOnCircle(c: Vec2, r: f64, turn: f64) Vec2 {
    const angle = 2 * std.math.pi * turn;
    return .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
}

test "Fuzz overlay: arcs of one circle joined at smooth vertices weigh their own area lapping or not, crossed by a line or an arc near the joint, mirrored, turned and far (find il's family)" {
    // A smooth vertex's arcs are one arc, and an arc turns less than once: a run of them
    // turning further laps itself, and its vertices are plain. The run's pieces share their
    // ends' bits and their circle, so the vertices between them are smooth wherever the
    // run lies; the crossers meet the run's circle on the vertex between its first two
    // pieces, half a zone along from it (the crossing's vertex takes the smooth one's
    // place) and three zones along.
    talloc.begin();
    defer talloc.end();
    const centre: Vec2 = .{ 0, 0 };
    var run_edges: [8]overlay_mod.InputEdge = undefined;
    var crosser_edges: [4]overlay_mod.InputEdge = undefined;
    for (IL_RUNS, 0..) |turns, run| for ([_]?usize{ null, 0, 1 }) |crosser| for (IL_NEAR_ZONES) |near| for ([_]bool{ false, true }) |mirrored| for (0..IL_QUARTERS) |quarters| for ([_]Vec2{ .{ 0, 0 }, IL_FAR }) |at| {
        if (crosser == null and near != IL_NEAR_ZONES[0]) continue;
        errdefer std.debug.print("run {d}, crosser {?d}, {d} zones from the joint, mirrored {}, {d} quarter turns, at {any}\n", .{ run, crosser, near, mirrored, quarters, at });
        const placed: IlPlacement = .{ .mirrored = mirrored, .quarters = quarters, .at = at };
        // The run, closed by a line where it does not end at its start
        var n: usize = 0;
        var from = ilOnCircle(centre, IL_RADIUS, IL_START);
        var turned: f64 = IL_START;
        const start = from;
        const arc: overlay_mod.Arc = .{ .c = centre, .r = IL_RADIUS, .ccw = true };
        var whole: f64 = 0;
        for (turns) |t| whole += t;
        const closes = @abs(whole - @round(whole)) < IL_CLOSES;
        for (turns, 0..) |t, k| {
            turned += t;
            const to = if (k + 1 == turns.len and closes) start else ilOnCircle(centre, IL_RADIUS, turned);
            run_edges[n] = placed.edge(.{ .a = from, .b = to, .arc = arc });
            n += 1;
            from = to;
        }
        if (from[0] != start[0] or from[1] != start[1]) {
            run_edges[n] = placed.edge(.{ .a = from, .b = start });
            n += 1;
        }
        // The crosser through the circle `near` zones along from the joint
        const joint_turn = IL_START + turns[0];
        const meet = ilOnCircle(centre, IL_RADIUS, joint_turn + near * tol.zone / (2 * std.math.pi * IL_RADIUS));
        var m: usize = 0;
        if (crosser) |kind| {
            const out = vec.scale2(meet, 1 / IL_RADIUS);
            const along: Vec2 = .{ -out[1], out[0] };
            if (kind == 0) {
                // A thin triangle whose first side lies along the radius through the meeting
                const inside = vec.addScaled2(meet, out, -IL_LINE_REACH * IL_RADIUS);
                const outside = vec.addScaled2(meet, out, IL_LINE_REACH * IL_RADIUS);
                const corner = vec.addScaled2(outside, along, IL_LINE_REACH * IL_RADIUS);
                crosser_edges[0] = placed.edge(.{ .a = inside, .b = outside });
                crosser_edges[1] = placed.edge(.{ .a = outside, .b = corner });
                crosser_edges[2] = placed.edge(.{ .a = corner, .b = inside });
                m = 3;
            } else {
                // A whole circle in halves through the meeting, its centre off the radius
                const dir = vec.add2(vec.scale2(out, @cos(IL_CROSSER_SLANT)), vec.scale2(along, @sin(IL_CROSSER_SLANT)));
                const c = vec.addScaled2(meet, dir, IL_CROSSER_RADIUS);
                const east: Vec2 = .{ c[0] + IL_CROSSER_RADIUS, c[1] };
                const west: Vec2 = .{ c[0] - IL_CROSSER_RADIUS, c[1] };
                const circle: overlay_mod.Arc = .{ .c = c, .r = IL_CROSSER_RADIUS, .ccw = true };
                crosser_edges[0] = placed.edge(.{ .a = east, .b = west, .arc = circle });
                crosser_edges[1] = placed.edge(.{ .a = west, .b = east, .arc = circle });
                m = 2;
            }
        }
        const inputs = [2][]const overlay_mod.InputEdge{ run_edges[0..n], crosser_edges[0..m] };
        try expectOverlayOracle(inputs[0..if (m == 0) 1 else 2]);
    };
}

/// A rigid placement of find iu's family: mirrored in x, then turned by `turn` (cosine and
/// sine), then shifted by `at`.
const IuPlacement = struct {
    mirrored: bool,
    turn: Vec2,
    at: Vec2,

    fn point(self: IuPlacement, p: Vec2) Vec2 {
        const q: Vec2 = if (self.mirrored) .{ -p[0], p[1] } else p;
        return test_helpers.movedPoint(q, self.turn, self.at);
    }

    fn edge(self: IuPlacement, e: overlay_mod.InputEdge) overlay_mod.InputEdge {
        var placed: overlay_mod.InputEdge = .{ .a = self.point(e.a), .b = self.point(e.b) };
        if (e.arc) |arc| placed.arc = .{ .c = self.point(arc.c), .r = arc.r, .ccw = arc.ccw != self.mirrored };
        return placed;
    }
};

/// The overlay of `inputs` placed by `placed`, checked by the oracle (`expectOverlayOracle`):
/// its vertices, edges and faces. The vertices are those an edge ends at: the overlay keeps
/// points no edge ends at (a smooth vertex gone, `Overlay.Joint`), how many by the frame
/// (iu's family's outside touch with the pieces turned, 1e3 out: 5 points for 4, the
/// edges and faces the same).
fn iuCounts(inputs: []const []const overlay_mod.InputEdge, placed: IuPlacement) ![3]usize {
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    var own_area: [8]f64 = @splat(0);
    var perimeter: [8]f64 = @splat(0);
    var given: [8][16]overlay_mod.InputEdge = undefined;
    var moved: [8][]const overlay_mod.InputEdge = undefined;
    for (inputs, 0..) |edges_k, k| {
        _ = try o.addInput();
        for (edges_k, 0..) |e, i| {
            given[k][i] = placed.edge(e);
            try o.addEdge(given[k][i]);
            own_area[k] += greenTerm(given[k][i], given[k][0].a) / 2;
            perimeter[k] += edgeLength(given[k][i]);
        }
        moved[k] = given[k][0..edges_k.len];
    }
    try o.run();
    try expectWeighed(&o, own_area[0..inputs.len], perimeter[0..inputs.len]);
    try expectLabels(&o, moved[0..inputs.len]);
    const used = try talloc.allocator().alloc(bool, o.points.items.len);
    defer talloc.allocator().free(used);
    @memset(used, false);
    for (o.edges.items) |e| {
        used[e.a] = true;
        used[e.b] = true;
    }
    return .{ std.mem.count(bool, used, &.{true}), o.edges.items.len, o.faces.items.len };
}

test "Fuzz overlay: a circle's halves crossed by another circle exactly at their smooth vertex keep the crossing moved whole, the map planar and labelled as in place (find iu)" {
    talloc.begin();
    defer talloc.end();
    const in_place = try iuCounts(&IU_ARRANGEMENT, .{ .mirrored = false, .turn = .{ 1, 0 }, .at = .{ 0, 0 } });
    const moved = try iuCounts(&IU_ARRANGEMENT, .{ .mirrored = false, .turn = .{ @cos(IU_TURN), @sin(IU_TURN) }, .at = IU_SHIFT });
    try testing.expectEqual(in_place, moved);
}

test "Fuzz overlay: a circle's halves crossed by another circle exactly at their smooth vertex keep the crossing turned a quarter, a face labelled as in place (find iv)" {
    talloc.begin();
    defer talloc.end();
    const in_place = try iuCounts(&IV_ARRANGEMENT, .{ .mirrored = false, .turn = .{ 1, 0 }, .at = .{ 0, 0 } });
    const moved = try iuCounts(&IV_ARRANGEMENT, .{ .mirrored = false, .turn = .{ @cos(IV_TURN), @sin(IV_TURN) }, .at = IU_SHIFT });
    try testing.expectEqual(in_place, moved);
}

test "Fuzz overlay: a circle touched inside off its vertex is one map whichever way the circle is given, each circle's smooth vertex opposite its one vertex of its own (find iw)" {
    talloc.begin();
    defer talloc.end();
    const angle = IW_ZONES_OFF * tol.zone;
    const c = test_helpers.movedPoint(.{ IW_RADIUS - 1, 0 }, .{ @cos(angle), @sin(angle) }, .{ 0, 0 });
    const east = vec.add2(c, .{ IW_RADIUS, 0 });
    const west = vec.sub2(c, .{ IW_RADIUS, 0 });
    const inner: overlay_mod.Arc = .{ .c = c, .r = IW_RADIUS, .ccw = true };
    const touching = [2]overlay_mod.InputEdge{ .{ .a = east, .b = west, .arc = inner }, .{ .a = west, .b = east, .arc = inner } };
    var counts: [2][3]usize = undefined;
    for ([_]bool{ false, true }, &counts) |ccw, *n| {
        const unit: overlay_mod.Arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = ccw };
        const halves = [2]overlay_mod.InputEdge{ .{ .a = .{ -1, 0 }, .b = .{ 1, 0 }, .arc = unit }, .{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = unit } };
        const inputs = [2][]const overlay_mod.InputEdge{ &halves, &touching };
        errdefer std.debug.print("the unit circle counter-clockwise: {}\n", .{ccw});
        n.* = try iuCounts(&inputs, .{ .mirrored = false, .turn = .{ 1, 0 }, .at = .{ 0, 0 } });
    }
    try testing.expectEqual(counts[0], counts[1]);
}

test "Fuzz overlay: a circle in pieces crossed or touched by another curve at a vertex between its pieces or near it is one map in every placement, mirrored, turned, far and either first (finds iu and iv's family)" {
    talloc.begin();
    defer talloc.end();
    var seam_edges: [4]overlay_mod.InputEdge = undefined;
    var crosser_edges: [2]overlay_mod.InputEdge = undefined;
    for (IU_CASES, 0..) |case, kind| for (IU_NEAR_ZONES) |near| for (IU_SEAM_TURNS) |seam_turn| {
        if (!case.varied and (near != 0 or seam_turn != 0)) continue;
        const seam = case.seam;
        // The circle's pieces from `from` turned, its points exact where they are on the grid
        const start = test_helpers.movedPoint(vec.sub2(seam.from, seam.c), .{ @cos(seam_turn), @sin(seam_turn) }, .{ 0, 0 });
        for (0..seam.pieces) |k| {
            var ends: [2]Vec2 = undefined;
            for (&ends, [2]usize{ k, k + 1 }) |*p, at| {
                const angle = 2 * std.math.pi * @as(f64, @floatFromInt(at % seam.pieces)) / @as(f64, @floatFromInt(seam.pieces));
                const turned = test_helpers.movedPoint(start, .{ @round(@cos(angle)), @round(@sin(angle)) }, seam.c);
                p.* = turned;
            }
            const arc: overlay_mod.Arc = .{ .c = seam.c, .r = seam.r, .ccw = seam.ccw };
            seam_edges[k] = if (seam.ccw) .{ .a = ends[0], .b = ends[1], .arc = arc } else .{ .a = ends[1], .b = ends[0], .arc = arc };
        }
        // The crosser turned about the circle's centre by `near` zones along the circle
        const angle = near * tol.zone / seam.r;
        const spin: Vec2 = .{ @cos(angle), @sin(angle) };
        const shape = case.crosser;
        const c = test_helpers.movedPoint(vec.sub2(shape.c, seam.c), spin, seam.c);
        const arc: overlay_mod.Arc = .{ .c = c, .r = shape.r, .ccw = shape.ccw };
        if (shape.arc) |ends| {
            crosser_edges = .{ .{ .a = ends[0], .b = ends[1], .arc = arc }, .{ .a = ends[1], .b = ends[0] } };
        } else {
            const meet = test_helpers.movedPoint(vec.sub2(case.meets, seam.c), spin, seam.c);
            const split = if (shape.split_at_meeting) meet else vec.add2(c, .{ shape.r, 0 });
            const opposite = vec.sub2(vec.scale2(c, 2), split);
            crosser_edges = .{ .{ .a = split, .b = opposite, .arc = arc }, .{ .a = opposite, .b = split, .arc = arc } };
        }
        var reference: ?[3]usize = null;
        for ([_]bool{ false, true }) |crosser_first| for ([_]bool{ false, true }) |mirrored| for (0..IU_TURN_STEPS + IU_TURNS.len + IU_QUARTERS.len) |t| for (IU_SHIFTS) |at| {
            const by: Vec2 = if (t < IU_TURN_STEPS) turn: {
                const turn = 2 * std.math.pi * @as(f64, @floatFromInt(t)) / IU_TURN_STEPS;
                break :turn .{ @cos(turn), @sin(turn) };
            } else if (t < IU_TURN_STEPS + IU_TURNS.len) .{ @cos(IU_TURNS[t - IU_TURN_STEPS]), @sin(IU_TURNS[t - IU_TURN_STEPS]) } else IU_QUARTERS[t - IU_TURN_STEPS - IU_TURNS.len];
            errdefer std.debug.print("case {d}, {d} zones off, pieces turned {d}, crosser first {}, mirrored {}, turn {d} ({any}), at {any}\n", .{ kind, near, seam_turn, crosser_first, mirrored, t, by, at });
            const inputs: [2][]const overlay_mod.InputEdge = if (crosser_first) .{ &crosser_edges, seam_edges[0..seam.pieces] } else .{ seam_edges[0..seam.pieces], &crosser_edges };
            const counts = try iuCounts(&inputs, .{ .mirrored = mirrored, .turn = by, .at = at });
            if (shape.touch and vec.length2(at) > IU_TOUCH_COUNTED_WITHIN) continue;
            if (reference) |r| try testing.expectEqual(r, counts) else reference = counts;
        };
    };
}

test "Fuzz overlay: a whole circle's smooth vertex placed opposite its one vertex of its own exactly onto a vertex of the same ring gives way to it, the circle cut there (find jc)" {
    talloc.begin();
    defer talloc.end();
    const inputs = [1][]const overlay_mod.InputEdge{&JC_RING};
    try expectOverlayOracle(&inputs);
}

/// Find jc's family's point `q` of index `k` (`JC_Q_COUNT`).
fn jcQ(k: usize) Vec2 {
    if (k == 0) return .{ 1, 0 };
    if (k < 1 + 3 * JC_NEAR_ZONES.len) {
        const off = JC_NEAR_ZONES[(k - 1) / 3] * tol.zone;
        return switch ((k - 1) % 3) {
            0 => .{ @cos(off), @sin(off) },
            1 => .{ 1 + off, 0 },
            else => .{ 1 - off, 0 },
        };
    }
    return JC_AWAY[k - 1 - 3 * JC_NEAR_ZONES.len];
}

/// Find jc's family's edges given `order`: the circle in two arcs through `smooth`
/// (`ccw` or not) and the lens to `q`, as one input's ring (from `smooth` round to the
/// vertex, over the lens and back, round to `smooth`, as the find was drawn), that ring
/// reversed, or two inputs. The edges into `edges`; the inputs returned.
fn jcInputs(order: JcOrder, smooth: Vec2, ccw: bool, q: Vec2, edges: *[4]overlay_mod.InputEdge) [2][]const overlay_mod.InputEdge {
    const circle: overlay_mod.Arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = ccw };
    const middle = vec.scale2(vec.add2(JC_VERTEX, q), 0.5);
    const half = vec.sub2(q, middle);
    const square: Vec2 = .{ -half[1], half[0] };
    var lens: [2]overlay_mod.Arc = undefined;
    for (&lens, JC_LENS_BULGES, [2]bool{ false, true }) |*arc, bulge, lens_ccw| {
        const c = vec.addScaled2(middle, square, bulge);
        arc.* = .{ .c = c, .r = vec.distance2(c, JC_VERTEX), .ccw = lens_ccw };
    }
    const to_smooth: overlay_mod.InputEdge = .{ .a = JC_VERTEX, .b = smooth, .arc = circle };
    const from_smooth: overlay_mod.InputEdge = .{ .a = smooth, .b = JC_VERTEX, .arc = circle };
    const out: overlay_mod.InputEdge = .{ .a = JC_VERTEX, .b = q, .arc = lens[0] };
    const back: overlay_mod.InputEdge = .{ .a = q, .b = JC_VERTEX, .arc = lens[1] };
    switch (order) {
        .ring => edges.* = .{ from_smooth, out, back, to_smooth },
        .ring_reversed => for (edges, [4]overlay_mod.InputEdge{ to_smooth, back, out, from_smooth }) |*e, given| {
            const arc = given.arc.?;
            e.* = .{ .a = given.b, .b = given.a, .arc = .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw } };
        },
        .circle_first => edges.* = .{ to_smooth, from_smooth, out, back },
        .lens_first => edges.* = .{ out, back, to_smooth, from_smooth },
    }
    return switch (order) {
        .ring, .ring_reversed => .{ edges[0..4], edges[4..4] },
        .circle_first, .lens_first => .{ edges[0..2], edges[2..4] },
    };
}

test "Fuzz overlay: a whole circle with one vertex of its own and curves meeting opposite it, near it or away, is one map given as a ring, reversed or as two inputs either first, mirrored, turned and far (find jc's family)" {
    talloc.begin();
    defer talloc.end();
    var edges: [4]overlay_mod.InputEdge = undefined;
    for (0..JC_Q_COUNT) |k| {
        const q = jcQ(k);
        var reference: ?[3]usize = null;
        for (JC_SMOOTH) |smooth| for ([_]bool{ false, true }) |ccw| for (std.enums.values(JcOrder)) |order| for ([_]bool{ false, true }) |mirrored| for (0..IU_TURN_STEPS + IU_TURNS.len + IU_QUARTERS.len) |t| for (IU_SHIFTS) |at| {
            const by: Vec2 = if (t < IU_TURN_STEPS) turn: {
                const turn = 2 * std.math.pi * @as(f64, @floatFromInt(t)) / IU_TURN_STEPS;
                break :turn .{ @cos(turn), @sin(turn) };
            } else if (t < IU_TURN_STEPS + IU_TURNS.len) .{ @cos(IU_TURNS[t - IU_TURN_STEPS]), @sin(IU_TURNS[t - IU_TURN_STEPS]) } else IU_QUARTERS[t - IU_TURN_STEPS - IU_TURNS.len];
            errdefer std.debug.print("q {d} ({any}), smooth {any}, ccw {}, {t}, mirrored {}, turn {d} ({any}), at {any}\n", .{ k, q, smooth, ccw, order, mirrored, t, by, at });
            const inputs = jcInputs(order, smooth, ccw, q, &edges);
            const given = if (inputs[1].len == 0) inputs[0..1] else inputs[0..2];
            const counts = try iuCounts(given, .{ .mirrored = mirrored, .turn = by, .at = at });
            if (reference) |r| try testing.expectEqual(r, counts) else reference = counts;
        };
    }
}

test "Fuzz overlay: a circle given twice by one input, its halves' ends welded at one vertex of four, is cut there as a plain vertex, another input's arc along it past that vertex cut with it (find jm)" {
    talloc.begin();
    defer talloc.end();
    try expectOverlayOracle(&JM_INPUTS);
}

/// Find jm's family's edges: the doubled circle's two copies (the first counter-clockwise
/// or not, the second the same way round or the other, its ends `nudge` zones along the
/// circle, given first or second) as one input or two (`apart`), and `along` as another,
/// first or last. The edges into `doubled` and `other`; the inputs, `count` of them,
/// returned.
fn jmInputs(nudge: f64, first_ccw: bool, same_way: bool, nudged_first: bool, apart: bool, along: JmAlong, along_first: bool, doubled: *[4]overlay_mod.InputEdge, other: *[2]overlay_mod.InputEdge) struct { inputs: [3][]const overlay_mod.InputEdge, count: usize } {
    const angle = nudge * tol.zone;
    const ends = [2][2]Vec2{ .{ .{ 1, 0 }, .{ -1, 0 } }, .{ .{ @cos(angle), @sin(angle) }, .{ -@cos(angle), -@sin(angle) } } };
    for (0..2) |copy| {
        const k = if (nudged_first) 1 - copy else copy;
        const ccw = if (k == 0) first_ccw else first_ccw == same_way;
        const circle: overlay_mod.Arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = ccw };
        doubled[2 * copy] = .{ .a = ends[k][0], .b = ends[k][1], .arc = circle };
        doubled[2 * copy + 1] = .{ .a = ends[k][1], .b = ends[k][0], .arc = circle };
    }
    const from: Vec2 = switch (along) {
        .from_west => .{ -1, 0 },
        .from_south => .{ 0, -1 },
    };
    const top: Vec2 = .{ 0, 1 };
    other.* = .{ .{ .a = from, .b = top, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = top, .b = from } };
    if (!apart) return .{ .inputs = if (along_first) .{ other, doubled, &.{} } else .{ doubled, other, &.{} }, .count = 2 };
    return .{ .inputs = if (along_first) .{ other, doubled[0..2], doubled[2..4] } else .{ doubled[0..2], doubled[2..4], other }, .count = 3 };
}

test "Fuzz overlay: a circle given twice by one input or two, the copies' ends at the same bits, a rounding, half a zone or three zones apart, another input along it past them, is one map either way round, either copy or input first, mirrored, turned and far (find jm's family)" {
    talloc.begin();
    defer talloc.end();
    var doubled: [4]overlay_mod.InputEdge = undefined;
    var other: [2]overlay_mod.InputEdge = undefined;
    for (JM_NUDGE_ZONES) |nudge| for ([_]bool{ false, true }) |apart| for (std.enums.values(JmAlong)) |along| {
        var reference: ?[3]usize = null;
        for ([_]bool{ false, true }) |first_ccw| for ([_]bool{ false, true }) |same_way| for ([_]bool{ false, true }) |nudged_first| for ([_]bool{ false, true }) |along_first| for ([_]bool{ false, true }) |mirrored| for (0..IU_TURN_STEPS + IU_TURNS.len + IU_QUARTERS.len) |t| for (IU_SHIFTS) |at| {
            const by: Vec2 = if (t < IU_TURN_STEPS) turn: {
                const turn = 2 * std.math.pi * @as(f64, @floatFromInt(t)) / IU_TURN_STEPS;
                break :turn .{ @cos(turn), @sin(turn) };
            } else if (t < IU_TURN_STEPS + IU_TURNS.len) .{ @cos(IU_TURNS[t - IU_TURN_STEPS]), @sin(IU_TURNS[t - IU_TURN_STEPS]) } else IU_QUARTERS[t - IU_TURN_STEPS - IU_TURNS.len];
            errdefer std.debug.print("nudge {d} zones, apart {}, {t}, first ccw {}, same way {}, nudged first {}, along first {}, mirrored {}, turn {d} ({any}), at {any}\n", .{ nudge, apart, along, first_ccw, same_way, nudged_first, along_first, mirrored, t, by, at });
            const given = jmInputs(nudge, first_ccw, same_way, nudged_first, apart, along, along_first, &doubled, &other);
            const counts = try iuCounts(given.inputs[0..given.count], .{ .mirrored = mirrored, .turn = by, .at = at });
            if (reference) |r| try testing.expectEqual(r, counts) else reference = counts;
        };
    };
}

test "Fuzz solids: a union along a sloped face, its edge within the intersection tolerance and its ends' gaps of the face, stays sound moved by the chains' turns and shifts" {
    talloc.begin();
    defer talloc.end();
    // Audit 2's item 4: a result's gaps were set at its own size, and the checker after a
    // move far out measures them with the rounding there. The union of find bx's operands
    // at every lift (the plate's edge within the tolerance and its ends' larger gap of the
    // hull's sloped face, made since O3-d, Leo 2026-12-18; within the tolerance alone
    // before), in place and turned, moved by every turn and shift a chain is moved whole by
    for (degeneracy.SLOPE_TURNS) |turn| for (degeneracy.SLOPE_LIFTS) |lift| {
        var operands = try degeneracy.slopeOperands(lift, turn);
        defer for (&operands) |*body| body.deinit();
        var all = try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
        defer all.deinit();
        errdefer std.debug.print("the hull nudged {e} in z, turned {d} about {any}\n", .{ lift, turn.angle, turn.axis });
        try expectMovedEverywhere(&all);
    };
}

/// `result` moved by every rigid move a chain is moved whole by (`TURNS` about each of
/// `TURN_AXES`, then each of `MOVE_SHIFTS`), each made (`transform` checks what it makes)
/// or refused cleanly, and moved by each shift alone a sound solid (`expectMovedSolid`:
/// the overlap rules too, which take most of the time, or their refusal of a relation the
/// move put at the tolerance to rounding).
fn expectMovedEverywhere(result: *const Body) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (MOVE_SHIFTS) |shift| {
        errdefer std.debug.print("moved: shifted ({d}, {d}, {d})\n", .{ shift[0], shift[1], shift[2] });
        var moved = (try resultMoved(result, &Affine.translate(shift), &diag)) orelse continue;
        defer moved.deinit();
        try oracle.expectMovedSolid(&moved);
        for (TURN_AXES) |axis| for (TURNS) |angle| {
            errdefer std.debug.print("moved: turned {d} about ({d}, {d}, {d}) first\n", .{ angle, axis[0], axis[1], axis[2] });
            var turned = (try resultMoved(result, &Affine.translate(shift).compose(&Affine.rotate(vec.normalized(axis).?, angle)), &diag)) orelse continue;
            turned.deinit();
        };
    }
}

test "Fuzz solids: a plate's corner edge put on a hull's face within the tolerance off its plane is sliced as the solid holds it, as far as the solid knows its boundary" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find ei on 5e73cbcd, as the fuzzer drew it: a plate's corner
    // edge on a hull's face 1.77e-5 off that face's plane, within the intersection
    // tolerance, by design. The section runs along the edge's line, the classification
    // measures from the face's plane, and a probe between the two, 1.1e-5 from the plane,
    // was inside to the solid and outside the section. Neither is wrong: the body knows its
    // boundary there only to the zone and that offset (`knownTo`; Leo's decision, the
    // oracle's band per body). The corner set `EI_CORNER_OFFSETS` off the face, turned a
    // quarter at a time about z, mirrored in x, moved 3e5 out, either way round
    for (EI_CORNER_OFFSETS) |off_face| for ([_]vec.Vec3{ vec.ZERO3, EI_FAR }) |shift| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("the corner {e} off the face, shifted {any}, quarter turns {d}, mirrored {}\n", .{ off_face, shift, quarter, mirrored });
        var operands = try cornerOnFaceOperands(off_face, quarter, mirrored, shift);
        defer for (&operands) |*body| body.deinit();
        try expectSlicedEitherWay(&operands, .intersection, off_face);
    };
}

test "Fuzz solids: a plate's face put on the plane of its coplanar group off its edges is sliced as the solid holds it, as far as the solid knows its boundary" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find el on 5e73cbcd, ei's the other way, as the fuzzer drew
    // it: two plates touching along a line, the second's bottom 6e-6 under the first's top,
    // one plane to the paves (D28: the group's plane, the first's top), its edges where
    // they were. The section takes the second's bottom edges on the slicing plane, within
    // the zone of it, and holds its footprint; the classification measures from the
    // group's plane, 1.02e-5 over the slicing plane, and found the probe outside. The
    // second plate's bottom set `EL_UNDER_TOP` under the first's top, turned a quarter at
    // a time about z, mirrored in x, moved 3e5 out, either way round
    for (EL_UNDER_TOP) |under| for ([_]vec.Vec3{ vec.ZERO3, EI_FAR }) |shift| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("the bottom {e} under the top, shifted {any}, quarter turns {d}, mirrored {}\n", .{ under, shift, quarter, mirrored });
        var operands = [2]Body{
            try exactPlate(EL_FIRST, EL_FIRST_XSECTS, EL_FIRST_NUDGE, quarter, mirrored, shift),
            try exactPlate(EL_SECOND, EL_SECOND_XSECTS, .{ EL_SECOND_NUDGE[0], EL_SECOND_NUDGE[1], EL_SECOND_Z_AT_TOP - under }, quarter, mirrored, shift),
        };
        defer for (&operands) |*body| body.deinit();
        try expectSlicedEitherWay(&operands, .@"union", under);
    };
}

test "Fuzz solids: a point past a wedge's thin edge, between its faces' planes, is classified as the section holds it, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find ep on 621b9ee0, as the fuzzer drew it: a box turned 1e-6
    // about x, intersected with a plate turned 0.3 about z, the plate's bottom about 2e-5
    // under the box's top. The result is a wedge, the two faces meeting by the tolerance at
    // the plate's side edge, their planes still 1.99e-5 apart there. A point past that edge
    // (0.07 off the wedge), between the planes, was classified inside: its ray along the
    // far side's normal ran between the planes, through the crack at the edge, to the far
    // side, met from inside; the section held it outside. A ray within the zone of an edge
    // has met the edge and says nothing (`point_in_body.passesEdge`). The box turned
    // `EP_TURNS`, the plate lifted `EP_LIFTS`, moved by each of the moves, either way round
    const moves = MOVES;
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(EP_BOX[0], EP_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var plate_shape = try boxFrom(EP_PLATE[0], EP_PLATE[1], tol, &diag);
    defer plate_shape.deinit();
    for (EP_TURNS) |turn| for (EP_LIFTS) |lift| for (moves, 0..) |move, m| {
        errdefer std.debug.print("the box turned {e}, the plate lifted {e}, move {d}\n", .{ turn, lift, m });
        const box_place = Affine.translate(EP_BOX_NUDGE).compose(&Affine.translate(EP_BOX_MOVE).compose(&Affine.rotateAbout(middle, vec.X3, turn)));
        const plate_place = Affine.translate(vec.add(EP_PLATE_NUDGE, .{ 0, 0, lift })).compose(&Affine.translate(EP_PLATE_MOVE).compose(&Affine.scaleBy(EP_PLATE_SCALE).compose(&Affine.rotateAbout(middle, vec.Z3, EP_PLATE_TURN))));
        var placed = [2]Body{ try transform.transform(talloc.allocator(), &box_shape, &box_place, .{}, &diag), try transform.transform(talloc.allocator(), &plate_shape, &plate_place, .{}, &diag) };
        defer for (&placed) |*body| body.deinit();
        var operands = [2]Body{ try transform.transform(talloc.allocator(), &placed[0], &move, .{}, &diag), try transform.transform(talloc.allocator(), &placed[1], &move, .{}, &diag) };
        defer for (&operands) |*body| body.deinit();
        try expectSlicedEitherWay(&operands, .intersection, 0);
        for ([2][2]*const Body{ .{ &operands[0], &operands[1] }, .{ &operands[1], &operands[0] } }) |pair| {
            var result = solid_boolean.pipeline.boolean(talloc.allocator(), pair[0], pair[1], .intersection, .{}, &diag, null) catch |err| {
                try oracle.clean(err);
                continue;
            };
            defer result.deinit();
            try expectProbeSliced(&result, move.point(EP_PROBE), &diag);
            try expectSegmentsThroughFeet(&result, move.point(EP_PROBE), &diag);
        }
    };
}

/// Segments from `probe`, outside `solid`, through its foot on each face's surface to as
/// far beyond again: each segment's crossings keep the running count of entries less exits
/// at 0 or 1 and end at the end's containment, where that is off the boundary
/// (`raycast.cast`; KupCAD's `ray_cast`). A refusal is clean.
fn expectSegmentsThroughFeet(solid: *const Body, probe: vec.Vec3, diag: *Diagnostics) !void {
    var index = try solid_query.FaceIndex.build(talloc.allocator(), solid, diag);
    defer index.deinit(talloc.allocator());
    for (0..solid.faces.items.len) |i| {
        const f = types.FaceIndex.of(@intCast(i));
        if (solid.face(f).flags.tombstone) continue;
        const uv = in_face.uvOf(solid, f, probe);
        const foot = solid.geometry.surface(solid.face(f).surface).eval(uv[0], uv[1]);
        const end = vec.add(foot, vec.sub(foot, probe));
        if (vec.distance(probe, end) == 0) continue;
        const hits = solid_query.raycast.cast(talloc.allocator(), solid, &index, probe, end, .{}, diag) catch |err| {
            _ = try clean(err);
            continue;
        };
        defer talloc.allocator().free(hits);
        errdefer {
            std.debug.print("segment {any} → {any} (face {d}):", .{ probe, end, i });
            for (hits) |h| std.debug.print(" ({d}, {d})", .{ h.t, h.crossing });
            std.debug.print("\n", .{});
        }
        var count: i32 = 0;
        for (hits) |h| {
            count += h.crossing;
            try testing.expect(count == 0 or count == 1);
        }
        const place = solid_query.point_in_body.classify(talloc.allocator(), solid, &index, end, .{}, diag) catch |err| {
            _ = try clean(err);
            continue;
        };
        if (place == .boundary) continue;
        try testing.expectEqual(@as(i32, @intFromBool(place == .inside)), count);
    }
}

test "Fuzz solids: a point under a plate, beside a box whose corner its bottom's edge ends at off that edge's line, is outside their union, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find eq on 621b9ee0, as the fuzzer drew it: a box (zone
    // 1e-5) and a plate over it (zone 1e-4), the plate's front 1.9e-4 before the box's,
    // within the tolerance, united, then less a hull. The union's bottom face runs along
    // the plate's front edge to the box's corner, 1.9e-4 off that edge's line (D28, within
    // the tolerance), so its loops, through the vertices' points, end up to 1.9e-4 short of
    // the line the plate's top ends on. A ray up from under the plate, between the two, met
    // the top alone, 1.2e-4 from the bottom's line, past the zone, and the point, 0.83 from
    // the box and 1.08 under the plate, was inside the union (membership: a inside). A
    // meeting between an edge's line and the side the face's loops end on is on the face's
    // boundary (`in_face.drawnSide`). The plate's front nudged by each of
    // `EQ_PLATE_Y_NUDGES`, moved by each of the moves, the union either way round: the
    // probes outside, and the step with the hull through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(EQ_BOX[0], EQ_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var plate_shape = try boxFrom(EQ_PLATE[0], EQ_PLATE[1], tolerance.Tolerance.fromZone(EQ_PLATE_ZONE), &diag);
    defer plate_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &EQ_HULL, &diag);
    defer hull_shape.deinit();
    for (EQ_PLATE_Y_NUDGES) |y_nudge| for (moves, 0..) |move, m| {
        const places = [3]Affine{
            Affine.translate(EQ_BOX_NUDGE).compose(&Affine.translate(EQ_BOX_MOVE)),
            Affine.translate(.{ EQ_PLATE_NUDGE[0], y_nudge, EQ_PLATE_NUDGE[2] }).compose(&Affine.translate(EQ_PLATE_MOVE)),
            Affine.translate(EQ_HULL_NUDGE).compose(&Affine.translate(EQ_HULL_MOVE)),
        };
        var operands: [3]Body = undefined;
        var built: usize = 0;
        defer for (operands[0..built]) |*body| body.deinit();
        for ([_]*const Body{ &box_shape, &plate_shape, &hull_shape }, places) |shape, place| {
            var placed = try transform.transform(talloc.allocator(), shape, &place, .{}, &diag);
            defer placed.deinit();
            operands[built] = try transform.transform(talloc.allocator(), &placed, &move, .{}, &diag);
            built += 1;
        }
        for ([_]bool{ false, true }) |plate_first| {
            errdefer std.debug.print("the plate nudged {e} in y, move {d}, the plate first {}\n", .{ y_nudge, m, plate_first });
            var joined = if (plate_first) try solid_boolean.tests.sound(&operands[1], &operands[0], .@"union") else try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
            defer joined.deinit();
            var index = try solid_query.FaceIndex.build(talloc.allocator(), &joined, &diag);
            defer index.deinit(talloc.allocator());
            for (EQ_PROBE_YS) |y| {
                const probe = move.point(.{ EQ_PROBE_X, y, EQ_PROBE_Z });
                errdefer std.debug.print("the probe {any}\n", .{probe});
                try testing.expectEqual(solid_query.point_in_body.Place.outside, try solid_query.point_in_body.classify(talloc.allocator(), &joined, &index, probe, .{}, &diag));
            }
            try expectStepWith(&joined, &operands[2], &diag);
        }
    };
}

test "Fuzz solids: a face across a union's corner edge just past the tolerance from a face over it, the corner's top in one plane with the cutter's, is classified, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find et on 621b9ee0, as boxes: a hull united with a box
    // whose top's back edge crosses a hull's face at a sine of 1/3, then a box beside it
    // whose top is in the box's top's plane and whose side crosses the edge where it lies
    // 2.03e-5 off the hull's face, just past the intersection tolerance. The side's piece
    // in the crevice between the box's back and the hull's face, a triangle 3e-5 a side,
    // lies within the tolerance of the union's boundary all over; its seams on the back and
    // the hull's face read it outside, and one along the top's plane past the top's edge
    // read it inside: the paves had imprinted the cutter's top edge on the union's top from
    // the top's edge to its crossing with the hull's face, an end they had put on no part
    // of the top (`unclassified`, IntersectionFailed). A block from a face's boundary to an
    // end the paves put off the face is in it only where the face's loops hold its middle
    // (`pave.lies`). The side at `ET_OFF_FACE`, moved by each of the moves, every operation
    // either way round through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var points: [ET_HULL.len]vec.Vec3 = undefined;
    for (ET_HULL, &points) |q, *moved| moved.* = vec.add(q, ET_HULL_NUDGE);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &points, &diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(ET_BOX[0], ET_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (ET_OFF_FACE) |off_face| {
        var cut_shape = try boxFrom(ET_CUT[0], .{ ET_CROSSING + 3 * off_face, ET_CUT[1][1], ET_CUT[1][2] }, tol, &diag);
        defer cut_shape.deinit();
        for (moves, 0..) |move, m| {
            var operands: [3]Body = undefined;
            var built: usize = 0;
            defer for (operands[0..built]) |*body| body.deinit();
            for ([_]*const Body{ &hull_shape, &box_shape, &cut_shape }) |shape| {
                operands[built] = try transform.transform(talloc.allocator(), shape, &move, .{}, &diag);
                built += 1;
            }
            errdefer std.debug.print("the side {e} off the hull's face, move {d}\n", .{ off_face, m });
            var joined = try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
            defer joined.deinit();
            try expectStepWith(&joined, &operands[2], &diag);
            try expectStepWith(&operands[2], &joined, &diag);
        }
    }
}

test "Fuzz solids: a hull's apex at a thin wall's top corner, a sliver of its face within the tolerance of the top and the side, is decided by the corners the paves put off them, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The nightly's find eu on 5b10f355 (locus, run 2065), as the fuzzer drew it: two
    // walls and a box joined, less a hull whose apex lies at the first wall's top back
    // corner, 1e-5 over its top. The hull's face there leaves a triangle between the apex,
    // a point on the top's side edge and one on the wall's side 3e-5 under the top, within
    // the tolerance of the top and the side all over. Its seam on the side read it inside;
    // its seam on the top, from the side edge to the apex (both put on the top by the
    // paves), runs along the planes' own line no farther than its ends reach across it, so
    // its turn is noise, and read it outside: `unclassified`, IntersectionFailed. Where a
    // seam's turn is not clear the corners decide, as for a face parallel to the fragment,
    // and a corner the paves put on the face is on it, not on a side of it by its height
    // (`classify.cornersSide`, the paves' record, as `pave.lies` reads it since et): the
    // third corner, under the top, puts the triangle inside. The apex at `EU_HULL_LIFTS`,
    // moved by each of the moves, every operation either way round through the solids
    // oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try euWall(.{ 2, 1, 0 }, .{ 3, 2, 0 }, .{ 4, 4, 4 }, EU_WALL_XSECTS[0], &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, null, vec.ZERO3, EU_WALL_NUDGE, &diag);
    defer first.deinit();
    var box_shape = try boxFrom(EU_BOX[0], EU_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box_body = try euPlaced(&box_shape, EU_BOX_TURN, EU_BOX_SCALE, EU_BOX_MOVE, EU_BOX_NUDGE, &diag);
    defer box_body.deinit();
    var second_shape = try euWall(.{ 1, 0, 0 }, .{ 3, 2, 3 }, .{ 4, 4, 4 }, EU_WALL_XSECTS[1], &diag);
    defer second_shape.deinit();
    var second = try euPlaced(&second_shape, 0, null, EU_SECOND_WALL_MOVE, EU_SECOND_WALL_NUDGE, &diag);
    defer second.deinit();
    var joined = try solid_boolean.tests.sound(&first, &box_body, .@"union");
    defer joined.deinit();
    var running = try solid_boolean.tests.sound(&joined, &second, .@"union");
    defer running.deinit();
    for (EU_HULL_LIFTS) |lift| {
        var drawn = try solid_hull.hull(talloc.allocator(), tol, &EU_HULL, &diag);
        defer drawn.deinit();
        var hull_shape = try euPlaced(&drawn, 0, null, vec.ZERO3, vec.add(EU_HULL_NUDGE, .{ 0, 0, lift }), &diag);
        defer hull_shape.deinit();
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the hull lifted {e} more, move {d}\n", .{ lift, m });
            var a = try transform.transform(talloc.allocator(), &running, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &hull_shape, &move, .{}, &diag);
            defer b.deinit();
            try expectStepWith(&a, &b, &diag);
            try expectStepWith(&b, &a, &diag);
        }
    }
}

test "Fuzz solids: a common block whose faces' planes tie with the other operand's to rounding takes the line of the planes they may take, either way round, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ev on 73d5d8ee (run 164113), as the fuzzer drew it:
    // ((plate ∪ box) ∩ hull) ∩ wall at one zone, the wall's top in one plane with the
    // hull's top to rounding and its front 5e-5 before the box's front. The tops' group
    // took the first operand's plane, the operands' order its only difference
    // (`TieFace.beforeAlong`), and the fronts' the box's, the inner, either way round; the
    // common block along their edge then took the line of the operand whose planes its
    // faces all took (`Provenance.tiedLines`): the box's front line one way round and,
    // the planes of both operands taken the other way round, neither line in both, the
    // first operand's, the wall's front line. A corner of the tops' region between the
    // wall's side and the hull's edge, the zone across, measured a sliver on the box's
    // line (inside the wall's front, the intersection's own boundary) and not on the
    // wall's: refused one way round and made the other. A plane the tie rule tells apart
    // from another only by the operands' order is either face's to take
    // (`Provenance.representative`'s run of planes alike), so it says nothing of the
    // line: the box's front line either way round, the corner refused alike. The wall
    // moved by each of `EV_WALL_SIDES` and `EV_WALL_FRONTS` (before the fix 36 of the 120
    // cases differed, the wall's front before the box's and its side 0 or 1e-4 farther
    // out), the chain moved by each of the moves, the union and the intersection made or
    // refused alike either way round, every operation through the solids oracles
    const coarse = tolerance.Tolerance.fromZone(EV_COARSE);
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate_shape = try boxFrom(EV_PLATE[0], EV_PLATE[1], coarse, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, EV_PLATE_TURN, null, EV_PLATE_MOVE, EV_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var box_shape = try boxFrom(EV_BOX[0], EV_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box_body = try euPlaced(&box_shape, 0, EV_BOX_SCALE, EV_BOX_MOVE, EV_BOX_NUDGE, &diag);
    defer box_body.deinit();
    var joined = try solid_boolean.tests.sound(&plate, &box_body, .@"union");
    defer joined.deinit();
    var drawn = try solid_hull.hull(talloc.allocator(), tol, &EV_HULL, &diag);
    defer drawn.deinit();
    var hull_body = try euPlaced(&drawn, 0, null, EV_HULL_MOVE, EV_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var running = try solid_boolean.tests.sound(&joined, &hull_body, .intersection);
    defer running.deinit();
    const wall: GapShape = .{ .kind = .wall, .at = EV_WALL_AT, .lo = EV_WALL_LO, .hi = EV_WALL_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, EV_WALL_XSECTS).? };
    var wall_shape = try wall.build(coarse, &diag);
    defer wall_shape.deinit();
    for (EV_WALL_SIDES) |side| for (EV_WALL_FRONTS) |front| {
        var wall_body = try euPlaced(&wall_shape, 0, null, vec.ZERO3, vec.add(EV_WALL_NUDGE, .{ side, front, 0 }), &diag);
        defer wall_body.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &running, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &wall_body, &move, .{}, &diag);
            defer b.deinit();
            for ([_]solid_boolean.pipeline.Op{ .@"union", .intersection }) |op| {
                const forward = try booleanOutcome(&a, &b, op);
                const swapped = try booleanOutcome(&b, &a, op);
                errdefer std.debug.print("the wall moved {e} in x and {e} in y, move {d}, the {t}: {any}, the other way round {any}\n", .{ side, front, m, op, forward, swapped });
                try testing.expectEqual(std.meta.activeTag(forward), std.meta.activeTag(swapped));
                if (forward == .made) try testing.expectEqual(forward.made, swapped.made);
            }
            errdefer std.debug.print("the wall moved {e} in x and {e} in y, move {d}\n", .{ side, front, m });
            try expectStepWith(&a, &b, &diag);
            try expectStepWith(&b, &a, &diag);
        }
    };
}

test "Fuzz solids: a fragment whose corners lie on one side of a face it crosses at a shallow angle is on that side, whatever the turn at its section, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ew on 73d5d8ee (run 156222), as the fuzzer drew it:
    // (box ∪ box) - wall. The first box's bottom, 0.97° off the wall's bottom, crossed it;
    // in front of the second box's front a triangle of that bottom narrowed to a tip where
    // the bottom lay 1.5e-5 over the wall's, closed there by a section from the second
    // box's corner (put on the wall's bottom by the paves, 1e-3 from the planes' own line,
    // the reach over the sine of their angle) to the bottom's front edge. The section ran
    // 70° off the planes' line, along it far past its ends' reach, so its turn counted as
    // clear, and read the triangle outside the wall, below its bottom; every corner of the
    // triangle off that bottom lay above it, and its section with the wall's side read it
    // inside: `unclassified`, IntersectionFailed for every operation. The side of a face a
    // fragment lies on is its corners' where they lie on one side of the face's plane
    // (`classify.faceSide`, `cornersSide` with the paves' record of the corners on the
    // face), the turn only where they cross it. The wall lifted by each of
    // `EW_WALL_LIFTS`, the chain moved by each of the moves, every operation either way
    // round decided alike and through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var box_shape = try boxFrom(EW_BOX[0], EW_BOX[1], tol, &diag);
    defer box_shape.deinit();
    const box_place = Affine.translate(EW_BOX_NUDGE).compose(&Affine.scaleBy(EW_BOX_SCALE).compose(&Affine.rotateAbout(middle, vec.normalized(EW_BOX_AXIS).?, EW_BOX_TURN)));
    var box_body = try transform.transform(talloc.allocator(), &box_shape, &box_place, .{}, &diag);
    defer box_body.deinit();
    var second_shape = try boxFrom(EW_SECOND[0], EW_SECOND[1], tol, &diag);
    defer second_shape.deinit();
    const second_place = Affine.translate(EW_SECOND_NUDGE).compose(&Affine.rotateAbout(middle, vec.X3, std.math.pi / 2.0));
    var second = try transform.transform(talloc.allocator(), &second_shape, &second_place, .{}, &diag);
    defer second.deinit();
    var joined = try solid_boolean.tests.sound(&box_body, &second, .@"union");
    defer joined.deinit();
    const wall: GapShape = .{ .kind = .wall, .at = EW_WALL_AT, .lo = EW_WALL_LO, .hi = EW_WALL_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, EW_WALL_XSECTS).? };
    var wall_shape = try wall.build(tol, &diag);
    defer wall_shape.deinit();
    for (EW_WALL_LIFTS) |lift| {
        var wall_body = try euPlaced(&wall_shape, 0, null, EW_WALL_MOVE, vec.add(EW_WALL_NUDGE, .{ 0, 0, lift }), &diag);
        defer wall_body.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &wall_body, &move, .{}, &diag);
            defer b.deinit();
            for ([_]solid_boolean.pipeline.Op{ .@"union", .intersection }) |op| {
                const forward = try booleanOutcome(&a, &b, op);
                const swapped = try booleanOutcome(&b, &a, op);
                errdefer std.debug.print("the wall lifted {e} more, move {d}, the {t}: {any}, the other way round {any}\n", .{ lift, m, op, forward, swapped });
                try testing.expectEqual(std.meta.activeTag(forward), std.meta.activeTag(swapped));
                if (forward == .made) try testing.expectEqual(forward.made, swapped.made);
            }
            errdefer std.debug.print("the wall lifted {e} more, move {d}\n", .{ lift, m });
            try expectStepWith(&a, &b, &diag);
            try expectStepWith(&b, &a, &diag);
        }
    }
}

test "Fuzz solids: a section beside a face by its loops, the face's boundary within reach of it through a corner off the other face, is refused, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find ex on 73d5d8ee (run 146682), as the fuzzer drew it:
    // ((tetrahedron ∪ hull) - hull) - plate. A face of the joined hull, 19° to the plate's
    // bottom, has two corners 1.5e-5 over the bottom, which the paves put on it, and the
    // corner between them 2.5e-5 over it, which they kept off it; that corner lies 1.5e-5
    // from the chord of the other two and 6.7e-6 inside it in the face's plane. The chord,
    // the piece of where the face and the bottom meet, is in the bottom; for the face its
    // middle is within reach of its boundary, the boundary from end to end within reach of
    // it but through the corner off the bottom, so no run of the face's own (`alongBoundary`),
    // and by the face's loops beside it: a section of neither face. The bottom's section
    // with the hull was left open there, a slit, the bottom kept whole across the hull's
    // footprint and a hull's face rising from the slit: an edge with three faces, NotValid
    // for every operation either way round. Neither the piece nor the run is where the two
    // meet: the corner within reach of their section and off the bottom is a feature within
    // twice the tolerance of the bottom away from where they meet, refused
    // (`below_feature_size`; `pave.Filler.lies`). The plate lifted by each of
    // `EX_PLATE_LIFTS`, the chain moved by each of the moves, every operation either way
    // round decided alike and through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tetra: GapShape = .{ .kind = .tetrahedron, .at = EX_TETRA_AT, .lo = vec.ZERO3, .hi = vec.ZERO3, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 3).? };
    var tetra_shape = try tetra.build(tol, &diag);
    defer tetra_shape.deinit();
    var tetra_body = try euPlaced(&tetra_shape, 0, null, vec.ZERO3, EX_TETRA_NUDGE, &diag);
    defer tetra_body.deinit();
    var first_shape = try solid_hull.hull(talloc.allocator(), tol, &EX_FIRST_HULL, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, EX_FIRST_SCALE, vec.ZERO3, EX_FIRST_NUDGE, &diag);
    defer first.deinit();
    var joined = try solid_boolean.tests.sound(&tetra_body, &first, .@"union");
    defer joined.deinit();
    var second_shape = try solid_hull.hull(talloc.allocator(), tol, &EX_SECOND_HULL, &diag);
    defer second_shape.deinit();
    var second = try euPlaced(&second_shape, 0, null, EX_SECOND_MOVE, EX_SECOND_NUDGE, &diag);
    defer second.deinit();
    var running = try solid_boolean.tests.sound(&joined, &second, .difference);
    defer running.deinit();
    var plate_shape = try boxFrom(EX_PLATE[0], EX_PLATE[1], tol, &diag);
    defer plate_shape.deinit();
    for (EX_PLATE_LIFTS) |lift| {
        var plate = try euPlaced(&plate_shape, 0, EX_PLATE_SCALE, EX_PLATE_MOVE, vec.add(EX_PLATE_NUDGE, .{ 0, 0, lift }), &diag);
        defer plate.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &running, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &plate, &move, .{}, &diag);
            defer b.deinit();
            for ([_]solid_boolean.pipeline.Op{ .@"union", .intersection }) |op| {
                const forward = try booleanOutcome(&a, &b, op);
                const swapped = try booleanOutcome(&b, &a, op);
                errdefer std.debug.print("the plate lifted {e} more, move {d}, the {t}: {any}, the other way round {any}\n", .{ lift, m, op, forward, swapped });
                try testing.expectEqual(std.meta.activeTag(forward), std.meta.activeTag(swapped));
                if (forward == .made) try testing.expectEqual(forward.made, swapped.made);
            }
            errdefer std.debug.print("the plate lifted {e} more, move {d}\n", .{ lift, m });
            try expectStepWith(&a, &b, &diag);
            try expectStepWith(&b, &a, &diag);
        }
    }
}

test "Fuzz solids: plates in one plane at three corners of their overlap and past the tolerance at the fourth are refused alike, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fe on 419c261b (run 302081), as the fuzzer drew it:
    // plate ∩ plate at a zone of 1e-4, the second's bottom over the first's top by the
    // intersection tolerance and 1.4e-12, turned 1e-9 rad. Three corners of where the two
    // overlap, edges crossing within the tolerance, were merged and put the faces in one
    // plane (off one line); at the fourth the edges passed 1.3e-8 past the tolerance,
    // unmerged. Each face's edge ran from a corner on the other's boundary across the
    // other, out past it there, its middle outside: imprinted on neither face, and the
    // imprints disagreed (`imprint_unmatched`, IntersectionFailed). A block from a face's
    // boundary out of it goes to `apartInPlane`, which refuses it where it passes the
    // face's boundary in the plane (`below_feature_size`), as a block leaving an
    // imprint's end does (dd). The second plate lifted by each of `FE_LIFTS` (made where
    // all four corners merge or none, and refused where the gaps run past what the paves
    // hold), the plates moved by each of the moves, every operation either way round
    // decided alike and through the solids oracles, turned and mirrored as in place
    const moves = MOVES;
    const zone = tolerance.Tolerance.fromZone(FE_ZONE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var first_shape = try boxFrom(FE_FIRST[0], FE_FIRST[1], zone, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, null, FE_FIRST_MOVE, FE_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(FE_SECOND[0], FE_SECOND[1], zone, &diag);
    defer second_shape.deinit();
    for (FE_LIFTS) |lift| {
        const place = Affine.translate(vec.add(FE_SECOND_NUDGE, .{ 0, 0, lift })).compose(&Affine.translate(FE_SECOND_MOVE).compose(&Affine.rotateAbout(middle, vec.normalized(FE_AXIS).?, FE_TURN)));
        var second = try transform.transform(talloc.allocator(), &second_shape, &place, .{}, &diag);
        defer second.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the second plate lifted {e} more, move {d}\n", .{ lift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Turned and mirrored in place as in place; far out, mirrored as not
        for (outcomes[1..], 1..) |outcome, m| {
            errdefer std.debug.print("the second plate lifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ lift, m, outcome, outcomes[test_moves.of(m).base] });
            try testing.expectEqualDeep(outcomes[test_moves.of(m).base], outcome);
        }
    }
}

test "Fuzz solids: a sliver of a fragment beside its section with a face a hair off parallel, within the tolerance of it all over, does not show the fragment's side, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fa on 419c261b (run 67819), as the fuzzer drew it: (plate ∪
    // box ∪ hull) ∩ plate, the cutter turned by the angular tolerance less D27's band, its
    // top 0.61° off the hull's and hinged on it where its front edge crossed the hull's top.
    // A fragment of the hull's top, mostly above the cutter's top and in front of its side,
    // had a sliver between its section with the cutter's top (the hinge) and its own edge
    // 3.7e-5 under that top at most. The turn at the hinge read that sliver, inside, as
    // clearly as the side's section read the fragment outside: `unclassified`,
    // IntersectionFailed. The turn is the side only where the fragment leaves the piece
    // past the tolerance of the face (`classify.departure`, OCCT's `PointNearEdge`, a
    // point in the face), so the sliver's piece shows no side clearly. The cutter lifted by
    // each of `FA_CUTTER_LIFTS`, the chain moved by each of the moves, the union and the
    // intersection decided alike either way round, every operation through the solids
    // oracles
    const moves = MOVES;
    const plate_tol = tolerance.Tolerance.fromZone(PLATE_ZONE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var plate_shape = try boxFrom(FA_PLATE[0], FA_PLATE[1], plate_tol, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, @splat(0.5), FA_PLATE_MOVE, FA_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var box_shape = try boxFrom(FA_BOX[0], FA_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box = try transform.transform(talloc.allocator(), &box_shape, &Affine.translate(FA_BOX_NUDGE).compose(&Affine.rotateAbout(middle, vec.Y3, 1e-6)), .{}, &diag);
    defer box.deinit();
    var first = try solid_boolean.tests.sound(&plate, &box, .@"union");
    defer first.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FA_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0.3, null, vec.ZERO3, FA_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var joined = try solid_boolean.tests.sound(&first, &hull_body, .@"union");
    defer joined.deinit();
    var cutter_shape = try boxFrom(FA_CUTTER[0], FA_CUTTER[1], plate_tol, &diag);
    defer cutter_shape.deinit();
    for (FA_CUTTER_LIFTS) |lift| {
        const place = Affine.translate(vec.add(FA_CUTTER_NUDGE, .{ 0, 0, lift })).compose(&Affine.scaleBy(FA_CUTTER_SCALE).compose(&Affine.rotateAbout(middle, vec.normalized(FA_CUTTER_AXIS).?, FA_CUTTER_TURN)));
        var cutter = try transform.transform(talloc.allocator(), &cutter_shape, &place, .{}, &diag);
        defer cutter.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &cutter, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the cutter lifted {e} more, move {d}\n", .{ lift, m });
            _ = try expectStepEitherWay(&a, &b, &diag);
        }
    }
}

test "Fuzz solids: a strip of a wall's face beside its section with a plate's end, within the tolerance of the end all over, does not show the face's side, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fd on 419c261b (run 404245), as the fuzzer drew it:
    // ((hull - box) ∪ plate) ∪ wall. A fragment of the wall's face, its normal a quarter of
    // π off the plate's end, met the end along a section and ran beside it in a strip
    // 3.6e-4 wide, within 1.5e-4 of the end all over, up to its own edge; the rest of it lay
    // behind the hull's faces. The turn at the end's section read the strip, in front of
    // the end, outside, as clearly as the sections with the hull's faces read the fragment
    // inside: `unclassified`, IntersectionFailed. As in find fa, the turn is the side only
    // where the fragment leaves the piece past the tolerance (`classify.departure`). The
    // wall shifted by each of `FD_WALL_SHIFTS`, the chain moved by each of the moves, the
    // union and the intersection decided alike either way round, every operation through
    // the solids oracles
    const moves = MOVES;
    const plate_tol = tolerance.Tolerance.fromZone(PLATE_ZONE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FD_HULL, &diag);
    defer hull_shape.deinit();
    const hull_place = Affine.translate(vec.add(FD_HULL_MOVE, FD_HULL_NUDGE)).compose(&Affine.rotateAbout(middle, vec.normalized(FD_HULL_AXIS).?, FD_HULL_TURN));
    var hull_body = try transform.transform(talloc.allocator(), &hull_shape, &hull_place, .{}, &diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(FD_BOX[0], FD_BOX[1], tol, &diag);
    defer box_shape.deinit();
    const box_place = Affine.translate(vec.add(FD_BOX_MOVE, FD_BOX_NUDGE)).compose(&Affine.rotateAbout(middle, vec.X3, std.math.pi / 4.0));
    var box = try transform.transform(talloc.allocator(), &box_shape, &box_place, .{}, &diag);
    defer box.deinit();
    var cut = try solid_boolean.tests.sound(&hull_body, &box, .difference);
    defer cut.deinit();
    var plate_shape = try boxFrom(FD_PLATE[0], FD_PLATE[1], plate_tol, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, null, FD_PLATE_MOVE, FD_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var joined = try solid_boolean.tests.sound(&cut, &plate, .@"union");
    defer joined.deinit();
    const wall: GapShape = .{ .kind = .wall, .at = FD_WALL_AT, .lo = FD_WALL_LO, .hi = FD_WALL_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, FD_WALL_XSECTS).? };
    var wall_shape = try wall.build(plate_tol, &diag);
    defer wall_shape.deinit();
    for (FD_WALL_SHIFTS) |shift| {
        const place = Affine.translate(vec.add(FD_WALL_NUDGE, .{ shift, 0, 0 })).compose(&Affine.rotateAbout(middle, vec.Y3, std.math.pi / 4.0));
        var wall_body = try transform.transform(talloc.allocator(), &wall_shape, &place, .{}, &diag);
        defer wall_body.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &wall_body, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the wall shifted {e} more, move {d}\n", .{ shift, m });
            _ = try expectStepEitherWay(&a, &b, &diag);
        }
    }
}

test "Fuzz solids: a box's corner put on a hull's edge past the tolerance, its gap the rest, is held on the edge's line by record when the edge is joined, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fb on 419c261b (run 230456), as the fuzzer drew it:
    // (hull ∪ wall) ∪ box. The box's corner lay 2.12e-5 off the hull's edge along y, past
    // the tolerance (2e-5): the paves put it on the edge with a gap of the rest, and the
    // box's edge along the hull's was a common block. Its line was the first operand's (its
    // faces in one plane with the hull's, either plane theirs), so B ∪ A's edge along the
    // hull's ran on the hull's line to the corner and on the box's past it, and the joining
    // of collinear edges measured the corner against the hull's line at its reach: at the
    // tolerance to rounding, by construction of its gap, refused `at_tolerance` (a raw
    // `error.Degenerate` in the oracle's swapped union) where A ∪ B, the hull's line on
    // both sides, joined them by record. A vertex ending an edge on the line is on it by the
    // body's record (`simplify.lineHolds`). The box shifted by each of `FB_BOX_SHIFTS`, the
    // chain moved by each of the moves, the union and the intersection decided alike either
    // way round, every operation through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FB_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, FB_HULL_SCALE, vec.ZERO3, FB_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    const wall: GapShape = .{ .kind = .wall, .at = FB_WALL_AT, .lo = FB_WALL_LO, .hi = FB_WALL_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, FB_WALL_XSECTS).? };
    var wall_shape = try wall.build(tol, &diag);
    defer wall_shape.deinit();
    var wall_body = try transform.transform(talloc.allocator(), &wall_shape, &Affine.translate(FB_WALL_NUDGE).compose(&Affine.rotateAbout(middle, vec.normalized(FB_WALL_AXIS).?, std.math.pi)), .{}, &diag);
    defer wall_body.deinit();
    var joined = try solid_boolean.tests.sound(&hull_body, &wall_body, .@"union");
    defer joined.deinit();
    var box_shape = try boxFrom(FB_BOX[0], FB_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (FB_BOX_SHIFTS) |shift| {
        var box = try transform.transform(talloc.allocator(), &box_shape, &Affine.translate(vec.add(FB_BOX_NUDGE, shift)), .{}, &diag);
        defer box.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the box shifted {any} more, move {d}\n", .{ shift, m });
            _ = try expectStepEitherWay(&a, &b, &diag);
        }
    }
}

test "Fuzz solids: a piece two edges of one solid hold takes the line its faces lie nearest, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fc on 419c261b (run 108208), as the fuzzer drew it: (plate ∪
    // hull) ∪ plate, the second plate's end 3e-4 short of a hull's corner, its bottom
    // through it. Where the second plate's end crossed one of two edges of the hull leaving
    // the corner 20° apart, the paves put the crossing on the other edge too, the edges the
    // tolerance apart there, and the piece from the corner to it was a block of both. The
    // result's edge there lay between a face of each, the face between them gone; the line
    // was the edge's numbered first, and the mirror numbered them the other way: in place
    // the line within the tolerance of both faces, made, mirrored the line 3e-4 off the
    // plate's end, refused `gap_too_large`. Of the edges over such a piece, the line
    // nearest the planes of the result's faces along it (`Provenance.sharedLines`). The
    // second plate nudged by each of `FC_SECOND_SHIFTS` more in x, the chain moved by each
    // of the moves, the union and the intersection decided alike either way round, every
    // operation through the solids oracles, turned and mirrored as in place
    const moves = MOVES;
    const plate_tol = tolerance.Tolerance.fromZone(PLATE_ZONE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate_shape = try boxFrom(FC_PLATE[0], FC_PLATE[1], plate_tol, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, null, vec.ZERO3, FC_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FC_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, FC_HULL_SCALE, FC_HULL_MOVE, FC_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var second_shape = try boxFrom(FC_SECOND[0], FC_SECOND[1], plate_tol, &diag);
    defer second_shape.deinit();
    for (FC_SECOND_SHIFTS) |shift| {
        var second = try euPlaced(&second_shape, 0, null, vec.ZERO3, vec.add(FC_SECOND_NUDGE, .{ shift, 0, 0 }), &diag);
        defer second.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            // The chain moved from its first solids, as the mirrored replay takes it: the
            // join's edges numbered as the moved solids give them
            var plate_moved = try transform.transform(talloc.allocator(), &plate, &move, .{}, &diag);
            defer plate_moved.deinit();
            var hull_moved = try transform.transform(talloc.allocator(), &hull_body, &move, .{}, &diag);
            defer hull_moved.deinit();
            var a = try solid_boolean.tests.sound(&plate_moved, &hull_moved, .@"union");
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the second plate shifted {e} more, move {d}\n", .{ shift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Turned and mirrored in place as in place; far out, mirrored as not
        for (outcomes[1..], 1..) |outcome, m| {
            errdefer std.debug.print("the second plate shifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, outcomes[test_moves.of(m).base] });
            try testing.expectEqualDeep(outcomes[test_moves.of(m).base], outcome);
        }
    }
}

test "Fuzz solids: a section along a face's boundary is joined by its run whichever way round the face's loop goes, a corner at the tolerance to rounding the other way, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fg on 3b5e72da (run 118563), as the fuzzer drew it:
    // (hull ∪ wall) ∪ box. The box's bottom crossed the wall's side along the side's bottom
    // edge, from the box's front to its back, two paves next to each other on that edge:
    // the section was the run between them. The side's loop went on past the front to the
    // wall's corner, 2e-5 from it to rounding (the wall nudged by the tolerance), then
    // away. `pave.alongBoundary` walked the loop from the front one way and then the other
    // and refused at the first distance at the tolerance: in place it reached the back
    // first, made; mirrored, the loop the other way round, it met the corner first and
    // refused `at_tolerance` (a raw `error.Degenerate` in the oracle's mirrored chain). A
    // decision of two walks refuses only when its outcome hangs on a distance at the
    // tolerance (`canonical.either`): the run found clean either way is the section. The
    // box shifted by each of `FG_BOX_SHIFTS` more in x and the wall by each of
    // `FG_WALL_SHIFTS` more in y, the chain moved by each of the moves from its first
    // solids, the union and the intersection decided alike either way round, every
    // operation through the solids oracles, mirrored as not
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FG_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, null, vec.ZERO3, FG_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var wall_shape = try euWall(FG_WALL_AT, FG_WALL_LO, FG_WALL_HI, FG_WALL_XSECTS, &diag);
    defer wall_shape.deinit();
    var box_shape = try boxFrom(FG_BOX[0], FG_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (FG_BOX_SHIFTS) |box_shift| for (FG_WALL_SHIFTS) |shift| {
        var box = try euPlaced(&box_shape, 0, null, vec.add(FG_BOX_MOVE, .{ box_shift, 0, 0 }), FG_BOX_NUDGE, &diag);
        defer box.deinit();
        var wall = try euPlaced(&wall_shape, 0, null, vec.ZERO3, vec.add(FG_WALL_NUDGE, .{ 0, shift, 0 }), &diag);
        defer wall.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            // The chain moved from its first solids, as the mirrored replay takes it: the
            // join's loops run as the moved solids give them
            var hull_moved = try transform.transform(talloc.allocator(), &hull_body, &move, .{}, &diag);
            defer hull_moved.deinit();
            var wall_moved = try transform.transform(talloc.allocator(), &wall, &move, .{}, &diag);
            defer wall_moved.deinit();
            var a = try solid_boolean.tests.sound(&hull_moved, &wall_moved, .@"union");
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the box shifted {d} more, the wall {e}, move {d}\n", .{ box_shift, shift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned as in
        // place or refused, the corner at the band's edge rounded into it (D27, as
        // `oracle.expectMovedWhole` allows a step moved whole)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the box shifted {d} more, the wall {e}, move {d}: {any}, unmoved or near {any}\n", .{ box_shift, shift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                if (std.meta.eql(outcome, unmirrored)) continue;
                for (outcome) |op| try testing.expect(op == .refused);
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: a fragment in the plane of a face of the other beside that face's edge is on the side of the edge's other face the turn shows, not its corners off the plane, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fh on 3b5e72da (run 226932), as the fuzzer drew it:
    // (plate ∪ hull) ∩ box, the plate at a zone of 1e-4. The hull's face lay in the plane of
    // the plate's end, and the box's side 1e-4 beyond it, in one plane with it by the paves.
    // A fragment of the box's side below the plate and outside the hull's face met the
    // hull's bottom edge and its slanted edge, each between that face and a steep one. For
    // the bottom edge `classify.wedgeSide` passed the face in the plane over and read the
    // steep face (18.4° off) by the fragment's corners at their own places: the side 1e-4
    // in front of the face in the plane, so the steep face's plane, which the edge lies
    // in, met the side's plane 3e-4 under the edge, below the fragment, and every corner
    // lay behind it: inside, where the slanted edge read it outside: `unclassified`,
    // IntersectionFailed, every operation either way round. In the plane the paves put the
    // fragment in, the steep face's plane meets it along the edge, so past the edge the
    // fragment is on the side the turn shows. The box shifted by each of `FH_BOX_SHIFTS`
    // more in x and each of `FH_BOX_LIFTS` more in z, the chain moved by each of the moves,
    // the union and the intersection decided alike either way round, every operation
    // through the solids oracles
    const moves = MOVES;
    const plate_tol = tolerance.Tolerance.fromZone(PLATE_ZONE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate_shape = try boxFrom(FH_PLATE[0], FH_PLATE[1], plate_tol, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, null, FH_PLATE_MOVE, FH_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FH_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, null, vec.ZERO3, FH_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var joined = try solid_boolean.tests.sound(&plate, &hull_body, .@"union");
    defer joined.deinit();
    var box_shape = try boxFrom(FH_BOX[0], FH_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (FH_BOX_SHIFTS) |shift| for (FH_BOX_LIFTS) |lift| {
        var box = try euPlaced(&box_shape, 0, null, vec.ZERO3, vec.add(FH_BOX_NUDGE, .{ shift, 0, lift }), &diag);
        defer box.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the box shifted {e} more in x and {e} in z, move {d}\n", .{ shift, lift, m });
            _ = try expectStepEitherWay(&a, &b, &diag);
        }
    };
}

test "Fuzz solids: two faces in one plane are overlaid at their model's rounding, a corner the zone from the other's edge to rounding decided alike in either face's frame, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fj on 3b5e72da (run 238596), as the fuzzer drew it: box ∪
    // wall, apart, the box's side 1.8e-5 beyond the wall's, parallel within the angular
    // tolerance: one plane to the overlap rules, which the union runs on its result (its
    // features nearer than the minimum feature size). They overlaid the two faces in the
    // frame of the one first by index, the box's forward and the wall's swapped. The
    // wall's top corner lay the zone from the box's bottom edge to 2.84e-14: at a band of
    // the frame coordinates' size, 2.84e-14 in the wall's frame (at the tolerance,
    // refused) and 1.42e-14 in the box's (apart, made), so B ∪ A was refused where A ∪ B
    // was made (a raw `error.Degenerate` in the oracle's swapped union). The points carry
    // their model coordinates' rounding, so the overlay's bands are at that size
    // (`Overlay.source_size`), and the two frames decide alike. The wall lifted by each of
    // `FJ_WALL_LIFTS` and the box shifted by each of `FJ_BOX_SHIFTS`, the pair moved by
    // each of the moves, the union and the intersection decided alike either way round,
    // every operation through the solids oracles, mirrored as not
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(FJ_BOX[0], FJ_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var wall_shape = try euWall(FJ_WALL_AT, FJ_WALL_LO, FJ_WALL_HI, FJ_WALL_XSECTS, &diag);
    defer wall_shape.deinit();
    for (FJ_BOX_SHIFTS) |shift| for (FJ_WALL_LIFTS) |lift| {
        var box = try euPlaced(&box_shape, FJ_BOX_TURN, null, FJ_BOX_MOVE, vec.add(FJ_BOX_NUDGE, .{ shift, 0, 0 }), &diag);
        defer box.deinit();
        var wall = try euPlaced(&wall_shape, 0, null, vec.ZERO3, vec.add(FJ_WALL_NUDGE, .{ 0, 0, lift }), &diag);
        defer wall.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &wall, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the box shifted {e} more, the wall lifted {e}, move {d}\n", .{ shift, lift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned as in
        // place or refused, a distance at the band's edge rounded into it (D27, as
        // `oracle.expectMovedWhole` allows a step moved whole)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the box shifted {e} more, the wall lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ shift, lift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                if (std.meta.eql(outcome, unmirrored)) continue;
                for (outcome) |op| try testing.expect(op == .refused);
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: a seam along an edge of the other shows its side clearly only where the fragment leaves it past the tolerance of each face of the edge while over that face, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fk on c3df3d81 (run 49136), as the fuzzer drew it:
    // (hull ∪ hull) ∪ box. The first hull's edge lay in the plane of the box's side and
    // pierced the second hull's bottom there, 6e-5 over the box's bottom edge; the union's
    // edges along that bottom from the piercing ran within reach of the edge's first
    // 1.1e-4, across the side's plane. A fragment of the side, behind that bottom past the
    // tolerance (inside, as its section with the bottom read it), met the edge along that
    // 1.1e-4, and `classify.wedgeSide` read the wedge of the edge's two faces alone,
    // 6° apart: outside, the piece clear as every edge's was: `unclassified`,
    // IntersectionFailed, every operation either way round. The edge's faces are cut by
    // the bottom within reach of the piece: where the fragment leaves it past the tolerance
    // of each, the point put back on that face lies behind the bottom, off the face, so the
    // wedge shows nothing clearly there, as a section's face does not (`classify.departs`).
    // The box shifted by each of `FK_BOX_SHIFTS` more in x and each of `FK_BOX_LIFTS` more
    // in z, the chain moved by each of the moves, the union and the intersection decided
    // alike either way round, every operation through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FK_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, null, vec.ZERO3, FK_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var other_shape = try solid_hull.hull(talloc.allocator(), tol, &FK_OTHER_HULL, &diag);
    defer other_shape.deinit();
    var other_body = try euPlaced(&other_shape, 0, null, FK_OTHER_MOVE, FK_OTHER_NUDGE, &diag);
    defer other_body.deinit();
    var joined = try solid_boolean.tests.sound(&hull_body, &other_body, .@"union");
    defer joined.deinit();
    var box_shape = try boxFrom(FK_BOX[0], FK_BOX[1], tol, &diag);
    defer box_shape.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    for (FK_BOX_SHIFTS) |shift| for (FK_BOX_LIFTS) |lift| {
        const place = Affine.translate(vec.add(FK_BOX_NUDGE, .{ shift, 0, lift })).compose(&Affine.rotateAbout(middle, vec.X3, std.math.pi));
        var box = try transform.transform(talloc.allocator(), &box_shape, &place, .{}, &diag);
        defer box.deinit();
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the box shifted {e} more in x and {e} in z, move {d}\n", .{ shift, lift, m });
            _ = try expectStepEitherWay(&a, &b, &diag);
        }
    };
}

test "Fuzz solids: two faces' marks at one place along their line are not ordered across it, a hull's apex beside a box's corner refused alike mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fo on cf0456b6 (run 54846), as the fuzzer drew it:
    // ((hull − box) − wall) − top box. The last difference leaves a sliver of the hull over
    // the first box's side, the hull's apex 2e-5 off that side's plane, beside the side's
    // corner where the top box's side cuts the hull's face: the two 8.7e-5 apart, at one
    // place along the line of the hull's face with the side. The result's features are
    // nearer than its minimum feature size, so the overlap rules decide it, and they joined
    // the marks along that line in their order across it, by `line × (n_a + n_b)`: in place
    // along the hull's edge (each gap on both faces' boundaries), mirrored straight from
    // the side's far corner to the apex, a gap inside both faces 4.3e-5 from their
    // boundaries (`below_feature_size`): made in place, refused mirrored (the oracle's
    // mirrored replay). A mirror turns that order over while the line need not turn; the
    // marks at one place are not ordered, every pair asked, as the paves ask them (dv):
    // refused alike. The top box shifted by each of `FO_TOP_SHIFTS` more in x and each of
    // `FO_TOP_SLIDES` more in y, the pair moved by each of the moves, the union and the
    // intersection decided alike either way round, every operation through the solids
    // oracles; and the chain as drawn through the mirrored replay
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FO_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, FO_HULL_SCALE, vec.ZERO3, FO_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(FO_BOX[0], FO_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box = try euPlaced(&box_shape, 0, null, FO_BOX_MOVE, FO_BOX_NUDGE, &diag);
    defer box.deinit();
    const wall_index = std.mem.indexOfScalar(f64, &GAP_XSECTS, FO_WALL_XSECTS).?;
    const wall_gap: GapShape = .{ .kind = .wall, .at = FO_WALL_AT, .lo = FO_WALL_LO, .hi = FO_WALL_HI, .xsects = wall_index };
    var wall_shape = try wall_gap.build(tolerance.Tolerance.fromZone(FO_WALL_ZONE), &diag);
    defer wall_shape.deinit();
    const wall_place = Affine.translate(FO_WALL_NUDGE).compose(&Affine.rotateAbout(middle, vec.normalized(FO_WALL_AXIS).?, FO_WALL_TURN));
    var wall = try transform.transform(talloc.allocator(), &wall_shape, &wall_place, .{}, &diag);
    defer wall.deinit();
    var top_shape = try boxFrom(FO_TOP[0], FO_TOP[1], tol, &diag);
    defer top_shape.deinit();
    var cut = try solid_boolean.tests.sound(&hull_body, &box, .difference);
    defer cut.deinit();
    var walled = try solid_boolean.tests.sound(&cut, &wall, .difference);
    defer walled.deinit();
    // The chain as drawn, mirrored as the oracle replays it
    {
        var top = try euPlaced(&top_shape, 0, null, vec.ZERO3, FO_TOP_NUDGE, &diag);
        defer top.deinit();
        const steps = [_]oracle.Step{ .{ .other = box, .op = .difference }, .{ .other = wall, .op = .difference } };
        if (solid_boolean.pipeline.boolean(talloc.allocator(), &walled, &top, .difference, .{}, &diag, null)) |made| {
            var result = made;
            defer result.deinit();
            const all = steps ++ [_]oracle.Step{.{ .other = top, .op = .difference }};
            try oracle.expectMirrored(&hull_body, &all, &result, SOLID_REACH, &diag);
            // The hull's face through the first box's side keeps one edge from the top's
            // side down past z = 3, joined (`simplify.hold`) from the section piece the
            // paves drew between the two sides and the first difference's edge on the
            // box's side, on that edge's line (D28), which holds the run's end at the
            // top's side 3e-5 off (a reach of 4e-5). That line passes the hull's apex, a
            // corner of the face, 2e-5 off, 5e-5 from the joined edge's segment, where the
            // paves read the apex 5e-5 from the section piece, apart: a vertex "on" an
            // edge of its face it does not end (`incidence.Decider.onEdgeOrLine`) that no
            // pave misread. The result's features are nearer than its minimum feature
            // size, as before the join (5e-5 against 8e-5), which an operation's result
            // may be (§6): the overlap rules decided it, and the next boolean refuses it
            // (`pipeline.featureSize`, the apex 2e-5 from the edge's line)
            var far = try boxFrom(.{ 20, 20, 20 }, .{ 21, 21, 21 }, tol, &diag);
            defer far.deinit();
            var next = Diagnostics.init(talloc.allocator());
            defer next.deinit();
            try testing.expectError(error.Degenerate, solid_boolean.pipeline.boolean(talloc.allocator(), &result, &far, .@"union", .{}, &next, null));
            try testing.expectEqual(diagnostics.Code.below_feature_size, next.first().?.code);
        } else |err| {
            try oracle.clean(err);
            try oracle.expectMirroredRefused(&hull_body, &steps, &top, .difference, &diag);
        }
    }
    for (FO_TOP_SHIFTS) |shift| for (FO_TOP_SLIDES) |slide| {
        var top = try euPlaced(&top_shape, 0, null, vec.ZERO3, vec.add(FO_TOP_NUDGE, .{ shift, slide, 0 }), &diag);
        defer top.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &walled, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &top, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the top box shifted {e} more in x and {e} in y, move {d}\n", .{ shift, slide, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned, each
        // operation as in place or refused, a distance at the band's edge rounded into it
        // (D27, as `oracle.expectMovedWhole` allows a step moved whole: the union is
        // refused `pinched` turned a quarter or a half, before as since)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the top box shifted {e} more in x and {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, slide, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: a tied common block takes the line lying nearer the planes its faces may take, a hull's edge and a box's side the tolerance apart less a band, either way round, mirrored, turned and far" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fp on cf0456b6 (run 38767), as the fuzzer drew it: (hull ∪
    // hull) ∩ box. The second hull's edge along x = -2e-5 and the box's edge beside it,
    // 2e-5 apart less a band, are one common block, a face of each along it (the hull's
    // face and the box's side), so the block is tied (`Provenance.tiedLines`); neither
    // line lies in both faces' planes, and it took the first operand's line. The
    // intersection is a sliver wedge whose end face, a triangle 3.2e-5 by 8.7e-5, measured
    // 0.92 of the least area that is no sliver's on the hull's line (`sliver_face`) and
    // more on the box's: refused forward, made the other way round (the oracle's SwapMade).
    // At one zone the line nearer the planes its faces may take, the box's (1.9e-5 off the
    // hull's face, against 2e-5 off the box's side), either way round. The box slid by
    // each of `FP_BOX_SLIDES` more in y and each of `FP_BOX_LIFTS` more in z, the pair
    // moved by each of the moves, the union and the intersection decided alike either way
    // round, every operation through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FP_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, FP_HULL_SCALE, FP_HULL_MOVE, FP_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var other_shape = try solid_hull.hull(talloc.allocator(), tol, &FP_OTHER_HULL, &diag);
    defer other_shape.deinit();
    var other_body = try euPlaced(&other_shape, 0, null, FP_OTHER_MOVE, FP_OTHER_NUDGE, &diag);
    defer other_body.deinit();
    var joined = try solid_boolean.tests.sound(&hull_body, &other_body, .@"union");
    defer joined.deinit();
    var box_shape = try boxFrom(FP_BOX[0], FP_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (FP_BOX_SLIDES) |slide| for (FP_BOX_LIFTS) |lift| {
        var box = try euPlaced(&box_shape, 0, null, vec.ZERO3, vec.add(FP_BOX_NUDGE, .{ 0, slide, lift }), &diag);
        defer box.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the box slid {e} more in y and {e} in z, move {d}\n", .{ slide, lift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned, each
        // operation as in place or refused, a distance at the band's edge rounded into it
        // (D27, as `oracle.expectMovedWhole` allows a step moved whole)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the box slid {e} more in y and {e} in z, move {d}: {any}, unmoved or near {any}\n", .{ slide, lift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: two faces in one plane whose corners lie the zone apart to rounding are refused alike, not welded by the order they come in, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fq on cf0456b6 (run 38428), as the fuzzer drew it: box ∪
    // box, apart. The union's result has features nearer than the minimum feature size, so
    // the boolean runs the overlap rules on it; they overlay the two boxes' sides, in one
    // plane, whose corners lie the zone less 5.6e-14 apart there (a band of 5.7e-14 at the
    // model's size). The overlay welded each point to the first kept within the zone, with
    // no band: the second face's corner onto the first's, which face is first following
    // the operands' order, and the edge so moved lay at the zone of a third point to
    // rounding one way round only: A ∪ B made, B ∪ A refused `at_tolerance`, in place,
    // turned and mirrored (fj's band, at the model's size, the same in both). A point the
    // zone from a kept one to rounding is refused, as the paves' welder refuses one at its
    // radius (D27). The second box shifted by each of `FQ_SECOND_SHIFTS` in y, the pair
    // moved by each of the moves, the union and the intersection decided alike either way
    // round, every operation through the solids oracles, mirrored as not and turned or far
    // as not or refused
    const moves = MOVES ++ [_]Affine{Affine.translate(FN_MOVE_SHIFT).compose(&Affine.rotate(vec.Z3, FN_MOVE_TURN))};
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try boxFrom(FQ_FIRST[0], FQ_FIRST[1], tol, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, std.math.pi, null, vec.ZERO3, FQ_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(FQ_SECOND[0], FQ_SECOND[1], tol, &diag);
    defer second_shape.deinit();
    for (FQ_SECOND_SHIFTS) |shift| {
        var second = try euPlaced(&second_shape, 0, null, FQ_SECOND_MOVE, .{ 0, shift, 0 }, &diag);
        defer second.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the second box shifted {e} in y, move {d}\n", .{ shift, m });
            var a = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused (D27: a refusal may move by
        // the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the second box shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    }
}

test "Fuzz solids: a coplanar group's plane keeps a face apart from the other operand's features the paves found apart, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fu on 634fd16f (run 148895), as the fuzzer drew it:
    // (plate ∪ plate) ∪ box. The second plate's end and the box's side are one plane to
    // 1.6e-13, facing apart, a coplanar group whose planes the tie rule tells apart by the
    // operands' order alone. The first plate's end faces the box's side the tolerance and
    // 8.5e-14 away, apart by the paves (a band of 5.7e-14); given the second plate's end's
    // plane (the first operand's), the side kept came the tolerance less 7.1e-14 from it,
    // and the union was refused at the result's feature size (faces within the tolerance
    // away from where they meet) A ∪ B and made B ∪ A, the side's own plane kept. A plane
    // that would take a face of the group within the tolerance of a feature the paves
    // found apart from it presses it, of either operand (`Provenance.keepsApart`). The
    // second plate's end shifted by each of `FU_SECOND_SHIFTS` and the box's side by each
    // of `FU_BOX_SHIFTS` in x, the pair moved by each of the moves, every operation decided
    // alike either way round through the solids oracles, mirrored as not and turned or far
    // as not or refused
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, FU_PLATE_XSECTS).?;
    const first_gap: GapShape = .{ .kind = .plate, .at = FU_FIRST_AT, .lo = FU_FIRST_LO, .hi = FU_FIRST_HI, .xsects = xsects };
    var first_shape = try first_gap.build(tol, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, null, FU_FIRST_MOVE, FU_FIRST_NUDGE, &diag);
    defer first.deinit();
    const second_gap: GapShape = .{ .kind = .plate, .at = FU_SECOND_AT, .lo = FU_SECOND_LO, .hi = FU_SECOND_HI, .xsects = xsects };
    var second_shape = try second_gap.build(tol, &diag);
    defer second_shape.deinit();
    var box_shape = try boxFrom(FU_BOX[0], FU_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (FU_SECOND_SHIFTS) |second_shift| for (FU_BOX_SHIFTS) |box_shift| {
        var second = try euPlaced(&second_shape, 0, null, FU_SECOND_MOVE, vec.add(FU_SECOND_NUDGE, .{ second_shift, 0, 0 }), &diag);
        defer second.deinit();
        var plates = try solid_boolean.pipeline.boolean(talloc.allocator(), &first, &second, .@"union", .{}, &diag, null);
        defer plates.deinit();
        var box = try euPlaced(&box_shape, 0, FU_BOX_SCALE, vec.ZERO3, vec.add(FU_BOX_NUDGE, .{ box_shift, 0, 0 }), &diag);
        defer box.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the second plate shifted {e}, the box {e} in x, move {d}\n", .{ second_shift, box_shift, m });
            var a = try transform.transform(talloc.allocator(), &plates, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused (D27: a refusal may move by
        // the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the second plate shifted {e}, the box {e} in x, move {d}: {any}, unmoved or near {any}\n", .{ second_shift, box_shift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    };
}

test "Fuzz solids: a slit where two solids of a union touch along a line bounds no area wherever the body lies, the chain moved whole, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fr on 634fd16f (run 5035), as the fuzzer drew it: box ∩ box
    // ∪ box. The intersection is a slab 1.99e-3 thin whose corner edge lies 5e-6 inside the
    // third box's side, so the union is two solids touching along a line, the side holding
    // the edge as a slit: a hole whose loop runs one edge there and back, of no area. The
    // checker walked each coedge from its own start, the edge's range counted down for the
    // coedge against it, so moved whole (turned at the angular band's edge, 3.7e5 out) the
    // two walks ran through points apart by the rounding there and the slit read as a hole of
    // 7e-15 wound backwards: the boolean failed on its own result (`NotValid`). Both coedges
    // now walk the edge's own samples, a slit no area but its sum's rounding. The third box
    // shifted by each of `FR_THIRD_SHIFTS` in y, the chain moved whole by each of the moves,
    // the union decided alike either way round, every operation through the solids oracles;
    // the union made in place moved by each move; the last step's operands mirrored as not,
    // turned as not or refused
    const moves = MOVES ++ [_]Affine{Affine.translate(FR_MOVE_SHIFT).compose(&Affine.rotate(vec.normalized(FR_MOVE_AXIS).?, FR_FIRST_TURN))};
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try boxFrom(FR_FIRST[0], FR_FIRST[1], tol, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, FR_FIRST_TURN, null, FR_FIRST_MOVE, FR_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(FR_SECOND[0], FR_SECOND[1], tol, &diag);
    defer second_shape.deinit();
    var third_shape = try boxFrom(FR_THIRD[0], FR_THIRD[1], tol, &diag);
    defer third_shape.deinit();
    for (FR_THIRD_SHIFTS) |shift| {
        var steps = [_]oracle.Step{
            .{ .other = try euPlaced(&second_shape, 0, null, FR_SECOND_MOVE, FR_SECOND_NUDGE, &diag), .op = .intersection },
            .{ .other = try euPlaced(&third_shape, 0, null, vec.ZERO3, vec.add(FR_THIRD_NUDGE, .{ 0, shift, 0 }), &diag), .op = .@"union" },
        };
        defer for (&steps) |*step| step.other.deinit();
        var slab = try solid_boolean.tests.sound(&first, &steps[0].other, steps[0].op);
        defer slab.deinit();
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &slab, &steps[1].other, steps[1].op, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the third box shifted {e} in y, move {d}\n", .{ shift, m });
            var a = try transform.transform(talloc.allocator(), &slab, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &steps[1].other, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
            if (made) |*result| {
                if (try resultMoved(result, &move, &diag)) |moved| {
                    var body = moved;
                    body.deinit();
                }
                // The chain again, moved whole (a mirror is `expectMirrored`'s)
                if (m != 0 and !test_moves.of(m).mirrored) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
            }
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused (D27: a refusal may move by
        // the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the third box shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    }
}

test "Fuzz solids: a coplanar group's plane holding it to rounding refuses where it would change the plane chosen, the chain moved whole, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fn on cf0456b6 (run 60109), as the fuzzer drew it:
    // hull ∪ plate − wall ∪ box. The box's side and the wall's, 1e-5 apart, are one
    // coplanar group; a corner of it at y = 3 lies 2e-5 less 5.7e-14 from the box's plane
    // (the tolerance, reach 2e-5) and 1e-5 from the wall's. In place D27's band, 4.3e-14 at
    // 3, kept the box's plane holding the group and it was chosen, moving the group least;
    // moved whole (turned at the angular band's edge, 2.2e3 out) the band, 2.8e-11, made it
    // the tolerance to rounding, and `Provenance.representative` dropped it silently and
    // took the wall's, a vertex fewer (79 against 78). A plane holding the group to rounding
    // that would be chosen, or alike to the plane chosen, refuses (`at_tolerance`). The box
    // shifted by each of `FN_BOX_SHIFTS` in y, the chain moved whole by each of the moves,
    // the last union decided alike either way round, every operation through the solids
    // oracles; the last step's operands mirrored as not, turned as not or refused
    const moves = MOVES ++ [_]Affine{Affine.translate(FN_MOVE_SHIFT).compose(&Affine.rotate(vec.Z3, FN_MOVE_TURN))};
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FN_HULL, &diag);
    defer hull_shape.deinit();
    var first = try euPlaced(&hull_shape, 0, null, vec.ZERO3, FN_HULL_NUDGE, &diag);
    defer first.deinit();
    const plate_gap: GapShape = .{ .kind = .plate, .at = FN_PLATE_AT, .lo = FN_PLATE_LO, .hi = FN_PLATE_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, FN_PLATE_XSECTS).? };
    var plate_shape = try plate_gap.build(tol, &diag);
    defer plate_shape.deinit();
    const plate_place = Affine.translate(FN_PLATE_NUDGE).compose(&Affine.translate(FN_PLATE_MOVE).compose(&Affine.rotateAbout(middle, vec.X3, std.math.pi)));
    var wall_shape = try euWall(FN_WALL_AT, FN_WALL_LO, FN_WALL_HI, FN_WALL_XSECTS, &diag);
    defer wall_shape.deinit();
    var box_shape = try boxFrom(FN_BOX[0], FN_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (FN_BOX_SHIFTS) |shift| {
        var steps = [_]oracle.Step{
            .{ .other = try transform.transform(talloc.allocator(), &plate_shape, &plate_place, .{}, &diag), .op = .@"union" },
            .{ .other = try euPlaced(&wall_shape, 0, null, vec.ZERO3, FN_WALL_NUDGE, &diag), .op = .difference },
            .{ .other = try euPlaced(&box_shape, std.math.pi, null, vec.ZERO3, vec.add(FN_BOX_NUDGE, .{ 0, shift, 0 }), &diag), .op = .@"union" },
        };
        defer for (&steps) |*step| step.other.deinit();
        var joined = try solid_boolean.pipeline.boolean(talloc.allocator(), &first, &steps[0].other, steps[0].op, .{}, &diag, null);
        defer joined.deinit();
        var before_last = try solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &steps[1].other, steps[1].op, .{}, &diag, null);
        defer before_last.deinit();
        // The last step refused in place (the box's plane the tolerance to rounding from
        // the corner) leaves the chain nothing to compare moved
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &before_last, &steps[2].other, steps[2].op, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the box shifted {e} in y, move {d}\n", .{ shift, m });
            var a = try transform.transform(talloc.allocator(), &before_last, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &steps[2].other, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
            // The chain again, moved whole (a mirror is `expectMirrored`'s: a chain
            // mirrored may pick another of a run's equal joins, `simplify.decide`)
            if (made) |*result| if (m != 0 and !test_moves.of(m).mirrored) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused, a distance at the band's edge
        // rounded into it (D27: a refusal may move by the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the box shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    }
}

test "Fuzz solids: a coplanar group's plane chosen by what it moves takes two planes moving it alike to the largest coordinate's rounding as a tie, the chain moved whole, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fl on cf0456b6 (run 27462), as the fuzzer drew it:
    // plate ∪ plate ∪ hull ∩ plate. The plates' tops, 1e-4 apart, are one coplanar group,
    // given the plane of the face that moves the group's kept fragments least
    // (`Provenance.representative`): 4.9999969e-5 on the second's, 5.0000032e-5 on the
    // first's, the nudges' share of their areas. In place that told them apart and the top
    // took the second's plane; moved whole (turned at the angular band's edge, 3.7e5 out)
    // the rounding there tied them and the tie rule took the first's (the inner). The
    // cutter's bottom meets that top at the angular tolerance less D27's band, so the edge
    // between them moved by 1e-4 over the angle, 7e-3, and the result's area by 1.4. Two
    // planes moving the group alike to the rounding at the largest coordinate the
    // tolerance takes are a tie wherever the model lies. The second plate shifted by each
    // of `FL_SECOND_SHIFTS` in y and lifted by each of `FL_SECOND_LIFTS`, the cutter turned
    // by each of `FL_CUTTER_TURNS`; the chain moved whole by each of the moves, the plates'
    // union decided alike either way round, every operation through the solids oracles
    const moves = MOVES[1..].* ++ [_]Affine{Affine.translate(FL_MOVE_SHIFT).compose(&Affine.rotate(vec.Y3, FL_MOVE_TURN))};
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const plates = tolerance.Tolerance.fromZone(FL_PLATE_ZONE);
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var first_shape = try boxFrom(FL_FIRST[0], FL_FIRST[1], plates, &diag);
    defer first_shape.deinit();
    var first = try transform.transform(talloc.allocator(), &first_shape, &Affine.translate(FL_FIRST_NUDGE), .{}, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(FL_SECOND[0], FL_SECOND[1], plates, &diag);
    defer second_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FL_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try transform.transform(talloc.allocator(), &hull_shape, &Affine.translate(FL_HULL_NUDGE).compose(&Affine.rotateAbout(middle, vec.Z3, FL_HULL_TURN)), .{}, &diag);
    defer hull_body.deinit();
    var cutter_shape = try boxFrom(FL_CUTTER[0], FL_CUTTER[1], plates, &diag);
    defer cutter_shape.deinit();
    for (FL_CUTTER_TURNS) |turn| for (FL_SECOND_SHIFTS) |shift| for (FL_SECOND_LIFTS) |lift| {
        const second_place = Affine.translate(vec.add(FL_SECOND_NUDGE, .{ 0, shift, lift })).compose(&Affine.translate(FL_SECOND_MOVE));
        const second = try transform.transform(talloc.allocator(), &second_shape, &second_place, .{}, &diag);
        const cutter_place = Affine.translate(FL_CUTTER_NUDGE).compose(&Affine.translate(FL_CUTTER_MOVE).compose(&Affine.rotateAbout(middle, vec.X3, turn)));
        var steps = [_]oracle.Step{
            .{ .other = second, .op = .@"union" },
            .{ .other = try hull_body.clone(talloc.allocator()), .op = .@"union" },
            .{ .other = try transform.transform(talloc.allocator(), &cutter_shape, &cutter_place, .{}, &diag), .op = .intersection },
        };
        defer for (&steps) |*step| step.other.deinit();
        var result = try first.clone(talloc.allocator());
        defer result.deinit();
        for (steps) |step| {
            var next = try solid_boolean.pipeline.boolean(talloc.allocator(), &result, &step.other, step.op, .{}, &diag, null);
            std.mem.swap(Body, &result, &next);
            next.deinit();
        }
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the cutter turned {d}, the second plate shifted {e} more in y and {e} in z, move {d}\n", .{ turn, shift, lift, m });
            var a = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer b.deinit();
            _ = try expectStepEitherWay(&a, &b, &diag);
            try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
        }
    };
}

test "Fuzz solids: two crossings of one edge with two edges of a corner, as near, are taken the steeper first, its vertex standing for both, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ft on 634fd16f (run 51290), as the fuzzer drew it:
    // (hull ∪ box) − hull, then with a top box. The top box's bottom edge, 1e-5 inside the
    // first box's bottom, crosses two edges of the bottom at one of its corners, 4.4e-5
    // apart, both 1e-5 away (as near: an edge parallel to a face is as near every edge of
    // it). The paves took such pairs in the edges' numbering, which a mirror changes: the
    // steep crossing (76°) first, its vertex 2.43e-5 from the shallow edge (34°), on it,
    // and the shallow pair took it; the shallow crossing first, its vertex 4.27e-5 from
    // the steep edge and within reach of both faces of that edge (`featureSize`,
    // `below_feature_size`): every operation refused forward, the union made mirrored (the
    // oracle's mirrored replay). Pairs as near are taken the steeper first, whose point
    // is the nearer to the other's line: made alike. The top box slid by each of
    // `FT_TOP_SLIDES` more in y and lifted by each of `FT_TOP_LIFTS` more in z, the chain
    // moved whole by each of the moves (a move of the first two steps' result keeps its
    // numbering; the steps made again of the moved solids number it as the move has it),
    // the last step's union and intersection decided alike either way round, every
    // operation through the solids oracles; and the chain as drawn through the mirrored
    // replay
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FT_HULL, &diag);
    defer hull_shape.deinit();
    const hull_place = Affine.translate(FT_HULL_NUDGE).compose(&Affine.rotateAbout(middle, vec.normalized(FT_HULL_AXIS).?, FT_HULL_TURN));
    var hull_body = try transform.transform(talloc.allocator(), &hull_shape, &hull_place, .{}, &diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(FT_BOX[0], FT_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box = try euPlaced(&box_shape, 0, null, vec.ZERO3, FT_BOX_NUDGE, &diag);
    defer box.deinit();
    var cut_shape = try solid_hull.hull(talloc.allocator(), tol, &FT_CUT, &diag);
    defer cut_shape.deinit();
    var cut = try euPlaced(&cut_shape, 0, null, vec.ZERO3, FT_CUT_NUDGE, &diag);
    defer cut.deinit();
    // The first two steps moved whole (made by booleans of the moved solids, which number
    // the result's edges as the move leaves them, unlike a move of the result)
    var cutaways: [moves.len]Body = undefined;
    var built: usize = 0;
    defer for (cutaways[0..built]) |*body| body.deinit();
    for (moves) |move| {
        var operands: [3]Body = undefined;
        var placed: usize = 0;
        defer for (operands[0..placed]) |*body| body.deinit();
        for ([_]*const Body{ &hull_body, &box, &cut }) |solid| {
            operands[placed] = try transform.transform(talloc.allocator(), solid, &move, .{}, &diag);
            placed += 1;
        }
        var joined = try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
        defer joined.deinit();
        cutaways[built] = try solid_boolean.tests.sound(&joined, &operands[2], .difference);
        built += 1;
    }
    const cutaway = &cutaways[0];
    var top_shape = try boxFrom(FT_TOP[0], FT_TOP[1], tol, &diag);
    defer top_shape.deinit();
    // The chain as drawn, each operation of the last step mirrored as the oracle replays it
    {
        var top = try euPlaced(&top_shape, 0, null, vec.ZERO3, FT_TOP_NUDGE, &diag);
        defer top.deinit();
        const steps = [_]oracle.Step{ .{ .other = box, .op = .@"union" }, .{ .other = cut, .op = .difference } };
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the chain as drawn, the {t}\n", .{op});
            if (solid_boolean.pipeline.boolean(talloc.allocator(), cutaway, &top, op, .{}, &diag, null)) |made| {
                var result = made;
                defer result.deinit();
                const all = steps ++ [_]oracle.Step{.{ .other = top, .op = op }};
                try oracle.expectMirrored(&hull_body, &all, &result, SOLID_REACH, &diag);
            } else |err| {
                try oracle.clean(err);
                try oracle.expectMirroredRefused(&hull_body, &steps, &top, op, &diag);
            }
        }
    }
    for (FT_TOP_SLIDES) |slide| for (FT_TOP_LIFTS) |lift| {
        var top = try euPlaced(&top_shape, 0, null, vec.ZERO3, vec.add(FT_TOP_NUDGE, .{ 0, slide, lift }), &diag);
        defer top.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var b = try transform.transform(talloc.allocator(), &top, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the top box slid {e} more in y and lifted {e}, move {d}\n", .{ slide, lift, m });
            outcomes[m] = try expectStepEitherWay(&cutaways[m], &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned, each
        // operation as in place or refused, a distance at the band's edge rounded into it
        // (D27, as `oracle.expectMovedWhole` allows a step moved whole)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the top box slid {e} more in y and lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ slide, lift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: find ft's top box tilted a hair, its two crossings' gaps a hair apart, is decided alike in place, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, A1: edge–edge's crossings as near as each other to rounding
    // are taken the steeper first, a choice of order that refuses nothing, grouped to D27's
    // band at the crossings' coordinates: gaps 1e-13 to 1e-11 apart were nearer first in
    // place, every operation refused below the feature size, and steeper first moved 3e5
    // out, made. To the largest band, steeper first wherever the chain lies. The chain
    // moved whole by each move, each operation's outcome as in place
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FT_HULL, &diag);
    defer hull_shape.deinit();
    const hull_place = Affine.translate(FT_HULL_NUDGE).compose(&Affine.rotateAbout(middle, vec.normalized(FT_HULL_AXIS).?, FT_HULL_TURN));
    var hull_body = try transform.transform(talloc.allocator(), &hull_shape, &hull_place, .{}, &diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(FT_BOX[0], FT_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box = try euPlaced(&box_shape, 0, null, vec.ZERO3, FT_BOX_NUDGE, &diag);
    defer box.deinit();
    var cut_shape = try solid_hull.hull(talloc.allocator(), tol, &FT_CUT, &diag);
    defer cut_shape.deinit();
    var cut = try euPlaced(&cut_shape, 0, null, vec.ZERO3, FT_CUT_NUDGE, &diag);
    defer cut.deinit();
    var cutaways: [moves.len]Body = undefined;
    var built: usize = 0;
    defer for (cutaways[0..built]) |*body| body.deinit();
    for (moves) |move| {
        var operands: [3]Body = undefined;
        var placed: usize = 0;
        defer for (operands[0..placed]) |*body| body.deinit();
        for ([_]*const Body{ &hull_body, &box, &cut }) |solid| {
            operands[placed] = try transform.transform(talloc.allocator(), solid, &move, .{}, &diag);
            placed += 1;
        }
        var joined = try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
        defer joined.deinit();
        cutaways[built] = try solid_boolean.tests.sound(&joined, &operands[2], .difference);
        built += 1;
    }
    var top_shape = try boxFrom(FT_TOP[0], FT_TOP[1], tol, &diag);
    defer top_shape.deinit();
    var top_drawn = try euPlaced(&top_shape, 0, null, vec.ZERO3, FT_TOP_NUDGE, &diag);
    defer top_drawn.deinit();
    var differing: usize = 0;
    for (FT_TOP_TILTS) |tilt| {
        var top = try transform.transform(talloc.allocator(), &top_drawn, &Affine.rotateAbout(.{ 2.5, 2, 3 }, vec.Y3, tilt), .{}, &diag);
        defer top.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var b = try transform.transform(talloc.allocator(), &top, &move, .{}, &diag);
            defer b.deinit();
            for (oracle.OPS, 0..) |op, o| outcomes[m][o] = try booleanOutcome(&cutaways[m], &b, op);
        }
        for (outcomes[1..], 1..) |outcome, m| {
            if (std.meta.eql(outcomes[0], outcome)) continue;
            std.debug.print("tilt {e}, move {d}: {any}, in place {any}\n", .{ tilt, m, outcome, outcomes[0] });
            differing += 1;
        }
    }
    try testing.expectEqual(0, differing);
}

test "Fuzz solids: a piece several edges of one operand share with an edge of the other is decided against each of them, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fx on e40838c9 (run 209925): a plate 3 tolerances
    // thick with a hull whose apex merged with the plate's top corner, the hull's three
    // edges from it each passing the plate's bottom corner within reach, so each has the
    // piece between the two corners, as the plate's corner edge has. One edge of the hull
    // runs along the plate's, two at 19 degrees to it: their crossing stretched by the
    // tolerance (`pave.alongEachOther`). The common blocks kept one edge of the first
    // operand per piece: the plate first, the hull's three were each asked against the
    // plate's edge and the union refused (`edge_too_short`); the hull first, only its last
    // edge, the upright one, and the union was made. Every edge of the first operand along
    // the piece is asked: refused alike. The hull shifted by each of `FX_HULL_SHIFTS` in x
    // and lifted by each of `FX_HULL_LIFTS`, both moved by each of the moves, every
    // operation either way round through the solids oracles; mirrored as not, turned as not
    // or refused
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const gap: GapShape = .{ .kind = .plate, .at = FX_PLATE_AT, .lo = FX_PLATE_LO, .hi = FX_PLATE_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, FX_PLATE_XSECTS).? };
    var plate_shape = try gap.build(tol, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, null, FX_PLATE_MOVE, vec.ZERO3, &diag);
    defer plate.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FX_HULL, &diag);
    defer hull_shape.deinit();
    for (FX_HULL_SHIFTS) |shift| for (FX_HULL_LIFTS) |lift| {
        var hull_body = try euPlaced(&hull_shape, 0, null, FX_HULL_MOVE, vec.add(FX_HULL_NUDGE, .{ shift, 0, lift }), &diag);
        defer hull_body.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &plate, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &hull_body, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the hull shifted {e} in x and lifted {e}, move {d}\n", .{ shift, lift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned, each
        // operation as in place or refused, a distance at the band's edge rounded into it
        // (D27, as `oracle.expectMovedWhole` allows a step moved whole)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the hull shifted {e} in x and lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ shift, lift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: a pair of marks whose place along two faces' line hangs on the angular tolerance is refused only where the pieces hang on it, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find fz on 42ba0dd6 (run 25581): hull ∪ plate ∪ plate. The second
    // plate's upright corner edge, 4.2e-5 long, lies on the hull's face at 45° and within
    // reach of the first plate's side, turned by the angular tolerance's own angle: in
    // the union, the overlap rules found its two ends on the side's plane, apart across the
    // two faces' line by the side's turn from square to it, at one place to rounding, and
    // refused the union the boolean made, in every frame and either way round, though every
    // mark of the two faces lay outside the side and no piece hung on it. Refused only where
    // the pieces asked hang on the pair (`planar_faces.Along.places`). The first plate turned
    // by each of `FZ_FIRST_TURNS` and shifted by each of `FZ_FIRST_SHIFTS` in y, the step
    // moved by each of the moves, every operation either way round through the solids
    // oracles; mirrored as not, turned as not or refused
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FZ_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, FZ_HULL_TURN, null, FZ_HULL_MOVE, vec.ZERO3, &diag);
    defer hull_body.deinit();
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, FZ_PLATE_XSECTS).?;
    const first_gap: GapShape = .{ .kind = .plate, .at = FZ_FIRST_AT, .lo = FZ_FIRST_LO, .hi = FZ_FIRST_HI, .xsects = xsects };
    var first_shape = try first_gap.build(tol, &diag);
    defer first_shape.deinit();
    const second_gap: GapShape = .{ .kind = .plate, .at = FZ_SECOND_AT, .lo = FZ_SECOND_LO, .hi = FZ_SECOND_HI, .xsects = xsects };
    var second_shape = try second_gap.build(tol, &diag);
    defer second_shape.deinit();
    var second = try euPlaced(&second_shape, 0, null, FZ_SECOND_MOVE, vec.ZERO3, &diag);
    defer second.deinit();
    for (FZ_FIRST_TURNS) |turn| for (FZ_FIRST_SHIFTS) |shift| {
        var first = try euPlaced(&first_shape, turn, null, FZ_FIRST_MOVE, vec.add(FZ_FIRST_NUDGE, .{ 0, shift, 0 }), &diag);
        defer first.deinit();
        var joined = try solid_boolean.tests.sound(&hull_body, &first, .@"union");
        defer joined.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the first plate turned {e} and shifted {e} in y, move {d}\n", .{ turn, shift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned, each
        // operation as in place or refused (D27: a refusal may move by the band)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the first plate turned {e} and shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ turn, shift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: a coplanar group with faces facing both ways is ordered whole by the tie rule, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gc on 42ba0dd6 (run 213278): (box ∪ plate − box) ∩
    // box. The first operand's box and plate sides at x = 2.0002 are one plane record
    // facing apart, and the cut's side faces as the plate's 1e-4 off: three candidates of
    // one group, moving it alike to the band. Pair by pair the tie rule ordered them in a
    // circle (the cut's before the box's by the finer zone, the box's before the plate's by
    // index, the plate's before the cut's as the inner plane), the sort took the operands'
    // order, and the intersection had 17 vertices A ∩ B and 16 B ∩ A, the plate's plane
    // one way round and the cut's the other. Read along the way every candidate plane
    // faces (`TieFace.wayOf`), the plate's plane both ways round. The first box shifted by
    // each of `GC_BOX_SHIFTS` and the cut by each of `GC_CUT_SHIFTS` in x, the chain moved
    // whole by each of the moves, every operation either way round through the solids
    // oracles; mirrored as not, turned as not or refused
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const plate_tol = tolerance.Tolerance.fromZone(GC_PLATE_ZONE);
    var box_shape = try boxFrom(GC_BOX[0], GC_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var plate_shape = try boxFrom(GC_PLATE[0], GC_PLATE[1], plate_tol, &diag);
    defer plate_shape.deinit();
    var plate = try placedAbout(&plate_shape, vec.Z3, 0, GC_PLATE_MOVE, GC_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var notch_shape = try boxFrom(GC_NOTCH[0], GC_NOTCH[1], tol, &diag);
    defer notch_shape.deinit();
    var notch = try placedAbout(&notch_shape, vec.Y3, std.math.pi / 4.0, GC_NOTCH_MOVE, GC_NOTCH_NUDGE, &diag);
    defer notch.deinit();
    var cut_shape = try boxFrom(GC_CUT[0], GC_CUT[1], tol, &diag);
    defer cut_shape.deinit();
    for (GC_BOX_SHIFTS) |box_shift| {
        var box = try placedAbout(&box_shape, vec.X3, GC_BOX_TURN, vec.ZERO3, vec.add(GC_BOX_NUDGE, .{ box_shift, 0, 0 }), &diag);
        defer box.deinit();
        // The chain's first steps moved whole (made of the moved solids, numbered as the
        // move has them)
        var cutaways: [moves.len]Body = undefined;
        var built: usize = 0;
        defer for (cutaways[0..built]) |*body| body.deinit();
        for (moves) |move| {
            var moved_box = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer moved_box.deinit();
            var moved_plate = try transform.transform(talloc.allocator(), &plate, &move, .{}, &diag);
            defer moved_plate.deinit();
            var moved_notch = try transform.transform(talloc.allocator(), &notch, &move, .{}, &diag);
            defer moved_notch.deinit();
            var joined = try solid_boolean.tests.sound(&moved_box, &moved_plate, .@"union");
            defer joined.deinit();
            cutaways[built] = try solid_boolean.tests.sound(&joined, &moved_notch, .difference);
            built += 1;
        }
        for (GC_CUT_SHIFTS) |cut_shift| {
            var cut = try placedAbout(&cut_shape, vec.Z3, 0, GC_CUT_MOVE, vec.add(GC_CUT_NUDGE, .{ cut_shift, 0, 0 }), &diag);
            defer cut.deinit();
            var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (moves, 0..) |move, m| {
                var b = try transform.transform(talloc.allocator(), &cut, &move, .{}, &diag);
                defer b.deinit();
                errdefer std.debug.print("the box shifted {e} and the cut {e} in x, move {d}\n", .{ box_shift, cut_shift, m });
                outcomes[m] = try expectStepEitherWay(&cutaways[m], &b, &diag);
            }
            try expectMovedAlike(&outcomes);
        }
    }
}

test "Fuzz solids: a coplanar group whose operand touches itself in planes one to rounding is ordered whole by the tie rule, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find gd on 42ba0dd6 (run 105206): hull ∪ box ∪ wall ∪ box. The
    // union of the first three touches itself at y = 1.00002, its two faces there facing
    // apart on two records one plane to rounding (2.9e-14 apart), and the last box's side
    // faces as one of them 1.5e-5 off; the three planes move the group alike to the band.
    // The tie rule ordered them in a circle (the last box's before the face facing it by
    // the operands' order, that before the other by index, the other before the last
    // box's as the inner plane), and the union had 49 vertices A ∪ B and 50 B ∪ A. Read
    // along the way every plane faces (`TieFace.wayOf`, the two records one plane to
    // rounding), the union's plane both ways round. The last box shifted by each of
    // `GD_LAST_SHIFTS` in y, the chain moved whole by each of the moves, every operation
    // either way round through the solids oracles; mirrored as not, turned as not or refused
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GD_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try placedAbout(&hull_shape, vec.X3, GD_TURN, GD_HULL_MOVE, GD_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(GD_BOX[0], GD_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.Z3, std.math.pi, GD_BOX_MOVE, GD_BOX_NUDGE, &diag);
    defer box.deinit();
    var wall_shape = try euWall(GD_WALL_AT, GD_WALL_LO, GD_WALL_HI, GD_WALL_XSECTS, &diag);
    defer wall_shape.deinit();
    var wall = try placedAbout(&wall_shape, vec.Y3, GD_TURN, vec.ZERO3, GD_WALL_NUDGE, &diag);
    defer wall.deinit();
    var last_shape = try boxFrom(GD_LAST[0], GD_LAST[1], tol, &diag);
    defer last_shape.deinit();
    // The chain's first steps moved whole (made of the moved solids, numbered as the move
    // has them)
    var joins: [moves.len]Body = undefined;
    var built: usize = 0;
    defer for (joins[0..built]) |*body| body.deinit();
    for (moves) |move| {
        var moved_hull = try transform.transform(talloc.allocator(), &hull_body, &move, .{}, &diag);
        defer moved_hull.deinit();
        var moved_box = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
        defer moved_box.deinit();
        var moved_wall = try transform.transform(talloc.allocator(), &wall, &move, .{}, &diag);
        defer moved_wall.deinit();
        var first = try solid_boolean.tests.sound(&moved_hull, &moved_box, .@"union");
        defer first.deinit();
        joins[built] = try solid_boolean.tests.sound(&first, &moved_wall, .@"union");
        built += 1;
    }
    for (GD_LAST_SHIFTS) |shift| {
        var last = try placedAbout(&last_shape, vec.Z3, 0, vec.ZERO3, vec.add(GD_LAST_NUDGE, .{ 0, shift, 0 }), &diag);
        defer last.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var b = try transform.transform(talloc.allocator(), &last, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the last box shifted {e} in y, move {d}\n", .{ shift, m });
            outcomes[m] = try expectStepEitherWay(&joins[m], &b, &diag);
        }
        try expectMovedAlike(&outcomes);
    }
}

test "Fuzz solids: a point at a face's boundary to rounding that decides nothing about the two faces is not refused, a box's edge the tolerance from a joined edge, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ge on 59ce02d1 (run 46289): box ∪ box ∪ box. The
    // union's side at x = 4 and its bottom are each the first box's and the third's, 1e-5
    // apart, and its bottom edge from the first box's corner to the second box's side is one
    // edge, on the first box's line (2e-5 less 1e-5 under the bottom's plane) or the
    // third's (1e-5 inside the side's), the two as near the faces, so the least record,
    // the first operand's, was kept (`simplify.hold`, audit A site 32). On the first box's
    // line the second box's bottom edge crossed the side's plane the tolerance from it to
    // rounding, outside the side by its loops and on the bottom's boundary, and the overlap
    // rules refused the union (`at_tolerance`); the other way round the joined edge was on
    // the third box's line, 3.2e-5 from the crossing, and the union was made. On both
    // faces' boundaries the crossing is where they touch, off the side it is no piece:
    // either way the pair shows nothing, and the rules refuse such a point only where the
    // two readings differ (`planar_faces.Band`). The second box lifted by each of
    // `GE_SECOND_LIFTS` and the third shifted by each of `GE_THIRD_SHIFTS` (its line then
    // nearer the faces either way round, the union refused alike), the chain moved whole by each of the moves (the first step made
    // of the moved solids), the last step's operations either way round through the
    // solids oracles; mirrored as not, turned as not or refused
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try boxFrom(GE_FIRST[0], GE_FIRST[1], tol, &diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.X3, std.math.pi / 2.0, vec.ZERO3, GE_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(GE_SECOND[0], GE_SECOND[1], tol, &diag);
    defer second_shape.deinit();
    var third_shape = try boxFrom(GE_THIRD[0], GE_THIRD[1], tol, &diag);
    defer third_shape.deinit();
    for (GE_THIRD_SHIFTS) |shift| for (GE_SECOND_LIFTS) |lift| {
        var third = try placedAbout(&third_shape, vec.Z3, 0, GE_THIRD_MOVE, vec.add(GE_THIRD_NUDGE, .{ shift, 0, 0 }), &diag);
        defer third.deinit();
        var second = try placedAbout(&second_shape, vec.Z3, 0, vec.ZERO3, vec.add(GE_SECOND_NUDGE, .{ 0, 0, lift }), &diag);
        defer second.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var moved_first = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
            defer moved_first.deinit();
            var moved_second = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer moved_second.deinit();
            var joined = try solid_boolean.tests.sound(&moved_first, &moved_second, .@"union");
            defer joined.deinit();
            var c = try transform.transform(talloc.allocator(), &third, &move, .{}, &diag);
            defer c.deinit();
            errdefer std.debug.print("the third box shifted {e} in x, the second lifted {e}, move {d}\n", .{ shift, lift, m });
            outcomes[m] = try expectStepEitherWay(&joined, &c, &diag);
        }
        try expectMovedAlike(&outcomes);
    };
}

test "Fuzz solids: a coplanar group's plane that takes a face the tolerance from a feature to within rounding is refused where it would be chosen, a plate's corner edge over a hull's side, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find gh on 59ce02d1 (run 89448): plate ∪ plate, then with a hull.
    // The first plate's side (x = 1.9999) and the hull's (x = 1.9998) are one coplanar
    // group; the first plate's plane moves it least (its side is the most of it), but it
    // takes the hull's side the tolerance less 2.4e-16 from the second plate's side
    // (x = 2.0001, exactly the tolerance in decimals) where that plate's corner edge crosses
    // the edge of the hull's side. Whether the plane presses the hull's side there
    // (`Provenance.keepsApart`) read the crossing's foot again (`in_face.classify`, no
    // tolerance) on the boundary it was built on: outside in place, the plate's plane
    // taken and the difference refused by the overlap rules (the hull's wall in the
    // second plate at its side's plane to rounding); on the boundary mirrored, the hull's
    // plane taken and the difference made. The crossing is on the boundary by
    // construction, and a press to rounding is refused where it changes the plane chosen
    // (D27, as a plane holding the group to rounding): refused alike. The second plate
    // shifted by each of `GH_SECOND_SHIFTS` in x (within the band, then pressing clearly,
    // the hull's plane, and clear, the first plate's), the chain moved whole by each of the
    // moves (the first step made of the moved solids), the last step's union and
    // intersection decided alike either way round, every operation through the solids
    // oracles; and the chain as drawn through the mirrored replay
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const plate_tol = tolerance.Tolerance.fromZone(PLATE_ZONE);
    var first_shape = try boxFrom(GH_FIRST[0], GH_FIRST[1], plate_tol, &diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.Z3, 0, GH_FIRST_MOVE, GH_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(GH_SECOND[0], GH_SECOND[1], plate_tol, &diag);
    defer second_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GH_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try placedAbout(&hull_shape, vec.Z3, 0, vec.ZERO3, GH_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    // The chain as drawn, each operation of the last step mirrored as the oracle replays it
    {
        var second = try placedAbout(&second_shape, vec.Z3, std.math.pi / 2.0, vec.ZERO3, GH_SECOND_NUDGE, &diag);
        defer second.deinit();
        var joined = try solid_boolean.tests.sound(&first, &second, .@"union");
        defer joined.deinit();
        const steps = [_]oracle.Step{.{ .other = second, .op = .@"union" }};
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the chain as drawn, the {t}\n", .{op});
            if (solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &hull_body, op, .{}, &diag, null)) |made| {
                var result = made;
                defer result.deinit();
                const all = steps ++ [_]oracle.Step{.{ .other = hull_body, .op = op }};
                try oracle.expectMirrored(&first, &all, &result, SOLID_REACH, &diag);
            } else |err| {
                try oracle.clean(err);
                try oracle.expectMirroredRefused(&first, &steps, &hull_body, op, &diag);
            }
        }
    }
    for (GH_SECOND_SHIFTS) |shift| {
        var second = try placedAbout(&second_shape, vec.Z3, std.math.pi / 2.0, vec.ZERO3, vec.add(GH_SECOND_NUDGE, .{ shift, 0, 0 }), &diag);
        defer second.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var moved_first = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
            defer moved_first.deinit();
            var moved_second = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
            defer moved_second.deinit();
            var joined = try solid_boolean.tests.sound(&moved_first, &moved_second, .@"union");
            defer joined.deinit();
            var c = try transform.transform(talloc.allocator(), &hull_body, &move, .{}, &diag);
            defer c.deinit();
            errdefer std.debug.print("the second plate shifted {e} in x, move {d}\n", .{ shift, m });
            outcomes[m] = try expectStepEitherWay(&joined, &c, &diag);
        }
        try expectMovedAlike(&outcomes);
    }
}

test "Fuzz solids: a fragment with no reading of its own takes its side from fragments across a piece the other touches only at its ends, a sliver of a plate's side between a hull's edges, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gi on 8536a304 (run 44755): a plate 3 tolerances thick
    // with a hull whose corner lies 1.5e-5 behind the plate's side (on it by the paves), two
    // of the hull's edges from it running to the side's top edge across the side's plane
    // (24° and 27°: on the side by reach alone, `classify.wedgeSide` reads no region). The
    // fragment of the side between them had every sample and corner within the zone of the
    // hull and no seam that decides; its third piece, of the side's top edge, runs inside
    // the hull from one of the hull's edges to the other, touching the hull only at its
    // ends. Contagion joined fragments only across a piece neither end of which lay on the
    // other, and a fragment with no reading failed the boolean (`unclassified`,
    // IntersectionFailed, every operation either way round). Joined across a piece whose
    // ends share no face of the other (the paves' incidences), and a fragment with no
    // reading takes its component's class: made or refused cleanly alike. The hull shifted
    // by each of `GI_HULL_SHIFTS` in x and lifted by each of `GI_HULL_LIFTS`, both moved by
    // each of the moves, every operation either way round through the solids oracles;
    // mirrored as not, turned as not or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try giPlate(&diag);
    defer plate.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GI_HULL, &diag);
    defer hull_shape.deinit();
    for (GI_HULL_SHIFTS) |shift| for (GI_HULL_LIFTS) |lift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted {e} in x and lifted {e}, move {d}\n", .{ shift, lift, m });
            outcomes[m] = try giStep(&plate, &hull_shape, shift, lift, &move, &diag);
        }
        errdefer std.debug.print("the hull shifted {e} in x and lifted {e}\n", .{ shift, lift });
        try expectMovedAlike(&outcomes);
    };
}

/// Find gi's plate (`GI_PLATE_AT` …), placed as drawn.
fn giPlate(diag: *Diagnostics) !Body {
    const gap: GapShape = .{ .kind = .plate, .at = GI_PLATE_AT, .lo = GI_PLATE_LO, .hi = GI_PLATE_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GI_PLATE_XSECTS).? };
    var shape = try gap.build(tol, diag);
    defer shape.deinit();
    return euPlaced(&shape, 0, null, vec.ZERO3, GI_PLATE_NUDGE, diag);
}

/// Find gi's step: `plate` with the hull `hull_shape` nudged `GI_HULL_NUDGE`, `shift` more
/// in x and `lift` more in z, both moved by `move`, every operation either way round through
/// the solids oracles (`expectStepEitherWay`).
fn giStep(plate: *const Body, hull_shape: *const Body, shift: f64, lift: f64, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var hull_body = try euPlaced(hull_shape, 0, null, vec.ZERO3, vec.add(GI_HULL_NUDGE, .{ shift, 0, lift }), diag);
    defer hull_body.deinit();
    var a = try transform.transform(talloc.allocator(), plate, move, .{}, diag);
    defer a.deinit();
    var b = try transform.transform(talloc.allocator(), &hull_body, move, .{}, diag);
    defer b.deinit();
    return expectStepEitherWay(&a, &b, diag);
}

test "Fuzz solids: a section that is a run of several of one face's blocks is imprinted on the other face by those blocks, a box's edge along a hull's face beside the hull's edge along the box's side, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gj on 8536a304 (run 105065): a box (turned 1e-6 about
    // x) ∩ a hull whose face, at 45° to the box's side, passes 1.06e-5 from the box's
    // vertical edge, and whose vertical edge lies 1e-5 off the side, 2.5e-5 beside the box's
    // edge: each edge lies in the other's face. The chord across the box's side from the
    // bottom of the hull's edge to the top of the box's was a run of the side's boundary
    // (its bottom and vertical edges, within reach of the chord), so the side kept the
    // strip between the two edges whole; the hull's face was cut along the run's blocks and
    // along the chord as well, so the strip had no twin over the same pieces, no seam that
    // decides and no sample clear of the hull (`unclassified`, IntersectionFailed, every
    // operation either way round). A run of several blocks is imprinted on the other face
    // by its blocks alone: made or refused cleanly alike. The hull shifted by each of
    // `GJ_HULL_SHIFTS` in x, slid by each of `GJ_HULL_SLIDES` in y and lifted by each of
    // `GJ_HULL_LIFTS`, both moved by each of the moves, every operation either way round
    // through the solids oracles; mirrored as not, turned as not or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(GJ_BOX[0], GJ_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.X3, GJ_BOX_TURN, vec.ZERO3, GJ_BOX_NUDGE, &diag);
    defer box.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GJ_HULL, &diag);
    defer hull_shape.deinit();
    for (GJ_HULL_SHIFTS) |shift| for (GJ_HULL_SLIDES) |slide| for (GJ_HULL_LIFTS) |lift| {
        const by: vec.Vec3 = .{ shift, slide, lift };
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull moved {any} more, move {d}\n", .{ by, m });
            outcomes[m] = try gjStep(&box, &hull_shape, by, &move, &diag);
        }
        errdefer std.debug.print("the hull moved {any} more\n", .{by});
        try expectMovedAlike(&outcomes);
    };
}

/// Find gj's step: `box` with the hull `hull_shape` nudged `GJ_HULL_NUDGE` and `by` more,
/// both moved by `move`, every operation either way round through the solids oracles
/// (`expectStepEitherWay`).
fn gjStep(box: *const Body, hull_shape: *const Body, by: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var hull_body = try placedAbout(hull_shape, vec.Z3, 0, vec.ZERO3, vec.add(GJ_HULL_NUDGE, by), diag);
    defer hull_body.deinit();
    var a = try transform.transform(talloc.allocator(), box, move, .{}, diag);
    defer a.deinit();
    var b = try transform.transform(talloc.allocator(), &hull_body, move, .{}, diag);
    defer b.deinit();
    return expectStepEitherWay(&a, &b, diag);
}

test "Fuzz solids: a run two source lines hold as near the faces to rounding is joined on the line through its ends, a box's edge along a union's edge symmetric about their faces, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gk on 18a39230 (run 109675): hull ∪ wall ∪ box ∪ hull.
    // The box's bottom front edge runs along the edge where the wall's front meets the
    // first hull's top, 1.4e-5 from it: the box's line on its bottom and 1e-5 off the
    // front, the union's on the front and 1e-5 off the bottom, as near the two faces to
    // rounding. Simplify joined the run on the least record, the union's line in place and
    // the box's mirrored (a mirror reverses the loops the records are numbered along); the
    // last hull's crossing 2e-5 beside the edge lay within reach of the front's boundary
    // by the union's line and not by the box's, and the last union was refused
    // `below_feature_size` in place and made mirrored. The tie joins the run on the line
    // through its ends (`simplify.hold`). The box shifted by each of `GK_BOX_SHIFTS` in y,
    // its union with the first two either way round, the whole chain moved by each of the
    // moves, the last step either way round through the solids oracles; the chain in
    // place mirrored as made or refused; mirrored as not, turned as not or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try solid_hull.hull(talloc.allocator(), tol, &GK_FIRST, &diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.Z3, 0, GK_FIRST_MOVE, GK_FIRST_NUDGE, &diag);
    defer first.deinit();
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GK_WALL_XSECTS).?;
    const wall_gap: GapShape = .{ .kind = .wall, .at = GK_WALL_AT, .lo = GK_WALL_LO, .hi = GK_WALL_HI, .xsects = xsects };
    var wall_shape = try wall_gap.build(tol, &diag);
    defer wall_shape.deinit();
    var wall = try placedAbout(&wall_shape, vec.Z3, 0, vec.ZERO3, GK_WALL_NUDGE, &diag);
    defer wall.deinit();
    var box_shape = try boxFrom(GK_BOX[0], GK_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GK_HULL, &diag);
    defer hull_shape.deinit();
    var last = try placedAbout(&hull_shape, vec.normalized(GK_HULL_AXIS).?, GK_HULL_TURN, vec.ZERO3, GK_HULL_NUDGE, &diag);
    defer last.deinit();
    for (GK_BOX_SHIFTS) |shift| {
        var box = try placedAbout(&box_shape, vec.Z3, 0, GK_BOX_MOVE, vec.add(GK_BOX_NUDGE, .{ 0, shift, 0 }), &diag);
        defer box.deinit();
        for ([_]bool{ false, true }) |swapped| {
            var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (MOVES, 0..) |move, m| {
                errdefer std.debug.print("the box shifted {e} in y, its union swapped {}, move {d}\n", .{ shift, swapped, m });
                outcomes[m] = try gkStep(&first, &wall, &box, &last, swapped, &move, &diag);
            }
            errdefer std.debug.print("the box shifted {e} in y, its union swapped {}\n", .{ shift, swapped });
            try expectMovedAlike(&outcomes);
        }
        // The chain as drawn, mirrored as made or refused
        errdefer std.debug.print("the box shifted {e} in y, the chain mirrored\n", .{shift});
        const steps = [_]oracle.Step{ .{ .other = wall, .op = .@"union" }, .{ .other = box, .op = .@"union" }, .{ .other = last, .op = .@"union" } };
        var joined = try solid_boolean.tests.sound(&first, &wall, .@"union");
        defer joined.deinit();
        var walled = try solid_boolean.tests.sound(&joined, &box, .@"union");
        defer walled.deinit();
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &walled, &last, .@"union", .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        if (made) |*result| {
            try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        } else try oracle.expectMirroredRefused(&first, steps[0..2], &last, .@"union", &diag);
    }
}

test "Fuzz solids: a run whose nearest source line holds it only to rounding takes no other line in its place, a box's edge past a hull's edge cut by a wall, the chain moved whole far and turned, mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hl on 7221c762 (run 201093): box ∪ hull − wall ∪ box. After
    // the difference a run of the result's edges along y = 3.99999 is held by two source
    // lines, one flat at y = 3.99999, its far end 1e-5 off the faces, and one sloping 1e-5
    // in y over the run. The flat one, known over a short span, held the run in place and
    // was at the tolerance to rounding moved whole 3.7e5 out (its band there 3e-4), so the
    // run took the flat line in place and the sloping one far out; the last box's corner
    // edge met the run's edge 1.5e-5 from the flat line and passed 2.07e-5 from the sloping
    // one, one vertex in place and two far out. A record at the tolerance as near the
    // faces as the nearest that holds leaves the run at the tolerance (`simplify.hold`).
    // The chain moved whole by hl's move, its shift scaled and its turn left out, and by
    // the families' moves: each made with the chain's counts or refused clean; mirrored as
    // made
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try boxFrom(.{ 3, 2, 2 }, .{ 4, 4, 3 }, tol, &diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.Z3, 0, vec.ZERO3, .{ -1.9999999943156583e-5, -1e-5, 0 }, &diag);
    defer first.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HL_HULL, &diag);
    defer hull_shape.deinit();
    var hl_hull = try placedAbout(&hull_shape, vec.normalized(.{ 1, 2, 3 }).?, HL_HULL_TURN, .{ 0, 1, 0 }, .{ -2e-3, 0, 5e-6 }, &diag);
    defer hl_hull.deinit();
    const wall_gap: GapShape = .{ .kind = .wall, .at = .{ 3, 1, 2 }, .lo = .{ 0, 2, 0 }, .hi = .{ 2, 4, 4 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 2.5).? };
    var wall_shape = try wall_gap.build(tol, &diag);
    defer wall_shape.deinit();
    var wall = try placedAbout(&wall_shape, vec.Z3, 0, vec.ZERO3, .{ 0, -2.000000005684342e-5, 2e-3 }, &diag);
    defer wall.deinit();
    var last_shape = try boxFrom(.{ 0, 0, 0 }, .{ 2, 4, 4 }, tol, &diag);
    defer last_shape.deinit();
    var last = try placedAbout(&last_shape, vec.Z3, 1e-6, vec.ZERO3, .{ 0, 5e-6, -5e-6 }, &diag);
    defer last.deinit();
    const steps = [_]oracle.Step{ .{ .other = hl_hull, .op = .@"union" }, .{ .other = wall, .op = .difference }, .{ .other = last, .op = .@"union" } };
    var joined = try solid_boolean.tests.sound(&first, &hl_hull, .@"union");
    defer joined.deinit();
    var cut = try solid_boolean.tests.sound(&joined, &wall, .difference);
    defer cut.deinit();
    var result = try solid_boolean.tests.sound(&cut, &last, .@"union");
    defer result.deinit();
    for (HL_SHIFT_SCALES) |scale| for ([_]f64{ 0, HL_TURN }) |turn| {
        const shift = vec.scale(HL_SHIFT, scale);
        const move = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, turn));
        errdefer std.debug.print("moved whole: shift {any}, turned {e}\n", .{ shift, turn });
        try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(shift) + SOLID_REACH, &diag);
    };
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    }
    try oracle.expectMirrored(&first, &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a section under the tip of a notch narrower than the minimum feature size is made, not left open and empty, at heights through the notch, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hm on 871cf560 (run 234802): box ∪ tetrahedron ∪ hull. The
    // box's front has a notch whose two sides meet 3.6e-4 above the section's height,
    // filled by two of the hull's faces meeting along an edge up to the notch's tip; the
    // plane crossed the sides and that edge at three points, the edge's within the zone of
    // each side's and the sides' 1.6e-5 apart. Each face's pieces drop marks within the
    // zone of each other: the hull's two faces kept none, the front kept both sides', the
    // overlay welded neither, and the section came out empty with the solid inside. No face
    // drops a piece since find lk (`Section.chain`).
    // At heights stepping through the notch under its tip, the solid moved by each of the
    // families' moves: each section made and holding what the solid holds, or refused clean
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(.{ 2, 0, 0 }, .{ 3, 2, 2 }, tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.Z3, 0, vec.ZERO3, .{ 5e-6, 1e-5, -5e-6 }, &diag);
    defer box.deinit();
    const tetra_gap: GapShape = .{ .kind = .tetrahedron, .at = .{ 4, 1, 4 }, .lo = .{ 2, 2, 1 }, .hi = .{ 4, 3, 4 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 2.5).? };
    var tetra_shape = try tetra_gap.build(tol, &diag);
    defer tetra_shape.deinit();
    var tetra = try placedAbout(&tetra_shape, vec.Z3, 0, vec.ZERO3, .{ -2.0000000071054275e-5, 2e-5, 1e-5 }, &diag);
    defer tetra.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HM_HULL, &diag);
    defer hull_shape.deinit();
    var hm_hull = try placedAbout(&hull_shape, vec.Z3, HM_HULL_TURN, vec.ZERO3, .{ -1e-5, -5e-6, -2e-5 }, &diag);
    defer hm_hull.deinit();
    var joined = try solid_boolean.tests.sound(&box, &tetra, .@"union");
    defer joined.deinit();
    var result = try solid_boolean.tests.sound(&joined, &hm_hull, .@"union");
    defer result.deinit();
    // In place at hm's height: made, the notch filled across, its three crossings ends of
    // pieces that meet (refused `below_feature_size` while the outline was left open)
    {
        var cut = try section.slice(talloc.allocator(), &result, HM_HEIGHT, .{}, &diag);
        defer cut.deinit();
        try testing.expectEqual(@as(usize, 1), cut.counts().faces);
        var index = try solid_query.FaceIndex.build(talloc.allocator(), &result, &diag);
        defer index.deinit(talloc.allocator());
        try oracle.expectSliceHolds(&result, &index, &cut, HM_HEIGHT, &diag);
    }
    for (MOVES, 0..) |move, m| {
        var moved = try transform.transform(talloc.allocator(), &result, &move, .{}, &diag);
        defer moved.deinit();
        var index = try solid_query.FaceIndex.build(talloc.allocator(), &moved, &diag);
        defer index.deinit(talloc.allocator());
        for (HM_BELOW_TIP) |below| {
            const z = HM_TIP - below + move.translation[2];
            errdefer std.debug.print("the families' move {d}, {e} under the notch's tip\n", .{ m, below });
            var cut = section.slice(talloc.allocator(), &moved, z, .{}, &diag) catch |err| {
                try oracle.clean(err);
                continue;
            };
            defer cut.deinit();
            try oracle.expectSliceHolds(&moved, &index, &cut, z, &diag);
        }
    }
}

test "Fuzz solids: an edge on the line of a face's side, past its end or along it, meets the side where they overlap, not where their turns put a crossing, made or refused alike mirrored and moved" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hn on a6c2690d (run 159730): box ∪ hull ∩ box ∪ wall. A top
    // edge of the intersection lies on the line of a side of the first box's top, both of
    // slope 2 in plan (the second box turned 45° and stretched 2 in y), starting 6.6e-5
    // past the side's end. Choosing the plane of the tops' coplanar group asks where the
    // edge crosses each face's boundary; the turns of two segments on one line divide a
    // rounding by a rounding: in place the edge crossed the side exactly at its end (t 0,
    // u 1), a point on the face by construction whose foot lay outside it, which the
    // plane pressed to rounding, and the union was refused; mirrored it missed the side,
    // and the union was made. Segments on one line meet where they overlap
    // (`pipeline.crossingAlong`). The second box slid along its edge by each of
    // `HN_SLIDES`, past the side's end, at it and along it: the chain made or refused, the
    // same mirrored, and moved by the families' moves made alike or refused clean
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try boxFrom(.{ 2, 2, 0 }, .{ 3, 4, 3 }, tol, &diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.Z3, 0, vec.ZERO3, .{ -5e-6, -5e-6, -5e-6 }, &diag);
    defer first.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HN_HULL, &diag);
    defer hull_shape.deinit();
    var hn_hull = try placedScaled(&hull_shape, vec.Z3, 0, .{ 2, 1, 1 }, vec.ZERO3, .{ -5e-6, 1e-5, -2e-3 }, &diag);
    defer hn_hull.deinit();
    var box_shape = try boxFrom(.{ 2, 1, 0 }, .{ 4, 4, 3 }, tol, &diag);
    defer box_shape.deinit();
    const wall_gap: GapShape = .{ .kind = .wall, .at = .{ 2, 0, 4 }, .lo = .{ 1, 2, 2 }, .hi = .{ 3, 3, 4 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 3).? };
    var wall_shape = try wall_gap.build(tol, &diag);
    defer wall_shape.deinit();
    var wall = try placedAbout(&wall_shape, vec.Z3, 1e-9, .{ 1, -1, 1 }, vec.ZERO3, &diag);
    defer wall.deinit();
    const along = vec.normalized(.{ 1, 2, 0 }).?;
    for (HN_SLIDES) |slide| {
        var box = try placedScaled(&box_shape, vec.Z3, std.math.pi / 4.0, .{ 1, 2, 1 }, .{ -0.5, -1, 0 }, vec.add(.{ 0, 0, 2e-5 }, vec.scale(along, slide)), &diag);
        defer box.deinit();
        errdefer std.debug.print("the second box slid {e} along its edge\n", .{slide});
        const steps = [_]oracle.Step{ .{ .other = hn_hull, .op = .@"union" }, .{ .other = box, .op = .intersection }, .{ .other = wall, .op = .@"union" } };
        var joined = (try madeOrNull(&first, &hn_hull, .@"union", &diag)) orelse continue;
        defer joined.deinit();
        var common = (try madeOrNull(&joined, &box, .intersection, &diag)) orelse continue;
        defer common.deinit();
        var made = (try madeOrNull(&common, &wall, .@"union", &diag)) orelse {
            try oracle.expectMirroredRefused(&first, steps[0..2], &wall, .@"union", &diag);
            continue;
        };
        defer made.deinit();
        try oracle.expectMirrored(&first, &steps, &made, SOLID_REACH, &diag);
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
            try oracle.expectMovedWhole(&first, &steps, &made, &move, vec.length(move.translation) + SOLID_REACH, &diag);
        }
    }
}

/// `a` `op` `b` through the pipeline, sound, or null where it is refused clean.
fn madeOrNull(a: *const Body, b: *const Body, op: solid_boolean.pipeline.Op, diag: *Diagnostics) !?Body {
    var made = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, op, .{}, diag, null) catch |err| {
        try oracle.clean(err);
        return null;
    };
    errdefer made.deinit();
    try oracle.expectSolid(&made, diag);
    return made;
}

/// `shape` placed as the solids fuzzer places a solid with a scale (`generatedBody`):
/// turned `turn` about `axis` through the grid's middle, scaled by `by` about the origin,
/// moved by `move`, then nudged by `nudge`.
fn placedScaled(shape: *const Body, axis: vec.Vec3, turn: f64, by: vec.Vec3, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.translate(vec.ZERO3);
    if (turn != 0) place = Affine.rotateAbout(middle, axis, turn).compose(&place);
    place = Affine.scaleBy(by).compose(&place);
    place = Affine.translate(move).compose(&place);
    place = Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), shape, &place, .{}, diag);
}

test "Fuzz solids: two faces in one plane cover a region together alike whichever face's plane and order the overlay reads them in, two plates at two zones the tolerance apart to rounding, either way round and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find hr on 019b9ad3 (run 173177): plate ∪ plate at zones
    // 1e-4 and 1e-5, the first's bottom 1e-4 over the second's top, one plane within the
    // tolerance, their sides the tolerance apart to rounding. The overlap rules read the
    // two faces in the first face's plane, the first first, and two of their curves the
    // zone apart to rounding refused the union forward and passed it the other way round
    // (and find hi). Read in every plane that holds both and in either order, every reading
    // the same (`overlap.coplanarOverlap`). The first plate's y nudged by each of
    // `HR_NUDGES` about the tolerance: the union made or refused alike either way round,
    // in place and mirrored in x, y and z (`test_moves.MIRRORS`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const coarse = tolerance.Tolerance.fromZone(1e-4);
    var first_shape = try boxFrom(.{ -48, -48, 1 }, .{ 102, 2, 2 }, coarse, &diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(.{ 52, 2, 0 }, .{ 102, 52, 1 }, tol, &diag);
    defer second_shape.deinit();
    var second = try placedAbout(&second_shape, vec.Z3, 0, vec.ZERO3, .{ -1e-4, 0, 1e-4 }, &diag);
    defer second.deinit();
    for (HR_NUDGES) |nudge| for (test_moves.MIRRORS, 0..) |mirror, mi| {
        const mirrored = mi != 0;
        var first = try placedAbout(&first_shape, vec.Z3, 0, .{ 1, 0, 0 }, .{ 0, nudge, 1.9999999853628197e-4 }, &diag);
        defer first.deinit();
        var a = if (mirrored) try transform.transform(talloc.allocator(), &first, &mirror, .{}, &diag) else try first.clone(talloc.allocator());
        defer a.deinit();
        var b = if (mirrored) try transform.transform(talloc.allocator(), &second, &mirror, .{}, &diag) else try second.clone(talloc.allocator());
        defer b.deinit();
        errdefer std.debug.print("the first plate nudged {e} in y, mirror {d}\n", .{ nudge, mi });
        var forward = try madeOrNull(&a, &b, .@"union", &diag);
        defer if (forward) |*body| body.deinit();
        var backward = try madeOrNull(&b, &a, .@"union", &diag);
        defer if (backward) |*body| body.deinit();
        try testing.expectEqual(forward == null, backward == null);
        if (forward) |*made| try testing.expectEqual(made.counts(), backward.?.counts());
    };
}

test "Fuzz solids: two crossings within the tolerance and both their gaps are one vertex, a box less a gapped plate turned a half, nudged, mirrored, every operation" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find ht on 6b2acd45 (run 48754): box − plate, the plate 2.1
    // tolerances thick turned a half about (1, 2, 3). Two edge–face crossings 2.71e-5 apart,
    // each with a gap of 9.4e-6, at a tolerance of 2e-5: the paves joined a crossing to a
    // merged vertex by the tolerance alone (`find`), so they stayed two, and the difference
    // kept an edge of 1.96e-5 between them on a triangle no collapse could take, a result
    // the checker refused (`NotValid`). They are one by the tolerance and both gaps
    // (`decide.merged`), as an operand's vertex joins (`pave.joinedVertex`; the audit's A1).
    // The plate nudged by each of `HT_NUDGES` in x, the two mirrored in x, y and z or not:
    // union, intersection and difference each made sound or refused by design, never
    // invalid, and mirrored as not (a mirror rounds nothing; the audit of 2026-12-06, H8)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(.{ 0, 3, 2 }, .{ 2, 4, 3 }, tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.normalized(.{ 0, 1, 0 }).?, std.math.pi, vec.ZERO3, .{ -1e-5, 2e-5, 2.000000005684342e-5 }, &diag);
    defer box.deinit();
    const plate_gap: GapShape = .{ .kind = .plate, .at = .{ 0, 2, 3 }, .lo = .{ 1, 0, 0 }, .hi = .{ 2, 4, 3 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 2.1).? };
    var plate_shape = try plate_gap.build(tol, &diag);
    defer plate_shape.deinit();
    const ops = [_]solid_boolean.pipeline.Op{ .@"union", .intersection, .difference };
    for (HT_NUDGES) |dx| {
        var plate = try placedAbout(&plate_shape, vec.normalized(.{ 1, 2, 3 }).?, std.math.pi, vec.ZERO3, .{ -1.9999999943156498e-5 + dx, 2.0000000056843505e-5, 2.0000000056843505e-5 }, &diag);
        defer plate.deinit();
        var unmirrored: [ops.len]BooleanOutcome = undefined;
        for ([_]?vec.Vec3{ null, vec.X3, vec.Y3, vec.Z3 }) |mirror| {
            var a = if (mirror) |n| try transform.transform(talloc.allocator(), &box, &Affine.mirror(n), .{}, &diag) else try box.clone(talloc.allocator());
            defer a.deinit();
            var b = if (mirror) |n| try transform.transform(talloc.allocator(), &plate, &Affine.mirror(n), .{}, &diag) else try plate.clone(talloc.allocator());
            defer b.deinit();
            for (ops, &unmirrored) |op, *plain| {
                errdefer std.debug.print("the plate nudged {e} in x, mirrored {any}, {t}: unmirrored {any}\n", .{ dx, mirror, op, plain.* });
                const got = try soundOutcome(&a, &b, op);
                if (mirror == null) plain.* = got else try testing.expectEqualDeep(plain.*, got);
            }
        }
    }
}

test "Fuzz solids: faces across an edge where solids touch pair the most parallel first, a plate turned the angular tolerance off two faces of one plane, turned about it, mirrored, either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hu on 6b2acd45 (run 69219): plate ∩ hull ∪ box, the plate
    // turned 0.0141422534765 rad about z, its side 1 − cos at the angular tolerance (to
    // 1.4e-14) off two faces of one plane. At an edge of the union all four uses held it
    // across their planes; taken in the order they came, the plate's face found both faces
    // of the plane parallel within the angle, two partners, and the union was refused
    // `NotValid`. Paired the most parallel first (`pipeline`, `Couple`). The plate turned by
    // each of `HU_TURNS`, in place and mirrored in x, y and z (`test_moves.MIRRORS`): the
    // union made sound or refused by design, alike either way round
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const plate_gap: GapShape = .{ .kind = .plate, .at = .{ 3, 4, 3 }, .lo = .{ 0, 2, 3 }, .hi = .{ 3, 4, 4 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 3).? };
    var plate_shape = try plate_gap.build(tol, &diag);
    defer plate_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HU_HULL, &diag);
    defer hull_shape.deinit();
    var hu_hull = try placedAbout(&hull_shape, vec.Z3, 0, vec.ZERO3, .{ 1e-5, 1.9999999943156583e-5, 5e-6 }, &diag);
    defer hu_hull.deinit();
    var box_shape = try boxFrom(.{ 2, 1, 2 }, .{ 3, 2, 4 }, tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.Z3, 0, vec.ZERO3, .{ 1.9999999943156583e-5, -1e-5, -1.9999999943156583e-5 }, &diag);
    defer box.deinit();
    for (HU_TURNS) |turn| for (test_moves.MIRRORS, 0..) |mirror, mi| {
        const mirrored = mi != 0;
        var plate_placed = try placedAbout(&plate_shape, vec.Z3, turn, .{ 0, 0, -1 }, .{ 2e-3, 5e-6, 0 }, &diag);
        defer plate_placed.deinit();
        var plate = if (mirrored) try transform.transform(talloc.allocator(), &plate_placed, &mirror, .{}, &diag) else try plate_placed.clone(talloc.allocator());
        defer plate.deinit();
        var h = if (mirrored) try transform.transform(talloc.allocator(), &hu_hull, &mirror, .{}, &diag) else try hu_hull.clone(talloc.allocator());
        defer h.deinit();
        var b = if (mirrored) try transform.transform(talloc.allocator(), &box, &mirror, .{}, &diag) else try box.clone(talloc.allocator());
        defer b.deinit();
        errdefer std.debug.print("the plate turned {d}, mirror {d}\n", .{ turn, mi });
        var common = (try madeOrNull(&plate, &h, .intersection, &diag)) orelse continue;
        defer common.deinit();
        var forward = try madeOrNull(&common, &b, .@"union", &diag);
        defer if (forward) |*body| body.deinit();
        var backward = try madeOrNull(&b, &common, .@"union", &diag);
        defer if (backward) |*body| body.deinit();
        try testing.expectEqual(forward == null, backward == null);
    };
}

test "Fuzz solids: a section's piece across a side whose bottom edge dips between corners on the plane is in the face by its marks' middle or the trace's, a thin plate less a hull, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find hv on 6b2acd45 (run 232164): a plate 2.1 tolerances
    // thick less a hull. The difference's right side, 4.2e-5 tall, has a bottom edge that
    // dips 1e-5 between its corners; sliced 8.9e-6 over the corners, they lie on the plane
    // within the zone and are the piece's marks, and the middle between them lay within the
    // zone of the dipping edge, on the boundary: the piece was dropped and the outline left
    // open by 4. In the face by either middle, the marks' or the trace's (`section.piece`).
    // Sliced at the oracle's height and with the corners `HV_UNDER` zones under the plane,
    // the difference moved by each of `MOVES`: made and holding what the solid holds, or
    // refused clean
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const plate_gap: GapShape = .{ .kind = .plate, .at = .{ 1, 2, 0 }, .lo = .{ 0, 0, 0 }, .hi = .{ 4, 4, 3 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 2.1).? };
    var plate_shape = try plate_gap.build(tol, &diag);
    defer plate_shape.deinit();
    var plate = try placedAbout(&plate_shape, vec.Z3, 0, vec.ZERO3, .{ -2e-5, -2e-5, 2e-5 }, &diag);
    defer plate.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HV_HULL, &diag);
    defer hull_shape.deinit();
    var hv_hull = try placedAbout(&hull_shape, vec.Z3, 0, vec.ZERO3, .{ -2e-5, -5e-6, -1e-5 }, &diag);
    defer hv_hull.deinit();
    var less = try solid_boolean.tests.sound(&plate, &hv_hull, .difference);
    defer less.deinit();
    // The side's corners lie 1e-6 under z = 0
    const corners: f64 = -1e-6;
    for (MOVES, 0..) |move, m| {
        var moved = try transform.transform(talloc.allocator(), &less, &move, .{}, &diag);
        defer moved.deinit();
        var index = try solid_query.FaceIndex.build(talloc.allocator(), &moved, &diag);
        defer index.deinit(talloc.allocator());
        var heights: [HV_UNDER.len + 1]f64 = undefined;
        heights[0] = index.box.min[2] + oracle.SLICE_AT * index.box.size()[2];
        for (HV_UNDER, heights[1..]) |under, *z| z.* = move.point(.{ 0, 0, corners + under * tol.zone })[2];
        for (heights) |z| {
            errdefer std.debug.print("move {d}, sliced at {d}\n", .{ m, z });
            var cut = section.slice(talloc.allocator(), &moved, z, .{}, &diag) catch |err| {
                try oracle.clean(err);
                continue;
            };
            defer cut.deinit();
            try oracle.expectSliceHolds(&moved, &index, &cut, z, &diag);
        }
    }
}

test "Fuzz solids: crossings as near to rounding are taken the steeper first, three edges from a corner crossing a box's edge, the chain moved whole, mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hw on 6b2acd45 (run 106847): hull ∪ hull ∪ box ∩ box. Three edges from one
    // corner of the union cross the last box's edge near it, their crossings 1.25e-5 apart
    // along it, the gaps between the edges roundings of zero (0, 5.6e-17, 4.4e-16): taken by
    // their gaps exactly, the first one's crossing was the merged vertex, a move changed
    // which, and the result moved whole had a vertex fewer. As near to rounding the steeper
    // first (`pave.Crossing.steeperAsNear`). The chain moved whole by hw's move and the
    // families' moves, and mirrored: made alike
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try solid_hull.hull(talloc.allocator(), tol, &HW_FIRST, &diag);
    defer first_shape.deinit();
    var first = try placedScaled(&first_shape, vec.Y3, 1e-9, .{ 1, 2, 0.5 }, .{ 0, -0.5, -0.5 }, .{ -2e-3, 0, 0 }, &diag);
    defer first.deinit();
    var second_shape = try solid_hull.hull(talloc.allocator(), tol, &HW_SECOND, &diag);
    defer second_shape.deinit();
    var second = try placedAbout(&second_shape, vec.Z3, 0, vec.ZERO3, .{ -5e-6, 0, 0 }, &diag);
    defer second.deinit();
    var box_shape = try boxFrom(.{ 0, 2, 0 }, .{ 4, 3, 4 }, tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.Z3, 0, vec.ZERO3, .{ -5e-6, 5e-6, -1e-5 }, &diag);
    defer box.deinit();
    var last_shape = try boxFrom(.{ 0, 2, 2 }, .{ 1, 4, 4 }, tol, &diag);
    defer last_shape.deinit();
    var last = try placedAbout(&last_shape, vec.Z3, 0, .{ 0, 0, -1 }, .{ 2e-5, 0, 0 }, &diag);
    defer last.deinit();
    const steps = [_]oracle.Step{ .{ .other = second, .op = .@"union" }, .{ .other = box, .op = .@"union" }, .{ .other = last, .op = .intersection } };
    var joined = try solid_boolean.tests.sound(&first, &second, .@"union");
    defer joined.deinit();
    var boxed = try solid_boolean.tests.sound(&joined, &box, .@"union");
    defer boxed.deinit();
    var result = try solid_boolean.tests.sound(&boxed, &last, .intersection);
    defer result.deinit();
    const hw_move = Affine.translate(.{ 0.5, -1, 2 }).compose(&Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, std.math.pi / 4.0));
    try oracle.expectMovedWhole(&first, &steps, &result, &hw_move, 3 + SOLID_REACH, &diag);
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    }
    try oracle.expectMirrored(&first, &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: two records of a run tie or are one line alike wherever the model lies, box ∪ hull ∪ plate ∪ wall moved whole, mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find hx on 2726b34e (run 49451): box ∪ hull ∪ plate ∪ wall
    // at zones 1e-5 and 1e-4. After the wall, a run of the result's edges held by two
    // records as near its faces: two lines to this placement's rounding in place (a tie, the
    // run on the line through its ends) and one line 3.7e5 out (no tie, the run on one
    // record), a vertex fewer moved whole. Tied and one line to the rounding at the largest
    // coordinate the tolerance takes (`canonical.tieToRounding`, as find fl's planes). The
    // chain moved whole by hx's move, its shift scaled, and the families' moves, and
    // mirrored: made alike
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(.{ 3, 1, 1 }, .{ 4, 3, 4 }, tol, &diag);
    defer box_shape.deinit();
    var first = try placedAbout(&box_shape, vec.Z3, std.math.pi / 4.0, .{ 0, -0.5, 0 }, .{ 2e-5, 0, 1.999999994143252e-5 }, &diag);
    defer first.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HX_HULL, &diag);
    defer hull_shape.deinit();
    var hx_hull = try placedAbout(&hull_shape, vec.Z3, 0, vec.ZERO3, .{ 2e-3, -2.000000005684342e-5, 2e-5 }, &diag);
    defer hx_hull.deinit();
    const coarse = tolerance.Tolerance.fromZone(1e-4);
    var plate_shape = try boxFrom(.{ 2, -98, 1 }, .{ 102, 102, 4 }, coarse, &diag);
    defer plate_shape.deinit();
    var plate = try placedAbout(&plate_shape, vec.Z3, 0, .{ 1, -1, 0 }, .{ 0, 0, 1e-4 }, &diag);
    defer plate.deinit();
    const wall_gap: GapShape = .{ .kind = .wall, .at = .{ 4, 4, 2 }, .lo = .{ 2, 1, 1 }, .hi = .{ 4, 4, 4 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 3).? };
    var wall_shape = try wall_gap.build(coarse, &diag);
    defer wall_shape.deinit();
    var wall = try placedAbout(&wall_shape, vec.Z3, 0, vec.ZERO3, .{ -1e-4, -1e-4, 0 }, &diag);
    defer wall.deinit();
    const steps = [_]oracle.Step{ .{ .other = hx_hull, .op = .@"union" }, .{ .other = plate, .op = .@"union" }, .{ .other = wall, .op = .@"union" } };
    var a = try solid_boolean.tests.sound(&first, &hx_hull, .@"union");
    defer a.deinit();
    var b = try solid_boolean.tests.sound(&a, &plate, .@"union");
    defer b.deinit();
    var result = try solid_boolean.tests.sound(&b, &wall, .@"union");
    defer result.deinit();
    for ([_]f64{ 0.3, 1, 3 }) |scale| {
        const shift = vec.scale(.{ 1e5, -2e5, 3e5 }, scale);
        const move = Affine.translate(shift).compose(&Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, std.math.pi / 2.0));
        errdefer std.debug.print("moved whole: hx's turn, shift {any}\n", .{shift});
        try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(shift) + SOLID_REACH, &diag);
    }
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    }
    try oracle.expectMirrored(&first, &steps, &result, SOLID_REACH, &diag);
}

/// Find hz's solids (`HZ_HULL` …), each moved by `move`: the first box, the hull, the wall
/// and the cutter, the cutter shifted `shift` more in x. The caller frees all four.
fn hzSolids(shift: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var box_shape = try boxFrom(.{ 1, 3, 0 }, .{ 4, 4, 4 }, tol, diag);
    defer box_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HZ_HULL, diag);
    defer hull_shape.deinit();
    var wall_shape = try euWall(.{ 2, 2, 2 }, .{ 2, 2, 1 }, .{ 4, 4, 4 }, 3, diag);
    defer wall_shape.deinit();
    var cutter_shape = try boxFrom(.{ 0, 2, 2 }, .{ 3, 4, 4 }, tol, diag);
    defer cutter_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&box_shape, vec.Z3, 0, .{ 0, 0.5, 0 }, .{ -1.9999999936051155e-5, 0, -1e-5 }, diag);
    count += 1;
    placed[1] = try placedAbout(&hull_shape, vec.Y3, HZ_HULL_TURN, .{ 2e-5, -0.5, 0 }, .{ -1.9999999942958174e-5, 0, -1e-5 }, diag);
    count += 1;
    placed[2] = try placedAbout(&wall_shape, vec.Z3, 0, .{ 0, -0.5, 1 }, .{ 2.0000000071054275e-5, 0, 0 }, diag);
    count += 1;
    placed[3] = try placedScaled(&cutter_shape, vec.Z3, std.math.pi, .{ 2, 1, 1 }, .{ 0, 0.5, 0 }, .{ -2.000000011368684e-5 + shift, 0, 0 }, diag);
    count += 1;
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    return moved;
}

test "Fuzz solids: a piece several edges of one solid hold as near its faces takes the line through its ends, box ∪ hull ∪ wall − box moved whole, mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find hz on 4756264c (run 181423): box ∪ hull ∪ wall −
    // box, all at zone 1e-5. Three edges of the union leave one corner 0.014 rad apart (a
    // hull's edge rising out of the cutter's bottom plane, two lying in it), and the
    // paves put the cutter's corner, 7e-5 out, on all three: the piece from the corner to
    // it was held by all three, their heights over the faces along it greatest at the
    // shared corner and so alike, and the first edge's line was taken, the union's
    // numbering, which the mirror changes. In place the rising line, mirrored a lying one,
    // and the next edge along the cutter's bottom, its line 1.4e-10 rad off that one,
    // joined it mirrored only: the difference a vertex fewer mirrored. Tied, the piece
    // takes the line through its ends (`pipeline.Provenance.sharedLine`). The chain moved
    // whole by hz's move and the families' moves, and mirrored: made alike
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try hzSolids(0, &MOVES[0], &diag);
    defer for (&solids) |*body| body.deinit();
    const steps = [_]oracle.Step{ .{ .other = solids[1], .op = .@"union" }, .{ .other = solids[2], .op = .@"union" }, .{ .other = solids[3], .op = .difference } };
    var a = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer a.deinit();
    var b = try solid_boolean.tests.sound(&a, &solids[2], .@"union");
    defer b.deinit();
    var result = try solid_boolean.tests.sound(&b, &solids[3], .difference);
    defer result.deinit();
    const far = Affine.translate(HZ_FAR).compose(&Affine.rotate(vec.Z3, HZ_FAR_TURN));
    try oracle.expectMovedWhole(&solids[0], &steps, &result, &far, vec.length(HZ_FAR) + SOLID_REACH, &diag);
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&solids[0], &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    }
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a piece several edges of one solid hold as near its faces, the cutter's corner nearer and farther along them, decided alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find hz's family: the cutter shifted by each of `HZ_CUTTER_SHIFTS` in x, its corner
    // nearer the union's corner or farther along its three edges, put on all three or on
    // fewer, the union (box ∪ hull ∪ wall) made from the solids moved by each of the moves
    // (its edges numbered as the moved solids give them, as the mirrored replay takes it),
    // the last step either way round through the solids oracles: turned and mirrored in
    // place as in place, far out mirrored as far out
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HZ_CUTTER_SHIFTS) |shift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            var solids = try hzSolids(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var joined = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
            defer joined.deinit();
            var a = try solid_boolean.tests.sound(&joined, &solids[2], .@"union");
            defer a.deinit();
            errdefer std.debug.print("the cutter shifted {e} more, move {d}\n", .{ shift, m });
            outcomes[m] = try expectStepEitherWay(&a, &solids[3], &diag);
        }
        for (outcomes[1..], 1..) |outcome, m| {
            errdefer std.debug.print("the cutter shifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, outcomes[test_moves.of(m).base] });
            try testing.expectEqualDeep(outcomes[test_moves.of(m).base], outcome);
        }
    }
}

/// Find ia's solids (`IA_HULL` …), each moved by `move`: the wall, the hull, the box and
/// the cutter, the cutter nudged `nudge` in x. The caller frees all four.
fn iaSolids(nudge: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var wall_shape = try euWall(.{ 3, 4, 2 }, .{ 1, 0, 2 }, .{ 4, 3, 4 }, 2.5, diag);
    defer wall_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IA_HULL, diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(.{ 3, 0, 3 }, .{ 4, 4, 4 }, tol, diag);
    defer box_shape.deinit();
    var cutter_shape = try solid_hull.hull(talloc.allocator(), tol, &IA_CUTTER, diag);
    defer cutter_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&wall_shape, vec.Z3, 0, vec.ZERO3, IA_WALL_NUDGE, diag);
    count += 1;
    placed[1] = try placedAbout(&hull_shape, vec.Z3, 0, .{ -0.5, 0, 0 }, .{ 0, 1e-5, -1e-5 }, diag);
    count += 1;
    placed[2] = try placedAbout(&box_shape, vec.Z3, 0, .{ -1, 0, 0 }, .{ 0, 1e-5, -1e-5 }, diag);
    count += 1;
    placed[3] = try placedAbout(&cutter_shape, vec.Y3, std.math.pi / 2.0, vec.ZERO3, .{ nudge, -1.9999999943156583e-5, -5e-6 }, diag);
    count += 1;
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    return moved;
}

/// Find ia's chain of `solids` (`iaSolids`): wall ∪ hull − box − cutter, each step sound
/// (`solid_boolean.tests.sound`), or null where a step is refused cleanly.
fn iaChain(solids: *const [4]Body) !?Body {
    var current = try solids[0].clone(talloc.allocator());
    errdefer current.deinit();
    for (solids[1..], [_]solid_boolean.pipeline.Op{ .@"union", .difference, .difference }) |*other, op| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var next = solid_boolean.pipeline.boolean(talloc.allocator(), &current, other, op, .{}, &diag, null) catch |err| {
            try oracle.clean(err);
            current.deinit();
            return null;
        };
        next.deinit();
        const kept = try solid_boolean.tests.sound(&current, other, op);
        current.deinit();
        current = kept;
    }
    return current;
}

/// `result` moved by `IA_FAR_TURN` about x and each of `MOVE_SHIFTS`, and by each shift
/// alone: made and sound to the overlap rules (`oracle.expectMovedSolid`), or refused
/// cleanly by the move or the rules.
fn expectIaMoved(result: *const Body, diag: *Diagnostics) !void {
    for (MOVE_SHIFTS) |shift| for ([_]f64{ 0, IA_FAR_TURN }) |angle| {
        errdefer std.debug.print("moved: turned {e} about x, shifted ({d}, {d}, {d})\n", .{ angle, shift[0], shift[1], shift[2] });
        var moved = (try resultMoved(result, &Affine.translate(shift).compose(&Affine.rotate(vec.X3, angle)), diag)) orelse continue;
        defer moved.deinit();
        try expectIaRules(&moved);
    };
}

/// `moved`, which a move made, valid and by the overlap rules sound or at the tolerance to
/// rounding, which a move leaves to the reader (D27). Never below the feature size: that the
/// move refuses itself (`transform.refuseMovedNear`), and a body it gave out so is find ia,
/// whichever refusal the rules read it as since.
fn expectIaRules(moved: *const Body) !void {
    try test_helpers.expectValidAt(moved, .global);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    solid_overlap.check(talloc.allocator(), moved, .{}, &diag) catch |err| {
        try oracle.clean(err);
        errdefer std.debug.print("a move gave out a solid the rules refuse: {f}\n", .{diag.first().?});
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
    };
}

test "Fuzz solids: a moved solid whose gaps the move grew takes the rules of a made solid, wall ∪ hull − box − hull moved 3e5 out" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find ia on 2726b34e (run 125693): wall ∪ hull − box − hull, all
    // at zone 1e-5. The result has a narrow face along the wall's far side, its far corner
    // the cutter's, at the wall's middle to 1.1e-13, 2.5e-5 from both sides, with a gap of
    // 5e-6 covering its edges' heights over faces in the near side's plane: its reach ended
    // 1.7e-13 short of the far side's plane in place. Moved 3e5 out, the map re-measured the
    // gap with D27's band there (`cover.coverBody`), 4.3e-9 more, and the corner reached the
    // far side's plane by a hair past the band: the narrow face lay on the wall's side,
    // `faces_intersect`. A solid whose gaps a similarity grew takes the
    // rules of a made solid where its features are near (`transform`'s `refuseMovedNear`),
    // refused below the feature size there. The result moved by the find's move and the
    // chains' shifts, turned so and not; the chain moved whole by the find's move, and
    // mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try iaSolids(IA_CUTTER_NUDGE, &MOVES[0], &diag);
    defer for (&solids) |*body| body.deinit();
    var result = (try iaChain(&solids)).?;
    defer result.deinit();
    const far = Affine.translate(IA_FAR).compose(&Affine.rotate(vec.X3, IA_FAR_TURN));
    var refusal = Diagnostics.init(talloc.allocator());
    defer refusal.deinit();
    if (transform.transform(talloc.allocator(), &result, &far, .{}, &refusal)) |moved| {
        var held = moved;
        held.deinit();
        return error.TestExpectedRefusal;
    } else |err| {
        try testing.expectEqual(error.Degenerate, err);
        try testing.expectEqual(diagnostics.Code.below_feature_size, refusal.first().?.code);
    }
    try expectIaMoved(&result, &diag);
    const steps = [_]oracle.Step{ .{ .other = solids[1], .op = .@"union" }, .{ .other = solids[2], .op = .difference }, .{ .other = solids[3], .op = .difference } };
    try oracle.expectMovedWhole(&solids[0], &steps, &result, &far, vec.length(IA_FAR) + SOLID_REACH, &diag);
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a moved solid whose gaps the move grew, the cutter's corner nearer and farther from the wall's side, sound or refused turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // Find ia's family: the cutter nudged by each of `IA_CUTTER_NUDGES` in x, its corner
    // short of the wall's middle plane by a rounding to 1e-9, or past it by a rounding to
    // 1e-12; the chain made from the solids moved by each of `MOVES`, and its result
    // moved by the find's turn and the chains' shifts: sound, or refused cleanly by the
    // move or the overlap rules (short of the middle by 6e-14 and 1e-13 the moved results
    // failed as the find's without the fix; past it the chain is refused). The chain
    // mirrored made or refused as unmirrored, in place and far, with the same counts (a
    // mirror rounds nothing; the audit of 2026-12-06, H8)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IA_CUTTER_NUDGES) |nudge| {
        var counts: [MOVES.len]?Body.Counts = undefined;
        for (MOVES, &counts, 0..) |move, *c, m| {
            errdefer std.debug.print("the cutter nudged {e} in x, move {d}\n", .{ nudge, m });
            var solids = try iaSolids(nudge, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            c.* = null;
            var result = (try iaChain(&solids)) orelse continue;
            defer result.deinit();
            c.* = result.counts();
            try expectIaMoved(&result, &diag);
        }
        for (test_moves.MOVES, counts, 0..) |move, c, m| if (move.exact()) {
            errdefer std.debug.print("the cutter nudged {e} in x, move {d} ({s}): {any}, unmirrored {any}\n", .{ nudge, m, move.name, c, counts[move.base] });
            try testing.expectEqual(counts[move.base], c);
        };
    }
}

test "Fuzz solids: a model's edge cut short is known along its whole line, not the piece's span, a wall's corner edge joined with a section below it, made alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find gl on 18a39230 (run 64865): wall ∪ wall ∩ hull, a
    // tetrahedron. Its edge down the second wall's corner is two pieces: the corner edge
    // 2e-3 long, then a section 0.5 long to the hull's corner. The wall's line lies nearer
    // the faces (1.06e-5 against the section's 1.21e-5) and holds the hull's corner 1.94e-5
    // off it at a tolerance of 2e-5. Taken as known along the 2e-3 of the run alone
    // (`simplify.Known`, a lever of 500), it held it clearly in place, where the run took
    // it, and only to rounding moved whole 3e5 out (a band of 2.1e-6), where the run took
    // the section's line and the area differed by 9.1e-6. The wall's line is a box's edge,
    // given, known everywhere (`Line.known`); a section's is drawn through two points and
    // known between them. The hull slid by each of `GL_HULL_SLIDES` in y; the step moved by
    // each of the moves, either way round through the solids oracles; the chain made, moved
    // whole by each move and the find's, either way round, made with its result's measures
    // as in place; the chain mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first = try glWall(GL_FIRST_XSECTS, GL_FIRST_AT, GL_FIRST_LO, GL_FIRST_HI, GL_FIRST_MOVE, GL_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second = try glWall(GL_SECOND_XSECTS, GL_SECOND_AT, GL_SECOND_LO, GL_SECOND_HI, GL_SECOND_MOVE, GL_SECOND_NUDGE, &diag);
    defer second.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GL_HULL, &diag);
    defer hull_shape.deinit();
    var joined = try solid_boolean.tests.sound(&first, &second, .@"union");
    defer joined.deinit();
    const find_move = Affine.translate(GL_SHIFT).compose(&Affine.rotate(vec.Y3, GL_TURN));
    for (GL_HULL_SLIDES) |slide| {
        var cutter = try placedAbout(&hull_shape, vec.Z3, 0, GL_HULL_MOVE, vec.add(GL_HULL_NUDGE, .{ 0, slide, 0 }), &diag);
        defer cutter.deinit();
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull slid {e} in y, move {d}\n", .{ slide, m });
            outcomes[m] = try glStep(&first, &second, &cutter, &move, &diag);
        }
        errdefer std.debug.print("the hull slid {e} in y\n", .{slide});
        try expectMovedAlike(&outcomes);
        // The chain moved whole, the walls' union first and the hull first
        const steps = [_]oracle.Step{ .{ .other = second, .op = .@"union" }, .{ .other = cutter, .op = .intersection } };
        const swapped = [_]oracle.Step{.{ .other = joined, .op = .intersection }};
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &cutter, .intersection, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        var made_swapped: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &cutter, &joined, .intersection, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made_swapped) |*body| body.deinit();
        try testing.expect(made != null and made_swapped != null);
        for (MOVES[1..] ++ [_]Affine{find_move}, 1..) |move, m| {
            errdefer std.debug.print("the chain moved whole, move {d}\n", .{m});
            const reach = vec.length(move.point(vec.ZERO3)) + SOLID_REACH;
            try expectGlMade(&first, &second, &cutter, &move, &diag);
            if (made) |*result| try oracle.expectMovedWhole(&first, &steps, result, &move, reach, &diag);
            if (made_swapped) |*result| try oracle.expectMovedWhole(&cutter, &swapped, result, &move, reach, &diag);
        }
        if (made) |*result| {
            try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        } else try oracle.expectMirroredRefused(&first, steps[0..1], &cutter, .intersection, &diag);
    }
}

/// Find gl's wall (`GapShape.wall`) with a gap of `xsects` tolerances about `at` across
/// `lo` to `hi`, placed as the fuzzer places it: moved `move`, then nudged `nudge`.
fn glWall(xsects: f64, at: vec.Vec3, lo: vec.Vec3, hi: vec.Vec3, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    var shape = try euWall(at, lo, hi, xsects, diag);
    defer shape.deinit();
    return placedAbout(&shape, vec.Z3, 0, move, nudge, diag);
}

/// Find gl's chain, every solid moved by `move` first, made: the walls' union, then its
/// intersection with the hull (`cutter`) either way round (a refusal is the find's).
fn expectGlMade(first: *const Body, second: *const Body, cutter: *const Body, move: *const Affine, diag: *Diagnostics) !void {
    var moved: [3]Body = undefined;
    var count: usize = 0;
    defer for (moved[0..count]) |*body| body.deinit();
    for ([_]*const Body{ first, second, cutter }) |body| {
        moved[count] = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        count += 1;
    }
    var joined = try solid_boolean.pipeline.boolean(talloc.allocator(), &moved[0], &moved[1], .@"union", .{}, diag, null);
    defer joined.deinit();
    var forward = try solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &moved[2], .intersection, .{}, diag, null);
    forward.deinit();
    var swapped = try solid_boolean.pipeline.boolean(talloc.allocator(), &moved[2], &joined, .intersection, .{}, diag, null);
    swapped.deinit();
}

/// Find gl's step: the walls' union, every solid moved by `move` first, with the hull,
/// either way round through the solids oracles (`expectStepEitherWay`).
fn glStep(first: *const Body, second: *const Body, cutter: *const Body, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var moved: [3]Body = undefined;
    var count: usize = 0;
    defer for (moved[0..count]) |*body| body.deinit();
    for ([_]*const Body{ first, second, cutter }) |body| {
        moved[count] = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        count += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    return expectStepEitherWay(&joined, &moved[2], diag);
}

/// Find gk's (and gm's) last step: the first hull ∪ the wall ∪ the box (`swapped`: the box ∪
/// that union), every solid moved by `move` first, with the last hull, either way round
/// through the solids oracles (`expectStepEitherWay`).
fn gkStep(first: *const Body, wall: *const Body, box: *const Body, last: *const Body, swapped: bool, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var moved: [4]Body = undefined;
    var count: usize = 0;
    defer for (moved[0..count]) |*body| body.deinit();
    for ([_]*const Body{ first, wall, box, last }) |body| {
        moved[count] = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        count += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    var walled = if (swapped) try solid_boolean.tests.sound(&moved[2], &joined, .@"union") else try solid_boolean.tests.sound(&joined, &moved[2], .@"union");
    defer walled.deinit();
    return expectStepEitherWay(&walled, &moved[3], diag);
}

test "Fuzz solids: a vertex within reach of an edge's line and beyond it of the segment between the edge's ends is on the edge, a hull's corner over a union's edge joined on a line off its ends, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gm on 18a39230 (run 152697): hull ∪ wall ∪ box ∪ hull.
    // The first hull's bottom and the box's are one plane 1.5e-5 apart, the box's taken;
    // the union's edge along the wall's side there is joined on the first hull's line,
    // 1.5e-5 over the edge's ends. The last hull's corner lies 2.5e-5 up the union's upright
    // edge from its bottom corner: 2.55e-5 from the bottom edge's segment, off it, and
    // 1.1e-5 from its line. The intersection kept a sliver of the last hull's side 2.5e-5
    // tall between the corner, its edge crossing the bottom edge and that edge's piece,
    // whose line, the record it keeps, crossed the hull's edge inside the sliver: a loop
    // wound backwards (`NotValid`). The corner within reach of the line is on the edge
    // (`Filler.onEdgeVerdict`), here in its end's strip, refused `edge_too_short`. The last
    // hull shifted by each of `GM_HULL_SHIFTS` in x and lifted by each of `GM_HULL_LIFTS`,
    // the first union with the box either way round, the whole chain moved by each of the
    // moves, the last step either way round through the solids oracles; the chain in place
    // mirrored as made or refused; mirrored as not, turned as not or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try gmOperands(&diag);
    defer for (&operands) |*body| body.deinit();
    const first, const wall, const box = operands;
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GM_HULL, &diag);
    defer hull_shape.deinit();
    for (GM_HULL_SHIFTS) |shift| for (GM_HULL_LIFTS) |lift| {
        var last = try placedAbout(&hull_shape, vec.Z3, GM_HULL_TURN, GM_HULL_MOVE, vec.add(GM_HULL_NUDGE, .{ shift, 0, lift }), &diag);
        defer last.deinit();
        for ([_]bool{ false, true }) |swapped| {
            var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (MOVES, 0..) |move, m| {
                errdefer std.debug.print("the last hull shifted {e} in x and lifted {e}, the box's union swapped {}, move {d}\n", .{ shift, lift, swapped, m });
                outcomes[m] = try gkStep(&first, &wall, &box, &last, swapped, &move, &diag);
            }
            errdefer std.debug.print("the last hull shifted {e} in x and lifted {e}, the box's union swapped {}\n", .{ shift, lift, swapped });
            try expectMovedAlike(&outcomes);
        }
        // The chain as drawn, mirrored as made or refused
        errdefer std.debug.print("the last hull shifted {e} in x and lifted {e}, the chain mirrored\n", .{ shift, lift });
        const steps = [_]oracle.Step{ .{ .other = wall, .op = .@"union" }, .{ .other = box, .op = .@"union" }, .{ .other = last, .op = .intersection } };
        var joined = try solid_boolean.tests.sound(&first, &wall, .@"union");
        defer joined.deinit();
        var walled = try solid_boolean.tests.sound(&joined, &box, .@"union");
        defer walled.deinit();
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &walled, &last, .intersection, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        if (made) |*result| {
            try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        } else try oracle.expectMirroredRefused(&first, steps[0..2], &last, .intersection, &diag);
    };
}

/// Find gm's first three solids (`GM_FIRST` …), placed as the fuzzer drew them: the first
/// hull, the wall and the box.
fn gmOperands(diag: *Diagnostics) ![3]Body {
    var first_shape = try solid_hull.hull(talloc.allocator(), tol, &GM_FIRST, diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.Z3, GM_FIRST_TURN, vec.ZERO3, GM_FIRST_NUDGE, diag);
    errdefer first.deinit();
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GM_WALL_XSECTS).?;
    const wall_gap: GapShape = .{ .kind = .wall, .at = GM_WALL_AT, .lo = GM_WALL_LO, .hi = GM_WALL_HI, .xsects = xsects };
    var wall_shape = try wall_gap.build(tol, diag);
    defer wall_shape.deinit();
    var wall = try placedAbout(&wall_shape, vec.Z3, 0, vec.ZERO3, GM_WALL_NUDGE, diag);
    errdefer wall.deinit();
    var box_shape = try boxFrom(GM_BOX[0], GM_BOX[1], tol, diag);
    defer box_shape.deinit();
    const box = try placedAbout(&box_shape, vec.Z3, 0, vec.ZERO3, GM_BOX_NUDGE, diag);
    return .{ first, wall, box };
}

/// The corners of `EE_RIDGES`' wedge along `dir`: its ridge through `EE_RIDGE_AT`, its other
/// long edges toward the edge under it (`side` 1: the edge runs through the wedge) or away
/// from it (`side` -1: the ridge passes the edge).
fn eeWedge(dir: vec.Vec3, side: f64) [6]vec.Vec3 {
    const along = vec.normalized(dir).?;
    const down = vec.normalized(vec.addScaled(vec.neg(vec.Z3), along, along[2])).?;
    const across = vec.normalized(vec.cross(along, down)).?;
    var corners: [6]vec.Vec3 = undefined;
    for ([_]f64{ -EE_RIDGE_HALF, EE_RIDGE_HALF }, 0..) |half, i| {
        const ridge = vec.addScaled(EE_RIDGE_AT, along, half);
        const back = vec.addScaled(ridge, down, side * EE_WEDGE_DEPTH);
        corners[3 * i] = ridge;
        corners[3 * i + 1] = vec.addScaled(back, across, EE_WEDGE_HALF_WIDTH);
        corners[3 * i + 2] = vec.addScaled(back, across, -EE_WEDGE_HALF_WIDTH);
    }
    return corners;
}

test "Fuzz solids: an edge passing another within reach of its line and beyond it of the segment between its ends, a wedge's ridge by a union's edge joined on a line off its ends, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // gm's sibling: edge–edge meets two edges by the segments between their ends, while a
    // face's boundary is read by its edges' curves (`in_face.placeWithin`) and vertex–edge
    // reads both (`Filler.onEdgeVerdict`). gm's chain to the box leaves the union's bottom
    // edge along the wall's side on the first hull's line, 1.5e-5 over its ends; a wedge's
    // ridge passes it within reach of both, of the line alone, of neither and at either's
    // band (`EE_RIDGES`), the wedge toward the edge and away from it. Within reach of the
    // line alone, the ridge crossing the side within reach of the line is refused
    // `below_feature_size`; crossing both faces beyond reach, it does not meet the edge, as
    // the segment has it, and is made (or the wedge toward the edge, along the steepest
    // ridge, its intersection refused `sliver_face`). Each made or refused alike: the first
    // union with the box either way round, the whole chain moved
    // by each of the moves, the last step either way round through the solids oracles;
    // every operation of the chain in place mirrored as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try gmOperands(&diag);
    defer for (&operands) |*body| body.deinit();
    const first, const wall, const box = operands;
    var joined = try solid_boolean.tests.sound(&first, &wall, .@"union");
    defer joined.deinit();
    var walled = try solid_boolean.tests.sound(&joined, &box, .@"union");
    defer walled.deinit();
    for (EE_RIDGES) |ridge| for ([_]f64{ 1, -1 }) |side| {
        const corners = eeWedge(ridge.dir, side);
        var wedge_shape = try solid_hull.hull(talloc.allocator(), tol, &corners, &diag);
        defer wedge_shape.deinit();
        for (ridge.lifts) |lift| {
            var wedge = try placedAbout(&wedge_shape, vec.Z3, 0, vec.ZERO3, vec.add(EE_NUDGE, .{ 0, 0, lift }), &diag);
            defer wedge.deinit();
            for ([_]bool{ false, true }) |swapped| {
                var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
                for (MOVES, 0..) |move, m| {
                    errdefer std.debug.print("the ridge along {any}, the wedge's side {d}, lifted {e}, the box's union swapped {}, move {d}\n", .{ ridge.dir, side, lift, swapped, m });
                    outcomes[m] = try gkStep(&first, &wall, &box, &wedge, swapped, &move, &diag);
                }
                errdefer std.debug.print("the ridge along {any}, the wedge's side {d}, lifted {e}, the box's union swapped {}\n", .{ ridge.dir, side, lift, swapped });
                try expectMovedAlike(&outcomes);
            }
            // The chain as drawn, mirrored as made or refused
            for (oracle.OPS) |op| {
                errdefer std.debug.print("the ridge along {any}, the wedge's side {d}, lifted {e}, the {t} mirrored\n", .{ ridge.dir, side, lift, op });
                const steps = [_]oracle.Step{ .{ .other = wall, .op = .@"union" }, .{ .other = box, .op = .@"union" }, .{ .other = wedge, .op = op } };
                var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &walled, &wedge, op, .{}, &diag, null) catch |err| blk: {
                    try oracle.clean(err);
                    break :blk null;
                };
                defer if (made) |*body| body.deinit();
                if (made) |*result| {
                    try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
                } else try oracle.expectMirroredRefused(&first, steps[0..2], &wedge, op, &diag);
            }
        }
    };
}

/// Find gs's operands (`GS_WALL_XSECTS` …): the first wall, the second, and the hull's
/// shape before its placement.
fn gsOperands(diag: *Diagnostics) ![3]Body {
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GS_WALL_XSECTS).?;
    const first_gap: GapShape = .{ .kind = .wall, .at = GS_WALL_AT, .lo = GS_FIRST_LO, .hi = GS_FIRST_HI, .xsects = xsects };
    var first_shape = try first_gap.build(tol, diag);
    defer first_shape.deinit();
    var first = try gsPlaced(&first_shape, 0, null, vec.ZERO3, GS_FIRST_NUDGE, diag);
    errdefer first.deinit();
    const second_gap: GapShape = .{ .kind = .wall, .at = GS_WALL_AT, .lo = GS_SECOND_LO, .hi = GS_SECOND_HI, .xsects = xsects };
    var second_shape = try second_gap.build(tol, diag);
    defer second_shape.deinit();
    var second = try gsPlaced(&second_shape, GS_TURN, null, vec.ZERO3, GS_SECOND_NUDGE, diag);
    errdefer second.deinit();
    const hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GS_HULL, diag);
    return .{ first, second, hull_shape };
}

/// `shape` placed as the solids fuzzer places a solid (`generatedBody`): turned `turn`
/// about y through the grid's middle, scaled by `scale`, moved by `move`, then nudged by
/// `nudge`, one map composed in that order.
fn gsPlaced(shape: *const Body, turn: f64, scale: ?vec.Vec3, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.translate(vec.ZERO3);
    if (turn != 0) place = Affine.rotateAbout(middle, vec.Y3, turn).compose(&place);
    if (scale) |by| place = Affine.scaleBy(by).compose(&place);
    place = Affine.translate(move).compose(&place);
    place = Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), shape, &place, .{}, diag);
}

/// Find gs's last step: the first wall less the second, with the hull, every solid moved
/// by `move` first, either way round through the solids oracles (`expectStepEitherWay`).
fn gsStep(first: *const Body, second: *const Body, last: *const Body, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var moved: [3]Body = undefined;
    var count: usize = 0;
    defer for (moved[0..count]) |*body| body.deinit();
    for ([_]*const Body{ first, second, last }) |body| {
        moved[count] = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        count += 1;
    }
    var cut = try solid_boolean.tests.sound(&moved[0], &moved[1], .difference);
    defer cut.deinit();
    return expectStepEitherWay(&cut, &moved[2], diag);
}

test "Fuzz solids: a face narrower than the zone whose sides' lines cross inside it, each within the tolerance of its corners, is a sliver whichever way its loop measures, a hull's corner by a difference's edge kept on its own line, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gs on 6e619eb1 (run 178698): wall − wall, then with
    // a hull. The hull's corner lies 1.28e-5 from the second wall's front top edge, which
    // the difference keeps on its own line (D28), and is on it: the edge ends there, and
    // the hull's face from the corner crosses the edge's line 2.26e-5 on, a pave the edge
    // has on that face (an edge meets a plane once). The union and the difference kept a
    // triangle of the first wall's front between that corner, the edge's end and the
    // hull's section of the front, 2.2e-5 across at its wide end, each corner apart from
    // the sides it does not end (2.15e-5 to 2.2e-5): narrower than the zone (a sliver,
    // refused by design), and the edge's line, leaving the corner 1.28e-5 to one side,
    // crossed the section 2.3e-5 on. Measured by its curves the loop's area was -5.1e-11
    // against the sliver's limit of 1.1e-9, read as wound backwards (`NotValid`). An outer
    // loop within that limit of no area has no sense; its face is the sliver rule's
    // (`sliver_face`, `Degenerate`). The hull shifted by each of `GS_HULL_SHIFTS` in x and
    // lifted by each of `GS_HULL_LIFTS`, the whole chain moved by each of the moves, the
    // last step either way round through the solids oracles; every operation of the chain
    // in place mirrored as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try gsOperands(&diag);
    defer for (&operands) |*body| body.deinit();
    const first, const second, const hull_shape = operands;
    var cut = try solid_boolean.tests.sound(&first, &second, .difference);
    defer cut.deinit();
    for (GS_HULL_SHIFTS) |shift| for (GS_HULL_LIFTS) |lift| {
        var last = try gsPlaced(&hull_shape, GS_TURN, GS_HULL_SCALE, GS_HULL_MOVE, vec.add(GS_HULL_NUDGE, .{ shift, 0, lift }), &diag);
        defer last.deinit();
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted {e} in x and lifted {e}, move {d}\n", .{ shift, lift, m });
            outcomes[m] = try gsStep(&first, &second, &last, &move, &diag);
        }
        errdefer std.debug.print("the hull shifted {e} in x and lifted {e}: {any}\n", .{ shift, lift, outcomes[0] });
        try expectMovedAlike(&outcomes);
        // The find: the union and the difference a sliver
        if (shift == 0 and lift == 0) {
            try testing.expectEqual(BooleanOutcome{ .refused = .sliver_face }, outcomes[0][0]);
            try testing.expectEqual(BooleanOutcome{ .refused = .sliver_face }, outcomes[0][2]);
        }
        // The chain as drawn, mirrored as made or refused
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the hull shifted {e} in x and lifted {e}, the {t} mirrored\n", .{ shift, lift, op });
            const steps = [_]oracle.Step{ .{ .other = second, .op = .difference }, .{ .other = last, .op = op } };
            var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &cut, &last, op, .{}, &diag, null) catch |err| blk: {
                try oracle.clean(err);
                break :blk null;
            };
            defer if (made) |*body| body.deinit();
            if (made) |*result| {
                try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
            } else try oracle.expectMirroredRefused(&first, steps[0..1], &last, op, &diag);
            diag.clear();
        }
    };
}

/// Find gu's operands: the hull and the first wall placed, and the second wall's shape.
fn guOperands(diag: *Diagnostics) ![3]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GU_HULL, diag);
    defer hull_shape.deinit();
    var placed = try euPlaced(&hull_shape, 0, null, GU_HULL_MOVE, GU_HULL_NUDGE, diag);
    errdefer placed.deinit();
    var first_shape = try euWall(GU_WALL_AT, GU_FIRST_LO, GU_FIRST_HI, GU_WALL_XSECTS, diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, null, GU_FIRST_MOVE, GU_FIRST_NUDGE, diag);
    errdefer first.deinit();
    const second_shape = try euWall(GU_WALL_AT, GU_SECOND_LO, GU_SECOND_HI, GU_WALL_XSECTS, diag);
    return .{ placed, first, second_shape };
}

/// Find gu's last step: the hull `solid` with the first wall, with the second, every solid moved by
/// `move` first, either way round through the solids oracles (`expectStepEitherWay`).
fn guStep(solid: *const Body, first: *const Body, second: *const Body, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var moved: [3]Body = undefined;
    var count: usize = 0;
    defer for (moved[0..count]) |*body| body.deinit();
    for ([_]*const Body{ solid, first, second }) |body| {
        moved[count] = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        count += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    return expectStepEitherWay(&joined, &moved[2], diag);
}

test "Fuzz solids: an edge–face crossing within reach of its edge's corner's other edge by that edge's gap is refused in the edge's end strip, not left off it, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gu on f3807c3a (run 89532): hull ∪ wall, then with a
    // wall whose bottom crosses an edge of the union 2.24e-5 from its corner (beyond the
    // corner's reach of 2e-5) and 2.08e-5 from the corner's other edge, on it by that
    // edge's gap of 5e-6 (its far end's), the foot 8.3e-6 from the corner, in the edge's
    // end strip. Edge–face tried a crossing against the other operand's edges alone, and
    // only on the face's boundary: nothing asked it of the corner's other edge, which was
    // neither split nor refused there; the paves' canary stopped every operation (without
    // it the difference was refused `pinched`). A crossing is tried against every edge of
    // both operands, as edge–edge's (`pave.Filler.crossingOnEdges`), and refused there
    // (`edge_too_short`), as vertex–edge refuses a vertex in an end's strip. The second
    // wall lifted by each of `GU_SECOND_LIFTS`, the whole chain moved by each of the
    // moves, the last step either way round through the solids oracles; every operation of
    // the chain in place mirrored as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try guOperands(&diag);
    defer for (&operands) |*body| body.deinit();
    const hull_body, const first, const second_shape = operands;
    var joined = try solid_boolean.tests.sound(&hull_body, &first, .@"union");
    defer joined.deinit();
    for (GU_SECOND_LIFTS) |lift| {
        var second = try placedAbout(&second_shape, vec.normalized(GU_AXIS).?, GU_TURN, GU_SECOND_MOVE, vec.add(GU_SECOND_NUDGE, .{ 0, 0, lift }), &diag);
        defer second.deinit();
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the second wall lifted {e}, move {d}\n", .{ lift, m });
            outcomes[m] = try guStep(&hull_body, &first, &second, &move, &diag);
        }
        errdefer std.debug.print("the second wall lifted {e}: {any}\n", .{ lift, outcomes[0] });
        try expectMovedAlike(&outcomes);
        // The find: every operation refused at the edge's end strip
        if (lift == 0) for (outcomes[0]) |outcome| try testing.expectEqual(BooleanOutcome{ .refused = .edge_too_short }, outcome);
        // The chain as drawn, mirrored as made or refused
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the second wall lifted {e}, the {t} mirrored\n", .{ lift, op });
            const steps = [_]oracle.Step{ .{ .other = first, .op = .@"union" }, .{ .other = second, .op = op } };
            var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &second, op, .{}, &diag, null) catch |err| blk: {
                try oracle.clean(err);
                break :blk null;
            };
            defer if (made) |*body| body.deinit();
            if (made) |*result| {
                try oracle.expectMirrored(&hull_body, &steps, result, SOLID_REACH, &diag);
            } else try oracle.expectMirroredRefused(&hull_body, steps[0..1], &second, op, &diag);
            diag.clear();
        }
    }
}

test "Fuzz solids: a face parallel to a face of the other within the angular tolerance, hinged on an edge where the solids touch, is ordered about it on the side its class reads, not by the turn, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find ha on 35e1aa5e (run 44077): plate − plate, then ∪ hull. The
    // hull's face 0.0136 rad off the plate's end, hinged on it along the hull's edge, turns
    // 0.0067 rad into the plate about that edge and crosses the end's plane at the edge's
    // corner, 1.06e-5 behind it at most; its corners lie either side of the end's plane
    // past the tolerance, beyond the end. The classification read the hull outside the
    // plate (a ray, its component), and the union kept the end either side of the edge, the
    // face and the hull's other face there; ordered by the turn, which the classification
    // never read, the face lay inside the plate's wedge: four coedges, NotValid. Two faces
    // parallel within the angular tolerance about such an edge are ordered as the
    // classification decided each against the other's operand (`about_edge.pair`). The
    // chain as drawn, either way round and mirrored; then the plate alone with the hull by
    // each turn, nudge and zone, moved by each of the families' moves
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const axis = vec.normalized(HA_AXIS).?;
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HA_HULL, &diag);
    defer hull_shape.deinit();
    {
        var first = try haPlate(HA_COARSE, &diag);
        defer first.deinit();
        var second_shape = try boxFrom(HA_SECOND_LO, HA_SECOND_HI, tol, &diag);
        defer second_shape.deinit();
        var second = try placedAbout(&second_shape, axis, HA_TURN, vec.ZERO3, HA_SECOND_NUDGE, &diag);
        defer second.deinit();
        var hull_body = try placedAbout(&hull_shape, axis, HA_TURN, vec.ZERO3, HA_HULL_NUDGE, &diag);
        defer hull_body.deinit();
        var notched = try solid_boolean.tests.sound(&first, &second, .difference);
        defer notched.deinit();
        var joined = try solid_boolean.tests.sound(&notched, &hull_body, .@"union");
        defer joined.deinit();
        try testing.expectEqual(2, joined.counts().shells);
        _ = try expectStepEitherWay(&notched, &hull_body, &diag);
        const steps = [_]oracle.Step{ .{ .other = second, .op = .difference }, .{ .other = hull_body, .op = .@"union" } };
        try oracle.expectMirrored(&first, &steps, &joined, SOLID_REACH, &diag);
    }
    for (HA_ZONES) |zone| {
        var plate = try haPlate(zone, &diag);
        defer plate.deinit();
        for (HA_TURNS) |turn| for (HA_HULL_NUDGES) |nudge| {
            var hull_body = try placedAbout(&hull_shape, axis, turn, vec.ZERO3, nudge, &diag);
            defer hull_body.deinit();
            var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (MOVES, 0..) |move, m| {
                errdefer std.debug.print("the plate at zone {e}, the hull turned {d}, nudged {any}, move {d}\n", .{ zone, turn, nudge, m });
                outcomes[m] = try haStep(&plate, &hull_body, &move, &diag);
            }
            errdefer std.debug.print("the plate at zone {e}, the hull turned {d}, nudged {any}: {any}\n", .{ zone, turn, nudge, outcomes[0] });
            try expectMovedAlike(&outcomes);
        };
    }
}

/// Find ha's first plate at the zone `zone`, nudged as drawn.
fn haPlate(zone: f64, diag: *Diagnostics) !Body {
    var shape = try boxFrom(HA_FIRST_LO, HA_FIRST_HI, tolerance.Tolerance.fromZone(zone), diag);
    defer shape.deinit();
    return placedAbout(&shape, vec.X3, 0, vec.ZERO3, HA_FIRST_NUDGE, diag);
}

/// Find ha's family step: the plate with the hull, both moved by `move` first, either way
/// round through the solids oracles (`expectStepEitherWay`).
fn haStep(plate: *const Body, hull_body: *const Body, move: *const Affine, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var moved_plate = try transform.transform(talloc.allocator(), plate, move, .{}, diag);
    defer moved_plate.deinit();
    var moved_hull = try transform.transform(talloc.allocator(), hull_body, move, .{}, diag);
    defer moved_hull.deinit();
    return expectStepEitherWay(&moved_plate, &moved_hull, diag);
}

/// The outcomes of a step moved by the families' moves (`MOVES`): mirrored as not, in place
/// and far out (a mirror rounds nothing); turned, each operation as in place or far out, or
/// refused, a distance at the band's edge rounded into it (D27, as
/// `oracle.expectMovedWhole` allows a step moved whole).
fn expectMovedAlike(outcomes: *const [MOVES.len][oracle.OPS.len]BooleanOutcome) !void {
    for (outcomes[1..], 1..) |outcome, m| {
        const unmirrored = outcomes[test_moves.MOVES[m].base];
        errdefer std.debug.print("move {d} ({s}): {any}, unmoved or near {any}\n", .{ m, test_moves.MOVES[m].name, outcome, unmirrored });
        if (test_moves.MOVES[m].turned) {
            for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
        } else try testing.expectEqualDeep(unmirrored, outcome);
    }
}

/// `shape` placed as the solids fuzzer places a solid (`generatedBody`): turned `turn`
/// about `axis` through the grid's middle, moved by `move`, then nudged by `nudge`.
fn placedAbout(shape: *const Body, axis: vec.Vec3, turn: f64, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.translate(vec.ZERO3);
    if (turn != 0) place = Affine.rotateAbout(middle, axis, turn).compose(&place);
    place = Affine.translate(move).compose(&place);
    place = Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), shape, &place, .{}, diag);
}

/// Find gz's chain (`GZ_FIRST` …), every solid moved by `move` first, its box shifted
/// `shift` in x: the first box ∪ the wall − the hull, made and sound, and the second box;
/// the first box and the chain's other solids (the wall, the hull) given for the chain
/// mirrored. The caller frees all five.
fn gzChain(shift: f64, move: *const Affine, diag: *Diagnostics) ![5]Body {
    var first_shape = try boxFrom(GZ_FIRST[0], GZ_FIRST[1], tol, diag);
    defer first_shape.deinit();
    var wall_shape = try euWall(GZ_WALL_AT, GZ_WALL_LO, GZ_WALL_HI, GZ_WALL_XSECTS, diag);
    defer wall_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GZ_HULL, diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(GZ_BOX[0], GZ_BOX[1], tol, diag);
    defer box_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&first_shape, vec.normalized(GZ_FIRST_AXIS).?, GZ_FIRST_TURN, GZ_FIRST_MOVE, GZ_FIRST_NUDGE, diag);
    count += 1;
    placed[1] = try placedAbout(&wall_shape, vec.X3, GZ_WALL_TURN, GZ_WALL_MOVE, GZ_WALL_NUDGE, diag);
    count += 1;
    placed[2] = try placedAbout(&hull_shape, vec.X3, GZ_HULL_TURN, vec.ZERO3, GZ_HULL_NUDGE, diag);
    count += 1;
    placed[3] = try placedAbout(&box_shape, vec.X3, 0, vec.ZERO3, vec.add(GZ_BOX_NUDGE, .{ shift, 0, 0 }), diag);
    count += 1;
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    const cut = try solid_boolean.tests.sound(&joined, &moved[2], .difference);
    return .{ cut, moved[3], moved[0], moved[1], moved[2] };
}

test "Fuzz solids: a gap between two marks of faces' line within reach of a face's boundary at its middle only is beside that face, a box's side inside a thin wall, its edge's line off its merged end, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gz on 35e1aa5e (run 94749): box ∪ wall − hull, then
    // with a box whose side lies 1.5e-5 inside the wall's thin side (6e-5 thick), one plane
    // to the boolean, its front edge kept on its own line (D28), 1.5e-5 off the vertex the
    // side's corner merged into. The union's front face and the hull's face that passes
    // through its plane at the mouth between the wall's slot and the pocket the hull cut
    // share two vertices 6e-5 apart, and between them the front face is open: the gap's
    // middle lay 1.5e-5 from that edge's line and the rest of the gap's middle stretch
    // beyond reach of every edge. The overlap rules took the gap by its middle, on the
    // front face's boundary, and read the faces of one shell touching along it (`pinched`)
    // on a union the boolean made with no section there. A gap outside a face by its loops
    // is on its boundary only where it keeps within reach of it all along
    // (`planar_faces.keepsWithin`). The box shifted by each of `GZ_BOX_SHIFTS` in x, the
    // chain moved whole by each of the moves, the last step either way round through the
    // solids oracles; every operation of the chain in place mirrored as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (GZ_BOX_SHIFTS) |shift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the box shifted {e} in x, move {d}\n", .{ shift, m });
            var chain = try gzChain(shift, &move, &diag);
            defer for (&chain) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&chain[0], &chain[1], &diag);
        }
        errdefer std.debug.print("the box shifted {e}: {any}\n", .{ shift, outcomes[0] });
        try expectMovedAlike(&outcomes);
        // The find: the union made
        if (shift == 0) try testing.expect(outcomes[0][0] == .made);
        // The chain as drawn, mirrored as made or refused
        var chain = try gzChain(shift, &MOVES[0], &diag);
        defer for (&chain) |*body| body.deinit();
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the box shifted {e}, the {t} mirrored\n", .{ shift, op });
            const steps = [_]oracle.Step{ .{ .other = chain[3], .op = .@"union" }, .{ .other = chain[4], .op = .difference }, .{ .other = chain[1], .op = op } };
            var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &chain[0], &chain[1], op, .{}, &diag, null) catch |err| blk: {
                try oracle.clean(err);
                break :blk null;
            };
            defer if (made) |*body| body.deinit();
            if (made) |*result| {
                try oracle.expectMirrored(&chain[2], &steps, result, SOLID_REACH, &diag);
            } else try oracle.expectMirroredRefused(&chain[2], steps[0..2], &chain[1], op, &diag);
            diag.clear();
        }
    }
}

test "Fuzz solids: a gap between two marks of faces' line at a straight edge's reach to rounding all along is at the tolerance by its ends and that edge, not halved down to the band, a hull's face over a box's top, moved whole far, turned, mirrored and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hc on e2f02498 (run 763093): hull ∪ box, the step moved
    // whole 1e3 out. The hull's face rising in y from its edge over the box's top meets the
    // top's plane along a line 2e-5 from that edge to 1.8e-13 against a band of 2.8e-11
    // there, all along the gap between the face's marks, 1.03 long; `keepsWithin` held each
    // part of it by its Lipschitz bound alone, every part at the reach to rounding, and
    // halved it down to the band: 1e10 parts, past the fuzzer's wall-clock bound. A part
    // with an end at the reach to rounding that one straight edge holds at it is settled
    // at the tolerance. The hull lifted by each of `HC_HULL_LIFTS`, the step moved by each of
    // the moves (`MOVES`, then the find's move and the find's move mirrored in x), every
    // operation either way round through the solids
    // oracles, and the union made in place moved alone by each: before, the find's lift and
    // 1e-12 more hung at the find's move and mirrored (4 of 24)
    const axis = vec.normalized(HC_FAR_AXIS).?;
    const far = Affine.translate(HC_FAR).compose(&Affine.rotate(axis, HC_FAR_TURN));
    const moves = MOVES ++ [_]Affine{ far, far.compose(&Affine.mirror(vec.X3)) };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HC_HULL_LIFTS) |lift| {
        var operands = try hcOperands(lift, &diag);
        defer for (&operands) |*body| body.deinit();
        // The union in place, made or refused by design (the lift the tolerance to rounding)
        var joined: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &operands[0], &operands[1], .@"union", .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (joined) |*body| body.deinit();
        diag.clear();
        // The find: the union made
        if (lift == HC_HULL_LIFTS[0]) try testing.expect(joined != null);
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the hull lifted {e}, move {d}\n", .{ lift, m });
            var a = try transform.transform(talloc.allocator(), &operands[0], &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &operands[1], &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
            if (joined) |*made| if (try resultMoved(made, &move, &diag)) |moved| {
                var held = moved;
                defer held.deinit();
                try oracle.expectMovedSolid(&held);
            };
            diag.clear();
        }
        errdefer std.debug.print("the hull lifted {e}\n", .{lift});
        try expectMovedAlike(outcomes[0..MOVES.len]);
        // The find's move mirrored as not
        try testing.expectEqualDeep(outcomes[MOVES.len], outcomes[MOVES.len + 1]);
    }
}

/// Find hc's operands (`HC_HULL` …), the hull lifted `lift` in y: the hull and the box.
/// The caller frees both.
fn hcOperands(lift: f64, diag: *Diagnostics) ![2]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HC_HULL, diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(HC_BOX[0], HC_BOX[1], tol, diag);
    defer box_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, null, vec.ZERO3, vec.add(HC_HULL_NUDGE, .{ 0, lift, 0 }), diag);
    errdefer hull_body.deinit();
    return .{ hull_body, try euPlaced(&box_shape, 0, HC_BOX_SCALE, vec.ZERO3, HC_BOX_NUDGE, diag) };
}

/// Find hb's operands (`HB_FIRST` …), every box moved by `move` first, the first turned
/// `turn` and shifted `shift` in y: the union of the first two, made and sound, and the
/// third box.
fn hbOperands(turn: f64, shift: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var first_shape = try boxFrom(HB_FIRST[0], HB_FIRST[1], tol, diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(HB_SECOND[0], HB_SECOND[1], tol, diag);
    defer second_shape.deinit();
    var third_shape = try boxFrom(HB_THIRD[0], HB_THIRD[1], tol, diag);
    defer third_shape.deinit();
    var placed: [3]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&first_shape, vec.X3, turn, HB_FIRST_MOVE, vec.add(HB_FIRST_NUDGE, .{ 0, shift, 0 }), diag);
    count += 1;
    placed[1] = try placedAbout(&second_shape, vec.X3, 0, HB_SECOND_MOVE, HB_SECOND_NUDGE, diag);
    count += 1;
    placed[2] = try placedAbout(&third_shape, vec.X3, 0, HB_THIRD_MOVE, HB_THIRD_NUDGE, diag);
    count += 1;
    var moved: [3]Body = undefined;
    var made: usize = 0;
    defer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    errdefer joined.deinit();
    return .{ joined, try moved[2].clone(talloc.allocator()) };
}

test "Fuzz solids: a mouth between two corners of a face twice the tolerance apart to rounding has the overlap rules run on the result, a box's corner by two boxes' corner, made sound or refused, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hb on 35e1aa5e (run 213795): (box ∪ hull ∪ box) ∪ box, the
    // chain moved whole far (3e5). The union's bottom face has two corners across a mouth
    // 4.0001e-5 wide, the third box's and where the first's front edge meets the second's
    // side (gap 5e-10), and the face of the boxes' sides runs through it; the mouth's
    // middle lies 2.00005e-5 from both, the tolerance to within rounding moved far (a band
    // of 4.3e-9), and the overlap rules on the union refused it (`at_tolerance`: on the
    // face's boundary, the side touches it, `pinched`; off it, nothing). The pair is past
    // the minimum feature size (4.00005e-5) by 5e-10, and the boolean ran the rules only on
    // a pair under it, so it made the union; in place, unturned, the mouth 4e-5 and a
    // rounding wide, too. The boolean runs the rules on a pair past the minimum by no more
    // than their rounding at the two reaches (`overlap.refuseNear`). The first box turned by
    // each of `HB_TURNS` and shifted by each of `HB_FIRST_SHIFTS`, the boxes moved by each of
    // the moves, either way round through the solids oracles
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HB_TURNS) |turn| for (HB_FIRST_SHIFTS) |shift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the first box turned {e}, shifted {e}, move {d}\n", .{ turn, shift, m });
            var operands = try hbOperands(turn, shift, &move, &diag);
            defer for (&operands) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&operands[0], &operands[1], &diag);
        }
        errdefer std.debug.print("the first box turned {e}, shifted {e}: {any}\n", .{ turn, shift, outcomes });
        try expectMovedAlike(&outcomes);
        // The find: made in place, refused far at the band; unturned, the mouth a rounding
        // past twice the tolerance refused in place
        if (turn != 0 and shift == 0) {
            try testing.expect(outcomes[0][0] == .made);
            try testing.expect(outcomes[test_moves.FAR_BASE][0] == .refused and outcomes[test_moves.FAR_BASE][0].refused == .at_tolerance);
        }
        if (turn == 0 and shift == HB_FIRST_SHIFTS[1]) try testing.expect(outcomes[0][0] == .refused and outcomes[0][0].refused == .at_tolerance);
    };
}

test "Fuzz solids: a section a strip about the zone across, its ends cut a hair off its sides, is refused a sliver, not merged into a hole outside every face, a flat tetrahedron joined with a plate, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find hd on e2f02498 (run 266899): plate ∪ tetrahedron,
    // the union's section. The plane crosses the flat tetrahedron alone, a strip 1.02e-5 to
    // 1.04e-5 across, 1.4 long, its ends cut 1.3e-4 rad off its sides; the sketch's build
    // merged each side with an end into one line from tip to tip, its corners 9.6e-6 and
    // 9.8e-6 off it, two edges between the same two vertices: a cycle of no area, a hole in
    // no face (`NotValid`). The merge now keeps the sense the cycle has over its
    // half-edges (`sketch/boolean.zig` `cyclePieces`), and the strip is a face narrower than
    // the zone, refused by design. The tetrahedron with each of `HD_TETRA_XSECTS` and
    // `HD_TETRA_NUDGES`, both solids moved by each of the moves, joined either way round,
    // made or refused cleanly, and each union made sliced through the solids oracle's
    // section (`expectSliced`): before, 60 of the 180 sections failed (`NotValid`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HD_TETRA_XSECTS) |xsects| for (HD_TETRA_NUDGES, 0..) |nudge, k| for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("the tetrahedron {d} tolerances thin, nudged ({e}, {e}, {e}), move {d}\n", .{ xsects, nudge[0], nudge[1], nudge[2], m });
        var operands = try hdOperands(xsects, nudge, &move, &diag);
        defer for (&operands) |*body| body.deinit();
        for ([_][2]*const Body{ .{ &operands[0], &operands[1] }, .{ &operands[1], &operands[0] } }, 0..) |pair, order| {
            errdefer std.debug.print("the operands' order {d}\n", .{order});
            var joined = solid_boolean.pipeline.boolean(talloc.allocator(), pair[0], pair[1], .@"union", .{}, &diag, null) catch |err| {
                try oracle.clean(err);
                diag.clear();
                continue;
            };
            defer joined.deinit();
            try expectSliced(&joined, &diag);
            // The find: its section refused, a sliver its sheet cannot hold
            if (xsects == HD_TETRA_XSECTS[0] and k == 0 and m == 0) {
                var index = try solid_query.FaceIndex.build(talloc.allocator(), &joined, &diag);
                defer index.deinit(talloc.allocator());
                const z = index.box.min[2] + oracle.SLICE_AT * index.box.size()[2];
                try testing.expectError(error.Degenerate, section.slice(talloc.allocator(), &joined, z, .{}, &diag));
                try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
            }
            diag.clear();
        }
    };
}

/// Find hd's operands (`HD_PLATE_AT` …), the tetrahedron `xsects` tolerances thin and
/// nudged `nudge`, both moved by `move`: the plate and the tetrahedron.
fn hdOperands(xsects: f64, nudge: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    const plate_gap: GapShape = .{ .kind = .plate, .at = HD_PLATE_AT, .lo = HD_PLATE_LO, .hi = HD_PLATE_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, HD_PLATE_XSECTS).? };
    const tetra_gap: GapShape = .{ .kind = .tetrahedron, .at = HD_TETRA_AT, .lo = HD_TETRA_LO, .hi = HD_TETRA_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, xsects).? };
    var plate_shape = try plate_gap.build(tol, diag);
    defer plate_shape.deinit();
    var tetra_shape = try tetra_gap.build(tol, diag);
    defer tetra_shape.deinit();
    var plate = try placedAbout(&plate_shape, vec.X3, 0, vec.ZERO3, HD_PLATE_NUDGE, diag);
    defer plate.deinit();
    var tetra = try placedAbout(&tetra_shape, vec.normalized(HD_AXIS).?, HD_TURN, HD_TETRA_MOVE, nudge, diag);
    defer tetra.deinit();
    var moved_plate = try transform.transform(talloc.allocator(), &plate, move, .{}, diag);
    errdefer moved_plate.deinit();
    return .{ moved_plate, try transform.transform(talloc.allocator(), &tetra, move, .{}, diag) };
}

test "Fuzz solids: a face holding two runs of its boundary between the same two merged vertices has each held to the other face's plane, a corner's two edges with one crossing merged onto both, the chain mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find he on 422ead98 (run 140181): plate ∪ box − hull, then ∪ wall.
    // The hull's corner lies on the wall's side, and one merged vertex stands for the
    // side's crossings of two of the corner's edges, so the face between those edges holds
    // two blocks from the corner to that vertex, the face's tip closed to a lens. The piece
    // between them, a section of that face and the side, is a run of the face's boundary
    // (`pave.Filler.alongBoundary`) both ways round, and each run's line is held to the
    // side's plane (`runOnPlane`): one passes 2.07e-4 from it at the vertex's foot, refused
    // against 2e-4 (`below_feature_size`), the other 1.47e-4. The first run found decided,
    // and the face's loop goes round the other way mirrored: refused in place, made
    // mirrored (`MirrorMade`). Every run is held to the plane before any refusal. Held by
    // its ends' larger gap since O3-d (`incidence.Decider.lineOnPlane`; Leo, 2026-12-18),
    // the merged vertex's 3.29e-5, the first run is within 2.33e-4 and the union is made
    // in every move (refused by the edge's own gap before). The box
    // and the hull at each of `HE_ZONES`, the wall shifted by each of `HE_WALL_SHIFTS`, the
    // chain moved whole by each of the moves, the last step either way round through the
    // solids oracles; every operation of the chain in place mirrored as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HE_ZONES) |zone| for (HE_WALL_SHIFTS, 0..) |shift, k| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the box and hull at zone {e}, the wall shifted ({e}, {e}, {e}), move {d}\n", .{ zone, shift[0], shift[1], shift[2], m });
            var chain = try heChain(zone, shift, &move, &diag);
            defer for (&chain) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&chain[0], &chain[1], &diag);
        }
        errdefer std.debug.print("the box and hull at zone {e}, the wall shifted ({e}, {e}, {e}): {any}\n", .{ zone, shift[0], shift[1], shift[2], outcomes });
        try expectMovedAlike(&outcomes);
        // The find: the union made, the run on the side's plane by its ends' gaps
        if (zone == HE_ZONES[0] and k == 0) try testing.expect(outcomes[0][0] == .made);
        // The chain as drawn, mirrored as made or refused
        var chain = try heChain(zone, shift, &MOVES[0], &diag);
        defer for (&chain) |*body| body.deinit();
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the box and hull at zone {e}, the wall shifted ({e}, {e}, {e}), the {t} mirrored\n", .{ zone, shift[0], shift[1], shift[2], op });
            const steps = [_]oracle.Step{ .{ .other = chain[3], .op = .@"union" }, .{ .other = chain[4], .op = .difference }, .{ .other = chain[1], .op = op } };
            var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &chain[0], &chain[1], op, .{}, &diag, null) catch |err| blk: {
                try oracle.clean(err);
                break :blk null;
            };
            defer if (made) |*body| body.deinit();
            if (made) |*result| {
                try oracle.expectMirrored(&chain[2], &steps, result, SOLID_REACH, &diag);
            } else try oracle.expectMirroredRefused(&chain[2], steps[0..2], &chain[1], op, &diag);
            diag.clear();
        }
    };
}

/// Find he's chain (`HE_PLATE` …), the box and the hull at zone `zone`, the wall shifted
/// `shift` more, every solid moved by `move` first: the plate ∪ the box − the hull, made and
/// sound, and the wall; the plate and the chain's other solids (the box, the hull) given for
/// the chain mirrored. The caller frees all five.
fn heChain(zone: f64, shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![5]Body {
    const plate_tol = tolerance.Tolerance.fromZone(HE_PLATE_ZONE);
    const own = tolerance.Tolerance.fromZone(zone);
    var plate_shape = try boxFrom(HE_PLATE[0], HE_PLATE[1], plate_tol, diag);
    defer plate_shape.deinit();
    var box_shape = try boxFrom(HE_BOX[0], HE_BOX[1], own, diag);
    defer box_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), own, &HE_HULL, diag);
    defer hull_shape.deinit();
    const wall_gap: GapShape = .{ .kind = .wall, .at = vec.ZERO3, .lo = HE_WALL_LO, .hi = HE_WALL_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, HE_WALL_XSECTS).? };
    var wall_shape = try wall_gap.build(plate_tol, diag);
    defer wall_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&plate_shape, vec.X3, 0, HE_PLATE_MOVE, HE_PLATE_NUDGE, diag);
    count += 1;
    placed[1] = try placedAbout(&box_shape, vec.X3, 0, HE_BOX_MOVE, HE_BOX_NUDGE, diag);
    count += 1;
    placed[2] = try placedAbout(&hull_shape, vec.X3, 0, HE_HULL_MOVE, HE_HULL_NUDGE, diag);
    count += 1;
    placed[3] = try placedAbout(&wall_shape, vec.X3, HE_WALL_TURN, vec.ZERO3, vec.add(HE_WALL_NUDGE, shift), diag);
    count += 1;
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    const cut = try solid_boolean.tests.sound(&joined, &moved[2], .difference);
    return .{ cut, moved[3], moved[0], moved[1], moved[2] };
}

test "Fuzz solids: a fragment with no twin is checked against a face in one plane with it at its samples' feet in that face's plane, a side whose edge keeps its line off its chord, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find hg on 86fb10ff (run 116194): box ∪ wall − hull, then
    // ∪ plate. The plate's side lies 1.5e-5 beside the box's side, one plane to the
    // boolean, across the box's front edge, which keeps its source's line while the hull's
    // corner at its lower end lies 1.5e-5 off that line. Both imprints end the box's side at
    // the edge's merged vertices on the line, and the plate's side past them is a fragment
    // with no twin, outside the box's side. The check of such a fragment
    // (`classify.sameDomain`) placed its samples where they lay, in the plate's plane: one
    // 1.33e-5 from the line in the box's plane was 2.007e-5 from it there, past the
    // tolerance, and inside the side by the chord of its vertices, and every operation was
    // refused either way round (`imprint_unmatched`). A sample is placed at its foot in the
    // partner's plane. The hull shifted by each of `HG_HULL_SHIFTS`, the plate by each of
    // `HG_PLATE_SHIFTS`, the chain moved whole by each of the moves, the last step either
    // way round through the solids oracles; every operation of the chain in place mirrored
    // as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HG_HULL_SHIFTS) |hull_shift| for (HG_PLATE_SHIFTS, 0..) |plate_shift, k| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted ({e}, {e}, {e}), the plate shifted ({e}, {e}, {e}), move {d}\n", .{ hull_shift[0], hull_shift[1], hull_shift[2], plate_shift[0], plate_shift[1], plate_shift[2], m });
            var chain = try hgChain(hull_shift, plate_shift, &move, &diag);
            defer for (&chain) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&chain[0], &chain[1], &diag);
        }
        errdefer std.debug.print("the hull shifted ({e}, {e}, {e}), the plate shifted ({e}, {e}, {e}): {any}\n", .{ hull_shift[0], hull_shift[1], hull_shift[2], plate_shift[0], plate_shift[1], plate_shift[2], outcomes });
        try expectMovedAlike(&outcomes);
        // The find: every operation made
        if (hull_shift[1] == 0 and k == 0) for (outcomes[0]) |outcome| try testing.expect(outcome == .made);
        // The chain as drawn, mirrored as made or refused
        var chain = try hgChain(hull_shift, plate_shift, &MOVES[0], &diag);
        defer for (&chain) |*body| body.deinit();
        for (oracle.OPS) |op| {
            errdefer std.debug.print("the hull shifted ({e}, {e}, {e}), the plate shifted ({e}, {e}, {e}), the {t} mirrored\n", .{ hull_shift[0], hull_shift[1], hull_shift[2], plate_shift[0], plate_shift[1], plate_shift[2], op });
            const steps = [_]oracle.Step{ .{ .other = chain[3], .op = .@"union" }, .{ .other = chain[4], .op = .difference }, .{ .other = chain[1], .op = op } };
            var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &chain[0], &chain[1], op, .{}, &diag, null) catch |err| blk: {
                try oracle.clean(err);
                break :blk null;
            };
            defer if (made) |*body| body.deinit();
            if (made) |*result| {
                try oracle.expectMirrored(&chain[2], &steps, result, SOLID_REACH, &diag);
            } else try oracle.expectMirroredRefused(&chain[2], steps[0..2], &chain[1], op, &diag);
            diag.clear();
        }
    };
}

/// Find hg's chain (`HG_BOX` …), the hull shifted `hull_shift` more and the plate
/// `plate_shift` more, every solid moved by `move` first: the box ∪ the wall − the hull,
/// made and sound, and the plate; the box and the chain's other solids (the wall, the hull)
/// given for the chain mirrored. The caller frees all five.
fn hgChain(hull_shift: vec.Vec3, plate_shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![5]Body {
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, HG_GAP_XSECTS).?;
    var box_shape = try boxFrom(HG_BOX[0], HG_BOX[1], tol, diag);
    defer box_shape.deinit();
    const wall_gap: GapShape = .{ .kind = .wall, .at = HG_WALL_AT, .lo = HG_WALL_LO, .hi = HG_WALL_HI, .xsects = xsects };
    var wall_shape = try wall_gap.build(tol, diag);
    defer wall_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &HG_HULL, diag);
    defer hull_shape.deinit();
    const plate_gap: GapShape = .{ .kind = .plate, .at = HG_PLATE_AT, .lo = HG_PLATE_LO, .hi = HG_PLATE_HI, .xsects = xsects };
    var plate_shape = try plate_gap.build(tol, diag);
    defer plate_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&box_shape, vec.X3, 0, vec.ZERO3, HG_BOX_NUDGE, diag);
    count += 1;
    placed[1] = try placedAbout(&wall_shape, vec.Y3, HG_WALL_TURN, HG_WALL_MOVE, HG_WALL_NUDGE, diag);
    count += 1;
    placed[2] = try placedAbout(&hull_shape, vec.X3, 0, vec.ZERO3, vec.add(HG_HULL_NUDGE, hull_shift), diag);
    count += 1;
    placed[3] = try placedAbout(&plate_shape, vec.Z3, std.math.pi, HG_PLATE_MOVE, vec.add(HG_PLATE_NUDGE, plate_shift), diag);
    count += 1;
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    const cut = try solid_boolean.tests.sound(&joined, &moved[2], .difference);
    return .{ cut, moved[3], moved[0], moved[1], moved[2] };
}

test "Fuzz solids: a vertex the paves put on an edge of a face is on that face by record, not by its height over the face's plane, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find gb on 42ba0dd6 (run 317490): hull ∪ plate ∪ wall. The
    // plate's top front edge lies on the hull's face at 45°, the two touching along it, and
    // the union's corner of the plate 9.9e-5 off the hull's face's plane. The wall's thin
    // side lies in one plane with the plate's end, its bottom edge 4e-4 under that corner,
    // across the plate's upright corner edge and the hull's edge from the corner: one merged
    // vertex on both, a pave of each, 2.5e-4 from the hull's edge and 3.5e-4 from its face's
    // plane, the hull's edge 9.9e-5 off that plane at the corner. The feature-size rule
    // measured the vertex against the hull's face's plane, found it off the face, and let
    // two faces of the union come within reach of one vertex away from where they meet; the
    // hull's face's section with the wall then cut the wall's face across the plate's end,
    // which the end's imprint did not (`imprint_unmatched`). A vertex on a face's edge is
    // on the face by the paves' record (`Filler.faceVerdict`). The wall lifted by each of
    // `GB_WALL_LIFTS`, the step moved by each of the moves, every operation either way
    // round through the solids oracles, turned and mirrored as in place
    const moves = MOVES;
    const zone = tolerance.Tolerance.fromZone(GB_ZONE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GB_HULL, &diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, null, vec.ZERO3, GB_HULL_NUDGE, &diag);
    defer hull_body.deinit();
    var plate_shape = try boxFrom(GB_PLATE[0], GB_PLATE[1], zone, &diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, GB_PLATE_SCALE, vec.ZERO3, GB_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var joined = try solid_boolean.tests.sound(&hull_body, &plate, .@"union");
    defer joined.deinit();
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GB_WALL_XSECTS).?;
    const wall_gap: GapShape = .{ .kind = .wall, .at = GB_WALL_AT, .lo = GB_WALL_LO, .hi = GB_WALL_HI, .xsects = xsects };
    var wall_shape = try wall_gap.build(zone, &diag);
    defer wall_shape.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    for (GB_WALL_LIFTS) |lift| {
        const place = Affine.translate(vec.add(GB_WALL_NUDGE, .{ 0, 0, lift })).compose(&Affine.translate(GB_WALL_MOVE).compose(&Affine.rotateAbout(middle, vec.Y3, GB_WALL_TURN)));
        var wall = try transform.transform(talloc.allocator(), &wall_shape, &place, .{}, &diag);
        defer wall.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var a = try transform.transform(talloc.allocator(), &joined, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &wall, &move, .{}, &diag);
            defer b.deinit();
            errdefer std.debug.print("the wall lifted {e} more, move {d}\n", .{ lift, m });
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
        }
        // Turned and mirrored in place as in place; far out, mirrored as not
        for (outcomes[1..], 1..) |outcome, m| {
            errdefer std.debug.print("the wall lifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ lift, m, outcome, outcomes[test_moves.of(m).base] });
            try testing.expectEqualDeep(outcomes[test_moves.of(m).base], outcome);
        }
    }
}

/// The step of `a` and `b` either way round (`expectStepWith`), the union and the
/// intersection decided alike both ways: refused for the same finding or made with the
/// same counts. The outcomes of `a` with `b`, by `oracle.OPS`.
fn expectStepEitherWay(a: *const Body, b: *const Body, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    var outcomes: [oracle.OPS.len]BooleanOutcome = undefined;
    for (oracle.OPS, &outcomes) |op, *outcome| {
        const forward = try booleanOutcome(a, b, op);
        outcome.* = forward;
        if (op == .difference) continue;
        const swapped = try booleanOutcome(b, a, op);
        errdefer std.debug.print("the {t}: {any}, the other way round {any}\n", .{ op, forward, swapped });
        try testing.expectEqual(std.meta.activeTag(forward), std.meta.activeTag(swapped));
        if (forward == .made) try testing.expectEqual(forward.made, swapped.made);
    }
    try expectStepWith(a, b, diag);
    try expectStepWith(b, a, diag);
    return outcomes;
}

/// `shape` placed as the solids fuzzer places a solid (`generatedBody`): turned `turn` about
/// z through the grid's middle, scaled by `scale`, moved by `move`, then nudged by `nudge`,
/// one map composed in that order.
fn euPlaced(shape: *const Body, turn: f64, scale: ?vec.Vec3, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.translate(vec.ZERO3);
    if (turn != 0) place = Affine.rotateAbout(middle, vec.Z3, turn).compose(&place);
    if (scale) |by| place = Affine.scaleBy(by).compose(&place);
    place = Affine.translate(move).compose(&place);
    place = Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), shape, &place, .{}, diag);
}

/// The solids fuzzer's wall (`GapShape.wall`) of find eu at the tests' tolerance.
fn euWall(at: vec.Vec3, lo: vec.Vec3, hi: vec.Vec3, xsects: f64, diag: *Diagnostics) !Body {
    const index = std.mem.indexOfScalar(f64, &GAP_XSECTS, xsects).?;
    const shape: GapShape = .{ .kind = .wall, .at = at, .lo = lo, .hi = hi, .xsects = index };
    return shape.build(tol, diag);
}

/// Find fm's operands (`FM_HULL` …): the union of the hull nudged `hull_nudge` and the
/// first box, its bottom `piece` under the cut's top, then the cut, both moved by `move`.
fn fmOperands(hull_nudge: vec.Vec3, piece: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FM_HULL, diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, std.math.pi, null, FM_HULL_MOVE, hull_nudge, diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(FM_BOX[0], FM_BOX[1], tol, diag);
    defer box_shape.deinit();
    var box = try euPlaced(&box_shape, 0, FM_BOX_SCALE, FM_BOX_MOVE, vec.add(FM_BOX_NUDGE, .{ 0, 0, -piece }), diag);
    defer box.deinit();
    var joined = try solid_boolean.tests.sound(&hull_body, &box, .@"union");
    defer joined.deinit();
    var cut_shape = try boxFrom(FM_CUT[0], FM_CUT[1], tol, diag);
    defer cut_shape.deinit();
    var cut = try euPlaced(&cut_shape, 0, null, FM_CUT_MOVE, FM_CUT_NUDGE, diag);
    defer cut.deinit();
    var a = try transform.transform(talloc.allocator(), &joined, move, .{}, diag);
    errdefer a.deinit();
    const b = try transform.transform(talloc.allocator(), &cut, move, .{}, diag);
    return .{ a, b };
}

test "Fuzz solids: a strip of a face along its edge with a face of its own operand, the tolerance to rounding tall, is not refused as lying on that face, mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fy on 42ba0dd6 (run 17595), as the fuzzer drew it:
    // box ∩ box ∩ box. The last step keeps a strip of the first two's side at x = 3, from
    // its bottom edge up to the third box's top, the tolerance and 5.7e-14 over the
    // bottom's plane (the band at the model's size). The side's normal is 1.2e-16 off
    // square to the bottom's (the half turn), so the two faces face apart to rounding, and
    // the strip was asked whether it lies on the bottom (`pipeline.lyingOn`): its top
    // corners at the reach of the plane to rounding refused it (`at_tolerance`), though
    // its sample lay on the bottom's boundary, so it lay over no inside point of it either
    // way. The other way round the third box's side is the region's copy kept, square to
    // its faces to the last bit, and the intersection was made. The corners refuse at
    // their band only where the sample is over the face: made alike. The third box lifted
    // by each of `FY_THIRD_LIFTS`, the chain moved whole by each of the moves (the first
    // step made of the moved solids), the last step's union and intersection decided
    // alike either way round, every operation through the solids oracles
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var first_shape = try boxFrom(FY_FIRST[0], FY_FIRST[1], tol, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, null, FY_FIRST_MOVE, FY_FIRST_NUDGE, &diag);
    defer first.deinit();
    var second_shape = try boxFrom(FY_SECOND[0], FY_SECOND[1], tol, &diag);
    defer second_shape.deinit();
    var second_place = Affine.rotateAbout(middle, vec.Y3, std.math.pi);
    second_place = Affine.translate(FY_SECOND_MOVE).compose(&second_place);
    second_place = Affine.translate(FY_SECOND_NUDGE).compose(&second_place);
    var second = try transform.transform(talloc.allocator(), &second_shape, &second_place, .{}, &diag);
    defer second.deinit();
    // The first step moved whole (made of the moved solids, numbered as the move has them)
    var meets: [moves.len]Body = undefined;
    var built: usize = 0;
    defer for (meets[0..built]) |*body| body.deinit();
    for (moves) |move| {
        var a = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
        defer a.deinit();
        var b = try transform.transform(talloc.allocator(), &second, &move, .{}, &diag);
        defer b.deinit();
        meets[built] = try solid_boolean.tests.sound(&a, &b, .intersection);
        built += 1;
    }
    var third_shape = try boxFrom(FY_THIRD[0], FY_THIRD[1], tol, &diag);
    defer third_shape.deinit();
    for (FY_THIRD_LIFTS) |lift| {
        var third = try euPlaced(&third_shape, 0, null, vec.ZERO3, vec.add(FY_THIRD_NUDGE, .{ 0, 0, lift }), &diag);
        defer third.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var c = try transform.transform(talloc.allocator(), &third, &move, .{}, &diag);
            defer c.deinit();
            errdefer std.debug.print("the third box lifted {e}, move {d}\n", .{ lift, m });
            outcomes[m] = try expectStepEitherWay(&meets[m], &c, &diag);
        }
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned, each
        // operation as in place or refused, a distance at the band's edge rounded into it
        // (D27, as `oracle.expectMovedWhole` allows a step moved whole)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the third box lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ lift, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                for (outcome, unmirrored) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    }
}

test "Fuzz solids: a corner on an edge whose end a merge moved off its line, its foot within the tolerance of the edge's other end along the line, is refused in the paves, never left for the checker" {
    talloc.begin();
    defer talloc.end();
    // Find fm as drawn: the first box's corner was put on the cut's edge by the gap of the
    // edge's lower end (the cut's corner merged with the hull's), its foot 2e-5 − 5.7e-14
    // under the edge's top end along the edge's line, which is what the piece's range and
    // the checker measure, and 2e-5 + 4e-11 along the segment between the edge's merged
    // ends, which the strip test measured: a pave, its piece too short for the checker,
    // the union NotValid either way round (simplify does not collapse an edge at a corner
    // of another solid touching there). By the line the corner is in the end's strip:
    // refused `edge_too_short` (`TooSmallEdge`), as with the box's bottom a hair lower
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try fmOperands(FM_HULL_NUDGES[0], FM_PIECES[0], &Affine.translate(vec.ZERO3), &diag);
    defer for (&operands) |*body| body.deinit();
    for (oracle.OPS) |op| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("the {t}, swapped {}\n", .{ op, swapped });
        const outcome = if (swapped) try booleanOutcome(&operands[1], &operands[0], op) else try booleanOutcome(&operands[0], &operands[1], op);
        try testing.expectEqual(BooleanOutcome{ .refused = .edge_too_short }, outcome);
    };
}

test "Fuzz solids: a corner's foot along an edge whose end a merge moved is in the end's strip by the edge's line, about the tolerance, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find fm's family: the hull nudged by each of `FM_HULL_NUDGES` (the cut's lower
    // corner merged with the hull's leaning the edge more or less), the first box's corner
    // each of `FM_PIECES` under the cut's top along the edge, the chain moved by each of
    // the moves; every step decided alike either way round through the solids oracles,
    // mirrored as not, turned as in place or refused (a distance rounded into D27's band)
    const moves = MOVES;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (FM_HULL_NUDGES) |hull_nudge| for (FM_PIECES) |piece| {
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            var operands = try fmOperands(hull_nudge, piece, &move, &diag);
            defer for (&operands) |*body| body.deinit();
            errdefer std.debug.print("the hull nudged {any}, the piece {e}, move {d}\n", .{ hull_nudge, piece, m });
            outcomes[m] = try expectStepEitherWay(&operands[0], &operands[1], &diag);
        }
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[test_moves.of(m).base];
            errdefer std.debug.print("the hull nudged {any}, the piece {e}, move {d}: {any}, unmoved or near {any}\n", .{ hull_nudge, piece, m, outcome, unmirrored });
            if (test_moves.of(m).turned) {
                if (std.meta.eql(outcome, unmirrored)) continue;
                for (outcome) |op| try testing.expect(op == .refused);
            } else try testing.expectEqualDeep(unmirrored, outcome);
        }
    };
}

test "Fuzz solids: a box's edge crossing a union's face at the band's edge past its corner is decided alike mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find er on 621b9ee0, as the fuzzer drew it: (plate ∪ hull) ∩
    // box, the box nudged the intersection tolerance and one band of D27's, its edge
    // crossing the hull's bottom that far past the hull's corner. In place the union was
    // refused `at_tolerance` (2e-5 and 7.074e-14 against a band of 7.105e-14) and mirrored
    // it was made (7.119e-14): the distance ran to the end of the hull's edge evaluated on
    // its line, and the mirror's line, renormalized by `transform`, had its end 1 ulp
    // nearer the mirror image of the corner. Under a similarity a line maps by the factor
    // (`geometry/transform.zig`). The box nudged by `ER_BANDS` about the find's, moved by
    // each of `ER_MOVES`, mirrored in x, y and z or not (`test_moves.MIRRORS`), all three
    // operations either way round: each mirror's outcome the original's
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const half = ER_PLATE_XSECTS * tol.xsect / 2;
    var plate_shape = try boxFrom(.{ ER_PLATE[0][0], ER_PLATE[0][1], ER_PLATE[0][2] - half }, .{ ER_PLATE[1][0], ER_PLATE[1][1], ER_PLATE[1][2] + half }, tol, &diag);
    defer plate_shape.deinit();
    var plate = try transform.transform(talloc.allocator(), &plate_shape, &Affine.translate(ER_PLATE_MOVE), .{}, &diag);
    defer plate.deinit();
    var er_hull = try solid_hull.hull(talloc.allocator(), tol, &ER_HULL, &diag);
    defer er_hull.deinit();
    var box_shape = try boxFrom(ER_BOX[0], ER_BOX[1], tol, &diag);
    defer box_shape.deinit();
    for (ER_BANDS) |bands| {
        const nudge: vec.Vec3 = .{ 0, tol.xsect + bands * ER_BAND, 0 };
        var box = try transform.transform(talloc.allocator(), &box_shape, &Affine.translate(nudge).compose(&Affine.translate(ER_BOX_MOVE)), .{}, &diag);
        defer box.deinit();
        for (ER_MOVES, 0..) |m, mi| {
            const move = Affine.translate(m.shift).compose(&Affine.rotate(vec.normalized(m.axis).?, m.angle));
            var outcomes: [test_moves.MIRRORS.len][3][2]BooleanOutcome = undefined;
            for (test_moves.MIRRORS, 0..) |mirror, side| {
                const mirrored = side != 0;
                const place = if (mirrored) mirror.compose(&move) else move;
                var operands: [3]Body = undefined;
                var built: usize = 0;
                defer for (operands[0..built]) |*body| body.deinit();
                for ([_]*const Body{ &plate, &er_hull, &box }) |body| {
                    // In place, the bodies as drawn (a move, even the identity, maps them)
                    operands[built] = if (mi == 0 and !mirrored) try body.clone(talloc.allocator()) else try transform.transform(talloc.allocator(), body, &place, .{}, &diag);
                    built += 1;
                }
                var joined = try solid_boolean.pipeline.boolean(talloc.allocator(), &operands[0], &operands[1], .@"union", .{}, &diag, null);
                defer joined.deinit();
                for (oracle.OPS, 0..) |op, o| {
                    outcomes[side][o] = .{ try booleanOutcome(&joined, &operands[2], op), try booleanOutcome(&operands[2], &joined, op) };
                }
            }
            for (outcomes[1..], 1..) |mirrored, side| {
                errdefer std.debug.print("the box nudged {d} bands past the tolerance, move {d}: {any} mirror {d} {any}\n", .{ bands, mi, outcomes[0], side, mirrored });
                for (outcomes[0], mirrored) |plain, mirror| for (plain, mirror) |x, y| try testing.expect(std.meta.eql(x, y));
            }
        }
    }
}

test "Fuzz solids: a copy of a face's edge where two solids touch along it lies on the face's boundary by record, the chain moved whole, mirrored and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find es on 621b9ee0, as the fuzzer drew it, at mixed zones: (box
    // - plate) ∪ plate ∪ box. The last union keeps two solids touching along a line, one
    // edge for each there, both on one line record, their vertices the intersection
    // tolerance and their gaps less a band off it (D28's cover). Moved whole (turned 1e-6,
    // shifted), the overlap rules measured the middle of the one solid's edge against the
    // other's face, whose own edge it copies: 2.1470910558559392e-4 against its reach
    // 2.147091056564305e-4 (2e-4 and the ends' gap), the tolerance to rounding, refused
    // `at_tolerance`. A piece between the two ends of one of a face's straight edges is on
    // its boundary by record (`VertexOf.endsAnEdgeOf`), as a vertex of the face is (eh).
    // The gap plate nudged by `ES_BANDS`, the chain moved by `ES_MOVES`, mirrored in x, y
    // and z or not (`test_moves.MIRRORS`),
    // each union either way round: every step made sound (the overlap rules too) or
    // refused by design
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const coarse = tolerance.Tolerance.fromZone(ES_COARSE);
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    const half = ES_GAP_XSECTS * coarse.xsect / 2;
    var shapes = [4]Body{
        try boxFrom(ES_BOX[0], ES_BOX[1], tol, &diag),
        try boxFrom(ES_PLATE[0], ES_PLATE[1], coarse, &diag),
        try boxFrom(.{ ES_GAP[0][0], ES_GAP[0][1], ES_GAP[0][2] - half }, .{ ES_GAP[1][0], ES_GAP[1][1], ES_GAP[1][2] + half }, coarse, &diag),
        try boxFrom(ES_LAST[0], ES_LAST[1], tol, &diag),
    };
    defer for (&shapes) |*body| body.deinit();
    for (ES_BANDS) |bands| {
        const places = [4]Affine{
            Affine.translate(ES_BOX_NUDGE),
            Affine.translate(ES_PLATE_NUDGE).compose(&Affine.translate(ES_PLATE_MOVE)),
            Affine.translate(.{ ES_GAP_NUDGE[0], ES_GAP_NUDGE[1] + bands * ES_BAND, ES_GAP_NUDGE[2] }),
            Affine.translate(ES_LAST_NUDGE).compose(&Affine.translate(ES_LAST_MOVE).compose(&Affine.rotateAbout(middle, vec.X3, ES_LAST_TURN))),
        };
        var drawn: [4]Body = undefined;
        var built: usize = 0;
        defer for (drawn[0..built]) |*body| body.deinit();
        for (&shapes, places) |*shape, place| {
            drawn[built] = try transform.transform(talloc.allocator(), shape, &place, .{}, &diag);
            built += 1;
        }
        for (ES_MOVES, 0..) |m, mi| for (test_moves.MIRRORS, 0..) |mirror, side| for ([_]bool{ false, true }) |swapped| {
            const mirrored = side != 0;
            errdefer std.debug.print("the gap plate nudged {d} bands, move {d}, mirror {d}, swapped {}\n", .{ bands, mi, side, swapped });
            const turn = Affine.translate(m.shift).compose(&Affine.rotate(vec.normalized(m.axis).?, m.angle));
            const move = if (mirrored) mirror.compose(&turn) else turn;
            var operands: [4]Body = undefined;
            var moved: usize = 0;
            defer for (operands[0..moved]) |*body| body.deinit();
            for (&drawn) |*body| {
                operands[moved] = if (mi == 0 and !mirrored) try body.clone(talloc.allocator()) else try transform.transform(talloc.allocator(), body, &move, .{}, &diag);
                moved += 1;
            }
            var current = try operands[0].clone(talloc.allocator());
            defer current.deinit();
            for ([_]solid_boolean.pipeline.Op{ .difference, .@"union", .@"union" }, operands[1..]) |op, *other| {
                const either = op != .difference and swapped;
                var next = (if (either) solid_boolean.pipeline.boolean(talloc.allocator(), other, &current, op, .{}, &diag, null) else solid_boolean.pipeline.boolean(talloc.allocator(), &current, other, op, .{}, &diag, null)) catch |err| {
                    try oracle.clean(err);
                    break;
                };
                errdefer next.deinit();
                try expectSolid(&next, &diag);
                current.deinit();
                current = next;
            }
        };
    }
}

test "Fuzz solids: a gap between the two ends of a face's own edge lies on its boundary by record, the edge on its line the tolerance off their chord, the chain moved whole, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find fw on e40838c9 (run 302556), as the fuzzer drew it:
    // box ∪ hull ∪ box − box. The difference's edge between two merged vertices (the hull's
    // front and the second box's, 1e-5 apart, at y = 1.5e-5) lies on the cutter's line at
    // y = -5e-6, the tolerance less 2.8e-14 off the chord its ends span. The overlap rules
    // cut the two faces of that edge into gaps between their marks and placed each gap's
    // middle in both faces measured: on the boundary in place, at it to rounding moved whole
    // (turned at the angular band's edge, 2.2e3 out: 2e-5 and 2e-13 against a band of
    // 3e-11), refused `at_tolerance` on a result the boolean made. The middle of a segment
    // between the two ends of a face's straight edge is that edge, on the face's boundary by
    // record (`planar_faces.placeAt`), as the pieces' rule already took it (es). The cutter
    // shifted by each of `FW_CUT_SHIFTS` in y, the chain moved whole by each of the moves,
    // every operation of the last step either way round through the solids oracles; the
    // difference made in place moved by each move; the last step's operands mirrored as
    // not, turned as not or refused
    const moves = MOVES ++ [_]Affine{Affine.translate(FW_MOVE_SHIFT).compose(&Affine.rotate(vec.Z3, FW_MOVE_TURN))};
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first_shape = try boxFrom(FW_FIRST[0], FW_FIRST[1], tol, &diag);
    defer first_shape.deinit();
    var first = try euPlaced(&first_shape, 0, FW_FIRST_SCALE, FW_FIRST_MOVE, FW_FIRST_NUDGE, &diag);
    defer first.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &FW_HULL, &diag);
    defer hull_shape.deinit();
    var second_shape = try boxFrom(FW_SECOND[0], FW_SECOND[1], tol, &diag);
    defer second_shape.deinit();
    var cut_shape = try boxFrom(FW_CUT[0], FW_CUT[1], tol, &diag);
    defer cut_shape.deinit();
    for (FW_CUT_SHIFTS) |shift| {
        var steps = [_]oracle.Step{
            .{ .other = try euPlaced(&hull_shape, 0, null, FW_HULL_MOVE, FW_HULL_NUDGE, &diag), .op = .@"union" },
            .{ .other = try euPlaced(&second_shape, 0, null, vec.ZERO3, FW_SECOND_NUDGE, &diag), .op = .@"union" },
            .{ .other = try euPlaced(&cut_shape, 0, null, vec.ZERO3, vec.add(FW_CUT_NUDGE, .{ 0, shift, 0 }), &diag), .op = .difference },
        };
        defer for (&steps) |*step| step.other.deinit();
        var joined = try solid_boolean.tests.sound(&first, &steps[0].other, steps[0].op);
        defer joined.deinit();
        var before_last = try solid_boolean.tests.sound(&joined, &steps[1].other, steps[1].op);
        defer before_last.deinit();
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &before_last, &steps[2].other, steps[2].op, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the cutter shifted {e} in y, move {d}\n", .{ shift, m });
            var a = try transform.transform(talloc.allocator(), &before_last, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &steps[2].other, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
            if (made) |*result| {
                if (try resultMoved(result, &move, &diag)) |moved| {
                    var body = moved;
                    defer body.deinit();
                    try oracle.expectMovedSolid(&body);
                }
                // The chain again, moved whole (a mirror is `expectMirrored`'s)
                if (m != 0 and !test_moves.of(m).mirrored) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
            }
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused (D27: a refusal may move by
        // the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the cutter shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    }
}

test "Fuzz solids: a short edge's line taken for a run holds the run's other vertices only past its ends' rounding times the lever, the chain moved whole, turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find gg on 59ce02d1 (run 125756), as the fuzzer drew it: plate ∪
    // plate ∪ plate with a gap ∪ hull (the second plate, on the first's top far from the
    // rest, left out). The union's face at the first plate's end holds a chain of three
    // edges: the hull's section from its vertex down to the thin plate's top corner, the
    // plate's upright edge 4.2e-4 long, the section from its bottom corner on down. The
    // hull's sections lie the tolerance less 7e-13 beside the plate's edge, and each edge is
    // on its own line, a section's the line through its merged ends. Simplify joined the
    // chain into one edge on the plate's edge's line (`hold`, D28), which held the hull's
    // vertices 0.5 away within the tolerance in place; moved whole (a quarter turn, 2.2e3
    // out) that line, through two ends 4.2e-4 apart, turned 3.7e-10 rad and held one of
    // them 8e-11 beyond the tolerance against a band of 2.8e-11: two edges, a vertex more.
    // A line is known where its record puts vertices on it, and off them to their rounding
    // times the lever (`simplify.Known`): refused alike (`at_tolerance`) where the count
    // hangs on it. The hull shifted by each of `GG_HULL_SHIFTS` in y, the chain moved whole
    // by each of the moves (the first step made of the moved solids), the last step's
    // operations either way round through the solids oracles; mirrored as not, turned as
    // not or refused
    const moves = MOVES ++ [_]Affine{Affine.translate(GG_MOVE_SHIFT).compose(&Affine.rotate(vec.normalized(GG_MOVE_AXIS).?, std.math.pi / 2.0))};
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const wide = tolerance.Tolerance.fromZone(GG_ZONE);
    var first_shape = try boxFrom(GG_FIRST[0], GG_FIRST[1], wide, &diag);
    defer first_shape.deinit();
    var first = try placedAbout(&first_shape, vec.Z3, 0, vec.ZERO3, GG_FIRST_NUDGE, &diag);
    defer first.deinit();
    const gap: GapShape = .{ .kind = .plate, .at = GG_GAP_AT, .lo = GG_GAP_LO, .hi = GG_GAP_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GG_GAP_XSECTS).? };
    var gap_shape = try gap.build(wide, &diag);
    defer gap_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GG_HULL, &diag);
    defer hull_shape.deinit();
    for (GG_HULL_SHIFTS) |shift| {
        var steps = [_]oracle.Step{
            .{ .other = try placedAbout(&gap_shape, vec.Z3, 0, vec.ZERO3, GG_GAP_NUDGE, &diag), .op = .@"union" },
            .{ .other = try placedAbout(&hull_shape, vec.Z3, 0, vec.ZERO3, vec.add(GG_HULL_NUDGE, .{ 0, shift, 0 }), &diag), .op = .@"union" },
        };
        defer for (&steps) |*step| step.other.deinit();
        var joined = try solid_boolean.tests.sound(&first, &steps[0].other, steps[0].op);
        defer joined.deinit();
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &steps[1].other, steps[1].op, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted {e} in y, move {d}\n", .{ shift, m });
            var moved_first = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
            defer moved_first.deinit();
            var moved_gap = try transform.transform(talloc.allocator(), &steps[0].other, &move, .{}, &diag);
            defer moved_gap.deinit();
            var a = try solid_boolean.tests.sound(&moved_first, &moved_gap, .@"union");
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &steps[1].other, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
            if (made) |*result| {
                if (try resultMoved(result, &move, &diag)) |moved| {
                    var body = moved;
                    defer body.deinit();
                    try oracle.expectMovedSolid(&body);
                }
                // The chain again, moved whole (a mirror is `expectMirrored`'s)
                if (m != 0 and !test_moves.of(m).mirrored) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
            }
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        errdefer std.debug.print("the hull shifted {e} in y\n", .{shift});
        try expectMovedAlike(outcomes[0..MOVES.len]);
        // The find's move, each operation made in place made alike or refused
        for (outcomes[MOVES.len], outcomes[0]) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
    }
}

/// A boolean's outcome: the counts made, or the code refused.
const BooleanOutcome = union(enum) { made: Body.Counts, refused: diagnostics.Code };

/// The outcome of `a` op `b` as `booleanOutcome` gives it, a made result sound
/// (`oracle.expectSolid`).
fn soundOutcome(a: *const Body, b: *const Body, op: solid_boolean.pipeline.Op) !BooleanOutcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| {
        try oracle.clean(err);
        return .{ .refused = diag.first().?.code };
    };
    defer result.deinit();
    try oracle.expectSolid(&result, &diag);
    return .{ .made = result.counts() };
}

fn booleanOutcome(a: *const Body, b: *const Body, op: solid_boolean.pipeline.Op) !BooleanOutcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, op, .{}, &diag, null) catch |err| {
        try oracle.clean(err);
        return .{ .refused = diag.first().?.code };
    };
    defer result.deinit();
    return .{ .made = result.counts() };
}

/// The step of `a` and `b` as the solids chains take it: the three operations made, each
/// sound and its report fitting it, then the identities, membership, the material an
/// empty intersection or difference must not lose and the operands the other way round
/// (`oracle.expectStep`); or one refused by design (`oracle.clean`).
fn expectStepWith(a: *const Body, b: *const Body, diag: *Diagnostics) !void {
    var results: [3]Body = undefined;
    var shifts: [3]f64 = undefined;
    var gaps: [3]f64 = undefined;
    var made: usize = 0;
    defer for (results[0..made]) |*r| r.deinit();
    for (oracle.OPS) |op| {
        var report = solid_boolean.pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        results[made] = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, op, .{}, diag, &report) catch |err| return oracle.clean(err);
        made += 1;
        shifts[made - 1] = report.shift;
        gaps[made - 1] = report.max_gap;
        try expectSolid(&results[made - 1], diag);
        try solid_boolean.tests.expectReportFits(&report, a, b, &results[made - 1], op);
    }
    try oracle.expectStep(a, b, &results, shifts, gaps, diag);
}

/// `probe` classified in `solid` as the section at its height holds it, unless on the
/// boundary or where the solid knows a face only so far (`knownNear`); a refusal as
/// `expectSliced`'s.
fn expectProbeSliced(solid: *const Body, probe: vec.Vec3, diag: *Diagnostics) !void {
    var index = try solid_query.FaceIndex.build(talloc.allocator(), solid, diag);
    defer index.deinit(talloc.allocator());
    const place = solid_query.point_in_body.classify(talloc.allocator(), solid, &index, probe, .{}, diag) catch |err| return oracle.clean(err);
    if (place == .boundary) return;
    var cut = section.slice(talloc.allocator(), solid, probe[2], .{}, diag) catch |err| return oracle.clean(err);
    defer cut.deinit();
    if ((place == .inside) == try query.contains(&cut, .{ probe[0], probe[1] }, 0, diag)) return;
    errdefer std.debug.print("the probe {any}: the solid says {t}, the section the other\n", .{ probe, place });
    try testing.expect(try oracle.knownNear(solid, probe, diag));
}

/// `op` of `operands` either way round: refused alike both ways for the same finding (a
/// refusal by design: `oracle.clean`), or made sound both ways, its features as far off a
/// face as `off` at least (`oracle.knownTo`: an offset by design, of an edge off a face it
/// bounds), and sliced as it holds itself.
fn expectSlicedEitherWay(operands: *const [2]Body, op: solid_boolean.pipeline.Op, off: f64) !void {
    var refused: [2]?diagnostics.Code = .{ null, null };
    for ([2][2]*const Body{ .{ &operands[0], &operands[1] }, .{ &operands[1], &operands[0] } }, &refused) |pair, *code| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var made = solid_boolean.pipeline.boolean(talloc.allocator(), pair[0], pair[1], op, .{}, &diag, null) catch |err| {
            try oracle.clean(err);
            code.* = diag.first().?.code;
            continue;
        };
        made.deinit();
        var result = try solid_boolean.tests.sound(pair[0], pair[1], op);
        defer result.deinit();
        try testing.expect(oracle.knownTo(&result) >= off - EI_OFFSET_CLOSE);
        try expectSliced(&result, &diag);
    }
    try testing.expectEqual(refused[0], refused[1]);
}

/// A plate `xsects` intersection tolerances thick about the height of `across` (its corners
/// in x and y), nudged `nudge`, turned `quarter` quarter turns about z through the origin,
/// mirrored in x or not and shifted `shift` (exact: `degeneracy.tieMove`).
fn exactPlate(across: [2]vec.Vec3, xsects: f64, nudge: vec.Vec3, quarter: usize, mirrored: bool, shift: vec.Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const half = xsects * tol.xsect / 2;
    const drawn = [2]vec.Vec3{ vec.add(.{ across[0][0], across[0][1], across[0][2] - half }, nudge), vec.add(.{ across[1][0], across[1][1], across[1][2] + half }, nudge) };
    const corners = [2]vec.Vec3{ vec.add(degeneracy.tieMove(drawn[0], quarter, mirrored), shift), vec.add(degeneracy.tieMove(drawn[1], quarter, mirrored), shift) };
    var lo: vec.Vec3 = undefined;
    var hi: vec.Vec3 = undefined;
    for (0..3) |k| {
        lo[k] = @min(corners[0][k], corners[1][k]);
        hi[k] = @max(corners[0][k], corners[1][k]);
    }
    return boxFrom(lo, hi, tol, &diag);
}

/// The plate and the hull of find ei, the plate's corner `off_face` off the hull's face (the
/// plate moved along y: the face is at 45° to it there), both turned `quarter` quarter
/// turns about z through the origin, mirrored in x or not, and shifted `shift`, built from
/// their placed corners and points.
fn cornerOnFaceOperands(off_face: f64, quarter: usize, mirrored: bool, shift: vec.Vec3) ![2]Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try exactPlate(EI_PLATE, EI_PLATE_XSECTS, .{ EI_PLATE_MOVE[0], EI_PLATE_Y_AT_FACE - off_face * std.math.sqrt2, EI_PLATE_MOVE[2] }, quarter, mirrored, shift);
    errdefer plate.deinit();
    var points: [EI_HULL.len]vec.Vec3 = undefined;
    for (EI_HULL, &points) |q, *moved| moved.* = vec.add(degeneracy.tieMove(vec.add(q, EI_HULL_NUDGE), quarter, mirrored), shift);
    return .{ plate, try solid_hull.hull(talloc.allocator(), tol, &points, &diag) };
}

test "Fuzz solids: a fragment's sample the tolerance clear of a thin wall's edges on both sides is classified by rays clear of them by the zone, the chain mirrored, moved whole, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find gf on 59ce02d1 (run 71685): hull ∪ plate ∪ wall − box. The
    // box's top lies in the plane of the plate's bottom (z = 3.0002) and its side inside the
    // wall, 4.2e-4 thick (2.1 tolerances), so a strip of the top 3.6e-4 wide lies inside
    // the union, between the two edges where the wall's sides meet the plate's bottom. The
    // strip's first rays take samples clear of the union by the intersection tolerance;
    // mirrored, one sample lay the tolerance clear of one edge to rounding (2e-4 + 2e-15)
    // and 1.1 tolerances clear of the other, and a ray passing within the classification's
    // band of an edge said nothing: every ray toward the first edge did, and toward the
    // second all but those within 25° of the wall's plane, so none of the table's 12
    // directions kept clear (`limit_exceeded`); forward, one happened to. A ray passes an
    // edge at the body's zone (`raycast.edgePasses`), the crack's bound, the band saying
    // only where the point lies. The box shifted by each of `GF_BOX_SHIFTS` in x, the last
    // step moved by each of the moves, every operation either way round through the solids
    // oracles and none refused for its rays (most shifts were, in place too); the chain
    // mirrored and moved whole as made in place; mirrored as not, turned or moved as not
    // or refused
    const moves = MOVES ++ [_]Affine{Affine.translate(GF_MOVE_SHIFT).compose(&Affine.rotate(vec.normalized(GF_MOVE_AXIS).?, GF_MOVE_TURN))};
    const coarse = tolerance.Tolerance.fromZone(GF_COARSE);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &GF_HULL, &diag);
    defer hull_shape.deinit();
    var first = try euPlaced(&hull_shape, GF_HULL_TURN, GF_HULL_SCALE, GF_HULL_MOVE, GF_HULL_NUDGE, &diag);
    defer first.deinit();
    var plate_shape = try boxFrom(GF_PLATE[0], GF_PLATE[1], coarse, &diag);
    defer plate_shape.deinit();
    const xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, GF_WALL_XSECTS).?;
    const wall_gap: GapShape = .{ .kind = .wall, .at = GF_WALL_AT, .lo = GF_WALL_LO, .hi = GF_WALL_HI, .xsects = xsects };
    var wall_shape = try wall_gap.build(coarse, &diag);
    defer wall_shape.deinit();
    var box_shape = try boxFrom(GF_BOX[0], GF_BOX[1], tol, &diag);
    defer box_shape.deinit();
    var plate = try euPlaced(&plate_shape, GF_PLATE_TURN, null, GF_PLATE_MOVE, GF_PLATE_NUDGE, &diag);
    defer plate.deinit();
    var wall = try euPlaced(&wall_shape, 0, null, vec.ZERO3, GF_WALL_NUDGE, &diag);
    defer wall.deinit();
    var joined = try solid_boolean.tests.sound(&first, &plate, .@"union");
    defer joined.deinit();
    var walled = try solid_boolean.tests.sound(&joined, &wall, .@"union");
    defer walled.deinit();
    for (GF_BOX_SHIFTS) |shift| {
        var box = try euPlaced(&box_shape, 0, null, GF_BOX_MOVE, vec.add(GF_BOX_NUDGE, .{ shift, 0, 0 }), &diag);
        defer box.deinit();
        const steps = [_]oracle.Step{ .{ .other = plate, .op = .@"union" }, .{ .other = wall, .op = .@"union" }, .{ .other = box, .op = .difference } };
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &walled, &box, .difference, .{}, &diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the box shifted {e} in x, move {d}\n", .{ shift, m });
            var a = try transform.transform(talloc.allocator(), &walled, &move, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(talloc.allocator(), &box, &move, .{}, &diag);
            defer b.deinit();
            outcomes[m] = try expectStepEitherWay(&a, &b, &diag);
            // The chain again, moved whole (a mirror is `expectMirrored`'s)
            if (made) |*result| if (m != 0 and !test_moves.of(m).mirrored) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
        }
        errdefer std.debug.print("the box shifted {e} in x, the chain mirrored\n", .{shift});
        if (made) |*result| {
            try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        } else try oracle.expectMirroredRefused(&first, steps[0..2], &box, .difference, &diag);
        // No operation refused for its rays in any frame (a point the band leaves off the
        // boundary has rays clear of every edge by the zone); mirrored as not, in place and
        // far out (a mirror rounds nothing); turned or moved, each operation made in place
        // made alike or refused (D27: a refusal may move by the band, either way)
        for (outcomes, 0..) |outcome, m| for (outcome) |op| {
            errdefer std.debug.print("the box shifted {e} in x, move {d}: {any}\n", .{ shift, m, outcome });
            try testing.expect(!std.meta.eql(op, .{ .refused = .limit_exceeded }));
        };
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the box shifted {e} in x, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    }
}

test "Fuzz chains: a sheet whose corner is a rounding past the zone from an edge, moved far, is sound or refused by the overlap rule at the tolerance" {
    // Find ej: a sketch chain's result, a corner 3.95e-10 past the zone of another edge's
    // line, decided apart in place (D27's band 7.7e-14 there). Moved whole, turned π/4 and
    // shifted (2e6, -3e6), the corner read 3.76e-10 past it, within the band of 4.3e-8 at
    // that size: the overlap rule refused the moved result `at_tolerance`, by design (D27),
    // where the oracle asked it sound. Here a square's corners `EJ_PAST_ZONE` past the zone
    // from a neighbour's side, turned, mirrored and moved near and far: sound, or refused
    // so (`expectMovedSheet`); the find's corner moved as the find was is refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var refused: usize = 0;
    for (EJ_PAST_ZONE) |past| {
        const gap = tol.zone + past;
        const left = [_]Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
        const right = [_]Vec2{ .{ 1 + gap, 0.25 }, .{ 2, 0.25 }, .{ 2, 0.75 }, .{ 1 + gap, 0.75 } };
        var sheet_body = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &left, &right }, &diag);
        defer sheet_body.deinit();
        try expectSound(&sheet_body, &diag);
        for (EJ_TURNS) |angle| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (EJ_SHIFTS) |shift| {
            errdefer std.debug.print("{e} past the zone, turned {d}, mirror {d}, shifted {any}\n", .{ past, angle, side, shift });
            var move = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, angle));
            if (side != 0) move = move.compose(&mirror);
            var moved = (try resultMoved(&sheet_body, &move, &diag)) orelse continue;
            defer moved.deinit();
            try expectMovedSheet(&moved, &diag);
            overlap.check(talloc.allocator(), &moved, &diag) catch |err| {
                try testing.expectEqual(error.Degenerate, err);
                try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
                try testing.expect(shift[0] != 0);
                refused += 1;
            };
            diag.clear();
        };
    }
    // Some of the far moves of the find's corner, and none in place
    try testing.expect(refused > 0);
}

/// Find ib's operands (`IB_HULL` …), the hull shifted `shift` more in y and the plate
/// `lift` more in z, both moved by `move`.
fn ibOperands(shift: f64, lift: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IB_HULL, diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, 0, null, vec.ZERO3, vec.add(IB_HULL_NUDGE, .{ 0, shift, 0 }), diag);
    defer hull_body.deinit();
    const gap: GapShape = .{ .kind = .plate, .at = IB_PLATE_AT, .lo = IB_PLATE_LO, .hi = IB_PLATE_HI, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, IB_PLATE_XSECTS).? };
    var plate_shape = try gap.build(tol, diag);
    defer plate_shape.deinit();
    var plate = try euPlaced(&plate_shape, 0, null, vec.ZERO3, vec.add(IB_PLATE_NUDGE, .{ 0, 0, lift }), diag);
    defer plate.deinit();
    var a = try transform.transform(talloc.allocator(), &hull_body, move, .{}, diag);
    errdefer a.deinit();
    return .{ a, try transform.transform(talloc.allocator(), &plate, move, .{}, diag) };
}

test "Fuzz solids: a short edge where a solid touches a face along it collapses with the face's spur, a hull's corner a rounding inside a thin plate, joined as cut, the step moved whole, mirrored and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ib on b2ca647d (run 10266): hull ∪ plate, the hull's
    // lowest corner in the plate's middle plane, 2e-5 inside its side and 2.5e-5 under its
    // top. The paves merged the corners of the hull's section by the top, a triangle a
    // tolerance across, into two vertices 1.39e-5 apart: the hull above touched the top
    // along the edge between them, its copy a spur in the top's loop. Simplification
    // collapses an edge under the minimum feature size with its copies, but took none
    // that was a spur, and left this one: the union's own result had an edge too short,
    // `NotValid`, where the difference collapsed the hull's edge into its corner and the
    // intersection was empty. A spur copy leaves its loop as the edge collapses
    // (`simplify.collapsible`, `euler.kevMergeCopies`), OCCT's small edge removal taking
    // the edge out of every wire that uses it. The step either way round through the solids
    // oracles; the chain moved whole by the families' moves, and mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try ibOperands(0, 0, &MOVES[0], &diag);
    defer for (&operands) |*body| body.deinit();
    var result = try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
    defer result.deinit();
    try testing.expectEqual(@as(u32, 2), result.counts().shells);
    _ = try expectStepEitherWay(&operands[0], &operands[1], &diag);
    const steps = [_]oracle.Step{.{ .other = operands[1], .op = .@"union" }};
    for (MOVES[1..], 1..) |move, m| if (!test_moves.of(m).mirrored) {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&operands[0], &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    };
    try oracle.expectMirrored(&operands[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a short edge where a solid touches a face along it, the hull's corner nearer and farther from the plate's side and top, decided alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find ib's family: the hull shifted by each of `IB_HULL_SHIFTS` in y and the plate by
    // each of `IB_PLATE_LIFTS` in z, the step moved by each of the moves, every operation
    // either way round through the solids oracles; mirrored as not, in place and far out (a
    // mirror rounds nothing); turned or moved, each operation made in place made alike or
    // refused (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IB_HULL_SHIFTS) |shift| for (IB_PLATE_LIFTS) |lift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted {e} in y, the plate {e} in z, move {d}\n", .{ shift, lift, m });
            var operands = try ibOperands(shift, lift, &move, &diag);
            defer for (&operands) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&operands[0], &operands[1], &diag);
        }
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the hull shifted {e} in y, the plate {e} in z, move {d}: {any}, unmoved or near {any}\n", .{ shift, lift, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    };
}

/// Find id's operands (`ID_HULL` …), the hull shifted `shift` more in y and the box `slide`
/// more in x, both moved by `move`.
fn idOperands(shift: f64, slide: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &ID_HULL, diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, ID_HULL_TURN, ID_HULL_SCALE, ID_HULL_MOVE, vec.add(ID_HULL_NUDGE, .{ 0, shift, 0 }), diag);
    defer hull_body.deinit();
    var box_shape = try boxFrom(ID_BOX[0], ID_BOX[1], tol, diag);
    defer box_shape.deinit();
    var box = try euPlaced(&box_shape, std.math.pi / 2.0, null, vec.ZERO3, vec.add(ID_BOX_NUDGE, .{ slide, 0, 0 }), diag);
    defer box.deinit();
    var a = try transform.transform(talloc.allocator(), &hull_body, move, .{}, diag);
    errdefer a.deinit();
    return .{ a, try transform.transform(talloc.allocator(), &box, move, .{}, diag) };
}

test "Fuzz solids: a region two faces not in one plane hold alike to rounding keeps the copy of the inner plane, a hull's corner on a box's side, alike far out, mirrored and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find id on b2ca647d (run 110360): a chain's last step, the hull
    // ∪ the box, the hull's corner on the box's side 2.5e-5 behind its front, the hull's
    // face there 0.057 rad off the side. Between the front and the corner the two faces
    // shared a triangle 1e-4 by 2.5e-5, each fragment the other's twin, its corners merged
    // midway between the two planes: held 7.060e-7 and 7.049e-7 off them, the side the
    // closer. In place the side's copy was kept and merged into the rest of the side; moved
    // whole 3e5 out (D27's band there 4e-9) the two were a tie, which the tie rule broke
    // by the operands' order, the hull's copy, a face of its own and a vertex more (and the
    // other way round, the box's). Tied to the rounding at the largest coordinate
    // (`canonical.tieToRounding`) wherever the step lies, broken by the inner plane at the
    // region's centroid (`classify.represents`), the side's copy everywhere. The step
    // either way round through the solids oracles; moved whole as the find was and by the
    // families' moves; mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try idOperands(0, 0, &MOVES[0], &diag);
    defer for (&operands) |*body| body.deinit();
    var result = try solid_boolean.tests.sound(&operands[0], &operands[1], .@"union");
    defer result.deinit();
    try testing.expectEqual(@as(u32, 16), result.counts().vertices);
    _ = try expectStepEitherWay(&operands[0], &operands[1], &diag);
    const steps = [_]oracle.Step{.{ .other = operands[1], .op = .@"union" }};
    const far = Affine.translate(ID_FAR).compose(&Affine.rotate(vec.Y3, ID_FAR_TURN));
    try oracle.expectMovedWhole(&operands[0], &steps, &result, &far, vec.length(ID_FAR) + SOLID_REACH, &diag);
    for (MOVES[1..], 1..) |move, m| if (!test_moves.of(m).mirrored) {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&operands[0], &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    };
    try oracle.expectMirrored(&operands[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a region two faces not in one plane hold, the hull's corner nearer and farther from the box's front and side, decided alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find id's family: the hull shifted by each of `ID_HULL_SHIFTS` in y and the box by
    // each of `ID_BOX_SHIFTS` in x, the step moved by each of the moves and as the find
    // was, every operation either way round through the solids oracles; mirrored as not,
    // in place and far out (a mirror rounds nothing); turned or moved, each operation made
    // in place made alike or refused (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const far = Affine.translate(ID_FAR).compose(&Affine.rotate(vec.Y3, ID_FAR_TURN));
    const moves = MOVES ++ [_]Affine{far};
    for (ID_HULL_SHIFTS) |shift| for (ID_BOX_SHIFTS) |slide| {
        var outcomes: [moves.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (moves, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted {e} in y, the box {e} in x, move {d}\n", .{ shift, slide, m });
            var operands = try idOperands(shift, slide, &move, &diag);
            defer for (&operands) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&operands[0], &operands[1], &diag);
        }
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (test_moves.of(m).exact()) test_moves.of(m).base else 0];
            errdefer std.debug.print("the hull shifted {e} in y, the box {e} in x, move {d}: {any}, unmoved or near {any}\n", .{ shift, slide, m, outcome, unmirrored });
            if (test_moves.of(m).exact()) {
                try testing.expectEqualDeep(unmirrored, outcome);
            } else for (outcome, unmirrored) |op, near| {
                if (near != .refused and !std.meta.eql(op, near)) try testing.expect(op == .refused);
            }
        }
    };
}

/// Find ig's sheet (`IG_RINGS`), its arcs drawn as the chain fuzzer draws them
/// (`ringsSheet`).
fn igSheet(diag: *Diagnostics) !Body {
    return ringsSheet(&IG_RINGS, diag);
}

/// The sheet of `rings`, its arcs drawn as the chain fuzzer draws them: the circle through
/// both ends whose centre is the bulge's share of the half-chord off the chord's middle.
fn ringsSheet(rings: []const []const IgPoint, diag: *Diagnostics) !Body {
    var edges: [CHAIN_MOST_RINGS][CHAIN_MOST_POINTS]primitives.OutlineEdge = undefined;
    var outlines: [CHAIN_MOST_RINGS][]const primitives.OutlineEdge = undefined;
    for (rings, edges[0..rings.len], outlines[0..rings.len]) |ring, *ring_edges, *out| {
        for (ring, 0..) |q, k| {
            const b = ring[(k + 1) % ring.len].p;
            ring_edges[k] = .{ .a = q.p, .b = b };
            if (q.bulge) |bulge| {
                const half = vec.scale2(vec.sub2(b, q.p), 0.5);
                const c = vec.add2(vec.add2(q.p, half), vec.scale2(vec.perp2(half), bulge));
                ring_edges[k].arc = .{ .c = c, .r = vec.distance2(q.p, c), .ccw = q.ccw };
            }
        }
        out.* = ring_edges[0..ring.len];
    }
    return primitives.outlines(talloc.allocator(), tol, outlines[0..rings.len], diag);
}

/// Find ig's chain on `sheet_body`: grown `IG_BEVEL` with bevels and `IG_ROUND` round, each
/// sheet sound, or when `moved` at the tolerance alone (`expectMovedStep`); null when a step
/// refuses (a clean refusal).
fn igGrown(sheet_body: *const Body, moved: bool, diag: *Diagnostics) !?Body {
    var bevelled = offset.offset(talloc.allocator(), sheet_body, IG_BEVEL, .bevel, std.math.floatTrueMin(f64), .{}, diag) catch |err| {
        _ = try clean(err);
        return null;
    };
    defer bevelled.deinit();
    if (moved) try expectMovedStep(&bevelled, diag) else try expectSound(&bevelled, diag);
    var rounded = offset.offset(talloc.allocator(), &bevelled, IG_ROUND, .round, IG_ROUND_LIMIT, .{}, diag) catch |err| {
        _ = try clean(err);
        return null;
    };
    errdefer rounded.deinit();
    if (moved) try expectMovedStep(&rounded, diag) else try expectSound(&rounded, diag);
    return rounded;
}

test "Fuzz chains: a round join's seam the zone to rounding from a line, turned at the angular tolerance, decides nothing: the region made alike and the overlap rule passing turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // Find ig: three rings grown 2e-5 bevelled and 0.5 round, turned by the angle whose
    // `1 − cos` is the angular tolerance and shifted (0.5, -1). The round join's arc about
    // (4.00002, 2) crosses a line 4e-5 inside its circle; turned so, the circle's seam (D7,
    // to +x of the centre, split as the sheet is built, after the overlay) lies on the arc
    // 5e-5 in, the zone from the line exactly (1e-5 less 6.3e-16, D27's band 7.1e-14), and
    // the overlap rule refused the sheet `at_tolerance` in that frame alone, where the chain
    // fuzzer asked it sound. In place the seam is the arc's end. The seam is a smooth
    // vertex (`overlay.Overlay.Joint`): it joins two arcs of one circle and nothing else,
    // where the frame puts it, and decides nothing, so no frame is refused (Leo approved
    // the change of this test's expectation from that one frame's refusal, 2026-12-09). Each
    // mirror is held to its own in place: the bevel at the rings' crossing welds the ends of
    // the two quadrants' offsets as they come, which a mirror reverses (2.3e-7 of area, within
    // the welding's slack the chain fuzzer allows)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first = try igSheet(&diag);
    defer first.deinit();
    var want: [test_moves.PLANE_MIRRORS.len]f64 = undefined;
    for (test_moves.PLANE_MIRRORS, &want) |mirror, *w| {
        var mirrored = try transform.transform(talloc.allocator(), &first, &mirror, .{}, &diag);
        defer mirrored.deinit();
        var in_place = (try igGrown(&mirrored, false, &diag)).?;
        defer in_place.deinit();
        w.* = try areaOf(&in_place);
    }
    var refused: usize = 0;
    for (IG_TURNS) |angle| for (test_moves.PLANE_MIRRORS, want, 0..) |mirror, mirror_area, side| for (IG_SHIFTS) |shift| {
        errdefer std.debug.print("turned {d}, mirror {d}, shifted {any}\n", .{ angle, side, shift });
        var move = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, angle));
        if (side != 0) move = move.compose(&mirror);
        var moved = try transform.transform(talloc.allocator(), &first, &move, .{}, &diag);
        defer moved.deinit();
        try expectSound(&moved, &diag);
        var grown = (try igGrown(&moved, true, &diag)) orelse {
            // Refused cleanly: only far out, at the bevel's band
            try testing.expect(shift[0] == IG_SHIFTS[2][0]);
            diag.clear();
            continue;
        };
        defer grown.deinit();
        try testing.expectApproxEqAbs(mirror_area, try areaOf(&grown), IG_AREA_CLOSE);
        overlap.check(talloc.allocator(), &grown, &diag) catch |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.findings.items[diag.findings.items.len - 1].code);
            refused += 1;
        };
        diag.clear();
    };
    // No frame refused, the find's neither
    errdefer std.debug.print("refused {d} of {d}\n", .{ refused, IG_TURNS.len * test_moves.PLANE_MIRRORS.len * IG_SHIFTS.len });
    try testing.expectEqual(@as(usize, 0), refused);
}

/// Find ie (the locus_solids session on b2ca647d, run 150956), as the solids fuzzer drew
/// it: wall ∪ wall − wall ∩ hull, each wall `IE_WALLS` (its middle, its extent and its gap in
/// intersection tolerances), moved by `IE_WALL_MOVES` and nudged by `IE_WALL_NUDGES`; the
/// hull of `IE_HULL` turned a quarter about z, scaled by `IE_HULL_SCALE`, moved
/// `IE_HULL_MOVE` and nudged `IE_HULL_NUDGE`; the chain's result moved by `IE_TURN_ANGLE`
/// about x and `IE_SHIFT`. The hull's face passes the corner of the second wall's cavity
/// 2.3e-5 off, crossing the cavity's top edge 2.75e-5 from the corner, the corner 1e-5 off
/// its side's plane: the hull's shifts in y the family sets it at (`IE_HULL_SHIFTS`).
const IeWall = struct { at: vec.Vec3, lo: vec.Vec3, hi: vec.Vec3, xsects: f64 };
const IE_WALLS = [3]IeWall{
    .{ .at = .{ 3, 1, 3 }, .lo = .{ 0, 0, 1 }, .hi = .{ 2, 4, 4 }, .xsects = 2.5 },
    .{ .at = .{ 4, 3, 3 }, .lo = .{ 2, 1, 2 }, .hi = .{ 3, 4, 3 }, .xsects = 3 },
    .{ .at = .{ 3, 0, 3 }, .lo = .{ 2, 1, 1 }, .hi = .{ 3, 2, 4 }, .xsects = 2.5 },
};
const IE_WALL_MOVES = [3]vec.Vec3{ .{ 0, 0, 0 }, .{ 0, 0, -0.5 }, .{ 0, 0, 0 } };
const IE_WALL_NUDGES = [3]vec.Vec3{
    .{ 1.9999999943156583e-5, -1.9999999943156583e-5, -1e-5 },
    .{ -1.9999999943156156e-5, -5e-6, 0 },
    .{ 2.000000005684342e-5, 5e-6, -1.9999999943156583e-5 },
};
const IE_HULL = [_]vec.Vec3{ .{ 4, 0, 0 }, .{ 1, 3, 2 }, .{ 2, 4, 4 }, .{ 0, 4, 2 }, .{ 0, 1, 3 }, .{ 2, 2, 3 }, .{ 2, 0, 1 }, .{ 0, 0, 2 } };
const IE_HULL_SCALE: vec.Vec3 = .{ 2, 0.5, 1 };
const IE_HULL_MOVE: vec.Vec3 = .{ -0.5, 0, 0 };
const IE_HULL_NUDGE: vec.Vec3 = .{ 0, 2e-5, -1.999999989341859e-5 };
const IE_TURN_ANGLE: f64 = 1e-6;
const IE_SHIFT: vec.Vec3 = .{ 1000, -2000, 500 };
const IE_HULL_SHIFTS = [_]f64{ -1e-5, -5e-6, 0, 5e-6, 1e-5 };
/// The chain's result as the find made it in place (before the same-domain groups), its
/// body JSON.
const IE_FOUND = @embedFile("fixtures/cavity_corner_intersection.json");

/// The find's move of the chain's result: turned `IE_TURN_ANGLE` about x, shifted
/// `IE_SHIFT`.
fn ieMove() Affine {
    return Affine.translate(IE_SHIFT).compose(&Affine.rotate(vec.X3, IE_TURN_ANGLE));
}

/// Find ie's solids (`IE_WALLS` …), the hull shifted `hull_shift` in y, each moved by
/// `move` after its placement: the three walls and the hull. The caller frees all four.
fn ieSolids(hull_shift: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var solids: [4]Body = undefined;
    var count: usize = 0;
    errdefer for (solids[0..count]) |*body| body.deinit();
    for (IE_WALLS, IE_WALL_MOVES, IE_WALL_NUDGES) |wall, wall_move, nudge| {
        var shape = try euWall(wall.at, wall.lo, wall.hi, wall.xsects, diag);
        defer shape.deinit();
        var placed = try euPlaced(&shape, 0, null, wall_move, nudge, diag);
        defer placed.deinit();
        solids[count] = try transform.transform(talloc.allocator(), &placed, move, .{}, diag);
        count += 1;
    }
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IE_HULL, diag);
    defer hull_shape.deinit();
    var hull_body = try euPlaced(&hull_shape, std.math.pi / 2.0, IE_HULL_SCALE, IE_HULL_MOVE, vec.add(IE_HULL_NUDGE, .{ 0, hull_shift, 0 }), diag);
    defer hull_body.deinit();
    solids[count] = try transform.transform(talloc.allocator(), &hull_body, move, .{}, diag);
    return solids;
}

/// Find ie's first two steps, sound: the first wall ∪ the second − the third.
fn ieCut(solids: *const [4]Body) !Body {
    var joined = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer joined.deinit();
    return solid_boolean.tests.sound(&joined, &solids[2], .difference);
}

test "Fuzz solids: a vertex inside a face whose foot on the face's plane is at its boundary is refused by the overlap rules, a hull's face past a cavity's corner, the chain's result moved, mirrored and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ie on b2ca647d (run 150956): the chain's result moved
    // alone (turned 1e-6 about x, shifted to 2e3) read as overlapping itself
    // (`faces_intersect`). The hull's face, through the cavity's side 5.5e-5 under its
    // corner, crosses the cavity's top edge at a vertex 1.75e-5 under the side's plane,
    // 2.75e-5 from the corner straight over it, the corner 1e-5 off that plane the other
    // way: its foot on the side's plane falls on the corner's to rounding. The overlap rules
    // put a vertex beyond reach of a face's boundary inside or outside it by the loops,
    // which read its foot: outside in place, inside moved, and the hull's face then passed
    // into the side from the shared edge's end to the vertex. Such a vertex, inside a face
    // and within reach of its boundary by its foot, is refused `below_feature_size`
    // (`planar_faces.refuseFootAtBoundary`), as the paves refuse it of an operand
    // (`Filler.featureSize`). The result the find made in place (`IE_FOUND`), moved by the
    // find's move, refused so. That result gave the hull's face's plane to the cut's face
    // in it, and its own to the cut's face on the same record beside it; the cut's record
    // is replaced for both now (the same-domain group, the faceted n-gon probe of
    // 2026-12-09), moving the group less, and the hull's face takes it: the result made in
    // place now, moved so, is sound. The last step either way round through the solids
    // oracles; the chain moved whole and mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    {
        var found = try @import("io/body_json.zig").load(talloc.allocator(), IE_FOUND);
        defer found.deinit();
        // Written before an edge's distance off its faces was recorded
        @import("topology/cover.zig").tests.recordOff(&found);
        var moved = try transform.transform(talloc.allocator(), &found, &ieMove(), .{}, &diag);
        defer moved.deinit();
        try testing.expectError(error.Degenerate, solid_overlap.check(talloc.allocator(), &moved, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    }
    var solids = try ieSolids(0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var cut = try ieCut(&solids);
    defer cut.deinit();
    var result = try solid_boolean.tests.sound(&cut, &solids[3], .intersection);
    defer result.deinit();
    var moved = try transform.transform(talloc.allocator(), &result, &ieMove(), .{}, &diag);
    defer moved.deinit();
    try solid_overlap.check(talloc.allocator(), &moved, .{}, &diag);
    _ = try expectStepEitherWay(&cut, &solids[3], &diag);
    const steps = [_]oracle.Step{ .{ .other = solids[1], .op = .@"union" }, .{ .other = solids[2], .op = .difference }, .{ .other = solids[3], .op = .intersection } };
    try oracle.expectMovedWhole(&solids[0], &steps, &result, &ieMove(), vec.length(IE_SHIFT) + SOLID_REACH, &diag);
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a hull's face past a cavity's corner nearer and farther, its crossing of the cavity's edge with its foot at the corner's, decided alike turned, mirrored, far and either way round, the result moved sound or refused" {
    talloc.begin();
    defer talloc.end();
    // Find ie's family: the hull shifted by each of `IE_HULL_SHIFTS` in y, every solid
    // moved by each of the moves, the last step either way round through the solids
    // oracles, mirrored as not, turned or far made alike or refused (D27); each result
    // the chain made, moved by the find's move, sound, refused by the move or at a limit
    // (`oracle.expectMovedSolid`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IE_HULL_SHIFTS) |shift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the hull shifted {e} in y, move {d}\n", .{ shift, m });
            var solids = try ieSolids(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var cut = try ieCut(&solids);
            defer cut.deinit();
            outcomes[m] = try expectStepEitherWay(&cut, &solids[3], &diag);
            var result = solid_boolean.pipeline.boolean(talloc.allocator(), &cut, &solids[3], .intersection, .{}, &diag, null) catch |err| {
                try oracle.clean(err);
                continue;
            };
            defer result.deinit();
            var moved = (try resultMoved(&result, &ieMove(), &diag)) orelse continue;
            defer moved.deinit();
            try oracle.expectMovedSolid(&moved);
        }
        errdefer std.debug.print("the hull shifted {e} in y\n", .{shift});
        try expectMovedAlike(&outcomes);
    }
}

/// Find ih's solids (`IH_BOXES`, `IH_WALLS`), the last wall shifted `wall_shift`, each moved
/// by `move` after its placement: the first box, the first wall, the second box and the
/// last wall. The caller frees all four.
fn ihSolids(wall_shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var solids: [4]Body = undefined;
    var count: usize = 0;
    errdefer for (solids[0..count]) |*body| body.deinit();
    for (0..2) |i| {
        var box_shape = try boxFrom(IH_BOXES[i].lo, IH_BOXES[i].hi, tol, diag);
        defer box_shape.deinit();
        var box = try euPlaced(&box_shape, 0, null, IH_BOXES[i].move, IH_BOXES[i].nudge, diag);
        defer box.deinit();
        var wall_shape = try euWall(IH_WALLS[i].at, IH_WALLS[i].lo, IH_WALLS[i].hi, IH_WALLS[i].xsects, diag);
        defer wall_shape.deinit();
        const nudge = if (i == 1) vec.add(IH_WALLS[i].nudge, wall_shift) else IH_WALLS[i].nudge;
        var wall = try euPlaced(&wall_shape, 0, null, vec.ZERO3, nudge, diag);
        defer wall.deinit();
        // In the chain's order: box, wall, box, wall
        for ([2]*const Body{ &box, &wall }) |body| {
            solids[count] = try transform.transform(talloc.allocator(), body, move, .{}, diag);
            count += 1;
        }
    }
    return solids;
}

/// Find ih's first two steps, sound: the first box − the first wall − the second box.
fn ihCut(solids: *const [4]Body) !Body {
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
    defer first.deinit();
    return solid_boolean.tests.sound(&first, &solids[2], .difference);
}

test "Fuzz solids: a crossing beside an edge's end with no gap, its foot at the end exactly, is on the edge in its end's strip whichever side of the end its foot falls, refused in place, mirrored and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ih (nightly run 48244459471): box − wall − box ∪ wall,
    // the union refused `edge_too_short` in place (an edge too short to split at a crossing
    // of two edges on it, measured 0) and made mirrored. The cut's upright edge runs down to
    // a corner with no gap, its top end merged with a gap of 5e-6; the last wall's edge
    // crosses the corner's other edge 3e-5 from the corner and 2e-5 off it, a crossing
    // 3.16e-5 from the corner with its foot on the upright edge at the corner exactly. Apart
    // from the corner (a reach of 3e-5) and on the upright edge by its gap (3.5e-5), it was
    // refused in the edge's end strip; mirrored, its foot a rounding past the end, the
    // segment read nothing there and the crossing was off the edge. The segment reaches
    // round its ends as along it (`incidence.segmentDistance`): refused in every frame. The
    // union in place either way round through the solids oracles, the chain mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try ihSolids(vec.ZERO3, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var cut = try ihCut(&solids);
    defer cut.deinit();
    try testing.expectEqual(BooleanOutcome{ .refused = .edge_too_short }, try booleanOutcome(&cut, &solids[3], .@"union"));
    const outcomes = try expectStepEitherWay(&cut, &solids[3], &diag);
    try testing.expectEqual(BooleanOutcome{ .refused = .edge_too_short }, outcomes[0]);
    const steps = [_]oracle.Step{ .{ .other = solids[1], .op = .difference }, .{ .other = solids[2], .op = .difference } };
    try oracle.expectMirroredRefused(&solids[0], &steps, &solids[3], .@"union", &diag);
}

test "Fuzz solids: a crossing beside an edge's end with no gap, nearer, farther, before and past the end, decided alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find ih's family: the last wall shifted by each of `IH_WALL_SHIFTS` (its crossing
    // nearer and farther from the corner, its foot before, at and past the upright edge's
    // end), every solid moved by each of the moves, the last step either way round through
    // the solids oracles, mirrored as not, turned or far made alike or refused (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IH_WALL_SHIFTS) |shift| {
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the wall shifted {any}, move {d}\n", .{ shift, m });
            var solids = try ihSolids(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var cut = try ihCut(&solids);
            defer cut.deinit();
            outcomes[m] = try expectStepEitherWay(&cut, &solids[3], &diag);
        }
        errdefer std.debug.print("the wall shifted {any}\n", .{shift});
        try expectMovedAlike(&outcomes);
    }
}

test "Fuzz solids: a solid's tip beside an edge's end with no gap, within the edge's reach and past the corner's, is refused in the end's strip whichever side of the end its foot falls, in every frame (find ih)" {
    talloc.begin();
    defer talloc.end();
    // Find ih's rule at vertex–edge, where it still decides alone: the find's own crossing is
    // since read edge to edge as well (`crossingOf`'s nearest points, clamped to the
    // segments), which refuses it with the segment's end open (the old rule) too, so neither
    // the find's test nor its family's shows it any more. The tip's edges all lead away from
    // the upright edge past its end: with the end open, the union was refused with the tip's
    // foot at the end or before it and made with it 1e-12 past
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (MOVES, 0..) |move, m| {
        var solids = try ihSolids(vec.ZERO3, &move, &diag);
        defer for (&solids) |*body| body.deinit();
        var cut = try ihCut(&solids);
        defer cut.deinit();
        for (IH_TIP_PASTS) |past| {
            errdefer std.debug.print("the tip {e} past the end, move {d}\n", .{ past, m });
            const tip = vec.add(IH_CORNER, .{ IH_TIP_OFF, 0, -past });
            var points = [4]vec.Vec3{ tip, undefined, undefined, undefined };
            for (points[1..], IH_TIP_BACK) |*p, back| p.* = vec.add(tip, back);
            var still = try solid_hull.hull(talloc.allocator(), tol, &points, &diag);
            defer still.deinit();
            var spike = try transform.transform(talloc.allocator(), &still, &move, .{}, &diag);
            defer spike.deinit();
            try testing.expectEqual(BooleanOutcome{ .refused = .edge_too_short }, try booleanOutcome(&cut, &spike, .@"union"));
            try testing.expectEqual(BooleanOutcome{ .refused = .edge_too_short }, try booleanOutcome(&spike, &cut, .@"union"));
        }
    }
}

/// The nudge `II_NUDGES[k]` stands for: its own, or the length the collapse of a short edge
/// takes as short (`check.shortest` and the margin `canonical.largestBand`) less
/// `II_MARGIN_HAIR` for the first `null` and more for the second.
fn iiNudge(k: usize) f64 {
    if (II_NUDGES[k]) |nudge| return nudge;
    const margin = check.shortest(tol) + canonical.largestBand(tol);
    const first_null = std.mem.indexOfScalar(?f64, &II_NUDGES, null).?;
    return if (k == first_null) margin - II_MARGIN_HAIR else margin + II_MARGIN_HAIR;
}

/// Find ii's two boxes (`II_FIRST` …), the second nudged `x_nudge` along x and its back
/// `back_in` short, the first nudged `z_nudge` up, each moved by `move` after its
/// placement. The caller frees both.
fn iiSolids(x_nudge: f64, z_nudge: f64, back_in: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var first_shape = try boxFrom(II_FIRST[0], II_FIRST[1], tol, diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(II_SECOND[0], vec.sub(II_SECOND[1], .{ 0, back_in, 0 }), tol, diag);
    defer second_shape.deinit();
    var first = try placedAbout(&first_shape, vec.X3, II_TURN, II_FIRST_MOVE, .{ 0, 0, z_nudge }, diag);
    defer first.deinit();
    var second = try placedAbout(&second_shape, vec.X3, 0, II_SECOND_MOVE, .{ x_nudge, 0, 0 }, diag);
    defer second.deinit();
    var a = try transform.transform(talloc.allocator(), &first, move, .{}, diag);
    errdefer a.deinit();
    const b = try transform.transform(talloc.allocator(), &second, move, .{}, diag);
    return .{ a, b };
}

/// The find's move of the union: turned `II_WHOLE_TURN` about y, shifted `II_WHOLE_SHIFT`.
fn iiWhole() Affine {
    return Affine.translate(II_WHOLE_SHIFT).compose(&Affine.rotate(vec.Y3, II_WHOLE_TURN));
}

/// The vertices of `a` ∪ `b`, each moved back by `back`; null where the union is refused.
/// The caller frees them.
fn iiUnionPoints(a: *const Body, b: *const Body, back: *const Affine) !?[]vec.Vec3 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, .@"union", .{}, &diag, null) catch |err| {
        try oracle.clean(err);
        return null;
    };
    defer result.deinit();
    var points: std.ArrayList(vec.Vec3) = .empty;
    errdefer points.deinit(talloc.allocator());
    for (result.vertices.items, 0..) |v, i| {
        if (!v.tombstone) try points.append(talloc.allocator(), back.point(result.point(.of(i))));
    }
    return try points.toOwnedSlice(talloc.allocator());
}

/// Each of `got` within `II_SAME_POINT` of one of `want`, as many of each.
fn expectSamePoints(want: []const vec.Vec3, got: []const vec.Vec3) !void {
    try testing.expectEqual(want.len, got.len);
    for (got) |p| {
        const near = for (want) |q| {
            if (vec.distance(p, q) <= II_SAME_POINT) break true;
        } else false;
        errdefer std.debug.print("no vertex at {any} where it stood unmoved: {any}\n", .{ p, want });
        try testing.expect(near);
    }
}

test "Fuzz solids: two short edges from one vertex on a face across a sliver collapse at once into the vertex between them, mirrored as in place and either way round" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ii on 764f85d7 (run 28321): box ∪ box, the second's
    // bottom 2e-5 under the first's top and its side 2e-5 past the first's side. On the
    // first's back the union had the first's corner (3, 3.5, 1), the second's corner of
    // its bottom and side 2e-5 along x, and the first's top over it 2e-5 up: two edges
    // under the minimum feature size from the middle vertex. Collapsed edge by edge, the
    // first edge's two ends tied and it went into their middle, and the second into that
    // middle; a mirror, renumbering the edges, took the other first: the union's vertex
    // 1.4e-5 from where it stood in place. The two edges, one cluster, collapse at once
    // into its member nearest the lines moved to it (`simplify.settle`): the second's
    // corner, 2e-5 from the lines of either other, its own point. The union in place,
    // mirrored and moved by the find's move through the solids oracles, either way round
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try iiSolids(II_SECOND_NUDGE, II_FIRST_NUDGE, 0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var result = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer result.deinit();
    const corner_x = II_SECOND[1][0] + II_SECOND_MOVE[0] + II_SECOND_NUDGE;
    const kept = for (result.vertices.items, 0..) |v, i| {
        const p = result.point(.of(i));
        if (!v.tombstone and p[0] == corner_x and p[2] == II_SECOND_MOVE[2] and @abs(p[1] - II_FIRST[1][1] - II_FIRST_MOVE[1]) < 1e-6) break true;
    } else false;
    try testing.expect(kept);
    const steps = [_]oracle.Step{.{ .other = solids[1], .op = .@"union" }};
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
    try oracle.expectMovedWhole(&solids[0], &steps, &result, &iiWhole(), vec.length(II_WHOLE_SHIFT) + SOLID_REACH, &diag);
    _ = try expectStepEitherWay(&solids[0], &solids[1], &diag);
}

test "Fuzz solids: short edges across a sliver at a corner, short, at the collapse's margin and long, a cluster of three and of four, decided alike mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find ii's family: the second box's x nudge at each of `II_NUDGES` with the first's z
    // nudge the find's, the first's z nudge at each with the second's x nudge the find's,
    // and the second's back `II_BACK_IN` short of the first's (three short edges, a
    // cluster of four) with the find's nudges and with the x nudge clearly long; every
    // solid moved by each of the moves, the step either way round through the solids
    // oracles, mirrored as not, turned or far made alike or refused (D27), and the union's
    // vertices, either way round and moved back, where they stood unmoved
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const Case = struct { x: f64, z: f64, back_in: f64 };
    var cases: [2 * II_NUDGES.len + 2]Case = undefined;
    for (0..II_NUDGES.len) |k| {
        cases[k] = .{ .x = iiNudge(k), .z = II_FIRST_NUDGE, .back_in = 0 };
        cases[II_NUDGES.len + k] = .{ .x = II_SECOND_NUDGE, .z = iiNudge(k), .back_in = 0 };
    }
    cases[2 * II_NUDGES.len] = .{ .x = II_SECOND_NUDGE, .z = II_FIRST_NUDGE, .back_in = II_BACK_IN };
    cases[2 * II_NUDGES.len + 1] = .{ .x = iiNudge(II_NUDGES.len - 1), .z = II_FIRST_NUDGE, .back_in = II_BACK_IN };
    for (cases) |case| {
        errdefer std.debug.print("the second nudged {e} along x, the first {e} up, the back {e} in\n", .{ case.x, case.z, case.back_in });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        var points: [MOVES.len][2]?[]vec.Vec3 = @splat(.{ null, null });
        defer for (&points) |*both| for (both) |maybe| if (maybe) |p| talloc.allocator().free(p);
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d}\n", .{m});
            var solids = try iiSolids(case.x, case.z, case.back_in, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&solids[0], &solids[1], &diag);
            const back = move.inverse().?;
            points[m][0] = try iiUnionPoints(&solids[0], &solids[1], &back);
            points[m][1] = try iiUnionPoints(&solids[1], &solids[0], &back);
        }
        try expectMovedAlike(&outcomes);
        for (points, 0..) |both, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            const base = points[test_moves.MOVES[m].base][0];
            for (both) |maybe| {
                const got = maybe orelse continue;
                try expectSamePoints(base orelse continue, got);
            }
        }
    }
}

/// Find im's solids (`IM_PLATE` …), the second box shifted `shift` more in y, each moved by
/// `move` after its placement: the plate, the two boxes and the third. The caller frees
/// them.
fn imSolids(shift: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    const drawn = [4]struct { box: [2]vec.Vec3, axis: vec.Vec3, turn: f64, move: vec.Vec3, nudge: vec.Vec3 }{
        .{ .box = IM_PLATE, .axis = vec.normalized(IM_PLATE_AXIS).?, .turn = IM_TINY_TURN, .move = IM_PLATE_MOVE, .nudge = IM_PLATE_NUDGE },
        .{ .box = IM_FIRST, .axis = vec.Z3, .turn = IM_TINY_TURN, .move = IM_FIRST_MOVE, .nudge = IM_FIRST_NUDGE },
        .{ .box = IM_SECOND, .axis = vec.Z3, .turn = 0, .move = vec.ZERO3, .nudge = vec.add(IM_SECOND_NUDGE, .{ 0, shift, 0 }) },
        .{ .box = IM_LAST, .axis = vec.Z3, .turn = IM_LAST_TURN, .move = vec.ZERO3, .nudge = IM_LAST_NUDGE },
    };
    var solids: [4]Body = undefined;
    var built: usize = 0;
    errdefer for (solids[0..built]) |*body| body.deinit();
    for (drawn) |d| {
        var shape = try boxFrom(d.box[0], d.box[1], tol, diag);
        defer shape.deinit();
        var placed = try placedAbout(&shape, d.axis, d.turn, d.move, d.nudge, diag);
        defer placed.deinit();
        solids[built] = try transform.transform(talloc.allocator(), &placed, move, .{}, diag);
        built += 1;
    }
    return solids;
}

test "Fuzz solids: two edges parallel to rounding are measured at their nearest ends, a union's edges at the minimum feature size to rounding refused as an operand mirrored as in place (find im)" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find im on 38602144 (run 145602): plate ∪ box ∪ box, then
    // its union with a box turned 0.3 refused `at_tolerance` in place and made mirrored.
    // The boxes' union keeps the first's back bottom edge, sloping 2e-9 by its turn,
    // 4.000099988665795e-5 from the second's back edge under it, whose far corner's gap is
    // 1e-9: against 4.000099998009873e-5 (twice the tolerance and that gap), the minimum
    // feature size to rounding. The two edges' distance was RTCD's solve's, its
    // denominator rounded to 0, taken from the first edge's start: from the second's
    // inner end in place, from its outer end mirrored (an edge built the other way round),
    // 4.0002e-5, apart. Their least distance is at an end, whichever it starts at
    // (`distance.segmentSegment`): refused alike in place and mirrored in x, y and z
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try imSolids(0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    const steps = [_]oracle.Step{ .{ .other = solids[1], .op = .@"union" }, .{ .other = solids[2], .op = .@"union" } };
    var joined = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer joined.deinit();
    var result = try solid_boolean.tests.sound(&joined, &solids[2], .@"union");
    defer result.deinit();
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
    for (test_moves.MIRRORS) |mirror| {
        var mirrored = try transform.transform(talloc.allocator(), &result, &mirror, .{}, &diag);
        defer mirrored.deinit();
        var last = try transform.transform(talloc.allocator(), &solids[3], &mirror, .{}, &diag);
        defer last.deinit();
        errdefer std.debug.print("mirror {any}\n", .{mirror});
        try testing.expectEqual(BooleanOutcome{ .refused = .at_tolerance }, try booleanOutcome(&mirrored, &last, .@"union"));
    }
    try oracle.expectMirroredRefused(&solids[0], &steps, &solids[3], .@"union", &diag);
}

test "Fuzz solids: a union's edges parallel to rounding at, under and over the minimum feature size, decided alike mirrored, turned, far and either way round (find im)" {
    talloc.begin();
    defer talloc.end();
    // Find im's family: the second box shifted in y by each of `IM_SECOND_SHIFTS`, every
    // solid moved by each of the moves; the boxes' union and then the last step either
    // way round through the solids oracles, mirrored as not, turned or far made alike or
    // refused (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IM_SECOND_SHIFTS) |shift| {
        var joins: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        var lasts: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the second box shifted {e} in y, move {d}\n", .{ shift, m });
            var solids = try imSolids(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var joined = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
            defer joined.deinit();
            joins[m] = try expectStepEitherWay(&joined, &solids[2], &diag);
            var union_diag = Diagnostics.init(talloc.allocator());
            defer union_diag.deinit();
            var result = solid_boolean.pipeline.boolean(talloc.allocator(), &joined, &solids[2], .@"union", .{}, &union_diag, null) catch |err| {
                try oracle.clean(err);
                lasts[m] = @splat(.{ .refused = union_diag.first().?.code });
                continue;
            };
            defer result.deinit();
            lasts[m] = try expectStepEitherWay(&result, &solids[3], &diag);
        }
        errdefer std.debug.print("the second box shifted {e} in y: the joins {any}, the last steps {any}\n", .{ shift, joins, lasts });
        try expectMovedAlike(&joins);
        try expectMovedAlike(&lasts);
    }
}

/// Find in's solids (`IN_BOX`, `IN_HULL` …), the hull nudged `y_nudge` in y, both then
/// moved by `move`. The caller frees both.
fn inSolids(y_nudge: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var box_shape = try boxFrom(IN_BOX[0], IN_BOX[1], tol, diag);
    defer box_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IN_HULL, diag);
    defer hull_shape.deinit();
    var box = try placedAbout(&box_shape, vec.Z3, IN_TURN, vec.ZERO3, vec.ZERO3, diag);
    defer box.deinit();
    var hull = try placedAbout(&hull_shape, vec.Z3, 0, IN_HULL_MOVE, .{ IN_HULL_NUDGE[0], y_nudge, IN_HULL_NUDGE[2] }, diag);
    defer hull.deinit();
    var a = try transform.transform(talloc.allocator(), &box, move, .{}, diag);
    errdefer a.deinit();
    const b = try transform.transform(talloc.allocator(), &hull, move, .{}, diag);
    return .{ a, b };
}

/// Whether find in's pieces (the box's edges between its corners and the hull's corners on
/// them) fall in the margin past the minimum feature size simplify collapses by, the hull
/// nudged `y_nudge`: the shorter piece, by the y nudge and the box's turn at x = 3, past
/// `check.shortest` and within `canonical.largestBand` of it.
fn inCollapsed(y_nudge: f64) bool {
    const piece = -y_nudge + IN_TURN;
    const shortest = check.shortest(tol);
    return piece > shortest and piece <= shortest + canonical.largestBand(tol);
}

test "Fuzz solids: a short edge simplify collapsed has the overlap rules run on the result, a hull's edge laid in a box's side, the difference refused pinched, mirrored and either way round (find in)" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find in on 38602144 (run 184408): box − hull, the hull's
    // edge 2e-5 and 1e-9 under the box's side y = 4, its ends on the box's edges x = 3,
    // z = 1 and x = 4, z = 4, 2e-5 and 1e-9 from the box's corners along them (5e-6 off
    // them). The paves kept the hull's corners apart from the box's (2.06e-5 against a reach
    // of 2e-5) and past the edges' end strips, the pieces between pave blocks; simplify
    // collapsed both, 2e-5 + 1e-9 within its margin past the minimum (`largestBand`,
    // 1.4e-7), the hull's corners into the corners or their middle, which laid the hull's
    // edge in the box's side: the difference touched itself along it, and with the
    // result's nearest pair gone with the collapsed edges, the rules never ran on it (made,
    // pinched). The collapse reaches the rules (`simplify.Collapsed`): refused `pinched`,
    // as hull − box is (the hull's corner on the box's edge, its faces about it in two
    // fans); the union and the intersection made and sound, alike either way round, and
    // the difference refused mirrored too
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try inSolids(IN_HULL_NUDGE[1], &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    const outcomes = try expectStepEitherWay(&solids[0], &solids[1], &diag);
    try testing.expect(outcomes[0] == .made and outcomes[1] == .made);
    try testing.expectEqual(BooleanOutcome{ .refused = .pinched }, outcomes[2]);
    try testing.expectEqual(BooleanOutcome{ .refused = .pinched }, try booleanOutcome(&solids[1], &solids[0], .difference));
    try oracle.expectMirroredRefused(&solids[0], &.{}, &solids[1], .difference, &diag);
}

test "Fuzz solids: a hull's edge under a box's side, its ends on the box's edges shorter, at and past the collapse's margin from the corners, decided alike mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find in's family: the hull nudged by each of `IN_Y_NUDGES`, the pieces of the box's
    // edges between the hull's corners and the box's inside the end strips (the corners
    // merged), within the margin simplify collapses by and past it; every solid moved by
    // each of the moves, the step either way round through the solids oracles, mirrored as
    // not, turned or far made alike or refused (D27), and the difference the other way
    // round alike too. In place, the difference is refused `pinched` exactly where the
    // pieces collapse, and made past the margin
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IN_Y_NUDGES) |y_nudge| {
        errdefer std.debug.print("the hull nudged {e} in y\n", .{y_nudge});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        var reversed: [MOVES.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try inSolids(y_nudge, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&solids[0], &solids[1], &diag);
            reversed[m] = try booleanOutcome(&solids[1], &solids[0], .difference);
        }
        try expectMovedAlike(&outcomes);
        for (reversed[1..], 1..) |outcome, m| {
            const base = reversed[test_moves.MOVES[m].base];
            errdefer std.debug.print("hull − box, move {d} ({s}): {any}, unmoved or near {any}\n", .{ m, test_moves.MOVES[m].name, outcome, base });
            if (test_moves.MOVES[m].turned) try testing.expect(outcome == .refused or std.meta.eql(outcome, base)) else try testing.expectEqualDeep(base, outcome);
        }
        try testing.expect(outcomes[0][0] == .made and outcomes[0][1] == .made);
        if (inCollapsed(y_nudge)) {
            try testing.expectEqual(BooleanOutcome{ .refused = .pinched }, outcomes[0][2]);
        } else try testing.expect(outcomes[0][2] == .made);
    }
}

test "Fuzz solids: an edge of a run on the run's line lies on its faces by its gap, not measured again, a hull's edge over a box's top whichever box's plane the group takes, either way round and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find io on 38602144 (run 121563): ((hull ∪ box) ∪ wall) ∩
    // cutter. The cutter's top and the box's, turned 1e-9 rad, are one group the paves
    // found in one plane, one plane to rounding, so the group takes the first operand's
    // (`Provenance.samePlanes`): 5e-10 apart where a hull's edge runs 2.125e-5 over them.
    // The edge's gap covers that height with D27's band (`cover.coverEdge`), and simplify,
    // asking whether the edge's line held a run of three edges past it, measured the edge
    // over its own faces again: at the band's edge by construction, 4.26e-14 within a band
    // of 4.26e-14 on the cutter's plane, just past it on the box's. The cutter ∪ the rest
    // was refused `at_tolerance` and the rest ∪ the cutter made, the run one edge. An edge
    // on the run's line is on its faces by its gap (`simplify.lineHolds`), as a vertex
    // ending one is on the line. The step either way round through the solids oracles,
    // and the chain mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try ioSolids(IO_BOX_TURN, 0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var joined = try ioJoined(&solids);
    defer joined.deinit();
    const forward = try booleanOutcome(&joined, &solids[3], .@"union");
    const swapped = try booleanOutcome(&solids[3], &joined, .@"union");
    try testing.expect(forward == .made);
    try testing.expectEqualDeep(forward, swapped);
    _ = try expectStepEitherWay(&joined, &solids[3], &diag);
    var result = try solid_boolean.tests.sound(&joined, &solids[3], .intersection);
    defer result.deinit();
    const steps = [_]oracle.Step{
        .{ .other = solids[1], .op = .@"union" },
        .{ .other = solids[2], .op = .@"union" },
        .{ .other = solids[3], .op = .intersection },
    };
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: an edge of a run on the run's line over a box's top, the box turned less and more and the hull lifted, decided alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find io's family: the box turned by each of `IO_BOX_TURNS` (none: the two tops one
    // plane exactly), the hull lifted by each of `IO_HULL_LIFTS`, every solid moved by
    // each of the moves, the last step either way round through the solids oracles,
    // mirrored as not, turned or far made alike or refused (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IO_BOX_TURNS) |turn| for (IO_HULL_LIFTS) |lift| {
        errdefer std.debug.print("the box turned {e}, the hull lifted {e}\n", .{ turn, lift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d}\n", .{m});
            var solids = try ioSolids(turn, lift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var joined = try ioJoined(&solids);
            defer joined.deinit();
            outcomes[m] = try expectStepEitherWay(&joined, &solids[3], &diag);
        }
        try expectMovedAlike(&outcomes);
    };
}

/// Find io's solids (`IO_HULL` …), the box turned `turn` about y, the hull lifted `lift`
/// more, each moved by `move` once placed: the hull, the box, the wall and the cutter.
/// The caller frees all four.
fn ioSolids(turn: f64, lift: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IO_HULL, diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(IO_BOX[0], IO_BOX[1], tol, diag);
    defer box_shape.deinit();
    var wall_shape = try euWall(IO_WALL_AT, IO_WALL_LO, IO_WALL_HI, IO_WALL_XSECTS, diag);
    defer wall_shape.deinit();
    var cutter_shape = try boxFrom(IO_CUTTER[0], IO_CUTTER[1], tol, diag);
    defer cutter_shape.deinit();
    var placed: [4]Body = undefined;
    var made: usize = 0;
    defer for (placed[0..made]) |*body| body.deinit();
    placed[0] = try placedAbout(&hull_shape, vec.Y3, 0, vec.ZERO3, vec.add(IO_HULL_NUDGE, .{ 0, 0, lift }), diag);
    made += 1;
    placed[1] = try placedAbout(&box_shape, vec.Y3, turn, vec.ZERO3, IO_BOX_NUDGE, diag);
    made += 1;
    placed[2] = try placedAbout(&wall_shape, vec.Y3, 0, vec.ZERO3, IO_WALL_NUDGE, diag);
    made += 1;
    placed[3] = try euPlaced(&cutter_shape, 0, IO_CUTTER_SCALE, IO_CUTTER_MOVE, IO_CUTTER_NUDGE, diag);
    made += 1;
    var out: [4]Body = undefined;
    var moved: usize = 0;
    errdefer for (out[0..moved]) |*body| body.deinit();
    for (&placed, &out) |*body, *o| {
        o.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        moved += 1;
    }
    return out;
}

/// The chain's first two steps on find io's `solids` (`ioSolids`): (hull ∪ box) ∪ wall,
/// each made and sound.
fn ioJoined(solids: *const [4]Body) !Body {
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer first.deinit();
    return solid_boolean.tests.sound(&first, &solids[2], .@"union");
}

test "Fuzz solids: two pieces left on a face, hinged at one merged vertex, nearer in its plane than the tolerance away from where they meet, refused below the feature size, either way round and mirrored (find ir)" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find ir on 8290e2b4 (run 106427): (box − hull) ∩ hull.
    // The difference's bottom has a corner 4e-5 from its front edge (the first hull's edge
    // crossing it), and the second hull's face crosses the bottom at 76° midway between
    // them, 1.94e-5 from each: its sections with the bottom run from the edge's paves
    // through the corner, and the edge's piece between those paves lies in it too, hinged
    // with them at its ends. In the face's plane the corner lay 9.7e-6 from that piece, in
    // space 3.07e-5, past its reach (2.97e-5), so `featureSize` passed it and the face's
    // overlay welded it onto the piece; the bottom, where it lay 3.06e-5 off, kept the
    // sliver between them, within the tolerance of the face all over, with no twin on it
    // and no reading of its own (`unclassified`, IntersectionFailed). The pieces on a face
    // are held apart in its plane hinged too (`pave.sectionsApart`): every operation
    // refused `below_feature_size`, alike either way round and mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try irSolids(0, 0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
    defer first.deinit();
    const refused: BooleanOutcome = .{ .refused = .below_feature_size };
    const outcomes = try expectStepEitherWay(&first, &solids[2], &diag);
    for (outcomes) |outcome| try testing.expectEqual(refused, outcome);
    try testing.expectEqual(refused, try booleanOutcome(&solids[2], &first, .difference));
    const steps = [_]oracle.Step{.{ .other = solids[1], .op = .difference }};
    try oracle.expectMirroredRefused(&solids[0], &steps, &solids[2], .intersection, &diag);
}

test "Fuzz solids: a face crossing a corner and an edge of the other operand at 76°, shifted between and past them and the corner moved off, decided alike mirrored, turned, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find ir's family: the second hull shifted in y by each of `IR_PROBE_SHIFTS` (its face
    // nearer the corner or the edge, or within the tolerance of one alone), the first by
    // each of `IR_CUT_SHIFTS` (the corner 4e-5, 5e-5 and 7e-5 from the edge); every solid
    // moved by each of the moves, the box − the first hull made and sound, then the step
    // with the second either way round through the solids oracles, mirrored as not,
    // turned or far made alike or refused (D27). In place, refused `below_feature_size`
    // exactly where the face comes within the tolerance of both (`irReachesBoth`), made
    // elsewhere
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IR_CUT_SHIFTS) |cut_shift| for (IR_PROBE_SHIFTS) |probe_shift| {
        errdefer std.debug.print("the first hull shifted {e} in y, the second {e}\n", .{ cut_shift, probe_shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try irSolids(cut_shift, probe_shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
            defer first.deinit();
            outcomes[m] = try expectStepEitherWay(&first, &solids[2], &diag);
        }
        try expectMovedAlike(&outcomes);
        if (irReachesBoth(cut_shift, probe_shift)) {
            for (outcomes[0]) |outcome| try testing.expectEqual(BooleanOutcome{ .refused = .below_feature_size }, outcome);
        } else for (outcomes[0]) |outcome| try testing.expect(outcome == .made);
    };
}

/// Whether find ir's second hull's face, its line on the box's bottom shifted
/// `probe_shift` in y, comes within the intersection tolerance of both the bottom's front
/// edge and the difference's corner, shifted `cut_shift` in y: each's distance across the
/// line in the bottom times the sine of the face's 76° to it (`IR_PROBE_NORMAL`).
fn irReachesBoth(cut_shift: f64, probe_shift: f64) bool {
    const sine = IR_PROBE_NORMAL[1] / vec.length(IR_PROBE_NORMAL);
    const edge = @abs(IR_BOX_NUDGE[1] - probe_shift) * sine;
    const corner = @abs(IR_CUT_NUDGE[1] + cut_shift - probe_shift) * sine;
    return edge <= tol.xsect and corner <= tol.xsect;
}

/// Find ir's solids (`IR_BOX`, `IR_CUT`, `IR_PROBE` …), the first hull shifted `cut_shift`
/// and the second `probe_shift` more in y, each moved by `move` once placed: the box, the
/// first hull and the second. The caller frees all three.
fn irSolids(cut_shift: f64, probe_shift: f64, move: *const Affine, diag: *Diagnostics) ![3]Body {
    var box_shape = try boxFrom(IR_BOX[0], IR_BOX[1], tol, diag);
    defer box_shape.deinit();
    var cut_shape = try solid_hull.hull(talloc.allocator(), tol, &IR_CUT, diag);
    defer cut_shape.deinit();
    var probe_shape = try solid_hull.hull(talloc.allocator(), tol, &IR_PROBE, diag);
    defer probe_shape.deinit();
    var placed: [3]Body = undefined;
    var made: usize = 0;
    defer for (placed[0..made]) |*body| body.deinit();
    placed[0] = try placedAbout(&box_shape, vec.Z3, 0, vec.ZERO3, IR_BOX_NUDGE, diag);
    made += 1;
    placed[1] = try placedAbout(&cut_shape, vec.Z3, 0, vec.ZERO3, vec.add(IR_CUT_NUDGE, .{ 0, cut_shift, 0 }), diag);
    made += 1;
    placed[2] = try placedAbout(&probe_shape, vec.Z3, 0, IR_PROBE_MOVE, vec.add(IR_PROBE_NUDGE, .{ 0, probe_shift, 0 }), diag);
    made += 1;
    var out: [3]Body = undefined;
    var moved: usize = 0;
    errdefer for (out[0..moved]) |*body| body.deinit();
    for (&placed, &out) |*body, *o| {
        o.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        moved += 1;
    }
    return out;
}

test "Fuzz solids: a crossing apart from a coplanar group is asked when the tie gives the group a plane, its foot on a face's boundary to rounding over the face, either way round and mirrored" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find iq on 38602144 (run 190010): ((box ∪ box) − hull) ∪ box.
    // The first box's side y = 1 and the last box's, turned 1e-9 rad about x, are one
    // group the paves found in one plane, one plane to rounding, so the tie gives it the
    // first operand's plane (`Provenance.pick`). The second box's side lies the tolerance
    // off y = 1, and its edge x = 4 crosses the last box's top where that box's side, at
    // its own plane, is the tolerance and 1e-9 from it: apart, as the paves found it. The
    // first box's plane moves the last box's side the 1e-9 there, and that crossing came
    // the tolerance to rounding from it; the result's overlap rules refused it
    // `at_tolerance` forward and made it the other way round, the last box's plane taken.
    // `keepsApart`, which guards the tie against such a press, asked the operands' own
    // vertices and the edges with no pave on the group: the crossing was neither (its
    // edge has a pave on the group at the last box's bottom), and its foot lay on the
    // side's top edge to rounding, outside it at no band. A crossing apart from the group
    // is asked as a vertex, its foot over the face at D27's band: the first box's plane
    // presses the side to rounding. The two sides are one plane to rounding but not
    // exactly, so the group takes their middle (find kh, Leo 2026-12-16: a tie goes by
    // geometry, never by the operands' order), which the first box's plane, pressing the
    // side only to rounding, would move: refused `at_tolerance` either way round, where the
    // first operand's plane had been kept apart and the last box's taken, made. The step
    // either way round through the solids oracles, and the chain mirrored refused alike
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try iqSolids(IQ_LAST_TURN, 0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var joined = try iqJoined(&solids);
    defer joined.deinit();
    const forward = try booleanOutcome(&joined, &solids[3], .@"union");
    const swapped = try booleanOutcome(&solids[3], &joined, .@"union");
    try testing.expectEqual(BooleanOutcome{ .refused = .at_tolerance }, forward);
    try testing.expectEqualDeep(forward, swapped);
    _ = try expectStepEitherWay(&joined, &solids[3], &diag);
    const steps = [_]oracle.Step{
        .{ .other = solids[1], .op = .@"union" },
        .{ .other = solids[2], .op = .difference },
    };
    try oracle.expectMirroredRefused(&solids[0], &steps, &solids[3], .@"union", &diag);
}

test "Fuzz solids: a crossing apart from a coplanar group the tie moves a face to, the group's planes turned less and more and the side shifted, decided alike turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find iq's family: the last box turned by each of `IQ_LAST_TURNS` (none: the two
    // sides one plane exactly), the second box's side shifted by each of
    // `IQ_SECOND_SHIFTS`, every solid moved by each of the moves, the last step either way
    // round through the solids oracles, mirrored as not, turned or far made alike or
    // refused (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IQ_LAST_TURNS) |turn| for (IQ_SECOND_SHIFTS) |shift| {
        errdefer std.debug.print("the last box turned {e}, the second shifted {e}\n", .{ turn, shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d}\n", .{m});
            var solids = try iqSolids(turn, shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var joined = try iqJoined(&solids);
            defer joined.deinit();
            outcomes[m] = try expectStepEitherWay(&joined, &solids[3], &diag);
        }
        try expectMovedAlike(&outcomes);
    };
}

/// Find iq's solids (`IQ_FIRST` …), the last box turned `turn` about x, the second box
/// shifted `shift` more in y, each moved by `move` once placed: the two boxes, the hull
/// and the last box. The caller frees all four.
fn iqSolids(turn: f64, shift: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var first_shape = try boxFrom(IQ_FIRST[0], IQ_FIRST[1], tol, diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(IQ_SECOND[0], IQ_SECOND[1], tol, diag);
    defer second_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IQ_HULL, diag);
    defer hull_shape.deinit();
    var last_shape = try boxFrom(IQ_LAST[0], IQ_LAST[1], tol, diag);
    defer last_shape.deinit();
    var placed: [4]Body = undefined;
    var made: usize = 0;
    defer for (placed[0..made]) |*body| body.deinit();
    placed[0] = try placedAbout(&first_shape, vec.X3, 0, IQ_FIRST_MOVE, vec.ZERO3, diag);
    made += 1;
    placed[1] = try placedAbout(&second_shape, vec.X3, 0, IQ_SECOND_MOVE, vec.add(IQ_SECOND_NUDGE, .{ 0, shift, 0 }), diag);
    made += 1;
    placed[2] = try euPlaced(&hull_shape, 0, IQ_HULL_SCALE, IQ_HULL_MOVE, IQ_HULL_NUDGE, diag);
    made += 1;
    placed[3] = try placedAbout(&last_shape, vec.X3, turn, IQ_LAST_MOVE, vec.ZERO3, diag);
    made += 1;
    var out: [4]Body = undefined;
    var moved: usize = 0;
    errdefer for (out[0..moved]) |*body| body.deinit();
    for (&placed, &out) |*body, *o| {
        o.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        moved += 1;
    }
    return out;
}

/// The chain's first two steps on find iq's `solids` (`iqSolids`): (box ∪ box) − hull,
/// each made and sound.
fn iqJoined(solids: *const [4]Body) !Body {
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer first.deinit();
    return solid_boolean.tests.sound(&first, &solids[2], .difference);
}
test "Fuzz chains: a lens of an arc and a grown side within twice the zone across, the two sheets' features away from where they meet, is refused by the sketch intersection below the feature size either way round (find is)" {
    // Find is: the intersection kept a lens between a grown side and an arc that touched
    // its line, `IS_LENS_ACROSS` across: past the zone, so a face of the sheet, with no
    // vertex near an edge of the other sheet. Its extrusion laid the cap in its flat
    // side's plane, refused by the sweep since (50bb957a). The arc turns that near the
    // side between where the two cross: features of the two sheets within twice the zone
    // of each other away from where they meet, which the 2D booleans refuse
    // (`Overlay.nearAcrossInputs`; Leo 2026-12-10, the rule of 2026-12-04)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first = try ringsSheet(&IS_GROWN, &diag);
    defer first.deinit();
    var other = try ringsSheet(&IS_CUT, &diag);
    defer other.deinit();
    var grown = try offset.offset(talloc.allocator(), &first, IS_GROW, .square, std.math.floatTrueMin(f64), .{}, &diag);
    defer grown.deinit();
    try expectSound(&grown, &diag);
    for ([2][2]*const Body{ .{ &grown, &other }, .{ &other, &grown } }) |operands| {
        diag.clear();
        try testing.expectError(error.Degenerate, sketch_boolean.boolean(talloc.allocator(), &operands, .intersection, .{}, &diag));
        const found = diag.first().?;
        try testing.expectEqual(diagnostics.Code.below_feature_size, found.code);
        try testing.expectApproxEqAbs(IS_LENS_ACROSS, found.measured, IS_LENS_CLOSE);
        try testing.expectEqual(tol.xsect, found.threshold);
    }
}

test "Fuzz chains: find is's lens drawn as a sheet of its own, sound, is refused by its extrusion below the feature size" {
    // The lens the intersection kept (`IS_LENS_ENDS`, the side's piece and the arc), drawn
    // as one ring: a sound sheet, its edges meeting only at their ends. Extruded, its cap
    // lies in its flat side's plane by its arc, the arc between two corners of the side
    // within the intersection tolerance of its plane (`overlap.CurvedOnFace`): refused below
    // the solid's feature size, as a straight strip that thin is (bv)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const ring = [_]primitives.OutlineEdge{
        .{ .a = IS_LENS_ENDS[0], .b = IS_LENS_ENDS[1] },
        .{ .a = IS_LENS_ENDS[1], .b = IS_LENS_ENDS[0], .arc = .{ .c = IS_LENS_CENTRE, .r = IS_LENS_RADIUS, .ccw = true } },
    };
    var lens = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
    defer lens.deinit();
    try expectSound(&lens, &diag);
    diag.clear();
    try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &lens, .{ 0, 0, IS_HEIGHT }, .{}, &diag));
    const found = diag.first().?;
    try testing.expectEqual(diagnostics.Code.below_feature_size, found.code);
    try testing.expectApproxEqAbs(IS_LENS_ACROSS, found.measured, IS_LENS_CLOSE);
    try testing.expectEqual(2 * tol.xsect, found.threshold);
}

/// How find is's family makes its lens (`isLens`): the square and the disc either way
/// round, or the lens drawn as one ring.
const IsKind = enum { square_first, disc_first, drawn };

/// A lens between the top of `IS_SQUARE` and a unit disc dipping `dip` under it, made as
/// `kind` says by `op` (a drawn lens is the ring itself), moved by `move`.
fn isLens(kind: IsKind, op: sketch_boolean.Op, dip: f64, move: *const Affine, diag: *Diagnostics) !Body {
    if (kind == .drawn) {
        // The arc from the right end to the left through the disc's bottom, clockwise
        const half = @sqrt(dip * (2 - dip));
        const ring = [_]primitives.OutlineEdge{
            .{ .a = .{ -half, 0 }, .b = .{ half, 0 } },
            .{ .a = .{ half, 0 }, .b = .{ -half, 0 }, .arc = .{ .c = .{ 0, 1 - dip }, .r = 1, .ccw = false } },
        };
        var drawn = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
        defer drawn.deinit();
        return transform.transform(talloc.allocator(), &drawn, move, .{}, diag);
    }
    var square_shape = try primitives.polygon(talloc.allocator(), tol, &IS_SQUARE, diag);
    defer square_shape.deinit();
    var disc_shape = try primitives.circle(talloc.allocator(), tol, 1, diag);
    defer disc_shape.deinit();
    var square = try transform.transform(talloc.allocator(), &square_shape, move, .{}, diag);
    defer square.deinit();
    var disc = try transform.transform(talloc.allocator(), &disc_shape, &move.compose(&Affine.translate(.{ 0, 1 - dip, 0 })), .{}, diag);
    defer disc.deinit();
    const operands: [2]*const Body = if (kind == .square_first) .{ &square, &disc } else .{ &disc, &square };
    // Ending alike with the sheets reordered (`oracle.expectReorderedEnded`)
    const mark = diag.findings.items.len;
    var ended = sketch_boolean.boolean(talloc.allocator(), &operands, op, .{}, diag);
    errdefer if (ended) |*m| m.deinit() else |_| {};
    try oracle.expectReorderedEnded(&operands, .{ .boolean = op }, &ended, diag, mark);
    return ended;
}

test "Fuzz chains: a disc dipping under a square's top within twice the zone or past it is refused by every sketch boolean or made alike, its lens drawn alone refused by its extrusion or swept, mirrored, turned, far and either way round (find is's family)" {
    // Find is's lens alone, as thin as the find's and nearer and farther from twice the
    // zone: within it the disc's bottom turns that near the square's top between where the
    // two cross, refused by the union, the difference and the intersection either way
    // round (`Overlay.nearAcrossInputs`), the disc's seam inside the lens or not; drawn as
    // a ring of its own, a sound sheet whose extrusion is refused below the solid's
    // feature size (`overlap.CurvedOnFace`). Past it every boolean is made and sound, and
    // the lens swept is sound
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IS_THIN_DIPS ++ IS_WIDE_DIPS, 0..) |zones, n| for (std.enums.values(IsKind)) |kind| for (std.enums.values(sketch_boolean.Op)) |op| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (0..4) |quarter| for (IS_SHIFTS) |shift| {
        // A drawn lens is one sheet, whatever the boolean
        if (kind == .drawn and op != .intersection) continue;
        errdefer std.debug.print("{d} zones, {t}, {t}, mirror {d}, {d} quarter turns, shifted {any}: {f}\n", .{ zones, kind, op, side, quarter, shift, diag });
        const thin = n < IS_THIN_DIPS.len;
        const turn = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * std.math.pi / 2.0);
        const move = Affine.translate(shift).compose(&turn.compose(&mirror));
        diag.clear();
        const made = isLens(kind, op, zones * tol.zone, &move, &diag);
        if (thin and kind != .drawn) {
            try testing.expectError(error.Degenerate, made);
            try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
            continue;
        }
        var sheet = try made;
        defer sheet.deinit();
        try expectSound(&sheet, &diag);
        if (op != .intersection) continue;
        try testing.expectEqual(@as(usize, 1), sheet.counts().faces);
        diag.clear();
        const swept = sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, IS_HEIGHT }, .{}, &diag);
        if (thin) {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
            continue;
        }
        var solid = try swept;
        defer solid.deinit();
        var report = try check.run(talloc.allocator(), &solid, .global);
        defer report.deinit(talloc.allocator());
        try testing.expect(report.ok());
        try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
    };
}

test "Fuzz chains: two discs within twice the zone of each other and meeting nowhere, outside each other or one inside, are refused by every sketch boolean, past it made, mirrored, turned, far and either way round (find is's rule)" {
    // The 2D minimum feature size between two curves: a circle nearest another where it
    // turns, on the line of the two centres, with no vertex near either (`Overlay.
    // nearAcrossInputs`'s turns): unit discs `IS_DISC_GAPS` zones apart, and a disc of
    // `IS_INNER_RADIUS` inside a unit one that far from its rim, refused within twice the
    // zone by the union, the difference and the intersection either way round, made past it
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IS_DISC_GAPS, 0..) |zones, n| for ([_]bool{ false, true }) |inside| for ([_]bool{ false, true }) |swapped| for (std.enums.values(sketch_boolean.Op)) |op| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (0..4) |quarter| for (IS_SHIFTS) |shift| {
        errdefer std.debug.print("{d} zones, inside {}, swapped {}, {t}, mirror {d}, {d} quarter turns, shifted {any}: {f}\n", .{ zones, inside, swapped, op, side, quarter, shift, diag });
        const gap = zones * tol.zone;
        const turn = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * std.math.pi / 2.0);
        const move = Affine.translate(shift).compose(&turn.compose(&mirror));
        diag.clear();
        var big_shape = try primitives.circle(talloc.allocator(), tol, 1, &diag);
        defer big_shape.deinit();
        const small_radius: f64 = if (inside) IS_INNER_RADIUS else 1;
        var small_shape = try primitives.circle(talloc.allocator(), tol, small_radius, &diag);
        defer small_shape.deinit();
        // Outside: centres 2 + gap apart; inside: the small disc's rim `gap` short of the big one's
        const offset_x: f64 = if (inside) 1 - small_radius - gap else 2 + gap;
        var big = try transform.transform(talloc.allocator(), &big_shape, &move, .{}, &diag);
        defer big.deinit();
        var small = try transform.transform(talloc.allocator(), &small_shape, &move.compose(&Affine.translate(.{ offset_x, 0, 0 })), .{}, &diag);
        defer small.deinit();
        const operands: [2]*const Body = if (swapped) .{ &small, &big } else .{ &big, &small };
        const mark = diag.findings.items.len;
        var made = sketch_boolean.boolean(talloc.allocator(), &operands, op, .{}, &diag);
        oracle.expectReorderedEnded(&operands, .{ .boolean = op }, &made, &diag, mark) catch |err| {
            if (made) |*m| m.deinit() else |_| {}
            return err;
        };
        if (n < IS_DISC_NEAR) {
            try testing.expectError(error.Degenerate, made);
            try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
            continue;
        }
        var sheet = try made;
        defer sheet.deinit();
        try expectSound(&sheet, &diag);
    };
}
test "Fuzz solids: a sliver's bottom parallel to the slicing plane within the angle has no trace, a hole's corners and the front edge on the plane and its back under it, either way round and mirrored (find it)" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find it on 21e4f795 (run 319416): (plate − plate) − hull.
    // The difference of the plates is a sliver under the second's bottom, its own bottom
    // turned 1e-6 rad about x, and the hull cuts a hole through it. Sliced at 0.37 of its
    // height, 8.5e-5 over its bottom's front edge (a zone of 1e-4): the front edge and the
    // hole's floor on the plane, the bottom's back corners 1.85e-4 under it. The bottom is parallel to the plane within the angular tolerance,
    // falling from its edges on the plane by its vertices, but its plane's
    // trace, tilted by 1e-6 against a face 224 across (a rule of its own then), lay 85
    // behind its front, and the gaps along it between the hole's corners and the front's
    // ends, their middles in the bottom by its loops, were pieces of the section: the
    // outline open by 99 (`loop_not_closed`, IntersectionFailed). A face parallel to the
    // plane within the angle has no trace (`Section.face`): the section is the sliver less
    // the hole, holding what the result holds; the step either way round through the
    // solids oracles, and the chain mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try itSolids(IT_TURN, 0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
    defer first.deinit();
    var result = try solid_boolean.tests.sound(&first, &solids[2], .difference);
    defer result.deinit();
    var index = try solid_query.FaceIndex.build(talloc.allocator(), &result, &diag);
    defer index.deinit(talloc.allocator());
    const z = index.box.min[2] + oracle.SLICE_AT * index.box.size()[2];
    var cut = try section.slice(talloc.allocator(), &result, z, .{}, &diag);
    defer cut.deinit();
    try expectSound(&cut, &diag);
    // One face, the sliver's outline with the hole in it
    try testing.expectEqual(@as(usize, 1), cut.counts().faces);
    try testing.expectEqual(@as(usize, 2), cut.counts().loops);
    try oracle.expectSliceHolds(&result, &index, &cut, z, &diag);
    _ = try expectStepEitherWay(&first, &solids[2], &diag);
    const steps = [_]oracle.Step{
        .{ .other = solids[1], .op = .difference },
        .{ .other = solids[2], .op = .difference },
    };
    try oracle.expectMirrored(&solids[0], &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a sliver's bottom turned less and more within the angle and the sliver thinner and thicker, less a hull, decided alike and sliced as it holds itself turned, mirrored, far and either way round" {
    talloc.begin();
    defer talloc.end();
    // Find it's family: the first plate turned by each of `IT_TURNS`, the second plate's
    // nudge lifted by each of `IT_CUTTER_LIFTS`, every solid moved by each of the moves;
    // the plates' difference made and sound, then the step with the hull either way round
    // through the solids oracles, mirrored as not, turned or far made alike or refused
    // (D27), and the difference less the hull, where made, sliced as it holds itself
    // (`expectSliced`: an open outline is a find)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IT_TURNS) |turn| for (IT_CUTTER_LIFTS) |lift| {
        errdefer std.debug.print("the first plate turned {e}, the second lifted {e}\n", .{ turn, lift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try itSolids(turn, lift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
            defer first.deinit();
            outcomes[m] = try expectStepEitherWay(&first, &solids[2], &diag);
            if (outcomes[m][2] != .made) continue;
            var result = try solid_boolean.tests.sound(&first, &solids[2], .difference);
            defer result.deinit();
            try expectSliced(&result, &diag);
        }
        try expectMovedAlike(&outcomes);
    };
}

/// Find it's solids (`IT_PLATE`, `IT_CUTTER`, `IT_HULL` …), the first plate turned `turn`
/// about x, the second's nudge lifted `lift` more, each moved by `move` once placed: the two
/// plates and the hull. The caller frees all three.
fn itSolids(turn: f64, lift: f64, move: *const Affine, diag: *Diagnostics) ![3]Body {
    const coarse = tolerance.Tolerance.fromZone(IT_PLATE_ZONE);
    var plate_shape = try boxFrom(IT_PLATE[0], IT_PLATE[1], coarse, diag);
    defer plate_shape.deinit();
    var cutter_shape = try boxFrom(IT_CUTTER[0], IT_CUTTER[1], coarse, diag);
    defer cutter_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &IT_HULL, diag);
    defer hull_shape.deinit();
    var placed: [3]Body = undefined;
    var made: usize = 0;
    defer for (placed[0..made]) |*body| body.deinit();
    placed[0] = try placedAbout(&plate_shape, vec.X3, turn, vec.ZERO3, IT_PLATE_NUDGE, diag);
    made += 1;
    placed[1] = try placedAbout(&cutter_shape, vec.X3, 0, vec.ZERO3, vec.add(IT_CUTTER_NUDGE, .{ 0, 0, lift }), diag);
    made += 1;
    placed[2] = try placedAbout(&hull_shape, vec.X3, 0, IT_HULL_MOVE, IT_HULL_NUDGE, diag);
    made += 1;
    var out: [3]Body = undefined;
    var moved: usize = 0;
    errdefer for (out[0..moved]) |*body| body.deinit();
    for (&placed, &out) |*body, *o| {
        o.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        moved += 1;
    }
    return out;
}

test "Fuzz chains: find is's lens at twice the zone across to rounding is refused at the tolerance by every sketch boolean and, drawn alone, by its extrusion, mirrored, turned, far and either way round (find is's band)" {
    // The disc dipping `IS_AT_DIP` zones under the square's top, its bottom twice the zone
    // from the top to rounding: the 2D rule's limit (`Overlay.nearAcrossInputs`) and, the
    // lens drawn alone and extruded, the reach its arc lies in its side's plane by
    // (`curve_surface.liesIn`, which `curvePlane` and the overlap rules share): refused
    // `at_tolerance` in every placement, never made in one and refused in another
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (std.enums.values(IsKind)) |kind| for (std.enums.values(sketch_boolean.Op)) |op| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (0..4) |quarter| for (IS_SHIFTS) |shift| {
        if (kind == .drawn and op != .intersection) continue;
        errdefer std.debug.print("{t}, {t}, mirror {d}, {d} quarter turns, shifted {any}: {f}\n", .{ kind, op, side, quarter, shift, diag });
        const turn = Affine.rotate(vec.Z3, @as(f64, @floatFromInt(quarter)) * std.math.pi / 2.0);
        const move = Affine.translate(shift).compose(&turn.compose(&mirror));
        diag.clear();
        const made = isLens(kind, op, IS_AT_DIP * tol.zone, &move, &diag);
        if (kind != .drawn) {
            try testing.expectError(error.Degenerate, made);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
            continue;
        }
        var sheet = try made;
        defer sheet.deinit();
        try expectSound(&sheet, &diag);
        diag.clear();
        try testing.expectError(error.Degenerate, sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, IS_HEIGHT }, .{}, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
    };
}

/// The hulls of the find's sheet (`hull_test.ixSheet` or `iySheet`) in place and with
/// the chain moved whole by `turn` about z and `shift`, as the fuzzer moved it.
fn hullsInPlaceAndMoved(comptime sheetOf: anytype, turn: f64, shift: [3]f64, diag: *Diagnostics) ![2]Body {
    const move = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, turn));
    var hulls: [2]Body = undefined;
    for ([_]Affine{ Affine.identity, move }, &hulls, 0..) |m, *h, k| {
        errdefer for (hulls[0..k]) |*made| made.deinit();
        var sheet = try sheetOf(&m, diag);
        defer sheet.deinit();
        h.* = try sketch_hull.hull(talloc.allocator(), &.{&sheet}, .{}, diag);
    }
    return hulls;
}

test "Fuzz chains: a tangent landing where a circle is touched from inside, at the vertex its arcs meet, is one piece of the hull moved whole, the arc not left off for a piece of no length (find ix)" {
    // Moved, the tangent from (0, 6) landed on the arc ending at the touch by a rounding,
    // a piece of no length: measured against that arc's own last vertex it was left off,
    // and the walk taken again went from (0, 6) to the inner circle (the tie at the touch
    // by the sign of a rounding) and, inside the outer one, never reached it: 45.40 for
    // 55.63. A vertex is no candidate against its own circles, the circle touching from
    // inside is bound to the outer one (`Walk.bind`), and the walk is exact
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hulls = try hullsInPlaceAndMoved(hull_test.ixSheet, hull_test.IX_TURN, hull_test.IX_SHIFT, &diag);
    defer for (&hulls) |*h| h.deinit();
    try testing.expectApproxEqAbs(IX_AREA, try areaOf(&hulls[0]), IXY_AREA_CLOSE);
    try testing.expectApproxEqAbs(IX_AREA, try areaOf(&hulls[1]), IXY_AREA_CLOSE);
    try testing.expectEqual(hulls[0].counts(), hulls[1].counts());
}

test "Fuzz chains: a round corner of two zones split by its seam is one piece of the hull moved whole, as in place (find iy)" {
    // Turned π, the seam (to +x of the centre) fell on the corner's arc about (0, 3): its
    // two pieces, each measured against its own chord (2.1e-6 and 9.7e-6), were left off
    // where the whole corner passes its neighbours' line by 2.04; the hull lost the corner
    // and its seam became a vertex of it, and grown 1 with miters it was 67.05 for 66.88.
    // A circle record is one element, whatever splits it; the corner, 5.9e-6 over its
    // chord, is that chord in every frame (`Walk.outline`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hulls = try hullsInPlaceAndMoved(hull_test.iySheet, hull_test.IY_TURN, hull_test.IY_SHIFT, &diag);
    defer for (&hulls) |*h| h.deinit();
    try testing.expectApproxEqAbs(try areaOf(&hulls[0]), try areaOf(&hulls[1]), IXY_AREA_CLOSE);
    for (&hulls) |*h| {
        var grown = try offset.offset(talloc.allocator(), h, IY_GROW, .miter, IY_MITER, .{}, &diag);
        defer grown.deinit();
        try testing.expectApproxEqAbs(IY_AREA, try areaOf(&grown), IXY_AREA_CLOSE);
    }
}

test "Fuzz chains: an arc leaving a vertex at the walk's direction, the line from the circle before tangent to it there, is taken at once, in place as moved whole, and hulled again (find iz)" {
    // In place the line from the circle about (5.5, 1.5) to (5, 3) is tangent there to the
    // arc about (4, 2) leaving it, exactly: that arc, at the walk's direction to rounding,
    // was compared with the others by the sign of a rounding, lost to the circle the walk
    // came from, and the walk left the arc out, a hull of 2.01 for a sheet of 6.54. Moved
    // whole the rounding put the direction within the arc's range and it was taken at
    // once (7.52). The walk's current is the exact maximum just past its direction, its
    // ties by value, slope, radius and index (`Walk.aboveAt`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try hull_test.izSheet(&Affine.identity, &diag);
    defer sheet.deinit();
    try testing.expectApproxEqAbs(IZ_SHEET_AREA, try areaOf(&sheet), IXY_AREA_CLOSE);
    var hulls = try hullsInPlaceAndMoved(hull_test.izSheet, hull_test.IZ_TURN, hull_test.IZ_SHIFT, &diag);
    defer for (&hulls) |*h| h.deinit();
    for (&hulls) |*h| {
        try testing.expectApproxEqAbs(IZ_AREA, try areaOf(h), IXY_AREA_CLOSE);
        var again = try sketch_hull.hull(talloc.allocator(), &.{h}, .{}, &diag);
        defer again.deinit();
        try testing.expectApproxEqAbs(IZ_AREA, try areaOf(&again), IXY_AREA_CLOSE);
    }
}

test "Fuzz chains: a line tangent to an arc's circle at its last vertex lands on that vertex, not on a piece of no length, in place as moved whole, and hulled again (finds ja and jd)" {
    // From (3, 5) the line down to (3, 2) touches the circle about (6, 2) of radius 3
    // exactly at its arc's last vertex. Moved, the rounding put the touch within the arc's
    // range: a piece of no length, the walk going on from it to (3, 2) as its own last
    // vertex, so the arc from (6, 5) to (3, 5) had both neighbours at (3, 2), 1e-13 apart;
    // their line, pointed by the rounding, put the arc within the zone of it (0) and it was
    // left off, the hull the triangle of the vertices (4.5 for 6.49; find jd on main, the
    // same chain). The walk leaves nothing off: its events are exact, the arc's domain ends
    // where its own vertex's begins
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var hulls = try hullsInPlaceAndMoved(hull_test.jaSheet, hull_test.JA_TURN, hull_test.JA_SHIFT, &diag);
    defer for (&hulls) |*h| h.deinit();
    for (&hulls) |*h| {
        try testing.expectApproxEqAbs(JA_AREA, try areaOf(h), IXY_AREA_CLOSE);
        try testing.expect(try areaOf(h) > JA_TRIANGLE);
        var again = try sketch_hull.hull(talloc.allocator(), &.{h}, .{}, &diag);
        defer again.deinit();
        try testing.expectApproxEqAbs(JA_AREA, try areaOf(&again), IXY_AREA_CLOSE);
    }
}

test "Fuzz chains: a hull whose corner is where a line touches one circle at its arc's last vertex and another at its arc's first, turned 1e-6, is the hull in place, and so is the chain's last hull (finds jb and je)" {
    // The first hull's corner (2, 6): the line from (5, 6) touches the circle about (2, 3)
    // of radius 3 there, at its arc's last vertex, and the line down to (2, 3) touches the
    // circle about (5, 3) at its arc's first. Turned 1e-6 the walk landed on the first
    // circle's piece of no length and went on to (2, 6) as its last vertex: the big circle's
    // run had both neighbours at (2, 6), their line pointed by the rounding, and the run was
    // left off (lead −3e-6), the hull 10.28 for 30.21 and the chain's last 10.28 for 26.28
    // (find je on main, the same chain; find ja's case)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var firsts = try hullsInPlaceAndMoved(hull_test.jbFirst, hull_test.JB_TURN, hull_test.JB_SHIFT, &diag);
    defer for (&firsts) |*h| h.deinit();
    for (&firsts) |*h| try testing.expectApproxEqAbs(JB_FIRST_AREA, try areaOf(h), IXY_AREA_CLOSE);
    var lasts = try hullsInPlaceAndMoved(hull_test.jbSheet, hull_test.JB_TURN, hull_test.JB_SHIFT, &diag);
    defer for (&lasts) |*h| h.deinit();
    for (&lasts) |*h| try testing.expectApproxEqAbs(JB_AREA, try areaOf(h), IXY_AREA_CLOSE);
}

/// Find jf's chain moved by `move`: `JF_FIRST` ∪ `JF_SECOND` (the other way round when
/// `swapped`), shrunk `JF_SHRINK` round; each sheet sound and the shrunk one within the
/// union, its area that of its intersection with it. The caller frees the shrunk sheet.
fn jfShrunk(move: *const Affine, swapped: bool, diag: *Diagnostics) !Body {
    var first_shape = try ringsSheet(&JF_FIRST, diag);
    defer first_shape.deinit();
    var second_shape = try ringsSheet(&JF_SECOND, diag);
    defer second_shape.deinit();
    var first = try transform.transform(talloc.allocator(), &first_shape, move, .{}, diag);
    defer first.deinit();
    var second = try transform.transform(talloc.allocator(), &second_shape, move, .{}, diag);
    defer second.deinit();
    const operands: [2]*const Body = if (swapped) .{ &second, &first } else .{ &first, &second };
    var joined = try sketch_boolean.boolean(talloc.allocator(), &operands, .@"union", .{}, diag);
    defer joined.deinit();
    try expectSound(&joined, diag);
    var shrunk = try offset.offset(talloc.allocator(), &joined, JF_SHRINK, .round, JF_LIMIT, .{}, diag);
    errdefer shrunk.deinit();
    try expectSound(&shrunk, diag);
    var both = try sketch_boolean.boolean(talloc.allocator(), &.{ &shrunk, &joined }, .intersection, .{}, diag);
    defer both.deinit();
    try testing.expectApproxEqAbs(try areaOf(&shrunk), try areaOf(&both), JF_AREA_CLOSE);
    return shrunk;
}

test "Fuzz chains: a union shrunk round whose band has three curves crossing pairwise within the zone of one another's circles keeps nothing outside the union (find jf)" {
    // The first crossing's two pieces, each ending on the other's circle, were put in the
    // halves about it by their stored circles' tangents and ordered within a half by their
    // chords, 54° the other way round: the band's map had genus one, its windings wrong
    // across the faces about it, and two pieces of the union's outside, 0.0495 of area,
    // were kept. A piece within the zone of the axis goes in its half as `endSide` reads it
    // against a line along the axis (`Leaving.upperHalf`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var shrunk = try jfShrunk(&Affine.identity, false, &diag);
    defer shrunk.deinit();
    try testing.expectApproxEqAbs(JF_AREA, try areaOf(&shrunk), JF_AREA_CLOSE);
}

test "Fuzz chains: find jf's union shrunk round is within the union and of one area turned, mirrored, far and either way round (find jf's family)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (JF_TURNS) |angle| for (test_moves.PLANE_MIRRORS, 0..) |mirror, side| for (JF_SHIFTS) |shift| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("turned {d}, mirror {d}, shifted {any}, swapped {}: {f}\n", .{ angle, side, shift, swapped, diag });
        const move = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, angle).compose(&mirror));
        var shrunk = try jfShrunk(&move, swapped, &diag);
        defer shrunk.deinit();
        try testing.expectApproxEqAbs(JF_AREA, try areaOf(&shrunk), JF_AREA_CLOSE);
    };
}

/// Find jg's sheet: `JG_RING` grown and shrunk as the chain did, the small triangle.
fn jgSmall(diag: *Diagnostics) !Body {
    var ring = try primitives.polygon(talloc.allocator(), tol, &JG_RING, diag);
    defer ring.deinit();
    var grown = try offset.offset(talloc.allocator(), &ring, JG_GROW, .round, JG_GROW_MITER, .{}, diag);
    defer grown.deinit();
    return offset.offset(talloc.allocator(), &grown, JG_SHRINK, .miter, JG_SHRINK_MITER, .{}, diag);
}

/// The crossings of the segment from `o` to `e` with `solid`, both ends outside it, as the
/// chain fuzzer checks its rays (`fuzz_test.zig`'s `expectQueries`): the running count of
/// entries less exits at 0 or 1 and ending at 0, and at the segment's middle the middle's
/// containment when that is off the boundary. Each crossing's sign into `out` (at most
/// its length), the count returned.
fn jgCrossings(solid: *const Body, index: *const solid_query.FaceIndex, o: vec.Vec3, e: vec.Vec3, out: []i32, diag: *Diagnostics) !usize {
    const hits = try solid_query.raycast.cast(talloc.allocator(), solid, index, o, e, .{}, diag);
    defer talloc.allocator().free(hits);
    errdefer {
        std.debug.print("ray {any} → {any}:", .{ o, e });
        for (hits) |h| std.debug.print(" ({d}, {d})", .{ h.t, h.crossing });
        std.debug.print("\n", .{});
    }
    try testing.expect(hits.len <= out.len);
    const mid_t = vec.distance(o, e) / 2;
    var count: i32 = 0;
    var at_mid: ?i32 = null;
    for (hits, 0..) |h, k| {
        if (at_mid == null and h.t > mid_t) at_mid = count;
        count += h.crossing;
        try testing.expect(count == 0 or count == 1);
        out[k] = h.crossing;
    }
    try testing.expectEqual(@as(i32, 0), count);
    const place = try solid_query.point_in_body.classify(talloc.allocator(), solid, index, vec.lerp(o, e, 0.5), .{}, diag);
    if (place != .boundary) try testing.expectEqual(@as(i32, @intFromBool(place == .inside)), at_mid orelse 0);
    return hits.len;
}

test "Fuzz chains: a ray within the zone of a prism's edge from cap to cap is one place on the boundary, a touch, not an entry with no exit (find jg)" {
    // The ray met the bottom cap and the top cap on their boundary and passed the corner's
    // vertical edge all the way up: one run of candidates, each on the face of the one
    // before, from t = 1 to t = 3. The side after it was sampled halfway from the run's
    // first candidate to the segment's end, at t = 2.5, still on the edge, so counted in:
    // an entry at the bottom and no exit. A run is the interval from its first candidate
    // to its last, its sides sampled outside it (`raycast.Sides.span`): a touch
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var small = try jgSmall(&diag);
    defer small.deinit();
    try testing.expectEqual(@as(usize, 3), small.counts().edges);
    try testing.expectApproxEqAbs(JG_SMALL_AREA, try areaOf(&small), JG_AREA_CLOSE);
    var solid = try sweep.extrude(talloc.allocator(), &small, .{ 0, 0, JG_HEIGHT }, .{}, &diag);
    defer solid.deinit();
    var index = try solid_query.FaceIndex.build(talloc.allocator(), &solid, &diag);
    defer index.deinit(talloc.allocator());
    var crossings: [4]i32 = undefined;
    const n = try jgCrossings(&solid, &index, .{ JG_RAY[0], JG_RAY[1], -JG_REACH }, .{ JG_RAY[0], JG_RAY[1], JG_HEIGHT + JG_REACH }, &crossings, &diag);
    try testing.expectEqualSlices(i32, &.{ 1, -1 }, crossings[0..n]);
}

test "Fuzz chains: rays within the zone of a prism's side or edge, along it from cap to cap or from end to end, and just past the zone, decided alike mirrored, turned and far (find jg's family)" {
    // Vertical rays at each side's ends and middle and horizontal rays along each side at
    // mid height, `JG_ACROSS` zones across it, on the find's prism and on `JG_RING`'s:
    // within the zone each lies on the boundary from where it meets the prism to where it
    // leaves, one place, a touch; past the zone outside it misses, inside it crosses
    // cleanly in and out. Every ray's crossings are the same under every move
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var ring = try primitives.polygon(talloc.allocator(), tol, &JG_RING, &diag);
    defer ring.deinit();
    var small = try jgSmall(&diag);
    defer small.deinit();
    for ([_]*const Body{ &small, &ring }, 0..) |sheet, which| {
        var corners: [3]Vec2 = undefined;
        var at: usize = 0;
        for (sheet.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            const p = sheet.point(.of(@intCast(i)));
            corners[at] = .{ p[0], p[1] };
            at += 1;
        }
        try testing.expectEqual(@as(usize, 3), at);
        // Counterclockwise, so a side's inward normal is to its left
        const turn = (corners[1][0] - corners[0][0]) * (corners[2][1] - corners[0][1]) - (corners[1][1] - corners[0][1]) * (corners[2][0] - corners[0][0]);
        if (turn < 0) std.mem.swap(Vec2, &corners[1], &corners[2]);
        var shape = try sweep.extrude(talloc.allocator(), sheet, .{ 0, 0, JG_HEIGHT }, .{}, &diag);
        defer shape.deinit();
        var in_place: [3][3 + 1][JG_ACROSS.len][4]i32 = undefined;
        var in_place_n: [3][3 + 1][JG_ACROSS.len]usize = undefined;
        for (MOVES, 0..) |move, m| {
            var solid = try transform.transform(talloc.allocator(), &shape, &move, .{}, &diag);
            defer solid.deinit();
            var index = try solid_query.FaceIndex.build(talloc.allocator(), &solid, &diag);
            defer index.deinit(talloc.allocator());
            for (0..3) |side| for (0..4) |kind| for (JG_ACROSS, 0..) |across, s| {
                errdefer std.debug.print("{s} prism, move {d}, side {d}, ray kind {d}, {d} zones across: {f}\n", .{ if (which == 0) "the find's" else "the ring's", m, side, kind, across, diag });
                const a = corners[side];
                const b = corners[(side + 1) % 3];
                const along = vec.normalized2(vec.sub2(b, a)).?;
                const shift = vec.scale2(vec.perp2(along), across * tol.zone);
                // Kinds 0 to 2: vertical at the side's start, middle and end; 3: along it
                const o: vec.Vec3, const e: vec.Vec3 = if (kind < 3) blk: {
                    const q = vec.add2(vec.add2(a, vec.scale2(vec.sub2(b, a), @as(f64, @floatFromInt(kind)) / 2)), shift);
                    break :blk .{ .{ q[0], q[1], -JG_REACH }, .{ q[0], q[1], JG_HEIGHT + JG_REACH } };
                } else blk: {
                    const from = vec.add2(vec.add2(a, vec.scale2(along, -JG_REACH)), shift);
                    const to = vec.add2(vec.add2(b, vec.scale2(along, JG_REACH)), shift);
                    break :blk .{ .{ from[0], from[1], JG_HEIGHT / 2 }, .{ to[0], to[1], JG_HEIGHT / 2 } };
                };
                var crossings: [4]i32 = undefined;
                const n = try jgCrossings(&solid, &index, move.point(o), move.point(e), &crossings, &diag);
                if (m == 0) {
                    in_place[side][kind][s] = crossings;
                    in_place_n[side][kind][s] = n;
                    continue;
                }
                try testing.expectEqualSlices(i32, in_place[side][kind][s][0..in_place_n[side][kind][s]], crossings[0..n]);
            };
        }
    }
}

test "Fuzz solids: a crossing at an edge's reach to rounding, its foot at the end's strip, is asked by the one reading of the edge and refused, either way round and mirrored (find jh)" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find jh on 66ff8931: (hull − hull) ∪ box. The box's side
    // lies the tolerance and a band (5.7e-14) under the first hull's corner, and edge–face
    // crosses one of the corner's edges with it 2e-5 and 5.69e-14 (exactly) from the
    // corner's other edge, its foot as far from that edge's end. Vertex–edge read the
    // crossing 2.0000000056974443e-5 from the edge, its foot on the line through the merged
    // ends taken from the edge's start (`along`'s own reading), apart past D27's band by a
    // hair; the canary read it 2.00000000567524e-5, from the end nearer it
    // (`incidence.segmentDistance`, as `stripAt` and a weld read it), at the reach to
    // rounding: a pair never asked, the boolean stopped (`pave misread`). One reading of a
    // point against an edge (`Paves.edgeDistance`, `Paves.lineDistance`): every operation
    // refused `at_tolerance`, alike either way round and mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try jhSolids(0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
    defer first.deinit();
    const refused: BooleanOutcome = .{ .refused = .at_tolerance };
    const outcomes = try expectStepEitherWay(&first, &solids[2], &diag);
    for (outcomes) |outcome| try testing.expectEqual(refused, outcome);
    try testing.expectEqual(refused, try booleanOutcome(&solids[2], &first, .difference));
    const steps = [_]oracle.Step{.{ .other = solids[1], .op = .difference }};
    for (oracle.OPS) |op| try oracle.expectMirroredRefused(&solids[0], &steps, &solids[2], op, &diag);
}

test "Fuzz solids: a crossing at, within and beyond an edge's reach with its foot at the end's strip, the first hull against the box shifted, decided alike mirrored, turned, far and either way round (find jh's family)" {
    talloc.begin();
    defer talloc.end();
    // Find jh's family: the first hull against the box shifted in y by each of
    // `JH_BOX_SHIFTS` (the corner's depth over the box's side, the crossing's distance
    // from the corner's other edge and its foot's from that edge's end, all d), every solid
    // moved by each of the moves, the step either way round through the solids oracles,
    // mirrored as not, turned or far made alike or refused (D27); in place as
    // `JH_IN_PLACE` says. The second hull lies away from the corner and decides nothing
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (JH_BOX_SHIFTS, JH_IN_PLACE) |shift, in_place| {
        errdefer std.debug.print("the box shifted {e} in y\n", .{shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try jhSolids(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&solids[0], &solids[2], &diag);
        }
        try expectMovedAlike(&outcomes);
        for (outcomes[0], in_place) |outcome, expected| {
            if (expected) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
        }
    }
}

/// Find jh's solids (`JH_FIRST`, `JH_SECOND`, `JH_BOX` …), the box shifted `shift` more in
/// y, each moved by `move` once placed: the first hull, the second and the box. The caller
/// frees all three.
fn jhSolids(shift: f64, move: *const Affine, diag: *Diagnostics) ![3]Body {
    var first_shape = try solid_hull.hull(talloc.allocator(), tol, &JH_FIRST, diag);
    defer first_shape.deinit();
    var second_shape = try solid_hull.hull(talloc.allocator(), tol, &JH_SECOND, diag);
    defer second_shape.deinit();
    var box_shape = try boxFrom(JH_BOX[0], JH_BOX[1], tol, diag);
    defer box_shape.deinit();
    var placed: [3]Body = undefined;
    var made: usize = 0;
    defer for (placed[0..made]) |*body| body.deinit();
    placed[0] = try placedAbout(&first_shape, vec.Z3, 0, vec.ZERO3, JH_FIRST_NUDGE, diag);
    made += 1;
    placed[1] = try placedAbout(&second_shape, vec.Z3, 0, JH_SECOND_MOVE, JH_SECOND_NUDGE, diag);
    made += 1;
    placed[2] = try placedAbout(&box_shape, vec.Z3, 0, JH_BOX_MOVE, vec.add(JH_BOX_NUDGE, .{ 0, shift, 0 }), diag);
    made += 1;
    var out: [3]Body = undefined;
    var moved: usize = 0;
    errdefer for (out[0..moved]) |*body| body.deinit();
    for (&placed, &out) |*body, *o| {
        o.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        moved += 1;
    }
    return out;
}

/// The nearest of `body`'s vertices to `p`, its distance.
fn nearestVertex(body: *const Body, p: Vec2) f64 {
    var nearest: f64 = std.math.inf(f64);
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const q = body.point(.of(@intCast(i)));
        nearest = @min(nearest, vec.distance2(p, .{ q[0], q[1] }));
    }
    return nearest;
}

test "Fuzz chains: an arc whose vertex the weld put inside its circle, grown by the find's distance, is refused at the tolerance, and grown a little more its hull is convex (find jj)" {
    // The find: the grown sheet's arc about (3, 3) ended at its vertex, 8.9e-6 inside the
    // circle at (0, 5.00002), and the bevel's end after it lay 4.6e-6 above that vertex along
    // the arc's end direction, under the circle: the hull turned right there by 10.4°. The
    // arc's own end is an element of the walk (`Walk.addEnds`), and the hull was convex.
    // Grown by the find's distance, the sheet has an edge 2.000000000002868e-5 long, 2.9e-18
    // over the minimum feature size: at it to rounding, refused (`at_tolerance`, D27; the
    // checker's edge-length rule a verdict since find ky's review). Grown `JJ_NEAR_GROW`,
    // clear of that band, the sheet is made and its hull convex, twice over, in every frame
    // (find la)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try ringsSheet(&JJ_RINGS, &diag);
    defer sheet.deinit();
    try testing.expectError(error.Degenerate, offset.offset(talloc.allocator(), &sheet, JJ_GROW, .bevel, JJ_MITER, .{}, &diag));
    try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
    diag.clear();
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}: {f}\n", .{ move.name, &diag });
        var moved = try transform.transform(talloc.allocator(), &sheet, &move.affine, .{}, &diag);
        defer moved.deinit();
        var grown = try offset.offset(talloc.allocator(), &moved, JJ_NEAR_GROW, .bevel, JJ_MITER, .{}, &diag);
        defer grown.deinit();
        try expectMovedStep(&grown, &diag);
        var h = try sketch_hull.hull(talloc.allocator(), &.{&grown}, .{}, &diag);
        defer h.deinit();
        try expectMovedStep(&h, &diag);
        try testing.expect(try query.isConvex(&h, &diag));
        var again = try sketch_hull.hull(talloc.allocator(), &.{&h}, .{}, &diag);
        defer again.deinit();
        try testing.expect(try query.isConvex(&again, &diag));
        try testing.expectApproxEqAbs(try areaOf(&h), try areaOf(&again), IXY_AREA_CLOSE);
    }
}

test "Fuzz chains: the rings of find jj offset by about the zone with each join are made or refused alike in every frame, the sheet turned over too (find la)" {
    // Grown 2.1e-5 with bevels: made in place, refused `limit_exceeded` mirrored in z (the
    // sheet's other side offset, `offset.facesDown`) and `below_feature_size` 3e5 out (two
    // corners as near a crossing, `weld_set`). Alike but for a distance at its band's edge,
    // refused at the tolerance where another frame's rounding clears it (D27)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try ringsSheet(&JJ_RINGS, &diag);
    defer sheet.deinit();
    for (LA_OFFSETS) |delta| for (LA_JOINS) |join| {
        var made: ?f64 = null;
        var refused: ?diagnostics.Code = null;
        for (test_moves.MOVES) |move| {
            errdefer std.debug.print("offset {e} {t}, {s}: {f}\n", .{ delta, join, move.name, &diag });
            var moved = try transform.transform(talloc.allocator(), &sheet, &move.affine, .{}, &diag);
            defer moved.deinit();
            diag.clear();
            var out = offset.offset(talloc.allocator(), &moved, delta, join, JJ_MITER, .{}, &diag) catch |err| {
                _ = try clean(err);
                const code = diag.first().?.code;
                diag.clear();
                if (code == .at_tolerance) continue;
                try testing.expectEqual(null, made);
                if (refused) |r| try testing.expectEqual(r, code) else refused = code;
                continue;
            };
            defer out.deinit();
            try expectMovedStep(&out, &diag);
            const area = try areaOf(&out);
            try testing.expectEqual(null, refused);
            if (made) |a| try testing.expectApproxEqAbs(a, area, LA_AREA_CLOSE) else made = area;
        }
        // The find's own offset is made, in every frame
        if (delta == JJ_NEAR_GROW and join == .bevel) try testing.expect(made != null);
    };
}

test "Fuzz chains: a vertex ending one chain of a circle's arcs, outside the circle by a rounding, takes its tangent to the circle's next chain, and the hull is convex (find kd)" {
    // The corner ends the first chain and is no end of the second: less its own chain's
    // directions alone, it competes with the second (`Walk.ownChain`), and the walk takes
    // its tangent to it, exactly
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try ringsSheet(&KD_RINGS, &diag);
    defer sheet.deinit();
    var grown = try offset.offset(talloc.allocator(), &sheet, KD_GROW, .square, KD_MITER, .{}, &diag);
    defer grown.deinit();
    try expectSound(&grown, &diag);
    try testing.expect(nearestVertex(&grown, KD_CORNER) <= KD_CORNER_CLOSE);
    try testing.expect(nearestVertex(&grown, KD_START) <= KD_CORNER_CLOSE);
    var h = try sketch_hull.hull(talloc.allocator(), &.{&grown}, .{}, &diag);
    defer h.deinit();
    try expectSound(&h, &diag);
    try testing.expect(try query.isConvex(&h, &diag));
    try testing.expectApproxEqAbs(KD_AREA, try areaOf(&h), IXY_AREA_CLOSE);
    try testing.expect(nearestVertex(&h, KD_CORNER) <= KD_CORNER_CLOSE);
    try testing.expect(nearestVertex(&h, KD_TANGENT) <= KD_CORNER_CLOSE);
    try testing.expectApproxEqAbs(KD_RADIUS, vec.distance2(KD_TANGENT, KD_CENTRE), KD_CORNER_CLOSE);
    try testing.expect(try query.contains(&h, KD_START, 0, &diag));
    var again = try sketch_hull.hull(talloc.allocator(), &.{&h}, .{}, &diag);
    defer again.deinit();
    try testing.expect(try query.isConvex(&again, &diag));
    try testing.expectApproxEqAbs(KD_AREA, try areaOf(&again), IXY_AREA_CLOSE);
}

/// Find ji's operands (`JI_FIRST_AT` …), each moved by `move` once placed: the union of
/// the two walls and the hull, made and sound, and the box.
fn jiOperands(move: *const Affine, diag: *Diagnostics) ![2]Body {
    var first_shape = try euWall(JI_FIRST_AT, JI_FIRST_LO, JI_FIRST_HI, JI_FIRST_XSECTS, diag);
    defer first_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &JI_HULL, diag);
    defer hull_shape.deinit();
    var second_shape = try euWall(JI_SECOND_AT, JI_SECOND_LO, JI_SECOND_HI, JI_FIRST_XSECTS, diag);
    defer second_shape.deinit();
    var box_shape = try boxFrom(JI_BOX[0], JI_BOX[1], tol, diag);
    defer box_shape.deinit();
    const placed = [_]struct { shape: *const Body, axis: vec.Vec3, turn: f64, move: vec.Vec3, nudge: vec.Vec3 }{
        .{ .shape = &first_shape, .axis = vec.Y3, .turn = JI_FIRST_TURN, .move = JI_FIRST_MOVE, .nudge = vec.ZERO3 },
        .{ .shape = &hull_shape, .axis = vec.X3, .turn = JI_HULL_TURN, .move = JI_HULL_MOVE, .nudge = JI_HULL_NUDGE },
        .{ .shape = &second_shape, .axis = vec.Y3, .turn = 0, .move = vec.ZERO3, .nudge = JI_SECOND_NUDGE },
        .{ .shape = &box_shape, .axis = vec.Y3, .turn = 0, .move = JI_BOX_MOVE, .nudge = JI_BOX_NUDGE },
    };
    var solids: [placed.len]Body = undefined;
    var made: usize = 0;
    defer for (solids[0..made]) |*body| body.deinit();
    for (placed, &solids) |at, *solid| {
        var here = try placedAbout(at.shape, at.axis, at.turn, at.move, at.nudge, diag);
        defer here.deinit();
        solid.* = try transform.transform(talloc.allocator(), &here, move, .{}, diag);
        made += 1;
    }
    var first = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer first.deinit();
    var joined = try solid_boolean.tests.sound(&first, &solids[2], .@"union");
    errdefer joined.deinit();
    return .{ joined, try solids[3].clone(talloc.allocator()) };
}

/// Whether every void of `body` lies in one of its solids (`overlap.Solids`).
fn jiVoidsOwned(body: *const Body, diag: *Diagnostics) !bool {
    var solids = try solid_overlap.Solids.init(talloc.allocator(), body, .{}, diag);
    defer solids.deinit(talloc.allocator());
    for (body.shells.items, solids.owner) |shell, owner| {
        if (shell.tombstone or shell.kind != .void) continue;
        if (owner == solid_overlap.NO_SOLID) return false;
    }
    return true;
}

test "Fuzz solids: a void's point on a face's plane past its far edges, in the sliver of an edge 2e-5 over that plane between faces 1e-6 rad apart, is classified, not retried past the table (find ji)" {
    // The box ∪ the joined walls and hull, the box first: the union's void has a face in
    // the box's top's plane, in a notch of the top past its far edges. The top meets the
    // first wall's top 1e-6 rad off it at an edge 2e-5 over the top's plane, a sliver 20
    // units wide across the top and past it, and the void's point, 1.33 from that edge and
    // 0.58 from the top's nearest edge, lay in it: every ray from it met the top at its
    // start, on the boundary, and was retried, past the table (`limit_exceeded`). The
    // strip beside that edge that is boundary and no face's is the lift wide
    // (`in_face.drawnSide`), not as far as the planes run by each other: the point is not in it,
    // and the void is the union's
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var operands = try jiOperands(&Affine.identity, &diag);
    defer for (&operands) |*body| body.deinit();
    var swapped = try solid_boolean.tests.sound(&operands[1], &operands[0], .@"union");
    defer swapped.deinit();
    try testing.expect(try jiVoidsOwned(&swapped, &diag));
    try expectStepWith(&operands[0], &operands[1], &diag);
}

/// Find ji's family (`jiStep`): box `JI_STEP_LOW`, box `JI_STEP_HIGH` lifted by `lift`
/// and turned `turn` about y through `JI_STEP_HINGE` (over the low top's edge its top
/// `lift` over the low top's plane, the planes `turn` apart), and the tower
/// `JI_STEP_TOWER` on the low top, each moved by `move`, united.
fn jiStep(lift: f64, turn: f64, move: *const Affine, diag: *Diagnostics) !Body {
    var low_shape = try boxFrom(JI_STEP_LOW[0], JI_STEP_LOW[1], tol, diag);
    defer low_shape.deinit();
    var high_shape = try boxFrom(JI_STEP_HIGH[0], JI_STEP_HIGH[1], tol, diag);
    defer high_shape.deinit();
    var tower_shape = try boxFrom(JI_STEP_TOWER[0], JI_STEP_TOWER[1], tol, diag);
    defer tower_shape.deinit();
    var low = try transform.transform(talloc.allocator(), &low_shape, move, .{}, diag);
    defer low.deinit();
    const high_place = move.compose(&Affine.translate(.{ 0, 0, lift }).compose(&Affine.rotateAbout(JI_STEP_HINGE, vec.Y3, turn)));
    var high = try transform.transform(talloc.allocator(), &high_shape, &high_place, .{}, diag);
    defer high.deinit();
    var tower = try transform.transform(talloc.allocator(), &tower_shape, move, .{}, diag);
    defer tower.deinit();
    var both = try solid_boolean.tests.sound(&low, &high, .@"union");
    defer both.deinit();
    return solid_boolean.tests.sound(&both, &tower, .@"union");
}

test "Fuzz solids: points on a top's plane in a tower standing on it and in the top, beside an edge over the top 1e-7 to 4e-6 rad off it either way, classified alike mirrored, turned and far (find ji's family)" {
    // A low box and a high one over its edge, the high top `JI_STEP_LIFTS` over the low
    // top's plane and turned `JI_STEP_TURNS` about y. Where the union keeps both tops
    // (turned 1e-6 or 4e-6 the positive way) they meet at an edge on the high top's line,
    // the low top's plane `lift` under it, and the planes meet `lift / turn` from it
    // inward of the low top, past its far edges and the tower's footprint (20 units for
    // the find's); elsewhere the union takes one plane for both. Each of `JI_STEP_POINTS`,
    // `JI_STEP_ZONES` over the low top's plane, is classified alike under every move, the
    // tower's point inside, never retried past the table (its rays met the top at their
    // start in the sliver; the strip boundary there is, `in_face.drawnSide`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (JI_STEP_LIFTS) |lift| for (JI_STEP_TURNS) |turn| {
        var in_place: [JI_STEP_POINTS.len][JI_STEP_ZONES.len]in_face.Place = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("lift {e}, turn {e}, move {d} ({s})\n", .{ lift, turn, m, test_moves.MOVES[m].name });
            var solid = try jiStep(lift, turn, &move, &diag);
            defer solid.deinit();
            var index = try solid_query.FaceIndex.build(talloc.allocator(), &solid, &diag);
            defer index.deinit(talloc.allocator());
            for (JI_STEP_POINTS, 0..) |at, i| for (JI_STEP_ZONES, 0..) |zones, k| {
                errdefer std.debug.print("the point {any}, {d} zones over\n", .{ at, zones });
                const p = move.point(vec.add(at, .{ 0, 0, zones * tol.zone }));
                const place = try solid_query.point_in_body.classify(talloc.allocator(), &solid, &index, p, .{}, &diag);
                if (i == 0) try testing.expectEqual(in_face.Place.inside, place);
                if (m == 0) in_place[i][k] = place else try testing.expectEqual(in_place[i][k], place);
            };
        }
    };
}

test "Fuzz chains: a corner the zone off an arc's circle but past the arc's start is no point of the arc, and the hull takes its tangent to the arc (find jk)" {
    // The grown sheet's corner lies 2.1e-6 outside the circle of the arc about (1.5, 5.5),
    // 0.0019° before the arc's range starts and 2.4e-5 from the arc's own end there. Bound
    // to the whole circle (its reach within the zone), it lost the arc's directions and
    // stood above the arc's start alone: the hull stepped down from it onto the arc, a
    // right turn of 5.07°. It crosses the arc's start, so it binds only as a point of the
    // arc (`Walk.pointOfArcs`), which it is not: the hull runs from it along its tangent,
    // landing 0.139° into the arc
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try ringsSheet(&JK_RING, &diag);
    defer sheet.deinit();
    var grown = try offset.offset(talloc.allocator(), &sheet, JK_GROW, .miter, JK_MITER, .{}, &diag);
    defer grown.deinit();
    try expectSound(&grown, &diag);
    try testing.expect(nearestVertex(&grown, JK_CORNER) <= JK_CORNER_CLOSE);
    try testing.expect(vec.distance2(JK_CORNER, JK_END) > tol.zone);
    var h = try sketch_hull.hull(talloc.allocator(), &.{&grown}, .{}, &diag);
    defer h.deinit();
    try expectSound(&h, &diag);
    try testing.expect(try query.isConvex(&h, &diag));
    try testing.expectApproxEqAbs(JK_AREA, try areaOf(&h), IXY_AREA_CLOSE);
    try testing.expect(nearestVertex(&h, JK_CORNER) <= JK_CORNER_CLOSE);
    try testing.expect(nearestVertex(&h, JK_TANGENT) <= JK_CORNER_CLOSE);
    try testing.expectApproxEqAbs(vec.distance2(JK_END, JK_CENTRE), vec.distance2(JK_TANGENT, JK_CENTRE), JK_CORNER_CLOSE);
    try testing.expect(try query.contains(&h, JK_END, 0, &diag));
    var again = try sketch_hull.hull(talloc.allocator(), &.{&h}, .{}, &diag);
    defer again.deinit();
    try testing.expect(try query.isConvex(&again, &diag));
    try testing.expectApproxEqAbs(JK_AREA, try areaOf(&again), IXY_AREA_CLOSE);
}

/// Find jl's solids (`JL_HULL` …), the box shifted `shift` more in x, each moved by `move`
/// once placed: the hull and the box. The caller frees both.
fn jlSolids(shift: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &JL_HULL, diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(JL_BOX[0], JL_BOX[1], tol, diag);
    defer box_shape.deinit();
    var hull = try placedAbout(&hull_shape, vec.Y3, 0, vec.ZERO3, JL_HULL_NUDGE, diag);
    defer hull.deinit();
    var box = try placedAbout(&box_shape, vec.Y3, JL_BOX_TURN, JL_BOX_MOVE, vec.add(JL_BOX_NUDGE, .{ shift, 0, 0 }), diag);
    defer box.deinit();
    var moved_hull = try transform.transform(talloc.allocator(), &hull, move, .{}, diag);
    errdefer moved_hull.deinit();
    return .{ moved_hull, try transform.transform(talloc.allocator(), &box, move, .{}, diag) };
}

test "Fuzz solids: a region cut off a box's bottom by a hull's face 35° off it, which the two planes hold alike to the largest band, is refused where kept, either way round and mirrored (find jl)" {
    // The hull ∪ the box: the hull's corner 2.5e-5 inside the box's side, within the zone
    // of its bottom, and a triangle of the bottom the hull's face cuts off, a twin pair on
    // two planes. Each plane held it alike to the largest band (farthest corners 6.124e-6
    // and 6.000e-6 off, the centroid 1.225e-6 and 1.333e-6), and the tie rule took the
    // first operand's copy: the hull first kept the hull's corner in a notch of the box's
    // bottom (17 vertices), the box first the bottom whole (16). Told apart only by the
    // operands' order, the region kept is refused (`classify.represents`, `select.run`,
    // D27's `at_tolerance`): the union and the intersection either way round and mirrored;
    // the difference, which drops both copies, made
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try jlSolids(0, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    const outcomes = try expectStepEitherWay(&solids[0], &solids[1], &diag);
    const refused: BooleanOutcome = .{ .refused = .at_tolerance };
    try testing.expectEqual(refused, outcomes[0]);
    try testing.expectEqual(refused, outcomes[1]);
    try testing.expect(outcomes[2] == .made);
    try testing.expect(try booleanOutcome(&solids[1], &solids[0], .difference) == .made);
    for (oracle.OPS[0..2]) |op| try oracle.expectMirroredRefused(&solids[0], &.{}, &solids[1], op, &diag);
}

test "Fuzz solids: a region cut off a box's bottom by a hull's face, the box shifted so the planes hold it within, near and past the largest band apart, decided alike mirrored, turned, far and either way round (find jl's family)" {
    // Find jl's family: the box shifted in x by each of `JL_BOX_SHIFTS`, both solids moved
    // by each of the moves, the step either way round through the solids oracles; mirrored
    // and far as in place, turned made alike or refused; in place as `JL_IN_PLACE` says:
    // refused where the planes tie but by the operands' order, else the copy of the plane
    // nearer, or inner at the centroid, kept alike either way round
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (JL_BOX_SHIFTS, JL_IN_PLACE) |shift, in_place| {
        errdefer std.debug.print("the box shifted {e} in x\n", .{shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try jlSolids(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        for (outcomes[0], in_place) |outcome, expected| {
            if (expected) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
        }
    }
}

test "Fuzz overlay: one input's two arcs on one circle to the zone, their bits apart, meet at a vertex smooth in every placement, mirrored, turned and far (the audit of 2026-12-14, O1-b)" {
    // Read at the given bits, the vertex between them was plain where the circles' bits
    // differ and smooth where a placement rounded them together (read at the given bits
    // before `weldCircles`; now the arcs of one welded circle are joined there, `Overlay.joinArcs`): a
    // vertex more in one frame than in another
    talloc.begin();
    defer talloc.end();
    var reference: ?[3]usize = null;
    for (O1B_CENTRE_OFFSETS) |off| {
        const c: Vec2 = .{ off * tol.zone, 0 };
        const r = vec.length2(vec.sub2(.{ 0, 1 }, c));
        const halves = [_]overlay_mod.InputEdge{
            .{ .a = .{ 1, 0 }, .b = .{ 0, 1 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
            .{ .a = .{ 0, 1 }, .b = .{ -1, 0 }, .arc = .{ .c = c, .r = r, .ccw = true } },
            .{ .a = .{ -1, 0 }, .b = .{ 1, 0 } },
        };
        const along = [_]overlay_mod.InputEdge{
            .{ .a = .{ -1, 0 }, .b = .{ 0.6, 0.8 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = false } },
            .{ .a = .{ 0.6, 0.8 }, .b = .{ -1, 0 } },
        };
        const inputs = [_][]const overlay_mod.InputEdge{ &halves, &along };
        for ([_]bool{ false, true }) |mirrored| for (0..IU_TURN_STEPS + IU_TURNS.len + IU_QUARTERS.len) |t| for (IU_SHIFTS) |at| {
            const by: Vec2 = if (t < IU_TURN_STEPS) turn: {
                const turn = 2 * std.math.pi * @as(f64, @floatFromInt(t)) / IU_TURN_STEPS;
                break :turn .{ @cos(turn), @sin(turn) };
            } else if (t < IU_TURN_STEPS + IU_TURNS.len) .{ @cos(IU_TURNS[t - IU_TURN_STEPS]), @sin(IU_TURNS[t - IU_TURN_STEPS]) } else IU_QUARTERS[t - IU_TURN_STEPS - IU_TURNS.len];
            errdefer std.debug.print("centre {d} zones off, mirrored {}, turn {d} ({any}), at {any}\n", .{ off, mirrored, t, by, at });
            const counts = try iuCounts(&inputs, .{ .mirrored = mirrored, .turn = by, .at = at });
            if (reference) |ref| try testing.expectEqual(ref, counts) else reference = counts;
        };
    }
}

/// Find ka's operands (`KA_WALL` …), the hull moved `shift` more, every solid moved by
/// `move` first: the first wall ∪ the hull, made and sound, and the second wall. The caller
/// frees both.
fn kaOperands(shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var wall_shape = try euWall(KA_WALL[0], KA_WALL[1], KA_WALL[2], KA_GAP_XSECTS, diag);
    defer wall_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KA_HULL, diag);
    defer hull_shape.deinit();
    var second_shape = try euWall(KA_SECOND[0], KA_SECOND[1], KA_SECOND[2], KA_GAP_XSECTS, diag);
    defer second_shape.deinit();
    var placed = [3]Body{
        try euPlaced(&wall_shape, 0, null, KA_WALL_MOVE, KA_WALL_NUDGE, diag),
        try euPlaced(&hull_shape, 0, null, KA_HULL_MOVE, vec.add(KA_HULL_NUDGE, shift), diag),
        try euPlaced(&second_shape, KA_SECOND_TURN, null, KA_SECOND_MOVE, KA_SECOND_NUDGE, diag),
    };
    defer for (&placed) |*body| body.deinit();
    var moved: [3]Body = undefined;
    var count: usize = 0;
    defer for (moved[0..count]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        count += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    errdefer joined.deinit();
    return .{ joined, try moved[2].clone(talloc.allocator()) };
}

/// The step of `a` and `b` either way round (`expectStepEitherWay`), and each operation
/// again with both operands renumbered by each of `KA_RENUMBER_SEEDS`, decided alike.
fn expectStepRenumbered(a: *const Body, b: *const Body, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    const outcomes = try expectStepEitherWay(a, b, diag);
    for (KA_RENUMBER_SEEDS) |seed| {
        var renumbered_a = try test_renumber.renumberedChecked(a, seed, .geometric);
        defer renumbered_a.deinit();
        var renumbered_b = try test_renumber.renumberedChecked(b, seed +% 1, .geometric);
        defer renumbered_b.deinit();
        for (oracle.OPS, outcomes) |op, outcome| {
            errdefer std.debug.print("renumbered by seed {d}, the {t}\n", .{ seed, op });
            try testing.expectEqualDeep(outcome, try booleanOutcome(&renumbered_a, &renumbered_b, op));
        }
    }
    return outcomes;
}

test "Fuzz solids: a face in one plane with another, a vertex of its boundary beyond reach of that plane with its foot on the other face's edge, is refused, either way round, renumbered and mirrored (find ka)" {
    // (The first wall ∪ the hull) with the second wall: the union's front face and the
    // second wall's front are in one plane (the second's vertices within reach of the
    // union's), and the hull's corner on the union's bottom front edge lies 3e-5 off the
    // second wall's front, its foot exactly on that wall's bottom edge. The two blocks of
    // the union's edge on either side of the corner ran along that edge in the plane and
    // were read beside the second wall's front by its loops (the tie at its boundary taken
    // by the winding), so neither imprint had the other's piece: the union's front was
    // bounded over the second wall's front through the corner, the second wall's front
    // along its own edge, and no fragment was the other's twin (`imprint_unmatched`,
    // IntersectionFailed). A vertex of a face's boundary over the face in its plane, beyond
    // reach of that plane, is refused (`pave.Filler.heldToPlane`, below_feature_size), as
    // an end of a block imprinted on it was: every operation, either way round, renumbered
    // and mirrored
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try kaOperands(vec.ZERO3, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    const outcomes = try expectStepRenumbered(&solids[0], &solids[1], &diag);
    const refused: BooleanOutcome = .{ .refused = .below_feature_size };
    for (outcomes) |outcome| try testing.expectEqual(refused, outcome);
    try testing.expectEqual(refused, try booleanOutcome(&solids[1], &solids[0], .difference));
    for (oracle.OPS) |op| try oracle.expectMirroredRefused(&solids[0], &.{}, &solids[1], op, &diag);
}

test "Fuzz solids: a face in one plane with another, a vertex of its boundary near that plane's other face edge, off the plane or within reach, its foot on, inside or outside the edge, decided alike mirrored, turned, far, renumbered and either way round (find ka's family)" {
    // Find ka's family: the hull moved by each of `KA_HULL_SHIFTS` more, every solid moved
    // by each of the moves, the step either way round and renumbered through the solids
    // oracles; mirrored and far as in place, turned made alike or refused; in place,
    // refused where the corner lies beyond reach of the second wall's front with its foot
    // on that front or its edge (`pave.Filler.heldToPlane`), never `imprint_unmatched`
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KA_HULL_SHIFTS, KA_REFUSED_IN_PLACE) |shift, refused| {
        errdefer std.debug.print("the hull shifted {any}\n", .{shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kaOperands(shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        for (outcomes[0]) |outcome| {
            if (refused) try testing.expectEqual(BooleanOutcome{ .refused = .below_feature_size }, outcome) else try testing.expect(outcome == .made);
        }
    }
}

/// Find kb's chain (`KB_HULL` …), the third wall shifted `shift` in z, every solid moved by
/// `move` first: hull ∪ first wall ∪ second wall, made and sound, then the third wall, the
/// hull and the first two walls (the chain's solids, for the chain mirrored). The caller
/// frees all five.
fn kbChain(shift: f64, move: *const Affine, diag: *Diagnostics) ![5]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KB_HULL, diag);
    defer hull_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&hull_shape, vec.Y3, 0, vec.ZERO3, KB_HULL_NUDGE, diag);
    count += 1;
    for (KB_WALLS, 1..) |w, k| {
        const gap: GapShape = .{ .kind = .wall, .at = w.at, .lo = w.lo, .hi = w.hi, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, w.xsects).? };
        var shape = try gap.build(tol, diag);
        defer shape.deinit();
        const nudge = if (k == 3) vec.add(w.nudge, .{ 0, 0, shift }) else w.nudge;
        placed[k] = try placedAbout(&shape, vec.Y3, w.turn, w.move, nudge, diag);
        count += 1;
    }
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer joined.deinit();
    const second = try solid_boolean.tests.sound(&joined, &moved[2], .@"union");
    return .{ second, moved[3], moved[0], moved[1], moved[2] };
}

/// Find kb's last step in place with both operands renumbered by each of `KB_SEEDS`:
/// decided as stored (`outcomes`).
fn expectKbRenumbered(chain: *const [5]Body, outcomes: [oracle.OPS.len]BooleanOutcome) !void {
    for (KB_SEEDS) |seed| {
        var a = try test_renumber.renumberedChecked(&chain[0], seed, .geometric);
        defer a.deinit();
        var b = try test_renumber.renumberedChecked(&chain[1], seed +% 1, .geometric);
        defer b.deinit();
        for (oracle.OPS, outcomes) |op, expected| {
            errdefer std.debug.print("renumbered by seed {d}, the {t}\n", .{ seed, op });
            try testing.expectEqualDeep(expected, try booleanOutcome(&a, &b, op));
        }
    }
}

/// Find kb's chain as drawn, the third wall shifted `shift`, mirrored in x = 0 as made or
/// refused in place (`oracle.expectMirrored`, `oracle.expectMirroredRefused`).
fn expectKbMirrored(chain: *const [5]Body, diag: *Diagnostics) !void {
    const steps = [_]oracle.Step{ .{ .other = chain[3], .op = .@"union" }, .{ .other = chain[4], .op = .@"union" } };
    for (oracle.OPS) |op| {
        errdefer std.debug.print("the {t} mirrored\n", .{op});
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &chain[0], &chain[1], op, .{}, diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        const all = steps ++ [_]oracle.Step{.{ .other = chain[1], .op = op }};
        if (made) |*result| {
            try oracle.expectMirrored(&chain[2], &all, result, SOLID_REACH, diag);
        } else try oracle.expectMirroredRefused(&chain[2], &steps, &chain[1], op, diag);
        diag.clear();
    }
}

test "Fuzz solids: a union's face along a step 3e-5 high, the step's two edges one line in its plane, is refused alike wherever its loop is stored, mirrored and either way round (find kb)" {
    // The locus_solids session on aef0aa4f (kb, run 305626): hull ∪ wall ∪ wall, then ∪ a
    // third wall whose bottom stands 3e-5 over the second's top beside it. The result's
    // face along that step runs up one of the step's edges and back down the other, one
    // line in its plane, the far end of one 3e-14 inside the other: the overlap rules'
    // triangulation of the face never asked the turn, and partitioned it by where the loop
    // was stored, refused (34 triangles for 15) from the fold's tip and made from anywhere
    // else. The union, whose features come within the minimum feature size, was refused
    // (`below_feature_size`) in place and made mirrored, the loop stored from another
    // coedge (`MirrorMade`). Two passages along one segment, the fold is refused exactly
    // (`triangulate.Rings.foldsBack`): in place, mirrored, renumbered and either way round
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var chain = try kbChain(0, &Affine.identity, &diag);
    defer for (&chain) |*body| body.deinit();
    const outcomes = try expectStepEitherWay(&chain[0], &chain[1], &diag);
    try testing.expectEqual(BooleanOutcome{ .refused = .below_feature_size }, outcomes[0]);
    try expectKbRenumbered(&chain, outcomes);
    try expectKbMirrored(&chain, &diag);
}

test "Fuzz solids: a step under a union's face within, near and past the tolerance, its edges one line in the face's plane, decided alike mirrored, turned, far, renumbered and either way round (find kb's family)" {
    // Find kb's family: the third wall shifted in z by each of `KB_WALL_SHIFTS`, every solid
    // moved by each of the moves, the last step either way round through the solids
    // oracles; mirrored and far as in place, turned made alike or refused; in place
    // renumbered as stored, and the chain mirrored as made or refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KB_WALL_SHIFTS) |shift| {
        errdefer std.debug.print("the third wall shifted {e} in z\n", .{shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var chain = try kbChain(shift, &move, &diag);
            defer for (&chain) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&chain[0], &chain[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        var chain = try kbChain(shift, &Affine.identity, &diag);
        defer for (&chain) |*body| body.deinit();
        try expectKbRenumbered(&chain, outcomes[0]);
        try expectKbMirrored(&chain, &diag);
    }
}

/// `shape` placed as the solids fuzzer places a solid (`generatedBody`): turned `turn` about
/// `axis` through the grid's middle, scaled by `scale`, moved by `move`, then nudged by
/// `nudge`, one map composed in that order.
fn kiPlaced(shape: *const Body, axis: vec.Vec3, turn: f64, scale: vec.Vec3, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.rotateAbout(middle, vec.normalized(axis).?, turn);
    place = Affine.scaleBy(scale).compose(&place);
    place = Affine.translate(move).compose(&place);
    place = Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), shape, &place, .{}, diag);
}

/// Find ki's operands (`KI_WALL` …), the hull moved `shift` more, every solid moved by
/// `move` first: the wall ∪ the hull, made and sound, and the plate.
fn kiOperands(shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var wall_shape = try euWall(KI_WALL[0], KI_WALL[1], KI_WALL[2], KI_GAP_XSECTS, diag);
    defer wall_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KI_HULL, diag);
    defer hull_shape.deinit();
    const gap: GapShape = .{ .kind = .plate, .at = KI_PLATE[0], .lo = KI_PLATE[1], .hi = KI_PLATE[2], .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, KI_GAP_XSECTS).? };
    var plate_shape = try gap.build(tol, diag);
    defer plate_shape.deinit();
    var placed: [3]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try kiPlaced(&wall_shape, vec.Z3, KI_WALL_TURN, .{ 1, 1, 1 }, vec.ZERO3, KI_WALL_NUDGE, diag);
    count += 1;
    placed[1] = try kiPlaced(&hull_shape, KI_HULL_AXIS, KI_HULL_TURN, KI_HULL_SCALE, vec.ZERO3, vec.add(KI_HULL_NUDGE, shift), diag);
    count += 1;
    placed[2] = try euPlaced(&plate_shape, 0, null, KI_PLATE_MOVE, KI_PLATE_NUDGE, diag);
    count += 1;
    var moved: [3]Body = undefined;
    var made: usize = 0;
    defer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    errdefer joined.deinit();
    return .{ joined, try moved[2].clone(talloc.allocator()) };
}

test "Fuzz solids: a union's edge where its two solids touch, a slit of one's top and the other's edge, the other's face 0.0034 rad under the top about it, is one edge each in every boolean with a solid that does not reach it, either way round, renumbered and mirrored (find ki)" {
    // (The wall ∪ the hull) with the plate, which lies far from the edge: the union keeps
    // the hull's edge from its corner on the wall's top to the top's front edge twice, as a
    // slit of the top and as the hull's edge between its bottom and its side (two solids
    // touching along a line, an edge each). Every boolean of the union with another solid
    // gathered the four uses of that edge again and ordered them about it: the top's and
    // the hull's bottom, parallel within the angular tolerance, were two faces of one
    // operand, read by their corners, which lie either side of the other's plane (the
    // hull's bottom crosses the top's plane past the wall's front, the top runs on past
    // the hull's), and left to their turn, the bottom 0.0034 rad under the top: four
    // coedges (`edge_coedge_count`, NotValid), even against a box that shares no point
    // with the union. Two faces of one operand along its own edges there are ordered as the
    // operand has them (`about_edge.Fans`): along two copies, each outside the
    // other's solid. Every operation made, against the plate and the far box, either way
    // round, renumbered and mirrored
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try kiOperands(vec.ZERO3, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    for (try expectStepRenumbered(&solids[0], &solids[1], &diag)) |outcome| try testing.expect(outcome == .made);
    try testing.expect(try booleanOutcome(&solids[1], &solids[0], .difference) == .made);
    var far = try boxFrom(KI_FAR[0], KI_FAR[1], tol, &diag);
    defer far.deinit();
    for (try expectStepRenumbered(&solids[0], &far, &diag)) |outcome| try testing.expect(outcome == .made);
    for ([_]*const Body{ &solids[1], &far }) |other| for (oracle.OPS) |op| {
        errdefer std.debug.print("the {t}, mirrored\n", .{op});
        var made = try solid_boolean.pipeline.boolean(talloc.allocator(), &solids[0], other, op, .{}, &diag, null);
        defer made.deinit();
        try oracle.expectMirrored(&solids[0], &.{.{ .other = other.*, .op = op }}, &made, SOLID_REACH, &diag);
    };
}

test "Fuzz solids: a hull's corner on, over, under, beside and along a wall's top, its edge to the top's front edge in the top's plane, the union then with a plate that does not reach it, decided alike mirrored, turned, far, renumbered and either way round, never four coedges (find ki's family)" {
    // Find ki's family: the hull shifted by each of `KI_CASES`, every solid moved by each
    // of the moves, the step either way round and renumbered through the solids oracles (a
    // boolean failing, not refused by design, fails them); mirrored and far as in place,
    // turned made alike or refused; in place, as recorded
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KI_CASES) |case| {
        errdefer std.debug.print("the hull shifted {any}\n", .{case.shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kiOperands(case.shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        for (outcomes[0]) |outcome| {
            if (case.refused) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
        }
    }
}

/// The review's notched block and prism (`KI_BLOCK` …), the prism fanning up from the
/// notch's bottom line or down, both moved by `move`: the block made and sound, and the
/// prism.
fn kiNotchOperands(down: bool, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var block = try boxFrom(KI_BLOCK[0], KI_BLOCK[1], tol, diag);
    defer block.deinit();
    var points: [2][6]vec.Vec3 = undefined;
    const fan: f64 = if (down) -KI_FAN else KI_FAN;
    for (KI_NOTCH_LINE, 0..) |p, k| {
        points[0][3 * k ..][0..3].* = .{ p, vec.add(p, .{ -KI_NOTCH_HALF, 0, KI_NOTCH_TOP }), vec.add(p, .{ KI_NOTCH_HALF, 0, KI_NOTCH_TOP }) };
        points[1][3 * k ..][0..3].* = .{ p, vec.add(p, .{ -KI_FAN, 0, fan }), vec.add(p, .{ KI_FAN, 0, fan }) };
    }
    var notch = try solid_hull.hull(talloc.allocator(), tol, &points[0], diag);
    defer notch.deinit();
    var prism = try solid_hull.hull(talloc.allocator(), tol, &points[1], diag);
    defer prism.deinit();
    var notched = try solid_boolean.tests.sound(&block, &notch, .difference);
    defer notched.deinit();
    var a = try transform.transform(talloc.allocator(), &notched, move, .{}, diag);
    errdefer a.deinit();
    return .{ a, try transform.transform(talloc.allocator(), &prism, move, .{}, diag) };
}

test "Fuzz solids: a V-notch's two sides, one edge of a block 0.01 rad apart about it, with a prism on the notch's bottom line holding the notch or under it, are ordered by their corners, the intersection made and the difference refused pinched, mirrored, turned, far, renumbered and either way round (the review of find ki's fix)" {
    // The notch's sides are one edge of the block at the notch's bottom, within the
    // angular tolerance of each other about it, the block's material outside both (a
    // crack). Read as the two faces of one wedge of material, each behind the other, the
    // two sides swapped about the line: the prism holding the notch, the intersection's
    // two lumps touching along the line had four coedges there, and so had the difference
    // with the prism under the line (`edge_coedge_count`, NotValid). One edge does not
    // tell a knife's wedge from a crack's sliver: their corners do, the copies of an edge
    // alone ordered by the operand (`about_edge.Fans`). Up: every operation
    // made; down: the union and the intersection made, the difference refused `pinched`
    // (the block touching itself along the line); every move, renumbered and either way
    // round
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ false, true }) |down| {
        errdefer std.debug.print("the prism {s}\n", .{if (down) "down" else "up"});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kiNotchOperands(down, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        try testing.expect(outcomes[0][0] == .made);
        try testing.expect(outcomes[0][1] == .made);
        if (down) try testing.expectEqual(BooleanOutcome{ .refused = .pinched }, outcomes[0][2]) else try testing.expect(outcomes[0][2] == .made);
    }
}
test "Fuzz overlay: two arcs and a line of one input crossing pairwise at three points a zone or two apart, each within the zone of the third curve, is one planar map labelled by its inputs (find kc)" {
    // Each piece from the arcs' crossing ends at the next crossing, on the other arc's
    // circle; read on their stored circles the two pieces, 2.3 zones long, left 0.44 rad
    // the other way round from their ends, a map of genus one, a face labelled 0 for 2
    talloc.begin();
    defer talloc.end();
    try expectOverlayOracle(&KC_ARRANGEMENT);
    for (KC_REORDER_SEEDS) |seed| {
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (KC_ARRANGEMENT) |input| {
            _ = try o.addInput();
            for (input) |e| try o.addEdge(e);
        }
        try o.run();
        try oracle.expectReorderedArrangement(tol, 0, &KC_ARRANGEMENT, &o, null, seed);
    }
}

/// Find kc's family's shape, the side `zones_off` zones beside the circles' crossing: the circles whole in halves, either
/// way round, by inputs 0 and 1 or both by 0, and the triangle by the last input, either
/// way round; its edges into `edges`, its inputs returned.
fn kcInputs(direction: Vec2, zones_off: f64, apex_left: bool, one_input: bool, ccw: bool, cw: bool, edges: *[7]overlay_mod.InputEdge) [3][]const overlay_mod.InputEdge {
    const circles = [2]struct { c: Vec2, r: f64 }{ .{ .c = KC_A_CENTRE, .r = KC_A_RADIUS }, .{ .c = KC_B_CENTRE, .r = KC_B_RADIUS } };
    for (circles, 0..) |circle, i| {
        const east: Vec2 = .{ circle.c[0] + circle.r, circle.c[1] };
        const west: Vec2 = .{ circle.c[0] - circle.r, circle.c[1] };
        const arc: overlay_mod.Arc = .{ .c = circle.c, .r = circle.r, .ccw = ccw };
        edges[2 * i] = .{ .a = east, .b = west, .arc = arc };
        edges[2 * i + 1] = .{ .a = west, .b = east, .arc = arc };
    }
    const along = vec.scale2(direction, 1 / vec.length2(direction));
    const across = vec.perp2(along);
    const foot = vec.addScaled2(KC_CROSSING, across, zones_off * tol.zone);
    const corners = [3]Vec2{ vec.addScaled2(foot, along, -KC_SIDE_HALF), vec.addScaled2(foot, along, KC_SIDE_HALF), vec.addScaled2(foot, across, if (apex_left) KC_APEX else -KC_APEX) };
    for (0..3) |i| {
        const p = corners[i];
        const q = corners[(i + 1) % 3];
        edges[4 + i] = if (cw == apex_left) .{ .a = q, .b = p } else .{ .a = p, .b = q };
    }
    return if (one_input) .{ edges[0..4], edges[4..7], edges[7..7] } else .{ edges[0..2], edges[2..4], edges[4..7] };
}

test "Fuzz overlay: two circles and a triangle's side crossing pairwise near one point, the side through the circles' crossing or up to 8 zones off either side, at two angles, the circles by one input or two, either way round, in every frame, reordered, is one planar map labelled by its inputs (find kc's family)" {
    talloc.begin();
    defer talloc.end();
    var edges: [7]overlay_mod.InputEdge = undefined;
    for (KC_SIDE_DIRECTIONS) |direction| for (KC_OFFSETS) |zones| for ([_]f64{ -1, 1 }) |side| for ([_]bool{ false, true }) |apex_left| for ([_]bool{ false, true }) |one_input| for ([_]bool{ true, false }) |ccw| for ([_]bool{ false, true }) |cw| {
        if (zones == 0 and side < 0) continue;
        const all = kcInputs(direction, side * zones, apex_left, one_input, ccw, cw, &edges);
        const inputs = if (one_input) all[0..2] else all[0..3];
        var reference: ?[3]usize = null;
        for ([_]bool{ false, true }) |mirrored| for (0..KC_TURNS + 1) |t| for (KC_SHIFTS) |at| {
            const turn = if (t == KC_TURNS) KC_ODD_TURN else @as(f64, @floatFromInt(t)) * std.math.pi / 12;
            errdefer std.debug.print("direction {any}, {d} zones, apex left {}, one input {}, ccw {}, cw {}, mirrored {}, turn {d}, at {any}\n", .{ direction, side * zones, apex_left, one_input, ccw, cw, mirrored, turn, at });
            const counts = try iuCounts(inputs, .{ .mirrored = mirrored, .turn = .{ @cos(turn), @sin(turn) }, .at = at });
            if (reference) |r| try testing.expectEqual(r, counts) else reference = counts;
        };
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (inputs) |input| {
            _ = try o.addInput();
            for (input) |e| try o.addEdge(e);
        }
        try o.run();
        for (KC_REORDER_SEEDS) |seed| {
            errdefer std.debug.print("direction {any}, {d} zones, apex left {}, one input {}, ccw {}, cw {}, reorder seed {d}\n", .{ direction, side * zones, apex_left, one_input, ccw, cw, seed });
            try oracle.expectReorderedArrangement(tol, 0, inputs, &o, null, seed);
        }
    };
}

/// One ring of the tangent-pieces family: from the vertex along the arc of `piece` tangent
/// to +x, its centre on the side `up` says, then off it to the side `up` says, across, and
/// back to the vertex along a line `KC_TANGENT_BACK` rad off −x to that side; reversed
/// where `reversed`. Its four edges into `out`.
fn kcTangentRing(piece: KcPiece, up: bool, reversed: bool, out: *[4]overlay_mod.InputEdge) void {
    const v = KC_TANGENT_AT;
    const side: f64 = if (up) 1 else -1;
    const c: Vec2 = .{ v[0], v[1] + side * piece.r };
    const turn = piece.length / piece.r;
    // Leaving +x from the bottom (or top) of its circle: counter-clockwise when the centre is above
    const p: Vec2 = .{ c[0] + piece.r * @sin(turn), c[1] - side * piece.r * @cos(turn) };
    const arc: overlay_mod.Arc = .{ .c = c, .r = piece.r, .ccw = up };
    const f: Vec2 = .{ p[0], p[1] + side * KC_TANGENT_OUT };
    const back: Vec2 = .{ v[0] - @cos(KC_TANGENT_BACK), v[1] + side * @sin(KC_TANGENT_BACK) };
    const g: Vec2 = .{ back[0], f[1] };
    const ring = [4]overlay_mod.InputEdge{ .{ .a = v, .b = p, .arc = arc }, .{ .a = p, .b = f }, .{ .a = f, .b = g }, .{ .a = g, .b = v } };
    if (!reversed) {
        out.* = ring;
        return;
    }
    for (out, 0..) |*e, i| {
        const given = ring[3 - i];
        e.* = .{ .a = given.b, .b = given.a };
        if (given.arc) |a| e.arc = .{ .c = a.c, .r = a.r, .ccw = !a.ccw };
    }
}

test "Fuzz overlay: two arcs tangent at a vertex, inside or outside, of radii 0.5 to 50 and pieces within the zone of their chords or past it, a third input's side through the vertex or none, either way round, in every frame, reordered, is one planar map labelled by its inputs (find kc's fix)" {
    talloc.begin();
    defer talloc.end();
    var first: [4]overlay_mod.InputEdge = undefined;
    var second: [4]overlay_mod.InputEdge = undefined;
    const u: Vec2 = .{ @cos(KC_TANGENT_THIRD), @sin(KC_TANGENT_THIRD) };
    const third = [3]overlay_mod.InputEdge{
        .{ .a = vec.addScaled2(KC_TANGENT_AT, u, -KC_TANGENT_THIRD_HALF), .b = vec.addScaled2(KC_TANGENT_AT, u, KC_TANGENT_THIRD_HALF) },
        .{ .a = vec.addScaled2(KC_TANGENT_AT, u, KC_TANGENT_THIRD_HALF), .b = .{ KC_TANGENT_AT[0] - 1, KC_TANGENT_AT[1] } },
        .{ .a = .{ KC_TANGENT_AT[0] - 1, KC_TANGENT_AT[1] }, .b = vec.addScaled2(KC_TANGENT_AT, u, -KC_TANGENT_THIRD_HALF) },
    };
    for (KC_TANGENT_PIECES, 0..) |p1, i| for (KC_TANGENT_PIECES[i..]) |p2| for ([_]bool{ false, true }) |up1| for ([_]bool{ false, true }) |up2| for ([_]bool{ false, true }) |reversed| for ([_]bool{ false, true }) |with_third| {
        kcTangentRing(p1, up1, reversed, &first);
        kcTangentRing(p2, up2, reversed, &second);
        const all = [3][]const overlay_mod.InputEdge{ &first, &second, &third };
        const inputs = if (with_third) all[0..3] else all[0..2];
        var reference: ?[3]usize = null;
        for ([_]bool{ false, true }) |mirrored| for (0..KC_TURNS + 1) |t| for (KC_SHIFTS) |at| {
            const turn = if (t == KC_TURNS) KC_ODD_TURN else @as(f64, @floatFromInt(t)) * std.math.pi / 12;
            errdefer std.debug.print("pieces {any} up {} and {any} up {}, reversed {}, third {}, mirrored {}, turn {d}, at {any}\n", .{ p1, up1, p2, up2, reversed, with_third, mirrored, turn, at });
            const counts = try iuCounts(inputs, .{ .mirrored = mirrored, .turn = .{ @cos(turn), @sin(turn) }, .at = at });
            if (reference) |r| try testing.expectEqual(r, counts) else reference = counts;
        };
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (inputs) |input| {
            _ = try o.addInput();
            for (input) |e| try o.addEdge(e);
        }
        try o.run();
        for (KC_REORDER_SEEDS) |seed| {
            errdefer std.debug.print("pieces {any} up {} and {any} up {}, reversed {}, third {}, reorder seed {d}\n", .{ p1, up1, p2, up2, reversed, with_third, seed });
            try oracle.expectReorderedArrangement(tol, 0, inputs, &o, null, seed);
        }
    };
}

test "Fuzz overlay: two circles crossing at two points a few thousandths apart, each piece of their lens within the zone of its chord, the lens within the zone or past it, either way round, one input or two, in every frame, reordered, is one planar map labelled by its inputs (find kc's fix, a smoke session on its first commit)" {
    talloc.begin();
    defer talloc.end();
    // Both pieces read as the one chord between the crossings, the order took the two as
    // one curve by their index, a lens 1.4e-5 thick kept by the merge: a map of genus one
    var edges: [4]overlay_mod.InputEdge = undefined;
    for (KC_LENS_RADII) |r2| for (KC_LENS_HALVES) |h| for ([_]bool{ true, false }) |ccw| for ([_]bool{ false, true }) |one_input| {
        const circles = [2]struct { c: Vec2, r: f64 }{
            .{ .c = .{ KC_LENS_AT[0], KC_LENS_AT[1] - @sqrt(KC_LENS_RADIUS * KC_LENS_RADIUS - h * h) }, .r = KC_LENS_RADIUS },
            .{ .c = .{ KC_LENS_AT[0], KC_LENS_AT[1] + @sqrt(r2 * r2 - h * h) }, .r = r2 },
        };
        for (circles, 0..) |circle, i| {
            const east: Vec2 = .{ circle.c[0] + circle.r, circle.c[1] };
            const west: Vec2 = .{ circle.c[0] - circle.r, circle.c[1] };
            const arc: overlay_mod.Arc = .{ .c = circle.c, .r = circle.r, .ccw = ccw };
            edges[2 * i] = if (ccw) .{ .a = east, .b = west, .arc = arc } else .{ .a = west, .b = east, .arc = arc };
            edges[2 * i + 1] = if (ccw) .{ .a = west, .b = east, .arc = arc } else .{ .a = east, .b = west, .arc = arc };
        }
        const all = [2][]const overlay_mod.InputEdge{ edges[0..2], edges[2..4] };
        const one = [1][]const overlay_mod.InputEdge{edges[0..4]};
        const inputs: []const []const overlay_mod.InputEdge = if (one_input) &one else &all;
        var reference: ?[3]usize = null;
        for ([_]bool{ false, true }) |mirrored| for (0..KC_TURNS + 1) |t| for (KC_SHIFTS) |at| {
            const turn = if (t == KC_TURNS) KC_ODD_TURN else @as(f64, @floatFromInt(t)) * std.math.pi / 12;
            errdefer std.debug.print("radius {d}, half chord {d}, ccw {}, one input {}, mirrored {}, turn {d}, at {any}\n", .{ r2, h, ccw, one_input, mirrored, turn, at });
            const counts = try iuCounts(inputs, .{ .mirrored = mirrored, .turn = .{ @cos(turn), @sin(turn) }, .at = at });
            if (reference) |ref| try testing.expectEqual(ref, counts) else reference = counts;
        };
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (inputs) |input| {
            _ = try o.addInput();
            for (input) |e| try o.addEdge(e);
        }
        try o.run();
        for (KC_REORDER_SEEDS) |seed| {
            errdefer std.debug.print("radius {d}, half chord {d}, ccw {}, one input {}, reorder seed {d}\n", .{ r2, h, ccw, one_input, seed });
            try oracle.expectReorderedArrangement(tol, 0, inputs, &o, null, seed);
        }
    };
}

test "Fuzz overlay: two equal circles whose lens pieces each bow from their chord by the zone to rounding, one either side, are read the same on their circles and as their chords, never refused by the order they are given in, either way round, mirrored, reordered (find kc's fix, the review)" {
    talloc.begin();
    defer talloc.end();
    // Read again as chords for want of their bulges, the two tied and took the order they
    // were given in: refused or made as the inputs came
    var edges: [4]overlay_mod.InputEdge = undefined;
    for (KC_LENS_EQUAL_RADII) |r| for ([_]bool{ true, false }) |ccw| for ([_]bool{ false, true }) |one_input| {
        const apart = r - tol.zone;
        const centres = [2]Vec2{ .{ KC_LENS_AT[0] - apart, KC_LENS_AT[1] }, .{ KC_LENS_AT[0] + apart, KC_LENS_AT[1] } };
        for (centres, 0..) |c, i| {
            const north: Vec2 = .{ c[0], c[1] + r };
            const south: Vec2 = .{ c[0], c[1] - r };
            const arc: overlay_mod.Arc = .{ .c = c, .r = r, .ccw = ccw };
            edges[2 * i] = if (ccw) .{ .a = north, .b = south, .arc = arc } else .{ .a = south, .b = north, .arc = arc };
            edges[2 * i + 1] = if (ccw) .{ .a = south, .b = north, .arc = arc } else .{ .a = north, .b = south, .arc = arc };
        }
        const all = [2][]const overlay_mod.InputEdge{ edges[0..2], edges[2..4] };
        const swapped = [2][]const overlay_mod.InputEdge{ edges[2..4], edges[0..2] };
        const one = [1][]const overlay_mod.InputEdge{edges[0..4]};
        const orders = [_][]const []const overlay_mod.InputEdge{ &all, &swapped };
        for (if (one_input) &[_][]const []const overlay_mod.InputEdge{&one} else &orders) |inputs| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("radius {d}, ccw {}, one input {}, mirrored {}\n", .{ r, ccw, one_input, mirrored });
            _ = try iuCounts(inputs, .{ .mirrored = mirrored, .turn = .{ 1, 0 }, .at = .{ 0, 0 } });
        };
        // The lens at the zone to rounding in place, as the case is built to be
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (all) |input| {
            _ = try o.addInput();
            for (input) |e| try o.addEdge(e);
        }
        try o.run();
        var at_zone: usize = 0;
        for (o.edges.items) |e| {
            const arc = e.arc orelse continue;
            const verdict = overlay_mod.oneToZone(o.point(e.a), o.point(e.b), arc, null, tol.zone, 2 * r + vec.length2(KC_LENS_AT));
            at_zone += @intFromBool(verdict == .at_tolerance);
        }
        errdefer std.debug.print("radius {d}, ccw {}\n", .{ r, ccw });
        try testing.expectEqual(@as(usize, 2), at_zone);
        for (KC_REORDER_SEEDS) |seed| try oracle.expectReorderedArrangement(tol, 0, &all, &o, null, seed);
    };
}

test "Fuzz overlay: a round join's pie touching outside the band of an arc through its corner, its far end a zone off the band's circle cutting it, is one planar map labelled by its inputs, reordered (find ke)" {
    // From the vertex where the pie's end and the band's welded, the band's piece ending a
    // zone above its circle and the pie's piece ending on its own were read on their
    // circles, the other way round from their ends: a map of genus one, labelled by the
    // inputs' order
    talloc.begin();
    defer talloc.end();
    try expectOverlayOracle(&KE_ARRANGEMENT);
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for (KE_ARRANGEMENT) |input| {
        _ = try o.addInput();
        for (input) |e| try o.addEdge(e);
    }
    try o.run();
    for (KC_REORDER_SEEDS) |seed| try oracle.expectReorderedArrangement(tol, 0, &KE_ARRANGEMENT, &o, null, seed);
}

/// `ring` run the other way where its area is negative, so its region is on its left.
fn keOriented(ring: []overlay_mod.InputEdge) void {
    var twice: f64 = 0;
    for (ring) |e| twice += greenTerm(e, ring[0].a);
    if (twice > 0) return;
    std.mem.reverse(overlay_mod.InputEdge, ring);
    for (ring) |*e| {
        e.* = .{ .a = e.b, .b = e.a, .arc = if (e.arc) |a| .{ .c = a.c, .r = a.r, .ccw = !a.ccw } else null };
    }
}

/// Find ke's family's three rings into `edges`: the band of the arc of radius `r` through
/// `KE_CORNER` inside it (`inside`, the pie touching it outside) or outside it, the pie's
/// far end `off_zones` zones off the band's arc's circle, and the cutting sweep; one input,
/// or one each where `split`.
fn keInputs(r: f64, inside: bool, off_zones: f64, split: bool, edges: *[11]overlay_mod.InputEdge) [3][]const overlay_mod.InputEdge {
    const p = KE_CORNER;
    const d = KE_WIDTH;
    // +1 where the band and the pie lie below the corner (ke's), −1 above it
    const down: f64 = if (inside) 1 else -1;
    const c: Vec2 = .{ p[0], p[1] - r };
    const band_r = r - down * d;
    // The band's arc's far end, west of the corner
    const turned = @min(KE_SWEEP_LENGTH / r, KE_SWEEP_MOST);
    const u: Vec2 = .{ -@sin(turned), @cos(turned) };
    const far = vec.addScaled2(c, u, r);
    const far_band = vec.addScaled2(c, u, band_r);
    const near_band: Vec2 = .{ p[0], p[1] - down * d };
    edges[0] = .{ .a = far, .b = far_band };
    edges[1] = .{ .a = far_band, .b = near_band, .arc = .{ .c = c, .r = band_r, .ccw = false } };
    edges[2] = .{ .a = near_band, .b = p };
    edges[3] = .{ .a = p, .b = far, .arc = .{ .c = c, .r = r, .ccw = true } };
    keOriented(edges[0..4]);
    // The pie: its far end where its circle lies `off_zones` zones off the band's arc's,
    // west of the touch; its near end `KE_PIE_NEAR` east of the touch's direction
    const want = band_r + down * off_zones * tol.zone;
    const sine = (want * want - r * r - d * d) / (2 * r * d);
    const far_angle = -down * std.math.pi - std.math.asin(sine);
    const near_angle = down * (KE_PIE_NEAR - std.math.pi / 2.0);
    const pie_far = vec.addScaled2(p, .{ @cos(far_angle), @sin(far_angle) }, d);
    const pie_near = vec.addScaled2(p, .{ @cos(near_angle), @sin(near_angle) }, d);
    edges[4] = .{ .a = p, .b = pie_far };
    edges[5] = .{ .a = pie_far, .b = pie_near, .arc = .{ .c = p, .r = d, .ccw = inside } };
    edges[6] = .{ .a = pie_near, .b = p };
    keOriented(edges[4..7]);
    // The cutting sweep, outward from its circle through the corner
    const cc: Vec2 = .{ p[0] + KE_CUTTER_CENTRE[0], p[1] + down * KE_CUTTER_CENTRE[1] };
    const cr = vec.length2(KE_CUTTER_CENTRE);
    const from = vec.scale2(vec.sub2(p, cc), 1 / cr);
    const turn: Vec2 = .{ @cos(down * KE_CUTTER_SPAN), @sin(down * KE_CUTTER_SPAN) };
    const to: Vec2 = .{ turn[0] * from[0] - turn[1] * from[1], turn[1] * from[0] + turn[0] * from[1] };
    const p_out = vec.addScaled2(cc, from, cr + d);
    const to_in = vec.addScaled2(cc, to, cr);
    const to_out = vec.addScaled2(cc, to, cr + d);
    edges[7] = .{ .a = p, .b = p_out };
    edges[8] = .{ .a = p_out, .b = to_out, .arc = .{ .c = cc, .r = cr + d, .ccw = inside } };
    edges[9] = .{ .a = to_out, .b = to_in };
    edges[10] = .{ .a = to_in, .b = p, .arc = .{ .c = cc, .r = cr, .ccw = !inside } };
    keOriented(edges[7..11]);
    return if (split) .{ edges[0..4], edges[4..7], edges[7..11] } else .{ edges[0..11], edges[11..11], edges[11..11] };
}

test "Fuzz overlay: a round join's pie touching the band of an arc through its corner outside or inside, of radii 0.25 to 4, its far end just inside or outside the zone of the band's circle, one input or three, in every frame, reordered, is one planar map labelled by its inputs (find ke's family)" {
    talloc.begin();
    defer talloc.end();
    var edges: [11]overlay_mod.InputEdge = undefined;
    for (KE_RADII) |r| for ([_]bool{ true, false }) |inside| for (KE_OFF_ZONES) |off| for ([_]bool{ false, true }) |split| {
        const all = keInputs(r, inside, off, split, &edges);
        const inputs = if (split) all[0..3] else all[0..1];
        var reference: ?[3]usize = null;
        for ([_]bool{ false, true }) |mirrored| for (0..KC_TURNS + 1) |t| for (KC_SHIFTS) |at| {
            const turn = if (t == KC_TURNS) KC_ODD_TURN else @as(f64, @floatFromInt(t)) * std.math.pi / 12;
            errdefer std.debug.print("radius {d}, inside {}, {d} zones off, split {}, mirrored {}, turn {d}, at {any}\n", .{ r, inside, off, split, mirrored, turn, at });
            const counts = try iuCounts(inputs, .{ .mirrored = mirrored, .turn = .{ @cos(turn), @sin(turn) }, .at = at });
            if (reference) |ref| try testing.expectEqual(ref, counts) else reference = counts;
        };
        var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (inputs) |input| {
            _ = try o.addInput();
            for (input) |e| try o.addEdge(e);
        }
        try o.run();
        for (KC_REORDER_SEEDS) |seed| {
            errdefer std.debug.print("radius {d}, inside {}, {d} zones off, split {}, reorder seed {d}\n", .{ r, inside, off, split, seed });
            try oracle.expectReorderedArrangement(tol, 0, inputs, &o, null, seed);
        }
    };
}

/// The ends and the arc of the nesting cases' arc: from its west end to its east end over
/// the chord at `KE_NEST_AT`, bowing up the zone to rounding, counter-clockwise where `ccw`.
fn keNestArc(ccw: bool) struct { west: Vec2, east: Vec2, arc: overlay_mod.Arc } {
    const r = KE_NEST_RADIUS;
    const below = r - tol.zone;
    const half = @sqrt(r * r - below * below);
    return .{
        .west = .{ KE_NEST_AT[0] - half, KE_NEST_AT[1] },
        .east = .{ KE_NEST_AT[0] + half, KE_NEST_AT[1] },
        .arc = .{ .c = .{ KE_NEST_AT[0], KE_NEST_AT[1] - below }, .r = r, .ccw = ccw },
    };
}

test "Fuzz overlay: an island's hole topped by an arc bowing the zone from its chord to rounding, another island's ray passing between the arc and its chord, nests in the one face either reading, made in every frame, reordered (find ke's fix, the review)" {
    // Read on its circle the ray met the hole, read as its chord the face: the cycles met
    // first differed and the hole was refused, though both resolve to the face
    talloc.begin();
    defer talloc.end();
    const top = keNestArc(true);
    const bottom: Vec2 = .{ KE_NEST_AT[0], KE_NEST_AT[1] - KE_NEST_DROP };
    const k: Vec2 = .{ top.east[0] + KE_NEST_EAST, KE_NEST_AT[1] + tol.zone / 2 };
    const square = KE_NEST_SQUARE;
    const inputs = [3][]const overlay_mod.InputEdge{
        &.{ .{ .a = .{ 0, 0 }, .b = .{ square, 0 } }, .{ .a = .{ square, 0 }, .b = .{ square, square } }, .{ .a = .{ square, square }, .b = .{ 0, square } }, .{ .a = .{ 0, square }, .b = .{ 0, 0 } } },
        &.{ .{ .a = bottom, .b = top.east }, .{ .a = top.east, .b = top.west, .arc = top.arc }, .{ .a = top.west, .b = bottom } },
        &.{ .{ .a = k, .b = .{ k[0] + KE_NEST_ISLAND, k[1] - KE_NEST_ISLAND / 2 } }, .{ .a = .{ k[0] + KE_NEST_ISLAND, k[1] - KE_NEST_ISLAND / 2 }, .b = .{ k[0] + KE_NEST_ISLAND, k[1] + KE_NEST_ISLAND / 2 } }, .{ .a = .{ k[0] + KE_NEST_ISLAND, k[1] + KE_NEST_ISLAND / 2 }, .b = k } },
    };
    var reference: ?[3]usize = null;
    for ([_]bool{ false, true }) |mirrored| for (0..KC_TURNS + 1) |t| for (KC_SHIFTS) |at| {
        const turn = if (t == KC_TURNS) KC_ODD_TURN else @as(f64, @floatFromInt(t)) * std.math.pi / 12;
        errdefer std.debug.print("mirrored {}, turn {d}, at {any}\n", .{ mirrored, turn, at });
        const counts = try iuCounts(&inputs, .{ .mirrored = mirrored, .turn = .{ @cos(turn), @sin(turn) }, .at = at });
        if (reference) |ref| try testing.expectEqual(ref, counts) else reference = counts;
    };
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    for (inputs) |input| {
        _ = try o.addInput();
        for (input) |e| try o.addEdge(e);
    }
    try o.run();
    // The arc at the zone of its chord to rounding in place, as the case is built to be
    var at_zone: usize = 0;
    for (o.edges.items) |e| {
        const arc = e.arc orelse continue;
        at_zone += @intFromBool(overlay_mod.oneToZone(o.point(e.a), o.point(e.b), arc, null, tol.zone, 2 * KE_NEST_RADIUS + vec.length2(KE_NEST_AT)) == .at_tolerance);
    }
    try testing.expectEqual(@as(usize, 1), at_zone);
    for (KC_REORDER_SEEDS) |seed| try oracle.expectReorderedArrangement(tol, 0, &inputs, &o, null, seed);
}

/// The nesting cases' three cycles as `nestCycles` takes them, into `segments` (`starts`
/// their bounds): the face's square (cycle 0, counter-clockwise), the arc's cycle (cycle 1:
/// a hole under it where `hole`, else a face), and the second island's hole (cycle 2), its
/// leftmost vertex east of the arc's end where `hole`, else between the arc and its chord;
/// mirrored across the chord's line where `mirrored`, moved by `at`, each cycle started
/// `start` segments on.
fn keNestCycles(hole: bool, mirrored: bool, at: Vec2, start: usize, segments: *[10]overlay_mod.Segment, starts: *[4]u32, areas: *[3]f64) void {
    const top = keNestArc(!hole);
    const bottom: Vec2 = .{ KE_NEST_AT[0], KE_NEST_AT[1] - KE_NEST_DROP };
    const k: Vec2 = if (hole) .{ top.east[0] + KE_NEST_EAST, KE_NEST_AT[1] + tol.zone / 2 } else .{ KE_NEST_AT[0], KE_NEST_AT[1] + tol.zone / 2 };
    const square = KE_NEST_SQUARE;
    const k1: Vec2 = .{ k[0] + KE_NEST_ISLAND, k[1] + KE_NEST_ISLAND / 2 };
    const k2: Vec2 = .{ k[0] + KE_NEST_ISLAND, k[1] - KE_NEST_ISLAND / 2 };
    const arc_cycle = if (hole) [3]overlay_mod.InputEdge{ .{ .a = top.west, .b = top.east, .arc = top.arc }, .{ .a = top.east, .b = bottom }, .{ .a = bottom, .b = top.west } } else [3]overlay_mod.InputEdge{ .{ .a = bottom, .b = top.east }, .{ .a = top.east, .b = top.west, .arc = top.arc }, .{ .a = top.west, .b = bottom } };
    const cycles = [3][]const overlay_mod.InputEdge{
        &.{ .{ .a = .{ 0, 0 }, .b = .{ square, 0 } }, .{ .a = .{ square, 0 }, .b = .{ square, square } }, .{ .a = .{ square, square }, .b = .{ 0, square } }, .{ .a = .{ 0, square }, .b = .{ 0, 0 } } },
        &arc_cycle,
        &.{ .{ .a = k, .b = k1 }, .{ .a = k1, .b = k2 }, .{ .a = k2, .b = k } },
    };
    const place = struct {
        fn point(p: Vec2, flip: bool, shift: Vec2) Vec2 {
            const y = if (flip) 2 * KE_NEST_AT[1] - p[1] else p[1];
            return .{ p[0] + shift[0], y + shift[1] };
        }
    }.point;
    var n: u32 = 0;
    for (cycles, 0..) |cycle, ci| {
        starts[ci] = n;
        const len = cycle.len;
        for (0..len) |step| {
            // Mirrored, the cycle runs the other way round, its region still on its left
            const i = (start + step) % len;
            const e = if (mirrored) cycle[len - 1 - i] else cycle[i];
            var seg: overlay_mod.Segment = .{ .a = place(e.a, mirrored, at), .b = place(e.b, mirrored, at), .arc = if (e.arc) |c| .{ .c = place(c.c, mirrored, at), .r = c.r, .ccw = c.ccw } else null, .cycle = @intCast(ci) };
            if (mirrored) std.mem.swap(Vec2, &seg.a, &seg.b);
            segments[n] = seg;
            n += 1;
        }
    }
    starts[3] = n;
    areas.* = .{ square * square, -1, -1 };
    if (!hole) areas[1] = 1;
}

test "Fuzz overlay: a hole's ray passing between an arc bowing the zone from its chord to rounding and the chord nests it by the face each reading resolves to, refused only where the faces differ, mirrored, far out, from every start (find ke's fix, the review)" {
    talloc.begin();
    defer talloc.end();
    var segments: [10]overlay_mod.Segment = undefined;
    var starts: [4]u32 = undefined;
    var areas: [3]f64 = undefined;
    var owner: [3]u32 = undefined;
    for ([_]bool{ true, false }) |hole| for ([_]bool{ false, true }) |mirrored| for (KE_NEST_SHIFTS) |at| for (KE_NEST_STARTS) |start| {
        errdefer std.debug.print("hole {}, mirrored {}, at {any}, start {d}\n", .{ hole, mirrored, at, start });
        keNestCycles(hole, mirrored, at, start, &segments, &starts, &areas);
        // The arc at the zone of its chord to rounding, as the case is built to be
        for (segments[starts[1]..starts[2]]) |sg| if (sg.arc) |arc| {
            const size = 2 * KE_NEST_RADIUS + vec.length2(vec.addScaled2(KE_NEST_AT, at, 1));
            try testing.expect(overlay_mod.oneToZone(sg.a, sg.b, arc, null, tol.zone, size) == .at_tolerance);
        };
        const nested = overlay_mod.nestCycles(talloc.allocator(), &segments, &starts, &areas, tol.zone, 0, &owner);
        if (hole) {
            // Under the arc's hole on its circle, beside it as a chord: the face's either way
            try nested;
            try testing.expectEqual(@as(u32, 0), owner[2]);
            try testing.expectEqual(@as(u32, 0), owner[1]);
        } else {
            // Inside the arc's face on its circle, in the square's as a chord
            try testing.expectError(error.ReadingsDiffer, nested);
        }
    };
}

test "Fuzz solids: a plate's corner edge across the tip of a hull's face, its ends merged onto the tip's two edges, one outside its edge in the face's plane, is in that face, either way round and renumbered (find kg)" {
    // The plate ∪ the hull: the tip of the hull's face at its corner 3e-5 past the plate's
    // end crosses the plate's corner edge, whose ends merge onto the tip's two edges, one
    // 1.7e-5 outside its edge in the face's plane. The edge, a chord across the tip within
    // reach of the face's boundary, was read beside the face by the face's own loops (its
    // middle 1.4e-6 outside them), a section of neither face: the hull's fragment over the
    // plate ran on past the plate's end into the tip, inside the plate by its seams on the
    // plate's top, bottom and side and outside by its component's (`unclassified`,
    // IntersectionFailed). A chord is in the face by the face's loops through the merged
    // vertices the imprint cuts it along (`pave.Filler.ringHolds`): the union refused
    // (`sliver_face`, the tip a sliver of the result), the intersection and the difference
    // made, either way round and renumbered
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try kgOperands(KG_GAP_XSECTS, KG_HULL_SCALE, vec.ZERO3, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    const outcomes = try expectStepRenumbered(&solids[0], &solids[1], &diag);
    try testing.expectEqual(BooleanOutcome{ .refused = .sliver_face }, outcomes[0]);
    try testing.expect(outcomes[1] == .made);
    try testing.expect(outcomes[2] == .made);
}

test "Fuzz solids: a hull's corner past a plate's end near its corner edge, the plate thinner and thicker than twice the tolerance and the corner moved along and across, decided alike mirrored, turned, far, renumbered and either way round, never unclassified (find kg's family)" {
    // Find kg's family: the plate's gap and the hull's shift each of `KG_CASES`, every
    // solid moved by each of the moves, the step either way round and renumbered through
    // the solids oracles (a boolean failing, not refused by design, fails them); mirrored
    // and far as in place, turned made alike or refused; in place, the union as recorded
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KG_CASES) |case| {
        errdefer std.debug.print("the plate's gap {d}, the hull shifted {any}\n", .{ case.xsects, case.shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kgOperands(case.xsects, KG_HULL_SCALE, case.shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        if (case.union_refused) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcomes[0][0]) else try testing.expect(outcomes[0][0] == .made);
    }
}

/// Find kg's operands (`KG_PLATE` …), the plate's gap `xsects` intersection tolerances and
/// the hull scaled `hull_scale` (`KG_HULL_SCALE` the find's) and moved `shift` more, both
/// then moved by `move`: the plate and the hull.
fn kgOperands(xsects: f64, hull_scale: vec.Vec3, shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    const gap: GapShape = .{ .kind = .plate, .at = KG_PLATE[0], .lo = KG_PLATE[1], .hi = KG_PLATE[2], .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, xsects).? };
    var plate_shape = try gap.build(tol, diag);
    defer plate_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KG_HULL, diag);
    defer hull_shape.deinit();
    var placed = [2]Body{
        try euPlaced(&plate_shape, 0, null, KG_PLATE_MOVE, KG_PLATE_NUDGE, diag),
        try euPlaced(&hull_shape, 0, hull_scale, vec.ZERO3, vec.add(KG_HULL_NUDGE, shift), diag),
    };
    defer for (&placed) |*body| body.deinit();
    var plate = try transform.transform(talloc.allocator(), &placed[0], move, .{}, diag);
    errdefer plate.deinit();
    return .{ plate, try transform.transform(talloc.allocator(), &placed[1], move, .{}, diag) };
}

test "Fuzz solids: a hull's face's tip narrowed past a plate's corner edge, under and over twice the merged vertices' reach wide where the edge crosses it, refused or made alike mirrored, turned, far, renumbered and either way round, never unclassified (find kg's narrow tips)" {
    // Find kg's narrow tips: the hull scaled and shifted each of `KG_TIP_CASES`, every solid
    // moved by each of the moves, the step either way round and renumbered through the
    // solids oracles; mirrored and far as in place, turned made alike or refused; in place,
    // each operation as recorded
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KG_TIP_CASES) |case| {
        errdefer std.debug.print("the hull scaled {d} in x, shifted {any}\n", .{ case.x_scale, case.shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kgOperands(KG_GAP_XSECTS, .{ case.x_scale, KG_HULL_SCALE[1], KG_HULL_SCALE[2] }, case.shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        for (case.refused, outcomes[0]) |expected, outcome| {
            if (expected) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
        }
    }
}

test "Fuzz solids: kg's hull's tip sheared, turned and tilted, and a wedge's tip crossed obliquely by a plate's side, a chord longer than the tolerance across a tip narrower than twice the reach, refused or made alike in every frame, either way round and renumbered (the folded merged loops probe)" {
    // The M5 entry gate's folded merged loops probe. `pave.Filler.ringHolds` counts
    // crossings of the merged loops even-odd, which a folded (bow-tie) loop would read
    // wrong. Each case of `KG_SHAPED_TIPS` and `FOLD_TIPS` is asked under every move, the
    // step either way round and renumbered through the solids oracles: mirrored and far as
    // in place, turned made alike or refused, and in place each operation as recorded.
    // In each move the paves of the two are made again, either way round and renumbered,
    // up to where each edge's paves are final (`pave.edgePaves`, before any class that
    // can refuse after the loops are read), and every face's merged loops checked
    // unfolded (`expectLoopsUnfolded`, `mergedFold`, its own control test beside it), so a
    // fold fails the test; every face of both is checked in every run of every case.
    //
    // Counted with `ringHolds` instrumented locally (never committed: each read checked
    // the face's merged loops for two blocks crossing, a block running against its edge's
    // direction, and the loop's turn against the face's own), ReleaseSafe, 2026-12-22,
    // every case under every move either way round and renumbered. Find kg's
    // `KG_TIP_CASES` and `KG_CASES`: 3456 reads. The hull sheared (y by x and x by y, by
    // ±0.3 and ±0.6), turned about z (±0.3, ±0.6) and tilted about x and y (±0.15, ±0.3)
    // about its corner, x scale 1.5 to 8, shifted -4e-5 to 1e-5 along and -1e-5 to 1e-5
    // across: 2520 cases, 168579 reads. The oblique tips at tilts 0, 0.5, 1 and 1.25,
    // skews 0 and 0.6, depths 1e-4 and 1e-3, plates 2.1 and 3 tolerances thick, chords
    // the plate's ±5e-6, ±1.5e-5 and ±2.5e-5, lifts 0, 5e-6 and -1e-5, yaws 0 and 0.3:
    // 1344 cases, 196668 reads. In 339669 of the 368703 reads a merged vertex lay more
    // than 1e-6 off its own edge. In none was a merged loop folded, and every case was
    // decided alike in every frame. The oblique sweep's faces were also checked by the
    // whole run's paves, one way round (68640 faces, none folded; runs refused after the
    // faces are read left out, which `pave.edgePaves` now reads). This test's cases: 675
    // faces checked in each of `KG_SHAPED_TIPS` and 495 in each of `FOLD_TIPS`, none
    // folded.
    //
    // None is reachable. A merged vertex is a pave of every edge within its reach
    // (`onEdges`, for an operand's vertex and for a crossing, `crossingOnEdges`), and is
    // refused beyond reach of the features that made it (`weld`). Two merged vertices on a
    // tip's two edges cross over only when one lies past the other's ray from the tip,
    // which puts it within reach of both edges. It is then a pave of both, and the loop
    // runs through it on each edge: out to it and back, or, two such vertices nearly
    // straight across the tip sorting in opposite orders along the two edges, the same
    // block twice (P1 to P2, the tip, P1 to P2 again), which the even-odd count cancels.
    // Neither is a crossing. Or the vertex lies in an edge's end strip (`edge_too_short`),
    // and a tip that thin is refused below the feature size first (`featureSize`,
    // `below_feature_size`).
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KG_SHAPED_TIPS) |case| {
        errdefer std.debug.print("the hull {t} by {d}, scaled {d} in x, shifted {any}\n", .{ case.shape, case.by, case.x_scale, case.shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kgShapedOperands(case.shape, case.by, case.x_scale, case.shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
            // Every face's loops checked in each run: the paves reach their edges' last pave
            try testing.expectEqual(LOOP_RUNS * (planarFaces(&solids[0]) + planarFaces(&solids[1])), try expectLoopsUnfolded(&solids[0], &solids[1]));
        }
        try expectMovedAlike(&outcomes);
        for (case.refused, outcomes[0]) |expected, outcome| {
            if (expected) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
        }
    }
    for (FOLD_TIPS) |case| {
        errdefer std.debug.print("the oblique tip {any}\n", .{case.tip});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try foldTipOperands(case.tip, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
            // Every face's loops checked in each run: the paves reach their edges' last pave
            try testing.expectEqual(LOOP_RUNS * (planarFaces(&solids[0]) + planarFaces(&solids[1])), try expectLoopsUnfolded(&solids[0], &solids[1]));
        }
        try expectMovedAlike(&outcomes);
        for (case.refused, outcomes[0]) |expected, outcome| {
            if (expected) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
        }
    }
}

/// Find kg's operands (`kgOperands`) with the hull scaled `x_scale` in x, shifted `shift`
/// and reshaped by `shape` `by` about its corner, both then moved by `move`: the plate
/// and the hull.
fn kgShapedOperands(shape: KgShape, by: f64, x_scale: f64, shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var solids = try kgOperands(KG_GAP_XSECTS, .{ x_scale, KG_HULL_SCALE[1], KG_HULL_SCALE[2] }, shift, &Affine.identity, diag);
    defer for (&solids) |*body| body.deinit();
    const linear: Affine = switch (shape) {
        .shear_y => Affine.fromRows(.{ 1, 0, 0, 0, by, 1, 0, 0, 0, 0, 1, 0 }),
        .shear_x => Affine.fromRows(.{ 1, by, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 }),
        .turn => Affine.rotate(vec.Z3, by),
        .tilt_x => Affine.rotate(vec.X3, by),
        .tilt_y => Affine.rotate(vec.Y3, by),
    };
    // The hull's corner, `KG_HULL`'s (0, 2, 2) scaled, nudged and shifted
    const corner = vec.add(vec.add(.{ 0, 2 * KG_HULL_SCALE[1], 2 * KG_HULL_SCALE[2] }, KG_HULL_NUDGE), shift);
    const about = Affine.translate(corner).compose(&linear.compose(&Affine.translate(vec.neg(corner))));
    var shaped = try transform.transform(talloc.allocator(), &solids[1], &about, .{}, diag);
    defer shaped.deinit();
    var plate = try transform.transform(talloc.allocator(), &solids[0], move, .{}, diag);
    errdefer plate.deinit();
    return .{ plate, try transform.transform(talloc.allocator(), &shaped, move, .{}, diag) };
}

/// The half-angle offsets of the edges of the oblique tip `tip` (`FOLD_TIPS`) for a
/// half-angle `alpha`, their sides' tilts `tip.tilt` plus and minus them.
fn foldTipEdges(tip: FoldTip, alpha: f64) [2]f64 {
    return .{ alpha * (1 + tip.skew), alpha * (1 - tip.skew) };
}

/// The largest half-angle of the oblique tip `tip` (`FOLD_TIPS`): its upper edge's tilt
/// under a right angle (by a hundredth), where the edge still crosses the plate's side
/// and the chord grows with the half-angle. Past it the chord's formula turns negative
/// and the bisection would leave the tip pointing away.
fn foldTipLimit(tip: FoldTip) f64 {
    return @min(0.5, 0.99 * (std.math.pi / 2.0 - tip.tilt) / (1 + tip.skew));
}

/// The chord across the oblique tip `tip` at the plate's side for a half-angle `alpha`:
/// its length and its middle's height above the axis's crossing, each edge crossing at
/// `depth`·sin(a)/cos(tilt ± a) from it.
fn foldTipChord(tip: FoldTip, alpha: f64) [2]f64 {
    const a = foldTipEdges(tip, alpha);
    const up = tip.depth * @sin(a[0]) / @cos(tip.tilt + a[0]);
    const down = tip.depth * @sin(a[1]) / @cos(tip.tilt - a[1]);
    return .{ up + down, (up - down) / 2 };
}

/// The oblique tip `tip`'s operands (`FOLD_TIPS`), both moved by `move`: the plate, a box
/// from x = -0.5 to 0.5 ending at y = `FOLD_PLATE_SIDE`, and the wedge, the hull of the
/// tip's face (its tip and two corners 1 along its edges) and that face moved 1 in -x.
/// The tip's half-angle is the one whose chord is `tip.chord` long (by bisection).
fn foldTipOperands(tip: FoldTip, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var lo: f64 = 0;
    var hi: f64 = foldTipLimit(tip);
    for (0..200) |_| {
        const mid = (lo + hi) / 2;
        if (foldTipChord(tip, mid)[0] < tip.chord) lo = mid else hi = mid;
    }
    const alpha = (lo + hi) / 2;
    try testing.expectApproxEqRel(tip.chord, foldTipChord(tip, alpha)[0], 1e-9);
    const a = foldTipEdges(tip, alpha);
    const at: vec.Vec3 = .{ 0, FOLD_PLATE_SIDE + tip.depth * @cos(tip.tilt), -tip.depth * @sin(tip.tilt) };
    const first = vec.add(at, .{ 0, -@cos(tip.tilt + a[0]), @sin(tip.tilt + a[0]) });
    const second = vec.add(at, .{ 0, -@cos(tip.tilt - a[1]), @sin(tip.tilt - a[1]) });
    const back: vec.Vec3 = .{ -1, 0, 0 };
    const points = [_]vec.Vec3{ at, first, second, vec.add(at, back), vec.add(first, back), vec.add(second, back) };
    var wedge_shape = try solid_hull.hull(talloc.allocator(), tol, &points, diag);
    defer wedge_shape.deinit();
    const yaw = Affine.rotateAbout(.{ 0, FOLD_PLATE_SIDE, 0 }, vec.Z3, tip.yaw);
    var wedge = try transform.transform(talloc.allocator(), &wedge_shape, &yaw, .{}, diag);
    defer wedge.deinit();
    const middle = foldTipChord(tip, alpha)[1] + tip.lift;
    var plate_shape = try boxFrom(.{ -0.5, FOLD_PLATE_SIDE - 1, middle - tip.thick / 2 }, .{ 0.5, FOLD_PLATE_SIDE, middle + tip.thick / 2 }, tol, diag);
    defer plate_shape.deinit();
    var plate = try transform.transform(talloc.allocator(), &plate_shape, move, .{}, diag);
    errdefer plate.deinit();
    return .{ plate, try transform.transform(talloc.allocator(), &wedge, move, .{}, diag) };
}

/// The planar faces of `body`.
fn planarFaces(body: *const Body) usize {
    var count: usize = 0;
    for (body.faces.items) |face| {
        if (!face.flags.tombstone and face.surface.kind == .plane) count += 1;
    }
    return count;
}

/// The faces' merged loops of `a` and `b` checked unfolded (`loopsUnfolded`), the two
/// either way round and renumbered by each of `KA_RENUMBER_SEEDS` (`LOOP_RUNS` runs), as
/// the step is asked. The number of faces checked over the runs.
fn expectLoopsUnfolded(a: *const Body, b: *const Body) !usize {
    var count = try loopsUnfolded(a, b) + try loopsUnfolded(b, a);
    for (KA_RENUMBER_SEEDS) |seed| {
        var renumbered_a = try test_renumber.renumberedChecked(a, seed, .geometric);
        defer renumbered_a.deinit();
        var renumbered_b = try test_renumber.renumberedChecked(b, seed +% 1, .geometric);
        defer renumbered_b.deinit();
        count += try loopsUnfolded(&renumbered_a, &renumbered_b);
    }
    return count;
}

/// Every planar face's merged loops of the paves of `a` and `b`, each loop through its
/// edges' paves in order in the face's plane, checked unfolded (`mergedFold`). Read once
/// each edge's paves are final (`pave.edgePaves`), so a class that refuses after the
/// faces' loops are read (`ringHolds`) leaves them read; none where the paves refuse
/// before. The number of faces checked.
fn loopsUnfolded(a: *const Body, b: *const Body) !usize {
    const planar_faces = @import("intersect/planar_faces.zig");
    const traverse = @import("topology/traverse.zig");
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var stage: solid_boolean.pave.Stage = .operands;
    var p = solid_boolean.pave.edgePaves(talloc.allocator(), a, b, tol, .{}, &diag, &stage) catch |err| {
        try oracle.clean(err);
        return 0;
    };
    defer p.deinit();
    var blocks: std.ArrayList(MergedBlock) = .empty;
    defer blocks.deinit(talloc.allocator());
    var count: usize = 0;
    for ([2]*const Body{ a, b }, 0..) |body, k| for (body.faces.items, 0..) |face, fi| {
        if (face.flags.tombstone or face.surface.kind != .plane) continue;
        const f = types.FaceIndex.of(fi);
        const frame = planar_faces.frameOf(body, f).?;
        blocks.clearRetainingCapacity();
        var loops = traverse.Loops.init(body, f);
        while (try loops.next()) |l| {
            var it = traverse.Coedges.init(body, l);
            while (try it.next()) |c| {
                const coedge = body.coedge(c);
                const list = p.edge_paves[k][@backingInt(coedge.edge)].items;
                if (list.len < 2) continue;
                for (0..list.len - 1) |i| {
                    const x = if (coedge.same_sense) list[i].vertex else list[list.len - 1 - i].vertex;
                    const y = if (coedge.same_sense) list[i + 1].vertex else list[list.len - 2 - i].vertex;
                    try blocks.append(talloc.allocator(), .{ .ends = .{ x, y }, .at = .{ planar_faces.flat(frame, p.point(x)), planar_faces.flat(frame, p.point(y)) } });
                }
            }
        }
        if (mergedFold(blocks.items)) |pair| {
            std.debug.print("face {d} of operand {d}: blocks {any} and {any} fold its merged loops\n", .{ fi, k, blocks.items[pair[0]], blocks.items[pair[1]] });
            return error.TestUnexpectedResult;
        }
        count += 1;
    };
    return count;
}

/// The first two of a face's merged blocks `blocks` that fold its loops, or null: two
/// blocks that meet anywhere but at a merged vertex both end at. Two blocks not on one
/// line meet when each one's ends lie on both sides of the other's line or on it
/// (`predicates.orient2d`'s signs, exact): at one point, which is the loops' own corner
/// where they share an end, and a fold otherwise, a crossing through a merged vertex that
/// is an end of one block alone (a block through another's end) included. Blocks on one
/// line (a block run twice, the loop out to a vertex and back) fold nothing.
fn mergedFold(blocks: []const MergedBlock) ?[2]usize {
    const predicates = @import("math/predicates.zig");
    for (blocks, 0..) |u, i| for (blocks[i + 1 ..], i + 1..) |w, j| {
        const sides = [4]f64{
            std.math.sign(predicates.orient2d(u.at[0], u.at[1], w.at[0])),
            std.math.sign(predicates.orient2d(u.at[0], u.at[1], w.at[1])),
            std.math.sign(predicates.orient2d(w.at[0], w.at[1], u.at[0])),
            std.math.sign(predicates.orient2d(w.at[0], w.at[1], u.at[1])),
        };
        // On one line
        if (sides[0] == 0 and sides[1] == 0) continue;
        // Apart: both ends of one strictly on one side of the other's line
        if ((sides[0] == sides[1] and sides[0] != 0) or (sides[2] == sides[3] and sides[2] != 0)) continue;
        const shared = for (u.ends) |x| {
            if (std.mem.indexOfScalar(u32, &w.ends, x) != null) break true;
        } else false;
        if (shared) continue;
        return .{ i, j };
    };
    return null;
}

test "Fuzz solids: the folded merged loops check flags a bow-tie and a crossing through a merged vertex, and passes a block run twice, a loop out to a vertex and back, and a plain loop (the folded merged loops probe's control)" {
    // Hand-made merged loops for `mergedFold`, each read from every start and either way
    // round: a bow-tie in general position and one crossing at a merged vertex, flagged;
    // the doubled block of two paves of both tip edges in opposite orders (P1 to P2, the
    // tip, P1 to P2 again), a spike, a square and a notched square whose bottom blocks
    // either side of the notch lie on one line, sharing no vertex (read by the collinear
    // branch alone: its orient2d signs are all 0), not.
    const Loop = struct { points: []const Vec2, folded: bool };
    const loops = [_]Loop{
        .{ .points = &.{ .{ 0, 0 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 1 } }, .folded = true },
        .{ .points = &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 1, 1 } }, .folded = true },
        .{ .points = &.{ .{ 0, 1 }, .{ 0, -1 }, .{ 2, 0 }, .{ 0, 1 }, .{ 0, -1 } }, .folded = false },
        .{ .points = &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 2, 2 }, .{ 1, 1 }, .{ 0, 1 } }, .folded = false },
        .{ .points = &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, .folded = false },
        .{ .points = &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 2, 1 }, .{ 2, 0 }, .{ 3, 0 }, .{ 3, 2 }, .{ 0, 2 } }, .folded = false },
    };
    for (loops, 0..) |loop, n| for (0..loop.points.len) |start| for ([_]bool{ false, true }) |reversed| {
        errdefer std.debug.print("loop {d} from {d}, reversed {}\n", .{ n, start, reversed });
        // The loop's vertices by point: a point met twice is one merged vertex
        var ids: [8]u32 = undefined;
        for (loop.points, 0..) |q, i| {
            ids[i] = @intCast(i);
            for (loop.points[0..i], 0..) |r, h| {
                if (r[0] == q[0] and r[1] == q[1]) ids[i] = ids[h];
            }
        }
        var blocks: [8]MergedBlock = undefined;
        const m = loop.points.len;
        for (0..m) |i| {
            const from = (start + i) % m;
            const to = (from + 1) % m;
            blocks[i] = if (reversed)
                .{ .ends = .{ ids[to], ids[from] }, .at = .{ loop.points[to], loop.points[from] } }
            else
                .{ .ends = .{ ids[from], ids[to] }, .at = .{ loop.points[from], loop.points[to] } };
        }
        try testing.expectEqual(loop.folded, mergedFold(blocks[0..m]) != null);
    };
}

/// Find kh (the locus_solids session on 69e5705e, run 238183), as the solids fuzzer drew
/// it, every plate at a zone of 1e-4 (`KH_ZONE`): ((A ∪ B) − C) ∪ E. A, the plate over
/// `KH_A` moved `KH_A_MOVE` and nudged `KH_A_NUDGE`, its bottom 6e-12 under E's (the
/// fuzzer drew 1.45e-12, one band at the largest coordinate, whose middle plane then held
/// B's corner within the band at the plates' length, refused `at_tolerance`, find lg); B, over `KH_B` turned `KH_B_TURN` about x and
/// nudged `KH_B_NUDGE`, its corner (2, 1.986, 3) under E's bottom by the tolerance; C, over
/// `KH_C` turned a quarter about x, scaled `KH_C_SCALE` and nudged `KH_C_NUDGE`; E, over
/// `KH_E` nudged `KH_E_NUDGE`, its side x = 2.0002 the tolerance from B's end.
const KH_ZONE: f64 = 1e-4;
const KH_A = [2]vec.Vec3{ .{ -98, 52, 3 }, .{ 52, 102, 4 } };
const KH_A_MOVE: vec.Vec3 = .{ 0.5, 0, 0 };
const KH_A_NUDGE: vec.Vec3 = .{ 0, 1.9999999855049283e-4, 2e-4 - 6e-12 };
const KH_B = [2]vec.Vec3{ .{ -98, 2, 2 }, .{ 2, 52, 3 } };
const KH_B_TURN: f64 = 0.014142253477512098;
const KH_B_NUDGE: vec.Vec3 = .{ 0, 1e-4, 1e-4 };
const KH_C = [2]vec.Vec3{ .{ 2, -48, 2 }, .{ 52, 52, 3 } };
const KH_C_SCALE: vec.Vec3 = .{ 2, 0.5, 2 };
const KH_C_NUDGE: vec.Vec3 = .{ -2e-4, 2e-4, 1e-4 };
const KH_E = [2]vec.Vec3{ .{ 2, -98, 3 }, .{ 52, 102, 4 } };
const KH_E_NUDGE: vec.Vec3 = .{ 2e-4 - 6e-12, 5e-5, 2e-4 };
/// The family's z nudges of A (its bottom against E's at 3.0002): the find's, 6e-12
/// under; 1e-11, 1e-9 and 1e-6 under (one plane to rounding, `canonical.largestBand`
/// 1.4e-6); 6e-12 over; E's exactly; and null, no A at all ((B − C) ∪ E).
const KH_A_LIFTS = [_]?f64{ KH_A_NUDGE[2], 2e-4 - 1e-11, 2e-4 - 1e-9, 2e-4 - 1e-6, 2e-4 + 6e-12, 2e-4, null };
/// `KH_A_LIFTS`' union in place, either way round: made where the bottoms are one plane to
/// rounding but not exactly (their middle plane, which holds B's corner clearly within
/// the tolerance), refused `at_tolerance` where the group's plane is E's exactly (the
/// corner the tolerance from it to rounding, on the result face's boundary).
const KH_UNION_MADE = [KH_A_LIFTS.len]bool{ true, true, true, true, true, false, false };

/// A plate over `box` at `KH_ZONE`, placed as the solids fuzzer places it: turned `turn`
/// about x through the grid's middle, scaled by `scale`, moved by `move`, nudged by
/// `nudge`.
fn khPlate(box: [2]vec.Vec3, turn: f64, scale: ?vec.Vec3, move: vec.Vec3, nudge: vec.Vec3, diag: *Diagnostics) !Body {
    var shape = try boxFrom(box[0], box[1], tolerance.Tolerance.fromZone(KH_ZONE), diag);
    defer shape.deinit();
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.translate(vec.ZERO3);
    if (turn != 0) place = Affine.rotateAbout(middle, vec.X3, turn).compose(&place);
    if (scale) |by| place = Affine.scaleBy(by).compose(&place);
    place = Affine.translate(move).compose(&place);
    place = Affine.translate(nudge).compose(&place);
    return transform.transform(talloc.allocator(), &shape, &place, .{}, diag);
}

/// Find kh's last step, every plate moved by `move` once placed, A nudged `lift` in z (none
/// without A): (A ∪ B) − C, made and sound, and E. The caller frees both.
fn khOperands(lift: ?f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try khPlate(KH_B, KH_B_TURN, null, vec.ZERO3, KH_B_NUDGE, diag);
    count += 1;
    placed[1] = try khPlate(KH_C, std.math.pi / 2.0, KH_C_SCALE, vec.ZERO3, KH_C_NUDGE, diag);
    count += 1;
    placed[2] = try khPlate(KH_E, 0, null, vec.ZERO3, KH_E_NUDGE, diag);
    count += 1;
    if (lift) |z| {
        placed[3] = try khPlate(KH_A, 0, null, KH_A_MOVE, .{ KH_A_NUDGE[0], KH_A_NUDGE[1], z }, diag);
        count += 1;
    }
    var moved: [4]Body = undefined;
    var made: usize = 0;
    defer for (moved[0..made]) |*body| body.deinit();
    for (placed[0..count], moved[0..count]) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    var joined = if (lift != null) try solid_boolean.tests.sound(&moved[3], &moved[0], .@"union") else try moved[0].clone(talloc.allocator());
    defer joined.deinit();
    var cut = try solid_boolean.tests.sound(&joined, &moved[1], .difference);
    errdefer cut.deinit();
    return .{ cut, try moved[2].clone(talloc.allocator()) };
}

test "Fuzz solids: a coplanar group whose planes are one to rounding but not exactly takes their middle plane, not the first operand's, a corner the tolerance under the group made alike either way round (find kh)" {
    // ((A ∪ B) − C) ∪ E: A's bottom and E's, 1.45e-12 apart, are one group the paves found
    // in one plane, one plane to the rounding at the largest coordinate the tolerance takes
    // (`canonical.largestBand`, 1.4e-6). The group took the first operand's plane: A's
    // forward and E's the other way round. B's corner (2, 1.986, 3) lies the tolerance
    // under E's bottom (2e-4 less 2.2e-17) and 1.45e-12 nearer A's, and on the result's
    // bottom face's boundary within the reach of its edge to a merged crossing (gap 1e-4):
    // the result's overlap rules found it clearly within the tolerance of A's plane, made,
    // and at it to rounding of E's, refused (`at_tolerance`). A plane the operands' order
    // chose moved the group past a reading decided at this placement's rounding. Planes
    // one to rounding but not exactly take their middle (`Provenance.middleOf`; Leo,
    // 2026-12-16): the corner 7.2e-13 within it, made either way round
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try khOperands(KH_A_NUDGE[2], &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    const forward = try booleanOutcome(&solids[0], &solids[1], .@"union");
    const swapped = try booleanOutcome(&solids[1], &solids[0], .@"union");
    try testing.expect(forward == .made);
    try testing.expectEqualDeep(forward, swapped);
    const outcomes = try expectStepRenumbered(&solids[0], &solids[1], &diag);
    for (outcomes) |outcome| try testing.expect(outcome == .made);
    var result = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer result.deinit();
    try oracle.expectMirrored(&solids[0], &.{.{ .other = solids[1], .op = .@"union" }}, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a coplanar group's bottoms nudged either side of the band, one plane to rounding, exactly and without the other, decided alike turned, mirrored, far, renumbered and either way round (find kh's family)" {
    // Find kh's family: A's bottom nudged by each of `KH_A_LIFTS` (none: no A), every
    // plate moved by each of the moves, the step either way round and renumbered through
    // the solids oracles; mirrored as not, turned and far made alike or refused (D27); in
    // place, the union made where the group's planes are one to rounding but not exactly
    // (their middle) and refused `at_tolerance` where its plane is E's exactly
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KH_A_LIFTS, KH_UNION_MADE) |lift, made| {
        errdefer std.debug.print("A's bottom nudged {?e}\n", .{lift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try khOperands(lift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        const union_outcome = outcomes[0][0];
        if (made) try testing.expect(union_outcome == .made) else try testing.expectEqual(BooleanOutcome{ .refused = .at_tolerance }, union_outcome);
    }
}

/// Find kh's review case: two boxes whose tops (and bottoms) are one plane, given by two
/// records with one normal bitwise and origins at different corners, the plane tilted by
/// a turn of `KH_TILTS` about `KH_TILT_AXIS`; the second box shifted by each of
/// `KH_SHIFTS` along the plane. Whether the records are one plane exactly is the records'
/// own (`Provenance.middleOf`), never a height read at the group's centroid, which is
/// summed in the operands' order.
const KH_FIRST = [2]vec.Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 1 } };
const KH_SECOND = [2]vec.Vec3{ .{ 0, 0, 0 }, .{ 4, 4, 1 } };
const KH_TILT_AXIS: vec.Vec3 = .{ 1, 2, 3 };
const KH_TILTS = [_]f64{ 0.3, std.math.pi / 4.0, 1e-6, TURN_AT_ANGLE };
const KH_SHIFTS = [_]vec.Vec3{ .{ 2, 1, 0 }, .{ 1.5, 2.25, 0 }, .{ 3, 0.1, 0 }, .{ 0.7, 0.3, 0 } };

/// The two boxes of the review case, the second shifted `shift`, both turned `tilt` about
/// `KH_TILT_AXIS` through the grid's middle, then moved by `move`. The caller frees both.
fn khTiltedOperands(tilt: f64, shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var first_shape = try boxFrom(KH_FIRST[0], KH_FIRST[1], tol, diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(vec.add(KH_SECOND[0], shift), vec.add(KH_SECOND[1], shift), tol, diag);
    defer second_shape.deinit();
    const axis = vec.normalized(KH_TILT_AXIS).?;
    var placed = [2]Body{
        try placedAbout(&first_shape, axis, tilt, vec.ZERO3, vec.ZERO3, diag),
        try placedAbout(&second_shape, axis, tilt, vec.ZERO3, vec.ZERO3, diag),
    };
    defer for (&placed) |*body| body.deinit();
    var first = try transform.transform(talloc.allocator(), &placed[0], move, .{}, diag);
    errdefer first.deinit();
    return .{ first, try transform.transform(talloc.allocator(), &placed[1], move, .{}, diag) };
}

test "Fuzz solids: two records of one tilted plane with origins at different corners are one plane exactly or not alike either way round, two boxes' tops and bottoms, turned, mirrored, far and renumbered (find kh's review)" {
    // Two boxes overlapping in one slab, their tops one group and their bottoms another,
    // each pair two records of one plane (one normal bitwise, origins at the boxes' own
    // corners). Exactness read as the height of the group's centroid over each record
    // hung on the centroid's rounding, which the operands' order sums, so one order could
    // take the first operand's plane and the other a middle plane, refused at a press in
    // one order only (`Provenance.middleOf`). The step either way round and renumbered,
    // every operation made alike in every frame
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KH_TILTS) |tilt| for (KH_SHIFTS) |shift| {
        errdefer std.debug.print("tilted {e}, the second box shifted {any}\n", .{ tilt, shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try khTiltedOperands(tilt, shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        for (outcomes[0]) |outcome| try testing.expect(outcome == .made);
    };
}

/// Find kj's chain, D shifted `shift`, every solid moved by `move` first: the box A, the
/// wall W, the hull H and the box D. The caller frees all four.
fn kjSolids(shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var a_shape = try boxFrom(KJ_A[0], KJ_A[1], tol, diag);
    defer a_shape.deinit();
    var wall_shape = try euWall(KJ_WALL[0], KJ_WALL[1], KJ_WALL[2], KJ_GAP_XSECTS, diag);
    defer wall_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KJ_HULL, diag);
    defer hull_shape.deinit();
    var d_shape = try boxFrom(KJ_D[0], KJ_D[1], tol, diag);
    defer d_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try euPlaced(&a_shape, 0, .{ 1, 1, 1 }, KJ_A_MOVE, KJ_A_NUDGE, diag);
    count += 1;
    placed[1] = try euPlaced(&wall_shape, 0, null, vec.ZERO3, KJ_WALL_NUDGE, diag);
    count += 1;
    placed[2] = try euPlaced(&hull_shape, 0, null, KJ_HULL_MOVE, KJ_HULL_NUDGE, diag);
    count += 1;
    placed[3] = try euPlaced(&d_shape, 0, null, vec.ZERO3, vec.add(KJ_D_NUDGE, shift), diag);
    count += 1;
    var moved: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (moved[0..made]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        made += 1;
    }
    return moved;
}

/// Find kj's last step from its chain (`kjSolids`): (A ∪ W) ∪ H, made and sound, and D.
/// The caller frees both.
fn kjOperands(solids: *const [4]Body) ![2]Body {
    var joined = try solid_boolean.tests.sound(&solids[0], &solids[1], .@"union");
    defer joined.deinit();
    var first = try solid_boolean.tests.sound(&joined, &solids[2], .@"union");
    errdefer first.deinit();
    return .{ first, try solids[3].clone(talloc.allocator()) };
}

/// Find kj's chain as drawn, D shifted `shift`, mirrored in x = 0 as its last step is made
/// or refused in place (`oracle.expectMirrored`, `oracle.expectMirroredRefused`).
fn expectKjMirrored(solids: *const [4]Body, operands: *const [2]Body, diag: *Diagnostics) !void {
    const steps = [_]oracle.Step{ .{ .other = solids[1], .op = .@"union" }, .{ .other = solids[2], .op = .@"union" } };
    for (oracle.OPS) |op| {
        errdefer std.debug.print("the {t} mirrored\n", .{op});
        var made: ?Body = solid_boolean.pipeline.boolean(talloc.allocator(), &operands[0], &operands[1], op, .{}, diag, null) catch |err| blk: {
            try oracle.clean(err);
            break :blk null;
        };
        defer if (made) |*body| body.deinit();
        const all = steps ++ [_]oracle.Step{.{ .other = solids[3], .op = op }};
        if (made) |*result| {
            try oracle.expectMirrored(&solids[0], &all, result, SOLID_REACH, diag);
        } else try oracle.expectMirroredRefused(&solids[0], &steps, &solids[3], op, diag);
        diag.clear();
    }
}

test "Fuzz solids: a box's edge leaving a sliver face's corner along its side, 2e-3 past it within reach of the sliver and a face facing apart, is no stretch of the sliver, the union made alike mirrored, either way round and renumbered (find kj)" {
    // ((A ∪ W) ∪ H) ∪ D: a check of edges within reach of two faces facing apart (deleted
    // since find sd) asked where the block of D's top edge from the sliver's corner has its
    // feet inside the sliver, triangle by triangle. A segment along a triangle's side to rounding is
    // inside it, and the block, on the line of the sliver's side past its end, was read
    // inside the triangle whose other side at that corner, the diagonal, runs 6e-5 rad
    // from it: its whole length, 2e-3 from where the two faces meet, refused
    // (`below_feature_size`). Mirrored, the face's other diagonal left the corner a short
    // side, which cut the block there, and the union was made (`MirrorMade`): made in
    // place, mirrored, either way round and renumbered
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var solids = try kjSolids(vec.ZERO3, &Affine.identity, &diag);
    defer for (&solids) |*body| body.deinit();
    var operands = try kjOperands(&solids);
    defer for (&operands) |*body| body.deinit();
    const outcomes = try expectStepRenumbered(&operands[0], &operands[1], &diag);
    errdefer std.debug.print("in place: {any}\n", .{outcomes});
    try testing.expect(outcomes[0] == .made);
    try expectKjMirrored(&solids, &operands, &diag);
}

test "Fuzz solids: a box's edge along a sliver face's side, on it, a hair either side, over the sliver, clear of it, level with its top and above, and shorter past its corner, decided alike turned, mirrored, far, renumbered and either way round (find kj's family)" {
    // Find kj's family: D shifted by each of `KJ_CASES`, every solid moved by each of the
    // moves, the step either way round and renumbered through the solids oracles;
    // mirrored as not, turned and far made alike or refused (D27); in place, the union as
    // the case has it, and the chain mirrored as made or refused
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KJ_CASES) |case| {
        errdefer std.debug.print("D shifted {any}\n", .{case.shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kjSolids(case.shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var operands = try kjOperands(&solids);
            defer for (&operands) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&operands[0], &operands[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        errdefer std.debug.print("in place: {any}\n", .{outcomes[0]});
        if (case.union_refused) |code| {
            try testing.expectEqual(BooleanOutcome{ .refused = code }, outcomes[0][0]);
        } else try testing.expect(outcomes[0][0] == .made);
        var solids = try kjSolids(case.shift, &Affine.identity, &diag);
        defer for (&solids) |*body| body.deinit();
        var operands = try kjOperands(&solids);
        defer for (&operands) |*body| body.deinit();
        try expectKjMirrored(&solids, &operands, &diag);
    }
}

test "Fuzz solids: a knife's corner off its meeting edge, a box's edge along the knife's side to it, is the knife collapsed into the corner, refused at the corner, or the box touching along its edge alone, alike turned, mirrored, far, renumbered and either way round (find kj's knife window probe)" {
    // The M5 entry gate's knife window probe. Each case of `KJ_KNIFE_CASES` is built and
    // asked under every move, the step either way round and renumbered through
    // the solids oracles, every operation pinned in every frame, with the corner a vertex
    // of the prism and the union's refusal read in each: the corner's vertex named, or the
    // pinch.
    //
    // The knife's two sides are within the angular tolerance (1e-4 as 1 - cos, 0.0141
    // rad), so a corner of one side `d` from where they meet lies within d·0.0141 of the
    // other side's plane. Near the tip it is far under the zone, which no sheet or hull
    // keeps (`tip_dropped`), then under the operand's minimum feature size
    // (`pipeline.featureSize`, twice the tolerance and the gaps, 4e-5 or more:
    // `corner_refused`). Past that the box's edge runs along the lower side within reach
    // of the upper to xsect / sin(angle) from the tip, 2e-3, and its meetings are decided
    // one by one as anywhere (`touching`; refused `below_feature_size` for the two faces
    // facing apart until find sd).
    //
    // The extrusion and the boolean hold different limits. The producers' closing rule
    // (`overlap.refuseMade`, `refuseNear`) runs the overlap rules wherever a pair comes
    // within the minimum feature size (4e-5) and refuses only what the rules find: a corner
    // 1e-5 to 4e-5 from the other plane, turning away there, is built, as architecture.md says
    // ("come nearer where the rules find no fault, is swept as it is"), and every boolean
    // refuses that solid as an operand.
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KJ_KNIFE_CASES) |case| {
        errdefer std.debug.print("the corner {e} from the tip, {t}\n", .{ case.d, case.is });
        const corner = kjKnifeCorner(case.d);
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kjKnife(case.d, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            // The corner is a vertex of the prism, and the tip one where the knife is kept.
            try testing.expect(kjVertexAt(&solids[0], move.point(corner)) != null);
            try testing.expectEqual(case.is != .tip_dropped, kjVertexAt(&solids[0], move.point(vec.ZERO3)) != null);
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
            const found = try kjKnifeFinding(&solids[0], &solids[1]);
            errdefer std.debug.print("the union: {any}\n", .{found});
            switch (case.is) {
                .tip_dropped => try testing.expect(found == null),
                .corner_refused => {
                    const f = found.?;
                    try testing.expectEqualStrings("two features of the first operand that do not meet,", f.label);
                    try testing.expect(f.entity.kind == .vertex);
                    const at = solids[0].point(types.VertexIndex.of(f.entity.index));
                    const top = vec.add(corner, vec.Z3);
                    try testing.expect(vec.distance(at, move.point(corner)) < KJ_KNIFE_NEAR or vec.distance(at, move.point(top)) < KJ_KNIFE_NEAR);
                    try testing.expectApproxEqAbs(case.d * @sin(KJ_KNIFE_ANGLE), f.measured, KJ_KNIFE_NEAR);
                },
                .touching => try testing.expectEqual(diagnostics.Code.pinched, found.?.code),
            }
            // Every operation as pinned, in every frame.
            for (case.refused, outcomes[m]) |expected, outcome| {
                if (expected) |code| try testing.expectEqual(BooleanOutcome{ .refused = code }, outcome) else try testing.expect(outcome == .made);
            }
        }
        try expectMovedAlike(&outcomes);
    }
}

/// Find kj's knife window probe's corner `d` from the tip (`KJ_KNIFE_ANGLE` below the x
/// axis), on the prism's bottom.
fn kjKnifeCorner(d: f64) vec.Vec3 {
    return .{ d * @cos(KJ_KNIFE_ANGLE), -d * @sin(KJ_KNIFE_ANGLE), 0 };
}

/// Find kj's knife window probe's prism (`KJ_KNIFE_ANGLE` …), its corner `d` from the tip.
fn kjKnifePrism(d: f64, diag: *Diagnostics) !Body {
    const corner = kjKnifeCorner(d);
    const outline = [_]Vec2{ .{ 1, 0 }, .{ 0, 0 }, .{ corner[0], corner[1] }, .{ corner[0], -0.5 }, .{ 1, -0.5 } };
    var sheet_body = try primitives.polygon(talloc.allocator(), tol, &outline, diag);
    defer sheet_body.deinit();
    return sweep.extrude(talloc.allocator(), &sheet_body, vec.Z3, .{}, diag);
}

/// Find kj's knife window probe's operands, the corner `d` from the tip, both moved by
/// `move`: the prism and the box.
fn kjKnife(d: f64, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var prism = try kjKnifePrism(d, diag);
    defer prism.deinit();
    // The box in the lower side's frame: x along its line from the tip, the box at -y.
    var box_shape = try boxFrom(.{ KJ_KNIFE_SPAN[0], -1, -1 }, .{ KJ_KNIFE_SPAN[1], 0, KJ_KNIFE_LIFT }, tol, diag);
    defer box_shape.deinit();
    const along = move.compose(&Affine.rotate(vec.Z3, -KJ_KNIFE_ANGLE));
    var moved = try transform.transform(talloc.allocator(), &prism, move, .{}, diag);
    errdefer moved.deinit();
    return .{ moved, try transform.transform(talloc.allocator(), &box_shape, &along, .{}, diag) };
}

/// The vertex of `body` within `KJ_KNIFE_NEAR` of `p`, if any.
fn kjVertexAt(body: *const Body, p: vec.Vec3) ?types.VertexIndex {
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        if (vec.distance(body.point(types.VertexIndex.of(i)), p) < KJ_KNIFE_NEAR) return types.VertexIndex.of(i);
    }
    return null;
}

/// The finding the union of `a` and `b` is refused with, or null when it is made.
fn kjKnifeFinding(a: *const Body, b: *const Body) !?diagnostics.Finding {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, .@"union", .{}, &diag, null) catch |err| {
        try oracle.clean(err);
        return diag.first().?;
    };
    result.deinit();
    return null;
}

/// An outline edge from `a` to `b`, an arc of `bulge` when given (the fuzzer's draw: the
/// circle through both ends whose centre is that share of the half-chord off the chord's
/// middle, to the left when positive), counter-clockwise when `ccw`.
fn kkEdge(a: Vec2, b: Vec2, bulge: ?f64, ccw: bool) overlay_mod.InputEdge {
    var e: overlay_mod.InputEdge = .{ .a = a, .b = b };
    if (bulge) |share| {
        const half = vec.scale2(vec.sub2(b, a), 0.5);
        const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), share));
        e.arc = .{ .c = c, .r = vec.distance2(a, c), .ccw = ccw };
    }
    return e;
}

/// Sheet `sheet_body` extruded `height`: made, its own rules passing it, and every check of
/// the fuzzer's extrusion (`fuzz.expectSolidMesh`: the checker, the overlap rules, the mesh,
/// the volume, the sections).
fn expectKkSwept(sheet_body: *const Body, height: f64, diag: *Diagnostics) !void {
    var solid = try sweep.extrude(talloc.allocator(), sheet_body, .{ 0, 0, height }, .{}, diag);
    defer solid.deinit();
    try solid_overlap.check(talloc.allocator(), &solid, .{}, diag);
    try fuzz.expectSolidMesh(sheet_body, height, diag);
}

test "Fuzz chains: a sheet's arc through its seam to its end on a line the intersection tolerance above the seam, extruded, passes the overlap rules: the seam is no point of the cap asked onto the side's plane (find kk)" {
    // The chain's sheet grown and shrunk as the find's, then its extrusion: refused
    // `at_tolerance` by the plain rules (the seam 2e-5 under the line's side to rounding,
    // and at its corner), while the sweep's own rules, which take the run across the seam
    // whole, made it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first: [KK_RINGS[0].len]overlay_mod.InputEdge = undefined;
    for (&first, 0..) |*e, k| e.* = kkEdge(KK_RINGS[0][k], KK_RINGS[0][(k + 1) % first.len], if (k == KK_ARC_EDGE) KK_ARC_BULGE else null, false);
    var second: [KK_RINGS[1].len]overlay_mod.InputEdge = undefined;
    for (&second, 0..) |*e, k| e.* = kkEdge(KK_RINGS[1][k], KK_RINGS[1][(k + 1) % second.len], null, false);
    var given = try primitives.outlines(talloc.allocator(), tol, &.{ &first, &second }, &diag);
    defer given.deinit();
    var grown = try offset.offset(talloc.allocator(), &given, KK_GROW, .bevel, KK_GROW_LIMIT, .{}, &diag);
    defer grown.deinit();
    var shrunk = try offset.offset(talloc.allocator(), &grown, KK_SHRINK, .round, KK_SHRINK_LIMIT, .{}, &diag);
    defer shrunk.deinit();
    try expectSound(&shrunk, &diag);
    try expectKkSwept(&shrunk, KK_HEIGHT, &diag);
}

/// Find kk's family's sheet (`KK_CENTRE` …): a quarter disc of radius `r`, from its bottom
/// counter-clockwise up through the seam at +x to where it meets the line `line_xsects`
/// intersection tolerances above the centre, back along the line to over the centre and
/// down, each point turned `turn` about the origin after a mirror in x or y (`mirror`: 0
/// none, 1 in x, 2 in y; an arc's sense with it) and shifted `shift`. Built in its frame,
/// so its circle's seam is at +x there: at the line in place and mirrored in y.
fn kkSheet(r: f64, line_xsects: f64, turn: f64, mirror: usize, shift: Vec2, diag: *Diagnostics) !Body {
    const h = line_xsects * tol.xsect;
    const c = KK_CENTRE;
    const local = [3]Vec2{ .{ c[0], c[1] - r }, .{ c[0] + @sqrt(r * r - h * h), c[1] + h }, .{ c[0], c[1] + h } };
    const Place = struct {
        turn: f64,
        mirror: usize,
        shift: Vec2,
        fn at(self: @This(), p: Vec2) Vec2 {
            var q = p;
            if (self.mirror == 1) q[0] = -q[0];
            if (self.mirror == 2) q[1] = -q[1];
            const cos = @cos(self.turn);
            const sin = @sin(self.turn);
            return vec.add2(.{ cos * q[0] - sin * q[1], sin * q[0] + cos * q[1] }, self.shift);
        }
    };
    const place: Place = .{ .turn = turn, .mirror = mirror, .shift = shift };
    const p = [3]Vec2{ place.at(local[0]), place.at(local[1]), place.at(local[2]) };
    const centre = place.at(c);
    const ring = [3]overlay_mod.InputEdge{
        .{ .a = p[0], .b = p[1], .arc = .{ .c = centre, .r = r, .ccw = mirror == 0 } },
        .{ .a = p[1], .b = p[2] },
        .{ .a = p[2], .b = p[0] },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
}

test "Fuzz chains: a quarter disc's arc through its seam to a line within, at, either side of and past the intersection tolerance above the seam, extruded, is made and passes the overlap rules, turned, mirrored, far and reordered (find kk's family)" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_RADII) |r| for (KK_LINE_XSECTS) |line| for (KK_TURNS) |turn| for (0..3) |mirror| for (KK_SHIFTS) |shift| {
        errdefer std.debug.print("radius {d}, line {d} tolerances up, turned {d}, mirror {d}, shifted {any}\n", .{ r, line, turn, mirror, shift });
        var sheet_body = try kkSheet(r, line, turn, mirror, shift, &diag);
        defer sheet_body.deinit();
        try expectSound(&sheet_body, &diag);
        try expectKkSwept(&sheet_body, KK_HEIGHT, &diag);
        // The seam at the line: the sheet reordered too
        if (turn != 0 or mirror == 1) continue;
        for (KK_REORDER_SEEDS) |seed| {
            errdefer std.debug.print("reordered by seed {d}\n", .{seed});
            var reordered = try test_reorder.sheet(talloc.allocator(), &sheet_body, seed);
            defer reordered.deinit();
            try expectKkSwept(&reordered, KK_HEIGHT, &diag);
        }
    };
}

/// The length of the pieces planar faces `fa` of `a` and `fb` of `b` share
/// (`planar_faces.meet`, a point at a face's boundary to rounding taken for the boundary).
fn kkShared(a: *const Body, fa: u32, b: *const Body, fb: u32, diag: *Diagnostics) !f64 {
    const planar_faces = @import("intersect/planar_faces.zig");
    const Smooth = @import("topology/smooth.zig").Smooth;
    var smooth_a = try Smooth.init(talloc.allocator(), a);
    defer smooth_a.deinit(talloc.allocator());
    var smooth_b = try Smooth.init(talloc.allocator(), b);
    defer smooth_b.deinit(talloc.allocator());
    var pieces: std.ArrayList(planar_faces.Piece) = .empty;
    defer pieces.deinit(talloc.allocator());
    var band: planar_faces.Band = .{};
    const relation = try planar_faces.meet(talloc.allocator(), a, &smooth_a, types.FaceIndex.of(fa), b, &smooth_b, types.FaceIndex.of(fb), .{ null, null }, tol, &band, &pieces, diag);
    if (relation != .crossing) return 0;
    var length: f64 = 0;
    for (pieces.items) |piece| length += vec.distance(piece.a, piece.b);
    return length;
}

/// A box `size` in size from corner `at`, moved by `move`.
fn kkBox(size: vec.Vec3, at: vec.Vec3, move: *const Affine, diag: *Diagnostics) !Body {
    var b = try primitives.box(talloc.allocator(), tol, size[0], size[1], size[2], false, diag);
    defer b.deinit();
    return transform.transform(talloc.allocator(), &b, &move.compose(&Affine.translate(at)), .{}, diag);
}

/// The unit disc's arc of `KK_CROSSING_ARCS` from `from` to `to` degrees closed by its
/// chord, extruded `KK_HEIGHT` and moved by `move`.
fn kkCrossingArc(from: f64, to: f64, move: *const Affine, diag: *Diagnostics) !Body {
    const a: Vec2 = .{ @cos(std.math.degreesToRadians(from)), @sin(std.math.degreesToRadians(from)) };
    const b: Vec2 = .{ @cos(std.math.degreesToRadians(to)), @sin(std.math.degreesToRadians(to)) };
    const ring = [2]overlay_mod.InputEdge{ .{ .a = a, .b = b, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } }, .{ .a = b, .b = a } };
    var sheet_body = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
    defer sheet_body.deinit();
    var solid = try sweep.extrude(talloc.allocator(), &sheet_body, .{ 0, 0, KK_HEIGHT }, .{}, diag);
    defer solid.deinit();
    return transform.transform(talloc.allocator(), &solid, move, .{}, diag);
}

test "Fuzz chains: a cap's arc over a half turn from a corner on a box's face across the disc meets the face again inside it, the run read across its seam or with none, in every frame (the review of find kk)" {
    // An end of a curve on the plane was taken as where it meets the plane, the only place:
    // right for a line, but a circle meets a plane twice, and the arc's second crossing,
    // inside the box's face, was never asked. Before the fix the seam split one of these
    // runs where the other had none; both met the face at their start alone
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_CROSSING_ARCS) |arc| for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("arc from {d}° to {d}°, move {d}\n", .{ arc[0], arc[1], m });
        var disc = try kkCrossingArc(arc[0], arc[1], &move, &diag);
        defer disc.deinit();
        const start = std.math.degreesToRadians(arc[0]);
        var box = try kkBox(KK_BOX, .{ -KK_BOX[0] / 2, @sin(start) - KK_BOX[1], -1 }, &move, &diag);
        defer box.deinit();
        const cap = solid_boolean.tests.facing(&disc, move.vector(.{ 0, 0, -1 }));
        const face = solid_boolean.tests.facing(&box, move.vector(.{ 0, 1, 0 }));
        // The chord across the disc from the arc's start to where it meets the face again
        try testing.expectApproxEqAbs(2 * @abs(@cos(start)), try kkShared(&disc, cap, &box, face, &diag), 1e-6);
    };
}

test "Fuzz chains: a disc's cap whose circle comes within, at, past or across the intersection tolerance of a box's face meets it alike wherever the circle's seams lie, one closed curve, in every frame (the review of find kk)" {
    // Read piece by piece, the seam at +x a vertex asked onto the face's plane: refused at
    // the tolerance to rounding, and a point piece within it, where the seams turned
    // elsewhere met nothing; across the face, the two crossings either side of the seam
    // were never asked, each half starting on the plane
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_CIRCLE_GAPS) |gap| for (MOVES, 0..) |move, m| {
        var shared: ?f64 = null;
        for (KK_SEAM_TURNS) |seam_turn| {
            errdefer std.debug.print("{d} tolerances out, move {d}, seams turned {d}\n", .{ gap, m, seam_turn });
            var disc0 = try primitives.circle(talloc.allocator(), tol, 1, &diag);
            defer disc0.deinit();
            var turned = try transform.transform(talloc.allocator(), &disc0, &Affine.rotate(vec.Z3, seam_turn), .{}, &diag);
            defer turned.deinit();
            var solid = try sweep.extrude(talloc.allocator(), &turned, .{ 0, 0, KK_HEIGHT }, .{}, &diag);
            defer solid.deinit();
            var disc = try transform.transform(talloc.allocator(), &solid, &move, .{}, &diag);
            defer disc.deinit();
            var box = try kkBox(KK_SIDE_BOX, .{ 1 + gap * tol.xsect, -KK_SIDE_BOX[1] / 2, -1 }, &move, &diag);
            defer box.deinit();
            const cap = solid_boolean.tests.facing(&disc, move.vector(.{ 0, 0, -1 }));
            const face = solid_boolean.tests.facing(&box, move.vector(.{ -1, 0, 0 }));
            const length = try kkShared(&disc, cap, &box, face, &diag);
            if (shared) |want| try testing.expectApproxEqAbs(want, length, 1e-6) else shared = length;
        }
        // Across it, the chord between the two crossings; else nothing
        const across = if (gap < 0) 2 * @sqrt(1 - (1 + gap * tol.xsect) * (1 + gap * tol.xsect)) else 0;
        try testing.expectApproxEqAbs(across, shared.?, 1e-6);
    };
}

/// The ring `KK_RING_SQUARE` revolved a full turn, its profile turned `turn` about the axis
/// first, moved by `move`.
fn kkRing(turn: f64, move: *const Affine, diag: *Diagnostics) !Body {
    var flat = try primitives.polygon(talloc.allocator(), tol, &KK_RING_SQUARE, diag);
    defer flat.deinit();
    var stood = try transform.transform(talloc.allocator(), &flat, &Affine.rotate(vec.Z3, turn).compose(&Affine.rotate(vec.X3, std.math.pi / 2.0)), .{}, diag);
    defer stood.deinit();
    var ring = try sweep.revolve(talloc.allocator(), &stood, vec.ZERO3, vec.Z3, 2 * std.math.pi, .{}, diag);
    defer ring.deinit();
    return transform.transform(talloc.allocator(), &ring, move, .{}, diag);
}

/// What the ring's planar faces share with face `face` of `box` (`kkShared`): their total
/// length, or the first refusal's code.
const KkRingOutcome = union(enum) { length: f64, refused: diagnostics.Code };

fn kkRingOutcome(ring: *const Body, box: *const Body, face: u32, diag: *Diagnostics) !KkRingOutcome {
    var total: f64 = 0;
    for (ring.faces.items, 0..) |f, i| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        total += kkShared(ring, @intCast(i), box, face, diag) catch |err| {
            if (err == error.OutOfMemory) return err;
            const code = diag.first().?.code;
            diag.clear();
            return .{ .refused = code };
        };
    }
    return .{ .length = total };
}

/// The ring's outcomes against `box`'s face facing `normal` (before the move), every turn of
/// `KK_RING_TURNS` alike.
fn expectKkRingAlike(gap: f64, box_size: vec.Vec3, box_at: vec.Vec3, normal: vec.Vec3, diag: *Diagnostics) !void {
    for (MOVES, 0..) |move, m| {
        var first: ?KkRingOutcome = null;
        for (KK_RING_TURNS) |turn| {
            errdefer std.debug.print("{d} tolerances out, move {d}, turned {d}: in the first turn {any}\n", .{ gap, m, turn, first });
            var ring = try kkRing(turn, &move, diag);
            defer ring.deinit();
            var box = try kkBox(box_size, box_at, &move, diag);
            defer box.deinit();
            const outcome = try kkRingOutcome(&ring, &box, solid_boolean.tests.facing(&box, move.vector(normal)), diag);
            if (first) |want| switch (want) {
                .refused => |code| try testing.expectEqual(KkRingOutcome{ .refused = code }, outcome),
                .length => |length| {
                    try testing.expect(outcome == .length);
                    try testing.expectApproxEqAbs(length, outcome.length, 1e-6);
                },
            } else first = outcome;
        }
    }
}

test "Fuzz chains: a full revolution's caps are whole planes whose rim meets a box's face across it alike wherever the turn's split angles lie, within, at, past and across the intersection tolerance, in every frame (the revolve review of find kk)" {
    // Split at 0 and π, the caps' rim vertex at the split asked onto the face's plane was
    // refused at the tolerance to rounding, and across it the crossings beside it lost,
    // where the profile turned 0.3 met the face alike everywhere
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_RING_GAPS) |gap| try expectKkRingAlike(gap, KK_SIDE_BOX, .{ 2 + gap * tol.xsect, -KK_SIDE_BOX[1] / 2, -1 }, .{ -1, 0, 0 }, &diag);
}

test "Fuzz chains: a full revolution's caps meet a box's face beside where the turn's split line lay alike wherever its split angles lie, within, at and past the intersection tolerance of that line, in every frame (the revolve review of find kk)" {
    // Split at 0, the line between the caps' halves under the face was their boundary, and
    // the chord along it was claimed by both halves, twice the length
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_RING_GAPS) |gap| try expectKkRingAlike(gap, KK_LINE_BOX, .{ KK_LINE_X, gap * tol.xsect, -1 }, .{ 0, -1, 0 }, &diag);
}

test "Fuzz chains: a partial turn past a half turn whose caps' middle split is a rim vertex within, at and past the intersection tolerance of a box's face meets the face alike with the split elsewhere or none, in every frame (the middle split probe, from the revolve review of find kk)" {
    // The M5 entry gate's middle split probe: each turn of `KK_PARTIAL_TURNS` from 0 (the
    // split at the rim's touching point), from each of `KK_SPLIT_STARTS` (the split 0.3 rad
    // aside) and the full turn, against the box's face each of `KK_SPLIT_GAPS` out, every
    // move: what the caps share with the face (`kkRingOutcome`: the planar faces' meets'
    // length, or the refusal) alike in each. The booleans of curved bodies are not built
    // (M5), so the planar faces' meet is the reading, as the revolve review's tests take it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_SPLIT_GAPS) |gap| for (MOVES, 0..) |move, m| {
        var box = try kkBox(KK_SIDE_BOX, .{ -2 - gap * tol.xsect - KK_SIDE_BOX[0], -KK_SIDE_BOX[1] / 2, -1 }, &move, &diag);
        defer box.deinit();
        const face = solid_boolean.tests.facing(&box, move.vector(vec.X3));
        var whole = try kkRing(0, &move, &diag);
        defer whole.deinit();
        const want = try kkRingOutcome(&whole, &box, face, &diag);
        for (KK_PARTIAL_TURNS) |angle| for ([_]f64{0} ++ KK_SPLIT_STARTS) |start| {
            errdefer std.debug.print("{d} tolerances out, move {d}, the turn {d} from {d}: the full turn {any}\n", .{ gap, m, angle, start, want });
            var ring = try kkPartialRing(&KK_RING_SQUARE, start, angle, &move, &diag);
            defer ring.deinit();
            const outcome = try kkRingOutcome(&ring, &box, face, &diag);
            switch (want) {
                .refused => |code| try testing.expectEqual(KkRingOutcome{ .refused = code }, outcome),
                .length => |length| {
                    try testing.expect(outcome == .length);
                    try testing.expectApproxEqAbs(length, outcome.length, 1e-6);
                },
            }
        };
    };
}

/// `profile` (`KK_RING_SQUARE` or `KK_DISC_SQUARE`) stood up in the xz plane, turned
/// `start` about the axis, revolved by `angle` and moved by `move`.
fn kkPartialRing(profile: []const Vec2, start: f64, angle: f64, move: *const Affine, diag: *Diagnostics) !Body {
    var flat = try primitives.polygon(talloc.allocator(), tol, profile, diag);
    defer flat.deinit();
    var stood = try transform.transform(talloc.allocator(), &flat, &Affine.rotate(vec.Z3, start).compose(&Affine.rotate(vec.X3, std.math.pi / 2.0)), .{}, diag);
    defer stood.deinit();
    var ring = try sweep.revolve(talloc.allocator(), &stood, vec.ZERO3, vec.Z3, angle, .{}, diag);
    defer ring.deinit();
    return transform.transform(talloc.allocator(), &ring, move, .{}, diag);
}

/// The start of a turn by `angle` (one of `KK_PARTIAL_TURNS`, either way) whose middle
/// split lies half a turn from the profile's place, put `aside` past that
/// (`kkPartialRing`'s start): a turn by a negative angle runs from start + angle to
/// start, its middle at start + angle + π.
fn kkSplitStart(angle: f64, aside: f64) f64 {
    return (if (angle < 0) -angle else 0) + aside;
}

test "Fuzz chains: a partial turn past a half turn, a ring or a disc, either way, its middle split at a rim point or aside, is a valid solid whose every plane is one face, in every frame (find kx's family)" {
    // The middle split is the curved faces' alone (D7): each level line of the profile
    // sweeps one plane across it, so a ring's turn has the two caps and two level planes
    // beside its two cylinders' two halves each, a disc's (its side on the axis sweeping
    // nothing) the same planes beside its one cylinder's halves; its volume the full
    // turn's by the turn's share
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_SPLIT_PROFILES, [_]usize{ 8, 6 }) |profile, faces| for (MOVES, 0..) |move, m| {
        var whole = try kkPartialRing(profile, 0, 2 * std.math.pi, &move, &diag);
        defer whole.deinit();
        const full = (try mass.mass(&whole, .{}, &diag)).volume;
        for (KK_PARTIAL_TURNS) |turn| for (KK_SPLIT_SIGNS) |sign| for ([_]f64{0} ++ KK_SPLIT_STARTS) |aside| {
            const angle = sign * turn;
            errdefer std.debug.print("profile {d} long, move {d}, the turn {d} put {d} aside\n", .{ profile.len, m, angle, aside });
            var ring = try kkPartialRing(profile, kkSplitStart(angle, aside), angle, &move, &diag);
            defer ring.deinit();
            try test_helpers.expectValidAt(&ring, .global);
            try solid_overlap.check(talloc.allocator(), &ring, .{}, &diag);
            var planes: usize = 0;
            var live: usize = 0;
            for (ring.faces.items) |f| {
                if (f.flags.tombstone) continue;
                live += 1;
                if (f.surface.kind == .plane) planes += 1;
            }
            try testing.expectEqual(@as(usize, 4), planes);
            try testing.expectEqual(faces, live);
            try testing.expectApproxEqRel(full * turn / (2 * std.math.pi), (try mass.mass(&ring, .{}, &diag)).volume, 1e-9);
        };
    };
}

test "Fuzz chains: a partial turn past a half turn, a ring or a disc, either way, its middle split a rim vertex within, at, past and across the intersection tolerance of a box's face, meets the face alike with the split aside or none, in every frame (find kx's family)" {
    // The middle split probe's reading (`kkRingOutcome`) over both profiles and both ways
    // of turning: a corner of each sector at the split, the rim vertex there took the
    // crossings beside it into its reach, and at the tolerance was refused, where the
    // full turn and the split aside met the face alike
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_SPLIT_PROFILES) |profile| for (KK_SPLIT_GAPS) |gap| for (MOVES, 0..) |move, m| {
        var box = try kkBox(KK_SIDE_BOX, .{ -2 - gap * tol.xsect - KK_SIDE_BOX[0], -KK_SIDE_BOX[1] / 2, -1 }, &move, &diag);
        defer box.deinit();
        const face = solid_boolean.tests.facing(&box, move.vector(vec.X3));
        var whole = try kkPartialRing(profile, 0, 2 * std.math.pi, &move, &diag);
        defer whole.deinit();
        const want = try kkRingOutcome(&whole, &box, face, &diag);
        for (KK_PARTIAL_TURNS) |turn| for (KK_SPLIT_SIGNS) |sign| for ([_]f64{0} ++ KK_SPLIT_STARTS) |aside| {
            const angle = sign * turn;
            errdefer std.debug.print("profile {d} long, {d} tolerances out, move {d}, the turn {d} put {d} aside: the full turn {any}\n", .{ profile.len, gap, m, angle, aside, want });
            var ring = try kkPartialRing(profile, kkSplitStart(angle, aside), angle, &move, &diag);
            defer ring.deinit();
            const outcome = try kkRingOutcome(&ring, &box, face, &diag);
            switch (want) {
                .refused => |code| try testing.expectEqual(KkRingOutcome{ .refused = code }, outcome),
                .length => |length| {
                    try testing.expect(outcome == .length);
                    try testing.expectApproxEqAbs(length, outcome.length, 1e-6);
                },
            }
        };
    };
}

/// The profile touching the axis (`KK_APEX_CASES`): `pole` the sphere's, else the cone's,
/// its inner end `d` from the axis.
fn kkTouching(pole: bool, d: f64, diag: *Diagnostics) !Body {
    const cone = [3]overlay_mod.InputEdge{ .{ .a = .{ d, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 1, 0 }, .b = .{ 0.5, 1 } }, .{ .a = .{ 0.5, 1 }, .b = .{ d, 0 } } };
    const sphere = [3]overlay_mod.InputEdge{ .{ .a = .{ d, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 1, 0 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ d, 0 }, .arc = .{ .c = .{ 0, 1 }, .r = 1, .ccw = false } } };
    return primitives.outlines(talloc.allocator(), tol, &.{if (pole) &sphere else &cone}, diag);
}

/// `kkTouching`'s profile stood up in the xz plane, moved by `move` with the axis, and
/// revolved by `angle`.
fn kkTouchingRevolved(pole: bool, d: f64, angle: f64, move: test_moves.Move, diag: *Diagnostics) !Body {
    var flat = try kkTouching(pole, d, diag);
    defer flat.deinit();
    var stood = try transform.transform(talloc.allocator(), &flat, &move.affine.compose(&Affine.rotate(vec.X3, std.math.pi / 2.0)), .{}, diag);
    defer stood.deinit();
    // A mirror turns the profile's normal against the axis: the axis turns too
    const along = move.affine.vector(vec.Z3);
    return sweep.revolve(talloc.allocator(), &stood, move.affine.point(vec.ZERO3), if (move.mirrored) vec.neg(along) else along, angle, .{}, diag);
}

test "Fuzz chains: a full revolution of a profile touching the axis at a point, a cone's apex or a sphere's pole in its disc's centre, is refused pinched in every frame (the review of the revolve review of find kk)" {
    // Made with its disc whole, the apex inside the disc and nothing sharing it (and
    // before, the sectors' corner at the apex, NotValid by the Euler characteristic)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ false, true }) |pole| for (test_moves.MOVES, 0..) |move, m| {
        errdefer std.debug.print("pole {}, move {d}\n", .{ pole, m });
        try testing.expectError(error.Degenerate, kkTouchingRevolved(pole, 0, 2 * std.math.pi, move, &diag));
        try testing.expectEqual(diagnostics.Code.pinched, diag.findings.items[diag.findings.items.len - 1].code);
        diag.clear();
    };
}

test "Fuzz chains: a cone's apex within, at and past the zone from the axis, turned fully, a quarter and three quarters, is refused pinched, at the tolerance, below the feature size, or made valid alike in every frame (the review of the revolve review of find kk)" {
    // A partial turn's faces about the apex are one fan, its caps closing them: no touch
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KK_APEX_CASES) |case| for (test_moves.MOVES, 0..) |move, m| {
        errdefer std.debug.print("{d} zones, angle {d}, move {d}: {any}\n", .{ case.zones, case.angle, m, diag.first() });
        const swept = kkTouchingRevolved(false, case.zones * tol.zone, case.angle, move, &diag);
        if (case.refused) |code| {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(code, diag.findings.items[diag.findings.items.len - 1].code);
        } else {
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
        }
        diag.clear();
    };
}

/// The extrusion of `sheet_body` by `KL_HEIGHT` meshed with no tip pruned from a cap (a
/// tip both caps lose while the sides run through it opens the mesh) and held to the
/// chains' oracle, closed (`expectSolidMesh`).
fn expectKlMeshed(sheet_body: *const Body, diag: *Diagnostics) !void {
    const tessellate = @import("mesh/tessellate.zig");
    var solid = try sweep.extrude(talloc.allocator(), sheet_body, .{ 0, 0, KL_HEIGHT }, .{}, diag);
    defer solid.deinit();
    var mesh = try tessellate.tessellate(talloc.allocator(), &solid, .{}, .{}, diag);
    defer mesh.deinit(talloc.allocator());
    for (mesh.faces) |range| {
        errdefer std.debug.print("face {d} pruned\n", .{@backingInt(range.face)});
        try testing.expect(!range.spikes_pruned);
    }
    try fuzz.expectSolidMesh(sheet_body, KL_HEIGHT, diag);
}

test "Fuzz chains: a lens of two arcs crossing at 7e-3 rad, a grid point 1.3e-5 from its tips, extruded, keeps its tips in the caps and its mesh closed (find kl)" {
    // The find's two arcs alone: the tighter circle's arc from one tip to the other
    // counter-clockwise, the flatter's back. To the largest band (`canonical.largestBand`,
    // 1.4e-7) the grid point 1.3e-5 along the one arc lay 9.3e-8 off the other's chord,
    // read as a fold at every doubling: the tips pruned from both caps, the sides running
    // through them, the mesh open (`tessellate.foldAt`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const c = KL_CENTRES;
    const t = KL_TIPS;
    const ring = [2]overlay_mod.InputEdge{
        .{ .a = t[0], .b = t[1], .arc = .{ .c = c[0], .r = vec.distance2(t[0], c[0]), .ccw = true } },
        .{ .a = t[1], .b = t[0], .arc = .{ .c = c[1], .r = vec.distance2(t[0], c[1]), .ccw = false } },
    };
    var sheet_body = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
    defer sheet_body.deinit();
    try expectSound(&sheet_body, &diag);
    try expectKlMeshed(&sheet_body, &diag);
}

/// Find kl's family's lens (`KL_RADIUS` …): on the circle of radius `KL_RADIUS` about the
/// origin, from the point `KL_CHORD` back clockwise to the tip `near_zones` zones
/// counter-clockwise past the grid point at angle 0, counter-clockwise; back to it on the
/// flatter circle through both, on the same side, crossing it at `angle`. Each point
/// mirrored (`mirror`: 0 none, 1 in x, 2 in y; an arc's sense with it), turned `turn`
/// about the origin and shifted `shift`.
fn klFamilyLens(near_zones: f64, angle: f64, turn: f64, mirror: usize, shift: Vec2, diag: *Diagnostics) !Body {
    const r = KL_RADIUS;
    const tip_at = near_zones * tol.zone / r;
    const sweep_angle = 2 * std.math.asin(KL_CHORD / (2 * r));
    const tip: Vec2 = .{ r * @cos(tip_at), r * @sin(tip_at) };
    const back: Vec2 = .{ r * @cos(tip_at - sweep_angle), r * @sin(tip_at - sweep_angle) };
    // The flatter circle: its chord's angle to the arc's tangent `angle` less
    const r2 = KL_CHORD / (2 * @sin(std.math.asin(KL_CHORD / (2 * r)) - angle));
    const middle = vec.scale2(vec.add2(tip, back), 0.5);
    const outward = vec.scale2(middle, 1 / vec.length2(middle));
    const centre2 = vec.sub2(middle, vec.scale2(outward, @sqrt(r2 * r2 - KL_CHORD * KL_CHORD / 4)));
    const Place = struct {
        turn: f64,
        mirror: usize,
        shift: Vec2,
        fn at(self: @This(), p: Vec2) Vec2 {
            var q = p;
            if (self.mirror == 1) q[0] = -q[0];
            if (self.mirror == 2) q[1] = -q[1];
            const cos = @cos(self.turn);
            const sin = @sin(self.turn);
            return vec.add2(.{ cos * q[0] - sin * q[1], sin * q[0] + cos * q[1] }, self.shift);
        }
    };
    const place: Place = .{ .turn = turn, .mirror = mirror, .shift = shift };
    const ccw = mirror == 0;
    const ring = [2]overlay_mod.InputEdge{
        .{ .a = place.at(back), .b = place.at(tip), .arc = .{ .c = place.at(.{ 0, 0 }), .r = r, .ccw = ccw } },
        .{ .a = place.at(tip), .b = place.at(back), .arc = .{ .c = place.at(centre2), .r = r2, .ccw = !ccw } },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
}

test "Fuzz chains: a lens of two arcs crossing at a few thousandths of a radian, its tip at or a few zones past a grid point, extruded, keeps its tips in the caps and its mesh closed, turned, mirrored, far and reordered (find kl's family)" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KL_NEAR_ZONES) |near| for (KL_ANGLES) |angle| for (KL_TURNS) |turn| for (0..3) |mirror| for (KL_SHIFTS) |shift| {
        errdefer std.debug.print("tip {d} zones past the grid point, crossing at {d}, turned {d}, mirror {d}, shifted {any}\n", .{ near, angle, turn, mirror, shift });
        var sheet_body = try klFamilyLens(near, angle, turn, mirror, shift, &diag);
        defer sheet_body.deinit();
        try expectSound(&sheet_body, &diag);
        try expectKlMeshed(&sheet_body, &diag);
        if (turn != 0 or mirror != 0 or shift[0] != 0) continue;
        for (KL_REORDER_SEEDS) |seed| {
            errdefer std.debug.print("reordered by seed {d}\n", .{seed});
            var reordered = try test_reorder.sheet(talloc.allocator(), &sheet_body, seed);
            defer reordered.deinit();
            try expectKlMeshed(&reordered, &diag);
        }
    };
}

/// Find km's chain grown `grow` first and `join` at the end, moved by `turn` about z and
/// `shift`: each sheet sound and the closed sheet the grown one's area. The last sheet,
/// which the caller frees.
fn kmChain(grow: f64, join: offset.Join, turn: f64, shift: Vec2, diag: *Diagnostics) !Body {
    var ring = try ringsSheet(&.{&KM_RING}, diag);
    defer ring.deinit();
    const move = Affine.translate(.{ shift[0], shift[1], 0 }).compose(&Affine.rotate(vec.Z3, turn));
    var moved = try transform.transform(talloc.allocator(), &ring, &move, .{}, diag);
    defer moved.deinit();
    var grown = try offset.offset(talloc.allocator(), &moved, grow, .round, KM_GROW_LIMIT, .{}, diag);
    defer grown.deinit();
    try expectSound(&grown, diag);
    var opened = try offset.offset(talloc.allocator(), &grown, KM_CLOSE, .round, KM_CLOSE_LIMIT, .{}, diag);
    defer opened.deinit();
    try expectSound(&opened, diag);
    var closed = try offset.offset(talloc.allocator(), &opened, -KM_CLOSE, .round, KM_CLOSE_LIMIT, .{}, diag);
    defer closed.deinit();
    try expectSound(&closed, diag);
    try testing.expectApproxEqAbs(try areaOf(&grown), try areaOf(&closed), KM_GROWN_CLOSE);
    var last = try offset.offset(talloc.allocator(), &closed, KM_LAST, join, KM_LAST_LIMIT, .{}, diag);
    errdefer last.deinit();
    try expectSound(&last, diag);
    return last;
}

test "Fuzz chains: a round join's small circle tangent to a grown arc, its seam the zone from the touch, closed and bevelled 1 out, is one area in place and moved whole (find km)" {
    // Shrinking the closed sheet swept the small circle's two arcs, split at its seam, as
    // two, and the ray between their sweeps ended on the small circle 6e-6 from where it
    // touched the arc's circle: the weld put the corner halfway, a kink of 0.16 rad that
    // the seam, which a turn moves round, had decided; the bevel 1 out took 2.1e-4 of area
    // apart in the two frames. A run of arcs across smooth vertices is one piece of the
    // offset (`offset.loopPieces`), and the closed sheet is the grown one again
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var in_place = try kmChain(KM_GROW, .bevel, 0, .{ 0, 0 }, &diag);
    defer in_place.deinit();
    try testing.expectApproxEqAbs(KM_AREA, try areaOf(&in_place), KM_GROWN_CLOSE);
    var moved = try kmChain(KM_GROW, .bevel, KM_TURN, KM_SHIFT, &diag);
    defer moved.deinit();
    try testing.expectApproxEqAbs(KM_AREA, try areaOf(&moved), KM_FIND_CLOSE);
}

test "Fuzz chains: find km's chain grown 2 and 3 zones first, with each join at the end, and 1.5 zones with round joins, is one area turned and far, its closed sheet the grown one (find km's family)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KM_GROWS ++ [_]f64{KM_SMALL_GROW}) |grow| for (std.enums.values(offset.Join)) |join| {
        if (grow == KM_SMALL_GROW and join != .round) continue;
        var in_place = try kmChain(grow, join, 0, .{ 0, 0 }, &diag);
        defer in_place.deinit();
        const area = try areaOf(&in_place);
        for (KM_TURNS) |turn| for (KM_SHIFTS) |shift| {
            errdefer std.debug.print("grown {d} first, {t} at the end, turned {d}, shifted {any}: {f}\n", .{ grow, join, turn, shift, diag });
            // Grown 3 zones, turned 0.014 and 2e6 or 4e6 out, two curves are the zone apart
            // to rounding: refused `at_tolerance` (D27), as before find km's fix
            var moved = kmChain(grow, join, turn, shift, &diag) catch |err| {
                try testing.expectEqual(error.Degenerate, err);
                continue;
            };
            defer moved.deinit();
            try testing.expectApproxEqAbs(area, try areaOf(&moved), KM_AREA_CLOSE);
        };
    };
}

/// The sheets of find km's fix's review (`KM_PINCH_AREAS`' order).
const KmPinch = enum { touching_discs, touching_hole, tangent_square, touching_holes, disc_in_hole };

/// `pinch`'s sheet moved by `move`: its first part, then each next part by its boolean.
fn kmPinchSheet(pinch: KmPinch, move: *const Affine, diag: *Diagnostics) !Body {
    const Step = struct { part: []const IgPoint, op: sketch_boolean.Op };
    const first: []const IgPoint, const rest: []const Step = switch (pinch) {
        .touching_discs => .{ &KM_DISC, &.{.{ .part = &KM_DISC_RIGHT, .op = .@"union" }} },
        .touching_hole => .{ &KM_DISC_LARGE, &.{.{ .part = &KM_DISC_LEFT, .op = .difference }} },
        .tangent_square => .{ &KM_DISC, &.{.{ .part = &KM_SQUARE, .op = .@"union" }} },
        .touching_holes => .{ &KM_FRAME, &.{ .{ .part = &KM_DISC_LEFT, .op = .difference }, .{ .part = &KM_HOLE_RIGHT, .op = .difference } } },
        .disc_in_hole => .{ &KM_FRAME, &.{ .{ .part = &KM_DISC, .op = .difference }, .{ .part = &KM_DISC_SMALL, .op = .@"union" } } },
    };
    var placed = try ringsSheet(&.{first}, diag);
    defer placed.deinit();
    var sheet_body = try transform.transform(talloc.allocator(), &placed, move, .{}, diag);
    errdefer sheet_body.deinit();
    for (rest) |step| {
        var part = try ringsSheet(&.{step.part}, diag);
        defer part.deinit();
        var moved = try transform.transform(talloc.allocator(), &part, move, .{}, diag);
        defer moved.deinit();
        const next = try sketch_boolean.boolean(talloc.allocator(), &.{ &sheet_body, &moved }, step.op, .{}, diag);
        sheet_body.deinit();
        sheet_body = next;
    }
    return sheet_body;
}

test "Fuzz chains: a whole circle through one real vertex (touching discs, a hole touching its outer loop, a disc tangent to a square, two holes touching, a disc touching its hole) is swept whole by an offset, grown and shrunk, each join, turned and far (the review of find km's fix)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (std.enums.values(KmPinch)) |pinch| for (KM_PINCH_DELTAS, 0..) |delta, sign| for (std.enums.values(offset.Join)) |join| {
        var in_place_area: f64 = undefined;
        for (KM_TURNS) |turn| for (KM_SHIFTS) |shift| {
            errdefer std.debug.print("{t} offset {d} {t}, turned {d}, shifted {any}: {f}\n", .{ pinch, delta, join, turn, shift, diag });
            const move = Affine.translate(.{ shift[0], shift[1], 0 }).compose(&Affine.rotate(vec.Z3, turn));
            var sheet_body = try kmPinchSheet(pinch, &move, &diag);
            defer sheet_body.deinit();
            var moved = try offset.offset(talloc.allocator(), &sheet_body, delta, join, KM_PINCH_LIMIT, .{}, &diag);
            defer moved.deinit();
            try expectSound(&moved, &diag);
            // The chain fuzzer's bound on a round offset, which an unswept loop fails
            if (join == .round) {
                try fuzz.expectMinkowski(&sheet_body, &moved, delta, &diag);
                try fuzz.expectRoundOffset(&sheet_body, &moved, delta, &diag);
            }
            const area = try areaOf(&moved);
            if (turn == 0 and shift[0] == 0) in_place_area = area;
            if (join == .round) try testing.expectApproxEqAbs(KM_PINCH_AREAS[@backingInt(pinch)][sign], area, KM_PINCH_CLOSE);
            try testing.expectApproxEqAbs(in_place_area, area, KM_PINCH_CLOSE);
        };
    };
}

/// The reviews' inputs for the chain fuzzer's round offset checks: a sheet, `delta`, the
/// right result's area, and a wrong result each check must fail.
const KmOracleCase = enum { hole_filled, disc_dropped, fan_hole_filled, fan_island_dropped, emptied, strip_emptied };
const KM_HOLE_SMALL = [_]IgPoint{ .{ .p = .{ 2.5, 0 }, .bulge = 0 }, .{ .p = .{ 1.5, 0 }, .bulge = 0 } };
const KM_HOLE_FILL = [_]IgPoint{ .{ .p = .{ 2.45, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ 1.55, 0 }, .bulge = 0, .ccw = true } };
const KM_DISC_FAR = [_]IgPoint{ .{ .p = .{ 4, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ 2, 0 }, .bulge = 0, .ccw = true } };
const KM_DISC_CENTRE = [_]IgPoint{ .{ .p = .{ 0.3, 0 }, .bulge = 0, .ccw = true }, .{ .p = .{ -0.3, 0 }, .bulge = 0, .ccw = true } };
const KM_QUARTERS = [4][4]IgPoint{
    .{ .{ .p = .{ 0.5, 0.5 } }, .{ .p = .{ 2.5, 0.5 } }, .{ .p = .{ 2.5, 2.5 } }, .{ .p = .{ 0.5, 2.5 } } },
    .{ .{ .p = .{ -2.5, 0.5 } }, .{ .p = .{ -0.5, 0.5 } }, .{ .p = .{ -0.5, 2.5 } }, .{ .p = .{ -2.5, 2.5 } } },
    .{ .{ .p = .{ -2.5, -2.5 } }, .{ .p = .{ -0.5, -2.5 } }, .{ .p = .{ -0.5, -0.5 } }, .{ .p = .{ -2.5, -0.5 } } },
    .{ .{ .p = .{ 0.5, -2.5 } }, .{ .p = .{ 2.5, -2.5 } }, .{ .p = .{ 2.5, -0.5 } }, .{ .p = .{ 0.5, -0.5 } } },
};
const KM_CROSS = [3][4]IgPoint{
    .{ .{ .p = .{ -3, -0.5 } }, .{ .p = .{ 3, -0.5 } }, .{ .p = .{ 3, 0.5 } }, .{ .p = .{ -3, 0.5 } } },
    .{ .{ .p = .{ -0.5, -3 } }, .{ .p = .{ 0.5, -3 } }, .{ .p = .{ 0.5, 3 } }, .{ .p = .{ -0.5, 3 } } },
    .{ .{ .p = .{ 5, -1.5 } }, .{ .p = .{ 8, -1.5 } }, .{ .p = .{ 8, 1.5 } }, .{ .p = .{ 5, 1.5 } } },
};
const KM_SMALL_SQUARE = [_]IgPoint{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 2, 0 } }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 0, 2 } } };
/// A rectangle shrunk 0.3 to a strip 6e-5 wide (six zones, past the four the checks do
/// not ask for, `ROUND_OFFSET_MARGIN_SLACKS`).
const KM_STRIP = [_]IgPoint{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 0.60006, 0 } }, .{ .p = .{ 0.60006, 2 } }, .{ .p = .{ 0, 2 } } };
const KM_ORACLE_DELTAS = [_]f64{ 0.3, -0.3, 0.6, -0.6, -0.3, -0.3 };
/// The right results' areas (the frame's two holes grown, two discs of radius 0.7, the four
/// squares grown about the hole their corners' arcs bound, the cross's island and the far
/// square shrunk, the square shrunk), to the reviews' five places.
const KM_ORACLE_AREAS = [_]f64{ 28.61769923242049, 3.0787608005179967, 37.76377, 3.28909, 1.96, 8.4e-5 };
const KM_ORACLE_CLOSE: f64 = 1e-5;

/// The union (or the boolean `op`) of `rings`' sheets, each a ring of its own.
fn kmJoined(rings: []const []const IgPoint, op: sketch_boolean.Op, diag: *Diagnostics) !Body {
    var out = try ringsSheet(&.{rings[0]}, diag);
    errdefer out.deinit();
    for (rings[1..]) |ring| {
        var part = try ringsSheet(&.{ring}, diag);
        defer part.deinit();
        const next = try sketch_boolean.boolean(talloc.allocator(), &.{ &out, &part }, op, .{}, diag);
        out.deinit();
        out = next;
    }
    return out;
}

test "Fuzz chains: the chain fuzzer's round offset checks pass the reviews' right results and fail their wrong ones (a hole filled, a disc dropped, a hole of corner arcs filled, an island of corner arcs dropped, a sheet emptied, a strip of six zones emptied)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (std.enums.values(KmOracleCase), KM_ORACLE_DELTAS, KM_ORACLE_AREAS) |case, delta, area| {
        errdefer std.debug.print("{t}: {f}\n", .{ case, diag });
        var sheet_body = switch (case) {
            .hole_filled => try ringsSheet(&.{ &KM_FRAME, &KM_DISC, &KM_HOLE_SMALL }, &diag),
            .disc_dropped => try kmJoined(&.{ &KM_DISC, &KM_DISC_FAR }, .@"union", &diag),
            .fan_hole_filled => try kmJoined(&.{ &KM_QUARTERS[0], &KM_QUARTERS[1], &KM_QUARTERS[2], &KM_QUARTERS[3] }, .@"union", &diag),
            .fan_island_dropped => try kmJoined(&.{ &KM_CROSS[0], &KM_CROSS[1], &KM_CROSS[2] }, .@"union", &diag),
            .emptied => try ringsSheet(&.{&KM_SMALL_SQUARE}, &diag),
            .strip_emptied => try ringsSheet(&.{&KM_STRIP}, &diag),
        };
        defer sheet_body.deinit();
        var right = try offset.offset(talloc.allocator(), &sheet_body, delta, .round, KM_PINCH_LIMIT, .{}, &diag);
        defer right.deinit();
        try testing.expectApproxEqAbs(area, try areaOf(&right), KM_ORACLE_CLOSE);
        try fuzz.expectMinkowski(&sheet_body, &right, delta, &diag);
        try fuzz.expectRoundOffset(&sheet_body, &right, delta, &diag);
        var wrong = switch (case) {
            .hole_filled => fill: {
                var fill = try ringsSheet(&.{&KM_HOLE_FILL}, &diag);
                defer fill.deinit();
                break :fill try sketch_boolean.boolean(talloc.allocator(), &.{ &right, &fill }, .@"union", .{}, &diag);
            },
            .disc_dropped => drop: {
                var one = try ringsSheet(&.{&KM_DISC}, &diag);
                defer one.deinit();
                break :drop try offset.offset(talloc.allocator(), &one, delta, .round, KM_PINCH_LIMIT, .{}, &diag);
            },
            .fan_hole_filled, .fan_island_dropped => centre: {
                var disc = try ringsSheet(&.{&KM_DISC_CENTRE}, &diag);
                defer disc.deinit();
                break :centre try sketch_boolean.boolean(talloc.allocator(), &.{ &right, &disc }, if (case == .fan_hole_filled) .@"union" else .difference, .{}, &diag);
            },
            .emptied, .strip_emptied => Body.empty(talloc.allocator(), sheet_body.tol),
        };
        defer wrong.deinit();
        try testing.expectError(error.TestUnexpectedResult, fuzz.expectRoundOffset(&sheet_body, &wrong, delta, &diag));
    }
}

/// The review of c7cccb57: sheets whose round shrink by `d` leaves a strip `2|d|` wide or
/// within the zone of it, its ridge the medial axis (`KmRidge`): rectangles 1 by 6, 2 by 3
/// and 4 by 1, a stadium of half-width 0.5, a quadrilateral a unit wide at its narrow end;
/// and rectangles and stadiums `2h` plus a few tenths of a zone wide shrunk `h`
/// (`KM_RIDGE_HALVES`, `KM_RIDGE_ZONES`), in each frame of `KM_RIDGE_FRAMES`.
const KM_RIDGE_RINGS = [_][]const IgPoint{
    &.{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 0, 6 } } },
    &.{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 2, 0 } }, .{ .p = .{ 2, 3 } }, .{ .p = .{ 0, 3 } } },
    &.{ .{ .p = .{ 1, 2 } }, .{ .p = .{ 5, 2 } }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 1, 3 } } },
    &.{ .{ .p = .{ 0, -0.5 } }, .{ .p = .{ 3, -0.5 }, .bulge = 0, .ccw = true }, .{ .p = .{ 3, 0.5 } }, .{ .p = .{ 0, 0.5 }, .bulge = 0, .ccw = true } },
    &.{ .{ .p = .{ 2, 1 } }, .{ .p = .{ 2, 6 } }, .{ .p = .{ 3, 6 } }, .{ .p = .{ 3, 3 } } },
};
const KM_RIDGE_DELTAS = [_]f64{ -0.5, -1, -0.5, -0.5, -0.5 };
const KM_RIDGE_HALVES = [_]f64{ 0.3, 0.5, 1 };
const KM_RIDGE_ZONES = [_]f64{ 0, 0.1, 0.5, 0.9 };
const KM_RIDGE_FRAMES = [_]struct { turn: f64, shift: Vec2 }{ .{ .turn = 0, .shift = .{ 0, 0 } }, .{ .turn = 0.014, .shift = .{ 2e6, -3e6 } }, .{ .turn = 0.3, .shift = .{ -4e6, 3e6 } } };

/// `ring`'s sheet moved into `frame`, shrunk round by `delta`: made or refused cleanly,
/// and a made result passes the chain fuzzer's round offset checks.
fn kmRidge(ring: []const IgPoint, delta: f64, frame: @TypeOf(KM_RIDGE_FRAMES[0]), diag: *Diagnostics) !void {
    var placed = try ringsSheet(&.{ring}, diag);
    defer placed.deinit();
    const move = Affine.translate(.{ frame.shift[0], frame.shift[1], 0 }).compose(&Affine.rotate(vec.Z3, frame.turn));
    var sheet_body = try transform.transform(talloc.allocator(), &placed, &move, .{}, diag);
    defer sheet_body.deinit();
    var result = offset.offset(talloc.allocator(), &sheet_body, delta, .round, KM_PINCH_LIMIT, .{}, diag) catch |err| {
        _ = try clean(err);
        return;
    };
    defer result.deinit();
    try expectSound(&result, diag);
    try fuzz.expectMinkowski(&sheet_body, &result, delta, diag);
    try fuzz.expectRoundOffset(&sheet_body, &result, delta, diag);
}

test "Fuzz chains: a round shrink to a strip twice the offset wide, or within the zone of it, passes the chain fuzzer's round offset checks, its ridge not asked for, turned and far (the review of c7cccb57)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KM_RIDGE_FRAMES) |frame| {
        for (KM_RIDGE_RINGS, KM_RIDGE_DELTAS, 0..) |ring, delta, i| {
            errdefer std.debug.print("ring {d}, offset {d}, turned {d}, shifted {any}: {f}\n", .{ i, delta, frame.turn, frame.shift, diag });
            try kmRidge(ring, delta, frame, &diag);
        }
        for (KM_RIDGE_HALVES) |h| for (KM_RIDGE_ZONES) |k| {
            const e = h + k * tol.zone / 2;
            const strip = [_]IgPoint{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 2 * e, 0 } }, .{ .p = .{ 2 * e, 3 } }, .{ .p = .{ 0, 3 } } };
            const stadium = [_]IgPoint{ .{ .p = .{ 0, -e } }, .{ .p = .{ 3, -e }, .bulge = 0, .ccw = true }, .{ .p = .{ 3, e } }, .{ .p = .{ 0, e }, .bulge = 0, .ccw = true } };
            errdefer std.debug.print("half {d}, {d} zones over, turned {d}, shifted {any}: {f}\n", .{ h, k, frame.turn, frame.shift, diag });
            try kmRidge(&strip, -h, frame, &diag);
            try kmRidge(&stadium, -h, frame, &diag);
        };
    }
}

/// Find ko's hull (`generatedBody`'s draw): a tetrahedron whose corner (3, 0, 2) has its
/// three edges within 26 degrees of each other, nudged as drawn.
const KO_HULL = [_]vec.Vec3{ .{ 3, 0, 2 }, .{ 1, 4, 3 }, .{ 3, 1, 3 }, .{ 3, 3, 3 } };
const KO_HULL_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -1.9999999943156583e-5, -2e-5 };
/// Find ko's box, turned a half about y through the grid's middle (onto (0, 0, 0) to
/// (4, 3, 2)), then nudged: its front (y) 4e-5 past the hull's corner and its top 4e-5 over
/// it.
const KO_BOX = [2]vec.Vec3{ .{ 0, 0, 2 }, .{ 4, 3, 4 } };
const KO_BOX_NUDGE: vec.Vec3 = .{ 2e-5, 2e-5, 1.9999999943156583e-5 };

/// A case of find ko's family: the box turned `turn` about y (`KO_BOX` as drawn, or the
/// half turn's place drawn unturned at `turn` 0), shifted `shift` past its nudge, and what
/// the union, the intersection and the difference of the hull with it are (null: made).
const KoCase = struct { turn: f64 = std.math.pi, shift: vec.Vec3 = vec.ZERO3, refused: [oracle.OPS.len]?diagnostics.Code };

/// The find's outcome: the intersection a tetrahedron with an edge too short, refused; the
/// union and the difference would keep the corner, 4.2e-5 past the one vertex the box's front
/// crosses its three edges at, over the minimum feature size (4e-5): a needle lost, made
/// without it until find po (`pipeline.refuseCollapsed`, 2026-12-29).
const KO_SHORT = [oracle.OPS.len]?diagnostics.Code{ .below_feature_size, .edge_too_short, .below_feature_size };
/// The corner lost as in `KO_SHORT`, the intersection made.
const KO_CORNER = [oracle.OPS.len]?diagnostics.Code{ .below_feature_size, null, .below_feature_size };
const KO_MADE = [oracle.OPS.len]?diagnostics.Code{ null, null, null };
const KO_NEAR = [oracle.OPS.len]?diagnostics.Code{ .below_feature_size, .below_feature_size, .below_feature_size };

const KO_CASES = [_]KoCase{
    .{ .refused = KO_SHORT },
    .{ .turn = 0, .refused = KO_SHORT },
    .{ .turn = std.math.pi + 1e-6, .refused = KO_SHORT },
    .{ .turn = std.math.pi - 1e-6, .refused = KO_SHORT },
    .{ .shift = .{ 0, 1e-6, 0 }, .refused = KO_SHORT },
    .{ .shift = .{ 0, -1e-6, 0 }, .refused = KO_SHORT },
    .{ .shift = .{ 0, 0, 1e-6 }, .refused = KO_SHORT },
    .{ .shift = .{ 0, 0, -1e-6 }, .refused = KO_SHORT },
    // The front 3e-5 past the corner: its crossing with the next edge 1.4e-5 from it, the
    // corner 3.2e-5 past that vertex, under the minimum feature size
    .{ .shift = .{ 0, -1e-5, 0 }, .refused = KO_MADE },
    // The front 5e-5 to 8e-5 past it: its crossings within reach of the corner's faces,
    // which do not meet there (`featureSize`)
    .{ .shift = .{ 0, 1e-5, 0 }, .refused = KO_NEAR },
    .{ .shift = .{ 0, 2e-5, 0 }, .refused = KO_NEAR },
    .{ .shift = .{ 0, 4e-5, 0 }, .refused = KO_NEAR },
    // Past them: no crossing near another edge
    .{ .shift = .{ 0, 1e-4, 0 }, .refused = KO_MADE },
    .{ .shift = .{ 0, 1e-3, 0 }, .refused = KO_MADE },
    .{ .shift = .{ 0, 2e-4, 2e-4 }, .refused = KO_MADE },
    // The top higher, no edge of the box crossing the corner's next edge: that edge meets
    // the front once, at the crossing put on it, the corner as far past it as in the find
    .{ .shift = .{ 0, 0, 2e-5 }, .refused = KO_CORNER },
    .{ .shift = .{ 0, 0, 1e-4 }, .refused = KO_CORNER },
};

/// Find ko's operands: the hull as drawn and the box of `case`, both moved by `move`.
fn koOperands(case: KoCase, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KO_HULL, diag);
    defer hull_shape.deinit();
    const turned = case.turn != 0;
    const lo: vec.Vec3 = if (turned) KO_BOX[0] else .{ 0, 0, 0 };
    const hi: vec.Vec3 = if (turned) KO_BOX[1] else .{ 4, 3, 2 };
    var box_shape = try boxFrom(lo, hi, tol, diag);
    defer box_shape.deinit();
    var hull_body = try placedAbout(&hull_shape, vec.Y3, 0, vec.ZERO3, KO_HULL_NUDGE, diag);
    defer hull_body.deinit();
    var box_body = try placedAbout(&box_shape, vec.Y3, case.turn, vec.ZERO3, vec.add(KO_BOX_NUDGE, case.shift), diag);
    defer box_body.deinit();
    var a = try transform.transform(talloc.allocator(), &hull_body, move, .{}, diag);
    errdefer a.deinit();
    return .{ a, try transform.transform(talloc.allocator(), &box_body, move, .{}, diag) };
}

test "Fuzz solids: a box's front crossing a hull's three edges 4e-5 from their corner, where they run within 26 degrees of each other, the intersection a tetrahedron with an edge too short that cannot collapse, is refused, never made invalid, either way round, renumbered, mirrored, turned and far (find ko)" {
    // The hull ∩ the box (the box turned a half about y, as drawn): the box's front
    // crossed the hull's edge (0, 3, 1) from its corner 4.2e-5 along it, 1.9e-5 from the
    // corner's edge (0, 1, 1), and the crossing, tried against every edge
    // (`pave.Filler.crossingOnEdges`), was put on that edge too (and the third: the
    // corner's edges meet the front there, once each), beside where the box's bottom front
    // edge crosses it: 2.7e-5 apart, and 1.9e-5 along its line. The intersection, a
    // tetrahedron 1e-4 across, had the edge between the two on that line, 1.9e-5 long
    // there, which collapsing would leave two of its triangles with two edges each:
    // simplification left it for the checker (`edge_too_short`, NotValid: a result made
    // invalid). Recorded once the passes settle (`simplify.recordSlivers`), the checker's
    // finding on it refused by design after any fault (`pipeline.refuseInvalid`); the union
    // and the difference refused, the corner lost to them (`KO_SHORT`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
        var solids = try koOperands(KO_CASES[0], &move, &diag);
        defer for (&solids) |*body| body.deinit();
        outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
    }
    try expectMovedAlike(&outcomes);
    try expectKoOutcomes(KO_SHORT, &outcomes[0]);
}

/// `outcomes` as `refused` has them: each refused with its code, or made.
fn expectKoOutcomes(refused: [oracle.OPS.len]?diagnostics.Code, outcomes: *const [oracle.OPS.len]BooleanOutcome) !void {
    errdefer std.debug.print("in place: {any}\n", .{outcomes.*});
    for (refused, outcomes) |code, outcome| {
        if (code) |c| try testing.expectEqual(BooleanOutcome{ .refused = c }, outcome) else try testing.expect(outcome == .made);
    }
}

test "Fuzz solids: a box's front and top 1e-6 to 1e-3 past, at and short of where they cross a narrow corner's edges of a hull, the box turned a half, a hair off it or drawn there, decided alike mirrored, turned, far, renumbered and either way round (find ko's family)" {
    // Find ko's family: the box of each of `KO_CASES`, both solids moved by each of the
    // moves, the step either way round and renumbered through the solids oracles (a
    // boolean failing, not refused by design, fails them); mirrored and far as in place,
    // turned made alike or refused; in place, as recorded
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KO_CASES) |case| {
        errdefer std.debug.print("the box turned {d}, shifted {any}\n", .{ case.turn, case.shift });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try koOperands(case, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        try expectKoOutcomes(case.refused, &outcomes[0]);
    }
}

/// Find kp's two folded faces (`KP_TILT`), the shared corner at (`x`, 3.25, `z`), and a
/// corner `between` it and the corner at y = 0.75, z = 1.25 on their shared edge if given,
/// every point moved by `move`: a sheet of the two, and the corners the gap across both
/// runs between (the shared corner and the corner at y = 0.75, z = 3).
fn kpFolded(x: f64, z: f64, between: ?vec.Vec3, move: *const Affine, diag: *Diagnostics) !struct { body: Body, ends: [2]vec.Vec3 } {
    const geometry = @import("geometry/types.zig");
    const sew = @import("construct/sew.zig");
    var b = try primitives.Builder.init(talloc.allocator(), tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const drop = -KP_TILT * 2.5;
    // The corners at y = 0.75 (both planes), the shared one, the first's own, the second's
    // (and the corner between)
    const corners = [_]vec.Vec3{ .{ 0, 0.75, 1.25 }, .{ 0, 0.75, 3 }, .{ x, 3.25, z }, .{ 0, 3.25, 3 }, .{ 0, 0.75, 3.75 }, .{ drop, 3.25, 3.75 }, between orelse .{ 0, 0, 0 } };
    const count = if (between == null) corners.len - 1 else corners.len;
    var moved: [corners.len]vec.Vec3 = undefined;
    var v: [corners.len]types.VertexIndex = undefined;
    for (corners[0..count], moved[0..count], v[0..count]) |p, *q, *vertex| {
        q.* = move.point(p);
        vertex.* = try b.vertex(q.*);
    }
    const loops_of = if (between == null) [2][]const usize{ &.{ 0, 2, 3, 1 }, &.{ 2, 0, 1, 4, 5 } } else [2][]const usize{ &.{ 0, 6, 2, 3, 1 }, &.{ 2, 6, 0, 1, 4, 5 } };
    const normals = [2]vec.Vec3{ .{ -1, 0, 0 }, vec.normalized(.{ -1, -KP_TILT, 0 }).? };
    var edges: [2][6]sew.EdgeSpec = undefined;
    var loops: [2][1]sew.LoopSpec = undefined;
    var faces: [2]sew.FaceSpec = undefined;
    for (loops_of, normals, 0..) |order, n, f| {
        var holds: [6]vec.Vec3 = undefined;
        for (order, 0..) |c, j| {
            edges[f][j] = try b.straight(v[c], v[order[(j + 1) % order.len]]);
            holds[j] = moved[c];
        }
        loops[f] = .{.{ .edges = edges[f][0..order.len] }};
        const frame = geometry.Frame.init(moved[0], move.vector(.{ 0, 1, 0 }), move.vector(n));
        const facing = try b.facingPlane(frame, holds[0..order.len]);
        const kept = b.body.geometry.planes.items[facing.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (holds[0..order.len]) |p| {
            const l = kept.toLocal(p);
            uv.grow(.{ l[0], l[1] });
        }
        faces[f] = .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &loops[f], .uv_box = uv };
    }
    _ = try sew.sew(&b.body, &faces, .sheet);
    return .{ .body = b.body, .ends = .{ moved[2], moved[1] } };
}

test "Fuzz solids: two faces 2e-5 apart at 1.2e-5 rad, folded on their shared edges and lying on each other, meet across both from a corner at, under and over another's height along their line alike in every frame and either way round (find kp's family)" {
    // The overlap rules' pieces of two faces (`planar_faces.meet`): their planes parallel
    // within the angular tolerance, their marks one place, every pair asked. The shared
    // corner under, at or over the other corner's height is paired with the corner at
    // y = 0.75, z = 3, a gap inside both faces, alike in every frame. Paired with their
    // neighbours along the noise of the planes' line, the shared corner under the other's
    // height past the tie (`canonical.tieToRounding`) had the corner between them as its
    // only neighbour upward and the gap was missed in every frame (M5's every-pair item
    // from find kp); at the height exactly, it was joined across or not by its x
    // (`pointBefore`), which a mirror in x turns over (find kp: a union refused in place
    // and made mirrored)
    const planar_faces = @import("intersect/planar_faces.zig");
    const Smooth = @import("topology/smooth.zig").Smooth;
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KP_CORNER_X) |x| for (KP_CORNER_Z) |z| {
        var first: ?bool = null;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("the shared corner at x {d}, z {d}; move {d} ({s})\n", .{ x, z, m, test_moves.MOVES[m].name });
            var folded = try kpFolded(x, z, null, &move, &diag);
            defer folded.body.deinit();
            var smooth = try Smooth.init(talloc.allocator(), &folded.body);
            defer smooth.deinit(talloc.allocator());
            var pieces: std.ArrayList(planar_faces.Piece) = .empty;
            defer pieces.deinit(talloc.allocator());
            for ([2][2]u32{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
                pieces.clearRetainingCapacity();
                var band: planar_faces.Band = .{};
                const f = types.FaceIndex.of(order[0]);
                const g = types.FaceIndex.of(order[1]);
                try testing.expect(try planar_faces.meet(talloc.allocator(), &folded.body, &smooth, f, &folded.body, &smooth, g, .{ null, null }, tol, &band, &pieces, &diag) == .crossing);
                const across = for (pieces.items) |piece| {
                    const near = KP_SAME_POINT * @max(1, vec.length(piece.a));
                    const forward = vec.distance(piece.a, folded.ends[0]) <= near and vec.distance(piece.b, folded.ends[1]) <= near;
                    const back = vec.distance(piece.a, folded.ends[1]) <= near and vec.distance(piece.b, folded.ends[0]) <= near;
                    if (forward or back) break true;
                } else false;
                errdefer std.debug.print("faces {any}: pieces {any}\n", .{ order, pieces.items });
                if (first) |expected| try testing.expectEqual(expected, across) else first = across;
            }
        }
        // Across both wherever the shared corner lies along the line, 1e-3 under the other
        // corner's height included (missed there while marks were paired by neighbours)
        try testing.expect(first.?);
    };
}

/// The overlap rules' pieces of `kpFolded(x, z, between, move)`'s two faces, taken in
/// `order`, into `pieces`, and the corners the gap across both runs between.
fn kpPieces(x: f64, z: f64, between: ?vec.Vec3, move: *const Affine, order: [2]u32, pieces: *std.ArrayList(@import("intersect/planar_faces.zig").Piece), diag: *Diagnostics) ![2]vec.Vec3 {
    const planar_faces = @import("intersect/planar_faces.zig");
    const Smooth = @import("topology/smooth.zig").Smooth;
    var folded = try kpFolded(x, z, between, move, diag);
    defer folded.body.deinit();
    var smooth = try Smooth.init(talloc.allocator(), &folded.body);
    defer smooth.deinit(talloc.allocator());
    pieces.clearRetainingCapacity();
    var band: planar_faces.Band = .{};
    try testing.expect(try planar_faces.meet(talloc.allocator(), &folded.body, &smooth, types.FaceIndex.of(order[0]), &folded.body, &smooth, types.FaceIndex.of(order[1]), .{ null, null }, tol, &band, pieces, diag) == .crossing);
    return folded.ends;
}

/// Whether `pieces` has a piece from `p` to `q`, either way round, its ends within
/// `KP_SAME_POINT` of theirs (relative far out).
fn kpHasPiece(pieces: []const @import("intersect/planar_faces.zig").Piece, p: vec.Vec3, q: vec.Vec3) bool {
    for (pieces) |piece| {
        const near = KP_SAME_POINT * @max(1, vec.length(piece.a));
        const forward = vec.distance(piece.a, p) <= near and vec.distance(piece.b, q) <= near;
        const back = vec.distance(piece.a, q) <= near and vec.distance(piece.b, p) <= near;
        if (forward or back) return true;
    }
    return false;
}

/// Expects `pieces` to be `in_place`'s pieces moved by `move`, as unordered pairs of ends.
fn expectKpPiecesMoved(in_place: []const @import("intersect/planar_faces.zig").Piece, move: *const Affine, pieces: []const @import("intersect/planar_faces.zig").Piece) !void {
    errdefer std.debug.print("in place {any}\nmoved {any}\n", .{ in_place, pieces });
    try testing.expectEqual(in_place.len, pieces.len);
    for (in_place) |piece| try testing.expect(kpHasPiece(pieces, move.point(piece.a), move.point(piece.b)));
}

/// Frame `i` of the review of B1's: `MOVES`, then the audit's general turns about
/// (1, 0.3·(k mod 5), 0.17) by 0.05 + 0.1037·k rad, every other one shifted far out too.
fn kpTieFrame(i: usize) Affine {
    if (i < MOVES.len) return MOVES[i];
    const k = i - MOVES.len;
    const axis = vec.normalized(.{ 1, 0.3 * @as(f64, @floatFromInt(k % 5)), 0.17 }).?;
    const turn = Affine.rotate(axis, 0.05 + @as(f64, @floatFromInt(k)) * 0.1037);
    return if (k % 2 == 1) Affine.translate(.{ 3e5, -3e5, 3e5 }).compose(&turn) else turn;
}

test "Fuzz solids: find kp's folded faces with the shared corner at the other's height to rounding meet across both alike under general turns and far shifts (the audit of find kp's fix, B1)" {
    // Marks of planes parallel within the angular tolerance were one place only at one
    // position along the line exactly, and the noise of the dot along it under a general
    // turn and a shift 3e5 out made or broke the tie: of 180 frames at the tie, 107 met
    // across both and 73 did not, at ±1e-11 still split (the audit's probe on 43238833),
    // so the same model moved whole was refused one way and made the other (find kp's
    // asymmetry). Every pair of such marks asked, no tie is read at all: the same pieces in
    // every frame, mirrored included, and either way round
    const planar_faces = @import("intersect/planar_faces.zig");
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var in_place: std.ArrayList(planar_faces.Piece) = .empty;
    defer in_place.deinit(talloc.allocator());
    var pieces: std.ArrayList(planar_faces.Piece) = .empty;
    defer pieces.deinit(talloc.allocator());
    for (KP_CORNER_X) |x| for (KP_TIE_DZ) |dz| {
        errdefer std.debug.print("the shared corner at x {d}, z 1.25 + {e}\n", .{ x, dz });
        const ends = try kpPieces(x, 1.25 + dz, null, &Affine.identity, .{ 0, 1 }, &in_place, &diag);
        // At the tie, as at it exactly (find kp's family): across both
        try testing.expect(kpHasPiece(in_place.items, ends[0], ends[1]));
        for (0..MOVES.len + KP_TIE_TURNS) |i| {
            const move = kpTieFrame(i);
            for ([2][2]u32{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
                errdefer std.debug.print("frame {d}, faces {any}\n", .{ i, order });
                _ = try kpPieces(x, 1.25 + dz, null, &move, order, &pieces, &diag);
                try expectKpPiecesMoved(in_place.items, &move, pieces.items);
            }
        }
    };
}

test "Fuzz solids: find kp's folded faces with a run of corners closer along their line than the band and longer than it meet alike with the line turned over (the review of B1)" {
    // Marks grouped from a place's first to rounding: the corner at y = 0.75, z = 1.25 and
    // the corner between 1e-7 above it one place, the shared corner 2e-7 above it the
    // next, the corner between asked with the corner at z = 3 only from z = 3 down; the
    // line's direction its largest component positive, a mirror in z or a turn reverses it
    // along the model, and the gap across both was there one way and not the other. Every
    // pair asked, the same either way along the line
    const planar_faces = @import("intersect/planar_faces.zig");
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var in_place: std.ArrayList(planar_faces.Piece) = .empty;
    defer in_place.deinit(talloc.allocator());
    var pieces: std.ArrayList(planar_faces.Piece) = .empty;
    defer pieces.deinit(talloc.allocator());
    const z = 1.25 + 2 * KP_CHAIN_STEP;
    const ends = try kpPieces(-1.5e-5, z, KP_CHAIN_BETWEEN, &Affine.identity, .{ 0, 1 }, &in_place, &diag);
    // The run one place: the corner between and the shared one each across both to z = 3
    try testing.expect(kpHasPiece(in_place.items, ends[0], ends[1]));
    try testing.expect(kpHasPiece(in_place.items, KP_CHAIN_BETWEEN, ends[1]));
    for (0..MOVES.len + KP_TIE_TURNS) |i| {
        const move = kpTieFrame(i);
        for ([2][2]u32{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
            errdefer std.debug.print("frame {d}, faces {any}\n", .{ i, order });
            _ = try kpPieces(-1.5e-5, z, KP_CHAIN_BETWEEN, &move, order, &pieces, &diag);
            try expectKpPiecesMoved(in_place.items, &move, pieces.items);
        }
    }
}

/// Find kt's chain (the locus_solids session on 5b18f1fc, run 167733), as the solids fuzzer
/// drew it: two boxes, nudged, and the hull of `KT_HULL` scaled (2, 1, 2), nudged, joined;
/// then the box `KT_BOX` turned 1e-9 rad about x, moved 1 down and nudged.
const KT_FIRST = [2]vec.Vec3{ .{ 0, 2, 3 }, .{ 4, 3, 4 } };
const KT_FIRST_NUDGE: vec.Vec3 = .{ -1e-5, -5e-6, -1e-5 };
const KT_SECOND = [2]vec.Vec3{ .{ 2, 3, 2 }, .{ 3, 4, 3 } };
const KT_SECOND_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, 0, -1.9999999943156583e-5 };
const KT_HULL = [_]vec.Vec3{ .{ 3, 2, 4 }, .{ 1, 4, 0 }, .{ 2, 1, 2 }, .{ 1, 4, 3 }, .{ 3, 2, 2 }, .{ 1, 4, 1 }, .{ 0, 1, 1 }, .{ 0, 2, 2 } };
const KT_HULL_SCALE: vec.Vec3 = .{ 2, 1, 2 };
const KT_HULL_NUDGE: vec.Vec3 = .{ 5e-6, 2e-3, -2.000000011368684e-5 };
const KT_BOX = [2]vec.Vec3{ .{ 0, 2, 0 }, .{ 4, 4, 4 } };
const KT_BOX_TURN = 1e-9;
const KT_BOX_MOVE: vec.Vec3 = .{ 0, 0, -1 };
const KT_BOX_NUDGE: vec.Vec3 = .{ 1.9999999943156583e-5, -2.000000005684342e-5, 0 };
/// The seeds find kt's last step is renumbered by: its operands stored in other orders.
const KT_RENUMBER_SEEDS = [_]u64{ 1, 2, 3, 4, 5, 6, 7, 8 };
/// What find kt's last union, intersection and difference are, in place and turned, and
/// far out.
const KT_NEAR = [oracle.OPS.len]?diagnostics.Code{ .below_feature_size, .below_feature_size, .below_feature_size };
const KT_SHORT = [oracle.OPS.len]?diagnostics.Code{ .edge_too_short, .edge_too_short, .edge_too_short };
const KT_FAR = [oracle.OPS.len]?diagnostics.Code{ .at_tolerance, .at_tolerance, .at_tolerance };
/// A case of find kt's family: the last box shifted `shift` past its nudge, and what the
/// step is in place and turned (`refused`) and far out (`far`).
const KtCase = struct { shift: vec.Vec3, refused: [oracle.OPS.len]?diagnostics.Code, far: [oracle.OPS.len]?diagnostics.Code };
/// The last box's faces moved a few tenths of the tolerance about the find's: its side
/// in y, where the vertex the two chains share lies, toward and away from the first box's
/// side 5e-6 beside it; its top and its end in x a hair. In every case but the side 3e-6
/// in, a crossing of the last box's top edge with the hull's wall standing on the union's
/// bottom face's edge lies 2.0002e-5 straight over that edge, beyond its reach, 1.0002e-5
/// under the face's plane, its foot on the edge's chord to rounding: read inside the face
/// at the tie and refused (`pave.Filler.clearOnFace`, find ku; Leo, 2026-12-19). By the
/// loops alone, inside in some frames and outside in others: the side 1e-6 out and the end
/// 1e-6 back were refused in place and made turned a half about z.
const KT_CASES = [_]KtCase{
    .{ .shift = .{ 0, 0, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, -5e-6, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, -3e-6, 0 }, .refused = KT_SHORT, .far = KT_SHORT },
    .{ .shift = .{ 0, -1e-6, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, 1e-6, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, 3e-6, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, 5e-6, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, 0, 1e-6 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 0, 0, -1e-6 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ 1e-6, 0, 0 }, .refused = KT_NEAR, .far = KT_FAR },
    .{ .shift = .{ -1e-6, 0, 0 }, .refused = KT_NEAR, .far = KT_FAR },
};

/// Each move's `outcomes` as `case` pins them: far out `case.far`, else `case.refused`.
fn expectKtPinned(case: KtCase, outcomes: *const [MOVES.len][oracle.OPS.len]BooleanOutcome) !void {
    for (outcomes, test_moves.MOVES) |*outcome, move| {
        errdefer std.debug.print("move {s}\n", .{move.name});
        try expectKoOutcomes(if (move.base == 0) case.refused else case.far, outcome);
    }
}

/// Find kt's chain, every solid moved by `move` first, the last box shifted `shift` past its
/// nudge: the boxes ∪ the hull, made and sound, and the last box. The caller frees both.
fn ktOperands(shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    var first_shape = try boxFrom(KT_FIRST[0], KT_FIRST[1], tol, diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(KT_SECOND[0], KT_SECOND[1], tol, diag);
    defer second_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KT_HULL, diag);
    defer hull_shape.deinit();
    var box_shape = try boxFrom(KT_BOX[0], KT_BOX[1], tol, diag);
    defer box_shape.deinit();
    var placed: [4]Body = undefined;
    var count: usize = 0;
    defer for (placed[0..count]) |*body| body.deinit();
    placed[0] = try placedAbout(&first_shape, vec.X3, 0, vec.ZERO3, KT_FIRST_NUDGE, diag);
    count += 1;
    placed[1] = try placedAbout(&second_shape, vec.X3, 0, vec.ZERO3, KT_SECOND_NUDGE, diag);
    count += 1;
    placed[2] = try placedScaled(&hull_shape, vec.X3, 0, KT_HULL_SCALE, vec.ZERO3, KT_HULL_NUDGE, diag);
    count += 1;
    placed[3] = try placedAbout(&box_shape, vec.X3, KT_BOX_TURN, KT_BOX_MOVE, vec.add(KT_BOX_NUDGE, shift), diag);
    count += 1;
    var moved: [4]Body = undefined;
    var moved_count: usize = 0;
    defer for (moved[0..moved_count]) |*body| body.deinit();
    for (&placed, &moved) |*body, *out| {
        out.* = try transform.transform(talloc.allocator(), body, move, .{}, diag);
        moved_count += 1;
    }
    var boxes = try solid_boolean.tests.sound(&moved[0], &moved[1], .@"union");
    defer boxes.deinit();
    var joined = try solid_boolean.tests.sound(&boxes, &moved[2], .@"union");
    errdefer joined.deinit();
    return .{ joined, try moved[3].clone(talloc.allocator()) };
}

/// The step of `a` and `b`: its outcomes either way round and renumbered
/// (`expectStepRenumbered`), and each result made again from the operands renumbered by
/// each of `KT_RENUMBER_SEEDS` alike to its rounding (`oracle.expectRenumbered`: the same
/// counts, vertices, area and volume).
fn expectKtStep(a: *const Body, b: *const Body, diag: *Diagnostics) ![oracle.OPS.len]BooleanOutcome {
    const outcomes = try expectStepRenumbered(a, b, diag);
    var results: [oracle.OPS.len]Body = undefined;
    var made: usize = 0;
    defer for (results[0..made]) |*r| r.deinit();
    var refused: ?diagnostics.Code = null;
    for (oracle.OPS) |op| {
        var op_diag = Diagnostics.init(talloc.allocator());
        defer op_diag.deinit();
        results[made] = solid_boolean.pipeline.boolean(talloc.allocator(), a, b, op, .{}, &op_diag, null) catch |err| {
            try oracle.clean(err);
            refused = op_diag.first().?.code;
            break;
        };
        made += 1;
    }
    for (KT_RENUMBER_SEEDS) |seed| try oracle.expectRenumbered(a, b, results[0..made], refused, seed);
    return outcomes;
}

test "Fuzz solids: two chains of edges ending at one vertex, one's join raising that vertex's gap, refused alike renumbered and in every frame (find kt, find ku)" {
    // (box ∪ box) ∪ hull, then ∪ box turned 1e-9 rad: in the last union two chains of
    // collinear edges ended at one vertex. Joining one covered its edge again and raised
    // that vertex's gap to 4e-6; the other, a hull's piece 4.4e-3 long and a section 3.72
    // long, decided after it, read the vertex's reach 2.4e-5 and the short piece's line,
    // 2.01e-5 off it, held: two records, a tie, the line through the run's ends. Decided
    // before it (renumbered), the reach was 2e-5, the short line apart, and the run took the
    // section's line, 1.2e-8 from the other; the area moved 1.5e-8. Every chain of a pass is
    // decided before any is joined (`simplify.joinEdges`). The step is refused now, before
    // the joins: a crossing of the last box's top edge with the hull's wall standing on the
    // union's bottom face's edge lies straight over that edge, beyond its reach, within
    // reach of the face's plane, its foot on the edge's chord to rounding, and reads inside
    // the face at that tie, refused `below_feature_size` (`pave.Filler.clearOnFace`, find
    // ku; Leo, 2026-12-19): the same either way, renumbered, in place and in every frame.
    // Refused before simplification, the step no longer reaches the join order: it is
    // pinned by simplify_test.zig's two chains ending at one vertex, decided before either
    // is joined, the same whichever is numbered first
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
        var solids = try ktOperands(vec.ZERO3, &move, &diag);
        defer for (&solids) |*body| body.deinit();
        outcomes[m] = try expectKtStep(&solids[0], &solids[1], &diag);
    }
    try expectMovedAlike(&outcomes);
    try expectKtPinned(KT_CASES[0], &outcomes);
}

test "Fuzz solids: find kt's last box a few tenths of the tolerance toward, away from and along the first box's side and the hull's edge, its step renumbered alike in every frame (find kt's family)" {
    // Find kt's family: the last box of each of `KT_CASES`, every solid moved by each of
    // the moves first, the step either way round and renumbered (`expectKtStep`); mirrored
    // and far as in place, turned made alike or refused; each move as recorded
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KT_CASES) |case| {
        errdefer std.debug.print("the last box shifted {any}\n", .{case.shift});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try ktOperands(case.shift, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectKtStep(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        try expectKtPinned(case, &outcomes);
    }
}

/// Find kv's chain made (`KV_FIRST` …): the four solids joined in the fuzzer's order.
fn kvChain(diag: *Diagnostics) !Body {
    var first_shape = try euWall(KV_WALL_AT, KV_FIRST[0], KV_FIRST[1], KV_WALL_XSECTS, diag);
    defer first_shape.deinit();
    var hull_shape = try solid_hull.hull(talloc.allocator(), tol, &KV_HULL, diag);
    defer hull_shape.deinit();
    var second_shape = try euWall(KV_WALL_AT, KV_SECOND[0], KV_SECOND[1], KV_WALL_XSECTS, diag);
    defer second_shape.deinit();
    var box_shape = try boxFrom(KV_BOX[0], KV_BOX[1], tol, diag);
    defer box_shape.deinit();
    var first = try placedAbout(&first_shape, vec.X3, 0, KV_FIRST_MOVE, KV_FIRST_NUDGE, diag);
    defer first.deinit();
    var kv_hull = try placedAbout(&hull_shape, vec.X3, KV_HULL_TURN, KV_HULL_MOVE, KV_HULL_NUDGE, diag);
    defer kv_hull.deinit();
    var second = try placedAbout(&second_shape, vec.normalized(KV_SECOND_AXIS).?, KV_SECOND_TURN, KV_SECOND_MOVE, KV_SECOND_NUDGE, diag);
    defer second.deinit();
    var box = try placedAbout(&box_shape, vec.X3, KV_BOX_TURN, vec.ZERO3, KV_BOX_NUDGE, diag);
    defer box.deinit();
    var with_hull = try solid_boolean.tests.sound(&first, &kv_hull, .@"union");
    defer with_hull.deinit();
    var walls = try solid_boolean.tests.sound(&with_hull, &second, .@"union");
    defer walls.deinit();
    return solid_boolean.tests.sound(&walls, &box, .@"union");
}

test "Fuzz solids: a section's hole narrower than the zone whose sides' lines cross inside it runs neither way, its short side refused as such (find kv's family)" {
    talloc.begin();
    defer talloc.end();
    // The locus_solids session's find kv on 5b18f1fc (run 291431): wall ∪ hull ∪ wall
    // turned 0.3 ∪ box turned 1e-9, sliced at the fuzzer's height. The plane crosses a
    // tunnel between the box's end and the walls in a triangle 1.18e-5, 4.6e-5 and 4.8e-5
    // on its sides, a hole of the section, each side on its face's trace (D28) within the
    // tolerance of its corners. By its curves the hole measured +4.4e-11 (by its corners
    // -2.7e-10, the sliver limit 5.3e-10): read as wound backwards (`loop_winding`, a
    // fault) beside its short side (`edge_too_short`), `NotValid`. A loop within the
    // sliver limit of no area runs neither way, a hole as an outer loop
    // (`check.windings`): the short side refused as such (`Degenerate`). At heights
    // stepping about the find's, the result moved by each of the families' moves: each
    // section made and holding what the solid holds, or refused `below_feature_size`
    // (`KV_CASES`, pinned: the same in every frame)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var result = try kvChain(&diag);
    defer result.deinit();
    for (MOVES, 0..) |move, m| {
        var moved = try transform.transform(talloc.allocator(), &result, &move, .{}, &diag);
        defer moved.deinit();
        var index = try solid_query.FaceIndex.build(talloc.allocator(), &moved, &diag);
        defer index.deinit(talloc.allocator());
        for (KV_CASES) |case| {
            const z = move.point(.{ 0, 0, KV_HEIGHT + case.step })[2];
            errdefer std.debug.print("the families' move {d}, {e} off kv's height\n", .{ m, case.step });
            var step_diag = Diagnostics.init(talloc.allocator());
            defer step_diag.deinit();
            if (case.refused) |code| {
                try testing.expectError(error.Degenerate, section.slice(talloc.allocator(), &moved, z, .{}, &step_diag));
                try testing.expectEqual(code, step_diag.first().?.code);
                continue;
            }
            var cut = try section.slice(talloc.allocator(), &moved, z, .{}, &step_diag);
            defer cut.deinit();
            try oracle.expectSliceHolds(&moved, &index, &cut, z, &diag);
        }
    }
}

/// Find kw's four solids (`KW_FIRST` …), each placed as the fuzzer placed it, then moved by
/// `move`, the last wall nudged `nudge_x` in x. The caller frees them.
fn kwSolids(nudge_x: f64, move: *const Affine, diag: *Diagnostics) ![4]Body {
    var shapes: [4]Body = undefined;
    var count: usize = 0;
    defer for (shapes[0..count]) |*body| body.deinit();
    shapes[0] = try euWall(KW_FIRST_AT, KW_FIRST[0], KW_FIRST[1], KW_FIRST_XSECTS, diag);
    count += 1;
    shapes[1] = try euWall(KW_SECOND_AT, KW_SECOND[0], KW_SECOND[1], KW_SECOND_XSECTS, diag);
    count += 1;
    shapes[2] = try solid_hull.hull(talloc.allocator(), tol, &KW_HULL, diag);
    count += 1;
    shapes[3] = try euWall(KW_THIRD_AT, KW_THIRD[0], KW_THIRD[1], KW_THIRD_XSECTS, diag);
    count += 1;
    const axes = [4]vec.Vec3{ vec.X3, vec.X3, vec.X3, vec.Y3 };
    const turns = [4]f64{ 0, 0, 0, KW_THIRD_TURN };
    const moves = [4]vec.Vec3{ KW_FIRST_MOVE, KW_SECOND_MOVE, vec.ZERO3, KW_THIRD_MOVE };
    const nudges = [4]vec.Vec3{ vec.ZERO3, KW_SECOND_NUDGE, KW_HULL_NUDGE, .{ nudge_x, 0, 0 } };
    var out: [4]Body = undefined;
    var made: usize = 0;
    errdefer for (out[0..made]) |*body| body.deinit();
    for (&shapes, &out, 0..) |*shape, *body, k| {
        var placed = try placedAbout(shape, axes[k], turns[k], moves[k], nudges[k], diag);
        defer placed.deinit();
        body.* = try transform.transform(talloc.allocator(), &placed, move, .{}, diag);
        made += 1;
    }
    return out;
}

/// Find kw's chain up to its last step from `solids` (`kwSolids`): the first wall − the
/// second − the hull, made and sound. The caller frees it.
fn kwCut(solids: *const [4]Body) !Body {
    var walls = try solid_boolean.tests.sound(&solids[0], &solids[1], .difference);
    defer walls.deinit();
    return solid_boolean.tests.sound(&walls, &solids[2], .difference);
}

/// Find kw's last step, the cut of `solids` with the last wall, made again from the whole
/// chain renumbered (each solid by the seed after the one before, as
/// `oracle.expectRenumberedChain` renumbers a chain) by each seed up to
/// `KW_RENUMBERINGS`: each operation alike to its rounding or refused alike
/// (`oracle.expectRenumbered`). A section's line is a record the earlier steps made, so
/// renumbering the last step's operands alone never reorders the vertices it was drawn
/// through.
fn expectKwRenumbered(solids: *const [4]Body) !void {
    var cut = try kwCut(solids);
    defer cut.deinit();
    var results: [oracle.OPS.len]Body = undefined;
    var made: usize = 0;
    defer for (results[0..made]) |*r| r.deinit();
    var refused: ?diagnostics.Code = null;
    for (oracle.OPS) |op| {
        var op_diag = Diagnostics.init(talloc.allocator());
        defer op_diag.deinit();
        results[made] = solid_boolean.pipeline.boolean(talloc.allocator(), &cut, &solids[3], op, .{}, &op_diag, null) catch |err| {
            try oracle.clean(err);
            refused = op_diag.first().?.code;
            break;
        };
        made += 1;
    }
    for (1..KW_RENUMBERINGS + 1) |seed| {
        errdefer std.debug.print("the chain renumbered by seed {d}\n", .{seed});
        var renumbered: [4]Body = undefined;
        var count: usize = 0;
        defer for (renumbered[0..count]) |*body| body.deinit();
        for (solids, &renumbered, 0..) |*body, *out, k| {
            out.* = try test_renumber.renumberedChecked(body, seed +% k, .geometric);
            count += 1;
        }
        var renumbered_cut = try kwCut(&renumbered);
        defer renumbered_cut.deinit();
        try oracle.expectRenumbered(&renumbered_cut, &renumbered[3], results[0..made], refused, seed +% 4);
    }
}

test "Fuzz solids: a wall's edge the tolerance less D27's band beside a section's line, a run down it through a vertex past the line's span, decided alike renumbered and in every frame (find kw and its family)" {
    // Find kw (the locus_solids session on 776a5a2a, run 395510, the renumbered oracle):
    // in the last union a chain of two edges down the first wall's end, a section 1.75 to
    // 2.25 high and the last wall's upright edge to 1.5, the far vertex 2e-5 less 5.69e-14
    // beside the section's line. The line was drawn from the lesser-numbered of its two
    // merged vertices (`Line.between`), and the run's band read the lever off that end
    // (`simplify.Known`): 1.75 out as stored (band 4.97e-14, held) and 2.25 out renumbered
    // (band 6.39e-14, at the tolerance, refused). A section's line is drawn through its
    // two merged vertices' middle (`Line.centred`), the same record whichever comes
    // first. The family steps the last wall's nudge by the band and by tenths of the
    // tolerance: each step made or refused alike renumbered, either way round and in
    // every frame (turned, made alike or refused at the band's edge)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KW_CASES) |case| {
        errdefer std.debug.print("the last wall nudged {e} in x\n", .{case.nudge_x});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try kwSolids(case.nudge_x, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            var cut = try kwCut(&solids);
            defer cut.deinit();
            outcomes[m] = try expectKtStep(&cut, &solids[3], &diag);
        }
        try expectMovedAlike(&outcomes);
        var in_place = try kwSolids(case.nudge_x, &MOVES[0], &diag);
        defer for (&in_place) |*body| body.deinit();
        try expectKwRenumbered(&in_place);
        errdefer std.debug.print("in place: {any}\n", .{outcomes[0]});
        for (outcomes[0]) |outcome| switch (outcome) {
            .made => try testing.expect(case.refused == null),
            .refused => |code| try testing.expectEqual(case.refused, code),
        };
    }
}

/// Find ky's profile `profile` stood up in the xz plane, moved by `move` with the axis, and
/// revolved by `angle` (as `kkTouchingRevolved`).
fn kyRevolved(profile: []const Vec2, angle: f64, move: test_moves.Move, diag: *Diagnostics) !Body {
    var flat = try primitives.polygon(talloc.allocator(), tol, profile, diag);
    defer flat.deinit();
    return kyRevolvedSheet(&flat, angle, move, diag);
}

/// The sheet `flat`, in the xy plane, stood up in the xz plane, moved by `move` with the
/// axis, and revolved by `angle` (`kyRevolved`).
fn kyRevolvedSheet(flat: *const Body, angle: f64, move: test_moves.Move, diag: *Diagnostics) !Body {
    var stood = try transform.transform(talloc.allocator(), flat, &move.affine.compose(&Affine.rotate(vec.X3, std.math.pi / 2.0)), .{}, diag);
    defer stood.deinit();
    // A mirror turns the profile's normal against the axis: the axis turns too
    const along = move.affine.vector(vec.Z3);
    return sweep.revolve(talloc.allocator(), &stood, move.affine.point(vec.ZERO3), if (move.mirrored) vec.neg(along) else along, angle, .{}, diag);
}

/// The volume `profile` sweeps in a full turn about the y axis of its plane, by Pappus: its
/// area times the length of its centroid's circle (the shoelace's sums).
fn kyFullVolume(profile: []const Vec2) f64 {
    var moment: f64 = 0;
    for (profile, 0..) |a, i| {
        const b = profile[(i + 1) % profile.len];
        moment += (a[0] * b[1] - b[0] * a[1]) * (a[0] + b[0]);
    }
    // The area times the centroid's x: the sum over 6, and the circle's 2π
    return @abs(moment) / 6.0 * 2.0 * std.math.pi;
}

/// `kyRevolved` made, a valid solid that touches nothing of itself, its volume the full
/// turn's (`full`) by the turn's share, within what moving a cap by the zone at its reach
/// moves (the zone times the cap's area, at most `KY_RADIUS` for profiles a unit high):
/// caps within the zone of each other's plane are one plane.
fn expectKyMade(profile: []const Vec2, angle: f64, move: test_moves.Move, full: f64, diag: *Diagnostics) !void {
    var solid = try kyRevolved(profile, angle, move, diag);
    defer solid.deinit();
    try test_helpers.expectValidAt(&solid, .global);
    try solid_overlap.check(talloc.allocator(), &solid, .{}, diag);
    try testing.expectApproxEqAbs(full * @abs(angle) / (2 * std.math.pi), (try mass.mass(&solid, .{}, diag)).volume, KY_RADIUS * tol.zone);
}

test "Fuzz chains: a turn within the angular tolerance of 0, a half turn or a full turn, a profile on the axis or off it, either way, is a valid solid of its share of the full turn's volume in every frame (find ky)" {
    // The caps are one plane only within the zone over the face (`sweep.capHolds`), not
    // by the angle between them: by the angle, the find's turns of 0.01, π ± 0.01 and
    // 2π − 0.01 were refused `gap_too_large` with a gap of 0.02 at a radius of 2
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KY_PROFILES, 0..) |profile, p| for (test_moves.MOVES, 0..) |move, m| {
        const full = kyFullVolume(profile);
        for (KY_PLACES) |place| for (KY_DISTANCES) |d| for ([_]f64{ -1, 1 }) |side| for (KK_SPLIT_SIGNS) |sign| {
            const turn = place + side * d;
            if (turn <= 0 or turn >= 2 * std.math.pi) continue;
            const angle = sign * turn;
            errdefer std.debug.print("profile {d}, move {d}, the turn {d}: {any}\n", .{ p, m, angle, diag.first() });
            try expectKyMade(profile, angle, move, full, &diag);
            diag.clear();
        };
    };
}

test "Fuzz chains: a turn a half turn off by the caps' distance within, at and past the zone at the profile's reach is made or refused at the tolerance alike, a profile on the axis or off it, in every frame (find ky)" {
    // Within the zone, the start and end caps are two half-planes of one plane, back to
    // back, one record; at the zone to rounding, either could be computed (D27)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KY_PROFILES, 0..) |profile, p| for (test_moves.MOVES, 0..) |move, m| {
        const full = kyFullVolume(profile);
        for (KY_HALF_CASES) |case| for ([_]f64{ -1, 1 }) |side| for (KK_SPLIT_SIGNS) |sign| {
            const angle = sign * (std.math.pi + side * std.math.asin(case.zones * tol.zone / KY_RADIUS));
            errdefer std.debug.print("profile {d}, move {d}, {d} zones, the turn {d}: {any}\n", .{ p, m, case.zones, angle, diag.first() });
            if (case.refused) |code| {
                try testing.expectError(error.Degenerate, kyRevolved(profile, angle, move, &diag));
                try testing.expectEqual(code, diag.findings.items[diag.findings.items.len - 1].code);
            } else try expectKyMade(profile, angle, move, full, &diag);
            diag.clear();
        };
    };
}

test "Fuzz chains: a turn near 0 or near the full turn whose caps come within, at or past the intersection tolerance at the profile's smallest radius is refused below the feature size, at the tolerance or made alike in every frame (find ky's review)" {
    // One rule near 0 and near 2π (`Turn.of`): a ring turned 1.5e-5 short of the full
    // turn, its slot 1.5e-5 wide at its inner rim, was made, while 8e-6 and 2e-5 short were
    // refused; and the lens turned to a wedge under the tolerance at 1.5 was made, its
    // wedge measured at its largest radius alone
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KY_SLOT_PROFILES, 0..) |case_profile, p| {
        var flat = try primitives.outlines(talloc.allocator(), tol, &.{case_profile.edges}, &diag);
        defer flat.deinit();
        for (test_moves.MOVES, 0..) |move, m| for (KY_SLOT_CASES) |case| for ([_]bool{ false, true }) |near_full| for (KK_SPLIT_SIGNS) |sign| {
            // The angle whose chord at the least radius is the gap
            const x = 2 * std.math.asin((case.tolerances * tol.xsect + case.nudge) / (2 * case_profile.least));
            const angle = sign * (if (near_full) 2 * std.math.pi - x else x);
            errdefer std.debug.print("profile {d}, move {d}, {d} tolerances nudged {e}, the turn {d}: {any}\n", .{ p, m, case.tolerances, case.nudge, angle, diag.first() });
            const swept = kyRevolvedSheet(&flat, angle, move, &diag);
            if (case.refused) |code| {
                try testing.expectError(error.Degenerate, swept);
                try testing.expectEqual(code, diag.findings.items[diag.findings.items.len - 1].code);
            } else {
                var solid = try swept;
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
            }
            diag.clear();
        };
    }
}

/// Find lc's disc (`LC_OFFSETS`), its centre `past` beyond touching the axis, stood up and
/// turned by `angle` (`kyRevolvedSheet`).
fn lcRevolved(past: f64, angle: f64, move: test_moves.Move, diag: *Diagnostics) !Body {
    const cx = 1 + past;
    const edges = [_]primitives.OutlineEdge{
        .{ .a = .{ cx, -1 }, .b = .{ cx, 1 }, .arc = .{ .c = .{ cx, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ cx, 1 }, .b = .{ cx, -1 }, .arc = .{ .c = .{ cx, 0 }, .r = 1, .ccw = true } },
    };
    var flat = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, diag);
    defer flat.deinit();
    return kyRevolvedSheet(&flat, angle, move, diag);
}

test "Fuzz chains: a disc touching the axis at a point, turned partway, is a valid solid of its share of the full turn's volume either way in every frame (find lc)" {
    // The full turn is refused `pinched` (`sweep.refuseTouchingAxis`); a partial turn's
    // faces about the point are one fan, the caps closing them. Each torus beside the
    // point has a degenerate edge of its own there, as a cone's apex has
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LC_OFFSETS) |past| for (LC_TURNS) |turn| for (KK_SPLIT_SIGNS) |sign| for (test_moves.MOVES, 0..) |move, m| {
        const angle = sign * turn;
        errdefer std.debug.print("past {e}, the turn {d}, move {d} ({s}): {any}\n", .{ past, angle, m, move.name, diag.first() });
        var solid = try lcRevolved(past, angle, move, &diag);
        defer solid.deinit();
        try test_helpers.expectValidAt(&solid, .global);
        try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
        // Pappus: the disc's area π about its centre's circle, by the turn's share
        try testing.expectApproxEqAbs(std.math.pi * (1 + past) * turn, (try mass.mass(&solid, .{}, &diag)).volume, KY_RADIUS * tol.zone);
        diag.clear();
    };
}

/// The even-odd region of `contours`, stood up and turned by `angle` (`kyRevolvedSheet`).
fn lfRevolved(contours: []const []const Vec2, angle: f64, move: test_moves.Move, diag: *Diagnostics) !Body {
    var flat = try primitives.polygonsEvenOdd(talloc.allocator(), tol, contours, diag);
    defer flat.deinit();
    return kyRevolvedSheet(&flat, angle, move, diag);
}

test "Fuzz chains: a profile whose face passes a point on the axis twice is refused pinched turned partway or fully, two faces meeting there made turned partway, either way in every frame (find lf)" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LF_PINCHED, 0..) |contours, p| for (LF_TURNS) |turn| for (KK_SPLIT_SIGNS) |sign| for (test_moves.MOVES, 0..) |move, m| {
        const angle = sign * turn;
        errdefer std.debug.print("profile {d}, the turn {d}, move {d} ({s}): {any}\n", .{ p, angle, m, move.name, diag.first() });
        try testing.expectError(error.Degenerate, lfRevolved(contours, angle, move, &diag));
        try testing.expectEqual(diagnostics.Code.pinched, diag.findings.items[diag.findings.items.len - 1].code);
        diag.clear();
    };
    for (LF_TURNS) |turn| for (KK_SPLIT_SIGNS) |sign| for (test_moves.MOVES, 0..) |move, m| {
        const angle = sign * turn;
        errdefer std.debug.print("two faces, the turn {d}, move {d} ({s}): {any}\n", .{ angle, m, move.name, diag.first() });
        const swept = lfRevolved(&LF_APART, angle, move, &diag);
        if (turn == 2 * std.math.pi) {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(diagnostics.Code.pinched, diag.findings.items[diag.findings.items.len - 1].code);
        } else {
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
            var outer: usize = 0;
            for (solid.shells.items) |s| outer += @intFromBool(!s.tombstone and s.kind == .outer);
            try testing.expectEqual(@as(usize, 2), outer);
        }
        diag.clear();
    };
}

test "Fuzz chains: find lc's disc at and past the zone and the intersection tolerance off the axis, turned partway, is made or refused alike either way in every frame (find lc)" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (LC_NEIGHBOURS) |case| for (KK_SPLIT_SIGNS) |sign| for (test_moves.MOVES, 0..) |move, m| {
        const angle = sign * case.turn;
        errdefer std.debug.print("{e} off, the turn {d}, move {d} ({s}): {any}\n", .{ case.past, angle, m, move.name, diag.first() });
        const swept = lcRevolved(case.past, angle, move, &diag);
        if (case.code) |code| {
            try testing.expectError(error.Degenerate, swept);
            try testing.expectEqual(code, diag.findings.items[diag.findings.items.len - 1].code);
        } else {
            var solid = try swept;
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
            try testing.expectApproxEqAbs(std.math.pi * (1 + case.past) * case.turn, (try mass.mass(&solid, .{}, &diag)).volume, KY_RADIUS * tol.zone);
        }
        diag.clear();
    };
}

test "Fuzz chains: find lc's disc about the intersection tolerance off the axis, turned partway, is made or refused below the feature size by its caps' chord alone, alike either way in every frame (find le)" {
    // Every outcome first, then one verdict per disc and turn: the caps' chord at the
    // smallest radius against the intersection tolerance (`Turn.of`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var wrong: usize = 0;
    for (LE_PASTS) |past| for (LE_TURNS) |turn| {
        const chord = 2 * past * @sin(turn / 2);
        const want: []const u8 = if (chord > tol.xsect) "made" else @tagName(diagnostics.Code.below_feature_size);
        for (KK_SPLIT_SIGNS) |sign| for (test_moves.MOVES, 0..) |move, m| {
            const angle = sign * turn;
            const got: []const u8 = if (lcRevolved(past, angle, move, &diag)) |made| ok: {
                var solid = made;
                defer solid.deinit();
                test_helpers.expectValidAt(&solid, .global) catch break :ok "not valid";
                solid_overlap.check(talloc.allocator(), &solid, .{}, &diag) catch break :ok @tagName(diag.findings.items[diag.findings.items.len - 1].code);
                const volume = (try mass.mass(&solid, .{}, &diag)).volume;
                if (@abs(volume - std.math.pi * (1 + past) * turn) > KY_RADIUS * tol.zone) break :ok "the wrong volume";
                break :ok "made";
            } else |err| switch (err) {
                error.Degenerate => @tagName(diag.findings.items[diag.findings.items.len - 1].code),
                else => return err,
            };
            if (!std.mem.eql(u8, got, want)) {
                wrong += 1;
                std.debug.print("{e} off, the turn {d} (chord {e}), move {d} ({s}): want {s}, got {s}\n", .{ past, angle, chord, m, move.name, want, got });
            }
            diag.clear();
        };
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

/// `KY_EDGE_SQUARE` moved by `move` and extruded by `height` along its moved normal.
fn kyExtruded(height: f64, move: test_moves.Move, diag: *Diagnostics) !Body {
    var flat = try primitives.polygon(talloc.allocator(), tol, &KY_EDGE_SQUARE, diag);
    defer flat.deinit();
    var moved = try transform.transform(talloc.allocator(), &flat, &move.affine, .{}, diag);
    defer moved.deinit();
    return sweep.extrude(talloc.allocator(), &moved, move.affine.vector(.{ 0, 0, height }), .{}, diag);
}

test "Fuzz chains: an extrusion's side within, at or past the minimum feature size is refused too short, at the tolerance or made alike in every frame (find ky's review)" {
    // The checker's rule a verdict (`check.lengthVerdict`), as the extrusion's height asks
    // it first: by the plain comparison an edge the minimum feature size long to rounding
    // was refused `edge_too_short` by one placement's rounding and passed by another
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (KY_EDGE_CASES) |case| {
        const length = case.tolerances * tol.xsect + case.nudge;
        for (test_moves.MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d}, {d} tolerances nudged {e}: {any}\n", .{ m, case.tolerances, case.nudge, diag.first() });
            const made = kyExtruded(length, move, &diag);
            // An extrusion asks its height first: one too short is the argument's fault
            if (case.refused) |code| {
                const too_short = code == .edge_too_short;
                try testing.expectError(if (too_short) error.InvalidInput else error.Degenerate, made);
                try testing.expectEqual(if (too_short) .not_positive else code, diag.findings.items[diag.findings.items.len - 1].code);
            } else {
                var solid = try made;
                defer solid.deinit();
                try test_helpers.expectValidAt(&solid, .global);
                try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
            }
            diag.clear();
        }
    }
}

test "Fuzz chains: a box's side a hair past the minimum feature size is made in place and turned, and moved far, where that hair is within the rounding, refused at the tolerance by the transform's checker (find ky's review)" {
    // The checker's edge-length rule a verdict at the size of the edge's ends (D27): in
    // place the hair is past the band and the box is made; 3e5 out the band holds it, and
    // the transform refuses the moved box `at_tolerance`, never `edge_too_short` by one
    // rounding and made by another
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try kyExtruded(tol.xsect + KY_EDGE_HAIR, test_moves.MOVES[0], &diag);
    defer box.deinit();
    for (test_moves.MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d}: {any}\n", .{ m, diag.first() });
        const moved = transform.transform(talloc.allocator(), &box, &move.affine, .{}, &diag);
        if (m >= test_moves.FAR_BASE) {
            try testing.expectError(error.Degenerate, moved);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        } else {
            var solid = try moved;
            solid.deinit();
        }
        diag.clear();
    }
}

/// The plane records `body`'s faces use, each once.
fn kyPlaneRecords(body: *const Body) !usize {
    var seen = try std.DynamicBitSetUnmanaged.initEmpty(talloc.allocator(), body.geometry.planes.items.len);
    defer seen.deinit(talloc.allocator());
    for (body.faces.items) |f| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        seen.set(f.surface.index);
    }
    return seen.count();
}

/// A cap face of the pair's half turn (`expectKyCapsShared`): its plane record and which
/// end it lies at.
const KyCap = struct { record: u32, at_profile: bool };

/// Whether the pair's four caps `caps` share their ends' records: on `records` of them,
/// one holding all four, or two each holding exactly the caps of one end. A split by face
/// (each face's start and end on one record) or crossed (one face's start with the other's
/// end) fails, though the total matches.
fn kyCapsByEnd(caps: []const KyCap, records: usize) bool {
    if (caps.len != 4) return false;
    var seen: [4]u32 = undefined;
    var n: usize = 0;
    for (caps) |c| {
        if (std.mem.indexOfScalar(u32, seen[0..n], c.record) == null) {
            seen[n] = c.record;
            n += 1;
        }
    }
    if (n != records) return false;
    if (records == 1) return true;
    if (records != 2) return false;
    // Each record's caps at one end, the two records' at different ends
    for (seen[0..n]) |record| {
        var count: usize = 0;
        var at: ?bool = null;
        for (caps) |c| {
            if (c.record != record) continue;
            count += 1;
            if (at) |end| {
                if (end != c.at_profile) return false;
            } else at = c.at_profile;
        }
        if (count != 2) return false;
    }
    return true;
}

/// That `body`'s caps (its planar faces through the axis along `axis`) share their ends'
/// records (`kyCapsByEnd`). The turn is near a half: a cap's points lie along the
/// profile's own radial direction `radial` from `origin` at one end and against it at the
/// other, which tells the ends apart. More than four caps fail.
fn expectKyCapsShared(body: *const Body, origin: vec.Vec3, axis: vec.Vec3, radial: vec.Vec3, records: usize) !void {
    const traverse = @import("topology/traverse.zig");
    var caps: [4]KyCap = undefined;
    var n: usize = 0;
    for (body.faces.items, 0..) |f, fi| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        if (@abs(vec.dot(body.geometry.planes.items[f.surface.index].frame.z, axis)) > 0.5) continue;
        if (n == caps.len) return error.TestUnexpectedResult;
        var loops = traverse.Loops.init(body, types.FaceIndex.of(fi));
        var coedges = traverse.Coedges.init(body, (try loops.next()).?);
        const p = body.point(body.coedgeStart((try coedges.next()).?));
        caps[n] = .{ .record = f.surface.index, .at_profile = vec.dot(vec.sub(p, origin), radial) > 0 };
        n += 1;
    }
    try testing.expect(kyCapsByEnd(caps[0..n], records));
}

test "Fuzz chains: the pair's caps check passes caps shared by end and fails a split by face or crossed (find ky's review, its control)" {
    // Records 0 and 1; the near and far faces' caps at the profile (true) and opposite
    const by_end = [_]KyCap{ .{ .record = 0, .at_profile = true }, .{ .record = 0, .at_profile = true }, .{ .record = 1, .at_profile = false }, .{ .record = 1, .at_profile = false } };
    const by_face = [_]KyCap{ .{ .record = 0, .at_profile = true }, .{ .record = 0, .at_profile = false }, .{ .record = 1, .at_profile = true }, .{ .record = 1, .at_profile = false } };
    const crossed = [_]KyCap{ .{ .record = 0, .at_profile = true }, .{ .record = 1, .at_profile = false }, .{ .record = 1, .at_profile = true }, .{ .record = 0, .at_profile = false } };
    const one = [_]KyCap{ .{ .record = 3, .at_profile = true }, .{ .record = 3, .at_profile = false }, .{ .record = 3, .at_profile = true }, .{ .record = 3, .at_profile = false } };
    try testing.expect(kyCapsByEnd(&by_end, 2));
    try testing.expect(!kyCapsByEnd(&by_face, 2));
    try testing.expect(!kyCapsByEnd(&crossed, 2));
    try testing.expect(kyCapsByEnd(&one, 1));
    try testing.expect(!kyCapsByEnd(&one, 2));
    try testing.expect(!kyCapsByEnd(&by_end, 1));
    try testing.expect(!kyCapsByEnd(by_end[0..3], 2));
}

/// The plane records the pair's half turn uses, its caps `zones` apart at the far face's
/// reach: the level sides' two planes square to the axis, and the caps, every face's at an
/// end on one record, one plane within the zone and two past it.
fn kyPairPlanes(zones: f64) usize {
    return 2 + @as(usize, if (zones < 1) 1 else 2);
}

test "Fuzz chains: two faces turned near a half turn are made or refused at the tolerance by the far face's reach alike, listed either way, in every frame (find ky's review)" {
    // The caps decided as a set (`sweep.capFrame`), by holding each other's points at each
    // face's reach: never by a key measured from whichever face the interner met first.
    // Every face's cap at an end is one record: asked face by face, two squares turned 1.5
    // zones past a half turn at the far one's reach had six plane records for four planes
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]bool{ false, true }) |far_first| {
        var flat = try primitives.outlines(talloc.allocator(), tol, if (far_first) &.{ &KY_PAIR_FAR, &KY_PAIR_NEAR } else &.{ &KY_PAIR_NEAR, &KY_PAIR_FAR }, &diag);
        defer flat.deinit();
        for (test_moves.MOVES, 0..) |move, m| for ([_]f64{ -1, 1 }) |side| for (KK_SPLIT_SIGNS) |sign| {
            for (KY_PAIR_CASES) |case| {
                const angle = sign * (std.math.pi + side * std.math.asin((case.zones * tol.zone + case.nudge) / KY_PAIR_REACH));
                errdefer std.debug.print("far first {}, move {d}, {d} zones nudged {e}, the turn {d}: {any}\n", .{ far_first, m, case.zones, case.nudge, angle, diag.first() });
                const swept = kyRevolvedSheet(&flat, angle, move, &diag);
                if (case.refused) |code| {
                    try testing.expectError(error.Degenerate, swept);
                    try testing.expectEqual(code, diag.findings.items[diag.findings.items.len - 1].code);
                } else {
                    var solid = try swept;
                    defer solid.deinit();
                    try test_helpers.expectValidAt(&solid, .global);
                    try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
                    try testing.expectEqual(kyPairPlanes(case.zones), try kyPlaneRecords(&solid));
                    try expectKyCapsShared(&solid, move.affine.point(vec.ZERO3), move.affine.vector(vec.Z3), move.affine.vector(vec.X3), kyPairPlanes(case.zones) - 2);
                }
                diag.clear();
            }
            errdefer std.debug.print("far first {}, move {d}, the find's turn: {any}\n", .{ far_first, m, diag.first() });
            var solid = try kyRevolvedSheet(&flat, sign * (std.math.pi + side * std.math.asin(tol.zone / KY_PAIR_FIND)), move, &diag);
            defer solid.deinit();
            try test_helpers.expectValidAt(&solid, .global);
            try solid_overlap.check(talloc.allocator(), &solid, .{}, &diag);
            try testing.expectEqual(kyPairPlanes(KY_PAIR_REACH / KY_PAIR_FIND), try kyPlaneRecords(&solid));
            try expectKyCapsShared(&solid, move.affine.point(vec.ZERO3), move.affine.vector(vec.Z3), move.affine.vector(vec.X3), kyPairPlanes(KY_PAIR_REACH / KY_PAIR_FIND) - 2);
            diag.clear();
        };
    }
}

/// Find lb's check's union, made at `made_at`: the edge the minimum feature size of `tol`
/// and `bands` bands long, the box and the hull moved by `m`.
fn lbCheckUnion(made_at: tolerance.Tolerance, bands: f64, m: *const Affine, diag: *Diagnostics) !Body {
    const allocator = talloc.allocator();
    var box = try fuzz.boxFrom(.{ 2, 1, 2 }, .{ 4, 3, 3 }, made_at, diag);
    defer box.deinit();
    const box_at = Affine.translate(.{ LB_BOX_NUDGE, 0, 0 }).compose(&Affine.translate(.{ 0, 1, 1 }).compose(&Affine.scaleBy(.{ 0.5, 1, 1 })));
    var a = try transform.transform(allocator, &box, &m.compose(&box_at), .{}, diag);
    defer a.deinit();
    var hull = try solid_hull.hull(allocator, made_at, &LB_HULL_POINTS, diag);
    defer hull.deinit();
    const length = check.shortest(tol) + bands * canonical.roundingAt(LB_EXTENT);
    var b = try transform.transform(allocator, &hull, &m.compose(&Affine.translate(.{ LB_HULL_NUDGE_X, -length, LB_HULL_UP })), .{}, diag);
    defer b.deinit();
    return solid_boolean.pipeline.boolean(allocator, &a, &b, .@"union", .{}, diag, null);
}

/// The frames find lb's check is moved to: each of `LB_HULL_TURNS`, mirrored in x or not.
fn lbCheckFrame(turn: f64, mirrored: bool) Affine {
    const turned = Affine.rotate(vec.Z3, turn);
    return if (mirrored) turned.compose(&Affine.mirror(vec.X3)) else turned;
}

test "Fuzz solids: a union's edge the minimum feature size long to within a few bands is refused by design or made, never the boolean's fault, alike turned and mirrored (find lb's check)" {
    // The merge of the edge's cluster is refused, so simplification left it, and the
    // checker read it at the tolerance at the body's extent: `NotValid` on 13ca768f. The
    // paves refuse such an edge first now, reading it at the checker's own size (find lg):
    // this holds the two sizes together, and fails with the paves' back at the largest
    // coordinate, but no longer asks `simplify.recordSlivers`' rule for the edges
    // simplification leaves. The next test does. Nothing else found reaches that rule
    // through a whole boolean: not this scene nudged at random nor a corner cut by near
    // planes (36,000 and 107,000 booleans), nor 8 minutes of the solids fuzzer
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LB_BOOLEAN_CASES) |case| for (LB_HULL_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const got: LbHullWant = if (lbCheckUnion(tol, case.bands, &lbCheckFrame(turn, mirrored), &diag)) |made| made: {
            var u = made;
            defer u.deinit();
            try expectSolid(&u, &diag);
            break :made .{};
        } else |e| .{ .err = e, .code = if (diag.first()) |f| f.code else null };
        if (std.meta.eql(got, case.want)) continue;
        std.debug.print("{d} bands, turned {d}, mirrored {}: {any}, want {any}\n", .{ case.bands, turn, mirrored, got, case.want });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

test "Fuzz solids: an edge simplification leaves because its cluster's merge is refused is refused by design where it is clearly too short too, not only at the tolerance (find lb's check)" {
    // The paves refuse a clearly short edge of this union first, so simplification is given
    // it: the union made at a finer zone, simplified and checked at the default one. Only an
    // edge at the tolerance was recorded on 1996cf26, a clearly short one `NotValid`
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    for (LB_SIMPLIFY_CASES) |case| for (LB_HULL_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var u = try lbCheckUnion(tolerance.Tolerance.fromZone(LB_FINE_ZONE), case.bands, &lbCheckFrame(turn, mirrored), &diag);
        defer u.deinit();
        const edges = u.edges.items.len;
        u.tol = tol;
        var log: simplify.Log = .{};
        defer log.deinit(talloc.allocator());
        try simplify.run(&u, &diag, &log);
        // Left, not collapsed: what the checker's reading of it is asked of
        try testing.expectEqual(edges, u.edges.items.len);
        try testing.expect(log.collapsed == null);
        const got: LbHullWant = if (solid_boolean.pipeline.refuseInvalid(talloc.allocator(), &u, .global, log.slivers.items, &diag)) |_| .{} else |e| .{ .err = e, .code = if (diag.first()) |f| f.code else null };
        if (std.meta.eql(got, case.want)) continue;
        std.debug.print("{d} bands, turned {d}, mirrored {}: {any}, want {any}\n", .{ case.bands, turn, mirrored, got, case.want });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

/// Find nt's plate and box as `case` has them (`NtCase`), both moved by `move`.
fn ntOperands(case: NtCase, move: *const Affine, diag: *Diagnostics) ![2]Body {
    const top = case.top * tol.xsect;
    const edge = top - case.drop * top;
    const corners = [_]vec.Vec3{ .{ 0, 0, top }, .{ 0, 1, top }, .{ 2, 0, top }, .{ 2, 1, top }, .{ (top - edge) / case.slope, -NT_WIDE, edge }, .{ 2, -NT_WIDE, edge }, .{ 2, -NT_WIDE, top - 2 * case.slope }, .{ 2, 1, top - 2 * case.slope } };
    var plate = try solid_hull.hull(talloc.allocator(), tol, &corners, diag);
    defer plate.deinit();
    return ntWithBox(&plate, case.shift, move, diag);
}

/// `solid`, sound, and find nt's box shifted by `shift`, both moved by `move`.
fn ntWithBox(solid: *const Body, shift: vec.Vec3, move: *const Affine, diag: *Diagnostics) ![2]Body {
    try expectSolid(solid, diag);
    var box = try boxFrom(vec.add(NT_BOX[0], shift), vec.add(NT_BOX[1], shift), tol, diag);
    defer box.deinit();
    var a = try transform.transform(talloc.allocator(), solid, move, .{}, diag);
    errdefer a.deinit();
    return .{ a, try transform.transform(talloc.allocator(), &box, move, .{}, diag) };
}

test "Fuzz solids: a plate's top and the chamfer along its end, both in a box's bottom's plane, their corner on the plate's bottom at 0.0085 rad, are left two faces, never made one the bottom lies on, either way round, renumbered, mirrored, turned and far (find nt)" {
    // The third step of the find's chain, its operand's one corner that matters: the top and
    // the chamfer share an edge, so both may lie in the box's plane and not in one
    // (`pave.Filler.coplanarTogether`), D28 gives both that plane, and the plate's bottom,
    // parallel to it within the angular tolerance, met it along the top's edge and along the
    // chamfer's, 4e-3 off one line: the union and the plate less the box were made with the
    // bottom and that face on each other (`faces_intersect`). Refused then by the overlap
    // rules, run on a made solid with a face folded back so (`overlap.foldsBack`); since find vc2
    // the simplification does not join the two (`simplify.oneFaces`), as the hull does not
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
        var solids = try ntOperands(NT_CASES[0], &move, &diag);
        defer for (&solids) |*body| body.deinit();
        outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
    }
    try expectMovedAlike(&outcomes);
    try expectKoOutcomes(NT_CASES[0].refused, &outcomes[0]);
    try testing.expectEqual(NT_LEFT_FACES, outcomes[0][2].made.faces);
}

test "Fuzz solids: a plate's top and chamfer within, at and past the tolerance of a box's bottom or top, the plate's bottom within, at and past the angular tolerance of it, decided alike mirrored, turned, far, renumbered and either way round (find nt's family)" {
    // Find nt's family: each of `NT_CASES`, both solids moved by each of the moves, the step
    // either way round and renumbered through the solids oracles (a result made is sound);
    // mirrored and far as in place, turned made alike or refused; in place, as recorded
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (NT_CASES, 0..) |case, i| {
        errdefer std.debug.print("case {d}: {any}\n", .{ i, case });
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var solids = try ntOperands(case, &move, &diag);
            defer for (&solids) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&solids[0], &solids[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        try expectKoOutcomes(case.refused, &outcomes[0]);
    }
}

test "Fuzz solids: a face going on from a top and its chamfer, a top one corner off its line with the bottom, and two wedges hinged on one bottom's plane along two lines are made with a box in the tops' plane (find nt's controls)" {
    // What tells find nt's plate from its neighbours: the two faces facing opposite ways,
    // far enough off one line, and their corners those of one pair of the result's faces
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var wedges: [2 * 6]vec.Vec3 = undefined;
    var triangles: [2 * NT_WEDGE_TRIANGLES.len][3]u32 = undefined;
    for ([2]f64{ 1, -1 }, 0..) |side, k| {
        const top = side * NT_WEDGE_TOP * tol.xsect;
        for ([2]f64{ 0, 0.5 }, 0..) |along, j| {
            const y = 0.75 * @as(f64, @floatFromInt(k)) + along;
            wedges[6 * k + 3 * j ..][0..3].* = .{ .{ -top / NT_SLOPE, y, top }, .{ 2, y, top }, .{ 2, y, -2 * NT_SLOPE } };
        }
        for (NT_WEDGE_TRIANGLES, 0..) |t, i| {
            for (t, &triangles[NT_WEDGE_TRIANGLES.len * k + i]) |v, *out| out.* = v + @as(u32, @intCast(6 * k));
        }
    }
    var solids = [_]Body{
        try solid_hull.hull(talloc.allocator(), tol, &NT_BESIDE, &diag),
        try solid_hull.hull(talloc.allocator(), tol, &NT_ONE_CORNER, &diag),
        try primitives.polyhedron(talloc.allocator(), tol, &wedges, &triangles, &diag),
    };
    defer for (&solids) |*body| body.deinit();
    for (&solids, 0..) |*solid, i| {
        errdefer std.debug.print("control {d}\n", .{i});
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var pair = try ntWithBox(solid, vec.ZERO3, &move, &diag);
            defer for (&pair) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&pair[0], &pair[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        try expectKoOutcomes(NT_MADE, &outcomes[0]);
    }
}

test "Fuzz solids: a wedge's top of two faces hinged with its bottom, the hinge's middle corner on the line of the others, within, at and past the tolerance of it, a box in the top's plane clear of it (find nt's hinge)" {
    // The corners the two share along several faces: on one line a hinge, as along one
    // face. Past the tolerance the union was made with the bottom on the top (1.5 tolerances
    // off it, `faces_intersect`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (NT_HINGE_CASES, 0..) |case, i| {
        errdefer std.debug.print("case {d}: {any}\n", .{ i, case });
        const top = NT_HINGE_TOP * tol.xsect;
        const off = case.off * tol.xsect;
        const corners = [_]vec.Vec3{ .{ 0, 0, top }, .{ 1.5, -off, top + off * NT_SLOPE }, .{ 2, 0, top }, .{ 0, 1, top }, .{ 1.5, 1, top }, .{ 2, 1, top }, .{ 0, 1, top - NT_SLOPE }, .{ 2, 1, top - NT_SLOPE } };
        var solid = try primitives.polyhedron(talloc.allocator(), tol, &corners, &NT_HINGE_TRIANGLES, &diag);
        defer solid.deinit();
        var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (MOVES, 0..) |move, m| {
            errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
            var pair = try ntWithBox(&solid, NT_HINGE_SHIFT, &move, &diag);
            defer for (&pair) |*body| body.deinit();
            outcomes[m] = try expectStepRenumbered(&pair[0], &pair[1], &diag);
        }
        try expectMovedAlike(&outcomes);
        try expectKoOutcomes(case.refused, &outcomes[0]);
    }
}

/// `solid` (sound) and the box between `box`'s corners through a step in every one of the
/// moves, either way round and renumbered: moved as in place, in place `refused` by
/// operation.
fn expectNtStep(solid: *const Body, box: [2]vec.Vec3, refused: [oracle.OPS.len]?diagnostics.Code, diag: *Diagnostics) !void {
    try expectSolid(solid, diag);
    var other = try boxFrom(box[0], box[1], tol, diag);
    defer other.deinit();
    try expectNtPair(solid, &other, refused, diag);
}

fn expectNtPair(first: *const Body, second: *const Body, refused: [oracle.OPS.len]?diagnostics.Code, diag: *Diagnostics) !void {
    var outcomes: [MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
    for (MOVES, 0..) |move, m| {
        errdefer std.debug.print("move {d} ({s})\n", .{ m, test_moves.MOVES[m].name });
        var a = try transform.transform(talloc.allocator(), first, &move, .{}, diag);
        defer a.deinit();
        var b = try transform.transform(talloc.allocator(), second, &move, .{}, diag);
        defer b.deinit();
        outcomes[m] = try expectStepRenumbered(&a, &b, diag);
    }
    try expectMovedAlike(&outcomes);
    try expectKoOutcomes(refused, &outcomes[0]);
}

test "Fuzz solids: a wedge whose top is faces on one plane record, hinged with its bottom along corners off one line, is not made with the top one face the bottom lies on, a post through it or a box clear of it (find nt's review)" {
    // Sound as built, each face of the top sharing one edge with the bottom. No face of it is
    // in a plane of the box's, so no coplanar group is made; the simplification joined
    // the top by its record, and the union was made `faces_intersect`, the box anywhere; now it
    // joins of the top what does not lie on the bottom
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (NT_JOINED_CASES) |case| {
        errdefer std.debug.print("the corners {any} tolerances off\n", .{case.offs});
        var solid = try overlap_test.stripWedge(talloc.allocator(), tol, &NT_JOINED_AT, &case.offs, NT_SLOPE, &diag);
        defer solid.deinit();
        for ([_][2]vec.Vec3{ NT_POST, NT_CLEAR }) |box| try expectNtStep(&solid, box, case.refused, &diag);
    }
}

test "Fuzz solids: a plate of 256 holes and a sound wedge clear of it, its hinge's middle corner within the tolerance of the others' line, are joined (find oc and the review of nt's)" {
    // The wedge's two faces are asked for a fold and are sound. The sign ran every rule on
    // every face, among them how many shells hold the plate's, read at a triangle of its top:
    // the triangulator called that face not simple, and the union was refused (find oc)
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const w: f64 = NT_PLATE_SIDE;
    var holes: [NT_PLATE_SIDE * NT_PLATE_SIDE][NT_PLATE_HOLE_SIDES]vec.Vec2 = undefined;
    var contours: [holes.len + 1][]const vec.Vec2 = undefined;
    contours[0] = &.{ .{ -1, -1 }, .{ w, -1 }, .{ w, w }, .{ -1, w } };
    for (&holes, contours[1..], 0..) |*hole, *contour, h| {
        for (hole, 0..) |*p, k| {
            const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / NT_PLATE_HOLE_SIDES;
            p.* = .{ @as(f64, @floatFromInt(h / NT_PLATE_SIDE)) + NT_PLATE_HOLE_R * @cos(t), @as(f64, @floatFromInt(h % NT_PLATE_SIDE)) + NT_PLATE_HOLE_R * @sin(t) };
        }
        contour.* = hole;
    }
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, &contours, &diag);
    defer sheet.deinit();
    var plate = try sweep.extrude(allocator, &sheet, .{ 0, 0, NT_PLATE_THICK }, .{}, &diag);
    defer plate.deinit();
    var at_origin = try overlap_test.stripWedge(allocator, tol, &NT_PLATE_WEDGE_AT, &NT_PLATE_WEDGE_OFF, NT_SLOPE, &diag);
    defer at_origin.deinit();
    var wedge = try transform.transform(allocator, &at_origin, &Affine.translate(NT_PLATE_WEDGE), .{}, &diag);
    defer wedge.deinit();
    errdefer std.debug.print("{f}\n", .{&diag});
    var joined = try solid_boolean.pipeline.boolean(allocator, &plate, &wedge, .@"union", .{}, &diag, null);
    defer joined.deinit();
    // The wedge's strips along its hinge are joined: a top, a bottom, a back and two ends
    try testing.expectEqual(plate.counts().faces + NT_PLATE_WEDGE_FACES, joined.counts().faces);
}

test "Fuzz solids: a hull hinged at 0.0085 rad on a block's top of four faces on one plane record, along corners off one line, is not joined to it with the two lying on each other (find nt's review)" {
    // The hull's bottom shares the chain with the block's top, over two of its faces: along
    // each one line. The union joined the top, `faces_intersect`, and now leaves in two what
    // the hull's bottom would lie on; the block built as one box
    // is refused by the paves, which read the two faces' corners off one line
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var block = try primitives.polyhedron(talloc.allocator(), tol, &NT_SPLIT_CORNERS, &NT_SPLIT_TRIANGLES, &diag);
    defer block.deinit();
    for (NT_SPLIT_CASES) |case| {
        errdefer std.debug.print("the corner {d} tolerances off\n", .{case.off});
        const off = case.off * tol.xsect;
        var hull = try solid_hull.hull(talloc.allocator(), tol, &.{ .{ 0.5, 0, 0 }, .{ 1.5, -off, -off * NT_SLOPE }, .{ 2.5, 0, 0 }, .{ 0.5, 1, NT_SLOPE }, .{ 2.5, 1, NT_SLOPE }, .{ 0.5, 0, 1 }, .{ 1.5, -off, 1 }, .{ 2.5, 0, 1 }, .{ 0.5, 1, 1 }, .{ 2.5, 1, 1 } }, &diag);
        defer hull.deinit();
        try expectSolid(&hull, &diag);
        try expectNtPair(&block, &hull, case.refused, &diag);
    }
}

test "Fuzz solids: a hull whose top and the chamfer beside it lie within the zone of one plane, a shallow face beneath sharing the corners of both, is made with the two kept apart, never one face lying on the one beneath, its points in any order, mirrored, turned and far (find nx, oa)" {
    // Facets within the zone of one plane were one face, whatever shares their corners: the top
    // and the chamfer were, and the under face at 0.006 rad met that face along two lines (54
    // tolerances out of one), its features no nearer than the minimum, so no overlap rule was run.
    // Then it was refused, until the hull kept such facets apart (`hull_faces.merge`)
    talloc.begin();
    defer talloc.end();
    for (NX_CASES, 0..) |case, i| {
        const low = case.top - case.length * case.slope;
        const edge = case.top - case.drop;
        const corners = [_]vec.Vec3{ .{ 0, 0, case.top }, .{ 0, 1, case.top }, .{ case.length, 0, case.top }, .{ case.length, 1, case.top }, .{ case.length, 0, low }, .{ case.length, 1, low }, .{ case.drop / case.slope, -case.wide, edge }, .{ case.length, -case.wide, edge }, .{ case.length, -case.wide, low } };
        for (MOVES, 0..) |move, m| for (0..corners.len) |first| for ([_]bool{ false, true }) |backwards| {
            errdefer std.debug.print("case {d}, move {d} ({s}), from point {d}, backwards {}\n", .{ i, m, test_moves.MOVES[m].name, first, backwards });
            var points: [corners.len]vec.Vec3 = undefined;
            for (&points, 0..) |*p, k| {
                const at = (first + if (backwards) corners.len - k else k) % corners.len;
                p.* = move.point(corners[at]);
            }
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var made = try solid_hull.hull(talloc.allocator(), tol, &points, &diag);
            defer made.deinit();
            try expectSolid(&made, &diag);
            // The wedge under the top, and that under the chamfer: a share `s` of the way across
            // it, its under face starts at `s·cut`
            const cut = case.drop / case.slope;
            const rest = case.length - cut;
            const wedge = case.slope * case.length * case.length / 2;
            const under = case.wide * case.slope / 6 * (case.length * case.length + case.length * rest + rest * rest);
            const area = 2 * case.length * (1 + case.wide);
            try testing.expectApproxEqAbs(wedge + under, (try mass.mass(&made, .{}, &diag)).volume, area * tol.zone);
        };
    }
}

/// Find po's needles, their tips at the origin and their ends `PO_LONG` along x: how wide each is
/// where a plate's side cuts it, in zones, and whether its three edges there are one crossing
/// (the needle refused where kept) or three; how deep the tip goes in, in zones, and how thick
/// the plate is, the depth or a third of it, the tip then out past it.
const PO_LONG: f64 = 3;
const PO_WIDTHS = [_]struct { zones: f64, closed: bool }{ .{ .zones = 0.1, .closed = true }, .{ .zones = 1, .closed = true }, .{ .zones = 1.5, .closed = true }, .{ .zones = 6, .closed = false }, .{ .zones = 20, .closed = false } };
const PO_DEPTHS = [_]f64{ 60, 3000 };
/// A needle too sharp to be wide anywhere near its tip, and how far, in zones, its tip is past
/// where the plate's side crosses its edges: under, at and past the minimum feature size (4).
const PO_SHARP: f64 = 0.03;
const PO_LENGTHS = [_]struct { zones: f64, code: ?diagnostics.Code }{ .{ .zones = 2.5, .code = null }, .{ .zones = 3.9, .code = null }, .{ .zones = 4, .code = .at_tolerance }, .{ .zones = 4.2, .code = .below_feature_size }, .{ .zones = 8, .code = .below_feature_size } };
/// How far a volume may be off, a share of the operands'.
const PO_CLOSE: f64 = 1e-9;

/// The three results of `a` and `b`, either way round, each against what it should be: refused
/// with `code` (`refused`, by operation: union, intersection, a − b, b − a), else sound
/// with the volume the intersection's, `common`, gives it.
fn expectPo(a: *const Body, b: *const Body, common: f64, within: f64, refused: [4]bool, code: diagnostics.Code, diag: *Diagnostics) !void {
    const va = (try mass.mass(a, .{}, diag)).volume;
    const vb = (try mass.mass(b, .{}, diag)).volume;
    const Asked = struct { x: *const Body, y: *const Body, op: solid_boolean.pipeline.Op, volume: f64, refused: bool };
    for ([_]Asked{
        .{ .x = a, .y = b, .op = .@"union", .volume = va + vb - common, .refused = refused[0] },
        .{ .x = b, .y = a, .op = .@"union", .volume = va + vb - common, .refused = refused[0] },
        .{ .x = a, .y = b, .op = .intersection, .volume = common, .refused = refused[1] },
        .{ .x = b, .y = a, .op = .intersection, .volume = common, .refused = refused[1] },
        .{ .x = a, .y = b, .op = .difference, .volume = va - common, .refused = refused[2] },
        .{ .x = b, .y = a, .op = .difference, .volume = vb - common, .refused = refused[3] },
    }, 0..) |asked, i| {
        errdefer std.debug.print("asked {d} ({t}): {f}\n", .{ i, asked.op, diag });
        diag.clear();
        var made = solid_boolean.pipeline.boolean(talloc.allocator(), asked.x, asked.y, asked.op, .{}, diag, null) catch |err| {
            try testing.expectEqual(error.Degenerate, err);
            const finding = for (diag.findings.items) |f| {
                if (f.severity == .failure) break f;
            } else return err;
            try testing.expectEqual(code, finding.code);
            try testing.expect(asked.refused);
            // The needle's edge; how wide it is there, under the least feature a boolean takes
            try testing.expectEqual(diagnostics.EntityKind.edge, finding.entity.kind);
            if (code == .below_feature_size) try testing.expect(finding.measured > 0 and finding.measured < finding.threshold);
            continue;
        };
        defer made.deinit();
        try testing.expect(!asked.refused);
        if (!made.isEmpty()) try expectSolid(&made, diag);
        try testing.expectApproxEqAbs(asked.volume, (try mass.mass(&made, .{}, diag)).volume, within);
    }
}

test "Fuzz solids: a hull's tip through a plate's side, its three edges one crossing there, is refused where it is kept and gone where it is not, turned, mirrored, far and either way round (find po: the intersection was empty)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var first = try solid_hull.hull(talloc.allocator(), tol, &.{ .{ 2, 2, 2 }, .{ 3, 0, 2 }, .{ 2, 0, 0 }, .{ 2, 2, 3 }, .{ 0, 0, 3 }, .{ 0, 4, 0 } }, &diag);
    defer first.deinit();
    var second = try solid_hull.hull(talloc.allocator(), tol, &.{ .{ 3, 2, 3 }, .{ 1, 2, 3 }, .{ 4, 4, 3 }, .{ 3, 4, 3 }, .{ 1, 0, 3 }, .{ 2, 4, 0 }, .{ 2, 2, 1 }, .{ 1, 0, 1 } }, &diag);
    defer second.deinit();
    // As the fuzzer placed them (solids-6c6c990a)
    const turn = Affine.translate(.{ -5e-6, 2e-5, 5e-6 }).compose(&Affine.rotateAbout(.{ 2, 2, 2 }, vec.normalized(vec.Vec3{ 1, 2, 3 }).?, 0.014142253478516982));
    var a = try transform.transform(talloc.allocator(), &first, &turn, .{}, &diag);
    defer a.deinit();
    var b = try transform.transform(talloc.allocator(), &second, &Affine.translate(.{ -5e-6, 2e-5, -2e-5 }), .{}, &diag);
    defer b.deinit();
    var hull = try solid_boolean.pipeline.boolean(talloc.allocator(), &a, &b, .difference, .{}, &diag, null);
    defer hull.deinit();
    var at_origin = try primitives.box(talloc.allocator(), tolerance.Tolerance.fromZone(1e-4), 100, 100, 1, false, &diag);
    defer at_origin.deinit();
    for (MOVES, test_moves.MOVES) |move, named| {
        errdefer std.debug.print("{s}\n", .{named.name});
        var moved = try transform.transform(talloc.allocator(), &hull, &move, .{}, &diag);
        defer moved.deinit();
        const place = move.compose(&Affine.translate(.{ -47.9998, 1.98, 2.98 }));
        var plate = try transform.transform(talloc.allocator(), &at_origin, &place, .{}, &diag);
        defer plate.deinit();
        try expectPo(&moved, &plate, 0, 1e-6, .{ false, true, false, true }, .below_feature_size, &diag);
    }
}

test "Fuzz solids: a needle cut by a plate, its edges one crossing or three, its tip in the plate or out past it, is whole in every result or refused, turned, mirrored, far and either way round (find po's neighbours)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (PO_WIDTHS) |width| for (PO_DEPTHS) |deep| for ([_]bool{ false, true }) |through| {
        const depth = deep * tol.zone;
        const side = width.zones * tol.zone;
        // An equilateral triangle `side` wide at `depth`, growing from the tip
        const r = side / @sqrt(3.0) * PO_LONG / depth;
        // Its section narrower than the zone at the plate's far side
        if (through and !width.closed and width.zones * 2 / 3 < 5) continue;
        const thick = if (through) depth / 3 else 1;
        var points: [4]vec.Vec3 = undefined;
        points[0] = vec.ZERO3;
        for (points[1..], 0..) |*p, i| {
            const angle = 0.2 + 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 3;
            p.* = .{ PO_LONG, r * @cos(angle), r * @sin(angle) };
        }
        var needle = try solid_hull.hull(talloc.allocator(), tol, &points, &diag);
        defer needle.deinit();
        const tip = @sqrt(3.0) / 4.0 * side * side * depth / 3;
        // Past the plate the tip is two thirds as long, and as wide
        const common = if (through) tip * (1 - 8.0 / 27.0) else tip;
        const wide = 2 * r + 1;
        var slab = try primitives.box(talloc.allocator(), tol, thick, 2 * wide, 2 * wide, false, &diag);
        defer slab.deinit();
        for (MOVES, test_moves.MOVES) |move, named| {
            errdefer std.debug.print("{d} zones wide {d} in, through {}, {s}\n", .{ width.zones, deep, through, named.name });
            var moved = try transform.transform(talloc.allocator(), &needle, &move, .{}, &diag);
            defer moved.deinit();
            var plate = try transform.transform(talloc.allocator(), &slab, &move.compose(&Affine.translate(.{ depth - thick, -wide, -wide })), .{}, &diag);
            defer plate.deinit();
            // Closed, the part in the plate is lost to what keeps the plate's inside, and the
            // tip out past it to what keeps its outside
            const lost = width.closed;
            const operands = (try mass.mass(&moved, .{}, &diag)).volume + (try mass.mass(&plate, .{}, &diag)).volume;
            // The cut's corners within the tolerance of where they are
            const within = PO_CLOSE * operands + (side + depth) * tol.xsect * tol.xsect + side * depth * tol.xsect;
            try expectPo(&moved, &plate, common, within, .{ lost and through, lost, lost and through, lost }, .below_feature_size, &diag);
        }
    };
}

test "Fuzz solids: a needle's tip in a plate by less than the minimum feature size is dropped, at it to rounding refused at the tolerance, past it refused where it is kept, turned, mirrored, far and either way round (find po's neighbours)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The needle `PO_SHARP` about its axis at its end, its edges one length
    var points: [4]vec.Vec3 = undefined;
    points[0] = vec.ZERO3;
    for (points[1..], 0..) |*p, i| {
        const angle = 0.2 + 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 3;
        p.* = .{ PO_LONG, PO_SHARP * @cos(angle), PO_SHARP * @sin(angle) };
    }
    var needle = try solid_hull.hull(talloc.allocator(), tol, &points, &diag);
    defer needle.deinit();
    var slab = try primitives.box(talloc.allocator(), tol, 1, 2, 2, false, &diag);
    defer slab.deinit();
    for (PO_LENGTHS) |length| for (MOVES, test_moves.MOVES) |move, named| {
        errdefer std.debug.print("the tip {d} zones in, {s}\n", .{ length.zones, named.name });
        // The tip `length` and a gap past the crossings' one vertex, in their middle: the limit
        // is the minimum feature size and that vertex's gap (the tip has none), its distance out
        // to each crossing, `PO_SHARP / PO_LONG` of the depth
        const depth = length.zones * tol.zone / (1 - PO_SHARP / PO_LONG);
        var moved = try transform.transform(talloc.allocator(), &needle, &move, .{}, &diag);
        defer moved.deinit();
        var plate = try transform.transform(talloc.allocator(), &slab, &move.compose(&Affine.translate(.{ depth - 1, -1, -1 })), .{}, &diag);
        defer plate.deinit();
        const kept = length.code != null;
        try expectPo(&moved, &plate, 0, 1e-9, .{ false, kept, false, kept }, length.code orelse .below_feature_size, &diag);
    };
}

/// Pyramids of many sides and one height, 1 wide at the foot, their tip cut by a box: how many
/// sides, and how far apart, in zones, the corners of the cut. Each corner is within the tolerance
/// of the plane of the facet past the next one, and too far to be in it.
const FAR_TIPS = [_]struct { sides: usize, zones: f64 }{ .{ .sides = 32, .zones = 9 }, .{ .sides = 40, .zones = 10 }, .{ .sides = 48, .zones = 12 } };
const FAR_HIGH: f64 = 5.5;
/// How far past a facet's edge's end, along the edge, the cut's next corner is, over how far it is
/// beside it, in the angular tolerance's sine; the most the cut is tilted for it.
const FAR_SHARES = [_]f64{ 0.9, 1 - 1e-3, 1, 1 + 1e-3, 1.1 };
const FAR_MOST_TILT: f64 = 0.3;

/// The corner on edge `i` of a pyramid of `sides`, its tip at the origin, of the plane tilted by
/// `tilt` in x that crosses its axis at `depth`.
fn farCorner(sides: usize, i: usize, depth: f64, tilt: f64) vec.Vec3 {
    const angle = 2 * std.math.pi * @as(f64, @floatFromInt(i % sides)) / @as(f64, @floatFromInt(sides));
    const k = depth / (FAR_HIGH - @tan(tilt) * @cos(angle));
    return .{ k * @cos(angle), k * @sin(angle), k * FAR_HIGH };
}

/// How far corner `i + 1` is past corner `i` along that one's edge, over how far it is beside it.
fn farLean(sides: usize, i: usize, depth: f64, tilt: f64) f64 {
    const from = farCorner(sides, i, depth, tilt);
    const d = vec.sub(farCorner(sides, i + 1, depth, tilt), from);
    const along = vec.dot(d, vec.normalized(from).?);
    return along / @sqrt(vec.dot(d, d) - along * along);
}

test "Fuzz solids: a corner at one place with an edge's end by the angular tolerance to rounding, on the plane of one of the edge's faces and outside it, parts the edge's ends from each other in no reading: a pyramid's tip cut aslant is made and sound, mirrored, turned, far and either way round (find far)" {
    // `planar_faces.Along.places`: two facets share their edge, and the next corner of the cut is
    // on the planes of both, in one alone. Whether it is at one place with the edge's end or at its
    // own is a tie; the one piece is the edge either way. The boolean made the solid, and the rules
    // refused it (`at_tolerance`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var slab = try primitives.box(talloc.allocator(), tol, 4, 4, 1, false, &diag);
    defer slab.deinit();
    for (FAR_TIPS) |tip| {
        const half = std.math.pi / @as(f64, @floatFromInt(tip.sides));
        const points = try talloc.allocator().alloc(vec.Vec3, tip.sides + 1);
        defer talloc.allocator().free(points);
        points[0] = vec.ZERO3;
        for (points[1..], 0..) |*p, i| p.* = farCorner(tip.sides, i, FAR_HIGH, 0);
        var pyramid = try solid_hull.hull(talloc.allocator(), tol, points, &diag);
        defer pyramid.deinit();
        const depth = FAR_HIGH * tip.zones * tol.zone / (2 * @sin(half));
        for (FAR_SHARES) |share| {
            // The edge square to the tilt: the cut runs along it most
            const edge = tip.sides / 4;
            var least = -FAR_MOST_TILT;
            var most = FAR_MOST_TILT;
            const rises = farLean(tip.sides, edge, depth, most) > farLean(tip.sides, edge, depth, least);
            for (0..100) |_| {
                const middle = (least + most) / 2;
                if ((farLean(tip.sides, edge, depth, middle) < tol.angleSine() * share) == rises) least = middle else most = middle;
            }
            var common: f64 = 0;
            for (0..tip.sides) |i| common += vec.dot(.{ 0, 0, depth }, vec.cross(farCorner(tip.sides, i, depth, least), farCorner(tip.sides, i + 1, depth, least))) / 6;
            const tilt = Affine.translate(.{ 0, 0, depth }).compose(&Affine.rotate(vec.Y3, -least)).compose(&Affine.translate(.{ -2, -2, -1 }));
            for (MOVES, test_moves.MOVES) |move, named| {
                errdefer std.debug.print("{d} sides, {d} zones, {d} of the angle, tilted {d}, {s}\n", .{ tip.sides, tip.zones, share, least, named.name });
                var moved = try transform.transform(talloc.allocator(), &pyramid, &move, .{}, &diag);
                defer moved.deinit();
                var plate = try transform.transform(talloc.allocator(), &slab, &move.compose(&tilt), .{}, &diag);
                defer plate.deinit();
                try expectPo(&moved, &plate, common, 1e-7, .{ false, false, false, false }, .at_tolerance, &diag);
            }
        }
    }
}

/// A pyramid's height on a base of 1 by 1, and how far, in zones, a box's upright edge passes its
/// axis: under, at and past the intersection tolerance (2), the last clear of it.
const BESIDE_APEX_HIGH: f64 = 1.2;
const BESIDE_APEX = [_]struct { zones: f64, made: bool }{ .{ .zones = 2.2, .made = false }, .{ .zones = 2.5, .made = false }, .{ .zones = 2.8, .made = false }, .{ .zones = 20, .made = true } };
/// The edge aside, in zones: in the middle of two of the pyramid's edges, which it then passes
/// alike, and a hair and more off it.
const BESIDE_APEX_ASIDE = [_]f64{ 0, 1e-3, -1e-3, 0.1 };

test "Fuzz solids: a box's edge passing two of a pyramid's near its apex, farther apart than one vertex holds, is below the minimum feature size whether or not it passes them alike, turned, mirrored, far and either way round (bools 30008 case 3165)" {
    // `pave.Filler.weld`: the two crossings tie and are merged at their middle, 1.5 zones from
    // each, or the nearer comes first and the other misses its vertex. One cause: the tied one
    // was refused for a gap past the zone (`gap_too_large`), which neither solid has
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var pyramid = try solid_hull.hull(talloc.allocator(), tol, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 }, .{ 0.5, 0.5, BESIDE_APEX_HIGH } }, &diag);
    defer pyramid.deinit();
    var cube = try primitives.box(talloc.allocator(), tol, 1, 1, 1, false, &diag);
    defer cube.deinit();
    for (BESIDE_APEX) |beside| for (BESIDE_APEX_ASIDE) |aside| for (MOVES, test_moves.MOVES) |move, named| {
        var a = try transform.transform(talloc.allocator(), &pyramid, &move, .{}, &diag);
        defer a.deinit();
        var b = try transform.transform(talloc.allocator(), &cube, &move.compose(&Affine.translate(.{ 0.5 + aside * tol.zone, 0.5 - beside.zones * tol.zone, 0.5 })), .{}, &diag);
        defer b.deinit();
        for ([2][2]*const Body{ .{ &a, &b }, .{ &b, &a } }) |operands| {
            errdefer std.debug.print("{d} zones beside, {d} aside, {s}: {f}\n", .{ beside.zones, aside, named.name, diag });
            diag.clear();
            var made = solid_boolean.pipeline.boolean(talloc.allocator(), operands[0], operands[1], .intersection, .{}, &diag, null) catch |err| {
                try testing.expectEqual(error.Degenerate, err);
                try testing.expect(!beside.made);
                try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
                continue;
            };
            defer made.deinit();
            try testing.expect(beside.made);
            try expectSolid(&made, &diag);
        }
    };
}
