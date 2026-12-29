//! The gaps of edges and vertices grown to cover where their curves and points lie (OCCT's
//! `UpdateVertex`, `CorrectCurveOnSurface` and `SameParameter`): one rule for whatever sets
//! or edits an edge's geometry, the boolean's provenance and simplify's edits, and the
//! builders of what an operation makes of its input (the sweeps, a hull, a polyhedron).
//! The margin is on the set side, with D27's band, and the checker stays strict.

const std = @import("std");
const vec = @import("../math/vec.zig");
const diagnostics = @import("../diagnostics.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const nurbs = @import("../geometry/nurbs.zig");
const canonical = @import("../geometry/canonical.zig");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const traverse = @import("traverse.zig");
const check = @import("check.zig");
const Body = body_mod.Body;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// `range` of `curve`, an edge's, its ends moved to its vertices' feet along it, `at` the
/// vertices' points at its start and its end: the one rule for whatever puts a vertex elsewhere
/// than where its edge's range was read, or stretches the two apart. A sweep puts a vertex
/// within the zone of the axis on it, and takes one within the zone of another for that one,
/// and an edge left at the sheet's end stopped short of its vertex or ran past it, the swept
/// face open round it (find sa's class); a map that is no similarity multiplies the miss the
/// ends carried from where the body was made. An end at its vertex to rounding stays as it is.
/// From the end itself, by Newton's steps along the tangent, so a curve that comes near its
/// vertex twice keeps its own end; within a free-form curve's domain, past which it has no
/// point (`splineEndsAtVertices`). An edge no longer than its vertices moved may come out the
/// wrong way round, which the checker names (`edge_range_reversed`).
pub fn endsAtVertices(curve: curves.Curve, range: [2]f64, at: [2]Vec3) [2]f64 {
    const rounding = canonical.roundingAt(@max(vec.length(at[0]), vec.length(at[1])));
    const domain = curve.domain();
    var ends = range;
    for (&ends, at) |*t, p| {
        for (0..geometry.PROJECT_STEPS) |_| {
            const here = curve.sample(t.*);
            const speed = vec.length(here.d1);
            if (!(speed > 0)) break;
            const along = vec.dot(vec.sub(p, here.p), here.d1) / speed;
            if (@abs(along) <= rounding) break;
            const next = t.* + along / speed;
            t.* = if (curve == .nurbs) std.math.clamp(next, domain.t0, domain.t1) else next;
        }
    }
    return ends;
}

/// `endsAtVertices` for a free-form curve whose control points, `points`, are the caller's to
/// move: an end at the curve's own end, or that comes to it with its vertex past it, is put on
/// the vertex by its control point (a clamped curve begins at its first and ends at its last),
/// and the curve with it, by no more than the vertex was moved. A spline ending 0.1 to 0.9 zones
/// beside the axis stopped that far short of its pole, and one trimmed a little less than that
/// before its own end too; one ending as far past the axis, on a slant, cut back to its vertex's
/// foot, ended beside its pole, the solid open there by up to a zone. A prism on a spline, moved
/// 1e6 out and back, missed its corners by that rounding a stretch multiplied.
pub fn splineEndsAtVertices(curve: nurbs.Curve, points: []vec.Vec4, range: [2]f64, at: [2]Vec3) [2]f64 {
    const domain = curve.domain();
    const rounding = canonical.roundingAt(@max(vec.length(at[0]), vec.length(at[1])));
    var ends = endsAtVertices(.{ .nurbs = curve }, range, at);
    for (&ends, range, [2]f64{ domain.t0, domain.t1 }, at, [2]usize{ 0, points.len - 1 }) |*t, was, end, p, i| {
        // Its own end to the rounding of the curve's parameters, which a trim may leave it short by
        const own = @abs(was - end) <= canonical.roundingAt(@max(@abs(domain.t0), @abs(domain.t1)));
        if (!own and t.* != end) continue;
        t.* = end;
        if (vec.distance(vec.project4(points[i]), p) > rounding) points[i] = vec.weighted(p, points[i][3]);
    }
    // The other end's stretch may have moved with it
    return endsAtVertices(.{ .nurbs = curve }, ends, at);
}

/// Vertex `v`'s gap grown to cover its distance from `line` beyond the intersection
/// tolerance, as the checker holds an edge's ends to its curve (`vertex_off_curve`) and OCCT
/// grows a vertex's tolerance to the edges it ends (`UpdateVertex`), on the vertex's own
/// gap: the short-edge collapse (an edge moved from the vertex gone to the one kept; the
/// 10K session on 6007ab01: a hull's edge moved to a box's corner 2.0138e-5 off its line,
/// at a tolerance of 2e-5, with no gap). A vertex the paves put on an edge, and every line
/// edge's ends under a map, take `carryLine`, whose edge carries what passes the zone. The
/// gap covers the distance's rounding (D27's band, `beyondTolerance`): the offset's excess
/// alone fell 9e-17 short of it in the same find. Past the zone, refused
/// (`gap_too_large`), naming `entity` with `label`.
pub fn coverLine(body: *Body, v: types.VertexIndex, line: curves.Line, entity: diagnostics.EntityRef, label: []const u8, diag: *Diagnostics) Error!void {
    const gap = beyondTolerance(body, v, line);
    if (gap <= body.vertex(v).gap) return;
    if (gap > body.tol.zone) return diag.fail(error.Degenerate, .{ .code = .gap_too_large, .entity = entity, .label = label, .measured = gap, .threshold = body.tol.zone });
    body.vertex(v).gap = gap;
}

/// How far vertex `v` lies from `line` beyond the intersection tolerance, with the
/// distance's rounding (D27's band): the checker measures from the line at the vertex's
/// projection, a rounding from `lineOffset` at the coordinates' size. Negative within the
/// tolerance.
fn beyondTolerance(body: *const Body, v: types.VertexIndex, line: curves.Line) f64 {
    const p = body.point(v);
    const offset = canonical.lineOffset(line, p);
    return offset - body.tol.xsect + canonical.Comparison.distance(offset, body.tol.xsect, canonical.magnitude(&.{ p, line.o })).band;
}

/// The gaps of an edge on `line` from vertex `ends[0]` to `ends[1]`, whose gap is
/// `edge_gap` so far, each end of which the paves put on an edge of that line within the
/// tolerance, its gap and the edge's (`incidence.Decider.onEdge`, from the segment between
/// the edge's merged ends): each vertex's gap grown to cover its distance from the line
/// beyond the intersection tolerance, less what the edge already carries, up to the zone,
/// and the rest carried by the edge; returns the edge's gap. The one rule for how far a
/// vertex may lie off its edge's line, as the checker holds an edge's end within the
/// tolerance and both gaps (`vertex_off_curve`): the boolean's builder (a new edge, gap
/// 0), and a map re-measuring every line edge (`coverBody`, the edge's own gap). The paves
/// accepted the vertex on the edge by both gaps: a vertex with a gap on an edge with one
/// may lie past the tolerance and the zone from the line, and held by its own gap alone it
/// was refused, by the builder (audit B's B23; Leo 2026-11-28: a gap the paves accepted is
/// carried, not measured again) and by any move of the result, the identity included
/// (`coverLine` in `coverBody`, the audit of 2026-12-06, E3; OCCT's
/// `ShapeFix_Edge::FixVertexTolerance` grows the edge's or the vertex's tolerance and
/// never refuses a shape that was valid). Taken over both ends at once, so neither end's
/// order decides the other's gap; `coverEdge` then raises the ends to the edge's gap
/// (`gap_order`). Past what the two gaps hold, the tolerance and twice the zone, refused
/// (`gap_too_large`), naming the farther end's entry of `entities` with `label`: the paves
/// measure from the segment between the edge's merged ends, the result keeps the line
/// (D28), and an end gapped off the line moves the segment off it by up to its own reach.
pub fn carryLine(body: *Body, ends: [2]types.VertexIndex, line: curves.Line, edge_gap: f64, entities: [2]diagnostics.EntityRef, label: []const u8, diag: *Diagnostics) Error!f64 {
    const zone = body.tol.zone;
    var needed: [2]f64 = undefined;
    var gap: f64 = edge_gap;
    for (ends, &needed) |v, *n| {
        n.* = beyondTolerance(body, v, line);
        gap = @max(gap, n.* - zone);
    }
    const farther: usize = if (needed[1] > needed[0]) 1 else 0;
    if (gap > zone) return diag.fail(error.Degenerate, .{ .code = .gap_too_large, .entity = entities[farther], .label = label, .measured = needed[farther], .threshold = 2 * zone });
    for (ends, needed) |v, n| body.vertex(v).gap = @max(body.vertex(v).gap, @min(n - edge_gap, zone));
    return gap;
}

/// What `coverEdge` takes an edge's distance from its faces for.
pub const Record = union(enum) {
    /// The operation decided the edge lies on its faces by that distance, within the tolerance:
    /// the paves each corner of a boolean's faces, whose edges keep their sources' lines (D28),
    /// and simplification each edge it moves. The distance is the record.
    accepted,
    /// The maker said how far when it chose the edge's line and its faces' surfaces
    /// (`sew.EdgeSpec.off`, `sew.FaceSpec.off`): the record is the distance, no more than was said.
    /// One past it is a fault of the maker's, left to the checker to name.
    declared,
    /// A move, which decides nothing, takes the edge from this body, its lengths times `factor`:
    /// the record is the distance now, no more than it was there. An edge's record there is
    /// `factor` of it already, and holds it but for the rounding, which was not recorded: that
    /// edge is measured there, no farther than its record and the rounding let it lie. Each move
    /// measures again, so no number of them adds up to a distance nothing records.
    moved: struct { from: *const Body, factor: f64 },
};

/// How far edge `e` of `was` lay off its faces, no farther than it was recorded and the checker
/// lets pass unrecorded.
fn offBefore(was: *const Body, e: types.EdgeIndex) f64 {
    var off: f64 = 0;
    for (traverse.coedgesOfEdge(was, e)) |c| {
        if (c != .none) off = @max(off, check.offFace(was, c));
    }
    return @min(off, was.edge(e).off_face + check.offUnrecorded(was.tol));
}

/// Edge `e`'s gap grown to cover its line's height over each of its faces' planes past the
/// intersection tolerance, measured at its two ends (a line's height over a plane is
/// linear, so its ends bound it), with the height's rounding (D27's band, at the size of
/// the line's origin, the end and the plane's: the checker measures the same distance
/// another way, projecting points along the edge onto the face, and a gap of the height as
/// the plane gave it left an edge 5.5e-16 off its face, find bx), and its end vertices'
/// gaps grown to the edge's, as the checker orders them (`gap_order`; OCCT's
/// `UpdateVertex`). The one rule for an edge's gap wherever its line, range or ends are
/// set: the builder's provenance (`pipeline.coverFaces`, OCCT's `CorrectCurveOnSurface`),
/// and every later edit of an edge, a run joined into one edge (`joinRun`) and the edges
/// moved to the vertex a short edge collapsed into (`collapseShortEdges`): measured where
/// the edge ends up, not carried over from the pieces it came from or the ends it had, as
/// OCCT re-validates tolerances after `UnifySameDomain` or ShapeFix (the audit of
/// 2026-11-22: a joined edge took its largest piece's gap while the run's other end kept
/// its own, smaller, and the boolean's result failed its check). Past the zone, refused
/// (`gap_too_large`). On a curved face, an edge of any curve is covered for its pcurve's
/// lift beyond the approximation tolerance, measured at the samples the checker holds it
/// at (`check.pcurveLift`, `pcurve_off_edge`), as OCCT's `SameParameter` grows an edge's
/// tolerance to its pcurves: a sheet's vertex off its arc's circle within the zone, swept,
/// made an edge through the vertex (a line extruded, a circle revolved) whose pcurve at
/// the arc's end lifted onto the arc's surface, the vertex's offset away, and a valid
/// sheet's sweep failed its check (batch E's probe, cr, 2026-11-22).
///
/// The edge's record of how far it lies off its faces (`Edge.off_face`) is what the checker
/// measures (`check.offFace`), as `record` says of what decided it. The gap reads other measures,
/// as the rules it answers do: an end's height with the rounding of that end, where the record is
/// the farther end's, and a pcurve's lift, which is no less than the edge's distance from the face
/// and may be more.
pub fn coverEdge(body: *Body, e: types.EdgeIndex, record: Record, diag: *Diagnostics) Error!void {
    const tol = body.tol;
    const edge = body.edge(e);
    const curve = body.geometry.curve(edge.curve);
    var gap = edge.gap;
    var off: f64 = 0;
    // Said to lie on its faces, but for the rounding a sweep's copy of a curve ends off it by, an
    // edge is recorded so, whatever it measures
    const measured = record != .declared or !check.onFace(tol, edge.off_face);
    for (traverse.coedgesOfEdge(body, e)) |c| {
        if (c == .none) continue;
        const coedge = body.coedge(c);
        const face = body.face(body.loop(coedge.loop).face);
        const lift = check.pcurveLift(body, c);
        // Within what the pcurve lifts by, where there is one: measured only where that is a
        // distance to record
        if (measured and (coedge.pcurve.isNone() or !check.onFace(tol, lift))) off = @max(off, check.offFace(body, c));
        switch (face.surface.kind) {
            .plane => if (curve == .line) {
                const line = curve.line;
                const plane = body.geometry.planes.items[face.surface.index];
                for ([_]f64{ edge.t0, edge.t1 }) |t| {
                    const end = line.eval(t);
                    const height = @abs(plane.height(end));
                    const rounding = canonical.Comparison.distance(height, tol.xsect, canonical.magnitude(&.{ line.o, end, plane.frame.origin })).band;
                    gap = @max(gap, height + rounding - tol.xsect);
                }
            },
            .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => if (!coedge.pcurve.isNone()) {
                const rounding = canonical.Comparison.distance(lift, tol.approx, canonical.magnitude(&.{ curve.eval(edge.t0), curve.eval(edge.t1) })).band;
                gap = @max(gap, lift + rounding - tol.approx);
            },
        }
    }
    if (gap > tol.zone) return diag.fail(error.Degenerate, .{ .code = .gap_too_large, .entity = .of(.edge, @backingInt(e)), .label = "an edge whose line leaves its faces' planes past the intersection tolerance by", .measured = gap, .threshold = tol.zone });
    edge.gap = gap;
    const recorded = if (check.onFace(tol, off)) 0 else switch (record) {
        .accepted => off,
        .declared => @min(edge.off_face, off),
        .moved => |m| if (off <= edge.off_face) off else @min(m.factor * offBefore(m.from, e), off),
    };
    edge.off_face = if (check.onFace(tol, recorded)) 0 else recorded;
    for ([_]types.VertexIndex{ edge.start, edge.end }) |v| body.vertex(v).gap = @max(body.vertex(v).gap, gap);
}

/// Every live edge of `body` and its ends re-measured where they now lie: the ends of an
/// edge on a line by `carryLine` with the edge's own gap (a vertex up to the zone off it,
/// the rest on the edge, as the boolean's builder put it), each edge by `coverEdge`. The rule for a body whose
/// coordinates all changed at once (`construct/transform`): a rigid move far out rounds
/// every point, line and plane at the new size, and the gaps set with D27's band at the
/// old size do not cover it (audit 2's item 4: a union whose edge lay within the
/// intersection tolerance of a sloped face, 2e-4 to rounding at coordinates of 200, moved
/// 3e5 out had it 1e-11 past). OCCT moves a shape by a `TopLoc_Location`, never rounding
/// its geometry, and re-validates its tolerances where an edit changes geometry (ShapeFix);
/// a map here rewrites the coordinates, so it re-measures, with the band at the size it
/// left them. Gaps only grow; past the zone, refused (`gap_too_large`).
///
/// `record` says what is known of the edges' distances from their faces, as `coverEdge` takes it.
pub fn coverBody(body: *Body, record: Record, diag: *Diagnostics) Error!void {
    for (body.edges.items, 0..) |edge, i| {
        if (edge.flags.tombstone) continue;
        const e = types.EdgeIndex.of(i);
        if (edge.curve.kind == .line) {
            const line = body.geometry.lines.items[edge.curve.index];
            const ends = [2]types.VertexIndex{ edge.start, edge.end };
            body.edge(e).gap = try carryLine(body, ends, line, edge.gap, .{ .of(.vertex, @backingInt(ends[0])), .of(.vertex, @backingInt(ends[1])) }, "a vertex the map left off its edge's line past the intersection tolerance and both gaps by", diag);
        }
        try coverEdge(body, e, record, diag);
    }
}

/// Helpers for tests, here so every test file reads one of them.
pub const tests = struct {
    /// Every live edge of `body` given as its record how far it lies off its faces
    /// (`Edge.off_face`), no gap changed: for a test that bends a body by hand as an operation
    /// that accepts the distance would leave it, or reads one written before there was a record.
    pub fn recordOff(body: *Body) void {
        for (body.edges.items, 0..) |*edge, i| {
            if (edge.flags.tombstone) continue;
            edge.off_face = 0;
            for (traverse.coedgesOfEdge(body, .of(i))) |c| {
                if (c != .none) edge.off_face = @max(edge.off_face, check.offFace(body, c));
            }
        }
    }
};
