//! Compiles a parsed and resolved AST into a bytecode chunk for the VM. `Compiler.compile`
//! walks the tree, with local and upvalue bookkeeping from `scope.zig` and bytecode emission
//! from `emitter.zig`, and the root compiler runs the verifier over the finished chunk. The
//! first error is kept as a `CompileFailure` for `errorDiagnostic` to report.

const std = @import("std");
const import_path = @import("../core/import_path.zig");
const import_kind = @import("../core/import_kind.zig");
const macros = @import("macros.zig");
const ast = @import("../core/ast.zig");
const chunk = @import("../vm/chunk.zig");
const value = @import("../core/value.zig");
const limits = @import("../core/limits.zig");
const common_errors = @import("../core/errors.zig");
const resolver = @import("../core/resolver.zig");
const verifier = @import("../vm/verifier.zig");
const VM = @import("../vm/vm.zig").VM;
const manifest = @import("../stdlib/manifest.zig");
const scope_mod = @import("scope.zig");
const emitter_mod = @import("emitter.zig");
const Document = @import("../frontend/document.zig").Document;
const StopWriter = @import("stop_writer.zig").StopWriter;
const Debugging = @import("../vm/debugging.zig").Debugging;
const SCRIPT = @import("../vm/debugging.zig").SCRIPT;
const LineIndex = @import("../core/line_index.zig").LineIndex;
const identifier = @import("../core/identifier.zig");

/// Room for a compile error message such as "'cube' is a built-in and can't be assigned".
const MAX_FAILURE_MESSAGE_LEN = 192;
/// The hidden locals a `for` loop keeps its state in: the iterable, how far it has got, a
/// Map's token and the position its walk ends at (VM.pushForElement).
const FOR_STATE_SLOTS = 4;

pub const CompileError = error{
    /// A call passed two blocks (`f(&b) { ... }`), or `yield` was given one.
    UnexpectedBlock,
    OutOfMemory,
    UnknownNode,
    TooManyConstants,
    TooManyLocals,
    TooManyArguments,
    ProtectedSymbol,
    CorruptedBytecode,
    VariableAlreadyDeclared,
    AstTooDeep,
    TooManyParameters,
    TooManyInlineCaches,
    TooManyGlobalCaches,
    /// `yield`, `block_given?` or `super` where there is no method to refer to.
    OutsideMethod,
    /// A debugger's line names a variable the block that paused doesn't capture.
    VariableNotCaptured,
    /// `*` or `**` outside an array, a hash or a call's arguments.
    MisplacedSplat,
    /// `attr_reader`, `attr_writer` or `attr_accessor` given something other than a name
    /// written as a symbol or a string.
    InvalidAttribute,
    /// A `test` block somewhere other than the top level of a file, or without a name
    /// written as a string and a block.
    InvalidTest,
};

/// The first error of a failed compile: where it happened and what went wrong, for callers
/// to report like a syntax error (Compiler.errorDiagnostic). Before, they could only print
/// the error name, such as "error.ProtectedSymbol".
pub const CompileFailure = struct {
    /// Byte offset of the node being compiled.
    offset: u32,
    code: common_errors.Code,
    buf: [MAX_FAILURE_MESSAGE_LEN]u8 = undefined,
    len: usize = 0,

    pub fn message(self: *const CompileFailure) []const u8 {
        return self.buf[0..self.len];
    }
};

/// What a compile error means to the script's author, when its raise site didn't say more.
fn describeError(err: CompileError) []const u8 {
    return switch (err) {
        error.OutOfMemory => "out of memory while compiling",
        error.TooManyConstants => "this function has too many constants (literals and names); split it up",
        error.TooManyLocals => std.fmt.comptimePrint("too many variables in one function (at most {d}, and {d} captured from outside)", .{ limits.MAX_LOCALS, limits.MAX_UPVALUES }),
        error.TooManyArguments => std.fmt.comptimePrint("a call takes at most {d} arguments", .{limits.MAX_ARGS}),
        error.TooManyParameters => std.fmt.comptimePrint("a function takes at most {d} parameters", .{limits.MAX_ARGS}),
        error.TooManyInlineCaches => std.fmt.comptimePrint("too many method calls in one script (at most {d})", .{limits.MAX_INLINE_CACHES + 1}),
        error.TooManyGlobalCaches => std.fmt.comptimePrint("too many uses of top-level variables in one script (at most {d})", .{limits.MAX_INLINE_CACHES + 1}),
        error.AstTooDeep => "the code is nested too deeply",
        error.UnexpectedBlock => "a call takes one block: a &block argument or a do/{ } block, not both",
        error.ProtectedSymbol => "a built-in name can't be redefined",
        error.VariableAlreadyDeclared => "this name is already defined",
        error.OutsideMethod => "yield, block_given? and super are only valid inside a def",
        error.VariableNotCaptured => "the block that paused doesn't use this variable, so it can't be reached from here",
        error.MisplacedSplat => "'*' and '**' only spread values inside an array, a hash or a call's arguments",
        error.InvalidAttribute => "attr_reader, attr_writer and attr_accessor take names as symbols or strings",
        error.InvalidTest => macros.TEST_FORM_HELP,
        error.UnknownNode, error.CorruptedBytecode => "internal compiler error",
    };
}

/// A compile error's stable code (see common_errors.Code).
fn codeOf(err: CompileError) common_errors.Code {
    return switch (err) {
        error.UnexpectedBlock => .@"unexpected-block",
        error.OutOfMemory => .@"out-of-memory",
        error.UnknownNode, error.CorruptedBytecode => .@"internal-error",
        error.TooManyConstants => .@"too-many-constants",
        error.TooManyLocals => .@"too-many-variables",
        error.TooManyArguments => .@"too-many-arguments",
        error.TooManyParameters => .@"too-many-parameters",
        error.ProtectedSymbol => .@"builtin-redefined",
        error.VariableAlreadyDeclared => .@"import-collision",
        error.AstTooDeep => .@"nesting-too-deep",
        error.TooManyInlineCaches => .@"too-many-calls",
        error.TooManyGlobalCaches => .@"too-many-global-uses",
        error.OutsideMethod => .@"outside-method",
        error.VariableNotCaptured => .@"variable-not-captured",
        error.MisplacedSplat => .@"misplaced-splat",
        error.InvalidAttribute => .@"invalid-attribute",
        error.InvalidTest => .@"invalid-test",
    };
}

/// What a file's test blocks share (Compiler.testSupport).
const TestSupport = struct {
    /// The constant slots of the natives a test calls (stdlib/manifest.zig's `test_block`).
    begin: usize,
    pass: usize,
    fail: usize,
    /// The hidden local a failed test's error waits in while its native is pushed.
    error_slot: u16,
};

/// How many values a call pushed for its arguments, and how (see chunk.CallFlags).
const CallArgs = struct {
    count: usize,
    flags: chunk.CallFlags = .{},
};

/// Where a function's parameters live in its frame: slot 0 is the closure, then the
/// positionals (a splat among them), the keyword map when it takes keywords, the block,
/// and one slot per keyword parameter.
const ParamLayout = struct {
    /// The positional slots, the keyword map's included.
    arity: u8,
    min_args: u8,
    splat_pos: ?u8,
    has_kwargs: bool,
    /// The keyword map's slot; 0 without one.
    map_slot: u8,

    fn of(params: []const ast.Param) error{TooManyParameters}!ParamLayout {
        var positionals: usize = 0;
        var keywords: usize = 0;
        var required: usize = 0;
        var splat_pos: ?usize = null;
        var has_kwargs = false;
        for (params) |p| {
            if (p.is_keyword) keywords += 1;
            if (p.is_keyword or p.modifier == .double_splat) {
                has_kwargs = true;
            } else if (p.modifier == null or p.modifier == .splat) {
                if (p.modifier == .splat) splat_pos = positionals;
                positionals += 1;
            }
            if (p.modifier == null and !p.is_keyword and p.default_value == .none) required += 1;
        }
        // Frame slots and arity are u8 operands: the last keyword's slot must fit.
        const arity = positionals + @intFromBool(has_kwargs);
        if (arity + 1 + keywords > limits.MAX_ARGS) return error.TooManyParameters;
        return .{
            .arity = @intCast(arity),
            .min_args = @intCast(required),
            .splat_pos = if (splat_pos) |pos| @intCast(pos) else null,
            .has_kwargs = has_kwargs,
            .map_slot = if (has_kwargs) @intCast(positionals + 1) else 0,
        };
    }

    /// The block's slot, after the positionals (padded with nil when it isn't given).
    fn blockSlot(self: ParamLayout) u8 {
        return self.arity + 1;
    }
};

pub const Upvalue = scope_mod.Upvalue;
pub const Local = scope_mod.Local;
pub const LoopState = scope_mod.LoopState;
pub const UnwindEntry = scope_mod.UnwindEntry;
pub const EnsureRegion = scope_mod.EnsureRegion;
pub const PausedScope = scope_mod.PausedScope;
pub const NAMESPACE_SEPARATOR = scope_mod.NAMESPACE_SEPARATOR;

pub const Compiler = struct {
    allocator: std.mem.Allocator,
    tree: *const ast.Tree,

    // Track script globals purely by String Slice to decouple from AST integer IDs
    /// Each with the offset it is first assigned at.
    script_globals: std.StringHashMapUnmanaged(u32) = .empty,
    imported_symbols: std.StringHashMapUnmanaged(void) = .empty,

    symbols: []const resolver.ScopeKind,
    token_starts: []const u32, // Map AST nodes back to Lexer byte offsets
    current_source_offset: u32, // Implictly passed to Chunk
    current_chunk: *chunk.Chunk,
    vm: *VM,

    /// Set on the root compiler when compiling fails (see CompileFailure).
    failure: ?CompileFailure = null,

    // Lexical Scope Tracking
    enclosing: ?*Compiler = null,
    function: ?*value.ObjFunction = null,
    is_method: bool = false,
    /// Set (on the root compiler) when compiling an imported module: every function
    /// compiled for it resolves globals in the module's own namespace.
    module_namespace: ?*value.Namespace = null,
    /// Set (on the root compiler) to the path of the file being compiled, relative to the
    /// project root: its relative imports are its neighbours (core/import_path.zig).
    module_path: []const u8 = "",
    /// Whether the file's `test("name") do ... end` blocks are compiled, which `kupcad test`
    /// asks for the file it tests; everywhere else (a build, a preview, an imported module)
    /// a test block compiles to nothing, as Zig's do.
    compile_tests: bool = false,
    /// What every test block of the file shares, made at the first (testSupport).
    test_support: ?TestSupport = null,
    /// Set while a test block's body is about to be compiled: the next child compiler is its
    /// body's (`is_test_body`).
    test_body_next: bool = false,
    /// This compiler compiles a test block's body, where a `break` out of no loop is an
    /// error: the block is given to no method for it to leave.
    is_test_body: bool = false,
    active_namespaces: usize = 0,
    has_export_module: bool = false,
    // Lexical Scope tracking
    namespace_stack: std.ArrayList([]const u8) = .empty,
    /// The hidden local holding `self` for each class, module or singleton body being
    /// compiled, innermost last (enterNamespaceSelf).
    namespace_selfs: std.ArrayList(u16) = .empty,

    upvalues: std.ArrayList(Upvalue) = .empty,
    locals: std.ArrayList(Local) = .empty,
    /// Each named local's slot, by name (ids are interned, so one per name): a lookup
    /// scanned every local before, and a def with tens of thousands of them took minutes.
    local_slots: std.AutoHashMapUnmanaged(ast.StringId, u16) = .empty,
    loops: std.ArrayList(LoopState) = .empty,
    // Enclosing rescue/ensure regions of the current function, innermost last
    unwind_stack: std.ArrayList(UnwindEntry) = .empty,

    /// The slot of each constant of `current_chunk` (emitter.makeConstant): strings by
    /// their text, every other value by its bits.
    string_slots: std.StringHashMapUnmanaged(u32) = .empty,
    constant_slots: std.AutoHashMapUnmanaged(u64, u32) = .empty,

    // --- DOD Zero-Waste Compilation Buffers ---
    scratch_ops: std.ArrayList(ast.BinaryOp) = .empty,
    scratch_rights: std.ArrayList(ast.NodeIndex) = .empty,

    current_stack_depth: usize = 0,
    max_stack_depth: usize = 0,
    max_local_slot: usize = 0,
    ast_depth: usize = 0, // Tracks absolute recursion depth

    /// Set (on the root compiler) for an expression typed at a debugger's pause: the
    /// variables of the code that paused (forPause).
    paused_scope: ?*PausedScope = null,

    /// The document compiled, which a debug run's stops take their places from; null for a tree
    /// built by hand.
    document: ?*const Document = null,
    /// Writes the stops of a debug run (the root's, held by `compile`); null in any other.
    stops: ?*StopWriter = null,

    // Hidden frame slot that emitVariableStore parks a value in to reorder the
    // stack; allocated on first use, once per function.
    scratch_slot: ?u16 = null,

    // --- Mixin Forwarding (Decoupled Modules) ---
    pub const classifyVariable = scope_mod.classifyVariable;
    pub const refuseLost = scope_mod.refuseLost;
    pub const buildFullyQualifiedPath = scope_mod.buildFullyQualifiedPath;
    pub const addLocal = scope_mod.addLocal;
    pub const resolveLocal = scope_mod.resolveLocal;
    pub const resolveUpvalue = scope_mod.resolveUpvalue;
    pub const resolveSelfUpvalue = scope_mod.resolveSelfUpvalue;
    pub const addUpvalue = scope_mod.addUpvalue;
    pub const isScriptGlobal = scope_mod.isScriptGlobal;
    pub const insideDef = scope_mod.insideDef;
    pub const writesScriptGlobal = scope_mod.writesScriptGlobal;

    /// The namespace of the module being compiled (null for the main script).
    pub fn rootModuleNamespace(self: *const Compiler) ?*value.Namespace {
        return self.rootCompiler().module_namespace;
    }

    pub fn rootCompiler(self: *const Compiler) *const Compiler {
        var root = self;
        while (root.enclosing) |parent| root = parent;
        return root;
    }
    pub const getNextLocalSlot = scope_mod.getNextLocalSlot;

    pub const JumpTableOffsets = emitter_mod.JumpTableOffsets;
    pub const emitJumpTable = emitter_mod.emitJumpTable;
    pub const simulatePush = emitter_mod.simulatePush;
    pub const simulatePop = emitter_mod.simulatePop;
    pub const emitInlineCacheIndex = emitter_mod.emitInlineCacheIndex;
    pub const emitGetGlobal = emitter_mod.emitGetGlobal;
    pub const emitDefineGlobal = emitter_mod.emitDefineGlobal;
    pub const emitSetGlobal = emitter_mod.emitSetGlobal;
    pub const emitByte = emitter_mod.emitByte;
    pub const emitOp = emitter_mod.emitOp;
    pub const emitDropUnder = emitter_mod.emitDropUnder;
    pub const emitBinaryOp = emitter_mod.emitBinaryOp;
    pub const makeConstant = emitter_mod.makeConstant;
    pub const emitConstant = emitter_mod.emitConstant;
    pub const emitJump = emitter_mod.emitJump;
    pub const patchJump = emitter_mod.patchJump;
    pub const emitLoop = emitter_mod.emitLoop;
    pub const emitForNext = emitter_mod.emitForNext;
    pub const makeMethodNameConstant = emitter_mod.makeMethodNameConstant;
    pub const makeStringConstant = emitter_mod.makeStringConstant;
    pub const makeSymbolConstant = emitter_mod.makeSymbolConstant;
    pub const emitOpWithOperand = emitter_mod.emitOpWithOperand;
    pub const writeJumpOffset = emitter_mod.writeJumpOffset;

    /// A compiler for a parsed document: its tree, resolved symbols and token offsets.
    pub fn forDocument(allocator: std.mem.Allocator, doc: *const Document, output_chunk: *chunk.Chunk, vm: *VM) Compiler {
        var self = init(allocator, &doc.tree, doc.symbols, doc.tokens.starts, output_chunk, vm);
        self.document = doc;
        return self;
    }

    /// A compiler for what is typed at a debugger's pause, as a block written where the code
    /// paused: `func` (rooted by the caller, its chunk set) is the block's function and
    /// `scope` what it can name; `in_method` when that code is a method's, or a block's in one.
    pub fn forPause(allocator: std.mem.Allocator, doc: *const Document, func: *value.ObjFunction, scope: *PausedScope, in_method: bool, vm: *VM) CompileError!Compiler {
        var self = forDocument(allocator, doc, @ptrCast(@alignCast(func.chunk.?)), vm);
        self.function = func;
        self.module_namespace = func.namespace;
        self.paused_scope = scope;
        self.is_method = in_method;
        errdefer self.deinit();
        try self.addLocal(.none, 0); // the block itself, or the method's `self`
        // Where the code is written, the names of its classes are looked up first, and in
        // the body of one it is `self`, which the run is given where a method's is
        var namespaces = std.mem.splitSequence(u8, scope.namespace, NAMESPACE_SEPARATOR);
        if (scope.namespace.len > 0) while (namespaces.next()) |namespace| try self.namespace_stack.append(allocator, namespace);
        if (scope.receiver == .body) try self.namespace_selfs.append(allocator, 0);
        return self;
    }

    pub fn init(
        allocator: std.mem.Allocator,
        tree: *const ast.Tree,
        symbols: []const resolver.ScopeKind,
        token_starts: []const u32,
        output_chunk: *chunk.Chunk,
        vm: *VM,
    ) Compiler {
        return .{
            .allocator = allocator,
            .tree = tree,
            .script_globals = .empty,
            .imported_symbols = .empty,
            .symbols = symbols,
            .token_starts = token_starts,
            .current_chunk = output_chunk,
            .vm = vm,
            .enclosing = null,
            .function = null,
            .is_method = false,
            .has_export_module = false,
            .namespace_stack = .empty,
            .upvalues = .empty,
            .locals = .empty,
            .loops = .empty,
            .scratch_ops = .empty,
            .scratch_rights = .empty,
            .current_stack_depth = 0,
            .max_stack_depth = 0,
            .ast_depth = 0,
            .current_source_offset = 0,
            .max_local_slot = 0,
        };
    }

    pub fn deinit(self: *Compiler) void {
        self.upvalues.deinit(self.allocator);
        self.script_globals.deinit(self.allocator);
        self.imported_symbols.deinit(self.allocator);
        self.locals.deinit(self.allocator);
        self.local_slots.deinit(self.allocator);
        for (self.loops.items) |*loop| {
            loop.exit_jumps.deinit(self.allocator);
        }
        self.loops.deinit(self.allocator);
        self.unwind_stack.deinit(self.allocator);
        self.scratch_ops.deinit(self.allocator);
        self.scratch_rights.deinit(self.allocator);
        self.namespace_stack.deinit(self.allocator);
        self.namespace_selfs.deinit(self.allocator);
        self.string_slots.deinit(self.allocator);
        self.constant_slots.deinit(self.allocator);
    }

    // --- Compilation Engine ---

    pub fn compile(self: *Compiler, root: ast.NodeIndex) CompileError!void {
        const compiled = if (self.debugRun()) |debugging| self.compileToDebug(debugging, root) else self.compileRoot(root);
        compiled catch |err| return self.fail(err, "{s}", .{describeError(err)});
    }

    /// The debug run a file is compiled for; null in any other run, and for what is typed at
    /// its pauses, which stops nowhere.
    fn debugRun(self: *const Compiler) ?*Debugging {
        if (self.enclosing != null or self.paused_scope != null or self.document == null) return null;
        return self.vm.debugging;
    }

    fn compileToDebug(self: *Compiler, debugging: *Debugging, root: ast.NodeIndex) CompileError!void {
        var stops: StopWriter = try .init(debugging.allocator, self.document.?);
        defer stops.deinit();
        self.stops = &stops;
        defer self.stops = null;
        try self.compileRoot(root);
        try debugging.fileCompiled(if (self.module_namespace) |namespace| namespace.path else SCRIPT, stops.table);
    }

    /// In a debug run, a stop where `node_idx` starts; nothing in any other.
    fn emitStop(self: *Compiler, node_idx: ast.NodeIndex) CompileError!void {
        if (self.stops) |stops| try stops.stopAt(self, node_idx);
    }

    /// Throws on the error on top of the stack, which the script raised before; placed at the
    /// `begin` it leaves, where it was at the last line of the `rescue` that didn't take it.
    fn emitThrowOn(self: *Compiler, begin_offset: u32) CompileError!void {
        self.current_source_offset = begin_offset;
        try self.emitOp(.op_throw);
        if (self.stops) |stops| try stops.throwsOn(self);
    }

    /// The first compile error as a diagnostic (its message lives as long as the compiler).
    pub fn errorDiagnostic(self: *const Compiler) ?common_errors.Diagnostic {
        const failure = if (self.failure) |*f| f else return null;
        return .{ .loc = .{ .offset = failure.offset, .length = 1, .file_id = 0 }, .code = failure.code, .message = failure.message() };
    }

    /// The first compile error as "line:col: message [code]" (`Diagnostic.formatLine`),
    /// owned by the caller; null when the compiler kept none, or it can't be allocated.
    pub fn errorLine(self: *const Compiler, allocator: std.mem.Allocator, line_index: *const LineIndex) ?[]u8 {
        const found = self.errorDiagnostic() orelse return null;
        return found.formatLine(allocator, line_index) catch null;
    }

    /// Records the first compile error (on the root compiler, which the caller holds) and
    /// returns `err`. Later ones are fallout of the first as it propagates.
    pub fn fail(self: *Compiler, err: CompileError, comptime fmt: []const u8, args: anytype) CompileError {
        var root = self;
        while (root.enclosing) |outer| root = outer;
        if (root.failure == null) {
            var failure: CompileFailure = .{ .offset = self.current_source_offset, .code = codeOf(err) };
            // A message too long for the buffer (a huge name) falls back to the generic one.
            const msg = std.mem.print(&failure.buf, fmt, args) catch
                std.mem.print(&failure.buf, "{s}", .{describeError(err)}) catch unreachable;
            failure.len = msg.len;
            root.failure = failure;
        }
        return err;
    }

    fn compileRoot(self: *Compiler, root: ast.NodeIndex) CompileError!void {
        if (root == .none) {
            try self.emitOp(.op_nil);
        } else {
            // A block stops at each of its statements; `def f = x` has none but its value
            if (self.tree.getNode(root)) |body| if (body.tag != .block and body.tag != .begin_stmt) try self.emitStop(root);
            try self.compileNode(root);
        }
        try self.emitOp(.op_return);
        self.current_chunk.max_stack_slots = self.max_stack_depth;
        self.current_chunk.local_count = @max(self.locals.items.len, self.max_local_slot + 1);

        // Verify bytecode integrity before allowing execution. Only the root verifies: it
        // checks every nested function's chunk too, knowing its locals and upvalues, which a
        // child compiler can't (its function's counts are set after its body compiles).
        if (self.enclosing == null) {
            const captured = if (self.function) |f| f.upvalue_count else 0;
            verifier.verifyFunctionChunk(self.allocator, self.current_chunk, captured) catch return error.CorruptedBytecode;
        }
    }

    /// Compiles one node; an error is recorded at the innermost node it came from (at that
    /// node's own position, even if it was raised after compiling its children).
    fn compileNode(self: *Compiler, node_idx: ast.NodeIndex) CompileError!void {
        const node_offset = if (self.tree.getNode(node_idx)) |node|
            (if (node.main_token < self.token_starts.len) self.token_starts[node.main_token] else self.current_source_offset)
        else
            self.current_source_offset;
        self.compileNodeAt(node_idx) catch |err| {
            self.current_source_offset = node_offset;
            return self.fail(err, "{s}", .{describeError(err)});
        };
    }

    // --- The Lean Routing Table ---
    fn compileNodeAt(self: *Compiler, node_idx: ast.NodeIndex) CompileError!void {
        if (node_idx == .none) return;

        // AST Depth Breaker. The parser bounds tree depth already, but trees can be
        // built programmatically and wrapper nodes (def -> begin -> block) add levels
        // the parser doesn't count, so this must be a real error, not an assert.
        if (self.ast_depth >= limits.MAX_AST_DEPTH) return error.AstTooDeep;
        self.ast_depth += 1;
        defer self.ast_depth -= 1;

        // Track where we started
        const expected_entry_depth = self.current_stack_depth;

        const node = self.tree.getNode(node_idx) orelse return error.UnknownNode;

        if (node.main_token < self.token_starts.len) {
            self.current_source_offset = self.token_starts[node.main_token];
        }

        switch (node.tag) {
            // Primitives
            .number => {
                const val = self.tree.number(node);
                try self.emitConstant(value.Value.initNumber(val));
            },
            .string => {
                const str_content = self.tree.getString(self.tree.stringId(node));
                const str_idx = try self.makeStringConstant(str_content);
                try self.emitOpWithOperand(.op_constant, .op_constant_wide, str_idx);
            },
            .symbol => {
                const sym_str = self.tree.getString(self.tree.stringId(node));
                const sym_idx = try self.makeSymbolConstant(sym_str);
                try self.emitOpWithOperand(.op_constant, .op_constant_wide, sym_idx);
            },
            .boolean => {
                const val = self.tree.boolean(node);
                if (val) try self.emitOp(.op_true) else try self.emitOp(.op_false);
            },

            // Extracted Node Handlers
            .identifier => try self.compileIdentifier(node, node_idx),
            .singleton_class => try self.compileSingletonClass(node),
            .return_stmt => try self.compileReturnStmt(node),
            .next_stmt => try self.compileNextStmt(node),
            .break_stmt => try self.compileBreakStmt(node),
            .assignment => try self.compileAssignment(node, node_idx),
            .rescue_modifier => try self.compileRescueModifier(node, expected_entry_depth),
            .namespace_access => try self.compileNamespaceAccess(node),
            .import_stmt => try self.compileImportStmt(node),
            .export_stmt => try self.compileExportStmt(node),
            .def_stmt, .lambda_expr => try self.compileDefStmt(node, node_idx),
            .index_access => try self.compileIndexAccess(node),
            .index_assignment => try self.compileIndexAssignment(node),
            .unary_op => try self.compileUnaryOp(node, node_idx),
            .binary_op => try self.compileBinaryOp(node_idx),
            .array_literal => try self.compileArrayLiteral(node),
            .hash_literal => try self.compileHashLiteral(node),
            .case_stmt => try self.compileCaseStmt(node),
            .begin_stmt => try self.compileBeginStmt(node),
            .method_call => try self.compileMethodCall(node),
            .if_stmt => try self.compileIfStmt(node, expected_entry_depth),
            .self_expr => try self.emitPushSelf(),
            .while_stmt => try self.compileWhileStmt(node, expected_entry_depth),
            .for_stmt => try self.compileForStmt(node, expected_entry_depth),
            .ternary_op => try self.compileTernaryOp(node, expected_entry_depth),
            .range => try self.compileRange(node),
            .interpolated_string => try self.compileInterpolatedString(node),
            .interpolated_symbol => {
                try self.compileInterpolatedString(node);
                try self.emitOp(.op_to_symbol);
            },
            .multiple_assignment => try self.compileMultipleAssignment(node),
            .class_stmt => try self.compileClassStmt(node, node_idx),
            .module_stmt => try self.compileModuleStmt(node),
            .super_call => try self.compileSuperCall(node),
            .property_assignment => try self.compilePropertyAssignment(node),
            .block => try self.compileBlock(node),
            .nil => try self.emitOp(.op_nil),

            // Every tag is listed: an unhandled node used to compile to nil, which is how a
            // half-built `for` parsed and then did nothing. A new tag is a Zig compile error.
            // Arrays, calls and hashes compile their splats themselves.
            .splat_expr, .double_splat_expr => return error.MisplacedSplat,
            // Documents with parse errors are never compiled.
            .invalid => return error.UnknownNode,
        }

        // Every compiled node is an expression in KupCAD.
        // It MUST result in exactly ONE net value pushed to the stack
        if (node.tag != .return_stmt and node.tag != .break_stmt and node.tag != .next_stmt and node.tag != .class_stmt and node.tag != .module_stmt) {
            std.debug.assert(self.current_stack_depth == expected_entry_depth + 1);
        }
    }

    // --- AST Node Compilers ---

    fn compileIdentifier(self: *Compiler, node: *const ast.Node, node_idx: ast.NodeIndex) CompileError!void {
        // Ensure the Resolver properly mapped this node
        std.debug.assert(@backingInt(node_idx) < self.symbols.len);

        const sym = self.symbols[@backingInt(node_idx)];
        const name_id = self.tree.stringId(node);
        const name_str = self.tree.getString(name_id);

        // `block_given?` without parentheses is the intrinsic too (it used to be looked up
        // as a variable: NameError). The other intrinsics need arguments, or (`yield`)
        // parse as a statement.
        if (manifest.compiler_intrinsics.get(name_str) == .block_given_chk) return self.emitBlockGiven();

        const is_local = (self.resolveLocal(name_id) != null) or
            (sym == .local);
        const is_upvalue = (try self.resolveUpvalue(name_id)) != null;
        const is_script_global = self.isScriptGlobal(name_id);

        // What the name means at run time (REPL state included). Module code never sees
        // the main script's variables: with `size = 10` there, a module's bare `size` was
        // a variable that read nil, and a `cube = 5` there turned its bare `cube` from a
        // call into the shadowed builtin itself.
        const vm_global = if (self.rootModuleNamespace() != null) self.vm.builtinGlobal(name_str) else self.vm.globals.get(name_str);

        const is_special_or_const = name_str.len == 0 or identifier.kindOf(name_str) != .local;

        // A function is called by its name, so a bare `cube` is `cube()` (unless a script
        // variable shadows it): a built-in one, or a def the VM has already, which a line of
        // a session or of a debugger finds there. Other VM globals are variables.
        const is_script_variable = is_local or is_upvalue or is_script_global;
        const is_function = !is_script_variable and !is_special_or_const and vm_global != null and (vm_global.?.isNative() or vm_global.?.isDef());
        const is_variable = !is_function and (is_script_variable or is_special_or_const or vm_global != null);

        if (!is_variable) {
            // Bare identifier that is not a known variable or constant:
            // In Ruby/KupCAD, this is a 0-argument function/method invocation!
            const name_idx = try self.makeStringConstant(name_str);
            try self.emitGetGlobal(name_idx);
            try self.emitCall(.op_call, .{ .count = 0, .flags = .{ .bare = true } });
            self.simulatePop(1); // Consumes function pointer
            self.simulatePush(1); // Pushes function return value
        } else {
            try self.emitVariableLoad(name_id, sym);
        }
    }

    fn compileSingletonClass(self: *Compiler, node: *const ast.Node) CompileError!void {
        const sc = self.tree.singletonClassPayload(node);
        try self.compileNode(sc.target); // `class << self` in a class body: the class (emitPushSelf)

        const body_node = self.tree.getNode(sc.body).?;
        const block_payload = self.tree.block(body_node);
        const stmts = self.tree.getNodes(block_payload.stmts);

        // Compile entire body as singleton methods
        try self.enterNamespaceSelf();
        defer self.leaveNamespaceSelf();
        try self.compileNamespaceBody(stmts, true);

        // Stack equilibrium: The target remains on the stack as the expression's return value
    }

    fn compileReturnStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const ret_idx = self.tree.nodeIndex(node);
        const after_depth = self.current_stack_depth + 1;
        if (ret_idx != .none) {
            try self.compileNode(ret_idx);
        } else {
            try self.emitOp(.op_nil);
        }
        try self.emitLeaveFunction(.op_return, after_depth);
    }

    /// Leaves the function with the value on top of the stack, by `op` (a return, or a
    /// block's break): every rescue/ensure region in this frame is exited first. The code
    /// after it never runs, and is compiled for `after_depth`, the statement's own value
    /// on the stack it started from: an ensure body run on the way out lowers the depth
    /// to its `begin`'s, which a `return` in an inner ensure body then kept.
    fn emitLeaveFunction(self: *Compiler, op: chunk.OpCode, after_depth: usize) CompileError!void {
        try self.emitUnwind(0);
        try self.emitOp(op);
        self.current_stack_depth = after_depth;
    }

    /// Emits the cleanup for every unwind region above `target_len`, innermost first:
    /// `op_pop_rescue` for an active handler, a run of its body for an `ensure`. The value
    /// being returned or broken with is on top of the stack and stays there.
    fn emitUnwind(self: *Compiler, target_len: usize) CompileError!void {
        var i = self.unwind_stack.items.len;
        while (i > target_len) {
            i -= 1;
            switch (self.unwind_stack.items[i]) {
                .rescue_handler => try self.emitOp(.op_pop_rescue),
                .ensure_body => |region| try self.emitEnsureCall(region),
            }
        }
    }

    /// Runs `region`'s ensure body from here and comes back, carrying the value on top of
    /// the stack through it. What lies between the `begin`'s depth and that value goes
    /// first: the jump this is part of drops it anyway, and the body is compiled for one
    /// depth.
    fn emitEnsureCall(self: *Compiler, region: *EnsureRegion) CompileError!void {
        std.debug.assert(self.current_stack_depth >= region.entryDepth());
        try self.emitDropUnder(self.current_stack_depth - region.entryDepth());
        try region.calls.append(self.allocator, try self.emitJump(.op_ensure_enter));
    }

    /// Leaves the value on top of the stack alone on a stack of `depth` below it: what a
    /// `next` or `break` does to reach its loop's depth, from an `ensure` body too, where
    /// the `begin`'s value or its exception is still on the stack. As in Ruby, the jump
    /// drops them.
    fn emitCarryTo(self: *Compiler, depth: usize) CompileError!void {
        try self.emitDropUnder(self.current_stack_depth - (depth + 1));
    }

    fn compileNextStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const next_idx = self.tree.nodeIndex(node);
        const after_depth = self.current_stack_depth + 1;
        if (next_idx != .none) {
            try self.compileNode(next_idx);
        } else {
            try self.emitOp(.op_nil);
        }
        if (self.loops.items.len > 0) {
            const cur_loop = self.loops.items[self.loops.items.len - 1];
            try self.emitUnwind(cur_loop.unwind_depth);
            try self.emitCarryTo(cur_loop.depth);
            try self.emitOp(.op_pop); // a loop has no use for the value
            try self.emitLoop(cur_loop.start);
            self.current_stack_depth = after_depth; // the code after the jump never runs
        } else if (self.enclosing != null or self.function != null) {
            try self.emitLeaveFunction(.op_return, after_depth);
        } else {
            return error.UnknownNode;
        }
    }

    fn compileBreakStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const break_idx = self.tree.nodeIndex(node);
        if (self.loops.items.len == 0 and self.is_test_body) return self.fail(error.InvalidTest, macros.TEST_BREAK_HELP, .{});
        const after_depth = self.current_stack_depth + 1;
        if (break_idx != .none) {
            try self.compileNode(break_idx);
        } else {
            try self.emitOp(.op_nil);
        }
        if (self.loops.items.len > 0) {
            const cur_loop = &self.loops.items[self.loops.items.len - 1];
            try self.emitUnwind(cur_loop.unwind_depth);
            // Out of the loop, the stack is the loop's with the value it breaks with
            try self.emitCarryTo(cur_loop.depth);
            try cur_loop.exit_jumps.append(self.allocator, try self.emitJump(.op_jump));
            self.current_stack_depth = after_depth; // the code after the jump never runs
        } else if (self.enclosing != null or self.function != null) {
            try self.emitLeaveFunction(.op_break_block, after_depth);
        } else {
            return error.UnknownNode;
        }
    }

    fn compileAssignment(self: *Compiler, node: *const ast.Node, node_idx: ast.NodeIndex) CompileError!void {
        const assign_payload = self.tree.assignment(node);
        const sym = self.symbols[@backingInt(node_idx)];
        const name_id = assign_payload.name;
        const name_str = self.tree.getString(name_id);

        if (manifest.compiler_intrinsics.has(name_str)) {
            return self.fail(error.ProtectedSymbol, "'{s}' is a built-in and can't be assigned", .{name_str});
        }

        // Intercept Instance Variables (@x) securely
        const kind = identifier.kindOf(name_str);
        if (kind == .instance_var) {
            try self.emitPushSelf(); // Stack: [self]

            // Strip '@' at compile time
            const clean_name = if (name_str.len > 1) name_str[1..] else name_str;

            if (assign_payload.op) |op| {
                try self.emitOp(.op_dup); // Stack: [self, self]
                const name_idx = try self.makeStringConstant(clean_name);
                try self.emitOpWithOperand(.op_get_ivar, .op_get_ivar_wide, name_idx);
                try self.emitInlineCacheIndex();

                try self.compileCompoundValue(op, assign_payload.value);
            } else {
                try self.compileNode(assign_payload.value); // Stack: [self, new_val]
            }

            const name_idx = try self.makeStringConstant(clean_name);
            try self.emitOpWithOperand(.op_set_property, .op_set_property_wide, name_idx);
            try self.emitInlineCacheIndex();
            return;
        }

        // Check if the variable exists locally or in an upvalue FIRST
        const local_slot = self.resolveLocal(name_id);
        const upval_slot = try self.resolveUpvalue(name_id) orelse try self.makePausedVariable(name_id);

        // If it doesn't exist locally/upvalue, and we're at the top-level, it's a global.
        // Otherwise, if it's a new local declaration inside a block:
        const is_new_local = self.enclosing != null and
            sym == .local and
            kind != .class_var and
            local_slot == null and
            upval_slot == null and
            !self.writesScriptGlobal(name_id);

        if (is_new_local) {
            const slot = self.getNextLocalSlot();
            try self.addLocal(name_id, slot);
        }

        if (assign_payload.op) |op| if (try self.emitStepLocal(op, name_id, sym, assign_payload.value)) return;

        // Evaluate RHS (with Compound Operator getters if necessary)
        if (assign_payload.op) |op| {
            try self.emitVariableLoad(name_id, sym);
            try self.compileCompoundValue(op, assign_payload.value);
        } else {
            try self.compileNode(assign_payload.value);
        }

        // Set the Target Variable
        try self.emitVariableStore(name_id, sym);
    }

    /// `x += n`, `x -= n` or `x *= n`, a local and a number literal (a folded constant), as
    /// op_add_local, op_subtract_local or op_multiply_local: one instruction for the
    /// commonest steps of a loop. False, emitting nothing, for any other (another operator, a
    /// global, an upvalue, a slot or constant past a byte), which the caller compiles.
    fn emitStepLocal(self: *Compiler, op: ast.BinaryOp, name_id: ast.StringId, sym: resolver.ScopeKind, rhs: ast.NodeIndex) CompileError!bool {
        const opcode: chunk.OpCode = switch (op) {
            .add => .op_add_local,
            .subtract => .op_subtract_local,
            .multiply => .op_multiply_local,
            else => return false,
        };
        const n = self.tryConstantFold(rhs) orelse return false;
        const storage = try self.classifyStorage(name_id, sym);
        if (storage.kind != .local or storage.index > std.math.maxInt(u8)) return false;
        const constant = try self.makeConstant(value.Value.initNumber(n));
        if (constant > std.math.maxInt(u8)) return false;
        try self.emitOp(opcode);
        try self.emitByte(@intCast(storage.index));
        try self.emitByte(@intCast(constant));
        return true;
    }

    /// The value a compound assignment stores, with the current value on the stack: for
    /// `+=` and the other arithmetic operators the result of the operation; for `||=`
    /// and `&&=` the current value when it decides, else the right-hand side, which is
    /// then evaluated only when needed. (Those two reached the emitter as binary
    /// operators it has no opcode for: "internal compiler error".)
    fn compileCompoundValue(self: *Compiler, op: ast.BinaryOp, rhs: ast.NodeIndex) CompileError!void {
        switch (op) {
            .logical_or => {
                const else_jump = try self.emitJump(.op_jump_if_false);
                const end_jump = try self.emitJump(.op_jump);
                self.patchJump(else_jump);
                try self.emitOp(.op_pop);
                try self.compileNode(rhs);
                self.patchJump(end_jump);
            },
            .logical_and => {
                const end_jump = try self.emitJump(.op_jump_if_false);
                try self.emitOp(.op_pop);
                try self.compileNode(rhs);
                self.patchJump(end_jump);
            },
            else => {
                try self.compileNode(rhs);
                try self.emitBinaryOp(op);
            },
        }
    }

    fn compileRescueModifier(self: *Compiler, node: *const ast.Node, expected_entry_depth: usize) CompileError!void {
        const rm = self.tree.rescueModifier(node);
        const rescue_jump = try self.emitJump(.op_setup_rescue);
        try self.unwind_stack.append(self.allocator, .rescue_handler);
        try self.compileNode(rm.expr);
        _ = self.unwind_stack.pop();
        try self.emitOp(.op_pop_rescue);
        const end_jump = try self.emitJump(.op_jump);

        self.patchJump(rescue_jump);

        // `op_setup_rescue` jumps here with the error value pushed to the stack
        self.current_stack_depth = expected_entry_depth + 1;

        try self.emitOp(.op_pop); // Discard error value
        try self.compileNode(rm.rescue_expr);
        self.patchJump(end_jump);
    }

    fn compileNamespaceAccess(self: *Compiler, node: *const ast.Node) CompileError!void {
        const path = self.tree.getStringLists(self.tree.nodeSpan(node));
        if (path.len == 0) {
            try self.emitOp(.op_nil);
            return;
        }
        try self.emitNamespacePath(path);
    }

    /// Pushes what `path` (`Fasteners::Nut`, not empty) names: its first name's global, then
    /// each next name the member of the one before.
    fn emitNamespacePath(self: *Compiler, path: []const ast.StringId) CompileError!void {
        // Get the root of the namespace
        const root_idx = try self.makeStringConstant(self.tree.getString(path[0]));
        try self.emitGetGlobal(root_idx);

        // Chain property accesses for the rest of the namespace path
        for (path[1..]) |segment_id| {
            const seg_idx = try self.makeStringConstant(self.tree.getString(segment_id));
            try self.emitOpWithOperand(.op_get_property, .op_get_property_wide, seg_idx);
            try self.emitInlineCacheIndex();
        }
    }

    /// Pushes what `reference` reads (core/import_kind.zig), its path resolved against the
    /// importing file's (core/import_path.zig): a file's value, from the built-in for its
    /// kind, or the module (op_import). With `keys` (a JSON file's, in braces), the values
    /// its object holds under their names, as an Array: `import_json(path, ["a", "b"])`.
    fn emitReference(self: *Compiler, reference: import_kind.Reference, keys: []const ast.AliasPair, attributes: ast.NodeIndex) CompileError!void {
        const path = std.mem.trimEnd(u8, reference.path, "/");
        const importer = self.rootCompiler().module_path;
        if (reference.kind.importer()) |func_name| {
            try self.emitGetGlobal(try self.makeStringConstant(func_name));
            const file = try import_path.resolveFile(self.allocator, importer, path);
            defer self.allocator.free(file);
            try self.emitOpWithOperand(.op_constant, .op_constant_wide, try self.pathConstant(file));
            if (keys.len > 0) {
                for (keys) |key| try self.emitOpWithOperand(.op_constant, .op_constant_wide, try self.makeStringConstant(self.tree.getString(key.original)));
                try self.emitOpWithOperand(.op_build_array, .op_build_array_wide, keys.len);
                self.simulatePop(keys.len);
                self.simulatePush(1);
            }
            var arg_count: u8 = if (keys.len > 0) 2 else 1;
            // `with { repair: false }`: the built-in's keywords, as its call would pass them
            const options = import_kind.optionsOf(self.tree, attributes);
            var option_count: usize = 0;
            for (std.enums.values(import_kind.Option)) |option| {
                const literal = options.get(option);
                if (literal == .none) continue;
                try self.emitOpWithOperand(.op_constant, .op_constant_wide, try self.makeSymbolConstant(@tagName(option)));
                try self.compileNode(literal);
                option_count += 1;
            }
            if (option_count > 0) {
                try self.emitOpWithOperand(.op_build_map, .op_build_map_wide, option_count);
                self.simulatePop(option_count * 2);
                self.simulatePush(1);
                arg_count += 1;
            }
            try self.emitCall(.op_call, .{ .count = arg_count, .flags = .{ .has_kwargs = option_count > 0 } });
            self.simulatePop(arg_count + 1);
            self.simulatePush(1);
            return;
        }
        const module = try import_path.resolve(self.allocator, importer, path);
        defer self.allocator.free(module);
        try self.emitOpWithOperand(.op_import, .op_import_wide, try self.pathConstant(module));
    }

    fn pathConstant(self: *Compiler, path: []const u8) CompileError!usize {
        const path_val = try self.vm.allocateString(path);
        // Rooted: making the constant may collect
        self.vm.push(path_val);
        defer _ = self.vm.pop();
        return self.makeConstant(path_val);
    }

    /// Replaces the Array on the stack (the values of a JSON file's keys, `emitReference`)
    /// with its `index`th.
    fn emitTakeKey(self: *Compiler, index: usize) CompileError!void {
        try self.emitOpWithOperand(.op_constant, .op_constant_wide, try self.makeConstant(value.Value.initNumber(@floatFromInt(index))));
        try self.emitOp(.op_get_index);
    }

    fn compileImportStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const stmt = self.tree.importStmt(node);
        const symbols = self.tree.getAliasPairs(stmt.symbols);
        const reference = import_kind.referenceOf(self.tree, node).?;
        // `import { a, b } from "./m.json"`: those keys of its object, an Array of their values
        const keyed = stmt.braced and reference.kind == .json;
        try self.emitReference(reference, if (keyed) symbols else &.{}, stmt.attributes);

        // --- A file (a mesh, data): its value, under the one name the parser allows ---
        if (reference.kind != .module and !keyed) {
            if (symbols.len > 0) {
                const sym_id = symbols[0].alias; // Target the alias ID
                if (self.enclosing != null and self.resolveLocal(sym_id) == null and (try self.resolveUpvalue(sym_id)) == null and !self.writesScriptGlobal(sym_id)) {
                    const slot = self.getNextLocalSlot();
                    try self.addLocal(sym_id, slot);
                }
                try self.emitVariableStore(sym_id, .local);
            }

            try self.emitOp(.op_pop); // Discard the file's value from the stack
            try self.emitOp(.op_nil); // Yield nil for statement
            return;
        }

        // --- A module's exports, or a JSON file's keys: each bound here ---
        if (symbols.len == 0) {
            try self.emitOp(.op_pop);
            try self.emitOp(.op_nil);
            return;
        }

        for (symbols, 0..) |pair, i| {
            try self.emitOp(.op_dup);

            if (keyed) {
                try self.emitTakeKey(i);
            } else {
                const orig_idx = try self.makeStringConstant(self.tree.getString(pair.original));
                try self.emitOpWithOperand(.op_get_property, .op_get_property_wide, orig_idx);
                try self.emitInlineCacheIndex();
            }

            const alias_str = self.tree.getString(pair.alias);
            const alias_idx = try self.makeStringConstant(alias_str);

            if (self.enclosing != null) {
                if (self.resolveLocal(pair.alias) != null or (try self.resolveUpvalue(pair.alias)) != null or self.writesScriptGlobal(pair.alias)) {
                    return self.fail(error.VariableAlreadyDeclared, "import '{s}' collides with a variable of the same name", .{alias_str});
                }

                const slot = self.getNextLocalSlot();
                try self.addLocal(pair.alias, slot);
                try self.emitVariableStore(pair.alias, .local);
            } else {
                // Set by this source itself: one of a session's line before is imported over
                if (self.script_globals.contains(alias_str) or self.imported_symbols.contains(alias_str)) {
                    return self.fail(error.VariableAlreadyDeclared, "import '{s}' collides with a variable of the same name", .{alias_str});
                }

                try self.emitSetGlobal(alias_idx);
                try self.imported_symbols.put(self.allocator, alias_str, {}); // Track securely
            }

            try self.emitOp(.op_pop);
        }

        try self.emitOp(.op_pop); // Pop the module, or the keys' values
        try self.emitOp(.op_nil);
    }

    fn compileExportStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const ex_stmt = self.tree.exportStmt(node);
        const symbols = self.tree.getAliasPairs(ex_stmt.symbols);

        const mod_name = try self.makeStringConstant("__exports__");

        if (!self.has_export_module) {
            const export_str_idx = try self.makeStringConstant("exports");
            try self.emitOpWithOperand(.op_module, .op_module_wide, export_str_idx);
            try self.emitSetGlobal(mod_name);
            self.has_export_module = true;
        } else {
            try self.emitGetGlobal(mod_name);
        }

        // A re-export (`export { a } from "./a.kup"`) takes each name from what it names and
        // binds nothing here; the path was ignored, so it exported this file's own `a`.
        const reexported = import_kind.referenceOf(self.tree, node);
        for (symbols) |pair| {
            if (reexported) |reference| {
                // A JSON file's key, in braces; a file's value, bare (the parser allows one)
                const keyed = ex_stmt.braced and reference.kind == .json;
                try self.emitReference(reference, if (keyed) &.{pair} else &.{}, ex_stmt.attributes);
                if (keyed) {
                    try self.emitTakeKey(0);
                } else if (reference.kind == .module) {
                    try self.emitOpWithOperand(.op_get_property, .op_get_property_wide, try self.makeStringConstant(self.tree.getString(pair.original)));
                    try self.emitInlineCacheIndex();
                }
            } else {
                try self.emitVariableLoad(pair.original, null);
            }

            const alias_str = self.tree.getString(pair.alias);
            const alias_idx = try self.makeStringConstant(alias_str);

            // op_set_member expects [ObjModule, Value]. It pops Value, attaches it, and leaves ObjModule + Value
            try self.emitOpWithOperand(.op_set_member, .op_set_member_wide, alias_idx);

            // Pop the attached Value so ONLY the ObjModule remains on the stack
            try self.emitOp(.op_pop);
        }
    }

    fn compileDefStmt(self: *Compiler, node: *const ast.Node, node_idx: ast.NodeIndex) CompileError!void {
        var params: []const ast.Param = &.{};
        var body_node: ast.NodeIndex = .none;
        var def_name_id: ast.StringId = .none;

        if (node.tag == .def_stmt) {
            const ds = self.tree.defStmt(node);
            params = self.tree.getParams(ds.params);
            body_node = ds.body;
            def_name_id = ds.name;
        } else {
            const ls = self.tree.lambdaExpr(node);
            params = self.tree.getParams(ls.params);
            body_node = ls.body;
        }

        const name_str = if (def_name_id != .none) self.tree.getString(def_name_id) else null;
        try self.compileClosureBlock(params, body_node, name_str, if (node.tag == .def_stmt) .method else .block);

        if (node.tag == .def_stmt) {
            const sym = self.symbols[@backingInt(node_idx)];
            if (self.enclosing == null or sym == .global) {
                const def_name_str = self.tree.getString(def_name_id);
                if (manifest.compiler_intrinsics.has(def_name_str)) {
                    return self.fail(error.ProtectedSymbol, "'{s}' is a built-in and can't be redefined", .{def_name_str});
                }

                const name_idx = try self.makeStringConstant(self.tree.getString(def_name_id));
                try self.emitDefineGlobal(name_idx);
                try self.emitOp(.op_nil);
            } else {
                const slot = self.getNextLocalSlot();
                try self.addLocal(def_name_id, slot);
                try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot);
            }
        }
    }

    fn compileIndexAccess(self: *Compiler, node: *const ast.Node) CompileError!void {
        const ia = self.tree.indexAccess(node);
        try self.compileNode(ia.target);
        try self.compileNode(ia.index);
        try self.emitOp(.op_get_index);
    }

    fn compileIndexAssignment(self: *Compiler, node: *const ast.Node) CompileError!void {
        const ia = self.tree.indexAssignment(node);

        try self.compileNode(ia.target);
        try self.compileNode(ia.index);

        if (ia.op) |op| {
            // Stack is currently: [target, index]

            // Duplicate BOTH so we can fetch the current value without losing the target/index pointers for the setter
            try self.emitOp(.op_dup_two);
            // Stack is now: [target, index, target, index]

            try self.emitOp(.op_get_index);
            // Stack is now: [target, index, current_val]

            try self.compileCompoundValue(op, ia.value);
            // Stack is now: [target, index, current_val, rhs_val]

            // Stack is now: [target, index, new_val]
        } else {
            try self.compileNode(ia.value); // Stack: [target, index, new_val]
        }

        // op_set_index consumes [target, index, new_val] and pushes [new_val] back
        try self.emitOp(.op_set_index);
    }

    fn compileUnaryOp(self: *Compiler, node: *const ast.Node, node_idx: ast.NodeIndex) CompileError!void {
        const un_expr = self.tree.unaryExpr(node);
        if (self.tryConstantFold(node_idx)) |folded| return self.emitConstant(value.Value.initNumber(folded));
        try self.compileNode(un_expr.operand);
        switch (un_expr.op) {
            .negate => try self.emitOp(.op_negate),
            .positive => try self.emitOp(.op_positive),
            .bitwise_not => try self.emitOp(.op_bitwise_not),
            .not => try self.emitOp(.op_not),
        }
    }

    fn tryConstantFold(self: *Compiler, node_idx: ast.NodeIndex) ?f64 {
        const node = self.tree.getNode(node_idx) orelse return null;
        if (node.tag == .number) return self.tree.number(node);
        if (node.tag == .unary_op) {
            // `-5` is a negation of the literal 5 to the parser; folded, it is one constant.
            const un = self.tree.unaryExpr(node);
            if (un.op != .negate) return null;
            return -(self.tryConstantFold(un.operand) orelse return null);
        }
        if (node.tag == .binary_op) {
            const bin = self.tree.binaryExpr(node);
            const left = self.tryConstantFold(bin.left) orelse return null;
            const right = self.tryConstantFold(bin.right) orelse return null;

            const folded: f64 = switch (bin.op) {
                .add => left + right,
                .subtract => left - right,
                .multiply => left * right,
                .divide => if (right != 0.0) left / right else return null,
                .modulo => if (right != 0.0) value.flooredMod(left, right) else return null,
                .exponent => std.math.pow(f64, left, right),
                else => return null,
            };
            // An overflow or a NaN is the VM's to report (RangeError / MathError), at run time.
            return if (std.math.isFinite(folded)) folded else null;
        }
        return null;
    }

    fn compileBinaryOp(self: *Compiler, start_node_idx: ast.NodeIndex) CompileError!void {
        // --- CONSTANT FOLDING PEEPHOLE OPTIMIZER ---
        // If the entire binary expression sub-tree consists of constants,
        // fold it into a single value at compile-time to save VM execution cycles
        if (self.tryConstantFold(start_node_idx)) |folded_val| {
            try self.emitConstant(value.Value.initNumber(folded_val));
            return;
        }

        const initial_ops_len = self.scratch_ops.items.len;
        const initial_rights_len = self.scratch_rights.items.len;
        defer {
            self.scratch_ops.shrinkRetainingCapacity(initial_ops_len);
            self.scratch_rights.shrinkRetainingCapacity(initial_rights_len);
        }

        var curr_idx = start_node_idx;
        var curr_node = self.tree.getNode(curr_idx).?;

        // Drill down the left side, recording the right side and operators in an explicit DOD stack
        while (curr_node.tag == .binary_op) {
            const bin_expr = self.tree.binaryExpr(curr_node);

            // Short-Circuiting operators require control-flow jumps, so we compile them recursively
            if (bin_expr.op == .logical_and) {
                try self.compileNode(bin_expr.left);
                const end_jump = try self.emitJump(.op_jump_if_false);
                try self.emitOp(.op_pop); // pop the true left value
                try self.compileNode(bin_expr.right);
                self.patchJump(end_jump);
                break;
            } else if (bin_expr.op == .logical_or) {
                try self.compileNode(bin_expr.left);
                const else_jump = try self.emitJump(.op_jump_if_false);
                const end_jump = try self.emitJump(.op_jump); // If true, skip right side
                self.patchJump(else_jump); // If false, land here
                try self.emitOp(.op_pop); // pop the false left value
                try self.compileNode(bin_expr.right);
                self.patchJump(end_jump); // True branch lands here
                break;
            }

            try self.scratch_ops.append(self.allocator, bin_expr.op);
            try self.scratch_rights.append(self.allocator, bin_expr.right);

            curr_idx = bin_expr.left;
            if (curr_idx == .none) break;
            curr_node = self.tree.getNode(curr_idx).?;
        }

        // Compile the bottom-most left node natively (unless short-circuited)
        if (curr_node.tag != .binary_op or (self.tree.binaryExpr(curr_node).op != .logical_and and self.tree.binaryExpr(curr_node).op != .logical_or)) {
            try self.compileNode(curr_idx);
        }

        // Unwind the explicit stack, compiling the right nodes and emitting operators bottom-up
        var i: usize = self.scratch_rights.items.len;
        while (i > initial_rights_len) {
            i -= 1;
            try self.compileNode(self.scratch_rights.items[i]);
            try self.emitBinaryOp(self.scratch_ops.items[i]);
        }
    }

    fn compileArrayLiteral(self: *Compiler, node: *const ast.Node) CompileError!void {
        const elements = self.tree.getNodes(self.tree.nodeSpan(node));
        if (elements.len == 0) {
            try self.emitOp(.op_build_array);
            try self.emitByte(0);
            self.simulatePush(1);
            return;
        }

        const has_splat = self.anySplat(elements);

        // Fallback to Dynamic Build Mode if array contains splats OR exceeds 65,535 elements
        const use_static_build = !has_splat and elements.len <= limits.MAX_CONSTANTS;

        if (use_static_build) {
            for (elements) |elem| try self.compileNode(elem);

            try self.emitOpWithOperand(.op_build_array, .op_build_array_wide, elements.len);

            self.simulatePop(elements.len);
            self.simulatePush(1);
        } else {
            // Dynamic Build Mode (Handles splats and point clouds/arrays exceeding 65,535 items)
            try self.compileSpreadArray(elements);
        }
    }

    fn compileHashLiteral(self: *Compiler, node: *const ast.Node) CompileError!void {
        const entries = self.tree.getHashEntries(self.tree.nodeSpan(node));
        if (entries.len == 0) {
            try self.emitOp(.op_build_map);
            try self.emitByte(0);
            self.simulatePush(1);
            return;
        }

        var has_splat = false;
        for (entries) |entry| {
            if (self.tree.getNode(entry.key).?.tag == .double_splat_expr) has_splat = true;
        }

        if (!has_splat) {
            if (entries.len > limits.MAX_HASH_ENTRIES) {
                return self.fail(error.TooManyConstants, "a map literal holds at most {d} entries; add the rest with []=", .{limits.MAX_HASH_ENTRIES});
            }
            // A key is an expression like any other: `{ k => 1 }` keys by k's value (`k: 1`,
            // a label, is the Symbol :k). A name was compiled as its own String, "k", which
            // no key reached until a name before `=>` parsed.
            for (entries) |entry| {
                try self.compileNode(entry.key);
                try self.compileNode(entry.value);
            }

            try self.emitOpWithOperand(.op_build_map, .op_build_map_wide, entries.len);

            self.simulatePop(entries.len * 2);
            self.simulatePush(1);
        } else {
            // Dynamic Build Mode
            try self.emitOp(.op_build_map);
            try self.emitByte(0);
            self.simulatePush(1);

            for (entries) |entry| {
                const key_node = self.tree.getNode(entry.key).?;
                if (key_node.tag == .double_splat_expr) {
                    try self.compileNode(self.tree.nodeIndex(key_node));
                    try self.emitOp(.op_map_spread);
                } else {
                    try self.compileNode(entry.key);
                    try self.compileNode(entry.value);
                    try self.emitOp(.op_map_insert);
                }
            }
        }
    }

    // Entry Point: Routes to Fast Path or Linear Fallback
    fn compileCaseStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const cs = self.tree.caseStmt(node);
        const saved_depth = self.current_stack_depth;
        const branches = self.tree.getWhenBranches(cs.when_branches);
        const has_cond = cs.condition != .none;

        if (self.checkJumpTableFeasibility(branches, has_cond)) |total_conditions| {
            try self.compileCaseFastPath(cs, branches, total_conditions, saved_depth);
        } else {
            try self.compileCaseLinearFallback(cs, branches, has_cond, saved_depth);
        }
    }

    // Heuristic Check: Verifies if all when-conditions are literal numbers or strings
    fn checkJumpTableFeasibility(self: *Compiler, branches: []const ast.WhenBranch, has_cond: bool) ?usize {
        if (!has_cond) return null;

        var total_conditions: usize = 0;
        for (branches) |branch| {
            const conds = self.tree.getNodes(branch.conditions);
            for (conds) |cond_idx| {
                const c_node = self.tree.getNode(cond_idx) orelse return null;
                if (c_node.tag != .number and c_node.tag != .string) return null;
                total_conditions += 1;
            }
        }

        // The table size is a 16-bit operand; oversized tables use the linear path
        if (total_conditions > limits.MAX_JUMP_TABLE_CASES) return null;
        return if (total_conditions > 0) total_conditions else null;
    }

    // Fast Path: Emits op_switch, collects, sorts, and backpatches jump table entries
    fn compileCaseFastPath(
        self: *Compiler,
        cs: ast.CaseStmt,
        branches: []const ast.WhenBranch,
        total_conditions: usize,
        saved_depth: usize,
    ) CompileError!void {
        try self.compileNode(cs.condition);

        const SwitchCase = struct {
            const_idx: u16,
            branch_idx: usize,
            val: value.Value,

            fn lessThan(_: void, a: @This(), b: @This()) bool {
                const type_a: u8 = if (a.val.isNumber()) 0 else 1;
                const type_b: u8 = if (b.val.isNumber()) 0 else 1;
                if (type_a != type_b) return type_a < type_b;

                if (type_a == 0) {
                    return a.val.asNumber() < b.val.asNumber();
                } else {
                    const str_a = a.val.asString().chars;
                    const str_b = b.val.asString().chars;
                    return std.mem.order(u8, str_a, str_b) == .lt;
                }
            }

            fn sameKey(a: @This(), b: @This()) bool {
                return !lessThan({}, a, b) and !lessThan({}, b, a);
            }
        };

        // Resolve every literal to a constant BEFORE emitting the table: the entry
        // count is encoded up front and duplicates must be dropped from it.
        var cases = try self.allocator.alloc(SwitchCase, total_conditions);
        defer self.allocator.free(cases);

        var condition_idx: usize = 0;
        for (branches, 0..) |branch, branch_idx| {
            for (self.tree.getNodes(branch.conditions)) |cond_node_idx| {
                const c_node = self.tree.getNode(cond_node_idx).?;

                var raw_idx: usize = 0;
                if (c_node.tag == .number) {
                    raw_idx = try self.makeConstant(value.Value.initNumber(self.tree.number(c_node)));
                } else if (c_node.tag == .string) {
                    const str_content = self.tree.getString(self.tree.stringId(c_node));
                    raw_idx = try self.makeStringConstant(str_content);
                }

                const const_idx: u16 = @intCast(raw_idx);
                cases[condition_idx] = .{
                    .const_idx = const_idx,
                    .branch_idx = branch_idx,
                    .val = self.current_chunk.constants.items[const_idx],
                };
                condition_idx += 1;
            }
        }

        // `case` takes the FIRST matching `when`, but the VM binary-searches the
        // table and may land on any of several equal keys. A stable sort keeps
        // equal keys in source order, so keeping the first of each run preserves
        // first-match semantics.
        std.sort.block(SwitchCase, cases, {}, SwitchCase.lessThan);
        var unique_count: usize = 0;
        for (cases) |entry| {
            if (unique_count > 0 and SwitchCase.sameKey(cases[unique_count - 1], entry)) continue;
            cases[unique_count] = entry;
            unique_count += 1;
        }
        const unique_cases = cases[0..unique_count];

        const offsets = try self.emitJumpTable(@intCast(unique_count));
        const table_start_offset = offsets.table_start;
        const default_jump_offset = offsets.default_jump;

        var body_targets = try self.allocator.alloc(usize, branches.len);
        defer self.allocator.free(body_targets);

        var end_jumps: std.ArrayList(usize) = .empty;
        defer end_jumps.deinit(self.allocator);

        for (branches, 0..) |branch, branch_idx| {
            body_targets[branch_idx] = self.current_chunk.code.items.len;
            self.current_stack_depth = saved_depth;

            try self.compileNode(branch.body);
            try end_jumps.append(self.allocator, try self.emitJump(.op_jump));
        }

        // Backpatch Default Branch
        const default_target = self.current_chunk.code.items.len;
        const d_offset = default_target - (default_jump_offset + chunk.JUMP_OPERAND_SIZE);
        self.writeJumpOffset(default_jump_offset, d_offset);

        self.writeSortedJumpTable(table_start_offset, default_jump_offset + chunk.JUMP_OPERAND_SIZE, unique_cases, body_targets);

        self.current_stack_depth = saved_depth;

        if (cs.else_branch != .none) {
            try self.compileNode(cs.else_branch);
        } else {
            try self.emitOp(.op_nil);
        }

        for (end_jumps.items) |jmp| {
            self.patchJump(jmp);
        }
        self.current_stack_depth = saved_depth + 1;
    }

    // Helper: Writes sorted cases into the jump table bytecode stream
    // Jump offsets are relative to `jump_base` (the byte after the default jump).
    inline fn writeSortedJumpTable(self: *Compiler, table_start_offset: usize, jump_base: usize, cases: anytype, body_targets: []const usize) void {
        for (cases, 0..) |case_entry, i| {
            const entry = .{
                .const_idx = case_entry.const_idx,
                .jump_offset = @as(u32, @intCast(body_targets[case_entry.branch_idx] - jump_base)),
            };
            const table_idx = table_start_offset + (i * 6);
            self.current_chunk.code.items[table_idx] = @intCast((entry.const_idx >> 8) & 0xFF);
            self.current_chunk.code.items[table_idx + 1] = @intCast(entry.const_idx & 0xFF);
            self.current_chunk.code.items[table_idx + 2] = @intCast((entry.jump_offset >> 24) & 0xFF);
            self.current_chunk.code.items[table_idx + 3] = @intCast((entry.jump_offset >> 16) & 0xFF);
            self.current_chunk.code.items[table_idx + 4] = @intCast((entry.jump_offset >> 8) & 0xFF);
            self.current_chunk.code.items[table_idx + 5] = @intCast(entry.jump_offset & 0xFF);
        }
    }

    // Fallback Path: Compiles complex expressions or conditionless case statements linearly
    fn compileCaseLinearFallback(
        self: *Compiler,
        cs: ast.CaseStmt,
        branches: []const ast.WhenBranch,
        has_cond: bool,
        saved_depth: usize,
    ) CompileError!void {
        if (has_cond) {
            try self.compileNode(cs.condition);
        }
        // The stack between the tests: the subject, when there is one
        const test_depth = saved_depth + @intFromBool(has_cond);

        var end_jumps: std.ArrayList(usize) = .empty;
        defer end_jumps.deinit(self.allocator);
        var body_jumps: std.ArrayList(usize) = .empty;
        defer body_jumps.deinit(self.allocator);

        for (branches) |branch| {
            // Each condition that matches jumps to the branch's one body: `when :a, :b, :c`
            // compiled the body once per condition, and nested cases multiplied the copies
            const conds = self.tree.getNodes(branch.conditions);
            if (conds.len == 0) continue; // nothing matches it
            body_jumps.clearRetainingCapacity();
            var next_branch: ?usize = null;
            for (conds, 0..) |cond_idx, i| {
                self.current_stack_depth = test_depth;
                if (has_cond) {
                    try self.emitOp(.op_dup);
                    try self.compileNode(cond_idx);
                    try self.emitOp(.op_case_equal);
                } else {
                    try self.compileNode(cond_idx);
                }
                const skip_jump = try self.emitJump(.op_jump_if_false);
                try self.emitOp(.op_pop); // the test's value, true
                if (i == conds.len - 1) {
                    next_branch = skip_jump; // the last falls through to the body
                    break;
                }
                try body_jumps.append(self.allocator, try self.emitJump(.op_jump));
                // False: the test's value is still on the stack
                self.current_stack_depth = test_depth + 1;
                self.patchJump(skip_jump);
                try self.emitOp(.op_pop);
            }

            for (body_jumps.items) |jmp| self.patchJump(jmp);
            self.current_stack_depth = test_depth;
            if (has_cond) try self.emitOp(.op_pop); // the subject
            try self.compileNode(branch.body);
            try end_jumps.append(self.allocator, try self.emitJump(.op_jump));

            if (next_branch) |skip_jump| {
                self.current_stack_depth = test_depth + 1;
                self.patchJump(skip_jump);
                try self.emitOp(.op_pop);
            }
        }

        if (has_cond) {
            self.current_stack_depth = saved_depth + 1;
            try self.emitOp(.op_pop);
        } else {
            self.current_stack_depth = saved_depth;
        }

        if (cs.else_branch != .none) {
            try self.compileNode(cs.else_branch);
        } else {
            try self.emitOp(.op_nil);
        }

        for (end_jumps.items) |jmp| {
            self.patchJump(jmp);
        }
        self.current_stack_depth = saved_depth + 1;
    }

    fn compileBeginStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        const begin_offset = self.current_source_offset;
        const bs = self.tree.beginStmt(node);
        const saved_depth = self.current_stack_depth;

        const rescues = self.tree.getRescueClauses(bs.rescues);
        var rescue_jump: usize = 0;
        const has_ensure = bs.ensure_body != .none;

        // The ensure region covers the body and the rescue clauses
        const unwind_base = self.unwind_stack.items.len;
        defer self.unwind_stack.shrinkRetainingCapacity(unwind_base);
        // An error leaving the body or a rescue clause (unmatched, or raised by the clause)
        // lands in this handler, which runs the ensure body and rethrows. Before, only a
        // matched rescue reached the ensure body.
        var ensure_jump: usize = 0;
        var ensure: EnsureRegion = .{ .depth = saved_depth };
        defer ensure.calls.deinit(self.allocator);
        if (has_ensure) {
            try self.unwind_stack.append(self.allocator, .{ .ensure_body = &ensure });
            ensure_jump = try self.emitJump(.op_setup_rescue);
            try self.unwind_stack.append(self.allocator, .rescue_handler);
        }

        if (rescues.len > 0) {
            rescue_jump = try self.emitJump(.op_setup_rescue);
            try self.unwind_stack.append(self.allocator, .rescue_handler);
        }

        try self.compileNode(bs.body);

        if (rescues.len > 0) {
            // The VM pops the handler itself when it dispatches a throw, so rescue
            // clause bodies run outside the handler region.
            _ = self.unwind_stack.pop();
            try self.emitOp(.op_pop_rescue);
        }

        const end_jump = try self.emitJump(.op_jump);

        if (rescues.len > 0) {
            self.patchJump(rescue_jump);
            // Reset compiler stack depth to the begin block's entry depth
            self.current_stack_depth = saved_depth;

            self.simulatePush(1); // Simulator: op_throw pushed the error value on the stack
            const error_depth = self.current_stack_depth; // Save the stack depth!
            var rescue_end_jumps: std.ArrayList(usize) = .empty;
            defer rescue_end_jumps.deinit(self.allocator);

            var next_rescue_jump: ?usize = null;

            for (rescues) |rescue| {
                self.current_stack_depth = error_depth; // Reset for each rescue block
                if (next_rescue_jump) |jmp| {
                    self.patchJump(jmp);
                }
                next_rescue_jump = null;

                const errors = self.tree.getStringLists(rescue.errors);
                var match_jumps: std.ArrayList(usize) = .empty;
                defer match_jumps.deinit(self.allocator);

                if (errors.len > 0) {
                    for (errors) |err_id| {
                        self.current_stack_depth = error_depth; // Reset for each type check
                        try self.emitOp(.op_dup); // Copy error payload
                        // The class as a constant: found through the enclosing namespaces (a
                        // `rescue MyError` inside `module Parts`) or by its `Parts::MyError` path.
                        try self.emitVariableLoad(err_id, null);
                        try self.emitOp(.op_is_instance);

                        const skip_jump = try self.emitJump(.op_jump_if_false);
                        try self.emitOp(.op_pop); // Discard True

                        try match_jumps.append(self.allocator, try self.emitJump(.op_jump));

                        self.current_stack_depth = error_depth + 1; // False branch has error + false
                        self.patchJump(skip_jump);
                        try self.emitOp(.op_pop); // Discard False
                    }
                    // If no error type matched, jump to the next rescue block
                    next_rescue_jump = try self.emitJump(.op_jump);
                }

                // --- MATCHED ROUTE ---
                self.current_stack_depth = error_depth; // Jump lands here with error on top
                for (match_jumps.items) |jmp| {
                    self.patchJump(jmp);
                }

                const var_str = self.tree.getString(rescue.variable);
                if (var_str.len > 0) {
                    const name_id = rescue.variable;
                    try self.emitVariableStore(name_id, .local);
                }

                // Always pop the temporary error value off the expression stack!
                try self.emitOp(.op_pop);

                try self.compileNode(rescue.body);

                try rescue_end_jumps.append(self.allocator, try self.emitJump(.op_jump));
            }

            // If it fell through ALL rescue blocks without matching, re-throw it!
            if (next_rescue_jump) |jmp| {
                self.current_stack_depth = error_depth;
                self.patchJump(jmp);
                try self.emitThrowOn(begin_offset); // op_throw inherently calls simulatePop(1)
                self.simulatePush(1); // Dead code equilibrium instead of double-popping!
            }

            // Patch all successful rescue block ends to arrive here
            for (rescue_end_jumps.items) |jmp| {
                self.patchJump(jmp);
            }
            self.current_stack_depth = error_depth; // The block successfully yields 1 value (error_depth is depth + 1)
        }

        self.patchJump(end_jump);

        self.unwind_stack.shrinkRetainingCapacity(unwind_base);
        if (has_ensure) {
            try self.emitOp(.op_pop_rescue); // nothing escaped
            try self.emitEnsureCall(&ensure);
            const done_jump = try self.emitJump(.op_jump);
            const exit_depth = self.current_stack_depth;

            // Something escaped: the handler left the error on top.
            self.patchJump(ensure_jump);
            self.current_stack_depth = saved_depth;
            self.simulatePush(1);
            try self.emitEnsureCall(&ensure);
            try self.emitThrowOn(begin_offset);

            try self.compileEnsureBody(bs.ensure_body, &ensure);
            self.patchJump(done_jump);
            self.current_stack_depth = exit_depth;
        }
    }

    /// The ensure body of `region`, once, where every op_ensure_enter of the region lands:
    /// on the stack, the value that way out carries and, above it, where to go on from. A
    /// statement: its value is dropped.
    fn compileEnsureBody(self: *Compiler, body: ast.NodeIndex, region: *const EnsureRegion) CompileError!void {
        for (region.calls.items) |call| self.patchJump(call);
        self.current_stack_depth = region.entryDepth();
        self.simulatePush(1);
        try self.compileNode(body);
        try self.emitOp(.op_pop);
        try self.emitOp(.op_ensure_leave);
    }

    fn compileMethodCall(self: *Compiler, node: *const ast.Node) CompileError!void {
        const mc = self.tree.methodCall(node);
        const func_name = self.tree.getString(mc.method_name);
        // `test` is a test block's and nothing else's (a protected name): one with a block
        // reaches here only from inside something, as the file's own body took its; one
        // without a block is no test at all
        if (mc.receiver == .none and std.mem.eql(u8, func_name, "test")) {
            if (mc.block == .none) return self.fail(error.InvalidTest, macros.TEST_FORM_HELP, .{});
            return self.fail(error.InvalidTest, "a test block goes at the top level of a file, not inside a def, a class, a block or a branch", .{});
        }
        if (mc.receiver == .none and std.mem.eql(u8, func_name, "assert_raises")) return self.compileAssertRaises(node);
        // Where the call is: its instruction, emitted after its receiver and arguments, is
        // put back there (callAt), so a run's error or warning in the call is placed at the
        // call and not at its last argument
        const call_offset = self.current_source_offset;

        // Fast-path: compile `obj.nil?` directly into op_is_nil
        if (std.mem.eql(u8, func_name, "nil?") and mc.receiver != .none) {
            try self.compileNode(mc.receiver);
            try self.emitOp(.op_is_nil);
            return;
        }

        // Intercept Compiler Intrinsics via O(1) lookup
        if (manifest.compiler_intrinsics.get(func_name)) |intrinsic| {
            switch (intrinsic) {
                .raise_err => {
                    const args = self.tree.getNamedArgs(mc.args);
                    if (args.len > 0) try self.compileNode(args[0].value) else try self.emitOp(.op_nil);
                    if (args.len > 1) {
                        // `raise Klass, "msg"` raises Klass.new("msg"); the message was dropped.
                        try self.compileNode(args[1].value);
                        self.callAt(call_offset);
                        try self.emitInvoke("new", .{ .count = 1 });
                    }
                    self.callAt(call_offset);
                    try self.emitOp(.op_throw);
                    self.simulatePush(1); // Dead code equilibrium
                    return;
                },
                .block_given_chk => return self.emitBlockGiven(),
                .yield_call => {
                    // At top level it read a stale stack slot above the frame.
                    if (!self.insideDef()) return self.fail(error.OutsideMethod, "yield can only be used inside a def", .{});
                    const call = try self.compileCallArguments(self.tree.getNamedArgs(mc.args), mc.block);
                    // yield calls the method's own block; it cannot hand that block one.
                    if (call.flags.has_block) return error.UnexpectedBlock;

                    self.callAt(call_offset);
                    try self.emitCall(.op_yield, call);
                    self.simulatePop(call.count); // Yield consumes the args
                    self.simulatePush(1); // Yield returns the block's result
                    return;
                },
                .defined_chk => {
                    const args = self.tree.getNamedArgs(mc.args);
                    if (args.len > 0) {
                        const target_node = self.tree.getNode(args[0].value).?;
                        if (target_node.tag == .identifier) {
                            const name_id = self.tree.stringId(target_node);
                            if (self.resolveLocal(name_id) != null or (try self.resolveUpvalue(name_id)) != null) {
                                try self.emitOp(.op_true); // Locals are statically known
                            } else {
                                const name_str = self.tree.getString(name_id);
                                const name_idx = try self.makeStringConstant(name_str);
                                try self.emitOpWithOperand(.op_defined, .op_defined_wide, name_idx);
                            }
                        } else {
                            try self.emitOp(.op_true); // Complex expressions evaluate to true
                        }
                    } else {
                        try self.emitOp(.op_nil);
                    }
                    return;
                },
                .protected_symbol => {},
            }
        }

        var safe_jump: usize = 0;

        // Push Receiver/Target
        if (mc.receiver == .none) {
            try self.emitVariableLoad(mc.method_name, null);
        } else {
            try self.compileNode(mc.receiver);
            if (mc.is_safe) safe_jump = try self.emitJump(.op_jump_if_nil);
        }

        const call = try self.compileCallArguments(self.tree.getNamedArgs(mc.args), mc.block);
        self.callAt(call_offset);

        if (mc.receiver == .none) {
            try self.emitCall(.op_call, call);
            self.simulatePop(call.count + 1); // Pops args + callee
            self.simulatePush(1); // Pushes the returned result
        } else {
            try self.emitInvoke(func_name, call);
            if (mc.is_safe) self.patchJump(safe_jump);
        }
    }

    /// Puts what is emitted next at `offset`, a call's position, after its operands put theirs.
    fn callAt(self: *Compiler, offset: u32) void {
        self.current_source_offset = offset;
    }

    /// `receiver.name(args)`, the receiver and arguments already on the stack.
    fn emitInvoke(self: *Compiler, name: []const u8, call: CallArgs) CompileError!void {
        const name_idx = try self.makeStringConstant(name);
        try self.emitOpWithOperand(.op_invoke, .op_invoke_wide, name_idx);
        try self.emitCallOperands(call);
        try self.emitInlineCacheIndex();
        self.simulatePop(call.count + 1); // Pops args + receiver
        self.simulatePush(1); // Pushes the returned result
    }

    fn compileMultipleAssignment(self: *Compiler, node: *const ast.Node) CompileError!void {
        // Save simulator state to prevent stack corruption on TooManyConstants aborts
        const saved_depth = self.current_stack_depth;
        errdefer self.current_stack_depth = saved_depth;

        const ma = self.tree.multipleAssignment(node);
        const lhs = self.tree.getLhsExprs(ma.lhs);
        try self.declareTargets(lhs);
        const splat_idx = splatIndex(lhs);

        const val_node = self.tree.getNode(ma.value).?;
        var is_static_array = false;
        var arr_elements: []const ast.NodeIndex = &.{};

        if (val_node.tag == .array_literal) {
            arr_elements = self.tree.getNodes(self.tree.nodeSpan(val_node));
            is_static_array = true;
            for (arr_elements) |el| {
                if (self.tree.getNode(el).?.tag == .splat_expr) {
                    is_static_array = false;
                    break;
                }
            }
        }

        // Unpack fixed-length arrays directly onto the stack
        if (is_static_array and splat_idx == null) {
            for (arr_elements) |el| {
                try self.compileNode(el);
            }

            if (arr_elements.len > lhs.len) {
                const excess = arr_elements.len - lhs.len;
                for (0..excess) |_| {
                    try self.emitOp(.op_pop);
                }
            } else if (lhs.len > arr_elements.len) {
                const deficit = lhs.len - arr_elements.len;
                for (0..deficit) |_| {
                    try self.emitOp(.op_nil);
                }
            }

            var i: usize = lhs.len;
            while (i > 0) {
                i -= 1;
                try self.compileDestructure(lhs[i]);
            }
            try self.emitOp(.op_nil);
            return;
        }

        // --- Standard Dynamic Unpacking Fallback ---
        try self.compileNode(ma.value);
        try self.compileUnpackInto(lhs);
        try self.emitOp(.op_nil);
    }

    /// Makes new locals for the plain names among `targets`, by the same rule as a plain
    /// `name = value`: only inside a function. At the top level they are script globals
    /// (top-level slot 0 is the script closure, so a local there would clobber `self`).
    fn declareTargets(self: *Compiler, targets: []const ast.LhsExpr) CompileError!void {
        for (targets) |t| {
            if (t.name == .none) continue;
            if (self.enclosing != null and
                identifier.kindOf(self.tree.getString(t.name)) == .local and
                self.resolveLocal(t.name) == null and
                (try self.resolveUpvalue(t.name)) == null and
                !self.writesScriptGlobal(t.name))
            {
                const slot = self.getNextLocalSlot();
                try self.addLocal(t.name, slot);
            }
        }
    }

    /// Where the `*` one is among a multiple assignment's targets (LhsExpr) or a destructured
    /// parameter's names (Param); the parser lets one through.
    fn splatIndex(items: anytype) ?usize {
        for (items, 0..) |item, i| {
            if (item.modifier == .splat) return i;
        }
        return null;
    }

    /// Spreads the value on top of the stack over `targets` (`a, *b = value`) and pops it.
    fn compileUnpackInto(self: *Compiler, targets: []const ast.LhsExpr) CompileError!void {
        if (splatIndex(targets)) |s_idx| {
            const pre_count = s_idx;
            const post_count = targets.len - 1 - s_idx;
            if (pre_count > limits.MAX_SHORT_CONSTANTS or post_count > limits.MAX_SHORT_CONSTANTS) return error.TooManyConstants;
            try self.emitOp(.op_unpack_splat);
            try self.emitByte(@intCast(pre_count));
            try self.emitByte(@intCast(post_count));
        } else {
            if (targets.len > limits.MAX_SHORT_CONSTANTS) return error.TooManyConstants;
            try self.emitOp(.op_unpack);
            try self.emitByte(@intCast(targets.len));
        }
        self.simulatePop(1);
        self.simulatePush(targets.len);

        var i: usize = targets.len;
        while (i > 0) {
            i -= 1;
            try self.compileDestructure(targets[i]);
        }
    }

    fn compileClassStmt(self: *Compiler, node: *const ast.Node, node_idx: ast.NodeIndex) CompileError!void {
        self.active_namespaces += 1;
        defer self.active_namespaces -= 1;

        const cs = self.tree.classStmt(node);
        const name_id = self.tree.className(cs);
        const name_str = self.tree.getString(name_id);
        const name_idx = try self.makeStringConstant(name_str);

        if (manifest.compiler_intrinsics.has(name_str)) {
            return self.fail(error.ProtectedSymbol, "'{s}' is a built-in and can't be redefined", .{name_str});
        }

        // `class Fasteners::Nut`: a class of a namespace there is, found from the top level as
        // `Fasteners::Nut` reads it, the namespaces its body is in the path's. The namespace is
        // pushed under the class, which becomes its member once built (its path was read as
        // a plain name: a string id out of range)
        const namespace = self.tree.classNamespace(cs);
        const enclosing = self.namespace_stack;
        if (namespace.len > 0) self.namespace_stack = .empty;
        defer if (namespace.len > 0) {
            self.namespace_stack.deinit(self.allocator);
            self.namespace_stack = enclosing;
        };
        if (namespace.len > 0) {
            try self.emitNamespacePath(namespace);
            _ = try self.hiddenLocalSlots(1);
            for (namespace) |part| try self.namespace_stack.append(self.allocator, self.tree.getString(part));
        }

        try self.namespace_stack.append(self.allocator, name_str);
        defer _ = self.namespace_stack.pop();

        // Made, or reopened, by its full name (`Fasteners::Nut`): by its own, a nested class
        // reopened a top-level class of that name, and a nested one reopened was a new class
        const full_name = try self.buildFullyQualifiedPath(name_str, self.namespace_stack.items.len - 1);
        defer self.allocator.free(full_name);
        try self.emitOpWithOperand(.op_class, .op_class_wide, try self.makeStringConstant(full_name));

        if (cs.super_class != .none) {
            try self.compileNode(cs.super_class);
            try self.emitOp(.op_inherit);
        }

        const body_node = self.tree.getNode(cs.body).?;
        const block_payload = self.tree.block(body_node);
        const stmts = self.tree.getNodes(block_payload.stmts);

        // Compile entire class body natively!
        try self.enterNamespaceSelf();
        defer self.leaveNamespaceSelf();
        try self.compileNamespaceBody(stmts, false);

        // Export Fully Qualified Name
        try self.defineFullyQualifiedNamespace(name_str);

        if (namespace.len > 0) {
            // A member of the namespace under it; the statement is nil, as a top-level class is
            try self.emitOpWithOperand(.op_set_member, .op_set_member_wide, name_idx);
            try self.emitOp(.op_pop);
            try self.emitOp(.op_pop);
            try self.emitOp(.op_nil);
            return;
        }
        const sym = self.symbols[@backingInt(node_idx)];
        if (self.active_namespaces > 1) {
            try self.emitOpWithOperand(.op_set_member, .op_set_member_wide, name_idx);
        } else if (sym == .local and self.enclosing != null) {
            const slot = self.getNextLocalSlot();
            try self.addLocal(name_id, slot);
            try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot);
        } else {
            try self.emitDefineGlobal(name_idx);
            try self.emitOp(.op_nil);
        }
    }

    fn compileModuleStmt(self: *Compiler, node: *const ast.Node) CompileError!void {
        self.active_namespaces += 1;
        defer self.active_namespaces -= 1;

        const ms = self.tree.moduleStmt(node);
        const name_id = ms.name;
        const name_str = self.tree.getString(name_id);
        const name_idx = try self.makeStringConstant(name_str);

        // As a class named so is: `module Math` replaced the built-in (`Math.sqrt` was gone),
        // and reopened, it would add to it
        if (manifest.compiler_intrinsics.has(name_str)) {
            return self.fail(error.ProtectedSymbol, "'{s}' is a built-in and can't be redefined", .{name_str});
        }

        try self.namespace_stack.append(self.allocator, name_str);
        defer _ = self.namespace_stack.pop();

        // Made, or reopened, by its full name, as a class is: a second `module A` was a new
        // module, the first one's members lost
        const full_name = try self.buildFullyQualifiedPath(name_str, self.namespace_stack.items.len - 1);
        defer self.allocator.free(full_name);
        try self.emitOpWithOperand(.op_module, .op_module_wide, try self.makeStringConstant(full_name));

        const body_node = self.tree.getNode(ms.body).?;
        const block_payload = self.tree.block(body_node);
        const stmts = self.tree.getNodes(block_payload.stmts);

        // Compile entire module body natively
        try self.enterNamespaceSelf();
        defer self.leaveNamespaceSelf();
        try self.compileNamespaceBody(stmts, false);

        // Export Fully Qualified Name
        try self.defineFullyQualifiedNamespace(name_str);

        if (self.active_namespaces > 1) {
            try self.emitOpWithOperand(.op_set_member, .op_set_member_wide, name_idx);
        } else {
            try self.emitDefineGlobal(name_idx);
            try self.emitOp(.op_nil);
        }
    }

    /// `block_given?`, with or without parentheses: whether the enclosing method got a block.
    fn emitBlockGiven(self: *Compiler) CompileError!void {
        if (!self.insideDef()) return self.fail(error.OutsideMethod, "block_given? can only be used inside a def", .{});
        try self.emitOp(.op_block_given);
    }

    fn compileSuperCall(self: *Compiler, node: *const ast.Node) CompileError!void {
        const sc = self.tree.superCall(node);
        const call_offset = self.current_source_offset;
        if (!self.insideDef()) return self.fail(error.OutsideMethod, "super can only be used inside a def", .{});
        // The method's receiver: in a block, through its self upvalue (slot 0 there is the block).
        try self.emitPushSelf();

        var call: CallArgs = .{ .count = 0 };

        if (sc.implicit_args) {
            // Only a method knows its own parameters; a block's would be forwarded instead.
            if (self.paused_scope != null) return self.fail(error.OutsideMethod, "super without arguments can't forward the method's from here; write super(...) with the arguments", .{});
            if (!self.is_method) return self.fail(error.OutsideMethod, "super without arguments can't forward a block's; write super(...) with the arguments", .{});
            const func = self.function orelse return error.UnknownNode;
            const arity = func.arity;

            // Forward the method's own parameters, the kwarg map included (it is the last of
            // the arity slots). A `*rest` parameter holds an Array, so it is spread back into
            // separate arguments: the positionals are packed into one Array, like `f(*xs)`.
            if (func.splat_pos) |splat_pos| {
                try self.emitOp(.op_build_array);
                try self.emitByte(0);
                self.simulatePush(1);
                for (0..arity) |i| {
                    try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, @intCast(i + 1));
                    try self.emitOp(if (i == splat_pos) .op_array_spread else .op_array_push);
                }
            } else {
                for (0..arity) |i| {
                    try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, @intCast(i + 1));
                }
            }
            if (sc.block == .none) {
                // Forward the parent's block (nil when it got none)
                try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, @intCast(arity + 1));
            } else {
                // An explicitly passed block overrides the implicit one
                try self.compileBlockLiteral(sc.block);
            }
            call = if (func.splat_pos != null)
                .{ .count = 2, .flags = .{ .has_block = true, .spread = true, .has_kwargs = func.has_kwargs } }
            else
                .{ .count = @as(usize, arity) + 1, .flags = .{ .has_block = true, .has_kwargs = func.has_kwargs } };
        } else {
            call = try self.compileCallArguments(self.tree.getNamedArgs(sc.args), sc.block);
        }

        self.callAt(call_offset);
        try self.emitCall(.op_super_invoke, call);

        // Pop the arguments + the implicit `self` receiver
        self.simulatePop(call.count + 1);
        self.simulatePush(1);
    }

    fn compileIfStmt(self: *Compiler, node: *const ast.Node, expected_entry_depth: usize) CompileError!void {
        const if_payload = self.tree.ifStmt(node);
        try self.compileNode(if_payload.condition);
        if (if_payload.is_unless) try self.emitOp(.op_not);

        const then_jump = try self.emitJump(.op_pop_jump_if_false);

        try self.compileNode(if_payload.then_branch);

        // Force sync before branch jump
        self.current_stack_depth = expected_entry_depth + 1;
        const else_jump = try self.emitJump(.op_jump);

        self.patchJump(then_jump);

        // False branch: the jump popped the condition
        self.current_stack_depth = expected_entry_depth;

        if (if_payload.else_branch != .none) {
            try self.compileNode(if_payload.else_branch);
        } else {
            try self.emitOp(.op_nil);
        }

        self.patchJump(else_jump);
        // Guarantee perfectly balanced exit
        self.current_stack_depth = expected_entry_depth + 1;
    }

    fn compileWhileStmt(self: *Compiler, node: *const ast.Node, expected_entry_depth: usize) CompileError!void {
        const while_payload = self.tree.whileStmt(node);
        const loop_start = self.current_chunk.code.items.len;

        // Push loop state WITH stack depth
        try self.loops.append(self.allocator, .{
            .start = loop_start,
            .depth = self.current_stack_depth,
            .unwind_depth = self.unwind_stack.items.len,
        });

        try self.emitStop(while_payload.condition);
        try self.compileNode(while_payload.condition);
        if (while_payload.is_until) try self.emitOp(.op_not);

        const exit_jump = try self.emitJump(.op_pop_jump_if_false);

        try self.compileNode(while_payload.body);

        // Force sync before loop jump
        self.current_stack_depth = expected_entry_depth + 1;
        try self.emitOp(.op_pop); // Pop the body's yielded result

        try self.emitLoop(loop_start);

        self.patchJump(exit_jump);

        // The jump here popped the condition
        self.current_stack_depth = expected_entry_depth;

        try self.emitOp(.op_nil); // Natural exit yields nil

        // Pop loop state and safely patch all 'break' jump addresses
        var cur_loop = self.loops.pop().?;
        defer cur_loop.exit_jumps.deinit(self.allocator);
        for (cur_loop.exit_jumps.items) |jmp| {
            self.patchJump(jmp);
        }

        // Guarantee perfectly balanced exit
        self.current_stack_depth = expected_entry_depth + 1;
    }

    /// `for targets in iterable ... end`. The iterable, how far the loop has got and a Map's
    /// walk (its token and its end, VM.pushForEntry) live in four hidden locals, so around `break` and `next` the stack is as
    /// in a while loop, and `return` leaves the method as from any loop. Like Ruby's, the
    /// loop's value is the iterable, or what `break` passes.
    fn compileForStmt(self: *Compiler, node: *const ast.Node, expected_entry_depth: usize) CompileError!void {
        const fs = self.tree.forStmt(node);
        const targets = self.tree.getLhsExprs(fs.targets);
        try self.declareTargets(targets);

        const state = try self.hiddenLocalSlots(FOR_STATE_SLOTS);
        try self.compileNode(fs.iterable);
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, state);
        try self.emitOp(.op_pop);
        try self.emitConstant(value.Value.initNumber(0));
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, state + 1);
        try self.emitOp(.op_pop);
        // A Map's walk, begun at its first step
        try self.emitForgetWalk(state);
        try self.emitOp(.op_nil);
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, state + 3);
        try self.emitOp(.op_pop);

        const loop_start = self.current_chunk.code.items.len;
        try self.loops.append(self.allocator, .{
            .start = loop_start,
            .depth = self.current_stack_depth,
            .unwind_depth = self.unwind_stack.items.len,
        });

        try self.emitStop(fs.iterable);
        const exit_jump = try self.emitForNext(state);
        // One target takes the element whole, as in Ruby; several spread it.
        if (targets.len == 1 and targets[0].modifier == null) {
            try self.compileDestructure(targets[0]);
        } else {
            try self.compileUnpackInto(targets);
        }

        try self.compileNode(fs.body);
        self.current_stack_depth = expected_entry_depth + 1;
        try self.emitOp(.op_pop); // the body's value
        try self.emitLoop(loop_start);

        // Leaving when the iterable runs out: no element was pushed.
        self.patchJump(exit_jump);
        self.current_stack_depth = expected_entry_depth;
        try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, state);

        // `break value` jumps past that, with its value already on the stack.
        var cur_loop = self.loops.pop().?;
        defer cur_loop.exit_jumps.deinit(self.allocator);
        for (cur_loop.exit_jumps.items) |jmp| self.patchJump(jmp);
        self.current_stack_depth = expected_entry_depth + 1;
        // Out of the loop either way: its local lets the Map's token go, so the Map's
        // deleted entries wait no longer than the next collection
        try self.emitForgetWalk(state);
    }

    /// Clears the local of the `for` loop at `state` that holds a Map's token; the stack is
    /// left as it was.
    fn emitForgetWalk(self: *Compiler, state: u16) CompileError!void {
        try self.emitOp(.op_nil);
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, state + 2);
        try self.emitOp(.op_pop);
    }

    fn compileTernaryOp(self: *Compiler, node: *const ast.Node, expected_entry_depth: usize) CompileError!void {
        const ternary = self.tree.ternaryExpr(node);
        try self.compileNode(ternary.condition);
        const then_jump = try self.emitJump(.op_pop_jump_if_false);
        try self.compileNode(ternary.then_branch);
        const else_jump = try self.emitJump(.op_jump);

        self.patchJump(then_jump);

        // False branch: the jump popped the condition
        self.current_stack_depth = expected_entry_depth;

        try self.compileNode(ternary.else_branch);
        self.patchJump(else_jump);
    }

    fn compileRange(self: *Compiler, node: *const ast.Node) CompileError!void {
        const r = self.tree.range(node);
        try self.compileNode(r.start);
        try self.compileNode(r.end);

        if (r.step != .none) {
            try self.compileNode(r.step);
        } else {
            try self.emitConstant(value.Value.initNumber(1.0)); // Default step
        }

        try self.emitOp(.op_build_range);
        try self.emitByte(if (r.is_exclusive) 1 else 0);

        self.simulatePop(3); // Pops start, end, step
        self.simulatePush(1); // Pushes ObjRange
    }

    fn compileInterpolatedString(self: *Compiler, node: *const ast.Node) CompileError!void {
        const parts = self.tree.getNodes(self.tree.nodeSpan(node));
        for (parts) |part| {
            try self.compileNode(part);
        }

        if (parts.len > limits.MAX_SHORT_CONSTANTS) return error.TooManyConstants;

        try self.emitOp(.op_interpolate);
        try self.emitByte(@intCast(parts.len));

        self.simulatePop(parts.len);
        self.simulatePush(1); // Pushes the final merged String
    }

    fn compilePropertyAssignment(self: *Compiler, node: *const ast.Node) CompileError!void {
        const pa = self.tree.propertyAssignment(node);
        const prop_name = self.tree.getString(pa.property);

        const name_idx = try self.makeStringConstant(prop_name);

        try self.compileNode(pa.target); // Stack: [target]

        if (pa.op) |op| {
            // Duplicate the pointer instead of re-evaluating the AST
            try self.emitOp(.op_dup); // Stack: [target, target]

            // Compound assignments must read properties via op_get_property, not op_invoke
            try self.emitOpWithOperand(.op_get_property, .op_get_property_wide, name_idx);
            try self.emitInlineCacheIndex();
            // Stack is now: [target, old_val]

            try self.compileCompoundValue(op, pa.value); // Stack: [target, new_val]

            // Stack is now: [target, new_val]
        } else {
            try self.compileNode(pa.value); // Stack: [target, new_val]
        }

        // op_set_property consumes both target and new_val, then pushes new_val back
        try self.emitOpWithOperand(.op_set_property, .op_set_property_wide, name_idx);
        try self.emitInlineCacheIndex();
    }

    fn compileBlock(self: *Compiler, node: *const ast.Node) CompileError!void {
        const block_payload = self.tree.block(node);
        const stmts = self.tree.getNodes(block_payload.stmts);

        // Unpack each destructured parameter (`|(x, y)|`) from its positional slot, as
        // declareParams numbers them (slot 0 is the closure)
        var slot: u16 = 1;
        for (self.tree.getParams(block_payload.params)) |param| {
            if (param.is_keyword or param.modifier == .double_splat or param.modifier == .block) continue;
            if (!param.pattern.isEmpty()) {
                try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, slot);
                try self.compileDestructurePattern(param.pattern);
            }
            slot += 1;
        }

        // A test block is a statement of the file's own body alone, where it is compiled as
        // a test (compileTestBlock); anywhere else it is the error that says so. The file's
        // tests run after the rest of its top level, in their order, wherever they stand: a
        // test sees what the file sets below it, and the file's value is its last other
        // statement's. (Each ran where it stood, before the code after it.)
        const is_file_body = self.enclosing == null and node == self.tree.getNode(self.tree.root);
        var others: usize = 0;
        for (stmts) |stmt_idx| {
            if (!(is_file_body and self.isTestStatement(stmt_idx))) others += 1;
        }
        if (others == 0) {
            try self.emitOp(.op_nil);
        } else {
            var compiled: usize = 0;
            for (stmts) |stmt_idx| {
                if (is_file_body and self.isTestStatement(stmt_idx)) continue;
                try self.emitStop(stmt_idx);
                try self.compileNode(stmt_idx);
                compiled += 1;
                // Unconditionally pop every statement except the last one!
                if (compiled < others) try self.emitOp(.op_pop);
            }
        }
        // Each leaves the stack as it found it, the file's value on top
        if (is_file_body) for (stmts) |stmt_idx| {
            _ = try self.compileTestBlock(stmt_idx);
        };
    }

    /// Whether the statement at `stmt_idx` is a test block, or an attempt at one.
    fn isTestStatement(self: *Compiler, stmt_idx: ast.NodeIndex) bool {
        const stmt = self.tree.getNode(stmt_idx) orelse return false;
        return macros.isTestForm(self.tree, stmt);
    }

    /// Makes the namespace on top of the stack (a class, module or singleton target)
    /// `self` for the body compiled next: it is kept in a hidden local, where the body's
    /// code and the blocks in it reach it. `self` there used to be the script closure
    /// (slot 0 of the top-level frame), so `@@count = 0` in a class body had "no class
    /// context" and `self.helper` called the script.
    fn enterNamespaceSelf(self: *Compiler) CompileError!void {
        const slot = try self.hiddenLocalSlots(1);
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot); // keeps the namespace on the stack
        try self.namespace_selfs.append(self.allocator, slot);
        if (self.stops) |stops| try stops.enters(self, slot);
    }

    fn leaveNamespaceSelf(self: *Compiler) void {
        if (self.stops) |stops| stops.leaves(self);
        _ = self.namespace_selfs.pop();
    }

    fn emitPushSelf(self: *Compiler) CompileError!void {
        if (self.rootCompiler().paused_scope) |scope| if (scope.receiver == .lost) {
            return self.fail(error.VariableNotCaptured, "this block doesn't use self, so what it is here isn't known", .{});
        };
        if (self.is_method) return self.emitOpWithOperand(.op_get_local, .op_get_local_wide, 0);
        // A class or module body: the namespace being defined
        if (self.namespace_selfs.last()) |slot| return self.emitOpWithOperand(.op_get_local, .op_get_local_wide, slot);
        // The top-level script
        if (self.enclosing == null) return self.emitOpWithOperand(.op_get_local, .op_get_local_wide, 0);
        // A block: the enclosing method's or namespace's `self`
        if (try self.resolveSelfUpvalue()) |upv_idx| {
            try self.emitOp(.op_get_upvalue);
            try self.emitByte(upv_idx);
        } else {
            // A block at the top level, outside any class: the script, like its parent
            try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, 0);
        }
    }

    fn emitVariableLoad(self: *Compiler, name_id: ast.StringId, sym: ?resolver.ScopeKind) CompileError!void {
        const name_str = self.tree.getString(name_id);
        const classification = try self.classifyStorage(name_id, sym);

        switch (classification.kind) {
            .constant => {
                if (self.namespace_stack.items.len > 0) {
                    var end_jumps = std.ArrayList(usize).empty;
                    defer end_jumps.deinit(self.allocator);

                    var i: usize = self.namespace_stack.items.len;
                    while (i > 0) {
                        const fq_name = try self.buildFullyQualifiedPath(name_str, i);

                        const fq_idx = try self.makeStringConstant(fq_name);

                        try self.emitOpWithOperand(.op_defined, .op_defined_wide, fq_idx);
                        const skip_jump = try self.emitJump(.op_jump_if_false);
                        try self.emitOp(.op_pop); // pop true

                        try self.emitGetGlobal(fq_idx);
                        try end_jumps.append(self.allocator, try self.emitJump(.op_jump));

                        self.patchJump(skip_jump);
                        try self.emitOp(.op_pop); // pop false

                        // Explicitly free inside the loop
                        self.allocator.free(fq_name);
                        i -= 1;
                    }

                    const global_idx = try self.makeStringConstant(name_str);
                    try self.emitGetGlobal(global_idx);

                    for (end_jumps.items) |jmp| self.patchJump(jmp);
                } else {
                    const name_idx = try self.makeStringConstant(name_str);
                    try self.emitGetGlobal(name_idx);
                }
            },
            .class_var => {
                try self.emitPushSelf();
                const name_idx = try self.makeStringConstant(name_str);
                try self.emitOpWithOperand(.op_get_class_var, .op_get_class_var_wide, name_idx);
            },
            .instance_var => {
                try self.emitPushSelf();
                const clean_name = if (name_str.len > 1) name_str[1..] else name_str;
                const name_idx = try self.makeStringConstant(clean_name);
                try self.emitOpWithOperand(.op_get_ivar, .op_get_ivar_wide, name_idx);
                try self.emitInlineCacheIndex();
            },
            .local => {
                try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, classification.index);
            },
            .upvalue => {
                try self.emitOp(.op_get_upvalue);
                try self.emitByte(@intCast(classification.index));
            },
            .global, .new_local => {
                const name_idx = try self.makeStringConstant(name_str);
                try self.emitGetGlobal(name_idx);
            },
        }
    }

    /// `classifyVariable`, where inside a def a plain name never writes a script global: every
    /// store path (rescue binding, destructuring, block params) gets the rule plain
    /// assignment has.
    fn classifyStorage(self: *Compiler, name_id: ast.StringId, sym: ?resolver.ScopeKind) CompileError!scope_mod.ResolvedVar {
        const name_str = self.tree.getString(name_id);
        const classified = try self.classifyVariable(name_id, sym);
        if (classified.kind == .global and identifier.kindOf(name_str) == .local and self.insideDef()) {
            return .{ .kind = .new_local };
        }
        return classified;
    }

    /// The variable a debugger's line assigns when nothing in reach has its name: the
    /// pause's own, gone when the run goes on. (It was a global of the script from then on.)
    /// Null anywhere else, and for a name something has: a method assigns no global.
    fn makePausedVariable(self: *Compiler, name_id: ast.StringId) CompileError!?u8 {
        const scope = self.paused_scope orelse return null;
        const name = self.tree.getString(name_id);
        if (identifier.kindOf(name) != .local or self.resolveLocal(name_id) != null) return null;
        try self.refuseLost(name_id);
        if (scope.indexOf(name) == null) {
            if (!self.is_method and (scope.hasGlobal(name) or self.isScriptGlobal(name_id))) return null;
            scope.names.append(scope.allocator, name) catch return error.OutOfMemory;
        }
        return self.resolveUpvalue(name_id);
    }

    /// The hidden frame slot behind `scratch_slot`, allocated on first use.
    fn scratchLocalSlot(self: *Compiler) CompileError!u16 {
        if (self.scratch_slot) |slot| return slot;
        const slot = try self.hiddenLocalSlots(1);
        self.scratch_slot = slot;
        return slot;
    }

    /// `count` consecutive frame slots no name refers to; returns the first. Slot 0 holds
    /// the running closure, and at the top level it is also what `self` reads, so it is
    /// never handed out: function compilers reserve it up front, the top-level one here.
    fn hiddenLocalSlots(self: *Compiler, count: u16) CompileError!u16 {
        if (self.getNextLocalSlot() == 0) try self.addLocal(.none, 0);
        const first = self.getNextLocalSlot();
        for (0..count) |i| try self.addLocal(.none, first + @as(u16, @intCast(i)));
        return first;
    }

    /// Stores the value on top of the stack into the named variable and leaves the
    /// value there, whatever kind of variable the name turns out to be.
    fn emitVariableStore(self: *Compiler, name_id: ast.StringId, sym: resolver.ScopeKind) CompileError!void {
        const name_str = self.tree.getString(name_id);
        _ = try self.makePausedVariable(name_id);
        const classification = try self.classifyStorage(name_id, sym);

        switch (classification.kind) {
            .constant => {
                const fq_name = try self.buildFullyQualifiedPath(name_str, self.namespace_stack.items.len);
                defer self.allocator.free(fq_name);
                const fq_name_idx = try self.makeStringConstant(fq_name);

                try self.emitSetGlobal(fq_name_idx);

                if (self.namespace_stack.items.len == 0) {
                    const short_name_idx = try self.makeStringConstant(name_str);
                    try self.emitSetGlobal(short_name_idx);
                }
            },
            .class_var => {
                try self.emitPushSelf();
                const name_idx = try self.makeStringConstant(name_str);
                try self.emitOpWithOperand(.op_set_class_var, .op_set_class_var_wide, name_idx);
            },
            .instance_var => {
                // A plain `@x = v` pushes self before evaluating v (compileAssignment).
                // Here v is already on the stack (a destructured element, a rescued
                // error), but op_set_property needs [self, v] and the VM has no swap,
                // so park v in a hidden slot and reload it above self.
                const scratch = try self.scratchLocalSlot();
                try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, scratch); // [v]
                try self.emitPushSelf(); // [v, self]
                try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, scratch); // [v, self, v]
                const clean_name = if (name_str.len > 1) name_str[1..] else name_str;
                const name_idx = try self.makeStringConstant(clean_name);
                try self.emitOpWithOperand(.op_set_property, .op_set_property_wide, name_idx); // [v, v]
                try self.emitInlineCacheIndex();
                try self.emitOp(.op_pop); // [v]
            },
            .local => {
                try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, classification.index);
            },
            .upvalue => {
                try self.emitOp(.op_set_upvalue);
                try self.emitByte(@intCast(classification.index));
            },
            .global => {
                if (self.enclosing == null) {
                    const first = try self.script_globals.getOrPut(self.allocator, name_str);
                    if (!first.found_existing) first.value_ptr.* = self.current_source_offset;
                }
                const name_idx = try self.makeStringConstant(name_str);
                try self.emitSetGlobal(name_idx);
            },
            .new_local => {
                const slot = self.getNextLocalSlot();
                try self.addLocal(name_id, @intCast(slot));
                try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot);
            },
        }
    }

    fn handleMacroMethod(self: *Compiler, stmt_node: *const ast.Node, is_singleton: bool) CompileError!bool {
        if (stmt_node.tag != .method_call) return false;
        const mc = self.tree.methodCall(stmt_node);
        const func_name = self.tree.getString(mc.method_name);

        if (std.mem.eql(u8, func_name, "include") and mc.receiver == .none) {
            const args = self.tree.getNamedArgs(mc.args);
            if (args.len == 1) {
                try self.compileNode(args[0].value);
                try self.emitOp(.op_mixin);
                return true;
            }
        } else if ((std.mem.eql(u8, func_name, "attr_accessor") or std.mem.eql(u8, func_name, "attr_reader") or std.mem.eql(u8, func_name, "attr_writer")) and mc.receiver == .none) {
            // The accessors are defined here, while compiling: each argument is a name
            // written as a symbol or a string, plain (no keyword, splat or block). Anything
            // else was "internal compiler error", and a keyword's name was dropped. The
            // statement isn't compiled as a node, so its place is taken here: an error is
            // reported at it, and the accessors' code is the line's
            if (stmt_node.main_token < self.token_starts.len) self.current_source_offset = self.token_starts[stmt_node.main_token];
            const args = self.tree.getNamedArgs(mc.args);
            for (args) |arg| {
                const arg_node = self.tree.getNode(arg.value).?;
                const named = arg.name == .none and arg.modifier == null and (arg_node.tag == .symbol or arg_node.tag == .string);
                if (!named) return self.fail(error.InvalidAttribute, "{s} takes names as symbols or strings, such as {s}(:size)", .{ func_name, func_name });
                const name_str = self.tree.getString(self.tree.stringId(arg_node));
                if (!macros.isAttributeName(name_str)) return self.fail(error.InvalidAttribute, "{s} takes a name of letters, digits and `_`, such as {s}(:size), not \"{s}\"", .{ func_name, func_name, name_str });
                if (std.mem.eql(u8, func_name, "attr_reader") or std.mem.eql(u8, func_name, "attr_accessor")) {
                    try macros.emitAccessor(self, name_str, .reader, is_singleton);
                }
                if (std.mem.eql(u8, func_name, "attr_writer") or std.mem.eql(u8, func_name, "attr_accessor")) {
                    try macros.emitAccessor(self, name_str, .writer, is_singleton);
                }
            }
            return true;
        }
        return false;
    }

    /// Unifies Positional and Keyword Argument compilation for Method and Super calls
    /// Compiles a call's arguments onto the stack, in the order every call dispatch expects:
    /// the positionals (packed into one Array when any is a `*splat`, flagged `spread`), the
    /// keywords and `**hash` arguments as one trailing Map, then the block (`&blk` or a
    /// literal `do ... end` / `{ ... }`, flagged `has_block`).
    fn compileCallArguments(self: *Compiler, args: []const ast.NamedArg, literal_block: ast.NodeIndex) CompileError!CallArgs {
        var call: CallArgs = .{ .count = 0 };

        var has_splat = false;
        for (args) |arg| {
            if (isPositionalArg(arg) and arg.modifier == .splat) has_splat = true;
        }
        if (has_splat) {
            try self.emitOp(.op_build_array);
            try self.emitByte(0);
            self.simulatePush(1);
            for (args) |arg| {
                if (!isPositionalArg(arg)) continue;
                try self.compileNode(arg.value);
                try self.emitOp(if (arg.modifier == .splat) .op_array_spread else .op_array_push);
            }
            call = .{ .count = 1, .flags = .{ .spread = true } };
        } else {
            for (args) |arg| {
                if (!isPositionalArg(arg)) continue;
                try self.compileNode(arg.value);
                call.count += 1;
            }
        }

        if (try self.compileKeywordArguments(args)) {
            call.count += 1;
            call.flags.has_kwargs = true;
        }

        var block_arg: ast.NodeIndex = .none;
        for (args) |arg| {
            if (arg.modifier != .block) continue;
            if (block_arg != .none) return error.UnexpectedBlock;
            block_arg = arg.value;
        }
        if (block_arg != .none) {
            if (literal_block != .none) return error.UnexpectedBlock; // `f(&b) { ... }`
            try self.compileNode(block_arg);
        } else if (literal_block != .none) {
            try self.compileBlockLiteral(literal_block);
        }
        if (block_arg != .none or literal_block != .none) {
            call.count += 1;
            call.flags.has_block = true;
        }

        if (call.count > limits.MAX_ARGS) return error.TooManyArguments;
        return call;
    }

    fn isPositionalArg(arg: ast.NamedArg) bool {
        return arg.name == .none and arg.modifier != .block and arg.modifier != .double_splat;
    }

    /// Packs `name: value` and `**hash` arguments into one Map on the stack; false if the
    /// call has none.
    fn compileKeywordArguments(self: *Compiler, args: []const ast.NamedArg) CompileError!bool {
        var kw_count: usize = 0;
        var has_double_splat = false;
        for (args) |arg| {
            if (arg.name != .none) kw_count += 1;
            if (arg.modifier == .double_splat) has_double_splat = true;
        }
        if (kw_count == 0 and !has_double_splat) return false;
        // The Map they are made into holds no more, as a literal's: one more passed the
        // compiler and overflowed the count of what the VM takes off the stack
        if (kw_count > limits.MAX_HASH_ENTRIES) {
            return self.fail(error.TooManyConstants, "a call takes at most {d} keyword arguments; pass the rest in a Map with **", .{limits.MAX_HASH_ENTRIES});
        }

        if (!has_double_splat) {
            for (args) |arg| {
                if (arg.name == .none) continue;
                const name_idx = try self.makeSymbolConstant(self.tree.getString(arg.name));
                try self.emitOpWithOperand(.op_constant, .op_constant_wide, name_idx);
                try self.compileNode(arg.value);
            }
            try self.emitOpWithOperand(.op_build_map, .op_build_map_wide, kw_count);
            self.simulatePop(kw_count * 2);
            self.simulatePush(1);
            return true;
        }

        // `**hash` merges at run time, in source order with the named keywords.
        try self.emitOp(.op_build_map);
        try self.emitByte(0);
        self.simulatePush(1);
        for (args) |arg| {
            if (arg.modifier == .double_splat) {
                try self.compileNode(arg.value);
                try self.emitOp(.op_map_spread);
            } else if (arg.name != .none) {
                const name_idx = try self.makeSymbolConstant(self.tree.getString(arg.name));
                try self.emitOpWithOperand(.op_constant, .op_constant_wide, name_idx);
                try self.compileNode(arg.value);
                try self.emitOp(.op_map_insert);
            }
        }
        return true;
    }

    /// A `do ... end` / `{ ... }` block, compiled as a closure value.
    fn compileBlockLiteral(self: *Compiler, block_idx: ast.NodeIndex) CompileError!void {
        const block_payload = self.tree.block(self.tree.getNode(block_idx).?);
        try self.compileClosureBlock(self.tree.getParams(block_payload.params), block_idx, null, .block);
    }

    fn anySplat(self: *Compiler, nodes: []const ast.NodeIndex) bool {
        for (nodes) |n| {
            if (self.tree.getNode(n).?.tag == .splat_expr) return true;
        }
        return false;
    }

    /// Builds one Array from `nodes`, spreading each `*splat` element into it.
    fn compileSpreadArray(self: *Compiler, nodes: []const ast.NodeIndex) CompileError!void {
        try self.emitOp(.op_build_array);
        try self.emitByte(0);
        self.simulatePush(1);
        for (nodes) |n| {
            const node = self.tree.getNode(n).?;
            if (node.tag == .splat_expr) {
                try self.compileNode(self.tree.nodeIndex(node));
                try self.emitOp(.op_array_spread);
            } else {
                try self.compileNode(n);
                try self.emitOp(.op_array_push);
            }
        }
    }

    /// Emits a call opcode with its argument count and CallFlags.
    fn emitCall(self: *Compiler, op: chunk.OpCode, call: CallArgs) CompileError!void {
        try self.emitOp(op);
        try self.emitCallOperands(call);
    }

    fn emitCallOperands(self: *Compiler, call: CallArgs) CompileError!void {
        try self.emitByte(@intCast(call.count));
        try self.emitByte(@bitCast(call.flags));
    }

    /// Compiles the statement at `stmt_idx` as a test block, if it is one (`test("name") do
    /// ... end` at the file's top level; false for any other statement): to nothing unless
    /// `compile_tests`, else to the calls that run its body under `kupcad test`, after the
    /// file's other statements, as if written there
    ///
    ///     if __begin("name", skip)    # false when its `skip:` or --filter leaves it out
    ///       begin
    ///         <the block>.call
    ///         __pass()
    ///       rescue => e
    ///         __fail(e)               # an assertion, any error, a kernel error
    ///       end
    ///     end
    ///
    /// with the natives (stdlib/manifest.zig's `test_block`) as constants of the chunk, so
    /// no script can name them, and the error in a hidden local while its native is pushed
    /// under it. The body is the block it is written as: it sees the file's variables and defs
    /// and sets them, a variable it first sets is its own, and `next` or `return` leaves it.
    fn compileTestBlock(self: *Compiler, stmt_idx: ast.NodeIndex) CompileError!bool {
        const node = self.tree.getNode(stmt_idx) orelse return false;
        if (!macros.isTestForm(self.tree, node)) return false;
        if (node.main_token < self.token_starts.len) self.current_source_offset = self.token_starts[node.main_token];
        const name = macros.testName(self.tree, node) orelse return self.fail(error.InvalidTest, macros.TEST_FORM_HELP, .{});
        if (macros.isBlankTestName(name)) return self.fail(error.InvalidTest, macros.TEST_NAME_HELP, .{});
        if (!self.compile_tests) return true;

        try self.emitStop(stmt_idx);
        const support = try self.testSupport();
        const entry_depth = self.current_stack_depth;

        try self.emitOpWithOperand(.op_constant, .op_constant_wide, support.begin);
        try self.emitOpWithOperand(.op_constant, .op_constant_wide, try self.makeStringConstant(name));
        // Its `skip:`, the file's own code as its body is, or nil
        const skip = macros.testSkip(self.tree, node);
        if (skip != .none) try self.compileNode(skip) else try self.emitOp(.op_nil);
        try self.emitCall(.op_call, .{ .count = 2 });
        self.simulatePop(3);
        self.simulatePush(1); // whether it runs
        const skip_jump = try self.emitJump(.op_jump_if_false);
        try self.emitOp(.op_pop);

        const rescue_jump = try self.emitJump(.op_setup_rescue);
        try self.unwind_stack.append(self.allocator, .rescue_handler);
        // The body as the block it is written as, called here: `next` and `return` leave the
        // test, and a variable it first sets is its own. (Its statements were compiled in
        // place: `next` was an internal error, `return` ended the file, and what one test set
        // the next one saw.)
        self.test_body_next = true;
        defer self.test_body_next = false;
        try self.compileBlockLiteral(macros.testBody(self.tree, node));
        try self.emitInvoke("call", .{ .count = 0 });
        try self.emitOp(.op_pop);
        _ = self.unwind_stack.pop();
        try self.emitOp(.op_pop_rescue);
        try self.emitOpWithOperand(.op_constant, .op_constant_wide, support.pass);
        try self.emitCall(.op_call, .{ .count = 0 });
        self.simulatePop(1);
        self.simulatePush(1);
        try self.emitOp(.op_pop);
        const end_jump = try self.emitJump(.op_jump);

        // `op_setup_rescue` jumps here with the error pushed
        self.patchJump(rescue_jump);
        self.current_stack_depth = entry_depth + 1;
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, support.error_slot); // keeps it on the stack
        try self.emitOp(.op_pop);
        try self.emitOpWithOperand(.op_constant, .op_constant_wide, support.fail);
        try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, support.error_slot);
        try self.emitCall(.op_call, .{ .count = 1 });
        self.simulatePop(2);
        self.simulatePush(1);
        try self.emitOp(.op_pop);
        const done_jump = try self.emitJump(.op_jump);

        // A test the filter leaves out: its false is still on the stack
        self.patchJump(skip_jump);
        self.current_stack_depth = entry_depth + 1;
        try self.emitOp(.op_pop);
        self.patchJump(end_jump);
        self.patchJump(done_jump);
        self.current_stack_depth = entry_depth;
        return true;
    }

    /// `assert_raises(ErrorClass = nil, message = nil) do ... end`, anywhere: as if written
    ///
    ///     raised = nil                      # a hidden local
    ///     begin
    ///       <body>
    ///     rescue Exception => e
    ///       raised = e
    ///     end
    ///     __raised(raised, ErrorClass, message)   # stdlib/diagnostics.zig's check; the error
    ///
    /// which no native could do alone, as none catches what a block raises. Its value is the
    /// error raised.
    fn compileAssertRaises(self: *Compiler, node: *const ast.Node) CompileError!void {
        const mc = self.tree.methodCall(node);
        if (mc.block == .none) return self.fail(error.InvalidTest, "assert_raises takes a block: assert_raises(ArgumentError) do ... end", .{});
        const args = self.tree.getNamedArgs(mc.args);
        if (args.len > 2) return self.fail(error.TooManyArguments, "assert_raises takes an error class and a message at most", .{});
        for (args) |arg| if (arg.name != .none or arg.modifier != null) return self.fail(error.InvalidTest, "assert_raises takes its class and message as plain arguments", .{});
        const block_payload = self.tree.block(self.tree.getNode(mc.block).?);
        if (block_payload.params.start != block_payload.params.end) return self.fail(error.InvalidTest, "assert_raises' block takes no parameters", .{});
        const body = self.tree.getNodes(block_payload.stmts);
        const entry_depth = self.current_stack_depth;
        const slot = try self.hiddenLocalSlots(1);

        try self.emitOp(.op_nil);
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot);
        try self.emitOp(.op_pop);
        const rescue_jump = try self.emitJump(.op_setup_rescue);
        try self.unwind_stack.append(self.allocator, .rescue_handler);
        for (body) |stmt| {
            try self.emitStop(stmt);
            try self.compileNode(stmt);
            try self.emitOp(.op_pop);
        }
        _ = self.unwind_stack.pop();
        try self.emitOp(.op_pop_rescue);
        const end_jump = try self.emitJump(.op_jump);
        self.patchJump(rescue_jump);
        self.current_stack_depth = entry_depth + 1; // the error, pushed by the throw
        try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot);
        try self.emitOp(.op_pop);
        self.patchJump(end_jump);
        self.current_stack_depth = entry_depth;

        const check = try self.nativeConstant("assert_raises", manifest.test_block.raised);
        try self.emitOpWithOperand(.op_constant, .op_constant_wide, check);
        try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, slot);
        if (args.len > 0) try self.compileNode(args[0].value) else try self.emitOp(.op_nil);
        if (args.len > 1) try self.compileNode(args[1].value) else try self.emitOp(.op_nil);
        try self.emitCall(.op_call, .{ .count = 3 });
        self.simulatePop(4);
        self.simulatePush(1); // the error raised
    }

    /// What the file's test blocks share, made at the first: the natives as constants, and
    /// the hidden local that holds a failed test's error.
    fn testSupport(self: *Compiler) CompileError!TestSupport {
        if (self.test_support) |support| return support;
        const support: TestSupport = .{
            .begin = try self.nativeConstant("test", manifest.test_block.begin),
            .pass = try self.nativeConstant("test", manifest.test_block.pass),
            .fail = try self.nativeConstant("test", manifest.test_block.fail),
            .error_slot = try self.hiddenLocalSlots(1),
        };
        self.test_support = support;
        return support;
    }

    /// The constant slot of the native `function`, named `name` in its errors. A native
    /// lives as long as the VM (memory.zig's builtins arena), so none is rooted here.
    fn nativeConstant(self: *Compiler, name: []const u8, function: value.NativeFn) CompileError!usize {
        const native = self.vm.gc.allocateNative(name, function) catch return error.OutOfMemory;
        return self.makeConstant(value.Value.initObj(&native.obj));
    }

    /// Unifies Method, Macro, and Statement parsing for Classes, Modules, and Singleton blocks
    fn compileNamespaceBody(self: *Compiler, stmts: []const ast.NodeIndex, is_singleton: bool) CompileError!void {
        for (stmts) |stmt_idx| {
            try self.emitStop(stmt_idx);
            const stmt_node = self.tree.getNode(stmt_idx).?;
            if (stmt_node.tag == .def_stmt) {
                const ds = self.tree.defStmt(stmt_node);
                const method_name = self.tree.getString(ds.name);

                var is_class_method = ds.is_class_method or std.mem.startsWith(u8, method_name, "self.");
                if (is_singleton) is_class_method = true; // In `class << self`, all methods are class methods

                var final_name = method_name;
                if (std.mem.startsWith(u8, method_name, "self.")) {
                    final_name = method_name[5..];
                }

                const m_name_idx = try self.makeStringConstant(final_name);
                const params = self.tree.getParams(ds.params);

                try self.compileClosureBlock(params, ds.body, final_name, if (ds.is_private) .private_method else .method);
                try self.emitOpWithOperand(if (is_class_method) .op_class_method else .op_method, if (is_class_method) .op_class_method_wide else .op_method_wide, m_name_idx);
            } else if (try self.handleMacroMethod(stmt_node, is_singleton)) {
                // Macro handled successfully
            } else {
                try self.compileNode(stmt_idx);
                // A constant assigned in the body (`BAR = 7`) also becomes a member of the
                // namespace below it on the stack, as a nested class does, so `Foo::BAR`
                // reads it: only its global "Foo::BAR" existed, which `::` doesn't look up.
                if (stmt_node.tag == .assignment) {
                    const name = self.tree.getString(self.tree.assignment(stmt_node).name);
                    if (identifier.kindOf(name) == .constant) {
                        try self.emitOpWithOperand(.op_set_member, .op_set_member_wide, try self.makeStringConstant(name));
                    }
                }
                try self.emitOp(.op_pop);
            }
        }
    }

    /// Emits the fully qualified alias for nested modules and classes
    fn defineFullyQualifiedNamespace(self: *Compiler, short_name: []const u8) CompileError!void {
        const fq_name = try self.buildFullyQualifiedPath(short_name, self.namespace_stack.items.len - 1);
        defer self.allocator.free(fq_name);

        if (!std.mem.eql(u8, fq_name, short_name)) {
            const fq_name_idx = try self.makeStringConstant(fq_name);
            try self.emitSetGlobal(fq_name_idx);
        }
    }

    fn compileDestructure(self: *Compiler, target: ast.LhsExpr) CompileError!void {
        // Assign the unpacked value currently on top of the stack to the target identifier
        if (target.name != .none) {
            // Stored as a local would be: the classification finds whether the name is a
            // constant, a class variable, an existing local, an upvalue or a global
            try self.emitVariableStore(target.name, .local);

            // `emitVariableStore` is designed for standard assignments, so it ALWAYS leaves
            // the assigned value on the stack. Destructuring expects to consume the value
            // to move to the next array element, so we must pop it unconditionally here.
            try self.emitOp(.op_pop);
        } else {
            // Unhandled pattern or skipped element (e.g., `_`): pop to maintain stack equilibrium
            try self.emitOp(.op_pop);
        }
    }

    /// Unpacks the array on top of the stack into the names of a destructured block parameter
    /// (`|(x, (y, z))|`), as block locals. A splat (`|(a, *rest, z)|`) takes what the names
    /// around it leave, as `a, *rest, z = value` does.
    fn compileDestructurePattern(self: *Compiler, pattern: ast.Span) CompileError!void {
        // Save simulator state to prevent stack corruption on TooManyConstants aborts
        const saved_depth = self.current_stack_depth;
        errdefer self.current_stack_depth = saved_depth;

        const elements = self.tree.getParams(pattern);
        if (splatIndex(elements)) |before| {
            const after = elements.len - 1 - before;
            if (before > limits.MAX_SHORT_CONSTANTS or after > limits.MAX_SHORT_CONSTANTS) return error.TooManyConstants;
            try self.emitOp(.op_unpack_splat);
            try self.emitByte(@intCast(before));
            try self.emitByte(@intCast(after));
        } else {
            if (elements.len > limits.MAX_SHORT_CONSTANTS) return error.TooManyConstants;
            try self.emitOp(.op_unpack);
            try self.emitByte(@intCast(elements.len));
        }
        self.simulatePop(1);
        self.simulatePush(elements.len);

        var i: usize = elements.len;
        while (i > 0) {
            i -= 1;
            const element = elements[i];
            // A default, a keyword or `**`, which the parser reports: no array element is one
            if (element.is_keyword or element.default_value != .none or element.modifier == .double_splat or element.modifier == .block) return error.UnknownNode;
            if (!element.pattern.isEmpty()) {
                try self.compileDestructurePattern(element.pattern);
                continue;
            }
            // A destructured name is a parameter like a plain `|x|`: it always shadows an
            // outer variable of the same name instead of writing through it.
            const slot = self.resolveLocal(element.name) orelse blk: {
                const new_slot = self.getNextLocalSlot();
                try self.addLocal(element.name, new_slot);
                break :blk new_slot;
            };
            try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, slot);
            try self.emitOp(.op_pop);
        }
    }

    /// What a closure is compiled as: a block or lambda, or a `def`, which may be private.
    const ClosureKind = enum { block, method, private_method };

    fn compileClosureBlock(self: *Compiler, params: []const ast.Param, body_node: ast.NodeIndex, func_name: ?[]const u8, kind: ClosureKind) CompileError!void {
        const is_method = kind != .block;
        const func = try self.vm.gc.allocateFunction(self.vm);
        func.namespace = self.rootModuleNamespace();
        func.is_lambda = !is_method;
        func.is_method = is_method;
        func.is_private = kind == .private_method;

        // Root the function immediately: it is reachable from nothing else until
        // it lands in our constant pool, and every allocation below (its name,
        // the child's constants) may trigger a collection.
        self.vm.ensureStackCapacity(self.vm.stack_top + 1) catch return error.OutOfMemory;
        self.vm.push(value.Value.initObj(&func.obj));
        var func_rooted = true;
        errdefer if (func_rooted) {
            _ = self.vm.pop();
        };

        // Assign the method name so `super()` can dynamically look up the hierarchy
        if (func_name) |n| {
            const str_val = try self.vm.allocateString(n);
            func.name = str_val.asString();
        }

        const layout = try ParamLayout.of(params);
        func.arity = layout.arity;
        func.splat_pos = layout.splat_pos;
        func.has_kwargs = layout.has_kwargs;
        func.min_args = layout.min_args;

        const child_chunk = try self.allocator.create(chunk.Chunk);
        child_chunk.* = chunk.Chunk.init();
        func.chunk = child_chunk;

        var child_compiler = try self.childCompiler(child_chunk, func, is_method);
        defer child_compiler.deinit();
        if (self.stops) |stops| try stops.opens(&child_compiler, self);
        for (params) |param| child_chunk.open_keywords = child_chunk.open_keywords or param.modifier == .double_splat;
        try child_compiler.declareParams(params, layout);
        if (layout.has_kwargs) try child_compiler.emitKeywordParams(params, layout.map_slot);
        try child_compiler.emitPositionalDefaults(params);
        try child_compiler.compile(body_node);

        // Extract the exact local footprint from the child AFTER compiling
        func.local_count = @max(child_compiler.locals.items.len, child_compiler.max_local_slot + 1);

        const func_val = value.Value.initObj(&func.obj);
        const func_idx = try self.makeConstant(func_val);
        // Now owned by our constant pool; unroot exactly once
        _ = self.vm.pop();
        func_rooted = false;

        try self.emitOpWithOperand(.op_closure, .op_closure_wide, func_idx);

        for (child_compiler.upvalues.items) |upv| {
            try self.emitByte(if (upv.is_local) 1 else 0);
            try self.emitByte(@intCast((upv.index >> 8) & 0xff));
            try self.emitByte(@intCast(upv.index & 0xff));
        }
    }

    /// The compiler of a function nested in this one, writing into `child_chunk`.
    fn childCompiler(self: *Compiler, child_chunk: *chunk.Chunk, func: *value.ObjFunction, is_method: bool) CompileError!Compiler {
        const is_test_body = self.test_body_next;
        self.test_body_next = false;
        return .{
            .is_test_body = is_test_body,
            .allocator = self.allocator,
            .tree = self.tree,
            .script_globals = .empty,
            .imported_symbols = .empty,
            .symbols = self.symbols,
            .token_starts = self.token_starts,
            .current_chunk = child_chunk,
            .vm = self.vm,
            .enclosing = self,
            .function = func,
            .is_method = is_method,
            .has_export_module = false,
            .active_namespaces = self.active_namespaces,
            .namespace_stack = try self.namespace_stack.clone(self.allocator), // Inherit lexical scope dynamically
            .upvalues = .empty,
            .locals = .empty,
            .loops = .empty,
            .scratch_ops = .empty,
            .scratch_rights = .empty,
            .current_stack_depth = 0,
            .max_stack_depth = 0,
            // Carry the recursion depth over: the child compiles on the same native
            // stack, so nested defs/blocks must count toward the same limit.
            .ast_depth = self.ast_depth,
            .current_source_offset = self.current_source_offset,
            .max_local_slot = 0,
            .stops = self.stops,
        };
    }

    /// Declares a function's parameters as its locals, each in its frame slot (ParamLayout).
    fn declareParams(self: *Compiler, params: []const ast.Param, layout: ParamLayout) CompileError!void {
        try self.addLocal(.none, 0); // the closure itself
        var slot: u8 = 1;
        for (params) |param| {
            if (param.modifier == .block) {
                try self.addLocal(param.name, layout.blockSlot());
            } else if (param.modifier == .double_splat) {
                try self.addLocal(param.name, layout.map_slot);
            } else if (!param.is_keyword) {
                try self.addLocal(param.name, slot);
                slot += 1;
            }
        }
        // Every slot up to the block's is a local, so the VM pads what a call leaves out
        while (self.locals.items.len <= layout.blockSlot()) {
            try self.addLocal(.none, @intCast(self.locals.items.len));
        }
        // Keyword parameters get the slots after the block. u16 like addLocal's slot: the
        // layout caps the LAST keyword's slot at MAX_ARGS (255), so a u8 counter overflowed
        // on its final `+= 1`.
        var keyword_slot: u16 = @as(u16, layout.blockSlot()) + 1;
        for (params) |param| {
            if (param.is_keyword) {
                try self.addLocal(param.name, keyword_slot);
                keyword_slot += 1;
            }
        }
    }

    /// Takes each keyword parameter out of the keyword map in `map_slot` into its local,
    /// evaluating its default when the call didn't give it.
    fn emitKeywordParams(self: *Compiler, params: []const ast.Param, map_slot: u8) CompileError!void {
        for (params) |param| {
            if (!param.is_keyword) continue;
            const kw_name_idx = try self.makeSymbolConstant(self.tree.getString(param.name));
            try self.current_chunk.keywords.append(self.allocator, .{ .name = @intCast(kw_name_idx), .required = param.default_value == .none });
            if (kw_name_idx <= limits.MAX_SHORT_CONSTANTS) {
                try self.emitOp(.op_extract_kwarg);
                try self.emitByte(map_slot);
                try self.emitByte(@intCast(kw_name_idx));
            } else {
                try self.emitOp(.op_extract_kwarg_wide);
                try self.emitByte(map_slot);
                try self.emitByte(@intCast((kw_name_idx >> 8) & 0xff));
                try self.emitByte(@intCast(kw_name_idx & 0xff));
            }

            if (param.default_value != .none) {
                // The extracted value is on top of the stack: not nil, it is the value
                const skip_default_jump = try self.emitJump(.op_jump_if_not_nil);
                // nil: pop it and evaluate the default instead
                try self.emitOp(.op_pop);
                try self.compileNode(param.default_value);
                self.patchJump(skip_default_jump);
            }

            const local_slot = self.resolveLocal(param.name).?;
            try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, local_slot);
            try self.emitOp(.op_pop);
        }
        // `**opts`, which shares the map's slot, keeps the keywords no parameter names: it was
        // the call's map, the named ones in it too, and nil for a call with none
        for (params) |param| {
            if (param.modifier != .double_splat) continue;
            try self.emitOp(.op_keyword_rest);
            try self.emitByte(map_slot);
        }
    }

    /// Gives each positional parameter with a default that default when the call left it
    /// out (the VM padded it with nil).
    fn emitPositionalDefaults(self: *Compiler, params: []const ast.Param) CompileError!void {
        for (params) |param| {
            if (param.is_keyword or param.modifier != null or param.default_value == .none) continue;
            const local_slot = self.resolveLocal(param.name) orelse continue;
            try self.emitOpWithOperand(.op_get_local, .op_get_local_wide, local_slot);
            // Given (not nil): skip the default
            const skip_default_jump = try self.emitJump(.op_jump_if_not_nil);
            // nil: pop it, evaluate the default and store it
            try self.emitOp(.op_pop);
            try self.compileNode(param.default_value);
            try self.emitOpWithOperand(.op_set_local, .op_set_local_wide, local_slot);
            self.patchJump(skip_default_jump);
            // The stored default, or the given value read above
            try self.emitOp(.op_pop);
        }
    }
};
