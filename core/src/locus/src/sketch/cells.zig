//! What each region of an offset's band is needed for (docs/architecture.md §7.5): the part of
//! it no other region is known to hold, cut out by chords before the overlay is given it.
//!
//! An offset's band is the union of its regions (`offset.Band`), each the points within the
//! offset of one element of the boundary, on the offset's side: an edge's sweep, a corner's
//! join. Where the boundary has features finer than the offset (a star's teeth), a region
//! passes over the regions of dozens of others, and all their crossings, as the square of the
//! points, lie inside the band and bound nothing.
//!
//! The rule is exact, whatever the join. Let `h` be a point's distance to its region's own
//! element. A point of the region the offset is taken in (the sheet shrunk, its complement
//! grown) within the offset of the boundary lies in the region of the element nearest it: the
//! segment to the nearest point meets no other part of the boundary, and meets an edge square,
//! or a corner between its edges' normals, on the side a join opens. So a region may leave out
//! a point that some other point of the boundary is nearer to than `h`: the nearest element's
//! region holds it, and never leaves it out itself, no point being nearer than the nearest.
//! Nothing is asked of the other regions, nor of what they left out, so no order decides.
//!
//! The points left out are nearer by a `margin`, many zones, so that a cut, its ends and its
//! crossings lie well inside the band, where no weld or rounding of the overlay's reaches the
//! band's own boundary. They must be found with no judgement either. For a witness `w` (an edge
//! of the boundary, or a point of it), `d_w(x) + margin <= h(x)` holds in a convex set: for an
//! edge's sweep `h` is linear and `d_w` convex; for a corner's join and the outside of a circle
//! the set is one branch of a hyperbola, `w` a point. A chord across the region cuts off a part
//! whose corners (and arcs) all lie in that set, and with them all of it (`Cell.cutAt`).
//! However few chords are cut, or badly placed, the band is the same.
//!
//! A bevel's join does not hold all the points within the offset of its corner, only those up
//! to its chord; there the nearest point must lie nearer than the lowest chord (`reach`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const incidence = @import("../geometry/incidence.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const work = @import("../work.zig");
const overlay_mod = @import("overlay.zig");
const Arc = overlay_mod.Arc;
const InputEdge = overlay_mod.InputEdge;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Box3 = @import("../geometry/types.zig").Box3;

/// How much nearer, in zones, another point of the boundary must be than the region's own
/// element for a point of the region to be left out. Past the few zones the overlay's welds
/// and cuts move a point by, taken together, so that neighbours' cells lie over each other all
/// along their chords and no gap can open between them.
const MARGIN: f64 = 32;
/// What a cut's end lies from the end kept of the side it is on, in zones: a multiple of this.
/// Two regions share the side between them (a sweep's end and its join's), and cut it each by
/// its own witness: at places on one scale the two cuts are one point or well apart, never a
/// few points strung out about a zone from each other, which no weld takes as one.
const STEP: f64 = 8;
/// The most chords a region is cut by. A region facing many features (a long side over a
/// comb) would take one for each and gain nothing by it; any number is right.
const MOST_CUTS: usize = 16;
/// The most edges a region is given with (`offset.Band`: a square cap's five).
const MOST_GIVEN: usize = 5;
/// The most edges a cell has: a cut puts one edge more, its chord, and drops a corner.
const MOST_EDGES: usize = MOST_GIVEN + MOST_CUTS;
/// Boxes in the tree for each edge of the boundary, on average at most, beside its own: a long
/// slanted edge in parts, its one box holding everything beside it (a star's sides).
const PARTS: usize = 8;

/// What a region's points are measured from (`h`): the element whose part of the band it is.
pub const Element = union(enum) {
    /// An edge's line through `at`, `normal` the unit normal to the offset's side.
    line: struct { at: Vec2, normal: Vec2 },
    /// A corner.
    corner: Vec2,
    /// A circle swept outward. (Swept inward the region is no longer convex past its chords.)
    outside: Arc,

    fn height(self: Element, p: Vec2) f64 {
        return switch (self) {
            .line => |line| vec.dot2(vec.sub2(p, line.at), line.normal),
            .corner => |v| vec.distance2(p, v),
            .outside => |arc| vec.distance2(p, arc.c) - arc.r,
        };
    }
};

/// A point or an edge of the boundary a cell's points are measured to: `a` and `b` its ends,
/// equal for a point.
const Witness = struct {
    a: Vec2,
    b: Vec2,

    fn distance(self: Witness, p: Vec2) f64 {
        return incidence.segmentDistance2(self.a, self.b, p);
    }
};

/// The boundary's edges to look for a nearer point among.
pub const Boundary = struct {
    edges: []const InputEdge,
    /// The tree's items: a part of an edge each, by its edge.
    of: []u32 = &.{},
    tree: bvh_mod.Bvh = .{},
    margin: f64,
    step: f64,
    /// How far from an element its region surely reaches: the offset, or a bevel's lowest chord.
    reach: f64,

    /// Keeps `edges`, the caller's.
    pub fn init(allocator: std.mem.Allocator, edges: []const InputEdge, zone: f64, reach: f64) error{OutOfMemory}!Boundary {
        var self: Boundary = .{ .edges = edges, .margin = MARGIN * zone, .step = STEP * zone, .reach = reach };
        errdefer self.deinit(allocator);
        // Nothing can be left out: no tree is built
        if (!(reach > self.margin)) return self;
        var total: f64 = 0;
        for (edges) |e| total += vec.distance2(e.a, e.b);
        const long = total / @as(f64, @floatFromInt(@max(edges.len, 1) * PARTS));
        var of = std.ArrayList(u32).empty;
        defer of.deinit(allocator);
        var boxes = std.ArrayList(Box3).empty;
        defer boxes.deinit(allocator);
        for (edges, 0..) |e, i| {
            const length = vec.distance2(e.a, e.b);
            // An arc's ends alone are asked: its parts are its two ends
            const parts: usize = if (e.arc != null) 1 else if (long > 0) @intFromFloat(@max(1, @ceil(length / long))) else 1;
            for (0..parts) |k| {
                const from = partEnd(e, k, parts);
                const to = partEnd(e, k + 1, parts);
                try boxes.append(allocator, Box3.merge(Box3.ofPoint(flat(from)), Box3.ofPoint(flat(to))));
                try of.append(allocator, @intCast(i));
            }
        }
        self.tree = try bvh_mod.Bvh.build(allocator, boxes.items);
        self.of = try of.toOwnedSlice(allocator);
        return self;
    }

    pub fn deinit(self: *Boundary, allocator: std.mem.Allocator) void {
        self.tree.deinit(allocator);
        allocator.free(self.of);
        self.* = undefined;
    }

    fn partEnd(e: InputEdge, k: usize, parts: usize) Vec2 {
        if (k == 0) return e.a;
        if (k == parts) return e.b;
        return vec.lerp2(e.a, e.b, @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(parts)));
    }

    /// The witness nearest `p` among the edges with no end at `ends` (the region's own element
    /// and its neighbours), if nearer than `within`: the whole edge for a sweep of a line, else
    /// its point nearest `p`.
    fn nearest(self: *const Boundary, p: Vec2, ends: [2]Vec2, within: f64, whole: bool) ?Witness {
        const Ask = struct {
            boundary: *const Boundary,
            p: Vec2,
            ends: [2]Vec2,

            fn distance(ask: @This(), item: u32) f64 {
                const e = ask.boundary.edges[ask.boundary.of[item]];
                for (ask.ends) |end| {
                    if (overlay_mod.sameBits(e.a, end) or overlay_mod.sameBits(e.b, end)) return std.math.inf(f64);
                }
                return nearestOn(e, ask.p).distance(ask.p);
            }
        };
        const item = self.tree.nearestBy(flat(p), within, Ask{ .boundary = self, .p = p, .ends = ends }, Ask.distance) orelse return null;
        const e = self.edges[self.of[item]];
        return if (whole and e.arc == null) .{ .a = e.a, .b = e.b } else nearestOn(e, p);
    }

    /// The point of `e` nearest `p`: of an arc, of its two ends (points of it, which is all a
    /// witness must be).
    fn nearestOn(e: InputEdge, p: Vec2) Witness {
        const q = if (e.arc == null)
            incidence.segmentFoot2(e.a, e.b, p)
        else if (vec.distanceSq2(e.b, p) < vec.distanceSq2(e.a, p)) e.b else e.a;
        return .{ .a = q, .b = q };
    }
};

/// Which of its element's ends a side of a region runs out from, square to the element: a side
/// the region shares with the next one there (a sweep's end is its corner's join's first).
pub const Shared = enum { none, first, last };

/// A region of the band as it is cut: a closed loop of edges, either way round.
pub const Cell = struct {
    boundary: *const Boundary,
    element: Element,
    /// The ends of the element, a corner twice: what touches them is no witness.
    ends: [2]Vec2,
    buffer: [MOST_EDGES]InputEdge = undefined,
    shared: [MOST_EDGES]Shared = @splat(.none),
    n: usize,
    /// Whether a chord was cut.
    trimmed: bool = false,
    /// Whether the corner each edge starts at is settled: nothing is nearer, or no chord cuts it.
    settled: [MOST_EDGES]bool = @splat(false),

    /// The region `edges` of `element`, as given. An element at its height 0 everywhere bounds
    /// it, so a cut never takes it all. `first` and `last` are the edges it shares (`Shared`).
    pub fn init(boundary: *const Boundary, element: Element, ends: [2]Vec2, edges: []const InputEdge, first: usize, last: usize) Cell {
        var self: Cell = .{ .boundary = boundary, .element = element, .ends = ends, .n = edges.len };
        @memcpy(self.buffer[0..edges.len], edges);
        self.shared[first] = .first;
        self.shared[last] = .last;
        return self;
    }

    pub fn loop(self: *const Cell) []const InputEdge {
        return self.buffer[0..self.n];
    }

    /// Cuts the cell at the corner with the most to leave out, and again, until no corner has
    /// any or `MOST_CUTS` chords are cut.
    pub fn cut(self: *Cell) void {
        if (self.boundary.of.len == 0) return;
        // An arc over half a turn may leave a witness's set and come back into it
        for (self.loop()) |e| if (e.arc) |arc| {
            if (overlay_mod.arcSweep(e.a, e.b, arc) > std.math.pi) return;
        };
        for (0..MOST_CUTS) |_| {
            while (true) {
                const at = self.farthest() orelse return;
                if (self.cutAt(at)) break;
                self.settled[at] = true;
            }
        }
    }

    /// The corner not settled that lies highest over the element, the first of several.
    fn farthest(self: *const Cell) ?usize {
        var best: ?usize = null;
        var most: f64 = 0;
        for (self.loop(), self.settled[0..self.n], 0..) |e, settled, i| {
            if (settled) continue;
            const h = self.element.height(e.a);
            if (h <= most) continue;
            most = h;
            best = i;
        }
        return best;
    }

    /// Whether `p` may be left out for `w`.
    fn leaves(self: *const Cell, w: Witness, p: Vec2) bool {
        const d = w.distance(p) + self.boundary.margin;
        return d <= self.element.height(p) and d <= self.boundary.reach;
    }

    /// Cuts off the corner edge `at` starts at by the longest chord the witness nearest it
    /// allows: from the last place each way round the loop that may be left out. False when
    /// nothing is nearer, or the chord would take no corner off.
    fn cutAt(self: *Cell, at: usize) bool {
        const corner = self.buffer[at].a;
        const within = @min(self.element.height(corner), self.boundary.reach) - self.boundary.margin;
        if (!(within > 0)) return false;
        work.add(.offset_cuts, 1);
        const w = self.boundary.nearest(corner, self.ends, within, self.element == .line) orelse return false;
        if (!self.leaves(w, corner)) return false;
        const n = self.n;
        // The edges the loop leaves the witness's set along, after the corner and before it.
        // The element's own points are never in it, so there are such, and not one edge twice
        var last = at;
        while (self.leaves(w, self.buffer[last].b)) last = (last + 1) % n;
        var first = (at + n - 1) % n;
        while (self.leaves(w, self.buffer[first].a)) first = (first + n - 1) % n;
        const to = self.exit(w, self.buffer[last], true);
        const from = self.exit(w, self.buffer[first], false);
        if (overlay_mod.sameBits(to, corner) or overlay_mod.sameBits(from, corner)) return false;
        // The loop from the exit on round to the entry, closed by the chord
        var kept: [MOST_EDGES]InputEdge = undefined;
        var settled: [MOST_EDGES]bool = @splat(false);
        var shared: [MOST_EDGES]Shared = @splat(.none);
        var count: usize = 0;
        var i = last;
        while (true) : (i = (i + 1) % n) {
            var e = self.buffer[i];
            settled[count] = self.settled[i];
            shared[count] = self.shared[i];
            if (i == last) {
                settled[count] = false;
                e.a = to;
            }
            if (i == first) e.b = from;
            kept[count] = e;
            count += 1;
            if (i == first) break;
        }
        kept[count] = .{ .a = from, .b = to };
        count += 1;
        self.buffer = kept;
        self.settled = settled;
        self.shared = shared;
        self.trimmed = true;
        self.n = count;
        return true;
    }

    /// The place that may be left out for `w` nearest the end of edge `e` that may not, its end
    /// (`at_end`) or its start, the other one may: a multiple of the step from there, or the
    /// other end. The places that
    /// may be are one stretch of the edge ending at `drop`, a convex set's part of a line, or a
    /// disc's of an arc within a half turn; halved until found, each place asked as it is.
    fn exit(self: *const Cell, w: Witness, e: InputEdge, at_end: bool) Vec2 {
        const drop = if (at_end) e.a else e.b;
        const side: Side = if (!at_end) .of(e) else .of(.{ .a = e.b, .b = e.a, .arc = if (e.arc) |arc| .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw } else null });
        var out: f64 = 0;
        var in = @floor(side.length / self.boundary.step);
        if (in < 1 or !self.leaves(w, side.at(in * self.boundary.step))) return drop;
        while (in - out > 1) {
            const middle = @floor((in + out) / 2);
            if (self.leaves(w, side.at(middle * self.boundary.step))) in = middle else out = middle;
        }
        return side.at(in * self.boundary.step);
    }
};

/// An edge of a cell measured along from one end.
const Side = struct {
    from: Vec2,
    length: f64,
    /// A line's unit direction.
    along: Vec2 = .{ 0, 0 },
    circle: ?Arc = null,

    fn of(e: InputEdge) Side {
        if (e.arc) |arc| return .{ .from = e.a, .length = overlay_mod.arcSweep(e.a, e.b, arc) * arc.r, .circle = arc };
        const length = vec.distance2(e.a, e.b);
        return .{ .from = e.a, .length = length, .along = vec.scale2(vec.sub2(e.b, e.a), if (length > 0) 1 / length else 0) };
    }

    fn at(self: Side, s: f64) Vec2 {
        const circle = self.circle orelse return vec.addScaled2(self.from, self.along, s);
        const turn = if (circle.ccw) s / circle.r else -s / circle.r;
        const u = vec.sub2(self.from, circle.c);
        return vec.addScaled2(vec.addScaled2(circle.c, u, @cos(turn)), vec.perp2(u), @sin(turn));
    }
};

fn flat(p: Vec2) Vec3 {
    return .{ p[0], p[1], 0 };
}
