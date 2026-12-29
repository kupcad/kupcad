//! The String class's methods (`methods`): `length`, case changes, `split`, `chars`,
//! `replace`, `reverse`, padding (`rjust`, `ljust`), conversions such as `to_f` and
//! `to_sym`, `strip` and substring, prefix and suffix tests. Each returns a new
//! String, as Strings are immutable values.

const std = @import("std");
const value = @import("../../core/value.zig");
const VM = @import("../../vm/vm.zig").VM;
const HandleScope = @import("../../vm/scope.zig").HandleScope;
const common = @import("common.zig");
const limits = @import("../../core/limits.zig");
const substring = @import("../../core/substring.zig");

/// What strip, lstrip and rstrip take off: spaces, tabs and line ends.
const WHITESPACE = " \t\r\n";

/// String.new(text = "") -> the text (Strings are immutable values)
pub fn stringNew(vm: *VM, class: value.Value, text: ?*value.ObjString) !value.Value {
    _ = class;
    if (text) |t| return value.Value.initObj(&t.obj);
    return vm.allocateString("");
}

/// String#length / String#size
pub fn stringLength(vm: *VM, str: *value.ObjString) !value.Value {
    _ = vm;
    return value.Value.initNumber(@floatFromInt(str.length));
}

/// String#upcase
pub fn stringUpcase(vm: *VM, str: *value.ObjString) !value.Value {
    const new_str = try vm.gc.trackingAllocator().alloc(u8, str.chars.len);
    for (str.chars, 0..) |c, i| new_str[i] = std.ascii.toUpper(c);

    return try vm.allocateStringTakeOwnership(new_str);
}

/// String#downcase
pub fn stringDowncase(vm: *VM, str: *value.ObjString) !value.Value {
    const new_str = try vm.gc.trackingAllocator().alloc(u8, str.chars.len);
    for (str.chars, 0..) |c, i| new_str[i] = std.ascii.toLower(c);

    return try vm.allocateStringTakeOwnership(new_str);
}

/// String#split(delim)
pub fn stringSplit(vm: *VM, str: *value.ObjString, delim_obj: *value.ObjString) !value.Value {
    const delim_str = delim_obj.chars;

    var scope = HandleScope.init(vm);
    defer scope.deinit();

    const arr_obj = try scope.array();

    // Into its characters, as in Ruby (an empty delimiter tripped an assertion).
    if (delim_str.len == 0) return charsInto(vm, str, arr_obj, "split");

    const finder: substring.Finder = .init(delim_str);
    var from: usize = 0;
    while (finder.next(str.chars, from)) |at| {
        try arr_obj.items.append(vm.gc.trackingAllocator(), try vm.allocateString(str.chars[from..at]));
        from = at + delim_str.len;
    }
    try arr_obj.items.append(vm.gc.trackingAllocator(), try vm.allocateString(str.chars[from..]));
    return value.Value.initObj(&arr_obj.obj);
}

/// String#chars: its characters, each a String (`split("")`).
pub fn stringChars(vm: *VM, str: *value.ObjString) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    return charsInto(vm, str, try scope.array(), "chars");
}

/// `str`'s characters appended to `arr` (rooted by the caller), which is the result; a
/// String that isn't UTF-8 is a ValueError naming `method`.
fn charsInto(vm: *VM, str: *value.ObjString, arr: *value.ObjArray, comptime method: []const u8) !value.Value {
    var chars = (try utf8View(vm, str, method)).iterator();
    while (chars.nextCodepointSlice()) |ch| {
        const ch_val = try vm.allocateString(ch);
        try arr.items.append(vm.gc.trackingAllocator(), ch_val);
    }
    return value.Value.initObj(&arr.obj);
}

fn utf8View(vm: *VM, str: *const value.ObjString, comptime method: []const u8) !std.unicode.Utf8View {
    return std.unicode.Utf8View.init(str.chars) catch vm.fail(.ValueError, method ++ ": the String isn't valid UTF-8", .{});
}

/// Where `needle` first occurs in `text` at or after the byte `from`; an empty one at `from`.
/// In time linear in both (core/substring.zig).
fn find(text: []const u8, needle: []const u8, from: usize) ?usize {
    if (needle.len == 0) return from;
    return substring.Finder.init(needle).next(text, from);
}

/// String#include?(other): whether `other` occurs in it.
pub fn stringInclude(vm: *VM, str: *value.ObjString, other: *value.ObjString) !value.Value {
    _ = vm;
    return value.Value.initBool(find(str.chars, other.chars, 0) != null);
}

/// String#reverse: its characters in the opposite order.
pub fn stringReverse(vm: *VM, str: *value.ObjString) !value.Value {
    var chars = (try utf8View(vm, str, "reverse")).iterator();
    const out = try vm.gc.trackingAllocator().alloc(u8, str.chars.len);
    errdefer vm.gc.trackingAllocator().free(out);
    var end = out.len;
    while (chars.nextCodepointSlice()) |ch| {
        end -= ch.len;
        @memcpy(out[end..][0..ch.len], ch);
    }
    return vm.allocateStringTakeOwnership(out);
}

/// String#rjust(width, pad = " "): the String `width` characters long, `pad` repeated
/// before it (cut to fit); the String itself when it is that long already.
pub fn stringRjust(vm: *VM, str: *value.ObjString, width: f64, pad: ?*value.ObjString) !value.Value {
    return justify(vm, str, width, pad, .right, "rjust");
}

/// String#ljust(width, pad = " "): the String `width` characters long, `pad` repeated
/// after it (cut to fit); the String itself when it is that long already.
pub fn stringLjust(vm: *VM, str: *value.ObjString, width: f64, pad: ?*value.ObjString) !value.Value {
    return justify(vm, str, width, pad, .left, "ljust");
}

/// String#center(width, pad = " "): the String `width` characters long, `pad` repeated on
/// both sides, the right taking the one left over; the String itself when it is that long.
pub fn stringCenter(vm: *VM, str: *value.ObjString, width: f64, pad: ?*value.ObjString) !value.Value {
    return justify(vm, str, width, pad, .center, "center");
}

fn justify(vm: *VM, str: *value.ObjString, width_num: f64, pad_obj: ?*value.ObjString, comptime side: enum { left, right, center }, comptime method: []const u8) !value.Value {
    if (!std.math.isFinite(width_num)) return vm.fail(.ArgumentError, method ++ ": the width is a finite number, got {f}", .{value.fmtNumber(width_num)});
    const pad = if (pad_obj) |p| p.chars else " ";
    if (pad.len == 0) return vm.fail(.ArgumentError, method ++ ": the padding is empty", .{});
    const pad_view = std.unicode.Utf8View.init(pad) catch return vm.fail(.ValueError, method ++ ": the padding isn't valid UTF-8", .{});
    const len = str.length;
    const width = @trunc(width_num);
    if (width <= @as(f64, @floatFromInt(len))) return value.Value.initObj(&str.obj);
    if (width - @as(f64, @floatFromInt(len)) > @as(f64, @floatFromInt(limits.MAX_STRING_PAD))) {
        return vm.fail(.RangeError, method ++ ": a width of {f} would add more than {d} characters", .{ value.fmtNumber(width_num), limits.MAX_STRING_PAD });
    }
    const missing: usize = @intFromFloat(width - @as(f64, @floatFromInt(len)));

    // Centred, the left takes half (rounded down) and the right the rest, each side's padding
    // starting at the pad's first character, as Ruby's
    const before: usize = switch (side) {
        .left => 0,
        .right => missing,
        .center => missing / 2,
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(vm.gc.trackingAllocator());
    try appendPad(vm, &out, pad_view, before);
    try out.appendSlice(vm.gc.trackingAllocator(), str.chars);
    try appendPad(vm, &out, pad_view, missing - before);
    return vm.allocateStringTakeOwnership(try out.toOwnedSlice(vm.gc.trackingAllocator()));
}

/// `count` characters of `pad` repeated, from its first, onto `out`.
fn appendPad(vm: *VM, out: *std.ArrayList(u8), pad_view: std.unicode.Utf8View, count: usize) !void {
    var pad_chars = pad_view.iterator();
    for (0..count) |_| {
        const ch = pad_chars.nextCodepointSlice() orelse blk: {
            pad_chars = pad_view.iterator();
            break :blk pad_chars.nextCodepointSlice().?;
        };
        try out.appendSlice(vm.gc.trackingAllocator(), ch);
    }
}

/// String#sub(target, replacement): the first `target` replaced (`replace` replaces every
/// one); the String itself when it has none. An empty target is found at the start.
pub fn stringSub(vm: *VM, str: *value.ObjString, target_obj: *value.ObjString, replace_obj: *value.ObjString) !value.Value {
    const at = find(str.chars, target_obj.chars, 0) orelse return value.Value.initObj(&str.obj);
    const parts = [_][]const u8{ str.chars[0..at], replace_obj.chars, str.chars[at + target_obj.chars.len ..] };
    return vm.allocateStringTakeOwnership(try std.mem.concat(vm.gc.trackingAllocator(), u8, &parts));
}

/// String#index(target, start = 0): the character position of the first `target` at or
/// after `start` (from the end when negative), nil when there is none.
pub fn stringIndex(vm: *VM, str: *value.ObjString, target_obj: *value.ObjString, start_opt: ?f64) !value.Value {
    const view = try utf8View(vm, str, "index");
    const len = str.length;
    var start_num = start_opt orelse 0;
    if (!std.math.isFinite(start_num) or @trunc(start_num) != start_num) {
        return vm.fail(.ArgumentError, "index: the start is a whole number, got {f}", .{value.fmtNumber(start_num)});
    }
    if (start_num < 0) start_num += @floatFromInt(len);
    if (start_num < 0 or start_num > @as(f64, @floatFromInt(len))) return value.Value.initNil();
    const start: usize = @intFromFloat(start_num);
    // The byte the start character begins at, then the find from there, back in characters
    var chars = view.iterator();
    for (0..start) |_| _ = chars.nextCodepointSlice();
    const from = chars.i;
    const found = find(str.chars, target_obj.chars, from) orelse return value.Value.initNil();
    const before = std.unicode.utf8CountCodepoints(str.chars[from..found]) catch unreachable;
    return value.Value.initNumber(@floatFromInt(start + before));
}

/// String#lines: its lines, without their line ends (`\n` or `\r\n`), where Ruby keeps them;
/// a last line end starts no empty line.
pub fn stringLines(vm: *VM, str: *value.ObjString) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const arr = try scope.array();
    var rest = str.chars;
    while (rest.len > 0) {
        const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
        var line = rest[0..end];
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        try arr.items.append(vm.gc.trackingAllocator(), try vm.allocateString(line));
        rest = if (end < rest.len) rest[end + 1 ..] else rest[rest.len..];
    }
    return value.Value.initObj(&arr.obj);
}

/// String#capitalize: its first letter upper case and the rest lower case (ASCII letters,
/// as upcase and downcase change).
pub fn stringCapitalize(vm: *VM, str: *value.ObjString) !value.Value {
    const new_str = try vm.gc.trackingAllocator().alloc(u8, str.chars.len);
    for (str.chars, 0..) |c, i| new_str[i] = if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c);
    return try vm.allocateStringTakeOwnership(new_str);
}

/// String#replace(target, replacement): every `target` replaced. An empty one is found before
/// each character and at the end, as in Ruby (`"abc".replace("", "-")` is "-a-b-c-"): it
/// tripped std.mem's assertion that a needle isn't empty.
pub fn stringReplace(vm: *VM, str: *value.ObjString, target_obj: *value.ObjString, replace_obj: *value.ObjString) !value.Value {
    const t_str = target_obj.chars;
    const r_str = replace_obj.chars;
    if (t_str.len == 0) return replaceEmpty(vm, str, r_str);

    const allocator = vm.gc.trackingAllocator();
    const finder: substring.Finder = .init(t_str);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var from: usize = 0;
    while (finder.next(str.chars, from)) |at| {
        try out.appendSlice(allocator, str.chars[from..at]);
        try out.appendSlice(allocator, r_str);
        from = at + t_str.len;
    }
    if (from == 0) return value.Value.initObj(&str.obj);
    try out.appendSlice(allocator, str.chars[from..]);
    return vm.allocateStringTakeOwnership(try out.toOwnedSlice(allocator));
}

/// `str` with `replacement` before each of its characters and after the last.
fn replaceEmpty(vm: *VM, str: *value.ObjString, replacement: []const u8) !value.Value {
    const allocator = vm.gc.trackingAllocator();
    var chars = (try utf8View(vm, str, "replace")).iterator();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, replacement);
    while (chars.nextCodepointSlice()) |ch| {
        try out.appendSlice(allocator, ch);
        try out.appendSlice(allocator, replacement);
    }
    return vm.allocateStringTakeOwnership(try out.toOwnedSlice(allocator));
}

/// String#to_f: the decimal number the String is (`"-2.5e3"`), nil for any other text.
pub fn stringToF(vm: *VM, str: *value.ObjString) !value.Value {
    return decimalNumber(vm, str.chars, .any, "String#to_f");
}

/// String#to_i: the whole decimal number the String is (`"42"`), nil for any other text.
pub fn stringToI(vm: *VM, str: *value.ObjString) !value.Value {
    return decimalNumber(vm, str.chars, .whole, "String#to_i");
}

/// The number `text` is, written in decimal: a sign, digits, and for `.any` a fraction and
/// an exponent too; nil for any other text, a space around it included. std's parsers took
/// more than that: "nan" and "inf" (a non-finite number a script gets only by asking,
/// Number::NAN), hex ("0x10".to_f was 16) and underscores ("1_000".to_i was 1000). A number
/// beyond the largest one is a RangeError, as arithmetic's is: it was Infinity.
fn decimalNumber(vm: *VM, text: []const u8, comptime kind: enum { whole, any }, comptime method: []const u8) !value.Value {
    var i: usize = 0;
    if (i < text.len and (text[i] == '-' or text[i] == '+')) i += 1;
    var digits = skipDigits(text, &i);
    if (kind == .any) {
        if (i < text.len and text[i] == '.') {
            i += 1;
            digits += skipDigits(text, &i);
        }
        if (digits > 0 and i < text.len and (text[i] == 'e' or text[i] == 'E')) {
            i += 1;
            if (i < text.len and (text[i] == '-' or text[i] == '+')) i += 1;
            if (skipDigits(text, &i) == 0) return value.Value.initNil();
        }
    }
    if (digits == 0 or i != text.len) return value.Value.initNil();
    const n = std.fmt.parseFloat(f64, text) catch return value.Value.initNil();
    if (std.math.isInf(n)) return vm.fail(.RangeError, method ++ ": the number is beyond the largest one ({e:.1})", .{std.math.floatMax(f64)});
    return value.Value.initNumber(n);
}

/// How many digits there are from `text[i.*]`, `i` left past them.
fn skipDigits(text: []const u8, i: *usize) usize {
    const start = i.*;
    while (i.* < text.len and std.ascii.isDigit(text[i.*])) i.* += 1;
    return i.* - start;
}

/// String#strip: the spaces, tabs and line ends taken off both ends.
pub fn stringStrip(vm: *VM, str: *value.ObjString) !value.Value {
    const trimmed = std.mem.trim(u8, str.chars, WHITESPACE);
    return try vm.allocateString(trimmed);
}

/// String#lstrip: the spaces, tabs and line ends taken off its start.
pub fn stringLstrip(vm: *VM, str: *value.ObjString) !value.Value {
    return try vm.allocateString(std.mem.trimStart(u8, str.chars, WHITESPACE));
}

/// String#rstrip: the spaces, tabs and line ends taken off its end.
pub fn stringRstrip(vm: *VM, str: *value.ObjString) !value.Value {
    return try vm.allocateString(std.mem.trimEnd(u8, str.chars, WHITESPACE));
}

/// String#start_with?(prefix)
pub fn stringStartsWith(vm: *VM, str: *value.ObjString, prefix_obj: *value.ObjString) !value.Value {
    _ = vm;
    return value.Value.initBool(std.mem.startsWith(u8, str.chars, prefix_obj.chars));
}

/// String#end_with?(suffix)
pub fn stringEndsWith(vm: *VM, str: *value.ObjString, suffix_obj: *value.ObjString) !value.Value {
    _ = vm;
    return value.Value.initBool(std.mem.endsWith(u8, str.chars, suffix_obj.chars));
}

/// String#to_sym
pub fn stringToSym(vm: *VM, str: *value.ObjString) !value.Value {
    return try vm.allocateSymbol(str.chars);
}

/// String#to_s (Identity)
pub fn stringToS(vm: *VM, str: *value.ObjString) !value.Value {
    _ = vm;
    return value.Value.initObj(&str.obj);
}

/// String class method dispatch table
pub const methods = [_]common.MethodDef{
    .{ .name = "length", .func = common.wrapMethod(stringLength) },
    .{ .name = "size", .func = common.wrapMethod(stringLength) },
    .{ .name = "upcase", .func = common.wrapMethod(stringUpcase) },
    .{ .name = "downcase", .func = common.wrapMethod(stringDowncase) },
    .{ .name = "split", .func = common.wrapMethod(stringSplit) },
    .{ .name = "chars", .func = common.wrapMethod(stringChars) },
    .{ .name = "reverse", .func = common.wrapMethod(stringReverse) },
    .{ .name = "include?", .func = common.wrapMethod(stringInclude) },
    .{ .name = "rjust", .func = common.wrapMethod(stringRjust) },
    .{ .name = "ljust", .func = common.wrapMethod(stringLjust) },
    .{ .name = "center", .func = common.wrapMethod(stringCenter) },
    .{ .name = "sub", .func = common.wrapMethod(stringSub) },
    .{ .name = "index", .func = common.wrapMethod(stringIndex) },
    .{ .name = "lines", .func = common.wrapMethod(stringLines) },
    .{ .name = "capitalize", .func = common.wrapMethod(stringCapitalize) },
    .{ .name = "lstrip", .func = common.wrapMethod(stringLstrip) },
    .{ .name = "rstrip", .func = common.wrapMethod(stringRstrip) },
    .{ .name = "replace", .func = common.wrapMethod(stringReplace) },
    .{ .name = "to_f", .func = common.wrapMethod(stringToF) },
    .{ .name = "to_i", .func = common.wrapMethod(stringToI) },
    .{ .name = "strip", .func = common.wrapMethod(stringStrip) },
    .{ .name = "start_with?", .func = common.wrapMethod(stringStartsWith) },
    .{ .name = "end_with?", .func = common.wrapMethod(stringEndsWith) },
    .{ .name = "to_sym", .func = common.wrapMethod(stringToSym) },
    .{ .name = "to_s", .func = common.wrapMethod(stringToS) },
};
