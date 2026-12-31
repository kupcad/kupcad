//! The solid booleans' oracles, one set for every driver of them: the solids fuzzer's
//! chains (`fuzz_test.zig`) and the edge-case matrix (`matrix_test.zig`). A step is the
//! three operations of two operands, each result sound (`expectSolid`) and its report
//! fitting it; then the volume identities, membership where it is clear, the operands'
//! features an empty intersection or difference lost (`expectMaterialKept`) and the operands
//! the other way round (`expectStep`, or `expectSwappedUntilRefused` for a step that
//! stopped at a refusal); a chain under one rigid move (`expectMovedWhole`) and mirrored
//! (`expectMirrored`, `expectMirroredRefused`); a step scaled by a power of two
//! (`expectScaled`); a step or a chain with its operands renumbered (`expectRenumbered`,
//! `expectRenumberedChain`). And the 2D operations' reordered move: a sketch step, a sketch
//! chain, outlines or an overlay with their inputs given in another order
//! (`expectReordered`, `expectReorderedChain`, `expectReorderedOutlines`,
//! `expectReorderedOverlay`, `expectReorderedArrangement`).
//! A refusal by design is clean (`clean`); the general path failing on valid operands is a
//! find, whichever driver drew them.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const mass = @import("../measure/mass.zig");
const tessellate = @import("../mesh/tessellate.zig");
const transform = @import("../construct/transform.zig");
const Affine = @import("../math/mat.zig").Affine;
const overlap = @import("../query/overlap.zig");
const distance_mod = @import("../query/distance.zig");
const FaceIndex = @import("../query/index.zig").FaceIndex;
const point_in_body = @import("../query/point_in_body.zig");
const section = @import("section.zig");
const sketch_query = @import("../sketch/query.zig");
const in_face = @import("../query/in_face.zig");
const types = @import("../topology/types.zig");
const traverse = @import("../topology/traverse.zig");
const step_audit = @import("../io/step_audit_test.zig");
const test_renumber = @import("../test_renumber.zig");
const test_reorder = @import("../test_reorder.zig");
const primitives = @import("../construct/primitives.zig");
const sketch_boolean = @import("../sketch/boolean.zig");
const sketch_offset = @import("../sketch/offset.zig");
const sketch_hull = @import("../sketch/hull.zig");
const sketch_overlap = @import("../sketch/overlap.zig");
const overlay_mod = @import("../sketch/overlay.zig");
const Overlay = overlay_mod.Overlay;
const InputEdge = overlay_mod.InputEdge;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const pipeline = @import("pipeline.zig");
const tests = @import("pipeline_test.zig");
const Diagnostics = diagnostics.Diagnostics;
const Op = pipeline.Op;

/// How close the booleans' identities must hold beyond the welding: the overlay welds
/// vertices and arcs within the zone, which moves a boundary by up to the zone, so a
/// result's area may differ from its operands' own by the zone times their perimeters;
/// this is the rounding on top.
pub const IDENTITY_CLOSE = 1e-9;
/// Where between its ends a solid is sliced off the grid (`expectSliced`), and how many
/// points of the section are checked against the solid.
pub const SLICE_AT = 0.37;
const SLICE_POINTS = 16;
/// How many points along each edge, its ends among them, `faceKnownTo` measures against
/// the face.
const KNOWN_TO_SAMPLES = 8;
/// A measure's rounding where a move takes it, in ulps of the distance times the area:
/// mass sums terms that size (as D27 reckons, 64).
pub const MOVE_ROUNDING_ULPS = 64;
/// Points each boolean step checks membership at (`expectMembership`).
const MEMBERSHIP_POINTS = 24;
/// How far a membership point keeps from both operands' boundaries, in intersection
/// tolerances beyond the step's largest gap: a result's faces lie within the tolerance of
/// the operands' (D28: a plane holds its group's faces within it, a merged vertex is within
/// it and its gap of what it merged), and a point is classified within the zone.
const MEMBERSHIP_CLEAR = 4;
/// Where along its parameter span each edge of an operand is probed by
/// `expectMaterialKept`: its quarter points and its middle.
const EDGE_PROBES = [_]f64{ 0.25, 0.5, 0.75 };
/// The tolerance of the material-kept tests' boxes (`BoxStep`).
const BOX_STEP_TOL = tolerance.Tolerance.fromZone(1e-5);

/// The operations of a step, in the order `expectStep` takes their results.
pub const OPS = [3]Op{ .@"union", .intersection, .difference };

/// A boolean step of a chain: its other operand and the operation the chain kept.
pub const Step = struct { other: Body, op: Op };

/// The plane a chain is mirrored in (`expectMirrored`): x = 0, exact (a coordinate's sign
/// flips, and nothing rounds).
const MIRROR_NORMAL = vec.Vec3{ 1, 0, 0 };
/// How far a vertex of a chain's result mirrored and mirrored back may lie from the
/// result's own (`expectMirrored`), relative to its distance from the origin past 1: the
/// mirror rounds nothing, so a vertex moved by a choice the order made (a tie, 1e-5 and up)
/// is ten thousand times this.
const MIRROR_SAME_POINT = 1e-9;

/// How many seeds the renumbered move stores a step's or a chain's operands by
/// (`expectRenumbered`, `expectRenumberedChain`; `-Drenumber-seeds=N`, 1 by default): the
/// given seed first, then seeds drawn from it (`renumberSeed`).
const RENUMBER_SEEDS: u32 = @import("test_paths").renumber_seeds;

/// The tags the reordered move's seeds of an outline fill and of an overlay take
/// (`test_reorder.edgesSeed`), so the two never share a seed.
pub const OUTLINES_SEED_TAG: u64 = 1;
pub const OVERLAY_SEED_TAG: u64 = 2;

/// The 2D cases left out of the reordered move (`expectReordered` and the rest) until
/// their fix, by the seed each is reordered by (the hash of its inputs, `test_reorder`'s
/// `bodiesSeed` and `edgesSeed`): each a find of 2026-12-14, its outcome depending on the
/// order its inputs are given in. Kept out of that oracle alone; every other oracle still
/// runs them. None since the audit of 2026-12-14's step 3 (the island family and jm's
/// replay: which smooth vertices a circle keeps, `Overlay.mergeSmooth`).
const REORDERED_LEFT_OUT = [_]u64{};
/// Whether a reordered move's find is printed and the run goes on (`reorderedFind`), to
/// list a run's every find; off, the first fails the test.
const REORDERED_COLLECT = false;

/// A refusal by design is clean; the general path failing on valid planar operands
/// (`NotValid`, `IntersectionFailed`) is a find, and out of memory is the harness's own.
pub fn clean(err: anyerror) anyerror!void {
    switch (err) {
        error.OutOfMemory, error.NotValid, error.IntersectionFailed => return err,
        else => {},
    }
}

/// A solid passes every rule of the checker and the overlap rules, and its STEP text the
/// audit's (io/step_audit_test.zig).
pub fn expectSolid(body: *const Body, diag: *Diagnostics) !void {
    try expectChecked(body);
    try step_audit.expectAudited(body);
    overlap.check(talloc.allocator(), body, .{}, diag) catch |err| return overlapFailed(err, diag);
}

/// A step of a chain replayed moved whole or mirrored: `expectSolid` but the STEP audit,
/// which the chain's own steps had. The audit reads topology alone, and a replay's
/// result is held to the counts and shells of the chain's; audited too, the replays and
/// the copies moved (`expectMovedSolid`) made the solids fuzzer's plain run 28% slower,
/// where the chain's own solids make it 13% (2026-12-09).
fn expectReplayed(body: *const Body, diag: *Diagnostics) !void {
    try expectChecked(body);
    overlap.check(talloc.allocator(), body, .{}, diag) catch |err| return overlapFailed(err, diag);
}

/// A made solid under a rigid move (`transform` made it): it passes every rule of the
/// checker, and the overlap rules or their refusal of a distance at its limit to rounding
/// (`at_tolerance`), which the move may have rounded there (D27). Any other refusal is a
/// find: the move should have refused the body itself, and passed over one of `below_feature_size`
/// hid find ia from the fuzzer. No STEP audit: a move keeps the topology, which the audit
/// reads, and its source had one.
pub fn expectMovedSolid(body: *const Body) !void {
    try expectChecked(body);
    var own = Diagnostics.init(talloc.allocator());
    defer own.deinit();
    overlap.check(talloc.allocator(), body, .{}, &own) catch |err| {
        if (err == error.OutOfMemory) return err;
        if (own.first()) |f| if (f.code == .at_tolerance) return;
        if (own.first()) |f| std.debug.print("made under a move, and refused by the overlap rules: {f}\n", .{f});
        return error.MoveNotRefused;
    };
}

/// A solid passes every rule of the checker.
fn expectChecked(body: *const Body) !void {
    var report = try check.run(talloc.allocator(), body, .global);
    defer report.deinit(talloc.allocator());
    if (report.first()) |f| {
        std.debug.print("the checker: {f}\n", .{f});
        return error.ResultNotValid;
    }
}

/// The overlap rules' failure `err`, the rule that failed printed before the warnings the
/// result carries.
fn overlapFailed(err: anyerror, diag: *Diagnostics) anyerror {
    if (diag.first()) |f| std.debug.print("the overlap rules: {f}\n", .{f});
    return err;
}

pub fn solidVolume(body: *const Body, diag: *Diagnostics) !f64 {
    return (try mass.mass(body, .{}, diag)).volume;
}

/// The step's results checked together (`results` the union, the intersection and the
/// difference of `a` and `b`, `shifts` and `gaps` their reports'): the volume identities,
/// to the slab of faces closer than the intersection tolerance and what the reports say
/// the faces moved (D28); membership where it is clear; the operands' features an empty
/// intersection or difference lost (`expectMaterialKept`); the operands the other way round.
pub fn expectStep(a: *const Body, b: *const Body, results: *const [3]Body, shifts: [3]f64, gaps: [3]f64, diag: *Diagnostics) !void {
    const volumes = try stepVolumes(a, b, results, diag);
    errdefer volumes.print();
    try expectIdentities(&volumes, shifts);
    try expectMembership(a, b, results, @max(gaps[0], gaps[1], gaps[2]), diag);
    try expectMaterialKept(a, b, results, @max(gaps[0], gaps[1], gaps[2]), diag);
    try expectSwapped(a, b, results[0..2], shifts[0..2], volumes.close, diag);
}

/// A step's volumes and the slack of its identities (`expectStep`).
const StepVolumes = struct {
    a: f64,
    b: f64,
    @"union": f64,
    intersection: f64,
    difference: f64,
    /// The slab of faces closer than the intersection tolerance: at most the tolerance
    /// times the smaller operand's area, it may count either way.
    close: f64,

    fn print(self: *const StepVolumes) void {
        std.debug.print("volumes: a {d}, b {d}, union {d}, intersection {d}, difference {d}\n", .{ self.a, self.b, self.@"union", self.intersection, self.difference });
    }
};

fn stepVolumes(a: *const Body, b: *const Body, results: *const [3]Body, diag: *Diagnostics) !StepVolumes {
    const ma = try mass.mass(a, .{}, diag);
    const mb = try mass.mass(b, .{}, diag);
    return .{
        .a = ma.volume,
        .b = mb.volume,
        .@"union" = try solidVolume(&results[0], diag),
        .intersection = try solidVolume(&results[1], diag),
        .difference = try solidVolume(&results[2], diag),
        .close = IDENTITY_CLOSE * @max(ma.volume + mb.volume, 1) + tolerance.Tolerance.merge(a.tol, b.tol).xsect * @min(ma.area, mb.area),
    };
}

/// The volume identities of a step (`expectStep`): a + b = union + intersection and
/// a − intersection = difference, to the slab of faces closer than the intersection
/// tolerance and what the reports say the faces moved (`shifts`).
fn expectIdentities(v: *const StepVolumes, shifts: [3]f64) !void {
    try testing.expectApproxEqAbs(v.a + v.b, v.@"union" + v.intersection, v.close + shifts[0] + shifts[1]);
    try testing.expectApproxEqAbs(v.a - v.intersection, v.difference, v.close + shifts[1] + shifts[2]);
}

/// The operands the other way round (the research review's item 19): B ∪ A and B ∩ A have
/// the counts and shells of A ∪ B and A ∩ B (`results`), and their area and volume to the
/// slab of faces closer than the tolerance (`close`) and both ways' shifts. A refusal the
/// other way round is a find: the paves decide pairs, not orders.
fn expectSwapped(a: *const Body, b: *const Body, results: []const Body, shifts: []const f64, close: f64, diag: *Diagnostics) !void {
    for ([_]Op{ .@"union", .intersection }, results, shifts) |op, *forward, shift| {
        var report = pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        var swapped = try pipeline.boolean(talloc.allocator(), b, a, op, .{}, diag, &report);
        defer swapped.deinit();
        errdefer std.debug.print("{s} the other way round: {any}, shells {any}; forward {any}, shells {any}\n", .{ @tagName(op), swapped.counts(), tests.shellKinds(&swapped), forward.counts(), tests.shellKinds(forward) });
        try testing.expectEqual(forward.counts(), swapped.counts());
        try testing.expectEqual(tests.shellKinds(forward), tests.shellKinds(&swapped));
        const m = try mass.mass(forward, .{}, diag);
        const ms = try mass.mass(&swapped, .{}, diag);
        const slack = close + shift + report.shift;
        errdefer std.debug.print("{s} the other way round: area {d}, volume {d}; forward {d}, {d}\n", .{ @tagName(op), ms.area, ms.volume, m.area, m.volume });
        try testing.expectApproxEqAbs(m.volume, ms.volume, slack);
        try testing.expectApproxEqAbs(m.area, ms.area, slack + forward.tol.xsect * m.area);
    }
}

/// Membership where it is clear (research/li-chen-egc.md §4, Shapiro's set-membership
/// classification): at a point farther than `MEMBERSHIP_CLEAR` intersection tolerances and
/// the step's largest gap from both operands' boundaries, the union, the intersection and
/// the difference (`results`, in that order) each hold the point exactly when their
/// operation on its membership in the operands says so, and none has it on its boundary.
/// The volume identities hold for a result whose pieces are wrongly placed but sized
/// right; this does not. The points from a skewed sequence, every other one over the
/// overlap of the operands' boxes (where both hold points), the rest over both boxes;
/// their distances to the operands' boundaries exact on their meshes (planar faces mesh
/// exactly); a classification refused (every ray met an edge) skips its point.
pub fn expectMembership(a: *const Body, b: *const Body, results: *const [3]Body, gap: f64, diag: *Diagnostics) !void {
    const fault = (try membershipFault(a, b, results, gap, diag)) orelse return;
    const p = fault.p;
    std.debug.print("membership at ({d}, {d}, {d}), {d} clear: a {s}, b {s}; union {s}, intersection {s}, difference {s}\n", .{ p[0], p[1], p[2], fault.clear, @tagName(fault.places[0]), @tagName(fault.places[1]), @tagName(fault.places[2]), @tagName(fault.places[3]), @tagName(fault.places[4]) });
    return error.MembershipDisagrees;
}

/// A point where membership disagrees (`expectMembership`): where it is, how far it keeps
/// from the operands' boundaries, and its place in a, b and the three results.
const MembershipFault = struct { p: vec.Vec3, clear: f64, places: [5]point_in_body.Place };

fn membershipFault(a: *const Body, b: *const Body, results: *const [3]Body, gap: f64, diag: *Diagnostics) !?MembershipFault {
    const clear = MEMBERSHIP_CLEAR * tolerance.Tolerance.merge(a.tol, b.tol).xsect + gap;
    var meshes: [2]tessellate.Mesh = undefined;
    var meshed: usize = 0;
    defer for (meshes[0..meshed]) |*m| m.deinit(talloc.allocator());
    var indexes: [5]FaceIndex = undefined;
    var indexed: usize = 0;
    defer for (indexes[0..indexed]) |*x| x.deinit(talloc.allocator());
    for ([_]*const Body{ a, b }) |operand| {
        meshes[meshed] = try tessellate.tessellate(talloc.allocator(), operand, .{}, .{}, diag);
        meshed += 1;
    }
    for ([_]*const Body{ a, b, &results[0], &results[1], &results[2] }) |body| {
        indexes[indexed] = try FaceIndex.build(talloc.allocator(), body, diag);
        indexed += 1;
    }
    const both = indexes[0].box.merge(indexes[1].box);
    var common: geometry.Box3 = undefined;
    for (0..3) |c| {
        common.min[c] = @max(indexes[0].box.min[c], indexes[1].box.min[c]);
        common.max[c] = @min(indexes[0].box.max[c], indexes[1].box.max[c]);
    }
    for (0..MEMBERSHIP_POINTS) |i| {
        const box = if (i % 2 == 0 and !common.isEmpty()) common else both;
        const span = box.size();
        const k: f64 = @floatFromInt(i);
        const p: vec.Vec3 = .{ box.min[0] + @mod(k * 0.618 + 0.21, 1) * span[0], box.min[1] + @mod(k * 0.382 + 0.13, 1) * span[1], box.min[2] + @mod(k * 0.7549 + 0.37, 1) * span[2] };
        if (distanceToMesh(&meshes[0], p) <= clear or distanceToMesh(&meshes[1], p) <= clear) continue;
        var places: [5]point_in_body.Place = undefined;
        var refused = false;
        for (&places, 0..) |*place, j| {
            const body = switch (j) {
                0 => a,
                1 => b,
                else => &results[j - 2],
            };
            place.* = point_in_body.classify(talloc.allocator(), body, &indexes[j], p, .{}, diag) catch |err| {
                try clean(err);
                refused = true;
                break;
            };
        }
        if (refused) continue;
        const in_a = places[0] == .inside;
        const in_b = places[1] == .inside;
        const want = [3]bool{ in_a or in_b, in_a and in_b, in_a and !in_b };
        var agrees = true;
        for (places) |place| agrees = agrees and place != .boundary;
        for (want, places[2..]) |w, place| agrees = agrees and w == (place == .inside);
        if (!agrees) return .{ .p = p, .clear = clear, .places = places };
    }
    return null;
}

/// Material kept where it is clear (springrep's `material_lost`, src/boolean/classify.rs):
/// an empty intersection is wrong when a vertex or an edge probe (its points at
/// `EDGE_PROBES` of its parameter span) of either operand lies inside the other farther
/// than membership's clear distance (`MEMBERSHIP_CLEAR` intersection tolerances and the
/// step's largest gap) from its boundary, and an empty difference a − b when one of a's
/// lies outside b that far. Membership samples points over the operands' boxes, which
/// miss an overlap thinner than twice the clear distance or a corner poking in, and the
/// volume identities pass an overlap smaller than their slab; the operands' own features
/// reach both. What still escapes: an operand reaching into the other only by an edge
/// clipping through it, with every probe of the edge outside or within the clear distance.
/// The depth is read on the other operand's mesh, exact for planar faces only: against an
/// operand with a face off a plane, or whose mesh failed or pruned a face (a chordal sag or
/// a missing face would misread it), the check is skipped. It runs only on an empty
/// intersection or difference (a made step costs nothing); there it meshes and indexes the
/// other operand once a side and measures each probe that can fire against every triangle
/// of that mesh, a probe outside the other's box by the clear distance passed over where
/// only `.inside` fires. A classification refused skips its point.
pub fn expectMaterialKept(a: *const Body, b: *const Body, results: *const [3]Body, gap: f64, diag: *Diagnostics) !void {
    const fault = (try materialLostFault(a, b, results, gap, diag)) orelse return;
    const p = fault.p;
    std.debug.print("material lost: the {s} is empty, but {s} {s} at ({d}, {d}, {d}) lies {s} {s} {d} from its boundary ({d} clear)\n", .{ @tagName(fault.op), fault.operand, fault.feature, p[0], p[1], p[2], @tagName(fault.place), fault.other, fault.depth, fault.clear });
    return error.MaterialLost;
}

/// A feature of an operand that an empty result lost (`expectMaterialKept`): the
/// operation, which operand's feature and what kind, where it is, its place in the other
/// operand and how far it lies from that one's boundary.
const MaterialFault = struct { op: Op, operand: []const u8, other: []const u8, feature: []const u8, p: vec.Vec3, place: point_in_body.Place, depth: f64, clear: f64 };

fn materialLostFault(a: *const Body, b: *const Body, results: *const [3]Body, gap: f64, diag: *Diagnostics) !?MaterialFault {
    const intersection_empty = results[1].isEmpty();
    const difference_empty = results[2].isEmpty();
    if (!intersection_empty and !difference_empty) return null;
    const clear = MEMBERSHIP_CLEAR * tolerance.Tolerance.merge(a.tol, b.tol).xsect + gap;
    const pairs = [2]struct { operand: *const Body, other: *const Body, names: [2][]const u8 }{
        .{ .operand = a, .other = b, .names = .{ "a", "b" } },
        .{ .operand = b, .other = a, .names = .{ "b", "a" } },
    };
    for (pairs, 0..) |pair, k| {
        // An empty difference a − b speaks of a's features alone
        const outside_wrong = difference_empty and k == 0;
        if (!intersection_empty and !outside_wrong) continue;
        if (!allPlanar(pair.other)) continue;
        var mesh = try tessellate.tessellate(talloc.allocator(), pair.other, .{}, .{}, diag);
        defer mesh.deinit(talloc.allocator());
        if (!meshWhole(&mesh)) continue;
        var index = try FaceIndex.build(talloc.allocator(), pair.other, diag);
        defer index.deinit(talloc.allocator());
        const reach = index.box.inflated(clear);
        const body = pair.operand;
        const vertices = body.vertices.items.len;
        for (0..vertices + EDGE_PROBES.len * body.edges.items.len) |i| {
            var p: vec.Vec3 = undefined;
            if (i < vertices) {
                const v = body.vertices.items[i];
                if (v.tombstone or v.coedge == .none) continue;
                p = body.geometry.point(v.point);
            } else {
                const e = body.edges.items[(i - vertices) / EDGE_PROBES.len];
                if (e.flags.tombstone) continue;
                const at = EDGE_PROBES[(i - vertices) % EDGE_PROBES.len];
                p = body.geometry.curve(e.curve).eval(e.t0 + at * (e.t1 - e.t0));
            }
            // Outside the other's box by the clear distance: never inside it that deep
            if (!outside_wrong and !reach.contains(p)) continue;
            const depth = distanceToMesh(&mesh, p);
            if (depth <= clear) continue;
            const place = point_in_body.classify(talloc.allocator(), pair.other, &index, p, .{}, diag) catch |err| {
                try clean(err);
                continue;
            };
            const op: Op = switch (place) {
                .inside => if (intersection_empty) .intersection else continue,
                .outside => if (outside_wrong) .difference else continue,
                .boundary => continue,
            };
            const feature = if (i < vertices) "vertex" else if (EDGE_PROBES[(i - vertices) % EDGE_PROBES.len] == 0.5) "edge middle" else "edge quarter point";
            return .{ .op = op, .operand = pair.names[0], .other = pair.names[1], .feature = feature, .p = p, .place = place, .depth = depth, .clear = clear };
        }
    }
    return null;
}

/// Whether every live face of `body` lies on a plane (its mesh then exact).
fn allPlanar(body: *const Body) bool {
    for (body.faces.items) |f| {
        if (f.flags.tombstone) continue;
        if (body.geometry.surface(f.surface) != .plane) return false;
    }
    return true;
}

/// Whether `mesh` holds every face whole: none failed, no lens pruned from one.
fn meshWhole(mesh: *const tessellate.Mesh) bool {
    for (mesh.faces) |range| {
        if (range.status == .failed or range.spikes_pruned) return false;
    }
    return true;
}

/// The distance from `p` to the nearest triangle of `mesh`.
fn distanceToMesh(mesh: *const tessellate.Mesh, p: vec.Vec3) f64 {
    var nearest = std.math.inf(f64);
    for (mesh.triangles) |t| {
        const corners = [3]vec.Vec3{ mesh.positions[t[0]], mesh.positions[t[1]], mesh.positions[t[2]] };
        nearest = @min(nearest, vec.distance(p, distance_mod.closestOnTriangle(p, corners)));
    }
    return nearest;
}

/// The chain again with its first solid and every other operand under the rigid `move`
/// (§9.2's invariance of measures): the same counts and shells as the chain's `result`,
/// its area and volume to the slab the identities allow and the rounding where the move
/// took them (`reach`: how far from the origin the moved solids lie, at most). A step the
/// moved chain refuses is clean: a distance near the tolerance moves by a rounding, at
/// most onto the refused side (D27); a failure is a find.
pub fn expectMovedWhole(first: *const Body, steps: []const Step, result: *const Body, move: *const Affine, reach: f64, diag: *Diagnostics) !void {
    var moved = transform.transform(talloc.allocator(), first, move, .{}, diag) catch |err| return refusedMove(err);
    defer moved.deinit();
    for (steps) |step| {
        var other = transform.transform(talloc.allocator(), &step.other, move, .{}, diag) catch |err| return refusedMove(err);
        defer other.deinit();
        var report = pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        var next = pipeline.boolean(talloc.allocator(), &moved, &other, step.op, .{}, diag, &report) catch |err| return clean(err);
        defer next.deinit();
        try expectReplayed(&next, diag);
        try tests.expectReportFits(&report, &moved, &other, &next, step.op);
        std.mem.swap(Body, &moved, &next);
    }
    errdefer std.debug.print("moved whole: {any}, shells {any}; the chain's: {any}, shells {any}\n", .{ moved.counts(), tests.shellKinds(&moved), result.counts(), tests.shellKinds(result) });
    try testing.expectEqual(result.counts(), moved.counts());
    try testing.expectEqual(tests.shellKinds(result), tests.shellKinds(&moved));
    try expectSameMeasures(result, &moved, reach, diag);
}

/// The area and volume of `moved` (a chain's `result` replayed moved) the result's, to the
/// slab the identities allow and the rounding where the move took them (`reach`).
fn expectSameMeasures(result: *const Body, moved: *const Body, reach: f64, diag: *Diagnostics) !void {
    const m = try mass.mass(result, .{}, diag);
    const mm = try mass.mass(moved, .{}, diag);
    const close = IDENTITY_CLOSE * @max(m.volume, 1) + result.tol.xsect * m.area + MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * reach * @max(m.area, 1);
    errdefer std.debug.print("moved: area {d}, volume {d}; the chain's: area {d}, volume {d}\n", .{ mm.area, mm.volume, m.area, m.volume });
    try testing.expectApproxEqAbs(m.area, mm.area, close);
    try testing.expectApproxEqAbs(m.volume, mm.volume, close);
}

/// The chain again with its first solid and every other operand mirrored in x = 0: a
/// mirror rounds nothing, so every step the chain made is made again (sound, its report
/// fitting), with the chain's counts and shells, each vertex the mirror of one of the
/// chain's (`expectMirroredPoints`), and the result's area and volume the chain's
/// (`expectSameMeasures`, the slab the identities allow). Unlike a rigid move's replay
/// (`expectMovedWhole`), a refusal is a find: no distance moved, so none crossed the
/// tolerance (D27). By area and volume alone a tie the chain's order broke was invisible:
/// a union kept a vertex 0.11 along an edge from where it kept it mirrored, and another
/// kept a vertex more (the replays of dj and fn under the sweep of ties, 2026-11-30).
pub fn expectMirrored(first: *const Body, steps: []const Step, result: *const Body, reach: f64, diag: *Diagnostics) !void {
    var mirrored = (try mirroredChain(first, steps, diag)) orelse return;
    defer mirrored.deinit();
    errdefer std.debug.print("mirrored: {any}, shells {any}; the chain's: {any}, shells {any}\n", .{ mirrored.counts(), tests.shellKinds(&mirrored), result.counts(), tests.shellKinds(result) });
    try testing.expectEqual(result.counts(), mirrored.counts());
    try testing.expectEqual(tests.shellKinds(result), tests.shellKinds(&mirrored));
    try expectMirroredPoints(result, &mirrored);
    try expectSameMeasures(result, &mirrored, reach, diag);
}

/// Each vertex of `result` the mirror of a vertex of `mirrored` (the same counts), to
/// `MIRROR_SAME_POINT`.
fn expectMirroredPoints(result: *const Body, mirrored: *const Body) !void {
    const back = Affine.mirror(MIRROR_NORMAL);
    for (result.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const p = result.point(.of(i));
        const nearest = for (mirrored.vertices.items, 0..) |w, j| {
            if (!w.tombstone and vec.distance(p, back.point(mirrored.point(.of(j)))) <= MIRROR_SAME_POINT * @max(1, vec.length(p))) break true;
        } else false;
        if (nearest) continue;
        std.debug.print("mirrored: no vertex at the mirror of the chain's vertex {d} at {any}\n", .{ i, p });
        return error.MirroredVertexMoved;
    }
}

/// The chain's step after `steps` refused (`other`, `op`), mirrored as `expectMirrored`
/// has it: refused again, the steps before it made.
pub fn expectMirroredRefused(first: *const Body, steps: []const Step, other: *const Body, op: Op, diag: *Diagnostics) !void {
    var mirrored = (try mirroredChain(first, steps, diag)) orelse return;
    defer mirrored.deinit();
    var other_mirrored = (try mirroredOperand(other, diag)) orelse return;
    defer other_mirrored.deinit();
    var made = pipeline.boolean(talloc.allocator(), &mirrored, &other_mirrored, op, .{}, diag, null) catch |err| return clean(err);
    made.deinit();
    std.debug.print("mirrored: the {s} the chain refused was made\n", .{@tagName(op)});
    return error.MirrorMade;
}

/// The operands of a step the other way round where `expectStep` did not take them (a later
/// operation of the step refused): B op A made, with the counts and shells of A op B
/// (`forward`), or refused alike when `forward` is null. The union or the intersection only.
/// Made one way round and refused the other is a find, as in `expectSwapped`: the paves
/// decide pairs, not orders; the code a refusal names may differ.
pub fn expectSwappedAlike(a: *const Body, b: *const Body, op: Op, forward: ?*const Body, diag: *Diagnostics) !void {
    std.debug.assert(op != .difference);
    var swapped = pipeline.boolean(talloc.allocator(), b, a, op, .{}, diag, null) catch |err| {
        try clean(err);
        if (forward == null) return;
        std.debug.print("{s} the other way round refused ({any}), made forward\n", .{ @tagName(op), diag.first() });
        return error.SwapRefused;
    };
    defer swapped.deinit();
    const made = forward orelse {
        std.debug.print("{s} the other way round made, refused forward\n", .{@tagName(op)});
        return error.SwapMade;
    };
    errdefer std.debug.print("{s} the other way round: {any}, shells {any}; forward {any}, shells {any}\n", .{ @tagName(op), swapped.counts(), tests.shellKinds(&swapped), made.counts(), tests.shellKinds(made) });
    try testing.expectEqual(made.counts(), swapped.counts());
    try testing.expectEqual(tests.shellKinds(made), tests.shellKinds(&swapped));
}

/// A step stopped at a refusal (`refused`, after `made`, the results of the operations
/// before it in `OPS`' order), before `expectStep` took the operands the other way round:
/// the union and the intersection among them made, or refused, alike either way round
/// (`expectSwappedAlike`).
pub fn expectSwappedUntilRefused(a: *const Body, b: *const Body, made: []const Body, refused: Op, diag: *Diagnostics) !void {
    for (made, OPS[0..made.len]) |*result, op| {
        if (op != .difference) try expectSwappedAlike(a, b, op, result, diag);
    }
    if (refused != .difference) try expectSwappedAlike(a, b, refused, null, diag);
}

/// `first` mirrored through `steps`, each step made and sound; null when the mirror of an
/// operand is refused (a size the checker refuses either way, cleanly).
fn mirroredChain(first: *const Body, steps: []const Step, diag: *Diagnostics) !?Body {
    var mirrored = (try mirroredOperand(first, diag)) orelse return null;
    errdefer mirrored.deinit();
    for (steps, 0..) |step, i| {
        var other = (try mirroredOperand(&step.other, diag)) orelse {
            mirrored.deinit();
            return null;
        };
        defer other.deinit();
        var report = pipeline.Report.init(talloc.allocator());
        defer report.deinit();
        errdefer std.debug.print("mirrored: step {d}, the {s}: {any}\n", .{ i, @tagName(step.op), diag.first() });
        var next = try pipeline.boolean(talloc.allocator(), &mirrored, &other, step.op, .{}, diag, &report);
        defer next.deinit();
        try expectReplayed(&next, diag);
        try tests.expectReportFits(&report, &mirrored, &other, &next, step.op);
        std.mem.swap(Body, &mirrored, &next);
    }
    return mirrored;
}

fn mirroredOperand(body: *const Body, diag: *Diagnostics) !?Body {
    return transform.transform(talloc.allocator(), body, &Affine.mirror(MIRROR_NORMAL), .{}, diag) catch |err| {
        try clean(err);
        return null;
    };
}

/// The step of `a` and `b` again with both scaled by `scale` about the origin (one of
/// `test_moves.SCALES`: a power of two, the tolerance scaled with them by `transform`): it
/// rounds nothing, and every distance the kernel compares scales with the tolerance, so the
/// step ends as it did (`made`, the results of the operations of `OPS` made in its order,
/// then the one refused with the code `refused`, if any): each operation made again, its
/// result the one made scaled bit for bit (`expectScaledBack`), and the one refused refused
/// with the same code. A difference, a refusal included, is a find: a decision resting on
/// an absolute constant instead of the tolerance.
pub fn expectScaled(a: *const Body, b: *const Body, made: []const Body, refused: ?diagnostics.Code, scale: f64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const move = Affine.scaleBy(@splat(scale));
    var scaled_a = try scaledOperand(a, &move, scale, &diag);
    defer scaled_a.deinit();
    var scaled_b = try scaledOperand(b, &move, scale, &diag);
    defer scaled_b.deinit();
    for (OPS[0 .. made.len + @intFromBool(refused != null)], 0..) |op, k| {
        var result = pipeline.boolean(talloc.allocator(), &scaled_a, &scaled_b, op, .{}, &diag, null) catch |err| {
            if (err == error.OutOfMemory) return err;
            const code = if (diag.first()) |f| f.code else .unclassified;
            if (k == made.len and code == refused.?) return;
            if (k < made.len) {
                std.debug.print("scaled by {e}: the {t} refused ({t}: {any}), made in place\n", .{ scale, op, err, diag.first() });
                return error.ScaledRefused;
            }
            std.debug.print("scaled by {e}: the {t} refused {t}, in place {t}\n", .{ scale, op, code, refused.? });
            return error.ScaledRefusedOtherwise;
        };
        defer result.deinit();
        if (k == made.len) {
            std.debug.print("scaled by {e}: the {t} made, refused {t} in place\n", .{ scale, op, refused.? });
            return error.ScaledMade;
        }
        errdefer std.debug.print("scaled by {e}: the {t}\n", .{ scale, op });
        try expectScaledBack(&made[k], &result, scale);
    }
}

/// `body` scaled by `move` (`scale`), which rounds nothing: refused, it is a find.
fn scaledOperand(body: *const Body, move: *const Affine, scale: f64, diag: *Diagnostics) !Body {
    return transform.transform(talloc.allocator(), body, move, .{}, diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        std.debug.print("scaled by {e}: an operand refused ({t}: {any})\n", .{ scale, err, diag.first() });
        return error.ScaledOperandRefused;
    };
}

/// `scaled`, a result made from operands scaled by `scale` (a power of two), `result`
/// scaled bit for bit: every entity at its index with the same references, flags and tags;
/// every point, gap, line's edge range and face box `result`'s times `scale` exactly (a product by a power of
/// two is exact; `==`, so a zero's sign is not read); the tolerance, the area and the volume
/// likewise.
pub fn expectScaledBack(result: *const Body, scaled: *const Body, scale: f64) !void {
    errdefer std.debug.print("scaled: {any}, shells {any}; in place: {any}, shells {any}\n", .{ scaled.counts(), tests.shellKinds(scaled), result.counts(), tests.shellKinds(result) });
    try testing.expectEqual(result.counts(), scaled.counts());
    try testing.expectEqual(result.tol.scaled(scale), scaled.tol);
    try testing.expectEqual(result.kind, scaled.kind);
    try testing.expectEqual(result.first_shell, scaled.first_shell);
    const g = &result.geometry;
    const sg = &scaled.geometry;
    try testing.expectEqual(g.points.items.len, sg.points.items.len);
    for (g.points.items, sg.points.items, 0..) |p, q, i| {
        if (std.meta.eql(vec.scale(p, scale), q)) continue;
        std.debug.print("scaled: point {d} at {any}, in place {any} scaled {any}\n", .{ i, q, p, vec.scale(p, scale) });
        return error.ScaledPointMoved;
    }
    try expectEntities(types.Vertex, result.vertices.items, scaled.vertices.items, scale);
    try expectEntities(types.Edge, result.edges.items, scaled.edges.items, scale);
    try expectEntities(types.Coedge, result.coedges.items, scaled.coedges.items, scale);
    try expectEntities(types.Loop, result.loops.items, scaled.loops.items, scale);
    try expectEntities(types.Face, result.faces.items, scaled.faces.items, scale);
    try expectEntities(types.Shell, result.shells.items, scaled.shells.items, scale);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const m = try mass.mass(result, .{}, &diag);
    const ms = try mass.mass(scaled, .{}, &diag);
    errdefer std.debug.print("scaled: area {e}, volume {e}; in place scaled: area {e}, volume {e}\n", .{ ms.area, ms.volume, m.area * scale * scale, m.volume * scale * scale * scale });
    try testing.expectEqual(m.area * scale * scale, ms.area);
    try testing.expectEqual(m.volume * scale * scale * scale, ms.volume);
}

/// The entities of one table, `scaled`'s each `result`'s at its index: its lengths (a gap,
/// an edge's distance off its faces, what a vertex was computed at, a line's edge range, a face's
/// box) times `scale`, every other field equal.
fn expectEntities(comptime T: type, result: []const T, scaled: []const T, scale: f64) !void {
    try testing.expectEqual(result.len, scaled.len);
    for (result, scaled, 0..) |r, s, i| {
        var back = r;
        if (@hasField(T, "gap")) back.gap = r.gap * scale;
        if (@hasField(T, "off_face")) back.off_face = r.off_face * scale;
        if (@hasField(T, "computed_at")) back.computed_at = r.computed_at * scale;
        // A line's parameter is a length (its direction a unit one); an arc's an angle
        if (T == types.Edge and r.curve.kind == .line) {
            back.t0 = r.t0 * scale;
            back.t1 = r.t1 * scale;
        }
        if (@hasField(T, "uv_box") and !r.uv_box.isEmpty()) {
            back.uv_box.min = vec.scale2(r.uv_box.min, scale);
            back.uv_box.max = vec.scale2(r.uv_box.max, scale);
        }
        if (std.meta.eql(back, s)) continue;
        std.debug.print("scaled: {s} {d} is {any}, in place {any} scaled {any}\n", .{ @typeName(T), i, s, r, back });
        return error.ScaledEntityDiffers;
    }
}

/// The step of `a` and `b` again with both renumbered (`test_renumber.renumbered`, by
/// `seed` and the next seed): the same operands stored in another order, so the step ends
/// as it did (`made`, the results of the operations of `OPS` made in its order, then the one
/// refused with the code `refused`, if any): each operation made again, its result the one
/// made up to renumbering (`expectRenumberedAlike`), and the one refused refused with the
/// same code. A difference is a find: a decision resting on the order the operands store
/// their entities in (springrep's `edges_meetings_are_placed_whatever_order_they_were_found_in`).
/// By each of `RENUMBER_SEEDS` seeds, `seed` the first.
pub fn expectRenumbered(a: *const Body, b: *const Body, made: []const Body, refused: ?diagnostics.Code, seed: u64) !void {
    for (0..RENUMBER_SEEDS) |k| try expectRenumberedBy(a, b, made, refused, renumberSeed(seed, k));
}

/// The `k`-th seed the renumbered move takes from `seed`: `seed` itself first, then seeds
/// drawn from it (`RENUMBER_SEEDS`), far from `seed` and its neighbours, which a step's two
/// operands and a chain's solids take.
fn renumberSeed(seed: u64, k: usize) u64 {
    if (k == 0) return seed;
    return std.hash.Wyhash.hash(k, std.mem.asBytes(&seed));
}

/// `expectRenumbered` by one seed.
fn expectRenumberedBy(a: *const Body, b: *const Body, made: []const Body, refused: ?diagnostics.Code, seed: u64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var renumbered_a = try test_renumber.renumberedChecked(a, seed, .geometric);
    defer renumbered_a.deinit();
    var renumbered_b = try test_renumber.renumberedChecked(b, seed +% 1, .geometric);
    defer renumbered_b.deinit();
    for (OPS[0 .. made.len + @intFromBool(refused != null)], 0..) |op, k| {
        var result = pipeline.boolean(talloc.allocator(), &renumbered_a, &renumbered_b, op, .{}, &diag, null) catch |err| {
            if (err == error.OutOfMemory) return err;
            const code = if (diag.first()) |f| f.code else .unclassified;
            if (k == made.len and code == refused.?) return;
            if (k < made.len) {
                std.debug.print("renumbered by seed {d}: the {t} refused ({t}: {any}), made as stored\n", .{ seed, op, err, diag.first() });
                return error.RenumberedRefused;
            }
            std.debug.print("renumbered by seed {d}: the {t} refused {t}, as stored {t}\n", .{ seed, op, code, refused.? });
            return error.RenumberedRefusedOtherwise;
        };
        defer result.deinit();
        if (k == made.len) {
            std.debug.print("renumbered by seed {d}: the {t} made, refused {t} as stored\n", .{ seed, op, refused.? });
            return error.RenumberedMade;
        }
        errdefer std.debug.print("renumbered by seed {d}: the {t}\n", .{ seed, op });
        try expectReplayed(&result, &diag);
        try expectRenumberedAlike(&made[k], &result, &diag);
    }
}

/// The chain again with its first solid and every other operand renumbered
/// (`test_renumber.renumbered`, by `seed` and the seeds after it): every step made again
/// and sound, the result the chain's up to renumbering (`expectRenumberedAlike`). A step
/// refused is a find, as a mirrored chain's is (`expectMirrored`): nothing moved. By each
/// of `RENUMBER_SEEDS` seeds, `seed` the first.
pub fn expectRenumberedChain(first: *const Body, steps: []const Step, result: *const Body, seed: u64, diag: *Diagnostics) !void {
    for (0..RENUMBER_SEEDS) |k| try expectRenumberedChainBy(first, steps, result, renumberSeed(seed, k), diag);
}

/// `expectRenumberedChain` by one seed.
fn expectRenumberedChainBy(first: *const Body, steps: []const Step, result: *const Body, seed: u64, diag: *Diagnostics) !void {
    var current = try test_renumber.renumberedChecked(first, seed, .geometric);
    defer current.deinit();
    for (steps, 1..) |step, i| {
        var other = try test_renumber.renumberedChecked(&step.other, seed +% i, .geometric);
        defer other.deinit();
        errdefer std.debug.print("renumbered by seed {d}: step {d}, the {s}: {any}\n", .{ seed, i - 1, @tagName(step.op), diag.first() });
        var next = try pipeline.boolean(talloc.allocator(), &current, &other, step.op, .{}, diag, null);
        defer next.deinit();
        try expectReplayed(&next, diag);
        std.mem.swap(Body, &current, &next);
    }
    errdefer std.debug.print("renumbered by seed {d}\n", .{seed});
    try expectRenumberedAlike(result, &current, diag);
}

/// `renumbered`, a result made from renumbered operands, `result` up to renumbering: the
/// same counts and shells, each vertex of either within `MIRROR_SAME_POINT` of one of the
/// other's (an order may round a point otherwise, never move it: a vertex placed by a
/// choice the order made lies a tolerance off), and the area and the volume to their
/// rounding (`MOVE_ROUNDING_ULPS` of the result's reach times its area).
pub fn expectRenumberedAlike(result: *const Body, renumbered: *const Body, diag: *Diagnostics) !void {
    errdefer std.debug.print("renumbered: {any}, shells {any}; as stored: {any}, shells {any}\n", .{ renumbered.counts(), tests.shellKinds(renumbered), result.counts(), tests.shellKinds(result) });
    try testing.expectEqual(result.counts(), renumbered.counts());
    try testing.expectEqual(tests.shellKinds(result), tests.shellKinds(renumbered));
    try expectPointsNear(result, renumbered, "renumbered: no vertex near the vertex as stored");
    try expectPointsNear(renumbered, result, "as stored: no vertex near the renumbered vertex");
    const m = try mass.mass(result, .{}, diag);
    const mr = try mass.mass(renumbered, .{}, diag);
    var reach: f64 = 1;
    for (result.vertices.items, 0..) |v, i| if (!v.tombstone) {
        reach = @max(reach, vec.length(result.point(.of(i))));
    };
    const close = MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * reach * @max(m.area, 1);
    errdefer std.debug.print("renumbered: area {d}, volume {d}; as stored: area {d}, volume {d}; within {e}\n", .{ mr.area, mr.volume, m.area, m.volume, close });
    try testing.expectApproxEqAbs(m.area, mr.area, close);
    try testing.expectApproxEqAbs(m.volume, mr.volume, close);
}

/// Each live vertex of `body` within `MIRROR_SAME_POINT` (relative past 1) of one of
/// `other`'s.
fn expectPointsNear(body: *const Body, other: *const Body, comptime missing: []const u8) !void {
    for (body.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const p = body.point(.of(i));
        var nearest: ?Vec3 = null;
        for (other.vertices.items, 0..) |w, j| {
            if (w.tombstone) continue;
            const q = other.point(.of(j));
            if (nearest == null or vec.distance(p, q) < vec.distance(p, nearest.?)) nearest = q;
        }
        if (nearest != null and vec.distance(p, nearest.?) <= MIRROR_SAME_POINT * @max(1, vec.length(p))) continue;
        std.debug.print(missing ++ " {d} at {any}; the nearest at {any}, {e} away\n", .{ i, p, nearest, if (nearest) |q| vec.distance(p, q) else std.math.inf(f64) });
        return error.RenumberedVertexMoved;
    }
}

// --- 2D: the reordered move (test_reorder.zig) ---

/// A 2D operation on sheets that the reordered move replays (`expectReordered`).
pub const SheetOp = union(enum) {
    boolean: sketch_boolean.Op,
    offset: struct { delta: f64, join: sketch_offset.Join, limit: f64 },
    hull,

    /// The operation on `sheets` (an offset's one sheet), as a new sheet.
    fn run(self: SheetOp, sheets: []const *const Body, diag: *Diagnostics) diagnostics.Error!Body {
        return switch (self) {
            .boolean => |op| sketch_boolean.boolean(talloc.allocator(), sheets, op, .{}, diag),
            .offset => |o| sketch_offset.offset(talloc.allocator(), sheets[0], o.delta, o.join, o.limit, .{}, diag),
            .hull => sketch_hull.hull(talloc.allocator(), sheets, .{}, diag),
        };
    }

    /// Whether the sheets' order is the operation's to read: a difference's first is
    /// what the others are taken from.
    fn firstFixed(self: SheetOp) bool {
        return self == .boolean and self.boolean == .difference;
    }
};

/// A step of a sketch chain for `expectReorderedChain`: its operation, and its other sheet
/// (a boolean's second operand; null for an offset and a hull).
pub const SheetChainStep = struct { op: SheetOp, other: ?*const Body = null };

/// Whether the case reordered by `seed` is one of `REORDERED_LEFT_OUT`.
pub fn reorderedLeftOut(seed: u64) bool {
    return std.mem.indexOfScalar(u64, &REORDERED_LEFT_OUT, seed) != null;
}

/// How a reordered move ended (`result`): as it is, or, with `REORDERED_COLLECT`, a find
/// printed with its seed and the run going on, so one run lists every find.
fn reorderedFind(seed: u64, result: anyerror!void) !void {
    result catch |err| {
        if (!REORDERED_COLLECT or err == error.OutOfMemory) return err;
        std.debug.print("reordered find: seed {d}: {t}\n", .{ seed, err });
    };
}

/// The operation `op` on `sheets` again with them reordered (`test_reorder`: the sheets
/// in a seeded order where `op` reads none, each sheet's faces, holes and loops' starts
/// shuffled and its entities stored in a shuffled order), by `seed`: the same drawing
/// given in another order, so it ends as it did (`made`, or refused with the code
/// `refused`): refused with the same code, or made with the result `made` up to
/// renumbering (`expectSheetsAlike`). A difference is a find: a decision resting on the
/// order the inputs are given in.
pub fn expectReordered(sheets: []const *const Body, op: SheetOp, made: ?*const Body, refused: ?diagnostics.Code, seed: u64) !void {
    if (reorderedLeftOut(seed)) return;
    return reorderedFind(seed, reorderedStep(sheets, op, made, refused, seed));
}

fn reorderedStep(sheets: []const *const Body, op: SheetOp, made: ?*const Body, refused: ?diagnostics.Code, seed: u64) !void {
    const allocator = talloc.allocator();
    const from = try test_reorder.inputOrder(allocator, sheets.len, op.firstFixed(), seed);
    defer allocator.free(from);
    const copies = try allocator.alloc(Body, sheets.len);
    defer allocator.free(copies);
    var copied: usize = 0;
    defer for (copies[0..copied]) |*c| c.deinit();
    const given = try allocator.alloc(*const Body, sheets.len);
    defer allocator.free(given);
    for (from, copies, given, 0..) |k, *copy, *g, i| {
        copy.* = try test_renumber.renumberedChecked(sheets[k], seed +% i +% 1, .geometric);
        copied += 1;
        g.* = copy;
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var result = op.run(given, &diag) catch |err| return expectRefusedAlike(err, &diag, made != null, refused, seed, @tagName(op));
    defer result.deinit();
    errdefer std.debug.print("reordered by seed {d} (the sheets in the order {any}): the {s}\n", .{ seed, from, @tagName(op) });
    try expectReorderedMade(made != null, refused, seed, @tagName(op));
    try expectSheetsAlike(made.?, &result, &diag);
}

/// How `op` on `sheets` ended (`ended`: its result, or its refusal, its finding in `diag`
/// from `mark` on), again with the sheets reordered (`expectReordered`), seeded by the
/// sheets' points and the operation (`reorderSeed`).
pub fn expectReorderedEnded(sheets: []const *const Body, op: SheetOp, ended: *const diagnostics.Error!Body, diag: *const Diagnostics, mark: usize) !void {
    const seed = reorderSeed(sheets, op);
    if (ended.*) |made| return expectReordered(sheets, op, &made, null, seed) else |err| {
        if (err == error.OutOfMemory) return err;
        return expectReordered(sheets, op, null, failureSince(diag, mark), seed);
    }
}

/// The seed of `op` on `sheets` for the reordered move: their points' bits and the
/// operation's name (`test_reorder.bodiesSeed`), no draw of its own.
pub fn reorderSeed(sheets: []const *const Body, op: SheetOp) u64 {
    const sub: []const u8 = switch (op) {
        .boolean => |b| @tagName(b),
        else => "",
    };
    return test_reorder.bodiesSeed(sheets, std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, @tagName(op)), sub));
}

/// The code of the first failure `diag` holds from `mark` on; `unclassified` for none.
pub fn failureSince(diag: *const Diagnostics, mark: usize) diagnostics.Code {
    for (diag.findings.items[mark..]) |f| if (f.severity == .failure) return f.code;
    return .unclassified;
}

/// Outlines (`primitives.outlines`, the even-odd fill of closed rings) again with the
/// rings reordered (`test_reorder.rings`: in a seeded order, each started at a seeded
/// edge, some run the other way, which the fill does not read), by `seed`: ending as they
/// did, as `expectReordered` says.
pub fn expectReorderedOutlines(tol: tolerance.Tolerance, rings: []const []const primitives.OutlineEdge, made: ?*const Body, refused: ?diagnostics.Code, seed: u64) !void {
    if (reorderedLeftOut(seed)) return;
    return reorderedFind(seed, reorderedOutlines(tol, rings, made, refused, seed));
}

fn reorderedOutlines(tol: tolerance.Tolerance, rings: []const []const primitives.OutlineEdge, made: ?*const Body, refused: ?diagnostics.Code, seed: u64) !void {
    const allocator = talloc.allocator();
    const r = try test_reorder.rings(allocator, rings, true, seed);
    defer r.deinit(allocator);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var result = primitives.outlines(allocator, tol, r.rings, &diag) catch |err| return expectRefusedAlike(err, &diag, made != null, refused, seed, "outlines");
    defer result.deinit();
    errdefer std.debug.print("reordered by seed {d}: the outlines\n", .{seed});
    try expectReorderedMade(made != null, refused, seed, "outlines");
    try expectSheetsAlike(made.?, &result, &diag);
}

/// A refusal of the reordered operation (`err`, its finding in `diag`) against how it
/// ended as given: refused with the same code, or a find.
fn expectRefusedAlike(err: anyerror, diag: *const Diagnostics, made: bool, refused: ?diagnostics.Code, seed: u64, what: []const u8) !void {
    if (err == error.OutOfMemory) return err;
    const code = if (diag.first()) |f| f.code else .unclassified;
    if (made) {
        std.debug.print("reordered by seed {d}: the {s} refused ({t}: {any}), made as given\n", .{ seed, what, err, diag.first() });
        return error.ReorderedRefused;
    }
    if (code == refused.?) return;
    std.debug.print("reordered by seed {d}: the {s} refused {t} ({any}), as given {t}\n", .{ seed, what, code, diag.first(), refused.? });
    return error.ReorderedRefusedOtherwise;
}

/// The reordered operation made: a find where it was refused as given.
fn expectReorderedMade(made: bool, refused: ?diagnostics.Code, seed: u64, what: []const u8) !void {
    if (made) return;
    std.debug.print("reordered by seed {d}: the {s} made, refused {t} as given\n", .{ seed, what, refused.? });
    return error.ReorderedMade;
}

/// The sketch chain again with its first sheet and every other sheet reordered
/// (`test_reorder.sheet`, by `seed` and the seeds after it), a union's and an
/// intersection's two sheets in a seeded order: every step made again, the result the
/// chain's up to renumbering (`expectSheetsAlike`). A step refused is a find: nothing
/// moved.
pub fn expectReorderedChain(first: *const Body, steps: []const SheetChainStep, result: *const Body, seed: u64) !void {
    if (reorderedLeftOut(seed)) return;
    return reorderedFind(seed, reorderedChain(first, steps, result, seed));
}

fn reorderedChain(first: *const Body, steps: []const SheetChainStep, result: *const Body, seed: u64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var current = try test_renumber.renumberedChecked(first, seed, .geometric);
    defer current.deinit();
    for (steps, 1..) |step, i| {
        const step_seed = seed +% i;
        var other: ?Body = if (step.other) |o| try test_renumber.renumberedChecked(o, step_seed, .geometric) else null;
        defer if (other) |*o| o.deinit();
        var pair: [2]*const Body = .{ &current, undefined };
        var given: []const *const Body = pair[0..1];
        if (other) |*o| {
            const from = try test_reorder.inputOrder(talloc.allocator(), 2, step.op.firstFixed(), step_seed);
            defer talloc.allocator().free(from);
            const both = [2]*const Body{ &current, o };
            pair = .{ both[from[0]], both[from[1]] };
            given = &pair;
        }
        errdefer std.debug.print("reordered by seed {d}: step {d}, the {s}: {any}\n", .{ seed, i - 1, @tagName(step.op), diag.first() });
        var next = try step.op.run(given, &diag);
        defer next.deinit();
        std.mem.swap(Body, &current, &next);
    }
    errdefer std.debug.print("reordered by seed {d}: the chain\n", .{seed});
    try expectSheetsAlike(result, &current, &diag);
}

/// `reordered`, a sheet made from reordered inputs, `made` up to renumbering: the checker
/// and the sheet rule (sketch/overlap.zig) end on both alike, the same counts, each vertex
/// of either within `MIRROR_SAME_POINT` of one of the other's (an order may round a point
/// otherwise, never move it), and the area to its rounding (`MOVE_ROUNDING_ULPS` of the
/// sheet's reach times its area).
pub fn expectSheetsAlike(made: *const Body, reordered: *const Body, diag: *Diagnostics) !void {
    errdefer std.debug.print("reordered: {any}; as given: {any}\n", .{ reordered.counts(), made.counts() });
    try testing.expectEqual(try checkerCode(made), try checkerCode(reordered));
    try testing.expectEqual(try sheetRuleCode(made), try sheetRuleCode(reordered));
    try testing.expectEqual(made.counts(), reordered.counts());
    try expectPointsNear(made, reordered, "reordered: no vertex near the vertex as given");
    try expectPointsNear(reordered, made, "as given: no vertex near the reordered vertex");
    if (made.isEmpty()) return;
    const a = (try mass.mass(made, .{}, diag)).area;
    const ar = (try mass.mass(reordered, .{}, diag)).area;
    var reach: f64 = 1;
    for (made.vertices.items, 0..) |v, i| if (!v.tombstone) {
        reach = @max(reach, vec.length(made.point(.of(i))));
    };
    const close = MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * reach * @max(a, 1);
    errdefer std.debug.print("reordered: area {d}; as given: area {d}; within {e}\n", .{ ar, a, close });
    try testing.expectApproxEqAbs(a, ar, close);
}

/// The checker's first finding's code on `body`, or null where it passes.
fn checkerCode(body: *const Body) !?diagnostics.Code {
    var report = try check.run(talloc.allocator(), body, .global);
    defer report.deinit(talloc.allocator());
    return if (report.first()) |f| f.code else null;
}

/// The sheet rule's refusal code on `sheet` (sketch/overlap.zig), or null where it passes.
fn sheetRuleCode(sheet: *const Body) !?diagnostics.Code {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    sketch_overlap.check(talloc.allocator(), sheet, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        return if (diag.first()) |f| f.code else .unclassified;
    };
    return null;
}

/// The overlay `o`, run, again with its inputs reordered (`test_reorder.inputs`: the
/// inputs in a seeded order, each input's rings in a seeded order and each started at a
/// seeded edge, a whole circle split the other way), seeded by its inputs
/// (`test_reorder.edgesSeed`): made again, the same map up to renumbering
/// (`expectOverlaysAlike`).
pub fn expectReorderedOverlay(o: *const Overlay) !void {
    const allocator = talloc.allocator();
    var given = try overlayInputs(o);
    defer given.deinit(allocator);
    try expectReorderedArrangement(o.tol, o.source_size, given.inputs, o, null, test_reorder.edgesSeed(given.inputs, OVERLAY_SEED_TAG));
}

/// An overlay's inputs as it was given them, owning their lists.
pub const OverlayInputs = struct {
    edges: []InputEdge,
    inputs: [][]const InputEdge,

    pub fn deinit(self: OverlayInputs, allocator: std.mem.Allocator) void {
        allocator.free(self.edges);
        allocator.free(self.inputs);
    }
};

/// The edges `o` was given, by input, each input's in the order given.
pub fn overlayInputs(o: *const Overlay) !OverlayInputs {
    const allocator = talloc.allocator();
    const edges = try allocator.alloc(InputEdge, o.added.items.len);
    errdefer allocator.free(edges);
    const inputs = try allocator.alloc([]const InputEdge, o.inputs);
    var at: usize = 0;
    for (inputs, 0..) |*input, k| {
        const start = at;
        for (o.added.items) |added| if (added.input == k) {
            edges[at] = added.edge;
            at += 1;
        };
        input.* = edges[start..at];
    }
    return .{ .edges = edges, .inputs = inputs };
}

/// The overlay of `inputs` (at `tol`, from coordinates of `source_size`) again with them
/// reordered (`test_reorder.inputs`), by `seed`: ending as it did, `made` (run) or
/// refused with the error `refused`: refused alike, or made the same map up to
/// renumbering (`expectOverlaysAlike`).
pub fn expectReorderedArrangement(tol: tolerance.Tolerance, source_size: f64, inputs: []const []const InputEdge, made: ?*const Overlay, refused: ?anyerror, seed: u64) !void {
    if (reorderedLeftOut(seed)) return;
    return reorderedFind(seed, reorderedArrangement(tol, source_size, inputs, made, refused, seed));
}

fn reorderedArrangement(tol: tolerance.Tolerance, source_size: f64, inputs: []const []const InputEdge, made: ?*const Overlay, refused: ?anyerror, seed: u64) !void {
    const allocator = talloc.allocator();
    const r = try test_reorder.inputs(allocator, inputs, seed);
    defer r.deinit(allocator);
    var o = Overlay.init(allocator, tol);
    defer o.deinit();
    o.source_size = source_size;
    for (r.inputs) |input| {
        _ = try o.addInput();
        for (input) |e| try o.addEdge(e);
    }
    o.run() catch |err| {
        if (err == error.OutOfMemory) return err;
        if (made != null) {
            std.debug.print("reordered by seed {d} (the inputs in the order {any}): the overlay refused {t}, made as given\n", .{ seed, r.from, err });
            return error.ReorderedRefused;
        }
        if (err == refused.?) return;
        std.debug.print("reordered by seed {d} (the inputs in the order {any}): the overlay refused {t}, as given {t}\n", .{ seed, r.from, err, refused.? });
        return error.ReorderedRefusedOtherwise;
    };
    errdefer std.debug.print("reordered by seed {d}: the inputs in the order {any}\n", .{ seed, r.from });
    if (made == null) {
        std.debug.print("reordered by seed {d}: the overlay made, refused {t} as given\n", .{ seed, refused.? });
        return error.ReorderedMade;
    }
    try expectOverlaysAlike(made.?, &o, r.from, r.resplit);
}

/// `reordered`, the overlay of `made`'s inputs reordered (its input j is `made`'s input
/// `from[j]`), `made` up to renumbering: as many vertices with edges, edges and faces,
/// each such vertex within `MIRROR_SAME_POINT` of one of the other's (but for the smooth
/// ones where a circle was split the other way, `resplit`: they lie where the split puts
/// them), and the faces' labels (each face's windings, by `made`'s inputs) the same
/// multiset, the faces of each label as large together to their rounding.
pub fn expectOverlaysAlike(made: *const Overlay, reordered: *const Overlay, from: []const u32, resplit: bool) !void {
    const allocator = talloc.allocator();
    const vm = try overlayVertices(made, resplit);
    defer allocator.free(vm);
    const vr = try overlayVertices(reordered, resplit);
    defer allocator.free(vr);
    errdefer std.debug.print("reordered: {d} vertices, {d} edges, {d} faces; as given: {d}, {d}, {d}{s}\n", .{ vr.len, reordered.edges.items.len, reordered.faces.items.len, vm.len, made.edges.items.len, made.faces.items.len, if (resplit) " (a circle split the other way, its smooth vertices left out)" else "" });
    try testing.expectEqual(vm.len, vr.len);
    try testing.expectEqual(made.edges.items.len, reordered.edges.items.len);
    try testing.expectEqual(made.faces.items.len, reordered.faces.items.len);
    try expectPoints2Near(vm, vr, "reordered: no vertex near the vertex as given");
    try expectPoints2Near(vr, vm, "as given: no vertex near the reordered vertex");
    // Each face's labels in `made`'s inputs: input k of `made` is input `to[k]` reordered
    const to = try allocator.alloc(u32, from.len);
    defer allocator.free(to);
    for (from, 0..) |k, j| to[k] = @intCast(j);
    const lm = try labelled(made, null);
    defer freeLabelled(lm);
    const lr = try labelled(reordered, to);
    defer freeLabelled(lr);
    var reach: f64 = 1;
    for (vm) |p| reach = @max(reach, vec.length2(p));
    var i: usize = 0;
    while (i < lm.len) {
        var j = i;
        var am: f64 = 0;
        var ar: f64 = 0;
        while (j < lm.len and std.mem.eql(i32, lm[j].labels, lm[i].labels)) : (j += 1) {
            errdefer std.debug.print("a face labelled {any} as given, {any} reordered\n", .{ lm[j].labels, lr[j].labels });
            try testing.expectEqualSlices(i32, lm[j].labels, lr[j].labels);
            am += lm[j].area;
            ar += lr[j].area;
        }
        const close = MOVE_ROUNDING_ULPS * std.math.floatEps(f64) * reach * @max(@abs(am), 1);
        errdefer std.debug.print("the faces labelled {any}: area {d} as given, {d} reordered, within {e}\n", .{ lm[i].labels, am, ar, close });
        try testing.expectApproxEqAbs(am, ar, close);
        i = j;
    }
}

/// The points of `o`'s vertices that edges end at, but its smooth ones when `plain`; the
/// caller frees them.
fn overlayVertices(o: *const Overlay, plain: bool) ![]Vec2 {
    const allocator = talloc.allocator();
    const used = try allocator.alloc(bool, o.points.items.len);
    defer allocator.free(used);
    @memset(used, false);
    for (o.edges.items) |e| {
        used[e.a] = true;
        used[e.b] = true;
    }
    var out: std.ArrayList(Vec2) = .empty;
    errdefer out.deinit(allocator);
    for (used, o.joints.items, 0..) |u, joint, v| {
        if (u and !(plain and joint == .smooth)) try out.append(allocator, o.point(@intCast(v)));
    }
    return out.toOwnedSlice(allocator);
}

/// Each of `points` within `MIRROR_SAME_POINT` (relative past 1) of one of `other`.
fn expectPoints2Near(points: []const Vec2, other: []const Vec2, comptime missing: []const u8) !void {
    for (points, 0..) |p, i| {
        var nearest: ?Vec2 = null;
        for (other) |q| {
            if (nearest == null or vec.distance2(p, q) < vec.distance2(p, nearest.?)) nearest = q;
        }
        if (nearest != null and vec.distance2(p, nearest.?) <= MIRROR_SAME_POINT * @max(1, vec.length2(p))) continue;
        std.debug.print(missing ++ " {d} at {any}; the nearest at {any}, {e} away\n", .{ i, p, nearest, if (nearest) |q| vec.distance2(p, q) else std.math.inf(f64) });
        return error.ReorderedVertexMoved;
    }
}

/// A face of an overlay: its windings by input and its area.
const LabelledFace = struct {
    labels: []i32,
    area: f64,

    fn lessThan(_: void, x: LabelledFace, y: LabelledFace) bool {
        return std.mem.order(i32, x.labels, y.labels) == .lt;
    }
};

/// `o`'s faces, their labels by input (input k read as `to[k]` of `o` where given), sorted
/// by label.
fn labelled(o: *const Overlay, to: ?[]const u32) ![]LabelledFace {
    const allocator = talloc.allocator();
    const faces = try allocator.alloc(LabelledFace, o.faces.items.len);
    var made: usize = 0;
    errdefer {
        for (faces[0..made]) |f| allocator.free(f.labels);
        allocator.free(faces);
    }
    for (faces, 0..) |*f, fi| {
        f.labels = try allocator.alloc(i32, o.inputs);
        made += 1;
        for (f.labels, 0..) |*w, k| w.* = o.windingOf(@intCast(fi), if (to) |t| t[k] else @intCast(k));
        f.area = o.cycles.items[o.faces.items[fi].outer].area;
        for (o.holesOf(@intCast(fi))) |h| f.area += o.cycles.items[h].area;
    }
    std.mem.sort(LabelledFace, faces, {}, LabelledFace.lessThan);
    return faces;
}

fn freeLabelled(faces: []LabelledFace) void {
    for (faces) |f| talloc.allocator().free(f.labels);
    talloc.allocator().free(faces);
}

/// A move refused (a solid past the tolerance's reach once moved) ends the check cleanly.
fn refusedMove(err: anyerror) anyerror!void {
    if (err == error.OutOfMemory) return err;
}

test "Fuzz solids: membership finds a union of the right volume misplaced, which the identities pass" {
    // Two boxes overlapping at a corner, their three booleans; then the union moved a
    // quarter along x: every volume the same, so the identities hold, but points of the
    // operands it no longer covers are found outside it
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var a = try @import("../construct/primitives.zig").box(talloc.allocator(), tolerance.Tolerance.fromZone(1e-5), 2, 2, 2, false, &diag);
    defer a.deinit();
    var b = try transform.transform(talloc.allocator(), &a, &Affine.translate(.{ 1, 1, 1 }), .{}, &diag);
    defer b.deinit();
    var results: [3]Body = undefined;
    var made: usize = 0;
    defer for (results[0..made]) |*r| r.deinit();
    for (OPS) |op| {
        results[made] = try pipeline.boolean(talloc.allocator(), &a, &b, op, .{}, &diag, null);
        made += 1;
    }
    try expectMembership(&a, &b, &results, 0, &diag);
    var moved = try transform.transform(talloc.allocator(), &results[0], &Affine.translate(.{ 0.25, 0, 0 }), .{}, &diag);
    std.mem.swap(Body, &results[0], &moved);
    moved.deinit();
    const fault = (try membershipFault(&a, &b, &results, 0, &diag)).?;
    // A point of a the union no longer covers
    try testing.expectEqual(.inside, fault.places[0]);
    try testing.expectEqual(.outside, fault.places[2]);
}

/// Two operands and their three booleans made by the pipeline (the material-kept tests).
const BoxStep = struct {
    a: Body,
    b: Body,
    results: [3]Body,

    /// Box `a` (2 by 2 by 2 at the origin, zone 1e-5) and box `b` (`size`, its least
    /// corner at `at`).
    fn make(size: Vec3, at: Vec3, diag: *Diagnostics) !BoxStep {
        var a = try primitives.box(talloc.allocator(), BOX_STEP_TOL, 2, 2, 2, false, diag);
        const b = movedBox(size, at, diag) catch |err| {
            a.deinit();
            return err;
        };
        return of(a, b, diag);
    }

    /// Operands `a` and `b` (taken over, freed on an error too), their booleans made.
    fn of(a: Body, b: Body, diag: *Diagnostics) !BoxStep {
        var step: BoxStep = .{ .a = a, .b = b, .results = undefined };
        errdefer step.b.deinit();
        errdefer step.a.deinit();
        var made: usize = 0;
        errdefer for (step.results[0..made]) |*r| r.deinit();
        for (OPS) |op| {
            step.results[made] = try pipeline.boolean(talloc.allocator(), &step.a, &step.b, op, .{}, diag, null);
            made += 1;
        }
        return step;
    }

    /// Result `i` replaced by `with` (taken over).
    fn replace(self: *BoxStep, i: usize, with: Body) void {
        self.results[i].deinit();
        self.results[i] = with;
    }

    /// Every oracle of a step on its own results, the intersection or the difference empty.
    fn expectQuiet(self: *const BoxStep, diag: *Diagnostics) !void {
        try testing.expect(self.results[1].isEmpty() or self.results[2].isEmpty());
        try expectStep(&self.a, &self.b, &self.results, .{ 0, 0, 0 }, .{ 0, 0, 0 }, diag);
    }

    fn deinit(self: *BoxStep) void {
        for (&self.results) |*r| r.deinit();
        self.b.deinit();
        self.a.deinit();
    }
};

/// A box of `size`, its least corner at `at`, at `BOX_STEP_TOL`.
fn movedBox(size: Vec3, at: Vec3, diag: *Diagnostics) !Body {
    var unmoved = try primitives.box(talloc.allocator(), BOX_STEP_TOL, size[0], size[1], size[2], false, diag);
    defer unmoved.deinit();
    return transform.transform(talloc.allocator(), &unmoved, &Affine.translate(at), .{}, diag);
}

test "Fuzz solids: material kept finds an empty intersection that membership and the identities pass" {
    // b's end, 1 by 1, 1e-4 into a's face x = 2: its vertices lie 10 zones (5 intersection
    // tolerances) inside a, past the clear distance (4 · xsect = 8e-5), but the slab is
    // thinner than twice it, so no membership point is clear of both, and its volume (1e-4)
    // is within the identities' slack (xsect times b's area, 2e-4). The intersection
    // replaced by an empty body and the difference by a whole, as a kernel that lost the
    // slab would make them
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var step = try BoxStep.make(.{ 2, 1, 1 }, .{ 2 - 1e-4, 0.5, 0.5 }, &diag);
    defer step.deinit();
    try testing.expect(!step.results[1].isEmpty());
    step.replace(1, Body.init(talloc.allocator(), step.a.tol));
    step.replace(2, try step.a.clone(talloc.allocator()));
    try expectIdentities(&try stepVolumes(&step.a, &step.b, &step.results, &diag), .{ 0, 0, 0 });
    try testing.expectEqual(null, try membershipFault(&step.a, &step.b, &step.results, 0, &diag));
    const fault = (try materialLostFault(&step.a, &step.b, &step.results, 0, &diag)).?;
    try testing.expectEqual(.intersection, fault.op);
    try testing.expectEqualStrings("b", fault.operand);
    try testing.expectEqual(.inside, fault.place);
    try testing.expectApproxEqAbs(1e-4, fault.depth, 1e-9);
    // The step's largest gap 3e-5 puts the clear distance past the slab: quiet
    try testing.expectEqual(null, try materialLostFault(&step.a, &step.b, &step.results, 3e-5, &diag));
}

test "Fuzz solids: material kept finds an empty difference that membership and the identities pass" {
    // b covers a but its slab x > 2 − 1e-4: a's vertices at x = 2 lie 1e-4 outside b, the
    // difference's volume (4e-4) within the identities' slack (xsect times a's area,
    // 4.8e-4). The difference replaced by an empty body and the intersection by a whole
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var step = try BoxStep.make(.{ 3 - 1e-4, 4, 4 }, .{ -1, -1, -1 }, &diag);
    defer step.deinit();
    try testing.expect(!step.results[2].isEmpty());
    step.replace(1, try step.a.clone(talloc.allocator()));
    step.replace(2, Body.init(talloc.allocator(), step.a.tol));
    try expectIdentities(&try stepVolumes(&step.a, &step.b, &step.results, &diag), .{ 0, 0, 0 });
    try testing.expectEqual(null, try membershipFault(&step.a, &step.b, &step.results, 0, &diag));
    const fault = (try materialLostFault(&step.a, &step.b, &step.results, 0, &diag)).?;
    try testing.expectEqual(.difference, fault.op);
    try testing.expectEqualStrings("a", fault.operand);
    try testing.expectEqual(.outside, fault.place);
    try testing.expectApproxEqAbs(1e-4, fault.depth, 1e-9);
}

test "Fuzz solids: material kept stays quiet on right empty results" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // Touching on a face, apart, a inside b, a inside b sharing five faces, and b the same
    // box as a (the empty difference's scan at depth 0): each step's own results, every
    // oracle of a step
    const cases = [_][2]Vec3{
        .{ .{ 2, 1, 1 }, .{ 2, 0.5, 0.5 } },
        .{ .{ 2, 1, 1 }, .{ 3, 0.5, 0.5 } },
        .{ .{ 4, 4, 4 }, .{ -1, -1, -1 } },
        .{ .{ 3, 2, 2 }, .{ 0, 0, 0 } },
        .{ .{ 2, 2, 2 }, .{ 0, 0, 0 } },
    };
    for (cases) |c| {
        var step = try BoxStep.make(c[0], c[1], &diag);
        defer step.deinit();
        try step.expectQuiet(&diag);
    }
    // A sliver inside the band: b 5e-5 into a (within the clear distance), its intersection
    // left empty and its difference a whole
    var sliver = try BoxStep.make(.{ 2, 1, 1 }, .{ 2 - 5e-5, 0.5, 0.5 }, &diag);
    defer sliver.deinit();
    sliver.replace(1, Body.init(talloc.allocator(), sliver.a.tol));
    sliver.replace(2, try sliver.a.clone(talloc.allocator()));
    try expectMaterialKept(&sliver.a, &sliver.b, &sliver.results, 0, &diag);
}

test "Fuzz solids: material kept stays quiet on a box in a void" {
    // a is a 4-box with a 2-box void, b a 1-box in the void: every vertex and edge probe
    // of b lies in a's box, deep from a's outer faces, but outside a
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outer = try movedBox(.{ 4, 4, 4 }, .{ 0, 0, 0 }, &diag);
    defer outer.deinit();
    var hole = try movedBox(.{ 2, 2, 2 }, .{ 1, 1, 1 }, &diag);
    defer hole.deinit();
    var hollow = try pipeline.boolean(talloc.allocator(), &outer, &hole, .difference, .{}, &diag, null);
    const inner = movedBox(.{ 1, 1, 1 }, .{ 1.5, 1.5, 1.5 }, &diag) catch |err| {
        hollow.deinit();
        return err;
    };
    var step = try BoxStep.of(hollow, inner, &diag);
    defer step.deinit();
    try step.expectQuiet(&diag);
}

/// A made result's plane section at a height off the grid (`SLICE_AT` of its box) holds a
/// point exactly when the result holds it at that height (`expectSliceHolds`); the
/// section refused cleanly or not, as the boolean (`clean`). The class of finds where the
/// section and the classification read a body's boundary differently (ei, el, en, ep;
/// the audit of classification and section, 2026-11-28), on every result the matrix makes.
/// Its findings are its own: a refusal of the section left in the caller's diagnostics
/// named a later operation's refusal (the matrix reads the first finding).
pub fn expectSliced(solid: *const Body) !void {
    if (solid.isEmpty()) return;
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var index = try FaceIndex.build(talloc.allocator(), solid, &diag);
    defer index.deinit(talloc.allocator());
    const z = index.box.min[2] + SLICE_AT * index.box.size()[2];
    var cut = section.slice(talloc.allocator(), solid, z, .{}, &diag) catch |err| return clean(err);
    defer cut.deinit();
    errdefer std.debug.print("the section at {d}\n", .{z});
    try expectSliceHolds(solid, &index, &cut, z, &diag);
}

/// Section `cut` of `solid` (its faces in `index`) at height `z` holds each of `SLICE_POINTS` points over the
/// solid's box exactly when the solid holds it, unless on the solid's boundary or where it
/// knows a face only so far (`knownNear`). A classification refused by design is clean, its
/// general path failing a find (`clean`), whatever faces the solid has.
pub fn expectSliceHolds(solid: *const Body, index: *const FaceIndex, cut: *const Body, z: f64, diag: *Diagnostics) !void {
    const box = index.box;
    const span = box.size();
    for (0..SLICE_POINTS) |i| {
        const k: f64 = @floatFromInt(i);
        const p: [2]f64 = .{ box.min[0] + @mod(k * 0.618 + 0.21, 1) * span[0], box.min[1] + @mod(k * 0.382 + 0.13, 1) * span[1] };
        const place = point_in_body.classify(talloc.allocator(), solid, index, .{ p[0], p[1], z }, .{}, diag) catch |err| {
            try clean(err);
            continue;
        };
        if (place == .boundary) continue;
        if ((place == .inside) == try sketch_query.contains(cut, p, 0, diag)) continue;
        errdefer std.debug.print("at ({d}, {d}) the solid says {t}, the section the other\n", .{ p[0], p[1], place });
        try testing.expect(try knownNear(solid, .{ p[0], p[1], z }, diag));
    }
}

/// Whether `p` lies within the band about a face of `solid` within which the solid knows
/// that face only so far (`faceKnownTo`): its foot on the face's surface that near, in the
/// face or on its boundary to the band, or an edge of the face that near. A boolean puts an
/// edge on a face within the intersection tolerance by design (D28: a plate's corner edge
/// on a hull's face 1.77e-5 off its plane, find ei, 2026-11-27; a face given its coplanar
/// group's plane, its vertices left 6e-6 under it, el): the section runs along the edges'
/// lines and through the vertices, the classification measures from the face's surface,
/// and a point between the two is on the boundary as far as the body knows it. Per face,
/// not one band for the body (Leo's decision on ei, an approved oracle band, shrunk to the
/// face whose features lie off it, the audit of classification and section, 2026-11-28):
/// a disagreement near a face whose features lie on it is a find.
pub fn knownNear(solid: *const Body, p: Vec3, diag: *Diagnostics) !bool {
    for (0..solid.faces.items.len) |i| {
        const f = types.FaceIndex.of(@intCast(i));
        if (solid.face(f).flags.tombstone) continue;
        const band = solid.tol.zone + faceKnownTo(solid, f);
        if (try in_face.nearEdge(solid, f, p, band, diag)) return true;
        const uv = in_face.uvOf(solid, f, p);
        const foot = solid.geometry.surface(solid.face(f).surface).eval(uv[0], uv[1]);
        if (vec.distance(foot, p) <= band and try in_face.classify(solid, f, foot, uv, band, diag) != .outside) return true;
    }
    return false;
}

/// How far the features of face `f` of `solid` lie off its surface at most: its edges'
/// samples (`KNOWN_TO_SAMPLES` an edge) and its loops' vertices.
pub fn faceKnownTo(solid: *const Body, f: types.FaceIndex) f64 {
    const surface = solid.geometry.surface(solid.face(f).surface);
    var farthest: f64 = 0;
    var loops = traverse.Loops.init(solid, f);
    while (loops.next() catch null) |l| {
        if (solid.loop(l).vertex != .none) farthest = @max(farthest, offSurface(solid, f, surface, solid.point(solid.loop(l).vertex)));
        var it = traverse.Coedges.init(solid, l);
        while (it.next() catch null) |c| {
            const e = solid.edge(solid.coedge(c).edge);
            const curve = solid.geometry.curve(e.curve);
            for (0..KNOWN_TO_SAMPLES) |k| {
                const at = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(KNOWN_TO_SAMPLES - 1));
                farthest = @max(farthest, offSurface(solid, f, surface, curve.eval(e.t0 + at * (e.t1 - e.t0))));
            }
            farthest = @max(farthest, offSurface(solid, f, surface, solid.point(solid.coedgeStart(c))));
        }
    }
    return farthest;
}

/// How far `q` lies from its foot on face `f`'s surface.
fn offSurface(solid: *const Body, f: types.FaceIndex, surface: anytype, q: Vec3) f64 {
    const uv = in_face.uvOf(solid, f, q);
    return vec.distance(surface.eval(uv[0], uv[1]), q);
}

/// How far the features of any face of `solid` lie off its surface at most
/// (`faceKnownTo`): 0 for a body whose edges lie on their faces.
pub fn knownTo(solid: *const Body) f64 {
    var farthest: f64 = 0;
    for (0..solid.faces.items.len) |i| {
        const f = types.FaceIndex.of(@intCast(i));
        if (!solid.face(f).flags.tombstone) farthest = @max(farthest, faceKnownTo(solid, f));
    }
    return farthest;
}
