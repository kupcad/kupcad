//! The VM's runtime values: `Value`, a NaN-boxed 8-byte number, nil, boolean or object
//! pointer, and the heap objects it points to (`ObjString`, `ObjArray`, `ObjClosure`,
//! `ObjClass`, `ObjGeometry`, ...), with number formatting and `Value.stringify` printing.

const std = @import("std");
const hash_seed = @import("hash_seed.zig");
const geom = @import("geometry_handle.zig");
const owned_keys = @import("owned_keys.zig");
const path_mod = @import("path.zig");
const identifier = @import("identifier.zig");
const LineIndex = @import("line_index.zig").LineIndex;
const FrontList = @import("front_list.zig").FrontList;

/// Below this magnitude plain notation prints a long run of zeros (0.0000001), so numbers
/// print in scientific notation instead (1e-7), as in JavaScript.
const MIN_PLAIN_MAGNITUDE = 1e-6;
/// From this magnitude plain notation prints a long digit string (1e300 had 301 digits).
/// It is the first power of ten past 2^53, where f64 stops holding every integer exactly:
/// plain digits above it look exact but aren't (2^60 printed as 1152921504606846976).
/// Ruby and Crystal switch at the same point.
const MAX_PLAIN_MAGNITUDE = 1e16;
/// Past 2^53 a Number no longer holds every whole number: 2^53 + 1 is 2^53.
pub const MAX_EXACT_INT: f64 = 0x1p53;

/// Containers nested deeper than this print as `[...]`; see Printing.
const MAX_STRINGIFY_DEPTH = 256;
/// Two structures nesting (or holding themselves) deeper than this aren't equal (`==`, a
/// Map's keys).
const MAX_EQUALITY_DEPTH: usize = 64;
/// How many pairs of containers a comparison compares before it keeps those it finds equal
/// (Equality): a small one is over before then, and allocates nothing.
const MIN_PAIRS_KEPT = 64;

// --- NaN Tagging Constants ---
const QNAN: u64 = 0x7FFC000000000000;
const SIGN_BIT: u64 = 0x8000000000000000;

const TAG_NIL: u64 = 1;
const TAG_FALSE: u64 = 2;
const TAG_TRUE: u64 = 3;

/// With QNAN, the key of a Map entry `ObjMap.delete` deleted, its place in the table in the
/// bits below: no script value has it (nil, false and true lack it, a number is never QNAN).
const TAG_DELETED: u64 = 1 << 48;

const VAL_NIL: u64 = QNAN | TAG_NIL;
const VAL_FALSE: u64 = QNAN | TAG_FALSE;
const VAL_TRUE: u64 = QNAN | TAG_TRUE;
/// The bits every object's Value has set, its pointer in the bits below them.
const OBJ_PREFIX: u64 = SIGN_BIT | QNAN;
/// The one NaN a number Value holds. Any other NaN may carry payload bits that QNAN
/// tests for (bit 50 is one of them), which made it read as nil, a boolean or a pointer.
const CANONICAL_NAN: u64 = 0x7FF8000000000000;
comptime {
    if (CANONICAL_NAN & QNAN == QNAN) @compileError("the canonical NaN must not look like a tagged value");
}

/// Identifies the specific type of a heap-allocated Object.
pub const ObjType = enum(u8) {
    string,
    symbol,
    native,
    array,
    map,
    json_object,
    function,
    upvalue,
    closure,
    class,
    module,
    instance,
    bound_method,
    range,
    bbox,
    cross_section,
    /// An open 2D path (core/path.zig): lines and arcs from a start.
    path,
    geometry,
    assembly,
    workplane,
    font,
    /// A seeded random number generator (class Random).
    random,
    /// A point or a direction of two or three numbers (class Vector).
    vector,
    /// A 3D affine transform (class Transform).
    transform,
};

/// The Base Header for ALL heap-allocated objects.
pub const Obj = struct {
    obj_type: ObjType,
    is_marked: bool,

    /// The object this header begins: `obj.as(ObjArray)` for one whose obj_type is .array,
    /// which a safe build checks. Every accessor of an object goes through it.
    pub inline fn as(self: *Obj, comptime T: type) *T {
        std.debug.assert(self.obj_type == comptime typeOf(T));
        return @alignCast(@fieldParentPtr("obj", self));
    }

    /// The obj_type of an object of type T.
    fn typeOf(comptime T: type) ObjType {
        return switch (T) {
            ObjString => .string,
            ObjSymbol => .symbol,
            ObjNative => .native,
            ObjArray => .array,
            ObjMap => .map,
            ObjJsonObject => .json_object,
            ObjFunction => .function,
            ObjUpvalue => .upvalue,
            ObjClosure => .closure,
            ObjClass => .class,
            ObjModule => .module,
            ObjInstance => .instance,
            ObjBoundMethod => .bound_method,
            ObjRange => .range,
            ObjBBox => .bbox,
            ObjCrossSection => .cross_section,
            ObjPath => .path,
            ObjGeometry => .geometry,
            ObjAssembly => .assembly,
            ObjWorkplane => .workplane,
            ObjFont => .font,
            ObjRandom => .random,
            ObjVector => .vector,
            ObjTransform => .transform,
            else => @compileError(@typeName(T) ++ " is no object type"),
        };
    }
};

/// A heap-allocated String Object.
pub const ObjString = struct {
    obj: Obj,
    chars: []const u8,
    /// How many characters `chars` is (its bytes, when it isn't valid UTF-8), counted once
    /// when the string is made: `length` and `s[i]` counted the whole text at every call,
    /// so a loop over a long string's characters took a time its length squared.
    length: usize,

    pub const Span = struct { start: usize, end: usize };

    /// How many characters `chars` is: what `length` holds for a string of it.
    pub fn countChars(chars: []const u8) usize {
        return std.unicode.utf8CountCodepoints(chars) catch chars.len;
    }

    /// Whether each of its characters is one byte (ASCII text, or bytes that aren't UTF-8),
    /// so the character at `i` is the byte at `i`.
    fn isByteIndexed(self: *const ObjString) bool {
        return self.length == self.chars.len;
    }

    /// Where a character of a string was last found: what the next read nearby starts from.
    /// A string whose characters aren't a byte each has no table of where they are, so
    /// `s[i]` walked from the start at every call and a loop over a long text's characters
    /// took a time its length squared. Held by whoever reads (the VM keeps one), not by the
    /// string: a table for each would cost every string memory for the few that are read
    /// so. Names a string by its address, so it is dropped before strings are freed.
    pub const Cursor = struct {
        string: ?*const ObjString = null,
        char: usize = 0,
        byte: usize = 0,
    };

    /// The bytes of `count` characters starting at character `first`, cut at its end. At
    /// once when each character is a byte; otherwise found by walking the characters before.
    pub fn span(self: *const ObjString, first: usize, count: usize) Span {
        var cursor: Cursor = .{};
        return self.spanNear(&cursor, first, count);
    }

    /// `span`, found from the nearest of the string's start, its end and where `cursor` last
    /// was in it, and `cursor` left at `first`: reading a text's characters in order, either
    /// way, is a step each.
    pub fn spanNear(self: *const ObjString, cursor: *Cursor, first: usize, count: usize) Span {
        const from = @min(first, self.length);
        const to = from + @min(count, self.length - from);
        if (self.isByteIndexed()) return .{ .start = from, .end = to };
        // Not byte-indexed, so its count succeeded: it is valid UTF-8
        var char: usize = 0;
        var byte: usize = 0;
        if (self.length - from < from) {
            char = self.length;
            byte = self.chars.len;
        }
        if (cursor.string == self and distance(cursor.char, from) < distance(char, from)) {
            char = cursor.char;
            byte = cursor.byte;
        }
        const start = self.walk(byte, char, from);
        cursor.* = .{ .string = self, .char = from, .byte = start };
        return .{ .start = start, .end = self.walk(start, from, to) };
    }

    fn distance(a: usize, b: usize) usize {
        return @max(a, b) - @min(a, b);
    }

    /// The byte character `to` starts at, given that character `char` starts at `byte`.
    fn walk(self: *const ObjString, byte: usize, char: usize, to: usize) usize {
        var at = byte;
        for (char..@max(char, to)) |_| at += std.unicode.utf8ByteSequenceLength(self.chars[at]) catch unreachable;
        for (to..@max(char, to)) |_| {
            at -= 1;
            while (isContinuation(self.chars[at])) at -= 1;
        }
        return at;
    }

    /// Whether `byte` is inside a character of UTF-8, not its first byte.
    fn isContinuation(byte: u8) bool {
        return byte & 0b1100_0000 == 0b1000_0000;
    }
};

pub const ObjSymbol = struct {
    obj: Obj,
    chars: []const u8,
};

pub const ObjArray = struct {
    obj: Obj,
    /// A list that gives and takes at its front as cheaply as at its back: `shift` and
    /// `unshift` moved every item of the Array.
    items: FrontList(Value),
};

/// How a Map finds its keys: as `==` compares them. An Array, a Map, a JsonObject or a Range
/// (comparesByContent) is hashed and compared by what it holds, so `[1, 2]` finds the entry
/// another `[1, 2]` made, and changing a key held changes where it is found; any other value
/// by its bits (a String is interned: its bits are its text).
pub const ValueContext = struct {
    pub fn hash(self: ValueContext, key: Value) u32 {
        _ = self;
        if (!comparesByContent(key)) return @truncate(mixed(key.val));
        var hashing: Hashing = .{};
        defer hashing.deinit();
        return @truncate(hashing.hash(key, MAX_EQUALITY_DEPTH));
    }

    pub fn eql(self: ValueContext, a: Value, b: Value, b_index: usize) bool {
        _ = self;
        _ = b_index;
        return contentEqual(a, b);
    }
};

/// Whether `==` compares `v` by content (an Array, a Map, a JsonObject, a Range, a Vector,
/// a Transform); any other value equals only itself.
pub fn comparesByContent(v: Value) bool {
    return v.isArray() or v.isMap() or v.isJsonObject() or v.isRange() or v.isVector() or v.isTransform() or isDataValue(v);
}

/// Whether `v` is an instance of a Data class (ObjClass.is_data).
pub fn isDataValue(v: Value) bool {
    return v.isInstance() and v.asInstance().class.is_data;
}

/// Whether `a` and `b` are equal as `==` has it: the same value, or containers holding equal
/// values, MAX_EQUALITY_DEPTH deep at most.
pub fn contentEqual(a: Value, b: Value) bool {
    if (a.isEqual(b)) return true;
    if (!comparesByContent(a) or !comparesByContent(b)) return false;
    var equality: Equality = .{};
    defer equality.deinit();
    return equality.equal(a, b, MAX_EQUALITY_DEPTH);
}

/// One comparison of two containers. Once it is large (MIN_PAIRS_KEPT), it keeps the pairs
/// of containers it finds equal that held containers themselves, so a structure that shares
/// its parts is compared once per pair, not once per path to it: `x = [x, x]` twenty-seven
/// times over took 2^27 comparisons (12 s, which no time limit could stop), forty times over
/// longer than anyone waits. A Data value is a container here as an Array is: compared
/// outside the kept pairs, `p = P.new(p, p)` forty times over took as long. A pair it finds unequal ends the comparison. Its memory is its
/// own, from the C allocator: a Map comparing its keys has no VM's at hand. Without room to
/// keep a pair, it compares it again when met again.
const Equality = struct {
    /// The pairs of containers compared so far.
    compared: usize = 0,
    proven: std.AutoHashMapUnmanaged(Pair, void) = .empty,

    const Pair = struct { a: *const Obj, b: *const Obj };

    fn deinit(self: *Equality) void {
        self.proven.deinit(std.heap.c_allocator);
    }

    fn equal(self: *Equality, a: Value, b: Value, depth: usize) bool {
        if (a.isEqual(b)) return true;
        if (!a.isObject() or !b.isObject()) return false;
        if (depth == 0) return false;
        if (a.isRange() and b.isRange()) {
            const x = a.asRange();
            const y = b.asRange();
            return x.start == y.start and x.end == y.end and x.step == y.step and x.is_exclusive == y.is_exclusive;
        }
        // Number for number, as numbers compare (0 equals -0): a Vector of two numbers is
        // none of three, though its third is 0
        if (a.isVector() and b.isVector()) {
            const x = a.asVector();
            const y = b.asVector();
            return x.size == y.size and numbersEqual(&x.c, &y.c);
        }
        if (a.isTransform() and b.isTransform()) return numbersEqual(&a.asTransform().m, &b.asTransform().m);
        // Two Data values of one class, member by member
        const records = isDataValue(a) and isDataValue(b);
        if (records and a.asInstance().class != b.asInstance().class) return false;
        const arrays = a.isArray() and b.isArray();
        if (!records and !arrays and !(a.isMap() and b.isMap()) and !(a.isJsonObject() and b.isJsonObject())) return false;

        const pair: Pair = .{ .a = a.asObj(), .b = b.asObj() };
        if (self.proven.contains(pair)) return true;
        const before = self.compared;
        self.compared += 1;
        const same = if (records)
            self.itemsEqual(a.asInstance().fields.items, b.asInstance().fields.items, depth)
        else if (arrays)
            self.itemsEqual(a.asArray().items.items, b.asArray().items.items, depth)
        else
            self.entriesEqual(.of(a), .of(b), depth);
        // A pair whose items held no containers compares again as fast as it is looked up
        const held_containers = self.compared > before + 1;
        if (same and held_containers and self.compared > MIN_PAIRS_KEPT) self.proven.put(std.heap.c_allocator, pair, {}) catch {};
        return same;
    }

    fn itemsEqual(self: *Equality, xs: []const Value, ys: []const Value, depth: usize) bool {
        if (xs.len != ys.len) return false;
        for (xs, ys) |x, y| {
            if (!self.equal(x, y, depth - 1)) return false;
        }
        return true;
    }

    /// Whether two Maps (or two JsonObjects) hold the same keys with equal values.
    fn entriesEqual(self: *Equality, xs: Entries, ys: Entries, depth: usize) bool {
        if (xs.count != ys.count) return false;
        var it = xs;
        while (it.next()) |x| {
            const y = ys.table.get(x.key) orelse return false;
            if (!self.equal(x.value, y, depth - 1)) return false;
        }
        return true;
    }
};

/// One hashing of a value compared by content (a Map's key): a hash that values
/// `contentEqual` takes for equal share. A container's is of all it holds (a Map's entries
/// in any order, as it compares them), as deep as equality looks; any other value's of its
/// bits. It was of each container's first eight items, four levels deep: keys alike that far
/// shared a hash, so 40,000 of them took `uniq` 37 s inside one call, each compared with
/// every one before it. Once it is large (MIN_PAIRS_KEPT), it keeps the hash of each
/// container that held containers, with the depth it was hashed at (what is past
/// MAX_EQUALITY_DEPTH isn't hashed, as it isn't compared), so a key that shares its parts is
/// hashed once per part, not once per path to it. Its memory is its own, as Equality's.
const Hashing = struct {
    /// The containers hashed so far.
    hashed: usize = 0,
    known: std.AutoHashMapUnmanaged(Met, u64) = .empty,

    const Met = struct { obj: *const Obj, depth: usize };

    fn deinit(self: *Hashing) void {
        self.known.deinit(std.heap.c_allocator);
    }

    fn hash(self: *Hashing, v: Value, depth: usize) u64 {
        if (!comparesByContent(v)) return mixed(v.val);
        if (depth == 0) return 0;
        if (v.isRange()) {
            const r = v.asRange();
            return mixed(@as(u64, @bitCast(r.start)) ^ mixed(@as(u64, @bitCast(r.end)) ^ mixed(@as(u64, @bitCast(r.step)) +% @intFromBool(r.is_exclusive))));
        }
        if (v.isVector()) return numbersHash(v.asVector().size, &v.asVector().c);
        if (v.isTransform()) return numbersHash(0, &v.asTransform().m);

        const met: Met = .{ .obj = v.asObj(), .depth = depth };
        if (self.known.get(met)) |h| return h;
        const before = self.hashed;
        self.hashed += 1;
        const h = if (v.isArray())
            self.itemsHash(v.asArray().items.items.len, v.asArray().items.items, depth)
        else if (isDataValue(v))
            self.itemsHash(@intFromPtr(v.asInstance().class), v.asInstance().fields.items, depth)
        else
            self.entriesHash(.of(v), depth);
        // One whose items held no containers is hashed again as fast as it is looked up
        const held_containers = self.hashed > before + 1;
        if (held_containers and self.hashed > MIN_PAIRS_KEPT) self.known.put(std.heap.c_allocator, met, h) catch {};
        return h;
    }

    fn itemsHash(self: *Hashing, seed: u64, items: []const Value, depth: usize) u64 {
        var h = mixed(seed);
        for (items) |item| h = mixed(h ^ self.hash(item, depth - 1));
        return h;
    }

    /// A sum of the entries' hashes, which their order doesn't change.
    fn entriesHash(self: *Hashing, entries: Entries, depth: usize) u64 {
        var h = mixed(entries.count);
        var it = entries;
        while (it.next()) |entry| h +%= mixed(self.hash(entry.key, depth - 1) ^ (self.hash(entry.value, depth - 1) *% 31));
        return h;
    }
};

fn numbersEqual(xs: []const f64, ys: []const f64) bool {
    for (xs, ys) |x, y| if (x != y) return false;
    return true;
}

/// The hash of `numbers` after `seed`; equal numbers hash alike, 0 as -0.
fn numbersHash(seed: u64, numbers: []const f64) u64 {
    var h = mixed(seed);
    for (numbers) |n| h = mixed(h ^ @as(u64, @bitCast(n + 0.0)));
    return h;
}

/// `x`'s bits spread over the hash (SplitMix64's finalizer): keys close together, 1.0, 2.0
/// and 3.0, hash far apart. From the process's seed (hash_seed.zig): the finalizer runs
/// backwards as easily as forwards, so numbers made to share a slot were a script's to write.
fn mixed(bits: u64) u64 {
    var x = bits ^ hash_seed.get();
    x ^= x >> 30;
    x *%= 0xbf58476d1ce4e5b9;
    x ^= x >> 27;
    x *%= 0x94d049bb133111eb;
    x ^= x >> 31;
    return x;
}

/// Values by Value, in insertion order: a Map's entries, a JsonObject's.
pub const ValueMap = std.array_hash_map.Custom(Value, Value, ValueContext, false);

/// A Map. Deleting an entry leaves it in its place, its key a `Value.deletedKey` (no script
/// value equals it, so no lookup finds it, and a key put again goes last) and its value nil:
/// the entries after it don't move up, which re-hashed each of them. Once the deleted are
/// many, the table is made again without them.
pub const ObjMap = struct {
    obj: Obj,
    /// Every entry, the deleted ones too: look a key up or put one here, but count and walk
    /// the entries with `count` and `entries`.
    table: ValueMap,
    /// How many of `table`'s entries are deleted.
    deleted: usize = 0,
    /// Where its first entry that isn't deleted is (every one before is deleted): a walk
    /// starts there. Taking a Map's first entry and deleting it, as a queue does, passed
    /// every entry deleted before at each take.
    first: usize = 0,
    /// How many walks by position are under way (`beginWalk`): the deleted stay in their
    /// places until the last ends, as dropping them moves the entries a walk has yet to reach.
    walks: u32 = 0,
    /// What each `for` loop walking it by position holds (in a local of its own), and the
    /// Map holds weakly: while there is one the deleted stay in their places, as during a
    /// walk. A `for` loop ends by a `break`, a `return` or an error as well as by running
    /// out, so nothing ends its walk as `endWalk` does: a collection that finds no loop
    /// holding the token takes it away (GC.releaseLoopTokens) and drops the deleted then.
    loop_token: ?*ObjArray = null,

    /// Its deleted entries are dropped once they are this many and outnumber the live ones.
    pub const MIN_DELETED_DROPPED = 8;

    /// How many entries it holds.
    pub fn count(self: *const ObjMap) usize {
        return self.table.count() - self.deleted;
    }

    /// Its entries, in insertion order.
    pub fn entries(self: *const ObjMap) Entries {
        return .{ .table = &self.table, .count = self.count(), .at = self.first };
    }

    /// Deletes `key`'s entry, giving its value; null when it has none.
    pub fn delete(self: *ObjMap, allocator: std.mem.Allocator, key: Value) ?Value {
        const index = self.table.getIndex(key) orelse return null;
        const held = self.table.values()[index];
        self.table.setKey(index, Value.deletedKey(index));
        self.table.values()[index] = Value.initNil();
        self.deleted += 1;
        if (index == self.first) {
            const keys = self.table.keys();
            while (self.first < keys.len and keys[self.first].isDeleted()) self.first += 1;
        }
        self.dropDeletedIfMany(allocator);
        return held;
    }

    /// The positions a walk by position goes over: from `start` up to `end`.
    pub const Positions = struct { start: usize, end: usize };

    /// Begins a walk of its entries by position, giving the positions of those there now:
    /// until `endWalk`, an entry keeps its position (one deleted stays as a deleted one),
    /// and one put is past them. Each `beginWalk` has one `endWalk`.
    pub fn beginWalk(self: *ObjMap) Positions {
        self.walks += 1;
        return .{ .start = self.first, .end = self.table.count() };
    }

    pub fn endWalk(self: *ObjMap, allocator: std.mem.Allocator) void {
        self.walks -= 1;
        self.dropDeletedIfMany(allocator);
    }

    /// Drops the deleted once they outnumber the live ones: so many deletes pay for the
    /// rebuild. Without the memory now, later; and not while something walks it by
    /// position, as dropping them moves the entries the walk has yet to reach.
    pub fn dropDeletedIfMany(self: *ObjMap, allocator: std.mem.Allocator) void {
        if (self.walks > 0 or self.loop_token != null) return;
        if (self.deleted >= MIN_DELETED_DROPPED and self.deleted * 2 > self.table.count()) self.dropDeleted(allocator) catch {};
    }

    fn dropDeleted(self: *ObjMap, allocator: std.mem.Allocator) !void {
        var live: ValueMap = .empty;
        try live.ensureTotalCapacity(allocator, self.count());
        var it = self.entries();
        while (it.next()) |entry| live.putAssumeCapacityNoClobber(entry.key, entry.value);
        self.table.deinit(allocator);
        self.table = live;
        self.deleted = 0;
        self.first = 0;
    }
};

pub const Entry = struct { key: Value, value: Value };

/// A Map's or a JsonObject's entries as scripts see them, in insertion order: a Map's deleted
/// ones left out. A walk reads the table as it goes: it meets an entry put meanwhile, but a
/// delete meanwhile may make the table again, so a walk that runs a script's block walks by
/// position between `ObjMap.beginWalk` and `endWalk` instead (classes/map.zig's Walk).
pub const Entries = struct {
    table: *const ValueMap,
    /// How many there are.
    count: usize,
    at: usize = 0,

    /// Those of `v`, a Map or a JsonObject.
    pub fn of(v: Value) Entries {
        if (v.isMap()) return v.asMap().entries();
        const table = &v.asJsonObject().map;
        return .{ .table = table, .count = table.count() };
    }

    pub fn next(self: *Entries) ?Entry {
        const keys = self.table.keys();
        while (self.at < keys.len) {
            const i = self.at;
            self.at += 1;
            if (!keys[i].isDeleted()) return .{ .key = keys[i], .value = self.table.values()[i] };
        }
        return null;
    }
};

/// A JSON object `import_json` read (class JsonObject): read-only, its keys Strings as the
/// file has them, each found by that String or by the Symbol of the same name
/// (VM.jsonObjectGet). `source` (the file) and `path` (where in it, as `gears[0]`; empty
/// for the file's own object) are for the errors `fetch` and `dig` raise.
pub const ObjJsonObject = struct {
    obj: Obj,
    map: ValueMap,
    source: *ObjString,
    path: *ObjString,
};

pub const ObjFunction = struct {
    obj: Obj,
    arity: u8,
    upvalue_count: u16,
    local_count: usize,
    splat_pos: ?u8,
    chunk: ?*anyopaque, // Pointer to chunk.Chunk (avoids circular dependency)
    name: ?*ObjString,
    owns_chunk: bool,
    /// A lambda or block: a value, called with `.call(...)`. A `def` is called by name.
    is_lambda: bool,
    /// A `def`. Neither this nor `is_lambda`: a script's or module's top-level code.
    is_method: bool,
    /// A `private def`: only the instance itself, or code of its class, may call it
    /// (VM.privateCallAllowed). The method said so by the name it was stored under
    /// ("@private:name"), beside any public one of its name: a method made private again
    /// left the public one to be called, and every call searched for both names.
    is_private: bool,
    /// Positional parameters without a default: the fewest arguments a def accepts.
    min_args: u8,
    /// Declares keyword parameters or `**opts`: the slot after the positionals (the last
    /// of `arity`) holds the call's keyword Map.
    has_kwargs: bool,
    /// Top-level scope this function's global reads/writes go to: null for the main
    /// script (VM.globals), otherwise the namespace of the imported module it came from.
    namespace: ?*Namespace,
};

/// The top-level variables of one imported module. Each module gets its own, so its
/// top-level names never leak into (or get overwritten by) the importer: only exported
/// names cross files. Owned by the VM (VM.module_namespaces), which the collector frees one
/// from once no function of its module lives and its import isn't running.
pub const Namespace = struct {
    globals: std.StringHashMapUnmanaged(Value) = .empty,
    /// The path the module was imported by, owned: a backtrace names it for its frames.
    path: []const u8 = "",
    /// Reached by the collection running: a live function is of its module, or it is pinned.
    is_marked: bool = false,
    /// Its import is running (compiled into, then run): kept though no function of it lives yet.
    pinned: bool = false,
    /// Where its source's lines start, owned (its `source` is empty: the text is gone once
    /// it is compiled), so what its code warns of is placed in it, not at its importer's call.
    line_index: ?LineIndex = null,

    pub fn define(self: *Namespace, allocator: std.mem.Allocator, name: []const u8, val: Value) !void {
        (try owned_keys.getOrPutOwned(&self.globals, allocator, name)).value_ptr.* = val;
    }

    pub fn remove(self: *Namespace, allocator: std.mem.Allocator, name: []const u8) void {
        const kv = self.globals.fetchRemove(name) orelse return;
        allocator.free(kv.key);
    }

    pub fn deinit(self: *Namespace, allocator: std.mem.Allocator) void {
        owned_keys.deinit(&self.globals, allocator, .borrowed);
        allocator.free(self.path);
        if (self.line_index) |li| li.deinit(allocator);
    }
};

pub const ObjUpvalue = struct {
    obj: Obj,
    location: *Value, // Points to the stack initially
    closed: Value, // Holds the value once it escapes the stack
    next: ?*ObjUpvalue,
};

pub const ObjClosure = struct {
    obj: Obj,
    function: *ObjFunction,
    upvalues: [*]?*ObjUpvalue,
    /// A method's: the class it was defined in (set when `def` binds it), so `super`
    /// starts above that class and a private call is allowed from inside it.
    home_class: ?*ObjClass,
    /// A block's or lambda's: the method it was written in (null at top level), and that
    /// method's receiver and block, so `yield`, `super`, `self` and a private call inside
    /// the block mean what they mean in the method. They used to read the block's own
    /// frame, where slot 0 is the block and the block slot is empty.
    home: ?*ObjClosure,
    home_self: Value,
    home_block: Value,
};

pub const ObjClass = struct {
    obj: Obj,
    name: *ObjString,
    superclass: ?*ObjClass = null,
    methods: std.array_hash_map.Custom(Value, Value, ValueContext, false),
    class_methods: std.array_hash_map.Custom(Value, Value, ValueContext, false),
    class_fields: std.array_hash_map.Custom(Value, Value, ValueContext, false),
    included_modules: std.ArrayList(*ObjModule),
    instance_layout: std.array_hash_map.Custom(Value, usize, ValueContext, false),
    /// The class of a built-in kind of value (Array, Number, NilClass, Proc, ...), made by
    /// literals and methods, not by `.new`: a generic instance of it is no such value (it
    /// used to be: `Array.new` was an empty object, not an Array). Such a class may still
    /// define a `new` class method of its own.
    is_value_class: bool = false,
    /// A record class `Data.define` made, or a subclass of one: its members are its
    /// `instance_layout`, in order, its instances are compared and hashed by them (`==`, a
    /// Map key) and never changed once made.
    is_data: bool = false,
};

pub const ObjModule = struct {
    obj: Obj,
    name: *ObjString,
    methods: std.array_hash_map.Custom(Value, Value, ValueContext, false),
    /// The file whose exports these are, as op_import read it (null for a script's own
    /// `module M`), for the error about a name it doesn't export.
    exports_of: ?*ObjString = null,
};

pub const ObjInstance = struct {
    obj: Obj,
    class: *ObjClass,
    fields: std.ArrayList(Value),
};

pub const ObjBoundMethod = struct {
    obj: Obj,
    receiver: Value,
    method: Value,
};

/// Formats a script number for anything a user reads (puts, to_s, interpolation, error
/// messages): `NaN`, `Infinity` and `-Infinity` for non-finite values, as Ruby spells them,
/// otherwise `{d}`. Plain `{d}` prints the NaN's sign bit, which is platform-dependent
/// (`inf - inf` is `nan` on ARM but `-nan` on x86), so output differed between machines.
pub fn fmtNumber(n: f64) NumberFormat {
    return .{ .n = n };
}

/// `%` as in Ruby: floored, so the result takes the divisor's sign (7 % -3 is -2, -7 % 3
/// is 2). Shared by the VM and the compiler's constant folding. Zig's @mod on floats
/// gave 7 % -3 = 1.
pub fn flooredMod(a: f64, b: f64) f64 {
    // Whole numbers, as most `%` are, in integers: a float remainder is a libm call. Within
    // 2^53 both are exact as integers and give what the float remainder gives
    if (b > 0 and b <= MAX_EXACT_INT and @abs(a) <= MAX_EXACT_INT and @trunc(a) == a and @trunc(b) == b) {
        return @floatFromInt(@mod(@as(i64, @intFromFloat(a)), @as(i64, @intFromFloat(b))));
    }
    const r = @rem(a, b);
    return if (r != 0 and (r < 0) != (b < 0)) r + b else r;
}

pub const NumberFormat = struct {
    n: f64,

    pub fn format(self: NumberFormat, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (std.math.isNan(self.n)) return w.writeAll("NaN");
        if (std.math.isInf(self.n)) return w.writeAll(if (self.n > 0) "Infinity" else "-Infinity");
        const mag = @abs(self.n);
        if (mag != 0.0 and (mag < MIN_PLAIN_MAGNITUDE or mag >= MAX_PLAIN_MAGNITUDE)) return w.print("{e}", .{self.n});
        return w.print("{d}", .{self.n});
    }
};

pub const ObjRange = struct {
    obj: Obj,
    start: f64,
    end: f64,
    step: f64,
    is_exclusive: bool,

    /// Whether `n` lies between its ends, on a step or not: `include?` and `case`/`when`.
    pub fn covers(self: *const ObjRange, n: f64) bool {
        return n >= self.start and if (self.is_exclusive) n < self.end else n <= self.end;
    }
};

pub const GeometryState = union(enum) {
    symbolic: geom.DAGNodeIndex,
    concrete: geom.GeometryHandle,
};

pub const BBox = struct {
    min_x: f64,
    min_y: f64,
    min_z: f64,
    max_x: f64,
    max_y: f64,
    max_z: f64,
};

pub const ObjWorkplane = struct {
    obj: Obj,
    parent: *ObjGeometry,
    origin: [3]f64,
    normal: [3]f64,
};

/// The Hybrid ARC-managed Geometry Object.
pub const ObjGeometry = struct {
    obj: Obj, // Must be first field for safe casting

    // The DAG root index representing how this geometry was formed.
    // We retain this permanently so we can always append to it later.
    dag_idx: geom.DAGNodeIndex,

    // Optional memoized properties populated via JIT evaluation
    cached_handle: ?geom.GeometryHandle = null,
    cached_bbox: ?BBox = null,
    /// Its volume and surface area, measured once: the handle never changes, and each call
    /// went over every triangle (150 µs at 300k).
    cached_volume: ?f64 = null,
    cached_surface_area: ?f64 = null,

    pub fn isConcrete(self: *const ObjGeometry) bool {
        return self.cached_handle != null;
    }
};

pub const ObjCrossSection = struct {
    obj: Obj,
    dag_idx: u32,
};

/// A Path: open 2D geometry, its segments owned by the GC's tracking allocator, with the
/// name and material it carries for a drawing (as a Sketch's `named` and `material`).
pub const ObjPath = struct {
    obj: Obj,
    start: [2]f64,
    segments: []path_mod.Segment,
    name: ?*ObjString,
    /// The material's index in the VM's, or null.
    material_id: ?u32,

    pub fn end(self: *const ObjPath) [2]f64 {
        return path_mod.endOf(self.start, self.segments);
    }
};

pub const ObjAssembly = struct {
    obj: Obj,
    name: *ObjString,
    parts: *ObjArray,
    /// How deep it nests (itself 1), and how many Solids it places, an assembly in it
    /// counted each time it is placed: measured once, when it is made, from its parts'.
    size: AssemblySize,
};

pub const AssemblySize = struct { depth: u16, solids: u64 };

/// A font file a script imported (`import label from "./Inter.ttf"`, class Font), for
/// `text(font:)`: its bytes as read, owned and counted against the VM's memory, which a
/// face is parsed from at each use (a face borrows them), and its name, the font's own.
pub const ObjFont = struct {
    obj: Obj,
    bytes: []u8,
    name: *ObjString,
};

/// A random number generator a script made (`Random.new(seed)`, class Random): SplitMix64's
/// state, and the seed it started from (stdlib/classes/random.zig).
pub const ObjRandom = struct {
    obj: Obj,
    seed: f64,
    state: u64,
};

/// Signature for all Native CAD Built-ins. Takes an opaque VM pointer to avoid circular
/// imports. Most natives are typed Zig functions turned into this by stdlib/classes/common.zig.
pub const NativeFn = *const fn (vm: *anyopaque, args: NativeArgs) anyerror!Value;

/// A native call's arguments, on the VM stack: `count` values at `ptr`, the receiver (or
/// callee) just below at `ptr[-1]`, and the call's block last when `has_block` (see
/// chunk.CallFlags) — a lambda passed as an ordinary argument is never taken for it.
pub const NativeArgs = struct {
    ptr: [*]Value,
    count: u8,
    has_block: bool = false,
    /// The native's script name, for error messages.
    name: []const u8,

    pub fn receiver(self: NativeArgs) Value {
        return (self.ptr - 1)[0];
    }

    /// The arguments without the block.
    pub fn positional(self: NativeArgs) []Value {
        return self.ptr[0 .. self.count - @intFromBool(self.has_block)];
    }

    pub fn block(self: NativeArgs) ?*ObjClosure {
        return if (self.has_block) self.ptr[self.count - 1].asClosure() else null;
    }
};

pub const ObjNative = struct {
    obj: Obj,
    function: NativeFn,
    /// The name scripts call it by (static: names come from the stdlib tables).
    name: []const u8,
};

pub const ObjBBox = struct {
    obj: Obj,
    min: [3]f64,
    max: [3]f64,
};

/// A Vector: a point or a direction, never changed once made. A 2D one (`size` 2) lies in
/// the XY plane: its `c[2]` is 0.
pub const ObjVector = struct {
    obj: Obj,
    c: [3]f64,
    /// 2 or 3: how many numbers it was made of.
    size: u8,

    /// Its numbers: two or three.
    pub fn components(self: *const ObjVector) []const f64 {
        return self.c[0..self.size];
    }
};

/// A Transform: a 3D affine transform, never changed once made (core/affine3.zig's
/// Matrix: 3×4, flat and column-major).
pub const ObjTransform = struct {
    obj: Obj,
    m: [12]f64,
};

/// A completely unboxed, 8-byte value payload.
pub const Value = packed struct {
    val: u64,

    // --- Constructors ---

    pub inline fn initNumber(num: f64) Value {
        // Every NaN is the canonical one (see CANONICAL_NAN).
        if (std.math.isNan(num)) return .{ .val = CANONICAL_NAN };
        // Normalize -0.0 to +0.0 to protect Map invariants
        const normalized: f64 = if (num == 0.0) 0.0 else num;
        return .{ .val = @bitCast(normalized) };
    }

    pub inline fn initNil() Value {
        return .{ .val = VAL_NIL };
    }

    pub inline fn initBool(b: bool) Value {
        return .{ .val = if (b) VAL_TRUE else VAL_FALSE };
    }

    pub inline fn initObj(obj: *Obj) Value {
        // Embed the pointer (32-bit in WASM, 48-bit on Desktop) into the 52-bit mantissa space
        const address: u64 = @intFromPtr(obj);
        // An address reaching the prefix's bits (50 and up) would lose them in `asObj`: no
        // target gives one out, and a tagged pointer (ARM's top byte) would
        std.debug.assert(address & OBJ_PREFIX == 0);
        return .{ .val = OBJ_PREFIX | address };
    }

    pub inline fn initGeometry(geom_obj: *ObjGeometry) Value {
        return initObj(&geom_obj.obj);
    }

    pub inline fn initCrossSection(cs: *ObjCrossSection) Value {
        return initObj(&cs.obj);
    }

    pub inline fn initWorkplane(wp: *ObjWorkplane) Value {
        return initObj(&wp.obj);
    }

    // --- Type Checkers ---

    pub inline fn isNumber(self: Value) bool {
        // If it isn't completely matching the QNAN mask, it's a valid IEEE float!
        return (self.val & QNAN) != QNAN;
    }

    pub inline fn isNil(self: Value) bool {
        return self.val == VAL_NIL;
    }

    pub inline fn isBool(self: Value) bool {
        return self.val == VAL_TRUE or self.val == VAL_FALSE;
    }

    pub inline fn isObject(self: Value) bool {
        // Check if the Sign Bit and QNAN bits are set, indicating a Heap Pointer
        return (self.val & OBJ_PREFIX) == OBJ_PREFIX;
    }

    pub inline fn isMap(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .map;
    }

    pub inline fn isJsonObject(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .json_object;
    }

    pub inline fn isFunction(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .function;
    }

    pub inline fn isRange(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .range;
    }

    pub inline fn isGeometry(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .geometry;
    }
    pub inline fn isCrossSection(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .cross_section;
    }
    pub inline fn isPath(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .path;
    }
    pub inline fn isInstance(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .instance;
    }
    pub inline fn isClass(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .class;
    }
    pub inline fn isModule(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .module;
    }
    pub inline fn isClosure(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .closure;
    }

    /// Whether it is a `def`, which its bare name calls; a lambda or a block is a value. So
    /// is a def's own, held by another name (`step = make`): what a name is isn't said by this
    /// alone (VM.nameTopLevel).
    pub fn isDef(self: Value) bool {
        return self.isClosure() and self.asClosure().function.is_method;
    }
    pub inline fn isNative(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .native;
    }
    pub inline fn isArray(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .array;
    }
    pub inline fn isString(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .string;
    }
    pub inline fn isSymbol(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .symbol;
    }
    pub inline fn isBBox(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .bbox;
    }
    pub inline fn isVector(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .vector;
    }
    pub inline fn isTransform(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .transform;
    }
    pub inline fn isAssembly(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .assembly;
    }
    pub inline fn isFont(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .font;
    }
    pub inline fn isRandom(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .random;
    }
    pub inline fn isBoundMethod(self: Value) bool {
        return self.isObject() and self.asObj().obj_type == .bound_method;
    }

    // --- Data Extractors ---

    pub inline fn asNumber(self: Value) f64 {
        std.debug.assert(self.isNumber());
        return @bitCast(self.val);
    }

    pub inline fn asBool(self: Value) bool {
        std.debug.assert(self.isBool());
        return self.val == VAL_TRUE;
    }

    pub inline fn asObj(self: Value) *Obj {
        std.debug.assert(self.isObject());
        // Mask out the OBJ_PREFIX bits to reveal the raw memory pointer
        const ptr_val = self.val & ~OBJ_PREFIX;
        // Explicitly cast to `usize` so WASM32 safely accepts it
        return @ptrFromInt(@as(usize, @intCast(ptr_val)));
    }

    pub inline fn asGeometry(self: Value) *ObjGeometry {
        return self.asObj().as(ObjGeometry);
    }
    pub inline fn asCrossSection(self: Value) *ObjCrossSection {
        return self.asObj().as(ObjCrossSection);
    }
    pub inline fn asPath(self: Value) *ObjPath {
        return self.asObj().as(ObjPath);
    }
    pub inline fn asInstance(self: Value) *ObjInstance {
        return self.asObj().as(ObjInstance);
    }
    pub inline fn asClass(self: Value) *ObjClass {
        return self.asObj().as(ObjClass);
    }
    pub inline fn asModule(self: Value) *ObjModule {
        return self.asObj().as(ObjModule);
    }
    pub inline fn asClosure(self: Value) *ObjClosure {
        return self.asObj().as(ObjClosure);
    }
    pub inline fn asNative(self: Value) *ObjNative {
        return self.asObj().as(ObjNative);
    }
    pub inline fn asArray(self: Value) *ObjArray {
        return self.asObj().as(ObjArray);
    }
    pub inline fn asMap(self: Value) *ObjMap {
        return self.asObj().as(ObjMap);
    }
    pub inline fn asJsonObject(self: Value) *ObjJsonObject {
        return self.asObj().as(ObjJsonObject);
    }
    pub inline fn asString(self: Value) *ObjString {
        return self.asObj().as(ObjString);
    }
    pub inline fn asSymbol(self: Value) *ObjSymbol {
        return self.asObj().as(ObjSymbol);
    }
    /// The text of a String or a Symbol, which a script writes a name as either way
    /// (`halign: :center` or `"center"`); null for any other value.
    pub fn nameChars(self: Value) ?[]const u8 {
        if (self.isString()) return self.asString().chars;
        if (self.isSymbol()) return self.asSymbol().chars;
        return null;
    }
    pub inline fn asFunction(self: Value) *ObjFunction {
        return self.asObj().as(ObjFunction);
    }

    pub inline fn asRange(self: Value) *ObjRange {
        return self.asObj().as(ObjRange);
    }

    pub inline fn asBBox(self: Value) *ObjBBox {
        return self.asObj().as(ObjBBox);
    }

    pub inline fn asVector(self: Value) *ObjVector {
        return self.asObj().as(ObjVector);
    }

    pub inline fn asTransform(self: Value) *ObjTransform {
        return self.asObj().as(ObjTransform);
    }

    pub inline fn asAssembly(self: Value) *ObjAssembly {
        return self.asObj().as(ObjAssembly);
    }

    pub inline fn asFont(self: Value) *ObjFont {
        return self.asObj().as(ObjFont);
    }

    pub inline fn asRandom(self: Value) *ObjRandom {
        return self.asObj().as(ObjRandom);
    }

    pub inline fn asBoundMethod(self: Value) *ObjBoundMethod {
        return self.asObj().as(ObjBoundMethod);
    }

    // --- Operations & Equality ---

    /// The key of the deleted entry at `index` of a Map's table (ObjMap.delete): unique in it.
    pub fn deletedKey(index: usize) Value {
        std.debug.assert(index < TAG_DELETED);
        return .{ .val = QNAN | TAG_DELETED | index };
    }

    pub inline fn isDeleted(self: Value) bool {
        return self.val & (SIGN_BIT | QNAN | TAG_DELETED) == QNAN | TAG_DELETED;
    }

    pub inline fn isEqual(self: Value, other: Value) bool {
        // Direct register comparison for fast-path equality!
        // Handles interned Strings, Symbols, Booleans, Nils, and exact Object instances in O(1).
        if (self.val == other.val) return true;

        // Fallback for IEEE 754 float nuances (+0.0 == -0.0)
        if (self.isNumber() and other.isNumber()) {
            return self.asNumber() == other.asNumber();
        }
        return false;
    }

    pub inline fn isFalsey(self: Value) bool {
        return self.isNil() or (self.isBool() and !self.asBool());
    }

    pub fn stringify(self: Value, is_inspect: bool, writer: *std.Io.Writer) !void {
        return self.stringifyNested(is_inspect, writer, null);
    }

    fn stringifyNested(self: Value, is_inspect: bool, writer: *std.Io.Writer, up: ?*const Printing) !void {
        if (self.isNumber()) {
            try writer.print("{f}", .{fmtNumber(self.asNumber())});
        } else if (self.isBool()) {
            try writer.writeAll(if (self.asBool()) "true" else "false");
        } else if (self.isNil()) {
            try writer.writeAll("nil");
        } else if (self.isObject()) {
            const obj = self.asObj();
            switch (obj.obj_type) {
                .string => {
                    const str_obj = obj.as(ObjString);
                    if (is_inspect) {
                        try writeQuoted(writer, str_obj.chars);
                    } else {
                        try writer.writeAll(str_obj.chars);
                    }
                },
                .symbol => {
                    // As in Ruby: `:name` when inspected, the bare name otherwise (puts,
                    // interpolation, join), which used to keep the colon too. A name `:name`
                    // wouldn't read back as is quoted, `:"a b"`; it was `:a b`.
                    const sym = obj.as(ObjSymbol);
                    if (!is_inspect) return writer.writeAll(sym.chars);
                    try writer.writeAll(":");
                    if (identifier.isBareSymbol(sym.chars)) try writer.writeAll(sym.chars) else try writeQuoted(writer, sym.chars);
                },
                .array => {
                    const arr = obj.as(ObjArray);
                    const here = Printing.enter(up, obj) orelse return writer.writeAll("[...]");
                    try writer.writeAll("[");
                    for (arr.items.items, 0..) |item, i| {
                        if (i > 0) try writer.writeAll(", ");
                        try item.stringifyNested(true, writer, &here); // Force inspect mode for nested items
                    }
                    try writer.writeAll("]");
                },
                // A JsonObject as a Map of its entries: `{"teeth" => 12}`
                .map, .json_object => try writeEntries(.of(self), writer, Printing.enter(up, obj) orelse return writer.writeAll("{...}")),
                .class => {
                    const cls = obj.as(ObjClass);
                    try writer.writeAll(cls.name.chars); // `puts 5.class` prints Number, as in Ruby
                },
                // By its name, as a class (`Fasteners`, `Hw::Std`): it was <Object>
                .module => try writer.writeAll(obj.as(ObjModule).name.chars),
                .instance => {
                    const inst = obj.as(ObjInstance);
                    if (!inst.class.is_data) return writer.print("#<{s}>", .{inst.class.name.chars});
                    // As Ruby prints one: `#<data Point x=1, y=2>`, members inspected
                    const here = Printing.enter(up, obj) orelse return writer.print("#<data {s} ...>", .{inst.class.name.chars});
                    try writer.writeAll("#<data");
                    if (inst.class.name.chars.len > 0) try writer.print(" {s}", .{inst.class.name.chars});
                    for (inst.class.instance_layout.keys(), 0..) |member, i| {
                        try writer.print("{s} {s}=", .{ if (i == 0) "" else ",", member.asString().chars });
                        const field = if (i < inst.fields.items.len) inst.fields.items[i] else Value.initNil();
                        try field.stringifyNested(true, writer, &here);
                    }
                    try writer.writeAll(">");
                },
                // By their classes, as an instance is (`#<Gear>`): they were <Function>
                // and <Bound Method>, which named no class a script knows
                .closure, .function => try writer.writeAll("#<Proc>"),
                .native => try writer.writeAll("<Native Function>"),
                .bound_method => {
                    // The method it is bound to, as an error names it: `Array#size`, `Gear#teeth`
                    const method = obj.as(ObjBoundMethod).method;
                    if (method.isNative()) {
                        try writer.print("#<Method {s}>", .{method.asNative().name});
                    } else if (method.isClosure() and method.asClosure().function.name != null) {
                        const closure = method.asClosure();
                        const name = closure.function.name.?.chars;
                        if (closure.home_class) |class| try writer.print("#<Method {s}#{s}>", .{ class.name.chars, name }) else try writer.print("#<Method {s}>", .{name});
                    } else {
                        try writer.writeAll("#<Method>");
                    }
                },
                .range => {
                    const r = obj.as(ObjRange);
                    const op_str = if (r.is_exclusive) "..." else "..";
                    try writer.print("{f}{s}{f}", .{ fmtNumber(r.start), op_str, fmtNumber(r.end) });
                },
                // Its class alone: what it measures is the kernel's to work out, which
                // printing it mustn't start
                .geometry => try writer.writeAll("#<Solid>"),
                .cross_section => try writer.writeAll("#<Sketch>"),
                .path => {
                    const p = obj.as(ObjPath);
                    const end = p.end();
                    try writer.print("#<Path {d} segment{s} from [{f}, {f}] to [{f}, {f}]>", .{ p.segments.len, if (p.segments.len == 1) "" else "s", fmtNumber(p.start[0]), fmtNumber(p.start[1]), fmtNumber(end[0]), fmtNumber(end[1]) });
                },
                .assembly => {
                    const assembly = obj.as(ObjAssembly);
                    const count = assembly.parts.items.items.len;
                    try writer.print("#<Assembly {s}, {d} part{s}>", .{ assembly.name.chars, count, if (count == 1) "" else "s" });
                },
                .workplane => try writer.writeAll("<Workplane>"),
                // puts and interpolation give its name, inspect says what it is too
                .font => {
                    const name = obj.as(ObjFont).name.chars;
                    if (is_inspect) try writer.print("#<Font {s}>", .{name}) else try writer.writeAll(name);
                },
                .random => try writer.print("#<Random seed: {f}>", .{fmtNumber(obj.as(ObjRandom).seed)}),
                .bbox => {
                    const bx = obj.as(ObjBBox);
                    const f = fmtNumber;
                    try writer.print("BoundingBox(min: [{f}, {f}, {f}], max: [{f}, {f}, {f}])", .{ f(bx.min[0]), f(bx.min[1]), f(bx.min[2]), f(bx.max[0]), f(bx.max[1]), f(bx.max[2]) });
                },
                .vector => {
                    const v = obj.as(ObjVector);
                    try writer.writeAll("Vector(");
                    for (v.components(), 0..) |n, i| try writer.print("{s}{f}", .{ if (i == 0) "" else ", ", fmtNumber(n) });
                    try writer.writeAll(")");
                },
                .transform => {
                    try writer.writeAll("Transform(");
                    for (obj.as(ObjTransform).m, 0..) |n, i| try writer.print("{s}{f}", .{ if (i == 0) "" else ", ", fmtNumber(n) });
                    try writer.writeAll(")");
                },
                else => try writer.writeAll("<Object>"),
            }
        }
    }
};

/// A Map's entries in braces, as written in a script: `{x: 1}` for a Symbol key,
/// `{"x" => 1}` otherwise. `here` is the Map being printed.
fn writeEntries(entries: Entries, writer: *std.Io.Writer, here: Printing) std.Io.Writer.Error!void {
    try writer.writeAll("{");
    var it = entries;
    var first = true;
    while (it.next()) |entry| : (first = false) {
        const key = entry.key;
        const v = entry.value;
        if (!first) try writer.writeAll(", ");
        // `k: 1` as a script writes it; a Symbol that isn't a name keeps `=>` (`:"a b" => 1`)
        if (key.isSymbol() and identifier.isLabelName(key.asSymbol().chars)) {
            try writer.print("{s}: ", .{key.asSymbol().chars});
        } else {
            try key.stringifyNested(true, writer, &here);
            try writer.writeAll(" => ");
        }
        try v.stringifyNested(true, writer, &here);
    }
    try writer.writeAll("}");
}

/// The containers being printed, outermost first, so one that holds itself (directly or
/// through others) prints as `[...]` / `{...}`, as in Ruby: it recursed off the native
/// stack. Nesting past MAX_STRINGIFY_DEPTH prints the same, for the same reason.
const Printing = struct {
    obj: *const Obj,
    up: ?*const Printing,
    depth: u32,

    /// Null when `obj` is already being printed, or the nesting is too deep.
    fn enter(up: ?*const Printing, obj: *const Obj) ?Printing {
        const depth = if (up) |u| u.depth + 1 else 1;
        if (depth > MAX_STRINGIFY_DEPTH) return null;
        var cur = up;
        while (cur) |p| : (cur = p.up) {
            if (p.obj == obj) return null;
        }
        return .{ .obj = obj, .up = up, .depth = depth };
    }
};

/// `s` as a script writes it: quoted, with the lexer's escapes for `"`, `\`, `#{` and
/// control characters (`inspect` wrote the bytes raw, so `"say \"hi\""` came out as
/// `"say "hi""`). A control character the lexer has no escape for is shown as `\xHH`.
pub fn writeQuoted(writer: *std.Io.Writer, s: []const u8) !void {
    try writer.writeByte('"');
    for (s, 0..) |c, i| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\t' => try writer.writeAll("\\t"),
            '\r' => try writer.writeAll("\\r"),
            0x0c => try writer.writeAll("\\f"),
            0x0b => try writer.writeAll("\\v"),
            0x08 => try writer.writeAll("\\b"),
            0x07 => try writer.writeAll("\\a"),
            0x1b => try writer.writeAll("\\e"),
            0 => try writer.writeAll("\\0"),
            '#' => try writer.writeAll(if (i + 1 < s.len and s[i + 1] == '{') "\\#" else "#"),
            else => if (c < 0x20 or c == 0x7f) try writer.print("\\x{X:0>2}", .{c}) else try writer.writeByte(c),
        }
    }
    try writer.writeByte('"');
}

/// A dynamic array of Values (used for the VM Stack and constants arrays).
pub const ValueArray = std.ArrayList(Value);
