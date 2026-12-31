//! The vertices that decide nothing (Leo, 2026-12-10: seams decide nothing): the overlay's
//! `Joint.smooth` read from a body. A vertex joining two edges of one circle's or ellipse's record, one
//! arriving at it and the other leaving it the way the circle runs, and nothing else but
//! D7 seam edges (`flags.seam`): a seam the sheet build splits a circle at
//! (`sketch/boolean.arcSpecs`), the point opposite it where a whole circle's halves meet, a
//! vertex the overlay kept on a run of arcs back where it started, and in a solid the ends
//! of a seam a sweep or a primitive splits a periodic face at; and a vertex where seam edges
//! alone meet, inside a face split both ways (a torus's, where its latitude crosses a split
//! angle), which is on no run at all (`decidesNothing`, not `at`). It carries no geometry: where
//! it lies is the parameterization's choice. So it is no feature of the length rule, which
//! measures an arc across it as the run between two real vertices (`check.zig`), of the
//! vertices kept apart (`check.verticesApart`), or of the nearest features
//! (`query/overlap.nearest`, which the boolean's operands' feature size and the made
//! solid's rules read), and a seam edge is no feature of the nearest either. One rule for
//! every reader. Taken for features, a disc united with a triangle whose tip lay 1.01e-5
//! above the seam the build split the circle at kept an edge from the tip to the seam,
//! refused `edge_too_short` in place and made mirrored in x, and its extrusion a short arc
//! at the seam's upright, refused the same way (the audit of tolerance semantics).

const std = @import("std");
const geometry = @import("../geometry/types.zig");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const work = @import("../work.zig");
const Body = body_mod.Body;

pub const Error = error{OutOfMemory};

/// Whether edge `e` of `b` is only a seam (D7): its two faces lie on one curved surface
/// record, one way out, so it bounds nothing and lies where the parameterization puts it.
/// The one rule, by geometry: the sewing sets the flag by it (`flags.seam`, `construct/
/// sew.zig`), the checker holds the flag to it, and the slice reads it (`seamsOf`). A plane
/// has no seam: an edge between two faces of one plane is a cut the overlay or a
/// simplification left (`redundant_topology`). Said by each builder of its own edges, the
/// flag was set on a part turn's cap edges past a half turn (find mz), and not on a smooth
/// vertex's latitude (find mg) nor on any edge of the torus primitive.
pub fn isSeam(b: *const Body, e: *const types.Edge) bool {
    if (e.flags.tombstone or e.flags.degenerate or e.coedge == .none) return false;
    const partner = b.coedge(e.coedge).partner;
    if (partner == .none) return false;
    const f = b.face(b.loop(b.coedge(e.coedge).loop).face);
    const g = b.face(b.loop(b.coedge(partner).loop).face);
    return f.surface.kind != .plane and f.surface.eql(g.surface) and f.same_sense == g.same_sense;
}

/// Which edges of `b` are only seams (`isSeam`), one flag an edge; the caller frees it.
pub fn seamsOf(allocator: std.mem.Allocator, b: *const Body) Error![]bool {
    const out = try allocator.alloc(bool, b.edges.items.len);
    for (out, b.edges.items) |*seam, *e| seam.* = isSeam(b, e);
    return out;
}

/// A body's vertices that decide nothing: each vertex's edge arriving and edge leaving (by
/// the edges' parameter) when smooth, inside a run of arcs, else `NONE`; and whether seams
/// alone meet at it, on no run. A body with no arc between two vertices and no seam has
/// neither and no tables (empty, read as `NONE` throughout).
pub const Smooth = struct {
    arriving: []u32,
    leaving: []u32,
    /// Whether seam edges alone end at each vertex.
    on_seams: []bool = &.{},

    pub const NONE = std.math.maxInt(u32);

    /// What a run of edges across smooth vertices spans on its circle: from its first real
    /// vertex's place to its last's, the turn nearest the edges' parameters' sweep; and
    /// those two vertices, where the run starts and where it ends.
    pub const Span = struct { from: f64, to: f64, start: types.VertexIndex, end: types.VertexIndex };

    /// A whole circle no real vertex lies on, its pieces joined at smooth vertices around it:
    /// its least edge, which stands for it; that edge's start on the circle and a turn on; and
    /// the largest gap of its vertices, the reach it lies in a plane by.
    pub const Whole = struct { first: u32, from: f64, to: f64, gap: f64 };

    /// What a circle's edge is a piece of (`run`). A run that closes on itself is an answer of
    /// its own, never no answer: it has no ends, and which pieces it lies in decides nothing.
    /// Told that there was no run, a reader took each piece for an edge between two vertices,
    /// and a disc turned 1.1e-5 rad in its plane, its seam that far from the one its turn
    /// about an axis splits it at, was refused `edge_too_short` (the review of find mz).
    pub const Run = union(enum) { open: Span, whole: Whole };

    pub fn init(allocator: std.mem.Allocator, b: *const Body) Error!Smooth {
        return without(allocator, b, null);
    }

    /// The smooth vertices of a body read without the edges `seams` marks, one flag an edge:
    /// its flagged seams (null), or every edge a reader takes for none (`boolean/section.zig`,
    /// whose faces are joined across them).
    pub fn without(allocator: std.mem.Allocator, b: *const Body, seams: ?[]const bool) Error!Smooth {
        // Only an arc or a seam makes a vertex decide nothing: a body with none (a box, a
        // polyhedron, a boolean of planar solids) pays nothing for the tables (the bench's
        // box ×1000 ran 5-10% slower for them, every check of a solid building three,
        // 2026-12-10)
        for (b.edges.items, 0..) |e, i| {
            const seam = readAsSeam(b, seams, i);
            if ((seam and !e.flags.tombstone) or isArc(e, seam)) break;
        } else return .{ .arriving = &.{}, .leaving = &.{}, .on_seams = &.{} };
        work.add(.smooth_steps, b.edges.items.len);
        const n = b.vertices.items.len;
        const arriving = try allocator.alloc(u32, n);
        errdefer allocator.free(arriving);
        const leaving = try allocator.alloc(u32, n);
        errdefer allocator.free(leaving);
        const on_seams = try allocator.alloc(bool, n);
        errdefer allocator.free(on_seams);
        const count = try allocator.alloc(u32, n);
        defer allocator.free(count);
        @memset(arriving, NONE);
        @memset(leaving, NONE);
        @memset(on_seams, false);
        @memset(count, 0);
        for (b.edges.items, 0..) |e, i| {
            const seam = readAsSeam(b, seams, i);
            if (e.flags.tombstone) continue;
            if (seam) {
                on_seams[@backingInt(e.start)] = true;
                on_seams[@backingInt(e.end)] = true;
                continue;
            }
            count[@backingInt(e.start)] += 1;
            count[@backingInt(e.end)] += 1;
            if (!isArc(e, seam)) continue;
            arriving[@backingInt(e.end)] = @intCast(i);
            leaving[@backingInt(e.start)] = @intCast(i);
        }
        for (arriving, leaving, on_seams, count) |*in, *out, *alone, c| {
            alone.* = alone.* and c == 0;
            const smooth = c == 2 and in.* != NONE and out.* != NONE and in.* != out.* and b.edges.items[in.*].curve.eql(b.edges.items[out.*].curve);
            if (smooth) continue;
            in.* = NONE;
            out.* = NONE;
        }
        return .{ .arriving = arriving, .leaving = leaving, .on_seams = on_seams };
    }

    /// No run goes on through vertex `v`, whatever arcs meet there: an edge its reader left out
    /// (`without`) is a real one.
    pub fn stopAt(self: *Smooth, v: types.VertexIndex) void {
        if (self.arriving.len == 0) return;
        self.arriving[@backingInt(v)] = NONE;
        self.leaving[@backingInt(v)] = NONE;
    }

    pub fn deinit(self: *Smooth, allocator: std.mem.Allocator) void {
        allocator.free(self.arriving);
        allocator.free(self.leaving);
        allocator.free(self.on_seams);
    }

    /// Whether vertex `v` is no feature: smooth, or a vertex where seams alone meet (the
    /// latitude a smooth vertex of a profile sweeps, crossing a generator at a split angle).
    /// The second is on no run of arcs, so a reader of runs asks `at`.
    pub fn decidesNothing(self: *const Smooth, v: types.VertexIndex) bool {
        return self.at(v) or (self.on_seams.len != 0 and self.on_seams[@backingInt(v)]);
    }

    /// Whether vertex `v` is smooth, inside a run of arcs of one circle or ellipse.
    pub fn at(self: *const Smooth, v: types.VertexIndex) bool {
        return self.arrivingAt(v) != NONE;
    }

    /// The edge arriving at smooth vertex `v`, else `NONE`: a run's previous edge.
    pub fn arrivingAt(self: *const Smooth, v: types.VertexIndex) u32 {
        return if (self.arriving.len == 0) NONE else self.arriving[@backingInt(v)];
    }

    /// The edge leaving smooth vertex `v`, else `NONE`: a run's next edge.
    pub fn leavingAt(self: *const Smooth, v: types.VertexIndex) u32 {
        return if (self.leaving.len == 0) NONE else self.leaving[@backingInt(v)];
    }

    /// Whether edge `e` is an arc between two vertices that may join another at a smooth
    /// vertex: a live edge on a circle or an ellipse, not a seam, a point or a whole one.
    fn isArc(e: types.Edge, seam: bool) bool {
        return !e.flags.tombstone and !seam and !e.flags.degenerate and (e.curve.kind == .circle or e.curve.kind == .ellipse) and e.start != e.end;
    }

    /// Whether edge `i` is taken for none: by `seams`, or by its flag.
    fn readAsSeam(b: *const Body, seams: ?[]const bool, i: usize) bool {
        return if (seams) |list| list[i] else b.edges.items[i].flags.seam;
    }

    /// The first edge of the run edge `i` is a piece of, the one that leaves its first real
    /// vertex; where the run closes on itself, its least.
    pub fn firstOf(self: *const Smooth, b: *const Body, i: u32) u32 {
        const edges = b.edges.items;
        var first = i;
        var least = i;
        while (self.leavingAt(edges[first].start) == first) {
            first = self.arrivingAt(edges[first].start);
            if (first == i) return least;
            least = @min(least, first);
        }
        return first;
    }

    /// The run of edges across smooth vertices edge `i`, a circle's or an ellipse's, is a piece of: its span
    /// between the real vertex before it and the real one after, over their own places on
    /// the circle (not the parameters the build takes from the seam for an end within the
    /// zone of it, `arcSpecs`, a measure of where the seam lies: an arc 2.05e-5 long, its
    /// ends 0.9 zones before the seam and 1.15 after, measured 1.15e-5 there and 2.05e-5
    /// turned 0.5), or the whole circle where the run closes on itself. Null for an edge on
    /// neither. An ellipse's was none, and one a sweep splits at its seam 1 to 2 zones from an
    /// end was refused `edge_too_short` for the piece (find nj's class).
    pub fn run(self: *const Smooth, b: *const Body, i: u32) ?Run {
        const edges = b.edges.items;
        const curve = b.geometry.curve(edges[i].curve);
        switch (curve) {
            .circle, .ellipse => {},
            .line, .nurbs => return null,
        }
        const start = self.firstOf(b, i);
        const first = edges[start];
        var gap = b.vertex(first.start).gap;
        var sweep = first.t1 - first.t0;
        var last = start;
        while (self.arrivingAt(edges[last].end) == last) {
            last = self.leavingAt(edges[last].end);
            if (last == start) return .{ .whole = .{ .first = last, .from = first.t0, .to = first.t0 + geometry.TWO_PI, .gap = gap } };
            gap = @max(gap, b.vertex(edges[last].start).gap);
            sweep += edges[last].t1 - edges[last].t0;
        }
        const from = curve.project(b.point(first.start), b.tol.approx, geometry.PROJECT_STEPS);
        const to = curve.project(b.point(edges[last].end), b.tol.approx, geometry.PROJECT_STEPS);
        const turns = @round((sweep - (to - from)) / geometry.TWO_PI);
        return .{ .open = .{ .from = from, .to = to + turns * geometry.TWO_PI, .start = first.start, .end = edges[last].end } };
    }
};
