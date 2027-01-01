//! `kupcad dap`: the debug adapter (dap_adapter.zig) on stdin and stdout, for an editor to
//! start. It never outlives the editor: once stdin ends, or the client disconnects, the run
//! is ended and the process with it, also where a kernel call hears nothing.

const std = @import("std");
const memory_flag = @import("memory_flag.zig");
const param_flags = @import("param_flags.zig");
const protocol = @import("dap_protocol.zig");
const protocol_stream = @import("dap_stream.zig");
const dap_adapter = @import("dap_adapter.zig");
const Adapter = dap_adapter.Adapter;
const Args = @import("args.zig").Args;
const Reporter = @import("reporter.zig").Reporter;
pub const Outcome = @import("outcome.zig").Outcome;

const TRACE_FLAG = "--trace";
/// The longest header line read, and the input's buffer.
const INPUT_BUFFER_BYTES = 64 * 1024;
/// How long the run may take to end once the client is gone, before the process does.
const GRACE: std.Io.Duration = .fromMilliseconds(500);

pub const USAGE =
    \\Usage: kupcad dap [options]
    \\
    \\Starts the debug adapter on stdin and stdout (the Debug Adapter Protocol). Editors
    \\start it themselves; the VS Code extension runs it to debug a .kup file. It runs the
    \\script as kupcad run does, and ends with the editor.
    \\
    \\Options:
    \\
++ param_flags.USAGE ++
    \\                            A value the editor's launch gives wins over both
    \\
++ memory_flag.USAGE ++
    \\  --trace <requests|values> Log each request and its time on stderr, or what the
    \\                            messages hold too, the script's values among them
    \\  -h, --help                Show this help
    \\
;

pub fn execute(init: std.process.Init, allocator: std.mem.Allocator, args: *Args) !Outcome {
    var options = try optionsOf(allocator, args, init.environ_map, .forProcess(init)) orelse return .failure;
    defer options.params.deinit(allocator);
    const io = init.io;
    var server: Server = .{ .io = io, .allocator = allocator, .stdout = try protocol_stream.takeStdout() };
    server.adapter.init(allocator, io, .{ .context = &server, .send = Server.send }, options);
    defer server.inbox.deinit(allocator);
    var reading = try io.concurrent(Server.read, .{&server});
    var answering = try io.concurrent(Server.answer, .{&server});
    try server.adapter.serve();
    // The script is over; the client may still ask what it ran, and ends the process
    answering.await(io);
    server.ended.set(io);
    reading.await(io);
    return .success;
}

/// The adapter's options in `args`; null, the refusal reported.
fn optionsOf(allocator: std.mem.Allocator, args: *Args, environ: *const std.process.Environ.Map, reporter: Reporter) !?dap_adapter.Options {
    var options: dap_adapter.Options = .{ .environ = environ };
    var accepted = false;
    defer if (!accepted) options.params.deinit(allocator);
    while (args.next()) |arg| {
        switch (try param_flags.take(allocator, arg, args, &options.params, reporter)) {
            .taken => continue,
            .refused => return null,
            .other => {},
        }
        switch (memory_flag.take(arg, args, &options.memory_limit, reporter)) {
            .taken => continue,
            .refused => return null,
            .other => {},
        }
        if (std.mem.eql(u8, arg, TRACE_FLAG)) {
            const how = args.next() orelse "";
            options.trace = std.meta.stringToEnum(dap_adapter.Trace, how) orelse .off;
            if (options.trace != .off) continue;
            reporter.err("Error: {s} takes requests or values, got '{s}'\n", .{ TRACE_FLAG, how });
            return null;
        }
        reporter.err("Error: Unknown option '{s}'\n\n" ++ USAGE, .{arg});
        return null;
    }
    options.memory_limit = memory_flag.given(options.memory_limit, environ, reporter) catch return null;
    accepted = true;
    return options;
}

/// Three threads: the VM's (`Adapter.serve`), one that answers the client, and one that reads
/// it. The last writes nothing and waits for no lock another thread writes under, so it hears
/// the client end also when that one reads no answer and the others are stuck writing theirs.
const Server = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    stdout: std.Io.File,
    adapter: Adapter = undefined,

    mutex: std.Io.Mutex = .init,
    arrived: std.Io.Condition = .init,
    // Under the mutex:
    /// What was read and isn't answered yet.
    inbox: std.ArrayList(protocol.Received) = .empty,
    /// Nothing more is read.
    closed: bool = false,

    /// The run is over and the client's last message answered.
    ended: std.Io.Event = .unset,

    fn send(context: *anyopaque, json: []const u8) void {
        const self: *Server = @ptrCast(@alignCast(context));
        var buf: [4096]u8 = undefined;
        var out = self.stdout.writerStreaming(self.io, &buf);
        protocol.write(&out.interface, json) catch {}; // a client that is gone is told by stdin
    }

    /// Takes the client's messages until it is done, then ends the process.
    fn read(self: *Server) void {
        var buf: [INPUT_BUFFER_BYTES]u8 = undefined;
        var stdin = std.Io.File.stdin().readerStreaming(self.io, &buf);
        while (true) {
            const received = protocol.read(&stdin.interface, self.allocator) catch break;
            const last = received == .message and dap_adapter.isLast(self.allocator, received.message);
            self.put(received) catch break;
            if (last) break;
        }
        self.close();
        self.ended.waitTimeout(self.io, .{ .duration = .{ .raw = GRACE, .clock = .awake } }) catch {
            // The other threads still run, and may hold what the C library's exit waits for
            std.c._exit(0);
        };
        std.process.exit(0);
    }

    fn put(self: *Server, received: protocol.Received) !void {
        errdefer received.deinit(self.allocator);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.inbox.append(self.allocator, received);
        self.arrived.signal(self.io);
    }

    fn close(self: *Server) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.closed = true;
        self.arrived.signal(self.io);
    }

    /// The next message, the caller's; null once the last was given.
    fn next(self: *Server) ?protocol.Received {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (self.inbox.items.len == 0) {
            if (self.closed) return null;
            self.arrived.waitUncancelable(self.io, &self.mutex);
        }
        return self.inbox.orderedRemove(0);
    }

    /// Hands the adapter what is read, in order, then ends its run.
    fn answer(self: *Server) void {
        while (self.next()) |received| {
            defer received.deinit(self.allocator);
            switch (received) {
                .refused => |why| self.adapter.refuseUnread(why),
                .message => |json| self.adapter.receive(json),
            }
        }
        self.adapter.stop();
    }
};
