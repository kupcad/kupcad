//! The language's benchmark: each script in a folder (core/bench/language) run by a `kupcad`
//! binary, `kupcad run <script>`, and timed. It times a binary, not a build of its own, so
//! CI can time the `kupcad` of the commit before a push against the pushed one's
//! (scripts/bench_compare.zig runs this with each), whatever the commit before held.
//!
//! A script's first line gives its budget, `# budget: <ms> ms`, a laptop's (ReleaseSafe, as
//! releases are built, on an Apple M-series laptop) with a 20% margin, as Locus's benchmark
//! has them: it prints a line per script, `<name> <ms> ms  budget <ms> ms`, to stderr, and
//! exits 1 when a script is past its budget. A script that fails fails the run (exit 2).
//!
//! Arguments: the scripts' folder, then the binary. Run it as
//! `zig run core/scripts/lang_bench.zig -- core/bench/language zig-out/bin/kupcad`, or
//! `zig build bench-language` (ReleaseSafe: `-Doptimize=ReleaseSafe`).

const std = @import("std");

/// How much slower than its budget a script may run before the run exits 1.
const MARGIN: f64 = 1.2;
/// What a script's first line begins with, its budget after it.
const BUDGET_PREFIX = "# budget: ";
/// The longest script read for its budget line.
const MAX_SCRIPT_BYTES = 64 * 1024;
/// Bytes read from a run at a time.
const CHUNK = 64 * 1024;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        try std.Io.File.stderr().writeStreamingAll(io, "usage: lang_bench SCRIPTS_DIR KUPCAD\n");
        std.process.exit(2);
    }
    const dir_path = args[1];
    const kupcad = args[2];

    var names: std.ArrayList([]const u8) = .empty;
    {
        var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".kup")) try names.append(arena, try arena.dupe(u8, entry.name));
        }
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    if (names.items.len == 0) return error.NoScripts;

    var out: std.ArrayList(u8) = .empty;
    var over = false;
    for (names.items) |name| {
        const path = try std.fs.path.join(arena, &.{ dir_path, name });
        const source = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(MAX_SCRIPT_BYTES));
        const budget = budgetOf(source) orelse {
            try std.Io.File.stderr().writeStreamingAll(io, try std.fmt.allocPrint(arena, "lang_bench: {s} has no `# budget: <ms> ms` first line\n", .{path}));
            std.process.exit(2);
        };
        const ms = try timeRun(io, arena, kupcad, path);
        const late = ms > budget * MARGIN;
        out.clearRetainingCapacity();
        try out.print(arena, "{s:<48} {d:>9.2} ms  budget {d:>7.1} ms{s}\n", .{ name[0 .. name.len - ".kup".len], ms, budget, if (late) "  REGRESSION" else "" });
        try std.Io.File.stderr().writeStreamingAll(io, out.items);
        over = over or late;
    }
    if (over) std.process.exit(1);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The budget a script's first line gives, in milliseconds, or null without one.
fn budgetOf(source: []const u8) ?f64 {
    const line = source[0 .. std.mem.indexOfScalar(u8, source, '\n') orelse source.len];
    if (!std.mem.startsWith(u8, line, BUDGET_PREFIX)) return null;
    const rest = std.mem.trim(u8, line[BUDGET_PREFIX.len..], " \r");
    if (!std.mem.endsWith(u8, rest, " ms")) return null;
    return std.fmt.parseFloat(f64, rest[0 .. rest.len - " ms".len]) catch null;
}

/// `kupcad run <path>` once, in milliseconds. A run that fails prints what it said and
/// ends the benchmark.
fn timeRun(io: std.Io, allocator: std.mem.Allocator, kupcad: []const u8, path: []const u8) !f64 {
    const started = std.Io.Timestamp.now(io, .awake);
    var child = try std.process.spawn(io, .{ .argv = &.{ kupcad, "run", path }, .stdout = .ignore, .stderr = .pipe });
    var said: std.ArrayList(u8) = .empty;
    const chunk = try allocator.alloc(u8, CHUNK);
    while (true) {
        const n = child.stderr.?.readStreaming(io, &.{chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        try said.appendSlice(allocator, chunk[0..n]);
    }
    const term = try child.wait(io);
    const ms = @as(f64, @floatFromInt(started.durationTo(std.Io.Timestamp.now(io, .awake)).toNanoseconds())) / 1e6;
    const ok = switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!ok) {
        try std.Io.File.stderr().writeStreamingAll(io, said.items);
        try std.Io.File.stderr().writeStreamingAll(io, try std.fmt.allocPrint(allocator, "lang_bench: {s} failed\n", .{path}));
        std.process.exit(2);
    }
    return ms;
}

test "lang_bench: a script's budget is its first line's, and a script without one has none" {
    try std.testing.expectEqual(@as(?f64, 500), budgetOf("# budget: 500 ms\nputs 1\n"));
    try std.testing.expectEqual(@as(?f64, 12.5), budgetOf("# budget: 12.5 ms"));
    try std.testing.expectEqual(@as(?f64, null), budgetOf("puts 1\n# budget: 500 ms\n"));
    try std.testing.expectEqual(@as(?f64, null), budgetOf("# budget: 500\n"));
    try std.testing.expectEqual(@as(?f64, null), budgetOf(""));
}
