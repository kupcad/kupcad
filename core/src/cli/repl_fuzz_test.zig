//! Fuzzing `kupcad repl`: whatever keys are typed or pasted, the session answers or refuses
//! each input and neither crashes nor leaks; and a program typed a line at a time leaves what
//! it does run whole.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const corpus = @import("../frontend/fuzz_corpus.zig");
const program = @import("../frontend/fuzz_program.zig");
const line_editor = @import("line_editor.zig");
const repl_cmd = @import("repl_cmd.zig");
const Repl = @import("../session/repl.zig").Repl;
const repl_test = @import("../session/repl_test.zig");
const ScriptSession = @import("../session/session.zig").ScriptSession;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;

/// The longest session typed: each input is compiled where it stands after all those before.
const MAX_KEYS = 2 * 1024;
/// Instructions an input may take, and bytes a session may hold.
const INPUT_INSTRUCTIONS = 20_000;
const MEMORY_LIMIT = 32 * 1024 * 1024;
/// Terminals as wide as the longest fuzzed.
const MAX_COLUMNS = 90;

/// Sessions as keys: what each part of the editor and the session reads.
const SESSIONS = [_][]const u8{
    "x = 5\nx + 1\n.vars\n.reset\nx\n.help\n.exit\nx\n",
    "def area(h)\n  h * 2\nend\narea(3)\n\x1b[A\x1b[A\x7f4)\n",
    "def f\n\x03x = 1\n\x04",
    "ab\x01c\x05d\x15e f g\x17\x17\x1b[H\x1b[F\x1b[3~\x1b[1~\x1b[4~\x1bOD\x1bOC\n",
    "s = \"é—Ж😀\"\n\x1b[A\x1b[D\x1b[D\x7f\n\x1b[A\x1b[B\x1b",
    "[3, 1]\n  .sort\n  # first\n  &.first\n\nputs <<~A\n  a\n\n  b\nA\n",
    "import { a } from \"./lib.kup\"\na -1\na\n[1].each { a = 2 }\na = 3\na -1\n",
    "class A\n  Z = 1\n  def b = Z\nend\nclass A\n  def c = b\nend\nA.new.c\n",
    "raise \"x\"\nwhile true\nend\ncube(2).volume\n1 +\n\n2\n",
};

/// The keys of `bytes`, all there from the start when `pasted`.
const Keys = struct {
    bytes: []const u8,
    pasted: bool,

    pub fn next(self: *Keys) ?u8 {
        if (self.bytes.len == 0) return null;
        defer self.bytes = self.bytes[1..];
        return self.bytes[0];
    }

    pub fn follows(self: *Keys) bool {
        return self.bytes.len > 0;
    }

    pub fn waiting(self: *Keys) bool {
        return self.pasted and self.bytes.len > 0;
    }
};

/// The lines the keys type, as repl_cmd.zig's Terminal gives them.
const Typed = struct {
    keys: Keys,
    columns: usize,
    history: line_editor.History = .{},
    interactive: bool = true,

    pub fn next(self: *Typed, allocator: std.mem.Allocator, prompt: []const u8) !?[]u8 {
        var drawn: std.Io.Writer.Discarding = .init(&.{});
        const line = try line_editor.edit(allocator, &self.keys, &drawn.writer, prompt, self.columns, &self.history) orelse return null;
        errdefer allocator.free(line);
        // What is drawn can't move the cursor or hide itself, and is text
        try testing.expect(std.unicode.utf8ValidateSlice(line));
        for (line) |byte| try testing.expect(byte >= ' ' or byte == '\t');
        try self.history.push(allocator, line);
        return line;
    }

    pub fn peek(self: *Typed) !?[]const u8 {
        if (!self.keys.waiting()) return null;
        return self.keys.bytes[0 .. std.mem.findAny(u8, self.keys.bytes, "\r\n") orelse self.keys.bytes.len];
    }

    pub fn forget(self: *Typed) void {
        self.keys.bytes = "";
    }
};

/// SESSIONS, and the programs as short as one.
const TYPED = typed: {
    var found: []const []const u8 = &SESSIONS;
    for (corpus.CORPUS) |source| {
        if (source.len <= MAX_KEYS) found = found ++ .{source};
    }
    break :typed found[0..found.len].*;
};

test "fuzz: a session takes whatever keys are typed" {
    var buf: [MAX_KEYS]u8 = undefined;
    const inputs = try support.fuzzCorpus(testing.allocator, &TYPED, buf.len);
    defer support.freeFuzzCorpus(testing.allocator, inputs);
    try testing.fuzz(&buf, typeKeys, .{ .corpus = inputs });
}

fn typeKeys(buf: *[MAX_KEYS]u8, smith: *testing.Smith) anyerror!void {
    const keys = buf[0..smith.slice(buf)];
    try converse(keys, smith.index(2) == 0, 1 + smith.index(MAX_COLUMNS));
}

test "repl keys: each session, typed and pasted, on a wide terminal and a narrow one" {
    for (SESSIONS) |keys| for ([_]bool{ false, true }) |pasted| {
        for ([_]usize{ 1, MAX_COLUMNS }) |columns| try converse(keys, pasted, columns);
    };
}

/// A session of `keys`, started again at each `.reset`.
fn converse(keys: []const u8, pasted: bool, columns: usize) !void {
    // Leaks and double frees, without the testing allocator's stack traces: most of the time
    var checked: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{ .stack_trace_frames = 0 });
    defer if (checked.deinit() != 0) @panic("a session leaked");
    const allocator = checked.allocator();
    var lines: Typed = .{ .keys = .{ .bytes = keys, .pasted = pasted }, .columns = columns };
    defer lines.history.deinit(allocator);
    var said: std.Io.Writer.Discarding = .init(&.{});
    while (true) {
        var files: MemoryVfs = .init(allocator);
        defer files.deinit();
        try files.vfs().writeFile("lib.kup", "a = 1\nexport { a }\n");
        var session: ScriptSession = try .init(allocator, testing.io, files.vfs());
        defer session.deinit();
        session.vm.mute_errors = true;
        session.vm.host.print_handler = ignorePrint;
        session.vm.evaluates_geometry = false;
        session.vm.hooks.setLimit(INPUT_INSTRUCTIONS);
        session.vm.setMemoryLimit(MEMORY_LIMIT);
        _ = try session.workspace.addModule("repl", "");
        try session.buildReverseGraph();
        try session.evaluateWorkspace();
        var repl: Repl = try .init(&session, "repl", "");
        defer repl.deinit();
        const ended = repl_cmd.converse(allocator, &repl, &lines, .{ .io = testing.io, .capture = &said.writer, .capture_out = &said.writer }) catch |err| {
            std.debug.print("keys: {f}\n", .{std.ascii.hexEscape(keys, .lower)});
            return err;
        };
        if (ended != .reset) return;
    }
}

fn ignorePrint(_: *@import("../vm/vm.zig").VM, _: []const u8) void {}

test "fuzz: a generated program typed a line at a time leaves what it does run whole" {
    try testing.fuzz({}, typeProgram, .{});
}

fn typeProgram(_: void, smith: *testing.Smith) anyerror!void {
    try expectSame(.{ .smith = smith });
}

fn expectSame(choices: program.Choices) !void {
    const source = try program.generate(testing.allocator, choices);
    defer testing.allocator.free(source);
    errdefer std.debug.print("program:\n{s}\n", .{source});
    _ = try repl_test.expectSameTyped(source);
}
