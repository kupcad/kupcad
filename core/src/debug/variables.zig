//! The variables of a paused run as a debugger shows them: what is in each scope of a frame,
//! what each value holds, and how it is written. All of it is read from the values as they
//! are; none of it runs the script's code (an object's own `inspect` may raise, loop or
//! print) or builds a shape: what has to be worked out, a Solid's volume, is a `Lazy` entry,
//! computed when asked for (`Paused.compute`).
//!
//! A value is found by its place, "frame 2, local 3, element 5", from the scope inwards at
//! each request: nothing is kept alive for the debugger, and a place that is no more has no
//! value.

const std = @import("std");
const value = @import("../core/value.zig");
const chunk = @import("../vm/chunk.zig");
const VM = @import("../vm/vm.zig").VM;
const Paused = @import("paused.zig").Paused;
const stack = @import("stack.zig");

const Value = value.Value;

/// Bytes of a value written out, and of a String shown: a value of 100 MB is no message.
pub const MAX_SHOWN_BYTES = 1024;
const CUT = "…";
/// What ends a String cut short: its whole length.
const LENGTH_FORMAT = CUT ++ "\" ({d} bytes)";

const AXES = [_][]const u8{ "x", "y", "z" };
const MIN_NAMES = [_][]const u8{ "min x", "min y", "min z" };
const MAX_NAMES = [_][]const u8{ "max x", "max y", "max z" };

pub const Scope = enum {
    /// The frame's own variables.
    locals,
    /// The outer variables its block captures; known in a debug run.
    captured,
    /// The fields of its `self`, an object of the script's.
    self,
    /// The top-level variables of its file.
    globals,
    /// What was made at this pause.
    kept,
};

/// Where a value is: in which scope, and from there the step taken at each level, a child's
/// `at`.
pub const Place = struct {
    scope: Scope,
    /// The frame's index in `vm.frames`.
    frame: usize,
    steps: []const u32 = &.{},
};

/// A measure of a shape that takes a build to know.
pub const Lazy = enum {
    volume,
    surface_area,
    area,
    bbox,
};

pub const Child = struct {
    /// The step to it from what it is in.
    at: u32,
    name: Name,
    content: union(enum) { value: Value, lazy: Lazy },

    pub const Name = union(enum) {
        text: []const u8,
        /// An object's field, by its name without the `@`.
        field: []const u8,
        /// An element's position.
        index: u32,
        /// A Map's key.
        key: Value,

        pub fn write(self: Name, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (self) {
                .text => |text| try writer.writeAll(text),
                .field => |field| try writer.print("@{s}", .{field}),
                .index => |index| try writer.print("[{d}]", .{index}),
                .key => |key| try writeShown(key, writer),
            }
        }
    };
};

/// Some of the children of a value, or of a scope.
pub const Page = struct {
    children: []Child,
    /// How many there are in all.
    total: usize,

    pub fn deinit(self: Page, allocator: std.mem.Allocator) void {
        allocator.free(self.children);
    }
};

/// What is at `place`, from child `first` on, `count` at most; null when `place` is no more.
/// Owned by the caller, its names and values borrowed from the run.
pub fn page(paused: *Paused, allocator: std.mem.Allocator, place: Place, first: usize, count: usize) error{OutOfMemory}!?Page {
    var list: Lister = .{ .allocator = allocator, .first = first, .count = count };
    errdefer list.children.deinit(allocator);
    if (place.steps.len == 0) {
        if (place.frame >= paused.vm.frames.items.len) return null;
        try scopeChildren(paused, place, &list);
    } else {
        try valueChildren(try valueAt(paused, allocator, place) orelse return null, &list);
    }
    return .{ .children = try list.children.toOwnedSlice(allocator), .total = list.total };
}

/// The value at `place`; null when there is none any more, or not one computed yet.
pub fn valueAt(paused: *Paused, allocator: std.mem.Allocator, place: Place) error{OutOfMemory}!?Value {
    const child = try childAt(paused, allocator, place) orelse return null;
    return switch (child.content) {
        .value => |found| found,
        .lazy => null,
    };
}

pub fn childAt(paused: *Paused, allocator: std.mem.Allocator, place: Place) error{OutOfMemory}!?Child {
    if (place.steps.len == 0 or place.frame >= paused.vm.frames.items.len) return null;
    var found: ?Child = null;
    for (place.steps, 0..) |step, level| {
        var list: Lister = .{ .allocator = allocator, .wanted = step };
        defer list.children.deinit(allocator);
        if (level == 0) {
            try scopeChildren(paused, place, &list);
        } else switch (found.?.content) {
            .value => |parent| try valueChildren(parent, &list),
            .lazy => return null,
        }
        if (list.children.items.len == 0) return null;
        found = list.children.items[0];
    }
    return found;
}

pub const Found = struct {
    value: Value,
    scope: Scope,
    /// The step to it in `scope`; null for the scope's own object (`self`), and for a name
    /// no scope lists, a function or a class.
    at: ?u32,
};

/// What `name` is in the frame `frame`, `self`, `@field` or a variable in reach, found as an
/// expression there finds it, nothing evaluated; null for anything else.
pub fn named(paused: *Paused, allocator: std.mem.Allocator, frame_index: usize, name: []const u8) error{OutOfMemory}!?Found {
    const vm = paused.vm;
    if (frame_index >= vm.frames.items.len) return null;
    const frame = &vm.frames.items[frame_index];
    if (std.mem.eql(u8, name, "self")) return .{ .value = stack.receiverOf(vm, frame_index).value() orelse return null, .scope = .self, .at = null };
    if (std.mem.startsWith(u8, name, "@")) return findIn(paused, allocator, .{ .scope = .self, .frame = frame_index }, name);
    for ([_]Scope{ .locals, .captured, .kept, .globals }) |scope| {
        // A variable around the block that it doesn't use: none of the others of its name
        if (scope == .kept) if (stack.infoOf(frame)) |info| if (info.isOuter(name)) return null;
        if (try findIn(paused, allocator, .{ .scope = scope, .frame = frame_index }, name)) |found| return found;
    }
    const global = vm.globalSlot(frame, name) orelse return null;
    return .{ .value = global.*, .scope = .globals, .at = null };
}

fn findIn(paused: *Paused, allocator: std.mem.Allocator, place: Place, name: []const u8) error{OutOfMemory}!?Found {
    const all = (try page(paused, allocator, place, 0, std.math.maxInt(usize))).?;
    defer all.deinit(allocator);
    for (all.children) |child| {
        const matches = switch (child.name) {
            .text => |text| std.mem.eql(u8, text, name),
            .field => |field| std.mem.eql(u8, field, name[1..]) and name[0] == '@',
            .index, .key => false,
        };
        if (matches) return .{ .value = child.content.value, .scope = place.scope, .at = child.at };
    }
    return null;
}

/// The field `name`, without its `@`, of an object of the script's.
pub fn fieldOf(object: Value, name: []const u8) ?Value {
    if (!object.isInstance()) return null;
    const instance = object.asInstance();
    for (instance.class.instance_layout.keys(), 0..) |key, i| {
        if (i >= instance.fields.items.len) break;
        if (std.mem.eql(u8, key.nameChars() orelse continue, name)) return instance.fields.items[i];
    }
    return null;
}

/// How many children `of` has, known without listing them: an Array's elements and a Map's
/// entries (`indexed`), as many as the script likes, or anything else's.
pub fn countOf(of: Value) struct { named: usize, indexed: usize } {
    if (of.isArray()) return .{ .named = 0, .indexed = of.asArray().items.items.len };
    if (of.isMap() or of.isJsonObject()) return .{ .named = 0, .indexed = value.Entries.of(of).count };
    var list: Lister = .{ .allocator = undefined, .count = 0 };
    valueChildren(of, &list) catch unreachable; // it keeps none
    return .{ .named = list.total, .indexed = 0 };
}

/// Writes `shown` as a debugger shows it, in MAX_SHOWN_BYTES and what says it was cut.
pub fn writeShown(shown: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    if (shown.isString()) {
        const chars = shown.asString().chars;
        if (chars.len <= MAX_SHOWN_BYTES) return shown.stringify(true, writer);
        var buf: [6 * MAX_SHOWN_BYTES + 2]u8 = undefined; // each byte escaped, and the quotes
        var quoted: std.Io.Writer = .fixed(&buf);
        value.writeQuoted(&quoted, chars[0..wholeCharacters(chars, MAX_SHOWN_BYTES)]) catch unreachable;
        try writer.writeAll(quoted.buffered()[0 .. quoted.end - 1]);
        return writer.print(LENGTH_FORMAT, .{chars.len});
    }
    var buf: [MAX_SHOWN_BYTES]u8 = undefined;
    var short: std.Io.Writer = .fixed(&buf);
    // Full, it takes no more, so a value is walked no further than what is shown
    const cut = if (shown.stringify(true, &short)) false else |_| true;
    const text = short.buffered();
    try writer.writeAll(if (cut) text[0..wholeCharacters(text, text.len)] else text);
    if (cut) try writer.writeAll(CUT);
}

/// How many of the first `most` bytes of `text` end at a character's end.
pub fn wholeCharacters(text: []const u8, most: usize) usize {
    var end = @min(most, text.len);
    // Back over the character cut: its bytes past the first, then the first
    var back: usize = 0;
    while (back < end and back < 4) : (back += 1) {
        const byte = text[end - 1 - back];
        if (byte & 0xC0 == 0x80) continue;
        const length = std.unicode.utf8ByteSequenceLength(byte) catch return end;
        if (length > back + 1) end -= back + 1;
        return end;
    }
    return end;
}

/// Collects children: those from `first` on, or the one at the step `wanted`.
const Lister = struct {
    allocator: std.mem.Allocator,
    first: usize = 0,
    count: usize = 1,
    wanted: ?u32 = null,
    total: usize = 0,
    children: std.ArrayList(Child) = .empty,

    fn add(self: *Lister, child: Child) error{OutOfMemory}!void {
        defer self.total += 1;
        const taken = if (self.wanted) |step| child.at == step else self.total >= self.first and self.children.items.len < self.count;
        if (taken) try self.children.append(self.allocator, child);
    }

    fn addValue(self: *Lister, at: usize, name: Child.Name, held: Value) error{OutOfMemory}!void {
        try self.add(.{ .at = @intCast(at), .name = name, .content = .{ .value = held } });
    }

    fn addNumber(self: *Lister, at: usize, name: []const u8, number: f64) error{OutOfMemory}!void {
        try self.addValue(at, .{ .text = name }, Value.initNumber(number));
    }

    fn addLazy(self: *Lister, at: usize, lazy: Lazy) error{OutOfMemory}!void {
        try self.add(.{ .at = @intCast(at), .name = .{ .text = @tagName(lazy) }, .content = .{ .lazy = lazy } });
    }
};

fn scopeChildren(paused: *Paused, place: Place, list: *Lister) error{OutOfMemory}!void {
    const vm = paused.vm;
    const frame = &vm.frames.items[place.frame];
    switch (place.scope) {
        .locals => for (stack.localNames(frame), 0..) |name, slot| {
            if (hidden(name) or !stack.declares(frame, slot)) continue;
            try list.addValue(slot, .{ .text = name }, vm.stack[frame.base_slot + slot]);
        },
        .captured => for (stack.capturedNames(frame), 0..) |name, index| {
            if (hidden(name)) continue;
            const upvalue = frame.closure.upvalues[index] orelse continue;
            try list.addValue(index, .{ .text = name }, upvalue.location.*);
        },
        .self => {
            const self = stack.receiverOf(vm, place.frame).value() orelse return;
            if (self.isInstance()) try valueChildren(self, list);
        },
        // A result has no name, and is there for who asks for its slot
        .kept => for (paused.names.items, 0..) |name, slot| {
            if (name == null and list.wanted == null) continue;
            try list.addValue(slot, .{ .text = name orelse "" }, paused.kept(slot).?);
        },
        .globals => try globalChildren(paused, frame, list),
    }
}

fn hidden(name: []const u8) bool {
    return std.mem.eql(u8, name, chunk.NO_NAME);
}

/// A file's top-level variables; the step to each is its name's, which one made while paused
/// doesn't move (Paused.stepOf).
fn globalChildren(paused: *Paused, frame: *const stack.CallFrame, list: *Lister) error{OutOfMemory}!void {
    const all = try topLevel(paused.vm, frame.closure.function.namespace, list.allocator);
    defer list.allocator.free(all);
    for (all) |global| {
        if (global.kind() == .variable) try list.addValue(try paused.stepOf(global.name), .{ .text = global.name }, global.held);
    }
}

/// What a file has given a name to at its top level.
pub const Global = struct {
    /// Borrowed from the run, as `held`.
    name: []const u8,
    held: Value,

    pub const Kind = enum { variable, function, class, module };

    pub fn kind(self: Global) Kind {
        if (self.held.isClass()) return .class;
        if (self.held.isModule()) return .module;
        return if (self.held.isNative() or self.held.isDef()) .function else .variable;
    }

    fn before(_: void, a: Global, b: Global) bool {
        return std.mem.order(u8, a.name, b.name) == .lt;
    }
};

/// The top-level names of the module `namespace` (null for the script) in their order, as
/// their table has none; the caller's to free.
pub fn topLevel(vm: *const VM, namespace: ?*const value.Namespace, allocator: std.mem.Allocator) error{OutOfMemory}![]Global {
    var found: std.ArrayList(Global) = .empty;
    errdefer found.deinit(allocator);
    const names = if (namespace) |module| &module.globals else &vm.globals;
    var it = names.iterator();
    while (it.next()) |entry| {
        // A module's table has its own names alone, the script's the library's too
        if (namespace == null and !vm.script_defined_globals.contains(entry.key_ptr.*)) continue;
        try found.append(allocator, .{ .name = entry.key_ptr.*, .held = entry.value_ptr.* });
    }
    std.mem.sort(Global, found.items, {}, Global.before);
    return found.toOwnedSlice(allocator);
}

/// What a value holds, in order.
fn valueChildren(of: Value, list: *Lister) error{OutOfMemory}!void {
    if (!of.isObject()) return;
    const obj = of.asObj();
    switch (obj.obj_type) {
        .array => {
            const items = of.asArray().items.items;
            if (list.wanted) |step| {
                if (step < items.len) try list.addValue(step, .{ .index = step }, items[step]);
                return;
            }
            const end = @min(items.len, list.first +| list.count);
            for (@min(list.first, items.len)..end) |i| {
                try list.children.append(list.allocator, .{ .at = @intCast(i), .name = .{ .index = @intCast(i) }, .content = .{ .value = items[i] } });
            }
            list.total = items.len;
        },
        .map, .json_object => {
            var entries: value.Entries = .of(of);
            var at: usize = 0;
            while (entries.next()) |entry| : (at += 1) try list.addValue(at, .{ .key = entry.key }, entry.value);
        },
        .instance => {
            const instance = of.asInstance();
            for (instance.class.instance_layout.keys(), 0..) |name, i| {
                if (i >= instance.fields.items.len) break; // the class has had a field since that this one hasn't
                const chars = name.nameChars() orelse continue;
                // A Data's members are read by name, no field of its own in sight
                try list.addValue(i, if (instance.class.is_data) .{ .text = chars } else .{ .field = chars }, instance.fields.items[i]);
            }
        },
        .range => {
            const range = obj.as(value.ObjRange);
            try list.addNumber(0, "first", range.start);
            try list.addNumber(1, "last", range.end);
            try list.addNumber(2, "step", range.step);
        },
        .vector => for (obj.as(value.ObjVector).components(), 0..) |n, i| try list.addNumber(i, AXES[i], n),
        .bbox => {
            const box = obj.as(value.ObjBBox);
            for (MIN_NAMES, box.min, 0..) |name, n, i| try list.addNumber(i, name, n);
            for (MAX_NAMES, box.max, MIN_NAMES.len..) |name, n, i| try list.addNumber(i, name, n);
        },
        .bound_method => try list.addValue(0, .{ .text = "receiver" }, obj.as(value.ObjBoundMethod).receiver),
        .geometry => {
            const solid = obj.as(value.ObjGeometry);
            if (solid.cached_volume) |known| try list.addNumber(0, @tagName(Lazy.volume), known) else try list.addLazy(0, .volume);
            if (solid.cached_surface_area) |known| try list.addNumber(1, @tagName(Lazy.surface_area), known) else try list.addLazy(1, .surface_area);
            try list.addLazy(2, .bbox);
        },
        .cross_section => {
            try list.addLazy(0, .area);
            try list.addLazy(1, .bbox);
        },
        .path => try list.addLazy(0, .bbox),
        .assembly => {
            const assembly = obj.as(value.ObjAssembly);
            try list.addValue(0, .{ .text = "parts" }, Value.initObj(&assembly.parts.obj));
            try list.addLazy(1, .volume);
            try list.addLazy(2, .bbox);
        },
        // Written out whole, or of no script's type
        .string, .symbol, .transform, .closure, .class, .module, .native, .font, .random, .workplane, .function, .upvalue => {},
    }
}
