//! Comparable, Ruby's module: a class that defines `<=>` and includes it gets `<`, `<=`,
//! `>`, `>=`, `between?` and `clamp`, each by what `<=>` gives (VM.compareByMethod). The
//! operators reach these through the VM (VM.instanceComparison); `==` stays identity, or a
//! Data record's members, as Map keys and `include?` compare.

const std = @import("std");
const value = @import("../../core/value.zig");
const VM = @import("../../vm/vm.zig").VM;
const common = @import("common.zig");

/// The sign of `a <=> b`; a comparison `<=>` refuses (nil) is an ArgumentError, as in Ruby.
fn order(vm: *VM, a: value.Value, b: value.Value) !f64 {
    const o = try vm.compareByMethod(a, b) orelse {
        if (a.isInstance() and vm.findMethod(a.asInstance().class, try vm.staticString("<=>")) == null) {
            return vm.fail(.NoMethodError, "{s} includes Comparable but defines no <=>", .{vm.typeName(a)});
        }
        return vm.fail(.ArgumentError, "comparison of {s} with {s} failed", .{ vm.typeName(a), vm.typeName(b) });
    };
    return o;
}

fn less(vm: *VM, receiver: value.Value, other: value.Value) !value.Value {
    return value.Value.initBool(try order(vm, receiver, other) < 0);
}

fn lessEqual(vm: *VM, receiver: value.Value, other: value.Value) !value.Value {
    return value.Value.initBool(try order(vm, receiver, other) <= 0);
}

fn greater(vm: *VM, receiver: value.Value, other: value.Value) !value.Value {
    return value.Value.initBool(try order(vm, receiver, other) > 0);
}

fn greaterEqual(vm: *VM, receiver: value.Value, other: value.Value) !value.Value {
    return value.Value.initBool(try order(vm, receiver, other) >= 0);
}

/// between?(min, max): whether it is at least `min` and at most `max`.
fn between(vm: *VM, receiver: value.Value, min: value.Value, max: value.Value) !value.Value {
    return value.Value.initBool(try order(vm, receiver, min) >= 0 and try order(vm, receiver, max) <= 0);
}

/// clamp(min, max): `min` when it is below it, `max` when above, itself otherwise.
fn clamp(vm: *VM, receiver: value.Value, min: value.Value, max: value.Value) !value.Value {
    if (min.isInstance() and try order(vm, min, max) > 0) return vm.fail(.ArgumentError, "clamp needs its low bound first", .{});
    if (try order(vm, receiver, min) < 0) return min;
    if (try order(vm, receiver, max) > 0) return max;
    return receiver;
}

pub const methods = [_]common.MethodDef{
    .{ .name = "<", .func = common.wrapMethod(less) },
    .{ .name = "<=", .func = common.wrapMethod(lessEqual) },
    .{ .name = ">", .func = common.wrapMethod(greater) },
    .{ .name = ">=", .func = common.wrapMethod(greaterEqual) },
    .{ .name = "between?", .func = common.wrapMethod(between) },
    .{ .name = "clamp", .func = common.wrapMethod(clamp) },
};
