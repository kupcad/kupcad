//! `VM`: the bytecode interpreter. It verifies a chunk and runs it (`interpret`), with call
//! frames, rescue frames and inline caches; keeps the globals, modules and classes; records
//! geometry as DAG nodes and evaluates them on demand (`ensureConcrete`); and raises runtime
//! errors (`raiseError`).

const std = @import("std");
const path_mod = @import("../core/path.zig");
const builtin = @import("builtin");
const chunk = @import("chunk.zig");
const memory = @import("memory.zig");
const dag = @import("dag.zig");
const error_kind = @import("error_kind.zig");
pub const ErrorKind = error_kind.ErrorKind;
const verifier = @import("verifier.zig");
const limits = @import("../core/limits.zig");
const InstructionHooks = @import("instruction_hooks.zig").InstructionHooks;
const value = @import("../core/value.zig");
const hash_seed = @import("../core/hash_seed.zig");
const ast = @import("../core/ast.zig");
const identifier = @import("../core/identifier.zig");
const parameters = @import("../core/parameters.zig");
const host_mod = @import("host.zig");
const geom = @import("../core/geometry_handle.zig");
const dag_evaluator = @import("dag_evaluator.zig");
const profiler_mod = @import("profiler.zig");
const kernel = @import("../kernel/kernel.zig");
const kernel_interrupt = @import("../kernel/interrupt.zig");
const RunWatch = @import("run_watch.zig").RunWatch;
const PauseClock = @import("pause_clock.zig").PauseClock;
const Attention = @import("attention.zig").Attention;
const Stop = @import("stops.zig").Stop;
const Debugging = @import("debugging.zig").Debugging;
const Vfs = @import("../vfs/vfs.zig").Vfs;
const LineIndex = @import("../core/line_index.zig").LineIndex;
const EarlierNames = @import("../core/earlier_names.zig").EarlierNames;
const EngineConfig = @import("../core/engine_config.zig").EngineConfig;
const sequence = @import("sequence.zig");
const owned_keys = @import("../core/owned_keys.zig");
const run_report = @import("run_report.zig");
const RunReport = run_report.RunReport;
const Text = @import("text.zig").Text;
const Progress = @import("../core/progress.zig").Progress;

const log = std.log.scoped(.vm);

pub const Host = host_mod.Host;

/// How the VM's helpers that are written to be inlined are called: inlined where the build
/// optimises, and as calls in a debug build. Inlined there, each use keeps its own
/// arguments and locals in its caller's stack frame, and nearly all of them are runLoop's,
/// whose frame every run nested in a built-in's call holds: as calls, a level of a debug
/// build takes 20 KiB where it took 33 (vm_runtime_test keeps MAX_NESTED_RUNS of them
/// within the native stack). An optimised build is the same machine code either way.
const RELEASE_INLINE: std.builtin.CallingConvention = if (builtin.mode == .debug) .auto else .@"inline";

/// Where runLoop's code starts: at a memory page. The loop's speed depends on where its
/// instructions lie, so code added anywhere before it in the binary moved the loop and
/// changed it: two builds with the same loop, one with a print added to the session's
/// start, differed by 5 % on a loop of locals (an M3, measured over placements of the
/// data). At a page's start the loop lies the same whatever else the binary holds. The
/// 16 KiB page of Apple's arm64 is the one measured; 4 KiB elsewhere, a page there.
const RUN_LOOP_ALIGN = if (builtin.cpu.arch.isWasm()) @alignOf(fn () void) else if (builtin.cpu.arch == .aarch64 and builtin.os.tag.isDarwin()) 16384 else 4096;

/// Stack slots every native call may push (GC roots) without reserving them (see VM.push).
const NATIVE_STACK_RESERVE = 16;
/// How much a run's scratch arena may hold before one of its loops frees it
/// (VM.recycleScratch): the messages of hundreds of errors, so a loop that raises a few
/// frees nothing.
pub const SCRATCH_RECYCLE_BYTES = 64 * 1024;
/// Instructions between two looks at the clock under a time limit: a clock read costs tens of
/// nanoseconds, these instructions tens of microseconds.
const TIME_CHECK_INTERVAL = 4096;
/// What stops a run past its time limit (VM.setTimeLimit), with the limit in milliseconds.
pub const TIME_LIMIT_MESSAGE = "Time limit: the run took longer than {d} ms, the most it was given: a loop that never ends, or a model too heavy for that time.";

/// Names an error lists (a module's exports, a JsonObject's keys) before "...".
pub const MAX_NAMES_LISTED = 8;
/// Backtraces list at most this many frames (see VM.BacktraceLines).
const MAX_BACKTRACE_FRAMES = 32;
/// Room for one backtrace line such as "    from script:12:3:in 'name'".
const MAX_TRACE_LINE_LEN = 256;

/// Values a call site pushes after its packed positional Array: the keyword Map and the block.
const MAX_TRAILING_CALL_VALUES = 2;
/// Bits a shift count may name in a bitwise op.
const BITWISE_INT_BITS: i64 = @bitSizeOf(i64);
/// 2^63: the smallest float magnitude outside i64 (-2^63 itself still fits).
const I64_FLOAT_BOUND: f64 = 0x1p63;

/// Where global generations come from, for every VM in the process: unique across them, so
/// a GlobalCache filled under one VM (a chunk can outlive it) never matches another's. A
/// usize, as wasm32 has no 64-bit atomics: a generation is taken per new name, not per run
/// of a loop, so even 32 bits don't wrap in practice.
var next_global_generation = std.atomic.Value(usize).init(1);

/// A class the VM keeps at hand (VM.classes): Object's and Exception's, and the class of each
/// kind of value that is no instance of a script's class, a Shape's among them (Ruby's
/// NilClass, Proc, Method, Class and Module too), so every value has a class.
pub const BuiltinClass = enum {
    object,
    exception,
    string,
    symbol,
    array,
    map,
    json_object,
    number,
    range,
    boolean,
    bbox,
    solid,
    sketch,
    path,
    nil,
    proc,
    method,
    class,
    module,
    assembly,
    font,
    random,
    workplane,
    vector,
    transform,
    /// Data, the class `Data.define` makes record classes under. No value is of this kind:
    /// a record is an instance of the class made.
    data,

    /// The kind of `val`; null for an instance of a script's class, or a value no script
    /// holds (an upvalue).
    pub fn of(val: value.Value) ?BuiltinClass {
        if (val.isNumber()) return .number;
        if (val.isBool()) return .boolean;
        if (val.isNil()) return .nil;
        return switch (val.asObj().obj_type) {
            .string => .string,
            .symbol => .symbol,
            .array => .array,
            .map => .map,
            .json_object => .json_object,
            .bbox => .bbox,
            .range => .range,
            .geometry => .solid,
            .cross_section => .sketch,
            .path => .path,
            .closure, .function => .proc,
            .bound_method, .native => .method,
            .class => .class,
            .module => .module,
            .assembly => .assembly,
            .workplane => .workplane,
            .font => .font,
            .random => .random,
            .vector => .vector,
            .transform => .transform,
            .instance, .upvalue => null,
        };
    }

    /// Its name in a script: the standard library names it so, and an error names a value's
    /// type so where it hasn't.
    pub fn scriptName(self: BuiltinClass) []const u8 {
        return switch (self) {
            .object => "Object",
            .exception => "Exception",
            .string => "String",
            .symbol => "Symbol",
            .array => "Array",
            .map => "Map",
            .json_object => "JsonObject",
            .number => "Number",
            .range => "Range",
            .boolean => "Boolean",
            .bbox => "BoundingBox",
            .solid => "Solid",
            .sketch => "Sketch",
            .path => "Path",
            .nil => "NilClass",
            .proc => "Proc",
            .method => "Method",
            .class => "Class",
            .module => "Module",
            .assembly => "Assembly",
            .font => "Font",
            .random => "Random",
            .workplane => "Workplane",
            .vector => "Vector",
            .transform => "Transform",
            .data => "Data",
        };
    }
};

pub const MethodLookupResult = struct {
    method: ?value.Value,
    is_private: bool,
};

pub const LookupTarget = enum {
    instance,
    class,
};

pub const InterpretResult = enum {
    ok,
    block_break,
    compile_error,
    runtime_error,
    execution_limit_exceeded,
};

const SwitchMatch = struct {
    matched: bool,
    jump_offset: usize,
};

/// The code a frame runs; null for a frame of no chunk.
pub fn chunkOf(frame: *const CallFrame) ?*const chunk.Chunk {
    return @ptrCast(@alignCast(frame.closure.function.chunk orelse return null));
}

pub const CallFrame = struct {
    closure: *value.ObjClosure,
    ip: usize,
    base_slot: usize,
    is_constructor: bool = false,

    /// Where in the source the instruction the frame last ran came from; null for a frame
    /// of no chunk.
    pub fn sourceOffset(self: *const CallFrame) ?u32 {
        const code = chunkOf(self) orelse return null;
        return code.getOffset(if (self.ip > 0) self.ip - 1 else 0);
    }
};

pub const RescueFrame = struct {
    handler_ip: usize,
    stack_top: usize,
    frame_count: usize,
    upvalue_ptr: ?*value.ObjUpvalue,
};

/// A block's `break` between the block and the call it leaves.
pub const PendingBreak = struct {
    /// What the call hands back.
    value: value.Value,
    /// The frame of the method the block was given to; null when a native got the block
    /// (`xs.each { break }`), which then takes the value (takeBlockBreak).
    target: ?usize,
};

/// Pending exception transfer across a native (Zig) boundary.
///
/// executeThrow pops frames down to the rescuing frame immediately, but every
/// native between the raise and the handler still has to return error.Unwind,
/// and its defers (HandleScope etc.) can rewrite stack_top on the way out. Each
/// boundary re-applies `stack_top` + `err_val`; the boundary whose caller frame
/// owns the handler (`frame_count`) consumes the entry. At most one entry is live:
/// no bytecode runs while an unwind propagates, so a new throw supersedes any
/// entry left behind by a handler reached without crossing a native.
pub const UnwindFrame = struct {
    err_val: value.Value,
    stack_top: usize,
    frame_count: usize = 0,
};

pub const VM = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    stack: []value.Value,
    stack_top: usize,
    frames: std.ArrayList(CallFrame),

    /// What scripts read and write files through (`import`, `import_json`, `export_stl`):
    /// `Vfs.none` until the host gives one (the CLI the disk, the LSP a read-only sandbox,
    /// the browser memory), so no host reaches the disk by forgetting to set it.
    vfs: Vfs = .none,
    gc: memory.GC,
    line_index: ?*const LineIndex = null, // Injected by CLI for debugging
    profiler: ?*profiler_mod.Profiler = null, // First-class tracing profiler
    /// Opens the interactive debugger when a script calls `debugger()`, and where a debug run
    /// stops (`debugging`). Null (the default)
    /// where no one is at a terminal to answer it, such as the LSP, whose stdin and stdout
    /// carry the protocol: there `debugger()` does nothing.
    debugger_handler: ?*const fn (vm: *VM) void = null,
    /// Under `kupcad test --filter`, the text a test block's name must contain to run; every
    /// test runs without one (stdlib/diagnostics.zig).
    test_filter: ?[]const u8 = null,
    /// Under `kupcad test --fail-fast`: once a test has failed, the ones after it don't run,
    /// reported as skipped (stdlib/diagnostics.zig).
    test_fail_fast: bool = false,
    /// Where the evaluator tells it is evaluating geometry, for a host that shows the run's
    /// progress (the CLI's progress line); no one by default. Kept apart from `host`, which
    /// each module's run sets again.
    progress: Progress = .none,

    globals: std.StringHashMapUnmanaged(value.Value),
    /// The generation of the global tables' layout (`globals`, `shadowed_builtins`, the
    /// module namespaces): a new one whenever a name is added or removed, which can move
    /// every slot, so each site's GlobalCache knows when to look its name up again.
    /// Assigning an existing name keeps it: that is the loop, and it stays a slot write.
    global_generation: usize = 0,
    // Owned copies of the global names defined by bytecode (see defineGlobal); keys
    // registered by the host are static literals and are not in here.
    owned_global_keys: std.ArrayList([]const u8) = .empty,
    // Names the main script itself defined in `globals` (keys borrowed from `globals`).
    // Everything else in `globals` was registered by the host (builtins, natives), and
    // only those are visible to imported modules.
    script_defined_globals: std.StringHashMapUnmanaged(void) = .empty,
    /// Those the script's code compiled so far assigns, and where in its text each first is,
    /// for what is compiled after it: a name once assigned is a variable, whatever it holds
    /// and whether that code has run. Keys owned.
    assigned_globals: std.StringHashMapUnmanaged(u32) = .empty,
    /// Paths of the imports in progress, each keyed by its importer's constant, which
    /// outlives the import (see op_import).
    loading_modules: std.StringHashMapUnmanaged(void) = .empty,
    // Builtin values the main script shadowed (e.g. `cube = 5`), so modules still see
    // the original builtin rather than the main script's variable.
    shadowed_builtins: std.StringHashMapUnmanaged(value.Value) = .empty,
    // One top-level namespace per imported module (see value.Namespace).
    module_namespaces: std.ArrayList(*value.Namespace) = .empty,
    modules: std.StringHashMapUnmanaged(parameters.CachedModule),
    // By text, hashed from the process's seed: a script makes what Strings and Symbols it likes
    strings: hash_seed.TextMap(*value.ObjString),
    symbols: hash_seed.TextMap(*value.ObjSymbol),

    open_upvalues: ?*value.ObjUpvalue = null,
    rescue_frames: std.ArrayList(RescueFrame) = .empty,
    param_registry: parameters.ParamList = .{},
    param_lookup: std.AutoHashMapUnmanaged(value.Value, usize) = .empty,
    /// The registry index each declaration of this run set, in order (`declareParam`): an
    /// import caches those its run made, a parameter declared again among them.
    param_declarations: std.ArrayList(usize) = .empty,

    display_list: std.ArrayList(geom.GeometryHandle) = .empty,
    /// The files the run read as data (`import_json`, `import_stl`), by the paths they were
    /// read by, each once and owned: a host that rebuilds when a file changes (`kupcad
    /// watch`) watches these too. Cleared by resetRunOutput.
    files_read: std.StringHashMapUnmanaged(void) = .empty,

    host: Host = .{},
    dag_builder: dag.DAGBuilder,
    /// Every evaluated solid by its node's hash, until the GC finds no solid referring to
    /// the node (memory.zig). The evaluator reuses them; callers borrow them.
    dag_cache: std.AutoHashMapUnmanaged(u64, geom.GeometryHandle) = .empty,
    /// The same for sketches: one used by several solids (a profile extruded ten times) was
    /// evaluated again for each of them.
    cs_cache: std.AutoHashMapUnmanaged(u64, geom.CrossSectionHandle) = .empty,
    mute_errors: bool = false,
    /// The first error reported since the run started or the last exception was rescued,
    /// as printed to stderr (e.g. "ValueError: ..."): what failed the run. Kept even with
    /// `mute_errors`, so embedders (api, wasm) can show it. Owned by `allocator`.
    last_error: ?[]u8 = null,
    /// Where the script was when `last_error` was reported; null where it wasn't running.
    last_error_position: ?LinePosition = null,

    /// The class of each built-in kind of value and of the others the VM finds a value's
    /// class or a method in, registered by the standard library (stdlib/registry.zig).
    classes: std.EnumArray(BuiltinClass, ?*value.ObjClass) = .initFill(null),
    /// The class for each runtime error kind, registered by stdlib/exceptions.zig.
    error_classes: std.EnumArray(ErrorKind, ?*value.ObjClass) = .initFill(null),

    // DOD Memory Fields
    scratch_arena: std.heap.ArenaAllocator,
    /// The scratch arena's allocator was handed out (`scratch`) since a loop last looked at
    /// how much the arena holds: only then can it hold more, and recycleScratch looks again.
    scratch_asked: bool = true,
    /// How many runUntil calls are active (more than one while a native runs a block).
    run_depth: u32 = 0,
    /// The VM runs script after script (a session: the editor's worker, the REPL), so after
    /// each run it frees the geometry its shapes no longer use (tidyGeometryGraph). A VM that
    /// runs one script and goes skips it.
    runs_many_scripts: bool = false,
    /// The run is the editor's live preview (`CAD.preview?`), which its host sets: a
    /// script can lighten what it draws there, as OpenSCAD's `$preview` lets one.
    previewing: bool = false,
    static_true: ?*value.ObjString = null,
    static_false: ?*value.ObjString = null,
    static_nil: ?*value.ObjString = null,
    /// The names a class is made an instance by, interned once: `Klass.new` interned
    /// "initialize" again on every call.
    static_new: ?*value.ObjString = null,
    static_initialize: ?*value.ObjString = null,

    // --- Track stack state to prevent native FFI corruption ---
    unwind_stack: std.ArrayList(UnwindFrame) = .empty,
    // Bumped by every executeThrow so a native boundary can tell that the native
    // already raised (e.g. raiseError + `return error.RuntimeError`) and must
    // not raise a second "Native Execution Error" on top of it.
    throw_seq: u64 = 0,
    // frame_count of the rescuing frame for the latest throw, null if it was uncaught.
    last_throw_target: ?usize = null,
    /// Where the latest throw was raised (the running code's place then), for a test block
    /// to report a failure's line once its rescue has popped the frames.
    last_throw_place: ?LinePosition = null,
    /// A block's `break` on its way out (see carryBreak). It travels here, not on the
    /// stack, so the natives it passes through find the stack as they left it.
    pending_break: ?PendingBreak = null,

    /// Features already warned about (warnUnsupported) this run: a material on every part
    /// formats its warning once (the report would keep it once anyway).
    warned_features: std.EnumSet(kernel.Feature) = .empty,
    /// What the run warned of, and the parameter whose value stopped it (vm/run_report.zig).
    report: RunReport = .{},
    /// The settings in force, as ids into dag_builder's settings table: CAD.with_config
    /// pushes, CAD.config changes the top; never empty. Read with `config`, change only with
    /// setConfig / pushConfig / popConfig, which keep the DAG builder's settings in step.
    config_stack: std.ArrayList(dag.SettingsId) = .empty,
    /// The settings each run, and each module it imports, starts with: the defaults, or
    /// those a host gives (`setRunEngine`).
    run_settings: dag.SettingsId = dag.DEFAULT_SETTINGS,

    // safety for infinite loops
    instruction_count: usize,
    /// The instruction budget, the deadline and zealous GC, behind one flag.
    hooks: InstructionHooks,
    import_depth: u8 = 0,
    // max call stack
    max_call_frames: usize = 100_000,
    /// Off in a host that runs only the language (the runtime fuzzer): a shape that has to
    /// be evaluated (measured, exported) is a GeometryError the script can rescue, and no
    /// time goes to the kernel, which is C++ the fuzzer can't see into.
    evaluates_geometry: bool = true,

    /// What the run is asked to do, by its host from another thread or by the VM itself; read
    /// once a turn of a loop and once a call.
    attention: Attention = .{},
    /// Where `s[i]` last read a string whose characters aren't a byte each, so the next
    /// character is a step away (ObjString.Cursor). Dropped at each collection.
    string_cursor: value.ObjString.Cursor = .{},
    /// What stops the run's kernel operations from beside them, and the watch that asks it
    /// to, past the time limit or on a cancel (enterKernel).
    interrupt: kernel_interrupt.Interrupt = .{},
    run_watch: RunWatch = .{},

    /// Bumped whenever a method table changes (op_method, op_class_method, op_mixin,
    /// op_inherit): an inline cache from an earlier epoch is stale (chunk.InlineCache).
    method_epoch: u32 = 0,

    /// What each cached result's mesh or body takes (kernel.byteSize), by its node's hash,
    /// as it was when cached, and their sum: the kernel's memory this VM holds, which counts
    /// against the script's memory limit with its heap (geometryBytes). A Manifold solid
    /// moved is counted as its operand's mesh (dag_evaluator's cacheResult). Declared last,
    /// with `raise_floor`: fields put among the others moved the ones the run loop reads
    /// (bench-language ran up to 11% slower).
    cached_sizes: std.AutoHashMapUnmanaged(u64, usize) = .empty,
    cached_bytes: usize = 0,
    /// What the geometry graph's concrete leaves' meshes take (an imported or decomposed
    /// shape, which the graph owns), kept here and taken again when they change
    /// (recountLeaves).
    leaf_bytes: usize = 0,
    /// The heap's size when an OutOfMemoryError's raise began: where the geometry alone is
    /// past the limit the heap's cap is below the heap already, and the reserve the error is
    /// built in is counted from here (GC.memoryCap).
    raise_floor: usize = 0,
    /// The cached results a session's last pass left that this pass hasn't used yet
    /// (carryResults): no collection evicts them, though no shape of this pass is theirs
    /// yet. A session forgets its script's variables before running it again, so the
    /// results of the model before the edit belonged to nothing until the run had made its
    /// shapes again, and a collection in between threw away what the edit hadn't touched.
    carried_results: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// How many results the evaluator has built, a cache's hit not being one: what an edit
    /// cost a session, for its tests.
    results_built: usize = 0,
    /// The debug run this VM is in, whose files are compiled with stops; null in any other.
    debugging: ?*Debugging = null,
    /// A stop is taken where the frames are no deeper than this: 0 for no step (a run has a
    /// frame), the most for a step into a call, the frames there are for a step over one, one
    /// less for a step out (Debugging.goOn).
    stop_within: usize = 0,
    /// Whether what runs is evaluated at a pause (debug/evaluation.zig), which stops nowhere.
    evaluating: bool = false,

    const STACK_GROW_FACTOR: usize = 2;
    pub const MAX_IMPORT_DEPTH: u8 = 64;
    /// How deep runs may nest. A block a built-in calls (`map`) and a raised class's
    /// `initialize` run inside that call, on the native stack, so a recursion through them
    /// crashed the process (or trapped the wasm instance) long before the frame limit. A
    /// test (vm_runtime_test) keeps this many levels within NESTED_RUN_STACK_BUDGET.
    pub const MAX_NESTED_RUNS: u32 = 200;
    pub const MAX_STACK_STRING_LEN: usize = 1024;

    pub fn init(allocator: std.mem.Allocator, io: std.Io) !VM {
        // Before the first table of keys a script chooses is filled
        hash_seed.ensure(io);
        // Each allocation is released if a later one fails, until the VM owns them all (a VM
        // that ran out of memory while starting leaked everything it had allocated so far).
        var vm = vm: {
            var config_stack = std.ArrayList(dag.SettingsId).empty;
            errdefer config_stack.deinit(allocator);
            try config_stack.append(allocator, dag.DEFAULT_SETTINGS);

            // Pre-allocate a massive 64K stack (512KB of contiguous memory)
            const initial_stack = try allocator.alloc(value.Value, 65536);
            errdefer allocator.free(initial_stack);

            // Pre-allocate 4,096 frames (~128KB of contiguous memory)
            var frames = std.ArrayList(CallFrame).empty;
            errdefer frames.deinit(allocator);
            try frames.ensureTotalCapacity(allocator, 4096);

            // Pre-allocate rescue frames
            var rescue_frames = std.ArrayList(RescueFrame).empty;
            errdefer rescue_frames.deinit(allocator);
            try rescue_frames.ensureTotalCapacity(allocator, 256);

            break :vm VM{
                .allocator = allocator,
                .io = io,
                .stack = initial_stack,
                .stack_top = 0,
                .frames = frames,
                .gc = memory.GC.init(allocator),
                .globals = .empty,
                .global_generation = next_global_generation.fetchAdd(1, .monotonic),
                .modules = .empty,
                .strings = .empty,
                .symbols = .empty,
                .open_upvalues = null,
                .profiler = null,
                .config_stack = config_stack,
                .line_index = null,
                .rescue_frames = rescue_frames,
                .param_registry = .{},
                .param_lookup = .empty,
                .param_declarations = .empty,
                .host = .{},
                .display_list = .empty,
                .dag_builder = dag.DAGBuilder.init(allocator),
                .dag_cache = .empty,
                .mute_errors = builtin.is_test,
                .scratch_arena = std.heap.ArenaAllocator.init(allocator),
                .static_true = null,
                .static_false = null,
                .static_nil = null,
                .unwind_stack = .empty,
                .instruction_count = 0,
                .hooks = hooks: {
                    var hooks: InstructionHooks = .{};
                    hooks.setLimit(limits.DEFAULT_INSTRUCTION_LIMIT);
                    break :hooks hooks;
                },
                .import_depth = 0,
            };
        };

        // From here the VM owns everything above, and deinit releases it.
        errdefer vm.deinit();

        // preallocate true, false and nil strings
        vm.static_true = (try vm.allocateString("true")).asString();
        vm.static_false = (try vm.allocateString("false")).asString();
        vm.static_nil = (try vm.allocateString("nil")).asString();
        vm.static_new = (try vm.allocateString("new")).asString();
        vm.static_initialize = (try vm.allocateString("initialize")).asString();

        return vm;
    }

    pub fn deinit(self: *VM) void {
        self.run_watch.deinit(self.io);
        self.interrupt.deinit();
        self.resetStack();
        self.clearLastError();
        // Before what it clears is torn down (the parameters' list among it)
        self.resetRunOutput();

        self.gc.collectGarbage(self, true);
        // --- GC Teardown Memory Assert ---
        if (builtin.is_test) {
            std.debug.assert(self.gc.bytes_allocated == 0);
        }

        self.dag_builder.deinit();

        self.clearDagCache();
        self.dag_cache.deinit(self.allocator);
        self.cs_cache.deinit(self.allocator);
        self.cached_sizes.deinit(self.allocator);
        self.carried_results.deinit(self.allocator);

        self.allocator.free(self.stack);
        self.globals.deinit(self.allocator);
        self.script_defined_globals.deinit(self.allocator);
        owned_keys.deinit(&self.assigned_globals, self.allocator, .borrowed);
        self.loading_modules.deinit(self.allocator);
        self.shadowed_builtins.deinit(self.allocator);
        for (self.module_namespaces.items) |ns| {
            ns.deinit(self.allocator);
            self.allocator.destroy(ns);
        }
        self.module_namespaces.deinit(self.allocator);
        for (self.owned_global_keys.items) |key| self.allocator.free(key);
        self.owned_global_keys.deinit(self.allocator);
        owned_keys.deinit(&self.modules, self.allocator, .owned);
        self.strings.deinit(self.allocator);
        self.symbols.deinit(self.allocator);
        self.frames.deinit(self.allocator);
        self.rescue_frames.deinit(self.allocator);
        self.param_registry.deinit(self.allocator);
        self.param_lookup.deinit(self.allocator);
        self.param_declarations.deinit(self.allocator);
        self.config_stack.deinit(self.allocator);
        self.unwind_stack.deinit(self.allocator);
        self.report.deinit(self.allocator);
        self.display_list.deinit(self.allocator);
        self.files_read.deinit(self.allocator);
        self.scratch_arena.deinit();
        self.gc.deinit();
    }

    // --- Dynamic Stack Operations ---
    /// Pushes onto room reserved beforehand: every frame reserves its compiled stack depth
    /// and every native call NATIVE_STACK_RESERVE (reserveFrame, runNative), where
    /// running out of memory is an error. A native needing more slots reserves them with
    /// ensureStackCapacity first. Growing here is the fallback for a reservation that
    /// fell short, a bug.
    pub fn push(self: *VM, val: value.Value) void {
        if (self.stack_top >= self.stack.len) {
            self.ensureStackCapacity(self.stack_top + 1) catch @panic("VM stack reservation exceeded and the stack could not grow");
        }
        self.stack.ptr[self.stack_top] = val;
        self.stack_top += 1;
    }

    pub fn pop(self: *VM) value.Value {
        std.debug.assert(self.stack_top > 0);
        self.stack_top -= 1;
        return self.stack[self.stack_top];
    }

    pub fn getLocal(self: *VM, frame: *const CallFrame, slot_index: usize) value.Value {
        const absolute_slot = frame.base_slot + slot_index;
        std.debug.assert(absolute_slot < self.stack_top);
        return self.stack[absolute_slot];
    }

    pub fn setLocal(self: *VM, frame: *const CallFrame, slot_index: usize, val: value.Value) void {
        const absolute_slot = frame.base_slot + slot_index;
        std.debug.assert(absolute_slot < self.stack_top);
        self.stack[absolute_slot] = val;
    }

    pub fn mapSet(self: *VM, map: *value.ObjMap, key: value.Value, val: value.Value) !void {
        try map.table.put(self.gc.trackingAllocator(), key, val);
    }

    pub fn ensureStackCapacity(self: *VM, required_capacity: usize) !void {
        if (required_capacity <= self.stack.len) return;

        var new_capacity = self.stack.len;
        while (new_capacity < required_capacity) {
            new_capacity *= STACK_GROW_FACTOR;
        }

        const old_ptr = self.stack.ptr;
        self.stack = try self.allocator.realloc(self.stack, new_capacity);

        // If the allocator moved the stack to a new memory address,
        // we MUST patch all open upvalues, or they will point to freed memory
        if (self.stack.ptr != old_ptr) {
            var upvalue = self.open_upvalues;
            while (upvalue) |u| {
                // Calculate the byte offset from the old pointer and apply it to the new pointer
                const offset = @intFromPtr(u.location) - @intFromPtr(old_ptr);
                u.location = @as(*value.Value, @ptrFromInt(@intFromPtr(self.stack.ptr) + offset));
                upvalue = u.next;
            }
        }
    }

    // --- Execution Core ---
    pub fn interpret(self: *VM, execution_chunk: *chunk.Chunk) InterpretResult {
        self.instruction_count = 0; // Reset gas on fresh run
        self.clearUnwindState();
        self.clearLastError();
        // A run stopped on its way (cancelled, out of instructions) left what it was in:
        // the handlers it was under, which point into its chunk and would catch this run's
        // errors; the upvalues still open on its stack, which close over what they hold;
        // a break on its way
        if (self.open_upvalues != null) self.closeUpvalues(&self.stack[0]);
        self.rescue_frames.clearRetainingCapacity();
        self.pending_break = null;
        self.frames.clearRetainingCapacity();
        // Start small (64 initial frames) and let it grow dynamically
        self.frames.ensureTotalCapacity(self.allocator, 64) catch |err| return self.allocationFailed(err);
        self.stack_top = 0;

        // The dispatch loop indexes constants/caches and follows jumps unchecked
        // for speed, so malformed bytecode must be rejected once, up front.
        if (!self.verifyBytecode(execution_chunk)) return .compile_error;

        const func = self.gc.allocateFunction(self) catch |err| return self.allocationFailed(err);
        func.chunk = execution_chunk;
        func.owns_chunk = false;
        func.upvalue_count = 0;
        func.local_count = execution_chunk.local_count;
        const res = self.runScript(func, execution_chunk);
        // The chunk is the caller's, and may go as soon as this returns, while the script
        // closure lives on: every top-level `def` and lambda holds it as its `self`
        // (home_self), so one kept in a global (a module's export, in a session) led the
        // next collection into a freed chunk. Detached before anything here allocates: a
        // collection may sweep the function once nothing roots it.
        func.chunk = null;
        self.clearUnwindState();
        self.tidyGeometryGraph();
        // What the next script grows of the geometry graph counts against its memory limit,
        // what this one left (until a compaction) doesn't
        self.gc.graph_baseline = self.dag_builder.tableBytes();
        return res;
    }

    /// Runs `func`, the function of the script `execution_chunk`, from its first instruction.
    fn runScript(self: *VM, func: *value.ObjFunction, execution_chunk: *chunk.Chunk) InterpretResult {
        // Protect func from GC during allocateClosure
        self.push(value.Value.initObj(&func.obj));
        const closure = self.gc.allocateClosure(self, func) catch |err| return self.allocationFailed(err);

        // Swap func for closure on stack
        _ = self.pop();
        self.push(value.Value.initObj(&closure.obj));

        // The script closure now roots the chunk's constants for the whole run, so
        // the compile-time registration (see chunk.ChunkRegistry) can be dropped;
        // afterwards the constants are collectable like any other unreferenced value.
        if (execution_chunk.registry) |r| r.untrack(execution_chunk);

        // Pad the top-level script frame for its local variables (slot 0 holds the closure)
        const locals_to_pad = if (func.local_count > 1) func.local_count - 1 else 0;
        self.reserveFrame(func, locals_to_pad) catch |err| return self.allocationFailed(err);
        for (0..locals_to_pad) |_| self.push(value.Value.initNil());

        self.frames.appendAssumeCapacity(.{
            .closure = closure,
            .ip = 0,
            .base_slot = 0, // base_slot 0 is where our closure sits on the stack
        });

        // --- PROFILER: Top-Level Script ---
        if (self.profiler) |p| p.enterFrame("script") catch |err| {
            log.err("Profiler error: {}", .{err});
        };

        return self.run();
    }

    /// After an outermost run, when no native holds node indices of its own: releases the
    /// meshes of concrete leaves (simplify, decompose) no live shape is made from, and
    /// compacts the graph once it has doubled since the last time. The meshes stayed until
    /// the VM went, a mesh per run in the editor's long-lived worker, and so did every node.
    fn tidyGeometryGraph(self: *VM) void {
        if (!self.runs_many_scripts or self.run_depth != 0) return;
        if (self.dag_builder.held_leaves == 0 and !self.dag_builder.wantsCompaction()) return;
        // The shapes still live, and nothing else
        self.gc.collectGarbage(self, false);
        var roots: std.ArrayList(dag.DAGNodeIndex) = .empty;
        defer roots.deinit(self.allocator);
        // Without room to work it out, the next run tries again.
        roots.ensureTotalCapacity(self.allocator, self.gc.geometries.items.len + self.gc.cross_sections.items.len) catch return;
        for (self.gc.geometries.items) |g| {
            if (g.dag_idx != dag.CONCRETE_NODE_SENTINEL) roots.appendAssumeCapacity(g.dag_idx);
        }
        for (self.gc.cross_sections.items) |cs| roots.appendAssumeCapacity(cs.dag_idx);
        var live = self.dag_builder.liveNodes(self.allocator, roots.items) catch return;
        defer live.deinit(self.allocator);
        self.dag_builder.releaseUnreachableLeaves(&live);
        defer self.recountLeaves();
        if (self.dag_builder.wantsCompaction()) {
            // Copying a graph that is mostly live frees little: wait until it doubles again.
            if (2 * live.count() <= self.dag_builder.nodes.items.len) self.compactGeometryGraph(&live) else self.dag_builder.postponeCompaction();
        }
    }

    /// Compacts the graph to its `live` nodes and moves every shape to its node's new index.
    fn compactGeometryGraph(self: *VM, live: *const std.bit_set.Dynamic) void {
        // Without room to compact, the next run tries again.
        const renumbered = self.dag_builder.compact(live) catch return;
        defer self.dag_builder.gpa.free(renumbered);
        for (self.gc.geometries.items) |g| {
            if (g.dag_idx != dag.CONCRETE_NODE_SENTINEL) g.dag_idx = renumbered[g.dag_idx];
        }
        for (self.gc.cross_sections.items) |cs| cs.dag_idx = renumbered[cs.dag_idx];
    }

    pub fn run(self: *VM) InterpretResult {
        return self.runUntil(0);
    }

    /// op_add_local, op_subtract_local and op_multiply_local (`x += n` and the others on a
    /// local and a number constant) when the local is a Number and the result finite: the
    /// local stepped in place and the result pushed, true. False leaves the instruction
    /// unread for executeStepLocal.
    fn numberStepLocal(self: *VM, op: chunk.OpCode, frame: *CallFrame, code: []const u8, ip: *usize, constants: []const value.Value, base: usize, stack: *[]value.Value, top: *usize) callconv(RELEASE_INLINE) bool {
        const slot = base + code[ip.*];
        std.debug.assert(slot < top.*);
        const current = stack.*[slot];
        if (!current.isNumber()) return false;
        const operand = constants[code[ip.* + 1]].asNumber();
        const n = switch (op) {
            .op_add_local => current.asNumber() + operand,
            .op_subtract_local => current.asNumber() - operand,
            else => current.asNumber() * operand,
        };
        if (!std.math.isFinite(n)) return false;
        ip.* += 2;
        frame.ip = ip.*;
        const result = value.Value.initNumber(n);
        stack.*[slot] = result;
        self.pushAt(stack, top, result);
        return true;
    }

    /// The same instructions on any other value (a String, a Vector) or an overflow:
    /// through the operator's own instruction, then the store, unless it raised (a rescue
    /// has moved the run to its handler). Out of runLoop, whose frame every nested run
    /// takes (the Debug build keeps a slot for each arm's locals).
    fn executeStepLocal(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, op: chunk.OpCode) InterpretResult {
        const slot = exec_chunk.code.items[frame.ip];
        const operand = exec_chunk.constants.items[exec_chunk.code.items[frame.ip + 1]];
        frame.ip += 2;
        self.push(self.getLocal(frame, slot));
        self.push(operand);
        const throws = self.throw_seq;
        const res = switch (op) {
            .op_add_local => self.executeBinaryArithmetic(.op_add),
            .op_subtract_local => self.executeBinaryArithmetic(.op_subtract),
            else => self.executeNumericBinary(.op_multiply),
        };
        if (res == .ok and self.throw_seq == throws) self.setLocal(frame, slot, self.stack[self.stack_top - 1]);
        return res;
    }

    /// The instruction at the frame's ip, which it moves past: runLoop's next, fetched in
    /// a `continue :dispatch`.
    fn nextOp(frame: *CallFrame, code: []const u8, ip: *usize) callconv(RELEASE_INLINE) chunk.OpCode {
        const instruction = code[ip.*];
        ip.* += 1;
        frame.ip = ip.*;
        return @fromBackingInt(instruction);
    }

    /// `op` (+, -, * or a comparison) on the two Numbers on top, when both are Numbers and
    /// a sum, difference or product is finite: true when done. False leaves them for
    /// executeBinaryArithmetic or executeNumericBinary, which take every other case (a
    /// String's `+`, a shape's `-`) and raise the overflow.
    fn numberStep(self: *VM, op: chunk.OpCode, stack: []value.Value, top: *usize) callconv(RELEASE_INLINE) bool {
        const a = stack[top.* - 2];
        const b = stack[top.* - 1];
        if (!a.isNumber() or !b.isNumber()) return false;
        const x = a.asNumber();
        const y = b.asNumber();
        const result: value.Value = switch (op) {
            .op_less => value.Value.initBool(x < y),
            .op_greater => value.Value.initBool(x > y),
            .op_less_equal => value.Value.initBool(x <= y),
            .op_greater_equal => value.Value.initBool(x >= y),
            .op_add, .op_subtract, .op_multiply => number: {
                const n = switch (op) {
                    .op_add => x + y,
                    .op_subtract => x - y,
                    else => x * y,
                };
                if (!std.math.isFinite(n)) return false;
                break :number value.Value.initNumber(n);
            },
            else => unreachable,
        };
        top.* -= 1;
        self.stack_top = top.*;
        stack[top.* - 1] = result;
        return true;
    }

    /// `push` for runLoop's arms that keep the stack's top in a local: stored to the VM,
    /// never loaded back.
    fn pushAt(self: *VM, stack: *[]value.Value, top: *usize, val: value.Value) callconv(RELEASE_INLINE) void {
        if (top.* >= stack.len) {
            @branchHint(.cold);
            self.push(val);
            stack.* = self.stack;
            top.* = self.stack_top;
            return;
        }
        stack.*[top.*] = val;
        top.* += 1;
        self.stack_top = top.*;
    }

    fn popAt(self: *VM, stack: []value.Value, top: *usize) callconv(RELEASE_INLINE) value.Value {
        top.* -= 1;
        self.stack_top = top.*;
        return stack[top.*];
    }

    /// The instruction hooks that are on (see InstructionHooks): the budget, the deadline
    /// and zealous GC. A result ends the run.
    fn beforeInstruction(self: *VM) ?InterpretResult {
        if (self.hooks.countsInstructions()) self.instruction_count += 1;
        if (self.hooks.limit > 0 and self.instruction_count > self.hooks.limit and !self.nextIsStop()) {
            self.reachNext();
            self.runtimeError("Execution limit: the run took more than {d} instructions, the budget where this host runs scripts; a loop that never ends, or a model too heavy for it.", .{self.hooks.limit});
            return .execution_limit_exceeded;
        }
        if (self.instruction_count % TIME_CHECK_INTERVAL == 0 and self.pastDeadline()) {
            self.reachNext();
            self.runtimeError(TIME_LIMIT_MESSAGE, .{self.hooks.time_limit_ms});
            return .execution_limit_exceeded;
        }
        // A full collection before the instruction: a value a native forgot to root is
        // swept now, and the next instruction to use it fails.
        if (self.hooks.zealous_gc) self.gc.collectGarbage(self, false);
        return null;
    }

    /// Whether the next instruction is a debug run's stop, which takes its own count back: a
    /// budget ends the run at the statement after it, as it does any other run.
    fn nextIsStop(self: *const VM) bool {
        const frame = &self.frames.items[self.frames.items.len - 1];
        return chunkOf(frame).?.code.items[frame.ip] == @backingInt(chunk.OpCode.op_stop);
    }

    /// The run ends before its next instruction: an error is placed there. After a jump back,
    /// the instruction behind it in the code is no part of the loop (a loop without end was
    /// told at the line above it).
    fn reachNext(self: *VM) void {
        self.frames.items[self.frames.items.len - 1].ip += 1;
    }

    /// A stop of a debug run's code (op_stop): taken if it has a breakpoint, or if a step or a
    /// pause ends at it. Out of the run loop, and back through its checks as a call is: an
    /// arm that went straight on to the next instruction made the compiler emit the loop's
    /// other arms differently, and a normal run took 4-5% more machine instructions.
    noinline fn passStop(self: *VM, frame: *CallFrame, exec_chunk: *const chunk.Chunk) void {
        const index = chunk.readU32(exec_chunk.code.items, frame.ip);
        frame.ip += chunk.STOP_OPERAND_SIZE;
        // No instruction of the script's: a budget and a deadline count a debug run as any other
        if (self.hooks.countsInstructions()) self.instruction_count -= 1;
        const stop = &exec_chunk.debug.?.table.stops.items[index];
        if (stop.breakpoint.load(.monotonic) != 0 or self.frames.items.len <= self.stop_within) {
            @branchHint(.unlikely);
            self.takeStop(exec_chunk, stop);
        }
    }

    fn takeStop(self: *VM, exec_chunk: *const chunk.Chunk, stop: *const Stop) void {
        if (self.evaluating) return;
        const debugging = self.debugging orelse return;
        debugging.atStop(self, exec_chunk, stop);
    }

    /// Does what the run was asked (Attention); whether it is to end.
    fn attend(self: *VM) bool {
        // Asked of an evaluation already over
        if (!self.evaluating) _ = self.attention.clearEvaluation();
        if (self.attention.ending()) return true;
        if (self.attention.takePause() and !self.evaluating) if (self.debugging) |debugging| debugging.pauseNext(self);
        return false;
    }

    /// How far runLoop may go on from one instruction to the next (`continue :dispatch`)
    /// before it comes back to its checks: without end with no hook on, not at all with a
    /// hook that acts before every instruction (zealous GC), and with a budget or
    /// a deadline up to the instruction that would pass the budget or that looks at the
    /// clock, each one counted as beforeInstruction counts it.
    const Onward = struct {
        /// No hook is on: nothing to count.
        free: bool,
        /// The instructions counted so far, and the count at which the checks are due.
        count: usize,
        due: usize,

        fn of(vm: *const VM) Onward {
            const hooks = &vm.hooks;
            const count = vm.instruction_count;
            if (!hooks.active) return .{ .free = true, .count = count, .due = count };
            if (hooks.zealous_gc) return .{ .free = false, .count = count, .due = count };
            var left: usize = std.math.maxInt(usize) - count;
            if (hooks.limit > 0) left = hooks.limit -| count;
            if (hooks.deadline != null) left = @min(left, TIME_CHECK_INTERVAL - 1 - count % TIME_CHECK_INTERVAL);
            return .{ .free = false, .count = count, .due = count + left };
        }

        /// Whether the next instruction may be taken straight away; it is counted if so.
        fn take(self: *Onward, vm: *VM) callconv(RELEASE_INLINE) bool {
            if (self.free) return true;
            if (self.count == self.due) return false;
            self.count += 1;
            vm.instruction_count = self.count;
            return true;
        }
    };

    /// Runs until the frames are back to `target_depth`, or the run ends.
    pub fn runUntil(self: *VM, target_depth: usize) InterpretResult {
        // A run nested in a native's call (a block it calls through callClosureSync, an
        // import) has a scratch arena of its own: the native's is set aside as it is, the
        // native may still be using it, and the run's goes as the run ends, even after an
        // unwind. The outermost run's is recycled as it ends; each run's, as its loops go
        // round (recycleScratch).
        self.run_depth += 1;
        const outer_scratch: ?std.heap.ArenaAllocator = if (self.run_depth > 1) self.scratch_arena else null;
        if (outer_scratch != null) self.scratch_arena = .init(self.allocator);
        defer {
            self.run_depth -= 1;
            if (outer_scratch) |outer| {
                self.scratch_arena.deinit();
                self.scratch_arena = outer;
                // The native that made this run may have filled its arena since it asked
                self.scratch_asked = true;
            } else _ = self.scratch_arena.reset(.retain_capacity);
        }

        while (true) {
            if (self.runLoop(target_depth)) |result| return result;
            if (self.attend()) return .runtime_error;
        }
    }

    /// The dispatch loop, until the frames are back to `target_depth` or the run ends; null as
    /// something is asked of the run (Attention), which runUntil sees to. Done in here, the
    /// call made the compiler keep less of the loop in registers, and every run took 3% more
    /// machine instructions.
    fn runLoop(self: *VM, target_depth: usize) align(RUN_LOOP_ALIGN) ?InterpretResult {
        while (self.frames.items.len > target_depth) {
            if (self.attention.asked()) return null;

            const frame = &self.frames.items[self.frames.items.len - 1];
            const exec_chunk: *chunk.Chunk = @ptrCast(@alignCast(frame.closure.function.chunk.?));

            if (self.hooks.active) {
                @branchHint(.unlikely); // off unless a host or a test turns a hook on
                if (self.beforeInstruction()) |stop| return stop;
            }

            // Prevent runaway instruction pointer
            std.debug.assert(frame.ip < exec_chunk.code.items.len);

            // The frame's ip in a local, for the arms that go on with `continue :dispatch`:
            // they read through it and store it to the frame, never loading it back
            var ip = frame.ip;
            // The stack's top likewise
            var top = self.stack_top;
            var stack = self.stack;
            const code = exec_chunk.code.items;
            // The chunk's constants and the frame's first slot, which no instruction moves
            const constants = exec_chunk.constants.items;
            const base = frame.base_slot;
            const instruction = code[ip];
            ip += 1;
            frame.ip = ip;

            // A var: a `continue :dispatch` sets it to the next instruction, which the arms read
            var op: chunk.OpCode = @fromBackingInt(instruction);

            // An instruction that can't fail, call or leave the frame goes on to the next one
            // straight away (`continue :dispatch`), past the checks above, as far as the
            // hooks allow (Onward): the frame and chunk are the same, and op_loop, a call and
            // a return come back through them, so the attention word is still read once a
            // loop iteration and a call.
            var onward: Onward = .of(self);

            // The short, frequent instructions are written out here; the others are
            // `execute*` functions, whose .ok means the run goes on (an error they raised was
            // rescued, and the loop resumes at its handler) and anything else ends it.
            dispatch: switch (op) {
                .op_nil => {
                    self.pushAt(&stack, &top, value.Value.initNil());
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_true => {
                    self.pushAt(&stack, &top, value.Value.initBool(true));
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_false => {
                    self.pushAt(&stack, &top, value.Value.initBool(false));
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_pop => {
                    _ = self.popAt(stack, &top);
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_constant => {
                    const const_idx = code[ip];
                    ip += 1;
                    frame.ip = ip;
                    self.pushAt(&stack, &top, constants[const_idx]);
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_constant_wide => {
                    self.push(exec_chunk.constants.items[self.readOperand(exec_chunk, frame, true)]);
                },
                .op_get_local => {
                    const slot = code[ip];
                    ip += 1;
                    frame.ip = ip;
                    std.debug.assert(base + slot < top);
                    self.pushAt(&stack, &top, stack[base + slot]);
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_get_local_wide => {
                    self.push(self.getLocal(frame, self.readOperand(exec_chunk, frame, true)));
                },
                .op_set_local => {
                    const slot = code[ip];
                    ip += 1;
                    frame.ip = ip;
                    std.debug.assert(base + slot < top);
                    stack[base + slot] = stack[top - 1];
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_set_local_wide => {
                    self.setLocal(frame, self.readOperand(exec_chunk, frame, true), self.stack[self.stack_top - 1]);
                },
                .op_add_local, .op_subtract_local, .op_multiply_local => {
                    if (self.numberStepLocal(op, frame, code, &ip, constants, base, &stack, &top)) {
                        if (onward.take(self)) {
                            op = nextOp(frame, code, &ip);
                            continue :dispatch op;
                        }
                    } else if (ended(self.executeStepLocal(frame, exec_chunk, op))) |res| return res;
                },
                .op_add, .op_subtract => {
                    if (self.numberStep(op, stack, &top)) {
                        if (onward.take(self)) {
                            op = nextOp(frame, code, &ip);
                            continue :dispatch op;
                        }
                    } else if (ended(self.executeBinaryArithmetic(op))) |res| return res;
                },
                .op_bitwise_and, .op_bitwise_or, .op_bitwise_xor, .op_shift_left, .op_shift_right => if (ended(self.executeBinaryArithmetic(op))) |res| return res,
                .op_multiply, .op_less, .op_greater, .op_less_equal, .op_greater_equal => {
                    if (self.numberStep(op, stack, &top)) {
                        if (onward.take(self)) {
                            op = nextOp(frame, code, &ip);
                            continue :dispatch op;
                        }
                    } else if (ended(self.executeNumericBinary(op))) |res| return res;
                },
                .op_divide, .op_modulo, .op_exponent => if (ended(self.executeNumericBinary(op))) |res| return res,
                .op_negate, .op_positive, .op_bitwise_not => if (ended(self.executeUnary(op))) |res| return res,
                .op_not => {
                    stack[top - 1] = value.Value.initBool(stack[top - 1].isFalsey());
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_equal => {
                    const b = self.popAt(stack, &top);
                    stack[top - 1] = value.Value.initBool(self.valuesEqual(stack[top - 1], b));
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_case_equal => {
                    const case_val = self.pop();
                    const test_val = self.pop();
                    self.push(value.Value.initBool(self.valuesCaseEqual(case_val, test_val)));
                },
                .op_cmp => if (ended(self.executeCompare())) |res| return res,
                .op_get_global, .op_get_global_wide => {
                    // A warm cache needs no name: the slot is read and the run goes on
                    const cached_at = ip + @as(usize, if (op == .op_get_global_wide) 2 else 1);
                    const warm = &exec_chunk.global_caches.items[chunk.readU16(code, cached_at)];
                    if (warm.generation == self.global_generation) {
                        ip = cached_at + 2;
                        frame.ip = ip;
                        self.pushAt(&stack, &top, warm.slot.*);
                        if (onward.take(self)) {
                            op = nextOp(frame, code, &ip);
                            continue :dispatch op;
                        }
                        continue;
                    }
                    const name_str = self.readStringOperand(exec_chunk, frame, op == .op_get_global_wide);
                    const cache = readGlobalCache(exec_chunk, frame);
                    if (cache.generation != self.global_generation) {
                        const slot = self.globalSlot(frame, name_str) orelse {
                            if (ended(self.raiseError(.NameError, "Undefined variable '{s}'", .{name_str}))) |res| return res;
                            continue;
                        };
                        cache.* = .{ .generation = self.global_generation, .slot = slot };
                    }
                    self.push(cache.slot.*);
                },
                .op_define_global, .op_define_global_wide, .op_set_global, .op_set_global_wide => {
                    const is_wide = op == .op_define_global_wide or op == .op_set_global_wide;
                    // op_set_global leaves the value on the stack
                    const pops = op == .op_define_global or op == .op_define_global_wide;
                    // A warm cache and no class to name: the slot is written and the run goes on
                    const cached_at = ip + @as(usize, if (is_wide) 2 else 1);
                    const warm = &exec_chunk.global_caches.items[chunk.readU16(code, cached_at)];
                    if (warm.generation == self.global_generation and !stack[top - 1].isClass()) {
                        ip = cached_at + 2;
                        frame.ip = ip;
                        warm.slot.* = if (pops) self.popAt(stack, &top) else stack[top - 1];
                        if (onward.take(self)) {
                            op = nextOp(frame, code, &ip);
                            continue :dispatch op;
                        }
                        continue;
                    }
                    const name_str = self.readStringOperand(exec_chunk, frame, is_wide);
                    const cache = readGlobalCache(exec_chunk, frame);
                    const val = if (pops) self.pop() else self.stack[self.stack_top - 1];
                    if (cache.generation == self.global_generation) {
                        cache.slot.* = val;
                    } else {
                        const defined = if (frame.closure.function.namespace) |ns| self.defineInNamespace(ns, name_str, val) else self.defineGlobal(name_str, val);
                        const slot = defined catch |err| {
                            if (ended(self.allocationFailed(err))) |res| return res;
                            continue;
                        };
                        cache.* = .{ .generation = self.global_generation, .slot = slot };
                    }
                    if (val.isClass()) self.nameAnonymousClass(val.asClass(), name_str);
                },
                .op_get_index => if (ended(self.executeGetIndex())) |res| return res,
                .op_set_index => if (ended(self.executeSetIndex())) |res| return res,
                .op_setup_rescue => {
                    const offset = self.readJumpOffset(exec_chunk, frame);
                    self.rescue_frames.append(self.allocator, .{
                        .handler_ip = frame.ip + offset,
                        .stack_top = self.stack_top,
                        .frame_count = self.frames.items.len,
                        .upvalue_ptr = self.open_upvalues,
                    }) catch |err| if (ended(self.allocationFailed(err))) |res| return res;
                },
                .op_pop_rescue => {
                    _ = self.rescue_frames.pop();
                },
                .op_throw => if (ended(self.executeThrow())) |res| return res,
                .op_ensure_enter => {
                    const offset = self.readJumpOffset(exec_chunk, frame);
                    self.push(.initNumber(@floatFromInt(frame.ip)));
                    frame.ip += offset;
                },
                .op_ensure_leave => {
                    const resume_at: usize = @intFromFloat(self.pop().asNumber());
                    std.debug.assert(resume_at <= exec_chunk.code.items.len);
                    frame.ip = resume_at;
                },
                .op_break_block => {
                    self.pending_break = .{ .value = self.pop(), .target = self.blockReceiverFrame(frame.closure) };
                    if (self.carryBreak(target_depth)) |res| return res;
                },
                .op_build_array, .op_build_array_wide => if (ended(self.executeBuildArray(frame, exec_chunk, op == .op_build_array_wide))) |res| return res,
                .op_build_map, .op_build_map_wide => if (ended(self.executeBuildMap(frame, exec_chunk, op == .op_build_map_wide))) |res| return res,
                .op_build_range => if (ended(self.executeBuildRange(frame, exec_chunk))) |res| return res,
                .op_is_nil => {
                    stack[top - 1] = value.Value.initBool(stack[top - 1].isNil());
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_interpolate => {
                    const count = exec_chunk.code.items[frame.ip];
                    frame.ip += 1;
                    if (ended(self.executeInterpolate(count))) |res| return res;
                },
                .op_to_symbol => {
                    // The String stays on the stack, rooted, while the Symbol is made
                    const sym = self.allocateSymbol(self.stack[self.stack_top - 1].asString().chars) catch |err| {
                        if (ended(self.allocationFailed(err))) |res| return res;
                        continue;
                    };
                    self.stack[self.stack_top - 1] = sym;
                },
                .op_array_push => {
                    // Peek instead of Pop to keep `val` rooted during potential reallocation
                    const val = self.stack[self.stack_top - 1];
                    const arr = self.stack[self.stack_top - 2].asArray();
                    arr.items.append(self.gc.trackingAllocator(), val) catch {
                        if (ended(self.raiseOutOfMemory("building an Array", .{}))) |res| return res;
                        continue;
                    };
                    // Pop only the pushed value; the array stays on top
                    _ = self.pop();
                },
                .op_array_spread => if (ended(self.executeArraySpread())) |res| return res,
                .op_map_insert => {
                    // Peek instead of Pop to keep values rooted during potential reallocation
                    const val = self.stack[self.stack_top - 1];
                    const key = self.stack[self.stack_top - 2];
                    const map = self.stack[self.stack_top - 3].asMap();
                    self.mapSet(map, key, val) catch {
                        if (ended(self.raiseOutOfMemory("building a Map", .{}))) |res| return res;
                        continue;
                    };
                    // Pop both key and val; the map stays on top
                    _ = self.pop();
                    _ = self.pop();
                },
                .op_map_spread => if (ended(self.executeMapSpread())) |res| return res,
                .op_set_member, .op_set_member_wide => if (ended(self.executeSetMember(frame, exec_chunk, op == .op_set_member_wide))) |res| return res,
                .op_jump => {
                    ip += chunk.JUMP_OPERAND_SIZE + chunk.readU32(code, ip);
                    frame.ip = ip;
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_jump_if_false, .op_pop_jump_if_false => {
                    const offset = chunk.readU32(code, ip);
                    ip += chunk.JUMP_OPERAND_SIZE;
                    const condition = if (op == .op_pop_jump_if_false) self.popAt(stack, &top) else stack[top - 1];
                    if (condition.isFalsey()) ip += offset;
                    frame.ip = ip;
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_jump_if_nil, .op_jump_if_not_nil => {
                    const offset = chunk.readU32(code, ip);
                    ip += chunk.JUMP_OPERAND_SIZE;
                    // The receiver stays on the stack either way
                    if (stack[top - 1].isNil() == (op == .op_jump_if_nil)) ip += offset;
                    frame.ip = ip;
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_loop => {
                    ip = ip + chunk.JUMP_OPERAND_SIZE - chunk.readU32(code, ip); // backwards
                    frame.ip = ip;
                    self.recycleScratch();
                    // Read once a turn here, as the checks above read it
                    if (self.attention.asked()) return null;
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_stop => self.passStop(frame, exec_chunk),
                .op_switch, .op_switch_wide => self.executeSwitch(frame, exec_chunk, op == .op_switch_wide),
                .op_for_next => if (ended(self.executeForNext(frame, exec_chunk))) |res| return res,
                .op_dup => {
                    self.pushAt(&stack, &top, stack[top - 1]);
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_drop_under => {
                    const count = exec_chunk.code.items[frame.ip];
                    frame.ip += 1;
                    self.stack[self.stack_top - 1 - count] = self.stack[self.stack_top - 1];
                    self.stack_top -= count;
                },
                .op_dup_two => {
                    const b = self.stack[self.stack_top - 1];
                    const a = self.stack[self.stack_top - 2];
                    self.push(a); // Push copies in the exact same order
                    self.push(b);
                },
                .op_import, .op_import_wide => {
                    if (self.executeImport(frame, exec_chunk, op == .op_import_wide)) |out| return out;
                },
                .op_get_upvalue => {
                    const slot = code[ip];
                    ip += 1;
                    frame.ip = ip;
                    self.pushAt(&stack, &top, frame.closure.upvalues[slot].?.location.*);
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_set_upvalue => {
                    const slot = code[ip];
                    ip += 1;
                    frame.ip = ip;
                    frame.closure.upvalues[slot].?.location.* = stack[top - 1];
                    if (onward.take(self)) {
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_closure, .op_closure_wide => if (ended(self.executeClosure(frame, exec_chunk, op == .op_closure_wide))) |res| return res,
                .op_return => {
                    const result = self.pop();
                    // Constructor intercepts the return and yields `self` instead of the function's result
                    const return_val = if (frame.is_constructor) self.stack[frame.base_slot] else result;
                    self.popFrame();
                    self.stack.ptr[self.stack_top] = return_val;
                    self.stack_top += 1;

                    if (self.frames.items.len == target_depth) {
                        return .ok;
                    }
                },
                .op_unpack => self.executeUnpack(frame, exec_chunk),
                .op_unpack_splat => if (ended(self.executeUnpackSplat(frame, exec_chunk))) |res| return res,
                .op_module, .op_module_wide => if (ended(self.executeModule(frame, exec_chunk, op == .op_module_wide))) |res| return res,
                .op_class, .op_class_wide => if (ended(self.executeClass(frame, exec_chunk, op == .op_class_wide))) |res| return res,
                .op_inherit => if (ended(self.executeInherit())) |res| return res,
                .op_mixin => if (ended(self.executeMixin())) |res| return res,
                .op_method, .op_method_wide => if (ended(self.executeDefineMethod(frame, exec_chunk, op == .op_method_wide))) |res| return res,
                .op_class_method, .op_class_method_wide => if (ended(self.executeDefineClassMethod(frame, exec_chunk, op == .op_class_method_wide))) |res| return res,
                .op_get_ivar, .op_get_ivar_wide => {
                    // `@x`: this instance's field, nil when unset. It went through
                    // op_get_property, whose method fallback handed back a method named like
                    // the variable: `@v` inside `def v` was the method itself.
                    const name_val = self.readValueOperand(exec_chunk, frame, op == .op_get_ivar_wide);
                    const ic = self.readInlineCache(exec_chunk, frame);
                    const receiver = stack[top - 1];
                    stack[top - 1] = if (receiver.isInstance())
                        self.getPropertyCached(receiver.asInstance(), name_val, ic) orelse value.Value.initNil()
                    else if (receiver.isClass())
                        receiver.asClass().class_fields.get(name_val) orelse value.Value.initNil()
                    else
                        value.Value.initNil();
                    if (onward.take(self)) {
                        ip = frame.ip; // the operands were read through the frame
                        op = nextOp(frame, code, &ip);
                        continue :dispatch op;
                    }
                },
                .op_get_property, .op_get_property_wide => {
                    if (self.executeGetProperty(frame, exec_chunk, op == .op_get_property_wide)) |out| return out;
                },
                .op_set_property, .op_set_property_wide => if (ended(self.executeSetProperty(frame, exec_chunk, op == .op_set_property_wide))) |res| return res,
                .op_get_class_var, .op_get_class_var_wide => if (ended(self.executeGetClassVar(frame, exec_chunk, op == .op_get_class_var_wide))) |res| return res,
                .op_set_class_var, .op_set_class_var_wide => if (ended(self.executeSetClassVar(frame, exec_chunk, op == .op_set_class_var_wide))) |res| return res,
                .op_call => {
                    const res = self.executeCall(frame, exec_chunk);
                    if (self.afterCall(res, target_depth)) |out| return out;
                },
                .op_invoke, .op_invoke_wide => {
                    const res = self.executeInvoke(frame, exec_chunk, op == .op_invoke_wide);
                    if (self.afterCall(res, target_depth)) |out| return out;
                },
                .op_super_invoke => {
                    if (self.executeSuperInvoke(frame, exec_chunk, target_depth)) |out| return out;
                },
                .op_yield => {
                    if (self.executeYield(frame, exec_chunk, target_depth)) |out| return out;
                },
                .op_block_given => {
                    self.push(value.Value.initBool(self.frameBlock(frame).isClosure()));
                },
                .op_is_instance => if (ended(self.executeIsInstance())) |res| return res,
                .op_defined, .op_defined_wide => if (ended(self.executeDefined(frame, exec_chunk, op == .op_defined_wide))) |res| return res,
                .op_extract_kwarg, .op_extract_kwarg_wide => self.executeExtractKwarg(frame, exec_chunk, op == .op_extract_kwarg_wide),
                .op_keyword_rest => if (ended(self.executeKeywordRest(frame, exec_chunk))) |res| return res,
            }
        }

        return .ok;
    }

    /// Memory for what lasts no longer than the instruction that asks (a native's working
    /// lists, a message being built), from the run's scratch arena.
    pub fn scratch(self: *VM) std.mem.Allocator {
        self.scratch_asked = true;
        return self.scratch_arena.allocator();
    }

    /// Frees what the run's scratch arena holds once it passes SCRATCH_RECYCLE_BYTES, as one
    /// of its loops goes round (op_loop): between instructions nothing of the run holds
    /// scratch memory, and the arena is the run's alone (runUntil). It was freed only as the
    /// outermost run ended, so a loop that rescued errors kept every message, a million of
    /// them outside the memory limit.
    fn recycleScratch(self: *VM) callconv(RELEASE_INLINE) void {
        if (!self.scratch_asked) return;
        self.scratch_asked = false;
        if (self.scratch_arena.queryCapacity() <= SCRATCH_RECYCLE_BYTES) return;
        _ = self.scratch_arena.reset(.{ .retain_with_limit = SCRATCH_RECYCLE_BYTES });
    }

    /// What ends the run after an instruction gave `res`: nothing when it is .ok (an error
    /// it raised was rescued, and the loop goes on at the handler).
    fn ended(res: InterpretResult) callconv(RELEASE_INLINE) ?InterpretResult {
        return if (res == .ok) null else res;
    }

    /// `-x`, `+x` and `~x` on the number on top of the stack; `-v` and `+v` on a Vector.
    fn executeUnary(self: *VM, op: chunk.OpCode) InterpretResult {
        const a = self.pop();
        if (a.isVector() and op != .op_bitwise_not) {
            if (op == .op_positive) {
                self.push(a);
                return .ok;
            }
            // 0 − x, so no component is -0
            const v = a.asVector();
            const negated = self.gc.allocateVector(self, .{ 0.0 - v.c[0], 0.0 - v.c[1], 0.0 - v.c[2] }, v.size) catch |err| return self.allocationFailed(err);
            self.push(value.Value.initObj(&negated.obj));
            return .ok;
        }
        if (!a.isNumber()) {
            const symbol = switch (op) {
                .op_negate => "-",
                .op_positive => "+",
                else => "~",
            };
            return self.raiseError(.TypeError, "unary '{s}' expects a number, got {s}", .{ symbol, self.typeName(a) });
        }
        switch (op) {
            .op_negate => self.push(value.Value.initNumber(-a.asNumber())),
            .op_positive => self.push(a),
            .op_bitwise_not => {
                const int = bitwiseOperand(a.asNumber()) orelse {
                    return self.raiseError(.RangeError, "Bitwise operand {f} is not a finite 64-bit integer.", .{value.fmtNumber(a.asNumber())});
                };
                self.push(value.Value.initNumber(@floatFromInt(~int)));
            },
            else => unreachable,
        }
        return .ok;
    }

    /// `a <=> b`: -1, 0 or 1 for two numbers or two strings, nil for anything else.
    fn executeCompare(self: *VM) InterpretResult {
        // An instance whose class defines `<=>` is compared by it; anything else as before
        if (self.stack[self.stack_top - 2].isInstance()) {
            const depth = self.frames.items.len;
            const throw_seq = self.throw_seq;
            const a = self.stack[self.stack_top - 2];
            const b = self.stack[self.stack_top - 1];
            if (self.findMethod(a.asInstance().class, self.staticString("<=>") catch |err| return self.allocationFailed(err))) |_| {
                const order = self.compareByMethod(a, b) catch |err| return self.nativeFailure("<=>", err, throw_seq, depth);
                self.stack_top -= 2;
                self.push(if (order) |o| value.Value.initNumber(o) else value.Value.initNil());
                return .ok;
            }
        }
        const b = self.pop();
        const a = self.pop();
        const order: ?std.math.Order = if (a.isNumber() and b.isNumber())
            // Not std.math.order, which ranks NaN above every number: here it compares equal
            (if (a.asNumber() < b.asNumber()) .lt else if (a.asNumber() > b.asNumber()) .gt else .eq)
        else if (a.isString() and b.isString())
            std.mem.order(u8, a.asString().chars, b.asString().chars)
        else
            null;
        self.push(if (order) |o| value.Value.initNumber(switch (o) {
            .lt => -1.0,
            .eq => 0.0,
            .gt => 1.0,
        }) else value.Value.initNil());
        return .ok;
    }

    /// What `a`'s `<=>` gives for `b`, a Number (its sign is the order), or null when it
    /// gives nil (the two don't compare) or `a`'s class defines none. Comparable, the `<`
    /// family on an instance and Array's sort, min and max compare by it.
    pub fn compareByMethod(self: *VM, a: value.Value, b: value.Value) !?f64 {
        if (!a.isInstance()) return null;
        const method = self.findMethod(a.asInstance().class, try self.staticString("<=>")) orelse return null;
        const result = if (method.isClosure()) try self.callMethodSync(a, method.asClosure(), &.{b}) else blk: {
            const base = self.stack_top;
            self.push(a);
            self.push(b);
            defer self.stack_top = base;
            break :blk try self.runNative(method.asNative(), 1, base, false);
        };
        if (result.isNil()) return null;
        if (!result.isNumber()) return self.fail(.TypeError, "{s}#<=> must give a Number (or nil when the two don't compare), got {s}", .{ a.asInstance().class.name.chars, self.typeName(result) });
        return result.asNumber();
    }

    /// `a < b` (and `<=`, `>`, `>=`) where `a` is an instance whose class has that method,
    /// Comparable's: by `a`'s `<=>`. Null when its class hasn't, for the operator's error.
    fn instanceComparison(self: *VM, op: chunk.OpCode, a: value.Value, b: value.Value) ?InterpretResult {
        const name = switch (op) {
            .op_less => "<",
            .op_less_equal => "<=",
            .op_greater => ">",
            .op_greater_equal => ">=",
            else => return null,
        };
        const name_val = self.staticString(name) catch |err| return self.allocationFailed(err);
        _ = self.findMethod(a.asInstance().class, name_val) orelse return null;
        if (self.findMethod(a.asInstance().class, self.staticString("<=>") catch |err| return self.allocationFailed(err)) == null) {
            return self.raiseError(.NoMethodError, "{s} includes Comparable but defines no <=>", .{self.typeName(a)});
        }
        const depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        // Rooted while `<=>` runs
        self.push(a);
        self.push(b);
        const order = self.compareByMethod(a, b) catch |err| {
            self.stack_top -= 2;
            return self.nativeFailure(name, err, throw_seq, depth);
        };
        self.stack_top -= 2;
        const o = order orelse return self.raiseError(.ArgumentError, "comparison of {s} with {s} failed", .{ self.typeName(a), self.typeName(b) });
        self.push(value.Value.initBool(switch (op) {
            .op_less => o < 0,
            .op_less_equal => o <= 0,
            .op_greater => o > 0,
            else => o >= 0,
        }));
        return .ok;
    }

    fn executeSetIndex(self: *VM) InterpretResult {
        // Peek instead of Pop to keep everything rooted during potential reallocation
        const val = self.stack[self.stack_top - 1];
        const index = self.stack[self.stack_top - 2];
        const target = self.stack[self.stack_top - 3];

        if (target.isArray()) {
            // Assigned one element at a time: a Range (`a[0..1] = [9]`) is no place to assign
            if (!index.isNumber()) return self.raiseError(.TypeError, "Array index must be an integer, got {s}", .{self.typeName(index)});
            const arr = target.asArray();
            const idx = self.resolveArrayIndex(arr.items.items.len, index) catch return self.indexError("Array", index, arr.items.items.len);
            arr.items.items[idx] = val;
        } else if (target.isMap()) {
            self.mapSet(target.asMap(), index, val) catch return self.raiseOutOfMemory("Map#[]=", .{});
        } else if (target.isJsonObject()) {
            return self.raiseError(.TypeError, "a JsonObject is read-only; its to_h is a Map that can be changed", .{});
        } else {
            return self.raiseError(.TypeError, "{s} doesn't support index assignment ([]=)", .{self.typeName(target)});
        }
        self.stack_top -= 3; // Pop all three
        self.push(val);
        return .ok;
    }

    fn executeBuildArray(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const item_count = self.readOperand(exec_chunk, frame, is_wide);
        const arr_obj = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
        const arr_val = value.Value.initObj(&arr_obj.obj);

        // Root the array BEFORE allocating internal capacity to prevent GC sweeps
        self.push(arr_val);
        arr_obj.items.ensureTotalCapacity(self.gc.trackingAllocator(), item_count) catch {
            return self.raiseOutOfMemory("building an Array", .{});
        };

        // The elements were pushed before arr_val, so they sit below it
        const start_idx = self.stack_top - 1 - item_count;

        // Slice AFTER capacity allocation to guarantee memory addresses are valid
        arr_obj.items.appendSliceAssumeCapacity(self.stack[start_idx .. start_idx + item_count]);

        // Pop the protected arr_val, physically shrink the stack to remove the consumed elements,
        // and push arr_val back to the new top
        _ = self.pop();
        self.shrinkStack(start_idx);
        self.push(arr_val);
        return .ok;
    }

    fn executeBuildMap(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const pair_count = self.readOperand(exec_chunk, frame, is_wide);
        const map_obj = self.gc.allocateMap(self) catch |err| return self.allocationFailed(err);
        const map_val = value.Value.initObj(&map_obj.obj);

        // Root the map BEFORE allocating internal capacity to prevent GC sweeps
        self.push(map_val);
        map_obj.table.ensureTotalCapacity(self.gc.trackingAllocator(), pair_count) catch {
            return self.raiseOutOfMemory("building a Map", .{});
        };

        const start_idx = self.stack_top - 1 - (pair_count * 2);
        var i: usize = 0;
        while (i < pair_count * 2) : (i += 2) {
            const key = self.stack[start_idx + i];
            const val = self.stack[start_idx + i + 1];

            self.mapSet(map_obj, key, val) catch {
                return self.raiseOutOfMemory("building a Map", .{});
            };
        }

        // Pop the protected map_val, physically shrink the stack to remove the consumed pairs,
        // and push map_val back to the new top
        _ = self.pop();
        self.shrinkStack(start_idx);
        self.push(map_val);
        return .ok;
    }

    /// `*source` in an array literal: appends the source's elements to the array below it.
    fn executeArraySpread(self: *VM) InterpretResult {
        // Peek instead of Pop to keep `source_val` rooted during potential reallocation
        const source_val = self.stack[self.stack_top - 1];
        const target_arr = self.stack[self.stack_top - 2].asArray();
        if (!source_val.isArray()) return self.raiseError(.TypeError, "only an Array can be spread with *", .{});
        const source_arr = source_val.asArray();
        target_arr.items.ensureTotalCapacity(self.gc.trackingAllocator(), target_arr.items.items.len + source_arr.items.items.len) catch return self.raiseOutOfMemory("spreading an Array with *", .{});
        target_arr.items.appendSliceAssumeCapacity(source_arr.items.items);
        // Pop only the spread source; the array stays on top
        _ = self.pop();
        return .ok;
    }

    /// `**source` in a map literal: copies the source's entries into the map below it.
    fn executeMapSpread(self: *VM) InterpretResult {
        // Peek instead of Pop to keep `source_val` rooted during potential reallocation
        const source_val = self.stack[self.stack_top - 1];
        const target_map = self.stack[self.stack_top - 2].asMap();
        if (!source_val.isMap()) return self.raiseError(.TypeError, "only a Map can be spread with **", .{});
        var source = source_val.asMap().entries();
        target_map.table.ensureTotalCapacity(self.gc.trackingAllocator(), target_map.table.count() + source.count) catch return self.raiseOutOfMemory("spreading a Map with **", .{});
        while (source.next()) |entry| {
            self.mapSet(target_map, entry.key, entry.value) catch return self.raiseOutOfMemory("spreading a Map with **", .{});
        }
        // Pop only the spread source; the map stays on top
        _ = self.pop();
        return .ok;
    }

    /// `Name::member = value` in a module or class body.
    fn executeSetMember(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const val = self.pop();
        const receiver = self.stack[self.stack_top - 1]; // Peek at namespace (Module/Class)

        if (receiver.isModule()) {
            receiver.asModule().methods.put(self.gc.trackingAllocator(), name_val, val) catch |err| return self.allocationFailed(err);
        } else if (receiver.isClass()) {
            receiver.asClass().class_fields.put(self.gc.trackingAllocator(), name_val, val) catch |err| return self.allocationFailed(err);
        } else {
            return self.raiseError(.TypeError, "Cannot attach member to non-namespace.", .{});
        }
        self.push(val); // Push the namespace back to maintain stack equilibrium
        return .ok;
    }

    /// A `case` on literals: jumps to the matching case's code, or the default's.
    fn executeSwitch(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) void {
        const test_val = self.pop();
        const case_count = self.readOperand(exec_chunk, frame, is_wide);
        const match = searchJumpTable(exec_chunk, frame.ip, case_count, test_val);
        frame.ip += case_count * 6; // Fast-forward past the 6-byte jump table entries
        const default_offset = self.readJumpOffset(exec_chunk, frame);
        frame.ip += if (match.matched) match.jump_offset else default_offset;
    }

    /// One step of a `for` loop: the next element, or out of the loop.
    fn executeForNext(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk) InterpretResult {
        const slot = self.readOperand(exec_chunk, frame, true);
        const exit_offset = self.readJumpOffset(exec_chunk, frame);
        const taken = self.getLocal(frame, slot + 1).asNumber();
        // As for a native: a raised error may be rescued, unwinding past this frame.
        const caller_depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        const next = self.pushForElement(frame, slot, @intFromFloat(taken)) catch |err| return self.nativeFailure("for", err, throw_seq, caller_depth);
        if (next) |got| {
            self.setLocal(frame, slot + 1, value.Value.initNumber(@floatFromInt(got)));
        } else {
            frame.ip += exit_offset;
        }
        return .ok;
    }

    /// A closure of a function constant, capturing the variables its descriptors name.
    fn executeClosure(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const func_idx = self.readOperand(exec_chunk, frame, is_wide);
        const func_obj = exec_chunk.constants.items[func_idx].asFunction();

        const closure = self.gc.allocateClosure(self, func_obj) catch |err| return self.allocationFailed(err);
        // Push the closure to the stack BEFORE capturing upvalues to ensure GC safety
        self.push(value.Value.initObj(&closure.obj));
        closure.home = homeMethod(frame);
        closure.home_self = self.frameSelf(frame);
        closure.home_block = self.frameBlock(frame);

        // Iterate over the operands to wire up the captured variables
        for (0..func_obj.upvalue_count) |i| {
            const is_local = exec_chunk.code.items[frame.ip];
            // 16-bit upvalue index
            const index = chunk.readU16(exec_chunk.code.items, frame.ip + 1);
            frame.ip += 3;
            closure.upvalues[i] = if (is_local == 1)
                // Capture directly from the parent's stack slot
                self.captureUpvalue(&self.stack[frame.base_slot + index]) catch |err| return self.allocationFailed(err)
            else
                // Pass down an upvalue that the parent already captured
                frame.closure.upvalues[index];
        }
        return .ok;
    }

    /// `a, b = value`: an Array's first elements (nil past its end), or the value then nils.
    fn executeUnpack(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk) void {
        const count = exec_chunk.code.items[frame.ip];
        frame.ip += 1;
        const val = self.pop();
        if (val.isArray()) {
            const items = val.asArray().items.items;
            for (0..count) |i| self.push(if (i < items.len) items[i] else value.Value.initNil());
        } else {
            self.push(val);
            for (1..count) |_| self.push(value.Value.initNil());
        }
    }

    /// `class Name`: reopens the class visible by that name here (a module can reopen its own
    /// classes and builtins, not the importer's), or makes one under Object.
    /// `class C`: the class named so (its full name, `A::C` inside `module A`), reopened when
    /// there is one, else made. Anything else of that name is a TypeError, as in Ruby: a
    /// module or a value was replaced by a new class.
    fn executeClass(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_str_obj = self.readStringObjectOperand(exec_chunk, frame, is_wide);
        if (self.lookupGlobal(frame, name_str_obj.chars)) |existing| {
            if (!existing.isClass()) return self.raiseError(.TypeError, "{s} is not a class", .{name_str_obj.chars});
            self.push(existing);
            return .ok;
        }
        const class_obj = self.gc.allocateClass(self, name_str_obj, self.classes.get(.object)) catch |err| return self.allocationFailed(err);
        self.push(value.Value.initObj(&class_obj.obj));
        return .ok;
    }

    /// `module M`: the module named so (its full name, as a class's), reopened when there is
    /// one, else made; anything else of that name is a TypeError. Each `module M` made a new
    /// module, so the first one's members were lost.
    fn executeModule(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_str_obj = self.readStringObjectOperand(exec_chunk, frame, is_wide);
        if (self.lookupGlobal(frame, name_str_obj.chars)) |existing| {
            if (!existing.isModule()) return self.raiseError(.TypeError, "{s} is not a module", .{name_str_obj.chars});
            self.push(existing);
            return .ok;
        }
        const mod_obj = self.gc.allocateModule(self, name_str_obj) catch |err| return self.allocationFailed(err);
        self.push(value.Value.initObj(&mod_obj.obj));
        return .ok;
    }

    /// `class A < B`: B becomes the superclass of the class below it on the stack.
    fn executeInherit(self: *VM) InterpretResult {
        const super_val = self.pop();
        if (!super_val.isClass()) {
            // `class A < x` with no class: it stopped the run with no message.
            return self.raiseError(.TypeError, "a superclass must be a Class, got {s}", .{self.typeName(super_val)});
        }
        const superclass = super_val.asClass();
        // A built-in value comes from literals, constructors and methods, so an instance of
        // a subclass would be none: `N.new.abs` read an instance as a number
        if (superclass.is_value_class) {
            return self.raiseError(.TypeError, "{s} can't be subclassed: its values come from literals, constructors and methods; a class of your own can hold one", .{superclass.name.chars});
        }
        const class = self.stack[self.stack_top - 1].asClass();
        class.superclass = superclass;
        // A Data class's subclass is one too, with its members, which are its fields
        if (superclass.is_data) {
            class.is_data = true;
            var members = superclass.instance_layout.iterator();
            while (members.next()) |member| {
                class.instance_layout.put(self.gc.trackingAllocator(), member.key_ptr.*, member.value_ptr.*) catch |err| return self.allocationFailed(err);
            }
        }
        self.method_epoch +%= 1;
        return .ok;
    }

    /// A class made with no name (`Data.define`) takes the name of the first constant it is
    /// assigned to, as in Ruby: `Point = Data.define(:x, :y)` is Point. Out of runLoop, whose
    /// frame every nested run takes. A name that can't be allocated leaves it nameless.
    fn nameAnonymousClass(self: *VM, class: *value.ObjClass, name: []const u8) void {
        if (class.name.chars.len > 0) return;
        const named = self.allocateString(name) catch return;
        class.name = named.asString();
    }

    /// `include M` in a class body.
    fn executeMixin(self: *VM) InterpretResult {
        const module_val = self.pop();
        if (!module_val.isModule()) {
            return self.raiseError(.TypeError, "include needs a Module, got {s}", .{self.typeName(module_val)});
        }
        const class_val = self.stack[self.stack_top - 1]; // Peek at class
        if (!class_val.isClass()) {
            // `include M` in a module body, or outside any class: it stopped the run
            // with no message and nothing to rescue.
            const where = if (class_val.isModule()) "include can't add a module to another module; include it in each class that needs it" else "include is only valid inside a class body";
            return self.raiseError(.TypeError, "{s}", .{where});
        }
        class_val.asClass().included_modules.append(self.gc.trackingAllocator(), module_val.asModule()) catch |err| return self.allocationFailed(err);
        self.method_epoch +%= 1;
        return .ok;
    }

    /// `def name` in a class or module body: the closure on top becomes its method.
    fn executeDefineMethod(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const method = self.pop(); // The closure
        const receiver_val = self.stack[self.stack_top - 1]; // Peek at class or module

        if (receiver_val.isClass()) {
            receiver_val.asClass().methods.put(self.gc.trackingAllocator(), name_val, method) catch |err| return self.allocationFailed(err);
            if (method.isClosure()) method.asClosure().home_class = receiver_val.asClass();
        } else if (receiver_val.isModule()) {
            receiver_val.asModule().methods.put(self.gc.trackingAllocator(), name_val, method) catch |err| return self.allocationFailed(err);
        } else return .runtime_error;
        self.method_epoch +%= 1;
        return .ok;
    }

    /// `def self.name` in a class or module body.
    fn executeDefineClassMethod(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const method = self.pop();
        const receiver_val = self.stack[self.stack_top - 1]; // Peek at target

        if (receiver_val.isClass()) {
            receiver_val.asClass().class_methods.put(self.gc.trackingAllocator(), name_val, method) catch |err| return self.allocationFailed(err);
        } else if (receiver_val.isModule()) {
            receiver_val.asModule().methods.put(self.gc.trackingAllocator(), name_val, method) catch |err| return self.allocationFailed(err);
        } else {
            return self.raiseError(.TypeError, "Can only define singleton methods on classes or modules.", .{});
        }
        self.method_epoch +%= 1;
        return .ok;
    }

    /// `obj.name = value`: an instance's field, a class's class field, or a module's member.
    fn executeSetProperty(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const ic = self.readInlineCache(exec_chunk, frame);
        const receiver = self.stack[self.stack_top - 2];
        const val = self.stack[self.stack_top - 1];

        if (value.isDataValue(receiver)) {
            const name = receiver.asInstance().class.name.chars;
            return self.raiseError(.FrozenError, "can't set {s} of {s}{s}: a Data value never changes; with({s}: ...) makes a changed copy", .{ name_val.asString().chars, if (name.len > 0) "a " else "a Data value", name, name_val.asString().chars });
        }
        if (receiver.isInstance()) {
            self.setInstanceField(receiver.asInstance(), name_val, val, ic) catch |err| return self.allocationFailed(err);
        } else if (receiver.isClass()) {
            receiver.asClass().class_fields.put(self.gc.trackingAllocator(), name_val, val) catch |err| return self.allocationFailed(err);
        } else if (receiver.isModule()) {
            receiver.asModule().methods.put(self.gc.trackingAllocator(), name_val, val) catch |err| return self.allocationFailed(err);
        } else {
            return self.raiseError(.TypeError, "Only instances have properties.", .{});
        }
        // The assignment's value replaces the receiver
        self.stack[self.stack_top - 2] = val;
        self.stack_top -= 1;
        return .ok;
    }

    /// The class `receiver` is or belongs to, for its class variables.
    fn classContext(receiver: value.Value) ?*value.ObjClass {
        return if (receiver.isInstance()) receiver.asInstance().class else if (receiver.isClass()) receiver.asClass() else null;
    }

    /// The class from `class` up whose class fields hold `name`.
    fn classVarOwner(class: *value.ObjClass, name: value.Value) ?*value.ObjClass {
        var current: ?*value.ObjClass = class;
        while (current) |cls| : (current = cls.superclass) {
            if (cls.class_fields.contains(name)) return cls;
        }
        return null;
    }

    /// `@@name`, looked up from the receiver's class through its superclasses.
    fn executeGetClassVar(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const receiver = self.pop();
        const class = classContext(receiver) orelse return self.raiseError(.RuntimeError, "Receiver has no class context.", .{});
        const owner = classVarOwner(class, name_val) orelse return self.raiseError(.NameError, "Undefined class variable '{s}'.", .{name_val.asString().chars});
        self.push(owner.class_fields.get(name_val).?);
        return .ok;
    }

    /// `@@name = value`: updates the variable wherever the hierarchy has it; a new one belongs
    /// to the class whose code assigns it (binding it to the root class leaked it into every
    /// unrelated class).
    fn executeSetClassVar(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const receiver = self.pop();
        const val = self.pop();
        const class = classContext(receiver) orelse return self.raiseError(.RuntimeError, "Receiver has no class context.", .{});
        const target = classVarOwner(class, name_val) orelse if (homeMethod(frame)) |home| (home.home_class orelse class) else class;
        target.class_fields.put(self.gc.trackingAllocator(), name_val, val) catch |err| return self.allocationFailed(err);
        self.push(val); // Yield the assigned value
        return .ok;
    }

    /// `rescue Klass`: whether the thrown value is a Klass (an instance, or a class raised
    /// before it was instantiated, as `raise(ArgumentError)` once was).
    fn executeIsInstance(self: *VM) InterpretResult {
        const class_val = self.pop();
        const thrown_val = self.pop();
        if (!class_val.isClass()) return self.raiseError(.TypeError, "Rescue type must be a Class.", .{});
        const thrown_class: ?*value.ObjClass = if (thrown_val.isInstance()) thrown_val.asInstance().class else if (thrown_val.isClass()) thrown_val.asClass() else null;
        self.push(value.Value.initBool(if (thrown_class) |c| isSubclassOf(c, class_val.asClass()) else false));
        return .ok;
    }

    /// `defined?(name)`: true for a class variable the hierarchy has, an instance variable
    /// this instance was given, or a variable or built-in in scope; nil otherwise.
    fn executeDefined(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const name_str = name_val.asString().chars;
        var is_def = false;

        const kind = identifier.kindOf(name_str);
        if (kind == .class_var) {
            // Grab `self` and walk the class hierarchy
            if (classContext(self.getLocal(frame, 0))) |class| is_def = classVarOwner(class, name_val) != null;
        } else if (kind == .instance_var) {
            // An instance variable this instance has been given. The class layout
            // alone said yes once any instance of the class had set it, and a
            // block's frame slot 0 (the block) stood in for self.
            const self_val = self.frameSelf(frame);
            if (self_val.isInstance()) {
                const inst = self_val.asInstance();
                const clean_val = self.allocateString(name_str[1..]) catch |err| return self.allocationFailed(err);
                if (inst.class.instance_layout.get(clean_val)) |idx| is_def = idx < inst.fields.items.len;
            }
        } else {
            // Global / Native Check (Globals still use string keys)
            is_def = self.lookupGlobal(frame, name_str) != null;
        }

        self.push(if (is_def) value.Value.initBool(true) else value.Value.initNil());
        return .ok;
    }

    /// A keyword parameter's value from the call's keyword map, nil when it wasn't given.
    fn executeExtractKwarg(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) void {
        const map_slot = exec_chunk.code.items[frame.ip];
        frame.ip += 1;
        const name_idx = self.readOperand(exec_chunk, frame, is_wide);
        var extracted = value.Value.initNil();
        // The caller may have passed no map
        if (frame.base_slot + map_slot < self.stack_top) {
            const map_val = self.stack[frame.base_slot + map_slot];
            if (map_val.isMap()) {
                if (map_val.asMap().table.get(exec_chunk.constants.items[name_idx])) |v| extracted = v;
            }
        }
        self.push(extracted);
    }

    /// `**opts`: the call's keyword map, in the local slot the operand names, replaced by a new
    /// Map of the keywords the function declares no parameter for (theirs are extracted by
    /// then): empty for a call with none.
    fn executeKeywordRest(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk) InterpretResult {
        const slot = frame.base_slot + exec_chunk.code.items[frame.ip];
        frame.ip += 1;
        const rest = self.gc.allocateMap(self) catch |err| return self.allocationFailed(err);
        // Rooted while it grows
        self.push(value.Value.initObj(&rest.obj));
        const given = self.stack[slot];
        if (given.isMap()) {
            var entries = given.asMap().entries();
            next_key: while (entries.next()) |entry| {
                for (exec_chunk.keywords.items) |keyword| {
                    if (exec_chunk.constants.items[keyword.name].isEqual(entry.key)) continue :next_key;
                }
                self.mapSet(rest, entry.key, entry.value) catch return self.raiseOutOfMemory("collecting **opts", .{});
            }
        }
        self.stack[slot] = self.pop();
        return .ok;
    }

    // --- Allocators ---
    pub fn allocateString(self: *VM, chars: []const u8) !value.Value {
        // Copied, if new, into the GC's tracked memory, its hash worked out once
        const str_obj = try self.gc.allocateString(self, chars);
        return value.Value.initObj(&str_obj.obj);
    }

    /// Takes `chars` even when it fails (see GC.takeString).
    pub fn allocateStringTakeOwnership(self: *VM, chars: []u8) !value.Value {
        // gc.takeString adopts the slice (no second copy) and interns it; nothing allocates
        // after it here, so the value needs no rooting before it is returned.
        const str_obj = try self.gc.takeString(self, chars);
        return value.Value.initObj(&str_obj.obj);
    }

    pub fn allocateSymbol(self: *VM, chars: []const u8) !value.Value {
        const sym_obj = try self.gc.allocateSymbol(self, chars);
        return value.Value.initObj(&sym_obj.obj);
    }

    pub fn allocateGeometry(self: *VM, state: value.GeometryState) !value.Value {
        const geom_obj = try self.gc.allocateGeometry(self, state);
        return value.Value.initGeometry(geom_obj);
    }

    pub fn allocateWorkplane(self: *VM, parent: *value.ObjGeometry, origin: [3]f64, normal: [3]f64) !value.Value {
        const wp_obj = try self.gc.allocateWorkplane(self, parent, origin, normal);
        return value.Value.initWorkplane(wp_obj);
    }

    /// Defines the global `name` (which must outlive the VM) as a native. Natives are
    /// never collected, so the value needs no rooting while the global is added.
    pub fn defineNative(self: *VM, name: []const u8, function: value.NativeFn) !void {
        const native_obj = try self.gc.allocateNative(name, function);
        try self.setGlobal(name, value.Value.initObj(&native_obj.obj));
    }

    /// Sets the global `name` (not copied: it must outlive the VM) as the host's: a native,
    /// a class or a library object, which modules see too. A script's own top-level
    /// variables are defined by op_define_global (defineGlobal).
    pub fn setGlobal(self: *VM, name: []const u8, val: value.Value) !void {
        try self.globals.put(self.allocator, name, val);
        self.globalsChanged();
    }

    /// Forgets the main script's own top-level names (its variables, defs, classes and
    /// exports), giving back the builtins it shadowed: the next script compiled on this VM
    /// starts as one on a VM of its own does. The compiler reads a bare name the VM knows as
    /// a variable, so a module's `def part` made another module's bare `part`, and its own
    /// next run's, a read of the function instead of a call. A session forgets them before
    /// each run; the REPL keeps them from one line to the next.
    pub fn forgetScriptGlobals(self: *VM) void {
        var names = self.script_defined_globals.keyIterator();
        while (names.next()) |name| {
            if (self.shadowed_builtins.get(name.*)) |original| {
                self.globals.getPtr(name.*).?.* = original;
            } else {
                _ = self.globals.remove(name.*);
            }
        }
        self.script_defined_globals.clearRetainingCapacity();
        owned_keys.deinit(&self.assigned_globals, self.allocator, .borrowed);
        self.assigned_globals = .empty;
        self.shadowed_builtins.clearRetainingCapacity();
        for (self.owned_global_keys.items) |key| self.allocator.free(key);
        self.owned_global_keys.clearRetainingCapacity();
        self.globalsChanged();
    }

    /// The main script's code that assigns `names` at its top, each first at an offset, is
    /// compiled, and about to run.
    pub fn noteAssigned(self: *VM, names: *const std.StringHashMapUnmanaged(u32)) error{OutOfMemory}!void {
        try self.assigned_globals.ensureUnusedCapacity(self.allocator, names.count());
        var all = names.iterator();
        while (all.next()) |entry| {
            if (self.assigned_globals.contains(entry.key_ptr.*)) continue;
            self.assigned_globals.putAssumeCapacity(try self.allocator.dupe(u8, entry.key_ptr.*), entry.value_ptr.*);
        }
    }

    /// Tells `names` the top-level names code of `namespace` (null for the main script's) has
    /// set so far, and those the script's text assigns before the offset `before`, or in all
    /// of it when null; borrowed until the run sets another.
    pub fn nameTopLevel(self: *const VM, namespace: ?*const value.Namespace, before: ?u32, allocator: std.mem.Allocator, names: *EarlierNames) error{OutOfMemory}!void {
        if (namespace) |ns| {
            var entries = ns.globals.iterator();
            // A module's are not known apart from what it imports: by what they hold
            while (entries.next()) |entry| try names.put(allocator, entry.key_ptr.*, if (entry.value_ptr.isDef()) .function else .variable);
            return;
        }
        var set = self.script_defined_globals.keyIterator();
        while (set.next()) |name| {
            const held = self.globals.get(name.*) orelse continue;
            // Assigned nowhere, it is a `def`'s or an import's, which a file reads alike. At
            // a pause one may be assigned further down: it is then what it holds
            try names.put(allocator, name.*, if (before == null or held.isDef()) .function else .variable);
        }
        var assigned = self.assigned_globals.iterator();
        while (assigned.next()) |entry| {
            if (before == null or entry.value_ptr.* < before.?) try names.put(allocator, entry.key_ptr.*, .variable);
        }
    }

    /// A new generation of the global tables' layout: every site looks its name up again.
    pub fn globalsChanged(self: *VM) void {
        self.global_generation = next_global_generation.fetchAdd(1, .monotonic);
    }

    /// `name` (a literal, outliving the VM) as an interned string that is never collected;
    /// the standard library registers its methods and constants under these.
    pub fn staticString(self: *VM, name: []const u8) !value.Value {
        return value.Value.initObj(&(try self.gc.internStatic(self, name)).obj);
    }

    pub inline fn shrinkStack(self: *VM, target_slot: usize) void {
        std.debug.assert(self.stack_top >= target_slot);
        if (self.stack_top > target_slot) {
            self.stack_top = target_slot;
        }
    }

    fn popAndRelease(self: *VM, count: usize) callconv(RELEASE_INLINE) void {
        std.debug.assert(self.stack_top >= count);
        self.shrinkStack(self.stack_top - count);
    }

    fn verifyBytecode(self: *VM, c: *const chunk.Chunk) bool {
        verifier.verifyChunk(self.allocator, c) catch |err| {
            self.reportError("Fatal: Bytecode verification failed: {s}", .{@errorName(err)});
            return false;
        };
        return true;
    }

    /// Caches the module imported from `path`: its exports, and the parameters it declared
    /// as they stand when it ended, those of `param_declarations` from `declared_from` on.
    /// The key is an owned copy: the path comes from a constant ObjString that can be swept
    /// while the cache entry lives on.
    fn cacheModule(self: *VM, path: []const u8, exports: value.Value, declared_from: usize, warned_from: usize) !void {
        var cached: parameters.CachedModule = .{ .exports = exports };
        errdefer cached.deinit(self.allocator);
        const declared = self.param_declarations.items[declared_from..];
        try cached.params.ensureTotalCapacity(self.allocator, declared.len);
        for (declared) |index| cached.params.appendAssumeCapacity(self.param_registry.get(index));
        const warned = self.report.warnings.items[warned_from..];
        try cached.warnings.ensureTotalCapacity(self.allocator, warned.len);
        for (warned) |w| {
            const message = try self.allocator.dupe(u8, w.message);
            errdefer self.allocator.free(message);
            const module = if (w.module) |m| try self.allocator.dupe(u8, m) else null;
            const position = w.position orelse LinePosition{ .line = 0, .column = 0 };
            cached.warnings.appendAssumeCapacity(.{ .message = message, .line = position.line, .column = position.column, .module = module });
        }
        // The parts its own code named (an import from the cache doesn't run it to name them)
        var sources = self.report.part_sources.iterator();
        while (sources.next()) |entry| {
            const module = entry.value_ptr.module orelse continue;
            if (!std.mem.eql(u8, module, path)) continue;
            try cached.part_sources.ensureUnusedCapacity(self.allocator, 1);
            const name = try self.allocator.dupe(u8, entry.key_ptr.*);
            errdefer self.allocator.free(name);
            const owned_module = try self.allocator.dupe(u8, module);
            const at = entry.value_ptr.position;
            cached.part_sources.appendAssumeCapacity(.{ .message = name, .line = at.line, .column = at.column, .module = owned_module });
        }
        const gop = try owned_keys.getOrPutOwned(&self.modules, self.allocator, path);
        if (gop.found_existing) gop.value_ptr.deinit(self.allocator);
        gop.value_ptr.* = cached;
    }

    /// Drops the module imported from `path`, so the next import of it runs its new
    /// source (the session, when that file was edited).
    pub fn forgetModule(self: *VM, path: []const u8) void {
        if (self.modules.fetchRemove(path)) |kv| owned_keys.freeEntry(self.allocator, kv, .owned);
    }

    /// Declares a parameter for this run (`param(...)`, or an import from the cache declaring
    /// its module's again): a new one is added, one declared already takes the new
    /// declaration's type, range and value.
    pub fn declareParam(self: *VM, entry: parameters.ParamRegistry) !void {
        try self.param_declarations.ensureUnusedCapacity(self.allocator, 1);
        if (self.param_lookup.get(entry.name)) |index| {
            self.param_registry.set(index, entry);
            self.param_declarations.appendAssumeCapacity(index);
            return;
        }
        try self.param_registry.append(self.allocator, entry);
        errdefer self.param_registry.shrinkRetainingCapacity(self.param_registry.len - 1);
        try self.param_lookup.put(self.allocator, entry.name, self.param_registry.len - 1);
        self.param_declarations.appendAssumeCapacity(self.param_registry.len - 1);
    }

    /// Global assignment from bytecode. Like the import cache, new keys are owned
    /// copies: the name comes from a constant ObjString that is swept once its chunk
    /// is freed, while the global lives on into the next run of a reused VM.
    /// `name = val` at the top of the main script, when its site's GlobalCache is stale:
    /// the first time a name is seen it does the bookkeeping (the owned key, the shadowed
    /// builtin). Returns the variable's slot, for the site to write to from then on.
    fn defineGlobal(self: *VM, name: []const u8, val: value.Value) !*value.Value {
        if (self.globals.getEntry(name)) |entry| {
            if (!self.script_defined_globals.contains(name)) {
                // The main script is shadowing a builtin: keep the original for modules.
                try self.script_defined_globals.ensureUnusedCapacity(self.allocator, 1);
                try self.shadowed_builtins.put(self.allocator, entry.key_ptr.*, entry.value_ptr.*);
                self.script_defined_globals.putAssumeCapacity(entry.key_ptr.*, {});
                self.globalsChanged();
            }
            entry.value_ptr.* = val;
            return entry.value_ptr;
        }
        const owned = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned);
        try self.owned_global_keys.ensureUnusedCapacity(self.allocator, 1);
        try self.script_defined_globals.ensureUnusedCapacity(self.allocator, 1);
        const gop = try self.globals.getOrPut(self.allocator, owned);
        gop.value_ptr.* = val;
        self.script_defined_globals.putAssumeCapacity(owned, {});
        self.owned_global_keys.appendAssumeCapacity(owned);
        self.globalsChanged();
        return gop.value_ptr;
    }

    /// A module's top-level `name = val`, in its namespace; returns the variable's slot.
    fn defineInNamespace(self: *VM, ns: *value.Namespace, name: []const u8, val: value.Value) !*value.Value {
        if (ns.globals.getPtr(name)) |slot| {
            slot.* = val;
            return slot;
        }
        try ns.define(self.allocator, name, val);
        self.globalsChanged();
        return ns.globals.getPtr(name).?;
    }

    /// Resolves a top-level name for code running in `frame`. Main-script code sees
    /// `globals`. Module code sees its own namespace, then builtins, but never the main
    /// script's variables or another module's.
    fn lookupGlobal(self: *VM, frame: *const CallFrame, name: []const u8) ?value.Value {
        return (self.globalSlot(frame, name) orelse return null).*;
    }

    /// Where `name` lives for code running in `frame` (see lookupGlobal); the slot stays
    /// put until the global tables' layout changes (`global_generation`).
    pub fn globalSlot(self: *VM, frame: *const CallFrame, name: []const u8) ?*value.Value {
        const ns = frame.closure.function.namespace orelse return self.globals.getPtr(name);
        return ns.globals.getPtr(name) orelse self.builtinSlot(name);
    }

    /// A top-level name as module code sees it: the builtin, also when the main script
    /// has shadowed it (`cube = 5`), and never the main script's own variables.
    pub fn builtinGlobal(self: *const VM, name: []const u8) ?value.Value {
        return (self.builtinSlot(name) orelse return null).*;
    }

    fn builtinSlot(self: *const VM, name: []const u8) ?*value.Value {
        if (self.script_defined_globals.contains(name)) return self.shadowed_builtins.getPtr(name);
        return self.globals.getPtr(name);
    }

    fn newModuleNamespace(self: *VM, path: []const u8) !*value.Namespace {
        try self.module_namespaces.ensureUnusedCapacity(self.allocator, 1);
        const ns = try self.allocator.create(value.Namespace);
        errdefer self.allocator.destroy(ns);
        ns.* = .{ .path = try self.allocator.dupe(u8, path) };
        self.module_namespaces.appendAssumeCapacity(ns);
        return ns;
    }

    pub inline fn clearUnwindState(self: *VM) void {
        self.unwind_stack.clearRetainingCapacity();
    }

    /// Caps the script heap the GC tracks at `bytes` (null: no cap); an allocation past it
    /// raises an OutOfMemoryError naming the limit. The cap existed in the GC but nothing set it.
    pub fn setMemoryLimit(self: *VM, bytes: ?usize) void {
        self.gc.max_memory_limit = bytes;
    }

    /// The value the script left last (its model, as a host reads it), nil when it left none.
    pub fn finalValue(self: *const VM) value.Value {
        return if (self.stack_top > 0) self.stack[0] else value.Value.initNil();
    }

    /// Stops the run once `ms` milliseconds have passed from now (a host's timeout): the
    /// interpreter looks at the clock every TIME_CHECK_INTERVAL instructions, the geometry
    /// evaluator at every node (failTimeLimit). Null lifts the limit.
    pub fn setTimeLimit(self: *VM, ms: ?u64) void {
        // A limit set is a clock started: what an earlier one stopped is over
        self.interrupt.reset();
        const limit = ms orelse return self.hooks.setDeadline(null, 0);
        const now = std.Io.Clock.now(.awake, self.io);
        self.hooks.setDeadline(now.addDuration(.fromMilliseconds(@intCast(@min(limit, std.math.maxInt(i64))))), limit);
    }

    /// Starts the time limit set (setTimeLimit) again from now, for a session that runs its
    /// script again (`--watch`'s every run); nothing without one.
    pub fn restartTimeLimit(self: *VM) void {
        if (self.hooks.deadline != null) self.setTimeLimit(self.hooks.time_limit_ms);
    }

    /// A run begins: a `cancel` from before it doesn't stop it, and its time limit, if any,
    /// is its own (`--watch` gives each run the whole of it).
    pub fn beginRun(self: *VM) void {
        self.attention.beginRun();
        self.interrupt.reset();
        if (self.debugging) |debugging| debugging.goOn(self, .run, .line); // a step is its run's
        self.restartTimeLimit();
    }

    /// The evaluator is about to call the kernel, until `leave`: its operations hear the
    /// run's interrupt, and with a time limit the watch asks it to stop them past the limit
    /// or on a cancel (run_watch.zig).
    pub fn enterKernel(self: *VM) KernelScope {
        const watched = if (self.hooks.deadline) |deadline| watched: {
            self.run_watch.enter(self.io, &self.interrupt, &self.attention, deadline);
            break :watched true;
        } else false;
        return .{ .vm = self, .scope = .enter(&self.interrupt), .watched = watched };
    }

    pub const KernelScope = struct {
        vm: *VM,
        scope: kernel_interrupt.Scope,
        watched: bool,

        pub fn leave(self: KernelScope) void {
            self.scope.leave();
            if (self.watched) self.vm.run_watch.leave(self.vm.io);
        }
    };

    /// A kernel operation was stopped by the run's interrupt: the run ends as it would have
    /// between two operations, canceled or past its time limit, and no `rescue` goes on.
    pub fn stoppedInKernel(self: *VM) error{Canceled} {
        if (self.attention.ending()) return error.Canceled;
        return self.failTimeLimit();
    }

    /// Whether the run is past its time limit; false without one.
    pub fn pastDeadline(self: *const VM) bool {
        const deadline = self.hooks.deadline orelse return false;
        return std.Io.Clock.now(.awake, self.io).compare(.gt, deadline);
    }

    /// Stops the run past its time limit from the geometry evaluator: the message recorded and
    /// the run canceled, so no `rescue` in the script goes on past it.
    pub fn failTimeLimit(self: *VM) error{Canceled} {
        self.reportError(TIME_LIMIT_MESSAGE, .{self.hooks.time_limit_ms});
        self.endWhatRuns();
        return error.Canceled;
    }

    /// Ends what runs, past a limit: the run, or what is evaluated at its pause, which the run
    /// outlives.
    pub fn endWhatRuns(self: *VM) void {
        if (self.evaluating) self.attention.endEvaluation() else self.attention.endRun();
    }

    /// Opens `handler`, the host's debugger, with the run's time limit stopped (PauseClock):
    /// the time a person spends at its prompt isn't the run's.
    pub fn openDebugger(self: *VM, handler: *const fn (vm: *VM) void) void {
        self.stop_within = 0; // a step ends at any pause
        const clock: PauseClock = .stop(self);
        defer clock.start(self);
        handler(self);
    }

    /// The limits of a run someone waits on (an editor's preview and hovers, the browser's,
    /// a check's comparing of its fixes): a script that loops or grows forever stops with
    /// an error instead of hanging them.
    pub fn useInteractiveLimits(self: *VM) void {
        self.hooks.setLimit(limits.INTERACTIVE_INSTRUCTION_LIMIT);
        self.setMemoryLimit(limits.INTERACTIVE_MEMORY_LIMIT);
    }

    pub fn resetStack(self: *VM) void {
        self.shrinkStack(0);
        self.clearUnwindState();
    }

    /// Forgets what a run left: the ghosts it put on display (display_list owns its
    /// handles, clones taken by ghost(), see materials.zig), the files it read, its report,
    /// the parameters it declared and the settings it put in force. A session running a
    /// script again and again kept them all, so every viewport export carried every ghost
    /// ever shown. The materials stay, with the graph (DAGBuilder.materials): the Solids
    /// the import cache keeps and the results held from run to run name them by id (the
    /// table cleared, a red part turned the colour of the run's first material). A run made
    /// again adds none, and a file holds only those its parts use (material_groups.zig).
    pub fn resetRunOutput(self: *VM) void {
        for (self.display_list.items) |h| kernel.destruct(h);
        self.display_list.clearRetainingCapacity();
        self.forgetFilesRead();
        self.report.clear(self.allocator);
        self.warned_features = .empty;
        // A run's parameters are its own: another module's, run before in the same VM,
        // were read by `param(:name)` and listed as this run's
        self.param_registry.clearRetainingCapacity();
        self.param_lookup.clearRetainingCapacity();
        self.param_declarations.clearRetainingCapacity();
        // CAD.config(engine: :brep) in one module was the engine of every module run after it
        self.restoreConfig(1, self.run_settings);
    }

    fn forgetFilesRead(self: *VM) void {
        var paths = self.files_read.keyIterator();
        while (paths.next()) |path| self.allocator.free(path.*);
        self.files_read.clearRetainingCapacity();
    }

    /// The bytes of the file at `path`, which a script reads as data, through the VFS
    /// (owned by `allocator`). The path is noted in files_read even when the file can't be
    /// read, so a watching host rebuilds once it is created or fixed.
    pub fn readScriptFile(self: *VM, path: []const u8) ![]u8 {
        // Up to a point: a script trying paths in a loop would have a host watch them all
        if (self.files_read.contains(path) or self.files_read.count() < limits.MAX_FILES_READ) {
            _ = try owned_keys.getOrPutOwned(&self.files_read, self.allocator, path);
        }
        return self.vfs.readFile(self.allocator, path);
    }

    /// Destroys every cached result, solids and sketches (GC eviction drops only those
    /// nothing still uses).
    pub fn clearDagCache(self: *VM) void {
        var it = self.dag_cache.valueIterator();
        while (it.next()) |handle| kernel.destruct(handle.*);
        self.dag_cache.clearRetainingCapacity();
        var cs_it = self.cs_cache.valueIterator();
        while (cs_it.next()) |handle| kernel.destructCrossSection(handle.*);
        self.cs_cache.clearRetainingCapacity();
        self.cached_sizes.clearRetainingCapacity();
        self.cached_bytes = 0;
        self.carried_results.clearRetainingCapacity();
    }

    /// Whether a result is cached under `node_hash`: where an evaluation stops asking.
    pub fn holds(self: *const VM, node_hash: u64) bool {
        return self.dag_cache.contains(node_hash) or self.cs_cache.contains(node_hash);
    }

    /// The result cached under `node_hash`, if there is one, destroyed and no longer counted.
    pub fn dropResult(self: *VM, node_hash: u64) void {
        if (self.dag_cache.fetchRemove(node_hash)) |gone| kernel.destruct(gone.value);
        if (self.cs_cache.fetchRemove(node_hash)) |gone| kernel.destructCrossSection(gone.value);
        self.forgetCached(node_hash);
        _ = self.carried_results.remove(node_hash);
    }

    /// Keeps every result cached now until releaseCarriedResults, whatever a collection
    /// finds: a session calls it before a pass over its modules, whose runs make the same
    /// shapes again where the edit left them alone. Without room to list them, none is
    /// carried, as before.
    pub fn carryResults(self: *VM) void {
        self.carried_results.clearRetainingCapacity();
        self.carried_results.ensureTotalCapacity(self.allocator, self.dag_cache.count() + self.cs_cache.count()) catch return;
        var solids = self.dag_cache.keyIterator();
        while (solids.next()) |key| self.carried_results.putAssumeCapacity(key.*, {});
        var sketches = self.cs_cache.keyIterator();
        while (sketches.next()) |key| self.carried_results.putAssumeCapacity(key.*, {});
    }

    /// The end of the pass carryResults began: the results are again kept by the shapes
    /// that need them, and those the pass left needed by none go, in a collection. Not from
    /// inside a native: a collection frees what one holds unrooted.
    pub fn releaseCarriedResults(self: *VM) void {
        if (self.carried_results.count() == 0) return;
        self.carried_results.clearRetainingCapacity();
        self.gc.collectGarbage(self, false);
    }

    /// The evaluator is about to use the result cached under `node_hash`: it is this pass's
    /// from here, kept or evicted by a collection as any other, and not dropCarriedResults'.
    pub fn useResult(self: *VM, node_hash: u64) void {
        if (self.carried_results.count() != 0) _ = self.carried_results.remove(node_hash);
    }

    /// Destroys the results still carried from the last pass, which this one hasn't used:
    /// nothing has borrowed them. Whether there was one.
    fn dropCarriedResults(self: *VM) bool {
        // dropResult takes each out of the set: the keys are copied first
        const keys = self.allocator.alloc(u64, self.carried_results.count()) catch return false;
        defer self.allocator.free(keys);
        var carried = self.carried_results.keyIterator();
        var count: usize = 0;
        while (carried.next()) |key| : (count += 1) keys[count] = key.*;
        for (keys) |key| self.dropResult(key);
        return keys.len > 0;
    }

    /// The bytes of kernel memory this VM holds: its cached results' and the geometry graph's
    /// concrete leaves' (an imported mesh). It counts against the memory limit, and is what
    /// `GC.bytes_allocated` adds to the heap's.
    pub fn geometryBytes(self: *const VM) usize {
        return self.cached_bytes + self.leaf_bytes;
    }

    /// Takes the geometry graph's concrete leaves' bytes again, after one was added or
    /// released: they count against the memory limit with the cached results.
    pub fn recountLeaves(self: *VM) void {
        self.leaf_bytes = self.dag_builder.leafBytes();
    }

    /// Counts the result cached under `node_hash` as `bytes` of kernel memory.
    pub fn countCached(self: *VM, node_hash: u64, bytes: usize) !void {
        const entry = try self.cached_sizes.getOrPut(self.allocator, node_hash);
        if (entry.found_existing) self.cached_bytes -|= entry.value_ptr.*;
        entry.value_ptr.* = bytes;
        self.cached_bytes += bytes;
    }

    /// The result cached under `node_hash` is gone: its bytes with it.
    pub fn forgetCached(self: *VM, node_hash: u64) void {
        const gone = self.cached_sizes.fetchRemove(node_hash) orelse return;
        self.cached_bytes -|= gone.value;
    }

    /// Fails with the OutOfMemoryError that names the limit when the heap and the geometry
    /// this VM holds are past it: `doing` says what made the geometry. The kernel can't
    /// refuse memory itself (it is built without exceptions), so a result is checked once it
    /// is made. No collection is forced here, in the middle of an evaluation, where it would
    /// free the operands still to be used: the geometry counts towards the next collection
    /// as the heap does (GC.collectionThreshold), so the script's allocations collect what
    /// nothing uses well before the limit. What a session carried from its last pass and
    /// this one hasn't used is not the script's to be refused for: it goes first.
    pub fn requireGeometryBudget(self: *VM, doing: []const u8) error{RuntimeError}!void {
        const limit = self.gc.max_memory_limit orelse return;
        if (self.gc.countedBytes() <= limit) return;
        if (self.dropCarriedResults() and self.gc.countedBytes() <= limit) return;
        return self.fail(.OutOfMemoryError, "the script exceeded its memory limit of {d} bytes ({s}: the model's geometry holds {d} bytes)", .{ limit, doing, self.geometryBytes() });
    }

    /// Raises the GeometryError for one operation given geometry of two engines.
    pub fn requireSameEngine(self: *VM, a: geom.EngineType, b: geom.EngineType) error{RuntimeError}!void {
        if (a == b) return;
        return self.fail(.GeometryError, "can't combine {s} and {s} geometry in one operation", .{ a.scriptName(), b.scriptName() });
    }

    /// Raises NotImplementedError unless `engine` has `feature` (see kernel.Feature).
    pub fn requireFeature(self: *VM, engine: geom.EngineType, feature: kernel.Feature) error{RuntimeError}!void {
        if (kernel.supports(engine, feature)) return;
        return self.fail(.NotImplementedError, error_kind.UNSUPPORTED_FMT, .{ engine.scriptName(), feature.describe() });
    }

    /// A boolean (or a plane's cut) of `handles`: their engine combines solids, and those
    /// with curved faces too when any has them (`curved_boolean`).
    pub fn requireBoolean(self: *VM, handles: []const geom.GeometryHandle) error{RuntimeError}!void {
        if (handles.len == 0) return;
        try self.requireFeature(handles[0].engine, .boolean);
        for (handles) |h| if (kernel.hasCurvedFaces(h)) try self.requireFeature(h.engine, .curved_boolean);
    }

    /// For a feature the result can do without (materials): warns, once per run, that
    /// `engine` lacks it, instead of dropping it silently.
    pub fn warnUnsupported(self: *VM, engine: geom.EngineType, feature: kernel.Feature) void {
        if (kernel.supports(engine, feature) or self.warned_features.contains(feature)) return;
        self.warned_features.insert(feature);
        self.warn("the {s} engine can't {s} yet, so this model is built without them; use engine: :manifold to keep them", .{ engine.scriptName(), feature.describe() });
    }

    /// Warns of something the run did that its author should know (a mesh mended, a feature
    /// the engine lacks): logged, unless errors are muted, and kept in `report` where the
    /// script is now, for a host to show beside the source. A warning there is no room to
    /// keep is only logged.
    pub fn warn(self: *VM, comptime fmt: []const u8, args: anytype) void {
        comptime checkMessageLayout(fmt);
        if (!self.mute_errors and self.host.warning_handler == null) log.warn(fmt, args);
        const message = std.fmt.allocPrint(self.allocator, fmt, args) catch return;
        if (self.host.warning_handler) |say| say(self, message);
        self.keepWarning(message);
    }

    /// Keeps `message` (owned, taken) as a warning where the code running now is: an imported
    /// module's in that module (its own lines), the script's in the script.
    pub fn keepWarning(self: *VM, message: []u8) void {
        const at = self.runningPlace();
        self.report.addWarningIn(self.allocator, message, at.position, at.module) catch {};
    }

    /// Where the code running now is: an imported module's in that module (its path in the
    /// project, borrowed, and its own lines), the script's in the script (module null).
    pub fn runningPlace(self: *const VM) struct { position: ?LinePosition, module: ?[]const u8 } {
        if (self.frames.items.len > 0) {
            const frame = &self.frames.items[self.frames.items.len - 1];
            if (frame.closure.function.namespace) |ns| if (ns.line_index != null) {
                return .{ .position = self.positionOf(frame), .module = ns.path };
            };
        }
        return .{ .position = self.currentPosition(), .module = null };
    }

    /// Keeps a warning a module gave when it ran (its import from the cache), where it gave
    /// it; one it placed at no module's code, where the script is now. Logged then, it isn't
    /// again.
    fn warnAgain(self: *VM, cached: parameters.CachedWarning) void {
        const owned = self.allocator.dupe(u8, cached.message) catch return;
        const module = cached.module orelse return self.report.addWarning(self.allocator, owned, self.currentPosition()) catch {};
        const position: ?LinePosition = if (cached.line > 0) .{ .line = cached.line, .column = cached.column } else null;
        self.report.addWarningIn(self.allocator, owned, position, module) catch {};
    }

    /// The settings in force (CAD.config / CAD.with_config).
    pub fn config(self: *const VM) EngineConfig {
        return self.dag_builder.settings(self.config_stack.items[self.config_stack.items.len - 1]);
    }

    /// The settings the Solid or Sketch `shape` was made under, which it is measured under
    /// too (a tolerance set after it doesn't change how it measures); the active ones for
    /// a shape with no node of its own.
    pub fn settingsOf(self: *const VM, shape: value.Value) EngineConfig {
        const node = if (shape.isCrossSection()) shape.asCrossSection().dag_idx else shape.asGeometry().dag_idx;
        if (node >= self.dag_builder.nodes.items.len) return self.config();
        return self.dag_builder.settings(self.dag_builder.nodes.items[node].settings);
    }

    /// Where the script is running, as a person counts it (1-based line and column): in its
    /// own code, so what an imported module's code does is placed at the script's import or
    /// call that ran it (the line index is the script's, and the module's offsets aren't in
    /// it). Null before it runs, or without the line index of its source.
    pub fn currentPosition(self: *const VM) ?LinePosition {
        const li = self.line_index orelse return null;
        const frame = self.innermostScriptFrame() orelse return null;
        const at = li.humanPosition(frame.sourceOffset() orelse return null);
        return .{ .line = at.line, .column = at.column };
    }

    /// Where `frame` is in its own file, an imported module's or the script's; null where that
    /// file's lines aren't known.
    pub fn positionOf(self: *const VM, frame: *const CallFrame) ?LinePosition {
        const own = if (frame.closure.function.namespace) |ns| (if (ns.line_index) |*li| li else null) else self.line_index;
        const li = own orelse return null;
        const at = li.humanPosition(frame.sourceOffset() orelse return null);
        return .{ .line = at.line, .column = at.column };
    }

    /// The innermost frame running the script's own code, not an imported module's.
    fn innermostScriptFrame(self: *const VM) ?*const CallFrame {
        var i = self.frames.items.len;
        while (i > 0) {
            i -= 1;
            const frame = &self.frames.items[i];
            if (frame.closure.function.namespace == null) return frame;
        }
        return null;
    }

    pub const LinePosition = run_report.LinePosition;

    /// Replaces the settings in force (CAD.config): geometry made from now on uses them.
    pub fn setConfig(self: *VM, settings: EngineConfig) !void {
        const id = try self.dag_builder.internSettings(settings);
        self.config_stack.items[self.config_stack.items.len - 1] = id;
        self.dag_builder.current_settings = id;
    }

    /// Puts `settings` in force until popConfig (CAD.with_config).
    pub fn pushConfig(self: *VM, settings: EngineConfig) !void {
        const id = try self.dag_builder.internSettings(settings);
        try self.config_stack.append(self.allocator, id);
        self.dag_builder.current_settings = id;
    }

    pub fn popConfig(self: *VM) void {
        std.debug.assert(self.config_stack.items.len > 1); // the base settings stay
        _ = self.config_stack.pop();
        self.dag_builder.current_settings = self.config_stack.items[self.config_stack.items.len - 1];
    }

    /// Every run, and every module it imports, builds on `engine`, the other settings the
    /// defaults until the script changes them: a host's whose format needs that engine
    /// (STEP, the B-Rep one). Before the run.
    pub fn setRunEngine(self: *VM, engine: geom.EngineType) !void {
        self.run_settings = try self.dag_builder.internSettings(.{ .engine = engine });
        self.restoreConfig(1, self.run_settings);
    }

    /// Puts the settings back as they were with `depth` entries on the stack, `in_force` the
    /// top one: before a module ran (executeImport), or before any run (resetRunOutput).
    fn restoreConfig(self: *VM, depth: usize, in_force: dag.SettingsId) void {
        self.config_stack.shrinkRetainingCapacity(depth);
        self.config_stack.items[depth - 1] = in_force;
        self.dag_builder.current_settings = in_force;
    }

    // --- JIT Materialization ---
    pub fn ensureConcrete(self: *VM, geometry: value.Value) !geom.GeometryHandle {
        std.debug.assert(geometry.isGeometry()); // a CrossSection goes to ensureConcreteCrossSection
        const geom_obj = geometry.asGeometry();
        if (geom_obj.isConcrete()) return geom_obj.cached_handle.?;
        if (!self.evaluates_geometry) return self.refuseEvaluation();

        // Do NOT mutate the ObjGeometry (geom_obj.cached_handle = handle)
        // The evaluated handle is now globally owned and managed by `vm.dag_cache`
        return try dag_evaluator.evaluateDAG(self, geom_obj.dag_idx);
    }

    /// The sketch's shape, borrowed from `cs_cache` as a solid's is from `dag_cache`.
    pub fn ensureConcreteCrossSection(self: *VM, val: value.Value) !geom.CrossSectionHandle {
        if (!val.isCrossSection()) return error.RuntimeError;
        if (!self.evaluates_geometry) return self.refuseEvaluation();
        return dag_evaluator.evaluateCrossSectionDAG(self, val.asCrossSection().dag_idx);
    }

    fn refuseEvaluation(self: *VM) error{RuntimeError} {
        return self.fail(.GeometryError, "this host builds shapes but doesn't evaluate them", .{});
    }

    pub fn captureUpvalue(self: *VM, local_ptr: *value.Value) !*value.ObjUpvalue {
        // Ensure the pointer is strictly within the VM's active stack memory
        std.debug.assert(@intFromPtr(local_ptr) >= @intFromPtr(self.stack.ptr));
        std.debug.assert(@intFromPtr(local_ptr) < @intFromPtr(self.stack.ptr + self.stack.len));

        var prev_upvalue: ?*value.ObjUpvalue = null;
        var upvalue = self.open_upvalues;

        // Search the linked list for an existing upvalue pointing to this exact stack slot
        while (upvalue != null and @intFromPtr(upvalue.?.location) > @intFromPtr(local_ptr)) {
            prev_upvalue = upvalue;
            upvalue = upvalue.?.next;
        }

        // If we found it, reuse it!
        if (upvalue != null and upvalue.?.location == local_ptr) {
            return upvalue.?;
        }

        // Delegate allocation and memory tracking entirely to the GC
        const created_upvalue = try self.gc.allocateUpvalue(self, local_ptr, upvalue);

        if (prev_upvalue == null) {
            self.open_upvalues = created_upvalue;
        } else {
            prev_upvalue.?.next = created_upvalue;
        }

        return created_upvalue;
    }

    // Add the Scope Closing algorithm
    pub fn closeUpvalues(self: *VM, last_stack_slot: *value.Value) void {
        while (self.open_upvalues != null and @intFromPtr(self.open_upvalues.?.location) >= @intFromPtr(last_stack_slot)) {
            var upvalue = self.open_upvalues.?;
            // Ensure the location we are closing actually belongs to the VM stack!
            std.debug.assert(@intFromPtr(upvalue.location) >= @intFromPtr(self.stack.ptr));
            std.debug.assert(@intFromPtr(upvalue.location) < @intFromPtr(self.stack.ptr + self.stack.len));

            upvalue.closed = upvalue.location.*; // Move from Stack -> Heap
            upvalue.location = &upvalue.closed; // Repoint to internal field
            self.open_upvalues = upvalue.next; // Unlink from active list
        }
    }

    pub fn findMethod(self: *VM, class: *value.ObjClass, name: value.Value) ?value.Value {
        _ = self;
        var current: ?*value.ObjClass = class;
        while (current) |c| {
            if (c.methods.get(name)) |method| return method;

            // Check mixins (in reverse order, so latest included takes precedence)
            var i: usize = c.included_modules.items.len;
            while (i > 0) {
                i -= 1;
                const mod = c.included_modules.items[i];
                if (mod.methods.get(name)) |method| return method;
            }

            current = c.superclass;
        }
        return null;
    }

    pub fn findClassMethod(self: *VM, class: *value.ObjClass, name: value.Value) ?value.Value {
        _ = self;
        var current: ?*value.ObjClass = class;
        while (current) |c| {
            if (c.class_methods.get(name)) |method| return method;
            current = c.superclass;
        }
        return null;
    }

    /// Lays out the frame of `closure` over the `provided_args_in` positional arguments
    /// above `base_slot`: pads or trims them to the positional parameters (packing a splat),
    /// then adds the keyword Map slot (when the function declares keywords; `kwargs_opt` is
    /// the call's Map) and the block slot. The Map used to be found by looking at the last
    /// argument, so a Map passed positionally landed in a later parameter's slot.
    fn padClosureFrame(self: *VM, closure: *value.ObjClosure, provided_args_in: usize, base_slot: usize, kwargs_opt: ?value.Value, block_val_opt: ?value.Value) callconv(RELEASE_INLINE) !void {
        var provided_args = provided_args_in;
        const expected_args = closure.function.arity - @intFromBool(closure.function.has_kwargs);
        // A splat parameter takes whatever is left, possibly nothing, so its slot is never
        // padded: `def g(*rest)` called with no arguments gets `[]`, not `[nil]`.
        const padded_args = if (closure.function.splat_pos != null) expected_args - 1 else expected_args;

        // Pad missing arguments or trim excess
        if (provided_args < padded_args) {
            const missing = padded_args - provided_args;
            try self.ensureStackCapacity(self.stack_top + missing);
            for (0..missing) |_| self.push(value.Value.initNil());
            provided_args = padded_args;
        } else if (provided_args > expected_args and closure.function.splat_pos == null) {
            const excess = provided_args - expected_args;
            self.popAndRelease(excess);
            provided_args = expected_args;
        }

        // Safely Pack Splat Arguments in-place
        if (closure.function.splat_pos) |splat_pos| {
            const fixed_arity = splat_pos;
            const trailing_arity = expected_args - fixed_arity - 1;
            const splat_size = provided_args - fixed_arity - trailing_arity;
            // An empty splat still takes a slot, shifting the trailing arguments up by one.
            try self.ensureStackCapacity(base_slot + 1 + fixed_arity + 1 + trailing_arity + 3);

            // The caller popped the keyword Map and the block into Zig locals, which the
            // collector can't see: they are rooted here while the Array is allocated, then
            // the Array is rooted while its storage is (the GC swept the block, and `yield`
            // found none).
            if (kwargs_opt) |kwargs| self.push(kwargs);
            if (block_val_opt) |block_val| self.push(block_val);
            const arr_obj = try self.gc.allocateArray(self);
            const arr_val = value.Value.initObj(&arr_obj.obj);
            self.push(arr_val);
            try arr_obj.items.ensureTotalCapacity(self.gc.trackingAllocator(), splat_size);
            _ = self.pop();
            if (block_val_opt != null) _ = self.pop();
            if (kwargs_opt != null) _ = self.pop();

            const start_idx = base_slot + 1 + fixed_arity;
            for (0..splat_size) |i| {
                const item = self.stack[start_idx + i];
                arr_obj.items.appendAssumeCapacity(item);
            }

            if (splat_size != 1 and trailing_arity > 0) {
                std.debug.assert(start_idx + 1 + trailing_arity <= self.stack.len);
                std.debug.assert(start_idx + splat_size + trailing_arity <= self.stack.len);

                @memmove(self.stack[start_idx + 1 .. start_idx + 1 + trailing_arity], self.stack[start_idx + splat_size .. start_idx + splat_size + trailing_arity]);
            }

            self.stack[start_idx] = arr_val;
            self.stack_top = start_idx + 1 + trailing_arity;
        }

        // The keyword Map slot, then the implicit block slot
        try self.ensureStackCapacity(self.stack_top + 2);
        if (closure.function.has_kwargs) self.push(kwargs_opt orelse value.Value.initNil());
        if (block_val_opt) |block_val| {
            self.push(block_val);
        } else {
            self.push(value.Value.initNil());
        }

        // Pad Virtual Local Slots perfectly
        const total_locals = closure.function.local_count;
        const current_frame_size = self.stack_top - base_slot;
        const locals_to_pad = if (total_locals > current_frame_size) total_locals - current_frame_size else 0;
        try self.reserveFrame(closure.function, locals_to_pad);
        for (0..locals_to_pad) |_| self.push(value.Value.initNil());
    }

    /// Makes room for a frame of `function` about to start, past its `locals_to_pad`: the
    /// deepest the compiler saw its code push (max_stack_slots), plus NATIVE_STACK_RESERVE
    /// for the natives it calls. With that reserved up front, running out of memory is an
    /// error here instead of a panic in `push`.
    fn reserveFrame(self: *VM, function: *value.ObjFunction, locals_to_pad: usize) !void {
        const exec_chunk: *chunk.Chunk = @ptrCast(@alignCast(function.chunk.?));
        self.ensureStackCapacity(self.stack_top + locals_to_pad + exec_chunk.max_stack_slots + NATIVE_STACK_RESERVE) catch |err| {
            self.runtimeError("Fatal: out of memory growing the VM stack.", .{});
            return err;
        };
    }

    /// `has_block`: the last of the `arg_count` arguments is the call's block (see
    /// chunk.CallFlags); a trailing lambda without it is an ordinary argument.
    /// `has_kwargs`: the argument before the block is the call's keyword Map.
    pub fn dispatchClosure(self: *VM, closure: *value.ObjClosure, arg_count: usize, base_slot: usize, is_constructor: bool, has_block: bool, has_kwargs: bool) InterpretResult {
        if (self.plainFrame(closure, arg_count, base_slot, is_constructor, has_block, has_kwargs)) return .ok;
        if (self.frames.items.len >= self.max_call_frames) {
            self.runtimeError("Call stack overflow: deeper than {d} calls (a recursion that never ends?).", .{self.max_call_frames});
            return .runtime_error;
        }
        self.frames.ensureUnusedCapacity(self.allocator, 1) catch |err| return self.allocationFailed(err);

        var provided_args = arg_count;
        var block_val: ?value.Value = null;
        var kwargs: ?value.Value = null;

        if (has_block) {
            block_val = self.pop();
            provided_args -= 1;
        }
        if (has_kwargs) {
            kwargs = self.pop();
            provided_args -= 1;
        }

        const func = closure.function;
        if (kwargs != null and !func.has_kwargs) {
            return self.raiseError(.ArgumentError, "{s} takes no keyword arguments", .{self.closureName(closure)});
        }
        // A def takes the arguments it declares; a block or lambda is lenient (missing
        // ones are nil, extra ones dropped), as documented.
        if (func.is_method) if (self.arityError(closure, provided_args)) |res| return res;
        if (func.is_method and func.has_kwargs) if (self.keywordError(closure, kwargs)) |res| return res;

        // Execute unified padding logic
        self.padClosureFrame(closure, provided_args, base_slot, kwargs, block_val) catch |err| return self.allocationFailed(err);

        if (self.profiler) |p| {
            p.enterFrame(self.closureName(closure)) catch |err| {
                log.err("Profiler error: {}", .{err});
            };
        }

        self.frames.appendAssumeCapacity(.{
            .closure = closure,
            .ip = 0,
            .base_slot = base_slot,
            .is_constructor = is_constructor,
        });
        return .ok;
    }

    /// The frame of the commonest call, made in one step: exactly the positional arguments
    /// the closure declares, no block, no keywords given or taken, no splat, no profiler.
    /// What dispatchClosure's checks and padClosureFrame would do comes to this: the block
    /// slot, the locals as nil, and room for the frame reserved once. False when the call is
    /// not one of these, or something would fail (too deep, out of memory), for
    /// dispatchClosure to make and report.
    fn plainFrame(self: *VM, closure: *value.ObjClosure, arg_count: usize, base_slot: usize, is_constructor: bool, has_block: bool, has_kwargs: bool) callconv(RELEASE_INLINE) bool {
        const func = closure.function;
        if (has_block or has_kwargs or func.has_kwargs or func.splat_pos != null or arg_count != func.arity) return false;
        if (self.profiler != null or self.frames.items.len >= self.max_call_frames or self.frames.items.len == self.frames.capacity) return false;
        std.debug.assert(self.stack_top == base_slot + 1 + arg_count);
        const exec_chunk: *chunk.Chunk = @ptrCast(@alignCast(func.chunk.?));
        // Slot 0, the arguments and the block slot are there; the locals past them padded
        const frame_size = arg_count + 2;
        const locals_to_pad = if (func.local_count > frame_size) func.local_count - frame_size else 0;
        self.ensureStackCapacity(self.stack_top + 1 + locals_to_pad + exec_chunk.max_stack_slots + NATIVE_STACK_RESERVE) catch return false;
        // A loop, not @memset: for the slot or two a call pads, memset is a libc call
        for (self.stack[self.stack_top..][0 .. 1 + locals_to_pad]) |*slot| slot.* = value.Value.initNil();
        self.stack_top += 1 + locals_to_pad;
        self.frames.appendAssumeCapacity(.{
            .closure = closure,
            .ip = 0,
            .base_slot = base_slot,
            .is_constructor = is_constructor,
        });
        return true;
    }

    pub fn callClosureSync(self: *VM, closure: *value.ObjClosure, args: []const value.Value) !value.Value {
        return self.callClosureWith(closure, value.Value.initObj(&closure.obj), args, false);
    }

    /// Calls a method (`to_s` for display) on `receiver` and runs it to completion.
    pub fn callMethodSync(self: *VM, receiver: value.Value, method: *value.ObjClosure, args: []const value.Value) !value.Value {
        return self.callClosureWith(method, receiver, args, false);
    }

    /// Whether one more run may not nest (MAX_NESTED_RUNS); reports the overflow if so.
    fn nestedRunsExhausted(self: *VM) bool {
        if (self.run_depth < MAX_NESTED_RUNS) return false;
        self.runtimeError("Call stack overflow: deeper than {d} calls nested in built-ins (a recursion that never ends?).", .{MAX_NESTED_RUNS});
        return true;
    }

    /// callClosureSync with the frame's slot 0 (`self_val`: the closure itself for a block
    /// or lambda, the receiver for a method) and `has_kwargs`, which says the last of
    /// `args` is the call's keyword Map (a `yield x, key: v`) for the keyword slot.
    fn callClosureWith(self: *VM, closure: *value.ObjClosure, self_val: value.Value, args: []const value.Value, has_kwargs: bool) !value.Value {
        // Both overflows end the run, as in dispatchClosure: error.RuntimeError would have
        // been a rescuable error, after the message reportError logs for a fatal one.
        if (self.frames.items.len >= self.max_call_frames) {
            self.runtimeError("Call stack overflow: deeper than {d} calls (a recursion that never ends?).", .{self.max_call_frames});
            return error.FatalError;
        }
        if (self.nestedRunsExhausted()) return error.FatalError;
        try self.frames.ensureUnusedCapacity(self.allocator, 1);

        const target_depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        const given = if (has_kwargs) args[0 .. args.len - 1] else args;
        const kwargs: ?value.Value = if (has_kwargs) args[args.len - 1] else null;
        const expected_args = closure.function.arity;

        // `args` may lie in the stack, which growing it moves: found again after it grows, and
        // moved as by memmove, as they may lie where the frame goes too. (Copying them aside
        // first took a buffer of MAX_ARGS values, which a safe build filled with 0xAA on each
        // call: `each` ran 2.7 times as long as in ReleaseFast.)
        std.debug.assert(given.len <= limits.MAX_ARGS);
        const stack_start = @intFromPtr(self.stack.ptr);
        const in_stack = @intFromPtr(given.ptr) >= stack_start and @intFromPtr(given.ptr) < stack_start + self.stack.len * @sizeOf(value.Value);
        const offset = if (in_stack) (@intFromPtr(given.ptr) - stack_start) / @sizeOf(value.Value) else 0;
        // Ensure stack capacity for closure, args, padded nils, the keyword Map and the implicit null block
        const total_pushes = 1 + @max(given.len, expected_args) + 2;
        try self.ensureStackCapacity(self.stack_top + total_pushes);
        const positional = if (in_stack) self.stack[offset..][0..given.len] else given;

        const base_slot = self.stack_top; // Record where slot 0 lands exactly
        @memmove(self.stack[base_slot + 1 ..][0..positional.len], positional);
        self.stack[base_slot] = self_val;
        self.stack_top = base_slot + 1 + positional.len;

        // A sync call passes no block; the keyword Map stays rooted in the caller's args
        try self.padClosureFrame(closure, positional.len, base_slot, kwargs, null);

        if (self.profiler) |p| {
            const func_name = if (closure.function.name) |n| n.chars else "block";
            p.enterFrame(func_name) catch |err| {
                log.err("Profiler error: {}", .{err});
            };
        }

        try self.frames.append(self.allocator, .{
            .closure = closure,
            .ip = 0,
            .base_slot = base_slot,
        });

        const res = self.runUntil(target_depth);

        // --- SAFE RE-ENTRANT UNWINDING ---
        if (res == .execution_limit_exceeded) return error.ExecutionLimitExceeded;
        if (res == .block_break) return error.BlockBreak;
        if (res == .runtime_error) return error.FatalError;

        // A rescue OUTSIDE this call caught an exception and unwound past us. The stack
        // height can't tell: a handler whose region starts at our base slot leaves exactly
        // one value (the error) there, like a normal return. The throw's target can.
        if (self.unwoundPast(throw_seq, target_depth)) return error.Unwind;

        if (res != .ok) return error.FatalError;

        return self.pop();
    }

    pub fn allocateCrossSection(self: *VM, dag_idx: u32) !value.Value {
        const cs_obj = try self.gc.allocateCrossSection(self, dag_idx);
        return value.Value.initCrossSection(cs_obj);
    }

    /// A Path of a copy of `segments` from `start`, with `name` (rooted by the caller) and
    /// `material_id`.
    pub fn allocatePath(self: *VM, start: [2]f64, segments: []const path_mod.Segment, name: ?*value.ObjString, material_id: ?u32) !value.Value {
        const owned = try self.gc.trackingAllocator().dupe(path_mod.Segment, segments);
        errdefer self.gc.trackingAllocator().free(owned);
        const obj = try self.gc.allocatePath(self, start, owned, name, material_id);
        return value.Value.initObj(&obj.obj);
    }

    // --- Shared Execution Helpers ---
    /// `==`, also behind `contains?` and `case`/`when`: Numbers by value, Arrays, Maps and
    /// Ranges by content (a Map's order doesn't matter), everything else by identity
    /// (Strings and Symbols are interned, so identity is content). Arrays and Maps
    /// compared by identity before, so `[1] == [1]` was false.
    pub fn valuesEqual(self: *VM, a: value.Value, b: value.Value) bool {
        _ = self;
        return value.contentEqual(a, b);
    }

    /// What `object` holds under `key`, a String or the Symbol of the same name (its keys
    /// are Strings); null when it holds nothing there. error.WrongType for any other key.
    /// The String of a Symbol is looked up, not made: a name never interned is no key.
    pub fn jsonObjectGet(self: *VM, object: *value.ObjJsonObject, key: value.Value) error{WrongType}!?value.Value {
        const name: value.Value = if (key.isString())
            key
        else if (key.isSymbol())
            value.Value.initObj(&(self.strings.get(key.asSymbol().chars) orelse return null).obj)
        else
            return error.WrongType;
        return object.map.get(name);
    }

    pub fn findMapKey(self: *VM, map: *value.ObjMap, key: value.Value) ?usize {
        _ = self;
        return map.table.getIndex(key);
    }

    /// The i64 a number stands for in a bitwise op (truncated toward zero), or null
    /// when it is NaN, infinite or outside i64.
    fn bitwiseOperand(num: f64) ?i64 {
        if (!std.math.isFinite(num) or num < -I64_FLOAT_BOUND or num >= I64_FLOAT_BOUND) return null;
        return @intFromFloat(num);
    }

    fn executeBinaryArithmetic(self: *VM, op: chunk.OpCode) InterpretResult {
        const b_val = self.pop();
        const a_val = self.pop();
        if (a_val.isNumber() and b_val.isNumber()) {
            const a_num = a_val.asNumber();
            const b_num = b_val.asNumber();
            if (op == .op_add or op == .op_subtract) {
                return self.pushArithmetic(op, a_num, b_num, if (op == .op_add) a_num + b_num else a_num - b_num);
            }

            // @intFromFloat is illegal for NaN/inf/out-of-range operands, so bitwise
            // operands must be checked first; fractions still truncate toward zero.
            const a_int = bitwiseOperand(a_num) orelse
                return self.raiseError(.RangeError, "Bitwise operand {f} is not a finite 64-bit integer.", .{value.fmtNumber(a_num)});
            const b_int = bitwiseOperand(b_num) orelse
                return self.raiseError(.RangeError, "Bitwise operand {f} is not a finite 64-bit integer.", .{value.fmtNumber(b_num)});

            const res: i64 = switch (op) {
                .op_bitwise_and => a_int & b_int,
                .op_bitwise_or => a_int | b_int,
                .op_bitwise_xor => a_int ^ b_int,
                .op_shift_left, .op_shift_right => blk: {
                    if (b_int < 0 or b_int >= BITWISE_INT_BITS) {
                        return self.raiseError(.RangeError, "Shift count {d} is outside 0..{d}.", .{ b_int, BITWISE_INT_BITS - 1 });
                    }
                    const count: std.math.Log2Int(i64) = @intCast(b_int);
                    // `<<` wraps bits shifted out of the top; `>>` is arithmetic (sign-filling)
                    break :blk if (op == .op_shift_left) a_int << count else a_int >> count;
                },
                else => unreachable,
            };

            self.push(value.Value.initNumber(@floatFromInt(res)));
            return .ok;
        } else if (op == .op_add and a_val.isString() and b_val.isString()) {
            const a_str = a_val.asString().chars;
            const b_str = b_val.asString().chars;

            // --- DOD: Stack buffer for string concats <= 1KB ---
            const total_len = a_str.len + b_str.len;
            // SAFETY: Unconditionally initialized by string allocation before any subsequent reads
            var str_val: value.Value = undefined;

            if (total_len <= MAX_STACK_STRING_LEN) {
                var stack_buf: [MAX_STACK_STRING_LEN]u8 = undefined;
                @memcpy(stack_buf[0..a_str.len], a_str);
                @memcpy(stack_buf[a_str.len..total_len], b_str);
                str_val = self.allocateString(stack_buf[0..total_len]) catch |err| return self.allocationFailed(err);
            } else {
                // Joined once, in the GC's tracked memory, and taken as the string: it was
                // joined in a scratch buffer, copied again, and hashed three times
                const joined = self.gc.trackingAllocator().alloc(u8, total_len) catch |err| return self.allocationFailed(err);
                @memcpy(joined[0..a_str.len], a_str);
                @memcpy(joined[a_str.len..total_len], b_str);
                str_val = self.allocateStringTakeOwnership(joined) catch |err| return self.allocationFailed(err);
            }

            self.push(str_val);
            return .ok;
        } else if (op == .op_add and a_val.isArray() and b_val.isArray()) {
            self.push(a_val);
            self.push(b_val);

            const a_arr = a_val.asArray();
            const b_arr = b_val.asArray();
            const new_arr = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
            const new_val = value.Value.initObj(&new_arr.obj);

            new_arr.items.ensureTotalCapacity(self.gc.trackingAllocator(), a_arr.items.items.len + b_arr.items.items.len) catch |err| return self.allocationFailed(err);
            new_arr.items.appendSliceAssumeCapacity(a_arr.items.items);
            new_arr.items.appendSliceAssumeCapacity(b_arr.items.items);

            // Un-root the old arrays and push the new one
            _ = self.pop(); // Pop b_val
            _ = self.pop(); // Pop a_val
            self.push(new_val);
            return .ok;
        }
        return self.binaryOnHost(op, a_val, b_val);
    }

    /// `a op b` (both off the stack) by the host's binary handler (Host.binary_handler:
    /// booleans of shapes, a Path join, a String's `%`, an Array's `-`), its result pushed;
    /// operands it doesn't combine, or no handler, are the operator's TypeError.
    fn binaryOnHost(self: *VM, op: chunk.OpCode, a_val: value.Value, b_val: value.Value) InterpretResult {
        if (a_val.isInstance()) if (self.instanceComparison(op, a_val, b_val)) |res| return res;
        const handler = self.host.binary_handler orelse return self.operandError(op, a_val, b_val);
        // A handler may raise an error of its own (a join of paths that don't meet),
        // which has been thrown by the time it fails
        const depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        // The operands back on the stack while the handler runs, as a native's arguments
        // are: an allocation in it may collect, and nothing else roots them
        self.push(a_val);
        self.push(b_val);
        const result = handler(self, op, a_val, b_val) catch |err| {
            if (err == error.UnsupportedOperands) {
                self.stack_top -= 2;
                return self.operandError(op, a_val, b_val);
            }
            return self.nativeFailure(operatorSymbol(op), err, throw_seq, depth);
        };
        self.stack_top -= 2;
        self.push(result);
        return .ok;
    }

    fn executeNumericBinary(self: *VM, op: chunk.OpCode) callconv(RELEASE_INLINE) InterpretResult {
        const b = self.pop();
        const a = self.pop();
        if (!a.isNumber() or !b.isNumber()) return self.binaryOnHost(op, a, b);
        const nums = .{ a.asNumber(), b.asNumber() };
        switch (op) {
            .op_multiply => return self.pushArithmetic(op, nums[0], nums[1], nums[0] * nums[1]),
            .op_divide => {
                if (nums[1] == 0.0) return self.raiseError(.ZeroDivisionError, "Division by zero.", .{});
                return self.pushArithmetic(op, nums[0], nums[1], nums[0] / nums[1]);
            },
            .op_modulo => {
                if (nums[1] == 0.0) return self.raiseError(.ZeroDivisionError, "Modulo by zero.", .{});
                // Out of line: inlined, its integer path slowed the loop's other instructions
                return self.pushArithmetic(op, nums[0], nums[1], @call(.never_inline, value.flooredMod, .{ nums[0], nums[1] }));
            },
            .op_exponent => return self.pushArithmetic(op, nums[0], nums[1], std.math.pow(f64, nums[0], nums[1])),
            .op_less => self.push(value.Value.initBool(nums[0] < nums[1])),
            .op_greater => self.push(value.Value.initBool(nums[0] > nums[1])),
            .op_less_equal => self.push(value.Value.initBool(nums[0] <= nums[1])),
            .op_greater_equal => self.push(value.Value.initBool(nums[0] >= nums[1])),
            else => unreachable,
        }
        return .ok;
    }

    /// Imports a module: from the cache, or read, compiled by the host (Host.compile_module), verified, run and cached.
    /// Null to go on to the next instruction; a result is runLoop's to return.
    fn executeImport(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) ?InterpretResult {
        const path_idx = self.readOperand(exec_chunk, frame, is_wide);
        const path_val = exec_chunk.constants.items[path_idx];
        const path_str = path_val.asString().chars;

        // 1. Check Module Cache: its code doesn't run again, but its parameters are declared
        // and its warnings given, here
        if (self.modules.getPtr(path_str)) |cached| {
            for (cached.params.items) |param| self.declareParam(param) catch |err| return self.allocationFailed(err);
            for (cached.warnings.items) |w| self.warnAgain(w);
            // The parts it named, where it named them: its code doesn't run to name them
            for (cached.part_sources.items) |named| {
                const position: ?LinePosition = if (named.line > 0) .{ .line = named.line, .column = named.column } else null;
                self.report.nameAt(self.allocator, named.message, position, named.module) catch {};
            }
            self.push(cached.exports);
            return null;
        }
        if (self.loading_modules.contains(path_str)) {
            if (self.raiseError(.ImportError, "Circular dependency detected for '{s}'", .{path_str}) != .ok) return .runtime_error;
            return null;
        }

        // 2. Fetch from VFS
        const source = self.vfs.readFile(self.allocator, path_str) catch |err| {
            if (self.raiseError(.ImportError, "could not read module '{s}': {s}", .{ path_str, @errorName(err) }) != .ok) return .runtime_error;
            return null;
        };
        defer self.allocator.free(source);

        // --- IMPORT DEPTH LIMIT ---
        if (self.import_depth >= MAX_IMPORT_DEPTH) {
            if (self.raiseError(.ImportError, "Maximum import depth of 64 exceeded", .{}) != .ok) return .runtime_error;
            return null;
        }
        self.import_depth += 1;
        defer self.import_depth -= 1;

        // 3. Compile it into its own top-level scope: its variables, defs and
        // classes live there, and only exported names reach the importer.
        const namespace = self.newModuleNamespace(path_str) catch |err| return self.allocationFailed(err);
        namespace.pinned = true;
        defer namespace.pinned = false;
        const compile_module = self.host.compile_module orelse {
            if (self.raiseError(.ImportError, "this host can't compile modules, so '{s}' can't be imported", .{path_str}) != .ok) return .runtime_error;
            return null;
        };
        const caller_depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        const heap_chunk = compile_module(self, path_str, source, namespace) catch {
            if (self.alreadyThrown(throw_seq, caller_depth)) |res| {
                if (res != .ok) return res;
                return null;
            }
            return .runtime_error;
        };
        // `errdefer` never fires here (this function returns InterpretResult, not an
        // error union), so ownership is tracked explicitly until a function owns the chunk.
        var chunk_owned_by_func = false;
        defer if (!chunk_owned_by_func) {
            heap_chunk.free(self.allocator);
            self.allocator.destroy(heap_chunk);
        };

        if (!self.verifyBytecode(heap_chunk)) {
            if (self.raiseError(.ImportError, "Invalid bytecode for '{s}'", .{path_str}) != .ok) return .runtime_error;
            return null;
        }

        // 5. Setup Closure
        const func = self.gc.allocateFunction(self) catch |err| return self.allocationFailed(err);
        func.chunk = heap_chunk;
        func.owns_chunk = true;
        func.local_count = heap_chunk.local_count;
        func.namespace = namespace;
        chunk_owned_by_func = true; // freed with func by the GC from here on

        // Root func while allocateClosure may collect
        self.push(value.Value.initObj(&func.obj));
        // Its constants are marked through func from here on. Left in the registry of chunks
        // being compiled, whose constants are roots, it kept a module's `def`s, and through
        // their `self` (the module's script closure) func and the chunk again: nothing a
        // module made was ever collected
        heap_chunk.untrack();
        const closure = self.gc.allocateClosure(self, func) catch |err| return self.allocationFailed(err);
        _ = self.pop();

        // --- CIRCULAR DEPENDENCY: the import in progress. (A nil in the cache
        // used to mark it, so a module whose value is nil, one ending in a def or
        // a puts, was "circular" the second time it was imported.)
        self.loading_modules.put(self.allocator, path_str, {}) catch |err| return self.allocationFailed(err);
        defer _ = self.loading_modules.remove(path_str);

        // A script of its own: it starts with a run's settings, and those it puts in force
        // (CAD.config) end with it. The importer's reached it, and its own the importer,
        // when it ran, and not when it came from the cache.
        const settings_depth = self.config_stack.items.len;
        const settings_in_force = self.config_stack.items[settings_depth - 1];
        self.config_stack.append(self.allocator, self.run_settings) catch |err| return self.allocationFailed(err);
        self.dag_builder.current_settings = self.run_settings;
        defer self.restoreConfig(settings_depth, settings_in_force);

        // 6. Execute synchronously, noting where the parameters it declares and the warnings
        // it gives begin
        const import_depth = self.frames.items.len;
        const declared_from = self.param_declarations.items.len;
        const warned_from = self.report.warnings.items.len;
        // The module's own value is no part of what it gives: its exports are
        _ = self.callClosureSync(closure, &[_]value.Value{}) catch |err| {
            if (err == error.ExecutionLimitExceeded) return .execution_limit_exceeded;
            if (err == error.Unwind) {
                // Stack unwound by an exception raised inside the module; resume at the handler
                self.restoreAfterUnwind(import_depth);
                return null;
            }
            return .runtime_error;
        };

        // What the module exports, built by its export statements. One that exports nothing
        // gives none: its last value was given instead, so a name taken from it failed as
        // a method of that value ("Method 'x' not found on receiver").
        var final_res: value.Value = undefined;
        if (namespace.globals.get("__exports__")) |exp_mod| {
            final_res = exp_mod;
            namespace.remove(self.allocator, "__exports__");
            self.globalsChanged();
        } else {
            const none = self.gc.allocateModule(self, (self.staticString("exports") catch |err| return self.allocationFailed(err)).asString()) catch |err| return self.allocationFailed(err);
            final_res = value.Value.initObj(&none.obj);
        }
        if (final_res.isModule()) final_res.asModule().exports_of = path_val.asString();

        // 7. Cache the actual finalized module and yield result
        self.cacheModule(path_str, final_res, declared_from, warned_from) catch |err| return self.allocationFailed(err);
        self.push(final_res);
        return null;
    }

    /// `receiver.name`: an instance field, a reader method called, a module or class member, or a method of a value class.
    /// Null to go on to the next instruction; a result is runLoop's to return.
    fn executeGetProperty(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) callconv(RELEASE_INLINE) ?InterpretResult {
        const name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const name_str = name_val.asString().chars;
        const ic = self.readInlineCache(exec_chunk, frame);
        const receiver = self.stack[self.stack_top - 1];

        if (receiver.isInstance()) {
            const instance = receiver.asInstance();

            // A method comes before a field of its name, as where the read is written as a call:
            // `part.size += 1` read the field past the class's own `size`, a private one too
            self.refreshInlineCache(ic);
            if (ic.fieldOffset(instance.class)) |idx| {
                self.stack[self.stack_top - 1] = if (idx < instance.fields.items.len) instance.fields.items[idx] else value.Value.initNil();
                return null;
            }

            // A reader is called (`q.p ||= 6` read the attr_accessor's reader as a value, a
            // truthy method object, and kept it). The site's cache remembers the method, as a
            // call site's does: without it every read walked the class chain and tried the
            // private name.
            const resolved = self.findMethodWithPrivacy(instance.class, name_val, ic);
            if (resolved.method) |method_val| {
                // A read is a call of the reader, and private as a call is: `obj.secret ||= 5`
                // and `obj.secret += 1` read it from anywhere
                if (resolved.is_private and !self.privateCallAllowed(frame, receiver)) {
                    if (self.raiseError(.NoMethodError, "private method '{s}' called.", .{name_str}) != .ok) return .runtime_error;
                    return null;
                }
                if (method_val.isNative()) {
                    const res = self.executeNative(method_val.asNative(), 0, self.stack_top - 1, false);
                    if (res != .ok) return res;
                    return null;
                }
                if (!method_val.isClosure()) {
                    if (self.raiseError(.TypeError, "'{s}' is not callable", .{name_str}) != .ok) return .runtime_error;
                    return null;
                }
                const depth = self.frames.items.len;
                const read = self.callMethodSync(receiver, method_val.asClosure(), &.{}) catch |err| {
                    if (err == error.ExecutionLimitExceeded) return .execution_limit_exceeded;
                    if (err == error.Unwind) {
                        self.restoreAfterUnwind(depth);
                        return null;
                    }
                    return .runtime_error;
                };
                self.stack[self.stack_top - 1] = read;
                return null;
            }

            // No such method: the field, or nil where it was never set
            self.stack[self.stack_top - 1] = self.getPropertyCached(instance, name_val, ic) orelse value.Value.initNil();
            return null;
        } else if (receiver.isModule()) {
            const mod = receiver.asModule();
            if (mod.methods.get(name_val)) |val| {
                self.stack[self.stack_top - 1] = val;
                return null;
            }
            const names = self.listNames(mod.methods.keys());
            const raised = if (mod.exports_of) |file|
                self.raiseError(.NameError, "{s} exports no '{s}' ({s}{s})", .{ file.chars, name_str, if (names.len > 0) "it exports: " else "it exports nothing", names })
            else
                self.raiseError(.NameError, "module {s} has no member '{s}' ({s}{s})", .{ mod.name.chars, name_str, if (names.len > 0) "its members: " else "it has none", names });
            if (raised != .ok) return .runtime_error;
            return null;
        } else if (receiver.isClass()) {
            const cls = receiver.asClass();
            if (cls.class_fields.get(name_val)) |val| {
                self.stack[self.stack_top - 1] = val;
                return null;
            }
            if (self.raiseError(.NameError, "Undefined class member '{s}'.", .{name_str}) != .ok) return .runtime_error;
            return null;
        } else if (self.getClass(receiver)) |class| {
            if (self.findMethodWithPrivacy(class, name_val, null).method) |method_val| {
                self.stack[self.stack_top - 1] = method_val;
                return null;
            }
            if (self.raiseError(.NoMethodError, "Method '{s}' not found on receiver.", .{name_str}) != .ok) return .runtime_error;
            return null;
        }

        if (self.raiseError(.TypeError, "Only instances have properties.", .{}) != .ok) return .runtime_error;
        return null;
    }

    /// `super(...)`: the running method of the class above the one that defines it, on the same receiver.
    /// Null to go on to the next instruction; a result is runLoop's to return.
    fn executeSuperInvoke(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, target_depth: usize) ?InterpretResult {
        const raw_count = exec_chunk.code.items[frame.ip];
        const flags: chunk.CallFlags = @bitCast(exec_chunk.code.items[frame.ip + 1]);
        frame.ip += 2;

        const base_slot = self.stack_top - 1 - raw_count;
        const call = self.prepareCallArgs(base_slot, raw_count, flags) catch |err| {
            if (self.callArgsError(err) != .ok) return .runtime_error;
            return null;
        };
        const arg_count = call.count;

        // The method this code belongs to, through blocks (the compiler rejects super
        // outside a def, so it exists).
        const home = homeMethod(frame) orelse return self.raiseError(.TypeError, "super can only be called inside a method", .{});
        const method_name_str = if (home.function.name) |n| n.chars else "";
        const method_name_val = if (home.function.name) |n| value.Value.initObj(&n.obj) else self.allocateString("") catch |err| return self.allocationFailed(err);

        const receiver = self.stack[base_slot];

        if (receiver.isInstance()) {
            const instance = receiver.asInstance();
            // From above the class that defines the running method, not the receiver's
            // class: with C < B < A, B#foo's super on a C found B#foo again, forever.
            const defining = home.home_class orelse instance.class;
            const superclass = defining.superclass orelse {
                return self.raiseError(.RuntimeError, "No superclass exists for receiver.", .{});
            };

            // Use new Privacy Resolution Helper
            const resolved = self.findMethodWithPrivacy(superclass, method_name_val, null);

            if (resolved.method) |m_val| {
                if (m_val.isClosure()) {
                    const res = self.dispatchClosure(m_val.asClosure(), arg_count, base_slot, false, call.has_block, call.has_kwargs);
                    if (res != .ok) return res;
                    return null;
                } else if (m_val.isNative()) {
                    const res = self.executeNative(m_val.asNative(), arg_count, base_slot, call.has_block);
                    if (self.afterCall(res, target_depth)) |out| return out;
                    return null;
                } else {
                    if (self.raiseError(.RuntimeError, "Superclass method '{s}' is not callable.", .{method_name_str}) != .ok) return .runtime_error;
                    return null;
                }
            }

            if (self.raiseError(.NoMethodError, "Superclass method '{s}' not found.", .{method_name_str}) != .ok) return .runtime_error;
            return null;
        }

        if (self.raiseError(.TypeError, "super can only be called on instances.", .{}) != .ok) return .runtime_error;
        return null;
    }

    /// `yield(...)`: calls the block of the method the code is in.
    /// Null to go on to the next instruction; a result is runLoop's to return.
    fn executeYield(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, target_depth: usize) ?InterpretResult {
        const raw_count = exec_chunk.code.items[frame.ip];
        const flags: chunk.CallFlags = @bitCast(exec_chunk.code.items[frame.ip + 1]);
        frame.ip += 2;
        const yield_call = self.prepareCallArgs(self.stack_top - 1 - raw_count, raw_count, flags) catch |err| {
            if (self.callArgsError(err) != .ok) return .runtime_error;
            return null;
        };
        const yield_arg_count = yield_call.count;

        const block_val = self.frameBlock(frame);
        if (!block_val.isClosure()) {
            if (self.raiseError(.ArgumentError, "No block given to yield.", .{}) != .ok) return .runtime_error;
            return null;
        }

        const block_closure = block_val.asClosure();
        const args_ptr = self.stack.ptr + self.stack_top - yield_arg_count;
        const yield_args = args_ptr[0..yield_arg_count];

        // Safely propagate limits through native yields
        const yield_depth = self.frames.items.len;
        const result = self.callClosureWith(block_closure, value.Value.initObj(&block_closure.obj), yield_args, yield_call.has_kwargs) catch |err| {
            if (err == error.ExecutionLimitExceeded) return .execution_limit_exceeded;
            if (err == error.BlockBreak) {
                self.popAndRelease(yield_arg_count);
                // A block yielded to sits in its method's block slot, so the break
                // found that frame; should the slot have been reassigned, this
                // frame is the one to leave.
                if (self.pending_break.?.target == null) self.pending_break.?.target = self.frames.items.len - 1;
                if (self.carryBreak(target_depth)) |res| return res;
                return null;
            }
            if (err == error.Unwind) {
                // The stack has been forcefully unwound past this frame.
                // Continue the run loop to either execute the rescue handler or terminate natively.
                self.restoreAfterUnwind(yield_depth);
                return null;
            }
            return .runtime_error;
        };

        // Pop yielded args off stack
        self.popAndRelease(yield_arg_count);
        self.push(result);
        return null;
    }

    fn executeInvoke(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk, is_wide: bool) callconv(RELEASE_INLINE) InterpretResult {
        const method_name_val = self.readValueOperand(exec_chunk, frame, is_wide);
        const method_name_str = method_name_val.asString().chars;
        const raw_count = exec_chunk.code.items[frame.ip];
        const flags: chunk.CallFlags = @bitCast(exec_chunk.code.items[frame.ip + 1]);
        frame.ip += 2;

        // Prevent usize underflow if stack is corrupted
        std.debug.assert(self.stack_top > raw_count);

        // Read IC
        const ic = self.readInlineCache(exec_chunk, frame);
        const base_slot = self.stack_top - 1 - raw_count;
        const call = self.prepareCallArgs(base_slot, raw_count, flags) catch |err| return self.callArgsError(err);
        const arg_count = call.count;
        const receiver = self.stack[base_slot];

        // `.call` on a callable value (a lambda, a block, a bound method) is run here, as a
        // call of a name is, before its class is asked: Proc#call and Method#call
        // (stdlib/classes/proc.zig) are in their tables for `respond_to?`, and a native
        // can't hand on a call's keywords, its block or a `break`.
        if ((receiver.isClosure() or receiver.isBoundMethod()) and std.mem.eql(u8, method_name_str, "call")) {
            return self.callValue(receiver, arg_count, base_slot, call.has_block, call.has_kwargs);
        }

        // Resolve Class of Receiver seamlessly
        const class_obj: ?*value.ObjClass = self.getClass(receiver);

        // --- 1. METHOD LOOKUP ---
        var method_val: ?value.Value = null;
        var is_private_call = false;

        if (receiver.isClass()) {
            // A class's own `new` (such as Array.new) comes first; otherwise instantiate it.
            if (method_name_val.asString() == self.static_new.? and receiver.asClass().class_methods.get(method_name_val) == null) {
                return self.constructInstance(receiver.asClass(), arg_count, base_slot, call.has_block, call.has_kwargs, ic);
            }

            const resolved = self.findClassMethodWithPrivacy(receiver.asClass(), method_name_val);
            method_val = resolved.method;
            is_private_call = resolved.is_private;

            // Fallback to Object methods (so Class.respond_to? works)
            if (method_val == null and self.classes.get(.object) != null) method_val = self.findMethod(self.classes.get(.object).?, method_name_val);
        } else if (receiver.isModule()) {
            // Check the module's own methods first
            if (receiver.asModule().methods.get(method_name_val)) |m| {
                method_val = m;
            } else if (self.classes.get(.object) != null) {
                // Fallback to Object methods for modules
                method_val = self.findMethod(self.classes.get(.object).?, method_name_val);
            }
        } else if (class_obj) |c| {
            // A field read written as a call (`p.x`): the cache remembers it is a field, so
            // the hierarchy isn't searched again (it was, on every call).
            self.refreshInlineCache(ic);
            if (receiver.isInstance() and arg_count == 0) {
                if (ic.fieldOffset(c)) |idx| {
                    const instance = receiver.asInstance();
                    self.popAndRelease(1); // Pop receiver
                    self.push(if (idx < instance.fields.items.len) instance.fields.items[idx] else value.Value.initNil());
                    return .ok;
                }
            }
            const resolved = self.findMethodWithPrivacy(c, method_name_val, ic);
            method_val = resolved.method;
            is_private_call = resolved.is_private;
        } else if (self.classes.get(.object)) |object_class| {
            // Every value is an Object: nil or a lambda still answer `inspect`, `class`, ...
            method_val = self.findMethod(object_class, method_name_val);
        }

        // --- ENFORCE VISIBILITY ---
        if (is_private_call and !self.privateCallAllowed(frame, receiver)) {
            return self.raiseError(.NoMethodError, "private method '{s}' called.", .{method_name_str});
        }

        // Dispatch Method if Found
        if (method_val) |m_val| {
            if (m_val.isNative()) {
                return self.executeNative(m_val.asNative(), arg_count, base_slot, call.has_block);
            } else if (m_val.isClosure()) {
                return self.dispatchClosure(m_val.asClosure(), arg_count, base_slot, false, call.has_block, call.has_kwargs);
            }
        }

        // --- 2. PROPERTY FALLBACK (Instances only when no method matches) ---
        if (receiver.isInstance() and arg_count == 0) {
            const instance = receiver.asInstance();
            if (instance.class.instance_layout.get(method_name_val)) |idx| {
                ic.rememberField(instance.class, idx);

                self.popAndRelease(1); // Pop receiver
                if (idx < instance.fields.items.len) {
                    self.push(instance.fields.items[idx]);
                } else {
                    self.push(value.Value.initNil());
                }
                return .ok;
            }
        }

        // Nothing answers it. The host's invoke handler only ever said this, and without one
        // the VM said "No invoke handler registered".
        const type_name = self.typeName(receiver);
        const hint: ?[]const u8 = if (self.host.missing_method_hint) |why| why(type_name, method_name_str) else null;
        if (hint) |h| return self.raiseError(.NoMethodError, "undefined method '{s}' for {s}: {s}", .{ method_name_str, type_name, h });
        return self.raiseError(.NoMethodError, "undefined method '{s}' for {s}", .{ method_name_str, type_name });
    }

    fn executeUnpackSplat(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk) InterpretResult {
        const pre_count = exec_chunk.code.items[frame.ip];
        const post_count = exec_chunk.code.items[frame.ip + 1];
        frame.ip += 2;

        const val = self.stack[self.stack_top - 1];

        if (val.isArray()) {
            const arr = val.asArray();
            const total = arr.items.items.len;

            for (0..pre_count) |i| {
                if (i < total) self.push(arr.items.items[i]) else self.push(value.Value.initNil());
            }

            const splat_arr = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
            const splat_val = value.Value.initObj(&splat_arr.obj);
            self.push(splat_val);

            if (total > pre_count + post_count) {
                const splat_size = total - pre_count - post_count;
                splat_arr.items.ensureTotalCapacity(self.gc.trackingAllocator(), splat_size) catch return self.raiseOutOfMemory("gathering the rest into *", .{});
                splat_arr.items.appendSliceAssumeCapacity(arr.items.items[pre_count .. pre_count + splat_size]);
            }

            _ = self.pop();
            const base_slot = self.stack_top - pre_count - 1;

            if (pre_count > 0) {
                const src = self.stack[base_slot + 1 .. base_slot + 1 + pre_count];
                const dest = self.stack[base_slot .. base_slot + pre_count];
                @memmove(dest, src);
            }
            self.stack_top -= 1;
            self.push(splat_val);

            for (0..post_count) |i| {
                const rev_idx = post_count - i;
                if (total >= pre_count + rev_idx) {
                    self.push(arr.items.items[total - rev_idx]);
                } else {
                    self.push(value.Value.initNil());
                }
            }
        } else {
            _ = self.pop();
            if (pre_count > 0) {
                self.push(val);
                for (1..pre_count) |_| self.push(value.Value.initNil());
                const empty_arr = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
                self.push(value.Value.initObj(&empty_arr.obj));
                for (0..post_count) |_| self.push(value.Value.initNil());
            } else if (post_count > 0) {
                const empty_arr = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
                self.push(value.Value.initObj(&empty_arr.obj));
                for (0..post_count - 1) |_| self.push(value.Value.initNil());
                self.push(val);
            } else {
                const arr_obj = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
                self.push(value.Value.initObj(&arr_obj.obj));
                arr_obj.items.append(self.gc.trackingAllocator(), val) catch |err| return self.allocationFailed(err);
                _ = self.pop();
                self.push(value.Value.initObj(&arr_obj.obj));
            }
        }
        return .ok;
    }

    fn executeBuildRange(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk) InterpretResult {
        const is_exclusive = exec_chunk.code.items[frame.ip] == 1;
        frame.ip += 1;

        const step_val = self.pop();
        const end_val = self.pop();
        const start_val = self.pop();

        if (start_val.isNumber() and end_val.isNumber() and step_val.isNumber()) {
            const range_obj = self.gc.allocateRange(self, start_val.asNumber(), end_val.asNumber(), step_val.asNumber(), is_exclusive) catch |err| return self.allocationFailed(err);
            self.push(value.Value.initObj(&range_obj.obj));
        } else if (start_val.isString() and end_val.isString()) {
            // Re-root the strings to prevent GC sweep
            self.push(start_val);
            self.push(end_val);

            const s_str = start_val.asString().chars;
            const e_str = end_val.asString().chars;

            if (s_str.len == 1 and e_str.len == 1) {
                const arr_obj = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
                const arr_val = value.Value.initObj(&arr_obj.obj);
                self.push(arr_val); // Protect from GC while building

                // Wider than a byte: `"\xFF"` as an end would overflow `+ 1`.
                var curr: u16 = s_str[0];
                const limit: u16 = if (is_exclusive) e_str[0] else @as(u16, e_str[0]) + 1;

                while (curr < limit) : (curr += 1) {
                    const char_slice = &[_]u8{@intCast(curr)};
                    const char_str = self.allocateString(char_slice) catch |err| return self.allocationFailed(err);
                    arr_obj.items.append(self.gc.trackingAllocator(), char_str) catch |err| return self.allocationFailed(err);
                }

                // Cleanup the protected values
                _ = self.pop(); // Pop arr_val
                _ = self.pop(); // Pop end_val
                _ = self.pop(); // Pop start_val
                self.push(arr_val);
            } else {
                return self.raiseError(.TypeError, "a String range needs single characters, got \"{s}\"..\"{s}\"", .{ start_val.asString().chars, end_val.asString().chars });
            }
        } else {
            return self.raiseError(.TypeError, "a range needs numbers or single characters, got {s}..{s}", .{ self.typeName(start_val), self.typeName(end_val) });
        }
        return .ok;
    }

    /// Pushes the next element of the `for` loop whose state is in the frame's locals from
    /// `slot` (the iterable, how far it has got: `taken`, and a Map's walk) and returns how
    /// far it has got then, or null when there are no more. A Range yields the values
    /// Range#each does and a Map or a JsonObject its [key, value] pairs; an Array is read
    /// live, so it may grow while the loop runs.
    fn pushForElement(self: *VM, frame: *CallFrame, slot: usize, taken: u64) error{ RuntimeError, OutOfMemory }!?u64 {
        const iterable = self.getLocal(frame, slot);
        if (iterable.isArray()) {
            const items = iterable.asArray().items.items;
            if (taken >= items.len) return null;
            self.push(items[@intCast(taken)]);
            return taken + 1;
        }
        if (iterable.isRange()) {
            const r = iterable.asRange();
            const span: sequence.Span = .{ .start = r.start, .end = r.end, .step = r.step, .is_exclusive = r.is_exclusive };
            if (taken >= try sequence.iterationCount(self, span, "for")) return null;
            self.push(value.Value.initNumber(span.at(taken)));
            return taken + 1;
        }
        if (iterable.isMap() or iterable.isJsonObject()) return self.pushForEntry(frame, slot, iterable, taken);
        return self.fail(.TypeError, "for expects an Array, a Range, a Map or a JsonObject, got {s}", .{self.typeName(iterable)});
    }

    /// pushForElement for a Map's (or a JsonObject's) entries, as a block's walk of it gives
    /// them (classes/map.zig's Walk): the [key, value] pair of the next entry there when the
    /// loop began that is still there, with its value now, read in place by position. One
    /// deleted before its turn is passed over, and one added isn't given, nor one deleted
    /// and put again (it is a new entry, past the last). `taken`: the position to read next.
    /// The loop's third local holds the Map's token, which keeps the entries in their
    /// places while the loop may go on (ObjMap.loop_token), and its fourth the position past
    /// the last entry it gives; the keys were copied to an Array as each loop began, so a
    /// loop left at its first entry cost as much as the Map is long.
    fn pushForEntry(self: *VM, frame: *CallFrame, slot: usize, iterable: value.Value, taken: u64) error{OutOfMemory}!?u64 {
        const table: *const value.ValueMap = if (iterable.isMap()) &iterable.asMap().table else &iterable.asJsonObject().map;
        var at: usize = @intCast(taken);
        if (self.getLocal(frame, slot + 3).isNil()) {
            if (iterable.isMap()) {
                const map = iterable.asMap();
                // Kept by the loop's local, so that a collection leaves the Map its token
                const token = map.loop_token orelse try self.gc.allocateArray(self);
                self.setLocal(frame, slot + 2, value.Value.initObj(&token.obj));
                map.loop_token = token;
                at = map.first;
            }
            self.setLocal(frame, slot + 3, value.Value.initNumber(@floatFromInt(table.count())));
        }
        const end: usize = @intFromFloat(self.getLocal(frame, slot + 3).asNumber());
        while (at < end) : (at += 1) {
            const key = table.keys()[at];
            if (key.isDeleted()) continue;
            const held = table.values()[at];
            // Both are the Map's still: nothing ran since they were read but the allocation,
            // and a collection it runs marks the Map
            const pair = try self.gc.allocateArray(self);
            // Rooted before the items are added: appending may run a collection.
            self.push(value.Value.initObj(&pair.obj));
            try pair.items.appendSlice(self.gc.trackingAllocator(), &.{ key, held });
            return at + 1;
        }
        return null;
    }

    /// target[index], with both on the stack: an element of an Array or a character of a
    /// String (negative indexes count from the end), a Range of them (like Array#slice:
    /// nil when it starts past the end, clamped at the end), or a Map's or a JsonObject's
    /// value (nil when absent). Strings are indexed by character, as `length` counts them.
    fn executeGetIndex(self: *VM) InterpretResult {
        const index = self.stack[self.stack_top - 1];
        const target = self.stack[self.stack_top - 2];

        if (target.isMap() or target.isJsonObject()) {
            const held = if (target.isMap())
                target.asMap().table.get(index)
            else
                self.jsonObjectGet(target.asJsonObject(), index) catch return self.raiseError(.TypeError, error_kind.JSON_KEY_FMT, .{self.typeName(index)});
            self.stack_top -= 2;
            self.push(held orelse value.Value.initNil());
            return .ok;
        }
        // A Vector's number at 0, 1 or 2 (from its end for a negative one), nil past them
        if (target.isVector()) {
            if (!index.isNumber()) return self.raiseError(.TypeError, "a Vector is indexed by a number, got {s}", .{self.typeName(index)});
            const numbers = target.asVector().components();
            const size: f64 = @floatFromInt(numbers.len);
            const at = if (index.asNumber() < 0) index.asNumber() + size else index.asNumber();
            const held = if (at >= 0 and at < size and at == @trunc(at)) value.Value.initNumber(numbers[@intFromFloat(at)]) else value.Value.initNil();
            self.stack_top -= 2;
            self.push(held);
            return .ok;
        }
        if (!target.isArray() and !target.isString()) {
            return self.raiseError(.TypeError, "{s} can't be indexed with []", .{self.typeName(target)});
        }

        const is_string = target.isString();
        const kind = if (is_string) "String" else "Array";
        const chars = if (is_string) target.asString().chars else "";
        const len = if (is_string) target.asString().length else target.asArray().items.items.len;

        const result: value.Value = if (index.isNumber()) blk: {
            const i = self.resolveArrayIndex(len, index) catch return self.indexError(kind, index, len);
            if (!is_string) break :blk target.asArray().items.items[i];
            const span = target.asString().spanNear(&self.string_cursor, i, 1);
            break :blk self.allocateString(chars[span.start..span.end]) catch |err| return self.allocationFailed(err);
        } else if (index.isRange()) blk: {
            const range = index.asRange();
            if (range.step != 1.0) return self.raiseError(.ArgumentError, "a stepped Range can't index {s} {s}", .{ if (is_string) "a" else "an", kind });
            const span = rangeSpan(range, len) orelse break :blk value.Value.initNil();
            if (is_string) {
                const bytes = target.asString().spanNear(&self.string_cursor, span.start, span.end - span.start);
                break :blk self.allocateString(chars[bytes.start..bytes.end]) catch |err| return self.allocationFailed(err);
            }
            // `index` stays on the stack, keeping the Range rooted while the Array is built
            const slice = self.gc.allocateArray(self) catch |err| return self.allocationFailed(err);
            slice.items.appendSlice(self.gc.trackingAllocator(), target.asArray().items.items[span.start..span.end]) catch |err| return self.allocationFailed(err);
            break :blk value.Value.initObj(&slice.obj);
        } else {
            return self.raiseError(.TypeError, "{s} index must be an integer or a Range, got {s}", .{ kind, self.typeName(index) });
        };

        self.stack_top -= 2;
        self.push(result);
        return .ok;
    }

    fn indexError(self: *VM, kind: []const u8, index: value.Value, len: usize) InterpretResult {
        const n = index.asNumber();
        if (std.math.trunc(n) != n) return self.raiseError(.TypeError, "{s} index must be an integer, got {f}", .{ kind, value.fmtNumber(n) });
        return self.raiseError(.IndexError, "{s} index {f} is out of bounds (size {d})", .{ kind, value.fmtNumber(n), len });
    }

    const Span = struct { start: usize, end: usize };

    /// The elements a Range selects from `len` (negative bounds count from the end), or
    /// null when it starts outside 0..len, as Array#slice.
    fn rangeSpan(range: *const value.ObjRange, len: usize) ?Span {
        const size: f64 = @floatFromInt(len);
        var first = @trunc(range.start);
        var last = @trunc(range.end);
        if (first < 0) first += size;
        if (last < 0) last += size;
        if (!std.math.isFinite(first) or first < 0 or first > size) return null;
        const stop = std.math.clamp(if (range.is_exclusive) last else last + 1, first, size);
        return .{ .start = @intFromFloat(first), .end = @intFromFloat(stop) };
    }

    /// The element of an Array of `arr_len` that the number `index_val` names (negative from
    /// the end); error.RuntimeError when it is no integer or past either end.
    pub inline fn resolveArrayIndex(self: *VM, arr_len: usize, index_val: value.Value) !usize {
        _ = self;
        const num_idx = index_val.asNumber();

        // Prevent floats like `1.5`, `NaN` or `inf` (trunc(inf) == inf) from succeeding,
        // and keep @intFromFloat below in range: any valid index is at most arr_len.
        if (std.math.isNan(num_idx) or std.math.trunc(num_idx) != num_idx) {
            return error.RuntimeError;
        }
        if (@abs(num_idx) > @as(f64, @floatFromInt(arr_len))) return error.RuntimeError;

        if (num_idx < 0) {
            const offset: usize = @intFromFloat(-num_idx);
            if (offset == 0 or offset > arr_len) return error.RuntimeError;
            return arr_len - offset;
        } else {
            const idx: usize = @intFromFloat(num_idx);
            if (idx >= arr_len) return error.RuntimeError;
            return idx;
        }
    }

    // --- Centralized Type & Operand Resolution Helpers ---

    /// The class of `receiver`: an instance's own, else its kind's (BuiltinClass); null
    /// before the standard library registers it.
    pub inline fn getClass(self: *VM, receiver: value.Value) ?*value.ObjClass {
        if (receiver.isInstance()) return receiver.asInstance().class;
        return self.classes.get(BuiltinClass.of(receiver) orelse return null);
    }

    /// Extracts a String constant from the bytecode stream
    fn readStringObjectOperand(self: *VM, exec_chunk: *chunk.Chunk, frame: *CallFrame, is_wide: bool) callconv(RELEASE_INLINE) *value.ObjString {
        const name_idx = self.readOperand(exec_chunk, frame, is_wide);
        const name_val = exec_chunk.constants.items[name_idx];
        return name_val.asString();
    }

    /// Extracts a String character slice from the bytecode stream
    fn readStringOperand(self: *VM, exec_chunk: *chunk.Chunk, frame: *CallFrame, is_wide: bool) callconv(RELEASE_INLINE) []const u8 {
        return self.readStringObjectOperand(exec_chunk, frame, is_wide).chars;
    }

    /// Extracts a direct Value (ObjString/ObjSymbol) from the constants pool
    fn readValueOperand(self: *VM, exec_chunk: *chunk.Chunk, frame: *CallFrame, is_wide: bool) callconv(RELEASE_INLINE) value.Value {
        const idx = self.readOperand(exec_chunk, frame, is_wide);
        return exec_chunk.constants.items[idx];
    }

    fn readOperand(self: *VM, exec_chunk: *chunk.Chunk, frame: *CallFrame, is_wide: bool) callconv(RELEASE_INLINE) u16 {
        _ = self;
        if (is_wide) {
            std.debug.assert(frame.ip + 2 <= exec_chunk.code.items.len); // Hardened check
            defer frame.ip += 2;
            return chunk.readU16(exec_chunk.code.items, frame.ip);
        } else {
            std.debug.assert(frame.ip + 1 <= exec_chunk.code.items.len); // Hardened check
            const idx = exec_chunk.code.items[frame.ip];
            frame.ip += 1;
            return idx;
        }
    }

    fn readJumpOffset(self: *VM, exec_chunk: *chunk.Chunk, frame: *CallFrame) callconv(RELEASE_INLINE) usize {
        _ = self;
        std.debug.assert(frame.ip + chunk.JUMP_OPERAND_SIZE <= exec_chunk.code.items.len); // Hardened check
        defer frame.ip += chunk.JUMP_OPERAND_SIZE;
        return chunk.readU32(exec_chunk.code.items, frame.ip);
    }

    fn executeCall(self: *VM, frame: *CallFrame, exec_chunk: *chunk.Chunk) callconv(RELEASE_INLINE) InterpretResult {
        const raw_count = exec_chunk.code.items[frame.ip];
        const flags: chunk.CallFlags = @bitCast(exec_chunk.code.items[frame.ip + 1]);
        frame.ip += 2;

        const base_slot = self.stack_top - 1 - raw_count;
        const call = self.prepareCallArgs(base_slot, raw_count, flags) catch |err| return self.callArgsError(err);
        const callee = self.stack[base_slot];

        // `f(x)` calls a function by name. A lambda, block or bound method is a value
        // (a bare `f` never calls it), so it is called like any method: `f.call(x)`.
        const value_kind: ?[]const u8 = if (callee.isBoundMethod())
            "a bound method"
        else if (callee.isClosure() and callee.asClosure().function.is_lambda)
            "a lambda"
        else
            null;
        if (flags.bare and (value_kind != null or callee.isClass())) return .ok;
        if (value_kind) |kind| return self.raiseError(.TypeError, "{s} is called with .call(...), not like a function", .{kind});
        return self.callValue(callee, call.count, base_slot, call.has_block, call.has_kwargs);
    }

    const PreparedCall = struct { count: u8, has_block: bool, has_kwargs: bool };
    const CallArgsError = error{ InvalidBlock, TooManyArguments, OutOfMemory };

    /// Applies a call site's CallFlags to the `arg_count` values above `base_slot`: spreads
    /// a packed positional Array onto the stack, and drops a nil block (`f(&nil)` passes
    /// none). Returns the final argument count and whether its last value is the block.
    fn prepareCallArgs(self: *VM, base_slot: usize, arg_count: u8, flags: chunk.CallFlags) callconv(RELEASE_INLINE) CallArgsError!PreparedCall {
        // Most calls give neither a block nor a spread: nothing to apply
        if (!flags.has_block and !flags.spread) return .{ .count = arg_count, .has_block = false, .has_kwargs = flags.has_kwargs };
        return self.applyCallFlags(base_slot, arg_count, flags);
    }

    fn applyCallFlags(self: *VM, base_slot: usize, arg_count: u8, flags: chunk.CallFlags) CallArgsError!PreparedCall {
        var count: usize = arg_count;
        var has_block = flags.has_block;
        if (has_block) {
            const block = self.stack[self.stack_top - 1];
            if (block.isNil()) {
                _ = self.pop();
                count -= 1;
                has_block = false;
            } else if (!block.isClosure()) {
                return error.InvalidBlock;
            }
        }
        if (flags.spread) count = try self.spreadPositionals(base_slot, count);
        return .{ .count = @intCast(count), .has_block = has_block, .has_kwargs = flags.has_kwargs };
    }

    /// Replaces the positional Array at `base_slot + 1` with its elements, keeping the
    /// values after it (the keyword Map and/or the block) in order.
    fn spreadPositionals(self: *VM, base_slot: usize, count: usize) CallArgsError!usize {
        const packed_args = self.stack[base_slot + 1].asArray().items.items;
        const trailing_count = count - 1;
        std.debug.assert(trailing_count <= MAX_TRAILING_CALL_VALUES);
        var trailing: [MAX_TRAILING_CALL_VALUES]value.Value = undefined;
        @memcpy(trailing[0..trailing_count], self.stack[base_slot + 2 ..][0..trailing_count]);

        const total = packed_args.len + trailing_count;
        if (total > limits.MAX_ARGS) return error.TooManyArguments;
        try self.ensureStackCapacity(base_slot + 1 + total);
        // Nothing below allocates, so the GC cannot run while the Array is off the stack.
        self.stack_top = base_slot + 1;
        for (packed_args) |arg| self.push(arg);
        for (trailing[0..trailing_count]) |arg| self.push(arg);
        return total;
    }

    fn callArgsError(self: *VM, err: CallArgsError) InterpretResult {
        return switch (err) {
            error.InvalidBlock => self.raiseError(.TypeError, "a block argument (&blk) must be a lambda or a block", .{}),
            error.TooManyArguments => self.raiseError(.ArgumentError, "too many arguments after spreading: a call takes at most {d}", .{limits.MAX_ARGS}),
            error.OutOfMemory => self.raiseOutOfMemory("spreading call arguments", .{}),
        };
    }

    /// Calls `callee` (a function, lambda, bound method or class) with the `arg_count`
    /// arguments above it on the stack; `has_block`: the last of them is the call's block.
    fn callValue(self: *VM, callee: value.Value, arg_count: u8, base_slot: usize, has_block: bool, has_kwargs: bool) InterpretResult {
        if (callee.isBoundMethod()) {
            const bound = callee.asBoundMethod();
            self.stack.ptr[base_slot] = bound.receiver; // Load the actual receiver into the base slot

            if (bound.method.isClosure()) {
                return self.dispatchClosure(bound.method.asClosure(), arg_count, base_slot, false, has_block, has_kwargs);
            } else if (bound.method.isNative()) {
                // Same error protocol as any native call (a block raising inside it must unwind)
                return self.executeNative(bound.method.asNative(), arg_count, base_slot, has_block);
            }
        } else if (callee.isNative()) {
            return self.executeNative(callee.asNative(), arg_count, base_slot, has_block);
        } else if (callee.isClosure()) {
            return self.dispatchClosure(callee.asClosure(), arg_count, base_slot, false, has_block, has_kwargs);
        } else if (callee.isClass()) {
            // `Klass(args)` is sugar for `Klass.new(args)`
            return self.constructInstance(callee.asClass(), arg_count, base_slot, has_block, has_kwargs, null);
        } else if (arg_count == 0) {
            // Bare identifier evaluation of a non-callable value: leave value on stack
            return .ok;
        } else {
            // `a = 1; a 2` lands here: a call of what the name holds, as in Ruby a method call.
            return self.raiseError(.TypeError, "a {s} can't be called; only methods, built-ins and classes take arguments", .{self.typeName(callee)});
        }
        return .ok;
    }

    /// Instantiates `class_obj` for a call whose receiver sits at `base_slot` with
    /// `arg_count` arguments above it, running `initialize` (a closure or a native,
    /// e.g. Exception's) if the class has one. Leaves the instance at `base_slot`.
    /// `ic`: the cache of the call's site, when it has one (`Klass.new`), which keeps the
    /// `initialize` found.
    fn constructInstance(self: *VM, class_obj: *value.ObjClass, arg_count: u8, base_slot: usize, has_block: bool, has_kwargs: bool, ic: ?*chunk.InlineCache) InterpretResult {
        if (class_obj.is_value_class) {
            const hint = if (class_obj == self.classes.get(.proc)) "; KupCAD makes them with lambdas: ->(x) { ... }" else "";
            return self.raiseError(.NoMethodError, "undefined method 'new' for {s}{s}", .{ class_obj.name.chars, hint });
        }
        const instance = self.gc.allocateInstance(self, class_obj) catch |err| return self.allocationFailed(err);
        self.stack.ptr[base_slot] = value.Value.initObj(&instance.obj); // Overwrite class with instance safely

        const init_method = self.findInitialize(class_obj, ic) orelse {
            if (arg_count > 0) return self.raiseError(.ArgumentError, "Expected 0 args for default constructor.", .{});
            return .ok;
        };

        if (init_method.isClosure()) {
            // is_constructor: op_return yields the instance, not initialize's last value
            return self.dispatchClosure(init_method.asClosure(), arg_count, base_slot, true, has_block, has_kwargs);
        }
        if (!init_method.isNative()) return self.raiseError(.TypeError, "'{s}#initialize' is not callable.", .{class_obj.name.chars});

        // The native's return value is discarded: a constructor always yields the instance
        switch (self.callNative(init_method.asNative(), arg_count, base_slot, has_block)) {
            .failed => |res| return res,
            .returned => self.popAndRelease(arg_count),
        }
        return .ok;
    }

    /// `class_obj`'s `initialize`, or null when it has none; from `ic` when the site found
    /// it before.
    fn findInitialize(self: *VM, class_obj: *value.ObjClass, ic: ?*chunk.InlineCache) ?value.Value {
        const name = value.Value.initObj(&self.static_initialize.?.obj);
        const cache = ic orelse return self.findMethod(class_obj, name);
        self.refreshInlineCache(cache);
        if (cache.cachedMethod(class_obj, .constructor)) |found| return found;
        const found = self.findMethod(class_obj, name) orelse return null;
        cache.rememberMethod(class_obj, .constructor, found);
        return found;
    }

    /// What a native call gave: its result, or, when it failed, what the run does next.
    const NativeOutcome = union(enum) { returned: value.Value, failed: InterpretResult };

    /// Calls `native_obj` on the `arg_count` arguments above `base_slot`, its receiver's slot
    /// (`has_block`: the last of them is the call's block), and pushes its result in their
    /// place.
    fn executeNative(self: *VM, native_obj: *value.ObjNative, arg_count: u8, base_slot: usize, has_block: bool) callconv(RELEASE_INLINE) InterpretResult {
        switch (self.callNative(native_obj, arg_count, base_slot, has_block)) {
            .failed => |res| return res,
            .returned => |result| {
                self.popAndRelease(arg_count + 1);
                self.stack.ptr[self.stack_top] = result;
                self.stack_top += 1;
                return .ok;
            },
        }
    }

    /// runNative as the run calls a native, the one way it does (a call, a constructor's
    /// `initialize`): its failure turned into what the run does next (nativeFailure), a
    /// `break` in its block carried on or refused (nativeBroke).
    fn callNative(self: *VM, native_obj: *value.ObjNative, arg_count: u8, base_slot: usize, has_block: bool) callconv(RELEASE_INLINE) NativeOutcome {
        // Depth of the calling frame, captured before an unwind can pop it
        const caller_depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        const result = self.runNative(native_obj, arg_count, base_slot, has_block) catch |err| {
            if (err == error.BlockBreak) return .{ .failed = self.nativeBroke(native_obj.name, arg_count) };
            return .{ .failed = self.nativeFailure(native_obj.name, err, throw_seq, caller_depth) };
        };
        return .{ .returned = result };
    }

    /// Runs `native_obj` on the `arg_count` arguments above `base_slot`, its receiver's slot,
    /// as every call of a native begins: room reserved for the roots it pushes
    /// (NATIVE_STACK_RESERVE), its arguments found where the stack is once that room is
    /// there (making it may move the stack), a profiler frame. Its error is the caller's:
    /// callNative's, or a native's that runs this one on its own behalf (writeShown).
    fn runNative(self: *VM, native_obj: *value.ObjNative, arg_count: u8, base_slot: usize, has_block: bool) anyerror!value.Value {
        try self.ensureStackCapacity(self.stack_top + NATIVE_STACK_RESERVE);
        if (self.profiler) |p| p.enterFrame(native_obj.name) catch |err| {
            log.err("Profiler error: {}", .{err});
        };
        defer if (self.profiler) |p| p.exitFrame() catch |err| {
            log.err("Profiler error: {}", .{err});
        };
        return native_obj.function(self, .{ .ptr = self.stack.ptr + base_slot + 1, .count = arg_count, .has_block = has_block, .name = native_obj.name });
    }

    /// What the run does after something it called failed with `err` (`name`: a native, an
    /// operator the host runs, a `for` loop's step), `throw_seq` and `caller_depth` taken as
    /// the call began: past a limit, or failed beyond rescue, the run ends; a rescue outside
    /// the call that took an error raised in it goes on at its handler (error.Unwind); an
    /// error the call raised stands (alreadyThrown); any other failure is raised, naming it.
    fn nativeFailure(self: *VM, name: []const u8, err: anyerror, throw_seq: u64, caller_depth: usize) InterpretResult {
        switch (err) {
            error.ExecutionLimitExceeded => return .execution_limit_exceeded,
            error.FatalError => return .runtime_error,
            // The run was canceled or is past its time limit (failTimeLimit recorded which):
            // its end, not a failure of what was called
            error.Canceled => if (self.attention.ending()) return .runtime_error else return self.nativeFailed(name, err),
            error.Unwind => {
                self.restoreAfterUnwind(caller_depth);
                return .ok;
            },
            else => return self.alreadyThrown(throw_seq, caller_depth) orelse self.nativeFailed(name, err),
        }
    }

    /// A native failed with error.BlockBreak: a `break` in a block it was given.
    fn nativeBroke(self: *VM, name: []const u8, arg_count: u8) InterpretResult {
        if (self.pending_break.?.target != null) {
            // Aimed at a method below this native (`m { break }` where m yields from inside
            // `each`): the native is done; the calling frame carries it on.
            self.popAndRelease(arg_count + 1);
            return .block_break;
        }
        // A `break` in a block the native didn't iterate (highlight { }, benchmark { }).
        self.pending_break = null;
        return self.raiseError(.ArgumentError, "break can only stop a block given to an iterating method, not {s}'s", .{name});
    }

    /// Called when a native (or sync closure call) started at `caller_depth` frames
    /// returned error.Unwind. Re-applies the handler's stack layout, which native
    /// defers may have clobbered, and consumes the entry once the boundary sits in
    /// the frame that owns the rescue handler.
    fn restoreAfterUnwind(self: *VM, caller_depth: usize) void {
        const unwind = self.unwind_stack.last() orelse return;
        self.stack_top = unwind.stack_top;
        self.push(unwind.err_val);
        if (caller_depth <= unwind.frame_count) _ = self.unwind_stack.pop();
    }

    /// True when a throw since `throw_seq` was sampled is being handled at or below
    /// `caller_depth` frames, i.e. it unwound the call made from that depth.
    fn unwoundPast(self: *VM, throw_seq: u64, caller_depth: usize) bool {
        if (self.throw_seq == throw_seq) return false;
        const target = self.last_throw_target orelse return false;
        return target <= caller_depth;
    }

    /// A native failed with an ordinary error after `throw_seq` was sampled. If it
    /// already raised an exception that unwound to (or past) its caller's frame, that
    /// exception stands: resume at its handler, or stop if it was uncaught. A throw that
    /// was rescued deeper, inside the native's own callbacks, does not count.
    fn alreadyThrown(self: *VM, throw_seq: u64, caller_depth: usize) ?InterpretResult {
        if (self.throw_seq == throw_seq) return null;
        const target = self.last_throw_target orelse return .runtime_error;
        if (target > caller_depth) return null;
        self.restoreAfterUnwind(caller_depth);
        return .ok;
    }

    /// Joins the `count` fragments on top of the stack into one String (writeDisplay for
    /// each, so an instance's own to_s is called), which replaces them.
    fn executeInterpolate(self: *VM, count: usize) InterpretResult {
        const start_idx = self.stack_top - count;
        const depth = self.frames.items.len;
        const throw_seq = self.throw_seq;
        var out: Text = .init(self);
        defer out.deinit();
        // Each fragment read from the stack as its turn comes: a to_s may grow the stack,
        // which moves it, and a slice taken once read the freed one
        for (start_idx..start_idx + count) |i| {
            out.display(self.stack[i]) catch |err| switch (err) {
                // A to_s raised: a rescue has the error (resume there) or the run has failed
                error.Unwind => {
                    self.restoreAfterUnwind(depth);
                    return .ok;
                },
                error.ExecutionLimitExceeded => return .execution_limit_exceeded,
                error.OutOfMemory => return self.raiseOutOfMemory("building a String", .{}),
                else => return self.alreadyThrown(throw_seq, depth) orelse .runtime_error,
            };
        }
        const merged = out.toString() catch return self.raiseOutOfMemory("building a String", .{});
        self.popAndRelease(count);
        self.push(merged);
        return .ok;
    }

    /// Writes `val` as `puts` and interpolation show it: an instance whose class defines
    /// `to_s` in the script by what that returns (a String, else a TypeError), everything
    /// else as stringify prints it. The method was ignored: an instance showed as "#<P>".
    pub fn writeDisplay(self: *VM, val: value.Value, writer: *std.Io.Writer) !void {
        if (val.isInstance()) {
            if (self.findMethod(val.asInstance().class, try self.staticString("to_s"))) |method| if (method.isClosure()) {
                return self.writeShown(val, method, "to_s", writer);
            };
        }
        try val.stringify(false, writer);
    }

    /// What `inspect(val)` shows: an instance's `inspect`, found as a call finds it (its
    /// class's or an ancestor's, a script's or a built-in class's such as a BoundingBox's),
    /// or, where that is only Object's default, its `to_s`; either must answer a String.
    /// Anything else as written, a String quoted.
    pub fn writeInspect(self: *VM, val: value.Value, writer: *std.Io.Writer) !void {
        if (val.isInstance()) {
            const class = val.asInstance().class;
            const inspect_name = try self.staticString("inspect");
            const default = if (self.classes.get(.object)) |object| self.findMethod(object, inspect_name) else null;
            if (self.findMethod(class, inspect_name)) |method| {
                if (default == null or method.asObj() != default.?.asObj()) return self.writeShown(val, method, "inspect", writer);
            }
            if (self.findMethod(class, try self.staticString("to_s"))) |method| return self.writeShown(val, method, "to_s", writer);
        }
        try val.stringify(true, writer);
    }

    /// Writes what the instance `val`'s method `name` (`method`, a script's or a built-in
    /// one) answers when called with no arguments, which must be a String.
    fn writeShown(self: *VM, val: value.Value, method: value.Value, comptime name: []const u8, writer: *std.Io.Writer) !void {
        const shown = if (method.isClosure()) try self.callMethodSync(val, method.asClosure(), &.{}) else shown: {
            // A built-in method reads its receiver just below its arguments
            self.push(val);
            defer _ = self.pop();
            break :shown try self.runNative(method.asNative(), 0, self.stack_top - 1, false);
        };
        if (!shown.isString()) {
            return self.fail(.TypeError, "{s}#" ++ name ++ " must return a String, got {s}", .{ val.asInstance().class.name.chars, self.typeName(shown) });
        }
        try writer.writeAll(shown.asString().chars);
    }

    /// Leaves the top frame: its upvalues are closed, its slots dropped, and the handlers
    /// it set up forgotten.
    fn popFrame(self: *VM) callconv(RELEASE_INLINE) void {
        if (self.profiler) |p| p.exitFrame() catch |err| {
            log.err("Profiler error: {}", .{err});
        };
        std.debug.assert(self.frames.items.len > 0);
        const top = self.frames.items[self.frames.items.len - 1];
        self.closeUpvalues(&self.stack[top.base_slot]);
        self.shrinkStack(top.base_slot);
        _ = self.frames.pop();
        self.dropStaleRescueFrames();
    }

    /// Forgets the handlers of frames that are gone: a method left through `yield` by its
    /// block's `break` never reaches the `op_pop_rescue` of a `begin` it was inside, and a
    /// later error would have jumped to that handler in whatever frame had its index.
    fn dropStaleRescueFrames(self: *VM) void {
        while (self.rescue_frames.items.len > 0 and self.rescue_frames.items[self.rescue_frames.items.len - 1].frame_count > self.frames.items.len) {
            _ = self.rescue_frames.pop();
        }
    }

    /// The frame of the method a block was given to: `m { break }` leaves m, however m
    /// calls the block (`yield`, also from inside another block, or `each(&blk)`). Null
    /// when a native got the block (`xs.each { break }` leaves each) or m has returned.
    fn blockReceiverFrame(self: *const VM, block: *const value.ObjClosure) ?usize {
        var i = self.frames.items.len;
        while (i > 0) {
            i -= 1;
            const f = self.frames.items[i];
            if (!f.closure.function.is_method) continue;
            const slot = self.stack[f.base_slot + f.closure.function.arity + 1];
            if (slot.isClosure() and slot.asClosure() == block) return i;
        }
        return null;
    }

    /// Carries `pending_break` out of the top frame and, when it is aimed at a method
    /// frame, out of every frame above that one and the method's own, which gets the value
    /// as its result. Each run loop pops only its own frames: at `target_depth` a native
    /// sits between them, so this returns `.block_break` for the native to return first
    /// (takeBlockBreak, or error.BlockBreak through it) and its caller to carry on
    /// (afterCall). Null: the break has landed, its value is on top, this loop goes on.
    fn carryBreak(self: *VM, target_depth: usize) ?InterpretResult {
        const pending = self.pending_break.?;
        while (true) {
            const leaving = self.frames.items.len - 1;
            self.popFrame();
            // A native's block: the native takes the value as the block's result.
            const target = pending.target orelse return .block_break;
            if (leaving == target) {
                self.pending_break = null;
                self.push(pending.value);
                return if (self.frames.items.len == target_depth) .ok else null;
            }
            if (self.frames.items.len == target_depth) return .block_break;
        }
    }

    /// What the run loop does with a call op's result: `.block_break` means a native let a
    /// block's `break` through, and the break goes on from the calling frame. Null: carry
    /// on with the next instruction.
    fn afterCall(self: *VM, res: InterpretResult, target_depth: usize) ?InterpretResult {
        if (res == .ok) return null;
        if (res != .block_break) return res;
        return self.carryBreak(target_depth);
    }

    /// For a native whose block broke (callClosureSync failed with error.BlockBreak): the
    /// value the native returns, or null when the break is aimed at a method below the
    /// native, which then fails with error.BlockBreak itself so the VM carries it on.
    pub fn takeBlockBreak(self: *VM) ?value.Value {
        const pending = self.pending_break.?;
        if (pending.target != null) return null;
        self.pending_break = null;
        return pending.value;
    }

    /// Throws the value on top of the stack: to the innermost rescue, or, with none, out of
    /// the run as an uncaught error. A class is raised as a new instance of it, and a value
    /// that is no error instance as a RuntimeError with the value for its message. The value
    /// stays in its stack slot (peeked, not popped) while anything allocates.
    pub fn executeThrow(self: *VM) InterpretResult {
        if (self.stack[self.stack_top - 1].isClass()) {
            if (self.instantiateRaisedClass()) |done| return done;
        }
        const thrown = self.stack[self.stack_top - 1];
        if (!thrown.isInstance() and !thrown.isClass()) self.wrapInRuntimeError();
        const err_val = self.stack[self.stack_top - 1];

        self.throw_seq +%= 1;
        self.last_throw_place = self.runningPlace().position;
        self.last_throw_target = if (self.rescue_frames.items.len > 0)
            self.rescue_frames.items[self.rescue_frames.items.len - 1].frame_count
        else
            null;

        if (self.debugging) |debugging| debugging.atThrow(self, err_val);
        if (self.rescue_frames.items.len == 0) return self.reportUncaught(err_val);
        return self.unwindToRescue(err_val);
    }

    /// `raise Klass` raises Klass.new, as in Ruby: a rescue gets an instance, with a message
    /// (the class name) and a backtrace (the class itself was thrown, so `e.message` on it
    /// was a NoMethodError). The instance replaces the class on top of the stack. Null when
    /// it is there to throw; otherwise what ends the throw: initialize's failure, or .ok when
    /// initialize raised and a rescue has taken over.
    fn instantiateRaisedClass(self: *VM) ?InterpretResult {
        if (self.nestedRunsExhausted()) return .runtime_error; // `initialize` runs nested
        const throw_seq = self.throw_seq;
        const depth = self.frames.items.len;
        const res = self.constructInstance(self.stack[self.stack_top - 1].asClass(), 0, self.stack_top - 1, false, false, null);
        if (res != .ok) return res;
        if (self.frames.items.len > depth) {
            const init_res = self.runUntil(depth);
            if (init_res != .ok) return init_res;
        }
        if (self.throw_seq != throw_seq) return .ok;
        return null;
    }

    /// Replaces the value on top of the stack with a RuntimeError whose message it is (its
    /// text, for a number or an Array), so `raise "text"` is rescued like any error. Before
    /// the standard library defines RuntimeError, or without room for the error, the value
    /// is thrown as it is.
    fn wrapInRuntimeError(self: *VM) void {
        const rt_class = self.error_classes.get(.RuntimeError) orelse return;
        const payload = self.stack[self.stack_top - 1];
        const inst = self.gc.allocateInstance(self, rt_class) catch return;
        self.push(value.Value.initObj(&inst.obj));
        defer _ = self.pop();
        const message = if (payload.isString()) payload else self.messageText(payload) catch return;
        self.setErrorFields(inst, message) catch return;
        self.stack[self.stack_top - 2] = value.Value.initObj(&inst.obj);
    }

    /// `val` written out as an error's message, as a new string (on the heap: a fixed buffer
    /// used to truncate a large one).
    fn messageText(self: *VM, val: value.Value) !value.Value {
        var out: Text = .init(self);
        defer out.deinit();
        try out.stringify(val, false);
        return out.toString();
    }

    /// No rescue is left: reports the error as "<Class>: <message>" and its backtrace, and
    /// ends the run.
    fn reportUncaught(self: *VM, err_val: value.Value) InterpretResult {
        // Popped once reporting is done: the field names may be interned, which allocates,
        // and the thrown value must stay rooted in its slot until then.
        defer _ = self.pop();
        if (err_val.isInstance()) {
            const inst = err_val.asInstance();
            const message = self.errorField(inst, "message") catch return self.raisingOutOfMemory();
            if (message != null and message.?.isString()) {
                self.reportError("{s}: {s}", .{ inst.class.name.chars, message.?.asString().chars });
            } else {
                self.reportError("{s}", .{inst.class.name.chars});
            }
            const backtrace = self.errorField(inst, "backtrace") catch return self.raisingOutOfMemory();
            if (backtrace != null and backtrace.?.isArray()) {
                for (backtrace.?.asArray().items.items) |line| {
                    if (line.isString()) self.reportError("{s}", .{line.asString().chars});
                }
                return .runtime_error;
            }
        } else if (err_val.isString()) {
            self.reportError("RuntimeError: {s}", .{err_val.asString().chars});
        } else {
            self.reportError("Unknown error.", .{});
        }
        self.printStacktrace();
        return .runtime_error;
    }

    /// Hands the error on top of the stack to the innermost rescue: drops the frames and
    /// stack above it, and resumes at its handler with the error pushed for it.
    fn unwindToRescue(self: *VM, err_val: value.Value) InterpretResult {
        // Complete the conceptual op_throw; nothing allocates before the handler re-pushes err_val
        _ = self.pop();

        const r_frame = self.rescue_frames.pop().?;
        self.closeUpvalues(&self.stack[r_frame.stack_top]);

        while (self.frames.items.len > r_frame.frame_count) {
            _ = self.frames.pop();
        }

        self.shrinkStack(r_frame.stack_top);
        self.push(err_val);
        self.frames.items[self.frames.items.len - 1].ip = r_frame.handler_ip;

        // --- Save Unwind State for Native FFI Restoration ---
        // Any older entry belongs to an exception whose handler already runs (see UnwindFrame).
        self.clearUnwindState();
        // Handled: what was reported on the way here (e.g. by a native) failed nothing; but a
        // canceled run (past its time limit, or by its host) stops at the next instruction,
        // and what was reported says why.
        if (!self.attention.ending()) self.clearLastError();
        self.unwind_stack.append(self.allocator, .{
            .err_val = err_val,
            .stack_top = r_frame.stack_top,
            .frame_count = r_frame.frame_count,
        }) catch {
            self.reportError("Fatal: Out of memory during exception unwinding.", .{});
            return .runtime_error;
        };

        return .ok;
    }

    pub fn valuesCaseEqual(self: *VM, case_val: value.Value, test_val: value.Value) bool {
        // `when SomeClass` is `is_a?(SomeClass)`, whatever the value
        if (case_val.isClass()) {
            const class = self.getClass(test_val) orelse return false;
            return isSubclassOf(class, case_val.asClass());
        } else if (case_val.isRange()) {
            return test_val.isNumber() and case_val.asRange().covers(test_val.asNumber());
        }

        // Fallback to standard equality
        return self.valuesEqual(case_val, test_val);
    }

    fn getPropertyCached(self: *VM, instance: *value.ObjInstance, name: value.Value, ic: *chunk.InlineCache) callconv(RELEASE_INLINE) ?value.Value {
        self.refreshInlineCache(ic);
        var offset: usize = 0;

        if (ic.fieldOffset(instance.class)) |cached| {
            offset = cached;
        } else if (ic.cachedMethod(instance.class, .method) != null) {
            // The site reads a method of this class (a reader): no field to look up.
            return null;
        } else if (instance.class.instance_layout.get(name)) |idx| {
            ic.rememberField(instance.class, idx);
            offset = idx;
        } else {
            return null; // Return null so the VM knows to check for methods
        }

        if (offset < instance.fields.items.len) {
            return instance.fields.items[offset];
        } else {
            return value.Value.initNil();
        }
    }

    pub fn setInstanceField(self: *VM, instance: *value.ObjInstance, name: value.Value, val: value.Value, ic: ?*chunk.InlineCache) !void {
        var idx: usize = 0;

        if (ic) |cache| self.refreshInlineCache(cache);
        if (if (ic) |cache| cache.fieldOffset(instance.class) else null) |cached| {
            idx = cached;
        } else {
            if (instance.class.instance_layout.get(name)) |existing_idx| {
                idx = existing_idx;
            } else {
                idx = instance.class.instance_layout.count();
                try instance.class.instance_layout.put(self.gc.trackingAllocator(), name, idx);
            }
            if (ic) |cache| cache.rememberField(instance.class, idx);
        }

        // Ensure the instance's flat array is large enough
        if (idx >= instance.fields.items.len) {
            const old_len = instance.fields.items.len;
            try instance.fields.resize(self.gc.trackingAllocator(), idx + 1);
            for (old_len..idx) |i| instance.fields.items[i] = value.Value.initNil();
        }

        instance.fields.items[idx] = val;
    }

    /// Pushes `res`, the result of `a op b`, as every arithmetic operator does, or raises
    /// what the arithmetic rule raises instead: a NaN is a MathError (`+` and `-` gave
    /// `Number::NAN + 1` as NaN, where `*` raised), and Infinity from finite operands a
    /// RangeError (overflowed).
    fn pushArithmetic(self: *VM, op: chunk.OpCode, a: f64, b: f64, res: f64) callconv(RELEASE_INLINE) InterpretResult {
        if (std.math.isNan(res)) return self.raiseError(.MathError, "Operation resulted in NaN.", .{});
        if (overflowed(a, b, res)) return self.overflowError(op, a, b);
        self.push(value.Value.initNumber(res));
        return .ok;
    }

    /// Numbers are 64-bit floats, so a result too large for one (beyond ~1.8e308) would be
    /// Infinity. Like Crystal's OverflowError, that is an error when the operands were
    /// finite: an infinite length is never a usable value in a model.
    fn overflowed(a: f64, b: f64, res: f64) bool {
        return std.math.isInf(res) and std.math.isFinite(a) and std.math.isFinite(b);
    }

    fn overflowError(self: *VM, op: chunk.OpCode, a: f64, b: f64) InterpretResult {
        return self.raiseError(.RangeError, "{f} {s} {f} overflows: the result is beyond the largest number ({e:.1})", .{ value.fmtNumber(a), operatorSymbol(op), value.fmtNumber(b), std.math.floatMax(f64) });
    }

    /// The TypeError for an operator applied to values it doesn't support.
    fn operandError(self: *VM, op: chunk.OpCode, a: value.Value, b: value.Value) InterpretResult {
        return self.raiseError(.TypeError, "'{s}' can't combine {s} and {s}", .{ operatorSymbol(op), self.typeName(a), self.typeName(b) });
    }

    /// How the operator `op` runs is written (ast.BinaryOp.symbol), for an error naming it.
    fn operatorSymbol(op: chunk.OpCode) []const u8 {
        const binary: ast.BinaryOp = switch (op) {
            .op_add => .add,
            .op_subtract => .subtract,
            .op_multiply => .multiply,
            .op_divide => .divide,
            .op_modulo => .modulo,
            .op_exponent => .exponent,
            .op_less => .less,
            .op_greater => .greater,
            .op_less_equal => .less_equal,
            .op_greater_equal => .greater_equal,
            .op_bitwise_and => .bitwise_and,
            .op_bitwise_or => .bitwise_or,
            .op_bitwise_xor => .bitwise_xor,
            .op_shift_left => .shift_left,
            .op_shift_right => .shift_right,
            else => return @tagName(op),
        };
        return binary.symbol();
    }

    /// The script-facing name of a value's type, for error messages.
    pub fn typeName(self: *VM, val: value.Value) []const u8 {
        if (val.isNil()) return "nil";
        if (self.getClass(val)) |class| return class.name.chars;
        return if (BuiltinClass.of(val)) |kind| kind.scriptName() else "Object";
    }

    /// A native failed without raising an error of its own (out of memory, or a bug in
    /// it): the error names the native and the failure. These used to be the generic
    /// "Native Execution Error" / "CAD Kernel / Method Error".
    fn nativeFailed(self: *VM, name: []const u8, err: anyerror) InterpretResult {
        if (err == error.OutOfMemory) return self.raiseOutOfMemory("{s}", .{name});
        return self.raiseError(.RuntimeError, "{s} failed ({s})", .{ name, @errorName(err) });
    }

    fn findMethodInternal(
        self: *VM,
        class: *value.ObjClass,
        name: value.Value,
        ic: ?*chunk.InlineCache,
        target: LookupTarget,
    ) MethodLookupResult {
        const method_val = switch (target) {
            .instance => if (ic) |cache| self.findMethodCached(class, name, cache) else self.findMethod(class, name),
            .class => self.findClassMethod(class, name),
        };
        const found = method_val orelse return .{ .method = null, .is_private = false };
        return .{ .method = found, .is_private = found.isClosure() and found.asClosure().function.is_private };
    }

    pub fn findMethodWithPrivacy(self: *VM, class: *value.ObjClass, name: value.Value, ic: ?*chunk.InlineCache) MethodLookupResult {
        return self.findMethodInternal(class, name, ic, .instance);
    }

    pub fn findClassMethodWithPrivacy(self: *VM, class: *value.ObjClass, name: value.Value) MethodLookupResult {
        return self.findMethodInternal(class, name, null, .class);
    }

    /// What a closure is called in messages and the profiler.
    fn closureName(self: *const VM, closure: *const value.ObjClosure) []const u8 {
        _ = self;
        return if (closure.function.name) |n| n.chars else "block";
    }

    /// A def called with the wrong number of positional arguments: the ArgumentError, or
    /// null when the count fits. `def f(a, b = 1, *rest)` takes at least 1.
    fn arityError(self: *VM, closure: *const value.ObjClosure, provided: usize) ?InterpretResult {
        const func = closure.function;
        const max: usize = func.arity - @intFromBool(func.has_kwargs);
        const min: usize = func.min_args;
        if (provided >= min and (func.splat_pos != null or provided <= max)) return null;
        const name = self.closureName(closure);
        if (func.splat_pos != null) return self.raiseError(.ArgumentError, "{s} takes at least {d} argument{s}, got {d}", .{ name, min, plural(min), provided });
        if (min == max) return self.raiseError(.ArgumentError, "{s} takes {d} argument{s}, got {d}", .{ name, min, plural(min), provided });
        return self.raiseError(.ArgumentError, "{s} takes {d} to {d} arguments, got {d}", .{ name, min, max, provided });
    }

    /// A def's call against the keywords it declares (its chunk's): none it doesn't take
    /// unless it takes **opts (a misspelt one named before the one it misses), and each it
    /// requires given; null when they fit, as a built-in's are checked. A block or lambda is
    /// lenient, as with its arguments.
    fn keywordError(self: *VM, closure: *const value.ObjClosure, kwargs: ?value.Value) ?InterpretResult {
        const exec_chunk: *const chunk.Chunk = @ptrCast(@alignCast(closure.function.chunk.?));
        const given: ?*value.ObjMap = if (kwargs) |k| (if (k.isMap()) k.asMap() else null) else null;
        const name = self.closureName(closure);
        if (given != null and !exec_chunk.open_keywords) {
            var entries = given.?.entries();
            next_key: while (entries.next()) |entry| {
                const key = entry.key;
                for (exec_chunk.keywords.items) |keyword| {
                    if (exec_chunk.constants.items[keyword.name].isEqual(key)) continue :next_key;
                }
                var accepted: std.Io.Writer.Allocating = .init(self.allocator);
                defer accepted.deinit();
                for (exec_chunk.keywords.items, 0..) |keyword, i| {
                    accepted.writer.print("{s}{s}", .{ if (i > 0) ", " else "", exec_chunk.constants.items[keyword.name].nameChars().? }) catch return self.allocationFailed(error.OutOfMemory);
                }
                const written = key.nameChars() orelse return self.raiseError(.ArgumentError, "{s} keywords must be names", .{name});
                return self.raiseError(.ArgumentError, "{s} does not take a keyword '{s}' (it accepts: {s})", .{ name, written, accepted.written() });
            }
        }
        for (exec_chunk.keywords.items) |keyword| {
            const key = exec_chunk.constants.items[keyword.name];
            if (keyword.required and (given == null or !given.?.table.contains(key))) {
                return self.raiseError(.ArgumentError, "{s} needs the keyword '{s}'", .{ name, key.nameChars().? });
            }
        }
        return null;
    }

    fn plural(count: usize) []const u8 {
        return if (count == 1) "" else "s";
    }

    /// The method a frame's code is part of: the frame's own closure in a method, the
    /// method a block or lambda was written in, null for top-level code.
    pub fn homeMethod(frame: *const CallFrame) ?*value.ObjClosure {
        const closure = frame.closure;
        if (closure.function.is_method) return closure;
        if (closure.function.is_lambda) return closure.home;
        return null;
    }

    /// `self` as the code in `frame` sees it: a method's receiver, also from a block in it.
    pub fn frameSelf(self: *const VM, frame: *const CallFrame) value.Value {
        if (frame.closure.function.is_lambda) return frame.closure.home_self;
        return self.stack[frame.base_slot];
    }

    /// The block a `yield` in `frame` calls: the method's own, also from a block in it.
    pub fn frameBlock(self: *const VM, frame: *const CallFrame) value.Value {
        const closure = frame.closure;
        if (closure.function.is_method) return self.stack[frame.base_slot + closure.function.arity + 1];
        if (closure.function.is_lambda) return closure.home_block;
        return value.Value.initNil();
    }

    /// A private method may be called on `self`, or on any instance of the class the
    /// running method was defined in (or a subclass), through blocks as well.
    fn privateCallAllowed(self: *VM, frame: *const CallFrame, receiver: value.Value) bool {
        if (self.valuesEqual(receiver, self.frameSelf(frame))) return true;
        const home = homeMethod(frame) orelse return false;
        const home_class = home.home_class orelse return false;
        const receiver_class = self.getClass(receiver) orelse return false;
        return isSubclassOf(receiver_class, home_class);
    }

    pub fn isSubclassOf(class: *value.ObjClass, superclass: *value.ObjClass) bool {
        var current: ?*value.ObjClass = class;
        while (current) |c| {
            if (c == superclass) return true;
            current = c.superclass;
        }
        return false;
    }

    fn searchJumpTable(
        exec_chunk: *chunk.Chunk,
        table_start: usize,
        case_count: usize,
        test_val: value.Value,
    ) SwitchMatch {
        const test_type: u8 = if (test_val.isNumber()) 0 else if (test_val.isString()) 1 else 2;
        if (test_type >= 2) return .{ .matched = false, .jump_offset = 0 };

        var low: usize = 0;
        var high: usize = case_count;

        while (low < high) {
            const mid = low + (high - low) / 2;
            const idx = table_start + (mid * 6);

            const case_val = exec_chunk.constants.items[chunk.readU16(exec_chunk.code.items, idx)];

            const case_type: u8 = if (case_val.isNumber()) 0 else 1;

            if (test_type < case_type) {
                high = mid;
            } else if (test_type > case_type) {
                low = mid + 1;
            } else {
                if (test_type == 0) {
                    const tn = test_val.asNumber();
                    const cn = case_val.asNumber();
                    if (tn < cn) {
                        high = mid;
                    } else if (tn > cn) {
                        low = mid + 1;
                    } else if (tn != cn) {
                        // NaN equals no case (it is neither below nor above one either)
                        return .{ .matched = false, .jump_offset = 0 };
                    } else {
                        return .{ .matched = true, .jump_offset = chunk.readU32(exec_chunk.code.items, idx + 2) };
                    }
                } else {
                    const ts = test_val.asString().chars;
                    const cs = case_val.asString().chars;
                    const order = std.mem.order(u8, ts, cs);
                    if (order == .lt) {
                        high = mid;
                    } else if (order == .gt) {
                        low = mid + 1;
                    } else {
                        return .{ .matched = true, .jump_offset = chunk.readU32(exec_chunk.code.items, idx + 2) };
                    }
                }
            }
        }

        return .{ .matched = false, .jump_offset = 0 };
    }

    /// Raises a rescuable exception of `kind` whose message is `fmt` formatted with `args`.
    /// The class name is not part of the message (it's printed from the class for uncaught
    /// errors), so `fmt` must not start with a kind prefix or end in a newline; both are
    /// rejected at compile time.
    /// Raises `kind` (raiseError) and gives the error a native returns once it has: what
    /// `_ = vm.raiseError(...); return error.RuntimeError;` spelled out at every site.
    pub fn fail(self: *VM, comptime kind: ErrorKind, comptime fmt: []const u8, args: anytype) error{RuntimeError} {
        _ = self.raiseError(kind, fmt, args);
        return error.RuntimeError;
    }

    /// A kernel operation `name` (its script name) returned no result: a rescuable
    /// GeometryError naming it, with the reason when the engine kept one
    /// (kernel.takeFailure). Drivers never substitute an operand for a failed result.
    pub fn kernelFailed(self: *VM, name: []const u8) error{ RuntimeError, Canceled } {
        if (self.interrupt.requested()) {
            _ = kernel.takeFailure();
            return self.stoppedInKernel();
        }
        if (kernel.takeFailure()) |why| return self.fail(.GeometryError, error_kind.KERNEL_FAILED_WHY_FMT, .{ name, why });
        return self.fail(.GeometryError, error_kind.KERNEL_FAILED_FMT, .{name});
    }

    /// Raises `kernelFailed`'s error where `n`, what the kernel just measured of a shape for
    /// `name`, is its refusal to: NaN, with a reason kept. NaN without one is an overflow, the
    /// caller's to name.
    pub fn requireMeasured(self: *VM, n: f64, name: []const u8) error{ RuntimeError, Canceled }!void {
        if (!std.math.isNan(n)) return;
        if (self.interrupt.requested()) {
            _ = kernel.takeFailure();
            return self.stoppedInKernel();
        }
        if (kernel.takeFailure()) |why| return self.fail(.GeometryError, error_kind.KERNEL_FAILED_WHY_FMT, .{ name, why });
    }

    pub fn raiseError(self: *VM, comptime kind: ErrorKind, comptime fmt: []const u8, args: anytype) InterpretResult {
        comptime {
            checkMessageLayout(fmt);
            for (@typeInfo(ErrorKind).@"enum".field_names) |name| {
                if (std.mem.startsWith(u8, fmt, name ++ ":")) @compileError("drop the '" ++ name ++ ":' prefix and pass ." ++ name ++ ": \"" ++ fmt ++ "\"");
            }
        }
        const msg = self.fmtScratch(fmt, args) catch "Out of memory while formatting an error message";
        // The error that says the heap is full needs a little of it (gc.OUT_OF_MEMORY_RESERVE).
        const was_raising = self.gc.raising_out_of_memory;
        if (kind == .OutOfMemoryError and !was_raising) {
            self.gc.raising_out_of_memory = true;
            self.raise_floor = self.gc.bytes_allocated;
        }
        defer self.gc.raising_out_of_memory = was_raising;

        const message = self.allocateString(msg) catch return self.raisingOutOfMemory();
        if (self.error_classes.get(kind)) |class| {
            if (self.throwError(class, message)) |res| return res else |_| {}
        }
        // The message alone, before the standard library defines the error classes, or
        // without room for the error
        self.push(message);
        return self.executeThrow();
    }

    /// Raises a new error of `class` with `message`, a String (rooted by the caller until
    /// this takes it): raiseError's, and assert's of the class it is given. A class that is no
    /// Exception (Array, a script's own) is a TypeError instead: assert raised it, and the
    /// script rescued an Array that answered nothing an Array does.
    pub fn throwError(self: *VM, class: *value.ObjClass, message: value.Value) error{OutOfMemory}!InterpretResult {
        if (!self.isErrorClass(class)) return self.raiseError(.TypeError, "{s} is not an Exception class, so it can't be raised", .{class.name.chars});
        // The message rooted while the instance is made, whose slot then roots it instead
        self.push(message);
        errdefer _ = self.pop();
        const inst = try self.gc.allocateInstance(self, class);
        self.stack[self.stack_top - 1] = value.Value.initObj(&inst.obj);
        try self.setErrorFields(inst, message);
        return self.executeThrow();
    }

    /// Whether `class` is Exception or a class under it; any class before the standard
    /// library defines Exception.
    fn isErrorClass(self: *const VM, class: *value.ObjClass) bool {
        const exception = self.classes.get(.exception) orelse return true;
        return isSubclassOf(class, exception);
    }

    /// An allocation the run needed failed: raises an OutOfMemoryError the script may rescue,
    /// naming the memory limit when one is set (it refused the allocation, or the system ran
    /// out first). Such a run used to stop with no message at all. `err` can only be
    /// OutOfMemory, so a call that fails in other ways doesn't compile against it.
    fn allocationFailed(self: *VM, err: error{OutOfMemory}) InterpretResult {
        switch (err) {
            error.OutOfMemory => {},
        }
        if (self.gc.max_memory_limit) |limit| return self.raiseError(.OutOfMemoryError, "the script exceeded its memory limit of {d} bytes", .{limit});
        return self.raiseError(.OutOfMemoryError, "out of memory", .{});
    }

    /// The same, saying what ran out (`what`, a format with `args`): "the script exceeded its
    /// memory limit of N bytes (building an Array)". Each site used to word it its own way,
    /// and only this one named the limit.
    fn raiseOutOfMemory(self: *VM, comptime what: []const u8, args: anytype) InterpretResult {
        if (self.gc.max_memory_limit) |limit| return self.raiseError(.OutOfMemoryError, "the script exceeded its memory limit of {d} bytes (" ++ what ++ ")", .{limit} ++ args);
        return self.raiseError(.OutOfMemoryError, "out of memory (" ++ what ++ ")", args);
    }

    /// The same while an error is being raised or reported, where raising one would recurse.
    fn raisingOutOfMemory(self: *VM) InterpretResult {
        self.runtimeError("Fatal: out of memory while raising an error.", .{});
        return .runtime_error;
    }

    pub fn runtimeError(self: *VM, comptime fmt: []const u8, args: anytype) void {
        self.reportError(fmt, args);
        self.printStacktrace(); // Append the exact line and column
    }

    /// The message layout every error the VM reports keeps: the logger and the embedders
    /// lay it out, so a message has no newlines at its ends (reportError's had, and printed
    /// blank lines), and no "Runtime Error:" prefix of its own.
    fn checkMessageLayout(comptime fmt: []const u8) void {
        if (fmt.len > 0 and fmt[fmt.len - 1] == '\n') @compileError("error messages must not end in a newline: \"" ++ fmt ++ "\"");
        if (fmt.len > 0 and fmt[0] == '\n') @compileError("error messages must not start with a newline: \"" ++ fmt ++ "\"");
        if (std.mem.startsWith(u8, fmt, "Runtime Error:")) @compileError("drop the 'Runtime Error:' prefix from \"" ++ fmt ++ "\"");
    }

    pub fn reportError(self: *VM, comptime fmt: []const u8, args: anytype) void {
        comptime checkMessageLayout(fmt);
        self.recordLastError(fmt, args);
        if (self.mute_errors) return;

        log.err(fmt, args);
    }

    /// Only the first report is kept: later ones are its fallout, such as backtrace lines
    /// or the generic "Native Execution Error" raised after a native reported the cause.
    fn recordLastError(self: *VM, comptime fmt: []const u8, args: anytype) void {
        if (self.last_error != null) return;
        const full = self.fmtScratch(fmt, args) catch return;
        // Formats and messages carry newlines that only lay out stderr. A failed copy just
        // loses the message.
        self.last_error = self.allocator.dupe(u8, std.mem.trim(u8, full, &std.ascii.whitespace)) catch null;
        self.last_error_position = self.currentPosition();
    }

    /// Forgets what failed the run so far: its error, where it was, and the parameter whose
    /// value it refused (a rescue handled the error, or the run went on to succeed). A refused
    /// value rescued stayed named, and the panel marked it beside the run's next error.
    pub fn clearLastError(self: *VM) void {
        if (self.last_error) |msg| self.allocator.free(msg);
        self.last_error = null;
        self.last_error_position = null;
        self.report.forgetRefusal(self.allocator);
    }

    /// The backtrace lines of the current frames, innermost first, formatted into a reused
    /// buffer (valid until the next call to `next`). A deep recursion has up to
    /// max_call_frames frames, so past MAX_BACKTRACE_FRAMES only the innermost and outermost
    /// halves are listed, around one line counting the frames left out.
    const BacktraceLines = struct {
        vm: *VM,
        /// Frames not listed yet, counted from the innermost (the top of `vm.frames`).
        remaining: usize,
        listed: usize = 0,
        buf: [MAX_TRACE_LINE_LEN]u8 = undefined,

        fn init(vm: *VM) BacktraceLines {
            return .{ .vm = vm, .remaining = vm.frames.items.len };
        }

        fn next(self: *BacktraceLines) ?[]const u8 {
            if (self.remaining == 0) return null;
            const total = self.vm.frames.items.len;
            if (total > MAX_BACKTRACE_FRAMES and self.listed == MAX_BACKTRACE_FRAMES / 2) {
                const omitted = total - MAX_BACKTRACE_FRAMES;
                self.remaining -= omitted;
                self.listed += 1;
                return std.mem.print(&self.buf, "    ... {d} frames omitted ...", .{omitted}) catch "    ...";
            }
            self.remaining -= 1;
            self.listed += 1;
            const frame = &self.vm.frames.items[self.remaining];
            const source_offset = frame.sourceOffset().?;
            const func_name = if (frame.closure.function.name) |n| n.chars else "script";
            // An imported module's offsets aren't in the script's line index: its path is named
            if (frame.closure.function.namespace) |module| {
                return std.mem.print(&self.buf, "    from {s}:in '{s}'", .{ module.path, func_name }) catch "    from unknown";
            }
            const line = if (self.vm.line_index) |li| at: {
                const at = li.humanPosition(source_offset);
                break :at std.mem.print(&self.buf, "    from script:{d}:{d}:in '{s}'", .{ at.line, at.column, func_name });
            } else std.mem.print(&self.buf, "    from script:offset {d}:in '{s}'", .{ source_offset, func_name });
            return line catch "    from unknown";
        }
    };

    fn printStacktrace(self: *VM) void {
        var lines = BacktraceLines.init(self);
        while (lines.next()) |line| self.reportError("{s}", .{line});
    }

    /// Gives a new error instance its `message` and, when one can be built, its
    /// `backtrace`. Setting a field can collect, so both values are rooted here while they
    /// are set; `inst` is the caller's to root.
    pub fn setErrorFields(self: *VM, inst: *value.ObjInstance, message: value.Value) !void {
        self.push(message);
        defer _ = self.pop();
        try self.setInstanceField(inst, try self.staticString("message"), message, null);
        // An error without a backtrace is still the error.
        const backtrace = value.Value.initObj(&(self.buildBacktrace() catch return).obj);
        self.push(backtrace);
        defer _ = self.pop();
        try self.setInstanceField(inst, try self.staticString("backtrace"), backtrace, null);
    }

    /// An error instance's field (`message`, `backtrace`), if it was set.
    pub fn errorField(self: *VM, inst: *const value.ObjInstance, comptime name: []const u8) !?value.Value {
        const idx = inst.class.instance_layout.get(try self.staticString(name)) orelse return null;
        return if (idx < inst.fields.items.len) inst.fields.items[idx] else null;
    }

    // --- First-Class Error Backtraces ---
    pub fn buildBacktrace(self: *VM) !*value.ObjArray {
        const arr_obj = try self.gc.allocateArray(self);
        self.push(value.Value.initObj(&arr_obj.obj)); // Protect array from GC
        defer _ = self.pop();

        var lines = BacktraceLines.init(self);
        while (lines.next()) |line| {
            const str_val = try self.allocateString(line);
            try arr_obj.items.append(self.gc.trackingAllocator(), str_val);
        }
        return arr_obj;
    }

    // --- Inline Caching Helpers ---

    fn readGlobalCache(exec_chunk: *chunk.Chunk, frame: *CallFrame) callconv(RELEASE_INLINE) *chunk.GlobalCache {
        defer frame.ip += 2;
        return &exec_chunk.global_caches.items[chunk.readU16(exec_chunk.code.items, frame.ip)];
    }

    fn readInlineCache(self: *VM, exec_chunk: *chunk.Chunk, frame: *CallFrame) callconv(RELEASE_INLINE) *chunk.InlineCache {
        _ = self;
        std.debug.assert(frame.ip + 2 <= exec_chunk.code.items.len); // Hardened check
        defer frame.ip += 2;
        return &exec_chunk.inline_caches.items[chunk.readU16(exec_chunk.code.items, frame.ip)];
    }

    /// Empties `ic` if a method table changed since it was filled.
    fn refreshInlineCache(self: *const VM, ic: *chunk.InlineCache) callconv(RELEASE_INLINE) void {
        if (ic.epoch != self.method_epoch) ic.* = .{ .epoch = self.method_epoch };
    }

    fn findMethodCached(self: *VM, class: *value.ObjClass, name: value.Value, ic: *chunk.InlineCache) callconv(RELEASE_INLINE) ?value.Value {
        self.refreshInlineCache(ic);
        if (ic.cachedMethod(class, .method)) |cached| return cached;

        // Slow Path (Traverse inheritance hierarchy)
        if (self.findMethod(class, name)) |method_val| {
            ic.rememberMethod(class, .method, method_val);
            return method_val;
        }
        return null;
    }

    // --- String Formatting Utility ---
    /// `names` (Strings or Symbols) as an error lists them: "a, b, c", then "..." past
    /// MAX_NAMES_LISTED; empty for none, or when there is no room to word them. In the
    /// scratch arena, like an error's message.
    pub fn listNames(self: *VM, names: []const value.Value) []const u8 {
        var list: std.ArrayList(u8) = .empty;
        const arena = self.scratch();
        for (names[0..@min(names.len, MAX_NAMES_LISTED)], 0..) |name, i| {
            const chars = name.nameChars() orelse "?";
            list.print(arena, "{s}{s}", .{ if (i > 0) ", " else "", chars }) catch return "";
        }
        if (names.len > MAX_NAMES_LISTED) list.appendSlice(arena, ", ...") catch return "";
        return list.items;
    }

    pub fn fmtScratch(self: *VM, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return self.scratch().print(fmt, args);
    }
};
