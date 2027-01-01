//! The Debug Adapter Protocol's messages on a stream: a Content-Length header, then JSON. What
//! the other side sends is bounded before it is read: one too long is skipped, and one nested
//! too deep isn't parsed.

const std = @import("std");

/// The longest message read: a launch with every parameter's value is some kilobytes.
pub const MAX_MESSAGE_BYTES = 4 * 1024 * 1024;
/// The most one may nest: what the protocol needs is a handful.
pub const MAX_DEPTH = 64;
const LENGTH_HEADER = "content-length:";

pub const Received = union(enum) {
    /// A message's JSON, owned by the caller.
    message: []u8,
    /// One that wasn't read, and why.
    refused: []const u8,

    pub fn deinit(self: Received, allocator: std.mem.Allocator) void {
        switch (self) {
            .message => |json| allocator.free(json),
            .refused => {},
        }
    }
};

/// The next message; error.EndOfStream once the other side is gone. `reader`'s buffer is the
/// longest header line read.
pub fn read(reader: *std.Io.Reader, allocator: std.mem.Allocator) !Received {
    const length = try readHeader(reader) orelse return .{ .refused = "a message without a Content-Length" };
    if (length > MAX_MESSAGE_BYTES) {
        try reader.discardAll64(length);
        return .{ .refused = std.fmt.comptimePrint("a message longer than {d} bytes", .{MAX_MESSAGE_BYTES}) };
    }
    const json = try allocator.alloc(u8, @intCast(length));
    errdefer allocator.free(json);
    try reader.readSliceAll(json);
    return .{ .message = json };
}

/// A header up to its empty line: the length it gives, null for none.
fn readHeader(reader: *std.Io.Reader) !?u64 {
    var length: ?u64 = null;
    var lines: usize = 0;
    while (true) : (lines += 1) {
        const line = reader.takeDelimiterInclusive('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                _ = try reader.discardDelimiterInclusive('\n');
                continue;
            },
            else => return err,
        };
        const text = std.mem.trimEnd(u8, line, "\r\n");
        if (text.len == 0) {
            if (lines == 0) continue; // between two messages
            return length;
        }
        if (!std.ascii.startsWithIgnoreCase(text, LENGTH_HEADER)) continue;
        length = std.fmt.parseInt(u64, std.mem.trim(u8, text[LENGTH_HEADER.len..], " \t"), 10) catch null;
    }
}

pub fn write(writer: *std.Io.Writer, json: []const u8) std.Io.Writer.Error!void {
    try writer.print("Content-Length: {d}\r\n\r\n{s}", .{ json.len, json });
    try writer.flush();
}

/// Whether `json` nests deeper than MAX_DEPTH, told without parsing it.
pub fn tooDeep(json: []const u8) bool {
    var depth: usize = 0;
    var i: usize = 0;
    var in_string = false;
    while (i < json.len) : (i += 1) switch (json[i]) {
        '\\' => if (in_string) {
            i += 1;
        },
        '"' => in_string = !in_string,
        '[', '{' => if (!in_string) {
            depth += 1;
            if (depth > MAX_DEPTH) return true;
        },
        ']', '}' => if (!in_string) {
            depth -|= 1;
        },
        else => {},
    };
    return false;
}
