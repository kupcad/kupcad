//! Circles welded as whole circles, centre and radius together (`weld_circles.zig`).

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const weld_circles = @import("weld_circles.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const work = @import("../work.zig");
const Round = weld_circles.Round;

const Z: f64 = 1e-5;
const tol = Tolerance.fromZone(Z);

fn at(x: f64, y: f64, r: f64) Round {
    return .{ 3 + x * Z, 4 + y * Z, 2 + r * Z };
}

/// `given`, in zones about one circle, welds to `expected`, in every order of them.
fn expectWelds(given: []const Round, expected: []const Round) !void {
    var circles: [8]Round = undefined;
    var out: [8]Round = undefined;
    const n = given.len;
    for (0..n) |turn| for ([_]bool{ false, true }) |back| {
        for (0..n) |i| {
            const k = (if (back) n - 1 - i else i) + turn;
            circles[i] = at(given[k % n][0], given[k % n][1], given[k % n][2]);
        }
        try weld_circles.weld(talloc.allocator(), circles[0..n], tol, out[0..n]);
        for (0..n) |i| {
            const k = ((if (back) n - 1 - i else i) + turn) % n;
            const e = at(expected[k][0], expected[k][1], expected[k][2]);
            for (out[i], e) |x, y| try testing.expectApproxEqAbs(y, x, 1e-6 * Z);
        }
    };
}

test "weld circles: the same within the zone all round are one circle, and one alike to none is left as it is" {
    talloc.begin();
    defer talloc.end();
    // Two at their middle, centre and radius
    try expectWelds(&.{ .{ 0, 0, 0 }, .{ 0.4, 0, 0.4 } }, &.{ .{ 0.2, 0, 0.2 }, .{ 0.2, 0, 0.2 } });
    // Within the zone in centre and in radius, and over it all round: two circles, though a third
    // beside the one is the same as it (the centres welded first moved the other by 0.45 zones)
    try expectWelds(&.{ .{ 0, 0, 0 }, .{ 0.9, 0, 0.9 }, .{ 0, 0.2, 0 } }, &.{ .{ 0, 0.1, 0 }, .{ 0.9, 0, 0.9 }, .{ 0, 0.1, 0 } });
    // Concentric circles of other radii are not touched
    try expectWelds(&.{ .{ 0, 0, 0 }, .{ 0.5, 0, 9 } }, &.{ .{ 0, 0, 0 }, .{ 0.5, 0, 9 } });
    // The two on either side each within the zone of the middle one, and of where all three stand
    try expectWelds(&.{ .{ 0, 0, 0 }, .{ 0.9, 0, 0 }, .{ 1.8, 0, 0 } }, &.{ .{ 0.9, 0, 0 }, .{ 0.9, 0, 0 }, .{ 0.9, 0, 0 } });
    // A set standing within the zone of another circle takes it in: none is left beside its like
    try expectWelds(&.{ .{ 0, 0, 0 }, .{ 0.8, 0, 0 }, .{ 0.4, 0.95, 0 } }, &.{ .{ 0.4, 0.3907894736842105, 0 }, .{ 0.4, 0.3907894736842105, 0 }, .{ 0.4, 0.3907894736842105, 0 } });
}

test "weld circles: a chain wider than one circle is refused, and two the zone apart to rounding are refused at the tolerance, unless a third joins them" {
    talloc.begin();
    defer talloc.end();
    var out: [4]Round = undefined;
    const chain = [_]Round{ at(0, 0, 0), at(0.9, 0, 0), at(1.8, 0, 0), at(2.7, 0, 0) };
    try testing.expectError(error.NotOnePoint, weld_circles.weld(talloc.allocator(), &chain, tol, &out));
    const tie = [_]Round{ .{ 0, 0, 1 }, .{ 0, 0, 1 + Z }, .{ 0, 0, 1 + 0.5 * Z } };
    try testing.expectError(error.AtTolerance, weld_circles.weld(talloc.allocator(), tie[0..2], tol, out[0..2]));
    try weld_circles.weld(talloc.allocator(), &tie, tol, out[0..3]);
    for (out[0..3]) |o| try testing.expectApproxEqAbs(1 + 0.5 * Z, o[2], 1e-6 * Z);
}

test "weld circles: a sheet of holes of one size asks each of its own neighbours alone" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var visits: [2]u64 = undefined;
    for ([_]usize{ 20, 40 }, &visits) |side, *v| {
        const given = try allocator.alloc(Round, side * side);
        defer allocator.free(given);
        for (given, 0..) |*g, i| g.* = .{ @floatFromInt(i % side), @floatFromInt(i / side), 0.3 };
        const out = try allocator.alloc(Round, given.len);
        defer allocator.free(out);
        work.reset();
        try weld_circles.weld(allocator, given, tol, out);
        v.* = work.read(.bvh_visits);
        try testing.expectEqualSlices(Round, given, out);
    }
    // Four times the holes: the pairs of them all would be sixteen times
    try testing.expect(visits[1] < 7 * visits[0]);
}
