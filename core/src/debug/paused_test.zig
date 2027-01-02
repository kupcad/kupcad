//! What a debugger evaluates in a paused run (paused.zig), and that the run goes on as if
//! nothing had been typed.

const std = @import("std");
const testing = std.testing;
const test_pause = @import("test_pause.zig");
const Paused = @import("paused.zig").Paused;
const variables = @import("variables.zig");
const VM = @import("../vm/vm.zig").VM;
const MemoryVfs = @import("../vfs/memory.zig").MemoryVfs;
const PausingRun = test_pause.PausingRun;
const State = test_pause.State;
const expectValue = test_pause.expectValue;
const expectFailure = test_pause.expectFailure;

/// A time limit the pauses below outlast, and how long they do.
const LIMIT_MS = 400;
const LONG_PAUSE: std.Io.Duration = .fromMilliseconds(3 * LIMIT_MS);

test "debug evaluate: an expression runs in the frame chosen, with its variables and its self" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "n", "1");
            try expectValue(paused, 1, "n", "20");
            try expectValue(paused, 1, "@size + n", "27");
            try expectValue(paused, 1, "n = 30", "30");
            try expectValue(paused, 1, "self.grown(1)", "8");
            try expectValue(paused, 2, "top", "5");
            try expectValue(paused, 2, "top = 6", "6");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run(
        \\def pause(n)
        \\  debugger
        \\end
        \\class Part
        \\  def initialize
        \\    @size = 7
        \\  end
        \\  def build(n)
        \\    pause(1)
        \\    n
        \\  end
        \\  private def grown(by)
        \\    @size + by
        \\  end
        \\end
        \\top = 5
        \\r = Part.new.build(20)
    ));
    try testing.expectEqual(@as(f64, 30), try run.number("r"));
    try testing.expectEqual(@as(f64, 6), try run.number("top"));
}

test "debug evaluate: a bare name calls a function, as in the script, unless a variable has it" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "sides", "99"); // the method's parameter
            try expectValue(paused, 1, "sides", "6");
            try expectValue(paused, 1, "sides + 1", "7");
            try expectValue(paused, 1, "[1].map { sides }", "[6]");
            try expectFailure(paused, "pause", .run, "ArgumentError: pause takes 1 argument, got 0");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run(
        \\def sides = 6
        \\def pause(sides)
        \\  debugger
        \\end
        \\pause(99)
    ));
}

test "debug evaluate: a name is a variable as it is where the script paused" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "n -1", "4");
            try expectValue(paused, 0, "pts [0]", "7");
            try expectValue(paused, 0, "top -1", "2");
            try expectValue(paused, 0, "held = n -2", "3");
            try expectValue(paused, 0, "held -1", "2");
            // Read and then set in one line, which a file's first use of it can't
            try expectValue(paused, 0, "t = n; n = held; held = t; n -1", "2");
            // Where the script's own level paused, a block writes its variable
            try expectValue(paused, 1, "[1, 2].each { |i| top += i }; top", "6");
            try expectValue(paused, 1, "old = top; top = 9; old -1", "5");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run(
        \\top = 3
        \\def pause(n, pts)
        \\  debugger
        \\  n
        \\end
        \\r = pause(5, [7, 8])
    ));
    try testing.expectEqual(@as(f64, 3), try run.number("r"));
    try testing.expectEqual(@as(f64, 9), try run.number("top"));
}

test "debug evaluate: in an imported module a name is what the module has, not the script" {
    var files: MemoryVfs = .init(testing.allocator);
    defer files.deinit();
    try files.vfs().writeFile("lib.kup", "size = 4\ndef twice(n = 1) = n * 2\ndef pause(n)\n  debugger\n  size\nend\nexport pause");
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "size -1", "3");
            // A function there, though a variable of the script
            try expectValue(paused, 0, "twice -3", "-6");
            try expectValue(paused, 1, "twice -3", "7");
        }
    }.look);
    defer run.deinit();
    run.vm.vfs = files.vfs();
    try testing.expectEqual(.ok, try run.run(
        \\import { pause } from "./lib.kup"
        \\twice = 10
        \\r = pause(5)
    ));
    try testing.expectEqual(@as(usize, 1), run.pauses);
    try testing.expectEqual(@as(f64, 4), try run.number("r"));
}

test "debug evaluate: a block's yield and a lambda typed at the pause mean what they do in the method" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "yield(4)", "8");
            try expectValue(paused, 0, "[1, 2].map { |x| x + n + @k }", "[111, 112]");
            try expectValue(paused, 0, "total = 0\n[1, 2].each { |x| total += x }\ntotal", "3");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run(
        \\class A
        \\  def go(n)
        \\    @k = 100
        \\    debugger
        \\  end
        \\end
        \\A.new.go(10) { |x| x * 2 }
    ));
}

test "debug evaluate: a bare super is refused, its arguments not being the method's" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectFailure(paused, "super", .compile, "write super(...)");
            try expectValue(paused, 0, "super(n)", "5");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run(
        \\class A
        \\  def go(n = 1) = n + 1
        \\end
        \\class B < A
        \\  def go(n)
        \\    debugger
        \\  end
        \\end
        \\B.new.go(4)
    ));
    try testing.expectEqual(@as(usize, 1), run.pauses);
}

test "debug evaluate: a new name is the pause's own, also at the script's top level" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            if (run.pauses == 1) {
                try expectValue(paused, 0, "tmp = width * 2", "20");
                try expectValue(paused, 0, "tmp + 1", "21");
                try expectValue(paused, 0, "tmp += 5", "25");
                try expectValue(paused, 0, "width = tmp", "25");
            } else try expectFailure(paused, "tmp", .run, "tmp");
            try testing.expect(paused.vm.globals.get("tmp") == null);
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run("width = 10\ndebugger\nr = width\ndebugger"));
    try testing.expectEqual(@as(f64, 25), try run.number("r"));
}

test "debug evaluate: a lambda made at a pause keeps what it captured when the run goes on" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "step = 3\nf = ->(x) { step += x }\nnil", "nil");
        }
    }.look);
    defer run.deinit();
    run.vm.hooks.setZealousGc(true);
    try testing.expectEqual(.ok, try run.run("f = nil\ndebugger\nf.call(1)\nr = f.call(10)"));
    try testing.expectEqual(@as(f64, 14), try run.number("r"));
}

test "debug evaluate: a value, an error and a compile error leave the run as it was" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const before: State = .of(paused.vm);
            try testing.expectEqual(@as(usize, 1), before.rescues);
            try expectValue(paused, 0, "begin\n  raise 'mine'\nrescue => e\n  e.message\nend", "\"mine\"");
            paused.forgetFrom(0);
            try testing.expectEqual(before, State.of(paused.vm));

            const failures = [_]struct { []const u8, @import("paused.zig").Failure.Kind, []const u8 }{
                .{ "raise 'boom'", .run, "boom" },
                .{ "[1].each { |i| nothing_here }", .run, "nothing_here" },
                .{ "made = 1\nraise 'after'", .run, "after" },
                .{ "cube = 5", .compile, "cube" },
                .{ "1 +", .syntax, "1:" },
            };
            for (failures) |f| {
                try expectFailure(paused, f[0], f[1], f[2]);
                try testing.expectEqual(before, State.of(paused.vm));
                try testing.expect(paused.vm.last_error == null);
            }
            try testing.expect(!paused.vm.attention.ending());
        }
    }.look);
    defer run.deinit();
    run.vm.hooks.setLimit(1_000_000);
    try testing.expectEqual(.ok, try run.run(
        \\r = 0
        \\begin
        \\  debugger
        \\  r = 1
        \\  raise "own"
        \\rescue => e
        \\  r = 2 if e.message == "own"
        \\end
    ));
    try testing.expectEqual(@as(f64, 2), try run.number("r"));
}

test "debug evaluate: an expression that never ends is stopped at its own limit, and the next one runs" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const result = try paused.evaluate(0, "while true\nend", 50);
            defer result.deinit(testing.allocator);
            try testing.expectEqualStrings("Time limit", result.failed.message[0.."Time limit".len]);
            try expectValue(paused, 0, "1 + 1", "2");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run("debugger\nr = 1"));
}

fn overrun(_: ?*anyopaque) void {
    @panic("the run's hard stop ended what was evaluated at a pause");
}

test "debug evaluate: after a pause past the time limit, a kernel call is neither stopped nor the host's to end" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            try testing.io.sleep(LONG_PAUSE, .awake);
            try testing.expect(!run.vm.pastDeadline());
            try expectValue(paused, 0, "(cube(4) - sphere(1, segments: 64)).volume < 64", "true");
            try testing.expect(!run.vm.interrupt.requested());
        }
    }.look);
    defer run.deinit();
    run.vm.run_watch.overrun = .{ .grace = .fromMilliseconds(0), .call = overrun };
    run.vm.setTimeLimit(LIMIT_MS);
    try testing.expectEqual(.ok, try run.run("debugger\nr = cube(2).volume"));
    try testing.expectApproxEqAbs(@as(f64, 8), try run.number("r"), 1e-9);
}

/// What has to be as if nothing was evaluated, however it ended.
fn expectUntouched(paused: *Paused, before: State) !void {
    try testing.expectEqual(before, State.of(paused.vm));
    try testing.expect(!paused.vm.attention.asked());
    try testing.expect(!paused.vm.interrupt.requested());
    try testing.expect(paused.vm.last_error == null);
    try expectValue(paused, 0, "1 + 1", "2");
    paused.forgetFrom(0);
}

test "debug evaluate: one ended by its cap, on request or by the memory limit leaves the run as it was" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            if (run.pauses > 1) return;
            const before: State = .of(paused.vm);
            try testing.expectEqual(@as(usize, 1), before.rescues);

            const late = try paused.evaluate(test_pause.frameIndex(paused, 0), "begin\n  while true\n  end\nrescue => e\n  1\nend", 50);
            defer late.deinit(testing.allocator);
            try testing.expectEqual(.limit, late.failed.kind);
            try expectUntouched(paused, before);

            var ender = try testing.io.concurrent(endSoon, .{&run.vm});
            const ended = try paused.evaluate(test_pause.frameIndex(paused, 0), "while true\nend", null);
            defer ended.deinit(testing.allocator);
            ender.await(testing.io);
            try testing.expectEqual(.ended, ended.failed.kind);
            Paused.forgetEnd(&run.vm);
            try expectUntouched(paused, before);

            run.vm.setMemoryLimit(run.vm.gc.bytes_allocated + 1024 * 1024);
            try expectFailure(paused, "s = 'x'\nwhile true\n  s = s + s\nend", .run, "memory limit");
            run.vm.setMemoryLimit(null);
            try expectUntouched(paused, before);

            run.debugging.?.goOn(&run.vm, .step_over, .line);
        }

        fn endSoon(vm: *VM) void {
            testing.io.sleep(.fromMilliseconds(50), .awake) catch {};
            Paused.end(vm);
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    try testing.expectEqual(.ok, try run.run(
        \\r = 0
        \\begin
        \\  debugger
        \\  r = 1
        \\  raise "own"
        \\rescue => e
        \\  r = 2 if e.message == "own"
        \\end
    ));
    try testing.expectEqual(@as(f64, 2), try run.number("r"));
    try testing.expectEqual(@as(usize, 2), run.pauses); // the step ended on the next line
}

test "debug evaluate: what is kept survives a collection during the pause, and is gone after" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            if (run.pauses == 2) {
                try testing.expectEqual(run.vm.stack_top, paused.base);
                return expectFailure(paused, "made", .run, "made");
            }
            const result = try paused.evaluate(0, "made = [1, 'two' + '!']", null);
            run.vm.gc.collectGarbage(&run.vm, false);
            try testing.expectEqualStrings("two!", paused.kept(result.value).?.asArray().items.items[1].asString().chars);
            try expectValue(paused, 0, "made", "[1, \"two!\"]");
        }
    }.look);
    defer run.deinit();
    try testing.expectEqual(.ok, try run.run("debugger\ndebugger"));
    try testing.expectEqual(@as(usize, 2), run.pauses);
}

/// Code whose names are others' outside it, each `%` a place where it pauses: a variable set
/// further on, a class's constants and its `self`, a block around another.
const Written = struct { around: []const u8, typed: []const []const u8 };
const WRITTEN = [_]Written{
    .{ .around = "size = 1\ndef late = 'def'\ndef f(n)\n  %\n  size = 5\n  late = 6\n  other = 7\n  [size, late, other]\nend\nf(3)", .typed = &.{ "size", "late", "n", "other", "size + n", "[1].map { size }", "class T; n = 8; end; n", "class T; fresh = 8; end; fresh" } },
    .{ .around = "def f(n)\n  i = 0\n  while i < 2\n    i += 1\n    %\n    after = i\n  end\n  after\nend\nafter = 9\nf(3)", .typed = &.{ "after", "i", "n -1" } },
    .{ .around = "Z = 'top'\nW = 'w'\nmodule A\n  Z = 'a'\n  class B\n    Z = 'b'\n    def go\n      %\n    end\n  end\n  def self.go\n    %\n  end\nend\nA::B.new.go\nA.go", .typed = &.{ "Z", "W", "B", "A::Z", "[1].map { Z }", "Q" } },
    .{ .around = "Z = 'top'\nclass A\n  Z = 'a'\n  @@n = 4\n  %\n  [1].each { |x| %; self }\n  [1].each { |x| [2].each { |y| % } }\n  Z = 'later'\nend", .typed = &.{ "Z", "self", "@@n", "@@n + 1", "[1].map { self }", "[1].map { [2].map { @@n } }", "@@n = 8", "@none" } },
    .{ .around = "class A\n  def self.make = 3\n  class << self\n    %\n    def two = 2\n  end\n  %\nend\n%", .typed = &.{ "self.to_s.length > 0", "make" } },
    .{ .around = "class Out\n  T = 1\nend\nclass Out::In\n  U = 2\n  %\n  def go\n    %\n  end\nend\nOut::In.new.go", .typed = &.{ "U", "T" } },
    // A class body's own variables: in the body before and after they are set, in its blocks,
    // its defs, a class in it, and after it
    .{ .around = "v = 9\nclass A\n  %\n  v = 7\n  %\n  [1].each { |x| %; v }\n  def size\n    %\n  end\n  %\nend\n%\nA.new.size", .typed = &.{ "v", "v -1", "[1].map { v }", "v = 3; v", "[1].each { v = 6 }; v" } },
    .{ .around = "class A\n  v = 7\n  class B\n    %\n    v = 4\n    %\n    def size\n      %\n    end\n  end\n  %\n  B.new.size\nend", .typed = &.{ "v", "v -1", "[1].map { v }" } },
    .{ .around = "v = 9\nclass A\n  v = 7\n  [1].each do |x|\n    def go\n      %\n      1\n    end\n    go.call\n  end\nend", .typed = &.{ "v", "v -1" } },
    .{ .around = "module M\n  w = 7\n  def self.size\n    %\n  end\n  %\nend\n%\nM.size", .typed = &.{ "w", "w = 3; w", "defined?(w)" } },
    .{ .around = "def f(w)\n  class D\n    %\n    w = 2\n    %\n    def size\n      %\n      w\n    end\n    [1].each { |x| %; w }\n  end\n  %\n  D.new.size\nend\nf(5)", .typed = &.{ "w", "w -1", "[1].map { w }" } },
    // A top-level name set further down, or where the run didn't go
    .{ .around = "def late = 8\nif false\n  gone = 1\nend\n%\nlate = 2\n%\n", .typed = &.{ "late", "gone = 5; gone", "[1].each { gone = 6 }; gone", "late -1 rescue 0" } },
    .{ .around = "def f(n)\n  m = n * 2\n  [1].each do |x|\n    [5].each { |y| %; [m, x, n] }\n  end\nend\nm = 'top'\nf(3)", .typed = &.{ "m", "x + y", "n -1", "->(m) { m }.call(4)", "m = 9; m" } },
};

/// Runs `written` with `typed` at each place, in the script itself or typed at a pause
/// there; what each gave, a line each.
fn resultsOf(written: Written, typed: []const u8, at_pause: bool) ![]u8 {
    const Typing = struct {
        run: PausingRun,
        typed: []const u8,
        out: std.Io.Writer.Allocating = .init(testing.allocator),

        fn look(run: *PausingRun, paused: *Paused) anyerror!void {
            const self: *@This() = @alignCast(@fieldParentPtr("run", run));
            const result = try paused.evaluate(test_pause.frameIndex(paused, 0), self.typed, null);
            defer result.deinit(testing.allocator);
            const w = &self.out.writer;
            switch (result) {
                .value => |slot| try paused.kept(slot).?.stringify(true, w),
                .failed => |failure| try w.writeAll(failure.message),
            }
            try w.writeByte('\n');
        }

        fn print(vm: *VM, text: []const u8) void {
            const run: *PausingRun = @alignCast(@fieldParentPtr("vm", vm));
            const self: *@This() = @alignCast(@fieldParentPtr("run", run));
            self.out.writer.writeAll(text) catch unreachable;
        }
    };
    var source: std.Io.Writer.Allocating = .init(testing.allocator);
    defer source.deinit();
    const w = &source.writer;
    var parts = std.mem.splitScalar(u8, written.around, '%');
    try w.writeAll(parts.first());
    while (parts.next()) |part| {
        if (at_pause) {
            try w.writeAll("debugger");
        } else {
            try w.print("begin; puts((begin; {s}; end).inspect); rescue => e; puts(\"#{{e.class}}: #{{e.message}}\"); end", .{typed});
        }
        try w.writeAll(part);
    }
    var typing: Typing = .{ .run = try .init(Typing.look), .typed = typed };
    defer typing.run.deinit();
    defer typing.out.deinit();
    _ = typing.run.debug();
    typing.run.vm.host.print_handler = Typing.print;
    errdefer std.debug.print("{s}\n", .{source.written()});
    try testing.expectEqual(.ok, try typing.run.run(source.written()));
    return typing.out.toOwnedSlice();
}

test "debug evaluate: what is typed at a pause gives what it gives written there" {
    for (WRITTEN) |written| for (written.typed) |typed| {
        errdefer std.debug.print("typed `{s}` in\n{s}\n", .{ typed, written.around });
        const expected = try resultsOf(written, typed, false);
        defer testing.allocator.free(expected);
        try testing.expect(expected.len > 0);
        const got = try resultsOf(written, typed, true);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    };
}

test "debug evaluate: a class body's line changes no variable outside the body" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            if (run.pauses < 3) {
                // The method's: the body, then a block in it that uses it
                for ([_][]const u8{ "w = 1", "w += 1", "a, w = 1, 2" }) |typed| {
                    try expectFailure(paused, typed, .compile, "'w' is a variable outside this class or module body, and a body assigns only its own variables");
                }
                return expectValue(paused, 0, "w", "5");
            }
            // Both named w: the body's own is the one in reach, and listed
            try expectValue(paused, 0, "w = w + 1", "3");
            const frame = test_pause.frameIndex(paused, 0);
            const found = (try variables.named(paused, testing.allocator, frame, "w")).?;
            try testing.expectEqual(@as(f64, 3), found.value.asNumber());
            const listed = (try variables.page(paused, testing.allocator, .{ .scope = .locals, .frame = frame }, 0, 10)).?;
            defer listed.deinit(testing.allocator);
            try testing.expectEqual(@as(usize, 1), listed.total);
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    try testing.expectEqual(.ok, try run.run("def f(w)\n  class D\n    debugger\n    [1].each { debugger; w }\n    w = 2\n    debugger\n    A = w\n  end\n  [w, D::A]\nend\nr = f(5)\na = r[0]\nb = r[1]"));
    try testing.expectEqual(@as(usize, 3), run.pauses);
    try testing.expectEqual(@as(f64, 5), try run.number("a"));
    try testing.expectEqual(@as(f64, 3), try run.number("b"));
}

test "debug evaluate: what a class body's line makes stays for the pause, the script's as it was" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "v = 3", "3");
            try expectValue(paused, 0, "v", "3");
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    try testing.expectEqual(.ok, try run.run("v = 9\nclass A\n  debugger\n  B = v\nend\nb = A::B + v"));
    try testing.expectEqual(@as(f64, 18), try run.number("b"));
}

test "debug evaluate: a variable around a block that doesn't use it is refused, not read as another" {
    const lost = struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const why = "'n' is a variable around this block that the block doesn't use, so it can't be reached from here";
            for ([_][]const u8{ "n", "n = 1", "n += 1", "n -1", "[1].map { n }", "[1].each { n = 2 }", "a, n = 1, 2" }) |typed| {
                try expectFailure(paused, typed, .compile, why);
            }
            // A parameter of its own, one set after the block, and one of the frame that has it
            try expectValue(paused, 0, "->(n) { n }.call(4)", "4");
            try expectValue(paused, 0, "late", "\"top\"");
            try expectValue(paused, 1, "n", "3");
            try expectValue(paused, 1, "x = 5", "5");
            const block = test_pause.frameIndex(paused, 0);
            try testing.expect(try variables.named(paused, testing.allocator, block, "n") == null);
            // One made in another frame is no stand-in for it
            try expectValue(paused, 2, "own = 7", "7");
            try expectFailure(paused, "own", .compile, "'own' is a variable around this block");
            try testing.expect(try variables.named(paused, testing.allocator, block, "own") == null);
            try expectValue(paused, 2, "made = 7", "7");
            try expectValue(paused, 0, "made", "7");
            // Not one where it stopped yet, it is listed as none, and its name is the global's
            const listed = (try variables.page(paused, testing.allocator, .{ .scope = .locals, .frame = block - 1 }, 0, 10)).?;
            defer listed.deinit(testing.allocator);
            try testing.expectEqual(@as(usize, 2), listed.total);
            const late = (try variables.named(paused, testing.allocator, block - 1, "late")).?;
            try testing.expectEqual(.globals, late.scope);
            try testing.expect(late.value.isString());
        }
    }.look;
    var run = try PausingRun.init(lost);
    defer run.deinit();
    _ = run.debug();
    try testing.expectEqual(.ok, try run.run("n = 'top'\nlate = 'top'\ndef f(n)\n  own = n\n  [1].each { |y| debugger }\n  late = n\nend\nf(3)"));
}

test "debug evaluate: self in a class body's block called once the body is done" {
    const Case = struct { block: []const u8, typed: []const u8, gives: ?[]const u8 };
    for ([_]Case{
        .{ .block = "debugger; self", .typed = "self", .gives = "A" },
        .{ .block = "debugger", .typed = "self", .gives = null },
        .{ .block = "debugger", .typed = "@@n", .gives = null },
        .{ .block = "debugger", .typed = "Z", .gives = "2" },
    }) |case| {
        const Look = struct {
            var now: Case = undefined;
            fn look(_: *PausingRun, paused: *Paused) !void {
                if (now.gives) |gives| return expectValue(paused, 0, now.typed, gives);
                try expectFailure(paused, now.typed, .compile, "this block doesn't use self");
                try testing.expect(try variables.named(paused, testing.allocator, test_pause.frameIndex(paused, 0), "self") == null);
            }
        };
        Look.now = case;
        var run = try PausingRun.init(Look.look);
        defer run.deinit();
        _ = run.debug();
        const source = try std.fmt.allocPrint(testing.allocator, "class A\n  Z = 2\n  @@n = 1\n  H = -> {{ {s} }}\nend\nA::H.call", .{case.block});
        defer testing.allocator.free(source);
        try testing.expectEqual(.ok, try run.run(source));
    }
}

test "debug evaluate: a variable of the script's that has no value yet is the script's once given one" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try expectValue(paused, 0, "gone = 5", "5");
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    try testing.expectEqual(.ok, try run.run("if false\n  gone = 1\nend\ndebugger\nr = gone"));
    try testing.expectEqual(@as(f64, 5), try run.number("r"));
}

test "debug evaluate: a class body's names where a block or a method of it paused" {
    const Case = struct { source: []const u8, typed: []const u8, gives: []const u8, refused: bool = false };
    const outside = "'w' is a variable outside this class or module body, and a body assigns only its own variables";
    for ([_]Case{
        // The body's own variable, from a block in the body, also inside a method
        .{ .source = "class A\n  w = 1\n  [1].each { w; debugger }\nend", .typed = "w = 4", .gives = "4" },
        .{ .source = "def f(w)\n  class B\n    w = 1\n    [1].each { w; debugger }\n  end\nend\nf(9)", .typed = "w = w + 4", .gives = "5" },
        // What is around the body, from the body, a block in it, and a body in that
        .{ .source = "def f(w)\n  class C\n    [1].each { w; debugger }\n  end\nend\nf(9)", .typed = "w = 4", .gives = outside, .refused = true },
        .{ .source = "def f(w)\n  class D\n    class E\n      debugger\n    end\n  end\nend\nf(9)", .typed = "w = 4", .gives = outside, .refused = true },
        .{ .source = "def f(w)\n  [1].each {\n    class G\n      w\n      debugger\n    end }\nend\nf(9)", .typed = "w = 4", .gives = outside, .refused = true },
        // Past the body again, and a block of the method beside it
        .{ .source = "def f(w)\n  class H\n    w = 1\n  end\n  debugger\nend\nf(9)", .typed = "w = w + 1", .gives = "10" },
        .{ .source = "def f(w)\n  class I\n    w = 1\n  end\n  [1].each { w; debugger }\nend\nf(9)", .typed = "w = w + 1", .gives = "10" },
        // A method of the class has names of its own
        .{ .source = "class J\n  w = 1\n  def g\n    debugger\n  end\nend\nJ.new.g", .typed = "w = 4", .gives = "4" },
        .{ .source = "class K\n  def g\n    v = 2\n    [1].each { v; debugger }\n  end\nend\nK.new.g", .typed = "v += 1", .gives = "3" },
    }) |case| {
        const Look = struct {
            var now: Case = undefined;
            fn look(_: *PausingRun, paused: *Paused) !void {
                if (now.refused) return expectFailure(paused, now.typed, .compile, now.gives);
                try expectValue(paused, 0, now.typed, now.gives);
            }
        };
        errdefer std.debug.print("in:\n{s}\ntyped: {s}\n", .{ case.source, case.typed });
        Look.now = case;
        var run = try PausingRun.init(Look.look);
        defer run.deinit();
        _ = run.debug();
        try testing.expectEqual(.ok, try run.run(case.source));
        try testing.expectEqual(@as(usize, 1), run.pauses);
    }
}

test "debug evaluate: the run keeps its time limit, its errors told or not as before" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            const vm = paused.vm;
            vm.mute_errors = false;
            try expectFailure(paused, "raise 'typed'", .run, "typed");
            try testing.expect(!vm.mute_errors);
            vm.mute_errors = true;
            try expectFailure(paused, "raise 'typed'", .run, "typed");
            try testing.expect(vm.mute_errors);
            try expectValue(paused, 0, "1 + 1", "2");
        }
    }.look);
    defer run.deinit();
    run.vm.setTimeLimit(LIMIT_MS);
    try testing.expectEqual(.execution_limit_exceeded, try run.run("debugger\nwhile true\nend"));
    try testing.expect(std.mem.startsWith(u8, run.vm.last_error.?, "Time limit: "));
}
