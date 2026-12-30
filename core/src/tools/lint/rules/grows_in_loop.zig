//! What the rules of a value built up with `+` in a loop share (`string-append-in-loop`,
//! `array-append-in-loop`): which nodes are loops, and which variables of a loop's body grow
//! from turn to turn by adding what a rule takes for its kind of value.

const std = @import("std");
const ast = @import("../../../core/ast.zig");
const visitor = @import("../../../core/visitor.zig");
const token = @import("../../../core/token.zig");
const linter = @import("../linter.zig");

/// The methods whose block runs once per item or turn: with `while`, `until` and `for`,
/// what the rules take for a loop. A block of any other call (`CAD.with_config`, `ghost`,
/// `test`) runs once.
const ITERATORS = std.StaticStringMap(void).initComptime(.{
    .{"each"},   .{"each_with_index"}, .{"each_pair"},  .{"each_slice"}, .{"each_cons"},
    .{"times"},  .{"upto"},            .{"downto"},     .{"step"},       .{"loop"},
    .{"map"},    .{"flat_map"},        .{"select"},     .{"filter"},     .{"reject"},
    .{"reduce"}, .{"each_key"},        .{"each_value"},
});

/// Whether a node is written as the kind of value a rule looks for.
pub const WrittenAs = fn (tree: *const ast.Tree, node_idx: ast.NodeIndex) bool;

/// Reports as `id`, with `message` (which takes the variable's name), each `name += <one>`
/// (or `name = name + <one>`) in the loop `node_idx` is, if it is one, where the variable
/// is set nowhere in that loop, so it grows from turn to turn. `writtenAs` says what is
/// added is of the rule's kind: a number counted up the same way is left alone.
pub fn report(engine: *linter.Linter, tree: *const ast.Tree, node_idx: ast.NodeIndex, comptime writtenAs: WrittenAs, comptime id: []const u8, comptime message: []const u8) !void {
    const node = tree.getNode(node_idx) orelse return;
    const body = loopBody(tree, node);
    if (body == .none) return;

    var found: Body(writtenAs) = .{ .allocator = engine.allocator, .engine = engine };
    defer found.deinit();
    try visitor.walk(Body(writtenAs), &found, tree, body);
    for (found.appends.items) |append| {
        if (found.set.contains(append.name)) continue;
        try engine.report(id, append.loc, message, .{tree.getString(append.name)});
    }
}

/// Whether `node_idx` is a sum one of whose terms `writtenAs` takes: `a + "x"`, `[x] + a + b`.
pub fn sumOf(tree: *const ast.Tree, node_idx: ast.NodeIndex, comptime writtenAs: WrittenAs) bool {
    const node = tree.getNode(node_idx) orelse return false;
    if (node.tag != .binary_op) return false;
    const bin = tree.binaryExpr(node);
    return bin.op == .add and (writtenAs(tree, bin.left) or writtenAs(tree, bin.right));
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

/// What one loop's body holds, its own turns' alone: the code of a method, a lambda or a
/// class in it runs elsewhere, and a loop inside it is checked as a loop itself.
fn Body(comptime writtenAs: WrittenAs) type {
    return struct {
        allocator: std.mem.Allocator,
        engine: *const linter.Linter,
        /// Each variable one is added to.
        appends: std.ArrayList(Append) = .empty,
        /// Each variable set anew, which starts again every turn.
        set: std.AutoHashMapUnmanaged(ast.StringId, void) = .empty,
        /// How many nodes with turns or code of their own the walk is inside.
        inside: usize = 0,

        const Self = @This();
        const Append = struct { name: ast.StringId, loc: token.Location };

        fn deinit(self: *Self) void {
            self.appends.deinit(self.allocator);
            self.set.deinit(self.allocator);
        }

        fn standsApart(tree: *const ast.Tree, node: *const ast.Node) bool {
            return switch (node.tag) {
                .def_stmt, .class_stmt, .module_stmt, .singleton_class, .lambda_expr => true,
                else => loopBody(tree, node) != .none,
            };
        }

        pub fn enterNode(self: *Self, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
            const node = tree.getNode(node_idx).?;
            if (standsApart(tree, node)) self.inside += 1;
            if (self.inside > 0) return;
            switch (node.tag) {
                .assignment => {
                    const assignment = tree.assignment(node);
                    if (adds(tree, assignment)) {
                        try self.appends.append(self.allocator, .{ .name = assignment.name, .loc = self.engine.getLoc(node.main_token) });
                    } else if (assignment.op == null) try self.set.put(self.allocator, assignment.name, {});
                },
                .multiple_assignment => for (tree.getLhsExprs(tree.multipleAssignment(node).lhs)) |target| {
                    try self.set.put(self.allocator, target.name, {});
                },
                else => {},
            }
        }

        pub fn leaveNode(self: *Self, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
            if (standsApart(tree, tree.getNode(node_idx).?)) self.inside -= 1;
        }

        /// `name += <one>`, or `name = name + <one>`, with any more added after.
        fn adds(tree: *const ast.Tree, assignment: ast.Assignment) bool {
            if (assignment.op == .add) return writtenAs(tree, assignment.value);
            return assignment.op == null and startsSum(tree, assignment.value, assignment.name) and writtenAs(tree, assignment.value);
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
}
