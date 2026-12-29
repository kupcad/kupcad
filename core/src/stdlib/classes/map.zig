//! The Map class's methods (`keys`, `each`, `merge`, `get`, `fetch`, `dig`, `filter`,
//! `transform_values`, `symbolize_keys` and the rest), as a `methods` table of
//! `common.MethodDef`, and `mapNew`, which registry.zig binds as `Map.new`.

const std = @import("std");
const value = @import("../../core/value.zig");
const error_kind = @import("../../vm/error_kind.zig");
const vm_mod = @import("../../vm/vm.zig");
const VM = vm_mod.VM;
const HandleScope = @import("../../vm/scope.zig").HandleScope;
const common = @import("common.zig");
const iteration = @import("iteration.zig");
const callBlockHolding = iteration.callBlockHolding;
const callBlock = iteration.callBlock;
const array_class = @import("array.zig");
const arguments = @import("../arguments.zig");
const limits = @import("../../core/limits.zig");

/// How much of a key or a value an error's message shows (`shown`), and what follows it.
const MAX_SHOWN_BYTES = 200;
const CUT_MARK = "...";

/// Map.new -> an empty Map
pub fn mapNew(vm: *VM, class: value.Value) !value.Value {
    _ = class;
    const map = try vm.gc.allocateMap(vm);
    return value.Value.initObj(&map.obj);
}

/// Map#keys -> its keys, in insertion order
pub fn mapKeys(vm: *VM, map: *value.ObjMap) !value.Value {
    return value.Value.initObj(&(try vm.gc.allocateArrayOfEntries(vm, map.entries(), .key)).obj);
}

/// Map#values
pub fn mapValues(vm: *VM, map: *value.ObjMap) !value.Value {
    return value.Value.initObj(&(try vm.gc.allocateArrayOfEntries(vm, map.entries(), .value)).obj);
}

/// Map#key?(key)
pub fn mapKey(vm: *VM, map: *value.ObjMap, key: value.Value) !value.Value {
    _ = vm;
    return value.Value.initBool(map.table.contains(key));
}

/// Map#delete(key) -> the removed value, nil when absent. The other entries keep their
/// order, at no cost (ObjMap.delete): moving those after it up re-hashed each of them, so
/// emptying a Map took a time its size squared.
pub fn mapDelete(vm: *VM, map: *value.ObjMap, key: value.Value) !value.Value {
    return map.delete(vm.gc.trackingAllocator(), key) orelse value.Value.initNil();
}

/// The entries a block is given, one at a time, by the iterators: those there when the walk
/// began, each as it is when its turn comes. One the block deletes before its turn isn't
/// given, and one it adds isn't either (a block adding entries walked on until memory ran
/// out). Walked by position, in place (ObjMap.beginWalk): a copy of the keys cost the whole
/// Map before the first entry, so `find` and an `each` that breaks took as long as a full
/// walk. The entry given is rooted in the caller's scope until the next: the block may
/// delete it and collect, and the method goes on using its key and value.
const Walk = struct {
    vm: *VM,
    map: *value.ObjMap,
    /// The position past the last entry there when the walk began.
    end: usize,
    at: usize,
    /// Where on the VM's stack the entry given is kept: its key, then its value.
    held: usize,

    /// A walk of `map`, to be ended with `deinit` before `scope` is.
    fn init(vm: *VM, scope: HandleScope, map: *value.ObjMap) !Walk {
        std.debug.assert(vm.stack_top >= scope.saved_top);
        const held = vm.stack_top;
        vm.push(value.Value.initNil());
        vm.push(value.Value.initNil());
        const positions = map.beginWalk();
        return .{ .vm = vm, .map = map, .at = positions.start, .end = positions.end, .held = held };
    }

    fn deinit(self: *const Walk) void {
        self.map.endWalk(self.vm.gc.trackingAllocator());
    }

    fn next(self: *Walk) ?struct { value.Value, value.Value } {
        while (self.at < self.end) {
            const key = self.map.table.keys()[self.at];
            const val = self.map.table.values()[self.at];
            self.at += 1;
            if (key.isDeleted()) continue;
            self.vm.stack[self.held] = key;
            self.vm.stack[self.held + 1] = val;
            return .{ key, val };
        }
        return null;
    }
};

/// Map#each { |k, v| ... }
pub fn mapEach(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        var step = HandleScope.init(vm);
        defer step.deinit();
        switch (try callBlockHolding(vm, step, entry[1], closure, &.{ entry[0], entry[1] })) {
            .broke => |v| return v,
            .value => {},
        }
    }
    return value.Value.initObj(&map.obj);
}

/// Map#to_a
/// Converts the map to an array of key-value pair arrays [[k, v], ...]
pub fn mapToA(vm: *VM, map: *value.ObjMap) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();

    const new_arr = try scope.array();

    try new_arr.items.ensureTotalCapacity(vm.gc.trackingAllocator(), map.count());

    var entries = map.entries();
    while (entries.next()) |entry| {
        const pair_arr = try scope.array();

        try pair_arr.items.ensureTotalCapacity(vm.gc.trackingAllocator(), 2);
        pair_arr.items.appendAssumeCapacity(entry.key);
        pair_arr.items.appendAssumeCapacity(entry.value);

        _ = vm.pop(); // Unprotect pair_arr
        new_arr.items.appendAssumeCapacity(value.Value.initObj(&pair_arr.obj));
    }

    return value.Value.initObj(&new_arr.obj);
}

/// Map#map { |k, v| ... }
/// Yields an array of array pairs `[[k, v], ...]` if no block is provided,
/// or an array of the block evaluations if a block is provided.
pub fn mapMap(vm: *VM, map: *value.ObjMap, block_opt: ?*value.ObjClosure) !value.Value {
    // Fallback to `to_a` if no block is provided
    if (block_opt == null) {
        return mapToA(vm, map);
    }

    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const new_arr = try scope.array();

    try new_arr.items.ensureTotalCapacity(vm.gc.trackingAllocator(), map.count());
    const closure = block_opt.?;

    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        var step = HandleScope.init(vm);
        defer step.deinit();
        const mapped_val = switch (try callBlockHolding(vm, step, entry[1], closure, &.{ entry[0], entry[1] })) {
            .broke => |v| return v,
            .value => |v| v,
        };
        try new_arr.items.append(vm.gc.trackingAllocator(), mapped_val);
    }

    return value.Value.initObj(&new_arr.obj);
}

/// Map#empty?
pub fn mapEmpty(vm: *VM, map: *value.ObjMap) !value.Value {
    _ = vm;
    return value.Value.initBool(map.count() == 0);
}

/// Map#get(key, default)
pub fn mapGet(vm: *VM, map: *value.ObjMap, key: value.Value, default_val: value.Value) !value.Value {
    _ = vm;
    return map.table.get(key) orelse default_val;
}

/// Map#merge(other_map)
pub fn mapMerge(vm: *VM, map: *value.ObjMap, other_map: *value.ObjMap) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const new_map = try scope.map();

    for ([_]*value.ObjMap{ map, other_map }) |source| {
        var entries = source.entries();
        while (entries.next()) |entry| try new_map.table.put(vm.gc.trackingAllocator(), entry.key, entry.value);
    }

    return value.Value.initObj(&new_map.obj);
}

/// Map#symbolize_keys(deep: false): a new Map whose String keys are Symbols. `deep: true`
/// does the same to the Maps in it, and to those in its Arrays, at every level: data read
/// from a JSON file, whose keys are Strings.
pub fn mapSymbolizeKeys(vm: *VM, map: *value.ObjMap, given: []const value.Value) !value.Value {
    return rekeyedMap(vm, map, .symbol, try deepOf(vm, given, "Map#symbolize_keys"), "symbolize_keys");
}

/// Map#stringify_keys(deep: false): a new Map whose Symbol keys are Strings; `deep: true`,
/// at every level, as symbolize_keys.
pub fn mapStringifyKeys(vm: *VM, map: *value.ObjMap, given: []const value.Value) !value.Value {
    return rekeyedMap(vm, map, .string, try deepOf(vm, given, "Map#stringify_keys"), "stringify_keys");
}

const KeyKind = enum { symbol, string };

/// The `deep:` a call gives (false without it); anything else it is given is an
/// ArgumentError.
fn deepOf(vm: *VM, given: []const value.Value, comptime method: []const u8) !bool {
    const parsed = try arguments.parseKwargs(struct { deep: bool = false }, vm, given, method);
    if (parsed.positional.len > 0) return vm.fail(.ArgumentError, method ++ " takes no positional arguments, only deep:", .{});
    return parsed.opts.deep;
}

fn rekeyedMap(vm: *VM, map: *value.ObjMap, kind: KeyKind, deep: bool, comptime method: []const u8) !value.Value {
    return rekeyed(vm, value.Value.initObj(&map.obj), kind, deep, limits.MAX_JSON_DEPTH, method);
}

/// `v` with its keys made `kind`: a Map's own (and, `deep`, the Maps and Arrays it holds, new
/// ones at every level); anything else as it is. A Map holding itself would go on forever:
/// past `depth` levels it is a ValueError.
fn rekeyed(vm: *VM, v: value.Value, kind: KeyKind, deep: bool, depth: usize, comptime method: []const u8) !value.Value {
    if (!v.isMap() and !(deep and v.isArray())) return v;
    if (depth == 0) return vm.fail(.ValueError, method ++ "(deep: true): the Maps and Arrays nest deeper than {d} levels (does one hold itself?)", .{limits.MAX_JSON_DEPTH});
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    if (v.isArray()) {
        const out = try scope.array();
        var i: usize = 0;
        while (i < v.asArray().items.items.len) : (i += 1) {
            const item = try rekeyed(vm, v.asArray().items.items[i], kind, deep, depth - 1, method);
            try out.items.append(vm.gc.trackingAllocator(), item);
        }
        return value.Value.initObj(&out.obj);
    }
    const out = try scope.map();
    var entries = v.asMap().entries();
    while (entries.next()) |entry| {
        const val = if (deep) try rekeyed(vm, entry.value, kind, deep, depth - 1, method) else entry.value;
        // Rooted while the key is made
        vm.push(val);
        defer _ = vm.pop();
        const key = switch (kind) {
            .symbol => if (entry.key.isString()) try vm.allocateSymbol(entry.key.asString().chars) else entry.key,
            .string => if (entry.key.isSymbol()) try vm.allocateString(entry.key.asSymbol().chars) else entry.key,
        };
        try out.table.put(vm.gc.trackingAllocator(), key, val);
    }
    return value.Value.initObj(&out.obj);
}

/// Map#size / Map#length: how many entries it holds.
pub fn mapSize(vm: *VM, map: *value.ObjMap) !value.Value {
    _ = vm;
    return value.Value.initNumber(@floatFromInt(map.count()));
}

/// Map#fetch(key, default) -> the value under `key`; without one, `default` when it is
/// given (nil too), else a KeyError naming the key and the keys the Map has.
pub fn mapFetch(vm: *VM, map: *value.ObjMap, key: value.Value, default: []const value.Value) !value.Value {
    if (default.len > 1) return vm.fail(.ArgumentError, "fetch takes a key and at most one default, got {d} arguments", .{default.len + 1});
    if (map.table.get(key)) |held| return held;
    if (default.len > 0) return default[0];
    return vm.fail(.KeyError, "fetch: the Map has no key {s} ({s}{s})", .{ shown(vm, key), if (map.count() > 0) "its keys: " else "it has none", shownList(vm, map.entries()) });
}

/// Map#dig(key, *more) -> what the keys lead to, each a key into a Map (a String or a
/// Symbol into a JsonObject) or an integer into an Array (negative from the end): nil
/// where a step finds nothing, as Ruby's. A step into a value with no entries is a
/// TypeError. (JsonObject#dig raises at a missing key instead, naming where in its file.)
pub fn mapDig(vm: *VM, map: *value.ObjMap, first: value.Value, more: []const value.Value) !value.Value {
    var current = try digStep(vm, value.Value.initObj(&map.obj), first);
    for (more) |step| {
        if (current.isNil()) break;
        current = try digStep(vm, current, step);
    }
    return current;
}

fn digStep(vm: *VM, current: value.Value, step: value.Value) !value.Value {
    if (current.isMap()) return current.asMap().table.get(step) orelse value.Value.initNil();
    if (current.isJsonObject()) {
        const held = vm.jsonObjectGet(current.asJsonObject(), step) catch return vm.fail(.TypeError, "dig: " ++ error_kind.JSON_KEY_FMT, .{vm.typeName(step)});
        return held orelse value.Value.initNil();
    }
    if (current.isArray()) {
        if (!step.isNumber() or @trunc(step.asNumber()) != step.asNumber()) return vm.fail(.TypeError, "dig: an Array is indexed by an integer, got {s}", .{shown(vm, step)});
        const items = current.asArray().items.items;
        const index = vm.resolveArrayIndex(items.len, step) catch return value.Value.initNil();
        return items[index];
    }
    return vm.fail(.TypeError, "dig: {s} has no entries to find {s} in", .{ vm.typeName(current), shown(vm, step) });
}

/// `v` as `inspect` shows a built-in value (a script's `inspect` isn't called), in the
/// scratch arena, for an error's message: its first MAX_SHOWN_BYTES, then "..." when it is
/// longer. Written whole, a key that shares its parts took gigabytes outside the memory
/// limit to say it wasn't found.
fn shown(vm: *VM, v: value.Value) []const u8 {
    const buf = vm.scratch_arena.allocator().alloc(u8, MAX_SHOWN_BYTES + CUT_MARK.len) catch return "?";
    var out: std.Io.Writer = .fixed(buf[0..MAX_SHOWN_BYTES]);
    v.stringify(true, &out) catch {
        // Cut where a character ends, not inside one
        var end = out.end;
        while (end > 0 and buf[end - 1] & 0xC0 == 0x80) end -= 1;
        if (end > 0 and buf[end - 1] >= 0xC0) end -= 1;
        @memcpy(buf[end..][0..CUT_MARK.len], CUT_MARK);
        return buf[0 .. end + CUT_MARK.len];
    };
    return out.buffered();
}

/// The keys of `entries` as `shown` writes them, as an error lists them ("a, b", "..." past
/// vm_mod.MAX_NAMES_LISTED).
fn shownList(vm: *VM, entries: value.Entries) []const u8 {
    var out: std.Io.Writer.Allocating = .init(vm.scratch_arena.allocator());
    var it = entries;
    var listed: usize = 0;
    while (it.next()) |entry| : (listed += 1) {
        if (listed == vm_mod.MAX_NAMES_LISTED) break;
        if (listed > 0) out.writer.writeAll(", ") catch return "";
        out.writer.writeAll(shown(vm, entry.key)) catch return "";
    }
    if (entries.count > vm_mod.MAX_NAMES_LISTED) out.writer.writeAll(", ...") catch return "";
    return out.written();
}

/// Map#filter { |k, v| ... }: a new Map of the entries the block is truthy for.
pub fn mapFilter(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    return keepEntries(vm, map, closure, true);
}

/// Map#reject { |k, v| ... }: a new Map of the entries the block is false or nil for.
pub fn mapReject(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    return keepEntries(vm, map, closure, false);
}

fn keepEntries(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure, truthy: bool) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const kept = try scope.map();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        const key, const val = entry;
        var step = HandleScope.init(vm);
        defer step.deinit();
        const res = switch (try callBlockHolding(vm, step, val, closure, &.{ key, val })) {
            .broke => |v| return v,
            .value => |v| v,
        };
        if (res.isFalsey() != truthy) try kept.table.put(vm.gc.trackingAllocator(), key, val);
    }
    return value.Value.initObj(&kept.obj);
}

/// Map#transform_values { |v| ... }: a new Map of the same keys, each with what the block
/// gives for its value.
pub fn mapTransformValues(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const out = try scope.map();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        const key, const val = entry;
        var step = HandleScope.init(vm);
        defer step.deinit();
        const result = switch (try callBlockHolding(vm, step, val, closure, &.{val})) {
            .broke => |v| return v,
            .value => |v| v,
        };
        vm.push(result);
        try out.table.put(vm.gc.trackingAllocator(), key, result);
    }
    return value.Value.initObj(&out.obj);
}

/// `[key, value]`, a Map entry as the methods that give entries give it.
fn pairOf(vm: *VM, key: value.Value, val: value.Value) !value.Value {
    return value.Value.initObj(&(try vm.gc.allocateArrayOf(vm, &.{ key, val })).obj);
}

/// What the block gives an entry, or the value of a `break` in it.
fn blockOn(vm: *VM, step: HandleScope, closure: *value.ObjClosure, key: value.Value, val: value.Value) !iteration.BlockResult {
    return callBlockHolding(vm, step, val, closure, &.{ key, val });
}

/// Map#count / count { |k, v| ... }: how many entries there are, or make the block truthy.
pub fn mapCount(vm: *VM, map: *value.ObjMap, block: ?*value.ObjClosure) !value.Value {
    const closure = block orelse return value.Value.initNumber(@floatFromInt(map.count()));
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    var count: usize = 0;
    while (walk.next()) |entry| {
        var step = HandleScope.init(vm);
        defer step.deinit();
        switch (try blockOn(vm, step, closure, entry[0], entry[1])) {
            .broke => |v| return v,
            .value => |v| if (!v.isFalsey()) {
                count += 1;
            },
        }
    }
    return value.Value.initNumber(@floatFromInt(count));
}

const Quantifier = enum { any, all, none };

/// Map#any?, all? and none?, with a block `{ |k, v| ... }` or without (any? and none? then
/// ask whether it has entries, all? is true).
fn quantified(vm: *VM, map: *value.ObjMap, block: ?*value.ObjClosure, comptime q: Quantifier) !value.Value {
    const closure = block orelse return value.Value.initBool(switch (q) {
        .any => map.count() > 0,
        .all => true,
        .none => map.count() == 0,
    });
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        var step = HandleScope.init(vm);
        defer step.deinit();
        const truthy = switch (try blockOn(vm, step, closure, entry[0], entry[1])) {
            .broke => |v| return v,
            .value => |v| !v.isFalsey(),
        };
        switch (q) {
            .any => if (truthy) return value.Value.initBool(true),
            .all => if (!truthy) return value.Value.initBool(false),
            .none => if (truthy) return value.Value.initBool(false),
        }
    }
    return value.Value.initBool(q != .any);
}

pub fn mapAny(vm: *VM, map: *value.ObjMap, block: ?*value.ObjClosure) !value.Value {
    return quantified(vm, map, block, .any);
}

pub fn mapAll(vm: *VM, map: *value.ObjMap, block: ?*value.ObjClosure) !value.Value {
    return quantified(vm, map, block, .all);
}

pub fn mapNone(vm: *VM, map: *value.ObjMap, block: ?*value.ObjClosure) !value.Value {
    return quantified(vm, map, block, .none);
}

/// Map#find { |k, v| ... }: the first entry the block is truthy for, as `[key, value]`, or nil.
pub fn mapFind(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        var step = HandleScope.init(vm);
        defer step.deinit();
        switch (try blockOn(vm, step, closure, entry[0], entry[1])) {
            .broke => |v| return v,
            .value => |v| if (!v.isFalsey()) return pairOf(vm, entry[0], entry[1]),
        }
    }
    return value.Value.initNil();
}

/// The entries as `[key, value]` pairs with what the block gives each (array_class.Keyed),
/// for sort_by, min_by and max_by to order as Array's do.
fn keyedEntries(vm: *VM, scope: HandleScope, map: *value.ObjMap, closure: *value.ObjClosure) !array_class.Keyed {
    const items = try scope.array();
    const keys = try scope.array();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        try items.items.append(vm.gc.trackingAllocator(), try pairOf(vm, entry[0], entry[1]));
        try keys.items.ensureUnusedCapacity(vm.gc.trackingAllocator(), 1);
        switch (try callBlock(vm, closure, &.{ entry[0], entry[1] })) {
            .broke => |v| return .{ .items = items, .keys = keys, .broke = v },
            .value => |v| keys.items.appendAssumeCapacity(v),
        }
    }
    return .{ .items = items, .keys = keys };
}

/// Map#sort_by { |k, v| key }: the entries as `[key, value]` pairs in the order of what the
/// block gives (Numbers or Strings), as Array#sort_by orders.
pub fn mapSortBy(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    return array_class.sortedByKeys(vm, try keyedEntries(vm, scope, map, closure), "sort_by");
}

/// Map#min_by { |k, v| key }: the entry, as `[key, value]`, the block gives the least for.
pub fn mapMinBy(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    return array_class.extremeOfKeys(vm, try keyedEntries(vm, scope, map, closure), .lt, "min_by");
}

/// Map#max_by { |k, v| key }: the entry, as `[key, value]`, the block gives the most for.
pub fn mapMaxBy(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    return array_class.extremeOfKeys(vm, try keyedEntries(vm, scope, map, closure), .gt, "max_by");
}

/// Map#sum { |k, v| ... }: what the block gives each entry added up, as Array#sum adds
/// (0 for an empty Map).
pub fn mapSum(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const results = try scope.array();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        try results.items.ensureUnusedCapacity(vm.gc.trackingAllocator(), 1);
        switch (try callBlock(vm, closure, &.{ entry[0], entry[1] })) {
            .broke => |v| return v,
            .value => |v| results.items.appendAssumeCapacity(v),
        }
    }
    return array_class.arraySum(vm, results, null);
}

/// Map#group_by { |k, v| group }: a Map from each group the block gives to its entries, as
/// `[key, value]` pairs in their order.
pub fn mapGroupBy(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const groups = try scope.map();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        var step = HandleScope.init(vm);
        defer step.deinit();
        const group_key = switch (try blockOn(vm, step, closure, entry[0], entry[1])) {
            .broke => |v| return v,
            .value => |v| v,
        };
        vm.push(group_key);
        const pair = try pairOf(vm, entry[0], entry[1]);
        vm.push(pair);
        if (groups.table.get(group_key)) |group| {
            try group.asArray().items.append(vm.gc.trackingAllocator(), pair);
            continue;
        }
        const group = try vm.gc.allocateArrayOf(vm, &.{pair});
        vm.push(value.Value.initObj(&group.obj));
        try groups.table.put(vm.gc.trackingAllocator(), group_key, value.Value.initObj(&group.obj));
    }
    return value.Value.initObj(&groups.obj);
}

/// Map#slice(*keys): a new Map of the entries with those keys, in the order given; a key it
/// hasn't is left out.
pub fn mapSlice(vm: *VM, map: *value.ObjMap, keys: []const value.Value) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const out = try scope.map();
    for (keys) |key| if (map.table.get(key)) |val| try out.table.put(vm.gc.trackingAllocator(), key, val);
    return value.Value.initObj(&out.obj);
}

/// Map#except(*keys): a new Map of the entries without those keys.
pub fn mapExcept(vm: *VM, map: *value.ObjMap, keys: []const value.Value) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const out = try scope.map();
    var entries = map.entries();
    next: while (entries.next()) |entry| {
        for (keys) |key| if (vm.valuesEqual(entry.key, key)) continue :next;
        try out.table.put(vm.gc.trackingAllocator(), entry.key, entry.value);
    }
    return value.Value.initObj(&out.obj);
}

/// Map#transform_keys { |k| ... }: a new Map of the same values, each under what the block
/// gives for its key; a later entry wins a key two give.
pub fn mapTransformKeys(vm: *VM, map: *value.ObjMap, closure: *value.ObjClosure) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const out = try scope.map();
    var walk = try Walk.init(vm, scope, map);
    defer walk.deinit();
    while (walk.next()) |entry| {
        const key, const val = entry;
        var step = HandleScope.init(vm);
        defer step.deinit();
        const new_key = switch (try callBlockHolding(vm, step, val, closure, &.{key})) {
            .broke => |v| return v,
            .value => |v| v,
        };
        vm.push(new_key);
        try out.table.put(vm.gc.trackingAllocator(), new_key, val);
    }
    return value.Value.initObj(&out.obj);
}

pub const methods = [_]common.MethodDef{
    .{ .name = "keys", .func = common.wrapMethod(mapKeys) },
    .{ .name = "values", .func = common.wrapMethod(mapValues) },
    .{ .name = "key?", .func = common.wrapMethod(mapKey) },
    .{ .name = "delete", .func = common.wrapMethod(mapDelete) },
    .{ .name = "each", .func = common.wrapMethod(mapEach) },
    .{ .name = "map", .func = common.wrapMethod(mapMap) },
    .{ .name = "empty?", .func = common.wrapMethod(mapEmpty) },
    .{ .name = "get", .func = common.wrapMethod(mapGet) },
    .{ .name = "merge", .func = common.wrapMethod(mapMerge) },
    .{ .name = "symbolize_keys", .func = common.wrapMethod(mapSymbolizeKeys) },
    .{ .name = "stringify_keys", .func = common.wrapMethod(mapStringifyKeys) },
    .{ .name = "to_a", .func = common.wrapMethod(mapToA) },
    .{ .name = "size", .func = common.wrapMethod(mapSize) },
    .{ .name = "length", .func = common.wrapMethod(mapSize) },
    .{ .name = "fetch", .func = common.wrapMethod(mapFetch) },
    .{ .name = "dig", .func = common.wrapMethod(mapDig) },
    .{ .name = "filter", .func = common.wrapMethod(mapFilter) },
    .{ .name = "reject", .func = common.wrapMethod(mapReject) },
    .{ .name = "transform_values", .func = common.wrapMethod(mapTransformValues) },
    .{ .name = "transform_keys", .func = common.wrapMethod(mapTransformKeys) },
    .{ .name = "count", .func = common.wrapMethod(mapCount) },
    .{ .name = "any?", .func = common.wrapMethod(mapAny) },
    .{ .name = "all?", .func = common.wrapMethod(mapAll) },
    .{ .name = "none?", .func = common.wrapMethod(mapNone) },
    .{ .name = "find", .func = common.wrapMethod(mapFind) },
    .{ .name = "sort_by", .func = common.wrapMethod(mapSortBy) },
    .{ .name = "min_by", .func = common.wrapMethod(mapMinBy) },
    .{ .name = "max_by", .func = common.wrapMethod(mapMaxBy) },
    .{ .name = "sum", .func = common.wrapMethod(mapSum) },
    .{ .name = "group_by", .func = common.wrapMethod(mapGroupBy) },
    .{ .name = "slice", .func = common.wrapMethod(mapSlice) },
    .{ .name = "except", .func = common.wrapMethod(mapExcept) },
};
