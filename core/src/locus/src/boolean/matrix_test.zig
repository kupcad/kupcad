//! The edge-case matrix (Leo, 2026-11-16): the configurations the solids fuzzer's finds
//! came from, drawn on purpose and in full. Nearly every find was two features of two
//! operands placed at a boundary of the tolerance (the reach, the minimum feature size,
//! the rounding band about either) in an orientation where one decision was made in two
//! places; the fuzzer reaches such a placement by chance, a family here walks its ladder.
//! Each family places two solids by one feature pair and steps their distance in
//! intersection tolerances (`DISTANCES`), the angle between the features (`ANGLES`) and
//! the second operand's zone (`ZONES`: equal, and ten times coarser). Every case runs the
//! fuzzer's own oracles (`oracle_test.zig`): the three operations made and sound or
//! refused by design, the identities, membership, the operands the other way round, and
//! the step under two rigid moves. A solid drawn below the minimum feature size must be
//! refused as an operand. Failures are counted and listed, family by family, so one run
//! shows them all.
//!
//! Every case made goes a step further (Leo, 2026-11-21: a fix that turns a refusal into a
//! made result hands the next step a body nothing checked it on, as bp's made the step bt
//! failed and bm's the sweep bu failed): its union and its difference each meet a box
//! touching them, a box across a corner of them and the hull of their own vertices, under
//! the same oracles (`NEXT_STEPS`), counted beside the family's own cases.
//!
//! Every case (not its next steps) runs mirrored too and, where its oracles did not take
//! them so, with the operands the other way round (audit A, 2026-11-27: the matrix run so
//! once found 20 cases made one way and refused the other, all one decision, which no
//! family showed while a refused case was never swapped and no case mirrored): each
//! operation the case ran made or refused alike (`expectMirroredAndSwapped`). And every case
//! runs scaled by 2^20 and by 2^-20 with its tolerance (`test_moves.SCALES`, the research of
//! 2026-12-13): a power of two rounds nothing, so each operation ends as it did, a refusal
//! with its code, and a result scaled back is the case's bit for bit (`oracle.expectScaled`).
//! And with both operands renumbered (`test_renumber.zig`: the same solids, their entities
//! stored in a shuffled order), ending as it did, a result the case's up to renumbering
//! (`oracle.expectRenumbered`).
//!
//! The fast tier (a ladder's values on either side of each boundary, and the next step of
//! every `NEXT_EVERY_FAST`-th case made) runs with the suite; `-Dedge-matrix=true` runs
//! every value and every case's next step, as the nightly does.
//!
//! The full tier is gated both ways (the vcad research, 2026-12-09): every case's outcome
//! and its next steps' are compared with the outcome file (`OUTCOMES_FILE`), and any
//! difference fails the family, a refusal turned made included, listing the cases changed.
//! `-Dedge-matrix-bless=true` rewrites the file instead, committed on its own with the
//! cases changed and why (docs/architecture.md §9.2).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const Affine = @import("../math/mat.zig").Affine;
const hull_mod = @import("../construct/hull.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const check = @import("../topology/check.zig");
const types = @import("../topology/types.zig");
const pipeline = @import("pipeline.zig");
const helpers = @import("pipeline_test.zig");
const touchingPair = helpers.touchingPair;
const oracle = @import("oracle_test.zig");
const drawn = @import("degeneracy_test.zig");
const test_moves = @import("../test_moves.zig");
const transform = @import("../construct/transform.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;

/// Every value of every ladder, not the fast tier's (`-Dedge-matrix=true`).
pub const FULL: bool = @import("test_paths").edge_matrix_full;
/// Rewrite the outcome file from this run instead of comparing the run with it
/// (`-Dedge-matrix-bless=true`, which runs the full tier).
pub const BLESS: bool = @import("test_paths").edge_matrix_bless;
/// The full tier's outcome of every case, the baseline its run must equal (`Tally.finish`),
/// in src/fixtures: a section per family, `# ` and its name, sections sorted by name; in
/// it a line per case in the order the family draws them: its key (`keyOf`), a tab, how
/// it ended (`Outcome.write`) and, for a case made, a tab and how each of `NEXT_STEPS`
/// ended, apart by spaces. Keyed, not named: the names (some 120 bytes each) made the
/// file 5.4 MB, the keys make it a fifth of that; a failing run prints the names.
const OUTCOMES_FILE = "edge_matrix.txt";
/// The file as it was built, read only to compare with (the bless reads it from disk,
/// as each family rewrites its own section).
pub const OUTCOMES: []const u8 = if (FULL and !BLESS) @embedFile("../fixtures/" ++ OUTCOMES_FILE) else "";
/// The outcome file's first lines, which name its format and how it changes.
const OUTCOMES_HEADER =
    \\; The edge matrix's full tier, case by case (src/boolean/matrix_test.zig, docs/architecture.md §9.2).
    \\; A section per family ("# " and its name); a line per case, in the order drawn: the key of its name
    \\; (48 bits of its Wyhash), tab, how it ended (m made; u, i or d and a code: the union, intersection or
    \\; difference refused so; n not built, n:N for N cases; x failed) and, for a case made, tab and its
    \\; three next steps' (- for an empty result, which takes none).
    \\; Rewritten by -Dedge-matrix-bless=true only, in a commit of its own listing the changed cases and why.
    \\
;
/// The most the outcome file may hold when the bless reads it.
const MAX_OUTCOMES_BYTES = 64 << 20;
/// The bits of a case's key (`keyOf`): no two names of a family share one by chance.
const KEY_BITS = 48;
/// The changed cases a failing comparison lists per family (the bless lists all).
const OUTCOME_CHANGES_SHOWN = 40;
/// The first operand's zone; the second's is it or ten times it (`ZONES`).
pub const ZONE = 1e-5;
/// Distances in intersection tolerances (of the two operands' merged tolerance): the reach
/// (1) and the minimum feature size (2) straddled, 1 itself (to rounding: refused or
/// decided, never failed), and the values past them the finds sat at.
pub const DISTANCES = [_]f64{ 0, 0.5, 0.9, 1, 1.1, 1.25, 1.5, 1.9, 2.1, 2.5, 3 };
const FAST_DISTANCES = [_]f64{ 0.9, 1.1, 2.1 };
/// Angles between the features, in radians: none, a hair, the finds' 4e-5, the angular
/// tolerance (1 − cos 0.01414 = 1e-4) straddled, the shallow 0.007 and a plain 0.3.
pub const ANGLES = [_]f64{ 0, 1e-6, 4e-5, 1e-3, 0.007, 0.0141, 0.0143, 0.3 };
const FAST_ANGLES = [_]f64{ 0, 4e-5 };
/// The second operand's zone over the first's.
pub const ZONES = [_]f64{ 1, 10 };
const FAST_ZONES = [_]f64{10};
/// Thicknesses of a thin feature in intersection tolerances: below the minimum feature
/// size (refused as an operand) and past it.
pub const THICKNESSES = [_]f64{ 1.5, 1.9, 2.1, 2.5, 3 };
const FAST_THICKNESSES = [_]f64{ 1.9, 2.1 };
/// The two rigid moves each case is run under again: a plain one, and one far out and
/// turned about a skew axis.
const MOVES = [_]struct { axis: Vec3, angle: f64, shift: Vec3 }{
    .{ .axis = vec.Z3, .angle = std.math.pi / 2.0, .shift = .{ 0.5, -1, 2 } },
    .{ .axis = .{ 1, 2, 3 }, .angle = 0.3, .shift = .{ 1e3, -2e3, 500 } },
};
/// The fast tier's move: the far, turned one.
const FAST_MOVES = MOVES[1..];
/// How far from the origin a case's solids reach, at most, before a move.
pub const REACH = 10;
/// The walls a difference of two plates leaves, in intersection tolerances: under the
/// reach, at it, the finds' 1.25 and 2 (ar: 2.5e-4 and 4e-4 at 2e-4), and values off the
/// ladder's multiples, which meet no limit exactly (sums and halves of these do: refused at
/// the tolerance to rounding, by design)
const WALLS = [_]f64{ 0.5, 1, 1.25, 1.6, 2, 2.3, 3 };
const FAST_WALLS = [_]f64{1.25};
/// How far the second plate's top stands over the first's, in intersection tolerances:
/// within reach (one lid, merged) and past it.
const LIDS = [_]f64{ -1.1, -0.5, 0, 0.5, 0.9, 1.1 };
const FAST_LIDS = [_]f64{0.5};
/// The plates' size (ar's: 100 by 150), and how far they reach from the origin.
const PLATE: Vec3 = .{ 100, 150, 2 };
pub const PLATE_REACH = 200;
/// How far a face's corner lies off its own plane, in its zone (a merged vertex's gap).
const CORNER_GAPS = [_]f64{ 0, 0.5, 0.9 };
const FAST_CORNER_GAPS = [_]f64{0.9};
/// Slopes of a face crossing another within the angular tolerance (0.0141 at it).
const SLOPES = [_]f64{ 1e-3, 0.007, 0.0141 };
const FAST_SLOPES = [_]f64{0.007};

/// Heights in tolerances of a face over another in one plane with it, and in-plane
/// offsets in tolerances of an edge from a corner (find ba): together past the tolerance
/// in 3D and within it in the plane, or within both, or past both.
const HEIGHTS = [_]f64{ -0.97, -0.5, 0.5, 0.9, 0.97, 1.03 };
const FAST_HEIGHTS = [_]f64{0.97};
/// The height in tolerances over the notch's outer corner, the plate turned about y.
const OUTER = [_]f64{ 0.5, 0.9, 0.97, 1.03 };
const FAST_OUTER = [_]f64{0.9};
const OFFSETS = [_]f64{ -0.5, 0.15, 0.3, 0.5, 0.97 };
const FAST_OFFSETS = [_]f64{ 0.15, 0.3 };
/// The family of find ba's cases (inner and outer heights, edge offset, in tolerances)
/// whose plate edge runs from the notch's outer corner along its wall's top edge and out
/// past the inner corner within the tolerance of it in the plane. Under the inner corner's
/// tolerance (0.9 and 0.97 over it) the union keeps the plate's bottom within the tolerance
/// of the slab's top over an area away from their boundaries, refused `below_feature_size`
/// by the overlap rules on the result since every pair of marks of parallel faces is asked
/// (M5's item from find kp); those cases are the family "faces in one plane, a corner
/// across"'s alone. Past it (1.03) the plate rests on the slab's edge at x = 6 and is made,
/// within the tolerance of the top for a strip from there, as any solid resting on an edge is
/// (`RESTING`).
const BA_ALONG = [_][3]f64{ .{ 1.03, 0.5, -0.5 }, .{ 1.03, 0.5, 0.15 }, .{ 1.03, 0.5, 0.3 }, .{ 1.03, 0.5, 0.5 }, .{ 1.03, 0.9, 0.15 }, .{ 1.03, 0.9, 0.3 }, .{ 1.03, 0.97, 0.15 } };
/// A plate resting on a slab's edge, its bottom within the tolerance of the slab's top over a strip
/// from there: its height in tolerances over the notch's inner corner, and over the edge it rests
/// on (find ld). Under twice the tolerance over the corner the result is no operand, as it is not
/// with a level plate so high.
const RESTING = [_]f64{ 1.03, 1.5, 1.9, 2.2, 3, 30, 300 };
const RESTING_ON = [_]f64{ 0, 0.5, 0.9 };
/// Turns of a face about the line two solids touch along (find bb): along one solid's
/// face, into each solid's wedge, across the gaps between them.
pub const TURNS = [_]f64{ 0, 0.3, std.math.pi / 4.0, std.math.pi / 2.0 - 0.3, std.math.pi / 2.0, 2.0, 3 * std.math.pi / 4.0 };
const FAST_TURNS = [_]f64{ 0.3, std.math.pi / 4.0 };
/// Widths in tolerances of a narrow face, and its tilt past the angular tolerance
/// (step 2's probe, 2026-11-18): coplanar with another by distance, not by angle.
const NARROW = [_]f64{ 3, 6, 15 };
const FAST_NARROW = [_]f64{6};
const TILTS = [_]f64{ 0.003, 0.02, 0.1 };
const FAST_TILTS = [_]f64{0.02};
/// Gaps in tolerances between two boxes side by side, their tops merged or not.
const SIDE_GAPS = [_]f64{ -0.5, 0, 0.5, 1.1 };
const FAST_SIDE_GAPS = [_]f64{0.5};
const TOP_STEPS = [_]f64{ -0.9, 0, 0.5, 0.9, 1.1 };
const FAST_TOP_STEPS = [_]f64{0.9};
/// Mirrored or not; the fast tier's as drawn.
pub const BOTH = [_]bool{ false, true };
const FAST_BOTH = [_]bool{false};
/// Turns of a hull's top from a plate's top about a line in both (find bl), either way: a
/// hair, plain shallow ones, the angular tolerance straddled with the solids fuzzer's own
/// turn at it (1 − cos of it the tolerance less 1.4e-14), and past it.
const SHALLOW_TURNS = [_]f64{ 1e-6, 1e-3, 0.005, 0.0141, drawn.TURN_AT_ANGLE, 0.0143, 0.02 };
const FAST_SHALLOW_TURNS = [_]f64{drawn.TURN_AT_ANGLE};
/// The fast tier's heights in tolerances of that top's corners over the plate's top: the
/// find's (under it, within reach) and past the reach.
const FAST_SHALLOW_OVER = [_]f64{ -0.9, -1.1 };
/// How far in tolerances those corners lie inside the plate's side: as the fuzzer drew
/// them (null: 0.028 inside at the tolerance turn), on the side's edge, and within reach
/// of it and past it either way.
const SHALLOW_INSIDE = [_]?f64{ null, -1.1, -0.5, 0, 0.5, 1.1 };
const FAST_SHALLOW_INSIDE = [_]?f64{null};
/// The zone of the slab whose edge lies off its top's plane (finds bn and the hinge
/// window, the targeted review's lead 1: `degeneracy_test.lippedSlabTurned`), the solids
/// fuzzer's plates', and of what meets it.
const LIP_ZONE = 1e-4;
/// How far that edge lies over its top's plane, in intersection tolerances (under it when
/// negative), and the turns of the plate that cut the slab (bn's, either way, and none:
/// the top 2.7e-7 rad off level).
pub const LIPS = [_]f64{ 0.9, 0.5, -0.5, -0.9 };
const FAST_LIPS = [_]f64{0.9};
pub const LIP_TURNS = [_]f64{ 0, 1e-6, -1e-6 };
const FAST_LIP_TURNS = [_]f64{0};
/// Heights in tolerances of a face over that slab's top's plane (or its bottom's): under
/// it, in it, within the tolerance of it, between the tolerance and a merged vertex's
/// reach (the hinge window: 1.05), and past both; and heights over the edge itself, which
/// with the edge's own reach the same marks one plane further (0.15 over an edge 0.9 over
/// the plane is the window again).
const LIP_LIFTS = [_]f64{ -1.1, -0.5, 0, 0.5, 0.9, 1.05, 1.1, 1.5 };
const FAST_LIP_LIFTS = [_]f64{ 0.9, 1.1 };
pub const LIP_OVER_EDGE = [_]f64{ -0.5, 0, 0.15, 0.6, 0.85, 1.1, 1.25 };
const FAST_LIP_OVER_EDGE = [_]f64{0.15};
/// Offsets in tolerances across that edge, in the top's plane, of a box's side along it or
/// an upright edge through it, and of a box's corner from its end.
pub const LIP_ACROSS = [_]f64{ -1.5, -1.1, -0.5, 0, 0.5, 1.1, 1.5 };
const FAST_LIP_ACROSS = [_]f64{0.5};
const LIP_FROM_END = [_]f64{ -0.5, 0, 0.5 };
const FAST_LIP_FROM_END = [_]f64{0};
/// Turns of a prism's face about its ridge from the face of the other solid the ridge
/// lies in (the targeted review's lead 2, `classify.wedgeSide` and `pipeline.pairByWedges`),
/// either way: a hair, plain shallow ones, the angular tolerance straddled with the
/// fuzzer's turn at it, and past it; the turns two prisms take together; and a strip's,
/// 1e-3 wide, its far edge within the tolerance of the face (0.018 at a tolerance of
/// 2e-5) or past it.
pub const RIDGE_TURNS = [_]f64{ 1e-5, 1e-3, 0.005, 0.0141, drawn.TURN_AT_ANGLE, 0.0143, 0.02 };
const FAST_RIDGE_TURNS = [_]f64{drawn.TURN_AT_ANGLE};
const RIDGE_PAIR_TURNS = [_]f64{ 0, 0.005, -0.005, drawn.TURN_AT_ANGLE, -drawn.TURN_AT_ANGLE, 0.02, -0.02 };
const FAST_RIDGE_PAIR_TURNS = [_]f64{ drawn.TURN_AT_ANGLE, -drawn.TURN_AT_ANGLE };
const STRIP_TURNS = [_]f64{ 0.015, 0.018, 0.021, 0.03 };
const FAST_STRIP_TURNS = [_]f64{0.018};
/// How far the ridge is lifted off that face, in tolerances: on it, within reach either
/// way, and past it.
pub const RIDGE_LIFTS = [_]f64{ -1.1, -0.9, -0.5, 0, 0.5, 0.9, 1.1 };
const FAST_RIDGE_LIFTS = [_]f64{0.5};
/// The wall of find bp, the solids fuzzer's (`fuzz_test.GapShape`): a box from y and z 1
/// to 4 less a cavity `WALL_INSET` in from its faces and `WALL_DEPTH` deep, which leaves a
/// wall about the plane x = `WALL_AT`; its thicknesses in tolerances (past the minimum
/// feature size, bp's 3 among them), and its zone and the plate's.
pub const WALL_AT = 2;
pub const WALL_DEPTH = 1.5;
pub const WALL_INSET = 0.25;
pub const WALL_ZONE = 1e-4;
pub const WALL_GAPS = [_]f64{ 2.1, 2.5, 3, 4 };
const FAST_WALL_GAPS = [_]f64{3};
/// Where the side of the plate joined to that wall lies from the wall's middle plane, in
/// tolerances (bp's 1: inside a wall 3 thick, half a tolerance from its outer face); and
/// how far the hull that meets the two is nudged along x and z, within the tolerance and
/// clear of it (bp's 0.25 and -1).
pub const WALL_PLATE_SIDES = [_]f64{ -2.5, -1.6, -1.1, -0.5, 0, 0.5, 1, 1.1, 1.6, 2.5 };
const FAST_WALL_PLATE_SIDES = [_]f64{1.1};
pub const WALL_HULL_ALONG = [_]f64{ 0, 0.25, 1.1, 5 };
const FAST_WALL_HULL_ALONG = [_]f64{1.1};
pub const WALL_HULL_UP = [_]f64{ -1.1, -1, -0.5, 0, 0.5, 1.1, 5 };
const FAST_WALL_HULL_UP = [_]f64{-1.1};
/// bp's hull, as the fuzzer drew it.
const WALL_HULL = [_]Vec3{ .{ 3, 4, 2 }, .{ 2, 2, 4 }, .{ 0, 4, 4 }, .{ 3, 4, 3 }, .{ 0, 3, 0 }, .{ 1, 4, 3 }, .{ 3, 1, 2 } };

/// What a made case's next step does: its result (`from`) under the three operations with
/// another solid (`with`): a box touching it from beyond its bounds, a box across a corner of
/// it, or the hull of its own vertices and one point past them, which holds it, its faces on
/// the hull's own wherever the result is convex there.
const NextWith = enum { touching_box, corner_box, own_hull };
const NEXT_STEPS = [_]struct { from: pipeline.Op, with: NextWith }{
    .{ .from = .@"union", .with = .touching_box },
    .{ .from = .@"union", .with = .own_hull },
    .{ .from = .difference, .with = .corner_box },
};
/// The fast tier takes the next step of every this many cases made, each family counted
/// from its first (all of them in the full tier).
const NEXT_EVERY_FAST = 8;
/// How far past the result's bounds the boxes and the hull's extra point reach, at least.
const NEXT_PAST = 0.5;

/// The zones of find by's box and hull (`drawn.tieSolids`): the find's, the other way round,
/// and alike, either coarse or fine.
const TIE_ZONE_PAIRS = [_][2]f64{ .{ 1e-4, 1e-5 }, .{ 1e-5, 1e-4 }, .{ 1e-5, 1e-5 }, .{ 1e-4, 1e-4 } };
const FAST_TIE_ZONE_PAIRS = TIE_ZONE_PAIRS[0..2];
/// How far the box's top lies under 4 in find by, which the hull's top is dropped from: the
/// tops' gap is the hull's drop less it.
const TIE_BOX_TOP_UNDER = 5e-5;
/// The quarter turns about z by's two solids are drawn in.
const TIE_QUARTERS = [_]usize{ 0, 1, 2, 3 };
const FAST_TIE_QUARTERS = [_]usize{0};

/// The hull's lifts in find bx's family (`drawn.SLOPE_LIFTS`, the plate's edge 1.84e-4 to
/// 2.62e-4 under the hull's sloped face at an intersection tolerance of 2e-4), the fast
/// tier the find's and one past the tolerance.
const FAST_SLOPE_LIFTS = [_]f64{ 5e-5, 1e-4 };

/// The chain of finds gm and gl, whose first step leaves an edge on a line off its own end
/// (`offEndFirst`): a block `OFF_END_PLAN` in plan and `OFF_END_HIGH` tall, its top
/// `OFF_END_LOW` on the near side of an upright step from the front (`OffEndStep`), less a
/// slab over the far side from h under that low top up. The slab's bottom and the low top
/// are one plane by their reach, and the front's top edge one run: the low top's edge and
/// the section of the slab's bottom with the front, which ends on the step at the low
/// top's corner (a vertex the block had), joined on the low top's line (the nearest the
/// faces, D28), h off the run's far end.
pub const OFF_END_PLAN = [2]f64{ 4, 8 };
pub const OFF_END_LOW = 1;
const OFF_END_HIGH = 2;
/// The short piece of a run (gl's model edge: 2e-3).
const OFF_END_SHORT = 2e-3;
/// The first step: where the step leaves the front and the point of the plan's boundary
/// it runs to (the low part the larger, its plane the top's, or the smaller, the slab's
/// bottom the top's and the line off it too, as gm's), and whether the low top is the
/// block's own (its edge a model's line, known everywhere) or the bottom of a cut from a
/// box (its edge a section's, known between its ends: along the low part alone).
const OffEndStep = struct { name: []const u8, at: f64, to: [2]f64, cut: bool, off_plane: bool = false };
pub const OFF_END_STEPS = [_]OffEndStep{
    .{ .name = "a model's line, its piece 3.5 long", .at = 3.5, .to = .{ 3.5, OFF_END_PLAN[1] }, .cut = false },
    .{ .name = "a model's line, its piece 2e-3 long", .at = OFF_END_SHORT, .to = .{ OFF_END_PLAN[0], 4 }, .cut = false },
    .{ .name = "a model's line off the top's plane", .at = 0.5, .to = .{ 0.5, OFF_END_PLAN[1] }, .cut = false, .off_plane = true },
    .{ .name = "a section's line known along 3.5", .at = 3.5, .to = .{ 3.5, OFF_END_PLAN[1] }, .cut = true },
    .{ .name = "a section's line known along 2e-3", .at = OFF_END_SHORT, .to = .{ OFF_END_PLAN[0], 4 }, .cut = true },
};
/// The slab's bottom under the low top (over it when negative), in intersection tolerances
/// and `OFF_END_BAND`s: none, below the rounding band, the zone's half, near the tolerance,
/// and the tolerance less and more than the band, either way.
pub const OFF_END_HEIGHTS = [_][2]f64{ .{ 0, 0 }, .{ 0, 0.01 }, .{ 0.25, 0 }, .{ 0.9, 0 }, .{ 1, -1 }, .{ 1, 1 }, .{ -0.25, 0 }, .{ -0.9, 0 }, .{ -1, 1 }, .{ -1, -1 } };
const FAST_OFF_END_HEIGHTS = [_][2]f64{.{ 0.9, 0 }};
/// Ten times the rounding band (D27) at the block's size.
pub const OFF_END_BAND = 1e-12;
/// How far along the edge from its end off the line the second operand meets it, in
/// intersection tolerances and lengths: in the end's strip (gm's), and clear of it.
pub const OFF_END_ALONG = [_][2]f64{ .{ 1.5, 0 }, .{ 0, 0.5 } };
const FAST_OFF_END_ALONG = OFF_END_ALONG[0..1];
/// Where the meeting point lies across the edge, from the segment toward the line, in
/// intersection tolerances and the line's height over the segment there: past the
/// segment's reach, at it and within it on the far side from the line, on the segment, on
/// the line, within the line's reach, at it and past it beyond the line.
const OffEndAt = struct { name: []const u8, xsects: f64, height: f64, bands: f64 = 0 };
pub const OFF_END_ATS = [_]OffEndAt{
    .{ .name = "past the segment", .xsects = -1.5, .height = 0 },
    .{ .name = "at the segment's reach", .xsects = -1, .height = 0 },
    .{ .name = "within the segment's reach", .xsects = -0.5, .height = 0 },
    .{ .name = "on the segment", .xsects = 0, .height = 0 },
    .{ .name = "on the line", .xsects = 0, .height = 1 },
    .{ .name = "within the line's reach", .xsects = 0.5, .height = 1 },
    .{ .name = "at the line's reach", .xsects = 1, .height = 1 },
    .{ .name = "past the line", .xsects = 1.5, .height = 1 },
};
const FAST_OFF_END_ATS = [_]OffEndAt{ OFF_END_ATS[2], OFF_END_ATS[5] };
/// What meets the edge: a tetrahedron's corner, its body away from the edge along
/// `toward`, offset across the edge in the plane of its line and segment (a vertex's
/// distances to them the offsets); or a wedge's ridge across the edge outside its faces at
/// `across` to it, offset along the bisector of the faces (the ridge's distances to the
/// edge's line and the segment's line those offsets, their common perpendicular).
const OffEndMeet = struct { name: []const u8, toward: Vec3 = vec.ZERO3, across: ?f64 = null };
pub const OFF_END_MEETS = [_]OffEndMeet{
    .{ .name = "a corner from the bisector", .toward = .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 } },
    .{ .name = "a corner from above", .toward = .{ 0, 0, 1 } },
    .{ .name = "a ridge across", .across = std.math.pi / 2.0 },
    .{ .name = "a ridge 0.3 rad to it", .across = 0.3 },
};
const FAST_OFF_END_MEETS = [_]OffEndMeet{ OFF_END_MEETS[0], OFF_END_MEETS[2] };
/// The second operand's size: how far its body reaches from the meeting point, and how
/// wide it opens.
const OFF_END_DEPTH = 1;
const OFF_END_SPREAD = 0.5;
/// Which foot of the meeting point the distance along the edge measures (`offEndRun`):
/// its foot on the edge's line (the point moved across the edge square to the line), or
/// on the segment between the edge's ends (moved square to the segment).
const OffEndFeet = enum { line, segment };
/// Cases left out until their fix: none.
const OffEndCase = struct { step: []const u8, height: [2]f64, along: [2]f64, meet: []const u8, at: []const u8 };
const OFF_END_LEFT_OUT = [_]OffEndCase{};

/// A family about edge–edge's line reading (`pave.Filler.crossingOf`), run with the suite:
/// a wedge's ridge at a shallow angle to the off-end family's edge, half along it, past
/// the segment's reach or within it and within the line's, the line off the segment
/// either way by about the tolerance. A model's line, one off the top's plane and a
/// section's.
const LINE_READ_STEPS = [_]OffEndStep{ OFF_END_STEPS[0], OFF_END_STEPS[2], OFF_END_STEPS[3] };
const LINE_READ_HEIGHTS = [_][2]f64{ .{ -1, 1 }, .{ -0.9, 0 }, .{ 1, -1 } };
const LINE_READ_ALONG = [_][2]f64{.{ 0, 0.5 }};
const LINE_READ_MEETS = [_]OffEndMeet{ .{ .name = "a ridge 0.15 rad to it", .across = 0.15 }, OFF_END_MEETS[3] };
const LINE_READ_ATS = [_]OffEndAt{
    .{ .name = "a quarter of the line's reach past it", .xsects = 0.25, .height = 1 },
    OFF_END_ATS[5],
    .{ .name = "three quarters of the line's reach past it", .xsects = 0.75, .height = 1 },
};

/// A family about an end's strip read by the line (`pave.Filler.stripAt`), run with the
/// suite: a wedge's ridge at a shallow angle to the off-end family's edge, 1.5 and 2
/// tolerances from its far end, within the line's reach, three quarters of it and at it,
/// past the segment's; the far end over the line or under it by about the tolerance. A
/// model's line in the top's plane and one off it.
const STRIP_READ_STEPS = [_]OffEndStep{ OFF_END_STEPS[0], OFF_END_STEPS[2] };
const STRIP_READ_HEIGHTS = [_][2]f64{ .{ -1, 1 }, .{ -0.9, 0 }, .{ 1, -1 } };
const STRIP_READ_ALONG = [_][2]f64{ .{ 1.5, 0 }, .{ 2, 0 } };
const STRIP_READ_MEETS = LINE_READ_MEETS;
const STRIP_READ_ATS = [_]OffEndAt{ OFF_END_ATS[5], LINE_READ_ATS[2], OFF_END_ATS[6] };

/// The chains whose first step leaves a face on a plane off its own corners (D28), the
/// off-end family's mechanism a dimension up (`offPlaneFirst`): the face's edge at its
/// corner off the plane is `OFF_PLANE_EDGE` long and on its own line, as far off the
/// plane, and a later boolean may read "on the face" by the plane in one place and by the
/// outline (the corners, the loop's edges) in another. Three ways D28 leaves it:
/// - `beside`: a box (0, 0, 0)–(2, 4, 1) joined to a larger one beside it,
///   (2, 0, 0)–(6, 4, 1 − h): the tops one plane by their reach, the larger's taken (it
///   moves the kept fragments least), the smaller's corners at x = 0 h over it;
/// - `tilt`: a box (0, 0, 0)–(6, 4, 1) joined to a prism over x 5..8 whose top rises from
///   1 at x = 5 to 1 + h at x = 8 (h/3 rad, within the angular tolerance): the box's top
///   taken, the prism's far corners h over it;
/// - `middle`: a box (0, 0, 0)–(4, 4, 4) joined to (4 + h, 4, 0)–(8, 8, 4), touching along
///   a line: their sides facing apart one group the tie rule tells apart only by the
///   operands' order, on the plane between them (7ff53f11), the first box's side's free
///   corners h/2 inside it (outside it when h is negative, the boxes overlapping).
const OffPlaneWay = enum { beside, tilt, middle };
const OffPlaneStep = struct { name: []const u8, way: OffPlaneWay };
pub const OFF_PLANE_STEPS = [_]OffPlaneStep{
    .{ .name = "a box beside a larger one, its top h over the larger's", .way = .beside },
    .{ .name = "a prism's top tilted h over a box's at its far end", .way = .tilt },
    .{ .name = "two boxes touching along a line, their sides h apart", .way = .middle },
};
/// The length of the face's edge off the plane, and the face's length across it from the
/// edge (`beside`, `tilt`: the outline, from the edge to the far corners on the plane,
/// lies off it by a share of the corners' offset).
const OFF_PLANE_EDGE = 4;
const OFF_PLANE_BESIDE_LENGTH = 6;
const OFF_PLANE_TILT_LENGTH = 8;
/// The second operand's size: how far its body reaches from the face, and how wide a
/// corner's or a ridge's opens.
const OFF_PLANE_DEPTH = 1;
const OFF_PLANE_SPREAD = 0.5;
/// The first step's h in intersection tolerances and `OFF_PLANE_BAND`s: none, below the
/// rounding band, the zone's half, near the tolerance, and the tolerance less and more
/// than the band, either way (for `middle`, the sides' gap: the plane half of it off).
pub const OFF_PLANE_HEIGHTS = [_][2]f64{ .{ 0, 0 }, .{ 0, 0.01 }, .{ 0.25, 0 }, .{ 0.9, 0 }, .{ 1, -1 }, .{ 1, 1 }, .{ -0.25, 0 }, .{ -0.9, 0 }, .{ -1, 1 }, .{ -1, -1 } };
const FAST_OFF_PLANE_HEIGHTS = [_][2]f64{.{ 0.9, 0 }};
/// Ten times the rounding band (D27) at the solids' size.
const OFF_PLANE_BAND = 1e-12;
/// What meets the face, and where: a tetrahedron's corner from outside the face, a
/// wedge's ridge across the edge off the plane or along it, or a box's face parallel to
/// the face or turned `OFF_PLANE_TILT` about the edge's direction; at `along` the edge
/// from the corner off the plane, `inward` from the edge into the face (in tolerances and
/// lengths: on the edge, in its strip, clear of it), a face's `foot` about that point
/// (along the edge and inward).
const OffPlaneShape = enum { corner, ridge_across, ridge_along, face };
const OffPlaneMeet = struct { name: []const u8, shape: OffPlaneShape, along: f64, inward: [2]f64 = .{ 0, 0 }, foot: [2][2]f64 = .{ .{ -1, 1 }, .{ -1, 1 } }, tilt: f64 = 0 };
const OFF_PLANE_TILT = 4e-5;
const OFF_PLANE_MEETS = [_]OffPlaneMeet{
    .{ .name = "a corner at the face's corner", .shape = .corner, .along = 0 },
    .{ .name = "a corner at the edge's middle", .shape = .corner, .along = OFF_PLANE_EDGE / 2 },
    .{ .name = "a corner in the edge's strip", .shape = .corner, .along = OFF_PLANE_EDGE / 2, .inward = .{ 1.5, 0 } },
    .{ .name = "a corner inside the face", .shape = .corner, .along = OFF_PLANE_EDGE / 2, .inward = .{ 0, 0.5 } },
    .{ .name = "a ridge across the edge", .shape = .ridge_across, .along = OFF_PLANE_EDGE / 2 },
    .{ .name = "a ridge along the edge", .shape = .ridge_along, .along = OFF_PLANE_EDGE / 2 },
    .{ .name = "a ridge along the edge's strip", .shape = .ridge_along, .along = OFF_PLANE_EDGE / 2, .inward = .{ 1.5, 0 } },
    .{ .name = "a face over the face's corner", .shape = .face, .along = 0 },
    .{ .name = "a face across the edge", .shape = .face, .along = OFF_PLANE_EDGE / 2 },
    .{ .name = "a face inside the face from the edge's strip", .shape = .face, .along = OFF_PLANE_EDGE / 2, .inward = .{ 1.5, 0 }, .foot = .{ .{ -1, 1 }, .{ 0, 1 } } },
    .{ .name = "a face across the edge, turned", .shape = .face, .along = OFF_PLANE_EDGE / 2, .tilt = OFF_PLANE_TILT },
};
const FAST_OFF_PLANE_MEETS = [_]OffPlaneMeet{ OFF_PLANE_MEETS[1], OFF_PLANE_MEETS[8] };
/// Where the meeting point lies over the face, from the plane toward the outline there, in
/// intersection tolerances and the outline's height over the plane: past the plane's
/// reach, at it and within it on the far side from the outline, on the plane, on the
/// outline, within the outline's reach, at it and past it beyond the outline.
const OffPlaneAt = struct { name: []const u8, xsects: f64, height: f64 };
pub const OFF_PLANE_ATS = [_]OffPlaneAt{
    .{ .name = "past the plane", .xsects = -1.5, .height = 0 },
    .{ .name = "at the plane's reach", .xsects = -1, .height = 0 },
    .{ .name = "within the plane's reach", .xsects = -0.5, .height = 0 },
    .{ .name = "on the plane", .xsects = 0, .height = 0 },
    .{ .name = "on the outline", .xsects = 0, .height = 1 },
    .{ .name = "within the outline's reach", .xsects = 0.5, .height = 1 },
    .{ .name = "at the outline's reach", .xsects = 1, .height = 1 },
    .{ .name = "past the outline", .xsects = 1.5, .height = 1 },
};
const FAST_OFF_PLANE_ATS = [_]OffPlaneAt{ OFF_PLANE_ATS[2], OFF_PLANE_ATS[5] };
/// Cases left out until their fix: none.
const OffPlaneCase = struct { step: []const u8, height: [2]f64, meet: []const u8, at: []const u8 };
const OFF_PLANE_LEFT_OUT = [_]OffPlaneCase{};
/// The off-plane family's cases whose union find kz decided by frame (the test of find kz
/// below): the first step `beside` and `tilt` at `KZ_HEIGHTS` (0.9 tolerances under the
/// plane, and one less the band), met by a ridge along the edge's strip
/// (`OFF_PLANE_MEETS[6]`) past the outline (`OFF_PLANE_ATS[7]`). The union's vertex lies
/// 4.37e-5 (4.52e-5) from an edge's line, which ends its end's gap, 6.7e-6, from its
/// vertex, and 5.03e-5 (5.19e-5) from its segment.
const KZ_STEPS = OFF_PLANE_STEPS[0..2];
const KZ_HEIGHTS = [_][2]f64{ .{ -0.9, 0 }, .{ -1, 1 } };
const KZ_MEET = OFF_PLANE_MEETS[6];
const KZ_AT = OFF_PLANE_ATS[7];
/// The box the union meets in the test of find kz's next step: clear of it, so that only the
/// operands' own minimum feature size decides.
const KZ_FAR_BOX = [2]Vec3{ .{ 20, 20, 20 }, .{ 21, 21, 21 } };
/// Where the test of find kz places the case: in place, mirrored in each axis plane, turned
/// with and without a shift, and turned 3e5 out.
const KZ_PLACES = [_]Affine{
    Affine.identity,
    Affine.mirror(vec.X3),
    Affine.mirror(vec.Y3),
    Affine.mirror(vec.Z3),
    Affine.translate(.{ 1e3, -2e3, 500 }).compose(&Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.3)),
    Affine.rotate(vec.normalized(.{ 3, -1, 2 }).?, 1.1),
    Affine.translate(.{ 1e5, -2e5, 3e5 }).compose(&Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, std.math.pi / 4.0)),
};

/// The off-end family about the end of the edge's line (the line's foot of its far end,
/// which no vertex holds where the line lies off its ends): what meets the edge nearest
/// the line before that foot, at it and past it (`LINE_END_ALONG`, a negative distance
/// past it), by none, the band, the zone's half, and the tolerance less, at and more than
/// the band; on the line, within its reach, at it to the band either way and past it. A
/// ridge nearest the line past the foot meets the edge at the line's end where it passes
/// within reach (each reading clamped to its ends, `incidence.segmentsNearest`), as a point
/// is on the edge in its end's strip by the line (`pave.Filler.stripAt`). Steep, 0.3 rad and shallow ridges and the corners; a model's
/// line, one off the top's plane and a section's, the far end under or over the line.
const LINE_END_STEPS = [_]OffEndStep{ OFF_END_STEPS[0], OFF_END_STEPS[2], OFF_END_STEPS[3] };
const LINE_END_HEIGHTS = [_][2]f64{ .{ 0.9, 0 }, .{ 1, -1 }, .{ -0.9, 0 }, .{ -1, 1 } };
const FAST_LINE_END_HEIGHTS = [_][2]f64{.{ -0.9, 0 }};
const LINE_END_ALONG = [_][2]f64{
    .{ 1, OFF_END_BAND },   .{ 1, 0 },             .{ 1, -OFF_END_BAND }, .{ 0.25, 0 },          .{ 0, OFF_END_BAND },
    .{ 0, 0 },              .{ 0, -OFF_END_BAND }, .{ -0.25, 0 },         .{ -1, OFF_END_BAND }, .{ -1, 0 },
    .{ -1, -OFF_END_BAND },
};
const FAST_LINE_END_ALONG = [_][2]f64{ .{ 0, 0 }, .{ -0.25, 0 } };
const LINE_END_MEETS = [_]OffEndMeet{ OFF_END_MEETS[0], OFF_END_MEETS[1], OFF_END_MEETS[2], OFF_END_MEETS[3], .{ .name = "a ridge 0.05 rad to it", .across = 0.05 } };
const FAST_LINE_END_MEETS = [_]OffEndMeet{ OFF_END_MEETS[2], OFF_END_MEETS[3] };
const LINE_END_ATS = [_]OffEndAt{
    OFF_END_ATS[4],
    OFF_END_ATS[5],
    .{ .name = "the band within the line's reach", .xsects = 1, .height = 1, .bands = -1 },
    OFF_END_ATS[6],
    .{ .name = "the band past the line's reach", .xsects = 1, .height = 1, .bands = 1 },
    OFF_END_ATS[7],
};
const FAST_LINE_END_ATS = [_]OffEndAt{ OFF_END_ATS[5], OFF_END_ATS[7] };
/// The same at the segment's end (`OffEndFeet.segment`): the meeting point's foot on the
/// segment at the end to the band either way, its nearest on the line 1e-10 past the
/// line's foot of the end. The segments' crossing there has its foot past the segment's
/// end or not by rounding, which edge–edge reads alike, each reading clamped to its ends
/// (`incidence.segmentsNearest`); within reach of the segment the end vertex holds it.
const SEGMENT_END_ALONG = [_][2]f64{ .{ 0, OFF_END_BAND }, .{ 0, 0 }, .{ 0, -OFF_END_BAND } };

/// The tied-run family (simplify's site 32; Leo, 2026-12-03): a run simplify joins whose two
/// holding lines, one each operand's, lie as near its faces to rounding, each on one face
/// and as far off the other (`simplify.hold`'s tie, find gk's), joined on the line through
/// the run's ends (`simplify.throughEnds`), one end each operand's: that chord is turned off
/// both lines by their distance apart across over the run's length, as find go's chord
/// through a common block's ends was (bfa89190). The run's lengths: long, its chord turned
/// to the angle about where the lines lie a zone apart, and a few tolerances (each piece
/// over twice the tolerance, the shortest two operands' edges make; or a piece under it,
/// an operand below the minimum feature size).
const TiedRunLength = struct { name: []const u8, length: f64 = 0, xsects: f64 = 0 };
const TIED_RUN_LENGTHS = [_]TiedRunLength{
    .{ .name = "long", .length = 2 },
    .{ .name = "its chord near the angle", .length = 1e-3 },
    .{ .name = "4.2 tolerances", .xsects = 4.2 },
    .{ .name = "2.1 tolerances", .xsects = 2.1 },
};
const FAST_TIED_RUN_LENGTHS = [_]TiedRunLength{ TIED_RUN_LENGTHS[0], TIED_RUN_LENGTHS[2] };
/// How far apart across the run the two lines lie, in intersection tolerances and
/// `TIED_RUN_BAND`s: none (one line), the zone's half, the zone, the tolerance less the
/// band, and the tolerance (the band about it: the middle vertex merged or not).
const TiedRunApart = struct { name: []const u8, xsects: f64, bands: f64 = 0 };
const TIED_RUN_APART = [_]TiedRunApart{
    .{ .name = "one line", .xsects = 0 },
    .{ .name = "the zone's half apart", .xsects = 0.25 },
    .{ .name = "a zone apart", .xsects = 0.5 },
    .{ .name = "the tolerance less the band apart", .xsects = 1, .bands = -1 },
    .{ .name = "the tolerance apart", .xsects = 1 },
};
const FAST_TIED_RUN_APART = TIED_RUN_APART[2..3];
/// The ways the second operand's line lies from the first's, in y (the front's normal) and
/// z (the top's), as far in each: the tie exact.
const TIED_RUN_WAYS = [_][2]f64{ .{ 1, 1 }, .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 } };
const FAST_TIED_RUN_WAYS = TIED_RUN_WAYS[0..1];
/// The second operand's line nudged in z by this many `TIED_RUN_BAND`s more: the tie exact,
/// or not by a band (the nearer line taken).
const TIED_RUN_NUDGES = [_]f64{ 0, 1 };
pub const TIED_RUN_BAND = 1e-12;
/// The two prisms end to end (`TiedRunShape`): the top's height, how far the deep one
/// reaches under it and the narrow one back from its front, how far the wide one reaches
/// back, and how far each one's far side slants out along the run from its corner.
const TIED_RUN_TOP = 1;
const TIED_RUN_DEEP = 5;
const TIED_RUN_NARROW = 1;
const TIED_RUN_WIDE = 6;
const TIED_RUN_SLANT = 1;
/// The step (`TiedRunShape.step`): the floor's front before the wall's, the wall's depth
/// back and its height, the box's depth back (past the floor's back, its bottom the larger
/// part of the floor's plane) and its height.
const TIED_STEP_FLOOR_FRONT = 0.5;
const TIED_STEP_FLOOR_BACK = 1;
const TIED_STEP_WALL_BACK = 3;
const TIED_STEP_WALL_HIGH = 5;
const TIED_STEP_BOX_BACK = 6;
const TIED_STEP_BOX_HIGH = 2;
/// The renumbered tied runs (`"Renumbered runs: …"`): the run long and its chord near the
/// angle; the second's line one with the first's (exactly, or a band off in z, in y or
/// both, either way: one line to rounding); the seeds each case is renumbered by.
const TIED_RENUMBERED_LENGTHS = [_]f64{ 2, 1e-3 };
const TIED_RENUMBERED_OFFSETS = [_][2]f64{ .{ 0, 0 }, .{ 0, TIED_RUN_BAND }, .{ 0, -TIED_RUN_BAND }, .{ TIED_RUN_BAND, 0 }, .{ -TIED_RUN_BAND, 0 }, .{ TIED_RUN_BAND, TIED_RUN_BAND } };
const TIED_RENUMBERED_SEEDS = [_]u64{ 1, 0x5eed };

/// The gapped-edge families (Leo, 2026-12-03: the two parity gaps the gt fix left with no
/// case). A box `GAP_BOX` from the origin whose front's top edge (y = 0, z = `GAP_BOX[2]`,
/// along x) has end vertices carrying gaps in place (`GapEnds`: their points on the edge's
/// line, the edge reaching its larger gap beyond the tolerance, `incidence.edgeGap`), met
/// by a second solid by that edge, `GAP_ALONG` along it. The face's boundary as
/// `in_face.placeWithin` reads it (the edges' curves, within the tolerance and the point's
/// gap) and the edge as the paves read it (`incidence.Decider.onEdgeOrLine`: the segment
/// within the tolerance, the point's gap and the edge's) part between the reach and the
/// reach and the edge's gap; and the paves' edge trees reach a pair at its limit and D27's
/// band past it (`pave.Filler.buildTrees`).
pub const GAP_BOX: Vec3 = .{ 4, 4, 2 };
pub const GAP_ALONG = 2;
/// The edge's ends' gaps in zones, its start's (x = 0) and its end's: none, a quarter and
/// half at both, a quarter and half at the far end alone (the corner at the start, where
/// the box's upright and side edges meet it, ungapped).
const GapEnds = struct { name: []const u8, gaps: [2]f64 };
pub const GAP_ENDS = [_]GapEnds{
    .{ .name = "no gaps", .gaps = .{ 0, 0 } },
    .{ .name = "a quarter zone at both ends", .gaps = .{ 0.25, 0.25 } },
    .{ .name = "half a zone at both ends", .gaps = .{ 0.5, 0.5 } },
    .{ .name = "a quarter zone at the far end", .gaps = .{ 0, 0.25 } },
    .{ .name = "half a zone at the far end", .gaps = .{ 0, 0.5 } },
};
const FAST_GAP_ENDS = GAP_ENDS[4..5];
/// Ten times the rounding band (D27) at the solids' size (4: 5.7e-14), and a third of it.
pub const GAP_BAND = 1e-12;
const GAP_IN_BAND = 2e-14;
/// Where the meeting point lies across the edge in the top's plane, inside the top when
/// positive, in intersection tolerances, the edge's gap and `GAP_BAND`s: the reach and the
/// edge's reach (the reach and its gap) each at it and a band either side, half the reach,
/// on the edge, and past the edge's reach, inside and outside.
const GapAcross = struct { xsects: f64, gaps: f64 = 0, bands: f64 = 0 };
pub const GAP_ACROSS = [_]GapAcross{
    .{ .xsects = 1.5, .gaps = 1 },   .{ .xsects = 1, .gaps = 1, .bands = 1 },   .{ .xsects = 1, .gaps = 1 },   .{ .xsects = 1, .gaps = 1, .bands = -1 },
    .{ .xsects = 1, .bands = 1 },    .{ .xsects = 1 },                          .{ .xsects = 1, .bands = -1 }, .{ .xsects = 0.5 },
    .{ .xsects = 0 },                .{ .xsects = -0.5 },                       .{ .xsects = -1, .bands = 1 }, .{ .xsects = -1 },
    .{ .xsects = -1, .bands = -1 },  .{ .xsects = -1, .gaps = -1, .bands = 1 }, .{ .xsects = -1, .gaps = -1 }, .{ .xsects = -1, .gaps = -1, .bands = -1 },
    .{ .xsects = -1.5, .gaps = -1 },
};
const FAST_GAP_ACROSS = [_]GapAcross{ .{ .xsects = 1, .gaps = 1, .bands = -1 }, .{ .xsects = -1, .gaps = -1, .bands = 1 } };
/// What meets the edge at the point (`gapMeeting`): a tetrahedron's corner, its body above
/// or along the bisector of the front and the top; a wedge's ridge across the edge or at
/// 0.3 rad to it, its body along that bisector (`offEndMeeting`); or a box's front, its
/// upright edges through the top's plane at the point's distance across, 1 either side of
/// it along the edge.
pub const GapMeet = enum { corner_above, corner_bisector, ridge_across, ridge_turned, side };
const FAST_GAP_MEETS = [_]GapMeet{ .corner_above, .side };
/// The ways across the edge a corner lies at the edge's reach (the second family), from the
/// edge's line, and the way its tetrahedron's body goes from it, away from the edge and
/// out of the box, every edge of it leaving the edge (an edge of it passing nearer would be
/// edge–edge's): out in the top's plane and in it, up the front's plane and down it (each
/// square to one of the trees' box's sides), and along the bisector of the front and the
/// top (into a corner of the box, the same distance well inside it).
const GapWay = struct { name: []const u8, way: Vec3, toward: Vec3 };
const GAP_WAYS = [_]GapWay{
    .{ .name = "out in the top's plane", .way = .{ 0, -1, 0 }, .toward = .{ 0, -1, 1 } },
    .{ .name = "in the top", .way = vec.Y3, .toward = .{ 0, 1, 1 } },
    .{ .name = "up the front's plane", .way = vec.Z3, .toward = .{ 0, -1, 1 } },
    .{ .name = "down the front", .way = .{ 0, 0, -1 }, .toward = .{ 0, -1, -1 } },
    .{ .name = "along the bisector", .way = .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 }, .toward = .{ 0, -1, 1 } },
};
const FAST_GAP_WAYS = [_]GapWay{ GAP_WAYS[0], GAP_WAYS[4] };
/// Where a point lies from the edge's reach: a band within and without (decided), within
/// rounding either way and at it (`at_tolerance`, D27).
const GAP_LIMIT_OFF = [_]f64{ -GAP_BAND, -GAP_IN_BAND, 0, GAP_IN_BAND, GAP_BAND };
const FAST_GAP_LIMIT_OFF = [_]f64{GAP_IN_BAND};
/// The edges of the box at the edge's start a face crosses at the edge's reach from it, in
/// the edge's end's strip (the second family's crossings, gu's): the front's upright edge
/// (down it) and the top's side edge (in along it); and the slope of that face, through the
/// crossing, off square to the crossed edge. Asked where the start carries no gap and the
/// far end does: the corner then lies beyond its reach of the face (the crossing's
/// distance, the edge's reach, over the normal's length), not on it.
const GapCrossed = struct { name: []const u8, way: Vec3, normal: Vec3 };
const GAP_CROSSED = [_]GapCrossed{
    .{ .name = "the front's upright edge", .way = .{ 0, 0, -1 }, .normal = .{ 0.3, 0.3, 1 } },
    .{ .name = "the top's side edge", .way = vec.Y3, .normal = .{ -0.3, 1, 0.3 } },
};
/// The size of the solid that meets the box: how far from the meeting point its body
/// reaches, and how wide a tetrahedron's face opens about the crossing.
const GAP_DEPTH = 1;
/// The angle of `GapMeet.ridge_turned`'s ridge to the edge.
pub const GAP_RIDGE_ANGLE = 0.3;
const GAP_SPREAD = 0.5;

fn pick(full: []const f64, fast: []const f64) []const f64 {
    return if (FULL) full else fast;
}

fn distances() []const f64 {
    return if (FULL) &DISTANCES else &FAST_DISTANCES;
}
fn angles() []const f64 {
    return if (FULL) &ANGLES else &FAST_ANGLES;
}
fn zones() []const f64 {
    return if (FULL) &ZONES else &FAST_ZONES;
}
fn moves() []const @TypeOf(MOVES[0]) {
    return if (FULL) &MOVES else FAST_MOVES;
}
fn walls() []const f64 {
    return if (FULL) &WALLS else &FAST_WALLS;
}
fn lids() []const f64 {
    return if (FULL) &LIDS else &FAST_LIDS;
}
fn cornerGaps() []const f64 {
    return if (FULL) &CORNER_GAPS else &FAST_CORNER_GAPS;
}
fn slopes() []const f64 {
    return if (FULL) &SLOPES else &FAST_SLOPES;
}
fn thicknesses() []const f64 {
    return if (FULL) &THICKNESSES else &FAST_THICKNESSES;
}
fn both() []const bool {
    return if (FULL) &BOTH else &FAST_BOTH;
}

/// The cases of one family: how many ran, and how each ended.
const Tally = struct {
    family: []const u8,
    /// How far the family's solids reach from the origin, at most, before a move.
    reach: f64 = REACH,
    cases: usize = 0,
    made: usize = 0,
    refused: usize = 0,
    unbuilt: usize = 0,
    failed: usize = 0,
    /// The refusals by their code, printed with the full tier's summary: a refusal grown
    /// common shows which decision turns cases away
    codes: std.EnumArray(diagnostics.Code, usize) = .initFill(0),
    /// The next steps of the cases made (`NEXT_STEPS`), counted alike
    next: Counts = .{},
    /// Set for a case D27 requires refused `at_tolerance` (a distance the paves compare at
    /// its limit to rounding, the first decision of the case's that is): made, or refused
    /// otherwise, it fails
    at_tolerance: bool = false,
    /// The family's lines of the outcome file (`OUTCOMES_FILE`), the full tier's alone,
    /// and the names of their cases, a line each, for the changes printed
    outcomes: std.ArrayList(u8) = .empty,
    names: std.ArrayList(u8) = .empty,

    const Counts = struct {
        cases: usize = 0,
        made: usize = 0,
        refused: usize = 0,
        unbuilt: usize = 0,
        failed: usize = 0,
        codes: std.EnumArray(diagnostics.Code, usize) = .initFill(0),
    };

    /// Counts `count` cases not built as one line of the outcomes, `name` naming them:
    /// the solids they share could not be built.
    fn notBuilt(self: *Tally, name: []const u8, count: usize) !void {
        if (count == 0) return;
        self.cases += count;
        self.unbuilt += count;
        try self.record(name, .{ .unbuilt = count }, null);
    }

    /// The case `name`'s line of the outcomes (the full tier's alone): how it `ended`, and
    /// how its next steps did when it took them.
    fn record(self: *Tally, name: []const u8, ended: Outcome, next: ?[NEXT_STEPS.len]Outcome) !void {
        if (!FULL) return;
        // A name is a line of `names`
        std.debug.assert(std.mem.indexOfScalar(u8, name, '\n') == null);
        const gpa = outcomesAllocator();
        try self.outcomes.print(gpa, "{s}\t", .{&keyOf(name)});
        try self.names.print(gpa, "{s}\n", .{name});
        try ended.write(gpa, &self.outcomes);
        if (next) |steps| for (steps, 0..) |s, k| {
            try self.outcomes.append(gpa, if (k == 0) '\t' else ' ');
            try s.write(gpa, &self.outcomes);
        };
        try self.outcomes.append(gpa, '\n');
    }

    /// Fails the test when any case or next step did, after the family's summary; in the
    /// full tier, when the cases' outcomes differ from the outcome file's section of the
    /// family (or, blessing, rewrites that section).
    fn finish(self: *Tally) !void {
        defer self.outcomes.deinit(outcomesAllocator());
        defer self.names.deinit(outcomesAllocator());
        if (FULL or self.failed > 0) {
            std.debug.print("edge matrix, {s}: {d} cases, {d} made, {d} refused, {d} not built, {d} failed\n", .{ self.family, self.cases, self.made, self.refused, self.unbuilt, self.failed });
            for (std.enums.values(diagnostics.Code)) |code| if (self.codes.get(code) > 0) std.debug.print("  refused {t}: {d}\n", .{ code, self.codes.get(code) });
        }
        const n = &self.next;
        if (FULL or n.failed > 0) {
            std.debug.print("edge matrix, {s}, next step: {d} cases, {d} made, {d} refused, {d} not built, {d} failed\n", .{ self.family, n.cases, n.made, n.refused, n.unbuilt, n.failed });
            for (std.enums.values(diagnostics.Code)) |code| if (n.codes.get(code) > 0) std.debug.print("  next refused {t}: {d}\n", .{ code, n.codes.get(code) });
        }
        if (self.failed > 0 or n.failed > 0) return error.EdgeMatrixFailed;
        if (!FULL) return;
        if (BLESS) return blessOutcomes(self.family, self.outcomes.items, self.names.items);
        const old = sectionOf(OUTCOMES, self.family) orelse "";
        if (std.mem.eql(u8, old, self.outcomes.items)) return;
        const changed = try printChanges(self.family, old, self.outcomes.items, self.names.items, OUTCOME_CHANGES_SHOWN);
        std.debug.print("matrix outcomes, {s}: {d} cases changed against src/fixtures/{s}. If the change is meant, rewrite the file with `zig build test -Doptimize=ReleaseSafe -Dedge-matrix-bless=true -Dtest-filter=\"edge matrix\"` and commit it on its own, listing the changed cases and why (docs/architecture.md §9.2)\n", .{ self.family, changed, OUTCOMES_FILE });
        return error.EdgeMatrixOutcomesChanged;
    }
};

/// How a case or a next step ended, as the outcome file writes it.
const Outcome = union(enum) {
    made,
    /// The first operation refused, in `oracle.OPS`' order, and its code
    refused: struct { op: pipeline.Op, code: diagnostics.Code },
    /// Not built, so many cases (a construction refusing a solid is no case)
    unbuilt: usize,
    failed,
    /// A next step from a result that holds no solid, which none is taken from
    empty,

    fn write(self: Outcome, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
        switch (self) {
            .made => try out.append(gpa, 'm'),
            .refused => |r| try out.print(gpa, "{c}:{t}", .{ opLetter(r.op), r.code }),
            .unbuilt => |count| if (count == 1) try out.append(gpa, 'n') else try out.print(gpa, "n:{d}", .{count}),
            .failed => try out.append(gpa, 'x'),
            .empty => try out.append(gpa, '-'),
        }
    }
};

/// The letter the outcome file writes `op` as.
fn opLetter(op: pipeline.Op) u8 {
    return switch (op) {
        .@"union" => 'u',
        .intersection => 'i',
        .difference => 'd',
    };
}

/// The key of the case `name` in the outcome file: `KEY_BITS` of its hash, in hex.
pub fn keyOf(name: []const u8) [KEY_BITS / 4]u8 {
    const key: u64 = std.hash.Wyhash.hash(0, name) >> (64 - KEY_BITS);
    var text: [KEY_BITS / 4]u8 = undefined;
    _ = std.fmt.bufPrint(&text, "{x:0>12}", .{key}) catch unreachable;
    return text;
}

/// The allocator of a family's outcome lines: outside the family's (`talloc`), so a family
/// that stops on an error reports that error, not a leak of its lines.
fn outcomesAllocator() std.mem.Allocator {
    return std.heap.page_allocator;
}

/// The section of `family` in the outcome file's `text`, its lines without the header;
/// null when the file has none.
pub fn sectionOf(text: []const u8, family: []const u8) ?[]const u8 {
    var sections = Sections{ .text = text };
    while (sections.next()) |s| if (std.mem.eql(u8, s.family, family)) return s.lines;
    return null;
}

/// The sections of an outcome file, in its order (`OUTCOMES_FILE`); the lines before the
/// first (the header) skipped.
pub const Sections = struct {
    text: []const u8,
    at: usize = 0,

    const Section = struct { family: []const u8, lines: []const u8 };

    pub fn next(self: *Sections) ?Section {
        const start = headerAt(self.text, self.at) orelse return null;
        const name_end = std.mem.indexOfScalarPos(u8, self.text, start, '\n') orelse self.text.len;
        const lines_start = @min(name_end + 1, self.text.len);
        const end = headerAt(self.text, lines_start) orelse self.text.len;
        self.at = end;
        return .{ .family = self.text[start + 2 .. name_end], .lines = self.text[lines_start..end] };
    }

    /// Where the first line from `from` on that starts with `# ` starts.
    fn headerAt(text: []const u8, from: usize) ?usize {
        var at = from;
        while (at < text.len) {
            if (std.mem.startsWith(u8, text[at..], "# ")) return at;
            at = (std.mem.indexOfScalarPos(u8, text, at, '\n') orelse return null) + 1;
        }
        return null;
    }
};

/// Prints the cases of `family` whose outcome differs between `old` and `new` (a section's
/// lines each, `names` the names of `new`'s, a line each), the first `shown` of them (old
/// → new, or added, or gone by key), and returns how many differ. Two cases of `new` with
/// one key fail: the file keys its cases.
fn printChanges(family: []const u8, old: []const u8, new: []const u8, names: []const u8, shown: usize) !usize {
    const gpa = outcomesAllocator();
    var before: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer before.deinit(gpa);
    var lines = std.mem.splitScalar(u8, old, '\n');
    while (lines.next()) |line| if (line.len > 0) {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse line.len;
        try before.put(gpa, line[0..tab], line[@min(tab + 1, line.len)..]);
    };
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);
    var changed: usize = 0;
    lines = std.mem.splitScalar(u8, new, '\n');
    var named = std.mem.splitScalar(u8, names, '\n');
    while (lines.next()) |line| if (line.len > 0) {
        const name = named.next().?;
        const tab = std.mem.indexOfScalar(u8, line, '\t').?;
        const key = line[0..tab];
        const now = line[tab + 1 ..];
        if ((try seen.fetchPut(gpa, key, {})) != null) {
            std.debug.print("matrix outcomes, {s}: the case \"{s}\" has the key {s} of a case before it (drawn twice?); the outcome file needs its keys unique\n", .{ family, name, key });
            return error.EdgeMatrixKeyRepeated;
        }
        const was = before.get(key);
        if (was != null and std.mem.eql(u8, was.?, now)) continue;
        changed += 1;
        if (changed <= shown) std.debug.print("  case {s} ({s}): {s} -> {s}\n", .{ name, key, was orelse "(new)", now });
    };
    var olds = before.iterator();
    while (olds.next()) |e| if (!seen.contains(e.key_ptr.*)) {
        changed += 1;
        if (changed <= shown) std.debug.print("  case {s}: {s} -> (gone)\n", .{ e.key_ptr.*, e.value_ptr.* });
    };
    if (shown > 0 and changed > shown) std.debug.print("  ... and {d} more\n", .{changed - shown});
    return changed;
}

/// Rewrites the outcome file with `lines` (of the cases `names`) as the section of `family`, the other sections
/// as they are, all sorted by family; prints the cases changed.
fn blessOutcomes(family: []const u8, lines: []const u8, names: []const u8) !void {
    const gpa = outcomesAllocator();
    const path = @import("test_paths").locus_dir ++ "/src/fixtures/" ++ OUTCOMES_FILE;
    const text = std.Io.Dir.cwd().readFileAlloc(testing.io, path, gpa, .limited(MAX_OUTCOMES_BYTES)) catch |err| switch (err) {
        error.FileNotFound => try gpa.dupe(u8, ""),
        else => return err,
    };
    defer gpa.free(text);
    if (sectionOf(text, family)) |old| {
        const changed = try printChanges(family, old, lines, names, std.math.maxInt(usize));
        std.debug.print("matrix outcomes, {s}: blessed, {d} cases changed\n", .{ family, changed });
    } else {
        _ = try printChanges(family, "", lines, names, 0);
        std.debug.print("matrix outcomes, {s}: blessed, a new family\n", .{family});
    }
    var sections: std.ArrayList(Sections.Section) = .empty;
    defer sections.deinit(gpa);
    var all = Sections{ .text = text };
    while (all.next()) |s| if (!std.mem.eql(u8, s.family, family)) try sections.append(gpa, s);
    try sections.append(gpa, .{ .family = family, .lines = lines });
    std.mem.sort(Sections.Section, sections.items, {}, struct {
        fn lessThan(_: void, a: Sections.Section, b: Sections.Section) bool {
            return std.mem.lessThan(u8, a.family, b.family);
        }
    }.lessThan);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, OUTCOMES_HEADER);
    for (sections.items) |s| try out.print(gpa, "# {s}\n{s}", .{ s.family, s.lines });
    var file = try std.Io.Dir.cwd().createFile(testing.io, path, .{});
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, out.items);
}

/// One case: `a` and `b` (null when either could not be built: a construction refusing a
/// solid is no case), `thin` when one is drawn below the minimum feature size. Its
/// failure is counted and printed with `name`, never returned; a case made takes its next
/// step (`nextStep`). Its outcome is recorded under `name` (`Tally.record`).
fn run(tally: *Tally, name: []const u8, a: anyerror!Body, b: anyerror!Body, thin: bool) !void {
    tally.cases += 1;
    var next: ?[NEXT_STEPS.len]Outcome = null;
    const ended = try runCase(tally, name, a, b, thin, &next);
    try tally.record(name, ended, next);
}

/// `run`'s case, counted; how it ended, and in `next` how its next steps did when it took
/// them.
fn runCase(tally: *Tally, name: []const u8, a: anyerror!Body, b: anyerror!Body, thin: bool, next: *?[NEXT_STEPS.len]Outcome) !Outcome {
    var first = a catch |err| {
        // The second was built already
        if (b) |built| {
            var second = built;
            second.deinit();
        } else |_| {}
        if (err == error.OutOfMemory) return err;
        tally.unbuilt += 1;
        return .{ .unbuilt = 1 };
    };
    defer first.deinit();
    var second = b catch |err| {
        if (err == error.OutOfMemory) return err;
        tally.unbuilt += 1;
        return .{ .unbuilt = 1 };
    };
    defer second.deinit();
    var results: [3]Body = undefined;
    var made: usize = 0;
    defer for (results[0..made]) |*r| r.deinit();
    const seed = std.hash.Wyhash.hash(0, name);
    const ended = step(&first, &second, thin, tally.reach, seed, &results, &made) catch |err| {
        if (err == error.OutOfMemory) return err;
        tally.failed += 1;
        std.debug.print("edge matrix FAILED, {s}: {s}: {t}\n", .{ tally.family, name, err });
        return .failed;
    };
    switch (ended) {
        .made => {
            tally.made += 1;
            if (tally.at_tolerance) {
                tally.failed += 1;
                std.debug.print("edge matrix FAILED, {s}: {s}: made where D27 requires at_tolerance\n", .{ tally.family, name });
            }
            if (FULL or (tally.made - 1) % NEXT_EVERY_FAST == 0) next.* = try nextStep(tally, name, &results);
        },
        .refused => |r| {
            tally.refused += 1;
            tally.codes.getPtr(r.code).* += 1;
            if (tally.at_tolerance and r.code != .at_tolerance) {
                tally.failed += 1;
                std.debug.print("edge matrix FAILED, {s}: {s}: refused {t} where D27 requires at_tolerance\n", .{ tally.family, name, r.code });
            }
        },
        else => unreachable,
    }
    return ended;
}

/// The fuzzer's step on `a` and `b` (`operate`), mirrored and swapped
/// (`expectMirroredAndSwapped`), scaled by a power of two up and down, its tolerance with it,
/// ending as it did and its results scaled bit for bit (`oracle.expectScaled`), with its
/// operands renumbered by `seed` (`oracle.expectRenumbered`), then the step under each of
/// `MOVES`; the results made in `results`, `made` of them, for the caller to free.
pub fn step(a: *const Body, b: *const Body, thin: bool, reach: f64, seed: u64, results: *[3]Body, made: *usize) !Outcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const refused = try operate(a, b, thin, results, made, &diag);
    if (!thin) try expectMirroredAndSwapped(a, b, results[0..made.*], refused, reach, &diag);
    for (test_moves.SCALES) |s| try oracle.expectScaled(a, b, results[0..made.*], refused, s.scale);
    try oracle.expectRenumbered(a, b, results[0..made.*], refused, seed);
    // The operation refused is the one after those made
    if (refused) |code| return .{ .refused = .{ .op = oracle.OPS[made.*], .code = code } };
    for (moves()) |m| {
        const move = Affine.translate(m.shift).compose(&Affine.rotate(vec.normalized(m.axis).?, m.angle));
        for (oracle.OPS, results) |op, *result| {
            const steps = [_]oracle.Step{.{ .other = b.*, .op = op }};
            try oracle.expectMovedWhole(a, &steps, result, &move, vec.length(m.shift) + reach, &diag);
        }
    }
    return .made;
}

/// The three operations on `a` and `b` under the fuzzer's oracles: each made and sound, its
/// report fitting it and sliced as it holds itself (`oracle.expectSliced`), and the
/// identities, membership and the operands the other way round;
/// or the code of the first refused, null when all three are made. The results made are in
/// `results`, `made` of them, for the caller to free.
pub fn operate(a: *const Body, b: *const Body, thin: bool, results: *[3]Body, made: *usize, diag: *Diagnostics) !?diagnostics.Code {
    var shifts: [3]f64 = undefined;
    var gaps: [3]f64 = undefined;
    for (oracle.OPS) |op| {
        var report = pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        results[made.*] = pipeline.boolean(talloc.allocator(), a, b, op, .{}, diag, &report) catch |err| {
            try oracle.clean(err);
            // A solid below the minimum feature size is refused as an operand, never later
            if (thin and report.failed_in != null and report.failed_in.? != .operands) {
                std.debug.print("a solid below the minimum feature size refused at {t}, not as an operand\n", .{report.failed_in.?});
                return error.ThinOperandTaken;
            }
            return if (diag.first()) |f| f.code else .unclassified;
        };
        made.* += 1;
        if (thin) return error.ThinOperandTaken;
        shifts[made.* - 1] = report.shift;
        gaps[made.* - 1] = report.max_gap;
        try oracle.expectSolid(&results[made.* - 1], diag);
        try helpers.expectReportFits(&report, a, b, &results[made.* - 1], op);
        try oracle.expectSliced(&results[made.* - 1]);
    }
    try oracle.expectStep(a, b, results, shifts, gaps, diag);
    return null;
}

/// The case `a`, `b` mirrored, and the other way round where `operate` stopped before its
/// oracles took it so: each operation `operate` ran (in `oracle.OPS`' order: `made` the
/// results of those made, then the one `refused`, its code, if any) made and sound mirrored
/// with the measures of the one made (`oracle.expectMirrored`) or refused mirrored too
/// (`oracle.expectMirroredRefused`): a mirror rounds nothing; and with a refusal, the union
/// and the intersection made or refused alike the other way round
/// (`oracle.expectSwappedUntilRefused`).
fn expectMirroredAndSwapped(a: *const Body, b: *const Body, made: []const Body, refused: ?diagnostics.Code, reach: f64, diag: *Diagnostics) !void {
    for (made, oracle.OPS[0..made.len]) |*result, op| {
        const steps = [_]oracle.Step{.{ .other = b.*, .op = op }};
        try oracle.expectMirrored(a, &steps, result, reach, diag);
    }
    if (refused == null) return;
    const op = oracle.OPS[made.len];
    try oracle.expectMirroredRefused(a, &.{}, b, op, diag);
    try oracle.expectSwappedUntilRefused(a, b, made, op, diag);
}

/// A made case's next step (`NEXT_STEPS`): each result named there, when it holds any
/// solid, under the three operations with the solid named, by `operate`. Counted in
/// `tally.next`; a failure is printed with the case's `name` and counted, never returned.
/// How each of `NEXT_STEPS` ended, in its order.
fn nextStep(tally: *Tally, name: []const u8, results: *const [3]Body) ![NEXT_STEPS.len]Outcome {
    var ended: [NEXT_STEPS.len]Outcome = undefined;
    for (NEXT_STEPS, &ended) |next, *e| e.* = try nextOne(tally, name, results, next);
    return ended;
}

/// One of `nextStep`'s steps, `next`, counted; how it ended.
fn nextOne(tally: *Tally, name: []const u8, results: *const [3]Body, next: @TypeOf(NEXT_STEPS[0])) !Outcome {
    const k = std.mem.indexOfScalar(pipeline.Op, &oracle.OPS, next.from).?;
    const from = &results[k];
    if (from.counts().faces == 0) return .empty;
    tally.next.cases += 1;
    var other = nextOperand(from, next.with) catch |err| {
        if (err == error.OutOfMemory) return err;
        tally.next.unbuilt += 1;
        return .{ .unbuilt = 1 };
    };
    defer other.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var further: [3]Body = undefined;
    var made: usize = 0;
    defer for (further[0..made]) |*r| r.deinit();
    const refused = operate(from, &other, false, &further, &made, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        tally.next.failed += 1;
        std.debug.print("edge matrix FAILED, {s}, next step (the {t} with its {t}): {s}: {t}\n", .{ tally.family, next.from, next.with, name, err });
        return .failed;
    };
    if (refused) |code| {
        tally.next.refused += 1;
        tally.next.codes.getPtr(code).* += 1;
        return .{ .refused = .{ .op = oracle.OPS[made], .code = code } };
    }
    tally.next.made += 1;
    return .made;
}

/// The solid a next step meets `body` with, at `body`'s zone: a box touching its bounds'
/// high x side over the middle half of them in y and z, a box from their middle past their
/// high corner, or the hull of `body`'s vertices and a point past that corner.
fn nextOperand(body: *const Body, with: NextWith) !Body {
    var lo: Vec3 = @splat(std.math.inf(f64));
    var hi: Vec3 = @splat(-std.math.inf(f64));
    for (0..body.vertices.items.len) |i| {
        const p = body.point(types.VertexIndex.of(i));
        for (0..3) |k| {
            lo[k] = @min(lo[k], p[k]);
            hi[k] = @max(hi[k], p[k]);
        }
    }
    const t = Tolerance.fromZone(body.tol.zone);
    const span = vec.sub(hi, lo);
    const past = @max(NEXT_PAST, @max(span[0], span[1], span[2]) / 4);
    const mid = vec.add(lo, vec.scale(span, 0.5));
    const quarter = vec.scale(span, 0.25);
    const beyond = vec.add(hi, .{ past, past, past });
    switch (with) {
        .touching_box => return helpers.boxAt(t, .{ hi[0], lo[1] + quarter[1], lo[2] + quarter[2] }, .{ hi[0] + past, hi[1] - quarter[1], hi[2] - quarter[2] }),
        .corner_box => return helpers.boxAt(t, mid, beyond),
        .own_hull => {
            const points = try talloc.allocator().alloc(Vec3, body.vertices.items.len + 1);
            defer talloc.allocator().free(points);
            for (points[0 .. points.len - 1], 0..) |*p, i| p.* = body.point(types.VertexIndex.of(i));
            points[points.len - 1] = beyond;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            return hull_mod.hull(talloc.allocator(), t, points, &diag);
        },
    }
}

/// The intersection tolerance of operands at zones `ZONE` and `ZONE · ratio`.
pub fn xsectOf(ratio: f64) f64 {
    return Tolerance.merge(Tolerance.fromZone(ZONE), Tolerance.fromZone(ZONE * ratio)).xsect;
}

/// The box from `lo` to `hi` at `zone`, turned by `angle` about `axis` through `pivot`.
pub fn tiltedBox(zone: f64, lo: Vec3, hi: Vec3, pivot: Vec3, axis: Vec3, angle: f64) !Body {
    var b = try helpers.boxAt(Tolerance.fromZone(zone), lo, hi);
    if (angle == 0) return b;
    defer b.deinit();
    return helpers.turned(&b, pivot, axis, angle);
}

pub fn hullOf(zone: f64, points: []const Vec3) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return hull_mod.hull(talloc.allocator(), Tolerance.fromZone(zone), points, &diag);
}

/// The signed ladder: each distance below and above (0 once).
fn signedLadder(buffer: []f64) []const f64 {
    var n: usize = 0;
    for (distances()) |d| {
        buffer[n] = d;
        n += 1;
        if (d == 0) continue;
        buffer[n] = -d;
        n += 1;
    }
    return buffer[0..n];
}

test "edge matrix: a face along a face, a hair off parallel, at the tolerance's boundaries" {
    talloc.begin();
    defer talloc.end();
    // A box's bottom over another's top, d intersection tolerances above (or into it),
    // turned about x through a line over the overlap: it straddles the reach where it tilts
    // (finds ab, ac, ah, m)
    var tally: Tally = .{ .family = "face along face" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (signedLadder(&buffer)) |d| for (angles()) |angle| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const h = 1 + d * x;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances, {e} rad", .{ ratio, d, angle }), helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, .{ 2, 2, 1 }), tiltedBox(ZONE * ratio, .{ 1, 1, h }, .{ 3, 3, 2 }, .{ 1.5, 1.5, h }, vec.X3, angle), false);
    };
    try tally.finish();
}

test "edge matrix: an edge along an edge, above it or beside it, at a shallow angle" {
    talloc.begin();
    defer talloc.end();
    // A box's bottom edge along another's top edge, d tolerances above it or d into it
    // sideways, turned about z through the edge's middle: parallel edges, then crossings at
    // a shallow angle where they run within the tolerance for xsect / sin θ (finds t, u, af)
    var tally: Tally = .{ .family = "edge along edge" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (signedLadder(&buffer)) |d| for (angles()) |angle| for ([_]bool{ false, true }) |beside| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const lo: Vec3 = if (beside) .{ 2 - d * x, 0.5, 1 } else .{ 2, 0.5, 1 + d * x };
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances {s}, {e} rad", .{ ratio, d, if (beside) "beside" else "above", angle }), helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, .{ 2, 2, 1 }), tiltedBox(ZONE * ratio, lo, vec.add(lo, .{ 2, 1, 1 }), .{ lo[0], 1, lo[2] }, vec.Z3, angle), false);
    };
    try tally.finish();
}

test "edge matrix: a face along a plate a few tolerances thick, or crossing it" {
    talloc.begin();
    defer talloc.end();
    // A plate t tolerances thick and a box whose bottom lies inside it, just over it or
    // well past it, turned about x: lying along the thin feature or crossing it (find j
    // and the nightly of 2026-11-14)
    var tally: Tally = .{ .family = "face along a thin plate" };
    for (zones()) |ratio| for (thicknesses()) |t| for ([_]f64{ 0.5, 1.5, 2.5 }) |at| for (angles()) |angle| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const h = at * t * x / 2;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances thick, bottom at {d} of it, {e} rad", .{ ratio, t, at / 2, angle }), helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, .{ 4, 4, t * x }), tiltedBox(ZONE * ratio, .{ 1, 1, h }, .{ 3, 3, h + 1 }, .{ 2, 2, h }, vec.X3, angle), t < 2);
    };
    try tally.finish();
}

test "edge matrix: a face along a flat tetrahedron's knife edges" {
    talloc.begin();
    defer talloc.end();
    // A tetrahedron g tolerances thick (its opposite edges that far apart, its faces
    // meeting at about g · xsect rad), and a box's top at a height through it, turned about
    // x: a face lying along the knife edges, within the zone of both its faces. Whole over
    // the tetrahedron, or its side cutting it on a diagonal, leaving pieces only in the
    // thin part about one knife edge (finds ag, h, n)
    var tally: Tally = .{ .family = "face along knife edges" };
    for (zones()) |ratio| for (thicknesses()) |g| for ([_]f64{ -0.6, -0.25, 0, 0.25, 0.6 }) |at| for (angles()) |angle| for ([_]bool{ false, true }) |cut| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const half = g * x / 2;
        const points = [_]Vec3{ .{ 1, 2, -half }, .{ 3, 2, -half }, .{ 2, 1, half }, .{ 2, 3, half } };
        const h = at * g * x;
        const top = if (cut) diagonalTop(ZONE * ratio, h, angle) else tiltedBox(ZONE * ratio, .{ 0, 0, h - 1 }, .{ 4, 4, h }, .{ 2, 2, h }, vec.X3, angle);
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances thick, top at {d} of it, {e} rad{s}", .{ ratio, g, at, angle, if (cut) ", cut on a diagonal" else "" }), hullOf(ZONE, &points), top, g < 2);
    };
    try tally.finish();
}

/// A box whose top is at `h`, tilted `angle` about x, toward +x of a side turned 0.6 rad
/// about z through (2.4, 2): over the knife tetrahedron only past that diagonal, away from
/// its thick middle, as find ag's hull's top covered a corner of its section.
fn diagonalTop(zone: f64, h: f64, angle: f64) !Body {
    var tilted = try tiltedBox(zone, .{ 2.4, -2, h - 1 }, .{ 6, 6, h }, .{ 2.4, 2, h }, vec.X3, angle);
    defer tilted.deinit();
    return helpers.turned(&tilted, .{ 2.4, 2, h }, vec.Z3, 0.6);
}

test "edge matrix: an apex near a face, an edge, a corner and an edge's end" {
    talloc.begin();
    defer talloc.end();
    // A tetrahedron's apex d tolerances over (or into) a box: over its top's middle, over
    // an edge, over a corner, and over an edge 1.5 tolerances from its end, in the end's
    // strip (finds i, k, l, the strip)
    var tally: Tally = .{ .family = "apex near a feature" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (signedLadder(&buffer)) |d| for ([_][]const u8{ "face", "edge", "corner", "strip" }) |where| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const over: [2]f64 = if (std.mem.eql(u8, where, "face")) .{ 1, 1 } else if (std.mem.eql(u8, where, "edge")) .{ 2, 1 } else if (std.mem.eql(u8, where, "corner")) .{ 2, 2 } else .{ 2, 2 - 1.5 * x };
        const apex: Vec3 = .{ over[0], over[1], 2 + d * x };
        const points = [_]Vec3{ apex, .{ over[0] - 1, over[1] - 1, 3 }, .{ over[0] + 1, over[1] - 1, 3 }, .{ over[0], over[1] + 1, 3 } };
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances over a {s}", .{ ratio, d, where }), helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, .{ 2, 2, 2 }), hullOf(ZONE * ratio, &points), false);
    };
    try tally.finish();
}

test "edge matrix: a face at a hollow box's thin wall, inside it or past it" {
    talloc.begin();
    defer talloc.end();
    // A box with a void, its wall toward -x w tolerances thick, and a box whose +x face
    // lies d tolerances from the void's side, turned about y: a face lying in or along a
    // thin wall with a void behind it (finds q, the cavity's side)
    var tally: Tally = .{ .family = "face at a hollow box's wall" };
    for (zones()) |ratio| for (thicknesses()) |w| for ([_]f64{ -1.1, -0.5, 0, 0.5, 1.1 }) |d| for (angles()) |angle| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const face = w * x + d * x;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, wall {d} tolerances, face {d} from the void, {e} rad", .{ ratio, w, d, angle }), hollow(w * x), tiltedBox(ZONE * ratio, .{ -1, 1.5, 1.5 }, .{ face, 2.5, 2.5 }, .{ face, 2, 2 }, vec.Y3, angle), w < 2);
    };
    try tally.finish();
}

/// A box (0, 0, 0)–(4, 4, 4) with a void, its wall toward -x `wall` thick.
pub fn hollow(wall: f64) !Body {
    var outer = try helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, .{ 4, 4, 4 });
    defer outer.deinit();
    var inner = try helpers.boxAt(Tolerance.fromZone(ZONE), .{ wall, 1, 1 }, .{ 3, 3, 3 });
    defer inner.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), &outer, &inner, .difference, .{}, &diag, null);
}

test "edge matrix: a face along a solid whose vertices carry gaps" {
    talloc.begin();
    defer talloc.end();
    // A box at the coarser zone whose top's front corners lie a fraction of the zone under
    // its plane, each carrying that gap, its edges' lines in place (what a chain's merges
    // leave), and a finer box's bottom d tolerances over that top, turned about x, its
    // edges crossing the gapped edge: the face pair in one plane by the corners' reach, the
    // edges' crossing measured against the tolerance alone (find af)
    var tally: Tally = .{ .family = "face along a gapped solid" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for ([_]f64{ 0.5, 0.9 }) |miss| for (signedLadder(&buffer)) |d| for (angles()) |angle| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        const h = 1 + d * x;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, gaps {d} of the zone, {d} tolerances, {e} rad", .{ ratio, miss, d, angle }), gapped(ZONE * ratio, miss), tiltedBox(ZONE, .{ 0.5, -0.5, h }, .{ 1.5, 1, h + 1 }, .{ 1, 0, h }, vec.X3, angle), false);
    };
    try tally.finish();
}

/// The box (0, 0, 0)–(2, 2, 1) at `zone`, its top's corners at y = 0 moved `miss` of the
/// zone down and given that gap; refused when the checker does not pass it.
pub fn gapped(zone: f64, miss: f64) !Body {
    var body = try helpers.boxAt(Tolerance.fromZone(zone), .{ 0, 0, 0 }, .{ 2, 2, 1 });
    errdefer body.deinit();
    const gap = miss * zone;
    for (body.vertices.items) |*v| {
        const p = &body.geometry.points.items[@backingInt(v.point)];
        if (p[1] != 0 or p[2] != 1) continue;
        p[2] -= gap;
        v.gap = gap;
    }
    var report = try check.run(talloc.allocator(), &body, .global);
    defer report.deinit(talloc.allocator());
    if (report.first() != null) return error.NotBuilt;
    return body;
}

test "edge matrix: a notch's apex at the edge of a face at an angle to it" {
    talloc.begin();
    defer talloc.end();
    // A prism whose front is notched down to d tolerances under a plate's top edge, the
    // plate against that front at the coarser zone and turned about its edge: the plate's
    // top and the front at an angle, sharing merged vertices, the apex off the others' line
    // by its depth, within its reach or past it (find ai)
    var tally: Tally = .{ .family = "notch apex at an edge" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (signedLadder(&buffer)) |d| for (angles()) |angle| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, apex {d} tolerances under the edge, {e} rad", .{ ratio, d, angle }), helpers.notchedPrism(Tolerance.fromZone(ZONE), 1 - d * x), tiltedBox(ZONE * ratio, .{ 0, 0, 0.5 }, .{ 10, 5, 1 }, .{ 0, 0, 1 }, vec.X3, angle), false);
    };
    try tally.finish();
}

test "edge matrix: plates nudged against each other, a difference leaving thin walls under one lid" {
    // A plate 100 by 150 and one at the coarser zone nudged by w tolerances along x and y
    // and its top l tolerances over the first's: the difference an L-shaped wall w thick
    // along two sides under a lid the tops merged into, across the whole plate (finds ar:
    // the checker's own fans called it inside out; at: a face at the other's plane by its
    // reach to rounding, made one way round, refused the other)
    var tally: Tally = .{ .family = "plates nudged", .reach = PLATE_REACH };
    for (zones()) |ratio| for (walls()) |wx| for (walls()) |wy| for (lids()) |l| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, walls {d} and {d} tolerances, lid {d}", .{ ratio, wx, wy, l }), helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, PLATE), helpers.boxAt(Tolerance.fromZone(ZONE * ratio), .{ wx * x, -wy * x, -1 }, vec.add(PLATE, .{ 1, -wy * x, l * x })), false);
    };
    try tally.finish();
}

test "edge matrix: a face crossing another within the angle, a corner of it off its own plane" {
    talloc.begin();
    defer talloc.end();
    // A pyramid whose bottom crosses a box's top at a slope within the angular tolerance,
    // its plane d tolerances over the top at the near corner, which lies g of its zone
    // above that plane (a merged vertex's gap): the piece the top cuts off at the corner
    // lies within the zone of it all over, the corner past the tolerance or not (find as)
    var tally: Tally = .{ .family = "corner off its plane" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (signedLadder(&buffer)) |d| for (cornerGaps()) |g| for (slopes()) |slope| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, plane {d} tolerances over, corner {d} of the zone off, slope {d}", .{ ratio, d, g, slope }), cornerPyramid(d * x, g * ZONE, slope), helpers.boxAt(Tolerance.fromZone(ZONE * ratio), .{ -5, -5, -6 }, .{ 5, 5, 0 }), false);
    };
    try tally.finish();
}

/// The pyramid of find as at `ZONE`: its bottom's plane `over` above z = 0 at x = 0 and
/// falling at `slope`, its corner at x = 0 `off` above that plane (within the zone, the
/// plane the bottom's two triangles share), its apex 2 up.
fn cornerPyramid(over: f64, off: f64, slope: f64) !Body {
    const z = struct {
        fn at(o: f64, s: f64, x: f64) f64 {
            return o - s * x;
        }
    };
    const points = [_]Vec3{ .{ 0, 0, z.at(over, slope, 0) + off }, .{ 2, -1, z.at(over, slope, 2) }, .{ 2, 1, z.at(over, slope, 2) }, .{ 4, 0, z.at(over, slope, 4) }, .{ 2, 0, 2 } };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The bottom's far triangle first, its plane the record the near one shares
    return primitives.polyhedron(talloc.allocator(), Tolerance.fromZone(ZONE), &points, &.{ .{ 1, 2, 3 }, .{ 0, 2, 1 }, .{ 4, 0, 1 }, .{ 4, 1, 3 }, .{ 4, 3, 2 }, .{ 4, 2, 0 } }, &diag);
}

test "edge matrix: faces in one plane, an edge within reach of a corner in the plane, past it across" {
    talloc.begin();
    defer talloc.end();
    // An L-shaped slab's top and a plate's bottom h tolerances over the notch's inner
    // corner and o over its outer one (one plane, the plate turned about y a hair), the
    // plate's back edge e tolerances inside the slab's notch edge in that plane: each
    // corner within the tolerance of the edge in the plane and past it in 3D, or within
    // both, or past both (find ba: the outer corner on the edge, the inner one off it
    // across and on it in the plane, which the imprint's overlay welded)
    var tally: Tally = .{ .family = "faces in one plane, a corner across" };
    for (zones()) |ratio| for (pick(&HEIGHTS, &FAST_HEIGHTS)) |h| for (pick(&OUTER, &FAST_OUTER)) |o| for (pick(&OFFSETS, &FAST_OFFSETS)) |e| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        // Turned about y through the inner corner (3, 2), the outer one 3 along x: a turn
        // by θ lowers the plane by 3·θ there
        const angle = (h - o) * x / 3;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances over the inner corner, {d} over the outer, edge {d} tolerances in", .{ ratio, h, o, e }), lSlab(ZONE), tiltedBox(ZONE * ratio, .{ -1, -3, h * x }, .{ 7, 2 - e * x, 1 }, .{ 3, 2, h * x }, vec.Y3, angle), false);
    };
    try tally.finish();
}

test "edge matrix: faces in one plane, an edge from a corner along the other's edge and out past its end within the tolerance in the plane, made" {
    talloc.begin();
    defer talloc.end();
    // The family above's cases where the plate's back face is in one plane with the
    // notch's wall and its bottom edge runs from the notch's outer corner, merged onto it,
    // along the wall's top edge and out past the inner corner, within the tolerance of it
    // in the plane and past it in 3D: the edge runs through nothing of the wall past the
    // tolerance, and the union, the intersection and the difference are made, sound (an
    // edge from a face's boundary out of it is refused only where it crosses the face's
    // boundary clearly, `pave.crossesInPlane`; refused `below_feature_size` by fe's first
    // rule, 22 cases). Each (inner, outer, offset) of `BA_ALONG`, at each zone
    for (zones()) |ratio| for (BA_ALONG) |c| {
        const x = xsectOf(ratio);
        var a = try lSlab(ZONE);
        defer a.deinit();
        var b = try tiltedBox(ZONE * ratio, .{ -1, -3, c[0] * x }, .{ 7, 2 - c[2] * x, 1 }, .{ 3, 2, c[0] * x }, vec.Y3, (c[0] - c[1]) * x / 3);
        defer b.deinit();
        var results: [3]Body = undefined;
        var made: usize = 0;
        defer for (results[0..made]) |*r| r.deinit();
        errdefer std.debug.print("zone ×{d}, {d} tolerances over the inner corner, {d} over the outer, edge {d} tolerances in\n", .{ ratio, c[0], c[1], c[2] });
        try testing.expectEqual(Outcome.made, try step(&a, &b, false, REACH, std.hash.Wyhash.hash(@bitCast(ratio), std.mem.asBytes(&c)), &results, &made));
    };
}

test "edge matrix: a plate resting on a slab's edge, near its top over a strip from there, is made at any height over the top's corner past the tolerance, and an operand past twice it, as a level plate is (find ld)" {
    // The height of one plane over another is least over their overlap at a corner of it: where the
    // two come within the tolerance of each other over a part and not the rest, a corner of the one
    // or two of their edges do, and the solids touch there. So the strip is a hinge's, whose length
    // hangs on the slope alone, and no rule tells one strip from another; how near what does not
    // touch may be is the features' own rule
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const x = xsectOf(1);
    var slab = try lSlab(ZONE);
    defer slab.deinit();
    var beside = try tiltedBox(ZONE, .{ 20, 20, 20 }, .{ 21, 21, 21 }, vec.ZERO3, vec.Z3, 0);
    defer beside.deinit();
    for (RESTING) |inner| for ([_]?f64{null} ++ [_]?f64{ RESTING_ON[0], RESTING_ON[1], RESTING_ON[2] }) |on| {
        // Level where it rests on nothing
        var plate = try tiltedBox(ZONE, .{ -1, -3, inner * x }, .{ 7, 3, 1 }, .{ 3, 2, inner * x }, vec.Y3, if (on) |outer| (inner - outer) * x / 3 else 0);
        defer plate.deinit();
        const apart = try helpers.volume(&slab) + try helpers.volume(&plate);
        for (test_moves.MOVES) |move| {
            errdefer std.debug.print("{d} tolerances over the corner, {any} over the edge, {s}\n", .{ inner, on, move.name });
            var a = try transform.transform(allocator, &slab, &move.affine, .{}, &diag);
            defer a.deinit();
            var b = try transform.transform(allocator, &plate, &move.affine, .{}, &diag);
            defer b.deinit();
            var c = try transform.transform(allocator, &beside, &move.affine, .{}, &diag);
            defer c.deinit();
            for ([2][2]*const Body{ .{ &a, &b }, .{ &b, &a } }) |operands| {
                var united = try helpers.sound(operands[0], operands[1], .@"union");
                defer united.deinit();
                try testing.expectEqual(2, united.counts().shells);
                try testing.expectApproxEqAbs(apart, try helpers.volume(&united), 100 * x);
                diag.clear();
                if (pipeline.boolean(allocator, &united, &c, .@"union", .{}, &diag, null)) |made| {
                    var next = made;
                    next.deinit();
                    try testing.expect(inner > 2);
                } else |err| {
                    try testing.expectEqual(error.Degenerate, err);
                    try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
                    try testing.expect(inner < 2);
                }
            }
        }
    };
}

/// The L-shaped slab of find ba: its top at z = 0, (0, 0)–(6, 4) less the notch (3, 2)–(6, 4).
fn lSlab(zone: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outline = try primitives.polygon(talloc.allocator(), Tolerance.fromZone(zone), &.{ .{ 0, 0 }, .{ 6, 0 }, .{ 6, 2 }, .{ 3, 2 }, .{ 3, 4 }, .{ 0, 4 } }, &diag);
    defer outline.deinit();
    var raised = try sweep.extrude(talloc.allocator(), &outline, .{ 0, 0, 1 }, .{}, &diag);
    defer raised.deinit();
    return helpers.moved(&raised, .{ 0, 0, -1 });
}

test "edge matrix: two solids touching along a line, a face turned about that line" {
    talloc.begin();
    defer talloc.end();
    // Two boxes touching along x = y = 1 (one body, two solids, an edge of each there)
    // and a box whose face is turned by φ about that line and moved d tolerances off it:
    // along a box's face, into either box's wedge, across the gaps between them (find bb,
    // the seams reading one solid's wedge where the operand's material is both's)
    var tally: Tally = .{ .family = "solids touching along a line" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (pick(&TURNS, &FAST_TURNS)) |phi| for (signedLadder(&buffer)) |d| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, turned {d}, {d} tolerances off the line", .{ ratio, phi, d }), touchingPair(ZONE), turnedCutter(ZONE * ratio, phi, d * x), false);
    };
    try tally.finish();
}

/// A box whose top-in-y face lies on y = 1 + `off` from x = -2 to 4, z -0.5..2.5 (past the
/// line's ends, so that a union joining the boxes leaves them touching nowhere else, no
/// pinch to refuse first), turned by `phi` about the line x = y = 1.
pub fn turnedCutter(zone: f64, phi: f64, off: f64) !Body {
    var b = try helpers.boxAt(Tolerance.fromZone(zone), .{ -2, -0.5 + off, -0.5 }, .{ 4, 1 + off, 2.5 });
    if (phi == 0) return b;
    defer b.deinit();
    return helpers.turned(&b, .{ 1, 1, 0 }, vec.Z3, phi);
}

test "edge matrix: a narrow face tilted past the angle, within reach of a face across its width" {
    talloc.begin();
    defer talloc.end();
    // A prism along x whose top is w tolerances wide, tilted by θ past the angular
    // tolerance, its low edge d tolerances over a box's top: by distance the narrow top is
    // in the box's plane, by angle it is not (step 2's inventory: classify asks one plane
    // by the angle where the paves decided it by distance)
    var tally: Tally = .{ .family = "narrow face past the angle" };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    for (zones()) |ratio| for (pick(&NARROW, &FAST_NARROW)) |w| for (pick(&TILTS, &FAST_TILTS)) |tilt| for (signedLadder(&buffer)) |d| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances wide, tilted {d}, {d} tolerances over", .{ ratio, w, tilt, d }), narrowPrism(ZONE, w * x, tilt, d * x), helpers.boxAt(Tolerance.fromZone(ZONE * ratio), .{ -1, -1, -1 }, .{ 3, 1, 0 }), false);
    };
    try tally.finish();
}

/// A prism from x = 0 to 2 whose top is `width` wide, rising across y at `tilt` from its
/// low edge `over` above z = 0, its sides falling 1 to a base wider by 0.5 each side.
fn narrowPrism(zone: f64, width: f64, tilt: f64, over: f64) !Body {
    const top_y = width * @cos(tilt);
    const top_z = over + width * @sin(tilt);
    var points: [8]Vec3 = undefined;
    for ([_]f64{ 0, 2 }, 0..) |px, i| {
        points[4 * i + 0] = .{ px, 0, over };
        points[4 * i + 1] = .{ px, top_y, top_z };
        points[4 * i + 2] = .{ px, top_y + 0.5, over - 1 };
        points[4 * i + 3] = .{ px, -0.5, over - 1 };
    }
    return hullOf(zone, &points);
}

test "edge matrix: two boxes side by side, one's top a step over the other's and tilted" {
    // Two boxes side by side s tolerances apart (or into each other), the second's top t
    // tolerances over the first's and turned about x: the union's tops one face where the
    // paves took them in one plane, which simplify decides again on the result (step 2's
    // inventory: sameDomain)
    var tally: Tally = .{ .family = "tops side by side" };
    for (zones()) |ratio| for (pick(&SIDE_GAPS, &FAST_SIDE_GAPS)) |s| for (pick(&TOP_STEPS, &FAST_TOP_STEPS)) |t| for (angles()) |angle| {
        const x = xsectOf(ratio);
        var name: [160]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {d} tolerances apart, top {d} tolerances over, {e} rad", .{ ratio, s, t, angle }), helpers.boxAt(Tolerance.fromZone(ZONE), .{ 0, 0, 0 }, .{ 2, 2, 1 }), tiltedBox(ZONE * ratio, .{ 2 + s * x, 0, 0 }, .{ 4, 2, 1 + t * x }, .{ 3, 1, 1 + t * x }, vec.X3, angle), false);
    };
    try tally.finish();
}

test "edge matrix: a hull's top shallow to a plate's top, its corners about the plate's top" {
    talloc.begin();
    defer talloc.end();
    // The solids fuzzer's hull turned about y, its top's corners on the line x = 2 lifted d
    // tolerances over a plate's top (under it when negative), 0.028 inside the plate's side
    // at the tolerance turn or s tolerances inside it: the two tops parallel within the angular
    // tolerance and not in one plane meet along the corners' line, the planes' own line
    // somewhere beside it; past the angle, along their own (find bl: the seam there passed
    // over as parallel, a ray's sample either side of the top)
    var tally: Tally = .{ .family = "top shallow to a top", .reach = PLATE_REACH };
    var buffer: [2 * DISTANCES.len]f64 = undefined;
    const x = xsectOf(10);
    for (pick(&SHALLOW_TURNS, &FAST_SHALLOW_TURNS)) |turn| for ([_]f64{ 1, -1 }) |sign| for (if (FULL) signedLadder(&buffer) else &FAST_SHALLOW_OVER) |d| for (both()) |mirrored| for (if (FULL) &SHALLOW_INSIDE else &FAST_SHALLOW_INSIDE) |inside| {
        if (!FULL and sign < 0) continue;
        var buffer_name: [200]u8 = undefined;
        var name: std.Io.Writer = .fixed(&buffer_name);
        try name.print("turned {e}, corners {d} tolerances over{s}", .{ sign * turn, d, if (mirrored) ", mirrored" else "" });
        if (inside) |s| try name.print(", {d} tolerances inside the plate's side", .{s});
        try run(&tally, name.buffered(), shallowHull(sign * turn, d * x, mirrored, if (inside) |s| s * x else null), drawn.shallowPlate(), false);
    };
    try tally.finish();
}

/// Find bl's hull turned by `turn` about y through the fuzzer's grid middle, its top's
/// corners on the line x = 2 (which the turn lowers by 2 (1 − cos) and takes 2 sin along
/// x) `over` above z = 4, the plate's top, and `inside` past x = 2, the plate's side (as
/// the fuzzer nudged them when null). Mirrored in y or not.
fn shallowHull(turn: f64, over: f64, mirrored: bool, inside: ?f64) !Body {
    var points = drawn.SHALLOW_HULL;
    if (mirrored) for (&points) |*p| {
        p[1] = 3 - p[1];
    };
    return drawn.fuzzHullPlaced(&points, vec.Y3, turn, null, .{ 0, 0.5, 0 }, .{ if (inside) |s| s - 2 * @sin(turn) else 2e-5, 0, over + 2 * (1 - @cos(turn)) });
}

/// A slab whose edge lies off its top's plane: how far in tolerances, the turn of the
/// plate that cut it, mirrored in y or not.
const Slab = struct {
    lip: f64,
    turn: f64,
    mirrored: bool,

    /// The tolerance of the slab and of what meets it.
    const X = Tolerance.fromZone(LIP_ZONE).xsect;

    /// One case: the slab and `shape` against it, named by `what`.
    fn run(self: Slab, tally: *Tally, shape: drawn.LipShape, comptime what: []const u8, args: anytype) !void {
        var buffer: [240]u8 = undefined;
        var name: std.Io.Writer = .fixed(&buffer);
        try name.print("edge {d} tolerances over, cut at {e}{s}: ", .{ self.lip, self.turn, if (self.mirrored) ", mirrored" else "" });
        try name.print(what, args);
        try matrixRun(tally, name.buffered(), drawn.lippedSlabTurned(self.lip * X, self.turn, self.mirrored), drawn.lipOperand(shape, self.lip * X, self.mirrored), false);
    }
};

const matrixRun = run;

/// Every slab of the tier, each first cut from its hull as a case of its own (`tally`'s:
/// the hull and the plate under the oracle, where a slab only failing to be made would
/// count as not built), into `buffer`.
fn slabs(tally: *Tally, buffer: *[LIPS.len * LIP_TURNS.len * BOTH.len]Slab) ![]const Slab {
    var n: usize = 0;
    for (pick(&LIPS, &FAST_LIPS)) |lip| for (pick(&LIP_TURNS, &FAST_LIP_TURNS)) |turn| for (both()) |mirrored| {
        buffer[n] = .{ .lip = lip, .turn = turn, .mirrored = mirrored };
        n += 1;
        var name: [200]u8 = undefined;
        try run(tally, try std.fmt.bufPrint(&name, "edge {d} tolerances over, cut at {e}{s}: the hull under the plate", .{ lip, turn, if (mirrored) ", mirrored" else "" }), drawn.lippedHull(mirrored), drawn.lipCutter(lip * Slab.X, turn), false);
    };
    return buffer[0..n];
}

/// The heights in tolerances over a plane of the faces met with a slab whose edge is
/// `lip` over that plane: `LIP_LIFTS`, and `LIP_OVER_EDGE` over the edge, each once.
fn lipLifts(lip: f64, buffer: *[LIP_LIFTS.len + LIP_OVER_EDGE.len]f64) []const f64 {
    var n: usize = 0;
    for (pick(&LIP_LIFTS, &FAST_LIP_LIFTS)) |l| {
        buffer[n] = l;
        n += 1;
    }
    over: for (pick(&LIP_OVER_EDGE, &FAST_LIP_OVER_EDGE)) |l| {
        for (buffer[0..n]) |had| if (@abs(had - (lip + l)) < 1e-9) continue :over;
        buffer[n] = lip + l;
        n += 1;
    }
    return buffer[0..n];
}

test "edge matrix: a box on the top of a slab whose edge lies off the top's plane" {
    talloc.begin();
    defer talloc.end();
    // A slab cut from a hull by a plate whose top came within the tolerance of one of the
    // hull's edges: the edge kept on its own line (D28), l tolerances off the top's plane.
    // A box over the whole top, inside it clear of the edge, or across the edge (its sides
    // crossing it, no corner of the slab under it), its bottom h tolerances over the
    // plane: in the top's plane, on the edge and past the plane (parallel faces that share
    // only the edge: finds bn and the hinge window), or clear of both
    var tally: Tally = .{ .family = "box on a top with an edge off its plane" };
    var slab_buffer: [LIPS.len * LIP_TURNS.len * BOTH.len]Slab = undefined;
    var lift_buffer: [LIP_LIFTS.len + LIP_OVER_EDGE.len]f64 = undefined;
    const feet = [_]struct { name: []const u8, foot: [2][2]f64 }{ .{ .name = "across the edge", .foot = drawn.FOOT_ACROSS }, .{ .name = "over the top", .foot = drawn.FOOT_COVER }, .{ .name = "inside the top", .foot = drawn.FOOT_INSIDE } };
    for (try slabs(&tally, &slab_buffer)) |slab| for (if (FULL) &feet else feet[0..1]) |foot| for (lipLifts(slab.lip, &lift_buffer)) |h| {
        try slab.run(&tally, .{ .on_top = .{ .foot = foot.foot, .lift = h * Slab.X } }, "a box {s}, its bottom {d} tolerances over the plane", .{ foot.name, h });
    };
    try tally.finish();
}

test "edge matrix: a box through, along or at the end of a slab's edge that lies off its top's plane" {
    talloc.begin();
    defer talloc.end();
    // The same slabs and a box through the top (a side along the edge or an upright edge
    // through it, o tolerances inside it or outside, the box either side), a box's bottom
    // edge along the edge h tolerances over it, a box's corner at the edge's end, and a
    // wedge's edge down onto the edge or against it from beside: edge–edge and
    // vertex–edge against the edge's own line, a section along the top's boundary
    // (the targeted review's lead 1: `pave.alongBoundary`, `in_face.placeWithin`)
    var tally: Tally = .{ .family = "box at an edge off its top's plane" };
    var slab_buffer: [LIPS.len * LIP_TURNS.len * BOTH.len]Slab = undefined;
    const z = drawn.LIP_Z;
    const x = Slab.X;
    for (try slabs(&tally, &slab_buffer)) |slab| {
        for (pick(&LIP_ACROSS, &FAST_LIP_ACROSS)) |o| for (both()) |outside| {
            const lo: f64 = if (outside) o * x - 1 else o * x;
            const side: []const u8 = if (outside) "outside" else "inside";
            try slab.run(&tally, .{ .by_edge = .{ .{ -0.5, lo, 1.5 }, .{ 0.5, lo + 1, 3 } } }, "a box through the top {s}, its side {d} tolerances in from the edge", .{ side, o });
            if (FULL) try slab.run(&tally, .{ .by_edge = .{ .{ 0, lo, 1.5 }, .{ 1, lo + 1, 3 } } }, "a box through the top {s}, its upright edge {d} tolerances in from the edge", .{ side, o });
        };
        if (!FULL) continue;
        for (LIP_ACROSS) |o| for (BOTH) |outside| for (LIP_OVER_EDGE) |h| {
            const lo: f64 = if (outside) o * x - 1 else o * x;
            try slab.run(&tally, .{ .by_edge = .{ .{ -0.5, lo, z + h * x }, .{ 0.5, lo + 1, 3 } } }, "a box {s}, its bottom edge {d} tolerances in from the edge and {d} over it", .{ if (outside) "outside" else "inside", o, h });
        };
        try slab.run(&tally, .{ .box = .{ .{ 1, -1, 1.5 }, .{ 2, 1.5, 3 } } }, "a box through the top across the edge", .{});
        for (LIP_FROM_END) |o| {
            try slab.run(&tally, .{ .by_end = .{ .{ -1, -1, 1.5 }, .{ o * x, o * x, 3 } } }, "a box through the slab, its upright edge {d} tolerances past the edge's end", .{o});
            for (LIP_OVER_EDGE) |h| {
                try slab.run(&tally, .{ .by_end = .{ .{ -1, -1, z + h * x }, .{ o * x, o * x, 3 } } }, "a box beside the slab, its corner {d} tolerances past the edge's end and {d} over it", .{ o, h });
                try slab.run(&tally, .{ .by_end = .{ .{ o * x, o * x, z + h * x }, .{ 1, 1, 3 } } }, "a box over the top, its corner {d} tolerances past the edge's end and {d} over it", .{ o, h });
            }
        }
        for (LIP_ACROSS) |h| try slab.run(&tally, .{ .wedge = drawn.wedgeOver(h * x) }, "a wedge's edge {d} tolerances over the edge", .{h});
        for (LIP_FROM_END) |o| {
            const d = o * x;
            try slab.run(&tally, .{ .wedge = .{ .{ -0.5, d, z }, .{ 0.5, d, z }, .{ -0.5, d - 0.5, z + 0.3 }, .{ 0.5, d - 0.5, z + 0.3 }, .{ -0.5, d - 0.5, z - 0.3 }, .{ 0.5, d - 0.5, z - 0.3 } } }, "a wedge's edge against the edge from beside, {d} tolerances in", .{o});
        }
    }
    try tally.finish();
}

test "edge matrix: a box against the one corner of a slab's bottom that lies off the bottom's plane" {
    talloc.begin();
    defer talloc.end();
    // The same slabs' bottoms, one corner of each l tolerances off the bottom's plane: a
    // box under the whole bottom, or with a corner of its own at that corner under the
    // slab or beside it, its top h tolerances over the plane (into the slab); and a box
    // through the bottom there, an upright edge o tolerances from the corner (vertex–face
    // and vertex–vertex with a single corner off its plane, `pave.blocksInside`)
    var tally: Tally = .{ .family = "box at a corner off its bottom's plane" };
    var slab_buffer: [LIPS.len * LIP_TURNS.len * BOTH.len]Slab = undefined;
    var lift_buffer: [LIP_LIFTS.len + LIP_OVER_EDGE.len]f64 = undefined;
    const c = drawn.BOTTOM_CORNER;
    const feet = [_]struct { name: []const u8, foot: [2][2]f64 }{ .{ .name = "under the whole bottom", .foot = drawn.FOOT_COVER }, .{ .name = "under the slab, a corner at the corner", .foot = .{ .{ c[0], c[1] - 1 }, .{ c[0] + 1, c[1] } } }, .{ .name = "beside the slab, a corner at the corner", .foot = .{ .{ c[0] - 1, c[1] }, .{ c[0], c[1] + 1 } } } };
    for (try slabs(&tally, &slab_buffer)) |slab| {
        for (if (FULL) &feet else feet[0..1]) |foot| for (lipLifts(slab.lip, &lift_buffer)) |h| {
            try slab.run(&tally, .{ .under = .{ .foot = foot.foot, .lift = h * Slab.X } }, "a box {s}, its top {d} tolerances over the plane", .{ foot.name, h });
        };
        if (!FULL) continue;
        for (LIP_ACROSS) |o| {
            const d = o * Slab.X;
            try slab.run(&tally, .{ .box = .{ .{ c[0] + d, c[1] - 1, 0 }, .{ c[0] + 1, c[1] + d, 1.5 } } }, "a box through the bottom under the slab, its upright edge {d} tolerances from the corner", .{o});
            try slab.run(&tally, .{ .box = .{ .{ c[0] - 1, c[1] + d, 0 }, .{ c[0] + d, c[1] + 1, 1.5 } } }, "a box through the bottom beside the slab, its upright edge {d} tolerances from the corner", .{o});
        }
    }
    try tally.finish();
}

test "edge matrix: a prism's ridge in a face, its face beside shallow to that face" {
    talloc.begin();
    defer talloc.end();
    // A prism whose ridge lies along z in the face y = 0 of a plate, of a box whose edge
    // runs along the ridge (under the shallow face) or of a box beside it, lifted l
    // tolerances off that face, its face from the ridge turned by θ from the plate's:
    // rising from it (the solids touch along the ridge) or dipping into it, within the
    // angular tolerance (parallel by angle, hinged at the ridge) or past it. A wedge, a
    // block notched down to the ridge (a concave edge there), and a wedge whose shallow
    // face is a strip 1e-3 wide, in the plate's plane by its far edge's distance or not
    // (the targeted review's lead 2: `classify.wedgeSide` takes "in one plane" from the
    // angle, `pipeline.pairByWedges` orders the faces about the ridge)
    var tally: Tally = .{ .family = "ridge in a face, shallow to it" };
    const others = [_]struct { name: []const u8, lo: Vec3, hi: Vec3 }{ .{ .name = "a plate", .lo = .{ -5, -2, -1 }, .hi = .{ 5, 0, 3 } }, .{ .name = "a box under the shallow face", .lo = .{ 0, -2, -1 }, .hi = .{ 5, 0, 3 } }, .{ .name = "a box beside the ridge", .lo = .{ -5, -2, -1 }, .hi = .{ 0, 0, 3 } } };
    const prisms = [_]struct { name: []const u8, profile: []const vec.Vec2, turns: []const f64 }{ .{ .name = "wedge", .profile = &drawn.RIDGE_WEDGE, .turns = pick(&RIDGE_TURNS, &FAST_RIDGE_TURNS) }, .{ .name = "notched block", .profile = &drawn.RIDGE_NOTCHED, .turns = pick(&RIDGE_TURNS, &FAST_RIDGE_TURNS) }, .{ .name = "strip", .profile = &drawn.RIDGE_STRIPPED, .turns = pick(&STRIP_TURNS, &FAST_STRIP_TURNS) } };
    for (zones()) |ratio| for (if (FULL) &others else others[0..1]) |other| for (if (FULL) &prisms else prisms[0..1]) |prism| for (prism.turns) |turn| for ([_]f64{ 1, -1 }) |sign| for (pick(&RIDGE_LIFTS, &FAST_RIDGE_LIFTS)) |l| for (both()) |mirrored| {
        const x = xsectOf(ratio);
        var name: [240]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, {s}, a {s} turned {e}, its ridge {d} tolerances off{s}", .{ ratio, other.name, prism.name, sign * turn, l, if (mirrored) ", mirrored" else "" }), helpers.boxAt(Tolerance.fromZone(ZONE * ratio), other.lo, other.hi), drawn.ridgePrism(prism.profile, sign * turn, if (mirrored) vec.X3 else null, l * x), false);
    };
    try tally.finish();
}

test "edge matrix: two wedges ridge to ridge, their facing faces shallow to each other" {
    talloc.begin();
    defer talloc.end();
    // A wedge under y = 0 and one over it, their ridges along z, the upper lifted l
    // tolerances, each turned about its ridge: the facing faces apart with a gap between
    // (touching along the ridge), in one plane, or crossing, within the angular tolerance
    // of each other or past it (lead 2: both faces of an edge parallel by angle)
    var tally: Tally = .{ .family = "wedges ridge to ridge" };
    const x = xsectOf(1);
    for (pick(&RIDGE_PAIR_TURNS, &FAST_RIDGE_PAIR_TURNS)) |under| for (pick(&RIDGE_PAIR_TURNS, &FAST_RIDGE_PAIR_TURNS)) |over| for (pick(&RIDGE_LIFTS, &FAST_RIDGE_LIFTS)) |l| {
        var name: [200]u8 = undefined;
        try run(&tally, try std.fmt.bufPrint(&name, "the lower turned {e}, the upper {e}, {d} tolerances over", .{ under, over, l }), drawn.ridgePrism(&drawn.RIDGE_WEDGE_UNDER, under, null, 0), drawn.ridgePrism(&drawn.RIDGE_WEDGE, over, null, l * x), false);
    };
    try tally.finish();
}

test "edge matrix: a keel in a face, both its faces shallow to that face" {
    talloc.begin();
    defer talloc.end();
    // A prism whose two lower faces meet at a ridge in a plate's face y = 0, lifted l
    // tolerances, each rising from the plate's or dipping into it by its own turn: both
    // faces of the edge parallel to the plate's by angle, or one, or neither (lead 2:
    // `classify.wedgeSide` with both faces "in the fragment's plane")
    var tally: Tally = .{ .family = "keel in a face" };
    for (zones()) |ratio| for (pick(&RIDGE_PAIR_TURNS, &FAST_RIDGE_PAIR_TURNS)) |left| for (pick(&RIDGE_PAIR_TURNS, &FAST_RIDGE_PAIR_TURNS)) |right| for (pick(&RIDGE_LIFTS, &FAST_RIDGE_LIFTS)) |l| {
        // Level on either side the ridge is no corner of the profile
        if (left == 0 or right == 0) continue;
        const x = xsectOf(ratio);
        var name: [200]u8 = undefined;
        const profile = [_]vec.Vec2{ .{ 0, 0 }, .{ 3, 3 * @tan(right) }, .{ 3, 1 }, .{ -3, 1 }, .{ -3, 3 * @tan(left) } };
        try run(&tally, try std.fmt.bufPrint(&name, "zone ×{d}, left {e}, right {e}, {d} tolerances over", .{ ratio, left, right, l }), helpers.boxAt(Tolerance.fromZone(ZONE * ratio), .{ -5, -2, -1 }, .{ 5, 0, 3 }), drawn.ridgePrism(&profile, 0, null, l * x), false);
    };
    try tally.finish();
}

test "edge matrix: a plate joined to a thin wall, its side inside the wall, met by a hull" {
    talloc.begin();
    defer talloc.end();
    // The solids fuzzer's wall g tolerances thick (a box less a cavity) and a plate through
    // the cavity whose side lies p tolerances from the wall's middle plane: inside the
    // wall, in its outer face's plane, or past it. The two under the oracle, then their
    // union met by a hull nudged along x and z (find bp: the plate's side half a tolerance
    // inside the outer face of a wall 3 thick, 2.5 from the cavity's; a fragment of the
    // hull's with seams on both sides)
    var tally: Tally = .{ .family = "plate joined to a thin wall", .reach = PLATE_REACH };
    const x = Tolerance.fromZone(WALL_ZONE).xsect;
    for (pick(&WALL_GAPS, &FAST_WALL_GAPS)) |g| for (pick(&WALL_PLATE_SIDES, &FAST_WALL_PLATE_SIDES)) |p| for (both()) |mirrored| {
        var name: [240]u8 = undefined;
        const flipped: []const u8 = if (mirrored) ", mirrored" else "";
        try run(&tally, try std.fmt.bufPrint(&name, "wall {d} tolerances, plate's side {d} from its middle{s}: the plate and the wall", .{ g, p, flipped }), wallPlate(p * x, mirrored), thinWall(g * x, mirrored), false);
        for (pick(&WALL_HULL_ALONG, &FAST_WALL_HULL_ALONG)) |along| for (pick(&WALL_HULL_UP, &FAST_WALL_HULL_UP)) |up| {
            try run(&tally, try std.fmt.bufPrint(&name, "wall {d} tolerances, plate's side {d} from its middle{s}: a hull nudged {d} along and {d} up", .{ g, p, flipped, along, up }), plateOnWall(g * x, p * x, mirrored), wallHull(along * x, up * x, mirrored), false);
        };
    };
    try tally.finish();
}

/// Find bp's wall, `gap` thick about the plane x = `WALL_AT` (the fuzzer's
/// `fuzz_test.GapShape`, nudged as bp's), mirrored in y about the wall's middle or not.
fn thinWall(gap: f64, mirrored: bool) !Body {
    const t = Tolerance.fromZone(WALL_ZONE);
    var outer = try helpers.boxAt(t, .{ WALL_AT - WALL_DEPTH - WALL_INSET, 1, 1 }, .{ WALL_AT + gap / 2, 4, 4 });
    defer outer.deinit();
    var cavity = try helpers.boxAt(t, .{ WALL_AT - WALL_DEPTH, 1 + WALL_INSET, 1 + WALL_INSET }, .{ WALL_AT - gap / 2, 4 - WALL_INSET, 4 - WALL_INSET });
    defer cavity.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var wall = try pipeline.boolean(talloc.allocator(), &outer, &cavity, .difference, .{}, &diag, null);
    defer wall.deinit();
    return helpers.moved(&wall, .{ 0, 0, if (mirrored) 5e-5 else -5e-5 });
}

/// Find bp's plate, its side `side` past the plane x = `WALL_AT`, placed as the fuzzer
/// placed it; mirrored in y about the wall's middle (y = 2.5) or not.
fn wallPlate(side: f64, mirrored: bool) !Body {
    return helpers.fuzzPlaced(Tolerance.fromZone(WALL_ZONE), .{ 50, 100, 1 }, .{ -48, if (mirrored) -97 else 2, 1 }, vec.Z3, 0, .{ 0, 0, 0.5 }, .{ side, if (mirrored) -5e-5 else 5e-5, 0 });
}

/// The union of that plate and that wall, the first operand of find bp's failing step.
pub fn plateOnWall(gap: f64, side: f64, mirrored: bool) !Body {
    var plate = try wallPlate(side, mirrored);
    defer plate.deinit();
    var wall = try thinWall(gap, mirrored);
    defer wall.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), &plate, &wall, .@"union", .{}, &diag, null);
}

/// Find bp's hull, nudged by `along` in x and `up` in z, mirrored as the wall is.
pub fn wallHull(along: f64, up: f64, mirrored: bool) !Body {
    var points = WALL_HULL;
    if (mirrored) for (&points) |*p| {
        p[1] = 5 - p[1];
    };
    return drawn.fuzzHullPlaced(&points, vec.Z3, 0, null, .{ 0, if (mirrored) 1 else -1, 0 }, .{ along, 0, up });
}

test "edge matrix: a common block tied between operands of different zones, the tops a ladder apart" {
    talloc.begin();
    defer talloc.end();
    // Find by's box and the hull turned over it (`drawn.tieSolids`): both tops and both sides
    // one plane each, so the slab the hull cuts off the box's side has its top edge a common
    // block of an edge of each, a region of both on either side, a tie the finer zone breaks
    // (1ade5090) and the faces' planes follow (66da2fa1). The tops d tolerances apart, at
    // each zone pair, in every quarter turn, mirrored or not
    var tally: Tally = .{ .family = "common block tied between zones" };
    for (if (FULL) &TIE_ZONE_PAIRS else FAST_TIE_ZONE_PAIRS) |pair| for (distances()) |d| for (if (FULL) &TIE_QUARTERS else &FAST_TIE_QUARTERS) |quarter| for (both()) |mirrored| {
        const x = Tolerance.merge(Tolerance.fromZone(pair[0]), Tolerance.fromZone(pair[1])).xsect;
        var name: [160]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "zones {e} and {e}, tops {d} tolerances apart, {d} quarter turns{s}", .{ pair[0], pair[1], d, quarter, if (mirrored) ", mirrored" else "" });
        const solids = drawn.tieSolids(pair, TIE_BOX_TOP_UNDER + d * x, quarter, mirrored) catch |err| {
            if (err == error.OutOfMemory) return err;
            try tally.notBuilt(label, 1);
            continue;
        };
        try run(&tally, label, solids[0], solids[1], false);
    };
    try tally.finish();
}

test "edge matrix: a plate's edge along a hull's sloped face, at the tolerance to rounding" {
    // Find bx's box joined with a plate (zone 1e-4) and the hull whose 45° face the plate's
    // edge runs along (`drawn.slopeOperands`), the hull lifted so the edge lies from within
    // the intersection tolerance under the face to past it (`drawn.SLOPE_LIFTS`), all three
    // turned by `drawn.SLOPE_TURNS`: the edge's gap holds its height's rounding (f493e184)
    var tally: Tally = .{ .family = "edge along a sloped face", .reach = PLATE_REACH };
    for (pick(&drawn.SLOPE_LIFTS, &FAST_SLOPE_LIFTS)) |lift| for (if (FULL) &drawn.SLOPE_TURNS else drawn.SLOPE_TURNS[0..1], 0..) |turn, t| {
        var name: [120]u8 = undefined;
        const label = try std.fmt.bufPrint(&name, "the hull lifted {e}, turn {d}", .{ lift, t });
        const operands = drawn.slopeOperands(lift, turn) catch |err| {
            if (err == error.OutOfMemory) return err;
            try tally.notBuilt(label, 1);
            continue;
        };
        try run(&tally, label, operands[0], operands[1], false);
    };
    try tally.finish();
}

test "edge matrix: a chain's edge joined on a line off its end, met by a corner or a ridge off the line or the segment" {
    talloc.begin();
    defer talloc.end();
    // Finds gm and gl: a first step joins an edge on a line h off its far end
    // (`offEndFirst`: a model's line known everywhere or a section's known between its
    // ends, its piece short or long, and the line in the top's plane or h off it), and a
    // tetrahedron's corner or a wedge's ridge meets the edge in that end's strip or clear
    // of it, from the segment between the edge's ends toward the line: off both, within
    // reach of one and not the other, at either's reach. gm's corner lay within reach of
    // the line and past the segment's (NotValid until 7f7e766e); gl's model line was
    // taken as known along its short piece alone (32edc33d). The cases that fail are left
    // out until their fix (`OFF_END_LEFT_OUT`)
    var tally: Tally = .{ .family = "edge joined on a line off its end" };
    for (OFF_END_STEPS) |config| for (if (FULL) &OFF_END_HEIGHTS else &FAST_OFF_END_HEIGHTS) |height| {
        try offEndRun(&tally, config, height, .line, if (FULL) &OFF_END_ALONG else FAST_OFF_END_ALONG, if (FULL) &OFF_END_MEETS else &FAST_OFF_END_MEETS, if (FULL) &OFF_END_ATS else &FAST_OFF_END_ATS);
    };
    try tally.finish();
}

test "edge matrix: a ridge or a corner by the end of a chain's edge's line, nearest it before, at or past the end's foot" {
    talloc.begin();
    defer talloc.end();
    // The off-end family about the line's end (`LINE_END_ALONG`, `SEGMENT_END_ALONG`), the
    // two readings 65cb6c63 left with no case: edge–edge leaves apart a ridge nearest the
    // line past its end and within reach of the line's end, where vertex–edge and the
    // strip put a point on the edge; and the strip reads a crossing whose foot falls past
    // the segment's end by rounding by the line alone
    var tally: Tally = .{ .family = "a ridge or a corner by an edge's line's end" };
    for (LINE_END_STEPS) |config| for (if (FULL) &LINE_END_HEIGHTS else &FAST_LINE_END_HEIGHTS) |height| {
        if (!FULL and config.cut) continue;
        try offEndRun(&tally, config, height, .line, if (FULL) &LINE_END_ALONG else &FAST_LINE_END_ALONG, if (FULL) &LINE_END_MEETS else &FAST_LINE_END_MEETS, if (FULL) &LINE_END_ATS else &FAST_LINE_END_ATS);
        try offEndRun(&tally, config, height, .segment, if (FULL) &SEGMENT_END_ALONG else SEGMENT_END_ALONG[1..2], if (FULL) &LINE_END_MEETS else &FAST_LINE_END_MEETS, if (FULL) &LINE_END_ATS else &FAST_LINE_END_ATS);
    };
    try tally.finish();
}

test "Off-end edges: a ridge at a shallow angle within reach of a chain's edge's line and beyond or within the segment's, half along it, made or refused alike mirrored, swapped and moved" {
    // The off-end family's cases 3 and 4 (a6e9ba4f): a wedge's ridge at 0.3 rad to the
    // edge, 2.24e-5 from the segment between its ends and 1e-5 from its line, met it by
    // the line alone. Edge–edge read the segments alone and passed it, vertex–edge put the
    // ridge's crossing of the front on the edge by its line, and edge–face crossed the
    // edge with the wedge's two faces beside it: the union's edge with four coedges
    // (`edge_coedge_count`). Each case under the matrix's oracles (`run`): the three
    // operations made and sound or refused, mirrored, swapped and moved
    talloc.begin();
    defer talloc.end();
    var tally: Tally = .{ .family = "a ridge by an edge's line" };
    for (LINE_READ_STEPS) |config| for (LINE_READ_HEIGHTS) |height| {
        try offEndRun(&tally, config, height, .line, &LINE_READ_ALONG, &LINE_READ_MEETS, &LINE_READ_ATS);
    };
    try tally.finish();
}

test "Off-end strips: a ridge at a shallow angle within reach of a chain's edge's line by its far end, past the segment's reach, made or refused alike mirrored, swapped and moved" {
    // The off-end family's cases 1 and 2 (a6e9ba4f): a wedge's ridge at 0.3 rad to the
    // edge, 1.5 tolerances from its far end, at the line's reach, crossed the end's
    // upright edge 3.2e-5 under the corner and 1.5e-5 from the end of the edge's line,
    // its foot past the segment's end. Read as off the edge, the front kept a sliver
    // between the corner, that crossing and the edge's piece, whose line crossed the
    // sliver's third side: the intersection's loop wound backwards (`loop_winding`). Each
    // case under the matrix's oracles (`run`)
    talloc.begin();
    defer talloc.end();
    var tally: Tally = .{ .family = "a ridge by an edge's line at its end" };
    for (STRIP_READ_STEPS) |config| for (STRIP_READ_HEIGHTS) |height| {
        try offEndRun(&tally, config, height, .line, &STRIP_READ_ALONG, &STRIP_READ_MEETS, &STRIP_READ_ATS);
    };
    try tally.finish();
}

test "edge matrix: a chain's first step joins the front's top edge on the low top's line, off its far end" {
    // What the family above stands on (`offEndFirst`): one edge from the low top's corner
    // to the run's far end, on the low top's line, a model's or a section's known along
    // the low part's front, and the far end as far off it as the slab's bottom is off the
    // low top, either way; the top in the low top's plane, or the slab's bottom's where
    // the low part is the smaller
    talloc.begin();
    defer talloc.end();
    const x = xsectOf(1);
    for (OFF_END_STEPS) |config| for ([_]f64{ 0.9 * x, -0.9 * x }) |h| {
        errdefer std.debug.print("{s}, {e} off its end\n", .{ config.name, h });
        var first = try offEndFirst(config, h);
        defer first.deinit();
        const corner: Vec3 = .{ 0, 0, OFF_END_LOW };
        const end: Vec3 = .{ OFF_END_PLAN[0], 0, OFF_END_LOW - h };
        var found: usize = 0;
        for (first.edges.items) |e| {
            if (e.flags.tombstone or e.coedge == .none) continue;
            const ends = [2]Vec3{ first.point(e.start), first.point(e.end) };
            const forward = vec.distance(ends[0], corner) == 0 and vec.distance(ends[1], end) < OFF_END_BAND;
            const backward = vec.distance(ends[1], corner) == 0 and vec.distance(ends[0], end) < OFF_END_BAND;
            if (!forward and !backward) continue;
            found += 1;
            const line = first.geometry.curve(e.curve).line;
            try testing.expectApproxEqAbs(0, vec.distance(line.eval(line.project(corner)), corner), OFF_END_BAND);
            try testing.expectApproxEqAbs(@abs(h), vec.distance(line.eval(line.project(end)), end), OFF_END_BAND);
            if (config.cut) {
                const span = line.known orelse return error.TestExpectedSpan;
                try testing.expectApproxEqAbs(config.at, span[1] - span[0], OFF_END_BAND);
            } else try testing.expect(line.known == null);
            // The top's plane: the low top's, or the slab's bottom, h off the line
            const top = for ([2]types.CoedgeIndex{ e.coedge, first.coedge(e.coedge).partner }) |c| {
                const face = first.face(first.loop(first.coedge(c).loop).face);
                const plane = first.geometry.planes.items[face.surface.index];
                if (@abs(plane.frame.z[2]) > 0.5) break plane;
            } else return error.TestExpectedTop;
            try testing.expectApproxEqAbs(if (config.off_plane) @abs(h) else 0, @abs(top.height(corner)), OFF_END_BAND);
        }
        try testing.expectEqual(1, found);
    };
}

/// The first step of the chain: the block, its low part's prism joined to its high
/// part's (`cut`: a box less the prism over the low part from the low top up), less the
/// slab over the high part from `h` under the low top, its side in the step's plane;
/// refused when a boolean is.
fn offEndFirst(config: OffEndStep, h: f64) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var block = if (config.cut) blk: {
        var whole = try helpers.boxAt(Tolerance.fromZone(ZONE), vec.ZERO3, .{ OFF_END_PLAN[0], OFF_END_PLAN[1], OFF_END_HIGH });
        defer whole.deinit();
        var above = try offEndPrism(config, true, false, OFF_END_LOW, OFF_END_HIGH + 1);
        defer above.deinit();
        break :blk try pipeline.boolean(talloc.allocator(), &whole, &above, .difference, .{}, &diag, null);
    } else blk: {
        var lower = try offEndPrism(config, true, true, 0, OFF_END_LOW);
        defer lower.deinit();
        var upper = try offEndPrism(config, false, true, 0, OFF_END_HIGH);
        defer upper.deinit();
        break :blk try pipeline.boolean(talloc.allocator(), &lower, &upper, .@"union", .{}, &diag, null);
    };
    defer block.deinit();
    var slab = try offEndPrism(config, false, false, OFF_END_LOW - h, OFF_END_HIGH + 1);
    defer slab.deinit();
    return pipeline.boolean(talloc.allocator(), &block, &slab, .difference, .{}, &diag, null);
}

/// The prism from `z0` to `z1` over the plan's part on the step's `low` side or the
/// other: the part itself (`exact`), or a cutter past the block by 1 everywhere but along
/// the step, which it runs on past the front and past the side the step meets.
fn offEndPrism(config: OffEndStep, low: bool, exact: bool, z0: f64, z1: f64) !Body {
    const plan = [_][2]f64{ .{ 0, 0 }, .{ OFF_END_PLAN[0], 0 }, OFF_END_PLAN, .{ 0, OFF_END_PLAN[1] } };
    const from = [2]f64{ config.at, 0 };
    const along = [2]f64{ config.to[0] - from[0], config.to[1] - from[1] };
    var outline: [6][2]f64 = undefined;
    var n: usize = 0;
    if (exact) {
        outline[0] = from;
        outline[1] = config.to;
    } else {
        outline[0] = .{ from[0] - along[0] / config.to[1], -1 };
        outline[1] = .{ config.to[0] + along[0] / 4, config.to[1] + along[1] / 4 };
    }
    n = 2;
    for (plan) |q| {
        // The corner (0, 0) is on the low side, (4, 0) on the other
        const side = along[0] * (q[1] - from[1]) - along[1] * (q[0] - from[0]);
        if ((side > 0) != low) continue;
        outline[n] = if (exact) q else .{ q[0] + std.math.sign(q[0] - OFF_END_PLAN[0] / 2), q[1] + std.math.sign(q[1] - OFF_END_PLAN[1] / 2) };
        n += 1;
    }
    var points: [12]Vec3 = undefined;
    for (outline[0..n], 0..) |q, i| {
        points[2 * i] = .{ q[0], q[1], z0 };
        points[2 * i + 1] = .{ q[0], q[1], z1 };
    }
    return hullOf(ZONE, points[0 .. 2 * n]);
}

/// The cases of one first step (`offEndFirst`, the slab's bottom `height` under the low
/// top, in intersection tolerances and `OFF_END_BAND`s): each of `meets` meeting the edge
/// at each of `alongs` from its far end (its foot on the line or the segment there,
/// `feet`), at each of `ats` across it, under the matrix's oracles (`run`); every case
/// counted not built when the first step is refused.
fn offEndRun(tally: *Tally, config: OffEndStep, height: [2]f64, feet: OffEndFeet, alongs: []const [2]f64, meets: []const OffEndMeet, ats: []const OffEndAt) !void {
    const Runner = struct {
        tally: *Tally,

        pub fn notBuilt(self: @This(), label: []const u8, cases: usize) !void {
            try self.tally.notBuilt(label, cases);
        }

        pub fn case(self: @This(), label: []const u8, first: *const Body, place: OffEndPlace) !void {
            try run(self.tally, label, helpers.moved(first, vec.ZERO3), offEndMeeting(place.meet, place.point, place.inward), false);
        }
    };
    try offEndCases(Runner{ .tally = tally }, config, height, feet, alongs, meets, ats);
}

/// Where a case of `offEndCases` has the second operand meet the edge: at `point`, `into`
/// the unit way from the edge there and `inward` back along it from its far end `end`.
pub const OffEndPlace = struct { meet: OffEndMeet, point: Vec3, into: Vec3, inward: Vec3, end: Vec3 };

/// The cases `offEndRun` runs, each handed to `reader` with its name, its first step's
/// result and its place, those of `OFF_END_LEFT_OUT` left out; one call of its `notBuilt`
/// for them all when the first step is refused.
pub fn offEndCases(reader: anytype, config: OffEndStep, height: [2]f64, feet: OffEndFeet, alongs: []const [2]f64, meets: []const OffEndMeet, ats: []const OffEndAt) !void {
    const x = xsectOf(1);
    const h = height[0] * x + height[1] * OFF_END_BAND;
    var first = offEndFirst(config, h) catch |err| {
        if (err == error.OutOfMemory) return err;
        var name: [160]u8 = undefined;
        return reader.notBuilt(try std.fmt.bufPrint(&name, "{s}, {e} off its end: the first step's result not built", .{ config.name, h }), alongs.len * meets.len * ats.len);
    };
    defer first.deinit();
    // The run's far end, under the low top's line by h, and the way back along it
    const end: Vec3 = .{ OFF_END_PLAN[0], 0, OFF_END_LOW - h };
    const inward = vec.normalized(vec.sub(.{ 0, 0, OFF_END_LOW }, end)).?;
    for (alongs) |along| for (meets) |meet| {
        const a = along[0] * x + along[1];
        const foot = vec.addScaled(end, inward, a);
        // The line's offset from the segment there, and the way across the edge the
        // meeting point moves: in their plane for a corner, along the bisector of the
        // front and the top for a ridge
        const offset: Vec3 = .{ 0, 0, OFF_END_LOW - foot[2] };
        const way: Vec3 = if (meet.across == null) vec.Z3 else .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 };
        const toward = vec.dot(offset, way);
        const sign: f64 = if (toward < 0) -1 else 1;
        var last: ?f64 = null;
        for (ats) |at| {
            const s = at.xsects * x + at.bands * OFF_END_BAND + at.height * @abs(toward);
            // Points one to rounding (no height) are one case
            if (last) |l| if (@abs(s - l) < 0.5 * OFF_END_BAND) continue;
            last = s;
            if (offEndLeftOut(config, height, along, meet, at)) continue;
            // Moved square to the segment, the point keeps its foot on it
            const across = switch (feet) {
                .line => vec.scale(way, sign * s),
                .segment => vec.addScaled(vec.scale(way, sign * s), inward, -sign * s * vec.dot(way, inward)),
            };
            var name: [260]u8 = undefined;
            const label = try std.fmt.bufPrint(&name, "{s}, {e} off its end; {s} {d} along (the {t}'s foot), {s}: {d:.3} tolerances from the segment, {d:.3} from the line", .{ config.name, h, meet.name, a, feet, at.name, @abs(s) / x, @abs(s - @abs(toward)) / x });
            try reader.case(label, &first, .{ .meet = meet, .point = vec.add(foot, across), .into = vec.scale(way, sign * std.math.sign(s)), .inward = inward, .end = end });
        }
    };
}

/// Whether a case is one of `OFF_END_LEFT_OUT`.
fn offEndLeftOut(config: OffEndStep, height: [2]f64, along: [2]f64, meet: OffEndMeet, at: OffEndAt) bool {
    for (OFF_END_LEFT_OUT) |out| {
        if (std.mem.eql(u8, out.step, config.name) and std.meta.eql(out.height, height) and std.meta.eql(out.along, along) and std.mem.eql(u8, out.meet, meet.name) and std.mem.eql(u8, out.at, at.name)) return true;
    }
    return false;
}

/// The directions of the wedge meeting the edge at `angle` (`offEndMeeting`): its ridge's,
/// its body's from the ridge, and the way it opens either side.
pub const OffEndWedge = struct {
    ridge: Vec3,
    bisector: Vec3,
    open: Vec3,

    pub fn of(angle: f64, inward: Vec3) OffEndWedge {
        const bisector: Vec3 = .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 };
        const tangent: Vec3 = .{ 0, std.math.sqrt1_2, std.math.sqrt1_2 };
        const ridge = vec.add(vec.scale(inward, @cos(angle)), vec.scale(tangent, @sin(angle)));
        return .{ .ridge = ridge, .bisector = bisector, .open = vec.normalized(vec.cross(bisector, ridge)).? };
    }

    /// The unit normal of the wedge's face on side `side` (1 or -1) of its ridge.
    pub fn normal(self: *const OffEndWedge, side: f64) Vec3 {
        return vec.normalized(vec.cross(self.ridge, vec.addScaled(vec.scale(self.bisector, OFF_END_DEPTH), self.open, side * OFF_END_SPREAD))).?;
    }
};

/// The second operand meeting the edge at `point`: a tetrahedron, its corner there, its
/// body away from the edge along `meet.toward`; or a wedge, its ridge through there at
/// `meet.across` to the edge (along `inward`) and its body along the bisector of the
/// block's front and top, outside both.
pub fn offEndMeeting(meet: OffEndMeet, point: Vec3, inward: Vec3) !Body {
    if (meet.across) |angle| {
        const wedge: OffEndWedge = .of(angle, inward);
        const bisector = wedge.bisector;
        const ridge = wedge.ridge;
        const open = wedge.open;
        var points: [6]Vec3 = undefined;
        for ([_]f64{ -1, 1 }, 0..) |end, i| {
            const on = vec.addScaled(point, ridge, end * OFF_END_DEPTH);
            const far = vec.addScaled(on, bisector, OFF_END_DEPTH);
            points[3 * i] = on;
            points[3 * i + 1] = vec.addScaled(far, open, OFF_END_SPREAD);
            points[3 * i + 2] = vec.addScaled(far, open, -OFF_END_SPREAD);
        }
        return hullOf(ZONE, &points);
    }
    const toward = vec.normalized(meet.toward).?;
    const side = vec.normalized(vec.cross(toward, inward)).?;
    const base = vec.addScaled(point, toward, OFF_END_DEPTH);
    var points: [4]Vec3 = .{ point, undefined, undefined, undefined };
    for (0..3) |k| {
        const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 3;
        points[k + 1] = vec.add(base, vec.add(vec.scale(inward, OFF_END_SPREAD * @cos(turn)), vec.scale(side, OFF_END_SPREAD * @sin(turn))));
    }
    return hullOf(ZONE, &points);
}

test "edge matrix: a chain's face on a plane off its corners, met by a corner, a ridge or a face by the plane or the outline" {
    // A first step (its operands a case of their own) leaves a face on a plane h off the
    // corners at one of its edges, that edge on its own line as far off (`offPlaneFirst`:
    // a coplanar group's plane taken from the other operand, a tilted top's corners off
    // the box's plane it took, or the plane between two sides facing apart; past the
    // tolerance the tops stay apart, the corner on its own top), and a tetrahedron's
    // corner, a wedge's ridge or a box's face meets the face at its corner, on the edge,
    // in the edge's strip or inside, from the plane toward the outline: off both, within
    // reach of one and not the other, at either's reach (the off-end family's mechanism,
    // a6e9ba4f, for a face: "on the face" read by the plane or by the loop). The cases
    // that fail are left out until their fix (`OFF_PLANE_LEFT_OUT`)
    talloc.begin();
    defer talloc.end();
    var tally: Tally = .{ .family = "face on a plane off its corners" };
    for (OFF_PLANE_STEPS) |config| for (if (FULL) &OFF_PLANE_HEIGHTS else &FAST_OFF_PLANE_HEIGHTS) |height| {
        try offPlaneRun(&tally, config, height, if (FULL) &OFF_PLANE_MEETS else &FAST_OFF_PLANE_MEETS, if (FULL) &OFF_PLANE_ATS else &FAST_OFF_PLANE_ATS);
    };
    try tally.finish();
}

test "edge matrix: a chain's first step leaves a face on a plane off its corners at one edge" {
    // What the family above stands on (`offPlaneFirst`): one face at the corner, facing
    // as expected, on a plane the corner lies off by the offset expected, either way (the
    // sides facing apart, or overlapping: the plane between them either way), and
    // (`beside`, `tilt`) through the corners at the far side
    talloc.begin();
    defer talloc.end();
    const x = xsectOf(1);
    for (OFF_PLANE_STEPS) |config| for ([_]f64{ 0.9 * x, -0.9 * x }) |h| {
        errdefer std.debug.print("{s}, h {e}\n", .{ config.name, h });
        var first = try offPlaneFirst(config.way, h);
        defer first.deinit();
        const face = OffPlaneFace.of(config.way, h);
        var found: ?types.FaceIndex = null;
        for (first.coedges.items, 0..) |c, k| {
            if (c.tombstone) continue;
            if (vec.distance(first.point(first.coedgeStart(types.CoedgeIndex.of(k))), face.corner) > OFF_PLANE_BAND) continue;
            const f = first.loop(c.loop).face;
            const plane = first.geometry.planes.items[first.face(f).surface.index];
            const facing = vec.dot(plane.frame.z, face.out);
            if (@abs(facing) < 0.99) continue;
            if (found) |had| try testing.expectEqual(had, f) else found = f;
            try testing.expectApproxEqAbs(face.off, std.math.sign(facing) * plane.height(face.corner), OFF_PLANE_BAND);
            if (face.on) |p| try testing.expectApproxEqAbs(0, plane.height(p), OFF_PLANE_BAND);
        }
        try testing.expect(found != null);
    };
}

/// The first step of the chain (`OffPlaneWay`), the corners off the face's plane by `h`
/// (for `middle`, the sides `h` apart): the union of `offPlaneOperands`; refused when it
/// is.
fn offPlaneFirst(way: OffPlaneWay, h: f64) !Body {
    var a, var b = try offPlaneOperands(way, h);
    defer a.deinit();
    defer b.deinit();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return pipeline.boolean(talloc.allocator(), &a, &b, .@"union", .{}, &diag, null);
}

/// The two solids the first step joins (`OffPlaneWay`).
fn offPlaneOperands(way: OffPlaneWay, h: f64) ![2]Body {
    const t = Tolerance.fromZone(ZONE);
    switch (way) {
        .beside => {
            var a = try helpers.boxAt(t, vec.ZERO3, .{ 2, OFF_PLANE_EDGE, 1 });
            errdefer a.deinit();
            return .{ a, try helpers.boxAt(t, .{ 2, 0, 0 }, .{ OFF_PLANE_BESIDE_LENGTH, OFF_PLANE_EDGE, 1 - h }) };
        },
        .tilt => {
            var a = try helpers.boxAt(t, vec.ZERO3, .{ 6, OFF_PLANE_EDGE, 1 });
            errdefer a.deinit();
            const points = [_]Vec3{ .{ 5, 0, 0 }, .{ 5, OFF_PLANE_EDGE, 0 }, .{ OFF_PLANE_TILT_LENGTH, 0, 0 }, .{ OFF_PLANE_TILT_LENGTH, OFF_PLANE_EDGE, 0 }, .{ 5, 0, 1 }, .{ 5, OFF_PLANE_EDGE, 1 }, .{ OFF_PLANE_TILT_LENGTH, 0, 1 + h }, .{ OFF_PLANE_TILT_LENGTH, OFF_PLANE_EDGE, 1 + h } };
            return .{ a, try hullOf(ZONE, &points) };
        },
        .middle => {
            var a = try helpers.boxAt(t, vec.ZERO3, .{ 4, 4, 4 });
            errdefer a.deinit();
            return .{ a, try helpers.boxAt(t, .{ 4 + h, 4, 0 }, .{ 8, 8, 4 }) };
        },
    }
}

/// The face a first step leaves (`offPlaneFirst`) at its corner off the plane: the corner,
/// the way along its edge off the plane and inward across the face, the face's outward
/// normal, the corner's height over the plane along it, the face's length across from the
/// edge (null: the outline is off the plane alike all over), and a corner on the plane.
const OffPlaneFace = struct {
    corner: Vec3,
    along: Vec3,
    inward: Vec3,
    out: Vec3,
    off: f64,
    length: ?f64,
    on: ?Vec3,

    fn of(way: OffPlaneWay, h: f64) OffPlaneFace {
        return switch (way) {
            .beside => .{ .corner = .{ 0, 0, 1 }, .along = vec.Y3, .inward = vec.X3, .out = vec.Z3, .off = h, .length = OFF_PLANE_BESIDE_LENGTH, .on = .{ OFF_PLANE_BESIDE_LENGTH, 0, 1 - h } },
            .tilt => .{ .corner = .{ OFF_PLANE_TILT_LENGTH, 0, 1 + h }, .along = vec.Y3, .inward = .{ -1, 0, 0 }, .out = vec.Z3, .off = h, .length = OFF_PLANE_TILT_LENGTH, .on = .{ 0, 0, 1 } },
            .middle => .{ .corner = .{ 4, 0, 4 }, .along = .{ 0, 0, -1 }, .inward = vec.Y3, .out = vec.X3, .off = -h / 2, .length = null, .on = null },
        };
    }

    /// The outline's height over the plane `in` from the edge: the corners' offset, less
    /// the share of the way to the far corners on the plane.
    fn offAt(self: OffPlaneFace, in: f64) f64 {
        return if (self.length) |l| self.off * (1 - in / l) else self.off;
    }

    /// The point of the plane `along` the edge from the corner and `in` from the edge.
    fn under(self: OffPlaneFace, along: f64, in: f64) Vec3 {
        const foot = vec.addScaled(self.corner, self.out, -self.off);
        return vec.addScaled(vec.addScaled(foot, self.along, along), self.inward, in);
    }
};

/// The cases of one first step (`offPlaneFirst`, `height` in intersection tolerances and
/// `OFF_PLANE_BAND`s): its operands, then each of `meets` at each of `ats` over the face,
/// under the matrix's oracles (`run`); every case counted not built when the first step is
/// refused, and the cases of `OFF_PLANE_LEFT_OUT` left out.
fn offPlaneRun(tally: *Tally, config: OffPlaneStep, height: [2]f64, meets: []const OffPlaneMeet, ats: []const OffPlaneAt) !void {
    const x = xsectOf(1);
    const h = height[0] * x + height[1] * OFF_PLANE_BAND;
    // The first step's operands, a case of their own
    var name: [240]u8 = undefined;
    const operands = offPlaneOperands(config.way, h);
    try run(tally, try std.fmt.bufPrint(&name, "{s}, h {e}: the first step", .{ config.name, h }), if (operands) |o| o[0] else |err| err, if (operands) |o| o[1] else |err| err, false);
    var first = offPlaneFirst(config.way, h) catch |err| {
        if (err == error.OutOfMemory) return err;
        return tally.notBuilt(try std.fmt.bufPrint(&name, "{s}, h {e}: the first step's result not built", .{ config.name, h }), meets.len * ats.len);
    };
    defer first.deinit();
    const face = OffPlaneFace.of(config.way, h);
    for (meets) |meet| {
        const in = meet.inward[0] * x + meet.inward[1];
        // The outline's height there, and the way from the plane toward it
        const off = face.offAt(in);
        const sign: f64 = if (off < 0) -1 else 1;
        const base = face.under(meet.along, in);
        var last: ?f64 = null;
        for (ats) |at| {
            const s = at.xsects * x + at.height * @abs(off);
            // Points one to rounding (no offset) are one case
            if (last) |l| if (@abs(s - l) < OFF_PLANE_BAND) continue;
            last = s;
            if (offPlaneLeftOut(config, height, meet, at)) continue;
            const label = try std.fmt.bufPrint(&name, "{s}, h {e}; {s}, {s}: {d:.3} tolerances from the plane, {d:.3} from the outline", .{ config.name, h, meet.name, at.name, @abs(s) / x, @abs(s - @abs(off)) / x });
            try run(tally, label, helpers.moved(&first, vec.ZERO3), offPlaneMeeting(meet, face, vec.addScaled(base, face.out, sign * s)), false);
        }
    }
}

/// The operands of the off-plane family's case of `OFF_PLANE_STEPS[way]` at `height`,
/// met by a tetrahedron's corner at the edge's middle at `OFF_PLANE_ATS[at]`: the first
/// step's result and the tetrahedron (its two edges from the corner cross the face's
/// edge as mirror images, as near and as steep). Null where the first step is not built
/// or the point is one to rounding with the one before it, as `offPlaneRun` skips it.
pub fn offPlaneCorner(way: usize, height: [2]f64, at: usize) !?[2]Body {
    const config = OFF_PLANE_STEPS[way];
    const x = xsectOf(1);
    const h = height[0] * x + height[1] * OFF_PLANE_BAND;
    var first = offPlaneFirst(config.way, h) catch |err| {
        if (err == error.OutOfMemory) return err;
        return null;
    };
    errdefer first.deinit();
    const face = OffPlaneFace.of(config.way, h);
    const meet = OFF_PLANE_MEETS[1];
    const in = meet.inward[0] * x + meet.inward[1];
    const off = face.offAt(in);
    const sign: f64 = if (off < 0) -1 else 1;
    const s = OFF_PLANE_ATS[at].xsects * x + OFF_PLANE_ATS[at].height * @abs(off);
    if (at > 0) {
        const before = OFF_PLANE_ATS[at - 1].xsects * x + OFF_PLANE_ATS[at - 1].height * @abs(off);
        if (@abs(s - before) < OFF_PLANE_BAND) {
            first.deinit();
            return null;
        }
    }
    const other = try offPlaneMeeting(meet, face, vec.addScaled(face.under(meet.along, in), face.out, sign * s));
    return .{ first, other };
}

/// Whether a case is one of `OFF_PLANE_LEFT_OUT`.
fn offPlaneLeftOut(config: OffPlaneStep, height: [2]f64, meet: OffPlaneMeet, at: OffPlaneAt) bool {
    for (OFF_PLANE_LEFT_OUT) |out| {
        if (std.mem.eql(u8, out.step, config.name) and std.meta.eql(out.height, height) and std.mem.eql(u8, out.meet, meet.name) and std.mem.eql(u8, out.at, at.name)) return true;
    }
    return false;
}

/// The second operand meeting `face` at `point`, its body outside the face: a
/// tetrahedron, its corner there; a wedge, its ridge through there across the face's edge
/// or along it; or a box, its bottom through there over `meet.foot`, turned `meet.tilt`
/// about the edge's direction.
fn offPlaneMeeting(meet: OffPlaneMeet, face: OffPlaneFace, point: Vec3) !Body {
    switch (meet.shape) {
        .corner => {
            const base = vec.addScaled(point, face.out, OFF_PLANE_DEPTH);
            var points: [4]Vec3 = .{ point, undefined, undefined, undefined };
            for (0..3) |k| {
                const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 3;
                points[k + 1] = vec.add(base, vec.add(vec.scale(face.inward, OFF_PLANE_SPREAD * @cos(turn)), vec.scale(face.along, OFF_PLANE_SPREAD * @sin(turn))));
            }
            return hullOf(ZONE, &points);
        },
        .ridge_across, .ridge_along => {
            const ridge = if (meet.shape == .ridge_across) face.inward else face.along;
            const open = if (meet.shape == .ridge_across) face.along else face.inward;
            var points: [6]Vec3 = undefined;
            for ([_]f64{ -1, 1 }, 0..) |end, i| {
                const on = vec.addScaled(point, ridge, end * OFF_PLANE_DEPTH);
                const far = vec.addScaled(on, face.out, OFF_PLANE_DEPTH);
                points[3 * i] = on;
                points[3 * i + 1] = vec.addScaled(far, open, OFF_PLANE_SPREAD);
                points[3 * i + 2] = vec.addScaled(far, open, -OFF_PLANE_SPREAD);
            }
            return hullOf(ZONE, &points);
        },
        .face => {
            const across = vec.add(vec.scale(face.inward, @cos(meet.tilt)), vec.scale(face.out, @sin(meet.tilt)));
            const up = vec.sub(vec.scale(face.out, @cos(meet.tilt)), vec.scale(face.inward, @sin(meet.tilt)));
            var points: [8]Vec3 = undefined;
            var n: usize = 0;
            for (meet.foot[0]) |a| for (meet.foot[1]) |b| for ([_]f64{ 0, OFF_PLANE_DEPTH }) |z| {
                points[n] = vec.addScaled(vec.addScaled(vec.addScaled(point, face.along, a), across, b), up, z);
                n += 1;
            };
            return hullOf(ZONE, &points);
        },
    }
}

test "edge matrix: a run whose two holding lines tie, its ends from different operands" {
    talloc.begin();
    defer talloc.end();
    // Simplify's site 32 (find gk; `simplify.hold`): a run of two operands' edges, each
    // operand's line on one of the run's faces and as far off the other, joined on the line
    // through its ends, one a corner of each operand, the chord turned off both lines by
    // their distance across over the run's length (find go's construction, in the paves'
    // common block, bfa89190). Two prisms end to end, the run their front-top edges, the
    // front's plane the first's and the top's the second's or the other way; and a box in
    // a step's corner, the run the step's concave edge (gk's chain). The run long, its
    // chord near the angle, and a few tolerances long; the lines one, a zone's half, a
    // zone, the tolerance less the band and the tolerance apart, each of four ways across;
    // the tie exact or not by a band; either operand first
    var tally: Tally = .{ .family = "run on two tied lines, its ends from different operands" };
    const x = xsectOf(1);
    for (std.enums.values(TiedRunShape)) |shape| for (if (FULL) &TIED_RUN_LENGTHS else &FAST_TIED_RUN_LENGTHS) |length| {
        if (!FULL and shape == .front_second) continue;
        for (if (FULL) &TIED_RUN_APART else FAST_TIED_RUN_APART) |apart| for (if (FULL) &TIED_RUN_WAYS else FAST_TIED_RUN_WAYS, 0..) |way, w| for (TIED_RUN_NUDGES) |nudge| for (both()) |swapped| {
            // One line: one way across
            if (apart.xsects == 0 and w > 0) continue;
            const l = length.length + length.xsects * x;
            const d = (apart.xsects * x + apart.bands * TIED_RUN_BAND) / std.math.sqrt2;
            const offset: [2]f64 = .{ way[0] * d, way[1] * d + nudge * TIED_RUN_BAND };
            // A piece under twice the tolerance: an operand below the minimum feature size
            const thin = l / 2 < 2 * x;
            var name: [200]u8 = undefined;
            const label = try std.fmt.bufPrint(&name, "{t}, the run {s} ({e}), the lines {s} ({e}, {e}), {s}{s}", .{ shape, length.name, l, apart.name, offset[0], offset[1], if (nudge == 0) "tied" else "a band off the tie", if (swapped) ", the second first" else "" });
            const first = tiedRunOperand(shape, true, l, offset);
            const second = tiedRunOperand(shape, false, l, offset);
            try if (swapped) run(&tally, label, second, first, thin) else run(&tally, label, first, second, thin);
        };
    };
    try tally.finish();
}

test "Renumbered runs: a run on two records of one line to rounding, a band apart, takes the nearer record however the operands store their entities, alike mirrored, swapped, scaled and moved" {
    // The tied-run family's step, its run long or its chord near the angle, the lines one
    // line (0, 1e-12): the intersection's area 9.999999999996 as stored and
    // 9.99999999999525 with the operands renumbered (6.001999999996999 and
    // 6.001999999996249 for the short run), every vertex in place. The run's bottom front
    // edge was held by two records one line to rounding, the floor's at the faces' planes
    // and the box's 1e-12 off them, and `simplify.hold` kept the least record of the two,
    // numbered in the order the result's pieces were built, which the operands' storage
    // order sets (2026-12-13). It keeps the nearer, as a common block's piece does
    // (`Provenance.sharedLine`). Each of the three shapes, the second's line exactly on the
    // first's or a band off it each way, either operand first, under the matrix's oracles
    // (`step`: mirrored, swapped, scaled, renumbered by each seed and moved)
    talloc.begin();
    defer talloc.end();
    for (std.enums.values(TiedRunShape)) |shape| for (TIED_RENUMBERED_LENGTHS) |l| for (TIED_RENUMBERED_OFFSETS) |offset| for (both()) |swapped| for (TIED_RENUMBERED_SEEDS) |seed| {
        errdefer std.debug.print("{t}, the run {e}, the second's line off by {any}, swapped {}, seed {d}\n", .{ shape, l, offset, swapped, seed });
        var first = try tiedRunOperand(shape, true, l, offset);
        defer first.deinit();
        var second = try tiedRunOperand(shape, false, l, offset);
        defer second.deinit();
        var results: [3]Body = undefined;
        var made: usize = 0;
        defer for (results[0..made]) |*r| r.deinit();
        _ = if (swapped) try step(&second, &first, false, REACH, seed, &results, &made) else try step(&first, &second, false, REACH, seed, &results, &made);
    };
}

/// The tied-run family's constructions. Two prisms end to end along x, meeting at x = 0,
/// the run their front-top edges (the front y = 0, the top z = `TIED_RUN_TOP`), the second
/// prism's offset across: one deep under the top and narrow back from the front, the
/// other shallow and wide, so the front takes the deep one's plane and the top the wide
/// one's (each face the plane of the operand whose part of it is larger,
/// `Provenance.moved`): the first deep (`front_first`) or the second. A step (`step`): a
/// floor and a wall on its back half joined first, the first operand, and a box offset
/// across in the corner along the floor's front half and on into the wall, past the
/// floor's back, so the front takes the wall's plane and the floor the box's bottom's; the
/// run the concave edge, from the box's corner on the floor's edge to the step's corner
/// (find gk's chain).
pub const TiedRunShape = enum { front_first, front_second, step };

/// Operand `first` or the second of the tied-run family's `shape` (`TiedRunShape`), the run
/// `l` long, the second's front and top (or bottom) `offset` across from the first's.
pub fn tiedRunOperand(shape: TiedRunShape, first: bool, l: f64, offset: [2]f64) !Body {
    switch (shape) {
        .front_first, .front_second => {
            const h = l / 2;
            const deep = first == (shape == .front_first);
            const back: f64 = if (deep) TIED_RUN_NARROW else TIED_RUN_WIDE;
            const plan: [4][2]f64 = if (first)
                .{ .{ 0, 0 }, .{ h, 0 }, .{ h + TIED_RUN_SLANT, back }, .{ 0, back } }
            else
                .{ .{ -h - TIED_RUN_SLANT, back }, .{ -h, offset[0] }, .{ 0, offset[0] }, .{ 0, back } };
            const top: f64 = if (first) TIED_RUN_TOP else TIED_RUN_TOP + offset[1];
            const bottom: f64 = if (deep) TIED_RUN_TOP - TIED_RUN_DEEP else 0;
            var points: [8]Vec3 = undefined;
            for (plan, 0..) |q, i| {
                points[2 * i] = .{ q[0], q[1], bottom };
                points[2 * i + 1] = .{ q[0], q[1], top };
            }
            return hullOf(ZONE, &points);
        },
        .step => {
            const t = Tolerance.fromZone(ZONE);
            if (!first) return helpers.boxAt(t, .{ 0, offset[0], TIED_RUN_TOP + offset[1] }, .{ 0.75 * l, TIED_STEP_BOX_BACK, TIED_STEP_BOX_HIGH });
            var floor = try helpers.boxAt(t, .{ 0, -TIED_STEP_FLOOR_FRONT, 0 }, .{ l, TIED_STEP_FLOOR_BACK, TIED_RUN_TOP });
            defer floor.deinit();
            var wall = try helpers.boxAt(t, .{ l / 2, 0, 0 }, .{ l, TIED_STEP_WALL_BACK, TIED_STEP_WALL_HIGH });
            defer wall.deinit();
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            return pipeline.boolean(talloc.allocator(), &floor, &wall, .@"union", .{}, &diag, null);
        },
    }
}

test "edge matrix: a corner, a ridge or a side by a face's boundary edge whose ends carry gaps, across it from inside to outside" {
    talloc.begin();
    defer talloc.end();
    // The face's reading of its boundary (`in_face.placeWithin`: the edges' curves, within
    // the tolerance and the point's gap) beside the paves' reading of the edge
    // (`incidence.Decider.onEdgeOrLine`: its segment within those and the edge's gap too):
    // between the reach and the reach and the edge's gap a point is on the edge and, read
    // by the face alone, inside or outside it. A gapped box's front top edge met in the
    // top's plane by a corner from above or from the bisector, a ridge across or at 0.3
    // rad, or a box's front along the edge (its upright edges crossing the top's plane),
    // at the reach and the edge's reach to the band either side, inside the top and out;
    // either operand first. Probed when written (2026-12-03), the two readings differed
    // only where a seam's departure is read (`classify.departs`: a foot clear inside the
    // face by the face's reading, within the edge's reach and gap by the edge's), and
    // every case came out alike with the edge's reading there
    var tally: Tally = .{ .family = "a corner, a ridge or a side by a gapped edge, across it" };
    const x = xsectOf(1);
    for (if (FULL) &GAP_ENDS else FAST_GAP_ENDS) |ends| {
        var box = gapEdgeBox(ends) catch |err| {
            if (err == error.OutOfMemory) return err;
            return error.GappedBoxNotBuilt;
        };
        defer box.deinit();
        const g = @max(ends.gaps[0], ends.gaps[1]) * ZONE;
        for (if (FULL) std.enums.values(GapMeet) else &FAST_GAP_MEETS) |meet| {
            var seen: [GAP_ACROSS.len]f64 = undefined;
            var count: usize = 0;
            for (if (FULL) &GAP_ACROSS else &FAST_GAP_ACROSS) |across| {
                const s = across.xsects * x + across.gaps * g + across.bands * GAP_BAND;
                // Rungs one without the edge's gap are one case
                if (std.mem.indexOfScalar(f64, seen[0..count], s) != null) continue;
                seen[count] = s;
                count += 1;
                const point: Vec3 = .{ GAP_ALONG, s, GAP_BOX[2] };
                for (both()) |swapped| {
                    var name: [200]u8 = undefined;
                    const label = try std.fmt.bufPrint(&name, "{s}, {t} {e} across the edge ({d} tolerances, {d} gaps, {d} bands){s}", .{ ends.name, meet, s, across.xsects, across.gaps, across.bands, if (swapped) ", the meeting solid first" else "" });
                    const first = helpers.moved(&box, vec.ZERO3);
                    const second = gapMeeting(meet, point);
                    try if (swapped) run(&tally, label, second, first, false) else run(&tally, label, first, second, false);
                }
            }
        }
    }
    try tally.finish();
}

test "edge matrix: a corner or a crossing at a gapped edge's reach to rounding, outside the edge's box or inside it" {
    // The paves' edge trees (`pave.Filler.buildTrees`): an edge's box grown by the tolerance
    // and its gap, a vertex's by its gap, reach a pair at its limit exactly, and a pair
    // within rounding past it (D27's band, `incidence.Decider.band`) only where the way
    // across lies off the box's sides. A gapped box's front top edge and a tetrahedron's
    // corner at its reach (the tolerance and the edge's gap) to rounding either way and a
    // band either side: square to a side of the box (in the top's plane or the front's,
    // out or in) and along the bisector, well inside the box; and a face crossing the
    // box's upright edge or its top's side edge at the edge's start, that far from the
    // edge, in its end's strip (gu's). Within rounding of the reach the pair is refused
    // `at_tolerance` (D27), never made; either operand first
    var tally: Tally = .{ .family = "a corner or a crossing at a gapped edge's reach to rounding" };
    const x = xsectOf(1);
    for (if (FULL) &GAP_ENDS else FAST_GAP_ENDS) |ends| {
        var box = gapEdgeBox(ends) catch |err| {
            if (err == error.OutOfMemory) return err;
            return error.GappedBoxNotBuilt;
        };
        defer box.deinit();
        const reach = x + @max(ends.gaps[0], ends.gaps[1]) * ZONE;
        for (if (FULL) &GAP_LIMIT_OFF else &FAST_GAP_LIMIT_OFF) |off| {
            tally.at_tolerance = @abs(off) < GAP_BAND;
            for (if (FULL) &GAP_WAYS else &FAST_GAP_WAYS) |way| for (both()) |swapped| {
                var name: [200]u8 = undefined;
                const label = try std.fmt.bufPrint(&name, "{s}, a corner {s}, {e} past the edge's reach{s}", .{ ends.name, way.name, off, if (swapped) ", the corner first" else "" });
                const point = vec.addScaled(.{ GAP_ALONG, 0, GAP_BOX[2] }, way.way, reach + off);
                const first = helpers.moved(&box, vec.ZERO3);
                const second = offEndMeeting(.{ .name = way.name, .toward = way.toward }, point, vec.X3);
                try if (swapped) run(&tally, label, second, first, false) else run(&tally, label, first, second, false);
            };
            if (ends.gaps[0] == 0 and ends.gaps[1] > 0) for (GAP_CROSSED) |crossed| for (both()) |swapped| {
                var name: [200]u8 = undefined;
                const label = try std.fmt.bufPrint(&name, "{s}, a face crossing {s}, {e} past the edge's reach{s}", .{ ends.name, crossed.name, off, if (swapped) ", the face first" else "" });
                const first = helpers.moved(&box, vec.ZERO3);
                const second = gapCrossing(crossed, vec.scale(crossed.way, reach + off));
                try if (swapped) run(&tally, label, second, first, false) else run(&tally, label, first, second, false);
            };
        }
    }
    tally.at_tolerance = false;
    try tally.finish();
}

/// The gapped-edge families' box (`GAP_BOX`), its front's top edge's ends carrying
/// `ends`' gaps in place; refused when the checker does not pass it.
pub fn gapEdgeBox(ends: GapEnds) !Body {
    var body = try helpers.boxAt(Tolerance.fromZone(ZONE), vec.ZERO3, GAP_BOX);
    errdefer body.deinit();
    for (body.vertices.items) |*v| {
        const p = body.geometry.points.items[@backingInt(v.point)];
        if (p[1] != 0 or p[2] != GAP_BOX[2]) continue;
        v.gap = ends.gaps[if (p[0] == 0) 0 else 1] * ZONE;
    }
    var report = try check.run(talloc.allocator(), &body, .global);
    defer report.deinit(talloc.allocator());
    if (report.first() != null) return error.NotBuilt;
    return body;
}

/// What meets the gapped edge at `point` (`GapMeet`).
pub fn gapMeeting(meet: GapMeet, point: Vec3) !Body {
    return switch (meet) {
        .corner_above => offEndMeeting(.{ .name = "", .toward = vec.Z3 }, point, vec.X3),
        .corner_bisector => offEndMeeting(.{ .name = "", .toward = .{ 0, -std.math.sqrt1_2, std.math.sqrt1_2 } }, point, vec.X3),
        .ridge_across => offEndMeeting(.{ .name = "", .across = std.math.pi / 2.0 }, point, vec.X3),
        .ridge_turned => offEndMeeting(.{ .name = "", .across = GAP_RIDGE_ANGLE }, point, vec.X3),
        .side => helpers.boxAt(Tolerance.fromZone(ZONE), .{ point[0] - GAP_DEPTH, point[1], point[2] - GAP_DEPTH }, .{ point[0] + GAP_DEPTH, point[1] + 2 * GAP_DEPTH, point[2] + GAP_DEPTH }),
    };
}

/// A tetrahedron one of whose faces crosses `crossed`'s edge `from` the gapped edge's start
/// (the box's corner at the origin's top), that point its face's middle, its body on the
/// side away from the corner.
fn gapCrossing(crossed: GapCrossed, from: Vec3) !Body {
    const q = vec.add(.{ 0, 0, GAP_BOX[2] }, from);
    const n = vec.normalized(crossed.normal).?;
    const t1 = vec.normalized(vec.cross(n, vec.X3)).?;
    const t2 = vec.cross(n, t1);
    const away: f64 = if (vec.dot(crossed.normal, crossed.way) < 0) -1 else 1;
    var points: [4]Vec3 = .{ vec.addScaled(q, n, away * GAP_DEPTH), undefined, undefined, undefined };
    for (0..3) |k| {
        const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 3;
        points[k + 1] = vec.add(q, vec.add(vec.scale(t1, GAP_SPREAD * @cos(turn)), vec.scale(t2, GAP_SPREAD * @sin(turn))));
    }
    return hullOf(ZONE, &points);
}

test "edge matrix: the off-plane family's union with a ridge past the outline, an edge's line ending off its vertex within its gap, is made as an operand in every frame (find kz)" {
    // Find kz: `overlap.nearest` read a vertex against a straight edge's curve over its
    // range, within the reach and both gaps, and boxed the edge by its vertices, so turned
    // the boxes held the pair, the union was refused below its feature size as an
    // operand, and in place and mirrored, its boxes flat, they did not and it was taken. A
    // vertex and an edge are read as the paves read a point on an edge since (Leo,
    // 2026-12-22): the segment within the reach and both gaps (5.03e-5 against 4.67e-5)
    // or the line between the vertices' feet within the reach and the vertex's gap
    // (4.37e-5 against 4e-5), neither holding. The union of each case (`KZ_STEPS`,
    // `KZ_HEIGHTS`, `KZ_MEET`, `KZ_AT`) made in every one of `KZ_PLACES`, either way
    // round, then joined with `KZ_FAR_BOX` either way round: made everywhere
    talloc.begin();
    defer talloc.end();
    std.debug.assert(std.mem.eql(u8, KZ_MEET.name, "a ridge along the edge's strip"));
    std.debug.assert(std.mem.eql(u8, KZ_AT.name, "past the outline"));
    const x = xsectOf(1);
    const t = Tolerance.fromZone(ZONE);
    var differing: usize = 0;
    for (KZ_STEPS) |config| for (KZ_HEIGHTS) |height| {
        const h = height[0] * x + height[1] * OFF_PLANE_BAND;
        var first = try offPlaneFirst(config.way, h);
        defer first.deinit();
        const face = OffPlaneFace.of(config.way, h);
        const in = KZ_MEET.inward[0] * x + KZ_MEET.inward[1];
        const off = face.offAt(in);
        const s = KZ_AT.xsects * x + KZ_AT.height * @abs(off);
        var other = try offPlaneMeeting(KZ_MEET, face, vec.addScaled(face.under(KZ_MEET.along, in), face.out, std.math.sign(off) * s));
        defer other.deinit();
        var far = try helpers.boxAt(t, KZ_FAR_BOX[0], KZ_FAR_BOX[1]);
        defer far.deinit();
        var want: ?diagnostics.Code = null;
        for (KZ_PLACES, 0..) |place, k| for ([_]bool{ false, true }) |swapped| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var ma = try transform.transform(talloc.allocator(), &first, &place, .{}, &diag);
            defer ma.deinit();
            var mb = try transform.transform(talloc.allocator(), &other, &place, .{}, &diag);
            defer mb.deinit();
            var mf = try transform.transform(talloc.allocator(), &far, &place, .{}, &diag);
            defer mf.deinit();
            // Every union of the cases is made, in every frame and order
            var u = try (if (swapped) pipeline.boolean(talloc.allocator(), &mb, &ma, .@"union", .{}, &diag, null) else pipeline.boolean(talloc.allocator(), &ma, &mb, .@"union", .{}, &diag, null));
            defer u.deinit();
            for ([_]bool{ false, true }) |second| {
                var next = Diagnostics.init(talloc.allocator());
                defer next.deinit();
                const code: ?diagnostics.Code = if (if (second) pipeline.boolean(talloc.allocator(), &mf, &u, .@"union", .{}, &next, null) else pipeline.boolean(talloc.allocator(), &u, &mf, .@"union", .{}, &next, null)) |made| blk: {
                    var m = made;
                    m.deinit();
                    break :blk null;
                } else |err| blk: {
                    if (err == error.OutOfMemory) return err;
                    break :blk next.first().?.code;
                };
                if (k == 0 and !swapped and !second) {
                    want = code;
                    // Made in place, so made everywhere
                    try testing.expectEqual(null, want);
                    continue;
                }
                if (code == want) continue;
                std.debug.print("{s}, h {e}, placement {d}, swapped {}, the union second {}: want {?t}, got {?t}\n", .{ config.name, h, k, swapped, second, want, code });
                differing += 1;
            }
        };
    };
    try testing.expectEqual(0, differing);
}
