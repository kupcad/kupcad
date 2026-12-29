//! The `string-append-in-loop` lint rule (`StringAppendInLoopRule`): flags a String built
//! with `+=` in a loop, which copies the whole text at every step.

const std = @import("std");
const ast = @import("../../../core/ast.zig");
const visitor = @import("../../../core/visitor.zig");
const token = @import("../../../core/token.zig");
const linter = @import("../linter.zig");
const LintRule = @import("rule.zig").LintRule;

/// The methods whose block runs once per item or turn: with `while`, `until` and `for`,
/// what the rule takes for a loop. A block of any other call (`CAD.with_config`, `ghost`,
/// `test`) runs once.
const ITERATORS = std.StaticStringMap(void).initComptime(.{
    .{"each"},      .{"each_with_index"}, .{"each_pair"}, .{"each_slice"}, .{"each_cons"},
    .{"times"},     .{"upto"},            .{"downto"},    .{"step"},       .{"loop"},
    .{"map"},       .{"flat_map"},        .{"select"},    .{"filter"},     .{"reject"},
    .{"reduce"},    .{"each_key"},        .{"each_value"},
});

/// The methods that give a String whatever they are called on.
const STRING_METHODS = std.StaticStringMap(void).initComptime(.{ .{"to_s"}, .{"inspect"}, .{"join"} });

/// Reports `text += "..."` (or `text = text + "..."`) in a loop, where the variable is set
/// nowhere in that loop, so it grows from turn to turn: a String never changes, each `+`
/// makes a new one, and 160,000 lines appended so took half a minute where an Array joined
/// once takes a fraction of a second. What is added must be written as a String (a literal,
/// one with `#{}`, a `to_s`, `inspect` or `join`, or a `+` of one): a number counted up the
/// same way is left alone.
pub const StringAppendInLoopRule = struct {
    pub const id = "string-append-in-loop";
    pub const description = "A String built with += in a loop, copied whole at every step";

    pub fn rule(self: *@This()) LintRule {
        return .{
            .id = id,
            .ptr = self,
            .vtable = &.{
                .checkNode = checkNode,
            },
        };
    }

    fn checkNode(_: *anyopaque, engine: *linter.Linter, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
        const node = tree.getNode(node_idx) orelse return;
        const body = loopBody(tree, node);
        if (body == .none) return;

        var found: Body = .{ .allocator = engine.allocator, .engine = engine };
        defer found.deinit();
        try visitor.walk(Body, &found, tree, body);
        for (found.appends.items) |append| {
            if (found.set.contains(append.name)) continue;
            const name = tree.getString(append.name);
            try engine.report(id, append.loc, "'{s}' grows by '+' in a loop, which copies the whole String at every step: collect the pieces in an Array and join them once", .{name});
        }
    }

    /// The body of the loop `node` is, or none: a `while`'s, a `for`'s, or the block of a
    /// call to one of the ITERATORS.
    fn loopBody(tree: *const ast.Tree, node: *const ast.Node) ast.NodeIndex {
        return switch (node.tag) {
            .while_stmt => tree.whileStmt(node).body,
            .for_stmt => tree.forStmt(node).body,
            .method_call => body: {
                const call = tree.methodCall(node);
                break :body if (call.block != .none and ITERATORS.has(tree.getString(call.method_name))) call.block else .none;
            },
            else => .none,
        };
    }

    /// Whether `node_idx` is written as a String.
    fn writtenAsString(tree: *const ast.Tree, node_idx: ast.NodeIndex) bool {
        const node = tree.getNode(node_idx) orelse return false;
        return switch (node.tag) {
            .string, .interpolated_string => true,
            .binary_op => text: {
                const bin = tree.binaryExpr(node);
                break :text bin.op == .add and (writtenAsString(tree, bin.left) or writtenAsString(tree, bin.right));
            },
            .method_call => STRING_METHODS.has(tree.getString(tree.methodCall(node).method_name)),
            else => false,
        };
    }

    /// What one loop's body holds, its own turns' alone: the code of a method, a lambda or a
    /// class in it runs elsewhere, and a loop inside it is checked as a loop itself.
    const Body = struct {
        allocator: std.mem.Allocator,
        engine: *const linter.Linter,
        /// Each variable a String is added to.
        appends: std.ArrayList(Append) = .empty,
        /// Each variable set anew, which starts its text again every turn.
        set: std.AutoHashMapUnmanaged(ast.StringId, void) = .empty,
        /// How many nodes with turns or code of their own the walk is inside.
        inside: usize = 0,

        const Append = struct { name: ast.StringId, loc: token.Location };

        fn deinit(self: *Body) void {
            self.appends.deinit(self.allocator);
            self.set.deinit(self.allocator);
        }

        fn standsApart(tree: *const ast.Tree, node: *const ast.Node) bool {
            return switch (node.tag) {
                .def_stmt, .class_stmt, .module_stmt, .singleton_class, .lambda_expr => true,
                else => loopBody(tree, node) != .none,
            };
        }

        pub fn enterNode(self: *Body, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
            const node = tree.getNode(node_idx).?;
            if (standsApart(tree, node)) self.inside += 1;
            if (self.inside > 0) return;
            switch (node.tag) {
                .assignment => {
                    const assignment = tree.assignment(node);
                    if (addsString(tree, assignment)) {
                        try self.appends.append(self.allocator, .{ .name = assignment.name, .loc = self.engine.getLoc(node.main_token) });
                    } else if (assignment.op == null) try self.set.put(self.allocator, assignment.name, {});
                },
                .multiple_assignment => for (tree.getLhsExprs(tree.multipleAssignment(node).lhs)) |target| {
                    try self.set.put(self.allocator, target.name, {});
                },
                else => {},
            }
        }

        pub fn leaveNode(self: *Body, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
            if (standsApart(tree, tree.getNode(node_idx).?)) self.inside -= 1;
        }

        /// `name += <a String>`, or `name = name + <a String>`, with any more added after.
        fn addsString(tree: *const ast.Tree, assignment: ast.Assignment) bool {
            if (assignment.op == .add) return writtenAsString(tree, assignment.value);
            return assignment.op == null and startsSum(tree, assignment.value, assignment.name) and writtenAsString(tree, assignment.value);
        }

        /// Whether `node_idx` is a sum (`a + b + c`) whose first term is the variable `name`.
        fn startsSum(tree: *const ast.Tree, node_idx: ast.NodeIndex, name: ast.StringId) bool {
            const node = tree.getNode(node_idx) orelse return false;
            if (node.tag != .binary_op) return false;
            const bin = tree.binaryExpr(node);
            if (bin.op != .add) return false;
            const left = tree.getNode(bin.left) orelse return false;
            return (left.tag == .identifier and tree.stringId(left) == name) or startsSum(tree, bin.left, name);
        }
    };
};
