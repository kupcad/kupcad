//! `StopWriter`: what a debug run's compile adds to a file's code, for the debugger alone: an
//! op_stop before each statement and at each turn of a loop, with its place in the file's
//! stop table (vm/stops.zig); the names in reach at each place, and what is captured of them;
//! which throws are the compiler's own. The file's compiler holds one, and each of its functions' the same.

const std = @import("std");
const ast = @import("../core/ast.zig");
const Spans = @import("../core/token_span.zig").Spans;
const Document = @import("../frontend/document.zig").Document;
const stops = @import("../vm/stops.zig");
const compiler_mod = @import("compiler.zig");
const Compiler = compiler_mod.Compiler;
const CompileError = compiler_mod.CompileError;
const NAMESPACE_SEPARATOR = compiler_mod.NAMESPACE_SEPARATOR;

pub const StopWriter = struct {
    allocator: std.mem.Allocator,
    table: *stops.StopTable,
    /// Each node's first token: a statement starts at its leftmost node, the receiver of a
    /// chain of calls, not at its own token.
    spans: Spans,

    pub fn init(allocator: std.mem.Allocator, doc: *const Document) error{OutOfMemory}!StopWriter {
        const spans: Spans = try .init(allocator, &doc.tree, doc.tree.root);
        errdefer @constCast(&spans).deinit(allocator);
        return .{ .allocator = allocator, .table = try .create(allocator, doc.source), .spans = spans };
    }

    pub fn deinit(self: *StopWriter) void {
        self.spans.deinit(self.allocator);
        self.table.release();
    }

    /// A stop where the statement, or the loop's condition, `node_idx` starts.
    pub fn stopAt(self: *StopWriter, compiler: *Compiler, node_idx: ast.NodeIndex) CompileError!void {
        const token = self.spans.first(node_idx);
        if (token >= compiler.token_starts.len) return; // nothing of the file's text
        const info = try self.infoOf(compiler);
        const offset = compiler.token_starts[token];
        const index = try self.table.add(offset, !info.entered);
        info.entered = true;

        // What comes after is placed as it is without the stop
        const placed = compiler.current_source_offset;
        defer compiler.current_source_offset = placed;
        compiler.current_source_offset = offset;
        try compiler.emitOp(.op_stop);
        for (std.mem.toBytes(std.mem.nativeToBig(u32, index))) |byte| try compiler.emitByte(byte);
    }

    /// `function`, a `def` or not, is about to be compiled, written where `outer` is.
    pub fn opens(self: *StopWriter, function: *Compiler, outer: *Compiler) CompileError!void {
        const around = try self.infoOf(outer);
        const info = try self.infoOf(function);
        info.namespace = try std.mem.join(info.allocator, NAMESPACE_SEPARATOR, outer.namespace_stack.items);
        info.is_method = function.is_method;
        info.around = .{ .info = around.retain(), .at = codeLength(outer) };
    }

    /// The function being compiled has a variable in `slot` from here on, `name` empty for
    /// one of the compiler's own.
    pub fn declares(self: *StopWriter, compiler: *Compiler, slot: u16, name: []const u8) CompileError!void {
        const info = try self.infoOf(compiler);
        while (info.variables.items.len <= slot) try info.variables.append(info.allocator, .{ .name = "", .from = 0, .body = null });
        const owned = try info.allocator.dupe(u8, name);
        info.allocator.free(info.variables.items[slot].name);
        info.variables.items[slot] = .{ .name = owned, .from = codeLength(compiler), .body = openBody(info) };
    }

    /// A class or module body starts, its `self` in `slot`.
    pub fn enters(self: *StopWriter, compiler: *Compiler, slot: u16) CompileError!void {
        const info = try self.infoOf(compiler);
        try info.bodies.ensureUnusedCapacity(info.allocator, 1);
        info.bodies.appendAssumeCapacity(.{
            .from = codeLength(compiler),
            .namespace = try std.mem.join(info.allocator, NAMESPACE_SEPARATOR, compiler.namespace_stack.items),
            .self_slot = slot,
        });
    }

    /// The innermost body entered and not left yet ends.
    pub fn leaves(_: *StopWriter, compiler: *Compiler) void {
        const info = compiler.current_chunk.debug.?;
        info.bodies.items[openBody(info).?].to = codeLength(compiler);
    }

    /// The innermost body entered and not left yet.
    fn openBody(info: *const stops.DebugInfo) ?u32 {
        var i = info.bodies.items.len;
        while (i > 0) {
            i -= 1;
            if (info.bodies.items[i].to == std.math.maxInt(u32)) return @intCast(i);
        }
        return null;
    }

    /// The function being compiled captures another variable of those around it.
    pub fn captures(self: *StopWriter, compiler: *Compiler, name: []const u8) CompileError!void {
        const names = &(try self.infoOf(compiler)).captured_names;
        try names.ensureUnusedCapacity(compiler.allocator, 1);
        names.appendAssumeCapacity(try compiler.allocator.dupe(u8, name));
    }

    /// The op_throw just written throws on an error the script raised.
    pub fn throwsOn(self: *StopWriter, compiler: *Compiler) CompileError!void {
        const info = try self.infoOf(compiler);
        try info.rethrows.append(compiler.allocator, codeLength(compiler));
    }

    fn codeLength(compiler: *const Compiler) u32 {
        return @intCast(compiler.current_chunk.code.items.len);
    }

    fn infoOf(self: *StopWriter, compiler: *Compiler) error{OutOfMemory}!*stops.DebugInfo {
        const code = compiler.current_chunk;
        if (code.debug == null) code.debug = try .create(compiler.allocator, self.table);
        return code.debug.?;
    }
};
