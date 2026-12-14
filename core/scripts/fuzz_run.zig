//! `zig build fuzz-run`: a fuzzing session whose exit status says whether it found a
//! failure. Zig 0.17's `zig build fuzz --fuzz=N` reports a failing input and saves it as
//! `f/crash` in the cache, but exits 0: its build runner counts only the steps it made
//! before fuzzing, not what the fuzzer found after. This runs that session as a child
//! process, echoes its output and keeps it in `f/fuzz-output.txt` beside the crash (with
//! the `replay:` line a Locus target prints, which `zig build test -Dfuzz-replay=FILE` in
//! src/locus plays back), and exits 1 when the session saved a crash, reported a test that
//! failed or crashed, or failed itself.
//!
//! A run that panics ends its worker before it can print its `replay:` line, so Locus's
//! fuzz targets write each run's line into `f/draws-<kind>.txt` as the run draws, and clear
//! it when the run ends: a file left with a line is the run a crash interrupted (a hang
//! too: a watchdog stops a run past its wall-clock bound with a panic), and its line is
//! printed (and kept in the output) with the failure.
//!
//! A session may have a deadline in minutes: then it is stopped there, whatever runs it has
//! left, and passes unless it found a failure before it. A run count sized for a job's time
//! limit goes stale as the targets' checks grow dearer, and a job the limit cancels reports
//! nothing and keeps no corpus (the nightly's locus_solids, 3 nights of 16 by 2026-12-05).
//! The session runs in a process group of its own, so the stop reaches the build runner and
//! its test workers at once: a worker left running would hold the output pipe open, and a
//! build runner left running would report its killed worker as a failure.
//!
//! Arguments: the zig executable, the cache directory, the run count (`--fuzz=`'s), the
//! optimize mode (`-Doptimize=`'s: the outer build's, which the session would not inherit,
//! so `zig build fuzz-run -Doptimize=safe` fuzzes a ReleaseSafe build), the deadline in
//! minutes (0 for none), whether Locus's 2D targets replay each case reordered
//! (`-Dfuzz-reorder=`'s, `true` or `false`), and the fuzz target (`-Dfuzz-target=`'s), or
//! none for every target.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;

/// What the build runner prints of a fuzz test that failed: an error it returned (a failed
/// check) or a crash (a panic, a signal).
const FAILURE_MARKERS = [_][]const u8{ "exited with code", "terminated with signal", "input saved to" };
/// Bytes read from the session at a time.
const CHUNK = 64 * 1024;
/// A draws file's name around its kind (src/locus/src/fuzz_test.zig's `DrawLog`).
const DRAWS_PREFIX = "draws-";
const DRAWS_SUFFIX = ".txt";
/// The longest draws file read: a run's line is a few kilobytes.
const MAX_DRAWS_BYTES = 1 << 20;
/// Seconds in a minute, for the deadline.
const SECONDS_PER_MINUTE = 60;
/// How long the session's processes have to end on SIGTERM at the deadline before they are
/// killed outright, in seconds.
const STOP_GRACE_S = 30;
/// Whether the deadline can stop a session: it signals a process group, which Windows has
/// not (nor does Zig's fuzzer run there).
const HAS_DEADLINE = builtin.os.tag != .windows;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 7 or args.len > 8) {
        try std.Io.File.stderr().writeStreamingAll(io, "usage: fuzz_run ZIG CACHE_DIR RUNS OPTIMIZE MINUTES REORDER [TARGET]\n");
        std.process.exit(2);
    }
    const zig = args[1];
    const cache = args[2];
    const runs = args[3];
    const optimize = args[4];
    const minutes = try std.fmt.parseInt(u32, args[5], 10);
    if (minutes > 0 and !HAS_DEADLINE) {
        try std.Io.File.stderr().writeStreamingAll(io, "fuzz_run: a deadline needs process groups, which this system has not\n");
        std.process.exit(2);
    }
    const fuzz_dir = try std.fs.path.join(arena, &.{ cache, "f" });
    const crash = try std.fs.path.join(arena, &.{ fuzz_dir, "crash" });
    const output_path = try std.fs.path.join(arena, &.{ fuzz_dir, "fuzz-output.txt" });
    const cwd = std.Io.Dir.cwd();
    // A crash file the cache kept is an earlier session's, and so are its draws files
    cwd.deleteFile(io, crash) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    try cwd.createDirPath(io, fuzz_dir);
    {
        var dir = try cwd.openDir(io, fuzz_dir, .{ .iterate = true });
        defer dir.close(io);
        try deleteDraws(io, arena, dir);
    }

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ zig, "build", "fuzz", try std.fmt.allocPrint(arena, "--fuzz={s}", .{runs}), try std.fmt.allocPrint(arena, "-Doptimize={s}", .{optimize}) });
    try argv.append(arena, try std.fmt.allocPrint(arena, "-Dfuzz-reorder={s}", .{args[6]}));
    if (args.len == 8) try argv.append(arena, try std.fmt.allocPrint(arena, "-Dfuzz-target={s}", .{args[7]}));
    // A process group of its own (its leader's id), which the deadline stops whole
    var child = try std.process.spawn(io, .{ .argv = argv.items, .stdout = .inherit, .stderr = .pipe, .pgid = if (HAS_DEADLINE) 0 else null });
    var stopped = std.atomic.Value(bool).init(false);
    if (HAS_DEADLINE and minutes > 0) {
        const stopper = try std.Thread.spawn(.{}, stopAfter, .{ io, @as(i64, minutes) * SECONDS_PER_MINUTE, child.id.?, &stopped });
        stopper.detach();
    }

    // The session's output, echoed as it comes and kept
    const output_file = try cwd.createFile(io, output_path, .{});
    defer output_file.close(io);
    var output: std.ArrayList(u8) = .empty;
    const chunk = try arena.alloc(u8, CHUNK);
    while (true) {
        const n = child.stderr.?.readStreaming(io, &.{chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) continue;
        try std.Io.File.stderr().writeStreamingAll(io, chunk[0..n]);
        try output_file.writeStreamingAll(io, chunk[0..n]);
        try output.appendSlice(arena, chunk[0..n]);
    }
    const term = try child.wait(io);

    // Stopped at the deadline, the session's own end says nothing: what it found before is
    // in its output and the crash file
    const at_deadline = stopped.load(.acquire);
    var failed = false;
    if (!at_deadline) switch (term) {
        .exited => |code| if (code != 0) {
            failed = true;
        },
        else => failed = true,
    };
    for (FAILURE_MARKERS) |marker| failed = failed or std.mem.indexOf(u8, output.items, marker) != null;
    const saved = if (cwd.access(io, crash, .{})) true else |_| false;
    if (saved or failed) {
        // The line of a run a crash interrupted, kept with the output
        var dir = try cwd.openDir(io, fuzz_dir, .{ .iterate = true });
        defer dir.close(io);
        const interrupted = try interruptedRuns(io, arena, dir);
        if (interrupted.len > 0) {
            const note = try std.fmt.allocPrint(arena, "fuzz-run: the run a crash or a hang interrupted, from its draws:\n{s}", .{interrupted});
            try std.Io.File.stderr().writeStreamingAll(io, note);
            try output_file.writeStreamingAll(io, note);
        }
        var message: std.ArrayList(u8) = .empty;
        try message.print(arena, "fuzz-run: the session found a failure", .{});
        if (saved) try message.print(arena, "; its input is in {s}", .{crash});
        try message.print(arena, "; its output, with any replay: line, in {s}\n", .{output_path});
        try std.Io.File.stderr().writeStreamingAll(io, message.items);
        std.process.exit(1);
    }
    if (at_deadline) {
        const note = try std.fmt.allocPrint(arena, "fuzz-run: the session reached its {d}-minute deadline and was stopped; it found no failure\n", .{minutes});
        try std.Io.File.stderr().writeStreamingAll(io, note);
        try output_file.writeStreamingAll(io, note);
    }
}

/// Stops the process group `group` once `seconds` have passed, setting `stopped` first:
/// SIGTERM, then SIGKILL after `STOP_GRACE_S` for any process still there. A group that has
/// ended already is no error.
fn stopAfter(io: std.Io, seconds: i64, group: posix.pid_t, stopped: *std.atomic.Value(bool)) void {
    io.sleep(.fromSeconds(seconds), .awake) catch return;
    stopped.store(true, .release);
    posix.kill(-group, .TERM) catch return;
    io.sleep(.fromSeconds(STOP_GRACE_S), .awake) catch return;
    posix.kill(-group, .KILL) catch {};
}

/// The lines the draws files in `dir` hold, each ending in a line break: the runs that
/// never ended (a run that does clears its file). Empty when there are none.
fn interruptedRuns(io: std.Io, arena: std.mem.Allocator, dir: std.Io.Dir) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !isDraws(entry.name)) continue;
        try names.append(arena, try arena.dupe(u8, entry.name));
    }
    // In the order of their names, whatever the directory's
    std.mem.sort([]const u8, names.items, {}, lessName);
    var out: std.ArrayList(u8) = .empty;
    for (names.items) |name| {
        const text = std.mem.trim(u8, try dir.readFileAlloc(io, name, arena, .limited(MAX_DRAWS_BYTES)), " \r\n");
        if (text.len == 0) continue;
        try out.print(arena, "{s}\n", .{text});
    }
    return out.items;
}

/// Deletes the draws files in `dir`.
fn deleteDraws(io: std.Io, arena: std.mem.Allocator, dir: std.Io.Dir) !void {
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind == .file and isDraws(entry.name)) try names.append(arena, try arena.dupe(u8, entry.name));
    }
    for (names.items) |name| try dir.deleteFile(io, name);
}

fn isDraws(name: []const u8) bool {
    return std.mem.startsWith(u8, name, DRAWS_PREFIX) and std.mem.endsWith(u8, name, DRAWS_SUFFIX);
}

fn lessName(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "fuzz_run: the deadline stops the session's whole process group, a child it started included" {
    if (!HAS_DEADLINE) return error.SkipZigTest;
    const io = std.testing.io;
    // A shell that leaves a child holding its output pipe: the pipe ends only when both are
    // gone, as a fuzz session's output does with the build runner's workers
    var child = try std.process.spawn(io, .{ .argv = &.{ "/bin/sh", "-c", "sleep 600 & sleep 600" }, .stdout = .ignore, .stderr = .pipe, .pgid = 0 });
    var stopped = std.atomic.Value(bool).init(false);
    const stopper = try std.Thread.spawn(.{}, stopAfter, .{ io, 1, child.id.?, &stopped });
    var chunk: [64]u8 = undefined;
    while (true) {
        const n = child.stderr.?.readStreaming(io, &.{&chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) continue;
    }
    _ = try child.wait(io);
    try std.testing.expect(stopped.load(.acquire));
    // The stopper's grace sleep would outlast the test: it is left to end with the process
    stopper.detach();
}

test "fuzz_run: the draws files left with a line are the runs a crash interrupted" {
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    // A run that ended (cleared), one a panic interrupted, and a file of something else
    try tmp.dir.writeFile(io, .{ .sub_path = "draws-overlay.txt", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "draws-solids.txt", .data = "replay: solids 0 3 4 1" });
    try tmp.dir.writeFile(io, .{ .sub_path = "crash", .data = "replay: not a draws file" });
    try std.testing.expectEqualStrings("replay: solids 0 3 4 1\n", try interruptedRuns(io, arena, tmp.dir));
    // A new session starts with none
    try deleteDraws(io, arena, tmp.dir);
    try std.testing.expectEqualStrings("", try interruptedRuns(io, arena, tmp.dir));
    try tmp.dir.access(io, "crash", .{});
}
