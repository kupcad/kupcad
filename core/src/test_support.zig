//! Helpers shared by tests across the codebase.

const std = @import("std");

const VM = @import("vm/vm.zig").VM;
const InterpretResult = @import("vm/vm.zig").InterpretResult;
const chunk = @import("vm/chunk.zig");
const Document = @import("frontend/document.zig").Document;
const Compiler = @import("compiler/compiler.zig").Compiler;
const api = @import("api.zig");
const ErrorKind = @import("vm/error_kind.zig").ErrorKind;
const value = @import("core/value.zig");
const disassembler = @import("tools/dev/disassembler.zig");
const MemoryVfs = @import("vfs/memory.zig").MemoryVfs;
const preview_frame = @import("preview/frame.zig");
const model_mod = @import("exporters/model.zig");
const ExportFormat = @import("exporters/format.zig").ExportFormat;

/// A script that runs far past any time limit a test gives (a hundred million turns of a
/// loop), yet ends: a time limit that stopped working fails the test instead of hanging the
/// run, as `while true` did.
pub const PAST_ANY_TIME_LIMIT = "i = 0\nwhile i < 100_000_000\n  i += 1\nend\ncube(1)\n";

/// A preview frame's header as a front end's types read it (@kupcad/protocol's), strictly:
/// a field renamed or added fails the test that reads it.
pub const FrameHeader = struct {
    protocolVersion: u32,
    document: ?[]const u8,
    kind: []const u8,
    parts: []const struct { name: []const u8, count: u32, nodes: []const []const u8, color: ?[]const u8, opacity: f64, volume: ?f64, size: ?[3]f64, provisional: bool = false, source: ?struct { line: u32, column: u32, file: ?[]const u8 } },
    warnings: []const struct { message: []const u8, line: ?u32, column: ?u32, file: ?[]const u8 },
    output: []const u8,
    outputCut: bool,
    params: struct { schema: std.json.Value, values: std.json.Value },
    @"error": ?struct { message: []const u8, line: ?u32, column: ?u32, param: ?[]const u8, path: []const std.json.Value },
    timing: struct { runMs: f64, renderMs: f64 },
};

/// The frame `bytes` read back: its header (FrameHeader) owned by `arena`, its body
/// borrowed from `bytes`.
pub fn readFrame(arena: std.mem.Allocator, bytes: []const u8) !struct { header: FrameHeader, body: []const u8 } {
    const split = try preview_frame.split(bytes);
    return .{ .header = try std.json.parseFromSliceLeaky(FrameHeader, arena, split.header, .{ .allocate = .alloc_always }), .body = split.body };
}

/// Kernel-computed numbers (volumes, bounds) are compared with this absolute tolerance.
pub const NUMBER_TOLERANCE = 1e-9;

/// `rescue <Kind> => e` for every runtime error kind, each giving "<Kind>: <message>",
/// so an expected string checks the error's class as well as its message.
const RESCUE_BY_KIND = blk: {
    var text: []const u8 = "";
    for (@typeInfo(ErrorKind).@"enum".field_names) |kind| text = text ++ "rescue " ++ kind ++ " => e\n  \"" ++ kind ++ ": \" + e.message\n";
    break :blk text;
};

/// Call first in a test that drives a failure path whose warning is the expected outcome
/// (a rejected lockfile, a refused connection), and restore the level when it ends:
///
///     const warnings = test_support.expectWarnings();
///     defer warnings.restore();
///
/// The test runner prints every warning a test logs, so these expected ones buried real
/// problems and made `zig build test` print a "failed command" line though every test
/// passed. Errors are still counted and still fail the test. The restore is the test's
/// own: `zig build test` runs tests through the runner's server mode, which doesn't reset
/// the level between them, so one quieted test hid the warnings of every test after it.
pub fn expectWarnings() ExpectedWarnings {
    defer std.testing.log_level = .err;
    return .{ .previous = std.testing.log_level };
}

pub const ExpectedWarnings = struct {
    previous: std.log.Level,

    pub fn restore(self: ExpectedWarnings) void {
        std.testing.log_level = self.previous;
    }
};

/// A VM with the standard library, muted: its errors are what a test expects, and the
/// test runner treats logged errors as failures. Script output (puts) stays out of the log.
pub fn initVm() !VM {
    return initVmWith(std.testing.allocator);
}

/// `initVm` on `allocator`: one that records no stack traces, for a test whose scripts are
/// heavy (the testing allocator unwinds the stack on every allocation and free).
pub fn initVmWith(allocator: std.mem.Allocator) !VM {
    return api.newVm(allocator, std.testing.io, null, .{ .muted = true, .silent = true });
}

/// `expected` and `actual` are one point, within `tolerance` in each coordinate.
pub fn expectPointWithin(expected: [2]f64, actual: [2]f64, tolerance: f64) !void {
    try std.testing.expectApproxEqAbs(expected[0], actual[0], tolerance);
    try std.testing.expectApproxEqAbs(expected[1], actual[1], tolerance);
}

/// `expectPointWithin` at a fixed `tolerance`, for a file's tests to name once:
/// `const expectPoint = support.pointChecker(1e-12);`. Five files each wrote their own.
pub fn pointChecker(comptime tolerance: f64) fn ([2]f64, [2]f64) anyerror!void {
    return struct {
        fn check(expected: [2]f64, actual: [2]f64) anyerror!void {
            return expectPointWithin(expected, actual, tolerance);
        }
    }.check;
}

/// Compiles and runs `source` on `vm`. A syntax error fails the test.
pub fn runOn(vm: *VM, source: []const u8) !InterpretResult {
    return runWith(std.testing.allocator, vm, source);
}

/// `runOn`, parsing and compiling with `allocator` (the one `vm` was made with, in a test
/// that fails allocations).
pub fn runWith(allocator: std.mem.Allocator, vm: *VM, source: []const u8) !InterpretResult {
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    if (doc.diagnostics.len > 0) {
        std.debug.print("syntax error in test script: {s}\n", .{doc.diagnostics[0].message});
        return error.SyntaxError;
    }
    var out_chunk = chunk.Chunk.init();
    defer out_chunk.free(allocator);
    var comp = Compiler.forDocument(allocator, &doc, &out_chunk, vm);
    defer comp.deinit();
    try comp.compile(doc.tree.root);
    return vm.interpret(&out_chunk);
}

/// The format a test writes the model of the script run on `vm` in, by what the model is:
/// a drawing (any Sketch or Path, which only a 2D format holds) SVG, as the preview shows
/// one; Solids of the exact engine only STEP; other Solids (or ghosts) glb.
pub fn modelFormat(allocator: std.mem.Allocator, vm: *VM) !ExportFormat {
    var model = try model_mod.collectModel(allocator, vm);
    defer model.deinit(allocator);
    if (model.sketches.items.len + model.paths.items.len > 0) return .svg;
    var parts = try model_mod.handlesOf(allocator, vm, model.solids.items, model.ghosts);
    defer parts.deinit(allocator);
    for (parts.items) |part| {
        if (part.engine != .brep_native) return .glb;
    }
    return if (parts.items.len > 0) .step else .glb;
}

/// Wraps `src` so the global `r` holds the rescued error as "<Kind>: <message>", or
/// "no error" when nothing was raised.
pub fn rescued(comptime src: []const u8) []const u8 {
    return "r = begin\n  " ++ src ++ "\n  \"no error\"\n" ++ RESCUE_BY_KIND ++ "end";
}

/// `text` `times` over, at compile time: a test's long input.
pub fn repeat(comptime text: []const u8, comptime times: usize) []const u8 {
    @setEvalBranchQuota(10 * times);
    var out: []const u8 = "";
    for (0..times) |_| out = out ++ text;
    return out;
}

/// What a script should leave in the global `r`.
pub const Expected = union(enum) {
    nums: []const f64,
    num: f64,
    boolean: bool,
    str: []const u8,
    nil,
};

/// A file a test script reads (`import_json`, `import_stl`).
pub const ScriptFile = struct { path: []const u8, data: []const u8 };

pub const ScriptCase = struct {
    src: []const u8,
    expected: Expected,
    /// Collect before every instruction, so a value a native forgot to root is swept at once.
    gc_stress: bool = false,
    /// When given, the script's file system holds these and nothing else (a MemoryVfs).
    files: []const ScriptFile = &.{},
    /// The most time the script may take, when its test is that it takes little. The time
    /// measured is the script's own work: a build that collects at every allocation
    /// (`-Dgc-stress`) doesn't in such a case, where the collections took many times the
    /// limit and say nothing of the work. What a collection does to it is another case's.
    time_limit_ms: ?u64 = null,
};

/// Runs each script on a fresh VM and checks its `r`; names the offending script on failure.
pub fn expectScripts(cases: []const ScriptCase) !void {
    for (cases) |case| {
        errdefer std.debug.print("script:\n{s}\n", .{case.src});
        var vm = try initVm();
        defer vm.deinit();
        // What failed the run, beside the script: a failure read `expected .ok, found
        // .runtime_error`, and the VM's errors are muted in tests
        errdefer if (vm.last_error) |message| std.debug.print("error: {s}\n", .{message});
        var files = MemoryVfs.init(std.testing.allocator);
        defer files.deinit();
        for (case.files) |file| try files.vfs().writeFile(file.path, file.data);
        if (case.files.len > 0) vm.vfs = files.vfs();
        vm.hooks.setZealousGc(case.gc_stress);
        if (case.time_limit_ms) |limit| {
            vm.gc.stress = false;
            vm.setTimeLimit(limit);
        }
        try std.testing.expectEqual(InterpretResult.ok, try runOn(&vm, case.src));
        const r = vm.globals.get("r") orelse return error.MissingGlobal;
        try expectValue(case.expected, r);
    }
}

/// Runs each script, expecting it to fail with `expected` (as a whole run: an uncaught error).
pub fn expectRuns(expected: InterpretResult, sources: []const []const u8) !void {
    for (sources) |src| {
        errdefer std.debug.print("script:\n{s}\n", .{src});
        var vm = try initVm();
        defer vm.deinit();
        errdefer if (vm.last_error) |message| std.debug.print("error: {s}\n", .{message});
        try std.testing.expectEqual(expected, try runOn(&vm, src));
    }
}

pub fn expectValue(expected: Expected, r: value.Value) !void {
    switch (expected) {
        .nums => |want| {
            try std.testing.expect(r.isArray());
            const items = r.asArray().items.items;
            try std.testing.expectEqual(want.len, items.len);
            for (want, items) |w, item| {
                try std.testing.expect(item.isNumber());
                try std.testing.expectApproxEqAbs(w, item.asNumber(), NUMBER_TOLERANCE);
            }
        },
        .num => |want| {
            try std.testing.expect(r.isNumber());
            try std.testing.expectApproxEqAbs(want, r.asNumber(), NUMBER_TOLERANCE);
        },
        .boolean => |want| {
            try std.testing.expect(r.isBool());
            try std.testing.expectEqual(want, r.asBool());
        },
        .str => |want| {
            try std.testing.expect(r.isString());
            try std.testing.expectEqualStrings(want, r.asString().chars);
        },
        .nil => try std.testing.expect(r.isNil()),
    }
}

/// Fails the allocation numbered `index` and no other: std.testing.FailingAllocator fails
/// every one after it too, so what a caller that swallowed the failure went on with never
/// shows. It never grows a block in place, so an arena on it allocates for every new buffer.
pub const FailOnce = struct {
    backing: std.mem.Allocator,
    index: usize,
    count: usize = 0,
    failed: bool = false,

    pub fn allocator(self: *FailOnce) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *FailOnce = @ptrCast(@alignCast(ctx));
        defer self.count += 1;
        if (self.count == self.index) {
            self.failed = true;
            return null;
        }
        return self.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *FailOnce = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ra);
    }
};

/// Runs `run(context, allocator)` once for every allocation it makes, failing that one
/// allocation. Each run must free everything it allocated, and must either fail or give
/// exactly what a run without failures gives (`run` returns its result as bytes it
/// allocated): a run that swallowed a failure and went on with less would hide a bug.
///
/// The runs allocate through a checking allocator that records no stack traces: the
/// testing allocator captures one on every allocation and free (by DWARF unwinding on
/// macOS, about 20 µs), and a sweep that replays a run once per allocation spent most of
/// its time there. Double frees and writes after free are still caught, and leaks are
/// counted by the failing allocator.
pub fn expectAllocationFailuresHandled(context: anytype, comptime run: fn (@TypeOf(context), std.mem.Allocator) anyerror![]const u8) !void {
    const expected = try run(context, std.testing.allocator);
    defer std.testing.allocator.free(expected);
    var checked: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{ .stack_trace_frames = 0 });
    // A leak is the failing allocator's to report (every allocation goes through it), as a
    // failed test; asserting here as well turned that into an abort.
    defer _ = checked.deinitLog(false);
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        errdefer std.debug.print("with allocation {d} failing\n", .{fail_index});
        var failing = std.testing.FailingAllocator.init(checked.allocator(), .{ .fail_index = fail_index });
        const allocator = failing.allocator();
        const done = if (run(context, allocator)) |bytes| blk: {
            defer allocator.free(bytes);
            if (failing.has_induced_failure) try std.testing.expectEqualStrings(expected, bytes);
            // A run that reached no failing allocation has seen every allocation fail.
            break :blk !failing.has_induced_failure;
        } else |err| blk: {
            if (!failing.has_induced_failure) return err; // a failure that wasn't induced
            break :blk false;
        };
        try std.testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
        if (done) return;
    }
}

/// The opcodes `c` starts with must be `expected`, in order, whatever their operands
/// (instructions are stepped over with the disassembler, which knows each one's length:
/// byte offsets broke whenever an operand changed).
pub fn expectOps(c: *const chunk.Chunk, expected: []const chunk.OpCode) !void {
    var sink: std.Io.Writer.Discarding = .init(&.{});
    var offset: usize = 0;
    for (expected, 0..) |op, n| {
        errdefer std.debug.print("instruction {d} at byte {d}\n", .{ n, offset });
        try std.testing.expect(offset < c.code.items.len);
        try std.testing.expectEqual(op, @as(chunk.OpCode, @fromBackingInt(c.code.items[offset])));
        offset = try disassembler.disassembleInstruction(c, offset, &sink.writer);
    }
}

/// Where the `n`th instruction of `c` starts.
pub fn instructionAt(c: *const chunk.Chunk, n: usize) !usize {
    var sink: std.Io.Writer.Discarding = .init(&.{});
    var offset: usize = 0;
    for (0..n) |_| offset = try disassembler.disassembleInstruction(c, offset, &sink.writer);
    return offset;
}

/// `inputs` as a fuzz test's corpus, for a test that reads its input with `smith.slice` into a
/// buffer of `max_bytes`: each as testing.Smith reads a slice, its length (4 bytes,
/// little-endian) and then its bytes. Given as they are, an input's first 4 bytes were read as
/// its length, so a plain test run replayed every input without its start; and one longer
/// than the buffer is read as empty, so it is refused. Free with freeFuzzCorpus.
pub fn fuzzCorpus(allocator: std.mem.Allocator, inputs: []const []const u8, max_bytes: usize) ![]const []const u8 {
    for (inputs, 0..) |input, n| if (input.len > max_bytes) {
        std.debug.print("fuzz corpus input {d} is {d} bytes, past the {d} the test reads\n", .{ n, input.len, max_bytes });
        return error.FuzzInputTooLong;
    };
    const corpus = try allocator.alloc([]const u8, inputs.len);
    var encoded: usize = 0;
    errdefer {
        for (corpus[0..encoded]) |entry| allocator.free(entry);
        allocator.free(corpus);
    }
    for (inputs, corpus) |input, *entry| {
        const bytes = try allocator.alloc(u8, 4 + input.len);
        std.mem.writeInt(u32, bytes[0..4], @intCast(input.len), .little);
        @memcpy(bytes[4..], input);
        entry.* = bytes;
        encoded += 1;
    }
    return corpus;
}

pub fn freeFuzzCorpus(allocator: std.mem.Allocator, corpus: []const []const u8) void {
    for (corpus) |entry| allocator.free(entry);
    allocator.free(corpus);
}
