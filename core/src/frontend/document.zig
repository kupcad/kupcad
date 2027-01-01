//! `Document`: one parsed source file, with its tokens, comments, diagnostics, line index and,
//! from `parse`, the resolver's symbols and the parent map; all owned by one arena.
//! `parseRaw` stops after the parser.

const std = @import("std");
const lexer_mod = @import("lexer.zig");
const parser_mod = @import("parser.zig");
const common_token = @import("../core/token.zig");
const common_errors = @import("../core/errors.zig");
const ast = @import("../core/ast.zig");
const resolver = @import("../core/resolver.zig");
const parent_map = @import("../core/parent_map.zig");
const limits = @import("../core/limits.zig");
pub const EarlierNames = @import("../core/earlier_names.zig").EarlierNames;

pub const LineIndex = @import("../core/line_index.zig").LineIndex;

/// Represents a fully parsed KupCAD source file.
/// Owns the ArenaAllocator that backs the AST, tokens, comments, and diagnostics.
pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    /// The text it was parsed from, borrowed: the caller keeps it alive (tokens, comments
    /// and diagnostics point into it).
    source: []const u8,
    tree: ast.Tree,
    tokens: common_token.TokenList(lexer_mod.Tag),
    comments: []const common_token.Comment,
    diagnostics: []const common_errors.Diagnostic,
    line_index: LineIndex,
    /// The names set before the source (`parseAfter`), borrowed.
    earlier: *const EarlierNames,
    /// Per node: what a name is, a local, an upvalue, a global or an instance variable (the
    /// resolver's).
    symbols: []resolver.ScopeKind,
    /// Per node: the node that declared a local's or an upvalue's name (the resolver's).
    declarations: []ast.NodeIndex,
    parents: []ast.NodeIndex,

    fn parseInternal(allocator: std.mem.Allocator, source: []const u8, earlier: *const EarlierNames, resolve_semantics: bool) !Document {
        // The CLI caps file size before reading, but LSP/WASM hand us buffers directly
        if (source.len > limits.MAX_SOURCE_BYTES) return error.SourceTooLarge;

        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const arena_alloc = arena.allocator();

        // Everything after the lexer takes the source for UTF-8 (string ranges and text()
        // did byte arithmetic on it and tripped on a stray 0xFF), so a source that isn't
        // is one diagnostic and no program.
        const invalid_byte = firstInvalidUtf8(source);
        const lexed = if (invalid_byte == null) source else source[0..0];

        var lexer = lexer_mod.Lexer.init(lexed, 0);
        const tokens = try lexer.lexAll(arena_alloc);

        var parser = try parser_mod.Parser.init(tokens, lexed, arena_alloc);
        parser.earlier = earlier;
        const root_index = parser.parseProgram() catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => .none,
        };
        if (invalid_byte) |offset| {
            parser.diagnostics.add(.{ .offset = @intCast(offset), .length = 1, .file_id = 0 }, .@"invalid-utf8", "the source isn't valid UTF-8 (byte 0x{X:0>2})", .{source[offset]});
        }

        var tree = parser.b.tree;
        tree.root = root_index;

        const line_index = try LineIndex.init(arena_alloc, source);

        var symbols: []resolver.ScopeKind = &.{};
        var declarations: []ast.NodeIndex = &.{};
        var parents: []ast.NodeIndex = &[_]ast.NodeIndex{};

        if (resolve_semantics) {
            var res = try resolver.Resolver.init(arena_alloc, &tree, tokens.starts, tokens.lengths, &parser.diagnostics);
            res.earlier = earlier;
            try res.resolve(root_index);
            symbols = res.symbols;
            declarations = res.declarations;

            var pmap = try parent_map.ParentMap.init(arena_alloc, &tree);
            try pmap.build(&tree, root_index);
            parents = pmap.parents;
        }
        // A diagnostic lost to out-of-memory would let broken source pass as valid, and a
        // comment lost so would be deleted by the formatter.
        if (parser.diagnostics.dropped or parser.comments_dropped) return error.OutOfMemory;

        return .{
            .arena = arena,
            .source = source,
            .tree = tree,
            .tokens = tokens,
            .comments = parser.comments.items,
            .diagnostics = parser.diagnostics.list.items,
            .line_index = line_index,
            .earlier = earlier,
            .symbols = symbols,
            .declarations = declarations,
            .parents = parents,
        };
    }

    pub fn parse(allocator: std.mem.Allocator, source: []const u8) !Document {
        return parseAfter(allocator, source, &.none);
    }

    /// `parse` of a source typed into a run that has set the names `earlier`, which outlives
    /// the document.
    pub fn parseAfter(allocator: std.mem.Allocator, source: []const u8, earlier: *const EarlierNames) !Document {
        return parseInternal(allocator, source, earlier, true);
    }

    /// The offset of the first byte that isn't part of a well-formed UTF-8 sequence, if any.
    fn firstInvalidUtf8(source: []const u8) ?usize {
        var i: usize = 0;
        while (i < source.len) {
            const len = std.unicode.utf8ByteSequenceLength(source[i]) catch return i;
            if (i + len > source.len) return i;
            if (!std.unicode.utf8ValidateSlice(source[i..][0..len])) return i;
            i += len;
        }
        return null;
    }

    /// Only runs the Lexer and Parser. Does NOT run semantic resolution.
    /// This allows the Workspace to build the module graph before resolving symbols.
    pub fn parseRaw(allocator: std.mem.Allocator, source: []const u8) !Document {
        return parseInternal(allocator, source, &.none, false);
    }

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
    }
};
