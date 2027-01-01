//! Contours at a resolution, containment with the outline's tolerance, convexity, and the
//! hull of sketches.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("../measure/mass.zig");
const boolean = @import("boolean.zig");
const query = @import("query.zig");
const hull = @import("hull.zig");
const offset = @import("offset.zig");
const Body = @import("../topology/body.zig").Body;
const Vec2 = vec.Vec2;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;

/// Rounded rectangles for the containment tests about a vertex's height: width, height and
/// corner radius, each from the origin (the corners' arcs start and end at heights a line
/// ends at too: 4 × 3 with corners of 0.5 is the audit's, 2026-11-22).
const ROUNDED = [_][3]f64{ .{ 4, 3, 0.5 }, .{ 4, 3, 0.1 }, .{ 4, 3, 0.3 }, .{ 4, 3, 0.7 }, .{ 10, 6, 1.5 } };
/// How far beside a vertex, at its height and at the doubles next above and below it, the
/// containment is asked.
const BESIDE = [_]f64{ 0.25, 1, 3, 10 };
/// A point this near the outline is left out: its closed form is rounding's.
const OUTLINE_CLEAR: f64 = 1e-9;
/// The convexity family's pentagons: the top corner at (2, 3 − dent) turns right by about
/// `dent` as a sine, within the angular tolerance's 1 − cos (9.7e-5), past it and within
/// its sine (0.014), and past that; each in place and 3e5 out.
const DENTS = [_]struct { dent: f64, convex: bool }{ .{ .dent = 5e-5, .convex = true }, .{ .dent = 1e-3, .convex = true }, .{ .dent = 1e-2, .convex = true }, .{ .dent = 5e-2, .convex = false } };
/// How far from the centre of a disc of radius 1.5 the line lies that cuts it.
const CUT_DISTANCES = [_]f64{ -0.7, 0, 0.9 };
const DENT_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -3e5 } };

/// The hull test of audit W's W4: a convex side of ten points 1 apart, these many zones
/// up, under a top 50 up (the side's lowest point its second); a quarter turn moved the
/// ring's least point, where it starts, from the side's end to its lowest point.
const HULL_SIDE = [_]f64{ 0.0, -0.3855, -0.3095, -0.1403, 0.0501, 0.3929, 0.952, 1.6626, 2.4414, 3.4089 };
const HULL_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -2e5 } };

test "contours: a square is its corners, a circle its segments at the resolution, a hole runs clockwise" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sq = try primitives.square(testing.allocator, tol, 4, 3, false, &diag);
    defer sq.deinit();
    var outline = try query.contours(testing.allocator, &sq, .{}, &diag);
    defer outline.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), outline.count());
    try testing.expectEqual(@as(usize, 4), outline.contour(0).len);

    var disc = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer disc.deinit();
    var rim = try query.contours(testing.allocator, &disc, .{ .segments = 64 }, &diag);
    defer rim.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 64), rim.contour(0).len);
    for (rim.contour(0)) |p| try testing.expectApproxEqAbs(@as(f64, 2), vec.length2(p), 1e-12);
    // Counter-clockwise: the second point is above the first (which is at angle 0)
    try testing.expect(rim.contour(0)[1][1] > 0);

    var small = try primitives.circle(testing.allocator, tol, 1, &diag);
    defer small.deinit();
    var hole = try transform.transform(testing.allocator, &small, &mat.Affine.translate(.{ 2, 1.5, 0 }), .{}, &diag);
    defer hole.deinit();
    var pierced = try boolean.boolean(testing.allocator, &.{ &sq, &hole }, .difference, .{}, &diag);
    defer pierced.deinit();
    var both = try query.contours(testing.allocator, &pierced, .{ .segments = 16 }, &diag);
    defer both.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), both.count());
    try testing.expectEqual(@as(usize, 16), both.contour(1).len);
    // The hole's polyline runs clockwise: negative area by the shoelace
    const ring = both.contour(1);
    var area: f64 = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        area += p[0] * q[1] - q[0] * p[1];
    }
    try testing.expect(area < 0);
}

test "outlines: a circle is two exact half turns, a hole's arcs run clockwise, a stadium's lines are lines" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var disc = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer disc.deinit();
    var rim = try query.outlines(testing.allocator, &disc, .{ .segments = 64 }, &diag);
    defer rim.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), rim.count());
    try testing.expectEqual(@as(usize, 2), rim.contour(0).len);
    for (rim.arcsOf(0)) |arc| {
        try testing.expect(arc.?.ccw);
        try testing.expectEqual(@as(f64, PI), arc.?.angle);
        try testing.expectEqual(@as(f64, 2), arc.?.r);
        try testing.expectEqual(Vec2{ 0, 0 }, arc.?.c);
    }

    var sq = try primitives.square(testing.allocator, tol, 8, 6, false, &diag);
    defer sq.deinit();
    var small = try primitives.circle(testing.allocator, tol, 1, &diag);
    defer small.deinit();
    var hole = try transform.transform(testing.allocator, &small, &mat.Affine.translate(.{ 2, 1.5, 0 }), .{}, &diag);
    defer hole.deinit();
    var pierced = try boolean.boolean(testing.allocator, &.{ &sq, &hole }, .difference, .{}, &diag);
    defer pierced.deinit();
    var both = try query.outlines(testing.allocator, &pierced, .{}, &diag);
    defer both.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), both.count());
    try testing.expectEqual(@as(usize, 4), both.contour(0).len);
    for (both.arcsOf(0)) |arc| try testing.expectEqual(@as(?query.OutlineArc, null), arc);
    try testing.expectEqual(@as(usize, 2), both.contour(1).len);
    for (both.arcsOf(1)) |arc| {
        try testing.expect(!arc.?.ccw);
        try testing.expectEqual(@as(f64, PI), arc.?.angle);
        try testing.expectEqual(Vec2{ 2, 1.5 }, arc.?.c);
    }

    // A stadium (a 4 by 2 rectangle with half-discs at its ends): the half-disc an arc
    // crossing its circle's seam was split at it, so the arcs' angles sum to a turn
    const stadium = [_]primitives.OutlineEdge{
        .{ .a = .{ -2, -1 }, .b = .{ 2, -1 } },
        .{ .a = .{ 2, -1 }, .b = .{ 2, 1 }, .arc = .{ .c = .{ 2, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ 2, 1 }, .b = .{ -2, 1 } },
        .{ .a = .{ -2, 1 }, .b = .{ -2, -1 }, .arc = .{ .c = .{ -2, 0 }, .r = 1, .ccw = true } },
    };
    var slot = try primitives.outlines(testing.allocator, tol, &.{&stadium}, &diag);
    defer slot.deinit();
    var ring = try query.outlines(testing.allocator, &slot, .{}, &diag);
    defer ring.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), ring.count());
    var lines: usize = 0;
    var swept: f64 = 0;
    for (ring.arcsOf(0)) |maybe| {
        if (maybe) |arc| {
            try testing.expect(arc.ccw);
            swept += arc.angle;
        } else lines += 1;
    }
    try testing.expectEqual(@as(usize, 2), lines);
    try testing.expectApproxEqAbs(2 * PI, swept, 1e-12);
    // The same loop as chords has the grid's points along the arcs
    var chorded = try query.contours(testing.allocator, &slot, .{ .segments = 8 }, &diag);
    defer chorded.deinit(testing.allocator);
    try testing.expect(chorded.contour(0).len > ring.contour(0).len);
}

test "contains: inside, outside, in a hole, and on an outline within the tolerance" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sq = try primitives.square(testing.allocator, tol, 10, 10, false, &diag);
    defer sq.deinit();
    var disc = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer disc.deinit();
    var hole = try transform.transform(testing.allocator, &disc, &mat.Affine.translate(.{ 5, 5, 0 }), .{}, &diag);
    defer hole.deinit();
    var pierced = try boolean.boolean(testing.allocator, &.{ &sq, &hole }, .difference, .{}, &diag);
    defer pierced.deinit();
    try testing.expect(try query.contains(&pierced, .{ 1, 1 }, 1e-9, &diag));
    try testing.expect(!try query.contains(&pierced, .{ 11, 1 }, 1e-9, &diag));
    try testing.expect(!try query.contains(&pierced, .{ 5, 5 }, 1e-9, &diag));
    try testing.expect(try query.contains(&pierced, .{ 5, 7 }, 1e-9, &diag));
    // Just inside the hole: on its rim within a loose tolerance, in it within a tight one
    try testing.expect(try query.contains(&pierced, .{ 5, 6.9995 }, 1e-3, &diag));
    try testing.expect(!try query.contains(&pierced, .{ 5, 6.9995 }, 1e-6, &diag));
    try testing.expect(try query.contains(&pierced, .{ 10.0005, 3 }, 1e-3, &diag));
    try testing.expect(try query.contains(&disc, .{ 1.9, 0 }, 1e-9, &diag));
    try testing.expect(!try query.contains(&disc, .{ 2.1, 0 }, 1e-9, &diag));
}

test "convex: a square and a disc are, an L and a pierced plate are not" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sq = try primitives.square(testing.allocator, tol, 4, 3, false, &diag);
    defer sq.deinit();
    try testing.expect(try query.isConvex(&sq, &diag));
    var disc = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer disc.deinit();
    try testing.expect(try query.isConvex(&disc, &diag));
    var ell = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 1 }, .{ 1, 1 }, .{ 1, 4 }, .{ 0, 4 } }, &diag);
    defer ell.deinit();
    try testing.expect(!try query.isConvex(&ell, &diag));
    var hole = try transform.transform(testing.allocator, &disc, &mat.Affine.translate(.{ 2, 1.5, 0 }), .{}, &diag);
    defer hole.deinit();
    var inner = try primitives.circle(testing.allocator, tol, 1, &diag);
    defer inner.deinit();
    var small = try transform.transform(testing.allocator, &inner, &mat.Affine.translate(.{ 2, 1.5, 0 }), .{}, &diag);
    defer small.deinit();
    var pierced = try boolean.boolean(testing.allocator, &.{ &sq, &small }, .difference, .{}, &diag);
    defer pierced.deinit();
    try testing.expect(!try query.isConvex(&pierced, &diag));
    // A square less a disc at its corner: the concave arc makes it not convex
    var bitten = try boolean.boolean(testing.allocator, &.{ &sq, &disc }, .difference, .{}, &diag);
    defer bitten.deinit();
    try testing.expect(!try query.isConvex(&bitten, &diag));
}

test "hull: of two squares apart, of a disc (the disc), and of points on a line is refused" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var a = try primitives.square(testing.allocator, tol, 2, 2, false, &diag);
    defer a.deinit();
    var b = try transform.transform(testing.allocator, &a, &mat.Affine.translate(.{ 5, 1, 0 }), .{}, &diag);
    defer b.deinit();
    var both = try hull.hull(testing.allocator, &.{ &a, &b }, .{}, &diag);
    defer both.deinit();
    try testing.expectEqual(@as(usize, 6), both.counts().edges);
    try testing.expectApproxEqRel(@as(f64, 16), (try mass.mass(&both, .{}, &diag)).area, 1e-12);
    try testing.expect(try query.isConvex(&both, &diag));

    var disc = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer disc.deinit();
    // Its arcs kept: the disc itself, its two halves (hull_test.zig turns it)
    var same = try hull.hull(testing.allocator, &.{&disc}, .{}, &diag);
    defer same.deinit();
    try testing.expectEqual(@as(usize, 2), same.counts().edges);
    try testing.expectApproxEqRel(4 * PI, (try mass.mass(&same, .{}, &diag)).area, 1e-12);

    const ring = try hull.hullOf(testing.allocator, &.{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 2 }, .{ 3, 3 } });
    defer testing.allocator.free(ring);
    try testing.expectEqual(@as(usize, 2), ring.len);
}

test "convex: a corner turning right within the angular tolerance, by its sine, goes straight on, turned, mirrored and far out" {
    // The audit of 2026-12-06 (area D, health H1): the corner test compared the tangents'
    // cross, a sine, with the angular tolerance's 1 − cos, so a corner turning right by a
    // sine of 1e-3, well within the tolerance's 0.8°, made the sketch not convex
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (DENTS) |case| for (DENT_SHIFTS) |shift| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        const corners = [5]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 2, 3 - case.dent }, .{ 0, 3 } };
        var points: [5]Vec2 = undefined;
        for (corners, &points) |c, *q| q.* = vec.add2(placed(c, quarter, mirrored), shift);
        var pentagon = try primitives.polygon(testing.allocator, tol, &points, &diag);
        defer pentagon.deinit();
        testing.expectEqual(case.convex, try query.isConvex(&pentagon, &diag)) catch |err| {
            std.debug.print("dent {e}, shift {any}, quarter {d}, mirrored {}\n", .{ case.dent, shift, quarter, mirrored });
            return err;
        };
    };
}

test "query: a sketch with a reflex cusp is not convex: an arc ending tangent to a line, turning back" {
    // 2026-11-14 (found beside the offset's cusp): a 270° arc about (0, 1) from (0, 0) to
    // (−1, 1), counter-clockwise, then lines round to (2, 0) and back to (0, 0), arriving
    // along −x where the arc leaves along +x: the tangents' cross is 0, which the corner
    // test took for a turn left; the curves' order says it turns right, a half turn
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const arc: primitives.OutlineArc = .{ .c = .{ 0, 1 }, .r = 1, .ccw = true };
    var cusp = try primitives.outlines(testing.allocator, tol, &.{&.{
        .{ .a = .{ 0, 0 }, .b = .{ -1, 1 }, .arc = arc },
        .{ .a = .{ -1, 1 }, .b = .{ -1, -1 } },
        .{ .a = .{ -1, -1 }, .b = .{ 2, -1 } },
        .{ .a = .{ 2, -1 }, .b = .{ 2, 0 } },
        .{ .a = .{ 2, 0 }, .b = .{ 0, 0 } },
    }}, &diag);
    defer cusp.deinit();
    try testing.expectEqual(@as(usize, 1), cusp.counts().faces);
    try testing.expect(!try query.isConvex(&cusp, &diag));
}

/// Point `p` turned `quarter` quarter turns about the origin, then mirrored in the y axis
/// when `mirrored`: exact.
fn placed(p: Vec2, quarter: usize, mirrored: bool) Vec2 {
    var q = p;
    for (0..quarter) |_| {
        // Not in place: the second coordinate reads the first
        const turned: Vec2 = .{ -q[1], q[0] };
        q = turned;
    }
    return if (mirrored) .{ -q[0], q[1] } else q;
}

/// The rounded rectangle `shape` (`ROUNDED`'s) as an outline, placed.
fn roundedOutline(shape: [3]f64, quarter: usize, mirrored: bool) [8]primitives.OutlineEdge {
    const w = shape[0];
    const h = shape[1];
    const r = shape[2];
    const corners = [4]Vec2{ .{ w - r, r }, .{ w - r, h - r }, .{ r, h - r }, .{ r, r } };
    // Each corner's arc from its start to its end, counter-clockwise, then the side to the next
    const starts = [4]Vec2{ .{ w - r, 0 }, .{ w, h - r }, .{ r, h }, .{ 0, r } };
    const ends = [4]Vec2{ .{ w, r }, .{ w - r, h }, .{ 0, h - r }, .{ r, 0 } };
    var edges: [8]primitives.OutlineEdge = undefined;
    for (0..4) |k| {
        edges[2 * k] = .{ .a = placed(starts[k], quarter, mirrored), .b = placed(ends[k], quarter, mirrored), .arc = .{ .c = placed(corners[k], quarter, mirrored), .r = r, .ccw = !mirrored } };
        edges[2 * k + 1] = .{ .a = placed(ends[k], quarter, mirrored), .b = placed(starts[(k + 1) % 4], quarter, mirrored) };
    }
    return edges;
}

/// How far `p` is outside the rounded rectangle `shape` (negative inside): the closed form.
fn roundedDistance(shape: [3]f64, p: Vec2) f64 {
    const r = shape[2];
    const qx = @abs(p[0] - shape[0] / 2) - (shape[0] / 2 - r);
    const qy = @abs(p[1] - shape[1] / 2) - (shape[1] / 2 - r);
    return vec.length2(.{ @max(qx, 0), @max(qy, 0) }) + @min(@max(qx, qy), 0) - r;
}

test "contains: a point at a vertex's height, beside it, is in a rounded rectangle just when its closed form says" {
    // The audit of 2026-11-22: an arc's ends' heights were the circle's at the ends' angles,
    // a line's its vertex's own, a rounding apart about half the time (0.5 + 0.5·sin π is
    // the double above 0.5), so at a vertex's height the left side and the corner's arc
    // each counted the vertex, and (−1, 0.5) was in the rectangle
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (ROUNDED) |shape| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        const edges = roundedOutline(shape, quarter, mirrored);
        var sheet = try primitives.outlines(testing.allocator, tol, &.{&edges}, &diag);
        defer sheet.deinit();
        const w = shape[0];
        const h = shape[1];
        const r = shape[2];
        const vertices = [8]Vec2{ .{ w - r, 0 }, .{ w, r }, .{ w, h - r }, .{ w - r, h }, .{ r, h }, .{ 0, h - r }, .{ 0, r }, .{ r, 0 } };
        for (vertices) |v| for (BESIDE) |k| for ([_]f64{ -k, k }) |dx| for ([_]f64{ -1, 0, 1 }) |dy| for ([_]bool{ false, true }) |along_y| {
            // Beside the vertex along x and along y, so that every placement asks at a
            // vertex's own height
            const step: Vec2 = if (along_y) .{ 0, dx } else .{ dx, 0 };
            var p = vec.add2(v, step);
            const k_axis: usize = if (along_y) 0 else 1;
            if (dy != 0) p[k_axis] = std.math.nextAfter(f64, p[k_axis], if (dy > 0) std.math.inf(f64) else -std.math.inf(f64));
            const d = roundedDistance(shape, p);
            if (@abs(d) < OUTLINE_CLEAR) continue;
            errdefer std.debug.print("{any}, quarter turns {d}, mirrored {}: the point {any}, {e} outside\n", .{ shape, quarter, mirrored, p, d });
            try testing.expectEqual(d < 0, try query.contains(&sheet, placed(p, quarter, mirrored), 0, &diag));
        };
    };
}

test "hull: a convex side's points merge into as many edges whatever the ring's start, turned a quarter, mirrored and far out (audit W, W4)" {
    // The ring starts at its least point by x then y, which a quarter turn moves from the
    // side's end to its lowest point; merged greedily from there, the side kept 5, 5, 5 and
    // 6 edges by quarter turns. The cycle's pieces are decided over every start now
    var want: ?usize = null;
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (HULL_SHIFTS) |shift| {
        errdefer std.debug.print("quarter {d}, mirrored {}, shift {any}\n", .{ quarter, mirrored, shift });
        var pts: [HULL_SIDE.len + 2]Vec2 = undefined;
        for (HULL_SIDE, 0..) |y, i| pts[i] = .{ @floatFromInt(i), y * tol.zone };
        pts[HULL_SIDE.len] = .{ @floatFromInt(HULL_SIDE.len - 1), 50 };
        pts[HULL_SIDE.len + 1] = .{ 0, 50 };
        for (&pts) |*p| {
            if (mirrored) p[0] = -p[0];
            for (0..quarter) |_| {
                const was = p.*;
                p.* = .{ -was[1], was[0] };
            }
            p.* = .{ p[0] + shift[0], p[1] + shift[1] };
        }
        const ring = try hull.hullOf(testing.allocator, &pts);
        defer testing.allocator.free(ring);
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var sheet = try primitives.polygon(testing.allocator, tol, ring, &diag);
        defer sheet.deinit();
        const edges = sheet.counts().edges;
        if (want) |w| try testing.expectEqual(w, edges) else want = edges;
    };
    // The top's three edges and the side's two, the fewest its points allow
    try testing.expectEqual(@as(usize, 5), want.?);
}

/// The signed area of a contour with its arcs, positive run counter-clockwise.
fn signedArea(outline: *const query.Outlines, i: usize) f64 {
    const points = outline.contour(i);
    var sum: f64 = 0;
    for (points, outline.arcsOf(i), 0..) |p, maybe, k| {
        sum += p[0] * points[(k + 1) % points.len][1] - p[1] * points[(k + 1) % points.len][0];
        if (maybe) |arc| sum += (if (arc.ccw) arc.r * arc.r else -arc.r * arc.r) * (arc.angle - @sin(arc.angle));
    }
    return sum / 2;
}

test "query: a sheet that faces down (mirrored in z, turned over) has the outlines, the convexity and the hull of one that faces up; a tilted one is refused by all, not flattened" {
    // The loops of a face that faces down run clockwise seen from above: a disc with a square
    // hulled to 8.4 for 22.24 (its arcs taken for concave), and was not convex; its outlines
    // ran the wrong way round (find lw)
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const side = 6.0;
    const r = 1.5;
    var plate = try primitives.square(allocator, tol, side, side, true, &diag);
    defer plate.deinit();
    var disc = try primitives.circle(allocator, tol, r, &diag);
    defer disc.deinit();
    var ring = try boolean.boolean(allocator, &.{ &plate, &disc }, .difference, .{}, &diag);
    defer ring.deinit();
    // Past a square's side, so that its arc is on the hull: the half disc and two tangents
    const far = 5.0;
    var beside = try transform.transform(allocator, &disc, &mat.Affine.translate(.{ far, 0, 0 }), .{}, &diag);
    defer beside.deinit();
    var together = try hull.hull(allocator, &.{ &plate, &beside }, .{}, &diag);
    defer together.deinit();
    const want = (try mass.mass(&together, .{}, &diag)).area;
    // Discs cut by a line: an arc, or a chain of them over the circle's seam, and no whole circle
    var cuts: [CUT_DISTANCES.len]Body = undefined;
    for (&cuts, CUT_DISTANCES, 0..) |*cut, at, k| {
        errdefer for (cuts[0..k]) |*c| c.deinit();
        var half = try transform.transform(allocator, &plate, &mat.Affine.translate(.{ at + side / 2, 0, 0 }), .{}, &diag);
        defer half.deinit();
        cut.* = try boolean.boolean(allocator, &.{ &disc, &half }, .intersection, .{}, &diag);
    }
    defer for (&cuts) |*c| c.deinit();
    const over = [_]mat.Affine{ .identity, mat.Affine.mirror(vec.Z3), mat.Affine.rotate(vec.X3, PI), mat.Affine.rotate(vec.Y3, PI).compose(&mat.Affine.rotate(vec.Z3, 0.3)) };
    for (over, 0..) |move, m| {
        errdefer std.debug.print("move {d}: {f}\n", .{ m, diag });
        var ring_moved = try transform.transform(allocator, &ring, &move, .{}, &diag);
        defer ring_moved.deinit();
        var outline = try query.outlines(allocator, &ring_moved, .{}, &diag);
        defer outline.deinit(allocator);
        try testing.expectEqual(@as(usize, 2), outline.count());
        try testing.expectApproxEqAbs(side * side, signedArea(&outline, 0), 1e-9);
        try testing.expectApproxEqAbs(-PI * r * r, signedArea(&outline, 1), 1e-9);
        try testing.expect(!try query.isConvex(&ring_moved, &diag));

        var plate_moved = try transform.transform(allocator, &plate, &move, .{}, &diag);
        defer plate_moved.deinit();
        var beside_moved = try transform.transform(allocator, &beside, &move, .{}, &diag);
        defer beside_moved.deinit();
        try testing.expect(try query.isConvex(&plate_moved, &diag));
        try testing.expect(try query.isConvex(&beside_moved, &diag));
        var joined = try hull.hull(allocator, &.{ &plate_moved, &beside_moved }, .{}, &diag);
        defer joined.deinit();
        try testing.expectApproxEqAbs(want, (try mass.mass(&joined, .{}, &diag)).area, 1e-9);
        for (&cuts, CUT_DISTANCES) |*cut, at| {
            var cut_moved = try transform.transform(allocator, cut, &move, .{}, &diag);
            defer cut_moved.deinit();
            var hulled = try hull.hull(allocator, &.{&cut_moved}, .{}, &diag);
            defer hulled.deinit();
            // The circle's part past the line `at` from its centre, which is convex
            const half_turn = std.math.acos(at / r);
            try testing.expectApproxEqAbs(r * r * half_turn - at * @sqrt(r * r - at * at), (try mass.mass(&hulled, .{}, &diag)).area, 1e-9);
        }
        // Corners turning the other way are told as they are facing up
        for (DENTS) |case| {
            var house = try primitives.polygon(allocator, tol, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 2, 3 - case.dent }, .{ 0, 3 } }, &diag);
            defer house.deinit();
            var house_moved = try transform.transform(allocator, &house, &move, .{}, &diag);
            defer house_moved.deinit();
            try testing.expectEqual(case.convex, try query.isConvex(&house_moved, &diag));
        }
    }
    for ([_]f64{ 0.46, 1e-5 }) |angle| {
        var tilted = try transform.transform(allocator, &plate, &mat.Affine.rotate(vec.X3, angle), .{}, &diag);
        defer tilted.deinit();
        try testing.expectError(error.NotRepresentable, query.outlines(allocator, &tilted, .{}, &diag));
        try testing.expectError(error.NotRepresentable, query.isConvex(&tilted, &diag));
        try testing.expectError(error.NotRepresentable, query.contains(&tilted, .{ 0, 0 }, 0, &diag));
        try testing.expectError(error.NotRepresentable, query.boundaryDistance(&tilted, .{ 0, 0 }, &diag));
        try testing.expectError(error.NotRepresentable, hull.hull(allocator, &.{&tilted}, .{}, &diag));
        try testing.expectError(error.NotRepresentable, offset.offset(allocator, &tilted, 1, .round, 2, .{}, &diag));
        try testing.expectError(error.NotRepresentable, boolean.boolean(allocator, &.{ &plate, &tilted }, .difference, .{}, &diag));
        diag.clear();
    }
}
