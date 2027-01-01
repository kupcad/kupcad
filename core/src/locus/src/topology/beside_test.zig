//! Bodies side by side in one (`beside.place`): every kind of body, valid as each was, its
//! measures their sum, faces where `first_face` says, tags naming the rows they named.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("../measure/mass.zig");
const pipeline_test = @import("../boolean/pipeline_test.zig");
const Body = @import("body.zig").Body;
const beside = @import("beside.zig");
const check = @import("check.zig");

const tol = Tolerance.fromZone(1e-5);
const CLOSE = 1e-9;

test "beside: solids of every surface in one, each face, tag and measure its own" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();
    var made: [5]Body = undefined;
    var count: usize = 0;
    defer for (made[0..count]) |*b| b.deinit();
    for (0..made.len) |i| {
        var at_origin = switch (i) {
            0 => try pipeline_test.box(.{ 0, 0, 0 }, .{ 1, 2, 3 }),
            1 => try primitives.cylinder(allocator, tol, 1, 2, false, &diag),
            2 => try primitives.cone(allocator, tol, 1, 0.5, 2, false, &diag),
            3 => try primitives.sphere(allocator, tol, 1, &diag),
            else => Body.empty(allocator, tol),
        };
        defer at_origin.deinit();
        made[i] = try transform.transform(allocator, &at_origin, &mat.Affine.translate(.{ 5 * @as(f64, @floatFromInt(i)), 0, 0 }), .{}, &diag);
        count += 1;
        // A name for each face, and one split from it
        for (made[i].faces.items, 0..) |*f, k| {
            const name = try made[i].tags.named(allocator, @intCast(i + 1), @intCast(k));
            f.tag = if (k == 0) try made[i].tags.split(allocator, 9, name) else name;
        }
    }
    // The empty body among them, not last
    const list = [_]*const Body{ &made[0], &made[4], &made[1], &made[2], &made[3], &made[0] };
    var first: [list.len]u32 = undefined;
    // The first twice: nothing here asks where the bodies lie
    var one = try beside.place(allocator, list[0..5], tol, first[0..5]);
    defer one.deinit();
    var report = try check.run(allocator, &one, .global);
    defer report.deinit(allocator);
    try testing.expectEqual(@as(?@TypeOf(report.first().?), null), report.first());
    var volume: f64 = 0;
    var area: f64 = 0;
    for (list[0..5], first[0..5]) |body, at| {
        const m = try mass.mass(body, .{}, &diag);
        volume += m.volume;
        area += m.area;
        for (body.faces.items, 0..) |f, i| {
            const g = one.faces.items[at + i];
            try testing.expectEqualDeep(body.geometry.surface(f.surface), one.geometry.surface(g.surface));
            var row = body.tags.row(f.tag).?;
            var there = one.tags.row(g.tag).?;
            try testing.expectEqual(row.op, there.op);
            if (row.source == .split) {
                row = body.tags.row(row.source.split).?;
                there = one.tags.row(there.source.split).?;
            }
            try testing.expectEqual(row, there);
        }
    }
    const m = try mass.mass(&one, .{}, &diag);
    try testing.expectApproxEqAbs(volume, m.volume, CLOSE);
    try testing.expectApproxEqAbs(area, m.area, CLOSE);
    try testing.expectEqual(@as(usize, 4), one.counts().shells);
    // Copied twice as well as once
    var twice = try beside.place(allocator, &list, tol, &first);
    defer twice.deinit();
    try testing.expectEqual(one.faces.items.len, @as(usize, first[5]));
}

test "beside: sheets make a sheet, no bodies an empty one, and a face without a name stays without one" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();
    var none = try beside.place(allocator, &.{}, tol, &.{});
    defer none.deinit();
    try testing.expect(none.isEmpty());
    var left = try primitives.polygon(allocator, tol, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } }, &diag);
    defer left.deinit();
    var right = try primitives.polygon(allocator, tol, &.{ .{ 5, 0 }, .{ 6, 0 }, .{ 5, 1 } }, &diag);
    defer right.deinit();
    left.faces.items[0].tag = try left.tags.named(allocator, 1, 1);
    right.faces.items[0].tag = .untagged;
    var first: [2]u32 = undefined;
    var one = try beside.place(allocator, &.{ &left, &right }, tol, &first);
    defer one.deinit();
    try testing.expectEqual(.sheet, one.kind);
    try testing.expect(one.tags.row(one.faces.items[first[0]].tag) != null);
    try testing.expectEqual(.untagged, one.faces.items[first[1]].tag);
    var report = try check.run(allocator, &one, .global);
    defer report.deinit(allocator);
    try testing.expect(report.ok());
}
