//! The production-grade performance budgets (MILESTONES.md, "Performance", M5 entry gate):
//! a wall-clock and a peak-memory budget for each named workload, set from measurements
//! taken at M5's entry (budgets.txt beside this file), not guessed. Unlike the benchmark
//! (main.zig, ReleaseFast, a case against the commit before), these are absolute and in
//! ReleaseSafe, as releases are built.
//!
//! The workloads: three of the benchmark's cases (box ×1000, the 2,000-face polyhedron, 64
//! pegs joined to a plate), each run in a process of its own through a counting allocator,
//! and the edge matrix's full tier, the test binary `zig build budgets` builds in
//! ReleaseSafe with `-Dedge-matrix=true -Dtest-filter="edge matrix"`, run as a process.
//! A benchmark case's time is its median a repetition (repeated as in main.zig) and its
//! memory the most bytes it held allocated at once, which is the same on every machine; the
//! matrix's time is the process's and its memory the process's peak resident set (it
//! allocates through the testing allocators, which no wrapper reaches). A run's figure is
//! the median of `--runs` processes (the matrix's of `--matrix-runs`); a figure past its
//! budget fails the run.
//!
//! `zig build budgets` checks; `zig build budgets -- --record` prints each workload's
//! measured median, least and most as budgets.txt's lines, to set the budgets from (the
//! margins are budgets.txt's, see there). Run without `--matrix` (the binary itself,
//! zig-out or the cache), it measures the benchmark cases alone, in seconds. Every figure is a laptop's (an Apple M-series
//! laptop, nothing else heavy running): a shared runner needs budgets of its own.

const std = @import("std");
const bench = @import("main.zig");

/// The budgets: one line a workload (see the file's header).
const BUDGETS = @embedFile("budgets.txt");
/// The edge matrix's workload name in budgets.txt.
const MATRIX = "edge matrix, full tier";
/// The benchmark's cases measured here, by their names in main.zig.
const CASES = [_][]const u8{ "box ×1000", "polyhedron of 2,000 faces", "64 pegs joined to a plate" };
/// Processes a benchmark case is measured in, and the matrix, unless the arguments say.
const DEFAULT_RUNS = 7;
const DEFAULT_MATRIX_RUNS = 3;
/// The most a measuring child prints.
const MAX_CHILD_OUTPUT = 4096;
/// Bytes in a kibibyte, as the figures are printed.
const KIB = 1024;

/// One process's measurement.
const Sample = struct {
    ms: f64,
    /// Peak bytes: allocated at once (a case), or resident (the matrix).
    bytes: u64,
};

/// A workload's samples, summarised.
const Summary = struct {
    ms: Spread,
    bytes: Spread,
};

const Spread = struct {
    median: f64,
    least: f64,
    most: f64,

    fn of(values: []f64) Spread {
        std.mem.sort(f64, values, {}, std.sort.asc(f64));
        const n = values.len;
        const median = if (n % 2 == 1) values[n / 2] else (values[n / 2 - 1] + values[n / 2]) / 2;
        return .{ .median = median, .least = values[0], .most = values[n - 1] };
    }
};

/// A budget line of budgets.txt.
const Budget = struct {
    name: []const u8,
    ms: f64,
    bytes: f64,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    // A child: `budgets one <case>` runs a benchmark case and prints its sample
    if (args.len == 3 and std.mem.eql(u8, args[1], "one")) return runOne(io, args[2]);

    var matrix: ?[]const u8 = null;
    var runs: usize = DEFAULT_RUNS;
    var matrix_runs: usize = DEFAULT_MATRIX_RUNS;
    var record = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--record")) {
            record = true;
        } else if (std.mem.eql(u8, arg, "--runs") and i + 1 < args.len) {
            i += 1;
            runs = try std.fmt.parseInt(usize, args[i], 10);
        } else if (std.mem.eql(u8, arg, "--matrix-runs") and i + 1 < args.len) {
            i += 1;
            matrix_runs = try std.fmt.parseInt(usize, args[i], 10);
        } else if (std.mem.eql(u8, arg, "--matrix") and i + 1 < args.len) {
            i += 1;
            matrix = args[i];
        } else {
            try std.Io.File.stderr().writeStreamingAll(io, "usage: budgets [--matrix TEST_BINARY] [--runs N] [--matrix-runs N] [--record]\n");
            std.process.exit(2);
        }
    }
    if (runs == 0 or matrix_runs == 0) return error.NoRuns;
    const budgets = try parseBudgets(arena, BUDGETS);

    var out: std.ArrayList(u8) = .empty;
    var failed = false;
    for (CASES) |name| {
        const samples = try arena.alloc(Sample, runs);
        for (samples) |*s| s.* = try measure(io, arena, &.{ args[0], "one", name }, .case);
        failed = try report(arena, &out, name, samples, budgets, record, "heap") or failed;
    }
    if (matrix) |path| {
        const samples = try arena.alloc(Sample, matrix_runs);
        for (samples) |*s| s.* = try measure(io, arena, &.{path}, .process);
        failed = try report(arena, &out, MATRIX, samples, budgets, record, "rss") or failed;
    }
    try std.Io.File.stdout().writeStreamingAll(io, out.items);
    if (failed and !record) {
        try std.Io.File.stderr().writeStreamingAll(io, "budgets: a workload is past its budget (test/bench/budgets.txt)\n");
        std.process.exit(1);
    }
}

/// Runs the benchmark case `name` as main.zig runs it, through a counting allocator, and
/// prints `<ms a repetition> <peak bytes>`.
fn runOne(io: std.Io, name: []const u8) !void {
    const case = for (bench.CASES) |c| {
        if (std.mem.eql(u8, c.name, name)) break c;
    } else return error.UnknownCase;
    var counting: Counting = .{ .child = std.heap.smp_allocator };
    const allocator = counting.allocator();
    const started = std.Io.Timestamp.now(io, .awake);
    for (0..case.repeat) |_| try case.run(allocator);
    const ns = started.durationTo(std.Io.Timestamp.now(io, .awake)).toNanoseconds();
    if (counting.live.load(.monotonic) != 0) return error.Leaked;
    var buf: [64]u8 = undefined;
    const line = try std.fmt.bufPrint(&buf, "{d} {d}\n", .{ @as(f64, @floatFromInt(ns)) / 1e6 / @as(f64, @floatFromInt(case.repeat)), counting.peak.load(.monotonic) });
    try std.Io.File.stdout().writeStreamingAll(io, line);
}

/// How a process's sample is read: a case prints its own; the matrix is timed and its
/// resident set read from outside.
const Kind = enum { case, process };

fn measure(io: std.Io, allocator: std.mem.Allocator, argv: []const []const u8, kind: Kind) !Sample {
    const started = std.Io.Timestamp.now(io, .awake);
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .stdout = if (kind == .case) .pipe else .ignore,
        .stderr = .ignore,
        .request_resource_usage_statistics = true,
    });
    var printed: std.ArrayList(u8) = .empty;
    if (kind == .case) {
        var chunk: [MAX_CHILD_OUTPUT]u8 = undefined;
        while (true) {
            const n = child.stdout.?.readStreaming(io, &.{&chunk}) catch |err| switch (err) {
                error.EndOfStream => break,
                else => return err,
            };
            if (printed.items.len + n > MAX_CHILD_OUTPUT) return error.ChildOutputTooLong;
            try printed.appendSlice(allocator, chunk[0..n]);
        }
    }
    const term = try child.wait(io);
    const ns = started.durationTo(std.Io.Timestamp.now(io, .awake)).toNanoseconds();
    if (!term.success()) {
        std.debug.print("budgets: {s} failed ({any})\n", .{ argv[argv.len - 1], term });
        return error.WorkloadFailed;
    }
    if (kind == .process) return .{
        .ms = @as(f64, @floatFromInt(ns)) / 1e6,
        .bytes = child.resource_usage_statistics.getMaxRss() orelse return error.NoResidentSet,
    };
    var fields = std.mem.tokenizeAny(u8, printed.items, " \n");
    const ms = try std.fmt.parseFloat(f64, fields.next() orelse return error.BadChildOutput);
    const bytes = try std.fmt.parseInt(u64, fields.next() orelse return error.BadChildOutput, 10);
    return .{ .ms = ms, .bytes = bytes };
}

/// Appends the workload's line (or, recording, budgets.txt's line of measurements) and
/// whether it is past its budget.
fn report(allocator: std.mem.Allocator, out: *std.ArrayList(u8), name: []const u8, samples: []const Sample, budgets: []const Budget, record: bool, memory: []const u8) !bool {
    const ms = try allocator.alloc(f64, samples.len);
    const bytes = try allocator.alloc(f64, samples.len);
    for (samples, ms, bytes) |s, *m, *b| {
        m.* = s.ms;
        b.* = @floatFromInt(s.bytes);
    }
    const summary: Summary = .{ .ms = .of(ms), .bytes = .of(bytes) };
    if (record) {
        try out.print(allocator, "{s}\tmeasured {d} runs: {d:.2} ms ({d:.2}–{d:.2}), {d:.0} bytes {s} ({d:.0}–{d:.0})\n", .{ name, samples.len, summary.ms.median, summary.ms.least, summary.ms.most, summary.bytes.median, memory, summary.bytes.least, summary.bytes.most });
        return false;
    }
    const budget = for (budgets) |b| {
        if (std.mem.eql(u8, b.name, name)) break b;
    } else return error.NoBudget;
    const slow = summary.ms.median > budget.ms;
    const big = summary.bytes.median > budget.bytes;
    try out.print(allocator, "{s:<28} {d:>10.2} ms (budget {d:>9.1}) {d:>9.1} KiB {s} (budget {d:>9.1}){s}{s}\n", .{
        name,
        summary.ms.median,
        budget.ms,
        summary.bytes.median / KIB,
        memory,
        budget.bytes / KIB,
        if (slow) "  OVER TIME" else "",
        if (big) "  OVER MEMORY" else "",
    });
    return slow or big;
}

/// budgets.txt's budget lines, `<name>\t<ms>\t<bytes>`; `#` starts a comment line.
fn parseBudgets(allocator: std.mem.Allocator, text: []const u8) ![]Budget {
    var list: std.ArrayList(Budget) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, '\t');
        const name = fields.next() orelse return error.BadBudgetLine;
        const ms = try std.fmt.parseFloat(f64, fields.next() orelse return error.BadBudgetLine);
        const bytes = try std.fmt.parseFloat(f64, fields.next() orelse return error.BadBudgetLine);
        try list.append(allocator, .{ .name = name, .ms = ms, .bytes = bytes });
    }
    return list.toOwnedSlice(allocator);
}

/// An allocator counting the bytes held through it, and the most held at once. Atomic, so
/// a workload that allocates from several threads is counted whole.
const Counting = struct {
    child: std.mem.Allocator,
    live: std.atomic.Value(u64) = .init(0),
    peak: std.atomic.Value(u64) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grow(self: *Counting, n: usize) void {
        const now = self.live.fetchAdd(n, .monotonic) + n;
        _ = self.peak.fetchMax(now, .monotonic);
    }

    fn shrink(self: *Counting, n: usize) void {
        _ = self.live.fetchSub(n, .monotonic);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        const p = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.grow(len);
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;
        self.moved(memory.len, new_len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        const p = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        self.moved(memory.len, new_len);
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ret_addr);
        self.shrink(memory.len);
    }

    fn moved(self: *Counting, old: usize, new: usize) void {
        if (new > old) self.grow(new - old) else self.shrink(old - new);
    }
};
