//! A run past its time limit inside one kernel operation: the operation is stopped where its
//! engine hears the run's interrupt, not waited for. Each script here takes most of a minute
//! or more left alone (measured in a release build: the Minkowski sum 35 s, the pockets
//! several minutes), so a run that ends within PATIENCE was stopped.

const std = @import("std");
const testing = std.testing;
const support = @import("../test_support.zig");
const VM = @import("vm.zig").VM;
const InterpretResult = @import("vm.zig").InterpretResult;
const registry = @import("../stdlib/registry.zig");

const LIMIT_MS = 300;
/// Far above the limit on a busy machine, far below what the operations take.
const PATIENCE: std.Io.Duration = .fromMilliseconds(12_000);

/// Two solids that aren't convex: a Minkowski sum made a face of one at a time, Manifold
/// asked between them.
const MANIFOLD_MINKOWSKI =
    \\a = sphere(3, segments: 48) - cube(3)
    \\b = sphere(1, segments: 24) - cube(1)
    \\begin
    \\  result = a.minkowski(b).volume
    \\rescue => e
    \\  rescued = e.message
    \\end
    \\after = true
;

/// 4,900 pockets cut from a plate by Locus, asked between its phases and inside them.
const LOCUS_POCKETS =
    \\CAD.config(engine: :brep)
    \\pocket = cube([3, 3, 4]).translate(1, 1, 2)
    \\begin
    \\  result = (cube([400, 400, 5]) - pocket.repeat_linear(70, x: 5).repeat_linear(70, y: 5)).volume
    \\rescue => e
    \\  rescued = e.message
    \\end
    \\after = true
;

fn expectStoppedInTime(source: []const u8) !void {
    var vm = try VM.init(testing.allocator, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);
    vm.mute_errors = true;

    const began = std.Io.Clock.now(.awake, testing.io);
    vm.setTimeLimit(LIMIT_MS);
    try testing.expectEqual(InterpretResult.runtime_error, try support.runOn(&vm, source));
    const took = began.durationTo(std.Io.Clock.now(.awake, testing.io));

    try testing.expect(took.nanoseconds < PATIENCE.nanoseconds);
    try testing.expect(std.mem.startsWith(u8, vm.last_error.?, "Time limit: the run took longer than 300 ms"));
    // The run's end, not an error of the operation's: no rescue took it, nothing ran after
    try testing.expect(vm.globals.get("rescued") == null);
    try testing.expect(vm.globals.get("after") == null);
}

test "Kernel stop: a Manifold operation past the run's time limit is stopped, and the run ends as past its limit" {
    try expectStoppedInTime(MANIFOLD_MINKOWSKI);
}

test "Kernel stop: a Locus boolean past the run's time limit is stopped, and the run ends as past its limit" {
    try expectStoppedInTime(LOCUS_POCKETS);
}

/// Ends the run of `vm` as a host does, once its kernel operation is well on its way.
fn endSoon(vm: *VM) void {
    std.Io.sleep(testing.io, .fromMilliseconds(LIMIT_MS), .awake) catch {};
    vm.attention.endRun();
    vm.interrupt.request();
}

test "Kernel stop: an operation its host ends is the run's end, not its time limit's, and no rescue takes it" {
    var vm = try VM.init(testing.allocator, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);
    vm.mute_errors = true;
    const ending = try std.Thread.spawn(.{}, endSoon, .{&vm});
    defer ending.join();
    try testing.expectEqual(InterpretResult.runtime_error, try support.runOn(&vm, MANIFOLD_MINKOWSKI));
    try testing.expect(vm.last_error == null or std.mem.find(u8, vm.last_error.?, "Time limit") == null);
    try testing.expect(vm.globals.get("rescued") == null);
    try testing.expect(vm.globals.get("after") == null);
}

test "Kernel stop: a run in time is not stopped, and the limit set again clears a stop asked before" {
    var vm = try VM.init(testing.allocator, testing.io);
    defer vm.deinit();
    try registry.registerStandardLibrary(&vm);

    vm.setTimeLimit(60_000);
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, "result = (cube(2) - sphere(1.2, segments: 32)).volume"));
    try testing.expect(!vm.interrupt.requested());
    try testing.expect(vm.globals.get("result").?.asNumber() > 0);

    vm.interrupt.request();
    vm.setTimeLimit(60_000);
    try testing.expect(!vm.interrupt.requested());
    try testing.expectEqual(InterpretResult.ok, try support.runOn(&vm, "again = (cube(2) - sphere(1.1, segments: 32)).volume"));
    try testing.expect(vm.globals.get("again").?.asNumber() > 0);
}
