//! For tests: one script run three times, as any run, as a debug run with nothing set and as
//! one stepped into at every stop, compared by all it leaves: its result, what it printed
//! and warned, its error, its variables and its shapes.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const chunk = @import("../vm/chunk.zig");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const VM = @import("../vm/vm.zig").VM;
const Debugging = @import("../vm/debugging.zig").Debugging;

pub const Options = struct {
    /// Instructions each run may take; 0 for no budget.
    instructions: usize = 0,
    evaluates_geometry: bool = true,
    compile_tests: bool = false,
};

const MEMORY_LIMIT = 64 * 1024 * 1024;

const Kind = enum { normal, debug, stepped, driven };

/// What a test does at each pause of a run.
pub const Driver = struct {
    /// Before the run: its breakpoints, its filters.
    begin: *const fn (self: *Driver, vm: *VM) void,
    pause: *const fn (self: *Driver, vm: *VM) void,
};

/// A debug run of `source` that `driver` takes through its pauses, reading and changing
/// nothing, leaves what a normal one does.
pub fn expectSameDriven(source: []const u8, options: Options, driver: *Driver) !void {
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    if (doc.diagnostics.len > 0) return;
    const normal = try trace(&doc, .normal, options, null) orelse return;
    defer testing.allocator.free(normal);
    const driven = (try trace(&doc, .driven, options, driver)).?;
    defer testing.allocator.free(driven);
    try testing.expectEqualStrings(normal, driven);
}

/// The three runs of `source` leave the same. A script that doesn't compile is left out.
pub fn expectSame(source: []const u8, options: Options) !void {
    var doc = try Document.parse(testing.allocator, source);
    defer doc.deinit();
    if (doc.diagnostics.len > 0) return;
    const normal = try trace(&doc, .normal, options, null) orelse return;
    defer testing.allocator.free(normal);
    for ([_]Kind{ .debug, .stepped }) |kind| {
        errdefer std.debug.print("as a {t} run:\n{s}\n", .{ kind, source });
        const other = (try trace(&doc, kind, options, null)).?;
        defer testing.allocator.free(other);
        try testing.expectEqualStrings(normal, other);
    }
}

/// Compiles `doc` for `vm`, as a file of `debugging` where one is given.
pub fn compile(vm: *VM, doc: *const Document, code: *chunk.Chunk, debugging: ?*Debugging) !void {
    vm.debugging = debugging;
    var compiler = Compiler.forDocument(testing.allocator, doc, code, vm);
    defer compiler.deinit();
    try compiler.compile(doc.tree.root);
}

/// A VM and what its script prints, kept beside it: the handler is given the VM alone.
const Traced = struct {
    vm: VM,
    printed: std.Io.Writer.Allocating = .init(testing.allocator),
    driver: ?*Driver,

    fn print(vm: *VM, message: []const u8) void {
        const self: *Traced = @alignCast(@fieldParentPtr("vm", vm));
        if (std.mem.startsWith(u8, message, "[Benchmark]")) return; // how long it took
        self.printed.writer.writeAll(message) catch {};
    }

    fn pause(vm: *VM) void {
        const self: *Traced = @alignCast(@fieldParentPtr("vm", vm));
        self.driver.?.pause(self.driver.?, vm);
    }
};

/// What `doc` leaves as a run of `kind`, as text; null when the compiler refuses it.
fn trace(doc: *const Document, kind: Kind, options: Options, driver: ?*Driver) !?[]u8 {
    var debugging: Debugging = .init(testing.allocator, testing.io);
    defer debugging.deinit();
    var files: MemoryVfs = .init(testing.allocator);
    defer files.deinit();
    var traced: Traced = .{ .vm = try support.initVm(), .driver = driver };
    defer traced.printed.deinit();
    const vm = &traced.vm;
    defer vm.deinit();
    vm.host.print_handler = Traced.print;
    vm.vfs = files.vfs();
    vm.mute_errors = true;
    vm.evaluates_geometry = options.evaluates_geometry;
    vm.hooks.setLimit(options.instructions);
    vm.setMemoryLimit(MEMORY_LIMIT);
    vm.line_index = &doc.line_index;
    defer vm.line_index = null;
    if (kind != .normal) vm.debugging = &debugging;
    if (kind == .stepped) {
        vm.debugger_handler = stepIn;
        vm.attention.pause();
    }
    if (driver) |given| {
        vm.debugger_handler = Traced.pause;
        given.begin(given, vm);
    }
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();

    var code: chunk.Chunk = .init();
    defer code.free(testing.allocator);
    var compiler = Compiler.forDocument(testing.allocator, doc, &code, vm);
    defer compiler.deinit();
    compiler.compile_tests = options.compile_tests;
    compiler.compile(doc.tree.root) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            out.deinit();
            return null;
        },
    };
    const result = vm.interpret(&code);
    const w = &out.writer;
    try w.print("{t} after {d} instructions\nerror: {s}\n", .{ result, if (options.instructions > 0) vm.instruction_count else 0, vm.last_error orelse "none" });
    if (vm.last_error_position) |at| try w.print("at {d}:{d}\n", .{ at.line, at.column });
    try w.print("printed:\n{s}\n", .{traced.printed.written()});
    for (vm.report.warnings.items) |warning| try w.print("warning: {s} {any}\n", .{ warning.message, warning.position });
    try w.print("{d} nodes\n", .{vm.dag_builder.nodes.items.len});
    for (vm.dag_builder.nodes.items) |node| try w.print("{any}\n", .{node});
    try variables(vm, w);
    return try out.toOwnedSlice();
}

fn stepIn(vm: *VM) void {
    vm.debugging.?.goOn(vm, .step_in, .statement);
}

/// The script's variables in order of name, a run's own order being its table's.
fn variables(vm: *VM, w: *std.Io.Writer) !void {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(testing.allocator);
    var it = vm.globals.iterator();
    while (it.next()) |entry| {
        const val = entry.value_ptr.*;
        if (val.isNative() or val.isClass() or val.isModule()) continue;
        try names.append(testing.allocator, entry.key_ptr.*);
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.before);
    for (names.items) |name| {
        try w.print("{s} = ", .{name});
        try vm.globals.get(name).?.stringify(true, w);
        try w.writeAll("\n");
    }
}
