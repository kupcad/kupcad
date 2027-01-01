//! Rules of the overlay that no corpus case tells apart, each asked alone: a scene made so that
//! the answer hangs on that rule, turned, mirrored and moved, judged by the winding of each of its
//! outlines about a point inside every face (`windingAbout`, by angles) and by what was drawn.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const overlay = @import("overlay.zig");
const test_helpers = @import("../test_helpers.zig");
const Overlay = overlay.Overlay;
const InputEdge = overlay.InputEdge;
const Arc = overlay.Arc;
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const Z: f64 = 1e-5;
const PI = std.math.pi;
/// How far inside a face, from the middle of an edge of it, its point is asked: first this many
/// zones, and so many times farther each time while it stays clear of every curve by this much
/// of that, so it passes none. A face too thin for the first is left out.
const INSET: f64 = 2;
const INSET_STEP: f64 = 1.3;
const INSET_CLEAR: f64 = 0.52;
/// The frames a scene is asked in: turned by these, mirrored or not, moved by these. The first
/// four turns keep coordinates exact, and so what lies on one ray from a centre.
const TURNS = [_]Vec2{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 }, .{ 0.8, 0.6 }, .{ -0.28, 0.96 }, .{ 0.5403023058681398, 0.8414709848078965 } };
const EXACT_TURNS: usize = 4;
const SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 128, -1024 } };
/// Of the distances of a segment from a curve: cases, samples of both, and how near the least of
/// the samples' comes to the distance, as a share of the scene.
const APART_CASES: usize = 400;
const APART_SAMPLES: usize = 400;
const APART_CLOSE: f64 = 2e-4;

/// A frame: turned, mirrored in x first, moved.
const Frame = struct {
    turn: Vec2 = .{ 1, 0 },
    mirrored: bool = false,
    shift: Vec2 = .{ 0, 0 },

    fn point(self: Frame, p: Vec2) Vec2 {
        return test_helpers.movedPoint(if (self.mirrored) .{ -p[0], p[1] } else p, self.turn, self.shift);
    }

    fn edge(self: Frame, e: InputEdge) InputEdge {
        var out = e;
        out.a = self.point(e.a);
        out.b = self.point(e.b);
        if (e.arc) |arc| out.arc = .{ .c = self.point(arc.c), .r = arc.r, .ccw = arc.ccw != self.mirrored };
        return out;
    }

    /// Calls `ask` in every frame of the first `turns`.
    fn every(turns: usize, ctx: anytype, comptime ask: anytype) !void {
        for (TURNS[0..turns]) |turn| for ([_]bool{ false, true }) |mirrored| for (SHIFTS) |shift| {
            const frame: Frame = .{ .turn = turn, .mirrored = mirrored, .shift = shift };
            errdefer std.debug.print("frame {any}\n", .{frame});
            try ask(ctx, frame);
        };
    }
};

/// How often the closed outlines of `edges` go round `p`: by the turns of their chords about it,
/// and once more for each arc whose bow over its chord holds it.
fn windingAbout(edges: []const InputEdge, p: Vec2) i32 {
    var turn: f64 = 0;
    for (edges) |e| {
        const a = vec.sub2(e.a, p);
        const b = vec.sub2(e.b, p);
        turn += std.math.atan2(vec.cross2(a, b), vec.dot2(a, b));
        const arc = e.arc orelse continue;
        const way: f64 = if (arc.ccw) 1 else -1;
        const right = -way * vec.cross2(vec.sub2(e.b, e.a), vec.sub2(p, e.a)) > 0;
        if (right and vec.distance2(p, arc.c) < arc.r) turn += way * 2 * PI;
    }
    return @intFromFloat(@round(turn / (2 * PI)));
}

/// How far `p` is from the curves of `edges`, from no nearer than an arc's whole circle is.
fn clearOf(edges: []const InputEdge, p: Vec2) f64 {
    var least = std.math.inf(f64);
    for (edges) |e| {
        least = @min(least, if (e.arc) |arc| @abs(vec.distance2(p, arc.c) - arc.r) else lineDistance(e.a, e.b, p));
    }
    return least;
}

fn lineDistance(a: Vec2, b: Vec2, p: Vec2) f64 {
    const d = vec.sub2(b, a);
    const len2 = vec.dot2(d, d);
    const t = if (len2 > 0) std.math.clamp(vec.dot2(vec.sub2(p, a), d) / len2, 0, 1) else 0;
    return vec.distance2(p, vec.addScaled2(a, d, t));
}

/// A point inside face `f`, clear of every curve given, or null.
fn insideOf(o: *const Overlay, f: overlay.Face, scene: []const []const InputEdge, frame: Frame) ?Vec2 {
    for (o.halvesOf(f.outer)) |half| {
        const a = o.point(o.origin(half));
        const b = o.point(o.target(half));
        var at = vec.scale2(vec.add2(a, b), 0.5);
        var left = vec.perp2(vec.normalized2(vec.sub2(b, a)) orelse continue);
        if (o.arcOf(half)) |arc| {
            const way: f64 = if (arc.ccw) 1 else -1;
            const half_turn = way * overlay.arcSweep(a, b, arc) / 2;
            const d = vec.sub2(a, arc.c);
            const mid: Vec2 = .{ d[0] * @cos(half_turn) - d[1] * @sin(half_turn), d[0] * @sin(half_turn) + d[1] * @cos(half_turn) };
            at = vec.add2(arc.c, mid);
            left = vec.scale2(vec.normalized2(mid).?, -way);
        }
        var inside: ?Vec2 = null;
        var inset = INSET * Z;
        while (true) : (inset *= INSET_STEP) {
            const p = vec.addScaled2(at, left, inset);
            var least = std.math.inf(f64);
            for (scene) |edges| for (edges) |e| {
                least = @min(least, clearOf(&.{frame.edge(e)}, p));
            };
            if (least < INSET_CLEAR * inset) break;
            inside = p;
        }
        if (inside) |p| return p;
    }
    return null;
}

/// What an arrangement is of.
const Counts = struct { vertices: usize, edges: usize, faces: usize };

fn countsOf(o: *const Overlay) !Counts {
    var used = std.AutoHashMap(u32, void).init(talloc.allocator());
    defer used.deinit();
    for (o.edges.items) |e| for ([2]u32{ e.a, e.b }) |v| try used.put(v, {});
    return .{ .vertices = used.count(), .edges = o.edges.items.len, .faces = o.faces.items.len };
}

/// Runs `scene`, its inputs' edges, in `frame`.
fn run(o: *Overlay, scene: []const []const InputEdge, frame: Frame) !void {
    for (scene) |edges| {
        _ = try o.addInput();
        for (edges) |e| try o.addEdge(frame.edge(e));
    }
    try o.run();
}

/// Every face of `scene` in `frame` as often inside each outline as `windingAbout` counts, and as
/// many vertices, edges and faces as `want`, where that is told.
fn expectScene(scene: []const []const InputEdge, frame: Frame, want: ?Counts) !void {
    var o = Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    try run(&o, scene, frame);
    var moved: [32]InputEdge = undefined;
    for (o.faces.items, 0..) |f, k| {
        const p = insideOf(&o, f, scene, frame) orelse continue;
        for (scene, 0..) |edges, input| {
            for (edges, moved[0..edges.len]) |e, *m| m.* = frame.edge(e);
            errdefer std.debug.print("face {d} at {any}, input {d}\n", .{ k, p, input });
            try testing.expectEqual(windingAbout(moved[0..edges.len], p), o.windingOf(@intCast(k), @intCast(input)));
        }
    }
    if (want) |counts| try testing.expectEqual(counts, try countsOf(&o));
}

fn polygon(comptime n: usize, points: [n]Vec2) [n]InputEdge {
    var out: [n]InputEdge = undefined;
    for (&out, 0..) |*e, i| e.* = .{ .a = points[i], .b = points[(i + 1) % n] };
    return out;
}

fn on(c: Vec2, r: f64, angle: f64) Vec2 {
    return .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
}

/// The arc of the circle about `c` from angle `from` on by `turn`, the way of its sign.
fn arcAt(c: Vec2, r: f64, from: f64, turn: f64) InputEdge {
    return .{ .a = on(c, r, from), .b = on(c, r, from + turn), .arc = .{ .c = c, .r = r, .ccw = turn > 0 } };
}

/// A whole circle in two arcs, cut at `from` and opposite it.
fn circle(c: Vec2, r: f64, from: f64) [2]InputEdge {
    const a = on(c, r, from);
    const b: Vec2 = .{ 2 * c[0] - a[0], 2 * c[1] - a[1] };
    const arc: Arc = .{ .c = c, .r = r, .ccw = true };
    return .{ .{ .a = a, .b = b, .arc = arc }, .{ .a = b, .b = a, .arc = arc } };
}

test "overlay: how far a segment lies from a line or an arc is the least distance of any two points of theirs, a segment of no length too" {
    var prng = std.Random.DefaultPrng.init(3);
    const random = prng.random();
    const d = struct {
        fn point(r: std.Random) Vec2 {
            return .{ r.float(f64) * 2 - 1, r.float(f64) * 2 - 1 };
        }
    };
    var crossed: usize = 0;
    for (0..APART_CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        const p = d.point(random);
        const q = if (case % 8 == 0) p else d.point(random);
        const turn = (random.float(f64) * 2 - 1) * 2 * PI;
        const e: InputEdge = if (case % 3 == 0) .{ .a = d.point(random), .b = d.point(random) } else arcAt(d.point(random), 0.2 + random.float(f64), random.float(f64) * 2 * PI, turn);
        var least = std.math.inf(f64);
        for (0..APART_SAMPLES + 1) |i| {
            const t = @as(f64, @floatFromInt(i)) / APART_SAMPLES;
            const x = if (e.arc) |arc| on(arc.c, arc.r, std.math.atan2(e.a[1] - arc.c[1], e.a[0] - arc.c[0]) + turn * t) else vec.lerp2(e.a, e.b, t);
            least = @min(least, lineDistance(p, q, x));
        }
        const got = overlay.apartFrom(.{ e.a, e.b }, e.arc, p, q);
        // No farther than any two points, and as near as the samples lie to one another
        const step = (if (e.arc) |arc| arc.r * @abs(turn) else vec.distance2(e.a, e.b)) / APART_SAMPLES;
        try testing.expect(got <= least + 1e-12);
        try testing.expect(got >= least - step);
        // Past the nearest point's own curve a step is a square of it
        if (least > 20 * step) try testing.expectApproxEqAbs(least, got, APART_CLOSE);
        crossed += @intFromBool(got == 0);
    }
    try testing.expect(crossed > APART_CASES / 20);
}

test "overlay: an input of nothing before a circle's makes no corner of its seam" {
    talloc.begin();
    defer talloc.end();
    const ring = circle(.{ 1, 2 }, 3, 0.7);
    const nothing = [_]InputEdge{.{ .a = .{ 1, 2 }, .b = .{ 1, 2 } }};
    try Frame.every(TURNS.len, .{ &nothing, &ring }, struct {
        fn ask(scene: anytype, frame: Frame) !void {
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try run(&o, &.{ scene[0], scene[1] }, frame);
            try testing.expectEqual(@as(usize, 0), o.pointsMade());
            try testing.expectEqual(@as(usize, 1), o.corner_points);
            try testing.expectEqual(Counts{ .vertices = 2, .edges = 2, .faces = 1 }, try countsOf(&o));
        }
    }.ask);
}

test "overlay: an arc given with its two ends at one point is nothing, no whole circle" {
    talloc.begin();
    defer talloc.end();
    const speck: InputEdge = .{ .a = .{ 1, 0 }, .b = .{ 1, 0 }, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } };
    const square = polygon(4, .{ .{ 1, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 1, 3 } });
    const both = square ++ [_]InputEdge{speck};
    for ([_][]const InputEdge{ &.{speck}, &both }, [_]Counts{ .{ .vertices = 0, .edges = 0, .faces = 0 }, .{ .vertices = 4, .edges = 4, .faces = 1 } }) |edges, want| {
        for (TURNS) |turn| for ([_]bool{ false, true }) |mirrored| {
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try run(&o, &.{edges}, .{ .turn = turn, .mirrored = mirrored });
            try testing.expectEqual(want, try countsOf(&o));
        };
    }
}

test "overlay: an arc all but a whole turn between two corners on one ray from its centre, either side of its circle, is its disc" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 1, 4096 }) |r| for ([_]f64{ 0.625, 1.5 }) |off| for ([_]bool{ false, true }) |cw| {
        errdefer std.debug.print("radius {d}, {d} zones either side, clockwise {}\n", .{ r, off, cw });
        const in: Vec2 = .{ r - off * Z, 0 };
        const out: Vec2 = .{ r + off * Z, 0 };
        const arc: Arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true };
        var edges = [_]InputEdge{ .{ .a = in, .b = .{ -r, 0 }, .arc = arc }, .{ .a = .{ -r, 0 }, .b = out, .arc = arc }, .{ .a = out, .b = in } };
        if (cw) for (&edges) |*e| {
            e.* = e.reversed();
        };
        const Ask = struct {
            edges: []const InputEdge,
            off: f64,
            cw: bool,

            fn ask(self: @This(), frame: Frame) !void {
                var o = Overlay.init(talloc.allocator(), tol);
                defer o.deinit();
                try run(&o, &.{self.edges}, frame);
                try testing.expectEqual(@as(usize, 1), o.faces.items.len);
                try testing.expectEqual(@as(i32, if (self.cw != frame.mirrored) -1 else 1), o.windingOf(0, 0));
            }
        };
        try Frame.every(EXACT_TURNS, Ask{ .edges = &edges, .off = off, .cw = cw }, Ask.ask);
    };
}

/// Where the two circles nearest each other cross, and how the tip's corner is asked there: the
/// circles' radius, a mile against the zone, and the tip's place from the crossing, in zones.
const TAKEN_RADIUS: f64 = 1e4;
const TAKEN_OFF: f64 = 0.4;

test "overlay: a corner that a crossing is welded into keeps what it was computed at, and a crossing's own vertex has its circles' size" {
    talloc.begin();
    defer talloc.end();
    // Two circles of a great radius crossing at the origin at a right angle: as whole circles, and
    // as sectors of a tenth of a turn, where the map has no smooth vertex
    const r = TAKEN_RADIUS;
    for ([_]bool{ false, true }) |whole| for ([_]bool{ false, true }) |tipped| for (TURNS) |turn| {
        errdefer std.debug.print("whole {}, a corner there {}, turned {any}\n", .{ whole, tipped, turn });
        const frame: Frame = .{ .turn = turn };
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for ([_]Vec2{ .{ -r, 0 }, .{ 0, -r } }, [_]f64{ 0, PI / 2.0 }) |c, angle| {
            _ = try o.addInput();
            if (whole) {
                for (circle(c, r, angle + 1)) |e| try o.addEdge(frame.edge(e));
            } else {
                const arc = arcAt(c, r, angle - 0.3, 0.6);
                for ([_]InputEdge{ arc, .{ .a = arc.b, .b = c }, .{ .a = c, .b = arc.a } }) |e| try o.addEdge(frame.edge(e));
            }
        }
        const tip: Vec2 = .{ TAKEN_OFF * Z, TAKEN_OFF * Z };
        if (tipped) {
            _ = try o.addInput();
            for (polygon(3, .{ tip, .{ 2, 1 }, .{ 1, 2 } })) |e| try o.addEdge(frame.edge(e));
        }
        try o.run();
        const at = frame.point(if (tipped) tip else .{ 0, 0 });
        var found = false;
        for (o.points.items, o.computed.items, 0..) |_, computed, v| {
            if (vec.distance2(o.point(@intCast(v)), at) > 0.1 * Z) continue;
            found = true;
            try testing.expect(if (tipped) computed == 0 else computed >= r and computed <= 3 * r);
        }
        try testing.expect(found);
    };
}

/// How far two circles' centres lie apart and how much one is the larger, in zones: each within
/// the zone, and they cross.
const NEAR_CENTRES: f64 = 0.9;
const NEAR_LARGER: f64 = 0.8;

test "overlay: two circles about one centre to the zone that cross are two, the crescent wider than the zone between them a face" {
    talloc.begin();
    defer talloc.end();
    // On the one side they are 1.7 zones apart, on the other 0.1, one curve there
    for ([_]f64{ 1, 50 }) |r| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("radius {d}, the larger first {}\n", .{ r, swapped });
        const small = circle(.{ 0, 0 }, r, 0.3);
        const large = circle(.{ NEAR_CENTRES * Z, 0 }, r + NEAR_LARGER * Z, 1.9);
        const scene: [2][]const InputEdge = if (swapped) .{ &large, &small } else .{ &small, &large };
        try Frame.every(TURNS.len, scene, struct {
            fn ask(its: [2][]const InputEdge, frame: Frame) !void {
                try expectScene(&its, frame, .{ .vertices = 2, .edges = 3, .faces = 2 });
            }
        }.ask);
    };
}

/// The edge from (0, 0) to (1, 0), or back, that bows `s` up at its middle, a line for no bow.
fn bow(s: f64, back: bool) InputEdge {
    const a: Vec2 = .{ 0, 0 };
    const b: Vec2 = .{ 1, 0 };
    var out: InputEdge = .{ .a = b, .b = a };
    if (s != 0) {
        const r = (0.25 + s * s) / (2 * @abs(s));
        out.arc = .{ .c = .{ 0.5, if (s > 0) s - r else s + r }, .r = r, .ccw = s > 0 };
    }
    return if (back) out.reversed() else out;
}

/// Bows between one pair of points, in clusters (by their bows, in zones), and the one each
/// cluster is kept as: the middle one, or its line; of two as near the middle the more curved.
const BowClusters = struct { bows: []const f64, kept: []const f64 };
const BOWS = [_]BowClusters{
    .{ .bows = &.{ 5, 5.4, 5.8, -3, -3.4, -3.8 }, .kept = &.{ 5.4, -3.4 } },
    .{ .bows = &.{ 0, 0.3, -0.6, 9, 9.3, 9.6 }, .kept = &.{ 0, 9.3 } },
    .{ .bows = &.{ 0, 20, 20.4, 20.8, 23, 23.3, 23.6 }, .kept = &.{ 0, 20.4, 23.3 } },
    .{ .bows = &.{ 0.2, -0.3, 6, 6.4, 6.8, -7, -7.4, -7.8 }, .kept = &.{ -0.3, 6.4, -7.4 } },
};
/// How near a cluster's edge bows to the member it is kept as, in zones.
const BOW_CLOSE: f64 = 1e-3;
const BOW_ORDERS: usize = 12;

test "overlay: bows between two points in clusters clear of each other are each cluster's one edge, its middle member's, whatever order they come in" {
    talloc.begin();
    defer talloc.end();
    for (BOWS, 0..) |case, c| for (0..BOW_ORDERS) |seed| {
        errdefer std.debug.print("case {d}, order {d}\n", .{ c, seed });
        var order: [8]f64 = undefined;
        const bows = order[0..case.bows.len];
        @memcpy(bows, case.bows);
        var prng = std.Random.DefaultPrng.init(seed);
        prng.random().shuffle(f64, bows);
        const frame: Frame = .{ .turn = TURNS[seed % TURNS.len], .mirrored = seed % 3 == 0, .shift = SHIFTS[seed % 2] };
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        for (bows, 0..) |s, k| {
            const back = (seed + k) % 2 == 0;
            _ = try o.addInput();
            const under = [_]InputEdge{ .{ .a = .{ 0, 0 }, .b = .{ 0.5, -1 } }, .{ .a = .{ 0.5, -1 }, .b = .{ 1, 0 } } };
            try o.addEdge(frame.edge(bow(s * Z, back)));
            for (under) |e| try o.addEdge(frame.edge(if (back) e.reversed() else e));
        }
        try o.run();
        try testing.expectEqual(Counts{ .vertices = 3, .edges = case.kept.len + 2, .faces = case.kept.len }, try countsOf(&o));
        for (case.kept) |want| {
            var found = false;
            for (o.edges.items) |e| {
                const middle = frame.point(.{ 0.5, want * Z });
                const arc = e.arc orelse {
                    found = found or lineDistance(o.point(e.a), o.point(e.b), middle) < BOW_CLOSE * Z;
                    continue;
                };
                found = found or @abs(vec.distance2(middle, arc.c) - arc.r) < BOW_CLOSE * Z;
            }
            errdefer std.debug.print("no edge bows {d} zones\n", .{want});
            try testing.expect(found);
        }
    };
}

test "overlay: two bows the zone apart to rounding are refused, and made where one between joins them" {
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 0.05, 0.21, 0.3 }) |s| for ([_]bool{ false, true }) |joined| for ([_]bool{ false, true }) |swapped| {
        errdefer std.debug.print("bowing {d}, joined {}, swapped {}\n", .{ s, joined, swapped });
        var o = Overlay.init(talloc.allocator(), tol);
        defer o.deinit();
        const all = [_]f64{ if (swapped) s + Z else s, if (swapped) s else s + Z, s + Z / 2.0 };
        for (all[0..if (joined) 3 else 2]) |x| {
            _ = try o.addInput();
            for ([_]InputEdge{ bow(x, false), .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } } }) |e| try o.addEdge(e);
        }
        if (!joined) {
            try testing.expectError(error.AtTolerance, o.run());
            continue;
        }
        try o.run();
        try testing.expectEqual(Counts{ .vertices = 2, .edges = 2, .faces = 1 }, try countsOf(&o));
    };
}

/// Of two triangles whose sides cross, or a triangle and a disc, in either order: how many are drawn.
const ORDER_CASES: usize = 400;

test "overlay: a crossing has the same bits whichever input is first and whichever way their edges run" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(17);
    const random = prng.random();
    var crossed: usize = 0;
    for (0..ORDER_CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var points: [2][3]Vec2 = undefined;
        for (&points) |*triangle| for (triangle) |*p| {
            p.* = .{ 10 * random.float(f64), 10 * random.float(f64) };
        };
        // Here and there two corners at one height or one x, or level with the other's
        if (case % 3 == 0) points[1][0][1] = points[0][1][1];
        if (case % 4 == 0) points[1][2][0] = points[1][1][0];
        // Or a side of each as long as the other's to the last bit, leaving one x, the steeper from
        // below: the edges are paired by their least x, and only such two as they are given
        if (case % 5 == 1) {
            const run_along = @round(64 * (1 + 2 * random.float(f64))) / 64;
            const rise = @round(64 * (4 + 4 * random.float(f64))) / 64;
            const past = @round(64 * (0.1 + 0.8 * random.float(f64)) * (rise - run_along * run_along / rise)) / 64;
            points[0] = .{ .{ 1, 1 }, .{ 1 + run_along, 1 + rise }, .{ 9, 1 } };
            points[1] = .{ .{ 1, 1 + past }, .{ 1 + rise, 1 + past + run_along }, .{ 9, 9.5 } };
        }
        const first = polygon(3, points[0]);
        const second = polygon(3, points[1]);
        const disc = circle(.{ 5, 5 }, 1 + 3 * random.float(f64), 6 * random.float(f64));
        const other: []const InputEdge = if (case % 2 == 0) &second else &disc;
        var kept: std.ArrayList([2]u64) = .empty;
        defer kept.deinit(talloc.allocator());
        for (0..4) |way| {
            var turned: [2][3]InputEdge = undefined;
            for ([_][]const InputEdge{ &first, other }, &turned) |edges, *out| for (edges, out[0..edges.len]) |e, *t| {
                t.* = if (way / 2 == 1) e.reversed() else e;
            };
            const scene: [2][]const InputEdge = .{ turned[0][0..3], turned[1][0..other.len] };
            var o = Overlay.init(talloc.allocator(), tol);
            defer o.deinit();
            try run(&o, if (way % 2 == 0) &scene else &.{ scene[1], scene[0] }, .{});
            var bits: std.ArrayList([2]u64) = .empty;
            defer bits.deinit(talloc.allocator());
            for (o.points.items, o.joints.items) |p, joint| {
                if (joint == .plain) try bits.append(talloc.allocator(), .{ @bitCast(p[0]), @bitCast(p[1]) });
            }
            std.mem.sort([2]u64, bits.items, {}, struct {
                fn before(_: void, x: [2]u64, y: [2]u64) bool {
                    return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]);
                }
            }.before);
            if (way == 0) {
                try kept.appendSlice(talloc.allocator(), bits.items);
                crossed += bits.items.len;
            } else try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(kept.items), std.mem.sliceAsBytes(bits.items));
        }
    }
    try testing.expect(crossed > 5 * ORDER_CASES);
}
