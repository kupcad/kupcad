//! A face's edges in trees, for the questions a boolean asks of one face many times
//! (`boolean/pave.zig`'s `placeIn`): the distance from a point to the face's boundary, when
//! within a reach, and where a point of a planar face with straight edges lies by the exact
//! crossing count of `in_face`. The same answers as `in_face`'s scans of every edge, from the
//! edges a tree finds near the point or across the point's ray: an edge farther than the
//! reach has a box, grown by it, that does not hold the point; an edge the ray from the
//! point to +x crosses spans the point's height and reaches east of it. Each query is then
//! logarithmic in the face's edges (two 1000-sided prisms whose ends lie in one plane asked
//! a scan of every edge for each of thousands of points, most of the union's second,
//! 2026-11-14). A ray's meeting with a face (`in_face.meeting`) asks it too, of each face of
//! many edges that the point classification's rays meet (`query/index.zig` keeps one for
//! each such face), each edge's box holding the side the face is drawn with there too;
//! a ray at a plate of 64 holes walked its whole top for every meeting, 15.6 times
//! its 16's work (the complexity guards, 2026-12-07).

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const in_face = @import("in_face.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const bbox = @import("../topology/bbox.zig");
const Body = body_mod.Body;
const Box3 = geometry.Box3;
const Bvh = bvh_mod.Bvh;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

/// The edges past which a face is worth its trees: below, a scan of its edges is as quick.
pub const INDEXED_AT_LEAST = 32;

/// How far east a crossing ray's box reaches: past any coordinate a face holds (the scale
/// guard keeps them far below it).
const EAST: f64 = std.math.floatMax(f64) / 4;

pub const FaceEdges = struct {
    face: types.FaceIndex,
    /// The face's coedges and their edges, in its loops' order (a coedge's place), and its
    /// loops' lone vertices, each with the place its loop starts at (its coedges' first).
    coedges: []types.CoedgeIndex,
    edges: []types.EdgeIndex,
    lone: []types.VertexIndex,
    lone_at: []u32,
    /// Each edge's box grown by `reach`, the farthest a distance query may ask.
    near: Bvh,
    reach: f64,
    /// A planar face whose edges are lines and circles' arcs (as `in_face.windsPlanar`
    /// counts it): its plane's frame, and each coedge's image in it, in a tree by their
    /// boxes in the plane.
    flat: ?Flat,

    const Flat = struct {
        frame: geometry.Frame,
        /// Each coedge's image in the plane, the coedge's way (`in_face.Piece`).
        segments: []in_face.Piece,
        tree: Bvh,
    };

    /// Face `f` of `body`'s edges in trees, distances asked within `reach` at most.
    pub fn build(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, reach: f64, diag: *Diagnostics) Error!FaceEdges {
        return buildOf(allocator, body, &.{f}, null, reach, false, diag);
    }

    /// `build` of `faces`, on one plane's record, as the one face they would be joined: without the
    /// edges between two of them, `set` the set of them.
    pub fn buildJoined(allocator: std.mem.Allocator, body: *const Body, faces: []const types.FaceIndex, set: *const std.DynamicBitSetUnmanaged, reach: f64, diag: *Diagnostics) Error!FaceEdges {
        return buildOf(allocator, body, faces, set, reach, false, diag);
    }

    /// `build`, each edge's box holding the side the face is drawn with there too (`atEdge`).
    pub fn buildForRays(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, reach: f64, diag: *Diagnostics) Error!FaceEdges {
        return buildOf(allocator, body, &.{f}, null, reach, true, diag);
    }

    fn buildOf(allocator: std.mem.Allocator, body: *const Body, faces: []const types.FaceIndex, joined: ?*const std.DynamicBitSetUnmanaged, reach: f64, rays: bool, diag: *Diagnostics) Error!FaceEdges {
        var coedges: std.ArrayList(types.CoedgeIndex) = .empty;
        defer coedges.deinit(allocator);
        var edges: std.ArrayList(types.EdgeIndex) = .empty;
        defer edges.deinit(allocator);
        var lone: std.ArrayList(types.VertexIndex) = .empty;
        defer lone.deinit(allocator);
        var lone_at: std.ArrayList(u32) = .empty;
        defer lone_at.deinit(allocator);
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        var segments: std.ArrayList(in_face.Piece) = .empty;
        defer segments.deinit(allocator);
        var flat_boxes: std.ArrayList(Box3) = .empty;
        defer flat_boxes.deinit(allocator);
        const face = body.face(faces[0]);
        var planar = face.surface.kind == .plane;
        const frame = if (planar) body.geometry.planes.items[face.surface.index].frame else undefined;
        const up = if (planar) frame.turn() else undefined;
        for (faces) |f| {
            var loops = traverse.Loops.init(body, f);
            while (loops.next() catch return corrupt(diag)) |l| {
                const first: u32 = @intCast(coedges.items.len);
                if (body.loop(l).vertex != .none) {
                    try lone.append(allocator, body.loop(l).vertex);
                    try lone_at.append(allocator, first);
                }
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(diag)) |c| {
                    if (joined) |set| if (isBetween(body, c, set)) continue;
                    const e = body.coedge(c).edge;
                    try coedges.append(allocator, c);
                    try edges.append(allocator, e);
                    var bounds = bbox.edgeBounds(body, e);
                    var beyond = reach;
                    if (rays) if (in_face.drawnSide(body, f, e)) |side| {
                        bounds.grow(side.a);
                        bounds.grow(side.b);
                        beyond = side.reach(reach);
                    };
                    try boxes.append(allocator, bounds.inflated(beyond));
                    if (!planar) continue;
                    const a3 = frame.toLocal(body.point(body.coedgeStart(c)));
                    const b3 = frame.toLocal(body.point(body.coedgeEnd(c)));
                    var segment: in_face.Piece = .{ .a = .{ a3[0], a3[1] }, .b = .{ b3[0], b3[1] } };
                    var box = Box3.ofPoint(.{ segment.a[0], segment.a[1], 0 });
                    box.grow(.{ segment.b[0], segment.b[1], 0 });
                    switch (body.geometry.curve(body.edge(e).curve)) {
                        .line => {},
                        // The arc's whole circle, rounded outward: off its box the ray's
                        // crossing of the arc and its radii (`ray_crossing.arc`) is even
                        .circle => |circle| {
                            const c3 = frame.toLocal(circle.c);
                            const centre: Vec2 = .{ c3[0], c3[1] };
                            segment.arc = .{ .centre = centre, .r = circle.r, .ccw = circle.ccwAbout(up, body.coedge(c).same_sense) };
                            for (0..2) |k| {
                                box.min[k] = @min(box.min[k], std.math.nextAfter(f64, centre[k] - circle.r, -std.math.inf(f64)));
                                box.max[k] = @max(box.max[k], std.math.nextAfter(f64, centre[k] + circle.r, std.math.inf(f64)));
                            }
                        },
                        .ellipse, .nurbs => {
                            planar = false;
                            continue;
                        },
                    }
                    try segments.append(allocator, segment);
                    try flat_boxes.append(allocator, box);
                }
            }
        }
        var near = try Bvh.build(allocator, boxes.items);
        errdefer near.deinit(allocator);
        var flat: ?Flat = null;
        if (planar) {
            var tree = try Bvh.build(allocator, flat_boxes.items);
            errdefer tree.deinit(allocator);
            flat = .{ .frame = frame, .segments = try segments.toOwnedSlice(allocator), .tree = tree };
        }
        errdefer if (flat) |*fl| {
            allocator.free(fl.segments);
            fl.tree.deinit(allocator);
        };
        const owned_coedges = try coedges.toOwnedSlice(allocator);
        errdefer allocator.free(owned_coedges);
        const owned_edges = try edges.toOwnedSlice(allocator);
        errdefer allocator.free(owned_edges);
        const owned_lone = try lone.toOwnedSlice(allocator);
        errdefer allocator.free(owned_lone);
        return .{ .face = faces[0], .coedges = owned_coedges, .edges = owned_edges, .lone = owned_lone, .lone_at = try lone_at.toOwnedSlice(allocator), .near = near, .reach = reach, .flat = flat };
    }

    /// Whether coedge `c`'s edge is between two faces of `set`, one of them its own.
    pub fn isBetween(body: *const Body, c: types.CoedgeIndex, set: *const std.DynamicBitSetUnmanaged) bool {
        const partner = body.coedge(c).partner;
        return partner != .none and set.isSet(@backingInt(body.loop(body.coedge(partner).loop).face));
    }

    pub fn deinit(self: *FaceEdges, allocator: std.mem.Allocator) void {
        allocator.free(self.coedges);
        allocator.free(self.edges);
        allocator.free(self.lone);
        allocator.free(self.lone_at);
        self.near.deinit(allocator);
        if (self.flat) |*fl| {
            allocator.free(fl.segments);
            fl.tree.deinit(allocator);
        }
        self.* = undefined;
    }

    /// The distance from `p` to the face's boundary when within `within` (at most the
    /// trees' reach), else infinity: `in_face.boundaryDistance`'s answer wherever that is
    /// within `within`.
    pub fn boundaryDistance(self: *const FaceEdges, body: *const Body, p: Vec3, within: f64) f64 {
        std.debug.assert(within <= self.reach);
        var nearest = std.math.inf(f64);
        for (self.lone) |v| nearest = @min(nearest, vec.distance(body.point(v), p));
        var search: Search = .{ .self = self, .body = body, .p = p };
        self.near.query(Box3.ofPoint(p), &search, Search.visit);
        nearest = @min(nearest, search.nearest);
        return if (nearest <= within) nearest else std.math.inf(f64);
    }

    /// Whether the face's boundary comes within `within` of `p`, however far past the trees' reach
    /// that is: `in_face.nearEdge`'s answer.
    pub fn comesWithin(self: *const FaceEdges, body: *const Body, p: Vec3, within: f64) bool {
        for (self.lone) |v| if (vec.distance(body.point(v), p) <= within) return true;
        var search: Search = .{ .self = self, .body = body, .p = p };
        self.near.query(Box3.ofPoint(p).inflated(within), &search, Search.visit);
        return search.nearest <= within;
    }

    /// `in_face.atEdge`'s answer, of trees built for the rays: `within` at most their reach.
    pub fn atEdge(self: *const FaceEdges, body: *const Body, p: Vec3, within: f64) bool {
        if (self.boundaryDistance(body, p, within) <= within) return true;
        var search: SideSearch = .{ .self = self, .body = body, .p = p, .within = within };
        self.near.query(Box3.ofPoint(p), &search, SideSearch.visit);
        return search.found;
    }

    const SideSearch = struct {
        self: *const FaceEdges,
        body: *const Body,
        p: Vec3,
        within: f64,
        found: bool = false,
        fn visit(s: *@This(), item: u32) bool {
            s.found = in_face.atSide(s.body, s.self.face, s.self.edges[item], s.p, s.within);
            return !s.found;
        }
    };

    /// The face's edges whose boxes (grown by the trees' reach) hold `p`, in `out`: those a
    /// point at `p` may lie within the reach of, read as the caller reads an edge.
    pub fn edgesAt(self: *const FaceEdges, allocator: std.mem.Allocator, p: Vec3, out: *std.ArrayList(types.EdgeIndex)) Error!void {
        out.clearRetainingCapacity();
        var collect: EdgesAt = .{ .allocator = allocator, .self = self, .out = out };
        self.near.query(Box3.ofPoint(p), &collect, EdgesAt.visit);
        if (collect.failed) return error.OutOfMemory;
    }

    const EdgesAt = struct {
        allocator: std.mem.Allocator,
        self: *const FaceEdges,
        out: *std.ArrayList(types.EdgeIndex),
        failed: bool = false,
        fn visit(c: *@This(), item: u32) bool {
            c.out.append(c.allocator, c.self.edges[item]) catch {
                c.failed = true;
                return false;
            };
            return true;
        }
    };

    /// `in_face.boundaryVerdict`'s answer, from the edges and lone vertices within the
    /// trees' reach, which must hold the farthest a point reaching `gap` is on an edge:
    /// the tolerance, `gap`, the largest vertex gap of the body and the decider's band (and,
    /// read through a boolean's merged vertices, the zone they lie within of the body's
    /// own). `read`: how the boundary is read (`in_face.Boundary`).
    pub fn boundaryVerdict(self: *const FaceEdges, decide: incidence.Decider, read: in_face.Boundary, body: *const Body, p: Vec3, gap: f64) canonical.Verdict {
        var on: canonical.Verdict = .apart;
        for (self.lone) |v| on = in_face.onEither(on, decide.onCurve(vec.distance(read.point(body, v), p), gap));
        var search: VerdictSearch = .{ .self = self, .decide = decide, .read = read, .body = body, .p = p, .gap = gap };
        self.near.query(Box3.ofPoint(p), &search, VerdictSearch.visit);
        return in_face.onEither(on, search.on);
    }

    const VerdictSearch = struct {
        self: *const FaceEdges,
        decide: incidence.Decider,
        read: in_face.Boundary,
        body: *const Body,
        p: Vec3,
        gap: f64,
        on: canonical.Verdict = .apart,
        fn visit(s: *@This(), item: u32) bool {
            s.on = in_face.onEither(s.on, s.read.onEdge(s.decide, s.body, s.self.edges[item], s.p, s.gap));
            return true;
        }
    };

    const Search = struct {
        self: *const FaceEdges,
        body: *const Body,
        p: Vec3,
        nearest: f64 = std.math.inf(f64),
        fn visit(s: *@This(), item: u32) bool {
            s.nearest = @min(s.nearest, in_face.boundaryEdgeDistance(s.body, s.self.edges[item], s.p));
            return true;
        }
    };

    /// Where `p` (on the face's surface, at `uv`) lies: `in_face.classify(.., 0)`'s answer,
    /// on the boundary only exactly on an edge, else by the crossing count over the images
    /// the ray from `uv` to +x may cross; a face not planar with lines and arcs by
    /// `in_face`'s own scan.
    pub fn classify(self: *const FaceEdges, body: *const Body, p: Vec3, uv: Vec2, diag: *Diagnostics) Error!in_face.Place {
        if (self.flat == null) return in_face.classify(body, self.face, p, uv, 0, diag);
        if (self.boundaryDistance(body, p, 0) == 0) return .boundary;
        return if (self.winds(uv).?) .inside else .outside;
    }

    /// `in_face.windsPlanar`'s answer: whether the face's loops hold `uv` by the one crossing
    /// count (`in_face.Crossings`, exact) over the images the ray from `uv` to +x may cross
    /// (each through `uv` among them); null for a face the trees do not count.
    pub fn winds(self: *const FaceEdges, uv: Vec2) ?bool {
        const fl = self.flat orelse return null;
        var ray: Ray = .{ .segments = fl.segments, .count = .{ .at = uv, .read_on = .exact } };
        var box = Box3.ofPoint(.{ uv[0], uv[1], 0 });
        box.grow(.{ EAST, uv[1], 0 });
        fl.tree.query(box, &ray, Ray.visit);
        return ray.count.holds();
    }

    /// The images the tree gives, into the crossing count; the query stops at one `uv`
    /// lies on (outside, as `in_face` has it).
    const Ray = struct {
        segments: []in_face.Piece,
        count: in_face.Crossings,
        fn visit(r: *@This(), item: u32) bool {
            r.count.add(r.segments[item]);
            return !r.count.on;
        }
    };

    /// The places of the coedges whose edges' boxes (grown by the reach) the segment
    /// `origin + t·dir`, `t` from `lo` to `hi`, meets, and of the loops' lone vertices, in
    /// `out` in the order of the face's loops: a lone vertex at `2·lone_at`, a coedge at
    /// `2·place + 1`.
    pub fn alongSegment(self: *const FaceEdges, allocator: std.mem.Allocator, origin: Vec3, dir: Vec3, lo: f64, hi: f64, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        for (self.lone_at) |at| try out.append(allocator, 2 * at);
        var collect: Collect = .{ .allocator = allocator, .out = out, .shift = true };
        self.near.querySegment(origin, dir, lo, hi, 0, &collect, Collect.visit);
        if (collect.failed) return error.OutOfMemory;
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
    }

    const Collect = struct {
        allocator: std.mem.Allocator,
        out: *std.ArrayList(u32),
        shift: bool = false,
        failed: bool = false,
        fn visit(c: *@This(), item: u32) bool {
            c.out.append(c.allocator, if (c.shift) 2 * item + 1 else item) catch {
                c.failed = true;
                return false;
            };
            return true;
        }
    };
};

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
