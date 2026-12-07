//! The treap against plain arrays: its order is the one its descents chose, items leave by
//! their index, neighbours by the links; and the interval tree's queries against a scan.

const std = @import("std");
const testing = std.testing;
const treap = @import("treap.zig");

/// Items of the random rounds, and the rounds' operations.
const ITEMS: usize = 300;
const OPERATIONS: usize = 4000;

/// An order by a key per item, then the index: what a sweep's descent asks.
const ByKey = struct {
    keys: []const u32,
    item: u32,

    fn east(self: ByKey, node: u32) bool {
        const a = self.keys[self.item];
        const b = self.keys[node];
        return a > b or (a == b and self.item > node);
    }

    fn less(keys: []const u32, a: u32, b: u32) bool {
        return keys[a] < keys[b] or (keys[a] == keys[b] and a < b);
    }
};

test "treap: items inserted by a descent and removed by index keep the order a sorted array keeps, neighbours and all" {
    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    var keys: [ITEMS]u32 = undefined;
    for (&keys) |*k| k.* = random.uintLessThan(u32, 50);
    var tree = try treap.Treap(treap.Plain).init(testing.allocator, ITEMS, .{});
    defer tree.deinit(testing.allocator);
    var array: std.ArrayList(u32) = .empty;
    defer array.deinit(testing.allocator);
    for (0..OPERATIONS) |_| {
        const item = random.uintLessThan(u32, ITEMS);
        if (tree.inside[item]) {
            tree.remove(item);
            _ = array.orderedRemove(std.mem.indexOfScalar(u32, array.items, item).?);
        } else {
            tree.insert(item, ByKey{ .keys = &keys, .item = item }, ByKey.east);
            try array.append(testing.allocator, item);
            std.mem.sort(u32, array.items, @as([]const u32, &keys), ByKey.less);
        }
        // Walked by its links, the tree is the array
        var at = tree.first();
        for (array.items, 0..) |expected, i| {
            try testing.expectEqual(expected, at);
            try testing.expectEqual(if (i == 0) treap.NONE else array.items[i - 1], tree.prev(at));
            at = tree.next(at);
        }
        try testing.expectEqual(treap.NONE, at);
    }
}

test "treap: the interval tree finds the intervals a scan finds, as inserted and removed" {
    var prng = std.Random.DefaultPrng.init(11);
    const random = prng.random();
    var lo: [ITEMS]f64 = undefined;
    var hi: [ITEMS]f64 = undefined;
    for (&lo, &hi) |*l, *h| {
        // Coarse, so ends tie
        l.* = @floatFromInt(random.uintLessThan(u32, 40));
        h.* = l.* + @as(f64, @floatFromInt(random.uintLessThan(u32, 8)));
    }
    var tree = try treap.IntervalTree.init(testing.allocator, &lo, &hi);
    defer tree.deinit(testing.allocator);
    const Found = struct {
        seen: [ITEMS]u32 = @splat(0),
        fn visit(self: *@This(), item: u32) error{OutOfMemory}!void {
            self.seen[item] += 1;
        }
    };
    for (0..OPERATIONS) |_| {
        const item = random.uintLessThan(u32, ITEMS);
        if (tree.contains(item)) tree.remove(item) else tree.insert(item);
        const q_lo: f64 = @floatFromInt(random.uintLessThan(u32, 50));
        const q_hi = q_lo + @as(f64, @floatFromInt(random.uintLessThan(u32, 4)));
        var found: Found = .{};
        _ = try tree.query(q_lo, q_hi, &found, Found.visit);
        for (0..ITEMS) |i| {
            const expected = tree.contains(@intCast(i)) and lo[i] <= q_hi and hi[i] >= q_lo;
            try testing.expectEqual(@as(u32, @intFromBool(expected)), found.seen[i]);
        }
    }
}
