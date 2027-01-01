//! The call stack of a paused run (stack.zig).

const std = @import("std");
const testing = std.testing;
const VM = @import("../vm/vm.zig").VM;
const stack = @import("stack.zig");
const test_pause = @import("test_pause.zig");
const Paused = @import("paused.zig").Paused;
const PausingRun = test_pause.PausingRun;

fn expectFrame(paused: *const Paused, from_top: usize, name: []const u8, line: u32, called_by: ?[]const u8) !void {
    const frame = stack.frameAt(paused.vm, from_top) orelse return error.NoSuchFrame;
    try testing.expectEqualStrings(name, frame.name);
    try testing.expectEqual(line, frame.position.?.line);
    try testing.expectEqual(called_by == null, frame.called_by == null);
    if (called_by) |native| try testing.expectEqualStrings(native, frame.called_by.?);
}

fn expectFrames(paused: *const Paused, comptime frames: []const struct { []const u8, u32, ?[]const u8 }) !void {
    for (frames, 0..) |frame, i| try expectFrame(paused, i, frame[0], frame[1], frame[2]);
    try testing.expectEqual(frames.len, stack.depth(paused.vm));
    try testing.expect(stack.frameAt(paused.vm, frames.len) == null);
}

test "debug stack: each frame's function and line, innermost first, a built-in between a block and its giver" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectFrames(paused, &.{ .{ "inner", 2, null }, .{ "block", 5, "each" }, .{ "outer", 5, null }, .{ "script", 7, null } });
        }
    }.look);
    defer run.deinit();
    _ = try run.run(
        \\def inner(n)
        \\  debugger
        \\end
        \\def outer
        \\  [1].each { |n| inner(n) }
        \\end
        \\outer
    );
}

test "debug stack: an argument's call is the code's own, not the built-in's the argument is for" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            switch (run.pauses) {
                1 => try expectFrames(paused, &.{ .{ "twice", 2, null }, .{ "script", 14, null } }),
                2 => try expectFrames(paused, &.{ .{ "initialize", 7, null }, .{ "script", 15, null } }),
                // What `puts` itself asks for is its own
                3 => try expectFrames(paused, &.{ .{ "to_s", 10, "puts" }, .{ "script", 15, null } }),
                else => return error.TestUnexpectedResult,
            }
        }
    }.look);
    defer run.deinit();
    run.vm.host.print_handler = struct {
        fn drop(_: *VM, _: []const u8) void {}
    }.drop;
    _ = try run.run(
        \\def twice(n)
        \\  debugger
        \\  n * 2
        \\end
        \\class Box
        \\  def initialize(n)
        \\    debugger
        \\  end
        \\  def to_s
        \\    debugger
        \\    "box"
        \\  end
        \\end
        \\puts(twice(1))
        \\puts(Box(1))
    );
    try testing.expectEqual(@as(usize, 3), run.pauses);
}

test "debug stack: no built-in is named where the script's own code calls" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            switch (run.pauses) {
                // A lambda called, a block yielded to, and a constructor
                1 => try expectFrames(paused, &.{ .{ "block", 1, null }, .{ "script", 2, null } }),
                2 => try expectFrames(paused, &.{ .{ "block", 6, null }, .{ "twice", 4, null }, .{ "script", 6, null } }),
                3 => try expectFrames(paused, &.{ .{ "initialize", 9, null }, .{ "script", 12, null } }),
                else => return error.TestUnexpectedResult,
            }
        }
    }.look);
    defer run.deinit();
    _ = try run.run(
        \\l = -> { debugger }
        \\l.call
        \\def twice
        \\  yield
        \\end
        \\twice { debugger }
        \\class Box
        \\  def initialize
        \\    debugger
        \\  end
        \\end
        \\Box.new
    );
    try testing.expectEqual(@as(usize, 3), run.pauses);
}
