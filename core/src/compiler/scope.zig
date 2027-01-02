//! The compiler's view of variables: locals, upvalues, loop and unwind state, and the
//! functions on `Compiler` that resolve a name to a local slot, an upvalue or a global
//! (`classifyVariable`, `resolveLocal`, `resolveUpvalue`, `addLocal`).
//!
//! A class or module body runs in the frame of the code around it, and is a scope of its own
//! all the same (`NamespaceBody`): what it assigns is its own variable, in reach of the body
//! and its blocks and not of its defs, and no assignment in it, its blocks' and defs'
//! included, writes a variable outside it.

const std = @import("std");
const ast = @import("../core/ast.zig");
const resolver = @import("../core/resolver.zig");
const limits = @import("../core/limits.zig");
const chunk = @import("../vm/chunk.zig");
const identifier = @import("../core/identifier.zig");
const Compiler = @import("compiler.zig").Compiler;
const CompileError = @import("compiler.zig").CompileError;
const DebugInfo = @import("../vm/stops.zig").DebugInfo;
const VM = @import("../vm/vm.zig").VM;

/// Between a namespace and what is in it: `Fasteners::Nut`.
pub const NAMESPACE_SEPARATOR = "::";

pub const Upvalue = struct {
    index: u16,
    is_local: bool,
};

pub const Local = struct {
    name_id: ast.StringId,
    slot: u16,
};

/// A class, module or `class << self` body being compiled.
pub const NamespaceBody = struct {
    /// The hidden local that holds the namespace, `self` there.
    self_slot: u16,
    /// Each variable it assigns, by name, and its slot in the frame the body runs in.
    slots: std.AutoHashMapUnmanaged(ast.StringId, u16) = .empty,
    /// The body a debugger paused in, whose variables PausedScope has.
    at_pause: bool = false,
};

/// What a name is looked up for: an assignment writes no variable outside a class body.
pub const Use = enum { read, write };

pub const LoopState = struct {
    start: usize,
    depth: usize,
    // Length of the compiler's unwind stack when the loop was entered. `break` and
    // `next` only unwind the begin/rescue/ensure regions opened inside the loop.
    unwind_depth: usize = 0,
    exit_jumps: std.ArrayList(usize) = .empty,
};

/// A lexically enclosing region that a non-local jump (return/break/next) must
/// leave cleanly. The VM keeps rescue handlers on a runtime stack that is only
/// popped by `op_pop_rescue` or by a throw, so jumping out without popping leaves
/// a stale handler that a later, unrelated error would jump back into.
pub const UnwindEntry = union(enum) {
    /// An active `op_setup_rescue` handler.
    rescue_handler,
    /// An `ensure` body that must run before control leaves the region.
    ensure_body: *EnsureRegion,
};

/// A `begin` with an `ensure` body, while it is compiled. The body is compiled once, after
/// the `begin`'s own, and every way out runs it (Compiler.emitEnsureCall): the end of the
/// `begin`, an error leaving it, and each `return`, `break` and `next` that jumps out.
/// Inlined at each of them, a `begin` in an ensure body doubled the code at every level.
pub const EnsureRegion = struct {
    /// The stack's depth where the `begin` starts. The body is entered one above it, with
    /// the value that way out carries on top (the `begin`'s value, the error, what is
    /// returned), so it is compiled for one depth whichever way it is reached.
    depth: usize,
    /// The op_ensure_enter jumps emitted so far, patched to the body when it is compiled.
    calls: std.ArrayList(usize) = .empty,

    pub fn entryDepth(self: *const EnsureRegion) usize {
        return self.depth + 1;
    }
};

/// What an expression typed at a debugger's pause can name besides globals: it is compiled as
/// a block written where the code paused, and captures these as a block captures the variables
/// around it (an upvalue's index is the name's place here). The debugger says where each is
/// (debug/paused.zig).
pub const PausedScope = struct {
    allocator: std.mem.Allocator,
    /// The names in reach, innermost first, none owned.
    names: std.ArrayList([]const u8) = .empty,
    /// Names from here on are new: assigned by the expression, which none was in reach of.
    /// They borrow the expression's text.
    made_from: usize = 0,
    vm: *VM,
    /// The frame the expression runs in, by its index in `vm.frames`.
    frame: usize,
    /// What the frame's code can name; null for code of no debug run.
    info: ?*const DebugInfo = null,
    /// The classes and modules that code is written in, as DebugInfo.namespace.
    namespace: []const u8 = "",
    /// What `self` is for that code.
    receiver: enum {
        /// A method's receiver, or the script itself.
        frames,
        /// The class or module whose body it is in.
        body,
        /// That one's too, but of a block that outlived the body and didn't keep it.
        lost,
    } = .frames,

    pub fn deinit(self: *PausedScope) void {
        self.names.deinit(self.allocator);
    }

    /// The names before these were given; what the compiler adds is new.
    pub fn given(self: *PausedScope) void {
        self.made_from = self.names.items.len;
    }

    pub fn indexOf(self: *const PausedScope, name: []const u8) ?usize {
        for (self.names.items, 0..) |known, i| if (std.mem.eql(u8, known, name)) return i;
        return null;
    }

    /// Whether `name` is a variable outside the class or module body the code is in, which an
    /// assignment there doesn't write.
    pub fn isPastBody(self: *const PausedScope, name: []const u8) bool {
        const info = self.info orelse return false;
        return info.isPastBody(name, self.vm.frames.items[self.frame].ip);
    }

    /// Whether `name` is a variable the code could have captured and didn't: it is no other
    /// one of that name either.
    pub fn isLost(self: *const PausedScope, name: []const u8) bool {
        const info = self.info orelse return false;
        return self.indexOf(name) == null and info.isOuter(name);
    }

    pub fn hasGlobal(self: *const PausedScope, name: []const u8) bool {
        return self.vm.globalSlot(&self.vm.frames.items[self.frame], name) != null;
    }
};

pub const VarType = enum {
    constant,
    class_var,
    instance_var,
    local,
    upvalue,
    global,
    new_local,
};

pub const ResolvedVar = struct {
    kind: VarType,
    index: usize = 0,
};

// --- Lexical Scope Resolvers ---

pub fn classifyVariable(self: *Compiler, name_id: ast.StringId, sym_opt: ?resolver.ScopeKind, use: Use) CompileError!ResolvedVar {
    switch (identifier.kindOf(self.tree.getString(name_id))) {
        .constant => return .{ .kind = .constant },
        .class_var => return .{ .kind = .class_var },
        .instance_var => return .{ .kind = .instance_var },
        // As the resolver reads it: a `$x = 1` in a function made a local no other one could read
        .global => return .{ .kind = .global },
        .local => {},
    }

    if (try self.resolveVariable(name_id, use)) |found| return found;
    try self.refuseLost(name_id);

    if (sym_opt) |sym| {
        if (sym == .global or self.enclosing == null or self.isScriptGlobal(name_id)) {
            return .{ .kind = .global };
        }
        return .{ .kind = .new_local };
    }

    return .{ .kind = .global };
}

/// At a pause, a variable around the block that paused which the block doesn't use is known
/// to be one, and not where it is: read as the global of its name, it was another's value.
pub fn refuseLost(self: *Compiler, name_id: ast.StringId) CompileError!void {
    const scope = self.rootCompiler().paused_scope orelse return;
    const name = self.tree.getString(name_id);
    if (scope.isLost(name)) return self.fail(error.VariableNotCaptured, "'{s}' is a variable around this block that the block doesn't use, so it can't be reached from here", .{name});
}

pub fn buildFullyQualifiedPath(self: *Compiler, target: []const u8, depth: usize) CompileError![]const u8 {
    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(self.allocator);

    for (self.namespace_stack.items[0..depth]) |namespace| {
        try buf.appendSlice(self.allocator, namespace);
        try buf.appendSlice(self.allocator, NAMESPACE_SEPARATOR);
    }
    try buf.appendSlice(self.allocator, target);

    // Return the owned slice directly to prevent duping leaks
    return try buf.toOwnedSlice(self.allocator);
}

pub fn addLocal(self: *Compiler, name_id: ast.StringId, slot: u16) CompileError!void {
    const bodies = self.namespace_bodies.items;
    const slots = if (bodies.len > 0) &bodies[bodies.len - 1].slots else &self.local_slots;
    // Anonymous padding slots (.none) are never deduplicated.
    if (name_id != .none and slots.contains(name_id)) return;
    if (self.locals.items.len >= limits.MAX_LOCALS) return error.TooManyLocals;
    if (name_id != .none) try slots.put(self.allocator, name_id, slot);
    errdefer if (name_id != .none) {
        _ = slots.remove(name_id);
    };
    try self.locals.append(self.allocator, .{ .name_id = name_id, .slot = slot });
    if (slot > self.max_local_slot) self.max_local_slot = slot;
    if (self.stops) |stops| try stops.declares(self, slot, if (name_id == .none) "" else self.tree.getString(name_id));

    // --- DEBUGGER METADATA: Track local names ---
    // The chunk owns its copy of each name: the document's text goes before an imported
    // module's chunk does, and the debugger reads the names from the chunk
    const name_str = if (name_id != .none) self.tree.getString(name_id) else chunk.NO_NAME;
    const names = &self.current_chunk.local_names;
    // Pad the array dynamically since block parameters can be registered out-of-order
    while (names.items.len <= slot) {
        const padding = try self.allocator.dupe(u8, chunk.NO_NAME);
        errdefer self.allocator.free(padding);
        try names.append(self.allocator, padding);
    }
    const owned = try self.allocator.dupe(u8, name_str);
    self.allocator.free(names.items[slot]);
    names.items[slot] = owned;
}

/// The local or upvalue `name_id` is here; null for none in reach of `use`.
pub fn resolveVariable(self: *Compiler, name_id: ast.StringId, use: Use) CompileError!?ResolvedVar {
    return switch (slotOf(self, name_id, use, false)) {
        .slot => |slot| .{ .kind = .local, .index = slot },
        .out_of_reach => null,
        .none => .{ .kind = .upvalue, .index = try captureOf(self, name_id, use, false) orelse return null },
    };
}

/// The slot of the local `name_id`, read here.
pub fn resolveLocal(self: *Compiler, name_id: ast.StringId) ?u16 {
    return switch (slotOf(self, name_id, .read, false)) {
        .slot => |slot| slot,
        .out_of_reach, .none => null,
    };
}

/// Where `name_id` is among the locals of `compiler`'s function: not one of them, or one that
/// `use` doesn't get to, nor any further out. `from_def`: the use is in a def in it.
fn slotOf(compiler: *const Compiler, name_id: ast.StringId, use: Use, from_def: bool) union(enum) { slot: u16, out_of_reach, none } {
    const bodies = compiler.namespace_bodies.items;
    var i = bodies.len;
    while (i > 0) {
        i -= 1;
        const body = &bodies[i];
        if (!from_def) if (body.slots.get(name_id)) |slot| return .{ .slot = slot };
        if (use == .write and !body.at_pause) return .out_of_reach;
    }
    return if (compiler.local_slots.get(name_id)) |slot| .{ .slot = slot } else .none;
}

/// The upvalue of the variable `name_id` of a function around, read here; null for none.
pub fn resolveUpvalue(self: *Compiler, name_id: ast.StringId) CompileError!?u8 {
    return captureOf(self, name_id, .read, false);
}

fn captureOf(self: *Compiler, name_id: ast.StringId, use: Use, from_def: bool) CompileError!?u8 {
    const enclosing = self.enclosing orelse {
        // At a pause, the variables of the code that paused are the ones around this
        const scope = self.paused_scope orelse return null;
        const index = scope.indexOf(self.tree.getString(name_id)) orelse return null;
        return try self.addUpvalue(@intCast(index), true, name_id);
    };

    // Look for it as a direct local variable in the parent
    const in_def = from_def or self.is_method;
    switch (slotOf(enclosing, name_id, use, in_def)) {
        .slot => |slot| return try self.addUpvalue(slot, true, name_id),
        .out_of_reach => return null,
        .none => {},
    }

    // Recursively look up the scope chain for an already captured upvalue
    const further = try captureOf(enclosing, name_id, use, in_def) orelse return null;
    return try self.addUpvalue(further, false, name_id);
}

pub fn resolveSelfUpvalue(self: *Compiler) CompileError!?u8 {
    if (self.enclosing == null) return null;
    const enclosing = self.enclosing.?;

    if (enclosing.is_method) {
        // The parent IS a method. Its `self` is at local 0.
        return try self.addUpvalue(0, true, .none);
    }
    // The parent is a class or module body: its `self` is in a hidden local.
    if (enclosing.namespace_bodies.last()) |body| return try self.addUpvalue(body.self_slot, true, .none);

    // The parent is also a block. Recursively capture.
    if (try enclosing.resolveSelfUpvalue()) |upv_idx| {
        return try self.addUpvalue(upv_idx, false, .none);
    }

    return null;
}

/// The upvalue of the variable `name_id` (none for a hidden one's) of the function around:
/// its slot there, or its upvalue.
pub fn addUpvalue(self: *Compiler, index: u16, is_local: bool, name_id: ast.StringId) CompileError!u8 {
    for (self.upvalues.items, 0..) |upv, i| {
        if (upv.index == index and upv.is_local == is_local) {
            return @intCast(i);
        }
    }
    if (self.upvalues.items.len >= limits.MAX_UPVALUES) return error.TooManyLocals;
    try self.upvalues.append(self.allocator, .{ .index = index, .is_local = is_local });
    if (self.stops) |stops| try stops.captures(self, if (name_id == .none) chunk.NO_NAME else self.tree.getString(name_id));
    if (self.function) |f| f.upvalue_count = @intCast(self.upvalues.items.len);
    return @intCast(self.upvalues.items.len - 1);
}

pub fn isScriptGlobal(self: *Compiler, name_id: ast.StringId) bool {
    var root: *Compiler = self;
    while (root.enclosing) |parent| {
        root = parent;
    }

    // Use pure string lookup to bypass integer ID caching discrepancies
    const name_str = self.tree.getString(name_id);
    if (root.script_globals.contains(name_str)) return true;
    const document = root.document orelse return false;
    return document.earlier.isVariable(name_str);
}

/// True when compiling a `def` body, or a block/lambda nested inside one.
pub fn insideDef(self: *Compiler) bool {
    var c: ?*Compiler = self;
    while (c) |cur| : (c = cur.enclosing) {
        if (cur.is_method) return true;
    }
    return false;
}

/// Whether what is assigned here is no variable of the script: in a `def`, or a class or
/// module body, or a block nested inside one.
pub fn keepsItsNames(self: *const Compiler) bool {
    var c: ?*const Compiler = self;
    while (c) |cur| : (c = cur.enclosing) {
        if (cur.is_method or cur.namespace_bodies.items.len > 0) return true;
    }
    return false;
}

/// Whether assigning `name_id` here writes the script-level variable of that name.
/// Methods may READ top-level variables, but an assignment inside a `def` always makes
/// a method local (as in Ruby), so a helper's scratch `x` can't clobber a top-level `x`;
/// so does one in a class or module body.
/// Top-level code and top-level blocks/lambdas still write script variables, so
/// `total = total + i` inside a top-level `each` keeps working.
pub fn writesScriptGlobal(self: *Compiler, name_id: ast.StringId) bool {
    return self.isScriptGlobal(name_id) and !self.keepsItsNames();
}

pub fn getNextLocalSlot(self: *Compiler) u16 {
    return @as(u16, @intCast(self.locals.items.len));
}
