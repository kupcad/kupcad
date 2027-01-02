//! Which expressions of a script are solids, sketches or paths, as far as it says before it runs:
//! a primitive, a variable last assigned one or bound by a file's import (`import logo from
//! "./logo.svg"`), a method that keeps or makes one, a boolean of them. The linter feeds it
//! each assignment and import once their values are walked (`observe`), and each node that may
//! have names of its own as it goes in and out (`enter`, `leave`), and its rules ask `of` and
//! `resultOf`; the editor's hints keep one too.

const std = @import("std");
const ast = @import("../../core/ast.zig");
const manifest = @import("../../stdlib/manifest.zig");
const import_kind = @import("../../core/import_kind.zig");
const literals = @import("rules/literals.zig");

pub const Shape = enum {
    solid,
    sketch,
    path,

    /// The class a script sees the shape as.
    pub fn className(self: Shape) []const u8 {
        return switch (self) {
            .solid => "Solid",
            .sketch => "Sketch",
            .path => "Path",
        };
    }

    /// The shape as what a built-in gives back.
    fn result(self: Shape) manifest.Result {
        return switch (self) {
            .solid => .solid,
            .sketch => .sketch,
            .path => .path,
        };
    }

    /// Which shapes' methods, as the manifest binds them.
    pub fn on(self: Shape) manifest.On {
        return switch (self) {
            .solid => .solids,
            .sketch => .sketches,
            .path => .paths,
        };
    }
};

pub const Shapes = struct {
    /// Variables known to hold a solid or a sketch (the last assignment seen).
    vars: std.StringHashMapUnmanaged(Shape) = .empty,
    /// What the variables set since the outermost body being walked held before, the latest
    /// last, so the end of each body puts them back.
    replaced: std.ArrayList(Held) = .empty,
    /// What the variables that the parameters of the blocks being walked hide held, likewise.
    hidden: std.ArrayList(Held) = .empty,
    /// How long `replaced` and `hidden` were at the start of each body and block being walked.
    marks: std.ArrayList(usize) = .empty,
    /// How many bodies are being walked.
    bodies: usize = 0,

    const Held = struct { name: []const u8, shape: ?Shape };

    /// What names a node has of its own: a def's, a class's or a module's body its variables,
    /// gone at its end; a block or a lambda its parameters only, as it sets the variables around
    /// it.
    const Names = enum {
        variables,
        parameters,

        fn of(tag: ast.Tag) ?Names {
            return switch (tag) {
                .def_stmt, .class_stmt, .module_stmt, .singleton_class => .variables,
                .lambda_expr, .block => .parameters,
                else => null,
            };
        }
    };

    pub fn deinit(self: *Shapes, allocator: std.mem.Allocator) void {
        self.vars.deinit(allocator);
        self.replaced.deinit(allocator);
        self.hidden.deinit(allocator);
        self.marks.deinit(allocator);
        self.* = .{};
    }

    /// Before the walk goes into `node`: what its parameters hold is the call's to say, whatever
    /// a variable of the same name outside holds.
    pub fn enter(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, node: *const ast.Node) !void {
        const names = Names.of(node.tag) orelse return;
        switch (names) {
            .variables => {
                try self.marks.append(allocator, self.replaced.items.len);
                self.bodies += 1;
            },
            .parameters => try self.marks.append(allocator, self.hidden.items.len),
        }
        const params: ast.Span = switch (node.tag) {
            .def_stmt => tree.defStmt(node).params,
            .lambda_expr => tree.lambdaExpr(node).params,
            .block => tree.block(node).params,
            else => .empty,
        };
        try self.hide(allocator, tree, params, names);
    }

    /// Once the walk leaves `node`: the names it had of its own hold again what they held.
    pub fn leave(self: *Shapes, allocator: std.mem.Allocator, node: *const ast.Node) !void {
        switch (Names.of(node.tag) orelse return) {
            .variables => {
                const mark = self.marks.pop().?;
                self.bodies -= 1;
                while (self.replaced.items.len > mark) {
                    const held = self.replaced.pop().?;
                    try self.put(allocator, held.name, held.shape);
                }
            },
            .parameters => {
                const mark = self.marks.pop().?;
                while (self.hidden.items.len > mark) {
                    const held = self.hidden.pop().?;
                    try self.set(allocator, held.name, held.shape);
                }
            },
        }
    }

    fn hide(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, params: ast.Span, names: Names) !void {
        for (tree.getParams(params)) |param| {
            if (param.name == .none) {
                try self.hide(allocator, tree, param.pattern, names);
                continue;
            }
            const name = tree.getString(param.name);
            if (names == .parameters) try self.hidden.append(allocator, .{ .name = name, .shape = self.vars.get(name) });
            try self.set(allocator, name, null);
        }
    }

    /// Makes `name` hold `shape` (null: nothing known), kept for the end of the body being walked.
    fn set(self: *Shapes, allocator: std.mem.Allocator, name: []const u8, shape: ?Shape) !void {
        if (self.bodies > 0) try self.replaced.append(allocator, .{ .name = name, .shape = self.vars.get(name) });
        try self.put(allocator, name, shape);
    }

    fn put(self: *Shapes, allocator: std.mem.Allocator, name: []const u8, shape: ?Shape) !void {
        if (shape) |known| try self.vars.put(allocator, name, known) else _ = self.vars.remove(name);
    }

    /// Records what an assignment at `node` makes its variable, or what a file's import
    /// binds its name to (the value its built-in gives); any other node is ignored.
    pub fn observe(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, node: *const ast.Node) !void {
        if (node.tag == .import_stmt) return self.observeImport(allocator, tree, node);
        if (node.tag != .assignment) return;
        const a = tree.assignment(node);
        if (a.op != null) return;
        try self.set(allocator, tree.getString(a.name), self.of(tree, a.value));
    }

    /// Whether the expression at `idx` is a solid or a sketch, if the script says.
    pub fn of(self: *const Shapes, tree: *const ast.Tree, idx: ast.NodeIndex) ?Shape {
        const node = tree.getNode(idx) orelse return null;
        return switch (node.tag) {
            .identifier => self.vars.get(tree.nodeString(node)),
            .binary_op => blk: {
                const b = tree.binaryExpr(node);
                break :blk switch (b.op) {
                    .add, .subtract, .bitwise_and => self.of(tree, b.left) orelse self.of(tree, b.right),
                    else => null,
                };
            },
            .method_call => shapeOf(self.resultOf(tree, tree.methodCall(node)) orelse return null),
            else => null,
        };
    }

    /// What `call` gives back, when it is surely a built-in's: a global function's, or a method's
    /// on a shape the script shows, whose own kind stands for `receiver`. What each gives comes
    /// from the manifest (it was three lists kept here by hand).
    pub fn resultOf(self: *const Shapes, tree: *const ast.Tree, call: ast.MethodCall) ?manifest.Result {
        if (call.receiver == .none) return globalResult(tree, call);
        const receiver = self.of(tree, call.receiver) orelse return null;
        const result = manifest.methodResultOf(tree.getString(call.method_name)) orelse return null;
        // Of the receiver's own kind: a Path's `translate` was typed `: Sketch`
        if (result == .receiver) return receiver.result();
        return result;
    }

    /// The class of what the expression at `idx` gives, as far as the script says: a literal's, a
    /// shape's, a built-in's result's.
    pub fn classOf(self: *const Shapes, tree: *const ast.Tree, idx: ast.NodeIndex) ?[]const u8 {
        const node = tree.getNode(idx) orelse return null;
        return switch (node.tag) {
            .number => "Number",
            .string, .interpolated_string => "String",
            .symbol, .interpolated_symbol => "Symbol",
            .boolean => "Boolean",
            .nil => "NilClass",
            .array_literal => "Array",
            .hash_literal => "Map",
            .lambda_expr => "Proc",
            .method_call => (self.resultOf(tree, tree.methodCall(node)) orelse return null).className(),
            else => (self.of(tree, idx) orelse return null).className(),
        };
    }

    fn observeImport(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, node: *const ast.Node) !void {
        const stmt = tree.importStmt(node);
        // Braces name keys of the file's value, not the value
        if (stmt.braced) return;
        const importer = import_kind.ofImport(tree, stmt).importer() orelse return;
        const shape = shapeOf(manifest.resultOf(importer) orelse return) orelse return;
        for (tree.getAliasPairs(stmt.symbols)) |pair| {
            try self.set(allocator, tree.getString(if (pair.alias != .none) pair.alias else pair.original), shape);
        }
    }

    fn shapeOf(result: manifest.Result) ?Shape {
        return switch (result) {
            .solid => .solid,
            .sketch => .sketch,
            .path => .path,
            else => null,
        };
    }
};

/// What a call of a built-in global function gives back: the manifest's result, or the one
/// its `result_when` keyword gives as `true` (`import_svg(path, paths: true)`, an Array);
/// null when it isn't a built-in, or gives that keyword a value only the run knows.
fn globalResult(tree: *const ast.Tree, call: ast.MethodCall) ?manifest.Result {
    const name = tree.getString(call.method_name);
    const result = manifest.resultOf(name) orelse return null;
    const when = manifest.resultWhenOf(name) orelse return result;
    const arg = literals.keyword(tree, call, when.keyword) orelse return result;
    const value = tree.getNode(arg.value) orelse return null;
    return switch (value.tag) {
        .boolean => if (tree.boolean(value)) when.result else result,
        .nil => result,
        else => null,
    };
}
