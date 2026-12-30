//! Edge discretization (docs/architecture.md §7.7): every edge of a body is cut into a
//! polyline once, so the faces on both sides share the same points and a mesh built on
//! them is watertight by construction. A line is its two vertices. A circle's edge takes
//! the points of the grid a full circle of its radius gets at the `Resolution`,
//! `segmentsFor(r)` equal steps from angle 0, that lie strictly inside the edge's range,
//! between its vertices and farther than the zone from them: the very polygon KupCAD's
//! mesh engine builds for the same circle (kernel parity), and two arcs of one circle
//! meet on the grid. A degenerate edge is one point. Two arcs tangent at a vertex and
//! curving the same way bound a cusp, and there the flatter arc takes the tighter one's
//! points' tangent coordinates too (`matchCusps`), so the two polylines cannot cross; two that
//! leave it at a slight angle are cut alike where a mesh found them crossing (`Twins`). A
//! free-form edge (an ellipse, a NURBS curve) is cut where its certified chords say
//! (`chords.zig`): each span's enclosure within the bow the resolution allows a circle's segment
//! of that chord.

const std = @import("std");
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const chords = @import("chords.zig");
const types = @import("../topology/types.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const curves = @import("../geometry/curves.zig");
const body_mod = @import("../topology/body.zig");
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const Tolerance = tolerance.Tolerance;

/// How near a parameter may come to an edge's end, as a share of the step (or of the
/// range), and still count as its own rather than the end's: the parameters' rounding. A
/// circle's grid point is the vertex's also within the zone of it (`discretizeRefined`).
const END_SLACK: f64 = 1e-9;
const TWO_PI = geometry.TWO_PI;
/// How far past its vertex a circle edge's end may lie, in zones, as the points here allow for:
/// the gaps of the edge and its vertex, a zone each at most. An edge with none ends at its
/// vertex (the checker's `endsAtVertices`).
const ARC_END_PAST: f64 = 2;
/// How often a circle's grid may be doubled past the first that cuts the edge (`segmentsOf`).
pub const MAX_DOUBLINGS: u8 = 8;
/// The most two arcs may part by at their vertex and be twins, as a cosine: a chord turns less at
/// any resolution of eight segments or more.
const TWINS_COSINE: f64 = 0.7;
/// How near the tighter twin's centre may come to the flatter one's circle, as a share of its
/// radius: from outside of it a ray meets that circle twice or not at all.
const TWINS_CENTRE: f64 = 0.99;
/// The farthest from its own centre a circle is seen from another's, in its radius (`shareCentres`):
/// farther out the rays meet it aslant.
const SHARED_CENTRE: f64 = 0.5;
/// How often twins are matched for one that is a twin of two (`matchTwins`).
const TWIN_PASSES: usize = 4;

/// The segments of the whole circle of radius `r` whose grid cuts a stretch of it turning
/// `turn`, `doublings` times refined: the resolution's, doubled once each; the first refinement
/// of a stretch shorter than a segment doubles until the segments are no longer than it. An
/// arc 14 long of radius 4,900 turns a seventieth of a segment, and eight doublings of the
/// circle's grid left it a chord beside a wall as thin as it bows (find qj). A stretch that bows
/// within `zone` is its chord, and cutting it opens nothing: its circle's grid is doubled alone.
pub fn segmentsOf(resolution: tolerance.Resolution, r: f64, turn: f64, zone: f64, doublings: u8) u64 {
    const n: u64 = resolution.segmentsFor(r);
    if (doublings == 0) return n;
    if (r * turn * turn <= 8 * zone) return n << @intCast(@min(doublings, MAX_DOUBLINGS));
    // What the count has room for, its doublings after: a turn that far down bows nothing
    const most = @clz(n) - 1 - MAX_DOUBLINGS;
    var slight: u8 = 0;
    while (slight < most and TWO_PI / @as(f64, @floatFromInt(n << @intCast(slight))) > turn * (1 + END_SLACK)) slight += 1;
    return n << @intCast(slight + @min(doublings, MAX_DOUBLINGS));
}

/// Whether no refinement cuts the step of a polyline between parameters `from` and `to` of
/// `curve`, an edge's that turns `turn`: a line's, or an arc's no longer than its finest grid's
/// (`segmentsOf`). A free-form step may always be halved once more (its certified spans say, not
/// its length).
pub fn isFinest(curve: curves.Curve, turn: f64, from: f64, to: f64, resolution: tolerance.Resolution, zone: f64) bool {
    return switch (curve) {
        .line => true,
        .circle => |circle| @abs(to - from) <= TWO_PI / @as(f64, @floatFromInt(segmentsOf(resolution, circle.r, turn, zone, MAX_DOUBLINGS))),
        .ellipse, .nurbs => false,
    };
}

/// The polylines of a body's edges: edge `e` runs through `points[starts[e]..starts[e + 1]]`
/// from its `t0` end to its `t1` end, the vertices' own points at the ends, each point's
/// parameter on the edge's curve in `params` (the ends' `t0` and `t1`); a tombstoned edge
/// has no points, a degenerate one its one point.
pub const EdgePoints = struct {
    points: []Vec3,
    params: []f64,
    starts: []u32,

    pub fn deinit(self: *EdgePoints, allocator: std.mem.Allocator) void {
        allocator.free(self.points);
        allocator.free(self.params);
        allocator.free(self.starts);
        self.* = undefined;
    }

    pub fn paramsOf(self: EdgePoints, e: types.EdgeIndex) []const f64 {
        const i = @backingInt(e);
        return self.params[self.starts[i]..self.starts[i + 1]];
    }

    pub fn of(self: EdgePoints, e: types.EdgeIndex) []const Vec3 {
        const i = @backingInt(e);
        return self.points[self.starts[i]..self.starts[i + 1]];
    }
};

/// The edges of `body` as polylines at `resolution`; owned by `allocator`.
pub fn discretize(allocator: std.mem.Allocator, body: *const Body, resolution: tolerance.Resolution, diag: *Diagnostics) Error!EdgePoints {
    return discretizeRefined(allocator, body, resolution, null, &.{}, Cap.none, null, diag);
}

/// The most interior points an edge, and all edges together, may have in a provisional
/// mesh (`tessellate.Budget`); `none` for the resolution's own counts.
pub const Cap = struct {
    per_edge: u32 = std.math.maxInt(u32),
    total: u32 = std.math.maxInt(u32),

    pub const none: Cap = .{};
};

/// As `discretize`, each curved edge refined `doublings[e]` times (a circle's grid doubled,
/// a free-form edge's certified spans halved): the finer polyline keeps the coarser one's
/// points, so an edge refined where its chords would cross a
/// neighbour still meets the edges around it where it did. Under `cap`, an edge with
/// more interior points than its share is resampled evenly at that many (the edges'
/// shares of the total in proportion to their counts), and `capped`, when given, is set
/// whenever that happened: such a polyline is a bounded picture, not the resolution's.
pub fn discretizeRefined(allocator: std.mem.Allocator, body: *const Body, resolution: tolerance.Resolution, doublings: ?[]const u8, twins: []const Twins, cap: Cap, capped: ?*bool, diag: *Diagnostics) Error!EdgePoints {
    const n_edges = body.edges.items.len;
    // Each edge's points strictly between its ends, with their parameters
    const interior = try allocator.alloc(std.ArrayList(Interior), n_edges);
    defer {
        for (interior) |*list| list.deinit(allocator);
        allocator.free(interior);
    }
    @memset(interior, .empty);
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        switch (body.geometry.curve(e.curve)) {
            .line => {},
            .circle => |circle| {
                const n = segmentsOf(resolution, circle.r, e.t1 - e.t0, body.tol.zone, if (doublings) |d| d[i] else 0);
                const step = TWO_PI / @as(f64, @floatFromInt(n));
                // The grid angles strictly between the ends; a few more steps than the
                // range holds are tried, since a range may start anywhere on the circle.
                // One within the zone of an end is the vertex (one point under the
                // tolerance): its chord to the vertex would be shorter than the zone, its
                // direction noise (an arc ending 4.2e-8 before the grid point where a
                // line of its face is tangent to it ran its chord back along the line, the
                // ring not simple: the fuzzer, 2026-11-16)
                const slack = @max(END_SLACK * step, body.tol.zone / circle.r);
                const first: i64 = @intFromFloat(@floor(e.t0 / step));
                const last: i64 = @intFromFloat(@ceil(e.t1 / step));
                var k = first;
                while (k <= last) : (k += 1) {
                    const angle = @as(f64, @floatFromInt(k)) * step;
                    if (angle <= e.t0 + slack or angle >= e.t1 - slack) continue;
                    try interior[i].append(allocator, .{ .t = angle, .p = circle.eval(angle) });
                }
            },
            // A free-form edge: the parameters its certified chords are cut at
            .ellipse, .nurbs => {
                var params: std.ArrayList(f64) = .empty;
                defer params.deinit(allocator);
                const curve = body.geometry.curve(e.curve);
                try chords.sampleParams(allocator, curve, e.t0, e.t1, resolution, &params, diag, .of(.edge, i));
                // Refined as a circle's grid is: each certified span halved a doubling
                const halvings: u8 = if (doublings) |d| @min(d[i], MAX_DOUBLINGS) else 0;
                try chords.halveSpans(allocator, e.t0, e.t1, &params, halvings, diag, .of(.edge, i));
                for (params.items) |t| try interior[i].append(allocator, .{ .t = t, .p = curve.eval(t) });
            },
        }
    }
    try applyCap(allocator, body, interior, cap, capped);
    try matchCusps(allocator, body, interior);
    // Again while an arc of two pairs hands the points of the one on to the other
    for (0..TWIN_PASSES) |_| {
        const before = countOf(interior);
        for (twins) |pair| if (pair.matched) try matchTwins(allocator, body, interior, pair);
        if (countOf(interior) == before) break;
    }
    var points: std.ArrayList(Vec3) = .empty;
    errdefer points.deinit(allocator);
    var params: std.ArrayList(f64) = .empty;
    errdefer params.deinit(allocator);
    const starts = try allocator.alloc(u32, n_edges + 1);
    errdefer allocator.free(starts);
    for (body.edges.items, 0..) |e, i| {
        starts[i] = @intCast(points.items.len);
        if (e.flags.tombstone) continue;
        if (e.flags.degenerate) {
            try points.append(allocator, body.point(e.start));
            try params.append(allocator, e.t0);
            continue;
        }
        try points.append(allocator, body.point(e.start));
        try params.append(allocator, e.t0);
        std.mem.sort(Interior, interior[i].items, {}, Interior.lessThan);
        for (interior[i].items) |between| {
            // Outside the edge the polyline would run back over itself, and every face beside
            // it be refined to the last doubling, for hours: a defect here, said at once
            if (!(between.t >= e.t0 - END_SLACK and between.t <= e.t1 + END_SLACK)) return diag.fail(error.NotValid, .{ .code = .limit_exceeded, .entity = .of(.edge, i), .label = "the parameter of a point of its polyline (outside the edge's range)", .measured = between.t, .threshold = if (between.t < e.t0) e.t0 else e.t1 });
            try points.append(allocator, between.p);
            try params.append(allocator, between.t);
        }
        try points.append(allocator, body.point(e.end));
        try params.append(allocator, e.t1);
    }
    starts[n_edges] = @intCast(points.items.len);
    const owned_points = try points.toOwnedSlice(allocator);
    errdefer allocator.free(owned_points);
    return .{ .points = owned_points, .params = try params.toOwnedSlice(allocator), .starts = starts };
}

fn countOf(interior: []const std.ArrayList(Interior)) usize {
    var total: usize = 0;
    for (interior) |list| total += list.items.len;
    return total;
}

/// Resamples evenly every edge whose interior points exceed its share of `cap`.
fn applyCap(allocator: std.mem.Allocator, body: *const Body, interior: []std.ArrayList(Interior), cap: Cap, capped: ?*bool) Error!void {
    var total: usize = 0;
    for (interior) |list| total += list.items.len;
    const share: f64 = if (total > cap.total) @as(f64, @floatFromInt(cap.total)) / @as(f64, @floatFromInt(total)) else 1;
    for (interior, body.edges.items) |*list, e| {
        var allowed: usize = cap.per_edge;
        if (share < 1) allowed = @min(allowed, @max(1, @as(usize, @intFromFloat(@floor(@as(f64, @floatFromInt(list.items.len)) * share)))));
        if (list.items.len <= allowed) continue;
        if (capped) |flag| flag.* = true;
        const curve = body.geometry.curve(e.curve);
        list.clearRetainingCapacity();
        for (1..allowed + 1) |k| {
            const t = e.t0 + (e.t1 - e.t0) * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(allowed + 1));
            try list.append(allocator, .{ .t = t, .p = curve.eval(t) });
        }
    }
}

/// A point of an edge's polyline between its ends, at the curve's parameter `t`.
const Interior = struct {
    t: f64,
    p: Vec3,
    /// Whether another arc's polyline goes by its place (`matchCusp`): one that no arc's does
    /// may move along its curve within the zone.
    fixed: bool = false,

    fn lessThan(_: void, a: Interior, b: Interior) bool {
        return a.t < b.t;
    }
};

/// An end of a circle edge at a vertex, for grouping the edges about each vertex.
const End = struct {
    vertex: u32,
    edge: u32,
    at_start: bool,

    fn lessThan(_: void, a: End, b: End) bool {
        return a.vertex < b.vertex;
    }
};

/// Two arcs tangent at a vertex, curving the same way, bound a cusp: a lens that narrows
/// to nothing at the vertex. Chords of the two cross there however fine their grids: the
/// flatter arc's first chord dips under the tighter arc (a chord lies inside its disc,
/// and near the vertex the chord falls away faster than the tighter arc does), and
/// refining both keeps the picture similar. So the flatter arc takes a point at every
/// tangent coordinate (along the common tangent from the vertex) the tighter arc's
/// points have, its far vertex among them, as far as the tighter arc turns less than a quarter and the flatter one
/// reaches, on from piece to piece where the circle of either is split (`onward`): both
/// polylines then interpolate their arcs' depths below the tangent at the
/// same places, the tighter always the deeper, and interpolation keeps that order (the
/// flatter polyline's own points between them lie on its arc, shallower still). Two
/// pieces of one circle, an S-joint (curving apart), a line against an arc (a line is its
/// own chord, which no chord of the arc can cross), and circles in different planes are
/// not cusps. An arc may be the flatter at one cusp and the tighter at another (at its two
/// ends, or at one vertex of three tangent arcs): the cusps are matched in vertex order,
/// each tighter arc's list put in parameter order before it is read, the points it took
/// as the flatter elsewhere among them or not yet (the 2D chain fuzzer's find gw,
/// 2026-12-03: an arc took a tighter arc's points at one end, appended after its own, and
/// at its other end, read from there, it began at its far end and matched nothing; the
/// cusp's two first chords lay on one line at every doubling, a spike pruned, and the
/// extrusion's mesh had a hole). Which comes first does not change a mesh: the read walks
/// the tighter arc from the cusp, and the points it takes as the flatter lie towards its
/// other end (2,880 chain rings in every point order, 2,520 reads before and 6,840 after,
/// meshed alike either way, 2026-12-03).
fn matchCusps(allocator: std.mem.Allocator, body: *const Body, interior: []std.ArrayList(Interior)) Error!void {
    const tol = body.tol;
    var ends = try circleEnds(allocator, body);
    defer ends.deinit(allocator);
    var groups: Groups = .{ .ends = ends.items };
    while (groups.next()) |group| for (group, 0..) |first, k| for (group[k + 1 ..]) |second| {
        if (first.edge == second.edge) continue;
        const cusp = cuspOf(body, first, second, tol) orelse continue;
        try matchCusp(allocator, body, ends.items, interior, cusp, tol);
    };
}

/// The ends of every circle edge, in the order of their vertices.
fn circleEnds(allocator: std.mem.Allocator, body: *const Body) Error!std.ArrayList(End) {
    var ends: std.ArrayList(End) = .empty;
    errdefer ends.deinit(allocator);
    for (body.edges.items, 0..) |e, i| {
        if (e.flags.tombstone or e.flags.degenerate) continue;
        if (body.geometry.curve(e.curve) != .circle) continue;
        try ends.append(allocator, .{ .vertex = @backingInt(e.start), .edge = @intCast(i), .at_start = true });
        try ends.append(allocator, .{ .vertex = @backingInt(e.end), .edge = @intCast(i), .at_start = false });
    }
    std.mem.sort(End, ends.items, {}, End.lessThan);
    return ends;
}

/// The ends at each vertex in turn.
const Groups = struct {
    ends: []const End,

    fn next(self: *Groups) ?[]const End {
        if (self.ends.len == 0) return null;
        var n: usize = 1;
        while (n < self.ends.len and self.ends[n].vertex == self.ends[0].vertex) n += 1;
        defer self.ends = self.ends[n..];
        return self.ends[0..n];
    }
};

/// Two circle edges tangent at a vertex, curving the same way: the tighter's end there
/// and the flatter's.
const Cusp = struct { tight: End, flat: End };

/// A circle edge as it leaves one of its ends: the unit tangent there pointing along the
/// edge away from that end's vertex, and the unit direction from the vertex to the centre.
const Leaving = struct { along: Vec3, inward: Vec3, circle: curves.Circle };

fn leaving(body: *const Body, end: End) Leaving {
    const e = body.edge(types.EdgeIndex.of(end.edge));
    const circle = body.geometry.curve(e.curve).circle;
    const t = if (end.at_start) e.t0 else e.t1;
    // d/dt of `c + r(cos t x + sin t y)`, the circle's own way round
    var along = vec.add(vec.scale(circle.x, -@sin(t)), vec.scale(circle.y, @cos(t)));
    if (!end.at_start) along = vec.scale(along, -1);
    const v = body.point(if (end.at_start) e.start else e.end);
    return .{ .along = along, .inward = vec.scale(vec.sub(circle.c, v), 1.0 / vec.distance(circle.c, v)), .circle = circle };
}

/// The vertex of a circle edge at its end `end`, or with `far` at its other one.
fn vertexAt(body: *const Body, end: End, far: bool) Vec3 {
    const e = body.edge(types.EdgeIndex.of(end.edge));
    return body.point(if (end.at_start != far) e.start else e.end);
}

fn sweepOf(body: *const Body, end: End) f64 {
    const e = body.edge(types.EdgeIndex.of(end.edge));
    return e.t1 - e.t0;
}

/// The next piece of the circle past the edge that leaves by `end`: the end by which an edge
/// on the same record leaves this one's far vertex the same way round. A circle's seam and a
/// split a boolean made alike, whatever else meets there: the arcs either side of the cusp go
/// on as they are. Null where the circle ends. `ends` in order of their vertices.
fn onward(body: *const Body, ends: []const End, end: End) ?End {
    const e = body.edge(types.EdgeIndex.of(end.edge));
    const v = @backingInt(if (end.at_start) e.end else e.start);
    var i = std.sort.lowerBound(End, ends, v, struct {
        fn order(vertex: u32, at: End) std.math.Order {
            return std.math.order(vertex, at.vertex);
        }
    }.order);
    while (i < ends.len and ends[i].vertex == v) : (i += 1) {
        const next = ends[i];
        if (next.edge != end.edge and next.at_start == end.at_start and body.edge(types.EdgeIndex.of(next.edge)).curve.eql(e.curve)) return next;
    }
    return null;
}

/// How far along the tangent at `end` the circle's pieces from there on are a graph over it:
/// `r·sin` of their sweep, a quarter turn at most (an arc longer than that curls back, and its
/// far end, behind the tangent, says nothing of how far it reaches).
fn reachOf(body: *const Body, ends: []const End, end: End, r: f64) f64 {
    var sweep: f64 = 0;
    var piece: ?End = end;
    while (piece) |at| : (piece = onward(body, ends, at)) {
        sweep += sweepOf(body, at);
        if (sweep >= std.math.pi / 2.0) return r;
    }
    return r * @sin(sweep);
}

/// The cusp of two circle edges' ends at one vertex, or null when they bound none. Two
/// pieces of one circle record (`CurveRef.eql`) are no cusp, as the body's own readers
/// tell one circle (`topology/smooth.zig`); two records are two circles, a cusp where they are
/// tangent. By centres and radii each within the zone, separately and plain, two records
/// the interner and the overlay keep apart (centres and radii 0.6 zones apart, 1.2 zones
/// by `sameCircle`) read as one, and their chords near the vertex went unmatched (the
/// audit of 2026-12-14, decisions inventory D1-4, O1-c).
fn cuspOf(body: *const Body, first: End, second: End, tol: Tolerance) ?Cusp {
    // One circle (two pieces at a seam): no cusp
    if (body.edge(types.EdgeIndex.of(first.edge)).curve.eql(body.edge(types.EdgeIndex.of(second.edge)).curve)) return null;
    const a = leaving(body, first);
    const b = leaving(body, second);
    // Tangent at the vertex, leaving it the same way, curving to the same side, coplanar
    if (!tol.sameDirection(a.along, b.along)) return null;
    if (vec.dot(a.inward, b.inward) <= 0) return null;
    if (!tol.parallel(a.circle.normal(), b.circle.normal())) return null;
    const inner_first = a.circle.r < b.circle.r;
    return .{ .tight = if (inner_first) first else second, .flat = if (inner_first) second else first };
}

/// Whether vertex `v` of an edge on `circle` stands for the edge's point at `p`: within the
/// zone of it along the circle, as for a grid point, where the vertex is off it: the chord
/// between the two then has the direction of the miss, not the arc's, and crossed a line that
/// leaves the vertex back along the arc at every doubling. A vertex on its circle does only
/// where the two are one place (`onePlace`). Left out by the zone, a vertex just
/// past a point of the tighter arc had the flatter arc's chord cross the tighter one's until
/// both were as fine as the miss (two circles 1e-4 of their radius apart, a seam on each).
fn standsFor(circle: curves.Circle, v: Vec3, p: Vec3, tol: Tolerance) bool {
    const out = vec.sub(v, circle.c);
    const foot = vec.addScaled(circle.c, out, circle.r / vec.length(out));
    const off = vec.distance(v, foot) > canonical.roundingAt(vec.length(v) + circle.r);
    return vec.distance(foot, p) <= if (off) tol.zone else onePlace(circle, v, tol);
}

/// How near two points of `circle` about `p` are one: where their own rounding would turn the
/// chord between them, by `rounding / apart`, as much as one moved to the other is moved, in
/// zones: alike at the mean of the two.
fn onePlace(circle: curves.Circle, p: Vec3, tol: Tolerance) f64 {
    return @sqrt(canonical.roundingAt(vec.length(p) + circle.r) * tol.zone);
}

/// The flatter arc of `cusp` sampled at the tighter one's points' tangent coordinates. A point
/// of its own grid within the zone of one is moved there: kept, it stood for it, and since two
/// circles tangent at the vertex are one picture at two sizes about it, grid points at one
/// angle of the two lie on one line through the vertex, the first two chords one line at every
/// doubling (find nn). One already another tighter arc's place stays, and this is one more
/// beside it: with the second left out, that arc had none, its first chord the flatter one's.
fn matchCusp(allocator: std.mem.Allocator, body: *const Body, ends: []const End, interior: []std.ArrayList(Interior), cusp: Cusp, tol: Tolerance) Error!void {
    const tight = leaving(body, cusp.tight);
    const flat = leaving(body, cusp.flat);
    const v = vertexAt(body, cusp.tight, false);
    // Measured from the vertex's place on the flatter circle: the vertex may lie the zone off it,
    // and points measured from there did too, under the tighter arc however fine the grid
    const foot = vec.sub(flat.circle.c, vec.scale(flat.inward, flat.circle.r));
    const reach = @min(reachOf(body, ends, cusp.flat, flat.circle.r) - tol.zone, flat.circle.r);
    // The flatter arc's piece the places have come to, and how far round from the vertex it ends
    var piece = cusp.flat;
    var ends_at = sweepOf(body, piece);
    var s_prev: f64 = 0;
    var tight_piece: ?End = cusp.tight;
    while (tight_piece) |from| : (tight_piece = onward(body, ends, from)) {
        // The tighter arc's points from the vertex outward (its list put in parameter order,
        // from the vertex when the vertex is its start, towards it otherwise), then its far
        // vertex: the ordering wants the flatter arc sampled at every point of the tighter
        // polyline, its last too (a tighter arc of one chord, 7e-4 rad of a radius 100,
        // tangent to a flatter one of radius 1000 cut every 12°: the flatter arc's first
        // chord left the vertex steeper than the tighter one's only chord, and no doubling
        // the tessellator makes brought it under)
        const tight_points = interior[from.edge].items;
        std.mem.sort(Interior, tight_points, {}, Interior.lessThan);
        const n = tight_points.len;
        for (0..n + 1) |k| {
            const own: ?*Interior = if (k == n) null else &tight_points[if (from.at_start) k else n - 1 - k];
            const q = if (own) |point| point.p else vertexAt(body, from, true);
            const s = vec.dot(vec.sub(q, v), tight.along);
            // Past a quarter turn the arc is no graph over the tangent; past the flatter
            // arc's reach there is nothing to match
            if (s <= s_prev or s >= reach) return;
            s_prev = s;
            if (own) |point| point.fixed = true;
            const turned = std.math.asin(s / flat.circle.r);
            while (turned > ends_at) {
                piece = onward(body, ends, piece) orelse return;
                ends_at += sweepOf(body, piece);
            }
            // The flatter circle's point at tangent coordinate `s`, below the tangent by the
            // circle's drop there
            const drop = flat.circle.r - @sqrt(flat.circle.r * flat.circle.r - s * s);
            const p = vec.add(vec.add(foot, vec.scale(flat.along, s)), vec.scale(flat.inward, drop));
            try place(allocator, body, interior, piece, flat.circle, p, tol);
        }
    }
}

/// Puts `p`, a point of `circle`, among the points of the edge `piece` on it, where neither an
/// end nor a point of its own is there already (`standsFor`).
fn place(allocator: std.mem.Allocator, body: *const Body, interior: []std.ArrayList(Interior), piece: End, circle: curves.Circle, p: Vec3, tol: Tolerance) Error!void {
    if (standsFor(circle, vertexAt(body, piece, false), p, tol) or standsFor(circle, vertexAt(body, piece, true), p, tol)) return;
    // In the edge's own turn, which may start before 0 (a revolved copy on the profile's
    // circle): left a turn on, the point was put after the edge's end, the polyline
    // crossed itself and no refinement mended it (the review of find nd)
    const edge = body.edge(types.EdgeIndex.of(piece.edge));
    const inside = tol.zone / circle.r;
    const past = ARC_END_PAST * inside;
    const t = geometry.atOrAfter(circle.project(p), edge.t0 - past);
    // Past an end, between it and its vertex, the point is the vertex's. Farther out it is
    // none of the edge's, and refused as a defect (`discretizeRefined`)
    if (t <= edge.t0 or (t >= edge.t1 and t <= edge.t1 + past)) return;
    const matched: Interior = .{ .t = t, .p = p, .fixed = true };
    for (interior[piece.edge].items) |*have| {
        if (vec.distance(have.p, p) > if (have.fixed) onePlace(circle, p, tol) else tol.zone) continue;
        have.* = matched;
        break;
    } else try interior[piece.edge].append(allocator, matched);
}

/// Two arcs of one plane leaving a vertex nearly the same way and curving to one side, at an
/// angle and so no cusp: the two sides of a thin wall's end. Their chords cross near the vertex
/// until they turn less than the arcs part by, eight doublings of both for two arcs 1e-3 rad
/// apart; cut at the same places they cross at no resolution (`matchTwins`), which a mesh asks
/// for where they did (`matched`, `fresh` since the last mesh): elsewhere each keeps the points
/// of its circle.
pub const Twins = struct {
    tight: End,
    flat: End,
    /// The point inside both circles the two are seen from (`shareCentres`).
    centre: Vec3,
    matched: bool = false,
    fresh: bool = false,
};

/// Every two twins of `body`, in the order of their vertices.
pub fn twinsOf(allocator: std.mem.Allocator, body: *const Body, twins: *std.ArrayList(Twins)) Error!void {
    var ends = try circleEnds(allocator, body);
    defer ends.deinit(allocator);
    var groups: Groups = .{ .ends = ends.items };
    while (groups.next()) |group| for (group, 0..) |first, k| for (group[k + 1 ..]) |second| {
        if (first.edge == second.edge) continue;
        if (body.edge(types.EdgeIndex.of(first.edge)).curve.eql(body.edge(types.EdgeIndex.of(second.edge)).curve)) continue;
        const a = leaving(body, first);
        const b = leaving(body, second);
        if (vec.dot(a.along, b.along) < TWINS_COSINE) continue;
        if (!body.tol.parallel(a.circle.normal(), b.circle.normal())) continue;
        const pair: Twins = if (a.circle.r < b.circle.r) .{ .tight = first, .flat = second, .centre = a.circle.c } else .{ .tight = second, .flat = first, .centre = b.circle.c };
        // Seen from the tighter one's centre each place is one place of the flatter one too, and the two
        // curve to one side
        const flat = if (a.circle.r < b.circle.r) b.circle else a.circle;
        const tight = if (a.circle.r < b.circle.r) a.circle else b.circle;
        if (vec.distance(flat.c, tight.c) >= TWINS_CENTRE * flat.r) continue;
        try twins.append(allocator, pair);
    };
    try shareCentres(allocator, body, twins.items);
}

/// Has the twins whose circles lie about one another seen from one centre, the tightest's: a place
/// handed on from pair to pair and back is then the same place. Seen from each pair's own, three
/// circles that cross one another had it back beside itself, for ever.
fn shareCentres(allocator: std.mem.Allocator, body: *const Body, twins: []Twins) Error!void {
    const Pair = struct { twins: *Twins, tight: u32, flat: u32 };
    var circles: std.ArrayList(struct { circle: curves.Circle, leader: u32 }) = .empty;
    defer circles.deinit(allocator);
    var known: std.AutoHashMapUnmanaged(geometry.CurveRef, u32) = .empty;
    defer known.deinit(allocator);
    const pairs = try allocator.alloc(Pair, twins.len);
    defer allocator.free(pairs);
    for (twins, pairs) |*two, *pair| {
        var of: [2]u32 = undefined;
        for ([_]End{ two.tight, two.flat }, &of) |end, *k| {
            const curve = body.edge(types.EdgeIndex.of(end.edge)).curve;
            const entry = try known.getOrPut(allocator, curve);
            if (!entry.found_existing) {
                entry.value_ptr.* = @intCast(circles.items.len);
                try circles.append(allocator, .{ .circle = body.geometry.curve(curve).circle, .leader = entry.value_ptr.* });
            }
            k.* = entry.value_ptr.*;
        }
        pair.* = .{ .twins = two, .tight = of[0], .flat = of[1] };
    }
    // From the tightest out: when a circle takes its leader, every tighter twin of it has its own
    std.mem.sort(Pair, pairs, circles.items, struct {
        fn lessThan(all: @TypeOf(circles.items), a: Pair, b: Pair) bool {
            const ra = all[a.flat].circle.r;
            const rb = all[b.flat].circle.r;
            return if (ra != rb) ra < rb else if (a.flat != b.flat) a.flat < b.flat else a.tight < b.tight;
        }
    }.lessThan);
    for (pairs) |pair| {
        const flat = &circles.items[pair.flat];
        const theirs = circles.items[pair.tight].leader;
        const leader = circles.items[theirs].circle;
        if (leader.r < circles.items[flat.leader].circle.r and isWellInside(leader.c, flat.circle)) flat.leader = theirs;
    }
    for (pairs) |pair| {
        const tight = circles.items[pair.tight];
        const flat = circles.items[pair.flat];
        for ([_]u32{ tight.leader, flat.leader }) |k| {
            const centre = circles.items[k].circle.c;
            if (!isWellInside(centre, tight.circle) or !isWellInside(centre, flat.circle)) continue;
            pair.twins.centre = centre;
            break;
        }
    }
}

fn isWellInside(p: Vec3, circle: curves.Circle) bool {
    return vec.distance(p, circle.c) <= SHARED_CENTRE * circle.r;
}

/// Cuts each of two twins where the other is, seen from one centre inside both, from their
/// vertex as far as the shorter goes and on from piece to piece where a circle is split. Between
/// two rays the nearer polyline of two stays the nearer: a line's distance along the ray is one
/// over a sum of the ray's direction, and two such sums that differ one way at both rays do
/// between them. Only along the chords that could reach the other arc (`Sight.closeSpans`): places
/// handed on from pair to pair, each seen from its own centre, come back as others, and matched all
/// their length the arcs of a dozen overlapping circles had 12,600 points each (find sr).
fn matchTwins(allocator: std.mem.Allocator, body: *const Body, interior: []std.ArrayList(Interior), pair: Twins) Error!void {
    var ends = try circleEnds(allocator, body);
    defer ends.deinit(allocator);
    const tight = leaving(body, pair.tight);
    const flat = leaving(body, pair.flat);
    const centre = pair.centre;
    // The angle round the centre from the vertex, the way the arcs run
    const v = vertexAt(body, pair.tight, false);
    const x = vec.normalized(vec.sub(v, centre)) orelse return;
    const y = vec.normalized(vec.sub(tight.along, vec.scale(x, vec.dot(tight.along, x)))) orelse return;
    var stations: [2]std.ArrayList(Station) = .{ .empty, .empty };
    defer for (&stations) |*list| list.deinit(allocator);
    for ([_]End{ pair.tight, pair.flat }, &stations) |from, *list| {
        var last: f64 = 0;
        var piece: ?End = from;
        walk: while (piece) |at| : (piece = onward(body, ends.items, at)) {
            const own = interior[at.edge].items;
            std.mem.sort(Interior, own, {}, Interior.lessThan);
            for (0..own.len + 1) |k| {
                const p = if (k == own.len) vertexAt(body, at, true) else own[if (at.at_start) k else own.len - 1 - k].p;
                const d = vec.sub(p, centre);
                const angle = geometry.angleOf(vec.dot(d, x), vec.dot(d, y));
                // Round to the vertex again: the circle's whole turn
                if (angle <= last) break :walk;
                last = angle;
                try list.append(allocator, .{ .angle = angle, .p = p, .piece = at, .end = k == own.len });
            }
        }
    }
    const seen: [2]Sight = .{ .of(tight.circle, centre), .of(flat.circle, centre) };
    var close: [2]std.ArrayList([2]f64) = .{ .empty, .empty };
    defer for (&close) |*list| list.deinit(allocator);
    for (&close, 0..) |*spans, side| try Sight.closeSpans(allocator, seen[1 - side].circle, v, body.tol.zone, stations[side].items, spans);
    for (seen, 0..) |sight, side| {
        const own = stations[side].items;
        if (own.len == 0) return;
        var at: usize = 0;
        var span: [2]usize = .{ 0, 0 };
        for (stations[1 - side].items) |s| {
            while (at < own.len and (!own[at].end or own[at].angle < s.angle)) at += 1;
            if (at == own.len) break;
            const reached = for (close, &span) |spans, *k| {
                while (k.* < spans.items.len and spans.items[k.*][1] < s.angle) k.* += 1;
                if (k.* < spans.items.len and spans.items[k.*][0] <= s.angle) break true;
            } else false;
            if (!reached) continue;
            const ray = vec.normalized(vec.sub(s.p, centre)) orelse continue;
            try place(allocator, body, interior, own[at].piece, sight.circle, vec.addScaled(centre, ray, sight.far(ray)), body.tol);
        }
    }
}

/// A circle seen from a point inside it, `out` from its centre.
const Sight = struct {
    circle: curves.Circle,
    out: Vec3,

    fn of(circle: curves.Circle, from: Vec3) Sight {
        return .{ .circle = circle, .out = vec.sub(from, circle.c) };
    }

    /// How far the circle is along the unit direction `ray`.
    fn far(self: Sight, ray: Vec3) f64 {
        const off = vec.length(self.out);
        const b = vec.dot(self.out, ray);
        return @sqrt(@max(0, b * b + (self.circle.r - off) * (self.circle.r + off))) - b;
    }

    /// Appends the angles that those chords of this circle's polyline go over which come inside
    /// `other`, from the vertex on. The other's polyline lies within its circle, so no other
    /// chord can meet it; one that is inside all along is the inner one, met only by the other's.
    fn closeSpans(allocator: std.mem.Allocator, other: curves.Circle, vertex: Vec3, zone: f64, stations: []const Station, spans: *std.ArrayList([2]f64)) Error!void {
        var from: Station = .{ .angle = 0, .p = vertex, .piece = undefined, .end = false };
        for (stations) |s| {
            defer from = s;
            const ends = @max(vec.distance(from.p, other.c), vec.distance(s.p, other.c));
            if (ends < other.r - zone) continue;
            const along = vec.sub(s.p, from.p);
            const length2 = vec.dot(along, along);
            const t = if (length2 > 0) std.math.clamp(vec.dot(vec.sub(other.c, from.p), along) / length2, 0, 1) else 0;
            if (vec.distance(vec.addScaled(from.p, along, t), other.c) <= other.r + zone) try spans.append(allocator, .{ from.angle, s.angle });
        }
    }
};

/// A point of an arc's polyline as `matchTwins` goes along it: the piece it is on, and whether it
/// is that piece's far vertex.
const Station = struct { angle: f64, p: Vec3, piece: End, end: bool };
