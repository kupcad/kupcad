//! Writes bytecode into the chunk being compiled: opcodes and their operands, constants
//! (shared by equal values, `makeConstant`), jumps and loops and their patching, and the
//! stack depth tracked for each op (`getStaticStackEffect`). Its functions are re-exported
//! as methods of `Compiler` in compiler.zig.

const std = @import("std");
const chunk = @import("../vm/chunk.zig");
const value = @import("../core/value.zig");
const limits = @import("../core/limits.zig");
const ast = @import("../core/ast.zig");
const Compiler = @import("compiler.zig").Compiler;
const CompileError = @import("compiler.zig").CompileError;

pub const JumpTableOffsets = struct {
    table_start: usize,
    default_jump: usize,
};

pub fn emitJumpTable(self: *Compiler, total_conditions: u16) CompileError!JumpTableOffsets {
    try self.emitOpWithOperand(.op_switch, .op_switch_wide, total_conditions);

    const table_start = self.current_chunk.code.items.len;
    for (0..total_conditions) |_| {
        try self.emitByte(0); // const_high
        try self.emitByte(0); // const_low
        try self.emitByte(0xFF); // jump b3
        try self.emitByte(0xFF); // jump b2
        try self.emitByte(0xFF); // jump b1
        try self.emitByte(0xFF); // jump b0
    }

    const default_jump = self.current_chunk.code.items.len;
    try self.emitByte(0xFF); // default b3
    try self.emitByte(0xFF); // default b2
    try self.emitByte(0xFF); // default b1
    try self.emitByte(0xFF); // default b0

    return JumpTableOffsets{
        .table_start = table_start,
        .default_jump = default_jump,
    };
}

pub fn simulatePush(self: *Compiler, count: usize) void {
    self.current_stack_depth += count;
    if (self.current_stack_depth > self.max_stack_depth) {
        self.max_stack_depth = self.current_stack_depth;
    }
}

pub fn simulatePop(self: *Compiler, count: usize) void {
    std.debug.assert(self.current_stack_depth >= count);
    self.current_stack_depth -= count;
}

pub fn emitInlineCacheIndex(self: *Compiler) CompileError!void {
    const ic_idx = self.current_chunk.addInlineCache(self.allocator) catch return error.OutOfMemory;
    try emitCacheIndex(self, ic_idx, error.TooManyInlineCaches);
}

/// `op_get_global name` and its site's GlobalCache index.
pub fn emitGetGlobal(self: *Compiler, name_idx: usize) CompileError!void {
    try self.emitOpWithOperand(.op_get_global, .op_get_global_wide, name_idx);
    try emitGlobalCacheIndex(self);
}

/// `op_define_global name` and its site's GlobalCache index.
pub fn emitDefineGlobal(self: *Compiler, name_idx: usize) CompileError!void {
    try self.emitOpWithOperand(.op_define_global, .op_define_global_wide, name_idx);
    try emitGlobalCacheIndex(self);
}

/// `op_set_global name` and its site's GlobalCache index: the value stays on the stack.
pub fn emitSetGlobal(self: *Compiler, name_idx: usize) CompileError!void {
    try self.emitOpWithOperand(.op_set_global, .op_set_global_wide, name_idx);
    try emitGlobalCacheIndex(self);
}

fn emitGlobalCacheIndex(self: *Compiler) CompileError!void {
    const idx = self.current_chunk.addGlobalCache(self.allocator) catch return error.OutOfMemory;
    try emitCacheIndex(self, idx, error.TooManyGlobalCaches);
}

/// A cache's index as the instruction's 16-bit operand; a larger one would alias an
/// earlier site's cache (a method call would dispatch to the wrong method).
fn emitCacheIndex(self: *Compiler, idx: usize, too_many: CompileError) CompileError!void {
    if (idx > limits.MAX_INLINE_CACHES) return too_many;
    try self.emitByte(@intCast((idx >> 8) & 0xff));
    try self.emitByte(@intCast(idx & 0xff));
}

pub fn emitByte(self: *Compiler, byte: u8) CompileError!void {
    self.current_chunk.write(self.allocator, byte, self.current_source_offset) catch return error.OutOfMemory;
}

pub fn emitOp(self: *Compiler, op: chunk.OpCode) CompileError!void {
    try self.emitByte(@backingInt(op));

    // Automatically apply static stack effects
    if (getStaticStackEffect(op)) |effect| {
        if (effect > 0) {
            self.simulatePush(@intCast(effect));
        } else if (effect < 0) {
            self.simulatePop(@intCast(-effect));
        }
    }
}

/// The slot of `val` in the chunk's constants, added if it has none. Equal constants
/// share a slot: a number, a symbol (interned) or any other value by its bits, a string
/// by its text. Each lookup is one hash; a scan of the constants comparing values made
/// compiling a 4000-number literal quadratic.
pub fn makeConstant(self: *Compiler, val: value.Value) CompileError!usize {
    const bits: u64 = @bitCast(val);
    const known = if (val.isString()) self.string_slots.get(val.asString().chars) else self.constant_slots.get(bits);
    if (known) |slot| return slot;

    // A top-level chunk (no ObjFunction yet) is not reachable from any root until
    // interpret()/op_import wraps it; register it so heap constants survive a GC
    // triggered mid-compile. Nested chunks are traced through their ObjFunction,
    // which compileClosureBlock keeps on the VM stack while compiling.
    if (val.isObject() and self.function == null) self.vm.gc.trackChunk(self.current_chunk) catch return error.OutOfMemory;
    const index = self.current_chunk.addConstant(self.allocator, val) catch return error.OutOfMemory;
    if (index > limits.MAX_CONSTANTS) return error.TooManyConstants;
    (if (val.isString())
        self.string_slots.put(self.allocator, val.asString().chars, @intCast(index))
    else
        self.constant_slots.put(self.allocator, bits, @intCast(index))) catch return error.OutOfMemory;
    return index;
}

pub fn emitConstant(self: *Compiler, val: value.Value) CompileError!void {
    const index = try self.makeConstant(val);
    try self.emitOpWithOperand(.op_constant, .op_constant_wide, index);
}

pub fn emitJump(self: *Compiler, op: chunk.OpCode) CompileError!usize {
    try self.emitOp(op);
    // A placeholder for the jump's distance, which patchJump writes
    for (0..chunk.JUMP_OPERAND_SIZE) |_| try self.emitByte(0xff);
    return self.current_chunk.code.items.len - chunk.JUMP_OPERAND_SIZE;
}

/// Drops the `count` values under the top of the stack, which stays.
pub fn emitDropUnder(self: *Compiler, count: usize) CompileError!void {
    var left = count;
    while (left > 0) {
        const step: u8 = @intCast(@min(left, std.math.maxInt(u8)));
        try self.emitOp(.op_drop_under);
        try self.emitByte(step);
        self.simulatePop(step);
        left -= step;
    }
}

pub fn patchJump(self: *Compiler, offset: usize) void {
    const jump = self.current_chunk.code.items.len - offset - chunk.JUMP_OPERAND_SIZE;
    std.debug.assert(jump <= 0xFFFFFFFF); // Assert it fits in 32 bits
    self.writeJumpOffset(offset, jump);
}

/// `op_for_next` over the loop state at `slot` (the iterable; its count is `slot + 1`).
/// Returns the exit jump's position for patchJump.
pub fn emitForNext(self: *Compiler, slot: u16) CompileError!usize {
    try self.emitOp(.op_for_next);
    try self.emitByte(@intCast(slot >> 8));
    try self.emitByte(@intCast(slot & 0xff));
    for (0..chunk.JUMP_OPERAND_SIZE) |_| try self.emitByte(0xff);
    return self.current_chunk.code.items.len - chunk.JUMP_OPERAND_SIZE;
}

pub fn emitLoop(self: *Compiler, loop_start: usize) CompileError!void {
    try self.emitOp(.op_loop);
    const jump = self.current_chunk.code.items.len - loop_start + chunk.JUMP_OPERAND_SIZE;
    std.debug.assert(jump <= 0xFFFFFFFF);
    try self.emitByte(@intCast((jump >> 24) & 0xff));
    try self.emitByte(@intCast((jump >> 16) & 0xff));
    try self.emitByte(@intCast((jump >> 8) & 0xff));
    try self.emitByte(@intCast(jump & 0xff));
}

pub fn makeStringConstant(self: *Compiler, text: []const u8) CompileError!usize {
    const str_val = try self.vm.allocateString(text);
    self.vm.ensureStackCapacity(self.vm.stack_top + 1) catch return error.OutOfMemory;
    self.vm.push(str_val);
    const idx = try self.makeConstant(str_val);
    _ = self.vm.pop();
    return idx;
}

pub fn makeSymbolConstant(self: *Compiler, text: []const u8) CompileError!usize {
    const sym_val = try self.vm.allocateSymbol(text);
    self.vm.ensureStackCapacity(self.vm.stack_top + 1) catch return error.OutOfMemory;
    self.vm.push(sym_val);
    const idx = try self.makeConstant(sym_val);
    _ = self.vm.pop();
    return idx;
}

pub fn emitOpWithOperand(self: *Compiler, short_op: chunk.OpCode, wide_op: chunk.OpCode, operand: usize) CompileError!void {
    if (short_op == .op_get_local or short_op == .op_set_local) {
        if (operand > self.max_local_slot) self.max_local_slot = operand;
    }

    if (operand <= limits.MAX_SHORT_CONSTANTS) {
        try self.emitOp(short_op);
        try self.emitByte(@intCast(operand));
    } else {
        try self.emitOp(wide_op);
        try self.emitByte(@intCast((operand >> 8) & 0xff)); // High byte
        try self.emitByte(@intCast(operand & 0xff)); // Low byte
    }
}

pub fn writeJumpOffset(self: *Compiler, target_index: usize, offset: usize) void {
    // Prevent silent out-of-bounds overwrites in the bytecode array
    std.debug.assert(target_index + 3 < self.current_chunk.code.items.len);

    self.current_chunk.code.items[target_index] = @intCast((offset >> 24) & 0xFF);
    self.current_chunk.code.items[target_index + 1] = @intCast((offset >> 16) & 0xFF);
    self.current_chunk.code.items[target_index + 2] = @intCast((offset >> 8) & 0xFF);
    self.current_chunk.code.items[target_index + 3] = @intCast(offset & 0xFF);
}

pub fn emitBinaryOp(self: *Compiler, op: ast.BinaryOp) CompileError!void {
    switch (op) {
        .add => try self.emitOp(.op_add),
        .subtract => try self.emitOp(.op_subtract),
        .multiply => try self.emitOp(.op_multiply),
        .divide => try self.emitOp(.op_divide),
        .modulo => try self.emitOp(.op_modulo),
        .exponent => try self.emitOp(.op_exponent),
        .bitwise_and => try self.emitOp(.op_bitwise_and),
        .bitwise_or => try self.emitOp(.op_bitwise_or),
        .bitwise_xor => try self.emitOp(.op_bitwise_xor),
        .shift_left => try self.emitOp(.op_shift_left),
        .shift_right => try self.emitOp(.op_shift_right),
        .equal => try self.emitOp(.op_equal),
        .not_equal => {
            try self.emitOp(.op_equal);
            try self.emitOp(.op_not);
        },
        .less => try self.emitOp(.op_less),
        .greater => try self.emitOp(.op_greater),
        .less_equal => try self.emitOp(.op_less_equal),
        .greater_equal => try self.emitOp(.op_greater_equal),
        .spaceship => try self.emitOp(.op_cmp),
        else => return error.UnknownNode,
    }
}

/// Returns the net stack effect of an OpCode.
/// Returns `null` if the effect is dynamic (e.g., depends on call arity or operand length).
pub fn getStaticStackEffect(op: chunk.OpCode) ?i32 {
    return switch (op) {
        // --- Pushes 1 (Net: +1) ---
        // These operations introduce a new value onto the top of the stack.
        .op_nil,
        .op_true,
        .op_false,
        .op_get_local,
        .op_get_local_wide,
        // op_add_local and the others leave the result, the assignment's value
        .op_add_local,
        .op_subtract_local,
        .op_multiply_local,
        .op_get_global,
        .op_get_global_wide,
        .op_constant,
        .op_constant_wide,
        .op_closure,
        .op_closure_wide,
        .op_get_upvalue,
        .op_dup,
        .op_import,
        .op_import_wide,
        .op_block_given,
        .op_defined,
        .op_defined_wide,
        .op_module,
        .op_module_wide,
        .op_extract_kwarg,
        .op_extract_kwarg_wide,
        .op_class,
        .op_class_wide,
        // op_for_next pushes the element on the path that stays in the loop.
        .op_for_next,
        => 1,

        // --- Pops 1 (Net: -1) ---
        // These operations consume exactly one value from the stack without pushing anything back.
        .op_pop, .op_pop_jump_if_false, .op_return, .op_throw, .op_array_push, .op_array_spread, .op_map_spread, .op_switch, .op_switch_wide, .op_inherit, .op_class_method, .op_class_method_wide, .op_mixin, .op_method, .op_method_wide, .op_define_global, .op_define_global_wide, .op_bitwise_and, .op_bitwise_or, .op_bitwise_xor, .op_shift_left, .op_shift_right, .op_break_block, .op_ensure_leave => -1,

        // --- Pops 2 (Net: -2) ---
        // Consumes two values (e.g. key and value) without replacing them.
        .op_map_insert => -2,

        // --- Pops 2, Pushes 1 (Net: -1) ---
        // Binary operations that consume a left and right operand, and yield a single result.
        .op_add, .op_subtract, .op_multiply, .op_divide, .op_modulo, .op_exponent, .op_less, .op_greater, .op_less_equal, .op_greater_equal, .op_equal, .op_case_equal, .op_is_instance, .op_get_index, .op_set_property, .op_set_property_wide, .op_set_class_var, .op_set_class_var_wide, .op_cmp => -1,

        // --- Pops 3, Pushes 1 (Net: -2) ---
        // Consumes a target, an index, and a value, yielding the assigned value back.
        .op_set_index => -2,

        // --- Pops 1, Pushes 1 (Net: 0) ---
        // Unary modifiers that consume a value and replace it with a mutated version.
        // op_set_member pops a class, peeks at the namespace, attaches it, and pushes the class back.
        .op_negate, .op_positive, .op_bitwise_not, .op_not, .op_is_nil, .op_set_member, .op_set_member_wide => 0,

        // --- Pushes 2 (Net: +2) ---
        // Duplicates the top two values on the stack.
        .op_dup_two => 2,

        // --- Doesn't pop or push (Net: 0) ---
        // Pure side-effects or control flow jumps that leave the stack exactly as they found it.
        .op_set_local, .op_set_local_wide, .op_set_global, .op_set_global_wide, .op_keyword_rest, .op_jump_if_not_nil, .op_jump_if_false, .op_jump_if_nil, .op_jump, .op_loop, .op_stop, .op_setup_rescue, .op_pop_rescue, .op_get_class_var, .op_get_class_var_wide, .op_set_upvalue => 0,

        // --- Dynamic Ops (Requires manual tracking) ---
        // These operations consume a variable number of arguments based on bytecode operands.
        .op_call, .op_invoke, .op_invoke_wide, .op_super_invoke, .op_build_array, .op_build_array_wide, .op_build_map, .op_build_map_wide, .op_unpack, .op_unpack_splat, .op_interpolate, .op_yield, .op_build_range, .op_drop_under, .op_ensure_enter => null,

        else => 0, // Fallback for any implicitly balanced ops
    };
}
