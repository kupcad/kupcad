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
const check = @import("check.zig");
const incidence = @import("../geometry/incidence.zig");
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
/// tolerances (`BRepBndLib::Add`). The queries' index and the boolean's paves grow these
/// by the vertices' gaps, how far the face's surface may lie off its edges and the reach
/// their rules read a face within (`Held`; `index.readBox`, the audit of 2026-12-04's A2;
/// `pave.Filler.buildTrees`, the audit of 2026-12-18's A1).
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

/// Edge `e`'s box: its curve's bounds over its range, its vertices' points, and for a
/// straight edge its line between their feet (`incidence.lineRange`), so every reading of a
/// point against the edge lies in it: the curve over its range (`in_face.edgeDistance`),
/// the segment between the vertices and the line between their feet, the paves' two
/// (`incidence.Decider.onEdgeOrLine`). A curve's end lies off its vertex within the
/// tolerance and the gaps (the checker's `vertex_off_curve`), so a foot can lie past the
/// curve's range: a box of the range and the vertices alone missed what the line between
/// the feet holds by up to the tolerance and twice the gaps (find kz's review, 2026-12-22).
/// The one box of a single edge, for the trees that pair a point with edges
/// (`face_edges.FaceEdges`, `overlap.nearest`). A degenerate edge's range is a point.
pub fn edgeBounds(body: *const Body, e: types.EdgeIndex) Box3 {
    const edge = body.edge(e);
    const curve = body.geometry.curve(edge.curve);
    const start = body.point(edge.start);
    const end = body.point(edge.end);
    var box = curve.bounds(edge.t0, edge.t1);
    box.grow(start);
    box.grow(end);
    if (curve == .line) {
        const range = incidence.lineRange(curve.line, start, end);
        box = Box3.merge(box, curve.line.bounds(range[0], range[1]));
    }
    return box;
}

/// A face's box (`faceBounds`, given) with each of its vertices' points (a loop's lone
/// vertex among them) grown by its gap, and the largest gap of its edges: the face's
/// surface lies within the box grown by `offSurface`, by the checker. The checker's
/// `edge_off_surface` holds an edge within `xsect + e.gap` of each surface it bounds at
/// its samples only (`check.EDGE_SAMPLES`, at the middles of equal parts): a line's height
/// over a plane is affine along it, so at its ends it may lie up to `N / (N - 1)` of that
/// off the plane, a square's corner lifted 7/6 of it past the plane where every sample
/// passes. The boxes that pair a face with what is read against its surface start here,
/// so the queries' index and the boolean's paves grow them alike (`index.readBox`,
/// `pave.Filler.buildTrees`).
pub const Held = struct {
    box: Box3,
    edge_gap: f64,

    pub fn of(body: *const Body, f: types.FaceIndex, face_box: Box3) Error!Held {
        var held: Held = .{ .box = face_box, .edge_gap = 0 };
        var loops = traverse.Loops.init(body, f);
        while (try loops.next()) |l| {
            var coedges = traverse.Coedges.init(body, l);
            while (try coedges.next()) |c| {
                const e = body.edge(body.coedge(c).edge);
                held.edge_gap = @max(held.edge_gap, e.gap);
                for ([_]types.VertexIndex{ e.start, e.end }) |v| held.grow(body, v);
            }
            if (body.loop(l).vertex != .none) held.grow(body, body.loop(l).vertex);
        }
        return held;
    }

    fn grow(self: *Held, body: *const Body, v: types.VertexIndex) void {
        var at = Box3.empty;
        at.grow(body.point(v));
        self.box = Box3.merge(self.box, at.inflated(body.vertex(v).gap));
    }

    /// How far the face's surface may lie off `box` by the checker, its surfaces at the
    /// intersection tolerance `xsect`: that and the largest edge gap, past the samples to
    /// the edges' ends.
    pub fn offSurface(self: Held, xsect: f64) f64 {
        const n: f64 = @floatFromInt(check.EDGE_SAMPLES);
        return n / (n - 1) * (xsect + self.edge_gap);
    }
};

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
