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

/// A VM and what its pauses do, kept beside it: the debugger's handler is given the VM
/// alone, and finds the rest by it (@fieldParentPtr).
pub const PausingRun = struct {
    vm: VM,
    /// Run at each pause, `pauses` counted from 1. Its failure fails the test (`run`).
    at_pause: *const fn (run: *PausingRun, paused: *Paused) anyerror!void,
    pauses: usize = 0,
    failure: ?anyerror = null,

    pub fn init(at_pause: *const fn (run: *PausingRun, paused: *Paused) anyerror!void) !PausingRun {
        return .{ .vm = try support.initVm(), .at_pause = at_pause };
    }

    pub fn deinit(self: *PausingRun) void {
        self.vm.deinit();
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
        const result = self.vm.interpret(&code);
        if (self.failure) |err| return err;
        try testing.expect(self.pauses > 0);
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
