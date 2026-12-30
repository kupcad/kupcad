//! The `array-append-in-loop` lint rule (`ArrayAppendInLoopRule`): flags an Array built
//! with `+=` in a loop, which copies the whole of it at every step.

const std = @import("std");
const ast = @import("../../../core/ast.zig");
const linter = @import("../linter.zig");
const LintRule = @import("rule.zig").LintRule;
const grows_in_loop = @import("grows_in_loop.zig");

/// The methods that give an Array whatever they are called on.
const ARRAY_METHODS = std.StaticStringMap(void).initComptime(.{ .{"to_a"}, .{"split"}, .{"keys"}, .{"values"} });

/// Reports `list += [...]` (or `list = list + [...]`) in a loop, where the variable is set
/// nowhere in that loop, so it grows from turn to turn: `+` makes a new Array of both each
/// time (another variable may hold the old one, which must not change), and 100,000 items
/// added so are copied five thousand million times, where `push` adds each in place. What is
/// added must be written as an Array (a literal, a `to_a`, `split`, `keys` or `values`, or a
/// `+` of one): a number counted up the same way is left alone.
pub const ArrayAppendInLoopRule = struct {
    pub const id = "array-append-in-loop";
    pub const description = "An Array built with += in a loop, copied whole at every step";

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
        try grows_in_loop.report(engine, tree, node_idx, writtenAsArray, id, "'{s}' grows by '+' in a loop, which copies the whole Array at every step: add to it in place with push (push(*items) for several)");
    }

    /// Whether `node_idx` is written as an Array.
    fn writtenAsArray(tree: *const ast.Tree, node_idx: ast.NodeIndex) bool {
        const node = tree.getNode(node_idx) orelse return false;
        return switch (node.tag) {
            .array_literal => true,
            .binary_op => grows_in_loop.sumOf(tree, node_idx, writtenAsArray),
            .method_call => ARRAY_METHODS.has(tree.getString(tree.methodCall(node).method_name)),
            else => false,
        };
    }
};
