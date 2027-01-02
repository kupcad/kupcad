//! The `doc-comment` lint rule: a doc block that doesn't fit the `def` under it: a `# @param`
//! for no parameter of its own, a parameter left out when others are described, a type that is
//! no class, and a `# @return` type the method's last line gives something else than. What reads
//! the types (the editor) takes them at their word, so a wrong one misleads.

const std = @import("std");
const ast = @import("../../../core/ast.zig");
const token = @import("../../../core/token.zig");
const manifest = @import("../../../stdlib/manifest.zig");
const exceptions = @import("../../../stdlib/exceptions.zig");
const doc_block = @import("../../doc/doc_block.zig");
const linter = @import("../linter.zig");
const LintRule = @import("rule.zig").LintRule;

/// The classes each of which a value of another class is too.
const ANY = "Object";
const ANY_SHAPE = "Shape";
const SHAPES = [_][]const u8{ "Solid", "Sketch", "Path" };

pub const DocCommentRule = struct {
    pub const id = "doc-comment";
    pub const description = "A doc comment that doesn't fit its def: an unknown parameter or type, or another @return";

    /// The script's tree, once a scope of it is open: a scope's end doesn't bring it.
    tree: ?*const ast.Tree = null,
    /// The scopes being walked, innermost last.
    open: std.ArrayList(ast.NodeIndex) = .empty,
    /// The names of the script's own that may be classes, read when first asked for.
    constants: ?std.StringHashMapUnmanaged(void) = null,

    pub fn rule(self: *@This()) LintRule {
        return .{
            .id = id,
            .ptr = self,
            .vtable = &.{
                .checkNode = checkNode,
                .enterScope = enterScope,
                .exitScope = exitScope,
                .deinit = deinit,
            },
        };
    }

    fn deinit(ptr: *anyopaque, allocator: std.mem.Allocator) void {
        const self: *DocCommentRule = @ptrCast(@alignCast(ptr));
        self.open.deinit(allocator);
        if (self.constants) |*constants| constants.deinit(allocator);
        self.* = .{};
    }

    fn checkNode(_: *anyopaque, _: *linter.Linter, _: *const ast.Tree, _: ast.NodeIndex) !void {}

    fn enterScope(ptr: *anyopaque, engine: *linter.Linter, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
        const self: *DocCommentRule = @ptrCast(@alignCast(ptr));
        self.tree = tree;
        try self.open.append(engine.allocator, node_idx);
    }

    /// A def is checked at its end, where what its variables hold is known.
    fn exitScope(ptr: *anyopaque, _: *const linter.Scope, engine: *linter.Linter) !void {
        const self: *DocCommentRule = @ptrCast(@alignCast(ptr));
        const tree = self.tree orelse return;
        const node = tree.getNode(self.open.pop() orelse return) orelse return;
        if (node.tag != .def_stmt) return;

        var arena_state = std.heap.ArenaAllocator.init(engine.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const def = tree.defStmt(node);
        const name = tree.getString(def.name);
        const params = tree.getParams(def.params);

        var described: std.StringHashMapUnmanaged(void) = .empty;
        for (try doc_block.tagsAbove(arena, engine.sourceText(), engine.getLoc(node.main_token).offset)) |tag| {
            const loc = locOf(engine, tag);
            if (tag.is("param")) {
                const param: doc_block.Param = try .of(arena, tag.text);
                if (!names(tree, params, param.name)) try engine.report(id, loc, "'{s}' isn't a parameter of {s}", .{ param.name, name });
                try described.put(arena, param.name, {});
                try self.checkTypes(engine, tree, loc, param.types, param.description);
            } else if (tag.isReturn()) {
                const returns: doc_block.Return = try .of(arena, tag.text);
                try self.checkTypes(engine, tree, loc, returns.types, returns.description);
                const given = lastClass(engine, tree, def.body) orelse continue;
                if (returns.types.len > 0 and !allows(returns.types, given)) {
                    try engine.report(id, loc, "{s}'s last line gives a value of class {s}, which its @return doesn't name", .{ name, given });
                }
            }
        }
        if (described.count() == 0) return;
        for (params) |param| {
            const param_name = tree.getString(param.name);
            if (param.modifier == .block or std.mem.startsWith(u8, param_name, "_") or described.contains(param_name)) continue;
            try engine.report(id, engine.getLoc(@intCast(param.name_token)), "'{s}' has no @param, and other parameters of {s} do", .{ param_name, name });
        }
    }

    fn locOf(engine: *const linter.Linter, tag: doc_block.Tag) token.Location {
        return .{ .offset = @intCast(tag.offset), .length = @intCast(tag.length), .file_id = engine.file_id };
    }

    fn names(tree: *const ast.Tree, params: []const ast.Param, name: []const u8) bool {
        for (params) |param| if (std.mem.eql(u8, tree.getString(param.name), name)) return true;
        return false;
    }

    /// Reports each of `types` that is no class, or the brackets that hold no types, which then
    /// start `text`.
    fn checkTypes(self: *DocCommentRule, engine: *linter.Linter, tree: *const ast.Tree, loc: token.Location, types: []const []const u8, text: []const u8) !void {
        if (types.len == 0) if (doc_block.bracketed(text)) |inside| {
            try engine.report(id, loc, "[{s}] isn't a type: one is a class, as in [Number], [Solid, Sketch] or [Array<Solid>]", .{inside});
        };
        for (types) |type_name| {
            const element = doc_block.elementOf(type_name);
            if (!try self.isClass(engine, tree, element)) try engine.report(id, loc, "Unknown type '{s}': no class here has that name", .{element});
        }
    }

    /// Whether `name` is a built-in class, or may be one of the script's or that it imports
    /// (`Bolt`, or the `Fasteners` of `Fasteners::Bolt`).
    fn isClass(self: *DocCommentRule, engine: *linter.Linter, tree: *const ast.Tree, name: []const u8) !bool {
        if (std.mem.eql(u8, name, doc_block.NIL) or exceptions.isClass(name)) return true;
        for (manifest.core_namespaces) |known| if (std.mem.eql(u8, known, name)) return true;
        if (self.constants == null) self.constants = try constantsOf(engine.allocator, tree);
        return self.constants.?.contains(name[0 .. std.mem.find(u8, name, "::") orelse name.len]);
    }

    fn constantsOf(allocator: std.mem.Allocator, tree: *const ast.Tree) !std.StringHashMapUnmanaged(void) {
        var found: std.StringHashMapUnmanaged(void) = .empty;
        errdefer found.deinit(allocator);
        for (tree.nodes.items) |*node| switch (node.tag) {
            .class_stmt => try found.put(allocator, tree.getString(tree.className(tree.classStmt(node))), {}),
            .module_stmt => try found.put(allocator, tree.getString(tree.moduleStmt(node).name), {}),
            .assignment => try found.put(allocator, tree.getString(tree.assignment(node).name), {}),
            .import_stmt => for (tree.getAliasPairs(tree.importStmt(node).symbols)) |pair| {
                try found.put(allocator, tree.getString(if (pair.alias != .none) pair.alias else pair.original), {});
            },
            else => {},
        };
        return found;
    }

    /// The class of what the last statement of a def's `body` gives, as far as the script says.
    fn lastClass(engine: *const linter.Linter, tree: *const ast.Tree, body: ast.NodeIndex) ?[]const u8 {
        const block = tree.getNode(body) orelse return null;
        const stmts = tree.getNodes(tree.block(block).stmts);
        if (stmts.len == 0) return null;
        const last = tree.getNode(stmts[stmts.len - 1]) orelse return null;
        return engine.shapes.classOf(tree, if (last.tag == .return_stmt) tree.nodeIndex(last) else stmts[stmts.len - 1]);
    }

    fn allows(types: []const []const u8, class: []const u8) bool {
        for (types) |type_name| {
            const allowed = doc_block.classOf(type_name);
            if (std.mem.eql(u8, allowed, class) or std.mem.eql(u8, allowed, ANY)) return true;
            if (std.mem.eql(u8, allowed, ANY_SHAPE)) for (SHAPES) |shape| if (std.mem.eql(u8, shape, class)) return true;
        }
        return false;
    }
};
