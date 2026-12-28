//! `meeting.zig` against the same places in quadruple precision: on both curves to the rounding
//! of their coordinates, over radii, lengths, distances and depths on logarithmic scales.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const canonical = @import("canonical.zig");
const meeting = @import("meeting.zig");

const Vec2 = vec.Vec2;
const DRAWS = 200;

/// How far `p` lies from the circle of radius `r` about `c`.
fn offCircle(p: Vec2, c: Vec2, r: f64) f64 {
    const x = @as(f128, p[0]) - c[0];
    const y = @as(f128, p[1]) - c[1];
    return @floatCast(@abs(@sqrt(x * x + y * y) - @as(f128, r)));
}

/// How far `p` lies from the line through `a` and `b`.
fn offLine(p: Vec2, a: Vec2, b: Vec2) f64 {
    const dx = @as(f128, b[0]) - a[0];
    const dy = @as(f128, b[1]) - a[1];
    return @floatCast(@abs(dx * (@as(f128, p[1]) - a[1]) - dy * (@as(f128, p[0]) - a[0])) / @sqrt(dx * dx + dy * dy));
}

/// A direction, one in four along an axis.
fn direction(random: std.Random) Vec2 {
    if (random.uintLessThan(u8, 4) == 0) return ([4]Vec2{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } })[random.uintLessThan(u8, 4)];
    const t = random.float(f64) * 2 * std.math.pi;
    return .{ @cos(t), @sin(t) };
}

test "meeting: a line crosses a circle on both, to the rounding of its nearer end, whatever its length and the circle's radius, the same points from either end (find rb: 1.4 zones off a circle of 0.1 on a line of 1e6)" {
    var prng = std.Random.DefaultPrng.init(3);
    const random = prng.random();
    for ([_]f64{ 1e-3, 1, 1e2, 1e4, 1e6 }) |length| for ([_]f64{ 1e-4, 1e-2, 1, 100, 1e5 }) |r| for (0..DRAWS) |_| {
        errdefer std.debug.print("a line of {e}, a circle of {e}\n", .{ length, r });
        const d = direction(random);
        const c: Vec2 = .{ random.float(f64) - 0.5, random.float(f64) - 0.5 };
        // As deep as the radius, or within a millionth of touching
        const depth = if (random.boolean()) 2 * random.float(f64) - 1 else 1 - 1e-6 * random.float(f64);
        const m = vec.addScaled2(c, vec.perp2(d), depth * r);
        // From as far as the line is long, or from beside the circle
        const a = vec.addScaled2(m, d, -(if (random.boolean()) length else r) * (1.05 + random.float(f64)));
        const b = vec.addScaled2(m, d, length * (0.05 + random.float(f64)));
        if (!(predicates.lineCircleDiscriminant(a, b, c, r) > 0)) continue;
        const points = meeting.LineCircle.of(a, b, c, r).crossings();
        const back = meeting.LineCircle.of(b, a, c, r).crossings();
        const band = canonical.roundingAt(vec.length2(c) + r + @min(vec.distance2(a, c), vec.distance2(b, c)));
        for (points, [2]Vec2{ back[1], back[0] }) |p, q| {
            try testing.expect(offCircle(p, c, r) <= band);
            try testing.expect(offLine(p, a, b) <= band);
            try testing.expect(vec.distance2(p, q) <= band * @max(1, 1 / @sqrt(@max(1 - depth * depth, 1e-12))));
        }
        try testing.expect(vec.dot2(vec.sub2(points[1], points[0]), d) >= 0);
    };
}

test "meeting: two circles cross on both, to the rounding of their radii, however near one circle they are, the same points whichever comes first (find rb: 1.96 zones off both at 1e4 and thousands at 1e5)" {
    var prng = std.Random.DefaultPrng.init(4);
    const random = prng.random();
    for ([_]f64{ 1e-2, 1, 50, 1e4, 1e5, 1e6 }) |r| for ([_]f64{ 1e-5, 1e-3, 0.1, 1 }) |share| for (0..DRAWS) |_| {
        // From a zone apart up to a share of the radius, the radii as near
        const apart = @max(1e-5, share * r * random.float(f64));
        const other = r + apart * (2 * random.float(f64) - 1);
        const c: Vec2 = .{ random.float(f64) * 10, random.float(f64) * 10 };
        const d = direction(random);
        const e = vec.addScaled2(c, d, apart);
        if (predicates.circlePair(c, r, e, other) != .crossing) continue;
        const dist = vec.distance2(c, e);
        const u = vec.scale2(vec.sub2(e, c), 1 / dist);
        const chord = meeting.CommonChord.of(r, other, dist);
        const back = meeting.CommonChord.of(other, r, dist);
        try testing.expectEqual(chord.from_middle, -back.from_middle);
        try testing.expectEqual(chord.half, back.half);
        const foot = vec.addScaled2(vec.scale2(vec.add2(c, e), 0.5), u, chord.from_middle);
        const band = canonical.roundingAt(vec.length2(c) + r + apart);
        for ([_]f64{ -chord.half, chord.half }) |h| {
            const p = vec.addScaled2(foot, vec.perp2(u), h);
            try testing.expect(offCircle(p, c, r) <= band);
            try testing.expect(offCircle(p, e, other) <= band);
        }
    };
}

test "meeting: the stretch of a circle within a reach of a point beside it, on any radius (find rb: none on a radius of 1000)" {
    for ([_]f64{ 1e-4, 1, 1e3, 1e5 }) |r| for ([_]f64{ -0.99, -0.5, 0, 0.5, 0.99 }) |share| {
        const reach = 1e-5;
        const d = r + share * reach;
        const angle = meeting.angleWithin(r, d, reach).?;
        // The distance of the circle's point at that angle from the point
        const x = @as(f128, d) - @as(f128, r) * @cos(@as(f128, angle));
        const y = @as(f128, r) * @sin(@as(f128, angle));
        try testing.expectApproxEqAbs(@as(f64, reach), @as(f64, @floatCast(@sqrt(x * x + y * y))), 1e-6 * reach + canonical.roundingAt(r));
    };
    try testing.expectEqual(null, meeting.angleWithin(1, 1.1, 1e-5));
    try testing.expectEqual(null, meeting.angleWithin(1e-6, 1e-6, 1e-5));
}
