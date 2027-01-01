//! What a debugger evaluates in a paused run (paused.zig), and that the run goes on as if
//! nothing had been typed.

const std = @import("std");
const testing = std.testing;
const test_pause = @import("test_pause.zig");
const Paused = @import("paused.zig").Paused;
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
