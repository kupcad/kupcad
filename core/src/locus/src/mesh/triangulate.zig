//! A constrained Delaunay triangulation of a polygon with holes (docs/architecture.md
//! §7.7, D13; KNOWLEDGE §8): the polygon is cut into y-monotone pieces by a plane sweep
//! with helpers (BKOS §3.2, holes native), each piece is triangulated by the two-chain
//! stack walk (BKOS §3.3), and Lawson flips (BKOS Lemma 9.4) turn the result into the
//! constrained Delaunay triangulation, the polygon's own edges never flipped. Every turn
//! and every circle test is an exact predicate and every tie is broken by the
//! lexicographic order (y, then x), so the output is deterministic for any input in any
//! position, collinear and level vertices included. The polygon may be weakly simple: a
//! ring may pass through a point twice and rings may touch at points (a face pinched at
//! a vertex, a hole touching the outer loop, what the overlay's boundary walk makes), as
//! long as no edges cross. Before the sweep, the rings are rewoven at every such point
//! by the tightest turn (the edge arriving at the point continues into the first edge
//! leaving it clockwise), so each passage through a point is a wedge of the region there
//! and the sweep meets no crossing; the triangles are then counted against Euler's
//! formula, their area against the polygon's, and their boundary against the rings (a
//! ring's point on another's edge passes neither count nor area). Indices are the caller's
//! point indices; triangles come out counter-clockwise.

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const signed_area = @import("../math/area.zig");
const canonical = @import("../geometry/canonical.zig");
const diagnostics = @import("../diagnostics.zig");
const work = @import("../work.zig");
const treap = @import("../spatial/treap.zig");
const Vec2 = vec.Vec2;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

const NONE: u32 = std.math.maxInt(u32);
/// Points a polygon may have: its rings' half-edges, two per point, and its diagonals',
/// fewer than two per point, are indexed by a u32.
const MAX_POINTS: usize = 1 << 29;
/// A triangle's side `i` runs from its vertex `i` to its vertex `i + 1`.
const SIDES = 3;
/// The most points whose crossing check asks every pair of edges rather than sweeping
/// (`crossingPair`): both find a pair exactly when one meets (the triangulator's tests
/// compare them), and under this many the scan costs less than the sweeps' sorting and
/// trees (most of a boolean's faces are a few edges; the sweeps alone made the bench's
/// prisms 5% slower, 2026-12-07).
const SCAN_MOST: usize = 32;
/// How far from a point, in D27's bands at the rings' coordinates, the crossing check looks
/// for an edge it may touch (`expectNoCrossing`): a point within one band of an edge's
/// inside lies within √2 bands of it along either axis, or of an end of it.
const TOUCH_REACH: f64 = 2;
/// A step `splitSlits` never takes for a slit: a seam's, which a face runs both ways at
/// its two sides, apart in the face's parameters.
pub const NOT_A_SLIT: u32 = std.math.maxInt(u32);

/// A polygon with holes as closed rings of points.
pub const Polygon = struct {
    points: []const Vec2,
    /// Ring `i` is `points[starts[i]..starts[i + 1]]`, its last point joined to its first,
    /// the region on its left: the outer ring counter-clockwise, holes clockwise. Every
    /// point is in one ring; `starts` has the ring count plus one entries, the last the
    /// point count.
    starts: []const u32,

    pub fn rings(self: Polygon) usize {
        return self.starts.len - 1;
    }

    pub fn ring(self: Polygon, i: usize) []const Vec2 {
        return self.points[self.starts[i]..self.starts[i + 1]];
    }
};

/// A loop's rings with its slits taken out, appended to `order` as indices into `ids` (its
/// points' vertices, in the loop's order), each ring's start in `order` to `starts`. A step
/// the loop runs both ways, from `a` to `b` and elsewhere from `b` to `a` (along one edge,
/// where `steps` gives the edge each point's step runs along), has the face on both sides
/// and bounds no region of it: a spur out to a point where another solid touches the face
/// along a line, a slit along a line through it, a bridge from the outer loop to a hole.
/// The loop is split at such a pair into the two rings either side of it, the one through
/// the loop's continuation first, until no pair is left; a spur's tip is left out, its side
/// empty. A ring of fewer than three points the split leaves (a lens of two chords from two
/// edges, which the tessellator refines) is the caller's to leave out or act on. OCCT leaves such an edge out of the face's boundary
/// (`TopAbs_INTERNAL`), as the boolean already does where it pairs a slit's two uses as one
/// edge (`pipeline.pairTouching`) and classifies a fragment by its seams (`classify`). A
/// step from a vertex to itself (a pole's) and a step `NOT_A_SLIT` (a seam's) never pair.
/// A face whose loop ran from its outer boundary along a line to a hole's corner and back
/// was refused as not simple by the triangulator, which a bridge's two passages along one
/// segment leave no wedge to reweave (find cp, 2026-11-22).
pub fn splitSlits(allocator: std.mem.Allocator, ids: []const u32, steps: ?[]const u32, order: *std.ArrayList(u32), starts: *std.ArrayList(u32)) Error!void {
    var rings: std.ArrayList(std.ArrayList(u32)) = .empty;
    defer {
        for (rings.items) |*ring| ring.deinit(allocator);
        rings.deinit(allocator);
    }
    try rings.append(allocator, .empty);
    try rings.items[0].ensureTotalCapacity(allocator, ids.len);
    for (0..ids.len) |i| rings.items[0].appendAssumeCapacity(@intCast(i));
    var seen: std.AutoHashMapUnmanaged(Step, u32) = .empty;
    defer seen.deinit(allocator);
    var w: usize = 0;
    while (w < rings.items.len) {
        const ring = rings.items[w].items;
        const n = ring.len;
        if (try slitIn(allocator, ids, steps, ring, &seen)) |pair| {
            // Without the steps `k` (from `a` to `b`) and `j` (back): from `a` round to `a`,
            // and from `b` round to `b`
            var through = try cyclicRun(allocator, ring, (pair[1] + 1) % n, pair[0]);
            errdefer through.deinit(allocator);
            var beyond = try cyclicRun(allocator, ring, (pair[0] + 1) % n, pair[1]);
            errdefer beyond.deinit(allocator);
            try rings.insert(allocator, w + 1, beyond);
            rings.items[w].deinit(allocator);
            rings.items[w] = through;
            continue;
        }
        if (n > 0) {
            try starts.append(allocator, @intCast(order.items.len));
            try order.appendSlice(allocator, ring);
        }
        w += 1;
    }
}

/// A step of a loop: its two vertices and the edge it runs along (0 where none is given).
const Step = struct { from: u32, to: u32, along: u32 };

/// The first step `k` of `ring` (positions into `ids`) whose way back, step `j`, the ring
/// also runs, as `.{ k, j }`; null when there is none.
fn slitIn(allocator: std.mem.Allocator, ids: []const u32, steps: ?[]const u32, ring: []const u32, seen: *std.AutoHashMapUnmanaged(Step, u32)) Error!?[2]usize {
    const n = ring.len;
    if (n < 2) return null;
    seen.clearRetainingCapacity();
    try seen.ensureTotalCapacity(allocator, @intCast(n));
    for (0..n) |k| {
        const step = stepOf(ids, steps, ring, k) orelse continue;
        seen.putAssumeCapacity(step, @intCast(k));
    }
    for (0..n) |k| {
        const step = stepOf(ids, steps, ring, k) orelse continue;
        const j = seen.get(.{ .from = step.to, .to = step.from, .along = step.along }) orelse continue;
        return .{ k, j };
    }
    return null;
}

/// Step `k` of `ring`, or null when it can never be a slit's.
fn stepOf(ids: []const u32, steps: ?[]const u32, ring: []const u32, k: usize) ?Step {
    const from = ids[ring[k]];
    const to = ids[ring[(k + 1) % ring.len]];
    if (from == to) return null;
    const along = if (steps) |s| s[ring[k]] else 0;
    if (along == NOT_A_SLIT) return null;
    return .{ .from = from, .to = to, .along = along };
}

/// `ring`'s positions from `from` up to `to`, not including it, round the end.
fn cyclicRun(allocator: std.mem.Allocator, ring: []const u32, from: usize, to: usize) Error!std.ArrayList(u32) {
    const n = ring.len;
    var run: std.ArrayList(u32) = .empty;
    errdefer run.deinit(allocator);
    try run.ensureTotalCapacity(allocator, (to + n - from) % n);
    var k = from;
    while (k != to) : (k = (k + 1) % n) run.appendAssumeCapacity(ring[k]);
    return run;
}

/// The triangles of `polygon`, counter-clockwise, as indices into its points; owned by
/// `allocator`. The rings must not cross; a polygon whose rings do, a ring of fewer than
/// three points, or one that repeats a point in a row is `error.InvalidInput` with a
/// finding that says which.
pub fn triangulate(allocator: std.mem.Allocator, polygon: Polygon, diag: *Diagnostics) Error![][3]u32 {
    try validate(polygon, diag);
    try expectNoCrossing(allocator, polygon, diag);
    var woven = try reweave(allocator, polygon, diag);
    defer woven.deinit(allocator);
    const rings: Polygon = .{ .points = woven.points, .starts = woven.starts };
    var partition = try Partition.init(allocator, rings);
    defer partition.deinit(allocator);
    try partition.run(diag);
    try attachDiagonals(allocator, rings, partition.diagonals.items);
    var graph = try Graph.init(allocator, rings, partition.diagonals.items, false);
    defer graph.deinit(allocator);
    var triangles: std.ArrayList([3]u32) = .empty;
    errdefer triangles.deinit(allocator);
    const skipped = try graph.triangulatePieces(allocator, &triangles, diag);
    // A simple polygon of n points and h holes has n + 2h − 2 triangles (BKOS Thm 3.9);
    // one that passes a point twice fewer or more by two a time, so its check is the
    // area's, which every polygon gets: rings that cross leave it uncovered or covered
    // twice
    if (woven.simple) {
        const expected = polygon.points.len + 2 * (polygon.rings() - 1) - 2;
        if (triangles.items.len + skipped != expected) return notSimpleCount(diag, triangles.items.len + skipped, expected);
    }
    const covered = trianglesArea(rings.points, triangles.items);
    // The rings' area, each ring summed about its first point; the triangles' may differ
    // from it by the two sums' rounding (D27's at the products' size), not a share of it:
    // a strip 1e5 long and 0.01 wide, turned 0.3, summed products of 1e9 to an area of
    // 1000, rounded by 1.5e-6, which a slack of 1e-9 of the area refused as not simple (the
    // audit of 2026-11-22, kind 6, item 8). Both are summed so that this holds for any number
    // of triangles and points (`signed_area.Sum`, find oc)
    const area = signed_area.ofRings(polygon.points, polygon.starts);
    const rounding = canonical.roundingAt(covered.size + area.size);
    if (@abs(covered.value - area.value) > rounding) return notSimple(diag, covered.value, area.value);
    try expectRingSides(allocator, rings, triangles.items, diag);
    try delaunay(allocator, rings, triangles.items);
    for (triangles.items) |*t| for (t) |*corner| {
        corner.* = woven.source[corner.*];
    };
    return triangles.toOwnedSlice(allocator);
}

/// Each diagonal's ends moved to the passage through their point whose wedge of the
/// region faces the diagonal. The sweep tells two passages through one point apart only
/// by their order, so a diagonal may reach the passage whose wedge lies on the other
/// side; the graph needs the one the diagonal runs into, or its cycles cross over.
fn attachDiagonals(allocator: std.mem.Allocator, rings: Polygon, diagonals: [][2]u32) Error!void {
    const n = rings.points.len;
    // The next passage through the same point, a chain per point; NONE at the end
    const next_same = try allocator.alloc(u32, n);
    defer allocator.free(next_same);
    @memset(next_same, NONE);
    const next = try allocator.alloc(u32, n);
    defer allocator.free(next);
    const prev = try allocator.alloc(u32, n);
    defer allocator.free(prev);
    var first_at: std.AutoHashMapUnmanaged([2]u64, u32) = .empty;
    defer first_at.deinit(allocator);
    try first_at.ensureTotalCapacity(allocator, @intCast(n));
    var any_shared = false;
    for (0..rings.rings()) |r| {
        const first = rings.starts[r];
        const last = rings.starts[r + 1] - 1;
        for (first..last + 1) |i| {
            next[i] = if (i == last) first else @intCast(i + 1);
            prev[i] = if (i == first) last else @intCast(i - 1);
            const p = rings.points[i];
            const key: [2]u64 = .{ @bitCast(p[0] + 0.0), @bitCast(p[1] + 0.0) };
            const entry = first_at.getOrPutAssumeCapacity(key);
            if (entry.found_existing) {
                next_same[i] = next_same[entry.value_ptr.*];
                next_same[entry.value_ptr.*] = @intCast(i);
                any_shared = true;
            } else entry.value_ptr.* = @intCast(i);
        }
    }
    if (!any_shared) return;
    for (diagonals) |*d| {
        for (0..2) |end| {
            const v = d[end];
            const other = rings.points[d[1 - end]];
            const p = rings.points[v];
            const key: [2]u64 = .{ @bitCast(p[0] + 0.0), @bitCast(p[1] + 0.0) };
            var candidate = first_at.get(key).?;
            while (candidate != NONE) : (candidate = next_same[candidate]) {
                if (wedgeHolds(rings.points, prev[candidate], candidate, next[candidate], other)) {
                    d[end] = candidate;
                    break;
                }
            }
        }
    }
}

/// Whether the direction from `v` to `target` lies in the region's wedge at `v`, which
/// opens from the edge to `w` counter-clockwise round to the edge from `u`.
fn wedgeHolds(points: []const Vec2, u: u32, v: u32, w: u32, target: Vec2) bool {
    const o = vec.sub2(points[w], points[v]);
    const i = vec.sub2(points[u], points[v]);
    const d = vec.sub2(target, points[v]);
    const span = vec.cross2(o, i);
    if (span > 0) return vec.cross2(o, d) > 0 and vec.cross2(d, i) > 0;
    if (span < 0) return !(vec.cross2(i, d) > 0 and vec.cross2(d, o) > 0);
    // A straight passage: the region is on its left
    return vec.cross2(o, d) > 0;
}

/// The rings rewoven at the points they pass more than once: the points in the order
/// the new rings visit them, each with the index of the caller's point it is.
const Woven = struct {
    points: []Vec2,
    starts: []u32,
    source: []u32,
    /// Whether no two points were at one place: the rings are the caller's.
    simple: bool,

    fn deinit(self: *Woven, allocator: std.mem.Allocator) void {
        allocator.free(self.points);
        allocator.free(self.starts);
        allocator.free(self.source);
        self.* = undefined;
    }
};

/// The rings rewoven by the tightest turn at every point the polygon passes more than
/// once: the graph of the rings' edges with coincident points one vertex, each arriving
/// edge continued into the first leaving one clockwise, which pairs the edges at the
/// point into the wedges of the region there (a pinched face into its lobes, a hole
/// touching the outer loop into one ring through the point twice). A simple polygon
/// comes back as it is.
fn reweave(allocator: std.mem.Allocator, polygon: Polygon, diag: *Diagnostics) Error!Woven {
    var graph = try Graph.init(allocator, polygon, &.{}, true);
    defer graph.deinit(allocator);
    const n = polygon.points.len;
    const points = try allocator.alloc(Vec2, n);
    errdefer allocator.free(points);
    const source = try allocator.alloc(u32, n);
    errdefer allocator.free(source);
    var starts: std.ArrayList(u32) = .empty;
    errdefer starts.deinit(allocator);
    const visited = try allocator.alloc(bool, graph.origin.len);
    defer allocator.free(visited);
    @memset(visited, false);
    var filled: usize = 0;
    for (0..graph.origin.len) |h| {
        if (visited[h] or graph.outside[h]) continue;
        try starts.append(allocator, @intCast(filled));
        var at: u32 = @intCast(h);
        while (!visited[at]) {
            visited[at] = true;
            if (filled == n) return notSimpleCount(diag, h, 0);
            const o = graph.origin[at];
            points[filled] = polygon.points[o];
            source[filled] = o;
            filled += 1;
            at = graph.next[at];
        }
        if (at != h) return notSimpleCount(diag, h, 0);
        if (filled - starts.items[starts.items.len - 1] < 3) return notSimpleCount(diag, h, 0);
    }
    if (filled != n) return notSimpleCount(diag, filled, n);
    try starts.append(allocator, @intCast(filled));
    return .{ .points = points, .starts = try starts.toOwnedSlice(allocator), .source = source, .simple = graph.welded == n };
}

/// An area summed from terms, and the size of the products the terms were made of: what
/// the sum's rounding is in proportion to (`math/area.zig`).
const Area = signed_area.Area;

/// Every ring edge a side of one triangle, run the ring's way (the region on its left),
/// and of none run the other way: the triangles' boundary is the rings, the check the
/// count and the area cannot make. A ring's point on
/// another ring's edge, which the rings cannot pass twice (no passage through a point is
/// there to reweave), gave triangles across the edge, outside the region as much as they
/// left of it uncovered; their count and their signed area were the polygon's (the fuzzer,
/// 2026-11-16: a face's notch reaching an arc's chord, the mesh 3.66 short of the face).
/// Flat triangles, left out, never have a ring edge for a side: the ring repeats no point
/// in a row.
fn expectRingSides(allocator: std.mem.Allocator, rings: Polygon, triangles: []const [3]u32, diag: *Diagnostics) Error!void {
    var uses: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    defer uses.deinit(allocator);
    try uses.ensureTotalCapacity(allocator, @intCast(rings.points.len));
    for (0..rings.rings()) |r| {
        const first = rings.starts[r];
        const last = rings.starts[r + 1] - 1;
        for (first..last + 1) |i| uses.putAssumeCapacity(directedKey(@intCast(i), if (i == last) first else @intCast(i + 1)), 0);
    }
    for (triangles) |t| for (0..SIDES) |i| {
        const a = t[i];
        const b = t[(i + 1) % SIDES];
        if (uses.getPtr(directedKey(a, b))) |count| count.* += 1;
        if (uses.contains(directedKey(b, a))) return notSimpleCount(diag, a, b);
    };
    var it = uses.iterator();
    while (it.next()) |entry| if (entry.value_ptr.* != 1) return notSimpleCount(diag, entry.value_ptr.*, 1);
}

fn directedKey(a: u32, b: u32) u64 {
    return (@as(u64, a) << 32) | b;
}

/// The signed area of the triangles, and the size of the products their turns are made
/// of: a turn is the difference of two products about its third corner, rounded in
/// proportion to them, not to itself (a sliver's turn is far less than its products: a
/// face's one triangle 0.66 long and 4.4e-4 wide turned 2.9e-4 from products of 0.39,
/// and was refused as not simple by 1.3e-17, the bound taken of the turn 8.3e-18; find dq).
fn trianglesArea(points: []const Vec2, triangles: []const [3]u32) Area {
    var sum: signed_area.Sum = .{};
    for (triangles) |t| {
        const a = points[t[0]];
        const b = points[t[1]];
        const c = points[t[2]];
        sum.add(predicates.orient2d(a, b, c), @abs((a[0] - c[0]) * (b[1] - c[1])) + @abs((a[1] - c[1]) * (b[0] - c[0])));
    }
    return sum.area();
}

/// No two edges of the rings cross: one passes from one side of the other to the other
/// side, at a point inside both (every turn exact). The count, the area and the rings'
/// sides cannot see every crossing: rings that cross so that the region between them is
/// wound twice are covered twice by a sweep that runs through them, and the triangles'
/// count and signed area are the polygon's (a face's chords where two arcs leave a vertex
/// 7° apart, curving the same way: the flatter arc's one chord crossed the other's
/// polyline 0.2 from the vertex, and the cap's mesh was left with a side used once and
/// overlapping triangles; the 2D chain fuzzer's extrusion, bw). A crossing refused, the
/// tessellator refines the face's arcs (`tessellate`). Touching (a ring through a point
/// twice, a hole touching the outer loop, a slit's two passages along one segment) is no
/// crossing. A point of the rings inside an edge it is not an end of, within rounding of
/// it (D27's band at the rings' coordinates, `insideTo`), is refused alike: a point
/// exactly on the edge `expectRingSides` refuses, but a few ulps to the region's side of
/// it the polygon is simple to the exact turns and is meshed with a triangle across the
/// touch, its area to rounding and none in 3D (a crescent between two nested arcs 0.05
/// thick, the outer arc's one chord passing through the inner arc's top to 2.5e-17; the
/// 2D chain fuzzer's find cw, 2026-11-22); refused, the arcs are refined and the chords
/// part. Two edges of one point (a ring's turn, `tessellate.foldsBack`'s when it folds
/// back) are not compared so; a turn folding back onto itself exactly, the two edges
/// along one line the same way from the point, is refused before any pair
/// (`Rings.foldsBack`, find kb). Every pair of edges is asked so, by a scan over all the
/// pairs for a few points (`SCAN_MOST`), else in time `n log n` (a star's or a gear's long edges, which a grid of their
/// boxes bucketed in every cell they covered, made the work past quadratic): crossings by
/// Shamos and Hoey's sweep (BKOS §2.1; the topmost crossing's two edges are neighbours in
/// the status just above it, or a point between them touches one), with the exact turns;
/// and touches, a point within the band of an edge, by the edges near each point: in the
/// sweep's status at the point's height those within the reach of it across (an edge
/// steeper than a diagonal lies there), in a second sweep a quarter turned those flatter,
/// and the edges ending near it, by the points sorted (`Rings`).
fn expectNoCrossing(allocator: std.mem.Allocator, polygon: Polygon, diag: *Diagnostics) Error!void {
    const pair = try crossingPair(allocator, polygon, polygon.points.len > SCAN_MOST) orelse return;
    return notSimpleCount(diag, pair[0], pair[1]);
}

/// A pair of the rings' edges, the lesser first, that cross or touch (`Rings.meet`), or
/// null when none do: by the sweeps (`sweep`), or by asking every pair, which the check
/// takes for a few points and the tests hold the sweeps to.
pub fn crossingPair(allocator: std.mem.Allocator, polygon: Polygon, sweep: bool) Error!?[2]u32 {
    const points = polygon.points;
    const n = points.len;
    var size: f64 = 0;
    for (points) |p| size = @max(size, @abs(p[0]), @abs(p[1]));
    // The rounding a point inside an edge is taken to touch it within
    const band = canonical.Comparison.distance(0, 0, size).band;
    const next = try allocator.alloc(u32, n);
    defer allocator.free(next);
    const prev = try allocator.alloc(u32, n);
    defer allocator.free(prev);
    for (0..polygon.rings()) |r| {
        const first = polygon.starts[r];
        const last = polygon.starts[r + 1] - 1;
        for (first..last + 1) |i| {
            next[i] = if (i == last) first else @intCast(i + 1);
            prev[i] = if (i == first) last else @intCast(i - 1);
        }
    }
    const rings: Rings = .{ .points = points, .next = next, .prev = prev, .band = band, .reach = TOUCH_REACH * band };
    // A turn folding back runs two passages along one segment, which no pair below asks
    for (0..n) |v| if (rings.foldsBack(@intCast(v))) return .{ @min(prev[v], @as(u32, @intCast(v))), @max(prev[v], @as(u32, @intCast(v))) };
    if (!sweep) {
        for (0..n) |i| for (i + 1..n) |j| {
            work.add(.mesh_steps, 1);
            if (rings.meet(@intCast(i), @intCast(j))) return .{ @intCast(i), @intCast(j) };
        };
        return null;
    }
    if (try rings.sweep(allocator, points, true)) |pair| return pair;
    // The second sweep a quarter turned, (x, y) to (−y, x): exact, and the turns' signs kept
    const turned = try allocator.alloc(Vec2, n);
    defer allocator.free(turned);
    for (points, turned) |p, *t| t.* = .{ -p[1], p[0] };
    if (try rings.sweep(allocator, turned, false)) |pair| return pair;
    return rings.nearEnds(allocator);
}

/// The rings as `expectNoCrossing` asks them: edge `i` runs from point `i` to `next[i]`.
const Rings = struct {
    points: []const Vec2,
    next: []const u32,
    prev: []const u32,
    band: f64,
    /// How far from a point an edge it may touch is looked for (`TOUCH_REACH` bands).
    reach: f64,

    /// Whether edges `i` and `j` cross, or an end of one is inside the other to the band
    /// (unless they are a turn of a ring): what one scan over every pair asked of each.
    fn meet(self: Rings, i: u32, j: u32) bool {
        const a = self.points[i];
        const b = self.points[self.next[i]];
        const c = self.points[j];
        const d = self.points[self.next[j]];
        if (cross(a, b, c, d)) return true;
        // Two edges of one point, a turn of the ring, are not a touch
        if (self.next[i] == j or self.next[j] == i) return false;
        return insideTo(c, a, b, self.band) or insideTo(d, a, b, self.band) or insideTo(a, c, d, self.band) or insideTo(b, c, d, self.band);
    }

    /// Whether the ring turns back on itself at point `v`, exactly: its two edges there run
    /// from it along one line the same way, so the shorter lies along the longer, two
    /// passages along one segment, which leave no wedge to reweave (as a bridge's do, find
    /// cp). `meet` asks no turn: its far ends are apart, or one is inside the other edge
    /// only to the band of its end, which `insideTo` reads as the ring passing through one
    /// point twice, a point `reweave` never sees twice. Unasked, the sweep partitioned such
    /// a fold by where the ring was stored: refused (34 triangles for 15) with the ring
    /// stored from the fold's tip, made from any other point (find kb, a union's face along
    /// a step 3e-5 high across it, the step's two edges one line in the face's plane, the
    /// far end of one 3e-14 inside the other; the overlap rules' reading of the face, and
    /// so the union, refused in place and made mirrored). Exact turns and signs: the same
    /// whatever the ring's first point, its sense, a quarter turn or a mirror.
    fn foldsBack(self: Rings, v: u32) bool {
        const tip = self.points[v];
        const before = self.points[self.prev[v]];
        const after = self.points[self.next[v]];
        if (predicates.orient2d(before, tip, after) != 0) return false;
        // On one line through the tip, neither at it (no point twice in a row): the same
        // way from it when each coordinate's difference has the same sign
        const u = vec.sub2(before, tip);
        const w = vec.sub2(after, tip);
        return std.math.sign(u[0]) == std.math.sign(w[0]) and std.math.sign(u[1]) == std.math.sign(w[1]);
    }

    /// The pair of edges, the lesser first, by which point `v` touches edge `s`: an edge of
    /// `v` that `meet` asks against `s` and `v` inside `s` to the band; null when none.
    fn touch(self: Rings, v: u32, s: u32) ?[2]u32 {
        if (!insideTo(self.points[v], self.points[s], self.points[self.next[s]], self.band)) return null;
        for ([2]u32{ self.prev[v], v }) |e| {
            if (e == s or self.next[e] == s or self.next[s] == e) continue;
            return .{ @min(e, s), @max(e, s) };
        }
        return null;
    }

    /// The sweep down `view` (the points, or the points turned), the edges it crosses in a
    /// status west to east: with `crossings`, each edge against its neighbours as it joins
    /// the status and the two it parts as it leaves (Shamos–Hoey); and each point against
    /// the status edges within the reach of it across. The first pair found that `meet`
    /// holds for, the lesser first, or null.
    fn sweep(self: Rings, allocator: std.mem.Allocator, view: []const Vec2, crossings: bool) Error!?[2]u32 {
        const n = view.len;
        const order = try allocator.alloc(u32, n);
        defer allocator.free(order);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, order, view, lessAbove);
        var status = try treap.Treap(treap.Plain).init(allocator, n, .{});
        defer status.deinit(allocator);
        const s: Status = .{ .rings = self, .view = view, .status = &status };
        var i: usize = 0;
        while (i < n) {
            var j = i + 1;
            while (j < n and samePlace(view[order[j]], view[order[i]])) j += 1;
            const group = order[i..j];
            work.add(.mesh_steps, group.len);
            // The edges ending here leave, their neighbours meeting
            for (group) |v| for ([2]u32{ self.prev[v], v }) |e| {
                if (s.lower(e) != v or !status.inside[e]) continue;
                const west = status.prev(e);
                const east = status.next(e);
                status.remove(e);
                if (crossings and west != treap.NONE and east != treap.NONE and self.meet(west, east)) return .{ @min(west, east), @max(west, east) };
            };
            // Each point against the edges passing within the reach of it across
            for (group) |v| if (try s.window(v)) |pair| return pair;
            // The edges starting here join, each against its neighbours
            for (group) |v| for ([2]u32{ self.prev[v], v }) |e| {
                if (s.upper(e) != v or status.inside[e]) continue;
                s.insert(e);
                if (!crossings) continue;
                for ([2]u32{ status.prev(e), status.next(e) }) |other| {
                    if (other != treap.NONE and self.meet(e, other)) return .{ @min(e, other), @max(e, other) };
                }
            };
            i = j;
        }
        return null;
    }

    /// Each point against the two edges ending at each point within the reach of it along
    /// both axes, the points sorted by x then y and each run of one x searched by y: a
    /// point that touches an edge but lies, in both sweeps, past the height of the edge's
    /// end lies within √2 bands of that end.
    fn nearEnds(self: Rings, allocator: std.mem.Allocator) Error!?[2]u32 {
        const n = self.points.len;
        const by_x = try allocator.alloc(u32, n);
        defer allocator.free(by_x);
        for (by_x, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, by_x, self.points, lessXY);
        for (0..n) |q_index| {
            const q = self.points[q_index];
            var at = self.lowerBound(by_x, 0, n, .{ q[0] - self.reach, -std.math.inf(f64) });
            while (at < n and self.points[by_x[at]][0] <= q[0] + self.reach) {
                // The run of this x, from the first at or above the reach below `q`
                const x = self.points[by_x[at]][0];
                var end = at;
                while (end < n and self.points[by_x[end]][0] == x) end += 1;
                var k = self.lowerBound(by_x, at, end, .{ x, q[1] - self.reach });
                while (k < end and self.points[by_x[k]][1] <= q[1] + self.reach) : (k += 1) {
                    work.add(.mesh_steps, 1);
                    const p = by_x[k];
                    for ([2]u32{ self.prev[@intCast(q_index)], @intCast(q_index) }) |edge| {
                        if (self.touch(p, edge)) |pair| return pair;
                    }
                }
                at = end;
            }
        }
        return null;
    }

    /// The first index in `by_x[from..to]` whose point is not before `p` by x then y.
    fn lowerBound(self: Rings, by_x: []const u32, from: usize, to: usize, p: Vec2) usize {
        var lo = from;
        var hi = to;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            work.add(.mesh_steps, 1);
            if (lessXYPoint(self.points[by_x[mid]], p)) lo = mid + 1 else hi = mid;
        }
        return lo;
    }
};

/// A sweep's status (`Rings.sweep`): the edges it crosses, west to east, by the turns of
/// the points as the sweep sees them (`view`).
const Status = struct {
    rings: Rings,
    view: []const Vec2,
    status: *treap.Treap(treap.Plain),

    /// An edge's end the sweep meets first, and the other.
    fn upper(self: Status, e: u32) u32 {
        const other = self.rings.next[e];
        return if (lessAbove(self.view, e, other)) e else other;
    }

    fn lower(self: Status, e: u32) u32 {
        return if (self.upper(e) == e) self.rings.next[e] else e;
    }

    /// The turn of point `p` from status edge `e` going down: positive east of it.
    fn turn(self: Status, e: u32, p: Vec2) f64 {
        return predicates.orient2d(self.view[self.upper(e)], self.view[self.lower(e)], p);
    }

    /// Edge `e` joins at its upper end, after every edge that end is east of; at an edge
    /// through the end, east of it when it turns counter-clockwise from it going down (as
    /// `Partition.rightOf` orders them).
    fn insert(self: Status, e: u32) void {
        self.status.insert(e, Joining{ .s = self, .e = e }, Joining.east);
    }

    const Joining = struct {
        s: Status,
        e: u32,

        fn east(self: Joining, node: u32) bool {
            work.add(.mesh_steps, 1);
            const from = self.s.view[self.s.upper(self.e)];
            const t = self.s.turn(node, from);
            if (t != 0) return t > 0;
            const along = vec.sub2(self.s.view[self.s.lower(node)], self.s.view[self.s.upper(node)]);
            return vec.cross2(along, vec.sub2(self.s.view[self.s.lower(self.e)], from)) > 0;
        }
    };

    /// Point `v` against the status edges crossing its height within the reach of it: from
    /// the first the point the reach west of `v` is not east of, while the point the reach
    /// east of it is not west.
    fn window(self: Status, v: u32) Error!?[2]u32 {
        const p = self.view[v];
        const west: Vec2 = .{ p[0] - self.rings.reach, p[1] };
        const east: Vec2 = .{ p[0] + self.rings.reach, p[1] };
        var at = self.status.root;
        var first = treap.NONE;
        while (at != treap.NONE) {
            work.add(.mesh_steps, 1);
            if (self.turn(at, west) > 0) {
                at = self.status.right[at];
            } else {
                first = at;
                at = self.status.left[at];
            }
        }
        var s = first;
        while (s != treap.NONE and self.turn(s, east) >= 0) : (s = self.status.next(s)) {
            work.add(.mesh_steps, 1);
            if (self.rings.touch(v, s)) |pair| return pair;
        }
        return null;
    }
};

/// Whether segments `a b` and `c d` cross: each one's ends strictly either side of the
/// other's line.
fn cross(a: Vec2, b: Vec2, c: Vec2, d: Vec2) bool {
    const c_side = predicates.orient2d(a, b, c);
    const d_side = predicates.orient2d(a, b, d);
    if (c_side == 0 or d_side == 0 or (c_side > 0) == (d_side > 0)) return false;
    const a_side = predicates.orient2d(c, d, a);
    const b_side = predicates.orient2d(c, d, b);
    return a_side != 0 and b_side != 0 and (a_side > 0) != (b_side > 0);
}

/// Whether `p` lies inside segment `a b` to within `band`: within `band` of its line, and
/// along it more than `band` from either end (a point at an end is a ring through a point
/// twice, or a hole touching the outer loop, no touch).
fn insideTo(p: Vec2, a: Vec2, b: Vec2, band: f64) bool {
    const along = vec.sub2(b, a);
    const length = vec.length2(along);
    if (!(length > 2 * band)) return false;
    const rel = vec.sub2(p, a);
    const at = vec.dot2(rel, along) / length;
    if (!(at > band and at < length - band)) return false;
    return @abs(vec.cross2(along, rel)) / length <= band;
}

fn validate(polygon: Polygon, diag: *Diagnostics) Error!void {
    if (polygon.starts.len < 2 or polygon.starts[0] != 0 or polygon.starts[polygon.starts.len - 1] != polygon.points.len) {
        return diag.fail(error.InvalidInput, .{ .code = .ring_starts, .label = "the polygon's ring starts" });
    }
    if (polygon.points.len > MAX_POINTS) return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "the polygon's points", .measured = @floatFromInt(polygon.points.len), .threshold = @floatFromInt(MAX_POINTS) });
    for (0..polygon.rings()) |r| {
        if (polygon.starts[r + 1] < polygon.starts[r] + 3) return diag.fail(error.InvalidInput, .{ .code = .ring_too_small, .label = "a ring of the polygon", .measured = @floatFromInt(polygon.starts[r + 1] -| polygon.starts[r]), .threshold = 3 });
        const ring = polygon.ring(r);
        for (ring, 0..) |p, i| {
            if (!vec.isFinite2(p)) return diag.fail(error.InvalidInput, .{ .code = .not_finite, .label = "a point of the polygon" });
            const q = ring[(i + 1) % ring.len];
            if (p[0] == q[0] and p[1] == q[1]) return diag.fail(error.InvalidInput, .{ .code = .not_simple, .label = "the polygon", .measured = @floatFromInt(polygon.starts[r] + i) });
        }
    }
}

/// The refusal of a polygon that is not simple, with what was measured against what was
/// expected: counts, or the triangles' area against the polygon's (any size or sign, so
/// floats: an area past 2⁶⁴ / 10⁶, or a negative one, made the refusal itself panic when it
/// was scaled into an integer, a fuzz find of 2026-11-12).
fn notSimple(diag: *Diagnostics, measured: f64, threshold: f64) Error {
    return diag.fail(error.InvalidInput, .{ .code = .not_simple, .label = "the polygon", .measured = measured, .threshold = threshold });
}

fn notSimpleCount(diag: *Diagnostics, measured: usize, threshold: usize) Error {
    return notSimple(diag, @floatFromInt(measured), @floatFromInt(threshold));
}

/// The sweep's order (BKOS p. 50): `a` is above `b` when higher, or as high and further
/// left; so no two distinct points are level, and a horizontal edge runs downward from its
/// left end. Two points at one place are ordered by `lessAbove`.
fn above(a: Vec2, b: Vec2) bool {
    return a[1] > b[1] or (a[1] == b[1] and a[0] < b[0]);
}

/// The sweep's order of two points by index: the perturbation moves point `i` a hair to
/// the right and down per index, so of two points at one place the earlier is above.
fn lessAbove(points: []const Vec2, a: u32, b: u32) bool {
    if (above(points[a], points[b])) return true;
    if (above(points[b], points[a])) return false;
    return a < b;
}

/// The points by x, then y, then index.
fn lessXY(points: []const Vec2, a: u32, b: u32) bool {
    if (lessXYPoint(points[a], points[b])) return true;
    if (lessXYPoint(points[b], points[a])) return false;
    return a < b;
}

fn lessXYPoint(p: Vec2, q: Vec2) bool {
    return p[0] < q[0] or (p[0] == q[0] and p[1] < q[1]);
}

fn samePlace(p: Vec2, q: Vec2) bool {
    return p[0] == q[0] and p[1] == q[1];
}

fn edgeKey(a: u32, b: u32) u64 {
    return (@as(u64, @min(a, b)) << 32) | @max(a, b);
}

/// The monotone partition: a sweep from the top down over the rings' vertices, the
/// edges whose interior is to their right kept in a status ordered left to right, each
/// with its helper, the vertex a diagonal from a split vertex goes to (BKOS §3.2). Edge
/// `i` runs from point `i` to the next point of its ring.
const Partition = struct {
    allocator: std.mem.Allocator,
    points: []const Vec2,
    next: []u32,
    prev: []u32,
    kind: []Kind,
    /// The points, top down.
    order: []u32,
    /// The edges the sweep line crosses, left to right, with the interior to their right:
    /// a balanced tree, each insertion and removal logarithmic in its size.
    status: treap.Treap(treap.Plain),
    helper: []u32,
    diagonals: std.ArrayList([2]u32) = .empty,

    const Kind = enum(u8) { start, end, split, merge, regular };

    fn init(allocator: std.mem.Allocator, polygon: Polygon) Error!Partition {
        const n = polygon.points.len;
        const next = try allocator.alloc(u32, n);
        errdefer allocator.free(next);
        const prev = try allocator.alloc(u32, n);
        errdefer allocator.free(prev);
        for (0..polygon.rings()) |r| {
            const first = polygon.starts[r];
            const last = polygon.starts[r + 1] - 1;
            for (first..last + 1) |i| {
                next[i] = if (i == last) first else @intCast(i + 1);
                prev[i] = if (i == first) last else @intCast(i - 1);
            }
        }
        const kind = try allocator.alloc(Kind, n);
        errdefer allocator.free(kind);
        const order = try allocator.alloc(u32, n);
        errdefer allocator.free(order);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, order, polygon.points, lessAbove);
        const helper = try allocator.alloc(u32, n);
        errdefer allocator.free(helper);
        @memset(helper, NONE);
        var status = try treap.Treap(treap.Plain).init(allocator, n, .{});
        errdefer status.deinit(allocator);
        var self: Partition = .{ .allocator = allocator, .points = polygon.points, .next = next, .prev = prev, .kind = kind, .order = order, .helper = helper, .status = status };
        for (0..n) |i| self.kind[i] = self.classify(@intCast(i));
        return self;
    }

    fn deinit(self: *Partition, allocator: std.mem.Allocator) void {
        allocator.free(self.next);
        allocator.free(self.prev);
        allocator.free(self.kind);
        allocator.free(self.order);
        allocator.free(self.helper);
        self.status.deinit(allocator);
        self.diagonals.deinit(allocator);
        self.* = undefined;
    }

    /// A vertex by its neighbours (BKOS p. 50): a start or an end when both are below or
    /// above it and the corner is convex, a split or a merge when it is reflex, regular
    /// when the chain passes through.
    fn classify(self: *const Partition, v: u32) Kind {
        const u = self.prev[v];
        const w = self.next[v];
        const convex = predicates.orient2d(self.points[u], self.points[v], self.points[w]) > 0;
        if (lessAbove(self.points, v, u) and lessAbove(self.points, v, w)) return if (convex) .start else .split;
        if (lessAbove(self.points, u, v) and lessAbove(self.points, w, v)) return if (convex) .end else .merge;
        return .regular;
    }

    /// The sweep. The vertices at one point (the passages of a weakly simple polygon
    /// through it) are one event: every edge ending there leaves the status before any
    /// edge starting there joins it, so a vertex meets no edge it is the lower end of, and
    /// the edges starting at a point are ordered by their directions.
    fn run(self: *Partition, diag: *Diagnostics) Error!void {
        var i: usize = 0;
        while (i < self.order.len) {
            var j = i + 1;
            while (j < self.order.len and samePlace(self.points[self.order[j]], self.points[self.order[i]])) j += 1;
            const group = self.order[i..j];
            work.add(.mesh_steps, group.len);
            for (group) |v| {
                const u = self.prev[v];
                switch (self.kind[v]) {
                    .end, .merge => {
                        try self.fixUp(u, v);
                        try self.remove(u, diag);
                    },
                    .regular => if (lessAbove(self.points, u, v)) {
                        try self.fixUp(u, v);
                        try self.remove(u, diag);
                    },
                    .start, .split => {},
                }
            }
            for (group) |v| {
                const u = self.prev[v];
                const w = self.next[v];
                switch (self.kind[v]) {
                    .start => try self.insert(v),
                    .end => {},
                    .split => {
                        // The wedge opens downward between the two edges; the one further
                        // west stands for the vertex
                        const to_u = vec.sub2(self.points[u], self.points[v]);
                        const to_w = vec.sub2(self.points[w], self.points[v]);
                        const west = if (vec.cross2(to_u, to_w) > 0) to_u else to_w;
                        const j_edge = try self.leftOf(v, west, diag);
                        try self.diagonal(v, self.helper[j_edge]);
                        self.helper[j_edge] = v;
                        try self.insert(v);
                    },
                    .merge => {
                        const j_edge = try self.leftOf(v, .{ 0, -1 }, diag);
                        try self.fixUp(j_edge, v);
                        self.helper[j_edge] = v;
                    },
                    .regular => if (lessAbove(self.points, u, v)) {
                        try self.insert(v);
                    } else {
                        // The chain passes upward: the edge from the vertex down to `u`
                        // stands for it
                        const j_edge = try self.leftOf(v, vec.sub2(self.points[u], self.points[v]), diag);
                        try self.fixUp(j_edge, v);
                        self.helper[j_edge] = v;
                    },
                }
            }
            i = j;
        }
    }

    /// A merge vertex left as an edge's helper gets its diagonal from the vertex that
    /// replaces it.
    fn fixUp(self: *Partition, e: u32, v: u32) Error!void {
        const h = self.helper[e];
        if (h != NONE and self.kind[h] == .merge) try self.diagonal(v, h);
    }

    /// A diagonal; one between two passages through one point is no diagonal, the
    /// passages being wedges of the region that meet there already.
    fn diagonal(self: *Partition, a: u32, b: u32) Error!void {
        if (samePlace(self.points[a], self.points[b])) return;
        try self.diagonals.append(self.allocator, .{ a, b });
    }

    /// Whether vertex `v` is east of status edge `e`, which runs downward from vertex
    /// `e`. A vertex at the edge's upper end (another passage of the polygon through the
    /// point, or the vertex's own edge about to join) is east of it when the direction
    /// standing for the vertex, `down`, turns counter-clockwise from the edge's: of two
    /// edges running down from one point the counter-clockwise one lies east.
    fn rightOf(self: *const Partition, e: u32, v: u32, down: Vec2) bool {
        const upper = self.points[e];
        const lower = self.points[self.next[e]];
        const turn = predicates.orient2d(upper, lower, self.points[v]);
        if (turn != 0) return turn > 0;
        return vec.cross2(vec.sub2(lower, upper), down) > 0;
    }

    /// Whether vertex `v` (`down` standing for it) is east of status edge `e`, counted.
    const Probe = struct {
        partition: *const Partition,
        v: u32,
        down: Vec2,

        fn east(self: Probe, e: u32) bool {
            work.add(.mesh_steps, 1);
            return self.partition.rightOf(e, self.v, self.down);
        }
    };

    /// Edge `e` leaves its upper vertex `e` downward: it joins the status at that vertex,
    /// after every edge it is east of.
    fn insert(self: *Partition, e: u32) Error!void {
        self.helper[e] = e;
        self.status.insert(e, Probe{ .partition = self, .v = e, .down = vec.sub2(self.points[self.next[e]], self.points[e]) }, Probe.east);
    }

    /// Edge `e` ends at its lower vertex: it leaves the status there.
    fn remove(self: *Partition, e: u32, diag: *Diagnostics) Error!void {
        if (!self.status.inside[e]) return notSimpleCount(diag, e, 0);
        self.status.remove(e);
    }

    /// The status edge directly west of vertex `v`, `down` the direction standing for the
    /// vertex among edges starting at its point: the last edge it is east of.
    fn leftOf(self: *const Partition, v: u32, down: Vec2, diag: *Diagnostics) Error!u32 {
        const probe: Probe = .{ .partition = self, .v = v, .down = down };
        var at = self.status.root;
        var west = treap.NONE;
        while (at != treap.NONE) {
            if (probe.east(at)) {
                west = at;
                at = self.status.right[at];
            } else {
                at = self.status.left[at];
            }
        }
        if (west == treap.NONE) return notSimpleCount(diag, v, 0);
        return west;
    }
};

/// The rings and the diagonals as a half-edge graph (the DCEL, BKOS §2.2) whose bounded
/// faces are the monotone pieces: half-edge `2k` and `2k + 1` are twins, the rings' first
/// (points `0..n`, forward, the piece on the left, then backward, outside), then the
/// diagonals'. The half-edges leaving each vertex are sorted by angle and linked: the
/// twin of each continues into the next one clockwise. With `weld`, points at one place
/// are one vertex (`reweave`); without, each point is its own, as the rewoven rings
/// need.
const Graph = struct {
    points: []const Vec2,
    origin: []u32,
    target: []u32,
    next: []u32,
    outside: []bool,
    /// Each point's vertex: its own index, or that of the first point at the same place.
    vertex_of: []u32,
    /// How many vertices the points make: the point count when no two are at one place.
    welded: usize,

    fn init(allocator: std.mem.Allocator, polygon: Polygon, diagonals: []const [2]u32, weld: bool) Error!Graph {
        const n = polygon.points.len;
        const vertex_of = try allocator.alloc(u32, n);
        errdefer allocator.free(vertex_of);
        for (vertex_of, 0..) |*v, i| v.* = @intCast(i);
        var welded: usize = n;
        if (weld) {
            welded = 0;
            var first_at: std.AutoHashMapUnmanaged([2]u64, u32) = .empty;
            defer first_at.deinit(allocator);
            try first_at.ensureTotalCapacity(allocator, @intCast(n));
            for (polygon.points, 0..) |p, i| {
                const key: [2]u64 = .{ @bitCast(p[0] + 0.0), @bitCast(p[1] + 0.0) }; // −0 as 0
                const entry = first_at.getOrPutAssumeCapacity(key);
                if (!entry.found_existing) {
                    entry.value_ptr.* = @intCast(i);
                    welded += 1;
                }
                vertex_of[i] = entry.value_ptr.*;
            }
        }
        const halves = 2 * (n + diagonals.len);
        const origin = try allocator.alloc(u32, halves);
        errdefer allocator.free(origin);
        const target = try allocator.alloc(u32, halves);
        errdefer allocator.free(target);
        const next = try allocator.alloc(u32, halves);
        errdefer allocator.free(next);
        const outside = try allocator.alloc(bool, halves);
        errdefer allocator.free(outside);
        @memset(outside, false);
        for (0..polygon.rings()) |r| {
            const first = polygon.starts[r];
            const last = polygon.starts[r + 1] - 1;
            for (first..last + 1) |i| {
                const j: u32 = if (i == last) first else @intCast(i + 1);
                origin[2 * i] = @intCast(i);
                target[2 * i] = j;
                origin[2 * i + 1] = j;
                target[2 * i + 1] = @intCast(i);
                outside[2 * i + 1] = true;
            }
        }
        for (diagonals, 0..) |d, k| {
            origin[2 * (n + k)] = d[0];
            target[2 * (n + k)] = d[1];
            origin[2 * (n + k) + 1] = d[1];
            target[2 * (n + k) + 1] = d[0];
        }
        var self: Graph = .{ .points = polygon.points, .origin = origin, .target = target, .next = next, .outside = outside, .vertex_of = vertex_of, .welded = welded };
        try self.link(allocator);
        return self;
    }

    fn deinit(self: *Graph, allocator: std.mem.Allocator) void {
        allocator.free(self.vertex_of);
        allocator.free(self.origin);
        allocator.free(self.target);
        allocator.free(self.next);
        allocator.free(self.outside);
        self.* = undefined;
    }

    /// The half-edges leaving each vertex, counter-clockwise from the positive x axis;
    /// then each half-edge arriving at a vertex (the twin of a leaving one) continues into
    /// the leaving half-edge next clockwise, so a cycle keeps its face on its left.
    fn link(self: *Graph, allocator: std.mem.Allocator) Error!void {
        const n = self.points.len;
        const start = try allocator.alloc(u32, n + 1);
        defer allocator.free(start);
        @memset(start, 0);
        for (self.origin) |o| start[self.vertex_of[o] + 1] += 1;
        for (1..n + 1) |v| start[v] += start[v - 1];
        const out = try allocator.alloc(u32, self.origin.len);
        defer allocator.free(out);
        const fill = try allocator.alloc(u32, n);
        defer allocator.free(fill);
        @memset(fill, 0);
        for (self.origin, 0..) |o, h| {
            const v = self.vertex_of[o];
            out[start[v] + fill[v]] = @intCast(h);
            fill[v] += 1;
        }
        for (0..n) |v| {
            const leaving = out[start[v]..start[v + 1]];
            std.mem.sort(u32, leaving, self, lessAround);
            for (leaving, 0..) |h, k| {
                const before = leaving[(k + leaving.len - 1) % leaving.len];
                self.next[h ^ 1] = before;
            }
        }
    }

    /// Whether half-edge `a` leaves its origin at a smaller angle than `b`, which leaves
    /// the same vertex: by half-plane first (the upper half-plane with the positive x axis
    /// before the lower with the negative), then by the exact turn.
    fn lessAround(self: *const Graph, a: u32, b: u32) bool {
        const o = self.points[self.origin[a]];
        const pa = self.points[self.target[a]];
        const pb = self.points[self.target[b]];
        const ua = upperHalf(vec.sub2(pa, o));
        const ub = upperHalf(vec.sub2(pb, o));
        if (ua != ub) return ua;
        const turn = predicates.orient2d(o, pa, pb);
        if (turn != 0) return turn > 0;
        return a < b;
    }

    fn upperHalf(d: Vec2) bool {
        return d[1] > 0 or (d[1] == 0 and d[0] > 0);
    }

    /// Each bounded face of the graph, a monotone piece, triangulated; the number of
    /// triangles of no area left out.
    fn triangulatePieces(self: *const Graph, allocator: std.mem.Allocator, triangles: *std.ArrayList([3]u32), diag: *Diagnostics) Error!usize {
        const visited = try allocator.alloc(bool, self.origin.len);
        defer allocator.free(visited);
        @memset(visited, false);
        var ring: std.ArrayList(u32) = .empty;
        defer ring.deinit(allocator);
        var merged: std.ArrayList(Chained) = .empty;
        defer merged.deinit(allocator);
        var stack: std.ArrayList(Chained) = .empty;
        defer stack.deinit(allocator);
        var skipped: usize = 0;
        for (0..self.origin.len) |h| {
            if (visited[h] or self.outside[h]) continue;
            ring.clearRetainingCapacity();
            var at: u32 = @intCast(h);
            while (!visited[at]) {
                visited[at] = true;
                try ring.append(allocator, self.origin[at]);
                at = self.next[at];
            }
            if (at != h) return notSimpleCount(diag, h, 0);
            skipped += try self.triangulateMonotone(allocator, ring.items, &merged, &stack, triangles, diag);
        }
        return skipped;
    }

    const Side = enum(u8) { left, right };
    const Chained = struct { point: u32, side: Side };

    /// A y-monotone piece by the stack walk (BKOS §3.3): its two chains merged top down,
    /// each vertex fanned to the stack of the reflex chain above it. Returns how many
    /// triangles of no area were left out.
    fn triangulateMonotone(self: *const Graph, allocator: std.mem.Allocator, ring: []const u32, merged: *std.ArrayList(Chained), stack: *std.ArrayList(Chained), triangles: *std.ArrayList([3]u32), diag: *Diagnostics) Error!usize {
        const m = ring.len;
        if (m < 3) return notSimpleCount(diag, ring[0], 0);
        // The scan for the ends and the chains' merge
        work.add(.mesh_steps, 2 * m);
        var top: usize = 0;
        var bottom: usize = 0;
        for (1..m) |i| {
            if (lessAbove(self.points, ring[i], ring[top])) top = i;
            if (lessAbove(self.points, ring[bottom], ring[i])) bottom = i;
        }
        // Counter-clockwise from the top, the ring runs down the left chain first
        merged.clearRetainingCapacity();
        try merged.append(allocator, .{ .point = ring[top], .side = .left });
        var l = (top + 1) % m;
        var r = (top + m - 1) % m;
        while (l != bottom or r != bottom) {
            const take_left = r == bottom or (l != bottom and lessAbove(self.points, ring[l], ring[r]));
            if (take_left) {
                try merged.append(allocator, .{ .point = ring[l], .side = .left });
                l = (l + 1) % m;
            } else {
                try merged.append(allocator, .{ .point = ring[r], .side = .right });
                r = (r + m - 1) % m;
            }
        }
        try merged.append(allocator, .{ .point = ring[bottom], .side = .left });

        const u = merged.items;
        var skipped: usize = 0;
        stack.clearRetainingCapacity();
        try stack.append(allocator, u[0]);
        try stack.append(allocator, u[1]);
        for (2..m - 1) |j| {
            const v = u[j];
            if (v.side != stack.items[stack.items.len - 1].side) {
                while (stack.items.len > 1) {
                    const a = stack.pop().?;
                    const b = stack.items[stack.items.len - 1];
                    skipped += try self.emit(allocator, triangles, v.point, a.point, b.point);
                }
                stack.clearRetainingCapacity();
                try stack.append(allocator, u[j - 1]);
                try stack.append(allocator, v);
            } else {
                var last = stack.pop().?;
                while (stack.items.len > 0 and self.insideChain(v, last.point, stack.items[stack.items.len - 1].point)) {
                    skipped += try self.emit(allocator, triangles, v.point, last.point, stack.items[stack.items.len - 1].point);
                    last = stack.pop().?;
                }
                try stack.append(allocator, last);
                try stack.append(allocator, v);
            }
        }
        const last = u[m - 1];
        for (0..stack.items.len - 1) |k| skipped += try self.emit(allocator, triangles, last.point, stack.items[k].point, stack.items[k + 1].point);
        return skipped;
    }

    /// Whether the diagonal from `v` to `top`, two vertices of one chain with `last`
    /// between them, lies inside the piece: the three make a convex corner toward the
    /// interior, which is to the right of the left chain and to the left of the right.
    fn insideChain(self: *const Graph, v: Chained, last: u32, top: u32) bool {
        const turn = predicates.orient2d(self.points[top], self.points[last], self.points[v.point]);
        return if (v.side == .left) turn > 0 else turn < 0;
    }

    /// The triangle `a b c` counter-clockwise; one of no area (the perturbation's hairs)
    /// is left out and counted.
    fn emit(self: *const Graph, allocator: std.mem.Allocator, triangles: *std.ArrayList([3]u32), a: u32, b: u32, c: u32) Error!usize {
        work.add(.mesh_steps, 1);
        const turn = predicates.orient2d(self.points[a], self.points[b], self.points[c]);
        if (turn == 0) return 1;
        try triangles.append(allocator, if (turn > 0) .{ a, b, c } else .{ a, c, b });
        return 0;
    }
};

/// The constrained Delaunay triangulation of `polygon` with the points `extra` inside it
/// added (Steiner points: a curved face's interior grid): the rings' triangulation, then
/// each point put into the triangle holding it (split in three; on a side, the two
/// triangles there split in two each) and the edges about it flipped legal, the rings'
/// edges never. A point outside the polygon, on a ring's edge or at a point already there
/// is left out. The indices are the polygon's points, then `extra` in order; a point left
/// out appears in no triangle.
pub fn triangulateWith(allocator: std.mem.Allocator, polygon: Polygon, extra: []const Vec2, diag: *Diagnostics) Error![][3]u32 {
    const base = try triangulate(allocator, polygon, diag);
    if (extra.len == 0) return base;
    defer allocator.free(base);
    if (polygon.points.len + extra.len > MAX_POINTS) return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "the polygon's points", .measured = @floatFromInt(polygon.points.len + extra.len), .threshold = @floatFromInt(MAX_POINTS) });
    const points = try allocator.alloc(Vec2, polygon.points.len + extra.len);
    defer allocator.free(points);
    @memcpy(points[0..polygon.points.len], polygon.points);
    @memcpy(points[polygon.points.len..], extra);
    var mesh = try Triangulation.init(allocator, points, polygon, base);
    defer mesh.deinit(allocator);
    var last: u32 = 0;
    for (extra, polygon.points.len..) |q, index| {
        if (!vec.isFinite2(q)) return diag.fail(error.InvalidInput, .{ .code = .not_finite, .label = "a point to insert" });
        switch (mesh.locate(q, last) orelse continue) {
            .inside => |t| {
                last = t;
                try mesh.insert(allocator, t, @intCast(index));
            },
            .on_side => |at| {
                last = at.triangle;
                try mesh.insertOnSide(allocator, at.triangle, at.side, @intCast(index));
            },
        }
    }
    return mesh.triangles.toOwnedSlice(allocator);
}

/// Lawson's flips (BKOS §9.3): an edge of two triangles is illegal when the fourth point
/// lies strictly inside the circumcircle of the other three; flipping it strictly
/// increases the sorted angle vector (Lemma 9.4), so the flips end in the constrained
/// Delaunay triangulation. The polygon's own edges are never flipped. Two passages
/// through one point are two indices at one place, whose circle tests are zero.
fn delaunay(allocator: std.mem.Allocator, polygon: Polygon, triangles: [][3]u32) Error!void {
    var mesh = try Triangulation.init(allocator, polygon.points, polygon, triangles);
    defer mesh.deinit(allocator);
    for (0..mesh.triangles.items.len) |ti| {
        for (0..SIDES) |i| {
            const t = mesh.triangles.items[ti];
            if (mesh.adjacent.items[ti][i] != NONE and !mesh.constrained.contains(edgeKey(t[i], t[(i + 1) % SIDES]))) try mesh.pending.append(allocator, pack(@intCast(ti), @intCast(i)));
        }
    }
    try mesh.legalize(allocator);
    @memcpy(triangles, mesh.triangles.items);
}

/// A triangulation with its adjacency (the neighbour across each side, packed as
/// `(triangle, side)`), the rings' edges that may not be flipped, and the sides waiting
/// for their legality check.
const Triangulation = struct {
    points: []const Vec2,
    triangles: std.ArrayList([3]u32),
    adjacent: std.ArrayList([SIDES]u32),
    constrained: std.AutoHashMapUnmanaged(u64, void),
    pending: std.ArrayList(u32),

    fn init(allocator: std.mem.Allocator, points: []const Vec2, polygon: Polygon, triangles: []const [3]u32) Error!Triangulation {
        var self: Triangulation = .{ .points = points, .triangles = .empty, .adjacent = .empty, .constrained = .empty, .pending = .empty };
        errdefer self.deinit(allocator);
        try self.triangles.appendSlice(allocator, triangles);
        try self.constrained.ensureTotalCapacity(allocator, @intCast(polygon.points.len));
        for (0..polygon.rings()) |r| {
            const first = polygon.starts[r];
            const last = polygon.starts[r + 1] - 1;
            for (first..last + 1) |i| self.constrained.putAssumeCapacity(edgeKey(@intCast(i), if (i == last) first else @intCast(i + 1)), {});
        }
        try self.adjacent.appendNTimes(allocator, .{ NONE, NONE, NONE }, triangles.len);
        var seen: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        defer seen.deinit(allocator);
        try seen.ensureTotalCapacity(allocator, @intCast(3 * triangles.len));
        for (triangles, 0..) |t, ti| {
            for (0..SIDES) |i| {
                const key = edgeKey(t[i], t[(i + 1) % SIDES]);
                const here = pack(@intCast(ti), @intCast(i));
                if (seen.fetchRemove(key)) |other| {
                    self.adjacent.items[ti][i] = other.value;
                    self.adjacent.items[unpackTriangle(other.value)][unpackSide(other.value)] = here;
                } else {
                    seen.putAssumeCapacity(key, here);
                }
            }
        }
        return self;
    }

    fn deinit(self: *Triangulation, allocator: std.mem.Allocator) void {
        self.triangles.deinit(allocator);
        self.adjacent.deinit(allocator);
        self.constrained.deinit(allocator);
        self.pending.deinit(allocator);
    }

    const Found = union(enum) {
        inside: u32,
        /// On a side that is not a ring's edge, so the triangles both sides of it split.
        on_side: struct { triangle: u32, side: u32 },
    };

    /// Where `q` goes, or null (outside the polygon, on a ring's edge, at a point already
    /// there): a walk from `from` towards it, crossing the side `q` is beyond, and where
    /// the walk reaches a border (a hole, the outside) or runs long every triangle is tried.
    fn locate(self: *const Triangulation, q: Vec2, from: u32) ?Found {
        var t = from;
        var steps: usize = 0;
        while (steps <= self.triangles.items.len) : (steps += 1) {
            work.add(.mesh_steps, 1);
            switch (self.classify(t, q)) {
                .beyond => |side| {
                    const across = self.adjacent.items[t][side];
                    if (across == NONE) break;
                    t = unpackTriangle(across);
                },
                else => |place| return self.found(t, place),
            }
        }
        for (0..self.triangles.items.len) |ti| {
            work.add(.mesh_steps, 1);
            switch (self.classify(@intCast(ti), q)) {
                .beyond => {},
                else => |place| return self.found(@intCast(ti), place),
            }
        }
        return null;
    }

    fn found(self: *const Triangulation, t: u32, place: Place) ?Found {
        return switch (place) {
            .inside => .{ .inside = t },
            .on_side => |i| if (self.adjacent.items[t][i] == NONE or self.constrained.contains(edgeKey(self.triangles.items[t][i], self.triangles.items[t][(i + 1) % SIDES]))) null else .{ .on_side = .{ .triangle = t, .side = i } },
            .at_vertex, .beyond => null,
        };
    }

    const Place = union(enum) { inside, on_side: u32, at_vertex, beyond: u32 };

    /// Where `q` lies against triangle `t`: strictly inside, on one side (within the
    /// triangle's span of it), at a vertex, or beyond a side (the first one it is right of).
    fn classify(self: *const Triangulation, t: u32, q: Vec2) Place {
        const tri = self.triangles.items[t];
        var on: ?u32 = null;
        var zeros: usize = 0;
        for (0..SIDES) |i| {
            const side = predicates.orient2d(self.points[tri[i]], self.points[tri[(i + 1) % SIDES]], q);
            if (side < 0) return .{ .beyond = @intCast(i) };
            if (side == 0) {
                zeros += 1;
                on = @intCast(i);
            }
        }
        return switch (zeros) {
            0 => .inside,
            1 => .{ .on_side = on.? },
            else => .at_vertex,
        };
    }

    /// Point `index` on side `i` of triangle `t` (not a ring's edge, so a triangle lies
    /// across it) splits both triangles in two; the four outer sides are then made legal.
    fn insertOnSide(self: *Triangulation, allocator: std.mem.Allocator, t: u32, i: u32, index: u32) Error!void {
        const across = self.adjacent.items[t][i];
        const n = unpackTriangle(across);
        const j = unpackSide(across);
        // t as (a, b, c) with the point on a b; n as (b, a, d)
        const a = self.triangles.items[t][i];
        const b = self.triangles.items[t][(i + 1) % SIDES];
        const c = self.triangles.items[t][(i + 2) % SIDES];
        const d = self.triangles.items[n][(j + 2) % SIDES];
        const across_bc = self.adjacent.items[t][(i + 1) % SIDES];
        const across_ca = self.adjacent.items[t][(i + 2) % SIDES];
        const across_ad = self.adjacent.items[n][(j + 1) % SIDES];
        const across_db = self.adjacent.items[n][(j + 2) % SIDES];
        const t2: u32 = @intCast(self.triangles.items.len);
        const n2 = t2 + 1;
        // t: (a, p, c); t2: (p, b, c); n: (b, p, d); n2: (p, a, d)
        self.triangles.items[t] = .{ a, index, c };
        try self.triangles.append(allocator, .{ index, b, c });
        self.triangles.items[n] = .{ b, index, d };
        try self.triangles.append(allocator, .{ index, a, d });
        self.adjacent.items[t] = .{ pack(n2, 0), pack(t2, 2), across_ca };
        try self.adjacent.append(allocator, .{ pack(n, 0), across_bc, pack(t, 1) });
        self.adjacent.items[n] = .{ pack(t2, 0), pack(n2, 2), across_db };
        try self.adjacent.append(allocator, .{ pack(t, 0), across_ad, pack(n, 1) });
        // Every side beyond the point has a new place in its triangle's corners, the two
        // that stay in `t` and `n` too (third now, whichever they were)
        self.relink(across_ca, pack(t, 2));
        self.relink(across_bc, pack(t2, 1));
        self.relink(across_db, pack(n, 2));
        self.relink(across_ad, pack(n2, 1));
        try self.pending.append(allocator, pack(t, 2));
        try self.pending.append(allocator, pack(t2, 1));
        try self.pending.append(allocator, pack(n, 2));
        try self.pending.append(allocator, pack(n2, 1));
        try self.legalize(allocator);
    }

    /// Makes the triangle across `side` (if any) point back at `here`.
    fn relink(self: *Triangulation, side: u32, here: u32) void {
        if (side != NONE) self.adjacent.items[unpackTriangle(side)][unpackSide(side)] = here;
    }

    /// Point `index` (strictly inside triangle `t`) splits it in three; the three outer
    /// sides are then made legal.
    fn insert(self: *Triangulation, allocator: std.mem.Allocator, t: u32, index: u32) Error!void {
        const tri = self.triangles.items[t];
        const adj = self.adjacent.items[t];
        const n1: u32 = @intCast(self.triangles.items.len);
        const n2 = n1 + 1;
        // t: (a, b, P); n1: (b, c, P); n2: (c, a, P); side i of (v0, v1, v2) is v_i v_i+1
        self.triangles.items[t] = .{ tri[0], tri[1], index };
        try self.triangles.append(allocator, .{ tri[1], tri[2], index });
        try self.triangles.append(allocator, .{ tri[2], tri[0], index });
        self.adjacent.items[t] = .{ adj[0], pack(n1, 2), pack(n2, 1) };
        try self.adjacent.append(allocator, .{ adj[1], pack(n2, 2), pack(t, 1) });
        try self.adjacent.append(allocator, .{ adj[2], pack(t, 2), pack(n1, 1) });
        if (adj[1] != NONE) self.adjacent.items[unpackTriangle(adj[1])][unpackSide(adj[1])] = pack(n1, 0);
        if (adj[2] != NONE) self.adjacent.items[unpackTriangle(adj[2])][unpackSide(adj[2])] = pack(n2, 0);
        try self.pending.append(allocator, pack(t, 0));
        try self.pending.append(allocator, pack(n1, 0));
        try self.pending.append(allocator, pack(n2, 0));
        try self.legalize(allocator);
    }

    /// Flips every pending side that is illegal, the flips' new sides pending in turn.
    fn legalize(self: *Triangulation, allocator: std.mem.Allocator) Error!void {
        const points = self.points;
        const triangles = self.triangles.items;
        const adjacent = self.adjacent.items;
        while (self.pending.pop()) |here| {
            work.add(.mesh_steps, 1);
            const t = unpackTriangle(here);
            const i = unpackSide(here);
            const across = adjacent[t][i];
            if (across == NONE) continue;
            const n = unpackTriangle(across);
            const j = unpackSide(across);
            const p = triangles[t][i];
            const q = triangles[t][(i + 1) % SIDES];
            const r = triangles[t][(i + 2) % SIDES];
            const d = triangles[n][(j + 2) % SIDES];
            if (self.constrained.contains(edgeKey(p, q))) continue;
            if (predicates.incircle(points[p], points[q], points[r], points[d]) <= 0) continue;
            // The quadrilateral p d q r is convex: the diagonal p q becomes d r
            const a = adjacent[t][(i + 1) % SIDES]; // across q r
            const b = adjacent[t][(i + 2) % SIDES]; // across r p
            const c = adjacent[n][(j + 1) % SIDES]; // across p d
            const e = adjacent[n][(j + 2) % SIDES]; // across d q
            triangles[t] = .{ p, d, r };
            triangles[n] = .{ d, q, r };
            adjacent[t] = .{ c, pack(n, 2), b };
            adjacent[n] = .{ e, a, pack(t, 1) };
            if (a != NONE) adjacent[unpackTriangle(a)][unpackSide(a)] = pack(n, 1);
            if (b != NONE) adjacent[unpackTriangle(b)][unpackSide(b)] = pack(t, 2);
            if (c != NONE) adjacent[unpackTriangle(c)][unpackSide(c)] = pack(t, 0);
            if (e != NONE) adjacent[unpackTriangle(e)][unpackSide(e)] = pack(n, 0);
            try self.pending.append(allocator, pack(t, 0));
            try self.pending.append(allocator, pack(t, 2));
            try self.pending.append(allocator, pack(n, 0));
            try self.pending.append(allocator, pack(n, 1));
        }
    }
};

fn pack(triangle: u32, side: u32) u32 {
    return triangle * SIDES + side;
}

fn unpackTriangle(packed_side: u32) u32 {
    return packed_side / SIDES;
}

fn unpackSide(packed_side: u32) u32 {
    return packed_side % SIDES;
}
