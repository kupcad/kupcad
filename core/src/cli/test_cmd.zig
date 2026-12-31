//! `kupcad test`: runs the test blocks (`test("name") do ... end`, compiled only here:
//! compiler/compiler.zig's compileTestBlock) of the files named and of every file under
//! the directories named that holds one, each as `kupcad run` runs a script, and reports
//! how each test went from the run's report (vm/run_report.zig), as text or as one JSON
//! document. With `--watch` it runs them again whenever a file they depend on changes
//! (`Watched`).

const std = @import("std");
const api = @import("../api.zig");
const build_cmd = @import("build_cmd.zig");
const walker = @import("walker.zig");
const memory_flag = @import("memory_flag.zig");
const time_flag = @import("time_flag.zig");
const ScriptSession = @import("../session/session.zig").ScriptSession;
const NativeVfs = @import("../vfs/native.zig").NativeVfs;
const ScriptRoot = @import("script_root.zig").ScriptRoot;
const ScriptOptions = @import("script_options.zig").ScriptOptions;
const TestResult = @import("../vm/run_report.zig").TestResult;
const Args = @import("args.zig").Args;
pub const Outcome = @import("outcome.zig").Outcome;
const Reporter = @import("reporter.zig").Reporter;
const HardStop = @import("hard_stop.zig").HardStop;
const plural = @import("reporter.zig").plural;
const progress = @import("progress.zig");
const POLL_INTERVAL_MS = @import("../session/watcher.zig").POLL_INTERVAL_MS;

pub const USAGE =
    \\Usage: kupcad test [<file|dir>...] [--filter <text>] [--fail-fast] [--watch]
    \\                   [--format text|json] [--memory-limit <size>] [--timeout <time>]
    \\
    \\Runs the test blocks (test("name") do ... end) of the files named, and of every .kup
    \\file under the directories named (the current one without any) that holds one, except
    \\in hidden directories (.kupcad's installed packages). A test fails by an assertion
    \\(assert, assert_equal, assert_near) or any other error in its body. Fails when a test
    \\does, when a file doesn't run, or when no file holds a test.
    \\
    \\Options:
    \\  --filter <text>  Run only the tests whose name contains <text>; the rest are skipped
    \\  --fail-fast      Stop at the first test that fails or file that doesn't run: the
    \\                   tests after it in its file are skipped, the files after it not run
    \\  --watch          Run again whenever a file under the paths, a module one imports
    \\                   or a file one reads as data changes; Ctrl+C stops
    \\  --format <kind>  text (the default), or json: one document on stdout with each file's
    \\                   tests, their status, and a failure's message, line and column
    \\
++ memory_flag.USAGE ++ time_flag.USAGE ++
    \\  -h, --help       Show this help
    \\
;

const FILTER_FLAG = "--filter";
const FORMAT_FLAG = "--format";
const FAIL_FAST_FLAG = "--fail-fast";
const WATCH_FLAG = "--watch";

pub fn execute(init: std.process.Init, allocator: std.mem.Allocator, args_iter: *Args) !Outcome {
    return run(allocator, args_iter, init.environ_map, .forProcess(init));
}

const Format = enum { text, json };

/// What the arguments ask: the paths (the current directory without any), the filter, the
/// format, and the limits (the flags, else the environment, else the project's own).
const Options = struct {
    paths: std.ArrayList([]const u8) = .empty,
    filter: ?[]const u8 = null,
    format: Format = .text,
    fail_fast: bool = false,
    watch: bool = false,
    memory_limit: ?usize = null,
    timeout_ms: ?u64 = null,

    fn deinit(self: *Options, allocator: std.mem.Allocator) void {
        self.paths.deinit(allocator);
    }

    /// Null when an argument is wrong, reported.
    fn parse(allocator: std.mem.Allocator, args: anytype, environ: *const std.process.Environ.Map, reporter: Reporter) !?Options {
        var options: Options = .{};
        errdefer options.deinit(allocator);
        while (args.next()) |arg| {
            switch (memory_flag.take(arg, args, &options.memory_limit, reporter)) {
                .taken => continue,
                .refused => return options.refuse(allocator),
                .other => {},
            }
            switch (time_flag.take(arg, args, &options.timeout_ms, reporter)) {
                .taken => continue,
                .refused => return options.refuse(allocator),
                .other => {},
            }
            if (std.mem.eql(u8, arg, FILTER_FLAG)) {
                options.filter = args.next() orelse return options.missingValue(allocator, reporter, FILTER_FLAG);
            } else if (std.mem.eql(u8, arg, FORMAT_FLAG)) {
                const name = args.next() orelse return options.missingValue(allocator, reporter, FORMAT_FLAG);
                options.format = std.meta.stringToEnum(Format, name) orelse {
                    reporter.err("Error: {s} is text or json, not '{s}'\n", .{ FORMAT_FLAG, name });
                    return options.refuse(allocator);
                };
            } else if (std.mem.eql(u8, arg, FAIL_FAST_FLAG)) {
                options.fail_fast = true;
            } else if (std.mem.eql(u8, arg, WATCH_FLAG)) {
                options.watch = true;
            } else if (std.mem.startsWith(u8, arg, "-")) {
                reporter.err("Error: Unknown option '{s}'\n\n" ++ USAGE, .{arg});
                return options.refuse(allocator);
            } else {
                try options.paths.append(allocator, arg);
            }
        }
        if (options.paths.items.len == 0) try options.paths.append(allocator, ".");
        options.memory_limit = memory_flag.given(options.memory_limit, environ, reporter) catch return options.refuse(allocator);
        options.timeout_ms = time_flag.given(options.timeout_ms, environ, reporter) catch return options.refuse(allocator);
        return options;
    }

    fn missingValue(self: *Options, allocator: std.mem.Allocator, reporter: Reporter, flag: []const u8) ?Options {
        reporter.err("Error: Missing value after '{s}'\n\n" ++ USAGE, .{flag});
        return self.refuse(allocator);
    }

    fn refuse(self: *Options, allocator: std.mem.Allocator) ?Options {
        self.deinit(allocator);
        return null;
    }
};

/// Runs `kupcad test` with the remaining CLI arguments (`next() ?[]const u8`) in `environ`.
/// With `--watch` it runs until it is stopped: again after every change.
pub fn run(allocator: std.mem.Allocator, args: anytype, environ: *const std.process.Environ.Map, reporter: Reporter) !Outcome {
    var options = try Options.parse(allocator, args, environ, reporter) orelse return .failure;
    defer options.deinit(allocator);
    if (!options.watch) return runOnce(allocator, &options, reporter, null);
    while (true) {
        // Anew each time: a run's files, imports and data may be others than the last's
        var watched: Watched = try .init(allocator, reporter.io);
        defer watched.deinit();
        _ = try runOnce(allocator, &options, reporter, &watched);
        reporter.err("Watching the tests' files; Ctrl+C stops.\n", .{});
        const path = watched.waitForChange();
        reporter.err("\nChanged: {s}\n", .{path});
    }
}

/// One run of `kupcad test` with the arguments `args` (`--watch` among them or not), what
/// it depends on noted in `watched`: what each turn of `--watch` does.
pub fn runNoting(allocator: std.mem.Allocator, args: anytype, environ: *const std.process.Environ.Map, reporter: Reporter, watched: *Watched) !Outcome {
    var options = try Options.parse(allocator, args, environ, reporter) orelse return .failure;
    defer options.deinit(allocator);
    return runOnce(allocator, &options, reporter, watched);
}

fn runOnce(allocator: std.mem.Allocator, options: *const Options, reporter: Reporter, watched: ?*Watched) !Outcome {
    var found: Found = .{ .allocator = allocator };
    defer found.deinit();
    const unreadable = try walker.walkPaths(reporter, allocator, options.paths.items, &found, collectFile);
    // Seen as they are before they run: one edited while the tests run is a change
    if (watched) |w| for (found.files.items) |file| try w.note(file.path);

    var totals: Totals = .{ .files_failed = unreadable, .format = options.format, .reporter = reporter };
    defer totals.deinit();
    for (found.files.items, 0..) |file, at| {
        if (!runs(file, options)) continue;
        const failures = totals.files_failed + totals.tests_failed;
        try runFile(allocator, file.path, options, &totals, watched);
        if (options.fail_fast and totals.files_failed + totals.tests_failed > failures) {
            var left: usize = 0;
            for (found.files.items[at + 1 ..]) |later| left += @intFromBool(runs(later, options));
            totals.stopped = .{ .files_left = left };
            break;
        }
    }
    // The folders last, as the run left them: a file it wrote into one isn't a change, a
    // test file made in one later is. A path named that isn't there is watched for too.
    if (watched) |w| {
        for (options.paths.items) |path| try w.note(path);
        for (found.files.items) |file| try w.note(std.fs.path.dirname(file.path) orelse ".");
    }
    try totals.report();
    return if (totals.failed()) .failure else .success;
}

/// Whether the walk's `file` runs: one that holds a test, or one named outright, which runs
/// whether or not it holds one, as its author asked.
fn runs(file: File, options: *const Options) bool {
    return file.has_tests or isAmong(file.path, options.paths.items);
}

/// What `--watch` looks at between runs: the `.kup` files under the paths, the modules they
/// import (the ones their imports couldn't read too), the files their runs read as data,
/// and the folders the test files are in, where a new one is a change. Polled, as
/// `--watch` of `build` and `run` polls its script's.
pub const Watched = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    /// The current directory, which the paths are named from. Owned.
    cwd: [:0]u8,
    /// The modification time last seen of each path, by its one name (`nameOf`, owned), in
    /// the order noted; 0 for one that isn't there, so making it is a change.
    mtimes: std.StringArrayHashMapUnmanaged(i128) = .empty,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) !Watched {
        return .{ .allocator = allocator, .io = io, .cwd = try std.process.currentPathAlloc(io, allocator) };
    }

    pub fn deinit(self: *Watched) void {
        for (self.mtimes.keys()) |path| self.allocator.free(path);
        self.mtimes.deinit(self.allocator);
        self.allocator.free(self.cwd);
    }

    /// Watches `path` from here on, as it is now; one already watched stays as it was seen.
    fn note(self: *Watched, path: []const u8) !void {
        const name = try self.nameOf(path);
        errdefer self.allocator.free(name);
        if (self.mtimes.contains(name)) return self.allocator.free(name);
        try self.mtimes.put(self.allocator, name, self.mtimeOf(name));
    }

    /// The one name the file at `path` is watched by, however it was spelled: from the
    /// current directory, with the platform's separators (`.` for the directory itself).
    /// The walk names a file as its folder was named (`./tests/a.kup`, an absolute path,
    /// `tests\a.kup` on Windows) and an import by its module path (`tests/a.kup`): one file
    /// was watched twice, and told as changed by whichever spelling came first. Owned.
    fn nameOf(self: *const Watched, path: []const u8) ![]u8 {
        const absolute = try std.fs.path.resolve(self.allocator, &.{ self.cwd, path });
        defer self.allocator.free(absolute);
        const name = try std.fs.path.relativeAlloc(self.allocator, self.cwd, null, self.cwd, absolute);
        if (name.len > 0) return name;
        self.allocator.free(name);
        return self.allocator.dupe(u8, ".");
    }

    /// Watches what the run of the script at `root` in `session` depended on. The run took
    /// its imports from the VM, so they are read into the session's workspace here, as
    /// `--watch` of `build` and `run` reads its script's: the session's last use.
    fn noteRun(self: *Watched, session: *ScriptSession, root: *const ScriptRoot) !void {
        try session.loadImports();
        for (session.workspace.modules.items) |module| try self.noteUnder(root, module.path);
        var unread = session.unread_imports.keyIterator();
        while (unread.next()) |path| try self.noteUnder(root, path.*);
        for (session.nodes.items) |node| {
            for (node.files_read.items) |path| try self.noteUnder(root, path);
        }
    }

    /// `note`, for a path from the folder `root` runs its script in.
    fn noteUnder(self: *Watched, root: *const ScriptRoot, path: []const u8) !void {
        const shown = try root.shown(self.allocator, path);
        defer self.allocator.free(shown);
        try self.note(shown);
    }

    /// The first path noted that isn't as it was last seen (edited, made, removed, or put
    /// back older), every one seen as it is now; null when none changed.
    pub fn changed(self: *Watched) ?[]const u8 {
        var first: ?[]const u8 = null;
        for (self.mtimes.keys(), self.mtimes.values()) |path, *seen| {
            const now = self.mtimeOf(path);
            if (now == seen.*) continue;
            seen.* = now;
            if (first == null) first = path;
        }
        return first;
    }

    /// Waits until a path changes, and returns it.
    fn waitForChange(self: *Watched) []const u8 {
        while (true) {
            self.io.sleep(std.Io.Duration.fromMilliseconds(POLL_INTERVAL_MS), .awake) catch {};
            if (self.changed()) |path| return path;
        }
    }

    fn mtimeOf(self: *const Watched, path: []const u8) i128 {
        const stat = std.Io.Dir.cwd().statFile(self.io, path, .{}) catch return 0;
        return stat.mtime.nanoseconds;
    }
};

/// A .kup file the walk found, and whether its top level holds a test block.
const File = struct { path: []u8, has_tests: bool };

const Found = struct {
    allocator: std.mem.Allocator,
    files: std.ArrayList(File) = .empty,

    fn deinit(self: *Found) void {
        for (self.files.items) |file| self.allocator.free(file.path);
        self.files.deinit(self.allocator);
    }
};

/// walker's callback: notes the file and whether it holds a test block. A file that doesn't
/// parse counts as holding one: its run reports the syntax error, as a test file's must.
fn collectFile(io: std.Io, allocator: std.mem.Allocator, file_path: []const u8, source: []const u8, context: ?*anyopaque) anyerror!void {
    _ = io;
    const found: *Found = @ptrCast(@alignCast(context.?));
    const has_tests = if (api.Document.parse(allocator, source)) |parsed| blk: {
        var doc = parsed;
        defer doc.deinit();
        break :blk doc.diagnostics.len > 0 or api.hasTestBlocks(&doc.tree);
    } else |_| true;
    const path = try found.allocator.dupe(u8, file_path);
    errdefer found.allocator.free(path);
    try found.files.append(found.allocator, .{ .path = path, .has_tests = has_tests });
}

fn isAmong(path: []const u8, paths: []const []const u8) bool {
    for (paths) |given| if (std.mem.eql(u8, path, given)) return true;
    return false;
}

/// A test as the JSON document tells it.
const TestJson = struct {
    name: []const u8,
    status: []const u8,
    failure: ?[]const u8 = null,
    /// The reason a test's own `skip:` gave.
    skip_reason: ?[]const u8 = null,
    line: ?u32 = null,
    column: ?u32 = null,
};

/// A file as the JSON document tells it: whether its run went through, and its tests.
const FileJson = struct {
    path: []const u8,
    ran: bool,
    tests: []const TestJson,
};

const Totals = struct {
    format: Format,
    reporter: Reporter,
    /// Files that held a test, or were named.
    files: usize = 0,
    /// Files that couldn't be read, or whose run stopped (a syntax error, an error outside
    /// any test, a time or memory limit).
    files_failed: usize = 0,
    passed: usize = 0,
    tests_failed: usize = 0,
    skipped: usize = 0,
    /// Under `--fail-fast`, set at the first failure: how many files were left to run.
    stopped: ?struct { files_left: usize } = null,
    /// For the json format: each file's results, copied (the session's go with the file).
    results: std.ArrayList(FileJson) = .empty,
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),

    fn deinit(self: *Totals) void {
        self.arena.deinit();
    }

    fn failed(self: Totals) bool {
        return self.files_failed > 0 or self.tests_failed > 0 or self.files == 0;
    }

    /// Counts and, for the json format, keeps the tests of the file at `path`.
    fn add(self: *Totals, path: []const u8, ran: bool, tests: []const TestResult) !void {
        self.files += 1;
        if (!ran) self.files_failed += 1;
        for (tests) |t| switch (t.status) {
            .passed => self.passed += 1,
            .failed => self.tests_failed += 1,
            .skipped => self.skipped += 1,
            .running => {},
        };
        if (self.format == .text) return self.printFile(path, ran, tests);
        const arena = self.arena.allocator();
        const copies = try arena.alloc(TestJson, tests.len);
        for (tests, copies) |t, *copy| copy.* = .{
            .name = try arena.dupe(u8, t.name),
            .status = if (t.status == .running) "stopped" else @tagName(t.status),
            .failure = if (t.failure) |f| try arena.dupe(u8, f) else null,
            .skip_reason = if (t.marked) |mark| (if (mark.reason) |r| try arena.dupe(u8, r) else null) else null,
            .line = if (t.position) |p| p.line else null,
            .column = if (t.position) |p| p.column else null,
        };
        try self.results.append(arena, .{ .path = try arena.dupe(u8, path), .ran = ran, .tests = copies });
    }

    fn printFile(self: *Totals, path: []const u8, ran: bool, tests: []const TestResult) void {
        const reporter = self.reporter;
        reporter.out("{s}\n", .{path});
        for (tests) |t| switch (t.status) {
            .passed => reporter.out("  ok   {s}\n", .{t.name}),
            // Its own `skip:` is told, so it isn't forgotten; one a flag left out isn't
            .skipped => if (t.marked) |mark| {
                if (mark.reason) |reason| reporter.out("  skip {s}: {s}\n", .{ t.name, reason }) else reporter.out("  skip {s}\n", .{t.name});
            },
            .failed => {
                reporter.out("  FAIL {s}\n", .{t.name});
                var lines = std.mem.splitScalar(u8, t.failure.?, '\n');
                while (lines.next()) |line| reporter.out("       {s}\n", .{line});
            },
            // The run stopped inside it: the stop was reported, and the file counts as failed
            .running => reporter.out("  FAIL {s}: the run stopped inside it\n", .{t.name}),
        };
        if (!ran) reporter.out("  FAIL the file didn't run\n", .{});
    }

    fn report(self: *Totals) !void {
        const reporter = self.reporter;
        if (self.format == .json) {
            var buffer: std.Io.Writer.Allocating = .init(self.arena.allocator());
            try std.json.Stringify.value(.{
                .passed = self.passed,
                .failed = self.tests_failed,
                .skipped = self.skipped,
                .files = self.files,
                .files_failed = self.files_failed,
                .results = self.results.items,
            }, .{ .whitespace = .indent_2 }, &buffer.writer);
            reporter.out("{s}\n", .{buffer.written()});
            return;
        }
        if (self.files == 0 and self.files_failed == 0) {
            reporter.err("No tests found: no file holds a test(\"name\") do ... end block\n", .{});
            return;
        }
        reporter.out("{d} passed, {d} failed", .{ self.passed, self.tests_failed });
        if (self.skipped > 0) reporter.out(", {d} skipped", .{self.skipped});
        reporter.out(" in {d} {s}", .{ self.files, plural(self.files, "file", "files") });
        if (self.files_failed > 0) reporter.out(", {d} {s} didn't run", .{ self.files_failed, plural(self.files_failed, "file", "files") });
        reporter.out("\n", .{});
        if (self.stopped) |stopped| {
            reporter.out("Stopped at the first failure (" ++ FAIL_FAST_FLAG ++ ")", .{});
            if (stopped.files_left > 0) reporter.out(": {d} {s} not run", .{ stopped.files_left, plural(stopped.files_left, "file", "files") });
            reporter.out("\n", .{});
        }
    }
};

/// Runs the tests of the file at `path` and reports each, counting in `totals`; what its
/// run depended on is noted in `watched`.
fn runFile(allocator: std.mem.Allocator, path: []const u8, options: *const Options, totals: *Totals, watched: ?*Watched) !void {
    const reporter = totals.reporter;
    var root = try ScriptRoot.open(reporter.io, allocator, path, reporter) orelse {
        return totals.add(path, false, &.{});
    };
    defer root.deinit(reporter.io, allocator);
    var disk = NativeVfs.init(reporter.io, root.dir);
    var session = try ScriptSession.init(allocator, reporter.io, disk.vfs());
    defer session.deinit();
    session.tests_in = root.path;
    session.vm.test_filter = options.filter;
    session.vm.test_fail_fast = options.fail_fast;
    var script_options: ScriptOptions = .{ .input_path = path, .memory_limit = options.memory_limit, .timeout_ms = options.timeout_ms };
    defer script_options.deinit(allocator);

    progress.start(reporter, "Testing {s}", .{std.fs.path.basename(path)});
    defer progress.stop();
    session.vm.progress = progress.core();
    // A watched run's process goes on to the next change: only its kernels are asked to stop
    var hard_stop: HardStop = .{ .reporter = reporter, .input = path };
    if (watched == null) hard_stop.arm(&session.vm, options.timeout_ms);
    const ran = try build_cmd.runScript(allocator, &session, &root, &script_options, null, reporter);
    progress.stop();
    if (watched) |w| try w.noteRun(&session, &root);
    try totals.add(path, ran, session.vm.report.tests.items);
}
