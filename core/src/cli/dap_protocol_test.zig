//! The debug adapter's messages on a stream.

const std = @import("std");
const testing = std.testing;
const protocol = @import("dap_protocol.zig");

const BUFFER_BYTES = 64;

/// Reads `input`'s next message; a refusal's reason, or the JSON, owned by the caller.
fn expectRead(reader: *std.Io.Reader, expected: protocol.Received) !void {
    const received = try protocol.read(reader, testing.allocator);
    defer if (received == .message) testing.allocator.free(received.message);
    try testing.expectEqualStrings(@tagName(expected), @tagName(received));
    switch (received) {
        inline else => |text, tag| try testing.expectEqualStrings(@field(expected, @tagName(tag)), text),
    }
}

test "protocol: messages follow each other, whatever their headers' case and company" {
    var two = "{}".*;
    var one = "1".*;
    var reader: std.Io.Reader = .fixed("Content-Length: 2\r\n\r\n{}content-length:1\r\nContent-Type: json\r\n\r\n1");
    try expectRead(&reader, .{ .message = &two });
    try expectRead(&reader, .{ .message = &one });
    try testing.expectError(error.EndOfStream, protocol.read(&reader, testing.allocator));
}

test "protocol: a message without a length is refused, and the next one read" {
    var two = "{}".*;
    var reader: std.Io.Reader = .fixed("Content-Type: json\r\n\r\nContent-Length: many\r\n\r\nContent-Length: 2\r\n\r\n{}");
    for (0..2) |_| try expectRead(&reader, .{ .refused = "a message without a Content-Length" });
    try expectRead(&reader, .{ .message = &two });
}

test "protocol: a message too long is skipped, and one cut short ends the stream" {
    const long = protocol.MAX_MESSAGE_BYTES + 1;
    const input = try testing.allocator.print("Content-Length: {d}\r\n\r\n", .{long});
    defer testing.allocator.free(input);
    const whole = try testing.allocator.alloc(u8, input.len + long);
    defer testing.allocator.free(whole);
    @memset(whole, ' ');
    @memcpy(whole[0..input.len], input);
    const all = try std.mem.concat(testing.allocator, u8, &.{ whole, "Content-Length: 2\r\n\r\n{}", "Content-Length: 50\r\n\r\n{}" });
    defer testing.allocator.free(all);

    var reader: std.Io.Reader = .fixed(all);
    try expectRead(&reader, .{ .refused = "a message longer than 4194304 bytes" });
    var two = "{}".*;
    try expectRead(&reader, .{ .message = &two });
    try testing.expectError(error.EndOfStream, protocol.read(&reader, testing.allocator));
}

test "protocol: a header line longer than the buffer is passed over" {
    var two = "{}".*;
    const input = "X: " ++ @as([4 * BUFFER_BYTES]u8, @splat('x')) ++ "\r\nContent-Length: 2\r\n\r\n{}";
    var source: std.Io.Reader = .fixed(input);
    var buf: [BUFFER_BYTES]u8 = undefined;
    var limited = source.limited(.unlimited, &buf);
    try expectRead(&limited.interface, .{ .message = &two });
}

test "protocol: what is written is read back" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try protocol.write(&out.writer, "{\"a\":\"é\"}");
    var reader: std.Io.Reader = .fixed(out.written());
    var same = "{\"a\":\"é\"}".*;
    try expectRead(&reader, .{ .message = &same });
}

test "protocol: nesting is counted outside strings" {
    const at_most: [protocol.MAX_DEPTH]u8 = @splat('[');
    try testing.expect(!protocol.tooDeep(&at_most));
    try testing.expect(protocol.tooDeep(at_most ++ "{"));
    try testing.expect(!protocol.tooDeep("\"\\\"" ++ at_most ++ at_most ++ "\""));
    try testing.expect(!protocol.tooDeep("[]" ++ at_most));
}
