const std = @import("std");
const testing = std.testing;
const RunWatch = @import("run_watch.zig").RunWatch;
const Interrupt = @import("../kernel/interrupt.zig").Interrupt;

/// Longer than any wait here should take, on a machine however busy.
const PATIENCE: std.Io.Duration = .fromMilliseconds(10_000);
/// Several of the watch's polls: time enough for it to have asked, had it meant to.
const SEVERAL_POLLS: std.Io.Duration = .fromMilliseconds(150);
const STEP: std.Io.Duration = .fromMilliseconds(2);

fn now() std.Io.Timestamp {
    return std.Io.Clock.now(.awake, testing.io);
}

/// Waits for `flag`, as long as PATIENCE; whether it was set.
fn waitFor(flag: *const std.atomic.Value(bool)) !bool {
    const until = now().addDuration(PATIENCE);
    while (!flag.load(.acquire)) {
        if (now().compare(.gt, until)) return false;
        try testing.io.sleep(STEP, .awake);
    }
    return true;
}

var overran: std.atomic.Value(bool) = .init(false);

fn noteOverrun(_: ?*anyopaque) void {
    overran.store(true, .release);
}

test "RunWatch: asks an evaluation past its deadline to stop, and one in time is left alone" {
    var interrupt: Interrupt = .{};
    defer interrupt.deinit();
    var cancel: std.atomic.Value(bool) = .init(false);
    var watch: RunWatch = .{};
    defer watch.deinit(testing.io);

    watch.enter(testing.io, &interrupt, &cancel, now().addDuration(PATIENCE));
    try testing.io.sleep(SEVERAL_POLLS, .awake);
    try testing.expect(!interrupt.requested());
    watch.leave(testing.io);

    watch.enter(testing.io, &interrupt, &cancel, now());
    defer watch.leave(testing.io);
    try testing.expect(try waitFor(&interrupt.stop));
}

test "RunWatch: asks an evaluation to stop when its run is canceled" {
    var interrupt: Interrupt = .{};
    defer interrupt.deinit();
    var cancel: std.atomic.Value(bool) = .init(false);
    var watch: RunWatch = .{};
    defer watch.deinit(testing.io);

    watch.enter(testing.io, &interrupt, &cancel, now().addDuration(PATIENCE));
    defer watch.leave(testing.io);
    cancel.store(true, .release);
    try testing.expect(try waitFor(&interrupt.stop));
}

test "RunWatch: nothing is asked of a run between its evaluations" {
    var interrupt: Interrupt = .{};
    defer interrupt.deinit();
    var cancel: std.atomic.Value(bool) = .init(false);
    var watch: RunWatch = .{};
    defer watch.deinit(testing.io);

    watch.enter(testing.io, &interrupt, &cancel, now().addDuration(.fromMilliseconds(50)));
    watch.leave(testing.io);
    // Past the deadline, no evaluation in flight: the VM's own checks end the run
    try testing.io.sleep(SEVERAL_POLLS, .awake);
    try testing.expect(!interrupt.requested());
}

test "RunWatch: an evaluation still going a grace after it was asked to stop is the host's to end" {
    var interrupt: Interrupt = .{};
    defer interrupt.deinit();
    var cancel: std.atomic.Value(bool) = .init(false);
    var watch: RunWatch = .{ .overrun = .{ .grace = SEVERAL_POLLS, .call = noteOverrun } };
    defer watch.deinit(testing.io);
    overran.store(false, .release);

    // One that stops when asked: the host isn't called
    watch.enter(testing.io, &interrupt, &cancel, now());
    try testing.expect(try waitFor(&interrupt.stop));
    watch.leave(testing.io);
    try testing.io.sleep(.fromMilliseconds(3 * 150), .awake);
    try testing.expect(!overran.load(.acquire));

    // One that doesn't
    watch.enter(testing.io, &interrupt, &cancel, now());
    defer watch.leave(testing.io);
    try testing.expect(try waitFor(&overran));
}

test "RunWatch: ends itself when idle and starts again for the next evaluation" {
    var interrupt: Interrupt = .{};
    defer interrupt.deinit();
    var cancel: std.atomic.Value(bool) = .init(false);
    var watch: RunWatch = .{};
    defer watch.deinit(testing.io);

    watch.enter(testing.io, &interrupt, &cancel, now().addDuration(PATIENCE));
    watch.leave(testing.io);
    const until = now().addDuration(PATIENCE);
    while (true) {
        watch.mutex.lockUncancelable(testing.io);
        const alive = watch.alive;
        watch.mutex.unlock(testing.io);
        if (!alive) break;
        try testing.expect(now().compare(.lt, until));
        try testing.io.sleep(.fromMilliseconds(50), .awake);
    }

    watch.enter(testing.io, &interrupt, &cancel, now());
    defer watch.leave(testing.io);
    try testing.expect(try waitFor(&interrupt.stop));
}
