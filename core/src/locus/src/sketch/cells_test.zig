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
            var cell = cells.Cell.init(&boundary, element, ends, region, 0, region.len - 1);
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
        var cell = cells.Cell.init(&boundary, given.element, square[0..2].*, &given.edges, 3, 1);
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
