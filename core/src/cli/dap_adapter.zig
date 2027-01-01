//! The debug adapter: takes the Debug Adapter Protocol's requests and gives its answers and
//! events, and knows nothing of the stream they come by (dap_cmd.zig). It runs one script, as
//! `kupcad run` does, as a debug run unless the client wants none.
//!
//! Two threads are in it. One gives it what arrives (`receive`) and answers at once what needs
//! no paused run: breakpoints, a pause, a cancel, the end. The other (`serve`) owns the VM: it
//! sets the run up, runs it and, while it is paused, answers what reads it, one request after
//! the other. Nothing else touches the VM but what it lets any thread do (Attention,
//! Debugging's breakpoints).

const std = @import("std");
const json_text = @import("../core/json_text.zig");
const debugging_mod = @import("../vm/debugging.zig");
const run_report = @import("../vm/run_report.zig");
const VM = @import("../vm/vm.zig").VM;
const Paused = @import("../debug/paused.zig").Paused;
const ScriptSession = @import("../session/session.zig").ScriptSession;
const Stopwatch = @import("../core/stopwatch.zig").Stopwatch;
const build_cmd = @import("build_cmd.zig");
const ParamValues = @import("../core/param_values.zig").ParamValues;
const protocol = @import("dap_protocol.zig");
const dap_output = @import("dap_output.zig");
const Output = dap_output.Output;
const Launched = @import("dap_launched.zig").Launched;
const Paths = @import("dap_paths.zig").Paths;
const dap_pause = @import("dap_pause.zig");
const Pause = dap_pause.Pause;

const Debugging = debugging_mod.Debugging;
const SCRIPT = debugging_mod.SCRIPT;

/// KupCAD's one thread, as the protocol names threads.
pub const THREAD_ID = 1;
/// Why a request the run ended before is refused.
const ENDED = "the run has ended";
/// A body that says nothing: `.{}` is an empty list.
const NOTHING: struct {} = .{};
/// The exception filters a client sets.
const UNCAUGHT = "uncaught";
const RAISED = "raised";

/// What the log tells: nothing; each request with the time it took; what the messages hold
/// too, the script's values among them.
pub const Trace = enum { off, requests, values };

/// Where the adapter's messages go, one call a message, from either thread.
pub const Client = struct {
    context: *anyopaque,
    send: *const fn (context: *anyopaque, json: []const u8) void,
};

pub const Options = struct {
    environ: *const std.process.Environ.Map,
    /// The parameters' values the command line gives; a launch's own win over them. The
    /// command's, which outlives the adapter.
    params: ParamValues = .{},
    /// The host's limit on what the script may hold, over the project's.
    memory_limit: ?usize = null,
    trace: Trace = .off,
};

const Command = enum {
    initialize,
    launch,
    setBreakpoints,
    setExceptionBreakpoints,
    configurationDone,
    threads,
    stackTrace,
    scopes,
    variables,
    evaluate,
    @"continue",
    next,
    stepIn,
    stepOut,
    pause,
    terminate,
    disconnect,
    cancel,
    breakpointLocations,
    loadedSources,
    exceptionInfo,
};

/// A message as the adapter reads one.
const Envelope = struct {
    seq: i64 = 0,
    type: []const u8 = "",
    command: []const u8 = "",
    arguments: std.json.Value = .null,
};

pub const Request = struct {
    /// Holds all the request does.
    arena: *std.heap.ArenaAllocator,
    seq: i64,
    command: Command,
    arguments: std.json.Value,

    fn deinit(self: Request) void {
        const backing = self.arena.child_allocator;
        self.arena.deinit();
        backing.destroy(self.arena);
    }
};

pub const Source = struct { name: []const u8, path: []const u8 };

pub const Failed = error{ OutOfMemory, BadArguments };

/// `request`'s arguments; what of them the adapter doesn't know is left.
pub fn argumentsOf(comptime T: type, request: Request) Failed!T {
    const given: std.json.Value = if (request.arguments == .null) .{ .object = .empty } else request.arguments;
    return std.json.parseFromValueLeaky(T, request.arena.allocator(), given, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.BadArguments,
    };
}

/// Whether `json` is the client's last message, told without answering it.
pub fn isLast(allocator: std.mem.Allocator, json: []const u8) bool {
    if (protocol.tooDeep(json)) return false;
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const message = std.json.parseFromSliceLeaky(struct { type: []const u8, command: []const u8 }, arena.allocator(), json, .{ .ignore_unknown_fields = true }) catch return false;
    return std.mem.eql(u8, message.type, "request") and std.mem.eql(u8, message.command, @tagName(Command.disconnect));
}

/// What the client is told of `err`.
fn whyOf(err: anyerror) []const u8 {
    return switch (err) {
        error.OutOfMemory => "out of memory",
        error.BadArguments => "its arguments aren't the protocol's",
        error.NotAvailable => "not available",
        else => @errorName(err),
    };
}

const Breakpoint = struct {
    id: u32,
    verified: bool,
    line: ?u32 = null,
    column: ?u32 = null,
    message: ?[]const u8 = null,
};

pub const Adapter = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    client: Client,
    options: Options,
    output: Output,

    /// Guards the messages' order and their numbers.
    sending: std.Io.Mutex = .init,
    sent: i64 = 0,

    mutex: std.Io.Mutex = .init,
    arrived: std.Io.Condition = .init,
    // Under the mutex, all of it:
    state: State = .idle,
    /// The client is done with the run: it ends, and `serve` with it.
    stopping: bool = false,
    /// What the VM's thread has yet to answer.
    queue: std.ArrayList(Request) = .empty,
    /// The request of a paused run answered now, for a cancel of it.
    answering: ?i64 = null,
    last_breakpoint: u32 = 0,
    /// The errors the client asked to stop at, before or after it launched.
    stops_on: struct { uncaught: bool = false, raised: bool = false } = .{},
    /// From `launch` on.
    paths: ?Paths = null,

    /// Where the client counts from, 0 or 1; set by `initialize`, before the rest.
    first_line: u32 = 1,
    first_column: u32 = 1,
    /// Whether the client is told that what it shows is out of date.
    hears_invalidated: bool = false,

    /// Set with `state`.
    launched: ?*Launched = null,
    /// Whether the run has stops.
    debugs: bool = false,

    /// What the client may ask depends on: nothing launched; launched, its breakpoints being
    /// set; running; paused; over.
    const State = enum { idle, ready, running, paused, over };

    /// In place: the threads share it.
    pub fn init(self: *Adapter, allocator: std.mem.Allocator, io: std.Io, client: Client, options: Options) void {
        self.* = .{
            .allocator = allocator,
            .io = io,
            .client = client,
            .options = options,
            .output = .{ .allocator = allocator, .io = io, .sink = .{ .context = self, .send = sendOutput } },
        };
    }

    /// Once `serve` has returned and nothing calls `receive`.
    pub fn deinit(self: *Adapter) void {
        for (self.queue.items) |request| request.deinit();
        self.queue.deinit(self.allocator);
        if (self.launched) |launched| launched.destroy();
        if (self.paths) |*paths| paths.deinit();
        self.output.deinit();
    }

    // --- What arrives ---

    /// Takes a message of the client's.
    pub fn receive(self: *Adapter, json: []const u8) void {
        if (self.options.trace == .values) std.debug.print("dap <- {s}\n", .{json});
        if (protocol.tooDeep(json)) {
            return self.refuseUnread("a message nested too deep");
        }
        const request = self.parse(json) catch |err| {
            return self.refuseUnread(if (err == error.OutOfMemory) whyOf(err) else "a message that isn't a request");
        } orelse return;
        var taken = false;
        defer if (!taken) request.deinit();
        self.take(request, &taken) catch |err| self.refuse(request, whyOf(err));
    }

    /// Answers a message that couldn't be read: whose, isn't known.
    pub fn refuseUnread(self: *Adapter, why: []const u8) void {
        self.sendMessage(.{ .type = "response", .request_seq = @as(i64, 0), .success = false, .command = "", .message = why });
    }

    /// The client is gone, or done: the run ends.
    pub fn stop(self: *Adapter) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.stopping = true;
        if (self.launched) |launched| launched.session.cancel();
        self.arrived.broadcast(self.io);
    }

    /// The request `json` is, owned by the caller; null for a message that asks nothing, and
    /// for a request of no command known, answered.
    fn parse(self: *Adapter, json: []const u8) !?Request {
        const arena = try self.allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(self.allocator);
        var request: Request = .{ .arena = arena, .seq = 0, .command = .initialize, .arguments = .null };
        errdefer request.deinit();
        const envelope = try std.json.parseFromSliceLeaky(Envelope, arena.allocator(), json, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
        request.seq = envelope.seq;
        request.arguments = envelope.arguments;
        const asks = std.mem.eql(u8, envelope.type, "request");
        request.command = std.meta.stringToEnum(Command, envelope.command) orelse {
            if (asks) self.sendMessage(.{ .type = "response", .request_seq = envelope.seq, .success = false, .command = envelope.command, .message = "kupcad dap doesn't serve this request" });
            request.deinit();
            return null;
        };
        if (asks) return request;
        request.deinit();
        return null;
    }

    /// Answers `request`, or queues it for the VM's thread (`taken`).
    fn take(self: *Adapter, request: Request, taken: *bool) Failed!void {
        var clock = Stopwatch.start(self.io);
        switch (request.command) {
            .initialize => try self.initialize(request),
            .threads => self.respond(request, .{ .threads = &[_]struct { id: u32, name: []const u8 }{.{ .id = THREAD_ID, .name = "script" }} }),
            .setBreakpoints => try self.setBreakpoints(request),
            .setExceptionBreakpoints => try self.setExceptionBreakpoints(request),
            .breakpointLocations => try self.breakpointLocations(request),
            .loadedSources => try self.loadedSources(request),
            .pause => self.pauseRun(request),
            .cancel => try self.cancel(request),
            .terminate, .disconnect => {
                self.respond(request, NOTHING);
                self.stop();
            },
            .launch => return self.queueIn(request, .idle, "the script is launched already", taken),
            .configurationDone => return self.queueIn(request, .ready, "nothing is launched, or it runs already", taken),
            .stackTrace, .scopes, .variables, .evaluate, .exceptionInfo, .@"continue", .next, .stepIn, .stepOut => return self.queueIn(request, .paused, "the script isn't paused", taken),
        }
        self.logTime(request, &clock);
    }

    /// Hands `request` to the VM's thread when the run is `state`.
    fn queueIn(self: *Adapter, request: Request, state: State, otherwise: []const u8, taken: *bool) Failed!void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.state == state and !self.stopping) {
                try self.queue.append(self.allocator, request);
                taken.* = true;
                self.arrived.broadcast(self.io);
                return;
            }
        }
        self.refuse(request, otherwise);
    }

    fn initialize(self: *Adapter, request: Request) Failed!void {
        const client = try argumentsOf(struct {
            linesStartAt1: bool = true,
            columnsStartAt1: bool = true,
            supportsInvalidatedEvent: bool = false,
        }, request);
        self.first_line = @intFromBool(client.linesStartAt1);
        self.first_column = @intFromBool(client.columnsStartAt1);
        self.hears_invalidated = client.supportsInvalidatedEvent;
        const Filter = struct { filter: []const u8, label: []const u8, description: []const u8, default: bool };
        self.respond(request, .{
            .supportsConfigurationDoneRequest = true,
            .supportsEvaluateForHovers = true,
            .supportsExceptionInfoRequest = true,
            .supportsTerminateRequest = true,
            .supportsCancelRequest = true,
            .supportsBreakpointLocationsRequest = true,
            .supportsLoadedSourcesRequest = true,
            .supportsSteppingGranularity = true,
            .supportsDelayedStackTraceLoading = true,
            .exceptionBreakpointFilters = &[_]Filter{
                .{ .filter = UNCAUGHT, .label = "Uncaught Errors", .description = "Pause where an error is raised that no rescue is open for", .default = true },
                .{ .filter = RAISED, .label = "Raised Errors", .description = "Pause wherever an error is raised", .default = false },
            },
        });
    }

    /// The run's debugging, once it is launched with stops. Under the mutex.
    fn debuggingLocked(self: *Adapter) ?*Debugging {
        if (self.state == .idle or !self.debugs) return null;
        return &self.launched.?.session.debugging.?;
    }

    fn setBreakpoints(self: *Adapter, request: Request) Failed!void {
        const given = try argumentsOf(struct {
            source: struct { path: ?[]const u8 = null },
            breakpoints: []const struct { line: u32, column: ?u32 = null } = &.{},
        }, request);
        const arena = request.arena.allocator();
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const wanted = try arena.alloc(debugging_mod.Wanted, given.breakpoints.len);
        for (given.breakpoints, wanted) |asked, *want| {
            self.last_breakpoint += 1;
            want.* = .{ .line = self.lineIn(asked.line), .column = if (asked.column) |column| self.columnIn(column) else null, .id = self.last_breakpoint };
        }
        const answers = try self.placeBreakpoints(arena, given.source.path orelse "", wanted);
        // Under the mutex: an event about a breakpoint comes after the client was told its id
        self.respond(request, .{ .breakpoints = answers });
    }

    /// Makes `wanted` the breakpoints of the client's file `path`; where each is. Under the
    /// mutex.
    fn placeBreakpoints(self: *Adapter, arena: std.mem.Allocator, path: []const u8, wanted: []const debugging_mod.Wanted) error{OutOfMemory}![]Breakpoint {
        const debugging = self.debuggingLocked() orelse
            return unplaced(arena, wanted, if (self.state == .idle) "nothing is launched yet" else "the script runs without debugging");
        const module = try self.paths.?.moduleOf(path) orelse
            return unplaced(arena, wanted, "no file of the script's project");
        try debugging.setBreakpoints(module, wanted);
        return self.breakpointsOf(arena, debugging, module);
    }

    fn unplaced(arena: std.mem.Allocator, wanted: []const debugging_mod.Wanted, why: []const u8) error{OutOfMemory}![]Breakpoint {
        const answers = try arena.alloc(Breakpoint, wanted.len);
        for (wanted, answers) |want, *answer| answer.* = .{ .id = want.id, .verified = false, .message = why };
        return answers;
    }

    /// The breakpoints of `module` as the client is told them.
    fn breakpointsOf(self: *const Adapter, arena: std.mem.Allocator, debugging: *Debugging, module: []const u8) error{OutOfMemory}![]Breakpoint {
        const placed = try debugging.breakpointsOf(arena, module);
        const told = try arena.alloc(Breakpoint, placed.len);
        for (placed, told) |breakpoint, *to| {
            const id = breakpoint.wanted.id;
            const at = breakpoint.place orelse {
                to.* = .{ .id = id, .verified = false, .message = "no statement there in what the script has run so far" };
                continue;
            };
            // A breakpoint of a whole line is shown as one
            to.* = .{ .id = id, .verified = true, .line = self.lineOut(at.line), .column = if (breakpoint.wanted.column != null) self.columnOut(at.column) else null };
        }
        return told;
    }

    /// A file was compiled: its breakpoints have their places now. On the VM's thread.
    fn fileCompiled(context: *anyopaque, file: []const u8) void {
        const self: *Adapter = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const told = self.breakpointsOf(arena_state.allocator(), self.debuggingLocked().?, file) catch return; // they stay grey, and stop
        for (told) |breakpoint| self.event("breakpoint", .{ .reason = "changed", .breakpoint = breakpoint });
    }

    fn setExceptionBreakpoints(self: *Adapter, request: Request) Failed!void {
        const given = try argumentsOf(struct { filters: []const []const u8 = &.{} }, request);
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.stops_on = .{ .uncaught = holds(given.filters, UNCAUGHT), .raised = holds(given.filters, RAISED) };
            self.applyFilters();
        }
        self.respond(request, NOTHING);
    }

    /// Has the run, once there is one, stop at the errors the client asked for. Under the mutex.
    fn applyFilters(self: *Adapter) void {
        const debugging = self.debuggingLocked() orelse return;
        debugging.stop_on_uncaught.store(self.stops_on.uncaught, .release);
        debugging.stop_on_raised.store(self.stops_on.raised, .release);
    }

    fn holds(filters: []const []const u8, name: []const u8) bool {
        for (filters) |filter| if (std.mem.eql(u8, filter, name)) return true;
        return false;
    }

    fn breakpointLocations(self: *Adapter, request: Request) Failed!void {
        const given = try argumentsOf(struct {
            source: struct { path: ?[]const u8 = null },
            line: u32,
            column: ?u32 = null,
            endLine: ?u32 = null,
            endColumn: ?u32 = null,
        }, request);
        const arena = request.arena.allocator();
        const first = self.lineIn(given.line);
        const last = self.lineIn(given.endLine orelse given.line);
        var found: std.ArrayList(struct { line: u32, column: u32 }) = .empty;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const debugging = self.debuggingLocked();
            const module = if (self.paths) |*paths| try paths.moduleOf(given.source.path orelse "") else null;
            const places = if (debugging != null and module != null) try debugging.?.placesBetween(arena, module.?, first, last) else &.{};
            for (places) |place| {
                if (found.items.len == dap_pause.MAX_VARIABLES) break;
                const column = self.columnOut(place.column);
                if (place.line == first and column < given.column orelse 0) continue;
                if (place.line == last and column > given.endColumn orelse std.math.maxInt(u32)) continue;
                try found.append(arena, .{ .line = self.lineOut(place.line), .column = column });
            }
        }
        self.respond(request, .{ .breakpoints = found.items });
    }

    fn loadedSources(self: *Adapter, request: Request) Failed!void {
        const arena = request.arena.allocator();
        var sources: std.ArrayList(Source) = .empty;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.debuggingLocked()) |debugging| {
                for (try debugging.compiledFiles(arena)) |module| try sources.append(arena, try self.sourceOfLocked(arena, module));
            }
        }
        self.respond(request, .{ .sources = sources.items });
    }

    fn pauseRun(self: *Adapter, request: Request) void {
        const launched = of: {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            break :of if (self.debuggingLocked() != null and self.state != .over) self.launched else null;
        };
        const pausable = launched orelse return self.refuse(request, "no debug run to pause");
        self.respond(request, NOTHING);
        // Under the mutex again: it may have paused meanwhile, and would again as it goes on
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.state != .paused) pausable.session.vm.attention.pause();
    }

    fn cancel(self: *Adapter, request: Request) Failed!void {
        const given = try argumentsOf(struct { requestId: ?i64 = null }, request);
        const waiting: ?Request = taken: {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            const id = given.requestId orelse break :taken null;
            if (self.answering == id) Paused.end(&self.launched.?.session.vm);
            for (self.queue.items, 0..) |queued, i| {
                // One that lets the run go on, or begin, is no work to spare
                if (queued.seq == id and reads(queued.command)) break :taken self.queue.orderedRemove(i);
            }
            break :taken null;
        };
        if (waiting) |canceled| {
            defer canceled.deinit();
            self.refuse(canceled, "cancelled");
        }
        self.respond(request, NOTHING);
    }

    /// The request taken last is answered: an end asked of it ends nothing after it.
    fn answered(self: *Adapter, vm: *VM) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.answering = null;
        Paused.forgetEnd(vm);
    }

    /// Whether `command` only reads a paused run.
    fn reads(command: Command) bool {
        return switch (command) {
            .stackTrace, .scopes, .variables, .evaluate, .exceptionInfo => true,
            else => false,
        };
    }

    // --- What goes out ---

    pub fn respond(self: *Adapter, request: Request, body: anytype) void {
        self.sendMessage(.{ .type = "response", .request_seq = request.seq, .success = true, .command = @tagName(request.command), .body = body });
    }

    pub fn refuse(self: *Adapter, request: Request, why: []const u8) void {
        self.sendMessage(.{
            .type = "response",
            .request_seq = request.seq,
            .success = false,
            .command = @tagName(request.command),
            .message = why,
            .body = .{ .@"error" = .{ .id = @as(u32, 1), .format = "{why}", .variables = .{ .why = why } } },
        });
    }

    pub fn event(self: *Adapter, name: []const u8, body: anytype) void {
        self.sendMessage(.{ .type = "event", .event = name, .body = body });
    }

    /// Sends `message` with the next number.
    fn sendMessage(self: *Adapter, message: anytype) void {
        self.sending.lockUncancelable(self.io);
        defer self.sending.unlock(self.io);
        self.sent += 1;
        const fields = json_text.valueAlloc(self.allocator, message, .{ .emit_null_optional_fields = false }) catch return;
        defer self.allocator.free(fields);
        // `fields` is an object of at least its type
        const json = self.allocator.print("{{\"seq\":{d},{s}", .{ self.sent, fields[1..] }) catch return;
        defer self.allocator.free(json);
        if (self.options.trace == .values) std.debug.print("dap -> {s}\n", .{json});
        self.client.send(self.client.context, json);
    }

    fn sendOutput(context: *anyopaque, category: dap_output.Category, text: []const u8) void {
        const self: *Adapter = @ptrCast(@alignCast(context));
        self.event("output", .{ .category = category, .output = text });
    }

    /// Tells the client, in its console, of something at `position` in the script.
    fn note(self: *Adapter, category: dap_output.Category, text: []const u8, position: ?run_report.LinePosition) void {
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const line = arena_state.allocator().print("{s}\n", .{text}) catch return;
        const source = if (position != null) self.sourceOf(arena_state.allocator(), SCRIPT) catch null else null;
        self.event("output", .{ .category = category, .output = line, .source = source, .line = if (position) |at| @as(?u32, self.lineOut(at.line)) else null });
    }

    fn lineIn(self: *const Adapter, line: u32) u32 {
        return line +| (1 - self.first_line);
    }

    fn columnIn(self: *const Adapter, column: u32) u32 {
        return column +| (1 - self.first_column);
    }

    pub fn lineOut(self: *const Adapter, line: u32) u32 {
        return line - (1 - self.first_line);
    }

    pub fn columnOut(self: *const Adapter, column: u32) u32 {
        return column - (1 - self.first_column);
    }

    pub fn sourceOf(self: *Adapter, arena: std.mem.Allocator, module: []const u8) error{OutOfMemory}!Source {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.sourceOfLocked(arena, module);
    }

    fn sourceOfLocked(self: *Adapter, arena: std.mem.Allocator, module: []const u8) error{OutOfMemory}!Source {
        const path = try self.paths.?.fileOf(arena, module);
        return .{ .name = std.fs.path.basename(path), .path = path };
    }

    fn logTime(self: *Adapter, request: Request, clock: *Stopwatch) void {
        if (self.options.trace == .off) return;
        std.debug.print("dap: {t} #{d} {d:.1} ms\n", .{ request.command, request.seq, @as(f64, @floatFromInt(clock.lap())) / std.time.ns_per_ms });
    }

    // --- The VM's thread ---

    /// Runs the script the client launches, answers about it at its pauses, and tells how it
    /// ended. Returns once it is over, or the client is done.
    pub fn serve(self: *Adapter) !void {
        while (true) {
            const request = self.nextRequest() orelse {
                self.refuseQueued(ENDED);
                return self.event("terminated", NOTHING);
            };
            defer request.deinit();
            var clock = Stopwatch.start(self.io);
            defer self.logTime(request, &clock);
            if (request.command == .configurationDone) {
                self.respond(request, NOTHING);
                break;
            }
            self.launch(request) catch |err| self.refuse(request, whyOf(err));
        }
        var over: std.Io.Event = .unset;
        var ticking = try self.io.concurrent(tickOutput, .{ self, &over });
        const ok = self.run();
        // Told, not canceled: a cancel would cut the message it is writing short, and be over
        over.set(self.io);
        ticking.await(self.io);
        self.output.flush();
        self.refuseQueued(ENDED);
        self.event("exited", .{ .exitCode = @as(u8, @intFromBool(!ok)) });
        self.event("terminated", NOTHING);
    }

    /// Sends what the script prints as it runs, until it is `over`.
    fn tickOutput(self: *Adapter, over: *std.Io.Event) void {
        while (true) {
            over.waitTimeout(self.io, .{ .duration = .{ .raw = dap_output.INTERVAL, .clock = .awake } }) catch {
                self.output.tick();
                continue;
            };
            return;
        }
    }

    /// Refuses what waits for an answer the run can't give any more.
    fn refuseQueued(self: *Adapter, why: []const u8) void {
        var late: std.ArrayList(Request) = .empty;
        defer late.deinit(self.allocator);
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            std.mem.swap(std.ArrayList(Request), &late, &self.queue);
        }
        for (late.items) |request| {
            self.refuse(request, why);
            request.deinit();
        }
    }

    /// The next request for this thread; null once the client is done.
    fn nextRequest(self: *Adapter) ?Request {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (self.queue.items.len == 0 and !self.stopping) self.arrived.waitUncancelable(self.io, &self.mutex);
        if (self.stopping) return null;
        const request = self.queue.orderedRemove(0);
        if (reads(request.command)) self.answering = request.seq;
        return request;
    }

    /// Sets the script up as `kupcad run` does, and lets the client set its breakpoints.
    fn launch(self: *Adapter, request: Request) !void {
        const given = try argumentsOf(struct {
            program: []const u8,
            params: std.json.ArrayHashMap(std.json.Value) = .{},
            noDebug: bool = false,
            /// Files the editor shows with changes it hasn't saved.
            unsaved: []const []const u8 = &.{},
        }, request);
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.state != .idle) return error.LaunchedAlready;
        }
        var said: std.Io.Writer.Allocating = .init(self.allocator);
        defer said.deinit();
        const launched = try Launched.create(self, given.program, given.params.map, .{ .io = self.io, .capture = &said.writer }) orelse
            return self.refuse(request, std.mem.trim(u8, said.written(), &std.ascii.whitespace));
        const paths = Paths.of(self.allocator, self.io, &launched.root) catch |err| {
            launched.destroy();
            return err;
        };
        // Nothing fails from here on: it is the adapter's
        if (!given.noDebug) {
            const debugging = launched.session.debugRun();
            debugging.compiled = .{ .context = self, .call = fileCompiled };
            launched.session.vm.debugger_handler = pausedAt;
        }
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.launched = launched;
            self.paths = paths;
            self.debugs = !given.noDebug;
            self.state = .ready;
            self.applyFilters();
        }
        self.respond(request, NOTHING);
        for (given.unsaved) |file| {
            const text = request.arena.allocator().print("{s} has changes that aren't saved: the script runs as it is on disk.", .{std.fs.path.basename(file)}) catch break;
            self.note(.console, text, null);
        }
        self.event("initialized", NOTHING);
    }

    /// Runs the script; whether it ended without an error.
    fn run(self: *Adapter) bool {
        const launched = self.launched.?;
        const session = &launched.session;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.stopping) return false;
            session.vm.beginRun(); // what ends it from here on ends it
            self.state = .running;
        }
        defer {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.state = .over;
        }
        build_cmd.load(session, &launched.root, launched.source) catch |err| return self.failed(err);
        session.evaluateWithImports(launched.root.path) catch |err| return self.failed(err);
        return true;
    }

    /// Tells why the run failed, unless the client ended it; false.
    fn failed(self: *Adapter, err: anyerror) bool {
        const launched = self.launched.?;
        const session = &launched.session;
        self.output.flush(); // what it printed comes first
        if (session.vm.attention.endsRun() and session.vm.last_error == null) return false;
        if (err == error.ParseError or err == error.CompileError) if (session.failure) |*failure| {
            var said: std.Io.Writer.Allocating = .init(self.allocator);
            defer said.deinit();
            build_cmd.reportErrors(self.allocator, session, failure, &launched.root, "", .{ .io = self.io, .capture = &said.writer }) catch {};
            self.note(.stderr, std.mem.trimEnd(u8, said.written(), "\n"), null);
            return false;
        };
        self.note(.stderr, session.vm.last_error orelse @errorName(err), session.vm.last_error_position);
        return false;
    }

    // --- A paused run ---

    fn pausedAt(vm: *VM) void {
        const session: *ScriptSession = @fieldParentPtr("vm", vm);
        const launched: *Launched = @fieldParentPtr("session", session);
        launched.adapter.pauseLoop(vm);
    }

    /// Answers about the run until it is to go on.
    fn pauseLoop(self: *Adapter, vm: *VM) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.stopping) return;
            self.state = .paused;
            _ = vm.attention.takePause(); // asked for as this one opened
        }
        var pause: Pause = .init(self, vm);
        defer pause.deinit();
        self.output.flush();
        pause.tellStopped();
        while (self.nextRequest()) |request| {
            defer request.deinit();
            var clock = Stopwatch.start(self.io);
            defer self.logTime(request, &clock);
            switch (request.command) {
                .@"continue" => return self.goOn(vm, request, .run),
                .next => return self.goOn(vm, request, .step_over),
                .stepIn => return self.goOn(vm, request, .step_in),
                .stepOut => return self.goOn(vm, request, .step_out),
                else => pause.answer(request) catch |err| self.refuse(request, whyOf(err)),
            }
            self.answered(vm);
        }
    }

    fn goOn(self: *Adapter, vm: *VM, request: Request, how: debugging_mod.Resume) void {
        const given = argumentsOf(struct { granularity: enum { statement, line, instruction } = .line }, request) catch null;
        vm.debugging.?.goOn(vm, how, if (given != null and given.?.granularity != .line) .statement else .line);
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.state = .running;
        }
        // What was asked of this pause after is asked of none
        self.refuseQueued("the script went on");
        if (how == .run) self.respond(request, .{ .allThreadsContinued = true }) else self.respond(request, NOTHING);
    }
};
