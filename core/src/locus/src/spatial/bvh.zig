//! A bounding-volume hierarchy over boxes (RTCD ch. 6, docs/architecture.md §12): built
//! top-down by splitting at the mean of the centres where they spread the most (object-median when the
//! mean leaves a side empty), leaves of at most `LEAF_SIZE` items, stored as a flat array
//! in preorder (a node's left child follows it; `right` names the right child; a leaf holds
//! its items' range). Queries descend with an explicit stack, so no recursion and no
//! allocation per query. The items are the caller's indices; the tree keeps a copy of
//! their boxes. Under a test's reference scan (`scan.zig`) every query visits the items
//! whose boxes meet it in index order, as a full scan does.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const scan = @import("scan.zig");
const work = @import("../work.zig");
const Vec3 = vec.Vec3;
const Box3 = geometry.Box3;

pub const Error = error{OutOfMemory};

/// Items per leaf, at most.
pub const LEAF_SIZE: u32 = 4;
/// The deepest the tree gets before a leaf is forced: 2^48 items, far past any body.
const MAX_DEPTH: usize = 48;

pub const Node = struct {
    box: Box3,
    /// For an inner node, the index of its right child (the left is `index + 1`); for a
    /// leaf, the first of its items.
    right: u32,
    /// The leaf's item count; 0 for an inner node.
    count: u32,

    pub fn isLeaf(self: Node) bool {
        return self.count > 0;
    }
};

pub const Bvh = struct {
    nodes: []Node = &.{},
    /// The items, reordered so each leaf's are contiguous.
    items: []u32 = &.{},
    boxes: []Box3 = &.{},

    pub fn deinit(self: *Bvh, allocator: std.mem.Allocator) void {
        allocator.free(self.nodes);
        allocator.free(self.items);
        allocator.free(self.boxes);
        self.* = undefined;
    }

    /// The tree over `boxes` (item `i` is `boxes[i]`); an empty set gives an empty tree.
    pub fn build(allocator: std.mem.Allocator, boxes: []const Box3) Error!Bvh {
        return buildSplit(allocator, boxes, null);
    }

    /// Where the items lie for the splits of the build, in place of their boxes' centres: one point
    /// for each item. Items whose points spread no more than `least` are split by their boxes again,
    /// and so are those the boxes' centres part into halves thinner along `across`, the ways a
    /// query is thin: a star's teeth on its two sides lie along one line, their points between
    /// each other's, and every node of them reached from side to side.
    pub const Split = struct { points: []const Vec3, least: f64, across: [2]Vec3 };

    /// `build`, its items split by `split` when given: the same answers from another tree. For
    /// queries that pass over whole nodes of one group (`querySegmentPast`), a group's items are to
    /// lie under nodes of their own, wherever their boxes are.
    pub fn buildSplit(allocator: std.mem.Allocator, boxes: []const Box3, split: ?Split) Error!Bvh {
        var tree = Bvh{};
        errdefer tree.deinit(allocator);
        tree.boxes = try allocator.dupe(Box3, boxes);
        tree.items = try allocator.alloc(u32, boxes.len);
        for (tree.items, 0..) |*it, i| it.* = @intCast(i);
        if (boxes.len == 0) {
            tree.nodes = try allocator.alloc(Node, 0);
            return tree;
        }
        var nodes = std.ArrayList(Node).empty;
        defer nodes.deinit(allocator);
        // A node for every leaf and inner node: at most 2n − 1
        try nodes.ensureTotalCapacity(allocator, 2 * boxes.len);
        try tree.buildRange(allocator, &nodes, 0, @intCast(boxes.len), 0, split);
        tree.nodes = try nodes.toOwnedSlice(allocator);
        return tree;
    }

    fn buildRange(self: *Bvh, allocator: std.mem.Allocator, nodes: *std.ArrayList(Node), start: u32, end: u32, depth: usize, given: ?Split) Error!void {
        var box = Box3.empty;
        for (self.items[start..end]) |item| box = Box3.merge(box, self.boxes[item]);
        const index = nodes.items.len;
        try nodes.append(allocator, .{ .box = box, .right = 0, .count = 0 });
        const n = end - start;
        if (n <= LEAF_SIZE or depth >= MAX_DEPTH) {
            nodes.items[index] = .{ .box = box, .right = start, .count = n };
            return;
        }
        const items = self.items[start..end];
        var by: Places = .{ .boxes = self.boxes, .given = given };
        var left: u32 = undefined;
        if (given) |split| {
            if (vec.length(by.spread(items).box.size()) > split.least) {
                const boxes: Places = .{ .boxes = self.boxes, .given = null };
                const other = self.thickness(items, boxes.part(items), split.across);
                left = by.part(items);
                if (other < self.thickness(items, left, split.across)) left = boxes.part(items);
            } else {
                by.given = null;
                left = by.part(items);
            }
        } else left = by.part(items);
        const mid = start + left;
        try self.buildRange(allocator, nodes, start, mid, depth + 1, by.given);
        nodes.items[index].right = @intCast(nodes.items.len);
        try self.buildRange(allocator, nodes, mid, end, depth + 1, by.given);
    }

    /// How far the boxes of the first `left` of `items` and of the rest reach along `across`, each
    /// half's as often as it has items.
    fn thickness(self: *const Bvh, items: []const u32, left: u32, across: [2]Vec3) f64 {
        var sum: f64 = 0;
        for ([2][]const u32{ items[0..left], items[left..] }) |half| {
            var box = Box3.empty;
            for (half) |item| box = Box3.merge(box, self.boxes[item]);
            const size = box.size();
            for (across) |way| sum += @as(f64, @floatFromInt(half.len)) * (@abs(way[0]) * size[0] + @abs(way[1]) * size[1] + @abs(way[2]) * size[2]);
        }
        return sum;
    }

    /// Calls `visit(ctx, item)` for every item whose box overlaps `box`; `visit` returns
    /// false to stop.
    pub fn query(self: *const Bvh, box: Box3, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool) void {
        if (scan.scanning()) {
            for (self.boxes, 0..) |b, item| if (b.overlaps(box) and !visit(ctx, @intCast(item))) return;
            return;
        }
        if (self.nodes.len == 0) return;
        var stack: [MAX_DEPTH + 2]u32 = undefined;
        var top: usize = 1;
        stack[0] = 0;
        while (top > 0) {
            top -= 1;
            const index = stack[top];
            const node = self.nodes[index];
            work.add(.bvh_visits, 1 + node.count);
            if (!node.box.overlaps(box)) continue;
            if (node.isLeaf()) {
                var i = node.right;
                while (i < node.right + node.count) : (i += 1) {
                    const item = self.items[i];
                    if (self.boxes[item].overlaps(box) and !visit(ctx, item)) return;
                }
            } else {
                stack[top] = node.right;
                stack[top + 1] = index + 1;
                top += 2;
            }
        }
    }

    /// The `past` of a query that passes over no node.
    fn neverPast(comptime Ctx: type) fn (Ctx, u32) bool {
        return struct {
            fn past(_: Ctx, _: u32) bool {
                return false;
            }
        }.past;
    }

    /// Calls `visit(ctx, item)` for every item whose box, grown by `grow`, the segment
    /// `origin + t·dir`, `t` in `[lo, hi]`, meets (the slab test, RTCD §5.3.3); `visit`
    /// returns false to stop.
    pub fn querySegment(self: *const Bvh, origin: Vec3, dir: Vec3, lo: f64, hi: f64, grow: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool) void {
        self.querySegmentPast(origin, dir, lo, hi, grow, ctx, visit, neverPast(@TypeOf(ctx)));
    }

    /// `querySegment`, a node `past(ctx, node)` answers true for passed over with all under it.
    pub fn querySegmentPast(self: *const Bvh, origin: Vec3, dir: Vec3, lo: f64, hi: f64, grow: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool, comptime past: fn (@TypeOf(ctx), u32) bool) void {
        const segment = Segment.init(origin, dir, lo, hi);
        if (scan.scanning()) {
            for (self.boxes, 0..) |b, item| if (segment.meets(b.inflated(grow)) and !visit(ctx, @intCast(item))) return;
            return;
        }
        if (self.nodes.len == 0) return;
        var stack: [MAX_DEPTH + 2]u32 = undefined;
        var top: usize = 1;
        stack[0] = 0;
        while (top > 0) {
            top -= 1;
            const index = stack[top];
            const node = self.nodes[index];
            work.add(.bvh_visits, 1 + node.count);
            if (!segment.meets(node.box.inflated(grow)) or past(ctx, index)) continue;
            if (node.isLeaf()) {
                var i = node.right;
                while (i < node.right + node.count) : (i += 1) {
                    const item = self.items[i];
                    if (segment.meets(self.boxes[item].inflated(grow)) and !visit(ctx, item)) return;
                }
            } else {
                stack[top] = node.right;
                stack[top + 1] = index + 1;
                top += 2;
            }
        }
    }

    /// Calls `visit(ctx, item)` for every item whose box, grown by `grow`, the plane
    /// through `origin` of unit normal `normal` meets; `visit` returns false to stop.
    pub fn queryPlane(self: *const Bvh, origin: Vec3, normal: Vec3, grow: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool) void {
        self.queryPlanePast(origin, normal, grow, ctx, visit, neverPast(@TypeOf(ctx)));
    }

    /// `queryPlane`, a node `past(ctx, node)` answers true for passed over with all under it.
    pub fn queryPlanePast(self: *const Bvh, origin: Vec3, normal: Vec3, grow: f64, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32) bool, comptime past: fn (@TypeOf(ctx), u32) bool) void {
        if (scan.scanning()) {
            for (self.boxes, 0..) |b, item| if (planeMeetsBox(b.inflated(grow), origin, normal) and !visit(ctx, @intCast(item))) return;
            return;
        }
        if (self.nodes.len == 0) return;
        var stack: [MAX_DEPTH + 2]u32 = undefined;
        var top: usize = 1;
        stack[0] = 0;
        while (top > 0) {
            top -= 1;
            const index = stack[top];
            const node = self.nodes[index];
            work.add(.bvh_visits, 1 + node.count);
            if (!planeMeetsBox(node.box.inflated(grow), origin, normal) or past(ctx, index)) continue;
            if (node.isLeaf()) {
                var i = node.right;
                while (i < node.right + node.count) : (i += 1) {
                    const item = self.items[i];
                    if (planeMeetsBox(self.boxes[item].inflated(grow), origin, normal) and !visit(ctx, item)) return;
                }
            } else {
                stack[top] = node.right;
                stack[top + 1] = index + 1;
                top += 2;
            }
        }
    }

    /// The pairs of items of two trees whose boxes overlap, through `visit(ctx, a, b)`,
    /// descending the larger node first (RTCD §6.4).
    pub fn queryPairs(self: *const Bvh, other: *const Bvh, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32, u32) bool) void {
        if (scan.scanning()) {
            for (self.boxes, 0..) |a, x| for (other.boxes, 0..) |b, y| {
                if (a.overlaps(b) and !visit(ctx, @intCast(x), @intCast(y))) return;
            };
            return;
        }
        if (self.nodes.len == 0 or other.nodes.len == 0) return;
        var stack: [2 * (2 * MAX_DEPTH + 4)]u32 = undefined;
        var top: usize = 2;
        stack[0] = 0;
        stack[1] = 0;
        while (top > 0) {
            top -= 2;
            const ia = stack[top];
            const ib = stack[top + 1];
            const a = self.nodes[ia];
            const b = other.nodes[ib];
            work.add(.bvh_visits, 1 + a.count * b.count);
            if (!a.box.overlaps(b.box)) continue;
            if (a.isLeaf() and b.isLeaf()) {
                var i = a.right;
                while (i < a.right + a.count) : (i += 1) {
                    var j = b.right;
                    while (j < b.right + b.count) : (j += 1) {
                        const x = self.items[i];
                        const y = other.items[j];
                        if (self.boxes[x].overlaps(other.boxes[y]) and !visit(ctx, x, y)) return;
                    }
                }
            } else if (b.isLeaf() or (!a.isLeaf() and a.box.extent() >= b.box.extent())) {
                stack[top] = a.right;
                stack[top + 1] = ib;
                stack[top + 2] = ia + 1;
                stack[top + 3] = ib;
                top += 4;
            } else {
                stack[top] = ia;
                stack[top + 1] = b.right;
                stack[top + 2] = ia;
                stack[top + 3] = ib + 1;
                top += 4;
            }
        }
    }

    /// Every pair of the tree's items whose boxes overlap, each once, as (lesser, greater):
    /// the tree against itself, visiting a node with itself by its children's three pairs
    /// (left with left, right with right, left with right) and two disjoint subtrees as
    /// `queryPairs` does, so no pair of nodes is visited both ways round and a leaf's items
    /// are compared once each (RTCD §6.5, a self-test). A caller sorts the pairs when their
    /// order matters.
    pub fn selfPairs(self: *const Bvh, ctx: anytype, comptime visit: fn (@TypeOf(ctx), u32, u32) bool) void {
        if (scan.scanning()) {
            for (self.boxes, 0..) |a, x| for (self.boxes[x + 1 ..], x + 1..) |b, y| {
                if (a.overlaps(b) and !visit(ctx, @intCast(x), @intCast(y))) return;
            };
            return;
        }
        if (self.nodes.len == 0) return;
        // A node with itself pushes three pairs, two disjoint subtrees two: depth-first,
        // the stack holds at most two pairs a level of each kind
        var stack: [2 * (4 * MAX_DEPTH + 4)]u32 = undefined;
        var top: usize = 2;
        stack[0] = 0;
        stack[1] = 0;
        while (top > 0) {
            top -= 2;
            const ia = stack[top];
            const ib = stack[top + 1];
            const a = self.nodes[ia];
            work.add(.bvh_visits, 1);
            if (ia == ib) {
                work.add(.bvh_visits, a.count * a.count / 2);
                if (a.isLeaf()) {
                    var i = a.right;
                    while (i < a.right + a.count) : (i += 1) {
                        var j = i + 1;
                        while (j < a.right + a.count) : (j += 1) {
                            const x = self.items[i];
                            const y = self.items[j];
                            if (self.boxes[x].overlaps(self.boxes[y]) and !visit(ctx, @min(x, y), @max(x, y))) return;
                        }
                    }
                } else {
                    const left = ia + 1;
                    const right = a.right;
                    stack[top..][0..6].* = .{ left, left, right, right, left, right };
                    top += 6;
                }
                continue;
            }
            const b = self.nodes[ib];
            work.add(.bvh_visits, a.count * b.count);
            if (!a.box.overlaps(b.box)) continue;
            if (a.isLeaf() and b.isLeaf()) {
                var i = a.right;
                while (i < a.right + a.count) : (i += 1) {
                    var j = b.right;
                    while (j < b.right + b.count) : (j += 1) {
                        const x = self.items[i];
                        const y = self.items[j];
                        if (self.boxes[x].overlaps(self.boxes[y]) and !visit(ctx, @min(x, y), @max(x, y))) return;
                    }
                }
            } else if (b.isLeaf() or (!a.isLeaf() and a.box.extent() >= b.box.extent())) {
                stack[top..][0..4].* = .{ a.right, ib, ia + 1, ib };
                top += 4;
            } else {
                stack[top..][0..4].* = .{ ia, b.right, ia, ib + 1 };
                top += 4;
            }
        }
    }

    /// The `out.len` items whose boxes are nearest `p`, nearest first, those as near by item: the
    /// first of a sort of them all. The filled part of `out`. A node is passed over when its box
    /// is farther than every item kept, `out` full.
    pub fn nearest(self: *const Bvh, p: Vec3, comptime most: usize, out: *[most]u32) []u32 {
        var kept: Nearest(most) = .{ .items = out };
        if (scan.scanning()) {
            for (self.boxes, 0..) |b, item| kept.add(@intCast(item), b.distance(p));
            return out[0..kept.n];
        }
        if (self.nodes.len == 0) return out[0..0];
        var stack: [MAX_DEPTH + 2]u32 = undefined;
        var top: usize = 1;
        stack[0] = 0;
        while (top > 0) {
            top -= 1;
            const index = stack[top];
            const node = self.nodes[index];
            work.add(.bvh_visits, 1 + node.count);
            if (!kept.takes(node.box.distance(p))) continue;
            if (node.isLeaf()) {
                for (self.items[node.right..][0..node.count]) |item| kept.add(item, self.boxes[item].distance(p));
                continue;
            }
            // The nearer child first, so that the other is passed over sooner
            const left = index + 1;
            const right_first = self.nodes[node.right].box.distance(p) < self.nodes[left].box.distance(p);
            stack[top..][0..2].* = if (right_first) .{ left, node.right } else .{ node.right, left };
            top += 2;
        }
        return out[0..kept.n];
    }

    /// The largest `measure(ctx, item)` of all the items (0 where there are none), an item's
    /// the distance from the plane through `origin` of unit normal `normal` of a point of its
    /// box, as measured within `slack` of it; or the first met past `enough`. A node is passed
    /// over when no point of its box is as far.
    pub fn farthestFromPlane(self: *const Bvh, origin: Vec3, normal: Vec3, slack: f64, enough: f64, ctx: anytype, comptime measure: fn (@TypeOf(ctx), u32) f64) f64 {
        var most: f64 = 0;
        if (scan.scanning()) {
            for (0..self.boxes.len) |item| most = @max(most, measure(ctx, @intCast(item)));
            return most;
        }
        if (self.nodes.len == 0) return most;
        var stack: [MAX_DEPTH + 2]u32 = undefined;
        var top: usize = 1;
        stack[0] = 0;
        while (top > 0) {
            top -= 1;
            const index = stack[top];
            const node = self.nodes[index];
            work.add(.bvh_visits, 1 + node.count);
            if (farOfBox(node.box, origin, normal) + slack < most) continue;
            if (node.isLeaf()) {
                for (self.items[node.right..][0..node.count]) |item| most = @max(most, measure(ctx, item));
                if (most > enough) return most;
                continue;
            }
            // The child reaching farther first, so that the other is passed over sooner
            const left = index + 1;
            const right_first = farOfBox(self.nodes[node.right].box, origin, normal) > farOfBox(self.nodes[left].box, origin, normal);
            stack[top..][0..2].* = if (right_first) .{ left, node.right } else .{ node.right, left };
            top += 2;
        }
        return most;
    }

    /// The item nearest `p` by `measure(ctx, item)`, its distance, which is never less than its
    /// box's but for rounding; of those as near the one listed first. Null when none is within
    /// `within`. An item whose box rounds farther than its distance may lose a tie to rounding
    /// that the scan of every item (`scan.zig`) gives it: a caller must be right with either.
    pub fn nearestBy(self: *const Bvh, p: Vec3, within: f64, ctx: anytype, comptime measure: fn (@TypeOf(ctx), u32) f64) ?u32 {
        var best: ?u32 = null;
        var least = within;
        const Best = struct {
            fn take(kept: *?u32, d_kept: *f64, item: u32, d: f64) void {
                if (d > d_kept.* or (d == d_kept.* and kept.* != null and kept.*.? < item)) return;
                kept.* = item;
                d_kept.* = d;
            }
        };
        if (scan.scanning()) {
            for (0..self.boxes.len) |item| Best.take(&best, &least, @intCast(item), measure(ctx, @intCast(item)));
            return best;
        }
        if (self.nodes.len == 0) return null;
        var stack: [MAX_DEPTH + 2]u32 = undefined;
        var top: usize = 1;
        stack[0] = 0;
        while (top > 0) {
            top -= 1;
            const index = stack[top];
            const node = self.nodes[index];
            work.add(.bvh_visits, 1 + node.count);
            if (node.box.distance(p) > least) continue;
            if (node.isLeaf()) {
                for (self.items[node.right..][0..node.count]) |item| {
                    if (self.boxes[item].distance(p) <= least) Best.take(&best, &least, item, measure(ctx, item));
                }
                continue;
            }
            // The nearer child first, so that the other is passed over sooner
            const left = index + 1;
            const right_first = self.nodes[node.right].box.distance(p) < self.nodes[left].box.distance(p);
            stack[top..][0..2].* = if (right_first) .{ left, node.right } else .{ node.right, left };
            top += 2;
        }
        return best;
    }

    pub fn count(self: *const Bvh) usize {
        return self.items.len;
    }
};

/// The `most` nearest items met so far, nearest first, those as near by item (`Bvh.nearest`).
fn Nearest(comptime most: usize) type {
    return struct {
        items: *[most]u32,
        distances: [most]f64 = undefined,
        n: usize = 0,

        /// Whether an item at `d` may be one of them.
        fn takes(self: *const @This(), d: f64) bool {
            return self.n < most or d <= self.distances[most - 1];
        }

        fn add(self: *@This(), item: u32, d: f64) void {
            var at = self.n;
            while (at > 0 and (self.distances[at - 1] > d or (self.distances[at - 1] == d and self.items[at - 1] > item))) at -= 1;
            if (at == most) return;
            self.n = @min(self.n + 1, most);
            var k = self.n - 1;
            while (k > at) : (k -= 1) {
                self.items[k] = self.items[k - 1];
                self.distances[k] = self.distances[k - 1];
            }
            self.items[at] = item;
            self.distances[at] = d;
        }
    };
}

/// Whether the segment `origin + t·dir`, `t` in `[lo, hi]`, meets `box` (closed): the
/// parameter range left after clipping by each axis's slab is not empty. A direction
/// component of zero keeps the range when the origin is within the slab, empties it else.
pub fn segmentMeetsBox(box: Box3, origin: Vec3, dir: Vec3, lo: f64, hi: f64) bool {
    return Segment.init(origin, dir, lo, hi).meets(box);
}

/// A segment tested against many boxes (`querySegment`, the interner's sets): the
/// direction's reciprocals taken once, each the one `segmentMeetsBox` divides by, so every
/// box's answer is the same to the bit.
pub const Segment = struct {
    origin: Vec3,
    dir: Vec3,
    inv: Vec3,
    lo: f64,
    hi: f64,

    pub fn init(origin: Vec3, dir: Vec3, lo: f64, hi: f64) Segment {
        var inv: Vec3 = undefined;
        for (&inv, dir) |*i, d| i.* = if (d == 0) 0 else 1.0 / d;
        return .{ .origin = origin, .dir = dir, .inv = inv, .lo = lo, .hi = hi };
    }

    pub fn meets(self: Segment, box: Box3) bool {
        if (box.isEmpty()) return false;
        var t0 = self.lo;
        var t1 = self.hi;
        for (0..3) |axis| {
            if (self.dir[axis] == 0) {
                if (self.origin[axis] < box.min[axis] or self.origin[axis] > box.max[axis]) return false;
                continue;
            }
            var near = (box.min[axis] - self.origin[axis]) * self.inv[axis];
            var far = (box.max[axis] - self.origin[axis]) * self.inv[axis];
            if (near > far) std.mem.swap(f64, &near, &far);
            t0 = @max(t0, near);
            t1 = @min(t1, far);
            if (t0 > t1) return false;
        }
        return true;
    }
};

/// Whether the plane through `origin` of unit normal `normal` meets `box` (closed): the
/// box's centre no farther from it than the box's half extent along the normal (RTCD
/// §5.2.3).
pub fn planeMeetsBox(box: Box3, origin: Vec3, normal: Vec3) bool {
    if (box.isEmpty()) return false;
    const c = box.center();
    const e = vec.scale(vec.sub(box.max, box.min), 0.5);
    const r = e[0] * @abs(normal[0]) + e[1] * @abs(normal[1]) + e[2] * @abs(normal[2]);
    return @abs(vec.dot(vec.sub(c, origin), normal)) <= r;
}

/// The distance from the plane through `origin` of unit normal `normal` of the farthest point
/// of `box`.
fn farOfBox(box: Box3, origin: Vec3, normal: Vec3) f64 {
    const e = vec.scale(box.size(), 0.5);
    var most = @abs(vec.dot(vec.sub(box.center(), origin), normal));
    for (e, normal) |half, n| most += half * @abs(n);
    return most;
}

/// Where the build takes each item to be: its box's centre, or the point given for it.
const Places = struct {
    boxes: []const Box3,
    given: ?Bvh.Split,

    fn of(self: Places, item: u32) Vec3 {
        return if (self.given) |split| split.points[item] else self.boxes[item].center();
    }

    fn spread(self: Places, items: []const u32) struct { box: Box3, sum: Vec3 } {
        var box = Box3.empty;
        var sum = vec.ZERO3;
        for (items) |item| {
            const p = self.of(item);
            box.grow(p);
            sum = vec.add(sum, p);
        }
        return .{ .box = box, .sum = sum };
    }

    /// Puts `items` (two or more) in two halves, the first's to the front; returns how many it has,
    /// neither none. At the mean of the places, along the direction they spread the most: along the
    /// box's longest side the sides of a tall part had all one centre to rounding, which then drew
    /// the line (find sw). When every place is on one side (equal places), at the median.
    fn part(self: Places, items: []u32) u32 {
        const all = self.spread(items);
        const axis = vec.maxAxis(all.box.size());
        const left = partition(items, self, axis, all.sum[axis] / @as(f64, @floatFromInt(items.len)));
        if (left > 0 and left < items.len) return left;
        std.mem.sort(u32, items, SortContext{ .by = self, .axis = axis }, SortContext.lessThan);
        return @intCast(items.len / 2);
    }
};

/// Moves the items whose place is below `split` on `axis` to the front; returns how many.
fn partition(items: []u32, by: Places, axis: usize, split: f64) u32 {
    var left: usize = 0;
    var right: usize = items.len;
    while (left < right) {
        if (by.of(items[left])[axis] < split) {
            left += 1;
        } else {
            right -= 1;
            std.mem.swap(u32, &items[left], &items[right]);
        }
    }
    return @intCast(left);
}

const SortContext = struct {
    by: Places,
    axis: usize,
    fn lessThan(self: SortContext, a: u32, b: u32) bool {
        return self.by.of(a)[self.axis] < self.by.of(b)[self.axis];
    }
};
