//! Where a debug run pauses, and where it goes from there (debugging.zig): breakpoints,
//! steps, a pause asked for, errors.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const test_pause = @import("test_pause.zig");
const debugging_mod = @import("../vm/debugging.zig");
const Paused = @import("paused.zig").Paused;
const VM = @import("../vm/vm.zig").VM;
const chunk = @import("../vm/chunk.zig");
const value = @import("../core/value.zig");
const PausingRun = test_pause.PausingRun;
const expectPauses = test_pause.expectPauses;
const SCRIPT = debugging_mod.SCRIPT;
const IN = test_pause.IN;
const OVER = test_pause.OVER;
const OUT = test_pause.OUT;
const GO = test_pause.GO;

/// How long the other thread of a test lets the run go before it does what it does.
const MEANWHILE: std.Io.Duration = .fromMilliseconds(50);

const CALLS =
    \\def inner(n)
    \\  m = n + 1
    \\  m * 2
    \\end
    \\def outer(n)
    \\  a = inner(n)
    \\  b = a + 1
    \\  b
    \\end
    \\x = outer(1)
    \\y = x + 1
;

test "debugging: a run with nothing set pauses nowhere" {
    try expectPauses(.{ .source = CALLS }, "");
}

test "debugging: a breakpoint stops before its line, each time it is reached" {
    try expectPauses(.{ .source = CALLS, .breakpoints = &.{ .{ SCRIPT, .{ .line = 7 } }, .{ SCRIPT, .{ .line = 2 } } } }, "breakpoint 2 inner\nbreakpoint 7 outer\n");
    const loop = "i = 0\nwhile i < 3\n  i += 1\nend";
    try expectPauses(.{ .source = loop, .breakpoints = &.{.{ SCRIPT, .{ .line = 3 } }} }, comptime support.repeat("breakpoint 3 script\n", 3));
}

test "debugging: a breakpoint on a line with no statement is at the next that has one" {
    const source = "a = 1\n\n# a note\nb = 2";
    try expectPauses(.{ .source = source, .breakpoints = &.{.{ SCRIPT, .{ .line = 2 } }} }, "breakpoint 4 script\n");
    try expectPauses(.{ .source = source, .breakpoints = &.{.{ SCRIPT, .{ .line = 9 } }} }, "");
}

test "debugging: a step over doesn't enter a call, a step in does, a step out returns to its caller" {
    try expectPauses(.{ .source = CALLS, .pause_first = true, .actions = &.{ OVER, OVER, OVER, OVER, OVER } }, "pause 1 script\nstep 5 script\nstep 10 script\nstep 11 script\n");
    try expectPauses(.{ .source = CALLS, .breakpoints = &.{.{ SCRIPT, .{ .line = 10 } }}, .actions = &.{ IN, IN, OUT, OVER, OVER, OVER } }, "breakpoint 10 script\nstep 6 outer\nstep 2 inner\nstep 7 outer\nstep 8 outer\nstep 11 script\n");
}

test "debugging: a line with two statements is one line step and two statement steps" {
    const source = "a = 1; b = 2\nc = 3";
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &.{ OVER, OVER } }, "pause 1 script\nstep 2 script\n");
    const statement: test_pause.Action = .{ .how = .step_over, .granularity = .statement };
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &.{ statement, statement, statement } }, "pause 1 script\nstep 1 script\nstep 2 script\n");
}

test "debugging: a step over a built-in's line doesn't stop in the block it calls, a step in does, at each call" {
    const source = "a = 0\n[1, 2].each { |x| a += x }\nb = a";
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &.{ OVER, OVER, OVER } }, "pause 1 script\nstep 2 script\nstep 3 script\n");
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &.{ OVER, IN, IN, IN, IN } }, "pause 1 script\nstep 2 script\nstep 2 block\nstep 2 block\nstep 3 script\n");
}

test "debugging: a column breakpoint is in the block on its call's line" {
    const source = "a = 0\n[1, 2].each { |x| a += x }\nb = a";
    try expectPauses(.{ .source = source, .breakpoints = &.{.{ SCRIPT, .{ .line = 2, .column = 19 } }} }, "breakpoint 2 block\nbreakpoint 2 block\n");
    try expectPauses(.{ .source = source, .breakpoints = &.{.{ SCRIPT, .{ .line = 2 } }} }, "breakpoint 2 script\n");

    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, _: *Paused) !void {
            const places = try run.debugging.?.placesBetween(testing.allocator, SCRIPT, 2, 2);
            defer testing.allocator.free(places);
            try testing.expectEqualSlices(debugging_mod.Place, &.{ .{ .line = 2, .column = 1 }, .{ .line = 2, .column = 19 } }, places);
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    run.vm.attention.pause();
    _ = try run.run(source);
    try testing.expectEqual(@as(usize, 1), run.pauses);
}

test "debugging: a chain over several lines stops at its first, counted in UTF-16" {
    // Its own token is the last call's, two lines on; the name before is two bytes a letter
    const source = "'éé'; b = [3, 1]\n  .map { |x| x }\n  .sort\nc = 1";
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &.{ OVER, OVER } }, "pause 1 script\nstep 4 script\n");
    var debugging: debugging_mod.Debugging = .init(testing.allocator, testing.io);
    defer debugging.deinit();
    try debugging.setBreakpoints(SCRIPT, &.{.{ .line = 1, .column = 7 }});
    const unplaced = try debugging.breakpointsOf(testing.allocator, SCRIPT);
    defer testing.allocator.free(unplaced);
    try testing.expectEqualDeep(&[_]debugging_mod.Placed{.{ .wanted = .{ .line = 1, .column = 7 }, .place = null }}, unplaced); // not compiled yet
}

test "debugging: steps through a loop stop at its line once a turn" {
    const source = "for i in 1..2\n  a = i\nend\nb = 1\nwhile b < 3\n  b += 1\nend\nc = 1";
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &@as([20]test_pause.Action, @splat(OVER)) }, "pause 1 script\nstep 2 script\nstep 1 script\nstep 2 script\nstep 1 script\nstep 4 script\n" ++
        "step 5 script\nstep 6 script\nstep 5 script\nstep 6 script\nstep 5 script\nstep 8 script\n");
}

test "debugging: steps through rescue and ensure stop where the run goes" {
    const source =
        \\begin
        \\  a = 1
        \\  raise "no"
        \\  b = 1
        \\rescue => e
        \\  c = 1
        \\ensure
        \\  d = 1
        \\end
        \\f = 1
    ;
    try expectPauses(.{ .source = source, .pause_first = true, .actions = &@as([20]test_pause.Action, @splat(OVER)) }, "pause 1 script\nstep 2 script\nstep 3 script\nstep 6 script\nstep 8 script\nstep 10 script\n");
}

test "debugging: a step over a call that raises stops at the rescue that takes it" {
    const source =
        \\def deep
        \\  raise "no"
        \\end
        \\begin
        \\  deep()
        \\  a = 1
        \\rescue => e
        \\  c = 1
        \\end
    ;
    try expectPauses(.{ .source = source, .breakpoints = &.{.{ SCRIPT, .{ .line = 5 } }}, .actions = &.{ OVER, OVER } }, "breakpoint 5 script\nstep 8 script\n");
}

const LIB =
    \\top = 1
    \\def twice(n)
    \\  n * 2
    \\end
    \\export { twice }
;

test "debugging: a breakpoint in an import stops there, in its functions and in its top-level code" {
    const source = "import { twice } from \"./lib.kup\"\na = twice(2)\nb = a";
    try expectPauses(.{ .source = source, .modules = &.{.{ "lib.kup", LIB }}, .breakpoints = &.{ .{ "lib.kup", .{ .line = 1 } }, .{ "lib.kup", .{ .line = 3 } } }, .actions = &.{ GO, OUT } }, "breakpoint lib.kup:1 script\nbreakpoint lib.kup:3 twice\nstep 3 script\n");
}

test "debugging: an uncaught error is stopped at where it is raised, its stack whole" {
    const source =
        \\def deep(n)
        \\  raise "no" if n == 0
        \\  deep(n - 1)
        \\end
        \\begin
        \\  deep(1)
        \\rescue => e
        \\  a = 1
        \\end
        \\deep(2)
    ;
    try expectPauses(.{ .source = source, .uncaught = true, .result = .runtime_error }, "raised 2 deep\n");
    try expectPauses(.{ .source = source, .raised = true, .result = .runtime_error }, "raised 2 deep\nraised 2 deep\n");
    try expectPauses(.{ .source = source, .result = .runtime_error }, "");

    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try testing.expectEqual(@as(usize, 4), paused.vm.frames.items.len);
            try test_pause.expectValue(paused, 0, "n", "0");
            try test_pause.expectValue(paused, 2, "n", "2");
        }
    }.look);
    defer run.deinit();
    run.vm.mute_errors = true;
    run.debug().stop_on_uncaught.store(true, .release);
    try testing.expectEqual(.runtime_error, try run.run(source));
    try testing.expectEqual(@as(usize, 1), run.pauses);
    try testing.expect(std.mem.find(u8, run.vm.last_error.?, "no") != null);
}

test "debugging: a built-in's error is stopped at too" {
    try expectPauses(.{ .source = "a = [1]\na.nothing", .uncaught = true, .result = .runtime_error }, "raised 2 script\n");
}

test "debugging: an error an ensure throws on is stopped at once, one raised again at each raise" {
    const ensured =
        \\begin
        \\  raise "no"
        \\ensure
        \\  a = 1
        \\end
    ;
    try expectPauses(.{ .source = ensured, .uncaught = true, .raised = true, .result = .runtime_error }, "raised 2 script\n");
    try expectPauses(.{ .source = ensured, .uncaught = true, .result = .runtime_error }, "raised 2 script\n");
    const again =
        \\begin
        \\  raise "no"
        \\rescue => e
        \\  raise e
        \\end
    ;
    try expectPauses(.{ .source = again, .uncaught = true, .result = .runtime_error }, "raised 4 script\n");
    try expectPauses(.{ .source = again, .raised = true, .result = .runtime_error }, "raised 2 script\nraised 4 script\n");
    // A rescue of another class was open at the raise: it is known uncaught as that one throws on
    const other =
        \\begin
        \\  raise ArgumentError, "no"
        \\rescue TypeError => e
        \\  a = 1
        \\end
    ;
    try expectPauses(.{ .source = other, .uncaught = true, .result = .runtime_error }, "raised 1 script\n");
    try expectPauses(.{ .source = other, .raised = true, .uncaught = true, .result = .runtime_error }, "raised 2 script\n");
}

test "debugging: what is evaluated at a pause stops nowhere" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            if (run.pauses > 1) return;
            try test_pause.expectValue(paused, 0, "f(1)", "2");
            try test_pause.expectFailure(paused, "raise 'no'", .run, "no");
            try test_pause.expectValue(paused, 0, "debugger", "nil");
            run.debugging.?.goOn(&run.vm, .step_over, .line);
            try test_pause.expectValue(paused, 0, "f(1)", "2"); // the step asked for stays
        }
    }.look);
    defer run.deinit();
    const debugging = run.debug();
    debugging.stop_on_raised.store(true, .release);
    try debugging.setBreakpoints(SCRIPT, &.{ .{ .line = 2 }, .{ .line = 4 } });
    try testing.expectEqual(.ok, try run.run("def f(n)\n  n + 1\nend\na = 1\nb = 2"));
    try testing.expectEqual(@as(usize, 2), run.pauses);
}

test "debugging: inside a block an expression reads and assigns an outer local it captures" {
    var run = try PausingRun.init(struct {
        fn look(_: *PausingRun, paused: *Paused) !void {
            try test_pause.expectValue(paused, 0, "total", "1");
            try test_pause.expectValue(paused, 0, "total = 10", "10");
        }
    }.look);
    defer run.deinit();
    try run.debug().setBreakpoints(SCRIPT, &.{.{ .line = 3 }});
    try testing.expectEqual(.ok, try run.run("def f\n  total = 1\n  [5].each { |x| total += x }\n  total\nend\nr = f()"));
    // Two stops: at the line, where `total` is f's own, and in the block
    try testing.expectEqual(@as(f64, 15), try run.number("r"));
}

fn setLater(run: *PausingRun) void {
    testing.io.sleep(MEANWHILE, .awake) catch {};
    run.debugging.?.setBreakpoints(SCRIPT, &.{.{ .line = 3 }}) catch {};
}

test "debugging: a breakpoint set from another thread while a loop runs is hit at its next turn" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, paused: *Paused) !void {
            try testing.expectEqual(debugging_mod.Reason.breakpoint, run.debugging.?.reason);
            try test_pause.expectValue(paused, 0, "going = false", "false");
            try run.debugging.?.setBreakpoints(SCRIPT, &.{});
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    const thread = try std.Thread.spawn(.{}, setLater, .{&run});
    defer thread.join();
    try testing.expectEqual(.ok, try run.run("going = true\nwhile going\n  a = 1\nend"));
    try testing.expectEqual(@as(usize, 1), run.pauses);
}

fn pauseLater(run: *PausingRun) void {
    testing.io.sleep(MEANWHILE, .awake) catch {};
    run.vm.attention.pause();
}

test "debugging: a pause stops an endless loop with an empty body, with no time limit" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, _: *Paused) !void {
            try testing.expectEqual(debugging_mod.Reason.pause, run.debugging.?.reason);
            run.vm.attention.endRun();
        }
    }.look);
    defer run.deinit();
    _ = run.debug();
    const thread = try std.Thread.spawn(.{}, pauseLater, .{&run});
    defer thread.join();
    try testing.expectEqual(.runtime_error, try run.run("while true\nend"));
    try testing.expectEqual(@as(usize, 1), run.pauses);
}

test "debugging: a debugger call stops like a breakpoint, and is stepped from" {
    try expectPauses(.{ .source = "a = 1\ndebugger\nb = 2\nc = 3", .actions = &.{ OVER, OVER } }, "debugger_call 2 script\nstep 3 script\nstep 4 script\n");
}

test "debugging: a pause says which breakpoint it is at, and no other pause names one" {
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, _: *Paused) !void {
            const debugging = &run.debugging.?;
            // Moved to line 3 from the empty one, and told by its own id there
            try testing.expectEqual(if (run.pauses == 1) @as(?u32, 7) else null, debugging.hit);
            debugging.goOn(&run.vm, if (run.pauses == 1) .step_over else .run, .line);
        }
    }.look);
    defer run.deinit();
    try run.debug().setBreakpoints(SCRIPT, &.{ .{ .line = 9, .id = 6 }, .{ .line = 2, .id = 7 } });
    try testing.expectEqual(.ok, try run.run("a = 1\n\nb = 2\nc = 3"));
    try testing.expectEqual(@as(usize, 2), run.pauses);

    const placed = try run.debugging.?.breakpointsOf(testing.allocator, SCRIPT);
    defer testing.allocator.free(placed);
    try testing.expectEqual(null, placed[0].place);
    try testing.expectEqual(debugging_mod.Place{ .line = 3, .column = 1 }, placed[1].place.?);
}

test "debugging: a pause asked for while a built-in runs that then raises is the one at its error" {
    const State = struct {
        fn note(run: *PausingRun, _: *Paused) anyerror!void {
            try testing.expectEqual(.raised, run.debugging.?.reason);
        }
        fn asksAndFails(vm: *VM, _: chunk.OpCode, _: value.Value, _: value.Value) anyerror!value.Value {
            vm.attention.pause();
            return vm.fail(.TypeError, "no", .{});
        }
    };
    var run: PausingRun = try .init(State.note);
    defer run.deinit();
    run.debug().stop_on_raised.store(true, .release);
    run.vm.host.binary_handler = State.asksAndFails;
    try testing.expectEqual(.ok, try run.run("begin\n  cube(1) + 1\nrescue => e\n  a = 1\n  b = 2\nend\nb"));
    try testing.expectEqual(@as(usize, 1), run.pauses);
}

test "debugging: a class body's lines and an ensure body's are stopped at, each once" {
    const body = "class A\n  w = 1\n  [1].each { |x| w += x }\n  N = w\nend\nr = A::N";
    try expectPauses(.{ .source = body, .breakpoints = &.{ .{ SCRIPT, .{ .line = 2 } }, .{ SCRIPT, .{ .line = 4 } } } }, "breakpoint 2 script\nbreakpoint 4 script\n");
    try expectPauses(.{ .source = body, .pause_first = true, .actions = &.{ OVER, OVER, OVER, OVER } }, "pause 1 script\nstep 2 script\nstep 3 script\nstep 4 script\nstep 6 script\n");
    // Compiled once for each way out of the begin, a line of it is one place
    const ensured = "def f(n)\n  begin\n    return 1 if n > 0\n    n\n  ensure\n    a = 2\n  end\nend\nr = [f(1), f(0)]";
    var run = try PausingRun.init(struct {
        fn look(run: *PausingRun, _: *Paused) !void {
            const places = try run.debugging.?.placesBetween(testing.allocator, SCRIPT, 1, 9);
            defer testing.allocator.free(places);
            try testing.expect(places.len > 4);
            for (places[0 .. places.len - 1], places[1..]) |place, next| {
                try testing.expect(place.line < next.line or (place.line == next.line and place.column < next.column));
            }
        }
    }.look);
    defer run.deinit();
    try run.debug().setBreakpoints(SCRIPT, &.{.{ .line = 6 }});
    try testing.expectEqual(.ok, try run.run(ensured));
    try testing.expectEqual(@as(usize, 2), run.pauses);
}

test "debugging: a step in stops on the same line of another function, or of a deeper call of this one" {
    try expectPauses(.{ .source = "def f(n)\n  n > 0 ? f(n - 1) : 0\nend\nr = f(2)", .breakpoints = &.{.{ SCRIPT, .{ .line = 4 } }}, .actions = &.{ IN, IN, IN } }, "breakpoint 4 script\nstep 2 f\nstep 2 f\nstep 2 f\n");
    try expectPauses(.{ .source = "def f() 1 end; def g() 2 end\nr = [f(), g()]", .breakpoints = &.{.{ SCRIPT, .{ .line = 2 } }}, .actions = &.{ IN, IN } }, "breakpoint 2 script\nstep 1 f\nstep 1 g\n");
}
