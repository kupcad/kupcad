//! Whether a point of a face's surface lies in the face (docs/architecture.md §7.6): on its
//! boundary when within a distance of one of its edges (measured in space, on the exact
//! edge curves), else inside when its loops wind about the point's parameters in UV
//! (`topology/winding.zig`, or by crossings where they are lines and arcs on a plane). The
//! winding is the angle the loops sweep about the point, each coedge's image in UV (its
//! pcurve, or on a plane its curve projected; a coedge on a curved face without one, its
//! curve projected onto the surface) summed piece by piece, a piece halved until the angle
//! it subtends is small and its midpoint agrees, so no polyline of the boundary is ever
//! taken for it: a point away from the boundary is classified on the exact curves, and the
//! one test covers lines, circles, ellipses and NURBS alike. Used by every solid query.
//!
//! A ray and a point are at a face's boundary within the zone of an edge, and of the side the
//! face is drawn with there (`atEdge`, `drawnSide`): a boolean keeps an edge on its source's line
//! (D28), off the plane of the face, whose loops end beside it.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const ray_crossing = @import("../math/ray_crossing.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const face_edges = @import("face_edges.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Frame = @import("../geometry/types.zig").Frame;
const diagnostics = @import("../diagnostics.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const work = @import("../work.zig");
const winding = @import("../topology/winding.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// A point's parameters taken to the turn a face's box is in.
pub const unwrap = winding.unwrap;
/// The Newton bound of the free-form kinds' projections in the queries.
pub const NEWTON_STEPS: u32 = winding.NEWTON_STEPS;

pub const Place = enum { inside, outside, boundary };

/// Where `p` (a point on face `f`'s surface, at parameters `uv`, unwrapped by `uvOf`)
/// lies against the face: on its boundary when within `within` of an edge, else inside
/// or outside by the winding of its loops.
pub fn classify(body: *const Body, f: types.FaceIndex, p: Vec3, uv: Vec2, within: f64, diag: *Diagnostics) Error!Place {
    if (try nearEdge(body, f, p, within, diag)) return .boundary;
    const inside = try windsPlanar(body, f, uv, diag) orelse (try winds(body, f, uv, diag) orelse return .boundary);
    return if (inside) .inside else .outside;
}

/// Where a ray's meeting `p` with face `f`'s surface (at `uv`) lies against the face, as the ray
/// queries take it: on its boundary within the zone of an edge or of the side the face is drawn
/// with there (`atEdge`), else inside or outside by its loops. `index`: the face's edges in trees,
/// built for the rays (`face_edges.FaceEdges.buildForRays`), when the caller keeps them.
pub fn meeting(body: *const Body, f: types.FaceIndex, p: Vec3, uv: Vec2, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!Place {
    if (try atEdgeIn(body, f, p, body.tol.zone, index, diag)) return .boundary;
    return classifyIn(body, f, p, uv, 0, index, diag);
}

/// `classify`, by the face's edges in trees (`index`) when the caller keeps them and they
/// reach `within`.
pub fn classifyIn(body: *const Body, f: types.FaceIndex, p: Vec3, uv: Vec2, within: f64, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!Place {
    const i = index orelse return classify(body, f, p, uv, within, diag);
    if (within > i.reach) return classify(body, f, p, uv, within, diag);
    if (i.boundaryDistance(body, p, within) <= within) return .boundary;
    // A face the trees do not count (an edge neither a line nor an arc) by the scans
    const inside = i.winds(uv) orelse (try windsPlanar(body, f, uv, diag) orelse (try winds(body, f, uv, diag) orelse return .boundary));
    return if (inside) .inside else .outside;
}

/// Where a point lies against a face as the tolerance decides it (`placeWithin`): `Place`,
/// or at the tolerance (D27) when its distance from the boundary is its reach to rounding.
pub const Placed = union(enum) { inside, outside, boundary, at_tolerance: canonical.Comparison };

/// How a face's boundary is read where `placeWithin` and `boundaryVerdict` ask a point
/// against it: a straight edge and a loop's lone vertex by the body's own vertices
/// (`own`: `onBoundaryEdge`, the vertex's point), or, for a boolean's operand, through the
/// merged vertices its paves decide an edge by (`pave.Paves.boundaryOf`: the segment
/// between the edge's merged ends, its line between their feet, their larger gap, and a
/// lone vertex's merged point). Read by its own vertices, a face's edge near a merged end
/// lay up to a zone from the merged one: an apex 2.5e-5 under a box's top's back edge,
/// whose corner had merged with another apex 9e-6 off, was on the top's boundary by the
/// edge's own segment and 3.4e-5 from the merged one, beyond its reach, no pave of the
/// edge and no touch of the top (the audit of 2026-12-18, A2). A curve keeps its own
/// reading (`onCurve`) until curved booleans (M5).
pub const Boundary = struct {
    context: ?*const anyopaque = null,
    /// A straight edge's verdict for a point reaching `gap`; null: `onBoundaryEdge`.
    line: ?*const fn (context: ?*const anyopaque, e: types.EdgeIndex, p: Vec3, gap: f64) canonical.Verdict = null,
    /// A loop's lone vertex's point; null: the body's own.
    vertex: ?*const fn (context: ?*const anyopaque, v: types.VertexIndex) Vec3 = null,

    /// The body's own vertices.
    pub const own: Boundary = .{};

    /// Whether `p`, reaching `gap`, lies on edge `e` of `body`, read this way.
    pub fn onEdge(self: Boundary, decide: incidence.Decider, body: *const Body, e: types.EdgeIndex, p: Vec3, gap: f64) canonical.Verdict {
        if (self.line) |read| if (body.edge(e).curve.kind == .line) return read(self.context, e, p, gap);
        return onBoundaryEdge(decide, body, e, p, gap);
    }

    /// Lone vertex `v` of `body`'s point, read this way.
    pub fn point(self: Boundary, body: *const Body, v: types.VertexIndex) Vec3 {
        return if (self.vertex) |read| read(self.context, v) else body.point(v);
    }
};

/// Where `p` (on face `f`'s surface), a point reaching `gap` beyond the intersection
/// tolerance (a vertex's gap; 0 for a point that is none), lies against the face: on its
/// boundary within that reach of it (`incidence.Decider.onCurve`), else inside or outside
/// by its loops' winding. The one decision of a point in a face for the boolean's paves
/// and the rules that check a body (the M0–M4 review, 2026-11-15: the paves decided it
/// by the reach, the overlap rules and the classification again by the zone). `index`:
/// the face's edges in trees, when the caller keeps them (reaching the decider's band
/// beyond the reach).
///
/// A straight edge is read as the paves read one (`onBoundaryEdge`): within the tolerance,
/// the point's gap and the edge's of the segment between its end vertices, or within the
/// point's reach of its line between their feet (`incidence.Decider.onEdgeOrLine`). By the
/// line alone, without the edge's gap, a point that is no vertex (a block's middle, a
/// piece's) the paves would put on an edge whose ends carry gaps, its line off them, was
/// clearly inside or outside here (the audit of 2026-12-14, O3-a, the jh pattern one level
/// up). An arc keeps its curve's distance (`onCurve`) until curved booleans (M5). `read`:
/// how the boundary is read (`Boundary`; a boolean's operand through its merged vertices).
pub fn placeWithin(decide: incidence.Decider, read: Boundary, body: *const Body, f: types.FaceIndex, p: Vec3, gap: f64, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!Placed {
    const on = if (index) |i| i.boundaryVerdict(decide, read, body, p, gap) else try boundaryVerdict(decide, read, body, f, p, gap, diag);
    switch (on) {
        .same => return .boundary,
        .at_tolerance => |c| return .{ .at_tolerance = c },
        .apart => {},
    }
    return if (try byLoops(body, f, p, index, diag) == .inside) .inside else .outside;
}

/// Where `p` (on face `f`'s surface) lies by the face's loops alone, however near its
/// boundary: inside or outside by their winding, on the boundary only exactly on an edge.
/// What `placeWithin` answers beyond reach of the boundary, and the side of the boundary a
/// point within reach of it is on. `index`: as `placeWithin`'s.
pub fn byLoops(body: *const Body, f: types.FaceIndex, p: Vec3, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!Place {
    const uv = uvOf(body, f, p);
    return if (index) |i| try i.classify(body, p, uv, diag) else try classify(body, f, p, uv, 0, diag);
}

/// The parameters of `p` on face `f`'s surface, a periodic direction's value taken a
/// whole period over when that brings it into the face's UV box (or nearer to it).
pub fn uvOf(body: *const Body, f: types.FaceIndex, p: Vec3) Vec2 {
    const face = body.face(f);
    const surface = body.geometry.surface(face.surface);
    return unwrap(surface, face.uv_box, surface.project(p, body.tol.approx, NEWTON_STEPS));
}

/// The outward normal of face `f` at `uv`: its surface's, turned by the face's sense.
pub fn outwardNormal(body: *const Body, f: types.FaceIndex, uv: Vec2) Vec3 {
    const face = body.face(f);
    const n = body.geometry.surface(face.surface).normal(uv[0], uv[1]);
    return if (face.same_sense) n else vec.neg(n);
}

/// The straight side a planar face is drawn with along edge `e` (`drawnSide`), and how near it is at
/// it.
pub const Side = struct {
    a: Vec3,
    b: Vec3,
    /// The farthest the side lies off the edge's vertices or its line.
    off: f64,

    /// How near the side or its edge a point at the face's boundary is, `within` the zone: no less
    /// than half the way between the two, so that no place between them is far from both.
    pub fn reach(self: Side, within: f64) f64 {
        return @max(within, self.off / 2);
    }

    /// The place of the side nearest `p`.
    pub fn nearest(self: Side, p: Vec3) Vec3 {
        const along = vec.sub(self.b, self.a);
        const t = std.math.clamp(vec.dot(vec.sub(p, self.a), along) / vec.dot(along, along), 0, 1);
        return vec.addScaled(self.a, along, t);
    }

    /// The distance from `p` to the side.
    pub fn distance(self: Side, p: Vec3) f64 {
        return incidence.segmentDistance(self.a, self.b, p);
    }
};

/// The side face `f` ends in along its edge `e`, where that is not the edge itself: between the feet
/// of the edge's vertices on the face's plane, which the face's loops wind about. Null for the
/// edge's own line, to rounding, and for a curved edge or face (M5).
///
/// A boolean keeps an edge on its source's line and a vertex at its own point (D28), off a face's
/// plane by up to the intersection tolerance, and the body is closed by the strip between the edge
/// and that side. A ray through it, more than the zone from the edge, met neither face: it came into
/// the solid and never left (find qk). The strip is no wider than two zones, but for the gaps
/// (`Side.reach`), so what lies in it is within the zone of its one edge or its other: a ray and a
/// point read both.
pub fn drawnSide(body: *const Body, f: types.FaceIndex, e: types.EdgeIndex) ?Side {
    const face = body.face(f);
    const edge = body.edge(e);
    if (face.surface.kind != .plane or edge.curve.kind != .line or edge.flags.degenerate) return null;
    const plane = body.geometry.planes.items[face.surface.index];
    const line = body.geometry.curve(edge.curve);
    const start = body.point(edge.start);
    const end = body.point(edge.end);
    const a = vec.addScaled(start, plane.frame.z, -plane.height(start));
    const b = vec.addScaled(end, plane.frame.z, -plane.height(end));
    const off = @max(@max(vec.distance(a, start), vec.distance(b, end)), @max(vec.distance(a, line.eval(edge.t0)), vec.distance(b, line.eval(edge.t1))));
    if (canonical.tieToRounding(body.tol, off, 0)) return null;
    return .{ .a = a, .b = b, .off = off };
}

/// Whether `p` is on face `f`'s boundary as a ray and a point take it: within `within` of an edge, or
/// of the side the face is drawn with there (`drawnSide`).
pub fn atEdge(body: *const Body, f: types.FaceIndex, p: Vec3, within: f64, diag: *Diagnostics) Error!bool {
    if (try nearEdge(body, f, p, within, diag)) return true;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| if (atSide(body, f, body.coedge(c).edge, p, within)) return true;
    }
    return false;
}

/// `atEdge` of one edge, by its drawn side.
pub fn atSide(body: *const Body, f: types.FaceIndex, e: types.EdgeIndex, p: Vec3, within: f64) bool {
    const side = drawnSide(body, f, e) orelse return false;
    const reach = side.reach(within);
    return side.distance(p) <= reach or (reach > within and edgeDistance(body, e, p) <= reach);
}

/// `atEdge`, by the face's edges in trees (`index`) when the caller keeps them and they reach
/// `within`.
pub fn atEdgeIn(body: *const Body, f: types.FaceIndex, p: Vec3, within: f64, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!bool {
    if (index) |i| if (within <= i.reach) return i.atEdge(body, p, within);
    return atEdge(body, f, p, within, diag);
}

/// Whether `p` lies within `within` of an edge of face `f`, its end vertices with it
/// (`boundaryEdgeDistance`), as the face's trees read it (`FaceEdges.boundaryDistance`): by the
/// curves alone, a point by a vertex off its edges' lines was on the boundary of a face of 32
/// edges and beside that of one of 31 (find vb).
pub fn nearEdge(body: *const Body, f: types.FaceIndex, p: Vec3, within: f64, diag: *Diagnostics) Error!bool {
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none and vec.distance(body.point(body.loop(l).vertex), p) <= within) return true;
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            if (boundaryEdgeDistance(body, body.coedge(c).edge, p) <= within) return true;
        }
    }
    return false;
}

/// The distance from `p` to face `f`'s boundary: its nearest edge's with its end
/// vertices (`boundaryEdgeDistance`), or a loop's lone vertex.
pub fn boundaryDistance(body: *const Body, f: types.FaceIndex, p: Vec3, diag: *Diagnostics) Error!f64 {
    var nearest = std.math.inf(f64);
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none) nearest = @min(nearest, vec.distance(body.point(body.loop(l).vertex), p));
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| nearest = @min(nearest, boundaryEdgeDistance(body, body.coedge(c).edge, p));
    }
    return nearest;
}

/// Whether `p`, reaching `gap` beyond the intersection tolerance, lies on face `f`'s
/// boundary (`placeWithin`'s reading): on any edge (`onBoundaryEdge`) or lone vertex, every
/// part's verdict combined (`onEither`), so no edge is asked first. `read`: as
/// `placeWithin`'s.
pub fn boundaryVerdict(decide: incidence.Decider, read: Boundary, body: *const Body, f: types.FaceIndex, p: Vec3, gap: f64, diag: *Diagnostics) Error!canonical.Verdict {
    var on: canonical.Verdict = .apart;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none) on = onEither(on, decide.onCurve(vec.distance(read.point(body, body.loop(l).vertex), p), gap));
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            work.add(.boundary_edges, 1);
            on = onEither(on, read.onEdge(decide, body, body.coedge(c).edge, p, gap));
        }
    }
    return on;
}

/// Two parts of a face's boundary as one: `canonical.either`, and of two at the tolerance
/// the nearer (the least measured, then the least limit, then the widest band: two edges
/// meeting at the corner a point is nearest have it each at its own size), so the comparison reported is
/// the same whichever edge the loop starts at or which way it runs (as the least distance
/// was before the edges were read by their own limits).
pub fn onEither(a: canonical.Verdict, b: canonical.Verdict) canonical.Verdict {
    if (a == .at_tolerance and b == .at_tolerance) {
        const x = a.at_tolerance;
        const y = b.at_tolerance;
        if (y.measured != x.measured) return if (y.measured < x.measured) b else a;
        if (y.limit != x.limit) return if (y.limit < x.limit) b else a;
        return if (y.band > x.band) b else a;
    }
    return canonical.either(a, b);
}

/// Whether `p`, reaching `gap`, lies on edge `e` of a face's boundary: a straight edge as
/// the paves read a vertex on one (`pave.Filler.onEdgeVerdict`), the segment between its end
/// vertices' points within the tolerance, the point's gap and the edge's
/// (`incidence.edgeGap` of the vertices' gaps), or its line between their feet within the
/// point's reach (`incidence.Decider.onEdgeOrLine`); a curve by its distance within its
/// range or from an end vertex (`boundaryEdgeDistance`, `onCurve`). Its band is read at the
/// edge's size as well as at `decide`'s, whose caller may know the point alone
/// (`incidence.Decider.sized`).
pub fn onBoundaryEdge(decide: incidence.Decider, body: *const Body, e: types.EdgeIndex, p: Vec3, gap: f64) canonical.Verdict {
    const edge = body.edge(e);
    switch (body.geometry.curve(edge.curve)) {
        .line => |line| {
            const p0 = body.point(edge.start);
            const p1 = body.point(edge.end);
            const edge_gap = incidence.edgeGap(body.vertex(edge.start).gap, body.vertex(edge.end).gap);
            return decide.sized(edgeSize(body, e)).onEdgeOrLine(incidence.segmentDistance(p0, p1, p), incidence.lineDistance(line, p0, p1, p), gap, edge_gap);
        },
        .circle, .ellipse, .nurbs => return decide.sized(edgeSize(body, e)).onCurve(boundaryEdgeDistance(body, e, p), gap),
    }
}

/// The size of the numbers a distance from edge `e` is computed from, and rounded at: its end
/// vertices' distance from the origin, or where its curve is computed (`Curve.computedAt`). A
/// line's is its point's, which a cut keeps (D28): the edges of a cube cut from the end of a
/// bar 1e6 long lie on lines through the bar's middle, 5e5 from the origin, and a point's
/// distance from one is rounded there.
fn edgeSize(body: *const Body, e: types.EdgeIndex) f64 {
    const edge = body.edge(e);
    const ends = canonical.magnitude(&.{ body.point(edge.start), body.point(edge.end) });
    return @max(ends, body.geometry.curve(edge.curve).computedAt());
}

/// The size a distance from face `f`'s boundary is rounded at: its largest edge's
/// (`edgeSize`), or a lone vertex's.
pub fn boundarySize(body: *const Body, f: types.FaceIndex, diag: *Diagnostics) Error!f64 {
    var size: f64 = 0;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none) size = @max(size, vec.length(body.point(body.loop(l).vertex)));
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| size = @max(size, edgeSize(body, body.coedge(c).edge));
    }
    return size;
}

/// The distance from `p` to edge `e` as a face's boundary reads it: the edge's curve within
/// its range (`edgeDistance`) or either end vertex's point, the nearer. The vertices'
/// balls close the edge's tube round its ends, as OCCT's tolerance tube does: an edge's
/// line is drawn through its middle (`curves.Line.throughMiddle`), so a corner evaluated
/// on it is the corner only to rounding, and a ring's corner, exactly on the boundary,
/// is so by its vertex.
pub fn boundaryEdgeDistance(body: *const Body, e: types.EdgeIndex, p: Vec3) f64 {
    const edge = body.edge(e);
    const ends = @min(vec.distance(body.point(edge.start), p), vec.distance(body.point(edge.end), p));
    return @min(edgeDistance(body, e, p), ends);
}

/// The distance from `p` to edge `e`: to the nearest point of its curve within its range,
/// a periodic curve's parameter taken over a period when that brings it into the range,
/// else to the nearer end.
pub fn edgeDistance(body: *const Body, e: types.EdgeIndex, p: Vec3) f64 {
    return vec.distance(nearestOnEdge(body, e, p), p);
}

/// The nearest point to `p` on edge `e` (`edgeDistance`'s).
pub fn nearestOnEdge(body: *const Body, e: types.EdgeIndex, p: Vec3) Vec3 {
    return nearestAlongEdge(body, e, p).point;
}

/// The nearest point to `p` on edge `e`, and the end of the edge it is when `p` lies past
/// that end (none within the edge's range).
pub fn nearestAlongEdge(body: *const Body, e: types.EdgeIndex, p: Vec3) struct { point: Vec3, t: f64, end: enum { none, start, end } } {
    const edge = body.edge(e);
    const curve = body.geometry.curve(edge.curve);
    if (edge.flags.degenerate) return .{ .point = curve.eval(edge.t0), .t = edge.t0, .end = .start };
    var t = curve.project(p, body.tol.approx, NEWTON_STEPS);
    const domain = curve.domain();
    if (domain.periodic and (t < edge.t0 or t > edge.t1)) {
        for ([_]f64{ -1, 1, 2 }) |k| {
            const shifted = t + k * domain.span();
            if (shifted >= edge.t0 and shifted <= edge.t1) {
                t = shifted;
                break;
            }
        }
    }
    if (t >= edge.t0 and t <= edge.t1) return .{ .point = curve.eval(t), .t = t, .end = .none };
    const a = curve.eval(edge.t0);
    const b = curve.eval(edge.t1);
    return if (vec.distance(a, p) <= vec.distance(b, p)) .{ .point = a, .t = edge.t0, .end = .start } else .{ .point = b, .t = edge.t1, .end = .end };
}

/// Whether `p`, a point of planar face `f`'s plane, lies on the image of the face's loops
/// that `windsPlanar` counts crossings of to rounding: within `canonical.tieToRounding` of
/// a straight edge's segment between its vertices' points in the plane. There the loops'
/// parity is a tie that the same point moved whole reads either way (find ku: a foot
/// 1.5e-20 inside a chord in place, 6e-16 outside turned a half about z). False for a
/// face with a curved edge, its loops' parity kept. A planar face with circles' arcs is
/// read by `windsPlanar`'s exact parity as well (not by `winds`), so the same tie lies on
/// an arc's image; it is not read here because a boolean refuses an operand with a curved
/// face or edge (`not_implemented`, `boolean/pipeline.zig`), so the paves never ask it of
/// such a face, and M5 will read arcs (an arc's image to rounding) when it takes them.
pub fn onLoopsToRounding(tol: Tolerance, body: *const Body, f: types.FaceIndex, p: Vec3, diag: *Diagnostics) Error!bool {
    const face = body.face(f);
    if (face.surface.kind != .plane) return false;
    const frame = body.geometry.planes.items[face.surface.index].frame;
    const q3 = frame.toLocal(p);
    const q: Vec2 = .{ q3[0], q3[1] };
    var tied = false;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            if (body.edge(body.coedge(c).edge).curve.kind != .line) return false;
            const a3 = frame.toLocal(body.point(body.coedgeStart(c)));
            const b3 = frame.toLocal(body.point(body.coedgeEnd(c)));
            if (canonical.tieToRounding(tol, incidence.segmentDistance2(.{ a3[0], a3[1] }, .{ b3[0], b3[1] }, q), 0)) tied = true;
        }
    }
    return tied;
}

/// A piece of a planar face's loops in its plane, start to end, its coedge's way: a
/// segment, or an arc about `arc.centre` (counter-clockwise when `arc.ccw`). What the
/// crossing count (`Crossings`) reads, however the caller draws the loop.
pub const Piece = struct {
    a: Vec2,
    b: Vec2,
    arc: ?struct { centre: Vec2, r: f64, ccw: bool } = null,
};

/// When a point lies on a straight piece of the loops `Crossings` counts.
pub const OnLoops = union(enum) {
    /// Exactly on it, its ends included (`ray_crossing.onSegment`): a face's own loops.
    exact,
    /// Within `canonical.tieToRounding` of it: loops drawn through points a boolean has
    /// moved (`boolean/pave.zig`'s `ringHolds`, through the merged vertices).
    to_rounding: Tolerance,
};

/// The one crossing count of a planar face's loops about a point `at` of its plane: the
/// parity of the crossings of the ray from `at` to +x with each piece (`Piece`), exact
/// (`math/ray_crossing.zig`: `orient2d` and `inCircle`, the half-open rule at vertices);
/// a point on a straight piece is no part of the inside (`on`, read by `read_on`). The
/// caller reads the loop and gives its pieces (`add`): the face's own, through its
/// vertices' points (`windsPlanar`), those the ray may cross from a tree of them
/// (`face_edges.FaceEdges.winds`), or the boolean's, drawn through the merged vertices
/// the imprint cuts the face along (`pave.Filler.ringHolds`). One count, so the readings
/// of a face's loops and of its merged ones cannot drift apart (they were two: the merged
/// one counted in floating point, M5 entry gate). OCCT's `BRepClass_FClassifier` is
/// likewise one classifier over the loops an explorer gives it (`BRepClass_FaceExplorer`,
/// or a caller's own), its "on" a band the caller sets.
///
/// How "on" is read is the caller's, not the count's: a face's own loops exactly (a point
/// on a line's image, its ends included, outside: the parity's rules there read the
/// loop's direction and the frame's axes, which a mirror turns; find dp, 2026-11-26). The
/// merged loops to rounding: their vertices are rounded points the paves moved off their
/// sources, so a point exactly on such a loop in one placement is a hair off it in
/// another, and the tie is taken alike in every placement (`canonical.tieToRounding`,
/// kg). Past that band the exact parity is the one any rounding of it gives: a point's
/// distance from a piece along the ray is at least its distance across, past the band,
/// and the band (the rounding at the largest coordinate a tolerance takes) is more than
/// the rounding of the piece's abscissa at the point's height. That holds for heights in
/// the normal range: where a product underflows to a subnormal, a float count can be
/// wrong past the band, and the exact count is right. An arc is counted exactly either
/// way (`ray_crossing.arc`): only a face's own loops hold arcs, a boolean refusing curved
/// operands (M5).
pub const Crossings = struct {
    at: Vec2,
    read_on: OnLoops,
    /// The parity of the crossings so far.
    inside: bool = false,
    /// Whether `at` lies on a straight piece added so far.
    on: bool = false,

    /// Count `piece`'s crossings of the ray from `at`.
    pub fn add(self: *Crossings, piece: Piece) void {
        const crosses = if (piece.arc) |arc| ray_crossing.arc(piece.a, piece.b, arc.centre, arc.r, arc.ccw, self.at) else line: {
            const on = switch (self.read_on) {
                .exact => ray_crossing.onSegment(piece.a, piece.b, self.at),
                .to_rounding => |tol| canonical.tieToRounding(tol, incidence.segmentDistance2(piece.a, piece.b, self.at), 0),
            };
            if (on) {
                self.on = true;
                return;
            }
            break :line ray_crossing.line(piece.a, piece.b, self.at);
        };
        if (crosses) self.inside = !self.inside;
    }

    /// Whether the loops counted hold `at`: inside by their parity, on none of them.
    pub fn holds(self: Crossings) bool {
        return self.inside and !self.on;
    }
};

/// Whether the loops of face `f` hold `uv`, for a planar face whose edges are lines and
/// circles' arcs: the crossing count (`Crossings`) of its own loops, each edge from its
/// coedge's start vertex to its end, a point exactly on a line's image outside. The same
/// answer as the winding for a point off the boundary, without an angle per piece (a
/// boolean's paves ask it of every vertex near a face; on a 1000-sided face the angles
/// took most of a second, 2026-11-12), and with nothing to accept an arc's angle by: a cap of two arcs
/// asked through its angles put a point 0.63 of the radius in outside it (find dg), and
/// the rule that mended that is a circle's, not an ellipse's (the audit of 2026-11-22).
/// Null for any other face (`winds`).
fn windsPlanar(body: *const Body, f: types.FaceIndex, uv: Vec2, diag: *Diagnostics) Error!?bool {
    const face = body.face(f);
    if (face.surface.kind != .plane) return null;
    const frame = body.geometry.planes.items[face.surface.index].frame;
    var count: Crossings = .{ .at = uv, .read_on = .exact };
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            count.add(pieceOf(body, frame, c) orelse return null);
            if (count.on) return false;
        }
    }
    return count.holds();
}

/// Coedge `c` of a face on the plane of `frame` as `Crossings` counts it, in the frame's
/// coordinates; null for an edge neither a line nor a circle's arc.
pub fn pieceOf(body: *const Body, frame: Frame, c: types.CoedgeIndex) ?Piece {
    const coedge = body.coedge(c);
    const a = frame.toLocal(body.point(body.coedgeStart(c)));
    const b = frame.toLocal(body.point(body.coedgeEnd(c)));
    return .{
        .a = .{ a[0], a[1] },
        .b = .{ b[0], b[1] },
        .arc = switch (body.geometry.curve(body.edge(coedge.edge).curve)) {
            .line => null,
            .circle => |circle| arc: {
                const centre = frame.toLocal(circle.c);
                // Counter-clockwise in UV when the circle turns the plane's way and the coedge runs
                // the circle's way, or neither
                break :arc .{ .centre = .{ centre[0], centre[1] }, .r = circle.r, .ccw = circle.ccwAbout(frame.turn(), coedge.same_sense) };
            },
            .ellipse, .nurbs => return null,
        },
    };
}

/// Whether the loops of face `f` wind about `uv`: the angle they sweep about it, a whole
/// number of turns, is not zero (holes wind back). For a face `windsPlanar` does not
/// answer: a curved one, or a planar one with an elliptic or free-form edge. Null when
/// `uv` is on an edge's image to rounding (`winding.about`).
fn winds(body: *const Body, f: types.FaceIndex, uv: Vec2, diag: *Diagnostics) Error!?bool {
    var total: f64 = 0;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        const turned = winding.about(body, l, uv) catch return corrupt(diag);
        total += turned orelse return null;
    }
    return @abs(total) > std.math.pi;
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
