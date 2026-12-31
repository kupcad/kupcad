//! `union_find.zig` against joining by relabelling: the same groups, each named by its least
//! member, whatever the order of the joins.

const std = @import("std");
const testing = std.testing;
const union_find = @import("union_find.zig");

const SIZE = 60;
const ROUNDS = 40;

test "union-find: random joins give the groups relabelling gives, named by their least members" {
    var prng = std.Random.DefaultPrng.init(0x55);
    const random = prng.random();
    for (0..ROUNDS) |round| {
        var root: [SIZE]u32 = undefined;
        var label: [SIZE]u32 = undefined;
        union_find.alone(&root);
        for (&label, 0..) |*l, i| l.* = @intCast(i);
        for (0..round + 10) |_| {
            const a = random.uintLessThan(u32, SIZE);
            const b = random.uintLessThan(u32, SIZE);
            union_find.unite(&root, a, b);
            const keep = @min(label[a], label[b]);
            const gone = @max(label[a], label[b]);
            for (&label) |*l| if (l.* == gone) {
                l.* = keep;
            };
            const asked = random.uintLessThan(u32, SIZE);
            try testing.expectEqual(label[asked], union_find.rootOf(&root, asked));
        }
        union_find.flatten(&root);
        try testing.expectEqualSlices(u32, &label, &root);
    }
}

test "union-find: a chain joined end to end is one group, and sorting puts each group together" {
    var root: [SIZE]u32 = undefined;
    union_find.alone(&root);
    for (1..SIZE / 2) |i| union_find.unite(&root, @intCast(SIZE / 2 - i), @intCast(SIZE / 2 - i - 1));
    union_find.flatten(&root);
    for (root[0 .. SIZE / 2]) |r| try testing.expectEqual(0, r);
    for (root[SIZE / 2 ..], SIZE / 2..) |r, i| try testing.expectEqual(i, r);
    var order: [SIZE]u32 = undefined;
    for (&order, 0..) |*o, i| o.* = @intCast(SIZE - 1 - i);
    std.mem.sort(u32, &order, @as([]const u32, &root), union_find.byRoot);
    for (order, 0..) |o, i| try testing.expectEqual(i, o);
}
