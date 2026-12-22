//! The Range class's methods (`each`, `map`, `to_a`, `step`, `include?` and the rest), as a
//! `methods` table of `common.MethodDef`; iteration itself is in iteration.zig.

const std = @import("std");
const value = @import("../../core/value.zig");
const VM = @import("../../vm/vm.zig").VM;
const common = @import("common.zig");
const iteration = @import("iteration.zig");
const arguments = @import("../arguments.zig");
const array_mod = @import("array.zig");

fn spanOf(r: *value.ObjRange) iteration.Span {
    return .{ .start = r.start, .end = r.end, .step = r.step, .is_exclusive = r.is_exclusive };
}

/// Range#each { |i| ... }
pub fn rangeEach(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    const b = try arguments.requireBlock(vm, block, "Range#each");
    return iteration.each(vm, spanOf(r), value.Value.initObj(&r.obj), b, "Range#each");
}

/// Range#map { |i| ... }
pub fn rangeMap(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    const b = try arguments.requireBlock(vm, block, "Range#map");
    return iteration.collect(vm, spanOf(r), b, "Range#map");
}

/// Range#to_a
pub fn rangeToA(vm: *VM, r: *value.ObjRange) !value.Value {
    return iteration.collect(vm, spanOf(r), null, "Range#to_a");
}

/// Range#filter { |i| ... } (also #select): the values the block is truthy for, as an
/// Array; Array#filter over the Range's values.
pub fn rangeFilter(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    return keepWhere(vm, r, block, true, "Range#filter");
}

/// Range#reject { |i| ... }: the values the block is false or nil for.
pub fn rangeReject(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    return keepWhere(vm, r, block, false, "Range#reject");
}

fn keepWhere(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure, truthy: bool, method: []const u8) !value.Value {
    const b = try arguments.requireBlock(vm, block, method);
    const all = try rangeToA(vm, r);
    vm.push(all); // rooted while the block runs
    defer _ = vm.pop();
    return if (truthy) array_mod.arrayFilter(vm, all.asArray(), b) else array_mod.arrayReject(vm, all.asArray(), b);
}

/// Range#size / #length
pub fn rangeSize(vm: *VM, r: *value.ObjRange) !value.Value {
    // Pure arithmetic: no iteration, so no cap.
    return value.Value.initNumber(try iteration.validatedCount(vm, spanOf(r), "Range#size"));
}

/// Range#count / count { |i| ... }: its size, or how many of its values make the block
/// truthy (the block was ignored: the size).
pub fn rangeCount(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    const b = block orelse return rangeSize(vm, r);
    return iteration.countWhere(vm, spanOf(r), b, "Range#count");
}

/// Range#include?(x) / #cover?(x): whether x lies between its ends (ObjRange.covers), as
/// `case`/`when` matches it.
pub fn rangeInclude(vm: *VM, r: *value.ObjRange, x: value.Value) !value.Value {
    _ = vm;
    return value.Value.initBool(x.isNumber() and r.covers(x.asNumber()));
}

/// Range#first
pub fn rangeFirst(vm: *VM, r: *value.ObjRange) !value.Value {
    _ = vm;
    return value.Value.initNumber(r.start);
}

/// Range#last: the raw end, as in Ruby, even for an exclusive range.
pub fn rangeLast(vm: *VM, r: *value.ObjRange) !value.Value {
    _ = vm;
    return value.Value.initNumber(r.end);
}

/// Range#step(n): a new range with the same bounds and step `n`.
pub fn rangeStep(vm: *VM, r: *value.ObjRange, step: f64) !value.Value {
    if (!std.math.isFinite(step) or step == 0) {
        return vm.fail(.ValueError, "Range#step requires a finite, non-zero step, got {f}", .{value.fmtNumber(step)});
    }
    const out = try vm.gc.allocateRange(vm, r.start, r.end, step, r.is_exclusive);
    return value.Value.initObj(&out.obj);
}

/// Range#exclusive?
pub fn rangeExclusive(vm: *VM, r: *value.ObjRange) !value.Value {
    _ = vm;
    return value.Value.initBool(r.is_exclusive);
}

/// Range#to_s: same text as `puts` prints.
pub fn rangeToS(vm: *VM, r: *value.ObjRange) !value.Value {
    var buf: [128]u8 = undefined;
    const str = try std.mem.print(&buf, "{f}{s}{f}", .{ value.fmtNumber(r.start), if (r.is_exclusive) "..." else "..", value.fmtNumber(r.end) });
    return try vm.allocateString(str);
}

/// The Range's values as an Array (rooted by the caller), for the methods that are Array's
/// over them; capped as to_a is.
fn valuesOf(vm: *VM, r: *value.ObjRange, comptime method: []const u8) !value.Value {
    return iteration.collect(vm, spanOf(r), null, "Range#" ++ method);
}

/// Range#sum / sum { |i| ... }: its values added up, or what the block gives each. Without
/// a block it is worked out, not walked, so a range of any size sums at once.
pub fn rangeSum(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    if (block) |b| {
        const all = try valuesOf(vm, r, "sum");
        vm.push(all);
        defer _ = vm.pop();
        return array_mod.arraySum(vm, all.asArray(), b);
    }
    const span = spanOf(r);
    const n = try iteration.validatedCount(vm, span, "Range#sum");
    if (n == 0) return value.Value.initNumber(0);
    // n terms from the first, `step` apart
    const total = n * span.start + span.step * n * (n - 1) / 2;
    if (!std.math.isFinite(total)) return vm.fail(.RangeError, "Range#sum: the total is beyond the largest number (1.8e308)", .{});
    return value.Value.initNumber(total);
}

/// Range#min / Range#max: its least or greatest value, nil when it has none.
pub fn rangeMin(vm: *VM, r: *value.ObjRange) !value.Value {
    return extreme(vm, r, .min);
}

pub fn rangeMax(vm: *VM, r: *value.ObjRange) !value.Value {
    return extreme(vm, r, .max);
}

fn extreme(vm: *VM, r: *value.ObjRange, comptime which: enum { min, max }) !value.Value {
    const span = spanOf(r);
    const n = try iteration.validatedCount(vm, span, if (which == .min) "Range#min" else "Range#max");
    if (n == 0) return value.Value.initNil();
    const first = span.at(0);
    const last = span.at(@intFromFloat(n - 1));
    return value.Value.initNumber(if (which == .min) @min(first, last) else @max(first, last));
}

/// Range#each_with_index, each_slice, zip and flat_map: Array's, over its values.
pub fn rangeEachWithIndex(vm: *VM, r: *value.ObjRange, block: ?*value.ObjClosure) !value.Value {
    const all = try valuesOf(vm, r, "each_with_index");
    vm.push(all);
    defer _ = vm.pop();
    const res = try array_mod.arrayEachWithIndex(vm, all.asArray(), block);
    // As Range#each, the receiver, not the Array of its values
    return if (block != null and res.isArray() and res.asArray() == all.asArray()) value.Value.initObj(&r.obj) else res;
}

pub fn rangeEachSlice(vm: *VM, r: *value.ObjRange, n: f64, block: ?*value.ObjClosure) !value.Value {
    const all = try valuesOf(vm, r, "each_slice");
    vm.push(all);
    defer _ = vm.pop();
    const res = try array_mod.arrayEachSlice(vm, all.asArray(), n, block);
    return if (block != null and res.isArray() and res.asArray() == all.asArray()) value.Value.initObj(&r.obj) else res;
}

pub fn rangeZip(vm: *VM, r: *value.ObjRange, others: []const value.Value) !value.Value {
    const all = try valuesOf(vm, r, "zip");
    vm.push(all);
    defer _ = vm.pop();
    return array_mod.arrayZip(vm, all.asArray(), others);
}

pub fn rangeFlatMap(vm: *VM, r: *value.ObjRange, closure: *value.ObjClosure) !value.Value {
    const all = try valuesOf(vm, r, "flat_map");
    vm.push(all);
    defer _ = vm.pop();
    return array_mod.arrayFlatMap(vm, all.asArray(), closure);
}

pub const methods = [_]common.MethodDef{
    .{ .name = "each", .func = common.wrapMethod(rangeEach) },
    .{ .name = "map", .func = common.wrapMethod(rangeMap) },
    .{ .name = "to_a", .func = common.wrapMethod(rangeToA) },
    .{ .name = "filter", .func = common.wrapMethod(rangeFilter) },
    .{ .name = "select", .func = common.wrapMethod(rangeFilter) },
    .{ .name = "reject", .func = common.wrapMethod(rangeReject) },
    .{ .name = "size", .func = common.wrapMethod(rangeSize) },
    .{ .name = "length", .func = common.wrapMethod(rangeSize) },
    .{ .name = "count", .func = common.wrapMethod(rangeCount) },
    .{ .name = "include?", .func = common.wrapMethod(rangeInclude) },
    .{ .name = "cover?", .func = common.wrapMethod(rangeInclude) },
    .{ .name = "first", .func = common.wrapMethod(rangeFirst) },
    .{ .name = "last", .func = common.wrapMethod(rangeLast) },
    .{ .name = "step", .func = common.wrapMethod(rangeStep) },
    .{ .name = "exclusive?", .func = common.wrapMethod(rangeExclusive) },
    .{ .name = "to_s", .func = common.wrapMethod(rangeToS) },
    .{ .name = "sum", .func = common.wrapMethod(rangeSum) },
    .{ .name = "min", .func = common.wrapMethod(rangeMin) },
    .{ .name = "max", .func = common.wrapMethod(rangeMax) },
    .{ .name = "each_with_index", .func = common.wrapMethod(rangeEachWithIndex) },
    .{ .name = "each_slice", .func = common.wrapMethod(rangeEachSlice) },
    .{ .name = "zip", .func = common.wrapMethod(rangeZip) },
    .{ .name = "flat_map", .func = common.wrapMethod(rangeFlatMap) },
};
