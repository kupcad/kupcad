//! Which expressions of a script are solids, sketches or paths, as far as it says before it runs:
//! a primitive, a variable last assigned one or bound by a file's import (`import logo from
//! "./logo.svg"`), a method that keeps or makes one, a boolean of them. The linter feeds it
//! each node as it goes in and out (`enter`, `leave`), and each assignment and import once their
//! values are walked (`observe`), and its rules ask `of`, `resultOf` and `classOf`; the editor's
//! hints keep one too. What it says is sure, as some rules report errors by it: after an `if` or
//! a loop a variable has a shape only when it has it whichever way the run went.

const std = @import("std");
const ast = @import("../../core/ast.zig");
const manifest = @import("../../stdlib/manifest.zig");
const import_kind = @import("../../core/import_kind.zig");
const visitor = @import("../../core/visitor.zig");
const literals = @import("rules/literals.zig");

/// How many times round a loop's assignments are read for what they leave known.
const MAX_ROUNDS = 8;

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
    /// Variables known to hold a solid or a sketch where the walk is: on every way there.
    vars: std.StringHashMapUnmanaged(Known) = .empty,
    /// What each variable set so far held before, the latest last: a part of the script that may
    /// not run, or has variables of its own, is undone at its end.
    changes: std.ArrayList(Held) = .empty,
    /// The parts being walked that are undone at their end, innermost last.
    parts: std.ArrayList(Part) = .empty,
    /// The statements being walked that run one part or another, innermost last.
    forks: std.ArrayList(Fork) = .empty,
    /// What the variables set in each branch walked so far of each of `forks` hold at its end.
    endings: std.ArrayList(Ending) = .empty,
    /// The branches of `forks`, and the `ensure` after them, each with its statement.
    branches: std.AutoHashMapUnmanaged(ast.NodeIndex, ast.NodeIndex) = .empty,
    /// How many bodies that run when they are called (a def's, a lambda's) are being walked.
    calls: usize = 0,
    /// The names the script gives a value in more than one place, read when first asked for.
    reassigned: ?Names = null,

    const Known = struct {
        shape: Shape,
        /// `calls` where it was set: a body called later may find another value in it.
        calls: usize,
    };
    const Held = struct { name: []const u8, known: ?Known };
    const Ending = struct { name: []const u8, shape: ?Shape };
    const Names = std.StringHashMapUnmanaged(void);

    const Part = struct {
        /// How long `changes` was at its start.
        start: usize,
        /// Its variables are its own (a def's body, a class's), gone at its end.
        own: bool = false,
        /// Its own parameters (a block's).
        params: ast.Span = .empty,
    };

    const Fork = struct {
        /// How long `endings` was at its start.
        start: usize,
        branches: usize = 0,
        /// One of the branches runs, whatever happens: an `if` with an `else`.
        always: bool = false,
    };

    pub fn deinit(self: *Shapes, allocator: std.mem.Allocator) void {
        self.vars.deinit(allocator);
        self.changes.deinit(allocator);
        self.parts.deinit(allocator);
        self.forks.deinit(allocator);
        self.endings.deinit(allocator);
        self.branches.deinit(allocator);
        if (self.reassigned) |*names| names.deinit(allocator);
        self.* = .{};
    }

    /// Before the walk goes into the node at `idx`.
    pub fn enter(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, idx: ast.NodeIndex) !void {
        const node = tree.getNode(idx) orelse return;
        if (self.branches.get(idx)) |statement| try self.enterBranch(allocator, tree, idx, statement);
        switch (node.tag) {
            .def_stmt => {
                try self.parts.append(allocator, .{ .start = self.changes.items.len, .own = true });
                try self.enterCalled(allocator, tree);
                try self.forget(allocator, tree, tree.defStmt(node).params);
            },
            .class_stmt, .module_stmt, .singleton_class => try self.parts.append(allocator, .{ .start = self.changes.items.len, .own = true }),
            // Runs when it is called, if it is
            .lambda_expr => {
                const params = tree.lambdaExpr(node).params;
                try self.forks.append(allocator, .{ .start = self.endings.items.len, .branches = 1 });
                try self.parts.append(allocator, .{ .start = self.changes.items.len, .params = params });
                try self.enterCalled(allocator, tree);
                try self.forget(allocator, tree, params);
            },
            else => if (isFork(tree, node)) {
                // Its condition is read each time round too
                if (node.tag == .while_stmt) try self.forgetUnsteady(allocator, tree, idx);
                try self.enterFork(allocator, tree, idx, node);
            },
        }
    }

    /// Once the walk leaves the node at `idx`.
    pub fn leave(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, idx: ast.NodeIndex) !void {
        const node = tree.getNode(idx) orelse return;
        switch (node.tag) {
            .def_stmt => {
                self.calls -= 1;
                try self.leavePart(allocator, tree);
            },
            .class_stmt, .module_stmt, .singleton_class => try self.leavePart(allocator, tree),
            .lambda_expr => {
                self.calls -= 1;
                try self.leavePart(allocator, tree);
                try self.join(allocator);
                _ = self.forks.pop();
            },
            else => if (isFork(tree, node)) {
                try self.join(allocator);
                _ = self.forks.pop();
            },
        }
        const branch = self.branches.fetchRemove(idx) orelse return;
        if (!isEnsure(tree, idx, branch.value)) try self.leavePart(allocator, tree);
    }

    /// Whether `node` runs some of its parts or none: an `if`, a loop, the block given to a call.
    fn isFork(tree: *const ast.Tree, node: *const ast.Node) bool {
        return switch (node.tag) {
            .if_stmt, .ternary_op, .case_stmt, .while_stmt, .for_stmt => true,
            .method_call => tree.methodCall(node).block != .none,
            .super_call => tree.superCall(node).block != .none,
            .begin_stmt => tree.getRescueClauses(tree.beginStmt(node).rescues).len > 0,
            .binary_op => switch (tree.binaryExpr(node).op) {
                .logical_and, .logical_or => true,
                else => false,
            },
            else => false,
        };
    }

    fn enterFork(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, idx: ast.NodeIndex, node: *const ast.Node) !void {
        var fork: Fork = .{ .start = self.endings.items.len };
        switch (node.tag) {
            .if_stmt => {
                const stmt = tree.ifStmt(node);
                try self.addBranch(allocator, &fork, idx, stmt.then_branch);
                try self.addBranch(allocator, &fork, idx, stmt.else_branch);
                fork.always = fork.branches == 2;
            },
            .ternary_op => {
                const expr = tree.ternaryExpr(node);
                try self.addBranch(allocator, &fork, idx, expr.then_branch);
                try self.addBranch(allocator, &fork, idx, expr.else_branch);
                fork.always = true;
            },
            .case_stmt => {
                const stmt = tree.caseStmt(node);
                for (tree.getWhenBranches(stmt.when_branches)) |when| try self.addBranch(allocator, &fork, idx, when.body);
                try self.addBranch(allocator, &fork, idx, stmt.else_branch);
                fork.always = stmt.else_branch != .none;
            },
            .begin_stmt => {
                const stmt = tree.beginStmt(node);
                try self.addBranch(allocator, &fork, idx, stmt.body);
                for (tree.getRescueClauses(stmt.rescues)) |clause| try self.addBranch(allocator, &fork, idx, clause.body);
                if (stmt.ensure_body != .none) try self.branches.put(allocator, stmt.ensure_body, idx);
                fork.always = true;
            },
            .while_stmt => try self.addBranch(allocator, &fork, idx, tree.whileStmt(node).body),
            .for_stmt => try self.addBranch(allocator, &fork, idx, tree.forStmt(node).body),
            .method_call => try self.addBranch(allocator, &fork, idx, tree.methodCall(node).block),
            .super_call => try self.addBranch(allocator, &fork, idx, tree.superCall(node).block),
            .binary_op => try self.addBranch(allocator, &fork, idx, tree.binaryExpr(node).right),
            else => unreachable, // none is a fork (isFork)
        }
        try self.forks.append(allocator, fork);
    }

    fn addBranch(self: *Shapes, allocator: std.mem.Allocator, fork: *Fork, statement: ast.NodeIndex, branch: ast.NodeIndex) !void {
        if (branch == .none) return;
        try self.branches.put(allocator, branch, statement);
        fork.branches += 1;
    }

    /// Starts a branch of `statement`, with what the statement itself sets there.
    fn enterBranch(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, idx: ast.NodeIndex, statement: ast.NodeIndex) !void {
        // After the branches, whichever ran
        if (isEnsure(tree, idx, statement)) return self.join(allocator);

        const node = tree.getNode(idx).?;
        const params: ast.Span = if (node.tag == .block) tree.block(node).params else .empty;
        try self.parts.append(allocator, .{ .start = self.changes.items.len, .params = params });
        const around = tree.getNode(statement).?;
        switch (around.tag) {
            .method_call, .super_call => try self.forgetUnsteady(allocator, tree, idx),
            .for_stmt => {
                try self.forgetUnsteady(allocator, tree, idx);
                try self.forgetAssigned(allocator, tree, tree.forStmt(around).targets);
            },
            .begin_stmt => for (tree.getRescueClauses(tree.beginStmt(around).rescues)) |clause| {
                if (clause.body != idx) continue;
                // The body stopped at any of its lines
                try self.forgetUnsteady(allocator, tree, tree.beginStmt(around).body);
                if (clause.variable != .none) try self.set(allocator, tree.getString(clause.variable), null);
            },
            else => {},
        }
        try self.forget(allocator, tree, params);
    }

    /// Goes into a body that runs when it is called.
    fn enterCalled(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree) !void {
        if (self.reassigned == null) self.reassigned = try reassignedIn(allocator, tree);
        self.calls += 1;
    }

    fn reassignedIn(allocator: std.mem.Allocator, tree: *const ast.Tree) !Names {
        var found: Assignments = .{ .allocator = allocator };
        defer found.deinit();
        for (0..tree.nodes.items.len) |i| try found.enterNode(tree, @fromBackingInt(@intCast(i)));
        var once: Names = .empty;
        defer once.deinit(allocator);
        var twice: Names = .empty;
        errdefer twice.deinit(allocator);
        for (found.all.items) |assigned| {
            if ((try once.getOrPut(allocator, assigned.name)).found_existing) try twice.put(allocator, assigned.name, {});
        }
        return twice;
    }

    /// Before a part of the script that may run again and again, or after one that may have stopped
    /// anywhere: what a variable holds is known when each value the part gives it is of the shape
    /// it had before.
    fn forgetUnsteady(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, part: ast.NodeIndex) !void {
        var found: Assignments = .{ .allocator = allocator };
        defer found.deinit();
        try visitor.walk(Assignments, &found, tree, part);
        // What is forgotten may be in the next one's value: until nothing more is. Each time
        // round reads them all, so a long chain of them is given up on.
        for (0..MAX_ROUNDS) |_| {
            var steady = true;
            for (found.all.items) |assigned| {
                const held = self.shapeIn(assigned.name) orelse continue;
                if (found.parameters.count() == 0) if (assigned.value) |a| {
                    const value = self.of(tree, a.value);
                    if (held == if (a.op) |op| combined(op, held, value) else value) continue;
                };
                try self.set(allocator, assigned.name, null);
                steady = false;
            }
            if (steady) return;
        }
        for (found.all.items) |assigned| try self.set(allocator, assigned.name, null);
    }

    /// What a part of a script gives a value to, but for the variables of its defs and classes.
    const Assignments = struct {
        allocator: std.mem.Allocator,
        all: std.ArrayList(Assigned) = .empty,
        /// The names its blocks and lambdas take: inside them, not the variables outside.
        parameters: Names = .empty,

        /// Null for a value not written beside it (`a, b = list`).
        const Assigned = struct { name: []const u8, value: ?ast.Assignment = null };

        fn deinit(self: *Assignments) void {
            self.all.deinit(self.allocator);
            self.parameters.deinit(self.allocator);
        }

        pub fn enterNode(self: *Assignments, tree: *const ast.Tree, idx: ast.NodeIndex) !void {
            const node = tree.getNode(idx) orelse return;
            switch (node.tag) {
                .assignment => {
                    const a = tree.assignment(node);
                    try self.all.append(self.allocator, .{ .name = tree.getString(a.name), .value = a });
                },
                .multiple_assignment => try self.addTargets(tree, tree.multipleAssignment(node).lhs),
                .for_stmt => try self.addTargets(tree, tree.forStmt(node).targets),
                .begin_stmt => for (tree.getRescueClauses(tree.beginStmt(node).rescues)) |clause| {
                    if (clause.variable != .none) try self.all.append(self.allocator, .{ .name = tree.getString(clause.variable) });
                },
                .import_stmt => for (tree.getAliasPairs(tree.importStmt(node).symbols)) |pair| {
                    try self.all.append(self.allocator, .{ .name = tree.getString(if (pair.alias != .none) pair.alias else pair.original) });
                },
                .block => try addNames(&self.parameters, self.allocator, tree, tree.block(node).params),
                .lambda_expr => try addNames(&self.parameters, self.allocator, tree, tree.lambdaExpr(node).params),
                else => {},
            }
        }

        fn addTargets(self: *Assignments, tree: *const ast.Tree, targets: ast.Span) !void {
            for (tree.getLhsExprs(targets)) |target| {
                if (target.name != .none) try self.all.append(self.allocator, .{ .name = tree.getString(target.name) });
            }
        }
    };

    fn isEnsure(tree: *const ast.Tree, idx: ast.NodeIndex, statement: ast.NodeIndex) bool {
        const node = tree.getNode(statement).?;
        return node.tag == .begin_stmt and tree.beginStmt(node).ensure_body == idx;
    }

    /// Undoes what the innermost part set, kept among its fork's `endings` unless its own.
    fn leavePart(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree) !void {
        const part = self.parts.pop().?;
        if (self.changes.items.len == part.start) return;
        var done: Names = .empty;
        defer done.deinit(allocator);
        try addNames(&done, allocator, tree, part.params);
        while (self.changes.items.len > part.start) {
            const held = self.changes.pop().?;
            if (!part.own and !(try done.getOrPut(allocator, held.name)).found_existing) {
                try self.endings.append(allocator, .{ .name = held.name, .shape = self.shapeIn(held.name) });
            }
            try self.put(allocator, held.name, held.known);
        }
    }

    fn addNames(names: *Names, allocator: std.mem.Allocator, tree: *const ast.Tree, params: ast.Span) !void {
        for (tree.getParams(params)) |param| {
            if (param.name == .none) try addNames(names, allocator, tree, param.pattern) else try names.put(allocator, tree.getString(param.name), {});
        }
    }

    /// After the branches of the innermost fork: a variable holds what each way through leaves
    /// in it, when that is the same.
    fn join(self: *Shapes, allocator: std.mem.Allocator) !void {
        const fork = self.forks.items[self.forks.items.len - 1];
        if (self.endings.items.len == fork.start) return;
        const Left = struct { shape: ?Shape, branches: usize };
        var left: std.StringHashMapUnmanaged(Left) = .empty;
        defer left.deinit(allocator);
        for (self.endings.items[fork.start..]) |ending| {
            const entry = try left.getOrPut(allocator, ending.name);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .shape = ending.shape, .branches = 1 };
                continue;
            }
            if (entry.value_ptr.shape != ending.shape) entry.value_ptr.shape = null;
            entry.value_ptr.branches += 1;
        }
        self.endings.shrinkRetainingCapacity(fork.start);
        var it = left.iterator();
        while (it.next()) |entry| {
            const surely = fork.always and entry.value_ptr.branches == fork.branches;
            const shape = entry.value_ptr.shape;
            const same = surely or shape == self.shapeIn(entry.key_ptr.*);
            try self.set(allocator, entry.key_ptr.*, if (same) shape else null);
        }
    }

    /// What `params` hold is the call's to say, whatever variables of their names outside hold.
    fn forget(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, params: ast.Span) !void {
        for (tree.getParams(params)) |param| {
            if (param.name == .none) try self.forget(allocator, tree, param.pattern) else try self.set(allocator, tree.getString(param.name), null);
        }
    }

    fn forgetAssigned(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, targets: ast.Span) !void {
        for (tree.getLhsExprs(targets)) |target| {
            if (target.name != .none) try self.set(allocator, tree.getString(target.name), null);
        }
    }

    /// Makes `name` hold `shape` (null: nothing known), to be undone with the part around it.
    fn set(self: *Shapes, allocator: std.mem.Allocator, name: []const u8, shape: ?Shape) !void {
        if (self.parts.items.len > 0) try self.changes.append(allocator, .{ .name = name, .known = self.vars.get(name) });
        try self.put(allocator, name, if (shape) |known| .{ .shape = known, .calls = self.calls } else null);
    }

    /// What the variable `name` holds where the walk is.
    fn shapeIn(self: *const Shapes, name: []const u8) ?Shape {
        const held = self.vars.get(name) orelse return null;
        if (held.calls < self.calls and self.reassigned.?.contains(name)) return null;
        return held.shape;
    }

    fn put(self: *Shapes, allocator: std.mem.Allocator, name: []const u8, value: ?Known) !void {
        if (value) |known| try self.vars.put(allocator, name, known) else _ = self.vars.remove(name);
    }

    /// Records what an assignment at `node` makes its variable, or what a file's import
    /// binds its name to (the value its built-in gives); any other node is ignored.
    pub fn observe(self: *Shapes, allocator: std.mem.Allocator, tree: *const ast.Tree, node: *const ast.Node) !void {
        switch (node.tag) {
            .import_stmt => try self.observeImport(allocator, tree, node),
            .multiple_assignment => try self.forgetAssigned(allocator, tree, tree.multipleAssignment(node).lhs),
            .assignment => {
                const a = tree.assignment(node);
                const name = tree.getString(a.name);
                const value = self.of(tree, a.value);
                try self.set(allocator, name, if (a.op) |op| combined(op, self.shapeIn(name), value) else value);
            },
            else => {},
        }
    }

    /// What `left op right` gives.
    fn combined(op: ast.BinaryOp, left: ?Shape, right: ?Shape) ?Shape {
        return switch (op) {
            .add, .subtract, .bitwise_and => left orelse right,
            // A shape is true: `a || b` is `a`, and `a && b` is `b`
            .logical_or => left,
            .logical_and => if (left == null) null else right,
            else => null,
        };
    }

    /// Whether the expression at `idx` is a solid or a sketch, if the script says.
    pub fn of(self: *const Shapes, tree: *const ast.Tree, idx: ast.NodeIndex) ?Shape {
        const node = tree.getNode(idx) orelse return null;
        return switch (node.tag) {
            .identifier => self.shapeIn(tree.nodeString(node)),
            .binary_op => blk: {
                const b = tree.binaryExpr(node);
                break :blk combined(b.op, self.of(tree, b.left), self.of(tree, b.right));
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
