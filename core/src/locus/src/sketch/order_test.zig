//! The order about a vertex of curves leaving it one way (`overlay.orderAbout`), against an
//! order known without the kernel: a circle through a vertex stands at the distance `d` from
//! it in the direction `angle + asin(bend·d/2)`, so the angle between two such curves at one
//! distance is monotone in it, and two that stand apart one way at both ends of what they
//! share do so all along it (find ls).
const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Vec2 = vec.Vec2;
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const curves = @import("../geometry/curves.zig");
const primitives = @import("../construct/primitives.zig");
const areaOf = @import("../test_helpers.zig").areaOf;
const boolean = @import("boolean.zig");
const offset = @import("offset.zig");
const overlay = @import("overlay.zig");

const tol = Tolerance.fromZone(1e-5);
/// The zones the order is read at.
const ZONES = [_]f64{ 1e-5, 1e-3 };
/// The shorter curve's length, in zones, and its bend, in turns per zone: under a hundred
/// zones long, where the longer's own first sample is past its end.
const SHORT_LENGTHS = [_]f64{ 25, 59, 90 };
const SHORT_BENDS = [_]f64{ 0, 2.5e-3, -2.5e-3 };
/// How many times as long the longer is, how far beside the shorter's end it passes, in
/// zones, and by how much more it bends back over the shorter's line past that end.
const LONGER = [_]f64{ 2.5, 4 };
const BESIDE = [_]f64{ 1.5, 4 };
const BENDS_BACK = [_]f64{ 1e-3, 3e-3, 5e-3 };
/// The curve leaving the opposite way: its angle off the line, and its length in zones.
const ACROSS_ANGLES = [_]f64{ -0.05, 0, 0.09 };
const ACROSS_LENGTH: f64 = 71.5;
/// A square corner's sides, in zones, the angle an arc 93 zones long leaves off the second
/// at, and its bend, in turns per zone.
const SQUARE_SIDES = [_][2]f64{ .{ 110.95, 29.374 }, .{ 266.6, 37 }, .{ 29.374, 150 } };
const SQUARE_LEANS = [_]f64{ -0.3, -0.1, 0.1, 0.3 };
const SQUARE_BENDS = [_]f64{ 0, 2.7e-3, -2.7e-3, 1.2e-2, -1.2e-2 };
const SQUARE_ARC: f64 = 93;
/// Three lines about a vertex, counter-clockwise: each one's angle and its length in zones.
const SHORT_STARS = [_][3][2]f64{
    .{ .{ -1.22404, 1.1 }, .{ 1.08616, 7.264 }, .{ 3.15312, 1.001 } },
    .{ .{ 0, 1.2 }, .{ 1.9, 1.05 }, .{ 4.1, 1.05 } },
    .{ .{ 0, 1.02 }, .{ 2.094, 1.02 }, .{ 4.189, 1.02 } },
};
/// A piece about a zone long, its length in zones; another over it, its angles and
/// lengths; and an arc between the two, its angles, its radii in zones and its sweep.
const NUB_LEVEL: f64 = 1.2;
const NUB_ANGLES = [_]f64{ 1.4, 1.45 };
const NUB_LENGTHS = [_]f64{ 0.95, 1.01 };
const NUB_ARC_ANGLES = [_]f64{ 1.05, 1.1 };
const NUB_ARC_RADII = [_]f64{ 5, 30 };
const NUB_ARC_SWEEP: f64 = 6;
/// Random tables of readings, and the most curves of one: past those a sort inserts.
const TABLES: usize = 2000;
const TABLE_CURVES: usize = 72;
/// A triangle's corners, one cut off by a nick from one point to another, the nick's sweeps,
/// and the growths.
const NICK_FROM: Vec2 = .{ -3.541985947, -4.368718864 };
const NICK_TO: Vec2 = .{ -3.541928809, -4.368725341 };
const NICK_RIGHT: Vec2 = .{ 5.190726888, -4.445735449 };
const NICK_TOP: Vec2 = .{ -1.046349767, 5.481959569 };
const NICK_SWEEPS = [_]f64{ 1, 2, 2.6 };
const NICK_GROWTHS = [_]f64{ -1.53858e-3, -4e-4, 4e-4, 1.53858e-3 };
/// The frames: turns of `TURN`, each mirrored too, about vertices near the origin and far.
const TURNS: usize = 6;
const TURN: f64 = 1.1;
const VERTICES = [_]Vec2{ .{ 0, 0 }, .{ -518.9, 146.6 } };
/// The height of the sheets over and under a vertex.
const HEIGHT: f64 = 0.02;

/// A turn about the origin after an optional mirror in the y axis, about `at`.
const Frame = struct {
    turn: f64 = 0,
    mirrored: bool = false,
    at: Vec2 = .{ 0, 0 },

    fn place(self: Frame, p: Vec2) Vec2 {
        const x = if (self.mirrored) -p[0] else p[0];
        const c = @cos(self.turn);
        const s = @sin(self.turn);
        return .{ self.at[0] + c * x - s * p[1], self.at[1] + s * x + c * p[1] };
    }
};

/// A curve leaving (0, 0) east or west, `angle` over the x axis and bending up by `bend`
/// (down where less than 0; a line at 0), its end `reach` from the vertex.
const Rising = struct {
    angle: f64,
    bend: f64,
    reach: f64,
    east: bool,
    /// How far over the vertex its circle passes (the vertex welded off it), and how far
    /// over its circle its end is.
    lift: f64 = 0,
    end_lift: f64 = 0,

    /// Its angle over the x axis at the distance `d` from the vertex, on its circle.
    fn angleAt(self: Rising, d: f64) f64 {
        return self.angle + std.math.asin(self.bend * d / 2);
    }

    fn point(self: Rising, d: f64) Vec2 {
        const a = self.angleAt(d);
        return .{ if (self.east) d * @cos(a) else -d * @cos(a), d * @sin(a) };
    }

    fn end(self: Rising) Vec2 {
        const p = self.point(self.reach);
        return .{ p[0], p[1] + self.lift + self.end_lift };
    }

    /// Its circle, from (0, 0), or to it where `back`; null for a line.
    fn arc(self: Rising, back: bool, frame: Frame) ?overlay.Arc {
        if (self.bend == 0) return null;
        const x = -@sin(self.angle) / self.bend;
        const c: Vec2 = .{ if (self.east) x else -x, @cos(self.angle) / self.bend + self.lift };
        return .{ .c = frame.place(c), .r = 1 / @abs(self.bend), .ccw = (((self.bend > 0) == self.east) != back) != frame.mirrored };
    }

    fn leaving(self: Rising, frame: Frame, zone: f64) overlay.Leaving {
        return overlay.leaving(frame.place(.{ 0, 0 }), frame.place(self.end()), self.arc(false, frame), zone);
    }

    /// The point of it `x` from the vertex along the axis.
    fn over(self: Rising, x: f64) Vec2 {
        if (self.bend == 0) return self.point(x / @cos(self.angle));
        // From the circle's centre down (or up) to it, the vertex on the circle
        const r = 1 / @abs(self.bend);
        const cx = -@sin(self.angle) / self.bend;
        const cy = @cos(self.angle) / self.bend;
        const root = @sqrt((r - (x - cx)) * (r + (x - cx)));
        return .{ if (self.east) x else -x, if (self.bend > 0) cy - root else cy + root };
    }

    /// The area under it, over the x axis, to `p` on it: the triangle to `p` less the
    /// segment past that chord.
    fn under(self: Rising, p: Vec2) f64 {
        const triangle = @abs(p[0]) * p[1] / 2;
        if (self.bend == 0) return triangle;
        const r = 1 / @abs(self.bend);
        const segment = r * r / 2 * curves.segmentTerm(2 * std.math.asin(vec.length2(p) / (2 * r)));
        return if (self.bend > 0) triangle - segment else triangle + segment;
    }
};

/// Whether `orderAbout` tells `high` over `low` in `frame`, and `sortAbout` puts them and
/// `across` in their one order, in every order they are given in.
fn inOrder(low: Rising, high: Rising, across: Rising, frame: Frame, zone: f64) !bool {
    const v = frame.place(.{ 0, 0 });
    const given = [_]overlay.Leaving{ low.leaving(frame, zone), high.leaving(frame, zone), across.leaving(frame, zone) };
    // Counter-clockwise from the lower: the higher, then the one across; the other way
    // round where the two leave west, and again mirrored
    const ccw = low.east != frame.mirrored;
    if (overlay.orderAbout(v, given[0], given[1]) != @as(overlay.Turn, if (ccw) .ccw else .cw)) return false;
    if (overlay.orderAbout(v, given[1], given[0]) != @as(overlay.Turn, if (ccw) .cw else .ccw)) return false;
    for (0..3) |first| for ([_]usize{ 1, 2 }) |step| {
        const at = [_]usize{ first, (first + step) % 3, (first + 2 * step) % 3 };
        const ls = [_]overlay.Leaving{ given[at[0]], given[at[1]], given[at[2]] };
        var order: [3]u32 = undefined;
        try overlay.sortAbout(testing.allocator, v, &ls, &order);
        var place: usize = 0;
        while (at[order[place]] != 0) place += 1;
        const next = at[order[(place + 1) % 3]];
        if (next != @as(usize, if (ccw) 1 else 2)) return false;
    };
    return true;
}

test "order about a vertex: two curves leaving it one way are told apart at one distance, the shorter under a hundred zones and the longer bending back over its line past its end, in every frame and order (find ls)" {
    // Each read at its own first sample, the longer was read past the shorter's end, where
    // it stood on the other side of the shorter's line
    var failed: usize = 0;
    for (ZONES) |zone| for (SHORT_LENGTHS) |length| for (SHORT_BENDS) |short_bend| for (LONGER) |longer| for (BESIDE) |beside| for (BENDS_BACK) |back| for ([_]f64{ 1, -1 }) |up| for ([_]bool{ false, true }) |east| {
        const reach = length * zone;
        const short: Rising = .{ .angle = 0.03, .bend = short_bend / zone, .reach = reach, .east = east };
        const bend = (short_bend - up * back) / zone;
        // Beside the shorter's end by so much, on the side it stands on all along
        const angle = short.angleAt(reach) + up * beside / length - std.math.asin(bend * reach / 2);
        const long: Rising = .{ .angle = angle, .bend = bend, .reach = longer * reach, .east = east };
        try testing.expect((long.angle - short.angle) * up > 0);
        for (ACROSS_ANGLES) |across_angle| {
            const across: Rising = .{ .angle = across_angle, .bend = 0, .reach = ACROSS_LENGTH * zone, .east = !east };
            for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
                const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
                if (try inOrder(if (up > 0) short else long, if (up > 0) long else short, across, frame, zone)) continue;
                failed += 1;
                if (failed <= 5) std.debug.print("{any} {any} {any} {any}\n", .{ short, long, across, frame });
            };
        }
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: a piece read as its chord is told from an arc by the circle it runs along, where the chord stands on the arc's other side (find ls)" {
    const Pair = struct { low: Rising, high: Rising };
    const pairs = [_]Pair{
        // Two arcs tangent at the vertex, the longer within the zone of its chord: apart by
        // 0.6 zones at the shorter's middle, on the wrong side by the chord, and by 1.34 at
        // its end, 0.88 by the chord
        .{
            .low = .{ .angle = 0, .bend = -63.96004412479904, .reach = 1.151661552e-3, .east = false },
            .high = .{ .angle = 0, .bend = -43.74469089226097, .reach = 1.332683163e-3, .east = false },
        },
        // The vertex welded off both circles: at half the lower's length it stands 1.06 zones
        // over the higher's chord, 0.05 under its circle, and 14 zones under at its end
        .{
            .low = .{ .angle = 1.167481873834175e-4, .bend = -3.5236214797803363e-4, .reach = 1.2115463955, .east = true, .lift = -6.126386812851784e-6, .end_lift = 3.0092440232034756e-6 },
            .high = .{ .angle = 1.795908312847015e-5, .bend = -6.647371207586691e-6, .reach = 3.272823388606, .east = true, .lift = 8.486088247676046e-6, .end_lift = -4.719144233033278e-6 },
        },
        // The one ending farther off, by its distance, the shorter along itself, read as its
        // chord: 1.06 zones between the nearer end and that one's circle
        .{
            .low = .{ .angle = 0, .bend = -1.2417045850124698e4, .reach = 8.197481507780978e-5, .east = true },
            .high = .{ .angle = 0, .bend = -9.407756713309796e3, .reach = 8.3140677555216e-5, .east = true },
        },
        // The shorter read as its chord, over the longer by up to 1.09 zones, its circle
        // under it all along and 1.7 zones at its end
        .{
            .low = .{ .angle = 0, .bend = 2.1099526557336225e-5, .reach = 1.8444917145, .east = true, .lift = -6.934671748554511e-6, .end_lift = 4.714797623442611e-6 },
            .high = .{ .angle = 0, .bend = 3.317884826783367e-5, .reach = 2.5240871988, .east = true, .lift = -5.927112937826721e-6, .end_lift = 5.899238914570349e-6 },
        },
        // Two as long, the lower read as its chord and over the higher's circle at its middle:
        // the lower's end is within the zone of that circle, the higher's 2.3 zones over the
        // lower's, and either end the nearer by the frame's rounding
        .{
            .low = .{ .angle = 0, .bend = 9.86399857108899e-7, .reach = 7.5376646309687985, .east = true, .lift = -2.1903074983404386e-6, .end_lift = 8.274959397775452e-6 },
            .high = .{ .angle = 0, .bend = 1.4686677123212355e-6, .reach = 7.5376646309687985, .east = true, .lift = 1.2479699583396459e-6, .end_lift = 6.089183772533646e-6 },
        },
    };
    var failed: usize = 0;
    for (pairs, 0..) |pair, i| for (ACROSS_ANGLES) |across_angle| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const across: Rising = .{ .angle = across_angle, .bend = 0, .reach = 1, .east = !pair.low.east };
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        if (try inOrder(pair.low, pair.high, across, frame, tol.zone)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("pair {d} {any} {any}\n", .{ i, across, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: two curves leaving it one way and one the opposite way that passes from side to side of their lines are in their one order, never refused and never turned round (find ls)" {
    // The order rests on the two alone: a side told between them and the one across is held
    // to nothing
    const Triple = struct { across: Rising, low: Rising, high: Rising };
    const triples = [_]Triple{
        // The review's two that were refused `at_tolerance`, one pair's side told far under the zone
        .{
            .across = .{ .angle = 1.3211936892654165e-05, .bend = -0.029087789956773337, .reach = 0.017287276136160427, .east = true },
            .low = .{ .angle = 0, .bend = 0.0928188192814108, .reach = 0.025374875815871317, .east = false },
            .high = .{ .angle = 0, .bend = 0.30769988623065136, .reach = 0.028697173165340074, .east = false },
        },
        .{
            .across = .{ .angle = 0.001448574045654847, .bend = 0, .reach = 0.026896850039997346, .east = true },
            .low = .{ .angle = 0, .bend = -2.120506458422529, .reach = 0.008609522917082267, .east = false },
            .high = .{ .angle = 0, .bend = -0.7188089597338375, .reach = 0.0197244483065549, .east = false },
        },
        // The one falsely ordered, the two pairs across told at samples at other distances
        .{
            .across = .{ .angle = 0.171375581573197, .bend = -269.09224454844923, .reach = 0.002226915151166008, .east = true },
            .low = .{ .angle = -0.08781656122412408, .bend = 74.83509646801036, .reach = 0.0006455073205625942, .east = false },
            .high = .{ .angle = -0.04209480024924605, .bend = 0, .reach = 0.0050583572153512545, .east = false },
        },
    };
    var failed: usize = 0;
    for (triples, 0..) |triple, i| for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
        if (inOrder(triple.low, triple.high, triple.across, frame, tol.zone) catch false) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("triple {d} {any}\n", .{ i, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: a square corner's two sides and an arc leaving between or beside them, bending through the right angle, are in one order in every frame, never refused (find ls)" {
    // An offset's square join leaves its sides a right angle apart to rounding, and the
    // arc beside one is told from the other at another distance, its angle under a right
    // angle at the one and over it at the other: parted at the right angle, the vertex was
    // refused in some frames
    var failed: usize = 0;
    for (SQUARE_SIDES) |side| for (SQUARE_LEANS) |lean| for (SQUARE_BENDS) |bend| for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| for (0..2) |first| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
        const v = frame.place(.{ 0, 0 });
        // A level side, the other square to it, and between the two, or past the other,
        // the arc and a line across the corner
        const level: Rising = .{ .angle = 0, .bend = 0, .reach = side[0] * tol.zone, .east = true };
        const square: Rising = .{ .angle = std.math.pi / 2.0, .bend = 0, .reach = side[1] * tol.zone, .east = true };
        const arc: Rising = .{ .angle = std.math.pi / 2.0 + lean, .bend = bend / tol.zone, .reach = SQUARE_ARC * tol.zone, .east = true };
        const slant: Rising = .{ .angle = std.math.pi / 4.0, .bend = 0, .reach = side[1] * tol.zone, .east = true };
        // Beside the square side's end, or, the side longer, at its own, by which it stands
        const shared = @min(square.reach, arc.reach);
        const beside = arc.angleAt(shared) - square.angle;
        if (@abs(beside) * shared < 1.5 * tol.zone or beside * lean < 0) continue;
        const given = [_]overlay.Leaving{ level.leaving(frame, tol.zone), slant.leaving(frame, tol.zone), square.leaving(frame, tol.zone), arc.leaving(frame, tol.zone) };
        const want = if (beside > 0) [_]usize{ 0, 1, 2, 3 } else [_]usize{ 0, 1, 3, 2 };
        // Given in two orders, the second from the other end
        var ls: [4]overlay.Leaving = undefined;
        for (0..4) |i| ls[i] = given[if (first == 0) i else 3 - i];
        var order: [4]u32 = undefined;
        overlay.sortAbout(testing.allocator, v, &ls, &order) catch {
            failed += 1;
            continue;
        };
        var got: [4]usize = undefined;
        for (order, &got) |o, *g| g.* = if (first == 0) o else 3 - o;
        if (mirrored) std.mem.reverse(usize, &got);
        std.mem.rotate(usize, &got, std.mem.indexOfScalar(usize, &got, 0).?);
        if (!std.mem.eql(usize, &got, &want)) failed += 1;
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: two pieces about a zone long and an arc past a half turn, on one side of the first piece both and opposite each other at their first samples, are in their one order, from every curve (find ls)" {
    // Told on the first piece's one side by its end and read opposite each other farther
    // on, each of the two came before the other to the sort, whose own check of that
    // stops a Debug build
    var failed: usize = 0;
    for (NUB_ANGLES) |nub_angle| for (NUB_LENGTHS) |length| for (NUB_ARC_ANGLES) |arc_angle| for (NUB_ARC_RADII) |radius| for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
        const v = frame.place(.{ 0, 0 });
        const zone = tol.zone;
        const level: Rising = .{ .angle = 0, .bend = 0, .reach = NUB_LEVEL * zone, .east = true };
        const nub: Rising = .{ .angle = nub_angle, .bend = 0, .reach = length * zone, .east = true };
        // Leaving at its angle, clockwise about its centre
        const r = radius * zone;
        const c: Vec2 = .{ r * @sin(arc_angle), -r * @cos(arc_angle) };
        const last = arc_angle + std.math.pi / 2.0 - NUB_ARC_SWEEP;
        const end: Vec2 = .{ c[0] + r * @cos(last), c[1] + r * @sin(last) };
        const arc = overlay.leaving(v, frame.place(end), .{ .c = frame.place(c), .r = r, .ccw = mirrored }, zone);
        const given = [_]overlay.Leaving{ level.leaving(frame, zone), arc, nub.leaving(frame, zone) };
        for (0..3) |first| for ([_]usize{ 1, 2 }) |step| {
            const placed = [_]usize{ first, (first + step) % 3, (first + 2 * step) % 3 };
            const ls = [_]overlay.Leaving{ given[placed[0]], given[placed[1]], given[placed[2]] };
            var order: [3]u32 = undefined;
            overlay.sortAbout(testing.allocator, v, &ls, &order) catch {
                failed += 1;
                continue;
            };
            var place: usize = 0;
            while (placed[order[place]] != 0) place += 1;
            if (placed[order[(place + 1) % 3]] != @as(usize, if (mirrored) 2 else 1)) failed += 1;
        };
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: the sort's comparison never puts two curves each before the other, for every combination of readings, and sorts any table of them to an order of all its curves (find ls)" {
    const Reading = overlay.Reading;
    var all: [std.enums.values(overlay.Turn).len * std.enums.values(Reading.Way).len]Reading = undefined;
    for (std.enums.values(overlay.Turn), 0..) |turn, i| for (std.enums.values(Reading.Way), 0..) |way, j| {
        all[i * std.enums.values(Reading.Way).len + j] = .{ .turn = turn, .way = way };
    };
    // Three curves: the reference's readings of the other two, and theirs of each other;
    // and each of the three as the reference
    for (all) |ab| for (all) |ac| for (all) |bc| {
        const self: Reading = .{ .turn = .along_same };
        const readings = [_]Reading{
            self,          ab,            ac,
            ab.reversed(), self,          bc,
            ac.reversed(), bc.reversed(), self,
        };
        for (0..3) |r| {
            const about: overlay.About = .{ .readings = &readings, .n = 3, .r = r };
            for (0..3) |i| for (0..3) |j| {
                try testing.expect(!(about.lessThan(@intCast(i), @intCast(j)) and about.lessThan(@intCast(j), @intCast(i))));
            };
        }
    };
    // Tables that hold no order at all: the sort ends, and loses no curve
    var prng = std.Random.DefaultPrng.init(1);
    const random = prng.random();
    var readings: [TABLE_CURVES * TABLE_CURVES]Reading = undefined;
    for (0..TABLES) |_| {
        const n = random.intRangeAtMost(usize, 3, TABLE_CURVES);
        for (0..n) |i| {
            readings[i * n + i] = .{ .turn = .along_same };
            for (i + 1..n) |j| {
                const reading = all[random.uintLessThan(usize, all.len)];
                readings[i * n + j] = reading;
                readings[j * n + i] = reading.reversed();
            }
        }
        const about: overlay.About = .{ .readings = readings[0 .. n * n], .n = n, .r = random.uintLessThan(usize, n) };
        var order: [TABLE_CURVES]u32 = undefined;
        for (order[0..n], 0..) |*o, k| o.* = @intCast(k);
        std.mem.sort(u32, order[0..n], about, overlay.About.lessThan);
        var seen: [TABLE_CURVES]bool = @splat(false);
        for (order[0..n]) |o| seen[o] = true;
        try testing.expect(std.mem.allEqual(bool, seen[0..n], true));
    }
}

/// The sheet between `west` and `east`, two curves leaving (0, 0), and y = `height`, over
/// them or, where it is less than 0, under them; placed by `frame`.
fn sheetTo(height: f64, west: Rising, east: Rising, frame: Frame, diag: *Diagnostics) !Body {
    // Its material on the left: over the vertex by the east curve first
    const first, const last = if (height > 0) .{ east, west } else .{ west, east };
    const v = frame.place(.{ 0, 0 });
    const a = frame.place(first.end());
    const b = frame.place(.{ first.end()[0], height });
    const c = frame.place(.{ last.end()[0], height });
    const d = frame.place(last.end());
    const outline = [_]primitives.OutlineEdge{
        .{ .a = v, .b = a, .arc = first.arc(false, frame) },
        .{ .a = a, .b = b },
        .{ .a = b, .b = c },
        .{ .a = c, .b = d },
        .{ .a = d, .b = v, .arc = last.arc(true, frame) },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&outline}, diag);
}

test "sketch booleans: two sheets on one side, their other curves leaving its end one way, the shorter under a hundred zones, keep both operands in every turn, mirror and order (find ls)" {
    talloc.begin();
    defer talloc.end();
    const Triple = struct { east: Rising, short: Rising, long: Rising };
    const triples = [_]Triple{
        // The review's two: a union came back empty
        .{
            .east = .{ .angle = 8.983905106956604e-2, .bend = -1.647503071489589e2, .reach = 7.149e-4, .east = true },
            .short = .{ .angle = 0, .bend = -2.4608272522676364e2, .reach = 5.4646e-4, .east = false },
            .long = .{ .angle = -1.810336283376813e-1, .bend = 3.323618310450903e2, .reach = 1.6557e-3, .east = false },
        },
        .{
            .east = .{ .angle = 5.22806583318568e-3, .bend = 0, .reach = 2.422973020059664e-3, .east = true },
            .short = .{ .angle = -9.200778173685009e-2, .bend = 0, .reach = 5.93671205590321e-4, .east = false },
            .long = .{ .angle = -2.2660894876998774e-1, .bend = 3.11539029853786e2, .reach = 2.11723e-3, .east = false },
        },
        // The second with the shorter bending, and with the longer farther beside it
        .{
            .east = .{ .angle = 5.22806583318568e-3, .bend = 0, .reach = 2.422973020059664e-3, .east = true },
            .short = .{ .angle = -9.2e-2, .bend = 60, .reach = 7e-4, .east = false },
            .long = .{ .angle = -2.3e-1, .bend = 3.4e2, .reach = 2.1e-3, .east = false },
        },
        .{
            .east = .{ .angle = 5.22806583318568e-3, .bend = 0, .reach = 2.422973020059664e-3, .east = true },
            .short = .{ .angle = 0.1, .bend = 0, .reach = 5e-4, .east = false },
            .long = .{ .angle = -0.1, .bend = 4.5e2, .reach = 2e-3, .east = false },
        },
    };
    var failed: usize = 0;
    var made_count: usize = 0;
    for (triples, 0..) |triple, which| for ([_]f64{ 1, -1 }) |up| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        // Turned over as well: each curve's height negated
        const east = turnedOver(triple.east, up);
        const short = turnedOver(triple.short, up);
        const long = turnedOver(triple.long, up);
        const x = -short.end()[0];
        const short_under = short.under(short.end());
        const long_under = long.under(long.over(x));
        const high = @max(short_under, long_under);
        const east_under = east.under(east.end());
        const east_x = east.end()[0];
        // The second sheet over the vertex like the first, or under it
        for ([_]f64{ HEIGHT, -HEIGHT }) |height| {
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var a = try sheetTo(HEIGHT, long, east, frame, &diag);
            defer a.deinit();
            var b = try sheetTo(height, short, east, frame, &diag);
            defer b.deinit();
            const area_a = HEIGHT * (east_x - long.end()[0]) - long.under(long.end()) - east_under;
            const over = HEIGHT * (east_x + x) - short_under - east_under;
            const area_b = if (height > 0) over else 2 * HEIGHT * (east_x + x) - over;
            const both = if (height > 0) HEIGHT * (east_x + x) - high - east_under else high - long_under;
            const cases = [_]struct { op: boolean.Op, a: *const Body, b: *const Body, want: f64 }{
                .{ .op = .@"union", .a = &a, .b = &b, .want = area_a + area_b - both },
                .{ .op = .@"union", .a = &b, .b = &a, .want = area_a + area_b - both },
                .{ .op = .difference, .a = &a, .b = &b, .want = area_a - both },
                .{ .op = .difference, .a = &b, .b = &a, .want = area_b - both },
                .{ .op = .intersection, .a = &a, .b = &b, .want = both },
            };
            for (cases) |case| {
                var made = boolean.boolean(talloc.allocator(), &.{ case.a, case.b }, case.op, .{}, &diag) catch |e| {
                    if (e == error.OutOfMemory) return e;
                    // The two curves' ends nearer than the least feature
                    if (diag.first().?.code != .below_feature_size) {
                        failed += 1;
                        std.debug.print("{d} up {d} {s} height {d} {any}: {s} {s}\n", .{ which, up, @tagName(case.op), height, frame, @errorName(e), @tagName(diag.first().?.code) });
                    }
                    diag.clear();
                    continue;
                };
                defer made.deinit();
                made_count += 1;
                const got = if (made.isEmpty()) 0 else try areaOf(&made);
                var report = try check.run(talloc.allocator(), &made, .global);
                defer report.deinit(talloc.allocator());
                // Curves within the zone of each other are one: the zone along the sheets
                const slack = tol.zone * (east.reach + short.reach + long.reach);
                if (!report.ok() or @abs(got - case.want) > slack) {
                    failed += 1;
                    std.debug.print("{d} up {d} {s} height {d} {any}: {e} for {e}\n", .{ which, up, @tagName(case.op), height, frame, got, case.want });
                }
            }
        }
    };
    try testing.expectEqual(0, failed);
    // All but the first triple's, refused `below_feature_size` in every frame alike
    try testing.expectEqual((triples.len - 1) * 2 * 2 * TURNS * 2 * 5, made_count);
}

test "order about a vertex: three curves a zone or two long leaving it well apart have their sides however short they are, in one order in every frame (find ls)" {
    // The nearer end of two stands under the zone off the other's line where they are over
    // a right angle apart: read as opposite for that, the three were each opposite the
    // others, no order, and an offset that has one was refused
    var failed: usize = 0;
    for (SHORT_STARS) |star| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| for (0..3) |first| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        var ls: [3]overlay.Leaving = undefined;
        for (0..3) |i| {
            const curve: Rising = .{ .angle = star[(first + i) % 3][0], .bend = 0, .reach = star[(first + i) % 3][1] * tol.zone, .east = true };
            ls[i] = curve.leaving(frame, tol.zone);
        }
        var order: [3]u32 = undefined;
        overlay.sortAbout(testing.allocator, frame.place(.{ 0, 0 }), &ls, &order) catch {
            failed += 1;
            continue;
        };
        const next: u32 = if (mirrored) 2 else 1;
        const at = std.mem.indexOfScalar(u32, &order, 0).?;
        if (order[(at + 1) % 3] != next) failed += 1;
    };
    try testing.expectEqual(0, failed);
}

test "offset: a triangle with a corner nicked by an arc a few zones long, grown or shrunk by far more, keeps its band in every turn, mirror and join (find ls)" {
    // The nick's sweep and joins leave pieces under a hundred zones long beside arcs and
    // lines as long as the sides; one pair turned round and the whole band was lost, or the
    // sheet's own area kept
    talloc.begin();
    defer talloc.end();
    const half = vec.scale2(vec.sub2(NICK_TO, NICK_FROM), 0.5);
    const apart = vec.length2(half);
    var failed: usize = 0;
    for (NICK_SWEEPS) |sweep| for (NICK_GROWTHS) |growth| for ([_]offset.Join{ .round, .miter, .bevel, .square }) |join| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        // The arc turns clockwise, into the triangle, about a centre outside it
        const r = apart / @sin(sweep / 2);
        const out = vec.scale2(.{ half[1], -half[0] }, r * @cos(sweep / 2) / apart);
        const c = vec.add2(vec.add2(NICK_FROM, half), out);
        const points = [_]Vec2{ NICK_FROM, NICK_TO, NICK_RIGHT, NICK_TOP };
        var outline: [4]primitives.OutlineEdge = undefined;
        for (&outline, 0..) |*e, i| e.* = .{ .a = frame.place(points[i]), .b = frame.place(points[(i + 1) % 4]) };
        outline[0].arc = .{ .c = frame.place(c), .r = r, .ccw = frame.mirrored };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&outline}, &diag);
        defer sheet.deinit();
        var grown = offset.offset(talloc.allocator(), &sheet, growth, join, 1e15, .{}, &diag) catch |e| {
            failed += 1;
            std.debug.print("sweep {d} grown {e} {t} {any}: {s}\n", .{ sweep, growth, join, frame, @errorName(e) });
            continue;
        };
        defer grown.deinit();
        var perimeter: f64 = 0;
        for (points, 0..) |p, i| perimeter += vec.distance2(p, points[(i + 1) % 4]);
        // The corners' shares are of the order of the growth squared, the nick's less
        const want = growth * perimeter;
        const got = try areaOf(&grown) - try areaOf(&sheet);
        if (@abs(got - want) > 0.01 * @abs(want)) {
            failed += 1;
            std.debug.print("sweep {d} grown {e} {t} {any}: the band {d} for {d}\n", .{ sweep, growth, join, frame, got, want });
        }
    };
    try testing.expectEqual(0, failed);
}

/// `c`, or where `up` is less than 0 the same curve turned over the x axis.
fn turnedOver(c: Rising, up: f64) Rising {
    var out = c;
    out.angle *= up;
    out.bend *= up;
    return out;
}
