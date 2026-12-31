//! Fuzzing Locus, as KupCAD's language is fuzzed (`std.testing.fuzz`, `zig build fuzz
//! -Dfuzz-target=locus --fuzz=<runs>`, nightly in CI; a plain test run replays the seeds):
//! the body JSON reader on any bytes, and the 2D kernel on generated sketches, rings of
//! points on a coarse grid (so coincident vertices, collinear overlaps and touching corners
//! come up often) put through chains of its operations; and the same chains with a ring
//! now and then a whole circle about a fine-grid point (the `circles` kind: touching discs,
//! a hole touching its outer loop, a circle tangent to a polygon's side). Every result is a
//! sheet the checker passes or a clean error, nothing leaks, the area identities of the
//! booleans hold, the triangulation's area is the sheet's, and no run can hang: the counts
//! bound every loop.
//! Each chain and each overlay arrangement runs again moved whole (a turn about z, a shift
//! as far as 2e6), checked as it was, a chain's area the same. Each step of a chain (its
//! sheets' outlines too) and each arrangement runs again with its inputs reordered
//! (test_reorder.zig: the inputs, their loops or rings and each loop's start), ending as
//! it did, its result the same up to renumbering; and the chain with every sheet reordered. A plain run tallies its
//! refusals by code, and fails when one takes more than its share of the runs.
//! A failing chain is printed as its rings and operations, so it can become a parity case.
//! And booleans of solids (M4, `-Dfuzz-target=locus_solids`): boxes, hulls of grid
//! points, shallow cones and lenses, and plates 50 times wider, placed by turns, scales and half-steps (an extreme one
//! time in sixteen), each at the tolerance of its own size (`Tolerance.fromSize`: a plate's
//! zone is ten times a box's, so a chain mixes zones), put
//! through chains of booleans and cuts by planes; every result through the checker, the
//! overlap rules and its report, its STEP text audited (io/step_audit_test.zig; the
//! replays' results and moved copies not, an extruded sketch's too), the volume identities holding, membership in each
//! boolean's results the operation on membership in its operands at points clear of
//! their boundaries (Shapiro's set-membership classification), an empty intersection or
//! difference losing no operand vertex or edge probe clear inside (or, for the difference,
//! outside) the other (springrep's `material_lost`), each kept result's plane
//! section holding what the result holds at its height, the chain moved whole by a drawn
//! rigid move (near or far out) giving the same result, every result it made moved alone
//! by that move still valid (the chain's result sound, a sketch chain's too), and the
//! chain mirrored made and refused step for step as it was, its result's measures the
//! same, and the chain with every operand renumbered (test_renumber.zig) made step for step,
//! its result the same up to renumbering. A fuzz worker writes each
//! run's draws down as it draws them and runs a watchdog: a run that panics or passes its
//! wall-clock bound (`RUN_BUDGET_S`) leaves its `replay:` line for `zig build fuzz-run`.
//! The finds rebuilt as tests of their own, with their families, are in
//! fuzz_finds_test.zig.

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
const edges = @import("mesh/edges.zig");
const canonical = @import("geometry/canonical.zig");
const geometry = @import("geometry/types.zig");
const types = @import("topology/types.zig");
const traverse = @import("topology/traverse.zig");
const chords = @import("mesh/chords.zig");
const curves = @import("geometry/curves.zig");
const test_helpers = @import("test_helpers.zig");
const test_reorder = @import("test_reorder.zig");
const step_audit = @import("io/step_audit_test.zig");
const movedPoint = test_helpers.movedPoint;
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;

pub const tol = tolerance.Tolerance.fromZone(1e-5);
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
/// Whether the 2D targets replay each case with its inputs reordered (`-Dfuzz-reorder`, on
/// by default: about twice a case's cost, so a throughput run turns it off).
const FUZZ_REORDER: bool = @import("test_paths").fuzz_reorder;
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
/// Generated chains of the `circles` kind a plain test run checks, and how many must reach
/// their checks (as `PLAIN_RUN_CHECKED_AT_LEAST`).
const PLAIN_RUN_CIRCLE_CHAINS = 100;
const PLAIN_RUN_CIRCLE_CHECKED_AT_LEAST = PLAIN_RUN_CIRCLE_CHAINS / 2;
const PLAIN_RUN_CIRCLE_SEED = 0x2d_c4a2;
/// One ring of a `circles` chain's sheet in this many is a whole circle (as one of an
/// arrangement's rings is, `arrangementRing`).
const CIRCLE_ONE_IN: u8 = 3;
/// One circle of a `circles` chain in this many, once the chain has drawn a circle or a
/// polygon's side, is placed touching one of them (`Touchable`): drawn freely, two circles
/// touch in about one chain in three hundred (the review of 88967d3c).
const TOUCH_ONE_IN: u8 = 2;
/// The circles and polygon sides a `circles` chain keeps for a later circle to touch, at
/// most (the rest are drawn but not kept).
const TOUCHABLE_MOST = 16;
/// The polygon sides a `circles` chain keeps of one sheet, at most: a later operand's
/// sides are kept too, the first sheet's not filling the list.
const TOUCHABLE_SIDES_PER_SHEET = 4;
/// Circles chains the playback test records before one takes a touch of a circle (outside
/// or inside it) and reaches its checks, at most.
const PLAYBACK_TOUCH_TRIES = 200;
/// The directions a circle is placed along from the circle it touches.
const TOUCH_AXES = [_]Vec2{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 } };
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

/// Evaluations per span when a chord's certificate is checked against the curve.
const DENSE_CHECK = 32;
/// Rounding slack on the bow budget, relative to the chord.
const BOW_SLACK = 1e-9;

/// The coarse grid solids are placed on: integers in [0, SOLID_GRID], so faces coincide,
/// edges overlap and corners touch often (research/solidcraft.md §1).
pub const SOLID_GRID: i32 = 4;
/// Steps of a solid chain at most; a step is a boolean (all three, for the identities) or
/// a cut by a plane.
const MAX_SOLID_OPS = 3;
/// A hull's points, at least and at most.
const MIN_HULL_POINTS = 4;
const MAX_HULL_POINTS = 8;
/// A dome's sides, how high its tip is over its ring and how far under it a lens's other tip, and
/// its radius: from plainly pointed to so shallow that neighbouring facets, and at last all of
/// them, lie within the zone of one plane, each solid many zones thick (finds oa and ui: which of
/// the facets were joined, and in what order, made the hull or refused it).
const DOME_SIDES = [_]usize{ 8, 24, 48 };
const DOME_HEIGHTS = [_]f64{ 1, 0.05, 2e-3, 2e-4 };
const DOME_RADII = [_]f64{ 1, 2 };
/// A chain stops once its solid has this many faces: the work of every step is bounded.
const SOLID_FACES_AT_MOST = 300;
/// The turns a placement takes (radians): the grid's own, half of one, and one off it;
/// then at the tolerance (the research review's item 16): the turn whose `1 − cos` is the
/// angular tolerance, and that turn less and more D27's band (64 ulps of `1 − cos`, the
/// angle's rounding there), and turns of 1e-6 and 1e-9, far within it.
pub const TURNS = [_]f64{ std.math.pi / 2.0, std.math.pi, std.math.pi / 4.0, 0.3, TURN_AT_ANGLE, TURN_AT_ANGLE - TURN_BAND, TURN_AT_ANGLE + TURN_BAND, 1e-6, 1e-9 };
pub const TURN_AT_ANGLE: f64 = std.math.acos(1.0 - tol.angle);
pub const TURN_BAND: f64 = canonical.AT_TOLERANCE_ULPS * std.math.floatEps(f64) / @sin(TURN_AT_ANGLE);
/// The moves at the tolerance a placement draws past its half-steps, either way, in the
/// merged tolerance of the solid and the chain's (the research review's item 16): a
/// quarter and a half of the intersection tolerance (within the zone), the intersection
/// tolerance itself, it less and more one of D27's bands at the largest coordinate, a
/// hundred times it, and it less and more two of those bands. One lies within the band at the
/// solids' length, up to √3 of it, where a decision that reads another size than its owner
/// shows (find kw's); two lie past it (find lg). The two stand last, so a value a replay line
/// recorded before them draws the move it drew.
const NEAR_MOVES = [_]NearMove{ .{ .xsect = 0.25 }, .{ .xsect = 0.5 }, .{ .xsect = 1 }, .{ .xsect = 1, .bands = -1 }, .{ .xsect = 1, .bands = 1 }, .{ .xsect = 100 }, .{ .xsect = 1, .bands = -2 }, .{ .xsect = 1, .bands = 2 } };
/// The half-steps a placement moves by, either way.
const HALF_STEPS = 2;
pub const TURN_AXES = [_]vec.Vec3{ vec.X3, vec.Y3, vec.Z3, .{ 1, 2, 3 } };
/// A scale per axis.
const SCALES = [_]f64{ 0.5, 1, 2 };
/// Chains of a plain test run, and how many must reach their checks.
const PLAIN_RUN_SOLIDS = 40;
/// The shifts a chain is moved whole by, after a turn from `TURNS` about one of
/// `TURN_AXES`: near, and far out (coordinates of 1e5, where one's ulp is 1.5e-11).
pub const MOVE_SHIFTS = [_]vec.Vec3{ .{ 0.5, -1, 2 }, .{ 1e3, -2e3, 500 }, .{ 1e5, -2e5, 3e5 } };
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
pub const GAP_XSECTS = [_]f64{ 1.25, 1.5, 1.9, 2.1, 2.5, 3 };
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
pub const SOLID_REACH: f64 = 2 * @as(f64, SOLID_GRID) * PLATE_STRETCH * @sqrt(3.0);
const MOVE_ROUNDING_ULPS = oracle.MOVE_ROUNDING_ULPS;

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
    // The fields a body writes only where they are not 0
    box.vertex(types.VertexIndex.of(0)).computed_at = 1e4;
    box.edge(types.EdgeIndex.of(0)).off_face = 0.3 * tol.zone;
    try seeds.append(allocator, try body_json.dump(allocator, &box));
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
    _ = try runChain(&recording, null, .polygons);
}

// The name is `-Dfuzz-target`'s filter in build.zig: renaming it means changing that. It
// does not start with the chain test's name, which would be a filter matching both.
test "fuzz: whole circles, touching, through the 2D kernel's generated sketch chains" {
    try testing.fuzz({}, circleChain, .{});
}

/// The chains of `sketchChain` with a ring of a sheet now and then a whole circle
/// (`ChainRings.circles`), now and then placed touching an earlier circle or polygon side
/// (`Touchable`): touching discs, a hole touching its outer loop, a circle tangent to a
/// polygon's side, which the polygons' arcs practically never draw (find km's review,
/// 2026-12-17).
fn circleChain(_: void, smith: *Smith) anyerror!void {
    var recording: Recording(*Smith) = .init(smith, .circles, try fuzzRun(.circles));
    defer recording.deinit();
    errdefer recording.report("circles");
    _ = try runChain(&recording, null, .circles);
}

test "Fuzz chains: generated sketch chains run clean on a plain test run, most of them checked" {
    _ = try expectPlainChains(PLAIN_RUN_SEED, PLAIN_RUN_CHAINS, PLAIN_RUN_CHECKED_AT_LEAST, .polygons, "the sketch chains");
}

test "Fuzz chains: generated sketch chains with whole circles run clean on a plain test run, most of them checked, every kind of touch in a checked chain" {
    const tally = try expectPlainChains(PLAIN_RUN_CIRCLE_SEED, PLAIN_RUN_CIRCLE_CHAINS, PLAIN_RUN_CIRCLE_CHECKED_AT_LEAST, .circles, "the sketch chains with whole circles");
    // Each kind of touch was drawn in a sheet that was made, in a chain that reached its
    // checks (a coincident circle is no tangency, and not asked for)
    for ([_]Touch{ .outside, .inside, .side }) |touch| {
        errdefer std.debug.print("no circle touching by {t} in a checked chain\n", .{touch});
        try testing.expect(tally.touches.get(touch) > 0);
    }
}

/// `count` chains of `rings` from a stream seeded by `seed` run clean, at least
/// `checked_at_least` of them to their checks, no refusal past its share (`RefusalTally`).
/// Returns the run's tally.
fn expectPlainChains(seed: u64, count: usize, checked_at_least: usize, rings: ChainRings, what: []const u8) !RefusalTally {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(seed);
    var source = RandomSource{ .random = prng.random() };
    var checked: usize = 0;
    var tally: RefusalTally = .{};
    for (0..count) |_| {
        var recording: Recording(*RandomSource) = .{ .inner = &source };
        defer recording.deinit();
        errdefer recording.report(@tagName(rings.kind()));
        checked += @intFromBool(try runChain(&recording, &tally, rings) == .checked);
    }
    try testing.expect(checked >= checked_at_least);
    try tally.expectSpread(what);
    return tally;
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

    /// The next draw, or null past the line's end; `at` counts every draw asked for, past
    /// the end too, so a run that asked for more than its line has `at` past its length.
    fn next(self: *ScriptedSource) ?i64 {
        defer self.at += 1;
        if (self.at >= self.draws.len) return null;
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
const ReplayKind = enum { chain, chords, overlay, solids, circles };

/// Runs one `replay:` line, after the `replay:`; `error.InvalidReplay` when it is not one.
fn replayLine(line: []const u8) !void {
    _ = try replayed(line);
}

/// What a `replay:` line did: how its run ended (a run with no outcome of its own, as
/// checked) and how many of its draws it took.
const Replayed = struct { outcome: Outcome, draws: usize };

/// `replayLine`, saying what the line did.
fn replayed(line: []const u8) !Replayed {
    var words = std.mem.tokenizeAny(u8, line, " \t\r");
    const kind = std.meta.stringToEnum(ReplayKind, words.next() orelse return error.InvalidReplay) orelse return error.InvalidReplay;
    var draws: std.ArrayList(i64) = .empty;
    defer draws.deinit(talloc.allocator());
    while (words.next()) |w| try draws.append(talloc.allocator(), std.fmt.parseInt(i64, w, 10) catch return error.InvalidReplay);
    var source: ScriptedSource = .{ .draws = draws.items };
    const outcome: Outcome = switch (kind) {
        .chain => try runChain(&source, null, .polygons),
        .circles => try runChain(&source, null, .circles),
        .chords => checked: {
            try checkFreeFormChords(&source);
            break :checked .checked;
        },
        .overlay => try runArrangement(&source, null),
        .solids => try runSolids(&source, null),
    };
    return .{ .outcome = outcome, .draws = source.at };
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

test "Fuzz chains: chains whose round shrink left a strip twice the offset wide replay clean, the round offset check asking nothing along its ridge (the review of c7cccb57)" {
    // With the check's margin one slack, a point of the ridge passed its filters and the
    // kernel's right result, empty or the strip dropped, failed (a seeded run of 60K chains)
    const lines = [_][]const u8{
        "chain 3 5 1 2 6 1 0 1 6 5 5 2 1 0 1 3 4 4 2 4 2 3 0 5 5 3 0 2 1 3 0 4 3 1 0 1 7 4 1 2 6 6 6 4 0 6 0 4 1 3 0 2 2 1 3 1 1 0 1 1 3 0 4 2 4 1 5 -1 0 3",
        "chain 1 8 5 6 5 0 0 6 4 4 6 4 4 5 4 2 6 4 2 2 4 3 1 2 0 4 2 2 2 1 11 1 0 2",
        "chain 3 6 3 3 0 6 6 6 5 5 0 5 1 2 1 1 1 3 1 3 1 3 1 3 1 1 2 1 5 2 1 0 6 0 0 3 5 4 0 1 1 0 4 2 2 4 6 1 5 6 3 5 0 5 1 2 2 5 3 4 1 2 1 4 4 4 3 4 1 2 1 0 4",
    };
    for (lines) |line| {
        errdefer std.debug.print("the replay that failed: {s}\n", .{line});
        try replayLine(line);
    }
}

test "Fuzz replay: a recorded run plays back draw for draw, a chain, a curve, an arrangement, a solid chain and a chain with whole circles" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(PLAIN_RUN_SEED ^ 0x7e91);
    var source = RandomSource{ .random = prng.random() };
    for (std.enums.values(ReplayKind)) |kind| {
        for (0..8) |_| {
            var first: Recording(*RandomSource) = .{ .inner = &source };
            defer first.deinit();
            switch (kind) {
                .chain => _ = try runChain(&first, null, .polygons),
                .circles => _ = try runChain(&first, null, .circles),
                .chords => try checkFreeFormChords(&first),
                .overlay => _ = try runArrangement(&first, null),
                .solids => _ = try runSolids(&first, null),
            }
            var scripted: ScriptedSource = .{ .draws = first.draws.items };
            var again: Recording(*ScriptedSource) = .{ .inner = &scripted };
            defer again.deinit();
            switch (kind) {
                .chain => _ = try runChain(&again, null, .polygons),
                .circles => _ = try runChain(&again, null, .circles),
                .chords => try checkFreeFormChords(&again),
                .overlay => _ = try runArrangement(&again, null),
                .solids => _ = try runSolids(&again, null),
            }
            try testing.expectEqualSlices(i64, first.draws.items, again.draws.items);
        }
    }
    // A line of every kind read as the test reads a file's (`replayed`), ending as its run
    // did on its draws exactly, so a wrong arm of `replayed` fails (a chain line run as a
    // circles chain takes other draws, fewer or more); the circles line one that placed a
    // circle touching another, outside or inside it, in a chain that reached its checks
    for (std.enums.values(ReplayKind)) |kind| {
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(talloc.allocator());
        var recorded: Recording(*RandomSource) = .{ .inner = &source };
        defer recorded.deinit();
        const outcome = for (0..PLAYBACK_TOUCH_TRIES) |_| {
            var tally: RefusalTally = .{};
            recorded.draws.clearRetainingCapacity();
            const ended = try recordKind(&recorded, kind, &tally);
            if (kind != .circles or tally.touches.get(.outside) + tally.touches.get(.inside) > 0) break ended;
        } else {
            std.debug.print("no outside or inside touch in {d} circles chains\n", .{PLAYBACK_TOUCH_TRIES});
            return error.TestUnexpectedResult;
        };
        try line.appendSlice(talloc.allocator(), @tagName(kind));
        for (recorded.draws.items) |v| try line.print(talloc.allocator(), " {d}", .{v});
        errdefer std.debug.print("the line that played back otherwise: {s}\n", .{line.items});
        const again = try replayed(line.items);
        try testing.expectEqual(outcome, again.outcome);
        try testing.expectEqual(recorded.draws.items.len, again.draws);
    }
    try testing.expectError(error.InvalidReplay, replayLine("ball 1 2 3"));
    try testing.expectError(error.InvalidReplay, replayLine("chain 1 x"));
}

/// A run of `kind` from `source`, its refusals and touches into `tally`: the playback
/// test's own calls, apart from `replayed`'s, so a wrong arm there differs from them.
fn recordKind(source: anytype, kind: ReplayKind, tally: *RefusalTally) !Outcome {
    return switch (kind) {
        .chain => try runChain(source, tally, .polygons),
        .circles => try runChain(source, tally, .circles),
        .chords => checked: {
            try checkFreeFormChords(source);
            break :checked .checked;
        },
        .overlay => try runArrangement(source, tally),
        .solids => try runSolids(source, tally),
    };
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
    var inputs: [MAX_INPUTS][]const overlay_mod.InputEdge = undefined;
    for (given[0..n_inputs], inputs[0..n_inputs]) |g, *i| i.* = g.items;
    // The arrangement again with its inputs reordered (`oracle.expectReorderedArrangement`;
    // the seed the inputs' own: no draw of its own) ends as it does
    const seed = test_reorder.edgesSeed(inputs[0..n_inputs], oracle.OVERLAY_SEED_TAG);
    o.run() catch |err| {
        if (FUZZ_REORDER and err != error.OutOfMemory) try oracle.expectReorderedArrangement(tol, 0, inputs[0..n_inputs], null, err, seed);
        return refuse(refused, err);
    };
    try expectWeighed(&o, own_area[0..n_inputs], perimeter[0..n_inputs]);
    try expectLabels(&o, inputs[0..n_inputs]);
    if (FUZZ_REORDER) try oracle.expectReorderedArrangement(tol, 0, inputs[0..n_inputs], &o, null, seed);
    try expectArrangementMovedWhole(source, inputs[0..n_inputs]);
    try expectArrangementMirrored(&o, inputs[0..n_inputs]);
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

/// The arrangement `o` made of `inputs`, again mirrored in x and in y (each arc's sense
/// reversed): planar, labelled and weighed as the arrangement is, with as many vertices,
/// edges and faces (a mirror rounds nothing; the audit of 2026-12-06, D: D1 and D5 were
/// found by mirroring alone). Find hk's class, a cluster of vertices nearer than twice
/// the zone (M5: refused, not merged; D5), is documented, not a failure: the mirror may
/// refuse it `TooMany` from the cut passes (a vertex decided onto an edge lies within the
/// zone of a sibling piece's line, the passes cut back and forth to their limit one way
/// and settle the other), and its counts are not compared where either map has two
/// vertices that near (three crossings within 1.2 zones of one another were two vertices
/// in place and one mirrored). Any other refusal of the mirror fails.
fn expectArrangementMirrored(o: *const overlay_mod.Overlay, inputs: []const []const overlay_mod.InputEdge) !void {
    for (0..2) |axis| {
        errdefer std.debug.print("mirrored in {c}\n", .{@as(u8, if (axis == 0) 'x' else 'y')});
        var mirrored = overlay_mod.Overlay.init(talloc.allocator(), tol);
        defer mirrored.deinit();
        var own_area: [MAX_INPUTS]f64 = @splat(0);
        var perimeter: [MAX_INPUTS]f64 = @splat(0);
        var given: [MAX_INPUTS]std.ArrayList(overlay_mod.InputEdge) = @splat(.empty);
        defer for (&given) |*g| g.deinit(talloc.allocator());
        for (inputs, 0..) |edges_k, k| {
            _ = try mirrored.addInput();
            for (edges_k) |e| {
                var m: overlay_mod.InputEdge = .{ .a = mirroredPoint(e.a, axis), .b = mirroredPoint(e.b, axis) };
                if (e.arc) |arc| m.arc = .{ .c = mirroredPoint(arc.c, axis), .r = arc.r, .ccw = !arc.ccw };
                try mirrored.addEdge(m);
                try given[k].append(talloc.allocator(), m);
                own_area[k] += greenTerm(m, given[k].items[0].a) / 2;
                perimeter[k] += edgeLength(m);
            }
        }
        mirrored.run() catch |err| {
            if (err == error.TooMany) continue;
            return err;
        };
        try expectWeighed(&mirrored, own_area[0..inputs.len], perimeter[0..inputs.len]);
        var mirrored_inputs: [MAX_INPUTS][]const overlay_mod.InputEdge = undefined;
        for (given[0..inputs.len], mirrored_inputs[0..inputs.len]) |g, *i| i.* = g.items;
        try expectLabels(&mirrored, mirrored_inputs[0..inputs.len]);
        if (try clustered(o) or try clustered(&mirrored)) continue;
        const counts = [3]usize{ o.points.items.len, o.edges.items.len, o.faces.items.len };
        try testing.expectEqual(counts, [3]usize{ mirrored.points.items.len, mirrored.edges.items.len, mirrored.faces.items.len });
    }
}

/// Whether two of `o`'s vertices lie nearer than twice the zone (find hk's cluster class,
/// `expectArrangementMirrored`).
fn clustered(o: *const overlay_mod.Overlay) !bool {
    const by_x = try talloc.allocator().alloc(Vec2, o.points.items.len);
    defer talloc.allocator().free(by_x);
    for (o.points.items, by_x) |p, *q| q.* = .{ p[0], p[1] };
    std.mem.sort(Vec2, by_x, {}, struct {
        fn less(_: void, a: Vec2, b: Vec2) bool {
            return a[0] < b[0];
        }
    }.less);
    for (by_x, 0..) |p, i| for (by_x[i + 1 ..]) |q| {
        if (q[0] - p[0] >= tol.xsect) break;
        if (std.math.hypot(q[0] - p[0], q[1] - p[1]) < tol.xsect) return true;
    };
    return false;
}

/// `p` mirrored in the axis `axis` (0: x, 1: y), its coordinate along it negated.
fn mirroredPoint(p: Vec2, axis: usize) Vec2 {
    var q = p;
    q[axis] = -q[axis];
    return q;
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
pub fn expectLabels(o: *const overlay_mod.Overlay, inputs: []const []const overlay_mod.InputEdge) !void {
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
pub fn expectWeighed(o: *const overlay_mod.Overlay, own_area: []const f64, perimeter: []const f64) !void {
    try @import("sketch/overlay_test.zig").expectPlanarMap(o);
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

/// One closed ring of an arrangement into `out`: a circle as two or four arcs about a fine-
/// grid point, or a polygon of fine-grid points whose edges are lines or, one in
/// `ARC_ONE_IN`, arcs; zero-length edges left out. Returns how many edges.
fn arrangementRing(source: anytype, out: *[MAX_POINTS]overlay_mod.InputEdge) !usize {
    if (source.valueRangeAtMost(u8, 0, CIRCLE_ONE_IN - 1) == 0) return circleRing(source, out[0..4]);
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

/// A whole circle into `out`, as two or four arcs about a fine-grid point (one in
/// `NUDGE_ONE_IN` a rounding off it) of one of `RADII`, either way round: tangent to grid
/// lines and to other such circles often. Returns how many arcs.
fn circleRing(source: anytype, out: *[4]overlay_mod.InputEdge) usize {
    const c = finePoint(source);
    const r = RADII[source.index(RADII.len)];
    return circleAbout(source, c, r, out);
}

/// The circle about `c` of radius `r` into `out`, as two or four arcs (from +x), either way
/// round. Returns how many arcs.
fn circleAbout(source: anytype, c: Vec2, r: f64, out: *[4]overlay_mod.InputEdge) usize {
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

/// A point of the fine grid, one in `NUDGE_ONE_IN` moved a rounding off it in x.
fn finePoint(source: anytype) Vec2 {
    var p: Vec2 = .{ @as(f64, @floatFromInt(source.valueRangeAtMost(i32, 0, FINE_GRID))) / FINE_SCALE, @as(f64, @floatFromInt(source.valueRangeAtMost(i32, 0, FINE_GRID))) / FINE_SCALE };
    if (source.valueRangeAtMost(u8, 1, NUDGE_ONE_IN) == 1) p[0] = std.math.nextAfter(f64, p[0], std.math.inf(f64));
    return p;
}

/// `θ − sin θ` for the oracles, on its own terms and not the kernel's (`curves.segmentTerm`):
/// the difference of the two in f64 has none of its digits for a shallow arc (`θ³/6` under
/// the rounding of `θ`), so the sine's series past its first term, in f128, for an angle
/// under a radian, and the difference where the two are apart. An angle that is no number is
/// a failure here: the series would never end on it, and an area read from it would pass
/// every comparison with a slack.
fn sweepLessSine(theta: f64) f64 {
    if (std.math.isNan(theta)) @panic("an arc's sweep is not a number");
    if (theta >= 1) return theta - @sin(theta);
    const t: f128 = theta;
    var term: f128 = t * t * t / 6;
    var sum: f128 = 0;
    var n: f128 = 4;
    while (sum + term != sum) : (n += 2) {
        sum += term;
        term = -term * t * t / (n * (n + 1));
    }
    return @floatCast(sum);
}

/// Twice the edge's share of the area its cycles enclose (the overlay's `areaTerm` on an
/// input edge): the chord's cross product about `from`, a point of its input (summed over
/// closed rings, the same about any point; about a near one, rounded as little), plus an
/// arc's segment by its turn.
pub fn greenTerm(e: overlay_mod.InputEdge, from: Vec2) f64 {
    var twice = overlay_mod.chordTerm(e.a, e.b, from);
    if (e.arc) |arc| {
        const theta = overlay_mod.arcSweep(e.a, e.b, arc);
        const segment = arc.r * arc.r * sweepLessSine(theta);
        twice += if (arc.ccw) segment else -segment;
    }
    return twice;
}

pub fn edgeLength(e: overlay_mod.InputEdge) f64 {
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

/// The rings a chain's sheets are drawn from: polygons of grid points alone (the `chain`
/// kind), or with one ring in `CIRCLE_ONE_IN` a whole circle (`Touchable.ring`, the
/// `circles` kind). A `chain` line draws nothing of the circles: its draws are as they were.
const ChainRings = enum {
    polygons,
    circles,

    fn kind(self: ChainRings) ReplayKind {
        return switch (self) {
            .polygons => .chain,
            .circles => .circles,
        };
    }
};

/// The ways a `circles` chain's circle is placed touching what the chain drew before it.
/// Exact between circles about fine-grid points (their centres the sum or difference of
/// their radii apart along an axis) and on a side along an axis; on a slanted side tangent
/// to rounding (the side's normal off by about 1e-16, the circle crossing the side at two
/// points some 2e-8 apart, within the zone).
const Touch = enum {
    /// Outside another circle: their centres the sum of their radii apart.
    outside,
    /// Inside or around another circle: their centres the difference apart.
    inside,
    /// The same circle again (drawn inside another of its radius): no tangency.
    coincident,
    /// A polygon's side, from either side of it, at its middle.
    side,
};

/// What a `circles` chain has drawn so far for a later circle to touch: its circles and
/// its polygons' straight sides as drawn (`TOUCHABLE_SIDES_PER_SHEET` of a sheet), of
/// every sheet made so far and of the sheet being drawn (so the operands of a boolean
/// touch too; a refused sheet's rings are dropped). They are the rings drawn, not the
/// chain's sheet after an offset or a hull moved its boundary. And how many circles it
/// placed touching them, by `Touch`: of the sheet being drawn, and of the sheets made.
const Touchable = struct {
    circles: [TOUCHABLE_MOST]struct { c: Vec2, r: f64 } = undefined,
    circle_count: usize = 0,
    sides: [TOUCHABLE_MOST][2]Vec2 = undefined,
    side_count: usize = 0,
    sheet_sides: usize = 0,
    /// The circles and sides kept when the last sheet was made: a sheet refused leaves
    /// none of its rings to touch.
    made_circles: usize = 0,
    made_sides: usize = 0,
    drawing: std.EnumArray(Touch, usize) = .initFill(0),
    touches: std.EnumArray(Touch, usize) = .initFill(0),

    /// A sheet's rings begin: the rings of a sheet before it that was refused are dropped,
    /// so a circle touches only rings of sheets made.
    fn beginSheet(self: *Touchable) void {
        self.circle_count = self.made_circles;
        self.side_count = self.made_sides;
        self.sheet_sides = 0;
        self.drawing = .initFill(0);
    }

    /// The sheet was made: its touches count, and its rings stay to be touched.
    fn sheetMade(self: *Touchable) void {
        for (std.enums.values(Touch)) |touch| self.touches.getPtr(touch).* += self.drawing.get(touch);
        self.made_circles = self.circle_count;
        self.made_sides = self.side_count;
    }

    /// A whole circle into `out`: one in `TOUCH_ONE_IN`, once there is something to touch,
    /// placed touching it (`touching`), else `circleRing`'s. Returns how many arcs.
    fn ring(self: *Touchable, source: anytype, out: *[4]overlay_mod.InputEdge) usize {
        const targets = self.circle_count + self.side_count;
        const n = if (targets > 0 and source.valueRangeAtMost(u8, 0, TOUCH_ONE_IN - 1) == 0) self.touching(source, targets, out) else circleRing(source, out);
        const arc = out[0].arc.?;
        if (self.circle_count < TOUCHABLE_MOST) {
            self.circles[self.circle_count] = .{ .c = arc.c, .r = arc.r };
            self.circle_count += 1;
        }
        return n;
    }

    /// A circle of one of `RADII` touching one of the `targets` kept: outside or inside a
    /// circle, along one of `TOUCH_AXES`, or a side at its middle, from either side.
    fn touching(self: *Touchable, source: anytype, targets: usize, out: *[4]overlay_mod.InputEdge) usize {
        const target = source.index(targets);
        const r = RADII[source.index(RADII.len)];
        const outward = source.valueRangeAtMost(u8, 0, 1) == 0;
        var c: Vec2 = undefined;
        if (target < self.circle_count) {
            const other = self.circles[target];
            const axis = TOUCH_AXES[source.index(TOUCH_AXES.len)];
            c = vec.add2(other.c, vec.scale2(axis, if (outward) other.r + r else @abs(other.r - r)));
            self.drawing.getPtr(if (outward) .outside else if (other.r == r) .coincident else .inside).* += 1;
        } else {
            const side = self.sides[target - self.circle_count];
            const along = vec.sub2(side[1], side[0]);
            const normal = vec.scale2(vec.perp2(along), 1 / vec.length2(along));
            const middle = vec.add2(side[0], vec.scale2(along, 0.5));
            c = vec.add2(middle, vec.scale2(normal, if (outward) r else -r));
            self.drawing.getPtr(.side).* += 1;
        }
        return circleAbout(source, c, r, out);
    }

    /// A polygon's side, kept when it is straight and has a length.
    fn addSide(self: *Touchable, edge: primitives.OutlineEdge) void {
        if (edge.arc != null or (edge.a[0] == edge.b[0] and edge.a[1] == edge.b[1])) return;
        if (self.side_count == TOUCHABLE_MOST or self.sheet_sides == TOUCHABLE_SIDES_PER_SHEET) return;
        self.sides[self.side_count] = .{ edge.a, edge.b };
        self.side_count += 1;
        self.sheet_sides += 1;
    }
};

/// One generated chain of `rings`, its refusals into `tally`, and, when it reached its
/// checks, the touches of its sheets made.
fn runChain(smith: anytype, tally: ?*RefusalTally, rings: ChainRings) !Outcome {
    var touchable: Touchable = .{};
    const outcome = try chainRun(smith, tally, if (rings == .circles) &touchable else null);
    if (tally) |t| if (outcome == .checked) for (std.enums.values(Touch)) |touch| {
        t.touches.getPtr(touch).* += touchable.touches.get(touch);
    };
    return outcome;
}

/// `runChain`'s run, its circles drawn by `drawn` (a `circles` chain's).
fn chainRun(smith: anytype, tally: ?*RefusalTally, drawn: ?*Touchable) !Outcome {
    var log: Log = .{};
    defer log.text.deinit(talloc.allocator());
    errdefer std.debug.print("the chain that failed:\n{s}", .{log.text.items});
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    defer if (tally) |t| t.add(&diag);

    var current = (try sheet(smith, &log, &diag, drawn)) orelse return .refused;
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
                var other = (try sheet(smith, &log, &diag, drawn)) orelse continue;
                defer other.deinit();
                const op = pick(boolean.Op, smith);
                try log.add("  {s}\n", .{@tagName(op)});
                try expectAreaIdentities(&current, &other, &diag);
                const operands = [_]*const Body{ &current, &other };
                const mark = diag.findings.items.len;
                var result = boolean.boolean(talloc.allocator(), &operands, op, .{}, &diag) catch |err| {
                    if (FUZZ_REORDER) try expectReorderedRefusal(&operands, .{ .boolean = op }, err, &diag, mark);
                    return clean(err);
                };
                errdefer result.deinit();
                try expectSound(&result, &diag);
                if (FUZZ_REORDER) try oracle.expectReordered(&operands, .{ .boolean = op }, &result, null, oracle.reorderSeed(&operands, .{ .boolean = op }));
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
                const sheet_op: oracle.SheetOp = .{ .offset = .{ .delta = delta, .join = join, .limit = limit } };
                const mark = diag.findings.items.len;
                var result = offset.offset(talloc.allocator(), &current, delta, join, limit, .{}, &diag) catch |err| {
                    if (FUZZ_REORDER) try expectReorderedRefusal(&.{&current}, sheet_op, err, &diag, mark);
                    return clean(err);
                };
                errdefer result.deinit();
                try expectSound(&result, &diag);
                if (FUZZ_REORDER) try oracle.expectReordered(&.{&current}, sheet_op, &result, null, oracle.reorderSeed(&.{&current}, sheet_op));
                // Shrunk, the sheet holds its result; grown, the result holds the sheet
                if (delta < 0) try expectWithin(&result, &current, &diag) else try expectWithin(&current, &result, &diag);
                if (join == .round) {
                    try expectMinkowski(&current, &result, delta, &diag);
                    try expectRoundOffset(&current, &result, delta, &diag);
                }
                try steps.append(talloc.allocator(), .{ .offset = .{ .delta = delta, .join = join, .limit = limit } });
                current.deinit();
                current = result;
            },
            .hull => {
                try log.add("  hull\n", .{});
                const mark = diag.findings.items.len;
                var result = hull.hull(talloc.allocator(), &.{&current}, .{}, &diag) catch |err| {
                    if (FUZZ_REORDER) try expectReorderedRefusal(&.{&current}, .hull, err, &diag, mark);
                    return clean(err);
                };
                errdefer result.deinit();
                try expectSound(&result, &diag);
                if (FUZZ_REORDER) try oracle.expectReordered(&.{&current}, .hull, &result, null, oracle.reorderSeed(&.{&current}, .hull));
                // A hull holds its own vertices and is convex
                try expectConvex(&result, &diag);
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
    // The chain again with every sheet reordered (its loops in another order and started
    // elsewhere, a union's and an intersection's sheets either way round; the seed the
    // result's points: no draw of its own), its result this one's
    if (FUZZ_REORDER) try expectSheetChainReordered(&first, steps.items, &current);
    return .checked;
}

/// A step of a sketch chain refused with `err` (its findings in `diag` from `mark`): the
/// step again on its inputs reordered refused with the same code (`oracle.expectReordered`).
fn expectReorderedRefusal(sheets: []const *const Body, op: oracle.SheetOp, err: anyerror, diag: *const Diagnostics, mark: usize) !void {
    if (err == error.OutOfMemory) return err;
    try oracle.expectReordered(sheets, op, null, oracle.failureSince(diag, mark), oracle.reorderSeed(sheets, op));
}

/// The sketch chain from `first` by `steps` to `result`, again reordered
/// (`oracle.expectReorderedChain`), seeded by the result's points.
fn expectSheetChainReordered(first: *const Body, steps: []const SheetStep, result: *const Body) !void {
    const chain = try talloc.allocator().alloc(oracle.SheetChainStep, steps.len);
    defer talloc.allocator().free(chain);
    for (steps, chain) |*step, *c| c.* = switch (step.*) {
        .boolean => |*s| .{ .op = .{ .boolean = s.op }, .other = &s.other },
        .offset => |s| .{ .op = .{ .offset = .{ .delta = s.delta, .join = s.join, .limit = s.limit } } },
        .hull => .{ .op = .hull },
    };
    try oracle.expectReorderedChain(first, chain, result, test_reorder.bodiesSeed(&.{ first, result }, steps.len));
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
/// exactly (D26; `expectArrangementMovedWhole`). A hull of a sheet with arcs is checked
/// as any step: it keeps its arcs, decided by nothing of the frame (it took each arc's
/// extreme points along the axes, which a turn moved, and ended the check: the fuzzer,
/// 2026-11-14, 16.52 turned, 17.19 not; the exact hull since 2026-12-11). A step the
/// moved chain refuses is clean (D27: a distance near the tolerance moves by a rounding,
/// at most onto the refused side), and the chain's result moved alone may be refused by
/// the overlap rule so (`expectMovedSheet`), as a sheet a step of the moved chain made may
/// be at the tolerance alone (`expectMovedStep`); a failure is a find.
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
        try expectMovedStep(&next, diag);
        std.mem.swap(Body, &moved, &next);
    }
    const a = (try mass.mass(result, .{}, diag)).area;
    const am = (try mass.mass(&moved, .{}, diag)).area;
    const close = try weldingSlack(result, diag) + IDENTITY_CLOSE * @max(a, 1) + try moveRounding(result, vec.length2(shift), diag);
    errdefer std.debug.print("moved whole: area {d}; the chain's: {d}\n", .{ am, a });
    try testing.expectApproxEqAbs(a, am, close);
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
pub fn clean(err: anyerror) anyerror!Outcome {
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
    /// The circles the `circles` chains placed touching what they drew before, by `Touch`,
    /// in sheets made in chains that reached their checks: no refusal, the sweep's reach.
    touches: std.EnumArray(Touch, usize) = .initFill(0),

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
/// null when the rings make no region (a clean refusal); with `drawn` (a `circles`
/// chain's), a ring now and then a whole circle (`Touchable.ring`), and the polygons' sides
/// kept in it. The rings are logged, an arc as its bulge after the point it leaves (`~0.5`
/// or `~-1`, clockwise with a trailing `c`), a circle as its centre and radius.
fn sheet(smith: anytype, log: *Log, diag: *Diagnostics, drawn: ?*Touchable) !?Body {
    const ring_count = smith.valueRangeAtMost(u8, 1, MAX_RINGS);
    var points: [MAX_POINTS]Vec2 = undefined;
    var ring_edges: [MAX_RINGS * MAX_POINTS]primitives.OutlineEdge = undefined;
    var rings: [MAX_RINGS][]const primitives.OutlineEdge = undefined;
    var used: usize = 0;
    try log.add("sheet of {d} rings:", .{ring_count});
    if (drawn) |t| t.beginSheet();
    for (0..ring_count) |r| {
        if (drawn != null and smith.valueRangeAtMost(u8, 0, CIRCLE_ONE_IN - 1) == 0) {
            const n = drawn.?.ring(smith, ring_edges[used..][0..4]);
            const arc = ring_edges[used].arc.?;
            try log.add(" circle about ({d}, {d}) r {d} in {d} arcs{s};", .{ arc.c[0], arc.c[1], arc.r, n, if (arc.ccw) "" else " c" });
            rings[r] = ring_edges[used .. used + n];
            used += n;
            continue;
        }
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
            if (drawn) |t| t.addSide(edge);
        }
        rings[r] = ring_edges[used .. used + n];
        used += n;
        try log.add(";", .{});
    }
    try log.add("\n", .{});
    const seed = test_reorder.edgesSeed(rings[0..ring_count], oracle.OUTLINES_SEED_TAG);
    const mark = diag.findings.items.len;
    var made = primitives.outlines(talloc.allocator(), tol, rings[0..ring_count], diag) catch |err| {
        _ = try clean(err);
        // The rings reordered refused alike
        if (FUZZ_REORDER) try oracle.expectReorderedOutlines(tol, rings[0..ring_count], null, oracle.failureSince(diag, mark), seed);
        return null;
    };
    errdefer made.deinit();
    if (FUZZ_REORDER) try oracle.expectReorderedOutlines(tol, rings[0..ring_count], &made, null, seed);
    if (drawn) |t| t.sheetMade();
    return made;
}

/// The sheet passes every rule of the checker and the overlap rule (sketch/overlap.zig),
/// and has an area unless it is the empty sheet (a boolean's empty result).
pub fn expectSound(body: *const Body, diag: *Diagnostics) !void {
    return expectSheet(body, .none, diag);
}

/// A made sheet under a rigid move (`transform` made it): `expectSound`, or the overlap
/// rule's refusal by design. A distance at the tolerance moves by a rounding, at most onto
/// the refused side (D27: a point 3.95e-10 past the zone of a line, decided in place by a
/// band of 7.7e-14, read at the zone to rounding 3.6e6 out, where the band is 4.3e-8; find
/// ej, 2026-11-27), as the chain moved whole may be refused (`expectSheetMovedWhole`) and
/// a moved solid by its rules (`oracle.expectMovedSolid`, find do); the rule failing
/// (`NotValid`) is a find.
pub fn expectMovedSheet(body: *const Body, diag: *Diagnostics) !void {
    return expectSheet(body, .clean, diag);
}

/// A sheet a step of a chain moved whole made: `expectSound`, or the overlap rule's refusal
/// at the tolerance alone (D27, `at_tolerance`); any other refusal of the rule, and the rule
/// failing, is a find. An operation decides every feature its overlay sees, but a sheet's
/// arc is split at its circle's seam (D7) as the sheet is built, after the overlay, and
/// where the seam falls goes by the turn. A round join's arc of radius 0.5 crossing a line
/// 4e-5 inside its circle, turned at the angular tolerance (`1 − cos θ` = 1e-4), had its
/// seam on it 5e-5 in, the zone from the line exactly (measured 1e-5 less 6.3e-16, D27's
/// band 7.1e-14); in place the seam was the arc's end and no vertex of it. The region was
/// the same to 1e-12, and the rule decided the seam on and off the line either side of the
/// band: refused at the band in one frame alone (find ig; at-band frame differences are
/// M5's, Leo 2026-12-02).
pub fn expectMovedStep(body: *const Body, diag: *Diagnostics) !void {
    return expectSheet(body, .at_tolerance, diag);
}

/// The overlap rule's refusals a sheet check takes as clean: none (`expectSound`), any by
/// design (`expectMovedSheet`), or one at the tolerance (`expectMovedStep`).
const SheetRefusal = enum { none, clean, at_tolerance };

fn expectSheet(body: *const Body, refusal: SheetRefusal, diag: *Diagnostics) !void {
    var report = try check.run(talloc.allocator(), body, .global);
    defer report.deinit(talloc.allocator());
    if (!report.ok()) {
        std.debug.print("the checker: {f}\n", .{report.first().?});
        return error.ResultNotValid;
    }
    // No two faces over one region (the rule the checker cannot run: it needs the overlay)
    overlap.check(talloc.allocator(), body, diag) catch |err| {
        switch (refusal) {
            .none => {},
            .clean => if (oracle.clean(err)) |_| return else |_| {},
            .at_tolerance => if (err == error.Degenerate and diag.findings.items[diag.findings.items.len - 1].code == .at_tolerance) return,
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
pub fn expectSolidMesh(sheet_body: *const Body, height: f64, diag: *Diagnostics) !void {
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
    try step_audit.expectAudited(&solid);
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
pub fn expectSliced(solid: *const Body, diag: *Diagnostics) !void {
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
            .line, .ellipse, .nurbs => continue,
        };
        const theta = 2 * std.math.pi / @as(f64, @floatFromInt(resolution.segmentsFor(circle.r)));
        const segments: f64 = @floatFromInt(edge_points.of(.of(i)).len - 1);
        bound += segments * 0.5 * circle.r * circle.r * sweepLessSine(theta);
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

/// A round offset is the sheet's Minkowski sum with a disc of radius `delta` (its
/// difference, shrunk), so its area keeps Brunn–Minkowski's bound, √A' ≥ √A + |δ|√π grown
/// and √A' ≤ √A − |δ|√π shrunk, to the welding's slack of both sheets (the identities'
/// slack, in area): an empty result of a sheet that is not fails it grown and keeps it
/// shrunk (the bound is an upper one; `expectRoundOffset` asks whether the shrunk sheet
/// should have been empty). A loop the band left unswept keeps its area
/// and fails it: a whole circle through one real vertex, its run merged to one point,
/// which the overlay took for no edge (two unit discs touching, grown 0.1, kept 2π, the
/// bound 7.20; the review of find km's fix, f8d66b0b).
pub fn expectMinkowski(before: *const Body, result: *const Body, delta: f64, diag: *Diagnostics) !void {
    // The empty sheet's offset is empty, the bound for non-empty sets
    if (before.counts().faces == 0) return;
    const a = (try mass.mass(before, .{}, diag)).area;
    const a_result = (try mass.mass(result, .{}, diag)).area;
    const slack = try weldingSlack(before, diag) + try weldingSlack(result, diag) + IDENTITY_CLOSE * @max(a, 1);
    const reach = @abs(delta) * @sqrt(std.math.pi);
    errdefer std.debug.print("offset {d}: area {d}, the sheet's {d}, slack {d}\n", .{ delta, a_result, a, slack });
    if (delta > 0) {
        const least = (@sqrt(a) + reach) * (@sqrt(a) + reach);
        try testing.expect(a_result + slack >= least);
    } else {
        const most = @max(@sqrt(a) - reach, 0);
        try testing.expect(a_result <= most * most + slack);
    }
}

/// A round offset's boundary is the set of points `|delta|` from the sheet's on the
/// offset side (outside grown, inside shrunk): the Minkowski sum's boundary from the
/// sheet, its difference's from the complement. Both ways round:
/// - every point of the result's boundary lies that far from the sheet's, read at
///   `ROUND_OFFSET_SAMPLES` points along each edge (an arc's on the arc) and at the point
///   of each edge nearest each vertex of the sheet (where the distance to the sheet's
///   edges dips between samples), against the sheet's edges exactly
///   (`query.boundaryDistance`), and on the offset side where clear of the boundary;
/// - every point the sheet's boundary moves to by `delta`, along each edge's normal at as
///   many points and about each vertex along its fan (`ROUND_OFFSET_FAN` directions
///   between its edges' normals), lies on the result's boundary where it is a true point
///   of the offset's boundary (`Reading.expectMoved`). Read only the first way, a result
///   that dropped a whole loop passed (a frame less two holes grown 0.3, one hole filled:
///   28.7434 against 28.6177; the review of a21545d0); read along the normals alone, a
///   loop of vertex arcs alone (four squares about a hole their corners' arcs bound, the
///   hole filled) passed, and an empty result passed everything (the review of 008574b1:
///   an empty result's boundary is nowhere, every point infinitely far from it).
/// To two zones of the sheets' tolerance (a vertex the weld moved within the zone, a
/// join left out where its ends lie within the zone) and the rounding where the sheets
/// lie (`MOVE_ROUNDING_ULPS` at their reach); the sides and the second way only past
/// twice that. A part of the offset thinner than twice (margin − slack), across or along,
/// is not asked for (`ROUND_OFFSET_MARGIN_SLACKS`). Brunn–Minkowski's bound (`expectMinkowski`) let pass a hole of two
/// touching discs left unswept in a large square (19.75 grown 0.1 where 20.94 is exact;
/// the review of find km's fix).
pub fn expectRoundOffset(before: *const Body, result: *const Body, delta: f64, diag: *Diagnostics) !void {
    // The reach of the sheets, the empty result's none (its boundary is nowhere, every
    // point infinitely far from it, so a sheet's moved point never lies on it)
    var reach: f64 = 0;
    for ([_]*const Body{ before, result }) |b| if (b.counts().faces > 0) {
        const box = try bbox.bodyBounds(b);
        reach = @max(reach, @max(vec.length(box.min), vec.length(box.max)));
    };
    const zone = @max(before.tol.zone, result.tol.zone);
    const slack = 2 * zone + MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * (reach + @abs(delta));
    var sheet_edges = try edgesOf(before, diag);
    defer sheet_edges.deinit();
    var made = try edgesOf(result, diag);
    defer made.deinit();
    const clear = @abs(delta) > 2 * slack;
    // The result's boundary from the sheet's
    for (made.edges) |edge| {
        for (0..ROUND_OFFSET_SAMPLES + 1) |k| try expectOffsetPoint(before, edgePoint(edge, @as(f64, @floatFromInt(k)) / ROUND_OFFSET_SAMPLES), delta, slack, clear, diag);
        for (sheet_edges.edges) |sheet_edge| try expectOffsetPoint(before, nearestOn(edge, sheet_edge.a), delta, slack, clear, diag);
    }
    if (!clear) return;
    // The sheet's boundary moved by `delta`: along each edge's normal, and about each
    // vertex along the directions between its two edges' normals (its fan, where the
    // corner opens on the offset side); the sheet lies to the left of its edges, out is to
    // the right
    const reading: Reading = .{ .before = before, .result = result, .delta = delta, .slack = slack, .margin = ROUND_OFFSET_MARGIN_SLACKS * slack, .diag = diag };
    for (sheet_edges.edges, 0..) |edge, i| {
        for (0..ROUND_OFFSET_SAMPLES + 1) |k| {
            const t = @as(f64, @floatFromInt(k)) / ROUND_OFFSET_SAMPLES;
            try reading.expectMoved(edgePoint(edge, t), rightOf(edgeTangent(edge, t)));
        }
        const n1 = rightOf(edgeTangent(edge, 1));
        const n2 = rightOf(edgeTangent(sheet_edges.edges[sheet_edges.next(i)], 0));
        for (1..ROUND_OFFSET_FAN) |k| {
            const s = @as(f64, @floatFromInt(k)) / ROUND_OFFSET_FAN;
            const u = vec.normalized2(vec.add2(vec.scale2(n1, 1 - s), vec.scale2(n2, s))) orelse continue;
            try reading.expectMoved(edge.b, u);
        }
    }
}

/// The right normal of a unit tangent (out of a sheet the edge has on its left).
fn rightOf(tangent: Vec2) Vec2 {
    return .{ tangent[1], -tangent[0] };
}

/// The second way of `expectRoundOffset`: a sheet's point moved onto the offset's boundary
/// lies on the result's.
const Reading = struct {
    before: *const Body,
    result: *const Body,
    delta: f64,
    slack: f64,
    margin: f64,
    diag: *Diagnostics,

    /// `p` moved by `delta` along unit `out` (out of the sheet), where that is a true
    /// point of the offset's boundary: on the offset side, `|delta|` from the sheet's
    /// boundary, and the point a margin further that far plus the margin (no point a part
    /// shrank to or a hole closed at, nor one moved past the offset's boundary, a fan's
    /// direction where the corner does not open). Then it lies on the result's boundary.
    fn expectMoved(self: Reading, p: Vec2, out: Vec2) !void {
        const q = vec.addScaled2(p, out, self.delta);
        const further = vec.addScaled2(p, out, self.delta + std.math.sign(self.delta) * self.margin);
        if (@abs(try query.boundaryDistance(self.before, q, self.diag) - @abs(self.delta)) > self.slack) return;
        if (@abs(try query.boundaryDistance(self.before, further, self.diag) - (@abs(self.delta) + self.margin)) > self.slack) return;
        // On the offset side (a pinch's point moved along one side's normal into the other)
        if (try query.contains(self.before, q, 0, self.diag) != (self.delta < 0)) return;
        const distance = try query.boundaryDistance(self.result, q, self.diag);
        errdefer std.debug.print("offset {d}: the sheet's point ({e}, {e}) moved to ({e}, {e}) lies {e} from the result's boundary, slack {e}\n", .{ self.delta, p[0], p[1], q[0], q[1], distance, self.slack });
        try testing.expect(distance <= self.slack);
    }
};

/// How many pieces a vertex's fan is read in by `expectRoundOffset` (the directions
/// between, not its edges' normals, which the edges read).
const ROUND_OFFSET_FAN = 4;
/// How far past the offset `expectRoundOffset` reads a sheet's moved point to tell a true
/// point of the offset's boundary, in slacks. The further point is asked to lie the
/// margin farther from the sheet's boundary to within a slack, so a point on the medial
/// axis passes when the margin is a slack: a strip exactly `2|d|` wide (or within the
/// zone of it) shrunk by `d` was asked for along its ridge, and the kernel's right empty
/// or dropped result failed (a 1 by 6 rectangle shrunk 0.5; the review of c7cccb57,
/// three chains of 60K). The kernel drops a strip under a zone wide, refuses one of one to
/// two and keeps one from about 2.05 zones, so two slacks (four zones) is safe. A part of
/// the offset thinner than twice (margin − slack), two slacks, across or along (a ridge)
/// is not asked for, the design's limit.
const ROUND_OFFSET_MARGIN_SLACKS = 2;

/// How many pieces each edge is read in by `expectRoundOffset` (its ends and the points
/// between).
const ROUND_OFFSET_SAMPLES = 8;

/// A point of a round offset's boundary `p`: `|delta|` from the sheet's boundary, and on
/// the offset side when `clear` of it.
fn expectOffsetPoint(before: *const Body, p: Vec2, delta: f64, slack: f64, clear: bool, diag: *Diagnostics) !void {
    const distance = try query.boundaryDistance(before, p, diag);
    errdefer std.debug.print("offset {d}: a point of its boundary ({e}, {e}) lies {e} from the sheet's, slack {e}\n", .{ delta, p[0], p[1], distance, slack });
    try testing.expect(@abs(distance - @abs(delta)) <= slack);
    if (!clear) return;
    try testing.expectEqual(delta < 0, try query.contains(before, p, 0, diag));
}

/// A sheet's edges as its loops run them, and where each loop starts (which `talloc`
/// owns).
const Edges = struct {
    edges: []overlay_mod.InputEdge,
    starts: []usize,

    fn deinit(self: *Edges) void {
        talloc.allocator().free(self.edges);
        talloc.allocator().free(self.starts);
    }

    /// The edge after edge `i` in its loop.
    fn next(self: Edges, i: usize) usize {
        var k: usize = 0;
        while (k + 1 < self.starts.len and self.starts[k + 1] <= i) k += 1;
        const end = if (k + 1 < self.starts.len) self.starts[k + 1] else self.edges.len;
        return if (i + 1 < end) i + 1 else self.starts[k];
    }
};

fn edgesOf(body: *const Body, diag: *Diagnostics) !Edges {
    var out: std.ArrayList(overlay_mod.InputEdge) = .empty;
    errdefer out.deinit(talloc.allocator());
    var starts: std.ArrayList(usize) = .empty;
    errdefer starts.deinit(talloc.allocator());
    var shells = traverse.Shells.init(body);
    while (try shells.next()) |s| {
        var faces = traverse.Faces.init(body, s);
        while (try faces.next()) |f| {
            var loops = traverse.Loops.init(body, f);
            while (try loops.next()) |l| {
                try starts.append(talloc.allocator(), out.items.len);
                var it = traverse.Coedges.init(body, l);
                while (try it.next()) |c| try out.append(talloc.allocator(), try boolean.inputEdge(body, c, diag));
            }
        }
    }
    const owned = try out.toOwnedSlice(talloc.allocator());
    errdefer talloc.allocator().free(owned);
    return .{ .edges = owned, .starts = try starts.toOwnedSlice(talloc.allocator()) };
}

/// The point a share `t` along `edge` (an arc's on the arc, by angle).
fn edgePoint(edge: overlay_mod.InputEdge, t: f64) Vec2 {
    if (t == 0) return edge.a;
    if (t == 1) return edge.b;
    const arc = edge.arc orelse return vec.addScaled2(edge.a, vec.sub2(edge.b, edge.a), t);
    const angle = arcAngle(edge, arc, t);
    return .{ arc.c[0] + arc.r * @cos(angle), arc.c[1] + arc.r * @sin(angle) };
}

/// The unit tangent a share `t` along `edge`, the way it runs.
fn edgeTangent(edge: overlay_mod.InputEdge, t: f64) Vec2 {
    const arc = edge.arc orelse return vec.normalized2(vec.sub2(edge.b, edge.a)) orelse .{ 1, 0 };
    const angle = arcAngle(edge, arc, t);
    const radial: Vec2 = .{ @cos(angle), @sin(angle) };
    return if (arc.ccw) .{ -radial[1], radial[0] } else .{ radial[1], -radial[0] };
}

fn arcAngle(edge: overlay_mod.InputEdge, arc: overlay_mod.Arc, t: f64) f64 {
    const start = std.math.atan2(edge.a[1] - arc.c[1], edge.a[0] - arc.c[0]);
    const along = overlay_mod.arcSweep(edge.a, edge.b, arc) * t;
    return if (arc.ccw) start + along else start - along;
}

/// The point of `edge` nearest `v`: a line's foot clamped to the segment; on an arc, the
/// circle's point toward `v` when the arc holds it, else the nearer end.
fn nearestOn(edge: overlay_mod.InputEdge, v: Vec2) Vec2 {
    if (edge.arc) |arc| {
        const toward = vec.normalized2(vec.sub2(v, arc.c)) orelse return edge.a;
        const start = std.math.atan2(edge.a[1] - arc.c[1], edge.a[0] - arc.c[0]);
        const angle = std.math.atan2(toward[1], toward[0]);
        const along = @mod(if (arc.ccw) angle - start else start - angle, 2 * std.math.pi);
        if (along <= overlay_mod.arcSweep(edge.a, edge.b, arc)) return vec.addScaled2(arc.c, toward, arc.r);
        return if (vec.distance2(v, edge.a) <= vec.distance2(v, edge.b)) edge.a else edge.b;
    }
    const along = vec.sub2(edge.b, edge.a);
    const length2 = vec.dot2(along, along);
    if (length2 == 0) return edge.a;
    const t = std.math.clamp(vec.dot2(vec.sub2(v, edge.a), along) / length2, 0, 1);
    return vec.addScaled2(edge.a, along, t);
}

/// A hull is convex (`query.isConvex`); one that is not is printed edge by edge, so the
/// find says what failed (find kd's hull turned right where it stepped down onto an arc,
/// and the check failed with no word).
fn expectConvex(hull_sheet: *const Body, diag: *Diagnostics) !void {
    if (try query.isConvex(hull_sheet, diag)) return;
    std.debug.print("the hull is not convex, its loops:\n", .{});
    var shells = traverse.Shells.init(hull_sheet);
    while (try shells.next()) |s| {
        var faces = traverse.Faces.init(hull_sheet, s);
        while (try faces.next()) |f| {
            var loops = traverse.Loops.init(hull_sheet, f);
            while (try loops.next()) |l| {
                std.debug.print("  loop\n", .{});
                var it = traverse.Coedges.init(hull_sheet, l);
                while (try it.next()) |c| {
                    const e = try boolean.inputEdge(hull_sheet, c, diag);
                    std.debug.print("    ({e}, {e}) to ({e}, {e})", .{ e.a[0], e.a[1], e.b[0], e.b[1] });
                    if (e.arc) |arc| std.debug.print(" on the circle ({e}, {e}) r {e}, ccw {}", .{ arc.c[0], arc.c[1], arc.r, arc.ccw });
                    std.debug.print("\n", .{});
                }
            }
        }
    }
    return error.TestUnexpectedResult;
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

const solid_boolean = struct {
    const pipeline = @import("boolean/pipeline.zig");
    const trim = @import("boolean/trim.zig");
    const tests = @import("boolean/pipeline_test.zig");
    const step_corpus = @import("boolean/step_corpus.zig");
};
const oracle = @import("boolean/oracle_test.zig");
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

/// A made body under a rigid move, which `transform` checks: null for a clean refusal;
/// one the checker refuses (`NotValid`) is a find.
pub fn resultMoved(result: *const Body, move: *const Affine, diag: *Diagnostics) !?Body {
    return transform.transform(talloc.allocator(), result, move, .{}, diag) catch |err| {
        if (err == error.NotValid) std.debug.print("the moved result: {f}\n", .{diag.first().?});
        try oracle.clean(err);
        return null;
    };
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
        // the top within the zone of both, unclassified (pipeline.refuseLyingOnOwn: a band of
        // it the cut leaves on its own)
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
        // no merged vertex there, the union pinched (classify: a piece's side read
        // at its corners)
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
        // (raycast.doubtful: two meetings the line stays on the boundary between are one place)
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
        // of 0.58 (section.Section.chain: the pieces between the marks, by their order)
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
        // area (tessellate.foldAt: the fold pruned as a spike, the arcs refined)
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
        // then, and no longer (oracle.expectMovedSolid passes `at_tolerance` alone)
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
        // right: a map of genus one (overlay.Leaving.at: ordered where they part)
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
        // section (section.Section.cutOf: neither wall crosses at the ridge)
        "solids 3 0 5 4 1 3 4 2 3 4 2 3 2 0 0 1 16 3 0 -1 1 -1 7 8 3 1 6 1 1 1 3 1 0 1 3 3 2 3 4 4 0 0 1 1 4 1 2 4 1 1 13 1",
        // The nightly's locus_solids on 4aaaef51 (ee): two plates united, the upper's bottom
        // 5e-6 under the lower's top, sliced 6.15e-6 under that bottom; the lower's top,
        // parallel to the plane, took no part by its normal's tilt, and the upper's walls
        // cut the lower plate out (section.Section.risingEdges: by its vertices' sides)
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
        // inside the union, MembershipDisagrees (in_face.drawnSide)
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
        // and the section closed the notch out of the plate (section.Section.risingEdges: the
        // edge runs as its coedge does)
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
        // inside (no face drops a piece now, `section.Section.chain`)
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
        // `section.Section.cutBy`)
        "chain 2 4 4 0 2 4 4 0 3 2 1 3 1 1 0 0 2 3 8 2 6 3 6 6 5 1 6 3 4 5 3 1 3 1 1 3 3 4 3 1 0 1 2 2 3 2 0 1 4 1 3 2 2 1 2 4 5 3 3 1 2 0 1 1 0 1 3 1",
        // The locus session on fa3db463 (hp, run 133417): plate ∪ hull ∪ plate ∪ plate at
        // zones 1e-5 and 1e-4; sliced over the last plate's bottom, 1e-6 rad off the plane,
        // four corners within the zone along three edges in the plane: a piece 50 long
        // between the run's ends cancelled a side's, the outline open (the piece between
        // a run's ends is the run, `section.Section.runs`)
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
        // The locus_overlay session on b2ca647d (ic, run 159003): two lines through one
        // point, each touching a circle there, one radius √11.25 rounded: the line's first
        // root kept, 4.2e-8 off the touch, welded first and the second line moved off its
        // circle, two vertices more than mirrored (two roots within the zone are one touch
        // at their middle, `Overlay.weldCrossings`)
        "overlay 3 2 2 7 14 3 2 23 11 8 17 5 2 4 14 1 12 10 2 24 21 2 0 21 1 3 2 0 1 3 0 4 1 1 4 3 0 1 0 1 1 1 0 3 1 0 2 8 15 15 6 10 4 5 10 15 7 18 21 5 18 3 6 7 21 4 15 17 4 20 21 4 1 0 0 3 3 0 4 2 1 4 3 1 3 3 0 1 0 1 2 0 1 2 3 1 2 1 8 18 12 7 4 23 7 24 5 6 14 14 7 21 0 6 20 16 2 12 12 7 19 5 3 3 3 0 2 1 0 4 1 1 3 0 1 1 2 0 2 3 1 2 2 0 1 2 0 0 16 3 2 4 0 1 2 2 7 8 21 4 6 7 3 23 11 5 20 19 1 19 12 2 20 3 8 23 3 6 4 3 0 4 2 0 2 0 0 1 3 1 2 3 1 2 2 0 4 1 1 2 8 21 3 5 24 16 2 10 7 6 3 7 2 19 19 3 4 21 7 9 1 1 10 14 2 4 3 0 1 0 0 4 1 0 1 0 0 2 1 0 2 0 1 4 2 1 1 1 1 7 3",
        // The locus_solids session on b2ca647d (ib, run 10266): hull ∪ plate, the hull's
        // corner 2e-5 inside a thin plate's side and 2.5e-5 under its top, its section by
        // the top merged into an edge of 1.39e-5 the hull touched the top along, its copy a
        // spur in the top's loop: the edge left, too short (a spur copy leaves its loop as
        // the edge collapses, `simplify.collapsible`, `euler.kevMergeCopies`)
        "solids 1 4 2 2 3 1 4 3 3 3 1 2 4 4 3 2 3 11 13 4 1 1 3 0 4 4 1 4 3 3 4 1 1 4 2 10 0 13 14 1",
        // The locus session on b2ca647d (id, run 110360): hull ∪ box ∪ wall ∪ box a vertex
        // more moved whole 3e5 out: a triangle by the hull's corner on the last box's side,
        // twins of the hull's face and the side, held 1.1e-9 more closely by the side, the
        // side's copy kept in place and the hull's far out, a tie to the placement's rounding
        // broken by the operands' order (a tie to the rounding at the largest coordinate,
        // broken by the inner plane at the region's centroid, `classify.represents`)
        "solids 1 8 2 1 3 0 0 0 2 2 2 2 0 0 2 0 0 1 2 2 1 0 4 2 1 3 0 2 5 0 2 0 1 -2 3 14 6 3 1 0 2 3 1 3 1 3 0 0 0 2 4 5 8 5 0 2 3 1 5 4 1 3 4 1 3 1 1 3 0 3 3 5 2 10 8 0 2 0 1 3 1 3 0 3 0 2 0 1 0 10 10 2 0 1 6 2",
        // The locus session on f31afaa3 (if, run 58290): a sheet's hull grown 2e-5 square,
        // hulled and grown 1.5 bevelled, 0.07 larger turned 1e-9 and moved to (2e6, -3e6): a
        // cap's end 9.5e-6 past its offset's end, kept or welded onto it as the loop's first
        // vertex fell, turned a short edge 16° (a cap's end within the zone of its offset's
        // end is that end, `offset.Band.capEnd`)
        "chain 1 7 1 6 4 4 1 5 2 0 5 5 6 5 5 4 2 3 3 3 2 3 3 4 2 1 1 10 3 9 2 1 7 3 2 4 8 3",
        // The locus session on b2ca647d (ig, run 223991): three rings grown 2e-5 bevelled and
        // 0.5 round, turned at the angular tolerance: a round join's seam the zone to rounding
        // from a line, refused by the overlap rule in that frame alone, the region the same
        // (a step of the chain moved whole at the tolerance alone, `expectMovedStep`)
        "chain 3 5 2 3 3 0 6 3 2 5 5 3 1 3 0 1 0 0 1 2 0 2 2 6 2 3 0 4 4 2 4 5 4 1 3 1 2 2 2 1 2 1 2 3 7 0 1 5 0 5 5 5 2 5 5 4 0 3 4 2 3 4 2 1 1 0 3 1 1 1 4 1 1 10 2 4 3 6 1 6 1 0 2 3 6 4 0",
        // The locus_solids session on b2ca647d (ie, run 150956): wall ∪ wall − wall ∩ hull,
        // the hull's face crossing the cavity's top edge 2.75e-5 from its corner, 1.75e-5
        // under the side's plane, its foot at the corner's; the result moved read it inside
        // the side and the faces passing into each other (a vertex inside a face within
        // reach of its boundary by its foot is refused `below_feature_size`, as the paves
        // refuse it, `planar_faces.refuseFootAtBoundary`)
        "solids 3 1 4 3 0 2 1 0 4 3 1 4 1 9 10 6 4 3 3 3 1 5 4 2 3 3 1 4 3 2 3 1 10 4 -1 13 0 1 3 1 4 3 2 3 0 1 2 3 1 4 3 11 3 10 13 1 3 1 8 4 0 0 1 3 2 2 4 4 0 4 2 0 1 3 2 2 3 2 0 1 0 0 2 0 2 0 0 2 0 1 -1 7 10 9 2 0 7 1",
        // The locus_solids nightly (ih, run 48244459471): box − wall − box ∪ wall, a crossing
        // 3.16e-5 from an edge's end with no gap, its foot at the end exactly: on the edge by
        // its other end's gap in place and refused in its end strip, a rounding past the end
        // mirrored and made (the segment reaches round its ends as along it,
        // `incidence.segmentDistance`: refused in every frame)
        "solids 0 1 3 1 4 0 3 3 3 12 12 8 16 3 2 3 1 4 1 2 3 1 0 4 1 3 4 1 14 11 9 16 1 3 0 0 4 1 3 1 3 2 3 9 -2 6 15 1 3 3 1 5 1 1 2 0 2 4 1 0 2 2 8 10 10 15 0",
        // The locus_solids session on 764f85d7 (ii, run 28321): box ∪ box, the second's
        // bottom under the first's top and its side past the first's side each by 2e-5: on
        // the first's back two short edges from one vertex, collapsed edge by edge into the
        // middle of the first's ends, a mirror renumbering them, 1.4e-5 apart (a cluster of
        // short edges collapses at once, `simplify.settle`)
        "solids 0 2 3 1 3 0 1 0 0 8 1 2 1 7 3 1 1 0 2 3 1 4 0 1 1 2 11 1 2 6 0 1 4 0",
        // The locus session on 764f85d7 (ij, run 42669): a ring touching itself with an
        // arc, grown 2e-5 and 1.5 bevelled, turned π and moved to (1e5, -2e5): an arc's
        // moved end computed twice, 2e-17 apart in place and the same bits moved, welded
        // with a bevel's end at the centroid, a third of the way or halfway, an edge 3.8e-5
        // long turned 0.03 rad (a weld stands at its smallest circle's centre, which copies
        // do not move, `weld_set.standing`)
        "chain 1 8 2 4 5 6 3 4 0 2 5 0 3 2 1 2 5 0 2 4 4 1 0 0 4 4 2 2 3 3 6 1 1 10 2 6 1 9 3 2 4 1 2",
        // The locus session on 764f85d7 (ik, run 148518): a triangle grown 2e-5 bevelled and
        // 2e-5 square, then 1.5 bevelled, turned 0.014 and moved to (1e3, -2e3): each cap's
        // pieces merged as few two ways, strays 6.5e-11 apart, two ways at the band in
        // place and a tie moved, the middles taken (ways tie for the sketch's middles to the
        // rounding at the largest coordinate the tolerance takes, `runs.Stray.tiesWith`)
        "chain 1 3 5 3 2 6 4 2 4 3 4 4 1 1 10 2 5 1 1 10 3 5 4 3 4 1 6 3 2 4 4 1",
        // The locus_overlay nightly (il, run 48435490361): an arc given in two pieces of
        // one circle, 270° and 127°, lapping 37° past a full turn, joined at the smooth
        // vertex between them into the lap alone, the input's area a full circle short (no
        // arc is joined before the cuts: each piece of the circle is cut at every vertex on
        // it, the lap's pieces lie twice, and two edges merge only at a smooth vertex of
        // degree two, `Overlay.mergeSmooth`)
        "overlay 3 2 2 6 18 11 4 18 22 6 0 4 1 11 6 7 10 14 2 13 24 4 4 0 0 1 0 0 3 0 0 1 0 1 1 0 1 1 0 1 0 0 22 1 0 1 0 2 0 23 0 8 0 0 1 2 6 23 12 5 5 6 2 7 22 4 5 11 8 0 7 2 12 13 4 4 1 1 1 3 1 1 2 1 1 2 0 3 0 0 1 3 1 2 2 8 18 0 1 9 18 7 23 4 8 5 8 2 24 15 5 4 0 2 3 19 5 6 17 7 1 1 0 2 2 1 1 3 1 1 2 1 2 0 0 2 0 1 1 3 0 1 2 1 2 8 6 23 5 7 17 5 9 14 4 19 24 1 3 10 4 13 7 8 19 10 5 13 4 7 2 0 1 2 1 0 3 0 0 2 0 0 2 0 0 1 0 1 1 2 1 3 0 0",
        // The locus_solids session on 38602144 (im, run 145602): plate ∪ box ∪ box ∪ box,
        // the boxes' union keeping two edges parallel to rounding the minimum feature size to
        // rounding apart, measured from the first's start: at the nearer end in place, the
        // farther mirrored, 1e-9 apart, refused in place and made mirrored (two segments'
        // least distance is at an end where not inside both, `distance.segmentSegment`)
        "solids 2 3 4 2 3 1 4 0 3 8 1 0 10 2 9 3 3 0 2 4 3 4 3 4 0 2 8 3 11 9 -1 14 0 3 0 3 4 0 4 2 4 1 3 11 10 3 16 0 1 0 2 4 0 2 0 3 0 2 3 1 9 11 0 5 1",
        // The locus_solids session on 38602144 (in, run 184408): box − hull, the hull's edge
        // 2e-5 and 1e-9 under the box's side, its ends that far along the box's edges from
        // its corners; simplify collapsed the pieces between, laid the edge in the side, and
        // the difference was made pinched along it (a collapse reaches the overlap rules,
        // `simplify.Collapsed`: refused `pinched`)
        "solids 0 3 4 3 4 1 4 0 2 8 1 0 0 0 4 1 3 1 8 3 4 4 0 2 3 2 0 2 1 0 3 4 3 1 2 4 1 3 3 0 4 1 0 3 3 2 8 4 4 0",
        // The locus_solids session on e9f727a0 (ip, run 112822): (box − box) ∩ hull, the
        // hull turned 1e-9: the same collapse as in laid an edge in a face and the result was
        // handed out touching itself (11), on the commit before in's fix; refused since
        "solids 0 2 3 1 3 2 3 3 3 7 1 7 3 3 3 0 3 4 2 3 1 4 2 1 -1 7 0 3 1 3 1 8 4 1 4 4 1 0 4 2 2 4 3 3 2 2 1 0 3 1 3 2 4 0 0 1 0 3 8 2 -1 9 -2 16 2",

        // The locus session on 38602144 (io, run 121563): ((hull ∪ box) ∪ wall) ∩ box, the
        // two boxes' tops one plane to rounding, the group taking the first operand's, a
        // hull's edge 2.125e-5 over them: measured again over its own faces at the band's
        // edge, the union refused one way round and made the other (an edge on a run's line
        // lies on its faces by its gap, `simplify.lineHolds`)
        "solids 1 8 2 2 4 1 1 4 3 3 4 4 3 0 3 4 3 1 2 3 3 4 3 2 4 1 3 3 9 10 11 11 3 3 0 3 4 1 2 1 2 0 1 8 1 9 12 10 10 0 3 3 1 5 2 2 3 4 3 4 1 1 2 2 9 12 4 10 0 3 0 1 4 0 2 1 2 3 0 1 2 1 2 10 12 12 2",

        // The locus_solids session on 8290e2b4 (ir, run 106427): (box − hull) ∩ hull, the
        // second hull's face across the difference's bottom at 76°, 1.94e-5 from a corner
        // and from the front edge 4e-5 from it: the corner 9.7e-6 from the edge's piece in
        // the face's plane, 3.07e-5 in space, welded on in the face and not in the bottom,
        // whose sliver was unclassified (two pieces hinged at one merged vertex held apart
        // in the face's plane, `pave.sectionsApart`: refused `below_feature_size`)
        "solids 0 1 4 0 2 2 3 1 1 5 12 7 12 3 3 1 8 1 1 0 1 0 0 4 0 4 4 2 2 3 1 2 1 3 0 3 4 3 2 4 1 1 3 5 11 13 14 1 1 1 8 1 0 4 3 1 4 3 1 0 2 4 4 2 0 4 1 3 1 0 3 3 0 3 0 2 2 11 -1 7 13 2",

        // The locus session on 38602144 (iq, run 190010): ((box ∪ box) − hull) ∪ box, two
        // boxes' sides one plane to rounding (1e-9 rad), the tie giving the group the first
        // operand's plane, which took a crossing apart from the group the tolerance to
        // rounding from a side: refused by the result's overlap rules one way round and made
        // the other (`Provenance.keepsApart` asks the crossings, a foot over a face at D27's
        // band)
        "solids 0 0 4 1 3 1 3 3 2 -2 0 1 9 3 2 0 3 4 1 4 1 4 2 1 2 7 8 7 0 1 1 8 3 1 3 3 4 1 4 0 3 1 4 3 4 4 2 1 3 2 2 0 1 3 3 0 3 0 1 2 1 3 4 1 1 0 6 1 2 0 2 4 1 3 1 3 0 0 8 1 1 0 1 11 0",

        // The locus session on 21e4f795 (is, run 174608): two rings meeting at (3, 4) grown
        // 2e-5 square, intersected with a ring through (1, 1) twice whose arc touched a
        // grown side's line, extruded 1: a lens of the arc and the side 1.85e-5 across, a
        // sound face of the sheet, its extrusion's cap read in its flat side's plane and the
        // two faces on each other, no pair near for the sweep's rules (a curved edge between
        // two corners of a planar face, `overlap.CurvedOnFace`: refused `below_feature_size`)
        "chain 2 3 5 1 3 4 3 3 4 3 3 3 2 1 3 4 5 2 2 4 1 1 1 3 1 1 10 3 4 0 1 6 5 0 1 3 1 1 2 2 1 1 1 2 1 3 1 3 4 1 0 1 4 3 2 3 1",

        // The locus_solids session on 21e4f795 (it, run 319416): (plate − plate) − hull at
        // zones of 1e-4, 1e-4 and 1e-5, a sliver 4e-4 to 5e-4 thick whose bottom is turned
        // 1e-6 rad, a hole through it; sliced with its front edge and the hole's floor
        // within the zone over the bottom, the bottom's tilted trace lay 85 behind its
        // front and the gaps between the hole's corners and the sides were pieces, the
        // outline open by 99 (`IntersectionFailed`; a planar face parallel to the plane
        // within the angular tolerance has no trace, `section.Section.face`)
        "solids 2 0 4 0 2 0 3 0 0 7 2 0 5 10 14 2 3 2 0 4 0 2 0 4 3 3 0 0 9 16 1 2 1 8 0 4 1 4 3 3 3 0 4 0 0 4 4 1 3 2 0 0 4 0 0 4 2 4 1 3 3 4 -1 8 1",

        // The locus_overlay session on f546061a (iu, run 135111): a circle in halves whose
        // smooth vertex lay exactly on another input's arc, moved whole by π/4 and (0.5,
        // −1): the crossing there built from each half's pair in its own order fell either
        // side of the vertex's radius, outside the half it was built with, and was lost, the
        // map not planar (two circles' points built alike whichever comes first,
        // `overlay.CircleMeeting`)
        "overlay 3 2 2 5 6 3 3 19 11 3 8 4 8 21 7 6 8 20 7 4 1 1 1 0 0 2 2 1 1 0 0 4 2 0 1 6 24 0 2 11 18 1 13 18 2 5 3 8 16 3 6 7 17 4 3 2 0 4 3 1 4 1 0 4 0 1 1 3 1 4 0 1 2 0 22 17 6 1 1 0 0 2 12 3 1 0 0 2 2 6 13 4 1 4 18 6 22 6 1 0 20 1 24 14 3 3 8 5 4 1 0 3 2 0 4 3 1 4 3 1 2 2 0 3 0 1 1 8 18 5 5 18 16 4 10 6 1 0 4 7 24 0 8 9 15 3 15 11 5 18 17 3 3 3 1 1 3 1 3 0 0 4 2 1 1 3 0 3 3 0 4 3 1 1 1 1 2 0",

        // The locus session on f546061a (iv, run 66130): iu's crossing at a circle's smooth
        // vertex, turned π/2, lost alike, a face's winding −1 for 1
        "overlay 3 2 0 24 14 6 0 0 0 0 11 9 5 2 1 1 2 2 5 16 14 1 11 2 4 7 15 8 19 17 7 21 14 2 1 3 0 1 2 0 1 2 1 1 0 1 2 0 0 2 3 20 22 3 24 4 4 17 5 3 1 2 0 1 1 1 4 1 1 2 1 5 9 24 8 3 11 2 1 23 2 19 22 3 7 13 8 1 2 1 1 2 1 1 2 0 4 0 0 4 2 1 1 5 11 13 6 1 21 7 16 18 5 19 0 5 11 14 5 1 2 0 4 2 1 3 1 0 4 3 0 3 0 1 0 0",

        // The locus session on f546061a (ix, run 148720): three rings grown 0.5 round,
        // shrunk 0.5 bevelled and hulled, moved whole by π/4 and (0.5, −1): a tangent landing
        // by a rounding on the end of an arc where a circle touches it from inside, a piece of
        // no length left off, and the walk went inside the circle, 45.40 for 55.63 (a run of
        // one circle's arcs one piece of the hull, elements on one line ordered by the tie)
        "chain 3 7 4 0 1 6 4 2 6 4 0 4 1 2 2 5 2 4 4 2 3 3 1 3 1 7 2 5 5 1 6 6 1 2 4 5 1 5 4 1 2 4 4 4 3 1 0 1 2 8 0 0 0 1 4 5 0 0 0 2 0 4 0 6 3 5 1 3 0 1 3 1 2 4 1 3 0 4 1 3 1 4 4 1 14 1 0 2 1 14 -1 2 2 2 1 7 0 3 4 2 0",

        // The locus session on 04578da9 (iy, run 36114): a ring grown 2e-5 round, hulled and
        // grown 1 with miters, moved whole by π and (1000, −2000): a corner's arc of two zones
        // split by its seam, each piece left off against its own chord, 67.05 for 66.88
        "chain 1 7 1 5 6 1 0 3 4 1 5 0 6 5 0 5 3 3 2 3 1 1 1 2 4 3 1 1 10 0 5 2 1 11 2 1 3 1 1",

        // The locus.2 session on f546061a (iz, run 179153): a ring of three arcs hulled
        // twice, moved whole by 0.3 and (2e6, −3e6): in place the arc leaving a vertex at the
        // walk's direction exactly lost to the circle the walk came from by the sign of a
        // rounding, a hull of 2.01 for a sheet of 6.54 (taken at once since)
        "chain 1 4 5 3 5 1 6 1 5 3 1 0 1 1 3 0 1 1 0 1 3 3 3 2 2 3 3",

        // The locus_overlay nightly on ab4a1be1 (jc, run 48785892673, run 114284): one ring
        // round a whole circle with one vertex of its own and over a lens from it, in place:
        // the circle's smooth vertex placed opposite that vertex fell exactly on the lens's
        // other vertex and stood beside it, the circle uncut there, a winding −1 for 1 (no
        // smooth vertex is placed: the circle keeps one of its own seams, the farthest
        // from its plain vertex, `Overlay.mergeSmooth`)
        "overlay 1 1 2 4 21 13 2 17 15 6 22 15 3 17 15 8 1 1 0 1 2 0 1 3 1 1 2 0",

        // The locus.2 session on ab4a1be1 (ja, run 38094; jd, the same chain): a ring of
        // three arcs hulled twice, moved whole by π/4 and (1000, −2000): a line touching an
        // arc's circle at its last vertex landed by a rounding on a piece of no length, the
        // next arc's neighbours one place and its line pointed by the rounding, every arc
        // left off (4.5 for 6.49; the exact walk since)
        "chain 1 3 6 5 3 2 3 5 1 3 1 1 3 1 1 1 0 2 2 2 2 1",

        // The locus.3 session on ab4a1be1 (jb, run 85196; je, the same chain): a ring of
        // four arcs hulled, united, intersected and hulled, moved whole by a turn of 1e-6 and
        // (0.5, −1): the first hull's corner where lines touch two circles at their arcs'
        // ends, the big circle's run between neighbours at one place left off (10.28 for
        // 26.28, ja's)
        "chain 1 4 2 3 5 6 2 6 5 3 1 0 1 1 0 0 1 0 0 1 0 0 4 2 0 1 4 2 0 4 2 1 1 2 1 4 3 2 1 1 1 0 0 3 4 4 3 2 2 2 4 1 3 1 0 0 4 1 2 1 2 3 5 5 6 4 4 1 4 3 3 8 3 4 4 3 3 6 3 3 5 6 5 1 6 5 1 2 3 3 2 1 0 1 1 3 0 3 1 1 1 4 2 2 7 0",

        // The locus session on ac081269 (jf, run 111716): a sheet of three rings ∪ one of
        // two, shrunk 0.5 round, in place: three band circles crossing pairwise 1.06 to 1.18
        // zones apart, two pieces from one crossing put in their halves by their stored
        // circles and ordered within one by their chords, the band's map of genus one and
        // 0.049 of area kept outside the union (a piece within the zone of the axis read
        // as `endSide` reads it against a line along the axis, `Leaving.upperHalf`)
        "chain 3 6 0 1 3 2 1 6 0 1 4 5 0 2 1 3 1 2 1 0 0 1 2 1 4 4 8 1 5 3 3 1 3 3 1 6 1 4 3 5 3 4 2 1 0 1 1 1 0 1 3 0 2 2 1 1 1 4 3 8 1 3 6 2 0 6 6 5 6 2 0 0 1 6 4 5 1 0 1 1 1 0 4 3 1 1 1 4 1 1 0 4 4 0 2 7 3 5 0 1 5 6 6 6 0 5 4 1 3 3 2 2 3 3 4 1 3 0 1 0 1 6 0 5 3 4 1 2 6 6 3 0 0 3 3 1 0 1 4 1 1 0 3 2 0 1 10 -1 0 4",

        // The locus session on 40010b19 (jg, run 94300): a triangle grown 2e-5 round and
        // shrunk 1 with miters, its inradius, extruded 2: a query ray 8.6e-6 from the small
        // triangle's corner, within the zone of its vertical edge from cap to cap, one run of
        // candidates from t = 1 to 3, its far side sampled from the run's first candidate,
        // on the edge still: an entry and no exit (a run's sides outside its span,
        // `raycast.Sides.span`)
        "chain 1 3 5 5 1 5 1 2 4 3 2 4 1 1 10 0 9 1 2 -2 1 2 4 6 3 3 2",

        // The locus_solids session on 66ff8931 (jh): (hull − hull) ∪ box, the box's side the
        // tolerance and D27's band under the first hull's corner: edge–face's crossing of
        // one of the corner's edges 2e-5 and 5.69e-14 from its other edge, read apart by
        // vertex–edge's own reading (from the edge's start) and at the reach to rounding by
        // the canary's (from the end nearer it), a pair never asked (`pave misread`; one
        // reading of a point against an edge, `pave.Paves.edgeDistance`)
        "solids 1 8 0 4 4 4 1 3 3 3 1 2 0 2 4 2 1 1 4 0 1 4 3 3 0 3 3 1 8 0 4 3 3 2 1 6 0 2 4 4 3 4 3 2 3 4 3 2 1 2 2 2 0 2 3 1 1 13 4 12 1 2 0 0 2 3 4 0 4 1 2 1 12 13 7 1",

        // The locus session on 66ff8931 (jj): two rings with arcs grown 2e-5 with bevels, then
        // hulled: an arc's end vertex welded 8.9e-6 inside its circle, the bevel's end after it
        // above the vertex along the arc's end direction and under the circle, and the hull
        // ended the arc at the vertex and turned right to the bevel's end (the arc's own end
        // an element of the walk, `hull.Walk.addEnds`)
        "chain 2 5 2 5 0 5 5 6 0 5 2 0 2 1 0 0 3 3 2 5 2 0 3 2 4 2 0 3 2 4 3 1 1 1 1 1 1 3 1 0 0 3 1 1 10 2 8 3 2 2",

        // The locus_solids session on 66ff8931 (ji, run 107197): a wall turned 1e-6 ∪ a
        // hull ∪ a wall, then a box 2e-5 under the first wall's top, either way round: the
        // union's void's point in the box's top's plane, past that face's far edges, lay in
        // the sliver of its edge on the wall's line (the planes 1e-6 rad apart, a sliver 20
        // units wide), and every ray met the top at its start and was retried (a sliver
        // held what the face's loops put on its side of the edge alone; none since find qk,
        // `in_face.drawnSide`)
        "solids 3 1 4 2 3 4 1 1 3 2 1 2 0 1 7 -1 0 2 1 2 6 3 1 1 8 1 4 3 4 3 4 0 0 1 0 3 2 0 0 1 1 4 4 4 2 1 1 3 3 0 0 5 2 -1 10 2 4 0 1 3 1 4 4 3 4 4 2 4 2 1 4 2 12 10 14 13 0 3 0 1 3 2 4 1 2 2 2 7 -1 10 9 2",

        // The locus session (jk): a ring with an arc grown 2e-5 with bevels, then hulled: a
        // corner 2.1e-6 off the arc's circle and 2.4e-5 before the arc's start, bound to
        // the whole circle, stood above the start alone, and the hull stepped down onto the
        // arc (a vertex crossing an arc's end binds only as a point of the arc,
        // `hull.Walk.pointOfArcs`)
        "chain 1 6 2 6 6 2 1 6 5 2 1 5 1 6 2 2 3 3 1 0 0 4 4 1 1 10 1 9 2",

        // The locus_solids nightly on 1b7e0007 (jl): a hull ∪ a box turned 1e-6, the hull's
        // corner 2.5e-5 inside the box's side within the zone of its bottom, and a triangle
        // of the bottom the hull's face cuts off held by the two planes alike to the largest
        // band: the tie rule took the first operand's copy, and the union had a vertex more
        // one way round than the other (a twin pair told apart only by the operands' order
        // refused where kept, `classify.represents`, `select.run`)
        "solids 1 4 0 2 2 1 1 1 1 0 3 0 0 1 1 1 7 6 4 3 2 1 0 1 2 1 4 1 4 0 1 7 1 4 -1 0 8 0",

        // The locus session on 9d121652 (jm, locus.2, run 158783): one input's circle given
        // twice, either way round, its halves' ends 4e-16 apart, another input's arc along
        // it past the east ends: smooth at each copy's bits, the ends welded into one
        // smooth vertex of four halves, never joined and cutting nothing, and the arc lay
        // over the pieces either side of it, the map not planar (a smooth vertex cuts every
        // arc of its circle through it, `Overlay.cutAt`, and is merged away once the cuts
        // have settled, `Overlay.mergeSmooth`)
        "overlay 2 2 0 12 1 1 0 0 0 0 12 1 2 0 0 1 2 0 7 1 5 2 0 0 1 8 11 1 1 12 2 1 7 6 6 11 0 7 18 19 7 7 17 1 21 3 8 13 0 3 1 0 1 1 3 0 4 0 1 1 3 1 4 3 1 3 0 1 2 3 1 1 2 0",

        // The overlay sessions on aef0aa4f (jn, locus_overlay.3, run 10039; jo, another
        // overlay session): one circle given twice, by two inputs (jn) or by one (jo), in
        // halves and in quarters, turned a quarter: each copy's closed run kept its own
        // least and greatest vertex, the halves' ends against the quarters' other two, and
        // a smooth vertex cut no arc, so the halves passed the quarters' vertices uncut,
        // the map not planar (a smooth vertex cuts the arcs of its own welded circle,
        // `Overlay.cutAt`)
        "overlay 3 2 0 24 18 2 4 0 1 1 3 16 6 2 0 5 4 2 15 3 2 2 1 1 1 0 1 2 1 1 0 24 18 2 4 1 1 1 1 3 7 8 1 0 9 4 20 9 6 3 1 1 2 3 0 1 0 0 0 2",
        "overlay 1 2 0 14 4 2 3 0 0 0 14 4 3 3 1 0 0 3",
        // jp, jr, js (the same sessions): the circle's centres 1e-15 apart and welded, the
        // copies either way round (jp); one input's small circle given twice the opposite
        // ways, turned 45° (jr); two inputs' copies at the same bits, clockwise quarters and
        // counter-clockwise halves (js)
        "overlay 3 1 0 24 18 1 5 1 1 1 0 24 18 6 5 0 0 1 0 6 4 1 1 1 0 0 0",
        "overlay 2 1 0 3 8 8 5 0 1 2 0 4 8 1 0 1 0 0 4 8 1 0 0 1 2 0",
        "overlay 2 1 0 7 20 3 3 1 0 1 0 7 20 8 3 0 1 0 0",
        // jq (a locus session on aef0aa4f, the reordered-inputs oracle): a circle of radius
        // 0 given in two arcs at a quarter point of another circle of the same input, in
        // quarters: read at the given bits, two circles of one input made that point a
        // plain vertex, and split elsewhere the other circle had none there (the smooth
        // reading made once, at the welded vertex, an arc wholly at it not counted,
        // a run of arcs shorter than the zone has no
        // corner now, `Overlay.strokes`)
        "overlay 1 2 1 3 20 18 4 20 18 1 20 18 2 1 2 0 1 0 0 4 0 0 0 20 22 6 2 1 0",
        // jt (the locus_overlay smoke on the seam redesign's first draft, 9e19f780): a
        // circle touched inside exactly at the other circle's seam, turned 45° and moved
        // 3.6e6 out, where the touch rounds to two crossings: merged at their seams, the
        // circles' pieces between those crossings were two arcs over one chord within the
        // zone of each other, left a lens (cut once more after the merge, `mergeLenses`;
        // the vertex kept beside the touch placed opposite it, `Overlay.mergeSmooth`)
        "overlay 2 1 0 17 23 2 0 0 1 2 0 17 12 7 5 1 1 0 19 1 4 2 1 0 2 3",
        // jv (a locus_overlay session on 385173b3, in place): a circle touched outside by
        // another given twice, the touch a seam of the first and of one copy: that seam cut
        // the other copy there in the pass it gave way to the first's seam at the touch,
        // the other copy's pieces left ending at it 2.2e-16 off the touch, a face labelled
        // 0 for 2 (a cut at a smooth vertex gone that pass moves to the vertex it went to,
        // `Overlay.yieldSmooth`)
        "overlay 2 2 0 7 10 8 2 1 0 0 7 16 6 1 0 0 2 0 18 6 5 1 0 0 0 7 16 1 1 1 0",
        // jx (a session on 385173b3, jv's class): a circle touching another inside at a
        // seam of both, given twice, moved 1e-9 rad
        "overlay 3 2 0 7 4 2 4 1 0 0 7 0 8 2 0 1 1 0 7 0 8 2 1 0 2 2 3 21 0 6 23 13 3 7 16 5 1 1 1 2 0 0 3 2 0 0 6 14 8 5 0 0 8 0",
        // jy (a smoke run on 385173b3, jv's class): one input's two circles touching
        // outside at a seam of one, refused at_tolerance reordered and made as given
        "overlay 3 2 0 7 11 6 0 1 0 0 7 9 7 0 0 0 2 1 6 24 12 5 11 15 6 20 13 8 10 5 1 13 19 4 6 6 7 2 2 1 4 1 0 1 1 1 1 3 1 4 3 1 3 2 1 0 23 11 3 5 0 1 1 0 7 11 6 0 0 0",
        // jw (a locus chain session on 385173b3): an intersection of two sheets with arcs,
        // turned 1e-9 and 3.6e6 out, one sheet's two circles touching at its vertex, their
        // ends welded circle by circle and read by the touch alone as two crossings 1.4e-5
        // apart, the sheet not simple (one input's ends of two circles welded are its own
        // vertex, a corner, `Overlay.joinArcs`)
        "chain 3 8 2 5 3 4 5 5 0 0 0 2 0 5 1 0 4 2 2 4 4 4 1 3 1 1 2 1 3 4 6 4 2 0 0 2 2 2 3 4 2 6 1 2 4 1 0 0 3 1 3 0 2 8 6 1 0 1 1 5 2 5 4 4 4 4 2 5 3 5 1 2 1 4 1 0 1 1 0 0 4 1 3 0 3 1 2 1 3 0 1 6 2 6 4 4 6 4 5 6 1 5 3 5 2 1 0 0 3 3 1 2 1 1 1 0 2 4 2 0 4 1 5 8 3",

        // The locus_solids session on aef0aa4f (ju, run 208215, the renumbered oracle):
        // (box − box) ∪ a turned hull ∪ a wall 5e-6 beside the box's side; the hull's edge
        // up that side joined into one run whose box line came as three records from
        // origins at z = 1, 1.5 and 3, the lower end's foot an ulp apart: read as two lines
        // tied, the run took the line through its ends as stored and the box's line
        // renumbered, the area 7.3e-6 apart (two records as near are a tie, the line
        // through the run's ends, `canonical.nearestLine`)
        "solids 0 2 4 0 4 2 4 3 3 13 4 -2 7 3 2 0 1 4 3 4 3 4 3 0 1 1 0 13 4 0 7 1 2 1 8 4 4 0 3 3 4 4 4 4 2 2 2 2 1 4 4 2 2 0 2 4 3 2 1 0 2 4 1 10 6 10 9 0 2 3 1 5 4 1 2 2 2 3 2 0 3 2 13 2 6 15 0 0 2 0",
        // The locus_solids session on 69e5705e (kf, run 271586, the renumbered oracle):
        // plate ∪ wall ∩ hull ∪ a plate turned 1e-6; on the face x = 1 a run of step 2's
        // horizontal line and the turned plate's, mirror images about the run's middle
        // plane, as high off it exactly and read 2e-16 apart one way as stored and the other
        // renumbered: one line to the largest band, the run took the nearer by that rounding,
        // the area 1.1e-7 apart (two records as near are a tie, `canonical.nearestLine`)
        "solids 2 0 2 1 3 0 2 1 2 -2 7 1 11 3 3 3 1 4 1 3 4 0 0 2 2 1 3 1 2 6 1 4 0 2 1 5 3 3 0 0 3 0 1 2 3 2 3 0 2 0 4 3 3 0 14 13 13 2 2 2 0 2 1 3 2 3 0 0 7 2 6 11 -1 4 0 3 2 0",
        // jz (a locus session on 385173b3, the reordered-inputs oracle, run 32815): a sheet
        // of three rings with arcs grown 2e-5 round: an arc's end welded 9.3e-6 off its
        // circle at a cluster of three vertices 1.1e-5 across, a hole's ray 5.9e-6 below
        // that end, the arc west of a line by its circle and east of the next by the end
        // they share: no nearest crossing, and the hole nested by whichever the fold met
        // last, refused `edge_too_short` as given and `hole_outside_outer` reordered (no
        // nearest was refused `at_tolerance`, `overlay.nearestOf`; the arc meets the ray no
        // farther than its end since find ln, `overlay.pieceCrossing`, and every order is
        // refused `edge_too_short`, for an edge 1.09e-5 long, 1.19e-5 mirrored)
        "chain 3 7 0 4 4 6 0 0 4 2 1 2 5 6 0 6 3 4 2 4 1 0 0 1 2 1 2 5 3 2 1 3 3 3 1 1 4 6 1 1 0 2 4 3 1 1 1 4 1 5 5 2 3 1 6 4 2 1 1 1 1 1 0 4 3 1 1 10 0 5",
        // ka (the locus_solids session on aef0aa4f, run 306037): a union's front face in one
        // plane with a wall's, a hull's corner on its bottom edge 3e-5 off the wall's plane
        // with its foot exactly on the wall's bottom edge; the edge's blocks either side read
        // beside the wall's front by its loops, the imprints apart (a vertex over a face in
        // its plane beyond reach of it refused, `pave.Filler.heldToPlane`)
        "solids 1 6 2 1 0 2 0 0 4 2 4 4 3 1 1 2 3 2 2 3 1 0 0 0 1 11 10 6 2 3 2 3 1 3 3 0 3 1 0 4 1 1 3 1 3 3 -1 1 1 7 0 1 1 8 3 3 0 2 4 4 3 0 1 1 0 1 3 4 1 2 0 1 2 3 2 1 1 1 2 2 -1 9 -1 6 0 1 3 1 3 3 0 2 1 1 4 4 1 3 0 2 1 12 6 -1 6 0",

        // The locus_solids session on aef0aa4f (kb, run 305626): hull ∪ wall ∪ wall, then
        // ∪ a wall whose bottom stands 3e-5 over the second's top beside it; the result's
        // face along that step ran up one of its edges and back down the other, one line in
        // the face's plane, and the overlap rules' triangulation partitioned the fold by
        // where the loop was stored: refused in place, made mirrored (a turn folding back
        // exactly is refused, `triangulate.Rings.foldsBack`)
        "solids 1 8 3 2 0 2 2 0 2 4 4 4 2 4 2 4 1 4 2 2 1 1 3 3 2 2 2 1 12 13 10 13 3 1 3 1 5 3 3 4 3 1 3 3 0 3 0 1 0 7 14 0 12 0 1 3 1 5 2 3 4 3 0 3 2 1 4 0 1 8 3 1 10 4 0 1 3 1 3 2 3 4 3 3 4 1 2 4 1 -1 14 -2 14 1",
        // kd (the locus session on 69e5705e, run 10884, the hull's convexity): a sheet of
        // three rings with arcs grown 2e-5 with squares, then hulled; one circle's two
        // chains of arcs 2.9e-5 apart, the first's end 1.34e-6 outside the circle, bound
        // to the whole circle and standing above the gap alone, the hull stepping down onto
        // the second chain, a right turn of 2.6° (a vertex competes with its circle's other
        // chains, `hull.Walk.ownChain`)
        "chain 3 3 3 6 6 5 1 1 3 1 0 1 2 5 3 6 4 4 3 1 6 0 0 6 3 1 3 0 3 2 4 8 5 5 6 0 3 3 6 0 5 3 3 6 5 4 6 1 3 2 4 2 3 2 3 3 4 1 1 10 3 9 3 1 2",
        // kc (the locus_overlay session on 69e5705e, run 191437): two arcs and a line of one
        // input crossing pairwise at three points a zone or two apart, each piece from the
        // arcs' crossing ending at the next on the other arc's circle; read on their stored
        // circles the two pieces left the other way round from their ends, a map of genus
        // one (a piece within the zone of its chord is read as its chord, by the lens
        // merge's equality, `overlay.oneToZone`)
        "overlay 3 2 1 6 0 14 8 11 16 5 6 22 6 17 10 4 10 12 5 20 22 7 1 3 0 1 2 0 4 3 0 1 1 1 4 0 1 1 0 0 2 6 0 0 4 6 0 7 22 18 8 8 3 8 20 12 2 24 24 5 3 0 1 1 1 0 1 3 1 4 3 1 4 0 0 4 1 1 2 0 17 6 7 5 1 1 1 8 15 15 2 13 0 2 15 15 2 0 17 2 8 18 4 4 0 5 16 24 1 9 17 8 4 2 0 1 2 0 1 3 0 2 1 1 2 2 0 1 3 0 1 1 1 4 0 0 2 0 20 8 2 0 1 0 1 7 24 8 5 21 9 4 15 0 7 24 17 1 0 11 1 14 23 1 11 0 1 4 0 0 1 3 0 1 2 0 4 3 1 1 2 1 2 3 0 4 0 1",
        // A smoke session on kc's fix's first commit (run 68400): two circles crossing at
        // two points 7.2e-3 apart, each piece of their lens within the zone of its chord,
        // the lens 1.4e-5 thick kept: both read as the one chord, ordered by their index,
        // a map of genus one (two chords to one end by the side each bows to,
        // `overlay.orderAbout`; on 69e5705e it failed too)
        "overlay 3 1 1 6 3 22 8 5 7 5 4 22 8 15 24 4 19 20 4 23 24 3 1 2 0 1 2 1 4 1 1 2 2 1 3 1 1 4 0 0 2 1 5 16 16 7 14 23 7 21 14 2 0 5 1 4 20 7 1 1 0 3 1 1 4 0 1 3 3 0 4 3 0 1 6 6 12 8 10 4 4 4 9 6 24 9 7 11 11 5 9 13 3 2 0 1 1 3 1 2 1 0 2 1 1 3 1 1 2 1 1 2 2 6 9 7 8 9 17 4 8 5 5 4 6 1 1 10 3 3 3 6 2 1 0 4 0 1 2 3 0 1 1 1 4 1 1 2 0 1 2 3 6 13 6 3 23 8 24 21 6 1 2 0 2 1 0 3 0 1",
        // ke (the locus session on 69e5705e, run 28623, the reordered-inputs oracle): a
        // sheet of three rings with arcs grown 2e-5 round; at a corner a join's pie touched
        // outside the band of an arc through the corner, its far end 0.986 zones off the
        // band's circle cutting it: from the vertex where the pie's other end and the band's
        // welded, the band's piece (2.3 zones, ending a zone above its circle) and the pie's
        // were read on their circles, the other way round from their ends, a map of genus
        // one, labelled by the inputs' order: refused `edge_too_short` reordered, made as
        // given (each piece within the zone of its chord is read as its chord, kc's
        // `overlay.oneToZone`; the nesting's ray reads it so too, `overlay.readAsChord`)
        "chain 3 7 0 2 0 2 1 2 1 4 3 3 3 2 1 4 1 3 3 2 4 2 1 0 1 4 2 2 1 3 6 4 3 2 1 1 1 1 0 0 2 1 3 0 7 2 2 6 1 3 0 0 5 1 0 2 2 3 1 1 3 0 4 4 3 1 1 0 1 1 0 1 3 0 3 4 0 3 4 6 3 1 1 10 0 8",
        // kg (a smoke session on 82c419e4, locus_solids, run 6822): plate (a gap of 2.1
        // tolerances) ∪ hull, the tip of the hull's face 3e-5 past the plate's end across
        // its corner edge, the edge's ends merged onto the tip's two edges, one 1.7e-5
        // outside its edge in the face's plane: the chord's middle 1.4e-6 outside the
        // face's own loops, the edge a section of neither face, and the hull's fragment over
        // the plate ran on into the tip (`unclassified`; a chord is in the face by its
        // loops through the merged vertices, `pave.Filler.ringHolds`)
        "solids 3 0 3 0 0 4 4 3 4 2 2 3 2 5 12 -2 13 3 3 1 8 2 0 4 1 2 2 2 3 2 2 1 0 0 2 3 4 0 1 2 3 1 0 2 2 3 0 2 2 0 10 6 3 9 0",
        // ki (the locus_solids session on 69e5705e, run 367014): wall (a gap of 2.1
        // tolerances) ∪ hull ∪ hull ∪ plate, the union's edge from the second hull's corner
        // on the wall's top to the top's front edge kept twice (a slit of the top, the
        // hull's edge), the hull's bottom 0.0034 rad under the top about it: the next
        // boolean ordered the two faces of one operand by their turn, four coedges
        // (`edge_coedge_count`; as the operand has them, `pipeline.Sides.byOperandEdges`)
        "solids 3 1 3 3 1 2 0 1 4 0 0 2 0 2 5 13 12 7 7 3 3 1 8 1 0 0 3 3 4 2 0 1 1 4 4 3 3 1 3 1 2 2 1 0 3 3 0 0 3 8 2 7 1 7 10 0 3 1 7 3 1 2 3 1 2 2 2 4 2 2 2 1 2 2 3 4 4 3 0 2 0 3 5 0 1 0 1 13 6 9 7 0 2 3 0 3 3 3 4 2 1 4 1 0 2 2 -1 6 5 3 0",
        // kh (the locus_solids session on 69e5705e, run 238183): ((plate ∪ turned plate) −
        // plate) ∪ plate, two bottoms 1.45e-12 apart one plane to rounding, the group given
        // the first operand's plane; a turned plate's corner the tolerance under the group,
        // on the result face's boundary by a merged edge's reach, clearly within one plane
        // and at it to rounding of the other: made one way round, refused the other (a
        // plane one to rounding but not exactly is the middle, `Provenance.middleOf`)
        "solids 2 0 3 3 4 3 4 2 3 1 9 9 9 3 1 2 0 2 2 3 2 3 0 0 4 2 0 5 5 7 0 1 2 2 3 1 3 2 3 0 0 0 0 2 0 2 8 7 5 8 1 3 2 2 3 0 4 3 4 2 1 9 3 7 9 1",
        // kj (the locus_solids session on 0a049116, run 191684): ((box ∪ gapped wall) ∪
        // hull) with a box whose top edge leaves a sliver face's corner along its side, the
        // sliver's diagonal 6e-5 rad from it: read inside the sliver past the corner by the
        // triangle along both, refused in place, made mirrored (by a check of edges within
        // reach of two faces facing apart, deleted since find sd)
        "solids 0 2 3 1 4 1 3 2 0 1 1 1 12 -2 4 1 1 6 3 1 3 1 5 3 2 3 4 3 4 4 3 4 3 5 14 3 7 0 1 1 8 0 2 4 3 0 0 1 3 2 0 4 3 4 1 3 0 4 1 2 0 4 2 2 1 3 2 7 2 14 12 0 1 0 0 3 1 4 0 3 3 2 6 13 3 2 1",
        // ko (the locus_solids session on f1dd6bda, run 60516): a hull with a box turned a
        // half, its front crossing the hull's three edges 4e-5 from their corner, where
        // they run within 26 degrees of each other: the intersection a tetrahedron whose
        // edge too short could not collapse, left for the checker (`NotValid`; refused by
        // design, `simplify.recordSlivers`, `pipeline.refuseInvalid`)
        "solids 1 4 3 0 2 1 4 3 3 1 3 3 3 3 2 2 9 10 8 14 3 2 0 0 4 0 3 2 4 0 1 1 2 7 7 9 4 1",
        // kk (the locus session on d31792c1, run 14405): a sheet of two rings grown 2e-5 with
        // bevels, shrunk 0.5 round and extruded; the shrunk sheet's arc ran up through its
        // seam to its end on a line 2e-5 above the seam, and the overlap rules asked the
        // seam onto the side's plane, the tolerance off it to rounding: refused
        // `at_tolerance`, which the sweep's own rules, reading the run whole, had made (a
        // run of arcs across smooth vertices is one edge, `planar_faces.crossings`)
        "chain 2 8 4 1 5 4 5 4 2 3 2 0 2 6 4 0 3 1 4 4 2 1 3 0 2 4 4 3 6 4 4 3 5 3 5 6 2 0 2 1 1 2 1 4 4 3 4 4 1 1 10 2 9 3 6 1 16 -1 0 4 3 5",
        // kl (the locus session on 22b27438, run 39534): a sheet of three rings extruded 3;
        // two arcs crossing at 7e-3 rad, a lens 0.098 long, the tighter circle's grid point
        // 1.3e-5 from each tip at every doubling, read as a fold to the largest band: the
        // tips pruned from both caps, the sides through them, the mesh open
        // (`tessellate.foldAt`, back to the placement's band, as the triangulator's touch)
        "chain 3 7 2 4 6 4 2 5 3 3 0 1 6 3 6 5 2 3 4 4 3 3 1 1 1 8 0 6 5 1 0 5 5 0 4 3 3 1 3 1 1 5 3 1 1 1 3 4 3 3 2 3 8 5 3 0 3 2 2 0 2 1 4 2 1 4 5 5 3 4 3 3 2 2 3 2 1 3 3 3",
        // km (the locus session on af5c0bcc, run 127212): a sheet grown 2e-5 round, closed
        // by 0.5 and grown 1 with bevels; the closed sheet's small round join, tangent to a
        // grown arc, swept as two arcs split at its seam, the ray between them ending 6e-6
        // from the touch: welded halfway, a kink of 0.16 rad the seam decided, which a turn
        // moved, 2.1e-4 of area apart moved whole (a run of arcs across smooth vertices is
        // one piece of the offset, `offset.loopPieces`)
        "chain 1 3 1 2 3 0 4 2 1 3 1 1 0 0 2 4 1 1 10 0 9 1 6 1 0 3 1 12 -1 0 3 1 2 2 2 4 6 3",
        // The locus session on 4756ac34 (2026-12-27): a disc and two sheets offset 1.5, then by
        // the largest number there is with miters: refused `at_tolerance`, and `not_finite` with the
        // rings in another order (`offset.nothingLeft`: past the scale guard, too large in any)
        "circles 3 0 23 20 3 2 0 0 1 7 2 1 5 5 0 5 1 4 4 2 6 6 2 5 2 3 1 0 0 4 3 1 1 1 4 2 5 0 5 2 5 6 1 6 1 0 2 1 2 0 3 3 4 3 4 1 14 3 0 2 1 10 0 1 3 1 1 3 1 5",
        // kn (the locus_solids session on f1dd6bda, run 98798): ((turned gapped plate ∩
        // box) ∩ hull) ∪ gapped plate, the piece's bottom corners 5e-6 beside the plate's
        // side and 1.5e-5 under its top, the plate's top edge bent down through them on its
        // own line; sliced 9.9e-6 under the corners, the top passed by its box, the bound
        // along them lost and the outline open by 0.62 (a face's box takes in its
        // vertices, `bbox.faceBounds`)
        "solids 3 0 4 4 1 2 4 0 4 2 3 4 0 2 4 2 4 11 8 3 1 0 1 4 1 3 1 3 2 3 5 4 4 3 2 2 1 7 1 4 2 1 3 4 0 3 1 2 0 4 4 4 3 3 1 2 1 3 1 3 2 9 5 14 16 2 2 3 0 5 3 1 3 4 2 3 2 3 4 0 1 8 4 2 8 7 0",
        // kp (the locus_solids session on 89c84233, run 68494): ((box − box turned 1e-9) ∪
        // hull) ∪ gapped wall turned 1e-9, the box's side and the wall's 2e-5 apart, folded
        // on their shared edges and lying on each other, two corners at one height along
        // the planes' line: the one the points' own order put second paired with the corner
        // above, a gap across both faces in place, along their shared edge mirrored
        // (`below_feature_size` in place, made mirrored; marks of planes parallel within the
        // angular tolerance are one place, every pair of them asked, `planar_faces.meet`)
        "solids 0 1 4 0 4 0 3 3 1 -1 12 7 7 3 1 0 1 3 1 3 0 3 0 1 8 1 0 0 7 5 1 1 1 7 2 1 2 2 1 3 4 1 2 0 3 2 0 2 0 3 2 2 2 3 4 0 3 5 3 13 4 0 2 0 1 3 1 5 2 3 4 3 1 4 1 1 4 0 2 8 10 -1 9 7 0",
        // kq (the locus_solids session on 89c84233, run 179671): (box ∪ box turned 1e-6) ∪
        // plate 200 wide, the plate's top given the turned box's top plane, 1e-4 off its
        // corners at either end; ∪ a box flush with it, the top given back a flat plane 1e-7
        // from its corners: the face moved 0.04 in volume and the report said 0.004, its
        // corners read and not its own plane under them (`pipeline.fragmentShift`)
        "solids 0 3 4 0 3 3 4 2 1 1 8 4 2 3 1 0 2 4 2 4 0 4 0 0 7 1 8 2 1 4 0 3 2 0 4 0 4 1 4 0 0 8 1 3 0 1 2 0 1 0 2 4 2 4 3 4 2 1 12 4 1 10 0",
        // kr (the locus_solids session on 9b422198, run 95900, the renumbered oracle):
        // (gapped wall turned 1e-9 ∩ gapped wall) ∪ hull turned 0.3 ∪ gapped wall; the
        // first wall's upright edge, 2.5 long, crossing the hull's face 2 ulps apart in z as
        // it ran up or down, the section through that crossing and a vertex 5e-5 across the
        // wall the line of a run 1.75 long, its ends 1.8e-11 apart and the area 9.4e-12
        // apart renumbered (an edge's crossing of a plane from its end nearer the plane,
        // `incidence.planeCrossing`)
        "solids 3 1 4 3 2 3 4 1 4 3 1 4 0 0 8 12 14 13 2 3 2 3 1 4 4 3 4 0 2 3 4 1 4 3 6 4 3 11 2 1 1 6 2 2 2 4 1 4 2 1 4 0 3 0 1 2 3 4 3 2 0 0 3 2 13 0 10 7 0 2 3 1 4 4 3 4 2 2 4 3 0 3 2 9 8 2 7 0 1 2 2",
        // kt (the locus_solids session on 5b18f1fc, run 167733, the renumbered oracle):
        // (box ∪ box) ∪ hull scaled (2, 1, 2) ∪ box turned 1e-9; two chains of edges ending
        // at one vertex, one's join raising its gap to 4e-6, the other's short hull piece's
        // line 2.01e-5 off it held after that join and apart before it, the run's line
        // 1.2e-8 apart and the area 1.5e-8 apart renumbered (every chain of a pass decided
        // before any is joined, `simplify.joinEdges`); refused since find ku, before the
        // joins (`below_feature_size`), so the join order is pinned by simplify_test.zig's
        // two chains ending at one vertex, not by this replay
        "solids 0 0 4 2 3 3 4 3 2 6 4 6 5 3 3 0 2 3 3 4 2 3 2 2 9 0 10 14 0 1 1 8 3 2 4 1 4 0 2 1 2 1 4 3 3 2 2 1 4 1 0 1 1 0 2 2 1 0 2 1 2 3 13 12 7 0 1 0 0 4 2 4 0 4 0 0 8 2 9 12 -2 7 0 3 2 0",
        // kv (the locus_solids session on 5b18f1fc, run 291431): wall ∪ hull ∪ wall turned
        // 0.3 ∪ box turned 1e-9, sliced: a hole of the section, a tunnel's triangle 1.2e-5
        // on its short side, its sides' lines crossing inside it, read as wound backwards
        // beside the short side (a loop within the sliver limit of no area runs neither
        // way, `check.windings`; refused `edge_too_short`)
        "solids 3 1 5 2 3 4 0 2 3 2 2 4 1 2 4 -1 14 3 2 1 8 3 0 0 1 1 2 3 0 0 2 1 0 0 0 1 1 1 3 4 2 3 0 0 4 0 0 5 1 1 4 14 10 0 1 3 1 5 2 1 3 0 0 2 2 0 3 0 3 3 2 12 1 10 0 1 0 1 3 0 2 0 2 0 0 8 3 11 4 4 9 0",
        // kw (the locus_solids session on 776a5a2a, run 395510, the renumbered oracle): wall
        // − wall nudged down the tolerance − hull ∪ wall turned a half about y and nudged the
        // tolerance less D27's band; a run of two edges down a section's line, its far
        // vertex that far beside the line, held as stored and at the tolerance renumbered:
        // the line was drawn from its lesser-numbered merged vertex and the run's band read
        // the lever off that end (a section's line through its merged vertices' middle,
        // `Line.centred`)
        "solids 3 1 5 4 1 3 2 1 3 3 1 2 3 -2 -2 1 14 3 2 3 1 4 3 3 4 2 0 2 4 0 4 1 -2 -2 8 10 1 1 1 8 3 4 3 0 1 2 4 0 3 3 3 3 2 4 4 2 2 2 4 1 1 3 4 4 2 3 14 3 4 16 1 3 3 1 5 4 0 4 1 0 4 0 0 4 0 1 1 10 -2 0 1 2 9 0 3 1 0",
        // lb's check (the locus_solids smoke on 13ca768f): a box nudged the tolerance and
        // trimmed, united with a hull; simplification left an edge 2e-5 and 5.7e-14 long,
        // its cluster not collapsed, which the checker, reading it at the body's extent,
        // found at the tolerance: `NotValid`, now refused by design (`TooSmallEdge`)
        "solids 0 2 4 1 3 2 3 1 0 0 1 1 11 2 2 9 3 0 1 -1 -1 5 0 2 1 6 4 4 2 1 3 0 2 4 3 2 1 0 2 4 3 3 4 4 3 3 9 12 5 5 0",
        // nt (the locus_solids smoke on 4f718eec): (box − box turned 0.0141) ∩ hull, a wedge
        // whose top and a chamfer 8e-5 wide along it lie the tolerance less two bands over
        // and under the last box's bottom; both took its plane, and the wedge's near-flat
        // under face, meeting them along two lines 4.7e-3 out of one, lay on it
        // (`faces_intersect`; refused by the overlap rules, `overlap.foldsBack`)
        "solids 0 0 4 2 3 1 3 3 1 1 10 15 11 3 1 0 1 4 2 4 1 3 0 3 5 2 -1 0 10 15 1 1 1 8 3 4 3 0 1 0 2 3 3 0 4 4 1 2 3 4 2 3 3 4 0 4 2 2 1 1 8 9 16 1 0 6 2 3 0 2 4 2 4 3 4 3 1 1 7 0 12 0",
        // the locus_solids smoke on 511d5000: a hull cut to a corner 0.03 across at the origin
        // by a plate, its edge on a line from 2.8 off, ends 5.9e-16 off its vertex along it:
        // refused by the size of the body, `vertex_off_curve` (find sa's rule)
        "solids 1 4 0 0 1 1 2 2 0 0 0 0 4 4 3 1 14 9 3 1 0 10 3 1 2 1 3 0 4 0 4 3 1 17 5 13 13 0",
        // the locus_solids smoke on 6c6c990a (po): (hull − hull) − plate, a tip of the hull 0.0166
        // through the plate's side, its three edges within the tolerance of one another there: one
        // crossing, the tip in no fragment and the intersection empty (`imprint.Collapsed`:
        // `below_feature_size` where it is kept)
        "solids 1 6 2 2 2 3 0 2 2 0 0 2 2 3 0 0 3 0 4 0 0 3 6 1 4 11 3 10 3 1 1 8 3 2 3 1 2 3 4 4 3 3 4 3 1 0 3 2 4 0 2 2 1 1 0 1 1 1 4 7 16 15 1 1 2 1 3 2 4 3 4 2 1 11 14 14 4 1",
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
        try oracle.expectMovedSolid(&held);
    }
    try oracle.expectMirrored(&first, steps.items, &current, SOLID_REACH, &diag);
    // The chain again with every operand renumbered (its entities stored in a shuffled
    // order, the seed the result's counts: no draw of its own), its result this one's
    try oracle.expectRenumberedChain(&first, steps.items, &current, countsSeed(current.counts()), &diag);
    return .checked;
}

const SolidStep = oracle.Step;

/// A seed from a body's counts, alike on every target (`usize` is 32 bits on wasm32).
fn countsSeed(c: Body.Counts) u64 {
    const all = [_]u64{ c.vertices, c.edges, c.coedges, c.loops, c.faces, c.shells };
    return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(&all));
}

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

/// A drawn solid before its placement: a box from `lo` to `hi`, the hull of points, a dome, or
/// a solid with a gap of its own.
const SolidShape = union(enum) {
    box: [2]vec.Vec3,
    hull: struct { points: [MAX_HULL_POINTS]vec.Vec3, n: usize },
    gap: GapShape,
    dome: Dome,

    /// The shape built at the tolerance `t`.
    fn build(self: *const SolidShape, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
        switch (self.*) {
            .box => |b| return boxFrom(b[0], b[1], t, diag),
            .hull => |h| return solid_hull.hull(talloc.allocator(), t, h.points[0..h.n], diag),
            .gap => |g| return g.build(t, diag),
            .dome => |d| return d.build(t, diag),
        }
    }
};

/// The hull of a level ring of `sides` points about `at` and a tip over its middle: a shallow
/// cone, or a lens with a tip as far under it (`DOME_HEIGHTS`).
const Dome = struct {
    at: vec.Vec3,
    sides: usize,
    radius: f64,
    height: f64,
    lens: bool,

    fn build(self: Dome, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
        var points: [DOME_SIDES[DOME_SIDES.len - 1] + 2]vec.Vec3 = undefined;
        for (points[0..self.sides], 0..) |*p, k| {
            const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(self.sides));
            p.* = vec.add(self.at, .{ self.radius * @cos(turn), self.radius * @sin(turn), 0 });
        }
        points[self.sides] = vec.add(self.at, .{ 0, 0, self.height });
        points[self.sides + 1] = vec.add(self.at, .{ 0, 0, -self.height });
        return solid_hull.hull(talloc.allocator(), t, points[0 .. self.sides + 1 + @as(usize, @intFromBool(self.lens))], diag);
    }
};

/// The box from `lo` to `hi` at the tolerance `t`.
pub fn boxFrom(lo: vec.Vec3, hi: vec.Vec3, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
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
pub const GapShape = struct {
    kind: enum { plate, wall, tetrahedron },
    at: vec.Vec3,
    lo: vec.Vec3,
    hi: vec.Vec3,
    xsects: usize,

    pub fn build(self: GapShape, t: tolerance.Tolerance, diag: *Diagnostics) !Body {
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

/// A box, a plate, the hull of grid points, a solid with a gap of its own (`GapShape`) or a
/// dome (`Dome`; last, so a replay line recorded before it draws the kind it drew), placed: sometimes turned about an axis through the grid's middle, sometimes scaled per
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
    const kind = source.valueRangeAtMost(u8, 0, 4);
    if (kind == 4) {
        var dome: Dome = .{ .at = undefined, .sides = DOME_SIDES[source.index(DOME_SIDES.len)], .radius = DOME_RADII[source.index(DOME_RADII.len)], .height = DOME_HEIGHTS[source.index(DOME_HEIGHTS.len)], .lens = source.valueRangeAtMost(u8, 0, 1) == 1 };
        for (&dome.at) |*c| c.* = @floatFromInt(source.valueRangeAtMost(i32, 0, SOLID_GRID));
        try log.add("{s} of {d} sides about ({d}, {d}, {d}), radius {d}, {d} high", .{ if (dome.lens) "lens" else "cone", dome.sides, dome.at[0], dome.at[1], dome.at[2], dome.radius, dome.height });
        drawn = .{ .dome = dome };
    } else if (kind == 3) {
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
        // Its largest coordinate, not its length: one band there lies inside the band at the
        // length, and a replay line recorded at it draws its own move
        const scale = canonical.largestCoordinate(&.{ box.min, box.max });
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
