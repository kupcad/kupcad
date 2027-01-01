//! Fuzzing the debugger: a debug run of any script taken through any steps, breakpoints,
//! pauses and filters, each variable of each frame read at each pause and expressions that
//! change nothing evaluated there, ends as the normal run does, without a crash or a leak.
//! Shapes are built but never evaluated, as in vm/fuzz_test.zig, whose corpus it starts from.
//! Expressions that change the run aren't tried: their result differs rightly, and there is
//! nothing to compare it with.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const corpus = @import("../frontend/fuzz_corpus.zig");
const program = @import("../frontend/fuzz_program.zig");
const chunk = @import("../vm/chunk.zig");
const debugging_mod = @import("../vm/debugging.zig");
const vm_mod = @import("../vm/vm.zig");
const debug_pair = @import("debug_pair.zig");
const Paused = @import("paused.zig").Paused;
const stack = @import("stack.zig");
const variables = @import("variables.zig");
const State = @import("test_pause.zig").State;

const VM = vm_mod.VM;
const Choices = program.Choices;

const RUN_INSTRUCTION_LIMIT = 20_000;
/// The pauses a run is taken through; it goes on to its end from there.
const MAX_PAUSES = 60;
/// The frames read at a pause, innermost first, and the children of each value, how deep.
const MAX_FRAMES = 4;
const MAX_CHILDREN = 6;
const MAX_DEPTH = 3;
/// The expressions evaluated at a pause.
const MAX_EVALUATIONS = 3;
/// Random lists of actions each corpus entry, and generated programs, a plain test run tries.
const PLAIN_ROUNDS = 2;
const PLAIN_PROGRAMS = 60;

/// Expressions that leave every script as it is, also where they fail or never end.
const EXPRESSIONS = [_][]const u8{
    "1 + 1",
    "self",
    "[1, 2].map { |zz| zz + 1 }.length",
    "raise 'typed'",
    "begin\n  raise 'typed'\nrescue => zz\n  zz.message\nensure\n  1\nend",
    "while true\nend",
    "zz = [1]\nzz << 2\nzz",
    "nothing_here",
    "1 +",
    "[3].each { |zz| break zz }",
};

test "fuzz: a debug run taken through any actions ends as a normal one" {
    const buf = try testing.allocator.create([corpus.MAX_INPUT_BYTES]u8);
    defer testing.allocator.destroy(buf);
    const inputs = try support.fuzzCorpus(testing.allocator, &corpus.CORPUS, buf.len);
    defer support.freeFuzzCorpus(testing.allocator, inputs);
    try testing.fuzz(buf, run, .{ .corpus = inputs });
}

fn run(buf: *[corpus.MAX_INPUT_BYTES]u8, smith: *testing.Smith) anyerror!void {
    try drive(buf[0..smith.slice(buf)], .{ .smith = smith });
}

test "fuzz: a generated program's debug run taken through any actions ends as a normal one" {
    try testing.fuzz({}, runGenerated, .{});
}

fn runGenerated(_: void, smith: *testing.Smith) anyerror!void {
    const source = try program.generate(testing.allocator, .{ .smith = smith });
    defer testing.allocator.free(source);
    try drive(source, .{ .smith = smith });
}

test "debug actions: the corpus and generated programs, taken through random actions" {
    for (0..PLAIN_ROUNDS) |seed| {
        for (corpus.CORPUS, 0..) |source, i| {
            var prng = std.Random.DefaultPrng.init(seed * corpus.CORPUS.len + i);
            try drive(source, .{ .random = prng.random() });
        }
    }
    for (0..PLAIN_PROGRAMS) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        const source = try program.generate(testing.allocator, .{ .random = prng.random() });
        defer testing.allocator.free(source);
        try drive(source, .{ .random = prng.random() });
    }
}

fn drive(source: []const u8, choices: Choices) !void {
    var actions: Actions = .{ .choices = choices };
    errdefer std.debug.print("after {d} pauses of:\n{s}\n", .{ actions.pauses, source });
    try debug_pair.expectSameDriven(source, .{ .instructions = RUN_INSTRUCTION_LIMIT, .evaluates_geometry = false }, &actions.driver);
    if (actions.failure) |err| return err;
}

const Actions = struct {
    driver: debug_pair.Driver = .{ .begin = begin, .pause = pause },
    choices: Choices,
    pauses: usize = 0,
    failure: ?anyerror = null,
    /// A step over or out going on: the frames it may end in.
    at_most: ?usize = null,

    inline fn pick(self: *Actions, n: usize) usize {
        return switch (self.choices) {
            .smith => |smith| smith.index(n),
            .random => |random| random.uintLessThan(usize, n),
        };
    }

    fn begin(driver: *debug_pair.Driver, vm: *VM) void {
        const self: *Actions = @fieldParentPtr("driver", driver);
        const debugging = vm.debugging.?;
        debugging.stop_on_uncaught.store(self.pick(2) == 0, .release);
        debugging.stop_on_raised.store(self.pick(2) == 0, .release);
        vm.attention.pause();
    }

    fn pause(driver: *debug_pair.Driver, vm: *VM) void {
        const self: *Actions = @fieldParentPtr("driver", driver);
        self.pauses += 1;
        self.act(vm) catch |err| {
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            self.failure = self.failure orelse err;
        };
    }

    fn act(self: *Actions, vm: *VM) !void {
        const debugging = vm.debugging.?;
        try self.expectStopReported(vm);
        if (self.pauses > MAX_PAUSES or self.failure != null) {
            debugging.stop_on_uncaught.store(false, .release);
            debugging.stop_on_raised.store(false, .release);
            try debugging.setBreakpoints(debugging_mod.SCRIPT, &.{});
            self.at_most = null;
            return debugging.goOn(vm, .run, .line);
        }

        const before: State = .of(vm);
        {
            var paused: Paused = .init(vm);
            defer paused.deinit();
            try readStack(&paused);
            for (0..self.pick(MAX_EVALUATIONS + 1)) |_| try self.evaluate(&paused);
            try readStack(&paused); // what was made at the pause too
        }
        try testing.expectEqual(before, State.of(vm));

        if (self.pick(4) == 0) try self.changeBreakpoints(debugging);
        if (self.pick(8) == 0) vm.attention.pause();
        const granularity: debugging_mod.Granularity = if (self.pick(2) == 0) .line else .statement;
        const how = ([_]debugging_mod.Resume{ .step_in, .step_over, .step_out, .run })[self.pick(4)];
        self.at_most = switch (how) {
            .run, .step_in => null,
            .step_over => before.frames,
            .step_out => before.frames - 1,
        };
        debugging.goOn(vm, how, granularity);
    }

    /// The run is at a stop of its code's table, no deeper than its step may end.
    fn expectStopReported(self: *Actions, vm: *VM) !void {
        const reason = vm.debugging.?.reason;
        if (reason == .step) if (self.at_most) |most| try testing.expect(vm.frames.items.len <= most);
        switch (reason) {
            .raised, .debugger_call => return,
            .breakpoint, .step, .pause => {},
        }
        const frame = &vm.frames.items[vm.frames.items.len - 1];
        const code = vm_mod.chunkOf(frame).?;
        const at = code.instructionBefore(frame.ip) orelse return error.NoStop;
        try testing.expectEqual(chunk.OpCode.op_stop, @as(chunk.OpCode, @fromBackingInt(code.code.items[at])));
        const index = std.mem.readInt(u32, code.code.items[at + 1 ..][0..chunk.STOP_OPERAND_SIZE], .big);
        try testing.expect(index < code.debug.?.table.stops.items.len);
    }

    fn evaluate(self: *Actions, paused: *Paused) !void {
        const frames = paused.vm.frames.items.len;
        const frame = frames - 1 - self.pick(@min(frames, MAX_FRAMES));
        const names = stack.localNames(&paused.vm.frames.items[frame]);
        const which = self.pick(EXPRESSIONS.len + names.len);
        // A variable's name alone reads it
        const source = if (which < EXPRESSIONS.len) EXPRESSIONS[which] else names[which - EXPRESSIONS.len];
        const kept = paused.names.items.len;
        const result = try paused.evaluate(frame, source, null);
        defer result.deinit(testing.allocator);
        switch (result) {
            .value => |slot| _ = paused.kept(slot).?,
            .failed => try testing.expectEqual(kept, paused.names.items.len),
        }
        _ = try variables.named(paused, testing.allocator, frame, source);
    }

    fn changeBreakpoints(self: *Actions, debugging: *debugging_mod.Debugging) !void {
        const places = try debugging.placesBetween(testing.allocator, debugging_mod.SCRIPT, 0, std.math.maxInt(u32));
        defer testing.allocator.free(places);
        var wanted: [3]debugging_mod.Wanted = undefined;
        const count = if (places.len == 0) 0 else self.pick(wanted.len + 1);
        for (wanted[0..count]) |*breakpoint| {
            const place = places[self.pick(places.len)];
            breakpoint.* = .{ .line = place.line, .column = if (self.pick(2) == 0) null else place.column };
        }
        try debugging.setBreakpoints(debugging_mod.SCRIPT, wanted[0..count]);
    }
};

/// Lists the stack, and reads and writes out the variables of its innermost frames.
fn readStack(paused: *const Paused) !void {
    for (0..stack.depth(paused.vm)) |from_top| _ = stack.frameAt(paused.vm, from_top).?;
    for (0..@min(stack.depth(paused.vm), MAX_FRAMES)) |from_top| {
        const frame = stack.depth(paused.vm) - 1 - from_top;
        for (std.enums.values(variables.Scope)) |scope| try readChildren(paused, .{ .scope = scope, .frame = frame });
    }
}

fn readChildren(paused: *const Paused, place: variables.Place) !void {
    const page = try variables.page(paused, testing.allocator, place, 0, MAX_CHILDREN) orelse return error.PlaceNotFound;
    defer page.deinit(testing.allocator);
    try testing.expect(page.total >= page.children.len);
    var buf: [256]u8 = undefined;
    var nowhere: std.Io.Writer.Discarding = .init(&buf);
    var steps: [MAX_DEPTH]u32 = undefined;
    @memcpy(steps[0..place.steps.len], place.steps);
    for (page.children) |child| {
        try child.name.write(&nowhere.writer);
        const held = switch (child.content) {
            .value => |held| held,
            .lazy => continue,
        };
        try variables.writeShown(held, &nowhere.writer);
        if (place.steps.len == MAX_DEPTH) continue;
        steps[place.steps.len] = child.at;
        try readChildren(paused, .{ .scope = place.scope, .frame = place.frame, .steps = steps[0 .. place.steps.len + 1] });
    }
}
