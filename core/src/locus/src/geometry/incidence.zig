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
const canonical = @import("canonical.zig");
const curves = @import("curves.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec3 = vec.Vec3;

pub const Verdict = canonical.Verdict;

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

/// The foot of `q` on the segment from `from` to `to`, measured from `from`.
fn footFrom(from: Vec3, to: Vec3, q: Vec3) Vec3 {
    const d = vec.sub(to, from);
    const len_sq = vec.lengthSq(d);
    const s = if (len_sq == 0) 0 else std.math.clamp(vec.dot(vec.sub(q, from), d) / len_sq, 0, 1);
    return vec.addScaled(from, d, s);
}

/// `a` and `b`, the lesser first by x, then y, then z (`planar_faces.pointBefore`'s
/// order): the same pair whichever is given first. An order of coordinates, which a mirror
/// or a turn reverses: a measure that decides takes its reference from the geometry
/// instead (`segmentFoot`'s, the end nearer the point). What it orders here is a choice
/// among equals, as which of two pairs of points equally near `distance.segmentSegment`
/// names.
pub fn lesserFirst(a: Vec3, b: Vec3) [2]Vec3 {
    for (0..3) |i| if (a[i] != b[i]) return if (b[i] < a[i]) .{ b, a } else .{ a, b };
    return .{ a, b };
}

/// How far `q` lies from `line`, an edge's, between the feet on it of `p0` and `p1`, the
/// edge's end vertices' points (`segmentDistance`'s range on the record its pieces keep,
/// D28).
pub fn lineDistance(line: curves.Line, p0: Vec3, p1: Vec3, q: Vec3) f64 {
    const t0 = line.project(p0);
    const t1 = line.project(p1);
    return vec.distance(q, line.eval(std.math.clamp(line.project(q), @min(t0, t1), @max(t0, t1))));
}

/// The parameters along two lines `p + s·d` and `q + u·e` of their closest points; null
/// when they are parallel to rounding. From the cross product `n = d × e`, whose square is
/// the closed form's denominator `|d|²|e|² − (d·e)²` without its cancellation: written as
/// that difference, the denominator's own rounding (a few ε of `|d|²|e|²`) swamped it
/// for edges under about 1.2e-7 rad apart, and their crossing parameters were rounding
/// noise, a crossing of a box's edges 1.9 along one where it was at 2, null below 1e-10 rad
/// where the lines' crossing was defined (the audit of 2026-12-07, pave `PARALLEL`); from
/// the cross product a parameter carries the rounding the problem itself does, of order
/// ε over the angle. Parallel is `|n|` zero to its rounding, D27's band at the size of its
/// terms (`canonical.roundingAt` of `|d|·|e|`, a sine under 64 ε): the direction of `n`
/// is then a rounding's and the crossing has no answer. Whether edges meet is not decided
/// here but by the gap between the two points against the tolerance (`pave.crossingOf`); the
/// common perpendicular of two segments is solved by it too (`distance.commonPerpendicular`).
pub fn closestOnLines(p: Vec3, d: Vec3, q: Vec3, e: Vec3) ?[2]f64 {
    const n = vec.cross(d, e);
    const nn = vec.dot(n, n);
    const band = canonical.roundingAt(1);
    if (!(nn > band * band * vec.dot(d, d) * vec.dot(e, e))) return null;
    // The closest point on each line is where the plane through the other line along `n`
    // crosses it: `s = ((q − p) × e)·n / |n|²`, `u = ((q − p) × d)·n / |n|²`
    const r = vec.sub(q, p);
    return .{ vec.dot(vec.cross(r, e), n) / nn, vec.dot(vec.cross(r, d), n) / nn };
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
        return self.within(@abs(height), reach(self.tol, gap));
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
        return canonical.either(self.within(chord, jointReach(self.tol, gap, edge_gap)), self.within(line, reach(self.tol, gap)));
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
