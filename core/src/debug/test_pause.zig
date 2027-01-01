//! For the debugger's tests: runs a script whose `debugger` calls hand the paused run to a
//! function of the test.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const chunk = @import("../vm/chunk.zig");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;
const vm_mod = @import("../vm/vm.zig");
const VM = vm_mod.VM;
const Paused = @import("paused.zig").Paused;
const stack = @import("stack.zig");
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const debugging_mod = @import("../vm/debugging.zig");
const Debugging = debugging_mod.Debugging;

/// A VM and what its pauses do, kept beside it: the debugger's handler is given the VM
/// alone, and finds the rest by it (@fieldParentPtr).
pub const PausingRun = struct {
    vm: VM,
    /// Set for a debug run, compiled with stops (`debug`).
    debugging: ?Debugging = null,
    /// Run at each pause, `pauses` counted from 1. Its failure fails the test (`run`).
    at_pause: *const fn (run: *PausingRun, paused: *Paused) anyerror!void,
    pauses: usize = 0,
    failure: ?anyerror = null,

    pub fn init(at_pause: *const fn (run: *PausingRun, paused: *Paused) anyerror!void) !PausingRun {
        return .{ .vm = try support.initVm(), .at_pause = at_pause };
    }

    pub fn deinit(self: *PausingRun) void {
        self.vm.deinit();
        if (self.debugging) |*debugging| debugging.deinit(); // it outlives the VM
    }

    /// Makes the run a debug run, whose breakpoints and filters are set on what is given.
    pub fn debug(self: *PausingRun) *Debugging {
        self.debugging = .init(testing.allocator, testing.io);
        self.vm.debugging = &self.debugging.?;
        return &self.debugging.?;
    }

    /// Runs `source`, its lines known to the VM; fails as a pause did.
    pub fn run(self: *PausingRun, source: []const u8) !vm_mod.InterpretResult {
        self.vm.debugger_handler = open;
        var doc = try Document.parse(testing.allocator, source);
        defer doc.deinit();
        try testing.expectEqual(@as(usize, 0), doc.diagnostics.len);
        self.vm.line_index = &doc.line_index;
        defer self.vm.line_index = null;
        var code: chunk.Chunk = .init();
        defer code.free(testing.allocator);
        var compiler = Compiler.forDocument(testing.allocator, &doc, &code, &self.vm);
        defer compiler.deinit();
        try compiler.compile(doc.tree.root);
        try self.vm.noteAssigned(&compiler.script_globals); // as a session does
        const result = self.vm.interpret(&code);
        if (self.failure) |err| return err;
        return result;
    }

    fn open(vm: *VM) void {
        const self: *PausingRun = @fieldParentPtr("vm", vm);
        self.pauses += 1;
        var paused: Paused = .init(vm);
        defer paused.deinit();
        self.at_pause(self, &paused) catch |err| {
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            self.failure = self.failure orelse err;
        };
    }

    /// The global `name` the script left, as a number.
    pub fn number(self: *PausingRun, name: []const u8) !f64 {
        return (self.vm.globals.get(name) orelse return error.NoSuchGlobal).asNumber();
    }
};

/// How a run goes on from one of its pauses (expectPauses).
pub const Action = struct { how: debugging_mod.Resume, granularity: debugging_mod.Granularity = .line };

pub const IN: Action = .{ .how = .step_in };
pub const OVER: Action = .{ .how = .step_over };
pub const OUT: Action = .{ .how = .step_out };
pub const GO: Action = .{ .how = .run };

pub const DebugRun = struct {
    source: []const u8,
    /// The modules it imports, by path.
    modules: []const struct { []const u8, []const u8 } = &.{},
    breakpoints: []const struct { []const u8, debugging_mod.Wanted } = &.{},
    /// Pause at the first stop.
    pause_first: bool = false,
    uncaught: bool = false,
    raised: bool = false,
    /// At each pause in turn; the run goes on from the ones after.
    actions: []const Action = &.{},
    result: vm_mod.InterpretResult = .ok,
};

/// Runs a script as a debug run, and compares its pauses: a line for each, why it paused and
/// where ("breakpoint 3 f", "step lib.kup:2 block").
pub fn expectPauses(given: DebugRun, expected: []const u8) !void {
    const Pauses = struct {
        run: PausingRun,
        actions: []const Action,
        log: std.Io.Writer.Allocating,

        fn note(run: *PausingRun, paused: *Paused) anyerror!void {
            const self: *@This() = @alignCast(@fieldParentPtr("run", run));
            const frame = stack.frameAt(paused.vm, 0).?;
            const debugging = &run.debugging.?;
            try self.log.writer.print("{t} ", .{debugging.reason});
            if (frame.module) |module| try self.log.writer.print("{s}:", .{module});
            try self.log.writer.print("{d} {s}\n", .{ frame.position.?.line, frame.name });
            const action: Action = if (run.pauses <= self.actions.len) self.actions[run.pauses - 1] else GO;
            debugging.goOn(paused.vm, action.how, action.granularity);
        }
    };
    var files: MemoryVfs = .init(testing.allocator);
    defer files.deinit();
    for (given.modules) |module| try files.vfs().writeFile(module[0], module[1]);
    var pauses: Pauses = .{ .run = try .init(Pauses.note), .actions = given.actions, .log = .init(testing.allocator) };
    defer pauses.run.deinit();
    defer pauses.log.deinit();
    pauses.run.vm.vfs = files.vfs();
    pauses.run.vm.mute_errors = true;
    const debugging = pauses.run.debug();
    for (given.breakpoints) |breakpoint| {
        var wanted: std.ArrayList(debugging_mod.Wanted) = .empty;
        defer wanted.deinit(testing.allocator);
        for (given.breakpoints) |other| if (std.mem.eql(u8, other[0], breakpoint[0])) try wanted.append(testing.allocator, other[1]);
        try debugging.setBreakpoints(breakpoint[0], wanted.items);
    }
    debugging.stop_on_uncaught.store(given.uncaught, .release);
    debugging.stop_on_raised.store(given.raised, .release);
    if (given.pause_first) pauses.run.vm.attention.pause();
    const result = try pauses.run.run(given.source);
    try testing.expectEqualStrings(expected, pauses.log.written());
    try testing.expectEqual(given.result, result);
}

/// The state of a run an evaluation must leave as it was.
pub const State = struct {
    stack_top: usize,
    frames: usize,
    rescues: usize,
    unwinds: usize,
    throw_seq: u64,
    instructions: usize,

    pub fn of(vm: *const VM) State {
        return .{
            .stack_top = vm.stack_top,
            .frames = vm.frames.items.len,
            .rescues = vm.rescue_frames.items.len,
            .unwinds = vm.unwind_stack.items.len,
            .throw_seq = vm.throw_seq,
            .instructions = vm.instruction_count,
        };
    }
};

/// The frame `from_top` frames out, as an index of `vm.frames`.
pub fn frameIndex(paused: *const Paused, from_top: usize) usize {
    return paused.vm.frames.items.len - 1 - from_top;
}

/// `source` evaluated `from_top` frames out is shown as `expected`.
pub fn expectValue(paused: *Paused, from_top: usize, source: []const u8, expected: []const u8) !void {
    const result = try paused.evaluate(frameIndex(paused, from_top), source, null);
    defer result.deinit(testing.allocator);
    switch (result) {
        .failed => |failure| {
            std.debug.print("'{s}' failed: {s}\n", .{ source, failure.message });
            return error.TestUnexpectedResult;
        },
        .value => |slot| {
            var shown: std.Io.Writer.Allocating = .init(testing.allocator);
            defer shown.deinit();
            try paused.kept(slot).?.stringify(true, &shown.writer);
            try testing.expectEqualStrings(expected, shown.written());
        },
    }
}

/// `source` evaluated in the innermost frame fails as `kind`, its message holding `text`.
pub fn expectFailure(paused: *Paused, source: []const u8, kind: @import("paused.zig").Failure.Kind, text: []const u8) !void {
    const result = try paused.evaluate(frameIndex(paused, 0), source, null);
    defer result.deinit(testing.allocator);
    if (result != .failed or result.failed.kind != kind or std.mem.find(u8, result.failed.message, text) == null) {
        std.debug.print("'{s}' gave {any}{s}\n", .{ source, std.meta.activeTag(result), if (result == .failed) result.failed.message else "" });
        return error.TestUnexpectedResult;
    }
}
