//! A debug adapter's client for the tests: an adapter in the test's process with a project on
//! the disk, sent requests and waited on for its answers and events.

const std = @import("std");
const testing = std.testing;
const Adapter = @import("dap_adapter.zig").Adapter;
const File = @import("dap_transcripts.zig").File;

/// How long an answer or an event is waited for before the test fails.
const PATIENCE: std.Io.Duration = .fromSeconds(60);

pub const TestClient = struct {
    arena: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    /// The project's folder, where the disk has it.
    folder: []const u8,
    environ: std.process.Environ.Map,
    adapter: Adapter,
    serving: std.Io.Future(void),
    seq: i64 = 0,
    /// How long the client takes to read an output event: cut short, it is read no further,
    /// as a write to a pipe isn't.
    reads_output_in: ?std.Io.Duration = null,

    mutex: std.Io.Mutex = .init,
    came: std.Io.Condition = .init,
    // Under the mutex: the messages sent, as they came, and how serving ended
    messages: std.ArrayList([]const u8) = .empty,
    failure: ?anyerror = null,
    /// Serving ended: no message comes but what a request is answered at once.
    ended: bool = false,
    /// The messages looked through for an event.
    seen: usize = 0,

    /// In place: the adapter's thread points to it.
    pub fn start(self: *TestClient, files: []const File) !void {
        self.* = .{
            .arena = .init(testing.allocator),
            .tmp = testing.tmpDir(.{}),
            .folder = undefined,
            .environ = .init(testing.allocator),
            .adapter = undefined,
            .serving = undefined,
        };
        errdefer {
            self.tmp.cleanup();
            self.environ.deinit();
            self.arena.deinit();
        }
        for (files) |file| {
            if (std.fs.path.dirname(file.path)) |folder| try self.tmp.dir.createDirPath(testing.io, folder);
            try self.tmp.dir.writeFile(testing.io, .{ .sub_path = file.path, .data = file.text });
        }
        self.folder = try self.tmp.dir.realPathFileAlloc(testing.io, ".", self.arena.allocator());
        self.adapter.init(testing.allocator, testing.io, .{ .context = self, .send = received }, .{ .environ = &self.environ });
        self.serving = try testing.io.concurrent(serve, .{self});
    }

    pub fn deinit(self: *TestClient) void {
        self.end();
        self.free();
    }

    /// Ends the run as a client that is gone does, and waits for it.
    pub fn end(self: *TestClient) void {
        self.adapter.stop();
        self.serving.await(testing.io);
    }

    /// Once it has ended.
    pub fn free(self: *TestClient) void {
        self.adapter.deinit();
        self.messages.deinit(testing.allocator);
        self.environ.deinit();
        self.tmp.cleanup();
        self.arena.deinit();
    }

    fn serve(self: *TestClient) void {
        const failure: ?anyerror = if (self.adapter.serve()) null else |err| err;
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        self.failure = failure;
        self.ended = true;
        self.came.broadcast(testing.io);
    }

    fn received(context: *anyopaque, json: []const u8) void {
        const self: *TestClient = @ptrCast(@alignCast(context));
        if (self.reads_output_in) |time| if (std.mem.find(u8, json, "\"event\":\"output\"") != null) testing.io.sleep(time, .awake) catch return;
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        const own = self.arena.allocator().dupe(u8, json) catch @panic("out of memory");
        self.messages.append(testing.allocator, own) catch @panic("out of memory");
        self.came.broadcast(testing.io);
    }

    /// How many messages came so far.
    pub fn count(self: *TestClient) usize {
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        return self.messages.items.len;
    }

    /// Whether the run is where the client may ask about it: nothing waits, and it isn't
    /// running.
    pub fn settled(self: *TestClient) bool {
        self.adapter.mutex.lockUncancelable(testing.io);
        defer self.adapter.mutex.unlock(testing.io);
        return self.adapter.queue.items.len == 0 and self.adapter.state != .running;
    }

    /// The absolute path of the project's file `name`, as the editor names it.
    pub fn path(self: *TestClient, name: []const u8) ![]const u8 {
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        return std.fs.path.join(self.arena.allocator(), &.{ self.folder, name });
    }

    /// Sends the request `command`; its number.
    pub fn send(self: *TestClient, command: []const u8, arguments: anytype) !i64 {
        self.seq += 1;
        // `.{}` would be an empty list
        const asks = @typeInfo(@TypeOf(arguments)).@"struct".field_names.len > 0;
        const json = try std.json.Stringify.valueAlloc(testing.allocator, .{ .seq = self.seq, .type = "request", .command = command, .arguments = if (asks) @as(?@TypeOf(arguments), arguments) else null }, .{ .emit_null_optional_fields = false });
        defer testing.allocator.free(json);
        _ = self.adapter.receive(json);
        return self.seq;
    }

    /// The answer to the request `seq`.
    pub fn answerTo(self: *TestClient, seq: i64) !std.json.ObjectMap {
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        var i: usize = 0;
        while (true) : (i += 1) {
            const message = try self.messageAt(i);
            const request = message.get("request_seq") orelse continue;
            if (request.integer == seq) return message;
        }
    }

    /// The next event `name`, past those looked at so far.
    pub fn event(self: *TestClient, name: []const u8) !std.json.ObjectMap {
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        while (true) {
            const message = try self.messageAt(self.seen);
            self.seen += 1;
            const found = message.get("event") orelse continue;
            if (std.mem.eql(u8, found.string, name)) return message.get("body").?.object;
        }
    }

    /// Asks and takes the answer, which must be a success; its body.
    pub fn ask(self: *TestClient, command: []const u8, arguments: anytype) !std.json.ObjectMap {
        const answer = try self.answerTo(try self.send(command, arguments));
        if (!answer.get("success").?.bool) {
            std.debug.print("{s} was refused: {s}\n", .{ command, answer.get("message").?.string });
            return error.Refused;
        }
        return answer.get("body").?.object;
    }

    /// Asks for what must be refused; why it was.
    pub fn refusal(self: *TestClient, command: []const u8, arguments: anytype) ![]const u8 {
        const answer = try self.answerTo(try self.send(command, arguments));
        try testing.expect(!answer.get("success").?.bool);
        return answer.get("message").?.string;
    }

    /// What was printed as `category` so far, and how many events told it.
    pub fn output(self: *TestClient, category: []const u8) !struct { text: []const u8, events: usize } {
        self.mutex.lockUncancelable(testing.io);
        defer self.mutex.unlock(testing.io);
        var text: std.ArrayList(u8) = .empty;
        var events: usize = 0;
        for (0..self.messages.items.len) |i| {
            const message = try self.messageAt(i);
            const name = message.get("event") orelse continue;
            if (!std.mem.eql(u8, name.string, "output")) continue;
            const body = message.get("body").?.object;
            if (!std.mem.eql(u8, body.get("category").?.string, category)) continue;
            try text.appendSlice(self.arena.allocator(), body.get("output").?.string);
            events += 1;
        }
        return .{ .text = text.items, .events = events };
    }

    /// The message `i`, waited for. Under the mutex.
    fn messageAt(self: *TestClient, i: usize) !std.json.ObjectMap {
        while (i >= self.messages.items.len) {
            if (self.failure) |err| return err;
            errdefer std.debug.print("waited in vain; the last message: {s}\n", .{self.messages.getLastOrNull() orelse "none"});
            if (self.ended) return error.RunEnded;
            try self.came.waitTimeout(testing.io, &self.mutex, .{ .duration = .{ .raw = PATIENCE, .clock = .awake } });
        }
        return (try std.json.parseFromSliceLeaky(std.json.Value, self.arena.allocator(), self.messages.items[i], .{})).object;
    }

    // --- What most sessions begin with ---

    /// Launches main.kup up to where its breakpoints are set.
    pub fn launch(self: *TestClient) !void {
        _ = try self.ask("initialize", .{ .supportsInvalidatedEvent = true });
        _ = try self.ask("launch", .{ .program = try self.path("main.kup") });
        _ = try self.event("initialized");
    }

    /// Sets the breakpoints of the file `name` at `lines`; the answer's list.
    pub fn breakAt(self: *TestClient, name: []const u8, lines: []const u32) ![]std.json.Value {
        const At = struct { line: u32 };
        const places = try testing.allocator.alloc(At, lines.len);
        defer testing.allocator.free(places);
        for (lines, places) |line, *place| place.* = .{ .line = line };
        const body = try self.ask("setBreakpoints", .{ .source = .{ .path = try self.path(name) }, .breakpoints = places });
        return body.get("breakpoints").?.array.items;
    }

    /// Lets the script run to its first pause.
    pub fn runToPause(self: *TestClient) !std.json.ObjectMap {
        _ = try self.ask("configurationDone", .{});
        return self.event("stopped");
    }

    /// Goes on by `command` to the next pause.
    pub fn goOn(self: *TestClient, command: []const u8) !std.json.ObjectMap {
        _ = try self.ask(command, .{ .threadId = 1 });
        return self.event("stopped");
    }

    /// Lets the run go on to its end; its exit code.
    pub fn runToEnd(self: *TestClient) !i64 {
        _ = try self.ask("continue", .{ .threadId = 1 });
        const exited = try self.event("exited");
        _ = try self.event("terminated");
        return exited.get("exitCode").?.integer;
    }

    /// The call stack, innermost first.
    pub fn frames(self: *TestClient) ![]std.json.Value {
        return (try self.ask("stackTrace", .{ .threadId = 1 })).get("stackFrames").?.array.items;
    }

    /// The variables of the scope `name` of the innermost frame.
    pub fn scope(self: *TestClient, name: []const u8) ![]std.json.Value {
        const top = (try self.frames())[0].object.get("id").?.integer;
        for ((try self.ask("scopes", .{ .frameId = top })).get("scopes").?.array.items) |found| {
            if (std.mem.eql(u8, found.object.get("name").?.string, name)) return self.inside(found.object);
        }
        return error.NoSuchScope;
    }

    /// What the variable or scope `holder` holds.
    pub fn inside(self: *TestClient, holder: std.json.ObjectMap) ![]std.json.Value {
        return (try self.ask("variables", .{ .variablesReference = holder.get("variablesReference").?.integer })).get("variables").?.array.items;
    }

    /// Evaluates `expression` in the innermost frame, as `context` does; the value as shown.
    pub fn evaluate(self: *TestClient, expression: []const u8, context: []const u8) ![]const u8 {
        return (try self.ask("evaluate", .{ .expression = expression, .context = context })).get("result").?.string;
    }
};

/// The one of `variables` called `name`.
pub fn named(variables: []const std.json.Value, name: []const u8) !std.json.ObjectMap {
    for (variables) |variable| if (std.mem.eql(u8, variable.object.get("name").?.string, name)) return variable.object;
    return error.NoSuchVariable;
}

pub fn expectText(expected: []const u8, object: std.json.ObjectMap, field: []const u8) !void {
    try testing.expectEqualStrings(expected, object.get(field).?.string);
}

pub fn expectNumber(expected: i64, object: std.json.ObjectMap, field: []const u8) !void {
    try testing.expectEqual(expected, object.get(field).?.integer);
}
