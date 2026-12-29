//! Tests of what the imprint keeps beside its fragments; the fragments themselves are tested by
//! what the pipeline makes of them.

const std = @import("std");
const imprint = @import("imprint.zig");

const testing = std.testing;

test "imprint.keepCollapsed: of the pieces two edges share, those no fragment of the same operand runs along either way, each once with its least edge, whatever their order" {
    const pieces = [_]imprint.Collapsed{
        // Run along by the first operand's triangle, the other way
        .{ .operand = 0, .vertices = .{ 1, 2 }, .edge = 4 },
        // The same piece of the second operand, which has no fragment there
        .{ .operand = 1, .vertices = .{ 1, 2 }, .edge = 8 },
        // A needle's piece, met in each of its three faces
        .{ .operand = 0, .vertices = .{ 3, 9 }, .edge = 7 },
        .{ .operand = 0, .vertices = .{ 3, 9 }, .edge = 5 },
        .{ .operand = 0, .vertices = .{ 3, 9 }, .edge = 5 },
        // The triangle's closing step
        .{ .operand = 0, .vertices = .{ 1, 3 }, .edge = 6 },
    };
    for (0..pieces.len) |shift| {
        var fragments: imprint.Fragments = .{ .allocator = testing.allocator };
        defer fragments.deinit();
        try fragments.vertices.appendSlice(testing.allocator, &.{ 2, 1, 3 });
        try fragments.loops.append(testing.allocator, .{ 0, 3 });
        try fragments.items.append(testing.allocator, .{ .operand = 0, .face = 0, .first_loop = 0, .loop_count = 1 });
        for (0..pieces.len) |i| try fragments.collapsed.append(testing.allocator, pieces[(i + shift) % pieces.len]);
        try imprint.keepCollapsed(&fragments);
        try testing.expectEqualSlices(imprint.Collapsed, &.{
            .{ .operand = 0, .vertices = .{ 3, 9 }, .edge = 5 },
            .{ .operand = 1, .vertices = .{ 1, 2 }, .edge = 8 },
        }, fragments.collapsed.items);
    }
}
