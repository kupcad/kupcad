//! Transform: a 3D affine transform as a value, never changed once made (core/affine3.zig),
//! and its dispatch tables, `methods` and `class_methods`. One is built as a shape is moved,
//! with the same names and arguments (`translate`, `rotate`, `scale`, `mirror`, read by
//! methods/transforms.zig's own parsers), so `Transform.new.rotate(z: 30).translate(x: 10)`
//! moves a point where `shape.rotate(z: 30).translate(x: 10)` moves the shape;
//! `shape.transform(t)` moves a shape by one, `t.apply(point)` a point, `t * u` joins two
//! (manifest.zig's operator handler calls `binary`) and `t.inverse` undoes one.

const std = @import("std");
const value = @import("../../core/value.zig");
const chunk = @import("../../vm/chunk.zig");
const VM = @import("../../vm/vm.zig").VM;
const Text = @import("../../vm/text.zig").Text;
const affine3 = @import("../../core/affine3.zig");
const common = @import("common.zig");
const arguments = @import("../arguments.zig");
const transforms = @import("../methods/transforms.zig");
const vector = @import("vector.zig");

/// `close?`'s tolerance when none is given: Math.close?'s.
const DEFAULT_TOLERANCE = 1e-9;

/// A Transform of the matrix `m`, each entry of which must be finite: `method` raises the
/// RangeError of an overflow for one that isn't.
fn make(vm: *VM, m: affine3.Matrix, method: []const u8) !value.Value {
    for (m) |entry| {
        if (!std.math.isFinite(entry)) return arguments.overflowed(vm, method);
    }
    return value.Value.initObj(&(try vm.gc.allocateTransform(vm, m)).obj);
}

/// Transform.new -> the one that moves nothing; Transform.new(matrix) -> the one of the
/// twelve numbers `solid.transform` takes (column-major: the images of x, y and z, then the
/// translation), or of another Transform.
pub fn transformNew(vm: *VM, class: value.Value, matrix: ?value.Value) !value.Value {
    _ = class;
    const given = matrix orelse return make(vm, affine3.identity, "Transform.new");
    if (given.isTransform()) return given;
    const m = try arguments.parseNumberArray(affine3.LEN, vm, given, .{
        .method = "Transform.new",
        .name = "the matrix",
        .elem = "a matrix entry",
        .index_label = "index",
    }, affine3.LEN, 0.0);
    return make(vm, m, "Transform.new");
}

/// A step a Transform is built of, named as the method that moves a shape the same way.
const Step = enum { translate, rotate, scale, mirror };

/// The matrix of the step `step` that `args` ask for, read as the shape's method of that
/// name reads them, and refused where it refuses them (a zero scale, a mirror with no
/// normal).
fn matrixOf(vm: *VM, comptime step: Step, args: []const value.Value) !affine3.Matrix {
    switch (step) {
        .translate => return affine3.translation(try arguments.parseVec3(vm, args, 0.0, "translate")),
        .rotate => {
            const turn = try transforms.parseRotation(vm, args, false, "a Transform", "");
            const spin = affine3.rotation(turn.angles);
            // About a point: there to the origin, turned, and back
            const p = turn.about orelse return spin;
            return affine3.compose(affine3.translation(p), affine3.compose(spin, affine3.translation(.{ -p[0], -p[1], -p[2] })));
        },
        .scale => return affine3.scaling(try transforms.parseScale(vm, args, 3)),
        .mirror => {
            const normal = try arguments.parseVec3(vm, args, 0.0, "mirror");
            try arguments.requireNonZeroVector(vm, normal, "mirror", "plane normal");
            return affine3.reflection(normal);
        },
    }
}

/// Transform.translate(...), .rotate(...), .scale(...), .mirror(...): the Transform of that
/// one step.
fn classStep(comptime step: Step) value.NativeFn {
    return common.wrapMethod(struct {
        fn call(vm: *VM, class: value.Value, args: []const value.Value) !value.Value {
            _ = class;
            return make(vm, try matrixOf(vm, step, args), "Transform." ++ @tagName(step));
        }
    }.call);
}

/// Transform#translate(...), #rotate(...), #scale(...), #mirror(...): this one, then that
/// step, as a shape's chained calls move it one after another.
fn thenStep(comptime step: Step) value.NativeFn {
    return common.wrapMethod(struct {
        fn call(vm: *VM, t: *value.ObjTransform, args: []const value.Value) !value.Value {
            return make(vm, affine3.compose(try matrixOf(vm, step, args), t.m), "Transform#" ++ @tagName(step));
        }
    }.call);
}

/// Transform#apply(point) -> where it puts the point (a Vector, or an Array of numbers), a
/// Vector. A point of two numbers lies in the XY plane and stays one of two, so a Transform
/// that moves it out of that plane refuses it: give it three.
fn transformApply(vm: *VM, t: *value.ObjTransform, point: value.Value) !value.Value {
    const p = try arguments.requirePoint(vm, point, "Transform#apply", "the point");
    if (p.size == 2 and !affine3.isPlanar(t.m)) {
        return vm.fail(.ValueError, "Transform#apply: a point of two numbers lies in the XY plane, and this Transform moves it out of it; give the point as [x, y, 0]", .{});
    }
    return vector.make(vm, affine3.apply(t.m, p.c), p.size, "Transform#apply");
}

/// Transform#apply_direction(vector) -> where it points the direction: turned, scaled and
/// mirrored as a point is, but not moved (a normal, an axis).
fn transformApplyDirection(vm: *VM, t: *value.ObjTransform, direction: value.Value) !value.Value {
    const d = try arguments.requirePoint(vm, direction, "Transform#apply_direction", "the direction");
    if (d.size == 2 and !affine3.isPlanar(t.m)) {
        return vm.fail(.ValueError, "Transform#apply_direction: a direction of two numbers lies in the XY plane, and this Transform turns it out of it; give it as [x, y, 0]", .{});
    }
    return vector.make(vm, affine3.applyDirection(t.m, d.c), d.size, "Transform#apply_direction");
}

/// Transform#inverse -> the one that undoes it; a ValueError for one that flattens what it
/// moves, which nothing undoes.
fn transformInverse(vm: *VM, t: *value.ObjTransform) !value.Value {
    const inverse = affine3.inverse(t.m) orelse {
        return vm.fail(.ValueError, "Transform#inverse: this Transform flattens what it moves (determinant {f}), which nothing undoes", .{value.fmtNumber(affine3.determinant(t.m))});
    };
    return make(vm, inverse, "Transform#inverse");
}

/// Transform#determinant -> the factor it grows volumes by; negative for one that mirrors
fn transformDeterminant(vm: *VM, t: *value.ObjTransform) !value.Value {
    return arguments.measured(vm, affine3.determinant(t.m), "Transform#determinant");
}

/// Transform#translation -> where it puts the origin, a Vector
fn transformTranslation(vm: *VM, t: *value.ObjTransform) !value.Value {
    return vector.make(vm, t.m[9..12].*, 3, "Transform#translation");
}

/// Transform#to_a -> its twelve numbers, as `solid.transform` and Transform.new take them
fn transformToA(vm: *VM, t: *value.ObjTransform) !value.Value {
    const arr = try vm.gc.allocateArray(vm);
    vm.push(value.Value.initObj(&arr.obj));
    defer _ = vm.pop();
    try arr.items.ensureTotalCapacity(vm.gc.trackingAllocator(), t.m.len);
    for (t.m) |entry| arr.items.appendAssumeCapacity(value.Value.initNumber(entry));
    return value.Value.initObj(&arr.obj);
}

/// Transform#identity? -> whether it moves nothing
fn transformIdentity(vm: *VM, t: *value.ObjTransform) !value.Value {
    _ = vm;
    return value.Value.initBool(std.mem.eql(f64, &t.m, &affine3.identity));
}

/// Transform#close?(other, tolerance = 1e-9) -> whether each number of the two is within
/// `tolerance` of the other's: turns built two ways rarely come out exactly equal.
fn transformClose(vm: *VM, t: *value.ObjTransform, other: *value.ObjTransform, tolerance: ?f64) !value.Value {
    const tol = tolerance orelse DEFAULT_TOLERANCE;
    if (!(tol >= 0)) return vm.fail(.ValueError, "Transform#close? tolerance must be zero or more, got {f}", .{value.fmtNumber(tol)});
    for (t.m, other.m) |a, b| {
        if (!(@abs(a - b) <= tol)) return value.Value.initBool(false);
    }
    return value.Value.initBool(true);
}

/// Transform#to_s -> `Transform(1, 0, 0, ...)`, as `inspect` shows it
fn transformToS(vm: *VM, t: *value.ObjTransform) !value.Value {
    var out: Text = .init(vm);
    defer out.deinit();
    try out.stringify(value.Value.initObj(&t.obj), true);
    return out.toString();
}

/// `a * b` where `a` is a Transform: with another, the Transform that moves as `b` does and
/// then as `a` (`(a * b).apply(p)` is `a.apply(b.apply(p))`); with a point (a Vector, or an
/// Array of numbers), where it puts it. error.UnsupportedOperands for anything else, which
/// the VM tells as the operator's TypeError.
pub fn binary(vm: *VM, op: chunk.OpCode, a: value.Value, b: value.Value) !value.Value {
    if (op != .op_multiply or !a.isTransform()) return error.UnsupportedOperands;
    if (b.isTransform()) return make(vm, affine3.compose(a.asTransform().m, b.asTransform().m), "Transform#*");
    if (b.isVector() or b.isArray()) return transformApply(vm, a.asTransform(), b);
    return error.UnsupportedOperands;
}

/// Transform class method dispatch table
pub const methods = [_]common.MethodDef{
    .{ .name = "translate", .func = thenStep(.translate) },
    .{ .name = "rotate", .func = thenStep(.rotate) },
    .{ .name = "scale", .func = thenStep(.scale) },
    .{ .name = "mirror", .func = thenStep(.mirror) },
    .{ .name = "apply", .func = common.wrapMethod(transformApply) },
    .{ .name = "apply_direction", .func = common.wrapMethod(transformApplyDirection) },
    .{ .name = "inverse", .func = common.wrapMethod(transformInverse) },
    .{ .name = "determinant", .func = common.wrapMethod(transformDeterminant) },
    .{ .name = "translation", .func = common.wrapMethod(transformTranslation) },
    .{ .name = "to_a", .func = common.wrapMethod(transformToA) },
    .{ .name = "identity?", .func = common.wrapMethod(transformIdentity) },
    .{ .name = "close?", .func = common.wrapMethod(transformClose) },
    .{ .name = "to_s", .func = common.wrapMethod(transformToS) },
};

/// The Transform class's own methods (`Transform.rotate(z: 30)`), besides `new`.
pub const class_methods = [_]common.MethodDef{
    .{ .name = "translate", .func = classStep(.translate) },
    .{ .name = "rotate", .func = classStep(.rotate) },
    .{ .name = "scale", .func = classStep(.scale) },
    .{ .name = "mirror", .func = classStep(.mirror) },
};
