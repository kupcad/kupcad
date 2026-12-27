//! Where an arc is split decides nothing (D7): sheets of discs, notched discs, caps, rings and
//! slots, small or large, with every arc split again at random seams, are the sheets they were,
//! the same windings over the same areas, or refused alike, in every frame, order and direction.
//! A corner's ends are one point or a rounding apart, a seam's two one point, a rounding apart,
//! off the circle or up to 0.95 zones apart, as our own steps leave them (`Overlay.joinArcs`;
//! the study of arcs of one circle, 2026-12-26). The map given again as inputs is the same
//! map: a step's result can be the next one's input.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const test_reorder = @import("../test_reorder.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const overlay = @import("overlay.zig");
const Vec2 = vec.Vec2;
const Edge = overlay.InputEdge;

/// The nightly's tier (`boolean/matrix_test.zig`).
const FULL: bool = @import("test_paths").edge_matrix_full;
const CASES: usize = if (FULL) 4000 else 60;
const SEED: u64 = 20261226;
/// What a count is drawn as. By `usize` the draws are half as wide on wasm, and it was another
/// sheet there: one no native run had asked for was wrong on both.
const Draw = u64;
const zone: f64 = 1e-5;
const tol = Tolerance.fromZone(zone);
/// Circles' radii, in zones: a few of them, and as large as a model's.
const RADII = [_][2]f64{ .{ 1.2, 60 }, .{ 1e3, 1e5 } };
const MOST_INPUTS: usize = 3;
/// The most seams put in one arc, and a seam's two ends apart or off the circle, in zones.
const MOST_SEAMS: usize = 24;
const APART: f64 = 0.95;
/// A piece whose ends come to stand in the other order reads as nearly the whole circle: it is
/// not the sheet's, and its seam is left out. Told by its turn this far from the one meant.
const MISREAD: f64 = 2;
const MOST_WINDINGS: usize = 64;
/// Two sectors of one circle over each other, in zones: its radius, each sector's arc from an
/// angle to another, and a third sector beside them (its centre, radius and arc) whose centre
/// is welded with theirs, the corners of all three at one vertex. Taken this many times as
/// large and as far, that vertex comes within the zone of the circle or not.
const OVER_RADIUS: f64 = 1.61061;
const OVER_ARCS = [2][2]f64{ .{ 1.3898, 3.8899 }, .{ 2.8898, 5.3899 } };
const BESIDE_SECTOR: struct { c: Vec2, r: f64, from: f64, to: f64 } = .{ .c = .{ -0.81435, -0.32138 }, .r = 0.98957, .from = 4.9429, .to = 8.2246 };
const OVER_TIMES = [_]f64{ 0.9, 0.95, 1, 1.05 };
const BESIDE_TIMES = [_]f64{ 0.5, 0.7, 0.9, 1, 1.1 };
/// How near an area is to be, by the circles' radius times the zone: no edge is another.
const AREA_CLOSE: f64 = 1e-3;
/// A comparison at the zone to rounding is refused (D27), and the ends' own rounding may take one
/// there or away: at most one sheet in this many (1 of 48000 measured, each asked twice).
const TIES_ONE_IN: usize = 12000;
/// A map no plane holds is refused (`NotConsistent`), of the whole sheet or of the split one and
/// not of the other, at most one sheet in this many (10 of 48000 measured, all with a half
/// circle of 0.8 to 2.1 zones in radius). Where an arc is split is not what tells them apart
/// but its ends' rounding: an arc of a half turn is read as less or as more
/// (`overlay.leavingAt`, `Overlay.bulge`), and a circle so small is ordered about its vertices
/// otherwise.
const UNHELD_ONE_IN: usize = 4000;

/// How a seam's two ends are given.
const Seam = enum { one_point, rounding, off_circle, apart };
/// Where a sheet is put: turned, mirrored, moved, its inputs and edges the last first, its
/// outlines the other way round.
const Frame = struct { angle: f64 = 0, mirrored: bool = false, shift: Vec2 = .{ 0, 0 }, reversed: bool = false, flipped: bool = false };
const FRAMES = [_]Frame{ .{}, .{ .reversed = true }, .{ .flipped = true }, .{ .angle = 1.2345 }, .{ .angle = 0.4, .mirrored = true, .reversed = true }, .{ .angle = 2.7, .shift = .{ 1e3, -2e3 } } };
const Edges = std.ArrayList(Edge);
const Wound = struct { by: [MOST_INPUTS]i32, area: f64 };

fn onCircle(c: Vec2, r: f64, angle: f64) Vec2 {
    return .{ c[0] + r * @cos(angle), c[1] + r * @sin(angle) };
}

/// The arc from `angle` by `turn`.
fn arcOf(c: Vec2, r: f64, angle: f64, turn: f64) Edge {
    return .{ .a = onCircle(c, r, angle), .b = onCircle(c, r, angle + turn), .arc = .{ .c = c, .r = r, .ccw = turn > 0 } };
}

/// One input's outlines: a disc, one with a wedge out, a cap, a ring, a slot, a disc in its
/// ring (one circle run both ways), a disc given twice, or two sectors sharing part of a circle
/// they run the same way.
fn outline(random: std.Random, c: Vec2, r: f64, out: *Edges) !void {
    const allocator = talloc.allocator();
    const angle = std.math.tau * random.float(f64);
    const pi = std.math.pi;
    switch (random.uintLessThan(u8, 8)) {
        0 => try addCircle(out, c, r, angle, 1 + 4 * random.float(f64), 1),
        1 => {
            const wide: f64 = if (random.boolean()) 1 else 10;
            const cut = @min(3, (1.5 + 4 * random.float(f64)) * zone / r * wide);
            const round = arcOf(c, r, angle, std.math.tau - cut);
            try out.appendSlice(allocator, &.{ round, .{ .a = round.b, .b = c }, .{ .a = c, .b = round.a } });
        },
        2 => {
            const round = arcOf(c, r, angle, 0.5 + 5 * random.float(f64));
            try out.appendSlice(allocator, &.{ round, .{ .a = round.b, .b = round.a } });
        },
        3 => {
            try addCircle(out, c, r, angle, 3, 1);
            try addCircle(out, c, @max(0.6 * zone, r * (0.2 + 0.6 * random.float(f64))), angle, 3, -1);
        },
        5 => {
            try addCircle(out, c, r, angle, 3, 1);
            try addCircle(out, c, r, std.math.tau * random.float(f64), 1 + 4 * random.float(f64), -1);
            try addCircle(out, c, 1.5 * r + 2 * zone, angle, 3, 1);
        },
        6 => for (0..2) |_| try addCircle(out, c, r, std.math.tau * random.float(f64), 1 + 4 * random.float(f64), 1),
        7 => for ([2]f64{ angle, angle + 1.5 }) |from| {
            const round = arcOf(c, r, from, 2.5);
            try out.appendSlice(allocator, &.{ round, .{ .a = round.b, .b = c }, .{ .a = c, .b = round.a } });
        },
        else => {
            const x = arcOf(c, r, angle + pi / 2.0, pi);
            const y = arcOf(onCircle(c, 3 * r, angle), r, angle - pi / 2.0, pi);
            try out.appendSlice(allocator, &.{ x, .{ .a = x.b, .b = y.a }, y, .{ .a = y.b, .b = x.a } });
        },
    }
}

/// A whole circle in two arcs, the first of `turn`.
fn addCircle(out: *Edges, c: Vec2, r: f64, angle: f64, turn: f64, way: f64) !void {
    const first = arcOf(c, r, angle, way * turn);
    try out.appendSlice(talloc.allocator(), &.{ first, .{ .a = first.b, .b = first.a, .arc = first.arc } });
}

/// `edge` split at seams of `how`, or each of its own way for null.
fn split(random: std.Random, edge: Edge, how: ?Seam, out: *Edges) !void {
    const allocator = talloc.allocator();
    const arc = edge.arc orelse return out.append(allocator, edge);
    const turn = overlay.arcSweep(edge.a, edge.b, arc);
    const way: f64 = if (arc.ccw) 1 else -1;
    const start = std.math.atan2(edge.a[1] - arc.c[1], edge.a[0] - arc.c[0]);
    const spacing = (0.1 + 3 * random.float(f64)) * zone / arc.r;
    var from = edge.a;
    var from_at: f64 = 0;
    var at: f64 = 0;
    for (0..MOST_SEAMS) |_| {
        at += if (random.float(f64) < 0.7) spacing * (0.05 + 1.9 * random.float(f64)) else turn * random.float(f64) / 3;
        if (at >= turn) break;
        const p = onCircle(arc.c, arc.r, start + way * at);
        var ends: [2]Vec2 = .{ p, p };
        switch (how orelse random.enumValueWithIndex(Seam, Draw)) {
            .one_point => {},
            .rounding => ends[1] = .{ std.math.nextAfter(f64, p[0], 0), std.math.nextAfter(f64, p[1], std.math.inf(f64)) },
            .off_circle => {
                const off = 1 + APART * (2 * random.float(f64) - 1) * zone / arc.r;
                ends = @splat(vec.addScaled2(arc.c, vec.sub2(p, arc.c), off));
            },
            .apart => for (&ends) |*q| {
                q.* = onCircle(p, APART / 2 * zone * @sqrt(random.float(f64)), std.math.tau * random.float(f64));
            },
        }
        if (@abs(overlay.arcSweep(from, ends[0], arc) - (at - from_at)) > MISREAD or @abs(overlay.arcSweep(ends[1], edge.b, arc) - (turn - at)) > MISREAD) continue;
        try out.append(allocator, .{ .a = from, .b = ends[0], .arc = arc });
        from = ends[1];
        from_at = at;
    }
    try out.append(allocator, .{ .a = from, .b = edge.b, .arc = arc });
}

/// The area each winding of the inputs covers in `frame`, into `out`, or the refusal; of the map
/// given `again` as inputs, each its own edges of it.
fn windings(inputs: []const Edges, frame: Frame, again: bool, out: *[MOST_WINDINGS]Wound) overlay.Error![]Wound {
    var o = overlay.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    const n = inputs.len;
    for (0..n) |k| {
        _ = try o.addInput();
        const its = inputs[if (frame.reversed) n - 1 - k else k].items;
        for (0..its.len) |i| {
            const e = its[if (frame.reversed) its.len - 1 - i else i];
            var x: Edge = .{ .a = placed(frame, e.a), .b = placed(frame, e.b) };
            if (e.arc) |arc| x.arc = .{ .c = placed(frame, arc.c), .r = arc.r, .ccw = arc.ccw != frame.mirrored };
            try o.addEdge(if (frame.flipped) test_reorder.flipped(x) else x);
        }
    }
    try o.run();
    if (!again) return read(&o, n, frame, out);
    var next = overlay.Overlay.init(talloc.allocator(), tol);
    defer next.deinit();
    for (0..n) |k| {
        _ = try next.addInput();
        for (o.contributions.items) |c| {
            if (c.input != k) continue;
            const e = o.edges.items[c.edge];
            const x: Edge = .{ .a = o.point(e.a), .b = o.point(e.b), .arc = e.arc };
            try next.addEdge(if (c.along) x else test_reorder.flipped(x));
        }
    }
    try next.run();
    return read(&next, n, frame, out);
}

/// The area each winding covers in a map of `n` inputs put in `frame`.
fn read(o: *const overlay.Overlay, n: usize, frame: Frame, out: *[MOST_WINDINGS]Wound) []Wound {
    const way: i32 = if (frame.mirrored != frame.flipped) -1 else 1;
    var count: usize = 0;
    for (o.faces.items, 0..) |f, i| {
        var by: [MOST_INPUTS]i32 = @splat(0);
        for (by[0..n], 0..) |*w, k| w.* = way * o.windingOf(@intCast(i), @intCast(if (frame.reversed) n - 1 - k else k));
        var area = o.cycles.items[f.outer].area;
        for (o.holesOf(@intCast(i))) |h| area += o.cycles.items[h].area;
        for (out[0..count]) |*x| {
            if (!std.meta.eql(x.by, by)) continue;
            x.area += area;
            break;
        } else {
            out[count] = .{ .by = by, .area = area };
            count += 1;
        }
    }
    return out[0..count];
}

fn placed(frame: Frame, p: Vec2) Vec2 {
    if (std.meta.eql(frame.shift, .{ 0, 0 }) and frame.angle == 0 and !frame.mirrored) return p;
    const y = if (frame.mirrored) -p[1] else p[1];
    const c = @cos(frame.angle);
    const s = @sin(frame.angle);
    return .{ frame.shift[0] + p[0] * c - y * s, frame.shift[1] + p[0] * s + y * c };
}

fn coveredBy(all: []const Wound, by: [MOST_INPUTS]i32) f64 {
    for (all) |x| if (std.meta.eql(x.by, by)) return x.area;
    return 0;
}

/// The same windings over the same areas, about circles of `r`.
fn expectSame(want: []const Wound, got: []const Wound, r: f64) !void {
    for ([2][]const Wound{ want, got }) |all| for (all) |x| {
        try testing.expectApproxEqAbs(coveredBy(want, x.by), coveredBy(got, x.by), AREA_CLOSE * r * zone + AREA_CLOSE * zone * zone);
    };
}

/// How a sheet and it split may differ, how often: a tie to rounding refused of the one and
/// not of the other, and a map that does not hold.
const Differ = struct {
    ties: usize = 0,
    unheld: usize = 0,

    /// Whether the two outcomes differ so, counted.
    fn counted(self: *Differ, x: overlay.Error![]Wound, y: overlay.Error![]Wound) bool {
        const unheld = is(x, error.NotConsistent) != is(y, error.NotConsistent);
        const tie = !unheld and is(x, error.AtTolerance) != is(y, error.AtTolerance);
        self.unheld += @intFromBool(unheld);
        self.ties += @intFromBool(tie);
        return unheld or tie;
    }

    fn is(x: overlay.Error![]Wound, refused: overlay.Error) bool {
        return if (x) |_| false else |err| err == refused;
    }
};

/// `whole` and `split`, one sheet each way: the same, in every frame.
fn expectFrames(whole: []const Edges, split_: []const Edges, r: f64) !void {
    for (FRAMES) |frame| {
        var buffers: [2][MOST_WINDINGS]Wound = undefined;
        const want = try windings(whole, frame, false, &buffers[0]);
        try testing.expect(want.len > 0);
        try expectSame(want, try windings(split_, frame, false, &buffers[1]), r);
    }
}

test "seams: a disc welded with another's circle goes round once, a seam of it past the middle of the two" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const r = 0.93 * zone;
    const beside: Vec2 = .{ 0.82 * zone, 0.13 * zone };
    var sheets: [2][2]Edges = @splat(@splat(.empty));
    defer for (&sheets) |*x| for (x) |*y| y.deinit(allocator);
    for (&sheets) |*x| try addCircle(&x[1], beside, 0.96 * zone, 1.1, 3.3, 1);
    try addCircle(&sheets[0][0], .{ 0, 0 }, r, 0.4, 3, 1);
    // One seam 0.19 zones from the centre, towards the other disc's
    const ends = [4]Vec2{ onCircle(.{ 0, 0 }, 0.19 * zone, 0.25), onCircle(.{ 0, 0 }, r, 1.7), onCircle(.{ 0, 0 }, r, 3.5), onCircle(.{ 0, 0 }, r, 5) };
    for (ends, 0..) |p, k| try sheets[1][0].append(allocator, .{ .a = p, .b = ends[(k + 1) % 4], .arc = .{ .c = .{ 0, 0 }, .r = r, .ccw = true } });
    try expectFrames(&sheets[0], &sheets[1], r);
}

test "seams: a run of arcs of two circles welded as one, nearly a turn round, ends where its corners are, in every frame" {
    talloc.begin();
    defer talloc.end();
    // About their own centres the two arcs add up past a turn, about the welded one to less
    const joint: Vec2 = .{ 1.5327 * zone, 2.1575 * zone };
    const beside: Vec2 = .{ -0.4860 * zone, 0.3188 * zone };
    const first = arcOf(.{ 0, 0 }, 2.6478 * zone, 4.8822, 2.3538);
    const second = arcOf(beside, 2.5479 * zone, 0.7386, 3.9496);
    const far: Vec2 = .{ -24.9536 * zone, -2.9931 * zone };
    var sheet: [1]Edges = .{.empty};
    defer sheet[0].deinit(talloc.allocator());
    try sheet[0].appendSlice(talloc.allocator(), &.{ .{ .a = first.a, .b = joint, .arc = first.arc }, .{ .a = joint, .b = second.b, .arc = second.arc }, .{ .a = second.b, .b = far }, .{ .a = far, .b = first.a } });
    for (FRAMES) |frame| {
        var buffer: [MOST_WINDINGS]Wound = undefined;
        const got = try windings(&sheet, frame, false, &buffer);
        try testing.expectApproxEqAbs(21.17, coveredBy(got, .{ 1, 0, 0 }) / zone / zone, 0.05);
    }
}

test "seams: a circle under the zone in radius about a corner is refused, its arcs ending at its centre, in every frame" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    for ([_]f64{ 0.6, 0.8, 0.95 }) |of_zone| for ([_]f64{ 0.4, 1.5, 2.5 }) |wide| for ([_]f64{ 4, 40 }) |long| {
        var sheets: [2]Edges = @splat(.empty);
        defer for (&sheets) |*x| x.deinit(allocator);
        const far = [2]Vec2{ onCircle(.{ 0, 0 }, long * zone, 0.3), onCircle(.{ 0, 0 }, long * zone, 0.3 + wide) };
        try sheets[0].appendSlice(allocator, &.{ .{ .a = .{ 0, 0 }, .b = far[0] }, .{ .a = far[0], .b = far[1] }, .{ .a = far[1], .b = .{ 0, 0 } } });
        try addCircle(&sheets[1], .{ 0, 0 }, of_zone * zone, 1, 3, 1);
        for (FRAMES) |frame| {
            var buffer: [MOST_WINDINGS]Wound = undefined;
            try testing.expectError(error.NotOnePoint, windings(&sheets, frame, false, &buffer));
        }
    };
}

/// The sector of the circle about `c` between two angles.
fn addSector(out: *Edges, c: Vec2, r: f64, from: f64, to: f64) !void {
    const round = arcOf(c, r, from, to - from);
    try out.appendSlice(talloc.allocator(), &.{ round, .{ .a = round.b, .b = c }, .{ .a = c, .b = round.a } });
}

test "seams: two sectors of a circle over each other are one sheet whichever of their arcs ends at which corner, or refused alike, in every frame" {
    // Their arcs cover the circle alike either way, and a seam near a corner joins either.
    // The corners welded over the zone off the circle, the sheet was nothing one way and
    // 4.58 zones² the other (`Overlay.refuseUntold`)
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var made: usize = 0;
    var refused: usize = 0;
    for (OVER_TIMES) |times| for (BESIDE_TIMES) |beside| for (FRAMES, 0..) |frame, f| {
        errdefer std.debug.print("{d} times as large, the third {d} times as far, frame {d}\n", .{ times, beside, f });
        var sheets: [2][2]Edges = @splat(@splat(.empty));
        defer for (&sheets) |*x| for (x) |*y| y.deinit(allocator);
        const r = times * OVER_RADIUS * zone;
        for (&sheets) |*x| {
            for (OVER_ARCS) |arc| try addSector(&x[0], .{ 0, 0 }, r, arc[0], arc[1]);
            try addSector(&x[1], vec.scale2(BESIDE_SECTOR.c, beside * zone), BESIDE_SECTOR.r * zone, BESIDE_SECTOR.from, BESIDE_SECTOR.to);
        }
        // The other way: the first arc on to the second's end, and the second to the first's
        const arcs = [2]*Edge{ &sheets[1][0].items[0], &sheets[1][0].items[3] };
        std.mem.swap(Vec2, &arcs[0].b, &arcs[1].b);
        var buffers: [2][MOST_WINDINGS]Wound = undefined;
        const got = windings(&sheets[1], frame, false, &buffers[1]);
        const want = windings(&sheets[0], frame, false, &buffers[0]) catch |err| {
            try testing.expectError(err, got);
            try testing.expectEqual(error.NotOnePoint, err);
            refused += 1;
            continue;
        };
        try expectSame(want, try got, r);
        made += 1;
    };
    try testing.expect(made > 0 and refused > 0);
}

test "edge matrix, seams: a sheet with its arcs split again is the sheet it was, wound alike over the same areas or refused alike, in every frame, order and direction, and so its map given again" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var differ: Differ = .{};
    for (0..CASES) |case| for (RADII, 0..) |radii, large| {
        var prng = std.Random.DefaultPrng.init(SEED + 2 * case + large);
        const random = prng.random();
        const how: ?Seam = if (case % 5 == 4) null else @fromBackingInt(@as(u2, @intCast(case % 5)));
        errdefer std.debug.print("case {d}, large {d}, seams {any}\n", .{ case, large, how });
        const count: usize = @intCast(1 + random.uintLessThan(Draw, MOST_INPUTS));
        var whole: [MOST_INPUTS]Edges = @splat(.empty);
        var pieces: [MOST_INPUTS]Edges = @splat(.empty);
        defer for (&whole, &pieces) |*x, *y| {
            x.deinit(allocator);
            y.deinit(allocator);
        };
        const r = radii[0] * @exp(random.float(f64) * @log(radii[1] / radii[0])) * zone;
        for (whole[0..count], pieces[0..count], 0..) |*x, *y, k| {
            // On the first's circle, or beside it
            const other = k > 0 and random.float(f64) < 0.4;
            const c: Vec2 = if (other) .{ 2.4 * r * (random.float(f64) - 0.5), 2.4 * r * (random.float(f64) - 0.5) } else .{ 0, 0 };
            try outline(random, c, if (other) r * (0.3 + 1.4 * random.float(f64)) else r, x);
            for (x.items) |e| try split(random, e, how, y);
            // Every other case, each end a rounding off where the next one starts, corners' too
            if (case % 2 == 1) for (y.items) |*e| {
                e.a[0] = std.math.nextAfter(f64, e.a[0], if (random.boolean()) 0 else std.math.inf(f64));
                e.b[1] = std.math.nextAfter(f64, e.b[1], if (random.boolean()) 0 else std.math.inf(f64));
            };
            random.shuffleWithIndex(Edge, y.items, Draw);
        }
        for (FRAMES, 0..) |frame, f| {
            errdefer std.debug.print("frame {d}\n", .{f});
            var buffers: [2][MOST_WINDINGS]Wound = undefined;
            const as_was = windings(whole[0..count], frame, false, &buffers[0]);
            const as_split = windings(pieces[0..count], frame, false, &buffers[1]);
            if (differ.counted(as_was, as_split)) continue;
            const want = as_was catch |err| {
                try testing.expectError(err, as_split);
                continue;
            };
            try expectSame(want, try as_split, r);
            // Its map given again, as the whole sheet's is
            const again = windings(whole[0..count], frame, true, &buffers[0]);
            const split_again = windings(pieces[0..count], frame, true, &buffers[1]);
            if (differ.counted(again, split_again)) continue;
            if (again) |x| try expectSame(x, try split_again, r) else |err| try testing.expectError(err, split_again);
        }
    };
    errdefer std.debug.print("{any}\n", .{differ});
    const sheets = CASES * RADII.len * FRAMES.len;
    try testing.expect(differ.ties * TIES_ONE_IN <= sheets);
    try testing.expect(differ.unheld * UNHELD_ONE_IN <= sheets);
}
