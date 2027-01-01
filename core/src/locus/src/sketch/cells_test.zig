//! The cells of an offset's band, against a plain search of the whole boundary: what a cell
//! leaves out of its region is nearer to another part of the boundary, by the margin; what it
//! keeps is all the region where nothing else is near; and a sharp star's side comes down to a
//! few edges, however many teeth the region passed over.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const incidence = @import("../geometry/incidence.zig");
const cells = @import("cells.zig");
const overlay = @import("overlay.zig");
const InputEdge = overlay.InputEdge;
const Vec2 = vec.Vec2;

const ZONE: f64 = 1e-5;
/// The margin the cells are cut by (`cells.zig`), less the rounding of this file's own distances.
const MARGIN: f64 = 32 * ZONE - 1e-9;
/// The stars: their points, radii, and how far their sides and corners are moved, inward.
const STAR_POINTS = [_]usize{ 40, 400 };
const TIPS: f64 = 10;
const ROOTS: f64 = 7;
const BY = [_]f64{ 0.1, 1.5 };
/// Points of each region asked, and how many of a cell's edges are few.
const ASKED = 200;
const FEW = 8;
/// Of chords among edges drawn at random (`findCrowded`): cases, samples along a chord of this length,
/// how near an edge is near in zones, and by how much less and more it is asked, so that no answer
/// hangs on a sample: what is this much nearer makes a chord crowded, one free by this much is clear.
const CROWD_CASES: usize = 4000;
const CROWD_SAMPLES: usize = 600;
const CROWD_LENGTH: f64 = 400 * ZONE;
const CROWD_CLEAR: f64 = 2 * ZONE;
const CROWD_SURELY = [2]f64{ 0.9, 3 };
const CROWD_MOST: usize = 5;
/// One in how many at most of those clear is said to be crowded for the way an arc is measured.
const CROWD_WARY: usize = 200;
/// Of outlines drawn at random (`coversAll`): cases, points asked along each side of their box, and how
/// far within the reach every point of one surely covered is (nearer to it, too many squares may be
/// asked), and how far past it the deepest of one surely not.
const COVER_CASES: usize = 600;
const COVER_SAMPLES: usize = 60;
const COVER_SURELY = [2]f64{ 0.5, 1.001 };
/// The fewest edges of one (fewer are not asked, `FEWEST_COVERED`) and the most.
const COVER_EDGES = [2]usize{ 16, 32 };

/// A star's edges, counter-clockwise.
fn star(n: usize) ![]InputEdge {
    const edges = try talloc.allocator().alloc(InputEdge, n);
    for (edges, 0..) |*e, i| e.* = .{ .a = corner(n, i), .b = corner(n, i + 1) };
    return edges;
}

fn corner(n: usize, i: usize) Vec2 {
    const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
    const r = if (i % 2 == 0) TIPS else ROOTS;
    return .{ r * @cos(t), r * @sin(t) };
}

/// How far `p` lies from the boundary.
fn distance(edges: []const InputEdge, p: Vec2) f64 {
    var least = std.math.inf(f64);
    for (edges) |e| least = @min(least, incidence.segmentDistance2(e.a, e.b, p));
    return least;
}

/// Whether `p` lies in the loop `edges` (an arc's as `overlay.arcCrossings` crosses it).
fn holds(edges: []const InputEdge, p: Vec2) bool {
    var odd = false;
    for (edges) |e| {
        if (e.arc) |arc| {
            if (overlay.arcCrossings(e.a, e.b, arc, p)) odd = !odd;
        } else if ((e.a[1] > p[1]) != (e.b[1] > p[1])) {
            if (e.a[0] + (p[1] - e.a[1]) / (e.b[1] - e.a[1]) * (e.b[0] - e.a[0]) > p[0]) odd = !odd;
        }
    }
    return odd;
}

/// The sweep of a star's side `e` by `by` to its left, inward.
fn sweep(e: InputEdge, by: f64) struct { element: cells.Element, edges: [4]InputEdge } {
    const n = vec.normalized2(vec.perp2(vec.sub2(e.b, e.a))).?;
    const a = vec.addScaled2(e.a, n, by);
    const b = vec.addScaled2(e.b, n, by);
    return .{ .element = .{ .line = .{ .at = e.a, .normal = n } }, .edges = .{ e, .{ .a = e.b, .b = b }, .{ .a = b, .b = a }, .{ .a = a, .b = e.a } } };
}

test "cells: a star's sides and roots leave out only what is nearer elsewhere by the margin, down to a few edges" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(20261230);
    const random = prng.random();
    var left: usize = 0;
    for (STAR_POINTS) |n| for (BY) |by| {
        const edges = try star(n);
        defer allocator.free(edges);
        var boundary = try cells.Boundary.init(allocator, edges, ZONE, by);
        defer boundary.deinit(allocator);
        // A side from a tip to a root, one from a root to a tip, and the root's round join
        for ([_]usize{ 0, 1, 2 }) |which| {
            errdefer std.debug.print("{d} points by {d}, region {d}\n", .{ n, by, which });
            const root = edges[0].b;
            const before = sweep(edges[0], by);
            const after = sweep(edges[1], by);
            const join = [_]InputEdge{
                .{ .a = root, .b = before.edges[1].b },
                .{ .a = before.edges[1].b, .b = after.edges[3].a, .arc = .{ .c = root, .r = by, .ccw = true } },
                .{ .a = after.edges[3].a, .b = root },
            };
            const region: []const InputEdge = if (which == 2) &join else if (which == 1) &after.edges else &before.edges;
            const element: cells.Element = if (which == 2) .{ .corner = root } else if (which == 1) after.element else before.element;
            const ends: [2]Vec2 = if (which == 2) .{ root, root } else .{ edges[which].a, edges[which].b };
            var cell = cells.Cell.init(&boundary, boundary.margin, element, ends, region, 0, region.len - 1);
            cell.cut();
            try testing.expect(cell.loop().len <= FEW);
            for (0..ASKED) |_| {
                // A point of the region: along its element, and up from it
                const up = by * random.float(f64);
                const p = switch (element) {
                    .line => |line| vec.addScaled2(vec.lerp2(ends[0], ends[1], random.float(f64)), line.normal, up),
                    .corner, .outside => vec.addScaled2(root, vec.normalized2(vec.lerp2(vec.sub2(join[0].b, root), vec.sub2(join[2].a, root), random.float(f64))) orelse continue, up),
                };
                if (!holds(region, p) or holds(cell.loop(), p)) continue;
                left += 1;
                const own = if (which == 2) vec.distance2(p, root) else incidence.segmentDistance2(ends[0], ends[1], p);
                try testing.expect(distance(edges, p) <= own - MARGIN);
            }
        }
    };
    try testing.expect(left > ASKED);
}

test "cells: a region with nothing nearer but its neighbours is as given, and one in reach of nothing" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    var edges: [4]InputEdge = undefined;
    for (&edges, 0..) |*e, i| e.* = .{ .a = square[i], .b = square[(i + 1) % 4] };
    // By 3 its neighbours alone are nearer; by 6 the side across is; and by 6 again, within a
    // reach (a bevel's) that does not come to it
    for ([_][2]f64{ .{ 3, 3 }, .{ 6, 6 }, .{ 6, 3 } }, [_]bool{ true, false, true }) |by, whole| {
        var boundary = try cells.Boundary.init(allocator, &edges, ZONE, by[1]);
        defer boundary.deinit(allocator);
        const given = sweep(edges[0], by[0]);
        var cell = cells.Cell.init(&boundary, boundary.margin, given.element, square[0..2].*, &given.edges, 3, 1);
        cell.cut();
        if (whole) {
            try testing.expectEqualSlices(InputEdge, &given.edges, cell.loop());
            continue;
        }
        // Down to the middle of the square and the margin past it, to a step
        var most: f64 = 0;
        for (cell.loop()) |e| most = @max(most, e.a[1]);
        try testing.expect(most >= 5 + 16 * ZONE - 1e-12 and most <= 5 + 24 * ZONE + 1e-12);
    }
}

test "cells: a tooth's side ends along the side across from it and leaves out only what lies behind that or is nearer elsewhere (find sa)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var prng = std.Random.DefaultPrng.init(20261231);
    const random = prng.random();
    const by: f64 = 2.5;
    for (STAR_POINTS) |n| {
        const edges = try star(n);
        defer allocator.free(edges);
        var boundary = try cells.Boundary.init(allocator, edges, ZONE, by);
        defer boundary.deinit(allocator);
        // The side from a tip to a root, and the one that ends at that tip; and the next pair
        for ([_]usize{ 0, 1 }) |which| {
            errdefer std.debug.print("{d} points, side {d}\n", .{ n, which });
            const e = edges[which];
            const across = edges[(which + n - 1 + 2 * which) % n];
            const given = sweep(e, by);
            var cell = cells.Cell.init(&boundary, boundary.margin, given.element, .{ e.a, e.b }, &given.edges, 3, 1);
            cell.leanOver(if (which == 0) .{ across.a, null } else .{ null, across.b });
            // Its ledge is the side across, from its far end
            const ledge: InputEdge = if (which == 0) .{ .a = across.a, .b = e.a } else .{ .a = e.b, .b = across.b };
            var ledges: usize = 0;
            for (cell.loop()) |x| ledges += @intFromBool(std.meta.eql(x, ledge));
            try testing.expectEqual(1, ledges);
            cell.cut();
            try testing.expect(cell.trimmed and cell.loop().len <= FEW);
            for (0..ASKED) |_| {
                const p = vec.addScaled2(vec.lerp2(e.a, e.b, random.float(f64)), given.element.line.normal, by * random.float(f64));
                if (holds(cell.loop(), p)) continue;
                // Outside the star, or nearer to another part of it
                const own = incidence.segmentDistance2(e.a, e.b, p);
                try testing.expect(!holds(edges, p) or distance(edges, p) < own);
            }
        }
    }
}

test "cells: a chord is crowded where two edges come near it at one place, or one at its end, and clear of copies, of its neighbours and of what crosses it alone" {
    const near = 3 * ZONE;
    const chord: InputEdge = .{ .a = .{ 0, 0 }, .b = .{ 10, 0 } };
    const crossing: InputEdge = .{ .a = .{ 4, -1 }, .b = .{ 4, 1 } };
    // Half a circle over the chord's middle, and the half under it
    const circle: overlay.Arc = .{ .c = .{ 5, 1 }, .r = 2, .ccw = true };
    const over: InputEdge = .{ .a = .{ 7, 1 }, .b = .{ 3, 1 }, .arc = circle };
    const under: InputEdge = .{ .a = .{ 3, 1 }, .b = .{ 7, 1 }, .arc = circle };
    const foot = 5 - @sqrt(3.0);
    const Case = struct { others: []const InputEdge, crowded: bool };
    for ([_]Case{
        .{ .others = &.{}, .crowded = false },
        .{ .others = &.{crossing}, .crowded = false },
        .{ .others = &.{ crossing, crossing.reversed() }, .crowded = false },
        .{ .others = &.{ crossing, .{ .a = .{ 4 + near, -1 }, .b = .{ 4 + near, 1 } } }, .crowded = true },
        .{ .others = &.{ crossing, .{ .a = .{ 4 + 2 * near, -1 }, .b = .{ 4 + 2 * near, 1 } } }, .crowded = false },
        // Two that cross on it, half a zone off it, and on it at an angle too small to tell where
        .{ .others = &.{ crossing, .{ .a = .{ 3, -1 }, .b = .{ 5, 1 } } }, .crowded = false },
        .{ .others = &.{ crossing, .{ .a = .{ 3 + ZONE / 2, -1 }, .b = .{ 5 + ZONE / 2, 1 } } }, .crowded = true },
        .{ .others = &.{ crossing, .{ .a = .{ 4 - 1e-9, -1 }, .b = .{ 4 + 1e-9, 1 } } }, .crowded = true },
        // Two on it that start there, and one that starts a zone past it
        .{ .others = &.{ .{ .a = .{ 4, 0 }, .b = .{ 4, 1 } }, .{ .a = .{ 4, 0 }, .b = .{ 5, -1 } } }, .crowded = false },
        .{ .others = &.{ crossing, .{ .a = .{ 4, -ZONE }, .b = .{ 5, 1 } } }, .crowded = true },
        // One beside the other that ends short of it
        .{ .others = &.{ crossing, .{ .a = .{ 4, 5 * ZONE }, .b = .{ 5, 1 } } }, .crowded = false },
        // At its ends: an edge that ends there with it, one that passes, one that runs along it
        .{ .others = &.{.{ .a = .{ 0, 0 }, .b = .{ 0, 1 } }}, .crowded = false },
        .{ .others = &.{ .{ .a = .{ 0, 0 }, .b = .{ 0, 1 } }, .{ .a = .{ 10, 0 }, .b = .{ 10, 1 } } }, .crowded = false },
        .{ .others = &.{.{ .a = .{ ZONE, -1 }, .b = .{ ZONE, 1 } }}, .crowded = true },
        .{ .others = &.{.{ .a = .{ 0, -1 }, .b = .{ 0, 1 } }}, .crowded = false },
        .{ .others = &.{.{ .a = .{ 0, 0 }, .b = .{ 11, ZONE } }}, .crowded = true },
        // An arc crosses it where it runs, not where the rest of its circle does
        .{ .others = &.{under}, .crowded = false },
        .{ .others = &.{ under, .{ .a = .{ foot, -1 }, .b = .{ foot, 1 } } }, .crowded = true },
        .{ .others = &.{ over, .{ .a = .{ foot, -1 }, .b = .{ foot, 1 } }, .{ .a = .{ foot + near, -1 }, .b = .{ foot + near, 1 } } }, .crowded = true },
        .{ .others = &.{ over, .{ .a = .{ foot, -1 }, .b = .{ foot, 1 } } }, .crowded = false },
    }, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var placed: [4]cells.Placed = undefined;
        // The others first, so that the chord is not the tree's first item
        for (case.others, 0..) |e, k| placed[k] = .{ .edge = e, .region = 1, .chord = false };
        placed[case.others.len] = .{ .edge = chord, .region = 0, .chord = true };
        for ([_]bool{ false, true }) |turned| {
            if (turned) placed[case.others.len].edge = chord.reversed();
            var crowded: [2]bool = .{ false, false };
            try testing.expectEqual(case.crowded, try cells.findCrowded(testing.allocator, placed[0 .. case.others.len + 1], ZONE, 1e-12, &crowded));
            try testing.expectEqual([2]bool{ case.crowded, false }, crowded);
        }
    }
}

/// How far `p` lies from edge `e`, an arc as it runs.
fn distanceTo(e: InputEdge, p: Vec2) f64 {
    const arc = e.arc orelse return incidence.segmentDistance2(e.a, e.b, p);
    const ends = @min(vec.distance2(p, e.a), vec.distance2(p, e.b));
    const start = if (arc.ccw) e.a else e.b;
    const end = if (arc.ccw) e.b else e.a;
    if (turnFrom(start, p, arc.c) > turnFrom(start, end, arc.c)) return ends;
    return @min(ends, @abs(vec.distance2(p, arc.c) - arc.r));
}

/// How far on from `a`, counter-clockwise about `c`, `b` lies.
fn turnFrom(a: Vec2, b: Vec2, c: Vec2) f64 {
    const u = vec.sub2(a, c);
    const v = vec.sub2(b, c);
    return @mod(std.math.atan2(vec.cross2(u, v), vec.dot2(u, v)), 2 * std.math.pi);
}

fn arcOf(c: Vec2, r: f64, from: f64, turn: f64) InputEdge {
    return .{
        .a = .{ c[0] + r * @cos(from), c[1] + r * @sin(from) },
        .b = .{ c[0] + r * @cos(from + turn), c[1] + r * @sin(from + turn) },
        .arc = .{ .c = c, .r = r, .ccw = turn > 0 },
    };
}

/// Edges near the chord from (0, 0) along x: lines across it and beside it, arcs whose circle passes it,
/// some where the arc runs and some where it does not, small ones about it, and ones that end with it.
fn drawBeside(random: std.Random, out: *[CROWD_MOST]InputEdge) usize {
    const count = random.intRangeAtMost(usize, 1, out.len);
    for (out[0..count]) |*e| {
        const at: Vec2 = .{ CROWD_LENGTH * (1.1 * random.float(f64) - 0.05), ZONE * (random.float(f64) - 0.5) * 4 };
        const t = 2 * std.math.pi * random.float(f64);
        const long = CROWD_LENGTH * std.math.pow(f64, 10, 2 * random.float(f64) - 2);
        e.* = switch (random.intRangeLessThan(u8, 0, 6)) {
            0, 1 => .{ .a = .{ at[0] - long * @cos(t), at[1] - long * @sin(t) }, .b = .{ at[0] + long * @cos(t), at[1] + long * @sin(t) } },
            2 => .{ .a = if (random.boolean()) .{ 0, 0 } else .{ CROWD_LENGTH, 0 }, .b = .{ at[0] + long * @cos(t), at[1] + long * @sin(t) } },
            3 => arcOf(at, ZONE * (0.5 + 8 * random.float(f64)), t, 5 * random.float(f64) + 0.2),
            else => blk: {
                // A circle through the place, its arc there or round the other side
                const c: Vec2 = .{ at[0] + long * @cos(t), at[1] + long * @sin(t) };
                break :blk arcOf(c, long, t + 2 * std.math.pi * random.float(f64), (4 * random.float(f64) + 0.5) * @as(f64, if (random.boolean()) 1 else -1));
            },
        };
    }
    return count;
}

/// Whether, along the chord, two of `edges` are within `clear` of one place of it, or one of either end
/// that does not end there with it.
fn twoAtOnce(edges: []const InputEdge, clear: f64) bool {
    const end: Vec2 = .{ CROWD_LENGTH, 0 };
    var with: [2]f64 = .{ 0, CROWD_LENGTH };
    for (edges) |e| for ([2]Vec2{ .{ 0, 0 }, end }) |p| {
        if (distanceTo(e, p) <= clear and !overlay.sameBits(e.a, p) and !overlay.sameBits(e.b, p)) return true;
    };
    for (edges) |e| for ([2]Vec2{ .{ 0, 0 }, end }, 0..) |p, side| {
        if (!overlay.sameBits(e.a, p) and !overlay.sameBits(e.b, p)) continue;
        // As far along from there as it stays near
        for (0..CROWD_SAMPLES + 1) |k| {
            const along = CROWD_LENGTH * @as(f64, @floatFromInt(k)) / CROWD_SAMPLES;
            const x = if (side == 0) along else CROWD_LENGTH - along;
            if (distanceTo(e, .{ x, 0 }) > clear) break;
            with[side] = if (side == 0) @max(with[0], x) else @min(with[1], x);
        }
    };
    if (with[0] >= with[1]) return true;
    for (0..CROWD_SAMPLES + 1) |k| {
        const x = CROWD_LENGTH * @as(f64, @floatFromInt(k)) / CROWD_SAMPLES;
        var near: usize = 0;
        for (edges) |e| {
            const ends_here = overlay.sameBits(e.a, .{ 0, 0 }) or overlay.sameBits(e.b, .{ 0, 0 }) or overlay.sameBits(e.a, end) or overlay.sameBits(e.b, end);
            if (distanceTo(e, .{ x, 0 }) > clear) continue;
            if (!ends_here and (x <= with[0] or x >= with[1])) return true;
            near += @intFromBool(!ends_here);
        }
        if (near > 1) return true;
    }
    return false;
}

test "cells: a chord among edges drawn at random is crowded where two are near it at one place by samples, and clear where none nearly are" {
    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    var told: [2]usize = .{ 0, 0 };
    var wary: usize = 0;
    for (0..CROWD_CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var edges: [CROWD_MOST]InputEdge = undefined;
        const count = drawBeside(random, &edges);
        const surely = twoAtOnce(edges[0..count], CROWD_SURELY[0] * CROWD_CLEAR);
        const free = !twoAtOnce(edges[0..count], CROWD_SURELY[1] * CROWD_CLEAR);
        if (!surely and !free) continue;
        told[@intFromBool(surely)] += 1;
        var placed: [CROWD_MOST + 1]cells.Placed = undefined;
        for (edges[0..count], 0..) |e, k| placed[k] = .{ .edge = e, .region = 1, .chord = false };
        const chord: InputEdge = .{ .a = .{ 0, 0 }, .b = .{ CROWD_LENGTH, 0 } };
        for ([_]InputEdge{ chord, chord.reversed() }) |its| {
            placed[count] = .{ .edge = its, .region = 0, .chord = true };
            var crowded: [2]bool = .{ false, false };
            errdefer std.debug.print("{any}\n", .{edges[0..count]});
            const said = try cells.findCrowded(testing.allocator, placed[0 .. count + 1], ZONE, 1e-15, &crowded);
            // How far an arc is near is taken by its circle and the directions it runs through: where
            // none is near it may still say so, seldom
            if (!surely and said and !allLines(edges[0..count])) {
                wary += 1;
            } else try testing.expectEqual(surely, said);
        }
    }
    for (told) |n| try testing.expect(n > CROWD_CASES / 10);
    try testing.expect(wary * CROWD_WARY < told[0]);
}

/// An outline drawn about the origin: corners at angles in turn, a side here and there an arc that
/// bulges out or in.
fn drawOutline(random: std.Random, out: *[COVER_EDGES[1]]InputEdge) []const InputEdge {
    const n = random.intRangeAtMost(usize, COVER_EDGES[0], COVER_EDGES[1]);
    const lines = random.boolean();
    var points: [COVER_EDGES[1]]Vec2 = undefined;
    const squash = 0.1 + random.float(f64);
    for (points[0..n], 0..) |*p, i| {
        const t = 2 * std.math.pi * (@as(f64, @floatFromInt(i)) + 0.8 * random.float(f64)) / @as(f64, @floatFromInt(n));
        const r = 1 + 2 * random.float(f64);
        p.* = .{ r * @cos(t), squash * r * @sin(t) };
    }
    for (out[0..n], 0..) |*e, i| {
        e.* = .{ .a = points[i], .b = points[(i + 1) % n] };
        if (lines or random.float(f64) < 0.6) continue;
        // The centre off the side's middle by a share of it: up to a half circle, out or in
        const long = vec.distance2(e.a, e.b);
        const out_by = long * (0.02 + 2 * random.float(f64));
        const ccw = random.boolean();
        const left = vec.scale2(vec.perp2(vec.sub2(e.b, e.a)), 1 / long);
        const c = vec.addScaled2(vec.scale2(vec.add2(e.a, e.b), 0.5), left, if (ccw) out_by else -out_by);
        e.arc = .{ .c = c, .r = vec.distance2(c, e.a), .ccw = ccw };
    }
    return out[0..n];
}

test "cells: an outline is covered where every point in it is nearer than the reach by samples, and never where one is farther" {
    var prng = std.Random.DefaultPrng.init(11);
    const random = prng.random();
    var told: [2]usize = .{ 0, 0 };
    for (0..COVER_CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var buffer: [COVER_EDGES[1]]InputEdge = undefined;
        const edges = drawOutline(random, &buffer);
        var deepest: f64 = 0;
        for (0..COVER_SAMPLES) |i| for (0..COVER_SAMPLES) |j| {
            const share: Vec2 = .{ (@as(f64, @floatFromInt(i)) + 0.5) / COVER_SAMPLES, (@as(f64, @floatFromInt(j)) + 0.5) / COVER_SAMPLES };
            const p: Vec2 = .{ 8 * share[0] - 4, 8 * share[1] - 4 };
            if (!holds(edges, p)) continue;
            var least = std.math.inf(f64);
            for (edges) |e| least = @min(least, distanceTo(e, p));
            deepest = @max(deepest, least);
        };
        for ([_]f64{ 0.3, 0.9, 0.99, 1.3, 2, 8 }) |by| {
            const reach = by * deepest;
            if (reach < 100 * ZONE) continue;
            const covered = try cells.coversAll(testing.allocator, edges, ZONE, reach);
            errdefer std.debug.print("{any}\nreach {d}, deepest {d}\n", .{ edges, reach, deepest });
            if (deepest > COVER_SURELY[1] * reach) {
                try testing.expect(!covered);
                told[0] += 1;
            } else if (deepest < COVER_SURELY[0] * reach and allLines(edges)) {
                try testing.expect(covered);
                told[1] += 1;
            }
        }
    }
    for (told) |n| try testing.expect(n > COVER_CASES / 10);
}

/// Whether `edges` are all lines. An arc is asked at its ends alone, and a point outside by its whole
/// circle: what that says of an outline with one errs on the side of not covered.
fn allLines(edges: []const InputEdge) bool {
    for (edges) |e| if (e.arc != null) return false;
    return true;
}

test "cells: two edges are one where their ends are, either way round, and both straight or of one circle run one way" {
    const rounding = 1e-9;
    const a: Vec2 = .{ 3, 4 };
    const b: Vec2 = .{ -4, 3 };
    const off: Vec2 = .{ 3, 4 + 1e-6 };
    const near: Vec2 = .{ 3, 4 + 1e-10 };
    const circle: overlay.Arc = .{ .c = .{ 0, 0 }, .r = 5, .ccw = true };
    const arc: InputEdge = .{ .a = a, .b = b, .arc = circle };
    const Case = struct { y: InputEdge, same: bool };
    for ([_]Case{
        .{ .y = .{ .a = a, .b = b }, .same = true },
        .{ .y = .{ .a = near, .b = b }, .same = true },
        .{ .y = .{ .a = off, .b = b }, .same = false },
        .{ .y = .{ .a = b, .b = off }, .same = false },
        .{ .y = .{ .a = a, .b = off }, .same = false },
        .{ .y = .{ .a = off, .b = a }, .same = false },
        .{ .y = arc, .same = false },
    }) |case| {
        const x: InputEdge = .{ .a = a, .b = b };
        for ([_]InputEdge{ x, x.reversed() }) |one| for ([_]InputEdge{ case.y, case.y.reversed() }) |two| {
            try testing.expectEqual(case.same, cells.sameEdge(one, two, rounding));
            try testing.expectEqual(case.same, cells.sameEdge(two, one, rounding));
        };
    }
    for ([_]Case{
        .{ .y = arc, .same = true },
        .{ .y = .{ .a = a, .b = b, .arc = .{ .c = circle.c, .r = circle.r, .ccw = false } }, .same = false },
        .{ .y = .{ .a = a, .b = b, .arc = .{ .c = .{ 0, 1e-6 }, .r = circle.r, .ccw = true } }, .same = false },
        .{ .y = .{ .a = a, .b = b, .arc = .{ .c = circle.c, .r = 5.5, .ccw = true } }, .same = false },
        .{ .y = .{ .a = a, .b = off, .arc = circle }, .same = false },
    }) |case| for ([_]InputEdge{ arc, arc.reversed() }) |one| for ([_]InputEdge{ case.y, case.y.reversed() }) |two| {
        try testing.expectEqual(case.same, cells.sameEdge(one, two, rounding));
    };
}
