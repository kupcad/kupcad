//! Fuzzing Locus, as KupCAD's language is fuzzed (`std.testing.fuzz`, `zig build fuzz
//! -Dfuzz-target=locus --fuzz=<runs>`, nightly in CI; a plain test run replays the seeds):
//! the body JSON reader on any bytes, and the 2D kernel on generated sketches, rings of
//! points on a coarse grid (so coincident vertices, collinear overlaps and touching corners
//! come up often) put through chains of its operations. Every result is a sheet the checker
//! passes or a clean error, nothing leaks, the area identities of the booleans hold, the
//! triangulation's area is the sheet's, and no run can hang: the counts bound every loop.
//! Each chain and each overlay arrangement runs again moved whole (a turn about z, a shift
//! as far as 2e6), checked as it was, a chain's area the same. A plain run tallies its
//! refusals by code, and fails when one takes more than its share of the runs.
//! A failing chain is printed as its rings and operations, so it can become a parity case.
//! And booleans of solids (M4, `-Dfuzz-target=locus_solids`): boxes and hulls of grid
//! points and plates 50 times wider, placed by turns, scales and half-steps (an extreme one
//! time in sixteen), each at the tolerance of its own size (`Tolerance.fromSize`: a plate's
//! zone is ten times a box's, so a chain mixes zones), put
//! through chains of booleans and cuts by planes; every result through the checker, the
//! overlap rules and its report, the volume identities holding, membership in each
//! boolean's results the operation on membership in its operands at points clear of
//! their boundaries (Shapiro's set-membership classification), each kept result's plane
//! section holding what the result holds at its height, the chain moved whole by a drawn
//! rigid move (near or far out) giving the same result, every result it made moved alone
//! by that move still valid (the chain's result sound, a sketch chain's too), and the
//! chain mirrored made and refused step for step as it was, its result's measures the
//! same. A fuzz worker writes each
//! run's draws down as it draws them and runs a watchdog: a run that panics or passes its
//! wall-clock bound (`RUN_BUDGET_S`) leaves its `replay:` line for `zig build fuzz-run`.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const Smith = testing.Smith;
const vec = @import("math/vec.zig");
const tolerance = @import("tolerance.zig");
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const check = @import("topology/check.zig");
const primitives = @import("construct/primitives.zig");
const body_json = @import("io/body_json.zig");
const boolean = @import("sketch/boolean.zig");
const offset = @import("sketch/offset.zig");
const query = @import("sketch/query.zig");
const hull = @import("sketch/hull.zig");
const overlay_mod = @import("sketch/overlay.zig");
const predicates = @import("math/predicates.zig");
const trig = @import("math/trig.zig");
const test_bodies = @import("construct/test_bodies.zig");
const overlap = @import("sketch/overlap.zig");
const solid_overlap = @import("query/overlap.zig");
const mass = @import("measure/mass.zig");
const bbox = @import("topology/bbox.zig");
const tessellate = @import("mesh/tessellate.zig");
const validate = @import("mesh/validate.zig");
const condition = @import("topology/condition.zig");
const sweep = @import("construct/sweep.zig");
const transform = @import("construct/transform.zig");
const section = @import("boolean/section.zig");
const Affine = @import("math/mat.zig").Affine;
const solid_query = struct {
    const FaceIndex = @import("query/index.zig").FaceIndex;
    const raycast = @import("query/raycast.zig");
    const point_in_body = @import("query/point_in_body.zig");
};
const in_face = @import("query/in_face.zig");
const edges = @import("mesh/edges.zig");
const canonical = @import("geometry/canonical.zig");
const geometry = @import("geometry/types.zig");
const types = @import("topology/types.zig");
const chords = @import("mesh/chords.zig");
const curves = @import("geometry/curves.zig");
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;

const tol = tolerance.Tolerance.fromZone(1e-5);
/// Bytes the JSON reader is given at most: the seeds are a few kilobytes.
const MAX_JSON_BYTES = 64 * 1024;
/// The grid the rings' points lie on: integers in [0, GRID], so points coincide often.
const GRID: i32 = 6;
/// One ring edge in this many is an arc, bulging a share of its half-chord to either side
/// (so arcs are tangent to, cross and nest in one another and the lines often).
const ARC_ONE_IN = 4;
const BULGES = [_]f64{ -1, -0.5, 0.5, 1 };
const MAX_RINGS = 3;
const MIN_POINTS = 3;
const MAX_POINTS = 8;
const MAX_OPS = 4;
/// Rays of each kind (vertical, horizontal) cast at every extruded fuzz solid.
const QUERY_RAYS = 4;
/// Where between its ends a fuzz solid is sliced off the grid, and how many points of the
/// turned solid's section are checked against the solid.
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
/// that far past the hull's corner. Moved by `ER_MOVES` before the mirror in x.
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
/// `ES_MOVES` (the find's second), mirrored in x or not.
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
/// The first of the test's moves out to 3e5, where D27's band is wider.
const FE_FAR_MOVES = 4;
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
/// hull's points; the difference's moves (in place, turned about z, mirrored, far), and how
/// far under the plane the side's corners lie, in zones.
const HV_HULL = [_]vec.Vec3{ .{ 3, 4, 0 }, .{ 4, 3, 0 }, .{ 3, 2, 1 }, .{ 3, 4, 2 }, .{ 2, 4, 0 }, .{ 0, 3, 4 }, .{ 0, 4, 1 } };
const HV_MOVES = [_]Affine{ Affine.translate(vec.ZERO3), Affine.rotate(vec.Z3, 0.3), Affine.mirror(vec.X3), Affine.translate(.{ 3e5, -2e5, 0 }) };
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
const IA_CUTTER_NUDGE = 1.9999999943156583e-5;
const IA_CUTTER_NUDGES = [_]f64{ IA_CUTTER_NUDGE, IA_CUTTER_NUDGE - 6e-14, IA_CUTTER_NUDGE + 6e-14, IA_CUTTER_NUDGE - 1e-13, IA_CUTTER_NUDGE + 1e-13, IA_CUTTER_NUDGE - 1e-12, IA_CUTTER_NUDGE + 1e-12, IA_CUTTER_NUDGE - 1e-9 };
/// The families' six moves (`expectMovedAlike`): in place, a quarter and a half turn about
/// z, mirrored, far out, far out mirrored.
const GI_MOVES = [_]Affine{
    Affine.translate(vec.ZERO3),
    Affine.rotate(vec.Z3, std.math.pi / 2.0),
    Affine.rotate(vec.Z3, std.math.pi),
    Affine.mirror(vec.X3),
    Affine.translate(EI_FAR),
    Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
};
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
const HC_HULL_NUDGE: vec.Vec3 = .{ -1e-5, 0, 2.000000005684342e-5 };
const HC_HULL_LIFTS = [_]f64{ 2.000000005684342e-5, 2e-5, 1.999999994315658e-5, 2.000000100000000e-5 };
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
/// nudged `FQ_SECOND_NUDGE` and each of `FQ_SECOND_SHIFTS` in y. Their sides in one plane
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
/// nudged `FM_HULL_NUDGE`; joined with the box over `FM_BOX` scaled `FM_BOX_SCALE`, moved
/// `FM_BOX_MOVE` and nudged `FM_BOX_NUDGE`, its bottom then `FM_BOX_DROP` lower; less the
/// box over `FM_CUT` moved `FM_CUT_MOVE` and nudged `FM_CUT_NUDGE`. The cut's edge along
/// z at its corner by the first box's ends at a merged vertex with the hull's corner, so
/// the segment between its ends leans off its line; the first box's corner 2.55e-5 from
/// that edge is on it by the merged end's gap, its foot `FM_BOX_DROP` and `FM_PIECES`
/// (each about the intersection tolerance) under the cut's top corner along the line.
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
/// find's (the intersection tolerance less 5.7e-14), then about it by more and less than
/// the 4e-11 the segment between the edge's ends measured it longer.
const FM_PIECES = [_]f64{ 1.9999999943156583e-5, 2e-5, 2e-5 - 1e-11, 2e-5 - 3e-11, 2e-5 - 1e-10, 2e-5 + 1e-11, 2e-5 + 1e-10 };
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
/// rounding moved whole (a turn of π/4, then `EJ_SHIFT`). The tests' sheet: a unit square
/// and a half-height one beside it, `EJ_PAST_ZONE` past the zone from it (the find's, and
/// farther), moved by `EJ_TURNS` about z, mirrored in x, then by each of `EJ_SHIFTS`.
const EJ_PAST_ZONE = [_]f64{ 3.95e-10, 1e-9, 1e-8 };
const EJ_TURNS = [_]f64{ 0, std.math.pi / 2.0, std.math.pi, std.math.pi / 4.0 };
const EJ_SHIFTS = [_]vec.Vec3{ vec.ZERO3, .{ 3e5, -3e5, 0 }, .{ 2e6, -3e6, 0 } };
/// Offsets in steps of OFFSET_STEP up to ±OFFSET_STEPS steps, or, one chain in
/// EXTREME_ONE_IN, a value a script would never write (a parameter sweep inside the
/// chains, beside sketch/parameters_test.zig's table on fixed sheets).
const OFFSET_STEP: f64 = 0.5;
const OFFSET_STEPS: i32 = 3;
const EXTREME_ONE_IN: u8 = 16;
const EXTREMES = [_]f64{ -std.math.inf(f64), std.math.inf(f64), std.math.nan(f64), std.math.floatMax(f64), std.math.floatTrueMin(f64), -1e15, -1e-15, 1e-15, 1e15, 1e-5, 2e-5 };
/// How close an identity of areas must hold, relative to the larger area.
const AREA_CLOSE = 1e-9;
/// How close the booleans' identities must hold beyond the welding (`weldingSlack`).
const IDENTITY_CLOSE = oracle.IDENTITY_CLOSE;
/// The directory a fuzz worker writes each run's draws in (`DrawLog`), from the build's
/// `-Dfuzz-draws`; empty, none are written.
const FUZZ_DRAWS_DIR: []const u8 = @import("test_paths").fuzz_draws;
/// A draws file's name, before its kind and `.txt` (core's scripts/fuzz_run.zig reads
/// `draws-*.txt` after a crash).
const DRAWS_FILE_PREFIX = "draws-";
/// The wall-clock bound on one fuzz run (M4's fuzz harness): a run past it is a hang, its
/// worker stopped with the run's draws written down. Runs take milliseconds (an
/// arrangement) to a few seconds (a chain of booleans of solids, Debug, a slow runner):
/// a run forty times the slowest seen does not end.
const RUN_BUDGET_S: u32 = 120;
/// How often the watchdog looks at the run under way.
const WATCHDOG_PERIOD_MS: i64 = 500;
/// Generated chains a plain test run checks, each from a seeded stream of bytes.
const PLAIN_RUN_CHAINS = 200;
const PLAIN_RUN_SEED = 0x2d_c4a1;
/// Curves the chord target's plain run checks.
const PLAIN_RUN_CURVES = 2000;
/// How many of the plain run's chains must reach their checks: the invariants are tested
/// on the chains that run, so a share of refusals above this would test less than the
/// run count says (the thesis's strict model, research/li-chen-egc.md §4). The run drew
/// its chains from a Smith over random bytes until 2026-11-11, which takes each value as
/// a little-endian u64 and falls back to the range's least when it is out of it, as
/// random bytes always are: every ring was all zeros and no chain ever reached a check.
const PLAIN_RUN_CHECKED_AT_LEAST = PLAIN_RUN_CHAINS / 2;
/// Arrangements the overlay target's plain run checks.
const PLAIN_RUN_ARRANGEMENTS = 300;
/// The overlay target's arrangements: up to this many inputs of up to this many rings,
/// points on a grid of `FINE_SCALE` steps a unit over [0, FINE_GRID / FINE_SCALE], circles
/// of these radii about its points, one point in `NUDGE_ONE_IN` a rounding off it.
const MAX_INPUTS = 3;
const MAX_INPUT_RINGS = 2;
const FINE_GRID: i32 = 24;
const FINE_SCALE: f64 = 4;
const RADII = [_]f64{ 0.25, 0.5, 1, 1.5, 2, 3 };
const NUDGE_ONE_IN: u8 = 8;
/// Where the label check probes a face: this share of its outer cycle's longest piece in
/// from the piece's middle, and never nearer it than this many zones (a piece shorter is
/// not probed).
const LABEL_PROBE_SHARE = 1e-3;
const LABEL_PROBE_MIN = 50;
/// How many zones a probe must keep from every edge of its face.
const LABEL_PROBE_CLEAR = 10;
/// How closely each input's winding over the faces holds to its own area beyond the
/// welding (the zone along its perimeter, twice: its own ends moved, and an arc within
/// the zone of a line between its ends taken as that line).
const WINDING_CLOSE = 1e-9;
/// The shifts the 2D targets move a chain or an arrangement whole by, after a turn from
/// `TURNS` about z: near, and far out (2e6, where a coordinate's ulp is 4.7e-10 and a
/// cross product about the origin rounds by 1e-3, a sliver's whole area).
const MOVE_SHIFTS_2D = [_]Vec2{ .{ 0.5, -1 }, .{ 1e3, -2e3 }, .{ 1e5, -2e5 }, .{ 2e6, -3e6 } };
/// The most of a plain run's runs one refusal may take (`RefusalTally`): a band or a rule
/// grown too wide shows as one code refusing more. Twice the most any took on 2026-11-14
/// (the solid chains' `at_tolerance`, 3 of 40; the sketch chains' `empty_input`, 3 of 200;
/// the arrangements none of 300).
const REFUSAL_SHARE_AT_MOST = 0.15;
/// The overlay's refusals are errors with no finding, tallied by name: this many kinds.
const TALLIED_ERRORS = 8;

// The name is `-Dfuzz-target`'s filter in build.zig: renaming it means changing that.
test "fuzz: the body JSON reader takes any input" {
    const buf = try talloc.allocator().create([MAX_JSON_BYTES]u8);
    defer talloc.allocator().destroy(buf);
    var seeds = try jsonSeeds(talloc.allocator());
    defer freeSeeds(talloc.allocator(), &seeds);
    try testing.fuzz(buf, readJson, .{ .corpus = seeds.items });
}

/// The JSON of a few bodies, as the fuzzer's seeds, and the malformed corpus's bodies
/// (fixtures/malformed.zig): each broken in one way, near what the reader refuses and the
/// checker names.
fn jsonSeeds(allocator: std.mem.Allocator) !std.ArrayList([]const u8) {
    var seeds: std.ArrayList([]const u8) = .empty;
    errdefer freeSeeds(allocator, &seeds);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var box = try primitives.box(allocator, tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    try seeds.append(allocator, try body_json.dump(allocator, &box));
    var cyl = try primitives.cylinder(allocator, tol, 2, 5, true, &diag);
    defer cyl.deinit();
    try seeds.append(allocator, try body_json.dump(allocator, &cyl));
    var disc = try primitives.circle(allocator, tol, 2, &diag);
    defer disc.deinit();
    try seeds.append(allocator, try body_json.dump(allocator, &disc));
    for (@import("fixtures/malformed.zig").CASES) |case| try seeds.append(allocator, try allocator.dupe(u8, case.body));
    return seeds;
}

fn freeSeeds(allocator: std.mem.Allocator, seeds: *std.ArrayList([]const u8)) void {
    for (seeds.items) |s| allocator.free(s);
    seeds.deinit(allocator);
}

fn readJson(buf: *[MAX_JSON_BYTES]u8, smith: *Smith) anyerror!void {
    const text = buf[0..smith.slice(buf)];
    var body = body_json.load(talloc.allocator(), text) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return, // a clean refusal of what isn't a body
    };
    defer body.deinit();
    // Every tag's walk up its table ends, in range (audit G2: a row naming itself or past
    // the table recursed for ever or indexed past the rows)
    for (1..body.tags.rows.items.len + 1) |i| _ = body.tags.nameOf(types.Tag.of(i));
    // And `descendsFrom`, which visits each row between the two once, however the merges
    // reuse earlier rows (following both parents again for each path was exponential in
    // the rows): the last row from the first, the middle and itself
    const rows = body.tags.rows.items.len;
    if (rows > 0) for ([_]usize{ 1, (rows + 1) / 2, rows }) |i| {
        _ = try body.tags.descendsFrom(talloc.allocator(), types.Tag.of(rows), types.Tag.of(i));
    };
    // What loads is a body the checker can grade, never one that trips it
    var report = try check.run(talloc.allocator(), &body, .global);
    defer report.deinit(talloc.allocator());
    // A sheet the checker passes is one the sheet rule grades too, as a sheet from outside
    // the kernel is gated before any operation or the mesher reads it (Leo, 2026-11-16):
    // sound or a fault, never a trip
    if (!report.ok() or body.kind != .sheet) return;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    overlap.check(talloc.allocator(), &body, &diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {},
    };
}

// The name is `-Dfuzz-target`'s filter in build.zig: renaming it means changing that.
test "fuzz: a free-form edge's chords are certified or refused" {
    try testing.fuzz({}, freeFormChords, .{});
}

/// Evaluations per span when a chord's certificate is checked against the curve.
const DENSE_CHECK = 32;
/// Rounding slack on the bow budget, relative to the chord.
const BOW_SLACK = 1e-9;

/// An ellipse or a NURBS curve the Smith shapes (sizes across the decades, a range,
/// degree and control points with weights, a resolution), cut by `chords.sampleParams`:
/// a clean refusal (a cusp, a loop the budget cannot hold), or spans each of which the
/// curve, evaluated densely, keeps within the budget the enclosure certified.
fn freeFormChords(_: void, smith: *Smith) anyerror!void {
    var recording: Recording(*Smith) = .init(smith, .chords, try fuzzRun(.chords));
    defer recording.deinit();
    errdefer recording.report("chords");
    try checkFreeFormChords(&recording);
}

fn checkFreeFormChords(smith: anytype) anyerror!void {
    const resolution: tolerance.Resolution = if (smith.valueRangeAtMost(u8, 0, 1) == 0) .{} else .{ .segments = smith.valueRangeAtMost(u32, 3, 360) };
    var points: [10]vec.Vec4 = undefined;
    var knots: [24]f64 = undefined;
    var curve: curves.Curve = undefined;
    var t0: f64 = undefined;
    var t1: f64 = undefined;
    if (smith.valueRangeAtMost(u8, 0, 1) == 0) {
        const x = vec.normalized(.{ decade(smith), decade(smith), decade(smith) }) orelse vec.X3;
        curve = .{ .ellipse = .{ .c = .{ decade(smith), decade(smith), decade(smith) }, .x = x, .y = vec.perpendicular(x), .a = @abs(decade(smith)), .b = @abs(decade(smith)) } };
        if (!(curve.ellipse.a > 0 and curve.ellipse.b > 0)) return;
        t0 = @as(f64, @floatFromInt(smith.valueRangeAtMost(i32, -720, 720))) * std.math.pi / 360.0;
        t1 = t0 + @as(f64, @floatFromInt(smith.valueRangeAtMost(u32, 1, 1440))) * std.math.pi / 360.0;
    } else {
        const degree: u8 = smith.valueRangeAtMost(u8, 1, 5);
        const count: usize = degree + 1 + smith.valueRangeAtMost(u8, 0, 4);
        for (points[0..count]) |*q| q.* = .{ decade(smith), decade(smith), decade(smith), @abs(decade(smith)) };
        for (points[0..count]) |q| if (!(q[3] > 0)) return;
        const m = count + degree + 1;
        for (0..m) |i| knots[i] = if (i <= degree) 0 else if (i >= count) 1 else @as(f64, @floatFromInt(i - degree)) / @as(f64, @floatFromInt(count - degree));
        curve = .{ .nurbs = .{ .degree = degree, .knots = knots[0..m], .points = points[0..count] } };
        if (!curve.nurbs.isValid()) return;
        t0 = @as(f64, @floatFromInt(smith.valueRangeAtMost(u32, 0, 99))) / 100.0;
        t1 = t0 + @as(f64, @floatFromInt(smith.valueRangeAtMost(u32, 1, 100))) / 100.0;
        if (t1 > 1) t1 = 1;
        if (!(t1 > t0)) return;
    }
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var out: std.ArrayList(f64) = .empty;
    defer out.deinit(talloc.allocator());
    chords.sampleParams(talloc.allocator(), curve, t0, t1, resolution, &out, &diag, .none) catch |err| {
        if (err == error.OutOfMemory) return err;
        try testing.expectEqual(error.LimitExceeded, err);
        return;
    };
    var a = t0;
    for (0..out.items.len + 1) |k| {
        const b = if (k < out.items.len) out.items[k] else t1;
        try testing.expect(b > a);
        const pa = curve.eval(a);
        const pb = curve.eval(b);
        const chord = vec.sub(pb, pa);
        const length = vec.length(chord);
        if (!(length > 0)) return error.ZeroChord;
        const dir = vec.scale(chord, 1.0 / length);
        const budget = resolution.chordBow(length) + BOW_SLACK * length;
        for (0..DENSE_CHECK + 1) |i| {
            const t = a + (b - a) * @as(f64, @floatFromInt(i)) / DENSE_CHECK;
            const d = vec.sub(curve.eval(t), pa);
            const along = vec.dot(d, dir);
            const across = vec.length(vec.sub(d, vec.scale(dir, along)));
            try testing.expect(across <= budget);
            try testing.expect(along >= -budget and along <= length + budget);
        }
        a = b;
    }
}

/// A number the Smith picks across the decades 1e-3 to 1e3, either sign.
fn decade(smith: anytype) f64 {
    const mantissa = @as(f64, @floatFromInt(smith.valueRangeAtMost(u32, 0, 999))) / 100.0;
    const exponent = smith.valueRangeAtMost(i32, -3, 3);
    const sign: f64 = if (smith.valueRangeAtMost(u8, 0, 1) == 0) 1 else -1;
    return sign * mantissa * std.math.pow(f64, 10, @floatFromInt(exponent));
}

test "fuzz: the 2D kernel takes any generated sketch chain" {
    try testing.fuzz({}, sketchChain, .{});
}

fn sketchChain(_: void, smith: *Smith) anyerror!void {
    var recording: Recording(*Smith) = .init(smith, .chain, try fuzzRun(.chain));
    defer recording.deinit();
    errdefer recording.report("chain");
    _ = try runChain(&recording, null);
}

test "Fuzz chains: generated sketch chains run clean on a plain test run, most of them checked" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED);
    var source = RandomSource{ .random = prng.random() };
    var checked: usize = 0;
    var tally: RefusalTally = .{};
    for (0..PLAIN_RUN_CHAINS) |_| {
        var recording: Recording(*RandomSource) = .{ .inner = &source };
        defer recording.deinit();
        errdefer recording.report("chain");
        checked += @intFromBool(try runChain(&recording, &tally) == .checked);
    }
    try testing.expect(checked >= PLAIN_RUN_CHECKED_AT_LEAST);
    try tally.expectSpread("the sketch chains");
}

/// A source of draws (the fuzzer's Smith, or `RandomSource`) that keeps every value it
/// gives, so a failing run prints them as a `replay:` line: the run's every choice, which
/// `ScriptedSource` plays back exactly. Zig 0.17 saves the fuzzer's failing input as bytes
/// that do not replay through the Smith on a plain run; this line does, from a CI log.
/// With a `log`, each draw is also written down as it is drawn, so a run that panics
/// (no `errdefer` runs then) leaves its line in the log's file.
fn Recording(comptime Inner: type) type {
    return struct {
        inner: Inner,
        draws: std.ArrayList(i64) = .empty,
        log: ?*DrawLog = null,
        watched: bool = false,
        number: u64 = 0,

        const Self = @This();

        /// A recording of `inner`'s draws for a run of `kind`, written down as they are
        /// drawn into `run.log`'s file when there is one (it starts the run's line), and
        /// timed by the watchdog when `run.watched`.
        fn init(inner: Inner, kind: ReplayKind, run: FuzzRun) Self {
            if (run.log) |l| l.start(kind);
            if (run.watched) fuzz_watch.begin();
            return .{ .inner = inner, .log = run.log, .watched = run.watched, .number = run.number };
        }

        fn valueRangeAtMost(self: *Self, comptime T: type, at_least: T, at_most: T) T {
            const v = self.inner.valueRangeAtMost(T, at_least, at_most);
            self.keep(@intCast(v));
            return v;
        }

        fn index(self: *Self, len: usize) usize {
            const i = self.inner.index(len);
            self.keep(@intCast(i));
            return i;
        }

        fn keep(self: *Self, v: i64) void {
            self.draws.append(talloc.allocator(), v) catch @panic("out of memory keeping a fuzz run's draws");
            if (self.log) |l| l.add(v);
        }

        /// The run is over, whether it passed or returned an error (whose line `report`
        /// printed): its log's file is cleared, and only a run that panicked leaves one.
        fn deinit(self: *Self) void {
            if (self.watched) fuzz_watch.end();
            if (self.log) |l| l.clear();
            self.draws.deinit(talloc.allocator());
        }

        /// Prints the run's draws as one `replay:` line of `kind` (a line of a file given
        /// to `zig build test -Dfuzz-replay=FILE` in core/src/locus).
        fn report(self: *const Self, kind: []const u8) void {
            if (self.number > 0) std.debug.print("fuzz: the run that failed is run {d} of this worker\n", .{self.number});
            std.debug.print("replay: {s}", .{kind});
            for (self.draws.items) |v| std.debug.print(" {d}", .{v});
            std.debug.print("\n", .{});
        }
    };
}

/// The draws of a `replay:` line, given back in order, each clamped to the range asked
/// (a line edited by hand stays a valid run); past its end, each range's least, as the
/// Smith gives when its bytes run out.
const ScriptedSource = struct {
    draws: []const i64,
    at: usize = 0,

    fn next(self: *ScriptedSource) ?i64 {
        if (self.at >= self.draws.len) return null;
        defer self.at += 1;
        return self.draws[self.at];
    }

    fn valueRangeAtMost(self: *ScriptedSource, comptime T: type, at_least: T, at_most: T) T {
        const v = self.next() orelse return at_least;
        return @intCast(std.math.clamp(v, @as(i64, at_least), @as(i64, at_most)));
    }

    fn index(self: *ScriptedSource, len: usize) usize {
        const v = self.next() orelse return 0;
        return @intCast(std.math.clamp(v, 0, @as(i64, @intCast(len)) - 1));
    }
};

/// A file a fuzz worker writes a run's `replay:` line into as the run draws, one write per
/// draw (a panic can come in any call between two draws, and ends the worker before any
/// buffer or `errdefer` is flushed), cleared when the run ends; `draws-<kind>.txt` in its
/// directory. Zig 0.17 lets a test install no panic handler, so this is how the line of a
/// run that panicked outlives it: `zig build fuzz-run` prints the files it finds not empty.
const DrawLog = struct {
    io: std.Io,
    file: std.Io.File,
    /// Where the next draw goes: the length of the line so far.
    at: u64 = 0,

    fn open(io: std.Io, dir: std.Io.Dir, kind: ReplayKind) !DrawLog {
        var name: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&name, DRAWS_FILE_PREFIX ++ "{t}.txt", .{kind});
        return .{ .io = io, .file = try dir.createFile(io, path, .{ .truncate = true }) };
    }

    fn close(self: *DrawLog) void {
        self.file.close(self.io);
    }

    /// A new run's line, `replay: <kind>`, the last run's gone.
    fn start(self: *DrawLog, kind: ReplayKind) void {
        self.clear();
        var buf: [32]u8 = undefined;
        self.write(std.fmt.bufPrint(&buf, "replay: {t}", .{kind}) catch unreachable);
    }

    fn add(self: *DrawLog, v: i64) void {
        var buf: [24]u8 = undefined;
        self.write(std.fmt.bufPrint(&buf, " {d}", .{v}) catch unreachable);
    }

    fn clear(self: *DrawLog) void {
        self.file.setLength(self.io, 0) catch |err| std.debug.panic("clearing the fuzz draws file: {t}", .{err});
        self.at = 0;
    }

    fn write(self: *DrawLog, bytes: []const u8) void {
        self.file.writePositionalAll(self.io, bytes, self.at) catch |err| std.debug.panic("writing the fuzz draws file: {t}", .{err});
        self.at += bytes.len;
    }
};

/// What a fuzz worker gives each run: its target's draws file, the watchdog's bound, and
/// the run's number in the worker (from 1; 0 on a plain run).
const FuzzRun = struct {
    log: ?*DrawLog = null,
    watched: bool = false,
    number: u64 = 0,
};

/// How many runs of each target the worker has begun. A failing run prints its number with
/// its `replay:` line: how far a session got before its first find, the measure of whether
/// finds are converging (step 4 of closing M4: the cases to the first find should grow).
var fuzz_runs_begun = std.EnumArray(ReplayKind, u64).initFill(0);

/// A fuzz target's run as the worker keeps it: its draws file (opened the first time the
/// worker runs one) and the watchdog (started then). Nothing on a plain run.
fn fuzzRun(kind: ReplayKind) !FuzzRun {
    if (comptime !builtin.fuzz) return .{};
    try fuzz_watch.start();
    fuzz_runs_begun.getPtr(kind).* += 1;
    return .{ .log = try fuzzDrawLog(kind), .watched = true, .number = fuzz_runs_begun.get(kind) };
}

/// The wall-clock bound on a run, as a clock-free rule: the start of the run under way,
/// and whether a time is past its budget. One writer (the run) and one reader (the
/// watchdog's thread).
const Watchdog = struct {
    /// The start of the run under way, in milliseconds since the watchdog's own start (a
    /// `u32`, which every target's atomics take: 49 days, longer than any session), or
    /// `IDLE` between runs.
    started: std.atomic.Value(u32) = .init(IDLE),

    const IDLE: u32 = std.math.maxInt(u32);

    fn begin(self: *Watchdog, now: u32) void {
        self.started.store(now, .release);
    }

    fn end(self: *Watchdog) void {
        self.started.store(IDLE, .release);
    }

    /// Whether the run under way at `now` began more than `budget` before it.
    fn expired(self: *const Watchdog, now: u32, budget: u32) bool {
        const at = self.started.load(.acquire);
        return at != IDLE and now -| at > budget;
    }
};

/// The fuzz worker's watchdog: a thread of its own, on an `Io` of its own (the test
/// runner's is made afresh for every run), which looks at the run under way every
/// `WATCHDOG_PERIOD_MS` and, past `RUN_BUDGET_S`, stops the worker with a panic: the run's
/// draws are in its draws file, which `zig build fuzz-run` prints (a hang is a find, as a
/// crash is; Zig 0.17's fuzzer has no time limit of its own). Fuzzing alone starts it.
const fuzz_watch = struct {
    var watchdog: Watchdog = .{};
    var threaded: std.Io.Threaded = undefined;
    var thread: ?std.Thread = null;
    /// When the watchdog started, on the awake clock: its times count from here.
    var epoch: std.Io.Timestamp = undefined;

    fn start() !void {
        if (thread != null) return;
        threaded = .init(std.mem.Allocator.failing, .{});
        epoch = std.Io.Clock.awake.now(threaded.io());
        thread = try std.Thread.spawn(.{}, watch, .{});
    }

    /// Milliseconds since the watchdog started.
    fn now() u32 {
        const elapsed = epoch.durationTo(std.Io.Clock.awake.now(threaded.io()));
        return @intCast(@divTrunc(elapsed.nanoseconds, std.time.ns_per_ms));
    }

    fn begin() void {
        watchdog.begin(now());
    }

    fn end() void {
        watchdog.end();
    }

    fn watch() void {
        const period: std.Io.Clock.Duration = .{ .raw = .fromMilliseconds(WATCHDOG_PERIOD_MS), .clock = .awake };
        while (true) {
            period.sleep(threaded.io()) catch {};
            if (watchdog.expired(now(), RUN_BUDGET_S * std.time.ms_per_s)) {
                std.debug.print("fuzz: a run went past its wall-clock bound of {d} s, a hang: its draws are its draws file's line\n", .{RUN_BUDGET_S});
                @panic("a fuzz run went past its wall-clock bound");
            }
        }
    }
};

/// The draws file of a fuzz target's runs, opened the first time the worker runs one;
/// null on a plain run, or with no `-Dfuzz-draws`.
fn fuzzDrawLog(kind: ReplayKind) !?*DrawLog {
    if (comptime !builtin.fuzz or FUZZ_DRAWS_DIR.len == 0) return null;
    const State = struct {
        var logs: [std.enums.values(ReplayKind).len]?DrawLog = @splat(null);
    };
    const slot = &State.logs[@backingInt(kind)];
    if (slot.* == null) {
        const io = testing.io;
        try std.Io.Dir.cwd().createDirPath(io, FUZZ_DRAWS_DIR);
        var dir = try std.Io.Dir.cwd().openDir(io, FUZZ_DRAWS_DIR, .{});
        defer dir.close(io);
        slot.* = try DrawLog.open(io, dir, kind);
    }
    return &slot.*.?;
}

/// What a `replay:` line runs: its kind's target on its draws.
const ReplayKind = enum { chain, chords, overlay, solids };

/// Runs one `replay:` line, after the `replay:`; `error.InvalidReplay` when it is not one.
fn replayLine(line: []const u8) !void {
    var words = std.mem.tokenizeAny(u8, line, " \t\r");
    const kind = std.meta.stringToEnum(ReplayKind, words.next() orelse return error.InvalidReplay) orelse return error.InvalidReplay;
    var draws: std.ArrayList(i64) = .empty;
    defer draws.deinit(talloc.allocator());
    while (words.next()) |w| try draws.append(talloc.allocator(), std.fmt.parseInt(i64, w, 10) catch return error.InvalidReplay);
    var source: ScriptedSource = .{ .draws = draws.items };
    switch (kind) {
        .chain => _ = try runChain(&source, null),
        .chords => try checkFreeFormChords(&source),
        .overlay => _ = try runArrangement(&source, null),
        .solids => _ = try runSolids(&source, null),
    }
}

test "Fuzz replay: the finds given with -Dfuzz-replay=FILE run clean" {
    // Each `replay:` line of the file (a failing run's, copied from a log) runs its target
    // on its draws; a find not yet fixed fails here, a fixed one is its regression test
    const text: []const u8 = @import("test_paths").fuzz_replay;
    if (text.len == 0) return error.SkipZigTest;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var ran: usize = 0;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const at = std.mem.indexOf(u8, line, "replay:") orelse continue;
        errdefer std.debug.print("the replay that failed: {s}\n", .{line});
        try replayLine(line[at + "replay:".len ..]);
        ran += 1;
    }
    try testing.expect(ran > 0);
}

test "Fuzz replay: a recorded run plays back draw for draw, a chain, a curve, an arrangement and a solid chain" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED ^ 0x7e91);
    var source = RandomSource{ .random = prng.random() };
    for (std.enums.values(ReplayKind)) |kind| {
        for (0..8) |_| {
            var first: Recording(*RandomSource) = .{ .inner = &source };
            defer first.deinit();
            switch (kind) {
                .chain => _ = try runChain(&first, null),
                .chords => try checkFreeFormChords(&first),
                .overlay => _ = try runArrangement(&first, null),
                .solids => _ = try runSolids(&first, null),
            }
            var scripted: ScriptedSource = .{ .draws = first.draws.items };
            var again: Recording(*ScriptedSource) = .{ .inner = &scripted };
            defer again.deinit();
            switch (kind) {
                .chain => _ = try runChain(&again, null),
                .chords => try checkFreeFormChords(&again),
                .overlay => _ = try runArrangement(&again, null),
                .solids => _ = try runSolids(&again, null),
            }
            try testing.expectEqualSlices(i64, first.draws.items, again.draws.items);
        }
    }
    // A line read as the test reads a file's
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(talloc.allocator());
    var recorded: Recording(*RandomSource) = .{ .inner = &source };
    defer recorded.deinit();
    _ = try runChain(&recorded, null);
    try line.appendSlice(talloc.allocator(), "chain");
    for (recorded.draws.items) |v| try line.print(talloc.allocator(), " {d}", .{v});
    try replayLine(line.items);
    try testing.expectError(error.InvalidReplay, replayLine("ball 1 2 3"));
    try testing.expectError(error.InvalidReplay, replayLine("chain 1 x"));
}

test "fuzz: the overlay labels any generated arrangement by each input's own area" {
    try testing.fuzz({}, overlayArrangement, .{});
}

fn overlayArrangement(_: void, smith: *Smith) anyerror!void {
    var recording: Recording(*Smith) = .init(smith, .overlay, try fuzzRun(.overlay));
    defer recording.deinit();
    errdefer recording.report("overlay");
    _ = try runArrangement(&recording, null);
}

test "Fuzz watchdog: a run past its budget has expired, one within it or ended has not" {
    var w: Watchdog = .{};
    const budget: u32 = RUN_BUDGET_S * std.time.ms_per_s;
    // Between runs nothing expires, however late
    try testing.expect(!w.expired(std.math.maxInt(u32) - 1, budget));
    w.begin(1_000);
    try testing.expect(!w.expired(1_000, budget));
    try testing.expect(!w.expired(1_000 + budget, budget));
    try testing.expect(w.expired(1_000 + budget + 1, budget));
    // The run ended: the next one's clock starts afresh
    w.end();
    try testing.expect(!w.expired(1_000 + 2 * budget, budget));
    w.begin(5 * budget);
    try testing.expect(!w.expired(5 * budget + 1, budget));
}

test "Fuzz replay: a run's draws are written down as drawn; a run that never ended leaves its line" {
    // The file under a fuzz worker that panicked holds the run's `replay:` line, which
    // `zig build fuzz-run` prints: the same line `report` prints, and one that replays.
    // Under wasmtime the tests touch no file system
    if (builtin.os.tag == .wasi) return error.SkipZigTest;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var log = try DrawLog.open(io, tmp.dir, .solids);
    defer log.close();
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED ^ 0xd2a5);
    var source = RandomSource{ .random = prng.random() };
    for (0..3) |_| {
        var recording: Recording(*RandomSource) = .init(&source, .solids, .{ .log = &log });
        var ended = false;
        defer if (!ended) recording.deinit();
        _ = try runSolids(&recording, null);
        // As a panic in the run's last call would leave it
        const text = try tmp.dir.readFileAlloc(io, DRAWS_FILE_PREFIX ++ "solids.txt", talloc.allocator(), .limited(1 << 20));
        defer talloc.allocator().free(text);
        var expected: std.ArrayList(u8) = .empty;
        defer expected.deinit(talloc.allocator());
        try expected.appendSlice(talloc.allocator(), "replay: solids");
        for (recording.draws.items) |v| try expected.print(talloc.allocator(), " {d}", .{v});
        try testing.expectEqualStrings(expected.items, text);
        try replayLine(text["replay:".len..]);
        // The run ended: its line is gone, and the next one starts afresh
        recording.deinit();
        ended = true;
        const after = try tmp.dir.readFileAlloc(io, DRAWS_FILE_PREFIX ++ "solids.txt", talloc.allocator(), .limited(1 << 20));
        defer talloc.allocator().free(after);
        try testing.expectEqual(@as(usize, 0), after.len);
    }
}

test "Fuzz tally: a refusal past its share of the runs fails a plain run, refusals spread pass" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var spread: RefusalTally = .{};
    var dominant: RefusalTally = .{};
    for (0..20) |i| {
        diag.clear();
        // One run in ten refused at the tolerance, the same code twice in one run counted once
        if (i % 10 == 0) for (0..2) |_| {
            try diag.add(.{ .code = .at_tolerance });
        };
        try diag.warn(.{ .code = .nearly_coplanar });
        spread.add(&diag);
        diag.clear();
        if (i % 2 == 0) try diag.add(.{ .code = .at_tolerance });
        dominant.add(&diag);
    }
    try testing.expectEqual(@as(usize, 2), spread.codes[@backingInt(diagnostics.Code.at_tolerance)]);
    try testing.expectEqual(@as(usize, 0), spread.codes[@backingInt(diagnostics.Code.nearly_coplanar)]);
    try testing.expect(spread.spread());
    try testing.expect(!dominant.spread());
    var overlay: RefusalTally = .{};
    for (0..10) |i| overlay.addError(if (i < 2) error.TooMany else null);
    try testing.expectEqualStrings("TooMany", overlay.errors[0].name);
    try testing.expectEqual(@as(usize, 2), overlay.errors[0].count);
    try testing.expect(!overlay.spread());
}

test "Fuzz overlay: generated arrangements label by their inputs' areas on a plain test run" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED ^ 0x0e71a7);
    var source = RandomSource{ .random = prng.random() };
    var checked: usize = 0;
    var tally: RefusalTally = .{};
    for (0..PLAIN_RUN_ARRANGEMENTS) |_| {
        var recording: Recording(*RandomSource) = .{ .inner = &source };
        defer recording.deinit();
        errdefer recording.report("overlay");
        checked += @intFromBool(try runArrangement(&recording, &tally) == .checked);
    }
    try testing.expect(checked >= PLAIN_RUN_ARRANGEMENTS / 2);
    try tally.expectSpread("the overlay's arrangements");
}

/// One generated arrangement, fed to the overlay as it is (no sheet built first), dense in
/// near-tangent arcs: up to `MAX_INPUTS` inputs of up to `MAX_INPUT_RINGS` closed rings,
/// each a polygon of fine-grid points with some edges arcs (a bulge as the chains draw
/// them) or a circle about a grid point of one of `RADII` (tangent to grid lines and to
/// other circles), one point in `NUDGE_ONE_IN` a rounding off its grid point. Then the
/// arrangement is planar (`expectPlanar`: Euler, labels across every edge), and for each
/// input k the faces' windings weigh their areas to its own: the sum of winding_k × area
/// over the faces is the signed area its edges enclose (Green's theorem on the edges as
/// given), within the welding. A misnested cycle breaks that, by its own area.
fn runArrangement(source: anytype, tally: ?*RefusalTally) !Outcome {
    var refused: ?anyerror = null;
    const outcome = try arrangement(source, &refused);
    if (tally) |t| t.addError(refused);
    return outcome;
}

/// `runArrangement`'s run; a refusal's error into `refused`.
fn arrangement(source: anytype, refused: *?anyerror) !Outcome {
    var o = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    const n_inputs = source.valueRangeAtMost(u8, 1, MAX_INPUTS);
    var own_area: [MAX_INPUTS]f64 = @splat(0);
    var perimeter: [MAX_INPUTS]f64 = @splat(0);
    var given: [MAX_INPUTS]std.ArrayList(overlay_mod.InputEdge) = @splat(.empty);
    defer for (&given) |*g| g.deinit(talloc.allocator());
    for (0..n_inputs) |k| {
        _ = o.addInput() catch |err| return refuse(refused, err);
        const rings = source.valueRangeAtMost(u8, 1, MAX_INPUT_RINGS);
        for (0..rings) |_| {
            var ring: [MAX_POINTS]overlay_mod.InputEdge = undefined;
            const n = try arrangementRing(source, &ring);
            for (ring[0..n]) |e| {
                o.addEdge(e) catch |err| return refuse(refused, err);
                try given[k].append(talloc.allocator(), e);
                own_area[k] += greenTerm(e, given[k].items[0].a) / 2;
                perimeter[k] += edgeLength(e);
            }
        }
    }
    // A failure shows its arrangement, as a chain shows itself
    errdefer {
        std.debug.print("the arrangement that failed:\n", .{});
        for (given[0..n_inputs], 0..) |g, k| {
            std.debug.print("  input {d}:\n", .{k});
            for (g.items) |e| {
                std.debug.print("    ({d}, {d}) -> ({d}, {d})", .{ e.a[0], e.a[1], e.b[0], e.b[1] });
                if (e.arc) |arc| std.debug.print(" arc about ({d}, {d}) r {d} {s}", .{ arc.c[0], arc.c[1], arc.r, if (arc.ccw) "ccw" else "cw" });
                std.debug.print("\n", .{});
            }
        }
    }
    o.run() catch |err| return refuse(refused, err);
    try expectWeighed(&o, own_area[0..n_inputs], perimeter[0..n_inputs]);
    var inputs: [MAX_INPUTS][]const overlay_mod.InputEdge = undefined;
    for (given[0..n_inputs], inputs[0..n_inputs]) |g, *i| i.* = g.items;
    try expectLabels(&o, inputs[0..n_inputs]);
    try expectArrangementMovedWhole(source, inputs[0..n_inputs]);
    return .checked;
}

/// The arrangement again under one drawn rigid move (a turn about z, then a shift near or
/// far out): planar, labelled and weighed as the arrangement is. Its counts are not
/// compared: a tangency is decided exactly (D26), and the move's rounding turns a touch
/// into a crossing whose two points are √(2rδ) apart, 3e-5 for δ = 1e-10, past the zone
/// (the fuzzer, 2026-11-14: 80 vertices, 82 moved). A refusal of the moved arrangement is
/// clean (a coordinate past the welder's grid).
fn expectArrangementMovedWhole(source: anytype, inputs: []const []const overlay_mod.InputEdge) !void {
    const angle = TURNS[source.index(TURNS.len)];
    const shift = MOVE_SHIFTS_2D[source.index(MOVE_SHIFTS_2D.len)];
    errdefer std.debug.print("moved whole: turned {d} about z, shifted ({d}, {d})\n", .{ angle, shift[0], shift[1] });
    const turn: Vec2 = .{ @cos(angle), @sin(angle) };
    var moved = overlay_mod.Overlay.init(talloc.allocator(), tol);
    defer moved.deinit();
    var own_area: [MAX_INPUTS]f64 = @splat(0);
    var perimeter: [MAX_INPUTS]f64 = @splat(0);
    var given: [MAX_INPUTS]std.ArrayList(overlay_mod.InputEdge) = @splat(.empty);
    defer for (&given) |*g| g.deinit(talloc.allocator());
    for (inputs, 0..) |edges_k, k| {
        _ = moved.addInput() catch |err| return refusedMove(err);
        for (edges_k) |e| {
            var m: overlay_mod.InputEdge = .{ .a = movedPoint(e.a, turn, shift), .b = movedPoint(e.b, turn, shift) };
            if (e.arc) |arc| m.arc = .{ .c = movedPoint(arc.c, turn, shift), .r = arc.r, .ccw = arc.ccw };
            moved.addEdge(m) catch |err| return refusedMove(err);
            try given[k].append(talloc.allocator(), m);
            own_area[k] += greenTerm(m, given[k].items[0].a) / 2;
            perimeter[k] += edgeLength(m);
        }
    }
    moved.run() catch |err| return refusedMove(err);
    try expectWeighed(&moved, own_area[0..inputs.len], perimeter[0..inputs.len]);
    var moved_inputs: [MAX_INPUTS][]const overlay_mod.InputEdge = undefined;
    for (given[0..inputs.len], moved_inputs[0..inputs.len]) |g, *i| i.* = g.items;
    try expectLabels(&moved, moved_inputs[0..inputs.len]);
}

/// `p` turned about the origin by the angle whose cosine and sine are `turn`, then shifted.
fn movedPoint(p: Vec2, turn: Vec2, shift: Vec2) Vec2 {
    return .{ turn[0] * p[0] - turn[1] * p[1] + shift[0], turn[1] * p[0] + turn[0] * p[1] + shift[1] };
}

/// The overlay's labels against a count of their own: at a point inside each face (just
/// left of the middle of its outer cycle's longest piece, kept when the face's own cycles
/// cross a ray from it an odd number of times, so it is inside the face and off every
/// other edge by more than the welding), each input's edges as given cross the ray an odd
/// number of times exactly when the face's winding of that input is odd. A cycle nested in
/// the wrong face has its region labelled from that face: the count disagrees there. (The
/// areas' identity, `expectWeighed`, cannot see it: the misnested cycle's area moves into
/// the face it was wrongly left out of, by the winding it lost.) Every crossing is the
/// exact one (`overlay.arcCrossings`, `orient2d`).
fn expectLabels(o: *const overlay_mod.Overlay, inputs: []const []const overlay_mod.InputEdge) !void {
    var face_edges: std.ArrayList(overlay_mod.InputEdge) = .empty;
    defer face_edges.deinit(talloc.allocator());
    for (o.faces.items, 0..) |f, fi| {
        // The face's cycles as edges, and its outer cycle's longest piece
        face_edges.clearRetainingCapacity();
        var longest: ?overlay_mod.InputEdge = null;
        var longest_length: f64 = 0;
        for (o.halvesOf(f.outer)) |h| {
            const e = halfEdge(o, h);
            try face_edges.append(talloc.allocator(), e);
            const length = edgeLength(e);
            if (length > longest_length) {
                longest_length = length;
                longest = e;
            }
        }
        for (o.holesOf(@intCast(fi))) |hole| for (o.halvesOf(hole)) |h| try face_edges.append(talloc.allocator(), halfEdge(o, h));
        const along = longest orelse continue;
        if (longest_length < LABEL_PROBE_MIN * tol.zone) continue;
        const p = leftOfMiddle(along, @max(LABEL_PROBE_SHARE * longest_length, LABEL_PROBE_MIN * tol.zone));
        if (!crossesOddly(face_edges.items, p)) continue;
        // Off every edge of the face by more than the welding moved any (a thin face's other
        // side can be nearer than its longest piece)
        var clear = true;
        for (face_edges.items) |e| clear = clear and distanceTo(e, p) > LABEL_PROBE_CLEAR * tol.zone;
        if (!clear) continue;
        for (inputs, 0..) |edges_k, k| {
            errdefer std.debug.print("face {d} at ({d}, {d}): input {d} labelled {d}\n", .{ fi, p[0], p[1], k, o.windingOf(@intCast(fi), @intCast(k)) });
            try testing.expectEqual(@mod(o.windingOf(@intCast(fi), @intCast(k)), 2) == 1, crossesOddly(edges_k, p));
        }
    }
}

/// The distance from `p` to edge `e`: to the nearest point of its line segment or its arc
/// (by the arc's turn about its centre, else its nearer end).
fn distanceTo(e: overlay_mod.InputEdge, p: Vec2) f64 {
    if (e.arc) |arc| {
        const to_ends = @min(vec.distance2(p, e.a), vec.distance2(p, e.b));
        const turn = overlay_mod.arcSweep(e.a, e.b, arc);
        const start = trig.atan2(e.a[1] - arc.c[1], e.a[0] - arc.c[0]);
        const at = trig.atan2(p[1] - arc.c[1], p[0] - arc.c[0]);
        const along = @mod(if (arc.ccw) at - start else start - at, 2 * std.math.pi);
        if (along > turn) return to_ends;
        return @min(to_ends, @abs(vec.distance2(p, arc.c) - arc.r));
    }
    const d = vec.sub2(e.b, e.a);
    const length_sq = vec.dot2(d, d);
    if (length_sq == 0) return vec.distance2(p, e.a);
    const t = std.math.clamp(vec.dot2(vec.sub2(p, e.a), d) / length_sq, 0, 1);
    return vec.distance2(p, vec.add2(e.a, vec.scale2(d, t)));
}

/// Half-edge `h` of the overlay as an edge from its origin to its target.
fn halfEdge(o: *const overlay_mod.Overlay, h: u32) overlay_mod.InputEdge {
    return .{ .a = o.point(o.origin(h)), .b = o.point(o.target(h)), .arc = o.arcOf(h) };
}

/// A point `d` to the left of the middle of edge `e`: its region's side.
fn leftOfMiddle(e: overlay_mod.InputEdge, d: f64) Vec2 {
    if (e.arc) |arc| {
        const start = trig.atan2(e.a[1] - arc.c[1], e.a[0] - arc.c[0]);
        const half = overlay_mod.arcSweep(e.a, e.b, arc) / 2;
        const angle = if (arc.ccw) start + half else start - half;
        const radial: Vec2 = .{ @cos(angle), @sin(angle) };
        // Left of a counter-clockwise arc is toward its centre
        const r = if (arc.ccw) arc.r - d else arc.r + d;
        return vec.add2(arc.c, vec.scale2(radial, r));
    }
    const mid = vec.scale2(vec.add2(e.a, e.b), 0.5);
    const dir = vec.normalized2(vec.sub2(e.b, e.a)) orelse return mid;
    return vec.add2(mid, vec.scale2(vec.perp2(dir), d));
}

/// Whether the ray from `p` to +x crosses `edges` an odd number of times, each crossing
/// told exactly: an arc by its y-monotone pieces (`overlay.arcCrossings`), a line by the
/// half-open rule and `orient2d`.
fn crossesOddly(cycle_edges: []const overlay_mod.InputEdge, p: Vec2) bool {
    var odd = false;
    for (cycle_edges) |e| {
        if (e.arc) |arc| {
            if (overlay_mod.arcCrossings(e.a, e.b, arc, p)) odd = !odd;
            continue;
        }
        if ((e.a[1] > p[1]) == (e.b[1] > p[1])) continue;
        const side = predicates.orient2d(e.a, e.b, p);
        if ((side > 0) == (e.b[1] > e.a[1])) odd = !odd;
    }
    return odd;
}

/// The overlay's oracle: the arrangement is planar (`expectPlanar`), and for each input k
/// the sum over faces of winding_k × area is `own_area[k]`, the signed area its edges
/// enclose, within the welding along its `perimeter[k]`.
fn expectWeighed(o: *const overlay_mod.Overlay, own_area: []const f64, perimeter: []const f64) !void {
    try @import("sketch/overlay_test.zig").expectPlanar(o);
    for (own_area, perimeter, 0..) |own, length, k| {
        var weighed: f64 = 0;
        for (o.faces.items, 0..) |f, fi| {
            var area = o.cycles.items[f.outer].area;
            for (o.holesOf(@intCast(fi))) |h| area += o.cycles.items[h].area;
            weighed += @as(f64, @floatFromInt(o.windingOf(@intCast(fi), @intCast(k)))) * area;
        }
        errdefer std.debug.print("input {d}: its area {d}, the faces' windings weigh {d}\n", .{ k, own, weighed });
        try testing.expectApproxEqAbs(own, weighed, 2 * tol.zone * length + WINDING_CLOSE * @max(@abs(own), 1));
    }
}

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

/// One closed ring of an arrangement into `out`: a circle as two or four arcs about a fine-
/// grid point, or a polygon of fine-grid points whose edges are lines or, one in
/// `ARC_ONE_IN`, arcs; zero-length edges left out. Returns how many edges.
fn arrangementRing(source: anytype, out: *[MAX_POINTS]overlay_mod.InputEdge) !usize {
    if (source.valueRangeAtMost(u8, 0, 2) == 0) {
        const c = finePoint(source);
        const r = RADII[source.index(RADII.len)];
        const quarters: usize = if (source.valueRangeAtMost(u8, 0, 1) == 0) 2 else 4;
        const ccw = source.valueRangeAtMost(u8, 0, 1) == 1;
        var at: [4]Vec2 = undefined;
        for (0..quarters) |i| {
            const angle = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(quarters));
            at[i] = .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
        }
        for (0..quarters) |i| {
            const from = if (ccw) i else quarters - i;
            const to = if (ccw) i + 1 else quarters - i - 1;
            out[i] = .{ .a = at[from % quarters], .b = at[to % quarters], .arc = .{ .c = c, .r = r, .ccw = ccw } };
        }
        return quarters;
    }
    const n = source.valueRangeAtMost(u8, MIN_POINTS, MAX_POINTS);
    var points: [MAX_POINTS]Vec2 = undefined;
    for (points[0..n]) |*p| p.* = finePoint(source);
    var made: usize = 0;
    for (0..n) |i| {
        const a = points[i];
        const b = points[(i + 1) % n];
        const arc = source.valueRangeAtMost(u8, 1, ARC_ONE_IN) == 1;
        const bulge = BULGES[source.index(BULGES.len)];
        const ccw = source.valueRangeAtMost(u8, 0, 1) == 1;
        if (a[0] == b[0] and a[1] == b[1]) continue;
        out[made] = .{ .a = a, .b = b };
        if (arc) {
            const half = vec.scale2(vec.sub2(b, a), 0.5);
            const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
            out[made].arc = .{ .c = c, .r = vec.distance2(a, c), .ccw = ccw };
        }
        made += 1;
    }
    return made;
}

/// A point of the fine grid, one in `NUDGE_ONE_IN` moved a rounding off it in x.
fn finePoint(source: anytype) Vec2 {
    var p: Vec2 = .{ @as(f64, @floatFromInt(source.valueRangeAtMost(i32, 0, FINE_GRID))) / FINE_SCALE, @as(f64, @floatFromInt(source.valueRangeAtMost(i32, 0, FINE_GRID))) / FINE_SCALE };
    if (source.valueRangeAtMost(u8, 1, NUDGE_ONE_IN) == 1) p[0] = std.math.nextAfter(f64, p[0], std.math.inf(f64));
    return p;
}

/// Twice the edge's share of the area its cycles enclose (the overlay's `areaTerm` on an
/// input edge): the chord's cross product about `from`, a point of its input (summed over
/// closed rings, the same about any point; about a near one, rounded as little), plus an
/// arc's segment by its turn.
fn greenTerm(e: overlay_mod.InputEdge, from: Vec2) f64 {
    var twice = overlay_mod.chordTerm(e.a, e.b, from);
    if (e.arc) |arc| {
        const theta = overlay_mod.arcSweep(e.a, e.b, arc);
        const segment = arc.r * arc.r * (theta - @sin(theta));
        twice += if (arc.ccw) segment else -segment;
    }
    return twice;
}

fn edgeLength(e: overlay_mod.InputEdge) f64 {
    if (e.arc) |arc| return arc.r * overlay_mod.arcSweep(e.a, e.b, arc);
    return vec.distance2(e.a, e.b);
}

/// The Smith's two draws the chains use, from a random generator: what the plain run
/// drives the chains with (the fuzzer drives them with its Smith).
const RandomSource = struct {
    random: std.Random,

    fn valueRangeAtMost(self: *RandomSource, comptime T: type, at_least: T, at_most: T) T {
        return self.random.intRangeAtMost(T, at_least, at_most);
    }

    fn index(self: *RandomSource, len: usize) usize {
        return self.random.uintLessThan(usize, len);
    }
};

/// What a chain did, for the report of a failure.
const Log = struct {
    text: std.ArrayList(u8) = .empty,

    fn add(self: *Log, comptime fmt: []const u8, args: anytype) !void {
        try self.text.print(talloc.allocator(), fmt, args);
    }
};

const Op = enum { boolean, offset, hull, extrude, queries };

fn runChain(smith: anytype, tally: ?*RefusalTally) !Outcome {
    var log: Log = .{};
    defer log.text.deinit(talloc.allocator());
    errdefer std.debug.print("the chain that failed:\n{s}", .{log.text.items});
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    defer if (tally) |t| t.add(&diag);

    var current = (try sheet(smith, &log, &diag)) orelse return .refused;
    defer current.deinit();
    try expectSound(&current, &diag);
    // The chain's first sheet and the steps that made the next, for the chain moved whole
    var first = try current.clone(talloc.allocator());
    defer first.deinit();
    var steps: std.ArrayList(SheetStep) = .empty;
    defer {
        for (steps.items) |*step| switch (step.*) {
            .boolean => |*s| s.other.deinit(),
            else => {},
        };
        steps.deinit(talloc.allocator());
    }

    const ops = smith.valueRangeAtMost(u8, 0, MAX_OPS);
    for (0..ops) |_| {
        switch (pick(Op, smith)) {
            .boolean => {
                var other = (try sheet(smith, &log, &diag)) orelse continue;
                defer other.deinit();
                const op = pick(boolean.Op, smith);
                try log.add("  {s}\n", .{@tagName(op)});
                try expectAreaIdentities(&current, &other, &diag);
                var result = boolean.boolean(talloc.allocator(), &.{ &current, &other }, op, .{}, &diag) catch |err| return clean(err);
                errdefer result.deinit();
                try expectSound(&result, &diag);
                var kept = try other.clone(talloc.allocator());
                steps.append(talloc.allocator(), .{ .boolean = .{ .other = kept, .op = op } }) catch |err| {
                    kept.deinit();
                    return err;
                };
                current.deinit();
                current = result;
            },
            .offset => {
                const extreme = smith.valueRangeAtMost(u8, 1, EXTREME_ONE_IN) == 1;
                const delta = if (extreme) EXTREMES[smith.index(EXTREMES.len)] else @as(f64, @floatFromInt(smith.valueRangeAtMost(i32, -OFFSET_STEPS, OFFSET_STEPS))) * OFFSET_STEP;
                const join = pick(offset.Join, smith);
                const limit: f64 = if (extreme) EXTREMES[smith.index(EXTREMES.len)] else @floatFromInt(smith.valueRangeAtMost(u8, 2, 4));
                try log.add("  offset {d} {s} miter {d}\n", .{ delta, @tagName(join), limit });
                var result = offset.offset(talloc.allocator(), &current, delta, join, limit, .{}, &diag) catch |err| return clean(err);
                errdefer result.deinit();
                try expectSound(&result, &diag);
                // Shrunk, the sheet holds its result; grown, the result holds the sheet
                if (delta < 0) try expectWithin(&result, &current, &diag) else try expectWithin(&current, &result, &diag);
                try steps.append(talloc.allocator(), .{ .offset = .{ .delta = delta, .join = join, .limit = limit } });
                current.deinit();
                current = result;
            },
            .hull => {
                try log.add("  hull\n", .{});
                var result = hull.hull(talloc.allocator(), &.{&current}, .{}, &diag) catch |err| return clean(err);
                errdefer result.deinit();
                try expectSound(&result, &diag);
                // A hull holds its own vertices and is convex
                try testing.expect(try query.isConvex(&result, &diag));
                try steps.append(talloc.allocator(), .hull);
                current.deinit();
                current = result;
            },
            .extrude => {
                const height: f64 = @floatFromInt(smith.valueRangeAtMost(u8, 1, GRID));
                try log.add("  extrude {d}\n", .{height});
                try expectSolidMesh(&current, height, &diag);
            },
            .queries => {
                const p: Vec2 = .{ @floatFromInt(smith.valueRangeAtMost(i32, 0, GRID)), @floatFromInt(smith.valueRangeAtMost(i32, 0, GRID)) };
                try log.add("  queries at ({d}, {d})\n", .{ p[0], p[1] });
                _ = try query.contains(&current, p, tol.zone, &diag);
                _ = try query.isConvex(&current, &diag);
                var contours = try query.contours(talloc.allocator(), &current, .{}, &diag);
                defer contours.deinit(talloc.allocator());
                // One contour per loop; none for the empty sheet
                try testing.expectEqual(current.counts().loops, contours.count());
            },
        }
    }
    try expectSheetMovedWhole(smith, &log, &first, steps.items, &current, &diag);
    return .checked;
}

/// A step of a sketch chain that made its next sheet, for the chain moved whole.
const SheetStep = union(enum) {
    boolean: struct { other: Body, op: boolean.Op },
    offset: struct { delta: f64, join: offset.Join, limit: f64 },
    hull,
};

/// The chain again with its first sheet and every other operand under one drawn rigid
/// move (a turn about z, then a shift near or far out): every sheet on the way sound, and
/// the result's area the chain's to the welding's slack and the rounding where the move
/// took it. Its counts are not compared, unlike a solid chain's: an arc is split at its
/// circle's seam, to +x of its centre (D7), which a turn moves along the arc (the fuzzer,
/// 2026-11-14: a seam vertex the chain's result did not have), and a tangency is decided
/// exactly (D26; `expectArrangementMovedWhole`). A hull of a sheet with arcs ends the
/// check: it takes each arc's extreme points along the axes, which a turn moves (D24's
/// stand-in, refused by KupCAD as `curved_hull`; the fuzzer, 2026-11-14: 16.52 turned,
/// 17.19 not). A step the moved chain refuses is clean (D27: a distance near the tolerance
/// moves by a rounding, at most onto the refused side), and the chain's result moved alone
/// may be refused by the overlap rule so (`expectMovedSheet`); a failure is a find.
fn expectSheetMovedWhole(source: anytype, log: *Log, first: *const Body, steps: []const SheetStep, result: *const Body, diag: *Diagnostics) !void {
    const angle = TURNS[source.index(TURNS.len)];
    const shift = MOVE_SHIFTS_2D[source.index(MOVE_SHIFTS_2D.len)];
    try log.add("moved whole: turned {d} about z, shifted ({d}, {d})\n", .{ angle, shift[0], shift[1] });
    const move = Affine.translate(.{ shift[0], shift[1], 0 }).compose(&Affine.rotate(vec.Z3, angle));
    // The chain's result moved alone: sound, a clean refusal of the move, or the overlap
    // rule's refusal by design
    if (try resultMoved(result, &move, diag)) |moved_result| {
        var held = moved_result;
        defer held.deinit();
        errdefer std.debug.print("the chain's result, moved\n", .{});
        try expectMovedSheet(&held, diag);
    }
    var moved = transform.transform(talloc.allocator(), first, &move, .{}, diag) catch |err| return refusedMove(err);
    defer moved.deinit();
    try expectSound(&moved, diag);
    for (steps) |step| {
        if (step == .hull and hasArcs(&moved)) return;
        var next = switch (step) {
            .boolean => |s| made: {
                var other = transform.transform(talloc.allocator(), &s.other, &move, .{}, diag) catch |err| return refusedMove(err);
                defer other.deinit();
                break :made boolean.boolean(talloc.allocator(), &.{ &moved, &other }, s.op, .{}, diag);
            },
            .offset => |s| offset.offset(talloc.allocator(), &moved, s.delta, s.join, s.limit, .{}, diag),
            .hull => hull.hull(talloc.allocator(), &.{&moved}, .{}, diag),
        } catch |err| {
            _ = try clean(err);
            return;
        };
        defer next.deinit();
        try expectSound(&next, diag);
        std.mem.swap(Body, &moved, &next);
    }
    const a = (try mass.mass(result, .{}, diag)).area;
    const am = (try mass.mass(&moved, .{}, diag)).area;
    const close = try weldingSlack(result, diag) + IDENTITY_CLOSE * @max(a, 1) + try moveRounding(result, vec.length2(shift), diag);
    errdefer std.debug.print("moved whole: area {d}; the chain's: {d}\n", .{ am, a });
    try testing.expectApproxEqAbs(a, am, close);
}

/// Whether any edge of the sheet is an arc.
fn hasArcs(body: *const Body) bool {
    for (body.edges.items) |e| {
        if (!e.flags.tombstone and body.geometry.curve(e.curve) == .circle) return true;
    }
    return false;
}

/// What a sheet's area may move by under a rigid move by `distance`: each vertex by
/// `MOVE_ROUNDING_ULPS` of where it went (its box's reach plus the distance), along the
/// perimeter; nothing for the empty sheet.
fn moveRounding(body: *const Body, distance: f64, diag: *Diagnostics) !f64 {
    if (body.counts().faces == 0) return 0;
    const box = try bbox.bodyBounds(body);
    const reach = @max(vec.length(box.min), vec.length(box.max));
    return MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * (reach + distance) * try perimeterOf(body, diag);
}

/// One value of an enum, the Smith's choice.
fn pick(comptime T: type, smith: anytype) T {
    const values = std.enums.values(T);
    return values[smith.index(values.len)];
}

/// `clean`, the refusal's error kept for the tally.
fn refuse(refused: *?anyerror, err: anyerror) anyerror!Outcome {
    refused.* = err;
    return clean(err);
}

/// A clean error: the operation refused, saying what; never a crash. Out of memory is
/// the test harness's own.
fn clean(err: anyerror) anyerror!Outcome {
    if (err == error.OutOfMemory) return err;
    return .refused;
}

/// What a chain did: ran to its checks, or was refused somewhere on the way (a clean
/// error, which is no failure but checks nothing further).
const Outcome = enum { checked, refused };

/// The refusals of a plain run, by what refused (the research review's item 17): each
/// failure a run's diagnostics hold when it ends (the run refused, or a check of it skipped
/// on a clean refusal), by its code, once a run; the overlay's, which are errors with no
/// finding, by the error's name. A band or a rule grown too wide shows as one of them
/// taking more of the runs than `REFUSAL_SHARE_AT_MOST`.
const RefusalTally = struct {
    runs: usize = 0,
    codes: [std.enums.values(diagnostics.Code).len]usize = @splat(0),
    errors: [TALLIED_ERRORS]struct { name: []const u8 = "", count: usize = 0 } = @splat(.{}),

    /// A run ended refused as the generator drew it to be (a solid below the minimum
    /// feature size, refused as an operand): a run, its refusal no rule's spread.
    fn addExpected(self: *RefusalTally) void {
        self.runs += 1;
    }

    /// A run ended with `diag`'s findings: its failures' codes, each once.
    fn add(self: *RefusalTally, diag: *const Diagnostics) void {
        self.runs += 1;
        var seen: [std.enums.values(diagnostics.Code).len]bool = @splat(false);
        for (diag.findings.items) |f| {
            if (f.severity == .failure) seen[@backingInt(f.code)] = true;
        }
        for (seen, &self.codes) |s, *n| n.* += @intFromBool(s);
    }

    /// A run of the overlay ended: refused with `err`, or not (null).
    fn addError(self: *RefusalTally, err: ?anyerror) void {
        self.runs += 1;
        const e = err orelse return;
        const name = @errorName(e);
        for (&self.errors) |*slot| {
            if (slot.count > 0 and !std.mem.eql(u8, slot.name, name)) continue;
            slot.* = .{ .name = name, .count = slot.count + 1 };
            return;
        }
    }

    /// No refusal takes more than `REFUSAL_SHARE_AT_MOST` of the runs; each printed when
    /// one does.
    fn expectSpread(self: *const RefusalTally, what: []const u8) !void {
        if (self.spread()) return;
        std.debug.print("{s}, the refusals of {d} runs:\n", .{ what, self.runs });
        self.print();
        return error.RefusalsTooMany;
    }

    /// Whether no refusal takes more than `REFUSAL_SHARE_AT_MOST` of the runs.
    fn spread(self: *const RefusalTally) bool {
        var most: usize = 0;
        for (self.codes) |n| most = @max(most, n);
        for (self.errors) |slot| most = @max(most, slot.count);
        return @as(f64, @floatFromInt(most)) <= REFUSAL_SHARE_AT_MOST * @as(f64, @floatFromInt(self.runs));
    }

    fn print(self: *const RefusalTally) void {
        for (self.codes, 0..) |n, c| if (n > 0) std.debug.print("  {s}: {d}\n", .{ @tagName(@as(diagnostics.Code, @fromBackingInt(@intCast(c)))), n });
        for (self.errors) |slot| if (slot.count > 0) std.debug.print("  error.{s}: {d}\n", .{ slot.name, slot.count });
    }
};

/// A sheet from rings of grid points, some of their edges arcs, by the even-odd rule, or
/// null when the rings make no region (a clean refusal). The rings are logged, an arc as
/// its bulge after the point it leaves (`~0.5` or `~-1`, clockwise with a trailing `c`).
fn sheet(smith: anytype, log: *Log, diag: *Diagnostics) !?Body {
    const ring_count = smith.valueRangeAtMost(u8, 1, MAX_RINGS);
    var points: [MAX_POINTS]Vec2 = undefined;
    var ring_edges: [MAX_RINGS * MAX_POINTS]primitives.OutlineEdge = undefined;
    var rings: [MAX_RINGS][]const primitives.OutlineEdge = undefined;
    var used: usize = 0;
    try log.add("sheet of {d} rings:", .{ring_count});
    for (0..ring_count) |r| {
        const n = smith.valueRangeAtMost(u8, MIN_POINTS, MAX_POINTS);
        for (0..n) |k| {
            points[k] = .{ @floatFromInt(smith.valueRangeAtMost(i32, 0, GRID)), @floatFromInt(smith.valueRangeAtMost(i32, 0, GRID)) };
        }
        for (0..n) |k| {
            const a = points[k];
            const b = points[(k + 1) % n];
            var edge: primitives.OutlineEdge = .{ .a = a, .b = b };
            try log.add(" ({d}, {d})", .{ a[0], a[1] });
            if (smith.valueRangeAtMost(u8, 1, ARC_ONE_IN) == 1 and (a[0] != b[0] or a[1] != b[1])) {
                // The circle through both ends whose centre is a share of the half-chord
                // off the chord's middle, to the left when the bulge is positive
                const bulge = BULGES[smith.index(BULGES.len)];
                const ccw = smith.valueRangeAtMost(u8, 0, 1) == 1;
                const half = vec.scale2(vec.sub2(b, a), 0.5);
                const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
                edge.arc = .{ .c = c, .r = vec.distance2(a, c), .ccw = ccw };
                try log.add("~{d}{s}", .{ bulge, if (ccw) "" else "c" });
            }
            ring_edges[used + k] = edge;
        }
        rings[r] = ring_edges[used .. used + n];
        used += n;
        try log.add(";", .{});
    }
    try log.add("\n", .{});
    return primitives.outlines(talloc.allocator(), tol, rings[0..ring_count], diag) catch |err| {
        _ = try clean(err);
        return null;
    };
}

/// The sheet passes every rule of the checker and the overlap rule (sketch/overlap.zig),
/// and has an area unless it is the empty sheet (a boolean's empty result).
fn expectSound(body: *const Body, diag: *Diagnostics) !void {
    return expectSheet(body, false, diag);
}

/// A made sheet under a rigid move (`transform` made it): `expectSound`, or the overlap
/// rule's refusal by design. A distance at the tolerance moves by a rounding, at most onto
/// the refused side (D27: a point 3.95e-10 past the zone of a line, decided in place by a
/// band of 7.7e-14, read at the zone to rounding 3.6e6 out, where the band is 4.3e-8; find
/// ej, 2026-11-27), as the chain moved whole may be refused (`expectSheetMovedWhole`) and
/// a moved solid by its rules (`oracle.expectMovedSolid`, find do); the rule failing
/// (`NotValid`) is a find.
fn expectMovedSheet(body: *const Body, diag: *Diagnostics) !void {
    return expectSheet(body, true, diag);
}

fn expectSheet(body: *const Body, moved: bool, diag: *Diagnostics) !void {
    var report = try check.run(talloc.allocator(), body, .global);
    defer report.deinit(talloc.allocator());
    if (!report.ok()) {
        std.debug.print("the checker: {f}\n", .{report.first().?});
        return error.ResultNotValid;
    }
    // No two faces over one region (the rule the checker cannot run: it needs the overlay)
    overlap.check(talloc.allocator(), body, diag) catch |err| {
        if (moved) {
            if (oracle.clean(err)) |_| return else |_| {}
        }
        std.debug.print("the overlap rule: {f}\n", .{diag});
        return err;
    };
    const m = try mass.mass(body, .{}, diag);
    if (body.counts().faces == 0) {
        try testing.expectEqual(@as(f64, 0), m.area);
        return;
    }
    try testing.expect(m.area > 0);
    // Its triangulation covers its outline polygon exactly, and that polygon is within
    // the chords' sagitta areas of the exact area
    var mesh = try tessellate.tessellate(talloc.allocator(), body, .{}, .{}, diag);
    defer mesh.deinit(talloc.allocator());
    var covered: f64 = 0;
    for (mesh.triangles) |t| {
        const a = mesh.positions[t[0]];
        const b = mesh.positions[t[1]];
        const c = mesh.positions[t[2]];
        covered += vec.cross(vec.sub(b, a), vec.sub(c, a))[2] / 2;
    }
    var outline = try query.contours(talloc.allocator(), body, .{}, diag);
    defer outline.deinit(talloc.allocator());
    var polygon_area: f64 = 0;
    var perimeter: f64 = 0;
    for (0..outline.count()) |i| {
        const contour = outline.contour(i);
        polygon_area += @import("math/area.zig").ofRing(contour).value;
        for (contour, 0..) |p, k| perimeter += vec.distance2(p, contour[(k + 1) % contour.len]);
    }
    // The mesh may have refined an arc's chords where they would cross a neighbour, so it
    // is held to the exact area within the chords' bound, as the outline is; and a
    // vertex sits within the zone of its edges' curves (welded), which moves the outline
    // by up to the zone along the perimeter: the sheet's own, a section of a solid at a
    // plate's zone 1e-4 (a sketch chain's is 1e-5)
    const bound = try chordBound(body, diag) + body.tol.zone * perimeter + AREA_CLOSE * @max(m.area, 1);
    errdefer {
        std.debug.print("exact {d} covered {d} outline {d} bound {d}; faces:", .{ m.area, covered, polygon_area, bound });
        for (mesh.faces) |range| std.debug.print(" {s}", .{@tagName(range.status)});
        std.debug.print("\n{f}\n", .{diag});
    }
    try testing.expect(@abs(m.area - covered) <= bound);
    try testing.expect(@abs(m.area - polygon_area) <= bound);
    for (mesh.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
}

/// The sheet extruded by `height` is a solid that passes the checker and the overlap rules
/// (query/overlap.zig), whose mesh is closed (every directed edge
/// once each way), has no degenerate triangle, every face meshed, and whose volume is the
/// exact one within the chords' share (the sides' quads run between the caps' chords); a
/// refusal of the extrusion is clean.
fn expectSolidMesh(sheet_body: *const Body, height: f64, diag: *Diagnostics) !void {
    var solid = sweep.extrude(talloc.allocator(), sheet_body, .{ 0, 0, height }, .{}, diag) catch |err| {
        _ = try clean(err);
        return;
    };
    defer solid.deinit();
    var report = try check.run(talloc.allocator(), &solid, .global);
    defer report.deinit(talloc.allocator());
    if (!report.ok()) {
        std.debug.print("the checker on the extrusion: {f}\n", .{report.first().?});
        return error.ResultNotValid;
    }
    // Its faces meet only on their boundaries and its solids lie apart (the planar pairs:
    // curved ones are M5's)
    solid_overlap.check(talloc.allocator(), &solid, .{}, diag) catch |err| {
        std.debug.print("the overlap rules on the extrusion: {f}\n", .{diag});
        return err;
    };
    var mesh = try tessellate.tessellate(talloc.allocator(), &solid, .{}, .{}, diag);
    defer mesh.deinit(talloc.allocator());
    errdefer {
        std.debug.print("the solid's mesh: {d} vertices, {d} triangles; faces:", .{ mesh.positions.len, mesh.triangles.len });
        for (mesh.faces) |range| std.debug.print(" {s}", .{@tagName(range.status)});
        std.debug.print("\n{f}\n", .{diag});
    }
    for (mesh.faces) |range| try testing.expectEqual(tessellate.Status.ok, range.status);
    // Graded in the checker's words (mesh/validate.zig) against the solid's shells: every
    // shell closed; where solids touch (regions of the sheet touching at a corner make
    // solids touching along an edge) the mesh closed with no singular vertex, a vertex
    // there a mesh vertex for each solid (3MF judges by indices); one solid touching
    // itself (a sheet's slit, or a ring through a point twice, extruded) the sweep refuses,
    // `pinched`, as the boolean does; and every mesh is watertight, each directed side
    // matched by as many reverses, with nothing degenerate
    const verdict = try validate.grade(talloc.allocator(), mesh.triangles, mesh.positions.len);
    try testing.expectEqual(@as(u32, 0), verdict.degenerate_triangles);
    var body_singular = false;
    for (report.shells.items) |sg| {
        try testing.expectEqual(condition.Condition.closed, sg.grade.condition);
        body_singular = body_singular or sg.grade.singular_vertices > 0;
    }
    errdefer std.debug.print("mesh {s}, {d} singular; body singular {}\n", .{ verdict.grade.condition.word(), verdict.grade.singular_vertices, body_singular });
    // A sliver no resolution the tessellator uses resolves (a face still reporting a
    // pruned spike) encloses nothing in the mesh: its sides may coincide there
    var sliver = false;
    for (mesh.faces) |range| sliver = sliver or range.spikes_pruned;
    // Watertight still, checked below
    if (!sliver) try testing.expect(verdict.grade.isManifoldClosed());
    var sides: std.AutoHashMapUnmanaged([2]u32, i32) = .empty;
    defer sides.deinit(talloc.allocator());
    for (mesh.triangles) |t| for (0..3) |k| {
        const a = t[k];
        const b = t[(k + 1) % 3];
        const entry = try sides.getOrPut(talloc.allocator(), .{ @min(a, b), @max(a, b) });
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += if (a < b) 1 else -1;
    };
    var balance = sides.valueIterator();
    while (balance.next()) |count| try testing.expectEqual(@as(i32, 0), count.*);
    var volume: f64 = 0;
    for (mesh.triangles) |t| {
        const a = mesh.positions[t[0]];
        const b = mesh.positions[t[1]];
        const c = mesh.positions[t[2]];
        try testing.expect(vec.lengthSq(vec.cross(vec.sub(b, a), vec.sub(c, a))) > 0);
        volume += vec.dot(a, vec.cross(b, c)) / 6;
    }
    // The exact volume within the chords' share (the mesh may have refined an arc's
    // chords where they would cross a neighbour, so it is held to the base grid's bound)
    // and the welded vertices' slack, as the sheet's area is (expectSound)
    const exact = (try mass.mass(&solid, .{}, diag)).volume;
    const bound = (try chordBound(sheet_body, diag) + try weldingSlack(sheet_body, diag) + AREA_CLOSE * @max(exact / height, 1)) * height;
    try testing.expectApproxEqAbs(exact, volume, bound);
    try expectQueries(&solid, height, diag);
    try expectSlices(&solid, sheet_body, height, diag);
}

/// The extruded solid's plane sections: at its bottom (the solid just above the plane) and
/// at a height off the grid, the sheet itself, each within the other; at its top, nothing;
/// and the solid turned a right angle about x (its sides lying, its arcs' cylinders cut in
/// lines) at a height off the grid, whose section holds a point exactly when the solid
/// holds the point at that height (off the boundary). A refusal of a section is clean.
fn expectSlices(solid: *const Body, sheet_body: *const Body, height: f64, diag: *Diagnostics) !void {
    const a_sheet = (try mass.mass(sheet_body, .{}, diag)).area;
    for ([_]f64{ 0, height * oracle.SLICE_AT, height }) |z| {
        var cut = section.slice(talloc.allocator(), solid, z, .{}, diag) catch |err| {
            try oracle.clean(err);
            continue;
        };
        defer cut.deinit();
        errdefer std.debug.print("the section at {d}\n", .{z});
        try expectSound(&cut, diag);
        if (z == height) {
            try testing.expectEqual(@as(usize, 0), cut.counts().faces);
            continue;
        }
        const a_cut = (try mass.mass(&cut, .{}, diag)).area;
        try testing.expectApproxEqAbs(a_sheet, a_cut, try weldingSlack(sheet_body, diag) + AREA_CLOSE * @max(a_sheet, 1));
        try expectWithin(&cut, sheet_body, diag);
        try expectWithin(sheet_body, &cut, diag);
    }
    var lying = transform.transform(talloc.allocator(), solid, &Affine.rotate(vec.X3, std.math.pi / 2.0), .{}, diag) catch |err| {
        _ = try clean(err);
        return;
    };
    defer lying.deinit();
    errdefer std.debug.print("the solid turned about x\n", .{});
    try expectSliced(&lying, diag);
}

/// The solid's plane section at a height off the grid (`SLICE_AT` of its box): a sound
/// sheet that holds a point exactly when the solid holds the point at that height (off
/// the boundary, or where the solid knows a face only so far, `oracle.knownNear`). A
/// refusal of the section or a classification by design is clean (`oracle.clean`, a case
/// left for M5 `NotImplemented` among them); the general path failing (`NotValid`,
/// `IntersectionFailed`) is a find, for a solid with curved faces too: taken as clean
/// there, a section left open, refused `loop_not_closed`, passed (the locus session's find
/// ho, an extruded sheet turned about x). Nothing for the empty solid.
fn expectSliced(solid: *const Body, diag: *Diagnostics) !void {
    if (solid.isEmpty()) return;
    var index = try solid_query.FaceIndex.build(talloc.allocator(), solid, diag);
    defer index.deinit(talloc.allocator());
    const z = index.box.min[2] + oracle.SLICE_AT * index.box.size()[2];
    var cut = section.slice(talloc.allocator(), solid, z, .{}, diag) catch |err| return oracle.clean(err);
    defer cut.deinit();
    errdefer std.debug.print("the section at {d}\n", .{z});
    try expectSound(&cut, diag);
    try oracle.expectSliceHolds(solid, &index, &cut, z, diag);
}

/// Rays across the solid (vertical ones over a skewed grid, horizontal ones at mid
/// height), each from outside: their crossings, in order, keep the running count of
/// entries less exits at 0 or 1 and end at 0 (a manifold solid is entered before it is
/// left), and at the ray's midpoint the count is the midpoint's containment (when the
/// midpoint is off the boundary); a refusal of a classification is clean.
fn expectQueries(solid: *const Body, height: f64, diag: *Diagnostics) !void {
    var index = try solid_query.FaceIndex.build(talloc.allocator(), solid, diag);
    defer index.deinit(talloc.allocator());
    // Over the solid's own box (a hull's or an offset's arcs reach past the grid), from
    // outside it to outside it
    const box = index.box;
    const span = box.size();
    var rays: [2 * QUERY_RAYS]struct { o: vec.Vec3, e: vec.Vec3 } = undefined;
    for (0..QUERY_RAYS) |i| {
        const k: f64 = @floatFromInt(i);
        const x = box.min[0] + (k + 0.37) / QUERY_RAYS * span[0];
        const y = box.min[1] + (k * 0.61 + 0.29) / QUERY_RAYS * span[1];
        rays[i] = .{ .o = .{ x, y, -1 }, .e = .{ x, y, height + 1 } };
        rays[QUERY_RAYS + i] = .{ .o = .{ box.min[0] - 1, y, height * 0.43 }, .e = .{ box.max[0] + 1, y + 0.17, height * 0.43 } };
    }
    for (rays) |ray| {
        const hits = solid_query.raycast.cast(talloc.allocator(), solid, &index, ray.o, ray.e, .{}, diag) catch |err| {
            _ = try clean(err);
            continue;
        };
        defer talloc.allocator().free(hits);
        errdefer {
            std.debug.print("ray {any} → {any}:", .{ ray.o, ray.e });
            for (hits) |h| std.debug.print(" ({d}, {d})", .{ h.t, h.crossing });
            std.debug.print("\n", .{});
        }
        const mid_t = vec.distance(ray.o, ray.e) / 2;
        var count: i32 = 0;
        var at_mid: ?i32 = null;
        for (hits) |h| {
            if (at_mid == null and h.t > mid_t) at_mid = count;
            count += h.crossing;
            try testing.expect(count == 0 or count == 1);
        }
        try testing.expectEqual(@as(i32, 0), count);
        const mid = vec.lerp(ray.o, ray.e, 0.5);
        const place = solid_query.point_in_body.classify(talloc.allocator(), solid, &index, mid, .{}, diag) catch |err| {
            _ = try clean(err);
            continue;
        };
        if (place == .boundary) continue;
        try testing.expectEqual(@as(i32, @intFromBool(place == .inside)), at_mid orelse 0);
    }
}

/// The area the chords of the body's arcs can miss: each arc's segments times the
/// sagitta area of one segment of its circle's grid, `½ r² (θ − sin θ)`.
fn chordBound(body: *const Body, diag: *Diagnostics) !f64 {
    const resolution: tolerance.Resolution = .{};
    var edge_points = try edges.discretize(talloc.allocator(), body, resolution, diag);
    defer edge_points.deinit(talloc.allocator());
    var bound: f64 = 0;
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone) continue;
        const circle = switch (body.geometry.curve(e.curve)) {
            .circle => |c| c,
            else => continue,
        };
        const theta = 2 * std.math.pi / @as(f64, @floatFromInt(resolution.segmentsFor(circle.r)));
        const segments: f64 = @floatFromInt(edge_points.of(.of(i)).len - 1);
        bound += segments * 0.5 * circle.r * circle.r * (theta - @sin(theta));
    }
    return bound;
}

/// `inner` lies within `outer`: A(inner ∩ outer) = A(inner) (a refusal of the
/// intersection is a clean error, not a failure).
fn expectWithin(inner: *const Body, outer: *const Body, diag: *Diagnostics) !void {
    var both = boolean.boolean(talloc.allocator(), &.{ inner, outer }, .intersection, .{}, diag) catch |err| {
        _ = try clean(err);
        return;
    };
    defer both.deinit();
    const a_inner = (try mass.mass(inner, .{}, diag)).area;
    const a_both = (try mass.mass(&both, .{}, diag)).area;
    try testing.expectApproxEqAbs(a_inner, a_both, try weldingSlack(inner, diag) + try weldingSlack(outer, diag) + IDENTITY_CLOSE * @max(a_inner, 1));
}

/// How much a sheet's area may move when an overlay welds its vertices and arcs: the zone
/// along its perimeter.
fn weldingSlack(body: *const Body, diag: *Diagnostics) !f64 {
    return tol.zone * try perimeterOf(body, diag);
}

/// A sheet's perimeter, chorded at the default resolution (a fair measure of it).
fn perimeterOf(body: *const Body, diag: *Diagnostics) !f64 {
    var outline = try query.contours(talloc.allocator(), body, .{}, diag);
    defer outline.deinit(talloc.allocator());
    var perimeter: f64 = 0;
    for (0..outline.count()) |i| {
        const contour = outline.contour(i);
        for (contour, 0..) |p, k| perimeter += vec.distance2(p, contour[(k + 1) % contour.len]);
    }
    return perimeter;
}

/// A(P ∪ Q) + A(P ∩ Q) = A(P) + A(Q) and A(P − Q) = A(P) − A(P ∩ Q), where every one of the
/// four booleans has a result (a refusal of any of them is a clean error, not a failure).
fn expectAreaIdentities(p: *const Body, q: *const Body, diag: *Diagnostics) !void {
    const ap = (try mass.mass(p, .{}, diag)).area;
    const aq = (try mass.mass(q, .{}, diag)).area;
    var results: [3]?Body = .{ null, null, null };
    defer for (&results) |*r| if (r.*) |*b| b.deinit();
    const ops = [_]boolean.Op{ .@"union", .intersection, .difference };
    var areas: [3]f64 = undefined;
    for (ops, 0..) |op, i| {
        results[i] = boolean.boolean(talloc.allocator(), &.{ p, q }, op, .{}, diag) catch |err| {
            _ = try clean(err);
            return;
        };
        areas[i] = (try mass.mass(&results[i].?, .{}, diag)).area;
    }
    const slack = try weldingSlack(p, diag) + try weldingSlack(q, diag) + IDENTITY_CLOSE * @max(ap + aq, 1);
    try testing.expectApproxEqAbs(ap + aq, areas[0] + areas[1], slack);
    try testing.expectApproxEqAbs(ap - areas[1], areas[2], slack);
}

test "Fuzz chords: generated free-form curves on a plain test run are certified or refused, the 2026-11-12 find included" {
    talloc.begin();
    defer talloc.end();
    // A rational cubic whose weights run from 2.8e-3 to 4.6e3: its hull certified a span
    // 6e-12 short of where the curve reached, by rounding; the certificate now leaves room
    // for the curve's own rounding, so such a curve's edge is refused
    const knots = [_]f64{ 0, 0, 0, 0, 0.2, 0.4, 0.6, 0.8, 1, 1, 1, 1 };
    const points = [_]vec.Vec4{
        .{ -3.4e-2, 5.33e3, -5.8e3, 42.4 },      .{ 1.81, -0.978, -6.02e-2, 2.86e3 }, .{ 8.4e-3, -9.74e3, -4.2e3, 0.683 },
        .{ -6.45e-3, -0.216, 5.36e-2, 3.98e-2 }, .{ 0.993, 0.291, 4.94e-2, 7.45e-3 }, .{ -8.53, -6.83, -268, 4.57e3 },
        .{ -4.17e-3, 21.3, 5.48, 2.81e-3 },      .{ -0.451, 0.936, 51.2, 0.903 },
    };
    const curve: curves.Curve = .{ .nurbs = .{ .degree = 3, .knots = &knots, .points = &points } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var out: std.ArrayList(f64) = .empty;
    defer out.deinit(talloc.allocator());
    try testing.expectError(error.LimitExceeded, chords.sampleParams(talloc.allocator(), curve, 0.13, 1, .{ .segments = 179 }, &out, &diag, .none));
    // And many generated curves, each certified to the dense check or refused
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED);
    var source: RandomSource = .{ .random = prng.random() };
    for (0..PLAIN_RUN_CURVES) |_| try checkFreeFormChords(&source);
}

// --- booleans of solids (M4) ---

/// The coarse grid solids are placed on: integers in [0, SOLID_GRID], so faces coincide,
/// edges overlap and corners touch often (research/solidcraft.md §1).
const SOLID_GRID: i32 = 4;
/// Steps of a solid chain at most; a step is a boolean (all three, for the identities) or
/// a cut by a plane.
const MAX_SOLID_OPS = 3;
/// A hull's points, at least and at most.
const MIN_HULL_POINTS = 4;
const MAX_HULL_POINTS = 8;
/// A chain stops once its solid has this many faces: the work of every step is bounded.
const SOLID_FACES_AT_MOST = 300;
/// The turns a placement takes (radians): the grid's own, half of one, and one off it;
/// then at the tolerance (the research review's item 16): the turn whose `1 − cos` is the
/// angular tolerance, and that turn less and more D27's band (64 ulps of `1 − cos`, the
/// angle's rounding there), and turns of 1e-6 and 1e-9, far within it.
const TURNS = [_]f64{ std.math.pi / 2.0, std.math.pi, std.math.pi / 4.0, 0.3, TURN_AT_ANGLE, TURN_AT_ANGLE - TURN_BAND, TURN_AT_ANGLE + TURN_BAND, 1e-6, 1e-9 };
const TURN_AT_ANGLE: f64 = std.math.acos(1.0 - tol.angle);
const TURN_BAND: f64 = canonical.AT_TOLERANCE_ULPS * std.math.floatEps(f64) / @sin(TURN_AT_ANGLE);
/// The moves at the tolerance a placement draws past its half-steps, either way, in the
/// merged tolerance of the solid and the chain's (the research review's item 16): a
/// quarter and a half of the intersection tolerance (within the zone), the intersection
/// tolerance itself, it less and more D27's band, and a hundred times it.
const NEAR_MOVES = [_]NearMove{ .{ .xsect = 0.25 }, .{ .xsect = 0.5 }, .{ .xsect = 1 }, .{ .xsect = 1, .bands = -1 }, .{ .xsect = 1, .bands = 1 }, .{ .xsect = 100 } };
/// The half-steps a placement moves by, either way.
const HALF_STEPS = 2;
const TURN_AXES = [_]vec.Vec3{ vec.X3, vec.Y3, vec.Z3, .{ 1, 2, 3 } };
/// A scale per axis.
const SCALES = [_]f64{ 0.5, 1, 2 };
/// Chains of a plain test run, and how many must reach their checks.
const PLAIN_RUN_SOLIDS = 40;
/// The shifts a chain is moved whole by, after a turn from `TURNS` about one of
/// `TURN_AXES`: near, and far out (coordinates of 1e5, where one's ulp is 1.5e-11).
const MOVE_SHIFTS = [_]vec.Vec3{ .{ 0.5, -1, 2 }, .{ 1e3, -2e3, 500 }, .{ 1e5, -2e5, 3e5 } };
/// How much a plate is stretched across (x and y, about the grid's middle): 4 to 200 wide,
/// at KupCAD's zone by size 1e-4 where the other solids' is 1e-5 or 1e-6.
const PLATE_STRETCH: f64 = 50;
/// The gap a solid with a gap of its own keeps between two of its features, in its own
/// intersection tolerances (research/consistent-tolerances.md, T2): past the tolerance, so
/// the solid is valid. The first three are within twice it, a probe at the gap's middle
/// within the boolean's reach of both sides: below the boolean's minimum feature size,
/// refused as operands since 2026-11-15 (Leo: one precondition before the paves), so they
/// exercise that refusal either way round. The rest are just past twice it, where another
/// operand's face can reach one side and not both. Appended, so a replay line's index
/// keeps its gap.
const GAP_XSECTS = [_]f64{ 1.25, 1.5, 1.9, 2.1, 2.5, 3 };
/// The boolean's minimum feature size in intersection tolerances (`pipeline.featureSize`):
/// a gap under it is a solid every boolean with a non-empty other refuses as an operand.
const MIN_FEATURE_XSECTS: f64 = 2;
/// How far a thin wall's cavity reaches back from the wall, and how far it keeps in from
/// the solid's other faces.
const WALL_DEPTH: f64 = 1.5;
const WALL_INSET: f64 = 0.25;
/// How far a chain's solids reach from the origin before the move, at most: a plate
/// scaled by the largest scale, corner to corner (a placement past the tolerance's reach
/// is refused before the chain starts).
const SOLID_REACH: f64 = 2 * @as(f64, SOLID_GRID) * PLATE_STRETCH * @sqrt(3.0);
const MOVE_ROUNDING_ULPS = oracle.MOVE_ROUNDING_ULPS;

const solid_boolean = struct {
    const pipeline = @import("boolean/pipeline.zig");
    const trim = @import("boolean/trim.zig");
    const tests = @import("boolean/pipeline_test.zig");
    const step_corpus = @import("boolean/step_corpus.zig");
};
const oracle = @import("boolean/oracle_test.zig");
const degeneracy = @import("boolean/degeneracy_test.zig");
const solid_hull = @import("construct/hull.zig");

test "fuzz: booleans of solids take any generated chain" {
    try testing.fuzz({}, solidChain, .{});
}

fn solidChain(_: void, smith: *Smith) anyerror!void {
    var recording: Recording(*Smith) = .init(smith, .solids, try fuzzRun(.solids));
    defer recording.deinit();
    errdefer recording.report("solids");
    _ = try runSolids(&recording, null);
}

test "Fuzz solids: generated chains of booleans of solids run clean on a plain test run, most of them checked" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED ^ 0x5011d5);
    var source = RandomSource{ .random = prng.random() };
    var checked: usize = 0;
    var tally: RefusalTally = .{};
    for (0..PLAIN_RUN_SOLIDS) |_| {
        var recording: Recording(*RandomSource) = .{ .inner = &source };
        defer recording.deinit();
        errdefer recording.report("solids");
        checked += @intFromBool(try runSolids(&recording, &tally) == .checked);
    }
    try testing.expect(checked >= PLAIN_RUN_SOLIDS / 2);
    try tally.expectSpread("the solid chains");
}

test "Fuzz solids: a union along a sloped face, its edge within the intersection tolerance of the face, stays sound moved by the chains' turns and shifts" {
    talloc.begin();
    defer talloc.end();
    // Audit 2's item 4: a result's gaps were set at its own size, and the checker after a
    // move far out measures them with the rounding there. The union of find bx's operands
    // where it is made (the plate's edge within the tolerance of the hull's sloped face),
    // in place and turned, moved by every turn and shift a chain is moved whole by
    for (degeneracy.SLOPE_TURNS) |turn| for (degeneracy.SLOPE_LIFTS) |lift| {
        if (lift > degeneracy.SLOPE_LIFT_WITHIN) continue;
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
        try oracle.expectMovedSolid(&moved, &diag);
        for (TURN_AXES) |axis| for (TURNS) |angle| {
            errdefer std.debug.print("moved: turned {d} about ({d}, {d}, {d}) first\n", .{ angle, axis[0], axis[1], axis[2] });
            var turned = (try resultMoved(result, &Affine.translate(shift).compose(&Affine.rotate(vec.normalized(axis).?, angle)), &diag)) orelse continue;
            turned.deinit();
        };
    }
}

/// A made body under a rigid move, which `transform` checks: null for a clean refusal;
/// one the checker refuses (`NotValid`) is a find.
fn resultMoved(result: *const Body, move: *const Affine, diag: *Diagnostics) !?Body {
    return transform.transform(talloc.allocator(), result, move, .{}, diag) catch |err| {
        if (err == error.NotValid) std.debug.print("the moved result: {f}\n", .{diag.first().?});
        try oracle.clean(err);
        return null;
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    // meeting between an edge's line and the chord of its vertices is on the face's
    // boundary (`in_face.betweenLineAndChord`). The plate's front nudged by each of
    // `EQ_PLATE_Y_NUDGES`, moved by each of the moves, the union either way round: the
    // probes outside, and the step with the hull through the solids oracles
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    // (`TieFace.before`), and the fronts' the box's, the inner, either way round; the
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            errdefer std.debug.print("the second plate lifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ lift, m, outcome, outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES] });
            try testing.expectEqualDeep(outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES], outcome);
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            errdefer std.debug.print("the second plate shifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES] });
            try testing.expectEqualDeep(outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES], outcome);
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the box shifted {d} more, the wall {e}, move {d}: {any}, unmoved or near {any}\n", .{ box_shift, shift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the box shifted {e} more, the wall lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ shift, lift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the top box shifted {e} more in x and {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, slide, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the box slid {e} more in y and {e} in z, move {d}: {any}, unmoved or near {any}\n", .{ slide, lift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(FN_MOVE_SHIFT).compose(&Affine.rotate(vec.Z3, FN_MOVE_TURN)),
    };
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
            const unmirrored = outcomes[if (m == 5) 4 else 0];
            errdefer std.debug.print("the second box shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (m == 3 or m == 5) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m == 5) 4 else 0];
            errdefer std.debug.print("the second plate shifted {e}, the box {e} in x, move {d}: {any}, unmoved or near {any}\n", .{ second_shift, box_shift, m, outcome, unmirrored });
            if (m == 3 or m == 5) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(FR_MOVE_SHIFT).compose(&Affine.rotate(vec.normalized(FR_MOVE_AXIS).?, FR_FIRST_TURN)),
    };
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
                if (m != 0 and m != 3 and m != 5) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
            }
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused (D27: a refusal may move by
        // the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (m == 5) 4 else 0];
            errdefer std.debug.print("the third box shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (m == 3 or m == 5) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(FN_MOVE_SHIFT).compose(&Affine.rotate(vec.Z3, FN_MOVE_TURN)),
    };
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
            if (made) |*result| if (m != 0 and m != 3 and m != 5) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused, a distance at the band's edge
        // rounded into it (D27: a refusal may move by the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (m == 5) 4 else 0];
            errdefer std.debug.print("the box shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (m == 3 or m == 5) {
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
    const moves = [_]Affine{
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(FL_MOVE_SHIFT).compose(&Affine.rotate(vec.Y3, FL_MOVE_TURN)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the top box slid {e} more in y and lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ slide, lift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the hull shifted {e} in x and lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ shift, lift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the first plate turned {e} and shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ turn, shift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
            var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (GI_MOVES, 0..) |move, m| {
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
    for (GI_MOVES, 0..) |move, m| {
        errdefer std.debug.print("moved whole by the families' move {d}\n", .{m});
        try oracle.expectMovedWhole(&first, &steps, &result, &move, vec.length(move.translation) + SOLID_REACH, &diag);
    }
    try oracle.expectMirrored(&first, &steps, &result, SOLID_REACH, &diag);
}

test "Fuzz solids: a section under the tip of a notch narrower than the minimum feature size is refused, not left open and empty, at heights through the notch, turned, mirrored and far" {
    talloc.begin();
    defer talloc.end();
    // The locus session's find hm on 871cf560 (run 234802): box ∪ tetrahedron ∪ hull. The
    // box's front has a notch whose two sides meet 3.6e-4 above the section's height,
    // filled by two of the hull's faces meeting along an edge up to the notch's tip; the
    // plane crossed the sides and that edge at three points, the edge's within the zone of
    // each side's and the sides' 1.6e-5 apart. Each face's pieces drop marks within the
    // zone of each other: the hull's two faces kept none, the front kept both sides', the
    // overlay welded neither, and the section came out empty with the solid inside. An
    // outline left open is refused (`section.closedOutline`): `below_feature_size` there.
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
    // In place at hm's height: refused, the notch's features below the minimum size
    try testing.expectError(error.Degenerate, section.slice(talloc.allocator(), &result, HM_HEIGHT, .{}, &diag));
    try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    for (GI_MOVES, 0..) |move, m| {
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
        for (GI_MOVES, 0..) |move, m| {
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
    // `HR_NUDGES` about the tolerance: the union made or refused alike either way round
    // and mirrored
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const coarse = tolerance.Tolerance.fromZone(1e-4);
    var first_shape = try boxFrom(.{ -48, -48, 1 }, .{ 102, 2, 2 }, coarse, &diag);
    defer first_shape.deinit();
    var second_shape = try boxFrom(.{ 52, 2, 0 }, .{ 102, 52, 1 }, tol, &diag);
    defer second_shape.deinit();
    var second = try placedAbout(&second_shape, vec.Z3, 0, vec.ZERO3, .{ -1e-4, 0, 1e-4 }, &diag);
    defer second.deinit();
    for (HR_NUDGES) |nudge| for ([_]bool{ false, true }) |mirrored| {
        var first = try placedAbout(&first_shape, vec.Z3, 0, .{ 1, 0, 0 }, .{ 0, nudge, 1.9999999853628197e-4 }, &diag);
        defer first.deinit();
        var a = if (mirrored) try transform.transform(talloc.allocator(), &first, &Affine.mirror(vec.X3), .{}, &diag) else try first.clone(talloc.allocator());
        defer a.deinit();
        var b = if (mirrored) try transform.transform(talloc.allocator(), &second, &Affine.mirror(vec.X3), .{}, &diag) else try second.clone(talloc.allocator());
        defer b.deinit();
        errdefer std.debug.print("the first plate nudged {e} in y, mirrored {}\n", .{ nudge, mirrored });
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
    // The plate nudged by each of `HT_NUDGES` in x, mirrored or not: union, intersection
    // and difference each made sound or refused by design, never invalid
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box_shape = try boxFrom(.{ 0, 3, 2 }, .{ 2, 4, 3 }, tol, &diag);
    defer box_shape.deinit();
    var box = try placedAbout(&box_shape, vec.normalized(.{ 0, 1, 0 }).?, std.math.pi, vec.ZERO3, .{ -1e-5, 2e-5, 2.000000005684342e-5 }, &diag);
    defer box.deinit();
    const plate_gap: GapShape = .{ .kind = .plate, .at = .{ 0, 2, 3 }, .lo = .{ 1, 0, 0 }, .hi = .{ 2, 4, 3 }, .xsects = std.mem.indexOfScalar(f64, &GAP_XSECTS, 2.1).? };
    var plate_shape = try plate_gap.build(tol, &diag);
    defer plate_shape.deinit();
    for (HT_NUDGES) |dx| for ([_]bool{ false, true }) |mirrored| {
        var plate = try placedAbout(&plate_shape, vec.normalized(.{ 1, 2, 3 }).?, std.math.pi, vec.ZERO3, .{ -1.9999999943156498e-5 + dx, 2.0000000056843505e-5, 2.0000000056843505e-5 }, &diag);
        defer plate.deinit();
        var a = if (mirrored) try transform.transform(talloc.allocator(), &box, &Affine.mirror(vec.X3), .{}, &diag) else try box.clone(talloc.allocator());
        defer a.deinit();
        var b = if (mirrored) try transform.transform(talloc.allocator(), &plate, &Affine.mirror(vec.X3), .{}, &diag) else try plate.clone(talloc.allocator());
        defer b.deinit();
        for ([_]solid_boolean.pipeline.Op{ .@"union", .intersection, .difference }) |op| {
            errdefer std.debug.print("the plate nudged {e} in x, mirrored {}, {t}\n", .{ dx, mirrored, op });
            var made = try madeOrNull(&a, &b, op, &diag);
            if (made) |*body| body.deinit();
        }
    };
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
    // each of `HU_TURNS`, mirrored or not: the union made sound or refused by design, alike
    // either way round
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
    for (HU_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
        var plate_placed = try placedAbout(&plate_shape, vec.Z3, turn, .{ 0, 0, -1 }, .{ 2e-3, 5e-6, 0 }, &diag);
        defer plate_placed.deinit();
        const mirror = Affine.mirror(vec.X3);
        var plate = if (mirrored) try transform.transform(talloc.allocator(), &plate_placed, &mirror, .{}, &diag) else try plate_placed.clone(talloc.allocator());
        defer plate.deinit();
        var h = if (mirrored) try transform.transform(talloc.allocator(), &hu_hull, &mirror, .{}, &diag) else try hu_hull.clone(talloc.allocator());
        defer h.deinit();
        var b = if (mirrored) try transform.transform(talloc.allocator(), &box, &mirror, .{}, &diag) else try box.clone(talloc.allocator());
        defer b.deinit();
        errdefer std.debug.print("the plate turned {d}, mirrored {}\n", .{ turn, mirrored });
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
    // the difference moved by each of `HV_MOVES`: made and holding what the solid holds, or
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
    for (HV_MOVES, 0..) |move, m| {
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
    for (GI_MOVES, 0..) |move, m| {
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
    for (GI_MOVES, 0..) |move, m| {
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
    var solids = try hzSolids(0, &GI_MOVES[0], &diag);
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
    for (GI_MOVES, 0..) |move, m| {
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
            errdefer std.debug.print("the cutter shifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES] });
            try testing.expectEqualDeep(outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES], outcome);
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
    placed[0] = try placedAbout(&wall_shape, vec.Z3, 0, vec.ZERO3, .{ 2.000000005684342e-5, 2e-5, 0 }, diag);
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
        try oracle.expectMovedSolid(&moved, diag);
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
    var solids = try iaSolids(IA_CUTTER_NUDGE, &GI_MOVES[0], &diag);
    defer for (&solids) |*body| body.deinit();
    var result = (try iaChain(&solids)).?;
    defer result.deinit();
    const far = Affine.translate(IA_FAR).compose(&Affine.rotate(vec.X3, IA_FAR_TURN));
    if (try resultMoved(&result, &far, &diag)) |moved| {
        var held = moved;
        defer held.deinit();
        try oracle.expectMovedSolid(&held, &diag);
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
    // 1e-12; the chain made from the solids moved by each of the moves (in place, turned a
    // quarter and a half about z, mirrored, far out and far out mirrored), and its result
    // moved by the find's turn and the chains' shifts: sound, or refused cleanly by the
    // move or the overlap rules (short of the middle by 6e-14 and 1e-13 the moved results
    // failed as the find's without the fix; past it the chain is refused)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (IA_CUTTER_NUDGES) |nudge| for (GI_MOVES, 0..) |move, m| {
        errdefer std.debug.print("the cutter nudged {e} in x, move {d}\n", .{ nudge, m });
        var solids = try iaSolids(nudge, &move, &diag);
        defer for (&solids) |*body| body.deinit();
        var result = (try iaChain(&solids)) orelse continue;
        defer result.deinit();
        try expectIaMoved(&result, &diag);
    };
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
        for (GI_MOVES[1..] ++ [_]Affine{find_move}, 1..) |move, m| {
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
            var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (GI_MOVES, 0..) |move, m| {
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
                var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
                for (GI_MOVES, 0..) |move, m| {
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
    // classification decided each against the other's operand (`pipeline.Sides`). The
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
            var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
            for (GI_MOVES, 0..) |move, m| {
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

/// The outcomes of a step moved by the families' six moves (in place, a quarter and a half
/// turn about z, mirrored, far out, far out mirrored): mirrored as not, in place and far
/// out (a mirror rounds nothing); turned, each operation as in place or refused, a
/// distance at the band's edge rounded into it (D27, as `oracle.expectMovedWhole` allows a
/// step moved whole).
fn expectMovedAlike(outcomes: *const [6][oracle.OPS.len]BooleanOutcome) !void {
    for (outcomes[1..], 1..) |outcome, m| {
        const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
        errdefer std.debug.print("move {d}: {any}, unmoved or near {any}\n", .{ m, outcome, unmirrored });
        if (m == 1 or m == 2) {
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
        var chain = try gzChain(shift, &GI_MOVES[0], &diag);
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
    // the moves (in place, a quarter and a half turn about z, mirrored, the find's move,
    // the find's move mirrored), every operation either way round through the solids
    // oracles, and the union made in place moved alone by each: before, the find's lift and
    // 1e-12 more hung at the find's move and mirrored (4 of 24)
    const axis = vec.normalized(HC_FAR_AXIS).?;
    const far = Affine.translate(HC_FAR).compose(&Affine.rotate(axis, HC_FAR_TURN));
    const moves = [_]Affine{ GI_MOVES[0], GI_MOVES[1], GI_MOVES[2], GI_MOVES[3], far, far.compose(&Affine.mirror(vec.X3)) };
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
                try oracle.expectMovedSolid(&held, &diag);
            };
            diag.clear();
        }
        errdefer std.debug.print("the hull lifted {e}\n", .{lift});
        try expectMovedAlike(&outcomes);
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
            try testing.expect(outcomes[4][0] == .refused and outcomes[4][0].refused == .at_tolerance);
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
    for (HD_TETRA_XSECTS) |xsects| for (HD_TETRA_NUDGES, 0..) |nudge, k| for (GI_MOVES, 0..) |move, m| {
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
            // The find: its section refused, a sliver
            if (xsects == HD_TETRA_XSECTS[0] and k == 0 and m == 0) {
                var index = try solid_query.FaceIndex.build(talloc.allocator(), &joined, &diag);
                defer index.deinit(talloc.allocator());
                const z = index.box.min[2] + oracle.SLICE_AT * index.box.size()[2];
                try testing.expectError(error.Degenerate, section.slice(talloc.allocator(), &joined, z, .{}, &diag));
                try testing.expectEqual(diagnostics.Code.sliver_face, diag.first().?.code);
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
    // mirrored (`MirrorMade`). Every run is held to the plane before any refusal. The box
    // and the hull at each of `HE_ZONES`, the wall shifted by each of `HE_WALL_SHIFTS`, the
    // chain moved whole by each of the moves, the last step either way round through the
    // solids oracles; every operation of the chain in place mirrored as made or refused
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (HE_ZONES) |zone| for (HE_WALL_SHIFTS, 0..) |shift, k| {
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
            errdefer std.debug.print("the box and hull at zone {e}, the wall shifted ({e}, {e}, {e}), move {d}\n", .{ zone, shift[0], shift[1], shift[2], m });
            var chain = try heChain(zone, shift, &move, &diag);
            defer for (&chain) |*body| body.deinit();
            outcomes[m] = try expectStepEitherWay(&chain[0], &chain[1], &diag);
        }
        errdefer std.debug.print("the box and hull at zone {e}, the wall shifted ({e}, {e}, {e}): {any}\n", .{ zone, shift[0], shift[1], shift[2], outcomes });
        try expectMovedAlike(&outcomes);
        // The find: the union refused, the run off the side's plane
        if (zone == HE_ZONES[0] and k == 0) try testing.expect(outcomes[0][0] == .refused and outcomes[0][0].refused == .below_feature_size);
        // The chain as drawn, mirrored as made or refused
        var chain = try heChain(zone, shift, &GI_MOVES[0], &diag);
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
        var outcomes: [GI_MOVES.len][oracle.OPS.len]BooleanOutcome = undefined;
        for (GI_MOVES, 0..) |move, m| {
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
        var chain = try hgChain(hull_shift, plate_shift, &GI_MOVES[0], &diag);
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            errdefer std.debug.print("the wall lifted {e} more, move {d}: {any}, unmoved or near {any}\n", .{ lift, m, outcome, outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES] });
            try testing.expectEqualDeep(outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES], outcome);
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < FE_FAR_MOVES) 0 else FE_FAR_MOVES];
            errdefer std.debug.print("the third box lifted {e}, move {d}: {any}, unmoved or near {any}\n", .{ lift, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
    };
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
            const unmirrored = outcomes[if (m < 4) 0 else 4];
            errdefer std.debug.print("the hull nudged {any}, the piece {e}, move {d}: {any}, unmoved or near {any}\n", .{ hull_nudge, piece, m, outcome, unmirrored });
            if (m == 1 or m == 2) {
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
    // each of `ER_MOVES`, mirrored in x or not, all three operations either way round: the
    // mirror's outcome the original's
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
            var outcomes: [2][3][2]BooleanOutcome = undefined;
            for ([_]bool{ false, true }, 0..) |mirrored, side| {
                const place = if (mirrored) Affine.mirror(vec.X3).compose(&move) else move;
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
            errdefer std.debug.print("the box nudged {d} bands past the tolerance, move {d}: {any} mirrored {any}\n", .{ bands, mi, outcomes[0], outcomes[1] });
            for (outcomes[0], outcomes[1]) |plain, mirror| for (plain, mirror) |x, y| try testing.expect(std.meta.eql(x, y));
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
    // The gap plate nudged by `ES_BANDS`, the chain moved by `ES_MOVES`, mirrored or not,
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
        for (ES_MOVES, 0..) |m, mi| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |swapped| {
            errdefer std.debug.print("the gap plate nudged {d} bands, move {d}, mirrored {}, swapped {}\n", .{ bands, mi, mirrored, swapped });
            const turn = Affine.translate(m.shift).compose(&Affine.rotate(vec.normalized(m.axis).?, m.angle));
            const move = if (mirrored) Affine.mirror(vec.X3).compose(&turn) else turn;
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(FW_MOVE_SHIFT).compose(&Affine.rotate(vec.Z3, FW_MOVE_TURN)),
    };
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
                    try oracle.expectMovedSolid(&body, &diag);
                }
                // The chain again, moved whole (a mirror is `expectMirrored`'s)
                if (m != 0 and m != 3 and m != 5) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
            }
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        // Mirrored as not, in place and far out (a mirror rounds nothing); turned or moved,
        // each operation made in place made alike or refused (D27: a refusal may move by
        // the band, either way)
        for (outcomes[1..], 1..) |outcome, m| {
            const unmirrored = outcomes[if (m == 5) 4 else 0];
            errdefer std.debug.print("the cutter shifted {e} in y, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (m == 3 or m == 5) {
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(GG_MOVE_SHIFT).compose(&Affine.rotate(vec.normalized(GG_MOVE_AXIS).?, std.math.pi / 2.0)),
    };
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
                    try oracle.expectMovedSolid(&body, &diag);
                }
                // The chain again, moved whole (a mirror is `expectMirrored`'s)
                if (m != 0 and m != 3 and m != 5) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
            }
        }
        if (made) |*result| try oracle.expectMirrored(&first, &steps, result, SOLID_REACH, &diag);
        errdefer std.debug.print("the hull shifted {e} in y\n", .{shift});
        try expectMovedAlike(outcomes[0..6]);
        // The find's move, each operation made in place made alike or refused
        for (outcomes[6], outcomes[0]) |op, plain| try testing.expect(op == .refused or std.meta.eql(op, plain));
    }
}

/// A boolean's outcome: the counts made, or the code refused.
const BooleanOutcome = union(enum) { made: Body.Counts, refused: diagnostics.Code };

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
/// sound and its report fitting it, then the identities, membership and the operands the
/// other way round (`oracle.expectStep`); or one refused by design (`oracle.clean`).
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
    const moves = [_]Affine{
        Affine.translate(vec.ZERO3),
        Affine.rotate(vec.Z3, std.math.pi / 2.0),
        Affine.rotate(vec.Z3, std.math.pi),
        Affine.mirror(vec.X3),
        Affine.translate(EI_FAR),
        Affine.translate(EI_FAR).compose(&Affine.mirror(vec.X3)),
        Affine.translate(GF_MOVE_SHIFT).compose(&Affine.rotate(vec.normalized(GF_MOVE_AXIS).?, GF_MOVE_TURN)),
    };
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
            if (made) |*result| if (m != 0 and m != 3 and m != 5) try oracle.expectMovedWhole(&first, &steps, result, &move, vec.length(move.point(vec.ZERO3)) + SOLID_REACH, &diag);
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
            const unmirrored = outcomes[if (m == 5) 4 else 0];
            errdefer std.debug.print("the box shifted {e} in x, move {d}: {any}, unmoved or near {any}\n", .{ shift, m, outcome, unmirrored });
            if (m == 3 or m == 5) {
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
        for (EJ_TURNS) |angle| for ([_]bool{ false, true }) |mirrored| for (EJ_SHIFTS) |shift| {
            errdefer std.debug.print("{e} past the zone, turned {d}, mirrored {}, shifted {any}\n", .{ past, angle, mirrored, shift });
            var move = Affine.translate(shift).compose(&Affine.rotate(vec.Z3, angle));
            if (mirrored) move = move.compose(&Affine.mirror(vec.X3));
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

test "Fuzz finds: the finds of 2026-11-13 replay clean, the local sessions' and the nightly's" {
    talloc.begin();
    defer talloc.end();
    const finds = [_][]const u8{
        // a cut's corner on the face it was cut from, the cut open elsewhere: a pinch at a point, refused
        "solids 0 0 4 0 3 1 3 3 2 -1 1 2 14 1 1 1 7 3 3 2 1 2 4 2 1 4 2 2 0 0 1 4 1 1 2 0 2 2 2 1 1 0 2 8 1",
        // a sliver one intersection tolerance thick crossed by a face: the paves decide the boundary, a sample on the other's face gives way
        "solids 0 0 1 3 4 1 2 3 3 2 2 0 1 0 4 3 2 1 8 1 1 1 2 3 3 3 4 2 1 4 0 1 4 2 2 3 2 2 1 0 3 1 1 1 3 -1 0 2 1 1 10 0",
        // a contact along a line across two coplanar faces of a hull: an edge with a copy is never removed
        "solids 0 1 2 1 3 2 4 0 0 1 3 -1 -2 2 14 1 1 1 5 1 4 1 4 0 4 0 4 2 1 3 2 1 3 4 1 2 0 -1 0 3 0",
        // a pinched difference reaching simplification: the assembly checked structurally first, no panic
        "solids 1 5 1 0 2 2 1 4 0 2 0 2 3 4 4 1 1 0 2 0 0 1 2 1 1 -2 -2 1 2 6 2 1 1 4 0 3 1 3 4 4 0 1 4 1 0 0 0 0 0 3 1 2 -1 8 0",
        // an edge passing an edge within the tolerance, crossing its face at a shallow angle: an edge meets a plane once
        "solids 0 3 4 3 4 0 1 2 0 2 0 0 2 -2 -1 16 3 1 1 7 4 3 4 4 4 4 1 4 3 0 1 0 3 3 4 0 4 0 0 4 0 1 3 -2 -1 0 1 0 10 0 1 1 4 1 1 4 0 3 0 0 2 1 4 2 2 0 1 3 2 -2 1 -1 3 1 3 0 3 4 1 3 2 3 0 1 1 0 0 0 2 0 1 -2 3 1",
        // vertices exactly the intersection tolerance apart, merged: the ball past the zone by rounding, refused at the merge
        "solids 0 2 3 1 2 0 4 3 2 -1 -1 -1 6 2 1 1 7 1 1 3 4 0 1 0 0 4 0 1 0 4 0 3 3 3 1 0 0 4 2 2 -1 -1 2 1 2 10 1 3 1 7 2 2 4 1 0 4 0 0 4 4 2 4 2 2 1 0 1 2 4 0 0 0 2 0 0 0 1 1 2 1 1 2 1",
        // a lone slit's spur removed, its near vertex left a loop of one vertex; the containment table then sewed it
        "solids 0 1 4 1 4 1 2 3 2 -1 -2 0 12 3 3 0 0 3 0 2 3 4 2 3 2 2 -1 2 1 1 0 2 4 1 2 0 4 2 3 2 2 -1 10 0 1 0 2 3 2 3 3 4 2 3 -1 -2 2 2 1",
        // The nightly's (run 43339802911): a box's corner at a hull triangle's centroid, the face's only sample, unclassified
        "solids 0 3 4 1 3 2 3 2 2 -1 -1 -2 3 3 2 1 5 1 4 3 1 2 1 4 4 2 1 0 3 1 4 1 1 2 -1 2 2 15 0 1 0 1 2 2 4 3 4 2 0 2 1 1 -1 -2 -2 11 0",
        "solids 1 7 2 0 3 0 3 0 1 2 3 4 2 0 1 4 3 2 1 4 3 4 0 1 1 -1 1 1 13 3 2 1 5 1 0 1 3 2 1 0 0 2 4 1 1 1 4 1 0 2 3 2 0 0 1 13 1 3 1 8 2 0 4 1 3 0 4 3 4 3 4 1 4 1 1 0 1 0 3 2 4 1 0 0 3 1 -1 -1 -2 14 2 3 1 4 3 3 2 4 3 0 1 1 1 1 4 2 1 1 0 2 -1 2 2",
        // The nightly's: a circle's leftmost vertex level with an arc's lowest point, the arc's west piece ending straight above it
        "overlay 1 2 0 8 4 8 0 1 1 1 8 13 12 1 3 18 1 19 14 5 20 23 6 0 17 8 1 20 1 11 14 7 1 24 2 3 2 1 3 2 0 2 2 0 2 3 1 2 0 1 3 2 1 1 3 0 4 2 0",
        // The nightly's (run 43411851511, locus_solids and locus): a meet's piece reaching a crossing outside one face
        "solids 0 2 4 0 3 3 4 2 2 0 -2 -1 10 3 3 0 1 3 2 4 2 4 3 2 0 2 0 2 0 2 1 8 1 1 0 0 3 0 2 2 1 2 3 0 4 0 2 0 2 0 1 0 1 2 4 2 3 3 0 2 0 1 0 9 2",
        "solids 1 8 2 1 3 3 2 1 3 4 1 0 4 4 4 1 2 3 1 1 0 1 3 2 0 4 2 2 1 -2 -1 2 3 1 1 8 3 1 1 1 1 2 2 3 0 1 2 4 1 0 0 3 3 3 1 3 4 4 1 1 1 3 -2 1 -2 16 0 2 0 0 1 1 3 2 3 3 2 0 2 -1 1 0 4 0",
        // The nightly's (run 43413453969): a vertex the intersection tolerance off a face, its edge crossing the plane exactly further in
        "solids 0 1 2 1 3 2 4 0 3 2 1 -2 0 -1 3 3 3 1 7 0 4 1 3 1 2 1 1 0 1 2 0 1 1 4 2 1 2 1 0 3 1 1 1 2 0 1 0 10 1 1 0 0 3 1 2 2 3 3 1 2 -1 2 11 1",
        // The nightly's (run 43417538617): a hull moved by the tolerance exactly, refused at it (locus_solids); a box's edge's end on a face (locus)
        "solids 1 5 4 4 2 4 4 1 3 1 2 0 1 4 3 1 2 2 0 0 2 2 -1 -2 -2 8 2 1 1 6 3 3 4 0 1 2 3 1 3 3 1 1 2 2 3 1 4 0 2 2 -1 0 0 1 0 10 0 1 0 1 3 0 2 1 3 1 3 0 2 2 12 2",
        "solids 0 1 3 1 3 0 4 1 2 2 0 1 9 3 1 1 8 0 2 2 4 0 3 0 2 2 3 1 3 1 2 0 0 3 3 1 2 1 4 4 3 2 2 0 0 2 11 0 3 1 5 0 2 3 0 1 4 3 1 0 4 1 2 0 2 0 0 2 1 1 2 1 2 1 1 9 0",
        // The 10K session's panic (2026-11-13), its line from its draws file: kevJoin given a reverse coedge removed a vertex two solids shared
        "solids 1 8 2 3 4 1 2 2 4 0 0 4 3 4 2 4 1 2 0 3 4 0 2 2 0 0 0 1 0 1 0 -1 2 6 3 3 1 8 1 2 2 4 2 4 1 0 4 1 4 1 2 1 0 3 4 0 2 0 0 4 0 3 1 2 -1 0 2 3 1 1 0 2 4 0 1 2 3 0 0 2 1 0 2 -2 15 0 2 1 7 2 2 1 2 1 0 2 4 0 2 1 2 4 3 4 2 1 4 4 0 0 0 2 2 2 -1 -2 2 2 0",
        // The plain run's first chain moved whole far out (2026-11-13): pieces of one line split, their lines' keys taken from the world's origin
        "solids 1 6 2 3 0 1 2 2 1 2 4 1 0 2 2 0 0 3 0 2 3 0 1 2 2 0 1 -1 13 3 1 1 5 1 3 1 0 4 1 0 2 1 3 1 2 1 3 4 0 0 3 3 1 0 0 15 0 1 1 8 2 1 0 4 2 1 1 4 2 3 1 1 4 1 0 4 0 2 0 4 3 2 0 3 1 2 -2 0 2 9 0 2 1 4 0 4 2 0 2 0 3 0 2 1 3 4 2 2 -1 0 1 11 1 1 1 2",
        // The 10K session on 4e0b4909's (2026-11-13): a box moved up by the zone exactly, its bottom one plane record with another's moved and two in place (the interner's decision at the zone)
        "solids 0 0 1 1 3 1 3 3 1 1 -2 -1 1 2 9 3 3 0 0 2 1 3 2 4 0 2 3 3 2 1 -2 7 0 1 0 1 3 3 4 0 2 1 1 1 1 -1 4 0 0 0 0 0 6 0 0 0 0",
        // The 10K session on 8964e98a's (2026-11-13): a flattened hull's two faces a fraction of a degree apart through one vertex made one plane record, an edge 0.0039 off it
        "solids 1 7 4 0 3 2 1 0 0 4 3 2 1 2 0 0 0 3 4 2 2 0 4 1 0 2 2 0 -1 0 -2 4 1 3 2 0 1 1 2 2 3 1 2 -2 1 0 14 2",
        // The nightly's (run 43509321095, locus_solids, locus, and the plain run under wasm): chains moved whole far out, a shell's signed volume summed from the world's origin, its sign the rounding's
        "solids 1 6 1 1 0 2 2 3 4 4 4 3 1 4 4 3 3 0 3 1 3 3 0 1 0 2 2 2 0 3 4 3 4 0 1 3 1 1 2 1 7 1 2 1 4 3 3 0 3 4 2 2 2 4 3 0 0 0 0 3 1 1 -2 2 10 2 1 2 2",
        "solids 0 2 3 3 4 0 1 0 3 1 1 1 0 2 12 3 1 1 6 3 0 2 0 0 1 2 3 1 1 4 2 3 3 4 3 1 0 1 0 0 1 2 2 -1 0 13 1 3 0 3 4 2 3 3 4 2 1 -1 1 1 11 0 0 1 0 -1 14 4 1 3 2",
        "solids 0 3 4 0 1 3 4 3 2 -2 0 -1 10 2 3 1 8 4 3 0 4 1 4 4 0 3 3 4 3 4 4 0 3 2 3 1 2 3 2 0 2 2 0 0 2 2 2 -1 -2 13 1 0 -1 1 0 8 8 1 2 2",
        // The nightly's (run 43515591144, locus_solids): a hull's vertex the zone from a box's edge near where a hull edge crosses it, the two edges sharing a piece at an angle
        "solids 1 8 2 2 3 4 3 4 2 3 3 1 0 3 1 1 2 4 4 0 3 2 3 4 1 4 3 0 0 1 1 1 2 2 1 1 9 3 2 0 0 4 1 3 1 3 2 0 1 2 1 2 2 0 11 2 3 0 3 4 0 4 0 4 1 3 -1 0 -2 6 0",
        // The nightly's (run 43515591144, locus): a peg's face 1e-5 out of a plate's, the plate's face given the peg's plane, its volume off by the gap times its area
        "solids 0 1 2 3 4 3 4 0 0 1 1 2 -1 2 9 2 2 2 0 4 0 2 1 4 0 2 0 1 -1 -1 -1 1 0 9 2",
        // The nightly's (run 43525003122): locus_solids, a mixed-zone union 0.0095 too large while the result's planes were interned again (D28); locus, a ring doubling back along a tangent circle, a lens thinner than the zone made two edges
        "solids 1 4 3 3 2 1 4 2 1 1 3 1 1 2 0 3 1 2 2 -1 -2 14 3 1 1 5 2 1 0 2 2 4 0 2 1 1 1 0 2 0 3 0 1 1 1 -1 1 -1 6 0 2 0 2 3 3 4 2 4 3 0 2 0 2 0 0 1 9 1 2 2 2 4 2 4 1 2 1 1 1 0 0 1 1 10 1",
        "overlay 1 1 1 6 0 17 7 18 17 4 2 17 2 4 14 3 23 18 1 23 24 4 1 2 1 1 1 0 1 3 1 2 3 0 2 1 0 1 3 1",
        // The plain run's draws at the tolerance (2026-11-14, the research review's item 16):
        // a box and a plate 1.95e-4 apart at a tolerance of 2e-4, faces meeting at a merged
        // vertex judged by the tolerance without its gap; then a box turned at the angular
        // tolerance across the strip they left, a section across the strip taken for its
        // side, and moved whole, a vertex's own gap left out where faces touch; a hull's
        // wedge 1.5 tolerances under a plate, a vertex inside one side within the tolerance
        // of the other, refused (`below_feature_size`)
        "solids 0 2 4 3 4 0 2 3 1 4 -2 4 8 2 1 2 2 3 1 4 2 4 3 3 9 5 12 15 0",
        "solids 0 2 4 3 4 0 2 3 1 4 -2 4 8 2 1 2 2 3 1 4 2 4 3 3 9 5 12 15 0 3 0 1 4 3 4 0 3 0 3 4 2 14 11 -2 4 0 3 2 2",
        "solids 2 2 3 0 3 0 3 0 1 7 1 1 13 5 9 1 1 1 5 0 0 0 1 0 3 1 3 4 4 1 0 0 1 3 2 2 14 11 10 7 2",
        // The plain run under wasm (2026-11-14, the queue on 19616074): a box's corner 1e-5
        // from a plate's front and 2e-4 less a hair from its side, inside the side by its
        // distance from the side's edge (2.0025e-4) and on it by its foot (1e-5): its edge
        // imprinted on the side, welded onto the side's edge there, the imprints apart
        "solids 0 2 4 3 4 1 4 0 0 8 1 -1 5 -1 1 0 4 3 1 1 6 2 1 2 3 4 1 3 4 2 0 3 1 3 2 4 1 1 0 2 2 0 3 4 1 2 2 3 2 1 2 2 4 1 2 3 0 2 2 2 10 -2 5 13 2",
        // The gap draws' first plain run (2026-11-14, research/consistent-tolerances.md's
        // T2): a flat tetrahedron's face 3e-4 rad off a plate's top, its edge within the
        // tolerance over it, every centroid within the zone of the top (unclassified); and
        // a plane between a flat tetrahedron's edges, its section 4.2e-5 across, its centroid
        // the zone from a face it crosses (unclassified)
        "solids 2 0 3 0 4 0 3 3 3 10 -2 3 13 3 3 2 0 3 1 3 3 4 3 2 13 0 13 9 1 2 3 2 1 0 0 1 2 1 2 3 1 3 2 3 5 4 2 2",
        "solids 3 2 1 0 1 4 0 1 3 0 3 4 1 8 10 4 7 3 1 3 2 1 1 0 4 4 3 4 0 3 4 1 0 1 12 1 0 6 1 0 1 0 -1 12 0",
        // The nightly's (run 43585380964, locus_solids): a hull beside a plate 50 units off,
        // the union's volume measured about the body's centre where its loops close only to
        // their vertices' gaps, 4e-4 under OpenCascade's reading of the same faces
        "solids 1 7 3 2 2 4 3 3 0 3 2 2 4 3 4 2 2 2 0 4 2 1 4 3 1 0 3 2 2 3 2 2 3 4 2 4 0 2 0 0 2 1 3 4 1 13 0 1 0 3 4 2 4 3 4 0 0 3 3 2 9 4 2 0 2 0 1 2 2 4 2 4 0 0 3 2 4 2 0 7 1",
        // The nightly's (run 43585380964): an arc ending tangent to a line, a cusp, grown
        // round by 1.5; the tangents' cross there was 0 in place and a rounding above it
        // on the sheet turned, and the half disc below the cusp left out in place (13.81
        // against 16.98): a cusp's side is the overlay's order of its two curves
        "chain 2 3 2 2 0 3 2 1 2 1 0 0 2 4 3 1 4 3 3 1 0 3 3 3 2 4 1 1 9 3 0 3 3 2",
        // The 10K session (2026-11-14, locus and locus_solids alike): a box's edge 2.4e-5
        // from a cut, past the tolerance, its side kept a prism whose ends are right
        // triangles the zone in inradius: slivers the checker refuses, so the boolean
        // refuses them by design (`sliver_face`) where it named a fault
        "solids 0 0 1 1 3 0 2 3 1 0 -2 2 1 0 10 3 3 0 1 4 1 2 1 3 0 0 3 3 1 -1 0 7 1 1 1 5 3 4 3 4 2 4 2 1 0 3 4 0 2 2 3 2 0 0 1 0 1 1 0 2 0 0 -1 0 1 1 9",
        // Its rerun (locus; locus_solids moved whole): a hull through a box's cavity and
        // the wall 1.5 tolerances thick beside it, one face of the hull in pieces in two
        // shells, a sample of one in the other's notch, in its plane: the winding number
        // by a fan from one corner, whose triangles overlap outside the face, came out 1
        "solids 1 4 1 3 0 0 0 4 2 1 4 1 3 2 3 0 2 0 1 4 2 7 11 2 3 2 1 4 0 1 2 3 1 2 0 2 1 2 1 3 3 1 1 2 1 2 1 0 3 0 1 3 1 14 2 0 16 0",
        "solids 1 4 1 3 0 0 0 4 2 2 4 1 3 2 3 0 2 0 1 4 2 7 11 2 3 2 1 4 0 1 2 3 1 2 0 2 1 2 1 3 3 1 1 2 1 2 1 0 3 0 1 3 1 14 2 0 16 0 1 2 0",
        // Its third run (locus): a trimmed hull less a plate whose side it meets 1.95e-4 in,
        // a corner and an edge of the hull merged onto the side; the union's faces, open at
        // the gaps and taken about the plate's centre 50 units off, measured 0.0084 over
        // the identities (the faces now closed, with ribbons to edges off their planes)
        "solids 1 4 1 2 0 0 0 4 2 2 4 1 3 2 3 0 2 0 1 4 2 7 11 2 0 1 0 0 12 1 1 2 2 3 0 2 1 2 1 3 12 1 1 7 1",
        // Its third run (locus_solids): a hull through a wall 1.25 tolerances thick into its
        // cavity, the section along the wall's outer side from a corner merged with a gap
        // to an end over the cavity's side, both ends taken as on that side by the gapped
        // one's reach: the union's outer shell touching its void, "pinched"
        "solids 1 8 1 4 2 3 2 1 1 3 1 4 0 2 4 4 2 0 2 1 3 4 1 1 3 1 2 1 3 1 10 8 3 1 1 7 4 2 2 2 2 3 3 4 4 2 3 0 3 1 1 4 2 3 1 1 3 0 2 3 3 2 6 10 2 1 3 3 2 2 1 2 3 3 3 4 3 2 3 1 3 4 11 13 0 2 3 1 0 0 1 4 0 3 4 3 0 2 3 1 10 8 3 0",
        // Its fourth run (locus): a plate's bottom 1e-5 under another's with a hull's edge
        // lying on it, one plane; the operands swapped, the group took the second plate's
        // plane, which held the first's corners but not the hull's edge (2.4e-5 off)
        "solids 3 0 2 0 2 4 4 1 4 3 1 2 1 0 7 5 6 3 1 1 7 0 2 3 1 0 4 4 4 3 4 0 0 0 3 2 1 0 2 0 2 2 1 3 2 3 3 9 0 1 3 0 2 4 1 2 0 3 4 2 0 3 1 1 1 2 14 0",
        // Its fourth run (locus_solids): a hull's ridge in a box's side 2.5e-5 over the
        // side's edge, its face rising at 26.6°; the strip between lies within the tolerance
        // of that face, imprinted alike on both, no sample of it clear (twins now, whatever
        // their planes)
        "solids 0 2 4 2 3 3 4 1 3 14 2 4 3 3 2 2 0 1 3 4 1 2 1 3 3 2 4 15 0 3 1 8 1 2 1 2 1 2 1 3 4 1 2 4 0 1 4 2 0 4 0 1 0 2 4 2 2 3 1 4 0 4 0 2 1 7 4 4 3 2 3 4 4 0 1 0 0 1 3 3 1 2 3 3 0 3 1 0 1 1 3 6 0 9 14 2",
        // Its fifth run (locus and locus_solids), each chain moved whole 3e5 out: a shell of
        // 1.9e-10 and one of 8.5e-10 taken for a void and an outer one by the boolean's own
        // volume, summed from the world's origin, where the checker's said otherwise; the
        // boolean's voids are `primitives.markVoids`'s now, by `integrals.shellSense` about the
        // shell's own centre (34859304)
        "solids 1 5 0 1 1 1 1 0 1 4 3 4 2 0 1 3 1 2 0 0 0 1 9 9 11 12 3 3 1 6 0 2 0 0 1 3 4 3 1 4 3 4 4 1 3 1 2 3 1 2 -1 4 14 8 1 3 3 0 1 2 2 4 3 3 4 4 2 3 1 3 14 -2 13 2 2 1 4 1 3 2 0 3 3 0 4 2 3 4 3 2 2 10 -2 6 9 0 0 2 2",
        "solids 1 6 1 3 2 0 2 1 2 4 3 0 4 0 4 4 0 4 2 1 0 1 3 3 7 2 0 7 3 1 1 4 2 3 2 1 0 4 0 0 0 1 4 3 1 3 11 4 14 1 0 10 0 3 2 0 4 0 2 0 3 3 0 2 1 1 11 3 8 5 1 2 0 0 4 3 4 1 4 2 1 3 7 10 1 1 2 2 6 2",
        // Its sixth run (locus): a hull's face cutting a box's corner 3.3e-5 to 4.75e-5 from the
        // tip; the chord on two of the corner's faces taken as along their boundary through
        // the tip, which the paves kept off the face, and not on the third: the tip's faces
        // did not close (a run along the boundary is the section only through vertices on it)
        "solids 1 5 0 1 1 3 1 3 2 3 3 2 4 3 2 4 0 2 3 13 -1 4 4 3 2 1 7 3 2 0 3 2 2 0 4 2 1 0 1 4 0 1 1 0 4 4 0 4 0 3 6 1 2 11 3 11 0 0 1 -1 -1 5 5 3 0 2 3 3 4 2 4 3 0 0 0 0 13 8 11 13 2",
        // Its sixth run (locus_solids): a block's side one plane with a wall's 7.5e-6 off it,
        // the block's plane taken, the wall's side moved 1.75e-5 from its cavity's side (2.5e-5
        // before): the union's void touched its outer shell
        "solids 3 0 2 1 0 2 4 0 1 2 2 4 2 3 4 3 15 3 2 0 3 4 2 3 3 4 1 3 5 -1 9 10 0 3 1 6 1 1 3 3 2 1 3 4 2 1 3 4 4 4 3 3 3 1 3 2 14 -2 10 2 2 2 3 1 0 3 1 3 2 0 4 1 0 2 2 -2 4 3 1 2 10 1",
        // Its seventh run, the operands swapped: (locus) two lines 9.4e-5 rad apart meeting
        // end to end, joined in A ∪ B and not in B ∪ A, the joining asking only the earlier
        // edge's line; (locus_solids) a hull's top and a flat tetrahedron's face, two planes
        // coinciding over a triangle, its copy kept the first operand's, which joined its own
        // face: a corner in one union and not the other
        "solids 1 4 0 0 1 3 3 1 0 3 1 3 0 2 3 0 1 2 2 2 7 13 3 2 2 1 7 1 2 3 2 4 2 0 2 2 2 0 0 1 2 3 2 2 4 0 4 3 0 3 7 0 1 1 1 7 3 10 4 1 1 0 1 3 0 4 2 3 0 1 6 1 12 9 0 15 0",
        "solids 1 4 0 0 1 3 3 2 0 2 2 2 2 2 1 1 13 0 3 13 3 2 1 6 2 2 4 0 1 4 0 2 0 2 3 3 1 2 1 1 1 0 3 0 2 0 2 11 0 13 11 1 2 0 2 4 2 4 0 2 1 0 2 2 2 12 12 -1 13 0 3 3 2 1 3 2 3 3 1 3 2 1 2 2 0 10 12 6 1",
        // The nightly run of 2026-11-14 (locus_solids): a hull's edge 1.9e-5 from a plate's top
        // front edge and 1.8e-6 from its bottom one, 2.5e-5 below: the top crossing welded to
        // the bottom one's vertex, the top edge's piece ending 2.56e-5 off its line
        "solids 3 0 0 3 0 2 3 1 2 0 3 4 1 -1 0 3 11 3 0 0 1 -1 10 1 0 0 0 0 10 1 3 1 6 1 1 2 4 4 1 1 4 0 0 3 3 0 0 0 0 3 3 3 3 4 5 -2 4 0",
        // And (locus): a flat tetrahedron's face 3.8e-5 rad off a plate 1.25 tolerances thick,
        // within the tolerance of its top and bottom at once: an edge with three faces, and
        // the operands swapped, pinched or a sliver
        "solids 3 0 2 4 1 3 4 1 3 4 3 4 2 3 2 2 3 3 2 3 2 2 3 1 3 4 1 4 0 3 4 3 0 6 5 11 0 2 0 0 3 0 4 2 4 3 1 5 2 4 2 0 3 3 0 0 1 0 2 4 2 3 0 1 2 2 2 2 0 3 0",
        // The nightlies of 2026-11-15: (locus_solids) a hull's edge ending 3.1e-5 over a
        // slot's bottom, its line 2.4e-5, taken as on it by the line and the vertex's gap:
        // the hull's top "touching" the slot, pinched; (locus) the same in two hulls'
        // difference
        "solids 1 4 1 2 4 1 1 0 2 1 4 1 0 2 3 0 2 2 0 12 12 1 6 1 1 3 0 2 2 1 4 3 2 3 2 2 3 2 4 7 3 12 1",
        "solids 1 4 3 0 2 1 2 0 3 4 4 4 4 3 1 1 11 8 7 8 3 3 1 8 4 3 1 4 4 0 0 4 4 1 2 3 2 2 2 4 3 0 3 3 2 2 2 0 2 2 10 4 5 16 2",
        // And (locus): a union's top moved 7e-5 onto a box's plane, a hull's top 1.8e-4 from
        // that plane and 2.5e-4 from the top's edges, taken as one plane with it: the hull's
        // top split where the paves found no point
        "solids 0 1 2 1 3 1 2 1 0 0 2 2 12 8 7 8 2 3 2 0 2 1 4 1 4 2 3 11 5 4 4 0 1 1 6 3 0 4 1 4 2 4 2 4 4 1 3 4 0 2 1 2 4 2 2 1 3 9 3 1",
        // And (locus_solids): a hull's ridge through a flat tetrahedron, their intersection
        // a needle 2.8e-5 thick, its end with no gap 2.6e-5 off its other face taken as in
        // its plane by its far end's gap: its two faces "lying on" each other
        "solids 1 6 3 4 4 1 0 4 3 4 2 0 3 1 0 3 2 3 4 1 0 2 4 3 2 7 9 12 2 0 -1 -1 -1 10 5 2 3 2 1 4 3 4 2 2 3 4 1 4 2 -2 8 0 15 1",
        // The 10K session on 31034cc4 (2026-11-15): (locus) a flat tetrahedron 1.9
        // tolerances thick joined after a difference, two faces of the union in one plane
        // overlapping: refused as an operand since the precondition, as the fuzzer now
        // expects of a solid drawn below the minimum feature size; (locus_solids) a plate's
        // top 1.8e-4 over a notch's ceiling, the plate first: a section's line through a
        // vertex under the plate's top took the notch's edge with it, joined, 3.6e-4 under
        "solids 3 2 2 1 2 4 0 1 4 3 0 1 3 11 3 0 8 3 3 1 7 2 0 4 2 0 1 2 2 3 0 3 3 1 3 0 3 3 0 3 4 3 0 0 7 1 2 1 10 15 1 3 0 1 2 1 2 1 4 2 0 2 1 2 12 3 2 9 0",
        "solids 0 1 3 0 3 3 4 0 1 8 2 -2 11 1 5 3 2 0 1 4 1 4 0 4 2 2 9 7 9 11 1 3 2 0 4 1 3 2 4 3 3 13 0 9 8 2",
        // The session on 6120922e (2026-11-15, both targets): a flat tetrahedron drawn
        // below the minimum feature size, trimmed at an offset not finite, refused by the
        // trim's argument check before the boolean ran: the fuzzer's own thin-operand oracle
        // read the stage the report never had (a panic)
        "solids 3 1 1 3 0 1 0 1 3 0 1 4 3 2 2 12 5 3 0 -1 1 0 1 0",
        // The session on cb4fcdbb (2026-11-16), the solids target: a turned box's corner on
        // a plate's edge, the box's edge along it at 0.007 rad crossed again 4.3e-3 on,
        // the difference's front faces through each other (edge–edge: two straight edges
        // meet once)
        "solids 0 0 2 2 4 0 1 0 2 5 0 1 0 0 8 10 8 13 1 1 2 0 4 2 3 0 1 1 0 2 0 1 -2 4 12 7 2",
        // The same session, the locus target: a hull's edge passing a plate's edge within
        // the tolerance in its corner's strip, the corner not on it, made one way round and
        // refused the other (edge–edge refuses it, as `endStrip` does)
        "solids 1 6 0 0 0 2 0 1 3 3 0 0 3 0 0 4 2 0 2 4 1 1 11 8 1 4 2 1 2 2 4 1 3 0 2 3 1 12 9 -1 7 2",
        // The nightly of 2026-11-16 (run 43773180777, on 51beb0a5): a chain of four
        // vertices on two lines 8.7e-5 apart, joined whole one way round and to two edges
        // the other (simplify: a chain is decided whole)
        "solids 0 2 4 3 4 2 3 1 1 3 7 8 4 3 1 1 8 4 3 2 4 1 3 0 2 2 0 0 2 4 1 1 1 2 3 1 3 0 4 4 0 0 3 1 0 2 2 1 0 9 10 3 0 2 2 1 3 1 4 3 4 3 3 13 7 4 4 2",
        // The same nightly, the locus target: two circles on the grid touching inside,
        // their radii square roots, nested by the exact sign to rounding, no vertex where
        // they touch; a sheet's face touched itself there (the overlay: coincidence first)
        "chain 1 3 4 6 6 6 3 6 2 1 1 1 1 2 0 2 0 3 7 3 2 0 1 2 4 6 2 0 0 4 6 3 3 2 3 3 3 4 1 0 1 4 3 6 4 5 2 1 6 2 2 4 4 0 5 6 5 2 3 4 0 1 1 0 2 1 0 1 1 1 1 1",
        // The session on f9f68f6a (2026-11-16), the locus target: the same, two unions
        // later
        "chain 1 7 6 3 5 2 4 0 4 5 5 1 2 3 1 1 3 3 2 3 3 3 4 2 0 2 4 4 2 0 1 3 5 3 0 4 1 3 0 3 4 4 0 4 6 4 1 3 3 6 3 2 3 3 0 0 2 7 5 6 4 6 5 5 5 5 3 2 4 4 4 6 2 2 2 1 3 0 2 2 1 3 0 7 3 6 5 5 6 5 4 5 4 3 2 6 1 0 4 2 1 0 1 3 3 2 2 0",
        // The sheet rule's first plain run (2026-11-16): a round join's line tangent to its
        // arc at their vertex, turned and moved 2e6 out, cut again 2.26e-5 along by the
        // sheet's own overlay (the overlay: two curves meet once per contact)
        "chain 3 7 2 3 3 6 0 6 3 0 0 4 3 6 1 6 3 2 4 2 2 2 3 3 1 2 2 3 5 0 2 1 2 0 3 7 4 4 5 5 5 1 3 6 4 1 4 4 0 0 4 1 3 1 4 1 3 0 2 1 3 1 2 4 3 4 1 7 -1 0 3 3 2 0 1 7 3 3 3 3 1 5 2 5 4 1 4 6 3 3 4 4 4 4 2 3 4 0 5 3",
        // The session on 7a1bfb5e (2026-11-16), the overlay target: two arcs crossing at a
        // shared vertex and again 5.8e-3 on, a lens 9.2e-6 thick between, the second
        // crossing left uncut by a meeting rule at the zone (the rule is the rounding)
        "overlay 3 1 1 8 8 11 7 15 3 4 3 3 8 15 22 2 20 10 5 19 22 7 4 7 2 8 6 5 3 2 1 2 2 1 1 0 1 3 0 1 3 2 1 1 1 0 1 2 0 3 0 1 1 0 22 15 7 4 0 1 2 1 4 15 15 6 3 14 8 19 10 6 0 19 4 2 1 0 4 1 1 4 0 1 2 0 0 1 6 16 18 8 24 21 3 7 23 1 8 6 7 20 7 5 11 9 3 3 3 0 4 3 1 2 0 0 1 0 0 3 3 1 4 1 0",
        // The same session, the solids target: a hull's edge on a box's face by its
        // corners' reach (their gaps) and 2.5e-5 off it by its line, laid in the face as a
        // slit by the union (the paves: an existing edge stands for a section only on the
        // face by its line)
        "solids 1 8 0 1 0 4 2 4 3 2 1 0 0 2 2 0 4 2 1 0 2 0 4 4 1 1 3 1 4 7 4 3 3 1 0 0 2 0 2 2 3 2 0 0 1 0 10 11 4 8 2 3 0 1 2 0 4 0 4 2 1 3 6 8 15 2",
        // The session on e252409f (2026-11-16), both targets: two boxes' faces a hair off
        // parallel (turned 1e-6), within the tolerance of each other at three corners of
        // where they meet and past it at the fourth, both kept by the union one on the
        // other (the paves: merged vertices on both faces off one line put them in one
        // plane)
        "solids 0 2 4 1 3 1 4 0 0 6 3 12 3 2 2 3 1 0 3 4 2 4 1 3 0 1 7 3 2 0 2 5 0",
        "solids 2 2 4 0 3 1 4 2 3 9 0 -2 2 2 1 2 0 4 1 3 3 4 0 3 7 1 14 1 11 3 1",
        // The nightly of 2026-11-16 (run 43816774581, on f8c19412), the locus target: a
        // ray exactly tangent to an extruded arc's side inside the face, its side sampled
        // 16 zones off, within the zone along the tangent, the touch an exit (ray cast:
        // the sides halfway to the neighbours, the segment's ends among them)
        "chain 2 5 6 4 4 1 0 0 2 3 2 3 2 1 3 1 3 4 3 8 1 3 0 5 0 4 1 1 0 4 4 2 6 3 2 6 4 3 1 1 1 4 1 1 0 2 3 2 1 3 6",
        // The session on f8c19412 (2026-11-16), the locus target: a chain moved whole, a
        // sliver between a line and an arc tangent to it at the circle's grid angle π, the
        // arc ending 1.2e-8 rad before it; that grid point the arc's own, the ring back
        // along the line (edges: a grid point within the zone of an end is the vertex)
        "chain 1 4 4 5 4 4 0 5 4 2 4 3 4 4 2 3 2 0 3 4 5 2 6 3 6 5 2 3 4 3 2 3 4 6 4 1 1 3 0 4 5 2 2 4 1 0 1 7 1 1 1 1 3 6 6 4 2 1 4 1 5 5 4 2 2 1 3 1 2 3 2 2 2 2",
        // The nightly of 2026-11-16 (run 43831843168, locus): a plate's top 1.9e-4 over a
        // box's, either plane holding both; each order took its first operand's plane, and
        // the union's section across the box's edge bent one way round (pipeline: the
        // plane nearest the group's points)
        "solids 1 6 3 4 0 3 0 3 3 3 3 1 1 4 2 0 4 0 4 3 0 0 0 2 8 4 14 11 3 1 0 0 4 3 4 1 3 2 3 3 13 5 6 0 3 3 1 0 1 1 3 1 3 4 2 2 4 2 10 14 9 1 1 8 2 2 1 3 1 4 0 3 0 2 7 3 9 10 9 8 1",
        // The 10K session on 39788958 (locus_solids): a hull's top along a flat
        // tetrahedron 2.1 tolerances thick, its faces meeting at a knife edge, a piece of
        // the top within the zone of both (pave: the sandwich whether the two meet or not)
        "solids 1 6 4 3 0 1 3 0 1 0 2 0 0 1 4 1 2 4 4 2 1 3 6 8 9 14 2 1 3 0 4 3 2 3 4 1 4 4 2 4 3 -2 6 12 2 1 1 3 2 3 2 1 4 2 1 2 2 2 4 1 7 0 7 2 0",
        // The 10K session on 39788958 (locus): a box's bottom in a hollow box's by its
        // front corners' gaps of 3.5e-5, the hollow box's edge crossing the front edge
        // 2.15e-4 off, apart by the tolerance alone (incidence: two edges meet within the
        // tolerance and both edges' gaps)
        "solids 0 2 4 0 2 0 3 3 2 -1 13 11 9 3 3 2 3 4 3 4 3 4 2 0 2 1 2 14 -1 0 5 1 1 0 1 4 0 1 0 4 1 2 10 3 4 16 1 2 3 1 5 2 0 4 4 1 3 2 0 2 1 6 12 7 13 0",
        // The 10K session on 415e356d (locus_solids): a plate's top and a box's side at
        // right angles sharing four merged vertices, one 1.8e-4 below the others' line,
        // taken for one plane (pave: planes at an angle meet along their own line)
        "solids 1 4 3 2 3 4 0 4 2 3 2 2 2 0 3 2 11 2 11 9 2 3 0 2 4 1 3 1 4 3 0 1 2 2 9 1 3 10 0 1 2 2 4 1 2 2 3 2 2 8 1 9 13 1",
        // The 10K session on 06478dc2 (locus_solids): a hull's corner on a box's edge by
        // the segment between ends with gaps, 2.06e-4 from the edge's line with no gap
        // (pipeline: a piece's ends cover their distance from its line)
        "solids 2 2 4 0 2 0 3 2 2 14 1 10 12 3 2 0 3 4 0 4 3 4 3 1 3 9 -2 16 2 2 1 6 3 4 0 2 2 4 4 1 3 2 3 1 0 0 0 3 0 2 1 3 -2 4 10 14 2",
        // The 10K session on 06478dc2 (locus): a chain moved whole, a face's notch reaching
        // exactly onto an arc's one chord, triangulated across it, the mesh 3.66 short
        // (triangulate: the triangles' boundary is the rings)
        "chain 1 4 4 4 2 6 2 2 4 6 2 2 1 3 0 3 4 4 1 3 1 15 2 1 3 4 2 1 0 2 7 0 4 4 6 3 0 5 0 3 4 2 1 4 6 1 3 1 4 4 4 2 4 4 6 0 4 5 2 6 6 6 1 6 3 6 6 1 3 0 2 2 1 0 0 2 4 1 0 1",
        // The 10K session on b1053969 (locus_solids): a hull's ridge through a thin plate,
        // the union's slit mouth on the plate's side 9e-5 long, its middle placed with the
        // ends' gaps (planar_faces.meet: a gap's middle has no gap, as the paves')
        "solids 1 5 1 2 2 4 3 0 1 4 0 1 0 1 2 3 2 2 0 0 1 2 4 12 5 9 1 1 3 0 5 0 0 4 1 1 4 4 3 4 2 1 -1 10 3 2",
        // The 10K session on b1053969 (locus): a hull's ridge under a flat tetrahedron's
        // corner, cutting off a triangle of its bottom within the tolerance of its top
        // (pipeline: a kept piece lying on another face of its operand, refused)
        "solids 0 3 4 3 4 1 3 2 3 5 4 10 10 2 3 1 6 1 1 0 2 0 1 2 1 3 0 4 4 2 3 4 3 2 1 0 2 3 1 14 14 8 2 0 1 3 2 3 0 1 2 4 3 4 4 2 4 3 3 0 10 7 0",
        // The 10K session on 2b26eef1 (locus_solids): a chain moved whole, a box's face
        // 1.5e-4 off a plate's side plane and 2 across it taken for one plane once turned
        // (pave.faceFace: faces sharing no merged vertex do not meet)
        "solids 2 1 3 1 2 0 1 1 2 11 6 6 15 3 1 0 3 4 1 3 0 3 0 2 0 0 1 1 0 7 5 -1 10 0 1 0 1 4 1 2 3 4 1 1 0 3 3 3 0 3 1 8 3 1 0 2 1 0 4 3 4 2 0 4 4 0 1 1 2 3 1 3 2 1 4 2 1 1 13 7 13 16 0 1 3 1",
        // The 10K session on 2b26eef1 (locus): a hull's edge across a thin plate's side at
        // 15.5°, within the tolerance of it over the crossing, read as bounding the side's
        // piece (classify.wedgeSide: an edge across the fragment's plane reads no side)
        "solids 1 8 1 1 0 2 1 4 0 3 2 2 3 4 3 0 2 1 0 2 2 3 2 3 4 0 0 2 8 1 -2 -1 -2 4 3 1 3 0 3 4 0 1 2 1 3 4 1 4 0 0 1 14 3 0 10 2",
        // The 10K session on 600148f2 (locus): a hull's edge across a box's side at 28°, laid
        // in it as a slit by its ends' reach, its four uses unpaired (pipeline.pairTouching:
        // a face holding the edge across its plane pairs its own two uses)
        "solids 1 7 2 4 3 1 4 1 2 3 4 1 1 3 1 1 3 0 1 1 3 2 0 0 1 8 0 0 2 2 6 10 7 4 1 2 0 0 1 0 3 2 3 1 3 -2 10 4 6 1",
        // The 10K session on 600148f2 (locus_solids): a tetrahedron's tip just over the
        // tolerance past a box's top, its edges' crossings one merged vertex, the
        // difference's pocket touching the top there (pave.foundOn: a touch whichever
        // stage finds the vertex inside a face)
        "solids 2 1 3 2 4 1 2 3 2 0 -2 12 3 3 1 1 6 2 3 2 3 1 4 4 1 0 4 2 0 0 3 4 2 0 0 2 2 -1 2 8 5 0 3 0 0 4 2 4 1 4 1 1 6 6 8 3 2 2 1 4 4 0 0 2 0 1 2 0 0 0 3 3 2 2 3 0 -2 13 2",
        // The 10K session on c3a83ee8 (locus_solids): a trim's plane 0.4° off a face whose
        // corner lay its zone off its plane, the piece cut off at the corner within the zone
        // of the plane all over, its corner past the tolerance (classify.byCorner)
        "solids 2 0 2 0 4 1 3 0 0 5 0 1 2 1 2 6 11 7 3 1 1 4 1 3 1 1 1 3 2 4 0 0 2 3 3 0 1 0 2 2 8 1 6 1 3 1 6 2 0 1 2 2 4 2 4 1 2 0 4 3 3 3 4 2 0 0 0 8 1 13 3 9 7 2 0 0 0 1 6 2",
        // The 10K session on c3a83ee8 (locus): a plate less a plate nudged against it, an
        // L-shaped wall under a top whose corners lay 1e-4 apart in height, refused inside
        // out by the checker's own fans (integrals.shellSense, the one measure)
        "solids 2 2 4 1 4 2 4 2 1 4 9 10 15 1 2 2 2 4 1 4 1 4 3 2 11 10 6 14 1",
        // The 10K session on 0fce3ff4 (locus): a box less a hull, then a plate turned and
        // nudged at a tolerance of 1e-4, a face of each at the other's plane by its reach
        // to rounding; made one way round and refused the other (canonical.either, the
        // nearly-coplanar warning refusing nothing, edge-edge off a segment unasked,
        // edge-face deciding both ends)
        "solids 0 0 2 1 3 2 4 1 0 1 1 1 3 10 2 9 2 1 1 8 4 2 2 2 2 3 1 4 1 3 4 3 2 2 3 3 1 1 4 1 3 2 4 3 1 3 3 12 -2 4 1 2 2 1 3 0 3 1 4 0 0 1 2 12 3 10 8 0",
        // The 10K session on a5301ce8 (locus): a hull's edge 2.7e-5 from where two boxes'
        // faces meet, the union's section lines drawn through a merged vertex past the
        // tolerance off one's plane, their edges made with no gap (pipeline.coverFaces)
        "solids 1 8 3 3 4 1 3 1 2 2 2 0 3 1 0 4 1 1 0 2 4 0 0 0 0 2 2 3 1 11 2 8 3 0 -1 0 0 6 8 2 0 0 2 3 4 2 3 2 2 8 8 1 14 0 2 0 1 3 1 4 1 4 3 1 3 -1 5 3 1",
        // The 10K session on a5301ce8 (locus_solids): a hull's edge through a flat
        // tetrahedron within the tolerance of its top and bottom away from its knife edge,
        // no merged vertex there, the union pinched (pave.knifeBlocks)
        "solids 3 2 3 1 3 4 3 1 4 1 3 4 3 12 3 11 9 3 0 0 0 -1 11 2 1 1 8 2 3 4 1 0 2 1 3 4 0 4 1 3 3 4 0 2 3 1 3 4 2 1 1 3 3 1 4 3 3 2",
        // The 10K session on 8db70212 (locus_solids): two pieces sharing a corner, one's
        // bottom in a plate's bottom; the union's inner edges went in the operands' order,
        // a slit left one way round, a loop of the corner the other, whose kvh took the
        // other piece's vertex (simplify: inner edges whole; kevSpur kept a vertex's coedge)
        "solids 1 4 2 4 0 3 1 3 2 3 4 1 4 2 2 1 1 1 0 1 2 10 3 1 0 1 4 2 4 2 3 3 3 2 13 5 9 1 3 1 6 0 4 0 0 0 2 3 1 1 0 3 1 2 0 1 4 1 3 2 2 14 12 6 10 1 1 2 0 4 0 3 3 4 3 2 2 7 5 2 1",
        // The nightly of 2026-11-18 (locus): a sheet grown 1.5 with miter joins, limit 2,
        // a corner at (3 - √3, 3 - √3) whose miter reached exactly the limit, capped by a
        // rounding as drawn and mitered turned (offset: a reach within the zone of it)
        "chain 3 6 4 2 5 2 1 4 4 5 4 3 3 6 4 4 4 4 2 3 5 1 6 1 4 4 3 1 1 3 3 3 2 4 2 3 8 5 6 3 5 2 0 0 2 0 6 5 2 3 2 6 2 4 1 3 0 3 1 0 1 2 2 1 2 0 1 0 1 3 3 6 1 5 3 1 2 3 3 4 0",
        // The 10K session on 6007ab01 (locus and locus_solids): a hull's corner on a box's
        // edge 2e-5 from the box's corner, the edge between them collapsed into the box's
        // corner and the hull's edge moved there 2.0138e-5 off its line with no gap
        // (simplify.coverLine, its rounding too)
        "solids 0 0 4 3 4 0 1 0 3 6 3 2 5 7 4 3 2 1 6 3 3 2 1 1 2 1 2 0 1 1 3 3 0 3 3 0 1 3 3 3 2 4 3 0 3 1 7 1 4 0 4 2 4 0 1 4 1 2 4 0 2 2 1 1 3 0 0 3 1 1 1 3 1 9 1 1 0 3 4 2 4 2 4 1 2 -2 7 0 6 0",
        // The 10K session on 0949c72f (locus): a ray 3.3e-6 from the vertical edge where an
        // intersection's two regions touch, at 13° to one's face there, met that face 1.4e-5
        // along from the others; two places, the side between them on the boundary, and the
        // one by the edge a touch (raycast: places the segment stays on the boundary between
        // are one)
        "chain 1 5 4 2 1 6 2 2 5 1 6 2 1 1 1 2 3 3 1 3 0 3 2 0 3 7 6 3 3 5 1 1 0 1 0 1 1 3 2 2 1 0 0 3 3 3 4 3 3 6 2 5 6 4 5 2 1 5 2 1 5 2 4 1 3 0 4 1 0 1 1 0 1 3 8 5 3 5 2 4 5 2 1 0 1 3 2 0 5 4 0 1 1 1 3 4 3 4 3 1 1 1 3 2 3 3",
        // The nightly of 2026-11-18 (run 44376458944, on 0949c72f): a hull's bottom and a
        // plate's 1.8e-4 apart, one plane at a tolerance of 2e-4; the plate's edge 2.013e-4
        // from a corner under the hull's bottom, 2e-5 from it in the plane, welded on by
        // the imprint (pave.apartInPlane: refused)
        "solids 1 6 3 0 2 0 2 2 4 0 2 4 4 2 0 3 2 0 0 3 0 2 2 2 4 0 7 2 2 3 2 2 3 2 3 1 2 3 3 2 0 3 4 0 2 2 0 4 1 2 1 2 3 0 2 1 2 12 4 11 10 0",
        // The nightly of 2026-11-18 (run 44393151795, on 1847b212): a hull's edge touching a
        // box's back face along a line, an edge of each there; a face through that line
        // read the box's alone, outside, its sections inside the hull (classify: the
        // seams read every solid's wedge)
        "solids 0 0 2 1 2 1 4 0 1 3 1 1 -1 -1 8 3 3 1 5 1 2 0 1 1 2 4 2 0 2 3 2 1 1 0 1 1 6 1 0 7 0 1 2 3 4 0 2 0 1 3 3 2 0 1 2 0 3 1 8 0 0 0 0 0 0 4 1 3 2 2 2 0 0 3 2 3 3 3 3 2 4 0 4 0 0 8 0 2 2 1 10 3 10 12 0",
        // The 10K session on d5d78c4b (locus and locus_solids, bc): a difference kept a
        // spike whose root was a triangle 2·xsect a side under a plate, a wall thinner than
        // the tolerance, which the topological pinch test made (pipeline: the overlap rules
        // on a result nearer than its minimum feature size)
        "solids 0 2 3 1 4 2 4 2 2 14 13 -1 12 3 3 2 1 3 2 4 3 4 2 1 10 7 12 14 2 2 1 7 1 4 1 3 2 4 3 3 0 1 4 1 3 0 1 3 1 4 3 1 0 3 3 0 11 1 3 0 2 1 8 2 4 2 3 4 3 1 1 3 4 0 1 3 3 1 3 3 1 0 2 4 3 3 2 2 3 3 -1 8 5 2",
        "solids 0 2 3 1 4 2 4 2 2 14 13 -1 12 3 3 2 1 3 2 4 3 4 2 1 10 7 12 14 2 2 1 7 1 4 1 3 2 4 3 3 0 1 4 1 3 0 1 3 1 2 3 1 0 3 3 0 11 1 3 0 2 1 8 2 4 2 3 4 3 1 1 3 4 0 1 3 3 1 3 3 1 2 2 4 3 3 4 2 3 0 3 2 5 2",
        // The sessions on 3681979b (locus, bd): results keeping features nearer than their
        // minimum size, a hull's tip a plate cut off as a tetrahedron as high as the
        // tolerance among them, whose faces the overlap rules found meeting away from their
        // boundaries (pipeline.nearRules: refused below the feature size, not invalid)
        "solids 3 0 4 2 2 4 2 2 4 3 3 4 1 10 7 6 15 3 2 1 7 1 0 3 1 0 1 4 3 3 3 4 1 3 2 2 1 2 1 0 0 1 3 3 7 10 11 1 0 7 0",
        "solids 1 8 1 4 3 4 3 3 2 2 3 3 4 0 1 0 1 1 3 1 1 3 4 4 2 1 2 0 1 2 1 2 13 4 15 2 1 2 1 4 1 2 1 3 0 2 0 1 4 8 5 13 1 1 0 1 4 0 1 1 3 1 1 7 10 9 2 0",
        "solids 1 4 1 2 4 2 2 0 0 0 2 1 4 2 1 2 3 -1 2 11 2 1 2 2 4 1 4 0 1 1 2 12 12 13 6 1",
        // The sessions on 3681979b (locus, be): a hull's bottom edge on a wall's bottom face,
        // the wall's edge on the hull's side, the union's faces differing with the operands
        // swapped (planar_faces.alongBefore: two at one position along the faces' line by
        // the points themselves)
        "solids 1 5 3 1 4 3 3 2 0 3 0 4 4 1 1 3 0 3 2 12 6 10 8 3 0 1 0 -1 14 6 2 3 1 5 0 2 3 1 2 3 1 0 1 2 13 7 6 11 1",
        // The nightly of 2026-11-19 (run 44517115658, on 3681979b): two boxes' union less a
        // tetrahedron kept a vertex 3.7e-5 from a feature it does not meet, under the
        // minimum feature size, and faces the overlap rules found meeting away from their
        // boundaries (bd, pipeline.nearRules: refused below the feature size)
        "solids 0 0 2 3 4 1 3 1 2 -1 0 4 4 2 3 0 1 4 0 3 3 4 1 2 -1 0 1 10 0 2 3 2 3 2 3 4 1 2 3 4 0 4 0 1 2 3 1 2 16 1",
        // The sessions on ab354a0a (locus, bh): a hull's side piece, one corner the
        // tolerance to rounding over the hull's bottom and another eight tolerances over
        // it, refused at the first in the hull's intersection with a plate and made in the
        // plate's with the hull (pipeline.lyingOn: the corners one decision, a corner
        // clearly off the plane deciding it)
        "solids 2 1 4 2 3 1 4 3 0 0 2 1 -2 12 -2 3 3 3 1 7 3 4 0 4 0 2 1 3 0 1 1 0 2 3 4 4 4 0 1 1 3 1 2 5 9 5 6 1",
        // The sessions on ab354a0a (locus, bg): a plate turned by the angular tolerance less
        // a box whose top lay the tolerance over the plate's edge; in the band from that
        // edge to the two tops' true line the plate's top is under the box's, and a ray
        // from the pocket read the nearer, a point outside the difference inside
        // (raycast.onePlace: two meetings within the faces' reach are one place)
        "solids 2 2 4 2 4 0 4 0 0 5 1 11 12 11 10 2 1 0 0 3 1 4 1 3 0 0 0 1 11 -1 9 4 1",
        // The nightly of 2026-11-19 (run 44568960243, on 7ab7aaf2, bi): a triangle grown by
        // 2e-5 with bevels, a line of the last sheet through the corner one bevelled; the
        // intersection's boundary pieces about it, 2e-5, 1.8e-5 and 1.6e-5 long, merged into
        // an edge through that corner, a vertex of the same loop (sketch boolean's
        // mergePieces: every vertex a merged edge passes within the zone of it)
        "chain 1 3 3 6 1 6 1 5 4 4 2 4 1 1 10 2 3 3 4 0 3 4 5 3 5 1 3 0 3 1 1 3 0 1 0 1 4 4 6 3 2 2 6 6 1 1 6 1 3 5 0 3 2 1 0 0 2 3 1 2 1 3 6 2 4 0 1 6 1 2 1 4 4 0 0 2 8 1 5 1 2 4 3 0 3 1 6 4 3 5 2 6 4 1 2 0 2 3 3 3 1 2 1 4 3 8 0 6 3 3 5 3 2 2 1 4 1 0 2 1 6 4 3 4 1 0 1 1 1 1 2 4 2 1 0 1 2",
        // The nightly dispatched 2026-11-19 (run 44568960243, on 7ab7aaf2, bj), the overlay
        // target: an island's ray through a circle's lowest point, the circle's vertex a
        // rounding west of it; the piece 4.4e-16 wide between them read on the east half by
        // its middle's angle and nested the island in the circle (overlay.ArcPieces: a
        // piece's side by its ends)
        "overlay 3 2 0 1 0 3 0 0 0 0 10 7 3 4 0 1 1 0 13 9 7 5 1 1 2 0 19 1 3 5 0 0 0 4 21 6 5 1 1 0 0",
        // The sessions on ab354a0a (locus_solids, bf): a hull's edge laid in a box's bottom
        // along its edge at 1e-6 rad, one corner on that edge and the other 2.06e-5 from
        // its line, off it, 7.3e-6 from the edge's piece between merged vertices in the
        // bottom's plane, welded on by the imprint (pave.sectionsApart: a piece left on
        // a face against the face's own blocks too, refused)
        "solids 0 0 4 0 3 0 4 0 1 1 2 0 0 0 7 3 0 1 0 -1 16 -2 3 1 5 3 0 0 0 2 3 4 3 2 2 0 0 3 0 0 0 1 7 0 1 2 1 14 3 11 16 1",
        // The session on 9fb6daae (locus_overlay, 2026-11-20, bk): an arc's end at 5e-324,
        // the least double east of its circle's highest point, which the product with the
        // radius 0.25 rounds onto that point's radius; no cut was made there and the arc's
        // west half was told east by that end, so the crossings counted for a point inside
        // were one too many (overlay.Place: an extreme's cut by the ends' x against the
        // centre's, as a piece's side is)
        "overlay 3 1 1 3 19 5 3 5 0 1 5 18 1 1 2 1 1 1 0 2 1 1 2 2 7 1 5 3 5 1 1 24 1 1 15 4 1 14 1 1 0 19 5 0 6 1 1 0 1 2 0 0 1 2 0 1 1 1 3 2 1 1 3 1 1 0 1 1 3 23 24 1 11 20 1 24 5 1 2 1 1 2 0 0 2 1 0 2 2 8 11 14 5 15 11 7 1 2 4 23 13 2 3 14 5 15 14 6 7 3 2 1 14 3 3 3 0 4 2 1 1 3 1 1 2 0 1 3 1 1 3 0 1 2 0 2 3 0 0 7 14 1 3 0 0",
        // The session on 6f0faa84 (locus, 2026-11-20, bl): a hull's top at the angular
        // tolerance to a plate's, two of its corners 1.8e-4 under the plate's top and on
        // it; the strip of the plate's top between the corners' line and its edge lies
        // either side of the hull's top, the seam along that line was passed over as the
        // faces are parallel, and a ray kept the strip (classify.pieceSide: a section shows
        // no side only of a face in one plane with the fragment's, as the paves have it)
        "solids 2 2 4 1 2 3 4 1 0 0 1 0 10 3 -1 16 3 1 1 7 0 3 1 4 3 4 2 3 4 0 1 1 1 4 1 2 0 4 0 1 4 0 1 5 2 7 1 11 13 0 3 2 2 3 1 3 1 3 1 3 0 3 2 2 0",
        // The session on 8a0a4a2c (locus, 2026-11-20, bn): a slab a plate cut from a hull,
        // an edge of its top the hull's, 1.8e-4 over the top's plane, under a second plate
        // whose bottom is 7e-5 over that edge and 2.5e-4 over the plane, 2.7e-7 rad off
        // parallel; the paves took the two faces to meet along the edge and the top's side
        // of the bottom was read from the turn between them, into the plate
        // (`unclassified`; pave.hingedWithin: parallel faces meet along their merged
        // vertices' line only within the tolerance of each other there)
        "solids 1 7 1 3 1 1 4 4 2 3 4 3 0 2 2 2 4 4 2 0 0 1 2 3 3 11 14 8 9 3 2 2 0 3 1 4 2 4 0 3 7 0 2 0 0 14 4 10 8 2 2 2 2 3 1 3 2 4 1 1 6 12 3 15 0",
        // The nightly of 2026-11-20 (run 44729658253, locus, bm): a sheet shrunk by 1 with
        // round joins, its arc of radius 4.1 ending 0.0012 rad short of the point to +x of
        // its centre, where the sweeps of the sheet's arc met; the piece between, within
        // the zone of its chord, was made a line 6e-4 rad off the circle's tangent, and
        // the bevel beside it of the offset by 1.5 that followed came 9e-4 short: 82.93347
        // in place, 82.93419 turned (overlay.piece: an arc piece keeps its circle, one
        // edge with a line between its ends only where there is one, `mergeLenses`)
        "chain 2 6 5 5 1 0 1 4 6 2 6 5 0 1 4 2 1 1 0 2 3 4 7 2 1 5 3 6 1 3 4 6 2 0 1 6 5 2 4 2 4 4 1 3 0 2 3 0 1 7 0 5 3 4 6 2 4 6 5 0 2 3 4 5 1 2 0 4 4 4 2 3 4 0 1 4 -2 0 4 1 8 3 2 2 5 0",
        // The bm prototype's session (locus_overlay, 2026-11-20, bo): a line through a
        // circle's lowest point, on an island's ray, welded with the circle 1.8e-15 east of
        // that point and 4e-15 over the ray; the circle's arc into the vertex has a piece
        // down to the lowest point and one up to the vertex, and the first was ordered
        // against the line by their exact crossings, the second about the vertex: three
        // hits each nearer than the next, and the island placed west of the line
        // (overlay.orderAtSharedVertex: both pieces share the arc's end past the lowest
        // point, `Hit.past`)
        "overlay 3 2 0 24 11 6 0 0 1 0 13 5 1 0 0 0 2 1 8 24 23 1 14 3 1 20 10 2 7 2 1 7 24 4 12 6 1 20 6 4 12 7 6 4 2 1 3 0 1 1 0 0 4 1 0 2 1 0 4 3 0 1 1 0 4 2 0 1 8 6 15 7 23 15 5 13 7 1 8 12 3 20 20 7 4 17 3 24 1 8 4 19 8 1 3 0 1 2 1 2 0 0 1 0 1 3 1 1 4 0 0 3 1 0 1 1 1 2 0 18 12 1 0 0 1 1 4 3 7 3 7 17 1 7 9 1 9 13 1 4 1 0 4 3 1 1 1 1 3 0 1",
        // The nightly of 2026-11-20 on 22662066 (locus_solids, bp): a box's side 3
        // tolerances off its cavity joined with a plate's side 1e-4 inside it (one face in
        // the plate's plane, the box's edges 1e-4 off it), then a hull whose corner lies
        // on the box's top edge, 1.5e-4 from that face's plane and 2.5e-4 from its edge,
        // the corner's foot on the edge's footprint: off the face. Edge–face left the
        // crossing of the hull's edge from the corner to vertex–face by the plane alone,
        // and the hull's section of the side ended inside it (`unclassified`;
        // pave.edgeFace: the crossing is an end's only where the end is on the face)
        "solids 2 1 2 2 4 1 2 2 1 11 3 1 14 2 1 3 1 5 2 3 4 3 1 4 0 1 4 1 0 0 4 2 0 1 1 7 3 4 2 2 2 4 0 4 4 3 4 3 0 3 0 1 4 3 3 1 2 1 2 3 -2 10 5 2",
        // The session on 5c1e164e (locus, 2026-11-20, br): a tetrahedron two of whose
        // opposite edges are three intersection tolerances apart, cut by a hull to a strip
        // 3e-3 wide along its upper edge; its two upper faces' parts there, 1.2e-4 rad
        // apart and 1.6e-7 off each other's planes, were merged, and the face made of them
        // lay on the lower face between the two edges it met it along (`faces_intersect`;
        // simplify.sameDomain: one plane record is one plane, as the paves decided it)
        "solids 1 6 1 4 1 3 3 4 4 0 1 1 4 1 4 4 3 3 1 4 1 2 0 0 4 7 2 0 0 -1 -1 4 3 1 3 2 5 2 3 4 1 0 1 4 2 4 1 2 5 14 4 2",
        // The session on 0856d7ba (locus, 2026-11-21, bs): two hulls, an edge of each along
        // the other's 1.67e-5 apart, their corners 4.15e-5 apart; the piece between the
        // corners, one edge of the result, took the first operand's line, and a corner of
        // a face 4e-5 across beside it was a sliver on the second hull's line and not on
        // the first's: the intersection made one way round and refused the other
        // (pipeline.Provenance.blockLines: the line of the hull whose faces the result
        // keeps along the piece)
        "solids 1 6 4 1 3 4 0 2 3 2 1 4 4 0 3 2 0 3 0 0 3 1 -2 0 11 15 1 1 1 6 3 4 1 1 4 3 4 0 3 0 0 4 0 1 2 3 3 0 0 2 0 1 4 5 12 6 1",
        // The session on 0856d7ba (locus, 2026-11-21, bt): a wall cut by a hull, its cavity a
        // pocket open through the cut face, and a second hull's face 3.3e-5 from the corner
        // where the pocket's ceiling and side meet that face (a tolerance of 2e-5). The
        // chord between its crossings of the mouth's two edges, over the open mouth and
        // 1.5e-5 from one of them, was made a section of the cut face, and the piece of
        // the hull's face in the pocket was inside by that seam and outside by its other
        // two (`unclassified`; pave.lies: a chord across a notch is beside the face). The
        // chain's first step was refused `at_tolerance` by edge–face until 955002cb
        "solids 3 1 4 3 1 2 0 2 4 4 1 3 1 0 2 11 12 3 1 1 8 0 2 0 2 4 4 0 2 4 4 4 4 3 2 2 0 3 0 0 2 3 3 2 4 1 1 0 3 2 2 2 1 1 7 2 0 3 2 4 0 2 1 1 0 4 4 4 1 0 1 2 4 1 2 2 3 0 2 1 2 -1 0 -1 10 0",
        // The session on 6f83a2ff (locus, 2026-11-21, bv): a sheet grown by two zones and
        // cut by another to a strip two zones wide and one long, its ends askew, a sound
        // sheet (its features apart past the zone); extruded, a wall whose sides lay within
        // the intersection tolerance of each other and whose end face lay in its side's
        // plane by its corners (`faces_intersect`: the sweep asks the overlap rules of a
        // solid with features nearer than its minimum size, as the boolean does of its
        // result, and refuses what they find, `below_feature_size`)
        "chain 1 5 2 2 6 6 2 0 2 5 6 0 3 1 1 0 3 3 3 4 1 1 10 3 6 0 2 5 1 5 2 4 2 5 2 6 0 6 4 3 1 3 1 4 2 6 0 2 4 2 0 3 6 0 2 4 5 6 3 3 3 3 1 0 1 1 0 0 2 3 5",
        // The nightly of 2026-11-21 (run 44897239263, locus, bu): a sheet grown by two
        // zones with square joins, less another sheet, extruded. Its corners were folds: a
        // side 2.1e-5 long 64.7° off its long neighbour, its far end 1.9e-5 over that
        // neighbour's line and 9e-6 back, and a side 3.8e-5 long 31.8° off another, 2e-5
        // over it and 3.2e-5 back. The overlap rules overlaid each narrow face with its
        // neighbour in the narrow face's own plane, by which came first (`faces_intersect`
        // at the first, planar_faces.Holder: in the plane that holds both, it is within
        // the zone of their edge); the second covers its neighbour past the zone, and the
        // sweep refuses it (`below_feature_size`). The difference was refused as a sliver
        // until f9efed3d kept its arc piece's circle
        "chain 3 4 5 4 4 0 4 2 4 0 2 1 3 1 2 3 5 0 0 5 6 5 2 5 4 4 4 2 3 4 4 2 7 2 1 2 3 3 6 3 4 2 3 5 2 1 0 1 0 0 4 1 1 0 4 3 2 3 4 1 1 10 3 10 4 3 0 0 2 5 0 1 6 2 2 5 0 0 2 3 1 3 1 1 1 1 4 3 4 4 4 3 0 3 6 2 4 2 3 2 4 1 1 1 1 3 6",
        // The bv prototype's locus 10K run (2026-11-21, bw): a sheet of three rings, two
        // arcs of one leaving (2, 0) 7.1° apart, curving the same way, the flatter one's
        // single chord across the other's polyline; the triangulator took the crossed
        // outline, the region between the chords covered twice, and the extrusion's cap
        // had a side used once (triangulate.expectNoCrossing: refused, the arcs refined)
        "chain 3 3 6 0 4 3 1 5 4 4 1 1 1 6 5 4 2 2 5 6 1 0 1 2 1 5 3 4 3 2 4 4 4 4 1 4 4 2 0 4 3 2 1 1 1 1 2 0 3 1 3 1",
        // The bw prototype's locus 10K run (2026-11-21, bx): a box joined with a plate (zone
        // 1e-4), then with a hull whose sloped face the plate's edge runs along 2.12e-4
        // below; the edge's gap was set to its height over the face's plane as the plane
        // measured it, and the checker, projecting onto the face, measured 5.5e-16 more
        // (`edge_off_surface`; pipeline.coverFaces: the gap carries the height's rounding)
        "solids 0 2 3 3 4 2 4 1 2 -2 2 0 4 3 2 2 0 2 1 4 2 3 2 0 1 2 2 9 3 2 1 2 6 0 2 1 7 2 1 1 1 3 0 1 3 4 0 4 1 1 4 0 4 2 3 0 2 4 0 1 1 0 2 0 2 4 3 3 11 0",
        // The nightly of 2026-11-21 (run 44939579466, locus_solids, by): (a plate ∪ a wall)
        // and a hull turned over it, the hull's top 1.5e-4 under the wall's and their sides
        // in one plane; the slab the hull cut off the wall's side had its top edge a block
        // of an edge of each, a region of both on either side, and took the first
        // operand's line; the corner triangle a sliver on the hull's line only: the
        // intersection made one way round, refused (`sliver_face`) the other
        // (Provenance.blockLines: the finer zone's line, refused alike)
        "solids 2 1 3 2 4 1 2 2 1 8 3 10 14 2 1 3 1 5 2 3 4 3 0 2 0 1 4 1 0 2 4 2 0 1 1 7 4 1 2 2 0 4 0 4 4 3 4 3 0 3 2 0 2 3 0 4 2 0 1 0 2 3 -2 10 5 0",
        // The first ReleaseSafe session (2026-11-22, a1444371, locus, cc): a sheet offset
        // 2e-5 and intersected with another, extruded 3; the sheet kept a strip 2e-5 wide,
        // the solid a side face that wide, and the section at 1.11 dropped the trace across
        // it (its middle the zone from both the face's edges, to rounding) and lost a face
        // of 0.58 (section.Section.piece: a piece in the face by its loops)
        "chain 1 3 5 5 3 0 0 5 1 0 1 3 3 4 4 2 5 1 1 10 1 6 0 2 8 6 2 3 3 1 4 2 1 0 6 3 4 0 4 2 6 4 4 3 2 3 1 2 0 2 1 0 0 8 3 2 3 5 2 5 4 3 2 5 4 5 4 6 6 1 4 4 1 3 1 1 0 1 1 1 1 4 1 2 1 1 2 1 2 3 3",
        // The first ReleaseSafe session (a1444371, 2026-11-22, locus_solids, cd): a hull
        // less a box, cut by a plate whose top crosses the hull's face 9e-5 under the box's
        // bottom edge, parallel to it; of the chain of four vertices along the face, the two
        // on the box's edge exactly as far from the chord, and the join split it at the one
        // the rounding put farther: every vertex kept in place, two edges joined moved whole
        // (simplify.decide: split at every vertex as far to rounding)
        "solids 1 6 1 2 2 1 0 4 2 0 0 1 4 0 2 4 0 4 4 2 2 1 -1 14 0 3 2 2 0 1 4 0 1 2 3 3 3 -1 6 6 14 1 2 2 1 3 1 4 0 2 1 1 7 -2 6 5 2 0 3 1",
        // The first ReleaseSafe local session (2026-11-21, a1444371, locus.2, ca): a hull
        // and a wall turned 0.3, joined, then joined with a box whose side lies 1.5e-5 from
        // the wall's, the two sharing a region; the group's plane was the one moving its
        // kept fragments least, and the region counted as the first operand's copy alone:
        // A ∪ B took the wall's plane and B ∪ A the box's, the section across the face one
        // edge one way round and two the other (Provenance.moved: both copies count)
        "solids 1 5 2 1 2 3 1 2 2 1 3 2 0 1 0 3 4 0 3 3 3 10 3 14 10 2 2 3 1 5 2 3 4 0 1 2 0 1 3 0 1 3 1 12 -1 12 0 3 0 1 3 1 3 1 4 3 2 3 4 -1 15 2",
        // The ReleaseSafe session on a1444371 (2026-11-21, locus, bz): (a hull ∪ a plate 5e-5
        // thick) ∩ a second hull kept the plate's corner and a wedge of the two hulls,
        // touching along the corner's edge; one of the edge's four uses a hull's face at 24°
        // to it, holding it by reach, and the faces did not pair (`edge_coedge_count`;
        // pipeline.pairTouching: a face alone across its plane read by its bi-normal)
        "solids 1 5 0 2 3 3 4 4 2 2 3 1 4 3 1 0 1 0 1 0 1 6 10 5 9 2 2 3 0 4 1 1 3 2 3 4 2 0 1 1 0 6 7 15 0 1 1 5 1 2 2 0 1 0 3 3 3 4 4 0 2 2 3 2 2 0 6 3 13 2",
        // The nightly of 2026-11-21 on 1ade5090 (run 44955501203, locus_solids, ce): (a
        // plate ∪ a wall) ∩ a hull; a section line 4.9e-4 long across the wall's side y = 1
        // at 8°, the side's pieces either side of it, and in a hull's face at 33° as a slit,
        // both by reach: four uses, two planes across, did not pair (`edge_coedge_count`;
        // pipeline.pairTouching: each plane across the edge pairs its own two uses)
        "solids 2 1 2 0 4 1 2 2 1 8 3 5 14 2 1 3 1 5 2 3 4 4 0 2 0 0 4 1 0 2 4 2 0 1 1 7 1 4 2 2 3 4 0 4 4 3 4 2 0 3 0 0 4 3 3 1 2 1 2 1 -2 10 5 2",
        // The first ReleaseSafe locus session (a1444371, 2026-11-21, cb): two arcs crossing
        // at v and a line 1.24 zones from v crossing each 0.9 of the zone off the other's
        // circle; each arc's piece from v ran to a vertex cut onto it 0.9 of the zone off
        // its circle, and the order about v by the circles' tangents was the other way
        // round from the pieces' ends: a map of genus one (overlay.leaving: along the
        // arc through the piece's ends)
        "overlay 3 2 2 7 5 14 2 16 20 4 2 1 6 3 23 6 23 0 7 4 12 3 23 0 5 3 0 0 1 3 1 3 1 1 3 3 0 2 1 1 3 1 1 1 3 0 1 6 11 18 3 15 5 1 15 20 1 20 6 6 24 17 6 3 10 5 1 0 0 2 2 0 3 3 0 2 1 1 4 0 1 1 2 0 2 2 8 15 22 2 1 8 7 23 20 3 5 21 3 8 5 5 24 22 3 0 7 1 14 21 2 1 0 0 2 3 1 4 0 1 4 0 0 2 2 0 4 1 1 1 3 1 1 0 1 0 20 11 5 0 0 1 2 2 8 22 6 3 8 21 8 0 8 4 7 8 4 22 13 3 0 24 1 12 15 6 5 8 1 3 3 0 2 3 1 3 1 1 1 0 0 4 3 1 4 0 1 1 1 1 4 3 0 1 8 1 10 4 10 19 8 21 20 5 22 14 3 2 6 4 7 6 4 3 14 3 22 23 3 1 2 1 4 3 1 3 1 0 4 3 1 3 1 1 2 0 1 3 3 1 3 3 0",
        // The cd fork's solids fuzz run (2026-11-22, cg): a tetrahedron's apex on a hull's
        // face 2.83e-5 inside its edge, the tetrahedron's edge from it lying in the face's
        // plane across that edge, its faces along it one above the plane and one below; the
        // piece of the edge on the face a spur of its fragment, whose two runs read it
        // inside and outside (`unclassified`; classify.bySeam: a spur decides nothing)
        "solids 1 4 2 4 0 3 3 3 0 4 0 0 2 1 1 3 0 1 -2 15 3 3 1 8 1 2 2 1 0 3 1 1 1 4 4 3 3 0 2 3 2 4 3 4 2 1 1 4 1 3 12 13 12 13 0",
        // The cc fix's locus 100K run (2026-11-22, cf): a sheet of three rings, two arcs
        // leaving (0, 1) curving the same way, each to a point of the line from (0, 1) to
        // (3, 3), each one chord along that line; the region between them and the line,
        // extruded 3, had a cap of three points of one line, meshed as one triangle of no
        // area (tessellate.foldsBack: the fold pruned as a spike, the arcs refined)
        "chain 3 8 0 1 2 5 0 1 3 3 4 3 3 5 5 2 2 0 2 1 0 0 4 2 2 3 4 2 8 2 6 1 5 4 6 1 5 4 4 6 0 4 5 0 4 4 1 0 1 1 3 0 3 1 1 0 4 3 4 4 0 5 1 4 3 0 0 1 1 1 0 3 4 1 2 1 1 3 3",
        // The first ReleaseSafe session (a1444371, 2026-11-21, locus.3, ci): two hulls
        // joined, the second turned 1e-9 rad, its face in y = 4 nudged 2e-5 out, then
        // intersected with a box whose side is y = 4; the face, hinged along its edge where
        // that lay within the tolerance of the side, read by its turn inside the box,
        // though every corner of it lay outside (`unclassified`; classify.cornersSide)
        "solids 1 8 3 3 3 2 1 1 1 0 3 0 3 3 2 2 1 1 0 0 4 4 1 4 1 3 2 0 0 2 1 -2 5 5 9 3 1 1 7 1 3 0 4 3 1 0 4 0 2 4 3 1 4 4 4 1 0 4 4 0 0 3 8 2 2 7 8 7 0 3 0 2 4 2 4 0 4 1 2 1 0 4 14 2",
        // The cf fix's locus 100K run (25411cf5, 2026-11-22, cl): ((a hull ∪ a hull) less a
        // hull) with a hull whose top lies 8.2e-5 under a fin's tip; the fin's faces over
        // the top two fragments of one triangle, both kept by the union, a fin of no volume
        // whose edges did not pair (`edge_coedge_count`; refuseLyingOnOwn: refused
        // `below_feature_size`, the fragments over the same pieces)
        "solids 1 6 4 1 2 2 4 0 0 0 0 4 1 0 3 0 0 2 1 4 3 2 0 12 5 16 3 1 1 6 3 4 3 2 2 4 1 4 4 4 4 2 4 0 2 2 1 2 3 0 0 0 2 -1 12 0 16 0 1 1 7 3 4 3 2 1 0 1 3 0 3 2 0 2 3 0 1 0 3 4 1 4 0 1 1 3 5 -1 0 14 1 1 1 6 3 3 2 0 0 2 4 3 0 0 0 0 3 1 2 0 3 0 2 1 5 13 3 10 2",
        // The ReleaseSafe audit batch B's locus 100K run (2026-11-22, cp): a plate less a
        // hull, joined with a hull whose edge lay in the plate's side x = 2, from beyond its
        // top through a corner of the pocket's mouth and on; the face's loop ran along the
        // edge to the mouth, round it and back (a bridge and a spur), which the overlap
        // rules and the mesher handed the triangulator whole: refused as not simple
        // (triangulate.splitSlits: any step run both ways taken out)
        "solids 2 1 2 0 3 0 4 1 1 0 6 4 8 3 2 1 4 4 0 3 4 4 2 1 0 4 4 0 2 1 2 0 2 -2 2 1 2 2 3 4 0 3 1 4 1 1 10 7 -2 14 1 2 1 4 2 3 1 4 0 3 1 4 0 1 2 4 3 2 2 -2 2 3 2",
        // Batch B's locus_solids 100K run (2026-11-22, co): two hulls, the first turned a
        // half turn about x and nudged down the intersection tolerance and D27's band; a
        // block of the second's face and a section of the first measured 2e-5 and a hair
        // apart in its plane, either side of the band by the operands' order (pave.pointGap:
        // from the piece's lesser end)
        "solids 1 6 3 1 3 1 3 2 0 4 3 0 3 3 1 4 0 2 4 3 0 0 1 3 5 -1 12 11 2 1 1 6 4 3 1 3 4 3 4 1 0 3 1 3 0 1 1 1 1 2 1 3 3 6 -2 10 2",
        // Batch E's locus 100K run (2026-11-22, cq): a plate cut by a box and trimmed to a
        // slab, joined with a box whose top and side lie a hair from the slab's; the edge
        // where the slab's top meets its side took the slab's line one way round and the
        // box's the other, its faces the box's planes either way (Provenance.tiedLines: the
        // line its faces' planes meet in)
        "solids 3 0 5 3 0 3 2 1 3 2 0 4 1 -2 3 4 15 3 1 0 2 3 2 4 0 3 1 3 14 11 6 12 2 0 0 -1 1 9 4 2 0 0 2 1 3 1 2 3 3 6 11 7 4 0",
        // batch D's locus_solids 100K run (2026-11-22, cm): hull ∪ wall ∪ hull ∪ wall,
        // moved whole an eighth about (1, 2, 3) and 3e5 out; a chain of four vertices off
        // its chord by 5.135159e-6 and 5.135130e-6, split at the farther, joined three in
        // place and none moved whole, the two tied to the rounding there: 155 vertices
        // against 156 (simplify.decide: the fewest runs its lines hold)
        "solids 1 8 4 2 3 1 2 1 2 4 2 2 4 1 2 3 0 3 2 1 4 3 1 1 3 2 1 3 12 13 5 16 3 1 3 1 5 4 3 4 2 1 4 3 0 3 2 14 5 0 3 0 3 1 8 3 0 1 3 3 2 3 4 4 1 3 1 4 0 3 4 4 0 2 1 4 1 1 2 0 3 8 0 1 1 2 8 3 0 8 0 2 3 1 4 4 1 4 0 1 4 2 1 3 2 12 12 4 16 0 3 2 2",
        // the local session (2026-11-22, cu): a box ∪ a hull ∪ two plates, moved whole 0.3
        // about y and 3e5 out, 47 vertices against 48: the same chain's runs
        "solids 0 0 2 2 3 2 4 3 0 1 0 1 3 13 8 6 3 3 1 7 2 3 3 2 1 1 4 2 1 3 1 4 2 1 3 3 0 1 1 3 4 1 1 9 4 14 10 0 3 2 3 4 0 2 1 2 1 2 -1 5 4 16 0 2 2 0 4 0 2 2 3 0 0 8 1 14 2 6 6 0 1 3 2",
        // The cp fork's locus_solids ReleaseSafe run (2026-11-22, cv): a hull turned 1e-9,
        // its ridge 4e-5 over a box's bottom and its end and the edge down from it on the
        // box's side by the paves (2e-5 past it); the face at the box's corner, within the
        // tolerance of the bottom and the side all over, its seams there inside but neither
        // clear, was kept by a ray from a sample 1.5e-5 outside the side, an edge of the union
        // with three faces (classify: rays from samples clear by the intersection tolerance,
        // then the seams, then by the zone)
        "solids 1 5 4 4 1 1 0 1 4 3 3 0 0 3 3 3 1 0 3 8 1 11 10 9 16 3 0 0 -1 0 4 5 3 0 1 4 1 4 3 4 1 2 0 2 8 8 0",
        // The cr/cs diagnosis's locus run (2026-11-22, cw): a sheet offset 1 with bevel
        // joins, less a sheet of three rings, extruded 5; the cap's face a crescent 0.05
        // thick, the outer arc's one chord through the inner arc's top to 2.5e-17, and a
        // triangle across the touch of no area in 3D (triangulate.expectNoCrossing: a
        // point within rounding of another edge refused, the arcs refined)
        "chain 1 6 3 2 3 2 3 2 3 5 3 0 1 4 3 4 4 1 1 1 3 4 4 3 4 1 11 2 2 2 0 3 7 3 2 3 2 5 4 4 4 1 2 4 3 4 2 4 1 2 0 2 4 3 4 3 5 0 3 1 6 1 2 2 4 3 4 1 3 0 1 2 0 2 3 1 1 0 3 5 0 6 2 4 4 3 2 3 1 3 5",
        // The cw diagnosis's locus_solids run (2026-11-22, cx): a hull whose corner lies in a
        // plate 2.1 tolerances thick, turned 1e-6, joined; the corner and the vertex where the
        // hull's edge crosses the plate's 2.7e-5 across the faces' line and 7e-10 along it, two
        // places in place and one to rounding moved far, a sliver made in place only, 27
        // vertices against 26 (planar_faces.Along: across within the angle, one place)
        "solids 1 6 1 0 0 4 0 2 2 2 2 1 2 1 2 3 0 0 1 4 3 3 10 12 2 1 0 9 1 3 3 0 3 4 0 2 3 0 3 4 0 4 0 3 7 1 -2 -2 13 0 3 5 2",
        // The local ReleaseSafe session on ff515852 (2026-11-22, locus.5, df): a plate 3
        // tolerances thick less a hull whose edge crossed the plate's end over its
        // thickness, the hull's face along it leaving the end 17.5° off it toward the plate's
        // inside, within the tolerance of the end until it ran out under the plate; the
        // section piece's middle clear of the end's boundary read the face inside, its
        // seams against the hull's other faces' (classify.departure: the side read where the
        // face has left the piece past the tolerance while over the face)
        "solids 3 0 5 2 1 4 2 2 4 2 1 4 1 -1 10 3 4 3 1 1 4 2 3 4 4 3 2 3 4 3 2 4 4 1 1 5 3 1 0 1 4 4 3 4 1 4 0 3 0 4 1 2 2 0 13 0 11 1",
        // The nightly on ff515852 (run 45002725035, locus_solids, cy): (a box ∪ a wall) ∩
        // a hull, all at zone 1e-5, the box's top and the hull's 1.5e-5 apart; the slab's
        // corner triangle a sliver on the hull's line and not on the box's, and the tied
        // block at one zone took the first operand's: made one way round, refused
        // `sliver_face` the other (Provenance.tiedLines: the line in its faces' planes)
        "solids 0 1 2 2 4 1 2 2 1 8 3 2 14 3 1 3 1 5 2 3 4 3 1 2 0 0 4 1 0 2 4 2 0 1 1 7 4 0 2 0 1 4 4 1 1 4 4 4 2 4 4 3 4 2 3 2 0 1 2 3 -2 10 5 1",
        // The ReleaseSafe session on ff515852 (2026-11-22, locus.2, dg): a circle of two
        // arcs grown 0.5 and extruded 6; the ray across it missed both caps, whose winding
        // measured the long arc's 2π − 0.32 about the point as −0.32, the whole and a half
        // agreeing (in_face.sweptAngle: a piece taken whole only with both halves small)
        "chain 1 3 4 2 4 2 2 3 3 1 3 1 1 0 1 3 1 8 1 1 2 3 6",
        // The same session (locus.4, dh): a sheet of three rings grown 2e-5 with no miter
        // limit, moved whole 2e5 out and turned 0.014; at a cusp, an arc arriving tangent to
        // the line it leaves by, the tangents' cross was a rounding of 1e-11 and the miter
        // 4.1e6 long, the face no mesh could hold (offset: a corner whose tangents are
        // opposite within the angular tolerance is a cusp, capped)
        "chain 3 3 4 1 3 3 0 6 2 4 2 7 4 6 6 2 6 1 4 3 3 5 4 1 1 6 4 3 2 2 4 2 4 8 4 1 0 4 3 3 6 4 3 0 4 4 3 5 0 1 4 3 2 4 2 1 0 1 1 2 0 4 2 1 1 10 1 3 3 5 4 2",
        // The nightly on ff515852 (run 45002725035, locus, cz): (box ∪ wall − hull) ∪ hull,
        // moved whole; a section piece 5e-5 long at a tolerance of 2e-5 ran across the line
        // its faces meet along, and the side read from its chord was its vertices' noise,
        // outside, where the piece beside it read inside (`unclassified`;
        // classify.sectionInto: the faces' own line, and a piece no longer along it than
        // its ends reach not clear)
        "solids 0 1 2 2 4 1 3 1 1 8 3 10 14 3 1 3 1 5 2 3 4 3 1 2 0 1 4 1 0 2 4 2 0 1 1 7 4 4 2 2 0 4 4 4 4 4 4 2 0 3 0 0 4 3 4 1 2 1 2 3 14 6 5 1 2 1 5 0 0 4 1 3 1 0 0 0 4 2 4 0 0 2 3 0 1 0 0 3 6 8 2 0 2 3 2",
        // The ReleaseSafe session on ff515852 (locus_solids, de): ((plate ∪ plate) − hull) ∩
        // a plate with a gap at a zone of 1e-4; a section piece 5.4e-4 long, 87° off its
        // faces' line, read outside (the same)
        "solids 2 1 4 0 3 0 2 2 2 10 10 7 1 1 4 3 2 2 2 3 0 1 1 4 2 0 1 1 2 0 -2 5 4 0 3 1 8 3 1 0 4 2 0 0 1 4 2 4 0 4 3 4 2 2 0 4 3 1 1 4 3 3 1 6 4 3 6 1 2 3 0 3 1 0 4 1 1 3 2 1 4 3 2 3 0 14 2",
        // The cx diagnosis's solids run on ff515852 (di): hull ∪ wall, − a wall turned 1e-6,
        // ∪ hull (the same)
        "solids 1 6 2 0 0 0 0 2 4 3 3 4 0 0 3 0 0 0 2 4 0 0 2 2 -2 -2 0 2 3 1 3 1 4 3 2 4 3 0 2 2 2 3 1 -1 5 5 12 0 1 3 1 3 4 0 2 1 0 4 0 3 4 0 3 7 -1 9 -2 4 1 1 1 8 1 2 4 0 3 1 1 3 0 1 3 0 4 3 3 2 3 1 2 3 3 2 0 4 3 1 5 5 -2 8 0",
        // The ReleaseSafe session on ff515852 (locus, dd): a hull's face and a wall's 1.8e-5
        // to 2.0e-5 off it, turned 1e-6, taken for one plane, the wall's edge from inside
        // the hull's face out past its edge 2.0e-5 from it with no vertex there; the two
        // imprints disagreed (`imprint_unmatched`; pave.passesOut: refused where it meets
        // the face's boundary in the plane, apartInPlane)
        "solids 1 5 2 2 4 1 2 1 0 2 2 0 0 2 4 2 4 3 2 14 0 3 11 3 0 -1 -1 0 1 7 1 3 1 3 2 3 4 2 2 4 2 1 3 0 3 7 14 7 10 9 0",
        // The nightly of 2026-11-22 (run 45002725035, locus_overlay, da): two circles
        // internally tangent at their lowest points, welded 4.4e-16 off the smaller's,
        // stored a rounding below the larger's; an island's ray a rounding above the vertex
        // took the smaller circle's crossing for the nearer by the circles exactly, and the
        // island was nested inside the larger circle (overlay.weldedEnd: an extreme within
        // the zone of its arc's end is that end, by its place in the order there)
        "overlay 3 2 1 4 2 15 6 0 17 1 2 15 8 17 4 1 4 0 1 1 0 0 4 0 1 4 3 0 0 17 0 1 0 0 0 2 1 3 19 4 2 19 14 1 2 10 6 3 3 0 1 3 1 3 2 0 2 6 20 10 5 11 17 2 21 7 7 19 10 1 9 20 5 21 0 2 2 2 0 4 2 1 1 0 0 1 3 0 2 3 0 3 1 0 2 0 9 12 6 5 1 1 2 8 14 0 7 8 0 7 16 15 6 18 1 8 22 0 3 17 14 5 1 3 6 16 14 8 3 2 1 2 2 0 2 0 1 1 3 1 4 3 0 3 3 0 1 1 1 1 2 0",
        // The local session on ff515852 (locus_overlay.1, db): an arc from a circle's
        // highest point down its west half to the least double east of its lowest point;
        // orient2d of its turn, two products of 5e-324 rounding alike, read a half circle,
        // no cut at the lowest point, and the west half told east (predicates.orient2d:
        // exact in integers near the underflow)
        "overlay 3 2 2 7 20 19 5 15 19 6 12 14 3 2 10 1 16 7 1 7 21 1 5 7 8 1 3 1 3 0 0 1 0 0 4 0 1 4 2 0 1 3 0 2 1 1 1 8 13 14 1 15 16 2 3 2 1 2 16 7 8 24 4 3 2 2 7 0 8 13 19 2 1 0 1 2 3 1 2 0 1 2 3 0 1 1 0 1 3 1 4 3 0 1 1 0 2 1 8 3 15 1 7 2 6 4 13 2 0 15 1 2 19 6 0 10 2 13 8 1 12 12 1 3 2 0 2 1 0 1 3 0 1 2 0 2 0 0 2 3 0 1 3 1 4 0 0 0 9 16 7 0 0 0 2 0 1 3 5 0 0 0 0 0 18 4 1 0 0",
        // The same session (locus_overlay.2, dc): da's mechanism moved whole a half turn,
        // the circles tangent at their highest points and the ray a rounding below the
        // welded vertex (overlay.weldedEnd)
        "overlay 3 2 0 20 12 4 1 0 0 1 3 23 23 5 22 24 3 24 10 3 1 2 1 2 1 0 1 2 0 2 1 6 16 9 7 20 1 1 21 0 8 22 3 8 16 15 8 13 21 4 1 2 1 1 1 1 3 2 0 1 1 0 1 2 0 2 0 1 0 3 1 8 4 1 1 2 1 5 21 0 1 15 23 3 23 4 7 23 0 5 16 0 8 4 1 1 1 0 0 2 2 0 2 0 1 2 0 0 0 20 3 4 1 0 0 1 0",
        // The ReleaseSafe session on ff515852 (locus.1, dj): ((hull − wall) ∪ wall) ∪ box, a
        // chain of vertices along two traces 2.6e-5 apart in a hull's face; a later pass of
        // simplify joined on a line the vertex an earlier pass took away lay off, and the
        // union had 90 vertices one way round and 91 the other (simplify.Absorbed: a joined
        // edge keeps the vertices it took the place of)
        "solids 1 8 0 4 1 3 0 3 4 0 1 3 3 3 0 4 0 0 1 2 1 3 3 2 1 4 0 3 5 0 2 1 1 4 14 -1 15 3 3 3 1 4 3 0 3 4 1 2 2 1 3 3 9 -2 12 7 1 2 3 1 5 3 0 3 3 1 3 3 1 4 3 1 -2 4 3 0 1 0 0 3 1 4 2 3 0 2 4 0 1 0 0 -1 14 4 16 0",
        // The equal-zone fix's locus_solids run on e83d2a0e (dk): (box − box) ∪ hull, the
        // block touching the hull's face along an edge through the face's centroid; the
        // shells' count sampled there, on two of the block's faces at once, and the sound
        // union was `shell_overlaps` (overlap.onShell: counted clear of the other shells)
        "solids 0 2 3 0 4 1 3 2 3 -2 6 6 16 2 1 0 1 2 2 4 0 3 3 2 3 12 12 6 1 1 1 8 3 3 3 1 4 0 2 2 4 3 0 0 4 0 4 2 4 2 2 2 2 3 1 1 1 2 0 12 8 6 2",
        // The 2D chain diagnosis's locus run on e83d2a0e (dl): (hull ∪ plate) ∪ wall, a
        // section segment's middle outside the hull's face and the tolerance to rounding
        // from the wall's edge; made the hull first, refused `at_tolerance` the wall first
        // (pave.placeInBoth: outside either settles it)
        "solids 1 6 1 4 4 3 4 1 2 1 2 2 0 1 0 1 4 4 4 1 0 2 7 3 -1 6 6 12 3 0 0 1 0 7 8 1 3 0 3 0 3 4 2 2 4 2 1 3 0 2 2 11 4 2 9 0 3 3 1 3 2 3 4 2 2 4 3 1 3 2 13 6 11 10 0",
        // The nightly's locus_solids on 9c931fef (dm): plate ∩ hull, the hull's corner
        // 1.5e-5 off the plate's side, its edge along the side's plane; the gaps along the
        // faces' line skipped that edge, the side was not cut along it, and an edge had
        // three faces (pave.blocksOnBoth: each face's own blocks on both faces)
        "solids 3 0 5 0 1 4 1 2 4 2 0 4 3 5 3 5 2 1 2 1 6 2 1 4 1 3 2 4 3 0 1 1 1 2 4 0 2 1 0 1 3 4 3 3 9 2",
        // The nightly on 9772565c (2026-11-24, locus_solids, dn): a hull's base edge along
        // the running solid's face, its ends merged onto the box's edge by their reach; the
        // block between them, measured again by its middle with no gap, left the hull's
        // faces, the face was not cut along it, and the difference's pocket met it along a
        // line, made (pave.ownBlock: a face's own pave block is on its boundary)
        "solids 0 0 2 1 4 1 4 1 0 2 0 0 5 3 4 6 3 1 1 5 3 2 3 4 1 2 1 4 3 1 3 3 1 0 0 0 2 6 0 1 0 1 1 2 9 2 1 3 1 6 4 1 4 4 2 0 3 2 4 2 4 3 4 3 0 2 0 0 3 3 11 7 -2 6 0 2 1 6 0 0 2 3 4 2 4 0 2 3 3 3 0 1 2 4 4 2 1 3 0 0 10 9 2",
        // The oracle extensions' first sessions on 05c27278 (locus_solids, do): box − box,
        // the floor the tolerance and 64 ulps thin; moved to 3e5 the floor reads within the
        // tolerance and the wall's edge touches its underside, refused `pinched` by design
        // (oracle.expectMovedSolid: a moved result's refusal by the overlap rules is clean)
        "solids 0 0 4 1 2 1 4 1 3 11 0 12 4 1 1 0 3 4 0 4 0 3 1 1 8 7 2 4 1 3 8 2",
        // The same sessions (locus_solids, dp): (plate ∪ plate) − plate, a wall's end 2e-4
        // over a vertex a zone under the top it is cut from, beyond reach of it in space and
        // placed by the parity exactly at the vertex's image: inside in place, refused
        // `pinched`, outside mirrored, made (ray_crossing.onSegment: on the image, outside)
        "solids 2 3 4 1 4 0 4 2 0 1 1 1 12 10 0 2 2 3 2 0 3 3 4 3 4 0 2 3 2 9 -1 9 14 0 1 2 2 4 2 4 2 4 2 2 13 10 6 11 0",
        // The same sessions (locus, dq): a plate less a hull, then with a hull, a face of a
        // result one triangle 0.66 long over a base 8.9e-4 wide; its turn's products 0.39,
        // the area check's bound taken of the turn itself, refused not simple by 1.3e-17
        // (triangulate.trianglesArea: a turn rounds by its products)
        "solids 2 1 4 1 3 0 2 2 0 2 0 2 11 10 7 15 3 2 1 8 0 1 2 2 2 2 0 1 3 1 0 0 0 0 3 2 1 0 2 3 0 3 4 2 1 0 2 0 2 12 12 3 9 1 2 1 8 0 1 1 1 0 0 3 0 2 0 4 3 2 2 2 2 0 1 4 2 1 4 1 2 0 1 7 0 1 2 2 5 13 -1 1 2 4 2",
        // The same sessions (locus_solids, dr): plate − plate turned 1e-6, a fin between
        // the plate's side and the block's 2.0000051e-5 across, made; moved far its faces
        // read in one plane, back to back, over a region: called invalid, then refused
        // `pinched` (overlap.backToBack), now `at_tolerance` (planar_faces.onPlaneOf)
        "solids 2 3 4 3 4 2 3 3 3 6 4 6 15 1 2 2 3 4 2 3 1 4 0 2 7 1 9 4 14 12 1 3 4 2",
        // The overlay's ReleaseSafe session on 05c27278 (locus_overlay, ds): a line and two
        // circles tangent at one vertex, a third circle crossing them where the two are
        // within the zone; the smaller's piece, to a vertex welded 8e-6 off its circle,
        // left the vertex 1.5e-7 left of the line 100 zones along and parted from it to the
        // right: a map of genus one (overlay.Leaving.farther: ordered where they part)
        "overlay 3 2 0 16 3 8 1 1 0 2 7 17 17 8 3 0 1 2 8 1 0 19 1 7 3 2 6 12 4 5 5 6 3 0 0 2 2 1 2 2 1 2 1 0 1 1 1 1 3 0 1 2 0 2 2 8 15 19 2 5 0 7 23 12 5 24 15 3 2 7 7 12 0 5 12 21 3 6 21 5 1 1 1 4 2 0 4 0 0 4 3 0 1 0 0 3 3 1 1 2 1 1 3 0 0 12 19 3 5 0 1 2 1 7 8 7 8 1 24 4 2 3 2 8 13 3 16 13 4 19 4 7 0 13 8 1 0 0 1 3 0 4 2 1 2 3 0 3 0 0 2 2 0 2 2 0 1 7 0 7 1 0 0 7 5 1 6 20 12 7 7 4 6 15 23 1 0 23 7 2 0 1 2 2 0 4 0 0 4 0 1 2 3 0 3 2 0 2 1 1",
        // The nightly and the step-4 sessions on 9015ab26 (locus_solids, dt, dy): box ∪ box,
        // a face of one the tolerance from the other's to rounding; moved to 3e5 the faces
        // read in one plane, on each other, NotValid (planar_faces.onPlaneOf: at_tolerance)
        "solids 0 2 4 1 4 1 3 2 3 8 10 0 16 1 1 0 0 4 2 4 0 1 0 1 8 1 13 2 10 14 0 0 4 2",
        "solids 0 2 4 2 4 1 4 3 3 9 -2 14 16 1 1 0 1 4 3 4 2 3 1 3 3 11 13 4 0 2 5 2",
        // The step-4 sessions on 9015ab26 (locus_solids, dx): box ∪ box, a right face the
        // tolerance from a left face to rounding, their regions apart; the union's own rules
        // overlaid them, refused one way round only (planar_faces.onPlaneOf, overlay reach)
        "solids 0 0 1 0 3 1 3 1 2 10 6 2 3 1 1 0 0 4 1 4 0 2 2 2 2 0 6 15 0",
        // The same sessions (locus_solids, dw): (hull − box − wall) ∩ wall, a needle whose
        // corner edge, a run joined, took a line by the records' order, which the mirror
        // changed: its area 4% off mirrored (simplify.hold: the line nearest the faces)
        "solids 1 6 1 1 3 2 1 2 0 4 2 1 0 4 4 4 0 4 3 4 3 2 1 0 8 14 3 2 0 2 4 3 4 0 2 3 0 0 0 2 -1 11 11 10 1 3 3 1 5 3 0 4 2 2 3 0 2 4 0 1 2 6 5 9 16 1 3 3 1 5 1 2 4 4 2 4 0 0 4 0 2 1 1 9 6 14 2 0 3 0",
        // The overlay sessions on 9015ab26 (locus_overlay, dz): moved whole, a line tangent
        // to a circle cut it twice on another circle's ray exactly; that circle's piece
        // between the cuts read as a whole turn (overlay.piece: such a piece is its chord)
        "overlay 3 2 0 0 2 1 0 0 1 0 15 1 4 0 0 0 2 1 8 21 23 2 15 23 8 12 4 6 13 4 6 13 9 4 2 20 5 3 8 1 21 12 5 1 3 0 1 0 1 1 2 0 1 0 0 2 3 0 4 3 0 3 0 0 1 3 0 2 8 13 20 1 15 22 7 6 13 3 3 4 8 2 23 5 18 16 2 0 1 8 0 15 7 2 3 1 4 1 1 1 2 0 3 3 1 1 2 1 1 2 0 1 3 0 3 2 0 2 1 8 6 4 8 0 1 8 0 21 1 10 22 3 10 1 3 22 19 2 23 11 2 24 4 1 1 2 0 2 1 0 1 0 1 4 0 0 4 2 1 4 1 0 1 1 1 4 3 0 1 8 6 4 2 23 4 7 23 13 7 10 1 1 21 1 7 13 23 5 1 19 5 9 1 5 3 1 1 3 1 0 1 3 1 1 3 0 1 3 1 1 2 0 1 1 0 1 0 1 2 2",
        // The same sessions (locus, ea): (wall − plate) ∩ tetrahedron, a wedge 6e-5 thick
        // sliced across its bottom 6.3e-5 rad off the plane; the section left open, no
        // area (section.steepEnough: such a face refused below the feature size)
        "solids 3 1 3 0 0 1 4 0 2 1 0 1 0 2 4 13 7 5 16 3 1 3 0 5 4 0 2 2 2 3 4 1 3 2 -2 -2 -2 4 1 2 3 2 5 0 1 2 2 1 3 0 0 4 2 0 13 1 16 2",
        // The same sessions (locus_solids, du): (box − plate) ∪ box, ∩ hull, the hull's base
        // 0.0085 rad off the box's top, hinged on the base's edge, which the top kept as a
        // slit, the planes crossing along it: four coedges, NotValid (pave.hingedWithin:
        // faces parallel within the angular tolerance crossing along the hinge refused)
        "solids 0 0 4 3 4 0 1 2 1 -1 -2 10 10 3 3 2 0 3 0 3 3 4 1 0 0 1 1 8 12 10 13 1 1 0 1 2 2 4 2 4 3 2 -2 7 5 2 0 2 1 5 4 2 4 1 2 1 2 2 1 4 1 1 0 1 1 0 3 6 2 4 11 0 15 2",
        // The nightly's locus_solids on 61054773 (ec): (wall ∪ hull) ∪ wall, a fragment's
        // sample 3.8e-14 past the tolerance from a partner face's boundary, refused
        // `at_tolerance` in place, made mirrored, where the triangulation's samples differ
        // (classify.sameDomain: such a sample says nothing, planar_faces.placed)
        "solids 3 1 5 2 0 4 1 2 4 3 2 4 2 1 11 -2 16 3 3 1 8 1 4 4 2 3 3 1 0 3 2 0 2 3 4 4 4 2 0 4 1 3 0 4 3 0 1 6 0 0 2 0 12 7 1 10 0 3 3 1 4 1 0 4 0 0 4 1 0 4 2 9 7 -2 10 0",
        // The sessions on 9015ab26 (locus, dv): (wall ∪ hull) ∪ box, a box corner and two
        // points at one place along a hull face's line with the bottom, ordered across by
        // the normals: in place joined into a sliver triangle, refused, mirrored not, made
        // (planar_faces.Along.places: a place's points not ordered, every pair asked)
        "solids 3 1 5 2 0 2 1 1 3 0 0 3 1 7 9 -1 8 2 1 1 5 0 1 1 4 3 4 1 3 4 4 0 0 0 4 1 3 3 5 5 -1 12 0 1 0 2 4 1 4 1 3 1 3 4 4 -2 16 0",
        // The same sessions (locus_overlay, eb): two circles tangent outside, turned a hair
        // and moved 2e6 out, the tangency welded 9.4e-6 off both; the smaller's piece from
        // it ends outside the larger's circle past the zone, and the samples, not parted,
        // put it inside: a map of genus one (overlay.endSide: by the shorter's end against
        // the longer's stored circle)
        "overlay 3 2 1 4 15 14 5 11 18 4 3 10 1 22 7 3 1 3 0 1 3 1 2 2 1 1 0 0 1 7 15 24 3 15 2 8 23 23 3 14 17 8 17 14 4 8 5 5 4 5 5 2 2 1 2 3 0 1 3 0 1 3 1 1 3 0 4 3 1 1 3 1 2 2 3 4 23 4 14 10 6 18 1 7 2 2 1 1 1 1 1 3 0 0 23 10 5 0 0 1 2 1 5 0 0 3 0 24 1 14 8 7 3 9 6 15 14 1 4 3 1 3 2 1 4 2 0 1 3 1 1 3 0 1 7 23 22 6 9 8 1 15 24 7 9 4 6 21 24 6 8 8 5 9 8 1 4 3 0 1 3 1 2 0 0 2 1 1 1 3 1 3 1 1 3 2 1 7 3",
        // The nightly's locus_solids on 42feb869 (ed): a plate less a hull whose ridge lies
        // in the plate's mid-plane, sliced 7.8e-6 under the ridge; one wall's trace taken for
        // the ridge by its distance, the other's not, the plate beyond it lost from the
        // section (section.ownEdgeInPlane: such a piece is the ridge by record)
        "solids 3 0 5 4 1 3 4 2 3 4 2 3 2 0 0 1 16 3 0 -1 1 -1 7 8 3 1 6 1 1 1 3 1 0 1 3 3 2 3 4 4 0 0 1 1 4 1 2 4 1 1 13 1",
        // The nightly's locus_solids on 4aaaef51 (ee): two plates united, the upper's bottom
        // 5e-6 under the lower's top, sliced 6.15e-6 under that bottom; the lower's top,
        // parallel to the plane, took no part by its normal's tilt, and the upper's walls
        // cut the lower plate out (section.edgeInPlane: by its vertices' sides)
        "solids 3 0 5 4 2 3 4 2 3 1 0 3 2 7 13 7 1 2 9 1 2 3 0 4 1 0 4 4 3 4 1 1 2 3 0 9 12 3 0",
        // The locus_solids session on 4e969adf (ef): a box's bottom 2e-5 over a hull's top,
        // turned 1e-6 along the edge they touch along, ordered about it by a turn of 1.8e-17,
        // the bottom under the top, four coedges in the union (pipeline.pairByWedges: as the
        // corners lie, classify.cornersSide)
        "solids 1 4 0 3 3 3 3 1 4 4 3 3 4 3 1 2 1 1 0 2 1 2 0 1 3 3 4 3 4 0 1 7 1 10 3 7 8 2",
        // The locus session on 4e969adf (eg): a hull's face at the angular tolerance to a
        // box's top, turned about their edge against where the corners lie, four coedges
        // (the same)
        "solids 1 8 2 3 2 1 0 0 3 3 0 2 0 1 4 1 2 2 1 0 1 1 4 2 3 3 0 3 6 1 6 2 11 6 2 3 0 1 2 0 3 1 2 2 2 10 3 14 16 0 1 0 0 2 2 4 0 4 2 2 6 -2 6 15 1",
        // The locus_solids session on 4e969adf (eh): a union of four whose vertex's gap covered
        // its edges' lines to D27's band, read against its own face's boundary by the overlap
        // rules, at_tolerance (planar_faces.VertexOf: a face's vertex on it by record)
        "solids 1 8 1 1 2 1 4 3 3 4 3 2 4 4 2 0 0 2 4 4 4 3 0 0 0 0 3 0 1 0 1 13 14 3 13 3 3 3 1 4 3 2 3 0 1 4 4 0 3 0 0 1 12 12 5 8 0 2 0 3 4 0 2 0 4 2 1 9 12 11 15 0 2 1 6 2 0 1 4 4 4 0 4 2 0 2 4 1 1 1 3 4 1 2 1 2 8 11 5 0",
        // The locus_solids session on 5e73cbcd (em): a plate and a hull whose union kept a
        // short edge two of its solids share, collapsed in one, the other's edges left at the
        // vertex gone: a structural panic (euler.kevMergeCopies: the edge and its copies)
        "solids 3 0 3 0 0 4 0 0 4 3 0 2 1 3 3 9 8 3 0 0 0 0 11 0 3 1 7 1 1 2 3 0 4 3 0 0 1 3 0 4 4 0 3 4 2 3 3 2 1 0 2 0 1 3 2 9 11 0",
        // The locus session on 5e73cbcd (ei): a plate's corner edge put on a hull's face 1.77e-5
        // off its plane by design, the section along the edge, the classification from the
        // plane: the probe between them inside to one, outside the other (the oracle's band
        // per body, knownTo: Leo's decision)
        "solids 3 0 5 0 1 4 3 3 4 2 1 3 3 2 12 9 2 1 1 1 8 4 2 4 2 0 1 1 4 3 3 3 3 4 2 1 2 2 4 3 0 0 1 3 2 2 3 5 4 12 3 2",
        // The locus_solids session on 5e73cbcd (el): ei the other way, two plates touching
        // along a line, the second's bottom on the group's plane 6e-6 off its edges (the same)
        "solids 3 0 3 1 1 4 3 3 4 3 2 3 1 5 6 8 5 1 1 3 0 4 4 2 4 1 2 3 3 2 4 1 9 12 7 6 0",
        // The locus_solids session on 5e73cbcd (en): ei at 50 to 100, a plate turned 1e-6 whose
        // side's edges lie up to 2e-5 off the side's plane (the same)
        "solids 2 3 4 2 3 2 4 0 3 7 1 8 10 13 8 1 2 2 3 4 3 4 3 4 3 2 13 0 11 7 2",
        // The locus session on 5e73cbcd (ej): a sketch chain's result, a corner 3.95e-10 past
        // the zone from an edge's line, moved whole to (2e6, -3e6): the overlap rule at the
        // tolerance to rounding, at_tolerance by design (expectMovedSheet, D27)
        "chain 1 3 5 5 3 6 2 6 2 3 4 3 1 1 10 3 8 0 3 7 6 1 4 5 0 3 5 5 1 1 3 4 1 0 4 3 4 2 2 4 3 7 4 6 4 5 3 3 4 6 3 0 2 3 3 5 1 3 1 2 4 4 4 3 4 8 3 2 3 5 5 3 6 6 3 6 4 1 0 1 2 2 1 3 0 1 3 1 3 3 2 1 0 1 4 2 0 3 2 2 3",
        // The locus session on 5e73cbcd (ek): a crossing paved on a hull's edge by a corner,
        // 1.88e-5 off the face's plane and within the zone of the corner's other edge in it,
        // cut there by the imprint's overlay (pave.sectionsApart: a face's own blocks ending
        // at a pave measured in its plane, below_feature_size)
        "solids 3 0 3 4 1 4 0 3 4 0 2 3 0 3 6 10 14 8 9 3 3 3 0 3 2 2 3 4 2 4 0 2 4 1 8 5 13 12 0 1 1 8 3 0 2 3 4 0 1 1 3 4 4 3 4 4 3 4 2 0 2 3 4 4 1 3 1 0 1 0 1 3 3 13 9 0",
        // The locus_solids session on 621b9ee0 (eo): (box ∪ plate) - hull mirrored, a
        // strip's first sample 3.9e-14 past the tolerance from the box side's edge, refused
        // `at_tolerance`, made in place, where the triangulation's tied samples came in the
        // other order (pipeline.lyingOn: such a sample says nothing, planar_faces.placed)
        "solids 0 1 2 3 4 0 4 3 3 8 5 6 4 3 1 3 0 4 0 2 4 2 3 4 4 0 1 1 6 4 11 9 0 3 1 6 2 1 4 4 3 1 2 4 2 2 2 4 1 3 4 4 1 0 2 0 0 1 0 4 8 5 9 1 1 1 8 4 4 1 3 2 1 4 4 4 4 2 1 1 1 4 2 4 4 0 0 2 0 0 3 2 0 2 1 0 6 7 -2 6 2",
        // The locus session on 621b9ee0 (ep): box ∩ plate, a wedge 2e-5 thick at its far
        // side, a point past its thin edge between the faces' planes classified inside by a
        // ray through the crack at that edge, the section holding it outside
        // (point_in_body.passesEdge: a ray within the zone of an edge has met it)
        "solids 0 1 3 1 4 3 4 0 0 7 1 12 -1 0 15 1 2 2 1 4 2 4 2 3 0 2 3 0 0 0 2 2 0 8 7 2",
        // The locus_solids session on 621b9ee0 (eq): (box ∪ plate) - hull at mixed zones,
        // the union's bottom ending 1.9e-4 short of the plate's front line at the box's
        // corner, a ray up between them meeting the top alone: a point under the plate
        // inside the union, MembershipDisagrees (in_face.betweenLineAndChord)
        "solids 0 2 3 2 3 1 4 3 3 1 6 12 3 3 1 2 2 3 2 4 3 4 1 3 13 12 2 4 0 3 1 4 4 0 3 3 0 1 3 1 3 4 2 1 1 3 2 13 3 14 1",
        // The locus session on 621b9ee0 (er): (plate ∪ hull) ∩ box nudged the tolerance and
        // a band, refused at_tolerance in place and made mirrored: the mirror's lines were
        // renormalized by transform, a hull edge's end 1 ulp off the mirror image
        // (geometry/transform.zig: a line under a similarity maps by the factor)
        "solids 3 0 5 2 1 4 0 2 3 3 0 3 1 2 1 0 14 2 2 1 6 4 3 1 1 2 1 4 4 4 4 0 1 4 4 3 1 1 3 1 1 0 0 0 4 0 1 0 3 4 3 4 0 4 3 3 2 11 -1 16 2",
        // The locus session on 621b9ee0 (es): (box - plate) ∪ plate ∪ box at mixed zones,
        // moved whole: the middle of one solid's copy of the other's face edge measured
        // against that face at its reach to rounding, refused at_tolerance by the overlap
        // rules (planar_faces.VertexOf.endsAnEdgeOf: on the face's boundary by record)
        "solids 0 2 4 2 3 1 4 2 3 13 5 3 11 3 3 2 2 4 1 3 1 4 1 1 2 13 5 3 1 2 3 0 4 3 3 4 2 3 4 3 1 2 2 6 11 6 2 0 1 0 1 3 0 1 0 1 0 0 7 3 3 0 1 10 0 3 7 0",
        // The locus_solids session on 621b9ee0 (et): (hull ∪ wall) - wall, the second wall's
        // side across the union's corner edge 2.03e-5 off a hull's face, its top in the
        // corner's top's plane: its top edge imprinted on the union's top past the top's
        // edge, to an end the paves put off the top, read the crevice's piece inside where
        // its other seams read it outside, IntersectionFailed (pave.lies: an end off the face)
        "solids 1 7 0 1 2 2 3 0 2 2 4 4 3 4 2 0 2 2 3 3 2 2 0 1 1 8 13 0 1 1 4 3 1 3 1 5 4 3 4 3 1 3 1 0 4 1 5 -1 14 2 0 1 3 1 3 3 1 4 1 0 3 2 0 4 0 2 8 7 14 14 2 1",
        // The nightly on 5b10f355 (eu, locus, run 2065): (wall ∪ box ∪ wall) - hull, the
        // hull's apex at the first wall's top back corner; a sliver of its face there, within
        // the tolerance of the top and the side, read inside by its seam on the side and
        // outside by its seam on the top, whose turn was noise, IntersectionFailed
        // (classify.cornersSide: the corners the paves put off the face decide)
        "solids 3 1 5 2 3 4 1 2 4 0 0 4 2 0 11 10 11 3 3 0 3 4 0 4 0 3 0 2 5 0 0 1 0 12 10 1 10 0 3 3 1 3 1 3 4 0 2 4 0 3 4 2 1 7 -2 7 0 3 1 7 2 4 4 3 0 0 3 0 3 4 2 3 0 4 1 0 0 2 1 2 3 2 3 6 3 6 9 1",
        // The locus_solids session on 73d5d8ee (ev, run 164113): ((plate ∪ box) ∩ hull) ∩
        // wall, the tops one plane to rounding, the fronts 5e-5 apart; the block along their
        // edge took the box's line one way round and the wall's the other, a corner the zone
        // across a sliver on the box's only: refused one way round, made the other
        // (Provenance.representative: a plane tied by the operands' order is either's)
        "solids 2 1 4 2 4 0 4 0 2 5 2 1 4 2 8 3 1 0 1 4 0 2 3 4 1 0 2 0 1 14 2 11 13 0 2 1 7 2 3 1 3 0 4 3 3 4 1 2 1 2 2 4 3 0 1 1 1 3 3 2 4 -2 5 3 2 3 3 1 3 2 0 4 3 1 4 0 1 4 1 3 4 5 14 1",
        // The locus_solids session on 73d5d8ee (ew, run 156222): (box ∪ box) - wall, a box's
        // bottom 0.97° off the wall's and crossing it; a triangle of it closed at its tip by
        // a section 70° off the planes' line, whose turn read it below the wall's bottom where
        // every corner of it lay above, IntersectionFailed (classify.faceSide: corners first)
        "solids 0 0 4 1 3 0 3 0 3 5 0 1 1 2 10 14 9 7 3 1 0 0 3 0 4 0 3 0 0 0 2 5 7 9 10 0 3 3 1 5 2 0 4 1 0 4 2 0 4 1 11 -2 3 13 1",
        // The locus session on 73d5d8ee (ex, run 146682): ((tetrahedron ∪ hull) - hull) -
        // plate; a hull's face's section with the plate's bottom beside the face by its loops,
        // its boundary within reach through a corner off the bottom: the bottom's section
        // left open, an edge with three faces, NotValid (pave.lies: below_feature_size)
        "solids 3 2 5 1 0 2 3 2 4 4 1 3 2 6 5 8 15 3 2 1 8 1 1 2 3 0 3 0 2 2 1 0 4 1 1 4 0 3 1 0 4 3 0 3 4 2 0 2 2 0 8 3 4 10 0 3 1 8 4 2 1 2 4 1 4 3 4 1 1 3 0 3 4 4 3 3 0 3 2 1 1 3 2 1 -2 -2 3 5 1 3 2 0 3 2 3 2 4 2 0 0 0 0 11 2 12 15 1",
        // The locus session on 73d5d8ee (ey, run 127362): (rings ∩ rings) - triangle, offset
        // 1.5 round, moved whole 3.6e6 out: two round joins of one radius about corners
        // 7.1e-5 apart, crossing at a grazing angle, unordered there, 1.5 of area lost
        // (overlay.tangentOrder: equal bends told apart by their tangents)
        "chain 3 8 3 2 5 2 6 5 6 3 3 3 4 0 5 4 0 0 2 1 3 0 4 3 3 3 3 3 3 4 0 4 5 0 1 4 3 1 1 0 3 3 3 1 2 1 0 1 1 0 1 0 1 1 0 1 4 0 3 6 5 6 4 3 0 1 5 2 3 0 1 3 3 1 3 0 3 2 2 1 1 1 7 2 5 0 5 1 1 2 5 5 4 3 1 1 1 3 3 3 1 1 1 3 2 3 5 5 5 5 6 6 2 4 1 1 5 1 2 1 4 1 0 1 2 3 2 0 1 3 6 2 4 2 4 5 4 3 4 1 3 3 1 13 3 0 2 2 3",
        // The locus session on 73d5d8ee (ez, run 269674): (plate - plate) - box, the box's top
        // turned within the angular tolerance from its edge on the plate's side, sliced 7.8e-6
        // under that edge: the top, a bottom rising from it, gave no bound against the side's,
        // and the section closed the notch out of the plate (section.edgeInPlane: a parallel
        // face leans as it faces)
        "solids 3 0 5 0 1 4 4 2 4 1 0 4 0 2 0 2 2 2 16 2 1 3 0 3 0 2 3 1 0 2 4 3 4 2 0 2 12 3 1 2 0 1 2 3 4 1 2 0 1 5 2 2 9 0 7 1",
        // The locus_solids session on 419c261b (fe, run 302081): plate ∩ plate turned 1e-9, in
        // one plane by three merged corners of their overlap, the fourth past the tolerance:
        // each face's edge across the other and out there, imprinted on neither,
        // imprint_unmatched (pave.passesOut: a block from the boundary out, apartInPlane)
        "solids 2 2 3 0 4 2 3 1 1 -1 3 -2 15 1 3 2 0 4 2 3 2 3 0 3 8 3 -2 8 11 8 2",
        // The locus session on 419c261b (fa, run 67819): (plate ∪ box ∪ hull) ∩ plate turned
        // the angular tolerance less the band, a wedge of the hull's top within the tolerance
        // of the cutter's top beside their hinge read inside by the turn, the rest outside,
        // unclassified (classify.departure: the point in the fragment)
        "solids 2 0 4 1 3 0 2 1 0 0 0 0 -2 7 1 15 3 1 0 2 4 1 3 0 4 0 1 7 3 11 3 7 7 0 2 1 8 1 4 0 1 3 3 1 0 3 0 1 0 3 1 1 3 2 3 3 3 1 0 4 1 0 2 3 1 4 7 6 15 0 2 2 1 4 2 3 0 3 0 3 5 0 1 0 1 5 6 4 11 2",
        // The locus_solids session on 419c261b (fb, run 230456): (hull ∪ wall) ∪ box, the box's
        // corner on the hull's edge 2.12e-5 off its line, its gap the rest, measured again when
        // the edge was joined: at_tolerance one way round, made the other (simplify.lineHolds:
        // an edge's end on its line by record)
        "solids 1 8 1 3 0 2 3 1 3 4 2 0 0 0 0 1 3 0 4 0 4 3 0 0 0 1 1 0 0 2 1 10 4 3 2 3 1 3 1 4 4 1 2 4 0 3 0 0 4 0 3 1 4 10 8 7 0 3 0 0 4 1 4 0 4 2 1 4 4 6 10 0",
        // The locus session on 419c261b (fc, run 108208): (plate ∪ hull) ∪ plate ∪ plate, a
        // piece two hull edges held took the first-numbered edge's line, which the mirror
        // changed: gap_too_large mirrored, made in place (Provenance.sharedLines)
        "solids 2 2 4 1 3 3 4 1 1 7 11 13 7 3 1 1 8 3 2 2 4 1 3 1 3 4 2 2 2 2 3 0 4 3 4 4 0 1 4 0 0 2 0 0 2 1 5 -2 7 8 0 1 2 1 2 0 4 3 4 2 1 8 14 11 5 0 3 2 3 4 0 1 1 2 3 1 2 10 13 3 0",
        // The locus_solids session on 419c261b (fd, run 404245): ((hull - box) ∪ plate) ∪ wall,
        // a strip of the wall's face within the tolerance of the plate's end read outside by
        // the turn, the rest inside, unclassified (classify.departure: the point in the
        // fragment)
        "solids 1 8 0 0 2 1 0 0 3 4 1 1 4 3 0 0 1 1 1 3 3 2 3 4 1 2 0 3 4 3 2 10 11 1 1 7 3 2 0 2 4 0 2 2 4 0 0 2 2 11 2 9 12 1 2 2 2 4 1 2 0 4 1 2 7 -2 -2 7 0 1 3 1 4 2 3 4 4 0 3 4 2 3 0 1 2 5 6 5 6 0",
        // The locus session on 3b5e72da (ff, run 3075): (plate ∩ plate) - hull, the hull's
        // corner put on the plate's bottom edge 7.4e-5 off the plane of its face sloping
        // beside it; sliced where that face is 1.6e-4 across, the trace's middle fell outside
        // it, the piece between its edges' crossings was dropped and the section was empty
        // (section.middle: a piece's middle from mark to mark)
        "solids 2 0 4 1 4 0 4 0 0 6 3 0 13 9 3 2 3 3 0 4 4 0 4 0 2 3 1 1 4 1 3 3 0 16 2 2 1 5 1 1 0 4 0 1 3 3 1 4 2 1 2 2 1 1 3 12 9 1 5 1",
        // The locus_solids session on 3b5e72da (fg, run 118563): (hull ∪ wall) ∪ box ∪
        // tetrahedron, the box's bottom along the wall's side's boundary, the wall's corner
        // past the front the tolerance to rounding: the walk round the side's loop that met
        // it first refused, made in place, at_tolerance mirrored (pave.alongBoundary: the
        // walks one decision)
        "solids 1 7 3 0 0 4 1 1 1 3 1 0 2 1 1 4 4 1 3 3 1 3 1 3 2 7 4 9 8 3 3 3 1 3 4 0 2 3 0 4 4 2 3 3 6 12 0 6 0 2 0 1 4 1 2 3 4 3 3 5 -2 0 15 0 1 3 2 3 4 3 4 3 3 4 1 0 2 3 4 4 -2 9 0",
        // The locus_solids session on 3b5e72da (fh, run 226932): (plate ∪ hull) ∩ box, the
        // box's side in one plane with the hull's face beside the plate's end, its fragment
        // outside that face read inside by the corners against the steep face at the hull's
        // bottom edge, outside at its slanted edge, unclassified (classify.wedgeSide: past an
        // edge in the fragment's plane, the turn of the edge's other face)
        "solids 2 2 4 0 4 2 4 2 2 5 -1 -1 9 2 3 1 4 2 4 1 2 2 1 2 3 2 1 4 4 1 1 5 6 11 2 0 1 0 2 4 3 4 1 2 2 1 7 13 4 5 2",
        // The locus session on 3b5e72da (fj, run 238596): box ∪ wall, apart, the box's side
        // in one plane with the wall's to the overlap rules, the wall's corner the zone from
        // the box's bottom edge to rounding: overlaid in the frame of the face first by
        // index, made forward and refused swapped (overlay bands at the model's rounding)
        "solids 0 0 1 1 2 2 4 0 2 7 2 2 2 6 8 3 1 3 1 4 1 1 4 4 0 2 1 0 2 3 8 10 10 8 0",
        // The locus session on 3b5e72da (fi, run 52743): offset 0.5 round, then -1.5 square,
        // moved whole 3.6e6 out: a hole touching itself where a line was tangent to a round
        // join took no cap there in place and two moved, where the line crossed the circle by
        // a rounding, 4.85e-4 of area less (offset.corners: the complement's corners)
        "chain 3 8 3 2 2 3 2 5 0 0 4 1 4 6 4 1 0 6 2 4 2 3 1 2 1 2 4 2 8 3 5 4 0 1 4 0 4 5 1 0 5 6 6 4 0 1 2 1 2 3 1 0 1 2 4 3 4 7 5 2 2 4 5 4 6 1 1 5 5 6 6 4 4 1 3 0 3 4 3 1 2 0 2 4 3 3 1 11 1 0 4 1 9 -3 3 2 3 3 7 3",
        // The locus_solids session on c3df3d81 (fk, run 49136): (hull ∪ hull) ∪ box, the box's
        // side in the plane of the first hull's edge where it pierced the second's bottom, a
        // fragment behind that bottom read outside along the edge by the wedge of its two
        // faces alone, inside by its section with the bottom, unclassified (classify.departs:
        // a wedge's faces read clearly only where the fragment leaves past them over them)
        "solids 1 4 0 4 3 2 0 2 2 3 0 1 2 3 3 3 3 4 7 7 3 3 1 5 3 1 3 0 0 1 2 4 0 4 4 1 4 0 3 1 1 8 -1 9 11 0 1 0 1 2 2 4 1 3 0 0 1 1 3 4 7 1 2 4 0",
        // The locus session on cf0456b6 (fm, run 11010): (hull ∪ box) − box, the first box's
        // corner on the cut's edge by the gap of the edge's end merged with the hull's corner,
        // its foot past the strip of the edge's other end along the segment between the merged
        // ends and within it along the line: an edge too short for the checker, NotValid
        // (pave.along: lengths along an edge are its line's)
        "solids 1 8 3 2 0 0 0 4 0 0 2 3 2 2 1 1 4 3 1 1 1 1 2 2 0 0 0 2 1 2 -2 5 -2 5 2 3 0 2 4 3 4 2 4 2 0 0 0 1 -2 4 10 12 0 1 0 0 1 2 3 0 3 1 1 3 7 -2 16 1",
        // The locus_solids session on cf0456b6 (fo, run 54846): ((hull − box) − wall) − box,
        // a sliver of the hull over the first box's side, its apex beside the side's corner
        // at one place along their faces' line: the overlap rules joined the two in their
        // order across the line, made in place and refused mirrored (planar_faces.meet: the
        // marks at one place unordered, every pair asked, as the paves')
        "solids 1 8 2 1 2 1 0 0 3 1 0 0 1 0 1 0 3 3 3 0 1 0 0 0 0 1 1 0 2 2 2 5 3 14 13 3 3 0 2 4 2 4 2 4 1 1 4 4 -2 4 1 2 3 1 3 3 1 4 3 1 4 2 1 4 0 3 5 6 3 7 3 1 1 0 0 4 0 4 3 4 1 2 10 9 0 3 1 3 2 0",
        // The locus session on cf0456b6 (fp, run 38767): (hull ∪ hull) ∩ box, a hull's edge
        // and the box's 2e-5 apart less a band, one tied common block: it took the first
        // operand's line, and the sliver wedge's end face was a sliver on the hull's line
        // only, refused forward and made the other way round (Provenance.tiedLines: the
        // line nearer the planes its faces may take)
        "solids 1 6 3 1 2 3 0 1 4 0 0 4 1 3 3 1 2 4 1 1 3 0 1 0 1 10 -2 11 12 3 0 -1 0 0 2 5 3 1 6 0 0 4 3 2 2 0 1 1 0 1 3 4 1 2 2 0 4 2 2 10 2 3 5 0 1 0 0 3 2 4 3 4 1 1 12 10 10 9 1",
        // The locus_solids session on cf0456b6 (fl, run 27462): plate ∪ plate ∪ hull ∩ plate,
        // the plates' tops 1e-4 apart one group whose two planes moved it 6e-11 apart, told
        // apart in place and tied moved whole 3.7e5 out; the cutter's bottom at the angular
        // band's edge to that top moved their edge 7e-3 (a tie to the largest coordinate's
        // rounding the tolerance takes, alike wherever the model lies)
        "solids 2 3 4 0 4 3 4 1 3 5 3 5 2 3 2 2 0 4 3 4 3 4 2 2 -2 4 11 9 0 2 1 8 4 4 3 3 0 1 0 3 4 1 1 4 1 0 2 0 4 4 0 0 1 4 3 2 0 2 5 1 14 4 7 12 0 1 2 0 2 2 4 3 4 0 0 5 3 2 7 5 12 2 1 6 2",
        // The locus_solids session on cf0456b6 (fn, run 60109): hull ∪ plate − wall ∪ box,
        // the box's side and the wall's one group, a corner the tolerance less a band from
        // the box's plane: holding it in place, chosen; to rounding moved whole, dropped and
        // the wall's taken, a vertex fewer (refused at_tolerance where it would be chosen)
        "solids 1 6 2 0 1 4 2 2 1 0 2 0 2 4 4 4 4 2 2 0 2 2 10 14 8 9 3 1 3 0 3 3 3 4 0 2 4 1 2 3 0 0 1 -2 2 14 2 0 3 3 1 5 3 3 4 2 1 3 2 0 4 3 3 5 8 3 1 1 0 1 2 1 3 3 4 0 2 1 2 0 9 12 16 0 2 5 1",
        // The locus session on cf0456b6 (fq, run 38428): box ∪ box, their sides in one plane
        // and corners there the zone less a band apart, welded by the overlay onto the first
        // face's, made A ∪ B and refused B ∪ A (a weld at the zone to rounding refused)
        "solids 0 1 2 2 4 3 4 0 2 1 1 9 5 0 11 2 2 0 2 3 2 4 1 3 3 2 -2 9 2 12 0",
        // The locus session on 634fd16f (fr, run 5035): box ∩ box ∪ box, the slab's corner
        // edge 5e-6 inside the third box's side, a slit there; moved whole 3.7e5 out the
        // checker walked the slit's two coedges through points apart by the rounding and
        // read it as a hole wound backwards (both now walk the edge's own samples)
        "solids 0 1 3 2 3 2 3 0 2 5 3 12 2 14 12 2 2 0 2 3 2 4 0 2 1 1 10 1 6 7 2 3 0 0 3 2 3 0 3 3 1 6 3 7 13 0 3 5 2",
        // The locus session on 634fd16f (fs, run 7015): a union, offset 0 bevel, then 1.5
        // miter; a segment's arc ending on the other sheet's side, tangent there, crossed it
        // by a rounding moved whole at the end and 3.55e-5 on, the touch's miter gone (a
        // T-junction is the curves' meeting, `sameMeeting`)
        "chain 3 8 3 0 3 6 5 0 4 4 0 4 4 3 6 0 2 3 2 2 4 2 3 1 1 1 2 3 4 5 3 0 3 2 4 4 1 1 1 1 1 3 0 1 0 0 1 3 0 8 3 4 5 5 2 1 1 1 4 6 5 6 4 2 6 0 1 1 0 4 1 3 0 4 3 2 3 3 4 0 3 4 1 1 4 4 4 6 3 4 4 3 3 3 3 1 1 5 1 5 1 2 4 1 3 1 5 3 6 0 2 3 5 5 0 2 0 3 3 4 2 4 0 1 12 0 2 4 1 16 3 1 4 4 2 6 5 3",
        // The locus_solids session on 634fd16f (ft, run 51290): (hull ∪ box) − hull, then a
        // box whose bottom edge, 1e-5 inside the first box's bottom, crosses two edges at a
        // corner of it as near: taken in the edges' numbering, the shallow crossing first
        // left a vertex within reach of two faces away from their edge, refused forward and
        // made mirrored (pave.edgeEdge: pairs as near taken the steeper first)
        "solids 1 8 1 4 2 2 3 1 4 4 2 4 1 4 2 0 4 1 2 2 0 2 1 0 2 4 0 3 2 3 7 13 5 10 3 2 0 0 4 2 4 3 4 3 1 0 7 10 5 0 3 1 7 4 2 4 1 4 1 3 1 3 4 2 3 4 2 4 1 4 2 1 2 0 3 1 6 3 9 3 1 1 0 1 4 1 3 3 4 3 2 2 5 6 1 0 4 2",
        // The locus_solids session on 634fd16f (fu, run 148895): (plate ∪ plate) ∪ box, the
        // second plate's end and the box's side one plane to 1.6e-13, tied by the operands'
        // order; the side given the end's plane came within the tolerance of the first
        // plate's end the paves found apart from it, refused A ∪ B, made B ∪ A (a group's
        // plane keeps a face apart from either operand's features, `keepsApart`)
        "solids 3 0 5 3 1 4 1 2 3 2 3 4 3 0 9 2 12 2 3 3 0 5 4 1 4 2 2 4 4 3 4 2 9 2 14 15 0 1 0 2 3 1 2 2 4 2 0 2 2 1 11 5 6 14 1",
        // The locus session on 634fd16f (fv, run 67571): a sheet of three rings extruded 4,
        // turned about x and sliced 9.8e-6 over a corner where two regions touch, an arc
        // leaving it at 35°: its crossing 1.7e-5 from the corner was another mark, the arc's
        // cylinder a third bound by the corner, and the material from the corner to the
        // regions' far sides lost (a curved edge's root in its end's contact is the end)
        "chain 3 8 3 3 1 3 0 6 3 5 1 6 1 3 0 5 1 1 2 2 3 2 2 1 3 0 2 1 1 1 5 3 4 4 6 2 3 2 5 0 0 3 2 1 3 1 3 2 8 3 3 1 4 0 2 6 2 5 6 0 2 5 2 1 6 1 2 1 1 3 1 1 1 1 4 2 4 1 2 0 4 1 3 4",
        // The locus_solids session on e40838c9 (fw, run 302556): box ∪ hull ∪ box − box,
        // moved whole 2.2e3 out: the difference's edge between two merged vertices lies on
        // the cutter's line the tolerance off their chord, and the overlap rules measured the
        // middle of that gap against the edge's faces at the tolerance to rounding, refused
        // at_tolerance (a gap between the ends of a face's own edge is on it by record)
        "solids 0 2 4 3 4 0 1 1 0 0 1 1 9 2 8 9 3 3 1 8 1 0 0 4 1 2 4 0 4 1 4 1 1 0 1 0 2 3 0 3 0 2 2 1 1 3 -1 9 14 3 0 3 0 0 3 0 4 1 2 1 1 14 5 8 4 0 1 0 0 2 0 4 1 2 3 1 9 4 12 3 1 2 6 1",
        // The locus_solids session on e40838c9 (fx, run 209925): (plate − plate) ∩ hull, the
        // hull's apex merged with the plate's top corner and its three edges from there
        // passing the plate's bottom corner within reach, each sharing the piece between the
        // corners with the plate's corner edge, two at 19°; one edge of the first operand
        // asked per piece, refused A ∪ B, made B ∪ A (every edge of each asked, `commonBlocks`)
        "solids 3 0 5 0 2 4 1 2 3 3 1 3 2 0 2 2 6 3 1 2 3 4 2 3 3 4 0 3 5 3 2 11 10 10 1 1 1 4 3 4 0 2 3 4 3 2 0 2 3 0 1 2 0 2 7 7 2",
        // The locus_solids session on 42ba0dd6 (fy, run 17595): box ∩ box ∩ box, a strip of
        // the turned box's side along its edge with the bottom, the tolerance to rounding
        // tall, facing the bottom apart to rounding: its corners refused it as lying on the
        // bottom though its sample lay on the bottom's boundary; refused A ∩ B, made B ∩ A
        // (the corners refuse at their band only where the sample is over the face)
        "solids 0 0 3 2 4 0 4 1 1 5 -1 2 15 3 2 0 2 4 2 3 2 3 0 1 1 2 2 14 6 6 2 1 0 2 3 1 4 0 1 3 1 0 3 11 11 2",
        // The locus session on 42ba0dd6 (fz, run 25581): hull ∪ plate ∪ plate, the second
        // plate's upright corner edge on the hull's face at 45° and within reach of the first
        // plate's side, turned by the angular tolerance's own angle: its ends stood at one
        // place along the two faces' line to rounding, and the overlap rules refused the union
        // the boolean made, every mark outside the side (refused only where the pieces hang
        // on the pair, `Along.places`)
        "solids 1 7 4 2 4 1 0 1 3 4 3 1 0 2 0 0 3 0 1 4 0 2 0 0 2 0 1 1 -2 0 15 2 1 3 0 3 2 0 2 2 0 2 3 2 3 0 2 4 4 12 -1 10 0 1 3 0 3 4 0 1 2 2 4 2 0 2 1 2 0 2 10 1",
        // The locus session on 42ba0dd6 (ga, run 47872): a difference, offset 1.5 round,
        // a difference; moved whole (turned 0.3, 1000 out) an arc of the band leaving a
        // vertex west under the x axis within the zone, put in the upper half where it
        // parted from the axis, was put before an arc leaving east just over it by their
        // samples, the order about the vertex the other way round and 4.8 of area lost (two
        // leaving the opposite ways go in their half's order, `leavesBefore`)
        "chain 2 8 2 4 1 5 6 0 3 2 3 3 5 6 4 2 3 6 1 0 1 2 4 3 1 3 1 3 4 3 4 6 5 2 2 4 4 1 1 3 1 3 0 4 4 4 0 3 6 6 1 2 6 6 6 4 1 2 6 2 5 3 2 4 3 2 1 3 1 8 2 2 2 4 4 0 3 4 6 6 3 3 2 6 1 1 4 2 4 1 0 1 1 3 0 3 1 3 1 2 8 3 2 1 1 2 0 5 1 2 5 4 2 0 5 3 6 1 2 1 3 4 1 2 0 3 4 2 2 1 1 12 3 0 3 0 3 6 2 0 4 4 5 0 1 2 1 6 6 0 1 2 0 1 1 1 4 1 0 1 3 2 7 1 5 0 1 5 4 1 4 0 1 0 3 6 0 4 2 3 4 2 3 2 8 0 5 3 3 0 4 1 0 3 2 3 2 2 2 3 4 3 3 1 0 0 1 0 0 3 4 1 0 1 2 1 3 5 3 1",
        // The locus_solids session on 42ba0dd6 (gb, run 317490): hull ∪ plate ∪ wall, the
        // plate's top front edge on the hull's face at 45°, the wall's thin side in one plane
        // with the plate's end and its bottom edge across the plate's corner edge and the
        // hull's edge from that corner, one merged vertex on both: the feature-size rule
        // measured it off the hull's face by its plane, though a pave of the face's edge, and
        // the imprints of the wall's side and the plate's end disagreed (`imprint_unmatched`;
        // on the face by record, refused below_feature_size)
        "solids 1 8 4 1 1 3 1 1 0 1 4 2 1 4 4 0 0 4 2 1 3 4 3 4 3 1 1 3 7 12 11 10 3 2 2 0 2 0 2 0 4 3 0 1 0 0 6 6 0 11 0 3 3 1 5 2 3 4 1 0 3 4 1 4 0 1 0 2 -1 6 13 0",
        // The locus_solids session on 42ba0dd6 (gc, run 213278): (box ∪ plate − box) ∩ box,
        // the first box's side and the plate's one plane facing apart, the cut's side facing
        // as the plate's 1e-4 off; the tie rule, read pair by pair, ordered the three planes
        // in a circle and the sort took the operands' order: 17 vertices A ∩ B, 16 B ∩ A
        // (the inner plane read along the way every plane faces, `TieFace.wayOf`)
        "solids 0 1 2 1 4 1 2 0 0 6 2 9 5 8 4 3 3 2 2 3 1 4 2 4 2 1 9 -1 6 3 0 3 0 2 3 2 4 0 3 0 1 2 2 11 1 13 3 1 2 0 2 4 1 4 0 4 2 1 5 11 2 13 1",
        // The locus session on 42ba0dd6 (gd, run 105206): hull ∪ box ∪ wall ∪ box, the union
        // of the first three touching itself on two records one plane to rounding, the last
        // box's side facing as one of them 1.5e-5 off; the same circle, 49 vertices A ∪ B,
        // 50 B ∪ A (the two records one plane to rounding carry both ways, `wayOf`)
        "solids 1 8 4 1 4 2 3 1 3 3 1 4 0 4 3 2 0 1 4 0 4 1 2 0 1 1 0 0 3 3 7 2 8 1 2 7 3 1 0 2 4 3 4 1 2 0 2 1 1 7 11 7 1 0 6 0 3 3 1 3 4 0 4 4 1 3 3 2 3 0 1 3 8 7 8 10 0 3 0 2 4 1 3 1 3 2 2 9 3 4 15 0",
        // The locus_solids session on 59ce02d1 (ge, run 46289): box ∪ box ∪ box, the union's
        // bottom edge joined on the first box's line (2e-5 over the second box's bottom) A ∪ B
        // and on the third's B ∪ A (the two as near the faces); the second box's edge crossed
        // the side's plane the tolerance from the first box's line to rounding, outside the
        // side and on the bottom's boundary, and the overlap rules refused the union one way
        // round (refused only where the point decides the pair, `planar_faces.Band`)
        "solids 0 3 4 2 4 2 4 0 0 0 1 0 6 5 8 2 2 0 3 4 3 4 2 4 3 2 7 7 6 8 0 3 0 2 4 2 4 2 4 2 1 6 -1 7 11 0",
        // The locus session on 59ce02d1 (gf, run 71685): hull ∪ plate ∪ wall − box, the
        // box's top in the plane of the plate's bottom, a strip of it inside the wall 2.1
        // tolerances thick; mirrored, a sample the tolerance clear of the wall's two bottom
        // edges to rounding, and every ray toward either passed within the tolerance of it
        // (`limit_exceeded`; a ray passes an edge at the body's zone, `raycast.edgePasses`)
        "solids 1 8 4 1 2 1 2 3 4 1 0 3 1 4 3 0 0 3 4 0 1 4 2 3 3 4 0 2 6 0 0 0 0 0 6 1 5 3 3 2 1 2 0 3 3 4 0 2 4 3 1 11 9 2 0 1 3 1 3 2 0 4 1 0 4 3 1 4 2 3 4 11 3 0 2 0 0 2 0 1 1 3 3 1 7 1 11 10 1 0 2 1",
        // The locus session on 59ce02d1 (gg, run 125756): plate ∪ plate ∪ plate with a gap ∪
        // hull, the union's chain down the first plate's end joined on the thin plate's
        // upright edge's line (4.2e-4 long), which held the hull's vertices 0.5 away the
        // tolerance less 7e-13 in place and one of them 8e-11 past it moved whole (a quarter
        // turn, 2.2e3 out), a vertex more (a line off its record's vertices is known to their
        // rounding times the lever, `simplify.Known`)
        "solids 2 0 2 0 4 0 3 2 2 10 0 9 10 3 3 2 2 3 1 3 3 4 2 1 12 0 11 13 0 2 3 0 3 2 1 4 0 1 4 1 3 4 1 3 8 14 15 0 2 1 8 0 2 2 0 3 0 4 0 1 4 4 0 0 4 2 3 4 3 4 4 2 0 2 0 3 2 11 8 10 5 0 3 0 1",
        // The locus session on 59ce02d1 (gh, run 89448): plate ∪ plate, then with a hull. The
        // first plate's plane, given to the hull's side in one plane with it, took that side
        // the tolerance to rounding from the second plate's side where its corner edge
        // crosses the side's edge; read again, that crossing was outside the side in place
        // and on its boundary mirrored, the difference refused one way and made the other
        // (refused alike where the press to rounding changes the plane chosen)
        "solids 2 2 3 2 4 2 4 2 2 6 2 3 15 3 1 2 0 2 2 3 1 4 0 2 0 3 5 6 14 16 0 1 1 6 3 1 0 2 4 1 3 2 2 2 1 4 2 0 2 4 2 4 1 3 8 13 6 11 0",
        // The locus_solids session on 8536a304 (gi, run 44755): a plate 3 tolerances thick ∩ a
        // hull whose corner lies 1.5e-5 behind the plate's side, two of its edges from there
        // across the side's plane to its top edge; the sliver of the side between them, every
        // sample and corner within the zone of the hull and no seam deciding, had no
        // component: its piece of the top edge, inside the hull with both ends on it, joined
        // nothing (`unclassified`; contagion across a piece whose ends share no face of the
        // other, a fragment with no reading taking its component's class)
        "solids 3 0 5 3 0 1 0 0 4 0 2 3 2 4 13 4 10 2 1 1 6 2 3 0 3 0 2 2 4 2 0 4 3 1 4 0 0 4 3 3 2 12 12 4 10 2",
        // The locus_solids session on 8536a304 (gj, run 105065): a box turned 1e-6 ∩ a hull
        // whose face at 45° to the box's side passes 1.06e-5 from the box's vertical edge,
        // the hull's vertical edge 1e-5 off the side and 2.5e-5 beside it; the chord across
        // the side's corner was a run of its edges, and the hull's face was cut along the
        // chord as well as the run, the side's strip left with no twin and no reading
        // (`unclassified`; a run of several blocks imprinted by its blocks alone)
        "solids 0 2 4 1 3 2 4 0 0 7 1 12 8 6 12 3 2 1 7 1 4 1 2 4 1 3 0 1 1 1 1 4 1 4 0 1 3 4 1 1 3 3 6 3 4 7 2",
        // The locus_solids session on 18a39230 (gk, run 109675): hull ∪ wall ∪ box ∪ hull; the
        // box's bottom front edge along the union's edge 1.4e-5 from it, the two lines
        // symmetric about the front and the bottom, joined on the least record (the union's in
        // place, the box's mirrored); the last hull's crossing beside it was within reach of
        // the front's boundary one way and not the other, the last union refused
        // `below_feature_size` in place and made mirrored (a tie joined on the line through
        // the run's ends)
        "solids 1 5 2 1 0 4 3 2 3 1 2 0 3 2 2 1 1 1 1 0 -2 5 15 3 3 3 1 5 3 3 4 2 1 4 0 1 4 1 14 5 3 10 0 1 0 0 3 1 4 2 3 2 3 1 9 9 5 0 1 1 8 2 1 0 4 0 1 1 3 4 4 2 0 4 0 2 2 0 3 3 0 4 3 0 0 0 3 7 1 12 5 6 2 0",
        // The locus_solids session on 18a39230 (gm, run 152697): hull ∪ wall ∪ box ∪ hull; the
        // union's bottom edge along the wall's side joined on the first hull's line, 1.5e-5
        // over its ends, and the last hull's corner 2.55e-5 from the edge's ends' segment and
        // 1.1e-5 from its line, off the edge by the segment: the intersection kept a sliver
        // of the hull's side 2.5e-5 tall that the edge's line crossed, a loop wound backwards
        // (`NotValid`; a vertex within reach of an edge's line is on the edge)
        "solids 1 8 3 4 1 1 0 1 1 3 4 2 0 2 4 1 4 1 1 1 1 1 1 1 1 3 0 2 6 1 6 6 5 12 3 1 3 1 5 4 1 2 1 3 4 4 0 2 1 9 4 6 11 0 3 0 1 4 0 4 1 2 1 3 6 0 4 3 0 1 1 8 2 0 0 2 3 0 0 1 1 2 0 1 1 1 4 0 3 0 2 0 1 0 4 3 0 2 0 1 12 2 7 6 0",
        // The locus session on 18a39230 (gl, run 64865): wall ∪ wall ∩ hull, a
        // tetrahedron's edge joined from the second wall's corner edge (2e-3 long) and a
        // section below it; the wall's line, nearer the faces, held the hull's corner 1.94e-5
        // off it (a tolerance of 2e-5, known along the 2e-3 alone) clearly in place and to
        // rounding moved whole 3e5 out, where the section's line was taken, the area 9.1e-6
        // different (a model's edge is known along its whole line, `Line.known`)
        "solids 3 1 3 2 1 3 3 0 4 1 0 2 2 -2 -2 14 12 3 1 3 1 5 1 2 3 1 1 3 2 1 2 1 4 -2 5 12 0 1 1 7 2 3 0 4 4 1 2 3 1 0 1 2 3 4 1 2 2 4 4 2 4 2 1 7 12 1 4 2 0 -1 0 1 3 1 1 2 2",
        // The locus session on 6e619eb1 (go, run 23477): box ∩ box (the step's union
        // failed), touching along a line, their sides there one plane and 1e-5 apart facing
        // apart, overlapping 4e-5 along it, the common block's ends a corner of each; its
        // two edges' lines tied and it took the line through its ends, 0.24 rad out of the
        // middle plane, an edge of four coedges (`NotValid`; the line between the block's
        // two lines, `betweenLine`)
        "solids 0 0 2 2 4 0 2 2 1 5 6 7 7 1 3 0 2 4 1 3 2 4 2 3 5 -2 8 13 2",
        // The locus_solids sessions on 6e619eb1 (gp, run 107446; gr, run 186726): a tied
        // common block whose tie (tiedLines' `near`, `oneLine`) read the placement's band
        // and went the other way moved whole; the chord through its ends could not join
        // the chain where the kept line did (moved whole 39 vs 37 vertices; 65 vs 66). The
        // line between the block's two lines (`betweenLine`) joins either way
        "solids 0 0 4 0 1 1 4 3 2 5 7 0 16 3 1 1 7 4 0 4 0 3 0 0 2 3 4 0 1 4 1 1 1 0 4 2 4 1 1 0 2 2 1 2 14 5 15 0 3 0 3 4 1 3 0 4 1 1 11 4 6 15 0 2 2 2 4 0 4 3 4 0 3 7 2 -2 9 4 1 1 2 0 2 0",
        "solids 1 5 2 1 3 0 2 2 0 4 0 2 4 0 2 0 2 3 2 3 5 9 15 3 3 1 8 3 0 1 2 1 2 2 2 2 2 2 1 3 2 2 1 4 1 1 2 2 1 0 1 2 3 -2 2 8 4 0 3 1 7 0 3 2 1 4 4 2 4 3 3 2 3 1 3 0 0 0 3 2 4 0 2 1 -1 -2 14 6 1 2 0 0 2 3 4 1 2 2 0 2 1 1 0 6 10 1 0 4 0 3 2 2",
        // The locus_solids session on 6e619eb1 (gs, run 178698): wall − wall, then with a
        // hull whose corner lies 1.28e-5 from the difference's edge kept on its own line;
        // the union and the difference kept a triangle 2.2e-5 across at its wide end, the
        // edge's line, off the corner it leaves, crossing the hull's section inside it:
        // -5.1e-11 by its curves, read as wound backwards (`NotValid`; an outer loop within
        // the sliver's limit of no area is the sliver rule's, `sliver_face`)
        "solids 3 1 5 2 0 3 3 3 4 3 1 4 1 0 6 8 16 3 2 3 1 5 2 1 4 3 3 4 3 1 2 0 1 3 9 4 5 2 1 0 0 0 0 11 5 3 1 6 2 2 2 0 2 2 0 3 3 3 3 4 4 3 2 0 0 3 0 1 3 0 1 2 1 8 -2 5 15 2",
        // The locus_solids sessions on f3807c3a, the paves' canary's first trips (gt, run
        // 7220; gu, run 89532): plate ∪ hull − hull, then with a box, at a zone of 1e-4; and
        // hull ∪ wall, then with a wall. A face crossed an edge of the first operand beyond
        // its corner's reach (2.8e-4, 2.24e-5) and within reach of the corner's other edge
        // by that edge's gap, its far end's (2.24e-4 from it, a reach of 2e-4 and a gap of
        // 8.8e-5; 2.08e-5, 2e-5 and 5e-6), its foot in that edge's end strip; edge–face
        // never tried its crossing against its own operand's edges, and the edge was
        // neither split nor refused (`crossingOnEdges`: refused `edge_too_short`)
        "solids 2 3 4 2 4 3 4 2 0 2 0 2 5 -1 0 2 3 1 1 8 3 2 4 4 1 2 1 3 0 2 2 4 3 2 4 2 0 2 0 2 4 2 1 2 2 3 1 6 8 13 0 3 1 8 0 1 2 3 2 3 4 4 1 1 2 4 0 1 1 1 0 2 1 3 4 3 1 1 3 2 9 -1 3 3 1 3 0 3 4 1 3 1 3 3 1 4 -1 10 5 1",
        "solids 1 8 0 2 2 2 0 3 1 0 1 0 1 3 0 2 1 3 0 0 1 2 2 0 4 0 2 0 1 1 1 6 3 -2 1 1 9 3 0 1 -1 1 6 6 2 3 1 3 2 1 4 4 0 2 2 1 4 3 2 3 0 5 0 3 3 1 3 2 1 2 4 1 4 2 1 3 0 3 8 6 -1 9 16 1",
        // The same round's third (gv, locus_solids run 86383): box ∪ hull ∪ box, trimmed by a
        // plane; the trim's crossing of an edge 2.35e-5 from its corner, 2.15e-5 from the
        // corner's other edge (a gap of 5e-6, its far end's), the foot 9.6e-6 from the
        // corner (made without the canary, now refused `edge_too_short`)
        "solids 0 0 1 0 3 0 2 3 2 -2 -1 13 12 3 3 1 8 1 3 4 4 4 3 1 3 2 1 0 4 2 1 4 0 1 3 4 3 2 4 2 3 0 2 2 2 11 5 8 5 0 2 0 0 4 1 4 2 4 1 2 3 2 1 8 0 0 0 1 -1 13 0",
        // The same round's locus sessions (gx, locus.1 run 1047244; gy, locus.2 run 979668):
        // the canary again, a merged vertex on an operand's edge by the segment and its gap
        // (2.44e-4 against a reach of 2e-4 and a gap of 9.0e-5; 2.73e-5 against 2e-5 and
        // 8.9e-6), never asked; both clean since the crossings are asked against every edge
        // of both operands (99d9aea5)
        "solids 2 0 4 2 4 2 4 1 0 2 1 0 9 7 9 5 3 2 3 0 5 3 0 2 0 1 3 4 1 4 0 3 6 3 13 4 5 0 2 3 1 5 2 1 2 4 1 4 0 2 4 0 1 0 7 14 4 13 0 2 1 8 1 2 1 3 1 1 0 1 1 3 4 2 4 1 2 0 0 1 1 0 1 1 1 1 0 1 8 0 1 2 1 3 9 5 2 1",
        "solids 3 1 3 1 1 4 1 3 4 0 1 4 2 13 9 5 16 3 2 1 7 4 3 0 0 4 4 2 1 0 1 4 4 3 4 1 4 1 4 1 2 0 2 3 8 1 5 10 0 2 1 6 2 2 4 3 1 1 1 0 2 2 0 4 2 4 3 0 1 3 3 3 6 5 9 8 0 3 3 1 3 2 2 4 0 1 4 1 2 3 0 3 7 12 2 5 3 2",
        // The locus session on f3807c3a (gw, run 155696): one ring along y = 2 through (2, 2)
        // and (5, 2) twice, extruded 5; two regions touching at (5, 2), an arc there the
        // flatter at a cusp of the two and the tighter at (2, 2), a cusp of one region. The
        // cusp matcher read that arc's points as taken at (5, 2), out of order, and matched
        // nothing at (2, 2); the two first chords lay on one line at every doubling, a spike
        // pruned from the caps and the sides left open (the cusps matched tightest first,
        // each tighter arc read in parameter order)
        "chain 1 6 2 2 3 2 5 2 6 2 2 2 5 2 4 1 1 0 1 3 1 1 2 1 4 1 2 1 1 3 5",
        // The locus session on 35e1aa5e (ha, run 44077): plate − plate at zones 1e-4 and
        // 1e-5, then with a hull whose face, 0.0136 rad off the plate's end, hinges on it
        // along the hull's edge and turns 0.0067 rad into the plate about it, its corners
        // either side of the end's plane beyond the end; the union ordered it by the turn
        // inside the plate's wedge where the classification read it outside (four coedges;
        // ordered by the class)
        "solids 2 2 3 2 4 1 3 3 2 10 10 11 14 2 2 2 1 2 2 3 3 4 0 3 6 3 11 9 14 12 1 1 1 7 1 0 0 0 1 2 2 2 2 2 2 1 2 1 4 1 4 0 0 4 3 0 3 6 2 10 7 8 12 0",
        // The locus_solids session on 35e1aa5e (gz, run 94749): box ∪ wall − hull, then ∪ a
        // box whose side lies 1.5e-5 inside the wall's thin side; the hull's face passing the
        // front face's open mouth between two shared vertices 6e-5 apart, the gap's middle
        // 1.5e-5 from an edge's line kept off its merged end, was read touching along it
        // (`pinched` on a made union; a gap off a face by its loops is on its boundary only
        // within reach all along, `planar_faces.keepsWithin`)
        "solids 0 2 3 1 4 3 4 0 3 7 1 13 10 -2 2 3 3 3 1 5 3 3 4 1 1 2 2 0 3 0 0 3 11 -1 8 13 0 2 1 8 4 2 1 2 4 4 3 4 3 4 1 2 0 1 3 0 3 1 1 4 1 0 3 0 0 0 5 1 14 10 10 15 1 3 0 0 3 1 4 0 4 2 3 3 8 13 5 0",
        // The locus session on e2f02498 (hc, run 763093): hull ∪ box moved whole 1e3 out; the
        // hull's face over the box's top meets the top's plane at its edge's reach to rounding
        // all along a gap 1.03 long, halved down to the band part by part, a hang (a part
        // with an end at the reach to rounding that one straight edge holds at it is settled,
        // `planar_faces.keepsWithin`)
        "solids 1 6 4 3 1 2 3 2 4 2 1 4 3 4 2 3 2 0 2 2 1 3 6 11 11 4 1 2 0 3 4 3 4 0 4 2 0 1 0 1 8 0 10 15 0 3 8 1",
        // The locus session on 35e1aa5e (hb, run 213795): (box ∪ hull ∪ box) ∪ box moved whole
        // far; the union's bottom face has two corners across a mouth past twice the
        // tolerance by 5e-10, its middle the tolerance from both to rounding there: the
        // overlap rules refused the union the boolean made (`at_tolerance`; the rules run on
        // a pair past the minimum feature size by their rounding, `overlap.refuseNear`)
        "solids 0 0 4 1 2 1 4 0 0 8 2 11 7 -1 14 3 1 1 7 1 0 3 2 4 2 4 2 4 0 4 1 4 2 1 2 3 4 3 4 1 0 0 4 2 11 13 3 15 0 3 0 2 4 1 4 1 4 3 2 -2 14 -1 13 0 1 0 2 3 1 2 0 1 3 1 3 12 -1 3 0 2 2 2",
        // The locus_solids session on e2f02498 (hd, run 266899): plate ∪ flat tetrahedron
        // turned 45°; the union's section a strip about the zone across whose ends lie
        // 1.3e-4 rad off its sides, merged by the sketch's build into two edges between one
        // pair of vertices, a cycle of no area read as a hole in no face (`NotValid`; the
        // merge keeps the cycle's sense, `sketch/boolean.zig` `cyclePieces`, and the strip is
        // refused a sliver)
        "solids 3 0 5 3 0 3 4 2 3 1 1 3 2 7 7 7 3 1 3 3 2 3 0 1 3 2 2 4 2 2 3 0 3 2 10 7 -2 8 0",
        // The locus session on 422ead98 (he, run 140181): plate ∪ box − hull, then ∪ wall at
        // zones 1e-4 and 1e-5; the hull's corner on the wall's side, one merged vertex on two
        // of its edges near it, the face between them holding two runs from the corner to
        // it: the first found decided, refused in place (a line 2.07e-4 off the side against
        // 2e-4, `below_feature_size`) and made mirrored (every run is held to the plane,
        // `pave.Filler.alongBoundary`)
        "solids 2 1 3 1 2 3 4 3 3 5 12 6 1 2 10 3 3 0 3 4 1 3 3 4 1 1 10 1 2 6 0 3 1 7 3 4 0 4 3 2 0 1 2 3 3 4 3 0 0 0 1 0 1 2 1 3 1 10 3 2 11 1 3 3 1 5 0 1 4 0 3 4 0 0 4 0 0 1 6 3 5 10 0",
        // The locus_solids session on 6e619eb1 (gn, run 45542): box − hull, the hull's face
        // holding two runs from one merged vertex to another, their lines 2e-5 off the box's
        // face to rounding, one read at the tolerance and one within it; the first found
        // decided, refused in place (`at_tolerance`) and made mirrored, taken for a frame
        // difference at the band until he (every run is held to the plane)
        "solids 0 2 3 0 3 0 1 3 2 4 8 9 13 3 3 1 4 1 2 1 0 3 3 0 0 2 4 2 0 3 0 0 0 0 9 9 2 16 1",
        // The locus_solids session on 86fb10ff (hg, run 116194): box ∪ wall − hull, then ∪
        // plate; the plate's side 1.5e-5 beside the box's, across the box's edge kept on its
        // line 1.5e-5 from its chord: the side's strip past the edge, with no twin and
        // outside it in both imprints, was checked at a sample in its own plane, past the
        // tolerance from the line there and inside by the chord (`imprint_unmatched`); a
        // sample is placed at its foot in the partner's plane (`classify.sameDomain`)
        "solids 0 1 2 0 3 2 4 1 3 5 7 10 5 3 3 3 1 3 1 3 4 1 0 4 1 0 2 0 1 7 2 11 12 12 0 3 1 8 0 0 2 3 1 1 2 0 0 1 0 3 4 4 4 0 4 0 4 3 4 2 3 1 1 1 7 3 14 12 1 3 3 0 3 1 1 3 4 2 4 3 0 4 0 2 1 4 10 11 1 2 4 0",
        // The locus session on 86fb10ff (hh, run 252828): plate ∪ box ∩ box ∪ hull; a
        // face's plane 1.6e-5 off its corners and 1.5e-5 from a coplanar face of another
        // solid that its corners kept 3.1e-5 from: never paired in place (the face
        // index's boxes by the zone from the edges), paired and read `faces_intersect`
        // moved to 3e5 (the boxes hold the face's surface's reach, `index.readBox`)
        "solids 3 0 3 4 1 4 0 1 4 2 1 3 2 8 11 6 14 3 1 0 2 4 1 2 0 3 0 1 7 0 1 0 2 -1 2 1 11 0 2 0 0 4 1 4 2 4 1 3 8 13 4 16 2 1 1 8 2 4 4 0 0 0 4 0 0 4 1 4 3 4 0 4 0 1 0 3 4 0 2 0 2 0 0 0 0 2 13 8 3 0 1 6 2",
        // The locus session on 871cf560 (hj, run 32877): a sheet of two rings, arcs in each,
        // extruded 6; two regions touching along a line, a ray 8.7e-6 off it at 8.7° and 40°
        // to their faces there. It passed the line, left the first region 1e-5 on (one
        // place with the line) and entered the second 5.7e-5 on, the two within the zone of
        // each other between: the side after the first place read on the boundary, so in,
        // a touch from outside, the count at two (a clean crossing ending a place says the
        // side past it, `raycast.cleanSide`)
        "chain 2 4 2 6 4 0 6 2 0 1 1 3 0 3 4 3 6 5 4 5 0 4 4 6 0 2 3 1 1 1 3 0 3 2 1 1 1 1 1 0 1 3 1 2 3 6",
        // The locus session on 871cf560 (hk, run past two minutes): a sheet of two rings,
        // arcs in each, offset 2e-5 with a bevel; the offset's vertices near (1, 2) closer
        // than the zone, cut round among themselves pass after pass, and the copies of each
        // edge cut copy by copy: 6177 copies of one edge, 78 million cuts at the eighth
        // pass, 13 s and 2 GB alone, past the bound on a loaded runner (cut once per edge,
        // its copies taking its pieces; refused `limit_exceeded` as before, in 0.2 s)
        "chain 2 4 3 5 1 2 1 2 4 4 1 1 1 1 1 3 1 1 0 0 8 5 5 3 3 0 2 4 5 2 1 1 3 2 2 2 0 1 0 0 3 4 2 1 1 1 3 1 1 1 1 0 0 1 1 1 10 2 5",
        // The locus session on 7221c762 (hl, run 201093): box ∪ hull − wall ∪ box, moved whole
        // 3.7e5 out; after the difference a run along y = 3.99999 held by a flat source line,
        // known over a short span (at the tolerance far out, its band 3e-4), and a sloping
        // one: the flat line taken in place and the sloping one far out, and the last box's
        // edge met the run's edge from one and passed it from the other (a record at the
        // tolerance as near the faces as the nearest leaves the run at the tolerance,
        // `simplify.hold`)
        "solids 0 3 4 2 4 2 3 3 3 10 6 0 4 3 3 1 8 2 4 1 2 4 2 4 2 3 3 2 0 4 2 0 2 1 4 0 3 4 1 1 2 0 3 4 3 14 2 3 7 0 2 3 1 4 3 0 2 1 2 4 2 0 4 1 0 12 13 12 1 1 0 0 2 0 4 0 4 0 2 7 2 0 3 4 7 0 2 8 2",
        // The locus session on 871cf560 (hm, run 234802): box ∪ tetrahedron ∪ hull, sliced
        // 3.6e-4 under the tip of a notch in the box's front that the hull's two faces fill:
        // their edge's crossing within the zone of each side's and the sides' 1.6e-5 apart,
        // the faces' marks dropped, the outline open and the section empty with the solid
        // inside (an open outline refused, `section.closedOutline`: below_feature_size)
        "solids 0 2 3 0 4 0 4 1 0 1 0 0 3 5 4 3 3 3 3 2 4 4 2 4 1 2 3 4 1 4 2 12 7 5 12 0 1 1 7 3 1 0 4 4 1 1 0 0 3 0 3 1 1 4 3 3 3 3 3 3 0 2 6 2 6 4 8 10 0",
        // The locus session on a6c2690d (hn, run 159730): box ∪ hull ∩ box ∪ wall; a top edge
        // on the line of a side of the first box's top, 6.6e-5 past its end, crossed it at
        // its end by the turns in place and missed it mirrored: the tops' group pressed to
        // rounding, refused in place and made mirrored (segments on one line meet where
        // they overlap, `pipeline.crossingAlong`)
        "solids 0 2 3 2 4 0 3 3 1 4 4 4 14 3 2 1 8 0 3 3 4 4 4 2 3 1 0 4 3 4 2 0 3 0 0 4 4 0 1 0 2 2 0 2 1 1 4 5 14 7 0 1 0 2 4 1 4 0 3 0 2 2 0 1 2 1 -1 -2 7 2 2 3 3 1 5 2 1 3 0 2 3 4 2 4 0 2 8 2 -2 2 2 0",
        // The locus session on 44d304b3 (ho, run 280712): a sheet of two rings less one,
        // arcs in each, extruded 1 and turned about x; sliced 5.65e-6 inside a lying
        // cylinder's lowest generator: the cylinder touched, its end arcs crossing 9.5e-3
        // apart, the section open (a turn within the zone touches once,
        // `curve_surface.conicPlane`)
        "chain 2 4 4 0 2 4 4 0 3 2 1 3 1 1 0 0 2 3 8 2 6 3 6 6 5 1 6 3 4 5 3 1 3 1 1 3 3 4 3 1 0 1 2 2 3 2 0 1 4 1 3 2 2 1 2 4 5 3 3 1 2 0 1 1 0 1 3 1",
        // The locus session on fa3db463 (hp, run 133417): plate ∪ hull ∪ plate ∪ plate at
        // zones 1e-5 and 1e-4; sliced over the last plate's bottom, 1e-6 rad off the plane,
        // four corners within the zone along three edges in the plane: a piece 50 long
        // between the run's ends cancelled a side's, the outline open (the piece between
        // a run's ends is the run, `section.ownEdgeInPlane`)
        "solids 2 1 4 2 3 0 3 0 3 5 3 11 13 9 1 0 4 3 3 1 8 3 4 4 4 3 0 4 0 1 2 1 3 1 2 3 3 1 0 0 4 0 3 0 1 0 1 5 0 1 0 1 0 5 5 11 0 2 2 3 4 2 3 0 3 3 3 0 7 4 11 0 3 2 1 4 2 4 1 3 0 1 7 2 5 4 5 11 0",
        // The locus session on c642f546 (hq, run 69993): two rings offset 2e-5 with square
        // joins, extruded 2; the section's build merged an edge with a cut 2.9e-5 beside it
        // and nested a hole by the piece's chord against its end's place in the overlay's
        // order: refused hole_outside_outer (nested by the half-edges, `boolean.build`)
        "chain 2 5 5 3 1 6 3 4 3 4 5 1 4 2 2 2 3 6 1 5 6 1 3 3 5 5 6 5 1 4 2 4 4 4 4 3 3 1 1 10 3 8 3 2",
        // The locus session on 422ead98 (hi, run 142253): hull ∪ plate ∪ plate ∪ wall at zones
        // 1e-5 and 1e-4, made forward and refused the other way round: the overlap rules'
        // coplanar overlay took its plane and order from the faces' numbers
        "solids 1 7 3 4 3 4 0 2 3 1 0 1 4 2 3 4 0 3 1 3 0 0 0 3 0 0 2 1 11 13 13 15 3 1 2 1 3 2 3 1 3 1 2 9 9 7 3 0 1 2 2 4 1 2 3 4 3 3 1 5 11 12 0 1 3 1 3 2 1 3 0 2 3 4 0 1 1 14 4 5 2 0",
        // The locus_solids session on 019b9ad3 (hr, run 173177): plate ∪ plate at zones 1e-4
        // and 1e-5, refused forward and made the other way round, the same overlay (read in
        // every holding plane and either order, `overlap.coplanarOverlap`)
        "solids 2 1 4 1 2 1 2 1 1 2 10 9 4 1 2 2 3 4 2 3 0 1 3 2 6 0 5 7 0",
        // The locus session on 019b9ad3 (hs, run 152836): plate ∪ plate at zone 1e-4, refused
        // forward and made the other way round, hr's overlay
        "solids 2 2 4 3 4 1 4 3 1 9 11 0 5 3 1 2 1 2 1 3 1 3 1 2 0 5 9 3 0",
        // The locus session on 6b2acd45 (ht, run 48754): box − plate turned a half; two
        // crossings 2.71e-5 apart with gaps of 9.4e-6 kept apart by the tolerance alone, an
        // edge of 1.96e-5 left on a triangle, NotValid (joined by the tolerance and both
        // gaps, `pave.joinedVertex`)
        "solids 0 0 2 3 4 2 3 0 1 1 1 6 7 11 2 2 1 3 0 3 0 1 2 2 0 4 3 0 3 0 3 1 10 11 11 9 1",
        // The locus session on 6b2acd45 (hu, run 69219): plate ∩ hull ∪ box, the plate turned
        // the angular tolerance; at an edge of the union held across by four faces, the
        // plate's face found two partners in arrival order, NotValid (paired the most
        // parallel first, `pipeline`'s `Couple`)
        "solids 3 0 5 3 0 3 4 2 4 3 3 4 0 2 5 13 3 -2 16 2 1 1 6 2 0 4 2 4 0 2 4 0 4 2 2 4 0 3 4 2 1 3 1 5 9 3 9 2 1 0 2 3 1 2 2 4 3 1 9 6 10 11 0",
        // The locus_solids session on 6b2acd45 (hv, run 232164): a thin plate less a hull,
        // sliced 8.9e-6 over a side's corners whose bottom edge dips between them: the
        // marks' middle on the boundary, the piece dropped, the outline open by 4 (in the
        // face by either middle, `section.piece`)
        "solids 3 0 3 1 0 4 2 0 4 0 0 3 3 8 8 7 3 3 0 1 0 -1 14 2 2 1 7 3 4 0 4 3 0 3 2 1 3 4 2 2 4 0 0 3 4 0 4 1 2 1 8 4 6 7 1",
        // The locus session on 6b2acd45 (hw, run 106847): hull ∪ hull ∪ box ∩ box moved whole a vertex
        // fewer: crossings as near to rounding taken by their gaps exactly (the steeper
        // first, `pave.Crossing.steeperAsNear`)
        "solids 1 7 3 0 0 1 2 3 2 0 0 4 0 1 4 3 2 1 0 3 0 1 3 0 1 8 0 1 2 0 14 -1 -1 2 3 2 1 8 1 3 1 3 2 4 3 4 1 4 2 2 4 3 1 2 0 1 1 1 2 2 0 4 2 2 4 0 0 16 0 3 0 0 4 2 3 0 4 1 1 4 3 6 8 0 1 0 0 1 2 4 2 4 3 2 7 0 -2 2 2 3 2 0",
        // The locus_solids session on 2726b34e (hx, run 49451): box ∪ hull ∪ plate ∪ wall moved
        // whole a vertex fewer: a run's two records two lines in place and one far out (tied
        // to the largest coordinate's rounding, `canonical.tieToRounding`)
        "solids 0 3 4 1 3 1 4 0 2 2 3 7 -1 9 12 3 1 1 8 4 0 4 4 2 1 1 3 0 4 2 2 2 0 3 2 0 3 3 0 2 2 1 2 2 2 13 12 7 14 0 1 2 2 4 0 4 1 4 1 1 2 -2 5 2 0 1 3 1 5 4 2 4 4 1 4 2 1 4 2 6 6 0 16 0 3 0 2",
        // The locus session on 2726b34e (hy, run 82664): a sheet of three rings shrunk 1
        // with round joins: a join's arc tangent to a side at a vertex, cut 0.006 on 9.1e-6
        // off its circle, put under the side there and over it at its end, the lens walked
        // twisted; the shrunk sheet held area outside the sheet (put in its half by its
        // stored circle, `overlay.Leaving.upperHalf`)
        "chain 3 8 2 1 6 1 2 2 2 3 6 0 4 2 3 3 4 3 2 3 3 1 3 1 4 1 0 1 1 0 0 2 5 0 3 1 6 3 2 6 2 4 4 3 1 1 0 3 2 4 8 3 4 6 4 5 1 0 3 4 2 1 6 5 0 1 3 4 1 3 1 4 1 1 0 4 2 1 2 1 1 1 1 4 3 6 4 6 4 1 3 -2 0 2",
        // The locus_solids session on 4756264c (hz, run 181423): box ∪ hull ∪ wall − box a
        // vertex fewer mirrored: a piece three edges of the union held as near its faces
        // took the first edge's line, a mirror's numbering, and the next edge joined it
        // mirrored only (tied, the line through the piece's ends, `pipeline.Provenance.sharedLine`)
        "solids 0 1 4 3 4 0 4 3 3 10 1 6 8 3 1 1 8 0 3 1 4 1 3 1 4 3 3 3 2 1 4 4 3 0 4 1 0 4 2 3 1 0 1 5 3 10 -1 6 1 0 10 0 2 3 1 5 2 2 4 2 2 4 2 1 4 3 11 -1 2 6 0 3 0 0 3 2 4 2 4 0 2 1 0 2 1 1 12 1 0 16 1 2 6 0",
        // The locus session on 2726b34e (ia, run 125693): wall ∪ hull − box − hull, the
        // result moved 3e5 out lying on itself: a narrow face's corner 1.7e-13 past its reach
        // of the wall's side in place, its gap grown by the move's band (a solid whose gaps
        // a move grew takes the rules of a made solid, `transform.refuseMovedNear`)
        "solids 3 1 4 3 1 4 4 0 3 2 2 4 1 11 7 0 14 3 3 1 8 1 2 1 4 2 1 4 2 1 1 0 2 3 3 1 2 4 3 1 3 0 1 4 4 2 2 -1 5 6 8 0 1 0 3 4 0 4 3 4 2 1 -2 5 6 12 1 2 1 8 3 4 2 0 2 3 4 4 3 1 0 4 1 0 4 2 0 1 4 0 1 2 2 0 0 1 0 2 9 10 4 13 1 0 8 2",
    };
    for (finds) |line| {
        errdefer std.debug.print("the replay that failed: {s}\n", .{line});
        try replayLine(line);
    }
}

/// One generated chain of booleans of solids (architecture §9.2's M4 fuzz): a solid, then up
/// to `MAX_SOLID_OPS` steps, each a boolean with another solid or a cut by a plane. A
/// boolean step makes all three of the pair: each through the checker at level 2, the
/// overlap rules and its report (`pipeline_test.expectReportFits`), and the volume
/// identities, V(A ∪ B) + V(A ∩ B) = V(A) + V(B) and V(A − B) = V(A) − V(A ∩ B), exactly but
/// for a slab of faces closer than the intersection tolerance (one plane to the boolean); the
/// chain goes on with one of them. A cut's two sides make the whole. A refusal by design (a
/// pinch, an edge too short to split, an argument out of range) is clean; the general path
/// failing on valid planar operands (`NotValid`, `IntersectionFailed`) is a find.
fn runSolids(source: anytype, tally: ?*RefusalTally) !Outcome {
    var log: Log = .{};
    defer log.text.deinit(talloc.allocator());
    errdefer std.debug.print("the solid chain that failed:\n{s}", .{log.text.items});
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A refusal of a solid drawn below the minimum feature size, as an operand: expected
    var expected = false;
    defer if (tally) |t| if (expected) t.addExpected() else t.add(&diag);
    errdefer std.debug.print("the findings: {f}\n", .{diag});
    const drawn = (try generatedSolid(source, &log, null, &diag)) orelse return .refused;
    var current = drawn.body;
    defer current.deinit();
    const thin_current = drawn.thin;
    try expectSolid(&current, &diag);
    // The chain's first solid and its boolean steps, for the chain moved whole
    var first = try current.clone(talloc.allocator());
    defer first.deinit();
    var steps: std.ArrayList(SolidStep) = .empty;
    defer {
        for (steps.items) |*step| step.other.deinit();
        steps.deinit(talloc.allocator());
    }
    // Every result the chain made, moved at its end by the move it is moved whole by
    var made_results: std.ArrayList(Body) = .empty;
    defer {
        for (made_results.items) |*r| r.deinit();
        made_results.deinit(talloc.allocator());
    }

    const ops = source.valueRangeAtMost(u8, 1, MAX_SOLID_OPS);
    for (0..ops) |_| {
        if (current.counts().faces > SOLID_FACES_AT_MOST) break;
        if (source.valueRangeAtMost(u8, 0, 3) == 0) {
            // A cut by a plane, the normal on the grid's directions
            var normal: vec.Vec3 = undefined;
            for (&normal) |*c| c.* = @floatFromInt(source.valueRangeAtMost(i32, -1, 1));
            if (normal[0] == 0 and normal[1] == 0 and normal[2] == 0) normal = vec.Z3;
            const extreme = source.valueRangeAtMost(u8, 1, EXTREME_ONE_IN) == 1;
            const at = if (extreme) EXTREMES[source.index(EXTREMES.len)] else @as(f64, @floatFromInt(source.valueRangeAtMost(i32, -2, 2 * SOLID_GRID))) * 0.5;
            try log.add("  trim by {d} {d} {d} at {d}\n", .{ normal[0], normal[1], normal[2], at });
            var front_report = solid_boolean.pipeline.Report.init(talloc.allocator());
            defer front_report.deinit();
            var back_report = solid_boolean.pipeline.Report.init(talloc.allocator());
            defer back_report.deinit();
            var front = solid_boolean.trim.trimByPlane(talloc.allocator(), &current, normal, at, .{}, &diag, &front_report) catch |err| return thinRefused(err, &front_report, thin_current, &expected);
            defer front.deinit();
            var back = solid_boolean.trim.trimByPlane(talloc.allocator(), &current, vec.neg(normal), -at, .{}, &diag, &back_report) catch |err| return thinRefused(err, &back_report, thin_current, &expected);
            defer back.deinit();
            try expectSolid(&front, &diag);
            try expectSolid(&back, &diag);
            try keepMade(&made_results, &front);
            try keepMade(&made_results, &back);
            const whole = try mass.mass(&current, .{}, &diag);
            try testing.expectApproxEqAbs(whole.volume, try solidVolume(&front, &diag) + try solidVolume(&back, &diag), IDENTITY_CLOSE * @max(whole.volume, 1) + current.tol.xsect * whole.area + front_report.shift + back_report.shift);
            continue;
        }
        const other_drawn = (try generatedSolid(source, &log, current.tol, &diag)) orelse continue;
        var other = other_drawn.body;
        defer other.deinit();
        const thin = thin_current or other_drawn.thin;
        try expectSolid(&other, &diag);
        const op = pick(solid_boolean.pipeline.Op, source);
        try log.add("  {s}\n", .{@tagName(op)});
        var results: [3]Body = undefined;
        var shifts: [3]f64 = undefined;
        var gaps: [3]f64 = undefined;
        var made: usize = 0;
        defer for (results[0..made]) |*r| r.deinit();
        for ([_]solid_boolean.pipeline.Op{ .@"union", .intersection, .difference }) |each| {
            var report = solid_boolean.pipeline.Report.init(talloc.allocator());
            defer report.deinit();
            results[made] = solid_boolean.pipeline.boolean(talloc.allocator(), &current, &other, each, .{}, &diag, &report) catch |err| {
                const outcome = try thinRefused(err, &report, thin, &expected);
                // Refused mirrored too, and the union and the intersection up to it alike
                // the other way round, which `expectStep` takes only for a step made whole
                // (a refusal before any boolean ran, an argument, is no step's)
                if (report.failed_in != null) {
                    try oracle.expectMirroredRefused(&first, steps.items, &other, each, &diag);
                    try oracle.expectSwappedUntilRefused(&current, &other, results[0..made], each, &diag);
                }
                return outcome;
            };
            // A solid below the minimum feature size is no operand of a boolean with a
            // non-empty other
            if (thin and !current.isEmpty() and !other.isEmpty()) {
                made += 1;
                std.debug.print("a solid drawn below the minimum feature size was taken as an operand: {s}\n", .{@tagName(each)});
                return error.ThinOperandTaken;
            }
            shifts[made] = report.shift;
            gaps[made] = report.max_gap;
            made += 1;
            try expectSolid(&results[made - 1], &diag);
            try solid_boolean.tests.expectReportFits(&report, &current, &other, &results[made - 1], each);
            try keepMade(&made_results, &results[made - 1]);
            try solid_boolean.step_corpus.add(&results[made - 1], switch (each) {
                .@"union" => "the solids fuzzer's union",
                .intersection => "the solids fuzzer's intersection",
                .difference => "the solids fuzzer's difference",
            }, report.max_gap, report.shift);
        }
        try oracle.expectStep(&current, &other, &results, shifts, gaps, &diag);
        const keep: usize = switch (op) {
            .@"union" => 0,
            .intersection => 1,
            .difference => 2,
        };
        try steps.ensureUnusedCapacity(talloc.allocator(), 1);
        steps.appendAssumeCapacity(.{ .other = try other.clone(talloc.allocator()), .op = op });
        // The kept result is the chain's now, its slot handed over before anything can
        // fail (the others are freed): checked first, a failing section freed it twice,
        // once as a result and once as the chain's (find ea's run, a segfault)
        current.deinit();
        current = results[keep];
        results[keep] = results[made - 1];
        made -= 1;
        // Its section (the kept result only: the run's time)
        try expectSliced(&current, &diag);
    }
    // Every result the chain made moved alone by the move it was moved whole by: made
    // (`transform` checks what it makes, its geometry where the move left it) or refused
    // cleanly; the chain's own result through the overlap rules too, or refused by them by
    // design (`expectMovedSolid`; each result's would take a quarter of the replays' time)
    const move = try expectMovedWhole(source, &log, &first, steps.items, &current, &diag);
    for (made_results.items, 0..) |*r, i| {
        errdefer std.debug.print("the chain's result {d} of {d}, moved\n", .{ i + 1, made_results.items.len });
        var moved = (try resultMoved(r, &move, &diag)) orelse continue;
        moved.deinit();
    }
    if (try resultMoved(&current, &move, &diag)) |moved| {
        var held = moved;
        defer held.deinit();
        errdefer std.debug.print("the chain's result, moved\n", .{});
        try oracle.expectMovedSolid(&held, &diag);
    }
    try oracle.expectMirrored(&first, steps.items, &current, SOLID_REACH, &diag);
    return .checked;
}

const SolidStep = oracle.Step;

/// A copy of a result the chain made, kept for its end (`runSolids`).
fn keepMade(made_results: *std.ArrayList(Body), result: *const Body) !void {
    try made_results.ensureUnusedCapacity(talloc.allocator(), 1);
    made_results.appendAssumeCapacity(try result.clone(talloc.allocator()));
}

/// The chain again with its first solid and every other operand under one drawn rigid move
/// (§9.2's invariance of measures): the same counts and shells as the chain's result, its
/// area and volume to the slab the identities allow and the rounding where the move took
/// them. A step the moved chain refuses is clean: a distance near the tolerance moves by a
/// rounding, at most onto the refused side (D27); a failure is a find. The move drawn, for
/// the chain's results moved alone.
fn expectMovedWhole(source: anytype, log: *Log, first: *const Body, steps: []const SolidStep, result: *const Body, diag: *Diagnostics) !Affine {
    const axis = vec.normalized(TURN_AXES[source.index(TURN_AXES.len)]).?;
    const angle = TURNS[source.index(TURNS.len)];
    const shift = MOVE_SHIFTS[source.index(MOVE_SHIFTS.len)];
    try log.add("moved whole: turned {d} about ({d}, {d}, {d}), shifted ({d}, {d}, {d})\n", .{ angle, axis[0], axis[1], axis[2], shift[0], shift[1], shift[2] });
    const move = Affine.translate(shift).compose(&Affine.rotate(axis, angle));
    try oracle.expectMovedWhole(first, steps, result, &move, vec.length(shift) + SOLID_REACH, diag);
    return move;
}

/// A refusal by design is clean; the general path failing on valid planar operands is a
/// find, and out of memory is the harness's own.
/// A boolean step's refusal: `cleanSolid`'s, and when the step holds a solid drawn below
/// the minimum feature size (`thin`), refused as an operand, before any interference
/// (`expected` set, the run checked: the generator's knowledge is the oracle). A thin
/// solid refused in a later stage is a find: the precondition missed it. A refusal before
/// the boolean ran (a trim's argument, not finite: no stage in the report) is the plain
/// clean one.
fn thinRefused(err: anyerror, report: *const solid_boolean.pipeline.Report, thin: bool, expected: *bool) anyerror!Outcome {
    const outcome = try cleanSolid(err);
    if (!thin) return outcome;
    const stage = report.failed_in orelse return outcome;
    if (stage != .operands) {
        std.debug.print("a solid drawn below the minimum feature size was refused at {t}, not as an operand\n", .{stage});
        return error.ThinOperandTaken;
    }
    expected.* = true;
    return .checked;
}

fn cleanSolid(err: anyerror) anyerror!Outcome {
    try oracle.clean(err);
    return .refused;
}

/// A drawn solid before its placement: a box from `lo` to `hi`, the hull of points, or a
/// solid with a gap of its own.
const SolidShape = union(enum) {
    box: [2]vec.Vec3,
    hull: struct { points: [MAX_HULL_POINTS]vec.Vec3, n: usize },
    gap: GapShape,

    /// The shape built at the tolerance `t`.
    fn build(self: *const SolidShape, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
        switch (self.*) {
            .box => |b| return boxFrom(b[0], b[1], t, diag),
            .hull => |h| return solid_hull.hull(talloc.allocator(), t, h.points[0..h.n], diag),
            .gap => |g| return g.build(t, diag),
        }
    }
};

/// The box from `lo` to `hi` at the tolerance `t`.
fn boxFrom(lo: vec.Vec3, hi: vec.Vec3, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
    var unit = try primitives.box(talloc.allocator(), t, hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2], false, diag);
    defer unit.deinit();
    return transform.transform(talloc.allocator(), &unit, &Affine.translate(lo), .{}, diag);
}

/// A solid two of whose own features are `GAP_XSECTS[xsects]` of its intersection tolerance
/// apart, the gap's middle at `at` (a grid point, where the other solids' faces, edges and
/// corners land): a plate that thin, its middle plane `z = at[2]` (across `lo` to `hi` in x
/// and y); a box less a cavity leaving a wall that thin, its middle plane `x = at[0]` (`lo`
/// to `hi` in y and z); or a flat tetrahedron, two opposite edges that far apart, one along
/// x below `at` and one along y above it (research/consistent-tolerances.md's probes: a face
/// of the other solid at the gap's middle reached the guard `imprint_unmatched`).
const GapShape = struct {
    kind: enum { plate, wall, tetrahedron },
    at: vec.Vec3,
    lo: vec.Vec3,
    hi: vec.Vec3,
    xsects: usize,

    fn build(self: GapShape, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
        const half = GAP_XSECTS[self.xsects] * t.xsect / 2;
        const at = self.at;
        switch (self.kind) {
            .plate => return boxFrom(.{ self.lo[0], self.lo[1], at[2] - half }, .{ self.hi[0], self.hi[1], at[2] + half }, t, diag),
            .wall => {
                var outer = try boxFrom(.{ at[0] - WALL_DEPTH - WALL_INSET, self.lo[1], self.lo[2] }, .{ at[0] + half, self.hi[1], self.hi[2] }, t, diag);
                defer outer.deinit();
                var cavity = try boxFrom(.{ at[0] - WALL_DEPTH, self.lo[1] + WALL_INSET, self.lo[2] + WALL_INSET }, .{ at[0] - half, self.hi[1] - WALL_INSET, self.hi[2] - WALL_INSET }, t, diag);
                defer cavity.deinit();
                return solid_boolean.pipeline.boolean(talloc.allocator(), &outer, &cavity, .difference, .{}, diag, null);
            },
            .tetrahedron => return solid_hull.hull(talloc.allocator(), t, &.{
                .{ at[0] - 1, at[1], at[2] - half },
                .{ at[0] + 1, at[1], at[2] - half },
                .{ at[0], at[1] - 1, at[2] + half },
                .{ at[0], at[1] + 1, at[2] + half },
            }, diag),
        }
    }
};

/// A placement's move at the tolerance (`NEAR_MOVES`): `xsect` intersection tolerances,
/// and `bands` of D27's band at the coordinates' size beyond.
const NearMove = struct {
    xsect: f64,
    bands: f64 = 0,

    fn distance(self: NearMove, merged: tolerance.Tolerance, scale: f64) f64 {
        return self.xsect * merged.xsect + self.bands * canonical.Comparison.distance(0, merged.xsect, scale).band;
    }
};

/// A box, a plate, the hull of grid points or a solid with a gap of its own (`GapShape`),
/// placed: sometimes turned about an axis through the grid's middle, sometimes scaled per
/// axis (not a gap, which is in the solid's own tolerances), moved by half-steps or at the
/// tolerance of it
/// merged with `with` (the chain's solid's, when there is one; `NEAR_MOVES`); one time in
/// `EXTREME_ONE_IN` a placement takes a value a script would never write. Built at the
/// tolerance of its own size (`Tolerance.fromSize` of its largest extent, placed: a chain
/// mixes zones, which each boolean merges to the larger). Null for a clean refusal (a hull
/// of points in a plane, an extreme placement refused).
/// A drawn solid, and whether it was drawn below the boolean's minimum feature size (a gap
/// under `MIN_FEATURE_XSECTS`, placed rigidly, so it stays that thin).
const Generated = struct { body: Body, thin: bool };

fn generatedSolid(source: anytype, log: *Log, with: ?tolerance.Tolerance, diag: *Diagnostics) !?Generated {
    var thin = false;
    const body = (try generatedBody(source, log, with, diag, &thin)) orelse return null;
    return .{ .body = body, .thin = thin };
}

fn generatedBody(source: anytype, log: *Log, with: ?tolerance.Tolerance, diag: *Diagnostics, thin: *bool) !?Body {
    var drawn: SolidShape = undefined;
    const kind = source.valueRangeAtMost(u8, 0, 3);
    if (kind == 3) {
        var gap: GapShape = .{ .kind = pick(@FieldType(GapShape, "kind"), source), .at = undefined, .lo = undefined, .hi = undefined, .xsects = source.index(GAP_XSECTS.len) };
        for (0..3) |k| {
            gap.at[k] = @floatFromInt(source.valueRangeAtMost(i32, 0, SOLID_GRID));
            const a = source.valueRangeAtMost(i32, 0, SOLID_GRID - 1);
            gap.lo[k] = @floatFromInt(a);
            gap.hi[k] = @floatFromInt(source.valueRangeAtMost(i32, a + 1, SOLID_GRID));
        }
        try log.add("{t} with a gap of {d} intersection tolerances about ({d}, {d}, {d}), across ({d}, {d}, {d}) to ({d}, {d}, {d})", .{ gap.kind, GAP_XSECTS[gap.xsects], gap.at[0], gap.at[1], gap.at[2], gap.lo[0], gap.lo[1], gap.lo[2], gap.hi[0], gap.hi[1], gap.hi[2] });
        drawn = .{ .gap = gap };
        thin.* = GAP_XSECTS[gap.xsects] < MIN_FEATURE_XSECTS;
    } else if (kind != 1) {
        var lo: vec.Vec3 = undefined;
        var hi: vec.Vec3 = undefined;
        for (0..3) |k| {
            const a = source.valueRangeAtMost(i32, 0, SOLID_GRID - 1);
            lo[k] = @floatFromInt(a);
            hi[k] = @floatFromInt(source.valueRangeAtMost(i32, a + 1, SOLID_GRID));
        }
        if (kind == 2) {
            // A plate: stretched across about the grid's middle, its top and bottom on the grid
            const middle: f64 = @as(f64, @floatFromInt(SOLID_GRID)) / 2;
            for (0..2) |k| {
                lo[k] = middle + (lo[k] - middle) * PLATE_STRETCH;
                hi[k] = middle + (hi[k] - middle) * PLATE_STRETCH;
            }
        }
        try log.add("{s} ({d}, {d}, {d}) to ({d}, {d}, {d})", .{ if (kind == 2) "plate" else "box", lo[0], lo[1], lo[2], hi[0], hi[1], hi[2] });
        drawn = .{ .box = .{ lo, hi } };
    } else {
        drawn = .{ .hull = .{ .points = undefined, .n = source.valueRangeAtMost(u8, MIN_HULL_POINTS, MAX_HULL_POINTS) } };
        try log.add("hull of", .{});
        for (drawn.hull.points[0..drawn.hull.n]) |*p| {
            for (p) |*c| c.* = @floatFromInt(source.valueRangeAtMost(i32, 0, SOLID_GRID));
            try log.add(" ({d}, {d}, {d})", .{ p[0], p[1], p[2] });
        }
    }
    // Built before the placement is drawn: a refusal ends the draws here
    var shape = drawn.build(tol, diag) catch |err| {
        try log.add(": refused\n", .{});
        return refusedSolid(err);
    };
    defer shape.deinit();
    // The placement
    const middle: vec.Vec3 = @splat(@as(f64, @floatFromInt(SOLID_GRID)) / 2);
    var place = Affine.translate(vec.ZERO3);
    if (source.valueRangeAtMost(u8, 0, 3) == 0) {
        const axis = vec.normalized(TURN_AXES[source.index(TURN_AXES.len)]).?;
        const angle = TURNS[source.index(TURNS.len)];
        try log.add(", turned {d} about ({d}, {d}, {d})", .{ angle, axis[0], axis[1], axis[2] });
        place = Affine.rotateAbout(middle, axis, angle).compose(&place);
    }
    // A gap is in the solid's own tolerances: a scale would take it below them
    if (drawn != .gap and source.valueRangeAtMost(u8, 0, 3) == 0) {
        var by: vec.Vec3 = undefined;
        for (&by) |*c| c.* = SCALES[source.index(SCALES.len)];
        try log.add(", scaled ({d}, {d}, {d})", .{ by[0], by[1], by[2] });
        place = Affine.scaleBy(by).compose(&place);
    }
    // A move past the half-steps is one at the tolerance (drawn in the same range, so a
    // replay line recorded before them draws as it did)
    var move: vec.Vec3 = undefined;
    var near: [3]?usize = @splat(null);
    for (&move, &near) |*c, *n| {
        const step = source.valueRangeAtMost(i32, -HALF_STEPS, HALF_STEPS + 2 * NEAR_MOVES.len);
        if (step <= HALF_STEPS) {
            c.* = @as(f64, @floatFromInt(step)) * 0.5;
        } else {
            c.* = 0;
            n.* = @intCast(step - HALF_STEPS - 1);
        }
    }
    if (source.valueRangeAtMost(u8, 1, EXTREME_ONE_IN) == 1) move[source.index(3)] = EXTREMES[source.index(EXTREMES.len)];
    try log.add(", moved ({d}, {d}, {d})", .{ move[0], move[1], move[2] });
    place = Affine.translate(move).compose(&place);
    // An extreme placement (a move of nan or infinity) refused here leaves the chain without
    // the solid: the log says so, as for a shape refused (find gp's chain read as four steps)
    var placed = transform.transform(talloc.allocator(), &shape, &place, .{}, diag) catch |err| {
        try log.add(": refused\n", .{});
        return refusedSolid(err);
    };
    // Its own tolerance by its size (a move changes no extent), and the moves at the
    // tolerance merged with the chain's
    const box = bbox.bodyBounds(&placed) catch |err| {
        placed.deinit();
        return err;
    };
    const by_size = tolerance.Tolerance.fromSize(largestSide(box));
    // A gap in the tolerance the boolean takes, its own merged with the chain's: in its own
    // alone, a plate's coarser zone took the gap below the boolean's, and the solid was
    // refused (`mixed_tolerance`) where it was to be probed
    const own = if (drawn == .gap) (if (with) |w| by_size.merge(w) else by_size) else by_size;
    var nudge = vec.ZERO3;
    if (near[0] != null or near[1] != null or near[2] != null) {
        const merged = if (with) |w| own.merge(w) else own;
        const scale = canonical.magnitude(&.{ box.min, box.max });
        for (near, &nudge) |n, *c| if (n) |k| {
            const d = NEAR_MOVES[k / 2].distance(merged, scale);
            c.* = if (k % 2 == 0) d else -d;
        };
        try log.add(", nudged ({e}, {e}, {e})", .{ nudge[0], nudge[1], nudge[2] });
    }
    try log.add(", zone {e}\n", .{own.zone});
    const nudged = nudge[0] != 0 or nudge[1] != 0 or nudge[2] != 0;
    if (own.zone == tol.zone and !nudged) return placed;
    placed.deinit();
    place = Affine.translate(nudge).compose(&place);
    if (own.zone == tol.zone) return transform.transform(talloc.allocator(), &shape, &place, .{}, diag) catch |err| refusedSolid(err);
    var resized = drawn.build(own, diag) catch |err| return refusedSolid(err);
    defer resized.deinit();
    return transform.transform(talloc.allocator(), &resized, &place, .{}, diag) catch |err| refusedSolid(err);
}

/// The largest side of a box.
fn largestSide(box: geometry.Box3) f64 {
    const size = vec.sub(box.max, box.min);
    return @max(size[0], size[1], size[2]);
}

fn refusedSolid(err: anyerror) anyerror!?Body {
    if (err == error.OutOfMemory) return err;
    return null;
}

const expectSolid = oracle.expectSolid;
const solidVolume = oracle.solidVolume;

/// A move refused (a solid past the tolerance's reach once moved) ends the check cleanly.
fn refusedMove(err: anyerror) anyerror!void {
    if (err == error.OutOfMemory) return err;
}
