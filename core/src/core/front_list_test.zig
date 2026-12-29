const std = @import("std");
const testing = std.testing;
const FrontList = @import("front_list.zig").FrontList;

const List = FrontList(u32);

/// Steps of the random run against a plain list, and the seeds it starts from.
const MODEL_STEPS = 4000;
const MODEL_SEEDS = [_]u64{ 1, 2, 3, 0xC0FFEE };

fn expectItems(expected: []const u32, list: *const List) !void {
    try testing.expectEqualSlices(u32, expected, list.items);
    try testing.expect(list.items.len <= list.capacity);
}

test "FrontList: the back takes and gives items as a list does" {
    var list: List = .empty;
    defer list.deinit(testing.allocator);
    try testing.expectEqual(@as(?u32, null), list.pop());

    try list.append(testing.allocator, 1);
    try list.appendSlice(testing.allocator, &.{ 2, 3 });
    try list.appendNTimes(testing.allocator, 9, 2);
    try expectItems(&.{ 1, 2, 3, 9, 9 }, &list);

    try testing.expectEqual(@as(?u32, 9), list.pop());
    list.shrinkRetainingCapacity(2);
    try expectItems(&.{ 1, 2 }, &list);
    list.clearRetainingCapacity();
    try expectItems(&.{}, &list);
}

test "FrontList: the front takes and gives items, in order" {
    var list: List = .empty;
    defer list.deinit(testing.allocator);

    // Into an empty list, and past the room the first one opened
    for (0..40) |i| try list.prepend(testing.allocator, @intCast(i));
    try testing.expectEqual(@as(usize, 40), list.items.len);
    for (list.items, 0..) |item, i| try testing.expectEqual(@as(u32, @intCast(39 - i)), item);

    for (0..40) |i| try testing.expectEqual(@as(u32, @intCast(39 - i)), list.removeFirst());
    try expectItems(&.{}, &list);

    // What the front gave is the front's to take again, and the back's
    try list.prepend(testing.allocator, 7);
    try list.append(testing.allocator, 8);
    try expectItems(&.{ 7, 8 }, &list);
}

test "FrontList: an item goes in and comes out anywhere" {
    var list: List = .empty;
    defer list.deinit(testing.allocator);
    try list.appendSlice(testing.allocator, &.{ 1, 2, 3 });

    try list.insert(testing.allocator, 1, 10);
    try list.insert(testing.allocator, 0, 20);
    try list.insert(testing.allocator, list.items.len, 30);
    try expectItems(&.{ 20, 1, 10, 2, 3, 30 }, &list);

    try testing.expectEqual(@as(u32, 10), list.orderedRemove(2));
    try testing.expectEqual(@as(u32, 20), list.orderedRemove(0));
    try testing.expectEqual(@as(u32, 30), list.orderedRemove(list.items.len - 1));
    try expectItems(&.{ 1, 2, 3 }, &list);
}

test "FrontList: taking the first item moves no other" {
    // What a std.ArrayList does not give: every `removeFirst` moved the rest of the list
    var list: List = .empty;
    defer list.deinit(testing.allocator);
    for (0..1000) |i| try list.append(testing.allocator, @intCast(i));

    const second = &list.items[1];
    try testing.expectEqual(@as(u32, 0), list.removeFirst());
    try testing.expectEqual(second, &list.items[0]);
    try testing.expectEqual(@as(usize, 1), list.front);

    // And putting one back first takes the slot it left
    try list.prepend(testing.allocator, 5);
    try testing.expectEqual(second, &list.items[1]);
    try testing.expectEqual(@as(usize, 0), list.front);
}

test "FrontList: a queue that keeps its length keeps its allocation" {
    // Each item in at the back and one out at the front: the items walk through the
    // allocation and are moved back to its start, which never has to grow
    var list: List = .empty;
    defer list.deinit(testing.allocator);
    for (0..16) |i| try list.append(testing.allocator, @intCast(i));
    for (0..64) |i| {
        try list.append(testing.allocator, @intCast(16 + i));
        _ = list.removeFirst();
    }
    const settled = list.front + list.capacity;

    for (0..100_000) |i| {
        try list.append(testing.allocator, @intCast(80 + i));
        try testing.expectEqual(@as(u32, @intCast(64 + i)), list.removeFirst());
    }
    try testing.expectEqual(@as(usize, 16), list.items.len);
    try testing.expectEqual(settled, list.front + list.capacity);
}

test "FrontList: a list filled from the front grows by a share of its length" {
    // Room for one more each time would move every item on every prepend
    var counting: CountingAllocator = .{ .child = testing.allocator };
    var list: List = .empty;
    defer list.deinit(counting.allocator());
    for (0..100_000) |i| try list.prepend(counting.allocator(), @intCast(i));
    try testing.expectEqual(@as(u32, 99_999), list.items[0]);
    try testing.expectEqual(@as(u32, 0), list.items[list.items.len - 1]);
    try testing.expect(counting.allocations < 64);
}

test "FrontList: an allocation that fails leaves the list as it was" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    const allocator = failing.allocator();
    var list: List = .empty;
    defer list.deinit(allocator);
    // Full, so that the back and the front both need a larger allocation
    try list.append(allocator, 0);
    while (list.items.len < list.capacity) list.appendAssumeCapacity(@intCast(list.items.len));
    const capacity = list.capacity;

    failing.fail_index = failing.alloc_index;
    failing.resize_fail_index = failing.resize_index;
    try testing.expectError(error.OutOfMemory, list.append(allocator, 0));
    try testing.expectError(error.OutOfMemory, list.prepend(allocator, 0));
    try testing.expectError(error.OutOfMemory, list.ensureUnusedCapacity(allocator, std.math.maxInt(usize)));
    try testing.expectEqual(capacity, list.items.len);
    try testing.expectEqual(capacity, list.capacity);
    for (list.items, 0..) |item, i| try testing.expectEqual(@as(u32, @intCast(i)), item);
}

test "FrontList: any run of operations leaves what a plain list holds" {
    for (MODEL_SEEDS) |seed| {
        errdefer std.debug.print("seed: {d}\n", .{seed});
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        var list: List = .empty;
        defer list.deinit(testing.allocator);
        var model: std.ArrayList(u32) = .empty;
        defer model.deinit(testing.allocator);

        for (0..MODEL_STEPS) |step| {
            const item: u32 = @intCast(step);
            const len = model.items.len;
            switch (random.uintLessThan(u8, 9)) {
                0, 1 => {
                    try list.append(testing.allocator, item);
                    try model.append(testing.allocator, item);
                },
                2, 3 => {
                    try list.prepend(testing.allocator, item);
                    try model.insert(testing.allocator, 0, item);
                },
                4 => if (len > 0) try testing.expectEqual(model.orderedRemove(0), list.removeFirst()),
                5 => try testing.expectEqual(model.pop(), list.pop()),
                6 => {
                    const at = random.uintAtMost(usize, len);
                    try list.insert(testing.allocator, at, item);
                    try model.insert(testing.allocator, at, item);
                },
                7 => if (len > 0) {
                    const at = random.uintLessThan(usize, len);
                    try testing.expectEqual(model.orderedRemove(at), list.orderedRemove(at));
                },
                8 => {
                    const more = [_]u32{ item, item + 1, item + 2 };
                    const count = random.uintAtMost(usize, more.len);
                    try list.appendSlice(testing.allocator, more[0..count]);
                    try model.appendSlice(testing.allocator, more[0..count]);
                },
                else => unreachable,
            }
            try expectItems(model.items, &list);
        }
    }
}

/// Counts the allocations a list asks its allocator for.
const CountingAllocator = struct {
    child: std.mem.Allocator,
    allocations: usize = 0,

    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.allocations += 1;
        return self.child.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        return self.child.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ret_addr);
    }
};
