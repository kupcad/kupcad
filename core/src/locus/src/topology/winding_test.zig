//! How a loop winds about a point of its face's UV (`winding.about`), against answers found another
//! way: an ellipse's equation, a dense polygon, a count of whole turns.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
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
