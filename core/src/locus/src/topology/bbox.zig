//! Bounding boxes (docs/architecture.md §7.6): a face's from its edges' curve bounds over
//! their ranges and its vertices' points, and, when the surface is curved, its surface's
//! bounds over its UV box (a plane's UV box is a rectangle about a face of any outline, so
//! a flat face is bounded by its edges and vertices alone); a body's from its faces'. Exact
//! for the analytic kinds (circle and ellipse extremes, a sphere's and torus's interior
//! extremes), conservative (control points) for NURBS.

const std = @import("std");
const geometry = @import("../geometry/types.zig");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const traverse = @import("traverse.zig");
const Body = body_mod.Body;
const Box3 = geometry.Box3;

pub const Error = traverse.Error;

/// The box of a face: its edges' bounds and its vertices' points, and its surface's over
/// its UV box when it has one. A vertex lies off its edges' curves by up to its own gap
/// (`Vertex.gap`), where a boolean welded it, and the decisions read a face through its
/// vertices (D28):
/// a box of the curves alone left them out, and a plate's top whose edge the union bent
/// down through another solid's corners 1.5e-5 under it, its curve still the plate's,
/// was passed by the section 9.9e-6 under those corners, which lay on the plane, and the
/// bound it gave along them was lost, the outline open by 0.62 (the locus_solids
/// session's find kn on f1dd6bda), as OCCT's boxes take in their vertices' and edges'
/// tolerances (`BRepBndLib::Add`). The index grows these by the vertices' gaps and the
/// reach its rules read a face within (`index.readBox`, the audit of 2026-12-04's A2).
pub fn faceBounds(body: *const Body, f: types.FaceIndex) Error!Box3 {
    var box = Box3.empty;
    var loops = traverse.Loops.init(body, f);
    while (try loops.next()) |l| {
        var coedges = traverse.Coedges.init(body, l);
        while (try coedges.next()) |c| {
            const e = body.edge(body.coedge(c).edge);
            box = Box3.merge(box, body.geometry.curve(e.curve).bounds(e.t0, e.t1));
            box.grow(body.point(body.coedgeStart(c)));
        }
        if (body.loop(l).vertex != .none) box.grow(body.point(body.loop(l).vertex));
    }
    // A flat face reaches no further than its edges; a curved one has interior extremes
    // (a sphere's equator, a cylinder's side), found over its UV box
    const face = body.face(f);
    if (face.surface.kind != .plane and !face.uv_box.isEmpty()) box = Box3.merge(box, body.geometry.surface(face.surface).bounds(face.uv_box));
    return box;
}

/// The box of every face of the body; empty for the empty body.
pub fn bodyBounds(body: *const Body) Error!Box3 {
    var box = Box3.empty;
    var shells = traverse.Shells.init(body);
    while (try shells.next()) |s| {
        var faces = traverse.Faces.init(body, s);
        while (try faces.next()) |f| box = Box3.merge(box, try faceBounds(body, f));
    }
    return box;
}
