//! The library's entry points for the CLI, the LSP and the WASM build: format, lint and fix
//! source (`formatDocument`, `checkDocument`, `fixCode`), extract the parameter schema
//! (`extractSchema`), run a script and export its model (`buildModel`, `exportModelFromVm`),
//! and run it as an editor's preview, for its frame (`previewScript`, `previewFailure`).

const std = @import("std");
const builtin = @import("builtin");
const VM = @import("vm/vm.zig").VM;
const chunk = @import("vm/chunk.zig");
const value_hash = @import("vm/value_hash.zig");
const value = @import("core/value.zig");
const Compiler = @import("compiler/compiler.zig").Compiler;
const registry = @import("stdlib/registry.zig");
const params_mod = @import("stdlib/params.zig");
const kernel = @import("kernel/kernel.zig");
const extractor = @import("tools/doc/extractor.zig");
const Vfs = @import("vfs/vfs.zig").Vfs;
const ReadOnlyVfs = @import("vfs/readonly.zig").ReadOnlyVfs;
const NativeVfs = @import("vfs/native.zig").NativeVfs;
const Formatter = @import("tools/fmt/formatter.zig").Formatter;
const equivalence = @import("tools/fmt/equivalence.zig");
const linter_mod = @import("tools/lint/linter.zig");
const Linter = linter_mod.Linter;
const limits = @import("core/limits.zig");
const format_mod = @import("exporters/format.zig");
const model_mod = @import("exporters/model.zig");
const export_mod = @import("exporters/export.zig");
const geom = @import("core/geometry_handle.zig");
const preview_build = @import("preview/build.zig");
const Stopwatch = @import("core/stopwatch.zig").Stopwatch;

pub const UiSchema = extractor.UiSchema;
pub const FunctionDoc = extractor.FunctionDoc;
/// The documented `def`s of a file's top level (their `# @doc` blocks), for a hover.
pub const functionDocs = extractor.functionDocs;
pub const FormatterConfig = @import("tools/fmt/config.zig").Config;
pub const Document = @import("frontend/document.zig").Document;
/// Whether a file's top level holds a test block, for `kupcad test` to find the files to run.
pub const hasTestBlocks = @import("compiler/macros.zig").hasTestBlocks;
/// The test blocks of a file's top level, for an editor's run buttons.
pub const testBlocks = @import("compiler/macros.zig").testBlocks;
pub const TestBlock = @import("compiler/macros.zig").TestBlock;
pub const LineIndex = @import("core/line_index.zig").LineIndex;
pub const LinterConfig = @import("tools/lint/config.zig").Config;
const suppressions = @import("tools/lint/suppressions.zig");
const fixer = @import("tools/lint/fixer.zig");
pub const LinterDiagnostic = @import("tools/lint/linter.zig").LinterDiagnostic;
pub const Diagnostic = @import("core/errors.zig").Diagnostic;
pub const ParamValues = @import("core/param_values.zig").ParamValues;
pub const ParamValue = @import("core/param_values.zig").ParamValue;

// The export layer (exporters/format.zig, model.zig, export.zig), for the CLI and the
// browser build
pub const ExportFormat = format_mod.ExportFormat;
pub const ExportOptions = format_mod.ExportOptions;
pub const Model = model_mod.Model;
pub const collectModel = model_mod.collectModel;
pub const modelParts = model_mod.modelParts;
pub const billOfMaterials = model_mod.billOfMaterials;
pub const exportModelFromVm = export_mod.exportModelFromVm;
pub const PartFile = export_mod.PartFile;
pub const exportPartsFromVm = export_mod.exportPartsFromVm;
pub const freePartFiles = export_mod.freePartFiles;
pub const exportMaterialLibrary = export_mod.exportMaterialLibrary;
pub const materialLibraryPath = export_mod.materialLibraryPath;

/// The preview frame previewScript gives: its format and the protocol version.
pub const preview_frame = @import("preview/frame.zig");
/// What a run tells its host besides its model: its warnings and what it printed
/// (BuildOptions.report).
pub const RunReport = @import("vm/run_report.zig").RunReport;

/// How many times fixCode re-checks and applies before it stops (as ESLint does): fixes
/// that keep making room for each other must still end.
const MAX_FIX_PASSES = 10;

/// Formats a parsed Document; the caller owns the result. It is checked before it is
/// returned: it must parse, mean the same program (tools/fmt/equivalence.zig) and keep
/// every comment in order.
/// Otherwise the formatter has a bug, reported as error.FormatChangedProgram, and the
/// caller keeps the source as it was rather than overwrite it.
pub fn formatDocument(allocator: std.mem.Allocator, doc: *const Document, config: FormatterConfig) ![]const u8 {
    if (doc.diagnostics.len > 0) return error.SyntaxError;
    if (doc.tree.root == .none) return error.SyntaxError;
    var formatter = Formatter.forDocument(allocator, doc, config);
    defer formatter.deinit();
    const formatted = try formatter.format(&doc.tree, doc.tree.root);
    errdefer allocator.free(formatted);
    if (!try formatKeepsProgram(allocator, doc, formatted)) return error.FormatChangedProgram;
    return formatted;
}

/// Whether `formatted` parses, keeps `doc`'s comments in order and is the same program.
pub fn formatKeepsProgram(allocator: std.mem.Allocator, doc: *const Document, formatted: []const u8) !bool {
    var reparsed = try Document.parse(allocator, formatted);
    defer reparsed.deinit();
    if (reparsed.diagnostics.len > 0 or reparsed.comments.len != doc.comments.len) return false;
    for (doc.comments, reparsed.comments) |before, after| {
        if (!std.mem.eql(u8, before.lexeme, after.lexeme)) return false;
    }
    return equivalence.samePrograms(allocator, &doc.tree, &reparsed.tree);
}

/// Formats raw KupCAD source code (Convenience wrapper).
pub fn formatCode(allocator: std.mem.Allocator, source: []const u8, config: FormatterConfig) ![]const u8 {
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    return formatDocument(allocator, &doc, config);
}

/// Lints an already parsed Document and, when it parsed cleanly, compiles it, so a compile
/// error (such as assigning to `cube`) is reported by `kupcad check` and the editor just as
/// `kupcad build` would. Caller owns the returned array of diagnostics.
pub fn checkDocument(allocator: std.mem.Allocator, io: std.Io, doc: *const Document, config: LinterConfig) ![]LinterDiagnostic {
    var linter = Linter.init(allocator, config);
    defer linter.deinit();
    try linter.registerDefaultRules();
    try linter.checkDocument(doc);
    try suppressions.apply(allocator, &linter.diagnostics, doc.comments, &doc.line_index, config);
    if (doc.diagnostics.len == 0) {
        if (try compileError(allocator, io, doc)) |compile_error| {
            errdefer allocator.free(compile_error.message);
            try linter.diagnostics.append(allocator, .{ .loc = compile_error.loc, .severity = .@"error", .origin = .{ .error_code = compile_error.code }, .message = compile_error.message });
        }
    }
    // In source order, whichever rule or stage found them.
    std.mem.sort(LinterDiagnostic, linter.diagnostics.items, {}, struct {
        fn before(_: void, x: LinterDiagnostic, y: LinterDiagnostic) bool {
            return x.loc.offset < y.loc.offset;
        }
    }.before);
    try linter_mod.keepFirst(allocator, &linter.diagnostics, limits.MAX_DIAGNOSTICS);
    return linter.diagnostics.toOwnedSlice(allocator);
}

/// Compiles `doc` (without running it) and returns its compile error, if any, with a
/// message the caller owns.
fn compileError(allocator: std.mem.Allocator, io: std.Io, doc: *const Document) !?Diagnostic {
    var vm = try newVm(allocator, io, null, .{ .muted = true });
    defer vm.deinit();

    var out_chunk = chunk.Chunk.init();
    defer out_chunk.free(allocator);
    var comp = Compiler.forDocument(allocator, doc, &out_chunk, &vm);
    defer comp.deinit();
    comp.compile(doc.tree.root) catch |err| {
        if (err == error.OutOfMemory) return err;
        const found = comp.errorDiagnostic() orelse return null;
        return .{ .loc = found.loc, .code = found.code, .message = try allocator.dupe(u8, found.message) };
    };
    return null;
}

/// `source` with every safe lint fix applied (`kupcad check --fix`). It repeats until
/// nothing more applies (one fix can make room for another) and keeps a pass only if the
/// result has no more syntax or compile errors than before and builds the same model
/// (fixKeepsModel), so a fix can never break or change the part. Caller owns `source`;
/// `fixes` counts the findings resolved.
pub fn fixCode(allocator: std.mem.Allocator, io: std.Io, source: []const u8, config: LinterConfig) !FixResult {
    var current = try allocator.dupe(u8, source);
    errdefer allocator.free(current);
    var fixes: usize = 0;
    var pass: usize = 0;
    // The model of `source`, taken the first time a pass has something to apply.
    var original_model: ?u64 = null;
    var model_taken = false;
    while (pass < MAX_FIX_PASSES) : (pass += 1) {
        const diags = try checkCode(allocator, io, current, config);
        defer freeDiagnostics(allocator, diags);
        const applied = try fixer.applySafeFixes(allocator, current, diags) orelse break;
        errdefer allocator.free(applied.source);

        const after = try checkCode(allocator, io, applied.source, config);
        defer freeDiagnostics(allocator, after);
        if (!model_taken) {
            original_model = try modelFingerprint(allocator, io, source);
            model_taken = true;
        }
        if (errorCount(after) > errorCount(diags) or !try fixKeepsModel(allocator, io, original_model, applied.source)) {
            allocator.free(applied.source);
            return .{ .source = current, .fixes = fixes, .refused = true };
        }
        allocator.free(current);
        current = applied.source;
        fixes += applied.fixes;
    }
    return .{ .source = current, .fixes = fixes, .refused = false };
}

pub const FixResult = struct {
    source: []u8,
    fixes: usize,
    /// A pass was dropped because it would have added errors or changed the model (a bug
    /// in a rule's fix).
    refused: bool,
};

/// Whether `candidate` builds the model whose fingerprint is `original`. When the original
/// can't be told (its script fails, or it leaves a shape with no DAG node) there is nothing
/// to compare and only the error count guards the fix; a candidate that fails where the
/// original ran changed it.
pub fn fixKeepsModel(allocator: std.mem.Allocator, io: std.Io, original: ?u64, candidate: []const u8) !bool {
    const before = original orelse return true;
    const after = try modelFingerprint(allocator, io, candidate) orelse return false;
    return after == before;
}

/// A hash of the model `source` builds: its final value by content (vm/value_hash.zig: a
/// shape by its DAG node's hash, which covers every operation, number and setting below it
/// and needs no kernel work), its ghosts' meshes and its materials. Null when it can't be
/// told: the script doesn't parse or compile, fails, passes the interactive limits, or
/// leaves a value not hashed by content (a shape with no DAG node, a function).
/// The script runs with every write discarded, so one that exports leaves no file, and
/// with its output dropped: `kupcad check --fix` printed what the script `puts`.
fn modelFingerprint(allocator: std.mem.Allocator, io: std.Io, source: []const u8) !?u64 {
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    if (doc.diagnostics.len > 0) return null;

    // Its imports are read from the disk, as `kupcad check` runs it
    var disk = NativeVfs.init(io, std.Io.Dir.cwd());
    var sandbox = ReadOnlyVfs.init(disk.vfs(), null);
    var vm = try runVm(allocator, io, &doc, .{ .vfs = sandbox.vfs(), .interactive = true, .muted = true, .silent = true });
    defer vm.deinit();

    var program = chunk.Chunk.init();
    defer program.free(allocator);
    var compiler = Compiler.forDocument(allocator, &doc, &program, &vm);
    defer compiler.deinit();
    compiler.compile(doc.tree.root) catch return null;
    if (vm.interpret(&program) != .ok) return null;

    var hasher = std.hash.Wyhash.init(0);
    if (!value_hash.hashValue(allocator, &hasher, vm.dag_builder.node_hashes.items, vm.finalValue())) return null;
    for (vm.display_list.items) |ghost| {
        if (!(kernel.hashMesh(&hasher, allocator, ghost) catch return null)) hasher.update(std.mem.asBytes(&ghost.engine));
    }
    for (vm.dag_builder.materials.items) |m| m.hashInto(&hasher);
    return hasher.final();
}

/// modelFingerprint, for tests that compare models (api_test.zig).
pub fn modelFingerprintForTest(allocator: std.mem.Allocator, io: std.Io, source: []const u8) !?u64 {
    if (!builtin.is_test) @compileError("tests only");
    return modelFingerprint(allocator, io, source);
}

/// Syntax and compile errors: the findings no rule made.
fn errorCount(diags: []const LinterDiagnostic) usize {
    var n: usize = 0;
    for (diags) |d| {
        if (d.origin == .error_code) n += 1;
    }
    return n;
}

/// Lints raw KupCAD source code (Convenience wrapper).
pub fn checkCode(allocator: std.mem.Allocator, io: std.Io, source: []const u8, config: LinterConfig) ![]LinterDiagnostic {
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    return checkDocument(allocator, io, &doc, config);
}

/// The parameters a parsed document declares (`param(:name, default:, validate:)`) and its
/// `# @title`, `# @description` and `# @author` comments, as `kupcad doc` prints them.
pub fn extractSchema(allocator: std.mem.Allocator, doc: *const Document) !UiSchema {
    return extractor.extractSchema(allocator, doc);
}

/// Puts `values` in the VM's `params` Map (which registering the standard library makes),
/// keyed by symbol, where `param(:name)` finds and reads them by its declared type: a text
/// value goes in as a String, an array as an Array.
pub fn injectParams(vm: *VM, values: *const ParamValues) !void {
    if (values.map.count() == 0) return;
    const params_map = (vm.globals.get("params") orelse return).asMap();
    for (values.map.keys(), values.map.values()) |name, v| {
        // Each allocation may collect: the key and the value are rooted until the Map holds them
        const key = try vm.allocateSymbol(name);
        vm.push(key);
        defer _ = vm.pop();
        const val = try params_mod.valueOf(vm, v);
        vm.push(val);
        defer _ = vm.pop();
        try params_map.table.put(vm.gc.trackingAllocator(), key, val);
    }
}

/// Why a build failed, in words a script author can act on. Filled by
/// `buildModel` (BuildOptions.diagnostic); `message` is owned by the allocator passed to it.
pub const BuildDiagnostic = struct {
    /// "line:col: message" for a syntax error, or the error as the CLI prints it
    /// (e.g. "RuntimeError: ...") when running or exporting the script failed.
    /// Null when the failure has no message (e.g. out of memory or an unsupported format).
    message: ?[]u8 = null,

    pub fn deinit(self: *BuildDiagnostic, allocator: std.mem.Allocator) void {
        if (self.message) |msg| allocator.free(msg);
        self.* = .{};
    }
};

/// Renders a parse diagnostic as "line:col: message" with the 1-based line and UTF-8 byte
/// column that `kupcad check` prints. Caller owns the returned slice.
pub fn formatDiagnostic(allocator: std.mem.Allocator, line_index: *const LineIndex, diagnostic: Diagnostic) ![]u8 {
    return diagnostic.formatLine(allocator, line_index);
}

/// How buildModel builds: what it exports to, and what it runs the script with.
pub const BuildOptions = struct {
    format: ExportFormat,
    /// Compress glb and gltf meshes with Draco.
    draco: bool = false,
    /// Values for `param(:name, ...)`, as `-p` and `-P` give them.
    params: ?*const ParamValues = null,
    /// The file system imports and exports go through: none by default, so a script given
    /// to the API reads and writes no files unless the caller passes one.
    vfs: Vfs = .none,
    /// When the build fails with a message, `diagnostic.message` is set to it. Pass a
    /// fresh `.{}`.
    diagnostic: ?*BuildDiagnostic = null,
    /// Under the interactive limits (instructions and memory), as a preview runs: a build in
    /// a browser, where a page waits on it and a runaway script would hang its worker.
    interactive: bool = false,
    /// The script heap's cap in bytes, as `--memory-limit` sets it; null for none (or the
    /// interactive one).
    memory_limit: ?usize = null,
    /// The most time the run may take, in milliseconds (VM.setTimeLimit); null for no limit.
    time_limit_ms: ?u64 = null,
    /// When given (empty), the run's report is moved here, owned by the allocator passed to
    /// buildModel: what the script printed, kept instead of written to stderr, and its
    /// warnings, kept off the log. For a host that has no console of the script's (a library's
    /// caller); deinit it.
    report: ?*RunReport = null,
};

/// Runs `source` and exports the resulting geometry as `options.format`. Caller owns the
/// bytes. Fails with error.SyntaxError if the script does not parse cleanly.
pub fn buildModel(allocator: std.mem.Allocator, io: std.Io, source: []const u8, options: BuildOptions) ![]const u8 {
    const format = options.format;
    const diagnostic = options.diagnostic;
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();

    // The parser recovers by dropping what it cannot read, so compiling the tree anyway
    // would export a model with statements silently missing.
    if (doc.diagnostics.len > 0) {
        if (diagnostic) |d| d.message = formatDiagnostic(allocator, &doc.line_index, doc.diagnostics[0]) catch null;
        return error.SyntaxError;
    }

    const keeps_report = options.report != null;
    var vm = try runVm(allocator, io, &doc, .{
        .vfs = options.vfs,
        .params = options.params,
        .engine = format.requiredEngine(),
        .interactive = options.interactive,
        .memory_limit = options.memory_limit,
        .time_limit_ms = options.time_limit_ms,
        .keep_output = keeps_report,
        .muted = keeps_report,
    });
    defer vm.deinit();
    // Moved out before the VM goes (defers run last first), whether the build succeeds or not
    defer if (options.report) |report| std.mem.swap(RunReport, report, &vm.report);

    var out_chunk = chunk.Chunk.init();
    defer out_chunk.free(allocator);

    var comp = Compiler.forDocument(allocator, &doc, &out_chunk, &vm);
    defer comp.deinit();
    comp.compile(doc.tree.root) catch |err| {
        // The script's constants are its memory too: a limit too small for them fails the
        // script as its run would, not the host
        const limit = if (err == error.OutOfMemory) vm.gc.max_memory_limit else null;
        if (diagnostic) |d| {
            if (limit) |bytes| {
                d.message = std.fmt.allocPrint(allocator, "OutOfMemoryError: the script exceeded its memory limit of {d} bytes (compiling it)", .{bytes}) catch null;
            } else if (comp.errorDiagnostic()) |compile_error| {
                // Reported like a syntax error: `cube = 5` used to give only "error.ProtectedSymbol".
                d.message = formatDiagnostic(allocator, &doc.line_index, compile_error) catch null;
            }
        }
        return if (limit != null) error.MemoryLimitExceeded else err;
    };

    const result = vm.interpret(&out_chunk);
    if (result != .ok) {
        if (diagnostic) |d| d.message = dupeVmError(allocator, &vm);
        return error.RuntimeError;
    }
    // Whatever was reported during a run that still succeeded did not fail it.
    vm.clearLastError();

    // Geometry is evaluated lazily, so kernel errors (e.g. the mesh budget) surface here.
    return exportModelFromVm(allocator, &vm, format, .{ .draco = options.draco }) catch |err| {
        if (diagnostic) |d| d.message = dupeVmError(allocator, &vm);
        return err;
    };
}

/// How a VM is set up for one run or compilation (newVm): the file system its imports and
/// exports go through, its parameters' values, the engine a format needs, and its switches.
pub const RunSetup = struct {
    vfs: Vfs = .none,
    params: ?*const ParamValues = null,
    engine: ?geom.EngineType = null,
    /// The limits of a run someone waits on (VM.useInteractiveLimits).
    interactive: bool = false,
    /// The script heap's cap, in place of the interactive one (a host's --memory-limit).
    memory_limit: ?usize = null,
    /// The most time the run may take, in milliseconds; null for no limit.
    time_limit_ms: ?u64 = null,
    /// A preview's run: `CAD.preview?` true, what it prints kept for its frame.
    preview: bool = false,
    /// Its errors stay off the log: whoever runs it reads them (a tool, a hover, a test). A
    /// test's VM is muted whatever this says (VM.init).
    muted: bool = false,
    /// What the script prints (puts, print, inspect, benchmark) is dropped.
    silent: bool = false,
    /// What the script prints is kept in its report, as a preview's is, not written to stderr.
    keep_output: bool = false,
};

/// A VM set up as `setup` says, its errors placed by `line_index` when there is one (which
/// must outlive it), the standard library registered, the parameters given. The caller
/// deinits it. Every tool that runs or compiles a document of its own (a build, a preview,
/// a hover, a benchmark, a test) sets its VM up here: each did it by hand, and remembered
/// different switches.
pub fn newVm(allocator: std.mem.Allocator, io: std.Io, line_index: ?*const LineIndex, setup: RunSetup) !VM {
    var vm = try VM.init(allocator, io);
    errdefer vm.deinit();
    vm.vfs = setup.vfs;
    vm.line_index = line_index;
    if (setup.muted) vm.mute_errors = true;
    vm.previewing = setup.preview;
    try registry.registerStandardLibrary(&vm);
    if (setup.keep_output) vm.host.print_handler = registry.keepPrinted;
    if (setup.silent) vm.host.print_handler = null;
    if (setup.engine) |engine| try vm.setRunEngine(engine);
    if (setup.params) |params| try injectParams(&vm, params);
    // The limits last: they hold the script, not the standard library and the parameters
    // set up for it (a cap below what those take failed the host's allocation instead)
    if (setup.interactive) vm.useInteractiveLimits();
    if (setup.memory_limit) |bytes| vm.setMemoryLimit(bytes);
    vm.setTimeLimit(setup.time_limit_ms);
    return vm;
}

/// `newVm` for one run of `doc`, its errors placed by the document's lines.
fn runVm(allocator: std.mem.Allocator, io: std.Io, doc: *const Document, setup: RunSetup) !VM {
    return newVm(allocator, io, &doc.line_index, setup);
}

/// How previewScript runs a script: with these parameter values, its imports read through
/// `vfs` (none by default, as for buildModel).
pub const PreviewOptions = struct {
    params: ?*const ParamValues = null,
    vfs: Vfs = .none,
};

/// The preview frame (preview/frame.zig) of `source`, run as an editor's preview runs it:
/// under the interactive limits, `CAD.preview?` true, its errors kept out of the log (the
/// frame says them). A script that doesn't parse or compile, or fails, gives a frame saying
/// why; only the host's own failures (out of memory) are errors. Caller owns it.
pub fn previewScript(allocator: std.mem.Allocator, io: std.Io, source: []const u8, options: PreviewOptions) ![]u8 {
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    const script: preview_build.Script = .{ .doc = &doc, .source = source };
    if (doc.diagnostics.len > 0) return preview_build.ofDiagnostic(allocator, script, doc.diagnostics[0]);
    var vm = try runVm(allocator, io, &doc, .{ .vfs = options.vfs, .params = options.params, .interactive = true, .preview = true });
    defer vm.deinit();
    vm.mute_errors = true;

    var program = chunk.Chunk.init();
    defer program.free(allocator);
    var comp = Compiler.forDocument(allocator, &doc, &program, &vm);
    defer comp.deinit();
    comp.compile(doc.tree.root) catch |err| return preview_build.ofDiagnostic(allocator, script, comp.errorDiagnostic() orelse return err);
    var clock = Stopwatch.start(io);
    const ok = vm.interpret(&program) == .ok;
    return preview_build.ofRun(allocator, script, .{ .vm = &vm, .ok = ok, .run_ns = clock.lap() });
}

/// The preview frame of `source` refused before it ran, for `message` (a host's parameter
/// values that aren't JSON, say): its parameter schema and why. Caller owns it.
pub fn previewFailure(allocator: std.mem.Allocator, source: []const u8, message: []const u8) ![]u8 {
    var doc = try Document.parse(allocator, source);
    defer doc.deinit();
    return preview_build.ofFailure(allocator, .{ .doc = &doc, .source = source }, .{ .message = message });
}

/// Copies the VM's record of the error that failed it; null if there is none or on OOM,
/// since the caller is already failing and the message is only a courtesy.
fn dupeVmError(allocator: std.mem.Allocator, vm: *const VM) ?[]u8 {
    const msg = vm.last_error orelse return null;
    return allocator.dupe(u8, msg) catch null;
}

/// Safely frees an array of LinterDiagnostics and their inner allocated strings.
pub fn freeDiagnostics(allocator: std.mem.Allocator, diags: []LinterDiagnostic) void {
    for (diags) |d| d.deinit(allocator);
    allocator.free(diags);
}
