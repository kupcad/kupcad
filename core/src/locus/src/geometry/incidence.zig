//! When one thing lies on another (docs/architecture.md §3, §7.4): the one place the
//! tolerant "on" is written, for the boolean's paves, its classification and
//! simplification, and the rules that check a body (OCCT's `IntTools_Context`, one service
//! every stage and the checker ask; Hoffmann, Geometric and Solid Modeling pp. 81–91: a
//! geometric question is asked once, and what follows from the answer is derived from it,
//! never measured again).
//!
//! A vertex reaches as far as the intersection tolerance and its gap (`reach`), measured
//! at the vertex's point: it is on a plane or a curve within that of it, and two vertices
//! are one within the tolerance and both gaps. An edge reaches by its gap too, the larger
//! of its end vertices' (`edgeGap`: its curve lies within them of the segment between
//! their points): a vertex is on an edge, or a face's boundary there, within the tolerance,
//! its gap and the edge's (`onEdge`), and two edges meet within the tolerance and both
//! edges' gaps (`edgesMeet`), as two things interfere within the tolerance and the sum of
//! their gaps (architecture §7.1; OCCT's Tol(V) + Tol(E), Tol(E1) + Tol(E2)), an edge
//! measured by the segment between its end vertices' points; its curve itself, which a
//! face's boundary is, needs no widening (`onCurve`). The paves
//! measured an edge's crossing against the tolerance alone while a face was in another's
//! plane by its corners' gaps (Leo, 2026-11-16: the 10K session's find af). An edge lies in
//! a plane when both its end vertices are on it (a line; a curved edge's curve between
//! them too), a face when every vertex of it is. A distance within rounding of its limit is
//! neither (D27, `canonical.Verdict.at_tolerance`): the caller refuses it, the boolean and
//! the rules that check a body that exists alike (`intersect/planar_faces.zig`'s `place`
//! and `onPlaneOf`, Leo, 2026-11-26: taken for within there, a body moved far, its
//! distances rounded into the band, read as overlapping itself where in place it did not,
//! the solids oracle's finds dt and dy). Only a warning, which decides nothing, takes the
//! plain comparison (`holds`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const canonical = @import("canonical.zig");
const curves = @import("curves.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

pub const Verdict = canonical.Verdict;

/// The square of the least sine of the angle a triangle's normal is crossed at in floats
/// (`CornersPlane.through`): two sides within 30° of one line leave the cross product more
/// than twice its rounding, and the exact one is taken.
const SQUARE_ENOUGH: f64 = 0.25;
/// What a height over a plane through three corners is good to, in ulps of the farthest of
/// the point and the corners from each other and of the largest coordinate: the normal's
/// rounding (its two sides', each product's and the length's, over the sine), the offset's
/// and the middle's. Well under D27's band (`canonical.AT_TOLERANCE_ULPS`).
pub const HEIGHT_ULPS: f64 = 12;

/// How far a vertex with gap `gap` reaches: the intersection tolerance and its gap.
pub fn reach(tol: Tolerance, gap: f64) f64 {
    return tol.xsect + gap;
}

/// How far two things with gaps `gap_a` and `gap_b` (two vertices, a vertex and an edge,
/// two edges: `edgeGap`) reach each other: the intersection tolerance and both gaps, the
/// gaps summed first, `xsect + (a + b)`, so the limit is the same bit for bit whichever is
/// given first (a sum of two terms commutes). Summed in the order given, `(xsect + a) + b`
/// rounded otherwise swapped: two vertices with gaps 9e-6 and 6e-6 had the limits 3.5e-5
/// and 3.5000000000000004e-5, and 3.500000001421086e-5 apart were apart one way round and
/// at the tolerance the other (the symmetry audit of 2026-12-10, find C). Every limit of
/// two gaps is this one, decided (`Decider`) or reported against.
pub fn jointReach(tol: Tolerance, gap_a: f64, gap_b: f64) f64 {
    return tol.xsect + (gap_a + gap_b);
}

/// How far an edge reaches beyond the tolerance: the larger of its end vertices' gaps
/// (`gap_start`, `gap_end`), within which the edge lies of the segment between their
/// points all along. A boolean's result can hold its line, the record its pieces keep,
/// the tolerance off that segment, so the paves read both (`pave.Filler.onEdgeVerdict`).
pub fn edgeGap(gap_start: f64, gap_end: f64) f64 {
    return @max(gap_start, gap_end);
}

/// How far `q` lies from the segment between `p0` and `p1`, an edge's end vertices' points
/// (the edge as the paves cut it), measured from the end nearer `q` (`segmentFoot`): past
/// an end, from that end's point. The segment's reading of a vertex on an edge
/// (`Decider.onEdgeOrLine`), its reach round its ends as along it, as the line's reading
/// reaches round its ends' feet (`lineDistance`; OCCT's edge tolerance tube closes round
/// the edge's ends). Read as unbounded past an end, the end left to the end vertex
/// alone, the edge's reach (its ends' larger gap) passed the end vertex's where that end's
/// gap is the smaller, and a point beside the end was on the edge or not by the rounding
/// of its foot past it (find ih, `pave.Filler.stripAt`).
pub fn segmentDistance(p0: Vec3, p1: Vec3, q: Vec3) f64 {
    return vec.distance(q, segmentFoot(p0, p1, q));
}

/// The point of the segment between `p0` and `p1` nearest `q` (`segmentDistance`'s),
/// measured from the end nearer `q`, and from both, their feet's middle, where `q` is as
/// near each (a sum and a halving round alike in either order and negated). A reference
/// that moves with the geometry: the squared distances that choose it are the same to the
/// last bit however the segment runs, mirrored or turned a quarter, where the lesser end
/// by x, then y, then z (`lesserFirst`) was the other end mirrored, and a point 2e-5 and a
/// band off an edge read apart in place and `at_tolerance` mirrored in x (the symmetry
/// audit of 2026-12-10, find A). From the nearer end the foot is at most halfway along
/// (the least lever of either end), and past an end it is that end's point, unrounded.
pub fn segmentFoot(p0: Vec3, p1: Vec3, q: Vec3) Vec3 {
    const d0 = vec.distanceSq(q, p0);
    const d1 = vec.distanceSq(q, p1);
    if (d0 < d1) return footFrom(p0, p1, q);
    if (d1 < d0) return footFrom(p1, p0, q);
    return vec.scale(vec.add(footFrom(p0, p1, q), footFrom(p1, p0, q)), 0.5);
}

/// Where the segment between `p0` and `p1` crosses a plane, `h0` and `h1` their signed
/// heights over it (of opposite signs): interpolated from the end nearer the plane, and
/// from both, their crossings' middle, where the two are as near (`segmentFoot`'s
/// reference: the heights that choose it are the same to the last bit whichever end the
/// segment starts at, mirrored or turned). From the end given first the point rounded with
/// the edge's direction: a wall's upright edge 2.5 long crossing a hull's face put the
/// crossing 2 ulps apart in z as the edge ran up or down, a section's line through it and
/// a vertex 5e-5 across the wall carried that 1.8e-11 to a run 1.75 long, and the chain's
/// area moved 9.4e-12 with its operands renumbered (find kr, the locus_solids session on
/// 9b422198). From the nearer end the lever is at most a half. The heights must differ,
/// of opposite signs or one of them zero: equal heights, both zero among them, divide by
/// zero. Callers ask only for an edge whose ends lie either side of the plane (pave's
/// `(h0 < 0) == (h1 < 0)` skipped, the slice's ends' sides, `Section.cutOf`).
pub fn planeCrossing(p0: Vec3, h0: f64, p1: Vec3, h1: f64) Vec3 {
    const a0 = @abs(h0);
    const a1 = @abs(h1);
    if (a0 < a1) return vec.lerp(p0, p1, h0 / (h0 - h1));
    if (a1 < a0) return vec.lerp(p1, p0, h1 / (h1 - h0));
    return vec.scale(vec.add(vec.lerp(p0, p1, h0 / (h0 - h1)), vec.lerp(p1, p0, h1 / (h1 - h0))), 0.5);
}

/// The plane through a triangle's three corners, and a point's height over it: the one
/// reading of it (the hull's, `distance.closestOnTriangle`'s, the plane a polyhedron's
/// triangle asks for), good to `HEIGHT_ULPS` of the point's distance and its size however
/// thin the triangle: the exact turn of the three and the point over the normal's length,
/// taken as the point's offset along the normal. The normal is crossed at the corner across
/// from the longest side, whose two sides are the shortest and meet at the widest angle, so
/// a needle's is as good as any; where they lie near one line (`SQUARE_ENOUGH`), or two
/// sides tie for the longest, it is the exact one rounded (`predicates.planeNormal`).
/// Crossed at the corner given first, a triangle 1e5 long and 1e-2 wide read heights 8
/// zones off: the hull indexed a face that was not there, left points three zones outside
/// itself and refused sound ones, and a triangle's nearest point was 58 zones off at 1e-4
/// wide (the rounding audit of 2026-12-27, D1 and D6). `predicates.orient3d`'s value over
/// the length does not serve: its sign alone is exact. The same to the last bit whichever
/// corner is first, and negated run the other way or mirrored.
pub const CornersPlane = struct {
    /// A point of the triangle: the corner the normal is crossed at, or the corners' middle.
    on: Vec3,
    /// Unit; the corners run counter-clockwise about it.
    normal: Vec3,

    /// Null when the corners lie on one line, exactly.
    pub fn through(t: [3]Vec3) ?CornersPlane {
        // Each side by the corner across from it
        const across: [3]Vec3 = .{ vec.sub(t[2], t[1]), vec.sub(t[0], t[2]), vec.sub(t[1], t[0]) };
        const lens: [3]f64 = .{ vec.lengthSq(across[0]), vec.lengthSq(across[1]), vec.lengthSq(across[2]) };
        for (0..3) |i| {
            const j = (i + 1) % 3;
            const k = (i + 2) % 3;
            if (!(lens[i] > lens[j] and lens[i] > lens[k])) continue;
            const n = vec.cross(across[j], across[k]);
            if (!(vec.lengthSq(n) >= SQUARE_ENOUGH * lens[j] * lens[k])) break;
            return .{ .on = t[i], .normal = vec.normalized(n) orelse break };
        }
        const normal = vec.normalized(predicates.planeNormal(t[0], t[1], t[2])) orelse return null;
        var on: Vec3 = undefined;
        var partials: [3]f64 = undefined;
        for (&on, 0..) |*x, k| x.* = predicates.roundedSum(&.{ t[0][k], t[1][k], t[2][k] }, &partials) / 3;
        return .{ .on = on, .normal = normal };
    }

    /// The signed height of `p` over the plane.
    pub fn height(self: CornersPlane, p: Vec3) f64 {
        return vec.dot(vec.sub(p, self.on), self.normal);
    }
};

/// The foot of `q` on the segment from `from` to `to`, measured from `from`.
fn footFrom(from: Vec3, to: Vec3, q: Vec3) Vec3 {
    const d = vec.sub(to, from);
    const len_sq = vec.lengthSq(d);
    const s = if (len_sq == 0) 0 else std.math.clamp(vec.dot(vec.sub(q, from), d) / len_sq, 0, 1);
    return vec.addScaled(from, d, s);
}

/// How far `q` lies from the segment between `a` and `b` in a plane: `segmentDistance` in
/// 2D, from the end nearer `q` (`segmentFoot2`). The one 2D segment distance (the audit of
/// 2026-12-14, O3-b): measured from the first end given, or from the lesser by x then y,
/// it changed in its last bits with the segment reversed or mirrored (three in four of
/// random points 2e-5 off a segment), and a decision at D27's band (`pave`'s gaps in a
/// plane, a sketch's runs) was made in place and refused mirrored, find A's class in the
/// plane.
pub fn segmentDistance2(a: Vec2, b: Vec2, q: Vec2) f64 {
    return vec.distance2(q, segmentFoot2(a, b, q));
}

/// The point of the segment between `a` and `b` nearest `q` in a plane: `segmentFoot` in
/// 2D, from the end nearer `q`, and from both, their feet's middle, where `q` is as near
/// each.
pub fn segmentFoot2(a: Vec2, b: Vec2, q: Vec2) Vec2 {
    const d0 = vec.distanceSq2(q, a);
    const d1 = vec.distanceSq2(q, b);
    if (d0 < d1) return footFrom2(a, b, q);
    if (d1 < d0) return footFrom2(b, a, q);
    return vec.scale2(vec.add2(footFrom2(a, b, q), footFrom2(b, a, q)), 0.5);
}

/// The foot of `q` on the segment from `from` to `to` in a plane, measured from `from`.
fn footFrom2(from: Vec2, to: Vec2, q: Vec2) Vec2 {
    const d = vec.sub2(to, from);
    const len_sq = vec.lengthSq2(d);
    const s = if (len_sq == 0) 0 else std.math.clamp(vec.dot2(vec.sub2(q, from), d) / len_sq, 0, 1);
    return vec.addScaled2(from, d, s);
}

/// `a` and `b`, the lesser first by x, then y, then z (`planar_faces.pointBefore`'s
/// order): the same pair whichever is given first. An order of coordinates, which a mirror
/// or a turn reverses: a measure that decides takes its reference from the geometry
/// instead (`segmentFoot`'s and `segmentsNearest`'s, the end nearer the point).
pub fn lesserFirst(a: Vec3, b: Vec3) [2]Vec3 {
    for (0..3) |i| if (a[i] != b[i]) return if (b[i] < a[i]) .{ b, a } else .{ a, b };
    return .{ a, b };
}

/// How far `q` lies from `line`, an edge's, between the feet on it of `p0` and `p1`, the
/// edge's end vertices' points (`segmentDistance`'s range on the record its pieces keep,
/// D28).
pub fn lineDistance(line: curves.Line, p0: Vec3, p1: Vec3, q: Vec3) f64 {
    const range = lineRange(line, p0, p1);
    return vec.distance(q, line.eval(std.math.clamp(line.project(q), range[0], range[1])));
}

/// The range of `line`, an edge's, that `lineDistance` reads: between the feet on it of
/// `p0` and `p1`, the edge's end vertices' points, the lesser parameter first. What a
/// search for the edge's pairs boxes besides the vertices (`overlap.nearest`).
pub fn lineRange(line: curves.Line, p0: Vec3, p1: Vec3) [2]f64 {
    const t0 = line.project(p0);
    const t1 = line.project(p1);
    return .{ @min(t0, t1), @max(t0, t1) };
}

/// The limits of the two readings of a point with gap `gap` against a straight edge with
/// gap `edge_gap` (`edgeGap`), at the reach `base` (the tolerance for the paves'
/// `Decider.onEdgeOrLine`, twice it for a minimum feature size, `overlap.nearest`): the
/// segment between the edge's vertices' points (`segmentDistance`) within `base`, the
/// point's gap and the edge's (`jointReach`'s sum), and the edge's line between their feet
/// (`lineDistance`) within `base` and the point's gap (`reach`'s). Either reading within
/// its limit holds (`canonical.either`): the one rule of a point near a straight edge,
/// Leo, 2026-12-22 (find kz).
pub const EdgeLimits = struct { chord: f64, line: f64 };

pub fn edgeLimits(base: f64, gap: f64, edge_gap: f64) EdgeLimits {
    return .{ .chord = base + (gap + edge_gap), .line = base + gap };
}

/// Whether two lines of directions `d` and `e` are parallel to rounding: the cross product
/// zero to its own rounding, D27's band at the size of its terms (`canonical.roundingAt` of
/// `|d|·|e|`, a sine under 64 ε). By the closed form's denominator `|d|²|e|² − (d·e)²` edges
/// under about 1e-10 rad apart were parallel, and their crossing lost (the audit of
/// 2026-12-07, pave `PARALLEL`). The same with the lines swapped, either reversed, mirrored
/// or turned a quarter.
pub fn parallelLines(d: Vec3, e: Vec3) bool {
    const n = vec.cross(d, e);
    const band = canonical.roundingAt(1);
    return !(vec.dot(n, n) > band * band * vec.dot(d, d) * vec.dot(e, e));
}

/// The nearest points of two segments (`segmentsNearest`): `p` on the first, `q` on the
/// second, `distance` apart; `parallel` when their lines are parallel to rounding
/// (`parallelLines`), where the nearest points are an end's and the segments' crossing has
/// no answer.
pub const SegmentsNear = struct { p: Vec3, q: Vec3, distance: f64, parallel: bool };

/// The nearest points of the segments between `a0` and `a1` and between `b0` and `b1`:
/// the least of their common perpendicular, only where it meets both strictly inside
/// them (`commonPerpendicular`), and each segment's ends against the other segment (its
/// nearest point there, clamped to an end), the four sides of the parameter square, where
/// the least lies when not inside it (as OCCT's `Extrema_ExtCC` adds the trimmed curves'
/// bounds to the extrema of their lines). Every candidate is a point of one segment and its
/// foot on the other, so none is nearer than the least. The least is good to a few ulps of the
/// segments' size at any angle over the parallel limit (`parallelLines`, a sine of 64 ε); under
/// it their crossing is not asked, and an end's distance is over it by up to that sine times half
/// the shorter's length: 64 ulps of the size where they cross at their middles about the origin,
/// 46.5 the most met among random ones.
///
/// Every reference moves with the geometry, an end the nearer of two or both ends' middle
/// (`segmentFoot`). The candidates the least ties exactly (a rounding's coincidence; the
/// least itself is unique for segments not parallel) are taken together, at their centroid
/// on each segment, each coordinate summed correctly rounded (`predicates.roundedSum`), as
/// simplify's `settle` collapses a tied cluster: so the result is the same bit for bit with
/// the segments swapped (its points swapped), either run the other way, or the whole
/// mirrored or turned a quarter about z.
pub fn segmentsNearest(a0: Vec3, a1: Vec3, b0: Vec3, b1: Vec3) SegmentsNear {
    // At most the common perpendicular and the four ends
    var candidates: [5][2]Vec3 = .{
        .{ a0, segmentFoot(b0, b1, a0) },
        .{ a1, segmentFoot(b0, b1, a1) },
        .{ segmentFoot(a0, a1, b0), b0 },
        .{ segmentFoot(a0, a1, b1), b1 },
        undefined,
    };
    var n: usize = 4;
    const parallel = parallelLines(vec.sub(a1, a0), vec.sub(b1, b0));
    if (if (parallel) null else perpendicularOf(a0, a1, b0, b1)) |c| {
        candidates[n] = c;
        n += 1;
    }
    const near = nearestOf(candidates[0..n]);
    return .{ .p = near.pair[0], .q = near.pair[1], .distance = near.distance, .parallel = parallel };
}

/// The common perpendicular of the segments between `a0` and `a1` and between `b0` and
/// `b1` where it meets both strictly inside them, its foot on the first first; null where
/// it meets either outside, or the two are parallel to rounding or a point: the least
/// distance of the two is then at an end of one of them. Read across each segment in turn
/// (`acrossFrom`), the nearer pair taken, so neither the arguments' order nor a segment's
/// direction nor a mirror or a quarter turn rounds it.
///
/// Solved for the two feet's parameters along the lines, by the cross product about the
/// segments' middles, each was rounded apart by ε over the lines' angle: the two points
/// did not correspond, and two segments 1e5 long and 1e-7 rad apart measured 18 zones
/// more than they are, 270 at 1e6, one of 1e4 0.76 (find od, the rounding audit's D7; to
/// foot one of the points on the other line again left 16 at 1e5).
pub fn commonPerpendicular(a0: Vec3, a1: Vec3, b0: Vec3, b1: Vec3) ?[2]Vec3 {
    return if (parallelLines(vec.sub(a1, a0), vec.sub(b1, b0))) null else perpendicularOf(a0, a1, b0, b1);
}

/// `commonPerpendicular` of segments known not to be parallel.
fn perpendicularOf(a0: Vec3, a1: Vec3, b0: Vec3, b1: Vec3) ?[2]Vec3 {
    const by_b = acrossFrom(b0, b1, a0, a1);
    const x = acrossFrom(a0, a1, b0, b1) orelse return by_b;
    const by_a: [2]Vec3 = .{ x[1], x[0] };
    return nearestOf(&.{ by_a, by_b orelse return by_a }).pair;
}

/// The point of the segment between `b0` and `b1` nearest the line through `a0` and `a1`,
/// and its foot on that line, the point of `b` first; null where either is not strictly
/// inside its segment. How far a point of `b` is off that line, as a vector across it, is
/// linear along `b`: it is measured at `b`'s two ends, each from the end of `a` nearer it
/// (`offsetAcross`), short vectors however long the segments are, and the point is where
/// the line between them passes nearest 0, one division, from the end less far off.
fn acrossFrom(a0: Vec3, a1: Vec3, b0: Vec3, b1: Vec3) ?[2]Vec3 {
    const x = offsetAcross(a0, a1, b0);
    const y = offsetAcross(a0, a1, b1);
    const from0 = strictlyAlong(x, y, .{ 0, 0, 0 });
    const from1 = strictlyAlong(y, x, .{ 0, 0, 0 });
    const x2 = vec.lengthSq(x);
    const y2 = vec.lengthSq(y);
    const d = vec.sub(b1, b0);
    const q = if (x2 < y2)
        vec.addScaled(b0, d, from0 orelse return null)
    else if (y2 < x2)
        vec.addScaled(b1, d, -(from1 orelse return null))
    else
        vec.scale(vec.add(vec.addScaled(b0, d, from0 orelse return null), vec.addScaled(b1, d, -(from1 orelse return null))), 0.5);
    if (strictlyAlong(a0, a1, q) == null or strictlyAlong(a1, a0, q) == null) return null;
    return .{ q, segmentFoot(a0, a1, q) };
}

/// How far `q` is off the line through `a0` and `a1`, as a vector across it, measured from
/// the end nearer `q`, and from both, their middle, where `q` is as near each.
fn offsetAcross(a0: Vec3, a1: Vec3, q: Vec3) Vec3 {
    const d = vec.sub(a1, a0);
    const len_sq = vec.lengthSq(d);
    const w0 = vec.sub(q, a0);
    const w1 = vec.sub(q, a1);
    const d0 = vec.lengthSq(w0);
    const d1 = vec.lengthSq(w1);
    const o0 = vec.addScaled(w0, d, -(vec.dot(w0, d) / len_sq));
    if (d0 < d1) return o0;
    const o1 = vec.addScaled(w1, d, -(vec.dot(w1, d) / len_sq));
    if (d1 < d0) return o1;
    return vec.scale(vec.add(o0, o1), 0.5);
}

/// The parameter from `from` (0) to `to` (1) of the foot of `q` on their line, where it is
/// strictly between them.
fn strictlyAlong(from: Vec3, to: Vec3, q: Vec3) ?f64 {
    const d = vec.sub(to, from);
    const s = vec.dot(vec.sub(q, from), d) / vec.lengthSq(d);
    return if (s > 0 and s < 1) s else null;
}

/// The least distance of `pairs` (five at most) and the pair that far apart; of several exactly
/// as near, the centroid of the distinct ones, each side's.
fn nearestOf(pairs: []const [2]Vec3) struct { pair: [2]Vec3, distance: f64 } {
    var least = std.math.inf(f64);
    for (pairs) |c| least = @min(least, vec.distance(c[0], c[1]));
    var tied: [5][2]Vec3 = undefined;
    var m: usize = 0;
    for (pairs) |c| {
        if (vec.distance(c[0], c[1]) > least) continue;
        const seen = for (tied[0..m]) |t| {
            if (samePoint(t[0], c[0]) and samePoint(t[1], c[1])) break true;
        } else false;
        if (seen) continue;
        tied[m] = c;
        m += 1;
    }
    if (m == 1) return .{ .pair = tied[0], .distance = least };
    var centroid: [2]Vec3 = undefined;
    var values: [5]f64 = undefined;
    var partials: [5]f64 = undefined;
    for (0..2) |side| for (0..3) |axis| {
        for (tied[0..m], values[0..m]) |t, *v| v.* = t[side][axis];
        centroid[side][axis] = predicates.roundedSum(values[0..m], &partials) / @as(f64, @floatFromInt(m));
    };
    return .{ .pair = centroid, .distance = least };
}

/// `a` and `b` the same point (0 and −0 alike).
fn samePoint(a: Vec3, b: Vec3) bool {
    return a[0] == b[0] and a[1] == b[1] and a[2] == b[2];
}

/// The decisions at a tolerance, for coordinates of size `scale` at most (what their
/// distances are rounded at).
pub const Decider = struct {
    tol: Tolerance,
    scale: f64,

    /// The widest band a decision here has about its limit: the farthest limit is two
    /// vertices' (the tolerance and two gaps, each the zone at most). What a search must
    /// reach beyond a limit to see every distance the limit decides.
    pub fn band(self: Decider) f64 {
        return canonical.Comparison.distance(0, self.tol.xsect + 2 * self.tol.zone, self.scale).band;
    }

    /// The decisions for coordinates of `size` too. A distance is rounded at
    /// the largest number it is computed from: a point's from a long edge near the origin, at
    /// the edge's far end. Read at the point alone, the band was 5e4 times under the
    /// rounding of the distance from an edge 1e5 long, and a point at its limit was decided
    /// by it (the rounding audit of 2026-12-27, D10).
    pub fn sized(self: Decider, size: f64) Decider {
        return .{ .tol = self.tol, .scale = @max(self.scale, size) };
    }

    /// How far a search must reach to see every distance `within` decides against `limit`
    /// as not apart: the limit and its band.
    pub fn reachOf(self: Decider, limit: f64) f64 {
        return limit + canonical.Comparison.distance(0, limit, self.scale).band;
    }

    /// `d ≤ limit`, at the tolerance when `d` is within rounding of `limit`.
    pub fn within(self: Decider, d: f64, limit: f64) Verdict {
        return canonical.verdict(&.{canonical.Comparison.distance(d, limit, self.scale)});
    }

    /// A vertex with gap `gap`, `height` from a plane, on it.
    pub fn onPlane(self: Decider, height: f64, gap: f64) Verdict {
        return canonical.verdict(&.{self.heightOnPlane(height, gap)});
    }

    /// The comparison `onPlane` decides: a point reaching `gap` beyond the tolerance
    /// (`reach`), `height` from a plane, against that reach, banded at the scale here
    /// (D27). For callers that fold several (a `Tally`) or name the farthest: a line's feet
    /// (`lineOnPlane`) and a coplanar group's points against its planes
    /// (`pipeline.Provenance.representative`, `middleHolds`).
    pub fn heightOnPlane(self: Decider, height: f64, gap: f64) canonical.Comparison {
        return canonical.Comparison.distance(@abs(height), reach(self.tol, gap), self.scale);
    }

    /// A vertex with gap `gap`, `distance` from a curve or a face's boundary (the edges'
    /// curves themselves, which their end vertices' gaps do not widen: those are the
    /// segments' between the vertices' points, `onEdge`), on it.
    pub fn onCurve(self: Decider, distance: f64, gap: f64) Verdict {
        return self.within(distance, reach(self.tol, gap));
    }

    /// A vertex with gap `gap`, `distance` from an edge with gap `edge_gap` (`edgeGap`), on
    /// it (`jointReach`).
    pub fn onEdge(self: Decider, distance: f64, gap: f64, edge_gap: f64) Verdict {
        return self.within(distance, jointReach(self.tol, gap, edge_gap));
    }

    /// A point with gap `gap`, `chord` from the segment between a straight edge's end
    /// vertices' points (`segmentDistance`) and `line` from the edge's line between their
    /// feet (`lineDistance`), on the edge: within the tolerance, its gap and the edge's
    /// gap `edge_gap` (`edgeGap`) of the segment (`onEdge`'s `jointReach`), or within its
    /// reach (`reach`) of the line, either reading holding settling it
    /// (`canonical.either`, so neither is asked first). The one "on" of a vertex and a
    /// straight edge that the paves decide a pave by (`pave.Filler.onEdgeVerdict`, which
    /// says why both readings).
    pub fn onEdgeOrLine(self: Decider, chord: f64, line: f64, gap: f64, edge_gap: f64) Verdict {
        const limits = edgeLimits(self.tol.xsect, gap, edge_gap);
        return canonical.either(self.within(chord, limits.chord), self.within(line, limits.line));
    }

    /// A straight edge's `line` on `plane`, between end vertices at `ends` with gaps
    /// `gaps` (`plane` a face's, `surfaces.Plane`, or `n·p = d`, each read by its own
    /// `height`): the line's height over the plane at its feet at the two ends (on a plane a
    /// line's height is linear, so its ends bound it between them; the result keeps the
    /// line, D28, its range from those feet), each within the tolerance and the edge's gap
    /// (`edgeGap`, its ends' larger: the edge's reach, as `onEdge` reads it), at the
    /// tolerance within rounding of it (D27). The two comparisons, the first end's first,
    /// for the caller to fold (`canonical.verdict`, a `Tally`) and name. The one reading of
    /// "an edge's line lies on a plane" (the audit of 2026-12-14, S4/O3-d: the paves' run
    /// of a face's boundary on another's plane, `pave.Filler.runOnPlane`; a line made at a
    /// tie, `pipeline.Provenance.madeHolds`; a run's line over its edges' faces,
    /// `simplify.lineHolds`). Each read its own: by the edge's own gap, an edge with none
    /// between merged ends carrying gaps was refused `below_feature_size` by the paves
    /// where a line made at a tie between those ends held by their gaps, and the result
    /// passed the checker. A coplanar group's planes read the same feet of its kept pieces
    /// (`pipeline.Provenance.facePoints`) by `heightOnPlane`, as here. Held here, the edge's gap covers the height (`cover.coverEdge`,
    /// with its band on the set side: within the limit less its band the gap stays within
    /// the ends' larger), and the checker holds the edge within the tolerance and that gap
    /// of the plane (`edge_off_surface`) at samples between the same feet.
    pub fn lineOnPlane(self: Decider, line: curves.Line, plane: anytype, ends: [2]Vec3, gaps: [2]f64) [2]canonical.Comparison {
        const gap = edgeGap(gaps[0], gaps[1]);
        var out: [2]canonical.Comparison = undefined;
        for (ends, &out) |end, *c| c.* = self.heightOnPlane(plane.height(line.eval(line.project(end))), gap);
        return out;
    }

    /// Two edges with gaps `gap_a` and `gap_b` (`edgeGap`), their nearest points
    /// `distance` apart, meeting there (`jointReach`: the same either way round).
    pub fn edgesMeet(self: Decider, distance: f64, gap_a: f64, gap_b: f64) Verdict {
        return self.within(distance, jointReach(self.tol, gap_a, gap_b));
    }

    /// Two vertices `distance` apart, with gaps `gap_a` and `gap_b`, one vertex
    /// (`jointReach`: the same either way round).
    pub fn merged(self: Decider, distance: f64, gap_a: f64, gap_b: f64) Verdict {
        return self.within(distance, jointReach(self.tol, gap_a, gap_b));
    }
};

/// A verdict as a plain comparison, for a warning, which decides nothing and so refuses
/// nothing: at the tolerance is within it.
pub fn holds(verdict: Verdict) bool {
    return verdict != .apart;
}
