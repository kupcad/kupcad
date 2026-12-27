const std = @import("std");
const canonical = @import("canonical.zig");
const incidence = @import("incidence.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Decider = incidence.Decider;
const Verdict = incidence.Verdict;
const holds = incidence.holds;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

/// Random segments and points within 2e-5 of them (`segmentDistance2`'s symmetry test).
const SEGMENT2_CASES = 20000;

/// Points 2e-5 from a segment (a random search's, the first two in place, the third 1e3
/// out) whose distance from it, read from either end, falls either side of the edge of
/// D27's band about the tolerance at `scale` (the audit of 2026-12-06, H3).
const H3_CASES = [_]struct { p0: Vec3, p1: Vec3, q: Vec3, scale: f64 }{
    .{ .p0 = .{ 0.1231447070802455, -0.09874403107245144, 0.2135520876087652 }, .p1 = .{ -0.14720710162981987, -1.6338434478734867, -1.3012351945103027 }, .q = .{ -0.025102058927496024, -0.9406157636318027, -0.6171893079712444 }, .scale = 1.5 },
    .{ .p0 = .{ 0.05347759213370329, 0.24511948938160766, -0.024518692957365584 }, .p1 = .{ -1.2200704657257173, -1.1990479280011326, -1.7385376953856284 }, .q = .{ 0.04283654847348337, 0.2330664608667914, -0.038854881458434645 }, .scale = 1.5 },
    .{ .p0 = .{ 479.7970361572942, 312.83147293157134, 100.14515979674188 }, .p1 = .{ 481.6967671878756, 312.5903095715555, 101.89994285612468 }, .q = .{ 479.92201452034743, 312.81560493783195, 100.26062961685277 }, .scale = 1500 },
};

/// Find kr's edge and plane: a wall's upright edge 2.5 long at x = 3 − 4.5e-5 and a hull's
/// face turned 0.3 about x (its unit normal and its offset), the crossing 2 ulps apart in z
/// interpolated from either end.
const KR_ENDS = [2]Vec3{
    .{ @bitCast(@as(u64, 0x4007ffe86833c580)), @bitCast(@as(u64, 0x3ffffffac1d29dc8)), @bitCast(@as(u64, 0x3ff4083126e99bed)) },
    .{ @bitCast(@as(u64, 0x4007ffe86833c580)), @bitCast(@as(u64, 0x3ffffffac1d29dc7)), @bitCast(@as(u64, 0x400e04189374cdf6)) },
};
const KR_NORMAL: Vec3 = .{ 0, 4.6656056766778126e-1, 8.844892518835474e-1 };
const KR_OFFSET = -3.409188730504217;
/// Triangles of each shape and size the height of a point over three corners is read at,
/// their lengths and widths (`CornersPlane`), the shape of the third corner's place along
/// the first two (beside an end a needle, between them a cap), and the draws of each.
const PLANE_LONG = [_]f64{ 1, 1e2, 1e4, 1e5, 1e6 };
const PLANE_WIDE = [_]f64{ 1e-4, 1e-2, 1, 1e2 };
const PLANE_THIRD = [_]f64{ 1e-6, 0.3, 1 };
const PLANE_CASES = 60;
/// Two segments' lengths, the angles between them in radians, the least of their lines'
/// distance (find od, `segmentsNearest`), and the draws of each.
const SEGMENTS_LONG = [_]f64{ 1e-3, 1, 1e3, 1e4, 1e5, 1e6 };
const SEGMENTS_LEAN = [_]f64{ 1e-13, 1e-11, 1e-9, 1e-7, 1e-5, 1e-3, 1 };
const SEGMENTS_CASES = 40;
/// What two segments' distance is good to, in ulps of their points' size.
const SEGMENTS_ULPS = 4;
/// The planes of the crossing test about find kr's: its own, and moved along the edge both
/// ways, a quarter and a hair.
const KR_SHIFTS = [_]f64{ 0, 0.25, -0.25, 1e-3, -1e-3 };

test "incidence: within, beyond and at the reach" {
    const tol = Tolerance.fromZone(1e-5);
    const d: Decider = .{ .tol = tol, .scale = 10 };
    try std.testing.expectEqual(Verdict.same, d.onPlane(-2.4e-5, 5e-6));
    try std.testing.expectEqual(Verdict.apart, d.onPlane(2.6e-5, 5e-6));
    try std.testing.expect(d.onPlane(2.5e-5 + 1e-13, 5e-6) == .at_tolerance);
    try std.testing.expect(d.merged(4e-5, 1e-5, 1e-5) == .at_tolerance);
    try std.testing.expectEqual(Verdict.apart, d.onCurve(2.1e-5, 0));
    try std.testing.expect(holds(d.onCurve(2e-5, 0)) and !holds(.apart));
    // The band holds every decision's
    try std.testing.expect(d.band() >= canonical.Comparison.distance(0, 4e-5, 10).band);
}

test "incidence: two parts decided together, at the tolerance only where the outcome hangs on it" {
    const at: Verdict = .{ .at_tolerance = canonical.Comparison.distance(2e-5, 2e-5, 1) };
    const parts = [_]Verdict{ .same, .apart, at };
    for (parts) |x| for (parts) |y| {
        const or_ = canonical.either(x, y);
        const and_ = canonical.both(x, y);
        // Whichever part is asked first
        try std.testing.expectEqual(std.meta.activeTag(or_), std.meta.activeTag(canonical.either(y, x)));
        try std.testing.expectEqual(std.meta.activeTag(and_), std.meta.activeTag(canonical.both(y, x)));
        // A part that is the same settles "either", one apart settles "both", whatever
        // the other; otherwise a part at the tolerance leaves the outcome open
        if (x == .same or y == .same) try std.testing.expect(or_ == .same) else if (x == .apart and y == .apart) try std.testing.expect(or_ == .apart) else try std.testing.expect(or_ == .at_tolerance);
        if (x == .apart or y == .apart) try std.testing.expect(and_ == .apart) else if (x == .same and y == .same) try std.testing.expect(and_ == .same) else try std.testing.expect(and_ == .at_tolerance);
    };
}

test "incidence: a point's distance from an edge's segment, and its verdict, are the same whichever end the edge starts at, moved, mirrored and turned (the audit of 2026-12-06, H3)" {
    // Points 2e-5 from a segment where the reading from the given end straddles the edge
    // of D27's band about the tolerance: `at_tolerance` one way round, apart the other
    const tol = Tolerance.fromZone(1e-5);
    const d0: Decider = .{ .tol = tol, .scale = H3_CASES[0].scale };
    const from_start = [2]f64{ fromStart(H3_CASES[0].p0, H3_CASES[0].p1, H3_CASES[0].q), fromStart(H3_CASES[0].p1, H3_CASES[0].p0, H3_CASES[0].q) };
    try std.testing.expect(std.meta.activeTag(d0.within(from_start[0], tol.xsect)) != std.meta.activeTag(d0.within(from_start[1], tol.xsect)));
    const places = [_]mat.Affine{
        mat.Affine.identity,
        mat.Affine.translate(.{ 1e5, -2e5, 3e5 }),
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        mat.Affine.rotateAbout(.{ 2, 2, 0 }, vec.Z3, std.math.pi / 2.0),
    };
    for (H3_CASES) |c| for (places) |place| {
        const p0 = place.point(c.p0);
        const p1 = place.point(c.p1);
        const q = place.point(c.q);
        const d: Decider = .{ .tol = tol, .scale = c.scale + vec.length(place.point(.{ 0, 0, 0 })) };
        try std.testing.expectEqual(incidence.segmentDistance(p0, p1, q), incidence.segmentDistance(p1, p0, q));
        const verdicts = [2]Verdict{ d.within(incidence.segmentDistance(p0, p1, q), tol.xsect), d.within(incidence.segmentDistance(p1, p0, q), tol.xsect) };
        try std.testing.expectEqual(std.meta.activeTag(verdicts[0]), std.meta.activeTag(verdicts[1]));
    };
}

test "incidence: a point beside an edge's end with no gap, not merged with the end vertex, is on the edge by its gap alike before, at and past the end (find ih)" {
    const tol = Tolerance.fromZone(1e-5);
    const d: Decider = .{ .tol = tol, .scale = 10 };
    // Find ih's crossing: 3.16e-5 from the edge's end with no gap, square to the edge, its
    // gap 1e-5 (a reach of 3e-5), the edge's other end gapped 5e-6 (its gap). Apart from
    // the end vertex, and on the edge with its foot before the end, at it or past it,
    // whichever end the edge starts at
    const p0: Vec3 = .{ 0, 0, 2 };
    const p1: Vec3 = .{ 0, 0, 0 };
    const gap_q = 1e-5;
    const edge_gap = incidence.edgeGap(5e-6, 0);
    for ([_]f64{ 1e-12, 0, -1e-12 }) |along| {
        const q: Vec3 = .{ 3e-5, 1e-5, along };
        try std.testing.expectEqual(Verdict.apart, d.merged(vec.distance(q, p1), gap_q, 0));
        for ([2]f64{ incidence.segmentDistance(p0, p1, q), incidence.segmentDistance(p1, p0, q) }) |chord| {
            try std.testing.expectEqual(Verdict.same, d.onEdgeOrLine(chord, std.math.inf(f64), gap_q, edge_gap));
        }
    }
}

/// How far `q` lies from the segment from `p0` to `p1`, measured from `p0`: the reading
/// from the given end, which rounds by the order.
fn fromStart(p0: Vec3, p1: Vec3, q: Vec3) f64 {
    const d = vec.sub(p1, p0);
    const s = std.math.clamp(vec.dot(vec.sub(q, p0), d) / vec.lengthSq(d), 0, 1);
    return vec.distance(q, vec.addScaled(p0, d, s));
}

test "incidence: a point's distance from a segment in a plane is the same to the last bit whichever end the segment starts at, mirrored in x or y and turned a quarter (the audit of 2026-12-14, O3-b)" {
    // Measured from the first end given, or from the lesser by x then y (`pave.pointGap`,
    // a sketch's runs, the overlap rules, the tessellator), three in four of these differed
    // in their last bits reversed or mirrored, and a decision at D27's band was made in
    // place and refused mirrored (find A's class in the plane)
    var prng = std.Random.DefaultPrng.init(0x5e6);
    const r = prng.random();
    const frames = [_][2]Vec2{ .{ .{ -1, 0 }, .{ 0, 1 } }, .{ .{ 1, 0 }, .{ 0, -1 } }, .{ .{ 0, -1 }, .{ 1, 0 } } };
    for (0..SEGMENT2_CASES) |_| {
        const a: Vec2 = .{ r.float(f64) * 10 - 5, r.float(f64) * 10 - 5 };
        const b: Vec2 = .{ r.float(f64) * 10 - 5, r.float(f64) * 10 - 5 };
        const t = r.float(f64) * 1.2 - 0.1;
        const q = vec.add2(vec.addScaled2(a, vec.sub2(b, a), t), .{ 2e-5 * (r.float(f64) - 0.5), 2e-5 * (r.float(f64) - 0.5) });
        const d = incidence.segmentDistance2(a, b, q);
        try std.testing.expectEqual(d, incidence.segmentDistance2(b, a, q));
        for (frames) |m| {
            const f = struct {
                fn of(n: [2]Vec2, p: Vec2) Vec2 {
                    return .{ n[0][0] * p[0] + n[0][1] * p[1], n[1][0] * p[0] + n[1][1] * p[1] };
                }
            }.of;
            try std.testing.expectEqual(d, incidence.segmentDistance2(f(m, a), f(m, b), f(m, q)));
            try std.testing.expectEqual(d, incidence.segmentDistance2(f(m, b), f(m, a), f(m, q)));
        }
    }
}

test "incidence: an edge's crossing of a plane is the same to the last bit whichever end the edge starts at, along the edge, halfway, far out, mirrored and turned (find kr)" {
    // Interpolated from the end given first, find kr's crossing was 2 ulps apart in z as
    // the edge ran up or down (a section's line through it and a vertex 5e-5 away carried
    // that 1.8e-11 along a run 1.75 long, and a chain's area moved with its operands
    // renumbered)
    const h = [2]f64{ vec.dot(KR_NORMAL, KR_ENDS[0]) + KR_OFFSET, vec.dot(KR_NORMAL, KR_ENDS[1]) + KR_OFFSET };
    try std.testing.expect(!std.meta.eql(vec.lerp(KR_ENDS[0], KR_ENDS[1], h[0] / (h[0] - h[1])), vec.lerp(KR_ENDS[1], KR_ENDS[0], h[1] / (h[1] - h[0]))));
    const places = [_]mat.Affine{
        mat.Affine.identity,
        mat.Affine.translate(.{ 1e5, -2e5, 3e5 }),
        mat.Affine.mirror(vec.X3),
        mat.Affine.mirror(vec.Y3),
        mat.Affine.mirror(vec.Z3),
        mat.Affine.rotateAbout(.{ 2, 2, 0 }, vec.Z3, std.math.pi / 2.0),
    };
    for (KR_SHIFTS) |shift| for (places) |place| {
        const p0 = place.point(KR_ENDS[0]);
        const p1 = place.point(KR_ENDS[1]);
        const n = place.vector(KR_NORMAL);
        const on = place.point(vec.scale(KR_NORMAL, shift - KR_OFFSET));
        const h0 = vec.dot(n, vec.sub(p0, on));
        const h1 = vec.dot(n, vec.sub(p1, on));
        const q = incidence.planeCrossing(p0, h0, p1, h1);
        try std.testing.expectEqual(q, incidence.planeCrossing(p1, h1, p0, h0));
        // On the plane and the edge to their rounding where the edge lies
        const size = vec.length(p0) + vec.length(p1);
        try std.testing.expect(@abs(vec.dot(n, vec.sub(q, on))) <= 16 * std.math.floatEps(f64) * size);
        try std.testing.expect(incidence.segmentDistance(p0, p1, q) <= 16 * std.math.floatEps(f64) * size);
    };
    // The ends as high either side: the middle of the two readings, alike either way round
    const tie = incidence.planeCrossing(KR_ENDS[0], -0.75, KR_ENDS[1], 0.75);
    try std.testing.expectEqual(tie, incidence.planeCrossing(KR_ENDS[1], 0.75, KR_ENDS[0], -0.75));
    try std.testing.expect(vec.distance(tie, vec.lerp(KR_ENDS[0], KR_ENDS[1], 0.5)) <= 4 * std.math.floatEps(f64) * 4);
}

/// The height of `p` over the plane of `t`, exactly but for f128's rounding.
fn heightExactly(t: [3]Vec3, p: Vec3) f128 {
    var d: [3][3]f128 = undefined;
    for ([_]Vec3{ t[1], t[2], p }, &d) |q, *v| for (v, q, t[0]) |*x, a, b| {
        x.* = @as(f128, a) - b;
    };
    const n: [3]f128 = .{ d[0][1] * d[1][2] - d[0][2] * d[1][1], d[0][2] * d[1][0] - d[0][0] * d[1][2], d[0][0] * d[1][1] - d[0][1] * d[1][0] };
    return (n[0] * d[2][0] + n[1] * d[2][1] + n[2] * d[2][2]) / @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
}

test "incidence: a point's height over a triangle's plane is good to a few ulps of its size however long and thin, to the last bit the same from any corner, negated run the other way (find D1)" {
    var prng = std.Random.DefaultPrng.init(0xd1);
    const random = prng.random();
    for (PLANE_LONG) |long| for (PLANE_WIDE) |wide| for (PLANE_THIRD) |third| for (0..PLANE_CASES) |_| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = mat.Affine.rotate(axis, 3 * random.float(f64));
        const w = @min(wide, long);
        var t = [3]Vec3{ .{ 0, 0, 0 }, .{ long, 0, 0 }, .{ long * third, w, 0 } };
        for (&t) |*c| c.* = m.point(c.*);
        const p = m.point(.{ long * random.float(f64), w * random.float(f64), 1e-5 * (2 * random.float(f64) - 1) });
        const plane = incidence.CornersPlane.through(t).?;
        const h = plane.height(p);
        const size = 2 * canonical.magnitude(&(t ++ [1]Vec3{p}));
        const off: f64 = @floatCast(@abs(h - heightExactly(t, p)));
        if (!(off <= incidence.HEIGHT_ULPS * std.math.floatEps(f64) * size)) {
            std.debug.print("{any} {any}: {e} off, {e} ulps of the size\n", .{ t, p, off, off / (std.math.floatEps(f64) * size) });
            return error.TestUnexpectedResult;
        }
        try std.testing.expectEqual(h, incidence.CornersPlane.through(.{ t[1], t[2], t[0] }).?.height(p));
        try std.testing.expectEqual(h, incidence.CornersPlane.through(.{ t[2], t[0], t[1] }).?.height(p));
        try std.testing.expectEqual(-h, incidence.CornersPlane.through(.{ t[1], t[0], t[2] }).?.height(p));
    };
    // Corners on one line exactly have no plane
    try std.testing.expectEqual(null, incidence.CornersPlane.through(.{ .{ 0.1, 0.2, 0.3 }, .{ 0.4, 0.8, 1.2 }, .{ 0.2, 0.4, 0.6 } }));
}

const Q3 = [3]f128;

fn quad(p: Vec3) Q3 {
    return .{ p[0], p[1], p[2] };
}

fn plusQ(a: Q3, k: f128, b: Q3) Q3 {
    return .{ a[0] + k * b[0], a[1] + k * b[1], a[2] + k * b[2] };
}

fn dotQ(a: Q3, b: Q3) f128 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn crossQ(a: Q3, b: Q3) Q3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

/// How far `p` is from the segment between `a` and `b`, exactly but for f128's rounding.
fn footExactly(p: Q3, a: Q3, b: Q3) f128 {
    const d = plusQ(b, -1, a);
    const s = @max(0, @min(1, dotQ(plusQ(p, -1, a), d) / dotQ(d, d)));
    const off = plusQ(plusQ(p, -1, a), -s, d);
    return @sqrt(dotQ(off, off));
}

/// How far apart two segments are, exactly but for f128's rounding: the least of their ends'
/// and, where the common perpendicular falls inside both, its length, `(c − a)·n / |n|`.
fn segmentsExactly(s: [4]Vec3) f128 {
    const a, const b, const c, const e = .{ quad(s[0]), quad(s[1]), quad(s[2]), quad(s[3]) };
    const least = @min(@min(footExactly(a, c, e), footExactly(b, c, e)), @min(footExactly(c, a, b), footExactly(e, a, b)));
    const u = plusQ(b, -1, a);
    const v = plusQ(e, -1, c);
    const w = plusQ(c, -1, a);
    const n = crossQ(u, v);
    const nn = dotQ(n, n);
    if (!(nn > 0)) return least;
    const x = dotQ(crossQ(w, v), n) / nn;
    const y = dotQ(crossQ(w, u), n) / nn;
    if (!(x > 0 and x < 1 and y > 0 and y < 1)) return least;
    return @min(least, @abs(dotQ(w, n)) / @sqrt(nn));
}

test "incidence: two segments' distance is good to a few ulps of their size however long and nearly parallel, and is that of the two points named (find od)" {
    var prng = std.Random.DefaultPrng.init(0x0d);
    const random = prng.random();
    for (SEGMENTS_LONG) |long| for (SEGMENTS_LONG) |other| for (SEGMENTS_LEAN) |lean| for (0..SEGMENTS_CASES) |_| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = mat.Affine.rotate(axis, 3 * random.float(f64));
        const x = random.float(f64);
        const y = random.float(f64);
        const gap = 4e-5 * random.float(f64);
        var s = [4]Vec3{ .{ -x * long, 0, 0 }, .{ (1 - x) * long, 0, 0 }, .{ -y * other, -y * other * lean, gap }, .{ (1 - y) * other, (1 - y) * other * lean, gap } };
        for (&s) |*p| p.* = m.point(p.*);
        const near = incidence.segmentsNearest(s[0], s[1], s[2], s[3]);
        const allowed = SEGMENTS_ULPS * std.math.floatEps(f64) * canonical.magnitude(&s);
        const off: f64 = @floatCast(@abs(near.distance - segmentsExactly(s)));
        if (!(off <= allowed)) {
            std.debug.print("{any}: {e} off, {e} allowed\n", .{ s, off, allowed });
            return error.TestUnexpectedResult;
        }
        try std.testing.expect((near.distance - vec.distance(near.p, near.q)) <= allowed);
        const on = [_]f128{ footExactly(quad(near.p), quad(s[0]), quad(s[1])), footExactly(quad(near.q), quad(s[2]), quad(s[3])) };
        for (on) |d| try std.testing.expect(d <= allowed);
    };
}
