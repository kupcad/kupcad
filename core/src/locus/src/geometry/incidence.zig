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

/// How far an edge reaches beyond the tolerance: the larger of its end vertices' gaps
/// (`gap_start`, `gap_end`), within which the edge lies of the segment between their
/// points all along. A boolean's result can hold its line, the record its pieces keep,
/// the tolerance off that segment, so the paves read both (`pave.Filler.onEdgeVerdict`).
pub fn edgeGap(gap_start: f64, gap_end: f64) f64 {
    return @max(gap_start, gap_end);
}

/// How far `q` lies from the segment between `p0` and `p1`, an edge's end vertices' points
/// (the edge as the paves cut it), measured from the lesser end (`lesserFirst`) whichever
/// is given first.
pub fn segmentDistance(p0: Vec3, p1: Vec3, q: Vec3) f64 {
    const ends = lesserFirst(p0, p1);
    const d = vec.sub(ends[1], ends[0]);
    const len_sq = vec.lengthSq(d);
    const s = if (len_sq == 0) 0 else std.math.clamp(vec.dot(vec.sub(q, ends[0]), d) / len_sq, 0, 1);
    return vec.distance(q, vec.addScaled(ends[0], d, s));
}

/// How far `q` lies from the segment between `p0` and `p1` where its foot falls on it;
/// past an end, or with no segment, unbounded: the end is the end vertex, which a point
/// is one with or not by the vertices' own decision (`Decider.merged`), not the edge's.
/// The segment's reading of a vertex on an edge (`Decider.onEdgeOrLine`), as the paves
/// take it at an edge's ends (`pave.Filler.stripAt`). From the lesser end, as
/// `segmentDistance`.
pub fn segmentReading(p0: Vec3, p1: Vec3, q: Vec3) f64 {
    const ends = lesserFirst(p0, p1);
    const d = vec.sub(ends[1], ends[0]);
    const len_sq = vec.lengthSq(d);
    if (len_sq == 0) return std.math.inf(f64);
    const s = vec.dot(vec.sub(q, ends[0]), d) / len_sq;
    if (s < 0 or s > 1) return std.math.inf(f64);
    return vec.distance(q, vec.addScaled(ends[0], d, s));
}

/// `a` and `b`, the lesser first by x, then y, then z (`planar_faces.pointBefore`'s
/// order): the end a segment's measures start from, so that they do not round by which
/// end an edge starts at. From its start, a point 2e-5 from an edge in place read
/// `at_tolerance` against the reach one way round and apart the other, the edge's
/// direction deciding (the audit of 2026-12-06, H3; find co's class, which `pave.pointGap`
/// fixed in a plane).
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
    /// it.
    pub fn onEdge(self: Decider, distance: f64, gap: f64, edge_gap: f64) Verdict {
        return self.within(distance, self.tol.xsect + gap + edge_gap);
    }

    /// A point reaching `vertex_reach` (`reach`: the tolerance and a vertex's gap), `chord` from
    /// the segment between a straight edge's end vertices' points (`segmentDistance`) and
    /// `line` from the edge's line between their feet (`lineDistance`), on the edge: within
    /// that reach and the edge's gap `edge_gap` (`edgeGap`) of the segment, or within the
    /// reach of the line, either reading holding settling it (`canonical.either`, so
    /// neither is asked first). The one "on" of a vertex and a straight edge that the paves
    /// decide a pave by (`pave.Filler.onEdgeVerdict`, which says why both readings).
    pub fn onEdgeOrLine(self: Decider, chord: f64, line: f64, vertex_reach: f64, edge_gap: f64) Verdict {
        return canonical.either(self.within(chord, vertex_reach + edge_gap), self.within(line, vertex_reach));
    }

    /// Two edges with gaps `gap_a` and `gap_b` (`edgeGap`), their nearest points
    /// `distance` apart, meeting there.
    pub fn edgesMeet(self: Decider, distance: f64, gap_a: f64, gap_b: f64) Verdict {
        return self.within(distance, self.tol.xsect + gap_a + gap_b);
    }

    /// Two vertices `distance` apart, with gaps `gap_a` and `gap_b`, one vertex.
    pub fn merged(self: Decider, distance: f64, gap_a: f64, gap_b: f64) Verdict {
        return self.within(distance, self.tol.xsect + gap_a + gap_b);
    }
};

/// A verdict as a plain comparison, for a warning, which decides nothing and so refuses
/// nothing: at the tolerance is within it.
pub fn holds(verdict: Verdict) bool {
    return verdict != .apart;
}
