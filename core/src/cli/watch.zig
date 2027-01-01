//! `--watch` of `kupcad build` and `kupcad run`: runs the script, then again through its
//! `ScriptSession` whenever the `Watcher` sees it, a module it imports or a file it reads
//! change; under `build`, each run that succeeds writes the model as the export options say
//! (export_flags.zig).

const std = @import("std");
const watcher_mod = @import("../session/watcher.zig");
const Watcher = watcher_mod.Watcher;
const ScriptSession = @import("../session/session.zig").ScriptSession;
const Reporter = @import("reporter.zig").Reporter;
const build_cmd = @import("build_cmd.zig");
const debugger = @import("debugger.zig");
const limits = @import("../core/limits.zig");
const Outcome = @import("outcome.zig").Outcome;
const NativeVfs = @import("../vfs/native.zig").NativeVfs;
const ScriptRoot = @import("script_root.zig").ScriptRoot;
const ScriptOptions = @import("script_options.zig").ScriptOptions;
const ExportFlags = @import("export_flags.zig").ExportFlags;
const progress = @import("progress.zig");

/// Runs the script `options` name, then again on every change, until the process is
/// stopped: `exports` is what each run that succeeds writes (`kupcad build --watch`), null
/// for none (`kupcad run --watch`). A failure before the first run (the file, its folder,
/// the project's settings) is reported and ends it.
pub fn run(allocator: std.mem.Allocator, options: *ScriptOptions, exports: ?*const ExportFlags, reporter: Reporter) !Outcome {
    const io = reporter.io;
    const file_path = options.input_path;

    // The script reads and writes the disk from where its imports are
    var root = try ScriptRoot.open(io, allocator, file_path, reporter) orelse return .failure;
    defer root.deinit(io, allocator);
    var disk = NativeVfs.init(io, root.dir);
    var script_session = try ScriptSession.init(allocator, io, disk.vfs());
    defer script_session.deinit();
    // The watcher holds it for the life of the process
    const session = &script_session;
    // `run --watch`: what the script prints is the command's output, as under `run`
    if (exports == null) reporter.takeScriptOutput(&session.vm);
    // As a single run sets up, but a long-lived session caps the script heap: without a
    // limit given or the project's, the interactive default, so a runaway loop ends with an
    // error instead of the machine. --timeout holds each run, which evaluateWorkspace
    // starts it again for.
    const source = try build_cmd.setUp(allocator, session, &root, options, exports, limits.INTERACTIVE_MEMORY_LIMIT, reporter) orelse return .failure;
    session.vm.debugger_handler = debugger.terminalDebugger(reporter.io);
    defer allocator.free(source);

    _ = try session.workspace.addModule(root.path, source);
    try session.loadImports();

    var printer = EventPrinter{ .allocator = allocator, .session = session, .root = &root, .reporter = reporter, .exports = exports };
    var watcher = try Watcher.init(session, io, root.dir, printer.listener());
    defer watcher.deinit();
    // The script runs again on every change, an edit of an import that left its output the
    // same included: what is exported is the script's run, which the VM must hold after it,
    // and what `run --watch` shows is what the script prints
    watcher.run_again = root.path;

    // The first run is reported like any other, and a failed one is watched for a fix
    // (the command used to exit on it).
    _ = watcher.evaluate();
    reporter.err("Watching {s} and what it imports and reads; Ctrl+C stops.\n", .{file_path});
    try watcher.start();
    return .success;
}

/// Prints the watcher's events the way a single `kupcad build` or `run` reports:
/// diagnostics with their file, line and column, then a one-line summary, and with
/// `--errors json` the line a host reads (it told a compile error as a syntax one, and a
/// run's failure not at all).
pub const EventPrinter = struct {
    allocator: std.mem.Allocator,
    session: *ScriptSession,
    /// Where the script runs, and how it was named
    root: *const ScriptRoot,
    reporter: Reporter,
    /// What a run that succeeds writes (`build --watch`); null for nothing (`run --watch`).
    exports: ?*const ExportFlags = null,

    pub fn listener(self: *EventPrinter) watcher_mod.Listener {
        return .{ .ptr = self, .onEvent = onEvent };
    }

    fn onEvent(ptr: *anyopaque, event: watcher_mod.Event) void {
        const self: *EventPrinter = @ptrCast(@alignCast(ptr));
        switch (event) {
            // The progress line shows while a build runs, as under kupcad build, and nothing
            // while the watch waits
            .building => {
                progress.start(self.reporter, "{s} {s}", .{ if (self.exports != null) "Building" else "Running", std.fs.path.basename(self.root.input) });
                self.session.vm.progress = progress.core();
                progress.stage("running the script", .{});
            },
            .changed => |path| self.reporter.err("Changed: {s}\n", .{path}),
            .built => {
                defer progress.stop();
                self.reporter.err("{s} {s}\n", .{ if (self.exports != null) "Built" else "Ran", self.root.input });
                // A file that can't be written is reported, and the next build tries again
                if (self.exports) |exports| _ = exports.write(self.allocator, &self.session.vm, self.root.input, self.reporter) catch |err| {
                    self.reporter.err("Could not write the model: {s}\n", .{@errorName(err)});
                };
            },
            .failed => |failed| {
                progress.stop();
                build_cmd.reportEvaluationFailure(self.allocator, self.session, failed, self.root, self.reporter) catch |err| {
                    self.reporter.err("Build failed ({s}); the errors couldn't be printed: {s}\n", .{ self.root.input, @errorName(err) });
                };
            },
            .reload_failed => |r| self.reporter.err("Could not reload '{s}': {s}\n", .{ r.path, @errorName(r.err) }),
        }
    }
};
