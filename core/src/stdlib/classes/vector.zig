//! Vector: a point or a direction of two or three numbers, never changed once made, with
//! the arithmetic a model's positions need (`dot`, `cross`, `length`, `normalize`,
//! `angle_to`, ...), and its dispatch table, `methods`. Its operators (`+`, `-`, `*`, `/`)
//! are `binary`, which the stdlib's operator handler calls (manifest.zig); `-v` and `v[i]`
//! are the VM's. A built-in that takes a point or a direction as `[x, y, z]` takes a Vector
//! too (arguments.zig's parseNumberArray, vec3From).

const std = @import("std");
const value = @import("../../core/value.zig");
const chunk = @import("../../vm/chunk.zig");
const VM = @import("../../vm/vm.zig").VM;
const Text = @import("../../vm/text.zig").Text;
const vec3 = @import("../../core/vec3.zig");
const common = @import("common.zig");
const arguments = @import("../arguments.zig");
const Point = arguments.Point;

/// `close?`'s tolerance when none is given: Math.close?'s.
const DEFAULT_TOLERANCE = 1e-9;

/// A Vector of `c`'s first `size` numbers, each of which must be finite: `method` raises a
/// RangeError for one that overflowed, as a number's arithmetic does.
pub fn make(vm: *VM, c: [3]f64, size: u8, method: []const u8) !value.Value {
    for (c[0..size]) |n| {
        if (!std.math.isFinite(n)) return arguments.overflowed(vm, method);
    }
    return value.Value.initObj(&(try vm.gc.allocateVector(vm, c, size)).obj);
}

fn pointOf(v: *const value.ObjVector) Point {
    return .{ .c = v.c, .size = v.size };
}

/// Vector.new(x, y), Vector.new(x, y, z), Vector.new([x, y, z]) or Vector.new(vector)
pub fn vectorNew(vm: *VM, class: value.Value, args: []const value.Value) !value.Value {
    _ = class;
    if (args.len == 1 and !args[0].isNumber()) {
        const p = try arguments.requirePoint(vm, args[0], "Vector.new", "the vector");
        return make(vm, p.c, p.size, "Vector.new");
    }
    if (args.len < 2 or args.len > 3) {
        return vm.fail(.ArgumentError, "Vector.new takes two or three numbers (x, y, z), or an Array of them, got {d} {s}", .{ args.len, if (args.len == 1) "argument" else "arguments" });
    }
    var c: [3]f64 = @splat(0);
    for (args, 0..) |arg, i| c[i] = try arguments.requireNumber(vm, arg, "Vector.new", arguments.VEC3_NAMES[i]);
    return make(vm, c, @intCast(args.len), "Vector.new");
}

/// Vector#x, #y, #z: a number of it; z is 0 for one of two numbers.
fn component(comptime axis: usize) value.NativeFn {
    return common.wrapMethod(struct {
        fn call(vm: *VM, v: *value.ObjVector) !value.Value {
            _ = vm;
            return value.Value.initNumber(v.c[axis]);
        }
    }.call);
}

/// Vector#size -> 2 or 3
fn vectorSize(vm: *VM, v: *value.ObjVector) !value.Value {
    _ = vm;
    return value.Value.initNumber(@floatFromInt(v.size));
}

/// Vector#to_a -> its numbers, an Array of two or three
fn vectorToA(vm: *VM, v: *value.ObjVector) !value.Value {
    const arr = try vm.gc.allocateArray(vm);
    vm.push(value.Value.initObj(&arr.obj));
    defer _ = vm.pop();
    try arr.items.ensureTotalCapacity(vm.gc.trackingAllocator(), v.size);
    for (v.components()) |n| arr.items.appendAssumeCapacity(value.Value.initNumber(n));
    return value.Value.initObj(&arr.obj);
}

/// Vector#dot(other) -> the dot product, a Number
fn vectorDot(vm: *VM, v: *value.ObjVector, other: value.Value) !value.Value {
    const o = try arguments.requirePoint(vm, other, "Vector#dot", "the other vector");
    return arguments.measured(vm, vec3.dot(v.c, o.c), "Vector#dot");
}

/// Vector#cross(other) -> the cross product: a Vector at right angles to both, for two of
/// three numbers; for two in the XY plane, the Number its z would be (the area of their
/// parallelogram, positive when `other` is counter-clockwise from this one).
fn vectorCross(vm: *VM, v: *value.ObjVector, other: value.Value) !value.Value {
    const o = try arguments.requirePoint(vm, other, "Vector#cross", "the other vector");
    const product = vec3.cross(v.c, o.c);
    if (v.size == 2 and o.size == 2) return arguments.measured(vm, product[2], "Vector#cross");
    return make(vm, .{ product[0] + 0.0, product[1] + 0.0, product[2] + 0.0 }, 3, "Vector#cross");
}

fn lengthOf(c: [3]f64) f64 {
    // hypot, so a long vector's squares don't overflow
    return std.math.hypot(std.math.hypot(c[0], c[1]), c[2]);
}

/// Vector#length -> how long it is
fn vectorLength(vm: *VM, v: *value.ObjVector) !value.Value {
    return arguments.measured(vm, lengthOf(v.c), "Vector#length");
}

/// Vector#normalize -> the Vector of length 1 the same way; a ValueError for one of no
/// length, which points nowhere.
fn vectorNormalize(vm: *VM, v: *value.ObjVector) !value.Value {
    const len = lengthOf(v.c);
    if (!(len >= std.math.floatMin(f64))) return vm.fail(.ValueError, "Vector#normalize: a vector of no length has no direction", .{});
    return make(vm, .{ v.c[0] / len, v.c[1] / len, v.c[2] / len }, v.size, "Vector#normalize");
}

/// Vector#distance_to(other) -> how far the two points are apart
fn vectorDistanceTo(vm: *VM, v: *value.ObjVector, other: value.Value) !value.Value {
    const o = try arguments.requirePoint(vm, other, "Vector#distance_to", "the other point");
    return arguments.measured(vm, lengthOf(vec3.sub(v.c, o.c)), "Vector#distance_to");
}

/// Vector#angle_to(other) -> the angle between the two directions, in degrees, 0 to 180
fn vectorAngleTo(vm: *VM, v: *value.ObjVector, other: value.Value) !value.Value {
    const o = try arguments.requirePoint(vm, other, "Vector#angle_to", "the other vector");
    if (!(lengthOf(v.c) >= std.math.floatMin(f64)) or !(lengthOf(o.c) >= std.math.floatMin(f64))) {
        return vm.fail(.ValueError, "Vector#angle_to: a vector of no length has no direction", .{});
    }
    // atan2 of the cross product's length and the dot product: exact near 0° and 180°,
    // where the arc cosine of a rounded dot product isn't
    const degrees = std.math.radiansToDegrees(std.math.atan2(lengthOf(vec3.cross(v.c, o.c)), vec3.dot(v.c, o.c)));
    return arguments.measured(vm, degrees, "Vector#angle_to");
}

/// Vector#lerp(other, t) -> the point `t` of the way to `other`: this one at 0, `other` at
/// 1, past either beyond them.
fn vectorLerp(vm: *VM, v: *value.ObjVector, other: value.Value, t: f64) !value.Value {
    const o = try arguments.requirePoint(vm, other, "Vector#lerp", "the other point");
    try arguments.requireFinite(vm, t, "Vector#lerp", "t");
    var c: [3]f64 = undefined;
    for (&c, v.c, o.c) |*out, a, b| out.* = a + (b - a) * t;
    return make(vm, c, @max(v.size, o.size), "Vector#lerp");
}

/// Vector#close?(other, tolerance = 1e-9) -> whether the two are within `tolerance` of each
/// other, for comparing positions, which arithmetic rarely makes exactly equal.
fn vectorClose(vm: *VM, v: *value.ObjVector, other: value.Value, tolerance: ?f64) !value.Value {
    const o = try arguments.requirePoint(vm, other, "Vector#close?", "the other vector");
    const tol = tolerance orelse DEFAULT_TOLERANCE;
    if (!(tol >= 0)) return vm.fail(.ValueError, "Vector#close? tolerance must be zero or more, got {f}", .{value.fmtNumber(tol)});
    return value.Value.initBool(lengthOf(vec3.sub(v.c, o.c)) <= tol);
}

/// Vector#zero? -> whether every number of it is 0
fn vectorZero(vm: *VM, v: *value.ObjVector) !value.Value {
    _ = vm;
    return value.Value.initBool(v.c[0] == 0 and v.c[1] == 0 and v.c[2] == 0);
}

/// Vector#to_s -> `Vector(1, 2, 3)`, as `inspect` shows it
fn vectorToS(vm: *VM, v: *value.ObjVector) !value.Value {
    var out: Text = .init(vm);
    defer out.deinit();
    try out.stringify(value.Value.initObj(&v.obj), true);
    return out.toString();
}

/// `a op b` where one is a Vector: the sum or difference of two (the other may be an Array
/// of numbers), or one scaled (`v * 2`, `2 * v`, `v / 2`). error.UnsupportedOperands for
/// anything else, which the VM tells as the operator's TypeError.
pub fn binary(vm: *VM, op: chunk.OpCode, a: value.Value, b: value.Value) !value.Value {
    switch (op) {
        .op_add, .op_subtract => {
            if (!isPoint(a) or !isPoint(b)) return error.UnsupportedOperands;
            const method = if (op == .op_add) "Vector#+" else "Vector#-";
            const x = try arguments.requirePoint(vm, a, method, "the left side");
            const y = try arguments.requirePoint(vm, b, method, "the right side");
            const c = if (op == .op_add) vec3.add(x.c, y.c) else vec3.sub(x.c, y.c);
            return make(vm, c, @max(x.size, y.size), method);
        },
        .op_multiply => {
            const v, const factor = if (a.isVector() and b.isNumber()) .{ a.asVector(), b.asNumber() } else if (a.isNumber() and b.isVector()) .{ b.asVector(), a.asNumber() } else return error.UnsupportedOperands;
            return make(vm, vec3.scale(v.c, factor), v.size, "Vector#*");
        },
        .op_divide => {
            if (!a.isVector() or !b.isNumber()) return error.UnsupportedOperands;
            if (b.asNumber() == 0) return vm.fail(.ZeroDivisionError, "Division by zero.", .{});
            const v = a.asVector();
            return make(vm, .{ v.c[0] / b.asNumber(), v.c[1] / b.asNumber(), v.c[2] / b.asNumber() }, v.size, "Vector#/");
        },
        else => return error.UnsupportedOperands,
    }
}

/// A Vector, or the Array a sum takes for one.
fn isPoint(val: value.Value) bool {
    return val.isVector() or val.isArray();
}

/// The class's constants: the axes and the origin, each of three numbers.
pub const CONSTANTS = [_]struct { name: []const u8, c: [3]f64 }{
    .{ .name = "X", .c = .{ 1, 0, 0 } },
    .{ .name = "Y", .c = .{ 0, 1, 0 } },
    .{ .name = "Z", .c = .{ 0, 0, 1 } },
    .{ .name = "ZERO", .c = .{ 0, 0, 0 } },
};

/// Vector class method dispatch table
pub const methods = [_]common.MethodDef{
    .{ .name = "x", .func = component(0) },
    .{ .name = "y", .func = component(1) },
    .{ .name = "z", .func = component(2) },
    .{ .name = "size", .func = common.wrapMethod(vectorSize) },
    .{ .name = "to_a", .func = common.wrapMethod(vectorToA) },
    .{ .name = "dot", .func = common.wrapMethod(vectorDot) },
    .{ .name = "cross", .func = common.wrapMethod(vectorCross) },
    .{ .name = "length", .func = common.wrapMethod(vectorLength) },
    .{ .name = "normalize", .func = common.wrapMethod(vectorNormalize) },
    .{ .name = "distance_to", .func = common.wrapMethod(vectorDistanceTo) },
    .{ .name = "angle_to", .func = common.wrapMethod(vectorAngleTo) },
    .{ .name = "lerp", .func = common.wrapMethod(vectorLerp) },
    .{ .name = "close?", .func = common.wrapMethod(vectorClose) },
    .{ .name = "zero?", .func = common.wrapMethod(vectorZero) },
    .{ .name = "to_s", .func = common.wrapMethod(vectorToS) },
};
