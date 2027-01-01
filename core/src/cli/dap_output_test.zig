//! A debugged script's output on its way to the editor.

const std = @import("std");
const testing = std.testing;
const dap_output = @import("dap_output.zig");
const Output = dap_output.Output;
const Category = dap_output.Category;

/// The events sent, as `category:text|`.
const Sent = struct {
    text: std.ArrayList(u8) = .empty,
    events: usize = 0,
    longest: usize = 0,

    fn output(self: *Sent) Output {
        return .{ .allocator = testing.allocator, .io = testing.io, .sink = .{ .context = self, .send = send } };
    }

    fn send(context: *anyopaque, category: Category, text: []const u8) void {
        const self: *Sent = @ptrCast(@alignCast(context));
        self.events += 1;
        self.longest = @max(self.longest, text.len);
        for ([_][]const u8{ @tagName(category), ":", text, "|" }) |part| self.text.appendSlice(testing.allocator, part) catch @panic("out of memory");
    }
};

test "output: what is printed is gathered, in order across its categories" {
    var sent: Sent = .{};
    defer sent.text.deinit(testing.allocator);
    var output = sent.output();
    defer output.deinit();
    for ([_][]const u8{ "a", "b\n" }) |text| output.write(.stdout, text);
    output.write(.stderr, "warned\n");
    output.write(.stdout, "c\n");
    output.flush();
    output.flush(); // nothing more
    try testing.expectEqualStrings("stdout:ab\n|stderr:warned\n|stdout:c\n|", sent.text.items);
}

test "output: a tick holds back a character begun, which the next bytes finish" {
    var sent: Sent = .{};
    defer sent.text.deinit(testing.allocator);
    var output = sent.output();
    defer output.deinit();
    const euro = "€";
    output.write(.stdout, "1" ++ euro[0..2]);
    output.tick();
    output.write(.stdout, euro[2..]);
    output.tick();
    try testing.expectEqualStrings("stdout:1|stdout:€|", sent.text.items);
}

test "output: past a second's most it is left out, and how much is told" {
    var sent: Sent = .{};
    defer sent.text.deinit(testing.allocator);
    var output = sent.output();
    defer output.deinit();
    const text = try testing.allocator.alloc(u8, dap_output.MAX_SECOND_BYTES + 5);
    defer testing.allocator.free(text);
    @memset(text, 'x');
    output.write(.stdout, text);
    output.flush();
    try testing.expect(sent.longest <= 64 * 1024);
    try testing.expect(sent.events < 100);
    try testing.expect(std.mem.endsWith(u8, sent.text.items, "|console:… 5 bytes of output left out: more than is shown of one second\n|"));
}
