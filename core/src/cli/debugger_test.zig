//! The debugger (debugger.zig) at a script's pause, given its lines as a terminal would and its
//! answers kept, and the history of what was typed.

const std = @import("std");
const testing = std.testing;
const debugger = @import("debugger.zig");
const support = @import("../test_support.zig");
const Debugging = @import("../vm/debugging.zig").Debugging;
const VM = @import("../vm/vm.zig").VM;
const InterpretResult = @import("../vm/vm.zig").InterpretResult;
const chunk = @import("../vm/chunk.zig");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;

const PAUSED_IN_A_METHOD =
    \\def f(x)
    \\  y = x * 2
    \\  debugger
    \\  y + 1
    \\end
    \\r = f(5)
;

/// A time limit these tests' prompts outlast.
const PAUSED_LIMIT_MS = 300;
/// Takes more instructions than lie between two of the VM's looks at the clock.
const LONG_SUM = "(1..20000).to_a.reduce(0) { |sum, x| sum + 1 }";

/// Lines given in turn, as the terminal gives them (owned by the VM's allocator); Ctrl+C for
/// INTERRUPT.
const Lines = struct {
    lines: []const []const u8,
    at: usize = 0,

    const INTERRUPT = "<Ctrl+C>";

    pub fn next(self: *Lines, vm: *VM) !?[]const u8 {
        if (self.at == self.lines.len) return null;
        defer self.at += 1;
        if (std.mem.eql(u8, self.lines[self.at], INTERRUPT)) return error.Interrupted;
        return try vm.allocator.dupe(u8, self.lines[self.at]);
    }
};

/// A VM whose debugger is given `lines` and answers into `out`, found by the VM
/// (@fieldParentPtr) as the handler is given it alone.
const Paused = struct {
    vm: VM,
    lines: Lines,
    out: std.Io.Writer.Allocating,
    pauses: usize = 0,
    handler: *const fn (vm: *VM) void = open,

    fn open(vm: *VM) void {
        const self: *Paused = @fieldParentPtr("vm", vm);
        self.pauses += 1;
        debugger.session(vm, &self.lines, &self.out.writer);
    }

    fn deinit(self: *Paused) void {
        self.out.deinit();
        self.vm.deinit();
    }
};

/// Runs `source` with its debugger given `lines`, the lines of the source known to the VM, as
/// the CLI makes them, so a pause says where it is.
fn runPaused(paused: *Paused, source: []const u8) !InterpretResult {
    paused.vm.debugger_handler = paused.handler;
    // A debug run, as the CLI makes one that opens a debugger
    var debugging: Debugging = .init(testing.allocator, testing.io);
    defer debugging.deinit();
    paused.vm.debugging = &debugging;
    defer paused.vm.debugging = null;
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    paused.vm.line_index = &doc.line_index;
    defer paused.vm.line_index = null;
    var code = chunk.Chunk.init();
    defer code.free(testing.allocator);
    var compiler = Compiler.forDocument(testing.allocator, &doc, &code, &paused.vm);
    defer compiler.deinit();
    try compiler.compile(doc.tree.root);
    return paused.vm.interpret(&code);
}

fn expectSaid(paused: *Paused, text: []const u8) !void {
    if (std.mem.find(u8, paused.out.written(), text) == null) {
        std.debug.print("expected the debugger to say: {s}\nit said:\n{s}\n", .{ text, paused.out.written() });
        return error.TestUnexpectedResult;
    }
}

/// What the debugger answered from its first answer on, up to the run going on.
fn evaluated(paused: *Paused) ![]const u8 {
    const said = paused.out.written();
    const place = std.mem.find(u8, said, "Break at") orelse return error.TestUnexpectedResult;
    const from = (std.mem.findScalarPos(u8, said, place, '\n') orelse return error.TestUnexpectedResult) + 1;
    return said[from .. std.mem.find(u8, said, "Resuming") orelse said.len];
}

test "debugger: the paused frame's locals are listed, evaluated with, and written back" {
    var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{ ".locals", "y * 10", "y = 7", ".continue" } }, .out = .init(testing.allocator) };
    defer paused.deinit();
    try testing.expectEqual(.ok, try runPaused(&paused, PAUSED_IN_A_METHOD));
    try expectSaid(&paused, "Break at line 3");
    try expectSaid(&paused, "x: 5\ny: 10\n");
    try expectSaid(&paused, "100\n");
    try expectSaid(&paused, "Resuming execution...");
    // y set to 7 at the pause: f gives 8
    try testing.expectEqual(@as(f64, 8), paused.vm.globals.get("r").?.asNumber());
}

test "debugger: what doesn't read or run is said so, and the pause goes on" {
    var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{ "1 +", "y.no_such_method", "", ".globals", ".help", ".c" } }, .out = .init(testing.allocator) };
    defer paused.deinit();
    try testing.expectEqual(.ok, try runPaused(&paused, "g = 3\n" ++ PAUSED_IN_A_METHOD));
    try expectSaid(&paused, "Syntax error.\n");
    try expectSaid(&paused, "Evaluation failed: NoMethodError");
    try expectSaid(&paused, "g: 3\n");
    try expectSaid(&paused, ".q, .exit      Stop the run");
    try testing.expectEqual(@as(f64, 11), paused.vm.globals.get("r").?.asNumber());
}

test "debugger: .quit and Ctrl+C stop the run as a failure, and its end resumes it" {
    for ([_][]const u8{ ".quit", Lines.INTERRUPT }) |stop| {
        var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{stop} }, .out = .init(testing.allocator) };
        defer paused.deinit();
        try testing.expect(try runPaused(&paused, PAUSED_IN_A_METHOD) != .ok);
        try expectSaid(&paused, "Stopping the run.\n");
        try testing.expect(paused.vm.globals.get("r") == null);
    }
    // No more lines (Ctrl+D): the run goes on
    var ended: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{} }, .out = .init(testing.allocator) };
    defer ended.deinit();
    try testing.expectEqual(.ok, try runPaused(&ended, PAUSED_IN_A_METHOD));
    try testing.expectEqual(@as(f64, 11), ended.vm.globals.get("r").?.asNumber());
}

test "debugger: .step pauses again at the next line" {
    var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{ ".step", ".locals", ".continue" } }, .out = .init(testing.allocator) };
    defer paused.deinit();
    try testing.expectEqual(.ok, try runPaused(&paused, PAUSED_IN_A_METHOD));
    try testing.expectEqual(@as(usize, 2), paused.pauses);
    try expectSaid(&paused, "Break at line 4");
}

test "debugger: the history keeps what was typed, once in a row, the newest last, at most 100" {
    var history: debugger.History = .{};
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

/// A debugger_handler that waits at the prompt until PAUSED_LIMIT_MS is long past, then
/// answers as Paused does: a person who took their time.
fn openLate(vm: *VM) void {
    testing.io.sleep(.fromMilliseconds(2 * PAUSED_LIMIT_MS), .awake) catch {};
    Paused.open(vm);
}

test "debugger: an expression typed after a pause longer than the time limit is still evaluated" {
    // The deadline was moved on only once the prompt closed: at it, the run was past it
    var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{ LONG_SUM, "cube(2).volume", ".c" } }, .out = .init(testing.allocator) };
    defer paused.deinit();
    paused.handler = openLate;
    paused.vm.setTimeLimit(PAUSED_LIMIT_MS);
    try testing.expectEqual(.ok, try runPaused(&paused, PAUSED_IN_A_METHOD));
    try expectSaid(&paused, "20000\n");
    try expectSaid(&paused, "8\n");
    try testing.expectEqual(@as(f64, 11), paused.vm.globals.get("r").?.asNumber());
}

test "debugger: what is typed changes a variable a lambda of the paused frame shares" {
    // The locals were copied in and back: what the lambda had set was overwritten
    var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{ "add.call(5)", "total", ".c" } }, .out = .init(testing.allocator) };
    defer paused.deinit();
    try testing.expectEqual(.ok, try runPaused(&paused,
        \\def f
        \\  total = 1
        \\  add = ->(n) { total += n }
        \\  debugger
        \\  total
        \\end
        \\r = f()
    ));
    try testing.expectEqualStrings("6\n6\n", try evaluated(&paused));
    try testing.expectEqual(@as(f64, 6), paused.vm.globals.get("r").?.asNumber());
}

test "debugger: inside a method an expression reads self, its fields, and calls a private method" {
    var paused: Paused = .{ .vm = try support.initVm(), .lines = .{ .lines = &.{ "@width", "self.secret", "@width = 9", ".c" } }, .out = .init(testing.allocator) };
    defer paused.deinit();
    try testing.expectEqual(.ok, try runPaused(&paused,
        \\class Box
        \\  def initialize(w)
        \\    @width = w
        \\  end
        \\  def look
        \\    debugger
        \\    @width
        \\  end
        \\  private def secret
        \\    @width * 2
        \\  end
        \\end
        \\r = Box.new(4).look
    ));
    try testing.expectEqualStrings("4\n8\n9\n", try evaluated(&paused));
    try testing.expectEqual(@as(f64, 9), paused.vm.globals.get("r").?.asNumber());
}
