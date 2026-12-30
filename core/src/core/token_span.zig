//! The tokens a subtree spans, for the byte range of a whole statement: where the
//! formatter keeps a trailing comment, what a lint fix deletes.

const std = @import("std");
const ast = @import("ast.zig");
const visitor = @import("visitor.zig");

/// The smallest token the subtree mentions: every node records its main token, and a
/// statement's leftmost node (a call's receiver, an assignment's name) has the first one.
pub fn first(tree: *const ast.Tree, node_idx: ast.NodeIndex) u32 {
    var walker: First = .{};
    visitor.walk(First, &walker, tree, node_idx) catch {};
    return walker.token;
}

/// The largest token the subtree mentions: every node's main token, and the closing token
/// of the nodes that record one (`)`, `]`, `end`, `}`).
pub fn last(tree: *const ast.Tree, node_idx: ast.NodeIndex) u32 {
    var walker: Last = .{};
    visitor.walk(Last, &walker, tree, node_idx) catch {};
    return walker.token;
}

/// The first and last token of every node under a root, worked out in one walk of the tree:
/// for a caller that asks about many nodes, nested ones among them. `first` and `last` walk
/// the node's whole subtree at each call, so the formatter, which asks at every level of a
/// nested list, took a time the depth cubed (1,400 brackets deep: 12 s).
pub const Spans = struct {
    /// By node index; a node the walk didn't reach has what `first` and `last` give `.none`.
    firsts: []u32,
    lasts: []u32,

    pub fn init(allocator: std.mem.Allocator, tree: *const ast.Tree, root: ast.NodeIndex) !Spans {
        const firsts = try allocator.alloc(u32, tree.nodes.items.len);
        errdefer allocator.free(firsts);
        const lasts = try allocator.alloc(u32, tree.nodes.items.len);
        errdefer allocator.free(lasts);
        @memset(firsts, (First{}).token);
        @memset(lasts, (Last{}).token);
        var walker: Walker = .{ .allocator = allocator, .firsts = firsts, .lasts = lasts };
        defer walker.open.deinit(allocator);
        visitor.walk(Walker, &walker, tree, root) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable, // the walker raises nothing else
        };
        return .{ .firsts = firsts, .lasts = lasts };
    }

    pub fn deinit(self: *Spans, allocator: std.mem.Allocator) void {
        allocator.free(self.firsts);
        allocator.free(self.lasts);
    }

    /// What `token_span.first` gives for the node.
    pub fn first(self: *const Spans, node_idx: ast.NodeIndex) u32 {
        return if (node_idx == .none) (First{}).token else self.firsts[@backingInt(node_idx)];
    }

    /// What `token_span.last` gives for the node.
    pub fn last(self: *const Spans, node_idx: ast.NodeIndex) u32 {
        return if (node_idx == .none) (Last{}).token else self.lasts[@backingInt(node_idx)];
    }

    /// Each node's own tokens as it is entered, folded into its parent's as it is left.
    const Walker = struct {
        allocator: std.mem.Allocator,
        firsts: []u32,
        lasts: []u32,
        /// The nodes entered and not yet left, outermost first.
        open: std.ArrayList(u32) = .empty,

        pub fn enterNode(self: *Walker, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
            const i = @backingInt(node_idx);
            var own_first: First = .{};
            try own_first.enterNode(tree, node_idx);
            var own_last: Last = .{};
            try own_last.enterNode(tree, node_idx);
            self.firsts[i] = own_first.token;
            self.lasts[i] = own_last.token;
            try self.open.append(self.allocator, i);
        }

        pub fn leaveNode(self: *Walker, _: *const ast.Tree, _: ast.NodeIndex) !void {
            const i = self.open.pop().?;
            const parent = self.open.getLastOrNull() orelse return;
            self.firsts[parent] = @min(self.firsts[parent], self.firsts[i]);
            self.lasts[parent] = @max(self.lasts[parent], self.lasts[i]);
        }
    };
};

const First = struct {
    token: u32 = std.math.maxInt(u32),

    pub fn enterNode(self: *First, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
        self.token = @min(self.token, tree.getNode(node_idx).?.main_token);
    }
};

const Last = struct {
    token: u32 = 0,

    pub fn enterNode(self: *Last, tree: *const ast.Tree, node_idx: ast.NodeIndex) !void {
        const node = tree.getNode(node_idx).?;
        const end: u32 = switch (node.tag) {
            .method_call => tree.methodCall(node).end_token,
            .if_stmt => tree.ifStmt(node).end_token,
            .def_stmt => tree.defStmt(node).end_token,
            .class_stmt => tree.classStmt(node).end_token,
            .module_stmt => tree.moduleStmt(node).end_token,
            .block => tree.block(node).end_token,
            .array_literal => tree.arrayLiteral(node).end_token,
            .hash_literal => tree.hashEndToken(node),
            else => 0,
        };
        self.token = @max(self.token, node.main_token, end);
    }
};
