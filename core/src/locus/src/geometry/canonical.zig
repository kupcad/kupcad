//! When two records are the same geometry (docs/architecture.md §5.1, KNOWLEDGE §5): a
//! key point per kind that two equal records share (the foot of a plane, a line or an axis
//! from a point `at`: `planeKey`, `lineKey`, `axisKey`; a cone's apex, `coneKey`; a
//! sphere's centre), so a welding grid narrows the candidates, and
//! `same` per kind, which compares the records within the tolerance (lengths within `zone`,
//! directions within `angle`). A rotation of a surface about its own axis is a
//! reparameterization, not a different surface, so a cylinder's `x` is not compared.
//!
//! Each `same` is the comparisons it rests on (`Comparison`, decided together by
//! `verdict`): a measure within rounding of its limit is the limit to rounding, which one
//! computation finds within and another beyond (a rigid move found it, 2026-11-13: two
//! planes 1e-5 apart were one record moved and two in place), so it is neither the same
//! nor apart but at the tolerance, and the interner refuses it (D27, as the boolean's
//! paves refuse a distance at the intersection tolerance).
//!
//! `at` is a point of the model (the interner's first), never the world's origin: a foot
//! moves by a direction's rounding times its distance from `at`, so from the origin two
//! pieces of one line 3.7e5 out had feet 1.5e-4 apart, past the zone, and were two lines
//! where the same model at the origin had one (rigid moves must not change a result,
//! architecture §9.2). From a point of the model the factor is the model's size.

const std = @import("std");
const vec = @import("../math/vec.zig");
const types = @import("types.zig");
const curves = @import("curves.zig");
const surfaces = @import("surfaces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const SCALE_GUARD = @import("../diagnostics.zig").SCALE_GUARD;
const Vec3 = vec.Vec3;

/// How near its limit a measure may come, in ulps of the quantities it is measured from,
/// and still be decided: D27's 64, as the boolean's paves take it.
pub const AT_TOLERANCE_ULPS: f64 = 64;

/// D27's rounding of a quantity of size `scale`: `AT_TOLERANCE_ULPS` of its spacing. The
/// one formula of "the rounding at this size"; a site with a measure of its own size takes
/// it from here.
pub fn roundingAt(scale: f64) f64 {
    return AT_TOLERANCE_ULPS * std.math.floatEps(f64) * scale;
}

/// One comparison a sameness rests on: `measured ≤ limit`, unless `measured` is within
/// `band` of `limit`, the limit to rounding.
pub const Comparison = struct {
    measured: f64,
    limit: f64,
    band: f64,

    /// A distance between points, or a difference of lengths, of size at most `scale`.
    pub fn distance(measured: f64, limit: f64, scale: f64) Comparison {
        return .{ .measured = measured, .limit = limit, .band = roundingAt(@max(scale, limit)) };
    }

    /// `1 − cos` of two unit directions, or a difference of angles, against `limit`.
    pub fn angle(measured: f64, limit: f64) Comparison {
        return .{ .measured = measured, .limit = limit, .band = roundingAt(1) };
    }

    /// A line of unit direction `d` against a plane of unit normal `n`: `1 − cos` of the
    /// angle between them, against `limit`. A line lies in a plane by its angle as well as
    /// by its distance: over a short piece, distances within the tolerance hold a line
    /// across the plane too.
    pub fn lineInPlane(d: Vec3, n: Vec3, limit: f64) Comparison {
        const across = vec.dot(d, n);
        return angle(1.0 - @sqrt(@max(1.0 - across * across, 0)), limit);
    }
};

/// What comparisons say together: the same, apart, or at the tolerance (the comparison
/// within rounding of its limit).
pub const Verdict = union(enum) { same, apart, at_tolerance: Comparison };

/// Two verdicts as one decision that holds when either does (Kleene's strong three-valued
/// "or", at the tolerance the unknown): the same when either is, whatever the other;
/// apart when both are; else at the tolerance, the first one's comparison that is. A
/// decision of two parts refuses only when its outcome hangs on a part at the tolerance,
/// so it is the same whichever part is asked first: `pave` asked whether either of two
/// faces lies in the other's plane one face first and refused at its corner the rounding
/// from that plane while the other face lay in this one's plane outright, and with the
/// operands swapped took them coplanar (the 10K session on 0fce3ff4, find at).
pub fn either(a: Verdict, b: Verdict) Verdict {
    if (a == .same or b == .same) return .same;
    if (a == .apart and b == .apart) return .apart;
    return if (a == .at_tolerance) a else b;
}

/// Two verdicts as one decision that holds when both do (Kleene's strong "and"): apart
/// when either is, whatever the other; the same when both are; else at the tolerance.
pub fn both(a: Verdict, b: Verdict) Verdict {
    if (a == .apart or b == .apart) return .apart;
    if (a == .same and b == .same) return .same;
    return if (a == .at_tolerance) a else b;
}

/// Apart when any comparison is clearly past its limit (a NaN is), else at the tolerance
/// when any is within rounding of it, else the same.
pub fn verdict(comparisons: []const Comparison) Verdict {
    var tally: Tally = .{};
    for (comparisons) |c| tally.add(c);
    return tally.verdict();
}

/// `verdict` over comparisons given one at a time (a plane's, one per point it must hold).
pub const Tally = struct {
    apart: bool = false,
    at: ?Comparison = null,

    pub fn add(self: *Tally, c: Comparison) void {
        if (self.apart) return;
        if (!(c.measured <= c.limit + c.band)) {
            self.apart = true;
            return;
        }
        if (self.at == null and @abs(c.measured - c.limit) <= c.band) self.at = c;
    }

    pub fn verdict(self: Tally) Verdict {
        if (self.apart) return .apart;
        return if (self.at) |c| .{ .at_tolerance = c } else .same;
    }
};

/// Whether two distances of size at most `scale` are one to this placement's rounding
/// (D27's band at `scale`). For a decision that refuses within the band, or reads a
/// verdict from it (as `Comparison` does): what this placement cannot decide. Never for a
/// choice that refuses nothing (a tie, a sign, a skip): this band grows with the model's
/// distance from the origin, so such a choice made with it moves with the model (finds fl,
/// hx, the audit of 2026-12-06's census); that is `tieToRounding`.
pub fn sameToRounding(a: f64, b: f64, scale: f64) bool {
    return @abs(a - b) <= Comparison.distance(a, b, scale).band;
}

/// The rounding at the largest coordinate `tol` takes (`zone / SCALE_GUARD`, past which a
/// model is refused, `too_large_for_tolerance`): the most a distance is rounded by wherever
/// the model lies, so a choice that takes two measures within it as a tie takes them alike
/// in every placement.
pub fn largestBand(tol: Tolerance) f64 {
    return Comparison.distance(0, tol.zone, tol.zone / SCALE_GUARD).band;
}

/// Whether two measures are a tie for a choice that refuses nothing (which of two lines,
/// planes, ends or copies; a sign; whether a measure is zero, `b` = 0): within
/// `largestBand(tol)`, the rounding at the largest coordinate the tolerance takes, so the
/// choice is the same wherever the model lies (architecture §9.2). To this placement's
/// rounding (`sameToRounding`) two measures 1e-12 apart were told apart in place and tied
/// 3e5 out, and the same model moved whole was made otherwise (finds fl and hx; the audit
/// of 2026-12-06 found ten more such choices). Within the band the choice changes the
/// result by less than some placement rounds it by.
pub fn tieToRounding(tol: Tolerance, a: f64, b: f64) bool {
    return @abs(a - b) <= largestBand(tol);
}

/// The size of the largest coordinate of `points`: what their distances are rounded at.
pub fn magnitude(points: []const Vec3) f64 {
    var m: f64 = 0;
    for (points) |p| for (p) |c| {
        m = @max(m, @abs(c));
    };
    return m;
}

/// How far a line lies off planes: its greatest height over them at its feet at two ends
/// (on a plane a line's height is linear, so its ends bound it over the stretch between),
/// and the size of the coordinates that was measured at. What a choice of the line a
/// piece or a run takes measures (`pipeline.Provenance`'s shared and tied lines,
/// `simplify.hold`), over the planes each visits.
pub const LineOff = struct {
    height: f64 = 0,
    scale: f64 = 0,

    /// `line`'s heights over `plane` at its feet at `ends`, each the greatest so far.
    pub fn over(self: *LineOff, line: curves.Line, plane: surfaces.Plane, ends: [2]Vec3) void {
        for (ends) |end| {
            const foot = line.eval(line.project(end));
            self.height = @max(self.height, @abs(plane.height(foot)));
            self.scale = @max(self.scale, magnitude(&.{ foot, plane.frame.origin }));
        }
    }
};

/// How a line a run or a piece may take ranks against another for the stretch between
/// `ends` (`rankLines`): nearer or farther the faces, one place, or tied.
pub const LineRank = enum {
    nearer,
    farther,
    /// Alike by every measure, and one line over the stretch to rounding
    /// (`oneLineOver`): either is the one place.
    same_place,
    /// Alike by every measure, two lines over the stretch: no measure orders them.
    tied,
};

/// Line `x`, `x_height` off what it must hold along the stretch between `ends`, against
/// line `y`, `y_height` off it: the one owner of "the nearest line" for a run's joined
/// edge and a piece several edges hold (`simplify.hold`, `pipeline.Provenance.sharedLine`:
/// the height off the faces, `LineOff`) and for a group of pieces the interner decides
/// as a set (`spatial/intern_set.zig`: the farthest point's distance, the stretch the
/// group's farthest ends). The nearer by the exact height; as high exactly, the nearer the
/// stretch's ends (the sum of the ends' distances from the line, a measure no frame or
/// order changes); alike by both, one place when they are one line over the stretch to
/// rounding (`oneLineOver`, the callers' own test of two records one line), else tied,
/// and the caller takes the line the tie names (through the ends), never the first in its
/// order. By the height alone with a strict `<`, two records as high exactly kept the one
/// asked first, the result's or the operands' storage order (the audit of 2026-12-14, S2,
/// S3), and the interner's set the least member's (S16). One place was the feet at both
/// ends the same points exactly, and a foot is projected from the record's own origin: a
/// box's vertical line given as three records from origins at z = 1, 1.5 and 3 put the
/// run's lower end's foot an ulp apart from the first and from the others, so the run took
/// the record as one order stored the pieces and the line through its ends, 5e-6 off it at
/// one end, as the other did, the area 7.3e-6 apart (the locus_solids session's find ju on
/// aef0aa4f, the renumbered oracle).
pub fn rankLines(tol: Tolerance, x: curves.Line, x_height: f64, y: curves.Line, y_height: f64, ends: [2]Vec3) LineRank {
    if (x_height != y_height) return if (x_height < y_height) .nearer else .farther;
    const kx = lineOffset(x, ends[0]) + lineOffset(x, ends[1]);
    const ky = lineOffset(y, ends[0]) + lineOffset(y, ends[1]);
    if (kx != ky) return if (kx < ky) .nearer else .farther;
    return if (oneLineOver(tol, x, y, ends)) .same_place else .tied;
}

/// Whether line `b` is line `a` over the stretch between `ends` to rounding: through
/// `a`'s feet at both ends within `largestBand` (`tieToRounding`). Two such records put
/// an edge in one place whichever it takes, and are no tie of two lines (`simplify.hold`,
/// `pipeline.Provenance`).
pub fn oneLineOver(tol: Tolerance, a: curves.Line, b: curves.Line, ends: [2]Vec3) bool {
    for (ends) |end| {
        if (!tieToRounding(tol, lineOffset(b, a.eval(a.project(end))), 0)) return false;
    }
    return true;
}

/// Direction `d` of a line or a plane's normal where no way is the record's own (a line a
/// tie names, a middle plane): turned so its first non-zero component is positive, the
/// same whichever way it was found (the ends or the tied members in either order).
pub fn unoriented(d: Vec3) Vec3 {
    for (d) |c| {
        if (c == 0) continue;
        return if (c < 0) vec.neg(d) else d;
    }
    return d;
}

fn oneMinusAbsCos(a: Vec3, b: Vec3) f64 {
    return 1.0 - @abs(vec.dot(a, b));
}

/// Unit directions `a` and `b` parallel either way within the angle: `1 − |cos|` against
/// it. What a set's record asks first of an item (`spatial/intern_set.zig`, `holdsPiece`'s
/// first comparison), before its points.
pub fn parallel(a: Vec3, b: Vec3, tol: Tolerance) Comparison {
    return Comparison.angle(oneMinusAbsCos(a, b), tol.angle);
}

/// The point of the line nearest `at`, from `at`: the same for the same line however it is
/// placed or directed.
pub fn lineKey(line: curves.Line, at: Vec3) Vec3 {
    const o = vec.sub(line.o, at);
    return vec.addScaled(o, line.d, -vec.dot(o, line.d));
}

/// Line `b`, asked for over `p` to `q`, against kept line `a`: parallel, the same key, and
/// `a` holding both ends (a line is shared only over the extent that asks for it).
pub fn sameLine(a: curves.Line, b: curves.Line, at: Vec3, p: Vec3, q: Vec3, tol: Tolerance) [4]Comparison {
    const scale = magnitude(&.{ a.o, b.o, p, q, at });
    const held = holdsPiece(a, b.d, p, q, scale, tol);
    return .{
        held[0],
        // The key: a kept guard, which no construction puts at its band alone (2026-12-09).
        // What a construction knows together it decides as a set, its pieces linked by
        // `holdsPiece`, which has no key; the lines still asked one at a time (the
        // primitives', none near another, and the hull's edges) are never parallel within
        // the zone of a kept line, and the hull's straight runs (`straightThrough`) measure
        // the key from a point on both lines. Kept for a caller to come (Leo, 2026-12-09),
        // a plain D27 comparison on its fixed limit: canonical_test.zig's "a line whose key
        // alone is the zone…" holds its band, and source_test.zig's "Guards" lists every
        // caller with why it reaches the key alone nowhere (`GUARD_CALLERS`).
        Comparison.distance(vec.distance(lineKey(a, at), lineKey(b, at)), tol.zone, scale),
        held[1],
        held[2],
    };
}

/// Line `a` holding a piece from `p` to `q` of direction `d`: parallel within the angle,
/// and both ends within the zone, measured at `scale` (a line is shared only over the
/// extent that asks for it). `sameLine` less its key, which is measured from a first point
/// asked: all of what a set of pieces decided at once asks (`spatial/intern_set.zig`), with
/// no first.
pub fn holdsPiece(a: curves.Line, d: Vec3, p: Vec3, q: Vec3, scale: f64, tol: Tolerance) [3]Comparison {
    return .{
        parallel(a.d, d, tol),
        Comparison.distance(lineOffset(a, p), tol.zone, scale),
        Comparison.distance(lineOffset(a, q), tol.zone, scale),
    };
}

/// How far `p` lies from the line.
pub fn lineOffset(line: curves.Line, p: Vec3) f64 {
    const d = vec.sub(p, line.o);
    return vec.length(vec.addScaled(d, line.d, -vec.dot(d, line.d)));
}

/// The same circle: its rim within the zone of the other's all round, and its plane tilted
/// so little that its rim moves within the zone, the radius times the tilt's sine (a
/// circle's extent is its radius; by the angular tolerance alone, 0.014 rad, two circles of
/// radius 2 tilted 0.005 rad were one, their rims 0.01 apart). In one plane the rims lie at
/// most the centres' distance plus the radii's difference apart, and that far where the
/// centres' offset points: centre and radius within the zone apiece let a rim move twice
/// it, and an arc welded so had its ends 1.8 zones off the circle it was read on (audit
/// 2026-12-04, B2). Either way round is the same circle.
pub fn sameCircle(a: curves.Circle, b: curves.Circle, tol: Tolerance) [2]Comparison {
    const scale = @max(magnitude(&.{ a.c, b.c }), @max(a.r, b.r));
    return .{
        Comparison.distance(vec.distance(a.c, b.c) + @abs(a.r - b.r), tol.zone, scale),
        Comparison.distance(@max(a.r, b.r) * vec.length(vec.cross(a.normal(), b.normal())), tol.zone, scale),
    };
}

/// The foot of the perpendicular from `at`, from `at`: the same for the same plane
/// whichever way its normal points.
pub fn planeKey(plane: surfaces.Plane, at: Vec3) Vec3 {
    const n = plane.frame.z;
    return vec.scale(n, vec.dot(vec.sub(plane.frame.origin, at), n));
}

/// Plane `b` against kept plane `a`: parallel, the same key, `b`'s origin on `a`; and `a`
/// holding every point the face asking for `b` spans (`planeHolds`), as a line is shared
/// only over the extent that asks for it: two planes a fraction of a degree apart through
/// one point are one plane there and apart across a face (a flattened hull's, the solids
/// fuzzer's find of 2026-11-13: an edge 0.0039 off the plane its face was given).
pub fn samePlane(a: surfaces.Plane, b: surfaces.Plane, at: Vec3, tol: Tolerance) [3]Comparison {
    const scale = magnitude(&.{ a.frame.origin, b.frame.origin, at });
    return .{
        Comparison.angle(oneMinusAbsCos(a.frame.z, b.frame.z), tol.angle),
        Comparison.distance(vec.distance(planeKey(a, at), planeKey(b, at)), tol.zone, scale),
        // `b`'s origin on `a`: a kept guard, which no construction puts at its band alone
        // (2026-12-09). Faces asking with their corners are decided as a set, linked by
        // `planeHolds`, which has no origin; a plane still asked one at a time (a cap, a
        // revolution's sector, a primitive's face) is apart from the kept one by the angle,
        // parallel to it, where its origin's height is the keys' distance and the key is at
        // the band with it, or through the revolution's axis that holds the kept one's
        // origin and its own, at height 0. Kept for a caller to come (Leo, 2026-12-09), a
        // plain D27 comparison on its fixed limit: canonical_test.zig's "a plane whose
        // origin alone is the zone…" holds its band, and source_test.zig's "Guards" lists
        // every caller with why it reaches the origin alone nowhere (`GUARD_CALLERS`).
        Comparison.distance(@abs(a.height(b.frame.origin)), tol.zone, scale),
    };
}

/// Whether kept plane `a` holds `p`, the corner of a face asking for a plane like it.
pub fn planeHolds(a: surfaces.Plane, p: Vec3, tol: Tolerance) Comparison {
    return Comparison.distance(@abs(a.height(p)), tol.zone, magnitude(&.{ a.frame.origin, p }));
}

/// The point of the axis nearest `at`, from `at`.
pub fn axisKey(frame: types.Frame, at: Vec3) Vec3 {
    const o = vec.sub(frame.origin, at);
    return vec.addScaled(o, frame.z, -vec.dot(o, frame.z));
}

pub fn sameCylinder(a: surfaces.Cylinder, b: surfaces.Cylinder, at: Vec3, tol: Tolerance) [3]Comparison {
    const scale = @max(magnitude(&.{ a.frame.origin, b.frame.origin, at }), @max(a.r, b.r));
    return .{
        Comparison.distance(@abs(a.r - b.r), tol.zone, scale),
        Comparison.angle(oneMinusAbsCos(a.frame.z, b.frame.z), tol.angle),
        Comparison.distance(vec.distance(axisKey(a.frame, at), axisKey(b.frame, at)), tol.zone, scale),
    };
}

/// The apex of the cone.
pub fn coneKey(cone: surfaces.Cone) Vec3 {
    return vec.addScaled(cone.frame.origin, cone.frame.z, cone.apexV() * @cos(cone.half_angle));
}

pub fn sameCone(a: surfaces.Cone, b: surfaces.Cone, tol: Tolerance) [3]Comparison {
    // The same cone: the same apex, the same axis line, the same half-angle, opening the
    // same way (a reversed axis with the same apex is the opposite nappe)
    const apex_a = coneKey(a);
    const apex_b = coneKey(b);
    return .{
        Comparison.distance(vec.distance(apex_a, apex_b), tol.zone, magnitude(&.{ apex_a, apex_b, a.frame.origin, b.frame.origin })),
        Comparison.angle(1.0 - vec.dot(a.frame.z, b.frame.z), tol.angle),
        Comparison.angle(@abs(a.half_angle - b.half_angle), tol.angle),
    };
}

pub fn sameSphere(a: surfaces.Sphere, b: surfaces.Sphere, tol: Tolerance) [2]Comparison {
    const scale = @max(magnitude(&.{ a.frame.origin, b.frame.origin }), @max(a.r, b.r));
    return .{
        Comparison.distance(vec.distance(a.frame.origin, b.frame.origin), tol.zone, scale),
        Comparison.distance(@abs(a.r - b.r), tol.zone, scale),
    };
}

pub fn sameTorus(a: surfaces.Torus, b: surfaces.Torus, tol: Tolerance) [4]Comparison {
    const scale = @max(magnitude(&.{ a.frame.origin, b.frame.origin }), @max(a.major + a.minor, b.major + b.minor));
    return .{
        Comparison.distance(vec.distance(a.frame.origin, b.frame.origin), tol.zone, scale),
        Comparison.angle(oneMinusAbsCos(a.frame.z, b.frame.z), tol.angle),
        Comparison.distance(@abs(a.major - b.major), tol.zone, scale),
        Comparison.distance(@abs(a.minor - b.minor), tol.zone, scale),
    };
}
