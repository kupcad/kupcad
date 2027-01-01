//! The call stack of a paused run, as a person reads it: each frame's function, file and
//! place, innermost first, and the built-in between two frames where one called the other's
//! block (`map` between a block and the code that gave it).

const std = @import("std");
const chunk = @import("../vm/chunk.zig");
const vm_mod = @import("../vm/vm.zig");
const VM = vm_mod.VM;
pub const CallFrame = vm_mod.CallFrame;
const chunkOf = vm_mod.chunkOf;
const stops = @import("../vm/stops.zig");
const Value = @import("../core/value.zig").Value;
const Place = stops.Place;
const DebugInfo = stops.DebugInfo;

/// What a frame that is no function's is called, as a backtrace calls it.
const SCRIPT_NAME = "script";
const BLOCK_NAME = "block";
/// Calls a block or a lambda itself, no built-in in between.
const CALL_NAME = "call";

pub const Frame = struct {
    /// Its index in `vm.frames`: an evaluation moves the list, so a frame is held by this.
    index: usize,
    /// The function's name, borrowed.
    name: []const u8,
    /// The imported module its code is of, by its path in the project, borrowed; null for
    /// the script's own.
    module: ?[]const u8,
    position: ?VM.LinePosition,
    /// The built-in that called it, where one did (`each`): a line of its own between this
    /// frame and the next.
    called_by: ?[]const u8,
};

/// How many frames `vm` is in.
pub fn depth(vm: *const VM) usize {
    return vm.frames.items.len;
}

/// The frame `from_top` frames out from the innermost (0), or null past the outermost.
pub fn frameAt(vm: *const VM, from_top: usize) ?Frame {
    const count = vm.frames.items.len;
    if (from_top >= count) return null;
    const index = count - 1 - from_top;
    const frame = &vm.frames.items[index];
    const function = frame.closure.function;
    return .{
        .index = index,
        .name = if (function.name) |n| n.chars else if (function.is_lambda) BLOCK_NAME else SCRIPT_NAME,
        .module = if (function.namespace) |ns| ns.path else null,
        .position = vm.positionOf(frame),
        .called_by = builtinBefore(vm, index),
    };
}

/// Where `frame` is in its file, as a debugger's client counts; null but in a debug run.
pub fn placeOf(frame: *const CallFrame) ?Place {
    const info = (chunkOf(frame) orelse return null).debug orelse return null;
    return info.table.placeOf(@intCast(frame.sourceOffset() orelse return null));
}

/// The names of a frame's variables, by slot; slots no name refers to are chunk.NO_NAME.
pub fn localNames(frame: *const CallFrame) []const []const u8 {
    return (chunkOf(frame) orelse return &.{}).local_names.items;
}

/// Whether the variable in `slot` is one where the frame is: before the code that first
/// assigns it, its name is what it is outside.
pub fn declares(frame: *const CallFrame, slot: usize) bool {
    const info = infoOf(frame) orelse return true;
    return info.declares(slot, frame.ip);
}

/// The names of the outer variables a frame's block captures, by upvalue, as localNames; none
/// but in a debug run.
pub fn capturedNames(frame: *const CallFrame) []const []const u8 {
    return (infoOf(frame) orelse return &.{}).captured_names.items;
}

/// What a debug run keeps about the frame's code; null but in one.
pub fn infoOf(frame: *const CallFrame) ?*const DebugInfo {
    return (chunkOf(frame) orelse return null).debug;
}

/// What `self` is in a frame.
pub const Receiver = union(enum) {
    /// A method's, its blocks' too, or the script.
    frames: Value,
    /// The class or module whose body it is in, or a block in that body.
    body: Value,
    /// That one's too, of a block that is called after the body is done and doesn't use it.
    lost,

    pub fn value(self: Receiver) ?Value {
        return switch (self) {
            .frames, .body => |held| held,
            .lost => null,
        };
    }
};

/// What `self` is in the frame at `index`. The VM itself takes a class body's for the
/// script's, whose frame it runs in: its code reads `self` from a slot.
pub fn receiverOf(vm: *const VM, index: usize) Receiver {
    const frame = &vm.frames.items[index];
    const info = infoOf(frame) orelse return .{ .frames = vm.frameSelf(frame) };
    if (info.bodyAt(frame.ip)) |body| return .{ .body = vm.stack[frame.base_slot + body.self_slot] };
    // Out from a block to the body, or to the method, it is written in
    var inner = info;
    while (!inner.is_method) {
        const around = inner.around orelse break;
        if (around.info.bodyAt(around.at)) |body| return bodyOfBlock(vm, index, around.info, body);
        inner = around.info;
    }
    return .{ .frames = vm.frameSelf(frame) };
}

/// The `self` of `body`, in the code `info` is of, for the block in it the frame at `index`
/// runs: what it captured, or what the body's own frame has while there is one.
fn bodyOfBlock(vm: *const VM, index: usize, info: *const DebugInfo, body: *const DebugInfo.Body) Receiver {
    const frame = &vm.frames.items[index];
    // The one thing captured that has no name
    for (capturedNames(frame), frame.closure.upvalues) |name, captured| {
        if (std.mem.eql(u8, name, chunk.NO_NAME)) return .{ .body = (captured orelse break).location.* };
    }
    var outer = index;
    while (outer > 0) {
        outer -= 1;
        const other = &vm.frames.items[outer];
        if (infoOf(other) == info and info.bodyAt(other.ip) == body) return .{ .body = vm.stack[other.base_slot + body.self_slot] };
    }
    return .lost;
}

/// The name of the built-in that called the frame at `index`, null when the code of the frame
/// under it did. A call pushes the frame of what it names, so a frame of another name was
/// called by what was named: a block, which has none, unless it is `call`ed itself or
/// yielded to; a `to_s`, by what shows its object.
fn builtinBefore(vm: *const VM, index: usize) ?[]const u8 {
    if (index == 0) return null;
    const caller = &vm.frames.items[index - 1];
    const called = vm.frames.items[index].closure.function;
    const code = chunkOf(caller) orelse return null;
    const named = calledName(vm, code, caller, &vm.frames.items[index]) orelse return null;
    if (called.name) |own| {
        if (std.mem.eql(u8, own.chars, named)) return null;
        // `Box.new` runs `initialize` as the call it is
        if (vm.static_initialize == own and vm.static_new != null and std.mem.eql(u8, vm.static_new.?.chars, named)) return null;
        return named;
    }
    if (!called.is_lambda or std.mem.eql(u8, named, CALL_NAME)) return null;
    return named;
}

/// What `caller` is calling, by name, as it is in the frame `called`; null where it calls no
/// name (a `yield`, an import, a def called directly).
fn calledName(vm: *const VM, code: *const chunk.Chunk, caller: *const CallFrame, called: *const CallFrame) ?[]const u8 {
    const at = code.instructionBefore(caller.ip) orelse return null;
    const op: chunk.OpCode = @fromBackingInt(code.code.items[at]);
    const constant: usize = switch (op) {
        .op_invoke => code.code.items[at + 1],
        .op_invoke_wide => chunk.readU16(code.code.items, at + 1),
        // `highlight { ... }`: the built-in itself lies under its arguments. In
        // `puts(twice(1))` one lies there too, but waits for `twice`, which the code called:
        // a def called so lies in its own first slot, as no built-in's call leaves it.
        .op_call => {
            if (called.is_constructor or isOwnSlot(vm, called)) return null;
            var slot = called.base_slot;
            while (slot > caller.base_slot) {
                slot -= 1;
                if (vm.stack[slot].isNative()) return vm.stack[slot].asNative().name;
            }
            return null;
        },
        else => return null,
    };
    return code.constants.items[constant].nameChars();
}

/// Whether `frame` is of a def, which its first slot holds.
fn isOwnSlot(vm: *const VM, frame: *const CallFrame) bool {
    const first = vm.stack[frame.base_slot];
    return !frame.closure.function.is_lambda and first.isClosure() and first.asClosure() == frame.closure;
}
