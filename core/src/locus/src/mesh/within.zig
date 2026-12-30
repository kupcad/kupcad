//! Which of many points a face's polygon holds: by the even-odd rule along a ray to +x, and none
//! nearer than a given distance to a ring's edge. Asked row by row, so that a point meets the few
//! edges its row meets and not every edge of the rings: a ball at 1,024 segments a circle has half
//! a million grid points and rings of thousands of edges, and asking each of each took as long as
//! the triangles did. The answers are those of asking every edge (`holdsOne`), bit for bit: an edge
//! left out neither crosses the ray nor comes near the point.

const std = @import("std");
const vec = @import("../math/vec.zig");
const incidence = @import("../geometry/incidence.zig");
const triangulate = @import("triangulate.zig");
const work = @import("../work.zig");
const Vec2 = vec.Vec2;

pub const Error = std.mem.Allocator.Error;

/// How far beyond `near` an edge is still asked, in units of `near` and of the rounding of the
/// largest coordinate: the search leaves out only what lies clearly past it.
const REACH_NEAR: f64 = 2;
const REACH_ULPS: f64 = 64;

/// Whether `p` is inside the polygon, and farther than `near` from every ring's edge, every edge
/// asked: what the rows answer.
pub fn holdsOne(polygon: triangulate.Polygon, p: Vec2, near: f64) bool {
    var crossings: usize = 0;
    for (0..polygon.rings()) |r| {
        const ring = polygon.ring(r);
        for (ring, 0..) |a, i| {
            const b = ring[(i + 1) % ring.len];
            if (nearEdge(a, b, p, near)) return false;
            if (crossingOf(a, b, p[1])) |x| {
                if (x > p[0]) crossings += 1;
            }
        }
    }
    return crossings % 2 == 1;
}

/// Whether `p` lies within `near` of the edge `a b` (from `incidence.segmentFoot2`, the one 2D
/// reading).
fn nearEdge(a: Vec2, b: Vec2, p: Vec2, near: f64) bool {
    return vec.distanceSq2(p, incidence.segmentFoot2(a, b, p)) <= near * near;
}

/// Where the edge `a b` crosses the row at `y`, or null.
fn crossingOf(a: Vec2, b: Vec2, y: f64) ?f64 {
    if ((a[1] > y) == (b[1] > y)) return null;
    return a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]);
}

/// The polygon's edges, handed to its rows from the lowest up.
pub const Rows = struct {
    allocator: std.mem.Allocator,
    near: f64,
    reach: f64,
    /// Every edge, by its lowest y.
    edges: []Edge,
    /// The first edge no row has reached yet.
    next: usize = 0,
    /// The edges the last row met, and those past it not yet taken out.
    active: std.ArrayList(Edge) = .empty,
    crossings: std.ArrayList(f64) = .empty,
    spans: std.ArrayList(Span) = .empty,
    open: std.ArrayList(Span) = .empty,

    const Edge = struct {
        a: Vec2,
        b: Vec2,

        fn low(self: Edge) f64 {
            return @min(self.a[1], self.b[1]);
        }

        fn high(self: Edge) f64 {
            return @max(self.a[1], self.b[1]);
        }

        fn before(_: void, x: Edge, y: Edge) bool {
            return x.low() < y.low();
        }
    };

    /// The part of a row that may lie near an edge.
    const Span = struct {
        from: f64,
        to: f64,
        edge: Edge,

        fn before(_: void, x: Span, y: Span) bool {
            return x.from < y.from;
        }
    };

    pub fn init(allocator: std.mem.Allocator, polygon: triangulate.Polygon, near: f64) Error!Rows {
        const edges = try allocator.alloc(Edge, polygon.points.len);
        errdefer allocator.free(edges);
        var largest: f64 = 0;
        var n: usize = 0;
        for (0..polygon.rings()) |r| {
            const ring = polygon.ring(r);
            for (ring, 0..) |a, i| {
                edges[n] = .{ .a = a, .b = ring[(i + 1) % ring.len] };
                largest = @max(largest, @max(@abs(a[0]), @abs(a[1])));
                n += 1;
            }
        }
        std.debug.assert(n == edges.len);
        std.mem.sort(Edge, edges, {}, Edge.before);
        return .{ .allocator = allocator, .near = near, .reach = REACH_NEAR * near + REACH_ULPS * std.math.floatEps(f64) * largest, .edges = edges };
    }

    pub fn deinit(self: *Rows) void {
        self.allocator.free(self.edges);
        self.active.deinit(self.allocator);
        self.crossings.deinit(self.allocator);
        self.spans.deinit(self.allocator);
        self.open.deinit(self.allocator);
    }

    /// Whether the polygon holds each point of the row at `y`, no lower than the row before it, at
    /// `xs`, ascending: `holds`, one for each.
    pub fn row(self: *Rows, y: f64, xs: []const f64, holds: []bool) Error!void {
        while (self.next < self.edges.len and self.edges[self.next].low() - self.reach <= y) : (self.next += 1) {
            try self.active.append(self.allocator, self.edges[self.next]);
        }
        self.crossings.clearRetainingCapacity();
        self.spans.clearRetainingCapacity();
        self.open.clearRetainingCapacity();
        work.add(.mesh_inside, self.active.items.len);
        var k: usize = 0;
        while (k < self.active.items.len) {
            const edge = self.active.items[k];
            if (edge.high() + self.reach < y) {
                _ = self.active.swapRemove(k);
                continue;
            }
            k += 1;
            if (crossingOf(edge.a, edge.b, y)) |x| try self.crossings.append(self.allocator, x);
            try self.spans.append(self.allocator, self.spanOf(edge, y));
        }
        std.mem.sort(f64, self.crossings.items, {}, std.sort.asc(f64));
        std.mem.sort(Span, self.spans.items, {}, Span.before);
        var passed: usize = 0;
        var reached: usize = 0;
        for (xs, holds) |x, *held| {
            while (passed < self.crossings.items.len and self.crossings.items[passed] <= x) passed += 1;
            while (reached < self.spans.items.len and self.spans.items[reached].from <= x) : (reached += 1) {
                try self.open.append(self.allocator, self.spans.items[reached]);
            }
            held.* = (self.crossings.items.len - passed) % 2 == 1;
            var i: usize = 0;
            while (i < self.open.items.len) {
                const span = self.open.items[i];
                if (span.to < x) {
                    _ = self.open.swapRemove(i);
                    continue;
                }
                work.add(.mesh_inside, 1);
                if (nearEdge(span.edge.a, span.edge.b, .{ x, y }, self.near)) held.* = false;
                i += 1;
            }
        }
    }

    /// The part of the row at `y` within the reach of `edge`, or more: over the edge's piece within
    /// the reach of the row, grown by the reach.
    fn spanOf(self: *const Rows, edge: Edge, y: f64) Span {
        var from = @min(edge.a[0], edge.b[0]);
        var to = @max(edge.a[0], edge.b[0]);
        const rise = edge.b[1] - edge.a[1];
        // Level to within the reach, all of it may be near
        if (@abs(rise) > self.reach) {
            const t0 = std.math.clamp((y - self.reach - edge.a[1]) / rise, 0, 1);
            const t1 = std.math.clamp((y + self.reach - edge.a[1]) / rise, 0, 1);
            const x0 = edge.a[0] + t0 * (edge.b[0] - edge.a[0]);
            const x1 = edge.a[0] + t1 * (edge.b[0] - edge.a[0]);
            from = @max(from, @min(x0, x1));
            to = @min(to, @max(x0, x1));
        }
        return .{ .from = from - self.reach, .to = to + self.reach, .edge = edge };
    }
};

/// Whether the polygon holds each of `points`, in any order: `holds`, one for each.
pub fn holdsEach(allocator: std.mem.Allocator, polygon: triangulate.Polygon, points: []const Vec2, near: f64, holds: []bool) Error!void {
    if (points.len == 0) return;
    const order = try allocator.alloc(u32, points.len);
    defer allocator.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, points, struct {
        fn before(all: []const Vec2, x: u32, y: u32) bool {
            const p = all[x];
            const q = all[y];
            return if (p[1] != q[1]) p[1] < q[1] else p[0] < q[0];
        }
    }.before);
    const xs = try allocator.alloc(f64, points.len);
    defer allocator.free(xs);
    const held = try allocator.alloc(bool, points.len);
    defer allocator.free(held);
    for (order, xs) |o, *x| x.* = points[o][0];
    var rows = try Rows.init(allocator, polygon, near);
    defer rows.deinit();
    var first: usize = 0;
    while (first < order.len) {
        const y = points[order[first]][1];
        var end = first + 1;
        while (end < order.len and points[order[end]][1] == y) end += 1;
        try rows.row(y, xs[first..end], held[first..end]);
        first = end;
    }
    for (order, held) |o, h| holds[o] = h;
}
