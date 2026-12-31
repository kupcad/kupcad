const std = @import("std");
const testing = std.testing;
const value = @import("value.zig");

test "Value: memory size is strictly 8 bytes (NaN-Tagging)" {
    // This is the most critical assertion. If this fails, the VM loses
    // its ability to pass values cleanly in 64-bit hardware registers.
    try testing.expectEqual(@as(usize, 8), @sizeOf(value.Value));
}

test "Value: correct initialization and retrieval of primitives" {
    const num = value.Value.initNumber(3.14);
    try testing.expect(num.isNumber());
    try testing.expect(!num.isObject());
    try testing.expectEqual(@as(f64, 3.14), num.asNumber());

    const b = value.Value.initBool(true);
    try testing.expect(b.isBool());
    try testing.expect(!b.isNumber());
    try testing.expectEqual(true, b.asBool());

    const n = value.Value.initNil();
    try testing.expect(n.isNil());
    try testing.expect(!n.isBool());
}

test "Value: equality works across all types" {
    const num1 = value.Value.initNumber(42.0);
    const num2 = value.Value.initNumber(42.0);
    const num3 = value.Value.initNumber(43.0);

    try testing.expect(num1.isEqual(num2));
    try testing.expect(!num1.isEqual(num3));

    const b1 = value.Value.initBool(true);
    const b2 = value.Value.initBool(false);

    try testing.expect(!num1.isEqual(b1)); // different types
    try testing.expect(!b1.isEqual(b2)); // different values

    // The falsy and the zero are three values, none equal to another
    const nil = value.Value.initNil();
    const zero = value.Value.initNumber(0);
    try testing.expect(nil.isEqual(value.Value.initNil()));
    try testing.expect(!nil.isEqual(b2) and !nil.isEqual(zero) and !b2.isEqual(zero));
}

test "Value: NaN-tagging handles edge-case floats seamlessly" {
    // Ensure IEEE 754 special values don't collide with our custom NaN tags
    const zero = value.Value.initNumber(0.0);
    const neg_zero = value.Value.initNumber(-0.0);
    const inf = value.Value.initNumber(std.math.inf(f64));

    try testing.expect(zero.isNumber());
    try testing.expect(neg_zero.isNumber());
    try testing.expect(inf.isNumber());

    // +0.0 and -0.0 must be evaluated as equal by our engine
    try testing.expect(zero.isEqual(neg_zero));
}

test "Value: NaN-tagging packs and unpacks Object pointers losslessly" {
    // Create a dummy heap object
    var dummy_obj = value.Obj{
        .obj_type = .string,
        .is_marked = false,
    };

    // Pack the pointer into the 8-byte Value
    const val = value.Value.initObj(&dummy_obj);

    // Verify it registers as an object and NOT a number/primitive
    try testing.expect(val.isObject());
    try testing.expect(!val.isNumber());
    try testing.expect(!val.isNil());

    // Unpack the pointer and ensure it points to the EXACT same memory address
    const unpacked_ptr = val.asObj();
    try testing.expectEqual(&dummy_obj, unpacked_ptr);
    try testing.expectEqual(value.ObjType.string, unpacked_ptr.obj_type);
}

test "Value: Map ValueContext hashes identically for equal values" {
    const ctx = value.ValueContext{};
    const num1 = value.Value.initNumber(100.5);
    const num2 = value.Value.initNumber(100.5);

    // IEEE-754 equal numbers must yield the exact same hash for Map keys
    try testing.expectEqual(ctx.hash(num1), ctx.hash(num2));
    try testing.expect(ctx.eql(num1, num2, 0));
}

test "Value: initNumber normalizes -0.0 to 0.0 to protect hash invariants" {
    const zero = value.Value.initNumber(0.0);
    const neg_zero = value.Value.initNumber(-0.0);

    // Because of our normalization, their raw bitwise payloads must be exactly identical
    try testing.expectEqual(zero.val, neg_zero.val);
}

test "Value: ValueContext hash diffuses bits and correctly hashes edge cases" {
    const ctx = value.ValueContext{};

    const hash_zero = ctx.hash(value.Value.initNumber(0.0));
    const hash_neg_zero = ctx.hash(value.Value.initNumber(-0.0));

    // 0.0 and -0.0 must yield the exact same hash
    try testing.expectEqual(hash_zero, hash_neg_zero);

    // Ensure the avalanche effect is working (close numbers produce vastly different hashes)
    const hash_one = ctx.hash(value.Value.initNumber(1.0));
    const hash_two = ctx.hash(value.Value.initNumber(2.0));

    try testing.expect(hash_zero != hash_one);
    try testing.expect(hash_one != hash_two);
}

test "Value: fmtNumber spells non-finite numbers the same on every platform" {
    var buf: [64]u8 = undefined;
    const Case = struct { n: f64, text: []const u8 };
    const cases = [_]Case{
        .{ .n = std.math.nan(f64), .text = "NaN" },
        // x86 produces this sign-bit-set NaN for `inf - inf`; {d} prints it as "-nan".
        .{ .n = -std.math.nan(f64), .text = "NaN" },
        .{ .n = std.math.inf(f64), .text = "Infinity" },
        .{ .n = -std.math.inf(f64), .text = "-Infinity" },
        .{ .n = 1.5, .text = "1.5" },
        .{ .n = -2, .text = "-2" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case.text, try std.mem.print(&buf, "{f}", .{value.fmtNumber(case.n)}));
        var w: std.Io.Writer = .fixed(&buf);
        try value.Value.initNumber(case.n).stringify(false, &w);
        try testing.expectEqualStrings(case.text, w.buffered());
    }
}

test "Value: a NaN of any payload is a number, never a tag or a pointer" {
    // QNAN covers bit 50, so a NaN with that payload bit set read as a tagged value: a
    // positive one as nil or a boolean, a negative one as an object pointer. Such a NaN
    // comes from an f32 NaN widened to f64 (f32 bit 21 lands on bit 50), as in an STL.
    const payloads = [_]u64{ 0x7FFC000000000001, 0x7FFC000000000002, 0x7FFC000000000003, 0xFFFC000000001234, 0xFFFFFFFFFFFFFFFF, 0x7FF8000000000000 };
    for (payloads) |bits| {
        const v = value.Value.initNumber(@bitCast(bits));
        try testing.expect(v.isNumber());
        try testing.expect(!v.isNil() and !v.isBool() and !v.isObject());
        try testing.expect(std.math.isNan(v.asNumber()));
    }
    const widened: f64 = @floatCast(@as(f32, @bitCast(@as(u32, 0x7FE00001))));
    try testing.expect(value.Value.initNumber(widened).isNumber());
}

test "Value: nameChars is a String's or a Symbol's text, and nothing for any other value" {
    var vm = try @import("../test_support.zig").initVm();
    defer vm.deinit();
    const string = try vm.allocateString("center");
    const symbol = try vm.allocateSymbol("center");
    try testing.expectEqualStrings("center", string.nameChars().?);
    try testing.expectEqualStrings("center", symbol.nameChars().?);
    try testing.expectEqual(@as(?[]const u8, null), value.Value.initNumber(1).nameChars());
    try testing.expectEqual(@as(?[]const u8, null), value.Value.initNil().nameChars());
}

test "Value: a Map's deleted entry keeps the rest in place, and goes once they outnumber it" {
    const allocator = testing.allocator;
    var map: value.ObjMap = .{ .obj = undefined, .table = .empty };
    defer map.table.deinit(allocator);
    for (0..100) |i| try map.table.put(allocator, .initNumber(@floatFromInt(i)), .initNumber(@floatFromInt(i * 10)));

    try testing.expectEqual(@as(f64, 30), map.delete(allocator, .initNumber(3)).?.asNumber());
    try testing.expect(map.delete(allocator, .initNumber(3)) == null);
    try testing.expect(!map.table.contains(.initNumber(3)));
    try testing.expectEqual(99, map.count());
    // Put again, it goes last
    try map.table.put(allocator, .initNumber(3), .initNumber(-1));
    var entries = map.entries();
    try testing.expectEqual(@as(f64, 0), entries.next().?.key.asNumber());
    var last: value.Entry = undefined;
    while (entries.next()) |entry| last = entry;
    try testing.expectEqual(@as(f64, 3), last.key.asNumber());

    // However many are deleted, the table holds no more of them than live entries, past a few
    for (0..100) |i| {
        _ = map.delete(allocator, .initNumber(@floatFromInt(i)));
        try testing.expect(map.deleted < value.ObjMap.MIN_DELETED_DROPPED or map.deleted * 2 <= map.table.count());
    }
    try testing.expectEqual(0, map.count());
}

test "Value: a deleted Map key is no script value" {
    const key: value.Value = .deletedKey(7);
    try testing.expect(key.isDeleted());
    try testing.expect(!key.isNumber() and !key.isObject() and !key.isNil() and !key.isBool());
    try testing.expect(!key.isEqual(.deletedKey(8)));
    for ([_]value.Value{ .initNil(), .initBool(true), .initBool(false), .initNumber(std.math.nan(f64)), .initNumber(1) }) |v| try testing.expect(!v.isDeleted());
}

const Kind = enum { number, nil, boolean, object, deleted };

/// The one kind `v` reads as; an error when it reads as none or as several.
fn kindOf(v: value.Value) !Kind {
    const reads = [_]struct { Kind, bool }{
        .{ .number, v.isNumber() },
        .{ .nil, v.isNil() },
        .{ .boolean, v.isBool() },
        .{ .object, v.isObject() },
        .{ .deleted, v.isDeleted() },
    };
    var found: ?Kind = null;
    for (reads) |read| {
        if (!read[1]) continue;
        if (found != null) return error.KindsOverlap;
        found = read[0];
    }
    return found orelse error.NoKind;
}

test "Value: every value reads as exactly one kind, and gives back what it was made of" {
    // An object's prefix has the sign bit too: negative numbers, the extremes among them,
    // must stay numbers
    const numbers = [_]f64{
        0,                      1,                          -1,
        std.math.floatMax(f64), -std.math.floatMax(f64),    std.math.inf(f64),
        -std.math.inf(f64),     std.math.floatTrueMin(f64), -std.math.floatTrueMin(f64),
        std.math.floatMin(f64), -std.math.floatMin(f64),
    };
    for (numbers) |n| {
        const v = value.Value.initNumber(n);
        try testing.expectEqual(Kind.number, try kindOf(v));
        try testing.expectEqual(n, v.asNumber());
    }

    try testing.expectEqual(Kind.nil, try kindOf(.initNil()));
    try testing.expectEqual(Kind.boolean, try kindOf(.initBool(false)));
    try testing.expectEqual(Kind.boolean, try kindOf(.initBool(true)));
    try testing.expect(!value.Value.initBool(false).asBool());
    try testing.expect(value.Value.initBool(true).asBool());

    // A pointer on the stack and one on the heap, whose addresses lie in different ranges
    var on_stack: value.Obj = .{ .obj_type = .string, .is_marked = false };
    const on_heap = try testing.allocator.create(value.Obj);
    defer testing.allocator.destroy(on_heap);
    on_heap.* = .{ .obj_type = .array, .is_marked = false };
    for ([_]*value.Obj{ &on_stack, on_heap }) |obj| {
        const v = value.Value.initObj(obj);
        try testing.expectEqual(Kind.object, try kindOf(v));
        try testing.expectEqual(obj, v.asObj());
    }

    // Indices 1 to 3 share their low bits with nil, false and true; the last is the largest
    // a deleted key holds
    for ([_]usize{ 0, 1, 2, 3, std.math.maxInt(u48) }) |index| {
        try testing.expectEqual(Kind.deleted, try kindOf(.deletedKey(index)));
    }
}

test "flooredMod: whole numbers, taken in integers, give what the float remainder gives" {
    const float = struct {
        fn mod(a: f64, b: f64) f64 {
            const r = @rem(a, b);
            return if (r != 0 and (r < 0) != (b < 0)) r + b else r;
        }
    };
    const max = value.MAX_EXACT_INT;
    const numbers = [_]f64{ 0, 1, 2, 3, 6, 7, 1000, -1, -6, -7, -1000, max, -max, max - 1, -(max - 1), 0.5, -2.5, 7.25, 1e300, -1e300 };
    for (numbers) |a| for (numbers) |b| {
        if (b == 0) continue;
        const got = value.flooredMod(a, b);
        const want = float.mod(a, b);
        // -0 and 0 are one Number to scripts (Value.initNumber)
        try testing.expect(got == want);
    };
    try testing.expectEqual(@as(f64, 2), value.flooredMod(-7, 3));
    try testing.expectEqual(@as(f64, -2), value.flooredMod(7, -3));
    try testing.expectEqual(@as(f64, 1.5), value.flooredMod(7.5, 3));
}

test "Value: a Map walked by position keeps its deleted entries in place until the last walk ends" {
    const allocator = testing.allocator;
    var map: value.ObjMap = .{ .obj = undefined, .table = .empty };
    defer map.table.deinit(allocator);
    for (0..40) |i| try map.table.put(allocator, .initNumber(@floatFromInt(i)), .initNil());

    const outer = map.beginWalk();
    try testing.expectEqual(value.ObjMap.Positions{ .start = 0, .end = 40 }, outer);
    const inner = map.beginWalk();
    // Dropping them moved the entries the walk had yet to reach
    for (5..40) |i| _ = map.delete(allocator, .initNumber(@floatFromInt(i)));
    try testing.expectEqual(40, map.table.count());
    try testing.expectEqual(@as(f64, 4), map.table.keys()[4].asNumber());
    try testing.expect(map.table.keys()[inner.end - 1].isDeleted());
    // One put meanwhile is past the walk's end
    try map.table.put(allocator, .initNumber(99), .initNil());
    try testing.expectEqual(outer.end, map.table.getIndex(.initNumber(99)).?);

    map.endWalk(allocator);
    try testing.expectEqual(41, map.table.count());
    map.endWalk(allocator);
    try testing.expectEqual(6, map.table.count());
    try testing.expectEqual(0, map.deleted);
    try testing.expectEqual(6, map.count());
}

test "Value: a Map's walk starts at its first live entry, however many were deleted before it" {
    const allocator = testing.allocator;
    var map: value.ObjMap = .{ .obj = undefined, .table = .empty };
    defer map.table.deinit(allocator);
    for (0..100) |i| try map.table.put(allocator, .initNumber(@floatFromInt(i)), .initNil());

    // One deleted further on, then those before it: the first live is past them all. A
    // queue's take passed every entry deleted before, so emptying it took its size squared.
    _ = map.delete(allocator, .initNumber(3));
    try testing.expectEqual(0, map.first);
    for (0..3) |i| {
        _ = map.delete(allocator, .initNumber(@floatFromInt(i)));
        if (i < 2) try testing.expectEqual(i + 1, map.first);
    }
    try testing.expectEqual(4, map.first);
    try testing.expectEqual(4, map.beginWalk().start);
    map.endWalk(allocator);
    var entries = map.entries();
    try testing.expectEqual(4, entries.at);
    try testing.expectEqual(@as(f64, 4), entries.next().?.key.asNumber());

    // At every take the first live entry is where the walk starts, the table made again or not
    for (4..100) |i| {
        try testing.expect(!map.table.keys()[map.first].isDeleted());
        try testing.expectEqual(@as(f64, @floatFromInt(i)), map.table.keys()[map.first].asNumber());
        _ = map.delete(allocator, .initNumber(@floatFromInt(i)));
    }
    try testing.expectEqual(0, map.count());
    try testing.expectEqual(map.table.count(), map.first);
}

test "Value: a String's characters are counted once, and found at once when each is a byte" {
    const cases = [_]struct { chars: []const u8, length: usize, first: usize, count: usize, expected: []const u8 }{
        .{ .chars = "bracket", .length = 7, .first = 2, .count = 3, .expected = "ack" },
        .{ .chars = "bracket", .length = 7, .first = 6, .count = 1, .expected = "t" },
        .{ .chars = "bracket", .length = 7, .first = 5, .count = 9, .expected = "et" },
        .{ .chars = "bracket", .length = 7, .first = 7, .count = 1, .expected = "" },
        .{ .chars = "bracket", .length = 7, .first = 9, .count = 1, .expected = "" },
        .{ .chars = "", .length = 0, .first = 0, .count = 1, .expected = "" },
        // By character where one is several bytes
        .{ .chars = "⌀12 é", .length = 5, .first = 0, .count = 1, .expected = "⌀" },
        .{ .chars = "⌀12 é", .length = 5, .first = 1, .count = 2, .expected = "12" },
        .{ .chars = "⌀12 é", .length = 5, .first = 4, .count = 1, .expected = "é" },
        .{ .chars = "⌀12 é", .length = 5, .first = 3, .count = 9, .expected = " é" },
        .{ .chars = "⌀12 é", .length = 5, .first = 5, .count = 1, .expected = "" },
        // By byte where it isn't UTF-8, as its length counts
        .{ .chars = "a\xffb\xc3", .length = 4, .first = 1, .count = 2, .expected = "\xffb" },
        .{ .chars = "a\xffb\xc3", .length = 4, .first = 3, .count = 5, .expected = "\xc3" },
    };
    for (cases) |case| {
        try testing.expectEqual(case.length, value.ObjString.countChars(case.chars));
        const str: value.ObjString = .{ .obj = undefined, .chars = case.chars, .length = value.ObjString.countChars(case.chars) };
        const span = str.span(case.first, case.count);
        try testing.expectEqualStrings(case.expected, case.chars[span.start..span.end]);
    }
}

test "Value: a String's character found near the last one read is the one found from its start" {
    // Characters of one to four bytes, and bytes that aren't UTF-8 (read a byte each)
    for ([_][]const u8{ "a⌀é😀b🙂ßz", "😀", "éé", "plain", "a\xffb\xc3", "" }) |chars| {
        const str: value.ObjString = .{ .obj = undefined, .chars = chars, .length = value.ObjString.countChars(chars) };
        const other: value.ObjString = .{ .obj = undefined, .chars = "⌀⌀⌀⌀⌀⌀⌀⌀⌀⌀⌀⌀", .length = 12 };
        // Every read after every other, in both directions and past the end
        for (0..str.length + 2) |before| for (0..str.length + 2) |first| for (0..4) |count| {
            var cursor: value.ObjString.Cursor = .{};
            _ = str.spanNear(&cursor, before, 1);
            try testing.expectEqual(str.span(first, count), str.spanNear(&cursor, first, count));
            // Left where it read, so the next character is a step from it
            if (str.length != chars.len) {
                try testing.expect(cursor.string == &str);
                try testing.expectEqual(@min(first, str.length), cursor.char);
                try testing.expectEqual(str.span(first, count).start, cursor.byte);
            }
            // Another string's position is not this one's
            _ = other.spanNear(&cursor, 7, 1);
            try testing.expectEqual(str.span(first, count), str.spanNear(&cursor, first, count));
        };
    }
}

/// Arrays for a test, freed together: `of` makes one of the values given.
const TestArrays = struct {
    made: std.ArrayList(*value.ObjArray) = .empty,

    fn deinit(self: *TestArrays) void {
        for (self.made.items) |arr| {
            arr.items.deinit(testing.allocator);
            testing.allocator.destroy(arr);
        }
        self.made.deinit(testing.allocator);
    }

    fn of(self: *TestArrays, items: []const value.Value) !value.Value {
        const arr = try testing.allocator.create(value.ObjArray);
        arr.* = .{ .obj = .{ .obj_type = .array, .is_marked = false }, .items = .empty };
        try self.made.append(testing.allocator, arr);
        try arr.items.appendSlice(testing.allocator, items);
        return .initObj(&arr.obj);
    }

    fn numbers(self: *TestArrays, comptime ns: anytype) !value.Value {
        var items: [ns.len]value.Value = undefined;
        inline for (ns, 0..) |n, i| items[i] = .initNumber(n);
        return self.of(&items);
    }
};

test "Value: a key's hash is of all it holds, so keys alike at first don't share one" {
    var arrays: TestArrays = .{};
    defer arrays.deinit();
    const ctx = value.ValueContext{};

    // Alike in their first eight items, which was all a hash took in: 40,000 such keys
    // shared one, and each was compared with every one before it
    const a = try arrays.numbers(.{ 0, 0, 0, 0, 0, 0, 0, 0, 1 });
    const b = try arrays.numbers(.{ 0, 0, 0, 0, 0, 0, 0, 0, 2 });
    const a_again = try arrays.numbers(.{ 0, 0, 0, 0, 0, 0, 0, 0, 1 });
    try testing.expect(ctx.hash(a) != ctx.hash(b));
    try testing.expectEqual(ctx.hash(a), ctx.hash(a_again));
    try testing.expect(ctx.eql(a, a_again, 0));

    // And alike four levels down, which was as deep as it looked
    var deep_one: value.Value = try arrays.numbers(.{1});
    var deep_two: value.Value = try arrays.numbers(.{2});
    var deep_one_again: value.Value = try arrays.numbers(.{1});
    for (0..10) |_| {
        deep_one = try arrays.of(&.{deep_one});
        deep_two = try arrays.of(&.{deep_two});
        deep_one_again = try arrays.of(&.{deep_one_again});
    }
    try testing.expect(ctx.hash(deep_one) != ctx.hash(deep_two));
    try testing.expectEqual(ctx.hash(deep_one), ctx.hash(deep_one_again));

    // The same items in another order are another key
    try testing.expect(ctx.hash(try arrays.numbers(.{ 1, 2 })) != ctx.hash(try arrays.numbers(.{ 2, 1 })));
}

test "Value: a key that shares its parts, or holds itself, is hashed once per part" {
    var arrays: TestArrays = .{};
    defer arrays.deinit();
    const ctx = value.ValueContext{};

    // Sixty times `x = [x, x]`: 2^60 paths through 61 Arrays
    var x: value.Value = try arrays.numbers(.{1});
    var y: value.Value = try arrays.numbers(.{1});
    var z: value.Value = try arrays.numbers(.{2});
    for (0..60) |_| {
        x = try arrays.of(&.{ x, x });
        y = try arrays.of(&.{ y, y });
        z = try arrays.of(&.{ z, z });
    }
    try testing.expectEqual(ctx.hash(x), ctx.hash(y));
    try testing.expect(ctx.hash(x) != ctx.hash(z));
    try testing.expect(ctx.eql(x, y, 0));

    // One that holds itself, twice: hashed as deep as equality looks, then no further
    const own = try arrays.numbers(.{1});
    try own.asArray().items.appendSlice(testing.allocator, &.{ own, own });
    try testing.expectEqual(ctx.hash(own), ctx.hash(own));
}
