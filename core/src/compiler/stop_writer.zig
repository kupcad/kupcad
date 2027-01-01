//! `StopWriter`: what a debug run's compile adds to a file's code, for the debugger alone: an
//! op_stop before each statement and at each turn of a loop, with its place in the file's
//! stop table (vm/stops.zig); the names of what each block captures; which throws are the
//! compiler's own. The file's compiler holds one, and each of its functions' the same.

const std = @import("std");
const ast = @import("../core/ast.zig");
const Spans = @import("../core/token_span.zig").Spans;
const Document = @import("../frontend/document.zig").Document;
const stops = @import("../vm/stops.zig");
const compiler_mod = @import("compiler.zig");
const Compiler = compiler_mod.Compiler;
const CompileError = compiler_mod.CompileError;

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

    /// The function being compiled captures another variable of those around it.
    pub fn captures(self: *StopWriter, compiler: *Compiler, name: []const u8) CompileError!void {
        const names = &(try self.infoOf(compiler)).captured_names;
        try names.ensureUnusedCapacity(compiler.allocator, 1);
        names.appendAssumeCapacity(try compiler.allocator.dupe(u8, name));
    }

    /// The op_throw just written throws on an error the script raised.
    pub fn throwsOn(self: *StopWriter, compiler: *Compiler) CompileError!void {
        const info = try self.infoOf(compiler);
        try info.rethrows.append(compiler.allocator, @intCast(compiler.current_chunk.code.items.len));
    }

    fn infoOf(self: *StopWriter, compiler: *Compiler) error{OutOfMemory}!*stops.DebugInfo {
        const code = compiler.current_chunk;
        if (code.debug == null) code.debug = try .create(compiler.allocator, self.table);
        return code.debug.?;
    }
};
