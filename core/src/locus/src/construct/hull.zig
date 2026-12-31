//! The convex hull of points (quickhull, as the first model had it: an initial tetrahedron
//! from extreme points, then each face's farthest point outside it by more than the zone
//! added, the faces it lies over at all removed (exactly) and the horizon joined to it, and
//! a point passed by but farther than the zone from the hull added so too; then the
//! triangles merged into faces, a face within the zone of a neighbour's plane taking
//! it), and the hull as a body: a face for the triangles joined side to side on one plane
//! as the interner keeps them, over the points its faces use. Flat-faced solids only: a curved solid's hull from its vertices is not its hull (the driver refuses
//! it, `curved_solid_hull`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const primitives = @import("primitives.zig");
const sew = @import("sew.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const types = @import("../topology/types.zig");
const work = @import("../work.zig");
const predicates = @import("../math/predicates.zig");
const incidence = @import("../geometry/incidence.zig");
const query_distance = @import("../query/distance.zig");
const intern_set = @import("../spatial/intern_set.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

const NONE: u32 = std.math.maxInt(u32);
/// From how many triangles on a face of the hull keeps what its corners measured from its
/// neighbours' planes as it grows (`Merging`): fewer are measured again.
const KEEPS_MEASURES: usize = 8;

const HalfEdge = struct {
    end: u32,
    opposite: u32 = NONE,
    face: u32,
    next: u32,
};

const Face = struct {
    /// The plane through the triangle's corners, which every height over it is read from.
    through: incidence.CornersPlane,
    first: u32,
    /// The face whose plane this one's face of the hull lies in: itself, or a neighbour's
    /// it was merged into (`Quickhull.merge`), whose own `plane` is itself.
    plane: u32,
    /// The next triangle of its face of the hull, round a cycle of them all.
    next_in_plane: u32,
    farthest_point: u32 = 0,
    farthest_dist: f64 = 0,
    visible: bool = false,
    disabled: bool = false,
    outside: std.ArrayList(u32) = .empty,
    /// The points over the face by no more than the zone, on it as quickhull has it, and
    /// outside no face they were placed against (Qhull's coplanar set, a point in that of
    /// each face it lies over): placed again when the face is replaced (`Quickhull.build`).
    coplanar: std.ArrayList(u32) = .empty,
};

/// The vertex at corner `p` of the hull, its point interned (`Builder.point`). Two
/// corners are farther apart than the zone (each lies farther than it from the hull of the
/// rest); one the interner welds to another's record is refused, as the checker refuses
/// two vertices within the zone (`vertices_too_close`).
fn cornerVertex(allocator: std.mem.Allocator, b: *primitives.Builder, records: *std.AutoHashMapUnmanaged(u32, void), p: Vec3, computed_at: f64) Error!types.VertexIndex {
    const r = try b.point(p);
    if ((try records.getOrPut(allocator, @backingInt(r))).found_existing) return b.diag.fail(error.Degenerate, .{ .code = .vertices_too_close, .label = "two corners of the hull, within the zone of each other" });
    const v = try b.vertexAt(r);
    b.body.vertex(v).computed_at = computed_at;
    return v;
}

/// Whether point `i` of `pts` goes before point `j` where a measure of the initial
/// tetrahedron ties them exactly: the one farther from `centre` (the points' box's), which
/// a mirror, a turn or a shift moves with the points, then the lesser by x, y, z
/// (`planar_faces.pointBefore`) where they are as far; the same whatever order the points
/// are listed in.
fn tieBefore(pts: []const Vec3, centre: Vec3, i: u32, j: u32) bool {
    const di = vec.lengthSq(vec.sub(pts[i], centre));
    const dj = vec.lengthSq(vec.sub(pts[j], centre));
    if (di != dj) return di > dj;
    return planar_faces.pointBefore(pts[i], pts[j]);
}

/// A triangle of the hull: its corners counter-clockwise seen from outside, its face of the
/// hull (the index of the triangle whose plane that face lies in), and the plane of that
/// face, its outward normal and the point its heights are read from
/// (`incidence.CornersPlane`).
pub const Triangle = struct { corners: [3]u32, face: u32, normal: Vec3, on: Vec3 };

pub const Quickhull = struct {
    allocator: std.mem.Allocator,
    points: []const Vec3,
    half_edges: std.ArrayList(HalfEdge) = .empty,
    faces: std.ArrayList(Face) = .empty,
    /// How far outside a face a point must be to count as outside it, in model units:
    /// within it, the point is on the face, and the hull passes it by. The hull takes the
    /// zone, the interner's own measure of a point on a plane (`canonical.planeHolds`), so
    /// it is the same band wherever the points are placed. Taken relative to the largest
    /// coordinate, it was 1e-11 in place and 3e-7 moved whole to 3e5: a box's corners and
    /// a point 1e-10 over its top, 2e-5 from an edge, was a sliver face refused in place
    /// and the box moved (the audit of 2026-11-22, kind 8, C4).
    epsilon: f64,
    /// The band of every height against `epsilon` (D27), read at the points' size
    /// (`canonical.magnitude`): at the point's and the face's first corner's, a point the
    /// zone and most of a band over a box's top was refused or made by which corner the
    /// face began at, which a turn changes (find lg).
    band: f64,
    /// The middle of the points' box, which ties go by (`tieBefore`).
    centre: Vec3,
    /// The tolerance whose zone `epsilon` is, for ties (`canonical.tieToRounding`).
    tol: Tolerance,
    /// The points found over a face they were tested against by no more than the zone and
    /// its band: outside the hull of the moment, so that a face made later may hold them at
    /// the band (`passedOutside` and `passedAtBand` ask only these again). A point exactly
    /// over none of the faces that replace those it lay over (`liesOver`) is inside the
    /// hull, and stays inside as the hull grows: a new face through an edge of the horizon
    /// has for its normal a combination, neither part negative, of the normals of the two
    /// faces that met there, so a point over both of them is over it. By the rounded
    /// height's sign, a point over a face by less than its rounding was let go.
    near: std.DynamicBitSetUnmanaged = .{},
    /// The live faces with outside points, by their farthest outside point's height, the
    /// farthest first and of faces as far the first made (a face's points are all given it
    /// as it is made; a face removed since is passed over when it comes up).
    pending: std.PriorityQueue(u32, *const Quickhull, fartherFirst) = undefined,
    /// The points that are corners of the hull (the first tetrahedron's and each eye).
    corner: std.DynamicBitSetUnmanaged = .{},
    /// Each point's last round in a round's points to place again (`build`'s `unassigned`),
    /// so a point outside several of the removed faces is placed once.
    placed_in: []u32 = &.{},
    /// Each point's distance from the hull as `passedOutside` last measured it, and those of
    /// `near` that may lie outside the hull by the zone yet, by that distance, the farthest
    /// first (`fartherOff`; one not measured yet before any).
    last_off: []f64 = &.{},
    waiting: std.PriorityQueue(u32, *const Quickhull, fartherOff) = undefined,
    /// The first comparison at the band that shaped the hull: an eye's height over the
    /// face it was found outside of, whether the point is a corner hanging on the rounding
    /// there, or a corner's height over a neighbouring face's plane, whether the faces are
    /// one (`merge`) hanging on it (D27).
    shaped_at_band: ?canonical.Comparison = null,

    /// `computed_at` is the largest size a point was computed at (`types.Vertex.computed_at`), 0 where
    /// all are given: the points are rounded at it too.
    pub fn init(allocator: std.mem.Allocator, points: []const Vec3, computed_at: f64, tol: Tolerance) Quickhull {
        var box = geometry.Box3.empty;
        for (points) |p| box.grow(p);
        return .{ .allocator = allocator, .points = points, .epsilon = tol.zone, .band = canonical.Comparison.distance(0, tol.zone, @max(canonical.magnitude(points), computed_at)).band, .centre = vec.scale(vec.add(box.min, box.max), 0.5), .tol = tol };
    }

    pub fn deinit(self: *Quickhull) void {
        self.near.deinit(self.allocator);
        self.corner.deinit(self.allocator);
        self.allocator.free(self.placed_in);
        self.allocator.free(self.last_off);
        for (self.faces.items) |*f| {
            f.outside.deinit(self.allocator);
            f.coplanar.deinit(self.allocator);
        }
        self.half_edges.deinit(self.allocator);
        self.faces.deinit(self.allocator);
    }

    fn addFace(self: *Quickhull, v0: u32, v1: u32, v2: u32) error{ OutOfMemory, Open }!u32 {
        // Never on one line: an eye exactly over a face is off each of its edges' lines
        const through = incidence.CornersPlane.through(.{ self.points[v0], self.points[v1], self.points[v2] }) orelse return error.Open;
        const face_index: u32 = @intCast(self.faces.items.len);
        const he: u32 = @intCast(self.half_edges.items.len);
        try self.half_edges.appendSlice(self.allocator, &.{
            .{ .end = v1, .face = face_index, .next = he + 1 },
            .{ .end = v2, .face = face_index, .next = he + 2 },
            .{ .end = v0, .face = face_index, .next = he },
        });
        try self.faces.append(self.allocator, .{ .through = through, .first = he, .plane = face_index, .next_in_plane = face_index });
        return face_index;
    }

    /// Pairs the first tetrahedron's half-edges, each with its opposite by its vertices.
    fn stitch(self: *Quickhull) error{OutOfMemory}!void {
        var map = std.AutoHashMapUnmanaged(u64, u32).empty;
        defer map.deinit(self.allocator);
        work.add(.hull_steps, self.half_edges.items.len);
        for (self.half_edges.items, 0..) |*he, i| {
            he.opposite = NONE;
            const next = self.half_edges.items[he.next];
            const prev = self.half_edges.items[next.next];
            const a = prev.end;
            const b = he.end;
            const opposite_key = (@as(u64, b) << 32) | a;
            if (map.get(opposite_key)) |o| {
                he.opposite = o;
                self.half_edges.items[o].opposite = @intCast(i);
            } else {
                try map.put(self.allocator, (@as(u64, a) << 32) | b, @intCast(i));
            }
        }
    }

    /// The new faces' half-edges paired, the faces `first_face` on, one for each half-edge
    /// of `horizon` in order (`build`): each face's edge along the horizon with the reverse
    /// the removed face's half-edge there had, and its two edges to the eye with its
    /// neighbours'. The faces an eye lies over exactly are one patch of a closed convex
    /// surface, whose border passes each point once, and the eye is no corner yet
    /// (`seenFrom`). Where that does not hold the surface is open: `error.Open`, never an
    /// index followed that is not there.
    fn stitchNew(self: *Quickhull, horizon: []const u32, first_face: u32, eye: u32) error{ OutOfMemory, Open }!void {
        if (horizon.len < 3 or self.corner.isSet(eye)) return error.Open;
        // Each new face's edge from the eye, by the point it runs to
        var from_eye = std.AutoHashMapUnmanaged(u32, u32).empty;
        defer from_eye.deinit(self.allocator);
        for (0..horizon.len) |i| {
            const he = self.faces.items[first_face + i].first;
            const to = self.half_edges.items[he + 2].end;
            const entry = try from_eye.getOrPut(self.allocator, to);
            if (entry.found_existing) return error.Open;
            entry.value_ptr.* = he + 2;
        }
        work.add(.hull_steps, 3 * horizon.len);
        for (horizon, 0..) |old, i| {
            const he: u32 = self.faces.items[first_face + i].first;
            const across = self.half_edges.items[old].opposite;
            self.half_edges.items[he].opposite = across;
            self.half_edges.items[across].opposite = he;
            const back = from_eye.get(self.half_edges.items[he].end) orelse return error.Open;
            self.half_edges.items[he + 1].opposite = back;
            self.half_edges.items[back].opposite = he + 1;
        }
    }

    fn fartherFirst(self: *const Quickhull, x: u32, y: u32) std.math.Order {
        const fx = self.faces.items[x].farthest_dist;
        const fy = self.faces.items[y].farthest_dist;
        if (fx != fy) return std.math.order(fy, fx);
        return std.math.order(x, y);
    }

    /// The order of `waiting`: the farthest when last measured first, points equally far to
    /// the last bit by where they are (`tieBefore`), never by how they are listed.
    fn fartherOff(self: *const Quickhull, x: u32, y: u32) std.math.Order {
        const ox = self.last_off[x];
        const oy = self.last_off[y];
        if (ox != oy) return std.math.order(oy, ox);
        if (x == y) return .eq;
        return if (tieBefore(self.points, self.centre, x, y)) .lt else .gt;
    }

    /// Point `p`'s height over face `face` against the zone, at the points' size
    /// (`band`).
    fn heightCmp(self: *const Quickhull, face: u32, p: Vec3) canonical.Comparison {
        work.add(.hull_steps, 1);
        const f = &self.faces.items[face];
        return .{ .measured = f.through.height(p), .limit = self.epsilon, .band = self.band };
    }

    fn atBand(cmp: canonical.Comparison) bool {
        return @abs(cmp.measured - cmp.limit) <= cmp.band;
    }

    /// Point `point`'s height over face `face`, the point marked `near` when it lies over the
    /// face (`liesOver`) by no more than the zone and its band.
    fn heightOver(self: *Quickhull, face: u32, point: u32) error{OutOfMemory}!f64 {
        const cmp = self.heightCmp(face, self.points[point]);
        if (cmp.measured >= -cmp.band and cmp.measured <= cmp.limit + cmp.band and !self.near.isSet(point) and self.liesOver(face, point, cmp)) {
            self.near.set(point);
            try self.waiting.push(self.allocator, point);
        }
        return cmp.measured;
    }

    /// Whether point `point`, `cmp` its height over face `face`, lies over the face at all:
    /// by the height, and exactly (`seenFrom`) where that is 0 to rounding.
    fn liesOver(self: *const Quickhull, face: u32, point: u32, cmp: canonical.Comparison) bool {
        if (@abs(cmp.measured) > cmp.band) return cmp.measured > 0;
        return self.seenFrom(face, self.points[point]);
    }

    /// A comparison remembered when it is its limit to rounding (`shaped_at_band`).
    fn noteBand(self: *Quickhull, cmp: canonical.Comparison) void {
        if (self.shaped_at_band == null and atBand(cmp)) self.shaped_at_band = cmp;
    }

    /// Whether the eye lies over the plane through face `face`'s corners at all, exactly
    /// (`predicates.orient3d`): the faces an eye replaces. The hull of the corners is then
    /// convex, each face's plane under every corner. Taken by the zone, as which points
    /// are corners is, a face the eye was over within the zone stayed and the triangle
    /// across the horizon from it, through two corners and the eye, leant any way: a run's
    /// point 3.5 zones out from a box's front, along its bottom edge and 0.6 zones under
    /// its bottom, made a face of the edge and the point 9° off the bottom, folded out
    /// along the edge, the bottom's far corners 1.6 over its plane; about one hull in six
    /// of such runs had a face with a corner of the hull over its plane by more than the
    /// zone (2026-12-07). Qhull merges such faces after (Barber, Dobkin and Huhdanpaa
    /// 1996) and widens the hull's planes to hold them; a face here must hold its corners
    /// within the zone, and its plane is the interner's record.
    fn seenFrom(self: *const Quickhull, face: u32, eye: Vec3) bool {
        work.add(.hull_steps, 1);
        const c = self.cornersOf(face);
        return predicates.orient3d(self.points[c[0]], self.points[c[1]], self.points[c[2]], eye) < 0;
    }

    /// Face `face`'s corners, counter-clockwise seen from outside.
    fn cornersOf(self: *const Quickhull, face: u32) [3]u32 {
        const e0 = self.half_edges.items[self.faces.items[face].first];
        const e1 = self.half_edges.items[e0.next];
        const e2 = self.half_edges.items[e1.next];
        return .{ e2.end, e0.end, e1.end };
    }

    /// How far the corners measured so far lie from a triangle's plane: whether each within
    /// the zone (`canonical.Tally` of their distances), and the most of the distances.
    const Reach = struct {
        tally: canonical.Tally = .{},
        most: f64 = 0,

        /// The corners of triangle `t` measured from the plane of triangle `into`.
        fn add(self: *Reach, qh: *const Quickhull, t: u32, into: u32) void {
            for (qh.cornersOf(t)) |c| {
                const cmp = qh.heightCmp(into, qh.points[c]);
                self.tally.add(.{ .measured = @abs(cmp.measured), .limit = cmp.limit, .band = cmp.band });
                if (self.tally.apart) return;
                self.most = @max(self.most, @abs(cmp.measured));
            }
        }
    };

    /// How far the corners of face of the hull `set` lie from the plane of triangle `into`,
    /// its triangles measured round their cycle until one is apart.
    fn within(self: *const Quickhull, set: u32, into: u32) Reach {
        var reach: Reach = .{};
        var t = set;
        while (true) {
            reach.add(self, t, into);
            t = self.faces.items[t].next_in_plane;
            if (reach.tally.apart or t == set) return reach;
        }
    }

    /// What `merge` keeps of each growing face of the hull. A face only grows, and the planes
    /// it is asked against are triangles', which stay: so how far its corners lie from one is
    /// how far those lay when last asked, and the new ones. Two faces made one keep what the
    /// larger had measured. Every corner measured again for each neighbour each time a face had
    /// grown, a drum whose ends are many triangles in one plane each took eight times as long
    /// for twice the points, 0.4 s for 1,920 (the review of 2026-12-27).
    const Merging = struct {
        /// By a face's root triangle: its triangles (none kept under `KEEPS_MEASURES`), and how
        /// far the first `count` of them reach from each plane asked.
        grown: []Grown,
        /// By a face's root triangle, the last asking that found it a neighbour.
        found_in: []usize,
        asking: usize = 0,

        const Grown = struct {
            size: usize = 1,
            triangles: std.ArrayList(u32) = .empty,
            measured: std.AutoHashMapUnmanaged(u32, Measured) = .empty,
        };
        const Measured = struct { reach: Reach = .{}, count: usize = 0 };

        fn init(allocator: std.mem.Allocator, count: usize) error{OutOfMemory}!Merging {
            const grown = try allocator.alloc(Grown, count);
            errdefer allocator.free(grown);
            const found_in = try allocator.alloc(usize, count);
            @memset(grown, .{});
            @memset(found_in, 0);
            return .{ .grown = grown, .found_in = found_in };
        }

        fn deinit(self: *Merging, allocator: std.mem.Allocator) void {
            for (self.grown) |*g| free(allocator, g);
            allocator.free(self.grown);
            allocator.free(self.found_in);
        }

        fn free(allocator: std.mem.Allocator, g: *Grown) void {
            g.triangles.deinit(allocator);
            g.measured.deinit(allocator);
        }

        /// `Quickhull.within`, but which corner at the band is told first: the triangles not
        /// measured from `into` yet alone.
        fn within(self: *Merging, qh: *const Quickhull, set: u32, into: u32) error{OutOfMemory}!Reach {
            const g = &self.grown[set];
            if (g.size < KEEPS_MEASURES) return qh.within(set, into);
            const entry = try g.measured.getOrPutValue(qh.allocator, into, .{});
            const m = entry.value_ptr;
            while (!m.reach.tally.apart and m.count < g.triangles.items.len) : (m.count += 1) m.reach.add(qh, g.triangles.items[m.count], into);
            return m.reach;
        }

        /// Face `set` about to be made part of face `into`: the larger's triangles, the
        /// smaller's after them, and the larger's measures.
        fn join(self: *Merging, qh: *const Quickhull, set: u32, into: u32) error{OutOfMemory}!void {
            const a = &self.grown[set];
            const b = &self.grown[into];
            const size = a.size + b.size;
            if (size >= KEEPS_MEASURES) {
                try gather(qh, set, a);
                try gather(qh, into, b);
                if (a.size > b.size) std.mem.swap(Grown, a, b);
                try b.triangles.appendSlice(qh.allocator, a.triangles.items);
                free(qh.allocator, a);
                a.* = .{};
            }
            b.size = size;
        }

        /// The triangles of the face rooted at `root`, kept in `g` where none are yet.
        fn gather(qh: *const Quickhull, root: u32, g: *Grown) error{OutOfMemory}!void {
            if (g.triangles.items.len > 0) return;
            var t = root;
            while (true) {
                try g.triangles.append(qh.allocator, t);
                t = qh.faces.items[t].next_in_plane;
                if (t == root) return;
            }
        }
    };

    /// Face of the hull `set` made part of face `into`, its triangles in `into`'s plane.
    fn join(self: *Quickhull, set: u32, into: u32) void {
        var t = set;
        while (true) {
            self.faces.items[t].plane = into;
            t = self.faces.items[t].next_in_plane;
            if (t == set) break;
        }
        // The two cycles spliced into one
        const after = self.faces.items[into].next_in_plane;
        self.faces.items[into].next_in_plane = self.faces.items[set].next_in_plane;
        self.faces.items[set].next_in_plane = after;
    }

    /// The hull's triangles merged into its faces: a face whose corners all lie within the
    /// zone of the plane of a neighbouring face is part of it, in that plane, until none
    /// is, faces asked in the order they were made (Qhull's merge of coplanar facets, into
    /// the best neighbour, Barber, Dobkin and Huhdanpaa 1996). The plane is a triangle's of
    /// the hull, which every corner lies under, so the hull stays convex. In its own plane,
    /// a triangle through two corners and a point within the zone of their line, or of
    /// their face's plane, may lean any way (and a point within the zone of an edge was a
    /// face of two points once dropped from its line, `straightThrough`). Of several such
    /// faces, the one its corners lie nearest, and of nearest to rounding
    /// (`canonical.tieToRounding`) the first made. A face whose corners lie within the zone
    /// of no neighbour's plane but the zone from one to rounding is remembered
    /// (`shaped_at_band`): whether it is part of that face hangs on the rounding there.
    fn merge(self: *Quickhull) error{OutOfMemory}!void {
        var near = std.ArrayList(u32).empty;
        defer near.deinit(self.allocator);
        var merging = try Merging.init(self.allocator, self.faces.items.len);
        defer merging.deinit(self.allocator);
        var merged = true;
        while (merged) {
            merged = false;
            for (self.faces.items, 0..) |f, i| {
                if (f.disabled or f.plane != i) continue;
                const set: u32 = @intCast(i);
                // The neighbouring faces of the hull, each once
                near.clearRetainingCapacity();
                merging.asking += 1;
                var t = set;
                while (true) {
                    work.add(.hull_steps, 1);
                    var he = self.faces.items[t].first;
                    for (0..3) |_| {
                        const edge = self.half_edges.items[he];
                        he = edge.next;
                        const into = self.faces.items[self.half_edges.items[edge.opposite].face].plane;
                        if (into == set or merging.found_in[into] == merging.asking) continue;
                        merging.found_in[into] = merging.asking;
                        try near.append(self.allocator, into);
                    }
                    t = self.faces.items[t].next_in_plane;
                    if (t == set) break;
                }
                var best: ?u32 = null;
                var best_off: f64 = 0;
                // The first neighbour a corner lies the zone from to rounding
                var at_band: ?u32 = null;
                for (near.items) |into| {
                    const reach = try merging.within(self, set, into);
                    switch (reach.tally.verdict()) {
                        .same => {},
                        .apart => continue,
                        .at_tolerance => {
                            if (at_band == null) at_band = into;
                            continue;
                        },
                    }
                    const off = reach.most;
                    if (best) |b| {
                        if (canonical.tieToRounding(self.tol, off, best_off)) {
                            if (into > b) continue;
                        } else if (off > best_off) continue;
                    }
                    best = into;
                    best_off = off;
                }
                if (best) |into| {
                    try merging.join(self, set, into);
                    self.join(set, into);
                    merged = true;
                } else if (at_band) |into| {
                    if (self.shaped_at_band == null) self.noteBand(self.within(set, into).tally.at.?);
                }
            }
        }
    }

    /// Point `point`, outside none of the faces `first_face` on by more than the zone, kept
    /// with each of them it lies over (their coplanar sets), so that it is placed again,
    /// as an outside point is, when one is replaced: a face that replaces it may lie under
    /// the point by more than the zone, and the point is then outside the hull, a corner
    /// to be. Passed by for good against the faces of the moment, a point 1.5 zones out of
    /// a box's bottom by its edge was left outside the box, and points within the zone of
    /// the bottom and the side lay up to 1.8 zones over faces made later; kept with the one
    /// face it lay farthest over, as Qhull keeps it, 1.35 when another face it lay over was
    /// replaced (2026-12-07). A point under every face it is placed against is inside the
    /// hull, and stays inside as the hull grows (`seenFrom`).
    fn assignCoplanar(self: *Quickhull, first_face: u32, point: u32) error{OutOfMemory}!void {
        for (self.faces.items[first_face..], first_face..) |f, i| {
            if (f.disabled) continue;
            if (self.heightCmp(@intCast(i), self.points[point]).measured > 0) try self.faces.items[i].coplanar.append(self.allocator, point);
        }
    }

    /// A point the hull passed by, outside the hull of the moment by more than the zone
    /// though within the zone of each face's plane (over an edge or a corner of the hull,
    /// where its distance from the hull is more than its height over any face), given to
    /// the face it lies farthest over as that face's outside point, an eye to come: that
    /// face, or null when there is none. Of several such points, the farthest from the
    /// hull to rounding (`fartherOff`), so that the hull does not hang on the order they
    /// are listed in: the first listed taken, points a few zones about the ends
    /// of a bar 1e4 long had a hull of 12 corners or 13 by that order (the rounding audit
    /// of 2026-12-27). Whether a point is a corner of the hull is its
    /// distance from the hull of the others against the zone, as the interner has a point
    /// on a plane, a line or a point (`canonical.planeHolds`, `sameLine`, the weld), and
    /// as the hull decides it of its corners after (`merge`, `straightThrough`). Taken by
    /// its height over each face alone, a point 1.2 zones off a box's edge (0.85 zones
    /// over both its faces) was passed by, 8 corners, where as a corner of the first
    /// tetrahedron (the hull of the others not asked) it was kept, 9; and a point over a
    /// roof's ridge the zone from its line was refused at the band as a corner and made
    /// without it as a point passed by: what the hull was hung on which points its first
    /// tetrahedron took, the model turned a quarter about z or not (2026-12-09). Of a
    /// distance the zone to rounding, remembered (`shaped_at_band`), once no point is
    /// clearly outside: the hull grown by one that is may hold it. The faces a point lies
    /// over are those it is seen from (`seenFrom`, exact), as the round it starts has them,
    /// its distance from the hull the least from those (the hull's nearest point lies on a
    /// face it is over): by the sign of its rounded height, a point 6e-6 off the hull's
    /// edge, 2.2e-16 over a face by rounding and exactly under it, was measured from that
    /// face alone, more than the zone, an eye; the face, not seen from it, was replaced
    /// all the same, and the triangle across the horizon from it faced inward, a face of
    /// the hull wound backwards (find ks, 2026-12-19).
    ///
    /// A hull that grows comes no farther from a point, so a point is as far as when last
    /// measured at most, but for the rounding of the two measures: 48 ulps of the points'
    /// size for two heights over planes (`incidence.HEIGHT_ULPS` each, on up to twice the
    /// size), within the band's 64 (`canonical.AT_TOLERANCE_ULPS`). Of 400,000 measured
    /// anew, from planes, sides and corners, none grew by a hundredth of the band. The first of `waiting`
    /// measured anew, still as far to rounding as the next one was, is the farthest, and
    /// one under the zone by twice its band is never outside again. Every such point
    /// measured against every face for each eye, a drum of 4,800 points, a third about its
    /// rim, took 28 s (the review of 2026-12-27).
    fn passedOutside(self: *Quickhull) error{OutOfMemory}!?u32 {
        var at_band: ?canonical.Comparison = null;
        // Those at the zone: waiting again once there is an eye, the hull it makes may hold them
        var held: std.ArrayList(u32) = .empty;
        defer held.deinit(self.allocator);
        while (self.waiting.pop()) |i| {
            work.add(.hull_steps, 1);
            if (self.corner.isSet(i)) continue;
            const m = self.measurePassed(i);
            // Under every face: inside the hull, and stays inside as it grows
            const face = m.over orelse {
                self.near.unset(i);
                continue;
            };
            if (m.off < self.epsilon - 2 * self.band) continue;
            const cmp: canonical.Comparison = .{ .measured = m.off, .limit = self.epsilon, .band = self.band };
            if (atBand(cmp) and (at_band == null or m.off > at_band.?.measured)) at_band = cmp;
            if (atBand(cmp) or m.off <= self.epsilon) {
                try held.append(self.allocator, i);
                continue;
            }
            if (self.waiting.peek()) |next| if (m.off + self.band < self.last_off[next]) {
                try self.waiting.push(self.allocator, i);
                continue;
            };
            const f = &self.faces.items[face];
            try f.outside.append(self.allocator, i);
            f.farthest_point = i;
            f.farthest_dist = m.height;
            try self.waiting.pushSlice(self.allocator, held.items);
            return face;
        }
        if (at_band) |cmp| self.noteBand(cmp);
        return null;
    }

    /// Point `point`'s distance from the hull and the face it lies farthest over, with its
    /// height, both of the faces it lies over (`liesOver`; the first made of two as far);
    /// no face when it is inside.
    fn measurePassed(self: *Quickhull, point: u32) struct { off: f64, height: f64, over: ?u32 } {
        const p = self.points[point];
        var over: ?u32 = null;
        var most = -std.math.inf(f64);
        var nearest = std.math.inf(f64);
        for (self.faces.items, 0..) |f, i| {
            if (f.disabled) continue;
            const face: u32 = @intCast(i);
            const cmp = self.heightCmp(face, p);
            if (!self.liesOver(face, point, cmp)) continue;
            const c = self.cornersOf(face);
            nearest = @min(nearest, vec.distance(p, query_distance.closestOnTriangle(p, .{ self.points[c[0]], self.points[c[1]], self.points[c[2]] })));
            if (cmp.measured > most) {
                most = cmp.measured;
                over = face;
            }
        }
        self.last_off[point] = nearest;
        return .{ .off = nearest, .height = most, .over = over };
    }

    /// Point `point` in face `face`'s outside set when it lies over it by more than the
    /// zone; whether it does. The face's farthest is its next eye, of points as far the one
    /// before by `tieBefore`, not the one listed first.
    fn assignOutside(self: *Quickhull, face: u32, point: u32) error{OutOfMemory}!bool {
        const f = &self.faces.items[face];
        const d = try self.heightOver(face, point);
        if (d <= self.epsilon) return false;
        try f.outside.append(self.allocator, point);
        if (d > f.farthest_dist or (d == f.farthest_dist and tieBefore(self.points, self.centre, point, f.farthest_point))) {
            f.farthest_dist = d;
            f.farthest_point = point;
        }
        return true;
    }

    /// The initial tetrahedron from the extreme points: the two farthest apart along x,
    /// the farthest from their line, the farthest from their plane, each a corner of the
    /// hull whatever else. Points a measure ties exactly (a box's corners share their x)
    /// go by `tieBefore`, never by their index: by the first listed, a box's corner and two
    /// points 0.6 and 1.2 zones beyond it along y, all three at the box's greatest x, gave
    /// the hull its corner at whichever of them was listed first (the audit of order and
    /// direction, 2026-12-10).
    fn initialTetrahedron(self: *Quickhull) error{ OutOfMemory, Degenerate, Open }!void {
        const pts = self.points;
        if (pts.len < 4) return error.Degenerate;
        self.near = try std.DynamicBitSetUnmanaged.initEmpty(self.allocator, pts.len);
        const centre = self.centre;
        var v0: u32 = 0;
        var v1: u32 = 0;
        for (pts, 0..) |p, i| {
            if (p[0] < pts[v0][0] or (p[0] == pts[v0][0] and tieBefore(pts, centre, @intCast(i), v0))) v0 = @intCast(i);
            if (p[0] > pts[v1][0] or (p[0] == pts[v1][0] and tieBefore(pts, centre, @intCast(i), v1))) v1 = @intCast(i);
        }
        if (v0 == v1) v1 = if (v0 == 0) 1 else 0;
        const dir = vec.normalized(vec.sub(pts[v1], pts[v0])) orelse return error.Degenerate;
        var v2: u32 = v0;
        var best: f64 = -1;
        for (pts, 0..) |p, i| {
            const d = vec.sub(p, pts[v0]);
            const off = vec.lengthSq(vec.sub(d, vec.scale(dir, vec.dot(d, dir))));
            if (off > best or (off == best and tieBefore(pts, centre, @intCast(i), v2))) {
                best = off;
                v2 = @intCast(i);
            }
        }
        const plane = incidence.CornersPlane.through(.{ pts[v0], pts[v1], pts[v2] }) orelse return error.Degenerate;
        var v3: u32 = v0;
        best = -1;
        for (pts, 0..) |p, i| {
            const d = @abs(plane.height(p));
            if (d > best or (d == best and tieBefore(pts, centre, @intCast(i), v3))) {
                best = d;
                v3 = @intCast(i);
            }
        }
        if (best <= self.epsilon) return error.Degenerate; // all coplanar
        if (plane.height(pts[v3]) < 0) std.mem.swap(u32, &v1, &v2);
        self.corner = try std.DynamicBitSetUnmanaged.initEmpty(self.allocator, pts.len);
        for ([_]u32{ v0, v1, v2, v3 }) |v| self.corner.set(v);
        _ = try self.addFace(v0, v2, v1);
        _ = try self.addFace(v0, v3, v2);
        _ = try self.addFace(v0, v1, v3);
        _ = try self.addFace(v1, v2, v3);
        try self.stitch();
        for (0..pts.len) |i| {
            if (i == v0 or i == v1 or i == v2 or i == v3) continue;
            // To the face it is farthest outside of
            var far: ?u32 = null;
            var far_d: f64 = self.epsilon;
            for (0..self.faces.items.len) |fi| {
                const d = try self.heightOver(@intCast(fi), @intCast(i));
                if (d > far_d) {
                    far_d = d;
                    far = @intCast(fi);
                }
            }
            if (far) |f| _ = try self.assignOutside(f, @intCast(i)) else try self.assignCoplanar(0, @intCast(i));
        }
    }

    /// The hull found. `error.Open` when its surface is not the closed convex one each
    /// round needs (`stitchNew`), or points are left outside it after a round for each: no
    /// input is known to reach either, the sides exact.
    pub fn build(self: *Quickhull) error{ OutOfMemory, Degenerate, Open }!void {
        self.last_off = try self.allocator.alloc(f64, self.points.len);
        @memset(self.last_off, std.math.inf(f64));
        self.waiting = .initContext(self);
        defer self.waiting.deinit(self.allocator);
        try self.initialTetrahedron();
        self.pending = .initContext(self);
        defer self.pending.deinit(self.allocator);
        for (self.faces.items, 0..) |f, i| if (f.outside.items.len > 0) try self.pending.push(self.allocator, @intCast(i));
        self.placed_in = try self.allocator.alloc(u32, self.points.len);
        @memset(self.placed_in, NONE);
        var visible = std.ArrayList(u32).empty;
        defer visible.deinit(self.allocator);
        var horizon = std.ArrayList(u32).empty;
        defer horizon.deinit(self.allocator);
        var unassigned = std.ArrayList(u32).empty;
        defer unassigned.deinit(self.allocator);
        // Whether each of `unassigned` went to an outside set
        var placed_outside = std.ArrayList(bool).empty;
        defer placed_outside.deinit(self.allocator);
        var queue = std.ArrayList(u32).empty;
        defer queue.deinit(self.allocator);
        // Each round adds one point and removes at least one face: bounded by the points
        var rounds: usize = 0;
        while (true) : (rounds += 1) {
            // The face with the farthest outside point, by index for determinism
            const start = while (self.pending.pop()) |f| {
                work.add(.hull_steps, 1);
                if (!self.faces.items[f].disabled) break f;
            } else (try self.passedOutside()) orelse break;
            if (rounds == self.points.len) return error.Open;
            const eye = self.faces.items[start].farthest_point;
            const eye_pt = self.points[eye];
            if (!self.seenFrom(start, eye_pt)) return error.Open;
            // Whether the eye is a corner, its height over the face it is outside of
            self.noteBand(self.heightCmp(start, eye_pt));
            visible.clearRetainingCapacity();
            horizon.clearRetainingCapacity();
            unassigned.clearRetainingCapacity();
            queue.clearRetainingCapacity();
            try queue.append(self.allocator, start);
            self.faces.items[start].visible = true;
            try visible.append(self.allocator, start);
            while (queue.pop()) |fi| {
                const f = self.faces.items[fi];
                var he = f.first;
                for (0..3) |_| {
                    const edge = self.half_edges.items[he];
                    if (edge.opposite == NONE) return error.Open;
                    const other = self.half_edges.items[edge.opposite].face;
                    const of = &self.faces.items[other];
                    if (of.disabled) return error.Open;
                    if (!of.visible) {
                        if (self.seenFrom(other, eye_pt)) {
                            of.visible = true;
                            try visible.append(self.allocator, other);
                            try queue.append(self.allocator, other);
                        } else {
                            try horizon.append(self.allocator, he);
                        }
                    }
                    he = edge.next;
                }
            }
            // The removed faces' points, each once in the order first met: placed again
            // as often, a point gives each new face what it gave it once
            const round: u32 = @intCast(rounds);
            for (visible.items) |fi| {
                const f = &self.faces.items[fi];
                f.disabled = true;
                f.visible = false;
                for (f.outside.items) |p| {
                    if (p == eye or self.placed_in[p] == round) continue;
                    self.placed_in[p] = round;
                    try unassigned.append(self.allocator, p);
                }
                f.outside.clearRetainingCapacity();
            }
            // Then their coplanar points, placed again as the outside ones are
            for (visible.items) |fi| {
                const f = &self.faces.items[fi];
                for (f.coplanar.items) |p| {
                    if (p == eye or self.corner.isSet(p) or self.placed_in[p] == round) continue;
                    self.placed_in[p] = round;
                    try unassigned.append(self.allocator, p);
                }
                f.coplanar.clearRetainingCapacity();
            }
            const first_face: u32 = @intCast(self.faces.items.len);
            try placed_outside.resize(self.allocator, unassigned.items.len);
            @memset(placed_outside.items, false);
            for (horizon.items) |he| {
                const edge = self.half_edges.items[he];
                const next = self.half_edges.items[edge.next];
                const prev = self.half_edges.items[next.next];
                const new_face = try self.addFace(prev.end, edge.end, eye);
                for (unassigned.items, placed_outside.items) |p, *out| {
                    if (try self.assignOutside(new_face, p)) out.* = true;
                }
            }
            try self.stitchNew(horizon.items, first_face, eye);
            for (unassigned.items, placed_outside.items) |p, out| {
                if (!out) try self.assignCoplanar(first_face, p);
            }
            self.corner.set(eye);
            for (first_face..self.faces.items.len) |i| if (self.faces.items[i].outside.items.len > 0) try self.pending.push(self.allocator, @intCast(i));
        }
        try self.merge();
    }

    /// A point the hull passed by whose height over one of its faces is the band to
    /// rounding (D27): on the face by one computation and outside it by another, so that
    /// whether it is a corner of the hull would hang on where the points are placed. Only
    /// the points found `near` a face they were tested against are asked again, of the
    /// hull's faces: the rest were inside the hull when they were passed by, and the hull
    /// only grows (a pass over every point and face doubled the hull of 10,000 points). A
    /// point within the zone of a face of the hull of the moment, but over the edge
    /// between two, is the zone from a face made later: a box's corners and a point over
    /// the middle of its top, its first tetrahedron's corners every other corner, was
    /// measured against the tetrahedron's face along the top's diagonal alone, passed by
    /// and the box made, where in place it was refused (the audit of 2026-12-06, batch 8a).
    fn passedAtBand(self: *const Quickhull, allocator: std.mem.Allocator) error{OutOfMemory}!?canonical.Comparison {
        if (self.near.count() == 0) return null;
        const used = try allocator.alloc(bool, self.points.len);
        defer allocator.free(used);
        @memset(used, false);
        for (self.half_edges.items) |he| {
            if (!self.faces.items[he.face].disabled) used[he.end] = true;
        }
        var it = self.near.iterator(.{});
        while (it.next()) |i| {
            if (used[i]) continue;
            const p = self.points[i];
            var tally: canonical.Tally = .{};
            for (self.faces.items, 0..) |f, fi| {
                if (!f.disabled) tally.add(self.heightCmp(@intCast(fi), p));
            }
            switch (tally.verdict()) {
                .at_tolerance => |cmp| return cmp,
                .same, .apart => {},
            }
        }
        return null;
    }

    /// The hull's triangles, corners counter-clockwise seen from outside, each with the
    /// plane of its face of the hull.
    pub fn triangles(self: *const Quickhull, allocator: std.mem.Allocator) error{OutOfMemory}![]Triangle {
        var out = std.ArrayList(Triangle).empty;
        errdefer out.deinit(allocator);
        for (self.faces.items, 0..) |f, i| {
            if (f.disabled) continue;
            try out.append(allocator, .{ .corners = self.cornersOf(@intCast(i)), .face = f.plane, .normal = self.faces.items[f.plane].through.normal, .on = self.faces.items[f.plane].through.on });
        }
        return out.toOwnedSlice(allocator);
    }
};

/// The convex hull of `points` as a solid, every decision of sameness the interner's (D28:
/// decided once): the hull of the points as given (an exact copy once, nothing welded
/// before it: welded one at a time, each to the first kept within the zone, its corner
/// stood where the first listed of points within the zone of each other stood, the audit
/// of order and direction, 2026-12-10), its corners alone interned, each farther than the
/// zone from the hull of the rest and so from every other corner, each of
/// quickhull's faces of the hull given the plane record for its plane (`Quickhull.merge`,
/// which chooses only the plane a face asks the interner for, a plane of the hull's, never
/// a sliver's own), asked for once holding all the face's corners, and its sense, which
/// each of its triangles takes, the triangles of one record and sense joined side to side one
/// face, bounded by their boundary (no fans: a face may be merged across a crease within the
/// zone and so not convex; two faces may share one record, meeting at a point or not at
/// all), and a boundary point between two of the hull's faces on the line of
/// its neighbours there, within the tolerance, dropped from both (a point quickhull kept
/// on an edge of the hull). The hull's own coplanarity test grouped a flat tetrahedron's
/// upper faces, 1.5e-5 apart at their far corners, as one, while the interner gave them
/// two records: its fans did not sew (2026-11-14). Asked for by each triangle holding its
/// own corners, the middle of a face's three triangles, its corners within the zone of a
/// neighbouring face's plane where the face's other two were not (1.07 and 1.29 zones
/// under it), took that face's record: the face was two triangles meeting at a point,
/// refused as a face touching itself (`singular_vertex`; points by a box's bottom edge,
/// 3 random runs in 3,000, 2026-12-09). Fewer than four points, or all of them within the
/// zone of one plane, is `error.Degenerate`.
pub fn hull(allocator: std.mem.Allocator, tol: Tolerance, points: []const Vec3, diag: *Diagnostics) Error!Body {
    return hullOf(allocator, tol, points, &.{}, diag);
}

/// The hull of `points` as `hull` makes it, each corner keeping what its point was computed at,
/// `computed_at` by point (`types.Vertex.computed_at`): the corners of bodies. Empty, every point
/// is given.
pub fn hullOf(allocator: std.mem.Allocator, tol: Tolerance, points: []const Vec3, computed_at: []const f64, diag: *Diagnostics) Error!Body {
    std.debug.assert(computed_at.len == 0 or computed_at.len == points.len);
    try diagnostics.input.nonEmpty(diag, "points", points.len);
    for (points) |p| for (p) |c| try diagnostics.input.finite(diag, "a point", c);
    try diagnostics.input.scale(diag, canonical.largestCoordinate(points), tol);
    var b = try primitives.Builder.init(allocator, tol, .solid, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    // A hull thinner than the intersection tolerance somewhere (its points between the zone
    // and the tolerance of one plane: faces their own records, lying on each other) is
    // refused as any made solid is (`Builder.finish`, `overlap.refuseMade`)
    b.made = "faces of the hull, within its features nearer than the minimum feature size,";

    // The points as given, an exact copy once; never welded before the hull is found:
    // welded one at a time, the first kept, a box's corner and points 0.6 and 1.2 zones
    // beyond it took the corner at whichever came first (the audit of order and
    // direction, 2026-12-10). The corners quickhull takes lie farther than the zone from
    // the hull of the rest, so apart from each other, and only they are interned
    var kept: std.ArrayList(Vec3) = .empty;
    defer kept.deinit(allocator);
    // What each kept point was computed at, of its copies the largest; empty where all are given
    var kept_at: std.ArrayList(f64) = .empty;
    defer kept_at.deinit(allocator);
    var seen: std.AutoHashMapUnmanaged([3]u64, u32) = .empty;
    defer seen.deinit(allocator);
    for (points, 0..) |p, i| {
        // −0 and +0 one coordinate
        const at: Vec3 = .{ p[0] + 0.0, p[1] + 0.0, p[2] + 0.0 };
        const slot = try seen.getOrPut(allocator, @bitCast(at));
        if (slot.found_existing) {
            if (computed_at.len != 0) kept_at.items[slot.value_ptr.*] = @max(kept_at.items[slot.value_ptr.*], computed_at[i]);
            continue;
        }
        slot.value_ptr.* = @intCast(kept.items.len);
        try kept.append(allocator, p);
        if (computed_at.len != 0) try kept_at.append(allocator, computed_at[i]);
    }
    var qh = Quickhull.init(allocator, kept.items, if (kept_at.items.len == 0) 0 else std.mem.max(f64, kept_at.items), tol);
    defer qh.deinit();
    qh.build() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Degenerate => return flat(diag, points.len),
        error.Open => return diag.fail(error.NotValid, .{ .code = .open_edge_in_closed_shell, .label = "the hull's surface, a fault of the hull's own" }),
    };
    // A corner the hull took, or a face it replaced, by a height the zone to rounding; or
    // a point it passed by the zone from one of its faces to rounding
    if (qh.shaped_at_band orelse try qh.passedAtBand(allocator)) |cmp| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a point within the zone of a face of the hull or outside it, the zone to rounding", .measured = cmp.measured, .threshold = cmp.limit });
    const tris = try qh.triangles(allocator);
    defer allocator.free(tris);

    // Each face of the hull's corners, its triangles' in turn: `holds[at[f]..at[f + 1]]`
    const at = try allocator.alloc(u32, qh.faces.items.len + 1);
    defer allocator.free(at);
    @memset(at, 0);
    for (tris) |tri| at[tri.face + 1] += 3;
    for (at[1..], at[0 .. at.len - 1]) |*a, before| a.* += before;
    const holds = try allocator.alloc(Vec3, 3 * tris.len);
    defer allocator.free(holds);
    const filled = try allocator.dupe(u32, at[0 .. at.len - 1]);
    defer allocator.free(filled);
    for (tris) |tri| for (tri.corners) |c| {
        holds[filled[tri.face]] = kept.items[c];
        filled[tri.face] += 1;
    };
    // Each face of the hull asks for its plane once, holding all its corners, the faces
    // decided together as a set (`Builder.decidePlanes`: asked face by face, the first
    // kept took a later face it held, in quickhull's order); its record and sense are its
    // group, which each of its triangles takes
    {
        var asks: std.ArrayList(intern_set.Face) = .empty;
        defer asks.deinit(allocator);
        const asked = try allocator.alloc(bool, qh.faces.items.len);
        defer allocator.free(asked);
        @memset(asked, false);
        for (tris) |tri| {
            if (asked[tri.face]) continue;
            const t = tri.corners;
            const p0 = kept.items[t[0]];
            const p1 = kept.items[t[1]];
            asked[tri.face] = true;
            const x = vec.normalized(vec.sub(p1, p0)).?;
            try asks.append(allocator, .{ .frame = geometry.Frame.init(tri.on, x, tri.normal), .holds = holds[at[tri.face]..at[tri.face + 1]] });
        }
        try b.decidePlanes(asks.items);
    }
    var groups: std.AutoArrayHashMapUnmanaged(Group, f64) = .empty;
    defer groups.deinit(allocator);
    const group_of = try allocator.alloc(u32, tris.len);
    defer allocator.free(group_of);
    const face_group = try allocator.alloc(u32, qh.faces.items.len);
    defer allocator.free(face_group);
    @memset(face_group, NONE);
    for (tris, group_of) |tri, *g| {
        const t = tri.corners;
        const p0 = kept.items[t[0]];
        const p1 = kept.items[t[1]];
        if (face_group[tri.face] == NONE) {
            const x = vec.normalized(vec.sub(p1, p0)).?;
            const facing = try b.facingPlane(geometry.Frame.init(tri.on, x, tri.normal), holds[at[tri.face]..at[tri.face + 1]]);
            const entry = try groups.getOrPut(allocator, .{ .plane = facing.surface.index, .same_sense = facing.same_sense });
            entry.value_ptr.* = if (entry.found_existing) @max(entry.value_ptr.*, facing.off) else facing.off;
            face_group[tri.face] = @intCast(entry.index);
        }
        g.* = face_group[tri.face];
    }
    // All within the zone of one plane: no solid
    var one_plane = true;
    for (groups.keys()) |key| one_plane = one_plane and key.plane == groups.keys()[0].plane;
    if (one_plane) return flat(diag, points.len);

    // Each side's triangle, and the faces: a group's triangles joined side to side. A top
    // bowed by about the zone came to three of quickhull's faces, the middle one with a
    // record of its own, the interner giving the other two, which met at a point alone,
    // one: taken as one face it touched itself there, refused (`singular_vertex`; points
    // about a drum's rim, 26 sets of 48 in 1,000, the review of 2026-12-27)
    var sides: std.AutoHashMapUnmanaged([2]u32, u32) = .empty;
    defer sides.deinit(allocator);
    for (tris, 0..) |tri, i| for (0..3) |k| try sides.put(allocator, .{ tri.corners[k], tri.corners[(k + 1) % 3] }, @intCast(i));
    var faces: std.ArrayList(Group) = .empty;
    defer faces.deinit(allocator);
    const face_of = try allocator.alloc(u32, tris.len);
    defer allocator.free(face_of);
    @memset(face_of, NONE);
    var reached: std.ArrayList(u32) = .empty;
    defer reached.deinit(allocator);
    for (group_of, 0..) |g, first| {
        if (face_of[first] != NONE) continue;
        face_of[first] = @intCast(faces.items.len);
        try reached.append(allocator, @intCast(first));
        while (reached.pop()) |i| {
            const c = tris[i].corners;
            for (0..3) |k| {
                const across = sides.get(.{ c[(k + 1) % 3], c[k] }) orelse continue;
                if (face_of[across] != NONE or group_of[across] != g) continue;
                face_of[across] = face_of[first];
                try reached.append(allocator, across);
            }
        }
        try faces.append(allocator, groups.keys()[g]);
    }
    // Each face's boundary: its triangles' sides whose reverse is not in it
    var boundary: std.ArrayList(Side) = .empty;
    defer boundary.deinit(allocator);
    for (tris, face_of) |tri, g| for (0..3) |k| {
        const a = tri.corners[k];
        const c = tri.corners[(k + 1) % 3];
        if (sides.get(.{ c, a })) |across| if (face_of[across] == g) continue;
        try boundary.append(allocator, .{ .from = a, .to = c, .face = g });
    };
    const drop = try straightThrough(allocator, &b, kept.items, boundary.items, diag);
    defer allocator.free(drop);

    // Each face's cycles, the dropped points passed over, as faces
    const vertex_of = try allocator.alloc(types.VertexIndex, kept.items.len);
    defer allocator.free(vertex_of);
    @memset(vertex_of, .none);
    var corner_of: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer corner_of.deinit(allocator);
    var specs: std.ArrayList(sew.FaceSpec) = .empty;
    defer specs.deinit(allocator);
    var loop_specs: std.ArrayList(sew.LoopSpec) = .empty;
    defer loop_specs.deinit(allocator);
    var edge_specs: std.ArrayList(sew.EdgeSpec) = .empty;
    defer edge_specs.deinit(allocator);
    // The faces' loops as ranges of `edge_specs`, set once it no longer grows
    var loop_ranges: std.ArrayList([2]u32) = .empty;
    defer loop_ranges.deinit(allocator);
    var face_loops: std.ArrayList([2]u32) = .empty;
    defer face_loops.deinit(allocator);
    var next: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer next.deinit(allocator);
    var cycle: std.ArrayList(u32) = .empty;
    defer cycle.deinit(allocator);
    var cycles: std.ArrayList([2]u32) = .empty;
    defer cycles.deinit(allocator);
    var points_of: std.ArrayList(u32) = .empty;
    defer points_of.deinit(allocator);
    for (faces.items, 0..) |key, g| {
        // The face's boundary as a successor map; a point with two successors is a face
        // touching itself
        next.clearRetainingCapacity();
        for (boundary.items) |s| {
            if (s.face != g) continue;
            if ((try next.getOrPut(allocator, s.from)).found_existing) return diag.fail(error.Degenerate, .{ .code = .singular_vertex, .label = "a face of the hull touching itself" });
            next.putAssumeCapacity(s.from, s.to);
        }
        // Its cycles, from the lowest point not yet used, without the dropped points
        cycles.clearRetainingCapacity();
        points_of.clearRetainingCapacity();
        var starts: std.ArrayList(u32) = .empty;
        defer starts.deinit(allocator);
        var it = next.keyIterator();
        while (it.next()) |k| try starts.append(allocator, k.*);
        std.mem.sort(u32, starts.items, {}, std.sort.asc(u32));
        for (starts.items) |start| {
            if (drop[start] or next.get(start) == null) continue;
            cycle.clearRetainingCapacity();
            var v = start;
            const most = next.count();
            var steps: usize = 0;
            while (steps <= most) : (steps += 1) {
                if (!drop[v]) try cycle.append(allocator, v);
                const w = next.fetchRemove(v) orelse break;
                v = w.value;
                if (v == start) break;
            }
            if (v != start or cycle.items.len < 3) return diag.fail(error.Degenerate, .{ .code = .loop_not_closed, .label = "a face of the hull" });
            try cycles.append(allocator, .{ @intCast(points_of.items.len), @intCast(cycle.items.len) });
            try points_of.appendSlice(allocator, cycle.items);
        }
        // The outer cycle first: the one of the largest area about the face's outward normal
        const plane = b.body.geometry.planes.items[key.plane];
        const outward = plane.outward(key.same_sense);
        var outer: usize = 0;
        var largest = -std.math.inf(f64);
        for (cycles.items, 0..) |range, ci| {
            const area = vectorArea(kept.items, points_of.items[range[0]..][0..range[1]], outward);
            if (area > largest) {
                largest = area;
                outer = ci;
            }
        }
        std.mem.swap([2]u32, &cycles.items[0], &cycles.items[outer]);
        const first_loop: u32 = @intCast(loop_ranges.items.len);
        for (cycles.items) |range| {
            const ring = points_of.items[range[0]..][0..range[1]];
            const first_edge: u32 = @intCast(edge_specs.items.len);
            for (ring, 0..) |a, i| {
                const c = ring[(i + 1) % ring.len];
                for ([_]u32{ a, c }) |q| {
                    if (vertex_of[q] == .none) vertex_of[q] = try cornerVertex(allocator, &b, &corner_of, kept.items[q], if (kept_at.items.len == 0) 0 else kept_at.items[q]);
                }
                try edge_specs.append(allocator, try b.straight(vertex_of[a], vertex_of[c]));
            }
            try loop_ranges.append(allocator, .{ first_edge, @intCast(ring.len) });
        }
        try face_loops.append(allocator, .{ first_loop, @intCast(cycles.items.len) });
        var uv = geometry.Box2.empty;
        for (points_of.items) |q| {
            const l = plane.frame.toLocal(kept.items[q]);
            uv.grow(.{ l[0], l[1] });
        }
        try specs.append(allocator, .{ .surface = geometry.SurfaceRef.of(.plane, key.plane), .same_sense = key.same_sense, .loops = &.{}, .uv_box = uv, .off = groups.get(key).? });
    }
    for (loop_ranges.items) |range| try loop_specs.append(allocator, .{ .edges = edge_specs.items[range[0]..][0..range[1]] });
    for (specs.items, face_loops.items) |*spec, range| spec.loops = loop_specs.items[range[0]..][0..range[1]];
    return b.finish(specs.items, .outer);
}

/// What the triangles of a face have in common: the plane record they were given, and their
/// sense on it. Those joined side to side are one face.
const Group = struct { plane: u32, same_sense: bool };

/// A side of a face's boundary, from point `from` to `to` (indices of the points), the way
/// the face's triangles run it.
const Side = struct { from: u32, to: u32, face: u32 };

/// Which points lie on a straight run of the hull's boundary, to be dropped from both of
/// its faces: a point on exactly two boundary sides, one into it and one out of it in each
/// face it bounds, whose neighbours there and it lie on one line within the tolerance (the
/// interner's rule for lines, `canonical.sameLine`; at it to rounding, refused, D27).
fn straightThrough(allocator: std.mem.Allocator, b: *primitives.Builder, kept: []const Vec3, boundary: []const Side, diag: *Diagnostics) Error![]bool {
    const drop = try allocator.alloc(bool, kept.len);
    errdefer allocator.free(drop);
    @memset(drop, false);
    // Each point's neighbours along the boundary, either way
    var neighbours: std.AutoHashMapUnmanaged(u32, [3]u32) = .empty;
    defer neighbours.deinit(allocator);
    for (boundary) |s| for ([_][2]u32{ .{ s.from, s.to }, .{ s.to, s.from } }) |pair| {
        const entry = try neighbours.getOrPut(allocator, pair[0]);
        if (!entry.found_existing) entry.value_ptr.* = .{ NONE, NONE, NONE };
        const list = entry.value_ptr;
        if (list[0] == pair[1] or list[1] == pair[1]) continue;
        if (list[0] == NONE) list[0] = pair[1] else if (list[1] == NONE) list[1] = pair[1] else list[2] = pair[1];
    };
    var it = neighbours.iterator();
    while (it.next()) |entry| {
        const list = entry.value_ptr.*;
        if (list[1] == NONE or list[2] != NONE) continue;
        const p = kept[entry.key_ptr.*];
        const a = kept[list[0]];
        const c = kept[list[1]];
        const line = curves.Line.through(a, c) orelse continue;
        const item = curves.Line.through(a, p) orelse continue;
        switch (canonical.verdict(&canonical.sameLine(line, item, a, a, p, b.body.tol))) {
            .same => drop[entry.key_ptr.*] = true,
            .apart => {},
            .at_tolerance => |cmp| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .label = "a point of the hull on the line of its neighbours or not, the tolerance to rounding", .measured = cmp.measured, .threshold = cmp.limit }),
        }
    }
    return drop;
}

/// The area of the polygon `ring` (indices of `points`) about `normal`, from its first corner.
fn vectorArea(points: []const Vec3, ring: []const u32, normal: Vec3) f64 {
    var twice = vec.ZERO3;
    const from = points[ring[0]];
    for (ring[1 .. ring.len - 1], ring[2..]) |p, q| twice = vec.add(twice, vec.cross(vec.sub(points[p], from), vec.sub(points[q], from)));
    return vec.dot(twice, normal) / 2;
}

fn flat(diag: *Diagnostics, count: usize) Error {
    return diag.fail(error.Degenerate, .{ .code = .empty_input, .label = "the hull: fewer than four points off one plane", .measured = @floatFromInt(count) });
}
