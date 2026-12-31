//! A body under an affine map (docs/architecture.md §5.1, the transforms item of M0): a new
//! body with the same topology and the geometry mapped by geometry/transform.zig. A rigid
//! move, a uniform scale or a mirror maps every kind exactly; a mirror turns the surface
//! frames' handedness, so every parameter and pcurve stays as it was, and flips each
//! face's `same_sense` and reverses each loop, so the outward normals and the "face to the
//! left" rule hold on the mirror image. Edge ranges and pcurves scale where a line's or an
//! extrusion's length parameter does, and where a swept kind's generator's does (each
//! surface's factors `geo_transform.surface`'s). Under a general map (a non-uniform scale, a shear) a
//! body whose faces are all planes maps exactly, a mirrored one too: a plane's rebuilt
//! frame turns with the map as a similarity's does (`geo_transform.surface`), so the one
//! flip for a negative determinant (`Shape.mirrors`) holds; a curved face is
//! `error.NotRepresentable`.
//!
//! A map is a similarity as given when its matrix is one to rounding, and is taken for the
//! similarity nearest it when that moves no point of the body by more than the zone (a
//! matrix typed to a few digits; `geo_transform.nearSimilarity`): the body's frames are
//! then orthonormal, where a matrix 9e-6 off once passed as it was and left a cylinder's
//! frame that far from square (audit of 2026-11-22). Past that the map is a general one.
//!
//! A similarity scales the body's tolerance with it (`Tolerance.scaled`, as OCCT's
//! BRepTools_TrsfModification does), so every relation the body held, a gap, a vertex on
//! an edge or a face within the intersection tolerance, holds at the scale: a union
//! holding a box's bottom outline 1.5e-5 off another's top with no gap, scaled by 2, had it
//! 3e-5 off against an unscaled 2e-5 (audit of 2026-11-22). A general map keeps the
//! tolerance and changes distances unevenly, so its result is a made solid like any other
//! (`overlap.refuseMade`: faces brought within the tolerance of each other, refused below
//! the feature size), or a sheet the overlay could not have made (edges within the zone
//! of each other, refused alike; `sketch/overlap.check`).
//!
//! A similarity keeps every relation the body held, but the map rewrites its coordinates
//! and re-measures every gap where it left them, with D27's band at the size there
//! (`cover.coverBody`): a gap so grown reaches farther than it did when the body's
//! relations were decided, and D27's band is the rounding only because every reach is
//! fixed before the decisions that use it. Where a gap grew, the moved solid takes the
//! rules of a made solid wherever its features come nearer than its minimum feature size
//! (`overlap.refuseNear`): faces the grown reach brings onto each other are refused below
//! the feature size, as the boolean refuses them on its result; a relation the rules read
//! at the tolerance to rounding is left to whatever reads the body, which refuses it
//! `at_tolerance` (D27's reading of a body). A difference's narrow face, its far corner
//! 1.7e-13 past its reach of a wall's side in place, lay on that side moved 3e5 out, its
//! gap grown by the band there, 4.3e-9 (the locus session on 2726b34e, ia). OCCT moves a
//! shape by a location and grows no tolerance for it; where its tolerances grow, the
//! interferences they make are its self-interference check's (`BOPAlgo_CheckerSI`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const canonical = @import("../geometry/canonical.zig");
const mat = @import("../math/mat.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const geo_transform = @import("../geometry/transform.zig");
const geometry_arena = @import("../geometry/arena.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const check = @import("../topology/check.zig");
const overlap = @import("../query/overlap.zig");
const sketch_overlap = @import("../sketch/overlap.zig");
const trace = @import("../io/trace.zig");
const cover = @import("../topology/cover.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const FaceIndex = @import("../query/index.zig").FaceIndex;
const Body = body_mod.Body;
const Affine = mat.Affine;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// A surface record's parameter factors under the map, `geo_transform.Surface`'s, for the
/// pcurves and UV boxes on it; a plane's axes rebuilt under a general map, its box anew.
const Scale = struct { u: f64, v: f64, reparameterized: bool };

/// `body` under `affine`, in `allocator`'s memory; the input is untouched.
pub fn transform(allocator: std.mem.Allocator, body: *const Body, input: *const Affine, options: diagnostics.Options, diag: *Diagnostics) Error!Body {
    for (input.linear) |v| try diagnostics.input.finite(diag, "the matrix", v);
    for (input.translation) |v| try diagnostics.input.finite(diag, "the matrix", v);
    try options.checkCancel();
    try trace.arguments(allocator, &options, "transform", .{ .linear = input.linear, .translation = input.translation });
    const tol = options.tolerance orelse body.tol;
    // A similarity to rounding as given; one within the tolerance over the body's reach
    // (a matrix typed to a few digits) as the similarity nearest it, which moves no point
    // of the body by more than the zone; anything further off the stretch or shear it is
    const given = geo_transform.classify(input);
    if (given == .singular) return diag.fail(error.InvalidInput, .{ .code = .not_positive, .label = "the matrix's determinant", .measured = input.determinant() });
    const snapped: ?Affine = if (given == .general) geo_transform.nearSimilarity(input, tol, reachOf(body)) else null;
    const affine: *const Affine = if (snapped) |*near| near else input;
    const shape = if (snapped != null) geo_transform.classify(affine) else given;

    var out = body.clone(allocator) catch |e| return mapError(diag, e);
    errdefer out.deinit();
    const g = &out.geometry;
    if (shape == .similarity) out.tol = body.tol.scaled(shape.similarity.scale);

    // Points, with the gaps scaled by a similarity's factor
    const factor: f64 = switch (shape) {
        .similarity => |s| s.scale,
        else => 1.0,
    };
    for (g.points.items) |*p| p.* = affine.point(p.*);
    // What a point was computed at by the most the map stretches it, a similarity its factor
    const most = if (shape == .similarity) factor else affine.largestStretch();
    for (out.vertices.items) |*v| {
        v.gap *= factor;
        v.computed_at *= most;
    }
    for (out.edges.items) |*e| {
        e.gap *= factor;
        e.off_face *= factor;
    }

    // Curves: each record once, the lines' parameter factors kept for their edges
    const line_scale = try allocator.alloc(f64, g.lines.items.len);
    defer allocator.free(line_scale);
    for (g.lines.items, line_scale) |*l, *ls| {
        var t = geo_transform.curve(allocator, .{ .line = l.* }, 0, 1, affine, shape) catch |e| return mapError(diag, e);
        defer t.deinit(allocator);
        l.* = t.curve.line;
        ls.* = t.t_scale;
    }
    for (g.circles.items, 0..) |*c, i| {
        if (shape != .similarity) return notRepresentable(diag, .curve, i);
        var t = geo_transform.curve(allocator, .{ .circle = c.* }, 0, 1, affine, shape) catch |e| return mapError(diag, e);
        defer t.deinit(allocator);
        c.* = t.curve.circle;
    }
    for (g.ellipses.items, 0..) |*c, i| {
        if (shape != .similarity) return notRepresentable(diag, .curve, i);
        var t = geo_transform.curve(allocator, .{ .ellipse = c.* }, 0, 1, affine, shape) catch |e| return mapError(diag, e);
        defer t.deinit(allocator);
        c.* = t.curve.ellipse;
    }
    for (g.nurbs_curves.items) |rec| {
        for (g.point4_pool.items[rec.points.start .. rec.points.start + rec.points.len]) |*q| q.* = vec.weighted(affine.point(vec.project4(q.*)), q[3]);
    }
    for (g.nurbs_surfaces.items) |rec| {
        for (g.point4_pool.items[rec.points.start .. rec.points.start + rec.points.len]) |*q| q.* = vec.weighted(affine.point(vec.project4(q.*)), q[3]);
    }
    // Surfaces: each record once by `geo_transform.surface`, with its parameters' factors
    // for the pcurves and boxes on it: one rule, so a revolution's v and an extrusion's u,
    // their line generator's parameter, scale as `geo_transform` scales them (a scaled
    // revolution of a line once kept its v, its pcurves 10 off its edges, refused)
    var scales: std.EnumArray(geometry.SurfaceKind, []Scale) = .initFill(&.{});
    defer for (scales.values) |list| allocator.free(list);
    for (std.enums.values(geometry.SurfaceKind)) |kind| {
        const list = try allocator.alloc(Scale, g.surfacesOfKind(kind));
        scales.set(kind, list);
        for (list, 0..) |*scale, i| scale.* = try mapSurface(allocator, body, g, geometry.SurfaceRef.of(kind, i), affine, shape, diag);
    }

    // Edge ranges on lines scale with the line's parameter
    for (out.edges.items) |*e| {
        if (e.flags.tombstone or e.curve.kind != .line) continue;
        const ls = line_scale[e.curve.index];
        e.t0 *= ls;
        e.t1 *= ls;
    }
    // A stretch multiplies what its edges' ends miss their vertices by, the rounding of every
    // place the body was at: a tetrahedron moved 1e6 out and back, then stretched 1000 one way,
    // missed by 2.2e-7 and was refused `vertex_off_curve`. They are read where they are now
    if (shape == .general) for (out.edges.items) |*e| {
        if (e.flags.tombstone or e.flags.degenerate or e.curve.kind != .nurbs) continue;
        const rec = g.nurbs_curves.items[e.curve.index];
        const points = g.point4_pool.items[rec.points.start..][0..rec.points.len];
        e.t0, e.t1 = cover.splineEndsAtVertices(g.curve(e.curve).nurbs, points, .{ e.t0, e.t1 }, .{ out.point(e.start), out.point(e.end) });
    };
    // After every spline has its ends, which two edges of one record may each have moved
    if (shape == .general) for (out.edges.items) |*e| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        e.t0, e.t1 = cover.endsAtVertices(g.curve(e.curve), .{ e.t0, e.t1 }, .{ out.point(e.start), out.point(e.end) });
    };
    // Off its faces over the range the edge has now
    if (shape == .general) try stretchRecords(body, &out, affine, line_scale);
    // Pcurves: by their surface's factors (`Scale`) and their edge's line's; a pcurve record
    // serves one scaling
    const pcurve_scaled = try allocator.alloc(bool, g.lines2.items.len);
    defer allocator.free(pcurve_scaled);
    @memset(pcurve_scaled, false);
    for (out.coedges.items) |c| {
        if (c.tombstone or c.pcurve.isNone()) continue;
        const face = out.face(out.loop(c.loop).face);
        const scale = scales.get(face.surface.kind)[face.surface.index];
        const edge_scale: f64 = if (out.edge(c.edge).curve.kind == .line) line_scale[out.edge(c.edge).curve.index] else 1.0;
        if (scale.u == 1.0 and scale.v == 1.0 and edge_scale == 1.0) continue;
        switch (c.pcurve.kind) {
            .line2 => {
                if (pcurve_scaled[c.pcurve.index]) continue;
                pcurve_scaled[c.pcurve.index] = true;
                const l = &g.lines2.items[c.pcurve.index];
                // pcurve'(t') = S · pcurve(t' / edge_scale)
                l.o = .{ l.o[0] * scale.u, l.o[1] * scale.v };
                l.d = .{ l.d[0] * scale.u / edge_scale, l.d[1] * scale.v / edge_scale };
            },
            .circle2, .nurbs2 => return notRepresentable(diag, .coedge, 0),
        }
    }
    // UV boxes: by the same factors; a plane's rebuilt axes, its box anew
    for (out.faces.items, 0..) |*f, fi| {
        if (f.flags.tombstone or f.uv_box.isEmpty()) continue;
        const scale = scales.get(f.surface.kind)[f.surface.index];
        if (scale.reparameterized) {
            f.uv_box = try planeBox(&out, types.FaceIndex.of(fi));
        } else {
            f.uv_box.min = .{ f.uv_box.min[0] * scale.u, f.uv_box.min[1] * scale.v };
            f.uv_box.max = .{ f.uv_box.max[0] * scale.u, f.uv_box.max[1] * scale.v };
        }
    }

    // A mirror: outward normals flip with the handedness, so the senses do, and the loops
    // run the other way to keep the face on the left; every frame turned with the map
    // (`geo_transform.surface`), whatever its shape
    if (shape.mirrors()) try mirrorTopology(&out);
    // Every gap re-measured where the map left the edges and vertices, with D27's band at
    // the size they are at now: set at the old size, a band does not cover the rounding
    // far out (`cover.coverBody`)
    try cover.coverBody(&out, if (shape == .similarity) .{ .moved = .{ .from = body, .factor = factor } } else .declared, diag);
    try trace.phase(allocator, &options, &out, "transform", "mapped");

    var report = check.run(allocator, &out, if (out.kind == .sheet) .global else .geometric) catch return error.OutOfMemory;
    defer report.deinit(allocator);
    if (report.refusal()) |f| return diag.fail(report.refusedAs(f), f);
    if (shape == .general) {
        try refuseStretched(allocator, &out, options, diag);
    } else if (out.kind == .solid and reachGrew(body, &out, factor)) {
        try refuseMovedNear(allocator, &out, options, diag);
    }
    try trace.phase(allocator, &options, &out, "transform", "checked");
    return out;
}

/// Each edge's record of how far it lies off its faces (`Edge.off_face`) under a map that is no
/// similarity: how far it lay before, no more than recorded and the rounding, times what the
/// map does to it, a plane's heights by the stretch across the plane, a distance from another
/// surface by no more than the most the map stretches anything. Measured, not the record alone
/// multiplied: a distance within the rounding has no record, and the stretch, which leaves the
/// tolerance as it is, takes it past.
///
/// Over the range the edge has under the map: its ends are put at its vertices' feet anew
/// (`cover.endsAtVertices`), which a stretch moves along the line where a vertex is off it, and
/// where the line leans on the face it is farther off there. By the old range alone a box less a
/// wall, sound, was refused stretched by half as much again, 1.656e-4 off by the checker and
/// 1.618e-4 by the record (`edge_off_surface`; find qm). `line_scale`: each line's parameter's
/// factor under the map.
fn stretchRecords(body: *const Body, out: *Body, affine: *const Affine, line_scale: []const f64) Error!void {
    const normals = affine.normalMatrix() orelse return;
    const lengths = affine.columnLengths();
    const most = vec.length(lengths);
    const rounding = check.offUnrecorded(body.tol);
    for (body.edges.items, out.edges.items, 0..) |was, *e, i| {
        if (was.flags.tombstone) continue;
        e.off_face = 0;
        for (traverse.coedgesOfEdge(body, .of(i))) |c| {
            if (c == .none) continue;
            const surface = body.geometry.surface(body.face(body.loop(body.coedge(c).loop).face).surface);
            const stretch = if (surface == .plane) 1 / vec.length(mat.apply3(&normals, surface.plane.frame.z)) else most;
            const off = check.offFace(body, c);
            // How much farther off it is where its ends went, on its own curve: no more of it is
            // recorded than that past what the record allowed
            const curve = body.geometry.curve(was.curve);
            const scale: f64 = if (was.curve.kind == .line) line_scale[was.curve.index] else 1;
            var past: f64 = 0;
            for ([_]f64{ e.t0 / scale, e.t1 / scale }) |t| past = @max(past, distanceOff(surface, curve.eval(t), body.tol) - off);
            e.off_face = @max(e.off_face, stretch * (@min(off, was.off_face + rounding) + past));
        }
    }
}

/// How far `p` lies off `surface`.
fn distanceOff(surface: surfaces.Surface, p: vec.Vec3, tol: Tolerance) f64 {
    if (surface == .plane) return @abs(surface.plane.height(p));
    const uv = surface.project(p, canonical.largestBand(tol), geometry.PROJECT_STEPS);
    return vec.distance(surface.eval(uv[0], uv[1]), p);
}

/// How far from the origin the body's points reach: what a change of the matrix moves them
/// in proportion to.
fn reachOf(body: *const Body) f64 {
    var reach: f64 = 0;
    for (body.vertices.items) |v| {
        if (v.tombstone) continue;
        reach = @max(reach, vec.length(body.geometry.point(v.point)));
    }
    return reach;
}

/// A body under a general map, which kept its tolerance and changed its distances unevenly:
/// a solid through the rules of a made solid, a sheet through the overlay's own rule (its
/// edges past the zone of each other), each refused below the feature size where the map
/// brought features too near (a tetrahedron 5e-5 high squashed to 1.5e-5, its sides in its
/// base's plane; a slit 3e-5 across squashed to 7.5e-6).
fn refuseStretched(allocator: std.mem.Allocator, out: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    var held = options;
    held.tolerance = out.tol;
    if (out.kind == .solid) {
        _ = try overlap.refuseMade(allocator, out, "faces of the stretched solid, within its features nearer than the minimum feature size,", held, diag);
        return;
    }
    var scratch = Diagnostics.init(allocator);
    defer scratch.deinit();
    sketch_overlap.check(allocator, out, &scratch) catch |e| switch (e) {
        error.NotValid => return diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = scratch.first().?.entity, .label = "edges of the stretched sheet, within the zone of each other,", .measured = scratch.first().?.measured, .threshold = out.tol.zone }),
        else => {
            for (scratch.findings.items) |f| try diag.add(f);
            return e;
        },
    };
}

/// Whether a gap of `out`, `body` under a similarity by `factor`, grew past the input's
/// scaled when the map re-measured it (`cover.coverBody`): a vertex's, or an edge's.
fn reachGrew(body: *const Body, out: *const Body, factor: f64) bool {
    for (body.vertices.items, out.vertices.items) |v, w| {
        if (!v.tombstone and w.gap > v.gap * factor) return true;
    }
    for (body.edges.items, out.edges.items) |e, w| {
        if (!e.flags.tombstone and w.gap > e.gap * factor) return true;
    }
    return false;
}

/// A solid under a similarity whose gaps grew where the map left it (`reachGrew`): the
/// rules of a made solid where its features come nearer than its minimum feature size
/// (`overlap.refuseNear`), what they find refused below the feature size. A relation they
/// read at the tolerance to rounding is the reader's to refuse, `at_tolerance`, as it is
/// of a body moved without a gap grown (D27's reading of a body: a union's faces the
/// tolerance apart to rounding moved 3e5 out, made and refused by the rules, finds dt, dy,
/// dr). Its pinches and touching solids are the input's: the map keeps the topology and
/// every curve's kind.
fn refuseMovedNear(allocator: std.mem.Allocator, out: *const Body, options: diagnostics.Options, diag: *Diagnostics) Error!void {
    var held = options;
    held.tolerance = out.tol;
    var index = try FaceIndex.build(allocator, out, diag);
    defer index.deinit(allocator);
    var scratch = Diagnostics.init(allocator);
    defer scratch.deinit();
    _ = overlap.refuseNear(allocator, out, &index, "faces of the moved solid, within its features nearer than the minimum feature size,", held, &scratch) catch |e| {
        if (scratch.first()) |found| if (found.code == .at_tolerance) return;
        for (scratch.findings.items) |f| try diag.add(f);
        return e;
    };
}

/// The UV box of a planar face from its loops' points, after the plane got new axes.
fn planeBox(body: *const Body, f: types.FaceIndex) Error!geometry.Box2 {
    const plane = body.geometry.planes.items[body.face(f).surface.index];
    var box = geometry.Box2.empty;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return error.NotValid) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return error.NotValid) |c| box.grow(plane.project(body.point(body.coedgeStart(c))));
    }
    return box;
}

fn mirrorTopology(out: *Body) Error!void {
    for (out.faces.items) |*f| {
        if (!f.flags.tombstone) f.same_sense = !f.same_sense;
    }
    for (out.coedges.items) |*c| {
        if (c.tombstone) continue;
        std.mem.swap(types.CoedgeIndex, &c.next, &c.prev);
        c.same_sense = !c.same_sense;
    }
    // A vertex's coedge left it; reversed, its partner does
    for (out.vertices.items, 0..) |*v, i| {
        if (v.tombstone or v.coedge == .none) continue;
        const partner = out.coedge(v.coedge).partner;
        if (partner != .none) {
            v.coedge = partner;
        } else {
            // A sheet's boundary: the coedge that now leaves the vertex is the one that
            // followed the old one in its loop, which ended... search the loop
            var it = traverse.Coedges.init(out, out.coedge(v.coedge).loop);
            while (it.next() catch return error.NotValid) |c| {
                if (out.coedgeStart(c) == types.VertexIndex.of(i)) {
                    v.coedge = c;
                    break;
                }
            }
        }
    }
}

/// Surface record `ref` of `body` under the map, written to `g` (`out`'s arena, whose
/// curves, a swept kind's generator among them, and NURBS control points are mapped
/// already), and its parameters' factors.
fn mapSurface(allocator: std.mem.Allocator, body: *const Body, g: *geometry_arena.Geometry, ref: geometry.SurfaceRef, affine: *const Affine, shape: geo_transform.Shape, diag: *Diagnostics) Error!Scale {
    var t = geo_transform.surface(allocator, body.geometry.surface(ref), geometry.Box2.empty, affine, shape) catch |e| return switch (e) {
        error.NotRepresentable => notRepresentable(diag, .surface, ref.index),
        error.OutOfMemory => error.OutOfMemory,
    };
    defer t.deinit(allocator);
    const i = ref.index;
    switch (t.surface) {
        .plane => |p| g.planes.items[i] = p,
        .cylinder => |c| g.cylinders.items[i] = c,
        .cone => |c| g.cones.items[i] = c,
        .sphere => |sp| g.spheres.items[i] = sp,
        .torus => |tor| g.tori.items[i] = tor,
        .extrusion => |e| g.extrusions.items[i].d = e.d,
        .revolution => |r| g.revolutions.items[i].frame = r.frame,
        .nurbs => {},
    }
    return .{ .u = t.u_scale, .v = t.v_scale, .reparameterized = t.reparameterized };
}

fn notRepresentable(diag: *Diagnostics, kind: diagnostics.EntityKind, index: usize) Error {
    return diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .entity = .of(kind, index), .label = "a curved kind under a non-uniform scale", .threshold = 0 });
}

fn mapError(diag: *Diagnostics, err: (body_mod.Error || geo_transform.Error)) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooMany => diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "entities" }),
        error.NotRepresentable => diag.fail(error.NotRepresentable, .{ .code = .not_implemented, .label = "a curved kind under a non-uniform scale" }),
    };
}
