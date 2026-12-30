//! The boolean's first phase (docs/architecture.md §7.4 steps 0–2, KNOWLEDGE §7; OCCT's
//! `BOPAlgo_PaveFiller`): every place two planar solids touch, found once, in order of
//! dimension, before any face is split. Its tables are the next phase's input:
//!
//! - the merged vertices: both operands' vertices, a vertex of `b` within the
//!   intersection tolerance of one of `a` merged with it (the two points' enclosing ball:
//!   its centre, its radius the vertex's gap), then the points where an edge crosses an
//!   edge or a face of the other operand, each welded to a merged vertex within the
//!   tolerance when there is one;
//! - each edge's paves: the merged vertices on it in order from its start to its end, its
//!   own ends among them (its pave blocks are the pieces between consecutive paves; a
//!   piece both operands have, two collinear edges overlapping, is the same pair of
//!   vertices in both, a common block);
//! - each merged vertex's faces: the faces of both operands whose closure it lies on;
//! - each face's section segments: the pieces of the other operand's faces lying in it,
//!   as pairs of merged vertices, which the imprint adds to the face;
//! - the pairs of faces lying in one plane, whose coincident parts the classification
//!   decides by their normals.
//!
//! The order is OCCT's: vertex–vertex, vertex–edge, edge–edge, vertex–face, edge–face,
//! then face–face. A point made by edge–edge or edge–face is tried against every edge
//! of both operands (the lower stages again), so a crossing on a third edge splits it too.
//! Face–face makes no point: two faces of crossing planes share a set of their line whose
//! ends are where one face's boundary crosses the other face, all of which the earlier
//! stages made; the merged vertices both faces lie on are sorted along the line and each
//! gap between two is kept when its middle lies in both faces (§9.1's planar meet, on the
//! merged vertices). Planar faces with straight edges only (curved operands are M5's).
//!
//! Where one operand comes within the tolerance of two of the other's features that do not
//! meet there, no decision of the tolerance is consistent (the minimum feature size,
//! architecture §3), and the paves refuse it (`below_feature_size`): at a merged vertex,
//! within reach of two faces that meet nowhere near it (`featureSize`); and at a face, two
//! faces of the other operand in its plane but not in one (`coplanarTogether`), two
//! pieces they leave on it within the tolerance of each other in its plane away from where
//! the paves joined them, or one within it of the face's own boundary there
//! (`sectionsApart`), and two faces of the other facing apart and parallel
//! to it, both within the tolerance of one point of it, whether they meet or not (a thin
//! feature or a knife edge it lies along, `sandwiched`); and at two faces of the operands
//! parallel within the angular tolerance and not in one plane, the line of the merged
//! vertices both hold, within the tolerance of both planes where they are farther than it
//! from each other (`hingedWithin`). Two features of one operand nearer than twice the
//! tolerance where they do not meet are refused before the paves (`pipeline.featureSize`);
//! these are what the operands bring about together past that: a merged vertex reaches by
//! its gap too (up to the zone), and a face of one operand probes the other's pair, two
//! faces meeting at an edge among them.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const check = @import("../topology/check.zig");
const canonical = @import("../geometry/canonical.zig");
const scan = @import("../spatial/scan.zig");
const curves = @import("../geometry/curves.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const grid = @import("../spatial/grid.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const bbox = @import("../topology/bbox.zig");
const in_face = @import("../query/in_face.zig");
const face_edges = @import("../query/face_edges.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const pointBefore = planar_faces.pointBefore;
const overlap = @import("../query/overlap.zig");
const incidence = @import("../geometry/incidence.zig");
const curve_surface = @import("../intersect/curve_surface.zig");
const predicates = @import("../math/predicates.zig");
const work = @import("../work.zig");
const Body = body_mod.Body;
const Box3 = geometry.Box3;
const Bvh = bvh_mod.Bvh;
const Frame = geometry.Frame;
const Plane = curve_surface.Plane;
const Verdict = canonical.Verdict;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The most corners a convex polygon clipped for `Filler.sandwiched` holds: a box clipped
/// by four half-planes and three triangles' nine, each adding a corner at most.
const MAX_CLIPPED = 64;
/// How many intersection tolerances apart two parallel faces of the operands may lie for
/// the warning that the result will have faces that thin.
const NEARLY_COPLANAR: f64 = 100;
/// How many times the farthest a point may be from an edge and on it `Paves.misread` passes
/// points over at.
const BESIDE: f64 = 2;

/// No merged vertex.
pub const NONE: u32 = std.math.maxInt(u32);

/// Where a boolean is: the interference classes of this phase in their order, then the
/// later phases. A refusal is reported with the stage it came from (the result report's
/// `failed_in`), and the findings of this phase name their class in their label.
pub const Stage = enum {
    /// The operands' own checks (solids, planar faces), before any interference.
    operands,
    vertex_vertex,
    vertex_edge,
    edge_edge,
    vertex_face,
    edge_face,
    face_face,
    imprint,
    classify,
    assemble,
    simplify,
    check,
};

/// How far `runThrough` goes: every class, or until each edge's paves are final.
const Through = enum { all, edge_paves };

/// The interference classes, in the order they run (OCCT's): what each pave, merge,
/// incidence or section is found by.
pub const INTERFERENCES = [_]Stage{ .vertex_vertex, .vertex_edge, .edge_edge, .vertex_face, .edge_face, .face_face };

/// The index of interference class `stage` in `INTERFERENCES`.
fn interferenceIndex(stage: Stage) usize {
    return for (INTERFERENCES, 0..) |s, i| {
        if (s == stage) break i;
    } else unreachable;
}

/// A face of an operand: 0 for `a`, 1 for `b`.
pub const FaceRef = struct {
    operand: u1,
    face: u32,

    fn lessThan(x: FaceRef, y: FaceRef) bool {
        return x.operand < y.operand or (x.operand == y.operand and x.face < y.face);
    }
};

/// A merged vertex on an edge, at `s` from its start (0) to its end (1).
pub const Pave = struct {
    vertex: u32,
    s: f64,

    fn lessThan(_: void, x: Pave, y: Pave) bool {
        return x.s < y.s;
    }
};

/// A piece both operands' edges have: its merged vertices (the smaller first), and the
/// edge of `a` and the edge of `b` it is a piece of.
pub const CommonBlock = struct {
    vertices: [2]u32,
    edges: [2]u32,
};

/// A merged vertex strictly inside face `face` of `operand`.
pub const Touch = struct {
    operand: u1,
    face: u32,
    vertex: u32,

    fn lessThan(_: void, x: Touch, y: Touch) bool {
        if (x.operand != y.operand) return x.operand < y.operand;
        if (x.face != y.face) return x.face < y.face;
        return x.vertex < y.vertex;
    }
};

/// A merged vertex lying on a face.
const Incidence = struct {
    face: FaceRef,
    vertex: u32,

    fn lessThan(_: void, x: Incidence, y: Incidence) bool {
        if (x.face.operand != y.face.operand or x.face.face != y.face.face) return x.face.lessThan(y.face);
        return x.vertex < y.vertex;
    }

    /// Whether sorted `items` hold `key`.
    fn in(items: []const Incidence, key: Incidence) bool {
        var lo: usize = 0;
        var hi: usize = items.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (lessThan({}, items[mid], key)) lo = mid + 1 else hi = mid;
        }
        return lo < items.len and !lessThan({}, key, items[lo]);
    }
};

/// The merged vertices the paves put on one face (`Paves.onFaceOf`).
pub const OnFace = struct {
    items: []const Incidence,

    /// Whether the paves put merged vertex `v` on the face (`Paves.onFace`).
    pub fn has(self: OnFace, v: u32) bool {
        if (self.items.len == 0) return false;
        return Incidence.in(self.items, .{ .face = self.items[0].face, .vertex = v });
    }
};

/// A face's boundary as the paves read it, found once a face (`Filler.rimOf`): the
/// questions a boolean asks of one face for many vertices and pieces (is an edge, a corner
/// the face's; where in the walk of its loops an edge comes) each answered by a search,
/// not a walk of the face's loops, which a face of many edges asked about each of its
/// vertices made quadratic (the complexity guards, 2026-12-07: the union of two prisms'
/// walks 9.7 times for four times the sides).
const Rim = struct {
    /// The edges its loops run along, sorted (an edge twice when both its coedges are the
    /// face's), and the place of each's coedge in the walk of the face's loops, the
    /// face's first coedge 0 (an edge twice, its earlier place first).
    edges: []u32 = &.{},
    places: []u32 = &.{},
    /// Its corners: the starts of its coedges and the vertices of its loops without edges,
    /// sorted.
    corners: []u32 = &.{},
    /// The vertices of its loops without edges.
    lone: []types.VertexIndex = &.{},

    fn deinit(self: *Rim, allocator: std.mem.Allocator) void {
        allocator.free(self.edges);
        allocator.free(self.places);
        allocator.free(self.corners);
        allocator.free(self.lone);
    }

    fn has(self: Rim, e: u32) bool {
        return std.sort.binarySearch(u32, self.edges, e, orderU32) != null;
    }

    /// Edge `e`'s first place in the walk of the face's loops, null for an edge not the
    /// face's.
    fn place(self: Rim, e: u32) ?u32 {
        const i = std.sort.lowerBound(u32, self.edges, e, orderU32);
        return if (i < self.edges.len and self.edges[i] == e) self.places[i] else null;
    }

    /// Whether vertex `v` is a corner of the face (its loops' starts and lone vertices).
    fn hasCorner(self: Rim, v: types.VertexIndex) bool {
        return std.sort.binarySearch(u32, self.corners, @backingInt(v), orderU32) != null;
    }
};

/// An edge whose paves a merged vertex is among (`Filler.paved`), the next of that
/// vertex's after it.
const Paved = struct {
    operand: u1,
    edge: u32,
    next: u32,
};

/// Each merged vertex's vertices of one operand (the inverse of `Paves.vertex_of`), for
/// `Filler.featureSize`: `vertices[first[m]..first[m + 1]]` merged into `m`, in index order.
const Members = struct {
    first: []u32 = &.{},
    vertices: []types.VertexIndex = &.{},

    fn init(allocator: std.mem.Allocator, vertex_of: []const u32, merged: usize) Error!Members {
        const first = try allocator.alloc(u32, merged + 1);
        errdefer allocator.free(first);
        @memset(first, 0);
        for (vertex_of) |m| if (m != NONE) {
            first[m + 1] += 1;
        };
        for (1..first.len) |i| first[i] += first[i - 1];
        const vertices = try allocator.alloc(types.VertexIndex, first[merged]);
        errdefer allocator.free(vertices);
        const next = try allocator.dupe(u32, first[0..merged]);
        defer allocator.free(next);
        for (vertex_of, 0..) |m, v| if (m != NONE) {
            vertices[next[m]] = types.VertexIndex.of(v);
            next[m] += 1;
        };
        return .{ .first = first, .vertices = vertices };
    }

    fn deinit(self: *Members, allocator: std.mem.Allocator) void {
        allocator.free(self.first);
        allocator.free(self.vertices);
    }

    fn of(self: *const Members, m: u32) []const types.VertexIndex {
        if (m + 1 >= self.first.len) return &.{};
        return self.vertices[self.first[m]..self.first[m + 1]];
    }
};

/// A face's pave blocks in its plane, for the questions of a block of the other operand
/// against them (`Filler.crossesInPlane`, `Filler.apartInPlane`), built once a face
/// (`Filler.inPlaneOf`) once the paves are all found: each block's ends and their points in
/// the face's frame, in the order of the walk of the face's loops (an edge the face has
/// twice at its first place: its blocks the second time are asked the same and decide
/// nothing new), and a tree over their boxes grown by the farthest two blocks meet (the
/// tolerance and the block's edge's gap) and D27's band past it, the band a search reaches
/// beyond a limit (`incidence.Decider.band`). The blocks a query box finds, in that order,
/// are the ones a walk of every block finds near; the rest are apart.
const InPlane = struct {
    frame: Frame,
    blocks: []Block,
    tree: Bvh,
    /// The paves there were when it was built (`Filler.paves_added`), which no later
    /// question may see grown.
    paves: usize,

    const Block = struct { edge: types.EdgeIndex, ends: [2]u32, at: [2]Vec2 };

    fn deinit(self: *InPlane, allocator: std.mem.Allocator) void {
        allocator.free(self.blocks);
        self.tree.deinit(allocator);
    }

    /// The blocks whose boxes the box of the points `a` and `b` grown by `grow` meets, in
    /// order, in `out`.
    fn near(self: *const InPlane, allocator: std.mem.Allocator, a: Vec2, b: Vec2, grow: f64, out: *std.ArrayList(u32)) Error!void {
        const Collect = struct {
            allocator: std.mem.Allocator,
            out: *std.ArrayList(u32),
            failed: bool = false,
            fn visit(c: *@This(), item: u32) bool {
                c.out.append(c.allocator, item) catch {
                    c.failed = true;
                    return false;
                };
                return true;
            }
        };
        out.clearRetainingCapacity();
        var box = Box3.ofPoint(.{ a[0], a[1], 0 });
        box.grow(.{ b[0], b[1], 0 });
        var collect: Collect = .{ .allocator = allocator, .out = out };
        self.tree.query(box.inflated(grow), &collect, Collect.visit);
        if (collect.failed) return error.OutOfMemory;
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    }
};

/// The scratch of `Filler.sandwiched`: a face's triangles and two others', in its plane.
const Sandwich = struct {
    f: std.ArrayList([3]Vec2) = .empty,
    g1: std.ArrayList([3]Vec2) = .empty,
    g2: std.ArrayList([3]Vec2) = .empty,

    fn deinit(self: *Sandwich, allocator: std.mem.Allocator) void {
        self.f.deinit(allocator);
        self.g1.deinit(allocator);
        self.g2.deinit(allocator);
    }
};

/// A convex polygon in a plane, counter-clockwise, clipped by half-planes (Sutherland and
/// Hodgman).
const Convex = struct {
    points: [MAX_CLIPPED]Vec2 = undefined,
    len: usize = 0,

    /// The part where `n · q ≤ c`.
    fn clip(self: Convex, n: Vec2, c: f64) Convex {
        var out: Convex = .{};
        for (0..self.len) |i| {
            const a = self.points[i];
            const b = self.points[(i + 1) % self.len];
            const sa = c - vec.dot2(n, a);
            const sb = c - vec.dot2(n, b);
            if (sa >= 0) out.push(a);
            if ((sa >= 0) != (sb >= 0)) out.push(vec.addScaled2(a, vec.sub2(b, a), sa / (sa - sb)));
        }
        return out;
    }

    /// The part inside triangle `t` (counter-clockwise): left of each of its sides.
    fn clipTriangle(self: Convex, t: [3]Vec2) Convex {
        var out = self;
        for (0..3) |i| {
            const a = t[i];
            const d = vec.sub2(t[(i + 1) % 3], a);
            const n: Vec2 = .{ d[1], -d[0] };
            out = out.clip(n, vec.dot2(n, a));
        }
        return out;
    }

    fn push(self: *Convex, q: Vec2) void {
        std.debug.assert(self.len < MAX_CLIPPED);
        self.points[self.len] = q;
        self.len += 1;
    }

    /// Its area, about its first corner.
    fn area(self: Convex) f64 {
        if (self.len < 3) return 0;
        var twice: f64 = 0;
        for (1..self.len - 1) |i| twice += vec.cross2(vec.sub2(self.points[i], self.points[0]), vec.sub2(self.points[i + 1], self.points[0]));
        return twice / 2;
    }

    /// How wide it is: its area over half its perimeter, a strip's width (the measure the
    /// checker holds a face's against the zone, `check`'s slivers); 0 for none.
    fn width(self: Convex) f64 {
        const a = self.area();
        if (!(a > 0)) return 0;
        var around: f64 = 0;
        for (0..self.len) |i| around += vec.length2(vec.sub2(self.points[(i + 1) % self.len], self.points[i]));
        return a / (around / 2);
    }
};

/// `Filler.knifeBlocks`'s scratch: each face's spans of a block's feet inside it, and the
/// ends of the stretches within both.
const Stretch = struct {
    within: [2]std.ArrayList([2]f64) = .{ .empty, .empty },
    ends: std.ArrayList(f64) = .empty,

    fn deinit(self: *Stretch, allocator: std.mem.Allocator) void {
        for (&self.within) |*list| list.deinit(allocator);
        self.ends.deinit(allocator);
    }
};

/// How a pave block of one face runs against a face of the other operand in one plane
/// with it, by its ends (`Filler.passesOut`): out of it from strictly inside it, out of it
/// from its boundary, or neither.
const Passes = enum { no, from_inside, from_boundary };

/// The faces of one operand whose grown boxes hold a point, from its face tree: at most
/// as many as `items` holds, a query that fills it being refused (`limit_exceeded`).
const NearFaces = struct {
    items: [64]u32 = undefined,
    count: usize = 0,

    fn visit(c: *NearFaces, item: u32) bool {
        if (c.count == c.items.len) return false;
        c.items[c.count] = item;
        c.count += 1;
        return true;
    }
};

/// An edge or a face of operand `k`: what made an intersection point (`Filler.weld`).
const Feature = union(enum) {
    edge: struct { k: usize, e: types.EdgeIndex },
    face: struct { k: usize, f: types.FaceIndex },

    fn operand(self: Feature) usize {
        return switch (self) {
            inline else => |x| x.k,
        };
    }

    fn entity(self: Feature) diagnostics.EntityRef {
        return switch (self) {
            .edge => |x| .of(.edge, @backingInt(x.e)),
            .face => |x| .of(.face, @backingInt(x.f)),
        };
    }
};

/// A merged vertex on an edge of an operand by the one "on" that the paves left without a
/// pave there (`Paves.misread`): its readings, the segment's and the line's, against its
/// reach and the edge's gap, and whether they put it there at the reach to rounding (a pair
/// the paves refuse when they ask it, D27).
pub const Misread = struct { vertex: u32, operand: u1, edge: types.EdgeIndex, segment: f64, line: f64, reach: f64, edge_gap: f64, at_tolerance: bool };

pub const Paves = struct {
    allocator: std.mem.Allocator,
    tol: Tolerance,
    operands: [2]*const Body,
    /// The merged vertices: their points, gaps, and which operands' vertices they hold
    /// (bit 0: `a`'s, bit 1: `b`'s; none for a crossing point).
    points: std.ArrayList(Vec3) = .empty,
    gaps: std.ArrayList(f64) = .empty,
    /// Each merged vertex's largest distance from an operand's edge it is a pave of, a face
    /// it was found on, or a section line it ends a segment of: how far the result's vertex
    /// may be from the geometry it is put on (the report's `max_gap` takes it, with the
    /// balls' gaps).
    reach: std.ArrayList(f64) = .empty,
    owners: std.ArrayList(u2) = .empty,
    /// The merged vertices in a grid, for `joinedVertex`'s search (`cellsFor`).
    cells: grid.Grid,
    /// The decisions of "on" at the tolerance, for coordinates the operands' size
    /// (`geometry/incidence.zig`): a distance within rounding of its limit is the limit to
    /// rounding, which one computation finds within it and another beyond (the solids
    /// fuzzer's finds of 2026-11-13, an operand moved by the tolerance exactly), refused
    /// (`Filler.within`, `at_tolerance`).
    decide: incidence.Decider,
    /// The widest band of those decisions: what a search reaches beyond a limit.
    rounding: f64,
    /// Each operand's vertex as a merged vertex (`NONE` for a tombstone).
    vertex_of: [2][]u32 = .{ &.{}, &.{} },
    /// Each operand's edge's paves, by `s`, its ends first and last.
    edge_paves: [2][]std.ArrayList(Pave) = .{ &.{}, &.{} },
    /// The faces of both operands each merged vertex lies on, as sorted pairs.
    incidences: std.ArrayList(Incidence) = .empty,
    /// Of those, the ones on a face's boundary (a pave of one of its edges), sorted: what
    /// the paves decided lies on the boundary, which later decisions defer to.
    boundary: std.ArrayList(Incidence) = .empty,
    /// Each operand's face's section segments (the smaller vertex first).
    sections: [2][]std.ArrayList([2]u32) = .{ &.{}, &.{} },
    /// Each section segment's line: through its two merged vertices, which lie within the
    /// tolerance of both faces, so the whole segment does, however shallow the angle the
    /// faces meet at (the band within the tolerance of both is wide there, and the planes'
    /// own line can lie far from a vertex in it: a vertex 1.9e-5 off a face the other meets
    /// at 5° is 2.2e-4 from it). Collinear segments join again in `simplify` (D28).
    section_lines: std.ArrayList(curves.Line) = .empty,
    /// Each section segment's line in `section_lines`.
    section_line_of: std.AutoHashMapUnmanaged([2]u32, u32) = .empty,
    /// The pairs of faces (of `a`, of `b`) lying in one plane.
    coplanar: std.ArrayList([2]u32) = .empty,
    /// The merged vertices strictly inside a face of an operand, a vertex of the other
    /// (vertex–face) or crossings of its edges (edge–face), sorted: where the operands
    /// touch at a point, unless the face's imprint puts the vertex on an edge (the other
    /// operand passing through the face there). Assembly refuses a result that keeps such
    /// a point inside one solid, a pinch no edge records.
    touches: std.ArrayList(Touch) = .empty,
    /// The common blocks: pieces of an edge of `a` and an edge of `b` between the same two
    /// merged vertices, the operands' edges overlapping there (one edge of the result).
    common: std.ArrayList(CommonBlock) = .empty,
    /// How many interferences each class found (`INTERFERENCES`' order): vertices merged,
    /// paves added, vertices found on faces, sections added; the result report's.
    found: [INTERFERENCES.len]u32 = @splat(0),

    pub fn deinit(self: *Paves) void {
        const a = self.allocator;
        self.points.deinit(a);
        self.gaps.deinit(a);
        self.reach.deinit(a);
        self.owners.deinit(a);
        self.cells.deinit(a);
        for (0..2) |k| {
            a.free(self.vertex_of[k]);
            for (self.edge_paves[k]) |*list| list.deinit(a);
            a.free(self.edge_paves[k]);
            for (self.sections[k]) |*list| list.deinit(a);
            a.free(self.sections[k]);
        }
        self.section_lines.deinit(a);
        self.section_line_of.deinit(a);
        self.incidences.deinit(a);
        self.boundary.deinit(a);
        self.coplanar.deinit(a);
        self.common.deinit(a);
        self.touches.deinit(a);
        self.* = undefined;
    }

    pub fn point(self: *const Paves, v: u32) Vec3 {
        return self.points.items[v];
    }

    /// Edge `e` of operand `k` as its merged ends.
    fn ends(self: *const Paves, k: usize, e: types.EdgeIndex) [2]u32 {
        const edge = self.operands[k].edge(e);
        return .{ self.vertex_of[k][@backingInt(edge.start)], self.vertex_of[k][@backingInt(edge.end)] };
    }

    /// Edge `e` of operand `k`'s gap: its merged ends' larger (`incidence.edgeGap`), within
    /// which the edge lies of the segment between their points.
    fn edgeGapOf(self: *const Paves, k: usize, e: types.EdgeIndex) f64 {
        const v = self.ends(k, e);
        return incidence.edgeGap(self.gaps.items[v[0]], self.gaps.items[v[1]]);
    }

    /// How far `q` lies from edge `e` of operand `k`, the segment between its merged ends
    /// (`incidence.segmentDistance`): one of the two readings of a point against a straight
    /// edge (`onEdgeVerdict`), taken here alone, by the decisions and the canary alike.
    fn edgeDistance(self: *const Paves, k: usize, e: types.EdgeIndex, q: Vec3) f64 {
        const v = self.ends(k, e);
        return incidence.segmentDistance(self.point(v[0]), self.point(v[1]), q);
    }

    /// How far `q` lies from edge `e` of operand `k`'s line between its merged ends' feet on
    /// it (`incidence.lineDistance`, `edgeDistance`'s range on the record its pieces keep):
    /// the other reading, taken here alone.
    fn lineDistance(self: *const Paves, k: usize, e: types.EdgeIndex, q: Vec3) f64 {
        const v = self.ends(k, e);
        return incidence.lineDistance(self.operands[k].geometry.curve(self.operands[k].edge(e).curve).line, self.point(v[0]), self.point(v[1]), q);
    }

    /// A point with gap `gap`, `chord` from the segment between edge `e` of operand `k`'s
    /// merged ends and `line` from the edge's line, on the edge
    /// (`incidence.Decider.onEdgeOrLine` with the edge's gap; `Filler.onEdgeVerdict` says
    /// why both readings): the verdict, not yet taken.
    fn onEdgeVerdict(self: *const Paves, k: usize, e: types.EdgeIndex, chord: f64, line: f64, gap: f64) Verdict {
        return self.decide.onEdgeOrLine(chord, line, gap, self.edgeGapOf(k, e));
    }

    /// Operand `k`'s faces' boundaries as the paves read them (`in_face.Boundary`): a
    /// straight edge by the segment between its merged ends and its line between their
    /// feet, with their larger gap (`onEdgeVerdict` of `edgeDistance` and `lineDistance`,
    /// the very readings vertex–edge decides a pave by), and a loop's lone vertex by its
    /// merged point. The one reading of a point against a face's boundary while the
    /// operands are filled and classified (`Filler.placedIn`, `Filler.clearOnFace`, the
    /// seams' faces, a coplanar group's press): by the face's own vertices, up to a zone
    /// from the merged ones, an apex was on a box's top's boundary there with no pave of
    /// its edge (the audit of 2026-12-18, A2).
    pub fn boundaryOf(self: *const Paves, k: usize) in_face.Boundary {
        return switch (k) {
            0 => BoundaryOf(0).of(self),
            1 => BoundaryOf(1).of(self),
            else => unreachable,
        };
    }

    fn BoundaryOf(comptime k: usize) type {
        return struct {
            fn of(p: *const Paves) in_face.Boundary {
                return .{ .context = p, .line = line, .vertex = vertex };
            }

            fn line(context: ?*const anyopaque, e: types.EdgeIndex, q: Vec3, gap: f64) Verdict {
                const p: *const Paves = @ptrCast(@alignCast(context.?));
                return p.onEdgeVerdict(k, e, p.edgeDistance(k, e, q), p.lineDistance(k, e, q), gap);
            }

            fn vertex(context: ?*const anyopaque, v: types.VertexIndex) Vec3 {
                const p: *const Paves = @ptrCast(@alignCast(context.?));
                return p.point(p.vertex_of[k][@backingInt(v)]);
            }
        };
    }

    /// The paves' canary (docs/architecture.md §9.1): the first merged vertex that the one
    /// "on" of a vertex and an edge (`onEdgeVerdict`) puts on an edge of an operand none
    /// of whose vertices it holds, which the paves left without a pave there; null when
    /// none is. Vertex–edge asks that of every such pair the trees bring together, and
    /// on an edge it splits the edge there or refuses it (in an end's strip,
    /// `edge_too_short`); edge–edge and edge–face ask it of the points they make. A pair
    /// on and unpaved was read apart, or never asked: a pave misread, which the result
    /// shows only as what the edge's piece does to the faces about it (gm, 2026-12-02: a
    /// hull's corner 2.55e-5 from a union's edge's segment and 1.1e-5 from its line, read
    /// by the segment alone and missed by the tree's box, left a sliver whose loop wound
    /// backwards; since the checker leaves a sliver's sense to the sliver rule, find gs,
    /// a sliver refusal alone). Every pair asked again here, of the
    /// readings the paves take (`edgeDistance`, `lineDistance`: the very functions, so a
    /// pair the paves asked reads here as they read it, find jh), not of the trees, so a
    /// box that misses a reading is caught too. Judged on the paves' own state, never on a made body, whose
    /// features may lie nearer than the reach where the paves read them apart (§6; a joined
    /// run's line, find fo's chain). A verdict at the reach to rounding is the paves' to
    /// refuse (D27): asked, the paves stop there, so one standing at their end was never
    /// asked, a misread too (a tree's box that reached the reach and not the band past it
    /// left a corner 2e-14 past a gapped edge's reach, square to the box's side, unasked
    /// and the boolean made, the edge matrix's gapped-edge family, 2026-12-03). A vertex of
    /// an operand against that operand's own edges is the operand precondition's
    /// (`pipeline.featureSize`), not asked.
    ///
    /// Both readings are distances from a segment, the chord's or the line's between the ends'
    /// feet, so a point outside the box of the two by more than any reach is on neither: the
    /// points are taken in their order along an axis, and those off the box passed over (`Beside`), at `BESIDE` times the
    /// reach, so no rounding of it leaves out a pair. The boxes are this check's own, none of the
    /// trees'. Read against every edge, a plate less 1,600 boxes spent half its time here.
    pub fn misread(self: *const Paves) Error!?Misread {
        if (self.points.items.len == 0) return null;
        var all = Box3.ofPoint(self.point(0));
        for (self.points.items) |q| all.grow(q);
        const size = all.size();
        // Along the longest side, where the points lie most apart
        const axis: usize = if (size[0] >= size[1] and size[0] >= size[2]) 0 else if (size[1] >= size[2]) 1 else 2;
        const along = try self.allocator.alloc(u32, self.points.items.len);
        defer self.allocator.free(along);
        for (along, 0..) |*w, i| w.* = @intCast(i);
        const order: Beside = .{ .points = self.points.items, .axis = axis };
        std.mem.sortUnstable(u32, along, order, Beside.lessThan);
        var widest: f64 = 0;
        for (self.gaps.items) |gap| widest = @max(widest, gap);
        const beside = BESIDE * (self.tol.xsect + 2 * widest + self.rounding);
        for (0..2) |k| {
            const operand = self.operands[k];
            for (operand.edges.items, 0..) |edge, i| {
                if (edge.flags.tombstone or edge.coedge == .none or edge.curve.kind != .line) continue;
                const e = types.EdgeIndex.of(i);
                const v = self.ends(k, e);
                const line = operand.geometry.curve(edge.curve).line;
                var box = Box3.ofPoint(self.point(v[0]));
                box.grow(self.point(v[1]));
                for (incidence.lineRange(line, self.point(v[0]), self.point(v[1]))) |t| box.grow(line.eval(t));
                box = box.inflated(beside);
                work.add(.canary_pairs, 1);
                const first = std.sort.lowerBound(u32, along, Beside{ .points = order.points, .axis = axis, .from = box.min[axis] }, Beside.order);
                for (along[first..]) |w| {
                    const q = self.point(w);
                    if (q[axis] > box.max[axis]) break;
                    if (!box.contains(q)) continue;
                    if (self.owners.items[w] & (@as(u2, 1) << @intCast(k)) != 0 or w == v[0] or w == v[1]) continue;
                    work.add(.canary_pairs, 1);
                    const chord = self.edgeDistance(k, e, q);
                    const off_line = self.lineDistance(k, e, q);
                    const reach = incidence.reach(self.tol, self.gaps.items[w]);
                    const verdict = self.onEdgeVerdict(k, e, chord, off_line, self.gaps.items[w]);
                    if (verdict == .apart) continue;
                    const paved = for (self.edge_paves[k][i].items) |pave| {
                        if (pave.vertex == w) break true;
                    } else false;
                    if (!paved) return .{ .vertex = w, .operand = @intCast(k), .edge = e, .segment = chord, .line = off_line, .reach = reach, .edge_gap = self.edgeGapOf(k, e), .at_tolerance = verdict == .at_tolerance };
                }
            }
        }
        return null;
    }

    /// The merged vertices in their order along an axis, and the first of them not before `from`
    /// (`misread`).
    const Beside = struct {
        points: []const Vec3,
        axis: usize,
        from: f64 = 0,

        fn lessThan(self: Beside, i: u32, j: u32) bool {
            return self.points[i][self.axis] < self.points[j][self.axis];
        }

        fn order(self: Beside, w: u32) std.math.Order {
            return std.math.order(self.from, self.points[w][self.axis]);
        }
    };

    /// Whether merged vertex `v` is on `plane`, within its reach of it (the tolerance and
    /// its gap): the verdict, not yet taken. A decision over several vertices combines
    /// theirs first (`canonical.both`: one clearly off the plane decides, whatever the
    /// others) and refuses once, so it does not hang on which vertex was asked first.
    pub fn onPlane(self: *const Paves, plane: Plane, v: u32) Verdict {
        return self.decide.onPlane(plane.height(self.point(v)), self.gaps.items[v]);
    }

    /// Whether the paves put merged vertex `v` on face `face` of `operand`, inside it or on
    /// its boundary (`incidences`, complete before the faces meet: every merged vertex near
    /// a face is placed against it, `featureSize`): the record later phases read for where
    /// a vertex lies against a face, never its distance again (`Filler.lies`,
    /// `classify.cornersSide`).
    pub fn onFace(self: *const Paves, operand: u1, face: u32, v: u32) bool {
        return Incidence.in(self.incidences.items, .{ .face = .{ .operand = operand, .face = face }, .vertex = v });
    }

    /// The record `onFace` reads for face `face` of `operand`, found once: for asking it of
    /// many vertices (`classify.cornersSide`, a fragment's every corner against a face).
    pub fn onFaceOf(self: *const Paves, operand: u1, face: u32) OnFace {
        return .{ .items = self.incidencesOn(operand, face) };
    }

    /// The merged vertices on face `face` of `operand`, in increasing order.
    pub fn verticesOn(self: *const Paves, operand: u1, face: u32, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        for (self.incidencesOn(operand, face)) |record| try out.append(self.allocator, record.vertex);
    }

    /// The incidences of face `face` of `operand`, in increasing vertex order.
    fn incidencesOn(self: *const Paves, operand: u1, face: u32) []const Incidence {
        const key: FaceRef = .{ .operand = operand, .face = face };
        const items = self.incidences.items;
        var lo: usize = 0;
        var hi: usize = items.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (items[mid].face.lessThan(key)) lo = mid + 1 else hi = mid;
        }
        var end = lo;
        while (end < items.len and items[end].face.operand == operand and items[end].face.face == face) : (end += 1) {}
        return items[lo..end];
    }

    /// Whether the operands met nowhere: no vertex of one merged with or lying on the
    /// other, no edge crossing, no face pair coplanar or cut. Then each operand's shells
    /// lie wholly inside or outside the other (the containment table, §7.4 step 0).
    pub fn apart(self: *const Paves) bool {
        if (self.coplanar.items.len > 0 or self.common.items.len > 0) return false;
        for (self.owners.items) |o| if (o != 1 and o != 2) return false;
        for (self.incidences.items) |inc| {
            const o = self.owners.items[inc.vertex];
            if (o != @as(u2, 1) << inc.face.operand) return false;
        }
        for (0..2) |k| {
            for (self.edge_paves[k]) |list| if (list.items.len > 2) return false;
            for (self.sections[k]) |list| if (list.items.len > 0) return false;
        }
        return true;
    }

    /// Whether face `face` of `operand` and face `other_face` of the other operand lie in
    /// one plane, as the paves decided it (`coplanar`).
    pub fn inOnePlane(self: *const Paves, operand: u1, face: u32, other_face: u32) bool {
        for (self.coplanar.items) |pair| {
            if (pair[operand] == face and pair[1 - operand] == other_face) return true;
        }
        return false;
    }

    /// The faces of the other operand that face `face` of `operand` lies in one plane with.
    pub fn coplanarWith(self: *const Paves, operand: u1, face: u32, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        for (self.coplanar.items) |pair| {
            if (pair[operand] == face) try out.append(self.allocator, pair[1 - operand]);
        }
    }
};

/// The paves of `a` and `b` (solids with planar faces and straight edges) at `tol`;
/// `stage` follows the interference classes as they are found, so a refusal's is there.
pub fn run(allocator: std.mem.Allocator, a: *const Body, b: *const Body, tol: Tolerance, options: diagnostics.Options, diag: *Diagnostics, stage: *Stage) Error!Paves {
    return runThrough(allocator, a, b, tol, options, diag, stage, .all);
}

/// `run` until each edge's paves are final and sorted (`Filler.collectIncidences`), before
/// the minimum feature size, the knife pairs and the faces are asked: the merged vertices
/// the faces' merged loops are drawn through (`Filler.ringHolds`). For the tests, which
/// read those loops where a later class refuses; `run` is this and the rest.
pub fn edgePaves(allocator: std.mem.Allocator, a: *const Body, b: *const Body, tol: Tolerance, options: diagnostics.Options, diag: *Diagnostics, stage: *Stage) Error!Paves {
    return runThrough(allocator, a, b, tol, options, diag, stage, .edge_paves);
}

/// `run` through every class, or until each edge's paves are final (`through`).
fn runThrough(allocator: std.mem.Allocator, a: *const Body, b: *const Body, tol: Tolerance, options: diagnostics.Options, diag: *Diagnostics, stage: *Stage, through: Through) Error!Paves {
    const decide: incidence.Decider = .{ .tol = tol, .scale = @max(check.extentOf(a), check.extentOf(b)) };
    const rounding = decide.band();
    var p: Paves = .{ .allocator = allocator, .tol = tol, .operands = .{ a, b }, .decide = decide, .rounding = rounding, .cells = cellsFor(tol, rounding) };
    errdefer p.deinit();
    for (0..2) |k| {
        const body = p.operands[k];
        p.vertex_of[k] = try allocator.alloc(u32, body.vertices.items.len);
        @memset(p.vertex_of[k], NONE);
        p.edge_paves[k] = try allocator.alloc(std.ArrayList(Pave), body.edges.items.len);
        @memset(p.edge_paves[k], .empty);
        p.sections[k] = try allocator.alloc(std.ArrayList([2]u32), body.faces.items.len);
        @memset(p.sections[k], .empty);
    }
    var filler: Filler = .{ .p = &p, .allocator = allocator, .options = options, .diag = diag, .stage = stage };
    defer filler.deinit();
    stage.* = .vertex_vertex;
    try filler.vertexVertex();
    // Every reach is fixed from here on: a later class adds merged vertices, never grows
    // one's gap, so a decision taken holds whatever comes after it, and D27's band need be
    // only the rounding (Segal's 1986 band was as wide as the largest vertex tolerance,
    // which grew after decisions were taken; research/consistent-tolerances.md)
    const fixed = if (std.debug.runtime_safety) try allocator.dupe(f64, p.gaps.items) else &[_]f64{};
    defer if (std.debug.runtime_safety) allocator.free(fixed);
    defer if (std.debug.runtime_safety) std.debug.assert(std.mem.eql(f64, fixed, p.gaps.items[0..fixed.len]));
    try filler.buildTrees();
    try options.checkCancel();
    stage.* = .vertex_edge;
    try filler.vertexEdge();
    stage.* = .edge_edge;
    try filler.edgeEdge();
    try options.checkCancel();
    stage.* = .vertex_face;
    try filler.vertexFace();
    stage.* = .edge_face;
    try filler.edgeFace();
    try options.checkCancel();
    stage.* = .face_face;
    try filler.collectIncidences();
    if (through == .edge_paves) return p;
    try filler.featureSize();
    try filler.knifeBlocks();
    try filler.commonBlocks();
    try filler.faceFace();
    try filler.nearlyCoplanar();
    for (0..2) |k| for (p.sections[k]) |*list| sortUnique([2]u32, list, lessPair);
    try filler.coplanarTogether();
    try filler.sectionsApart();
    try filler.sandwiched();
    // The paves' canary: in a build with runtime safety (the tests and the fuzz sessions,
    // ReleaseSafe), a pave misread stops the process, which the fuzz harness keeps as a
    // find with its run's replay line (core/scripts/fuzz_run.zig)
    if (std.debug.runtime_safety) {
        if (try p.misread()) |m| std.debug.panic("pave misread: merged vertex {d} at {any} is on edge {d} of operand {d}{s} ({e} from its segment, {e} from its line, a reach of {e} and an edge gap of {e}) but no pave of it", .{ m.vertex, p.point(m.vertex), @backingInt(m.edge), m.operand, if (m.at_tolerance) " at its reach to rounding, never asked," else "", m.segment, m.line, m.reach, m.edge_gap });
    }
    return p;
}

/// A pair of edges of the two operands and where they meet (`Filler.crossingOf`): the
/// distance between the nearest points of the readings taken, the point halfway and where
/// it lies along each edge, the sine of the angle between the readings, and whether the
/// edges meet by any of their readings.
const Crossing = struct {
    ea: types.EdgeIndex,
    eb: types.EdgeIndex,
    gap: f64,
    mid: Vec3,
    sine: f64,
    at_a: Filler.Along,
    at_b: Filler.Along,
    verdict: Verdict,

    /// Nearer first, as near the steeper first (placed better along both lines: two lines
    /// stay within a reach of each other over the reach's excess over their gap divided by
    /// the sine); pairs as near and as steep to rounding are a set (`Filler.crossTied`).
    fn nearer(_: void, x: Crossing, y: Crossing) bool {
        return x.gap < y.gap or (x.gap == y.gap and x.sine > y.sine);
    }

    /// The runs of `sorted` (by `nearer`) as near as their first to rounding, each the
    /// steeper first (a stable sort, as steep in their order). A choice of order that
    /// refuses nothing, so its tie is `canonical.tieToRounding`'s, alike wherever the model
    /// lies: to D27's band at the crossings' coordinates, two gaps 1e-12 apart were nearer
    /// first in place and steeper first 3e5 out, merged at different vertices, and find
    /// ft's chain with its top box tilted a hair was refused in place and made moved whole
    /// (the audit of 2026-12-06, A1).
    fn steeperAsNear(sorted: []Crossing, tol: Tolerance) void {
        var i: usize = 0;
        while (i < sorted.len) {
            var j = i + 1;
            while (j < sorted.len and canonical.tieToRounding(tol, sorted[j].gap, sorted[i].gap)) j += 1;
            std.sort.insertion(Crossing, sorted[i..j], {}, steeper);
            i = j;
        }
    }

    fn steeper(_: void, x: Crossing, y: Crossing) bool {
        return x.sine > y.sine;
    }

    /// Whether this pair and `first` are as near and as steep to rounding: neither placed
    /// better than the other, a tie no measure breaks (`canonical.tieToRounding`, as
    /// edge–face's crossings as steep are, `Filler.edgeFace`).
    fn tiedWith(self: Crossing, first: Crossing, tol: Tolerance) bool {
        return canonical.tieToRounding(tol, self.gap, first.gap) and canonical.tieToRounding(tol, self.sine, first.sine);
    }
};

/// An edge of operand `k` whose ends lie either side of the plane of face `f` of the
/// other, for edge–face: `steep` is the sine of the angle the edge crosses the plane at.
const Piercing = struct {
    k: usize,
    e: types.EdgeIndex,
    f: types.FaceIndex,
    steep: f64,

    /// Steeper first; the sort (a block sort, stable) keeps crossings as steep in their
    /// order.
    fn steeper(_: void, x: Piercing, y: Piercing) bool {
        return x.steep > y.steep;
    }
};

/// The merged vertex of a set of points that are one (vertex–vertex's, edge–face's
/// crossings as steep to rounding): at their centroid, its gap reaching the furthest
/// point's own. OCCT's `BOPAlgo_PaveFiller::TreatNewVertices` takes the centre of their
/// box, which is the centroid for two points and moves with the axes for more: three
/// crossings 4.5e-6 from their box's centre made a vertex a turn about a skew axis moved
/// by 2e-6 (the audit of 2026-12-06, A4's family). The centroid moves with the points,
/// whatever their order but for the last bits.
const Ball = struct {
    centre: Vec3,
    gap: f64,

    fn of(points: []const Vec3, gaps: []const f64) Ball {
        var sum = vec.ZERO3;
        for (points) |q| sum = vec.add(sum, q);
        const centre = vec.scale(sum, 1.0 / @as(f64, @floatFromInt(points.len)));
        var gap: f64 = 0;
        for (points, gaps) |q, g| gap = @max(gap, vec.distance(centre, q) + g);
        return .{ .centre = centre, .gap = gap };
    }
};

const Filler = struct {
    p: *Paves,
    allocator: std.mem.Allocator,
    options: diagnostics.Options,
    diag: *Diagnostics,
    stage: *Stage,
    /// Per operand: its live edges and faces, and a tree over each's box grown by the
    /// intersection tolerance (an edge's by its gap and D27's band too, `buildTrees`).
    edges: [2][]types.EdgeIndex = .{ &.{}, &.{} },
    faces: [2][]types.FaceIndex = .{ &.{}, &.{} },
    edge_tree: [2]Bvh = .{ .{}, .{} },
    face_tree: [2]Bvh = .{ .{}, .{} },
    /// Each face's box, not grown (the near-coplanar warning grows them by its own reach).
    face_boxes: [2][]Box3 = .{ &.{}, &.{} },
    /// Vertex–face and edge–face incidences found before they are collected.
    found: std.ArrayList(Incidence) = .empty,
    /// Each face's edges in trees, built the first time `placeIn` asks of a face with many
    /// (`face_edges.INDEXED_AT_LEAST`); null for a face scanned edge by edge.
    indexed: [2]std.AutoHashMapUnmanaged(u32, ?face_edges.FaceEdges) = .{ .empty, .empty },
    /// Each face's boundary as `paveOfFace` reads it, by face, built the first time it asks
    /// of the face (null until then).
    rims: [2][]?Rim = .{ &.{}, &.{} },
    /// Each merged vertex's first entry in `paved` (`NONE` for none; a vertex past the end
    /// has none), and the entries: every edge whose paves hold the vertex, linked vertex by
    /// vertex. `appendPave` adds to both with each pave, so the two say the same.
    paved_first: std.ArrayList(u32) = .empty,
    paved: std.ArrayList(Paved) = .empty,
    /// How many paves `appendPave` has added.
    paves_added: usize = 0,
    /// Each face's pave blocks in its plane, by face, built the first time a block of the
    /// other operand in one plane with it is asked of them (`inPlaneOf`).
    in_plane: [2]std.AutoHashMapUnmanaged(u32, InPlane) = .{ .empty, .empty },
    /// The blocks `InPlane.near` found, the scratch of the questions asking it.
    near_blocks: std.ArrayList(u32) = .empty,

    fn deinit(self: *Filler) void {
        for (&self.rims) |rims| {
            for (rims) |*rim| if (rim.*) |*r| r.deinit(self.allocator);
            self.allocator.free(rims);
        }
        self.paved_first.deinit(self.allocator);
        self.paved.deinit(self.allocator);
        for (&self.in_plane) |*map| {
            var it = map.valueIterator();
            while (it.next()) |entry| entry.deinit(self.allocator);
            map.deinit(self.allocator);
        }
        self.near_blocks.deinit(self.allocator);
        for (&self.indexed) |*map| {
            var it = map.valueIterator();
            while (it.next()) |entry| if (entry.*) |*index| index.deinit(self.allocator);
            map.deinit(self.allocator);
        }
        for (0..2) |k| {
            self.allocator.free(self.edges[k]);
            self.allocator.free(self.faces[k]);
            self.edge_tree[k].deinit(self.allocator);
            self.face_tree[k].deinit(self.allocator);
            self.allocator.free(self.face_boxes[k]);
        }
        self.found.deinit(self.allocator);
    }

    fn body(self: *const Filler, k: usize) *const Body {
        return self.p.operands[k];
    }

    // --- vertex–vertex ---

    /// Every vertex of `a` a merged vertex of its own; each of `b`'s merged with the first
    /// of `a`'s within the tolerance and both their gaps (the sum of tolerances every other
    /// class reaches by, and the overlap rules: research/consistent-tolerances.md's gapped
    /// corner, 2.3e-5 under another with a gap of 6.4e-6 at a tolerance of 2e-5, was left
    /// unmerged and then found on that corner's edges at its end), else one of its own.
    /// Merged vertices take their points' `Ball`: the centroid, their gap reaching the
    /// furthest.
    fn vertexVertex(self: *Filler) Error!void {
        const p = self.p;
        const a = self.body(0);
        // The vertex of `a` each of its merged vertices holds
        var a_vertex: std.ArrayList(types.VertexIndex) = .empty;
        defer a_vertex.deinit(self.allocator);
        for (a.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            p.vertex_of[0][i] = try self.addPoint(a.point(types.VertexIndex.of(i)), v.gap, 1);
            try a_vertex.append(self.allocator, types.VertexIndex.of(i));
        }
        // `a`'s points in a grid wide enough for the tolerance and two gaps, each at most the
        // zone (a ball past it is refused below), as the merged vertices' (`cellsFor`)
        var near = cellsFor(p.tol, p.rounding);
        defer near.deinit(self.allocator);
        for (p.points.items, 0..) |q, i| near.insert(self.allocator, @intCast(i), q) catch |e| return gridError(self.diag, e);
        const b = self.body(1);
        // The points each merged vertex of `a` took from `b`, to place it once all are in
        var taken: std.ArrayList([2]u32) = .empty;
        defer taken.deinit(self.allocator);
        for (b.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            const q = b.point(types.VertexIndex.of(i));
            if (try self.mergedWith(&near, q, v.gap)) |found| {
                p.vertex_of[1][i] = found;
                p.owners.items[found] |= 2;
                try taken.append(self.allocator, .{ found, @intCast(i) });
                self.tally();
                continue;
            }
            p.vertex_of[1][i] = try self.addPoint(q, v.gap, 2);
        }
        // Each merged vertex at its points' ball
        std.mem.sort([2]u32, taken.items, {}, lessPair);
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(self.allocator);
        var gaps: std.ArrayList(f64) = .empty;
        defer gaps.deinit(self.allocator);
        var start: usize = 0;
        while (start < taken.items.len) {
            const m = taken.items[start][0];
            var end = start;
            while (end < taken.items.len and taken.items[end][0] == m) end += 1;
            const own_index = a_vertex.items[m];
            points.clearRetainingCapacity();
            gaps.clearRetainingCapacity();
            try points.append(self.allocator, a.point(own_index));
            try gaps.append(self.allocator, a.vertex(own_index).gap);
            for (taken.items[start..end]) |t| {
                const q = types.VertexIndex.of(t[1]);
                try points.append(self.allocator, b.point(q));
                try gaps.append(self.allocator, b.vertex(q).gap);
            }
            const ball = Ball.of(points.items, gaps.items);
            const centre = ball.centre;
            const gap = ball.gap;
            // The ball is the result's vertex's gap, which the zone bounds (§6): vertices
            // merged from gaps a chain recorded, or two exactly the tolerance apart (half of
            // it is the zone, and the centre's rounding is past it), are refused here, the
            // vertex named, never a result the checker then fails (2026-11-13)
            if (gap > p.tol.zone) return self.diag.fail(error.Degenerate, .{ .code = .gap_too_large, .entity = .of(.vertex, @backingInt(own_index)), .label = "vertex–vertex: the first operand's vertex merged with the second's", .measured = gap, .threshold = p.tol.zone });
            p.points.items[m] = centre;
            p.gaps.items[m] = gap;
            start = end;
        }
        // The grid holds the moved points
        p.cells.deinit(self.allocator);
        p.cells = cellsFor(p.tol, p.rounding);
        for (0..p.points.items.len) |i| try self.register(@intCast(i));
    }

    /// The first of `a`'s merged vertices (all of them in `near`) within the intersection
    /// tolerance and both gaps of `q`, a vertex of `b` with gap `gap`; one at that reach to
    /// rounding is refused (D27).
    fn mergedWith(self: *Filler, near: *const grid.Grid, q: Vec3, gap: f64) Error!?u32 {
        return self.firstMerged(near, q, gap);
    }

    fn addPoint(self: *Filler, q: Vec3, gap: f64, owners: u2) Error!u32 {
        const p = self.p;
        const index: u32 = @intCast(p.points.items.len);
        try p.points.append(self.allocator, q);
        try p.gaps.append(self.allocator, gap);
        try p.reach.append(self.allocator, 0);
        try p.owners.append(self.allocator, owners);
        try self.register(index);
        return index;
    }

    /// The first merged vertex that point `q`, with gap `gap` (an intersection's, `weld`),
    /// is one with: within the tolerance and both gaps (`decide.merged`), as an operand's
    /// vertex joins the merged vertices (`mergedWith`); at that reach to rounding refused
    /// (D27). One decision for every vertex the paves merge: by the tolerance alone (the
    /// deleted `find`), two edge–face crossings 2.71e-5 apart, each with a gap of 9.4e-6,
    /// at a tolerance of 2e-5, stayed two vertices, and the difference kept an edge of
    /// 1.96e-5 between them on a triangle, which no collapse could take, a result the
    /// checker refused (the locus session's find ht on 6b2acd45; the audit's A1).
    fn joinedVertex(self: *Filler, q: Vec3, gap: f64) Error!?u32 {
        return self.firstMerged(&self.p.cells, q, gap);
    }

    /// The merged vertex in `near` that point `q` with gap `gap` is one with
    /// (`decide.merged`: within the tolerance and both gaps); one at that reach to rounding
    /// is refused (D27), naming it. The one search of vertex–vertex (`mergedWith`) and the
    /// intersections' welds (`joinedVertex`). Of several, `oneOf` decides as a set, so no
    /// index or visiting order picks one. The grid is searched as far as the decision
    /// reaches, so it answers what a scan of every merged vertex would
    /// (index_scan_test.zig): the tolerance, `gap` and the largest gap of a merged vertex,
    /// the zone (an operand's vertex is checked, `validAt`; a ball or a crossing past it is
    /// refused before it is added), and that limit's band. Searched within the tolerance and
    /// one zone, a vertex of `b` whose gap and the merged one's together passed a zone was
    /// missed or found as the grid's cells fell, and a union of two boxes with gapped
    /// corners was made or refused as they were moved along x by a twentieth of a zone (the
    /// audit of 2026-12-04, A1).
    fn firstMerged(self: *Filler, near: *const grid.Grid, q: Vec3, gap: f64) Error!?u32 {
        const p = self.p;
        const radius = p.decide.reachOf(incidence.jointReach(p.tol, p.tol.zone, gap));
        const Search = struct {
            p: *const Paves,
            allocator: std.mem.Allocator,
            q: Vec3,
            gap: f64,
            same: std.ArrayList(u32) = .empty,
            at: u32 = NONE,
            failed: bool = false,
            fn visit(s: *@This(), i: u32) bool {
                work.add(.pave_pairs, 1);
                switch (s.p.decide.merged(vec.distance(s.p.points.items[i], s.q), s.p.gaps.items[i], s.gap)) {
                    .same => s.same.append(s.allocator, i) catch {
                        s.failed = true;
                        return false;
                    },
                    .at_tolerance => s.at = @min(s.at, i),
                    .apart => {},
                }
                return true;
            }
        };
        var search: Search = .{ .p = p, .allocator = self.allocator, .q = q, .gap = gap };
        defer search.same.deinit(self.allocator);
        work.add(.pave_merges, 1);
        near.query(q, radius, &search, Search.visit) catch |e| return gridError(self.diag, e);
        if (search.failed) return error.OutOfMemory;
        if (search.at != NONE) return self.atTolerance(vec.distance(p.points.items[search.at], q), incidence.jointReach(p.tol, p.gaps.items[search.at], gap), .of(.vertex, search.at));
        return switch (search.same.items.len) {
            0 => null,
            1 => search.same.items[0],
            else => try self.oneOf(search.same.items, q, gap),
        };
    }

    /// Of the merged vertices `same` (two or more) that point `q` with gap `gap` is one
    /// with, the one it is: decided as a set, as `ballsOf` decides points that are one,
    /// never by which was merged first (the audit of 2026-12-14, P4). Two of them not one
    /// with each other make `q` one with both and they apart, the non-transitive case no
    /// decision of the tolerance makes consistent (the minimum feature size, as the 2D
    /// welder's `NotOnePoint`): refused (`below_feature_size`), and two at that reach to
    /// rounding refused (D27). When all are one with each other (balls vertex–vertex
    /// placed), the nearest by the exact measure, its reach less its distance; two as near
    /// to rounding (`canonical.tieToRounding`) have no measure between them and are
    /// refused (`at_tolerance`). Before, the least index was taken: the first operand's
    /// before the second's, and one operand's vertices or crossings in storage order.
    fn oneOf(self: *Filler, same: []u32, q: Vec3, gap: f64) Error!u32 {
        const p = self.p;
        std.mem.sort(u32, same, {}, std.sort.asc(u32));
        var refusals: diagnostics.Refusals = .{};
        for (same, 0..) |i, k| for (same[k + 1 ..]) |j| {
            const d = vec.distance(p.points.items[i], p.points.items[j]);
            switch (p.decide.merged(d, p.gaps.items[i], p.gaps.items[j])) {
                .same => {},
                .at_tolerance => refusals.add(error.Degenerate, self.atFinding(d, incidence.jointReach(p.tol, p.gaps.items[i], p.gaps.items[j]), .of(.vertex, j))),
                .apart => refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.vertex, j), .label = "a point one with two merged vertices that are not one with each other, apart by", .measured = d, .threshold = incidence.jointReach(p.tol, p.gaps.items[i], p.gaps.items[j]) }),
            }
        };
        try refusals.settle(self.diag);
        var best = same[0];
        for (same[1..]) |i| {
            if (margin(p, i, q, gap) > margin(p, best, q, gap)) best = i;
        }
        const best_margin = margin(p, best, q, gap);
        for (same) |i| {
            if (i != best and canonical.tieToRounding(p.tol, margin(p, i, q, gap), best_margin)) return self.atTolerance(vec.distance(p.points.items[i], q), vec.distance(p.points.items[best], q), .of(.vertex, i));
        }
        return best;
    }

    /// How far within its reach of merged vertex `i` point `q` with gap `gap` lies: the
    /// reach (`incidence.jointReach`) less the distance, the exact measure of `oneOf`.
    fn margin(p: *const Paves, i: u32, q: Vec3, gap: f64) f64 {
        return incidence.jointReach(p.tol, p.gaps.items[i], gap) - vec.distance(p.points.items[i], q);
    }

    /// Of `points` (with `gaps`), each one's ball (`out[i]` for `points[i]`): the points
    /// that are one (`decide.merged`, as `joinedVertex` joins a point to a merged vertex)
    /// joined into sets through any member, then every two sets whose balls are one
    /// joined, until no two are (each round's sets are the components of what is one, so
    /// no order picks a set or the point a set stands at); a point one with no other its
    /// own ball. Two at that reach to rounding are refused (D27), naming `entity`. Each
    /// set is asked only of the sets a grid puts within the farthest two balls can be one
    /// (the tolerance, the two largest gaps and the rounding there), in the order a pass
    /// over every pair takes, so the decisions and the first refusal are that pass's:
    /// every pair asked, the work grew as the square of the crossings, which a plate's
    /// pegs, their edges all as steep, put in one set (`tiedBalls`; the complexity
    /// guards, 2026-12-07).
    fn ballsOf(self: *Filler, points: []const Vec3, gaps: []const f64, out: []Ball, entity: diagnostics.EntityRef) Error!void {
        const n = points.len;
        // Each point's set, and each set's ball, by the set's first point
        const set = try self.allocator.alloc(u32, n);
        defer self.allocator.free(set);
        const root = try self.allocator.alloc(u32, n);
        defer self.allocator.free(root);
        var set_points: std.ArrayList(Vec3) = .empty;
        defer set_points.deinit(self.allocator);
        var set_gaps: std.ArrayList(f64) = .empty;
        defer set_gaps.deinit(self.allocator);
        var near: std.ArrayList(u32) = .empty;
        defer near.deinit(self.allocator);
        // The sets' first points, in the order the grid holds their balls
        var firsts: std.ArrayList(u32) = .empty;
        defer firsts.deinit(self.allocator);
        // The points by set, each set's in index order
        const by_set = try self.allocator.alloc(u32, n);
        defer self.allocator.free(by_set);
        for (set, 0..) |*s, i| s.* = @intCast(i);
        for (out, points, gaps) |*o, q, g| o.* = .{ .centre = q, .gap = g };
        while (true) {
            // The sets' balls (each held by its first point) joined where one
            for (root, 0..) |*r, i| r.* = @intCast(i);
            var largest: f64 = 0;
            for (out, set, 0..) |o, s, i| if (s == i) {
                largest = @max(largest, o.gap);
            };
            const limit = incidence.jointReach(self.p.tol, largest, largest);
            const radius = limit + canonical.Comparison.distance(0, limit, self.p.decide.scale).band;
            var cells = grid.Grid.init(2 * radius);
            defer cells.deinit(self.allocator);
            firsts.clearRetainingCapacity();
            for (out, set, 0..) |o, s, i| if (s == i) {
                cells.insert(self.allocator, @intCast(firsts.items.len), o.centre) catch |e| return gridError(self.diag, e);
                try firsts.append(self.allocator, @intCast(i));
            };
            var joined = false;
            for (0..n) |i| {
                if (set[i] != i) continue;
                try self.ballsNear(&cells, out[i].centre, radius, firsts.items, &near);
                for (near.items) |j| {
                    if (j <= i) continue;
                    work.add(.pave_merges, 1);
                    switch (self.p.decide.merged(vec.distance(out[i].centre, out[j].centre), out[i].gap, out[j].gap)) {
                        .same => {
                            const ri = findRoot(root, @intCast(i));
                            const rj = findRoot(root, @intCast(j));
                            if (ri != rj) root[@max(ri, rj)] = @min(ri, rj);
                            joined = true;
                        },
                        .at_tolerance => return self.atTolerance(vec.distance(out[i].centre, out[j].centre), incidence.jointReach(self.p.tol, out[i].gap, out[j].gap), entity),
                        .apart => {},
                    }
                }
            }
            if (!joined) return;
            // Each point in its set's component, each component's ball over its points
            for (set) |*s| s.* = findRoot(root, s.*);
            for (by_set, 0..) |*b, i| b.* = @intCast(i);
            std.mem.sort(u32, by_set, set, bySet);
            var start: usize = 0;
            while (start < n) {
                const i = set[by_set[start]];
                var end = start;
                set_points.clearRetainingCapacity();
                set_gaps.clearRetainingCapacity();
                while (end < n and set[by_set[end]] == i) : (end += 1) {
                    try set_points.append(self.allocator, points[by_set[end]]);
                    try set_gaps.append(self.allocator, gaps[by_set[end]]);
                }
                out[i] = Ball.of(set_points.items, set_gaps.items);
                start = end;
            }
            for (out, set) |*o, s| o.* = out[s];
        }
    }

    fn bySet(set: []const u32, x: u32, y: u32) bool {
        if (set[x] != set[y]) return set[x] < set[y];
        return x < y;
    }

    /// The points `firsts[k]` of the items `k` of `cells` within `radius` of `q` (their
    /// cells'), into `out` in ascending order.
    fn ballsNear(self: *Filler, cells: *const grid.Grid, q: Vec3, radius: f64, firsts: []const u32, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        const Collect = struct {
            allocator: std.mem.Allocator,
            firsts: []const u32,
            out: *std.ArrayList(u32),
            failed: bool = false,
            fn visit(c: *@This(), k: u32) bool {
                c.out.append(c.allocator, c.firsts[k]) catch {
                    c.failed = true;
                    return false;
                };
                return true;
            }
        };
        var collect: Collect = .{ .allocator = self.allocator, .firsts = firsts, .out = out };
        cells.query(q, radius, &collect, Collect.visit) catch |e| return gridError(self.diag, e);
        if (collect.failed) return error.OutOfMemory;
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    }

    /// `d ≤ limit`: a decision of the tolerance, `limit` the intersection tolerance (and a
    /// gap). A `d` within rounding of `limit` either way is the tolerance to rounding, which
    /// one computation of a configuration finds within and another beyond, so the
    /// operands' topology would disagree with itself: refused (`at_tolerance`), naming
    /// `entity`, as a merged vertex past the zone is.
    fn within(self: *Filler, d: f64, limit: f64, entity: diagnostics.EntityRef) Error!bool {
        return self.settle(self.p.decide.within(d, limit), entity);
    }

    /// A decision's verdict taken: the same holds, apart does not, at the tolerance is
    /// refused naming `entity`. The one place a verdict refuses; a decision of several
    /// parts combines their verdicts first (`canonical.either`, `canonical.both`) and
    /// settles once, so its outcome does not hang on which part was asked first.
    fn settle(self: *Filler, verdict: Verdict, entity: diagnostics.EntityRef) Error!bool {
        return switch (verdict) {
            .same => true,
            .apart => false,
            .at_tolerance => |c| self.atTolerance(c.measured, c.limit, entity),
        };
    }

    /// Whether merged vertex `v` is on `plane`, within its reach of it (`entity` named
    /// when at it to rounding).
    fn onPlane(self: *Filler, plane: Plane, v: u32, entity: diagnostics.EntityRef) Error!bool {
        return self.settle(self.planeVerdict(plane, v), entity);
    }

    /// `onPlane`'s verdict, not yet taken.
    fn planeVerdict(self: *const Filler, plane: Plane, v: u32) Verdict {
        return self.p.onPlane(plane, v);
    }

    /// Merged vertex `v`'s reach: the intersection tolerance and its gap.
    fn reachOf(self: *const Filler, v: u32) f64 {
        return incidence.reach(self.p.tol, self.p.gaps.items[v]);
    }

    /// Edge `e` of operand `k`'s gap: its merged ends' larger (`incidence.edgeGap`), within
    /// which the edge lies of the segment between their points.
    fn edgeGapOf(self: *const Filler, k: usize, e: types.EdgeIndex) f64 {
        return self.p.edgeGapOf(k, e);
    }

    fn atTolerance(self: *Filler, d: f64, limit: f64, entity: diagnostics.EntityRef) Error {
        return self.diag.fail(error.Degenerate, self.atFinding(d, limit, entity));
    }

    /// `atTolerance`'s finding, for a set of decisions that gathers its refusals
    /// (`diagnostics.Refusals`): a part clearly decided refuses whatever the parts before
    /// it, so the code does not hang on which part is asked first (`knifeBlocks`).
    fn atFinding(self: *const Filler, d: f64, limit: f64, entity: diagnostics.EntityRef) diagnostics.Finding {
        return .{ .code = .at_tolerance, .entity = entity, .label = stageLabel(self.stage.*), .measured = d, .threshold = limit };
    }

    fn register(self: *Filler, i: u32) Error!void {
        self.p.cells.insert(self.allocator, i, self.p.points.items[i]) catch |e| return gridError(self.diag, e);
    }

    /// The merged vertex at `q`, a point an intersection of the two features `made_on` made
    /// (edge–edge, edge–face) with gap `gap`: the first within the tolerance, else a new
    /// one. A merged vertex already there stands for the point only within its reach (the
    /// tolerance and its gap) of each of the features, the reach vertex–edge and
    /// vertex–face decide "on" by: one beyond the reach of a feature was made by others
    /// within the tolerance of the point, which come within twice the tolerance of the
    /// feature where they do not meet it. Refused (`below_feature_size`), naming the
    /// feature, never a pave the feature's own reach denies. The solids fuzzer
    /// (2026-11-14): a hull's edge 1.9e-5 from a plate's top edge and 1.8e-6 from its
    /// bottom one, 2.5e-5 below, at a tolerance of 2e-5: the top crossing welded to the
    /// bottom one's vertex, the top edge's piece ending 2.56e-5 off its line. A new one
    /// whose gap would pass the zone is refused (`gap_too_large`), as vertex–vertex refuses
    /// a ball past it: two edges meet within the tolerance and their gaps
    /// (`incidence.Decider.edgesMeet`), and their crossing halfway can lie farther than the
    /// zone from both (the edge-case matrix, 2026-11-16: a box's corners 5e-5 under its
    /// top, its edge 2.3e-4 under another box's at a tolerance of 2e-4, welded a vertex
    /// 1.15e-4 from each, the union past the zone).
    fn weld(self: *Filler, q: Vec3, gap: f64, made_on: [2]Feature) Error!u32 {
        const found = try self.joinedVertex(q, gap) orelse {
            if (gap > self.p.tol.zone) return self.diag.fail(error.Degenerate, .{ .code = .gap_too_large, .entity = made_on[0].entity(), .label = stageLabel(self.stage.*), .measured = gap, .threshold = self.p.tol.zone });
            return self.addPoint(q, gap, 0);
        };
        const reach = self.reachOf(found);
        for (made_on) |feature| {
            const beyond = try self.beyondReach(found, feature) orelse continue;
            const first = feature.operand() == 0;
            return self.diag.fail(error.Degenerate, .{
                .code = .below_feature_size,
                .entity = feature.entity(),
                .label = switch (feature) {
                    .edge => if (first) "an edge of the first operand and the vertex its crossing merged with," else "an edge of the second operand and the vertex its crossing merged with,",
                    .face => if (first) "a face of the first operand and the vertex its crossing merged with," else "a face of the second operand and the vertex its crossing merged with,",
                },
                .measured = beyond,
                .threshold = reach,
            });
        }
        return found;
    }

    /// How far merged vertex `v` lies from `feature` when beyond its reach of it
    /// (`reachOf`), as vertex–edge and vertex–face decide (a face: `faceVerdict`, the one
    /// reading, a pave of the face's edges on it by that record, else its plane, then its
    /// boundary for a vertex outside it); null within reach. The face re-measured by its
    /// plane alone, a pave of the face's edge past its reach of the plane was apart here
    /// and on the face by `faceVerdict` (the audit of 2026-12-14, O3-e; gb's pattern).
    fn beyondReach(self: *Filler, v: u32, feature: Feature) Error!?f64 {
        const point = self.p.point(v);
        switch (feature) {
            .edge => |e| {
                const chord = self.edgeDistance(e.k, e.e, point);
                const line = self.lineDistance(e.k, e.e, point);
                return if (try self.settle(self.onEdgeVerdict(e.k, e.e, chord, line, self.p.gaps.items[v]), feature.entity())) null else @min(chord, line);
            },
            .face => |f| {
                const operand = self.body(f.k);
                const plane = planar_faces.planeOf(planar_faces.frameOf(operand, f.f).?);
                // Beyond the plane or outside the face settles it whatever the other, as
                // `placeOnFace` decides; at the plane's reach to rounding inside, refused
                const at = try self.faceVerdict(f.k, f.f, plane, v);
                if (at.on != .apart) {
                    _ = try self.settle(at.on, feature.entity());
                    return null;
                }
                // How far: past the plane's reach its height, else from the boundary
                const height = @abs(plane.height(point));
                if (self.p.decide.within(height, self.reachOf(v)) == .apart) return height;
                return try in_face.boundaryDistance(operand, f.f, vec.addScaled(point, plane.n, -plane.height(point)), self.diag);
            },
        }
    }

    /// How far `q` lies from edge `e` of operand `k`, the segment between its merged ends
    /// (`Paves.edgeDistance`, the one reading).
    fn edgeDistance(self: *const Filler, k: usize, e: types.EdgeIndex, q: Vec3) f64 {
        return self.p.edgeDistance(k, e, q);
    }

    /// How far `q` lies from edge `e` of operand `k`'s line between its merged ends' feet on
    /// it (`Paves.lineDistance`, the one reading).
    fn lineDistance(self: *const Filler, k: usize, e: types.EdgeIndex, q: Vec3) f64 {
        return self.p.lineDistance(k, e, q);
    }

    // --- the trees and each edge's ends ---

    fn buildTrees(self: *Filler) Error!void {
        const p = self.p;
        const xsect = p.tol.xsect;
        for (0..2) |k| {
            const body_k = self.body(k);
            var edges: std.ArrayList(types.EdgeIndex) = .empty;
            defer edges.deinit(self.allocator);
            var boxes: std.ArrayList(Box3) = .empty;
            defer boxes.deinit(self.allocator);
            for (body_k.edges.items, 0..) |e, i| {
                if (e.flags.tombstone or e.coedge == .none) continue;
                const s = p.vertex_of[k][@backingInt(e.start)];
                const t = p.vertex_of[k][@backingInt(e.end)];
                try self.appendPave(k, types.EdgeIndex.of(i), .{ .vertex = s, .s = 0 });
                try self.appendPave(k, types.EdgeIndex.of(i), .{ .vertex = t, .s = 1 });
                try edges.append(self.allocator, types.EdgeIndex.of(i));
                var box = Box3.ofPoint(p.point(s));
                box.grow(p.point(t));
                // And its line between their feet, which vertex–edge reads too
                // (`onEdgeVerdict`)
                const line = body_k.geometry.curve(e.curve).line;
                box.grow(line.eval(line.project(p.point(s))));
                box.grow(line.eval(line.project(p.point(t))));
                // Grown by the farthest a point is on the edge from it, the tolerance and
                // the edge's gap (a vertex's own gap grows its query, `onEdges`), and by
                // D27's band past that, where the point is at the edge's reach to rounding
                // and refused, never read apart (`incidence.Decider.band`: a search reaches
                // the band beyond the limit it decides). Grown by the reach alone, a corner
                // the reach and 2e-14 out from a gapped edge square to the box's side, and
                // a crossing on the corner's other edge the reach from the edge whose point
                // rounded one ulp past the box's side, were never asked, read apart and
                // made, where the same pair along the bisector, inside the box, or turned
                // off its sides, was refused (the edge matrix's gapped-edge family,
                // 2026-12-03)
                try boxes.append(self.allocator, box.inflated(xsect + @max(p.gaps.items[s], p.gaps.items[t]) + p.rounding));
            }
            self.edges[k] = try edges.toOwnedSlice(self.allocator);
            self.edge_tree[k] = try Bvh.build(self.allocator, boxes.items);

            var faces: std.ArrayList(types.FaceIndex) = .empty;
            defer faces.deinit(self.allocator);
            var plain: std.ArrayList(Box3) = .empty;
            defer plain.deinit(self.allocator);
            boxes.clearRetainingCapacity();
            var shells = traverse.Shells.init(body_k);
            while (shells.next() catch return corrupt(self.diag)) |s| {
                var it = traverse.Faces.init(body_k, s);
                while (it.next() catch return corrupt(self.diag)) |f| {
                    try faces.append(self.allocator, f);
                    const box = bbox.faceBounds(body_k, f) catch return corrupt(self.diag);
                    try plain.append(self.allocator, box);
                    // Where the face's surface lies by the checker (its vertices' gaps,
                    // and its plane up to the tolerance and its largest edge gap off its
                    // edges past the checker's samples, `bbox.Held`; the operand's tolerance or the boolean's, the
                    // larger, so no box is smaller than twice the boolean's from the
                    // edges), grown by the reach a vertex is read on it within (the
                    // tolerance; the vertex's gap grows its query, `facesNear`) and D27's
                    // band past it, as the index grows its boxes (`index.readBox`). Grown
                    // by twice the tolerance from its edges alone, a box's top whose plane
                    // record lay 2.2e-5 over its edges, within its gaps, was never asked
                    // of a tetrahedron's apex 1.9e-5 over that plane, and the union kept
                    // no touch there (the audit of 2026-12-18, A1)
                    const held = bbox.Held.of(body_k, f, box) catch return corrupt(self.diag);
                    try boxes.append(self.allocator, held.box.inflated(held.offSurface(@max(body_k.tol.xsect, xsect)) + xsect + p.rounding));
                }
            }
            self.faces[k] = try faces.toOwnedSlice(self.allocator);
            self.face_boxes[k] = try plain.toOwnedSlice(self.allocator);
            self.face_tree[k] = try Bvh.build(self.allocator, boxes.items);
        }
    }

    /// Edge `e` of operand `k` as its merged ends.
    fn ends(self: *const Filler, k: usize, e: types.EdgeIndex) [2]u32 {
        return self.p.ends(k, e);
    }

    /// Where `q` lies against face `f` of operand `k`, decided as the paves decide: a merged
    /// vertex `v` that is a pave of one of the face's edges is on its boundary (vertex–edge
    /// decided it); else on the boundary within the intersection tolerance (and `v`'s gap)
    /// of it, at it to rounding refused (D27), and otherwise inside or outside by the
    /// face's winding. `planar_faces.place` decided this again at the zone, so a vertex
    /// between the zone and the tolerance of an edge was the edge's pave and "inside" the
    /// face, a touch (the research review, 2026-11-14: one decision, one place).
    fn placeIn(self: *Filler, k: usize, f: types.FaceIndex, q: Vec3, v: ?u32) Error!in_face.Place {
        return switch (try self.placedIn(k, f, q, v)) {
            .inside => .inside,
            .outside => .outside,
            .boundary => .boundary,
            .at_tolerance => |c| self.atTolerance(c.measured, c.limit, .of(.face, @backingInt(f))),
        };
    }

    /// `placeIn`'s answer not yet taken: at the tolerance a verdict, for a decision of two
    /// faces to settle together (`placeInBoth`).
    fn placedIn(self: *Filler, k: usize, f: types.FaceIndex, q: Vec3, v: ?u32) Error!in_face.Placed {
        if (v) |m| if (try self.paveOfFace(k, f, m)) return .boundary;
        return in_face.placeWithin(self.p.decide, self.p.boundaryOf(k), self.body(k), f, q, if (v) |m| self.p.gaps.items[m] else 0, try self.edgesOf(k, f), self.diag);
    }

    /// Where `q` lies against face `fa` of the first operand and face `fb` of the second,
    /// or null when it is outside either: outside one settles it whatever the other, at the
    /// tolerance too, so the two are asked before either refuses and the answer is the same
    /// whichever operand comes first (Kleene's strong "and", as `canonical.both`). A section
    /// segment's middle lay outside a hull's face and the tolerance to rounding from an edge
    /// of a wall's: the hull first, it was no part of where the two meet; the wall first,
    /// the union was refused `at_tolerance` (the ReleaseSafe session on e83d2a0e, dl,
    /// 2026-11-22).
    /// `own` the faces whose own pave block `q` is the middle of: on that face's boundary by
    /// the paves' record, not measured (`ownBlock`).
    fn placeInBoth(self: *Filler, fa: types.FaceIndex, fb: types.FaceIndex, q: Vec3, own: [2]bool) Error!?[2]in_face.Place {
        const placed = [2]in_face.Placed{
            if (own[0]) .boundary else try self.placedIn(0, fa, q, null),
            if (own[1]) .boundary else try self.placedIn(1, fb, q, null),
        };
        if (placed[0] == .outside or placed[1] == .outside) return null;
        var places: [2]in_face.Place = undefined;
        for (placed, [2]types.FaceIndex{ fa, fb }, &places) |one, f, *place| place.* = switch (one) {
            .inside => .inside,
            .boundary => .boundary,
            .outside => unreachable,
            .at_tolerance => |c| return self.atTolerance(c.measured, c.limit, .of(.face, @backingInt(f))),
        };
        return places;
    }

    /// Where merged vertex `v` lies on face `f` of operand `k` (`plane` its plane): on its
    /// boundary when the paves put it on one of the face's edges (`paveOfFace`, the record
    /// `Paves.boundary` holds); else null when beyond its reach of the plane or outside the
    /// face, either settling it whatever the other, and its place (`placeIn`) otherwise. At
    /// its reach of the plane to rounding it is refused only where the height decides,
    /// inside the face or on its boundary. One decision for vertex–face, edge–face's paves
    /// and the feature-size rule: each asked the plane first and refused a vertex at its
    /// reach of it over the notch of an L-shaped face, outside it (step 1 of closing M4,
    /// order symmetry).
    fn placeOnFace(self: *Filler, k: usize, f: types.FaceIndex, plane: Plane, v: u32) Error!?in_face.Place {
        const at = try self.faceVerdict(k, f, plane, v);
        return if (try self.settle(at.on, .of(.face, @backingInt(f)))) at.place else null;
    }

    /// `placeOnFace`'s verdict, not yet taken (a decision of several vertices combines
    /// theirs first, `canonical.either`), with the place where it is not apart. A pave of
    /// one of the face's edges is on the face by the paves' record, never measured against
    /// its plane again (D28; OCCT fills a face's `VerticesOn` from its edges' pave blocks):
    /// within its reach of the edge, it can lie past its reach of the plane where the edge
    /// itself lies off it within the operand's tolerance. A union's corner of a plate lay
    /// 9.9e-5 off the plane of a hull's face it touched along a line, and a wall's edge
    /// crossed the hull's edge from that corner and the plate's upright corner edge 4e-4
    /// under it, one merged vertex a pave of both, 2.5e-4 from the hull's edge and 3.5e-4
    /// from its face's plane: by the plane the feature-size rule found it on the plate's
    /// end and not the hull's face, and let the two come within reach of one vertex away
    /// from where they meet, while the face–face pairs read the record and cut the wall's
    /// side, in one plane with the plate's end, along the hull's face's section across the
    /// end, which the end's imprint did not (`imprint_unmatched`; the locus_solids session
    /// on 42ba0dd6, gb). By the record, refused `below_feature_size`.
    fn faceVerdict(self: *Filler, k: usize, f: types.FaceIndex, plane: Plane, v: u32) Error!struct { on: Verdict, place: in_face.Place } {
        if (try self.paveOfFace(k, f, v)) return .{ .on = .same, .place = .boundary };
        const height = self.planeVerdict(plane, v);
        if (height == .apart) return .{ .on = .apart, .place = .outside };
        const place = try self.placeIn(k, f, self.p.point(v), v);
        return .{ .on = if (place == .outside) .apart else height, .place = place };
    }

    /// Face `f` of operand `k`'s edges in trees, when it has many; built on first asking.
    /// Their reach is the farthest `placeIn` asks: the tolerance, a point's gap and an
    /// edge's (`Paves.boundaryOf`, the zone at most each), the zone the edge's merged ends
    /// lie within of its own (the trees hold its own) and D27's band.
    fn edgesOf(self: *Filler, k: usize, f: types.FaceIndex) Error!?*const face_edges.FaceEdges {
        const entry = try self.indexed[k].getOrPut(self.allocator, @backingInt(f));
        if (!entry.found_existing) {
            entry.value_ptr.* = null;
            var count: usize = 0;
            var loops = traverse.Loops.init(self.body(k), f);
            while (loops.next() catch return corrupt(self.diag)) |l| {
                var it = traverse.Coedges.init(self.body(k), l);
                while (it.next() catch return corrupt(self.diag)) |_| count += 1;
            }
            if (count >= face_edges.INDEXED_AT_LEAST) {
                const p = self.p;
                entry.value_ptr.* = try face_edges.FaceEdges.build(self.allocator, self.body(k), f, p.tol.xsect + 3 * p.tol.zone + p.rounding, self.diag);
            }
        }
        return if (entry.value_ptr.*) |*index| index else null;
    }

    /// Whether merged vertex `v` is a pave of an edge of face `f` of operand `k` (or the
    /// vertex of one of its loops without edges): the edges whose paves hold `v` (`paved`)
    /// looked up among the face's (`rimOf`), not the face's every edge's paves scanned. A
    /// face of a 1000-sided prism has 1000 edges, and every vertex–face question asks this
    /// first (`faceVerdict`): scanning took 60 of the 330 ms of the union of two such prisms.
    fn paveOfFace(self: *Filler, k: usize, f: types.FaceIndex, v: u32) Error!bool {
        const rim = try self.rimOf(k, f);
        for (rim.lone) |w| if (self.p.vertex_of[k][@backingInt(w)] == v) return true;
        if (v >= self.paved_first.items.len) return false;
        var i = self.paved_first.items[v];
        while (i != NONE) : (i = self.paved.items[i].next) {
            const entry = self.paved.items[i];
            if (entry.operand == k and rim.has(entry.edge)) return true;
        }
        return false;
    }

    /// Face `f` of operand `k`'s `Rim`, built on first asking: its loops and their coedges
    /// in order.
    fn rimOf(self: *Filler, k: usize, f: types.FaceIndex) Error!Rim {
        const operand = self.body(k);
        if (self.rims[k].len == 0) {
            self.rims[k] = try self.allocator.alloc(?Rim, operand.faces.items.len);
            @memset(self.rims[k], null);
        }
        const slot = &self.rims[k][@backingInt(f)];
        if (slot.*) |rim| return rim;
        // Each edge with its place, and the corners
        var placed: std.ArrayList([2]u32) = .empty;
        defer placed.deinit(self.allocator);
        var corners: std.ArrayList(u32) = .empty;
        defer corners.deinit(self.allocator);
        var lone: std.ArrayList(types.VertexIndex) = .empty;
        defer lone.deinit(self.allocator);
        var loops = traverse.Loops.init(operand, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            if (operand.loop(l).vertex != .none) {
                try lone.append(self.allocator, operand.loop(l).vertex);
                try corners.append(self.allocator, @backingInt(operand.loop(l).vertex));
            }
            var it = traverse.Coedges.init(operand, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                try placed.append(self.allocator, .{ @backingInt(operand.coedge(c).edge), @intCast(placed.items.len) });
                try corners.append(self.allocator, @backingInt(operand.coedgeStart(c)));
            }
        }
        std.mem.sort([2]u32, placed.items, {}, lessPair);
        std.mem.sort(u32, corners.items, {}, std.sort.asc(u32));
        var rim: Rim = .{};
        errdefer rim.deinit(self.allocator);
        rim.edges = try self.allocator.alloc(u32, placed.items.len);
        rim.places = try self.allocator.alloc(u32, placed.items.len);
        for (placed.items, rim.edges, rim.places) |pair, *e, *at| {
            e.* = pair[0];
            at.* = pair[1];
        }
        rim.corners = try corners.toOwnedSlice(self.allocator);
        rim.lone = try lone.toOwnedSlice(self.allocator);
        slot.* = rim;
        return rim;
    }

    /// Adds `pave` to edge `e` of operand `k`, and the edge to the pave's vertex's `paved`.
    fn appendPave(self: *Filler, k: usize, e: types.EdgeIndex, pave: Pave) Error!void {
        try self.p.edge_paves[k][@backingInt(e)].append(self.allocator, pave);
        self.paves_added += 1;
        const v = pave.vertex;
        // No question asks of no merged vertex
        if (v == NONE) return;
        const first = &self.paved_first;
        if (v >= first.items.len) try first.appendNTimes(self.allocator, NONE, v + 1 - first.items.len);
        try self.paved.append(self.allocator, .{ .operand = @intCast(k), .edge = @backingInt(e), .next = first.items[v] });
        first.items[v] = @intCast(self.paved.items.len - 1);
    }

    /// Whether edge `ea` of the first operand and edge `eb` of the second have a merged
    /// vertex among both their paves (their ends among them).
    fn sharePave(self: *const Filler, ea: types.EdgeIndex, eb: types.EdgeIndex) bool {
        for (self.p.edge_paves[0][@backingInt(ea)].items) |pave| if (self.hasPave(1, eb, pave.vertex)) return true;
        return false;
    }

    fn hasPave(self: *const Filler, k: usize, e: types.EdgeIndex, v: u32) bool {
        for (self.p.edge_paves[k][@backingInt(e)].items) |pave| if (pave.vertex == v) return true;
        return false;
    }

    /// Where `q` lies along edge `e` of operand `k` (null for an edge of no length): its
    /// parameter from start (0) to end (1), its distance from the segment between the
    /// edge's merged ends and from the edge's line between their feet (`edgeDistance`,
    /// `lineDistance`: the readings every "on" of a point and an edge takes,
    /// `onEdgeVerdict`), and whether its foot is in an
    /// end's strip, outside the edge's shrunk range (OCCT's `IntTools_ShrunkRange`):
    /// within the intersection tolerance and the end's gap of either end, where the end's
    /// ball holds it. `short` is whether the shrunk range is shorter than twice the
    /// tolerance: a pave there would leave a piece too short to be an edge. Both are
    /// distances decided as every distance here is (D27): a foot at a strip's bound to
    /// rounding was a pave or the strip's refusal by the rounding a placement moved (the
    /// 10K session on 6007ab01, 2026-11-18: a hull's corner 1e-17 from the bound of a box
    /// edge's strip).
    ///
    /// The lengths along the edge are its line's, the record its pieces keep (D28; OCCT
    /// takes the shrunk range on the edge's curve): a piece's range is its ends' feet on
    /// the line (`pipeline.Provenance.piece`), which the checker measures
    /// (`check.edgeLength`). Measured along the segment between the merged ends, which an
    /// end moved by a merge tilts off the line, a box's corner put on another box's edge
    /// by that end's gap had its foot 2e-5 + 4e-11 from the edge's other end, outside the
    /// strip, while its piece was 2e-5 − 6e-14 on the line: the checker refused the union's
    /// edge as too short, and simplify could not collapse it at the corner, where the
    /// first box touched the second (find fm, 2026-11-29).
    fn along(self: *const Filler, k: usize, e: types.EdgeIndex, q: Vec3) ?Along {
        const v = self.ends(k, e);
        const p0 = self.p.point(v[0]);
        const p1 = self.p.point(v[1]);
        const d = vec.sub(p1, p0);
        const len_sq = vec.lengthSq(d);
        if (len_sq == 0) return null;
        const s = vec.dot(vec.sub(q, p0), d) / len_sq;
        const line = self.body(k).geometry.curve(self.body(k).edge(e).curve).line;
        const t0 = line.project(p0);
        const t1 = line.project(p1);
        const way: f64 = if (t1 < t0) -1 else 1;
        const from_start = (line.project(q) - t0) * way;
        const span = (t1 - t0) * way;
        const xsect = self.p.tol.xsect;
        const lo = xsect + self.p.gaps.items[v[0]];
        const hi = xsect + self.p.gaps.items[v[1]];
        return .{
            .s = s,
            .distance = self.edgeDistance(k, e, q),
            .off_line = self.lineDistance(k, e, q),
            .from_start = from_start,
            .span = span,
            .lo = lo,
            .hi = hi,
            .strip = canonical.either(self.p.decide.within(from_start, lo), self.p.decide.within(span - from_start, hi)),
            .short = self.p.decide.within(span - lo - hi, 2 * xsect),
        };
    }

    /// `distance` from the segment between the merged ends, `off_line` from the edge's
    /// line between their feet: the one reading of each (`Paves.edgeDistance`,
    /// `Paves.lineDistance`), which vertex–edge, an end's strip, a weld and the paves'
    /// canary decide by alike. Read here by vertex–edge's own computation (the foot on the
    /// line through the merged ends, taken from the edge's start), a crossing 2e-5 and
    /// 5.69e-14 from a hull's edge with no gap, its foot as far from the edge's end, was
    /// 2.0000000056974443e-5 off, apart by a hair past D27's band, and 2.00000000567524e-5
    /// read from the end nearer it, at the reach to rounding: a pair the paves never
    /// refused, which the canary stopped (find jh, 2026-12-11). `from_start` and `span`:
    /// the foot's distance from the start and the end's, along the edge's line; `lo` and `hi`: the start's and the end's strips (the
    /// tolerance and the end's gap), which `strip` and `short` decide by.
    const Along = struct { s: f64, distance: f64, off_line: f64, from_start: f64, span: f64, lo: f64, hi: f64, strip: Verdict, short: Verdict };

    /// Whether a point with gap `gap` (reaching the tolerance and that gap), `chord` from the
    /// segment between edge `e`'s merged ends and `line` from the edge's line, lies on the
    /// edge: within that reach and the edge's gap of the segment, or within the reach of
    /// the line (`incidence.Decider.onCurve`, as `in_face.placeWithin` reads a face's
    /// boundary by its edges' curves). The segment is the edge as the paves cut it; the
    /// line is the record its pieces keep (D28), which a boolean's result may hold the
    /// intersection tolerance off its ends (a run joined on one of its edges' lines,
    /// `simplify.hold`), so a point within reach of the line and beyond it of the segment
    /// would lie that near a piece it is no vertex of: a hull's corner 2.5e-5 up a union's
    /// vertical edge from its bottom corner, 2.55e-5 from the bottom edge's segment and
    /// 1.1e-5 from its line, 1.5e-5 above the edge's ends; taken as off the edge, the
    /// intersection kept a sliver of the hull's side 2.5e-5 tall between the corner, the
    /// hull's edge crossing the bottom edge and that edge's piece, whose line crossed the
    /// hull's edge inside the sliver: a loop wound backwards (find gm). Either reading
    /// holding settles it (`canonical.either`), so neither is asked first: the one
    /// predicate, `incidence.Decider.onEdgeOrLine` (`Paves.onEdgeVerdict`, which the
    /// paves' canary asks too, `Paves.misread`).
    fn onEdgeVerdict(self: *const Filler, k: usize, e: types.EdgeIndex, chord: f64, line: f64, gap: f64) Verdict {
        return self.p.onEdgeVerdict(k, e, chord, line, gap);
    }

    /// Whether `at`, a point on edge `e` (within its reach of it), is in an end's strip;
    /// refused at a strip's bound to rounding, where a pave and the strip's refusal hang on
    /// the rounding.
    fn inStrip(self: *Filler, at: Along, e: types.EdgeIndex) Error!bool {
        return self.settle(at.strip, .of(.edge, @backingInt(e)));
    }

    /// Merged vertex `v`, not an end of edge `e` of operand `k`, within the tolerance and
    /// its gap of the edge with its foot in an end's strip (`along`'s, where the end's ball
    /// keeps the edge from being split): too near the end to split the edge at, too far
    /// from it to be it. Refused (`TooSmallEdge`, as an edge too short to split; OCCT
    /// validates its pave blocks after splitting), never skipped: the faces about the edge
    /// would meet it where the edge has no vertex (a tetrahedron's apex 1.5e-5 up a box's
    /// edge from its end and 1.5e-5 off it, at a tolerance of 2e-5: a fragment's loop split
    /// where the interferences found no point).
    fn endStrip(self: *Filler, k: usize, e: types.EdgeIndex, v: u32, split: SplitAt) Error!void {
        const at_ends = self.ends(k, e);
        if (v == at_ends[0] or v == at_ends[1]) return;
        return self.stripAt(k, e, self.p.point(v), self.p.gaps.items[v], split);
    }

    /// `endStrip` for a point `q` with gap `gap`, not yet a merged vertex: refused when
    /// on edge `e` of operand `k` (`onEdgeVerdict`) with its foot in an end's strip. Both
    /// readings reach round their ends: the segment to its end's point (`edgeDistance`,
    /// within the reach and the edge's gap), the line to its ends' feet (`lineDistance`),
    /// which no vertex holds where the line lies off its ends. A point within reach of an
    /// end and not merged with the end vertex (vertex–vertex, before) is on the edge at
    /// its end, whichever side of the end its foot falls, never the end vertex. Read as
    /// nothing past the segment's end, the segment's verdict hung on the rounding of the
    /// foot where the edge's gap (its ends' larger) passes its end vertex's: a crossing
    /// 3.16e-5 beside an end with no gap (a reach of 3e-5), the other end's gap 5e-6, its
    /// foot at the end exactly, was on the edge in place and refused, and mirrored, a
    /// rounding past the end, off it and the union made (find ih, 2026-12-09). A wedge's
    /// ridge crossed a block's upright edge 3.2e-5 under its corner, 1.5e-5 from the end
    /// of the front's top edge's line, which a union had left 1.8e-5 under the corner (a
    /// run joined on one of its edges' lines); read past the segment's end as off the edge,
    /// the front kept a sliver between the corner, the crossing and the top edge's piece,
    /// whose line crossed the sliver's third side: a loop wound backwards (the edge
    /// matrix's off-end family, 2026-12-02).
    fn stripAt(self: *Filler, k: usize, e: types.EdgeIndex, q: Vec3, gap: f64, split: SplitAt) Error!void {
        const at = self.along(k, e, q) orelse return;
        if (!try self.settle(self.onEdgeVerdict(k, e, at.distance, at.off_line, gap), .of(.edge, @backingInt(e)))) return;
        // Reported at the end whose strip it is nearer inside of: its distance and its strip
        const at_start = at.from_start - at.lo <= at.span - at.from_start - at.hi;
        const measured = if (at_start) at.from_start else at.span - at.from_start;
        return self.diag.fail(error.TooSmallEdge, .{ .code = .edge_too_short, .entity = .of(.edge, @backingInt(e)), .label = tooSmallLabel(k, self.stage.*, split), .measured = @max(0, measured), .threshold = if (at_start) at.lo else at.hi });
    }

    /// Merged vertex `v` as a pave of edge `e` of operand `k` at `at`; `TooSmallEdge`,
    /// naming the edge, when the edge cannot be split.
    fn addPave(self: *Filler, k: usize, e: types.EdgeIndex, v: u32, at: Along, split: SplitAt) Error!void {
        // The span along the line against what `short` decides: both ends' strips and twice
        // the tolerance between them
        if (try self.settle(at.short, .of(.edge, @backingInt(e)))) return self.diag.fail(error.TooSmallEdge, .{ .code = .edge_too_short, .entity = .of(.edge, @backingInt(e)), .label = tooSmallLabel(k, self.stage.*, split), .measured = at.span, .threshold = at.lo + at.hi + 2 * self.p.tol.xsect });
        try self.appendPave(k, e, .{ .vertex = v, .s = at.s });
        self.p.reach.items[v] = @max(self.p.reach.items[v], at.distance);
        self.tally();
    }

    /// One interference of the class under way found.
    fn tally(self: *Filler) void {
        self.p.found[interferenceIndex(self.stage.*)] += 1;
    }

    // --- vertex–edge ---

    /// Every merged vertex holding no vertex of an operand, against that operand's edges.
    /// The vertices are decided each on its own, in the order they were merged in (the
    /// first operand's storage order, then the second's): a set no measure orders, its
    /// refusals gathered and the first by `Code.outranks` reported (`diagnostics.Refusals`,
    /// architecture §4.1), as OCCT's `PerformVE` intersects every pair of the class before
    /// it stops. Taken as the first found, two tetrahedra's apexes near a box's bottom front
    /// edge, one the edge's reach from its middle to rounding and the other in its start
    /// strip, were refused `at_tolerance` as stored and `edge_too_short` with the second
    /// operand renumbered (the audit of 2026-12-14, P1).
    fn vertexEdge(self: *Filler) Error!void {
        const count = self.p.points.items.len;
        var refusals: diagnostics.Refusals = .{};
        for (0..count) |v| {
            const owners = self.p.owners.items[v];
            for (0..2) |k| {
                if (owners & (@as(u2, 1) << @intCast(k)) != 0) continue;
                const mark = diagnostics.Refusals.mark(self.diag);
                self.onEdges(k, @intCast(v), null) catch |err| try refusals.caught(self.diag, mark, err);
            }
        }
        return refusals.settle(self.diag);
    }

    /// Merged vertex `v`, where edge–edge or edge–face met (`weld`), against every edge of
    /// both operands but `made_on`, the edges it was found on (each operand's, or none of
    /// a face's): vertex–edge again (`onEdges`), the one decision of a vertex on an edge,
    /// for a crossing as for an operand's vertex, and against the edges of the operand
    /// whose edge it is on as well: it may lie within reach of another edge meeting that
    /// edge at a corner (features that meet, which the operand precondition lets come as
    /// near as they do), off the corner itself. Edge–face asked only the other operand's
    /// edges, and only of a crossing on the face's boundary: a wall's face crossed an edge
    /// of a union 2.24e-5 from the edge's corner, beyond the corner's reach (2e-5), and
    /// 2.08e-5 from the corner's other edge, on it by that edge's gap (5e-6, its far end's)
    /// with its foot 8.3e-6 from the corner, in the edge's end strip; the edge was neither
    /// split nor refused there. The paves' canary stopped it; without it the difference
    /// was refused `pinched`, and at ten times the zone a union `sliver_face` (finds gu
    /// and gt, 2026-12-03). Now refused `edge_too_short`, as vertex–edge refuses a vertex
    /// there.
    fn crossingOnEdges(self: *Filler, v: u32, made_on: [2]?types.EdgeIndex) Error!void {
        var refusals: diagnostics.Refusals = .{};
        for (made_on, 0..) |e, k| {
            const mark = diagnostics.Refusals.mark(self.diag);
            self.onEdges(k, v, e) catch |err| try refusals.caught(self.diag, mark, err);
        }
        return refusals.settle(self.diag);
    }

    /// Merged vertex `v` as a pave of every edge of operand `k` it lies on (within the
    /// tolerance, its gap and the edge's: `incidence.Decider.onEdge`), but `skip`. Each
    /// edge is decided on its own (`onEdge`), in the edges' storage order: its refusals
    /// gathered and the first by `Code.outranks` reported (`diagnostics.Refusals`), so the
    /// code does not hang on which edge is stored first.
    fn onEdges(self: *Filler, k: usize, v: u32, skip: ?types.EdgeIndex) Error!void {
        const q = self.p.point(v);
        const Collect = struct {
            out: [64]u32 = undefined,
            count: usize = 0,
            fn visit(c: *@This(), item: u32) bool {
                if (c.count == c.out.len) return false;
                c.out[c.count] = item;
                c.count += 1;
                return true;
            }
        };
        var collect: Collect = .{};
        // Asked of a crossing after the class that made it, which a refusal names
        const split: SplitAt = if (self.stage.* == .vertex_edge) .own else .crossing;
        // The trees' boxes are grown by the tolerance, the edge's gap and D27's band; the
        // vertex reaches by its gap too
        self.edge_tree[k].query(Box3.ofPoint(q).inflated(self.p.gaps.items[v]), &collect, Collect.visit);
        if (collect.count == collect.out.len) return self.diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "edges near one vertex", .measured = @floatFromInt(collect.count) });
        work.add(.pave_pairs, collect.count);
        std.mem.sort(u32, collect.out[0..collect.count], {}, std.sort.asc(u32));
        var refusals: diagnostics.Refusals = .{};
        for (collect.out[0..collect.count]) |item| {
            const e = self.edges[k][item];
            if (skip != null and skip.? == e) continue;
            const mark = diagnostics.Refusals.mark(self.diag);
            self.onEdge(k, e, v, q, split) catch |err| try refusals.caught(self.diag, mark, err);
        }
        return refusals.settle(self.diag);
    }

    /// Merged vertex `v` at `q` as a pave of edge `e` of operand `k`, when on it: refused
    /// in an end's strip (`endStrip`) or where the edge cannot be split (`addPave`).
    fn onEdge(self: *Filler, k: usize, e: types.EdgeIndex, v: u32, q: Vec3, split: SplitAt) Error!void {
        if (self.hasPave(k, e, v)) return;
        const at = self.along(k, e, q) orelse return;
        // In an end's strip `endStrip` asks whether the vertex is on the edge; elsewhere
        // it is asked first, so that only a vertex on the edge is refused at a strip's
        // bound
        if (at.strip != .same and !try self.settle(self.onEdgeVerdict(k, e, at.distance, at.off_line, self.p.gaps.items[v]), .of(.edge, @backingInt(e)))) return;
        if (try self.inStrip(at, e)) try self.endStrip(k, e, v, split) else try self.addPave(k, e, v, at, split);
    }

    // --- edge–edge ---

    /// Every pair of edges of `a` and `b` crossing within the tolerance and both edges'
    /// gaps (`incidence.Decider.edgesMeet`: by the tolerance alone, a box's edge between
    /// corners with gaps of 3.5e-5, its face in another's plane by those gaps, was apart
    /// from an edge of that face crossing it 2.15e-4 off at a tolerance of 2e-4, and the
    /// crossing was put on the face beside it, not on the edge: the 10K session,
    /// 2026-11-16), or by an edge's line (`crossingOf`), away from their ends, gives a
    /// merged vertex on both, tried against every other edge too. Two straight edges meet
    /// once: a pave both already have (an end on the other edge,
    /// vertex–edge's; ends merged, vertex–vertex's; an earlier crossing) is where they
    /// meet, however far the computed crossing is from it, as edge–face takes a pave the
    /// edge has on the face. At a shallow angle two edges stay within the tolerance of
    /// each other along a stretch many times it (`xsect / sin θ`), and a second vertex
    /// there made the faces about them meet twice (the solids fuzzer, 2026-11-16: a box's
    /// corner on a plate's edge, the box's edge along it at 0.007 rad, crossing it again
    /// 0.0044 on; the result's faces passed through each other). A crossing in an end's
    /// strip is then one the end does not stand for (the two would share it): refused as
    /// `endStrip` refuses it, never skipped, which left the place to whichever of
    /// edge–face's crossings came first (the locus fuzzer, the same day: a hull's corner
    /// 2.2e-4 from a plate's edge, its edge passing the plate's 9.8e-5 away 2e-4 from the
    /// corner, made one way round and refused the other). The pairs are taken nearest
    /// first (by the distance between their lines; pairs as near the steeper first, by
    /// the sine of the angle between the lines; pairs as near and as steep to rounding a
    /// set, `crossTied`): which crossing becomes the merged vertex, and which others then share it,
    /// is the nearest meeting's, the least uncertain, never the edges' numbering. In the
    /// numbering's order a near miss came first and stood for the meeting: a
    /// tetrahedron's apex 2.5e-5 from a hull's edge, one of its edges crossing that edge
    /// exactly and two others passing it 6.9e-6 and 1.6e-5 away; the exact crossing
    /// first, the others shared its vertex and the union was made, the two near misses
    /// first (the solids mirrored, the hull's edges numbered otherwise), two vertices
    /// 2.24e-5 apart and the union refused `below_feature_size` (cg's family, cj,
    /// 2026-11-22). Pairs as near are common: an edge parallel to a face, the tolerance
    /// less a hair over it, is as near every edge of the face it passes. Of two crossings
    /// of one edge with two others, the steeper's point is the nearer to the other's
    /// line (their distance times the shallower's sine, against times the steeper's), so
    /// the steeper's vertex can stand for both where either can, then on both edges and
    /// the shallower pair sharing it. In the numbering's order a box's edge 1e-5 inside a
    /// solid's bottom, passing a corner of it 3.6e-5 away, crossed the corner's two edges
    /// of the bottom 4.4e-5 apart, at 76° and 34°: the steep crossing first, its vertex
    /// 2.43e-5 from the other edge, on it, and the union made; the shallow one first
    /// (the solids mirrored), its vertex 4.27e-5 from the steep edge, within reach of
    /// both faces of that edge, and the union refused `below_feature_size` (find ft,
    /// 2026-11-29). OCCT merges the
    /// new vertices whose tolerances meet into one at their box's centre
    /// (`BOPAlgo_PaveFiller::TreatNewVertices`), growing its tolerance; with the
    /// tolerance fixed that vertex's gap passed the zone, and both refused.
    fn edgeEdge(self: *Filler) Error!void {
        var pairs = try self.overlapping(&self.edge_tree[0], &self.edge_tree[1]);
        defer pairs.deinit(self.allocator);
        // Each pair's meeting by its readings, then the pairs taken nearest first
        var candidates: std.ArrayList(Crossing) = .empty;
        defer candidates.deinit(self.allocator);
        try candidates.ensureTotalCapacity(self.allocator, pairs.items.len);
        for (pairs.items) |pair| {
            const ea = self.edges[0][pair[0]];
            const eb = self.edges[1][pair[1]];
            candidates.appendAssumeCapacity(self.crossingOf(ea, eb) orelse continue);
        }
        std.mem.sort(Crossing, candidates.items, {}, Crossing.nearer);
        // As near to rounding, the steeper first: the gaps of edges that meet are roundings
        // of zero, and ordered by them exactly three edges from one corner crossing another
        // edge near it, their crossings 1.25e-5 apart along it, were taken in an order a
        // move changed, the merged vertex the first one's (gaps 0, 5.6e-17 and 4.4e-16): one
        // vertex fewer in the result moved whole (the locus session's find hw on 6b2acd45)
        Crossing.steeperAsNear(candidates.items, self.p.tol);
        // Pairs as near and as steep to rounding decided as a set (`crossTied`), never in
        // the order their edges are stored in
        var i: usize = 0;
        while (i < candidates.items.len) {
            var j = i + 1;
            while (j < candidates.items.len and candidates.items[j].tiedWith(candidates.items[i], self.p.tol)) j += 1;
            try self.crossTied(candidates.items[i..j]);
            i = j;
        }
    }

    /// Edge–edge's pairs in `tied`, as near and as steep to rounding (`Crossing.tiedWith`):
    /// a set no measure orders, decided as a set as edge–face's crossings as steep are
    /// (`edgeFace`, `tiedBalls`) and as OCCT merges the new vertices of an interference
    /// class (`BOPAlgo_PaveFiller::TreatNewVertices`). The crossings of the pairs whose
    /// edges meet as the paves stand before the set (`pairMeets`) are merged into balls
    /// (`ballsOf`: those one with another joined, the sets' balls joined until none are
    /// one), and each pair is then crossed at its ball (`cross`). Its refusals are
    /// gathered and the first by `Code.outranks` reported (`diagnostics.Refusals`), as
    /// OCCT's pave filler intersects every pair of a class and collects their alerts
    /// before it stops (`PerformEE`, `HasErrors`). Taken in their order, the first pair's
    /// crossing became the merged vertex, the others joining it, and the first pair
    /// refusing named the refusal, both by the order the operands store their edges in: a
    /// tetrahedron's corner on a chain's face off its corners' plane, its two edges
    /// crossing the face's edge mirror images of each other, put the union's vertex
    /// 2.4e-5 apart across the tied plane as stored and renumbered; two plates nudged 0.5
    /// and 1.25 tolerances apart, a corner's upright edge crossing the other plate's bottom
    /// and top edges at one distance and angle 2 apart, were refused `at_tolerance` at the
    /// bottom crossing as stored and `edge_too_short` at the top one renumbered (the edge
    /// matrix's renumbered-operand move, 2026-12-13). Merged at their ball, the
    /// tetrahedron's crossings lie 3e-5 from an edge each passes within 2e-5 of:
    /// `below_feature_size` wherever the operands are stored (Leo, 2026-12-14).
    fn crossTied(self: *Filler, tied: []const Crossing) Error!void {
        var refusals: diagnostics.Refusals = .{};
        if (tied.len == 1) {
            if (try self.pairMeets(tied[0])) try self.cross(tied[0], .{ .centre = tied[0].mid, .gap = tied[0].gap / 2 });
            return;
        }
        const balls = try self.allocator.alloc(?Ball, tied.len);
        defer self.allocator.free(balls);
        @memset(balls, null);
        const met = try self.allocator.alloc(bool, tied.len);
        defer self.allocator.free(met);
        @memset(met, false);
        {
            const mark = diagnostics.Refusals.mark(self.diag);
            self.tiedCrossings(tied, balls, met, &refusals) catch |err| try refusals.caught(self.diag, mark, err);
        }
        // Each pair that met as the paves stood before the set crossed, at its ball: never
        // asked again after another pair of the set has paved (the audit of 2026-12-14, P6)
        for (tied, balls, met) |c, ball, m| {
            if (!m) continue;
            const mark = diagnostics.Refusals.mark(self.diag);
            self.cross(c, ball orelse .{ .centre = c.mid, .gap = c.gap / 2 }) catch |err| try refusals.caught(self.diag, mark, err);
        }
        return refusals.settle(self.diag);
    }

    /// The balls of edge–edge's crossings in `tied` (`out[i]` for `tied[i]`; null for a
    /// pair whose edges do not meet as the paves stand before the set, or that refuses, its
    /// refusal gathered in `refusals`): `ballsOf` their crossings, as `tiedBalls` merges
    /// edge–face's. `met[i]`: whether pair `i`'s edges meet as the paves stand before the
    /// set (`pairMeets`), the one reading `crossTied` crosses by.
    fn tiedCrossings(self: *Filler, tied: []const Crossing, out: []?Ball, met: []bool, refusals: *diagnostics.Refusals) Error!void {
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(self.allocator);
        var gaps: std.ArrayList(f64) = .empty;
        defer gaps.deinit(self.allocator);
        var members: std.ArrayList(usize) = .empty;
        defer members.deinit(self.allocator);
        for (tied, 0..) |c, i| {
            const mark = diagnostics.Refusals.mark(self.diag);
            if (!(self.pairMeets(c) catch |err| {
                try refusals.caught(self.diag, mark, err);
                continue;
            })) continue;
            met[i] = true;
            try points.append(self.allocator, c.mid);
            try gaps.append(self.allocator, c.gap / 2);
            try members.append(self.allocator, i);
        }
        if (points.items.len < 2) return;
        const balls = try self.allocator.alloc(Ball, points.items.len);
        defer self.allocator.free(balls);
        try self.ballsOf(points.items, gaps.items, balls, .of(.edge, @backingInt(tied[members.items[0]].ea)));
        for (members.items, balls) |i, ball| out[i] = ball;
    }

    /// Whether the edges of pair `c` meet where the paves stand: not at a pave both have
    /// (where they meet already), within reach of each other, and away from either's ends'
    /// strips (a crossing there is refused, `stripAt`, or lies past the edge's reach).
    fn pairMeets(self: *Filler, c: Crossing) Error!bool {
        if (self.sharePave(c.ea, c.eb)) return false;
        if (!try self.settle(c.verdict, .of(.edge, @backingInt(c.ea)))) return false;
        // On both edges: in an end's strip refused
        var in_strip = false;
        for ([2]usize{ 0, 1 }, [2]types.EdgeIndex{ c.ea, c.eb }, [2]Along{ c.at_a, c.at_b }) |k, e, at| {
            if (!try self.inStrip(at, e)) continue;
            try self.stripAt(k, e, c.mid, c.gap / 2, .own);
            in_strip = true;
        }
        return !in_strip;
    }

    /// Pair `c`'s crossing welded at `ball` (its set's, `crossTied`), a pave of both edges
    /// and tried against every other edge too.
    fn cross(self: *Filler, c: Crossing, ball: Ball) Error!void {
        const v = try self.weld(ball.centre, ball.gap, .{ .{ .edge = .{ .k = 0, .e = c.ea } }, .{ .edge = .{ .k = 1, .e = c.eb } } });
        for ([2]usize{ 0, 1 }, [2]types.EdgeIndex{ c.ea, c.eb }) |k, e| {
            if (self.hasPave(k, e, v)) continue;
            const at = self.along(k, e, self.p.point(v)) orelse continue;
            if (try self.inStrip(at, e)) continue;
            try self.addPave(k, e, v, at, .own);
        }
        try self.crossingOnEdges(v, .{ c.ea, c.eb });
    }

    /// Where edges `ea` of the first operand and `eb` of the second meet, decided once over
    /// each edge's two readings (`onEdgeVerdict`'s): the segment between its merged ends,
    /// within the edge's gap of which the edge lies, and its line between their feet, the
    /// record its pieces keep (D28), exact. Two readings meet within the tolerance and the
    /// gaps of those that are segments (`incidence.Decider.edgesMeet`); either pairing
    /// meeting settles it (`canonical.either`), so none is asked first. A boolean's result
    /// can hold an edge's line the tolerance off its ends (a run joined on one of its
    /// edges' lines, `simplify.hold`): a wedge's ridge at 0.3 rad to such an edge, 2.24e-5
    /// from its segment and 1e-5 from its line, met it by the line alone; read by the
    /// segments alone, the ridge passed the edge, while its crossing of the edge's face,
    /// 1.4e-5 from the line, was on the edge by vertex–edge's line reading, and the edge
    /// crossed the wedge's two faces beside it: three paves where the ridge met the edge
    /// once, the union's edge with four coedges (the edge matrix's off-end family,
    /// 2026-12-02). The crossing is the segments' where they meet, as before; else the
    /// nearest pairing's that meets (OCCT's `IntTools_EdgeEdge` meets the edges' curves
    /// within their tolerances). Null for an edge of no length. Each reading is measured
    /// to its nearest points (`incidence.segmentsNearest`: the same whichever operand is
    /// first and whichever end each edge starts at), reaching round its ends as along it,
    /// as vertex–edge reads an edge (`incidence.segmentDistance`, find ih): an edge
    /// passing beside another's end within the two edges' reach meets it there, in the
    /// end's strip, and is refused (`stripAt`). The lines' crossing past either reading's
    /// end was read as no meeting whatever its gap (at the tolerance to rounding 99 units
    /// past a box's edge it refused a union the box's edge lay inside, the 10K session on
    /// 0fce3ff4, at), and beside an end the meeting hung on the rounding of the crossing's
    /// foot: a wedge's edge square to a gapped edge 2.25e-5 beside its end with no gap
    /// (vertex–edge's reach 2e-5, the two edges' 2.5e-5), refused at the end and a
    /// rounding before it, made a rounding past it in place and refused there far out
    /// (2026-12-09).
    fn crossingOf(self: *const Filler, ea: types.EdgeIndex, eb: types.EdgeIndex) ?Crossing {
        const ra = self.readings(0, ea);
        const rb = self.readings(1, eb);
        var verdict: Verdict = .apart;
        var chosen: ?Crossing = null;
        var segments = false;
        for (ra, 0..) |x, i| for (rb, 0..) |y, j| {
            // Parallel to rounding: no crossing to read
            const near = incidence.segmentsNearest(x.ends[0], x.ends[1], y.ends[0], y.ends[1]);
            if (near.parallel) continue;
            // The middle, the same whichever point is first
            const mid = vec.scale(vec.add(near.p, near.q), 0.5);
            const at_a = self.along(0, ea, mid) orelse return null;
            const at_b = self.along(1, eb, mid) orelse return null;
            const gap = near.distance;
            const meets = self.p.decide.edgesMeet(gap, x.gap, y.gap);
            verdict = canonical.either(verdict, meets);
            const dx = vec.sub(x.ends[1], x.ends[0]);
            const dy = vec.sub(y.ends[1], y.ends[0]);
            const sine = vec.length(vec.cross(dx, dy)) / (vec.length(dx) * vec.length(dy));
            const crossing: Crossing = .{ .ea = ea, .eb = eb, .gap = gap, .mid = mid, .sine = sine, .at_a = at_a, .at_b = at_b, .verdict = meets };
            // The segments' (the first pairing) where they meet or no pairing does; else
            // the nearest that meets
            if (chosen) |c| {
                if (meets != .same) continue;
                if (c.verdict == .same and (segments or gap >= c.gap)) continue;
            }
            chosen = crossing;
            segments = i + j == 0;
        };
        var crossing = chosen orelse return null;
        crossing.verdict = verdict;
        return crossing;
    }

    /// Edge `e` of operand `k` read as the segment between its merged ends, reaching by
    /// the edge's gap, and as its line between their feet, exact (`onEdgeVerdict`).
    fn readings(self: *const Filler, k: usize, e: types.EdgeIndex) [2]Reading {
        const v = self.ends(k, e);
        const p0 = self.p.point(v[0]);
        const p1 = self.p.point(v[1]);
        const line = self.body(k).geometry.curve(self.body(k).edge(e).curve).line;
        const f0 = line.eval(line.project(p0));
        const f1 = line.eval(line.project(p1));
        return .{ .{ .ends = .{ p0, p1 }, .gap = self.edgeGapOf(k, e) }, .{ .ends = .{ f0, f1 }, .gap = 0 } };
    }

    /// A reading of an edge (`readings`): the segment between `ends`, reaching `gap`
    /// beyond the tolerance.
    const Reading = struct { ends: [2]Vec3, gap: f64 };

    /// The pairs of items of two trees whose boxes overlap, sorted.
    fn overlapping(self: *Filler, x: *const Bvh, y: *const Bvh) Error!std.ArrayList([2]u32) {
        const Collect = struct {
            allocator: std.mem.Allocator,
            out: std.ArrayList([2]u32) = .empty,
            failed: bool = false,
            fn visit(c: *@This(), i: u32, j: u32) bool {
                c.out.append(c.allocator, .{ i, j }) catch {
                    c.failed = true;
                    return false;
                };
                return true;
            }
        };
        var collect: Collect = .{ .allocator = self.allocator };
        errdefer collect.out.deinit(self.allocator);
        x.queryPairs(y, &collect, Collect.visit);
        if (collect.failed) return error.OutOfMemory;
        work.add(.pave_pairs, collect.out.items.len);
        std.mem.sort([2]u32, collect.out.items, {}, lessPair);
        return collect.out;
    }

    // --- vertex–face ---

    /// Every merged vertex holding a vertex of one operand, against the other's faces: on
    /// a face's plane within the tolerance and inside it, it lies on the face.
    /// The vertices and each one's near faces are decided each on its own, in the order
    /// they were merged in and the faces are stored in: a set no measure orders, its
    /// refusals gathered and the first by `Code.outranks` reported (`diagnostics.Refusals`,
    /// architecture §4.1), as vertex–edge's (`vertexEdge`).
    fn vertexFace(self: *Filler) Error!void {
        const count = self.p.points.items.len;
        var refusals: diagnostics.Refusals = .{};
        for (0..count) |v| {
            const owners = self.p.owners.items[v];
            if (owners == 0 or owners == 3) continue;
            const k: usize = if (owners == 1) 1 else 0;
            const mark = diagnostics.Refusals.mark(self.diag);
            self.onFaces(k, @intCast(v)) catch |err| try refusals.caught(self.diag, mark, err);
        }
        return refusals.settle(self.diag);
    }

    /// Merged vertex `v` against every face of operand `k` near it (`placeVertexOn`), each on its
    /// own: their refusals gathered, the first by `Code.outranks` reported.
    fn onFaces(self: *Filler, k: usize, v: u32) Error!void {
        const near = try self.facesNear(k, self.p.point(v), self.p.gaps.items[v]);
        var refusals: diagnostics.Refusals = .{};
        for (near.items[0..near.count]) |item| {
            const mark = diagnostics.Refusals.mark(self.diag);
            self.placeVertexOn(k, self.faces[k][item], v) catch |err| try refusals.caught(self.diag, mark, err);
        }
        return refusals.settle(self.diag);
    }

    /// Merged vertex `v` found on face `f` of operand `k` when on it (`placeOnFace`).
    fn placeVertexOn(self: *Filler, k: usize, f: types.FaceIndex, v: u32) Error!void {
        const plane = planar_faces.planeOf(planar_faces.frameOf(self.body(k), f).?);
        const place = try self.placeOnFace(k, f, plane, v) orelse return;
        self.p.reach.items[v] = @max(self.p.reach.items[v], @abs(plane.height(self.p.point(v))));
        try self.foundOn(k, f, v, place);
    }

    /// Merged vertex `v` found on face `f` of operand `k` at `place` (inside it or on its
    /// boundary): an incidence, and strictly inside the face a touch (`Paves.touches`),
    /// whichever stage found it. A vertex of the other operand there, or crossings of its
    /// edges merged into one there: a tetrahedron's tip just over the intersection
    /// tolerance (2e-4) past a box's top, its three edges' crossings one merged vertex and
    /// no section on the top, left the difference's pocket touching the top at that point
    /// (the 10K session on 600148f2).
    fn foundOn(self: *Filler, k: usize, f: types.FaceIndex, v: u32, place: in_face.Place) Error!void {
        try self.found.append(self.allocator, .{ .face = .{ .operand = @intCast(k), .face = @backingInt(f) }, .vertex = v });
        self.tally();
        if (place == .inside) try self.p.touches.append(self.allocator, .{ .operand = @intCast(k), .face = @backingInt(f), .vertex = v });
    }

    /// The faces of operand `k` whose boxes, grown as far as the face's surface may lie off
    /// them and by the tolerance (`buildTrees`), are within `gap` of
    /// `q` (a vertex reaches by its gap beyond the tolerance: a box grown by the tolerance
    /// alone held a vertex or not by the face's turn, and a rigid move changed a decision).
    fn facesNear(self: *Filler, k: usize, q: Vec3, gap: f64) Error!NearFaces {
        var near: NearFaces = .{};
        self.face_tree[k].query(Box3.ofPoint(q).inflated(gap), &near, NearFaces.visit);
        if (near.count == near.items.len) return self.diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "faces near one vertex", .measured = @floatFromInt(near.count) });
        work.add(.pave_pairs, near.count);
        // In the faces' storage order, as `onEdges` takes the edges, not the tree's visit
        std.mem.sort(u32, near.items[0..near.count], {}, std.sort.asc(u32));
        return near;
    }

    /// Every merged vertex against the faces of either operand near it (the minimum feature
    /// size, architecture §3; Hoffmann p.117: tests within a tolerance are not transitive).
    /// A vertex within the intersection tolerance and its gap of two faces of one operand,
    /// each inside it or on its boundary, must be within that reach of where the two meet,
    /// an edge or a vertex of both: else the two faces come within the tolerance of each
    /// other away from where they meet, features closer than twice the tolerance, and no
    /// decision of the tolerance makes them consistent. Refused (`below_feature_size`). The
    /// solids fuzzer (2026-11-14): a hull's wedge 42° open at its edge, the edge 3e-4 under
    /// a plate's bottom at an intersection tolerance of 2e-4, the plate's edge crossing one
    /// side 1.87e-4 from the other's plane (on one side, inside the other: the sections of
    /// the two ran through one vertex the tolerance from where either truly crosses, or the
    /// result had a vertex on a face it does not touch); and a box's corner 1e-5 from a
    /// plate's front and 2e-4 less a hair from its side, near the boundary of each in its
    /// own plane but 2.0025e-4 from the edge between them (the faces' imprints disagreed).
    /// So too a vertex inside a face by its distance from the face's boundary but within
    /// reach of the boundary by its foot on the face's plane: the face's imprint, in that
    /// plane, has it on the boundary (the box's corner 1e-5 from the plate's side's edge
    /// there, and its edge imprinted on the side then welded onto that edge).
    ///
    /// Every vertex, each face near it and each pair of those faces is decided on its own,
    /// in the order the vertices were merged in and the faces are stored in: a set no
    /// measure orders, its refusals gathered and the first by `Code.outranks` reported
    /// (`diagnostics.Refusals`, architecture §4.1). Taken as the first found, two
    /// tetrahedra's apexes over a frustum's top, one inside it within reach of its boundary
    /// by its foot and the other at that reach to rounding, were refused
    /// `below_feature_size` as stored and `at_tolerance` with the second operand renumbered
    /// (the audit of 2026-12-14, P2).
    fn featureSize(self: *Filler) Error!void {
        const p = self.p;
        var members: [2]Members = .{ .{}, .{} };
        defer for (&members) |*m| m.deinit(self.allocator);
        for (0..2) |k| members[k] = try Members.init(self.allocator, p.vertex_of[k], p.points.items.len);
        var refusals: diagnostics.Refusals = .{};
        for (0..p.points.items.len) |i| {
            for (0..2) |k| try self.featureSizeAt(k, @intCast(i), &members[k], &refusals);
        }
        return refusals.settle(self.diag);
    }

    /// `featureSize` at merged vertex `v` against the faces of operand `k`, its refusals
    /// gathered in `refusals`.
    fn featureSizeAt(self: *Filler, k: usize, v: u32, members: *const Members, refusals: *diagnostics.Refusals) Error!void {
        const reach = self.reachOf(v);
        const near = try self.facesNear(k, self.p.point(v), self.p.gaps.items[v]);
        var on: [near.items.len]types.FaceIndex = undefined;
        var count: usize = 0;
        for (near.items[0..near.count]) |item| {
            const f = self.faces[k][item];
            const mark = diagnostics.Refusals.mark(self.diag);
            const held = self.clearOnFace(k, f, v, reach) catch |err| {
                try refusals.caught(self.diag, mark, err);
                continue;
            };
            if (!held) continue;
            on[count] = f;
            count += 1;
        }
        for (on[0..count], 0..) |a, x| for (on[x + 1 .. count]) |b| {
            if (try self.meetAt(k, a, b, v, members)) continue;
            refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(b)), .label = if (k == 0) "two faces of the first operand within reach of one vertex," else "two faces of the second operand within reach of one vertex,", .threshold = reach });
        };
    }

    /// Whether merged vertex `v` is on face `f` of operand `k` (`placeOnFace`); refused
    /// inside it within `reach` of its boundary by the vertex's foot on its plane.
    ///
    /// Outside by the face's loops with its foot on their image to rounding
    /// (`in_face.onLoopsToRounding`), within reach of the plane, it is read inside (Leo,
    /// 2026-12-19): its place by the loops is a tie there, and the rule refuses on one side
    /// and not the other. A vertex on a wall standing on the face's edge, within reach of
    /// the face's plane and beyond reach of the edge, has its foot on the edge's chord: a
    /// box's top edge crossed a hull's wall 1.0002e-5 under a union's bottom face's plane
    /// and 2.0002e-5 straight over its edge, its foot on the edge's chord to 1.5e-20, inside
    /// by the loops in place and refused, 6e-16 outside turned a half about z and made
    /// (find ku, from find kt's family). Its nearest point of the face, a closed set, is on
    /// the boundary, the plane's reach from it.
    fn clearOnFace(self: *Filler, k: usize, f: types.FaceIndex, v: u32, reach: f64) Error!bool {
        const plane = planar_faces.planeOf(planar_faces.frameOf(self.body(k), f).?);
        const at = try self.faceVerdict(k, f, plane, v);
        const height = self.planeVerdict(plane, v);
        const tied = at.place == .outside and height != .apart and try in_face.onLoopsToRounding(self.p.tol, self.body(k), f, self.p.point(v), self.diag);
        if (!try self.settle(if (tied) height else at.on, .of(.face, @backingInt(f)))) return false;
        if (at.place == .boundary) return true;
        // The trees reach past the reading's widest limit and its band (`edgesOf`), so it
        // is decided alike with them and without
        const edges = try self.edgesOf(k, f);
        const on = try planar_faces.footVerdict(self.p.decide, self.p.boundaryOf(k), self.body(k), f, self.p.point(v), self.p.gaps.items[v], edges, self.diag);
        if (try self.settle(on, .of(.face, @backingInt(f)))) return self.diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = if (k == 0) "a vertex inside a face of the first operand, and the face's boundary by the vertex's foot on its plane," else "a vertex inside a face of the second operand, and the face's boundary by the vertex's foot on its plane,", .measured = try planar_faces.footDistance(self.body(k), f, self.p.point(v), edges, self.diag), .threshold = reach });
        return true;
    }

    /// Every pave block against the knife pairs of the other operand near it: two faces
    /// parallel within the angular tolerance and facing apart (`knifePair`, `sandwiched`'s
    /// pair), the material between them thinner than twice the tolerance over a band as
    /// wide as their small angle makes it. `featureSize` asks it of merged vertices, and a
    /// block can pass it with both ends clear while its middle runs inside the band. The
    /// stretch of the block within its reach of both planes, its feet inside both faces,
    /// must end within that reach of where the two meet (an edge or a vertex of both):
    /// beyond it the block lies within the tolerance of both away from where they meet, and
    /// no decision of the tolerance makes the two consistent (the minimum feature size;
    /// the 10K session on a5301ce8, 2026-11-18: a hull's bottom edge through a flat
    /// tetrahedron 2.1 tolerances thick at its middle, its faces meeting at 6e-5 rad, the
    /// edge within the tolerance of its bottom and, 0.23 from the knife edge, of its top;
    /// the union's notch in the hull's face between the edge and its section with the top
    /// as narrow as that, touching the bottom, `pinched`). Two faces at a wider angle are
    /// not asked: the reaches of their planes meet in a region about their line some
    /// reaches across at any angle (√2 of the reach at a right angle), which is where they
    /// meet, not a feature. Nor are two that meet nowhere: two faces of one solid are the
    /// operand precondition's (`pipeline.featureSize`: twice the tolerance apart), two
    /// solids of one operand touching face to face hold no material between them, and a
    /// block's gap must not make a plate past the precondition thin (a hull's edge across
    /// a plate 2.1 tolerances thick, its reach widened by its ends' gaps, is made). A face
    /// crossing a knife steeply with no block there is made (its sections leave the knife
    /// edge within the angle of each other, which the imprint holds: a knife-edge wedge cut
    /// into a box). Decided over every block of both
    /// operands before any refusal, so neither order nor the first block asked decides
    /// which: refused (`below_feature_size`) when any block's stretch ends beyond the
    /// reach, else at the reach to rounding (`at_tolerance`, D27), each naming the block's
    /// edge.
    fn knifeBlocks(self: *Filler) Error!void {
        const p = self.p;
        var scratch: Stretch = .{};
        defer scratch.deinit(self.allocator);
        var refusals: diagnostics.Refusals = .{};
        for (0..2) |k| {
            const other = 1 - k;
            const body_k = self.body(k);
            for (body_k.edges.items, 0..) |edge, ei| {
                if (edge.flags.tombstone or edge.flags.degenerate or edge.coedge == .none or edge.curve.kind != .line) continue;
                const list = p.edge_paves[k][ei].items;
                if (list.len < 2) continue;
                for (list[0 .. list.len - 1], list[1..]) |x, y| {
                    const a = p.point(x.vertex);
                    const b = p.point(y.vertex);
                    const gap = incidence.edgeGap(p.gaps.items[x.vertex], p.gaps.items[y.vertex]);
                    const reach = incidence.reach(p.tol, gap);
                    var box = Box3.ofPoint(a);
                    box.grow(b);
                    var near: NearFaces = .{};
                    self.face_tree[other].query(box.inflated(gap), &near, NearFaces.visit);
                    if (near.count == near.items.len) return self.diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "faces near one pave block", .measured = @floatFromInt(near.count) });
                    work.add(.pave_pairs, near.count);
                    const entity: diagnostics.EntityRef = .of(.edge, @as(u32, @intCast(ei)));
                    for (near.items[0..near.count], 0..) |item1, n| for (near.items[n + 1 .. near.count]) |item2| {
                        const g1 = self.faces[other][item1];
                        const g2 = self.faces[other][item2];
                        if (!self.knifePair(other, g1, g2)) continue;
                        for (try self.stretchIn(other, .{ g1, g2 }, a, b, reach, &scratch)) |t| {
                            const q = vec.lerp(a, b, t);
                            const from = try self.fromMeeting(other, g1, g2, q);
                            // Meeting nowhere: the operand precondition's pair, or two
                            // solids of one operand touching face to face
                            if (from == std.math.inf(f64)) break;
                            switch (p.decide.within(from, reach)) {
                                .same => {},
                                .apart => refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = entity, .label = if (k == 0) "an edge of the first operand within reach of two faces of the second facing apart at an angle within the angular tolerance, away from where they meet," else "an edge of the second operand within reach of two faces of the first facing apart at an angle within the angular tolerance, away from where they meet,", .measured = from, .threshold = reach }),
                                .at_tolerance => |c| refusals.add(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = if (k == 0) "an edge of the first operand within reach of two faces of the second facing apart, at the reach of where they meet to rounding" else "an edge of the second operand within reach of two faces of the first facing apart, at the reach of where they meet to rounding", .measured = c.measured, .threshold = c.limit }),
                            }
                        }
                    };
                }
            }
        }
        return refusals.settle(self.diag);
    }

    /// Whether faces `g1` and `g2` of operand `k` are a knife pair: faces of one shell (two
    /// solids touching hold no material between their faces: OCCT's checkerboard of cubes
    /// meeting at edges, their sides in one plane sharing corners), their planes parallel
    /// within the angular tolerance and the faces facing apart (material between them, not
    /// one side's surface in two faces), as `sandwiched` takes them.
    fn knifePair(self: *Filler, k: usize, g1: types.FaceIndex, g2: types.FaceIndex) bool {
        const body_k = self.body(k);
        if (body_k.face(g1).shell != body_k.face(g2).shell) return false;
        if (!self.p.tol.parallel(planar_faces.frameOf(body_k, g1).?.z, planar_faces.frameOf(body_k, g2).?.z)) return false;
        return vec.dot(in_face.outwardNormal(body_k, g1, .{ 0, 0 }), in_face.outwardNormal(body_k, g2, .{ 0, 0 })) < 0;
    }

    /// The ends of the stretches of the segment from `a` to `b` (as parameters in [0, 1])
    /// within `reach` of the planes of both faces `g` of operand `k`, their feet inside both
    /// (each face's triangles over its merged vertices, boundary included).
    fn stretchIn(self: *Filler, k: usize, g: [2]types.FaceIndex, a: Vec3, b: Vec3, reach: f64, scratch: *Stretch) Error![]const f64 {
        var band: [2]f64 = .{ 0, 1 };
        for (g) |face| {
            const frame = planar_faces.frameOf(self.body(k), face).?;
            const ha = vec.dot(vec.sub(a, frame.origin), frame.z);
            const hb = vec.dot(vec.sub(b, frame.origin), frame.z);
            // reach − h(t) ≥ 0 and reach + h(t) ≥ 0, h affine in t
            band = clip(band, reach - ha, ha - hb);
            band = clip(band, reach + ha, hb - ha);
        }
        scratch.ends.clearRetainingCapacity();
        if (!(band[0] <= band[1])) return scratch.ends.items;
        for (g, &scratch.within) |face, *spans| try self.feetIn(k, face, a, b, band, spans);
        // The spans of both, pairwise (each merged, sorted)
        for (scratch.within[0].items) |s1| for (scratch.within[1].items) |s2| {
            const lo = @max(s1[0], s2[0]);
            const hi = @min(s1[1], s2[1]);
            if (!(lo <= hi)) continue;
            try scratch.ends.appendSlice(self.allocator, &.{ lo, hi });
        };
        return scratch.ends.items;
    }

    /// The parameters in `band` of the segment from `a` to `b` whose feet on face `g`'s
    /// plane lie in one of its triangles, as merged sorted spans, into `out`. A segment on a
    /// triangle's side, on the side's line to rounding and between the side's ends, is in
    /// it (past an end, outside: find kj): a box's edge along the side edge of a flat
    /// tetrahedron's bottom, within reach of its bottom and top over a third of its length,
    /// was refused in place and made in half the far moves, where the rounding put the edge
    /// outside the side (the audit of fixed numbers, 2026-11-22). A choice that refuses
    /// nothing, so to `canonical.largestBand`, alike wherever the model lies: to D27's band
    /// at the operands' size, the edge 1e-12 outside the side was outside in place, made,
    /// and on it moved 1e3 out, refused (the audit of 2026-12-06, A2).
    fn feetIn(self: *Filler, k: usize, g: types.FaceIndex, a: Vec3, b: Vec3, band: [2]f64, out: *std.ArrayList([2]f64)) Error!void {
        const p = self.p;
        out.clearRetainingCapacity();
        const n = planar_faces.frameOf(self.body(k), g).?.z;
        const corners = try overlap.FaceTriangles.ofFace(self.allocator, self.body(k), g, self.diag);
        defer self.allocator.free(corners);
        for (corners) |t| {
            var q: [3]Vec3 = undefined;
            for (t, &q) |v, *point| point.* = p.point(p.vertex_of[k][@backingInt(v)]);
            const turn = vec.dot(vec.cross(vec.sub(q[1], q[0]), vec.sub(q[2], q[0])), n);
            if (turn == 0) continue;
            const sense: f64 = if (turn > 0) 1 else -1;
            var span = band;
            for (0..3) |i| {
                const from = q[i];
                const side = vec.sub(q[(i + 1) % 3], from);
                // The foot's side of the triangle's edge, affine in t: the normal's part of
                // side × (point − from), the point's height dropping out
                const at_a = sense * vec.dot(vec.cross(side, vec.sub(a, from)), n);
                const at_b = sense * vec.dot(vec.cross(side, vec.sub(b, from)), n);
                // Along the side to rounding, both ends on its line, is inside (the boundary
                // included): such a segment reads 0 at both ends where it is drawn and the
                // coordinates' rounding of either sign moved whole, its span kept, cut or
                // emptied by it. A segment leaving the side is cut where it leaves, exactly
                const on = canonical.largestBand(p.tol) * vec.length(side);
                if (@abs(at_a) <= on and @abs(at_b) <= on) {
                    // On the side, not its line: between the side's ends, cut exactly where
                    // the feet pass an end (OCCT's point on an edge within its parameter
                    // range). Its line read whole, a box's edge leaving a sliver triangle's
                    // corner along both sides 6e-5 rad apart, its feet past the corner 2e-3,
                    // was in the triangle with the face's other diagonal and outside it
                    // mirrored (find kj). Cut at the end, as a side crossing the segment
                    // there cuts it: past the end by the band, the stretch ended 1.4e-7
                    // past the corner with that diagonal and at it with the other, a
                    // distance from where the faces meet that the triangulation chose
                    const along_a = vec.dot(side, vec.sub(a, from));
                    const along_b = vec.dot(side, vec.sub(b, from));
                    span = clip(span, along_a, along_b - along_a);
                    span = clip(span, vec.dot(side, side) - along_a, along_a - along_b);
                    continue;
                }
                span = clip(span, at_a, at_b - at_a);
            }
            if (span[0] <= span[1]) try out.append(self.allocator, span);
        }
        std.mem.sort([2]f64, out.items, {}, lessSpan);
        var merged: usize = 0;
        for (out.items) |s| {
            if (merged > 0 and s[0] <= out.items[merged - 1][1]) {
                out.items[merged - 1][1] = @max(out.items[merged - 1][1], s[1]);
            } else {
                out.items[merged] = s;
                merged += 1;
            }
        }
        out.shrinkRetainingCapacity(merged);
    }

    /// The distance from `q` to where faces `g1` and `g2` of operand `k` meet: an edge of
    /// both, or a vertex of both; infinite when they meet nowhere.
    fn fromMeeting(self: *Filler, k: usize, g1: types.FaceIndex, g2: types.FaceIndex, q: Vec3) Error!f64 {
        const body_k = self.body(k);
        var nearest = std.math.inf(f64);
        var loops = traverse.Loops.init(body_k, g1);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body_k, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const coedge = body_k.coedge(c);
                if (coedge.partner != .none and body_k.loop(body_k.coedge(coedge.partner).loop).face == g2) nearest = @min(nearest, in_face.edgeDistance(body_k, coedge.edge, q));
                const corner = body_k.coedgeStart(c);
                if (try self.faceHasVertex(k, g2, corner)) nearest = @min(nearest, vec.distance(body_k.point(corner), q));
            }
        }
        return nearest;
    }

    /// Whether faces `a` and `b` of operand `k` meet at merged vertex `m`, as the paves
    /// decided it: `m` a pave of an edge both use (its ends among them), or of an edge of each
    /// that are copies (two solids of the operand touching along a line, each with its own
    /// edge there between the same two vertices: a vertex in the line's middle was taken for
    /// two faces 0 apart that do not meet, and a boolean refused its own result as the next
    /// operand; OCCT's buc60801 as a chain, 2026-11-14), or the merged vertex of a vertex both
    /// use. Measured again (`m` within reach of the edge or the vertex), a second decision of
    /// the same could disagree with the first (D28). Asked of the edges whose paves hold `m`
    /// (`paved`) and the operand's vertices merged into it (`members`), each looked up in
    /// the faces' `Rim`s.
    fn meetAt(self: *Filler, k: usize, a: types.FaceIndex, b: types.FaceIndex, m: u32, members: *const Members) Error!bool {
        const body_k = self.body(k);
        const rim_a = try self.rimOf(k, a);
        const rim_b = try self.rimOf(k, b);
        // A vertex of both
        for (members.of(m)) |v| if (rim_a.hasCorner(v) and rim_b.hasCorner(v)) return true;
        if (m >= self.paved_first.items.len) return false;
        var i = self.paved_first.items[m];
        while (i != NONE) : (i = self.paved.items[i].next) {
            const entry = self.paved.items[i];
            if (entry.operand != k or !rim_a.has(entry.edge)) continue;
            const e = types.EdgeIndex.of(entry.edge);
            // An edge of both: its coedge in `a`, the other in `b`
            for (traverse.coedgesOfEdge(body_k, e)) |c| {
                if (c == .none or body_k.loop(body_k.coedge(c).loop).face != a) continue;
                const partner = body_k.coedge(c).partner;
                if (partner != .none and body_k.loop(body_k.coedge(partner).loop).face == b) return true;
            }
            // Or an edge of `b` its copy
            if (self.copyIn(k, rim_b, e, m)) return true;
        }
        return false;
    }

    /// Whether the face whose `Rim` is `rim_f` (of operand `k`) has an edge, not `e`,
    /// between the same two vertices as `e` (its copy: another solid of the operand
    /// touching along it) with `m` a pave of it: among the edges whose paves hold `m`.
    fn copyIn(self: *const Filler, k: usize, rim_f: Rim, e: types.EdgeIndex, m: u32) bool {
        const body_k = self.body(k);
        const edge = body_k.edge(e);
        var i = self.paved_first.items[m];
        while (i != NONE) : (i = self.paved.items[i].next) {
            const entry = self.paved.items[i];
            if (entry.operand != k or entry.edge == @backingInt(e) or !rim_f.has(entry.edge)) continue;
            const o = body_k.edge(types.EdgeIndex.of(entry.edge));
            if ((o.start == edge.start and o.end == edge.end) or (o.start == edge.end and o.end == edge.start)) return true;
        }
        return false;
    }

    /// Whether vertex `v` of operand `k` is a corner of face `f`.
    fn faceHasVertex(self: *Filler, k: usize, f: types.FaceIndex, v: types.VertexIndex) Error!bool {
        return (try self.rimOf(k, f)).hasCorner(v);
    }

    // --- edge–face ---

    /// Every edge of one operand crossing a face of the other, its ends on either side of
    /// the face's plane and neither on the face (an end on the face is vertex–face's, and
    /// the crossing is that end): the crossing, inside the face or on its boundary, a
    /// merged vertex on the edge and the face, tried against every other edge of both
    /// operands as edge–edge's is (`crossingOnEdges`). A straight edge meets
    /// a plane once: a pave the edge already has on the face (edge–edge's, where it passes
    /// an edge of the face) is the crossing, however far the computed point is from it. At
    /// a shallow angle the edge stays within the tolerance of the plane along a stretch
    /// many times the tolerance, and a second vertex there made the two faces meet along a
    /// bent chain that both kept, a fold (2026-11-13). The crossings of both operands are
    /// taken steepest first (by the sine of the angle the edge crosses the plane at;
    /// crossings as steep in their order): which crossing becomes the merged vertex, and
    /// which others within the tolerance then share it, is the least uncertain crossing's,
    /// as edge–edge takes its pairs nearest first, never the operands' order or the edges'
    /// numbering. In that order a tetrahedron's apex 3e-5 over a box's top, its three
    /// edges crossing the top within the tolerance of one another, put the intersection's
    /// apex at whichever crossing came first, 5.8e-6 apart as the hull, drawn turned a
    /// quarter or mirrored, numbered its edges (the audit of the ties, finding 6,
    /// 2026-11-25). Crossings as steep to rounding are decided as a set (`tiedBalls`).
    fn edgeFace(self: *Filler) Error!void {
        // Every edge crossing a face's plane, of both operands, then taken steepest first
        var candidates: std.ArrayList(Piercing) = .empty;
        defer candidates.deinit(self.allocator);
        for (0..2) |k| {
            const other = 1 - k;
            var pairs = try self.overlapping(&self.edge_tree[k], &self.face_tree[other]);
            defer pairs.deinit(self.allocator);
            for (pairs.items) |pair| {
                const e = self.edges[k][pair[0]];
                const f = self.faces[other][pair[1]];
                const v = self.ends(k, e);
                const p0 = self.p.point(v[0]);
                const p1 = self.p.point(v[1]);
                const plane = planar_faces.planeOf(planar_faces.frameOf(self.body(other), f).?);
                const h0 = plane.height(p0);
                const h1 = plane.height(p1);
                if ((h0 < 0) == (h1 < 0)) continue;
                try candidates.append(self.allocator, .{ .k = k, .e = e, .f = f, .steep = @abs(h0 - h1) / vec.distance(p0, p1) });
            }
        }
        std.mem.sort(Piercing, candidates.items, {}, Piercing.steeper);
        // Crossings as steep to rounding decided as a set (`tiedBalls`), never by numbering
        var balls: std.ArrayList(?Ball) = .empty;
        defer balls.deinit(self.allocator);
        // What each crossing of a set makes as the paves stood before the set (`pierced`)
        var decided: std.ArrayList(?Pierced) = .empty;
        defer decided.deinit(self.allocator);
        var i: usize = 0;
        while (i < candidates.items.len) {
            var j = i + 1;
            while (j < candidates.items.len and canonical.tieToRounding(self.p.tol, candidates.items[j].steep, candidates.items[i].steep)) j += 1;
            const tied = candidates.items[i..j];
            balls.clearRetainingCapacity();
            try balls.appendNTimes(self.allocator, null, tied.len);
            decided.clearRetainingCapacity();
            try decided.appendNTimes(self.allocator, null, tied.len);
            // Every refusal of the set gathered, the first by `Code.outranks` reported, as
            // edge–edge's (`crossTied`)
            var refusals: diagnostics.Refusals = .{};
            if (tied.len == 1) {
                try self.pierce(tied[0], null, try self.pierced(tied[0]));
                i = j;
                continue;
            }
            {
                const mark = diagnostics.Refusals.mark(self.diag);
                self.tiedBalls(tied, balls.items, decided.items, &refusals) catch |err| try refusals.caught(self.diag, mark, err);
            }
            // Each crossing made as the paves stood before the set: never asked again after
            // another of the set has paved (the audit of 2026-12-14, P5)
            for (tied, balls.items, decided.items) |candidate, ball, made| {
                const mark = diagnostics.Refusals.mark(self.diag);
                self.pierce(candidate, ball, made orelse continue) catch |err| try refusals.caught(self.diag, mark, err);
            }
            try refusals.settle(self.diag);
            i = j;
        }
    }

    /// What edge–face makes of crossing `c` as the paves stand: nothing (an end on the
    /// face, or the crossing outside it), a pave the edge already has on the face, or the
    /// edge's crossing of the face's plane, inside the face or on its boundary.
    const Pierced = union(enum) {
        none,
        /// The pave nearest the crossing on the face, and one as near on it (`paveOnFace`).
        pave: [2]?PaveOn,
        crossing: struct { q: Vec3, place: in_face.Place },
    };

    fn pierced(self: *Filler, c: Piercing) Error!Pierced {
        const k = c.k;
        const other = 1 - k;
        const e = c.e;
        const f = c.f;
        const v = self.ends(k, e);
        const p0 = self.p.point(v[0]);
        const p1 = self.p.point(v[1]);
        const plane = planar_faces.planeOf(planar_faces.frameOf(self.body(other), f).?);
        const h0 = plane.height(p0);
        const h1 = plane.height(p1);
        // An end on the face is vertex–face's, as vertex–face decided it
        // (`faceVerdict`: within its reach of the plane, the tolerance and its gap,
        // and inside the face or on its boundary; the M0–M4 review, 2026-11-15: one
        // predicate, one measure), and the crossing is that end. An end within
        // reach of the plane and outside the face is on nothing of the face: the
        // edge crosses the plane elsewhere, and that crossing is placed as any
        // other. Taken as vertex–face's by the plane alone, the crossing of an edge
        // from such an end was nobody's (OCCT's `PerformEF` takes an intersection
        // at an end for the end only where the end is on the face,
        // `CheckFacePaves`, or can be put on it, `ForceInterfVF`, and makes a
        // vertex otherwise): a hull's corner 1.5e-4 from the plane of a box's side,
        // its foot on the footprint of the side's edge and the corner 2.5e-4 from
        // the edge itself, which a union had left 1e-4 off the side's plane (D28),
        // its edge crossing the side 3.7e-4 on, 3e-4 inside it; the hull's section
        // of the side ended there on one face of the two about that edge, and the
        // side's fragment had the chain as a spur, inside and outside by it
        // (`unclassified`; the nightly of 2026-11-20, bp). Both ends asked, then
        // decided: one on the face settles it whatever the other (a plate's edge
        // from a box's corner to an end at the tolerance to rounding was refused
        // when it ran from that end; the 10K session on 0fce3ff4)
        const on0 = try self.faceVerdict(other, f, plane, v[0]);
        const on1 = try self.faceVerdict(other, f, plane, v[1]);
        if (try self.settle(canonical.either(on0.on, on1.on), .of(.edge, @backingInt(e)))) return .none;
        // From the end nearer the plane, whichever end the edge starts at
        // (`incidence.planeCrossing`; find kr)
        const q = incidence.planeCrossing(p0, h0, p1, h1);
        if (try self.paveOnFace(k, e, other, f, plane, q)) |at| return .{ .pave = at };
        const place = try self.placeIn(other, f, q, null);
        if (place == .outside) return .none;
        return .{ .crossing = .{ .q = q, .place = place } };
    }

    /// Edge–face's crossing `c` made, as `pierced` decided it (`made`): its merged vertex
    /// welded at `ball` (its set's, as steep to rounding), or at its own point for none, a
    /// pave of the edge and tried against every other edge of both operands.
    fn pierce(self: *Filler, c: Piercing, ball: ?Ball, made: Pierced) Error!void {
        const k = c.k;
        const other = 1 - k;
        const e = c.e;
        const f = c.f;
        const crossing = switch (made) {
            .none => return,
            .pave => |at| {
                for (at) |on| if (on) |x| try self.foundOn(other, f, x.vertex, x.place);
                return;
            },
            .crossing => |x| x,
        };
        const at_ball = ball orelse Ball{ .centre = crossing.q, .gap = 0 };
        const w = try self.weld(at_ball.centre, at_ball.gap, .{ .{ .edge = .{ .k = k, .e = e } }, .{ .face = .{ .k = other, .f = f } } });
        if (!self.hasPave(k, e, w)) {
            if (self.along(k, e, self.p.point(w))) |at| {
                if (try self.inStrip(at, e)) try self.endStrip(k, e, w, .own) else try self.addPave(k, e, w, at, .own);
            }
        }
        var made_on: [2]?types.EdgeIndex = .{ null, null };
        made_on[k] = e;
        try self.crossingOnEdges(w, made_on);
        // A pave of one of the face's edges is on its boundary by that record
        // (`faceVerdict`)
        try self.foundOn(other, f, w, if (try self.paveOfFace(other, f, w)) .boundary else crossing.place);
    }

    /// The balls of edge–face's crossings in `tied`, as steep as its first to rounding
    /// (`out[i]` for `tied[i]`; null for one that makes no crossing as the paves stand
    /// before the run, or refuses, its refusal gathered in `refusals`): `ballsOf` their
    /// points. `decided[i]`: what crossing `i` makes as the paves stand before the set
    /// (`pierced`; null when refused), the one reading `pierce` makes it by. The steepest crossing's point is the least
    /// uncertain, so it stands for the crossings within the tolerance of it; crossings as
    /// steep in exact arithmetic were ordered by the last bits of their rounding, then by
    /// the operands' order and the edges' numbering, so the merged vertex was whichever
    /// came first: a regular tetrahedron's apex 3e-5 over a box's top, its three edges
    /// crossing the top 4.5e-6 from their box's centre, put the intersection's apex
    /// 1.08e-5 apart mirrored alone and in 48 cases of its quarter turns (the audit of
    /// 2026-12-06, A4). As a set, by what no move changes, as vertex–vertex places a
    /// merged vertex (OCCT's `BOPAlgo_PaveFiller::TreatNewVertices`).
    fn tiedBalls(self: *Filler, tied: []const Piercing, out: []?Ball, decided: []?Pierced, refusals: *diagnostics.Refusals) Error!void {
        var points: std.ArrayList(Vec3) = .empty;
        defer points.deinit(self.allocator);
        var members: std.ArrayList(usize) = .empty;
        defer members.deinit(self.allocator);
        for (tied, 0..) |c, i| {
            const mark = diagnostics.Refusals.mark(self.diag);
            const made = self.pierced(c) catch |err| {
                try refusals.caught(self.diag, mark, err);
                continue;
            };
            decided[i] = made;
            switch (made) {
                .crossing => |x| {
                    try points.append(self.allocator, x.q);
                    try members.append(self.allocator, i);
                },
                else => {},
            }
        }
        if (points.items.len < 2) return;
        const gaps = try self.allocator.alloc(f64, points.items.len);
        defer self.allocator.free(gaps);
        @memset(gaps, 0);
        const balls = try self.allocator.alloc(Ball, points.items.len);
        defer self.allocator.free(balls);
        try self.ballsOf(points.items, gaps, balls, .of(.edge, @backingInt(tied[members.items[0]].e)));
        for (members.items, balls) |i, ball| out[i] = ball;
    }

    /// A merged vertex on a face, and where in it.
    const PaveOn = struct { vertex: u32, place: in_face.Place };

    /// Of edge `e`'s paves so far, the one nearest `q` lying on face `f` of operand
    /// `other` (within the tolerance and its gap of the face's plane, inside the face or on
    /// its boundary), with where it lies in the face, and another as near on it; null when
    /// none is. The paves are asked nearest first, those as near to rounding
    /// (`canonical.tieToRounding`) as one set (`placeOnFace` each, its refusals gathered,
    /// `diagnostics.Refusals`). Two of them on the face are both where the edge meets it
    /// (each on the face by the face's own verdict), and both are found on it: no measure
    /// orders them, and none is needed. Asked in the order the edge's paves were added, a
    /// strict `<` kept the first of two as near, and a farther pave was asked (and could
    /// refuse) only when added before the nearest (the audit of 2026-12-14, P7). Three as
    /// near on the face, points of one edge each side of a point of it, are no meeting
    /// the paves can place: refused (`at_tolerance`).
    fn paveOnFace(self: *Filler, k: usize, e: types.EdgeIndex, other: usize, f: types.FaceIndex, plane: Plane, q: Vec3) Error!?[2]?PaveOn {
        const paves = self.p.edge_paves[k][@backingInt(e)].items;
        const Near = struct {
            vertex: u32,
            distance: f64,
            fn nearer(_: void, x: @This(), y: @This()) bool {
                return x.distance < y.distance;
            }
        };
        const near = try self.allocator.alloc(Near, paves.len);
        defer self.allocator.free(near);
        for (near, paves) |*n, pave| n.* = .{ .vertex = pave.vertex, .distance = vec.distance(self.p.point(pave.vertex), q) };
        std.mem.sort(Near, near, {}, Near.nearer);
        var start: usize = 0;
        while (start < near.len) {
            var end = start + 1;
            while (end < near.len and canonical.tieToRounding(self.p.tol, near[end].distance, near[start].distance)) end += 1;
            var refusals: diagnostics.Refusals = .{};
            var found: [2]?PaveOn = .{ null, null };
            for (near[start..end]) |n| {
                const mark = diagnostics.Refusals.mark(self.diag);
                const place = (self.placeOnFace(other, f, plane, n.vertex) catch |err| {
                    try refusals.caught(self.diag, mark, err);
                    continue;
                }) orelse continue;
                const on: PaveOn = .{ .vertex = n.vertex, .place = place };
                if (found[0] == null) {
                    found[0] = on;
                } else if (found[1] == null) {
                    found[1] = on;
                } else refusals.add(error.Degenerate, self.atFinding(n.distance, near[start].distance, .of(.vertex, n.vertex)));
            }
            try refusals.settle(self.diag);
            if (found[0] != null) return found;
            start = end;
        }
        return null;
    }

    // --- incidences ---

    /// Each face's merged vertices: its edges' paves, and what vertex–face and edge–face
    /// found; each edge's paves sorted.
    fn collectIncidences(self: *Filler) Error!void {
        const p = self.p;
        for (0..2) |k| {
            for (p.edge_paves[k]) |*list| std.mem.sort(Pave, list.items, {}, Pave.lessThan);
            const body_k = self.body(k);
            for (self.faces[k]) |f| {
                var loops = traverse.Loops.init(body_k, f);
                while (loops.next() catch return corrupt(self.diag)) |l| {
                    var it = traverse.Coedges.init(body_k, l);
                    while (it.next() catch return corrupt(self.diag)) |c| {
                        for (p.edge_paves[k][@backingInt(body_k.coedge(c).edge)].items) |pave| {
                            try p.boundary.append(self.allocator, .{ .face = .{ .operand = @intCast(k), .face = @backingInt(f) }, .vertex = pave.vertex });
                        }
                    }
                }
            }
        }
        sortUnique(Incidence, &p.boundary, Incidence.lessThan);
        try p.incidences.appendSlice(self.allocator, p.boundary.items);
        try p.incidences.appendSlice(self.allocator, self.found.items);
        sortUnique(Incidence, &p.incidences, Incidence.lessThan);
        sortUnique(Touch, &p.touches, Touch.lessThan);
    }

    /// Whether the paves put merged vertex `v` on the boundary of face `f` of operand `k`.
    fn onBoundary(self: *const Filler, k: usize, f: types.FaceIndex, v: u32) bool {
        return Incidence.in(self.p.boundary.items, .{ .face = .{ .operand = @intCast(k), .face = @backingInt(f) }, .vertex = v });
    }

    /// Whether the paves put merged vertex `v` on face `f` of operand `k`, inside it or on
    /// its boundary (`Paves.incidences`, complete before the faces meet: every merged
    /// vertex near a face is placed against it, `featureSize`).
    fn onFace(self: *const Filler, k: usize, f: types.FaceIndex, v: u32) bool {
        return self.p.onFace(@intCast(k), @backingInt(f), v);
    }

    /// How a piece between two merged vertices lies against a face (`lies`).
    const Lie = enum {
        /// In the face: a section of it, imprinted on it.
        in,
        /// A run of the face's own boundary: the face's already, a section of the other
        /// face alone.
        along,
        /// Beside the face: a section of neither face.
        beside,
    };

    /// How the piece from `u` to `w`, its middle `mid` at `place` against face `f` of
    /// operand `k`, lies against the face (`other` the face the piece is a section with).
    /// Inside by its middle, it is in the face. On the boundary by its middle, it is in
    /// the face too when an end is in the face off its boundary (a piece from the boundary
    /// to an end the paves put inside the face: one intersection tolerance long, from an
    /// edge's tolerance out, its middle is within the zone of the edge), and along the
    /// boundary when it is a run of the face's own blocks (`alongBoundary`). What is left
    /// is a chord between two places of the boundary, or a piece with an end the paves put
    /// on no part of the face, within reach of the boundary at its middle: across a sliver
    /// or a corner of the face, in the face, or across a notch of it or out of the face,
    /// beside it. The distance cannot tell these apart, so the face's loops do, by the
    /// piece's middle, the loops drawn through the merged vertices the imprint cuts the
    /// face along (`ringHolds`; OCCT's `IsValidBlockForFaces` classifies a section block's
    /// middle against each face, its band the edges' own tolerance). Not the face's own
    /// edges, which the merged ends of a chord across a corner lie up to their reach off,
    /// enough to put its middle outside them (kg, `ringHolds`).
    ///
    /// A piece with an end off the face was taken for one in it: a box's top edge, in one
    /// plane with a union's top, ran from the top's edge to where it crossed a hull's face
    /// 3.05e-5 past that edge, an end the paves put on the hull's face and not on the top,
    /// and was imprinted on the top. The box's side between the top's edge, the union's back
    /// and the hull's face, a crevice 3e-5 a side within the tolerance of all three, read
    /// inside by that seam and outside by the other two (`unclassified`; the locus_solids
    /// session on 621b9ee0, et, 2026-11-28).
    ///
    /// Beside the face by its loops while the face's boundary from end to end keeps within
    /// reach of the piece, through a vertex the paves kept off the other face
    /// (`alongBoundary`: no run of the face's own), the piece is refused
    /// (`below_feature_size`): it is in the other face and within reach of this one's
    /// boundary all along, so the faces meet there by the tolerance, yet neither the piece
    /// (beside this face) nor the run (off the other face) is where they meet, and the
    /// other face's section is left open; the vertex lies within the tolerance of their
    /// section and past it from the other face, features closer than twice the tolerance
    /// away from where they meet, as `weld` refuses a merged vertex beyond a feature's
    /// reach. A hull's face 19° to a plate's bottom, two corners 1.5e-5 over the bottom
    /// (on it) and the corner between them 2.5e-5 over it (off it), 6.7e-6 inside their
    /// chord in the face's plane: the chord was a section of neither face, the bottom's
    /// section with the hull a slit, the bottom kept across the hull's footprint and a
    /// hull's face rising from the slit, an edge with three faces (NotValid; the locus
    /// session on 73d5d8ee, ex, 2026-11-28). In the face by its loops such a piece is a
    /// section of both, as before.
    ///
    /// Every such chord was taken for one in the face: a hull's face 1.6 tolerances from a
    /// corner of a pocket's mouth, where the pocket's ceiling and side (a reflex edge
    /// between them) meet the face the pocket opens through, cut the corner's three edges,
    /// and the 6e-5 between its crossings of the mouth's two edges, 1.5e-5 from one of
    /// them and over the open mouth, was made a section of the face about the mouth. The
    /// piece of the hull's face in the pocket, all of it within the zone of the pocket's
    /// faces, was then outside by its seams on the ceiling and the side and inside by that
    /// one (`unclassified`; the locus session on 0856d7ba, 2026-11-21, bt, a chain an
    /// `at_tolerance` refusal of edge–face stopped a step earlier until 955002cb).
    fn lies(self: *Filler, k: usize, f: types.FaceIndex, u: u32, w: u32, mid: Vec3, place: in_face.Place, other: FaceRef) Error!Lie {
        switch (place) {
            .inside => return .in,
            .outside => return .beside,
            .boundary => {
                const on_boundary = [2]bool{ self.onBoundary(k, f, u), self.onBoundary(k, f, w) };
                if ((!on_boundary[0] and self.onFace(k, f, u)) or (!on_boundary[1] and self.onFace(k, f, w))) return .in;
                const joined: Run = if (on_boundary[0] and on_boundary[1]) try self.alongBoundary(k, f, u, w, other) else .none;
                if (joined == .along) return .along;
                if (try self.ringHolds(k, f, mid)) return .in;
                // Beside the face, though its boundary keeps within reach of the piece all
                // the way through a vertex off the other face: neither the piece nor the run
                // is where the two meet, and the other face's section is left open there
                if (joined == .off_other) return self.diag.fail(error.Degenerate, .{
                    .code = .below_feature_size,
                    .entity = .of(.face, @backingInt(f)),
                    .label = if (k == 0) "a face of the first operand whose boundary keeps within reach of its section with a face of the second through a vertex off that face, the section beside it by its loops," else "a face of the second operand whose boundary keeps within reach of its section with a face of the first through a vertex off that face, the section beside it by its loops,",
                    .threshold = self.p.tol.xsect,
                });
                return .beside;
            },
        }
    }

    /// Whether point `q` of a chord's middle lies in face `f` of operand `k` as the paves
    /// made it: inside the face's loops drawn through their merged vertices (each edge's
    /// paves in order), in the face's plane, by the one crossing count of a face's loops
    /// (`in_face.Crossings`), these loops its pieces. The imprint cuts the face into
    /// fragments along those merged loops, so a chord is in the face, across a corner or a
    /// sliver of it, or beside it, across a notch, by where they put it, never by the
    /// face's own edges, which a merged vertex at an end of the chord lies up to its reach
    /// off: a hull's face's tip 3.2e-5 past a plate's corner edge, the edge's ends merged
    /// onto the tip's two edges, one of them 1.7e-5 outside its edge in the plane, had the
    /// chord's middle 1.4e-6 outside the face's own loops; the chord, the face's section
    /// with the plate's end, was imprinted on neither face and the hull's fragment over
    /// the plate ran on past its end into the tip, inside by its seams on the plate's
    /// faces and outside by its component's (`unclassified`; the locus_solids smoke on
    /// 82c419e4, kg). A middle on the merged loops to rounding (`OnLoops.to_rounding`,
    /// alike in every placement) is on the face's boundary, no part of its inside, and the
    /// piece is beside the face: both its ends and its middle on the merged loops, it runs
    /// along the boundary there and cuts no fragment off the face, so it is no section
    /// across it. Rounding decides "on", not the reach: the merged loops already carry the
    /// vertices' reach, and a band about them would read a chord across a tip narrower
    /// than it on the boundary (a union's edge along another face's bottom edge in its
    /// plane stays refused `below_feature_size` by `heldToPlane`, ka, kb).
    fn ringHolds(self: *Filler, k: usize, f: types.FaceIndex, q: Vec3) Error!bool {
        const p = self.p;
        const operand = self.body(k);
        const frame = planar_faces.frameOf(operand, f).?;
        var count: in_face.Crossings = .{ .at = planar_faces.flat(frame, q), .read_on = .{ .to_rounding = p.tol } };
        var loops = traverse.Loops.init(operand, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(operand, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const list = p.edge_paves[k][@backingInt(operand.coedge(c).edge)].items;
                for (list[0 .. list.len - 1], list[1..]) |x, y| {
                    count.add(.{ .a = planar_faces.flat(frame, p.point(x.vertex)), .b = planar_faces.flat(frame, p.point(y.vertex)) });
                    if (count.on) return false;
                }
            }
        }
        return count.holds();
    }

    /// How merged vertices `u` and `w` are joined along face `f`'s boundary (`Run`): by a
    /// run of its pave blocks within reach of the piece between them (the intersection
    /// tolerance and their gaps), each vertex between on face `other`, the one the piece is
    /// a section with: the piece is that run, already the face's (OCCT's `IsExistingPaveBlock`: a
    /// section block with an existing block's ends, its middle on it). Both ends on the
    /// boundary and the middle near it is not enough: a chord across a sliver one tolerance
    /// wide has them (the solids fuzzer, 2026-11-14: a strip 2.05e-4 wide at a tolerance of
    /// 2e-4 left whole, straddling the other solid's face, and its ray's class spread to a
    /// fragment inside). Nor is a run within reach through a vertex the paves kept off the
    /// other face: the run is the section only through vertices on it, and a box's corner
    /// 3.3e-5 from where a face cut its three edges was the section's on one of its faces
    /// and not on another, by a hair of reach, and the corner's faces did not close (the
    /// 10K fuzz session, 2026-11-15); such a run is reported (`Run.off_other`), both ways
    /// round asked first, for `lies` to read with the face's loops (ex). The edges are
    /// lines (M4): a block whose ends are within reach of the piece is within reach along
    /// it. The run found is the section,
    /// and its edges' lines go into the result (D28): each must lie on the other face's
    /// plane as the checker holds an edge to its surfaces (`runOnPlane`).
    ///
    /// The walks are the parts of one decision (`canonical.either`): a run found clean,
    /// every vertex between clearly within reach and on `other`, is the section whatever
    /// the others say; one that reaches `w` only past a vertex at the tolerance to rounding
    /// of the piece refuses (`at_tolerance`, D27) when no walk is clean, after every walk is
    /// asked. Each walk refused at the first such vertex: the face's loop goes round the
    /// other way mirrored, so a walk asked first in place is asked second there. A wall's
    /// side, its bottom edge along a box's bottom with the box's front and back paves next
    /// to each other on it, and the wall's corner 2e-5 from the front to rounding: in place
    /// the walk from the front reached the back first, made; mirrored it met the corner
    /// first, refused (the locus_solids session on 3b5e72da, fg, 2026-11-28).
    ///
    /// Every clean walk is the section, so each has its lines held to `other`'s plane
    /// (`runOnPlane`), all of them before any refusal (`canonical.both`), not the first
    /// found alone. A face can hold two runs between the same two merged vertices: a
    /// corner whose two edges each carry a pave of one merged vertex near it, the face's
    /// tip between them closed to a lens of two blocks from the corner to that vertex.
    /// The pieces are asked once per pair of merged vertices (`ask`, `blocksOnBoth`), so
    /// the other block was asked nowhere else: the first walk found decided, and the loop
    /// goes round the other way mirrored. A difference's corner on a wall's side, a crossing
    /// merged onto two of its edges 3.2e-4 and 3.0e-4 along them: in place the block whose
    /// line passes 2.07e-4 from the wall's plane at the crossing's foot was asked first,
    /// refused against 2e-4; mirrored the other block, 1.47e-4 off, was, and the union
    /// was made (the locus session on 422ead98, he, 2026-12-04).
    fn alongBoundary(self: *Filler, k: usize, f: types.FaceIndex, u: u32, w: u32, other: FaceRef) Error!Run {
        const p = self.p;
        // The walks that reached `w` and were not clean, by kind: every vertex between on
        // `other`, or one off it; each `either` over the walks of its kind
        var run_on: Verdict = .apart;
        var run_off: Verdict = .apart;
        // The clean walks' runs held to `other`'s plane, `both` over them; null for none
        var clean: ?OnPlane = null;
        const operand = self.body(k);
        const a = p.point(u);
        const b = p.point(w);
        const reach = @max(self.reachOf(u), self.reachOf(w));
        var ring: std.ArrayList(u32) = .empty;
        defer ring.deinit(self.allocator);
        // The edge of the block from each ring vertex to the next
        var ring_edges: std.ArrayList(types.EdgeIndex) = .empty;
        defer ring_edges.deinit(self.allocator);
        var loops = traverse.Loops.init(operand, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            // The loop as its merged vertices in order, each coedge's paves its way round
            ring.clearRetainingCapacity();
            ring_edges.clearRetainingCapacity();
            var it = traverse.Coedges.init(operand, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const coedge = operand.coedge(c);
                const list = p.edge_paves[k][@backingInt(coedge.edge)].items;
                for (0..list.len - 1) |i| {
                    try ring.append(self.allocator, if (coedge.same_sense) list[i].vertex else list[list.len - 1 - i].vertex);
                    try ring_edges.append(self.allocator, coedge.edge);
                }
            }
            const n = ring.items.len;
            for (ring.items, 0..) |v, start| {
                if (v != u) continue;
                // From `u` either way round, while the boundary keeps within reach; both
                // ways asked before a run through a vertex off `other` is reported
                for ([_]usize{ 1, n - 1 }) |step| {
                    // The vertices between so far, all within reach (`both`), and whether
                    // one is off `other`
                    var reached: Verdict = .same;
                    var through_off = false;
                    var i = (start + step) % n;
                    while (i != start) : (i = (i + step) % n) {
                        const x = ring.items[i];
                        if (x == w) {
                            if (reached == .same and !through_off) {
                                const held = self.runOnPlane(k, ring.items, ring_edges.items, start, i, step, other);
                                clean = if (clean) |c| c.both(held) else held;
                                break;
                            }
                            const kind = if (through_off) &run_off else &run_on;
                            kind.* = canonical.either(kind.*, reached);
                            break;
                        }
                        const off = incidence.segmentDistance(a, b, p.point(x));
                        reached = canonical.both(reached, p.decide.within(off, reach));
                        if (reached == .apart) break;
                        if (!Incidence.in(p.incidences.items, .{ .face = other, .vertex = x })) through_off = true;
                    }
                }
            }
        }
        // A clean walk: the section, its runs on `other`'s plane or refused
        if (clean) |c| {
            try self.settleOnPlane(k, c);
            return .along;
        }
        // No walk clean: a run wholly on `other` at the tolerance refuses, else a run
        // through a vertex off it, else none
        const entity: diagnostics.EntityRef = .of(.face, @backingInt(f));
        _ = try self.settle(run_on, entity);
        return if (try self.settle(run_off, entity)) .off_other else .none;
    }

    /// How a face's boundary joins two merged vertices along a piece (`alongBoundary`).
    const Run = enum {
        /// No run of the boundary keeps within reach of the piece.
        none,
        /// A run within reach of the piece, every vertex between on the other face: the
        /// piece is that run.
        along,
        /// A run within reach of the piece only through a vertex the paves kept off the
        /// other face.
        off_other,
    };

    /// Whether a run of face boundary blocks lies on a plane (`runOnPlane`): the verdict over
    /// every block's line where each of its ends projects on it, and the part deciding it,
    /// the block's edge with that height and its limit.
    const OnPlane = struct {
        verdict: Verdict = .same,
        edge: types.EdgeIndex = .none,
        height: f64 = 0,
        limit: f64 = 0,

        /// Both as one decision (`canonical.both`): apart, the part farther past its
        /// limit naming it, before at the tolerance, the first such, before the same.
        fn both(a: OnPlane, b: OnPlane) OnPlane {
            if (a.verdict == .apart and b.verdict == .apart) return if (b.height - b.limit > a.height - a.limit) b else a;
            if (a.verdict == .apart) return a;
            if (b.verdict == .apart) return b;
            if (a.verdict == .at_tolerance) return a;
            return b;
        }
    };

    /// The run of face boundary blocks from ring position `from` to `to` (stepping by
    /// `step` round a ring of `ring.len`), which `alongBoundary` takes for a section with
    /// face `other`, on that face's plane: each block's line on it between the block's
    /// merged ends, by their gaps (`incidence.Decider.lineOnPlane`, the one reading, as
    /// the result's edge there is covered, `cover.coverEdge`, and the checker holds it to
    /// its surfaces). Read by the operand edge's own gap, a box's top edge with none
    /// between corners carrying gaps of half the zone, its line 1.01 tolerances over
    /// another box's bottom, which the corners were on, was refused here where a line made
    /// at a tie between those corners held (`pipeline.Provenance.madeHolds`), and the
    /// result, its edge's gap grown to the height, passed the checker (the audit of
    /// 2026-12-14, S4/O3-d). The run's vertices are on the face by their
    /// reach, which spends their gaps; a line beyond its own reach of the plane would put
    /// the edge on the face with the tolerance spent twice (the 10K session on 7a1bfb5e,
    /// 2026-11-16: a hull's edge between corners 2.1e-5 from a box's face, their gaps
    /// 5.3e-6, its line 2.5e-5 from it, laid in the face as a slit, `edge_off_surface`).
    /// Refused (`settleOnPlane`), the edge within twice the tolerance of a face it does
    /// not lie in (`below_feature_size`; a pair the paves refuse, Leo 2026-11-15), as
    /// `weld` refuses a merged vertex beyond a feature's reach. Every block's ends are
    /// asked before the verdict is taken: mirrored, the run is walked the other way.
    fn runOnPlane(self: *Filler, k: usize, ring: []const u32, edges: []const types.EdgeIndex, from: usize, to: usize, step: usize, other: FaceRef) OnPlane {
        const p = self.p;
        const operand = self.body(k);
        const plane = planar_faces.planeOf(planar_faces.frameOf(self.body(other.operand), types.FaceIndex.of(other.face)).?);
        const n = ring.len;
        var held: OnPlane = .{};
        var i = from;
        while (i != to) {
            const next = (i + step) % n;
            // The block between ring positions `i` and `next` is the edge of the earlier one
            const e = edges[if (step == 1) i else next];
            const edge = operand.edge(e);
            if (operand.geometry.curve(edge.curve) == .line) {
                const line = operand.geometry.curve(edge.curve).line;
                const block = [2]u32{ ring[i], ring[next] };
                for (p.decide.lineOnPlane(line, plane, .{ p.point(block[0]), p.point(block[1]) }, .{ p.gaps.items[block[0]], p.gaps.items[block[1]] })) |c| {
                    held = held.both(.{ .verdict = canonical.verdict(&.{c}), .edge = e, .height = c.measured, .limit = c.limit });
                }
            }
            i = next;
        }
        return held;
    }

    /// A run's verdict on a plane taken (`runOnPlane`): the same holds; apart refuses,
    /// `below_feature_size` naming the block's edge; at the tolerance refuses (D27).
    fn settleOnPlane(self: *Filler, k: usize, held: OnPlane) Error!void {
        switch (held.verdict) {
            .same => {},
            .apart => return self.diag.fail(error.Degenerate, .{
                .code = .below_feature_size,
                .entity = .of(.edge, @backingInt(held.edge)),
                .label = if (k == 0) "an edge of the first operand, on a face of the second by its ends' reach and off it by its line," else "an edge of the second operand, on a face of the first by its ends' reach and off it by its line,",
                .measured = held.height,
                .threshold = held.limit,
            }),
            .at_tolerance => |c| return self.atTolerance(c.measured, c.limit, .of(.edge, @backingInt(held.edge))),
        }
    }

    // --- common blocks ---

    /// The pave blocks of `a`'s edges and `b`'s between the same two merged vertices, every
    /// edge of `a` with such a block against every edge of `b` with it (`alongEachOther`),
    /// all decided before any refusal: the block at an angle (`edge_too_short`) before at
    /// the angular tolerance to rounding (`at_tolerance`), so neither the operands' order
    /// nor the pair asked first decides whether or how a pair is refused. Several edges of
    /// one operand can hold one block where a vertex of the other lies within reach of all
    /// of them near where they meet: a hull's three edges from its apex, merged with a
    /// plate's top corner, each passing the plate's bottom corner 1.8e-5 away, and the
    /// plate's corner edge between the two corners. Of `a`'s edges only the last asked
    /// was kept for the block, so the hull first had its upright edge against the plate's
    /// (along it, made), and the plate first had the hull's three against the plate's
    /// edge, two at 19 degrees to it (refused; find fx, 2026-11-29). The block's record
    /// keeps the last of `a`'s edges holding it, as before: where the boolean goes on, every
    /// one of them runs along the edge of `b`.
    fn commonBlocks(self: *Filler) Error!void {
        const p = self.p;
        // Each block of `a`'s edges: its two vertices, the lesser first, then the edge
        var of_a: std.ArrayList([3]u32) = .empty;
        defer of_a.deinit(self.allocator);
        for (self.edges[0]) |e| {
            const list = p.edge_paves[0][@backingInt(e)].items;
            for (list[0 .. list.len - 1], list[1..]) |x, y| try of_a.append(self.allocator, .{ @min(x.vertex, y.vertex), @max(x.vertex, y.vertex), @backingInt(e) });
        }
        std.mem.sort([3]u32, of_a.items, {}, lessTriple);
        var refusals: diagnostics.Refusals = .{};
        for (self.edges[1]) |e| {
            const list = p.edge_paves[1][@backingInt(e)].items;
            for (list[0 .. list.len - 1], list[1..]) |x, y| {
                const key: [2]u32 = .{ @min(x.vertex, y.vertex), @max(x.vertex, y.vertex) };
                const range = std.sort.equalRange([3]u32, of_a.items, key, orderBlock);
                if (range[0] == range[1]) continue;
                for (of_a.items[range[0]..range[1]]) |block| switch (self.alongEachOther(block[2], @backingInt(e), key)) {
                    .along => {},
                    .apart => |finding| refusals.add(error.TooSmallEdge, finding),
                    .at_tolerance => |finding| refusals.add(error.Degenerate, finding),
                };
                try p.common.append(self.allocator, .{ .vertices = key, .edges = .{ of_a.items[range[1] - 1][2], @backingInt(e) } });
            }
        }
        return refusals.settle(self.diag);
    }

    /// Whether edge `ea` of `a` and `eb` of `b`, sharing a piece (`commonBlocks`), run along
    /// each other, and the finding refusing them where they do not.
    const Shared = union(enum) { along, apart: diagnostics.Finding, at_tolerance: diagnostics.Finding };

    /// Edge `ea` of `a` and `eb` of `b` sharing the piece between merged vertices `key` run
    /// along each other. Two edges at an angle share no piece: one found is their crossing
    /// stretched by the tolerance (a vertex of one within it of the other, near where they
    /// cross, and the crossing past the welding distance from it), which one vertex could
    /// not hold without a gap past the zone, and whose direction is the tolerance's: the
    /// faces about it would be ordered by noise (the nightly's find, run 43515591144, an
    /// edge 4.1e-5 long 14 degrees off both). Refused, `edge_too_short`: the piece against
    /// the most the tolerance stretches a crossing at their angle.
    fn alongEachOther(self: *const Filler, ea: u32, eb: u32, key: [2]u32) Shared {
        const ca = self.body(0).geometry.curve(self.body(0).edge(types.EdgeIndex.of(ea)).curve);
        const cb = self.body(1).geometry.curve(self.body(1).edge(types.EdgeIndex.of(eb)).curve);
        if (ca != .line or cb != .line) return .along;
        const cos = @abs(vec.dot(ca.line.d, cb.line.d));
        return switch (canonical.verdict(&.{canonical.Comparison.angle(1.0 - cos, self.p.tol.angle)})) {
            .same => .along,
            .at_tolerance => |c| .{ .at_tolerance = .{ .code = .at_tolerance, .entity = .of(.edge, eb), .label = "an edge of the second operand along one of the first or not, the angle between them the angular tolerance to rounding", .measured = c.measured, .threshold = c.limit } },
            .apart => .{ .apart = .{ .code = .edge_too_short, .entity = .of(.edge, eb), .label = "a piece an edge of the second operand shares with one of the first at an angle: their crossing, which the tolerance stretched past the welding distance (a vertex of one within it of the other near the crossing)", .measured = vec.distance(self.p.point(key[0]), self.p.point(key[1])), .threshold = 2 * self.p.tol.xsect / @sqrt(@max(1.0 - cos * cos, 0)) } },
        };
    }

    // --- face–face ---

    /// Every pair of faces of `a` and `b`: lying in one plane, recorded, and each one's
    /// pave blocks inside the other a section segment of it; else the merged vertices both
    /// lie on, by their places along their planes' line (`planar_faces.Along.places`), each
    /// piece between two of one place or of two places next to each other whose middle is
    /// in both faces a section segment of each face it is inside of (`lies`: not a run of
    /// the face's own boundary, and no section at all where it is a chord beside either
    /// face, across a notch of its boundary), and so is each face's own pave block between
    /// two of them that no such piece is (`blocksOnBoth`). The line is `meetingLine`'s: planes at an angle
    /// meet along their own line; planes parallel within the angular tolerance
    /// have none (their normals' cross product is noise), so they meet along the merged
    /// vertices' line, and merged vertices off one line put them in one plane where they
    /// meet, whatever corners of theirs lie off it elsewhere: the pair is recorded as lying
    /// in one plane, and the plane the pipeline gives the pair holds both faces or the pair
    /// is refused (`Provenance.samePlanes`). Taken for a line, they were ordered by the noise
    /// of two parallel normals' cross product, and each face kept the other's imprint or
    /// not by its own corners: a plate's top and another's bottom, a hair off parallel and
    /// within the tolerance of each other over most of where they meet, past it at one
    /// corner, were both kept, the union's face doubled (the 10K fuzz session on e252409f).
    /// A pair sharing no merged vertex does not meet, whatever their planes: faces in one
    /// plane that overlap or touch have a corner of one on the other or edges crossing, as
    /// OCCT takes tangent faces for same-domain ones only by their common parts. Their
    /// boxes overlapping is the trees' filter, not a meeting: a plate's side and a box's
    /// face 1.5e-4 off its plane, 2 apart across it, were recorded in one plane once the
    /// operands were turned 0.3 rad and the plate's box grew over the other's, and the box's
    /// face was given the plate's plane (the 10K fuzz session on 2b26eef1, the solids
    /// moved whole).
    /// Each pair's decisions are its own (the paves are fixed once edge–face is done), so
    /// the pairs are a set no order ranks: every pair is asked and the refusals gathered,
    /// the first by `Code.outranks` reported (`diagnostics.Refusals`). Taken as the first
    /// pair refusing, a box's bottom 1.1 tolerances into a top whose front corners carry
    /// gaps of 0.9 zones, turned 1e-6 rad, was refused `at_tolerance` (its bottom in the
    /// top's plane at the reach to rounding) as stored, and `below_feature_size` (the box's
    /// edge on the top by its ends' reach and off it by its line) with its faces renumbered
    /// (the edge matrix's renumbered-operand move, 2026-12-13).
    fn faceFace(self: *Filler) Error!void {
        var pairs = try self.overlapping(&self.face_tree[0], &self.face_tree[1]);
        defer pairs.deinit(self.allocator);
        var scratch: FacePairScratch = .{};
        defer scratch.deinit(self.allocator);
        var refusals: diagnostics.Refusals = .{};
        for (pairs.items) |pair| {
            try self.options.checkCancel();
            const mark = diagnostics.Refusals.mark(self.diag);
            self.facePair(self.faces[0][pair[0]], self.faces[1][pair[1]], &scratch) catch |err| try refusals.caught(self.diag, mark, err);
        }
        return refusals.settle(self.diag);
    }

    /// `facePair`'s lists, kept between pairs.
    const FacePairScratch = struct {
        on_a: std.ArrayList(u32) = .empty,
        on_b: std.ArrayList(u32) = .empty,
        both: std.ArrayList(u32) = .empty,
        /// The pieces of a pair decided so far, each its two vertices, the lesser first
        asked: std.ArrayList([2]u32) = .empty,
        /// Where each place along a pair's line starts among its merged vertices
        /// (`Along.places`)
        starts: std.ArrayList(usize) = .empty,

        fn deinit(self: *FacePairScratch, allocator: std.mem.Allocator) void {
            self.on_a.deinit(allocator);
            self.on_b.deinit(allocator);
            self.both.deinit(allocator);
            self.asked.deinit(allocator);
            self.starts.deinit(allocator);
        }
    };

    /// Face `fa` of `a` and `fb` of `b`, as `faceFace` decides a pair.
    fn facePair(self: *Filler, fa: types.FaceIndex, fb: types.FaceIndex, scratch: *FacePairScratch) Error!void {
        const p = self.p;
        const on_a = &scratch.on_a;
        const on_b = &scratch.on_b;
        const both = &scratch.both;
        const asked = &scratch.asked;
        const starts = &scratch.starts;
        try p.verticesOn(0, @backingInt(fa), on_a);
        try p.verticesOn(1, @backingInt(fb), on_b);
        both.clearRetainingCapacity();
        var i: usize = 0;
        var j: usize = 0;
        while (i < on_a.items.len and j < on_b.items.len) {
            if (on_a.items[i] == on_b.items[j]) {
                try both.append(self.allocator, on_a.items[i]);
                i += 1;
                j += 1;
            } else if (on_a.items[i] < on_b.items[j]) i += 1 else j += 1;
        }
        if (both.items.len == 0) return;
        const frame_a = planar_faces.frameOf(self.body(0), fa).?;
        const frame_b = planar_faces.frameOf(self.body(1), fb).?;
        const a_in_b = try self.liesIn(0, fa, frame_b);
        const b_in_a = try self.liesIn(1, fb, frame_a);
        if (try self.settle(canonical.either(a_in_b, b_in_a), if (a_in_b == .at_tolerance) .of(.face, @backingInt(fa)) else .of(.face, @backingInt(fb)))) {
            try p.coplanar.append(self.allocator, .{ @backingInt(fa), @backingInt(fb) });
            try self.blocksInside(1, fb, 0, fa);
            try self.blocksInside(0, fa, 1, fb);
            return;
        }
        if (both.items.len < 2) return;
        const line = switch (try self.meetingLine(frame_a, frame_b, both.items, .of(.face, @backingInt(fb)))) {
            .line => |d| d,
            .one_plane => {
                try p.coplanar.append(self.allocator, .{ @backingInt(fa), @backingInt(fb) });
                try self.blocksInside(1, fb, 0, fa);
                try self.blocksInside(0, fa, 1, fb);
                return;
            },
        };
        const order = planar_faces.Along.init(line, planar_faces.outward(self.body(0), fa), planar_faces.outward(self.body(1), fb), 0, p.tol);
        // Two whose separation lies across the line within the angle are at one place
        // along it, and a place's points are not ordered; a pair at the angle to
        // rounding is refused where it changes the pieces asked (`Along.places`)
        try starts.resize(self.allocator, 2 * both.items.len + 1);
        const groups = switch (order.places(u32, both.items, p.points.items, mergedPoint, onBoth, p.tol.angleSine(), starts.items)) {
            .groups => |n| n,
            .refused => |refusal| switch (refusal) {
                .at => |tie| return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(fb)), .label = "two merged vertices on two faces facing opposite ways, at one place along the faces' line to rounding", .measured = vec.distance(p.point(tie[0]), p.point(tie[1])), .threshold = p.tol.xsect }),
                .steep => |at| return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.face, @backingInt(fb)), .label = "two merged vertices on two faces whose place along the faces' line hangs on the angular tolerance to rounding", .measured = at.comparison.measured, .threshold = at.comparison.limit }),
            },
        };
        // Each pair of a place's points, and each with each of the next place's: the
        // pieces the line's order leaves to `sectionOf`, whichever way across
        asked.clearRetainingCapacity();
        for (0..groups) |g| {
            const here = both.items[starts.items[g]..starts.items[g + 1]];
            const next = if (g + 1 < groups) both.items[starts.items[g + 1]..starts.items[g + 2]] else &.{};
            for (here, 0..) |u, k| {
                for (here[k + 1 ..]) |w| try self.ask(fa, fb, u, w, asked);
                for (next) |w| try self.ask(fa, fb, u, w, asked);
            }
        }
        // Each face's own pave blocks between two of them, where the line's order did
        // not make them a gap (`blocksOnBoth`)
        try self.blocksOnBoth(0, fa, fb, both.items, asked);
        try self.blocksOnBoth(1, fb, fa, both.items, asked);
    }

    /// The piece between merged vertices `u` and `w` of the line of faces `fa` and `fb`,
    /// `asked` (each piece once) and decided (`sectionOf`).
    fn ask(self: *Filler, fa: types.FaceIndex, fb: types.FaceIndex, u: u32, w: u32, asked: *std.ArrayList([2]u32)) Error!void {
        try asked.append(self.allocator, .{ @min(u, w), @max(u, w) });
        try self.sectionOf(fa, fb, u, w);
    }

    /// The piece between merged vertices `u` and `w`, both on face `fa` of `a` and `fb` of
    /// `b`, as a section of each face it lies in (`lies`): its middle outside either face,
    /// or beside either (a chord across a notch of its boundary), no part of where the two
    /// meet; a run of one face's own boundary, that face's already, and the other face's by
    /// the run's own blocks. A run of one block is the piece; a run of several is not the
    /// chord between its ends, and each of its blocks, both ends on both faces (every
    /// vertex between on the other face, `alongBoundary`), is asked on its own
    /// (`blocksOnBoth`) and imprinted on the other face where it lies in it. The chord
    /// imprinted there too cut the other face along a line the first face holds to be
    /// the run: a box's vertical edge 1.06e-5 from a hull's face at 45°, the hull's
    /// vertical edge 1e-5 off the box's side and 2.5e-5 beside the box's edge, each edge
    /// in the other's face; the box's side kept the strip between the two edges whole,
    /// the chord across its corner a run of its bottom and vertical edges, and the hull's
    /// face was cut along that chord as well as along the run, so the strip had no twin
    /// over the same pieces and no reading of its own (`unclassified`; the locus_solids
    /// session on 8536a304, gj).
    fn sectionOf(self: *Filler, fa: types.FaceIndex, fb: types.FaceIndex, u: u32, w: u32) Error!void {
        const p = self.p;
        const mid = middle(p.point(u), p.point(w));
        // A pave block of either face's own edges is on that face's boundary by the paves'
        // record (`ownBlock`), and `lies` holds its line to the other face (`runOnPlane`)
        const own = [2]bool{ try self.ownBlock(0, fa, u, w), try self.ownBlock(1, fb, u, w) };
        // Outside either face it is no part of where the two meet, whatever the other
        const in_a, const in_b = try self.placeInBoth(fa, fb, mid, own) orelse return;
        const segment: [2]u32 = .{ @min(u, w), @max(u, w) };
        // Beside either face it is no part of where the two meet
        const lies_a = try self.lies(0, fa, u, w, mid, in_a, .{ .operand = 1, .face = @backingInt(fb) });
        const lies_b = try self.lies(1, fb, u, w, mid, in_b, .{ .operand = 0, .face = @backingInt(fa) });
        if (lies_a == .beside or lies_b == .beside) return;
        // A run of several of one face's blocks is imprinted on the other by its blocks
        const imprint_a = lies_a == .in and (lies_b != .along or own[1]);
        const imprint_b = lies_b == .in and (lies_a != .along or own[0]);
        if (imprint_a) try p.sections[0][@backingInt(fa)].append(self.allocator, segment);
        if (imprint_b) try p.sections[1][@backingInt(fb)].append(self.allocator, segment);
        if (imprint_a or imprint_b) {
            const entry = try p.section_line_of.getOrPut(self.allocator, segment);
            if (!entry.found_existing) {
                // Merged vertices more than the welding distance apart: a line, known
                // between them, through their middle (`Line.centred`): the same record
                // whichever is numbered first. From the lesser-numbered one (its origin
                // there, its direction from it) the run's band read the size at that end
                // (`simplify.Known`, the magnitude at the origin): a wall's edge 2e-5
                // less D27's band beside a section's line, read 1.75 out with the origin
                // at one end and 2.25 out with it at the other, held the run as stored
                // and was at the tolerance renumbered (the locus_solids session on
                // 776a5a2a, kw)
                try p.section_lines.append(self.allocator, curves.Line.centred(p.point(segment[0]), p.point(segment[1])).?);
                entry.value_ptr.* = @intCast(p.section_lines.items.len - 1);
            }
        }
        self.tally();
    }

    /// Each pave block of face `f` of operand `k` whose two ends are among `both`, the
    /// merged vertices on `f` and on face `g` of the other operand, and not a piece
    /// `asked` already: a piece of where the two meet, decided as a gap of their line is
    /// (`sectionOf`), an edge of one face lying in the other (OCCT's edge–face common
    /// block, a pave block on a face: `IntTools_EdgeFace`'s common part of type edge,
    /// `BOPDS_FaceInfo::PaveBlocksIn`). The merged vertices on both lie within their reach
    /// of both planes, not of the planes' line: where the faces meet at an angle the band
    /// within the tolerance of both is that reach over the angle's sine wide across the
    /// line, and three such vertices can span a region of both faces, which the gaps of
    /// one order along the line only walk through. A hull's corner 1.5e-5 off a plate's
    /// side, the three faces about it rising from the side at 24° and more, left the
    /// side's piece inside the hull a quad of four merged vertices on it, its corners on
    /// the hull's edges, and the hull's face between two of those edges a triangle of
    /// three, all within the tolerance of the side. The corner and the vertex where the
    /// third edge crossed the plate's bottom, beside it along the line, were one place by
    /// the angle, ordered across (`planar_faces.Along`), the gaps a path past the edge
    /// from the corner down to the bottom, which no gap was: the side was not cut along
    /// it, and its quad was kept with the hull's triangle over part of it, an edge of the
    /// intersection with three faces and another with one (the nightly's locus_solids
    /// find dm on 9c931fef, a regression of e83d2a0e's order, which before walked that
    /// edge by chance). Cut along each such block, the side's pieces are the hull's faces'
    /// twins over the same pieces (`classify`, OCCT's same-domain faces).
    /// The face's edges asked are those whose paves hold one of `both` (`paved`), in the
    /// order of the walk of the face's loops (`Rim.place`), each at its first place: an edge
    /// the face has twice asks nothing new the second time, its pieces `asked` the first.
    fn blocksOnBoth(self: *Filler, k: usize, f: types.FaceIndex, g: types.FaceIndex, both: []const u32, asked: *std.ArrayList([2]u32)) Error!void {
        const p = self.p;
        const rim = try self.rimOf(k, f);
        // The face's edges with a pave among `both`, by their places
        var edges: std.ArrayList([2]u32) = .empty;
        defer edges.deinit(self.allocator);
        for (both) |v| {
            if (v >= self.paved_first.items.len) continue;
            var i = self.paved_first.items[v];
            while (i != NONE) : (i = self.paved.items[i].next) {
                const entry = self.paved.items[i];
                if (entry.operand != k) continue;
                const at = rim.place(entry.edge) orelse continue;
                try edges.append(self.allocator, .{ at, entry.edge });
            }
        }
        sortUnique([2]u32, &edges, lessPair);
        for (edges.items) |placed| {
            const list = p.edge_paves[k][placed[1]].items;
            for (list[0 .. list.len - 1], list[1..]) |x, y| {
                if (std.mem.indexOfScalar(u32, both, x.vertex) == null or std.mem.indexOfScalar(u32, both, y.vertex) == null) continue;
                const segment: [2]u32 = .{ @min(x.vertex, y.vertex), @max(x.vertex, y.vertex) };
                if (for (asked.items) |piece| {
                    if (piece[0] == segment[0] and piece[1] == segment[1]) break true;
                } else false) continue;
                try asked.append(self.allocator, segment);
                if (k == 0) try self.sectionOf(f, g, x.vertex, y.vertex) else try self.sectionOf(g, f, x.vertex, y.vertex);
            }
        }
    }

    /// Whether merged vertices `u` and `w` are two consecutive paves of an edge of face `f` of
    /// operand `k`: a pave block of the face's own boundary, on it by the paves' record and
    /// not measured; `lies` then holds the block's line to the other face (`runOnPlane`), on
    /// every path alike. Its middle, the chord between paves merged onto the edge by their
    /// reach and measured with no gap, can leave the face: a hull's base edge between two vertices the
    /// paves had merged onto a box's top edge, 2.1e-5 off the hull's edge (within their
    /// reach of 2.5e-5 by their gap of 5e-6), was outside both the hull's faces by its
    /// middle, so the box's side, which the edge lay in, was not cut along it, and the
    /// difference kept the hull's face as a pocket's wall meeting the side along that line,
    /// the body touching itself there, made (the nightly's locus_solids find dn on 9772565c,
    /// 2026-11-24). OCCT places an edge's own pave block on its faces by the topology
    /// (`BOPDS_FaceInfo::PaveBlocksOn`), never by a point of it. Measured, a plate's edge
    /// 2.12e-4 under a hull's sloped face at a tolerance of 2e-4, its ends merged onto the
    /// face, had left the plate's own face and the union was made; on its boundary, its line
    /// is held to the hull's face as any such run is (`runOnPlane`; bx, Leo 2026-11-24: the
    /// same configuration decided on every path), by its ends' gaps since O3-d (Leo,
    /// 2026-12-18), within which it lies, and the union is made on every path.
    /// Asked of the edges whose paves hold `u` (`paved`), looked up among the face's.
    fn ownBlock(self: *Filler, k: usize, f: types.FaceIndex, u: u32, w: u32) Error!bool {
        const rim = try self.rimOf(k, f);
        if (u >= self.paved_first.items.len) return false;
        var i = self.paved_first.items[u];
        while (i != NONE) : (i = self.paved.items[i].next) {
            const entry = self.paved.items[i];
            if (entry.operand != k or !rim.has(entry.edge)) continue;
            const list = self.p.edge_paves[k][entry.edge].items;
            for (list[0 .. list.len - 1], list[1..]) |x, y| {
                if ((x.vertex == u and y.vertex == w) or (x.vertex == w and y.vertex == u)) return true;
            }
        }
        return false;
    }

    /// The direction of the line two faces with unit normals `n_a` and `n_b` meet along,
    /// through merged vertices `vertices` on both (at least two, each more than the welding
    /// distance from the others), or that they lie in one plane there. Planes at an angle
    /// meet along their own line, each such vertex within its reach of both planes and so
    /// near it, however far from a line through two of them: a box's side and a plate's
    /// top, at right angles, shared four vertices, one 1.8e-4 below the others' line, and
    /// measured from it the others were off one line, the pair taken for one plane and its
    /// imprints disagreeing (the 10K session on 415e356d). Planes parallel within the
    /// angular tolerance have no line of their own, so the vertices' (`lineThrough`), or
    /// one plane when they are off one line; at that tolerance to rounding, refused
    /// (`at_tolerance`, D27). Along the vertices' line the two planes hinge, which they do
    /// only within the tolerance of each other there and without crossing each other along
    /// it (`hingedWithin`).
    fn meetingLine(self: *Filler, frame_a: Frame, frame_b: Frame, vertices: []const u32, entity: diagnostics.EntityRef) Error!union(enum) { line: Vec3, one_plane } {
        switch (planar_faces.parallelPlanes(frame_a.z, frame_b.z, self.p.tol)) {
            .apart => return .{ .line = planar_faces.lineDirection(vec.normalized(vec.cross(frame_a.z, frame_b.z)).?) },
            .at_tolerance => |c| return self.diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = entity, .label = "two faces of the operands sharing merged vertices, parallel or not, the angle between them the angular tolerance to rounding", .measured = c.measured, .threshold = c.limit }),
            .same => {
                const d = (try self.lineThrough(vertices, entity)) orelse return .one_plane;
                try self.hingedWithin(frame_a, frame_b, vertices, entity);
                return .{ .line = planar_faces.lineDirection(d) };
            },
        }
    }

    /// Two faces' planes (`frame_a`, `frame_b`), parallel within the angular tolerance and
    /// not in one plane, meeting along the line of the merged vertices `vertices` both
    /// faces hold: within the tolerance of each other there, the difference of the
    /// vertex's heights over the two (the planes' gap at it, their normals parallel). A
    /// merged vertex is on a face within its reach of the face's plane, a corner of a
    /// boolean's result as far off its own face's (D28: an edge keeps its source's line),
    /// so two planes can each hold the vertices and lie farther than the tolerance from
    /// each other: one face's edge touches the other face, the faces themselves apart all
    /// along it, a hair from parallel, and being within the tolerance is not transitive
    /// there. No side of the one face's plane is the other's at such a line: read by the
    /// turn between them, noise, the classification put a slab's top 2.5e-4 under a
    /// plate's bottom (a tolerance of 2e-4) inside the plate, its edge 1.8e-4 over the
    /// top's plane and 7e-5 under the bottom's, the planes 2.7e-7 rad apart
    /// (`unclassified`; left to a ray, the solids touching along the edge had its faces
    /// ordered about it by the same noise, `edge_coedge_count`: the locus session on
    /// 8a0a4a2c, bn). Refused (`below_feature_size`), naming `entity`.
    ///
    /// Nor do they hinge where the difference of heights changes sign between two of the
    /// vertices, each past rounding (`canonical.largestBand`, a sign that refuses nothing,
    /// so alike wherever the model lies: past D27's band at the operands' size a corner
    /// 1e-12 over the top crossed in place, refused, and hinged 3e5 out, made, the audit of
    /// 2026-12-06, A3): the planes' own line crosses the vertices' line there,
    /// the faces cross each other along where they meet, and their order about that line,
    /// one above the other at one end and under it at the other, is no order: a hull's
    /// base 0.0085 rad off a box's top, tilted along the base's edge from a corner 5.6e-5
    /// over the top to where the edge crossed the top's edge 1e-5 under it, was hinged on
    /// that edge, which the top kept as a slit with the base and a side of the hull on it,
    /// and the result's faces about it were ordered by a turn of 4e-5 rad that put the base
    /// under the top: four coedges, NotValid (the solids sessions on 9015ab26, du). Refused
    /// as the slice refuses a face crossing its plane so (`planar_faces.refuseCrossingParallel`).
    /// Planes whose own line runs along the vertices' line, or crosses it at a vertex or
    /// away from them, keep the difference's sign there and hinge (a hull's top at the
    /// angular tolerance to a plate's, met along its corners' line 0.0127 from the planes'
    /// own, bl; a keel's flat bottom crossing a plate's face along its ridge).
    ///
    /// The vertex's own gap is no part of the measure: it is how far the vertex may lie
    /// from what was merged into it, and planes this near parallel are as far apart at any
    /// of those places. Held to the vertex's reach, a box's bottom 2.1e-4 over a slab's
    /// top hinged on the top's lifted edge at two crossings of gap 1.5e-5, where the
    /// faces' corners (`liesIn`) had the two apart, and the union came out by the same
    /// noise (the targeted review of 2026-11-20, lead 1).
    fn hingedWithin(self: *Filler, frame_a: Frame, frame_b: Frame, vertices: []const u32, entity: diagnostics.EntityRef) Error!void {
        const p = self.p;
        const plane_a = planar_faces.planeOf(frame_a);
        const plane_b = planar_faces.planeOf(frame_b);
        const facing: f64 = if (vec.dot(frame_a.z, frame_b.z) < 0) -1 else 1;
        var verdict: Verdict = .same;
        var apart: f64 = 0;
        var over = false;
        var under = false;
        for (vertices) |v| {
            const difference = plane_a.height(p.point(v)) - facing * plane_b.height(p.point(v));
            const gap = @abs(difference);
            apart = @max(apart, gap);
            verdict = canonical.both(verdict, p.decide.within(gap, p.tol.xsect));
            if (!canonical.tieToRounding(p.tol, difference, 0)) {
                if (difference > 0) over = true else under = true;
            }
        }
        if (!try self.settle(verdict, entity)) return self.diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = entity, .label = "two faces of the operands parallel within the angular tolerance, an edge of one on the other, their planes farther apart along it than the tolerance,", .measured = apart, .threshold = p.tol.xsect });
        const crossing: Verdict = if (over and under) .same else .apart;
        return planar_faces.refuseCrossingParallel(.same, crossing, frame_a.z, frame_b.z, p.tol, entity, self.diag);
    }

    /// The direction of the line through merged vertices `vertices` (at least two, each
    /// more than the welding distance from the others), the two farthest apart, when every
    /// other lies within its reach of that line, else null: one clearly off it decides,
    /// whatever the others; else one at its reach to rounding is refused (`entity` named).
    /// The line is the vertices' own, not their order's: drawn from the first merged vertex,
    /// which is the first operand's, a box's top bent 1.5e-5 off a line at its middle
    /// corner, a plate hinged on it at 0.005 rad, put the far corner 3e-5 off the line from
    /// the middle one (one plane, refused) and the middle one 1.5e-5 off the line between
    /// the corners with the operands swapped (a line, made).
    ///
    /// Pairs as far apart to rounding (`canonical.tieToRounding`, closed over the pairs so
    /// tied, as `Along.places` closes its places) are each the span: every other vertex is
    /// held to each one's line and the verdicts combined (`canonical.both`), one clearly off
    /// any of them deciding. Which pairs tie hangs on no placement, so neither does what
    /// they decide, though a tied span's vertex at its reach to rounding refuses where the
    /// longest alone might not have. Taken as the first of exact ties alone, a corner
    /// 3.1e-3 from two others, these 2.5e-5 apart, one a crossing of gap 5e-6, was one
    /// plane in place and a hinge mirrored in y: the crossing within its reach of the line
    /// to the corner, the corner past its own of the line to the crossing (the audit of
    /// 2026-12-18, B2).
    ///
    /// The direction of tied spans that hold is their middle (`middleWay`), as a tie of
    /// planes takes the middle plane: theirs differ by as much as the vertices off them
    /// over their length, not by rounding. A corner 1e-4 from two others 2e-5 apart across
    /// it, each within the tolerance of the line to the other, took the line to the one
    /// whose points came first, 0.1 rad off the other's, so the two were two places along
    /// it in one order in place and the other mirrored (the review of B2).
    fn lineThrough(self: *Filler, vertices: []const u32, entity: diagnostics.EntityRef) Error!?Vec3 {
        const p = self.p;
        var longest: f64 = 0;
        for (vertices, 0..) |x, i| for (vertices[i + 1 ..]) |y| {
            longest = @max(longest, vec.distance(p.point(x), p.point(y)));
        };
        // The least length tied to the longest through lengths each tied to the one before
        var least = longest;
        while (true) {
            var next: f64 = -1;
            for (vertices, 0..) |x, i| for (vertices[i + 1 ..]) |y| {
                const length = vec.distance(p.point(x), p.point(y));
                if (length < least and canonical.tieToRounding(p.tol, length, least)) next = @max(next, length);
            };
            if (next < 0) break;
            least = next;
        }
        // Each tied span's direction, its points in order (merged vertices are distinct
        // points, so their order is the points')
        var ways: std.ArrayList(Vec3) = .empty;
        defer ways.deinit(self.allocator);
        var verdict: Verdict = .same;
        for (vertices, 0..) |x, i| for (vertices[i + 1 ..]) |y| {
            if (vec.distance(p.point(x), p.point(y)) < least) continue;
            const pair: [2]u32 = if (pointBefore(p.point(y), p.point(x))) .{ y, x } else .{ x, y };
            const u = p.point(pair[0]);
            const d = vec.normalized(vec.sub(p.point(pair[1]), u)).?;
            try ways.append(self.allocator, d);
            for (vertices) |v| {
                if (v == pair[0] or v == pair[1]) continue;
                verdict = canonical.both(verdict, p.decide.within(vec.length(vec.cross(vec.sub(p.point(v), u), d)), self.reachOf(v)));
                if (verdict == .apart) return null;
            }
        };
        return if (try self.settle(verdict, entity)) middleWay(ways.items) else null;
    }

    /// The middle of unit directions `ways` (one span's own alone): their sum, each turned to
    /// agree with the first (the sum's sign the first's, which `planar_faces.lineDirection`
    /// settles), normalized. Summed in f128, so their order changes nothing but where
    /// components 60 binary orders apart round the sum, below the result's own rounding.
    fn middleWay(ways: []const Vec3) Vec3 {
        if (ways.len == 1) return ways[0];
        var sum: [3]f128 = @splat(0);
        for (ways) |w| {
            const sign: f64 = if (vec.dot(w, ways[0]) < 0) -1 else 1;
            for (&sum, w) |*total, c| total.* += sign * c;
        }
        return vec.normalized(.{ @floatCast(sum[0]), @floatCast(sum[1]), @floatCast(sum[2]) }).?;
    }

    /// A warning (`nearly_coplanar`, OCCT's BadPositioning) for each face of `a` parallel to
    /// a face of `b` within `NEARLY_COPLANAR` intersection tolerances of its plane but not
    /// in it, their boxes that near: the result has faces as thin as the gap. Its own pairs,
    /// the boxes grown by that reach, since faces that far apart meet in no other stage.
    fn nearlyCoplanar(self: *Filler) Error!void {
        const p = self.p;
        const reach = NEARLY_COPLANAR * p.tol.xsect;
        var trees: [2]Bvh = .{ .{}, .{} };
        defer for (&trees) |*t| t.deinit(self.allocator);
        var grown: std.ArrayList(Box3) = .empty;
        defer grown.deinit(self.allocator);
        for (0..2) |k| {
            grown.clearRetainingCapacity();
            for (self.face_boxes[k]) |b| try grown.append(self.allocator, b.inflated(reach / 2));
            trees[k] = try Bvh.build(self.allocator, grown.items);
        }
        var pairs = try self.overlapping(&trees[0], &trees[1]);
        defer pairs.deinit(self.allocator);
        for (pairs.items) |pair| {
            const fa = self.faces[0][pair[0]];
            const fb = self.faces[1][pair[1]];
            const frame_a = planar_faces.frameOf(self.body(0), fa).?;
            const frame_b = planar_faces.frameOf(self.body(1), fb).?;
            if (!p.tol.parallel(frame_a.z, frame_b.z)) continue;
            const apart = try self.planeGap(0, fa, frame_b);
            // A warning decides nothing, so it refuses nothing: at the tolerance to
            // rounding is within it (`incidence.holds`), as the checker takes it. It refused
            // a union whose operands, swapped, were made (the 10K session on 0fce3ff4, at)
            if (incidence.holds(p.decide.within(apart, p.tol.xsect)) or apart > reach) continue;
            try self.diag.warn(.{ .code = .nearly_coplanar, .entity = .of(.face, @backingInt(fa)), .measured = apart, .threshold = p.tol.xsect });
        }
    }

    /// The furthest any vertex of face `f` of operand `k` lies from the plane of `frame`.
    fn planeGap(self: *const Filler, k: usize, f: types.FaceIndex, frame: Frame) Error!f64 {
        const p = self.p;
        const plane = planar_faces.planeOf(frame);
        const body_k = self.body(k);
        var apart: f64 = 0;
        var loops = traverse.Loops.init(body_k, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body_k, l);
            while (it.next() catch return corrupt(self.diag)) |c| apart = @max(apart, @abs(plane.height(p.point(p.vertex_of[k][@backingInt(body_k.coedgeStart(c))]))));
        }
        return apart;
    }

    /// Whether every vertex of face `f` of operand `k` lies on the plane of `frame` within
    /// the tolerance and its gap: apart at the first vertex clearly off it, whatever the
    /// others; at the tolerance when one is at its reach to rounding and none is off.
    fn liesIn(self: *Filler, k: usize, f: types.FaceIndex, frame: Frame) Error!Verdict {
        const p = self.p;
        const plane = planar_faces.planeOf(frame);
        const body_k = self.body(k);
        var verdict: Verdict = .same;
        var loops = traverse.Loops.init(body_k, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body_k, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                verdict = canonical.both(verdict, self.planeVerdict(plane, p.vertex_of[k][@backingInt(body_k.coedgeStart(c))]));
                if (verdict == .apart) return .apart;
            }
        }
        return verdict;
    }

    /// Each face's coplanar partners (faces of the other operand lying in its plane,
    /// `Paves.coplanar`) coplanar with each other too, or sharing an edge: lying in a plane
    /// within the tolerance is not transitive (Segal and Séquin 1988's restriction R1), and
    /// two faces of one operand in one face's plane but not in one plane are two planes that
    /// face is decided against (a wall 1.5 intersection tolerances thick probed by a face
    /// inside it: the wall's two faces both in its plane, the imprints apart). Refused
    /// (`below_feature_size`), naming the second of the two; at the tolerance to rounding
    /// (`at_tolerance`) only where no pair is clearly apart, whichever pair comes first.
    fn coplanarTogether(self: *Filler) Error!void {
        const p = self.p;
        var refusals: diagnostics.Refusals = .{};
        var pairs: std.ArrayList([2]u32) = .empty;
        defer pairs.deinit(self.allocator);
        for (0..2) |k| {
            // Face `pair[0]` of operand `k`, a partner `pair[1]` of the other, by face
            const other = 1 - k;
            pairs.clearRetainingCapacity();
            for (p.coplanar.items) |pair| try pairs.append(self.allocator, .{ pair[k], pair[other] });
            std.mem.sort([2]u32, pairs.items, {}, lessPair);
            var start: usize = 0;
            while (start < pairs.items.len) {
                var end = start;
                while (end < pairs.items.len and pairs.items[end][0] == pairs.items[start][0]) end += 1;
                const group = pairs.items[start..end];
                for (group, 0..) |x, i| for (group[i + 1 ..]) |y| {
                    const f = types.FaceIndex.of(x[1]);
                    const g = types.FaceIndex.of(y[1]);
                    if (try self.adjacent(other, f, g)) continue;
                    const f_in_g = try self.liesIn(other, f, planar_faces.frameOf(self.body(other), g).?);
                    const g_in_f = try self.liesIn(other, g, planar_faces.frameOf(self.body(other), f).?);
                    switch (canonical.both(f_in_g, g_in_f)) {
                        .same => {},
                        .apart => refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, y[1]), .label = if (other == 0) "two faces of the first operand in the plane of one face of the second, not in one plane," else "two faces of the second operand in the plane of one face of the first, not in one plane,", .threshold = p.tol.xsect }),
                        .at_tolerance => |c| refusals.add(error.Degenerate, self.atFinding(c.measured, c.limit, .of(.face, if (f_in_g == .at_tolerance) x[1] else y[1]))),
                    }
                };
                start = end;
            }
        }
        return refusals.settle(self.diag);
    }

    /// Whether faces `f` and `g` of operand `k` share an edge.
    fn adjacent(self: *Filler, k: usize, f: types.FaceIndex, g: types.FaceIndex) Error!bool {
        const body_k = self.body(k);
        var loops = traverse.Loops.init(body_k, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body_k, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const partner = body_k.coedge(c).partner;
                if (partner != .none and body_k.loop(body_k.coedge(partner).loop).face == g) return true;
            }
        }
        return false;
    }

    /// Each face's section segments (what the other operand leaves on it), pairwise and
    /// against the face's own pave blocks, further apart in the face's plane than the
    /// intersection tolerance where the paves did not join them: nearer, the imprint's
    /// overlay welds or cuts them where the paves found no point (within the zone), or
    /// leaves a strip between them whose every point is within the zone of both, which no
    /// sample classifies (twice the zone is the tolerance).
    ///
    /// Two segments are two of the other operand's features within the tolerance of each
    /// other here, away from where they meet (a flat tetrahedron's opposite edges 1.5e-5
    /// apart, both in the plane of a face between them, crossing there; Segal and Séquin
    /// 1988's R3: two features meeting a face whose projections onto it align must align
    /// themselves). Two sharing one merged vertex, where the paves joined them, are
    /// measured by their other ends (`hingedGap`), as a segment and a block are:
    /// `featureSize` decides the other end against the other operand's faces in space, and
    /// the face's plane drops the distance off it, so the end can lie past the reach of
    /// the other segment's line in space and within the zone of it in the plane, where the
    /// overlay welds it on. A box's bottom with a corner 4e-5 from its front edge, a
    /// hull's face crossing the bottom at 76° between them, 1.94e-5 from each: its
    /// sections with the bottom ran from the edge's paves through the corner, the edge's
    /// piece between those paves in the face too, and the corner lay 3.07e-5 from that
    /// piece in space, past its reach of 2.97e-5, and 9.7e-6 in the face's plane. The
    /// hull's face welded it on, the bottom kept the sliver between them, 3.06e-5 wide
    /// and within the tolerance of the face all over, with no twin and no reading of its
    /// own (`unclassified`, IntersectionFailed; the locus_solids session on 8290e2b4, ir).
    /// A segment along another, sharing both ends, is that piece.
    ///
    /// A segment and a block are a feature of each operand, which no rule of one operand
    /// holds apart, and the paves decide a vertex against an edge's line in space while the
    /// overlay cuts the block between its merged vertices' points in the plane: a hull's
    /// edge laid in a box's bottom 5e-6 over it, along the bottom's edge at 1e-6 rad, its
    /// first corner 1.965e-5 from that edge, on it, its second 2.06e-5 from the edge's
    /// line, off it, lay 7.3e-6 from the edge's piece between the first corner and the
    /// box's, and the overlay welded it on (`imprint_unmatched`, every operation either way
    /// round; the sessions on ab354a0a, bf). Two sharing one vertex, where the paves joined
    /// them, are measured by their other ends (`hingedGap`), and a segment along a block,
    /// sharing both, is that block. Refused (`below_feature_size`), naming the face; at the
    /// tolerance to rounding (`at_tolerance`) only where no two are clearly nearer, whatever
    /// order the frame and the numbering put the pairs in.
    ///
    /// Two of the face's own blocks are its operand's, held apart by its rules, while both
    /// end at its own vertices; a block ending at a pave the boolean made (`paved`: a merged
    /// vertex none of the operand's vertices is) is measured as a segment is, its pave
    /// placed in space within the reach of the edge and off the face's plane by as much. A
    /// crossing paved on a hull's edge 3.3e-5 from a corner of 24.6°, 1.88e-5 off the face's
    /// plane, was 2.08e-5 in space from the corner's other edge, off it, and 8.9e-6 from it
    /// in the plane, where the overlay cut that edge at it (`imprint_unmatched`, every
    /// operation either way round; the locus session on 5e73cbcd, ek).
    fn sectionsApart(self: *Filler) Error!void {
        const p = self.p;
        var refusals: diagnostics.Refusals = .{};
        // A section segment, or one of the face's own pave blocks (`own`), and whether a
        // block ends at a pave the boolean made (`paved`)
        const Flat = struct { ends: [2]u32, at: [2]Vec2, lo: f64, hi: f64, own: bool, paved: bool = false };
        var flat: std.ArrayList(Flat) = .empty;
        defer flat.deinit(self.allocator);
        // The merged vertices that are an operand's own
        const corner = try self.allocator.alloc(bool, p.points.items.len);
        defer self.allocator.free(corner);
        for (0..2) |k| {
            @memset(corner, false);
            for (p.vertex_of[k]) |m| if (m != NONE) {
                corner[m] = true;
            };
            for (self.faces[k]) |f| {
                const list = p.sections[k][@backingInt(f)].items;
                const operand = self.body(k);
                const frame = planar_faces.frameOf(operand, f).?;
                flat.clearRetainingCapacity();
                for (list) |segment| {
                    const a = planar_faces.flat(frame, p.point(segment[0]));
                    const b = planar_faces.flat(frame, p.point(segment[1]));
                    try flat.append(self.allocator, .{ .ends = segment, .at = .{ a, b }, .lo = @min(a[0], b[0]), .hi = @max(a[0], b[0]), .own = false });
                }
                var loops = traverse.Loops.init(operand, f);
                while (loops.next() catch return corrupt(self.diag)) |l| {
                    var it = traverse.Coedges.init(operand, l);
                    while (it.next() catch return corrupt(self.diag)) |c| {
                        const blocks = p.edge_paves[k][@backingInt(operand.coedge(c).edge)].items;
                        for (blocks[0 .. blocks.len - 1], blocks[1..]) |x, y| {
                            const block: [2]u32 = .{ @min(x.vertex, y.vertex), @max(x.vertex, y.vertex) };
                            const a = planar_faces.flat(frame, p.point(block[0]));
                            const b = planar_faces.flat(frame, p.point(block[1]));
                            try flat.append(self.allocator, .{ .ends = block, .at = .{ a, b }, .lo = @min(a[0], b[0]), .hi = @max(a[0], b[0]), .own = true, .paved = !corner[block[0]] or !corner[block[1]] });
                        }
                    }
                }
                var any_paved = false;
                for (flat.items) |x| any_paved = any_paved or x.paved;
                if (list.len == 0 and !any_paved) continue;
                const Order = struct {
                    fn lessThan(_: void, x: Flat, y: Flat) bool {
                        if (x.lo != y.lo) return x.lo < y.lo;
                        if (x.own != y.own) return y.own;
                        return lessPair({}, x.ends, y.ends);
                    }
                };
                std.mem.sort(Flat, flat.items, {}, Order.lessThan);
                // Sorted by their least x: none further on comes within reach. Under the
                // reference scan (`spatial/scan.zig`) every pair is asked. Whether the
                // sweep should reach the tolerance's band past it, as the overlay's
                // `nearAcrossInputs` must (2026-12-09), waits for a case: `featureSize`
                // and the vertices' decisions at the same limit refuse every pair tried
                // first (Leo 2026-12-09)
                for (flat.items, 0..) |x, i| for (flat.items[i + 1 ..]) |y| {
                    if (!scan.scanning() and y.lo > x.hi + p.tol.xsect) break;
                    if (x.own and y.own and !x.paved and !y.paved) continue;
                    const x_shared: [2]bool = .{ x.ends[0] == y.ends[0] or x.ends[0] == y.ends[1], x.ends[1] == y.ends[0] or x.ends[1] == y.ends[1] };
                    const hinged = x_shared[0] or x_shared[1];
                    const with_own = x.own or y.own;
                    // A segment along a block, or along another segment, is that piece
                    if (x_shared[0] and x_shared[1]) continue;
                    const gap = if (hinged) hingedGap(x.at, @intFromBool(x_shared[0]), y.at, @intFromBool(y.ends[0] == x.ends[0] or y.ends[0] == x.ends[1])) else segmentGap(x.at[0], x.at[1], y.at[0], y.at[1]);
                    switch (p.decide.within(gap, p.tol.xsect)) {
                        .apart => {},
                        .same => refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = apartLabel(k, with_own, x.own and y.own), .measured = gap, .threshold = p.tol.xsect }),
                        .at_tolerance => |c| refusals.add(error.Degenerate, self.atFinding(c.measured, c.limit, .of(.face, @backingInt(f)))),
                    }
                };
            }
        }
        return refusals.settle(self.diag);
    }

    /// Each face of one operand within the intersection tolerance of two faces of the
    /// other at once, the three parallel within the angular tolerance and the two facing
    /// apart (Leo, 2026-11-15, 2026-11-16): the two bound a feature thinner than twice the
    /// tolerance where the face reaches both, and the face is within the tolerance of both
    /// over a band as wide as their small angle makes it, where the paves' sections
    /// (through merged vertices) may lie anywhere and the result's records decide what the
    /// shape is. No decision of the tolerance is consistent (the minimum feature size).
    /// Whether the two meet does not matter: two faces that do not meet are refused before
    /// the paves when that near (`pipeline.featureSize`), but two meeting at an edge at an
    /// angle within the angular tolerance (a knife edge) are not, and stay within twice the
    /// tolerance of each other far from it (the 10K session, 2026-11-16: a flat
    /// tetrahedron 2.1 tolerances thick, its faces meeting at 6e-5 rad, under a hull's top
    /// 4e-5 rad off them, a piece of the top within the zone of both everywhere,
    /// unclassified). Within both is at a point of the face whose feet on the two planes
    /// lie in those faces, within the tolerance of both planes (`reachesBoth`). A face
    /// crossing a thin feature steeply is not this: its sections with the two sides lie
    /// apart where the paves put them, and `sectionsApart` refuses them nearer than the
    /// tolerance. Refused (`below_feature_size`), naming the second of the two; at the
    /// tolerance to rounding (`at_tolerance`) only where no pair is clearly reached. The nightly
    /// solids fuzzer (2026-11-14): a flat tetrahedron's face 3.8e-5 rad off the top of a
    /// plate 2.5e-5 thick, within the tolerance of its top and its bottom over x 2.04–2.43.
    fn sandwiched(self: *Filler) Error!void {
        const p = self.p;
        var refusals: diagnostics.Refusals = .{};
        var pairs = try self.overlapping(&self.face_tree[0], &self.face_tree[1]);
        defer pairs.deinit(self.allocator);
        var scratch: Sandwich = .{};
        defer scratch.deinit(self.allocator);
        var near: std.ArrayList(types.FaceIndex) = .empty;
        defer near.deinit(self.allocator);
        for (0..2) |k| {
            const other = 1 - k;
            // The pairs by the face of operand `k`
            if (k == 1) std.mem.sort([2]u32, pairs.items, {}, lessSecond);
            var start: usize = 0;
            while (start < pairs.items.len) {
                var end = start;
                while (end < pairs.items.len and pairs.items[end][k] == pairs.items[start][k]) end += 1;
                defer start = end;
                const f = self.faces[k][pairs.items[start][k]];
                const frame = planar_faces.frameOf(self.body(k), f).?;
                near.clearRetainingCapacity();
                for (pairs.items[start..end]) |pair| {
                    const g = self.faces[other][pair[other]];
                    if (p.tol.parallel(frame.z, planar_faces.frameOf(self.body(other), g).?.z)) try near.append(self.allocator, g);
                }
                if (near.items.len < 2) continue;
                for (near.items, 0..) |g1, i| for (near.items[i + 1 ..]) |g2| {
                    // Facing apart: material between them, not one side's surface in two faces
                    if (vec.dot(in_face.outwardNormal(self.body(other), g1, .{ 0, 0 }), in_face.outwardNormal(self.body(other), g2, .{ 0, 0 })) >= 0) continue;
                    switch (try self.reachesBoth(k, f, frame, other, g1, g2, &scratch)) {
                        .apart => {},
                        .same => refusals.add(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(g2)), .label = if (other == 0) "two faces of the first operand facing apart, both within reach of one face of the second parallel to them," else "two faces of the second operand facing apart, both within reach of one face of the first parallel to them,", .threshold = p.tol.xsect }),
                        .at_tolerance => |c| refusals.add(error.Degenerate, self.atFinding(c.measured, c.limit, .of(.face, @backingInt(g2)))),
                    }
                };
            }
        }
        return refusals.settle(self.diag);
    }

    /// Whether a point of face `f` of operand `k` (in the plane of `frame`) lies within the
    /// intersection tolerance of the planes of faces `g1` and `g2` of operand `other`, its
    /// feet on them in the faces: the faces' triangles, put in `f`'s plane (`g1`'s and
    /// `g2`'s along their own normals, where a point's foot on them lies), meet in a region
    /// within the band of both planes, one wider than the zone (`Convex.width`, the
    /// checker's measure of a face that is no sliver; at the zone to rounding refused,
    /// `at_tolerance`, D27). Not one of any positive area: footprints that only touch along
    /// an edge meet in none where they are drawn, and in a sliver of the coordinates'
    /// rounding once the solids are moved whole, positive half the time (a box's top along
    /// a flat tetrahedron's knife edge, the two beside each other: made in place, refused
    /// `below_feature_size` moved to 3e5; the audit of fixed numbers, 2026-11-22). The
    /// same when any region is wider than the zone, whatever the others; at the tolerance
    /// when none is and one is the zone wide to rounding; apart otherwise.
    fn reachesBoth(self: *Filler, k: usize, f: types.FaceIndex, frame: Frame, other: usize, g1: types.FaceIndex, g2: types.FaceIndex, scratch: *Sandwich) Error!Verdict {
        const p = self.p;
        const xsect = p.tol.xsect;
        // The band of both planes over the face's box in its plane, first: mostly empty
        try self.flatTriangles(k, f, frame, null, &scratch.f);
        if (scratch.f.items.len == 0) return .apart;
        var lo: Vec2 = .{ std.math.inf(f64), std.math.inf(f64) };
        var hi: Vec2 = .{ -std.math.inf(f64), -std.math.inf(f64) };
        for (scratch.f.items) |t| for (t) |q| {
            lo = .{ @min(lo[0], q[0]), @min(lo[1], q[1]) };
            hi = .{ @max(hi[0], q[0]), @max(hi[1], q[1]) };
        };
        var box: Convex = .{};
        box.points[0..4].* = .{ lo, .{ hi[0], lo[1] }, hi, .{ lo[0], hi[1] } };
        box.len = 4;
        for ([2]types.FaceIndex{ g1, g2 }) |g| {
            // The plane's height over `f`'s plane, affine in its coordinates
            const plane = planar_faces.planeOf(planar_faces.frameOf(self.body(other), g).?);
            const at = plane.height(frame.origin);
            const slope: Vec2 = .{ vec.dot(plane.n, frame.x), vec.dot(plane.n, frame.y) };
            box = box.clip(slope, xsect - at).clip(.{ -slope[0], -slope[1] }, xsect + at);
        }
        if (!(box.area() > 0)) return .apart;
        try self.flatTriangles(other, g1, frame, planar_faces.frameOf(self.body(other), g1).?.z, &scratch.g1);
        try self.flatTriangles(other, g2, frame, planar_faces.frameOf(self.body(other), g2).?.z, &scratch.g2);
        var at: ?canonical.Comparison = null;
        for (scratch.f.items) |tf| {
            const in_f = box.clipTriangle(tf);
            if (!(in_f.area() > 0)) continue;
            for (scratch.g1.items) |t1| {
                const in_g1 = in_f.clipTriangle(t1);
                if (!(in_g1.area() > 0)) continue;
                for (scratch.g2.items) |t2| {
                    // A region wider than the zone: a strip narrower is no region, as a
                    // face that narrow is none (`check`'s sliver measure)
                    const width = in_g1.clipTriangle(t2).width();
                    switch (p.decide.within(width, p.tol.zone)) {
                        .same => {},
                        .apart => return .same,
                        .at_tolerance => |c| if (at == null) {
                            at = c;
                        },
                    }
                }
            }
        }
        return if (at) |c| .{ .at_tolerance = c } else .apart;
    }

    /// Face `g` of operand `k`'s triangles in the plane of `frame`, counter-clockwise
    /// there, into `out`: its merged vertices put on that plane along `direction` (the face's
    /// own normal, where a point's foot on it lies), or straight down for none.
    fn flatTriangles(self: *Filler, k: usize, g: types.FaceIndex, frame: Frame, direction: ?Vec3, out: *std.ArrayList([3]Vec2)) Error!void {
        const p = self.p;
        out.clearRetainingCapacity();
        const corners = try overlap.FaceTriangles.ofFace(self.allocator, self.body(k), g, self.diag);
        defer self.allocator.free(corners);
        const plane = planar_faces.planeOf(frame);
        for (corners) |t| {
            var flat: [3]Vec2 = undefined;
            for (t, &flat) |v, *q| {
                const point = p.point(p.vertex_of[k][@backingInt(v)]);
                const onto = if (direction) |n| vec.addScaled(point, n, -plane.height(point) / vec.dot(plane.n, n)) else point;
                q.* = planar_faces.flat(frame, onto);
            }
            const turn = vec.cross2(vec.sub2(flat[1], flat[0]), vec.sub2(flat[2], flat[0]));
            if (turn == 0) continue;
            if (turn < 0) std.mem.swap(Vec2, &flat[1], &flat[2]);
            try out.append(self.allocator, flat);
        }
    }

    /// Each pave block of face `f` of operand `k` whose middle is inside face `g` of
    /// operand `other` (one plane): a section segment of `g`. Its ends must lie in `g`'s
    /// plane within the tolerance and their gaps, as `liesIn` takes a face's vertices to
    /// (where in that plane is the imprint's: a piece from `g`'s boundary to an end just
    /// outside it is one): the two faces are in one plane by one's vertices against the
    /// other's plane, and a face whose plane a chain's group moved off its own boundary
    /// (D28) takes the other face within the tolerance of its plane while its boundary
    /// inside that face lies beyond it (the nightly, 2026-11-15: a union's top moved 7e-5
    /// onto a box's plane, a hull's top 1.8e-4 from that plane and 2.5e-4 from the top's
    /// edges, at a tolerance of 2e-4: the hull's top split where the paves found no point,
    /// `imprint_unmatched`). Within the tolerance is not transitive there, and no decision
    /// of it is consistent: refused (`below_feature_size`), naming `f`. So is a block that
    /// comes within the tolerance of one of `g`'s own pieces in that plane where the paves
    /// did not join them (`apartInPlane`).
    fn blocksInside(self: *Filler, k: usize, f: types.FaceIndex, other: usize, g: types.FaceIndex) Error!void {
        const p = self.p;
        const body_k = self.body(k);
        const frame = planar_faces.frameOf(self.body(other), g).?;
        const plane = planar_faces.planeOf(frame);
        var crossing: std.ArrayList(struct { edge: types.EdgeIndex, block: [2]u32 }) = .empty;
        defer crossing.deinit(self.allocator);
        var imprinted: std.ArrayList(u32) = .empty;
        defer imprinted.deinit(self.allocator);
        var loops = traverse.Loops.init(body_k, f);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body_k, l);
            while (it.next() catch return corrupt(self.diag)) |c| {
                const e = body_k.coedge(c).edge;
                const list = p.edge_paves[k][@backingInt(e)].items;
                for (list[0 .. list.len - 1], list[1..]) |x, y| {
                    const mid = middle(p.point(x.vertex), p.point(y.vertex));
                    const place = try self.placeIn(other, g, mid, null);
                    const lie = try self.lies(other, g, x.vertex, y.vertex, mid, place, .{ .operand = @intCast(k), .face = @backingInt(f) });
                    for ([2]u32{ x.vertex, y.vertex }) |v| try self.heldToPlane(k, f, other, g, plane, v, lie == .in);
                    if (lie != .in) {
                        switch (try self.passesOut(other, g, x.vertex, y.vertex)) {
                            .no => {},
                            // From inside `g` to outside it in that plane, with no merged
                            // vertex where it crosses `g`'s boundary: decided below, once the
                            // blocks imprinted on `g` are known
                            .from_inside => try crossing.append(self.allocator, .{ .edge = e, .block = .{ x.vertex, y.vertex } }),
                            // From `g`'s boundary to outside it across `g`: where in that
                            // plane it passes `g`'s boundary, the two faces' imprints part
                            .from_boundary => if (try self.crossesInPlane(k, e, .{ x.vertex, y.vertex }, other, g, frame, f)) try self.apartInPlane(k, e, .{ x.vertex, y.vertex }, other, g, frame, f),
                        }
                        continue;
                    }
                    try self.apartInPlane(k, e, .{ x.vertex, y.vertex }, other, g, frame, f);
                    try p.sections[other][@backingInt(g)].append(self.allocator, .{ @min(x.vertex, y.vertex), @max(x.vertex, y.vertex) });
                    try imprinted.appendSlice(self.allocator, &.{ x.vertex, y.vertex });
                    self.tally();
                }
            }
        }
        // A block leaving `g` from the end of one imprinted on it: the imprint ends there,
        // inside `g`, where `g`'s imprint of the other face has no end (`passesOut`)
        for (crossing.items) |c| {
            const inside = if (try self.placeIn(other, g, p.point(c.block[0]), c.block[0]) == .inside) c.block[0] else c.block[1];
            if (std.mem.indexOfScalar(u32, imprinted.items, inside) == null) continue;
            try self.apartInPlane(k, c.edge, c.block, other, g, frame, f);
        }
    }

    /// Merged vertex `v`, an end of a pave block of face `f` of operand `k` in one plane
    /// with face `g` of operand `other` (`plane` `g`'s), held to that plane where `g`'s
    /// imprint, in it, holds the vertex: an end of a block imprinted on `g` (`in_g`), or of
    /// any block of `f`'s boundary, a vertex the paves did not put on `g`'s edges, whose
    /// foot on the plane is in `g` or on its boundary (placed as `placeIn` places a point
    /// of `g`'s plane, the vertex's gap its reach). Beyond its reach of the plane there it
    /// is refused (`below_feature_size`, naming `f`): `f` is in `g`'s plane by the faces'
    /// vertices (`facePair`, either face's in the other's), its boundary over `g` is not,
    /// and within the tolerance is not transitive there; at the reach to rounding of the
    /// plane, or at `g`'s boundary to rounding by the foot, where the other part holds,
    /// refused `at_tolerance` (naming `g`). Asked only of the ends of blocks imprinted on
    /// `g`, a vertex of `f`'s bottom edge 1.5e-5 off `f`'s plane and 3e-5 off `g`'s, its
    /// foot exactly on `g`'s bottom edge in the plane, ended two blocks that ran along
    /// that edge in the plane and were read beside `g` by its loops (the tie at its
    /// boundary taken by the winding): `f`'s imprint bounded the region over `g` through
    /// the vertex and `g`'s along its own edge without it, no fragment the other's twin
    /// (`imprint_unmatched`; the locus_solids session on aef0aa4f, ka, 2026-12-15).
    fn heldToPlane(self: *Filler, k: usize, f: types.FaceIndex, other: usize, g: types.FaceIndex, plane: Plane, v: u32, in_g: bool) Error!void {
        const p = self.p;
        const off: Verdict = switch (self.planeVerdict(plane, v)) {
            .same => return,
            .apart => .same,
            .at_tolerance => |c| .{ .at_tolerance = c },
        };
        const over: Verdict = if (in_g) .same else over: {
            // A pave of `g`'s edges is on `g` by the paves' record (`faceVerdict`, D28)
            if (try self.paveOfFace(other, g, v)) return;
            const q = p.point(v);
            break :over switch (try self.placedIn(other, g, vec.addScaled(q, plane.n, -plane.height(q)), v)) {
                .inside, .boundary => .same,
                .outside => .apart,
                .at_tolerance => |c| .{ .at_tolerance = c },
            };
        };
        if (!try self.settle(canonical.both(off, over), .of(.face, @backingInt(g)))) return;
        return self.diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = if (k == 0) "a face of the first operand in one plane with a face of the second, its boundary over that face beyond reach of its plane," else "a face of the second operand in one plane with a face of the first, its boundary over that face beyond reach of its plane,", .measured = @abs(plane.height(p.point(v))), .threshold = p.tol.xsect + p.gaps.items[v] });
    }

    /// Whether the pave block from merged vertex `u` to `w` runs from strictly inside face
    /// `g` of operand `other`, or from its boundary, to strictly outside it, in either order
    /// (`Passes`). From inside, it crosses `g`'s boundary between two of its paves, where
    /// the paves found no vertex. Faces taken for
    /// one plane whose boundaries pass each other there beyond the tolerance, which the
    /// plane drops: a wall's face 1.83e-5 to 2.03e-5 off a hull's, turned 1e-6 rad, its edge
    /// from a corner inside the hull's face 1.97e-5 off it out past the hull's edge 2.0e-5
    /// from it, the hull's imprint of the wall a spur to that corner and the wall's of the
    /// hull another (`imprint_unmatched`; the ReleaseSafe session on ff515852, dd). Where
    /// the block leaves from the end of a block imprinted on `g`, the imprint ends inside
    /// `g` with no end in the other face's imprint of `g`, and the block goes to
    /// `apartInPlane`, which refuses it where it meets `g`'s boundary in the plane (Leo,
    /// 2026-11-18: refused, not decided again in the plane); where it leaves from no
    /// imprint, neither face's imprint ends there, and the two agree (a box's corner 1.1
    /// tolerances over a slab's edge 0.9 under its top's plane, beside it: made, sound).
    /// A block from `g`'s boundary (a merged vertex on it) to strictly outside it that
    /// passes through `g`, crossing a piece of `g`'s boundary clearly (`crossesInPlane`),
    /// leaves it where the paves found no vertex too, and goes to `apartInPlane` whatever
    /// was imprinted: the face's region over `g` is bounded by it from that vertex, so
    /// `g`'s imprint of the face needs it as a section from there, and it has none, its
    /// middle outside `g`. Two plates' faces in one plane by three merged
    /// corners of where they overlap, the fourth 1.3e-8 past the tolerance and unmerged
    /// (the second turned 1e-9 rad), each face's edge running from a corner on the other's
    /// boundary across it and out at that fourth corner: each face's imprint of the other
    /// went past the overlap (`imprint_unmatched`; the locus_solids session on 419c261b,
    /// fe). Out of `g` from its boundary without passing through it past the tolerance,
    /// the block bounds nothing of `g` and is made, within the tolerance of `g`'s boundary
    /// in the plane or not: sent to `apartInPlane` whatever its way, such blocks refused 22
    /// sound cases of the edge matrix (find ba's family, a plate's edge along a notch's
    /// wall 1.5e-5 off it in the plane, past its inner corner).
    fn passesOut(self: *Filler, other: usize, g: types.FaceIndex, u: u32, w: u32) Error!Passes {
        const at_u = try self.placeIn(other, g, self.p.point(u), u);
        const at_w = try self.placeIn(other, g, self.p.point(w), w);
        if (at_u != .outside and at_w != .outside) return .no;
        return switch (if (at_u == .outside) at_w else at_u) {
            .outside => .no,
            .inside => .from_inside,
            .boundary => .from_boundary,
        };
    }

    /// Whether the pave block `block` of edge `e` of operand `k` crosses one of the pave
    /// blocks of face `g` of operand `other` (`frame` `g`'s) in that plane, one sharing no
    /// vertex with it, clearly: each block's ends on either side of the other's line,
    /// each past the tolerance and both edges' gaps from it (`edgesMeet`), so the block
    /// runs through `g` from one side of that piece to the other; at the tolerance to
    /// rounding, with no piece crossed clearly, refused (`at_tolerance`, naming face `f`),
    /// whichever piece comes first. A block from `g`'s boundary
    /// out of it that passes within the tolerance of `g`'s boundary, or crosses it within
    /// that, runs through nothing of `g` past the tolerance: a plate's back face in one
    /// plane with a notch's wall 1e-5 off, its bottom edge from the notch's outer corner
    /// along the wall's top edge and out past its inner corner, 1.5e-5 over it in the
    /// plane, the two faces' imprints agreeing, made (the edge matrix's family of find ba).
    fn crossesInPlane(self: *Filler, k: usize, e: types.EdgeIndex, block: [2]u32, other: usize, g: types.FaceIndex, frame: Frame, f: types.FaceIndex) Error!bool {
        const p = self.p;
        const a = planar_faces.flat(frame, p.point(block[0]));
        const b = planar_faces.flat(frame, p.point(block[1]));
        const in_plane = try self.inPlaneOf(other, g, frame);
        var at: ?canonical.Comparison = null;
        // A piece crossing the block lies in its box
        try in_plane.near(self.allocator, a, b, self.edgeGapOf(k, e) + p.rounding, &self.near_blocks);
        for (self.near_blocks.items) |item| {
            const piece = in_plane.blocks[item];
            const x = piece.ends[0];
            const y = piece.ends[1];
            if (x == block[0] or x == block[1] or y == block[0] or y == block[1]) continue;
            const u = piece.at[0];
            const w = piece.at[1];
            const o = [4]f64{ predicates.orient2d(a, b, u), predicates.orient2d(a, b, w), predicates.orient2d(u, w, a), predicates.orient2d(u, w, b) };
            if (!((o[0] > 0) != (o[1] > 0) and o[0] != 0 and o[1] != 0 and (o[2] > 0) != (o[3] > 0) and o[2] != 0 and o[3] != 0)) continue;
            const block_length = vec.distance2(a, b);
            const piece_length = vec.distance2(u, w);
            var verdict: Verdict = .apart;
            for ([4]f64{ @abs(o[0]) / block_length, @abs(o[1]) / block_length, @abs(o[2]) / piece_length, @abs(o[3]) / piece_length }) |d| {
                verdict = canonical.either(verdict, p.decide.edgesMeet(d, self.edgeGapOf(k, e), self.edgeGapOf(other, piece.edge)));
            }
            switch (verdict) {
                .apart => return true,
                .same => {},
                .at_tolerance => |cmp| if (at == null) {
                    at = cmp;
                },
            }
        }
        if (at) |cmp| return self.atTolerance(cmp.measured, cmp.limit, .of(.face, @backingInt(f)));
        return false;
    }

    /// The pave block `block` of edge `e` of operand `k`, a section of face `g` of operand
    /// `other` in one plane with it (`frame` `g`'s): refused (`below_feature_size`, naming
    /// face `f`, the block's) where, in that plane, it comes within the tolerance and both
    /// edges' gaps of one of `g`'s own pave blocks (`edgesMeet`) other than where the paves
    /// joined them, a merged vertex the two share. Taken for one plane, the pair's distance
    /// along its normal is dropped (the tolerance at most, each face's vertices on either
    /// side of it), so a corner of `g` the paves found 2.013e-4 from the block's edge, off
    /// it at a tolerance of 2e-4, was 2e-5 from it in `g`'s plane, and the imprint's overlay
    /// welded it onto the block (`imprint_unmatched`; the nightly, 2026-11-18: a hull's
    /// bottom 1.8e-4 under a plate's, a corner of a plate under the hull 1.5e-5 below it).
    /// Leo, 2026-11-18: refused, not decided again in the plane. A pair of blocks sharing
    /// one vertex is measured by their other ends (a crossing is the paves' to find). At
    /// the reach to rounding (`at_tolerance`) only where no piece is clearly within it,
    /// whichever piece comes first.
    fn apartInPlane(self: *Filler, k: usize, e: types.EdgeIndex, block: [2]u32, other: usize, g: types.FaceIndex, frame: Frame, f: types.FaceIndex) Error!void {
        const p = self.p;
        const a = planar_faces.flat(frame, p.point(block[0]));
        const b = planar_faces.flat(frame, p.point(block[1]));
        const in_plane = try self.inPlaneOf(other, g, frame);
        var at: ?canonical.Comparison = null;
        try in_plane.near(self.allocator, a, b, self.edgeGapOf(k, e) + p.rounding, &self.near_blocks);
        for (self.near_blocks.items) |item| {
            const near = in_plane.blocks[item];
            const piece = near.ends;
            const shared_0 = piece[0] == block[0] or piece[0] == block[1];
            const shared_1 = piece[1] == block[0] or piece[1] == block[1];
            if (shared_0 and shared_1) continue;
            const u = near.at[0];
            const w = near.at[1];
            // Sharing one: the ends the two do not share, each against the other
            const gap = if (shared_0 or shared_1) hingedGap(.{ u, w }, @intFromBool(shared_0), .{ a, b }, @intFromBool(block[0] == piece[0] or block[0] == piece[1])) else segmentGap(a, b, u, w);
            switch (p.decide.edgesMeet(gap, self.edgeGapOf(k, e), self.edgeGapOf(other, near.edge))) {
                .apart => {},
                .at_tolerance => |cmp| if (at == null) {
                    at = cmp;
                },
                .same => return self.diag.fail(error.Degenerate, .{ .code = .below_feature_size, .entity = .of(.face, @backingInt(f)), .label = if (k == 0) "a face of the first operand in one plane with a face of the second, its boundary within reach of that face's boundary in the plane, not where the paves met them, by" else "a face of the second operand in one plane with a face of the first, its boundary within reach of that face's boundary in the plane, not where the paves met them, by", .measured = gap, .threshold = incidence.jointReach(p.tol, self.edgeGapOf(k, e), self.edgeGapOf(other, near.edge)) }),
            }
        }
        if (at) |cmp| return self.atTolerance(cmp.measured, cmp.limit, .of(.face, @backingInt(f)));
    }

    /// Face `g` of operand `other`'s `InPlane` in `frame` (its own: every question of it
    /// asks in that one), built on first asking.
    fn inPlaneOf(self: *Filler, other: usize, g: types.FaceIndex, frame: Frame) Error!*const InPlane {
        const p = self.p;
        const entry = try self.in_plane[other].getOrPut(self.allocator, @backingInt(g));
        if (entry.found_existing) {
            std.debug.assert(entry.value_ptr.paves == self.paves_added and std.meta.eql(entry.value_ptr.frame, frame));
            return entry.value_ptr;
        }
        errdefer _ = self.in_plane[other].remove(@backingInt(g));
        const body_g = self.body(other);
        const rim = try self.rimOf(other, g);
        var blocks: std.ArrayList(InPlane.Block) = .empty;
        defer blocks.deinit(self.allocator);
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(self.allocator);
        var place: u32 = 0;
        var loops = traverse.Loops.init(body_g, g);
        while (loops.next() catch return corrupt(self.diag)) |l| {
            var it = traverse.Coedges.init(body_g, l);
            while (it.next() catch return corrupt(self.diag)) |c| : (place += 1) {
                const eg = body_g.coedge(c).edge;
                // An edge the face has twice, at its first place
                if (rim.place(@backingInt(eg)).? != place) continue;
                const grow = p.tol.xsect + self.edgeGapOf(other, eg) + p.rounding;
                const list = p.edge_paves[other][@backingInt(eg)].items;
                for (list[0 .. list.len - 1], list[1..]) |x, y| {
                    const u = planar_faces.flat(frame, p.point(x.vertex));
                    const w = planar_faces.flat(frame, p.point(y.vertex));
                    try blocks.append(self.allocator, .{ .edge = eg, .ends = .{ x.vertex, y.vertex }, .at = .{ u, w } });
                    var box = Box3.ofPoint(.{ u[0], u[1], 0 });
                    box.grow(.{ w[0], w[1], 0 });
                    try boxes.append(self.allocator, box.inflated(grow));
                }
            }
        }
        var tree = try Bvh.build(self.allocator, boxes.items);
        errdefer tree.deinit(self.allocator);
        entry.value_ptr.* = .{ .frame = frame, .blocks = try blocks.toOwnedSlice(self.allocator), .tree = tree, .paves = self.paves_added };
        return entry.value_ptr;
    }
};

/// What `Filler.sectionsApart` says of two pieces on a face of operand `k` too near each
/// other: two the other operand leaves on it, one and a piece of the face's own boundary
/// (`with_own`), or two of the face's own pieces, one ending at a vertex the other operand
/// left there (`both_own`).
fn apartLabel(k: usize, with_own: bool, both_own: bool) []const u8 {
    if (both_own) return if (k == 0) "a vertex the second operand leaves on the boundary of a face of the first, nearer another piece of that boundary in its plane than the reach where the paves did not join them," else "a vertex the first operand leaves on the boundary of a face of the second, nearer another piece of that boundary in its plane than the reach where the paves did not join them,";
    if (with_own) return if (k == 0) "a piece the second operand leaves on a face of the first, nearer the face's own boundary in its plane than the reach where the paves did not join them," else "a piece the first operand leaves on a face of the second, nearer the face's own boundary in its plane than the reach where the paves did not join them,";
    return if (k == 0) "two of the pieces the second operand leaves on a face of the first, nearer each other in its plane than the reach away from where they meet," else "two of the pieces the first operand leaves on a face of the second, nearer each other in its plane than the reach away from where they meet,";
}

/// The distance in a plane between two segments sharing one end, `x`'s other end its
/// `x_other`-th and `y`'s its `y_other`-th: the least of each other end's from the other
/// segment (a crossing is the paves' to find).
fn hingedGap(x: [2]Vec2, x_other: usize, y: [2]Vec2, y_other: usize) f64 {
    return @min(pointGap(x[x_other], y[0], y[1]), pointGap(y[y_other], x[0], x[1]));
}

/// The distance between the segments from `a` to `b` and from `c` to `d` in a plane: 0 when
/// they cross (the exact orientations), else the least of each end's from the other.
fn segmentGap(a: Vec2, b: Vec2, c: Vec2, d: Vec2) f64 {
    const o1 = predicates.orient2d(a, b, c);
    const o2 = predicates.orient2d(a, b, d);
    const o3 = predicates.orient2d(c, d, a);
    const o4 = predicates.orient2d(c, d, b);
    if (((o1 > 0 and o2 < 0) or (o1 < 0 and o2 > 0)) and ((o3 > 0 and o4 < 0) or (o3 < 0 and o4 > 0))) return 0;
    return @min(@min(pointGap(c, a, b), pointGap(d, a, b)), @min(pointGap(a, c, d), pointGap(b, c, d)));
}

/// The part of parameter span `span` where `at0 + t·slope ≥ 0`; empty (its low end past its
/// high one) when none is.
fn clip(span: [2]f64, at0: f64, slope: f64) [2]f64 {
    if (slope == 0) return if (at0 >= 0) span else .{ 1, 0 };
    const t = -at0 / slope;
    return if (slope > 0) .{ @max(span[0], t), span[1] } else .{ span[0], @min(span[1], t) };
}

fn lessSpan(_: void, x: [2]f64, y: [2]f64) bool {
    return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]);
}

/// The distance from `q` to the segment from `a` to `b` in a plane
/// (`incidence.segmentDistance2`, from the end nearer `q`): the same two segments measure
/// the same to the last bit whichever comes first, whichever way each runs, and mirrored.
/// From `a` along `b − a` the rounding went with the order: a block of one hull's face and
/// a section of another 2e-5 and a hair apart measured 2.0000000056848476e-5 one way round
/// and 2.0000000056756098e-5 the other, either side of D27's band about the intersection
/// tolerance, and the intersection was made one way round and refused `at_tolerance` the
/// other (find co, a locus_solids ReleaseSafe run, 2026-11-22). From the lesser end by x,
/// then y, a mirror in x reversed it (the audit of 2026-12-14, O3-b).
fn pointGap(q: Vec2, a: Vec2, b: Vec2) f64 {
    return incidence.segmentDistance2(a, b, q);
}

/// The point halfway between `a_given` and `b_given`, from the lesser end whichever is
/// given first (`incidence.lesserFirst`, as `incidence.segmentDistance` measures a piece's
/// distance from a point): a piece's ends come in the order of the merged vertices'
/// numbering and of the faces' line, which swapping the operands changes, and from the
/// given end its last bits went with the order (the audit of 2026-12-06, A5: find co's
/// class).
pub fn middle(a_given: Vec3, b_given: Vec3) Vec3 {
    const ends = incidence.lesserFirst(a_given, b_given);
    return vec.lerp(ends[0], ends[1], 0.5);
}

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

fn lessSecond(_: void, x: [2]u32, y: [2]u32) bool {
    return x[1] < y[1] or (x[1] == y[1] and x[0] < y[0]);
}

fn lessPair(_: void, x: [2]u32, y: [2]u32) bool {
    return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]);
}

fn lessTriple(_: void, x: [3]u32, y: [3]u32) bool {
    return std.mem.order(u32, &x, &y) == .lt;
}

/// A pave block's two vertices against a block of `Filler.commonBlocks`' list, by its first
/// two entries.
fn orderBlock(key: [2]u32, block: [3]u32) std.math.Order {
    return std.mem.order(u32, &key, block[0..2]);
}

fn sortUnique(comptime T: type, list: *std.ArrayList(T), comptime lessThan: fn (void, T, T) bool) void {
    std.mem.sort(T, list.items, {}, lessThan);
    var kept: usize = 0;
    for (list.items) |item| {
        if (kept > 0 and !lessThan({}, list.items[kept - 1], item)) continue;
        list.items[kept] = item;
        kept += 1;
    }
    list.shrinkRetainingCapacity(kept);
}

/// What a refusal at the tolerance was deciding, by its stage.
fn stageLabel(stage: Stage) []const u8 {
    return switch (stage) {
        .vertex_vertex => "a vertex of the first operand and one of the second, merged or not (vertex–vertex)",
        .vertex_edge => "a vertex on an edge of the other operand or not (vertex–edge)",
        .edge_edge => "two edges of the operands crossing or not (edge–edge)",
        .vertex_face => "a vertex on a face of the other operand or not (vertex–face)",
        .edge_face => "an edge's end on a face's plane of the other operand or not (edge–face)",
        else => "a face in a face's plane of the other operand or not (face–face)",
    };
}

/// What a pave would split an edge at, for a refusal's label (`tooSmallLabel`): what the
/// class under way meets the edge with (a vertex of the other operand, an edge of it
/// crossing, a face it crosses), or a crossing that class made elsewhere, tried against
/// the edge (`Filler.crossingOnEdges`).
const SplitAt = enum { own, crossing };

/// What a refusal of an edge too short to split says, naming the operand and the
/// interference class that would have split it.
fn tooSmallLabel(k: usize, stage: Stage, split: SplitAt) []const u8 {
    if (split == .crossing) return switch (stage) {
        .edge_edge => if (k == 0) "an edge of the first operand, too short to split at a crossing of two edges on it (edge–edge)" else "an edge of the second operand, too short to split at a crossing of two edges on it (edge–edge)",
        else => if (k == 0) "an edge of the first operand, too short to split at a crossing of an edge and a face on it (edge–face)" else "an edge of the second operand, too short to split at a crossing of an edge and a face on it (edge–face)",
    };
    return switch (stage) {
        .vertex_edge => if (k == 0) "an edge of the first operand, too short to split at a vertex of the second on it (vertex–edge)" else "an edge of the second operand, too short to split at a vertex of the first on it (vertex–edge)",
        .edge_edge => if (k == 0) "an edge of the first operand, too short to split where an edge of the second crosses it (edge–edge)" else "an edge of the second operand, too short to split where an edge of the first crosses it (edge–edge)",
        else => if (k == 0) "an edge of the first operand, too short to split where it crosses a face of the second (edge–face)" else "an edge of the second operand, too short to split where it crosses a face of the first (edge–face)",
    };
}

/// The root of `i` in the union–find `root` (each entry its parent, a root its own),
/// halving the path.
fn findRoot(root: []u32, i: u32) u32 {
    var x = i;
    while (root[x] != x) {
        root[x] = root[root[x]];
        x = root[x];
    }
    return x;
}

/// The grid of the merged vertices, its cells sized for `joinedVertex`'s search: the
/// tolerance, two gaps each within the zone, and the rounding.
fn cellsFor(tol: Tolerance, rounding: f64) grid.Grid {
    return grid.Grid.forReach(tol.xsect + 2 * tol.zone + rounding);
}

fn gridError(diag: *Diagnostics, err: grid.Error) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.OutOfRange => diag.fail(error.InvalidInput, .{ .code = .too_large_for_tolerance, .label = "a vertex" }),
    };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "an operand");
}

/// Merged vertex `v`'s point among `points` (`planar_faces.Along.places`' accessor).
fn mergedPoint(points: []const Vec3, v: u32) Vec3 {
    return points[v];
}

/// Whether merged vertex `v` of a pair's can end a piece of where the two faces meet:
/// every one the paves have on both faces can (`Along.places`).
fn onBoth(_: []const Vec3, _: u32) bool {
    return true;
}

/// `Filler.lineThrough` on merged vertices at `points` with gaps `gaps` (each more than the
/// welding distance from the others), decided at `tol` and the coordinates' size `scale`:
/// the direction of their line, null for one plane, or the refusal in `diag`. The paves'
/// decision alone, for the tests that hold it to every frame and order of its vertices.
pub fn lineThroughPoints(allocator: std.mem.Allocator, tol: Tolerance, scale: f64, points: []const Vec3, gaps: []const f64, diag: *Diagnostics) Error!?Vec3 {
    const decide: incidence.Decider = .{ .tol = tol, .scale = scale };
    const rounding = decide.band();
    var p: Paves = .{ .allocator = allocator, .tol = tol, .operands = undefined, .decide = decide, .rounding = rounding, .cells = cellsFor(tol, rounding) };
    defer p.points.deinit(allocator);
    defer p.gaps.deinit(allocator);
    defer p.cells.deinit(allocator);
    try p.points.appendSlice(allocator, points);
    try p.gaps.appendSlice(allocator, gaps);
    const vertices = try allocator.alloc(u32, points.len);
    defer allocator.free(vertices);
    for (vertices, 0..) |*v, i| v.* = @intCast(i);
    var stage: Stage = .face_face;
    var filler: Filler = .{ .p = &p, .allocator = allocator, .options = .{}, .diag = diag, .stage = &stage };
    return filler.lineThrough(vertices, .of(.face, 0));
}
