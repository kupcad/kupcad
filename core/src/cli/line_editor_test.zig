//! The line typed on a terminal: what each key does to it, and how it is drawn.

const std = @import("std");
const testing = std.testing;
const line_editor = @import("line_editor.zig");
const repeat = @import("../test_support.zig").repeat;
const History = line_editor.History;

const WIDE = 80;
const LEFT = "\x1b[D";
const RIGHT = "\x1b[C";
const UP = "\x1b[A";
const DOWN = "\x1b[B";

/// Keys typed in turn; an Esc at their end is one pressed alone.
const Keys = struct {
    bytes: []const u8,

    pub fn next(self: *Keys) ?u8 {
        if (self.bytes.len == 0) return null;
        defer self.bytes = self.bytes[1..];
        return self.bytes[0];
    }

    pub fn follows(self: *Keys) bool {
        return self.bytes.len > 0;
    }

    /// Typed one by one, each drawn.
    pub fn waiting(_: *Keys) bool {
        return false;
    }
};

fn typed(bytes: []const u8, columns: usize, history: *const History, out: *std.Io.Writer) !?[]u8 {
    var keys: Keys = .{ .bytes = bytes };
    return line_editor.edit(testing.allocator, &keys, out, "> ", columns, history);
}

fn expectTyped(expected: []const u8, bytes: []const u8, history: *const History) !void {
    errdefer std.debug.print("typed: {f}\n", .{std.ascii.hexEscape(bytes, .lower)});
    var drawn: std.Io.Writer.Discarding = .init(&.{});
    const line = (try typed(bytes, WIDE, history, &drawn.writer)).?;
    defer testing.allocator.free(line);
    try testing.expectEqualStrings(expected, line);
}

test "line editor: keys edit the line" {
    const none: History = .{};
    for ([_][2][]const u8{
        .{ "abc", "abc\n" },
        .{ "abc", "abc\r" },
        .{ "", "\n" },
        .{ "aXbc", "abc" ++ LEFT ++ LEFT ++ "X\n" },
        .{ "abX", "ab" ++ LEFT ++ RIGHT ++ RIGHT ++ "X\n" },
        .{ "Xab", "ab" ++ LEFT ++ LEFT ++ LEFT ++ "X\n" },
        .{ "ac", "abc" ++ LEFT ++ "\x7f\n" },
        .{ "b", "\x08a\x08b\n" },
        // Characters of several bytes, each one key
        .{ "é—Ж😀", "é—Ж😀\n" },
        .{ "éЖ", "é—Ж" ++ LEFT ++ "\x7f\n" },
        .{ "éx—", "é—" ++ LEFT ++ RIGHT ++ LEFT ++ "x\n" },
        // Not UTF-8: a byte that starts nothing, and a character broken off
        .{ "ab", "a\x80\xffb\n" },
        // A control character of two bytes, which some terminals obey (CSI)
        .{ "a2Jb\u{a0}", "a\u{9b}2Jb\u{a0}\n" },
        // A tab pasted stays one: it may be in a string
        .{ "return\tx", "return\tx\n" },
        // Ctrl+D in a line that has text deletes the character at the cursor
        .{ "ac", "abc" ++ LEFT ++ LEFT ++ "\x04\n" },
        .{ "ab", "ab\x04\n" },
        // Arrows of a terminal in application mode
        .{ "aXb", "ab\x1bODX\n" },
        // Enter within a broken sequence or character is Enter
        .{ "ab", "ab\x1b[\n" },
        .{ "ab", "ab\x1b\n" },
        .{ "ab", "ab\xe9\n" },
        .{ "abc", "ab\xe9c\n" },
        // Keys it has no use for leave nothing: F5, a function key with Ctrl, a control character
        .{ "ab", "a\x1b[15~\x1b[1;5P\x02b\n" },
        .{ "ab", "a\x1b[99999999999999~\x1b[31~b\n" },
        // To the line's start and its end: Ctrl+A, Ctrl+E and each terminal's Home and End
        .{ "Xé—bY", "é—b\x01X\x05Y\n" },
        .{ "XabY", "ab\x1b[HX\x1b[FY\n" },
        .{ "XabY", "ab\x1bOHX\x1bOFY\n" },
        .{ "XabY", "ab\x1b[1~X\x1b[4~Y\n" },
        .{ "XabY", "ab\x1b[7~X\x1b[8~Y\n" },
        .{ "XabY", "ab\x1b[1;5~X\x1b[4;5~Y\n" },
        // Delete takes the character at the cursor
        .{ "ac", "a—c" ++ LEFT ++ LEFT ++ "\x1b[3~\n" },
        .{ "ab", "ab\x1b[3~\n" },
        // Ctrl+U takes what is before the cursor, Ctrl+W the word there
        .{ "", "abc\x15\n" },
        .{ "c", "abc" ++ LEFT ++ "\x15\n" },
        .{ "a = ", "a = bé—\x17\n" },
        .{ "a ", "a b  \x17\n" },
        .{ "a d", "a\tbc  d" ++ LEFT ++ "\x17\x17e \x17\x01a \x05\n" },
        .{ "", "ab \x17\x17\n" },
    }) |case| try expectTyped(case[0], case[1], &none);
}

test "line editor: a line may be longer than 1,024 bytes" {
    const none: History = .{};
    const long = comptime repeat("x", 5000);
    try expectTyped(long, long ++ "\n", &none);
}

test "line editor: Ctrl+C interrupts, Ctrl+D and the end of the keys end the input" {
    const none: History = .{};
    var drawn: std.Io.Writer.Discarding = .init(&.{});
    try testing.expectError(error.Interrupted, typed("ab\x03", WIDE, &none, &drawn.writer));
    try testing.expectError(error.Interrupted, typed("ab\x1b[\x03", WIDE, &none, &drawn.writer));
    for ([_][]const u8{ "\x04", "ab\x04", "ab", "ab\x1b", "ab\xc3" }) |bytes| {
        try testing.expectEqual(null, try typed(bytes, WIDE, &none, &drawn.writer));
    }
}

test "line editor: up and down recall the history" {
    var history: History = .{};
    defer history.deinit(testing.allocator);
    for ([_][]const u8{ "first", "é second" }) |line| try history.push(testing.allocator, line);
    for ([_][2][]const u8{
        .{ "é second", UP ++ "\n" },
        .{ "first", UP ++ UP ++ UP ++ "\n" },
        .{ "é second!", UP ++ UP ++ DOWN ++ "!\n" },
        .{ "new", "typed" ++ UP ++ DOWN ++ DOWN ++ "new\n" },
    }) |case| try expectTyped(case[0], case[1], &history);
}

test "line editor: a line wider than the terminal shows the part around the cursor" {
    const none: History = .{};
    var drawn: std.Io.Writer.Allocating = .init(testing.allocator);
    defer drawn.deinit();
    // Ten columns: the prompt's two, the cursor's one, seven of the line
    const line = (try typed(comptime "ab—defghij" ++ repeat(LEFT, 9) ++ "\n", 10, &none, &drawn.writer)).?;
    defer testing.allocator.free(line);
    var frames = std.mem.splitSequence(u8, drawn.written(), "\r\x1b[2K");
    var last: []const u8 = "";
    var widest: []const u8 = "";
    while (frames.next()) |frame| {
        if (std.mem.eql(u8, frame, "> defghij")) widest = frame;
        last = frame;
    }
    try testing.expectEqualStrings("> defghij", widest);
    try testing.expectEqualStrings("> ab—defg\x1b[6D\n", last);
}

test "line editor: the history keeps what was typed, once in a row, the newest last, at most 100" {
    var history: History = .{};
    defer history.deinit(testing.allocator);
    try history.push(testing.allocator, "a");
    try history.push(testing.allocator, "a");
    try history.push(testing.allocator, "");
    try history.push(testing.allocator, "b");
    try testing.expectEqual(@as(usize, 2), history.count());
    try testing.expectEqualStrings("b", history.get(1));

    var buf: [16]u8 = undefined;
    for (0..150) |i| try history.push(testing.allocator, try std.fmt.bufPrint(&buf, "line {d}", .{i}));
    try testing.expectEqual(@as(usize, 100), history.count());
    try testing.expectEqualStrings("line 50", history.get(0));
    try testing.expectEqualStrings("line 149", history.get(99));
}
