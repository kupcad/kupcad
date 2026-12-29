//! `kupcad dev bench`: times a script's phases, parse, compile, VM run and the evaluation of
//! the geometry it builds, over several repetitions, and reports the medians (one cold run
//! with the profiler attached, which it used to be, measured the profiler as much as the
//! script, and never evaluated the DAG, so the kernel's share stayed invisible). With them,
//! the memory of a run: what the memory limit counts, and the process's peak.

const std = @import("std");
const Document = @import("../frontend/document.zig").Document;
const Compiler = @import("../compiler/compiler.zig").Compiler;
const chunk = @import("../vm/chunk.zig");
const VM = @import("../vm/vm.zig").VM;
const value = @import("../core/value.zig");
const limits = @import("../core/limits.zig");
const registry = @import("../stdlib/registry.zig");
const profiler_mod = @import("../vm/profiler.zig");
const Stopwatch = @import("../core/stopwatch.zig").Stopwatch;
const process_memory = @import("../core/process_memory.zig");

const BYTES_PER_MIB = 1024 * 1024;

pub const Options = struct {
    /// Runs to time; the report gives each phase's median.
    repeat: usize = 5,
    /// Evaluate the geometry the script left (the kernel's work) as a phase of its own.
    evaluate: bool = true,
    /// Attach the tracing profiler to one extra run and include its table.
    profile: bool = true,
};

pub const Phase = enum { parse, compile, run, evaluate };

/// What one run held when it ended, as the memory limit counts it (`GC.bytes_allocated`):
/// the same on every machine, so a figure to compare between versions.
pub const Counted = struct {
    /// Heap, graph tables and geometry together: what `max_memory_limit` is held against.
    total: usize,
    /// The kernel's share, for the shapes evaluated.
    geometry: usize,
};

pub const Report = struct {
    /// Median nanoseconds per phase.
    median_ns: std.EnumArray(Phase, u64),
    repeat: usize,
    /// Whether the script left geometry to evaluate (else `evaluate` is 0).
    evaluated: bool,
    counted: Counted,
    /// The most memory the process held over the timed runs, as the system counts it: the
    /// kernel's working memory during an operation included, which `counted` leaves out.
    /// Null where the system has no such figure.
    process_peak: ?u64,
    /// The profiler's function table, when asked for; owned.
    profile: ?[]u8,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Report) void {
        if (self.profile) |p| self.allocator.free(p);
    }

    pub fn writeText(self: *const Report, w: *std.Io.Writer, file_path: []const u8) !void {
        try w.print("=== KupCAD Benchmark: {s} ({d} runs, medians) ===\n", .{ file_path, self.repeat });
        var total: u64 = 0;
        inline for (.{ .{ Phase.parse, "Parse" }, .{ Phase.compile, "Compile" }, .{ Phase.run, "VM run" }, .{ Phase.evaluate, "Evaluate" } }) |row| {
            const ns = self.median_ns.get(row[0]);
            total += ns;
            try w.print("{s:<9} {d:>9.3} ms\n", .{ row[1], ms(ns) });
        }
        try w.print("Total     {d:>9.3} ms\n", .{ms(total)});
        if (!self.evaluated) try w.writeAll("(the script left no geometry to evaluate)\n");
        try w.print("\nMemory counted {d:>9.3} MiB (geometry {d:.3} MiB)\n", .{ mib(self.counted.total), mib(self.counted.geometry) });
        if (self.process_peak) |peak| try w.print("Process peak   {d:>9.3} MiB\n", .{mib(peak)});
        if (self.profile) |p| {
            try w.writeAll("\n");
            try w.writeAll(p);
        }
    }

    pub fn writeJson(self: *const Report, w: *std.Io.Writer) !void {
        try std.json.Stringify.value(.{
            .repeat = self.repeat,
            .evaluated = self.evaluated,
            .median_ns = .{
                .parse = self.median_ns.get(.parse),
                .compile = self.median_ns.get(.compile),
                .run = self.median_ns.get(.run),
                .evaluate = self.median_ns.get(.evaluate),
            },
            .memory = .{
                .counted_bytes = self.counted.total,
                .geometry_bytes = self.counted.geometry,
                .process_peak_bytes = self.process_peak,
            },
        }, .{ .whitespace = .indent_2 }, w);
        try w.writeAll("\n");
    }

    fn ms(ns: u64) f64 {
        return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
    }

    fn mib(bytes: u64) f64 {
        return @as(f64, @floatFromInt(bytes)) / BYTES_PER_MIB;
    }
};

/// Times `source` as `options` say. A script that doesn't parse, compile or run fails with
/// error.ParseError, error.CompileError or error.RuntimeError.
pub fn run(allocator: std.mem.Allocator, io: std.Io, source: []const u8, options: Options) !Report {
    const repeat = @max(options.repeat, 1);
    var samples = std.EnumArray(Phase, []u64).initUndefined();
    inline for (comptime std.enums.values(Phase)) |phase| samples.set(phase, try allocator.alloc(u64, repeat));
    defer inline for (comptime std.enums.values(Phase)) |phase| allocator.free(samples.get(phase));

    var evaluated = false;
    var counted: Counted = .{ .total = 0, .geometry = 0 };
    for (0..repeat) |i| {
        const timed = try timeOnce(allocator, io, source, options.evaluate, null);
        inline for (comptime std.enums.values(Phase)) |phase| samples.get(phase)[i] = timed.ns.get(phase);
        evaluated = timed.evaluated;
        counted = timed.counted;
    }
    // Read before the profiled run, whose tables aren't the script's
    const process_peak = process_memory.peakBytes();

    var report: Report = .{ .median_ns = .initFill(0), .repeat = repeat, .evaluated = evaluated, .counted = counted, .process_peak = process_peak, .profile = null, .allocator = allocator };
    inline for (comptime std.enums.values(Phase)) |phase| report.median_ns.set(phase, median(samples.get(phase)));

    if (options.profile) {
        var profile: std.Io.Writer.Allocating = .init(allocator);
        errdefer profile.deinit();
        _ = try timeOnce(allocator, io, source, false, &profile.writer);
        report.profile = try profile.toOwnedSlice();
    }
    return report;
}

const Timed = struct { ns: std.EnumArray(Phase, u64), evaluated: bool, counted: Counted };

/// One cold run through every phase. With `profile_out`, the profiler is attached and its
/// table written there (that run's times aren't representative, so it is never sampled).
fn timeOnce(allocator: std.mem.Allocator, io: std.Io, source: []const u8, evaluate: bool, profile_out: ?*std.Io.Writer) !Timed {
    var ns = std.EnumArray(Phase, u64).initFill(0);
    var clock = Stopwatch.start(io);

    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    if (doc.diagnostics.len > 0) return error.ParseError;
    ns.set(.parse, clock.lap());

    // Set up by hand, as api.newVm does for every other run: the tools layer may not import
    // the API. Muted and silent: the script's own output (puts, print, inspect, benchmark)
    // went into the report, once per run, and the timings don't depend on it being shown.
    var vm = try VM.init(allocator, io);
    defer vm.deinit();
    vm.mute_errors = true;
    vm.line_index = &doc.line_index;
    try registry.registerStandardLibrary(&vm);
    vm.host.print_handler = null;
    var program = chunk.Chunk.init();
    defer program.free(allocator);
    var compiler = Compiler.forDocument(allocator, &doc, &program, &vm);
    defer compiler.deinit();
    compiler.compile(doc.tree.root) catch return error.CompileError;
    ns.set(.compile, clock.lap());

    var profiler = profiler_mod.Profiler.init(allocator, io);
    defer profiler.deinit();
    if (profile_out != null) vm.profiler = &profiler;
    if (vm.interpret(&program) != .ok) return error.RuntimeError;
    ns.set(.run, clock.lap());
    if (profile_out) |w| try profiler.dumpProfile(w);

    var evaluated = false;
    if (evaluate) {
        evaluated = try evaluateModel(&vm, vm.finalValue(), 0);
        if (evaluated) ns.set(.evaluate, clock.lap());
    }
    const counted: Counted = .{ .total = vm.gc.countedBytes(), .geometry = vm.geometryBytes() };
    return .{ .ns = ns, .evaluated = evaluated, .counted = counted };
}

/// Evaluates every shape the script left as its model: a Solid, a Sketch, an Assembly's parts,
/// an Array's items. Whether there was one. A script ending in a Sketch, an Assembly or an
/// Array (every heavy example) was timed with no evaluation at all, as if it had no geometry.
fn evaluateModel(vm: *VM, val: value.Value, depth: usize) anyerror!bool {
    if (val.isGeometry()) {
        _ = try vm.ensureConcrete(val);
        return true;
    }
    if (val.isCrossSection()) {
        _ = try vm.ensureConcreteCrossSection(val);
        return true;
    }
    if (depth >= limits.MAX_MODEL_NESTING) return false;
    const items = if (val.isAssembly())
        val.asAssembly().parts.items.items
    else if (val.isArray())
        val.asArray().items.items
    else
        return false;
    var any = false;
    for (items) |item| {
        if (try evaluateModel(vm, item, depth + 1)) any = true;
    }
    return any;
}

fn median(values: []u64) u64 {
    std.mem.sort(u64, values, {}, std.sort.asc(u64));
    return values[values.len / 2];
}
