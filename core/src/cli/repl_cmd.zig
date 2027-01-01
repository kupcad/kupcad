//! `kupcad repl`: a session typed line by line (session/repl.zig), going on from a script
//! when one is named. What an input is worth is printed on stdout as `inspect` shows it; the
//! prompts, and what is wrong with an input, go to stderr. Without a terminal it reads the
//! lines piped in and prompts for none. Nothing is drawn, and no file is written but by an
//! input that exports one.

const std = @import("std");
const build_cmd = @import("build_cmd.zig");
const param_flags = @import("param_flags.zig");
const memory_flag = @import("memory_flag.zig");
const time_flag = @import("time_flag.zig");
const script_options = @import("script_options.zig");
const ScriptOptions = script_options.ScriptOptions;
const ScriptRoot = @import("script_root.zig").ScriptRoot;
const ScriptSession = @import("../session/session.zig").ScriptSession;
const repl_mod = @import("../session/repl.zig");
const Repl = repl_mod.Repl;
const NativeVfs = @import("../vfs/native.zig").NativeVfs;
const debugger = @import("debugger.zig");
const variables = @import("../debug/variables.zig");
const VM = @import("../vm/vm.zig").VM;
const LineEditor = @import("line_editor.zig").LineEditor;
const HardStop = @import("hard_stop.zig").HardStop;
const Args = @import("args.zig").Args;
pub const Outcome = @import("outcome.zig").Outcome;
const Reporter = @import("reporter.zig").Reporter;
const limits = @import("../core/limits.zig");
const progress = @import("progress.zig");
const stop_key = @import("stop_key.zig");

/// What is typed to the session itself and not run, at the start of an input.
const Command = enum { @".exit", @".help", @".reset", @".vars" };
const PROMPT = "> ";
/// For the rest of an input that isn't finished.
const CONTINUED_PROMPT = ".. ";
/// What a session of no script is named in the messages that name one, and where its imports
/// are relative to: a file of the current directory, which needn't exist.
const NO_SCRIPT = "repl";

pub const USAGE =
    \\Usage: kupcad repl [file.kup] [options]
    \\
    \\Runs what is typed line by line, each printing its value; with a script, which is
    \\run first, its variables, functions and model are there. The session is in no file:
    \\what is typed is gone when it ends.
    \\
    \\Options:
    \\
++ param_flags.USAGE ++ memory_flag.USAGE ++ time_flag.USAGE ++
    \\  -h, --help                Show this help
    \\
;

const HELP =
    \\Type KupCAD code to run it and see its value. What you define stays for the next lines.
    \\  .vars   Show what has a name: variables with their values, functions, classes, modules
    \\  .reset  Start again: what was typed is gone, and the script is read and run anew
    \\  .help   Show this
    \\  .exit   End the session (Ctrl+D too)
    \\  Ctrl+C  Stop what runs, or drop what is typed. If it doesn't stop, again after two
    \\          seconds ends the session
    \\
;

pub fn execute(init: std.process.Init, allocator: std.mem.Allocator, args_iter: *Args) !Outcome {
    stop_key.listen(init.io);
    const reporter: Reporter = .forProcess(init);
    if (std.Io.File.stdin().isTty(init.io) catch false) {
        var terminal: Terminal = .{ .io = init.io };
        defer terminal.editor.deinit(allocator);
        return run(allocator, args_iter, init.environ_map, &terminal, reporter);
    }
    var buffer: [4096]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(init.io, &buffer);
    var piped: Piped = .{ .reader = &stdin.interface };
    return run(allocator, args_iter, init.environ_map, &piped, reporter);
}

/// Runs `kupcad repl` with the remaining CLI arguments (`next() ?[]const u8`) in `environ`, on
/// the lines of `lines` (`next(allocator, prompt) !?[]u8`, each the allocator's; null at their
/// end, error.Interrupted for Ctrl+C; `peek() !?[]const u8`, the start of the one
/// after where there is one already; `forget()` drops those there; `interactive`, whether a person types them). A script
/// that fails is a failure, reported as `kupcad run` does; an input that fails isn't.
pub fn run(allocator: std.mem.Allocator, args: anytype, environ: *const std.process.Environ.Map, lines: anytype, reporter: Reporter) !Outcome {
    var options = try ScriptOptions.parse(allocator, args, environ, reporter, .session, USAGE) orelse return .failure;
    defer options.deinit(allocator);
    const scripted = options.input_path.len > 0;
    if (!scripted) options.input_path = NO_SCRIPT;
    var root = try ScriptRoot.open(reporter.io, allocator, options.input_path, reporter) orelse return .failure;
    defer root.deinit(reporter.io, allocator);
    var start: Start = .first;
    while (true) switch (try runSession(allocator, &options, &root, scripted, start, lines, reporter)) {
        .exit => return .success,
        .failed => return .failure,
        .reset => start = .again,
    };
}

const Start = enum { first, again };
/// How a session ended: `.exit` or the end of the lines, `.reset`, or its script failing at
/// the first start.
pub const Ended = enum { exit, reset, failed };

/// A session from its start to its end: the script run, when there is one, and the lines
/// answered. Started again, one whose script fails goes on all the same, for the next
/// `.reset` after it is fixed.
fn runSession(allocator: std.mem.Allocator, options: *ScriptOptions, root: *const ScriptRoot, scripted: bool, start: Start, lines: anytype, reporter: Reporter) !Ended {
    var disk = NativeVfs.init(reporter.io, root.dir);
    var session = try ScriptSession.init(allocator, reporter.io, disk.vfs());
    defer session.deinit();
    // The session takes the parameters, unless the script can't be read, and the next one
    // needs them
    defer if (session.params.map.count() > 0) std.mem.swap(@TypeOf(options.params), &options.params, &session.params);
    reporter.takeScriptOutput(&session.vm);

    const source = source: {
        if (scripted) {
            if (try build_cmd.setUp(allocator, &session, root, options, null, null, reporter)) |read| break :source read;
        } else if (try build_cmd.applySettings(allocator, &session, root, options, null, reporter)) {
            break :source try allocator.dupe(u8, "");
        }
        if (start == .first) return .failed;
        break :source try allocator.dupe(u8, "");
    };
    defer allocator.free(source);
    // The first run ends with the process, as any command's does; the session is there by now
    if (start == .again and lines.interactive) stop_key.stops(&session);
    defer stop_key.stops(null);
    session.vm.debugger_handler = debugger.terminalDebugger(reporter.io);
    {
        progress.start(reporter, "Running {s}", .{std.fs.path.basename(options.input_path)});
        defer progress.stop();
        session.vm.progress = progress.core();
        defer session.vm.progress = .none;
        // The script's run may be ended with the process, as under kupcad run; an input's is
        // not: the session is worth more than what it is stuck in
        var hard_stop: HardStop = .{ .reporter = reporter, .input = options.input_path };
        hard_stop.arm(&session.vm, options.timeout_ms);
        defer session.vm.run_watch.overrun = null;
        stop_key.nothingAsked();
        if (!try build_cmd.evaluate(allocator, &session, root, source, reporter) and start == .first) return .failed;
    }

    var repl = try Repl.init(&session, root.path, source);
    defer repl.deinit();
    if (lines.interactive) {
        stop_key.stops(&session);
        switch (start) {
            .first => reporter.err("KupCAD session. .help shows the commands, .exit ends it.\n", .{}),
            .again => reporter.err("Started again.\n", .{}),
        }
    }
    return converse(allocator, &repl, lines, reporter);
}

/// Answers each input of `lines` until they end, or one is `.exit` or `.reset`.
pub fn converse(allocator: std.mem.Allocator, repl: *Repl, lines: anytype, reporter: Reporter) !Ended {
    // The input typed so far, of several lines when the first ones don't finish it
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(allocator);
    // Why what is typed isn't finished, once that is known
    var unfinished: ?[]u8 = null;
    defer if (unfinished) |why| allocator.free(why);

    while (true) {
        const next = lines.next(allocator, if (input.items.len == 0) PROMPT else CONTINUED_PROMPT) catch |err| {
            if (err != error.Interrupted) return err;
            input.clearRetainingCapacity();
            if (unfinished) |why| allocator.free(why);
            unfinished = null;
            continue;
        };
        const line = next orelse break;
        defer allocator.free(line);
        if (unfinished) |why| allocator.free(why);
        unfinished = null;
        if (input.items.len == 0) {
            if (trimmed(line).len == 0) continue;
            if (commandOf(line)) |command| {
                switch (command) {
                    .@".exit" => return .exit,
                    .@".reset" => return .reset,
                    .@".help" => reporter.err(HELP, .{}),
                    .@".vars" => try printNames(allocator, &repl.session.vm, reporter),
                }
                continue;
            }
        }
        try input.appendSlice(allocator, line);
        if (try lines.peek()) |following| if (commandOf(following) == null and repl_mod.goesOn(following)) {
            try input.append(allocator, '\n');
            continue;
        };

        switch (try answer(allocator, repl, input.items, reporter)) {
            .unfinished => |why| {
                unfinished = why;
                try input.append(allocator, '\n');
                continue;
            },
            // What was pasted after it was meant to follow what it did
            .stopped => lines.forget(),
            .refused, .shown, .failed => {},
        }
        input.clearRetainingCapacity();
    }
    if (input.items.len == 0) return .exit;
    // Held for a line that never came, it hasn't run
    if (unfinished == null) switch (try answer(allocator, repl, input.items, reporter)) {
        .unfinished => |why| unfinished = why,
        else => {},
    };
    if (unfinished) |why| reporter.err("Error: {s}\n", .{why});
    return .exit;
}

/// Prints what has a name at the top level, a line each. Nothing of the script's runs for it.
fn printNames(allocator: std.mem.Allocator, vm: *const VM, reporter: Reporter) !void {
    const names = try variables.topLevel(vm, null, allocator);
    defer allocator.free(names);
    if (names.len == 0) return reporter.err("Nothing has a name yet.\n", .{});
    var shown: std.Io.Writer.Allocating = .init(allocator);
    defer shown.deinit();
    const w = &shown.writer;
    for (names) |global| {
        switch (global.kind()) {
            .variable => {
                try w.print("{s} = ", .{global.name});
                try variables.writeShown(global.held, w);
            },
            .function => try w.print("def {s}", .{global.name}),
            .class => try w.print("class {s}", .{global.name}),
            .module => try w.print("module {s}", .{global.name}),
        }
        try w.writeByte('\n');
    }
    reporter.out("{s}", .{shown.written()});
}

/// Runs `input` and prints what it came to; why it is unfinished is the caller's.
fn answer(allocator: std.mem.Allocator, repl: *Repl, input: []const u8, reporter: Reporter) !repl_mod.Answer {
    var shown: std.Io.Writer.Allocating = .init(allocator);
    defer shown.deinit();
    stop_key.nothingAsked();
    const came_to = came_to: {
        progress.start(reporter, "Running", .{});
        defer progress.stop();
        repl.session.vm.progress = progress.core();
        defer repl.session.vm.progress = .none;
        break :came_to try repl.evaluate(input, &shown.writer);
    };
    switch (came_to) {
        .unfinished => {},
        .shown => reporter.out("{s}\n", .{shown.written()}),
        .refused => |why| {
            defer came_to.deinit(allocator);
            reporter.err("Error: {s}\n", .{why});
            return .{ .refused = &.{} };
        },
        .failed => {}, // the VM said why
        .stopped => reporter.err("Stopped.\n", .{}),
    }
    return came_to;
}

fn commandOf(line: []const u8) ?Command {
    return std.meta.stringToEnum(Command, trimmed(line));
}

fn trimmed(line: []const u8) []const u8 {
    return std.mem.trim(u8, line, " \t\r");
}

/// The lines typed on the terminal.
const Terminal = struct {
    io: std.Io,
    editor: LineEditor = .{},
    interactive: bool = true,

    pub fn next(self: *Terminal, allocator: std.mem.Allocator, prompt: []const u8) !?[]u8 {
        return self.editor.read(allocator, self.io, prompt);
    }

    pub fn peek(self: *Terminal) !?[]const u8 {
        return self.editor.peek(self.io);
    }

    pub fn forget(self: *Terminal) void {
        self.editor.forget();
    }
};

/// The lines piped in.
pub const Piped = struct {
    reader: *std.Io.Reader,
    interactive: bool = false,

    pub fn next(self: *Piped, allocator: std.mem.Allocator, _: []const u8) !?[]u8 {
        var line: std.Io.Writer.Allocating = .init(allocator);
        defer line.deinit();
        // A longer one is refused as too long by what was read of it
        _ = self.reader.streamDelimiterLimit(&line.writer, '\n', .limited(limits.MAX_SOURCE_BYTES + 1)) catch |err| switch (err) {
            error.StreamTooLong => _ = try self.reader.discardDelimiterExclusive('\n'),
            else => return err,
        };
        const ended = self.reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => null,
            else => return err,
        };
        if (ended == null and line.written().len == 0) return null;
        return try allocator.dupe(u8, std.mem.trimEnd(u8, line.written(), "\r"));
    }

    /// Waits for it, so a script piped in runs the same however fast it comes.
    pub fn peek(self: *Piped) !?[]const u8 {
        return self.reader.peekDelimiterExclusive('\n') catch |err| switch (err) {
            // Longer than the buffer, or the last
            error.StreamTooLong, error.EndOfStream => if (self.reader.bufferedLen() > 0) self.reader.buffered() else null,
            error.ReadFailed => return err,
        };
    }

    /// Nothing stops an input but not the process: there is no one at the keyboard.
    pub fn forget(_: *Piped) void {}
};
