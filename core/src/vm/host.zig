//! `Host`: the optional callbacks the embedder gives the VM for binary operators and method
//! calls it doesn't handle itself, freeing meshes, imports and printing. Held by `vm.zig`.

const value = @import("../core/value.zig");
const chunk = @import("chunk.zig");
const GeometryHandle = @import("../core/geometry_handle.zig").GeometryHandle;

// Forward reference to VM
const VM = @import("vm.zig").VM;

/// The Host Platform Interface groups all external callbacks/handlers
/// that decouple the VM runtime from CAD domain logic, file I/O, and UI streaming.
pub const Host = struct {
    binary_handler: ?*const fn (vm: *VM, op: chunk.OpCode, a: value.Value, b: value.Value) anyerror!value.Value = null,
    mesh_destructor: ?*const fn (handle: GeometryHandle) void = null,
    /// Compiles an imported module's source into its own namespace (see
    /// compiler/module_compiler.zig); the chunk is the caller's. Without one, imports fail.
    compile_module: ?*const fn (vm: *VM, path: []const u8, source: []const u8, namespace: *value.Namespace) anyerror!*chunk.Chunk = null,
    /// Where the script's prints go (puts, print, inspect); none: nowhere.
    print_handler: ?PrintHandler = null,
    /// Where what a run says besides its output goes (warn, benchmark), when that isn't
    /// where it prints: `kupcad run` prints on stdout and says these on stderr. None: the
    /// print handler takes them too.
    note_handler: ?PrintHandler = null,
    /// Where a warning of the engine's own (VM.warn) goes as it is made; none: the log.
    warning_handler: ?PrintHandler = null,
    /// The embedder's own, for its handlers to find (the CLI's Reporter).
    handler_context: ?*const anyopaque = null,
    /// What to add to a NoMethodError, when the embedder knows why the method is missing
    /// (a Path asked to extrude).
    missing_method_hint: ?*const fn (class: []const u8, name: []const u8) ?[]const u8 = null,

    pub const PrintHandler = *const fn (vm: *VM, message: []const u8) void;

    /// The handler for what a run says besides its output, if anything hears it.
    pub fn noteHandler(self: *const Host) ?PrintHandler {
        return self.note_handler orelse self.print_handler;
    }
};
