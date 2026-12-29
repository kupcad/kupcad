//! Whether a point of a face's surface lies in the face (docs/architecture.md §7.6): on its
//! boundary when within a distance of one of its edges (measured in space, on the exact
//! edge curves), else inside when its loops wind about the point's parameters in UV. The
//! winding is the angle the loops sweep about the point, each coedge's image in UV (its
//! pcurve, or on a plane its curve projected; a coedge on a curved face without one, its
//! curve projected onto the surface) summed piece by piece, a piece halved until the angle
//! it subtends is small and its midpoint agrees, so no polyline of the boundary is ever
//! taken for it: a point away from the boundary is classified on the exact curves, and the
//! one test covers lines, circles, ellipses and NURBS alike. Used by every solid query.
//!
//! A ray's meeting with a face's surface is also at the face's boundary in the sliver of
//! an edge (`meeting`, `inSliver`): between the edge, which a boolean keeps on its source's
//! line (D28), and the line the surfaces of its two faces meet along.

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
const diagnostics = @import("../diagnostics.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// How many times a coedge's piece may be halved while its swept angle is measured.
const MAX_DEPTH: u8 = 40;
/// The longest piece of a conic's image (a circle's or an ellipse's, in its parameter)
/// whose hull `sweptAngle` takes as the triangle of its ends and its end tangents'
/// meeting point: a quarter turn, the meeting point within √2 of the conic's size.
const CONIC_PIECE: f64 = std.math.pi / 2.0;
/// A free-form image's piece's swept angle is taken from its chord when it and both its
/// halves subtend below this (radians) and the halves' angles sum to the chord's within
/// `AGREE` (`sweptAngle`): sampled, not certified (M5).
const PIECE_ANGLE: f64 = 0.25;
/// How near, in radians, a free-form piece's halves' swept angles must sum to its chord's
/// for the chord's to stand (`PIECE_ANGLE`, `sweptAngle`): an angle's rounding.
const AGREE: f64 = 1e-9;
/// The Newton bound of the free-form kinds' projections in the queries.
pub const NEWTON_STEPS: u32 = geometry.PROJECT_STEPS;

pub const Place = enum { inside, outside, boundary };

/// Where `p` (a point on face `f`'s surface, at parameters `uv`, unwrapped by `uvOf`)
/// lies against the face: on its boundary when within `within` of an edge, else inside
/// or outside by the winding of its loops.
pub fn classify(body: *const Body, f: types.FaceIndex, p: Vec3, uv: Vec2, within: f64, diag: *Diagnostics) Error!Place {
    if (try nearEdge(body, f, p, within, diag)) return .boundary;
    const inside = try windsPlanar(body, f, uv, diag) orelse (try winds(body, f, uv, diag) orelse return .boundary);
    return if (inside) .inside else .outside;
}

/// Where a ray's meeting `p` with face `f`'s surface (at `uv`) lies against the face, as
/// the ray queries take it: on its boundary within the zone of an edge (`classify`), in an
/// edge's sliver (`inSliver`) or between an edge's line and the chord of its vertices
/// (`betweenLineAndChord`), in the face's loops or not; else inside or outside by the
/// loops.
pub fn meeting(body: *const Body, f: types.FaceIndex, p: Vec3, uv: Vec2, diag: *Diagnostics) Error!Place {
    const place = try classify(body, f, p, uv, body.tol.zone, diag);
    if (place == .boundary) return .boundary;
    return if (try betweenLineAndChord(body, f, p, diag) or try inSliver(body, f, p, place, diag)) .boundary else place;
}

/// `meeting`, each rule asked of the face's edges in trees (`index`, built for the rays:
/// `face_edges.FaceEdges.buildForRays`, reaching the zone) when the caller keeps them.
pub fn meetingIn(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, p: Vec3, uv: Vec2, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!Place {
    const i = index orelse return meeting(body, f, p, uv, diag);
    const place = try classifyIn(body, f, p, uv, body.tol.zone, i, diag);
    if (place == .boundary) return .boundary;
    return if (try runsPastLoops(allocator, body, f, p, place, index, diag)) .boundary else place;
}

/// Whether `p`, a point of face `f`'s surface that its loops take for `place`, is on its boundary
/// all the same: in an edge's sliver (`inSliver`) or between an edge's line and the chord of its
/// vertices (`betweenLineAndChord`). Asked of a ray's meeting (`meetingIn`) and of the ray between
/// its meetings (`point_in_body.rayOnBoundary`) alike.
pub fn runsPastLoops(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, p: Vec3, place: Place, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!bool {
    const of_trees = if (index) |i| i.regions != null else false;
    if (!of_trees) return try betweenLineAndChord(body, f, p, diag) or try inSliver(body, f, p, place, diag);
    var scratch: std.ArrayList(u32) = .empty;
    defer scratch.deinit(allocator);
    return try index.?.betweenLineAndChord(allocator, body, p, &scratch) or try index.?.inSliver(allocator, body, p, place, &scratch);
}

/// `nearEdge`, by the face's edges in trees (`index`) when the caller keeps them and they
/// reach `within`.
pub fn nearEdgeIn(body: *const Body, f: types.FaceIndex, p: Vec3, within: f64, index: ?*const face_edges.FaceEdges, diag: *Diagnostics) Error!bool {
    if (index) |i| if (within <= i.reach) return i.boundaryDistance(body, p, within) <= within;
    return nearEdge(body, f, p, within, diag);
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

/// Whether `p`, a point of planar face `f`'s plane, lies between the line of one of its
/// straight edges and the chord between that edge's vertices, abreast of the edge. The
/// face's loops wind about its vertices' points (`windsPlanar`) while its edges are their
/// lines, and a vertex may lie the intersection tolerance and its gaps off its edge's line
/// (D28: a merged vertex is its own point, the edge its source's line; the checker's
/// `vertex_off_curve`): between the two the face is read both ways, and a meeting there is
/// at the edge. Taken by the loops alone, a box's corner 1.9e-4 off a plate's front edge
/// ended the union's bottom short of the plate's front line, which its top ends on, and a
/// ray up between the two, 1.2e-4 from the line and past the zone, met the top alone (the
/// solids session's find eq on 621b9ee0: a point under the plate inside the union).
pub fn betweenLineAndChord(body: *const Body, f: types.FaceIndex, p: Vec3, diag: *Diagnostics) Error!bool {
    const face = body.face(f);
    if (face.surface.kind != .plane) return false;
    const normal = body.geometry.planes.items[face.surface.index].frame.z;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            if (chordHolds(body, normal, body.coedge(c).edge, p)) return true;
        }
    }
    return false;
}

/// Whether `p` lies between straight edge `e`'s line and chord, abreast of it, on a face
/// of normal `normal` (`betweenLineAndChord`'s question of one edge).
pub fn chordHolds(body: *const Body, normal: Vec3, e: types.EdgeIndex, p: Vec3) bool {
    const edge = body.edge(e);
    if (edge.flags.degenerate) return false;
    const curve = body.geometry.curve(edge.curve);
    if (curve != .line) return false;
    const line_a = curve.eval(edge.t0);
    const line_b = curve.eval(edge.t1);
    const chord_a = body.point(edge.start);
    const chord_b = body.point(edge.end);
    const along = vec.sub(line_b, line_a);
    const length2 = vec.dot(along, along);
    if (length2 == 0) return false;
    const s = vec.dot(vec.sub(p, line_a), along) / length2;
    if (s < 0 or s > 1) return false;
    const across = vec.cross(normal, along);
    const on_line = vec.dot(vec.sub(p, vec.addScaled(line_a, along, s)), across);
    const on_chord = vec.dot(vec.sub(p, vec.add(chord_a, vec.scale(vec.sub(chord_b, chord_a), s))), across);
    return (on_line <= 0 and on_chord >= 0) or (on_line >= 0 and on_chord <= 0);
}

/// Whether `p`, a point of face `f`'s surface (in the face's loops or not), lies in the
/// sliver of one of the face's edges: between the edge, where the face's boundary is, and
/// the line the face's surface meets the surface of the face across the edge along, where
/// the two faces would end. A boolean keeps an edge on its source's line (D28), off the
/// surface of one of its faces by up to the reach, and the two surfaces' own line then
/// runs that far over the sine of the angle between them from the edge. Between the two
/// the faces do not close: the one whose surface holds the edge runs past the other's
/// surface (in its loops, and no boundary of the solid), or stops short of it (boundary,
/// and outside its loops), and a ray through there meets one face with no other to answer
/// it. A meeting there is at the edge, whichever (`meeting`).
///
/// Measured by the height over the other face's surface: the edge's foot on this face's
/// surface stands the edge's lift over it, the surfaces' line stands at none, and the
/// sliver is what stands between, abreast of the edge; past an end of the edge, what the
/// next edge's sliver holds too (the corner the two lines cut off). An edge on both
/// surfaces to rounding has none. The sliver lies on the side of the edge the surfaces'
/// line does, and holds there what the face's loops put on that side alone (`place`, the
/// loops' answer for `p`): inside them where the face runs past the other's surface,
/// outside where it stops short. A point of the face's surface the loops put otherwise is
/// past another of its edges, where neither face is, however near the two surfaces stay
/// (`sliverOf`).
pub fn inSliver(body: *const Body, f: types.FaceIndex, p: Vec3, place: Place, diag: *Diagnostics) Error!bool {
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        // Whether the coedge before holds `p` past its end, and the loop's first past its
        // start: a corner is held by both its edges
        var past_end_before = false;
        var past_start_first = false;
        var first = true;
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const held = sliverOf(body, f, c, p, place);
            if (held == .abreast) return true;
            const past_start = held == .past_start;
            if (past_start and past_end_before) return true;
            if (first) past_start_first = past_start;
            first = false;
            past_end_before = held == .past_end;
        }
        if (past_end_before and past_start_first) return true;
    }
    return false;
}

/// How an edge's sliver holds a point: not, abreast of the edge, or past the coedge's
/// start or end (nearest that vertex).
pub const Held = enum { no, abreast, past_start, past_end };

/// How the sliver of coedge `c`'s edge on face `f` holds `p`, a point the face's loops
/// put `place` (inside or outside, `inSliver`).
///
/// Its side of the edge is read against the loops: `p` inward of the edge (to the left of
/// the coedge seen from outside, where the face lies) is in the sliver only inside the
/// loops, outward of it only outside them. Two faces 1e-6 rad apart, the edge 2e-5 over
/// this face's plane, have a sliver 20 units wide, past the face's far edges: a point of
/// its plane in a notch past them, 0.58 from the nearest and 1.33 from the edge, was in
/// it, and every ray from that point met the face at its start, on the boundary, and was
/// retried past the table (find ji, 2026-12-11).
pub fn sliverOf(body: *const Body, f: types.FaceIndex, c: types.CoedgeIndex, p: Vec3, place: Place) Held {
    const coedge = body.coedge(c);
    if (coedge.partner == .none) return .no;
    const g = body.loop(body.coedge(coedge.partner).loop).face;
    if (g == f) return .no;
    const near = nearestAlongEdge(body, coedge.edge, p);
    const on_face = footOn(body, f, near.point);
    const lift = heightOver(body, g, on_face);
    // No lift to rounding, a choice that refuses nothing: at the rounding at the largest
    // coordinate the tolerance takes (`canonical.tieToRounding`), never this placement's
    // (the audit of 2026-12-14, O3-c)
    if (canonical.tieToRounding(body.tol, lift, 0)) return .no;
    const h = heightOver(body, g, p);
    if (if (lift > 0) h < 0 or h > lift else h > 0 or h < lift) return .no;
    const along = body.geometry.curve(body.edge(coedge.edge).curve).d1(near.t);
    const inward = vec.cross(outwardNormal(body, f, uvOf(body, f, on_face)), if (coedge.same_sense) along else vec.neg(along));
    if ((vec.dot(vec.sub(p, on_face), inward) > 0) != (place == .inside)) return .no;
    return switch (near.end) {
        .none => .abreast,
        .start => if (coedge.same_sense) .past_start else .past_end,
        .end => if (coedge.same_sense) .past_end else .past_start,
    };
}

/// Whether `p` on face `f` and `q` on face `g` are both at one lifted edge the two faces share:
/// each in its sliver (`sliverOf`) or within the zone of the edge. A
/// line meets the two in either order there (`raycast.onePlace`), and all of it between them is
/// between the edge and the line the two surfaces meet along, for a straight edge of two planes;
/// no other is lifted until booleans take curved faces (M5).
pub fn oneSliver(body: *const Body, f: types.FaceIndex, p: Vec3, g: types.FaceIndex, q: Vec3, diag: *Diagnostics) Error!bool {
    if (f == g or body.face(f).surface.kind != .plane or body.face(g).surface.kind != .plane) return false;
    // The two faces' coedges in step, so the search ends with the shorter list
    var of_f: FaceCoedges = .init(body, f);
    var of_g: FaceCoedges = .init(body, g);
    while (true) {
        const c = (of_f.next() catch return corrupt(diag)) orelse return false;
        const d = (of_g.next() catch return corrupt(diag)) orelse return false;
        for ([_]types.CoedgeIndex{ c, body.coedge(d).partner }) |mine| {
            if (mine == .none or body.loop(body.coedge(mine).loop).face != f) continue;
            const other = body.coedge(mine).partner;
            if (other == .none or body.loop(body.coedge(other).loop).face != g) continue;
            const e = body.coedge(mine).edge;
            if (body.edge(e).curve.kind != .line) continue;
            // Nearly every edge is on both surfaces, and has no sliver
            const lifted = !canonical.tieToRounding(body.tol, liftOver(body, f, g, nearestOnEdge(body, e, p)), 0) or
                !canonical.tieToRounding(body.tol, liftOver(body, g, f, nearestOnEdge(body, e, q)), 0);
            if (!lifted) continue;
            const p_held = sliverOf(body, f, mine, p, try byLoops(body, f, p, null, diag)) != .no;
            const q_held = sliverOf(body, g, other, q, try byLoops(body, g, q, null, diag)) != .no;
            if ((p_held or edgeDistance(body, e, p) <= body.tol.zone) and (q_held or edgeDistance(body, e, q) <= body.tol.zone)) return true;
        }
    }
}

/// The coedges of a face, loop after loop.
const FaceCoedges = struct {
    body: *const Body,
    loops: traverse.Loops,
    coedges: ?traverse.Coedges = null,

    fn init(body: *const Body, f: types.FaceIndex) FaceCoedges {
        return .{ .body = body, .loops = .init(body, f) };
    }

    fn next(self: *FaceCoedges) traverse.Error!?types.CoedgeIndex {
        while (true) {
            if (self.coedges) |*it| if (try it.next()) |c| return c;
            self.coedges = .init(self.body, (try self.loops.next()) orelse return null);
        }
    }
};

/// The lift of point `q` of an edge of face `f` over the surface of face `g`, as
/// `sliverOf` measures it: the height of its foot on `f`'s surface over `g`'s.
pub fn liftOver(body: *const Body, f: types.FaceIndex, g: types.FaceIndex, q: Vec3) f64 {
    return heightOver(body, g, footOn(body, f, q));
}

/// The foot of `p` on face `f`'s surface.
fn footOn(body: *const Body, f: types.FaceIndex, p: Vec3) Vec3 {
    const uv = uvOf(body, f, p);
    return body.geometry.surface(body.face(f).surface).eval(uv[0], uv[1]);
}

/// How far `p` stands over face `g`'s surface, along the surface's normal at its foot.
fn heightOver(body: *const Body, g: types.FaceIndex, p: Vec3) f64 {
    const surface = body.geometry.surface(body.face(g).surface);
    switch (surface) {
        .plane => |plane| return plane.height(p),
        .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => {
            const uv = uvOf(body, g, p);
            return vec.dot(vec.sub(p, surface.eval(uv[0], uv[1])), surface.normal(uv[0], uv[1]));
        },
    }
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

/// `uv` with each periodic direction's value moved by whole periods to the representative
/// nearest `box` (inside it when one is).
pub fn unwrap(surface: surfaces.Surface, box: geometry.Box2, uv: Vec2) Vec2 {
    if (box.isEmpty()) return uv;
    var out = uv;
    const domains = [2]geometry.Domain{ surface.domainU(), surface.domainV() };
    for (domains, 0..) |domain, k| {
        if (!domain.periodic) continue;
        const period = domain.span();
        var best = out[k];
        var best_gap = gapTo(best, box.min[k], box.max[k]);
        for ([_]f64{ -1, 1 }) |sign| {
            const candidate = out[k] + sign * period;
            const gap = gapTo(candidate, box.min[k], box.max[k]);
            if (gap < best_gap) {
                best = candidate;
                best_gap = gap;
            }
        }
        out[k] = best;
    }
    return out;
}

fn gapTo(x: f64, lo: f64, hi: f64) f64 {
    return @max(0, @max(lo - x, x - hi));
}

/// The outward normal of face `f` at `uv`: its surface's, turned by the face's sense.
pub fn outwardNormal(body: *const Body, f: types.FaceIndex, uv: Vec2) Vec3 {
    const face = body.face(f);
    const n = body.geometry.surface(face.surface).normal(uv[0], uv[1]);
    return if (face.same_sense) n else vec.neg(n);
}

/// Whether `p` lies within `within` of an edge of face `f`.
pub fn nearEdge(body: *const Body, f: types.FaceIndex, p: Vec3, within: f64, diag: *Diagnostics) Error!bool {
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none and vec.distance(body.point(body.loop(l).vertex), p) <= within) return true;
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            if (edgeDistance(body, body.coedge(c).edge, p) <= within) return true;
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
        while (it.next() catch return corrupt(diag)) |c| on = onEither(on, read.onEdge(decide, body, body.coedge(c).edge, p, gap));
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
fn nearestAlongEdge(body: *const Body, e: types.EdgeIndex, p: Vec3) struct { point: Vec3, t: f64, end: enum { none, start, end } } {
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
    const up = frame.turn();
    var count: Crossings = .{ .at = uv, .read_on = .exact };
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const coedge = body.coedge(c);
            const a3 = frame.toLocal(body.point(body.coedgeStart(c)));
            const b3 = frame.toLocal(body.point(body.coedgeEnd(c)));
            var piece: Piece = .{ .a = .{ a3[0], a3[1] }, .b = .{ b3[0], b3[1] } };
            switch (body.geometry.curve(body.edge(coedge.edge).curve)) {
                .line => {},
                .circle => |circle| {
                    const centre = frame.toLocal(circle.c);
                    // Counter-clockwise in UV when the circle turns the plane's way and
                    // the coedge runs the circle's way, or neither
                    piece.arc = .{ .centre = .{ centre[0], centre[1] }, .r = circle.r, .ccw = circle.ccwAbout(up, coedge.same_sense) };
                },
                .ellipse, .nurbs => return null,
            }
            count.add(piece);
            if (count.on) return false;
        }
    }
    return count.holds();
}

/// Whether the loops of face `f` wind about `uv`: the angle they sweep about it, a whole
/// number of turns, is not zero (holes wind back). For a face `windsPlanar` does not
/// answer: a curved one, or a planar one with an elliptic or free-form edge. Null when
/// `uv` is on an edge's image to rounding (`sweptAngle`).
fn winds(body: *const Body, f: types.FaceIndex, uv: Vec2, diag: *Diagnostics) Error!?bool {
    const face = body.face(f);
    const surface = body.geometry.surface(face.surface);
    var total: f64 = 0;
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        var first: ?Vec2 = null;
        var last: ?Vec2 = null;
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const coedge = body.coedge(c);
            const edge = body.edge(coedge.edge);
            const image: Image = .{ .body = body, .surface = surface, .box = face.uv_box, .edge = edge, .pcurve = coedge.pcurve, .p = uv };
            const from = if (coedge.same_sense) edge.t0 else edge.t1;
            const to = if (coedge.same_sense) edge.t1 else edge.t0;
            const a = image.at(from);
            const b = image.at(to);
            // The step across the joint from the coedge before (pcurves join within the
            // tolerance, not to the bit)
            if (last) |prev| total += angleBetween(prev, a);
            if (first == null) first = a;
            total += sweptAngle(image, image.shape(), from, to, a, b, 0) orelse return null;
            last = b;
        }
        if (first) |a| if (last) |b| {
            total += angleBetween(b, a);
        };
    }
    return @abs(total) > std.math.pi;
}

/// A coedge's image in the face's UV, relative to the point the winding is about.
const Image = struct {
    body: *const Body,
    surface: surfaces.Surface,
    box: geometry.Box2,
    edge: *const types.Edge,
    pcurve: geometry.PCurveRef,
    p: Vec2,

    /// The image at the edge's parameter `t`, less the point.
    fn at(self: Image, t: f64) Vec2 {
        const uv: Vec2 = if (!self.pcurve.isNone())
            self.body.geometry.pcurve(self.pcurve).eval(t)
        else switch (self.surface) {
            .plane => |plane| plane.project(self.body.geometry.curve(self.edge.curve).eval(t)),
            .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => unwrap(self.surface, self.box, self.surface.project(self.body.geometry.curve(self.edge.curve).eval(t), self.body.tol.approx, NEWTON_STEPS)),
        };
        return vec.sub2(uv, self.p);
    }

    /// What the image is, as far as its pieces' angles are certified: a line's (its
    /// pcurve, or a line on a plane), a conic's (a circle's or an ellipse's, on a plane or
    /// as a circle pcurve: an affine image of a circle in its parameter, its centre less
    /// the point), or sampled (free-form pcurves and curves, and projections onto curved
    /// surfaces, M5).
    fn shape(self: Image) Shape {
        if (!self.pcurve.isNone()) return switch (self.body.geometry.pcurve(self.pcurve)) {
            .line2 => .line,
            .circle2 => |c| .{ .conic = vec.sub2(c.c, self.p) },
            .nurbs2 => .sampled,
        };
        const plane = switch (self.surface) {
            .plane => |plane| plane,
            .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => return .sampled,
        };
        return switch (self.body.geometry.curve(self.edge.curve)) {
            .line => .line,
            .circle => |c| .{ .conic = vec.sub2(plane.project(c.c), self.p) },
            .ellipse => |e| .{ .conic = vec.sub2(plane.project(e.c), self.p) },
            .nurbs => .sampled,
        };
    }
};

const Shape = union(enum) { line, conic: Vec2, sampled };

/// The angle the image sweeps about the origin from parameter `ta` (at `a`) to `tb` (at
/// `b`), halving the piece until its chord's angle is certified to be the piece's; null
/// when no halving within `MAX_DEPTH` certifies it, the origin on the image to rounding.
/// Each angle is measured the short way, in (−π, π], so a measure is off by a whole turn
/// exactly when the image it measures winds past a half turn (a disc's cap of two arcs,
/// the long one winding 2π − 0.2 about a point 0.76 inside the rim, measured −0.2: the
/// 2D chain fuzzer's find dg, 2026-11-22). The certificate, as the mesher's chords take
/// theirs (`mesh/chords.zig`), is a hull of the piece the origin lies outside of, exactly
/// (`orient2d`): the piece lies in it, the hull in a half-plane seen from the origin, so
/// the angle from its one end to its other is the chord's. A line's piece is its own
/// hull. A conic's piece of at most a quarter turn of its parameter lies in the triangle of
/// its ends and its end tangents' meeting point, the image of its middle moved out from
/// the centre by `1/cos` of half its span (an affine map keeps tangents' meetings). A
/// piece and both its halves under a quarter radian, the halves agreeing, held for a
/// circle's pieces and not for a thin ellipse's: from a point near one end of an ellipse
/// 12 to 1, a piece's ends and middle all lay one way while it went round the point, which
/// was put outside (the audit of 2026-11-22, kind 7, site 6). A free-form image keeps
/// that sampled rule until its pieces have hulls of their own (M5).
fn sweptAngle(image: Image, shape: Shape, ta: f64, tb: f64, a: Vec2, b: Vec2, depth: u8) ?f64 {
    const whole = angleBetween(a, b);
    const tm = ta + (tb - ta) / 2;
    const m = image.at(tm);
    switch (shape) {
        .line => if (outsideSegment(a, b)) return whole,
        .conic => |centre| if (@abs(tb - ta) <= CONIC_PIECE) {
            const meet = vec.addScaled2(centre, vec.sub2(m, centre), 1 / @cos((tb - ta) / 2));
            if (outsideTriangle(a, meet, b)) return whole;
        },
        .sampled => {
            const left = angleBetween(a, m);
            const right = angleBetween(m, b);
            const small = @abs(whole) <= PIECE_ANGLE and @abs(left) <= PIECE_ANGLE and @abs(right) <= PIECE_ANGLE;
            if (small and @abs(left + right - whole) <= AGREE) return whole;
        },
    }
    if (depth >= MAX_DEPTH) return null;
    const first = sweptAngle(image, shape, ta, tm, a, m, depth + 1) orelse return null;
    return first + (sweptAngle(image, shape, tm, tb, m, b, depth + 1) orelse return null);
}

/// Whether the origin lies off the segment from `a` to `b`, exactly.
fn outsideSegment(a: Vec2, b: Vec2) bool {
    const o: Vec2 = .{ 0, 0 };
    if (predicates.orient2d(a, b, o) != 0) return true;
    // On its line: off it past an end
    return vec.dot2(a, b) > 0;
}

/// Whether the origin lies outside the triangle `a`, `q`, `b` (on its boundary is not
/// outside), exactly; a flat triangle is its segment.
fn outsideTriangle(a: Vec2, q: Vec2, b: Vec2) bool {
    const o: Vec2 = .{ 0, 0 };
    const turn = predicates.orient2d(a, q, b);
    if (turn == 0) return outsideSegment(a, b) and outsideSegment(a, q) and outsideSegment(q, b);
    for ([_][2]Vec2{ .{ a, q }, .{ q, b }, .{ b, a } }) |side| {
        const s = predicates.orient2d(side[0], side[1], o);
        if (s != 0 and (s > 0) != (turn > 0)) return true;
    }
    return false;
}

/// The signed angle from `a` to `b` about the origin, in (−π, π].
fn angleBetween(a: Vec2, b: Vec2) f64 {
    return trig.atan2(vec.cross2(a, b), vec.dot2(a, b));
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
