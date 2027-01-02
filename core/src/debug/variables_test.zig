//! What a debugger shows of a paused run (variables.zig), and that showing it runs nothing.

const std = @import("std");
const testing = std.testing;
const value = @import("../core/value.zig");
const test_pause = @import("test_pause.zig");
const variables = @import("variables.zig");
const Paused = @import("paused.zig").Paused;
const PausingRun = test_pause.PausingRun;
const expectValue = test_pause.expectValue;

const MANY = std.math.maxInt(usize);

/// The children of `place`, a line for each: its step, its name and its value.
fn expectChildren(paused: *Paused, place: variables.Place, expected: []const u8) !void {
    try expectPage(paused, place, 0, MANY, expected);
}

fn expectPage(paused: *Paused, place: variables.Place, first: usize, count: usize, expected: []const u8) !void {
    const page = try variables.page(paused, testing.allocator, place, first, count) orelse return error.PlaceNotFound;
    defer page.deinit(testing.allocator);
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    const w = &text.writer;
    for (page.children) |child| {
        try w.print("{d} ", .{child.at});
        try child.name.write(w);
        try w.writeAll(" = ");
        switch (child.content) {
            .value => |held| try variables.writeShown(held, w),
            .lazy => try w.writeAll("?"),
        }
        try w.writeByte('\n');
    }
    try testing.expectEqualStrings(expected, text.written());
}

/// The step to the child of `place` named `name`.
fn stepTo(paused: *Paused, place: variables.Place, name: []const u8) !u32 {
    const page = (try variables.page(paused, testing.allocator, place, 0, MANY)).?;
    defer page.deinit(testing.allocator);
    for (page.children) |child| if (child.name == .text and std.mem.eql(u8, child.name.text, name)) return child.at;
    return error.NoSuchChild;
}

fn valueNamed(paused: *Paused, frame: usize, name: []const u8) !?value.Value {
    return if (try variables.named(paused, testing.allocator, frame, name)) |found| found.value else null;
}

/// Runs `source` to its `debugger` call, and looks there.
fn lookAt(source: []const u8, look: *const fn (run: *PausingRun, paused: *Paused) anyerror!void) !void {
    var run = try PausingRun.init(look);
    defer run.deinit();
    run.vm.host.print_handler = struct {
        fn print(_: *@import("../vm/vm.zig").VM, _: []const u8) void {
            @panic("showing a value printed");
        }
    }.print;
    _ = run.debug();
    try testing.expectEqual(.ok, try run.run(source));
    try testing.expectEqual(@as(usize, 1), run.pauses);
}

test "debug variables: each scope of a frame, by name" {
    try lookAt(
        \\top = 5
        \\limit = 2
        \\class Part
        \\  def initialize
        \\    @size = 7
        \\    @tags = [:a]
        \\  end
        \\  def build(n)
        \\    wide = n * 2
        \\    [1].each do |x|
        \\      y = x + wide
        \\      debugger
        \\    end
        \\  end
        \\end
        \\Part.new.build(20)
    , struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const block = test_pause.frameIndex(paused, 0);
            try expectChildren(paused, .{ .scope = .locals, .frame = block }, "1 x = 1\n3 y = 41\n");
            try expectChildren(paused, .{ .scope = .captured, .frame = block }, "0 wide = 40\n");
            try expectChildren(paused, .{ .scope = .self, .frame = block }, "0 @size = 7\n1 @tags = [:a]\n");
            try expectChildren(paused, .{ .scope = .globals, .frame = block }, "0 limit = 2\n1 top = 5\n");
            try expectChildren(paused, .{ .scope = .kept, .frame = block }, "");
            try expectChildren(paused, .{ .scope = .locals, .frame = block - 1 }, "1 n = 20\n3 wide = 40\n");
            try expectValue(paused, 0, "made = y + 1", "42");
            try expectChildren(paused, .{ .scope = .kept, .frame = block }, "0 made = 42\n");
        }
    }.look);
}

test "debug variables: every type of value, and what it holds" {
    const shown = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "nil", "nil", "" },
        .{ "true", "true", "" },
        .{ "1.5", "1.5", "" },
        .{ "'a\"b'", "\"a\\\"b\"", "" },
        .{ ":sym", ":sym", "" },
        .{ "[1, [2]]", "[1, [2]]", "0 [0] = 1\n1 [1] = [2]\n" },
        .{ "{ a: 1, 'b' => [2] }", "{a: 1, \"b\" => [2]}", "0 :a = 1\n1 \"b\" = [2]\n" },
        .{ "(1...9)", "1...9", "0 first = 1\n1 last = 9\n2 step = 1\n" },
        .{ "->(x) { x }", "#<Proc>", "" },
        .{ "Vector.new(1, 2)", "Vector(1, 2)", "0 x = 1\n1 y = 2\n" },
        .{ "cube(2)", "#<Solid>", "0 volume = ?\n1 surface_area = ?\n2 bbox = ?\n" },
        .{ "square(2)", "#<Sketch>", "0 area = ?\n1 bbox = ?\n" },
        .{ "cube(2).bbox", "BoundingBox(min: [0, 0, 0], max: [2, 2, 2])", "0 min x = 0\n1 min y = 0\n2 min z = 0\n3 max x = 2\n4 max y = 2\n5 max z = 2\n" },
        .{ "Data.define(:w).new(w: 3)", "#<data w=3>", "0 w = 3\n" },
        .{ "line([0, 0], [3, 4])", "#<Path 1 segment from [0, 0] to [3, 4]>", "0 bbox = ?\n" },
        .{ "Random.new(4)", "#<Random seed: 4>", "" },
        .{ "Part", "Part", "" },
        .{ "Transform.translate(1, 2, 3)", "Transform(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3)", "" },
        .{ "assemble(name: 'a', parts: [cube(2)])", "#<Assembly a, 1 part>", "0 parts = [#<Solid>]\n1 volume = ?\n2 bbox = ?\n" },
        .{ "Part.new.method(:size)", "#<Method Part#size>", "0 receiver = #<Part>\n" },
    };
    inline for (shown) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try lookAt("class Part\n  def size = 1\nend\nv = " ++ case[0] ++ "\ndebugger", struct {
            fn look(_: *PausingRun, paused: *Paused) !void {
                const held = try valueNamed(paused, 0, "v") orelse return error.NoSuchName;
                var text: std.Io.Writer.Allocating = .init(testing.allocator);
                defer text.deinit();
                try variables.writeShown(held, &text.writer);
                try testing.expectEqualStrings(case[1], text.written());
                if (held.isClass()) return; // no variable of the script's
                const globals: variables.Place = .{ .scope = .globals, .frame = 0 };
                const step = try stepTo(paused, globals, "v");
                try expectChildren(paused, .{ .scope = .globals, .frame = 0, .steps = &.{step} }, case[2]);
                const count = variables.countOf(held);
                try testing.expectEqual(std.mem.countScalar(u8, case[2], '\n'), count.named + count.indexed);
            }
        }.look);
    }
}

test "debug variables: an object whose inspect raises, loops or prints is shown by its fields" {
    inline for (.{ "raise 'no'", "while true\n    end", "puts 'hi'" }) |body| {
        try lookAt("class Odd\n  def initialize\n    @a = 1\n  end\n  def inspect\n    " ++ body ++ "\n  end\n  def to_s = inspect\nend\nodd = Odd.new\ndebugger", struct {
            fn look(_: *PausingRun, paused: *Paused) !void {
                try expectChildren(paused, .{ .scope = .globals, .frame = 0 }, "0 odd = #<Odd>\n");
                try expectChildren(paused, .{ .scope = .globals, .frame = 0, .steps = &.{0} }, "0 @a = 1\n");
            }
        }.look);
    }
}

test "debug variables: a large value is shown cut, and its elements a page at a time" {
    try lookAt("big = (1..5000).to_a\nlong = (1..4000).map { |i| 'é' }.join\ncontrol = (1..4000).map { |i| \"\\u0001\" }.join\ndebugger", struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const big: variables.Place = .{ .scope = .globals, .frame = 0, .steps = &.{0} };
            try expectPage(paused, big, 4998, 100, "4998 [4998] = 4999\n4999 [4999] = 5000\n");
            try expectPage(paused, big, 100, 2, "100 [100] = 101\n101 [101] = 102\n");
            try expectPage(paused, big, 6000, 2, "");
            const page = (try variables.page(paused, testing.allocator, big, 0, 1)).?;
            defer page.deinit(testing.allocator);
            try testing.expectEqual(@as(usize, 5000), page.total);

            for ([_][]const u8{ "big", "long", "control" }, [_][]const u8{ "…", "…\" (8000 bytes)", "…\" (4000 bytes)" }) |name, end| {
                var text: std.Io.Writer.Allocating = .init(testing.allocator);
                defer text.deinit();
                try variables.writeShown((try valueNamed(paused, 0, name)).?, &text.writer);
                try testing.expect(text.written().len < 7 * variables.MAX_SHOWN_BYTES);
                try testing.expect(std.unicode.utf8ValidateSlice(text.written()));
                try testing.expect(std.mem.endsWith(u8, text.written(), end));
            }
        }
    }.look);
}

test "debug variables: a value that holds itself is read as deep as it is asked for" {
    try lookAt("a = [1]\na.push(a)\ndebugger", struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectChildren(paused, .{ .scope = .globals, .frame = 0, .steps = &.{ 0, 1, 1, 1 } }, "0 [0] = 1\n1 [1] = [1, [...]]\n");
        }
    }.look);
}

test "debug variables: a place that is no more has no value" {
    try lookAt("a = [1, 2]\ndebugger", struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const second: variables.Place = .{ .scope = .globals, .frame = 0, .steps = &.{ 0, 1 } };
            try testing.expectEqual(@as(f64, 2), (try variables.valueAt(paused, testing.allocator, second)).?.asNumber());
            try expectValue(paused, 0, "a.pop", "2");
            try testing.expect(try variables.valueAt(paused, testing.allocator, second) == null);
            for ([_]variables.Place{
                .{ .scope = .globals, .frame = 0, .steps = &.{ 0, 1, 0 } },
                .{ .scope = .globals, .frame = 0, .steps = &.{9} },
                .{ .scope = .locals, .frame = 7 },
                .{ .scope = .locals, .frame = 7, .steps = &.{0} },
            }) |gone| try testing.expect(try variables.page(paused, testing.allocator, gone, 0, MANY) == null);
        }
    }.look);
}

test "debug variables: a name is read as it is, and a call is not made" {
    try lookAt(
        \\class Part
        \\  attr_reader :size
        \\  def initialize
        \\    @size = 7
        \\  end
        \\  def look(n)
        \\    debugger
        \\  end
        \\  def grow
        \\    raise "called"
        \\  end
        \\end
        \\top = 5
        \\Part.new.look(3)
    , struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const frame = test_pause.frameIndex(paused, 0);
            try testing.expectEqual(@as(f64, 3), (try valueNamed(paused, frame, "n")).?.asNumber());
            try testing.expectEqual(@as(f64, 7), (try valueNamed(paused, frame, "@size")).?.asNumber());
            try testing.expectEqual(@as(f64, 5), (try valueNamed(paused, frame, "top")).?.asNumber());
            try testing.expect((try valueNamed(paused, frame, "self")).?.isInstance());
            for ([_][]const u8{ "grow", "self.grow", "grow()", "n + 1", "@none", "", "self.size" }) |none| {
                try testing.expect(try valueNamed(paused, frame, none) == null);
            }
            try testing.expect(try valueNamed(paused, frame + 1, "n") == null);
        }
    }.look);
}

test "debug variables: a shape's measure is worked out when asked for, and ended at its cap" {
    try lookAt("solid = cube(2)\nheavy = (1..40).to_a.reduce(sphere(10, segments: 200)) { |s, i| s - sphere(9, segments: 200 + i).translate(x: i / 7.0) }\ndebugger", struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const before: test_pause.State = .of(paused.vm);
            const solid = (try valueNamed(paused, 0, "solid")).?;
            const volume = try paused.compute(solid, .volume, null);
            try testing.expectApproxEqAbs(@as(f64, 8), paused.kept(volume.value).?.asNumber(), 1e-9);
            paused.forgetFrom(0);
            // Known now, it is shown as it is
            try testing.expectApproxEqAbs(@as(f64, 8), (try variables.valueAt(paused, testing.allocator, .{ .scope = .globals, .frame = 0, .steps = &.{ try stepTo(paused, .{ .scope = .globals, .frame = 0 }, "solid"), 0 } })).?.asNumber(), 1e-9);

            const late = try paused.compute((try valueNamed(paused, 0, "heavy")).?, .volume, 30);
            defer late.deinit(testing.allocator);
            try testing.expectEqual(.limit, late.failed.kind);
            try testing.expect(!paused.vm.interrupt.requested());
            try testing.expectEqual(before, test_pause.State.of(paused.vm));
            const box = try paused.compute(solid, .bbox, null);
            try testing.expect(paused.kept(box.value).?.asObj().obj_type == .bbox);
        }
    }.look);
}

test "debug variables: a shape's measure is its own where the script has a variable called subject" {
    const State = struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const part = (try valueNamed(paused, paused.vm.frames.items.len - 1, "part")).?;
            const volume = try paused.compute(part, .volume, null);
            try testing.expectApproxEqAbs(@as(f64, 8), paused.kept(volume.value).?.asNumber(), 1e-9);
        }
    };
    try lookAt("def f(subject)\n  part = cube(2)\n  debugger\n  part\nend\nf(cube(10))", State.look);
}

test "debug variables: a top-level variable made at the pause moves no other's place" {
    const State = struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const globals: variables.Place = .{ .scope = .globals, .frame = 0 };
            const before = try stepTo(paused, globals, "CCC");
            const made = try paused.evaluate(0, "AAA = [9]", null);
            defer made.deinit(testing.allocator);
            try testing.expect(made == .value);
            try testing.expectEqual(before, try stepTo(paused, globals, "CCC"));
            try expectChildren(paused, .{ .scope = .globals, .frame = 0, .steps = &.{before} }, "0 [0] = 3\n");
            _ = try stepTo(paused, globals, "AAA");
        }
    };
    try lookAt("BBB = [1]\nCCC = [3]\ndebugger", State.look);
}

test "debug variables: text is cut where a character ends, whatever the character's bytes" {
    const text = "aé⌀😀";
    for ([_]usize{ 0, 1, 1, 3, 3, 3, 6, 6, 6, 6, 10, 10 }, 0..) |whole, most| {
        try testing.expectEqual(whole, variables.wholeCharacters(text, most));
    }
    // Bytes that are no character's are left as they are
    try testing.expectEqual(@as(usize, 2), variables.wholeCharacters("a\xff", 2));
}

test "debug variables: an object's fields a page at a time" {
    try lookAt("class Box\n  def initialize\n    @w = 1\n    @d = 2\n    @h = 3\n  end\nend\nb = Box.new\ndebugger", struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const globals: variables.Place = .{ .scope = .globals, .frame = 0 };
            const box: variables.Place = .{ .scope = .globals, .frame = 0, .steps = &.{try stepTo(paused, globals, "b")} };
            try expectPage(paused, box, 1, 1, "1 @d = 2\n");
            try expectPage(paused, box, 2, 9, "2 @h = 3\n");
            try expectPage(paused, box, 3, 9, "");
        }
    }.look);
}
