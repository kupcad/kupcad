//! Which faces of a mesh `neighbours.zig` hands to the rules of `walls.zig`, and how near they
//! must be: on faces laid by hand (`walls_rules_test.Scene`).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const neighbours = @import("neighbours.zig");
const walls = @import("walls.zig");
const Scene = @import("walls_rules_test.zig").Scene;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Frame = geometry.Frame;
const Neighbours = neighbours.Neighbours;

const PI = std.math.pi;
/// The chords of a turned face of the tests, a step of its grid.
const STEP: f64 = PI / 8.0;
/// How far such a face may bow, about its axis and in all.
const BOW: f64 = 0.02;

/// A band of a cylinder about `frame`'s axis, from angle `from` through `count` steps, as a sheet.
fn band(scene: *Scene, frame: Frame, r: f64, from: f64, count: usize, step: f64) !void {
    const s = try scene.sheet(try scene.body.geometry.addCylinder(talloc.allocator(), .{ .frame = frame, .r = r }), true);
    s.bow = BOW;
    s.round = BOW;
    for (0..count) |k| {
        const at = from + step * @as(f64, @floatFromInt(k));
        try scene.square(.{ at, 0 }, .{ at + step, 1 }, vec.ZERO3);
    }
}

/// The pairs of the scene's sheets.
fn expectPairs(scene: *const Scene, expected: []const [2]u32) !void {
    var near = try Neighbours.init(talloc.allocator(), scene.view());
    defer near.deinit(talloc.allocator());
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(talloc.allocator());
    try near.pairs(talloc.allocator(), &pairs);
    try testing.expectEqualSlices([2]u32, expected, pairs.items);
}

/// How near the first two sheets of the scene must be.
fn reachOf(scene: *const Scene) !f64 {
    var near = try Neighbours.init(talloc.allocator(), scene.view());
    defer near.deinit(talloc.allocator());
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(talloc.allocator());
    try near.pairs(talloc.allocator(), &pairs);
    return near.reach(0, 1);
}

test "neighbours: rings about one axis are pairs where their profiles are near, not wherever one is round the other" {
    talloc.begin();
    defer talloc.end();
    // Each inside the box of the next; the third and the fourth 0.1 apart, their chords not alike
    var scene: Scene = .init();
    defer scene.deinit();
    for ([_]f64{ 1, 2, 3, 3.1, 5 }, 0..) |r, i| try band(&scene, Frame.world, r, 0.1 * @as(f64, @floatFromInt(i)), 16, STEP);
    try expectPairs(&scene, &.{.{ 2, 3 }});
    // A chord lies nearer the axis than its ends: 9.81 at the middle of 10's, 0.31 from the inner
    var wide: Scene = .init();
    defer wide.deinit();
    try band(&wide, Frame.world, 9.5, 0.1, 16, STEP);
    try band(&wide, Frame.world, 10, 0, 16, STEP);
    try expectPairs(&wide, &.{.{ 0, 1 }});
}

test "neighbours: faces about different axes are pairs by their boxes, each of an axis by itself" {
    talloc.begin();
    defer talloc.end();
    var scene: Scene = .init();
    defer scene.deinit();
    // Two rings about each of two axes, the outer ones 0.1 apart, and a third axis far off
    for ([_]f64{ 0, 4.1, 40 }) |x| for ([_]f64{ 1, 2 }) |r| try band(&scene, Frame.init(.{ x, 0, 0 }, vec.X3, vec.Z3), r, 0, 16, STEP);
    try expectPairs(&scene, &.{.{ 1, 3 }});
}

test "neighbours: two pieces of one surface that comes near itself nowhere are no pair" {
    talloc.begin();
    defer talloc.end();
    var scene: Scene = .init();
    defer scene.deinit();
    try band(&scene, Frame.world, 1, 0, 8, STEP);
    const s = try scene.sheet(scene.body.faces.items[0].surface, true);
    s.bow = BOW;
    try scene.square(.{ PI, 0 }, .{ PI + STEP, 1 }, vec.ZERO3);
    try expectPairs(&scene, &.{});
}

test "neighbours: a free-form face is a pair with itself, as it may curl back" {
    talloc.begin();
    defer talloc.end();
    var scene: Scene = .init();
    defer scene.deinit();
    const a = talloc.allocator();
    const curve = try scene.body.geometry.addEllipse(a, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = 4, .b = 1 });
    _ = try scene.sheet(try scene.body.geometry.addExtrusion(a, curve, vec.Z3), true);
    try scene.square(.{ 0, 0 }, .{ STEP, 1 }, vec.ZERO3);
    try expectPairs(&scene, &.{.{ 0, 0 }});
}

test "neighbours: two faces cut at the same angles about their axis lose alike to it, and no others" {
    talloc.begin();
    defer talloc.end();
    const Case = struct { from: f64, count: usize, step: f64 = STEP, frame: Frame = Frame.world, alike: bool };
    const lean = Frame.init(vec.ZERO3, .{ @cos(STEP), @sin(STEP), 0 }, vec.Z3);
    const back = Frame.init(vec.ZERO3, .{ @cos(STEP), @sin(STEP), 0 }, .{ 0, 0, -1 });
    const askew = Frame.init(vec.ZERO3, .{ @cos(0.4 * STEP), @sin(0.4 * STEP), 0 }, vec.Z3);
    // Through the same place, and 1.5e-5 off for every 1 along it
    const tilted = Frame.init(vec.ZERO3, vec.X3, .{ 0, 1.5e-5, 1 });
    for ([_]Case{
        .{ .from = 0, .count = 16, .alike = true },
        // Another part of the grid, from the frame turned by a step of it, and round the other way
        .{ .from = 3 * STEP, .count = 5, .alike = true },
        .{ .from = 0, .count = 7, .frame = lean, .alike = true },
        .{ .from = 0, .count = 7, .frame = back, .alike = true },
        // Half a step on, twice as fine, and from a frame between
        .{ .from = 0.5 * STEP, .count = 15, .alike = false },
        .{ .from = 0, .count = 32, .step = STEP / 2, .alike = false },
        .{ .from = 0, .count = 7, .frame = askew, .alike = false },
        .{ .from = 0, .count = 16, .frame = tilted, .alike = false },
    }) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var scene: Scene = .init();
        defer scene.deinit();
        try band(&scene, Frame.world, 1, 0, 16, STEP);
        try band(&scene, case.frame, 1.1, case.from, case.count, case.step);
        try testing.expectApproxEqAbs(if (case.alike) 0 else 2 * BOW / walls.SHARE, try reachOf(&scene), 1e-12);
    }
    // An end between two lines of the other's grid cuts what the other does not
    var scene: Scene = .init();
    defer scene.deinit();
    try band(&scene, Frame.world, 1, 0, 16, STEP);
    try band(&scene, Frame.world, 1.1, 0, 5, STEP);
    try scene.square(.{ 5 * STEP, 0 }, .{ 5.3 * STEP, 1 }, vec.ZERO3);
    try testing.expectApproxEqAbs(2 * BOW / walls.SHARE, try reachOf(&scene), 1e-12);
}
