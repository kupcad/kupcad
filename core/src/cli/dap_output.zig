//! What a debugged script prints, on its way to the editor: gathered into few events rather
//! than one a `puts`, and cut past a limit a second, with a note of how much, so a script that
//! prints in a loop can't freeze the editor.

const std = @import("std");

/// The protocol's: the script's own output, what the run says besides it, the adapter's notes.
pub const Category = enum { stdout, stderr, console };

/// How long what is printed may wait for more.
pub const INTERVAL: std.Io.Duration = .fromMilliseconds(50);
/// An event's text.
const MAX_EVENT_BYTES = 32 * 1024;
/// What is sent of a second's output.
pub const MAX_SECOND_BYTES = 1024 * 1024;

pub const Sink = struct {
    context: *anyopaque,
    send: *const fn (context: *anyopaque, category: Category, text: []const u8) void,
};

pub const Output = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    sink: Sink,
    mutex: std.Io.Mutex = .init,
    // Under the mutex, all of it:
    text: std.ArrayList(u8) = .empty,
    category: Category = .stdout,
    /// The second counted now: when it began, what it sent, what was left out of it.
    second: ?std.Io.Timestamp = null,
    sent: usize = 0,
    left_out: usize = 0,

    pub fn deinit(self: *Output) void {
        self.text.deinit(self.allocator);
    }

    pub fn write(self: *Output, category: Category, bytes: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.beginSecond();
        if (category != self.category) self.sendAll();
        self.category = category;
        var rest = bytes[0..@min(bytes.len, MAX_SECOND_BYTES -| self.sent)];
        self.sent += rest.len;
        self.left_out += bytes.len - rest.len;
        while (rest.len > 0) {
            const taken = @min(rest.len, MAX_EVENT_BYTES - self.text.items.len);
            self.text.appendSlice(self.allocator, rest[0..taken]) catch {
                self.left_out += rest.len;
                return;
            };
            rest = rest[taken..];
            if (self.text.items.len == MAX_EVENT_BYTES) self.sendWhole();
        }
    }

    /// Sends what waits, in time: called every INTERVAL while the script runs.
    pub fn tick(self: *Output) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.beginSecond();
        self.sendWhole();
    }

    /// Sends all there is: the run pauses or is over.
    pub fn flush(self: *Output) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.sendAll();
        self.tellLeftOut();
    }

    fn beginSecond(self: *Output) void {
        const now = std.Io.Clock.now(.awake, self.io);
        if (self.second) |began| if (began.durationTo(now).nanoseconds < std.time.ns_per_s) return;
        if (self.left_out > 0) {
            self.sendAll();
            self.tellLeftOut();
        }
        self.second = now;
        self.sent = 0;
    }

    /// Sends what waits but for a character begun at its end, which the next bytes finish.
    fn sendWhole(self: *Output) void {
        const text = self.text.items;
        var end = text.len;
        for (1..@min(text.len, 4) + 1) |back| {
            const length = std.unicode.utf8ByteSequenceLength(text[text.len - back]) catch continue;
            if (length > back) end = text.len - back;
            break;
        }
        if (end == 0) return;
        self.sink.send(self.sink.context, self.category, text[0..end]);
        self.text.replaceRangeAssumeCapacity(0, end, &.{});
    }

    fn sendAll(self: *Output) void {
        if (self.text.items.len == 0) return;
        self.sink.send(self.sink.context, self.category, self.text.items);
        self.text.clearRetainingCapacity();
    }

    fn tellLeftOut(self: *Output) void {
        if (self.left_out == 0) return;
        var buf: [128]u8 = undefined;
        self.sink.send(self.sink.context, .console, std.mem.print(&buf, "… {d} bytes of output left out: more than is shown of one second\n", .{self.left_out}) catch unreachable);
        self.left_out = 0;
    }
};
