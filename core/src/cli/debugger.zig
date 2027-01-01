//! The terminal debugger a script's `debugger` call opens: `debuggerLoop` reads commands
//! (`.step`, `.continue`, `.locals`, `.stack`, `.globals`) or expressions to evaluate in
//! the paused frame, with line editing and history. `terminalDebugger` picks it when stdin
//! is a terminal; the `debugger` built-in (stdlib/diagnostics.zig) calls the VM's handler.
//! `session` is the debugger apart from the terminal, the lines it is given and where it
//! answers its caller's, so its tests give it both.

const std = @import("std");
const Paused = @import("../debug/paused.zig").Paused;
const stack = @import("../debug/stack.zig");
const variables = @import("../debug/variables.zig");
const VM = @import("../vm/vm.zig").VM;
const LineEditor = @import("line_editor.zig").LineEditor;
const progress = @import("progress.zig");

const log = std.log.scoped(.debugger);

const PROMPT = "(dbg) > ";
const HELP =
    \\Commands:
    \\  .s, .step      Step to next line
    \\  .c, .continue  Resume execution
    \\  .l, .locals    Print local variables
    \\  .st, .stack    Print VM stack
    \\  .g, .globals   Print User Globals
    \\  .q, .exit      Stop the run (Ctrl+C too)
    \\  <expr>         Evaluate expression (e.g. 'c', 'width * 2')
    \\
;
fn printLocals(paused: *Paused, frame: usize, out: *std.Io.Writer) !void {
    try out.writeAll("--- Locals ---\n");
    for ([_]variables.Scope{ .locals, .kept }) |scope| try printScope(paused, scope, frame, out);
    try out.writeAll("--------------\n");
}

fn printGlobals(paused: *Paused, frame: usize, out: *std.Io.Writer) !void {
    try out.writeAll("--- User Globals ---\n");
    try printScope(paused, .globals, frame, out);
    try out.writeAll("--------------------\n");
}

/// The variables of `scope`, each whole, in a line.
fn printScope(paused: *Paused, scope: variables.Scope, frame: usize, out: *std.Io.Writer) !void {
    const allocator = paused.vm.allocator;
    const all = try variables.page(paused, allocator, .{ .scope = scope, .frame = frame }, 0, std.math.maxInt(usize)) orelse return;
    defer all.deinit(allocator);
    for (all.children) |variable| {
        try variable.name.write(out);
        try out.writeAll(": ");
        try variable.content.value.stringify(true, out);
        try out.writeAll("\n");
    }
}

fn printStack(vm: *VM, out: *std.Io.Writer) !void {
    try out.writeAll("--- VM Stack ---\n");
    var i: usize = vm.stack_top;
    while (i > 0) {
        i -= 1;
        try out.print("[{d:0>2}] ", .{i});
        try vm.stack[i].stringify(true, out);
        try out.writeAll("\n");
    }
    try out.writeAll("----------------\n");
}

/// `input` evaluated in the paused frame; the value, or why there is none, on `out`. It may
/// take as long as the run was given, its time again from now.
fn evaluate(paused: *Paused, input: []const u8, limit_ms: ?u64, out: *std.Io.Writer) !void {
    const vm = paused.vm;
    const result = try paused.evaluate(vm.frames.items.len - 1, input, limit_ms);
    defer result.deinit(vm.allocator);
    switch (result) {
        .value => |slot| {
            defer paused.forgetFrom(slot);
            try paused.kept(slot).?.stringify(true, out);
            try out.writeAll("\n");
        },
        .failed => |failure| switch (failure.kind) {
            .syntax => try out.writeAll("Syntax error.\n"),
            .compile => try out.print("Compile error: {s}\n", .{failure.message}),
            .run, .limit, .ended => try out.print("Evaluation failed: {s}\n", .{failure.message}),
        },
    }
}

/// Stops the paused run, as a failure: `.quit` and Ctrl+C. It used to exit the process, with
/// success, its outputs unwritten and nothing it holds released.
fn stopRun(vm: *VM, out: *std.Io.Writer) void {
    out.writeAll("Stopping the run.\n") catch {};
    vm.attention.endRun();
}

/// The terminal's lines.
const Terminal = struct {
    editor: LineEditor = .{},

    pub fn next(self: *Terminal, vm: *VM) !?[]const u8 {
        return self.editor.read(vm.allocator, vm.io, PROMPT);
    }
};

fn debuggerLoop(vm: *VM) void {
    // The prompt has the terminal: the progress line would be drawn over it
    progress.pause();
    defer progress.unpause();
    var terminal: Terminal = .{};
    defer terminal.editor.deinit(vm.allocator);
    // Streaming, as log.printStderr writes: stderr may be a file it appends to
    var stderr = std.Io.File.stderr().writerStreaming(vm.io, &.{});
    session(vm, &terminal, &stderr.interface);
}

/// The debugger at a pause: each line `lines.next(vm)` gives (owned by the VM's allocator; null
/// at their end, error.Interrupted for Ctrl+C) a command or an expression, answered on `out`,
/// until one resumes the run, steps it or stops it.
pub fn session(vm: *VM, lines: anytype, out: *std.Io.Writer) void {
    out.writeAll("\n===   KupCAD Debugger ===\nCommands: .step, .continue, .locals, .stack, .globals, .help\n") catch return;
    const place = vm.runningPlace();
    if (place.position) |at| {
        if (place.module) |module| out.print("Break in {s} at line {d}, col {d}\n", .{ module, at.line, at.column }) catch return else out.print("Break at line {d}, col {d}\n", .{ at.line, at.column }) catch return;
    }

    var paused: Paused = .init(vm);
    defer paused.deinit();
    const innermost = stack.depth(vm) - 1;
    // The pause takes the run's limit off the clock (PauseClock), and leaves how long it is
    const limit_ms: ?u64 = if (vm.hooks.time_limit_ms > 0) vm.hooks.time_limit_ms else null;

    while (true) {
        const input = lines.next(vm) catch |err| {
            if (err == error.Interrupted) {
                stopRun(vm, out);
                break;
            }
            log.err("Debugger input error: {}", .{err});
            break;
        } orelse break;
        defer vm.allocator.free(input);

        const trimmed = std.mem.trim(u8, input, " \r\n\t");
        if (trimmed.len == 0) continue;

        if (isCommand(trimmed, ".c", ".continue")) {
            out.writeAll("Resuming execution...\n\n") catch return;
            break;
        } else if (isCommand(trimmed, ".s", ".step")) {
            if (vm.debugging) |debugging| debugging.goOn(vm, .step_in, .line);
            break;
        } else if (isCommand(trimmed, ".q", ".exit") or std.mem.eql(u8, trimmed, ".quit")) {
            stopRun(vm, out);
            break;
        }
        const answered = if (isCommand(trimmed, ".l", ".locals"))
            printLocals(&paused, innermost, out)
        else if (isCommand(trimmed, ".st", ".stack"))
            printStack(vm, out)
        else if (isCommand(trimmed, ".g", ".globals"))
            printGlobals(&paused, innermost, out)
        else if (isCommand(trimmed, ".h", ".help"))
            out.writeAll(HELP)
        else
            evaluate(&paused, trimmed, limit_ms, out);
        answered catch return;
    }
}

/// Whether `input` is a command, by its short name or its long one.
fn isCommand(input: []const u8, short: []const u8, long: []const u8) bool {
    return std.mem.eql(u8, input, short) or std.mem.eql(u8, input, long);
}

/// The debugger for a host run from a terminal (`kupcad build`, `kupcad run`, with `--watch` or not), or null
/// when stdin is not one: then no one could answer its prompt. Not for a process that reads
/// stdin in another thread (`kupcad dap`): on Windows the question waits for that read to end.
pub fn terminalDebugger(io: std.Io) ?*const fn (vm: *VM) void {
    const interactive = std.Io.File.stdin().isTty(io) catch false;
    return if (interactive) debuggerLoop else null;
}
