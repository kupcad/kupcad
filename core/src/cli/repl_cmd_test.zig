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
    /// A file changed as `.reset` is typed; gone, with no text.
    edited: ?struct { dir: std.Io.Dir, path: []const u8, texts: []const ?[]const u8 } = null,

    pub fn next(self: *Lines, allocator: std.mem.Allocator, prompt: []const u8) !?[]u8 {
        try self.prompts.writeAll(prompt);
        if (self.lines.len == 0 or (self.lines.len == 1 and self.last_is_partial)) return null;
        defer self.lines = self.lines[1..];
        if (std.mem.eql(u8, self.lines[0], INTERRUPT)) return error.Interrupted;
        if (self.edited) |*file| if (std.mem.eql(u8, self.lines[0], ".reset")) {
            defer file.texts = file.texts[1..];
            if (file.texts[0]) |text| try file.dir.writeFile(testing.io, .{ .sub_path = file.path, .data = text }) else try file.dir.deleteFile(testing.io, file.path);
        };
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

test "kupcad repl: .vars shows what has a name, and runs nothing of the script's" {
    var said = try typing(&.{}, &.{
        ".vars",                                                         "width = 80",
        "name = \"a\\tb\"",                                              "def area(h) = width * h",
        "class Nut\n  SIZE = 3\n  def inspect = raise(\"called\")\nend", "module Kit\nend",
        "nut = Nut.new; nil",                                            "long = \"x\" * 1",
        "half = ->(a) { a / 2 }",                                        "part = cube(4)",
        "  .vars  ",
    });
    defer said.deinit();
    const listed = said.out.written()[(std.mem.find(u8, said.out.written(), "#<Solid>\n") orelse return error.NoPart) + "#<Solid>\n".len ..];
    try testing.expectEqualStrings(
        \\module Kit
        \\class Nut
        \\Nut::SIZE = 3
        \\def area
        \\half = #<Proc>
        \\name = "a\tb"
        \\nut = #<Nut>
        \\part = #<Solid>
        \\width = 80
        \\
    , listed);
    try testing.expect(std.mem.find(u8, said.err.written(), "Nothing has a name yet.\n") != null);
    try testing.expect(std.mem.find(u8, said.err.written(), "called") == null);
}

test "kupcad repl: .reset drops what was typed and runs the script as it is now, its parameters the same" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    const input = try std.fs.path.join(testing.allocator, &.{ dir, "model.kup" });
    defer testing.allocator.free(input);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lib.kup", .data = "a = 1\nexport { a }" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "model.kup", .data = "width = param(:width, default: 5)\nsize = 1" });
    var said = try typingOn(&.{ input, "-p", "width=80" }, .{
        .lines = &.{
            "typed = size + width", ".reset", // the script edited
            "[size, width]",        "typed",
            "def half",             Lines.INTERRUPT,
            ".reset", // it fails as it runs
            "size",     ".reset", // it is gone
            "size = 4", "size",
            ".reset", // it is back
            "[size, width]",
        },
        .prompts = undefined,
        .edited = .{ .dir = tmp.dir, .path = "model.kup", .texts = &.{
            "width = param(:width, default: 5)\nsize = 2",
            "size = 3\nraise \"broken\"",
            null,
            "width = param(:width, default: 5)\nimport { a } from \"./lib.kup\"\nsize = a + 5",
        } },
    });
    defer said.deinit();
    try testing.expectEqual(.success, said.outcome);
    try testing.expectEqualStrings("81\n[2, 80]\n3\n4\n4\n[6, 80]\n", said.out.written());
    try testing.expect(std.mem.find(u8, said.err.written(), "Error: Could not read") != null);
    try testing.expectEqual(@as(usize, 4), std.mem.count(u8, said.err.written(), "Started again.\n"));
}

test "kupcad repl: .reset without a script starts empty, and a script that fails first ends the command" {
    var said = try typing(&.{}, &.{ "x = 1", "class A\nend", ".reset", "x", ".vars" });
    defer said.deinit();
    try testing.expectEqualStrings("1\nnil\n", said.out.written());
    try testing.expect(std.mem.find(u8, said.err.written(), "Nothing has a name yet.\n") != null);

    var missing = try typing(&.{"none/there.kup"}, &.{".reset"});
    defer missing.deinit();
    try testing.expectEqual(.failure, missing.outcome);
}

test "kupcad repl: a command piped in after another line is one, and a chain's next line isn't" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    var reader: std.Io.Reader = .fixed("x = [1, 2]\n  .length\r\n.vars\nclass Nut\nend\n.reset\n.help\n3\n.exit\n4");
    var piped: repl_cmd.Piped = .{ .reader = &reader };
    var none: Args = .{ .items = &.{} };
    try testing.expectEqual(.success, try repl_cmd.run(testing.allocator, &none, &environ, &piped, .{ .io = testing.io, .capture = &err.writer, .capture_out = &out.writer }));
    try testing.expectEqualStrings("2\nx = 2\nnil\n3\n", out.written());
    try testing.expect(std.mem.find(u8, err.written(), "Error") == null);
}
