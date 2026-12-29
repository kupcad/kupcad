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
/// By how much a star's tight arcs are turned and their radii scaled (find lz).
const TIGHT_NUDGES = [_]f64{ -0.05, 0, 0.05 };
const TIGHT_SCALES = [_]f64{ 0.9, 1, 1.1 };
/// The most a ring's side turns about its star's vertex, in radians.
const RING_STEP: f64 = 1;
/// A loop's radius in zones and its sweep, and the length in zones of the lines beside it
/// and across.
const LOOP_RADIUS: f64 = 1.05;
const LOOP_SWEEP: f64 = 4.2;
const LOOP_LINE: f64 = 60;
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

/// A curve leaving (0, 0) any way: its angle there and its radius, to the left where more
/// than 0 (a line at 0); its sweep, or a line's length; and how far outside its circle the
/// vertex and its end are.
const Spoke = struct {
    angle: f64,
    radius: f64 = 0,
    along: f64,
    off: f64 = 0,
    end_off: f64 = 0,

    fn centre(self: Spoke) Vec2 {
        const out = @abs(self.radius) + self.off;
        const a = self.angle + std.math.copysign(@as(f64, std.math.pi / 2.0), self.radius);
        return .{ out * @cos(a), out * @sin(a) };
    }

    fn end(self: Spoke) Vec2 {
        if (self.radius == 0) return .{ self.along * @cos(self.angle), self.along * @sin(self.angle) };
        const side = std.math.copysign(@as(f64, 1), self.radius);
        const a = self.angle + side * (self.along - std.math.pi / 2.0);
        const out = @abs(self.radius) + self.end_off;
        const c = self.centre();
        return .{ c[0] + out * @cos(a), c[1] + out * @sin(a) };
    }

    fn arc(self: Spoke, back: bool, frame: Frame) ?overlay.Arc {
        if (self.radius == 0) return null;
        return .{ .c = frame.place(self.centre()), .r = @abs(self.radius), .ccw = ((self.radius > 0) != back) != frame.mirrored };
    }

    fn leaving(self: Spoke, frame: Frame) overlay.Leaving {
        return overlay.leaving(frame.place(.{ 0, 0 }), frame.place(self.end()), self.arc(false, frame), tol.zone);
    }

    /// Twice the area between it and its chord, over 0 where it turns left.
    fn twiceSegment(self: Spoke) f64 {
        if (self.radius == 0) return 0;
        return std.math.copysign(self.radius * self.radius * (self.along - @sin(self.along)), self.radius);
    }
};

/// Three curves counter-clockwise about a vertex, and the angles their ends are joined to
/// a ring of `ring` about it at.
const Star = struct { spokes: [3]Spoke, exits: [3]f64, ring: f64 };

/// Find lz's stars, a tight arc in each: the two of its report, whose unions came back
/// empty (the first is its case A), and four of its oracle whose unions did too.
const TIGHT_STARS = [_]Star{
    .{
        .spokes = .{
            .{ .angle = 4.269948886445514e-2, .radius = -2.9083764167725604e-4, .along = 4.760900587003344, .off = -9.193248596460737e-6, .end_off = 8.692110057614534e-6 },
            .{ .angle = 1.5452822072040995, .along = 3.1400158887843734e-4 },
            .{ .angle = 3.1706982621796738, .radius = -2.8931152861876916e-5, .along = 1.249593785758283, .end_off = 1.9247674124626796e-6 },
        },
        .exits = .{ -2.37004444101202, 1.5452822072040995, 2.5905123397866383 },
        .ring = 1.125600635551375e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 5.17707733210242e-2, .radius = 2.3142715256721256e-4, .along = 5.288647244458375, .end_off = -8.154082609358012e-7 },
            .{ .angle = 3.678042557244489, .radius = 1.0645510913886745e-4, .along = 1.895664470537551, .off = 8.548509286823368e-6, .end_off = 6.107209494331604e-6 },
            .{ .angle = 5.1260503396268335, .along = 1.0931962492299602e-4 },
        },
        .exits = .{ 4.536113744080607, -1.6496038310170895, -1.157134967552753 },
        .ring = 1.092570861026885e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 1.2318329152536556, .radius = 1.9222618531891685e-4, .along = 4.516716777035172, .end_off = 2.7622172198058285e-6 },
            .{ .angle = 4.467469288467488, .radius = -1.5919184710207532e-4, .along = 1.3955629260136098, .off = -8.822529351082837e-7, .end_off = 8.981681943592713e-6 },
            .{ .angle = 5.097891400719599, .radius = -4.428694186009422e-4, .along = 2.2548712168676093, .end_off = 9.157638274760255e-6 },
        },
        .exits = .{ -2.7871356675499843, -2.477481354276378, -2.3078698906848474 },
        .ring = 1.3720103116247915e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 3.6220873025355047, .radius = 2.5341133105478666e-4, .along = 9.368740789901843e-1, .off = -8.507713409091937e-6, .end_off = -2.4663703421975425e-6 },
            .{ .angle = 4.679060749593483, .along = 1.0240068511632411e-4 },
            .{ .angle = 5.9532190291078955, .radius = 3.5422933760344906e-4, .along = 4.593589149897706, .off = -8.164046748237873e-6, .end_off = 6.817090271559413e-6 },
        },
        .exits = .{ -2.2167350043680836, -1.6041245575861036, 1.9856340027049464 },
        .ring = 1.2975526435868972e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 1.16895659948702, .along = 3.771399814328924e-5 },
            .{ .angle = 2.1704112295162767, .radius = -2.422578303526267e-4, .along = 5.500198322599046 },
            .{ .angle = 3.222781007141972, .along = 4.0260298494337535e-5 },
        },
        .exits = .{ 5.271374145040417, 5.396267218422189, -3.060404300037615 },
        .ring = 1.2034965774962065e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 2.3575806985978787, .radius = 2.168305788020846e-4, .along = 3.593011433750535, .off = -6.442113388407447e-6 },
            .{ .angle = 3.122967857643477, .along = 4.5092441702656596e-5 },
            .{ .angle = 5.517022861001875, .radius = 33.935345990178384, .along = 3.1582549254275874e-4, .end_off = 1.5695545004730979e-6 },
        },
        .exits = .{ -2.1256363931558893, 5.21809134721377, -0.7661509792308931 },
        .ring = 5.287058944782808e-2,
    },
};

/// Find mf's stars, two pieces of one welded circle in each, whose unions of the first two
/// sheets came back empty: three of its reviews' oracle, which had them right in some frames.
const ONE_CIRCLE_STARS = [_]Star{
    .{
        .spokes = .{
            .{ .angle = 3.444392605454866, .radius = -2.6270775938098324e-5, .along = 4.506055730557649, .off = 9.8e-6, .end_off = 9.38717648235675e-6 },
            .{ .angle = 6.633422265076749e-1, .radius = -1.6214682425577898e-5, .along = 5.55887759612165, .off = 1.2607852266000875e-6, .end_off = 3.523880147668277e-6 },
            .{ .angle = 4.9326234717017486e-1, .radius = -2.462809653112732e-5, .along = 3.2779145472184616, .off = -2.9534661642629015e-6, .end_off = 9.417326706438592e-6 },
        },
        .exits = .{ 1.1960401109808008, 2.7525736403268946, -1.1608501263002633 },
        .ring = 1.0220674517880026e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 1.6460593790520224, .radius = 1.7986252381793843e-5, .along = 3.4722595009657775, .off = -8.292973800858076e-6, .end_off = 9.536964194510776e-6 },
            .{ .angle = 2.443382492223061, .radius = 1.3598891298374715e-5, .along = 2.7970152372375097, .off = -2.263138944082269e-6, .end_off = 9.606730389561341e-6 },
            .{ .angle = 1.6915815584200822e-1, .radius = -1.5255953138317416e-5, .along = 3.3482458033165914, .off = -7.547704297135477e-6, .end_off = 1.795292776079658e-6 },
        },
        .exits = .{ -2.821227003338693, -2.5010225688464014, -1.544074437077049 },
        .ring = 1.0151084520007068e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 9.46146983533171, .radius = -1.0464269073407188e-5, .along = 2.7307956512049776, .off = -7.3203923937314274e-6, .end_off = 8.543416420896217e-6 },
            .{ .angle = 4.270393426837649, .radius = -1.7867104076097655e-5, .along = 3.6245401907816537, .off = -8.077730806806114e-6, .end_off = 4.964171692766619e-6 },
            .{ .angle = 5.4437014339538505, .radius = 1.8957119854579103e-5, .along = 3.8203782814373057, .off = -6.1003088537964885e-6, .end_off = 8.286905388494508e-6 },
        },
        .exits = .{ 1.9609941007646665, 2.3599759756547494, 1.1967014966597058 },
        .ring = 1.0159239806778464e-2,
    },
};

/// Loops under a zone in radius, all of each within the zone of the vertex but its end, welded
/// past it, between two lines: unions and a difference of the first two sheets came back empty.
const LOOP_AT_VERTEX_STARS = [_]Star{
    .{
        .spokes = .{
            .{ .angle = -3.163464420986165, .along = 6e-4 },
            .{ .angle = 7.839317015516325e-1, .radius = 6.7429051760858345e-6, .along = 5.670585550825706, .off = -5.438014669761492e-6, .end_off = 9.422038626472662e-6 },
            .{ .angle = 1.3585619343508915e-1, .along = 8e-4 },
        },
        .exits = .{ -3.163464420986165, -1.4491215096939793, 1.3585619343508915e-1 },
        .ring = 1e-2,
    },
    .{
        .spokes = .{
            .{ .angle = 4.4648752062129254e-1, .along = 6e-4 },
            .{ .angle = 4.229045657604796, .radius = 7.4738616386480815e-6, .along = 5.455222261973695, .off = -5.888827194750658e-6, .end_off = 6.741558953843181e-6 },
            .{ .angle = 3.063277995671892, .along = 8e-4 },
        },
        .exits = .{ 4.4648752062129254e-1, 1.7416931732778946, 3.063277995671892 },
        .ring = 1e-2,
    },
};

/// Whether `sortAbout` puts `spokes` in the order they are listed in, given in every order,
/// in `frame`.
fn listedOrder(spokes: [3]Spoke, frame: Frame) bool {
    for (0..3) |first| for ([_]usize{ 1, 2 }) |step| {
        const at = [_]usize{ first, (first + step) % 3, (first + 2 * step) % 3 };
        var ls: [3]overlay.Leaving = undefined;
        for (&ls, at) |*l, i| l.* = spokes[i].leaving(frame);
        var order: [3]u32 = undefined;
        overlay.sortAbout(testing.allocator, frame.place(.{ 0, 0 }), &ls, &order) catch return false;
        var place: usize = 0;
        while (at[order[place]] != 0) place += 1;
        if (at[order[(place + 1) % 3]] != @as(usize, if (frame.mirrored) 2 else 1)) return false;
    };
    return true;
}

test "order about a vertex: a tight arc, turned a quarter turn within a hundred zones, is in its one order with two others well apart, whichever is given first, in every frame (find lz)" {
    // Each pair read as far along as both went, up to a hundred zones, an arc had bent
    // through the straight line by then: two orders held every reading, and which was taken
    // went by the curve given first
    const stars = [_][3]Spoke{
        // Case B
        .{
            .{ .angle = 0.19615375409125013, .radius = -3.6607793177976676e-4, .along = 5.134651108893682, .end_off = -3.152931318595442e-6 },
            .{ .angle = 3.132062154064092, .radius = 8.647004891087696e-2, .along = 1.2758377321127312e-2, .end_off = -2.1291840909157946e-6 },
            .{ .angle = -7.612162404127653e-1, .along = 5.6646591616027916e-5 },
        },
        TIGHT_STARS[0].spokes,
        TIGHT_STARS[1].spokes,
        TIGHT_STARS[2].spokes,
        TIGHT_STARS[3].spokes,
        TIGHT_STARS[4].spokes,
        TIGHT_STARS[5].spokes,
    };
    var failed: usize = 0;
    for (stars, 0..) |star, which| for (TIGHT_NUDGES) |nudge| for (TIGHT_SCALES) |scale| for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
        var spokes = star;
        for (&spokes) |*s| if (s.radius != 0 and @abs(s.radius) < 100 * tol.zone) {
            s.angle += nudge;
            s.radius *= scale;
        };
        if (listedOrder(spokes, frame)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("star {d} nudge {d} scale {d} {any}\n", .{ which, nudge, scale, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: arcs a few zones in radius, their vertex off their circles by up to the zone, are in their one order, whichever is given first, in every frame (find lz)" {
    // Read no farther along than a quarter of either arc's radius, a pair still went by
    // its own distance, where within a few zones the vertex's place off the circles turned
    // it as far as its bend does
    const stars = [_][3]Spoke{
        .{
            .{ .angle = 8.595109173894905, .radius = -1.634105702873848e-5, .along = 1.2991686031105145, .off = 1.1278971962897859e-7, .end_off = -6.076894775548034e-6 },
            .{ .angle = 8.76519898802861, .radius = -3.119741225268515e-5, .along = 5.5082581268315955 },
            .{ .angle = 5.297288377397462, .radius = -9.130379629421736e-4, .along = 4.149023775223828, .off = 5.361282907474436e-6, .end_off = 1.8643387111812896e-7 },
        },
        .{
            .{ .angle = 3.6731660228121608, .radius = -8.132515535275503e-6, .along = 4.115244903268964, .off = -2.561559327335452e-6 },
            .{ .angle = 3.7586315370062677, .radius = -1.9526043296491022e-5, .along = 2.681804566542706, .off = -1.9991699837427318e-6, .end_off = -4.000307673085889e-6 },
            .{ .angle = 6.832062366802282, .radius = -5.959503807129231e-4, .along = 4.1388850742327685, .off = 7.0564430134630144e-6, .end_off = 7.004032784463701e-6 },
        },
        .{
            .{ .angle = 6.283665844545619, .radius = 1.3536851959905937e-5, .along = 4.696641007227257, .off = 3.6602443319030863e-6 },
            .{ .angle = 3.3314187040030485, .radius = -5.227866772415837e-5, .along = 4.671794484087699, .off = -1.652408325558274e-6 },
            .{ .angle = 6.0670113722990235, .radius = 1.1264933275432203e-3, .along = 2.7435905077523315, .end_off = 5.675767814504544e-6 },
        },
        .{
            .{ .angle = 8.649930526926049, .radius = -2.496013659841438e-5, .along = 4.16714109379395, .off = 1.2684227478963593e-6 },
            .{ .angle = 5.619608463373339, .radius = 1.336963026669045e-4, .along = 3.034119760074672, .off = -9.238109923680117e-6 },
            .{ .angle = 5.843893886173879, .along = 1.4318957993656041e-5 },
        },
        // Two 22 degrees apart 1.1 zones along, as far as the line goes, and 153 at 2.2
        .{
            .{ .angle = 2.1851464526963778, .along = 1.1e-5 },
            .{ .angle = 3.753794843657017, .radius = -1.4935739442351429e-5, .along = 4.53483527877018, .off = -8.077289059584078e-6, .end_off = -2.2372928576168966e-6 },
            .{ .angle = -8.84899245764002e-1, .radius = -5.560086252502097e-5, .along = 4.418887506353437, .off = 8.082802355511971e-6, .end_off = -6.821439803872304e-6 },
        },
        // The loop's far side outside the smaller arc's circle, past where that comes back
        .{
            .{ .angle = 1.7884835766316498, .along = 6.560327069594825e-1 },
            .{ .angle = 2.3790604360937695, .radius = 1.0954946717560355e-5, .along = 2.7478508716610843, .off = 7.81226604655114e-7, .end_off = 6.050341960848445e-6 },
            .{ .angle = 3.4230762903964504, .radius = 1.3989803675414773e-5, .along = 5.405270313927973, .off = -3.1117972066000956e-6 },
        },
        // Two long ones, one read as its chord, across each other as far as the line goes
        .{
            .{ .angle = -2.283330946973077e-2, .along = 1.2257253745487958e-5 },
            .{ .angle = 1.57710356491953, .radius = 25.24048947924654, .along = 3.5489786886950137e-4, .off = -9.098791029646663e-6 },
            .{ .angle = 1.5659726311125748, .radius = 2.4016572616607882e-4, .along = 1.5176258090783752, .off = -8.88776241507795e-6, .end_off = 3.452319556036934e-6 },
        },
    };
    try testing.expectEqual(0, listedWrong(&stars));
}

test "order about a vertex: two arcs leaving it one way and bending apart past a half turn from each other are told before they do, on their circles or off them (find lz)" {
    // Two arcs, their angles either side of the x axis, radii in zones and how far off its
    // circle the vertex is, and the length of a line the other way
    const Pair = struct { angle: f64, radius: f64, off: f64, across: f64 };
    const pairs = [_]Pair{
        // 40 degrees apart, and 220 where both have turned a quarter turn
        .{ .angle = std.math.pi / 9.0, .radius = 50, .off = 0, .across = 5 },
        // 44 degrees apart at the line's end, their circles passing the vertex on the sides
        // they bend from, and 197 a radius along
        .{ .angle = 71.8 * std.math.pi / 180.0, .radius = 9, .off = -0.95, .across = 1.2 },
    };
    var failed: usize = 0;
    for (pairs, 0..) |pair, which| for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
        const zone = tol.zone;
        const right: Spoke = .{ .angle = -pair.angle, .radius = -pair.radius * zone, .along = 3.3, .off = pair.off * zone };
        const left: Spoke = .{ .angle = pair.angle, .radius = pair.radius * zone, .along = 3.3, .off = pair.off * zone };
        const across: Spoke = .{ .angle = std.math.pi, .along = pair.across * zone };
        // The two alone too, where nothing else holds the distance they are read at
        const alone = overlay.orderAbout(frame.place(.{ 0, 0 }), right.leaving(frame), left.leaving(frame));
        const told = pair.off != 0 or alone == @as(overlay.Turn, if (mirrored) .cw else .ccw);
        if (told and listedOrder(.{ right, left, across }, frame)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("pair {d} {any}\n", .{ which, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: a loop a zone or two in radius is told by its circle's far side from a line beside it, within the zone of the line or past it (find lz)" {
    var failed: usize = 0;
    // How far left of the line its farthest point is, and which way it turns. Within the
    // zone it leaves on the side it ends on
    const Loop = struct { clear: f64, turn: f64 };
    const loops = [_]Loop{
        .{ .clear = 1.3, .turn = 1 },  .{ .clear = 1.3, .turn = -1 }, .{ .clear = -1.3, .turn = 1 }, .{ .clear = -1.3, .turn = -1 },
        .{ .clear = 0.5, .turn = -1 }, .{ .clear = -0.5, .turn = 1 },
    };
    for (loops) |l| for ([_]f64{ 0, 0.3, -0.3 }) |lean| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const zone = tol.zone;
        // Its farthest point the diameter away, a quarter turn round from its tangent
        const far = std.math.asin(l.clear / (2 * LOOP_RADIUS));
        const loop: Spoke = .{ .angle = far - l.turn * std.math.pi / 2.0, .radius = l.turn * LOOP_RADIUS * zone, .along = LOOP_SWEEP };
        const beside: Spoke = .{ .angle = 0, .along = LOOP_LINE * zone };
        const across: Spoke = .{ .angle = std.math.pi + lean, .along = LOOP_LINE * zone };
        if (listedOrder(if (l.clear > 0) .{ beside, loop, across } else .{ loop, beside, across }, frame)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("{any} lean {d} {any}\n", .{ l, lean, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: two loops a zone or two in radius, the vertex well inside both, are told before either has turned an eighth turn on (find lz)" {
    // Under 45 degrees apart as far as the line goes, and over 225 at twice that: across
    // each other again, the wrong way round
    const zone = tol.zone;
    const stars = [_][3]Spoke{
        .{
            .{ .angle = 0.065916, .radius = -1.48390 * zone, .along = 3.228466, .off = -0.7413 * zone, .end_off = -0.0519 * zone },
            .{ .angle = 1.256378, .radius = 1.52164 * zone, .along = 4.280761, .off = -0.7666 * zone, .end_off = 0.4522 * zone },
            .{ .angle = 4.216968, .along = 1.123186 * zone },
        },
        .{
            .{ .angle = 7.503517, .along = 1.097401 * zone },
            .{ .angle = 3.099389, .radius = -1.70033 * zone, .along = 3.916545, .off = -0.9460 * zone, .end_off = 0.5903 * zone },
            .{ .angle = 4.763746, .radius = 1.39953 * zone, .along = 3.244306, .off = -0.7061 * zone, .end_off = -0.3072 * zone },
        },
        .{
            .{ .angle = 0.197416, .radius = -1.36134 * zone, .along = 4.177022, .off = -0.9093 * zone, .end_off = 0.5588 * zone },
            .{ .angle = 1.538466, .radius = 1.27624 * zone, .along = 3.371123, .off = -0.6893 * zone, .end_off = 0.8269 * zone },
            .{ .angle = 4.009626, .along = 1.083294 * zone },
        },
    };
    try testing.expectEqual(0, listedWrong(&stars));
}

test "order about a vertex: a loop whose far side lies within the zone of an arc read as its chord is told where the chord and the arc's circle say one side, and refused where they do not (find lz)" {
    const zone = tol.zone;
    const told = [_][3]Spoke{
        .{
            .{ .angle = 2.373683, .radius = -1.20295 * zone, .along = 3.204758, .off = -0.5750 * zone, .end_off = 0.3276 * zone },
            .{ .angle = 2.777563, .radius = 1.67316 * zone, .along = 4.550215, .off = -0.5467 * zone, .end_off = 0.6957 * zone },
            .{ .angle = 5.101136, .radius = 1.49818 * zone, .along = 2.650560, .off = -0.5724 * zone, .end_off = 0.4530 * zone },
        },
        .{
            .{ .angle = 6.063571, .radius = 1.48074 * zone, .along = 2.802606, .off = -0.9483 * zone, .end_off = 0.3311 * zone },
            .{ .angle = 3.331391, .radius = -1.20299 * zone, .along = 3.385709, .off = -0.5357 * zone, .end_off = -0.3955 * zone },
            .{ .angle = 4.019373, .radius = 1.57249 * zone, .along = 3.612286, .off = -0.7670 * zone, .end_off = 0.6846 * zone },
        },
        // The loop's far side farther than any point of the arc's circle, its end moved out
        .{
            .{ .angle = 0.537755, .radius = -1.87801 * zone, .along = 4.020600, .off = -0.8198 * zone, .end_off = -0.4393 * zone },
            .{ .angle = 1.569840, .radius = 1.40079 * zone, .along = 3.531395, .off = -0.6280 * zone, .end_off = -0.9574 * zone },
            .{ .angle = 4.628316, .radius = -1.31634 * zone, .along = 2.648373, .off = -0.7839 * zone, .end_off = 0.5442 * zone },
        },
        // The two pieces of one circle, whose far side is on the circle past the shorter's end
        .{
            .{ .angle = -std.math.pi / 2.0, .along = LOOP_LINE * zone },
            .{ .angle = 0, .radius = 1.24 * zone, .along = 3.3, .off = -0.694 * zone },
            .{ .angle = std.math.pi, .radius = -1.24 * zone, .along = 2.4, .off = -0.694 * zone, .end_off = 0.3 * zone },
        },
    };
    try testing.expectEqual(0, listedWrong(&told));
    // The loop's far side between the chord and the circle
    const refused = [_][3]Spoke{
        .{
            .{ .angle = 3.9389599028621713, .radius = -7.013961964493765e-6, .along = 4.644214197736385, .end_off = 9.423242524632958e-6 },
            .{ .angle = 2.3684276377909463, .radius = -5.415388350471574e-5, .along = 1.0861480605087133, .off = -9.644096173133423e-6 },
            .{ .angle = 3.1548274539628927, .radius = -4.709540772092059e-4, .along = 5.353057408073243e-1, .off = -8.107052070940825e-6, .end_off = -3.104792792058114e-6 },
        },
        // Its loop bows 1.04 zones: at a radius of 0.63 zones, 0.94, it is its chord, and told
        .{
            .{ .angle = 4.727577266605267, .radius = 7e-6, .along = 4.1656231007818905, .off = 7.860433941412176e-6, .end_off = 8.311326196021338e-6 },
            .{ .angle = 2.3795282846204033, .along = 6.066959704515442e-4 },
            .{ .angle = 1.5810575359289498e-2, .radius = 3.2797671941001254, .along = 3.3665937394264816e-3, .off = -6.602139096842647e-6, .end_off = -4.315636079435841e-6 },
        },
    };
    for (refused) |star| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        var ls: [3]overlay.Leaving = undefined;
        for (&ls, star) |*l, s| l.* = s.leaving(frame);
        var order: [3]u32 = undefined;
        try testing.expectError(error.AtTolerance, overlay.sortAbout(testing.allocator, frame.place(.{ 0, 0 }), &ls, &order));
    };
}

/// The radii in zones, to the left, of the circle two pieces leave a vertex along: loops,
/// and one along which the shorter piece is read as its chord.
const ONE_CIRCLE_RADII = [_]f64{ 1.6, 20, 2000 };

test "order about a vertex: two pieces of one circle leaving it one way are told by where the shorter turns off the circle, whichever is given first, in every frame (find mf)" {
    // The first two of each listed counter-clockwise, their turns in half turns (or, on the
    // largest circle, in hundredths of a radian) and how far outside the circle their ends
    // are, in zones
    const Piece = struct { turn: f64, out: f64 };
    const told = [_][2]Piece{
        // Both past a half turn: asked by their circle's far side, a point of both
        .{ .{ .turn = 1.1, .out = 1.3 }, .{ .turn = 1.5, .out = 0 } },
        .{ .{ .turn = 1.5, .out = 0 }, .{ .turn = 1.1, .out = -1.3 } },
        // The shorter moved out, farther from the vertex than the longer goes
        .{ .{ .turn = 0.95, .out = 1.5 }, .{ .turn = 1.5, .out = 0 } },
        .{ .{ .turn = 1.5, .out = 0 }, .{ .turn = 0.95, .out = -1.5 } },
        // Both neither past a half turn nor on the circle, on one side of it both
        .{ .{ .turn = 0.6, .out = 1.2 }, .{ .turn = 0.9, .out = 1.9 } },
        .{ .{ .turn = 1.4, .out = -1.5 }, .{ .turn = 1.1, .out = -1.2 } },
        // The longer's end off the circle the other way
        .{ .{ .turn = 1.1, .out = 1.3 }, .{ .turn = 1.5, .out = -1.3 } },
        // At one place round it, on its two sides, or one of them on it
        .{ .{ .turn = 1.2, .out = 1.3 }, .{ .turn = 1.2, .out = -1.3 } },
        .{ .{ .turn = 1.2, .out = 1.3 }, .{ .turn = 1.2, .out = 0 } },
        .{ .{ .turn = 0.8, .out = 0 }, .{ .turn = 0.8, .out = -1.3 } },
    };
    // Nothing tells these apart
    const untold = [_][2]Piece{
        // At one place, on one side
        .{ .{ .turn = 1.2, .out = 1.2 }, .{ .turn = 1.2, .out = 2.4 } },
        // The shorter ends on the longer to the zone, which the cuts would have cut there
        .{ .{ .turn = 1.1, .out = 0.5 }, .{ .turn = 1.5, .out = 1.3 } },
    };
    var failed: usize = 0;
    for (ONE_CIRCLE_RADII) |radius| for (0..told.len + untold.len) |i| for (VERTICES) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored, .at = at };
        const pair = if (i < told.len) told[i] else untold[i - told.len];
        var spokes: [3]Spoke = undefined;
        for (pair, 0..) |piece, n| spokes[n] = .{
            .angle = 0,
            .radius = radius * tol.zone,
            .along = piece.turn * @as(f64, if (radius > 1000) 0.01 else std.math.pi),
            .end_off = piece.out * tol.zone,
        };
        spokes[2] = .{ .angle = -std.math.pi / 2.0, .along = LOOP_LINE * tol.zone };
        if (i < told.len) {
            if (listedOrder(spokes, frame)) continue;
        } else {
            var ls: [3]overlay.Leaving = undefined;
            for (&ls, spokes) |*l, spoke| l.* = spoke.leaving(frame);
            var order: [3]u32 = undefined;
            if (overlay.sortAbout(testing.allocator, frame.place(.{ 0, 0 }), &ls, &order)) |_| {} else |_| continue;
        }
        failed += 1;
        if (failed <= 5) std.debug.print("radius {d} pair {d} {any}\n", .{ radius, i, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: an arc near half a circle, its ends welded inside it, is read on its circle, and a shallow one whose ends are is read as its chord (find mb)" {
    const zone = tol.zone;
    // By half its ends' distance, as though they lay on the circle, the first bows 0.66 zones
    // for 2.32; by the centre's distance to the chord the last bows 1.11 for 0.03
    const Case = struct { arc: Spoke, on_circle: bool };
    const cases = [_]Case{
        .{ .arc = .{ .angle = 0, .radius = 2.5 * zone, .along = 3, .off = -0.8 * zone, .end_off = -0.8 * zone }, .on_circle = true },
        .{ .arc = .{ .angle = 0, .radius = 1.5 * zone, .along = 3.1, .off = -0.9 * zone, .end_off = 0.5 * zone }, .on_circle = true },
        .{ .arc = .{ .angle = 0, .radius = 1.5 * zone, .along = 2, .off = 0.9 * zone, .end_off = 0.9 * zone }, .on_circle = false },
        .{ .arc = .{ .angle = 0, .radius = 10 * zone, .along = 0.15, .off = -0.98 * zone, .end_off = -1.2 * zone }, .on_circle = false },
    };
    for (cases) |case| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const l = case.arc.leaving(.{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored });
        try testing.expectEqual(case.on_circle, l.stored != null);
        // What is read on its circle is read past what the welding moved
        if (case.on_circle) try testing.expect(l.reach > zone);
    };
}

test "order about a vertex: arcs near half a circle, their ends off it, are in their one order with others beside them (find mb)" {
    const zone = tol.zone;
    const stars = [_][3]Spoke{
        // A half circle's end 0.98 zones inside: read as its chord, a turn over straight on
        // from a line it stood 140 degrees from
        .{
            .{ .angle = 1.630018, .radius = 2.01049 * zone, .along = 3.141529, .off = -0.98 * zone, .end_off = -0.0412 * zone },
            .{ .angle = 2.431068, .radius = 1.23458 * zone, .along = 3.141508, .off = -0.7174 * zone, .end_off = 0.98 * zone },
            .{ .angle = 5.418321, .along = 3730.752 * zone },
        },
        .{
            .{ .angle = 3.198082, .radius = 1.39017 * zone, .along = 2.907753 },
            .{ .angle = 3.010442, .radius = -0.96899 * zone, .along = 3.668079, .off = 0.98 * zone },
            .{ .angle = 3.920856, .radius = 3.30959 * zone, .along = 1.990531, .off = -0.98 * zone, .end_off = -0.7142 * zone },
        },
        // The outer of two one way, of 158 degrees, its end moved out past the inner half
        // circle's: that end is beside the half circle, whose own is past the arc's
        .{
            .{ .angle = 4.926952, .along = 1126.4318 * zone },
            .{ .angle = 0.873505, .radius = -1.04222 * zone, .along = 3.141262 },
            .{ .angle = 0.876578, .radius = -1.14365 * zone, .along = 2.760643, .end_off = 0.98 * zone },
        },
        // A shallow piece 1.6 zones long, its ends outside its circle, beside a long arc
        .{
            .{ .angle = 0.850259, .along = 50.422042 * zone },
            .{ .angle = 1.264333, .radius = -102946.56416 * zone, .along = 3.312489, .off = -0.98 * zone, .end_off = -0.3324 * zone },
            .{ .angle = 3.296061, .radius = -130.63865 * zone, .along = 0.011745, .off = 0.4907 * zone, .end_off = 0.9552 * zone },
        },
    };
    try testing.expectEqual(0, listedWrong(&stars));
}

test "order about a vertex: the far side of an arc past a half turn, out of a short line's reach, tells nothing of the side it left the line on (find mb's stars)" {
    const zone = tol.zone;
    // The far sides stand 2,084, 1,014 and 1,611 zones off lines just over a zone long,
    // their feet on them or behind the vertex
    const stars = [_][3]Spoke{
        .{
            .{ .angle = 5.562892, .radius = -1075.49839 * zone, .along = 3.637985, .off = -0.98 * zone, .end_off = -0.98 * zone },
            .{ .angle = 1.031082, .along = 1.100414 * zone },
            .{ .angle = 3.142414, .radius = -0.92809 * zone, .along = 3.176642, .off = 0.3121 * zone, .end_off = 0.98 * zone },
        },
        .{
            .{ .angle = 1.188889, .along = 359.66819 * zone },
            .{ .angle = 2.375136, .radius = -506.38808 * zone, .along = 3.141711, .off = -0.98 * zone, .end_off = 0.7788 * zone },
            .{ .angle = 4.19536, .along = 1.101878 * zone },
        },
        .{
            .{ .angle = 3.646247, .along = 15.34985 * zone },
            .{ .angle = 5.322762, .along = 1.230413 * zone },
            .{ .angle = 0.735995, .radius = 1383.82734 * zone, .along = 5.041451, .off = -0.98 * zone, .end_off = 0.98 * zone },
        },
    };
    try testing.expectEqual(0, listedWrong(&stars));
}

test "order about a vertex: a loop under a zone in radius is read no nearer than the zone, past where its circle passes the vertex (find lz's review)" {
    const zone = tol.zone;
    // From 0.95 zones off, the loop's circle is first met at 0.95 zones, 140 degrees round
    // from the line; a zone along, 127
    const loop: Spoke = .{ .angle = (140.0 / 180.0 - 0.5) * std.math.pi, .radius = 0.9 * zone, .along = 4.5, .off = 0.95 * zone };
    const line: Spoke = .{ .angle = 0, .along = 1.03 * zone };
    for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const v = frame.place(.{ 0, 0 });
        try testing.expectEqual(@as(overlay.Turn, if (mirrored) .cw else .ccw), overlay.orderAbout(v, line.leaving(frame), loop.leaving(frame)));
        try testing.expectEqual(@as(overlay.Turn, if (mirrored) .ccw else .cw), overlay.orderAbout(v, loop.leaving(frame), line.leaving(frame)));
    };
}

test "order about a vertex: two loops leaving it one way are told where they have first turned apart, though still within the zone, not past a half turn from each other (find lz's review)" {
    // Radii and how far inside its circle the vertex is, in zones; the angle between the two
    // in degrees at the distance the third curve ends at. Under an eighth turn apart there,
    // over one at the next distance and within the zone of each other's line, and past a
    // half turn where they part by it
    const Pair = struct { radius: [2]f64, off: [2]f64, apart: f64, across: f64 };
    const pairs = [_]Pair{
        .{ .radius = .{ 1.2578, 1.2714 }, .off = .{ -0.9792, -0.98 }, .apart = 40.91, .across = 1.0031 },
        .{ .radius = .{ 1.079, 1.4958 }, .off = .{ -0.9564, -0.9227 }, .apart = 17.25, .across = 1.1839 },
        .{ .radius = .{ 1.4663, 1.0397 }, .off = .{ -0.8112, -0.8786 }, .apart = 17.2, .across = 1.177 },
    };
    var failed: usize = 0;
    for (pairs, 0..) |pair, which| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        var spokes: [3]Spoke = undefined;
        for (spokes[0..2], pair.radius, pair.off, [2]f64{ -1, 1 }) |*s, radius, off, side| {
            // How far its direction at that distance is round from its tangent
            const round = std.math.asin((pair.across * pair.across + off * (2 * radius + off)) / (2 * pair.across * (radius + off)));
            s.* = .{ .angle = side * (pair.apart * std.math.pi / 360.0 - round), .radius = side * radius * tol.zone, .along = 3.6, .off = off * tol.zone };
        }
        spokes[2] = .{ .angle = std.math.pi, .along = pair.across * tol.zone };
        if (listedOrder(spokes, frame)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("pair {d} {any}\n", .{ which, frame });
    };
    try testing.expectEqual(0, failed);
}

test "order about a vertex: a loop all within the zone of its vertex leaves it as the line to its end, whichever is given first, in every frame (find mf's audit)" {
    var failed: usize = 0;
    for (LOOP_AT_VERTEX_STARS, 0..) |star, which| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const loop = star.spokes[1].leaving(frame);
        // The line, bowing nowhere, from either end
        try testing.expect(loop.stored == null and loop.circle == null);
        const back = overlay.leaving(frame.place(star.spokes[1].end()), frame.place(.{ 0, 0 }), star.spokes[1].arc(true, frame), tol.zone);
        try testing.expect(back.stored == null and back.circle == null);
        if (listedOrder(star.spokes, frame)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("star {d} {any}\n", .{ which, frame });
    };
    try testing.expectEqual(0, failed);
    // Half a zone wider its far side stands past the zone: read on its circle
    var wide = LOOP_AT_VERTEX_STARS[0].spokes[1];
    wide.radius += 0.5 * tol.zone;
    try testing.expect(wide.leaving(.{}).stored != null);
}

/// In how many frames about the origin `sortAbout` does not put `stars` in the order they
/// are listed in.
fn listedWrong(stars: []const [3]Spoke) usize {
    var failed: usize = 0;
    for (stars, 0..) |star, which| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        if (listedOrder(star, frame)) continue;
        failed += 1;
        if (failed <= 5) std.debug.print("star {d} {any}\n", .{ which, frame });
    };
    return failed;
}

/// The sheet between two neighbours of `star`, `at` and the next counter-clockwise, out to
/// its ring, placed by `frame`; its area in `area`.
fn wedge(star: Star, at: usize, frame: Frame, area: *f64, diag: *Diagnostics) !Body {
    const from = star.spokes[at];
    const to = star.spokes[(at + 1) % 3];
    const turn = @mod(star.exits[(at + 1) % 3] - star.exits[at], 2 * std.math.pi);
    const steps: usize = @intFromFloat(@ceil(turn / RING_STEP));
    var points: std.ArrayList(Vec2) = .empty;
    defer points.deinit(talloc.allocator());
    try points.append(talloc.allocator(), from.end());
    for (0..steps + 1) |k| {
        const a = star.exits[at] + turn * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
        try points.append(talloc.allocator(), .{ star.ring * @cos(a), star.ring * @sin(a) });
    }
    try points.append(talloc.allocator(), to.end());
    var outline: std.ArrayList(primitives.OutlineEdge) = .empty;
    defer outline.deinit(talloc.allocator());
    const v = frame.place(.{ 0, 0 });
    try outline.append(talloc.allocator(), .{ .a = v, .b = frame.place(from.end()), .arc = from.arc(false, frame) });
    var twice = from.twiceSegment() - to.twiceSegment();
    for (points.items[0 .. points.items.len - 1], points.items[1..]) |p, q| {
        try outline.append(talloc.allocator(), .{ .a = frame.place(p), .b = frame.place(q) });
        twice += vec.cross2(p, q);
    }
    try outline.append(talloc.allocator(), .{ .a = frame.place(to.end()), .b = v, .arc = to.arc(true, frame) });
    area.* = twice / 2;
    return primitives.outlines(talloc.allocator(), tol, &.{outline.items}, diag);
}

test "sketch booleans: two sheets side by side about a vertex a tight arc leaves keep both operands, in every turn, mirror and order (find lz)" {
    try keepsBoth(&TIGHT_STARS, &.{ 0, 1, 2 }, 0);
}

test "sketch booleans: two sheets side by side about a vertex two pieces of one welded circle leave keep both operands, in every turn, mirror and order (find mf)" {
    // A few frames refuse them, the shapes a zone or two in size
    try keepsBoth(&ONE_CIRCLE_STARS, &.{0}, 18);
}

test "sketch booleans: two sheets side by side about a vertex a loop lies at all round keep both operands, in every turn, mirror and order (find mf's audit)" {
    // The rest `edge_too_short` by the frame, the loop's end hardly past the least feature
    try keepsBoth(&LOOP_AT_VERTEX_STARS, &.{0}, 24);
}

/// A sheet over the chord from (-`half`, 0) to (`half`, 0), a box under it and its top an
/// arc bowing `bow` over it, the arc's two ends moved off its circle by `off`, east first.
const Capped = struct {
    half: f64,
    bow: f64,
    off: [2]f64,

    fn radius(self: Capped) f64 {
        return (self.half * self.half + self.bow * self.bow) / (2 * self.bow);
    }

    /// The area over the chord.
    fn cap(self: Capped) f64 {
        return self.radius() * self.radius() / 2 * curves.segmentTerm(4 * std.math.atan(self.bow / self.half));
    }

    fn sheet(self: Capped, frame: Frame, diag: *Diagnostics) !Body {
        const r = self.radius();
        const c: Vec2 = .{ 0, self.bow - r };
        const out: Vec2 = .{ self.half / r, (r - self.bow) / r };
        const east = frame.place(.{ self.half + self.off[0] * out[0], self.off[0] * out[1] });
        const west = frame.place(.{ -self.half - self.off[1] * out[0], self.off[1] * out[1] });
        const d = frame.place(.{ -self.half, -2 * self.half });
        const e = frame.place(.{ self.half, -2 * self.half });
        return primitives.outlines(talloc.allocator(), tol, &.{&.{
            .{ .a = east, .b = west, .arc = .{ .c = frame.place(c), .r = r, .ccw = !frame.mirrored } },
            .{ .a = west, .b = d },
            .{ .a = d, .b = e },
            .{ .a = e, .b = east },
        }}, diag);
    }
};

test "sketch booleans: two sheets over one chord, their tops' arcs over the least feature apart and their ends off their circles, are two arcs in every turn, mirror and order (find mb)" {
    talloc.begin();
    defer talloc.end();
    // In zones: half the chord, the higher top's bow, how far under it the lower's is, and
    // the ends' places off the two circles
    const Lens = struct { half: f64, bow: f64, apart: f64, high: [2]f64, low: [2]f64 };
    const lenses = [_]Lens{
        // Near half a circle: read as one arc, by half their ends' distance
        .{ .half = 1362.7, .bow = 1361.7, .apart = 2.7942, .high = .{ 0.04, -0.676 }, .low = .{ -0.511, -0.654 } },
        .{ .half = 4340.5, .bow = 4339.4, .apart = 3.4973, .high = .{ -0.534, -0.583 }, .low = .{ -0.062, -0.313 } },
        .{ .half = 8060.9, .bow = 8048.2, .apart = 2.3199, .high = .{ -0.208, -0.465 }, .low = .{ -0.222, -0.082 } },
        .{ .half = 38807, .bow = 38797.5, .apart = 3.2871, .high = .{ 0.234, -0.564 }, .low = .{ -0.64, -0.103 } },
        // Their ends a zone apart along the arcs' own radius, joined by two pieces that bow
        // by nothing: merged into an arc of radius 1e9, and refused
        .{ .half = 64235.2, .bow = 48183.1, .apart = 3.2758, .high = .{ -0.607, -0.683 }, .low = .{ 0.517, 0.399 } },
        .{ .half = 57529.8, .bow = 55300.6, .apart = 3.733, .high = .{ 0.568, -0.657 }, .low = .{ 0.566, 0.512 } },
        .{ .half = 79695.7, .bow = 70930.9, .apart = 2.8881, .high = .{ -0.572, -0.677 }, .low = .{ -0.39, 0.584 } },
        .{ .half = 8350.4, .bow = 8158.9, .apart = 3.3179, .high = .{ -0.581, -0.611 }, .low = .{ -0.134, 0.608 } },
    };
    var failed: usize = 0;
    for (lenses, 0..) |lens, which| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        const zone = tol.zone;
        const high: Capped = .{ .half = lens.half * zone, .bow = lens.bow * zone, .off = .{ lens.high[0] * zone, lens.high[1] * zone } };
        const low: Capped = .{ .half = high.half, .bow = (lens.bow - lens.apart) * zone, .off = .{ lens.low[0] * zone, lens.low[1] * zone } };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var a = try high.sheet(frame, &diag);
        defer a.deinit();
        var b = try low.sheet(frame, &diag);
        defer b.deinit();
        const box = 4 * high.half * high.half;
        const cases = [_]struct { op: boolean.Op, a: *const Body, b: *const Body, want: f64 }{
            .{ .op = .@"union", .a = &a, .b = &b, .want = box + high.cap() },
            .{ .op = .@"union", .a = &b, .b = &a, .want = box + high.cap() },
            .{ .op = .difference, .a = &a, .b = &b, .want = high.cap() - low.cap() },
            .{ .op = .difference, .a = &b, .b = &a, .want = 0 },
            .{ .op = .intersection, .a = &a, .b = &b, .want = box + low.cap() },
        };
        for (cases) |case| {
            var made = boolean.boolean(talloc.allocator(), &.{ case.a, case.b }, case.op, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory) return e;
                // The lens alone may have an edge a zone long at its ends
                if (case.op != .difference or diag.first().?.code != .edge_too_short) {
                    failed += 1;
                    std.debug.print("{d} {s} {any}: {s} {s}\n", .{ which, @tagName(case.op), frame, @errorName(e), @tagName(diag.first().?.code) });
                }
                diag.clear();
                continue;
            };
            defer made.deinit();
            const got = if (made.isEmpty()) 0 else try areaOf(&made);
            var report = try check.run(talloc.allocator(), &made, .global);
            defer report.deinit(talloc.allocator());
            // The ends' move along the arcs and the sides, half the narrowest lens
            const slack = 2 * zone * high.half;
            if (!report.ok() or @abs(got - case.want) > slack) {
                failed += 1;
                std.debug.print("{d} {s} {any}: {e} for {e}\n", .{ which, @tagName(case.op), frame, got, case.want });
            }
        }
    };
    try testing.expectEqual(0, failed);
}

test "sketch booleans: two shallow arcs over one chord merge into an arc wherever the sketch lies, and two that bow by less than their circle rounds into a line (find mb)" {
    // The bows of the two over a chord a hundred zones long, and whether their mean is an arc
    const Case = struct { bows: [2]f64, arc: bool };
    const cases = [_]Case{
        .{ .bows = .{ 1e-9, 2e-9 }, .arc = true },
        .{ .bows = .{ 1e-12, 2e-12 }, .arc = false },
    };
    const half = 50 * tol.zone;
    for (cases) |case| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, -1.1e5 } }) |at| {
        const frame: Frame = .{ .at = at };
        const a = frame.place(.{ half, 0 });
        const b = frame.place(.{ -half, 0 });
        const c = frame.place(.{ 0, -half });
        var o = overlay.Overlay.init(testing.allocator, tol);
        defer o.deinit();
        for (case.bows) |bow| {
            const r = (half * half + bow * bow) / (2 * bow);
            _ = try o.addInput();
            try o.addEdge(.{ .a = a, .b = b, .arc = .{ .c = frame.place(.{ 0, bow - r }), .r = r, .ccw = true } });
            try o.addEdge(.{ .a = b, .b = c });
            try o.addEdge(.{ .a = c, .b = a });
        }
        try o.run();
        try testing.expectEqual(3, o.edges.items.len);
        var arcs: usize = 0;
        for (o.edges.items) |e| arcs += @intFromBool(e.arc != null);
        try testing.expectEqual(@as(usize, @intFromBool(case.arc)), arcs);
    };
}

/// The sheets of each star counter-clockwise from each of its spokes `ats`, and from the
/// next, by every boolean: right in every frame, whichever comes first, and all but
/// `refused_most` made.
fn keepsBoth(stars: []const Star, ats: []const usize, refused_most: usize) !void {
    talloc.begin();
    defer talloc.end();
    var failed: usize = 0;
    var made_count: usize = 0;
    for (stars, 0..) |star, which| for (ats) |at| for ([_]bool{ false, true }) |mirrored| for (0..TURNS) |k| {
        const frame: Frame = .{ .turn = TURN * @as(f64, @floatFromInt(k)), .mirrored = mirrored };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var areas: [2]f64 = undefined;
        var a = try wedge(star, at, frame, &areas[0], &diag);
        defer a.deinit();
        var b = try wedge(star, (at + 1) % 3, frame, &areas[1], &diag);
        defer b.deinit();
        // The zone along the arcs and the ring's lines
        var slack: f64 = 4 * star.ring * tol.zone;
        for (star.spokes) |s| slack += 6 * tol.zone * (if (s.radius == 0) s.along else @abs(s.radius) * s.along);
        const cases = [_]struct { op: boolean.Op, a: *const Body, b: *const Body, want: f64 }{
            .{ .op = .@"union", .a = &a, .b = &b, .want = areas[0] + areas[1] },
            .{ .op = .@"union", .a = &b, .b = &a, .want = areas[0] + areas[1] },
            .{ .op = .difference, .a = &a, .b = &b, .want = areas[0] },
            .{ .op = .difference, .a = &b, .b = &a, .want = areas[1] },
            .{ .op = .intersection, .a = &a, .b = &b, .want = 0 },
        };
        for (cases) |case| {
            var made = boolean.boolean(talloc.allocator(), &.{ case.a, case.b }, case.op, .{}, &diag) catch |e| {
                if (e == error.OutOfMemory) return e;
                if (refused_most == 0) std.debug.print("{d} at {d} {s} {any}: {s}\n", .{ which, at, @tagName(case.op), frame, @errorName(e) });
                diag.clear();
                continue;
            };
            defer made.deinit();
            made_count += 1;
            const got = if (made.isEmpty()) 0 else try areaOf(&made);
            var report = try check.run(talloc.allocator(), &made, .global);
            defer report.deinit(talloc.allocator());
            if (!report.ok() or @abs(got - case.want) > slack) {
                failed += 1;
                std.debug.print("{d} at {d} {s} {any}: {e} for {e}\n", .{ which, at, @tagName(case.op), frame, got, case.want });
            }
        }
    };
    try testing.expectEqual(0, failed);
    try testing.expect(made_count + refused_most >= stars.len * ats.len * 2 * TURNS * 5);
}
