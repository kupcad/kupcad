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
/// How many values `lineBefore` reads of a candidate line: the ends' distances summed, the
/// height, the two feet, the origin and the direction.
const LINE_KEYS = 14;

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

/// The widest band a comparison of points the scale guard takes has: at a point whose three
/// coordinates are each the largest it allows, √3 times that from the origin
/// (`magnitude`). What a search's cells allow for, never a choice's tie (`largestBand`: the
/// points round by their coordinates' spacing, whatever their length).
pub fn widestBand(tol: Tolerance) f64 {
    return Comparison.distance(0, tol.zone, @sqrt(3.0) * tol.zone / SCALE_GUARD).band;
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

/// Whether two sines are a tie for a choice that refuses nothing, each of the angle a
/// straight edge makes, the shorter of the edges read `span` long: what they differ by over
/// that length is a tie of lengths (`tieToRounding`). A sine has no size, and is read from
/// an edge's rise over its length, so it rounds by the coordinates' rounding over the
/// length. Tied as a length itself, sines 1.4e-7 apart were a tie at a zone of 1e-5 and
/// 1.4e-2 apart at a zone of 1, and a needle's cut refused `below_feature_size` was made
/// 1024 times as large, its tolerance with it (find pu, 2026-12-31).
pub fn sinesTie(tol: Tolerance, a: f64, b: f64, span: f64) bool {
    return tieToRounding(tol, a * span, b * span);
}

/// The size of `points`, their largest length from the origin: what their distances are
/// rounded at, the one size a band of D27's is read at. A length, which a turn about the
/// origin keeps to rounding and which is no less than any coordinate, so it covers what
/// they round by: at the largest coordinate, which a turn changes by up to √3, a gap past
/// its limit by between the two bands was made in one frame and refused in another (find
/// lg). Points computed from a circle round at its reach, `|c| + r` (`check.curveReach`),
/// which the caller adds. Never of a box's corners, which a turn moves: a body's size is
/// `check.extentOf`. Not the scale guard's measure, which holds coordinates
/// (`largestCoordinate`).
pub fn magnitude(points: []const Vec3) f64 {
    var most: f64 = 0;
    for (points) |p| most = @max(most, vec.lengthSq(p));
    return @sqrt(most);
}

/// The largest coordinate of `points`, what the scale guard holds to `zone / SCALE_GUARD`.
/// Never a band's size (`magnitude`).
pub fn largestCoordinate(points: []const Vec3) f64 {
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

/// A line a run, a piece or a group may take (`nearestLine`): its record, and its height
/// off what it must hold along the stretch (a run's or a piece's faces, `LineOff`; a
/// group's farthest member point).
pub const LineCandidate = struct { line: curves.Line, height: f64 };

/// What `nearestLine` decided: the nearest candidate, `index`; with `other`, a tie, the
/// set as near holding a second record (`other`, one of them), and the caller takes the
/// line the tie names, through the stretch's ends.
pub const NearestLine = struct { index: usize, other: ?usize = null };

/// The nearest of `candidates` (one or more) for the stretch between `ends`, decided as a
/// set: the one owner of the line a run's joined edge takes (`simplify.hold`), a piece
/// several edges of one operand hold (`pipeline.Provenance.sharedLine`) and a group of
/// pieces the interner decides together (`spatial/intern_set.zig`).
///
/// The as-near set is every candidate within `tieToRounding` of the least height: anchored
/// at the least, so no visit order and no chain of ties changes who is in it. A set of one
/// record (every member bit-identical) is that record. A set of two or more records is a
/// tie, whatever else tells them apart: two lines as near (gk, hz), records of one line to
/// rounding from two origins or ways (S16, ju), or records one line only to the largest
/// band (`oneLineOver`) and apart by more than this placement rounds (kf). Every such
/// choice of one of them hung on a rounding: the heights of kf's two records were equal
/// in exact geometry (mirror images about the middle plane of the run's faces) and were
/// read 2e-16 apart one way as stored and the other way with the chain's operands
/// renumbered, by the bits an earlier step's order left; the run took either line, 4.9e-7
/// apart at one end, and the area moved 1.1e-7. A running nearest by pairs could not
/// decide it: exactly, the heights' last bits chose; to rounding, three records spread
/// over the band ranked otherwise by the ends gave each visiting order its own nearest.
///
/// `index` is the set's representative, the least by the ends' distances summed (a
/// measure no frame or order changes), then the height, then the records' coordinates
/// (`lineBefore`), for what a caller measures a tie or a refusal against; `other` the
/// least by the same order of the records distinct from it.
pub fn nearestLine(tol: Tolerance, candidates: []const LineCandidate, ends: [2]Vec3) NearestLine {
    std.debug.assert(candidates.len > 0);
    var least = std.math.inf(f64);
    for (candidates) |c| least = @min(least, c.height);
    var best: ?usize = null;
    for (candidates, 0..) |c, i| {
        if (!tieToRounding(tol, c.height, least)) continue;
        if (best == null or lineBefore(c, candidates[best.?], ends)) best = i;
    }
    const index = best orelse 0;
    var other: ?usize = null;
    for (candidates, 0..) |c, i| {
        if (!tieToRounding(tol, c.height, least) or std.meta.eql(c.line, candidates[index].line)) continue;
        if (other == null or lineBefore(c, candidates[other.?], ends)) other = i;
    }
    return .{ .index = index, .other = other };
}

/// Whether candidate `x` comes before `y` in `nearestLine`'s order: the ends' distances
/// from the line summed, then the height, then the line's feet at the two ends (the
/// lesser by coordinates first, so the same whichever way the stretch is walked: a mirror
/// reverses a run's chain), its origin and its direction, each coordinate in turn, all
/// read exactly. A total order of the records whatever the order they are asked in; the
/// coordinates decide only between records alike by both measures, which `nearestLine`
/// takes as a tie anyway.
fn lineBefore(x: LineCandidate, y: LineCandidate, ends: [2]Vec3) bool {
    const kx = lineKeys(x, ends);
    const ky = lineKeys(y, ends);
    for (kx, ky) |a, b| {
        if (a != b) return a < b;
    }
    return false;
}

/// The values `lineBefore` reads, in its order.
fn lineKeys(c: LineCandidate, ends: [2]Vec3) [LINE_KEYS]f64 {
    const l = c.line;
    const a = l.eval(l.project(ends[0]));
    const b = l.eval(l.project(ends[1]));
    const first = for (a, b) |x, y| {
        if (x != y) break x < y;
    } else true;
    const f0 = if (first) a else b;
    const f1 = if (first) b else a;
    return .{ lineOffset(l, ends[0]) + lineOffset(l, ends[1]), c.height, f0[0], f0[1], f0[2], f1[0], f1[1], f1[2], l.o[0], l.o[1], l.o[2], l.d[0], l.d[1], l.d[2] };
}

/// Whether line `b` is line `a` over the stretch between `ends` to rounding: through
/// `a`'s feet at both ends within `largestBand` (`tieToRounding`): one place to the
/// rounding at the largest coordinate, as `simplify.hold` reads a record at the tolerance
/// against the nearest and `pipeline.Provenance` a tied block's two lines. Which of two
/// such records a run takes is still a tie (`nearestLine`): they lie apart by up to that
/// band, more than this placement rounds by (find kf).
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
    // All three are kept guards, which no construction puts at its band alone: the
    // origin since 2026-12-09, the angle and the key since find ky (Leo, 2026-12-22).
    // Faces asking with their corners are decided as a set (a polyhedron's, a hull's, an
    // extrusion's sides, a partial turn's caps), linked by `planeHolds` and the angle,
    // with no key or origin; a plane still asked one at a time (an extrusion's cap, a
    // primitive's face, a box's with its corners) is parallel to a
    // kept one exactly by its construction, where its origin's height is the keys'
    // distance and the angle is 0, or apart from it by the angle. A partial turn's caps,
    // asked one at a time, were one record by the angle alone when the interner's key
    // point lay on the axis (a turn within 0.0141 rad of 0, π or 2π, their edges 0.02 off
    // it at a radius of 2 refused: find ky), and decided by the key alone when it lay off
    // it, measured from whichever face came first (two faces near a half turn refused
    // `at_tolerance` listed one way and made the other: find ky's review). Kept for a
    // caller to come, plain D27
    // comparisons on their fixed limits: canonical_test.zig's "a plane whose origin
    // alone…", "… whose angle alone…" and "… whose key alone…" hold their bands, and
    // source_test.zig's "Guards" lists every caller with why it reaches them alone nowhere
    // (`GUARD_CALLERS`).
    return .{
        Comparison.angle(oneMinusAbsCos(a.frame.z, b.frame.z), tol.angle),
        Comparison.distance(vec.distance(planeKey(a, at), planeKey(b, at)), tol.zone, scale),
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
