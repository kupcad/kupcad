const std = @import("std");
const testing = std.testing;
const interrupt = @import("interrupt.zig");
const mesh = @import("engines/manifold/driver.zig").driver;
const exact = @import("engines/brep/driver.zig").driver;
const EngineConfig = @import("../core/engine_config.zig").EngineConfig;

const CANCELLED = "the operation was cancelled";
const BREP: EngineConfig = .{ .engine = .brep_native };

test "Interrupt: a Manifold boolean and a Minkowski sum of a run asked to stop are cancelled, and the next run's are made" {
    const a = mesh.sphereFn(&.{}, 5, 32) orelse return error.KernelFailed;
    defer mesh.destructFn(a);
    const b = mesh.cubeFn(&.{}, 6, 6, 6, false) orelse return error.KernelFailed;
    defer mesh.destructFn(b);

    var run: interrupt.Interrupt = .{};
    defer run.deinit();
    const scope: interrupt.Scope = .enter(&run);
    defer scope.leave();

    // Not asked to stop: watched, and made as without a watch
    const made = mesh.booleanFn(a, b, .difference_op) orelse return error.KernelFailed;
    defer mesh.destructFn(made);
    try testing.expect(mesh.problemFn(made) == null);
    try testing.expect(mesh.volumeFn(made) > 0);

    run.request();
    try testing.expect(run.requested());
    const cut = mesh.booleanFn(a, b, .difference_op) orelse return error.KernelFailed;
    defer mesh.destructFn(cut);
    try testing.expectEqualStrings(CANCELLED, mesh.problemFn(cut) orelse return error.NotStopped);
    const sum = mesh.minkowskiFn(a, b) orelse return error.KernelFailed;
    defer mesh.destructFn(sum);
    try testing.expectEqualStrings(CANCELLED, mesh.problemFn(sum) orelse return error.NotStopped);
    const many = mesh.batchBooleanFn(testing.allocator, &.{ a, b, cut }, .union_op) orelse return error.KernelFailed;
    defer mesh.destructFn(many);
    try testing.expectEqualStrings(CANCELLED, mesh.problemFn(many) orelse return error.NotStopped);
    // What was made before the request stays what it was
    try testing.expect(mesh.problemFn(made) == null);

    // Manifold's context stays canceled for good: the next run gets a new one
    run.reset();
    try testing.expect(!run.requested());
    const again = mesh.booleanFn(a, b, .difference_op) orelse return error.KernelFailed;
    defer mesh.destructFn(again);
    try testing.expect(mesh.problemFn(again) == null);
    try testing.expectApproxEqAbs(mesh.volumeFn(made), mesh.volumeFn(again), 1e-9);
}

test "Interrupt: a Locus boolean of a run asked to stop makes nothing, and the next run's is made" {
    const a = exact.cubeFn(&BREP, 10, 10, 10, false) orelse return error.KernelFailed;
    defer exact.destructFn(a);
    const b = exact.cubeFn(&BREP, 10, 10, 10, true) orelse return error.KernelFailed;
    defer exact.destructFn(b);

    var run: interrupt.Interrupt = .{};
    defer run.deinit();
    const scope: interrupt.Scope = .enter(&run);
    defer scope.leave();

    run.request();
    try testing.expect(exact.booleanFn(a, b, .difference_op) == null);
    _ = exact.takeFailureFn();

    run.reset();
    const made = exact.booleanFn(a, b, .difference_op) orelse return error.KernelFailed;
    defer exact.destructFn(made);
    try testing.expectApproxEqAbs(@as(f64, 875), exact.volumeFn(made), 1e-9);
}

test "Interrupt: a scope puts back the interrupt before it, and none outside an evaluation" {
    try testing.expect(interrupt.current == null);
    var outer: interrupt.Interrupt = .{};
    var inner: interrupt.Interrupt = .{};
    const first: interrupt.Scope = .enter(&outer);
    const second: interrupt.Scope = .enter(&inner);
    try testing.expect(interrupt.current == &inner);
    second.leave();
    try testing.expect(interrupt.current == &outer);
    first.leave();
    try testing.expect(interrupt.current == null);
}
