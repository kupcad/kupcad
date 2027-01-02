const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const terminal_mode = @import("terminal_mode.zig");
const TestTerminal = @import("../test_terminal.zig").TestTerminal;

/// What the bytes after a mode hold, which reading one leaves alone.
const UNTOUCHED = 0xAA;

test "Terminal mode: it is read into its own bytes, set, and read back" {
    if (builtin.target.os.tag != .linux and !builtin.target.os.tag.isDarwin()) return error.SkipZigTest;
    const typing: TestTerminal = try .open();
    defer typing.deinit();
    const terminal = typing.screen.handle;

    // The C library's is longer than std's on Linux, and wrote past its end
    const Guarded = extern struct { mode: terminal_mode.Mode, after: [64]u8 };
    var held: Guarded = undefined;
    @memset(&held.after, UNTOUCHED);
    try terminal_mode.read(terminal, &held.mode);
    try testing.expect(std.mem.allEqual(u8, &held.after, UNTOUCHED));
    try testing.expect(held.mode.lflag.ICANON);

    var raw = held.mode;
    raw.lflag.ICANON = false;
    raw.lflag.ECHO = false;
    try terminal_mode.set(terminal, &raw);
    var now: terminal_mode.Mode = undefined;
    try terminal_mode.read(terminal, &now);
    try testing.expect(!now.lflag.ICANON and !now.lflag.ECHO);
    try testing.expectEqual(held.mode.lflag.ISIG, now.lflag.ISIG);
}

test "Terminal mode: what is no terminal has none" {
    if (builtin.target.os.tag != .linux and !builtin.target.os.tag.isDarwin()) return error.SkipZigTest;
    const file = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
    try testing.expect(file >= 0);
    defer _ = std.c.close(file);
    var mode: terminal_mode.Mode = std.mem.zeroes(terminal_mode.Mode);
    try testing.expectError(error.NotATerminal, terminal_mode.read(file, &mode));
    try testing.expectError(error.NotATerminal, terminal_mode.set(file, &mode));
}
