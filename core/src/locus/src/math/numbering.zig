//! Some of a table's entries numbered anew, in the table's order: which are taken is told one
//! by one (`take`), then each has its number (`settle`). Cleared by what was taken, not by the
//! table's size, so one numbering serves many small parts of a large table in the time of
//! what they hold.

const std = @import("std");

pub const Numbering = struct {
    /// Each entry's new number, `NONE` for one not taken.
    map: []u32,
    /// The entries taken, in the table's order once settled.
    taken: std.ArrayList(u32) = .empty,

    pub const NONE: u32 = std.math.maxInt(u32);

    pub fn init(allocator: std.mem.Allocator, entries: usize) error{OutOfMemory}!Numbering {
        const map = try allocator.alloc(u32, entries);
        @memset(map, NONE);
        return .{ .map = map };
    }

    pub fn deinit(self: *Numbering, allocator: std.mem.Allocator) void {
        allocator.free(self.map);
        self.taken.deinit(allocator);
        self.* = undefined;
    }

    /// Takes entry `i`; false when it was taken before.
    pub fn take(self: *Numbering, allocator: std.mem.Allocator, i: usize) error{OutOfMemory}!bool {
        if (self.map[i] != NONE) return false;
        try self.taken.append(allocator, @intCast(i));
        self.map[i] = 0;
        return true;
    }

    /// Numbers the entries taken, the least first.
    pub fn settle(self: *Numbering) void {
        std.mem.sort(u32, self.taken.items, {}, std.sort.asc(u32));
        for (self.taken.items, 0..) |i, k| self.map[i] = @intCast(k);
    }

    /// Takes everything back.
    pub fn clear(self: *Numbering) void {
        for (self.taken.items) |i| self.map[i] = NONE;
        self.taken.clearRetainingCapacity();
    }

    /// The new index of `i` (an index type with `.none`); `.none` for none and for one not taken.
    pub fn of(self: *const Numbering, i: anytype) @TypeOf(i) {
        if (i == .none) return .none;
        const k = self.map[@backingInt(i)];
        return if (k == NONE) .none else @fromBackingInt(@intCast(k));
    }
};
