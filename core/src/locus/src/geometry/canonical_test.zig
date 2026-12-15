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

/// The kept guards' cases (`sameLine`'s key, `samePlane`'s origin: comparisons no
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
/// The comparisons each case puts at its limit: `sameLine`'s key, `samePlane`'s origin.
const LINE_KEY = 1;
const PLANE_ORIGIN = 2;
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

/// The record of a line along z through `at`, given from height `z` the way `sense` says.
fn zRecord(at: Vec3, z: f64, sense: f64) curves.Line {
    return .{ .o = .{ at[0], at[1], z }, .d = .{ 0, 0, sense } };
}

/// `line` moved by `m`.
fn movedLine(line: curves.Line, m: *const Affine) curves.Line {
    return .{ .o = m.point(line.o), .d = m.vector(line.d) };
}

/// The rank of `y` against `x`, from the rank of `x` against `y`.
fn converse(r: canonical.LineRank) canonical.LineRank {
    return switch (r) {
        .nearer => .farther,
        .farther => .nearer,
        .same_place, .tied => r,
    };
}

test "canonical: records of one line given from two origins are one place, their feet an ulp apart (find ju)" {
    // The box's vertical line of ju's run as two of its records gave it, from z = 1 upward
    // and from z = 3 downward, as high off the faces exactly: the lower end's foot is
    // 0.02805637176907394 from the one and an ulp more from the other, which the feet read
    // exactly took for two lines tied, and the run the line through its ends
    const tol = Tolerance.fromZone(JU_ZONE);
    const up = zRecord(JU_LINE_AT, 1, 1);
    const down = zRecord(JU_LINE_AT, 3, -1);
    try testing.expectEqual(canonical.LineRank.same_place, canonical.rankLines(tol, up, JU_HEIGHT, down, JU_HEIGHT, JU_ENDS));
    try testing.expectEqual(canonical.LineRank.same_place, canonical.rankLines(tol, down, JU_HEIGHT, up, JU_HEIGHT, JU_ENDS));
}

test "canonical: one line from any origin either way is never a tie in any order or frame; two lines mirror images about the ends stay tied (find ju's family)" {
    // Every pair of records of ju's line (`ONE_LINE_ORIGINS`, each either way) asked both
    // ways round, in every frame of `test_moves` and mirrored in x, y and z: never tied
    // (one place, or nearer by a measure's rounding, which leaves the edge where either
    // puts it), and each order the converse of the other. Against them two lines mirror
    // images about a run's ends (gk's and hz's tie, D28's exception), from the same origins:
    // tied in place and mirrored, never one place in any frame
    const tol = Tolerance.fromZone(JU_ZONE);
    for (test_moves.MOVES) |move| for (test_moves.MIRRORS) |mirror| {
        const m = move.affine.compose(&mirror);
        const exact = move.exact() and move.base == 0;
        errdefer std.debug.print("{s}, mirrored by {any}\n", .{ move.name, mirror });
        const ends = [2]Vec3{ m.point(JU_ENDS[0]), m.point(JU_ENDS[1]) };
        const mirror_ends = [2]Vec3{ m.point(MIRROR_ENDS[0]), m.point(MIRROR_ENDS[1]) };
        for (ONE_LINE_ORIGINS) |zx| for ([2]f64{ 1, -1 }) |sx| {
            for (ONE_LINE_ORIGINS) |zy| for ([2]f64{ 1, -1 }) |sy| {
                errdefer std.debug.print("records from {d} way {d} and {d} way {d}\n", .{ zx, sx, zy, sy });
                const x = movedLine(zRecord(JU_LINE_AT, zx, sx), &m);
                const y = movedLine(zRecord(JU_LINE_AT, zy, sy), &m);
                const r = canonical.rankLines(tol, x, JU_HEIGHT, y, JU_HEIGHT, ends);
                try testing.expect(r != .tied);
                try testing.expectEqual(converse(r), canonical.rankLines(tol, y, JU_HEIGHT, x, JU_HEIGHT, ends));
                // The mirror images: one each side of the ends
                const a = movedLine(zRecord(.{ MIRROR_OFF, 0, 0 }, zx, sx), &m);
                const b = movedLine(zRecord(.{ -MIRROR_OFF, 0, 0 }, zy, sy), &m);
                const t = canonical.rankLines(tol, a, JU_HEIGHT, b, JU_HEIGHT, mirror_ends);
                try testing.expect(t != .same_place);
                if (exact) try testing.expectEqual(canonical.LineRank.tied, t);
                try testing.expectEqual(converse(t), canonical.rankLines(tol, b, JU_HEIGHT, a, JU_HEIGHT, mirror_ends));
            };
        };
    };
}
