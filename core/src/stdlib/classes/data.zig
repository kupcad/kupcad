//! Data, Ruby's record class: `Data.define(:x, :y)` makes a class of values with those
//! members, given all at once (`Point.new(1, 2)`, `Point.new(x: 1, y: 2)`), read by name
//! (`p.x`), compared and hashed by them, and never changed once made: `with(y: 3)` makes a
//! changed copy. The members are the class's fields (ObjClass.instance_layout, `is_data`):
//! the VM reads them as it reads any field, refuses to set one (FrozenError), and value.zig
//! compares, hashes and prints them.

const std = @import("std");
const value = @import("../../core/value.zig");
const identifier = @import("../../core/identifier.zig");
const VM = @import("../../vm/vm.zig").VM;
const HandleScope = @import("../../vm/scope.zig").HandleScope;
const common = @import("common.zig");

/// What a Data class is called in messages: its name, or what made it when it has none yet.
fn nameOf(class: *const value.ObjClass) []const u8 {
    return if (class.name.chars.len > 0) class.name.chars else "Data";
}

/// The class's members, Strings in order.
fn membersOf(class: *const value.ObjClass) []const value.Value {
    return class.instance_layout.keys();
}

/// Data.define(*members): a new record class with these members (Symbols or Strings, each a
/// lower-case name, none twice). It is nameless until a constant is set to it.
pub fn dataDefine(vm: *VM, receiver: value.Value, names: []const value.Value) !value.Value {
    const data = vm.classes.get(.data).?;
    if (receiver.asClass() != data) return vm.fail(.NoMethodError, "define is Data's: Data.define(:a, :b) makes a record class", .{});
    for (names, 0..) |name, i| {
        const chars = name.nameChars() orelse return vm.fail(.TypeError, "Data.define takes Symbols, got {s} for member {d}", .{ vm.typeName(name), i + 1 });
        if (!identifier.isLabelName(chars) or identifier.kindOf(chars) != .local) {
            return vm.fail(.ArgumentError, "Data.define: '{s}' is no member name (a lower-case name, as a method's)", .{chars});
        }
        for (names[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.nameChars().?, chars)) return vm.fail(.ArgumentError, "Data.define: :{s} is named twice", .{chars});
        }
    }
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const class = try vm.gc.allocateClass(vm, try vm.gc.internStatic(vm, ""), data);
    vm.push(value.Value.initObj(&class.obj));
    class.is_data = true;
    for (names, 0..) |name, i| {
        // The Strings fields are found by, as `p.x` names them
        const field = try vm.allocateString(name.nameChars().?);
        try class.instance_layout.put(vm.gc.trackingAllocator(), field, i);
    }
    return value.Value.initObj(&class.obj);
}

/// Data#initialize: the members, by position (all of them) or by keyword (all of them, by
/// name), the way `Point.new` is called. One Map of Symbol keys is the keywords: a record of
/// one member holding such a Map is made by keyword (`Cfg.new(opts: { a: 1 })`).
pub fn dataInitialize(vm: *VM, receiver: *value.ObjInstance, given: []const value.Value) !value.Value {
    const class = receiver.class;
    if (class == vm.classes.get(.data).?) return vm.fail(.NoMethodError, "Data has no new of its own: Data.define(:a, :b) makes a record class, whose new makes records", .{});
    const members = membersOf(class);
    try receiver.fields.resize(vm.gc.trackingAllocator(), members.len);
    @memset(receiver.fields.items, value.Value.initNil());

    if (keywordsOf(given)) |keywords| {
        var entries = keywords.entries();
        while (entries.next()) |entry| {
            const at = class.instance_layout.get(try vm.allocateString(entry.key.asSymbol().chars)) orelse {
                return vm.fail(.ArgumentError, "{s} has no member :{s} (its members: {f})", .{ nameOf(class), entry.key.asSymbol().chars, memberList(class) });
            };
            receiver.fields.items[at] = entry.value;
        }
        for (members) |member| {
            if (keywords.table.get(try vm.allocateSymbol(member.asString().chars)) == null) {
                return vm.fail(.ArgumentError, "{s}.new is missing :{s}", .{ nameOf(class), member.asString().chars });
            }
        }
        return value.Value.initObj(&receiver.obj);
    }
    if (given.len != members.len) {
        if (given.len < members.len) return vm.fail(.ArgumentError, "{s}.new is missing :{s} (it takes {f})", .{ nameOf(class), members[given.len].asString().chars, memberList(class) });
        return vm.fail(.ArgumentError, "{s}.new takes {d} member{s} ({f}), got {d}", .{ nameOf(class), members.len, if (members.len == 1) "" else "s", memberList(class), given.len });
    }
    @memcpy(receiver.fields.items, given);
    return value.Value.initObj(&receiver.obj);
}

/// The keywords a call was given: its one argument, when it is a Map whose keys are all
/// Symbols.
fn keywordsOf(given: []const value.Value) ?*value.ObjMap {
    if (given.len != 1 or !given[0].isMap()) return null;
    const map = given[0].asMap();
    var entries = map.entries();
    while (entries.next()) |entry| if (!entry.key.isSymbol()) return null;
    return map;
}

/// The members as a message names them: `x, y`.
fn memberList(class: *const value.ObjClass) MemberList {
    return .{ .class = class };
}

const MemberList = struct {
    class: *const value.ObjClass,

    pub fn format(self: MemberList, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const members = membersOf(self.class);
        if (members.len == 0) return w.writeAll("none");
        for (members, 0..) |member, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", member.asString().chars });
    }
};

/// Data#to_h: a Map from each member, a Symbol, to its value.
pub fn dataToH(vm: *VM, receiver: *value.ObjInstance) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const out = try scope.map();
    for (membersOf(receiver.class), 0..) |member, i| {
        const key = try vm.allocateSymbol(member.asString().chars);
        try out.table.put(vm.gc.trackingAllocator(), key, receiver.fields.items[i]);
    }
    return value.Value.initObj(&out.obj);
}

/// Data#with(**changes): a copy with the members named changed; the record itself when none
/// are.
pub fn dataWith(vm: *VM, receiver: *value.ObjInstance, given: []const value.Value) !value.Value {
    if (given.len == 0) return value.Value.initObj(&receiver.obj);
    const changes = keywordsOf(given) orelse return vm.fail(.ArgumentError, "with takes the members to change as keywords: with(x: 1)", .{});
    const class = receiver.class;
    var entries = changes.entries();
    while (entries.next()) |entry| {
        if (class.instance_layout.get(try vm.allocateString(entry.key.asSymbol().chars)) == null) {
            return vm.fail(.ArgumentError, "{s} has no member :{s} (its members: {f})", .{ nameOf(class), entry.key.asSymbol().chars, memberList(class) });
        }
    }
    const copy = try vm.gc.allocateInstance(vm, class);
    vm.push(value.Value.initObj(&copy.obj));
    defer _ = vm.pop();
    try copy.fields.appendSlice(vm.gc.trackingAllocator(), receiver.fields.items);
    entries = changes.entries();
    while (entries.next()) |entry| {
        const at = class.instance_layout.get(try vm.allocateString(entry.key.asSymbol().chars)).?;
        copy.fields.items[at] = entry.value;
    }
    return value.Value.initObj(&copy.obj);
}

/// Data#members: its members, Symbols in order.
pub fn dataMembers(vm: *VM, receiver: *value.ObjInstance) !value.Value {
    return membersArray(vm, receiver.class);
}

/// Point.members: the class's members, Symbols in order.
pub fn dataClassMembers(vm: *VM, receiver: value.Value) !value.Value {
    const class = receiver.asClass();
    if (!class.is_data) return vm.fail(.NoMethodError, "undefined method 'members' for {s}", .{class.name.chars});
    return membersArray(vm, class);
}

fn membersArray(vm: *VM, class: *const value.ObjClass) !value.Value {
    var scope = HandleScope.init(vm);
    defer scope.deinit();
    const out = try scope.array();
    for (membersOf(class)) |member| try out.items.append(vm.gc.trackingAllocator(), try vm.allocateSymbol(member.asString().chars));
    return value.Value.initObj(&out.obj);
}

/// The methods of a record (Data's instance methods).
pub const methods = [_]common.MethodDef{
    .{ .name = "initialize", .func = common.wrapMethod(dataInitialize) },
    .{ .name = "to_h", .func = common.wrapMethod(dataToH) },
    .{ .name = "with", .func = common.wrapMethod(dataWith) },
    .{ .name = "members", .func = common.wrapMethod(dataMembers) },
};

/// Data.define, and `members` on a record class.
pub const class_methods = [_]common.MethodDef{
    .{ .name = "define", .func = common.wrapMethod(dataDefine) },
    .{ .name = "members", .func = common.wrapMethod(dataClassMembers) },
};
