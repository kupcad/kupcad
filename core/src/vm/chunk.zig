//! Bytecode: the `OpCode` set and its `CallFlags`, `Chunk` (code, constants, source offsets
//! and inline caches), the `InlineCache` of a property or invoke site, and the
//! `ChunkRegistry` that keeps a chunk's constants alive while it is compiled.

const std = @import("std");
const value = @import("../core/value.zig");
const stops = @import("stops.zig");

/// Bytes of a jump's operand (op_jump and the others, op_loop, an op_switch entry's and
/// its default): a 32-bit distance, big-endian, counted from the byte after the operand.
pub const JUMP_OPERAND_SIZE: usize = 4;

/// What a local slot, or an upvalue, that no variable of the script's has is called
/// (Chunk.local_names).
pub const NO_NAME = "<anonymous>";

/// Bytes of an op_switch's case: a 2-byte constant and its jump.
pub const SWITCH_ENTRY_SIZE: usize = 2 + JUMP_OPERAND_SIZE;
/// Bytes of an op_stop's index in its file's stop table: a file has more statements than two
/// bytes count.
pub const STOP_OPERAND_SIZE: usize = 4;
/// Bytes op_closure takes per upvalue: a local flag and a 2-byte index.
pub const UPVALUE_DESCRIPTOR_SIZE: usize = 3;

/// The byte after the argument count of op_call, op_invoke(_wide), op_super_invoke and
/// op_yield, saying how the call site passed its arguments.
pub const CallFlags = packed struct(u8) {
    /// The last argument is the call's block (`do ... end`, `{ ... }` or `&blk`). Without
    /// it a trailing lambda is an ordinary argument, never mistaken for the block.
    has_block: bool = false,
    /// The positional arguments arrive packed in one Array (the call used `*splat`) and
    /// are spread onto the stack before dispatch.
    spread: bool = false,
    /// The last argument before the block is the call's keyword Map (`f(x, key: 1)`).
    /// Without it a trailing Map is an ordinary argument, never mistaken for keywords.
    has_kwargs: bool = false,
    /// The name alone (`size`), where the compiler can't tell what it holds: an imported one,
    /// or one a function reads that is set further down. A function is called, and anything
    /// else is its value.
    bare: bool = false,
    _: u4 = 0,
};

/// The Virtual Machine Instruction Set
pub const OpCode = enum(u8) {
    // Constants & Literals
    op_constant,
    op_constant_wide,
    op_nil,
    op_true,
    op_false,

    // Data Structures
    op_build_array,
    op_build_array_wide,
    op_array_push,
    op_array_spread,
    op_build_map,
    op_build_map_wide,
    op_map_insert,
    op_map_spread,
    op_build_range,
    op_interpolate,
    /// The String on top of the stack as the Symbol of that name (`:"part_#{i}"`).
    op_to_symbol,
    op_get_index,
    op_set_index,

    // Closures & Upvalues
    op_closure,
    op_closure_wide,
    op_get_upvalue,
    op_set_upvalue,

    // Object Orientation
    op_class,
    op_class_wide,
    op_get_property,
    op_get_property_wide,
    /// `@x` read: the instance's own field, nil when unset, never a method of that name
    /// (op_get_property's method fallback). Same operands as op_get_property.
    op_get_ivar,
    op_get_ivar_wide,
    op_set_property,
    op_set_property_wide,
    op_class_method,
    op_class_method_wide,
    op_get_class_var,
    op_get_class_var_wide,
    op_set_class_var,
    op_set_class_var_wide,
    op_module,
    op_module_wide,
    op_set_member,
    op_set_member_wide,
    op_mixin,
    op_method,
    op_method_wide,
    op_unpack,
    op_unpack_splat,
    op_defined,
    op_defined_wide,
    op_extract_kwarg,
    op_extract_kwarg_wide,
    /// `**opts`: the keyword map in a local slot made a new Map of the keywords the function
    /// declares no parameter for.
    op_keyword_rest,
    op_is_instance,
    op_is_nil,

    // Stack Operations
    op_pop,
    op_dup,
    op_dup_two,
    /// Drops the values under the top one, as many as the 1-byte count: what a `return`,
    /// `break` or `next` leaves below the value it carries, before an `ensure` body runs.
    op_drop_under,

    // Variables
    op_get_local,
    op_get_local_wide,
    op_set_local,
    op_set_local_wide,
    /// `x += n`, `x -= n` and `x *= n` on a local and a number literal: the local's slot
    /// (1 byte) and the number's constant (1 byte). Stores the result in the local and
    /// pushes it, as get_local, constant, the operator and set_local do.
    op_add_local,
    op_subtract_local,
    op_multiply_local,
    op_get_global,
    op_get_global_wide,
    op_define_global,
    op_define_global_wide,
    /// op_define_global that leaves the value on the stack: an assignment's, whose value
    /// the statement goes on with. (It was op_dup before op_define_global.)
    op_set_global,
    op_set_global_wide,

    // Math
    op_add,
    op_subtract,
    op_multiply,
    op_divide,
    op_modulo,
    op_exponent,
    op_bitwise_and,
    op_bitwise_or,
    op_bitwise_xor,
    op_shift_left,
    op_shift_right,
    op_negate,
    /// Unary `+`: the number itself (a TypeError for anything else).
    op_positive,
    /// Unary `~`: the bitwise complement of the number's i64, as the binary bitwise ops read it.
    op_bitwise_not,

    // Logical
    op_not,
    op_equal,
    op_case_equal,
    op_greater,
    op_less,
    /// `<=` and `>=` of their own: as `not >` and `not <` they were true against NaN.
    op_less_equal,
    op_greater_equal,
    op_cmp,

    // Control Flow
    op_jump,
    op_jump_if_false,
    /// op_jump_if_false that pops the condition either way: `if`, `while` and `? :`, which
    /// have no use for it. (They popped it with an op_pop on each branch.)
    op_pop_jump_if_false,
    op_jump_if_nil,
    op_jump_if_not_nil,
    op_switch,
    op_switch_wide,
    op_loop,
    /// One step of a `for` loop: u16 slot, then a 4-byte exit offset. The loop keeps its
    /// iterable in local `slot` and how many elements it has taken in `slot + 1`; this
    /// pushes the next element and counts it, or jumps forward by the offset when none is left.
    op_for_next,
    op_break_block,

    // Exception Handling
    op_setup_rescue,
    op_pop_rescue,
    op_throw,
    /// Runs an `ensure` body, which is compiled once and reached from every way out of its
    /// `begin`: pushes where to go on from (the instruction after this one) and jumps
    /// forward by the 4-byte offset, to the body.
    op_ensure_enter,
    /// The end of an `ensure` body: pops where its op_ensure_enter said to go on from, and
    /// goes on from there.
    op_ensure_leave,

    // Functions & Builtins
    op_call,
    op_invoke,
    op_invoke_wide,
    op_super_invoke,
    op_import,
    op_import_wide,
    op_inherit,
    op_yield,
    op_block_given,
    op_return,
    /// In a debug run's code only: a place the run can stop at (stops.zig), before each
    /// statement and at each turn of a loop.
    op_stop,
};

/// What follows an opcode in the code, in order: the one description of the bytecode's
/// layout, which the verifier checks and the disassembler prints (`operandsOf`).
pub const Operands = enum {
    none,
    /// A constant index, 1 byte or 2.
    constant,
    constant_wide,
    /// A local slot, 1 byte or 2.
    local,
    local_wide,
    /// A 1-byte local slot, then a 1-byte constant index.
    local_constant,
    /// An upvalue index, 1 byte.
    upvalue,
    /// A count (items, interpolated parts, names to unpack), 1 byte or 2.
    count,
    count_wide,
    /// Two 1-byte counts: a splat's names before it and after it.
    count_pair,
    /// An argument count and a CallFlags byte.
    call,
    /// A 1-byte map slot, then a constant index of 1 byte or 2.
    kwarg,
    kwarg_wide,
    /// A name constant of 1 byte or 2, then a 2-byte GlobalCache index.
    global,
    global_wide,
    /// A name constant of 1 byte or 2, then a 2-byte InlineCache index.
    property,
    property_wide,
    /// A name constant of 1 byte or 2, an argument count, a CallFlags byte, then a 2-byte
    /// InlineCache index.
    invoke,
    invoke_wide,
    /// The 2-byte slot of a loop's state (it spans two slots), then a 4-byte exit offset.
    for_next,
    /// A 4-byte offset from the end of the instruction, forward (`loop`: back).
    jump,
    loop,
    /// A case table: a count of 1 byte or 2, the cases (a 2-byte constant and a 4-byte
    /// offset each), then the default's offset.
    switch_table,
    switch_table_wide,
    /// A function constant of 1 byte or 2, then per upvalue a local flag and a 2-byte index.
    closure,
    closure_wide,
    /// A 4-byte index in the file's stop table.
    stop,
};

pub fn operandsOf(op: OpCode) Operands {
    return switch (op) {
        .op_stop => .stop,
        .op_nil, .op_true, .op_false, .op_pop, .op_return, .op_add, .op_subtract, .op_multiply, .op_divide, .op_modulo, .op_exponent, .op_bitwise_and, .op_bitwise_or, .op_bitwise_xor, .op_shift_left, .op_shift_right, .op_equal, .op_case_equal, .op_less, .op_greater, .op_less_equal, .op_greater_equal, .op_cmp, .op_not, .op_negate, .op_positive, .op_bitwise_not, .op_dup, .op_dup_two, .op_array_push, .op_array_spread, .op_map_insert, .op_map_spread, .op_get_index, .op_set_index, .op_pop_rescue, .op_throw, .op_ensure_leave, .op_block_given, .op_is_nil, .op_is_instance, .op_inherit, .op_mixin, .op_break_block, .op_to_symbol => .none,
        .op_constant, .op_class, .op_module, .op_set_member, .op_method, .op_class_method, .op_defined, .op_get_class_var, .op_set_class_var, .op_import => .constant,
        .op_constant_wide, .op_class_wide, .op_module_wide, .op_set_member_wide, .op_method_wide, .op_class_method_wide, .op_defined_wide, .op_get_class_var_wide, .op_set_class_var_wide, .op_import_wide => .constant_wide,
        .op_get_local, .op_set_local, .op_keyword_rest => .local,
        .op_get_local_wide, .op_set_local_wide => .local_wide,
        .op_add_local, .op_subtract_local, .op_multiply_local => .local_constant,
        .op_get_upvalue, .op_set_upvalue => .upvalue,
        .op_build_array, .op_build_map, .op_build_range, .op_interpolate, .op_unpack, .op_drop_under => .count,
        .op_build_array_wide, .op_build_map_wide => .count_wide,
        .op_unpack_splat => .count_pair,
        .op_call, .op_yield, .op_super_invoke => .call,
        .op_extract_kwarg => .kwarg,
        .op_extract_kwarg_wide => .kwarg_wide,
        .op_get_global, .op_define_global, .op_set_global => .global,
        .op_get_global_wide, .op_define_global_wide, .op_set_global_wide => .global_wide,
        .op_get_property, .op_set_property, .op_get_ivar => .property,
        .op_get_property_wide, .op_set_property_wide, .op_get_ivar_wide => .property_wide,
        .op_invoke => .invoke,
        .op_invoke_wide => .invoke_wide,
        .op_for_next => .for_next,
        .op_jump, .op_jump_if_false, .op_pop_jump_if_false, .op_jump_if_nil, .op_jump_if_not_nil, .op_setup_rescue, .op_ensure_enter => .jump,
        .op_loop => .loop,
        .op_switch => .switch_table,
        .op_switch_wide => .switch_table_wide,
        .op_closure => .closure,
        .op_closure_wide => .closure_wide,
    };
}

/// Where one op_get_global or op_define_global site found its variable: the slot in the
/// table the name resolved to there (VM.globalSlot), good while the VM's global generation
/// is still `generation`. Every global read used to hash the name; in a loop of top-level
/// code that made it twice as slow as the same loop on locals.
pub const GlobalCache = struct {
    /// 0 until filled: the VM's generations start at 1.
    generation: usize = 0,
    slot: *value.Value = undefined,
};

/// A 2-way polymorphic inline cache at one property or invoke site: per class, what the
/// site's name was found to be there (`Kind`): a field at an offset, a method, or, the
/// class itself being the receiver of `new`, its `initialize`.
/// Valid for `VM.method_epoch` as of `epoch`: defining, redefining or mixing in a method
/// anywhere bumps the epoch, so no site keeps calling a method that was replaced (it did,
/// and after a collection it called freed memory). The GC traces the entries.
pub const InlineCache = struct {
    epoch: u32 = 0,
    kind_1: Kind = .field,
    kind_2: Kind = .field,

    cached_class_1: ?*value.ObjClass = null,
    cached_val_1: value.Value = value.Value.initNil(),
    offset_1: usize = 0,

    cached_class_2: ?*value.ObjClass = null,
    cached_val_2: value.Value = value.Value.initNil(),
    offset_2: usize = 0,

    /// What an entry holds for its class. A method and a constructor are kept apart: at
    /// a site that calls `new` on a class and on an instance of it, the first is the
    /// instance's method `new` and the second the class's `initialize`.
    pub const Kind = enum(u8) {
        /// The name is a field of the class's instances, at the entry's offset.
        field,
        /// A method, public or private (ObjFunction.is_private says which).
        method,
        /// The class is the receiver, of `new`: the `initialize` its instances are made by.
        constructor,
    };

    /// The field offset cached for `class` at this site, if the name is one of its fields.
    pub fn fieldOffset(self: *const InlineCache, class: *value.ObjClass) ?usize {
        if (self.cached_class_1 == class and self.kind_1 == .field) return self.offset_1;
        if (self.cached_class_2 == class and self.kind_2 == .field) return self.offset_2;
        return null;
    }

    /// The method of `kind` cached for `class` at this site.
    pub fn cachedMethod(self: *const InlineCache, class: *value.ObjClass, kind: Kind) ?value.Value {
        std.debug.assert(kind != .field);
        if (self.cached_class_1 == class and self.kind_1 == kind) return self.cached_val_1;
        if (self.cached_class_2 == class and self.kind_2 == kind) return self.cached_val_2;
        return null;
    }

    /// Records that the site's name is `class`'s field at `offset`.
    pub fn rememberField(self: *InlineCache, class: *value.ObjClass, offset: usize) void {
        self.remember(class, .field, value.Value.initNil(), offset);
    }

    /// Records that the site's name is `class`'s `method`, of `kind`.
    pub fn rememberMethod(self: *InlineCache, class: *value.ObjClass, kind: Kind, method: value.Value) void {
        std.debug.assert(kind != .field);
        self.remember(class, kind, method, 0);
    }

    /// The first entry if it is free or this class's of this kind already, else the second.
    fn remember(self: *InlineCache, class: *value.ObjClass, kind: Kind, val: value.Value, offset: usize) void {
        if (self.cached_class_1 == null or (self.cached_class_1 == class and self.kind_1 == kind)) {
            self.cached_class_1 = class;
            self.kind_1 = kind;
            self.cached_val_1 = val;
            self.offset_1 = offset;
        } else {
            self.cached_class_2 = class;
            self.kind_2 = kind;
            self.cached_val_2 = val;
            self.offset_2 = offset;
        }
    }
};

pub const DebugSpan = struct {
    ip: u32,
    source_offset: u32,
};

/// A keyword parameter of a def: its name's constant (the Symbol a call's keyword Map is
/// keyed by), and whether a call must give it (it has no default).
pub const Keyword = struct { name: u32, required: bool };

/// Set of live chunks whose constant pools are GC roots.
///
/// A chunk under compilation is not reachable from any ObjFunction yet (the
/// top-level chunk only gets wrapped in interpret(), an imported module's chunk
/// only after compile() returns), so constants copied into it would otherwise be
/// swept by a GC triggered mid-compile. Chunks register themselves on the first
/// heap constant and unregister in Chunk.free, so the registry never holds a
/// dangling chunk pointer.
pub const ChunkRegistry = struct {
    chunks: std.ArrayList(*Chunk) = .empty,

    pub fn track(self: *ChunkRegistry, allocator: std.mem.Allocator, c: *Chunk) !void {
        if (c.registry != null) return;
        try self.chunks.append(allocator, c);
        c.registry = self;
        c.registry_index = self.chunks.items.len - 1;
    }

    pub fn untrack(self: *ChunkRegistry, c: *Chunk) void {
        const idx = c.registry_index;
        std.debug.assert(idx < self.chunks.items.len and self.chunks.items[idx] == c);
        _ = self.chunks.swapRemove(idx);
        if (idx < self.chunks.items.len) self.chunks.items[idx].registry_index = idx;
        c.registry = null;
        c.registry_index = 0;
    }

    /// Detaches every still-registered chunk (e.g. a stack chunk freed after
    /// its VM) so a later Chunk.free does not touch the destroyed registry.
    pub fn deinit(self: *ChunkRegistry, allocator: std.mem.Allocator) void {
        for (self.chunks.items) |c| {
            c.registry = null;
            c.registry_index = 0;
        }
        self.chunks.deinit(allocator);
    }
};

/// The big-endian 16-bit operand at `at` of `code`, as the compiler writes one (a wide
/// constant, slot or cache index).
pub inline fn readU16(code: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, code[at..][0..2], .big);
}

/// The big-endian 32-bit operand at `at` of `code`: a jump offset.
pub inline fn readU32(code: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, code[at..][0..4], .big);
}

pub const Chunk = struct {
    code: std.ArrayList(u8),
    inline_caches: std.ArrayList(InlineCache),
    global_caches: std.ArrayList(GlobalCache) = .empty,
    debug_spans: std.ArrayList(DebugSpan),
    constants: value.ValueArray,
    max_stack_slots: usize,
    local_count: usize,
    local_names: std.ArrayList([]const u8), // For the debugger, which shows them
    /// What a debugger needs of it; null but in a debug run.
    debug: ?*stops.DebugInfo = null,
    /// A def's keyword parameters, which the VM checks a call's keywords against; any
    /// keyword is taken besides them when `open_keywords` (it declares `**opts`).
    keywords: std.ArrayList(Keyword) = .empty,
    open_keywords: bool = false,
    // GC root registration (see ChunkRegistry). A registered chunk must not be
    // moved by value, since the registry stores its address.
    registry: ?*ChunkRegistry = null,
    registry_index: usize = 0,

    pub fn init() Chunk {
        return .{
            .code = .empty,
            .inline_caches = .empty,
            .debug_spans = .empty,
            .constants = .empty,
            .max_stack_slots = 0,
            .local_count = 0,
            .local_names = .empty,
        };
    }

    /// Writes a single byte (either an OpCode or an Operand)
    pub fn write(self: *Chunk, allocator: std.mem.Allocator, byte: u8, source_offset: u32) !void {
        try self.code.append(allocator, byte);
        // Highly compressed RLE: Only append if the offset changed!
        if (self.debug_spans.items.len == 0 or self.debug_spans.items[self.debug_spans.items.len - 1].source_offset != source_offset) {
            try self.debug_spans.append(allocator, .{ .ip = @intCast(self.code.items.len - 1), .source_offset = source_offset });
        }
    }

    /// Convenience wrapper to write an OpCode enum
    pub fn writeOp(self: *Chunk, allocator: std.mem.Allocator, op: OpCode, source_offset: u32) !void {
        try self.write(allocator, @backingInt(op), source_offset);
    }

    /// Adds a Value to the constant pool and returns its 0-based index
    pub fn addConstant(self: *Chunk, allocator: std.mem.Allocator, val: value.Value) !usize {
        try self.constants.append(allocator, val);
        return self.constants.items.len - 1; // Return usize
    }

    /// O(log N) binary search for lightning-fast stack traces
    pub fn getOffset(self: *const Chunk, target_ip: usize) u32 {
        const spans = self.debug_spans.items;
        if (spans.len == 0) return 0;

        var left: usize = 0;
        var right: usize = spans.len - 1;
        var result_offset: u32 = 0;

        while (left <= right) {
            const mid = left + (right - left) / 2;
            const span = spans[mid];

            if (span.ip <= target_ip) {
                // This span is valid, but there might be a closer one to the right
                result_offset = span.source_offset;
                left = mid + 1;
            } else {
                // This span is too far ahead, search the left half
                if (mid == 0) break; // Prevent usize underflow
                right = mid - 1;
            }
        }

        return result_offset;
    }

    /// How many bytes the instruction at `at` takes, its opcode's among them.
    pub fn instructionSize(self: *const Chunk, at: usize) usize {
        const code = self.code.items;
        const operands: usize = switch (operandsOf(@fromBackingInt(code[at]))) {
            .none => 0,
            .constant, .local, .upvalue, .count => 1,
            .constant_wide, .local_wide, .local_constant, .count_wide, .count_pair, .call, .kwarg => 2,
            .kwarg_wide, .global, .property => 3,
            .global_wide, .property_wide => 4,
            .invoke => 5,
            .invoke_wide => 6,
            .for_next => 2 + JUMP_OPERAND_SIZE,
            .jump, .loop => JUMP_OPERAND_SIZE,
            .switch_table => 1 + @as(usize, code[at + 1]) * SWITCH_ENTRY_SIZE + JUMP_OPERAND_SIZE,
            .switch_table_wide => 2 + @as(usize, readU16(code, at + 1)) * SWITCH_ENTRY_SIZE + JUMP_OPERAND_SIZE,
            .closure => 1 + self.upvaluesOf(code[at + 1]) * UPVALUE_DESCRIPTOR_SIZE,
            .stop => STOP_OPERAND_SIZE,
            .closure_wide => 2 + self.upvaluesOf(readU16(code, at + 1)) * UPVALUE_DESCRIPTOR_SIZE,
        };
        return 1 + operands;
    }

    fn upvaluesOf(self: *const Chunk, function: usize) usize {
        return self.constants.items[function].asFunction().upvalue_count;
    }

    /// Where the instruction that ends at `ip` starts: the one a frame ran last. Found from
    /// the chunk's start, as code is read only forward: for a debugger, not for a run.
    pub fn instructionBefore(self: *const Chunk, ip: usize) ?usize {
        var at: usize = 0;
        while (at < ip) {
            const next = at + self.instructionSize(at);
            if (next >= ip) return if (next == ip) at else null;
            at = next;
        }
        return null;
    }

    pub fn addInlineCache(self: *Chunk, allocator: std.mem.Allocator) !usize {
        const idx = self.inline_caches.items.len;
        try self.inline_caches.append(allocator, InlineCache{});
        return idx;
    }

    pub fn addGlobalCache(self: *Chunk, allocator: std.mem.Allocator) !usize {
        const idx = self.global_caches.items.len;
        try self.global_caches.append(allocator, .{});
        return idx;
    }

    /// Leaves the registry: a function owns the chunk, compiled, and marks its constants
    /// while it lives.
    pub fn untrack(self: *Chunk) void {
        if (self.registry) |r| r.untrack(self);
    }

    pub fn free(self: *Chunk, allocator: std.mem.Allocator) void {
        self.untrack();
        self.code.deinit(allocator);
        self.inline_caches.deinit(allocator);
        self.global_caches.deinit(allocator);
        self.debug_spans.deinit(allocator);
        self.constants.deinit(allocator);
        self.keywords.deinit(allocator);
        if (self.debug) |info| info.release();
        for (self.local_names.items) |name| allocator.free(name);
        self.local_names.deinit(allocator);
        self.* = init();
    }
};
