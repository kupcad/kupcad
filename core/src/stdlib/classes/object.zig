//! The methods every value has, bound on the root `Object` class by `registry.zig`: `class`,
//! `inspect`, `is_a?`, `respond_to?`, `nil?`, `empty?`, `method`, `tap`, `into`, `dup`/`clone`.

const std = @import("std");
const value = @import("../../core/value.zig");
const identifier = @import("../../core/identifier.zig");
const vm_mod = @import("../../vm/vm.zig");
const VM = vm_mod.VM;
const Text = @import("../../vm/text.zig").Text;
const kernel = @import("../../kernel/kernel.zig");
const common = @import("common.zig");
const proc_class = @import("proc.zig");
const arguments = @import("../arguments.zig");

/// Object#is_a?(Class) -> true if the receiver is an instance of the class or a subclass
fn objectIsA(vm: *VM, receiver: value.Value, class: *value.ObjClass) !value.Value {
    const own = vm.getClass(receiver) orelse return value.Value.initBool(false);
    return value.Value.initBool(VM.isSubclassOf(own, class));
}

/// Object#respond_to?(Symbol|String, include_private: false) -> true if the receiver has
/// that method (or, for an instance, that field) for a caller outside it to call: a private
/// method only with `include_private: true`, for an object asking about itself before a
/// `self.` call. It answered true for a private one, whose call from outside then raised.
fn objectRespondTo(vm: *VM, receiver: value.Value, given: []const value.Value) !value.Value {
    const parsed = try arguments.parseKwargs(struct { include_private: bool = false }, vm, given, "respond_to?");
    if (parsed.positional.len != 1) return vm.fail(.ArgumentError, "respond_to? takes the method name, got {d} arguments", .{parsed.positional.len});
    const query_name = try arguments.requireName(vm, parsed.positional[0], "respond_to?", "the method name");
    const query_val = try vm.allocateString(query_name);

    if (receiver.isClass()) {
        if (callable(vm.findClassMethodWithPrivacy(receiver.asClass(), query_val), parsed.opts.include_private)) return value.Value.initBool(true);
        return value.Value.initBool(std.mem.eql(u8, query_name, "new"));
    }
    if (classOrObject(vm, receiver)) |c| {
        if (callable(vm.findMethodWithPrivacy(c, query_val, null), parsed.opts.include_private)) return value.Value.initBool(true);
    }
    if (receiver.isInstance()) {
        const field_name = if (identifier.kindOf(query_name) == .instance_var) query_name[1..] else query_name;
        const field_val = try vm.allocateString(field_name);
        return value.Value.initBool(receiver.asInstance().class.instance_layout.contains(field_val));
    }
    return value.Value.initBool(false);
}

/// Whether `found` is a method, and one the asker may call: any, or a public one.
fn callable(found: vm_mod.MethodLookupResult, include_private: bool) bool {
    return found.method != null and (include_private or !found.is_private);
}

/// The class whose methods `receiver` answers: its own, or Object's for a value without one.
fn classOrObject(vm: *VM, receiver: value.Value) ?*value.ObjClass {
    return vm.getClass(receiver) orelse vm.classes.get(.object);
}

/// Object#nil?
fn objectNilQ(vm: *VM, receiver: value.Value) !value.Value {
    _ = vm;
    return value.Value.initBool(receiver.isNil());
}

/// Object#empty? -> nil, an empty String/Array/Map/JsonObject, a Solid with no volume or a
/// Sketch with no area (a sketch answered false whatever it held)
fn objectEmptyQ(vm: *VM, receiver: value.Value) !value.Value {
    if (receiver.isNil()) return value.Value.initBool(true);
    if (receiver.isString()) return value.Value.initBool(receiver.asString().chars.len == 0);
    if (receiver.isArray()) return value.Value.initBool(receiver.asArray().items.items.len == 0);
    if (receiver.isMap()) return value.Value.initBool(receiver.asMap().count() == 0);
    if (receiver.isJsonObject()) return value.Value.initBool(receiver.asJsonObject().map.count() == 0);
    if (receiver.isGeometry()) {
        // By its mesh, as bbox and the parts list judge it: by its volume, a B-Rep solid
        // (which can't measure one yet) couldn't say
        return value.Value.initBool(kernel.isEmpty(try vm.ensureConcrete(receiver)));
    }
    if (receiver.isCrossSection()) {
        const sketch = try vm.ensureConcreteCrossSection(receiver);
        try vm.requireFeature(sketch.engine, .sketch_measure);
        const area = kernel.crossSectionArea(sketch);
        try vm.requireMeasured(area, "empty?");
        return value.Value.initBool(area == 0.0);
    }
    return value.Value.initBool(false);
}

/// Object#blank? -> empty, or a String of nothing but spaces, tabs and line ends (as Rails'):
/// a text parameter left out, which an editor gives as "" or as a few spaces alike
fn objectBlankQ(vm: *VM, receiver: value.Value) !value.Value {
    if (receiver.isString()) return value.Value.initBool(std.mem.trim(u8, receiver.asString().chars, " \t\r\n").len == 0);
    return objectEmptyQ(vm, receiver);
}

/// Object#tap { |obj| ... } -> yields the receiver to the block and returns the receiver
fn objectTap(vm: *VM, receiver: value.Value, block: ?*value.ObjClosure) !value.Value {
    if (block) |b| _ = try vm.callClosureSync(b, &.{receiver});
    return receiver;
}

/// Object#into { |obj| ... } -> yields the receiver to the block and returns the block's result
fn objectInto(vm: *VM, receiver: value.Value, block: ?*value.ObjClosure) !value.Value {
    const b = block orelse return receiver;
    return vm.callClosureSync(b, &.{receiver});
}

/// Object#method(:name) -> the method bound to the receiver, called with `.call`. A
/// callable's own `call` is the callable: `f.method(:call)` is `f`, so there is one way a
/// Proc or a Method is called, the VM's.
fn objectMethod(vm: *VM, receiver: value.Value, name_val: value.Value) !value.Value {
    const method_name = try arguments.requireName(vm, name_val, "method", "the method name");
    if (proc_class.isCallable(receiver) and std.mem.eql(u8, method_name, proc_class.CALL)) return receiver;
    const query_val = try vm.allocateString(method_name);
    const class = classOrObject(vm, receiver);
    // A private method is none to take hold of: the Method would be called from anywhere
    const found = if (class) |c| vm.findMethodWithPrivacy(c, query_val, null) else null;
    const method_val = (if (found != null and !found.?.is_private) found.?.method else null) orelse {
        return vm.fail(.NameError, "undefined method '{s}' for {s}", .{ method_name, vm.typeName(receiver) });
    };
    const bound = try vm.gc.allocateBoundMethod(vm, receiver, method_val);
    return value.Value.initObj(&bound.obj);
}

/// Object#dup -> a shallow copy of an Array, Map or instance: its own elements,
/// entries or fields, holding the same values. Everything else is immutable (or a
/// handle, like a Solid) and is returned as it is. It used to return the receiver
/// itself, so `copy = parts.dup; copy.push(x)` changed `parts`.
fn objectDup(vm: *VM, receiver: value.Value) !value.Value {
    if (receiver.isArray()) {
        const copy = try vm.gc.allocateArray(vm);
        vm.push(value.Value.initObj(&copy.obj)); // rooted while its storage is allocated
        defer _ = vm.pop();
        try copy.items.appendSlice(vm.gc.trackingAllocator(), receiver.asArray().items.items);
        return value.Value.initObj(&copy.obj);
    }
    if (receiver.isMap()) {
        const copy = try vm.gc.allocateMap(vm);
        vm.push(value.Value.initObj(&copy.obj));
        defer _ = vm.pop();
        copy.table = try receiver.asMap().table.clone(vm.gc.trackingAllocator());
        copy.deleted = receiver.asMap().deleted;
        copy.first = receiver.asMap().first;
        return value.Value.initObj(&copy.obj);
    }
    if (receiver.isInstance()) {
        const source = receiver.asInstance();
        const copy = try vm.gc.allocateInstance(vm, source.class);
        vm.push(value.Value.initObj(&copy.obj));
        defer _ = vm.pop();
        try copy.fields.appendSlice(vm.gc.trackingAllocator(), source.fields.items);
        return value.Value.initObj(&copy.obj);
    }
    return receiver;
}

/// Object#class -> the receiver's class, or nil for a value that has none (nil, a lambda)
fn objectClass(vm: *VM, receiver: value.Value) !value.Value {
    const class = vm.getClass(receiver) orelse return value.Value.initNil();
    return value.Value.initObj(&class.obj);
}

/// Object#inspect -> the receiver as it would be written in a script: Strings quoted,
/// Symbols with their colon (`puts` and interpolation print Strings bare).
fn objectInspect(vm: *VM, receiver: value.Value) !value.Value {
    var out: Text = .init(vm);
    defer out.deinit();
    try out.stringify(receiver, true);
    return out.toString();
}

pub const methods = [_]common.MethodDef{
    .{ .name = "class", .func = common.wrapMethod(objectClass) },
    .{ .name = "inspect", .func = common.wrapMethod(objectInspect) },
    .{ .name = "is_a?", .func = common.wrapMethod(objectIsA) },
    .{ .name = "respond_to?", .func = common.wrapMethod(objectRespondTo) },
    .{ .name = "nil?", .func = common.wrapMethod(objectNilQ) },
    .{ .name = "empty?", .func = common.wrapMethod(objectEmptyQ) },
    .{ .name = "blank?", .func = common.wrapMethod(objectBlankQ) },
    .{ .name = "method", .func = common.wrapMethod(objectMethod) },
    .{ .name = "tap", .func = common.wrapMethod(objectTap) },
    .{ .name = "into", .func = common.wrapMethod(objectInto) },
    .{ .name = "dup", .func = common.wrapMethod(objectDup) },
};
