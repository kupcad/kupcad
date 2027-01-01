//! `kupcad repl`: the lines it is given, prompted for and answered.

const std = @import("std");
const testing = std.testing;
const repl_cmd = @import("repl_cmd.zig");
const Args = @import("args.zig").Args;

/// Lines typed in turn, each prompt noted.
const Lines = struct {
    const INTERRUPT = "<Ctrl+C>";

    lines: []const []const u8,
    prompts: *std.Io.Writer,
    interactive: bool = true,
    /// The last is typed but not entered, as far as `peek` sees.
    last_is_partial: bool = false,
    forgotten: bool = false,

    pub fn next(self: *Lines, allocator: std.mem.Allocator, prompt: []const u8) !?[]u8 {
        try self.prompts.writeAll(prompt);
        if (self.lines.len == 0 or (self.lines.len == 1 and self.last_is_partial)) return null;
        defer self.lines = self.lines[1..];
        if (std.mem.eql(u8, self.lines[0], INTERRUPT)) return error.Interrupted;
        return try allocator.dupe(u8, self.lines[0]);
    }

    /// All of them there from the start, as pasted.
    pub fn peek(self: *Lines) !?[]const u8 {
        return if (self.lines.len > 0) self.lines[0] else null;
    }

    pub fn forget(self: *Lines) void {
        self.forgotten = true;
        self.lines = &.{};
    }
};

const Said = struct {
    outcome: repl_cmd.Outcome,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,
    prompts: std.Io.Writer.Allocating,

    fn deinit(self: *Said) void {
        self.out.deinit();
        self.err.deinit();
        self.prompts.deinit();
    }
};

fn typing(args: []const []const u8, lines: []const []const u8) !Said {
    return typingOn(args, .{ .lines = lines, .prompts = undefined });
}

fn typingOn(args: []const []const u8, lines: Lines) !Said {
    var said: Said = .{ .outcome = undefined, .out = .init(testing.allocator), .err = .init(testing.allocator), .prompts = .init(testing.allocator) };
    errdefer said.deinit();
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    var it: Args = .{ .items = args };
    var given = lines;
    given.prompts = &said.prompts.writer;
    said.outcome = try repl_cmd.run(testing.allocator, &it, &environ, &given, .{ .io = testing.io, .capture = &said.err.writer, .capture_out = &said.out.writer });
    return said;
}

test "kupcad repl: a line that isn't finished is prompted on, and its value printed once it is" {
    var said = try typing(&.{}, &.{ "", "def f(a)", "  a + 1", "end", "f(1)", ".exit", "f(2)" });
    defer said.deinit();
    try testing.expectEqual(.success, said.outcome);
    try testing.expectEqualStrings("nil\n2\n", said.out.written());
    try testing.expectEqualStrings("> > .. .. > > ", said.prompts.written());
}

test "kupcad repl: Ctrl+C drops what is typed, and the session goes on" {
    var said = try typing(&.{}, &.{ "x = 1", "def f", Lines.INTERRUPT, "x", Lines.INTERRUPT, "x + 1" });
    defer said.deinit();
    try testing.expectEqualStrings("1\n1\n2\n", said.out.written());
    try testing.expectEqualStrings("> > .. > > > > ", said.prompts.written());
    try testing.expect(std.mem.find(u8, said.err.written(), "Error") == null);
}

test "kupcad repl: what is wrong with a line goes to stderr, and .help is a command" {
    var said = try typing(&.{}, &.{ "x = )", ".help", "1", "[1," });
    defer said.deinit();
    try testing.expectEqual(.success, said.outcome);
    try testing.expectEqualStrings("1\n", said.out.written());
    for ([_][]const u8{
        "Error: 1:5: Invalid expression starting with ')' [invalid-expression]\n",
        "  .exit   End the session",
        "Error: 2:4: Expected ']', but found the end of the file [unexpected-token]\n",
    }) |text| try testing.expect(std.mem.find(u8, said.err.written(), text) != null);
}

test "kupcad repl: a method chain's next lines, pasted, go on with the line before" {
    var said = try typing(&.{}, &.{
        "[3, 1, 2]",            "  .sort",   "  # the largest first",
        "  .map { |n| n * 2 }", "  &.first", "n = 4",
        "1..n",                 "",          "def f(a) = a",
        "f [1, 2]",             ".exit",     "  .length",
    });
    defer said.deinit();
    try testing.expectEqualStrings("2\n4\n1..4\nnil\n[1, 2]\n", said.out.written());
    try testing.expectEqualStrings("", said.err.written()[std.mem.findScalar(u8, said.err.written(), '\n').? + 1 ..]);
}

test "kupcad repl: what is held for a line that is never entered runs when the input ends" {
    for ([_][]const []const u8{ &.{ "1", "# abc" }, &.{ "1", "  .foo" } }) |lines| {
        var said = try typingOn(&.{}, .{ .lines = lines, .last_is_partial = true, .prompts = undefined });
        defer said.deinit();
        try testing.expectEqual(.success, said.outcome);
        try testing.expectEqualStrings("1\n", said.out.written());
        try testing.expect(std.mem.find(u8, said.err.written(), "Error") == null);
    }
}

test "kupcad repl: an input dropped by Ctrl+C isn't told of when the session ends" {
    var said = try typing(&.{}, &.{ "def f", Lines.INTERRUPT });
    defer said.deinit();
    try testing.expect(std.mem.find(u8, said.err.written(), "Error") == null);
}
