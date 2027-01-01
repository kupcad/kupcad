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
//! The band, but not yet the overlay's word on it: a chord's end half a zone from an edge, or
//! hundreds of chords within a few zones of each other, are edges it may weld wrongly or refuse,
//! and nothing may hang on where a chord lies. So before the overlay is given any, each chord is
//! asked whether it is clear of everything else that goes in (`findCrowded`), and a region with
//! one that is not goes in whole (`offset.Band.settleCuts`). Two things keep the chords of an
//! outline with fine teeth clear: the side between two regions, which both have, goes in with
//! neither once they are cut alike along it (`offset.Band.joinSides`); and the sweep of a tooth's
//! side ends along the side across from it (`Cell.leanOver`).
//!
//! A bevel's join does not hold all the points within the offset of its corner, only those up
//! to its chord; there the nearest point must lie nearer than the lowest chord (`reach`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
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
/// How finely a cut's end is placed along the side it is on, in zones: at a multiple of this.
const STEP: f64 = 8;
/// How far, in zones, everything the overlay decides near a chord keeps from everything else there
/// (`findCrowded`): past the two zones between points a weld or a cut may join by way of a third,
/// from each side of a crossing.
const CLEAR: f64 = 2;
/// The most lines that may pass one place of a chord (`Place`).
const MOST_LINES: usize = 8;
/// The most chords a region is cut by. A region facing many features (a long side over a
/// comb) would take one for each and gain nothing by it; any number is right.
const MOST_CUTS: usize = 16;
/// The most edges a region has before it is cut: a square cap's five, a line's sweep with a
/// ledge at both ends.
const MOST_GIVEN: usize = 6;
/// The most edges a cell has: a cut puts one edge more, its chord, and drops a corner.
const MOST_EDGES: usize = MOST_GIVEN + MOST_CUTS;
/// Boxes in the tree for each edge of the boundary, on average at most, beside its own: a long
/// slanted edge in parts, its one box holding everything beside it (a star's sides).
const PARTS: usize = 8;

/// The most squares asked of the outline itself before it is left to its regions (`coversAll`).
const MOST_SQUARES: usize = 512;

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

/// Whether every point inside the closed outlines `edges` is surely within `reach` of them, so that the
/// band holds all of the region they bound, by a margin: a sheet shrunk to nothing, a hole grown shut.
/// Its regions are then not wanted, only that it is covered. Where they all meet, at a round outline's
/// middle, each lies over every other and no chord is clear, and a star of 1,600 points took a minute
/// and gigabytes to say that nothing is left (find un). Nor is a distance between the regions of a
/// covered outline asked: a triangle shrunk by more than its middle is deep, two corners' joins
/// meeting to rounding outside of it, was refused `at_tolerance`, as long as only outlines of 16
/// pieces or more were asked.
///
/// No judgement: a square whose middle has a point of the outline nearer than `reach` less half its
/// diagonal is covered, distance changing no faster than place; one clear of the outline with its
/// middle outside holds nothing of the region; any other is asked in quarters. False where a middle
/// is not covered, and where too many are asked, which says nothing: the regions say it then.
///
/// Both are read as everywhere in a sketch (`InputEdge.distance`, `InputEdge.crossedFrom`): an arc
/// measured where it runs, and inside told by the exact crossings. By an arc's two ends, as the cells'
/// witnesses are, a ring shrunk past its middle was not covered at a point of its own arc, and was
/// refused; and by the side of an arc's chord, a place exactly on a level one was outside, so that
/// nothing was left of a drop shrunk by less than it is deep.
pub fn coversAll(allocator: std.mem.Allocator, edges: []const InputEdge, zone: f64, reach: f64) error{OutOfMemory}!bool {
    var area: f64 = 0;
    var around: f64 = 0;
    var box: Box3 = .empty;
    for (edges) |e| {
        area += overlay_mod.pieceTerm(e.a, e.b, e.arc, edges[0].a) / 2;
        around += if (e.arc) |arc| overlay_mod.arcSweep(e.a, e.b, arc) * arc.r else vec.distance2(e.a, e.b);
        const its = overlay_mod.Overlay.boxOfInput(e);
        box.grow(flat(its.min));
        box.grow(flat(its.max));
    }
    // Wider than that somewhere: a plate grown or shrunk by a little is asked nothing more
    if (@abs(area) > around * reach) return false;
    const margin = MARGIN * zone;
    if (!(reach > margin)) return false;
    const Square = struct { middle: Vec2, half: f64 };
    var squares: std.ArrayList(Square) = .empty;
    defer squares.deinit(allocator);
    const size = vec.sub(box.max, box.min);
    try squares.append(allocator, .{ .middle = .{ (box.min[0] + box.max[0]) / 2, (box.min[1] + box.max[1]) / 2 }, .half = @max(size[0], size[1]) / 2 });
    var asked: usize = 0;
    while (squares.pop()) |square| {
        const out = square.half * std.math.sqrt2;
        if (isNear(edges, square.middle, reach - margin - out)) continue;
        asked += 1;
        if (asked > MOST_SQUARES or out < margin) return false;
        work.add(.offset_cuts, 1);
        // The outline passes through it and is near enough to its middle: quarters, in or out
        const clear = !isNear(edges, square.middle, out);
        if (clear or out > reach) {
            if (isInside(edges, square.middle, zone)) {
                if (!isNear(edges, square.middle, reach)) return false;
            } else if (clear) continue;
        }
        const half = square.half / 2;
        for ([_]Vec2{ .{ -half, -half }, .{ half, -half }, .{ -half, half }, .{ half, half } }) |to| {
            try squares.append(allocator, .{ .middle = vec.add2(square.middle, to), .half = half });
        }
    }
    return true;
}

/// Whether a point of the closed outlines `edges` is nearer to `p` than `within`.
fn isNear(edges: []const InputEdge, p: Vec2, within: f64) bool {
    for (edges) |e| if (e.isNearer(p, within)) return true;
    return false;
}

/// Whether `p` is inside the closed outlines `edges`.
fn isInside(edges: []const InputEdge, p: Vec2, zone: f64) bool {
    var inside = false;
    for (edges) |e| {
        // The ray passes the whole circle by, and the arc's ends, which lie within the zone of it
        if (e.arc) |arc| {
            const reach = arc.r + 2 * zone;
            if (@abs(p[1] - arc.c[1]) > reach or p[0] - arc.c[0] > reach) continue;
        }
        if (e.crossedFrom(p)) inside = !inside;
    }
    return inside;
}

/// Whether `x` and `y` are one edge, either way round, their ends within `rounding` of each other.
pub fn sameEdge(x: InputEdge, y: InputEdge, rounding: f64) bool {
    const same = vec.distance2(x.a, y.a) <= rounding and vec.distance2(x.b, y.b) <= rounding;
    const turned = vec.distance2(x.a, y.b) <= rounding and vec.distance2(x.b, y.a) <= rounding;
    if (!same and !turned) return false;
    const p = x.arc orelse return y.arc == null;
    const q = y.arc orelse return false;
    return overlay_mod.sameBits(p.c, q.c) and p.r == q.r and (p.ccw == q.ccw) == same;
}

/// What an edge of a region is beside a part of its outline: a side it shares with the next region
/// at its element's first or last end, running out from there square to the element (a sweep's end
/// is its corner's join's first), a chord it was cut by, or a neighbour's edge it ends along
/// (`Cell.leanOver`).
pub const Role = enum { none, first, last, chord, ledge };

/// A region of the band as it is cut: a closed loop of edges, either way round.
pub const Cell = struct {
    boundary: *const Boundary,
    /// How much nearer a witness is than the element, `Boundary.margin` or more.
    margin: f64,
    element: Element,
    /// The ends of the element, a corner twice: what touches them is no witness.
    ends: [2]Vec2,
    buffer: [MOST_EDGES]InputEdge = undefined,
    roles: [MOST_EDGES]Role = @splat(.none),
    n: usize,
    /// Whether a chord was cut.
    trimmed: bool = false,
    /// Whether the corner each edge starts at is settled: nothing is nearer, or no chord cuts it.
    settled: [MOST_EDGES]bool = @splat(false),

    /// The region `edges` of `element`, as given. An element at its height 0 everywhere bounds
    /// it, so a cut never takes it all. `first` and `last` are the sides
    /// at its ends (`Role`).
    pub fn init(boundary: *const Boundary, margin: f64, element: Element, ends: [2]Vec2, edges: []const InputEdge, first: usize, last: usize) Cell {
        var self: Cell = .{ .boundary = boundary, .margin = margin, .element = element, .ends = ends, .n = edges.len };
        @memcpy(self.buffer[0..edges.len], edges);
        self.roles[first] = .first;
        self.roles[last] = .last;
        return self;
    }

    /// Leaves out of a line's sweep, given as the line, the side at its last end, the moved line and
    /// the side at its first, what lies behind the edges next to it where they lean over it:
    /// `far[1]` is where the one that starts at its last end ends, `far[0]` where the one that ends
    /// at its first end starts (none for an arc). What is behind such an edge, seen from the line,
    /// is off the offset's side beside it, and nearer to it than to the line, the segment to the
    /// line crossing it: where that is in the sheet again, the nearest element's region holds it. So the cell ends along that edge, a ledge, and square to the line from
    /// where the ledge ends; a chord then starts there, at a corner of the outline. Else the side
    /// at a tooth's tip would run on outside the tooth, across those of the teeth beside it, a few
    /// zones from each other about the tips' circle.
    pub fn leanOver(self: *Cell, far: [2]?Vec2) void {
        const line = self.element.line;
        const given = self.buffer;
        const along: Side = .of(given[0]);
        const top = self.element.height(given[2].a);
        // A bevel's nearest corner may not hold all that lies behind (`reach`)
        if (top > self.boundary.reach + self.boundary.margin) return;
        var feet: [2]f64 = .{ 0, along.length };
        var ledges: [2]?Vec2 = .{ null, null };
        for (far, 0..) |end, i| {
            const w = end orelse continue;
            const h = self.element.height(w);
            const foot = vec.dot2(vec.sub2(w, along.from), along.along);
            const margin = self.boundary.margin;
            // Square to the line or nearly (a slot), it may lean out a little: what the cell gains
            // by that lies along the edge or over its far end, and far within the band
            if (!(h > margin and h < top - margin and foot > -margin and foot < along.length + margin)) continue;
            ledges[i] = w;
            feet[i] = foot;
        }
        if (!(feet[0] < feet[1])) return;
        self.n = 1;
        var from = given[2].a;
        if (ledges[1]) |w| {
            from = vec.addScaled2(w, line.normal, top - self.element.height(w));
            self.append(.{ .a = given[0].b, .b = w }, .ledge);
            self.append(.{ .a = w, .b = from }, .none);
        } else self.append(given[1], .last);
        if (ledges[0]) |w| {
            const to = vec.addScaled2(w, line.normal, top - self.element.height(w));
            self.append(.{ .a = from, .b = to }, .none);
            self.append(.{ .a = to, .b = w }, .none);
            self.append(.{ .a = w, .b = given[0].a }, .ledge);
        } else {
            self.append(.{ .a = from, .b = given[2].b }, .none);
            self.append(given[3], .first);
        }
    }

    fn append(self: *Cell, e: InputEdge, role: Role) void {
        self.buffer[self.n] = e;
        self.roles[self.n] = role;
        self.n += 1;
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
        const d = w.distance(p) + self.margin;
        return d <= self.element.height(p) and d <= self.boundary.reach;
    }

    /// Cuts off the corner edge `at` starts at by the longest chord the witness nearest it
    /// allows: from the last place each way round the loop that may be left out. False when
    /// nothing is nearer, or the chord would take no corner off.
    fn cutAt(self: *Cell, at: usize) bool {
        const corner = self.buffer[at].a;
        const within = @min(self.element.height(corner), self.boundary.reach) - self.margin;
        if (!(within > 0)) return false;
        work.add(.offset_cuts, 1);
        const w = self.boundary.nearest(corner, self.ends, within, self.element == .line) orelse return false;
        if (!self.leaves(w, corner)) return false;
        const n = self.n;
        // The edges the loop leaves the witness's set along, after the corner and before it.
        // The element's own points are never in it, so there are such, and not one edge twice
        var last = at;
        while (self.roles[last] != .ledge and self.leaves(w, self.buffer[last].b)) last = (last + 1) % n;
        var first = (at + n - 1) % n;
        while (self.roles[first] != .ledge and self.leaves(w, self.buffer[first].a)) first = (first + n - 1) % n;
        const to = self.exit(w, last, true);
        const from = self.exit(w, first, false);
        if (overlay_mod.sameBits(to, corner) or overlay_mod.sameBits(from, corner)) return false;
        // The loop from the exit on round to the entry, closed by the chord
        var kept: [MOST_EDGES]InputEdge = undefined;
        var settled: [MOST_EDGES]bool = @splat(false);
        var roles: [MOST_EDGES]Role = @splat(.none);
        var count: usize = 0;
        var i = last;
        while (true) : (i = (i + 1) % n) {
            var e = self.buffer[i];
            settled[count] = self.settled[i];
            roles[count] = self.roles[i];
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
        roles[count] = .chord;
        count += 1;
        self.buffer = kept;
        self.settled = settled;
        self.roles = roles;
        self.trimmed = true;
        self.n = count;
        return true;
    }

    /// The place that may be left out for `w` nearest the end of edge `i` that may not, its end
    /// (`at_end`) or its start, the other one may, to a step: a multiple of it from there, or the
    /// other end. The places that may be are one stretch of the edge ending at `drop`, a convex
    /// set's part of a line, or a disc's of an arc within a half turn; halved until found, each
    /// place asked as it is.
    fn exit(self: *const Cell, w: Witness, i: usize, at_end: bool) Vec2 {
        const e = self.buffer[i];
        const drop = if (at_end) e.a else e.b;
        // Its far end is a corner of the outline, and where the chord starts
        if (self.roles[i] == .ledge) return drop;
        const side: Side = .of(if (at_end) e.reversed() else e);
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

    /// The stretches of this line's side that `e` may lie within `clear` of, none left out, in
    /// `found`: one of a line, two at most of an arc.
    fn near(self: Side, e: InputEdge, clear: f64, found: *[2][2]f64) []const [2]f64 {
        const arc = e.arc orelse {
            const other: Side = .of(e);
            const from = vec.sub2(self.from, other.from);
            var s: [2]f64 = .{ 0, self.length };
            // Beside its line, and between its ends
            if (!cutTo(&s, vec.cross2(other.along, from), vec.cross2(other.along, self.along), -clear, clear)) return &.{};
            if (!cutTo(&s, vec.dot2(other.along, from), vec.dot2(other.along, self.along), -clear, other.length + clear)) return &.{};
            found[0] = s;
            return found[0..1];
        };
        // An arc's ends lie within the zone of its circle, not on it
        const reach = clear + @max(@abs(vec.distance2(e.a, arc.c) - arc.r), @abs(vec.distance2(e.b, arc.c) - arc.r));
        const from = vec.sub2(self.from, arc.c);
        const middle = -vec.dot2(from, self.along);
        const off = vec.cross2(self.along, from);
        const outer = (arc.r + reach) * (arc.r + reach) - off * off;
        if (!(outer >= 0)) return &.{};
        const far = @sqrt(outer);
        const hollow = arc.r - reach;
        const inner = if (hollow > 0) hollow * hollow - off * off else -1;
        // Where the line passes inside the circle, a stretch each side of the hollow
        const hole = if (inner > 0) @sqrt(inner) else 0;
        const bands = [2][2]f64{ .{ middle - far, middle - hole }, .{ middle + hole, middle + far } };
        var count: usize = 0;
        for (bands) |band| {
            const s: [2]f64 = .{ @max(0, band[0]), @min(self.length, band[1]) };
            if (!(s[0] <= s[1])) continue;
            if (hollow > 0 and !facesArc(e, arc, vec.addScaled2(from, self.along, s[0]), vec.addScaled2(from, self.along, s[1]), reach)) continue;
            // The two are one where nothing parts them
            if (count == 1 and hole == 0) {
                found[0][1] = s[1];
                continue;
            }
            found[count] = s;
            count += 1;
        }
        return found[0..count];
    }

    /// Cuts `s` to where `at + slope * s` lies from `lo` to `hi`; whether any of it does.
    fn cutTo(s: *[2]f64, at_start: f64, slope: f64, lo: f64, hi: f64) bool {
        if (@abs(slope) < std.math.floatMin(f64)) return at_start >= lo and at_start <= hi;
        const p = (lo - at_start) / slope;
        const q = (hi - at_start) / slope;
        s[0] = @max(s[0], @min(p, q));
        s[1] = @min(s[1], @max(p, q));
        return s[0] <= s[1];
    }

    /// Whether `arc` of edge `e`, and `reach` past its ends, comes between the directions `u` and
    /// `v` from its centre, the way round under a half turn.
    fn facesArc(e: InputEdge, arc: Arc, u: Vec2, v: Vec2, reach: f64) bool {
        const start = vec.sub2(if (arc.ccw) e.a else e.b, arc.c);
        const width = trig.atan2(vec.cross2(u, v), vec.dot2(u, v));
        const first = if (width < 0) v else u;
        const slack = reach / (arc.r - reach);
        const turn = @mod(trig.atan2(vec.cross2(start, first), vec.dot2(start, first)), 2 * std.math.pi);
        return turn <= overlay_mod.arcSweep(e.a, e.b, arc) + slack or turn + @abs(width) >= 2 * std.math.pi - slack;
    }
};

fn flat(p: Vec2) Vec3 {
    return .{ p[0], p[1], 0 };
}

/// An edge of a region as the overlay would be given it.
pub const Placed = struct { edge: InputEdge, region: u32, chord: bool };

/// Finds the regions with a chord something lies too near: `crowded[r]` is set for each, the others
/// left as they are; whether any was.
///
/// A chord is clear when every edge that comes within `CLEAR` zones of it does so along a stretch
/// of its own, apart from every other edge's and from both the chord's ends, but for the edges that
/// end there with it. Each vertex the overlay makes on the chord is then its crossing with one edge,
/// or its end, and nothing else is in reach of a weld, a cut or an order there: no decision hangs on
/// it. Copies of one edge (a side two regions share) are one to the overlay, and here; and edges that
/// pass one place to rounding meet there, as they do to the overlay (`Place`).
pub fn findCrowded(allocator: std.mem.Allocator, placed: []const Placed, zone: f64, rounding: f64, crowded: []bool) error{OutOfMemory}!bool {
    const boxes = try allocator.alloc(Box3, placed.len);
    defer allocator.free(boxes);
    for (placed, boxes) |x, *box| {
        const its = overlay_mod.Overlay.boxOfInput(x.edge);
        box.* = .{ .min = flat(its.min), .max = flat(its.max) };
    }
    var tree = try bvh_mod.Bvh.build(allocator, boxes);
    defer tree.deinit(allocator);
    var beside: Beside = .{ .allocator = allocator, .placed = placed, .clear = CLEAR * zone, .rounding = rounding };
    defer beside.stretches.deinit(allocator);
    var any = false;
    for (placed, 0..) |x, i| {
        if (!x.chord or crowded[x.region]) continue;
        if (!try beside.isCrowded(&tree, @intCast(i))) continue;
        crowded[x.region] = true;
        any = true;
    }
    return any;
}

/// A place on a chord that edges pass or end at to rounding: one vertex, whatever takes it as such.
/// Outlines drawn on a grid have many (a comb's slots end on one line, and the sides from their
/// corners run along it).
const Place = struct {
    p: Vec2,
    /// The directions of the lines that pass it, no two alike.
    lines: [MOST_LINES]Vec2 = undefined,
    count: usize = 0,

    /// Whether line `e` passes the place or ends there, with no other end near it, and crosses
    /// each line that passes it right there, or is that line; then counted with them.
    fn takes(self: *Place, e: InputEdge, clear: f64, rounding: f64) bool {
        if (e.arc != null or incidence.segmentDistance2(e.a, e.b, self.p) > rounding) return false;
        for ([2]Vec2{ e.a, e.b }) |end| {
            const d = vec.distance2(end, self.p);
            if (d > rounding and d <= 2 * clear) return false;
        }
        const side: Side = .of(e);
        for (self.lines[0..self.count]) |line| {
            const across = @abs(vec.cross2(line, side.along));
            if (across * side.length <= rounding) return true;
            // Two lines a rounding from the place cross as far off as they are nearly one
            if (across * clear < MOST_LINES * rounding) return false;
        }
        if (self.count == MOST_LINES) return false;
        self.lines[self.count] = side.along;
        self.count += 1;
        return true;
    }
};

/// What lies beside a chord (`findCrowded`).
const Beside = struct {
    allocator: std.mem.Allocator,
    placed: []const Placed,
    clear: f64,
    rounding: f64,
    chord: u32 = 0,
    side: Side = undefined,
    stretches: std.ArrayList(Stretch) = .empty,
    out_of_memory: bool = false,

    /// Where along the chord an edge is near it.
    const Stretch = struct {
        lo: f64,
        hi: f64,
        edge: u32,

        fn lessThan(_: void, x: Stretch, y: Stretch) bool {
            return x.lo < y.lo or (x.lo == y.lo and x.edge < y.edge);
        }
    };

    fn isCrowded(self: *Beside, tree: *const bvh_mod.Bvh, chord: u32) error{OutOfMemory}!bool {
        const e = self.placed[chord].edge;
        self.chord = chord;
        self.side = .of(e);
        self.stretches.clearRetainingCapacity();
        tree.querySegment(flat(e.a), flat(self.side.along), 0, self.side.length, self.clear, self, visit);
        if (self.out_of_memory) return error.OutOfMemory;
        const its = self.stretches.items;
        std.mem.sort(Stretch, its, {}, Stretch.lessThan);
        // How far from each end the edges that end there with it, or pass there, are near it
        var from: f64 = 0;
        var to = self.side.length;
        var start: Place = .{ .p = e.a };
        var end: Place = .{ .p = e.b };
        var rest: usize = 0;
        for (its) |s| {
            const x = self.placed[s.edge].edge;
            if (s.lo <= 0 and (endsAt(x, e.a) or start.takes(x, self.clear, self.rounding))) {
                from = @max(from, s.hi);
            } else if (s.hi >= self.side.length and (endsAt(x, e.b) or end.takes(x, self.clear, self.rounding))) {
                to = @min(to, s.lo);
            } else {
                its[rest] = s;
                rest += 1;
            }
        }
        if (!(from < to)) return true;
        var last: ?Stretch = null;
        var place: ?Place = null;
        for (its[0..rest]) |s| {
            if (s.lo <= from or s.hi >= to) return true;
            const x = self.placed[s.edge].edge;
            if (last) |*before| if (s.lo <= before.hi) {
                const first = self.placed[before.edge].edge;
                if (sameEdge(first, x, self.rounding)) continue;
                if (place == null) {
                    place = .{ .p = self.crossing(first) orelse return true };
                    if (!place.?.takes(first, self.clear, self.rounding)) return true;
                }
                if (!place.?.takes(x, self.clear, self.rounding)) return true;
                before.hi = @max(before.hi, s.hi);
                continue;
            };
            last = s;
            place = null;
        }
        return false;
    }

    /// Where the chord's line crosses that of `e`; none for an arc.
    fn crossing(self: *const Beside, e: InputEdge) ?Vec2 {
        if (e.arc != null) return null;
        const along = Side.of(e).along;
        const across = vec.cross2(self.side.along, along);
        if (@abs(across) <= self.rounding / self.clear) return null;
        return self.side.at(vec.cross2(vec.sub2(e.a, self.side.from), along) / across);
    }

    fn visit(self: *Beside, item: u32) bool {
        if (item == self.chord) return true;
        work.add(.offset_clear, 1);
        var found: [2][2]f64 = undefined;
        for (self.side.near(self.placed[item].edge, self.clear, &found)) |s| {
            self.stretches.append(self.allocator, .{ .lo = s[0], .hi = s[1], .edge = item }) catch {
                self.out_of_memory = true;
                return false;
            };
        }
        return true;
    }

    fn endsAt(e: InputEdge, p: Vec2) bool {
        return overlay_mod.sameBits(e.a, p) or overlay_mod.sameBits(e.b, p);
    }
};
