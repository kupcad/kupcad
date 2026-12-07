//! A balanced ordered sequence of items, the caller's indices `0..capacity` (a treap: Seidel
//! and Aragon 1996; a binary search tree whose nodes are also a heap by a priority, so
//! that its depth is logarithmic in expectation). The order is the caller's: an item is
//! inserted where a descent that asks the caller at every node, east (right) or west
//! (left) of it, ends, so the tree needs no key, only a consistent order (a sweep's status,
//! whose order is the segments' at the sweep line, never stored). An item leaves by its
//! index, and its neighbours are found by the parent links, so neither asks the order
//! again. The priorities are a fixed mix of the index, so the shape, and the work a
//! descent counts, are the same on every run and platform. An `Augment` keeps a value
//! of each subtree (an interval tree's greatest end, `IntervalTree`) up to date through
//! every rotation and on the path from a changed node to the root.

const std = @import("std");

/// No item: an empty link.
pub const NONE: u32 = std.math.maxInt(u32);

/// An augmentation that keeps nothing.
pub const Plain = struct {
    pub fn update(_: *Plain, _: u32, _: u32, _: u32) void {}
};

/// A treap over the items `0..capacity`. `Augment.update(augment, node, left, right)` is
/// called whenever `node`'s children (`NONE` for none) or a descendant changed, children
/// before parents.
pub fn Treap(comptime Augment: type) type {
    return struct {
        const Self = @This();

        left: []u32,
        right: []u32,
        parent: []u32,
        /// Whether the item is in the tree.
        inside: []bool,
        root: u32 = NONE,
        augment: Augment,

        pub fn init(allocator: std.mem.Allocator, capacity: usize, augment: Augment) error{OutOfMemory}!Self {
            const left = try allocator.alloc(u32, capacity);
            errdefer allocator.free(left);
            const right = try allocator.alloc(u32, capacity);
            errdefer allocator.free(right);
            const parent = try allocator.alloc(u32, capacity);
            errdefer allocator.free(parent);
            const inside = try allocator.alloc(bool, capacity);
            @memset(inside, false);
            return .{ .left = left, .right = right, .parent = parent, .inside = inside, .augment = augment };
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            allocator.free(self.left);
            allocator.free(self.right);
            allocator.free(self.parent);
            allocator.free(self.inside);
            self.* = undefined;
        }

        /// Inserts `item`, not in the tree, where the descent ends that goes east of every
        /// node for which `east(ctx, node)` holds and west of the others: after every item
        /// the order puts west of it, when the order is consistent.
        pub fn insert(self: *Self, item: u32, ctx: anytype, comptime east: fn (@TypeOf(ctx), u32) bool) void {
            std.debug.assert(!self.inside[item]);
            var above: u32 = NONE;
            var go_east = false;
            var at = self.root;
            while (at != NONE) {
                above = at;
                go_east = east(ctx, at);
                at = if (go_east) self.right[at] else self.left[at];
            }
            self.left[item] = NONE;
            self.right[item] = NONE;
            self.parent[item] = above;
            self.inside[item] = true;
            if (above == NONE) {
                self.root = item;
            } else if (go_east) {
                self.right[above] = item;
            } else {
                self.left[above] = item;
            }
            self.augment.update(item, NONE, NONE);
            // Up while its priority is the smaller (a min-heap), then the path above it
            while (self.parent[item] != NONE and priority(item) < priority(self.parent[item])) self.rotateUp(item);
            self.updateFrom(self.parent[item]);
        }

        /// Takes `item`, in the tree, out of it.
        pub fn remove(self: *Self, item: u32) void {
            std.debug.assert(self.inside[item]);
            // Down to a leaf, the child of smaller priority taking its place each step
            while (self.left[item] != NONE or self.right[item] != NONE) {
                const l = self.left[item];
                const r = self.right[item];
                const child = if (l == NONE) r else if (r == NONE) l else if (priority(l) < priority(r)) l else r;
                self.rotateUp(child);
            }
            const above = self.parent[item];
            if (above == NONE) {
                self.root = NONE;
            } else if (self.left[above] == item) {
                self.left[above] = NONE;
            } else {
                self.right[above] = NONE;
            }
            self.inside[item] = false;
            self.updateFrom(above);
        }

        /// The first item of the order, or `NONE`.
        pub fn first(self: *const Self) u32 {
            var at = self.root;
            if (at == NONE) return NONE;
            while (self.left[at] != NONE) at = self.left[at];
            return at;
        }

        /// The item after `item` in the order, or `NONE`.
        pub fn next(self: *const Self, item: u32) u32 {
            return self.step(item, self.right, self.left);
        }

        /// The item before `item` in the order, or `NONE`.
        pub fn prev(self: *const Self, item: u32) u32 {
            return self.step(item, self.left, self.right);
        }

        fn step(self: *const Self, item: u32, toward: []const u32, away: []const u32) u32 {
            var at = toward[item];
            if (at != NONE) {
                while (away[at] != NONE) at = away[at];
                return at;
            }
            at = item;
            while (self.parent[at] != NONE) {
                const up = self.parent[at];
                if (away[up] == at) return up;
                at = up;
            }
            return NONE;
        }

        /// Turns `item` above its parent, keeping the order.
        fn rotateUp(self: *Self, item: u32) void {
            const up = self.parent[item];
            const top = self.parent[up];
            if (self.left[up] == item) {
                const middle = self.right[item];
                self.left[up] = middle;
                if (middle != NONE) self.parent[middle] = up;
                self.right[item] = up;
            } else {
                const middle = self.left[item];
                self.right[up] = middle;
                if (middle != NONE) self.parent[middle] = up;
                self.left[item] = up;
            }
            self.parent[up] = item;
            self.parent[item] = top;
            if (top == NONE) {
                self.root = item;
            } else if (self.left[top] == up) {
                self.left[top] = item;
            } else {
                self.right[top] = item;
            }
            self.augment.update(up, self.left[up], self.right[up]);
            self.augment.update(item, self.left[item], self.right[item]);
        }

        fn updateFrom(self: *Self, from: u32) void {
            var at = from;
            while (at != NONE) : (at = self.parent[at]) self.augment.update(at, self.left[at], self.right[at]);
        }

        /// An item's priority: a fixed bijective mix of its index (splitmix64's finalizer),
        /// so no two are equal and the shape is the same on every run.
        fn priority(item: u32) u64 {
            var z: u64 = @as(u64, item) +% 0x9e3779b97f4a7c15;
            z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
            z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
            return z ^ (z >> 31);
        }
    };
}

/// The intervals `[lo[i], hi[i]]` of the items `0..lo.len`, those inserted kept in a treap
/// ordered by `lo` (then the index), each subtree's greatest `hi` beside it (CLRS §14.3):
/// the inserted intervals that meet a query are found in time logarithmic in their count
/// plus their number. Each meeting is the two comparisons as written (`lo ≤ q_hi` and
/// `hi ≥ q_lo`), so a caller that keeps its own bounds' roundings asks exactly what a scan
/// over them would.
pub const IntervalTree = struct {
    tree: Treap(Greatest),

    pub fn init(allocator: std.mem.Allocator, lo: []const f64, hi: []const f64) error{OutOfMemory}!IntervalTree {
        std.debug.assert(lo.len == hi.len);
        const greatest = try allocator.alloc(f64, lo.len);
        errdefer allocator.free(greatest);
        return .{ .tree = try .init(allocator, lo.len, .{ .lo = lo, .hi = hi, .greatest = greatest }) };
    }

    pub fn deinit(self: *IntervalTree, allocator: std.mem.Allocator) void {
        allocator.free(self.tree.augment.greatest);
        self.tree.deinit(allocator);
    }

    pub fn insert(self: *IntervalTree, item: u32) void {
        self.tree.insert(item, Later{ .item = item, .lo = self.tree.augment.lo }, Later.east);
    }

    pub fn remove(self: *IntervalTree, item: u32) void {
        self.tree.remove(item);
    }

    pub fn contains(self: *const IntervalTree, item: u32) bool {
        return self.tree.inside[item];
    }

    /// Calls `visit(ctx, item)` for every inserted item whose interval meets `[q_lo, q_hi]`
    /// (`lo ≤ q_hi` and `hi ≥ q_lo`), in no particular order; returns how many nodes it
    /// looked at, for the callers' work counts.
    pub fn query(self: *const IntervalTree, q_lo: f64, q_hi: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) error{OutOfMemory}!void) error{OutOfMemory}!usize {
        return self.queryFrom(self.tree.root, q_lo, q_hi, ctx, visit);
    }

    fn queryFrom(self: *const IntervalTree, node: u32, q_lo: f64, q_hi: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) error{OutOfMemory}!void) error{OutOfMemory}!usize {
        const a = &self.tree.augment;
        if (node == NONE or !(a.greatest[node] >= q_lo)) return 1;
        var looked: usize = 1 + try self.queryFrom(self.tree.left[node], q_lo, q_hi, ctx, visit);
        // Every node east of this one starts no earlier
        if (!(a.lo[node] <= q_hi)) return looked;
        if (a.hi[node] >= q_lo) try visit(ctx, node);
        looked += try self.queryFrom(self.tree.right[node], q_lo, q_hi, ctx, visit);
        return looked;
    }

    /// The order: by `lo`, then by index.
    const Later = struct {
        item: u32,
        lo: []const f64,

        fn east(self: Later, node: u32) bool {
            return self.lo[self.item] > self.lo[node] or (self.lo[self.item] == self.lo[node] and self.item > node);
        }
    };

    /// Each subtree's greatest `hi`.
    const Greatest = struct {
        lo: []const f64,
        hi: []const f64,
        greatest: []f64,

        pub fn update(self: *Greatest, node: u32, left: u32, right: u32) void {
            var g = self.hi[node];
            if (left != NONE) g = @max(g, self.greatest[left]);
            if (right != NONE) g = @max(g, self.greatest[right]);
            self.greatest[node] = g;
        }
    };
};
