const std = @import("std");
const testing = std.testing;
const canonical = @import("canonical.zig");
const vec = @import("../math/vec.zig");
const curves = @import("curves.zig");
const surfaces = @import("surfaces.zig");
const transform = @import("transform.zig");
const Frame = @import("types.zig").Frame;
const test_moves = @import("../test_moves.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const SCALE_GUARD = @import("../diagnostics.zig").SCALE_GUARD;
const Vec3 = vec.Vec3;
const Affine = @import("../math/mat.zig").Affine;

const ZONES = [_]f64{ 1e-6, 1e-5, 1e-4, 1e-3 };

/// The kept guards' cases (`sameLine`'s key, `samePlane`'s origin, angle and key: comparisons no
/// construction puts at their band alone, so these cases hold them): the zone they are
/// built at.
const GUARD_ZONE: f64 = 1e-5;
/// A measure's limit to rounding, nudged by less than D27's band of a case in place (64
/// ulps of 3: 4.3e-14) either way (band_test.zig's `NUDGES`): within the band in every
/// frame, while read exactly each nudge falls on its own side in place.
const NUDGES = [_]f64{ -5e-15, 0, 5e-15 };
/// A measure clearly within its limit and clearly past it, in zones.
const INSIDE: f64 = 0.5;
const OUTSIDE: f64 = 2;
/// Where a case's two lines or two planes cross: off the origin, so a turn moves it.
const CROSSING: Vec3 = .{ 1, 0.5, 0.25 };
/// How far from the crossing a case measures its tilt: the line case's key point along the
/// kept line, the plane case's asked origin across the shared line. The measure is the
/// lever times the tilt's sine.
const LEVER: f64 = 2;
/// Half the piece the line case asks for, about the crossing: its ends a lever of 1e-3 off
/// the kept line, 5e-9 at the limit, far within the zone in every frame.
const PIECE_HALF: f64 = 1e-3;
/// Where the asked line's origin is along it from the crossing: its key is the same
/// wherever its origin lies.
const LINE_ORIGIN_ALONG: f64 = 0.5;
/// Where the plane case's key point is along the planes' shared line from the crossing: on
/// both planes, so their keys are one.
const PLANE_KEY_ALONG: f64 = 0.75;
/// The comparisons each case puts at its limit: `sameLine`'s key, `samePlane`'s angle,
/// key and origin.
const LINE_KEY = 1;
const PLANE_ANGLE = 0;
const PLANE_KEY = 1;
const PLANE_ORIGIN = 2;
/// `samePlane`'s angle's nudges about its limit, `1 − cos` (band_test.zig's
/// `ANGLE_NUDGES`): within `Comparison.angle`'s band, the rounding at 1, in every frame.
const ANGLE_NUDGES = [_]f64{ -5e-15, 0, 5e-15 };
/// Find ju's run (the locus_solids session on aef0aa4f): its two ends, the lower on the
/// wall's face at y = 4 and the upper on the box's at y = 3.999995, and the box's vertical
/// line through the upper, which its records gave from several origins.
const JU_ENDS = [2]Vec3{ .{ 3.9718934857989763, 4, 0.02805637176907394 }, .{ 3.971893556514958, 3.999995, 3 } };
const JU_LINE_AT: Vec3 = .{ 3.971893556514958, 3.999995, 0 };
/// Every record's height off the run's faces there: the box's line 5e-6 off the wall's plane.
const JU_HEIGHT: f64 = 4.999999999810711e-6;
/// The heights along the line the family's records of it are given from (ju's three among
/// them), each either way.
const ONE_LINE_ORIGINS = [_]f64{ -7, 0.25, 1, 1.5, 2, 3, 41.5 };
/// Two lines mirror images about the run's ends: along z, this far either side of them in
/// x, about an axis through the origin so that a mirror in x swaps them exactly.
const MIRROR_OFF: f64 = 1e-5;
const MIRROR_ENDS = [2]Vec3{ .{ 0, 0, 0.5 }, .{ 0, 0, 3 } };
/// The tolerance of ju's solids.
const JU_ZONE: f64 = 1e-5;
/// The most candidates a test asks `nearestLine` about in every order.
const MAX_ASKED = 4;
/// Find kf's run (the locus_solids session on 69e5705e): its ends on the face x = 1, the
/// side face's point, the run's middle plane (its normal tilted half of plate 2's 1e-6 turn
/// and the y of its origin as stored and renumbered, an ulp apart), step 2's horizontal
/// line and plate 2's tilted one (its direction's y, and its z as stored and renumbered).
const KF_ENDS = [2]Vec3{ .{ 1, 1.87, 1.5 }, .{ 1, 2.486666504511165, 1.5000004864665046 } };
const KF_SIDE_AT: Vec3 = .{ 1, -47.9998, 0.5 };
const KF_PLANE_AT: Vec3 = .{ -11.10001904299735, 2.0009730050800094, 1.5000000003865026 };
const KF_PLANE_YS = [_]f64{ 2.0009730050800094, 2.0009730050800085 };
const KF_PLANE_NORMAL: Vec3 = .{ 0, 0.0000004999999999999792, -0.9999999999998751 };
const KF_FLAT_AT: Vec3 = .{ 1, -0.0001, 1.5 };
const KF_TILTED_AT: Vec3 = .{ 1, 1.9999, 1.5 };
const KF_TILTED_Y: f64 = 0.9999999999995007;
const KF_TILTS = [_]f64{ 0.0000009993836883307224, 0.0000009993836887868847 };
/// The tolerance of kf's solids.
const KF_ZONE: f64 = 1e-4;
/// The three-record family: how far apart its parallel lines lie, and the heights of the
/// second and third in largest bands (the first's is 0): the third out of the set and in
/// it.
const SPREAD_OFF: f64 = 1e-7;
const SPREADS = [_][2]f64{ .{ 0.6, 1.1 }, .{ 0.6, 0.9 }, .{ 0.9, 1.8 } };

test "canonical: the largest band holds this placement's band at every coordinate the tolerance takes" {
    for (ZONES) |zone| {
        const tol = Tolerance.fromZone(zone);
        const largest = canonical.largestBand(tol);
        var m: f64 = 1e-3;
        while (m <= zone / SCALE_GUARD) : (m *= 10) {
            try std.testing.expect(largest >= canonical.Comparison.distance(0, zone, m).band);
        }
        // The largest coordinate itself
        try std.testing.expectEqual(largest, canonical.Comparison.distance(0, zone, zone / SCALE_GUARD).band);
    }
}

test "canonical: a tie for a choice is alike wherever the model lies, this placement's band is not" {
    const tol = Tolerance.fromZone(1e-5);
    const band = canonical.largestBand(tol);
    // Two measures 1e-12 apart: told apart at unit size, one 3e5 out, to this placement's
    // rounding; a tie for a choice at both
    const a: f64 = 1e-5;
    const b = a + 1e-12;
    try std.testing.expect(!canonical.sameToRounding(a, b, 1));
    try std.testing.expect(canonical.sameToRounding(a, b, 3e5));
    try std.testing.expect(canonical.tieToRounding(tol, a, b));
    try std.testing.expect(canonical.tieToRounding(tol, b, a));
    // Zero to rounding, either sign, and the band's edges
    try std.testing.expect(canonical.tieToRounding(tol, 1e-12, 0));
    try std.testing.expect(canonical.tieToRounding(tol, -1e-12, 0));
    try std.testing.expect(canonical.tieToRounding(tol, band, 0));
    try std.testing.expect(!canonical.tieToRounding(tol, 2 * band, 0));
    try std.testing.expect(!canonical.tieToRounding(tol, a, a + 2 * band));
    // A NaN ties nothing
    try std.testing.expect(!canonical.tieToRounding(tol, std.math.nan(f64), 0));
    // The band scales with the zone
    try std.testing.expectApproxEqRel(10 * band, canonical.largestBand(Tolerance.fromZone(1e-4)), 1e-12);
}

/// What a comparison or comparisons decide, without the comparison at the tolerance.
const Decided = std.meta.Tag(canonical.Verdict);

/// `comparisons` deciding `expected` by the one at `term` alone: every other one the same
/// by itself, that one `expected` by itself, and all of them `expected` together (at the
/// tolerance, by that one's comparison).
fn expectByTerm(comparisons: []const canonical.Comparison, term: usize, expected: Decided) !void {
    for (comparisons, 0..) |c, k| {
        errdefer std.debug.print("comparison {d}: {d} against {d} (band {e})\n", .{ k, c.measured, c.limit, c.band });
        try testing.expectEqual(if (k == term) expected else .same, std.meta.activeTag(canonical.verdict(&.{c})));
    }
    const together = canonical.verdict(comparisons);
    try testing.expectEqual(expected, std.meta.activeTag(together));
    if (together == .at_tolerance) try testing.expectEqual(comparisons[term].measured, together.at_tolerance.measured);
}

/// The line case placed by `move`: kept line `a` along x through `CROSSING`, asked line `b`
/// through it turned about z so that `LEVER` times the sine is `off`, asked over a piece
/// about the crossing, its key measured from `LEVER` along `a`. The keys are `off` apart;
/// the angle (`1 − cos` 1.25e-11 at the zone) and the piece's ends (`off · PIECE_HALF /
/// LEVER` from `a`) are far within their limits.
fn lineCase(off: f64, move: test_moves.Move, tol: Tolerance) [4]canonical.Comparison {
    const sine = off / LEVER;
    const d: Vec3 = .{ @sqrt(1 - sine * sine), sine, 0 };
    const a: curves.Line = .{ .o = CROSSING, .d = vec.X3 };
    const b: curves.Line = .{ .o = vec.addScaled(CROSSING, d, LINE_ORIGIN_ALONG), .d = d };
    const at = vec.addScaled(CROSSING, vec.X3, LEVER);
    const p = vec.addScaled(CROSSING, d, -PIECE_HALF);
    const q = vec.addScaled(CROSSING, d, PIECE_HALF);
    const m = &move.affine;
    return canonical.sameLine(
        .{ .o = m.point(a.o), .d = m.vector(a.d) },
        .{ .o = m.point(b.o), .d = m.vector(b.d) },
        m.point(at),
        m.point(p),
        m.point(q),
        tol,
    );
}

/// The plane case placed by `move`: kept plane `a` through `CROSSING` facing z, asked plane
/// `b` through the line along y there, turned about it so that `LEVER` times the sine is
/// `off`, its origin `LEVER` across that line. Its origin is `off` over `a`; the angle
/// (`1 − cos` 1.25e-11 at the zone) and the keys, from a point of the shared line, are far
/// within their limits.
fn planeCase(off: f64, move: test_moves.Move, tol: Tolerance) [3]canonical.Comparison {
    const sine = off / LEVER;
    const cosine = @sqrt(1 - sine * sine);
    const across: Vec3 = .{ cosine, 0, sine };
    const a: surfaces.Plane = .{ .frame = Frame.init(CROSSING, vec.X3, vec.Z3) };
    const b: surfaces.Plane = .{ .frame = Frame.init(vec.addScaled(CROSSING, across, LEVER), across, .{ -sine, 0, cosine }) };
    const at = vec.addScaled(CROSSING, vec.Y3, PLANE_KEY_ALONG);
    const m = &move.affine;
    return canonical.samePlane(
        .{ .frame = transform.frame(a.frame, m, 1) },
        .{ .frame = transform.frame(b.frame, m, 1) },
        m.point(at),
        tol,
    );
}

test "canonical: a line whose key alone is the zone from a kept line's to rounding is at the tolerance in every frame" {
    // `sameLine`'s key, a kept guard: no construction puts it at its band alone, so this
    // case holds it. At the zone to a nudge within the band it is refused in every frame of
    // `test_moves`; read exactly, the nudges fall either side in place. Clearly within, the
    // same; clearly past, apart by the key alone
    const tol = Tolerance.fromZone(GUARD_ZONE);
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        for (NUDGES) |nudge| {
            errdefer std.debug.print("the key nudged {e}\n", .{nudge});
            try expectByTerm(&lineCase(tol.zone + nudge, move, tol), LINE_KEY, .at_tolerance);
        }
        try expectByTerm(&lineCase(INSIDE * tol.zone, move, tol), LINE_KEY, .same);
        try expectByTerm(&lineCase(OUTSIDE * tol.zone, move, tol), LINE_KEY, .apart);
    }
}

test "canonical: a plane whose origin alone is the zone off a kept plane to rounding is at the tolerance in every frame" {
    // `samePlane`'s origin, a kept guard: no construction puts it at its band alone, so
    // this case holds it. At the zone to a nudge within the band it is refused in every
    // frame of `test_moves`; read exactly, the nudges fall either side in place. Clearly
    // within, the same; clearly past, apart by the origin alone
    const tol = Tolerance.fromZone(GUARD_ZONE);
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        for (NUDGES) |nudge| {
            errdefer std.debug.print("the origin nudged {e}\n", .{nudge});
            try expectByTerm(&planeCase(tol.zone + nudge, move, tol), PLANE_ORIGIN, .at_tolerance);
        }
        try expectByTerm(&planeCase(INSIDE * tol.zone, move, tol), PLANE_ORIGIN, .same);
        try expectByTerm(&planeCase(OUTSIDE * tol.zone, move, tol), PLANE_ORIGIN, .apart);
    }
}

/// Kept plane `a` through `CROSSING` facing z and plane `b` through the line along y there,
/// turned about it by the angle whose sine is `sine`, its origin `CROSSING` (on `a`), both
/// placed by `move`, compared with their keys measured from `at`.
fn tiltedPlanes(sine: f64, at: Vec3, move: test_moves.Move, tol: Tolerance) [3]canonical.Comparison {
    const cosine = @sqrt(1 - sine * sine);
    const a: surfaces.Plane = .{ .frame = Frame.init(CROSSING, vec.X3, vec.Z3) };
    const b: surfaces.Plane = .{ .frame = Frame.init(CROSSING, .{ cosine, 0, sine }, .{ -sine, 0, cosine }) };
    const m = &move.affine;
    return canonical.samePlane(
        .{ .frame = transform.frame(a.frame, m, 1) },
        .{ .frame = transform.frame(b.frame, m, 1) },
        m.point(at),
        tol,
    );
}

/// The angle case placed by `move`: the planes of `tiltedPlanes` with `1 − cos` of their
/// tilt `one_minus_cos`, their keys from a point of their shared line, both 0, and `b`'s
/// origin on `a`: the angle alone measures them.
fn planeAngleCase(one_minus_cos: f64, move: test_moves.Move, tol: Tolerance) [3]canonical.Comparison {
    const cosine = 1 - one_minus_cos;
    return tiltedPlanes(@sqrt(1 - cosine * cosine), vec.addScaled(CROSSING, vec.Y3, PLANE_KEY_ALONG), move, tol);
}

/// The key case placed by `move`: the planes of `tiltedPlanes` turned so that `LEVER`
/// times the sine is `off`, their keys from a point of `a` `LEVER` across the shared line,
/// `off` over `b`: the keys `off` apart; the angle (`1 − cos` 1.25e-11 at the zone) and
/// `b`'s origin, on `a`, far within their limits.
fn planeKeyCase(off: f64, move: test_moves.Move, tol: Tolerance) [3]canonical.Comparison {
    return tiltedPlanes(off / LEVER, vec.addScaled(CROSSING, vec.X3, LEVER), move, tol);
}

test "canonical: a plane whose angle alone is the angular tolerance from a kept plane's to rounding is at the tolerance in every frame" {
    // `samePlane`'s angle, a kept guard since find ky: the revolve's caps, through its
    // axis, were the construction that put it at its band alone, and are asked with their
    // reach now, so this case holds it. At `1 − cos` the angular tolerance to a nudge
    // within the band it is refused in every frame of `test_moves`. Clearly within, the
    // same; clearly past, apart by the angle alone
    const tol = Tolerance.fromZone(GUARD_ZONE);
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        for (ANGLE_NUDGES) |nudge| {
            errdefer std.debug.print("1 - cos nudged {e}\n", .{nudge});
            try expectByTerm(&planeAngleCase(tol.angle + nudge, move, tol), PLANE_ANGLE, .at_tolerance);
        }
        try expectByTerm(&planeAngleCase(INSIDE * tol.angle, move, tol), PLANE_ANGLE, .same);
        try expectByTerm(&planeAngleCase(OUTSIDE * tol.angle, move, tol), PLANE_ANGLE, .apart);
    }
}

test "canonical: a plane whose key alone is the zone from a kept plane's to rounding is at the tolerance in every frame" {
    // `samePlane`'s key, a kept guard since find ky (band_test.zig's revolve reached it
    // through caps asked with no corners, its key point a vertex off the axis). At the zone
    // to a nudge within the band it is refused in every frame of `test_moves`. Clearly
    // within, the same; clearly past, apart by the key alone
    const tol = Tolerance.fromZone(GUARD_ZONE);
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}\n", .{move.name});
        for (NUDGES) |nudge| {
            errdefer std.debug.print("the key nudged {e}\n", .{nudge});
            try expectByTerm(&planeKeyCase(tol.zone + nudge, move, tol), PLANE_KEY, .at_tolerance);
        }
        try expectByTerm(&planeKeyCase(INSIDE * tol.zone, move, tol), PLANE_KEY, .same);
        try expectByTerm(&planeKeyCase(OUTSIDE * tol.zone, move, tol), PLANE_KEY, .apart);
    }
}

/// The record of a line along z through `at`, given from height `z` the way `sense` says.
fn zRecord(at: Vec3, z: f64, sense: f64) curves.Line {
    return .{ .o = .{ at[0], at[1], z }, .d = .{ 0, 0, sense } };
}

/// `line` moved by `m`.
fn movedLine(line: curves.Line, m: *const Affine) curves.Line {
    return .{ .o = m.point(line.o), .d = m.vector(line.d) };
}

/// `nearestLine` over `candidates` in the order `order` gives them, the lines it names
/// (the nearest and the tie's other, null for none): what every order must name alike.
fn picked(tol: Tolerance, candidates: []const canonical.LineCandidate, order: []const usize, ends: [2]Vec3) struct { curves.Line, ?curves.Line } {
    var asked: [MAX_ASKED]canonical.LineCandidate = undefined;
    for (order, 0..) |k, i| asked[i] = candidates[k];
    const pick = canonical.nearestLine(tol, asked[0..order.len], ends);
    return .{ asked[pick.index].line, if (pick.other) |o| asked[o].line else null };
}

/// Every order of `candidates` (at most `MAX_ASKED`) names the same lines as the order
/// given, which it returns.
fn expectEveryOrder(tol: Tolerance, candidates: []const canonical.LineCandidate, ends: [2]Vec3) !struct { curves.Line, ?curves.Line } {
    var order: [MAX_ASKED]usize = undefined;
    for (order[0..candidates.len], 0..) |*o, i| o.* = i;
    const first = picked(tol, candidates, order[0..candidates.len], ends);
    // Heap's permutations
    var c: [MAX_ASKED]usize = @splat(0);
    var i: usize = 1;
    while (i < candidates.len) {
        if (c[i] < i) {
            std.mem.swap(usize, &order[if (i % 2 == 0) 0 else c[i]], &order[i]);
            const got = picked(tol, candidates, order[0..candidates.len], ends);
            errdefer std.debug.print("asked in the order {any}\n", .{order[0..candidates.len]});
            try testing.expect(std.meta.eql(first[0], got[0]));
            try testing.expect(std.meta.eql(first[1], got[1]));
            c[i] += 1;
            i = 1;
        } else {
            c[i] = 0;
            i += 1;
        }
    }
    return first;
}

test "canonical: records of one line given from two origins are a tie, never one place the order picks (finds ju, kf)" {
    // The box's vertical line of ju's run as two of its records gave it, from z = 1 upward
    // and from z = 3 downward, as high off the faces exactly: one line to rounding but two
    // records, a tie in either order (the run takes the line through its ends), as the
    // interner's S16 rule takes them (Leo 2026-12-15). The same record twice is that record
    const tol = Tolerance.fromZone(JU_ZONE);
    const up = zRecord(JU_LINE_AT, 1, 1);
    const down = zRecord(JU_LINE_AT, 3, -1);
    const both = [_]canonical.LineCandidate{ .{ .line = up, .height = JU_HEIGHT }, .{ .line = down, .height = JU_HEIGHT } };
    const got = try expectEveryOrder(tol, &both, JU_ENDS);
    try testing.expect(got[1] != null);
    const twice = [_]canonical.LineCandidate{ .{ .line = up, .height = JU_HEIGHT }, .{ .line = up, .height = JU_HEIGHT } };
    try testing.expectEqual(@as(?curves.Line, null), (try expectEveryOrder(tol, &twice, JU_ENDS))[1]);
}

test "canonical: one line from any origin either way, and two lines mirror images about the ends, are a tie in every order and frame (find ju's family)" {
    // Every pair of records of ju's line (`ONE_LINE_ORIGINS`, each either way), and two
    // lines mirror images about a run's ends (gk's and hz's tie, D28's exception) from the
    // same origins, in every frame of `test_moves` and mirrored in x, y and z: two records
    // a tie naming the same lines in either order, one record twice that record
    const tol = Tolerance.fromZone(JU_ZONE);
    for (test_moves.MOVES) |move| for (test_moves.MIRRORS) |mirror| {
        const m = move.affine.compose(&mirror);
        errdefer std.debug.print("{s}, mirrored by {any}\n", .{ move.name, mirror });
        const ends = [2]Vec3{ m.point(JU_ENDS[0]), m.point(JU_ENDS[1]) };
        const mirror_ends = [2]Vec3{ m.point(MIRROR_ENDS[0]), m.point(MIRROR_ENDS[1]) };
        for (ONE_LINE_ORIGINS) |zx| for ([2]f64{ 1, -1 }) |sx| {
            for (ONE_LINE_ORIGINS) |zy| for ([2]f64{ 1, -1 }) |sy| {
                errdefer std.debug.print("records from {d} way {d} and {d} way {d}\n", .{ zx, sx, zy, sy });
                const x = movedLine(zRecord(JU_LINE_AT, zx, sx), &m);
                const y = movedLine(zRecord(JU_LINE_AT, zy, sy), &m);
                const one = [_]canonical.LineCandidate{ .{ .line = x, .height = JU_HEIGHT }, .{ .line = y, .height = JU_HEIGHT } };
                const got = try expectEveryOrder(tol, &one, ends);
                try testing.expectEqual(!std.meta.eql(x, y), got[1] != null);
                // The mirror images: one each side of the ends
                const a = movedLine(zRecord(.{ MIRROR_OFF, 0, 0 }, zx, sx), &m);
                const b = movedLine(zRecord(.{ -MIRROR_OFF, 0, 0 }, zy, sy), &m);
                const two = [_]canonical.LineCandidate{ .{ .line = a, .height = JU_HEIGHT }, .{ .line = b, .height = JU_HEIGHT } };
                try testing.expect((try expectEveryOrder(tol, &two, mirror_ends))[1] != null);
            };
        };
    };
}

test "canonical: kf's two records mirror images about the run's middle plane are a tie whichever bits an earlier order left them (find kf)" {
    // Find kf's run (the locus_solids session on 69e5705e, the renumbered oracle): on the
    // face x = 1, from y = 1.87 to 2.4867, step 2's horizontal line through the near end
    // and plate 2's line turned 1e-6 through the far end, the run's other face the middle
    // plane of the two. Their heights off the faces are equal in exact geometry; read, they
    // were 2e-16 apart one way as stored and the other way with the chain renumbered (the
    // plane's origin and the tilted direction an ulp apart, `KF_PLANE_YS`, `KF_TILTS`), and
    // the run took the nearer by that rounding, the two 4.9e-7 apart at one end (one line
    // to the largest band). Every such reading, in every order, frame and mirror: a tie
    // naming the same two lines
    const tol = Tolerance.fromZone(KF_ZONE);
    for (test_moves.MOVES) |move| for (test_moves.MIRRORS) |mirror| {
        const m = move.affine.compose(&mirror);
        errdefer std.debug.print("{s}, mirrored by {any}\n", .{ move.name, mirror });
        const ends = [2]Vec3{ m.point(KF_ENDS[0]), m.point(KF_ENDS[1]) };
        const side = surfaces.Plane{ .frame = Frame.fromAxis(m.point(KF_SIDE_AT), vec.normalized(m.vector(vec.X3)).?) };
        for (KF_PLANE_YS) |plane_y| for (KF_TILTS) |tilt| {
            errdefer std.debug.print("the middle plane from y = {d}, the tilt {e}\n", .{ plane_y, tilt });
            const middle = surfaces.Plane{ .frame = Frame.fromAxis(m.point(.{ KF_PLANE_AT[0], plane_y, KF_PLANE_AT[2] }), vec.normalized(m.vector(KF_PLANE_NORMAL)).?) };
            const flat = movedLine(.{ .o = KF_FLAT_AT, .d = vec.Y3 }, &m);
            const tilted = movedLine(.{ .o = KF_TILTED_AT, .d = .{ 0, KF_TILTED_Y, tilt } }, &m);
            var candidates: [2]canonical.LineCandidate = undefined;
            for (&candidates, [2]curves.Line{ flat, tilted }) |*c, line| {
                var off: canonical.LineOff = .{};
                off.over(line, side, ends);
                off.over(line, middle, ends);
                c.* = .{ .line = line, .height = off.height };
            }
            const got = try expectEveryOrder(tol, &candidates, ends);
            try testing.expect(got[1] != null);
        };
    };
}

test "canonical: three records spread over the band and ranked the other way by the ends name one answer in every order (the set, never a running pair)" {
    // Three parallel lines along y beside the ends, the farther from the ends the lower
    // off the faces: the least height anchors the as-near set, so a record within the band
    // of the one within the band of the least is out of it, whatever order chains them (a
    // running nearest by pairs to rounding gave each order its own). Within the set the
    // ends' distances name the representative, and two records are a tie
    const tol = Tolerance.fromZone(KF_ZONE);
    const band = canonical.largestBand(tol);
    const ends = [2]Vec3{ .{ 0, 0, 0 }, .{ 0, 1, 0 } };
    const lines = [3]curves.Line{ .{ .o = .{ 3 * SPREAD_OFF, 0, 0 }, .d = vec.Y3 }, .{ .o = .{ 2 * SPREAD_OFF, 0, 0 }, .d = vec.Y3 }, .{ .o = .{ SPREAD_OFF, 0, 0 }, .d = vec.Y3 } };
    for (SPREADS) |spread| {
        errdefer std.debug.print("heights 0, {d} and {d} bands\n", .{ spread[0], spread[1] });
        const candidates = [3]canonical.LineCandidate{ .{ .line = lines[0], .height = 0 }, .{ .line = lines[1], .height = spread[0] * band }, .{ .line = lines[2], .height = spread[1] * band } };
        const got = try expectEveryOrder(tol, &candidates, ends);
        // The nearest the ends of the set, and the next of it the tie's other
        const in_set: usize = if (spread[1] <= 1) 3 else 2;
        try testing.expect(std.meta.eql(lines[in_set - 1], got[0]));
        try testing.expect(std.meta.eql(lines[in_set - 2], got[1].?));
    }
    // The least alone in its set, the others past the band of it: that record, a copy of it
    // one record
    const alone = [3]canonical.LineCandidate{ .{ .line = lines[0], .height = 0 }, .{ .line = lines[0], .height = 0 }, .{ .line = lines[2], .height = 1.5 * band } };
    const got = try expectEveryOrder(tol, &alone, ends);
    try testing.expect(std.meta.eql(lines[0], got[0]));
    try testing.expectEqual(@as(?curves.Line, null), got[1]);
}
