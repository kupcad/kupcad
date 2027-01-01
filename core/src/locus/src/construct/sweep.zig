//! Sweeps (docs/architecture.md §7.1): a planar sheet (a sketch) swept along a vector
//! (`extrude`) or about an axis in its plane (`revolve`) into a solid, by the generator ×
//! director table: a generator vertex along the director makes an edge, a generator edge
//! a face, the generator face the caps. The surface of each swept edge follows its kind:
//! along a vector, a line gives a plane, an arc swept along its own normal a cylinder, any
//! other curve (or an arc swept askew) a linear-extrusion surface; about an axis, a line
//! along it a cylinder, across it a plane, oblique a cone, an arc centred on the axis a
//! sphere, off it a torus, any other curve a surface of revolution; a vertex on the axis
//! sweeps a degenerate edge and an edge along the axis no face (`edgesAlongAxis`: its ends
//! on the axis and nothing of it off it, so a line, never an arc bulging from the axis back
//! to it, which sweeps a ball or a lens). The faces are sewn, as the
//! primitives are, with every loop counter-clockwise about its face's outward normal,
//! which is the traversal's tangent turned about the sheet's normal; a hole of the sheet
//! is a hole through the solid. A full turn is split at 0 and π (D7), a turn past π at
//! its middle, its planes whole across the splits (`planeWhole`); a partial turn gets the
//! sheet as its two end caps. Every record is addressed by index; the arrays the face
//! specifications point into are sized first and never grow.

const std = @import("std");
const vec = @import("../math/vec.zig");
const union_find = @import("../math/union_find.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Affine = @import("../math/mat.zig").Affine;
const diagnostics = @import("../diagnostics.zig");
const trace = @import("../io/trace.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const euler = @import("../topology/euler.zig");
const sew = @import("sew.zig");
const transform = @import("transform.zig");
const primitives = @import("primitives.zig");
const check = @import("../topology/check.zig");
const cover = @import("../topology/cover.zig");
const intern_set = @import("../spatial/intern_set.zig");
const Smooth = @import("../topology/smooth.zig").Smooth;
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const curve_surface = @import("../intersect/curve_surface.zig");
const bbox = @import("../topology/bbox.zig");
const in_face = @import("../query/in_face.zig");
const overlap = @import("../query/overlap.zig");
const FaceIndex = @import("../query/index.zig").FaceIndex;
const Bvh = @import("../spatial/bvh.zig").Bvh;
const Body = body_mod.Body;
const Builder = primitives.Builder;
const Vec3 = vec.Vec3;
const Frame = geometry.Frame;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// Edges per side face at most (three on a plane whose inner arc is a point).
const SIDE_EDGES = 4;
/// The points a face asks a partial turn's cap to hold (`capHolds`).
const CAP_HOLDS = 2;
/// How near a touch of the axis an end of its arc on the axis stands for it (`splitArcs`), in
/// shortest edges: past it both pieces are edges clear of the shortest. Less than one is too
/// few (tested); how many more decides next to nothing: at 50, 500 and with no limit every test
/// holds, and of 13,258 random discs with a vertex or two beside the touch only some with one
/// about a zone off the axis differ, made here or refused.
const TOUCH_CLEAR: f64 = 2;
/// What a partial turn whose caps lie over each other is refused as (`refuseCapsOver`): the measured
/// value how far over, at most.
const CAPS_OVER = "a partial turn's caps over each other, the profile past the axis by part of the zone,";
/// What a profile's point the zone from the axis to rounding is refused with, either side of it.
const AXIS_TIE = "a point of the profile the zone from the axis to rounding: on it or not, either could be computed";

/// Refuses a `direction` that does not leave the plane of each of `sheet`'s faces, or rises over it
/// by less than a solid's features lie apart: leaning far enough past the angle a direction rose by
/// less than the zone, both caps were one plane, and the solid between them was made, of no volume.
/// `scale` the size of the solid's coordinates.
fn refuseLowRise(sheet: *const Body, direction: Vec3, scale: f64, tol: Tolerance, diag: *Diagnostics) Error!void {
    for (sheet.faces.items, 0..) |face, f| {
        if (face.flags.tombstone) continue;
        const rise = vec.dot(direction, sheet.geometry.planes.items[face.surface.index].outward(face.same_sense));
        const along = rise / vec.length(direction);
        switch (outOfPlane(along, tol)) {
            .same => return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the direction's rise from the profile's plane", .measured = along }),
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .{ .kind = .argument }, .label = "the direction's rise from the profile's plane, the angular tolerance: along it or not, either could be computed; the rise", .measured = c.measured, .threshold = c.limit }),
            .apart => {},
        }
        switch (check.lengthVerdict(@abs(rise), scale, tol)) {
            .same => return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, f), .label = "the solid's two caps, the height over the profile's plane", .measured = @abs(rise), .threshold = check.shortest(tol) }),
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, f), .label = "the solid's two caps, the minimum feature size apart to rounding: apart or not, either could be computed", .measured = c.measured, .threshold = c.limit }),
            .apart => {},
        }
    }
}

/// The sheet swept along `direction` (its length the height): a solid whose bottom cap is
/// the sheet and whose top cap is the sheet moved by `direction`. The sheet must be flat
/// (every face on a plane) and `direction` must leave its plane. The input is untouched.
pub fn extrude(allocator: std.mem.Allocator, input: *const Body, direction: Vec3, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    for (direction) |c| try diagnostics.input.finite(diag, "the direction", c);
    try options.checkCancel();
    try trace.arguments(allocator, &options, "extrude", .{ .direction = direction });
    if (input.kind != .sheet or input.isEmpty()) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "the profile: a sheet" });
    const tol = options.tolerance orelse input.tol;
    // An arc across its curve's seam, as a sheet read from outside may have one, in two there
    // (D7), as the sketches' own are (`arcSpecs`)
    var split = try splitAtSeams(allocator, input, tol, diag);
    defer if (split) |*s| s.deinit();
    const sheet: *const Body = if (split) |*s| s else input;
    const height = vec.length(direction);
    // As long as the shortest edge the checker allows (`check.lengthVerdict`): an upright
    // edge is the height long, between a vertex of the sheet and its copy, and at the size
    // of the largest such pair. By the plain comparison, a height the minimum feature long
    // to rounding was refused `not_positive` below it and `at_tolerance` by the checker
    // above it, by the placement's rounding (find ky's review). Read at the size the
    // checker reads the extruded solid's edges at, its largest vertex's length and curve's
    // reach (`extent`):
    // at the largest coordinate, which a turn about z grows by up to √2, a square turned
    // was refused `not_positive` here or `at_tolerance` by the checker by the turn, its
    // height 2e-5 and 1.7e-14 short (the review of 86459232, find lb)
    var scale: f64 = 0;
    for (sheet.vertices.items) |v| {
        if (v.tombstone) continue;
        const p = sheet.geometry.point(v.point);
        scale = @max(scale, vec.length(p), vec.length(vec.add(p, direction)), v.computed_at);
    }
    for (sheet.edges.items) |e| {
        if (e.flags.tombstone) continue;
        const curve = sheet.geometry.curve(e.curve);
        scale = @max(scale, check.curveReach(curve, vec.ZERO3), check.curveReach(curve, direction));
    }
    switch (check.lengthVerdict(height, scale, tol)) {
        .same => return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the height", .measured = height, .threshold = check.shortest(tol) }),
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .{ .kind = .argument }, .label = "the height, the minimum feature size to rounding: an edge that long too short or not, either could be computed", .measured = c.measured, .threshold = c.limit }),
        .apart => {},
    }
    const d_hat = vec.scale(direction, 1.0 / height);

    // Sized first: the sheet's loops and coedges, each a cap loop pair and a side face
    const counts = try countSheet(sheet, diag);
    if (counts.coedges > options.limits.faces_per_body) return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "the profile's edges", .measured = @floatFromInt(counts.coedges), .threshold = @floatFromInt(options.limits.faces_per_body) });
    try refuseLowRise(sheet, direction, scale, tol, diag);

    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    // A swept solid touching itself is refused, as the boolean refuses its own result
    // (`Builder.finish`, `overlap.refuseMade`): inside one solid at a shared vertex or
    // edge, `pinched` (a sheet through a point twice, its hole touching its side, extruded
    // touches itself along a line, revolved its void touches its outer shell along a
    // circle; Leo, 2026-11-14); within the tolerance where its features come nearer than a
    // solid's minimum feature size, `below_feature_size` (a sheet keeps its features apart
    // past the zone, a solid its faces past the intersection tolerance, twice that, so a
    // sound sheet's strip between the two wide sweeps a wall whose sides lie on each other;
    // bv)
    b.options = options;
    b.made = "faces of the swept solid, within its features nearer than the minimum feature size,";
    try keepSheetTags(&b, sheet);

    // The sheet's vertices at the bottom and the top of the solid
    const bottom = try allocator.alloc(types.VertexIndex, sheet.vertices.items.len);
    defer allocator.free(bottom);
    const top = try allocator.alloc(types.VertexIndex, sheet.vertices.items.len);
    defer allocator.free(top);
    var smooth = Smooth.init(allocator, sheet) catch return diag.fail(error.OutOfMemory, .{ .code = .limit_exceeded, .label = "the profile's smooth vertices" });
    defer smooth.deinit(allocator);
    for (sheet.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const p = sheet.geometry.point(v.point);
        bottom[i] = try sweptVertex(&b, sheet, &smooth, .of(i), p);
        top[i] = try sweptVertex(&b, sheet, &smooth, .of(i), vec.add(p, direction));
    }
    // Every line and side plane the solid asks for, decided as sets (`Builder.decideLines`,
    // `decidePlanes`): asked edge by edge, the first kept took a later one it held, in the
    // order of the sheet's loops, which a mirror reverses (a notch's two sides on one plane,
    // one end lifted half the zone, one record in place and two mirrored, 2026-12-09)
    try decideExtruded(&b, sheet, &smooth, direction, d_hat);

    // What the face specifications point into: the caps' edges (bottom, then top, in
    // coedge order), the caps' loops (bottom, then top, in loop order), each side's four
    // edges and its one loop
    const cap_edges = try allocator.alloc(sew.EdgeSpec, 2 * counts.coedges);
    defer allocator.free(cap_edges);
    const cap_loops = try allocator.alloc(sew.LoopSpec, 2 * counts.loops);
    defer allocator.free(cap_loops);
    const side_edges = try allocator.alloc([4]sew.EdgeSpec, counts.coedges);
    defer allocator.free(side_edges);
    const side_loops = try allocator.alloc([1]sew.LoopSpec, counts.coedges);
    defer allocator.free(side_loops);
    const specs = try allocator.alloc(sew.FaceSpec, counts.coedges + 2 * counts.faces);
    defer allocator.free(specs);
    var conics = try CopiedConics.init(allocator, sheet, 2, null);
    defer conics.deinit(allocator);
    var kept_sides: Sides = .{};
    defer kept_sides.deinit(allocator);

    var ci: usize = 0;
    var li: usize = 0;
    var fi: usize = 0;
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            try options.checkCancel();
            const face = sheet.face(f);
            const plane = sheet.geometry.planes.items[face.surface.index];
            // The sheet's outward normal: its loops run counter-clockwise about it
            const n_sheet = plane.outward(face.same_sense);
            const along = vec.dot(d_hat, n_sheet);
            // The cap facing the sheet's way keeps its loops' direction; the other one
            // reverses them
            const n_bottom = if (along > 0) vec.neg(n_sheet) else n_sheet;
            // Caps: the sheet's plane and its copy along the direction, a plane the sheet's
            // other faces share and no other comes near
            const bottom_cap = try b.facingPlane(Frame.init(plane.frame.origin, plane.frame.x, n_bottom), &.{});
            const top_cap = try b.facingPlane(Frame.init(vec.add(plane.frame.origin, direction), plane.frame.x, vec.neg(n_bottom)), &.{});
            const bottom_plane = bottom_cap.surface;
            const top_plane = top_cap.surface;
            var bottom_box = geometry.Box2.empty;
            var top_box = geometry.Box2.empty;
            const first_loop = li;

            var face_loops = traverse.Loops.init(sheet, f);
            while (face_loops.next() catch return corrupt(diag)) |l| : (li += 1) {
                const first = ci;
                var it = traverse.Coedges.init(sheet, l);
                while (it.next() catch return corrupt(diag)) |c| : (ci += 1) {
                    const coedge = sheet.coedge(c);
                    const edge = sheet.edge(coedge.edge);
                    const va = sheet.coedgeStart(c);
                    const vb = sheet.coedgeEnd(c);
                    const pa = sheet.geometry.point(sheet.vertex(va).point);
                    const pb = sheet.geometry.point(sheet.vertex(vb).point);
                    const curve = sheet.geometry.curve(edge.curve);
                    const low = try copyCurve(&b, conics.at(0, edge.curve), curve, .{ edge.t0, edge.t1 }, &Affine.identity, pa, pb, coedge.same_sense);
                    const high = try copyCurve(&b, conics.at(1, edge.curve), curve, .{ edge.t0, edge.t1 }, &Affine.translate(direction), vec.add(pa, direction), vec.add(pb, direction), coedge.same_sense);
                    const ends = Ends{ .bottom_a = bottom[@backingInt(va)], .bottom_b = bottom[@backingInt(vb)], .top_a = top[@backingInt(va)], .top_b = top[@backingInt(vb)], .passage_a = passageAt(c), .passage_b = passageAt(coedge.next) };
                    cap_edges[ci] = .{ .start = ends.bottom_a, .end = ends.bottom_b, .curve = low.curve, .t0 = low.t0, .t1 = low.t1, .forward = low.forward, .off = edge.off_face + low.own() };
                    cap_edges[counts.coedges + ci] = .{ .start = ends.top_a, .end = ends.top_b, .curve = high.curve, .t0 = high.t0, .t1 = high.t1, .forward = high.forward, .off = edge.off_face + high.own() };
                    growByCurve(&bottom_box, b.body.geometry.surface(bottom_plane).plane, b.body.geometry.curve(low.curve), low.t0, low.t1);
                    growByCurve(&top_box, b.body.geometry.surface(top_plane).plane, b.body.geometry.curve(high.curve), high.t0, high.t1);
                    specs[fi] = try sideFace(&b, &kept_sides, edge.curve, curve, low, high, ends, pa, pb, direction, d_hat, n_sheet, &side_edges[ci]);
                    side_loops[ci] = .{.{ .edges = &side_edges[ci] }};
                    specs[fi].loops = &side_loops[ci];
                    specs[fi].attribute = face.attribute;
                    fi += 1;
                }
                const bottom_edges = cap_edges[first..ci];
                const top_edges = cap_edges[counts.coedges + first .. counts.coedges + ci];
                if (along > 0) reverseLoop(bottom_edges) else reverseLoop(top_edges);
                cap_loops[li] = .{ .edges = bottom_edges };
                cap_loops[counts.loops + li] = .{ .edges = top_edges };
            }
            specs[fi] = .{ .surface = bottom_plane, .same_sense = bottom_cap.same_sense, .loops = cap_loops[first_loop..li], .uv_box = bottom_box, .off = bottom_cap.off, .tag = face.tag, .attribute = face.attribute };
            specs[fi + 1] = .{ .surface = top_plane, .same_sense = top_cap.same_sense, .loops = cap_loops[counts.loops + first_loop .. counts.loops + li], .uv_box = top_box, .off = top_cap.off, .tag = face.tag, .attribute = face.attribute };
            fi += 2;
        }
    }
    // The builder's body, which its errdefer frees on a refusal, through the rules of a
    // made solid (`Builder.finish`)
    return b.finish(specs, .outer);
}

/// Whether an extrusion's direction leaves a plane, `sine` its part along the normal: within the
/// angular tolerance it lies in it, at that to rounding `at_tolerance` (D27). By the plain
/// comparison one at the limit was swept in one frame and refused `not_positive` in the next
/// (find nw).
fn outOfPlane(sine: f64, tol: Tolerance) canonical.Verdict {
    return canonical.verdict(&.{canonical.Comparison.angle(@abs(sine), tol.angle)});
}

/// The solid's vertex at `p`, where the sweep takes the profile's vertex `v`. One that
/// decides nothing (`topology/smooth.zig`: where the build or `splitArcs` split a circle)
/// keeps a point of its own, as in the sheet (`Builder.seamVertex`): interned as the others,
/// a split within the zone of another vertex along the arc was that vertex, off its circle
/// by as much, and the zone from it to rounding refused `at_tolerance`. A disc 1.1 zones in
/// radius measured a longer edge than it has and was refused `sliver_face` for it, or made,
/// by how it lay in its plane. So are the line it is extruded along (`Builder.seamLines`)
/// and the circle it is turned along (`Place.latitude`): taken for a corner's beside it, the
/// seam's vertices lay off their edge.
fn sweptVertex(b: *Builder, profile: *const Body, smooth: *const Smooth, v: types.VertexIndex, p: Vec3) Error!types.VertexIndex {
    return if (smooth.decidesNothing(v)) b.seamVertex(p) else cornerOf(b, profile.vertex(v).*, p);
}

/// The solid's corner at `p`, which the sweep takes the profile's corner `v` to: computed at what
/// that was, no less (`types.Vertex.computed_at`; find lp).
fn cornerOf(b: *Builder, v: types.Vertex, p: Vec3) Error!types.VertexIndex {
    const made = try b.vertex(p);
    const vertex = b.body.vertex(made);
    vertex.computed_at = @max(vertex.computed_at, v.computed_at);
    return made;
}

/// The lines and the side planes `extrude` asks for, each as it asks: the caps' copies of
/// the sheet's straight edges, every edge's two uprights, and each straight edge's side
/// with its four corners; decided as sets, but the upright of a vertex that decides nothing
/// (`smooth`), a seam, which is a line of its own (`Builder.seamLines`): asked with the
/// others, one the zone from a corner's was refused `at_tolerance`. The caps' planes, of exact geometry and asked
/// with no corners, one at a time and first, as `extrude` asks them, so a side nearly in a
/// cap's plane (a strip swept askew, its rise 1.5 zones) is no cap's record. A direction along
/// the sheet has been refused (`refuseLowRise`); a side along its own edge is skipped here and
/// refused there.
fn decideExtruded(b: *Builder, sheet: *const Body, smooth: *const Smooth, direction: Vec3, d_hat: Vec3) Error!void {
    const allocator = b.allocator;
    var pieces: std.ArrayList(intern_set.Piece) = .empty;
    defer pieces.deinit(allocator);
    var seams: std.ArrayList(intern_set.Piece) = .empty;
    defer seams.deinit(allocator);
    var corners: std.ArrayList([4]Vec3) = .empty;
    defer corners.deinit(allocator);
    var frames: std.ArrayList(Frame) = .empty;
    defer frames.deinit(allocator);
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(b.diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
        while (faces.next() catch return corrupt(b.diag)) |f| {
            const face = sheet.face(f);
            const plane = sheet.geometry.planes.items[face.surface.index];
            const n_sheet = plane.outward(face.same_sense);
            const along = vec.dot(d_hat, n_sheet);
            const n_bottom = if (along > 0) vec.neg(n_sheet) else n_sheet;
            _ = try b.facingPlane(Frame.init(plane.frame.origin, plane.frame.x, n_bottom), &.{});
            _ = try b.facingPlane(Frame.init(vec.add(plane.frame.origin, direction), plane.frame.x, vec.neg(n_bottom)), &.{});
            var loops = traverse.Loops.init(sheet, f);
            while (loops.next() catch return corrupt(b.diag)) |l| {
                var it = traverse.Coedges.init(sheet, l);
                while (it.next() catch return corrupt(b.diag)) |c| {
                    const coedge = sheet.coedge(c);
                    const edge = sheet.edge(coedge.edge);
                    const pa = sheet.geometry.point(sheet.vertex(sheet.coedgeStart(c)).point);
                    const pb = sheet.geometry.point(sheet.vertex(sheet.coedgeEnd(c)).point);
                    // In `extrude`'s order: the caps' copies, then the uprights
                    const curve = sheet.geometry.curve(edge.curve);
                    if (curve == .line) {
                        try pieces.append(allocator, .{ pa, pb });
                        try pieces.append(allocator, .{ vec.add(pa, direction), vec.add(pb, direction) });
                    }
                    for ([_]types.VertexIndex{ sheet.coedgeStart(c), sheet.coedgeEnd(c) }, [_]Vec3{ pa, pb }) |v, p| {
                        const uprights = if (smooth.decidesNothing(v)) &seams else &pieces;
                        try uprights.append(allocator, .{ p, vec.add(p, direction) });
                    }
                    if (curve != .line) continue;
                    try frames.append(allocator, sideFrame(pa, pb, d_hat, n_sheet) orelse continue);
                    try corners.append(allocator, sideCorners(pa, pb, direction));
                }
            }
        }
    }
    const faces = try allocator.alloc(intern_set.Face, frames.items.len);
    defer allocator.free(faces);
    for (faces, frames.items, corners.items) |*face, frame, *c| face.* = .{ .frame = frame, .holds = c };
    try b.decideLines(pieces.items);
    try b.seamLines(seams.items);
    try b.decidePlanes(faces);
}

/// The lines `revolve` asks for, each as it asks: each straight edge of the profile, and
/// each edge along the axis (`edgesAlongAxis`), which is a line whatever its curve, between
/// its vertices at each of the `splits` angles (`verts`, the profile's vertices at each);
/// those along the axis decided as a set, being one line whatever they come from, the rest by the
/// profile's own lines (`Builder.sweptLines`), which `levelProfile` has decided. In the set, a
/// cone all but flat had its generator up to the zone off it, taken for the one across the axis
/// from it, two outlines' cylinders or cones each other's, and either was refused `at_tolerance`
/// by how the two lay (find oz); and a line across the axis that bounds planes alone, taken for
/// another outline's part of the zone along it, lay that far off its own (find pl).
fn decideRevolved(b: *Builder, sheet: *const Body, along: []const bool, verts: []const types.VertexIndex, splits: usize) Error!void {
    const allocator = b.allocator;
    const n_vertices = sheet.vertices.items.len;
    var pieces: std.ArrayList(intern_set.Piece) = .empty;
    defer pieces.deinit(allocator);
    var generators: std.ArrayList(Builder.SweptLine) = .empty;
    defer generators.deinit(allocator);
    var faces = traverse.BodyFaces.init(sheet);
    while (faces.next() catch return corrupt(b.diag)) |f| {
        var loops = traverse.Loops.init(sheet, f);
        while (loops.next() catch return corrupt(b.diag)) |l| {
            var it = traverse.Coedges.init(sheet, l);
            while (it.next() catch return corrupt(b.diag)) |c| {
                const e = sheet.coedge(c).edge;
                if (sheet.geometry.curve(sheet.edge(e).curve) != .line and !along[@backingInt(e)]) continue;
                const ia = @backingInt(sheet.coedgeStart(c));
                const ib = @backingInt(sheet.coedgeEnd(c));
                for (0..splits) |k| {
                    const piece: intern_set.Piece = .{ b.body.point(verts[k * n_vertices + ia]), b.body.point(verts[k * n_vertices + ib]) };
                    if (along[@backingInt(e)]) try pieces.append(allocator, piece) else try generators.append(allocator, .{ .ends = piece, .line = sheet.edge(e).curve, .copy = @intCast(k) });
                }
            }
        }
    }
    try b.decideLines(pieces.items);
    try b.sweptLines(generators.items);
}

/// The sheet turned about the axis through `origin` along `axis`, which must lie in the
/// sheet's plane, by `angle` radians (counter-clockwise seen from the axis's tip; negative
/// the other way; a full turn at ±2π, or short of it by no more than the angular tolerance
/// and the zone at the profile's largest radius): a solid. A partial turn whose caps come within the
/// intersection tolerance of each other at the profile's smallest radius off the axis is
/// refused (`below_feature_size`, `Turn.of`). The sheet must lie on one side of
/// the axis, the one `axis × normal` points to, its x being the distance from it; a point on it is allowed (an apex, a pole), an edge along it too (it sweeps
/// nothing, `edgesAlongAxis`), but not an outline of nothing else (`refuseSweepingNothing`):
/// a profile never turns into nothing, or loses a hole or a region, without a finding. The
/// input is untouched.
pub fn revolve(allocator: std.mem.Allocator, input: *const Body, axis_origin: Vec3, axis: Vec3, angle: f64, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    for (axis_origin) |c| try diagnostics.input.finite(diag, "the axis origin", c);
    for (axis) |c| try diagnostics.input.finite(diag, "the axis", c);
    try diagnostics.input.finite(diag, "the angle", angle);
    try options.checkCancel();
    try trace.arguments(allocator, &options, "revolve", .{ .origin = axis_origin, .axis = axis, .angle = angle });
    if (input.kind != .sheet or input.isEmpty()) return diag.fail(error.InvalidInput, .{ .code = .empty_input, .label = "the profile: a sheet" });
    const tol = options.tolerance orelse input.tol;
    const along_axis = vec.normalized(axis) orelse return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the axis's length" });
    if (!(@abs(angle) > 0)) return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the angle", .measured = @abs(angle) });
    const frame = try profileFrame(input, axis_origin, along_axis, tol, diag);
    const origin = frame.origin;
    const z = frame.z;
    // The profile in the axis's plane
    var moved: ?Body = if (frame.onto) |*map| try transform.transform(allocator, input, map, .{ .tolerance = tol, .limits = options.limits, .cancel = options.cancel }, diag) else null;
    defer if (moved) |*m| m.deinit();
    const placed: *const Body = if (moved) |*m| m else input;
    // The profile with every arc split at its torus's seam (D7) and where it touches the axis,
    // and its lines level with the axis or across it to the zone made so
    var profile = try splitArcs(allocator, placed, frame, tol, diag);
    defer profile.deinit();
    try levelProfile(allocator, &profile, frame, tol, diag);
    try centreArcs(allocator, &profile, frame, tol, diag);
    const sheet = &profile;
    // The angle by what it opens across the profile, a length (`Turn.of`): a turn short of
    // the full one by no more than the zone at the largest radius is the full one, and a
    // partial turn whose caps lie within the intersection tolerance of each other at the
    // smallest radius off the axis is below a solid's feature size. Not by the angle
    // against the parametric tolerance, 1e-5 taken as radians whatever the radius: at a
    // radius of 100 a turn 8e-6 short leaves a gap 8e-4 wide and was closed, and at 1000 a
    // wedge 8e-3 thick was no angle (the audit of 2026-11-22). Each a verdict (D27): at its
    // limit to rounding refused, `at_tolerance`, never decided by the placement's rounding
    // of the reach
    const reach = profileReach(sheet, frame, tol);
    const turn = try Turn.of(angle, reach, tol, diag);

    const counts = try countSheet(sheet, diag);
    const sides = counts.coedges * turn.spans();
    if (sides > options.limits.faces_per_body) return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "the profile's edges", .measured = @floatFromInt(sides), .threshold = @floatFromInt(options.limits.faces_per_body) });

    var b = try Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    // A swept solid touching itself is refused, as the boolean refuses its own result
    // (`Builder.finish`, `overlap.refuseMade`): inside one solid at a shared vertex or
    // edge, `pinched` (a sheet through a point twice, its hole touching its side, extruded
    // touches itself along a line, revolved its void touches its outer shell along a
    // circle; Leo, 2026-11-14); within the tolerance where its features come nearer than a
    // solid's minimum feature size, `below_feature_size` (a sheet keeps its features apart
    // past the zone, a solid its faces past the intersection tolerance, twice that, so a
    // sound sheet's strip between the two wide sweeps a wall whose sides lie on each other;
    // bv)
    b.options = options;
    b.made = "faces of the swept solid, within its features nearer than the minimum feature size,";
    try keepSheetTags(&b, sheet);
    const g = &b.body.geometry;

    // The sheet's vertices at each split angle, with their place about the axis; a
    // vertex on the axis is one record at every angle
    const n_vertices = sheet.vertices.items.len;
    const verts = try allocator.alloc(types.VertexIndex, turn.splits * n_vertices);
    defer allocator.free(verts);
    const places = try allocator.alloc(Place, n_vertices);
    defer allocator.free(places);
    var smooth = Smooth.init(allocator, sheet) catch return diag.fail(error.OutOfMemory, .{ .code = .limit_exceeded, .label = "the profile's smooth vertices" });
    defer smooth.deinit(allocator);
    for (sheet.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const p = sheet.geometry.point(v.point);
        places[i] = try frame.decided(p, tol, .of(.vertex, i), diag);
        if (places[i].on_axis) {
            verts[i] = try cornerOf(&b, v, frame.onAxis(places[i].axial));
            for (1..turn.splits) |k| verts[k * n_vertices + i] = verts[i];
        } else {
            if (smooth.decidesNothing(.of(i))) places[i].latitude = b.interner.ownCircle(allocator, g, latitudeOf(frame, places[i])) catch |e| return b.fail(e);
            for (0..turn.splits) |k| verts[k * n_vertices + i] = try sweptVertex(&b, sheet, &smooth, .of(i), Affine.rotateAbout(origin, z, turn.placeOf(k)).point(p));
        }
    }

    const along = try edgesAlongAxis(allocator, sheet, frame, places, tol, diag);
    defer allocator.free(along);
    try refuseSweepingNothing(sheet, along, frame, tol, diag);
    try refuseTouchingAxis(allocator, sheet, places, along, turn.full, drawnReach(sheet, frame), tol, diag);
    try refuseJoinedVertices(&b, sheet, verts[0..n_vertices]);

    // Every line the solid asks for, decided as a set (`Builder.decideLines`): the copies
    // of the profile's straight edges at each split angle, as the generators below ask
    try decideRevolved(&b, sheet, along, verts, turn.splits);

    // A partial turn's caps, decided as one set (`Builder.decidePlanes`): one item per
    // end (`capFrame`), holding every face's points there (`capHolds`), so every face's
    // cap at an end is one record; linked by holding each other's points within the zone
    // (`canonical.planeHolds`) and by the angle, never by a key or an origin alone. Asked
    // one at a time, two caps through the axis were one record by the angle alone when the
    // interner's key point lay on the axis (find ky: a turn within 0.0141 rad of 0, π or
    // 2π, the end cap's edges 0.02 off the start cap's plane at a radius of 2, refused),
    // and by the key alone, measured from the interner's first point, when it lay off it,
    // the outcome then hanging on which face asked first (two squares turned near a half
    // turn, refused `at_tolerance` listed one way and made the other). Asked face by face
    // as a set, the start caps, all of one frame, fell into one group with the end caps,
    // and where no member's plane held the whole group each kept its own record: the caps
    // of two faces sharing an edge on two records of one plane (the two squares turned 1.5
    // zones past a half turn at the far one's reach, six plane records for four planes;
    // find ky's review)
    var turned_caps: ?Caps = null;
    const cap_holds = try allocator.alloc(Vec3, if (turn.full) 0 else 2 * CAP_HOLDS * counts.faces);
    defer allocator.free(cap_holds);
    if (!turn.full) {
        const maps = [2]Affine{ Affine.rotate(z, turn.start), Affine.rotate(z, turn.end) };
        const per_end = CAP_HOLDS * counts.faces;
        var at: usize = 0;
        var faces = traverse.BodyFaces.init(sheet);
        while (faces.next() catch return corrupt(diag)) |f| : (at += CAP_HOLDS) {
            const reach_f = try faceReach(sheet, f, frame, diag);
            for (maps, 0..) |map, k| cap_holds[k * per_end + at ..][0..CAP_HOLDS].* = capHolds(frame, map, reach_f);
        }
        var cap_faces: [2]intern_set.Face = undefined;
        for (maps, &cap_faces, 0..) |map, *cap, k| cap.* = .{ .frame = capFrame(frame, map, k == 1), .holds = cap_holds[k * per_end ..][0..per_end] };
        try b.decidePlanes(&cap_faces);
        const start = try b.facingPlane(cap_faces[0].frame, cap_faces[0].holds);
        const end = try b.facingPlane(cap_faces[1].frame, cap_faces[1].holds);
        turned_caps = .{
            .start = start.surface,
            .start_same = start.same_sense,
            .start_off = if (start.shared) @max(start.off, axisOff(g.surface(start.surface).plane, frame, cap_faces[0].holds)) else start.off,
            .end = end.surface,
            .end_same = end.same_sense,
            .end_off = if (end.shared) @max(end.off, axisOff(g.surface(end.surface).plane, frame, cap_faces[1].holds)) else end.off,
        };
    }

    // What the face specifications point into: the generator copies at each split angle
    // per coedge, each side's edges (four, or three on a plane) and loop, the caps' edges
    // (start, then end, in coedge order) and loops (start, then end, in loop order)
    const gens = try allocator.alloc(Copied, turn.splits * counts.coedges);
    defer allocator.free(gens);
    const side_edges = try allocator.alloc(sew.EdgeSpec, SIDE_EDGES * sides);
    defer allocator.free(side_edges);
    const side_loops = try allocator.alloc(sew.LoopSpec, sides);
    defer allocator.free(side_loops);
    const cap_edges = try allocator.alloc(sew.EdgeSpec, 2 * counts.coedges);
    defer allocator.free(cap_edges);
    const cap_loops = try allocator.alloc(sew.LoopSpec, 2 * counts.loops);
    defer allocator.free(cap_loops);
    const specs = try allocator.alloc(sew.FaceSpec, sides + 2 * counts.faces);
    defer allocator.free(specs);
    var conics = try CopiedConics.init(allocator, sheet, turn.splits, if (turn.full) frame.scale else null);
    defer conics.deinit(allocator);
    var kept_sides: Sides = .{};
    defer kept_sides.deinit(allocator);

    var ci: usize = 0;
    var li: usize = 0;
    var fi: usize = 0;
    var si: usize = 0;
    var shells = traverse.Shells.init(sheet);
    while (shells.next() catch return corrupt(diag)) |s| {
        var faces = traverse.Faces.init(sheet, s);
        while (faces.next() catch return corrupt(diag)) |f| {
            try options.checkCancel();
            const face = sheet.face(f);
            const first_loop = li;
            // The caps of a partial turn, every face's at an end one record, decided above
            // (`capFrame`, `capHolds`)
            var caps = turned_caps;
            var face_loops = traverse.Loops.init(sheet, f);
            while (face_loops.next() catch return corrupt(diag)) |l| : (li += 1) {
                const first = ci;
                var it = traverse.Coedges.init(sheet, l);
                while (it.next() catch return corrupt(diag)) |c| : (ci += 1) {
                    const coedge = sheet.coedge(c);
                    const edge = sheet.edge(coedge.edge);
                    const ia = @backingInt(sheet.coedgeStart(c));
                    const ib = @backingInt(sheet.coedgeEnd(c));
                    const curve = sheet.geometry.curve(edge.curve);
                    const on_axis = along[@backingInt(coedge.edge)];
                    // The generator at each split angle: the curve turned there, between
                    // the vertices there; an edge along the axis is the axis between its
                    // ends, the same line at every angle
                    for (0..turn.splits) |k| {
                        const qa = b.body.point(verts[k * n_vertices + ia]);
                        const qb = b.body.point(verts[k * n_vertices + ib]);
                        gens[k * counts.coedges + ci] = if (on_axis) try copyLine(&b, qa, qb) else if (curve == .line) try turnedLine(&b, qa, qb) else try copyCurve(&b, conics.at(k, edge.curve), curve, .{ edge.t0, edge.t1 }, &Affine.rotateAbout(origin, z, turn.placeOf(k)), qa, qb, coedge.same_sense);
                    }
                    if (caps) |*cap| {
                        const last = turn.splits - 1;
                        const g_start = gens[ci];
                        const g_end = gens[last * counts.coedges + ci];
                        cap_edges[ci] = specOf(g_start, verts[ia], verts[ib]);
                        cap_edges[counts.coedges + ci] = specOf(g_end, verts[last * n_vertices + ia], verts[last * n_vertices + ib]);
                        // As far off the caps as the sheet's edge lies off its plane, as an extrusion's
                        cap_edges[ci].off += edge.off_face;
                        cap_edges[counts.coedges + ci].off += edge.off_face;
                        growByCurve(&cap.start_box, g.surface(cap.start).plane, g.curve(g_start.curve), g_start.t0, g_start.t1);
                        growByCurve(&cap.end_box, g.surface(cap.end).plane, g.curve(g_end.curve), g_end.t0, g_end.t1);
                    }
                    if (on_axis) continue;
                    // A side per span
                    const first_side = si;
                    const first_spec = fi;
                    // Each span's edges kept: a full turn has exactly two spans, [0, π] and
                    // [π, 2π], a partial turn split at its middle two either side of it
                    // (`Turn.spans`), which `planeWhole` makes one plane of
                    var kept: [2]usize = undefined;
                    std.debug.assert(turn.middle == null or turn.spans() == kept.len);
                    for (0..turn.spans()) |k| {
                        const k_end = turn.endSplit(k);
                        const side = try revolvedFace(&b, &kept_sides, curve, .{
                            .frame = frame,
                            .curve = edge.curve,
                            .u0 = turn.at(k),
                            .u1 = turn.spanEnd(k),
                            .low = gens[k * counts.coedges + ci],
                            .high = gens[k_end * counts.coedges + ci],
                            .base = gens[turn.zeroSplit() * counts.coedges + ci],
                            .ends = .{ .bottom_a = verts[k * n_vertices + ia], .bottom_b = verts[k * n_vertices + ib], .top_a = verts[k_end * n_vertices + ia], .top_b = verts[k_end * n_vertices + ib], .passage_a = passageAt(c), .passage_b = passageAt(coedge.next) },
                            .place_a = places[ia],
                            .place_b = places[ib],
                        }, side_edges[SIDE_EDGES * si ..][0..SIDE_EDGES]);
                        side_loops[si] = .{ .edges = side_edges[SIDE_EDGES * si ..][0..side.edge_count] };
                        specs[fi] = side.spec;
                        specs[fi].loops = side_loops[si..][0..1];
                        specs[fi].attribute = face.attribute;
                        if (k < kept.len) kept[k] = side.edge_count;
                        si += 1;
                        fi += 1;
                    }
                    // A plane is one face, never split at the split angles: a full turn's
                    // bounded by whole circles, a partial turn's across its middle
                    // (`planeWhole`)
                    if (turn.middle != null and specs[first_spec].surface.kind == .plane) {
                        specs[first_spec] = planeWhole(g, specs[first_spec], specs[first_spec + 1], side_edges[SIDE_EDGES * first_side ..][0 .. 2 * SIDE_EDGES], kept, side_loops[first_side..][0..2]);
                        fi = first_spec + 1;
                    }
                }
                if (caps != null) {
                    const start_edges = cap_edges[first..ci];
                    const end_edges = cap_edges[counts.coedges + first .. counts.coedges + ci];
                    reverseLoop(end_edges);
                    cap_loops[li] = .{ .edges = start_edges };
                    cap_loops[counts.loops + li] = .{ .edges = end_edges };
                }
            }
            if (caps) |cap| {
                specs[fi] = .{ .surface = cap.start, .same_sense = cap.start_same, .loops = cap_loops[first_loop..li], .uv_box = cap.start_box, .off = cap.start_off, .tag = face.tag, .attribute = face.attribute };
                specs[fi + 1] = .{ .surface = cap.end, .same_sense = cap.end_same, .loops = cap_loops[counts.loops + first_loop .. counts.loops + li], .uv_box = cap.end_box, .off = cap.end_off, .tag = face.tag, .attribute = face.attribute };
                fi += 2;
            }
        }
    }
    // A point of the profile on the axis that only a level line reached is no vertex of a
    // full turn's whole plane (`planeWhole`, a disc bounded by its circle alone)
    if (turn.full) try dropUnbounded(allocator, &b.body, specs[0..fi]);
    // The builder's body, which its errdefer frees on a refusal, through the rules of a
    // made solid (`Builder.finishWithVoids`)
    const out = try b.finishWithVoids(specs[0..fi]);
    try refuseCapsOver(allocator, &out, frame, turn, options, diag);
    return out;
}

/// The rules on a partial turn of a profile an arc of which reaches past the axis by part of the
/// zone: about a half turn its two caps lie in one plane, over each other along the axis by up to
/// twice that. They share their corners there, so no two features of the solid are near each other
/// and `overlap.refuseNear` never asks: a disc 0.9 zones past the axis turned half way round was
/// made, and called `faces_intersect` by the rules. What is a fault stays the rules' to say: a
/// lens of the two within the zone is none. Nor do they read a spline (M5): a body they cannot answer
/// for is made, as before they were asked.
fn refuseCapsOver(allocator: std.mem.Allocator, body: *const Body, frame: ProfileFrame, turn: Turn, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    if (frame.past == 0 or turn.full) return;
    var index = try FaceIndex.build(allocator, body, diag);
    defer index.deinit(allocator);
    const near: overlap.Near = .{ .distance = 2 * frame.past, .limit = body.tol.xsect, .a = .none, .b = .none };
    var scratch = Diagnostics.init(allocator);
    defer scratch.deinit();
    overlap.nearRules(allocator, body, &index, near, CAPS_OVER, options, &scratch) catch |e| {
        if (scratch.first()) |found| if (found.code == .not_implemented) return;
        for (scratch.findings.items) |f| try diag.add(f);
        return e;
    };
}

/// The angular spans of a turn: a full turn is [0, π] and [π, 2π]; a partial one from 0
/// to the angle, or the other way from 2π + angle to 2π (the same places, inside the
/// periodic domain), split at its middle past a half turn, so no curved face spans more
/// than a full turn's halves do (D7). The split angles are where the generators are
/// copied; a plane, which has no period, is one face across them (`planeWhole`). The
/// middle, a quarter turn or more from either cap: a half turn from the start, a turn a
/// little past the half had its split beside its far cap, which decided what was made
/// (find oe): within the zone at a corner, that corner's two copies were one vertex, its
/// edge between them of no length and of one face alone (`edge_coedge_count`), or, at the
/// inner corners of a hole alone, the hole's wall between them left out and the body made.
const Turn = struct {
    start: f64,
    end: f64,
    full: bool,
    /// The split angles: 2 or 3; a full turn's third, 2π, is its first again.
    splits: usize,
    middle: ?f64,

    /// `reach`: the profile's largest radius, at which a turn short of the full one by no
    /// more than the zone is the full one, its caps parallel within the angle too, as any two
    /// planes that are one; either at its limit to rounding refused (`at_tolerance`, D27). By
    /// the zone alone a needle of radius 2.66e-5 turned 0.3 short of full was closed, 5 % more
    /// than was asked for (find qp). A partial turn's caps, at an angle the turn or its shortfall,
    /// whichever is less, come nearest at the profile's smallest radius off the axis
    /// (`Reach.least`), the chord across that angle there: no farther apart than the
    /// intersection tolerance the turn is below a solid's feature size
    /// (`below_feature_size`), at it to rounding refused (`at_tolerance`). One rule for a
    /// wedge near 0 and a slot near 2π: the wedge was measured at the largest radius alone,
    /// so a disc nearest the axis inside an arc was made with its wedge under the tolerance
    /// at its inner rim, while the slot 2π less the same turn was refused; and a ring from
    /// 1 to 3 turned 1.5e-5 short of the full turn, its slot 1.5e-5 wide at the inner rim,
    /// was made while 8e-6 and 2e-5 short were refused (find ky's review; Leo,
    /// 2026-12-22). The split of a long turn in two is a construction's choice, not a
    /// verdict: past a half turn but for the rounding of an angle, which has no size. By the
    /// parametric tolerance, the zone read as radians, a turn of 4 at a zone of 1 was one
    /// span, the same body smaller two (find pu's class, 2026-12-31).
    fn of(angle: f64, reach: Reach, tol: Tolerance, diag: *Diagnostics) Error!Turn {
        const shortfall = geometry.TWO_PI - @abs(angle);
        const short = shortfall * reach.radius;
        const caps = canonical.Comparison.angle(1 - @cos(@max(shortfall, 0)), tol.angle);
        const full = switch (canonical.verdict(&.{ canonical.Comparison.distance(short, tol.zone, reach.scale), caps })) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .{ .kind = .argument }, .label = "a turn short of the full one by the zone at the profile's largest radius, or by the angular tolerance, to rounding: full or not, either could be computed", .measured = c.measured, .threshold = c.limit }),
        };
        if (full) return .{ .start = 0, .end = geometry.TWO_PI, .full = true, .splits = 2, .middle = std.math.pi };
        const opening = @min(@abs(angle), shortfall);
        const gap = 2 * (reach.least orelse reach.radius) * @sin(opening / 2);
        switch (canonical.verdict(&.{canonical.Comparison.distance(gap, tol.xsect, reach.scale)})) {
            .same => return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .{ .kind = .argument }, .label = "the gap between a partial turn's caps at the profile's smallest radius off the axis", .measured = gap, .threshold = tol.xsect }),
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .{ .kind = .argument }, .label = "the gap between a partial turn's caps at the profile's smallest radius off the axis, the intersection tolerance to rounding", .measured = c.measured, .threshold = c.limit }),
            .apart => {},
        }
        const start: f64 = if (angle > 0) 0 else geometry.TWO_PI + angle;
        const end: f64 = if (angle > 0) angle else geometry.TWO_PI;
        const halved = end - start > std.math.pi + canonical.Comparison.angle(0, 0).band;
        return .{ .start = start, .end = end, .full = false, .splits = if (halved) 3 else 2, .middle = if (halved) (start + end) / 2 else null };
    }

    fn spans(self: Turn) usize {
        return if (self.full) 2 else self.splits - 1;
    }

    /// The angle of split `k`.
    fn at(self: Turn, k: usize) f64 {
        return switch (k) {
            0 => self.start,
            1 => self.middle orelse self.end,
            else => self.end,
        };
    }

    /// The split at the profile's own place, angle 0: the first, or for a turn the other
    /// way the last (at 2π).
    fn zeroSplit(self: Turn) usize {
        return if (self.start == 0) 0 else self.splits - 1;
    }

    /// The angle the generators and vertices of split `k` are turned by: exactly 0 at the
    /// profile's own place, where a turn by 2π would land a rounding away.
    fn placeOf(self: Turn, k: usize) f64 {
        return if (k == self.zeroSplit()) 0 else self.at(k);
    }

    /// The split that ends span `k`: a full turn's last span ends at its first split.
    fn endSplit(self: Turn, k: usize) usize {
        return if (self.full and k == 1) 0 else k + 1;
    }

    fn spanEnd(self: Turn, k: usize) f64 {
        return if (self.full and k == 1) geometry.TWO_PI else self.at(k + 1);
    }
};

/// Where a point of the profile is about the axis: its distance from it along the radial
/// direction, its coordinate along the axis, the size of the coordinates both were
/// measured among (D27's band), and whether it is on the axis (`ProfileFrame.decided`); and,
/// where its vertex decides nothing, the record of the circle it is turned along, its own.
const Place = struct {
    radius: f64,
    axial: f64,
    scale: f64,
    on_axis: bool,
    latitude: ?geometry.CurveRef = null,

    /// The radius of the circle a vertex here sweeps: none on the axis, where the vertex is
    /// put (`revolve`). `radius` is as measured, there a rounding or part of the zone either
    /// side of it.
    fn swept(self: Place) f64 {
        return if (self.on_axis) 0 else self.radius;
    }
};

/// The plane through the axis the profile is turned in: the axis's direction, the radial
/// direction (the side the profile lies on) and the plane's outward normal, the radial direction
/// across the axis: the turn takes the plane away from its normal, always.
const ProfileFrame = struct {
    origin: Vec3,
    z: Vec3,
    r_dir: Vec3,
    normal: Vec3,
    /// The size every distance of the profile from the axis is read at (D27's band): the
    /// sheet's (`check.extentOf`, its curves' reach in it) and the axis's place. One for the
    /// profile: a vertex read at its own, the least of them near the axis, and the arc through
    /// it at its circle's, one point was the zone from the axis to rounding by the arc and
    /// clear of it by the vertex, and a disc there made or refused by the turn (find nr).
    scale: f64,
    /// The move that takes the profile into the plane, where the axis lies off the profile's
    /// own (`ontoAxis`); it changes no radius.
    onto: ?Affine = null,
    /// How far an arc of the profile reaches past the axis, part of the zone at most; 0 where by
    /// no more than rounding. Its vertices are put on the axis, the arc between them is not.
    past: f64 = 0,

    /// `p`'s distance from the axis along the radial direction and its coordinate along it.
    fn place(self: ProfileFrame, p: Vec3) struct { radius: f64, axial: f64 } {
        const d = vec.sub(p, self.origin);
        return .{ .radius = vec.dot(d, self.r_dir), .axial = vec.dot(d, self.z) };
    }

    /// The plane through the axis square to the radial direction: a point's height over it
    /// is its `place`'s radius, an edge's least and greatest its reach along the radius
    /// (`curve_surface.heights`).
    fn radial(self: ProfileFrame) curve_surface.Plane {
        return .{ .n = self.r_dir, .d = vec.dot(self.r_dir, self.origin) };
    }

    /// Whether a point `radius` from the axis lies on it: within the zone (`decided`).
    fn onAxisVerdict(self: ProfileFrame, radius: f64, tol: Tolerance) canonical.Verdict {
        return canonical.verdict(&.{canonical.Comparison.distance(@abs(radius), tol.zone, self.scale)});
    }

    /// `p`'s place, on the axis within the zone of it: a vertex there sweeps a degenerate
    /// edge (a pole, an apex), a circle centred there a sphere. The zone from the axis to
    /// rounding is refused (`at_tolerance`, D27; `entity` names what was asked): decided
    /// by the plain comparison, a rectangle's side 1e-5 from the axis swept a pole in place
    /// and, moved 3e5 out whole, a hole 2e-5 across, two solids for one model (the audit
    /// of tolerance semantics, 2026-12-10).
    fn decided(self: ProfileFrame, p: Vec3, tol: Tolerance, entity: diagnostics.EntityRef, diag: *Diagnostics) Error!Place {
        const at = self.place(p);
        const on_axis = switch (self.onAxisVerdict(at.radius, tol)) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = AXIS_TIE, .measured = c.measured, .threshold = c.limit }),
        };
        return .{ .radius = at.radius, .axial = at.axial, .scale = self.scale, .on_axis = on_axis };
    }

    /// How far from the origin the circle `p` sweeps about the axis reaches: the size every
    /// copy of `p` is computed at.
    fn sweptReach(self: ProfileFrame, p: Vec3) f64 {
        const at = self.place(p);
        return vec.length(self.onAxis(at.axial)) + @abs(at.radius);
    }

    fn onAxis(self: ProfileFrame, axial: f64) Vec3 {
        return vec.addScaled(self.origin, self.z, axial);
    }
};

/// The sheet's tag rows as the solid's own table, before any face is made: the caps take
/// the sheet face's tag, a row of the sheet's table, which must resolve in the solid's
/// (architecture §8). The rows copied as they are, as a moved body keeps them
/// (`Body.clone`); the sides stay untagged until M7 names them by profile entity.
fn keepSheetTags(b: *Builder, sheet: *const Body) Error!void {
    std.debug.assert(b.body.tags.rows.items.len == 0);
    b.body.tags = sheet.tags.clone(b.body.allocator) catch |e| return b.fail(e);
}

/// A copy of the profile in which every arc about a centre off the axis is split at up to two
/// points of its circle inside it (`insideArc`): the farthest from the axis, the seam of the
/// torus it will sweep (where the torus's `v` is 0), so no swept face's UV box wraps or leaves
/// the domain (D7); and the nearest, where that is on the axis and no end of the arc on the
/// axis is by it (`TOUCH_CLEAR`), so a touch of the axis is at a vertex, which
/// `refuseTouchingAxis` reads and a partial turn's caps meet at: a disc touching the axis in
/// the middle of an edge was turned into a horn torus touching itself at its centre (find mh).
/// An end nearer the touch than that is the vertex, and a split beside it an edge too short.
/// The piece from the touch to an end on the axis farther along is along the axis and sweeps
/// nothing (`edgesAlongAxis`); it is the touch's all the same (`touchesBetween`). An arc about a
/// centre on the axis sweeps a sphere, whose `v` runs from pole to pole with no seam in reach,
/// and stays whole.
fn splitArcs(allocator: std.mem.Allocator, input: *const Body, frame: ProfileFrame, tol: Tolerance, diag: *Diagnostics) Error!Body {
    var profile = input.clone(allocator) catch return profileCopy(diag);
    errdefer profile.deinit();
    const n_edges = profile.edges.items.len;
    for (0..n_edges) |i| {
        const e = profile.edge(types.EdgeIndex.of(i));
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const circle = switch (profile.geometry.curve(e.curve)) {
            .circle => |c| c,
            // Its surface of revolution's v is its own parameter
            .ellipse => |oval| {
                const curve: curves.Curve = .{ .ellipse = oval };
                if (seamInside(curve, e.t0, e.t1, tol)) |seam| _ = try splitEdge(&profile, types.EdgeIndex.of(i), curve, seam, diag);
                continue;
            },
            .line, .nurbs => continue,
        };
        if ((try frame.decided(circle.c, tol, .of(.edge, i), diag)).on_axis) continue;
        const farthest = vec.addScaled(circle.c, frame.r_dir, circle.r);
        const nearest = vec.addScaled(circle.c, frame.r_dir, -circle.r);
        const second = try splitAt(&profile, types.EdgeIndex.of(i), circle, farthest, tol, diag);
        // On the axis by the reading its vertex will have, at the zone from it to rounding
        // refused as a vertex is
        for ([_]?types.EdgeIndex{ types.EdgeIndex.of(i), second }) |half| {
            const piece = half orelse continue;
            const range = profile.edge(piece);
            if (insideArc(circle, range.t0, range.t1, nearest, tol) == null) continue;
            if (!(try frame.decided(nearest, tol, .of(.edge, i), diag)).on_axis) continue;
            const by_end = for ([2]types.VertexIndex{ range.start, range.end }) |v| {
                const end = profile.point(v);
                if (vec.distance(end, nearest) <= TOUCH_CLEAR * check.shortest(tol) and (try frame.decided(end, tol, .of(.vertex, @backingInt(v)), diag)).on_axis) break true;
            } else false;
            if (!by_end) _ = try splitAt(&profile, piece, circle, nearest, tol, diag);
        }
    }
    return profile;
}

/// A copy of `sheet` in which every edge whose range holds the seam of its circle or ellipse,
/// farther from both ends than an end at the seam lies from it (`Tolerance.atSeam`), is split
/// there, so no face swept from it leaves its surface's domain (D7); null where none does,
/// as in every sheet the kernel makes (`sketch/boolean.zig`'s `arcSpecs`). A sheet read from
/// outside may have one, which every rule of the checker passes, and its extrusion was
/// refused `uv_box_outside_domain` (find nj).
fn splitAtSeams(allocator: std.mem.Allocator, sheet: *const Body, tol: Tolerance, diag: *Diagnostics) Error!?Body {
    var out: ?Body = null;
    errdefer if (out) |*s| s.deinit();
    for (sheet.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        const curve = sheet.geometry.curve(e.curve);
        const seam = seamInside(curve, e.t0, e.t1, tol) orelse continue;
        if (out == null) out = sheet.clone(allocator) catch return profileCopy(diag);
        _ = try splitEdge(&out.?, types.EdgeIndex.of(i), curve, seam, diag);
    }
    return out;
}

/// The seam of a circle or an ellipse (its parameter's 0, in whatever turn) inside the range
/// `[t0, t1]` of it, farther from both ends than an end at the seam lies from it; null where
/// there is none.
fn seamInside(curve: curves.Curve, t0: f64, t1: f64, tol: Tolerance) ?f64 {
    if (curve != .circle and curve != .ellipse) return null;
    const seam = geometry.atOrAfter(0, t0);
    const slack = tol.atSeam(vec.length(curve.d1(seam)));
    return if (seam > t0 + slack and seam < t1 - slack) seam else null;
}

/// The profile's edge `edge`, on `curve`, split at its parameter `t`, inside its range: the
/// new edge, from there on.
fn splitEdge(profile: *Body, edge: types.EdgeIndex, curve: curves.Curve, t: f64, diag: *Diagnostics) Error!types.EdgeIndex {
    const point = profile.geometry.addPoint(profile.allocator, curve.eval(t)) catch return profileCopy(diag);
    return (euler.mevSplitEdge(profile, profile.edge(edge).coedge, t, point) catch return corrupt(diag)).edge;
}

/// The refusal of a profile's copy there is no memory for.
fn profileCopy(diag: *Diagnostics) Error {
    return diag.fail(error.OutOfMemory, .{ .code = .limit_exceeded, .label = "the profile's copy" });
}

/// The parameter of `p`, a point of `circle`, where it lies inside its arc over `[t0, t1]`:
/// farther from both ends than an end at a seam may lie from it (`Tolerance.atSeam`); null
/// elsewhere. By the parametric tolerance, as radians, a seam 10 from both ends of an arc of
/// radius 1e6 was no point inside it, and an end that far from the seam to rounding was at it
/// here and past its domain to the checker (find nk).
fn insideArc(circle: curves.Circle, t0: f64, t1: f64, p: Vec3, tol: Tolerance) ?f64 {
    const t = geometry.atOrAfter(circle.project(p), t0);
    const slack = tol.atSeam(circle.r);
    return if (t > t0 + slack and t < t1 - slack) t else null;
}

/// The profile's edge `edge`, an arc of `circle`, split at `p` where it lies inside the arc
/// (`insideArc`): the new edge, from `p` on, or null.
fn splitAt(profile: *Body, edge: types.EdgeIndex, circle: curves.Circle, p: Vec3, tol: Tolerance, diag: *Diagnostics) Error!?types.EdgeIndex {
    const e = profile.edge(edge);
    const t = insideArc(circle, e.t0, e.t1, p, tol) orelse return null;
    return try splitEdge(profile, edge, .{ .circle = circle }, t, diag);
}

/// The first point of a profile past the axis, and the first the zone past it to rounding
/// (`profileFrame`): the first refused, whatever the order they are met in, else the second.
const Crossing = struct {
    past: ?diagnostics.Finding = null,
    tied: ?diagnostics.Finding = null,

    /// `radius`: the least of `entity`'s, below 0 past the axis.
    fn add(self: *Crossing, frame: ProfileFrame, radius: f64, entity: diagnostics.EntityRef, tol: Tolerance) void {
        if (radius >= 0) return;
        switch (frame.onAxisVerdict(radius, tol)) {
            .same => {},
            .apart => self.past = self.past orelse .{ .code = .not_implemented, .entity = entity, .label = "a profile crossing the axis", .measured = radius },
            .at_tolerance => |c| self.tied = self.tied orelse .{ .code = .at_tolerance, .entity = entity, .label = AXIS_TIE, .measured = c.measured, .threshold = c.limit },
        }
    }
};

/// The profile's frame, every face checked on one plane through the axis, and every vertex and
/// edge checked on the radial side of it: a line by its vertices, which its copies are drawn
/// between and `decided` reads (its record may be another line's, the zone off them), any other
/// curve by its least radius (`curve_surface.heights`: an arc's ends and turns). Not by its
/// box's corners, which lie off the edge by as much as its box is wide across the radius wherever the axis is not along one of the
/// world's: an edge on an axis turned 30° about z had a corner 0.87 across it, and every
/// profile about that axis was refused as crossing it (the audit of curved edges,
/// 2026-12-11). Both by a verdict (D27): the axis its reach off the plane (`ontoAxis`), or the
/// least radius the zone past the axis, to rounding is refused at the tolerance, a clear
/// crossing anywhere first (`Crossing`). By the plain comparisons the one was made or refused by the
/// frame, the other refused as crossing the axis or at the tolerance, and a disc so placed
/// made too (find nr).
fn profileFrame(sheet: *const Body, origin: Vec3, z: Vec3, tol: Tolerance, diag: *Diagnostics) Error!ProfileFrame {
    var frame: ?ProfileFrame = null;
    // The first face at the limit to rounding, refused where none is clearly past it
    var tied: ?diagnostics.Finding = null;
    for (sheet.faces.items, 0..) |face, fi| {
        if (face.flags.tombstone) continue;
        const n = outwardNormal(sheet, types.FaceIndex.of(fi));
        if (frame) |fr| {
            switch (canonical.verdict(&.{canonical.Comparison.angle(1.0 - vec.dot(n, fr.normal), tol.angle)})) {
                .same => {},
                .apart => return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .of(.face, fi), .label = "a profile face's agreement with the first's plane" }),
                .at_tolerance => |c| tied = tied orelse .{ .code = .at_tolerance, .entity = .of(.face, fi), .label = "the angle between a face of the profile and the first's plane, the angular tolerance,", .measured = c.measured, .threshold = c.limit },
            }
            continue;
        }
        const scale = @max(check.extentOf(sheet), vec.length(origin));
        const onto = try ontoAxis(sheet, sheet.geometry.planes.items[face.surface.index].frame.origin, n, origin, z, scale, tol, diag);
        const r_dir = vec.normalized(vec.cross(z, n)).?;
        frame = .{ .origin = origin, .z = z, .r_dir = r_dir, .normal = if (onto == null) n else vec.cross(r_dir, z), .scale = scale, .onto = onto };
    }
    const fr = frame orelse return corrupt(diag);
    if (tied) |f| return diag.fail(error.Degenerate, f);
    const radial = fr.radial();
    var crossing: Crossing = .{};
    var past: f64 = 0;
    for (sheet.vertices.items, 0..) |v, i| {
        if (!v.tombstone) crossing.add(fr, fr.place(sheet.geometry.point(v.point)).radius, .of(.vertex, i), tol);
    }
    for (sheet.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.curve.kind == .line) continue;
        const least = curve_surface.heights(sheet.geometry.curve(e.curve), e.t0, e.t1, radial).least;
        crossing.add(fr, least, .of(.edge, i), tol);
        past = @max(past, -least);
    }
    if (crossing.past) |f| return diag.fail(error.NotRepresentable, f);
    if (crossing.tied) |f| return diag.fail(error.Degenerate, f);
    if (past > canonical.roundingAt(fr.scale)) frame.?.past = past;
    return frame.?;
}

/// The move that takes the profile, in the plane through `on` square to `n`, into the plane
/// through the axis nearest its own; null where the axis lies in the profile's to rounding.
/// The axis is in the profile's plane where its greatest height over it beside the profile is
/// within the reach a vertex lies on a face by (`incidence.Decider.onPlane`), at it to rounding
/// `at_tolerance` (D27): beside the profile, from its least place along the axis, laid on the
/// plane, to its greatest, so neither the point that names the axis nor where a circle is split
/// decides (D7). No angle is asked: by the angular tolerance too, a square of 0.04 with its axis
/// 0.3 zones off at its ends was refused where one of 2 was made at 1.9. A spline's places are
/// its control points' over the range (`curve_surface.heights`), which reach past the curve, so
/// an axis leaning beside one may be refused a little early, never made late.
/// At its vertices, a disc of radius 1 about an axis leaning 1.2 zones a unit was made with
/// its seam's ends level and refused with them upright; at the axis's origin, one axis was made
/// named at the profile and refused named 1000 along it.
///
/// It is the profile that moves, by the axis's height at each point of it, and never the
/// axis: turned into the plane, one leaning 0.95 zones a unit beside a square of 2 took a point
/// 300 out 240 zones off its place at 1 rad. Left where it was, the profile's points are off
/// the half plane its faces' angles start at, each arc about the axis ending that far from its
/// vertex (find sa's class).
fn ontoAxis(sheet: *const Body, on: Vec3, n: Vec3, origin: Vec3, z: Vec3, scale: f64, tol: Tolerance, diag: *Diagnostics) Error!?Affine {
    const lean = vec.dot(n, z);
    // The axis laid on the plane: an axis square to it has no such line, and is in none of its
    const laid = vec.normalized(vec.addScaled(z, n, -lean)) orelse return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the axis's lie in the profile's plane", .measured = lean });
    const across: curve_surface.Plane = .{ .n = laid, .d = vec.dot(laid, origin) };
    var least = std.math.inf(f64);
    var greatest = -std.math.inf(f64);
    for (sheet.vertices.items) |v| {
        if (v.tombstone) continue;
        const along = across.height(sheet.geometry.point(v.point));
        least = @min(least, along);
        greatest = @max(greatest, along);
    }
    for (sheet.edges.items) |e| {
        if (e.flags.tombstone or e.curve.kind == .line) continue;
        const along = curve_surface.heights(sheet.geometry.curve(e.curve), e.t0, e.t1, across);
        least = @min(least, along.least);
        greatest = @max(greatest, along.greatest);
    }
    const named = vec.dot(vec.sub(origin, on), n);
    const climb = lean / vec.dot(laid, z);
    const low = named + climb * least;
    const high = named + climb * greatest;
    const most = @max(@abs(low), @abs(high));
    const decide: incidence.Decider = .{ .tol = tol, .scale = scale };
    switch (decide.onPlane(most, 0)) {
        .same => {},
        .apart => return diag.fail(error.InvalidInput, .{ .code = .not_positive, .entity = .{ .kind = .argument }, .label = "the axis's distance from the profile's plane, the most of it beside the profile,", .measured = most }),
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .{ .kind = .argument }, .label = "the axis, the intersection tolerance off the profile's plane beside it to rounding: in it or not, either could be computed,", .measured = c.measured, .threshold = c.limit }),
    }
    if (most <= canonical.roundingAt(scale)) return null;
    // About the radial line under the axis's middle beside the profile, and up to the axis there
    const height = (low + high) / 2;
    const middle_place = (least + greatest) / 2;
    const foot = vec.addScaled(vec.addScaled(origin, laid, middle_place), n, -named);
    const radial = vec.normalized(vec.cross(z, n)).?;
    const normal = vec.cross(radial, z);
    const turn = Affine.rotateAbout(foot, radial, trig.atan2(vec.dot(vec.cross(n, normal), radial), vec.dot(n, normal)));
    return Affine.translate(vec.scale(n, height)).compose(&turn);
}

/// The profile's largest distance from the axis, its smallest off the axis (null when
/// nothing of it is off the axis), and the size of the coordinates they were measured
/// among (D27's band).
const Reach = struct { radius: f64, least: ?f64 = null, scale: f64 };

/// The profile's largest distance from the axis: over its vertices, and over its edges
/// that are not lines, each by its greatest radius (`curve_surface.heights`: an arc's ends
/// and turns), the frame's own measure. By the corners of an arc's box, a bound that grows
/// as the frame turns, a disc of radius 1 about 2 from the axis reached 3 in place and 3.41
/// turned 45° about the profile's normal: a turn short of the full one by 0.95 zones at 3
/// was closed into a torus in place and left open, refused, turned (the audit of curved
/// edges, 2026-12-11). The size it is rounded at is the farthest from the origin a point of
/// the profile reaches as it is swept (`sweptReach`), which is no less than the size the
/// checker reads the solid's edges at (`check.extentOf`): at the largest coordinate, a gap
/// between a partial turn's caps the feature size and 3.5e-14 less was refused
/// `below_feature_size` or `at_tolerance` by how the ring lay, and 3.5e-14 past it here or
/// by the checker (find li). The least off the axis, over the
/// vertices `ProfileFrame.onAxisVerdict` puts apart from it and the arcs' nearest points
/// it puts apart (a line is nearest at an end): where a partial turn's slot is narrowest
/// (`Turn.of`). A vertex the zone from the axis to rounding is left out; `revolve`
/// refuses it (`ProfileFrame.decided`).
fn profileReach(sheet: *const Body, frame: ProfileFrame, tol: Tolerance) Reach {
    var reach: Reach = .{ .radius = 0, .scale = 0 };
    for (sheet.vertices.items) |v| {
        if (v.tombstone) continue;
        const p = sheet.geometry.point(v.point);
        const radius = @abs(frame.place(p).radius);
        reach.radius = @max(reach.radius, radius);
        reach.scale = @max(reach.scale, frame.sweptReach(p), v.computed_at);
        if (frame.onAxisVerdict(radius, tol) == .apart) reach.least = @min(reach.least orelse radius, radius);
    }
    const radial = frame.radial();
    for (sheet.edges.items) |e| {
        if (e.flags.tombstone or e.curve.kind == .line) continue;
        const curve = sheet.geometry.curve(e.curve);
        reach.radius = @max(reach.radius, curveReach(curve, e.t0, e.t1, radial));
        // An arc's copies, its centre swept and its radius (a spline's reach is M5's, as
        // `check.curveReach` has it: its ends' until then)
        switch (curve) {
            .circle => |c| reach.scale = @max(reach.scale, frame.sweptReach(c.c) + c.r),
            .ellipse => |c| reach.scale = @max(reach.scale, frame.sweptReach(c.c) + @max(c.a, c.b)),
            .line, .nurbs => {},
        }
        // A spline's least is its control hull's (`curve_surface.heights`), a bound under
        // its nearest point: the gap read there errs toward refusing. Only lines and arcs
        // reach a revolve's profile today
        const nearest = @max(curve_surface.heights(curve, e.t0, e.t1, radial).least, 0);
        if (frame.onAxisVerdict(nearest, tol) == .apart) reach.least = @min(reach.least orelse nearest, nearest);
    }
    return reach;
}

/// The profile's size by its vertices alone: the farthest from the origin one of them reaches as
/// it is swept (`ProfileFrame.sweptReach`), what they are rounded at. Not `Reach.scale`, which an
/// arc's centre and radius go into: a part of size 5 with a wall of radius 1e6 would be read as
/// one far out.
fn drawnReach(sheet: *const Body, frame: ProfileFrame) f64 {
    var most: f64 = 0;
    for (sheet.vertices.items) |v| {
        if (!v.tombstone) most = @max(most, frame.sweptReach(sheet.geometry.point(v.point)));
    }
    return most;
}

/// An edge's greatest distance from the axis, by `curve_surface.heights` over the plane
/// through the axis square to the radial direction (`ProfileFrame.radial`): an arc's ends
/// and turns, the frame's own measure (`profileReach`).
fn curveReach(curve: curves.Curve, t0: f64, t1: f64, radial: curve_surface.Plane) f64 {
    const along = curve_surface.heights(curve, t0, t1, radial);
    return @max(-along.least, along.greatest);
}

/// A sheet face's reach about the axis (`faceReach`).
const FaceReach = struct { radius: f64, axial_lo: f64, axial_hi: f64 };

/// Sheet face `f`'s largest distance from the axis and its least and greatest place along
/// it, over its vertices and its edges that are not lines (`curveReach`, and
/// `curve_surface.heights` over the plane square to the axis), as `profileReach` measures
/// the profile's.
fn faceReach(sheet: *const Body, f: types.FaceIndex, frame: ProfileFrame, diag: *Diagnostics) Error!FaceReach {
    const radial = frame.radial();
    const across: curve_surface.Plane = .{ .n = frame.z, .d = vec.dot(frame.z, frame.origin) };
    var reach: FaceReach = .{ .radius = 0, .axial_lo = std.math.inf(f64), .axial_hi = -std.math.inf(f64) };
    var loops = traverse.Loops.init(sheet, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(sheet, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const at = frame.place(sheet.geometry.point(sheet.vertex(sheet.coedgeStart(c)).point));
            reach.radius = @max(reach.radius, @abs(at.radius));
            reach.axial_lo = @min(reach.axial_lo, at.axial);
            reach.axial_hi = @max(reach.axial_hi, at.axial);
            const edge = sheet.edge(sheet.coedge(c).edge);
            if (edge.curve.kind == .line) continue;
            const curve = sheet.geometry.curve(edge.curve);
            reach.radius = @max(reach.radius, curveReach(curve, edge.t0, edge.t1, radial));
            const along = curve_surface.heights(curve, edge.t0, edge.t1, across);
            reach.axial_lo = @min(reach.axial_lo, along.least);
            reach.axial_hi = @max(reach.axial_hi, along.greatest);
        }
    }
    return reach;
}

/// A partial turn's cap at its start or end (`map`, the rotation there): the profile's
/// plane turned there, a half-plane through the axis, facing against the turn at its start
/// and with it at its end (`at_end`).
fn capFrame(frame: ProfileFrame, map: Affine, at_end: bool) Frame {
    const normal = map.vector(frame.normal);
    return Frame.init(frame.origin, map.vector(frame.r_dir), if (at_end) vec.neg(normal) else normal);
}

/// What a face asks its cap at `map` to hold (`capFrame`): two points of the cap at the
/// face's largest radius, at its least and greatest place along the axis (`faceReach`). A
/// point's height over another plane through the axis is its radius times the sine of the
/// angle between them, so over such a plane these are the highest of the face's points.
/// Each is read at the size of the point and the kept plane's origin
/// (`canonical.planeHolds`), so a face far along the axis is held at its own rounding,
/// whatever the other faces' points in its end's item (`capFrame`) are. A record the set
/// made through no axis (a tie's middle plane, `intern_set`) misses the axis by up to the
/// mean radius times the sine of half the angle between the planes it stands for, at
/// most half the zone: over it the face's points lie within that much of their height
/// over a plane through the axis, not under these points' alone.
fn capHolds(frame: ProfileFrame, map: Affine, reach: FaceReach) [CAP_HOLDS]Vec3 {
    const r_dir = map.vector(frame.r_dir);
    return .{ vec.addScaled(frame.onAxis(reach.axial_lo), r_dir, reach.radius), vec.addScaled(frame.onAxis(reach.axial_hi), r_dir, reach.radius) };
}

/// How far off `plane`, a cap's, the axis lies beside the points `holds` the cap was asked to
/// hold (`capHolds`): with their own heights, the most any point of the cap lies off it, each
/// being between them and the axis. A plane made for both caps of a turn near a half one, in the
/// middle of theirs, passes the axis by.
fn axisOff(plane: surfaces.Plane, frame: ProfileFrame, holds: []const Vec3) f64 {
    var off: f64 = 0;
    for (holds) |p| off = @max(off, @abs(plane.height(frame.onAxis(vec.dot(vec.sub(p, frame.origin), frame.z)))));
    return off;
}

/// A face's outward normal: its plane's normal by its sense (the sheet's loops run
/// counter-clockwise about it).
fn outwardNormal(sheet: *const Body, f: types.FaceIndex) Vec3 {
    const face = sheet.face(f);
    const plane = sheet.geometry.planes.items[face.surface.index];
    return plane.outward(face.same_sense);
}

/// The two caps of a partial turn with their UV boxes, grown as the loops are laid.
const Caps = struct {
    start: geometry.SurfaceRef,
    end: geometry.SurfaceRef,
    /// Whether each cap faces its plane record's way (`Builder.facingPlane`).
    start_same: bool,
    end_same: bool,
    /// How far off it each cap's corners lie, near a half turn one plane both caps'
    /// (`Builder.Facing.off`).
    start_off: f64,
    end_off: f64,
    start_box: geometry.Box2 = geometry.Box2.empty,
    end_box: geometry.Box2 = geometry.Box2.empty,
};

/// The edge specification of a copied generator between two vertices.
fn specOf(copied: Copied, start: types.VertexIndex, end: types.VertexIndex) sew.EdgeSpec {
    return .{ .start = start, .end = end, .curve = copied.curve, .t0 = copied.t0, .t1 = copied.t1, .forward = copied.forward, .off = copied.own() };
}

/// One swept edge over one angular span: what `revolvedFace` needs.
const RevolvedEdge = struct {
    frame: ProfileFrame,
    /// The profile's record of the curve swept.
    curve: geometry.CurveRef,
    u0: f64,
    u1: f64,
    /// The generator at `u0`, at `u1`, and at the profile's own place (angle 0), which a
    /// surface of revolution measures its angle from.
    low: Copied,
    high: Copied,
    base: Copied,
    ends: Ends,
    place_a: Place,
    place_b: Place,
};

const SideFace = struct { spec: sew.FaceSpec, edge_count: usize };

/// The face swept by one edge over one angular span: a cylinder, plane, cone, sphere,
/// torus or surface of revolution by the edge's kind and place, its loop counter-clockwise
/// about the way out. The edges go to `edges` in the natural order (the generator at `u0`,
/// the director arc at `b`, the generator at `u1` back, the director arc at `a` back),
/// reversed when the surface's own orientation asks; a director arc of a point on the
/// axis is a degenerate edge, left out on a plane (which has no singularity there).
fn revolvedFace(b: *Builder, sides: *Sides, curve: curves.Curve, r: RevolvedEdge, edges: []sew.EdgeSpec) Error!SideFace {
    const g = &b.body.geometry;
    const tol = b.body.tol;
    const frame = r.frame;
    edges[0] = specOf(r.low, r.ends.bottom_a, r.ends.bottom_b);
    edges[1] = .{ .start = r.ends.bottom_b, .end = r.ends.top_b, .curve = try directorArc(b, frame, r.place_b), .t0 = r.u0, .t1 = r.u1, .flags = if (r.place_b.on_axis) primitives.DEGENERATE else .{}, .copy = r.ends.passage_b, .off = r.low.off[1] };
    edges[2] = specOf(r.high, r.ends.top_b, r.ends.top_a);
    edges[2].forward = !r.high.forward;
    edges[3] = .{ .start = r.ends.top_a, .end = r.ends.bottom_a, .curve = try directorArc(b, frame, r.place_a), .t0 = r.u0, .t1 = r.u1, .forward = false, .flags = if (r.place_a.on_axis) primitives.DEGENERATE else .{}, .copy = r.ends.passage_a, .off = r.low.off[0] };

    const d_axial = r.place_b.axial - r.place_a.axial;
    const d_radial = r.place_b.swept() - r.place_a.swept();
    if (curve == .line and canonical.tieToRounding(tol, d_axial, 0)) return planeSector(b, sides, r, edges);

    // The parametric surfaces: u the angle, v along the generator as each kind has it,
    // read at both ends, and the generator's parameter mapped to v linearly
    var surface: geometry.SurfaceRef = undefined;
    var v_a: f64 = undefined;
    var v_b: f64 = undefined;
    switch (curve) {
        // v is read off the record the side takes, whose frame may be another generator's on
        // the same cylinder or cone (two collinear pieces of a profile, as where an outline
        // crosses itself): its origin is where that one's v began
        .line => if (canonical.tieToRounding(tol, d_radial, 0)) {
            // Along the axis, to rounding (`levelProfile`): a cylinder, v the axial coordinate
            surface = try sides.of(b, r, .{ .cylinder = .{ .frame = Frame.init(frame.origin, frame.r_dir, frame.z), .r = middle(r.place_a.radius, r.place_b.radius) } });
            Sides.sayOff(b, g.surface(surface), r, edges);
            const record = g.surface(surface).cylinder.frame;
            v_a = vec.dot(vec.sub(frame.onAxis(r.place_a.axial), record.origin), record.z);
            v_b = vec.dot(vec.sub(frame.onAxis(r.place_b.axial), record.origin), record.z);
        } else {
            // Oblique: a cone from the lower end, v the distance along the generator, its
            // radius there none where that is its apex. As measured, a rounding below 0 in
            // some frames, it was written to STEP so, and OpenCASCADE dropped the face (find nm)
            const low_is_a = r.place_a.axial < r.place_b.axial;
            const low_place = if (low_is_a) r.place_a else r.place_b;
            const half_angle = trig.atan2(if (low_is_a) d_radial else -d_radial, @abs(d_axial));
            surface = try sides.of(b, r, .{ .cone = .{ .frame = Frame.init(frame.onAxis(low_place.axial), frame.r_dir, frame.z), .r = low_place.swept(), .half_angle = half_angle } });
            const record = g.surface(surface).cone;
            v_a = coneV(record, frame, r.place_a);
            v_b = coneV(record, frame, r.place_b);
        },
        .circle => |c| {
            // Centred on the axis a sphere, off it a torus; v is the angle about the
            // circle's centre from the radial direction toward the axis, at `a` where the
            // generator's own range puts it (`copyCurve`), at `b` by the arc's extent the way
            // the edge runs it. Not by `a`'s vertex, which lies off that by up to the zone: on
            // a radius of 0.1 half a zone before the torus's seam is past the parametric
            // tolerance, and an arc from the seam the start its vertex read (find nd)
            const centre = try frame.decided(c.c, tol, .none, b.diag);
            const base = Frame.init(frame.onAxis(centre.axial), frame.r_dir, frame.z);
            if (centre.on_axis) {
                surface = try sides.of(b, r, .{ .sphere = .{ .frame = base, .r = c.r } });
            } else {
                surface = try sides.of(b, r, .{ .torus = .{ .frame = base, .major = centre.radius, .minor = c.r } });
            }
            const base_curve = g.curve(r.base.curve);
            const t_a = if (r.base.forward) r.base.t0 else r.base.t1;
            const out = vec.sub(base_curve.eval(t_a), base_curve.circle.c);
            v_a = trig.atan2(vec.dot(out, frame.z), vec.dot(out, frame.r_dir));
            // Which way v runs along the arc, from the generator at the profile's own
            // place (angle 0), where the direction of growing v lies in the profile's
            // frame; a copy at another angle has its tangent turned out of it, and the
            // sign of the dot with it depended on the span (the two spans of one arc then
            // disagreed and the sewing refused the edge they share)
            const along_v = vec.add(vec.scale(frame.r_dir, -@sin(v_a)), vec.scale(frame.z, @cos(v_a)));
            const direction: f64 = if (vec.dot(base_curve.d1(t_a), along_v) > 0) 1 else -1;
            const extent = r.base.t1 - r.base.t0;
            v_b = v_a + direction * (if (r.base.forward) extent else -extent);
            if (centre.on_axis) {
                // A sphere's v ends at its poles: an arc whose centre is off the axis by part
                // of the zone runs that far past one, to an end on the axis all the same
                v_a = std.math.clamp(v_a, -std.math.pi / 2.0, std.math.pi / 2.0);
                v_b = std.math.clamp(v_b, -std.math.pi / 2.0, std.math.pi / 2.0);
            } else {
                // A torus's v runs from 0 at the seam; its seam crossings were split, so the
                // arc is all on one side of it, in one turn
                const in = geometry.inTurn(@min(v_a, v_b), @max(v_a, v_b));
                v_a, v_b = if (v_a < v_b) in else .{ in[1], in[0] };
            }
        },
        .ellipse, .nurbs => {
            // From the generator at angle 0, so the surface's u is the absolute angle
            surface = b.interner.revolution(b.allocator, g, r.base.curve, Frame.init(frame.origin, frame.r_dir, frame.z)) catch |e| return b.fail(e);
            v_a = if (r.base.forward) r.base.t0 else r.base.t1;
            v_b = if (r.base.forward) r.base.t1 else r.base.t0;
        },
    }
    edges[0].pcurve = try generatorPcurve(b, r.low, r.u0, v_a, v_b);
    edges[2].pcurve = try generatorPcurve(b, r.high, r.u1, v_a, v_b);
    edges[1].pcurve = try b.pcurveLine(.{ 0, v_b }, .{ 1, 0 });
    edges[3].pcurve = try b.pcurveLine(.{ 0, v_a }, .{ 1, 0 });
    const box = geometry.Box2{ .min = .{ r.u0, @min(v_a, v_b) }, .max = .{ r.u1, @max(v_a, v_b) } };
    // The surface's normal is the way it turns across its generator, v growing, and the way out the
    // traversal's across the sheet's normal: as in `sideFace`, no point of the generator is asked.
    // The turn goes away from that normal, so they agree where v grows from a to b. The natural
    // order, which climbs v first at u0, is counter-clockwise in UV where v falls, so against the
    // way out in both
    const same_sense = v_b > v_a;
    reverseLoop(edges[0..SIDE_EDGES]);
    return .{ .spec = .{ .surface = surface, .same_sense = same_sense, .loops = &.{}, .uv_box = box }, .edge_count = SIDE_EDGES };
}

/// The surfaces a sweep's sides lie on, one record per curve of the profile, as a surface of
/// revolution is (`Interner.revolution`): the spans of an edge, the arcs of one circle. A line's
/// record passes its pieces' ends within the zone only, so a piece takes a surface kept for its
/// line where that holds the piece's own rims to its share of the rounding (`check.unsaid`), or as
/// near as its own would, else one of its own. Looked up by sameness within the zone
/// (`Interner.cylinder` and the others), two outlines whose radii differed by half a zone shared
/// the first's cylinder, the second's rims off it by as much (find oz).
const Sides = struct {
    kept: primitives.Kept(geometry.CurveRef, geometry.SurfaceRef) = .{},

    fn deinit(self: *Sides, allocator: std.mem.Allocator) void {
        self.kept.deinit(allocator);
    }

    /// The record for the side `r` sweeps, `item` where none kept for its curve holds it.
    fn of(self: *Sides, b: *Builder, r: RevolvedEdge, item: surfaces.Surface) Error!geometry.SurfaceRef {
        if (r.curve.kind != .line) return self.ofArc(b, r.curve, item);
        var records = self.kept.of(r.curve);
        const tol = b.body.tol;
        const own = rimsOff(item, r, tol);
        while (records.next()) |surface| {
            if (surface.kind != std.meta.activeTag(item)) continue;
            for (rimsOff(b.body.geometry.surface(surface), r, tol), own) |off, least| {
                if (!check.unsaid(tol, off) and off > least) break;
            } else return surface;
        }
        return self.keep(b, r.curve, item);
    }

    /// The record for a side swept from an arc of the profile's circle `curve`: the circle's
    /// own, wherever the arc's vertices lie by it. So an extrusion's cylinder too: looked up by
    /// sameness within the zone, two outlines' circles half a zone apart swept one cylinder, the
    /// second's arcs off it by as much (find pm). One kind of surface for one circle: where its
    /// centre lies says whether that is a sphere or a torus.
    fn ofArc(self: *Sides, b: *Builder, curve: geometry.CurveRef, item: surfaces.Surface) Error!geometry.SurfaceRef {
        var records = self.kept.of(curve);
        if (records.next()) |surface| return surface;
        return self.keep(b, curve, item);
    }

    fn keep(self: *Sides, b: *Builder, curve: geometry.CurveRef, item: surfaces.Surface) Error!geometry.SurfaceRef {
        const surface = b.interner.ownSurface(b.allocator, &b.body.geometry, item) catch |e| return b.fail(e);
        try self.kept.add(b.allocator, curve, surface);
        return surface;
    }

    /// How far the circles the two ends of `r` sweep lie off `surface`, about the same axis.
    fn rimsOff(surface: surfaces.Surface, r: RevolvedEdge, tol: Tolerance) [2]f64 {
        var off: [2]f64 = undefined;
        for ([2]Place{ r.place_a, r.place_b }, &off) |rim, *d| {
            const p = vec.addScaled(r.frame.onAxis(rim.axial), r.frame.r_dir, rim.swept());
            const at = surface.project(p, tol.approx, geometry.PROJECT_STEPS);
            d.* = vec.distance(surface.eval(at[0], at[1]), p);
        }
        return off;
    }

    /// Says on the four `edges` of the side `r` sweeps (`revolvedFace`'s order) how far they lie
    /// off `surface` where that passes the rims by past its share of the rounding: a side level to
    /// rounding between two ends that keep their places is a cylinder or a plane at their middle.
    /// A generator's own line has its share on top.
    fn sayOff(b: *Builder, surface: surfaces.Surface, r: RevolvedEdge, edges: []sew.EdgeSpec) void {
        const tol = b.body.tol;
        const a, const z = rimsOff(surface, r, tol);
        const most = @max(a, z);
        if (check.unsaid(tol, most)) return;
        for ([SIDE_EDGES]f64{ most, z, most, a }, edges, 0..) |off, *edge, i| {
            edge.off += off;
            if (i % 2 == 0) edge.off += lineOff(b, edge.*);
        }
    }

    /// How far the line of a generator passes its two vertices by, the most of the two.
    fn lineOff(b: *const Builder, edge: sew.EdgeSpec) f64 {
        const line = b.body.geometry.curve(edge.curve).line;
        return @max(canonical.lineOffset(line, b.body.point(edge.start)), canonical.lineOffset(line, b.body.point(edge.end)));
    }
};

/// The `v` of `cone`, about `frame`'s axis, at the rim `place` sweeps: by the coordinate that
/// changes the faster along the generator. By the height alone, on a cone all but flat, whose
/// rims lie a part of the zone apart along the axis, the height's rounding was the radius's.
fn coneV(cone: surfaces.Cone, frame: ProfileFrame, place: Place) f64 {
    const sin_a = @sin(cone.half_angle);
    const cos_a = @cos(cone.half_angle);
    if (@abs(sin_a) > cos_a) return (place.swept() - cone.r) / sin_a;
    return vec.dot(vec.sub(frame.onAxis(place.axial), cone.frame.origin), cone.frame.z) / cos_a;
}

/// The middle of two coordinates `a` and `b`: the same bits whichever comes first, which a
/// mirror reverses. At the first's, a bottom whose far end lay 9e-6 up swept a plane through
/// its near end in place and through its far end mirrored, the solid 8.5e-5 smaller (the audit
/// of tolerance semantics, 2026-12-10); between the two, as a short edge collapses into its
/// middle (`simplify.settle`, OCCT's `MakeVertex`), each lies within half their spread of it.
fn middle(a: f64, b: f64) f64 {
    return (a + b) / 2;
}

/// A vertex of the profile in `levelRuns`: the vertex its run is known by, and there the least
/// and greatest coordinate of the run's vertices and of the fixed ones among them.
const Run = struct {
    least: f64 = std.math.inf(f64),
    greatest: f64 = -std.math.inf(f64),
    fixed_least: f64 = std.math.inf(f64),
    fixed_greatest: f64 = -std.math.inf(f64),
    /// Whether its vertices are put on one value, and the line its edges then lie on, once drawn.
    level: bool = false,
    line: ?geometry.CurveRef = null,
    /// The largest size one of its vertices was computed at, and so its value
    /// (`types.Vertex.computed_at`).
    computed_at: f64 = 0,

    /// The one coordinate the run's vertices take: the fixed ones', the middle of the least
    /// and the greatest where none is; null where the run stays as drawn, level already to its
    /// share of the rounding (`check.unsaid`), past the zone from end to end, or through two fixed
    /// places apart past rounding (within it their middle, and the sides at them say how far they
    /// pass them by, `Sides.sayOff`). A run the zone from end to end to rounding is refused
    /// (`at_tolerance`, D27), naming `entity`, a vertex of it.
    fn value(self: Run, scale: f64, tol: Tolerance, entity: diagnostics.EntityRef, diag: *Diagnostics) Error!?f64 {
        if (check.unsaid(tol, self.greatest - self.least)) return null;
        const fixed = self.fixed_least <= self.fixed_greatest;
        if (fixed and !canonical.tieToRounding(tol, self.fixed_least, self.fixed_greatest)) return null;
        return switch (canonical.verdict(&.{canonical.Comparison.distance(self.greatest - self.least, tol.zone, scale)})) {
            .same => if (fixed) middle(self.fixed_least, self.fixed_greatest) else middle(self.least, self.greatest),
            .apart => null,
            .at_tolerance => |c| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = "lines of the profile level with the axis or across it, the zone from end to end to rounding: level or oblique, either could be computed", .measured = c.measured, .threshold = c.limit }),
        };
    }
};

/// The runs along the radius and along the axis (`levelRuns`), and how far each takes each vertex.
const Levels = struct {
    /// A vertex's run in one direction, and how far putting that on its value takes the vertex.
    const Step = struct { run: u32, by: f64 };

    directions: [2]Vec3,
    /// By vertex; unset at a tombstone.
    steps: [][2]Step,
    runs: [2][]Run,

    fn deinit(self: *Levels, allocator: std.mem.Allocator) void {
        allocator.free(self.steps);
        for (self.runs) |runs| allocator.free(runs);
    }

    /// How far the runs still level take vertex `v`.
    fn move(self: *const Levels, v: usize) Vec3 {
        var by = vec.ZERO3;
        for (self.directions, self.runs, self.steps[v]) |direction, runs, step| {
            if (runs[step.run].level) by = vec.addScaled(by, direction, step.by);
        }
        return by;
    }

    /// What vertex `v`, computed at `own`, is computed at once the runs still level have moved it.
    fn computedAt(self: *const Levels, v: usize, own: f64) f64 {
        var out = own;
        for (self.runs, self.steps[v]) |runs, step| {
            if (runs[step.run].level and step.by != 0) out = @max(out, runs[step.run].computed_at);
        }
        return out;
    }

    /// Leaves the runs that move vertex `v` as drawn.
    fn leave(self: *Levels, v: usize) void {
        for (self.runs, self.steps[v]) |runs, step| {
            if (step.by != 0) runs[step.run].level = false;
        }
    }
};

/// Leaves a run as drawn, its lines oblique, where putting it on one value brings two features of
/// the profile drawn past the intersection tolerance, a solid's minimum feature size, within it:
/// what is drawn apart is swept apart. Two corners 2.2 to 2.8 zones apart, each at the free end of
/// a side whose other end keeps its place, were both put under those places, 0.3 to 0.98 zones
/// from each other, and the profile refused `vertices_too_close` (offface's third review).
///
/// Where any two near ones are drawn within that distance already, to rounding too, the whole
/// profile is put level as it is: the minimum rules, and the rules of a made solid see how thin a
/// wall is between level sides, not between a cone all but flat and a plane. Left oblique, two
/// rings stacked 1.9 zones apart at one end and 1.6 at the other were made (review of m5-sweeps).
///
/// The features are a corner and an edge not its own, and a line and the crown of an arc or an
/// ellipse beside its middle (`crownDistance`): other than there two edges are nearest at an end
/// of one, and a short edge's ends are a pair of its one end and the next edge. A spline's crown is
/// not looked at. All the runs of a pair at once, in rounds, since a run left may come near one
/// still level that would have moved away with it, until no pair is left, so no order of the
/// profile's decides.
fn keepApart(allocator: std.mem.Allocator, profile: *const Body, levels: *Levels, tol: Tolerance, diag: *Diagnostics) Error!void {
    for (profile.vertices.items, 0..) |v, i| {
        if (!v.tombstone and !isZero(levels.move(i))) break;
    } else return;
    var pairs = try nearPairs(allocator, profile, levels, tol, diag);
    defer pairs.deinit(allocator);
    for (pairs.items) |pair| if (tooNear(pair.distance(profile, null), tol)) return;
    var joined: std.ArrayList(NearPair) = .empty;
    defer joined.deinit(allocator);
    while (true) {
        joined.clearRetainingCapacity();
        for (pairs.items) |pair| {
            if (tooNear(pair.distance(profile, levels), tol)) joined.append(allocator, pair) catch return profileCopy(diag);
        }
        if (joined.items.len == 0) return;
        // Drawn past the limit and swept within it, one of its runs at least is level and moves it
        for (joined.items) |pair| for (pair.vertices(profile)) |v| levels.leave(v);
    }
}

/// Whether two features of a profile so far apart are too near for a solid's, at the limit to
/// rounding too.
fn tooNear(distance: f64, tol: Tolerance) bool {
    return distance <= tol.xsect or canonical.tieToRounding(tol, distance, tol.xsect);
}

/// Two features of a profile that putting its lines level moves: a corner, or a line, and an edge,
/// for a line one with a crown.
const NearPair = struct {
    feature: union(enum) { corner: types.VertexIndex, line: types.EdgeIndex },
    edge: types.EdgeIndex,

    /// The vertices whose runs move the two, a corner twice.
    fn vertices(self: NearPair, profile: *const Body) [4]usize {
        const edge = profile.edge(self.edge);
        const own: [2]types.VertexIndex = switch (self.feature) {
            .corner => |v| .{ v, v },
            .line => |e| .{ profile.edge(e).start, profile.edge(e).end },
        };
        return .{ @backingInt(own[0]), @backingInt(own[1]), @backingInt(edge.start), @backingInt(edge.end) };
    }

    /// How far apart the two are, as drawn or as `levels` moves them; a curve keeps its place.
    fn distance(self: NearPair, profile: *const Body, levels: ?*const Levels) f64 {
        var at: [4]Vec3 = undefined;
        for (&at, self.vertices(profile)) |*p, v| {
            p.* = profile.point(.of(v));
            if (levels) |by| p.* = vec.add(p.*, by.move(v));
        }
        const edge = profile.edge(self.edge);
        return switch (self.feature) {
            .corner => if (edge.curve.kind == .line) incidence.segmentDistance(at[2], at[3], at[0]) else in_face.edgeDistance(profile, self.edge, at[0]),
            .line => crownDistance(.{ at[0], at[1] }, profile.geometry.curve(edge.curve), .{ edge.t0, edge.t1 }),
        };
    }
};

/// The pairs of the profile's features near enough for `levels` to bring within the intersection
/// tolerance, one of each at least moved.
fn nearPairs(allocator: std.mem.Allocator, profile: *const Body, levels: *const Levels, tol: Tolerance, diag: *Diagnostics) Error!std.ArrayList(NearPair) {
    // Each of a pair may move by the zone in both directions
    const reach = tol.xsect + 2 * @sqrt(2.0) * tol.zone;
    const edges = allocator.alloc(types.EdgeIndex, profile.edges.items.len) catch return profileCopy(diag);
    defer allocator.free(edges);
    const boxes = allocator.alloc(geometry.Box3, edges.len) catch return profileCopy(diag);
    defer allocator.free(boxes);
    var count: usize = 0;
    for (profile.edges.items, 0..) |e, i| {
        if (e.flags.tombstone) continue;
        edges[count] = .of(i);
        boxes[count] = bbox.edgeBounds(profile, .of(i));
        count += 1;
    }
    var tree = Bvh.build(allocator, boxes[0..count]) catch return profileCopy(diag);
    defer tree.deinit(allocator);
    const Near = struct {
        allocator: std.mem.Allocator,
        profile: *const Body,
        levels: *const Levels,
        edges: []const types.EdgeIndex,
        pairs: std.ArrayList(NearPair) = .empty,
        feature: @FieldType(NearPair, "feature") = undefined,
        failed: bool = false,

        fn visit(self: *@This(), item: u32) bool {
            const pair: NearPair = .{ .feature = self.feature, .edge = self.edges[item] };
            const kind = self.profile.edge(pair.edge).curve.kind;
            const v = pair.vertices(self.profile);
            // Joined, the two are a corner's sides, or a side and its round corner
            for (v[0..2]) |own| if (own == v[2] or own == v[3]) return true;
            if (pair.feature == .line and kind != .circle and kind != .ellipse) return true;
            for (v) |moved| {
                if (!isZero(self.levels.move(moved))) break;
            } else return true;
            self.pairs.append(self.allocator, pair) catch {
                self.failed = true;
            };
            return !self.failed;
        }
    };
    var near: Near = .{ .allocator = allocator, .profile = profile, .levels = levels, .edges = edges };
    errdefer near.pairs.deinit(allocator);
    for (profile.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        near.feature = .{ .corner = .of(i) };
        tree.query(geometry.Box3.ofPoint(profile.geometry.point(v.point)).inflated(reach), &near, Near.visit);
    }
    for (edges[0..count], boxes[0..count]) |e, box| {
        const edge = profile.edge(e);
        // Only a line's ends are ever moved: an arc's keep their places (`levelProfile`)
        if (isZero(levels.move(@backingInt(edge.start))) and isZero(levels.move(@backingInt(edge.end)))) continue;
        near.feature = .{ .line = e };
        tree.query(box.inflated(reach), &near, Near.visit);
    }
    if (near.failed) return profileCopy(diag);
    return near.pairs;
}

/// How far the line between `ends` is from the crowns of `curve` over `range`, a circle's or an
/// ellipse's in one plane with it: the points where it runs the line's way, the one place but its
/// ends where it can be nearest to one beside the line's middle. None beside it, infinite: the two
/// are nearest at an end of either.
fn crownDistance(ends: [2]Vec3, curve: curves.Curve, range: [2]f64) f64 {
    const x, const y = switch (curve) {
        .circle => |c| .{ vec.scale(c.x, c.r), vec.scale(c.y, c.r) },
        .ellipse => |c| .{ vec.scale(c.x, c.a), vec.scale(c.y, c.b) },
        .line, .nurbs => unreachable,
    };
    const along = vec.sub(ends[1], ends[0]);
    const n = vec.normalized(vec.cross(vec.cross(x, y), along)) orelse return std.math.inf(f64);
    const turn = trig.atan2(vec.dot(y, n), vec.dot(x, n));
    var least = std.math.inf(f64);
    for ([_]f64{ turn, turn + std.math.pi }) |crown| {
        const t = geometry.atOrAfter(crown, range[0]);
        if (t > range[1]) continue;
        const from = vec.sub(curve.eval(t), ends[0]);
        const foot = vec.dot(from, along);
        if (foot < 0 or foot > vec.lengthSq(along)) continue;
        least = @min(least, @abs(vec.dot(from, n)));
    }
    return least;
}

/// The profile's lines that keep one coordinate about the axis within the zone made to keep it
/// exactly: along the axis (their distance from it; they sweep cylinders) and across it (their
/// place along it; planes). Lines joined end to end are one run, decided together, its vertices
/// all put on one value (`Run.value`), so each side's rims lie on its surface. A vertex that
/// also ends an arc, an ellipse or a spline is fixed, as its curve is: it gives its run the
/// value, and a run through two that differ past rounding stays as drawn, each of its lines
/// sweeping the cone through its own two rims, as do a line past the zone and a run that level
/// would bring corners together (`keepApart`). Two that differ by rounding are one place: read as
/// two past the share of it a choice may leave unsaid (`check.unsaid`), a lying capsule's flat
/// sides were cones all but flat, which no slice takes yet, by how its arcs' ends had rounded. Taken for a cylinder or a plane
/// through the middle of its ends while the ends kept their own places, a side leaning part of
/// the zone had its rims off its face by half as much, and nothing said so (find oz).
fn levelProfile(allocator: std.mem.Allocator, profile: *Body, frame: ProfileFrame, tol: Tolerance, diag: *Diagnostics) Error!void {
    const n = profile.vertices.items.len;
    const places = allocator.alloc(Place, n) catch return profileCopy(diag);
    defer allocator.free(places);
    for (profile.vertices.items, places, 0..) |v, *place, i| {
        if (!v.tombstone) place.* = try frame.decided(profile.geometry.point(v.point), tol, .of(.vertex, i), diag);
    }
    const fixed = allocator.alloc(bool, n) catch return profileCopy(diag);
    defer allocator.free(fixed);
    @memset(fixed, false);
    for (profile.edges.items) |e| {
        if (e.flags.tombstone or e.curve.kind == .line) continue;
        fixed[@backingInt(e.start)] = true;
        fixed[@backingInt(e.end)] = true;
    }
    var levels: Levels = .{ .directions = .{ frame.r_dir, frame.z }, .steps = allocator.alloc([2]Levels.Step, n) catch return profileCopy(diag), .runs = .{ &.{}, &.{} } };
    defer levels.deinit(allocator);
    const coordinate = allocator.alloc(f64, n) catch return profileCopy(diag);
    defer allocator.free(coordinate);
    const root = allocator.alloc(u32, n) catch return profileCopy(diag);
    defer allocator.free(root);
    for ([2]bool{ true, false }, 0..) |radial, which| {
        for (profile.vertices.items, places, coordinate) |v, place, *c| {
            if (!v.tombstone) c.* = if (radial) place.swept() else place.axial;
        }
        const runs = allocator.alloc(Run, n) catch return profileCopy(diag);
        levels.runs[which] = runs;
        try levelRuns(profile, coordinate, fixed, root, runs, frame.scale, tol, diag);
        for (profile.vertices.items, coordinate, levels.steps, 0..) |v, c, *steps, i| {
            if (v.tombstone) continue;
            const run = root[i];
            const value = try runs[run].value(frame.scale, tol, .of(.vertex, i), diag);
            runs[run].level = value != null;
            steps[which] = .{ .run = run, .by = if (fixed[i]) 0 else (value orelse c) - c };
        }
    }
    try keepApart(allocator, profile, &levels, tol, diag);
    const moves = allocator.alloc(Vec3, n) catch return profileCopy(diag);
    defer allocator.free(moves);
    for (profile.vertices.items, moves, 0..) |*v, *move, i| {
        move.* = if (v.tombstone) vec.ZERO3 else levels.move(i);
        if (isZero(move.*)) continue;
        v.computed_at = levels.computedAt(i, v.computed_at);
        v.point = profile.geometry.addPoint(profile.allocator, vec.add(profile.geometry.point(v.point), move.*)) catch return profileCopy(diag);
    }
    // A moved vertex's lines, drawn anew between their ends; those of one run are one line
    for (profile.edges.items, 0..) |*e, i| {
        if (e.flags.tombstone or e.curve.kind != .line) continue;
        const a = @backingInt(e.start);
        const b = @backingInt(e.end);
        const shared: ?*?geometry.CurveRef = for (0..2) |which| {
            const run = &levels.runs[which][levels.steps[a][which].run];
            if (run.level and levels.steps[a][which].run == levels.steps[b][which].run) break &run.line;
        } else null;
        if (shared == null and isZero(moves[a]) and isZero(moves[b])) continue;
        const start = profile.point(e.start);
        const end = profile.point(e.end);
        const ref = if (shared != null and shared.?.* != null) shared.?.*.? else new: {
            const line = curves.Line.throughMiddle(start, end) orelse return diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "an edge of the profile" });
            break :new profile.geometry.addLine(profile.allocator, line) catch return profileCopy(diag);
        };
        if (shared) |slot| slot.* = ref;
        const line = profile.geometry.curve(ref).line;
        e.curve = ref;
        e.t0 = line.project(start);
        e.t1 = line.project(end);
        if (e.t0 < e.t1) continue;
        // The run's line goes the other way, and an edge goes its curve's
        std.mem.swap(f64, &e.t0, &e.t1);
        std.mem.swap(types.VertexIndex, &e.start, &e.end);
        for (traverse.coedgesOfEdge(profile, .of(i))) |c| {
            if (c != .none) profile.coedge(c).same_sense = !profile.coedge(c).same_sense;
        }
    }
}

/// A profile two of whose vertices the sweep put on one point, `swept` being the solid's vertex
/// of each, is refused. A sheet keeps them apart past its own zone; `levelProfile`, putting the
/// lines at each on one value, may bring them within it, as the two sides at a neck 1.1 to 1.4
/// zones wide, and a sweep at a coarser tolerance (`Options.tolerance`) reaches farther. Swept
/// all the same, a side ran to a corner of its neighbour, beside its own cylinder by up to the
/// zone and unrecorded, or an edge had no length.
fn refuseJoinedVertices(b: *Builder, profile: *const Body, swept: []const types.VertexIndex) Error!void {
    var first: std.AutoHashMapUnmanaged(geometry.PointIndex, types.VertexIndex) = .empty;
    defer first.deinit(b.allocator);
    for (profile.vertices.items, swept, 0..) |v, vertex, i| {
        if (v.tombstone) continue;
        const slot = try first.getOrPut(b.allocator, b.body.vertex(vertex).point);
        if (!slot.found_existing) {
            slot.value_ptr.* = .of(i);
            continue;
        }
        const d = vec.distance(profile.geometry.point(v.point), profile.point(slot.value_ptr.*));
        return b.diag.fail(error.Degenerate, .{ .code = .vertices_too_close, .entity = .of(.vertex, i), .label = "a corner of the profile, its lines level with the axis or across it made so,", .measured = d, .threshold = b.body.tol.zone });
    }
}

fn isZero(move: Vec3) bool {
    return move[0] == 0 and move[1] == 0 and move[2] == 0;
}

/// The runs of the profile's lines whose ends' `coordinate` is the same within the zone, into
/// `runs`, each under its least vertex, `root[i]` the one of vertex `i`. An edge between two fixed vertices joins nothing, nothing of it
/// free to move: a line between two arcs, and every arc. One the zone long in the coordinate to rounding is refused (`at_tolerance`).
/// No line is level both ways: it would be shorter than any edge.
fn levelRuns(profile: *const Body, coordinate: []const f64, fixed: []const bool, root: []u32, runs: []Run, scale: f64, tol: Tolerance, diag: *Diagnostics) Error!void {
    @memset(runs, .{});
    union_find.alone(root);
    for (profile.edges.items, 0..) |e, i| {
        if (e.flags.tombstone) continue;
        const a = @backingInt(e.start);
        const b = @backingInt(e.end);
        if (fixed[a] and fixed[b]) continue;
        switch (canonical.verdict(&.{canonical.Comparison.distance(@abs(coordinate[a] - coordinate[b]), tol.zone, scale)})) {
            .same => union_find.unite(root, @intCast(a), @intCast(b)),
            .apart => {},
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, i), .label = "a line of the profile, its ends the zone apart along the axis or in their distance from it to rounding: level or oblique, either could be computed", .measured = c.measured, .threshold = c.limit }),
        }
    }
    union_find.flatten(root);
    for (profile.vertices.items, coordinate, fixed, root) |v, c, held, own| {
        if (v.tombstone) continue;
        const run = &runs[own];
        run.least = @min(run.least, c);
        run.greatest = @max(run.greatest, c);
        run.computed_at = @max(run.computed_at, v.computed_at);
        if (!held) continue;
        run.fixed_least = @min(run.fixed_least, c);
        run.fixed_greatest = @max(run.fixed_greatest, c);
    }
}

/// The profile's arcs about a centre on the axis within the zone, and off it past rounding, drawn
/// anew about a centre on it: they sweep spheres (`ProfileFrame.decided`), which are about the
/// axis. A run of arcs between two vertices that decide something is one circle, through both
/// (`aboutAxis`, which says when it is not quite), each vertex kept where it was, and the vertices inside the run, which decide
/// nothing, put on it: so the arcs and the circles their ends sweep lie on the sphere. The
/// arc as drawn beside the sphere about the axis, both lay off the face by up to the zone, and
/// nothing said so.
fn centreArcs(allocator: std.mem.Allocator, profile: *Body, frame: ProfileFrame, tol: Tolerance, diag: *Diagnostics) Error!void {
    var smooth = Smooth.init(allocator, profile) catch return profileCopy(diag);
    defer smooth.deinit(allocator);
    // The circles drawn, by the vertices their run starts and ends at and the circle it was on
    const Key = struct { start: types.VertexIndex, end: types.VertexIndex, circle: u32 };
    var drawn: std.AutoHashMapUnmanaged(Key, geometry.CurveRef) = .empty;
    defer drawn.deinit(allocator);
    for (0..profile.edges.items.len) |i| {
        const e = profile.edges.items[i];
        if (e.flags.tombstone or e.curve.kind != .circle) continue;
        const circle = profile.geometry.curve(e.curve).circle;
        const centre = try frame.decided(circle.c, tol, .of(.edge, i), diag);
        if (!centre.on_axis or check.unsaid(tol, centre.radius)) continue;
        const run: struct { start: types.VertexIndex, end: types.VertexIndex } = if (smooth.run(profile, @intCast(i))) |piece_of| switch (piece_of) {
            .open => |span| .{ .start = span.start, .end = span.end },
            // A whole circle about a point of the axis crosses it (`profileFrame`)
            .whole => continue,
        } else .{ .start = e.start, .end = e.end };
        const entry = drawn.getOrPut(allocator, .{ .start = run.start, .end = run.end, .circle = e.curve.index }) catch return profileCopy(diag);
        if (!entry.found_existing) {
            const start = try frame.decided(profile.point(run.start), tol, .of(.vertex, @backingInt(run.start)), diag);
            const end = try frame.decided(profile.point(run.end), tol, .of(.vertex, @backingInt(run.end)), diag);
            entry.value_ptr.* = profile.geometry.addCircle(profile.allocator, aboutAxis(circle, frame, tol, centre, start, end)) catch return profileCopy(diag);
        }
        const ref = entry.value_ptr.*;
        const about = profile.geometry.curve(ref).circle;
        for ([2]types.VertexIndex{ e.start, e.end }) |v| {
            if (v == run.start or v == run.end) continue;
            const way = vec.normalized(vec.sub(profile.point(v), about.c)) orelse continue;
            profile.vertex(v).point = profile.geometry.addPoint(profile.allocator, vec.addScaled(about.c, way, about.r)) catch return profileCopy(diag);
        }
        const edge = profile.edge(.of(i));
        edge.curve = ref;
        edge.t0, edge.t1 = cover.endsAtVertices(profile.geometry.curve(ref), .{ e.t0, e.t1 }, .{ profile.point(e.start), profile.point(e.end) });
    }
}

/// `circle`, about the profile's place `centre` beside the axis, as one about the axis through
/// the places `start` and `end`, on the axis or off it as they are swept: the bisector of the
/// two meets the axis at its centre. Beside the arc between them it lies within the distance of
/// `centre` from the axis of the circle as drawn, however far along the axis it was moved.
///
/// How far the two lie apart along the axis, which the bisector's place there is divided by, is
/// read from their distances across it and the circle they are both on. On a short arc by the
/// pole of a large sphere it is less than the rounding of a place, and by the two places along
/// the axis the centre went anywhere, the other side of the arc included, by the frame the
/// profile was drawn in: a rod with a domed end was made turned one way, and refused
/// `edge_coedge_count` or `gap_too_large` another.
///
/// Within a few zones of the pole the circle through both ends may be nearly flat, or bend the
/// other way, an end put on the axis from as far off it as the centre was. A centre moved
/// farther than the radius is of no arc like the one drawn: it is then the nearest place on the
/// axis, and the arc passes each end by half of what their distances from it differ in, a few
/// zones' share of the radius, which what the ends sweep says (`Copied.off`).
fn aboutAxis(circle: curves.Circle, frame: ProfileFrame, tol: Tolerance, centre: Place, start: Place, end: Place) curves.Circle {
    const a = start.axial - centre.axial;
    const b = end.axial - centre.axial;
    const r_a = std.math.hypot(start.radius - centre.radius, a);
    const r_b = std.math.hypot(end.radius - centre.radius, b);
    // The sheet may have kept an end off the circle, within its tolerance
    const beside = if (canonical.tieToRounding(tol, r_a, r_b)) 0 else (r_a - r_b) * (r_a + r_b);
    const apart = if (@abs(a + b) < @abs(a - b)) a - b else ((end.radius - start.radius) * (start.radius + end.radius - 2 * centre.radius) + beside) / (a + b);
    const along = middle(a, b) + (start.swept() - end.swept()) * (start.swept() + end.swept()) / (2 * apart);
    const moved = if (@abs(along) <= circle.r) along else 0;
    const r = middle(std.math.hypot(start.swept(), a - moved), std.math.hypot(end.swept(), b - moved));
    return .{ .c = frame.onAxis(centre.axial + moved), .x = circle.x, .y = circle.y, .r = r };
}

/// The pcurve of a generator at angle `u` whose parameter maps to v linearly: v_a at its
/// start and v_b at its end, the way the edge runs it.
fn generatorPcurve(b: *Builder, gen: Copied, u: f64, v_a: f64, v_b: f64) Error!geometry.PCurveRef {
    const t_a = if (gen.forward) gen.t0 else gen.t1;
    const t_b = if (gen.forward) gen.t1 else gen.t0;
    const k = (v_b - v_a) / (t_b - t_a);
    return b.pcurveLine(.{ u, v_a - k * t_a }, .{ 0, k });
}

/// A line across the axis sweeps an annulus sector (a disc sector when one end is on the
/// axis): a planar face facing out (as `revolvedFace`), no pcurves, its loop against the
/// natural order, a degenerate inner arc left out.
fn planeSector(b: *Builder, sides: *Sides, r: RevolvedEdge, edges: []sew.EdgeSpec) Error!SideFace {
    const g = &b.body.geometry;
    const frame = r.frame;
    const normal = if (r.place_b.swept() > r.place_a.swept()) vec.neg(frame.z) else frame.z;
    // Across the axis exactly, its ends at one place along it (`levelProfile`); the record
    // may face the other way, as `Builder.facingPlane` says
    const surface = try sides.of(b, r, .{ .plane = .{ .frame = Frame.init(frame.onAxis(middle(r.place_a.axial, r.place_b.axial)), frame.r_dir, normal) } });
    Sides.sayOff(b, g.surface(surface), r, edges);
    const plane = g.surface(surface).plane;
    const same_sense = vec.dot(plane.frame.z, normal) > 0;
    var kept: usize = 0;
    for (0..SIDE_EDGES) |i| {
        if (edges[i].flags.degenerate) continue;
        edges[kept] = edges[i];
        kept += 1;
    }
    const loop = edges[0..kept];
    var box = geometry.Box2.empty;
    for (loop) |e| growByCurve(&box, plane, g.curve(e.curve), e.t0, e.t1);
    // The natural order runs out along the generator and then the turn's way where the line leaves
    // the axis, its normal against the axis, and the other way round where it comes to it: against
    // the way out in both, as in `revolvedFace`
    reverseLoop(loop);
    return .{ .spec = .{ .surface = surface, .same_sense = same_sense, .loops = &.{}, .uv_box = box }, .edge_count = kept };
}

/// Which edges of the profile lie along the axis, by edge: those whose ends are on it
/// (`places`) and whose farthest point from it is within the zone too (`curveReach`; at the
/// zone to rounding refused, `at_tolerance`, D27). Such an edge is the axis between its
/// ends: it sweeps no face, its copies at every angle are one line, and at a vertex of one
/// the solid does not touch itself. The one reading of it (`revolve`'s faces and caps,
/// `decideRevolved`, `refuseSweepingNothing`, `refuseTouchingAxis`). By the ends
/// alone an arc from the axis to the axis was one: a half disc whose arc was one edge (a
/// disc cut in half through its two vertices) turned into nothing with no finding, a block
/// with a half round bite off the axis into the block without the bite, and turned partway
/// both were refused `edge_off_surface` (find mh).
fn edgesAlongAxis(allocator: std.mem.Allocator, sheet: *const Body, frame: ProfileFrame, places: []const Place, tol: Tolerance, diag: *Diagnostics) Error![]bool {
    const along = try allocator.alloc(bool, sheet.edges.items.len);
    errdefer allocator.free(along);
    const radial = frame.radial();
    for (sheet.edges.items, along, 0..) |e, *on_axis, i| {
        on_axis.* = false;
        if (e.flags.tombstone) continue;
        if (!(places[@backingInt(e.start)].on_axis and places[@backingInt(e.end)].on_axis)) continue;
        // A line is farthest from the axis at an end
        if (e.curve.kind == .line) {
            on_axis.* = true;
            continue;
        }
        const curve = sheet.geometry.curve(e.curve);
        on_axis.* = switch (frame.onAxisVerdict(curveReach(curve, e.t0, e.t1, radial), tol)) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, i), .label = "an edge of the profile from the axis to the axis whose farthest point is the zone from it to rounding: along it or not, either could be computed", .measured = c.measured, .threshold = c.limit }),
        };
    }
    return along;
}

/// An outline of the profile every edge of which lies along the axis (`edgesAlongAxis`)
/// sweeps nothing: the region or the hole it bounds is within the zone of the axis, under
/// any solid's feature size, and refused as such, never dropped from the solid.
fn refuseSweepingNothing(sheet: *const Body, along: []const bool, frame: ProfileFrame, tol: Tolerance, diag: *Diagnostics) Error!void {
    const radial = frame.radial();
    for (sheet.faces.items, 0..) |face, fi| {
        if (face.flags.tombstone) continue;
        var loops = traverse.Loops.init(sheet, types.FaceIndex.of(fi));
        while (loops.next() catch return corrupt(diag)) |l| {
            var reach: f64 = 0;
            var it = traverse.Coedges.init(sheet, l);
            const sweeps = while (it.next() catch return corrupt(diag)) |c| {
                const e = sheet.coedge(c).edge;
                if (!along[@backingInt(e)]) break true;
                const edge = sheet.edge(e);
                reach = @max(reach, curveReach(sheet.geometry.curve(edge.curve), edge.t0, edge.t1, radial));
            } else false;
            if (!sweeps) return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, fi), .label = "an outline of the profile lying along the axis, which sweeps nothing", .measured = reach, .threshold = tol.xsect });
        }
    }
}

/// A profile with a vertex on the axis (`places`, `ProfileFrame.decided`'s reading, its band
/// refused there) where the solid touches itself, refused `pinched` as a body touching
/// itself is (Leo, 2026-11-14). Each face of the profile sweeps a solid of its own, and two
/// solids meeting at a point touch, each its own shell, as the boolean passes them: so each
/// face is asked by itself, and what another has at the vertex, a line along the axis among
/// it, says nothing (find my: a pit whose apex is in the disc under it was made because a
/// second face's line along the axis ended there, a valid body by the overlap rules, which read
/// no curved face's corner then, `overlap.CornersOnFaces`).
///
/// About a vertex on the axis a face is a sector of the profile's half plane per passage of
/// its outlines through it, outer and holes alike, each sweeping a fan of faces of its own.
/// More than one passage is more than one fan, for either kind of turn (a hole touching the
/// outer loop there, one loop through it twice; find lf: turned partway, `NotValid` by the
/// Euler characteristic, and so turned fully where edges along the axis met there): between
/// two sectors is room the turn carries round the axis, never material closing it. Of one
/// passage, turned partway, the fan is one, the caps closing it (a cone's apex, a disc
/// tangent to the axis, find lc). Turned fully, it is one where the sector reaches the axis
/// by a line of the profile along it, on one side or both; where both its edges leave the
/// axis the material is a ring round it, its faces two fans (a cone's apex or a sphere's pole
/// in a disc's centre). What is a line along the axis there and what the ends of two curves
/// touching it, `touchesBetween` says.
///
/// Asked of the profile, before any body is built, since the body would not record the
/// touch: a full turn's disc, a plane bounded by its circle alone (`planeWhole`), has no
/// vertex at its centre, and `overlap.pinchOf`, which judges a made body by the vertices and
/// edges its faces share, finds no two fans there (made, the apex inside the disc; before the
/// disc was whole, its sectors' corner at the apex left the body's Euler characteristic
/// wrong, `NotValid`). The same touch, read where it can be read: no second decision of what
/// `pinchOf` decides.
fn refuseTouchingAxis(allocator: std.mem.Allocator, sheet: *const Body, places: []const Place, along: []const bool, full: bool, scale: f64, tol: Tolerance, diag: *Diagnostics) Error!void {
    // The face's passages through each vertex on the axis: the coedges leaving it
    const passages = try allocator.alloc(u32, sheet.vertices.items.len);
    defer allocator.free(passages);
    var outline: std.ArrayList(types.CoedgeIndex) = .empty;
    defer outline.deinit(allocator);
    for (sheet.faces.items, 0..) |face, fi| {
        if (face.flags.tombstone) continue;
        @memset(passages, 0);
        var loops = traverse.Loops.init(sheet, types.FaceIndex.of(fi));
        while (loops.next() catch return corrupt(diag)) |l| {
            outline.clearRetainingCapacity();
            var it = traverse.Coedges.init(sheet, l);
            while (it.next() catch return corrupt(diag)) |c| {
                try outline.append(allocator, c);
                const i = @backingInt(sheet.coedgeStart(c));
                if (!places[i].on_axis) continue;
                passages[i] += 1;
                if (passages[i] > 1) return pinchedAt(i, diag);
            }
            if (!full) continue;
            for (outline.items, 0..) |c, i| {
                if (along[@backingInt(sheet.coedge(c).edge)]) continue;
                const end = @backingInt(sheet.coedgeEnd(c));
                if (places[end].on_axis and touchesBetween(sheet, places, along, outline.items, i, scale, tol)) return pinchedAt(end, diag);
            }
        }
    }
}

/// Whether an outline of the profile, come to the axis by edge `leaving` of it, touches the
/// axis at a point there: whether the run of edges along the axis (`along`) after that edge, up
/// to the next that leaves the axis, is no more than the ends of the two curves the outline
/// comes to the axis and leaves it by. A vertex that splits one line or one circle decides
/// nothing, so what lies along the axis is asked of the whole line or circle, its pieces joined:
/// a disc touching the axis is within the zone of it √(2·r·zone) either side of the touch, a
/// flank leaving it at 1 in 1000 the first hundredth, and a piece of either between two vertices
/// there is along the axis by its distance and no line of the profile. So the stretch of the run
/// that carries the first edge's curve on from one side and the last's from the other is theirs
/// (`carriedOn`): where nothing is left between, or the run is empty, the profile touches the
/// axis at a point. A line along the axis is one however short it is and however shallow the
/// flank beside it: the corner between them is a corner of the profile, told by the rounding, not
/// by the zone, within which the flank's line holds the first of the axis's.
fn touchesBetween(sheet: *const Body, places: []const Place, along: []const bool, outline: []const types.CoedgeIndex, leaving: usize, scale: f64, tol: Tolerance) bool {
    var count: usize = 0;
    var length: f64 = 0;
    while (true) : (count += 1) {
        const c = pieceAt(outline, leaving, count + 1, false);
        // The next that leaves the axis: this one again where it is the outline's only one
        if (!along[@backingInt(sheet.coedge(c).edge)]) break;
        length += axialLength(sheet, places, c);
    }
    const next = (leaving + 1 + count) % outline.len;
    const theirs = carriedOn(sheet, places, outline, leaving, count, false, scale, tol) + carriedOn(sheet, places, outline, next, count, true, scale, tol);
    return theirs >= length - canonical.roundingAt(scale);
}

/// How far along the axis the `count` edges along it next to edge `leaving` of an outline, after
/// it or before it (`back`), carry its curve on: the one line or circle it is a piece of.
///
/// A line's stretch is told by the vertices alone, each within the rounding of the straight way
/// from the leaving edge's far end to the stretch's (never carried on past the points it is
/// drawn through, which would magnify the rounding), the band of this placement at the size of
/// the profile's vertices (`scale`, `drawnReach`, D27; not at the vertex's own, since a vertex
/// near the origin that splits a line was computed from its far ends). A vertex computed from a
/// circle far larger than the profile may lie off the line by that circle's rounding (1e-10 at a
/// radius of 1e6): it is a corner then, and the edge past it, within the zone of the axis, a line
/// along it, a sound body within the zone of the other. A vertex that splits a line lies on it to rounding, and where
/// a corner cannot be told from one the answer only refuses: a line along the axis whose corner
/// is within the band of the flank's line is as far as that the flank's, to a point inside an
/// edge, so a vertex on it decides nothing there either. Not by the zone: a flank at 1 in 1000
/// holds the first hundredth of a line along the axis within it, and a sound cone standing on
/// that line was refused `pinched`. Nor by the curve's record, which the two share within the
/// zone too, by which was asked first.
///
/// A circle's is told by the circle, the same record or one within the zone all round
/// (`canonical.sameCircle`, at the zone to rounding too, since the answer only refuses): it
/// touches the axis where the other does, not over a piece alone as two lines are within the
/// zone, and a sheet's arcs within the zone of one circle may or may not share its record.
fn carriedOn(sheet: *const Body, places: []const Place, outline: []const types.CoedgeIndex, leaving: usize, count: usize, back: bool, scale: f64, tol: Tolerance) f64 {
    const first = outline[leaving];
    const source = sheet.edge(sheet.coedge(first).edge);
    var carried: f64 = 0;
    if (source.curve.kind != .line) {
        for (1..count + 1) |k| {
            const c = pieceAt(outline, leaving, k, back);
            if (!oneCircle(sheet, source.curve, sheet.edge(sheet.coedge(c).edge).curve, tol)) break;
            carried += axialLength(sheet, places, c);
        }
        return carried;
    }
    // The way along the axis from the far end, and the slopes that pass every vertex so far
    // within the rounding
    const far = places[@backingInt(if (back) sheet.coedgeEnd(first) else sheet.coedgeStart(first))];
    var last = places[@backingInt(if (back) sheet.coedgeStart(first) else sheet.coedgeEnd(first))];
    const way: f64 = if (last.axial < far.axial) -1 else 1;
    const band = canonical.roundingAt(scale);
    var run = way * (last.axial - far.axial);
    // Square to the axis to rounding, the line carries nothing along it (nor has it a slope: a
    // rise over 1e-308 is none)
    if (!(run > band)) return 0;
    var least = (last.radius - far.radius - band) / run;
    var greatest = (last.radius - far.radius + band) / run;
    for (1..count + 1) |k| {
        const c = pieceAt(outline, leaving, k, back);
        if (sheet.edge(sheet.coedge(c).edge).curve.kind != .line) break;
        const next = places[@backingInt(if (back) sheet.coedgeStart(c) else sheet.coedgeEnd(c))];
        const on = way * (next.axial - last.axial);
        // Turned back along the axis
        if (!(on > 0)) break;
        const rise = next.radius - far.radius;
        const bound = if (rise > greatest * (run + on)) greatest else if (rise < least * (run + on)) least else {
            carried += on;
            run += on;
            least = @max(least, (rise - band) / run);
            greatest = @min(greatest, (rise + band) / run);
            last = next;
            continue;
        };
        // The piece leaves the line: where along it the way from the far end meets the bound
        const room = bound * run - (last.radius - far.radius);
        const past = rise - bound * (run + on);
        carried += on * std.math.clamp(room / (room + past), 0, 1);
        break;
    }
    return carried;
}

/// How long an edge of the profile is along the axis.
fn axialLength(sheet: *const Body, places: []const Place, c: types.CoedgeIndex) f64 {
    return @abs(places[@backingInt(sheet.coedgeEnd(c))].axial - places[@backingInt(sheet.coedgeStart(c))].axial);
}

/// The edge `k` on from edge `from` of an outline, or `k` before it (`back`).
fn pieceAt(outline: []const types.CoedgeIndex, from: usize, k: usize, back: bool) types.CoedgeIndex {
    const m = outline.len;
    return outline[if (back) (from + m - k) % m else (from + k) % m];
}

/// Whether two curves of the profile, the first no line, are one: a record, or two circles the
/// same within the zone.
fn oneCircle(sheet: *const Body, a: geometry.CurveRef, b: geometry.CurveRef, tol: Tolerance) bool {
    if (a.eql(b)) return true;
    const c = sheet.geometry.curve(a);
    const d = sheet.geometry.curve(b);
    return c == .circle and d == .circle and canonical.verdict(&canonical.sameCircle(c.circle, d.circle, tol)) != .apart;
}

fn pinchedAt(vertex: usize, diag: *Diagnostics) Error {
    return diag.fail(error.Degenerate, .{ .code = .pinched, .entity = .of(.vertex, vertex), .label = "a solid (the profile touching the axis at a point, turned about it)" });
}

/// Two sectors of one plane (`planeSector`, a level line of the profile swept over the
/// turn's two spans: a full turn's [0, π] and [π, 2π], a partial turn's halves either side
/// of its middle), `first` and `second`, whose edges (`kept[k]` of each, at `SIDE_EDGES`
/// apart in `edges`) are written back as one face's loops into `edges` and `loops`: the
/// sectors' edges but the lines they share, head to tail, the loop reaching farthest from
/// the axis first. A full turn shares both its lines: an annulus or a disc bounded by whole
/// circles, each its two arcs joined at the split angles' vertices (smooth). A partial
/// turn shares its middle line: one loop of its two lines at the turn's ends and each
/// circle's two arcs joined at the middle's vertices (smooth). A plane has no period to
/// split, as OCCT bounds a planar face swept by a line by its circles and its ends' lines
/// alone, whatever the angle: the lines between the sectors were seams of the plane, the
/// face's boundary there, and the overlap rules asked the rim vertex at a split angle onto
/// another face's plane and placed points against the line, so a ring revolved with its
/// split there was refused `at_tolerance` where turned it was not (the review of find kk;
/// Leo 2026-12-16, A2), and a partial turn's middle vertex on the rim, a corner of either
/// sector (`planar_faces.runOn`), took the crossings beside it into its reach (find kx).
/// The arcs stay split at the middle, where the curved faces beside them are (D7).
fn planeWhole(g: anytype, first: sew.FaceSpec, second: sew.FaceSpec, edges: []sew.EdgeSpec, kept: [2]usize, loops: []sew.LoopSpec) sew.FaceSpec {
    // The edges of both sectors, the lines both run, each the other way round, left out. The two
    // arcs of a full turn's circle have the same two vertices as well, and are no line
    var own: [2 * SIDE_EDGES]sew.EdgeSpec = undefined;
    var n: usize = 0;
    const sectors = [2][]const sew.EdgeSpec{ edges[0..kept[0]], edges[SIDE_EDGES..][0..kept[1]] };
    for (sectors, 0..) |sector, k| for (sector) |e| {
        const shared = for (sectors[1 - k]) |o| {
            if (e.curve.kind == .line and o.start == e.end and o.end == e.start) break true;
        } else false;
        if (shared) continue;
        own[n] = e;
        n += 1;
    };
    // Head to tail from the first edge not yet laid, each loop's reach its largest circle
    var used: [2 * SIDE_EDGES]bool = @splat(false);
    var reach: [2]f64 = .{ 0, 0 };
    var laid: usize = 0;
    var count: usize = 0;
    for (0..n) |i| {
        if (used[i]) continue;
        const begin = laid;
        var at = i;
        chain: while (true) {
            used[at] = true;
            edges[laid] = own[at];
            laid += 1;
            if (own[at].curve.kind == .circle) reach[count] = @max(reach[count], g.curve(own[at].curve).circle.r);
            const end = own[at].end;
            at = for (own[0..n], 0..) |e, j| {
                if (!used[j] and e.start == end) break j;
            } else break :chain;
        }
        loops[count] = .{ .edges = edges[begin..laid] };
        count += 1;
    }
    if (reach[1] > reach[0]) std.mem.swap(sew.LoopSpec, &loops[0], &loops[1]);
    var whole = first;
    whole.loops = loops[0..count];
    whole.uv_box = first.uv_box.merge(second.uv_box);
    return whole;
}

/// Each vertex of `body` no edge of `faces` starts or ends at, made gone.
fn dropUnbounded(allocator: std.mem.Allocator, body: *Body, faces: []const sew.FaceSpec) Error!void {
    const used = try allocator.alloc(bool, body.vertices.items.len);
    defer allocator.free(used);
    @memset(used, false);
    for (faces) |face| for (face.loops) |loop| for (loop.edges) |e| {
        used[@backingInt(e.start)] = true;
        used[@backingInt(e.end)] = true;
    };
    for (body.vertices.items, used) |*v, u| {
        if (!u) v.tombstone = true;
    }
}

/// The circle a point of the profile sweeps about the axis, the angle its parameter; a
/// point of the axis sweeps a zero-radius circle, a degenerate edge's curve. A vertex that
/// decides nothing sweeps a circle of its own (`Place.latitude`, `sweptVertex`).
fn directorArc(b: *Builder, frame: ProfileFrame, place: Place) Error!geometry.CurveRef {
    const centre = frame.onAxis(place.axial);
    if (place.on_axis) return b.pointCurve(centre);
    return place.latitude orelse b.interner.circle(b.allocator, &b.body.geometry, latitudeOf(frame, place)) catch |e| return b.fail(e);
}

/// The circle about the axis through a point of the profile off it.
fn latitudeOf(frame: ProfileFrame, place: Place) curves.Circle {
    return .{ .c = frame.onAxis(place.axial), .x = frame.r_dir, .y = vec.cross(frame.z, frame.r_dir), .r = place.radius };
}

const Counts = struct { faces: usize, loops: usize, coedges: usize };

/// The sheet's faces (each on a plane, or `NotRepresentable`), loops and coedges.
fn countSheet(sheet: *const Body, diag: *Diagnostics) Error!Counts {
    var counts = Counts{ .faces = 0, .loops = 0, .coedges = 0 };
    var faces = traverse.BodyFaces.init(sheet);
    while (faces.next() catch return corrupt(diag)) |f| {
        if (sheet.face(f).surface.kind != .plane) return diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .entity = .of(.face, @backingInt(f)), .label = "a curved profile face" });
        counts.faces += 1;
        var loops = traverse.Loops.init(sheet, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            counts.loops += 1;
            var it = traverse.Coedges.init(sheet, l);
            var n: usize = 0;
            while (it.next() catch return corrupt(diag)) |_| n += 1;
            if (n == 0) return corrupt(diag);
            counts.coedges += n;
        }
    }
    return counts;
}

/// The vertices of one swept edge: its ends at the bottom and at the top.
/// A side face's corners, and which passage of the profile through its two vertices the
/// face is at (`passageAt`): the edges swept from them are that passage's.
const Ends = struct {
    bottom_a: types.VertexIndex,
    bottom_b: types.VertexIndex,
    top_a: types.VertexIndex,
    top_b: types.VertexIndex,
    passage_a: u32,
    passage_b: u32,
};

/// The passage of the profile through the vertex coedge `c` leaves, as an edge copy
/// (`sew.EdgeSpec.copy`): the coedge's own number plus one. The side faces of `c` and of
/// the coedge before it meet there and share the edge swept from it; another passage
/// through the same vertex (two regions touching at a corner) is another edge.
fn passageAt(c: types.CoedgeIndex) u32 {
    return @backingInt(c) + 1;
}

/// A curve of the sheet in the new body under `map` (a move, a turn), as the edge from
/// `pa` to `pb` (already mapped) runs it: `t0 < t1` its range, `forward` whether the edge
/// runs from `t0` to `t1` (`pa` at `t0`). A line is the one through the mapped ends; a
/// circle, an ellipse and a free-form curve are the records mapped, over the sheet's edge's
/// own range (`copyCurve`).
///
/// `off` is how far each end of the range lies from where the edge starts and ends, `pa` and
/// `pb`: a line's record passes within the zone of its pieces' ends (`Builder.decideLines`), a
/// sheet's vertex stands within the tolerance of its curves, and one on the axis is put there.
/// What the vertex sweeps lies that far off the face the curve sweeps, and says so
/// (`sew.EdgeSpec.off`). A line nobody shares is through its ends, and says so whatever they
/// measure (`Builder.onLine`), as does a turned profile's line off the axis.
const Copied = struct {
    curve: geometry.CurveRef,
    t0: f64,
    t1: f64,
    forward: bool,
    off: [2]f64,

    fn of(g: anytype, curve: geometry.CurveRef, range: [2]f64, forward: bool, pa: Vec3, pb: Vec3) Copied {
        const c = g.curve(curve);
        const ends: [2]f64 = if (forward) range else .{ range[1], range[0] };
        return .{ .curve = curve, .t0 = range[0], .t1 = range[1], .forward = forward, .off = .{ vec.distance(c.eval(ends[0]), pa), vec.distance(c.eval(ends[1]), pb) } };
    }

    /// How far the edge itself lies off the faces it bounds: a line as far as its record passes
    /// its ends, any other curve not at all, the face being swept from it.
    fn own(self: Copied) f64 {
        return if (self.curve.kind == .line) @max(self.off[0], self.off[1]) else 0;
    }
};

/// The records of a sheet's circles and ellipses in the swept body, by copy (an extrusion's bottom and
/// top, a turn's splits) and by the sheet's own record: one copy of one is one record,
/// made where its first arc asks for it and nowhere looked up, and two copies are two,
/// however near (`copyCurve`). But a full turn's two copies are half a turn apart, where a
/// circle about a centre on the axis is itself again the other way round: one record
/// (`itselfAgain`), the sphere's one circle through its poles, whose two halves are the seams
/// of its two faces. A reader that needs a sphere's arc from rim to rim takes it of the sphere
/// (`overlap`'s `Generators.overPole`): two circles whose centre lies a part of the zone beside
/// the axis are two records.
const CopiedConics = struct {
    /// How many circles the sheet has, and how many circles and ellipses.
    circles: usize,
    count: usize,
    refs: []?geometry.CurveRef,
    /// For a full turn's two copies the size they are computed at, the sheet's and the axis's
    /// (`ProfileFrame.scale`); null for any others.
    full: ?f64,

    /// Where one copy's record of one is kept, null until its first arc asks, and the
    /// record that may be the same circle: a full turn's first copy's, for its second's.
    const Slot = struct { own: *?geometry.CurveRef, other: ?geometry.CurveRef, scale: f64 };

    fn init(allocator: std.mem.Allocator, sheet: *const Body, copies: usize, full: ?f64) Error!CopiedConics {
        const circles = sheet.geometry.circles.items.len;
        const count = circles + sheet.geometry.ellipses.items.len;
        const refs = try allocator.alloc(?geometry.CurveRef, copies * count);
        @memset(refs, null);
        return .{ .circles = circles, .count = count, .refs = refs, .full = full };
    }

    fn deinit(self: *CopiedConics, allocator: std.mem.Allocator) void {
        allocator.free(self.refs);
    }

    /// The slot of copy `k` of the sheet's `curve`, the copies before it asked first; none for
    /// a curve that is neither a circle nor an ellipse.
    fn at(self: CopiedConics, k: usize, curve: geometry.CurveRef) ?Slot {
        const index = switch (curve.kind) {
            .circle => curve.index,
            .ellipse => self.circles + curve.index,
            .line, .nurbs => return null,
        };
        return .{ .own = &self.refs[k * self.count + index], .other = if (self.full != null and k > 0) self.refs[index] else null, .scale = self.full orelse 0 };
    }
};

/// A straight generator from `pa` to `pb` (`Copied`): the line through them.
fn copyLine(b: *Builder, pa: Vec3, pb: Vec3) Error!Copied {
    const on = try b.onLine(pa, pb, curves.Line.through(pa, pb));
    return .{ .curve = on.curve, .t0 = on.t0, .t1 = on.t1, .forward = on.forward, .off = on.off };
}

/// A turned profile's line off the axis, from `pa` to `pb` (`Copied`): the line through its own
/// ends (`Builder.sweptLines`), and said so, whatever line it was given, so one given another's
/// is found.
pub fn turnedLine(b: *Builder, pa: Vec3, pb: Vec3) Error!Copied {
    var copied = try copyLine(b, pa, pb);
    copied.off = .{ 0, 0 };
    return copied;
}

/// The copy of `curve` over the sheet's edge's `range` under the rigid `map`, for the edge
/// from `pa` to `pb`, the ends mapped. A rigid map keeps a curve's parameter, so the range is
/// the sheet's, carried over: its two ends and how far it runs were decided where the sheet
/// was made (`sketch/boolean.zig`'s `arcSpecs`: an end is
/// where it was drawn, an arc across the seam two edges), as OCCT's sweep moves an edge with its
/// curve's range and asks neither again. Asked again, an arc starting at the seam read there
/// a rounding, or the zone the sheet let its vertex lie off, before it: at a whole turn less
/// that, its side's range past the turn by the arc's own length, and a D turned about z and
/// extruded was refused `uv_box_outside_domain` in one frame in three (find nd). How far it
/// runs, asked of the ends' angles, read an arc piece 2.5e-5 long on a radius of 2.5, a legal
/// edge, as the rest of its circle, an end within the parametric tolerance past the start
/// taken for the start (the audit of 2026-11-22).
///
/// A circle's copy is a record of its own (`copied`, `CopiedConics`), as OCCT's sweep moves
/// the curve itself, and no other copy's within the zone of it; only a full turn's two may be
/// one. An arc centred on the axis sweeps a sphere, on which every copy lies on one circle
/// about its centre, turned: looked up by the zone, the copies at a cap and at a place near a
/// half turn from it were one record, though their arcs are its two halves and meet only on
/// the axis. The far cap's arc
/// then lay up to the zone off its own angle, where its sphere's faces end: a ball of 10
/// zones turned 185 degrees enclosed 1.027 of its volume, open by a strip of the sphere, and
/// passed the checker, whose rules hold each part to the zone (find og). What arcs of one
/// circle are was the sheet's decision, asked nowhere again.
fn copyCurve(b: *Builder, copied: ?CopiedConics.Slot, curve: curves.Curve, range: [2]f64, map: *const Affine, pa: Vec3, pb: Vec3, same_sense: bool) Error!Copied {
    const g = &b.body.geometry;
    switch (curve) {
        .line => return copyLine(b, pa, pb),
        .circle => |c| {
            const slot = copied.?;
            const asked: curves.Circle = .{ .c = map.point(c.c), .x = map.vector(c.x), .y = map.vector(c.y), .r = c.r };
            if (slot.other) |other| if (itselfAgain(g.curve(other).circle, asked, slot.scale)) {
                const turn = otherWay(asked, g.curve(other).circle, range);
                const ends = cover.endsAtVertices(g.curve(other), turn, if (same_sense) .{ pb, pa } else .{ pa, pb });
                return .of(g, other, ends, !same_sense, pa, pb);
            };
            if (slot.own.* == null) slot.own.* = b.interner.ownCircle(b.allocator, g, asked) catch |e| return b.fail(e);
            const ends = cover.endsAtVertices(g.curve(slot.own.*.?), geometry.inTurn(range[0], range[1]), if (same_sense) .{ pa, pb } else .{ pb, pa });
            return .of(g, slot.own.*.?, ends, same_sense, pa, pb);
        },
        .ellipse => |e| {
            // One record for all its edges, as a circle's: the vertex it was split at is smooth
            const slot = copied.?;
            if (slot.own.* == null) slot.own.* = g.addEllipse(b.allocator, .{ .c = map.point(e.c), .x = map.vector(e.x), .y = map.vector(e.y), .a = e.a, .b = e.b }) catch |err| return b.fail(err);
            const ref = slot.own.*.?;
            const ends = cover.endsAtVertices(g.curve(ref), geometry.inTurn(range[0], range[1]), if (same_sense) .{ pa, pb } else .{ pb, pa });
            return .of(g, ref, ends, same_sense, pa, pb);
        },
        .nurbs => |n| {
            // The control points under the map, the knots as they are
            const points = try b.allocator.alloc(vec.Vec4, n.points.len);
            defer b.allocator.free(points);
            for (n.points, points) |q, *mapped| mapped.* = vec.weighted(map.point(vec.project4(q)), q[3]);
            const ends = cover.splineEndsAtVertices(.{ .degree = n.degree, .knots = n.knots, .points = points }, points, range, if (same_sense) .{ pa, pb } else .{ pb, pa });
            const ref = g.addNurbsCurve(b.allocator, .{ .degree = n.degree, .knots = n.knots, .points = points }) catch |e| return b.fail(e);
            return .of(g, ref, ends, same_sense, pa, pb);
        },
    }
}

/// Whether `asked`, circle `kept` turned half a turn about an axis in its plane, is the same
/// circle the other way round, to rounding at `scale`: its centre is on the axis. By the zone,
/// a circle whose centre stood 0.4 zones off it was one with its copy 0.8 zones away, and the
/// copy's arc ended that far off its vertices.
fn itselfAgain(kept: curves.Circle, asked: curves.Circle, scale: f64) bool {
    return vec.distance(kept.c, asked.c) <= canonical.roundingAt(scale);
}

/// `range` of circle `asked` as `kept`, the same circle the other way round, runs it: the
/// angle of `asked`'s start on it carries the range over, in the turn that holds it. Taken
/// `asked`'s way there, no full ball was made (the audit of curved edges, 2026-12-11).
fn otherWay(asked: curves.Circle, kept: curves.Circle, range: [2]f64) [2]f64 {
    const start = trig.atan2(vec.dot(asked.x, kept.y), vec.dot(asked.x, kept.x));
    return geometry.inTurn(start - range[1], start - range[0]);
}

/// How far across an arc's own normal `z` it is swept along `direction` where that is within
/// the zone, and the arc's side a cylinder about the normal, its far rim beside it by so much and
/// saying so (`sew.EdgeSpec.off`); null where the side is the extrusion's own surface. At the zone
/// to rounding refused (`at_tolerance`, D27). By the angular tolerance alone, 1e-4 of the height,
/// a disc swept 1 up and 1.5 zones across was refused `gap_too_large`, and one swept part of the
/// zone across had a rim off its face that nothing said.
fn leanOf(z: Vec3, direction: Vec3, d_hat: Vec3, tol: Tolerance, diag: *Diagnostics) Error!?f64 {
    if (vec.length(vec.cross(d_hat, z)) > tol.angle) return null;
    const lean = vec.length(vec.cross(direction, z));
    return switch (canonical.verdict(&.{canonical.Comparison.distance(lean, tol.zone, vec.length(direction))})) {
        .same => lean,
        .apart => null,
        .at_tolerance => |c| diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .{ .kind = .argument }, .label = "how far an arc is swept across its own normal, the zone to rounding: a cylinder's side or an oblique one, either could be computed", .measured = c.measured, .threshold = c.limit }),
    };
}

/// The face swept by one edge: a plane for a line, a cylinder for an arc swept along its
/// normal (`leanOf`), a linear-extrusion surface for any other curve; its loop counter-clockwise
/// about the way out, the traversal's tangent turned about the sheet's normal `n_sheet`. The four
/// edges go to `edges`.
fn sideFace(b: *Builder, sides: *Sides, record: geometry.CurveRef, curve: curves.Curve, low: Copied, high: Copied, ends: Ends, pa: Vec3, pb: Vec3, direction: Vec3, d_hat: Vec3, n_sheet: Vec3, edges: *[4]sew.EdgeSpec) Error!sew.FaceSpec {
    const g = &b.body.geometry;
    const up_a = try copyLine(b, pa, vec.add(pa, direction));
    const up_b = try copyLine(b, pb, vec.add(pb, direction));
    const la = g.curve(up_a.curve).line;
    const lb = g.curve(up_b.curve).line;
    // The natural order: along the bottom, up at b, back along the top, down at a
    edges.* = .{
        .{ .start = ends.bottom_a, .end = ends.bottom_b, .curve = low.curve, .t0 = low.t0, .t1 = low.t1, .forward = low.forward, .off = low.own() },
        .{ .start = ends.bottom_b, .end = ends.top_b, .curve = up_b.curve, .t0 = up_b.t0, .t1 = up_b.t1, .forward = up_b.forward, .copy = ends.passage_b, .off = low.off[1] + up_b.own() },
        .{ .start = ends.top_b, .end = ends.top_a, .curve = high.curve, .t0 = high.t0, .t1 = high.t1, .forward = !high.forward, .off = high.own() },
        .{ .start = ends.top_a, .end = ends.bottom_a, .curve = up_a.curve, .t0 = up_a.t0, .t1 = up_a.t1, .forward = !up_a.forward, .copy = ends.passage_a, .off = low.off[0] + up_a.own() },
    };
    switch (curve) {
        .line => {
            // The plane through the edge and the direction, which holds the edge and its
            // swept copy, facing out (`sideFrame`: the plane through
            // the edge and the sheet's normal held the copy only when the sweep ran along
            // that normal, and a square swept along (0, 3, 3) had its sides 3 off their
            // top edges): v runs along the direction's part across the edge, so the loop
            // is counter-clockwise when the sweep rises
            const frame = sideFrame(pa, pb, d_hat, n_sheet) orelse return b.diag.fail(error.Degenerate, .{ .code = .edge_too_short, .label = "a side swept along its own edge" });
            const corners = sideCorners(pa, pb, direction);
            const facing = try b.facingPlane(frame, &corners);
            const plane = g.surface(facing.surface).plane;
            var box = geometry.Box2.empty;
            for (corners) |p| box.grow(plane.project(p));
            if (vec.dot(direction, frame.y) < 0) reverseLoop(edges);
            return .{ .surface = facing.surface, .same_sense = facing.same_sense, .loops = &.{}, .uv_box = box, .off = facing.off };
        },
        .circle, .ellipse, .nurbs => {},
    }
    // A cylinder when an arc is swept along its own normal; the extrusion surface else.
    // Both have u the curve's parameter and v a distance along `z`
    var surface: geometry.SurfaceRef = undefined;
    var z: Vec3 = undefined;
    const leaning = if (curve == .circle) try leanOf(curve.circle.normal(), direction, d_hat, b.body.tol, b.diag) else null;
    if (leaning) |lean| {
        const c = curve.circle;
        for (edges[1..]) |*e| e.off += lean;
        z = c.normal();
        surface = try sides.ofArc(b, record, .{ .cylinder = .{ .frame = Frame.init(c.c, c.x, z), .r = c.r } });
    } else {
        z = d_hat;
        surface = b.interner.extrusion(b.allocator, g, low.curve, d_hat) catch |e| return b.fail(e);
    }
    const v_top = vec.dot(direction, z);
    const u_a = if (low.forward) low.t0 else low.t1;
    const u_b = if (low.forward) low.t1 else low.t0;
    edges[0].pcurve = try b.pcurveLine(.{ 0, 0 }, .{ 1, 0 });
    edges[1].pcurve = try verticalPcurve(b, lb, pb, u_b, z);
    edges[2].pcurve = try b.pcurveLine(.{ 0, v_top }, .{ 1, 0 });
    edges[3].pcurve = try verticalPcurve(b, la, pa, u_a, z);
    const box = geometry.Box2{ .min = .{ low.t0, @min(0, v_top) }, .max = .{ low.t1, @max(0, v_top) } };
    // The surface's normal is the curve's tangent across `z`, and the way out the traversal's
    // across the sheet's normal: on one side of each other wherever they are read, so read nowhere
    // (at the middle, a spline with a cusp there had no tangent, and was refused, find qo). The
    // loop is counter-clockwise in UV when it goes the surface's way
    const same_sense = low.forward == (vec.dot(z, n_sheet) > 0);
    const ccw_in_uv = (u_b > u_a) == (v_top > 0);
    if (ccw_in_uv != same_sense) reverseLoop(edges);
    return .{ .surface = surface, .same_sense = same_sense, .loops = &.{}, .uv_box = box };
}

/// The pcurve of a vertical edge on a surface whose v is the distance along `z` from the
/// sheet: `v(t) = (t − t_p)·(d · z)` for the line's parameter t, `t_p` at `p`.
/// The frame of the plane a straight edge from `pa` to `pb` sweeps along `d_hat`: through
/// the edge and the direction, facing out (the edge turned about the sheet's normal
/// `n_sheet`); null where the edge runs along the direction.
fn sideFrame(pa: Vec3, pb: Vec3, d_hat: Vec3, n_sheet: Vec3) ?Frame {
    const tangent = vec.normalized(vec.sub(pb, pa)).?;
    const across = vec.normalized(vec.cross(tangent, d_hat)) orelse return null;
    const normal = if (vec.dot(across, vec.cross(tangent, n_sheet)) > 0) across else vec.neg(across);
    return Frame.init(pa, tangent, normal);
}

/// The corners of the side a straight edge from `pa` to `pb` sweeps along `direction`.
fn sideCorners(pa: Vec3, pb: Vec3, direction: Vec3) [4]Vec3 {
    return .{ pa, pb, vec.add(pa, direction), vec.add(pb, direction) };
}

fn verticalPcurve(b: *Builder, line: curves.Line, p: Vec3, u: f64, z: Vec3) Error!geometry.PCurveRef {
    const k = vec.dot(line.d, z);
    const tp = line.project(p);
    return b.pcurveLine(.{ u, -k * tp }, .{ 0, k });
}

/// Grows a plane's UV box by the box of a curve over a range.
fn growByCurve(box: *geometry.Box2, plane: surfaces.Plane, curve: curves.Curve, t0: f64, t1: f64) void {
    const b3 = curve.bounds(t0, t1);
    for ([_]f64{ b3.min[0], b3.max[0] }) |x| for ([_]f64{ b3.min[1], b3.max[1] }) |y| for ([_]f64{ b3.min[2], b3.max[2] }) |z| box.grow(plane.project(.{ x, y, z }));
}

/// Reverses a loop: the edges in the other order, each the other way.
fn reverseLoop(edges: []sew.EdgeSpec) void {
    std.mem.reverse(sew.EdgeSpec, edges);
    for (edges) |*e| {
        std.mem.swap(types.VertexIndex, &e.start, &e.end);
        e.forward = !e.forward;
    }
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the profile");
}
