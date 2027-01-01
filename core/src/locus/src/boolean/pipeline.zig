//! The boolean of two solids with planar faces (docs/architecture.md §7.4, D10, D16, D17):
//! the general imprint–classify–assemble pipeline, its phases separate modules with
//! tables between them, each testable alone, in this order (the layering test holds it):
//!
//! 1. `pave.zig`: every place the operands touch, in order of dimension, as merged
//!    vertices, each edge's paves, each face's section segments, the coplanar face pairs;
//! 2. `imprint.zig`: each face split by its paves and section segments in the overlay,
//!    into fragments;
//! 3. `classify.zig`: each fragment inside, outside, or on a face of the other operand
//!    facing the same or the other way;
//! 4. `select.zig`: Mäntylä's table, the fragments kept, `b`'s turned inward in a
//!    difference; what the cut closed below the tolerance refused where it is kept
//!    (`refuseCollapsed`, `refuseLyingOnOwn`);
//! 5. here, the assembly: the kept fragments sewn into shells (`construct/sew.zig`), one
//!    vertex per merged vertex, each plane and line by provenance (D28, `Provenance`: the
//!    source face's or its coplanar group's plane, the source edge's or the section's
//!    line, copied, never interned again); an edge more than two
//!    fragments use (two solids touching along it) is one edge per solid, its uses paired
//!    by the wedges of material about it (a face holding it across its plane by reach
//!    pairing its own two); a shell enclosing negative volume a void;
//! 6. `simplify.zig`: faces on one plane merged across edges, edges joined across vertices
//!    on a line;
//! 7. the checker: the result passes it or the operation fails with its finding.
//!
//! Typed findings name the entity: failures `TooSmallEdge` (an operand's edge, `pave`),
//! `below_feature_size` (two features of an operand within the tolerance of each other
//! away from where they meet, where the other operand comes within reach of both: at a
//! merged vertex, or in a face's plane, `pave`), `mixed_tolerance` (an operand not valid at
//! the larger tolerance the boolean takes),
//! `imprint_unmatched` and `unclassified` (an operand's face), `pinched` (a result's shell
//! touching itself inside one solid, along a line, at a point or over an area, refused by
//! design), the
//! checker's on the result; warnings `nearly_coplanar` (a face of `a` parallel to one of `b` a hair from its
//! plane, the result's faces that thin) and `solids_touch` (a result's edge where two of
//! its solids touch along a line).
//!
//! An empty operand answers without geometry (the union is the other, a difference
//! without `b` is `a`, the rest are empty). Operands with a curved face are M5's: refused,
//! naming the face. The result's tolerance is the larger of the operands' (§6) unless the
//! options give one; an operand built at another must be valid at it, the checker's and the
//! overlap rules' (`mixed_tolerance`), since the result holds all of it there.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const bbox = @import("../topology/bbox.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const beside = @import("../topology/beside.zig");
const traverse = @import("../topology/traverse.zig");
const check = @import("../topology/check.zig");
const cover = @import("../topology/cover.zig");
const union_find = @import("../math/union_find.zig");
const collect = @import("../spatial/collect.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const trace = @import("../io/trace.zig");
const work = @import("../work.zig");
const curve_surface = @import("../intersect/curve_surface.zig");
const primitives = @import("../construct/primitives.zig");
const sew = @import("../construct/sew.zig");
const in_face = @import("../query/in_face.zig");
const overlap = @import("../query/overlap.zig");
const index_mod = @import("../query/index.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const pave = @import("pave.zig");
const imprint = @import("imprint.zig");
const classify = @import("classify.zig");
const select = @import("select.zig");
const simplify = @import("simplify.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const Body = body_mod.Body;
const Frame = geometry.Frame;
const Box3 = geometry.Box3;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub const Op = select.Op;
pub const Stage = pave.Stage;

/// The milestone of booleans on curved operands.
const CURVED_MILESTONE = 5;
/// The classes a fragment takes (`classify.Class`).
const CLASSES = std.enums.values(classify.Class).len;
/// The source of a record the boolean makes at a tie, not copied from an operand or a
/// section (D28's exceptions, `Provenance.Copy`): a coplanar group's middle plane, a tied
/// block's line between its two edges' lines, a tied shared piece's line through its ends.
const MADE_AT_TIE: u2 = 3;

/// Why a boolean (or a cut by a plane) refuses its input: each finding code an input of
/// valid operands and arguments can provoke, a closed list (research/opengeometry.md §4)
/// that boolean/coverage_test.zig holds the corpus to, every one exercised by some case.
pub const REFUSALS = [_]diagnostics.Code{
    .empty_input, // an operand not a solid, a chain of none
    .bad_tolerance, // a tolerance that isn't one
    .not_finite, // a cut's plane not finite
    .not_positive, // a cut's normal of no length
    .not_implemented, // a curved operand (M5)
    .too_large_for_tolerance, // a coordinate past what the tolerance can weld
    .at_tolerance, // a distance the intersection tolerance to rounding (D27)
    .below_feature_size, // features closer than twice the tolerance (intransitive)
    .mixed_tolerance, // an operand not valid at the larger tolerance the boolean takes
    .gap_too_large, // vertices merged into a ball past the zone
    .edge_too_short, // an edge too short to split where it is met
    .pinched, // a result one shell cannot hold, by design
    .sliver_face, // a result with a face narrower than the zone, by design
};

/// What a boolean warns of, each exercised by the corpus too.
pub const WARNINGS = [_]diagnostics.Code{
    .nearly_coplanar, // faces a hair apart, so the result is as thin
    .solids_touch, // two solids of the result touching along a line
};

/// A boolean's checks of its operands' and its own consistency: no valid input reaches one
/// but through a fault (the fuzzer counts one as a find), so each is made to fire by a test
/// that breaks what it guards (boolean/coverage_test.zig).
pub const GUARDS = [_]diagnostics.Code{
    .list_corrupt, // a list of an operand or of the result a walk cannot follow
    .loop_not_closed, // a loop of the result that does not close, a section left open
    .faces_overlap, // a face of an operand covering part of its plane twice
    .imprint_unmatched, // a crossing the paves missed, made by the overlay
    .unclassified, // a fragment whose every sample lies on the other operand's boundary
    .edge_coedge_count, // an edge of the result its faces do not pair along
};

/// Refusals where something runs out: more entities than an index counts (`Body.MAX_ENTITIES`), no ray
/// of a point's classification clear, a loop's area not measured. No input is known to provoke one, so
/// no case of the coverage test's does; a count of faces or edges at a corner is none (find ug: 64 were).
pub const CAPACITY = [_]diagnostics.Code{.limit_exceeded};

pub const Options = struct {
    common: diagnostics.Options = .{},
    /// The host's number for this operation, in the tag rows the result's faces get (D14,
    /// `topology/tags.zig`: a face split from an operand's, two coincident faces merged).
    tag_op: u32 = 0,
    /// The fast paths in front of the general one (the containment table); false runs the
    /// general path alone, which they must agree with (D17), for tests and for tracing it.
    fast_paths: bool = true,
    /// Classification by contagion over connected components (`classify.run`); false casts
    /// a ray from every fragment, which contagion must agree with, for tests.
    contagion: bool = true,
};

/// How a result face came from an input face, the weaker first: through a chain's steps
/// the stronger stands.
pub const Role = enum {
    /// The whole face, alone: not split, nothing merged into it.
    preserved,
    /// A part of it, or it with other parts of its own operand.
    split,
    /// Made one with a face of the other operand: lying on it (the operands coincident
    /// there) or beside it in one plane.
    merged,
};

/// An input face and a result face made from it.
pub const FaceMap = struct {
    /// The operand's place: 0 for the first, 1 for the second (in a chain, its index).
    operand: u32,
    /// The face's index in its operand and in the result.
    input: u32,
    result: u32,
    role: Role,
    /// Facing the other way: the second operand's inside of a difference.
    reversed: bool,
};

/// What a boolean did, for the host (research/opengeometry.md §4; the typed warnings made
/// concrete): the operation, its quality (exact, or approximate with the largest gap: how
/// far a vertex of the result was moved to meet the other operand), whether the operands
/// had coincident faces, their contacts when they touch without overlapping, each input
/// face's result faces, and for a refusal the stage it came from (an interference class
/// or a later phase). Filled even when the operation fails; sent to the trace as the
/// phase "report".
pub const Report = struct {
    allocator: std.mem.Allocator,
    op: Op = .@"union",
    max_gap: f64 = 0,
    coincident: bool = false,
    /// The points where the operands touch, when no part of either lies inside the other.
    contacts: std.ArrayList(Vec3) = .empty,
    /// Sorted by operand, input face, result face.
    faces: std.ArrayList(FaceMap) = .empty,
    failed_in: ?Stage = null,
    /// In a chain, the operand whose step failed.
    failed_step: ?u32 = null,
    /// Answered by the containment table: the operands met nowhere.
    by_containment: bool = false,
    /// How many interferences of each class the paves found (`pave.INTERFERENCES`' order).
    interferences: [pave.INTERFERENCES.len]u32 = @splat(0),
    /// Each operand's fragments (`a`, `b`) by class (`classify.Class`): with `op`, the rows
    /// of the selection table (`select.keep`) that decided the result.
    fragments: [2][CLASSES]u32 = @splat(@splat(0)),
    /// The fragments classification read by a ray (or beyond the other operand's box), the
    /// fragments their component decided without a reading of their own (contagion), and
    /// the readings that checked an earlier one of their component (each agreed: a
    /// disagreement is refused).
    rays: u32 = 0,
    /// Fragments classified by their own seams (`classify.bySeam`), no ray.
    by_seam: u32 = 0,
    by_contagion: u32 = 0,
    checks: u32 = 0,
    /// The nearest two features of the result that do not meet, when nearer than twice the
    /// intersection tolerance and their gaps, or past it only by the overlap rules' rounding
    /// (`overlap.refuseNear`, which ran the rules on the result for them): where the next
    /// boolean of a chain reaching both will refuse, or may at that rounding (the minimum
    /// feature size, research/consistent-tolerances.md T3).
    near: ?overlap.Near = null,
    /// How much volume the result's faces may have moved from where their pieces lie,
    /// at most: each kept fragment's area times the farthest the plane it was given (its
    /// own, or its coplanar group's: D28) lies from its corners, or from its own face's
    /// plane under them (`fragmentShift`). The volume identities hold to it.
    shift: f64 = 0,

    pub fn init(allocator: std.mem.Allocator) Report {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Report) void {
        self.contacts.deinit(self.allocator);
        self.faces.deinit(self.allocator);
        self.* = undefined;
    }

    pub const Quality = union(enum) { exact, approximate: f64 };

    pub fn quality(self: *const Report) Quality {
        return if (self.max_gap == 0) .exact else .{ .approximate = self.max_gap };
    }

    /// The report as the trace takes it (plain data for std.json).
    fn view(self: *const Report) View {
        return .{ .op = self.op, .quality = if (self.max_gap == 0) "exact" else "approximate", .max_gap = self.max_gap, .coincident = self.coincident, .contacts = self.contacts.items, .faces = self.faces.items, .failed_in = self.failed_in, .failed_step = self.failed_step, .by_containment = self.by_containment, .interferences = &self.interferences, .fragments = self.fragments, .rays = self.rays, .by_seam = self.by_seam, .by_contagion = self.by_contagion, .checks = self.checks, .shift = self.shift, .near = if (self.near) |n| n.distance else null };
    }

    const View = struct { op: Op, quality: []const u8, max_gap: f64, coincident: bool, contacts: []const Vec3, faces: []const FaceMap, failed_in: ?Stage, failed_step: ?u32, by_containment: bool, interferences: []const u32, fragments: [2][CLASSES]u32, rays: u32, by_seam: u32, by_contagion: u32, checks: u32, shift: f64, near: ?f64 };
};

/// `a op b`, a new solid; the operands untouched. What it did goes into `report` when
/// given (and to the trace either way), a refusal's stage among it.
pub fn boolean(allocator: std.mem.Allocator, a: *const Body, b: *const Body, op: Op, options: Options, diag: *Diagnostics, report: ?*Report) Error!Body {
    var own = Report.init(allocator);
    defer own.deinit();
    const r = report orelse &own;
    r.op = op;
    r.failed_in = null;
    var stage: Stage = .operands;
    errdefer {
        r.failed_in = stage;
        trace.data(allocator, &options.common, "boolean", "report", r.view()) catch {};
    }
    const common = options.common;
    try common.checkCancel();
    try trace.arguments(allocator, &common, "boolean", .{ .op = op });
    for ([2]*const Body{ a, b }) |operand| {
        if (operand.kind != .solid) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "an operand: a solid" });
        try planarOnly(operand, diag);
    }
    const tol = common.tolerance orelse Tolerance.merge(a.tol, b.tol);
    try diagnostics.input.tolerance(diag, tol);
    // Coordinates past what the tolerance can decide at (the scale guard), refused before
    // any of them is compared
    try diagnostics.input.scale(diag, @max(try magnitudeOf(a, diag), try magnitudeOf(b, diag)), tol);
    if (a.isEmpty() or b.isEmpty()) {
        const result = try emptyOperand(allocator, a, b, op, tol, common, diag, r);
        try trace.data(allocator, &common, "boolean", "report", r.view());
        return result;
    }
    for ([2]*const Body{ a, b }, 0..) |operand, k| try validAt(allocator, operand, tol, k, common, diag);
    const decide: incidence.Decider = .{ .tol = tol, .scale = @max(check.computedAt(a), check.computedAt(b)) };
    // Both asked, and what outranks the other reported, so the code hangs on no order of theirs
    var refusals: diagnostics.Refusals = .{};
    for ([2]*const Body{ a, b }, 0..) |operand, k| {
        const mark = diagnostics.Refusals.mark(diag);
        featureSize(allocator, operand, decide, k, diag) catch |err| try refusals.caught(diag, mark, err);
    }
    try refusals.settle(diag);

    var paves = try pave.runFor(allocator, a, b, select.cancels(op), tol, common, diag, &stage);
    defer paves.deinit();
    r.interferences = paves.found;
    try common.checkCancel();
    // Operands that met nowhere: the containment table, each shell whole and classified
    // once (the general path's answer, without the overlay and a ray per face)
    const table = options.fast_paths and paves.apart();
    r.by_containment = table;
    stage = .imprint;
    var fragments = if (table) try imprint.wholeFaces(allocator, &paves, diag) else try imprint.run(allocator, &paves, common, diag);
    defer fragments.deinit();
    stage = .classify;
    var stats: classify.Stats = .{};
    const classes = if (table) try classify.byShell(allocator, &paves, &fragments, common, diag, &stats) else try classify.run(allocator, &paves, &fragments, common, options.contagion, diag, &stats);
    r.rays = stats.rays;
    r.by_seam = stats.by_seam;
    r.by_contagion = stats.by_contagion;
    r.checks = stats.checks;
    defer allocator.free(classes);
    for (fragments.items.items, classes) |fragment, c| r.fragments[fragment.operand][@backingInt(c.class)] += 1;
    const keeps = try select.run(allocator, op, &fragments, classes, tol, diag);
    defer allocator.free(keeps);
    try refuseCollapsed(allocator, &paves, &fragments, op, common, diag);
    try refuseLyingOnOwn(allocator, &paves, &fragments, keeps, diag);
    try contacts(&paves, classes, r);
    try common.checkCancel();

    stage = .assemble;
    var made = try assemble(allocator, &paves, &fragments, classes, keeps, tol, options.tag_op, diag);
    defer made.deinit(allocator);
    r.shift = made.shift;
    var result = made.body;
    errdefer result.deinit();
    try trace.phase(allocator, &common, &result, "boolean", "assembled");
    // The Euler operators simplification runs take a structurally valid body: the assembly
    // is checked to that level first, a pinch refused there (the solids fuzzer, 2026-11-13:
    // a pinched difference reached `kef`, whose check in Debug stopped the process)
    try refuseInvalid(allocator, &result, .structural, &.{}, diag);
    stage = .simplify;
    var log: simplify.Log = .{};
    defer log.deinit(allocator);
    try simplify.run(&result, diag, &log);
    try trace.phase(allocator, &common, &result, "boolean", "simplified");
    stage = .check;
    try refuseInvalid(allocator, &result, .geometric, log.slivers.items, diag);
    try faceMap(allocator, &result, &made, &log, options.tag_op, r, diag);
    // How far a vertex was moved to meet the other operand (its ball), or lies from the
    // edge, face or section it was put on
    for (result.vertices.items) |v| if (!v.tombstone) {
        r.max_gap = @max(r.max_gap, v.gap);
    };
    r.max_gap = @max(r.max_gap, made.reach);
    try overlap.warnTouching(allocator, &result, diag);
    var index = try index_mod.FaceIndex.build(allocator, &result, diag);
    defer index.deinit(allocator);
    // A result whose features keep the minimum feature size touches itself only where they
    // meet, which the assembly's pinch test reads from the topology (`refusePinched`); one
    // with a pair nearer may touch itself within the tolerance away from them, where only
    // the overlap rules see it: they decide it there, as for any body (the 10K session on
    // d5d78c4b, 2026-11-19: a difference kept a spike whose root was a triangle 2·xsect a
    // side under a plate, a wall thinner than the tolerance, made pinched; Leo: the rules
    // gated on the result's nearest pair, results with near features still made; one rule
    // with every operation that makes a solid, `overlap.refuseMade`). A short edge
    // `simplify` collapsed was such a pair too, its two ends, and the collapse moved the
    // edges at them by up to its length, which the result's nearest pair no longer shows:
    // the rules run for it as well (`simplify.Collapsed`; find in, the locus_solids session
    // on 38602144: a hull's edge 2e-5 and 1e-9 under a box's side, its ends on two of the
    // box's edges each that far from the box's corners, the pieces between collapsed, laid
    // the hull's edge in the side, and the difference was made pinched along it)
    const label = "faces of the result, within its features nearer than the minimum feature size,";
    r.near = try overlap.refuseNear(allocator, &result, &index, label, common, diag);
    if (r.near == null) if (log.collapsed) |c| {
        const at: diagnostics.EntityRef = if (c.vertex == Body.Remap.NONE) .none else .of(.vertex, c.vertex);
        try overlap.nearRules(allocator, &result, &index, .{ .distance = c.length, .limit = c.limit, .a = at, .b = at }, label, common, diag);
    };
    try trace.data(allocator, &common, "boolean", "report", r.view());
    return result;
}

/// `operands[0] op operands[1] op …` as KupCAD's chains and the mesh engine's batch are: the
/// union of all, the first less the rest, the intersection of all, at the largest of the
/// operands' tolerances unless the options give one.
///
/// The operands of a union, and what a difference takes away, are taken in groups lying apart
/// (`Groups`), each group's bodies side by side in one (`topology/beside.zig`), which is their
/// union: one boolean a group, where one an operand, each over the whole of what was made so
/// far, took time by the list's square and more (400 boxes apart 5 s, 1,600 over 25; 2026-12-30).
/// A group is an operand like any other, so every rule of a boolean holds of a chain. Batches
/// run as a sequence of the groups until General Fuse (§7.4, D17); an intersection's operands
/// follow one by one.
///
/// The report composes the steps': each operand's faces followed to the final result's
/// (`FaceMap.operand` the operand's index), the largest gap, any coincidence, every step's
/// contacts; a refusal's stage and step, the step the first operand of the group it took.
/// One operand gives its copy, at the tolerance the options give if they give one.
pub fn chain(allocator: std.mem.Allocator, operands: []const *const Body, op: Op, options: Options, diag: *Diagnostics, report: ?*Report) Error!Body {
    if (operands.len == 0) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "a chain's operands" });
    var own = Report.init(allocator);
    defer own.deinit();
    const r = report orelse &own;
    r.op = op;
    var steps = options;
    var tol = operands[0].tol;
    for (operands[1..]) |operand| tol = Tolerance.merge(tol, operand.tol);
    tol = options.common.tolerance orelse tol;
    steps.common.tolerance = tol;
    if (operands.len == 1) {
        try diagnostics.input.tolerance(diag, tol);
        try wholeFaces(allocator, &r.faces, 0, operands[0], 0);
        try trace.data(allocator, &options.common, "chain", "report", r.view());
        return heldAt(allocator, operands[0], tol, 0, options.common, diag);
    }
    errdefer trace.data(allocator, &options.common, "chain", "report", r.view()) catch {};
    var fewest = try Groups.of(allocator, operands, op, tol, .fewest, diag, r);
    defer fewest.deinit(allocator);
    if (!fewest.reordered) return inGroups(allocator, operands, op, &fewest, steps, diag, r);
    // Two operands near each other taken the other way round: a refusal there may be of what is
    // made on the way alone (two pockets meeting along an edge, before the one between them that
    // takes the edge away), so it is no answer; in the list's order it is
    var trial = Report.init(allocator);
    defer trial.deinit();
    trial.op = op;
    var found = Diagnostics.init(allocator);
    defer found.deinit();
    const made = inGroups(allocator, operands, op, &fewest, steps, &found, &trial);
    if (made) |_| {} else |e| switch (e) {
        error.Degenerate, error.TooSmallEdge => {
            var kept = try Groups.of(allocator, operands, op, tol, .in_order, diag, r);
            defer kept.deinit(allocator);
            return inGroups(allocator, operands, op, &kept, steps, diag, r);
        },
        else => {},
    }
    std.mem.swap(Report, r, &trial);
    errdefer if (made) |body| {
        var b = body;
        b.deinit();
    } else |_| {};
    for (found.findings.items) |f| try diag.add(f);
    return made;
}

/// The chain in the steps `groups` gives (two at least), at the tolerance `options` give.
fn inGroups(allocator: std.mem.Allocator, operands: []const *const Body, op: Op, groups: *const Groups, options: Options, diag: *Diagnostics, r: *Report) Error!Body {
    const tol = options.common.tolerance.?;
    var map: std.ArrayList(FaceMap) = .empty;
    defer map.deinit(allocator);
    var held: ?Body = null;
    errdefer if (held) |*h| h.deinit();
    var first = try groups.take(allocator, operands, 0, tol, options.common, diag, r);
    defer first.deinit(allocator);
    for (first.members, first.first_face) |k, at| try wholeFaces(allocator, &map, k, operands[k], at);
    for (1..groups.len()) |g| {
        var next = try groups.take(allocator, operands, g, tol, options.common, diag, r);
        defer next.deinit(allocator);
        var step = Report.init(allocator);
        defer step.deinit();
        const current = if (held) |*h| h else first.body;
        var made = boolean(allocator, current, next.body, op, options, diag, &step) catch |e| {
            r.failed_in = step.failed_in;
            r.failed_step = next.members[0];
            return e;
        };
        errdefer made.deinit();
        try compose(allocator, &map, &step, &next);
        r.max_gap = @max(r.max_gap, step.max_gap);
        r.coincident = r.coincident or step.coincident;
        for (&r.interferences, step.interferences) |*total, n| total.* += n;
        r.rays += step.rays;
        r.by_seam += step.by_seam;
        r.by_contagion += step.by_contagion;
        r.checks += step.checks;
        r.near = step.near;
        for (&r.fragments, step.fragments) |*row, step_row| for (row, step_row) |*total, n| {
            total.* += n;
        };
        try r.contacts.appendSlice(allocator, step.contacts.items);
        if (held) |*h| h.deinit();
        held = made;
    }
    try r.faces.appendSlice(allocator, map.items);
    try trace.data(allocator, &options.common, "chain", "report", r.view());
    // Two groups at least (`Groups.of`), so one step was made
    return held.?;
}

/// Operand `k`'s faces, each its own, from face `at` of a body it is in.
fn wholeFaces(allocator: std.mem.Allocator, map: *std.ArrayList(FaceMap), k: u32, operand: *const Body, at: u32) Error!void {
    for (operand.faces.items, 0..) |f, i| {
        if (!f.flags.tombstone) try map.append(allocator, .{ .operand = k, .input = @intCast(i), .result = at + @as(u32, @intCast(i)), .role = .preserved, .reversed = false });
    }
}

/// A chain's operands in groups, each a step's operand. In a group of a union, or of what a
/// difference takes away, no two operands come within reach of each other: their boxes lie
/// farther apart than anything in a boolean or its result reaches (`CLEAR`), so side by side
/// they are a valid body, their union, and what one boolean decides at one of them hangs on no
/// other. Each operand goes into the first group it is clear of, in the operands' order
/// (`.fewest`: boxes in a row, each on the next, two), or into the first after every group an
/// earlier operand near it is in (`.in_order`): each two operands near each other are then taken
/// as the list has them, so what is made on the way is, about any point, what one boolean an
/// operand makes on the way there.
const Groups = struct {
    /// The operands, group after group, in increasing order in each.
    members: []u32,
    /// Where each group starts in `members`, and the end.
    starts: []u32,
    /// Whether an operand is taken before an earlier one of the list near it.
    reordered: bool,

    const Way = enum { fewest, in_order };

    /// How many times the farthest a boolean's features may lie apart and still be near
    /// (`overlap.nearest`: twice the intersection tolerance and two vertices' gaps) a group's
    /// boxes lie apart at least. Any number from 1 up holds; two operands left in two groups by
    /// it cost a step, never an answer.
    const CLEAR = 2;

    fn of(allocator: std.mem.Allocator, operands: []const *const Body, op: Op, tol: Tolerance, way: Way, diag: *Diagnostics, r: *Report) Error!Groups {
        errdefer r.failed_in = .operands;
        try diagnostics.input.tolerance(diag, tol);
        const NONE = std.math.maxInt(u32);
        const group = try allocator.alloc(u32, operands.len);
        defer allocator.free(group);
        // One of two, one of an intersection's, or a difference's first is a group of its own
        const alone: usize = if (op == .intersection or operands.len == 2) operands.len else if (op == .difference) 1 else 0;
        // The others' are found in order below, each read by the operands after it alone
        for (group[0..alone], 0..) |*g, k| g.* = @intCast(k);
        var count: u32 = @intCast(alone);
        var reordered = false;
        if (alone < operands.len) {
            const boxes = try allocator.alloc(Box3, operands.len - alone);
            defer allocator.free(boxes);
            var largest: f64 = 0;
            // What a boolean refuses of an operand, before a box is read of any
            for (operands, 0..) |operand, k| {
                errdefer r.failed_step = @intCast(k);
                if (operand.kind != .solid) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "an operand: a solid" });
                try planarOnly(operand, diag);
                try diagnostics.input.scale(diag, try magnitudeOf(operand, diag), tol);
                largest = @max(largest, check.computedAt(operand));
            }
            const decide: incidence.Decider = .{ .tol = tol, .scale = largest };
            const clear = CLEAR * (2 * tol.xsect + 2 * tol.zone + decide.band());
            for (operands[alone..], boxes) |operand, *box| {
                // An empty body has no place: any will do
                const own = if (operand.isEmpty()) Box3.ofPoint(vec.ZERO3) else bbox.bodyBounds(operand) catch return corrupt(diag);
                box.* = own.inflated(clear / 2);
            }
            var tree = try bvh_mod.Bvh.build(allocator, boxes);
            defer tree.deinit(allocator);
            // The groups an operand's neighbours are in, marked with the operand
            const taken = try allocator.alloc(u32, operands.len + 1);
            defer allocator.free(taken);
            @memset(taken, NONE);
            var near: Neighbours = .{ .group = group[alone..], .taken = taken };
            for (boxes, group[alone..], 0..) |box, *g, i| {
                near.of = @intCast(i);
                near.last = NONE;
                tree.query(box, &near, Neighbours.mark);
                g.* = switch (way) {
                    .fewest => for (@intCast(alone)..count + 1) |c| {
                        if (taken[c] != i) break @intCast(c);
                    } else unreachable,
                    .in_order => if (near.last == NONE) @intCast(alone) else near.last + 1,
                };
                if (near.last != NONE and near.last > g.*) reordered = true;
                count = @max(count, g.* + 1);
            }
            // All clear of each other: the first and the rest, so that a boolean makes the result
            if (count == 1) {
                @memset(group[1..], 1);
                count = 2;
            }
        }
        const starts = try allocator.alloc(u32, count + 1);
        errdefer allocator.free(starts);
        @memset(starts, 0);
        for (group) |g| starts[g + 1] += 1;
        for (starts[1..], starts[0..count]) |*at, before| at.* += before;
        const members = try allocator.alloc(u32, operands.len);
        const next = allocator.dupe(u32, starts[0..count]) catch |e| {
            allocator.free(members);
            return e;
        };
        defer allocator.free(next);
        for (group, 0..) |g, k| {
            members[next[g]] = @intCast(k);
            next[g] += 1;
        }
        return .{ .members = members, .starts = starts, .reordered = reordered };
    }

    const Neighbours = struct {
        group: []const u32,
        taken: []u32,
        of: u32 = 0,
        /// The last group a neighbour before it is in, or none (`maxInt`).
        last: u32 = std.math.maxInt(u32),

        fn mark(self: *Neighbours, other: u32) bool {
            work.add(.chain_neighbours, 1);
            if (other < self.of) {
                const g = self.group[other];
                self.taken[g] = self.of;
                if (self.last == std.math.maxInt(u32) or g > self.last) self.last = g;
            }
            return true;
        }
    };

    fn deinit(self: *Groups, allocator: std.mem.Allocator) void {
        allocator.free(self.members);
        allocator.free(self.starts);
        self.* = undefined;
    }

    fn len(self: *const Groups) usize {
        return self.starts.len - 1;
    }

    /// Group `g` as a boolean's operand: its one member, or its members side by side at `tol`,
    /// each valid there first (`validAt`), as a boolean takes an operand.
    fn take(self: *const Groups, allocator: std.mem.Allocator, operands: []const *const Body, g: usize, tol: Tolerance, common: diagnostics.Options, diag: *Diagnostics, r: *Report) Error!Taken {
        const members = self.members[self.starts[g]..self.starts[g + 1]];
        const first_face = try allocator.alloc(u32, members.len);
        errdefer allocator.free(first_face);
        first_face[0] = 0;
        if (members.len == 1) return .{ .members = members, .first_face = first_face, .body = operands[members[0]], .placed = null };
        const bodies = try allocator.alloc(*const Body, members.len);
        defer allocator.free(bodies);
        for (members, bodies) |k, *body| {
            errdefer {
                r.failed_in = .operands;
                r.failed_step = k;
            }
            body.* = operands[k];
            try common.checkCancel();
            try validAt(allocator, body.*, tol, k, common, diag);
        }
        const placed = try allocator.create(Body);
        errdefer allocator.destroy(placed);
        placed.* = beside.place(allocator, bodies, tol, first_face) catch |e| return diagnostics.tooMany(diag, e);
        return .{ .members = members, .first_face = first_face, .body = placed, .placed = placed };
    }

    /// A group taken as an operand: the operands in it, and where each one's faces start.
    const Taken = struct {
        members: []const u32,
        first_face: []u32,
        body: *const Body,
        placed: ?*Body,

        fn deinit(self: *Taken, allocator: std.mem.Allocator) void {
            allocator.free(self.first_face);
            if (self.placed) |body| {
                body.deinit();
                allocator.destroy(body);
            }
            self.* = undefined;
        }

        /// The operand that face `f` of the group's body is of, and the face of it.
        fn source(self: *const Taken, f: u32) struct { u32, u32 } {
            const at = std.sort.upperBound(u32, self.first_face, f, order) - 1;
            return .{ self.members[at], f - self.first_face[at] };
        }

        fn order(f: u32, at: u32) std.math.Order {
            return std.math.order(f, at);
        }
    };
};

/// The running face map through one more step of a chain: each entry's face of the running
/// result followed to the step's result faces, the roles composed (merged over split over
/// preserved), and the faces of the step's second operand, the group `taken`, added.
fn compose(allocator: std.mem.Allocator, map: *std.ArrayList(FaceMap), step: *const Report, taken: *const Groups.Taken) Error!void {
    var next: std.ArrayList(FaceMap) = .empty;
    defer next.deinit(allocator);
    // The step's faces are sorted by operand, then input face
    const faces = step.faces.items;
    const second = std.sort.partitionPoint(FaceMap, faces, {}, struct {
        fn ofFirst(_: void, s: FaceMap) bool {
            return s.operand == 0;
        }
    }.ofFirst);
    work.add(.chain_faces, map.items.len + faces.len);
    for (map.items) |e| {
        const from = std.sort.lowerBound(FaceMap, faces[0..second], e.result, struct {
            fn order(input: u32, s: FaceMap) std.math.Order {
                return std.math.order(input, s.input);
            }
        }.order);
        for (faces[from..second]) |s| {
            if (s.input != e.result) break;
            try next.append(allocator, .{ .operand = e.operand, .input = e.input, .result = s.result, .role = stronger(e.role, s.role), .reversed = e.reversed or s.reversed });
        }
    }
    for (faces[second..]) |s| {
        const k, const input = taken.source(s.input);
        try next.append(allocator, .{ .operand = k, .input = input, .result = s.result, .role = s.role, .reversed = s.reversed });
    }
    const Order = struct {
        fn lessThan(_: void, x: FaceMap, y: FaceMap) bool {
            if (x.operand != y.operand) return x.operand < y.operand;
            if (x.input != y.input) return x.input < y.input;
            return x.result < y.result;
        }
    };
    std.mem.sort(FaceMap, next.items, {}, Order.lessThan);
    // A face reaching one result face by two ways was in two pieces: split at least
    map.clearRetainingCapacity();
    for (next.items) |e| {
        if (map.items.len > 0) {
            const last = &map.items[map.items.len - 1];
            if (last.operand == e.operand and last.input == e.input and last.result == e.result) {
                last.role = stronger(stronger(last.role, e.role), .split);
                last.reversed = last.reversed or e.reversed;
                continue;
            }
        }
        try map.append(allocator, e);
    }
}

fn stronger(x: Role, y: Role) Role {
    return @fromBackingInt(@intCast(@max(@backingInt(x), @backingInt(y))));
}

/// Whether the operands had coincident faces, and where they touch when no part of
/// either lies inside the other: the merged vertices on faces of both.
fn contacts(paves: *const pave.Paves, classes: []const classify.Classified, r: *Report) Error!void {
    var inside = false;
    for (classes) |c| {
        inside = inside or c.class == .inside;
        r.coincident = r.coincident or c.class == .on_same or c.class == .on_opposite;
    }
    if (inside) return;
    // Each merged vertex's operands, from the faces it lies on
    const on = try r.allocator.alloc(u2, paves.points.items.len);
    defer r.allocator.free(on);
    @memset(on, 0);
    for (paves.incidences.items) |inc| on[inc.vertex] |= @as(u2, 1) << inc.face.operand;
    for (on, 0..) |operands, v| if (operands == 3) try r.contacts.append(r.allocator, paves.point(@intCast(v)));
}

/// Operand `k`'s minimum feature size at the boolean's tolerance (architecture §3, T3;
/// Stroud p.466, as ACIS refuses a body below its resolution): two features of it that do
/// not meet (a vertex and an edge or a face it is not on, two edges sharing no vertex)
/// nearer than twice the intersection tolerance and their vertices' gaps are within the
/// boolean's reach of one point at once, and no decision of the tolerance there keeps them
/// apart. Refused (`below_feature_size`; at that distance to rounding `at_tolerance`,
/// D27), naming the first feature, before any interference is decided, whether or not
/// the other operand comes near (Leo, 2026-11-15: one precondition in place of the
/// refusals the paves added find by find where the other operand reached such a pair).
/// Decided by the pair farthest inside its limit (`overlap.nearest`), so at that distance
/// to rounding only where no pair lies clearly within its own. The second of two limits,
/// kept on purpose (Leo, 2026-12-22): what a producer makes is refused only where the
/// overlap rules find a fault, about the intersection tolerance (`overlap.refuseMade`), so
/// a valid body, a boolean's own result among them, may be nearer than this and is
/// refused here as an operand. A body is valid on its own; a boolean needs room for its
/// reach about each feature. One limit, this one at every producer, refused 12.2% of the
/// STEP corpus and dropped the edge matrix's first-step made rate from 61% to 33%
/// (measured 2026-12-22, before find kz's fix of `overlap.nearest`).
fn featureSize(allocator: std.mem.Allocator, operand: *const Body, decide: incidence.Decider, k: usize, diag: *Diagnostics) Error!void {
    var index = try index_mod.FaceIndex.build(allocator, operand, diag);
    defer index.deinit(allocator);
    const near = try overlap.nearest(allocator, operand, &index, decide.tol, decide.band(), diag) orelse return;
    const label = if (k == 0) "two features of the first operand that do not meet," else "two features of the second operand that do not meet,";
    return switch (decide.within(near.distance, near.limit)) {
        .apart => {},
        .same => diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = near.a, .label = label, .measured = near.distance, .threshold = near.limit }),
        .at_tolerance => |c| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = near.a, .label = label, .measured = c.measured, .threshold = c.limit }),
    };
}

/// Operand `k` as the boolean holds it, at the boolean's tolerance `tol`: one built at
/// another (a finer zone, the other operand's the larger, which the boolean takes; §6) must
/// pass the checker and the overlap rules there, or the result, held at `tol` throughout,
/// does not. Refused `mixed_tolerance`, naming what fails (research/consistent-tolerances.md's
/// gap draws, 2026-11-14: a flat tetrahedron 3e-5 thick at a zone of 1e-5, its own opposite
/// faces within the intersection tolerance of a plate's 1e-4, joined with it whole, the
/// union's faces meeting away from their boundaries).
fn validAt(allocator: std.mem.Allocator, operand: *const Body, tol: Tolerance, k: usize, common: diagnostics.Options, diag: *Diagnostics) Error!void {
    if (std.meta.eql(operand.tol, tol)) return;
    var held = operand.clone(allocator) catch |e| return diagnostics.tooMany(diag, e);
    defer held.deinit();
    held.tol = tol;
    const label = if (k == 0) "the first operand" else "the second operand";
    var report = try check.run(allocator, &held, .global);
    defer report.deinit(allocator);
    if (report.first()) |f| return diag.fail(error.InvalidInput, .{ .code = .mixed_tolerance, .entity = f.entity, .label = label, .measured = operand.tol.zone, .threshold = tol.zone });
    var scratch = Diagnostics.init(allocator);
    defer scratch.deinit();
    overlap.check(allocator, &held, common, &scratch) catch |e| switch (e) {
        // A pinch too: faces of the operand back to back within the larger tolerance are the
        // solid touching itself over an area there (`overlap.backToBack`), not at its own
        error.NotValid, error.Degenerate => return diag.fail(error.InvalidInput, .{ .code = .mixed_tolerance, .entity = scratch.first().?.entity, .label = label, .measured = operand.tol.zone, .threshold = tol.zone }),
        else => return e,
    };
}

/// The checker's first failure on `body` up to `level` as the operation's (`NotValid` with
/// the finding); a pinch was refused before (`overlap.refusePinched`). A face narrower than the
/// zone (`sliver_face`) is a result the model cannot hold, refused by design
/// (`Degenerate`) as the builder refuses such a body: the paves keep features past the
/// intersection tolerance distinct, and a cut just past it from an edge leaves faces of an
/// inradius under the zone (0.41 of the distance at a right angle). So is an edge too short
/// (`edge_too_short`) among `slivers`, the short edges simplification left, as a
/// collapse would leave a face a sliver (find ko) or was refused (find lb's check)
/// (`simplify.recordSlivers`; `TooSmallEdge`),
/// or the minimum feature size long to rounding (`at_tolerance`, `TooSmallEdge` alike).
/// Only when such sizes are all the checker finds, so no fault is named as one. Of the
/// checker's failures, which come in the result's storage order, the first by
/// `Code.outranks` is reported (`diagnostics.Refusals`, architecture §4.1): a fault before
/// a size, and of two faults one, whichever entity the result stores first. The faults go
/// in first, so an edge too short that is a fault (not among `slivers`) is reported before
/// one refused by design, whichever the result stores first. Public for its test
/// (pipeline_test.zig).
pub fn refuseInvalid(allocator: std.mem.Allocator, body: *const Body, level: check.Level, slivers: []const u32, diag: *Diagnostics) Error!void {
    var checked = try check.run(allocator, body, level);
    defer checked.deinit(allocator);
    var refusals: diagnostics.Refusals = .{};
    for ([_]bool{ false, true }) |by_design| for (checked.findings.items) |g| {
        if (g.severity != .failure) continue;
        const err: Error = switch (g.code) {
            .sliver_face => error.Degenerate,
            .edge_too_short => if (g.entity.kind == .edge and std.mem.indexOfScalar(u32, slivers, g.entity.index) != null) error.TooSmallEdge else error.NotValid,
            // Such an edge the minimum feature size long to rounding (the rule's band, D27):
            // the same edge-length rule, the same refusal by design
            .at_tolerance => switch (g.entity.kind) {
                .edge => if (std.mem.indexOfScalar(u32, slivers, g.entity.index) != null) error.TooSmallEdge else error.NotValid,
                // A face the zone wide to rounding, the sliver rule's band
                .face => error.Degenerate,
                else => error.NotValid,
            },
            else => error.NotValid,
        };
        if ((err != error.NotValid) == by_design) refusals.add(err, g);
    };
    return refusals.settle(diag);
}

/// `NotImplemented` naming the first face of `body` that is not planar or has an edge that
/// is not a line.
fn planarOnly(body: *const Body, diag: *Diagnostics) Error!void {
    var faces = traverse.BodyFaces.init(body);
    while (faces.next() catch return corrupt(diag)) |f| {
        var straight = body.face(f).surface.kind == .plane;
        var loops = traverse.Loops.init(body, f);
        while (straight) {
            const l = (loops.next() catch return corrupt(diag)) orelse break;
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| straight = straight and body.edge(body.coedge(c).edge).curve.kind == .line;
        }
        if (!straight) return diag.fail(error.NotImplemented, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(f)), .label = "a boolean of an operand with a curved face or edge", .threshold = CURVED_MILESTONE });
    }
}

/// An empty operand's answer: the other operand's copy, each of its faces preserved, or the
/// empty solid, at the boolean's tolerance `tol` as every answer is (`heldAt`).
fn emptyOperand(allocator: std.mem.Allocator, a: *const Body, b: *const Body, op: Op, tol: Tolerance, common: diagnostics.Options, diag: *Diagnostics, r: *Report) Error!Body {
    const keep: ?*const Body = switch (op) {
        .@"union" => if (a.isEmpty()) b else a,
        .difference => a,
        .intersection => null,
    };
    if (keep) |body| if (!body.isEmpty()) {
        const operand: u1 = if (body == a) 0 else 1;
        for (body.faces.items, 0..) |f, i| {
            if (f.flags.tombstone) continue;
            try r.faces.append(allocator, .{ .operand = operand, .input = @intCast(i), .result = @intCast(i), .role = .preserved, .reversed = false });
        }
        return heldAt(allocator, body, tol, operand, common, diag);
    };
    var empty = Body.empty(allocator, tol);
    empty.kind = .solid;
    return empty;
}

/// A copy of operand `k` as the answer at the boolean's tolerance `tol`: valid there
/// (`validAt`, `mixed_tolerance`), as the general path takes its operands, and holding
/// it. A copy keeping its own tolerance answered `a ∪ ∅` and `a ∩ ∅` at different
/// zones, and ignored a tolerance the options gave (the audit of 2026-12-06, B2).
fn heldAt(allocator: std.mem.Allocator, body: *const Body, tol: Tolerance, k: usize, common: diagnostics.Options, diag: *Diagnostics) Error!Body {
    try validAt(allocator, body, tol, k, common, diag);
    var copy = body.clone(allocator) catch |e| return diagnostics.tooMany(diag, e);
    copy.tol = tol;
    return copy;
}

/// One use of an edge by a kept fragment, for pairing the uses of an edge more than two
/// fragments share.
/// A fragment's use of an edge spec: the spec, and the face it bounds. Public, with
/// `pairTouching`, for the coverage test's case of the guard there (`edge_coedge_count`).
pub const Use = struct {
    spec: u32,
    face: u32,
};

/// Two uses of an edge across their faces' planes, parallel within the angle, by how far
/// from parallel (`1 − |cos|`).
const Couple = struct {
    u: u32,
    v: u32,
    measure: f64,

    fn lessThan(_: void, x: Couple, y: Couple) bool {
        if (x.measure != y.measure) return x.measure < y.measure;
        return if (x.u != y.u) x.u < y.u else x.v < y.v;
    }
};

/// A fragment running along a piece of an edge, kept in the result or not.
const EdgeRun = struct {
    fragment: u32,
    /// The merged vertex its loop comes to the piece at.
    from: u32,
};

/// The fragments along pieces of edges, by the pieces' merged ends (`pieceKey`).
const Pieces = std.AutoHashMapUnmanaged([2]u32, std.ArrayList(EdgeRun));

fn pieceKey(u: u32, v: u32) [2]u32 {
    return .{ @min(u, v), @max(u, v) };
}

/// Where the result's faces came from, for the side one lies on of another parallel to it
/// within the angular tolerance (`pairByWedges`): each face's fragment (`face_fragment`),
/// its class (`classes`) and whether it was kept flipped (`keeps`).
pub const Sides = struct {
    paves: *const pave.Paves,
    fragments: *const imprint.Fragments,
    classes: []const classify.Classified,
    keeps: []const select.Keep,
    face_fragment: []const u32,
    /// Each vertex of the result as built: the merged vertex it is.
    merged_of: []const u32,

    /// The edge of its operand that use `u`'s piece runs along: the one edge of the
    /// operand's face the use's fragment is a piece of with a pave block between the use's
    /// merged ends; null where the face has none, or two (`pairByWedges`).
    fn operandEdge(self: Sides, specs: []const sew.EdgeSpec, uses: []const Use, u: u32) ?types.EdgeIndex {
        const fragment = self.fragments.items.items[self.face_fragment[uses[u].face]];
        const body = self.paves.operands[fragment.operand];
        const ends = [2]u32{ self.merged_of[@backingInt(specs[uses[u].spec].start)], self.merged_of[@backingInt(specs[uses[u].spec].end)] };
        var found: ?types.EdgeIndex = null;
        var loops = traverse.Loops.init(body, types.FaceIndex.of(fragment.face));
        while (loops.next() catch return null) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return null) |c| {
                const e = body.coedge(c).edge;
                if (found == e) continue;
                const blocks = self.paves.edge_paves[fragment.operand][@backingInt(e)].items;
                const holds = for (blocks[0 .. blocks.len - 1], blocks[1..]) |p, q| {
                    if ((p.vertex == ends[0] and q.vertex == ends[1]) or (p.vertex == ends[1] and q.vertex == ends[0])) break true;
                } else false;
                if (!holds) continue;
                if (found != null) return null;
                found = e;
            }
        }
        return found;
    }

    /// Whether the result's use `y` lies in front of its use `x`, two uses of faces of one
    /// operand along two copies of one edge of it (two edges between the same two vertices
    /// of it: two of its solids touching along the line), as the operand has them: each
    /// face bounds its own solid and lies outside the other's, in front of it; flipped as
    /// kept. Null for uses of two operands, not traced to such edges (`operandEdge`), or
    /// along one edge: its two faces bound a knife's wedge of material between them, each
    /// behind the other, or a crack's empty sliver, each in front, and the edge alone does
    /// not tell which (their corners and classes do). `knives` says of each whether its solid is a
    /// knife along its edge (`knifeAt`): the other is in front of both sides of one, over the one
    /// or under the other, which tells no order.
    fn byOperandEdges(self: Sides, specs: []const sew.EdgeSpec, uses: []const Use, x: u32, y: u32) ?struct { front: bool, knives: [2]bool } {
        const i = self.face_fragment[uses[x].face];
        const j = self.face_fragment[uses[y].face];
        const operand = self.fragments.items.items[i].operand;
        if (self.fragments.items.items[j].operand != operand) return null;
        const ex = self.operandEdge(specs, uses, x) orelse return null;
        const ey = self.operandEdge(specs, uses, y) orelse return null;
        if (ex == ey) return null;
        const body = self.paves.operands[operand];
        const a = body.edge(ex);
        const b = body.edge(ey);
        if (!((a.start == b.start and a.end == b.end) or (a.start == b.end and a.end == b.start))) return null;
        return .{ .front = self.keeps[i] != .flip, .knives = .{ self.knifeAt(operand, ex), self.knifeAt(operand, ey) } };
    }

    /// Whether the two faces of `operand` along its straight edge `e` bound a knife there: parallel
    /// within the angular tolerance, facing apart, leaving the edge on one side of it with the
    /// material between them.
    fn knifeAt(self: Sides, operand: u1, e: types.EdgeIndex) bool {
        const body = self.paves.operands[operand];
        const line = switch (body.geometry.curve(body.edge(e).curve)) {
            .line => |l| l,
            .circle, .ellipse, .nurbs => return false,
        };
        const first = body.edge(e).coedge;
        const second = body.coedge(first).partner;
        if (second == .none) return false;
        const n1 = in_face.outwardNormal(body, body.loop(body.coedge(first).loop).face, .{ 0, 0 });
        const n2 = in_face.outwardNormal(body, body.loop(body.coedge(second).loop).face, .{ 0, 0 });
        if (vec.dot(n1, n2) >= 0 or !self.paves.tol.parallel(n1, n2)) return false;
        const along = vec.scale(line.d, if (body.coedge(first).same_sense) 1 else -1);
        return vec.dot(vec.cross(n1, n2), along) > 0;
    }

    /// Puts the first operand's uses before the second's in `list`, one edge's, where every
    /// one's fragment is outside the other operand, and gives how many
    /// they are; else 0, the list as it was.
    fn splitApart(self: Sides, uses: []const Use, list: []u32) usize {
        var first: usize = 0;
        for (list) |u| {
            const i = self.face_fragment[uses[u].face];
            if (self.classes[i].class != .outside) return 0;
            if (self.fragments.items.items[i].operand == 0) first += 1;
        }
        const ByOperand = struct {
            sides: Sides,
            uses: []const Use,

            fn operand(ctx: @This(), u: u32) u1 {
                return ctx.sides.fragments.items.items[ctx.sides.face_fragment[ctx.uses[u].face]].operand;
            }

            fn lessThan(ctx: @This(), x: u32, y: u32) bool {
                return ctx.operand(x) < ctx.operand(y);
            }
        };
        std.mem.sort(u32, list, ByOperand{ .sides = self, .uses = uses }, ByOperand.lessThan);
        return first;
    }

    /// The two pairs of the uses `list` of one edge from vertex `lo` along `axis`, where
    /// the result is what two solids share (an intersection, or a difference as the first
    /// with the second's outside), each with two faces there, none dropped, and every one
    /// of the four inside the other: the empty spaces about the edge touch along it, the
    /// counterpart of `splitApart`, so the material between them runs from a face of the one
    /// to a face of the other, each use with the other operand's that faces it. Null
    /// elsewhere.
    ///
    /// The classes alone tell it, no turn: a thin tip along the edge inside a block, the
    /// block's top 0.0115 rad under the tip's about the edge and over it everywhere else
    /// (the edge the two share within the tolerance only), their normals 0.018 rad apart
    /// and so not parallel, was sorted with the block's top inside the tip, and the
    /// difference refused `edge_coedge_count` (find sn, 2026-12-30).
    fn voidsApart(self: Sides, specs: []const sew.EdgeSpec, uses: []const Use, normals: []const Vec3, lo: u32, axis: Vec3, list: []const u32) ?[2][2]u32 {
        if (list.len != 4) return null;
        // Each operand's use with material ahead, turning about the axis, and its other
        var ahead: [2]?u32 = @splat(null);
        var behind: [2]?u32 = @splat(null);
        for (list) |u| {
            const i = self.face_fragment[uses[u].face];
            switch (self.classes[i].class) {
                .inside => {},
                .outside => if (!self.differs(uses, list)) return null,
                else => return null,
            }
            const slot = if (materialAhead(specs, uses, normals, lo, axis, u)) &ahead else &behind;
            const operand = self.fragments.items.items[i].operand;
            if (slot[operand] != null) return null;
            slot[operand] = u;
        }
        return .{ .{ ahead[0].?, behind[1].? }, .{ ahead[1].?, behind[0].? } };
    }

    /// Adds to each piece in `pieces` the fragments that run along it, kept and dropped.
    fn gatherRuns(self: Sides, allocator: std.mem.Allocator, pieces: *Pieces) error{OutOfMemory}!void {
        for (0..self.fragments.items.items.len) |i| for (self.fragments.loopsOf(i)) |loop| {
            const vertices = self.fragments.loopVertices(loop);
            for (vertices, 0..) |v, j| {
                const list = pieces.getPtr(pieceKey(v, vertices[(j + 1) % vertices.len])) orelse continue;
                try list.append(allocator, .{ .fragment = @intCast(i), .from = v });
            }
        };
    }

    /// Whether every one of the fragments of `runs` is in the result.
    fn allKept(self: Sides, runs: []const EdgeRun) bool {
        return for (runs) |run| {
            if (self.keeps[run.fragment] == .drop) break false;
        } else true;
    }

    /// Whether one of the uses `list` is of a face kept turned over: a difference's.
    fn differs(self: Sides, uses: []const Use, list: []const u32) bool {
        return for (list) |u| {
            if (self.flipped(uses[u].face)) break true;
        } else false;
    }

    /// Whether the result's faces `x` and `y` are of one operand.
    fn oneOperand(self: Sides, x: u32, y: u32) bool {
        return self.fragments.items.items[self.face_fragment[x]].operand == self.fragments.items.items[self.face_fragment[y]].operand;
    }

    /// Whether the result's face `x` is its operand's turned over.
    fn flipped(self: Sides, x: u32) bool {
        return self.keeps[self.face_fragment[x]] == .flip;
    }

    /// Whether the result's face `y` lies in front of its face `x` (on the side of `x`'s
    /// normal in the result), as the classification decided `y`'s fragment against `x`'s
    /// operand: outside it in front of `x`, inside it behind, `x`'s operand's material
    /// lying behind `x` along the edge; null where it decided no such side. Of one
    /// operand, or a fragment on a face of the other (a twin's class), by `y`'s corners
    /// against `x`'s face (`classify.cornersSide`); null where they tell no side.
    fn inFront(self: Sides, x: u32, y: u32) ?bool {
        const i = self.face_fragment[x];
        const j = self.face_fragment[y];
        const fragment = self.fragments.items.items[i];
        const side: classify.Class = if (self.fragments.items.items[j].operand != fragment.operand and self.classes[j].class != .on_same and self.classes[j].class != .on_opposite) self.classes[j].class else side: {
            const body = self.paves.operands[fragment.operand];
            const g = types.FaceIndex.of(fragment.face);
            break :side classify.cornersSide(self.paves, self.fragments, j, body, g, in_face.outwardNormal(body, g, .{ 0, 0 })) orelse return null;
        };
        return (side == .outside) != (self.keeps[i] == .flip);
    }
};

/// The assembled body and where its faces came from, for the face map.
const Made = struct {
    body: Body,
    /// Each face of the body as built (before simplification): its fragment and its tag.
    face_fragment: []u32,
    face_tag: []types.Tag,
    operands: [2]*const Body,
    /// How many fragments each operand's face split into, by face index.
    pieces: [2][]u32,
    /// Where the second operand's tags start in the body's tag table.
    tag_offset: u32,
    fragments: *const imprint.Fragments,
    classes: []const classify.Classified,
    keeps: []const select.Keep,
    /// `Report.shift`.
    shift: f64 = 0,
    /// The largest distance of a vertex the result uses from what the paves put it on
    /// (`Paves.reach`), for `Report.max_gap`.
    reach: f64 = 0,

    fn deinit(self: *Made, allocator: std.mem.Allocator) void {
        allocator.free(self.face_fragment);
        allocator.free(self.face_tag);
        allocator.free(self.pieces[0]);
        allocator.free(self.pieces[1]);
    }

    /// Operand `operand`'s tag `tag` in the body's table.
    fn tagIn(self: *const Made, operand: u1, tag: types.Tag) types.Tag {
        if (tag == .untagged or operand == 0) return tag;
        return types.Tag.of(@backingInt(tag) + self.tag_offset);
    }
};

/// The kept fragments as a body: see the file's comment, step 5. The body's tag table
/// holds both operands' rows (the second's after the first's), and each face the tag of
/// its operand's face, a `split` row of it when that face became several fragments.
fn assemble(allocator: std.mem.Allocator, paves: *const pave.Paves, fragments: *const imprint.Fragments, classes: []const classify.Classified, keeps: []const select.Keep, tol: Tolerance, tag_op: u32, diag: *Diagnostics) Error!Made {
    var b = try primitives.Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    var made: Made = .{ .body = undefined, .face_fragment = &.{}, .face_tag = &.{}, .operands = paves.operands, .pieces = .{ &.{}, &.{} }, .tag_offset = 0, .fragments = fragments, .classes = classes, .keeps = keeps };
    errdefer made.deinit(allocator);
    for (0..2) |k| {
        made.pieces[k] = try allocator.alloc(u32, paves.operands[k].faces.items.len);
        @memset(made.pieces[k], 0);
    }
    for (fragments.items.items) |f| made.pieces[f.operand][f.face] += 1;
    try adoptTags(allocator, &b.body, paves.operands, &made);
    var face_fragment: std.ArrayList(u32) = .empty;
    defer face_fragment.deinit(allocator);
    var face_tag: std.ArrayList(types.Tag) = .empty;
    defer face_tag.deinit(allocator);
    const vertex_of = try allocator.alloc(types.VertexIndex, paves.points.items.len);
    defer allocator.free(vertex_of);
    @memset(vertex_of, .none);

    var edge_specs: std.ArrayList(sew.EdgeSpec) = .empty;
    defer edge_specs.deinit(allocator);
    var uses: std.ArrayList(Use) = .empty;
    defer uses.deinit(allocator);
    // Per face: its loops as ranges of `edge_specs`, and per loop its range
    var loop_ranges: std.ArrayList([2]u32) = .empty;
    defer loop_ranges.deinit(allocator);
    var faces: std.ArrayList(sew.FaceSpec) = .empty;
    defer faces.deinit(allocator);
    var face_loops: std.ArrayList([2]u32) = .empty;
    defer face_loops.deinit(allocator);
    var normals: std.ArrayList(Vec3) = .empty;
    defer normals.deinit(allocator);
    // Every plane and line the result is given, by where it comes from (D28)
    var from = try Provenance.init(allocator, paves, fragments, classes, keeps, diag);
    defer from.deinit();

    for (fragments.items.items, keeps, 0..) |fragment, keep, i| {
        if (keep == .drop) continue;
        const flip = keep == .flip;
        const body = paves.operands[fragment.operand];
        const f = types.FaceIndex.of(fragment.face);
        var normal = in_face.outwardNormal(body, f, .{ 0, 0 });
        if (flip) normal = vec.neg(normal);
        const facing = try from.plane(&b, fragment.operand, fragment.face, normal);
        made.shift += fragmentArea(paves, fragments, i) * fragmentShift(paves, fragments, i, Provenance.planeOf(body, fragment.face), b.body.geometry.planes.items[facing.surface.index]);
        const face_index: u32 = @intCast(faces.items.len);
        const first_loop: u32 = @intCast(loop_ranges.items.len);
        for (fragments.loopsOf(i)) |loop| {
            const vertices = fragments.loopVertices(loop);
            const start: u32 = @intCast(edge_specs.items.len);
            for (0..vertices.len) |j| {
                // A flipped fragment's loops run the other way
                const from_vertex = if (flip) vertices[vertices.len - 1 - j] else vertices[j];
                const to_vertex = if (flip) vertices[(2 * vertices.len - 2 - j) % vertices.len] else vertices[(j + 1) % vertices.len];
                const u = try builderVertex(&b, paves, vertex_of, from_vertex);
                const w = try builderVertex(&b, paves, vertex_of, to_vertex);
                if (u == w) return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .entity = .of(.face, fragment.face), .label = "a piece of a face" });
                try edge_specs.append(allocator, try from.piece(&b, from_vertex, to_vertex, u, w));
                try uses.append(allocator, .{ .spec = @intCast(edge_specs.items.len - 1), .face = face_index });
            }
            try loop_ranges.append(allocator, .{ start, @intCast(edge_specs.items.len - start) });
        }
        try face_loops.append(allocator, .{ first_loop, @intCast(loop_ranges.items.len - first_loop) });
        try normals.append(allocator, normal);
        const own = made.tagIn(fragment.operand, body.face(f).tag);
        const tag = if (made.pieces[fragment.operand][fragment.face] > 1) b.body.tags.split(allocator, tag_op, own) catch |e| return diagnostics.tooMany(diag, e) else own;
        try faces.append(allocator, .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &.{}, .attribute = body.face(f).attribute, .tag = tag });
        try face_fragment.append(allocator, @intCast(i));
        try face_tag.append(allocator, tag);
    }
    for (vertex_of, paves.reach.items) |v, reach| {
        if (v != .none) made.reach = @max(made.reach, reach);
    }
    const merged_of = try allocator.alloc(u32, b.body.vertices.items.len);
    defer allocator.free(merged_of);
    for (vertex_of, 0..) |v, m| {
        if (v != .none) merged_of[@backingInt(v)] = @intCast(m);
    }
    try pairTouching(allocator, &b.body, edge_specs.items, uses.items, normals.items, .{ .paves = paves, .fragments = fragments, .classes = classes, .keeps = keeps, .face_fragment = face_fragment.items, .merged_of = merged_of }, diag);

    // The loops, now that the edges no longer move; each face's box in its plane record's frame
    const loop_specs = try allocator.alloc(sew.LoopSpec, loop_ranges.items.len);
    defer allocator.free(loop_specs);
    for (loop_ranges.items, loop_specs) |range, *spec| spec.* = .{ .edges = edge_specs.items[range[0]..][0..range[1]] };
    for (faces.items, face_loops.items) |*spec, range| {
        spec.loops = loop_specs[range[0]..][0..range[1]];
        const plane_frame = b.body.geometry.planes.items[spec.surface.index].frame;
        var uv = geometry.Box2.empty;
        for (spec.loops) |l| for (l.edges) |e| {
            const p = plane_frame.toLocal(b.body.point(e.start));
            uv.grow(.{ p[0], p[1] });
        };
        spec.uv_box = uv;
    }
    made.face_fragment = try face_fragment.toOwnedSlice(allocator);
    made.face_tag = try face_tag.toOwnedSlice(allocator);
    if (faces.items.len > 0) {
        _ = sew.sew(&b.body, faces.items, .outer) catch |e| return b.fail(e);
        try coverFaces(&b.body, diag);
        // A shell enclosing negative volume bounds a void
        try primitives.markVoids(&b.body, diag);
        // A pinch is refused before simplification, whose Euler operators take a valid
        // body (one rule for every pinch: shells of one solid touch nowhere, `overlap.Solids`)
        var solids = try overlap.Solids.init(allocator, &b.body, .{}, diag);
        defer solids.deinit(allocator);
        try pinchedAtPoint(allocator, paves, fragments, made.face_fragment, vertex_of, &b.body, &solids, diag);
        try overlap.refusePinched(allocator, &b.body, &solids, diag);
    }
    made.body = b.body;
    return made;
}

/// Each edge's gap grown to cover its line's distance from its faces' planes beyond the
/// intersection tolerance, and its ends' gaps to cover its own (OCCT's
/// `BOPTools_AlgoTools::CorrectCurveOnSurface`, then `UpdateVertex`; `simplify.coverEdge`,
/// the one rule for an edge's gap, which simplify applies again to every edge it edits). A
/// section's line runs through merged vertices the paves put on both faces within the
/// intersection tolerance and their gaps, and a face takes its own plane or its group's, so
/// the line leaves a plane by up to its ends' heights; its edge, made with no gap, did not
/// carry them. Past the zone, refused (`gap_too_large`), as `Provenance.piece` refuses a
/// vertex's.
fn coverFaces(body: *Body, diag: *Diagnostics) Error!void {
    for (body.edges.items, 0..) |edge, i| {
        if (edge.flags.tombstone) continue;
        try cover.coverEdge(body, types.EdgeIndex.of(i), .accepted, diag);
    }
}

/// How far fragment `i` moved, given plane `given` in place of its face's plane `own`
/// (`Report.shift`): the largest, over its corners, of a corner's distance from `given`
/// (where the result's boundary puts it) and of `given`'s distance from `own` under it
/// (where the operand's volume counted the face). A corner lies within its reach of its
/// own plane, not on it: a face given a plane tilted from its own, its corners within the
/// tolerance of both, moved its whole area by up to twice the tolerance, which its corners
/// alone did not show. A plate's top 200 wide, given a box's top tilted 1e-6 rad (both
/// planes holding the group, tied by what they move: D28), took that plane 1e-4 off its
/// corners at either end; the next union gave it back a flat plane 1e-7 from its corners,
/// and the face moved 0.04 in volume, reported 0.004 (find kq).
fn fragmentShift(paves: *const pave.Paves, fragments: *const imprint.Fragments, i: usize, own: surfaces.Plane, given: surfaces.Plane) f64 {
    var worst: f64 = 0;
    for (fragments.loopsOf(i)) |loop| for (fragments.loopVertices(loop)) |m| {
        const corner = paves.point(m);
        const foot = vec.sub(corner, vec.scale(own.frame.z, own.height(corner)));
        worst = @max(worst, @abs(given.height(corner)), @abs(given.height(foot)));
    };
    return worst;
}

/// Fragment `i`'s area: its loops' vector areas (a hole's runs the other way and takes its
/// share away), each from its first corner, so far from the origin it is the fragment's
/// size that rounds, not its distance.
fn fragmentArea(paves: *const pave.Paves, fragments: *const imprint.Fragments, i: usize) f64 {
    var twice = vec.ZERO3;
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        if (vertices.len < 3) continue;
        const from = paves.point(vertices[0]);
        for (vertices[1 .. vertices.len - 1], vertices[2..]) |p, q| twice = vec.add(twice, vec.cross(vec.sub(paves.point(p), from), vec.sub(paves.point(q), from)));
    }
    return vec.length(twice) / 2;
}

/// Fragment `i`'s area and its area centroid, both in `plane` (the fragment's face's): each
/// loop fanned from its first corner, a hole's triangles winding back and taking their
/// share away. Null for a fragment of no area.
fn areaCentroid(paves: *const pave.Paves, fragments: *const imprint.Fragments, i: usize, plane: surfaces.Plane) ?struct { area: f64, centroid: Vec3 } {
    const n = plane.frame.z;
    var area: f64 = 0;
    var weighted = vec.ZERO3;
    var origin: ?Vec3 = null;
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        if (vertices.len < 3) continue;
        const from = paves.point(vertices[0]);
        const o = origin orelse from;
        origin = o;
        for (vertices[1 .. vertices.len - 1], vertices[2..]) |x, y| {
            const p = paves.point(x);
            const q = paves.point(y);
            const signed = vec.dot(vec.cross(vec.sub(p, from), vec.sub(q, from)), n) / 2;
            const centre = vec.scale(vec.add(vec.add(vec.sub(from, o), vec.sub(p, o)), vec.sub(q, o)), 1.0 / 3.0);
            area += signed;
            weighted = vec.addScaled(weighted, centre, signed);
        }
    }
    if (area == 0) return null;
    const centroid = vec.add(origin.?, vec.scale(weighted, 1 / area));
    // On the face's plane: its corners lie off it by their gaps
    return .{ .area = @abs(area), .centroid = vec.addScaled(centroid, n, -plane.height(centroid)) };
}

/// Refuses (`pinched`) a result that keeps a point contact inside one solid: a vertex of
/// one operand, or crossings of its edges merged into one, strictly inside a face of the
/// other (`Paves.touches`), on no edge of the
/// face's pieces, whose face piece and whose faces about the vertex are in shells of one
/// solid (a pocket meeting the face it was cut from at a corner; a void's corner on its
/// outer shell, research/manifold-parity.md's octahedral void). Two solids touching so
/// pass.
///
/// The pieces of each touched face and the faces about each touching vertex are found once for all:
/// a bar across a comb touches at every tooth, and each read every piece and edge of the result
/// (find uy).
fn pinchedAtPoint(allocator: std.mem.Allocator, paves: *const pave.Paves, fragments: *const imprint.Fragments, face_fragment: []const u32, vertex_of: []const types.VertexIndex, body: *const Body, solids: *const overlap.Solids, diag: *Diagnostics) Error!void {
    if (paves.touches.items.len == 0) return;
    // The built faces by the operand's face each is a piece of, in their order
    const Built = struct {
        operand: u1,
        face: u32,
        built: u32,

        fn lessThan(_: void, x: @This(), y: @This()) bool {
            return order(x, y) == .lt;
        }

        fn order(x: @This(), y: @This()) std.math.Order {
            if (x.operand != y.operand) return std.math.order(x.operand, y.operand);
            return std.math.order(x.face, y.face);
        }
    };
    const built = try allocator.alloc(Built, face_fragment.len);
    defer allocator.free(built);
    for (built, face_fragment, 0..) |*b, i, j| {
        const fragment = fragments.items.items[i];
        b.* = .{ .operand = fragment.operand, .face = fragment.face, .built = @intCast(j) };
    }
    std.mem.sort(Built, built, {}, Built.lessThan);
    // The coedges leaving each vertex, each the next of the last
    const none = std.math.maxInt(u32);
    const first = try allocator.alloc(u32, body.vertices.items.len);
    defer allocator.free(first);
    @memset(first, none);
    const following = try allocator.alloc(u32, body.coedges.items.len);
    defer allocator.free(following);
    for (body.coedges.items, following, 0..) |c, *next, ci| {
        if (c.tombstone) continue;
        const at = &first[@backingInt(body.coedgeStart(.of(ci)))];
        next.* = at.*;
        at.* = @intCast(ci);
    }
    for (paves.touches.items) |touch| {
        const v = vertex_of[touch.vertex];
        if (v == .none) continue;
        const frame = planar_faces.frameOf(paves.operands[touch.operand], types.FaceIndex.of(touch.face)).?;
        const at = planar_faces.flat(frame, paves.point(touch.vertex));
        // The built face of the touched face's piece around the point
        const pieces = std.sort.equalRange(Built, built, Built{ .operand = touch.operand, .face = touch.face, .built = 0 }, Built.order);
        const holder: ?u32 = for (built[pieces[0]..pieces[1]]) |b| {
            work.add(.touch_steps, 1);
            if (aroundPoint(paves, fragments, face_fragment[b.built], frame, at, touch.vertex)) break b.built;
        } else null;
        const j = holder orelse continue;
        const shell = body.faces.items[j].shell;
        var ci = first[@backingInt(v)];
        while (ci != none) : (ci = following[ci]) {
            work.add(.touch_steps, 1);
            if (solids.same(body.face(body.loop(body.coedges.items[ci].loop).face).shell, shell)) return diag.fail(error.Degenerate, .{ .code = .pinched, .entity = .of(.shell, @backingInt(shell)), .label = "the result (a corner of one operand, or its edges' crossings merged into one, on a face of the other, inside one solid)" });
        }
    }
}

/// Refuses (`below_feature_size`) a result that would keep a needle of an operand the paves
/// closed onto a line (`imprint.Collapsed`): the fragment rule (`refuseLyingOnOwn`) where a
/// feature's faces close not onto each other but onto one line, and no fragment is left of it to
/// keep. The needle's edges cross the other operand's boundary within the intersection tolerance
/// of one another, so they are one merged vertex there and one piece from it to the needle's tip.
/// An operation that drops the needle's side is made without it, exactly; one that keeps it would
/// lose it, however long. A hull's tip 0.0166 long and 6e-5 thick through a plate's side (a zone
/// of 1e-4), its three edges one there: their intersection was empty (find po, 2026-12-29).
///
/// A piece no longer than the minimum feature size, twice the intersection tolerance and its
/// ends' gaps (`overlap.nearest`'s limit for two vertices), is no needle: its tip is not told
/// from the merged vertex, a feature under the minimum every way, and the result is made with
/// that vertex for it (a tetrahedron's tip 2.1e-4 over a box's top at a zone of 1e-4). At that
/// length to rounding it is refused `at_tolerance` (D27), once no other is clearly a needle.
fn refuseCollapsed(allocator: std.mem.Allocator, paves: *const pave.Paves, fragments: *const imprint.Fragments, op: Op, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    const sides = try classify.collapsedSides(allocator, paves, fragments.collapsed.items, options, diag);
    defer allocator.free(sides);
    var refusals: diagnostics.Refusals = .{};
    for (fragments.collapsed.items, sides) |c, side| {
        const class = side orelse continue;
        if (select.keep(op, c.operand, class) == .drop) continue;
        const limit = paves.tol.xsect + incidence.jointReach(paves.tol, paves.gaps.items[c.vertices[0]], paves.gaps.items[c.vertices[1]]);
        const long = vec.distance(paves.point(c.vertices[0]), paves.point(c.vertices[1]));
        switch (paves.decide.within(long, limit)) {
            .same => {},
            .at_tolerance => |r| {
                refusals.add(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, c.edge), .label = if (c.operand == 0) "the tip of a needle of the first operand, past the one vertex the second operand crosses its edges at," else "the tip of a needle of the second operand, past the one vertex the first operand crosses its edges at,", .measured = r.measured, .threshold = r.limit });
            },
            .apart => refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.edge, c.edge), .label = if (c.operand == 0) "the edges of a needle of the first operand that the result keeps, one line past where the second operand crosses them," else "the edges of a needle of the second operand that the result keeps, one line past where the first operand crosses them,", .measured = widthAt(paves, c), .threshold = limit }),
        }
    }
    return refusals.settle(diag);
}

/// How far apart the edges of `c`'s operand that closed onto it stand at its ends, at most: their
/// lines' feet from the merged vertex there.
fn widthAt(paves: *const pave.Paves, c: imprint.Collapsed) f64 {
    var measured: f64 = 0;
    const body = paves.operands[c.operand];
    for (c.vertices) |v| {
        const p = paves.point(v);
        for (paves.edge_paves[c.operand], 0..) |x, i| {
            if (!runsAlong(x.items, c.vertices)) continue;
            const at = footOn(body, i, p);
            for (paves.edge_paves[c.operand][0..i], 0..) |y, j| {
                if (runsAlong(y.items, c.vertices)) measured = @max(measured, vec.distance(at, footOn(body, j, p)));
            }
        }
    }
    return measured;
}

/// Whether two of `paves` next to each other are the ends of `piece`.
fn runsAlong(paves: []const pave.Pave, piece: [2]u32) bool {
    if (paves.len < 2) return false;
    return for (paves[0 .. paves.len - 1], paves[1..]) |u, w| {
        if (@min(u.vertex, w.vertex) == piece[0] and @max(u.vertex, w.vertex) == piece[1]) break true;
    } else false;
}

/// The foot of `p` on the line of edge `e` of `body`, a planar solid.
fn footOn(body: *const Body, e: usize, p: Vec3) Vec3 {
    const line = body.geometry.curve(body.edges.items[e].curve).line;
    return line.eval(line.project(p));
}

/// Refuses two kept fragments of one operand, of faces facing apart, one lying in the
/// other's plane (every corner within its reach of it: the coplanar decision the paves and
/// the overlap rules share) over a point inside the other: the cut left a piece of a band
/// of the operand thinner than the tolerance, and the result's shell would lie on itself
/// there (`below_feature_size`; Leo, 2026-11-16, the fragment rule). A hull's ridge 1.3e-5
/// under a flat tetrahedron's front corner, where its top and bottom are within the
/// tolerance of each other, cut off the corner's triangle of the bottom, 0.3 across,
/// wholly within reach of the top over it; the union kept both and the overlap rules
/// found its faces on each other (the 10K session on b1053969). A thin band left whole
/// lies in no other face's plane, its faces reaching past it (an operand's own edge). Two
/// kept fragments of one operand over the same pieces between merged vertices are one
/// region of it, as a fragment and its twin of the other operand are (`classify.twins`):
/// the paves closed a feature of the operand there below the tolerance, refused alike,
/// with no point of either needed beyond the reach of the other's boundary. A hull's fin
/// standing 8.2e-5 over a box's top, its two faces meeting the top along one section
/// within the tolerance, left two fragments of one triangle facing apart, wholly within
/// reach of their faces' boundaries; the union kept both, a fin of no volume, and its
/// edges did not pair (`edge_coedge_count`; the ReleaseSafe fuzz on 25411cf5, cl,
/// 2026-11-22).
fn refuseLyingOnOwn(allocator: std.mem.Allocator, paves: *const pave.Paves, fragments: *const imprint.Fragments, keeps: []const select.Keep, diag: *Diagnostics) Error!void {
    var kept: std.ArrayList(u32) = .empty;
    defer kept.deinit(allocator);
    var boxes: std.ArrayList(Box3) = .empty;
    defer boxes.deinit(allocator);
    // Each kept fragment's pieces, sorted, once (`ranges[k]` into `pieces` for `kept[k]`)
    var pieces: std.ArrayList([2]u32) = .empty;
    defer pieces.deinit(allocator);
    var ranges: std.ArrayList([2]u32) = .empty;
    defer ranges.deinit(allocator);
    for (fragments.items.items, keeps, 0..) |_, keep, i| {
        if (keep == .drop) continue;
        const start: u32 = @intCast(pieces.items.len);
        try classify.piecesOf(allocator, fragments, i, &pieces);
        try ranges.append(allocator, .{ start, @intCast(pieces.items.len) });
        var box = Box3.empty;
        var gap: f64 = 0;
        for (fragments.loopsOf(i)) |loop| for (fragments.loopVertices(loop)) |m| {
            box.grow(paves.point(m));
            gap = @max(gap, paves.gaps.items[m]);
        };
        try kept.append(allocator, @intCast(i));
        try boxes.append(allocator, box.inflated(incidence.reach(paves.tol, gap) + paves.rounding));
    }
    var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
    defer tree.deinit(allocator);
    // Each kept fragment's outward normal, its face's plane and one of its corners
    const Side = struct { normal: Vec3, plane: curve_surface.Plane, corner: u32 };
    const sides = try allocator.alloc(Side, kept.items.len);
    defer allocator.free(sides);
    for (sides, kept.items) |*side, i| {
        const f = fragments.items.items[i];
        const body = paves.operands[f.operand];
        side.* = .{
            .normal = in_face.outwardNormal(body, types.FaceIndex.of(f.face), .{ 0, 0 }),
            .plane = planar_faces.planeOf(planar_faces.frameOf(body, types.FaceIndex.of(f.face)).?),
            .corner = fragments.loopVertices(fragments.loopsOf(i)[0])[0],
        };
    }
    const Pairs = struct {
        allocator: std.mem.Allocator,
        paves: *const pave.Paves,
        fragments: *const imprint.Fragments,
        kept: []const u32,
        sides: []const Side,
        pieces: []const [2]u32,
        ranges: []const [2]u32,
        out: std.ArrayList([2]u32) = .empty,
        failed: bool = false,

        fn same(self: *const @This(), x: u32, y: u32) bool {
            const a = self.ranges[x];
            const b = self.ranges[y];
            return classify.comparePieces(self.pieces[a[0]..a[1]], self.pieces[b[0]..b[1]]) == .eq;
        }

        /// Whether fragment `x`'s first corner is not clearly off `y`'s plane, which `lyingOn` asks
        /// of them all.
        fn mayLieOn(self: *const @This(), x: u32, y: u32) bool {
            return self.paves.onPlane(self.sides[y].plane, self.sides[x].corner) != .apart;
        }

        /// Of the pairs whose boxes meet, those that may be refused: a star's slanted sides lie in
        /// the boxes of hundreds of the other teeth's, and each pair was kept, sorted and measured
        fn visit(self: *@This(), x: u32, y: u32) bool {
            const fi = self.fragments.items.items[self.kept[x]];
            const fj = self.fragments.items.items[self.kept[y]];
            if (fi.operand != fj.operand or fi.face == fj.face) return true;
            const apart = vec.dot(self.sides[x].normal, self.sides[y].normal) < 0;
            if (!(apart and (self.mayLieOn(x, y) or self.mayLieOn(y, x))) and !self.same(x, y)) return true;
            work.add(.lying_pairs, 1);
            self.out.append(self.allocator, .{ x, y }) catch {
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    var pairs: Pairs = .{ .allocator = allocator, .paves = paves, .fragments = fragments, .kept = kept.items, .sides = sides, .pieces = pieces.items, .ranges = ranges.items };
    defer pairs.out.deinit(allocator);
    tree.selfPairs(&pairs, Pairs.visit);
    if (pairs.failed) return error.OutOfMemory;
    // Each pair once, so an unstable sort gives the index order too
    std.sort.pdq([2]u32, pairs.out.items, {}, vec.pairBefore);
    var samples: std.ArrayList(Vec3) = .empty;
    defer samples.deinit(allocator);
    var refusals: diagnostics.Refusals = .{};
    for (pairs.out.items) |pair| {
        const i = kept.items[pair[0]];
        const j = kept.items[pair[1]];
        const fi = fragments.items.items[i];
        if (pairs.same(pair[0], pair[1])) {
            refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, fi.face), .label = if (fi.operand == 0) "two pieces of faces of the first operand over the same edges, a feature of it the cut closed below the tolerance," else "two pieces of faces of the second operand over the same edges, a feature of it the cut closed below the tolerance,", .threshold = paves.tol.xsect });
            continue;
        }
        // Facing apart, the only others `visit` keeps: either lying on the other decides it,
        // whichever is asked first (`canonical.either`)
        const orders = [2][2]u32{ .{ i, j }, .{ j, i } };
        var lies: [2]canonical.Verdict = undefined;
        const mark = diagnostics.Refusals.mark(diag);
        for (orders, &lies) |order, *v| v.* = lyingOn(allocator, paves, fragments, order[0], order[1], &samples, diag) catch |err| refused: {
            try refusals.caught(diag, mark, err);
            break :refused .apart;
        };
        for (orders, lies) |order, v| {
            if (v != .same) continue;
            const fragment = fragments.items.items[order[0]];
            refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, fragment.face), .label = if (fragment.operand == 0) "a piece of a face of the first operand lying on another face of it facing apart, a band of it thinner than the tolerance which the cut left on its own," else "a piece of a face of the second operand lying on another face of it facing apart, a band of it thinner than the tolerance which the cut left on its own,", .threshold = paves.tol.xsect });
        }
        for (orders, lies) |order, v| switch (v) {
            .at_tolerance => |c| {
                refusals.add(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, fragments.items.items[order[1]].face), .label = "a piece of a face lying on another face of its operand or not, a corner at the reach of its plane to rounding", .measured = c.measured, .threshold = c.limit });
            },
            else => {},
        };
    }
    return refusals.settle(diag);
}

/// Whether fragment `i` lies in the plane of fragment `j`'s face (a verdict, at the
/// tolerance for the caller to refuse), every corner within its reach of it, over a point
/// strictly inside `j` and beyond the reach of its face's boundary: `i`'s sample farthest
/// from its edges. The corners are one decision, as a face's are in the paves
/// (`Filler.liesIn`): a corner clearly off the plane decides it, whatever the others, and
/// only with none off is a corner at its reach to rounding refused (D27), and only where
/// the sample is over `j`: the corners and the sample are one conjunction, either clearly
/// false deciding it whatever the other (as `planar_faces.onPlaneOf` refuses a height at
/// its band only where the point is not outside the face). Refused on the corners first, a
/// strip of a box's side along its edge with the box's bottom, the tolerance to rounding
/// tall, was refused against the bottom, though its sample lay on the bottom's boundary: in
/// the intersection taking the side's copy of a coplanar region, not in the one taking the
/// other operand's copy, whose faces were square to the strip's to the last bit, not facing
/// apart to rounding (fy, the locus_solids session on 42ba0dd6). Refusing at the first such
/// corner hung on which corner a loop starts at, which the operands' order changes: a
/// hull's side piece, one corner the tolerance to rounding over the hull's bottom and
/// another eight tolerances over it, was refused in a hull's intersection with a plate and
/// made in the plate's with the hull (the sessions on ab354a0a, bh). The sample is a probe,
/// no feature of the solids: one at `j`'s boundary to rounding says nothing and the next
/// decides (`planar_faces.placed`, as `classify.sameDomain`'s samples, ec). The samples are
/// the centroids of `i`'s triangulation, which a mirror changes: a strip's two samples
/// farthest from its edges tied, and mirrored the first was the one the tolerance from
/// `j`'s boundary to rounding, refusing the difference made in place, where the first lay
/// clearly outside (eo). `j`'s boundary is read through its edges' merged ends, as the
/// paves read it (`Paves.boundaryOf`, as `sameDomain`'s; the review of the audit of
/// 2026-12-18, A2).
fn lyingOn(allocator: std.mem.Allocator, paves: *const pave.Paves, fragments: *const imprint.Fragments, i: u32, j: u32, samples: *std.ArrayList(Vec3), diag: *Diagnostics) Error!canonical.Verdict {
    const fj = fragments.items.items[j];
    const body = paves.operands[fj.operand];
    const g = types.FaceIndex.of(fj.face);
    const frame = planar_faces.frameOf(body, g).?;
    const plane = planar_faces.planeOf(frame);
    var corners: canonical.Verdict = .same;
    for (fragments.loopsOf(i)) |loop| for (fragments.loopVertices(loop)) |m| {
        corners = canonical.both(corners, paves.onPlane(plane, m));
        if (corners == .apart) return .apart;
    };
    samples.clearRetainingCapacity();
    try classify.sample(allocator, paves, fragments, i, samples);
    const over = for (samples.items) |p| switch (try planar_faces.placed(body, paves.boundaryOf(fj.operand), g, p, 0, paves.tol, diag)) {
        .inside => break aroundPoint(paves, fragments, j, frame, planar_faces.flat(frame, p), std.math.maxInt(u32)),
        .outside, .boundary => break false,
        .at_tolerance => continue,
    } else false;
    if (!over) return .apart;
    return corners;
}

/// Whether fragment `i` holds the point `at` (merged vertex `m`) strictly inside, by the
/// exact crossing count of its loops in its face's plane; a fragment with `m` on a loop
/// holds it on its boundary, an edge's end, which no pinch is.
fn aroundPoint(paves: *const pave.Paves, fragments: *const imprint.Fragments, i: usize, frame: Frame, at: [2]f64, m: u32) bool {
    var inside = false;
    for (fragments.loopsOf(i)) |loop| {
        const ring = fragments.loopVertices(loop);
        for (ring, 0..) |u, k| {
            if (u == m) return false;
            const a = planar_faces.flat(frame, paves.point(u));
            const b = planar_faces.flat(frame, paves.point(ring[(k + 1) % ring.len]));
            if ((a[1] > at[1]) == (b[1] > at[1])) continue;
            if ((predicates.orient2d(a, b, at) > 0) == (b[1] > a[1])) inside = !inside;
        }
    }
    return inside;
}

/// Both operands' tag rows into `body`'s table, the second's parents moved past the
/// first's rows.
fn adoptTags(allocator: std.mem.Allocator, body: *Body, operands: [2]*const Body, made: *Made) Error!void {
    const table = &body.tags;
    table.rows.appendSlice(allocator, operands[0].tags.rows.items) catch return error.OutOfMemory;
    made.tag_offset = @intCast(operands[0].tags.rows.items.len);
    for (operands[1].tags.rows.items) |row| {
        var moved = row;
        switch (moved.source) {
            .named => {},
            .split => |*parent| parent.* = made.tagIn(1, parent.*),
            .merged, .pair => |*parents| for (parents) |*t| {
                t.* = made.tagIn(1, t.*);
            },
        }
        // Moved by the same offset as its own tag, a parent still comes before it
        std.debug.assert(moved.parentsBefore(types.Tag.of(table.rows.items.len + 1)));
        table.rows.append(allocator, moved) catch return error.OutOfMemory;
    }
}

/// The report's face map, and each result face's tag the union of its sources': each face
/// as built followed through the merges of simplification to its face in the result; its
/// sources its fragment's face and, for a fragment kept for two coincident faces (`on_same`),
/// the other operand's face it lies on.
fn faceMap(allocator: std.mem.Allocator, result: *Body, made: *const Made, log: *const simplify.Log, tag_op: u32, r: *Report, diag: *Diagnostics) Error!void {
    const n = made.face_fragment.len;
    if (n == 0) return;
    // Each built face's survivor: the face it was merged into, followed
    const into = try allocator.alloc(u32, n);
    defer allocator.free(into);
    for (into, 0..) |*t, i| t.* = @intCast(i);
    for (log.merged.items) |m| into[m[0]] = m[1];
    const survivor = struct {
        fn of(merged_into: []const u32, i: u32) u32 {
            var at = i;
            var steps: usize = 0;
            while (merged_into[at] != at and steps < merged_into.len) : (steps += 1) at = merged_into[at];
            return at;
        }
    }.of;
    // The sources of every result face, and its tag
    const Source = struct { operand: u1, input: u32, reversed: bool, result: u32 };
    var sources: std.ArrayList(Source) = .empty;
    defer sources.deinit(allocator);
    // Each result face's tag, folded over its sources' by `merged` (an untagged one adds
    // nothing, one tag alone stays itself)
    const tags = try allocator.alloc(types.Tag, result.faces.items.len);
    defer allocator.free(tags);
    @memset(tags, .untagged);
    for (0..n) |j| {
        const res = log.faces[survivor(into, @intCast(j))];
        if (res == body_mod.Body.Remap.NONE) continue;
        const i = made.face_fragment[j];
        const fragment = made.fragments.items.items[i];
        try sources.append(allocator, .{ .operand = fragment.operand, .input = fragment.face, .reversed = made.keeps[i] == .flip, .result = res });
        tags[res] = result.tags.merged(result.allocator, tag_op, tags[res], made.face_tag[j]) catch |e| return diagnostics.tooMany(diag, e);
        const c = made.classes[i];
        if (c.class == .on_same and c.partner != classify.NONE) {
            const other: u1 = 1 - fragment.operand;
            try sources.append(allocator, .{ .operand = other, .input = c.partner, .reversed = false, .result = res });
            const partner_tag = made.tagIn(other, made.operands[other].face(types.FaceIndex.of(c.partner)).tag);
            tags[res] = result.tags.merged(result.allocator, tag_op, tags[res], partner_tag) catch |e| return diagnostics.tooMany(diag, e);
        }
    }
    for (tags, 0..) |tag, f| {
        if (!result.faces.items[f].flags.tombstone) result.faces.items[f].tag = tag;
    }
    // Each source once per result face, in order
    const Order = struct {
        fn lessThan(_: void, x: Source, y: Source) bool {
            if (x.operand != y.operand) return x.operand < y.operand;
            if (x.input != y.input) return x.input < y.input;
            return x.result < y.result;
        }
    };
    std.mem.sort(Source, sources.items, {}, Order.lessThan);
    // Each result face's first and last source in that order: one operand's both, every source is
    // that operand's; one face, the only one
    const Of = struct { first: ?Source = null, last: Source = undefined };
    const all = try allocator.alloc(Of, result.faces.items.len);
    defer allocator.free(all);
    @memset(all, .{});
    for (sources.items) |src| {
        const of = &all[src.result];
        if (of.first == null) of.first = src;
        of.last = src;
    }
    for (sources.items, 0..) |src, k| {
        if (k > 0) {
            const prev = sources.items[k - 1];
            if (prev.operand == src.operand and prev.input == src.input and prev.result == src.result) continue;
        }
        // Merged when the result face has a source of each operand; preserved when its
        // only source is this face, whole
        const first = all[src.result].first.?;
        const last = all[src.result].last;
        const whole = made.pieces[src.operand][src.input] == 1;
        const role: Role = if (first.operand != last.operand) .merged else if (first.input == last.input and whole) .preserved else .split;
        try r.faces.append(r.allocator, .{ .operand = src.operand, .input = src.input, .result = src.result, .role = role, .reversed = src.reversed });
    }
}

/// Merged vertex `m` as a vertex of the result, made on its first use with the merged vertex's
/// gap and what it was computed at, its point its own record (the paves keep
/// merged vertices further apart than the intersection tolerance: none is welded again).
fn builderVertex(b: *primitives.Builder, paves: *const pave.Paves, vertex_of: []types.VertexIndex, m: u32) Error!types.VertexIndex {
    if (vertex_of[m] == .none) {
        const at = b.body.geometry.addPoint(b.allocator, paves.point(m)) catch |e| return b.fail(e);
        vertex_of[m] = try b.vertexAt(at);
        b.body.vertex(vertex_of[m]).gap = paves.gaps.items[m];
        b.body.vertex(vertex_of[m]).computed_at = paves.computed.items[m];
    }
    return vertex_of[m];
}

/// Where the result's geometry comes from (D28; OCCT's images and same-domain faces): a
/// fragment's plane is its face's own record, copied, unless the paves found the face in
/// one plane with faces of the other operand, when the whole group, every face on a record
/// of it, takes one face's plane (`samePlanes`); an edge's line is the operand edge it is
/// a piece of (one of the two for a common block, `blockLines`), else its section's line
/// (`Paves.section_lines`). Nothing
/// is decided again by geometry: what the paves found coincident shares a record, and
/// nothing else does.
const Provenance = struct {
    allocator: std.mem.Allocator,
    paves: *const pave.Paves,
    /// The fragments and which are kept: the pieces a group's plane must hold.
    fragments: *const imprint.Fragments,
    /// Each fragment's class: a coincident one's twin, the region's other copy.
    classes: []const classify.Classified,
    keeps: []const select.Keep,
    /// Each operand's face's plane: the face whose record it takes.
    plane_of: [2][]Face = .{ &.{}, &.{} },
    /// Each operand's face's planes alike (`representative`): the faces of its group whose
    /// planes the tie rule tells apart from the one taken only by the operands' order, the
    /// taken one first, a run of `alike_faces`; empty for a face in no group, whose own
    /// plane is its only one.
    alike_of: [2][]Run = .{ &.{}, &.{} },
    alike_faces: std.ArrayList(Face) = .empty,
    /// Each operand's face's middle plane (`representative`), an index into `middles`:
    /// where its group's planes alike are not one plane, the plane between them it takes
    /// in place of the first; null for every other face.
    middle_of: [2][]?u32 = .{ &.{}, &.{} },
    middles: std.ArrayList(surfaces.Plane) = .empty,
    /// Each piece between two merged vertices (the smaller first): its source.
    line_of: std.AutoHashMapUnmanaged([2]u32, Source) = .empty,
    /// The common blocks whose faces along them were as many of each operand's
    /// (`blockLines`), each by its index in the paves' list: their lines follow the planes
    /// their faces take (`tiedLines`).
    tied: std.ArrayList(u32) = .empty,
    /// The lines made at a tie: between a tied block's two edges' lines (`betweenLine`), or
    /// through the ends of a piece several edges of one operand hold as near (`sharedLines`).
    made_lines: std.ArrayList(curves.Line) = .empty,
    /// The records copied into the result, by source.
    planes: std.AutoHashMapUnmanaged(Copy, geometry.SurfaceRef) = .empty,
    lines: std.AutoHashMapUnmanaged(Copy, geometry.CurveRef) = .empty,
    /// Scratch: a face's points, each with how far it reaches (`Reaching`).
    points: std.ArrayList(Reaching) = .empty,
    merged: std.ArrayList(u32) = .empty,
    /// Each operand face's fragments (`fragmentsOf`): face `f` of operand `k` holds
    /// `fragment_order[fragment_start[k][f]..fragment_start[k][f + 1]]`.
    fragment_start: [2][]u32 = .{ &.{}, &.{} },
    fragment_order: []u32 = &.{},
    /// Every piece of the kept fragments' loops, by piece, then by fragment (`alongPiece`).
    pieces: std.ArrayList(Beside) = .empty,
    pieces_known: bool = false,
    /// Of the group `samePlanes` is deciding: its fragments that count (`counted`), in index
    /// order; the merged vertices on its faces, as a set and listed; and the box its faces fill,
    /// where a feature may come near one.
    group_fragments: std.ArrayList(u32) = .empty,
    on_group: std.DynamicBitSetUnmanaged = .{},
    on_group_list: std.ArrayList(u32) = .empty,
    group_box: Box3 = .empty,
    /// The merged vertices and the operands' vertices and straight edges in a tree (`Features`).
    features: ?Features = null,
    /// Scratch: the features near a group (`Features.near`).
    near: std.ArrayList(u32) = .empty,

    /// A piece between two merged vertices (the smaller first) and a kept fragment along it.
    const Beside = struct {
        piece: [2]u32,
        fragment: u32,

        fn less(_: void, x: Beside, y: Beside) bool {
            if (x.piece[0] != y.piece[0]) return x.piece[0] < y.piece[0];
            if (x.piece[1] != y.piece[1]) return x.piece[1] < y.piece[1];
            return x.fragment < y.fragment;
        }
    };

    /// What may come near a face: the merged vertices, then each operand's vertices and edges,
    /// numbered in that order.
    const Features = struct {
        tree: bvh_mod.Bvh,
        boxes: []Box3,
        /// Where the operands' vertices and edges start in the numbering.
        starts: [2][2]u32,
        /// Farther from a group's faces than this no feature can be near one: a few times the
        /// farthest any vertex or edge reaches, for a foot off the face and a plane off its own.
        reach: f64,

        const REACHES: f64 = 8;

        fn init(allocator: std.mem.Allocator, p: *const pave.Paves) Error!Features {
            var boxes: std.ArrayList(Box3) = .empty;
            errdefer boxes.deinit(allocator);
            var gap: f64 = 0;
            for (p.points.items, p.gaps.items) |q, g| {
                try boxes.append(allocator, .ofPoint(q));
                gap = @max(gap, g);
            }
            var starts: [2][2]u32 = undefined;
            for (p.operands, 0..) |body, k| {
                starts[k][0] = @intCast(boxes.items.len);
                for (body.vertices.items, p.vertex_of[k]) |v, m| {
                    // One that is none is passed over by whoever asks
                    try boxes.append(allocator, .ofPoint(if (v.tombstone or m == pave.NONE) vec.ZERO3 else p.point(m)));
                    if (!v.tombstone) gap = @max(gap, v.gap);
                }
            }
            for (p.operands, 0..) |body, k| {
                starts[k][1] = @intCast(boxes.items.len);
                for (body.edges.items) |e| {
                    if (e.flags.tombstone or e.flags.degenerate) {
                        try boxes.append(allocator, .ofPoint(vec.ZERO3));
                        continue;
                    }
                    try boxes.append(allocator, .merge(.ofPoint(body.point(e.start)), .ofPoint(body.point(e.end))));
                    gap = @max(gap, e.gap);
                }
            }
            const owned = try boxes.toOwnedSlice(allocator);
            errdefer allocator.free(owned);
            return .{ .tree = try .build(allocator, owned), .boxes = owned, .starts = starts, .reach = REACHES * (p.tol.xsect + gap) };
        }

        fn deinit(self: *Features, allocator: std.mem.Allocator) void {
            self.tree.deinit(allocator);
            allocator.free(self.boxes);
        }

        /// The features near `box`, in the order of their numbers.
        fn near(self: *const Features, allocator: std.mem.Allocator, box: Box3, out: *std.ArrayList(u32)) Error!void {
            var found: collect.Items = .{ .allocator = allocator, .out = out };
            self.tree.query(box.inflated(self.reach), &found, collect.Items.visit);
            try found.done();
            std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
            work.add(.result_sources, out.items.len);
        }
    };

    const Face = struct { operand: u1, face: u32 };
    const Run = struct { start: u32 = 0, len: u32 = 0 };
    /// A point of a face and its gap: a plane holds it within the tolerance and that gap,
    /// as the paves found it in the plane (`incidence.reach`).
    const Reaching = struct { at: Vec3, gap: f64 };
    /// A piece's line: an operand edge's, a section segment's, or one made at a tie (between
    /// a tied common block's two edges' lines, `tiedLines`, or through a tied shared piece's
    /// ends, `sharedLines`), by its index in `made_lines`.
    const Source = union(enum) { edge: EdgeSource, section: u32, made: u32 };
    const EdgeSource = struct { operand: u1, edge: u32 };
    /// A record by where it comes from: an operand's (0, 1), a section line (2) or one made
    /// at a tie (`MADE_AT_TIE`), and its index there.
    const Copy = struct { from: u2, index: u32 };
    /// The group's planes `representative` gives it: its planes alike, and the middle
    /// plane it takes where they are not one plane (an index into `middles`).
    const Taken = struct { alike: Run, middle: ?u32 = null };

    fn init(allocator: std.mem.Allocator, paves: *const pave.Paves, fragments: *const imprint.Fragments, classes: []const classify.Classified, keeps: []const select.Keep, diag: *Diagnostics) Error!Provenance {
        var self: Provenance = .{ .allocator = allocator, .paves = paves, .fragments = fragments, .classes = classes, .keeps = keeps };
        errdefer self.deinit();
        for (0..2) |k| {
            self.plane_of[k] = try allocator.alloc(Face, paves.operands[k].faces.items.len);
            for (self.plane_of[k], 0..) |*face, i| face.* = .{ .operand = @intCast(k), .face = @intCast(i) };
            self.alike_of[k] = try allocator.alloc(Run, paves.operands[k].faces.items.len);
            @memset(self.alike_of[k], .{});
            self.middle_of[k] = try allocator.alloc(?u32, paves.operands[k].faces.items.len);
            @memset(self.middle_of[k], null);
        }
        // Pieces of operand edges (a common block one edge of one of the two, `blockLines`;
        // a piece several edges of one operand hold, the one its faces along it tell,
        // `sharedLines`), then the section segments
        var shared: std.ArrayList(Shared) = .empty;
        defer shared.deinit(allocator);
        for (0..2) |k| for (paves.edge_paves[k], 0..) |list, e| {
            if (list.items.len < 2) continue;
            for (list.items[0 .. list.items.len - 1], list.items[1..]) |x, y| {
                const key: [2]u32 = .{ @min(x.vertex, y.vertex), @max(x.vertex, y.vertex) };
                const entry = try self.line_of.getOrPut(allocator, key);
                const source: Source = .{ .edge = .{ .operand = @intCast(k), .edge = @intCast(e) } };
                if (!entry.found_existing) {
                    entry.value_ptr.* = source;
                } else if (entry.value_ptr.* == .edge and entry.value_ptr.edge.operand == k) try shared.append(allocator, .{ .piece = key, .source = source.edge });
            }
        };
        try self.sharedLines(shared.items, diag);
        var sections = paves.section_line_of.iterator();
        while (sections.next()) |section| {
            const entry = try self.line_of.getOrPut(allocator, section.key_ptr.*);
            if (!entry.found_existing) entry.value_ptr.* = .{ .section = section.value_ptr.* };
        }
        try self.blockLines(classes);
        // Then the planes, which must hold the pieces on their lines, and the tied blocks'
        // lines by the planes their faces took
        try self.samePlanes(diag);
        try self.tiedLines(diag);
        return self;
    }

    /// Another edge of one operand over a piece an edge of it holds already (`line_of`).
    const Shared = struct {
        piece: [2]u32,
        source: EdgeSource,

        /// By piece, then by edge: each piece's further edges together.
        fn less(_: void, x: Shared, y: Shared) bool {
            if (x.piece[0] != y.piece[0]) return x.piece[0] < y.piece[0];
            if (x.piece[1] != y.piece[1]) return x.piece[1] < y.piece[1];
            return x.source.edge < y.source.edge;
        }
    };

    /// The line of each piece several edges of one operand hold (`shared`, each further
    /// edge's; `sharedLine`), all of a piece's edges decided at once.
    fn sharedLines(self: *Provenance, shared: []Shared, diag: *Diagnostics) Error!void {
        std.mem.sort(Shared, shared, {}, Shared.less);
        // Each piece decided on its own, in the merged vertices' order: a set no measure
        // orders, its refusals gathered and the first by `Code.outranks` reported
        // (`diagnostics.Refusals`, architecture §4.1)
        var refusals: diagnostics.Refusals = .{};
        var start: usize = 0;
        while (start < shared.len) {
            const vertices = shared[start].piece;
            var end = start + 1;
            while (end < shared.len and std.mem.eql(u32, &shared[end].piece, &vertices)) end += 1;
            const mark = diagnostics.Refusals.mark(diag);
            self.sharedLine(vertices, shared[start..end], diag) catch |err| try refusals.caught(diag, mark, err);
            start = end;
        }
        return refusals.settle(diag);
    }

    /// The line of the piece between merged vertices `vertices`, held by the edge `line_of`
    /// has for it and the `further` edges of its operand: of their lines, the one lying
    /// nearest the planes of the result's faces along the piece (`offFaces`: the least gap
    /// the edge then needs, as `simplify.hold` chooses a joined edge's line and OCCT keeps a
    /// merged edge's tolerance least). A vertex the paves put on two edges of a solid 20° apart, where
    /// they were the tolerance apart, made the piece from their shared corner to it a block
    /// of both, and the result's edge there lay between a face of each edge, the face
    /// between the two gone: by the edges' order alone it took the line 3e-4 off the
    /// other's face, refused `gap_too_large`, where mirrored, the edges numbered the other
    /// way, it took the line within the tolerance of both faces and was made (find fc, the
    /// locus session on 419c261b).
    ///
    /// Two records as near those planes to rounding (`canonical.tieToRounding`, alike
    /// wherever the model lies, as `tiedLines`) are a tie no measure of theirs breaks, and
    /// the first edge's, which kept it, is the operand's numbering, which a mirror changes:
    /// three edges of a union from one corner, 0.014 rad apart, a cutter's corner 7e-5 out
    /// put on all three, their heights over the faces along the piece greatest at that
    /// corner and so alike, the piece took the line rising out of the cutter's bottom in
    /// place and one lying in it mirrored, and the next edge along that bottom, its line
    /// 1.4e-10 rad off the second, joined it mirrored only: the difference a vertex fewer
    /// mirrored (the locus_solids session's find hz on 4756264c). There the piece takes the
    /// line through its two ends (`curves.Line.centred`, as `simplify.hold`'s tie and OCCT's
    /// `MergeSubSeq`): the one line the tie names whatever the order or the frame, made at
    /// the tie as a tied block's line between its edges' lines is (D28's exceptions),
    /// refused `at_tolerance` where it does not hold the piece (`madeHolds`). Which records
    /// are as near, and whether they are a tie, is `canonical.nearestLine`'s, the one owner
    /// with `simplify.hold` and the interner, decided over the set: records one line to
    /// rounding but two records are a tie too (the audit of 2026-12-14, S3; finds ju, kf).
    fn sharedLine(self: *Provenance, vertices: [2]u32, further: []const Shared, diag: *Diagnostics) Error!void {
        const taken = self.line_of.getPtr(vertices).?;
        const first = taken.edge;
        const ends = [2]Vec3{ self.paves.point(vertices[0]), self.paves.point(vertices[1]) };
        // The nearest and whether the set as near is a tie (`canonical.nearestLine`), over
        // the edge `line_of` has and the further ones
        var lines: std.ArrayList(canonical.LineCandidate) = .empty;
        defer lines.deinit(self.allocator);
        try lines.ensureTotalCapacity(self.allocator, further.len + 1);
        for (0..further.len + 1) |i| {
            const source = if (i == 0) first else further[i - 1].source;
            lines.appendAssumeCapacity(.{ .line = self.edgeLine(source.operand, source.edge), .height = (try self.offFaces(source.operand, source.edge, vertices)).height });
        }
        const nearest = canonical.nearestLine(self.paves.tol, lines.items, ends);
        if (nearest.other == null) {
            taken.* = .{ .edge = if (nearest.index == 0) first else further[nearest.index - 1].source };
            return;
        }
        const through = curves.Line.centred(ends[0], ends[1]) orelse return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .entity = .of(.vertex, vertices[0]), .label = "a piece several edges of one operand hold as near the planes its faces take, of no length" });
        try self.madeHolds(vertices, through, diag);
        taken.* = .{ .made = @intCast(self.made_lines.items.len) };
        try self.made_lines.append(self.allocator, through);
    }

    /// How far the line of edge `e` of `operand` lies off the planes of the kept
    /// fragments' faces along the piece between merged vertices `ends` (the smaller first),
    /// at the line's feet at the two ends (`canonical.LineOff`).
    fn offFaces(self: *Provenance, operand: u1, e: u32, ends: [2]u32) Error!canonical.LineOff {
        const line = self.edgeLine(operand, e);
        const at = [2]Vec3{ self.paves.point(ends[0]), self.paves.point(ends[1]) };
        var off: canonical.LineOff = .{};
        for (try self.alongPiece(ends)) |along| {
            const fragment = self.fragments.items.items[along.fragment];
            off.over(line, planeOf(self.paves.operands[fragment.operand], fragment.face), at);
        }
        return off;
    }

    /// Each common block's line: one of its two edges', by the result's faces along the
    /// piece where they tell. The result's edge there lies between two of its faces, and a
    /// kept fragment holding the piece is bounded there by its own operand's edge, unless
    /// it is coincident with a fragment of the other operand (`Classified.partner`), a
    /// region of both, bounded by both edges alike: the operand with more faces of its own
    /// along the piece gives the line, so an edge the result keeps between two faces of one
    /// operand is that operand's edge, whichever operand comes first. With as many of each
    /// (a face of each operand meeting along the block, or two regions of both), the
    /// operand built at the finer zone, whose edge is stated the more closely: a box's top
    /// and side each one plane with a hull's, the tops 1.5e-4 apart (a tolerance of 2e-4),
    /// the slab the hull cut off the box's side kept a corner triangle at its top edge,
    /// 1.29 times the least area that is no sliver's on the box's line and 0.96 of it on
    /// the hull's, and the block took the first operand's: the intersection made one way
    /// round and refused the other (the nightly, run 44939579466, 2026-11-21, by). With the
    /// zones alike too, the first operand's, as every block's was: a hull's edge between
    /// two of its faces and another hull's edge along it 1.67e-5 off (a tolerance of 2e-5),
    /// their corners 4.15e-5 apart; the intersection kept both faces of the one hull and,
    /// of one of them, a corner 4e-5 across, 1.37 times the least area that is no sliver's
    /// on that hull's line and 0.96 of it on the other's: made one way round and refused
    /// the other (`sliver_face`; the locus session on 0856d7ba, bs). Not the lines' fixed
    /// order for the rest: it turns with the operands moved whole, and a strip's ridge
    /// along a box's edge, a face of each along it, was one line in place and the other
    /// moved (the edge matrix, 16 cases of a ridge in a face).
    fn blockLines(self: *Provenance, classes: []const classify.Classified) Error!void {
        const p = self.paves;
        if (p.common.items.len == 0) return;
        // Each block's kept fragments of an operand's own, by operand
        var own: std.AutoHashMapUnmanaged([2]u32, [2]u32) = .empty;
        defer own.deinit(self.allocator);
        try own.ensureTotalCapacity(self.allocator, @intCast(p.common.items.len));
        for (p.common.items) |block| own.putAssumeCapacity(block.vertices, .{ 0, 0 });
        for (self.fragments.items.items, self.keeps, classes, 0..) |fragment, keep, class, i| {
            if (keep == .drop or class.partner != classify.NONE) continue;
            for (self.fragments.loopsOf(i)) |loop| {
                const vertices = self.fragments.loopVertices(loop);
                for (vertices, 0..) |x, j| {
                    const y = vertices[(j + 1) % vertices.len];
                    if (own.getPtr(.{ @min(x, y), @max(x, y) })) |count| count[fragment.operand] += 1;
                }
            }
        }
        // With as many of each, the operand built at the finer zone
        const finer: u1 = @intFromBool(p.operands[1].tol.zone < p.operands[0].tol.zone);
        for (p.common.items, 0..) |block, i| {
            const count = own.get(block.vertices).?;
            const operand: u1 = if (count[0] == count[1]) finer else @intFromBool(count[1] > count[0]);
            self.line_of.putAssumeCapacity(block.vertices, .{ .edge = .{ .operand = operand, .edge = block.edges[operand] } });
            if (count[0] == count[1]) try self.tied.append(self.allocator, @intCast(i));
        }
    }

    /// A tied common block's line (`blockLines`: as many faces of each operand's along it)
    /// by the planes its kept faces may take (`samePlanes`, `planesOf`): where every one may
    /// take a plane of one operand and not every one the other's, that operand's edge, the
    /// line its faces' planes meet in; else, with the operands at one zone, the edge of the
    /// operand whose line lies nearer those planes, the greatest height at the block's two
    /// ends (as `sharedLines` and `simplify.hold` choose; a line in every one of them, to
    /// rounding, is nearest); as near to rounding, the tie rule's (the finer zone's, then
    /// the first operand's). By the first operand's where neither line lay in every plane,
    /// a hull's edge and a box's 2e-5 apart less a band, a face of each along the block, the
    /// end face of a sliver the box's corner cut from the hull took the hull's line one way
    /// round, 0.92 of the least area that is no sliver's, and the box's the other, made (find
    /// fp, the locus session on cf0456b6; the hull's line 2e-5 off the box's side, the
    /// box's 1.9e-5 off the hull's face, the nearer either way round). A face whose
    /// group's plane the tie rule chose by the operands' order alone may take either plane
    /// (`representative`'s planes alike): by the plane taken, the hull's top and a wall's,
    /// one plane to rounding, took the first operand's, and the block along the tops' front
    /// edge took the box's line, 5e-5 inside the wall's front, one way round (every face
    /// on the first operand's planes) and the wall's the other (planes of both, neither
    /// line in both: the first operand's); a corner of the tops' region the zone across
    /// was a sliver on the box's line only, the intersection refused one way round and
    /// made the other (find ev, the locus_solids session on 73d5d8ee). The result's edge
    /// lies between those faces, and the plane choice is one decision already made for
    /// them, by intrinsic measures before the operands' order (D28's tie rule,
    /// `planar_faces.TieFace.beforeAlong`); the line by the operands' order alone was a second
    /// decision of the same thing, and could disagree with the first: a box's top and side each one plane with a trimmed plate's, a zone
    /// apart, both at zone 1e-5, both faces took the box's planes either way round, and the
    /// edge between them took the plate's line one way round and the box's the other, 1e-5
    /// off its faces' planes along an edge 1 long: the intersection's area differed by
    /// 1.5e-5 between the two orders (find cq, a locus ReleaseSafe run, 2026-11-22). Two
    /// faces of one plane exactly tie in the plane choice to its last step, the first
    /// operand's record, which says nothing of the geometry, so at one zone the planes are
    /// read for the line, not the records: a box's side and a hull's both y = 3 took the
    /// box's record one way round and the hull's the other, the tops the hull's plane both
    /// ways, and the block took the box's line, 1e-4 off the top's plane, one way round and
    /// the hull's the other: the intersection made one way round and refused (`sliver_face`)
    /// the other (the edge matrix's family of find by, zones 1e-4 and 1e-4, the tops half
    /// and nine tenths of the tolerance apart, 2026-11-22). At two zones the finer's edge,
    /// stated the more closely, keeps the tie (find by, Leo 2026-11-21). OCCT's edge of a
    /// common block takes the first argument's and grows its tolerance to cover its faces;
    /// Locus keeps the tolerance fixed, so its line is the one its faces' planes hold.
    /// A group's middle plane (`middleOf`) stands for its planes alike, either operand's.
    /// Two records as near those planes to rounding at one zone (`canonical.nearestLine`,
    /// the one owner with `simplify.hold`: to this placement's rounding, lines 1e-10 apart
    /// in height took one operand's line in place and the line between the two 3e5 out,
    /// the audit of 2026-12-06, B1) are a tie no measure of theirs breaks, and by the first
    /// operand's two boxes touching along a line, their sides there one group facing apart
    /// and given its middle plane, had their edge copies on the first box's line A ∪ B and
    /// the second's B ∪ A, the gap between the sides apart: the block takes the line
    /// between the two (`betweenLine`), as the group the plane between its planes (D28's
    /// exceptions, Leo, 2026-12-02; through the block's ends, find go), refused
    /// `at_tolerance` where that line does not hold the block (`madeHolds`). Two records
    /// one line only to the largest band (`canonical.largestBand`) are such a tie too: kept
    /// as one line, the block took A's line in A ∪ B and B's in B ∪ A, as far apart as the
    /// boxes' sides (find kf's review).
    fn tiedLines(self: *Provenance, diag: *Diagnostics) Error!void {
        const p = self.paves;
        const one_zone = p.operands[0].tol.zone == p.operands[1].tol.zone;
        // Each block decided on its own, in the blocks' order: a set no measure orders, its
        // refusals gathered and the first by `Code.outranks` reported
        // (`diagnostics.Refusals`, architecture §4.1)
        var refusals: diagnostics.Refusals = .{};
        for (self.tied.items) |index| {
            const block = p.common.items[index];
            const ends = [2]Vec3{ p.point(block.vertices[0]), p.point(block.vertices[1]) };
            const lines = [2]curves.Line{ self.edgeLine(0, block.edges[0]), self.edgeLine(1, block.edges[1]) };
            // The operands whose planes every kept face along the block could take, its
            // own or one alike (bit k for k), and how far each operand's line lies off
            // those planes at its feet at the block's ends (a line's height over a plane
            // is linear)
            var every: u2 = 0b11;
            var off = [2]canonical.LineOff{ .{}, .{} };
            for (try self.alongPiece(block.vertices)) |along| {
                const fragment = self.fragments.items.items[along.fragment];
                // A group's middle plane stands for its planes alike, either operand's
                if (self.middle_of[fragment.operand][fragment.face]) |middle| {
                    measureOff(self.middles.items[middle], lines, ends, &off);
                    continue;
                }
                var could: u2 = 0;
                for (self.planesOf(fragment.operand, fragment.face)) |face| {
                    could |= @as(u2, 1) << face.operand;
                    measureOff(planeOf(p.operands[face.operand], face.face), lines, ends, &off);
                }
                every &= could;
            }
            const operand: u1 = switch (every) {
                0b01 => 0,
                0b10 => 1,
                // The nearer by `canonical.nearestLine`, the one owner with `simplify.hold`;
                // two records as near a tie, the line between them
                else => if (one_zone) nearest: {
                    const candidates = [2]canonical.LineCandidate{ .{ .line = lines[0], .height = off[0].height }, .{ .line = lines[1], .height = off[1].height } };
                    const chosen = canonical.nearestLine(p.tol, &candidates, ends);
                    if (chosen.other == null) break :nearest @intCast(chosen.index);
                    const mark = diagnostics.Refusals.mark(diag);
                    self.lineBetween(index, lines, diag) catch |err| try refusals.caught(diag, mark, err);
                    continue;
                } else continue,
            };
            self.line_of.putAssumeCapacity(block.vertices, .{ .edge = .{ .operand = operand, .edge = block.edges[operand] } });
        }
        return refusals.settle(diag);
    }

    /// Common block `index` given the line between its two edges' `lines` (`betweenLine`),
    /// refused where that line does not hold it (`madeHolds`).
    fn lineBetween(self: *Provenance, index: u32, lines: [2]curves.Line, diag: *Diagnostics) Error!void {
        const vertices = self.paves.common.items[index].vertices;
        const between = try self.betweenLine(index, lines, diag);
        try self.madeHolds(vertices, between, diag);
        self.line_of.putAssumeCapacity(vertices, .{ .made = @intCast(self.made_lines.items.len) });
        try self.made_lines.append(self.allocator, between);
    }

    /// The heights of `lines` over `plane` at their feet at the block's `ends`, each the
    /// greatest so far in `off` (`canonical.LineOff`).
    fn measureOff(on: surfaces.Plane, lines: [2]curves.Line, ends: [2]Vec3, off: *[2]canonical.LineOff) void {
        for (lines, off) |line, *o| o.over(line, on, ends);
    }

    /// The line between tied common block `index`'s two edges' `lines`: through the middle
    /// of their points at each of the block's ends (each end's foot on either line), so
    /// the same line whichever operand or end comes first. Between two given lines it is as
    /// known as they are, everywhere: its direction the middle of theirs, one rounding off.
    /// Where one of them was itself drawn through points found, it is drawn through those
    /// middles and known between them alone (`curves.Line.centred`, as `simplify`'s line
    /// through a run's ends). So drawn between given lines too, a block 6e-5 long on two boxes'
    /// edges 1.4e-5 apart had a line known 3.7e5 out to 4e-3 at the edges' far ends 24 away, and
    /// the union, made in place on that line, was refused `at_tolerance` there (find ve). Its
    /// direction is the lines' own, as a middle plane's is its planes'
    /// (`middleOf`), not the chord between the block's ends: an end the paves put on the
    /// other edge keeps its own operand's point, the other operand's line its gap away, and
    /// a block whose ends are a corner of each lies across the lines between them. Two
    /// boxes touching along a line, their sides there one group facing apart 1e-5 apart,
    /// staggered so the block was the 4e-5 where they overlap along it, a corner of each
    /// its ends: the line through them turned 0.24 rad out of the middle plane, the
    /// block's four faces read across it two by two, and the union's edge had four
    /// coedges (`NotValid`; the locus session on 6e619eb1, go). Refused `edge_too_short`
    /// where the two middles are one point (a block of no length along its lines).
    fn betweenLine(self: *const Provenance, index: u32, lines: [2]curves.Line, diag: *Diagnostics) Error!curves.Line {
        const block = self.paves.common.items[index];
        var middles: [2]Vec3 = undefined;
        for (block.vertices, &middles) |v, *middle| {
            const end = self.paves.point(v);
            middle.* = vec.scale(vec.add(lines[0].eval(lines[0].project(end)), lines[1].eval(lines[1].project(end))), 0.5);
        }
        const drawn = curves.Line.centred(middles[0], middles[1]) orelse return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .entity = .of(.vertex, block.vertices[0]), .label = "a common block whose two edges' lines lie as near the planes its faces take, of no length along them" });
        if (lines[0].known != null or lines[1].known != null) return drawn;
        var way = vec.ZERO3;
        for (lines) |line| way = vec.add(way, if (vec.dot(line.d, drawn.d) < 0) vec.neg(line.d) else line.d);
        return .{ .o = drawn.o, .d = vec.normalized(way) orelse drawn.d };
    }

    /// The line `made` at a tie (`made_lines`: between a tied common block's two edges'
    /// lines, `betweenLine`, or through a tied shared piece's ends, `sharedLine`) holds the
    /// piece between merged vertices `vertices` as its source's line must: over each plane the
    /// kept faces along it take (its middle plane, or its planes alike; a face's own before
    /// the planes are chosen), as an edge's line lies on a plane between its ends
    /// (`incidence.Decider.lineOnPlane`, the one reading, the paves' `runOnPlane` too).
    /// Else which line the piece takes hangs on the rounding that made the tie: refused
    /// (`at_tolerance`).
    fn madeHolds(self: *Provenance, vertices: [2]u32, made: curves.Line, diag: *Diagnostics) Error!void {
        const p = self.paves;
        const ends = [2]Vec3{ p.point(vertices[0]), p.point(vertices[1]) };
        const gaps = [2]f64{ p.gaps.items[vertices[0]], p.gaps.items[vertices[1]] };
        var tally: canonical.Tally = .{};
        var worst: ?canonical.Comparison = null;
        for (try self.alongPiece(vertices)) |along| {
            const fragment = self.fragments.items.items[along.fragment];
            const middle = self.middle_of[fragment.operand][fragment.face];
            const planes = self.planesOf(fragment.operand, fragment.face);
            for (0..if (middle != null) 1 else planes.len) |k| {
                const on = if (middle) |m| self.middles.items[m] else planeOf(p.operands[planes[k].operand], planes[k].face);
                for (p.decide.lineOnPlane(made, on, ends, gaps)) |held| {
                    tally.add(held);
                    if (worst == null or held.measured > worst.?.measured) worst = held;
                }
            }
        }
        if (tally.verdict() == .same) return;
        return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.vertex, vertices[0]), .label = "a piece whose edges' lines lie as near the planes its faces take, to within rounding, the line made at that tie off one of those planes by", .measured = worst.?.measured, .threshold = worst.?.limit });
    }

    /// The planes face `face` of `operand` may take: its group's alike (`representative`),
    /// else the one it took.
    fn planesOf(self: *const Provenance, operand: u1, face: u32) []const Face {
        const run = self.alike_of[operand][face];
        if (run.len == 0) return (&self.plane_of[operand][face])[0..1];
        return self.alike_faces.items[run.start..][0..run.len];
    }

    /// The kept fragments whose loops run along the piece between merged vertices `ends` (the
    /// smaller first), each once, in index order.
    fn alongPiece(self: *Provenance, ends: [2]u32) Error![]const Beside {
        if (!self.pieces_known) {
            for (self.keeps, 0..) |keep, i| {
                if (keep == .drop) continue;
                for (self.fragments.loopsOf(i)) |loop| {
                    const vertices = self.fragments.loopVertices(loop);
                    for (vertices, 0..) |x, j| {
                        const y = vertices[(j + 1) % vertices.len];
                        try self.pieces.append(self.allocator, .{ .piece = .{ @min(x, y), @max(x, y) }, .fragment = @intCast(i) });
                    }
                }
            }
            std.mem.sort(Beside, self.pieces.items, {}, Beside.less);
            // A loop going out along a piece and back holds it once
            var kept: usize = 0;
            for (self.pieces.items) |along| {
                if (kept > 0 and std.meta.eql(self.pieces.items[kept - 1], along)) continue;
                self.pieces.items[kept] = along;
                kept += 1;
            }
            self.pieces.shrinkRetainingCapacity(kept);
            self.pieces_known = true;
        }
        const first = std.sort.lowerBound(Beside, self.pieces.items, Beside{ .piece = ends, .fragment = 0 }, struct {
            fn order(at: Beside, along: Beside) std.math.Order {
                return if (Beside.less({}, at, along)) .lt else if (Beside.less({}, along, at)) .gt else .eq;
            }
        }.order);
        var end = first;
        while (end < self.pieces.items.len and std.mem.eql(u32, &self.pieces.items[end].piece, &ends)) end += 1;
        work.add(.result_sources, 1 + end - first);
        return self.pieces.items[first..end];
    }

    /// The line of edge `e` of `operand`.
    fn edgeLine(self: *const Provenance, operand: u1, e: u32) curves.Line {
        const body = self.paves.operands[operand];
        return body.geometry.curve(body.edge(types.EdgeIndex.of(e)).curve).line;
    }

    fn deinit(self: *Provenance) void {
        for (self.plane_of) |list| self.allocator.free(list);
        for (self.alike_of) |list| self.allocator.free(list);
        for (self.middle_of) |list| self.allocator.free(list);
        self.alike_faces.deinit(self.allocator);
        self.middles.deinit(self.allocator);
        self.line_of.deinit(self.allocator);
        self.tied.deinit(self.allocator);
        self.made_lines.deinit(self.allocator);
        self.planes.deinit(self.allocator);
        self.lines.deinit(self.allocator);
        self.points.deinit(self.allocator);
        self.merged.deinit(self.allocator);
        for (self.fragment_start) |list| self.allocator.free(list);
        self.allocator.free(self.fragment_order);
        self.pieces.deinit(self.allocator);
        self.group_fragments.deinit(self.allocator);
        self.on_group.deinit(self.allocator);
        self.on_group_list.deinit(self.allocator);
        self.near.deinit(self.allocator);
        if (self.features) |*features| features.deinit(self.allocator);
    }

    /// The groups of faces the paves found in one plane (`Paves.coplanar`), each every face
    /// carried on a record of its faces, either operand's (joined through shared records:
    /// a domain), given one face's plane (OCCT's same-domain representative). A record is
    /// one plane to its operand, and the result keeps it one: the group's plane replaces it
    /// for every face it carries, not for the faces the paves paired alone, which are only
    /// those the other operand touches. Given to the pairs alone, a cap of two triangles on
    /// one record, a box beside it flush with it touching one of them, took the box's
    /// plane for that triangle and kept its own for the other B ∪ A, two records on one
    /// plane and the cap two faces, and the cap's for both A ∪ B, one face (the faceted
    /// n-gon probe, 2026-12-09; a 444-gon's triangulated caps and a tooth, 888 vertices
    /// A ∪ B and 892 B ∪ A). Simplify merges faces of one record only (find br), so
    /// the record each face takes is decided here alone. Of
    /// those whose plane holds every face of the group within the intersection tolerance,
    /// the one moving the group's kept fragments least (`moved`), a tie
    /// by the boolean's tie rule (`planar_faces.TieFace.beforeAlong`); for one region
    /// that is the plane nearest its corners, as a twin's copy is chosen
    /// (`classify.represents`). Not the first operand's first: two planes 1.9e-4 apart at a
    /// tolerance of 2e-4 both held a plate's top and a box's, each order of the operands
    /// took its first operand's, and the union's section across the box's edge was one edge
    /// A ∪ B and two B ∪ A (the nightly solids fuzzer, run 43831843168, 2026-11-16); by
    /// the farthest point alone the two tied, and turning the operands whole turned the
    /// tie. A face's points: its corners,
    /// the merged vertices on it and the ends of its kept fragments' pieces on their lines,
    /// since each piece keeps its source's line, each held within its reach, the tolerance
    /// and its gap, as the paves found the faces in one plane (`facePoints`; Leo
    /// 2026-11-28, audit B's B22: within the tolerance alone, a box's top tilted 1.2e-4
    /// rad, its corners with gaps of 1e-4 over its lines, was in another box's top plane
    /// by the paves and in no plane of the group here, refused `gap_too_large`; a gap the
    /// paves accepted is carried, not measured again) (the pairs were found by one face lying in
    /// the other's plane, which a face a hair off parallel and larger need not; and a
    /// plate's bottom 1e-5 under another's, given its plane, left a hull's edge lying on
    /// the upper one 2.4e-5 off, past the tolerance the checker holds an edge to: the 10K
    /// fuzz session, 2026-11-14, the operands swapped). With no plane holding the group, a
    /// face the tolerance from one to within rounding is refused (`at_tolerance`), else
    /// the group (`gap_too_large`: one plane for it would move a face past the tolerance).
    /// Planes told apart only by the operands' order (or the faces' indices, `pick`'s planes
    /// alike) that are not one plane exactly (one plane to rounding too, find kh) are a tie
    /// no measure of theirs breaks: two
    /// boxes touching along a line, their sides there one group facing apart 5e-6 to 1.5e-5
    /// apart, each side as large, took the first box's plane A ∪ B and the second's B ∪ A,
    /// the result's sides the gap apart either way round. There the group takes the plane
    /// between them (`middleOf`), the one plane the tie names whatever the order or the
    /// frame, where OCCT's same-domain faces take the first argument's: a new plane, D28's
    /// exception (Leo, 2026-12-02), which must hold the group as its planes do
    /// (`middleHolds`), else refused `at_tolerance`; and a plane holding the group, or
    /// keeping it apart, only to rounding refuses where it would move that middle too.
    /// A plane holding the group to rounding (D27) refuses too where, holding it, it would
    /// be chosen in place of the plane chosen by what it moves or the tie rule's geometry,
    /// and the result keeps some of the group; else the choice stands (one before it by
    /// the operands' order alone is chosen by no geometry, and a group nothing of which is
    /// kept gives no face its plane: a box's top in a long plate's bottom, its plane the
    /// plate's far end's reach off to rounding, made either way round): a box's side 1e-5
    /// beyond a wall's, a corner of the group the tolerance less 5.7e-14 from the box's
    /// plane, held it in place (a band of 4.3e-14) and was chosen, moving the group least,
    /// and moved whole 2.2e3 out (a band of 2.8e-11) was dropped silently and the wall's
    /// taken, a vertex fewer (find fn, 2026-11-29).
    /// Two planes moving the group alike to the rounding at the largest coordinate the
    /// tolerance takes (`canonical.largestBand`) are a tie, not to this placement's rounding:
    /// the plates' tops 1e-4 apart moved their fragments 6e-11 apart, told apart in place
    /// (the second's plane) and tied moved whole 3.7e5 out (the tie rule's, the first's),
    /// and a cutter's bottom at the angular tolerance less D27's band to that top moved
    /// their edge 7e-3, the result's area 1.4 (find fl, 2026-11-29). Within that band the
    /// choice changes the faces by less than any placement can round them by.
    fn samePlanes(self: *Provenance, diag: *Diagnostics) Error!void {
        const p = self.paves;
        const n_a: u32 = @intCast(p.operands[0].faces.items.len);
        const n: u32 = n_a + @as(u32, @intCast(p.operands[1].faces.items.len));
        if (p.coplanar.items.len == 0) return;
        // The domains: the operands' plane records joined by the coplanar pairs, each
        // pair's two faces' records (a node per record, the second operand's after the
        // first's)
        const r_a: u32 = @intCast(p.operands[0].geometry.planes.items.len);
        const parent = try self.allocator.alloc(u32, r_a + p.operands[1].geometry.planes.items.len);
        defer self.allocator.free(parent);
        union_find.alone(parent);
        for (p.coplanar.items) |pair| {
            union_find.unite(parent, recordNode(p, .{ .operand = 0, .face = pair[0] }, r_a), recordNode(p, .{ .operand = 1, .face = pair[1] }, r_a));
        }
        union_find.flatten(parent);
        // A group: every face carried on a record of a domain, each operand's (a record
        // no pair joined is no group's: its faces keep it)
        var paired = try std.DynamicBitSetUnmanaged.initEmpty(self.allocator, parent.len);
        defer paired.deinit(self.allocator);
        for (p.coplanar.items) |pair| paired.set(parent[recordNode(p, .{ .operand = 0, .face = pair[0] }, r_a)]);
        const root_of = try self.allocator.alloc(u32, n);
        defer self.allocator.free(root_of);
        // Each domain's first face, by which the groups are taken in face order
        const first_face = try self.allocator.alloc(u32, parent.len);
        defer self.allocator.free(first_face);
        @memset(first_face, n);
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(self.allocator);
        for (0..n) |i| {
            const face = nodeFace(@intCast(i), n_a);
            if (p.operands[face.operand].face(types.FaceIndex.of(face.face)).flags.tombstone) continue;
            const root = parent[recordNode(p, face, r_a)];
            if (!paired.isSet(root)) continue;
            root_of[i] = first_face[root];
            if (root_of[i] == n) {
                first_face[root] = @intCast(i);
                root_of[i] = @intCast(i);
            }
            try order.append(self.allocator, @intCast(i));
        }
        // The groups as runs of nodes sorted by their first face, each run in index order
        const ByFirst = struct {
            first: []const u32,
            fn lessThan(ctx: @This(), x: u32, y: u32) bool {
                return ctx.first[x] < ctx.first[y] or (ctx.first[x] == ctx.first[y] and x < y);
            }
        };
        std.mem.sort(u32, order.items, ByFirst{ .first = root_of }, ByFirst.lessThan);
        try self.indexFragments();
        self.on_group = try .initEmpty(self.allocator, p.points.items.len);
        // Each group decided on its own, in the order of its first face: a set no measure
        // orders, its refusals gathered and the first by `Code.outranks` reported
        // (`diagnostics.Refusals`, architecture §4.1)
        var refusals: diagnostics.Refusals = .{};
        var start: usize = 0;
        while (start < order.items.len) {
            var end = start + 1;
            while (end < order.items.len and root_of[order.items[end]] == root_of[order.items[start]]) end += 1;
            defer start = end;
            const group = order.items[start..end];
            try self.gather(group, n_a, diag);
            const mark = diagnostics.Refusals.mark(diag);
            const taken = self.representative(group, n_a, diag) catch |err| {
                try refusals.caught(diag, mark, err);
                continue;
            };
            for (group) |node| {
                const face = nodeFace(node, n_a);
                self.plane_of[face.operand][face.face] = self.alike_faces.items[taken.alike.start];
                self.alike_of[face.operand][face.face] = taken.alike;
                self.middle_of[face.operand][face.face] = taken.middle;
            }
        }
        return refusals.settle(diag);
    }

    /// Reads what deciding `group` asks of it again and again (`group_fragments`, `on_group`,
    /// `group_box`), in place of the last group's.
    fn gather(self: *Provenance, group: []const u32, n_a: u32, diag: *Diagnostics) Error!void {
        const p = self.paves;
        for (self.on_group_list.items) |m| self.on_group.unset(m);
        self.on_group_list.clearRetainingCapacity();
        self.group_fragments.clearRetainingCapacity();
        self.group_box = .empty;
        for (group) |member| {
            const g = nodeFace(member, n_a);
            for (self.fragmentsOf(g)) |i| if (self.counted(i)) try self.group_fragments.append(self.allocator, i);
            try p.verticesOn(g.operand, g.face, &self.merged);
            for (self.merged.items) |m| {
                self.group_box.grow(p.point(m));
                if (self.on_group.isSet(m)) continue;
                self.on_group.set(m);
                try self.on_group_list.append(self.allocator, m);
            }
            const body = p.operands[g.operand];
            var loops = traverse.Loops.init(body, types.FaceIndex.of(g.face));
            while (loops.next() catch return corrupt(diag)) |l| {
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(diag)) |c| self.group_box.grow(body.point(body.coedgeStart(c)));
            }
        }
        std.mem.sort(u32, self.group_fragments.items, {}, std.sort.asc(u32));
        work.add(.result_sources, self.group_fragments.items.len + self.on_group_list.items.len);
    }

    /// The node of face `face`'s plane record among both operands' (`samePlanes`), the
    /// second operand's after the first's `r_a`.
    fn recordNode(p: *const pave.Paves, face: Face, r_a: u32) u32 {
        const index = p.operands[face.operand].face(types.FaceIndex.of(face.face)).surface.index;
        return if (face.operand == 0) index else r_a + index;
    }

    /// Each operand face's fragments, in index order (`fragmentsOf`): a group's faces read
    /// theirs without walking every fragment per face.
    fn indexFragments(self: *Provenance) Error!void {
        const items = self.fragments.items.items;
        for (0..2) |k| {
            self.fragment_start[k] = try self.allocator.alloc(u32, self.paves.operands[k].faces.items.len + 1);
            @memset(self.fragment_start[k], 0);
        }
        for (items) |f| self.fragment_start[f.operand][f.face + 1] += 1;
        var at: u32 = 0;
        for (0..2) |k| for (self.fragment_start[k]) |*start| {
            at += start.*;
            start.* = at;
        };
        self.fragment_order = try self.allocator.alloc(u32, items.len);
        // Each face's next slot, each fragment placed there in index order
        var fill: [2][]u32 = .{ &.{}, &.{} };
        defer for (fill) |list| self.allocator.free(list);
        for (0..2) |k| fill[k] = try self.allocator.dupe(u32, self.fragment_start[k][0 .. self.fragment_start[k].len - 1]);
        for (items, 0..) |f, i| {
            self.fragment_order[fill[f.operand][f.face]] = @intCast(i);
            fill[f.operand][f.face] += 1;
        }
    }

    /// Face `g`'s fragments, in index order (`indexFragments`).
    fn fragmentsOf(self: *const Provenance, g: Face) []const u32 {
        const starts = self.fragment_start[g.operand];
        return self.fragment_order[starts[g.face]..starts[g.face + 1]];
    }

    /// The group's plane (`samePlanes`), the face whose record it takes first in the run of
    /// `alike_faces` returned, then the faces whose planes hold the group alike and the tie
    /// rule tells apart from it only by the operands' order (`TieFace.aheadAlong`), each of which
    /// the other order of the operands could take: the planes a line along the group may be
    /// read against (`tiedLines`).
    fn representative(self: *Provenance, group: []const u32, n_a: u32, diag: *Diagnostics) Error!Taken {
        const p = self.paves;
        // Every face's points, measured against each candidate's plane at the operands'
        // scale (`incidence.Decider.heightOnPlane`, as `middleHolds` and `madeHolds`)
        var points: std.ArrayList(Reaching) = .empty;
        defer points.deinit(self.allocator);
        for (group) |member| {
            try self.facePoints(nodeFace(member, n_a), diag);
            try points.appendSlice(self.allocator, self.points.items);
        }
        var holding: std.ArrayList(PlaneCandidate) = .empty;
        defer holding.deinit(self.allocator);
        // Planes whose holding the group is the tolerance to rounding (D27)
        var undecided: std.ArrayList(struct { candidate: PlaneCandidate, comparison: canonical.Comparison }) = .empty;
        defer undecided.deinit(self.allocator);
        // Of the planes clearly apart, the nearest to holding the group: the least, over
        // them, of the farthest point's excess past its reach, which a refusal names
        const Nearest = struct { face: Face, comparison: canonical.Comparison };
        var nearest_apart: ?Nearest = null;
        // One candidate per record and way it faces: the faces of one operand on one record
        // facing alike are one plane to the tie rule but for their indices, the lowest first
        var seen: std.AutoHashMapUnmanaged(struct { operand: u1, record: u32, same_sense: bool }, void) = .empty;
        defer seen.deinit(self.allocator);
        for (group) |candidate| {
            const c = nodeFace(candidate, n_a);
            const face = p.operands[c.operand].face(types.FaceIndex.of(c.face));
            if ((try seen.getOrPut(self.allocator, .{ .operand = c.operand, .record = face.surface.index, .same_sense = face.same_sense })).found_existing) continue;
            const candidate_plane = planeOf(p.operands[c.operand], c.face);
            var tally: canonical.Tally = .{};
            var farthest: ?canonical.Comparison = null;
            for (points.items) |pt| {
                const held = p.decide.heightOnPlane(candidate_plane.height(pt.at), pt.gap);
                tally.add(held);
                if (farthest == null or held.measured - held.limit > farthest.?.measured - farthest.?.limit) farthest = held;
            }
            const taken: PlaneCandidate = .{ .face = c, .plane = candidate_plane, .moved = self.moved(candidate_plane) };
            switch (tally.verdict()) {
                .same => try holding.append(self.allocator, taken),
                .at_tolerance => |comparison| try undecided.append(self.allocator, .{ .candidate = taken, .comparison = comparison }),
                .apart => if (farthest) |f| {
                    if (nearest_apart == null or f.measured - f.limit < nearest_apart.?.comparison.measured - nearest_apart.?.comparison.limit) nearest_apart = .{ .face = c, .comparison = f };
                },
            }
        }
        var centroid = vec.ZERO3;
        for (points.items) |pt| centroid = vec.add(centroid, pt.at);
        if (points.items.len > 0) centroid = vec.scale(centroid, 1 / @as(f64, @floatFromInt(points.items.len)));
        const start: u32 = @intCast(self.alike_faces.items.len);
        const picked_order = try self.pick(group, n_a, holding.items, centroid, &self.alike_faces, diag);
        const pressed = picked_order.pressed;
        const keeps = self.group_fragments.items.len > 0;
        // The planes alike, and their middle where they are not one plane (a group nothing
        // of which is kept gives no face its plane, and takes none)
        const middle: ?surfaces.Plane = if (keeps and self.alike_faces.items.len > start) self.middleOf(self.alike_faces.items[start..], centroid) else null;
        // A plane pressing a face of the group only to rounding (`keepsApart`, the band
        // taken as pressing) refuses where, kept apart, it would be chosen in place of the
        // plane chosen, or where none was: as a plane holding the group to rounding below
        const chosen: ?PlaneCandidate = if (self.alike_faces.items.len > start) for (holding.items) |c| {
            if (std.meta.eql(c.face, self.alike_faces.items[start])) break c;
        } else unreachable else null;
        if (picked_order.band) |band| {
            if (chosen == null or (keeps and !picked_order.alike(band.candidate, chosen.?))) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, band.face.face), .label = "a face of a group the paves found in one plane, on a plane of the group that would be chosen for it unless it presses the face,", .measured = band.comparison.measured, .threshold = band.comparison.limit });
        }
        // Alike to the plane chosen, it would join the planes alike, ahead of the plane
        // chosen or after it: it refuses where it would move their middle
        if (keeps) if (chosen) |taken| for (holding.items) |c| {
            if (!picked_order.alike(c, taken)) continue;
            const in_run = for (self.alike_faces.items[start..]) |f| {
                if (std.meta.eql(f, c.face)) break true;
            } else false;
            if (in_run) continue;
            const band = switch (try self.keepsApart(group, n_a, c.plane, diag)) {
                .at_tolerance => |b| b,
                .apart, .pressed => continue,
            };
            var with: std.ArrayList(Face) = .empty;
            defer with.deinit(self.allocator);
            try with.appendSlice(self.allocator, self.alike_faces.items[start..]);
            try with.append(self.allocator, c.face);
            if (!samePlane(self.middleOf(with.items, centroid), middle, self.paves.tol)) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, band.face.face), .label = "a face of a group the paves found in one plane, on a plane of the group that would move the middle of its planes alike unless it presses the face,", .measured = band.comparison.measured, .threshold = band.comparison.limit });
        };
        if (self.alike_faces.items.len > start) {
            // A plane holding the group to rounding refuses only where, holding it, it
            // would be chosen in place of the plane chosen by what it moves or the tie
            // rule's geometry (`TieFace.aheadAlong`): chosen clearly before it, after it
            // unaltered, or ahead of it by the operands' order alone (alike, which the other
            // order takes the other way, a choice of no geometry), the choice stands
            // whatever the band says, as `pave.placeInBoth` settles a piece by either face.
            // A group the result keeps nothing of gives no face its plane, and decides
            // nothing (a box's top in a plate's bottom, intersected). Alike, it would
            // still refuse where it moves the middle of the planes alike
            if (keeps) {
                const first = self.alike_faces.items[start];
                var with: std.ArrayList(PlaneCandidate) = .empty;
                defer with.deinit(self.allocator);
                var picked: std.ArrayList(Face) = .empty;
                defer picked.deinit(self.allocator);
                for (undecided.items) |u| {
                    with.clearRetainingCapacity();
                    try with.appendSlice(self.allocator, holding.items);
                    try with.append(self.allocator, u.candidate);
                    picked.clearRetainingCapacity();
                    const order = try self.pick(group, n_a, with.items, centroid, &picked, diag);
                    if (picked.items.len == 0) continue;
                    const same_middle = samePlane(self.middleOf(picked.items, centroid), middle, self.paves.tol);
                    if (std.meta.eql(picked.items[0], first) and same_middle) continue;
                    var taken: ?PlaneCandidate = null;
                    var kept: ?PlaneCandidate = null;
                    for (with.items) |c| {
                        if (std.meta.eql(c.face, picked.items[0])) taken = c;
                        if (std.meta.eql(c.face, first)) kept = c;
                    }
                    if (order.alike(taken.?, kept.?) and same_middle) continue;
                    return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, u.candidate.face.face), .label = "a face's plane, which the faces the paves found in one plane with it lie in or not, to within rounding, and holding them would be chosen for them", .measured = u.comparison.measured, .threshold = u.comparison.limit });
                }
            }
            const alike: Run = .{ .start = start, .len = @intCast(self.alike_faces.items.len - start) };
            const between = middle orelse return .{ .alike = alike };
            try self.middleHolds(group, n_a, between, points.items, diag);
            try self.middles.append(self.allocator, between);
            return .{ .alike = alike, .middle = @intCast(self.middles.items.len - 1) };
        }
        if (pressed) |g| return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, g.face), .label = "a face of a group the paves found in one plane, each plane of which takes it within the tolerance of a feature it is apart from", .threshold = p.tol.xsect });
        if (undecided.items.len > 0) {
            const a = undecided.items[0];
            return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, a.candidate.face.face), .label = "a face's plane, which the faces the paves found in one plane with it lie in or not, to within rounding", .measured = a.comparison.measured, .threshold = a.comparison.limit });
        }
        // No plane of the group holds it (D28: `below_feature_size`, the faces one plane to
        // the paves by their points' reach and no plane of theirs within it of every point),
        // naming the face whose plane is nearest to holding it, its farthest point and that
        // point's reach.
        // Reported `gap_too_large` with nothing measured, it read as a gap past the zone
        // (the audit of 2026-12-14's O3-d review: the edge matrix's gapped solid at one
        // zone, a box's bottom 1.1 and 1.25 tolerances into the top, turned 4e-5, reached
        // here once the paves held the gapped edge's line by its ends' gaps; at -0.9 at
        // two zones the fn rule above refuses it `at_tolerance`, D28)
        const nearest = nearest_apart orelse Nearest{ .face = nodeFace(group[0], n_a), .comparison = canonical.Comparison.distance(0, p.tol.xsect, 0) };
        return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, nearest.face.face), .label = "faces the paves found in one plane, which no plane of theirs holds within the intersection tolerance and their points' gaps", .measured = nearest.comparison.measured, .threshold = nearest.comparison.limit });
    }

    /// The planes `candidates` (each holding a group) give the group, appended to `out`:
    /// the first in the order below that presses no face of the group (`keepsApart`, a face
    /// pressed to rounding pressed), then the rest alike to it; the order, with the first
    /// face pressed when every one presses one, and the first candidate before the one
    /// chosen that presses a face only to rounding (`PlaneOrder.band`), which, the band
    /// taken as keeping apart, would have been chosen.
    /// The least moved first: those as little as the least to the rounding at the largest
    /// coordinate the tolerance takes (`canonical.largestBand`), by the tie rule
    /// (`planar_faces.TieFace.beforeAlong`, at the group's points' centroid `at`, along the
    /// way all the candidates' planes face, `TieFace.wayOf`), then the rest
    /// by how much they move. Not to this placement's rounding: a measure's rounding grows
    /// with the model's distance from the origin, so a pair this placement tells apart and
    /// a far one ties went by the measure in place and by the tie rule far out (find fl).
    /// Sorts `candidates`.
    fn pick(self: *Provenance, group: []const u32, n_a: u32, candidates: []PlaneCandidate, at: Vec3, out: *std.ArrayList(Face), diag: *Diagnostics) Error!PlaneOrder {
        var least = std.math.inf(f64);
        for (candidates) |candidate| least = @min(least, candidate.moved);
        const faces = try self.allocator.alloc(planar_faces.TieFace, candidates.len);
        defer self.allocator.free(faces);
        for (candidates, faces) |candidate, *face| face.* = .of(self.paves.operands[candidate.face.operand], candidate.face.operand, candidate.face.face);
        const order: PlaneOrder = .{ .least = least, .at = at, .way = planar_faces.TieFace.wayOf(faces, self.paves.tol), .paves = self.paves };
        std.mem.sort(PlaneCandidate, candidates, order, PlaneOrder.lessThan);
        var pressed: ?Face = null;
        var band: ?PlaneOrder.Band = null;
        for (candidates, 0..) |candidate, i| {
            switch (try self.keepsApart(group, n_a, candidate.plane, diag)) {
                .apart => {},
                .pressed => |g| {
                    pressed = pressed orelse g;
                    continue;
                },
                .at_tolerance => |at_band| {
                    pressed = pressed orelse at_band.face;
                    band = band orelse .{ .candidate = candidate, .face = at_band.face, .comparison = at_band.comparison };
                    continue;
                },
            }
            try out.append(self.allocator, candidate.face);
            for (candidates[i + 1 ..]) |other| {
                if (!order.alike(candidate, other)) continue;
                if (try self.keepsApart(group, n_a, other.plane, diag) != .apart) continue;
                try out.append(self.allocator, other.face);
            }
            var chosen = order;
            chosen.band = band;
            return chosen;
        }
        var refused = order;
        refused.pressed = pressed;
        refused.band = band;
        return refused;
    }

    /// The middle plane of the planes of `faces` (a group's planes alike, `pick`: told
    /// apart only by the operands' order or the faces' indices, in that order): the plane
    /// halfway between the planes lying farthest apart at `at` (the group's points'
    /// centroid, where the tie rule reads them), each extreme the set of planes at it
    /// exactly, its normal between theirs (`Extremes`). The same plane whichever order the
    /// faces come in, and under a mirror. Null only where every plane is the same exactly
    /// by its own record (`Extremes.exact`: one normal and one offset, bitwise), the group
    /// then taking the first's plane, which is every face's. One plane to rounding (`planar_faces.onePlane`, to `largestBand`)
    /// but not exactly takes the middle too (Leo, 2026-12-16, find kh): the first
    /// operand's plane there was a choice of the operands' order that moves the group by
    /// up to `largestBand` (1.4e-6 at a zone of 1e-4), and a later reading decided at this
    /// placement's rounding read it. A plate's bottom 1.45e-12 under another's, one plane
    /// to rounding, took the first operand's: a corner of a tilted plate 2e-4 under the
    /// group, on the result face's boundary within its merged edge's reach, lay clearly
    /// within the tolerance of the lower plane and at it to rounding of the upper, and the
    /// result's overlap rules made the union one way round and refused it the other
    /// (`at_tolerance`). Before it, the first operand's faces on two planes took their
    /// middle (the audit of 2026-12-14, S4: two box tops 1e-12 to 3e-9 apart under a third
    /// box's top took the lower face index's top, the union's volume 2.125 as stored and
    /// 2.12500000675 renumbered). Planes all as far from `at` (crossing there) are both
    /// extremes: by the farthest-apart alone the first was both, and the group took the
    /// first operand's plane A ∪ B and the second's B ∪ A, two frustums' tops tilted 0.0141
    /// rad either way about the line through their middle, mirror images (the
    /// remaining-audits probe of 2026-12-07); by the first and the last after it, three
    /// crossing there took two of them by order (S4).
    fn middleOf(self: *const Provenance, faces: []const Face, at: Vec3) ?surfaces.Plane {
        const p = self.paves;
        const way = planeOf(p.operands[faces[0].operand], faces[0].face).frame.z;
        const whole = Extremes.of(p, faces, way, at);
        if (whole.exact) return null;
        return whole.middle();
    }

    /// The planes of a group's faces at their extremes along a way (`middleOf`).
    const Extremes = struct {
        /// Each extreme's normals (turned the way) summed, and its feet of `at` summed, the
        /// least height's first.
        normals: [2]Vec3 = .{ vec.ZERO3, vec.ZERO3 },
        feet: [2]Vec3 = .{ vec.ZERO3, vec.ZERO3 },
        counts: [2]f64 = .{ 0, 0 },
        /// Every plane the same exactly by its own record: one normal (turned the way) and
        /// one offset along it, the dot of its origin with that normal, bitwise. Not the
        /// height of `at` over each: `at` is the group's points' centroid, summed in the
        /// order the operands list them, so two records of one tilted plane, their origins
        /// at different corners, read one height in one order and two in the other, and the
        /// group took the first operand's plane A ∪ B and a middle B ∪ A (the review of
        /// find kh's fix, 2026-12-16).
        exact: bool = true,

        /// The extremes of the planes of `faces`.
        fn of(p: *const pave.Paves, faces: []const Face, way: Vec3, at: Vec3) Extremes {
            var lo = std.math.inf(f64);
            var hi = -std.math.inf(f64);
            var first: ?Own = null;
            var e: Extremes = .{};
            for (faces) |f| {
                const frame = planeOf(p.operands[f.operand], f.face).frame;
                const along = alongWay(frame, way, at);
                lo = @min(lo, along.height);
                hi = @max(hi, along.height);
                const own: Own = .{ .normal = along.normal, .offset = vec.dot(frame.origin, along.normal) };
                if (first) |x| {
                    if (x.offset != own.offset or !std.meta.eql(x.normal, own.normal)) e.exact = false;
                } else first = own;
            }
            for (faces) |f| {
                const along = alongWay(planeOf(p.operands[f.operand], f.face).frame, way, at);
                for ([2]f64{ lo, hi }, 0..) |extreme, side| {
                    if (along.height != extreme) continue;
                    e.normals[side] = vec.add(e.normals[side], along.normal);
                    e.feet[side] = vec.add(e.feet[side], vec.addScaled(at, along.normal, -along.height));
                    e.counts[side] += 1;
                }
            }
            return e;
        }

        /// The plane halfway between the extremes: the normals of each summed and the two
        /// summed, the first non-zero component made positive (`canonical.unoriented`),
        /// through the middle of the extremes' feet (each averaged).
        fn middle(e: Extremes) ?surfaces.Plane {
            const lo = vec.normalized(e.normals[0]) orelse return null;
            const hi = vec.normalized(e.normals[1]) orelse return null;
            const normal = canonical.unoriented(vec.normalized(vec.add(lo, hi)) orelse return null);
            const feet = vec.add(vec.scale(e.feet[0], 1 / e.counts[0]), vec.scale(e.feet[1], 1 / e.counts[1]));
            return .{ .frame = .fromAxis(vec.scale(feet, 0.5), normal) };
        }
    };

    /// A plane's normal turned some way, and the height of a point over it along that.
    const Along = struct { normal: Vec3, height: f64 };

    /// A plane record's own normal turned some way, and its origin's offset along that.
    const Own = struct { normal: Vec3, offset: f64 };

    /// A plane's normal turned `way`, and the height of `at` over the plane along it.
    fn alongWay(frame: geometry.Frame, way: Vec3, at: Vec3) Along {
        const normal = if (vec.dot(frame.z, way) < 0) vec.neg(frame.z) else frame.z;
        return .{ .normal = normal, .height = vec.dot(vec.sub(at, frame.origin), normal) };
    }

    /// Whether two middle planes (`middleOf`) are one: both none, or one plane to rounding.
    fn samePlane(a: ?surfaces.Plane, b: ?surfaces.Plane, tol: Tolerance) bool {
        if (a == null or b == null) return a == null and b == null;
        return planar_faces.onePlane(a.?.frame, b.?.frame, tol);
    }

    /// The middle plane `middle` of a group's planes alike (`middleOf`) holds it as a
    /// group's plane must: every one of its `points` within its reach, as `representative`
    /// measures each candidate (`incidence.Decider.heightOnPlane`, banded at the operands'
    /// scale as `madeHolds` reads a line made at this plane, `lineOnPlane`), and every
    /// face it moves kept apart from the features the paves found apart from it
    /// (`keepsApart`). Else which plane the group takes hangs on the rounding that made the
    /// tie: refused (`at_tolerance`). Banded at the point and the plane's origin, in a model
    /// near the origin within a large one it could take a middle plane on its own narrow
    /// band that `madeHolds` then refused a line made at it for, at the wider (the review of
    /// O3-d).
    fn middleHolds(self: *Provenance, group: []const u32, n_a: u32, middle: surfaces.Plane, points: []const Reaching, diag: *Diagnostics) Error!void {
        const p = self.paves;
        const first = nodeFace(group[0], n_a);
        var worst: ?canonical.Comparison = null;
        var tally: canonical.Tally = .{};
        for (points) |pt| {
            const held = p.decide.heightOnPlane(middle.height(pt.at), pt.gap);
            tally.add(held);
            if (worst == null or held.measured - held.limit > worst.?.measured - worst.?.limit) worst = held;
        }
        if (tally.verdict() != .same) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, first.face), .label = "faces the paves found in one plane, whose planes tie but by the operands' order, the middle plane between them off a point of theirs by", .measured = worst.?.measured, .threshold = worst.?.limit });
        switch (try self.keepsApart(group, n_a, middle, diag)) {
            .apart => {},
            .pressed => |g| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, g.face), .label = "a face of a group the paves found in one plane, whose planes tie but by the operands' order, the middle plane between them taking it within the tolerance of a feature it is apart from", .threshold = p.tol.xsect }),
            .at_tolerance => |band| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, band.face.face), .label = "a face of a group the paves found in one plane, whose planes tie but by the operands' order, the middle plane between them taking it the tolerance from a feature it is apart from, to within rounding,", .measured = band.comparison.measured, .threshold = band.comparison.limit }),
        }
    }

    /// A face of a coplanar group whose plane holds the group, and how far that plane moves
    /// the group's kept fragments (`moved`).
    const PlaneCandidate = struct { face: Face, plane: surfaces.Plane, moved: f64 };

    /// `pick`'s order.
    const PlaneOrder = struct {
        least: f64,
        at: Vec3,
        /// The way every candidate's plane faces, the tie rule's inner plane read along it
        /// (`TieFace.wayOf`): the order of the group as a whole, never pair by pair.
        way: ?Vec3,
        paves: *const pave.Paves,
        /// After `pick` chose none: the first face pressed.
        pressed: ?Face = null,
        /// The first candidate ahead of the one chosen (or of none) pressing a face only to
        /// rounding: what the band taken as keeping apart would choose.
        band: ?Band = null,

        const Band = struct { candidate: PlaneCandidate, face: Face, comparison: canonical.Comparison };

        fn first(o: PlaneOrder, x: PlaneCandidate) bool {
            return canonical.tieToRounding(o.paves.tol, x.moved, o.least);
        }
        fn tieFace(o: PlaneOrder, x: PlaneCandidate) planar_faces.TieFace {
            return .of(o.paves.operands[x.face.operand], x.face.operand, x.face.face);
        }
        fn lessThan(o: PlaneOrder, x: PlaneCandidate, y: PlaneCandidate) bool {
            const fx = o.first(x);
            const fy = o.first(y);
            if (fx != fy) return fx;
            if (!fx and x.moved != y.moved) return x.moved < y.moved;
            return o.tieFace(x).beforeAlong(o.tieFace(y), o.way, o.at, o.paves.tol);
        }
        /// Told apart only by the operands' order (or the faces' indices).
        fn alike(o: PlaneOrder, x: PlaneCandidate, y: PlaneCandidate) bool {
            const fx = o.first(x);
            if (fx != o.first(y)) return false;
            if (!fx and x.moved != y.moved) return false;
            return o.tieFace(x).aheadAlong(o.tieFace(y), o.way, o.at, o.paves.tol) == null;
        }
    };

    /// Apart when `plane` keeps every face of `group` it moves (a face whose own plane is
    /// another) as far from the features it is apart from as the tolerance keeps them,
    /// else such a face, pressed: the plane would take it within the tolerance and a
    /// feature's gap of a vertex whose foot is in the face, or of an edge passing over it, that were
    /// farther from its own plane (a wall's outer side given a coplanar face's plane 7.5e-6
    /// in, 1.75e-5 from the cavity's side it was 2.5e-5 from: the void touched its outer
    /// shell, the 10K fuzz session, 2026-11-15). The features of both operands: what the
    /// face may come near is what the paves put on a face of its group (`on_group`, found once: its own
    /// corners, and what lies on a face it is one plane with, which every plane of the
    /// group holds within reach; an edge by a pave of it there); every other feature, of
    /// its own operand or the other's, the paves found apart from the group, and the result
    /// keeps it so (D28). By its own operand's alone, a box's side and a plate's end one
    /// plane to 1.6e-13, facing apart, the two planes tied by the operands' order alone,
    /// took the side (given the end's plane, the first operand's) 7.1e-14 within the
    /// tolerance of another plate's end facing it, which the paves had found 8.5e-14 beyond
    /// the tolerance (a band of 5.7e-14), and the union, refused at the result's feature
    /// size, was made the other way round, the side's own plane kept (find fu, the
    /// locus_solids session on 634fd16f). Its edges keep their lines (D28), so edge to edge
    /// nothing moves; a straight edge's height over a plane is linear, so its nearest over
    /// the face is at an end in it, where it crosses the face's boundary or where it crosses
    /// the plane, and only an edge with an end within reach of the plane, or crossing it,
    /// can come near. A face the plane takes the reach from a feature to within rounding,
    /// and none it takes clearly within, is pressed at the tolerance (`brought`; D27), which
    /// the choice of the group's plane refuses where it hangs on it (`representative`): a
    /// plate's side 2e-4 from another's, in decimals, at a tolerance of 2e-4, and a hull's
    /// side 1e-4 beyond it in one plane with it, the first plate's plane took the hull's
    /// side the tolerance less 2.4e-16 from the second plate's side, pressed or not as the
    /// placement rounds (find gh, 2026-11-29).
    fn keepsApart(self: *Provenance, group: []const u32, n_a: u32, target: surfaces.Plane, diag: *Diagnostics) Error!Press {
        const p = self.paves;
        var to_rounding: ?Press = null;
        // The features that may come near: the vertices and edges within reach of the
        // plane or crossing it, near the group's faces, found once, in order (a group of a
        // faceted cap's every triangle, each a member, asks them all; every vertex and edge of
        // both operands asked by each of many groups, a union was quadratic in its parts, su). An operand's vertex is read as its merged
        // vertex, its point and gap, as the paves place it (`pave.Filler.placedIn`): by its
        // own, a vertex merged with the other operand's near a face's edge read outside the
        // face where the paves put it on the boundary
        var near_vertices: [2]std.ArrayList(u32) = .{ .empty, .empty };
        var near_edges: [2]std.ArrayList(u32) = .{ .empty, .empty };
        defer for (&near_vertices, &near_edges) |*v, *e| {
            v.deinit(p.allocator);
            e.deinit(p.allocator);
        };
        // The merged vertices no operand's vertex is (crossings of an edge with a face or
        // another edge), vertices of the result as the operands' are: an edge with a pave
        // on the group is passed over whole, and a crossing of it elsewhere, apart from the
        // group, is asked as a vertex (find iq)
        var near_crossings: std.ArrayList(u32) = .empty;
        defer near_crossings.deinit(p.allocator);
        if (self.features == null) self.features = try .init(self.allocator, p);
        const features = &self.features.?;
        self.near.clearRetainingCapacity();
        try features.near(self.allocator, self.group_box, &self.near);
        for (self.near.items) |number| {
            if (number < p.points.items.len) {
                if (p.owners.items[number] != 0 or self.on_group.isSet(number)) continue;
                const q = p.point(number);
                if (reachOf(target, q, target.height(q), incidence.reach(p.tol, p.gaps.items[number])) == .apart) continue;
                try near_crossings.append(p.allocator, number);
                continue;
            }
            const is_edge = number >= features.starts[0][1];
            const k: u1 = @intFromBool(number >= features.starts[1][@intFromBool(is_edge)]);
            const index = number - features.starts[k][@intFromBool(is_edge)];
            const other = p.operands[k];
            if (!is_edge) {
                const m = p.vertex_of[k][index];
                if (other.vertices.items[index].tombstone or m == pave.NONE or self.on_group.isSet(m)) continue;
                const q = p.point(m);
                if (reachOf(target, q, target.height(q), incidence.reach(p.tol, p.gaps.items[m])) == .apart) continue;
                try near_vertices[k].append(p.allocator, m);
                continue;
            }
            const e = other.edges.items[index];
            if (e.flags.tombstone or e.flags.degenerate or e.coedge == .none or e.curve.kind != .line) continue;
            const on = for (p.edge_paves[k][index].items) |at| {
                if (self.on_group.isSet(at.vertex)) break true;
            } else false;
            if (on) continue;
            const a = other.point(e.start);
            const b = other.point(e.end);
            const reach = planar_faces.edgeReach(other, &e, p.tol);
            const ha = target.height(a);
            const hb = target.height(b);
            if (beyond(target, a, ha, reach) and beyond(target, b, hb, reach) and (ha > 0) == (hb > 0)) continue;
            try near_edges[k].append(p.allocator, index);
        }
        for (group) |member| {
            const g = nodeFace(member, n_a);
            const body = p.operands[g.operand];
            const own = planeOf(body, g.face);
            if (std.meta.eql(own.frame.origin, target.frame.origin) and std.meta.eql(own.frame.z, target.frame.z)) continue;
            const f = types.FaceIndex.of(g.face);
            for (near_crossings.items) |m| {
                if (pressOf(g, try self.brought(g.operand, f, own, target, p.point(m), p.gaps.items[m], .measured, diag), &to_rounding)) |press| return press;
            }
            for (p.operands, 0..) |other, k| {
                for (near_vertices[k].items) |m| {
                    if (pressOf(g, try self.brought(g.operand, f, own, target, p.point(m), p.gaps.items[m], .measured, diag), &to_rounding)) |press| return press;
                }
                for (near_edges[k].items) |ei| {
                    const e = other.edges.items[ei];
                    const a = other.point(e.start);
                    const b = other.point(e.end);
                    const gap = incidence.edgeGap(other.vertex(e.start).gap, other.vertex(e.end).gap);
                    const ha = target.height(a);
                    const hb = target.height(b);
                    // Where it crosses the plane, and where it crosses the face's boundary.
                    // The crossing from the edge's start, the reading kr replaced with
                    // `incidence.planeCrossing`, left: a press only measured, never
                    // geometry, and D27 bands it
                    if ((ha > 0) != (hb > 0)) {
                        if (pressOf(g, try self.brought(g.operand, f, own, target, vec.lerp(a, b, ha / (ha - hb)), gap, .measured, diag), &to_rounding)) |press| return press;
                    }
                    var crossings = traverse.Loops.init(body, f);
                    while (crossings.next() catch return corrupt(diag)) |l| {
                        var it = traverse.Coedges.init(body, l);
                        while (it.next() catch return corrupt(diag)) |c| {
                            const meets = crossingAlong(body.tol, own.frame, a, b, body.point(body.coedgeStart(c)), body.point(body.coedgeEnd(c)));
                            for (meets.at[0..meets.count]) |t| {
                                if (pressOf(g, try self.brought(g.operand, f, own, target, vec.lerp(a, b, t), gap, .boundary, diag), &to_rounding)) |press| return press;
                            }
                        }
                    }
                }
            }
        }
        return to_rounding orelse .apart;
    }

    /// What a plane does to a face of a coplanar group (`keepsApart`): keeps it apart from
    /// every feature, presses it within the tolerance of one, or presses it only to
    /// rounding (D27).
    const Press = union(enum) {
        apart,
        pressed: Face,
        at_tolerance: struct { face: Face, comparison: canonical.Comparison },
    };

    /// `brought`'s verdict for face `g` as `keepsApart` folds it: a press (returned at
    /// once), or none, a press to rounding kept in `at` (the first) while the rest is read.
    fn pressOf(g: Face, verdict: canonical.Verdict, at: *?Press) ?Press {
        switch (verdict) {
            .same => return .{ .pressed = g },
            .apart => {},
            .at_tolerance => |c| if (at.* == null) {
                at.* = .{ .at_tolerance = .{ .face = g, .comparison = c } };
            },
        }
        return null;
    }

    /// Whether a point `q` at `height` over `target` lies clearly beyond `reach` of it
    /// (`reachOf`).
    fn beyond(target: surfaces.Plane, q: Vec3, height: f64, reach: f64) bool {
        return reachOf(target, q, height, reach) == .apart;
    }

    /// Whether a point `q` at `height` over `target` lies within `reach` of it, beyond it,
    /// or at it to rounding (D27's band at `q` and the plane's origin, which the height is
    /// measured from).
    fn reachOf(target: surfaces.Plane, q: Vec3, height: f64, reach: f64) canonical.Verdict {
        return canonical.verdict(&.{canonical.Comparison.distance(@abs(height), reach, canonical.magnitude(&.{ q, target.frame.origin }))});
    }

    /// Where `q`'s foot lies against a face, for `brought`: measured (`in_face.placeWithin`),
    /// or on its boundary by construction (where an edge crosses the face's boundary in
    /// its plane, `crossingAlong`).
    const Foot = enum { measured, boundary };

    /// Whether `plane` brings point `q`, reaching `gap` beyond the intersection tolerance
    /// (a vertex's gap, an edge's for a point on it; its reach `incidence.reach`), within
    /// its reach of face `f` (its foot in the face or on its boundary) from farther than
    /// its reach off the face's own plane `own`: the same, apart, or at the tolerance where
    /// `q`'s height over `plane` is its reach to rounding, or its foot is the reach from the
    /// face's boundary to rounding (D27). A point where an edge crosses the face's boundary
    /// (`foot` `.boundary`) is on it by construction: classified again, a corner edge of a
    /// plate crossing a hull's edge exactly over the hull's face's boundary read outside
    /// the face in place and on its boundary mirrored (find gh).
    ///
    /// A foot measured is placed as the paves place a point in a face (`in_face.placeWithin`,
    /// `pave.Filler.placedIn`: on the boundary within the tolerance and the point's gap of
    /// an edge, the edge's gap with it, read through the edge's merged ends as the paves
    /// read it, `pave.Paves.boundaryOf`, else by the loops), the one reading of a point in
    /// a face the group's fragments were cut by. Read against the face's own edges to
    /// rounding, a block's corner 1.5e-7 to 7e-7 outside a box's top, inside the strip
    /// the top's merged fragment reaches past its own edge (its corner merged with a
    /// coplanar box's 3e-6 away), was apart: the coplanar box's plane was taken unchecked,
    /// the top moved under the block's corner, and the result's overlap rules refused it
    /// below_feature_size in every frame (the inventory of 2026-12-16, item 2). Inside and
    /// on the boundary are one answer here, so a foot at the reach to rounding is at the
    /// tolerance only outside the loops (`in_face.byLoops`): taken whole, an apex inside a
    /// top at the reach of its edge exactly refused a union made before. Before it,
    /// at no band at all, a crossing on a box's top, its foot on the side's top edge to
    /// rounding, read outside the side, and the tie's plane pressed the side to rounding
    /// one way round only (find iq).
    fn brought(self: *Provenance, k: u1, f: types.FaceIndex, own: surfaces.Plane, target: surfaces.Plane, q: Vec3, gap: f64, foot: Foot, diag: *Diagnostics) Error!canonical.Verdict {
        const p = self.paves;
        const body = p.operands[k];
        const reach = incidence.reach(p.tol, gap);
        const within = reachOf(target, q, target.height(q), reach);
        if (within == .apart or @abs(own.height(q)) <= reach) return .apart;
        if (foot == .boundary) return within;
        const uv = in_face.uvOf(body, f, q);
        const on_surface = body.geometry.surface(body.face(f).surface).eval(uv[0], uv[1]);
        const in: canonical.Verdict = switch (try in_face.placeWithin(p.decide, p.boundaryOf(k), body, f, on_surface, gap, null, diag)) {
            .inside, .boundary => .same,
            .outside => .apart,
            // On the boundary or inside are one answer here: at the reach to rounding only
            // a foot outside the loops hangs on the rounding
            .at_tolerance => |c| if (try in_face.byLoops(body, f, on_surface, null, diag) == .inside) .same else .{ .at_tolerance = c },
        };
        return canonical.both(in, within);
    }

    /// Face `g`'s corners and the merged vertices on it, each its merged vertex with its gap
    /// (as the paves found the face in a plane, `Paves.onPlane`), and where its kept
    /// fragments' pieces end on their lines, each with the piece's merged ends' larger gap
    /// (an edge's reach, `incidence.edgeGap`), into `points`: a piece's line on a plane as
    /// `incidence.Decider.lineOnPlane` reads it, at its feet at its ends, each read by
    /// `Decider.heightOnPlane` as there (`representative`, `middleHolds`).
    fn facePoints(self: *Provenance, g: Face, diag: *Diagnostics) Error!void {
        const p = self.paves;
        const body = p.operands[g.operand];
        self.points.clearRetainingCapacity();
        var loops = traverse.Loops.init(body, types.FaceIndex.of(g.face));
        while (loops.next() catch return corrupt(diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| try self.points.append(self.allocator, self.reaching(p.vertex_of[g.operand][@backingInt(body.coedgeStart(c))]));
        }
        try p.verticesOn(g.operand, g.face, &self.merged);
        for (self.merged.items) |m| try self.points.append(self.allocator, self.reaching(m));
        for (self.fragmentsOf(g)) |i| {
            if (self.keeps[i] == .drop) continue;
            for (self.fragments.loopsOf(i)) |loop| {
                const vertices = self.fragments.loopVertices(loop);
                for (vertices, 0..) |x, j| {
                    const y = vertices[(j + 1) % vertices.len];
                    const line = self.lineOf(x, y) orelse continue;
                    const gap = incidence.edgeGap(p.gaps.items[x], p.gaps.items[y]);
                    for ([_]u32{ x, y }) |m| try self.points.append(self.allocator, .{ .at = line.eval(line.project(p.point(m))), .gap = gap });
                }
            }
        }
    }

    /// Merged vertex `m` as a point of a face: its point and its gap.
    fn reaching(self: *const Provenance, m: u32) Reaching {
        return .{ .at = self.paves.point(m), .gap = self.paves.gaps.items[m] };
    }

    /// The line the piece between merged vertices `x` and `y` takes, its source's; null for
    /// a piece of none (refused when it is made, `piece`).
    fn lineOf(self: *const Provenance, x: u32, y: u32) ?curves.Line {
        const source = self.line_of.get(.{ @min(x, y), @max(x, y) }) orelse return null;
        return switch (source) {
            .edge => |e| self.edgeLine(e.operand, e.edge),
            .section => |index| self.paves.section_lines.items[index],
            .made => |index| self.made_lines.items[index],
        };
    }

    /// The plane face `face` of `operand` takes, facing `outward`: its group's middle plane
    /// where it has one, else the record of the face chosen.
    fn plane(self: *Provenance, b: *primitives.Builder, operand: u1, face: u32, outward: Vec3) Error!primitives.Builder.Facing {
        const chosen = self.plane_of[operand][face];
        const middle = self.middle_of[operand][face];
        const key: Copy = if (middle) |index| .{ .from = MADE_AT_TIE, .index = index } else .{ .from = chosen.operand, .index = self.paves.operands[chosen.operand].face(types.FaceIndex.of(chosen.face)).surface.index };
        const entry = try self.planes.getOrPut(self.allocator, key);
        if (!entry.found_existing) {
            const record = if (middle) |index| self.middles.items[index] else self.paves.operands[chosen.operand].geometry.planes.items[key.index];
            entry.value_ptr.* = b.body.geometry.addPlane(b.allocator, record) catch |e| return b.fail(e);
        }
        const record = b.body.geometry.planes.items[entry.value_ptr.index];
        return .{ .surface = entry.value_ptr.*, .same_sense = vec.dot(record.outward(true), outward) > 0 };
    }

    /// How far `target` moves the kept fragments of the group's faces (`group_fragments`) over
    /// their area: the volume between each fragment, in its own face's plane, and `target`
    /// (the height of its area centroid times its area, a height over a plane being
    /// linear), as a mean thickness; 0 for a group with nothing kept, and for a fragment its own plane holds.
    /// A region of both operands kept counts by both its copies, the one the result keeps
    /// (`classify.Classified.represents`, the first operand's where the faces are in one
    /// plane) and its twin: by the kept copy alone it moved nothing on the first operand's
    /// plane, and a bottom in y = 0 sharing a region with one 1.5e-5 above took the first
    /// operand's plane either way round (the solids fuzzer's find ca, 2026-11-21: the section
    /// across the face one edge A ∪ B and two B ∪ A). Not the report's shift (`fragmentShift`:
    /// the farthest corner, off the given plane or the given plane off the face's own under
    /// it, times the area, a bound and no measure), whose corner reading charges a hole's
    /// corners, off the face's plane by their gaps, to the face's own plane (a plate's side
    /// with a peg's face in it, 1e-5 out, took the peg's plane).
    fn moved(self: *const Provenance, target: surfaces.Plane) f64 {
        var volume: f64 = 0;
        var area: f64 = 0;
        for (self.group_fragments.items) |i| {
            const fragment = self.fragments.items.items[i];
            const own = planeOf(self.paves.operands[fragment.operand], fragment.face);
            const at = areaCentroid(self.paves, self.fragments, i, own) orelse continue;
            volume += at.area * @abs(target.height(at.centroid));
            area += at.area;
        }
        return if (area > 0) volume / area else 0;
    }

    /// Whether fragment `i` counts for the plane its group takes (`moved`): kept, or its
    /// twin kept. A region of both is counted by both copies, kept or not: the result keeps
    /// one (`classify.Classified.represents`), but the region is a face of each operand.
    fn counted(self: *const Provenance, i: usize) bool {
        const twin = self.classes[i].twin;
        return self.keeps[i] != .drop or (twin != classify.NONE and self.keeps[twin] != .drop);
    }

    /// The edge from merged vertex `x` to `y` (result vertices `u`, `w`) on its source line,
    /// each end's gap grown to cover its distance from that line beyond the intersection
    /// tolerance, as OCCT grows a vertex's tolerance to the edge it is put on, and past the
    /// zone the edge's gap the rest (`cover.carryLine`): the paves put a vertex on an edge
    /// within the tolerance, its gap and the edge's from the segment between the edge's
    /// merged ends (`incidence.Decider.onEdge`), and the result keeps the line. A hull's
    /// corner 1.68e-4 from a box's edge between ends with gaps of 1e-4 and 0, at a
    /// tolerance of 2e-4, was 2.06e-4 from the edge's line with no gap, and the checker
    /// refused the union (the 10K session on 06478dc2); a corner with a gap of 1e-4 3.5e-4
    /// from such a line, held by its own gap alone, was refused past the zone (audit B's
    /// B23). Past what two gaps hold, refused (`gap_too_large`).
    fn piece(self: *Provenance, b: *primitives.Builder, x: u32, y: u32, u: types.VertexIndex, w: types.VertexIndex) Error!sew.EdgeSpec {
        const source = self.line_of.get(.{ @min(x, y), @max(x, y) }) orelse
            return b.diag.fail(error.IntersectionFailed, .{ .code = .imprint_unmatched, .entity = .of(.vertex, x), .label = "a piece of a fragment's loop that is neither a piece of an operand's edge nor a section segment" });
        const key: Copy, const line: curves.Line = switch (source) {
            .edge => |e| blk: {
                const body = self.paves.operands[e.operand];
                const ref = body.edge(types.EdgeIndex.of(e.edge)).curve;
                break :blk .{ .{ .from = e.operand, .index = ref.index }, body.geometry.curve(ref).line };
            },
            .section => |index| .{ .{ .from = 2, .index = index }, self.paves.section_lines.items[index] },
            .made => |index| .{ .{ .from = MADE_AT_TIE, .index = index }, self.made_lines.items[index] },
        };
        const entry = try self.lines.getOrPut(self.allocator, key);
        if (!entry.found_existing) entry.value_ptr.* = b.body.geometry.addLine(b.allocator, line) catch |e| return b.fail(e);
        const gap = try cover.carryLine(&b.body, .{ u, w }, line, 0, .{ .of(.vertex, x), .of(.vertex, y) }, "a vertex the paves put on an edge, off the edge's line past the intersection tolerance by", b.diag);
        const ta = line.project(b.body.point(u));
        const tb = line.project(b.body.point(w));
        return .{ .start = u, .end = w, .curve = entry.value_ptr.*, .t0 = @min(ta, tb), .t1 = @max(ta, tb), .forward = ta < tb, .gap = gap };
    }

    fn nodeFace(node: u32, n_a: u32) Face {
        return if (node < n_a) .{ .operand = 0, .face = node } else .{ .operand = 1, .face = node - n_a };
    }

    fn planeOf(body: *const Body, face: u32) surfaces.Plane {
        return body.geometry.planes.items[body.face(types.FaceIndex.of(face)).surface.index];
    }
};

/// Where the segment from `a` to `b` meets the one from `c` to `d`, both seen in `frame`'s
/// plane, as parameters along the first. Coincidence first (D16, as the overlay's
/// `lineLine`): two on one line to rounding meet along their overlap, at its ends; two
/// parallel to rounding and not on one line do not meet; else where they cross. Their
/// crossing taken by the turns alone divides by a turn that is a rounding of zero for two
/// segments on one line, and lands anywhere: an edge on the line of a face's side, starting
/// 6.6e-5 past the side's end, crossed the side exactly at its end in place (t 0, u 1) and
/// missed it mirrored (t −1.5e-5), so a face of a coplanar group was pressed to rounding at
/// a point whose foot lay outside it, and a union refused in place was made mirrored (the
/// locus session's find hn on a6c2690d). On one line and parallel are choices that refuse
/// nothing, so to the rounding at the largest coordinate `tol` takes
/// (`canonical.tieToRounding`), the same wherever the model lies, never to this
/// placement's band, which moved them with the model (the audit of 2026-12-14, O3-c).
fn crossingAlong(tol: Tolerance, frame: Frame, a: Vec3, b: Vec3, c: Vec3, d: Vec3) Meets {
    const none: Meets = .{};
    const pa = frame.toLocal(a);
    const pb = frame.toLocal(b);
    const pc = frame.toLocal(c);
    const pd = frame.toLocal(d);
    const r: [2]f64 = .{ pb[0] - pa[0], pb[1] - pa[1] };
    const s: [2]f64 = .{ pd[0] - pc[0], pd[1] - pc[1] };
    const lr = @sqrt(r[0] * r[0] + r[1] * r[1]);
    const ls = @sqrt(s[0] * s[0] + s[1] * s[1]);
    if (lr == 0 or ls == 0) return none;
    const qp: [2]f64 = .{ pc[0] - pa[0], pc[1] - pa[1] };
    const qd: [2]f64 = .{ pd[0] - pa[0], pd[1] - pa[1] };
    // On one line to rounding: the overlap's ends along the first
    const off_c = @abs(qp[0] * r[1] - qp[1] * r[0]) / lr;
    const off_d = @abs(qd[0] * r[1] - qd[1] * r[0]) / lr;
    if (canonical.tieToRounding(tol, off_c, 0) and canonical.tieToRounding(tol, off_d, 0)) {
        const tc = (qp[0] * r[0] + qp[1] * r[1]) / (lr * lr);
        const td = (qd[0] * r[0] + qd[1] * r[1]) / (lr * lr);
        const lo = @max(0, @min(tc, td));
        const hi = @min(1, @max(tc, td));
        if (lo > hi) return none;
        if (lo == hi) return .{ .at = .{ lo, 0 }, .count = 1 };
        return .{ .at = .{ lo, hi }, .count = 2 };
    }
    // Parallel to rounding: the direction's turn moves neither segment's far end by more
    const denom = r[0] * s[1] - r[1] * s[0];
    if (canonical.tieToRounding(tol, @abs(denom) / (lr * ls) * @max(lr, ls), 0)) return none;
    const t = (qp[0] * s[1] - qp[1] * s[0]) / denom;
    const u = (qp[0] * r[1] - qp[1] * r[0]) / denom;
    if (t < 0 or t > 1 or u < 0 or u > 1) return none;
    return .{ .at = .{ t, 0 }, .count = 1 };
}

/// Where two segments meet (`crossingAlong`): up to two parameters along the first.
const Meets = struct { at: [2]f64 = .{ 0, 0 }, count: u8 = 0 };

/// The largest absolute coordinate of `body`'s points: what the scale guard measures (a
/// band's size is `check.computedAt`).
fn magnitudeOf(body: *const Body, diag: *Diagnostics) Error!f64 {
    const box = bbox.bodyBounds(body) catch return corrupt(diag);
    if (box.isEmpty()) return 0;
    var m: f64 = 0;
    for (0..3) |k| m = @max(m, @max(@abs(box.min[k]), @abs(box.max[k])));
    return m;
}

/// Each edge more than two fragments use, where two solids of the result touch along it,
/// made one edge per solid (`EdgeSpec.copy`): its uses sorted by the angle of their faces
/// about it, and each pair of neighbours with material between them one edge (the face
/// side away from a face's outward normal is its material). A wedge is read only about an
/// edge in its face's plane (within the angular tolerance, `canonical.Comparison.lineInPlane`,
/// as `classify.wedgeSide` reads one): a face holding the edge by reach alone, across its
/// plane, has no side of it to turn to, and its two uses, of one plane, the two sides of a
/// slit or the face's pieces either side of the edge, are that solid's edge (a hull's edge
/// at 28° to a box's side, a corner 1e-5 inside it and the crossing of its edge 2.5e-5 on,
/// laid in the side as a slit: the side's material, read about the hull's edge, took in the
/// hull's face, and the four uses did not pair; the 10K session on 600148f2, 2026-11-17).
/// The uses across their planes are taken by plane (normals parallel within the angular
/// tolerance; two planes holding the edge by reach lie within the tolerance of each other
/// along it): each plane's two uses one edge, as many planes as hold it so (a wall's side
/// in two pieces either side of a section line at 8° to it, and a hull's face at 33° to it
/// holding it as a slit: four uses, two planes across; the nightly on 1ade5090, ce); a
/// plane's lone use, a face bounded by the edge across its plane, no slit, is read by its
/// bi-normal with the rest, its normal crossed with the edge's direction, which lies in its
/// plane and across the edge's cross-section whatever the angle between them, as OCCT's
/// `GetFaceDir` reads every face about an edge (a hull's face at 24° to a plate's corner
/// edge 5e-5 long, held by reach: the plate's corner and a wedge of two hulls touching
/// along it; the ReleaseSafe session on a1444371, bz; both did not pair before,
/// 2026-11-21). A plane with more than two uses across leaves them unpaired.
pub fn pairTouching(allocator: std.mem.Allocator, body: *const Body, specs: []sew.EdgeSpec, uses: []const Use, normals: []const Vec3, sides: ?Sides, diag: *Diagnostics) Error!void {
    const Key = struct { lo: u32, hi: u32 };
    var groups: std.AutoArrayHashMapUnmanaged(Key, std.ArrayList(u32)) = .empty;
    defer {
        for (groups.values()) |*list| list.deinit(allocator);
        groups.deinit(allocator);
    }
    for (uses, 0..) |use, i| {
        const spec = specs[use.spec];
        const key: Key = .{ .lo = @min(@backingInt(spec.start), @backingInt(spec.end)), .hi = @max(@backingInt(spec.start), @backingInt(spec.end)) };
        const entry = try groups.getOrPut(allocator, key);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(allocator, @intCast(i));
    }
    const angle_of = try allocator.alloc(f64, uses.len);
    defer allocator.free(angle_of);
    var in_plane: std.ArrayList(u32) = .empty;
    defer in_plane.deinit(allocator);
    var across: std.ArrayList(u32) = .empty;
    defer across.deinit(allocator);
    // Each edge paired on its own, in the order its uses came: a set no measure orders,
    // its refusals gathered and the first by `Code.outranks` reported
    // (`diagnostics.Refusals`, architecture §4.1)
    var refusals: diagnostics.Refusals = .{};
    // What runs along each such edge, the dropped with the kept
    var pieces: Pieces = .empty;
    defer {
        var lists = pieces.valueIterator();
        while (lists.next()) |list| list.deinit(allocator);
        pieces.deinit(allocator);
    }
    if (sides) |s| {
        for (groups.keys(), groups.values()) |key, list| {
            if (list.items.len > 2) try pieces.put(allocator, pieceKey(s.merged_of[key.lo], s.merged_of[key.hi]), .empty);
        }
        if (pieces.count() > 0) try s.gatherRuns(allocator, &pieces);
    }
    for (groups.keys(), groups.values()) |key, *list| {
        if (list.items.len <= 2) continue;
        const runs: []const EdgeRun = if (sides) |s| pieces.get(pieceKey(s.merged_of[key.lo], s.merged_of[key.hi])).?.items else &.{};
        const mark = diagnostics.Refusals.mark(diag);
        pairEdge(allocator, body, specs, uses, normals, sides, runs, .{ key.lo, key.hi }, list.items, angle_of, &in_plane, &across, diag) catch |err| try refusals.caught(diag, mark, err);
    }
    return refusals.settle(diag);
}

/// `pairTouching` at one edge, from vertex `ends[0]` to `ends[1]`, its uses `list`
/// (`in_plane`, `across` and `angle_of` the working lists); `runs` the
/// fragments along it, kept and dropped.
fn pairEdge(allocator: std.mem.Allocator, body: *const Body, specs: []sew.EdgeSpec, uses: []const Use, normals: []const Vec3, sides: ?Sides, runs: []const EdgeRun, ends: [2]u32, list: []u32, angle_of: []f64, in_plane: *std.ArrayList(u32), across: *std.ArrayList(u32), diag: *Diagnostics) Error!void {
    if (list.len % 2 != 0) return diag.fail(error.NotValid, .{ .code = .edge_coedge_count, .label = "an edge of a boolean's result", .measured = @floatFromInt(list.len) });
    const origin = body.point(types.VertexIndex.of(ends[0]));
    const axis = vec.normalized(vec.sub(body.point(types.VertexIndex.of(ends[1])), origin)) orelse return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "an edge of a boolean's result" });
    in_plane.clearRetainingCapacity();
    across.clearRetainingCapacity();
    for (list) |u| {
        // The use's own line (D28: its source edge's or its section's), not the chord
        // between the vertices, which their gaps turn on a short edge
        const line = switch (body.geometry.curve(specs[uses[u].spec].curve)) {
            .line => |l| l,
            .circle, .ellipse, .nurbs => {
                try in_plane.append(allocator, u);
                continue;
            },
        };
        switch (canonical.verdict(&.{canonical.Comparison.lineInPlane(line.d, normals[uses[u].face], body.tol.angle)})) {
            .same => try in_plane.append(allocator, u),
            .apart => try across.append(allocator, u),
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "an edge of a boolean's result where solids touch, in a face's plane or across it, the angle between them the angular tolerance to rounding", .measured = c.measured, .threshold = c.limit }),
        }
    }
    var copy: u32 = 0;
    // The faces holding the edge across their planes, by plane: a plane's two uses one
    // edge (a slit's two sides, or its pieces either side), a plane's lone use a face
    // bounded by the edge, read by its bi-normal with the rest. Paired the most
    // parallel first (`1 − |cos|`, parallel within the angle by D27's band): taken in
    // the order the uses came, a face 0.0141422534765 rad off two faces of one plane,
    // parallel to both within the angle, found two partners and the union was refused
    // `NotValid`, where the two of one plane were the pair (the locus session's find hu
    // on 6b2acd45). Two couples sharing a use, as parallel to rounding, hang on it
    var couples: std.ArrayList(Couple) = .empty;
    defer couples.deinit(allocator);
    for (across.items, 0..) |u, i| for (across.items[i + 1 ..]) |v| {
        const measure = 1.0 - @abs(vec.dot(normals[uses[u].face], normals[uses[v].face]));
        switch (canonical.verdict(&.{canonical.Comparison.angle(measure, body.tol.angle)})) {
            .same => try couples.append(allocator, .{ .u = u, .v = v, .measure = measure }),
            .apart => {},
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "an edge of a boolean's result where solids touch, two faces across it parallel or not, the angle between them the angular tolerance to rounding", .measured = c.measured, .threshold = c.limit }),
        }
    };
    std.mem.sort(Couple, couples.items, {}, Couple.lessThan);
    var paired_uses: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer paired_uses.deinit(allocator);
    for (couples.items, 0..) |couple, i| {
        if (paired_uses.contains(couple.u) or paired_uses.contains(couple.v)) continue;
        // Another couple of either use as parallel to rounding, both of it still free
        for (couples.items[i + 1 ..]) |other| {
            if (!canonical.sameToRounding(other.measure, couple.measure, 1)) break;
            if (paired_uses.contains(other.u) or paired_uses.contains(other.v)) continue;
            const shares = other.u == couple.u or other.u == couple.v or other.v == couple.u or other.v == couple.v;
            if (shares) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "an edge of a boolean's result where solids touch, a face across it as parallel to two others to within rounding", .measured = couple.measure, .threshold = body.tol.angle });
        }
        try paired_uses.put(allocator, couple.u, {});
        try paired_uses.put(allocator, couple.v, {});
        specs[uses[couple.u].spec].copy = copy;
        specs[uses[couple.v].spec].copy = copy;
        copy += 1;
    }
    for (across.items) |u| if (!paired_uses.contains(u)) try in_plane.append(allocator, u);
    // The operands each outside the other all about the edge touch along it, and each one's
    // faces pair among themselves, as the operand has them: overlapping there by less than
    // the tolerance, a face of the one can lie between two of the other by its turn. Only
    // where every face of both there is kept: of two solids each of two wedges along the
    // edge, crossing, one face of each wedge is dropped, and the four left are outside the
    // other as well, each wedge of the union from a face of the one to a face of the other
    const whole = if (sides) |s| s.allKept(runs) else false;
    const first = if (sides) |s| (if (whole) s.splitApart(uses, in_plane.items) else 0) else 0;
    if (sides) |s| if (whole) if (s.voidsApart(specs, uses, normals, ends[0], axis, in_plane.items)) |couples_across| {
        for (couples_across) |couple| {
            for (couple) |u| specs[uses[u].spec].copy = copy;
            copy += 1;
        }
        return;
    };
    if (first > 0) try pairByWedges(allocator, body.tol, specs, uses, normals, sides, runs, ends[0], axis, in_plane.items[0..first], angle_of, &copy, list.len, diag);
    try pairByWedges(allocator, body.tol, specs, uses, normals, sides, runs, ends[0], axis, in_plane.items[first..], angle_of, &copy, list.len, diag);
}

/// The uses `list` of one edge from vertex `lo` along `axis`, each face holding it in its
/// plane, paired by the wedges of material about it: sorted by the angle of their faces
/// about the axis, each with its neighbour on its material side, from copy `copy` on.
///
/// Two neighbours about the axis whose faces are parallel within the angular tolerance and
/// leave the edge on one side of it are in the order the classification read them in
/// (`sides`, null for the coverage test's bare uses): each on the side of the other's
/// operand its class says, outside in front of the other's face and inside behind it
/// (`Sides.inFront`), two faces of one operand along two copies of its edge there as the
/// operand has them (`Sides.byOperandEdges`), else by their corners (`classify.cornersSide`),
/// the turn between them only where neither tells a side. Their turn alone is noise: a
/// box's bottom 2e-5 over a hull's top, tilted 1e-6 rad along the edge they touch along
/// (the box's bottom edge, a chord of the top), turned about it by 1.8e-17, both read
/// outside the other by their corners and ordered by that turn with the bottom under the
/// top, so the box's wedge took in the hull's face: four coedges, the union NotValid (the
/// locus_solids session on 4e969adf, ef). Read by their corners, a fragment whose corners
/// lie either side of the other's plane was left to the turn where the classification
/// had read it by a ray: a hull's face 0.0136 rad off a plate's end, hinged on it along
/// the hull's edge and crossing the end's plane at the edge's corner, its corners past the
/// tolerance either side beyond the end, turned 0.0067 rad into the plate about the edge,
/// which the classification read outside the plate, the hull's component by a ray: the
/// face inside the plate's wedge, four coedges (the locus session on 35e1aa5e, ha). OCCT
/// orders the faces about an edge by a point of each face off the edge
/// (`BOPTools_AlgoTools::GetFaceOff`, its `FindPointInFace`), not by their tangents alone,
/// and classifies a face on such an edge by the same reading (`IsInternalFace`): one
/// reading for both.
fn pairByWedges(allocator: std.mem.Allocator, tol: Tolerance, specs: []sew.EdgeSpec, uses: []const Use, normals: []const Vec3, sides: ?Sides, runs: []const EdgeRun, lo: u32, axis: Vec3, list: []u32, angle_of: []f64, copy: *u32, total: usize, diag: *Diagnostics) Error!void {
    if (list.len == 0) return;
    const r0 = vec.perpendicular(axis);
    const r1 = vec.cross(axis, r0);
    // Each use's face, as the direction into it from the edge, by its angle about the axis
    const Sorted = struct {
        angles: []const f64,
        fn lessThan(ctx: @This(), x: u32, y: u32) bool {
            return ctx.angles[x] < ctx.angles[y];
        }
    };
    for (list) |u| {
        const spec = specs[uses[u].spec];
        const along = if (@backingInt(spec.start) == lo) axis else vec.neg(axis);
        const into = vec.cross(normals[uses[u].face], along);
        angle_of[u] = trig.atan2(vec.dot(into, r1), vec.dot(into, r0));
    }
    std.mem.sort(u32, list, Sorted{ .angles = angle_of }, Sorted.lessThan);
    // Neighbours parallel on one side in the order their corners tell, in passes until none
    // moves: a face past a knife passes both its sides. The order is a cycle about the axis
    // cut at its widest turn, which no two faces along each other lie across: compared
    // across it, the last of faces all along one another would pass the first, the whole
    // turn about the axis behind it
    if (sides) |s| {
        const about: AboutEdge = .{ .tol = tol, .sides = s, .specs = specs, .uses = uses, .normals = normals, .lo = lo, .axis = axis, .list = list, .runs = runs };
        const cut = afterWidestTurn(angle_of, list);
        for (0..list.len) |_| {
            var moved = false;
            for (0..list.len - 1) |step| {
                const k = (cut + step) % list.len;
                const next = (k + 1) % list.len;
                if (parallelAfter(about, list[next], list[k]) orelse true) continue;
                std.mem.swap(u32, &list[k], &list[next]);
                moved = true;
            }
            if (!moved) break;
        }
    }
    // Pair each use with its neighbour on its material side, turning about the axis
    const n = list.len;
    var paired = try allocator.alloc(bool, n);
    defer allocator.free(paired);
    @memset(paired, false);
    for (0..n) |k| {
        const u = list[k];
        if (!materialAhead(specs, uses, normals, lo, axis, u)) continue;
        const next = (k + 1) % n;
        if (paired[k] or paired[next]) return diag.fail(error.NotValid, .{ .code = .edge_coedge_count, .label = "an edge of a boolean's result (its faces do not pair)", .measured = @floatFromInt(total) });
        paired[k] = true;
        paired[next] = true;
        specs[uses[u].spec].copy = copy.*;
        specs[uses[list[next]].spec].copy = copy.*;
        copy.* += 1;
    }
    for (paired) |p| if (!p) return diag.fail(error.NotValid, .{ .code = .edge_coedge_count, .label = "an edge of a boolean's result (its faces do not pair)", .measured = @floatFromInt(total) });
}

/// The place in `list`, sorted by `angles`, of the use after the widest turn between two
/// neighbours, the last and the first too; of turns as wide the one first in the list.
fn afterWidestTurn(angles: []const f64, list: []const u32) usize {
    var widest = angles[list[0]] + 2 * std.math.pi - angles[list[list.len - 1]];
    var at: usize = 0;
    for (list[0 .. list.len - 1], list[1..], 1..) |x, y, k| {
        const turn = angles[y] - angles[x];
        if (turn <= widest) continue;
        widest = turn;
        at = k;
    }
    return at;
}

/// Whether turning on about `axis` from use `u`'s face, its edge from vertex `lo` along the
/// axis, leaves the face on its material side.
fn materialAhead(specs: []const sew.EdgeSpec, uses: []const Use, normals: []const Vec3, lo: u32, axis: Vec3, u: u32) bool {
    const n = normals[uses[u].face];
    const into = vec.cross(n, if (@backingInt(specs[uses[u].spec].start) == lo) axis else vec.neg(axis));
    return vec.dot(vec.cross(axis, into), n) < 0;
}

/// The uses `list` of one edge (`pairByWedges`), asked which lie along one another.
const AboutEdge = struct {
    tol: Tolerance,
    sides: Sides,
    specs: []const sew.EdgeSpec,
    uses: []const Use,
    normals: []const Vec3,
    lo: u32,
    axis: Vec3,
    list: []const u32,
    /// The fragments along the edge, kept and dropped.
    runs: []const EdgeRun,

    /// Whether the faces of uses `x` and `y` are parallel within the angular tolerance and
    /// leave the edge on one side of it.
    fn along(self: AboutEdge, x: u32, y: u32) bool {
        const n_x = self.normals[self.uses[x].face];
        const n_y = self.normals[self.uses[y].face];
        return self.tol.parallel(n_x, n_y) and vec.dot(self.into(x, n_x), self.into(y, n_y)) > 0;
    }

    fn into(self: AboutEdge, u: u32, n: Vec3) Vec3 {
        return vec.cross(n, if (@backingInt(self.specs[self.uses[u].spec].start) == self.lo) self.axis else vec.neg(self.axis));
    }

    /// Whether `x` and `y` lie along each other, or each along a third use: a face along a
    /// knife's one side and not the other is still to one side of the whole knife.
    fn together(self: AboutEdge, x: u32, y: u32) bool {
        if (self.along(x, y)) return true;
        return for (self.list) |z| {
            if (self.along(x, z) and self.along(z, y)) break true;
        } else false;
    }

    /// Whether the class of use `v`'s face tells no side of use `u`'s, a face of the other
    /// operand: another face of `u`'s operand lies along `u`'s and beyond it, facing apart,
    /// so that `v`'s can be past the two. Outside the operand that is past a knife's wedge
    /// of material behind `u`'s face, inside it past a crack's empty one in front. The
    /// other face may be dropped from the result: knife and crack are the operand's, and which of
    /// the two it is the turn from the one face to the other tells, both as the operand has them.
    /// By the corners of the other's fragment, a corner on the line past the face's own end, 2.8e-6
    /// off its plane where the other operand's line lay 6e-6 beside it, said no side, and a
    /// difference was four coedges, `NotValid` (the review of this rule, 2027-01-01).
    fn pastOther(self: AboutEdge, u: u32, v: u32) bool {
        const sides = self.sides;
        const beyond: classify.Class = switch (sides.classes[sides.face_fragment[self.uses[v].face]].class) {
            .outside => .inside,
            .inside => .outside,
            .on_same, .on_opposite => return false,
        };
        const fragment = sides.fragments.items.items[sides.face_fragment[self.uses[u].face]];
        const body = sides.paves.operands[fragment.operand];
        const face = types.FaceIndex.of(fragment.face);
        const normal = in_face.outwardNormal(body, face, .{ 0, 0 });
        const toward = self.into(u, self.normals[self.uses[u].face]);
        return for (self.runs) |run| {
            const other = sides.fragments.items.items[run.fragment];
            if (other.operand != fragment.operand) continue;
            const n = in_face.outwardNormal(body, types.FaceIndex.of(other.face), .{ 0, 0 });
            if (vec.dot(normal, n) >= 0 or !self.tol.parallel(normal, n)) continue;
            const way = vec.cross(n, if (run.from == sides.merged_of[self.lo]) self.axis else vec.neg(self.axis));
            if (vec.dot(toward, way) <= 0) continue;
            if ((vec.dot(way, normal) > 0) == (beyond == .outside)) break true;
        } else false;
    }
};

/// Whether use `y` comes after use `x`, turning about `axis` (`pairByWedges`), where
/// their faces are parallel within the angular tolerance and leave the edge on one side of
/// it: for two faces of one operand along two copies of its edge there, by those edges
/// (`Sides.byOperandEdges`); else by the side of `x` that `y`'s corners lie on, or of `y`
/// that `x`'s do (the two agreeing where both tell one); null for faces not so, or whose
/// corners tell no order.
///
/// An operand's two faces along two copies of its edge (two edges between the same two of
/// its vertices) are already ordered there by the operand, a valid solid: they bound two
/// solids touching along it, each outside the other. Along one edge the edge does not
/// tell a knife's wedge of material between the faces from a crack's empty sliver, and
/// the corners decide as for any two faces (a V-notch 0.01 wide in a block, its two sides
/// read behind each other as a wedge, took the notch's empty sliver for material in the
/// block's intersection with a prism holding the notch: four coedges; the review of ki's
/// first commit, 2026-12-16). Read again by their corners they tell nothing where each crosses
/// the other's plane away from the edge, and their turn is noise: a union's edge from a
/// hull's corner on a wall's top to the top's front edge, kept as a slit of the top and as
/// the hull's edge, the hull's bottom 0.0034 rad under the top about it and crossing the
/// top's plane past the wall's front, was ordered by that turn in the union's next
/// boolean, even with a box far from it: four coedges, NotValid (the locus_solids session
/// on 69e5705e, ki). OCCT intersects no two sub-shapes of one argument: an argument's
/// edges where its own solids touch stay as it has them. Where the one's solid is a knife only
/// the other's tells, and of two knives their corners do: a union of two such to one
/// operand, the sides between them inside a knife of the other and dropped, was paired with the
/// second knife before the first, four coedges, `NotValid` (the review of 2027-01-01).
fn parallelAfter(about: AboutEdge, y: u32, x: u32) ?bool {
    const sides = about.sides;
    const uses = about.uses;
    const normals = about.normals;
    const axis = about.axis;
    const fx = uses[x].face;
    const fy = uses[y].face;
    if (!about.together(x, y)) return null;
    const into_x = about.into(x, normals[fx]);
    const into_y = about.into(y, normals[fy]);
    if (vec.dot(into_x, into_y) <= 0) return null;
    // Turning on about the axis from a face turns toward its front
    const x_turns_front = vec.dot(vec.cross(axis, into_x), normals[fx]) > 0;
    const y_turns_front = vec.dot(vec.cross(axis, into_y), normals[fy]) > 0;
    // Two faces of one operand along its own edges there, as the operand has them
    if (sides.byOperandEdges(about.specs, uses, x, y)) |own| {
        const by_y: ?bool = if (own.knives[0]) null else own.front == x_turns_front;
        const by_x: ?bool = if (own.knives[1]) null else own.front != y_turns_front;
        if (by_y != null and by_x != null and by_y.? != by_x.?) return null;
        if (by_y orelse by_x) |after| return after;
    }
    // Against a knife's side a face of the other operand outside it tells nothing, in front
    // of both its sides, over the one and under the other; nor one inside against a crack's
    const apart = !sides.oneOperand(fx, fy);
    const by_y: ?bool = if (apart and about.pastOther(x, y)) null else if (sides.inFront(fx, fy)) |front| front == x_turns_front else null;
    const by_x: ?bool = if (apart and about.pastOther(y, x)) null else if (sides.inFront(fy, fx)) |front| front != y_turns_front else null;
    if (by_y != null and by_x != null and by_y.? != by_x.?) return null;
    return by_y orelse by_x;
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "a boolean's operand or result");
}
