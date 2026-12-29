//! A growable list whose front gives and takes items in constant time, as its back does: an
//! Array's storage, so that `shift` and `unshift` cost what `pop` and `push` do. A
//! `std.ArrayList` moves every item on each of them, and a queue of 100,000 items drained
//! by `shift` took a second.
//!
//! The items lie in one allocation, with free slots on both sides: `front` of them before
//! the first item, left by `removeFirst` and taken by `prepend`, and the rest of `capacity`
//! after the last. Items move only when a side runs out while the other has room to spare,
//! and then by as many slots as there are items at most, so each operation at either end is
//! constant time on average. The method names are `std.ArrayList`'s.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Front slots opened beyond half the list's length when `prepend` finds none.
const MIN_FRONT_ROOM = 8;

pub fn FrontList(comptime T: type) type {
    return struct {
        /// The items, first to last. The slice is good until the list next grows or its
        /// front changes.
        items: []T = &.{},
        /// The slots from the first item to the end of the allocation.
        capacity: usize = 0,
        /// The free slots before the first item.
        front: usize = 0,

        const Self = @This();

        pub const empty: Self = .{};

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.allocation());
            self.* = undefined;
        }

        pub fn append(self: *Self, allocator: Allocator, item: T) Allocator.Error!void {
            try self.ensureUnusedCapacity(allocator, 1);
            self.appendAssumeCapacity(item);
        }

        pub fn appendAssumeCapacity(self: *Self, item: T) void {
            std.debug.assert(self.items.len < self.capacity);
            self.items.len += 1;
            self.items[self.items.len - 1] = item;
        }

        pub fn appendSlice(self: *Self, allocator: Allocator, items: []const T) Allocator.Error!void {
            try self.ensureUnusedCapacity(allocator, items.len);
            self.appendSliceAssumeCapacity(items);
        }

        pub fn appendSliceAssumeCapacity(self: *Self, items: []const T) void {
            const old_len = self.items.len;
            std.debug.assert(old_len + items.len <= self.capacity);
            self.items.len += items.len;
            @memcpy(self.items[old_len..], items);
        }

        pub fn appendNTimes(self: *Self, allocator: Allocator, item: T, count: usize) Allocator.Error!void {
            try self.ensureUnusedCapacity(allocator, count);
            const old_len = self.items.len;
            self.items.len += count;
            @memset(self.items[old_len..], item);
        }

        /// The item put first, before every other.
        pub fn prepend(self: *Self, allocator: Allocator, item: T) Allocator.Error!void {
            if (self.front == 0) try self.openFront(allocator);
            self.front -= 1;
            self.capacity += 1;
            self.items = (self.items.ptr - 1)[0 .. self.items.len + 1];
            self.items[0] = item;
        }

        /// The item put at `index`, the ones from there on moved one place back.
        pub fn insert(self: *Self, allocator: Allocator, index: usize, item: T) Allocator.Error!void {
            if (index == 0) return self.prepend(allocator, item);
            try self.ensureUnusedCapacity(allocator, 1);
            self.items.len += 1;
            @memmove(self.items[index + 1 ..], self.items[index .. self.items.len - 1]);
            self.items[index] = item;
        }

        /// The first item, taken out.
        pub fn removeFirst(self: *Self) T {
            const item = self.items[0];
            self.items = self.items[1..];
            self.front += 1;
            self.capacity -= 1;
            return item;
        }

        /// The item at `index`, taken out, the ones after it moved one place forward.
        pub fn orderedRemove(self: *Self, index: usize) T {
            if (index == 0) return self.removeFirst();
            const item = self.items[index];
            @memmove(self.items[index .. self.items.len - 1], self.items[index + 1 ..]);
            self.items.len -= 1;
            return item;
        }

        /// The last item, taken out; null from an empty list.
        pub fn pop(self: *Self) ?T {
            if (self.items.len == 0) return null;
            const item = self.items[self.items.len - 1];
            self.items.len -= 1;
            return item;
        }

        pub fn shrinkRetainingCapacity(self: *Self, new_len: usize) void {
            std.debug.assert(new_len <= self.items.len);
            self.items.len = new_len;
        }

        pub fn clearRetainingCapacity(self: *Self) void {
            self.items.len = 0;
        }

        pub fn ensureUnusedCapacity(self: *Self, allocator: Allocator, additional: usize) Allocator.Error!void {
            const needed = std.math.add(usize, self.items.len, additional) catch return error.OutOfMemory;
            return self.ensureTotalCapacity(allocator, needed);
        }

        /// Room for `needed` items without another allocation. The free slots at the front
        /// are taken first, when moving the items there costs no more than the slots give.
        pub fn ensureTotalCapacity(self: *Self, allocator: Allocator, needed: usize) Allocator.Error!void {
            if (self.capacity >= needed) return;
            if (self.front >= self.items.len and self.front + self.capacity >= needed) return self.moveItems(0);
            return self.reallocate(allocator, 0, grownCapacity(needed));
        }

        /// The whole allocation: the free slots at the front, the items and the free slots
        /// after them.
        fn allocation(self: *const Self) []T {
            if (self.front + self.capacity == 0) return &.{};
            return (self.items.ptr - self.front)[0 .. self.front + self.capacity];
        }

        /// Free slots at the front, for `prepend`, when there are none: as many as half the
        /// items and a few more, so that opening them is paid for by the prepends they take.
        /// From the room after the items if it is there, else from a larger allocation.
        fn openFront(self: *Self, allocator: Allocator) Allocator.Error!void {
            const room = self.items.len / 2 + MIN_FRONT_ROOM;
            if (self.capacity - self.items.len >= room) return self.moveItems(room);
            const total = std.math.add(usize, room, @max(self.capacity, self.items.len)) catch return error.OutOfMemory;
            return self.reallocate(allocator, room, total - room);
        }

        /// The items moved within the allocation, to leave `new_front` free slots before them.
        fn moveItems(self: *Self, new_front: usize) void {
            const whole = self.allocation();
            const moved = whole[new_front..][0..self.items.len];
            @memmove(moved, self.items);
            self.items = moved;
            self.capacity = whole.len - new_front;
            self.front = new_front;
        }

        /// A new allocation of `new_front` free slots and then `new_capacity`, the items
        /// carried over. One with no free slots at the front, before and after, grows in
        /// place when the allocator can.
        fn reallocate(self: *Self, allocator: Allocator, new_front: usize, new_capacity: usize) Allocator.Error!void {
            std.debug.assert(new_capacity >= self.items.len);
            const old = self.allocation();
            if (self.front == 0 and new_front == 0 and old.len > 0) {
                if (allocator.remap(old, new_capacity)) |grown| {
                    self.items.ptr = grown.ptr;
                    self.capacity = grown.len;
                    return;
                }
            }
            const total = std.math.add(usize, new_front, new_capacity) catch return error.OutOfMemory;
            const whole = try allocator.alloc(T, total);
            const kept = whole[new_front..][0..self.items.len];
            @memcpy(kept, self.items);
            allocator.free(old);
            self.items = kept;
            self.capacity = new_capacity;
            self.front = new_front;
        }

        /// As `std.ArrayList` grows: by half, so appending one by one is constant on average.
        fn grownCapacity(needed: usize) usize {
            return std.ArrayList(T).growCapacity(needed);
        }
    };
}
