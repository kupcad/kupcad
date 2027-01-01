//! How a loop winds about a point of its face's UV (`winding.about`), against answers found another
//! way: an ellipse's equation, a dense polygon, a count of whole turns.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const nurbs = @import("../geometry/nurbs.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const patch = @import("patch_test.zig").patch;
const Body = @import("body.zig").Body;
const winding = @import("winding.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const TURN = 2 * std.math.pi;

/// The loop's turns about `p`, null on it.
fn turns(body: *const Body, p: Vec2) !?f64 {
    const swept = try winding.about(body, body.faces.items[0].first_loop, p) orelse return null;
    const whole = @round(swept / TURN);
    try testing.expectApproxEqAbs(whole * TURN, swept, 1e-6);
    return whole;
}

test "winding: a loop with a free-form side holds what its curve does, near the tip of a thin one too" {
    // A piece of an ellipse as a rational spline, its tip anywhere in its range: a point by the tip,
    // from which a piece's ends and middle lie one way while it went round the point, was put
    // on the wrong side (the audit of 2026-11-22, kind 7, site 6, for an ellipse given as one)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var prng = std.Random.DefaultPrng.init(0x3174);
    const draw = prng.random();
    for ([_]f64{ 1, 4, 12, 100, 1000 }) |thin| for (0..12) |k| {
        const from = -0.3 - 2.5 * @as(f64, @floatFromInt(k)) / 12;
        const to = from + 3;
        var arc = try nurbs.ellipseArc(testing.allocator, vec.ZERO3, vec.X3, vec.Y3, thin, 1, from, to);
        defer arc.deinit(testing.allocator);
        var sheet = try test_bodies.curveSheet(testing.allocator, tol, arc.view(), &diag);
        defer sheet.deinit();
        const first: Vec2 = .{ thin * @cos(from), @sin(from) };
        const last: Vec2 = .{ thin * @cos(to), @sin(to) };
        const chord = vec.sub2(first, last);
        for (0..200) |_| {
            // By the rim, half of them by the tip
            const at = if (draw.boolean()) 0.3 * (2 * draw.float(f64) - 1) else from + 3 * draw.float(f64);
            const off = (2 * draw.float(f64) - 1) * std.math.pow(f64, 10, -6 * draw.float(f64));
            const p: Vec2 = .{ thin * @cos(at) * (1 + off), @sin(at) * (1 + off) };
            const side = vec.cross2(chord, vec.sub2(p, last)) / vec.length2(chord);
            if (@abs(off) < 1e-9 or @abs(side) < 1e-9) continue;
            errdefer std.debug.print("{d} to 1, from {d} to {d}, about ({d}, {d})\n", .{ thin, from, to, p[0], p[1] });
            try testing.expectEqual(@as(?f64, if (off < 0 and side > 0) 1 else 0), try turns(&sheet, p));
        }
    };
}

test "winding: a loop with a spline of many spans and uneven weights holds what a dense polygon of it does" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var prng = std.Random.DefaultPrng.init(0x5e9);
    const draw = prng.random();
    const COUNT = 8;
    const DENSE = 4000;
    var held: usize = 0;
    for (0..30) |k| {
        const degree: u8 = 2 + @as(u8, @intCast(k % 3));
        // A wave over the x axis, its weights up to a thousand apart
        var points: [COUNT]vec.Vec4 = undefined;
        for (&points, 0..) |*q, i| q.* = vec.weighted(.{ COUNT - 1 - @as(f64, @floatFromInt(i)) + 0.3 * draw.float(f64), if (i == 0 or i == COUNT - 1) 0 else 0.3 + 2 * draw.float(f64), 0 }, std.math.pow(f64, 10, 3 * draw.float(f64) * @as(f64, @floatFromInt(k % 2))));
        var knots: [COUNT + 5]f64 = undefined;
        const spans = COUNT - @as(usize, degree);
        for (knots[0 .. COUNT + degree + 1], 0..) |*t, i| t.* = @floatFromInt(@min(@max(i, degree) - degree, spans));
        const curve: nurbs.Curve = .{ .degree = degree, .knots = knots[0 .. COUNT + degree + 1], .points = &points };
        var sheet = try test_bodies.curveSheet(testing.allocator, tol, curve, &diag);
        defer sheet.deinit();
        var outline: [DENSE + 1]Vec2 = undefined;
        for (&outline, 0..) |*q, i| q.* = curve.eval(@as(f64, @floatFromInt(i)) * @as(f64, @floatFromInt(spans)) / DENSE)[0..2].*;
        for (0..60) |_| {
            const on = outline[draw.intRangeAtMost(u32, 0, DENSE)];
            const off = std.math.pow(f64, 10, -4 * draw.float(f64));
            const p: Vec2 = .{ on[0] + off * (2 * draw.float(f64) - 1), on[1] + off * (2 * draw.float(f64) - 1) };
            // The parity of the crossings of a ray along y, and how near the polygon comes
            var inside = false;
            var near = @abs(p[1]);
            for (0..DENSE + 1) |i| {
                const q = outline[i];
                const r = outline[if (i == DENSE) 0 else i + 1];
                if ((q[0] > p[0]) != (r[0] > p[0]) and q[1] + (p[0] - q[0]) * (r[1] - q[1]) / (r[0] - q[0]) > p[1]) inside = !inside;
                near = @min(near, vec.length2(vec.sub2(q, p)));
            }
            // Nearer, the polygon's chords say nothing
            if (near < 0.05) continue;
            held += @intFromBool(inside);
            errdefer std.debug.print("spline {d} about ({d}, {d})\n", .{ k, p[0], p[1] });
            try testing.expectEqual(@as(?f64, if (inside) 1 else 0), try turns(&sheet, p));
        }
    }
    try testing.expect(held > 100);
}

test "winding: a point on a side is on the loop, one beside it by little is not" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const corners = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 0, 2 } };
    var square = try primitives.polygon(testing.allocator, tol, &corners, &diag);
    defer square.deinit();
    try testing.expectEqual(null, try turns(&square, .{ 1, 0 }));
    try testing.expectEqual(null, try turns(&square, .{ 4, 1.5 }));
    for ([_]f64{ 1e-3, 1e-9, 1e-15, 1e-300 }) |off| {
        try testing.expectEqual(1, try turns(&square, .{ 1, off }));
        try testing.expectEqual(0, try turns(&square, .{ 1, -off }));
    }
    // On the line of a side, past its end
    try testing.expectEqual(0, try turns(&square, .{ 5, 0 }));
    try testing.expectEqual(0, try turns(&square, .{ -1, 2 }));
    // A spline through the point
    var arc = try nurbs.ellipseArc(testing.allocator, vec.ZERO3, vec.X3, vec.Y3, 2, 1, 0, 3);
    defer arc.deinit(testing.allocator);
    var half = try test_bodies.curveSheet(testing.allocator, tol, arc.view(), &diag);
    defer half.deinit();
    try testing.expectEqual(null, try turns(&half, arc.view().eval(0.25 * (arc.view().domain().t1 - arc.view().domain().t0))[0..2].*));
}

test "winding: the middle of a quarter disc's chord, which lies between two pieces' ends, is in the disc, whichever way the loop runs" {
    // From there the piece's ends lie opposite: which way round the chord goes the arc alone says
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const disc: primitives.OutlineArc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true };
    const edges = [_]primitives.OutlineEdge{
        .{ .a = .{ 1, 0 }, .b = .{ 0, 1 }, .arc = disc },
        .{ .a = .{ 0, 1 }, .b = .{ -1, 0 }, .arc = disc },
        .{ .a = .{ -1, 0 }, .b = .{ 0, -1 }, .arc = disc },
        .{ .a = .{ 0, -1 }, .b = .{ 1, 0 }, .arc = disc },
    };
    var sheet = try primitives.outlines(testing.allocator, tol, &.{&edges}, &diag);
    defer sheet.deinit();
    var turned = try sheet.clone(testing.allocator);
    defer turned.deinit();
    @import("check_test.zig").turnOutward(&turned);
    for ([_]Vec2{ .{ 0.5, 0.5 }, .{ -0.5, 0.5 }, .{ -0.5, -0.5 }, .{ 0.5, -0.5 } }) |p| {
        try testing.expectEqual(1, try turns(&sheet, p));
        try testing.expectEqual(-1, try turns(&turned, p));
    }
    // And of a piece of an ellipse given as a spline, halved and halved again
    for (0..16) |k| {
        const from = 0.4 * @as(f64, @floatFromInt(k));
        var arc = try nurbs.ellipseArc(testing.allocator, vec.ZERO3, vec.X3, vec.Y3, 5, 1, from, from + std.math.pi);
        defer arc.deinit(testing.allocator);
        var half = try test_bodies.curveSheet(testing.allocator, tol, arc.view(), &diag);
        defer half.deinit();
        var back = try half.clone(testing.allocator);
        defer back.deinit();
        @import("check_test.zig").turnOutward(&back);
        for ([_]f64{ 2, 4, 8 }) |parts| {
            const step = std.math.pi / parts;
            for (1..@as(usize, @intFromFloat(parts)) - 1) |i| {
                const t = from + step * @as(f64, @floatFromInt(i));
                const p: Vec2 = .{ 5 * (@cos(t) + @cos(t + step)) / 2, (@sin(t) + @sin(t + step)) / 2 };
                try testing.expectEqual(1, try turns(&half, p));
                try testing.expectEqual(-1, try turns(&back, p));
            }
        }
    }
}

test "winding: a loop whose sides miss its corners by a gap is swept across them too, whichever side it starts at" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const corners = [_]Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 0, 2 } };
    for (0..4) |k| {
        var square = try primitives.polygon(testing.allocator, tol, &corners, &diag);
        defer square.deinit();
        for (square.geometry.lines.items) |*line| line.o = vec.add(line.o, vec.scale(.{ -line.d[1], line.d[0], 0 }, 1e-3));
        const loop = square.loop(square.faces.items[0].first_loop);
        for (0..k) |_| loop.first = square.coedge(loop.first).next;
        const swept = (try winding.about(&square, square.faces.items[0].first_loop, .{ 1, 1 })).?;
        try testing.expectApproxEqAbs(TURN, swept, 1e-14);
    }
}

test "winding: a coedge starts where its first vertex is, whichever way it runs its edge" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var cylinder = try primitives.cylinder(testing.allocator, tol, 2, 3, false, &diag);
    defer cylinder.deinit();
    for (cylinder.coedges.items, 0..) |c, i| {
        const surface = cylinder.geometry.surface(cylinder.face(cylinder.loop(c.loop).face).surface);
        const uv = winding.startOf(&cylinder, .of(i));
        try testing.expect(vec.distance(surface.eval(uv[0], uv[1]), cylinder.point(cylinder.coedgeStart(.of(i)))) < 1e-14);
    }
}

test "winding: a curved face's loop by its pcurves, lines or splines, is whole turns about what it holds, and without them by its edges projected, where no side lies on the seam" {
    var prng = std.Random.DefaultPrng.init(0x77);
    const draw = prng.random();
    const whole = [_]Vec2{ .{ 0, 0 }, .{ 3.5, 0 }, .{ TURN, 0 }, .{ TURN, 2 }, .{ 3.5, 2 }, .{ 0, 2 } };
    const part = [_]Vec2{ .{ 4, 0 }, .{ 6, 0 }, .{ 6, 2 }, .{ 4, 2 } };
    const Drawn = enum { lines, splines, none };
    for ([_]bool{ true, false }) |round| for ([_]Drawn{ .lines, .splines, .none }) |drawn| {
        if (round and drawn == .none) continue;
        const loop: []const Vec2 = if (round) &whole else &part;
        const box: geometry.Box2 = .{ .min = loop[0], .max = loop[if (round) 3 else 2] };
        var body = try patch(&.{loop}, box);
        defer body.deinit();
        for (body.coedges.items) |*c| {
            const e = body.edge(c.edge);
            const line = body.geometry.lines2.items[c.pcurve.index];
            const a = line.eval(e.t0);
            const b = line.eval(e.t1);
            switch (drawn) {
                .lines => {},
                .none => c.pcurve = .none,
                .splines => c.pcurve = try body.geometry.addNurbs2(testing.allocator, .{ .degree = 1, .knots = &.{ e.t0, e.t0, (e.t0 + e.t1) / 2, e.t1, e.t1 }, .points = &.{ .{ a[0], a[1], 1 }, .{ (a[0] + b[0]) / 2, (a[1] + b[1]) / 2, 1 }, .{ b[0], b[1], 1 } } }),
            }
        }
        for (0..300) |_| {
            const off = std.math.pow(f64, 10, -5 * draw.float(f64));
            const at = loop[draw.intRangeLessThan(u32, 0, @intCast(loop.len))];
            const p: Vec2 = .{ at[0] + off * (2 * draw.float(f64) - 1), at[1] + off * (2 * draw.float(f64) - 1) };
            const inside = p[0] > box.min[0] and p[0] < box.max[0] and p[1] > box.min[1] and p[1] < box.max[1];
            if (@min(@abs(p[0] - box.min[0]), @abs(p[0] - box.max[0]), @abs(p[1] - box.min[1]), @abs(p[1] - box.max[1])) < 1e-9) continue;
            errdefer std.debug.print("{t}, about ({d}, {d})\n", .{ drawn, p[0], p[1] });
            try testing.expectEqual(@as(?f64, if (inside) 1 else 0), try turns(&body, p));
        }
    };
}

test "winding: a place on a turning surface is told by the face's box, a turn either way" {
    const cylinder: surfaces.Surface = .{ .cylinder = .{ .frame = .world, .r = 1 } };
    const torus: surfaces.Surface = .{ .torus = .{ .frame = .world, .major = 3, .minor = 1 } };
    const box: geometry.Box2 = .{ .min = .{ 6, 6 }, .max = .{ 8, 8 } };
    try testing.expectEqual(Vec2{ 1 + TURN, 1 }, winding.unwrap(cylinder, box, .{ 1, 1 }));
    try testing.expectEqual(Vec2{ 1 + TURN, 1 + TURN }, winding.unwrap(torus, box, .{ 1, 1 }));
    try testing.expectEqual(Vec2{ 7, 7 }, winding.unwrap(torus, box, .{ 7, 7 }));
    try testing.expectEqual(Vec2{ 13 - TURN, 7 }, winding.unwrap(torus, box, .{ 13, 7 }));
    // No box, no place nearer it
    try testing.expectEqual(Vec2{ 1, 1 }, winding.unwrap(torus, .empty, .{ 1, 1 }));
}
