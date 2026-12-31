//! The `string-append-in-loop` lint rule (`StringAppendInLoopRule`): flags a String built
//! with `+=` in a loop, which copies the whole text at every step.

const std = @import("std");
const ast = @import("../../../core/ast.zig");
const linter = @import("../linter.zig");
const LintRule = @import("rule.zig").LintRule;
const grows_in_loop = @import("grows_in_loop.zig");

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
        try grows_in_loop.report(engine, tree, node_idx, writtenAsString, id, "'{s}' grows by '+' in a loop, which copies the whole String at every step: collect the pieces in an Array and join them once");
    }

    /// Whether `node_idx` is written as a String.
    fn writtenAsString(tree: *const ast.Tree, node_idx: ast.NodeIndex) bool {
        const node = tree.getNode(node_idx) orelse return false;
        return switch (node.tag) {
            .string, .interpolated_string => true,
            .binary_op => grows_in_loop.sumOf(tree, node_idx, writtenAsString),
            .method_call => STRING_METHODS.has(tree.getString(tree.methodCall(node).method_name)),
            else => false,
        };
    }
};
