//! Fuzzing the debug adapter: whatever a client sends, in any state of the run, it neither
//! crashes nor leaks, each message it sends is JSON of a bounded size, numbered in order, and
//! it ends when it is told to. From the sessions of dap_transcripts.zig, a line a message.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const TestClient = @import("dap_test_client.zig").TestClient;
const dap_adapter = @import("dap_adapter.zig");
const transcripts = @import("dap_transcripts.zig");

const MAX_INPUT_BYTES = 8 * 1024;
/// How long a message may take to be answered, and the run to pause, before the next is sent.
const TURN_STEPS = 50;
const TURN_STEP: std.Io.Duration = .fromMilliseconds(1);
/// A variables answer is the longest: a thousand of them, each cut at a kilobyte, and escaped.
const MAX_ANSWER_BYTES = 8 * 1024 * 1024;

test "fuzz: the debug adapter takes whatever a client sends" {
    const buf = try testing.allocator.create([MAX_INPUT_BYTES]u8);
    defer testing.allocator.destroy(buf);
    const inputs = try support.fuzzCorpus(testing.allocator, &transcripts.ALL, buf.len);
    defer support.freeFuzzCorpus(testing.allocator, inputs);
    try testing.fuzz(buf, session, .{ .corpus = inputs });
}

fn session(buf: *[MAX_INPUT_BYTES]u8, smith: *testing.Smith) anyerror!void {
    const input = buf[0..smith.slice(buf)];
    var client: TestClient = undefined;
    try client.start(&transcripts.FILES);
    var running = true;
    defer if (running) client.deinit();

    const quoted = try std.json.Stringify.valueAlloc(testing.allocator, client.folder, .{});
    defer testing.allocator.free(quoted);
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "> ")) continue;
        const json = try std.mem.replaceOwned(u8, testing.allocator, line[2..], "$DIR", quoted[1 .. quoted.len - 1]);
        defer testing.allocator.free(json);
        const before = client.count();
        client.adapter.receive(json);
        if (dap_adapter.isLast(testing.allocator, json)) break;
        for (0..TURN_STEPS) |_| {
            if (client.count() > before and client.settled()) break;
            try testing.io.sleep(TURN_STEP, .awake);
        }
    }
    client.end();
    running = false;
    defer client.free();

    var number: i64 = 0;
    for (client.messages.items) |message| {
        errdefer std.debug.print("sent: {s}\n", .{message[0..@min(message.len, 500)]});
        try testing.expect(message.len <= MAX_ANSWER_BYTES);
        const parsed = try std.json.parseFromSlice(struct { seq: i64 }, testing.allocator, message, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        try testing.expect(parsed.value.seq > number);
        number = parsed.value.seq;
    }
}
