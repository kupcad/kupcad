//! Whether a body overlaps itself (docs/architecture.md §9.1, level 2): the checker's global
//! rules that need an intersector, which the checker may not import (§4: it imports no
//! operation), so they live here and run where bodies are graded (the operations' tests,
//! the fuzzer, the boolean's own results). A sheet is `sketch/overlap.zig`'s: overlaid
//! with itself it winds once about every region. A solid's rules, on planar faces (of
//! curved face pairs only two on one surface record, `coverTogether`; the rest are M5's):
//!
//! - Two faces meet only on their boundaries: what they share (`intersect/planar_faces.zig`)
//!   lies within the intersection tolerance of an edge of each, and two faces in one plane
//!   cover no region together (the overlay of the two, §7.3). One rule for the faces of a
//!   shell and for faces of two shells: faces sharing an edge meet along it, and solids
//!   touching along a line or at a point (the sweep of a bow tie, its two solids with an
//!   edge each on the line) pass, as touching at a point does in the checker; a face
//!   passing through another, or lying on it, does not. Solids (two shells) touching at a
//!   point inside a face of one, a corner on a face, pass too: a point splits no face.
//! - A curved edge between two corners of a planar face lies in its plane over it only as
//!   an edge of it (`CurvedOnFace`), and a corner or an arc of a curved face lies inside a
//!   planar face of its own solid nowhere (`CornersOnFaces`, `pinched`): the two curved
//!   readings, which the planar pairs cannot make (finds is, my and nc).
//! - Each shell lies where the other shells put no material (an outer shell) or one solid's
//!   worth (a void): at a point inside one of its faces, the other shells' winding numbers
//!   (a closed shell's solid angle about the point over 4π, +1 inside an outer shell, −1
//!   inside a void, wound outward) sum to 0 for an outer shell and to 1 for a void. That is
//!   "voids inside an outer shell and not inside each other, shells apart" in one count,
//!   and right for any nesting (a solid in a void of another solid, a void in it).
//! - Shells of one solid touch nowhere (ISO 10303-42: a void apart from its outer shell and
//!   from every other void, which STEP's `brep_with_voids` cannot hold otherwise; Tu §22.3:
//!   the boundary of a solid is a 2-manifold, and a point where it touches itself is not a
//!   manifold point): faces of two shells of one solid (`Solids`) meeting anywhere, faces
//!   of one shell touching away from where they share an edge or a vertex, or two faces of
//!   one solid back to back in one plane covering a region together (a fin of no thickness,
//!   the solid touching itself over an area), are a pinch (`pinched`); faces of two solids
//!   may touch, at a point or along their edges.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const signed_area = @import("../math/area.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const checker = @import("../topology/check.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const collect = @import("../spatial/collect.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const index_mod = @import("index.zig");
const in_face = @import("in_face.zig");
const beside = @import("beside.zig");
const face_edges = @import("face_edges.zig");
const distance = @import("distance.zig");
const point_in_body = @import("point_in_body.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const curve_surface = @import("../intersect/curve_surface.zig");
const curves = @import("../geometry/curves.zig");
const incidence = @import("../geometry/incidence.zig");
const bbox = @import("../topology/bbox.zig");
const canonical = @import("../geometry/canonical.zig");
const meeting = @import("../geometry/meeting.zig");
const overlay_mod = @import("../sketch/overlay.zig");
const sketch_overlap = @import("../sketch/overlap.zig");
const triangulate = @import("../mesh/triangulate.zig");
const condition = @import("../topology/condition.zig");
const Smooth = @import("../topology/smooth.zig").Smooth;
const work = @import("../work.zig");
const scan = @import("../spatial/scan.zig");
const union_find = @import("../math/union_find.zig");
const Body = body_mod.Body;
const Piece = planar_faces.Piece;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// How far from a whole number a shell's winding number about a point may be and the
/// point still count as off the shell: on it the number is a half, near it anything.
const WHOLE: f64 = 0.25;
const FOUR_PI: f64 = 4.0 * std.math.pi;
/// How many of D27's bands past its minimum feature size a pair of features of a body an
/// operation made still has the overlap rules run on it (`refuseNear`): the rules read a
/// point within the intersection tolerance of a feature to rounding (D27), so a point they
/// read within reach of two features that do not meet, as a gap's middle between them,
/// lies between features as far apart as the two reaches and a band each.
const NEAR_RULES_BANDS: f64 = 2;
/// How far from square to its face's axis a seam's circle may lean and still be a generator
/// (`generatorAxis`), as the cosine of the two's angle: a generator's is 0 and a latitude's 1, to
/// rounding.
const GENERATOR_LEAN: f64 = 0.5;
/// How far past its ends a whole circle's arc is read (`arcPlaces`), in radians: any amount will
/// do that leaves a turn and twice it with at most `curve_surface.MAX_TURNS` turns of its height.
const PAST_SPLIT: f64 = 1;
/// The most vertices a rim of a plane between two whole circles has (`radials`): a circle a
/// sweep makes is split in two.
const RIM_VERTICES = 4;
/// How many steps a turn is searched in for the places two leaning round sides are parallel at
/// (`Leaning.apart`): a whole number to a quarter, since the nearest place of all is the one place
/// in its quarter; the few others, two of them in one step, are as far as each other to no matter.
const LEANING_STEPS = 64;
/// How far off the line of the corners they share, in intersection tolerances, a corner of two
/// faces makes them `foldsBack`'s: with every one within half the tolerance of one line, a
/// point of the chain between two of them and the point beside it of their chord lie within
/// the tolerance of each other, which is on the boundary by the overlap rules.
const FOLD_REACH: f64 = 0.5;
/// What a pair of faces folded back (`foldsBack`) is refused as, its faces' rule finding them on
/// each other: the measured value how far off one line their corners lie.
const FOLDED_LABEL = "a face of the solid made and one lying over it, the corners they share this far off one line,";

/// What a pair of features of one solid is refused as by its distance (`Parted`).
pub const PARTED_LABEL = "two features of one solid that do not meet, this far apart,";

/// What two triangles passing through each other are refused as (`refuseCrossing`): the
/// measured value the second of them.
const CROSSING_LABEL = "a triangle passing through another,";

/// No solid: a shell taken away, or a void inside no outer shell.
pub const NO_SOLID: u32 = std.math.maxInt(u32);

/// Fails with `faces_intersect` or `shell_overlaps` (`error.NotValid`) when `body` overlaps
/// itself, with `pinched` (`error.Degenerate`) when a solid touches itself, by the rules or by
/// two of its features nearer than the intersection tolerance (`Parted`); a sheet with
/// `faces_overlap` (`sketch/overlap.zig`).
pub fn check(allocator: std.mem.Allocator, body: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    if (body.kind == .sheet) return sketch_overlap.check(allocator, body, diag);
    if (body.isEmpty()) return;
    const tol = options.tolerance orelse body.tol;
    var index = try index_mod.FaceIndex.build(allocator, body, diag);
    defer index.deinit(allocator);
    try rules(allocator, body, &index, false, options, diag);
    // The pairs too near by their distance, as `refuseNear` refuses them of a body made; at the
    // limit to rounding the body stands, made in a frame that read it past it
    var parted = Parted.of(allocator, body, tol, options, diag);
    defer parted.deinit();
    const near = try nearestOf(allocator, body, &index, tol, 0, &parted, diag);
    if (parted.best) |pair| if (parted.decide.within(pair.distance, pair.limit) == .same) try parted.refuse();
    if (near) |pair| try diag.warn(.{ .code = .features_near, .entity = pair.a, .measured = pair.distance, .threshold = pair.limit });
}

/// `check`'s rules on a solid body whose faces `index` holds: its faces met pairwise
/// (`faces_intersect`, `pinched`) and its shells counted (`shell_overlaps`). The boolean
/// and the sweeps run them on a result whose features come nearer than its minimum feature
/// size (`nearRules`, `near` set: faces in one plane over a region are then features
/// within the tolerance of each other, never a pinch), with the index built for `nearest`.
fn rules(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, near: bool, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    const tol = options.tolerance orelse body.tol;
    var solids = try Solids.init(allocator, body, options, diag);
    defer solids.deinit(allocator);
    // Runs of arcs taken whole by both rules (seams decide nothing)
    var smooth = try Smooth.init(allocator, body);
    defer smooth.deinit(allocator);
    // What tells a face beside another at a corner that opens from one lying on it
    var parted = Parted.of(allocator, body, tol, options, diag);
    defer parted.deinit();
    // Curved edges lying on a face between its corners first: the faces' pairs read such
    // a face in the other's plane with no arc there for its own (`CurvedOnFace`)
    {
        var faces: FacesAsked = .{ .allocator = allocator, .body = body, .reach = nearReach(tol) };
        defer faces.deinit();
        var refusals: diagnostics.Refusals = .{};
        const rule: CurvedOnFace = .{ .body = body, .tol = tol, .diag = diag, .refusals = &refusals };
        try curvedBetweenCorners(allocator, body, index, &smooth, &faces, tol, &rule, diag);
        try refusals.settle(diag);
    }
    try facePairs(allocator, body, index, &solids, &smooth, &parted, near, tol, options, diag);
    var asked: FacesAsked = .{ .allocator = allocator, .body = body, .reach = nearReach(tol) };
    defer asked.deinit();
    var corners: CornersOnFaces = .{ .allocator = allocator, .body = body, .index = index, .solids = &solids, .parted = &parted, .decide = parted.decide, .diag = diag, .faces = &asked };
    defer corners.near.deinit(allocator);
    try corners.all(&smooth, options);
    try shellCounts(allocator, body, options, diag);
}

/// The rules on a body an operation made whose nearest features `near` come closer than its
/// minimum feature size (`nearest`). A pinch along a line or at a point there is the
/// rules' own refusal (`pinched`); faces they find meeting away from their boundaries, or
/// in one plane over a region, back to back or not (`backToBack`), lie within the
/// tolerance of each other's planes by that pair's nearness, which no decision of the
/// tolerance keeps apart, so the body is refused as a boolean's operand precondition
/// refuses such a pair (`below_feature_size`, naming the face the rules found; `label`
/// says whose faces), not
/// called invalid: the locus fuzzer's sessions on 3681979b (2026-11-19, bd) found a hull's
/// tip cut by a plate a tetrahedron 2.05e-4 high at an intersection tolerance of 2e-4, every
/// face of it within the tolerance of another's plane; a hull's face 2.05e-4 under a box's
/// bottom; a hull's vertex 1.8e-5 from a plate's corner at 2e-5. One rule for every
/// operation that makes a solid of what it is given, the boolean and the sweeps: a sheet's
/// features are distinct past the zone, a solid's faces past the intersection tolerance,
/// twice it, so a strip of a sheet between the two wide is sound and its extrusion a wall
/// whose sides lie on each other (the locus session on 6f83a2ff, bv: a strip 2e-5 wide at
/// a zone of 1e-5, extruded with its end face, 3.4e-5 across, in its side's plane by its
/// corners; `faces_intersect` from a sweep that asked only for a pinch).
pub fn nearRules(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, near: Near, label: []const u8, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    var scratch = Diagnostics.init(allocator);
    defer scratch.deinit();
    rules(allocator, body, index, true, options, &scratch) catch |e| switch (e) {
        error.NotValid => return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = scratch.first().?.entity, .label = label, .measured = near.distance, .threshold = near.limit }),
        else => {
            for (scratch.findings.items) |f| try diag.add(f);
            return e;
        },
    };
}

/// The rules every operation that makes a solid of what it is given runs on what it made
/// (a sweep, a hull, a polyhedron, a primitive, a transform that is no rigid move; the
/// boolean runs `refuseNear` after its own pinch test, before which its simplification
/// needs a structurally valid body): a pinch refused (`refusePinched`), then the rules
/// wherever features come nearer than the minimum feature size (`refuseNear`). One entry
/// for every producer, so that what any of them makes is valid by one rule: the sweeps had
/// it (bv, 2752b855), the hull, polyhedron and transform did not, and made a tetrahedron
/// whose sides lay in its base's plane (audit of 2026-11-22). It refuses what the
/// overlap rules find, faces meeting within about the intersection tolerance, and two
/// features of one solid nearer than it (`Parted`); a valid body's features may still come
/// nearer than a boolean's minimum feature size, twice the tolerance and the gaps, and the
/// boolean then refuses it as an operand, naming the feature (`pipeline.featureSize`). Two
/// limits, kept on purpose (Leo, 2026-12-22): a body is valid on its own, and a boolean needs
/// room for its reach about each feature; one limit, the boolean's, at every producer refused
/// 12.2% of the STEP corpus and dropped the edge matrix's first-step made rate from 61% to 33%
/// (measured before find kz's fix of `nearest`). The nearest pair it found, or null. Planar
/// faces and straight edges, as the rules are until M5.
pub fn refuseMade(allocator: std.mem.Allocator, body: *const Body, label: []const u8, options: diagnostics.Options, diag: *Diagnostics) Error!?Near {
    return refuseMadeOf(allocator, body, false, label, options, diag);
}

/// `refuseMade` of a solid whose every face is a triangle as its caller gave it: its faces
/// passing through each other away from any near feature are refused too (`refuseCrossing`),
/// which no other maker can make.
pub fn refuseMadeOfTriangles(allocator: std.mem.Allocator, body: *const Body, label: []const u8, options: diagnostics.Options, diag: *Diagnostics) Error!?Near {
    return refuseMadeOf(allocator, body, true, label, options, diag);
}

fn refuseMadeOf(allocator: std.mem.Allocator, body: *const Body, triangles: bool, label: []const u8, options: diagnostics.Options, diag: *Diagnostics) Error!?Near {
    if (body.kind != .solid or body.isEmpty()) return null;
    {
        var solids = try Solids.init(allocator, body, options, diag);
        defer solids.deinit(allocator);
        try refusePinched(allocator, body, &solids, diag);
    }
    var index = try index_mod.FaceIndex.build(allocator, body, diag);
    defer index.deinit(allocator);
    const near = try refuseNear(allocator, body, &index, label, options, diag);
    if (triangles) try refuseCrossing(allocator, body, &index, options, diag);
    try warnTouching(allocator, body, diag);
    return near;
}

/// Fails (`faces_intersect`, `error.NotValid`) where two faces of `body`, each a triangle, pass
/// through each other. A sign first, cheap enough for every pair of triangles whose boxes meet
/// (`crossTriangles`), then the faces' own rule on the pairs it gives (`PairRule`), each asked
/// and the refusals gathered, so that no order decides. After `refuseNear`, whose signs are the
/// features near each other: triangles that pass through each other with none near are all it
/// leaves. A box whose top's middle was pulled down through its bottom was made, the rules
/// calling it `faces_intersect` and nobody asking them, and its union with a box through the
/// crossing passed every rule with a volume no reading of the mesh has (the audit of thin
/// features of 2026-12-27, D3). OCCT leaves this to its caller
/// (`BOPAlgo_ArgumentAnalyzer`); here the boolean takes a solid of its own tolerance as valid
/// (`pipeline.validAt`), so its maker must know. The rules on every pair cost 7 to 18 times the
/// build.
fn refuseCrossing(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    const Collect = struct {
        allocator: std.mem.Allocator,
        triangles: []const Triangle,
        band: f64,
        out: std.ArrayList([2]u32) = .empty,
        failed: bool = false,

        pub fn visit(self: *@This(), i: u32, j: u32) bool {
            if (!crossTriangles(&self.triangles[i], &self.triangles[j], self.band)) return true;
            self.out.append(self.allocator, .{ @min(i, j), @max(i, j) }) catch {
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    const triangles = try allocator.alloc(Triangle, index.faces.len);
    defer allocator.free(triangles);
    for (index.faces, triangles) |f, *t| {
        const plane = planar_faces.planeOf(planar_faces.frameOf(body, f) orelse return corrupt(diag));
        t.* = .{ .n = plane.n, .d = plane.d };
        var loops = traverse.Loops.init(body, f);
        const loop = (loops.next() catch return corrupt(diag)) orelse return corrupt(diag);
        var it = traverse.Coedges.init(body, loop);
        for (&t.p) |*p| p.* = body.point(body.coedgeStart((it.next() catch return corrupt(diag)) orelse return corrupt(diag)));
    }
    const decide: incidence.Decider = .{ .tol = options.tolerance orelse body.tol, .scale = checker.extentOf(body) };
    var pairs: Collect = .{ .allocator = allocator, .triangles = triangles, .band = decide.band() };
    defer pairs.out.deinit(allocator);
    index.bvh.selfPairs(&pairs, Collect.visit);
    if (pairs.failed) return error.OutOfMemory;
    if (pairs.out.items.len == 0) return;
    var solids = try Solids.init(allocator, body, options, diag);
    defer solids.deinit(allocator);
    var smooth = try Smooth.init(allocator, body);
    defer smooth.deinit(allocator);
    var parted = Parted.of(allocator, body, decide.tol, options, diag);
    defer parted.deinit();
    var rule: PairRule = .{ .allocator = allocator, .body = body, .solids = &solids, .smooth = &smooth, .parted = &parted, .near = false, .tol = decide.tol, .diag = diag };
    defer rule.deinit();
    for (pairs.out.items) |pair| {
        try options.checkCancel();
        const f = index.faces[pair[0]];
        const g = index.faces[pair[1]];
        try rule.ask(f, g, error.NotValid, .{ .code = .faces_intersect, .entity = .of(.face, @backingInt(f)), .label = CROSSING_LABEL, .measured = @floatFromInt(@backingInt(g)) });
    }
    return rule.refusals.settle(diag);
}

/// A triangular face as `crossTriangles` reads it: its corners' points and its plane.
const Triangle = struct {
    p: [3]Vec3 = undefined,
    n: Vec3,
    d: f64,

    /// Whether `other`'s corners lie clearly on both sides of the plane.
    fn parts(self: *const Triangle, other: *const Triangle, band: f64) bool {
        var over = false;
        var under = false;
        for (other.p) |p| {
            const h = vec.dot(self.n, p) - self.d;
            over = over or h > band;
            under = under or h < -band;
        }
        return over and under;
    }

    /// Whether an edge of `other` passes through the triangle, its boundary included, from one
    /// side of its plane to the other: signs of exact turns.
    fn pierced(self: *const Triangle, other: *const Triangle) bool {
        const p = &self.p;
        var h: [3]f64 = undefined;
        for (other.p, &h) |q, *out| out.* = predicates.orient3d(p[0], p[1], p[2], q);
        for (0..3) |k| {
            const l = (k + 1) % 3;
            if (!((h[k] > 0 and h[l] < 0) or (h[k] < 0 and h[l] > 0))) continue;
            const u = other.p[k];
            const v = other.p[l];
            const turns = [3]f64{ predicates.orient3d(u, v, p[0], p[1]), predicates.orient3d(u, v, p[1], p[2]), predicates.orient3d(u, v, p[2], p[0]) };
            if ((turns[0] >= 0 and turns[1] >= 0 and turns[2] >= 0) or (turns[0] <= 0 and turns[1] <= 0 and turns[2] <= 0)) return true;
        }
        return false;
    }
};

/// Whether triangles `a` and `b` may pass through each other: each has corners clearly, by `band`, on
/// both sides of the other's plane, and an edge of one passes through the other. Two that share an
/// edge never do: of three corners two are on the other's plane. The two meet
/// along a segment whose ends are such places, or a shared corner and one; where both are not,
/// a corner lies on the other triangle to rounding, and where a corner is on the plane to
/// rounding and its edge passes through the triangle, that edge and the triangle's boundary come
/// as near: features near each other, which `refuseNear` has seen.
fn crossTriangles(a: *const Triangle, b: *const Triangle, band: f64) bool {
    // The planes first, which costs less than the turns and is enough for most
    if (!a.parts(b, band) or !b.parts(a, band)) return false;
    return a.pierced(b) or b.pierced(a);
}

/// A warning (`solids_touch`) for each place the body's solids touch along a line or a
/// curve: two edges between one pair of vertices along one curve (`alongOneCurve`), one for
/// each solid, the first of them named; a circle's two halves between the same two
/// vertices are one solid's boundary. The boolean's results warned so, the sweeps' did not
/// (a bow tie extruded; audit of 2026-11-22).
pub fn warnTouching(allocator: std.mem.Allocator, body: *const Body, diag: *Diagnostics) Error!void {
    var seen: std.AutoHashMapUnmanaged([2]u32, struct { edge: u32, warned: bool }) = .empty;
    defer seen.deinit(allocator);
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const key: [2]u32 = .{ @min(@backingInt(e.start), @backingInt(e.end)), @max(@backingInt(e.start), @backingInt(e.end)) };
        const entry = try seen.getOrPut(allocator, key);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{ .edge = @intCast(i), .warned = false };
            continue;
        }
        if (entry.value_ptr.warned or !alongOneCurve(body, entry.value_ptr.edge, @intCast(i))) continue;
        entry.value_ptr.warned = true;
        try diag.warn(.{ .code = .solids_touch, .entity = .of(.edge, entry.value_ptr.edge) });
    }
}

/// The rules on `body`, whose faces `index` holds, when its nearest features come closer
/// than its minimum feature size, or past it by no more than the rules' rounding at the
/// two reaches it adds (`NEAR_RULES_BANDS` of D27's band at the body's size, `check.extentOf`;
/// `nearest`, `nearRules`): the pair, or null when none does. Skipped for a pair past the
/// limit by any distance, a union's bottom face with two corners across a mouth 4.0001e-5
/// wide against a limit of 4.00005e-5, its middle the tolerance from both to within
/// rounding once moved to 3e5 (2.00005e-5 against 2e-5, a band of 4.3e-9), was made where
/// the rules on it refused it (`at_tolerance`), and in place too, the corners of no gap
/// and the mouth 4e-5 and a rounding wide (the locus session on 35e1aa5e, hb).
///
/// Where the rules find nothing, two features of one solid nearer than the intersection
/// tolerance are refused by that distance alone (`Parted`).
///
/// With no two features near, the faces' own rule on each pair of faces that may lie over
/// each other alone (`foldsBack`, `refuseFolded`): what it finds there is refused alike, null
/// when it finds nothing. The one place it is asked, of the finished body, whose faces are those
/// its maker joined: a boolean's coplanar faces are one only after its simplification,
/// whether the paves put them in one plane or the operand had them on one plane record.
pub fn refuseNear(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, label: []const u8, options: diagnostics.Options, diag: *Diagnostics) Error!?Near {
    const tol = options.tolerance orelse body.tol;
    var parted = Parted.of(allocator, body, tol, options, diag);
    defer parted.deinit();
    if (try nearestOf(allocator, body, index, tol, nearBand(body, tol), &parted, diag)) |near| {
        try nearRules(allocator, body, index, near, label, options, diag);
        try parted.refuse();
        return near;
    }
    var folds: std.ArrayList(Fold) = .empty;
    defer folds.deinit(allocator);
    try foldsBack(allocator, body, index.faces, null, parted.decide, &folds, diag);
    if (folds.items.len > 0) try refuseFolded(allocator, body, index, folds.items, tol, options, diag);
    return null;
}

/// The faces' rule (`PairRule`) on each pair of `folds`, every pair asked and what it finds
/// gathered, so that the pairs' order decides nothing: faces on each other refused
/// (`below_feature_size`, naming the pair's first and how far off one line their corners lie), a
/// pinch or a reading at the tolerance as the rule refuses it. Only those pairs: the sign says
/// something of its two faces and of no other. Every rule on every pair of faces, as a near
/// pair has them run (`nearRules`), found no more on any body a fold was found on (the review of
/// finds nt and nx, 2026-12-27) and cost a sound union of a small wedge and a plate with 400
/// holes 28 s for 0.3.
fn refuseFolded(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, folds: []const Fold, tol: Tolerance, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    var solids = try Solids.init(allocator, body, options, diag);
    defer solids.deinit(allocator);
    var smooth = try Smooth.init(allocator, body);
    defer smooth.deinit(allocator);
    var parted = Parted.of(allocator, body, tol, options, diag);
    defer parted.deinit();
    var rule: PairRule = .{ .allocator = allocator, .body = body, .solids = &solids, .smooth = &smooth, .parted = &parted, .near = true, .tol = tol, .diag = diag };
    defer rule.deinit();
    for (folds) |fold| {
        try options.checkCancel();
        const f = index.faces[fold.faces[0]];
        try rule.ask(f, index.faces[fold.faces[1]], error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = FOLDED_LABEL, .measured = fold.off, .threshold = FOLD_REACH * tol.xsect });
    }
    return rule.refusals.settle(diag);
}

/// How far past its limit a pair of `body`'s features still has the rules run (`refuseNear`).
fn nearBand(body: *const Body, tol: Tolerance) f64 {
    const decide: incidence.Decider = .{ .tol = tol, .scale = checker.extentOf(body) };
    return NEAR_RULES_BANDS * decide.band();
}

/// The reach of `nearest`: the minimum feature size of a body whose vertices have no gaps, which
/// two features of it that do not meet are apart.
fn nearReach(tol: Tolerance) f64 {
    return 2 * tol.xsect;
}

/// Whether `refuseMade` can find anything of a solid whose features that do not meet lie
/// `apart` from each other or farther, as its construction knows without a search (a
/// cylinder's or a cone's two ends, the height): false, the pair `refuseNear` looks for is
/// past every limit `nearest` holds one to, the reach and the gaps of an edge's ends on both
/// sides, by the rules' band and as much again for `apart`'s own rounding. For a solid of one
/// shell whose faces about each vertex are one fan and no two of whose edges run along one
/// curve, whatever its sizes: `refusePinched` and `warnTouching` find nothing of those either.
/// Nor does `foldsBack`, no two planar faces of such a solid sharing a corner.
/// Every primitive cylinder paid for the search, half its cost again and more (the bench,
/// 2026-12-27).
pub fn mayRefuseMade(body: *const Body, apart: f64, options: diagnostics.Options) bool {
    const tol = options.tolerance orelse body.tol;
    var gap: f64 = 0;
    for (body.vertices.items) |v| {
        if (!v.tombstone) gap = @max(gap, v.gap);
    }
    return apart < nearReach(tol) + 2 * gap + 2 * nearBand(body, tol);
}

/// Two planar faces that may lie over each other (`foldsBack`): their places in its list, the
/// lesser first, and how far off the line of the two farthest apart the corners they share lie.
pub const Fold = struct { faces: [2]u32, off: f64 };

/// The pairs of planar faces of `body`, `faces` all of them, that may lie over
/// each other where they share corners, features no nearer than the minimum feature size,
/// appended to `folds`: two faces that share corners off one line,
/// whatever the angle between them: three such corners put each in the other's plane within
/// the tolerance, and over a face a few zones wide that is a wide angle (a hinge 2.5
/// tolerances wide, 1.1 in 1, was made with its faces through each other while the angle
/// was asked, find ol). Being within the tolerance is not transitive (Segal and Séquin
/// 1988, R1): each corner lies on both faces, so between corners off one line each lies
/// within the tolerance of the other over the region the corners span, where the two are
/// one face to the rules (`planar_faces.meet` asks every pair of the points such faces
/// share, whatever their angle: `planar_faces.acrossPlaces`), and `nearest` measures no pair of features there, each corner being both faces'
/// own. A plate's top and the 8e-5 chamfer along its end, both in a box's bottom's plane by
/// the tolerance, became one face its bottom, 0.0085 rad off it, met along two lines 4.7e-3
/// out of one (the solids fuzzer on 4f718eec, nt); a wedge's top, two triangles on one
/// plane record, joined by a union with a box far away; a hull's top taking the chamfer
/// beside it (nx).
///
/// A sign, not the finding: what lies on what is the rules' (a corner a little off the line
/// is on the boundary of both, by its gap farther than the tolerance alone), so all that is
/// at a limit counts and D27 refuses nothing here. Complete for a chain the two share: its
/// corners within half the tolerance of one line (`FOLD_REACH`, half since a chain may
/// pass either side of it), so is every chord between them of the chain. Of that kind of pair
/// alone: two faces that pass through each other from corners on one line, or from one, or from
/// none, away from any near feature, are none of its: a polyhedron's alone can be so, which
/// looks for them itself (`refuseCrossing`). Two facing one way are as much a pair: between
/// them lies a face of the other way, but it need not share the corners. A hull 3.6e-6 thick at
/// its edge touched a wedge's side along it, its farther face within the tolerance of the side
/// over a triangle whose corners both had, and a ridge of its nearer two faces between: the union
/// was made, and the rules refused it (find 8 of the conditions' audit, 2027-01-01). Planar faces with straight edges, as
/// the rules are until M5.
///
/// The faces about each corner are paired, so a body whose faces meet few to a corner costs
/// its corners alone. A pair shares three or more, so one is asked for at the corners of the
/// first face but the two with the most faces about them: a cone's apex, about which each
/// pair of its faces would be asked, is one of those.
///
/// `as_one`: for each face the least place of those it would be one face with, all of one plane
/// record, a pair then two such faces by their least places; null, each its own. What a joining of
/// faces may bring is asked so before it is made (`boolean/simplify.zig`).
pub fn foldsBack(allocator: std.mem.Allocator, body: *const Body, faces: []const types.FaceIndex, as_one: ?[]const u32, decide: incidence.Decider, folds: *std.ArrayList(Fold), diag: *Diagnostics) Error!void {
    var corners = try Corners.init(allocator, body, faces, as_one, diag);
    defer corners.deinit(allocator);
    // The last face each was asked against, itself for none
    const asked = try allocator.alloc(u32, faces.len);
    defer allocator.free(asked);
    for (asked, 0..) |*x, i| x.* = @intCast(i);
    var shared: std.ArrayList(Vec3) = .empty;
    defer shared.deinit(allocator);
    for (0..faces.len) |i| {
        const own = corners.of(i);
        const left_out = corners.busiest(own);
        for (own, 0..) |v, k| {
            if (k == left_out[0] or k == left_out[1]) continue;
            for (corners.about(v)) |j| {
                work.add(.fold_pairs, 1);
                if (j <= i or asked[j] == i) continue;
                asked[j] = @intCast(i);
                shared.clearRetainingCapacity();
                const other = corners.of(j);
                const fewer, const more = if (own.len < other.len) .{ own, other } else .{ other, own };
                for (fewer) |w| {
                    if (std.sort.binarySearch(u32, more, w, orderU32) != null) try shared.append(allocator, body.point(types.VertexIndex.of(w)));
                }
                if (offOneLine(shared.items, decide)) |off| try folds.append(allocator, .{ .faces = .{ @intCast(i), j }, .off = off });
            }
        }
    }
}

/// How far the farthest of `points` is off the line of the two farthest apart, when that is
/// `FOLD_REACH` tolerances or more, or that to rounding; null when it is less: off any such
/// line where pairs tie to rounding, so the points' order decides nothing.
fn offOneLine(points: []const Vec3, decide: incidence.Decider) ?f64 {
    if (points.len < 3) return null;
    var off: f64 = 0;
    var longest: f64 = 0;
    for (points, 0..) |p, i| for (points[i + 1 ..]) |q| {
        longest = @max(longest, vec.distance(p, q));
    };
    for (points, 0..) |p, i| for (points[i + 1 ..]) |q| {
        const span = vec.distance(p, q);
        if (!canonical.tieToRounding(decide.tol, span, longest)) continue;
        const d = vec.scale(vec.sub(q, p), 1 / span);
        for (points) |r| {
            off = @max(off, vec.length(vec.cross(vec.sub(r, p), d)));
        }
    };
    return if (decide.within(off, FOLD_REACH * decide.tol.xsect) == .same) null else off;
}

/// The corners of a body's planar faces and the planar faces about each vertex: a face by its
/// place in the list, those that would be one by their least (`foldsBack`), a vertex by its own.
const Corners = struct {
    /// Each face's corners, in order, from `starts[i]` to `starts[i + 1]`: none for a curved one.
    corners: std.ArrayList(u32) = .empty,
    starts: []u32,
    /// Each vertex's faces, in order, likewise.
    faces: []u32 = &.{},
    faces_from: []u32 = &.{},

    fn init(allocator: std.mem.Allocator, body: *const Body, listed: []const types.FaceIndex, as_one: ?[]const u32, diag: *Diagnostics) Error!Corners {
        var self: Corners = .{ .starts = try allocator.alloc(u32, listed.len + 1) };
        errdefer self.deinit(allocator);
        // Those of one face together
        const order = try allocator.alloc(u32, listed.len);
        defer allocator.free(order);
        union_find.alone(order);
        if (as_one) |one| std.sort.pdq(u32, order, one, union_find.byRoot);
        var at: usize = 0;
        self.starts[0] = 0;
        for (listed, 0..) |f, i| {
            const from = self.corners.items.len;
            const first = at;
            while (at < order.len and (if (as_one) |one| one[order[at]] else order[at]) == i) at += 1;
            if (planar_faces.frameOf(body, f) != null) {
                for (order[first..at]) |k| {
                    var loops = traverse.Loops.init(body, listed[k]);
                    while (loops.next() catch return corrupt(diag)) |l| {
                        var it = traverse.Coedges.init(body, l);
                        while (it.next() catch return corrupt(diag)) |c| try self.corners.append(allocator, @backingInt(body.coedgeStart(c)));
                    }
                }
                const own = self.corners.items[from..];
                std.sort.pdq(u32, own, {}, std.sort.asc(u32));
                // A corner two of its loops pass through, once
                var kept: usize = 0;
                for (own) |v| {
                    if (kept > 0 and own[kept - 1] == v) continue;
                    own[kept] = v;
                    kept += 1;
                }
                self.corners.shrinkRetainingCapacity(from + kept);
            }
            self.starts[i + 1] = @intCast(self.corners.items.len);
        }
        self.faces_from = try allocator.alloc(u32, body.vertices.items.len + 1);
        @memset(self.faces_from, 0);
        for (self.corners.items) |v| self.faces_from[v + 1] += 1;
        for (self.faces_from[1..], self.faces_from[0..body.vertices.items.len]) |*to, from| to.* += from;
        self.faces = try allocator.alloc(u32, self.corners.items.len);
        const filled = try allocator.dupe(u32, self.faces_from);
        defer allocator.free(filled);
        for (0..listed.len) |i| for (self.of(i)) |v| {
            self.faces[filled[v]] = @intCast(i);
            filled[v] += 1;
        };
        return self;
    }

    fn deinit(self: *Corners, allocator: std.mem.Allocator) void {
        self.corners.deinit(allocator);
        allocator.free(self.starts);
        allocator.free(self.faces);
        allocator.free(self.faces_from);
        self.* = undefined;
    }

    fn of(self: *const Corners, face: usize) []const u32 {
        return self.corners.items[self.starts[face]..self.starts[face + 1]];
    }

    fn about(self: *const Corners, v: u32) []const u32 {
        return self.faces[self.faces_from[v]..self.faces_from[v + 1]];
    }

    /// The places in `own` of the two corners with the most faces about them, all of it when they are two or
    /// fewer.
    fn busiest(self: *const Corners, own: []const u32) [2]usize {
        var first: usize = 0;
        for (own, 0..) |v, k| {
            if (self.about(v).len > self.about(own[first]).len) first = k;
        }
        var second: usize = if (first == 0) 1 else 0;
        for (own, 0..) |v, k| {
            if (k != first and self.about(v).len > self.about(own[second]).len) second = k;
        }
        return .{ first, second };
    }
};

/// Two features of a body that do not meet, the distance between them, and the least
/// distance they must keep (twice the tolerance and their vertices' gaps).
pub const Near = struct { distance: f64, limit: f64, a: diagnostics.EntityRef, b: diagnostics.EntityRef };

/// The two features of `body` that do not meet nearest their limit, twice the
/// intersection tolerance and their vertices' gaps (the minimum feature size a boolean
/// reaching both needs, Hoffmann p.118 with ε the boolean's reach, architecture §3;
/// research/consistent-tolerances.md, T3), when within it: a vertex and a face it is not
/// on (its plane where its foot is inside and its height within reach, else its boundary,
/// `boundaryNear`), or an edge it does not end (`vertexNear`), or two edges sharing no
/// vertex, or both their ends (`lensWidth`), or a circle's arc and a face it shares no corner with (`arcPlaces`; two planar
/// faces bounded by lines and circles, apart, are nearest at one of those), or a curved edge
/// and a planar face whose corners both its ends are (`CurvedNear`). Null when none is. A
/// circle's arc is an edge of the pairs, a run across smooth vertices whole (`arcItem`): a
/// vertex against it, and it against another edge (`edgesApart`). Two round faces no two edges say
/// the distance of are read by their generators (`turnedNear`) or along their sweep
/// (`leaningNear`). `band`: how far past its limit a pair still
/// counts (D27's, for a caller that refuses a pair at its limit to rounding; the rules'
/// rounding at both reaches for one that runs them, `refuseNear`; 0 for a plain report).
/// Planar faces, lines and circles otherwise (other curved faces, ellipses and free-form edges
/// M5's). Of the pairs within reach, the one whose distance
/// lies farthest inside its limit (`closer`): the pair the minimum feature size is decided
/// by (`pipeline.featureSize`), so it is the same whatever the features' numbering.
pub fn nearest(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, tol: Tolerance, band: f64, diag: *Diagnostics) Error!?Near {
    return nearestOf(allocator, body, index, tol, band, null, diag);
}

/// `nearest`, each pair it measures asked of `parted` too, when given: one search for the pair
/// the rules run for and for the pairs that are refused by their distance alone.
fn nearestOf(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, tol: Tolerance, band: f64, parted: ?*Parted, diag: *Diagnostics) Error!?Near {
    if (body.kind != .solid) return null;
    const reach = nearReach(tol);
    var found: Found = .{ .band = band, .parted = parted };
    // A seam edge, a smooth vertex and one where seams alone meet are no features
    // (`topology/smooth.zig`)
    var smooth = try Smooth.init(allocator, body);
    defer smooth.deinit(allocator);
    // Straight edges and circles' arcs in a tree, each box grown by half the reach and its
    // ends' gaps: an arc a run across smooth vertices taken whole, between its real
    // vertices (`Smooth.run`), from its first edge; a whole circle's pieces, which have no
    // real vertex, each its own (`arcItem`). Each box holds what the pairs measure: the
    // arc, or the segment between the item's vertices and its line between their feet
    // (`vertexNear`, `edgesApart`, `bbox.edgeBounds`)
    var edges: std.ArrayList(types.EdgeIndex) = .empty;
    defer edges.deinit(allocator);
    // Each tree edge's two ends, side by side, for the many candidates that end at the
    // vertex asked about or share one with the other edge
    var ends: std.ArrayList([2]types.VertexIndex) = .empty;
    defer ends.deinit(allocator);
    // Each tree item's arc, null for a straight edge
    var arcs: std.ArrayList(?distance.Arc) = .empty;
    defer arcs.deinit(allocator);
    var boxes: std.ArrayList(geometry.Box3) = .empty;
    defer boxes.deinit(allocator);
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate or e.flags.seam or e.coedge == .none) continue;
        const item: ?ArcItem = switch (e.curve.kind) {
            .line => null,
            .circle => arcItem(body, &smooth, @intCast(i)) orelse continue,
            .ellipse, .nurbs => continue,
        };
        const first: [2]types.VertexIndex = if (item) |a| .{ a.start, a.end } else .{ e.start, e.end };
        try edges.append(allocator, types.EdgeIndex.of(i));
        try ends.append(allocator, first);
        try arcs.append(allocator, if (item) |a| a.arc else null);
        var box = if (item) |a| a.arc.circle.bounds(a.arc.from, a.arc.to) else bbox.edgeBounds(body, .of(i));
        box.grow(body.point(first[0]));
        box.grow(body.point(first[1]));
        try boxes.append(allocator, box.inflated(reach / 2 + @max(body.vertex(first[0]).gap, body.vertex(first[1]).gap) + band / 2));
    }
    var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
    defer tree.deinit(allocator);
    var near_items: std.ArrayList(u32) = .empty;
    defer near_items.deinit(allocator);
    var near: collect.Items = .{ .allocator = allocator, .out = &near_items };
    // The faces a vertex is asked against, each's corners and edges found once
    var largest_gap: f64 = 0;
    for (body.vertices.items) |v| {
        if (!v.tombstone) largest_gap = @max(largest_gap, v.gap);
    }
    // The boundary's reach: a straight edge's segment within the reach, the vertex's gap
    // (at most the largest) and the edge's (at most its face's largest, `FacesAsked.gaps`)
    var faces: FacesAsked = .{ .allocator = allocator, .body = body, .reach = reach + largest_gap + band, .gaps = true };
    defer faces.deinit();
    // The edges of a face's boundary a vertex is asked against (`boundaryNear`)
    var boundary: std.ArrayList(types.EdgeIndex) = .empty;
    defer boundary.deinit(allocator);
    for (body.vertices.items, 0..) |v, vi| {
        const vertex = types.VertexIndex.of(vi);
        if (v.tombstone or smooth.decidesNothing(vertex)) continue;
        const p = body.point(vertex);
        const within = reach + v.gap;
        // A vertex and an edge it does not end
        near.out.clearRetainingCapacity();
        tree.query(geometry.Box3.ofPoint(p).inflated(reach / 2 + v.gap + band), &near, collect.Items.visit);
        try near.done();
        for (near.out.items) |item| {
            const e = ends.items[item];
            if (e[0] == vertex or e[1] == vertex) continue;
            try vertexNear(body, &found, .{ .edge = edges.items[item], .ends = e, .arc = arcs.items[item] }, vertex, reach);
        }
        // A vertex and a face it is not on, the faces whose boxes are within its reach of
        // the plane's reading or the boundary's: a straight edge's segment reaches the
        // edge's gap further (`incidence.edgeLimits`), at most the largest. The face's box
        // grows each vertex by its own gap (`index.readBox`), which leaves a segment's
        // point the difference of its ends' gaps short of its ends' larger. The one gate of
        // the boundary's reading; the gates only filter, `closer` decides each reading
        // against its own limit
        near.out.clearRetainingCapacity();
        index.bvh.query(geometry.Box3.ofPoint(p).inflated(within + largest_gap + band), &near, collect.Items.visit);
        try near.done();
        for (near.out.items) |item| {
            const f = index.faces[item];
            const frame = planar_faces.frameOf(body, f) orelse continue;
            const plane = planar_faces.planeOf(frame);
            const h = plane.height(p);
            const asked = try faces.of(f, diag);
            if (faces.hasCorner(asked, vertex)) continue;
            // The plane's reading, where the foot is inside: a point is no nearer the plane
            // than its height, so past the limit by it the foot needs no placing. The
            // boundary's points may lie off the plane (their vertices by their gaps and
            // `bbox.Held.offSurface`), at most the face's `rise`: a point is no nearer them
            // than its height less that, so past every limit of the boundary's by it the
            // boundary needs no reading
            const plane_near = @abs(h) < within + band;
            // The rise found only for a face whose plane is past reach: within it, the
            // boundary is read wherever the foot is not inside
            const boundary_near = plane_near or @abs(h) - try faces.riseOf(f, diag) < within + largest_gap + band;
            if (!boundary_near) continue;
            const pair: [2]diagnostics.EntityRef = .{ .of(.vertex, vi), .of(.face, @backingInt(f)) };
            if (plane_near) {
                const foot = vec.addScaled(p, plane.n, -h);
                const uv = in_face.uvOf(body, f, foot);
                const place = if (asked.edges) |*i| try i.classify(body, foot, uv, diag) else try in_face.classify(body, f, foot, uv, 0, diag);
                if (place == .inside) {
                    try found.pair(@abs(h), within, .{ .vertex = vertex }, .{ .face = f });
                    continue;
                }
            }
            // Its foot off the face's inside, or the plane past reach, the face's boundary
            try boundaryNear(allocator, body, &found.best, asked, f, p, reach, v.gap, band, pair, &boundary, diag);
        }
    }
    for (arcs.items, ends.items, edges.items) |arc, e, edge| {
        if (arc != null) try arcNearFaces(allocator, body, index, &smooth, &faces, .{ .edge = edge, .ends = e, .arc = arc }, .edges, &found, reach, diag);
    }
    // A curved edge and a planar face whose corners both its ends are
    const curved: CurvedNear = .{ .body = body, .best = &found.best, .tol = tol, .reach = reach, .band = band, .diag = diag };
    try curvedBetweenCorners(allocator, body, index, &smooth, &faces, tol, &curved, diag);
    // Two edges sharing no vertex, or both
    const Pairs = struct {
        allocator: std.mem.Allocator,
        body: *const Body,
        ends: []const [2]types.VertexIndex,
        arcs: []const ?distance.Arc,
        far: f64,
        out: std.ArrayList([2]u32) = .empty,
        failed: bool = false,

        /// Whether items `i` and `j` are past every limit by a reading cheaper than their distance.
        fn beyond(c: *const @This(), i: u32, j: u32) bool {
            const x = c.ends[i];
            const y = c.ends[j];
            const at = [2][2]Vec3{ .{ c.body.point(x[0]), c.body.point(x[1]) }, .{ c.body.point(y[0]), c.body.point(y[1]) } };
            if (c.arcs[i]) |a| {
                if (c.arcs[j]) |b| return distance.beyondCircles(a.circle, b.circle, c.far);
                return distance.beyondCircle(a.circle, at[1][0], at[1][1], c.far);
            }
            if (c.arcs[j]) |b| return distance.beyondCircle(b.circle, at[0][0], at[0][1], c.far);
            return distance.beyondLine(at[0][0], at[0][1], at[1][0], at[1][1], c.far);
        }

        fn visit(c: *@This(), i: u32, j: u32) bool {
            // Two edges sharing a vertex are no pair, but the sides of a lens, which share both:
            // left out before the sort
            const x = c.ends[i];
            const y = c.ends[j];
            if (x[0] == y[0] or x[0] == y[1] or x[1] == y[0] or x[1] == y[1]) {
                if (!spansOneChord(x, y) or c.arcs[i] == null and c.arcs[j] == null) return true;
            }
            // So are two straight ones past every limit: a long slanted edge's box holds much
            // it is nowhere near, a star's tooth's hundreds of the other teeth, and all of
            // them were kept, sorted and measured (find qz)
            // The rings of a turned body are all in each other's boxes (find ux)
            if (c.beyond(i, j)) return true;
            work.add(.near_pairs, 1);
            c.out.append(c.allocator, .{ i, j }) catch {
                c.failed = true;
                return false;
            };
            return true;
        }
    };
    // `far`: no two edges' limit is larger, twice over, so that no rounding passes over a pair
    var pairs: Pairs = .{ .allocator = allocator, .body = body, .ends = ends.items, .arcs = arcs.items, .far = PASSED_OVER * (reach + 2 * incidence.edgeGap(largest_gap, largest_gap) + band) };
    defer pairs.out.deinit(allocator);
    tree.selfPairs(&pairs, Pairs.visit);
    if (pairs.failed) return error.OutOfMemory;
    // In index order, so that of pairs as far inside their limits the first is kept; each
    // pair once, so an unstable sort gives that order too
    std.sort.pdq([2]u32, pairs.out.items, {}, vec.pairBefore);
    for (pairs.out.items) |pair| {
        const x = ends.items[pair[0]];
        const y = ends.items[pair[1]];
        const one: Item = .{ .edge = edges.items[pair[0]], .ends = x, .arc = arcs.items[pair[0]] };
        const other: Item = .{ .edge = edges.items[pair[1]], .ends = y, .arc = arcs.items[pair[1]] };
        const gaps = incidence.edgeGap(body.vertex(x[0]).gap, body.vertex(x[1]).gap) + incidence.edgeGap(body.vertex(y[0]).gap, body.vertex(y[1]).gap);
        if (spansOneChord(x, y)) {
            try found.pairBy(.none, lensWidth(body, one, other, null), reach + gaps, .{ .edge = one }, .{ .edge = other });
            continue;
        }
        try found.pair(edgesApart(body, one, other), reach + gaps, .{ .edge = one }, .{ .edge = other });
    }
    // Round faces no two edges say the distance of
    if (body.kind == .solid) try roundWidths(body, &smooth, &found, reach);
    try turnedNear(allocator, body, index, &smooth, &faces, &found, reach, diag);
    try leaningNear(allocator, body, &smooth, &found, reach);
    return found.best;
}

/// An arc, `item`, and each planar face it shares no corner with, to `found`: at the arc's
/// places nearest the plane (`arcPlaces`) and its middle, which stands for the whole of a level
/// one, where their feet are inside: a level arc whose foot is in the face in part only crosses
/// the face's boundary, an edge of the pairs as near. Asked by its vertices alone, a whole circle
/// was asked nothing, none of its vertices being a feature: a full turn's faces bounded by whole
/// circles, one over the other nearer than the tolerance, had no pair, and the solid was made
/// that its own check, or the same profile turned part way, refused (finds na and nc). `by`: what may
/// join the two, a generator's ends being joined by the profile's other sides.
fn arcNearFaces(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, smooth: *const Smooth, faces: *FacesAsked, item: Item, by: Parted.By, found: *Found, reach: f64, diag: *Diagnostics) Error!void {
    const arc = item.arc.?;
    const within = reach + item.gap(body);
    // A generator ends at a smooth vertex of a rim
    const closed = !body.edge(item.edge).flags.seam and smooth.at(item.ends[0]);
    var near_items: std.ArrayList(u32) = .empty;
    defer near_items.deinit(allocator);
    var near: collect.Items = .{ .allocator = allocator, .out = &near_items };
    index.bvh.query(arc.circle.bounds(arc.from, arc.to).inflated(within + found.band), &near, collect.Items.visit);
    try near.done();
    for (near.out.items) |i| {
        const f = index.faces[i];
        if (bounds(body, item.edge, f)) continue;
        const frame = planar_faces.frameOf(body, f) orelse continue;
        const plane = planar_faces.planeOf(frame);
        var places = try arcPlaces(arc, closed, plane, diag);
        places.add(arc.circle.eval((arc.from + arc.to) / 2));
        for (places.slice()) |p| {
            const h = plane.height(p);
            if (!(@abs(h) < within + found.band)) continue;
            const asked = try faces.of(f, diag);
            if (faces.hasCorner(asked, item.ends[0]) or faces.hasCorner(asked, item.ends[1])) break;
            const foot = vec.addScaled(p, plane.n, -h);
            const uv = in_face.uvOf(body, f, foot);
            const place = if (asked.edges) |*trees| try trees.classify(body, foot, uv, diag) else try in_face.classify(body, f, foot, uv, 0, diag);
            if (place == .inside) try found.pairBy(by, @abs(h), within, .{ .edge = item }, .{ .face = f });
        }
    }
}

/// The pairs of faces of `body` turned about one axis, to `found`, by their generators in one
/// half plane of it: two such faces are as far apart as their generators are in any half plane
/// both reach, so the seams, which lie where the parameterization puts them, say it wherever
/// they are (D7). A part turn has the same pairs on its caps; a full turn has them nowhere: a
/// rim is an edge, but a wall beside another's rim or bulge had no pair, and rings 0.5 to 1.99
/// zones thick were made (the audit of thin features of 2026-12-27, D4). A generator's arc and a
/// plane square to the axis are asked as an edge's is. Two full turns of one sweep are split at
/// the same angles. Two tips on the axis, no edge at either, are asked of each other: two cones base
/// to base, 0.6 zones from tip to tip and a unit wide, were made till 2027-01, refused turned half way.
/// Two whose seams lie in different half planes are not asked (none is made
/// until M5's booleans). Lines and circles: a turned ellipse or spline is M5's, as its edges are.
fn turnedNear(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, smooth: *const Smooth, faces: *FacesAsked, found: *Found, reach: f64, diag: *Diagnostics) Error!void {
    var items: std.ArrayList(Item) = .empty;
    defer items.deinit(allocator);
    var sides: std.ArrayList(HalfPlane) = .empty;
    defer sides.deinit(allocator);
    var boxes: std.ArrayList(geometry.Box3) = .empty;
    defer boxes.deinit(allocator);
    for (body.edges.items, 0..) |*e, i| {
        const axis = turnedAxis(body, e) orelse continue;
        const item: Item = .{ .edge = .of(i), .ends = .{ e.start, e.end }, .arc = if (e.curve.kind == .circle) .{ .circle = body.geometry.curve(e.curve).circle, .from = e.t0, .to = e.t1 } else null };
        const side = HalfPlane.of(axis, item.middle(body)) orelse continue;
        try items.append(allocator, item);
        try sides.append(allocator, side);
    }
    if (items.items.len == 0) return;
    try uniteTurned(allocator, body, smooth, &items, &sides);
    // The vertices the maker put on the axis: a face turned there sweeps an edge of no length
    var on_axis: std.DynamicBitSetUnmanaged = try .initEmpty(allocator, body.vertices.items.len);
    defer on_axis.deinit(allocator);
    for (body.edges.items) |*e| {
        if (!e.flags.tombstone and e.flags.degenerate) on_axis.set(@backingInt(e.start));
    }
    for (items.items, sides.items) |item, side| {
        const ends_there: [2]bool = .{ on_axis.isSet(@backingInt(item.ends[0])), on_axis.isSet(@backingInt(item.ends[1])) };
        if (generatorWidth(body, item, side, ends_there)) |d| try found.pairBy(.none, d, reach + 2 * item.gap(body), .{ .edge = item }, .{ .edge = item });
    }
    // The generators, and the flat sides after them (`radials`), whose distance from a round one the arcs
    // over them say, for what joins the two: a part turn asks its caps' edges so, and a needle of four
    // corners, flat below, or above as well, and no wider than the tolerance anywhere, was made turned
    // whole alone
    const generator_count = items.items.len;
    if (found.parted != null) try radials(allocator, body, index, &sides, &items, diag);
    for (items.items) |item| {
        var box: geometry.Box3 = if (item.arc) |arc| arc.circle.bounds(arc.from, arc.to) else .empty;
        for (item.ends) |v| box.grow(body.point(v));
        try boxes.append(allocator, box.inflated((reach + found.band) / 2 + item.gap(body)));
    }
    var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
    defer tree.deinit(allocator);
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(allocator);
    var gathered: collect.Pairs = .{ .allocator = allocator, .out = &pairs };
    tree.selfPairs(&gathered, collect.Pairs.visit);
    try gathered.done();
    std.sort.pdq([2]u32, pairs.items, {}, vec.pairBefore);
    var joints: std.ArrayList(Item) = .empty;
    defer joints.deinit(allocator);
    if (found.parted) |parted| {
        try joints.appendSlice(allocator, items.items);
        for (pairs.items) |pair| {
            if (pair[0] >= generator_count or pair[1] >= generator_count) continue;
            const one = items.items[pair[0]];
            const other = items.items[pair[1]];
            if (!sides.items[pair[0]].same(sides.items[pair[1]], body.tol)) continue;
            // The stretch of the axis between two tips, a side of the profile that is an edge of a part
            // turn: two tips past the limit from each other, each within it of the other's flank, close a
            // strip by it, and its own ends may not be near
            for (one.ends) |v| for (other.ends) |w| {
                if (v == w or !on_axis.isSet(@backingInt(v)) or !on_axis.isSet(@backingInt(w))) continue;
                try joints.append(allocator, .{ .edge = one.edge, .ends = .{ v, w }, .arc = null });
                try found.pairBy(.none, vec.distance(body.point(v), body.point(w)), reach + body.vertex(v).gap + body.vertex(w).gap, .{ .vertex = v }, .{ .vertex = w });
            };
        }
        parted.turned = .{ .items = joints.items };
    }
    defer if (found.parted) |parted| parted.forgetTurned();
    for (items.items[0..generator_count]) |item| {
        if (item.arc != null) try arcNearFaces(allocator, body, index, smooth, faces, item, .turned, found, reach, diag);
    }
    for (pairs.items) |pair| {
        const one = items.items[pair[0]];
        const other = items.items[pair[1]];
        if (!sides.items[pair[0]].same(sides.items[pair[1]], body.tol)) continue;
        // Two of one surface are one line of the profile, split at different angles, or its
        // pieces, whose rims are edges
        const round = pair[0] < generator_count and pair[1] < generator_count;
        if (round and turnedSurface(body, one).eql(turnedSurface(body, other))) continue;
        try turnedPair(body, found, one, other, reach);
    }
}

/// Two sides of a turned profile, `one` and `other`, in one half plane, to `found`.
fn turnedPair(body: *const Body, found: *Found, one: Item, other: Item, reach: f64) Error!void {
    if (spansOneChord(one.ends, other.ends)) return found.pairBy(.none, lensWidth(body, one, other, null), reach + one.gap(body) + other.gap(body), .{ .edge = one }, .{ .edge = other });
    if (!one.meets(other)) return found.pairBy(.turned, edgesApart(body, one, other), reach + one.gap(body) + other.gap(body), .{ .edge = one }, .{ .edge = other });
    // Joined at one end: the other end of each, a corner of the profile
    for ([_]Item{ one, other }, [_]Item{ other, one }) |from, to| for (from.ends) |v| {
        if (v == to.ends[0] or v == to.ends[1]) continue;
        const edge: Feature = .{ .edge = to };
        try found.pairBy(.turned, edge.from(body, body.point(v)), reach + body.vertex(v).gap + to.gap(body), .{ .vertex = v }, edge);
    };
}

/// How wide the round solids and holes of `body` are at their edges, to `found`: a whole circle
/// has places its diameter apart, and no two edges say so. A round hole 1.9 zones across was
/// made where a square one is refused (find oy). A round side swept leaning is narrower still
/// (`leaningNear`), and one with no edge where it is narrowest is `generatorWidth`'s.
fn roundWidths(body: *const Body, smooth: *const Smooth, found: *Found, reach: f64) Error!void {
    for (body.edges.items, 0..) |*e, i| {
        if (e.flags.tombstone or e.flags.degenerate or e.flags.seam or e.coedge == .none or e.curve.kind != .circle) continue;
        const circle = body.geometry.curve(e.curve).circle;
        if (!(2 * circle.r < reach + 2 * incidence.edgeGap(body.vertex(e.start).gap, body.vertex(e.end).gap) + found.band)) continue;
        const item: Item = switch (smooth.run(body, @intCast(i)).?) {
            // Its ends are nearer each other than its diameter
            .open => continue,
            .whole => |whole| if (whole.first != i) continue else .{ .edge = .of(i), .ends = .{ e.start, e.start }, .arc = .{ .circle = circle, .from = whole.from, .to = whole.to } },
        };
        try found.pairBy(.none, 2 * circle.r, reach + 2 * item.gap(body), .{ .edge = item }, .{ .edge = item });
    }
}

/// How wide a turned solid or hole is where generator `item`, in half plane `side` of its axis,
/// says so and no edge need lie; null for any other. An arc from the axis to the axis, a ball's or a
/// thinner or a fuller one's, is as wide as at its middle, or as its ends are apart, where a fuller
/// one's dimples come near each other. A torus's tube is as wide whole, one that touches the axis too,
/// its generator from that place to it again, and a torus's hole where the
/// generator holds the tube's place nearest the axis. Faces that go round a hole by less than a half
/// turn end as near each other there or nearer. A torus with a hole or a tube, and a sphere, 1.01 to
/// 1.99 zones across were made (the audit of thin features of 2026-12-27, D6), and till 2027-01 a
/// lens turned about its chord, of any width. A generator with an end on the axis (`on_axis`) goes
/// round no hole: it closes in a spike there, tangent to the axis or nearly, its circle's nearest
/// place a rounding or the turn's own zone off it (the review of 2026-12-29).
fn generatorWidth(body: *const Body, item: Item, side: HalfPlane, on_axis: [2]bool) ?f64 {
    const arc = item.arc orelse return null;
    if (on_axis[0] and on_axis[1] and item.ends[0] != item.ends[1]) return @min(vec.distance(body.point(item.ends[0]), body.point(item.ends[1])), 2 * vec.dot(vec.sub(item.middle(body), side.axis.o), side.out));
    switch (body.geometry.surface(turnedSurface(body, item))) {
        .torus => |t| {
            const tube: ?f64 = if (item.ends[0] == item.ends[1]) 2 * t.minor else null;
            const inner = t.major - t.minor;
            if (on_axis[0] or on_axis[1] or !(inner > 0 and 2 * inner < tube orelse std.math.inf(f64))) return tube;
            const place = vec.addScaled(t.frame.origin, side.out, inner);
            return if (canonical.tieToRounding(body.tol, vec.distance(arc.nearest(place), place), 0)) 2 * inner else tube;
        },
        .plane, .cylinder, .cone, .sphere, .extrusion, .revolution, .nurbs => return null,
    }
}

/// The surface generator `item` lies on, one record on both its sides (`smooth.isSeam`).
fn turnedSurface(body: *const Body, item: Item) geometry.SurfaceRef {
    return body.face(body.loop(body.coedge(body.edge(item.edge).coedge).loop).face).surface;
}

/// The pieces of one generator among `items`, joined at vertices where seams alone meet
/// (`Smooth.on_seams`), made one item each, their half planes in `sides`: where a latitude
/// splits a turned face decides nothing, so no piece has an end there. In pieces, the two sides
/// of a turned crescent's cusp met at no vertex and were refused at its tip.
fn uniteTurned(allocator: std.mem.Allocator, body: *const Body, smooth: *const Smooth, items: *std.ArrayList(Item), sides: *std.ArrayList(HalfPlane)) Error!void {
    var at: std.AutoHashMapUnmanaged(types.VertexIndex, std.ArrayList(u32)) = .empty;
    defer {
        var lists = at.valueIterator();
        while (lists.next()) |list| list.deinit(allocator);
        at.deinit(allocator);
    }
    for (items.items, 0..) |item, i| for (item.ends) |v| {
        // A smooth vertex of a rim lies on an edge between two surfaces: no piece goes on there
        if (smooth.at(v) or !smooth.decidesNothing(v)) continue;
        const entry = try at.getOrPutValue(allocator, v, .empty);
        try entry.value_ptr.append(allocator, @intCast(i));
    };
    if (at.count() == 0) return;
    const gone = try allocator.alloc(bool, items.items.len);
    defer allocator.free(gone);
    @memset(gone, false);
    for (items.items, 0..) |*item, i| {
        if (gone[i]) continue;
        // On from either end until a real vertex, or its own other end
        for (0..2) |end| while (item.ends[0] != item.ends[1]) {
            const about = at.get(item.ends[end]) orelse break;
            const next = for (about.items) |j| {
                if (j != i and !gone[j] and turnedSurface(body, item.*).eql(turnedSurface(body, items.items[j])) and sides.items[i].same(sides.items[j], body.tol)) break j;
            } else break;
            const piece = items.items[next];
            gone[next] = true;
            item.ends[end] = if (piece.ends[0] == item.ends[end]) piece.ends[1] else piece.ends[0];
            if (item.arc) |*arc| {
                const span = piece.arc.?.to - piece.arc.?.from;
                if (end == 0) arc.from -= span else arc.to += span;
            }
        };
    }
    var kept: usize = 0;
    for (gone, 0..) |one, i| {
        if (one) continue;
        items.items[kept] = items.items[i];
        sides.items[kept] = sides.items[i];
        kept += 1;
    }
    items.shrinkRetainingCapacity(kept);
    sides.shrinkRetainingCapacity(kept);
}

/// A half plane of an axis: the axis, and the way out from it.
const HalfPlane = struct {
    axis: curves.Line,
    out: Vec3,
    foot: Vec3,

    /// The one `p` lies in; null for a point of the axis.
    fn of(axis: curves.Line, p: Vec3) ?HalfPlane {
        const foot = vec.addScaled(axis.o, axis.d, vec.dot(vec.sub(p, axis.o), axis.d));
        return .{ .axis = axis, .out = vec.normalized(vec.sub(p, foot)) orelse return null, .foot = foot };
    }

    fn same(self: HalfPlane, other: HalfPlane, tol: Tolerance) bool {
        return vec.dot(self.out, other.out) > 0 and vec.length(vec.cross(self.out, other.out)) <= tol.angleSine() and
            canonical.verdict(&canonical.holdsPiece(self.axis, other.axis.d, self.foot, other.foot, @max(vec.length(self.foot), vec.length(other.foot)), tol)) != .apart;
    }
};

/// The axis the face of edge `e` is turned about when `e` is a seam along a line or a circle
/// the face is swept from, else null: a cylinder's or a cone's line, a sphere's or a torus's
/// circle (`generatorAxis`).
fn turnedAxis(body: *const Body, e: *const types.Edge) ?curves.Line {
    if (e.flags.tombstone or e.flags.degenerate or !e.flags.seam or e.coedge == .none) return null;
    const frame = switch (body.geometry.surface(body.face(body.loop(body.coedge(e.coedge).loop).face).surface)) {
        inline .cylinder, .cone => |s| if (e.curve.kind == .line) s.frame else return null,
        inline .sphere, .torus => |s| if (generatorAxis(body, e) != null) s.frame else return null,
        .plane, .extrusion, .revolution, .nurbs => return null,
    };
    return .{ .o = frame.origin, .d = frame.z };
}

/// Appends to `items`, the generators in half planes `sides`, the pieces in those of the
/// planar faces between two whole circles about the axis, and their half planes to `sides`: the profile's
/// lines square to it, whose sweeps have no seam. They join two generators as any edge of the profile does
/// (`Parted.joined`): a sharp corner whose one side is 3.5 zones of such a line was refused turned
/// whole and made turned in part without them.
fn radials(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, sides: *std.ArrayList(HalfPlane), items: *std.ArrayList(Item), diag: *Diagnostics) Error!void {
    // The half plane each vertex of a generator lies in
    const half = try allocator.alloc(u32, body.vertices.items.len);
    defer allocator.free(half);
    @memset(half, std.math.maxInt(u32));
    const generator_count = items.items.len;
    for (items.items, 0..) |item, i| for (item.ends) |v| {
        half[@backingInt(v)] = @intCast(i);
    };
    const Ring = struct { rims: [2][RIM_VERTICES]types.VertexIndex, sizes: [2]usize };
    var rings: std.ArrayList(Ring) = .empty;
    defer rings.deinit(allocator);
    for (index.faces) |f| {
        if (body.face(f).surface.kind != .plane) continue;
        // Its two loops' vertices, a whole circle's two or a few
        var rims: [2][RIM_VERTICES]types.VertexIndex = undefined;
        var sizes: [2]usize = .{ 0, 0 };
        var n: usize = 0;
        var loops = traverse.Loops.init(body, f);
        const ring = while (loops.next() catch return corrupt(diag)) |l| : (n += 1) {
            if (n == rims.len) break false;
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                if (sizes[n] == RIM_VERTICES or body.edge(body.coedge(c).edge).curve.kind != .circle) break;
                rims[n][sizes[n]] = body.coedgeStart(c);
                sizes[n] += 1;
            } else continue;
            break false;
        } else n == rims.len;
        if (!ring) continue;
        try rings.append(allocator, .{ .rims = rims, .sizes = sizes });
    }
    const InHalf = struct {
        /// The item in whose half plane both `v` and `w` lie, one of them known to.
        fn of(b: *const Body, s: []const HalfPlane, known: []const u32, v: types.VertexIndex, w: types.VertexIndex) ?u32 {
            const k = @min(known[@backingInt(v)], known[@backingInt(w)]);
            if (k == std.math.maxInt(u32)) return null;
            for ([_]types.VertexIndex{ v, w }) |x| {
                if (!(HalfPlane.of(s[k].axis, b.point(x)) orelse return null).same(s[k], b.tol)) return null;
            }
            return k;
        }
    };
    // From the generators' ends on: where two flat sides meet, one level to a hair, no generator ends
    var grown = true;
    while (grown) {
        grown = false;
        for (rings.items) |ring| for (ring.rims[0][0..ring.sizes[0]]) |v| for (ring.rims[1][0..ring.sizes[1]]) |w| {
            if ((half[@backingInt(v)] == std.math.maxInt(u32)) == (half[@backingInt(w)] == std.math.maxInt(u32))) continue;
            const k = InHalf.of(body, sides.items[0..generator_count], half, v, w) orelse continue;
            half[@backingInt(v)] = k;
            half[@backingInt(w)] = k;
            grown = true;
        };
    }
    for (rings.items) |ring| for (ring.rims[0][0..ring.sizes[0]]) |v| for (ring.rims[1][0..ring.sizes[1]]) |w| {
        const k = InHalf.of(body, sides.items[0..generator_count], half, v, w) orelse continue;
        try items.append(allocator, .{ .edge = items.items[k].edge, .ends = .{ v, w }, .arc = null });
        try sides.append(allocator, sides.items[k]);
    };
}

/// The pairs of round sides of `body` swept leaning from the plane their arcs lie in, to
/// `found`: by their distance across the sweep, which no two edges have. Seen along the sweep, a
/// circle is an ellipse, as wide as itself across the lean and `rise` of that along it, the sine
/// of the angle between the sweep and the plane. So two arcs a distance apart in their caps are
/// `rise` of it apart in the solid, and a round bar is `rise` of its circle's diameter thick
/// (the audit of thin features of 2026-12-27, D4). Asked where each lies inside both arcs: at an
/// arc's end its upright edge is a feature of its own. The two places are within reach across the
/// sweep, so within the sweep's height of each other along it: a sweep is no lower than the
/// minimum feature size.
fn leaningNear(allocator: std.mem.Allocator, body: *const Body, smooth: *const Smooth, found: *Found, reach: f64) Error!void {
    var items: std.ArrayList(Leaning) = .empty;
    defer items.deinit(allocator);
    var boxes: std.ArrayList(geometry.Box3) = .empty;
    defer boxes.deinit(allocator);
    for (body.edges.items, 0..) |*e, i| {
        if (e.flags.tombstone or e.flags.degenerate or e.flags.seam or e.coedge == .none or e.curve.kind != .circle) continue;
        const along = sweptAlong(body, e) orelse continue;
        const circle = body.geometry.curve(e.curve).circle;
        const arc: distance.Arc, const ends: [2]types.VertexIndex = switch (smooth.run(body, @intCast(i)).?) {
            .open => |span| if (smooth.at(e.start)) continue else .{ .{ .circle = circle, .from = span.from, .to = span.to }, .{ span.start, span.end } },
            .whole => |whole| if (whole.first != i) continue else .{ .{ .circle = circle, .from = whole.from, .to = whole.to }, .{ e.start, e.start } },
        };
        const item: Item = .{ .edge = .of(i), .ends = ends, .arc = arc };
        const rise = @abs(vec.dot(along, circle.normal()));
        if (!(rise > 0)) continue;
        try items.append(allocator, .{ .item = item, .along = along, .whole = ends[0] == ends[1] });
        try boxes.append(allocator, arc.circle.bounds(arc.from, arc.to).inflated(((reach + found.band) / 2 + item.gap(body)) / rise));
    }
    if (items.items.len == 0) return;
    // The two sides of one arc
    for (items.items) |one| {
        // No nearer than its circle is wide along the lean, which most are past any limit by
        const circle = one.item.arc.?.circle;
        const within = reach + 2 * one.item.gap(body);
        if (2 * circle.r * @abs(vec.dot(one.along, circle.normal())) > within + 2 * found.band) continue;
        if (one.apart(one, body.tol)) |d| try found.pairBy(.none, d, within, .{ .edge = one.item }, .{ .edge = one.item });
    }
    var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
    defer tree.deinit(allocator);
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(allocator);
    var gathered: collect.Pairs = .{ .allocator = allocator, .out = &pairs };
    tree.selfPairs(&gathered, collect.Pairs.visit);
    try gathered.done();
    std.sort.pdq([2]u32, pairs.items, {}, vec.pairBefore);
    for (pairs.items) |pair| {
        const one = items.items[pair[0]];
        const other = items.items[pair[1]];
        if (spansOneChord(one.item.ends, other.item.ends)) try found.pairBy(.none, lensWidth(body, one.item, other.item, one.along), reach + one.item.gap(body) + other.item.gap(body), .{ .edge = one.item }, .{ .edge = other.item });
        if (one.item.meets(other.item)) continue;
        if (one.apart(other, body.tol)) |d| try found.pairBy(.none, d, reach + one.item.gap(body) + other.item.gap(body), .{ .edge = one.item }, .{ .edge = other.item });
    }
}

/// The way edge `e`'s arc is swept into one of its faces askew (`surfaces.Extrusion`); null when
/// neither is such a face.
fn sweptAlong(body: *const Body, e: *const types.Edge) ?Vec3 {
    for ([_]types.CoedgeIndex{ e.coedge, body.coedge(e.coedge).partner }) |c| {
        if (c == .none) continue;
        switch (body.geometry.surface(body.face(body.loop(body.coedge(c).loop).face).surface)) {
            .extrusion => |s| return vec.normalized(s.d),
            .plane, .cylinder, .cone, .sphere, .torus, .revolution, .nurbs => {},
        }
    }
    return null;
}

/// An arc on a round side swept leaning from its plane (`leaningNear`).
const Leaning = struct {
    item: Item,
    /// The sweep, a unit vector.
    along: Vec3,
    whole: bool,

    /// The least distance across the sweep of a place of each inside both arcs where the two
    /// sides are parallel; null when there is none, or the two are not of one sweep's cap.
    ///
    /// Seen along the sweep the two circles are ellipses of one shape, so they are parallel at
    /// one angle or at two half a turn apart: with `e(t)` the ellipse of radius 1, `c` the way
    /// from the first centre to the other and `r` the other's radius less the first's, or less
    /// than nothing by both, the places are `c + r·e(t)` apart, square to `e′(t)` where the
    /// distance is least: a sine and a cosine of `t` and of `2t`, with four roots at most.
    fn apart(self: Leaning, other: Leaning, tol: Tolerance) ?f64 {
        const a = self.item.arc.?;
        const b = other.item.arc.?;
        const n = a.circle.normal();
        const between = vec.sub(b.circle.c, a.circle.c);
        if (vec.length(vec.cross(n, b.circle.normal())) > tol.angleSine() or vec.length(vec.cross(self.along, other.along)) > tol.angleSine() or @abs(vec.dot(between, n)) > tol.xsect) return null;
        const u = vec.normalized(vec.addScaled(self.along, n, -vec.dot(self.along, n))) orelse return null;
        const v = vec.cross(n, u);
        const rise = @abs(vec.dot(self.along, n));
        const c: Vec2 = .{ vec.dot(between, v), rise * vec.dot(between, u) };
        var least: ?f64 = null;
        for ([_]f64{ -(a.circle.r + b.circle.r), b.circle.r - a.circle.r }) |r| {
            const facing = r == -(a.circle.r + b.circle.r);
            if (!facing and self.item.edge == other.item.edge) continue;
            const Turned = struct {
                c: Vec2,
                r: f64,
                rise: f64,

                fn at(q: @This(), t: f64) Vec2 {
                    return .{ q.c[0] + q.r * @cos(t), q.c[1] + q.r * q.rise * @sin(t) };
                }

                fn slope(q: @This(), t: f64) f64 {
                    const p = q.at(t);
                    return p[1] * q.rise * @cos(t) - p[0] * @sin(t);
                }
            };
            const q: Turned = .{ .c = c, .r = r, .rise = rise };
            var before = q.slope(0);
            for (0..LEANING_STEPS) |k| {
                var lo = geometry.TWO_PI * @as(f64, @floatFromInt(k)) / LEANING_STEPS;
                var hi = geometry.TWO_PI * @as(f64, @floatFromInt(k + 1)) / LEANING_STEPS;
                const from = before;
                const to = q.slope(hi);
                before = to;
                if (from != 0 and !((from < 0) != (to < 0))) continue;
                if (from == 0) hi = lo;
                while (true) {
                    const t = middleOf(lo, hi);
                    if (t <= lo or t >= hi) break;
                    if ((q.slope(t) < 0) == (from < 0)) lo = t else hi = t;
                }
                const way = vec.add(vec.scale(v, @cos(lo)), vec.scale(u, @sin(lo)));
                const across = if (facing) vec.neg(way) else way;
                if (!self.holds(way) or !other.holds(across)) continue;
                const p = q.at(lo);
                const d = std.math.hypot(p[0], p[1]);
                if (least == null or d < least.?) least = d;
            }
        }
        return least;
    }

    /// Whether the arc holds its circle's place out along `way`.
    fn holds(self: Leaning, way: Vec3) bool {
        const arc = self.item.arc.?;
        return self.whole or arc.holds(arc.circle.project(vec.addScaled(arc.circle.c, way, arc.circle.r)));
    }
};

fn middleOf(a: f64, b: f64) f64 {
    return a + (b - a) / 2;
}

/// How many times the largest limit a pair of edges is passed over at, unmeasured (`nearestOf`).
const PASSED_OVER = 2;

/// What a search for near features found so far (`nearestOf`): the pair farthest inside its
/// limit (`closer`), and the pairs refused by their distance, when they are asked for.
const Found = struct {
    best: ?Near = null,
    band: f64,
    parted: ?*Parted,

    /// Features `a` and `b`, `d` apart, which the minimum feature size keeps `within`.
    fn pair(self: *Found, d: f64, within: f64, a: Feature, b: Feature) Error!void {
        return self.pairBy(.edges, d, within, a, b);
    }

    /// `pair`, `by` what may join the two (`Parted.joined`).
    fn pairBy(self: *Found, by: Parted.By, d: f64, within: f64, a: Feature, b: Feature) Error!void {
        try closer(&self.best, d, within, self.band, a.entity(), b.entity());
        if (self.parted) |parted| try parted.ask(by, d, a, b);
    }
};

/// Whether two edges have the same two ends.
fn spansOneChord(x: [2]types.VertexIndex, y: [2]types.VertexIndex) bool {
    return x[0] != x[1] and (x[0] == y[0] and x[1] == y[1] or x[0] == y[1] and x[1] == y[0]);
}

/// How wide the lens between two edges with the same two ends is, across the sweep `along` when
/// they are swept leaning: a line or an arc is alike either side of the middle of its chord, so the
/// two are farthest apart at their middles.
fn lensWidth(body: *const Body, a: Item, b: Item, along: ?Vec3) f64 {
    const between = vec.sub(b.middle(body), a.middle(body));
    const d = along orelse return vec.length(between);
    // Across the wall's own sides, which hold the chord and the sweep
    const across = vec.normalized(vec.cross(vec.sub(body.point(a.ends[1]), body.point(a.ends[0])), d)) orelse return vec.length(between);
    return @abs(vec.dot(between, across));
}

/// A straight edge or an arc as `nearest` takes it: its first edge, its two ends, and the arc
/// (`arcItem`), null for a straight one.
const Item = struct {
    edge: types.EdgeIndex,
    ends: [2]types.VertexIndex,
    arc: ?distance.Arc,

    fn gap(self: Item, body: *const Body) f64 {
        return incidence.edgeGap(body.vertex(self.ends[0]).gap, body.vertex(self.ends[1]).gap);
    }

    /// Whether the two share a vertex.
    fn meets(self: Item, other: Item) bool {
        return self.ends[0] == other.ends[0] or self.ends[0] == other.ends[1] or self.ends[1] == other.ends[0] or self.ends[1] == other.ends[1];
    }

    /// The edge as a run asked beside a feature (`query/beside.zig`).
    fn run(self: Item, body: *const Body) beside.Run {
        return if (self.arc) |arc| .{ .arc = arc } else .{ .segment = .{ body.point(self.ends[0]), body.point(self.ends[1]) } };
    }

    fn middle(self: Item, body: *const Body) Vec3 {
        return if (self.arc) |arc| arc.circle.eval((arc.from + arc.to) / 2) else vec.lerp(body.point(self.ends[0]), body.point(self.ends[1]), 0.5);
    }
};

/// One of a near pair's two features.
const Feature = union(enum) {
    vertex: types.VertexIndex,
    edge: Item,
    face: types.FaceIndex,

    fn entity(self: Feature) diagnostics.EntityRef {
        return switch (self) {
            .vertex => |v| .of(.vertex, @backingInt(v)),
            .edge => |e| .of(.edge, @backingInt(e.edge)),
            .face => |f| .of(.face, @backingInt(f)),
        };
    }

    /// The vertices the feature ends at, a vertex itself; a face's corners are asked of it.
    fn ends(self: *const Feature) []const types.VertexIndex {
        return switch (self.*) {
            .vertex => |*v| v[0..1],
            .edge => |*e| &e.ends,
            .face => &.{},
        };
    }

    /// An edge's end other than `v`, null for any other feature.
    fn otherEnd(self: Feature, v: types.VertexIndex) ?types.VertexIndex {
        return switch (self) {
            .edge => |e| if (e.ends[0] == v) e.ends[1] else e.ends[0],
            .vertex, .face => null,
        };
    }

    /// The feature as a run is measured from it (`query/beside.zig`): of a planar face its plane.
    fn measure(self: Feature, body: *const Body) beside.Feature {
        return switch (self) {
            .vertex => |v| .{ .point = .{ .p = body.point(v) } },
            .edge => |e| switch (e.run(body)) {
                .arc => |arc| .{ .arc = arc },
                .segment => |s| .{ .segment = s },
            },
            .face => |f| .{ .plane = planar_faces.planeOf(planar_faces.frameOf(body, f).?) },
        };
    }

    /// How far `p` lies from the feature: from a face's plane, a corner of which `p` is joined
    /// to (`Parted.joined`).
    fn from(self: Feature, body: *const Body, p: Vec3) f64 {
        return self.measure(body).from(p);
    }
};

/// The nearest pair of features of one solid that do not meet and are nearer than the
/// intersection tolerance (or that to rounding): the solid touches itself there (`pinched`),
/// whichever features they are, by the distance `nearest` measures. That distance alone, with
/// no gap: a gap widens what is read as touching, which is the faces' rule's, and a boolean's
/// result whose parts are 2.5 zones apart, a vertex of each half a zone off its edge, is no
/// thinner for it (21 sound results of 6,095 were refused with the gaps).
///
/// The faces' rule alone (`pairIn`) passes a touch that lies on the boundaries of both faces,
/// since faces that share an edge or a corner meet so, and never asked whether these two do:
/// two corners, a corner and an edge, or two edges of one solid 0.5 to 2 zones apart were made
/// by every maker, and the boolean refused the same shapes (find nu, the audit of thin
/// features of 2026-12-27, D2; with arcs D4).
///
/// Two solids may touch at a point or along their edges, so features of two are no pair here;
/// an edge lying over the other's face is the faces' rule's (`planar_faces.meet`). Nor are two
/// features one edge joins that are near each other where it joins them (`joined`): the two
/// sides of a sharp corner, whose faces the fold and the sliver rules read. A corner is let off
/// only where it opens past the limit, however far from its tip (`isStrip`), and two edges with the
/// same two ends never: they are as wide apart as a lens is at its middle (`lensWidth`).
const Parted = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    smooth: ?Smooth = null,
    solids: ?Solids = null,
    decide: incidence.Decider,
    options: diagnostics.Options,
    diag: *Diagnostics,
    best: ?Near = null,
    /// The edges about each vertex, found on first asking: a body has few pairs so near, most
    /// none.
    edges: Joints = .{},
    /// The seams that end at each vertex, which say what solid it is of where no edge does: the tip of a
    /// cone turned whole.
    seams: Joints = .{},
    /// The generators of faces turned about an axis and the lines square to it between them
    /// (`turnedNear`, `radials`), which join two generators as the profile's edges do on a part
    /// turn's cap.
    turned: Joints = .{},

    /// What may join two features: an edge, a generator in their half plane, or nothing, for two
    /// round sides asked only inside their arcs (`leaningNear`).
    const By = enum { edges, turned, none };

    fn of(allocator: std.mem.Allocator, body: *const Body, tol: Tolerance, options: diagnostics.Options, diag: *Diagnostics) Parted {
        return .{ .allocator = allocator, .body = body, .decide = .{ .tol = tol, .scale = checker.extentOf(body) }, .options = options, .diag = diag };
    }

    fn deinit(self: *Parted) void {
        if (self.smooth) |*s| s.deinit(self.allocator);
        if (self.solids) |*s| s.deinit(self.allocator);
        self.edges.deinit(self.allocator);
        self.seams.deinit(self.allocator);
        self.turned.deinit(self.allocator);
    }

    fn forgetTurned(self: *Parted) void {
        self.turned.deinit(self.allocator);
        self.turned = .{};
    }

    /// Features `a` and `b`, `d` apart.
    fn ask(self: *Parted, by: By, d: f64, a: Feature, b: Feature) Error!void {
        const limit = self.decide.tol.xsect;
        if (self.decide.within(d, limit) == .apart) return;
        if (self.best) |kept| if (!(d < kept.distance)) return;
        try self.prepare();
        if (!self.oneSolid(a, b) or try self.joined(by, d, a, b, limit)) return;
        self.best = .{ .distance = d, .limit = limit, .a = a.entity(), .b = b.entity() };
    }

    fn prepare(self: *Parted) Error!void {
        if (self.solids != null) return;
        const b = self.body;
        self.solids = try Solids.init(self.allocator, b, self.options, self.diag);
        self.smooth = try Smooth.init(self.allocator, b);
        var items: std.ArrayList(Item) = .empty;
        defer items.deinit(self.allocator);
        var seams: std.ArrayList(Item) = .empty;
        defer seams.deinit(self.allocator);
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone or e.flags.degenerate or e.coedge == .none) continue;
            if (e.flags.seam) {
                try seams.append(self.allocator, .{ .edge = .of(i), .ends = .{ e.start, e.end }, .arc = null });
                continue;
            }
            if (e.curve.kind == .circle) {
                const arc = arcItem(b, &self.smooth.?, @intCast(i)) orelse continue;
                try items.append(self.allocator, .{ .edge = .of(i), .ends = .{ arc.start, arc.end }, .arc = arc.arc });
            } else try items.append(self.allocator, .{ .edge = .of(i), .ends = .{ e.start, e.end }, .arc = null });
        }
        try self.edges.find(self.allocator, items.items, b.vertices.items.len);
        try self.seams.find(self.allocator, seams.items, b.vertices.items.len);
    }

    fn at(self: *const Parted, v: types.VertexIndex) []const Joint {
        return self.edges.at(v);
    }

    /// Whether the two are of one solid: a vertex two solids touch at is of both.
    fn oneSolid(self: *const Parted, a: Feature, b: Feature) bool {
        return switch (a) {
            .vertex => |v| for ([_][]const Joint{ self.at(v), self.seams.at(v) }) |joints| {
                for (joints) |joint| if (self.holds(edgeShell(self.body, @backingInt(joint.item.edge)), b)) return true;
            } else false,
            .edge => |e| self.holds(edgeShell(self.body, @backingInt(e.edge)), b),
            .face => |f| self.holds(self.body.face(f).shell, b),
        };
    }

    fn holds(self: *const Parted, shell: types.ShellIndex, b: Feature) bool {
        return switch (b) {
            .vertex => |v| for ([_][]const Joint{ self.at(v), self.seams.at(v) }) |joints| {
                for (joints) |joint| if (self.solids.?.same(shell, edgeShell(self.body, @backingInt(joint.item.edge)))) return true;
            } else false,
            .edge => |e| self.solids.?.same(shell, edgeShell(self.body, @backingInt(e.edge))),
            .face => |f| self.solids.?.same(shell, self.body.face(f).shell),
        };
    }

    /// Whether one edge joins the two and they are near each other all along it, every point of it
    /// within `limit` of one of them (`joins`: of a face by its plane, past the face too, where the side has
    /// parted from it), and past it they part. A
    /// chord across a disc joins the arc to its own far end nowhere near it, and a wall
    /// between the two is one as between any others, and so is one whose sides are near each other
    /// all along: a slanting wall cut off square was let through as a blunt corner. A side that
    /// leaves and comes back (`parts`) has a neck where it does, one that bends nearer before it has left has
    /// one too (`bendsNearer`, of an edge `d` from `b`), and where it is near again at its other end, a
    /// corner of its own closes it there. Nor is a corner let off that closes again before it opens
    /// (`isStrip`).
    fn joined(self: *Parted, by: By, d: f64, a: Feature, b: Feature, limit: f64) Error!bool {
        const body = self.body;
        const joints = switch (by) {
            .edges => &self.edges,
            .turned => turned: {
                if (self.turned.starts.len == 0) try self.turned.find(self.allocator, self.turned.items, body.vertices.items.len);
                break :turned &self.turned;
            },
            .none => return false,
        };
        for (a.ends()) |near| for (joints.at(near)) |joint| {
            if (!try self.joins(joint, near, a, b, limit)) continue;
            if (!try self.parts(joints, a, near, b, joint, limit)) continue;
            if (!try self.parts(joints, b, joint.far, a, .{ .far = near, .item = joint.item }, limit)) continue;
            switch (a) {
                .vertex => |v| return !try self.isStrip(joints, by, v, b, limit),
                .edge => |e| if (self.bendsNearer(e, b, .{ near, joint.far }, d)) continue,
                .face => {},
            }
            return true;
        };
        return switch (a) {
            .edge => |e| b == .face and try self.joinedBySide(e, b.face, limit),
            .vertex, .face => false,
        };
    }

    /// Whether edge `a`, `d` from `b` where it is nearest, and `b` come nearer each other farther on than at
    /// `joint`, the ends of the edge that joins them: bent, one of them an arc, towards the other, with the
    /// other in its plane. A flat face an arc bends to is asked of by its edges. A sweep's side leaning over
    /// an arc from the corner's tip is nearer it farther on too, at a corner that opens.
    fn bendsNearer(self: *const Parted, a: Item, b: Feature, joint: [2]types.VertexIndex, d: f64) bool {
        const body = self.body;
        const apart = @min(b.from(body, body.point(joint[0])), (Feature{ .edge = a }).from(body, body.point(joint[1])));
        if (self.decide.within(d, apart) != .same) return false;
        const arc, const other = switch (b) {
            .edge => |e| if (a.arc) |arc| .{ arc, e } else .{ e.arc orelse return false, a },
            .vertex, .face => return false,
        };
        const n = arc.circle.normal();
        const off = beside.farthest(other.run(body), .{ .plane = .{ .n = n, .d = vec.dot(n, arc.circle.c) } }).?;
        return self.decide.onPlane(off, other.gap(body)) != .apart;
    }

    /// Whether `joint`, which leaves `a` at `near`, runs to an end of `b` within `limit` of one of the two all
    /// along, and they are near each other there: two that are not, and are past that edge, have a neck between
    /// them. A wedge's ridge through a box's edge leaves two skew edges 2.1 zones apart at the edge that joins
    /// them and 1.5 farther on, all that holds the two together.
    fn joins(self: *const Parted, joint: Joint, near: types.VertexIndex, a: Feature, b: Feature, limit: f64) Error!bool {
        if (!try self.endsAt(b, joint.far)) return false;
        const apart = @min(b.from(self.body, self.body.point(near)), a.from(self.body, self.body.point(joint.far)));
        return self.decide.within(apart, limit) != .apart and try self.keepsTo(joint.item, beside.Few{ .items = &.{ a.measure(self.body), b.measure(self.body) } }, limit);
    }

    /// Whether `v` ends feature `b`, or is a corner of it.
    fn endsAt(self: *const Parted, b: Feature, v: types.VertexIndex) Error!bool {
        return switch (b) {
            .vertex, .edge => std.mem.indexOfScalar(types.VertexIndex, b.ends(), v) != null,
            .face => |f| try self.isCorner(f, v),
        };
    }

    /// Whether `side`, which `joint` joins at its end `near` to an end of `to`, leaves the two from
    /// there and comes back nowhere, or where another edge joins the other ends of the two alone: a corner of
    /// its own closes it there. One that stays with `to` to its other end is the
    /// side of a thin wall, whatever way the wall is cut off here, but where it only crosses the tip `to`
    /// starts from. Near the edge that joins them alone, it is that edge's to ask of.
    fn parts(self: *const Parted, joints: *const Joints, side: Feature, near: types.VertexIndex, to: Feature, joint: Joint, limit: f64) Error!bool {
        const other = side.otherEnd(near) orelse return true;
        const body = self.body;
        const between = (Feature{ .edge = joint.item }).measure(body);
        switch (try self.courseOf(side.edge, near, to, &.{between}, limit) orelse return false) {
            .leaves => return true,
            .keeps => return self.decide.within(to.from(body, body.point(other)), limit) == .apart or isTip(joints, joint.far, other),
            .closes => if (self.decide.within(to.from(body, body.point(other)), limit) == .apart) return true,
            .returns => {},
        }
        for (joints.at(other)) |second| {
            if (second.item.edge == joint.item.edge or !try self.joins(second, other, side, to, limit)) continue;
            // Beside that edge too, it is near in two stretches, one at either joint: in a third between them
            // lies a neck, as of two rims joined at both ends, one leaning in the other, half a turn on
            if (try self.courseOf(side.edge, near, to, &.{ between, (Feature{ .edge = second.item }).measure(body) }, limit) == .closes) return true;
        }
        return false;
    }

    /// The course of `side` from its end `near` beside `to` and `joints`, edges that join the two; null where
    /// one has no closed form.
    fn courseOf(self: *const Parted, side: Item, near: types.VertexIndex, to: Feature, joints: []const beside.Feature, limit: f64) Error!?beside.Course {
        const last = side.ends[0] != near;
        const run = side.run(self.body);
        switch (to) {
            .face => |f| return beside.course(self.allocator, self.decide, run, last, self.regionOf(f, joints), limit, self.diag),
            .vertex, .edge => {
                var all: [3]beside.Feature = undefined;
                all[0] = to.measure(self.body);
                @memcpy(all[1..][0..joints.len], joints);
                return beside.course(self.allocator, self.decide, run, last, beside.Few{ .items = all[0 .. 1 + joints.len] }, limit, self.diag);
            },
        }
    }

    /// Planar face `f`'s region, and `with` beside it.
    fn regionOf(self: *const Parted, f: types.FaceIndex, with: []const beside.Feature) beside.Region {
        return .{ .allocator = self.allocator, .body = self.body, .f = f, .plane = planar_faces.planeOf(planar_faces.frameOf(self.body, f).?), .with = with };
    }

    /// Whether every point of `item` is within `limit` of one of `features` (`beside.keeps`).
    fn keepsTo(self: *const Parted, item: Item, features: anytype, limit: f64) Error!bool {
        return measured(self.body, item) and try beside.keeps(self.decide, item.run(self.body), features, limit, self.diag) != .apart;
    }

    /// Whether `v` ends a side of a corner that opens, beside planar face `f`, the corner's other
    /// side: `joined`'s answer, which the faces' rules read too, so that a corner of the same two
    /// sides is one whether its faces are flat or round. A corner extruded, or turned with its
    /// long side square to the axis, was refused for faces lying on each other, and made turned
    /// any other way (find ue). One face at `v` alone is a side (`oneSide`): two close the corner, and
    /// three are a flat tetrahedron's over its base. On `f` to rounding `v` ends none: the side lies on it,
    /// a fin of no thickness. Over it by less than the zone it does, as by more: the limit alone says
    /// what is near, for a round face as for a flat one, and the plain corner of the same angle opens too.
    fn endsSide(self: *Parted, v: types.VertexIndex, f: types.FaceIndex) Error!bool {
        if (self.liesOn(v, f)) return false;
        try self.prepare();
        const limit = incidence.reach(self.decide.tol, self.body.vertex(v).gap);
        return try self.joined(.edges, 0, .{ .vertex = v }, .{ .face = f }, limit) and try self.oneSide(v, f, limit);
    }

    fn liesOn(self: *const Parted, v: types.VertexIndex, f: types.FaceIndex) bool {
        return self.decide.within((Feature{ .face = f }).from(self.body, self.body.point(v)), 0) != .apart;
    }

    /// Whether one face about `v` is the side of a corner with planar face `f` that `v` ends, and every
    /// other leaves `f`: of the edges at `v` no two of another face keep within `limit` of `f`'s plane, and of the
    /// side's two, one runs back to a corner of `f` and the other along the side's own end. A facet of a
    /// hull whose two run back to `f` is no side: its neighbours lean every way, and the hull may be
    /// a neck 1.2 zones thick beside it.
    fn oneSide(self: *const Parted, v: types.VertexIndex, f: types.FaceIndex, limit: f64) Error!bool {
        const joints = self.at(v);
        var found = false;
        for (joints, 0..) |one, i| {
            if (!try self.staysNear(one.item, f, limit)) continue;
            for (joints[i + 1 ..]) |other| {
                if (!try self.staysNear(other.item, f, limit)) continue;
                for (facesOf(self.body, one.item.edge)) |face| {
                    const side = face orelse continue;
                    if (side == f or !bounds(self.body, other.item.edge, side)) continue;
                    if (found or try self.isCorner(f, one.far) == try self.isCorner(f, other.far) or !try self.shareEdge(side, f)) return false;
                    found = true;
                }
            }
        }
        return found;
    }

    /// Whether `item` lies within `limit` of planar face `f`'s plane all along, past the face too: what it
    /// bounds then lies along the plane, where `keepsNear` asks whether it lies by the face.
    fn staysNear(self: *const Parted, item: Item, f: types.FaceIndex, limit: f64) Error!bool {
        return self.keepsTo(item, beside.Few{ .items = &.{(Feature{ .face = f }).measure(self.body)} }, limit);
    }

    fn shareEdge(self: *const Parted, f: types.FaceIndex, g: types.FaceIndex) Error!bool {
        var loops = traverse.Loops.init(self.body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(self.body, l);
            while (it.next() catch return corrupt(self.diag)) |c| if (bounds(self.body, self.body.coedge(c).edge, g)) return true;
        }
        return false;
    }

    /// `endsSide` of an arc whose ends' larger gap is `gap`; an end on `f` is refused as that corner.
    fn endsRoundSide(self: *Parted, item: Item, f: types.FaceIndex, gap: f64) Error!bool {
        try self.prepare();
        return self.joinedBySide(item, f, incidence.reach(self.decide.tol, gap));
    }

    /// Whether planar face `f`, lying in the plane of planar face `g`, is a side of a corner that
    /// opens from an edge it shares with `g`: each of its corners is one of `g`'s or ends the side, and
    /// some do (two faces on the same corners are back to back).
    fn isSide(self: *Parted, smooth: *const Smooth, f: types.FaceIndex, g: types.FaceIndex) Error!bool {
        const body = self.body;
        if (!try self.shareEdge(f, g)) return false;
        try self.prepare();
        var ends = false;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            if (body.loop(l).vertex != .none) return false;
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const v = body.coedgeStart(c);
                if (smooth.decidesNothing(v)) continue;
                if (try self.isCorner(g, v)) continue;
                if (!try self.endsSide(v, g)) return false;
                ends = true;
            }
        }
        return ends;
    }

    /// Whether `piece`, where face `g` meets planar face `f` inside it, lies along the end of a side of a
    /// corner between `f` and another face: a straight edge of `g`, on one side of `f`, each of
    /// whose ends ends the side or is past reach of `f`, where the corner is open.
    fn sideEnds(self: *Parted, piece: Piece, f: types.FaceIndex, g: types.FaceIndex) Error!bool {
        try self.prepare();
        const body = self.body;
        const points = pointsOf(piece);
        const plane = planar_faces.planeOf(planar_faces.frameOf(body, f).?);
        var loops = traverse.Loops.init(body, g);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            edges: while (it.next() catch return corrupt(self.diag)) |c| {
                const edge = body.edge(body.coedge(c).edge);
                if (edge.curve.kind != .line) continue;
                const p = body.point(edge.start);
                const q = body.point(edge.end);
                for (points.items[0..points.count]) |on| {
                    if (self.decide.within(incidence.segmentDistance(p, q, on.p), incidence.reach(self.decide.tol, on.gap)) == .apart) continue :edges;
                }
                if ((plane.height(p) > 0) != (plane.height(q) > 0)) continue;
                var ending = false;
                for ([_]types.VertexIndex{ edge.start, edge.end }) |v| {
                    if (try self.endsSide(v, f)) ending = true else if (self.decide.onPlane(plane.height(body.point(v)), body.vertex(v).gap) != .apart) continue :edges;
                }
                if (ending) return true;
            }
        }
        return false;
    }

    /// Whether one of the two faces at arc `item`, level over planar face `f`, is a side of a corner
    /// that opens from an edge it shares with `f`: an edge of it, a seam too, runs from the arc to
    /// a corner of `f` within `limit` of `f`. The arc and the edge shared are swept from the ends of
    /// that one, so it says the whole. Where both do, the corner closes again: a slit.
    fn joinedBySide(self: *const Parted, item: Item, f: types.FaceIndex, limit: f64) Error!bool {
        const body = self.body;
        const arc = item.arc orelse return false;
        const plane = planar_faces.planeOf(planar_faces.frameOf(body, f) orelse return false);
        const heights = curve_surface.heights(.{ .circle = arc.circle }, arc.from, arc.to, plane);
        if (self.decide.within(@max(-heights.least, heights.greatest), limit) == .apart) return false;
        var sides: usize = 0;
        for (facesOf(body, item.edge)) |face| {
            const side = face orelse return false;
            if (!try self.shareEdge(side, f)) continue;
            var runs = false;
            var loops = traverse.Loops.init(body, side);
            while (loops.next() catch return corrupt(self.diag)) |l| {
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(self.diag)) |c| {
                    runs = runs or try self.runsDown(body.coedge(c).edge, item, f, limit);
                }
            }
            sides += @intFromBool(runs);
        }
        return sides == 1;
    }

    /// Whether edge `e` runs from an end of `item` to a corner of face `f` within `limit` of its plane.
    fn runsDown(self: *const Parted, e: types.EdgeIndex, item: Item, f: types.FaceIndex, limit: f64) Error!bool {
        const body = self.body;
        const edge = body.edge(e);
        if (edge.flags.degenerate or edge.start == edge.end) return false;
        const down: Item = .{ .edge = e, .ends = .{ edge.start, edge.end }, .arc = if (edge.curve.kind == .circle) .{ .circle = body.geometry.curve(edge.curve).circle, .from = edge.t0, .to = edge.t1 } else null };
        if (!down.meets(item) or !try self.staysNear(down, f, limit)) return false;
        for (down.ends) |v| {
            if (v != item.ends[0] and v != item.ends[1]) return self.cornersFace(f, v);
        }
        return false;
    }

    /// Whether `v` is on face `f`'s boundary, a smooth vertex of a whole circle too.
    fn cornersFace(self: *const Parted, f: types.FaceIndex, v: types.VertexIndex) Error!bool {
        return (planar_faces.VertexOf{ .body = self.body, .v = v }).bounds(self.body, f, self.diag);
    }

    /// Whether the corner between feature `b` and vertex `v`, which an edge joins to an end of `b`,
    /// closes again and never opens past `limit`: two edges from `v` lie within the limit of `b` all
    /// along and end at two corners of it, a slit of three corners, and the solid, or the room beside
    /// it, is as thin going down from there (`isWall`). A corner whose side ends beside the other and
    /// turns away there opens, however long the side is: it parts sooner than the plain corner of the
    /// same angle, which is no fault at any.
    fn isStrip(self: *const Parted, joints: *const Joints, by: By, v: types.VertexIndex, b: Feature, limit: f64) Error!bool {
        var first: ?types.VertexIndex = null;
        for (joints.at(v)) |joint| {
            if (!try self.runsAlong(joint, b, limit)) continue;
            const corner = first orelse {
                first = joint.far;
                continue;
            };
            // A half plane of a turn holds the profile's sides alone, which say all
            if (corner != joint.far) return by == .turned or try self.isWall(v, b, limit);
        }
        return false;
    }

    /// Whether the edges from vertex `v` that do not run along `b` keep within `limit` of a face at
    /// `b` they do not bound, as the uprights of a slit keep to the slit's other side. One that leaves
    /// says that there is no wall: beside a facet narrower than the limit two faces of a hull part,
    /// and from the corner of a thin triangle a flat is cut in the other edges run off over the flat.
    /// Nor is there one where there is no such edge, a side only bending at `v` between two faces.
    fn isWall(self: *const Parted, v: types.VertexIndex, b: Feature, limit: f64) Error!bool {
        const faces: [2]?types.FaceIndex = switch (b) {
            .vertex => return false,
            .edge => |e| facesOf(self.body, e.edge),
            .face => |f| .{ f, null },
        };
        var down = false;
        joints: for (self.at(v)) |joint| {
            if (try self.runsAlong(joint, b, limit)) continue;
            down = true;
            for (faces) |face| {
                const f = face orelse continue;
                if (!bounds(self.body, joint.item.edge, f) and try self.keepsNear(joint.item, f, limit)) continue :joints;
            }
            return false;
        }
        return down;
    }

    /// Whether `joint` ends at a corner of `b` and lies within `limit` of it all along, of a face of its plane.
    fn runsAlong(self: *const Parted, joint: Joint, b: Feature, limit: f64) Error!bool {
        return b != .vertex and try self.endsAt(b, joint.far) and try self.keepsTo(joint.item, beside.Few{ .items = &.{b.measure(self.body)} }, limit);
    }

    /// Whether `item` lies within `limit` of face `f` all along: of a planar face's region, whose
    /// plane goes on past it, and of a curved one's surface, which a seam cuts in two faces.
    fn keepsNear(self: *const Parted, item: Item, f: types.FaceIndex, limit: f64) Error!bool {
        const body = self.body;
        if (planar_faces.frameOf(body, f) != null) return self.keepsTo(item, self.regionOf(f, &.{}), limit);
        const surface: beside.Feature = .{ .surface = .{ .of = body.geometry.surface(body.face(f).surface), .approx = body.tol.approx } };
        return self.keepsTo(item, beside.Few{ .items = &.{surface} }, limit);
    }

    /// Whether `tip`, which an edge joins to one end of a feature, has an edge to its other end
    /// `beyond` too: the feature crosses the sharp corner there. A cone's rim 1.5 zones about the
    /// axis its apex is on is one, and so is a thin triangle a flat is cut in, however long: a
    /// sound box was refused by where such a cut's corners lay, while the feature had to be the
    /// triangle's shortest side (the review of 2026-12-29).
    fn isTip(joints: *const Joints, tip: types.VertexIndex, beyond: types.VertexIndex) bool {
        for (joints.at(beyond)) |joint| if (joint.far == tip) return true;
        return false;
    }

    /// Whether `v` is a corner of face `f`: one of the faces about it.
    fn isCorner(self: *const Parted, f: types.FaceIndex, v: types.VertexIndex) Error!bool {
        for (self.at(v)) |joint| {
            if (bounds(self.body, joint.item.edge, f)) return true;
        }
        return false;
    }

    /// What was found, refused: `pinched`, at the limit to rounding `at_tolerance` (D27).
    fn refuse(self: *const Parted) Error!void {
        const near = self.best orelse return;
        return switch (self.decide.within(near.distance, near.limit)) {
            .apart => {},
            .same => self.diag.fail(error.Degenerate, .{ .code = .pinched, .entity = near.a, .label = PARTED_LABEL, .measured = near.distance, .threshold = near.limit }),
            .at_tolerance => |c| self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = near.a, .label = PARTED_LABEL, .measured = c.measured, .threshold = c.limit }),
        };
    }
};

/// The edges about each vertex, from `starts[v]` to `starts[v + 1]`.
const Joints = struct {
    /// What `find` is to be asked of, for a table found on first asking.
    items: []const Item = &.{},
    starts: []u32 = &.{},
    about: []Joint = &.{},

    fn deinit(self: *Joints, allocator: std.mem.Allocator) void {
        allocator.free(self.starts);
        allocator.free(self.about);
    }

    fn find(self: *Joints, allocator: std.mem.Allocator, items: []const Item, vertices: usize) Error!void {
        self.starts = try allocator.alloc(u32, vertices + 1);
        @memset(self.starts, 0);
        for (items) |item| for (item.ends) |v| {
            self.starts[@backingInt(v) + 1] += 1;
        };
        for (self.starts[1..], self.starts[0..vertices]) |*to, from| to.* += from;
        self.about = try allocator.alloc(Joint, 2 * items.len);
        const filled = try allocator.dupe(u32, self.starts);
        defer allocator.free(filled);
        for (items) |item| for (item.ends, 0..) |v, k| {
            self.about[filled[@backingInt(v)]] = .{ .item = item, .far = item.ends[1 - k] };
            filled[@backingInt(v)] += 1;
        };
    }

    fn at(self: *const Joints, v: types.VertexIndex) []const Joint {
        return self.about[self.starts[@backingInt(v)]..self.starts[@backingInt(v) + 1]];
    }
};

/// An edge (an arc's run) ending at a vertex, and its other end.
const Joint = struct { item: Item, far: types.VertexIndex };

/// A circle's arc as `nearest` takes it: the run across smooth vertices edge `i` is a piece
/// of, between its real vertices, asked from its first edge (null from the others); a piece
/// of a whole circle, which has no real vertex, each its own.
const ArcItem = struct { arc: distance.Arc, start: types.VertexIndex, end: types.VertexIndex };

fn arcItem(body: *const Body, smooth: *const Smooth, i: u32) ?ArcItem {
    const e = body.edges.items[i];
    const circle = body.geometry.curve(e.curve).circle;
    switch (smooth.run(body, i).?) {
        .open => |span| {
            if (smooth.at(e.start)) return null;
            return .{ .arc = .{ .circle = circle, .from = span.from, .to = span.to }, .start = span.start, .end = span.end };
        },
        .whole => return .{ .arc = .{ .circle = circle, .from = e.t0, .to = e.t1 }, .start = e.start, .end = e.end },
    }
}

/// The places of an arc that say how near it comes to a face in `plane`, its ends (vertices,
/// asked as such) aside: where its height over the plane turns and where it crosses the plane
/// between two of those. An arc level with the plane has none to rounding, any point of it
/// saying as much: a circle of a full turn with every planar face of it. `closed`, an arc of a
/// whole circle no vertex decides anything on, is read past its ends, so that a turn where the
/// circle is split is found as anywhere else (D7).
fn arcPlaces(given: distance.Arc, closed: bool, plane: curve_surface.Plane, diag: *Diagnostics) Error!Places {
    var out: Places = .{};
    var arc = given;
    if (closed) {
        arc.from -= PAST_SPLIT;
        arc.to += PAST_SPLIT;
    }
    const curve: curves.Curve = .{ .circle = arc.circle };
    const turns = try curve_surface.turns(curve, arc.from, arc.to, plane, diag);
    var from = arc.from;
    for (turns.slice()) |turn| {
        out.add(arc.circle.eval(turn.t));
        if (try curve_surface.crossingBetween(curve, from, turn.t, plane, turn.highest, diag)) |t| out.add(arc.circle.eval(t));
        from = turn.t;
    }
    const up = if (turns.count == 0) plane.height(arc.circle.eval(arc.to)) > 0 else !turns.items[turns.count - 1].highest;
    if (try curve_surface.crossingBetween(curve, from, arc.to, plane, up, diag)) |t| out.add(arc.circle.eval(t));
    return out;
}

/// `arcPlaces`' points: a circle's turns and a crossing in each piece between, and a caller's own.
const Places = struct {
    points: [2 * curve_surface.MAX_TURNS + 2]Vec3 = undefined,
    count: usize = 0,

    fn add(self: *Places, p: Vec3) void {
        self.points[self.count] = p;
        self.count += 1;
    }

    fn slice(self: *const Places) []const Vec3 {
        return self.points[0..self.count];
    }
};

/// Vertex `v` and one of `nearest`'s edges it does not end, `item`, straight between its ends
/// or a circle's arc, to `found` (`Found.pair`) when near: a straight
/// edge as `straightNear` reads it, an arc by its nearest point within the reach and its
/// ends' larger gap. Read by the edge's curve over its range alone, while the tree boxed it
/// by its vertices, find go's union, its edge's line ending 5e-6 from its vertex with both
/// gaps 0, had a vertex 3.99999999612e-5 from that line against a limit of 4e-5 (4.03e-5
/// from the segment) that was no pair moved 2e3 out and `at_tolerance` in place (find kz);
/// read by the segment alone, a corner 3.5e-5 from an edge's line and past the limit of its
/// segment was no pair, where the paves put it within a boolean's reach of both (Leo,
/// 2026-12-22: the paves' reading, one owner).
fn vertexNear(body: *const Body, found: *Found, item: Item, v: types.VertexIndex, reach: f64) Error!void {
    const p = body.point(v);
    const gap = body.vertex(v).gap;
    if (item.arc) |c| return found.pair(vec.distance(c.nearest(p), p), (reach + gap) + incidence.edgeGap(body.vertex(item.ends[0]).gap, body.vertex(item.ends[1]).gap), .{ .vertex = v }, .{ .edge = item });
    const chord, const line = straightNear(body, item.edge, p, reach, gap);
    try found.pair(chord.distance, chord.limit, .{ .vertex = v }, .{ .edge = item });
    try closer(&found.best, line.distance, line.limit, found.band, .of(.vertex, @backingInt(v)), .of(.edge, @backingInt(item.edge)));
}

/// The readings of a vertex at `p` with gap `gap` and straight edge `edge`, as the paves read
/// a point on a straight edge
/// (`incidence.edgeLimits`, the rule of `Decider.onEdgeOrLine`): the segment between its
/// vertices' points within the reach and both gaps, or its line between their feet within
/// the reach and the vertex's gap, either reading holding (`canonical.either`). Each
/// reading goes to `closer` as the pair, which keeps the one farther inside its limit, so
/// the pair's verdict (`pipeline.featureSize`'s `within`, one band at the body's size) is
/// the two readings' `either`. The one reading of a vertex near a straight edge in
/// `nearest`, the vertex–edge pairs' and a face's boundary's (`boundaryNear`).
fn straightNear(body: *const Body, edge: types.EdgeIndex, p: Vec3, reach: f64, gap: f64) [2]Reading {
    const e = body.edge(edge);
    const p0 = body.point(e.start);
    const p1 = body.point(e.end);
    const limits = incidence.edgeLimits(reach, gap, incidence.edgeGap(body.vertex(e.start).gap, body.vertex(e.end).gap));
    return .{
        .{ .distance = incidence.segmentDistance(p0, p1, p), .limit = limits.chord },
        .{ .distance = incidence.lineDistance(body.geometry.curve(e.curve).line, p0, p1, p), .limit = limits.line },
    };
}

/// One reading of how near two features are, and the least distance it keeps them.
const Reading = struct { distance: f64, limit: f64 };

/// A vertex at `p` with gap `gap` and planar face `f` (`asked`), its foot off the face's
/// inside or its plane past reach (the foot then anywhere), the pair `pair`, to `best`
/// when near: the face's boundary, each straight edge but a degenerate one as
/// `straightNear` reads it, any other edge (a point's among them) by its curve over its
/// range and its ends (`in_face.boundaryEdgeDistance`) and a loop's lone vertex by its point, within the reach
/// and the vertex's gap. Read by every edge's curve, the boundary was a second reading of a
/// vertex near a straight edge: a corner 3.7e-5 from a box's edge's line where its range
/// ran 1.5e-5 past its vertex, past the edge's segment and its line between its vertices'
/// feet, was a pair of the faces the edge bounds (find kz's review, 2026-12-22). The
/// face's own edges, not `nearest`'s tree's: a sweep's profile copies are seams there, no
/// features of their own, and a partial revolve's caps meet across them.
fn boundaryNear(allocator: std.mem.Allocator, body: *const Body, best: *?Near, asked: *const FacesAsked.Asked, f: types.FaceIndex, p: Vec3, reach: f64, gap: f64, band: f64, pair: [2]diagnostics.EntityRef, edges: *std.ArrayList(types.EdgeIndex), diag: *Diagnostics) Error!void {
    const within = reach + gap;
    edges.clearRetainingCapacity();
    if (asked.edges) |*trees| {
        try trees.edgesAt(allocator, p, edges);
        for (trees.lone) |v| try closer(best, vec.distance(body.point(v), p), within, band, pair[0], pair[1]);
    } else {
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            if (body.loop(l).vertex != .none) try closer(best, vec.distance(body.point(body.loop(l).vertex), p), within, band, pair[0], pair[1]);
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| try edges.append(allocator, body.coedge(c).edge);
        }
    }
    for (edges.items) |e| {
        if (body.edge(e).curve.kind == .line and !body.edge(e).flags.degenerate) {
            for (straightNear(body, e, p, reach, gap)) |reading| try closer(best, reading.distance, reading.limit, band, pair[0], pair[1]);
        } else try closer(best, in_face.boundaryEdgeDistance(body, e, p), within, band, pair[0], pair[1]);
    }
}

/// How far apart two of `nearest`'s edges sharing no vertex lie, each straight between its
/// `ends` or a circle's arc: two segments by their nearest points; an arc and a segment or
/// another arc by `distance.arcSegment` and `distance.arcArc`, in whatever planes they lie: a
/// revolve's circles about one axis, an extrusion's caps, the arcs of a part turn's two caps.
/// Without the arcs, a full turn's profile, every vertex of it a circle's smooth one, had no
/// pair at all: a slot 1.5 zones wide across the axis swept two annuli that lay on each
/// other, made, which its check refused (`pinched`), and the same profile extruded or turned
/// part way was refused below the feature size (the audit of curved edges, 2026-12-11).
/// Without the arcs askew, a part turn of a disc a few zones wide beside its axis, its two
/// caps' whole circles as near each other, had none either (find nc).
fn edgesApart(body: *const Body, a: Item, b: Item) f64 {
    const x = a.ends;
    const y = b.ends;
    if (a.arc) |arc_a| {
        if (b.arc) |arc_b| return distance.arcArc(arc_a, arc_b);
        return distance.arcSegment(arc_a, body.point(y[0]), body.point(y[1]));
    }
    if (b.arc) |arc_b| return distance.arcSegment(arc_b, body.point(x[0]), body.point(x[1]));
    return distance.segmentSegment(body.point(x[0]), body.point(x[1]), body.point(y[0]), body.point(y[1])).distance;
}

/// A curved edge's run between two corners of a planar face not in the curve's plane
/// (`curvedBetweenCorners`): the run's first edge, its curve and span between its real
/// vertices, the face and its plane, and how far the run strays from that plane between the
/// two (`curve_surface.farthestHeight`, the measure the rules lie a curve in a plane by:
/// `planar_faces.crossings`, `curvePlane`'s `lies_in`).
const CurvedPair = struct {
    edge: u32,
    curve: curves.Curve,
    span: Smooth.Span,
    face: types.FaceIndex,
    plane: curve_surface.Plane,
    height: f64,
};

/// The seams of `body` a revolved face runs along from one of its circles to the other
/// (the generators D7 splits it at, half a turn apart), as runs across the vertices where seams
/// alone meet (a latitude's, swept from a smooth vertex of the profile), never past a rim, a
/// circle where another face begins: a lens touching a solid at both its rims was read as one
/// arc with the solid's own beside it, and made 0.3 zones thick (find uj). Null when none. A
/// seam lies where the parameterization puts it, but every generator of a face turned about
/// an axis reads alike against a plane square to the axis, so what one says of such a plane is
/// the face's, wherever the seam is: a part turn has the same arc on its caps, an edge, where
/// a full turn has it nowhere else.
fn generators(allocator: std.mem.Allocator, body: *const Body) Error!?Generators {
    const others = try allocator.alloc(bool, body.edges.items.len);
    errdefer allocator.free(others);
    var any = false;
    for (body.edges.items, others) |*e, *other| {
        other.* = generatorAxis(body, e) == null;
        any = any or !other.*;
    }
    if (!any) {
        allocator.free(others);
        return null;
    }
    var smooth = try Smooth.without(allocator, body, others);
    errdefer smooth.deinit(allocator);
    const on_rim = try allocator.alloc(bool, body.vertices.items.len);
    defer allocator.free(on_rim);
    @memset(on_rim, false);
    for (body.edges.items) |*e| {
        if (e.flags.tombstone or e.flags.degenerate or e.flags.seam) continue;
        for ([_]types.VertexIndex{ e.start, e.end }) |v| {
            on_rim[@backingInt(v)] = true;
            smooth.stopAt(v);
        }
    }
    var poles: Generators.Poles = .empty;
    errdefer poles.deinit(allocator);
    for (body.edges.items, others, 0..) |*e, other, i| {
        if (other) continue;
        const surface = body.face(body.loop(body.coedge(e.coedge).loop).face).surface;
        if (surface.kind != .sphere) continue;
        for ([_]types.VertexIndex{ e.start, e.end }) |v| {
            if (smooth.at(v) or on_rim[@backingInt(v)]) continue;
            const pole = try poles.getOrPutValue(allocator, .{ .sphere = surface, .v = v }, .{});
            if (pole.value_ptr.count < 2) pole.value_ptr.seams[pole.value_ptr.count] = @intCast(i);
            pole.value_ptr.count += 1;
        }
    }
    return .{ .others = others, .smooth = smooth, .poles = poles };
}

const Generators = struct {
    /// Which edges are none.
    others: []bool,
    smooth: Smooth,
    /// The seams of each sphere that end at each vertex no run goes on through, no rim's.
    poles: Poles,

    const Pole = struct { seams: [2]u32 = undefined, count: usize = 0 };
    const Poles = std.AutoHashMapUnmanaged(struct { sphere: geometry.SurfaceRef, v: types.VertexIndex }, Pole);

    /// A sphere's arc through its pole: its great circle, and the span from rim to rim.
    const Over = union(enum) { none, other, arc: struct { circle: curves.Circle, span: Smooth.Span } };

    /// The run `span` of generator `i`, from its first edge, with the one half a turn from it on the
    /// same sphere past the pole the two meet at, as one arc of the sphere: read of the sphere, one
    /// record, where the seams' own circles are two whenever their centre lies more than a rounding
    /// beside the axis (find op). `none` where no such one is, a part turn's seam or a ball's from
    /// pole to pole; `other` where the pair is told from the other's first edge.
    fn overPole(self: *const Generators, body: *const Body, i: u32, span: Smooth.Span) Over {
        const surface = body.face(body.loop(body.coedge(body.edges.items[i].coedge).loop).face).surface;
        if (surface.kind != .sphere) return .none;
        const s = body.geometry.surface(surface).sphere;
        const tol = body.tol;
        for ([_]types.VertexIndex{ span.start, span.end }, [_]types.VertexIndex{ span.end, span.start }) |v, rim| {
            const pole = self.poles.get(.{ .sphere = surface, .v = v }) orelse continue;
            if (pole.count != 2) continue;
            const mine: usize = if (self.smooth.firstOf(body, pole.seams[0]) == i) 0 else 1;
            const next = self.smooth.firstOf(body, pole.seams[1 - mine]);
            const beyond = switch (self.smooth.run(body, next) orelse continue) {
                .open => |run| if (run.start == v) run.end else run.start,
                .whole => continue,
            };
            if (next == i or beyond == rim) continue;
            const from = vec.sub(body.point(rim), s.frame.origin);
            const top = vec.sub(body.point(v), s.frame.origin);
            const to = vec.sub(body.point(beyond), s.frame.origin);
            const n = vec.normalized(vec.cross(from, top)) orelse continue;
            const x = vec.normalized(from) orelse continue;
            // Half a turn apart: a turn's part has seams at other angles
            if (!tol.parallel(n, vec.normalized(vec.cross(top, to)) orelse continue) or vec.dot(n, vec.cross(top, to)) < 0) continue;
            if (next < i) return .other;
            return .{ .arc = .{
                .circle = .{ .c = s.frame.origin, .x = x, .y = vec.cross(n, x), .r = s.r },
                .span = .{ .from = 0, .to = angleBetween(from, top) + angleBetween(top, to), .start = rim, .end = beyond },
            } };
        }
        return .none;
    }

    fn angleBetween(a: Vec3, b: Vec3) f64 {
        return trig.atan2(vec.length(vec.cross(a, b)), vec.dot(a, b));
    }

    fn deinit(self: *Generators, allocator: std.mem.Allocator) void {
        self.smooth.deinit(allocator);
        self.poles.deinit(allocator);
        allocator.free(self.others);
    }
};

/// The axis the face of edge `e` is turned about when `e` is a seam along a circle a sphere or
/// a torus is swept from, its plane the axis's (the other seams of the two are latitudes, square
/// to it), else null. A sphere's two, half a turn apart, are one arc through the pole
/// (`Generators.overPole`): a dome's over the disc under it, from the rim to the rim.
fn generatorAxis(body: *const Body, e: *const types.Edge) ?Vec3 {
    if (e.flags.tombstone or e.flags.degenerate or !e.flags.seam or e.coedge == .none or e.curve.kind != .circle) return null;
    const axis = switch (body.geometry.surface(body.face(body.loop(body.coedge(e.coedge).loop).face).surface)) {
        .sphere => |s| s.frame.z,
        .torus => |s| s.frame.z,
        .plane, .cylinder, .cone, .extrusion, .revolution, .nurbs => return null,
    };
    return if (@abs(vec.dot(axis, body.geometry.curve(e.curve).circle.normal())) < GENERATOR_LEAN) axis else null;
}

/// Each curved edge of `body` and each planar face whose corners both its ends are, the
/// face's plane not the curve's (within the angular tolerance), as a `CurvedPair` to
/// `visitor.visit`. A run of arcs across smooth vertices is taken whole, between its real
/// vertices (`Smooth.run`; seams decide nothing): a seam inside such a run left both pieces
/// with an end no face's corner. A face in the curve's plane is a question within that
/// plane (`coplanarOverlap`), not of a height: the faces the curve bounds lie there. A
/// revolved face's generators are asked as its edges are (`generators`): a level lens turned
/// all the way round, its arc nowhere an edge, was made where every part turn of it was
/// refused by its caps' (find nc); against the faces square to the axis alone, where a
/// generator says something of its face and not of where the seam lies: a ball's cap turned
/// 181 degrees, the seam at 180 from pole to pole a degree inside it, 1.75 zones over it in
/// the ball's own material, was refused `below_feature_size` (find ny). No edge is asked against
/// a face it bounds (`bounds`), on whose boundary it lies. Free-form edges are M5's.
fn curvedBetweenCorners(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, smooth: *const Smooth, faces: *FacesAsked, tol: Tolerance, visitor: anytype, diag: *Diagnostics) Error!void {
    var near_items: std.ArrayList(u32) = .empty;
    defer near_items.deinit(allocator);
    var near: collect.Items = .{ .allocator = allocator, .out = &near_items };
    var swept = try generators(allocator, body);
    defer if (swept) |*g| g.deinit(allocator);
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate or e.coedge == .none) continue;
        const runs = if (!e.flags.seam) smooth else if (swept) |*g| (if (g.others[i]) continue else &g.smooth) else continue;
        const axis = generatorAxis(body, &e);
        var curve = body.geometry.curve(e.curve);
        const normal = switch (curve) {
            .line, .nurbs => continue,
            .circle => |c| c.normal(),
            .ellipse => |el| el.normal(),
        };
        // Each run once, from its first edge: a whole circle has no end to be a corner
        if (runs.at(e.start)) continue;
        var span: Smooth.Span = if (runs.run(body, @intCast(i))) |run| switch (run) {
            .open => |span| span,
            .whole => continue,
        } else .{ .from = e.t0, .to = e.t1, .start = e.start, .end = e.end };
        // A sphere's over its pole, from rim to rim
        if (axis != null) {
            switch (swept.?.overPole(body, @intCast(i), span)) {
                .none => {},
                .other => continue,
                .arc => |over| {
                    curve = .{ .circle = over.circle };
                    span = over.span;
                },
            }
        }
        near.out.clearRetainingCapacity();
        index.bvh.query(geometry.Box3.ofPoint(body.point(span.start)), &near, collect.Items.visit);
        try near.done();
        for (near.out.items) |item| {
            const f = index.faces[item];
            if (bounds(body, .of(i), f)) continue;
            const frame = planar_faces.frameOf(body, f) orelse continue;
            if (tol.parallel(frame.z, normal)) continue;
            if (axis) |a| if (!tol.parallel(frame.z, a)) continue;
            const asked = try faces.of(f, diag);
            if (!faces.hasCorner(asked, span.start) or !faces.hasCorner(asked, span.end)) continue;
            const plane = planar_faces.planeOf(frame);
            const height = try curve_surface.farthestHeight(curve, span.from, span.to, plane, diag);
            try visitor.visit(.{ .edge = @intCast(i), .curve = curve, .span = span, .face = f, .plane = plane, .height = height });
        }
    }
}

/// `nearest`'s pair of a curved edge between two corners of a planar face (`CurvedPair`),
/// the distance how far it strays from the face's plane: within the minimum feature size it
/// never leaves the face's reach between where they meet, which the other pairs cannot see,
/// its ends being the face's corners and it no straight edge. A lens of an arc and a line
/// 1.85e-5 across, made by a sketch intersection, extruded: the sweep ran the rules only
/// where its nearest features were near, and none were (find is, the locus session on
/// 21e4f795). An edge near the plane where the face is not is no pair of it (`strayed`): a
/// ball's two caps turned 182 degrees apart, either side of the axis, were one 3.5 zones apart
/// (find ny).
const CurvedNear = struct {
    body: *const Body,
    best: *?Near,
    tol: Tolerance,
    reach: f64,
    band: f64,
    diag: *Diagnostics,

    fn visit(self: *const CurvedNear, pair: CurvedPair) Error!void {
        const gap = incidence.edgeGap(self.body.vertex(pair.span.start).gap, self.body.vertex(pair.span.end).gap);
        const within = self.reach + gap;
        if (!(pair.height < within + self.band)) return;
        const decide: incidence.Decider = .{ .tol = self.tol, .scale = checker.extentOf(self.body) };
        const apart = @max(pair.height, try strayed(self.body, pair, gap, decide, self.diag));
        try closer(self.best, apart, within, self.band, .of(.edge, pair.edge), .of(.face, @backingInt(pair.face)));
    }
};

/// How far the run of `pair` strays from the face over its plane, at least: past the wall
/// through its two ends square to the plane, where the whole of the face lies behind that wall
/// (`Decider.onPlane` of what of its boundary is farthest past it). An arc lies on one side of
/// the line through its ends, in the plane as in space, so it is then over the face nowhere but
/// about them, where the two meet. 0 where some of the face is past the wall, the edge over it
/// or not: the pair is then as near as the plane says. Two caps of a ball always lie so, the wall
/// through the axis and each on one side of it: the one's edge is past the other's wall when
/// they are turned more than a quarter turn apart and less than three.
///
/// The edge's distance alone, not that of the curved face it bounds: a thin rounded bar whose
/// two caps lean apart has its flat side behind both their walls and its round side as near all
/// along. No operation makes one yet; the pair of a planar and a curved face is M5's to measure.
fn strayed(body: *const Body, pair: CurvedPair, gap: f64, decide: incidence.Decider, diag: *Diagnostics) Error!f64 {
    const a = body.point(pair.span.start);
    const b = body.point(pair.span.end);
    const n = vec.normalized(vec.cross(pair.plane.n, vec.sub(b, a))) orelse return 0;
    const d = vec.dot(n, vec.scale(vec.add(a, b), 0.5));
    const sides = curve_surface.heights(pair.curve, pair.span.from, pair.span.to, .{ .n = n, .d = d });
    // Its normal to the side the edge runs on
    const wall: curve_surface.Plane = if (sides.greatest >= -sides.least) .{ .n = n, .d = d } else .{ .n = vec.neg(n), .d = -d };
    const past = @max(sides.greatest, -sides.least);
    // No farther than from the plane, as a lens's arc over its flat side: nothing to add
    if (past <= pair.height) return 0;
    var farthest: f64 = 0;
    var loops = traverse.Loops.init(body, pair.face);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none) farthest = @max(farthest, wall.height(body.point(body.loop(l).vertex)));
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const e = body.edge(body.coedge(c).edge);
            farthest = @max(farthest, curve_surface.heights(body.geometry.curve(e.curve), e.t0, e.t1, wall).greatest);
        }
    }
    return if (decide.onPlane(farthest, gap) == .same) past else 0;
}

/// The rule on curved edges between two corners of a planar face (`CurvedPair`): one lying
/// in the face's plane (`curve_surface.liesIn` within its reach, its ends' gaps widening
/// it: the verdict `crossings` lies an edge in a plane by), over the face (its middle's
/// foot in the face or on its boundary), lies on the face between two of its corners and
/// is no edge of it, the faces it bounds meeting
/// the face away from where they meet it or narrower than the tolerance along its edge
/// (`faces_intersect`, naming a face the curve bounds; at its reach to rounding
/// `at_tolerance`, D27). The faces' pairs cannot read it (M4's rules take planar pairs, and
/// a face lying in another's plane at an angle has no arc in that plane for an arc of its
/// own): find is, a lens of an arc and a line 1.85e-5 across extruded, its cap read in its
/// flat side's plane with the arc's circle flattened into the side's plane as it stood,
/// whose reading of the two faces' overlap then differed by their order with the circle's
/// seam inside the lens. Every pair is asked and its refusal gathered, as `facePairs` does.
const CurvedOnFace = struct {
    body: *const Body,
    tol: Tolerance,
    diag: *Diagnostics,
    refusals: *diagnostics.Refusals,

    fn visit(self: *const CurvedOnFace, pair: CurvedPair) Error!void {
        const mark = diagnostics.Refusals.mark(self.diag);
        self.ask(pair) catch |err| try self.refusals.caught(self.diag, mark, err);
    }

    fn ask(self: *const CurvedOnFace, pair: CurvedPair) Error!void {
        const b = self.body;
        const gap = incidence.edgeGap(b.vertex(pair.span.start).gap, b.vertex(pair.span.end).gap);
        // The verdict `crossings` lies the curve in the plane by, one decision for both
        const verdict = try curve_surface.liesIn(pair.curve, pair.span.from, pair.span.to, pair.plane, incidence.reach(self.tol, gap), self.diag);
        if (verdict == .apart) return;
        const middle = pair.curve.eval((pair.span.from + pair.span.to) / 2);
        if (try planar_faces.place(b, pair.face, middle, gap, self.tol, self.diag) == .outside) return;
        const bounded = b.loop(b.coedge(b.edges.items[pair.edge].coedge).loop).face;
        return switch (verdict) {
            .apart => {},
            .same => self.diag.fail(error.NotValid, .{ .code = .faces_intersect, .entity = .of(.face, @backingInt(bounded)), .measured = @floatFromInt(@backingInt(pair.face)) }),
            .at_tolerance => |c| self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, pair.edge), .label = "a curved edge between two corners of a face, in its plane or not", .measured = c.measured, .threshold = c.limit }),
        };
    }
};

/// The rule on a curved face's corners and arcs: one inside a planar face of its solid that it
/// is no corner of, within the intersection tolerance and the corner's gap of its plane and
/// farther than that from its boundary, is the solid touching itself at a point or along the arc
/// (`pinched`): a cone's apex or a ball's pole in the disc under it, a groove's sharp bottom
/// ring over the floor. The planar faces' pairs find such a corner of
/// theirs (`touching`), and read no curved face (M5), so a body touching itself so passed every
/// rule (find my: a revolve made one). Read as those pairs and the paves read a vertex on a
/// face: its height by `Decider.onPlane`, its place in it by `planar_faces.placed`; at the
/// tolerance to rounding, in the face, refused (`at_tolerance`, D27), the rounding the body's,
/// as `nearRules` found the two near by. The corner's own size says too little of it: a pit
/// at the origin of a body turned about it is computed from the body's numbers. A foot at the
/// tolerance of the boundary is refused so only from inside it: outside the face and on its
/// boundary are one answer (finds lc and le: a disc turned partway about an axis the tolerance
/// off it was refused far out for a corner outside its other cap). By a plain comparison with
/// the reach a pit the tolerance deep was made in one frame of seven and pinched in the others.
/// The corners are a loop's vertices, one alone in its loop as well, but a smooth one's, which a seam puts
/// anywhere along its edge: the arcs across them are asked themselves, whole (`arc`). A corner
/// of the planar face itself is on its boundary, known from
/// the face's corners without a walk of its edges (`FacesAsked.hasCorner`): a plate's every
/// slot has corners on its top. Every corner and arc is asked and the refusals gathered as
/// `facePairs` gathers its pairs', the first by `Code.outranks` reported: a cavity 1.5 zones
/// under the roof and the tolerance over the floor was `pinched` or `at_tolerance` by which the
/// body's numbering asked first, a mirror's outcome not the body's (my's review).
const CornersOnFaces = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    index: *const index_mod.FaceIndex,
    solids: *const Solids,
    parted: *Parted,
    decide: incidence.Decider,
    diag: *Diagnostics,
    /// The planar faces' corners.
    faces: *FacesAsked,
    /// The faces about the corner or arc asked, as the index holds them.
    near: std.ArrayList(u32) = .empty,
    failed: bool = false,
    refusals: diagnostics.Refusals = .{},

    /// A corner or an arc of a curved face, as a refusal and a planar face's corners know it.
    const Asked = struct { shell: types.ShellIndex, gap: f64, ends: [2]types.VertexIndex, entity: diagnostics.EntityRef, label: []const u8, arc: ?Item = null };

    fn visit(self: *CornersOnFaces, item: u32) bool {
        self.near.append(self.allocator, item) catch {
            self.failed = true;
            return false;
        };
        return true;
    }

    /// Asks the corners of every curved face, then every arc: no arc bounds planar faces alone.
    fn all(self: *CornersOnFaces, smooth: *const Smooth, options: diagnostics.Options) Error!void {
        const b = self.body;
        for (self.index.faces) |g| {
            if (planar_faces.frameOf(b, g) != null) continue;
            try options.checkCancel();
            const shell = b.face(g).shell;
            var loops = traverse.Loops.init(b, g);
            while (loops.next() catch return corrupt(self.diag)) |l| {
                if (b.loop(l).vertex != .none) try self.corner(b.loop(l).vertex, shell);
                var it = traverse.Coedges.init(b, l);
                while (it.next() catch return corrupt(self.diag)) |c| {
                    const v = b.coedgeStart(c);
                    if (!smooth.decidesNothing(v)) try self.corner(v, shell);
                }
            }
        }
        for (b.edges.items, 0..) |e, i| {
            if (e.flags.tombstone or e.flags.degenerate or e.flags.seam or e.coedge == .none or e.curve.kind != .circle) continue;
            try self.arc(smooth, @intCast(i));
        }
        return self.refusals.settle(self.diag);
    }

    /// Asks corner `v` of a curved face of `shell` against the planar faces about it.
    fn corner(self: *CornersOnFaces, v: types.VertexIndex, shell: types.ShellIndex) Error!void {
        const p = self.body.point(v);
        const asked: Asked = .{ .shell = shell, .gap = self.body.vertex(v).gap, .ends = .{ v, v }, .entity = .of(.vertex, @backingInt(v)), .label = "a curved face's corner on a face of its solid or not" };
        try self.about(geometry.Box3.ofPoint(p), asked.gap);
        for (self.near.items) |item| {
            const f = self.index.faces[item];
            const plane = self.planeOf(asked, f) orelse continue;
            try self.gather(asked, f, plane, p, false);
        }
    }

    /// Asks the arc whose first edge `i` is, a run across smooth vertices whole, against the
    /// planar faces about it: where it lies in the face's plane within reach, the middle of each
    /// piece the face's boundary cuts it into (`pieceMiddles`); elsewhere its places nearest the
    /// plane (`arcPlaces`). At its reach to rounding both.
    fn arc(self: *CornersOnFaces, smooth: *const Smooth, i: u32) Error!void {
        const b = self.body;
        const e = b.edges.items[i];
        var asked: Asked = .{ .shell = edgeShell(b, i), .gap = 0, .ends = .{ e.start, e.end }, .entity = .of(.edge, i), .label = "a curved face's arc on a face of its solid or not" };
        const circle = b.geometry.curve(e.curve).circle;
        var closed = false;
        const run: distance.Arc = switch (smooth.run(b, i).?) {
            .open => |span| open: {
                if (smooth.at(e.start)) return;
                asked.ends = .{ span.start, span.end };
                asked.gap = incidence.edgeGap(b.vertex(span.start).gap, b.vertex(span.end).gap);
                break :open .{ .circle = circle, .from = span.from, .to = span.to };
            },
            .whole => |whole| closed: {
                if (whole.first != i) return;
                closed = true;
                asked.gap = whole.gap;
                break :closed .{ .circle = circle, .from = whole.from, .to = whole.to };
            },
        };
        asked.arc = .{ .edge = .of(i), .ends = asked.ends, .arc = run };
        try self.about(circle.bounds(run.from, run.to), asked.gap);
        for (self.near.items) |item| {
            const f = self.index.faces[item];
            if (bounds(b, .of(i), f)) continue;
            const plane = self.planeOf(asked, f) orelse continue;
            const curve: curves.Curve = .{ .circle = circle };
            const heights = curve_surface.heights(curve, run.from, run.to, plane);
            // How near the plane it comes at all, first: most faces about an arc are not near it
            const least = if (heights.least <= 0 and heights.greatest >= 0) 0 else @min(@abs(heights.least), @abs(heights.greatest));
            if (self.decide.onPlane(least, asked.gap) == .apart) continue;
            if (self.faces.hasCorner(try self.faces.of(f, self.diag), asked.ends[0]) or self.faces.hasCorner(try self.faces.of(f, self.diag), asked.ends[1])) continue;
            const through = heights.least < 0 and heights.greatest > 0 and self.decide.onPlane(heights.least, asked.gap) == .apart and self.decide.onPlane(heights.greatest, asked.gap) == .apart;
            const level = self.decide.onPlane(@max(-heights.least, heights.greatest), asked.gap);
            if (level != .apart) {
                var places: std.ArrayList(Vec3) = .empty;
                defer places.deinit(self.allocator);
                try pieceMiddles(self.allocator, b, f, plane, run, closed, self.decide.tol.xsect, &places, self.diag);
                for (places.items) |p| try self.gather(asked, f, plane, p, false);
            }
            if (level != .same) {
                const places = try arcPlaces(run, closed, plane, self.diag);
                for (places.slice()) |p| try self.gather(asked, f, plane, p, through);
            }
        }
    }

    /// The faces about `box`, within reach of what is asked there, its gap `gap`, in `near`.
    fn about(self: *CornersOnFaces, box: geometry.Box3, gap: f64) Error!void {
        self.near.clearRetainingCapacity();
        self.index.bvh.query(box.inflated(self.decide.reachOf(incidence.reach(self.decide.tol, gap))), self, visit);
        if (self.failed) return error.OutOfMemory;
    }

    /// Face `f`'s plane, when it is a planar face of the solid of what is asked.
    fn planeOf(self: *const CornersOnFaces, asked: Asked, f: types.FaceIndex) ?curve_surface.Plane {
        const frame = planar_faces.frameOf(self.body, f) orelse return null;
        const shell = self.body.face(f).shell;
        if (asked.shell != shell and !self.solids.same(asked.shell, shell)) return null;
        return planar_faces.planeOf(frame);
    }

    /// `p` of what is asked against face `f` in `plane`, its refusal gathered: `through`, the arc
    /// passes from one side of the face to the other there.
    fn gather(self: *CornersOnFaces, asked: Asked, f: types.FaceIndex, plane: curve_surface.Plane, p: Vec3, through: bool) Error!void {
        const mark = diagnostics.Refusals.mark(self.diag);
        self.ask(asked, f, plane, p, through) catch |err| try self.refusals.caught(self.diag, mark, err);
    }

    fn ask(self: *CornersOnFaces, asked: Asked, f: types.FaceIndex, plane: curve_surface.Plane, p: Vec3, through: bool) Error!void {
        const b = self.body;
        const verdict = self.decide.onPlane(plane.height(p), asked.gap);
        if (verdict == .apart or self.faces.hasCorner(try self.faces.of(f, self.diag), asked.ends[0])) return;
        const foot = vec.addScaled(p, plane.n, -plane.height(p));
        switch (try planar_faces.placed(b, .own, f, foot, asked.gap, self.decide.tol, self.diag)) {
            .inside => {},
            .outside, .boundary => return,
            // On the boundary or not says something of a foot inside alone
            .at_tolerance => if (try in_face.byLoops(b, f, foot, null, self.diag) != .inside) return else {
                _ = try planar_faces.place(b, f, foot, asked.gap, self.decide.tol, self.diag);
            },
        }
        // Where a side of a corner ends beside the face, its other side, and turns away
        if (if (asked.arc) |item| !through and try self.parted.endsRoundSide(item, f, asked.gap) else try self.parted.endsSide(asked.ends[0], f)) return;
        return switch (verdict) {
            .apart => {},
            .same => if (through)
                self.diag.fail(error.NotValid, .{ .code = .faces_intersect, .entity = asked.entity, .measured = @floatFromInt(@backingInt(f)) })
            else
                self.diag.fail(error.Degenerate, pinchFinding(asked.shell, f)),
            .at_tolerance => |c| self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = asked.entity, .label = asked.label, .measured = c.measured, .threshold = c.limit }),
        };
    }
};

/// The middle of each piece the boundary of planar face `f` cuts `arc` into, lying along
/// `plane`, the face's, within the tolerance, to `out`: inside the face all along or outside it,
/// so its middle, the deepest between two cuts of one edge, says which. Asked at a point of
/// its own instead, a circle over the face in part was read by where its seam lies (D7):
/// `closed`, a whole circle, is cut by the boundary alone and never where it starts. An edge's
/// crossing past its ends by `slack` still cuts, so none at a corner is lost to rounding.
/// Straight edges and circles' (ellipses and free-form edges M5's).
pub fn pieceMiddles(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, plane: curve_surface.Plane, arc: distance.Arc, closed: bool, slack: f64, out: *std.ArrayList(Vec3), diag: *Diagnostics) Error!void {
    const circle = arc.circle;
    const centre = vec.addScaled(circle.c, plane.n, -plane.height(circle.c));
    var cuts: std.ArrayList(f64) = .empty;
    defer cuts.deinit(allocator);
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const e = body.edge(body.coedge(c).edge);
            if (e.flags.degenerate) continue;
            // The foot of the centre on the line, or on the line the two circles cross on, the
            // way along it, and the crossings half their distance to either side
            // (`geometry/meeting.zig`)
            var foot: Vec3 = undefined;
            var way: Vec3 = undefined;
            var half: f64 = undefined;
            switch (body.geometry.curve(e.curve)) {
                .line => {
                    const a = body.point(e.start);
                    way = vec.normalized(vec.sub(body.point(e.end), a)) orelse continue;
                    foot = vec.addScaled(a, way, vec.dot(vec.sub(centre, a), way));
                    half = meeting.halfChord(circle.r, vec.distance(foot, centre));
                },
                .circle => |other| {
                    const between = vec.sub(other.c, centre);
                    const apart = vec.length(between);
                    if (!(apart > 0)) continue;
                    const chord = meeting.CommonChord.of(circle.r, other.r, apart);
                    foot = vec.addScaled(centre, between, 0.5 + chord.from_middle / apart);
                    half = chord.half;
                    way = vec.normalized(vec.cross(plane.n, between)) orelse continue;
                },
                .ellipse, .nurbs => continue,
            }
            if (!(half > 0)) continue;
            for ([_]f64{ -half, half }) |s| {
                const x = vec.addScaled(foot, way, s);
                if (in_face.boundaryEdgeDistance(body, body.coedge(c).edge, x) > slack) continue;
                const t = geometry.atOrAfter(circle.project(x), arc.from);
                if (t < arc.to) try cuts.append(allocator, t);
            }
        }
    }
    std.mem.sort(f64, cuts.items, {}, std.sort.asc(f64));
    const n = cuts.items.len;
    if (closed and n > 0) {
        for (cuts.items, 0..) |t, k| {
            const next = if (k + 1 < n) cuts.items[k + 1] else cuts.items[0] + geometry.TWO_PI;
            try out.append(allocator, circle.eval((t + next) / 2));
        }
        return;
    }
    var from = arc.from;
    for (cuts.items) |t| {
        try out.append(allocator, circle.eval((from + t) / 2));
        from = t;
    }
    try out.append(allocator, circle.eval((from + arc.to) / 2));
}

/// `best` made the pair `a`, `b` when `d` is within `within` (and `band`) and farther
/// inside it than the pair kept is inside its own. Pairs differ in their limits by their
/// vertices' gaps, so the nearest pair is not the one that decides: of two pairs 4e-5
/// apart, one at the limit of two ungapped vertices to rounding and one a gapped vertex's
/// 1e-5 inside its own, the union of two boxes was refused `at_tolerance` or
/// `below_feature_size` as an operand by which pair its numbering asked first, the union
/// taken one way round or the other (`pipeline.featureSize`, which decides by the pair
/// alone). Pairs as far inside their limits are one verdict, D27's band the rounding at
/// the body's size, whichever is kept.
fn closer(best: *?Near, d: f64, within: f64, band: f64, a: diagnostics.EntityRef, b: diagnostics.EntityRef) Error!void {
    if (!(d < within + band)) return;
    if (best.*) |kept| if (!(d - within < kept.distance - kept.limit)) return;
    best.* = .{ .distance = d, .limit = within, .a = a, .b = b };
}

/// How far face `f`'s boundary as `boundaryNear` reads it lies off `plane`, its plane, at
/// most: a loop's lone vertex by its point, a straight edge by its vertices' points and its
/// line's ends between their feet (a height is affine along a segment, so its ends bound
/// it), any other edge by its box's corners (`bbox.edgeBounds`, its curve's range and its
/// ends). A vertex `h` from the plane is no nearer any of it than `|h|` less this.
fn boundaryRise(body: *const Body, f: types.FaceIndex, plane: curve_surface.Plane, diag: *Diagnostics) Error!f64 {
    var rise: f64 = 0;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none) rise = @max(rise, @abs(plane.height(body.point(body.loop(l).vertex))));
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const edge = body.coedge(c).edge;
            const e = body.edge(edge);
            const curve = body.geometry.curve(e.curve);
            if (curve == .line and !e.flags.degenerate) {
                const p0 = body.point(e.start);
                const p1 = body.point(e.end);
                const range = incidence.lineRange(curve.line, p0, p1);
                for ([_]Vec3{ p0, p1, curve.line.eval(range[0]), curve.line.eval(range[1]) }) |q| rise = @max(rise, @abs(plane.height(q)));
                continue;
            }
            const box = bbox.edgeBounds(body, edge);
            for (0..8) |k| {
                const q: Vec3 = .{ if (k & 1 == 0) box.min[0] else box.max[0], if (k & 2 == 0) box.min[1] else box.max[1], if (k & 4 == 0) box.min[2] else box.max[2] };
                rise = @max(rise, @abs(plane.height(q)));
            }
        }
    }
    return rise;
}

/// The faces `nearest` asks vertices against, each found once on first asking: its
/// corners, sorted, and its edges in trees when it has many (`face_edges.INDEXED_AT_LEAST`),
/// reaching `reach`, and with `gaps` set the face's largest vertex gap further, and the
/// boundary's `rise` off a planar face's plane (`riseOf`). A face of many edges was walked
/// once for each vertex near it, every corner of a prism's cap (the complexity guards,
/// 2026-12-07).
const FacesAsked = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    reach: f64,
    /// Whether each face's trees reach its largest vertex gap further (`nearest`: a
    /// straight edge's segment reaches its ends' larger gap past the vertex's reach).
    gaps: bool = false,
    slots: []?Asked = &.{},
    /// Every face's corners, each face's sorted, side by side (one list, not one a face:
    /// a polyhedron of 2,000 triangles took twice as long allocating each its own).
    corners: std.ArrayList(u32) = .empty,

    const Asked = struct {
        /// Its loops' starts and lone vertices: `corners[start..][0..len]`.
        start: u32,
        len: u32,
        edges: ?face_edges.FaceEdges,
        /// How far the face's boundary as `boundaryNear` reads it lies off a planar face's
        /// plane at most (`boundaryRise`), found on first asking (`riseOf`).
        rise: ?f64 = null,
    };

    fn deinit(self: *FacesAsked) void {
        for (self.slots) |*slot| if (slot.*) |*asked| {
            if (asked.edges) |*i| i.deinit(self.allocator);
        };
        self.allocator.free(self.slots);
        self.corners.deinit(self.allocator);
    }

    fn hasCorner(self: *const FacesAsked, asked: *const Asked, v: types.VertexIndex) bool {
        return std.sort.binarySearch(u32, self.corners.items[asked.start..][0..asked.len], @backingInt(v), orderU32) != null;
    }

    /// Planar face `f`'s boundary's `rise` off its own plane (`boundaryRise`), found once;
    /// the face asked (`of`) before. The plane is the face's, found here, so the cached
    /// rise is never one read off another plane.
    fn riseOf(self: *FacesAsked, f: types.FaceIndex, diag: *Diagnostics) Error!f64 {
        const asked = &self.slots[@backingInt(f)].?;
        if (asked.rise) |r| return r;
        const frame = planar_faces.frameOf(self.body, f).?;
        const r = try boundaryRise(self.body, f, planar_faces.planeOf(frame), diag);
        asked.rise = r;
        return r;
    }

    fn of(self: *FacesAsked, f: types.FaceIndex, diag: *Diagnostics) Error!*const Asked {
        if (self.slots.len == 0) {
            self.slots = try self.allocator.alloc(?Asked, self.body.faces.items.len);
            @memset(self.slots, null);
        }
        const slot = &self.slots[@backingInt(f)];
        if (slot.*) |*asked| return asked;
        const start = self.corners.items.len;
        errdefer self.corners.shrinkRetainingCapacity(start);
        var count: usize = 0;
        var gap: f64 = 0;
        var loops = traverse.Loops.init(self.body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            if (self.body.loop(l).vertex != .none) try self.corners.append(self.allocator, @backingInt(self.body.loop(l).vertex));
            var it = traverse.Coedges.init(self.body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                try self.corners.append(self.allocator, @backingInt(self.body.coedgeStart(c)));
                gap = @max(gap, self.body.vertex(self.body.coedgeStart(c)).gap);
                count += 1;
            }
        }
        std.mem.sort(u32, self.corners.items[start..], {}, std.sort.asc(u32));
        const reach = if (self.gaps) self.reach + gap else self.reach;
        const edges: ?face_edges.FaceEdges = if (count >= face_edges.INDEXED_AT_LEAST) try face_edges.FaceEdges.build(self.allocator, self.body, f, reach, diag) else null;
        slot.* = .{ .start = @intCast(start), .len = @intCast(self.corners.items.len - start), .edges = edges };
        return &slot.*.?;
    }
};

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

/// Which solid each shell of a body belongs to (ISO 10303-42: a solid is an outer shell and
/// the voids inside it; solids may touch each other, its own shells may not): an outer shell
/// its own; a void the innermost outer shell around a point strictly inside one of its
/// faces and off every outer shell (`pointInside`: a void's vertex may lie on the shell around it, a void touching
/// it, and classifies nothing there; research/manifold-parity.md's octahedral void, every
/// vertex on the outer shell).
pub const Solids = struct {
    /// Each shell's (by index) outer shell, `NO_SOLID` for one taken away or a void inside
    /// no outer shell.
    owner: []u32,

    pub fn init(allocator: std.mem.Allocator, body: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!Solids {
        const owner = try allocator.alloc(u32, body.shells.items.len);
        errdefer allocator.free(owner);
        @memset(owner, NO_SOLID);
        var outers: std.ArrayList(types.ShellIndex) = .empty;
        defer outers.deinit(allocator);
        var voids: std.ArrayList(types.ShellIndex) = .empty;
        defer voids.deinit(allocator);
        var shells = traverse.Shells.init(body);
        while (shells.next() catch return corrupt(diag)) |s| {
            if (body.shell(s).kind == .void) {
                try voids.append(allocator, s);
            } else {
                owner[@backingInt(s)] = @backingInt(s);
                try outers.append(allocator, s);
            }
        }
        if (voids.items.len == 0) return .{ .owner = owner };
        const indexes = try allocator.alloc(index_mod.FaceIndex, outers.items.len);
        var built: usize = 0;
        defer {
            for (indexes[0..built]) |*i| i.deinit(allocator);
            allocator.free(indexes);
        }
        for (outers.items, indexes) |s, *i| {
            i.* = try index_mod.FaceIndex.buildShell(allocator, body, s, diag);
            built += 1;
        }
        for (voids.items) |v| {
            try options.checkCancel();
            // Innermost: of the outer shells around it, the one inside the others. By a point of
            // its own clear of every outer shell's faces, whichever face gives one: the middle of
            // the first face of a ring's cavity was its lowest point, half a zone over the floor,
            // on the floor, and the cavity was in no solid and made so near it (te)
            var best: ?usize = null;
            var faces = traverse.Faces.init(body, v);
            points: while (faces.next() catch return corrupt(diag)) |f| {
                const p = try pointInside(allocator, body, f, diag) orelse continue;
                best = null;
                for (outers.items, indexes, 0..) |o, *index, k| {
                    switch (try point_in_body.classify(allocator, body, index, p, options, diag)) {
                        .inside => {},
                        .outside => continue,
                        .boundary => {
                            best = null;
                            continue :points;
                        },
                    }
                    if (best) |b| {
                        const q = try shellPoint(allocator, body, o, diag) orelse continue;
                        if (try point_in_body.classify(allocator, body, &indexes[b], q, options, diag) != .inside) continue;
                    }
                    best = k;
                }
                break;
            }
            if (best) |b| owner[@backingInt(v)] = @backingInt(outers.items[b]);
        }
        return .{ .owner = owner };
    }

    pub fn deinit(self: *Solids, allocator: std.mem.Allocator) void {
        allocator.free(self.owner);
        self.* = undefined;
    }

    /// Whether shells `s` and `t` are of one solid.
    pub fn same(self: *const Solids, s: types.ShellIndex, t: types.ShellIndex) bool {
        const a = self.owner[@backingInt(s)];
        return a != NO_SOLID and a == self.owner[@backingInt(t)];
    }
};

/// Where a body touches itself inside one solid, the shell it is in.
pub const Pinch = union(enum) {
    /// A vertex whose faces about it are two fans of one solid.
    fans: types.ShellIndex,
    /// Two edges between one pair of vertices along one curve, of one solid.
    copies: types.ShellIndex,
};

/// Where `body` touches itself inside one solid (`solids`), null when nowhere: a vertex
/// whose faces about it are two fans of one solid (`condition.fans`: one shell through a
/// point or along a line twice, two voids sharing a corner), or two edges between one pair
/// of vertices along one curve (both straight, or one curve record over one range: a sewn
/// edge's copies), of one solid (a pocket meeting the face it was cut from along an edge; a
/// void's edge on its outer shell's face; a sheet's hole touching its side, swept). What
/// one solid cannot hold (ISO 10303-42: STEP's brep_with_voids holds a void apart from its
/// outer shell and every other), whatever made it; solids touching each other so are not
/// a pinch. One rule for the boolean, the sweeps and the fuzzers' oracle.
fn pinchOf(allocator: std.mem.Allocator, body: *const Body, solids: *const Solids, diag: *Diagnostics) Error!?Pinch {
    var fans: std.ArrayList(condition.Fan) = .empty;
    defer fans.deinit(allocator);
    condition.fans(allocator, body, &fans) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Corrupt => return corrupt(diag),
    };
    // The fans come by vertex
    var start: usize = 0;
    while (start < fans.items.len) {
        var end = start;
        while (end < fans.items.len and fans.items[end].vertex == fans.items[start].vertex) end += 1;
        for (fans.items[start..end], 0..) |x, i| for (fans.items[start + i + 1 .. end]) |y| {
            if (solids.same(x.shell, y.shell)) return .{ .fans = x.shell };
        };
        start = end;
    }
    // The edges by the vertices they join, each run compared within
    const Joined = struct { lo: u32, hi: u32, edge: u32 };
    var joined: std.ArrayList(Joined) = .empty;
    defer joined.deinit(allocator);
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate or e.coedge == .none) continue;
        const a = @backingInt(e.start);
        const b = @backingInt(e.end);
        try joined.append(allocator, .{ .lo = @min(a, b), .hi = @max(a, b), .edge = @intCast(i) });
    }
    const ByEnds = struct {
        fn lessThan(_: void, x: Joined, y: Joined) bool {
            return x.lo < y.lo or (x.lo == y.lo and (x.hi < y.hi or (x.hi == y.hi and x.edge < y.edge)));
        }
    };
    std.mem.sort(Joined, joined.items, {}, ByEnds.lessThan);
    start = 0;
    while (start < joined.items.len) {
        var end = start + 1;
        while (end < joined.items.len and joined.items[end].lo == joined.items[start].lo and joined.items[end].hi == joined.items[start].hi) end += 1;
        for (joined.items[start..end], 0..) |x, i| for (joined.items[start + i + 1 .. end]) |y| {
            if (!alongOneCurve(body, x.edge, y.edge)) continue;
            const shell = edgeShell(body, x.edge);
            if (solids.same(shell, edgeShell(body, y.edge))) return .{ .copies = shell };
        };
        start = end;
    }
    return null;
}

/// Refuses `body` (`Degenerate`, `pinched`, the shell named) where it touches itself
/// inside one solid (`pinchOf`).
pub fn refusePinched(allocator: std.mem.Allocator, body: *const Body, solids: *const Solids, diag: *Diagnostics) Error!void {
    return switch ((try pinchOf(allocator, body, solids, diag)) orelse return) {
        .fans => |s| diag.fail(error.Degenerate, .{ .code = .pinched, .entity = .of(.shell, @backingInt(s)), .label = "a solid (its faces about a vertex in two fans)" }),
        .copies => |s| diag.fail(error.Degenerate, .{ .code = .pinched, .entity = .of(.shell, @backingInt(s)), .label = "a solid (two edges along one curve, inside it)" }),
    };
}

/// Whether edges `x` and `y`, between one pair of vertices, run along one curve: both
/// straight, or one curve record over one range (a circle's two halves between the same
/// two vertices are not).
fn alongOneCurve(body: *const Body, x: u32, y: u32) bool {
    const a = body.edge(types.EdgeIndex.of(x));
    const b = body.edge(types.EdgeIndex.of(y));
    if (a.curve.kind == .line and b.curve.kind == .line) return true;
    return a.curve.kind == b.curve.kind and a.curve.index == b.curve.index and a.t0 == b.t0 and a.t1 == b.t1;
}

/// Whether edge `e` bounds face `f`: an arc and its own faces are no pair, the arc lying on their
/// boundary, and are told so before its heights over them or their corners are worked out: a
/// fifth of the check of a plate drilled with round holes, whose every arc is the plate's own
/// (find nc's review). A run's edges bound one planar face alike: seams alone meet inside it.
fn bounds(body: *const Body, e: types.EdgeIndex, f: types.FaceIndex) bool {
    const c = body.edge(e).coedge;
    if (body.loop(body.coedge(c).loop).face == f) return true;
    const other = body.coedge(c).partner;
    return other != .none and body.loop(body.coedge(other).loop).face == f;
}

/// The faces either side of edge `e`.
fn facesOf(body: *const Body, e: types.EdgeIndex) [2]?types.FaceIndex {
    const c = body.edge(e).coedge;
    const other = body.coedge(c).partner;
    return .{ body.loop(body.coedge(c).loop).face, if (other == .none) null else body.loop(body.coedge(other).loop).face };
}

/// Whether `item` is a line or a circle's arc, whose distance from a feature has a closed form
/// (`query/beside.zig`); an ellipse or a spline is no side of a corner that opens yet (M5).
fn measured(body: *const Body, item: Item) bool {
    return switch (body.edge(item.edge).curve.kind) {
        .line, .circle => true,
        .ellipse, .nurbs => false,
    };
}

/// The shell of edge `e`'s faces.
fn edgeShell(body: *const Body, e: u32) types.ShellIndex {
    return body.face(body.loop(body.coedge(body.edge(types.EdgeIndex.of(e)).coedge).loop).face).shell;
}

/// A point strictly inside one of shell `s`'s faces (`pointInside`), the first face's that
/// has one; null when none does.
fn shellPoint(allocator: std.mem.Allocator, body: *const Body, s: types.ShellIndex, diag: *Diagnostics) Error!?Vec3 {
    var faces = traverse.Faces.init(body, s);
    while (faces.next() catch return corrupt(diag)) |f| {
        if (try pointInside(allocator, body, f, diag)) |p| return p;
    }
    return null;
}

/// A point strictly inside face `f`: a planar face with straight edges its clearest
/// centroid (`facePoint`); another the middle of its parameter box, when inside it; null
/// when neither gives one.
pub fn pointInside(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!?Vec3 {
    if (try facePoint(allocator, body, f, diag)) |p| return p;
    const face = body.face(f);
    const box = face.uv_box;
    if (box.isEmpty()) return null;
    const uv: Vec2 = .{ (box.min[0] + box.max[0]) / 2, (box.min[1] + box.max[1]) / 2 };
    const p = body.geometry.surface(face.surface).eval(uv[0], uv[1]);
    return if (try in_face.classify(body, f, p, uv, 0, diag) == .inside) p else null;
}

/// The first rule over every pair of faces whose boxes overlap, in order of their items;
/// `near` as `rules` takes it.
fn facePairs(allocator: std.mem.Allocator, body: *const Body, index: *const index_mod.FaceIndex, solids: *const Solids, smooth: *const Smooth, parted: *Parted, near: bool, tol: Tolerance, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(allocator);
    var gathered: collect.Pairs = .{ .allocator = allocator, .out = &pairs };
    index.bvh.selfPairs(&gathered, collect.Pairs.visit);
    try gathered.done();
    // Each pair once, so an unstable sort gives the items' order too
    std.sort.pdq([2]u32, pairs.items, {}, vec.pairBefore);

    // The pairs come in the faces' order, which a mirror or the operands' order
    // renumbers, so they are a set no order ranks: every pair is asked and its finding
    // or refusal gathered, the first by `Code.outranks` reported
    // (`diagnostics.Refusals`). Faces meeting away from their boundaries anywhere are the
    // body's finding, a pinch only where none do: a pinch found first named a body whose
    // faces also lay on each other (a narrow side folded back over its neighbour,
    // extruded: the neighbour and the face after the fold touching along the fold's far
    // edge, and the narrow face over the neighbour, pinched mirrored and
    // `below_feature_size` in place). And a pair's refusal is the set's only where it
    // ranks first: a union with a box beside a slab, its corner past the end of the
    // slab's edge off its top's plane, was refused `below_feature_size` (a vertex inside a
    // face, its boundary within reach) as stored and `at_tolerance` (two of a face's
    // curves the zone apart to rounding) with the operands renumbered (the edge matrix's
    // renumbered-operand move, 2026-12-13)
    var rule: PairRule = .{ .allocator = allocator, .body = body, .solids = solids, .smooth = smooth, .parted = parted, .near = near, .tol = tol, .diag = diag };
    defer rule.deinit();
    for (pairs.items) |pair| {
        try options.checkCancel();
        const f = index.faces[pair[0]];
        const g = index.faces[pair[1]];
        if (planar_faces.frameOf(body, f) == null or planar_faces.frameOf(body, g) == null) {
            if (try coverTogether(body, f, g, tol, diag)) {
                const pinch = !near and solids.same(body.face(f).shell, body.face(g).shell) and body.face(f).same_sense != body.face(g).same_sense;
                rule.refusals.add(if (pinch) error.Degenerate else error.NotValid, if (pinch) pinchFinding(body.face(f).shell, g) else .{ .code = .faces_intersect, .entity = .of(.face, @backingInt(f)), .measured = @floatFromInt(@backingInt(g)) });
            }
            continue;
        }
        try rule.ask(f, g, error.NotValid, .{ .code = .faces_intersect, .entity = .of(.face, @backingInt(f)), .measured = @floatFromInt(@backingInt(g)) });
    }
    return rule.refusals.settle(diag);
}

/// Whether curved faces `f` and `g` lie on one surface record and both hold the middle of what their
/// boxes of its parameters share, farther than the intersection tolerance from their edges: they
/// cover it together, as two planar faces may (`coplanarOverlap`). A sweep's faces fill their boxes,
/// so of those it finds every two that do by more than that; a face that leaves the middle of the
/// shared box out is not judged, nor two records of one surface (M5's curved pairs). Two solids
/// swept from the sides of a strip drawn as one arc had their walls on each other, and passed (find
/// strip6111).
fn coverTogether(body: *const Body, f: types.FaceIndex, g: types.FaceIndex, tol: Tolerance, diag: *Diagnostics) Error!bool {
    const ref = body.face(f).surface;
    if (ref.kind != body.face(g).surface.kind or ref.index != body.face(g).surface.index) return false;
    const surface = body.geometry.surface(ref);
    const a = body.face(f).uv_box;
    const b = body.face(g).uv_box;
    if (a.isEmpty() or b.isEmpty()) return false;
    // A box may stand a turn from the other's
    for (shiftsOf(surface.domainU())) |du| for (shiftsOf(surface.domainV())) |dv| {
        const lo: Vec2 = .{ @max(a.min[0], b.min[0] + du), @max(a.min[1], b.min[1] + dv) };
        const hi: Vec2 = .{ @min(a.max[0], b.max[0] + du), @min(a.max[1], b.max[1] + dv) };
        if (!(lo[0] < hi[0] and lo[1] < hi[1])) continue;
        const uv: Vec2 = .{ (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2 };
        const p = surface.eval(uv[0], uv[1]);
        if (try in_face.classify(body, f, p, uv, tol.xsect, diag) != .inside) continue;
        if (try in_face.classify(body, g, p, .{ uv[0] - du, uv[1] - dv }, tol.xsect, diag) == .inside) return true;
    };
    return false;
}

/// How far a box of a surface's parameters may stand from another's along one of them: not at all,
/// or a period either way.
fn shiftsOf(domain: geometry.Domain) [3]f64 {
    const span = if (domain.periodic) domain.span() else 0;
    return .{ 0, span, -span };
}

/// The first rule on a set of pairs of planar faces no order ranks (`facePairs`, all whose
/// boxes meet; `refuseFolded`, those folded back): each asked (`ask`), what it shows gathered in
/// `refusals`; `near` as `rules` takes it.
const PairRule = struct {
    allocator: std.mem.Allocator,
    body: *const Body,
    solids: *const Solids,
    smooth: *const Smooth,
    parted: *Parted,
    near: bool,
    tol: Tolerance,
    diag: *Diagnostics,
    refusals: diagnostics.Refusals = .{},
    pieces: std.ArrayList(Piece) = .empty,
    outlines: Outlines = .{},

    fn deinit(self: *PairRule) void {
        self.pieces.deinit(self.allocator);
        self.outlines.deinit(self.allocator);
    }

    /// Faces `f` and `g` asked: on each other or passing into each other is `err` with
    /// `intersect`, a solid touching itself `pinched`, a refusal of the pair's its own.
    fn ask(self: *PairRule, f: types.FaceIndex, g: types.FaceIndex, err: Error, intersect: diagnostics.Finding) Error!void {
        work.add(.pair_rules, 1);
        const mark = diagnostics.Refusals.mark(self.diag);
        const finding = pairFinding(self.allocator, self.body, f, g, self.solids, self.smooth, self.parted, self.near, self.tol, &self.pieces, &self.outlines, self.diag) catch |e| return self.refusals.caught(self.diag, mark, e);
        switch (finding) {
            .none => {},
            .pinched => self.refusals.add(error.Degenerate, pinchFinding(self.body.face(f).shell, g)),
            .intersect => self.refusals.add(err, intersect),
        }
    }
};

/// What faces `f` and `g` of `body` show: nothing, a solid touching itself (`pinched`), or
/// faces meeting away from their boundaries or lying on each other (`intersect`).
pub const Finding = enum { none, pinched, intersect };

/// The finding of faces `f` and `g` (`pairIn`), a point at a face's boundary to rounding and
/// the faces' angle at the angular tolerance to rounding each read in both its worlds, the two
/// apart (`planar_faces.Band`): refused (`at_tolerance`, naming what decides) only where two
/// findings differ, a reading that is refused where the first was not among them; where all
/// agree, that finding. Read together, both at once in their first worlds and both in their
/// second, two faces whose angle and a chord of whose shared corners were both at their limits
/// showed nothing either way, and lay on each other with the angle taken as parallel and the
/// chord by the loops: made, where the same faces a hair less apart were refused.
fn pairFinding(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, g: types.FaceIndex, solids: *const Solids, smooth: *const Smooth, parted: *Parted, near: bool, tol: Tolerance, pieces: *std.ArrayList(Piece), outlines: *Outlines, diag: *Diagnostics) Error!Finding {
    const Reader = struct {
        allocator: std.mem.Allocator,
        body: *const Body,
        f: types.FaceIndex,
        g: types.FaceIndex,
        solids: *const Solids,
        smooth: *const Smooth,
        parted: *Parted,
        near: bool,
        tol: Tolerance,
        pieces: *std.ArrayList(Piece),
        outlines: *Outlines,

        pub fn read(self: @This(), band: *planar_faces.Band, of: *Diagnostics) Error!Finding {
            return pairIn(self.allocator, self.body, self.f, self.g, self.solids, self.smooth, self.parted, self.near, self.tol, band, self.pieces, self.outlines, of);
        }
    };
    return agreed(Reader{ .allocator = allocator, .body = body, .f = f, .g = g, .solids = solids, .smooth = smooth, .parted = parted, .near = near, .tol = tol, .pieces = pieces, .outlines = outlines }, diag);
}

/// The finding every reading of a pair agrees on, `reader.read(band, diag)` one of them in
/// `band`'s worlds, which it tells what it met at a limit (`pairFinding`).
pub fn agreed(reader: anytype, diag: *Diagnostics) Error!Finding {
    var band: planar_faces.Band = .{};
    const finding = try reader.read(&band, diag);
    for ([_]planar_faces.Band{ .{ .points = .boundary, .angle = .apart }, .{ .points = .loops, .angle = .parallel }, .{ .points = .loops, .angle = .apart } }) |worlds| {
        // What no reading met reads the same in either world. The angle is asked alike in all
        // (`planar_faces.meet`); a point one of them may meet that the first, which ends at a
        // finding, did not come to
        const by = (if (worlds.angle == .apart) band.met_angle orelse continue else null);
        const point = (if (worlds.points == .loops) band.met_point orelse continue else null);
        var other = worlds;
        const mark = diagnostics.Refusals.mark(diag);
        if (reader.read(&other, diag)) |again| {
            band.met_point = band.met_point orelse other.met_point;
            if (again == finding) continue;
        } else |err| {
            // Its own refusal is that world's alone: taken out, the difference refused
            var refused: diagnostics.Refusals = .{};
            try refused.caught(diag, mark, err);
        }
        const met = by orelse point.?;
        return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(met.face)), .label = met.label, .measured = met.comparison.measured, .threshold = met.comparison.limit });
    }
    return finding;
}

/// The finding of faces `f` and `g` with a point at a face's boundary to rounding, and their
/// angle at the angular tolerance to rounding, taken in `band`'s worlds; `pieces` scratch, `outlines`
/// the faces' met so far.
fn pairIn(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, g: types.FaceIndex, solids: *const Solids, smooth: *const Smooth, parted: *Parted, near: bool, tol: Tolerance, band: *planar_faces.Band, pieces: *std.ArrayList(Piece), outlines: *Outlines, diag: *Diagnostics) Error!Finding {
    pieces.clearRetainingCapacity();
    const known = try outlines.boundaries(allocator, body, smooth, .{ f, g }, tol, diag);
    const relation = try planar_faces.meet(allocator, body, smooth, f, body, smooth, g, known, tol, band, pieces, diag);
    const shell_f = body.face(f).shell;
    const shell_g = body.face(g).shell;
    switch (relation) {
        .apart => return .none,
        .crossing => {
            const apart = shell_f != shell_g;
            // Two shells of one solid meet nowhere; two solids may touch
            if (apart and solids.same(shell_f, shell_g) and pieces.items.len > 0) return .pinched;
            // The pieces at one place along the faces' line are not ordered
            // (`planar_faces.meet`), so the pair's finding is not its first piece's: a
            // piece passing into both faces is the faces meeting away from their
            // boundaries, whatever piece only touches; one shell touching itself (a piece
            // on a face's boundary, inside the other) a pinch
            var touches = false;
            for (pieces.items) |piece| {
                if (try onBoundaries(body, f, g, known, piece, apart, tol, band, diag)) continue;
                if (!apart and try touching(body, f, g, known, piece, tol, band, diag)) {
                    // Where a side of a corner ends beside its other side and turns away
                    if (try parted.sideEnds(piece, f, g) or try parted.sideEnds(piece, g, f)) continue;
                    touches = true;
                    continue;
                }
                return .intersect;
            }
            return if (touches) .pinched else .none;
        },
        .coplanar => |holds| {
            // One that is the side of a corner ends there and turns away, however far the other goes on past it
            if (holds.second and try parted.isSide(smooth, f, g) or holds.first and try parted.isSide(smooth, g, f)) return .none;
            if (!try coplanarOverlap(allocator, body, f, g, holds, outlines, tol, diag)) return .none;
            return if (!near and backToBack(body, f, g, solids)) .pinched else .intersect;
        },
    }
}

/// Whether faces `f` and `g`, lying in one plane and covering a region together, are of one
/// solid and back to back (their outward normals opposite): the solid's boundary touches
/// itself over that region, a fin of no thickness between the two faces or material on
/// both sides of them, the pinch over an area as a pocket's edge on the face it was cut
/// from is one along a line (`pinched`, by design). Two faces of one solid facing the same
/// way, or faces of two solids, so lie on each other (`faces_intersect`). Where an
/// operation runs the rules on what it made, its features nearer than its minimum feature
/// size (`nearRules`), such faces lie within the tolerance of each other by that nearness
/// and are refused as the boolean's operands are, `below_feature_size`: a flat
/// tetrahedron, a strip extruded, the same whether operand or result. A fin of a
/// difference, its far edge the intersection tolerance from the pocket's wall to within
/// rounding once moved to 3e5, read as lying in the wall, was called invalid
/// (`faces_intersect`; the solids oracle's moved results on 05c27278, dr, 2026-11-26);
/// that edge, at the tolerance to rounding, is refused since (`planar_faces.onPlaneOf`,
/// `at_tolerance`; dt, dy), and the rule decides faces back to back clearly within it: a
/// void's top in its outer shell's top, a fin of no thickness.
fn backToBack(body: *const Body, f: types.FaceIndex, g: types.FaceIndex, solids: *const Solids) bool {
    const shell_f = body.face(f).shell;
    const shell_g = body.face(g).shell;
    if (shell_f != shell_g and !solids.same(shell_f, shell_g)) return false;
    return vec.dot(planar_faces.outward(body, f), planar_faces.outward(body, g)) < 0;
}

/// Whether every point of `piece` (its ends and middle) lies on both faces' boundaries
/// (`onBoundary`, an end that is a vertex reaching by its own gap too): the faces touch
/// there, neither passing into the other. A point where faces of two shells touch needs
/// only one's boundary: solids touching at a point (a corner on a face) split no face, so no
/// edge or vertex of the face records it (a vertex loop could, once the mesher and the STEP
/// writer take one); within one shell it would be a pinch.
fn onBoundaries(body: *const Body, f: types.FaceIndex, g: types.FaceIndex, known: [2]?*const planar_faces.Known, piece: Piece, apart: bool, tol: Tolerance, band: *planar_faces.Band, diag: *Diagnostics) Error!bool {
    if (piece.isPoint() and apart) return try onBoundary(body, f, known[0], pointsOf(piece).items[0], tol, band, diag) or try onBoundary(body, g, known[1], pointsOf(piece).items[0], tol, band, diag);
    const points = pointsOf(piece);
    for (points.items[0..points.count]) |at| {
        if (!try onBoundary(body, f, known[0], at, tol, band, diag) or !try onBoundary(body, g, known[1], at, tol, band, diag)) return false;
    }
    return true;
}

/// A solid touching itself where shell `s`'s face meets face `g` (`pinched`, by design).
fn pinchFinding(s: types.ShellIndex, g: types.FaceIndex) diagnostics.Finding {
    return .{ .code = .pinched, .entity = .of(.shell, @backingInt(s)), .label = "the body", .measured = @floatFromInt(@backingInt(g)) };
}

/// Whether every point of `piece` (its ends and middle) lies on face `f`'s boundary or on
/// `g`'s: the two faces touch there, neither passing through the other.
fn touching(body: *const Body, f: types.FaceIndex, g: types.FaceIndex, known: [2]?*const planar_faces.Known, piece: Piece, tol: Tolerance, band: *planar_faces.Band, diag: *Diagnostics) Error!bool {
    const points = pointsOf(piece);
    for (points.items[0..points.count]) |at| {
        if (!try onBoundary(body, f, known[0], at, tol, band, diag) and !try onBoundary(body, g, known[1], at, tol, band, diag)) return false;
    }
    return true;
}

/// A point of a piece, its reach beyond the tolerance, the vertex it is when an end is
/// one, and for the middle the vertices the ends are.
const At = planar_faces.At;

/// The points a piece is judged at: its ends and its middle, or its one point.
const Points = struct { items: [3]At, count: usize };

fn pointsOf(piece: Piece) Points {
    const a: At = .{ .p = piece.a, .gap = piece.gap_a, .vertex = piece.vertex_a };
    if (piece.isPoint()) return .{ .items = .{ a, a, a }, .count = 1 };
    return .{ .items = .{ a, .{ .p = vec.lerp(piece.a, piece.b, 0.5), .gap = piece.gapBetween(), .ends = .{ piece.vertex_a, piece.vertex_b } }, .{ .p = piece.b, .gap = piece.gap_b, .vertex = piece.vertex_b } }, .count = 3 };
}

/// Whether `p`, reaching `gap` beyond the tolerance (its gap, when it is a vertex), lies
/// on face `f`'s boundary, as the paves decide a point on a face's boundary
/// (`planar_faces.place`): one decision for the boolean and the rule that checks its
/// result (OCCT's self-interference check is its pave filler; the M0–M4 review,
/// 2026-11-15). This rule had its own measure, an edge's reach by its ends' gaps and the
/// point's gap found again by its position, brought to the paves' find by find (the
/// solids fuzzer, 2026-11-14: a merged vertex with a gap of 9.75e-5 on a box's front, its
/// edge to the box's corner in the box's left face's plane by that gap, 2.05e-4 from that
/// face's edges at a tolerance of 2e-4). A vertex of the face is on it by record
/// (`planar_faces.VertexOf`; eh), and so is the middle of a piece between the two ends of
/// one of its straight edges (`VertexOf.endsAnEdgeOf`; es), as `meet` places its gaps
/// (`planar_faces.placeAt`, the one decision; fw). At the boundary to rounding, taken in
/// `band`'s world (`pairFinding`).
fn onBoundary(body: *const Body, f: types.FaceIndex, known: ?*const planar_faces.Known, at: At, tol: Tolerance, band: *planar_faces.Band, diag: *Diagnostics) Error!bool {
    return try planar_faces.placeAt(body, f, known, at, tol, band, diag) == .boundary;
}

/// Whether faces `f` and `g`, one lying in the other's plane, cover a region together: the
/// overlay of the two in a plane that holds both (`planar_faces.Holder`) has a face both
/// wind about. Read in every such plane and with either face first, every reading the
/// same: the faces' numbers, which the operands' order and a mirror change, chose the
/// plane (the first's of two faces of one plane) and the order the overlay took them in,
/// and two curves the zone apart to rounding were read so one way and not the other: a
/// union refused forward and made the other way round (finds hi and hr, 2026-12-04/05). A
/// reading refused refuses the pair; readings that differ hang on rounding (D27).
fn coplanarOverlap(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, g: types.FaceIndex, holds: planar_faces.Holder, outlines: *Outlines, tol: Tolerance, diag: *Diagnostics) Error!bool {
    var near: std.ArrayList(types.LoopIndex) = .empty;
    defer near.deinit(allocator);
    var reading: ?bool = null;
    for ([2]bool{ holds.first, holds.second }, [2]types.FaceIndex{ f, g }) |holding, holder| {
        if (!holding) continue;
        const frame = planar_faces.frameOf(body, holder).?;
        for ([2][2]types.FaceIndex{ .{ f, g }, .{ g, f } }) |order| {
            const overlap = try overlapIn(allocator, body, order, frame, outlines, &near, tol, diag);
            if (reading) |earlier| {
                if (earlier != overlap) return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(f)), .label = "two faces in one plane covering a region together in one plane or order and not in another, their curves the zone apart to within rounding" });
            }
            reading = overlap;
        }
    }
    return reading.?;
}

/// Whether the overlay of `faces`, in that order, in `frame`'s plane has a face both wind
/// about: of each face the loops near the other alone (`Outlines.near`, in `near`).
fn overlapIn(allocator: std.mem.Allocator, body: *const Body, faces: [2]types.FaceIndex, frame: geometry.Frame, outlines: *Outlines, near: *std.ArrayList(types.LoopIndex), tol: Tolerance, diag: *Diagnostics) Error!bool {
    var o = overlay_mod.Overlay.init(allocator, tol);
    defer o.deinit();
    for (faces, [2]types.FaceIndex{ faces[1], faces[0] }) |face, other| {
        _ = o.addInput() catch |e| return planar_faces.overlayError(diag, e);
        // The size the whole face's corners were computed at, whichever loops are asked
        o.source_size = @max(o.source_size, try outlines.near(allocator, body, face, other, tol, near, diag));
        if (near.items.len == 0) return false;
        work.add(.pair_loops, near.items.len);
        for (near.items) |l| try planar_faces.addLoop(&o, body, l, frame, diag);
    }
    o.run() catch |e| return planar_faces.overlayError(diag, e);
    for (0..o.faces.items.len) |k| {
        if (o.windingOf(@intCast(k), 0) != 0 and o.windingOf(@intCast(k), 1) != 0) return true;
    }
    return false;
}

/// The loops of the planar faces a set of pairs asks of, each face's in a tree by their boxes, and
/// the edges of those of many (`planar_faces.Known`), found once: a plate with an inlay in each of its 200 pockets, in another material, overlaid its whole
/// top with each inlay's, 5.6 s of a union's 5.7.
const Outlines = struct {
    of: std.AutoHashMapUnmanaged(types.FaceIndex, Outline) = .empty,
    /// The boundaries of those of many edges in trees; null for the others.
    known: std.AutoHashMapUnmanaged(types.FaceIndex, ?*planar_faces.Known) = .empty,
    /// The largest gap of the body (`planar_faces.Known.largestGap`), once asked for.
    largest_gap: ?f64 = null,

    const Outline = struct {
        loops: []types.LoopIndex,
        tree: bvh_mod.Bvh,
        /// All of them, and the largest gap and the largest size (`Vertex.computed_at`) of their corners.
        box: geometry.Box3,
        gap: f64,
        computed_at: f64,
    };

    fn deinit(self: *Outlines, allocator: std.mem.Allocator) void {
        var all = self.of.valueIterator();
        while (all.next()) |outline| {
            allocator.free(outline.loops);
            outline.tree.deinit(allocator);
        }
        self.of.deinit(allocator);
        var kept = self.known.valueIterator();
        while (kept.next()) |known| if (known.*) |k| {
            k.deinit(allocator);
            allocator.destroy(k);
        };
        self.known.deinit(allocator);
    }

    /// The boundaries of planar faces `faces` in trees, each found when first asked.
    fn boundaries(self: *Outlines, allocator: std.mem.Allocator, body: *const Body, smooth: *const Smooth, faces: [2]types.FaceIndex, tol: Tolerance, diag: *Diagnostics) Error![2]?*const planar_faces.Known {
        const gap = self.largest_gap orelse planar_faces.Known.largestGap(body);
        self.largest_gap = gap;
        var out: [2]?*const planar_faces.Known = undefined;
        for (faces, &out) |f, *known| {
            const entry = try self.known.getOrPut(allocator, f);
            if (!entry.found_existing) {
                entry.value_ptr.* = null;
                if (try planar_faces.Known.of(allocator, body, smooth, f, gap, tol, diag)) |found| {
                    var k = found;
                    errdefer k.deinit(allocator);
                    const held = try allocator.create(planar_faces.Known);
                    held.* = k;
                    entry.value_ptr.* = held;
                }
            }
            known.* = entry.value_ptr.*;
        }
        return out;
    }

    /// The loops of face `f` whose boxes come within reach of face `other`'s, in `out` in `f`'s order,
    /// and the size `f`'s corners were computed at. What the two cover together lies in `other`'s
    /// box, and a loop clear of that box winds alike about all of it: nought times, as one around it
    /// has a box that holds it. So the loops left out say nothing of what is covered.
    fn near(self: *Outlines, allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, other: types.FaceIndex, tol: Tolerance, out: *std.ArrayList(types.LoopIndex), diag: *Diagnostics) Error!f64 {
        // Both found before either is held: the map moves as it grows
        for ([_]types.FaceIndex{ f, other }) |face| {
            if (!self.of.contains(face)) try self.find(allocator, body, face, diag);
        }
        const outline = self.of.getPtr(f).?;
        const partner = self.of.getPtr(other).?;
        var items: std.ArrayList(u32) = .empty;
        defer items.deinit(allocator);
        var gathered: collect.Items = .{ .allocator = allocator, .out = &items };
        const box = if (scan.scanning()) outline.box else partner.box.inflated(nearReach(tol) + outline.gap + partner.gap);
        outline.tree.query(box, &gathered, collect.Items.visit);
        try gathered.done();
        std.sort.pdq(u32, items.items, {}, std.sort.asc(u32));
        out.clearRetainingCapacity();
        for (items.items) |i| try out.append(allocator, outline.loops[i]);
        return outline.computed_at;
    }

    fn find(self: *Outlines, allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!void {
        try self.of.ensureUnusedCapacity(allocator, 1);
        var found: std.ArrayList(types.LoopIndex) = .empty;
        defer found.deinit(allocator);
        var boxes: std.ArrayList(geometry.Box3) = .empty;
        defer boxes.deinit(allocator);
        var all: geometry.Box3 = .empty;
        var gap: f64 = 0;
        var computed_at: f64 = 0;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var box: geometry.Box3 = .empty;
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                const start = body.vertex(body.coedgeStart(c));
                box = .merge(box, bbox.edgeBounds(body, body.coedge(c).edge));
                gap = @max(gap, start.gap);
                computed_at = @max(computed_at, start.computed_at);
            }
            try found.append(allocator, l);
            try boxes.append(allocator, box);
            all = .merge(all, box);
        }
        var tree = try bvh_mod.Bvh.build(allocator, boxes.items);
        errdefer tree.deinit(allocator);
        self.of.putAssumeCapacity(f, .{ .loops = try found.toOwnedSlice(allocator), .tree = tree, .box = all, .gap = gap, .computed_at = computed_at });
    }
};

/// The second rule: each shell where the others put no material, or a void's one. A shell
/// is counted at a point of one of its faces clear of every other shell: on a face of
/// another the other winds a half there, and on two of its faces at once, an edge of it,
/// twice a half, a whole number that says nothing (`onShell`). Two solids of a union
/// touched along a line, a block's edge in a hull's face, laid in that face as a slit;
/// the face's point, the centroid of its triangle, fell on the slit, the block wound 1
/// there, and the sound union was said to overlap itself (`shell_overlaps`; a
/// locus_solids ReleaseSafe run on e83d2a0e, dk, 2026-11-22). A shell with no such point,
/// every face's on another shell, is left to the faces' own rule.
fn shellCounts(allocator: std.mem.Allocator, body: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    var shells: std.ArrayList(types.ShellIndex) = .empty;
    defer shells.deinit(allocator);
    var it = traverse.Shells.init(body);
    while (it.next() catch return corrupt(diag)) |s| {
        if (!try straightPlanar(body, s, diag)) return;
        try shells.append(allocator, s);
    }
    if (shells.items.len < 2) return;
    var triangles = try FaceTriangles.build(allocator, body, shells.items, diag);
    defer triangles.deinit(allocator);
    const tol = options.tolerance orelse body.tol;
    for (shells.items) |s| {
        try options.checkCancel();
        const expected: f64 = if (body.shell(s).kind == .void) 1 else 0;
        var last: f64 = expected;
        var faces = traverse.Faces.init(body, s);
        const material: f64 = decided: while (faces.next() catch return corrupt(diag)) |f| {
            const p = try facePoint(allocator, body, f, diag) orelse continue;
            for (shells.items) |t| {
                if (t != s and try onShell(body, t, p, tol, diag)) continue :decided;
            }
            var sum: f64 = 0;
            var clean = true;
            for (shells.items) |t| {
                if (t == s) continue;
                const w = try winding(body, &triangles, t, p, diag);
                const whole = @round(w);
                if (@abs(w - whole) > WHOLE) clean = false;
                sum += if (clean) whole else w;
            }
            last = sum;
            if (clean) break :decided sum;
        } else last;
        if (material != expected) return diag.fail(error.NotValid, .{ .code = .shell_overlaps, .entity = .of(.shell, @backingInt(s)), .measured = material, .threshold = expected });
    }
}

/// Whether probe `p` lies on shell `t` (planar faces), or may: within the intersection
/// tolerance of one of its faces' planes (`planar_faces.planeVerdict`), its foot there in
/// the face or on its boundary (`planar_faces.placed`, the paves' decision), or either at
/// its limit to rounding. The winding number of `t` about such a point is no count of its
/// material, and a probe at D27's band says nothing either (`planar_faces.placed`): the
/// next face's point is asked. The probe is a triangle's centroid, which a mirror's
/// triangulation and the other order's numbering move; refused at the band, a plate united
/// with a wedge on its face was made in place and refused mirrored ("a point on a face's
/// plane or not"), and two solids touching along a line cut by a box were made one way
/// round and refused the other ("a point on a face's boundary or not"; the edge matrix run
/// mirrored and swapped, the audit of order and frame, 2026-11-27).
fn onShell(body: *const Body, t: types.ShellIndex, p: Vec3, tol: Tolerance, diag: *Diagnostics) Error!bool {
    var faces = traverse.Faces.init(body, t);
    while (faces.next() catch return corrupt(diag)) |g| {
        const frame = planar_faces.frameOf(body, g) orelse continue;
        if (planar_faces.planeVerdict(frame, p, 0, tol) == .apart) continue;
        const height = vec.dot(vec.sub(p, frame.origin), frame.z);
        if (try planar_faces.placed(body, .own, g, vec.addScaled(p, frame.z, -height), 0, tol, diag) != .outside) return true;
    }
    return false;
}

/// Whether every face of shell `s` is planar with straight edges (the faces the winding
/// number sums by their triangulations, `FaceTriangles`).
fn straightPlanar(body: *const Body, s: types.ShellIndex, diag: *Diagnostics) Error!bool {
    var faces = traverse.Faces.init(body, s);
    while (faces.next() catch return corrupt(diag)) |f| {
        if (body.face(f).surface.kind != .plane) return false;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var coedges = traverse.Coedges.init(body, l);
            while (coedges.next() catch return corrupt(diag)) |c| {
                if (body.edge(body.coedge(c).edge).curve.kind != .line) return false;
            }
        }
    }
    return true;
}

/// Shell `s`'s winding number about `p`: the solid angle its faces subtend, signed by
/// their outward sense, over 4π (+1 inside an outer shell, −1 inside a void, 0 outside,
/// a fraction on or near it), each face's by its triangulation (`triangles`, built for
/// `s`'s faces). Straight planar faces only (`straightPlanar`).
pub fn winding(body: *const Body, triangles: *const FaceTriangles, s: types.ShellIndex, p: Vec3, diag: *Diagnostics) Error!f64 {
    var total: f64 = 0;
    var faces = traverse.Faces.init(body, s);
    while (faces.next() catch return corrupt(diag)) |f| {
        for (triangles.of[@backingInt(f)]) |corners| {
            total += solidAngle(vec.sub(body.point(corners[0]), p), vec.sub(body.point(corners[1]), p), vec.sub(body.point(corners[2]), p));
        }
    }
    return total / FOUR_PI;
}

/// Each face's own triangulation, as its vertices in its loops' sense: what the winding
/// number sums solid angles over. Not a fan from one corner, which for a face that is not
/// convex overlaps itself outside the face: the overlapping triangles' solid angles cancel
/// only by their signs, and for a point in the face's plane those are the rounding's of
/// each one's height (the 10K fuzz session, 2026-11-14: a sample in the notch of a
/// coplanar face of another shell wound 1, a whole number, and the shells were said to
/// overlap). A point in the plane outside the face lies in none of these triangles, each
/// of which subtends nothing there; on the face, the shell winds a half.
pub const FaceTriangles = struct {
    /// By face index: empty for a face of no shell built for.
    of: [][]const [3]types.VertexIndex,

    /// The triangulations of the faces of `shells` (each planar with straight edges); a
    /// face the triangulator refuses fails `NotValid` with its finding, the face named.
    pub fn build(allocator: std.mem.Allocator, body: *const Body, shells: []const types.ShellIndex, diag: *Diagnostics) Error!FaceTriangles {
        const of = try allocator.alloc([]const [3]types.VertexIndex, body.faces.items.len);
        @memset(of, &.{});
        var self: FaceTriangles = .{ .of = of };
        errdefer self.deinit(allocator);
        var rings: Rings = .{};
        defer rings.deinit(allocator);
        for (shells) |s| {
            var faces = traverse.Faces.init(body, s);
            while (faces.next() catch return corrupt(diag)) |f| of[@backingInt(f)] = try rings.triangles(allocator, body, f, diag);
        }
        return self;
    }

    pub fn deinit(self: *FaceTriangles, allocator: std.mem.Allocator) void {
        for (self.of) |corners| allocator.free(corners);
        allocator.free(self.of);
        self.* = undefined;
    }

    /// One face's rings in its plane, kept between faces.
    const Rings = struct {
        ring: std.ArrayList(u32) = .empty,
        steps: std.ArrayList(u32) = .empty,
        order: std.ArrayList(u32) = .empty,
        split: std.ArrayList(u32) = .empty,
        points: std.ArrayList(Vec2) = .empty,
        vertices: std.ArrayList(types.VertexIndex) = .empty,
        starts: std.ArrayList(u32) = .empty,

        fn deinit(self: *Rings, allocator: std.mem.Allocator) void {
            self.ring.deinit(allocator);
            self.steps.deinit(allocator);
            self.order.deinit(allocator);
            self.split.deinit(allocator);
            self.points.deinit(allocator);
            self.vertices.deinit(allocator);
            self.starts.deinit(allocator);
        }

        fn triangles(self: *Rings, allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error![]const [3]types.VertexIndex {
            const frame = planar_faces.frameOf(body, f) orelse return corrupt(diag);
            self.points.clearRetainingCapacity();
            self.vertices.clearRetainingCapacity();
            self.starts.clearRetainingCapacity();
            var loops = traverse.Loops.init(body, f);
            while (loops.next() catch return corrupt(diag)) |l| {
                self.ring.clearRetainingCapacity();
                self.steps.clearRetainingCapacity();
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(diag)) |c| {
                    try self.ring.append(allocator, @backingInt(body.coedgeStart(c)));
                    try self.steps.append(allocator, @backingInt(body.coedge(c).edge));
                }
                // A spur or a slit (the loop along an edge both ways, where another solid
                // touches the face along a line) bounds nothing, nor does a loop of one vertex
                self.order.clearRetainingCapacity();
                self.split.clearRetainingCapacity();
                try triangulate.splitSlits(allocator, self.ring.items, self.steps.items, &self.order, &self.split);
                for (self.split.items, 0..) |from, r| {
                    const to = if (r + 1 < self.split.items.len) self.split.items[r + 1] else self.order.items.len;
                    if (to - from < 3) continue;
                    try self.starts.append(allocator, @intCast(self.points.items.len));
                    for (self.order.items[from..to]) |k| {
                        const v = types.VertexIndex.of(self.ring.items[k]);
                        try self.points.append(allocator, planar_faces.flat(frame, body.point(v)));
                        try self.vertices.append(allocator, v);
                    }
                }
            }
            if (self.starts.items.len == 0) return &.{};
            try self.starts.append(allocator, @intCast(self.points.items.len));
            // The triangulator takes the outer ring counter-clockwise: mirrored when the
            // region runs the other way (by all its rings: a split loop's hole may come
            // first, each summed about its own first point, `math/area.zig`), so the
            // triangles run in the loops' sense either way. A region of no area to
            // rounding is left as it is, for the triangulator to refuse
            const points = self.points.items;
            if (signed_area.ofRings(points, self.starts.items).sign() == false) for (points) |*q| {
                q[1] = -q[1];
            };
            var scratch = Diagnostics.init(allocator);
            defer scratch.deinit();
            const made = triangulate.triangulate(allocator, .{ .points = points, .starts = self.starts.items }, &scratch) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    var finding = scratch.first().?;
                    finding.entity = .of(.face, @backingInt(f));
                    return diag.fail(error.NotValid, finding);
                },
            };
            defer allocator.free(made);
            const out = try allocator.alloc([3]types.VertexIndex, made.len);
            for (out, made) |*corners, t| corners.* = .{ self.vertices.items[t[0]], self.vertices.items[t[1]], self.vertices.items[t[2]] };
            return out;
        }
    };
};

/// The signed solid angle of the triangle `a b c` (corners relative to the point) seen
/// from the point: positive when it runs counter-clockwise seen from beyond it (van
/// Oosterom and Strackee, 1983).
fn solidAngle(a: Vec3, b: Vec3, c: Vec3) f64 {
    const la = vec.length(a);
    const lb = vec.length(b);
    const lc = vec.length(c);
    const det = vec.dot(a, vec.cross(b, c));
    const den = la * lb * lc + vec.dot(a, b) * lc + vec.dot(a, c) * lb + vec.dot(b, c) * la;
    return 2.0 * trig.atan2(det, den);
}

/// A point strictly inside planar face `f` with straight edges: the centroid of the
/// largest triangle of its triangulation, or null when it has none (a curved edge, a
/// boundary the triangulator refuses).
pub fn facePoint(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!?Vec3 {
    const frame = planar_faces.frameOf(body, f) orelse return null;
    var points: std.ArrayList(Vec2) = .empty;
    defer points.deinit(allocator);
    var starts: std.ArrayList(u32) = .empty;
    defer starts.deinit(allocator);
    var ring: std.ArrayList(u32) = .empty;
    defer ring.deinit(allocator);
    var steps: std.ArrayList(u32) = .empty;
    defer steps.deinit(allocator);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(allocator);
    var split: std.ArrayList(u32) = .empty;
    defer split.deinit(allocator);
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        ring.clearRetainingCapacity();
        steps.clearRetainingCapacity();
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            if (body.edge(body.coedge(c).edge).curve.kind != .line) return null;
            try ring.append(allocator, @backingInt(body.coedgeStart(c)));
            try steps.append(allocator, @backingInt(body.coedge(c).edge));
        }
        // Its spurs and slits bound nothing (`triangulate.splitSlits`)
        order.clearRetainingCapacity();
        split.clearRetainingCapacity();
        try triangulate.splitSlits(allocator, ring.items, steps.items, &order, &split);
        for (split.items, 0..) |from, r| {
            const to = if (r + 1 < split.items.len) split.items[r + 1] else order.items.len;
            if (to - from < 3) continue;
            try starts.append(allocator, @intCast(points.items.len));
            for (order.items[from..to]) |k| try points.append(allocator, planar_faces.flat(frame, body.point(types.VertexIndex.of(ring.items[k]))));
        }
    }
    if (starts.items.len == 0) return null;
    try starts.append(allocator, @intCast(points.items.len));
    return interiorPoint(allocator, frame, points.items, starts.items, &.{});
}

/// A point strictly inside the polygon of `rings` (`starts` as `triangulate.Polygon`'s,
/// the outer ring first, either way round, holes the other way) in `frame`'s plane, as far
/// as it can be found from the rings' edges and the segments `avoid` (what else bounds the
/// region: a slit through it): of the centroids of the triangles of its triangulation, the
/// one furthest from them; null when the triangulator refuses the rings. A centroid of
/// the largest triangle alone may lie on a slit, or on a vertex of one.
pub fn interiorPoint(allocator: std.mem.Allocator, frame: geometry.Frame, points: []Vec2, starts: []const u32, avoid: []const [2]Vec2) Error!?Vec3 {
    var candidates: std.ArrayList(Vec3) = .empty;
    defer candidates.deinit(allocator);
    try interiorPoints(allocator, frame, points, starts, avoid, &candidates);
    return if (candidates.items.len > 0) candidates.items[0] else null;
}

/// Points strictly inside the polygon, appended to `out`: the centroids of its
/// triangulation's triangles, the furthest from the rings' edges and `avoid` first; then, in
/// that order, each triangle's incenter (the point furthest from its sides), the centroids
/// of the three triangles each centroid makes with its triangle's sides, and the points
/// halfway from each centroid to its triangle's corners: each triangle covered at its middle
/// and toward each corner. A caller whose first point lands where it can decide nothing (on
/// another body's boundary) tries the next, since a region's every interior point has its
/// class: a single triangle's centroid, on the corner of a solid touching the face there,
/// was once the only candidate (the solids fuzzer, 2026-11-13); a thin triangle's centroid
/// lies a third of the way across it, nearer one side than its incenter (the gap draws,
/// 2026-11-14: a plane's section of a flat tetrahedron 4.2e-5 across, its centroid the zone
/// from a face it crosses at 45°); and a face 3e-4 rad off another body's face, its edge
/// within the tolerance over it, lies within the zone of it but toward its far corner (the
/// same day). None when the triangulator refuses the rings.
pub fn interiorPoints(allocator: std.mem.Allocator, frame: geometry.Frame, points: []Vec2, starts: []const u32, avoid: []const [2]Vec2, out: *std.ArrayList(Vec3)) Error!void {
    if (starts.len < 2) return;
    // Counter-clockwise outer ring: mirrored when the region runs the other way (by all
    // its rings, the outer one not always first), each ring summed about its own first
    // point (`math/area.zig`): about the frame's origin, a 1e-3 square 1.2e5 out in it
    // summed to -3.8e-6 for +2e-6, was mirrored, and the triangulator refused it (the
    // audit of 2026-12-06, G1). A region of no area to rounding runs neither way: none
    const mirror = !(signed_area.ofRings(points, starts).sign() orelse return);
    if (mirror) for (points) |*q| {
        q[1] = -q[1];
    };
    defer if (mirror) for (points) |*q| {
        q[1] = -q[1];
    };
    var scratch = Diagnostics.init(allocator);
    defer scratch.deinit();
    const triangles = triangulate.triangulate(allocator, .{ .points = points, .starts = starts }, &scratch) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
    defer allocator.free(triangles);
    // In the rings' own coordinates, where `avoid` is given
    const Candidate = struct { corners: [3]Vec2, at: Vec2, clearance: f64 };
    var found: std.ArrayList(Candidate) = .empty;
    defer found.deinit(allocator);
    var bounded = try Bounds.init(allocator, points, starts, avoid, mirror, triangles.len);
    defer bounded.deinit(allocator);
    for (triangles) |t| {
        var corners: [3]Vec2 = undefined;
        for (&corners, t) |*corner, k| corner.* = points[k];
        if (vec.cross2(vec.sub2(corners[1], corners[0]), vec.sub2(corners[2], corners[0])) <= 0) continue;
        if (mirror) for (&corners) |*corner| {
            corner[1] = -corner[1];
        };
        const g = centroidOf(corners[0], corners[1], corners[2]);
        try found.append(allocator, .{ .corners = corners, .at = g, .clearance = bounded.clearance(g) });
    }
    // The clearest centroid first, ties in the triangulation's order; then, in that order,
    // the centroids of the three triangles each centroid makes with its triangle's sides
    // (a second chance, not worth a clearance each: a 1000-sided face's every sample
    // measured against its every edge doubled a boolean's time, 2026-11-13)
    const Order = struct {
        fn lessThan(_: void, x: Candidate, y: Candidate) bool {
            return x.clearance > y.clearance;
        }
    };
    std.mem.sort(Candidate, found.items, {}, Order.lessThan);
    for (found.items) |c| try out.append(allocator, frame.toWorld(.{ c.at[0], c.at[1], 0 }));
    for (found.items) |c| {
        const q = incenterOf(c.corners[0], c.corners[1], c.corners[2]);
        try out.append(allocator, frame.toWorld(.{ q[0], q[1], 0 }));
    }
    for (found.items) |c| {
        const k = c.corners;
        for ([_]Vec2{ centroidOf(k[0], k[1], c.at), centroidOf(k[1], k[2], c.at), centroidOf(k[2], k[0], c.at) }) |q| try out.append(allocator, frame.toWorld(.{ q[0], q[1], 0 }));
    }
    for (found.items) |c| {
        for (c.corners) |corner| {
            const q = vec.lerp2(c.at, corner, 0.5);
            try out.append(allocator, frame.toWorld(.{ q[0], q[1], 0 }));
        }
    }
}

/// What bounds a region, its rings' edges and what else does, and how far a point of it is from the
/// nearest: of a region of many triangles from a tree, as the scan of every edge for each took a
/// comb's end cut off longer than all the rest of the cut (find uy).
const Bounds = struct {
    segments: []const [2]Vec2,
    tree: ?bvh_mod.Bvh = null,

    /// Triangles times edges a scan is kept to.
    const SCANNED = 1024;

    fn init(allocator: std.mem.Allocator, points: []const Vec2, starts: []const u32, avoid: []const [2]Vec2, mirror: bool, triangles: usize) Error!Bounds {
        var segments: std.ArrayList([2]Vec2) = .empty;
        errdefer segments.deinit(allocator);
        for (0..starts.len - 1) |r| {
            const ring = points[starts[r]..starts[r + 1]];
            for (ring, 0..) |p, i| {
                const q = ring[(i + 1) % ring.len];
                try segments.append(allocator, if (mirror) .{ .{ p[0], -p[1] }, .{ q[0], -q[1] } } else .{ p, q });
            }
        }
        try segments.appendSlice(allocator, avoid);
        var self: Bounds = .{ .segments = try segments.toOwnedSlice(allocator) };
        errdefer allocator.free(self.segments);
        if (triangles * self.segments.len <= SCANNED or scan.scanning()) return self;
        const boxes = try allocator.alloc(geometry.Box3, self.segments.len);
        defer allocator.free(boxes);
        for (boxes, self.segments) |*box, s| {
            box.* = geometry.Box3.ofPoint(.{ s[0][0], s[0][1], 0 });
            box.grow(.{ s[1][0], s[1][1], 0 });
        }
        self.tree = try bvh_mod.Bvh.build(allocator, boxes);
        return self;
    }

    fn deinit(self: *Bounds, allocator: std.mem.Allocator) void {
        allocator.free(self.segments);
        if (self.tree) |*tree| tree.deinit(allocator);
    }

    fn clearance(self: *const Bounds, p: Vec2) f64 {
        var ask: Ask = .{ .segments = self.segments, .p = p };
        const tree = self.tree orelse {
            for (0..self.segments.len) |i| _ = ask.visit(@intCast(i));
            return ask.least;
        };
        const at = vec.Vec3{ p[0], p[1], 0 };
        const near = tree.nearestBy(at, std.math.inf(f64), &ask, Ask.measure) orelse return ask.least;
        // And whatever is as near but for the rounding of its box
        const d = ask.measure(near);
        tree.query(geometry.Box3.ofPoint(at).inflated(d + canonical.roundingAt(d + @abs(p[0]) + @abs(p[1]))), &ask, Ask.visit);
        return ask.least;
    }

    const Ask = struct {
        segments: []const [2]Vec2,
        p: Vec2,
        least: f64 = std.math.inf(f64),

        fn measure(self: *Ask, i: u32) f64 {
            work.add(.region_edges, 1);
            return segmentDistance(self.p, self.segments[i][0], self.segments[i][1]);
        }

        fn visit(self: *Ask, i: u32) bool {
            self.least = @min(self.least, self.measure(i));
            return true;
        }
    };
};

/// The point of triangle `a b c` furthest from its sides: its corners weighted by the
/// lengths of the sides facing them.
fn incenterOf(a: Vec2, b: Vec2, c: Vec2) Vec2 {
    const la = vec.distance2(b, c);
    const lb = vec.distance2(c, a);
    const lc = vec.distance2(a, b);
    const sum = la + lb + lc;
    return .{ (la * a[0] + lb * b[0] + lc * c[0]) / sum, (la * a[1] + lb * b[1] + lc * c[1]) / sum };
}

fn centroidOf(a: Vec2, b: Vec2, c: Vec2) Vec2 {
    return .{ (a[0] + b[0] + c[0]) / 3.0, (a[1] + b[1] + c[1]) / 3.0 };
}

/// The distance from `p` to the segment from `a` to `b` (`incidence.segmentDistance2`, the one 2D reading).
fn segmentDistance(p: Vec2, a: Vec2, b: Vec2) f64 {
    return incidence.segmentDistance2(a, b, p);
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
