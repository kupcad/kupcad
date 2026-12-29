const std = @import("std");
const testing = std.testing;
const process_memory = @import("process_memory.zig");

test "process memory: the peak is at least what the process holds, and never falls" {
    const before = process_memory.peakBytes() orelse return error.SkipZigTest;
    try testing.expect(before > 0);
    // Touch more than a page's worth, so the peak can't be below it
    const block = try testing.allocator.alloc(u8, 8 * 1024 * 1024);
    defer testing.allocator.free(block);
    @memset(block, 1);
    const after = process_memory.peakBytes().?;
    try testing.expect(after >= before);
    try testing.expect(after >= block.len);
}
