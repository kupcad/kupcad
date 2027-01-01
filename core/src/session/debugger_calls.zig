//! Whether a run calls `debugger`, seen in its files before any of them is compiled: a host
//! that can open a debugger compiles such a run with stops (vm/debugging.zig), to step from
//! there, and any other as it is.

const std = @import("std");
const import_kind = @import("../core/import_kind.zig");
const import_path = @import("../core/import_path.zig");
const Document = @import("../frontend/document.zig").Document;
const Vfs = @import("../vfs/vfs.zig").Vfs;

const CALL = "debugger";

/// Whether the script at `path`, parsed as `script`, or a module it imports, directly or not, calls
/// `debugger`. A file that can't be read or parsed has none: its import says what is wrong.
pub fn inRun(allocator: std.mem.Allocator, files: Vfs, path: []const u8, script: *const Document) error{OutOfMemory}!bool {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var pending: std.ArrayList([]const u8) = .empty;
    if (try inFile(arena, path, script, &pending)) return true;
    while (pending.pop()) |module| {
        if ((try seen.getOrPut(arena, module)).found_existing) continue;
        const text = files.readFile(arena, module) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        const doc = Document.parseRaw(arena, text) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        if (try inFile(arena, module, &doc, &pending)) return true;
    }
    return false;
}

/// Whether the file calls it itself; the modules it imports go to `imports`.
fn inFile(arena: std.mem.Allocator, path: []const u8, doc: *const Document, imports: *std.ArrayList([]const u8)) error{OutOfMemory}!bool {
    for (doc.tokens.tags, doc.tokens.starts, doc.tokens.lengths, 0..) |tag, start, length, i| {
        if (tag != .ident or !std.mem.eql(u8, doc.source[start..][0..length], CALL)) continue;
        if (i == 0 or doc.tokens.tags[i - 1] != .dot) return true; // not another object's method
    }
    for (doc.tree.nodes.items) |*node| {
        const reference = import_kind.referenceOf(&doc.tree, node) orelse continue;
        if (reference.kind != .module) continue;
        try imports.append(arena, try import_path.resolve(arena, path, reference.path));
    }
    return false;
}
