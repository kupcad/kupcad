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
//! each such face): which edges' lines and chords hold the point between them, and which
//! edges' slivers, each a region three slabs bound (`Regions`), found in a tree of their
//! boxes; a ray at a plate of 64 holes walked its whole top for every meeting, 15.6 times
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
    /// Each place's coedge before it in its loop (its loop's last for its first).
    before: []u32,
    /// Each edge's box grown by `reach`, the farthest a distance query may ask.
    near: Bvh,
    reach: f64,
    /// A planar face whose edges are lines and circles' arcs (as `in_face.windsPlanar`
    /// counts it): its plane's frame, and each coedge's image in it, in a tree by their
    /// boxes in the plane.
    flat: ?Flat,
    /// The regions of the meeting's boundary rules (`Regions`), for a planar face when
    /// built for the rays (`buildForRays`).
    regions: ?Regions,

    const Flat = struct {
        frame: geometry.Frame,
        /// Each coedge's image in the plane, the coedge's way (`in_face.Piece`).
        segments: []in_face.Piece,
        tree: Bvh,
    };

    /// Face `f` of `body`'s edges in trees, distances asked within `reach` at most.
    pub fn build(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, reach: f64, diag: *Diagnostics) Error!FaceEdges {
        return buildOf(allocator, body, f, reach, false, diag);
    }

    /// `build`, and the regions of a ray's meeting's boundary rules for a planar face.
    pub fn buildForRays(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, reach: f64, diag: *Diagnostics) Error!FaceEdges {
        return buildOf(allocator, body, f, reach, true, diag);
    }

    fn buildOf(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, reach: f64, rays: bool, diag: *Diagnostics) Error!FaceEdges {
        var coedges: std.ArrayList(types.CoedgeIndex) = .empty;
        defer coedges.deinit(allocator);
        var edges: std.ArrayList(types.EdgeIndex) = .empty;
        defer edges.deinit(allocator);
        var lone: std.ArrayList(types.VertexIndex) = .empty;
        defer lone.deinit(allocator);
        var lone_at: std.ArrayList(u32) = .empty;
        defer lone_at.deinit(allocator);
        var before: std.ArrayList(u32) = .empty;
        defer before.deinit(allocator);
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        var segments: std.ArrayList(in_face.Piece) = .empty;
        defer segments.deinit(allocator);
        var flat_boxes: std.ArrayList(Box3) = .empty;
        defer flat_boxes.deinit(allocator);
        const face = body.face(f);
        var planar = face.surface.kind == .plane;
        const frame = if (planar) body.geometry.planes.items[face.surface.index].frame else undefined;
        const up = if (planar) frame.turn() else undefined;
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            const first: u32 = @intCast(coedges.items.len);
            if (body.loop(l).vertex != .none) {
                try lone.append(allocator, body.loop(l).vertex);
                try lone_at.append(allocator, first);
            }
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                const e = body.coedge(c).edge;
                try before.append(allocator, if (coedges.items.len == first) first else @intCast(coedges.items.len - 1));
                try coedges.append(allocator, c);
                try edges.append(allocator, e);
                try boxes.append(allocator, bbox.edgeBounds(body, e).inflated(reach));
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
            // The loop's first coedge is after its last
            if (coedges.items.len > first) before.items[first] = @intCast(coedges.items.len - 1);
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
        var regions: ?Regions = if (rays and face.surface.kind == .plane) try Regions.build(allocator, body, f, coedges.items, before.items) else null;
        errdefer if (regions) |*r| r.deinit(allocator);
        const owned_coedges = try coedges.toOwnedSlice(allocator);
        errdefer allocator.free(owned_coedges);
        const owned_edges = try edges.toOwnedSlice(allocator);
        errdefer allocator.free(owned_edges);
        const owned_lone = try lone.toOwnedSlice(allocator);
        errdefer allocator.free(owned_lone);
        const owned_lone_at = try lone_at.toOwnedSlice(allocator);
        errdefer allocator.free(owned_lone_at);
        return .{ .face = f, .coedges = owned_coedges, .edges = owned_edges, .lone = owned_lone, .lone_at = owned_lone_at, .before = try before.toOwnedSlice(allocator), .near = near, .reach = reach, .flat = flat, .regions = regions };
    }

    pub fn deinit(self: *FaceEdges, allocator: std.mem.Allocator) void {
        allocator.free(self.coedges);
        allocator.free(self.edges);
        allocator.free(self.lone);
        allocator.free(self.lone_at);
        allocator.free(self.before);
        self.near.deinit(allocator);
        if (self.flat) |*fl| {
            allocator.free(fl.segments);
            fl.tree.deinit(allocator);
        }
        if (self.regions) |*r| r.deinit(allocator);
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

    /// Whether `p`, a point of the planar face's plane, lies between an edge's line and
    /// chord (`in_face.betweenLineAndChord`), asked of the edges whose regions hold it and
    /// those no region bounds.
    pub fn betweenLineAndChord(self: *const FaceEdges, allocator: std.mem.Allocator, body: *const Body, p: Vec3, scratch: *std.ArrayList(u32)) Error!bool {
        const r = &self.regions.?;
        try r.holding(allocator, body, self.face, p, scratch);
        const normal = body.geometry.planes.items[body.face(self.face).surface.index].frame.z;
        for (scratch.items) |item| {
            const region = r.items[item];
            if (region.kind != .chord) continue;
            if (in_face.chordHolds(body, normal, self.edges[region.at], p)) return true;
        }
        for (r.chord_always) |at| if (in_face.chordHolds(body, normal, self.edges[at], p)) return true;
        return false;
    }

    /// Whether `p`, a point the face's loops put `place`, lies in an edge's sliver
    /// (`in_face.inSliver`): the coedges whose regions hold it, and those no region
    /// bounds, asked; any other's sliver holds it not, and a corner both of whose coedges
    /// hold it has its region.
    pub fn inSliver(self: *const FaceEdges, allocator: std.mem.Allocator, body: *const Body, p: Vec3, place: in_face.Place, scratch: *std.ArrayList(u32)) Error!bool {
        const r = &self.regions.?;
        try r.holding(allocator, body, self.face, p, scratch);
        // The places asked, each once in order
        var places: std.ArrayList(u32) = .empty;
        defer places.deinit(allocator);
        for (scratch.items) |item| {
            const region = r.items[item];
            switch (region.kind) {
                .chord => {},
                .abreast => try places.append(allocator, region.at),
                .corner => try places.appendSlice(allocator, &.{ self.before[region.at], region.at }),
            }
        }
        try places.appendSlice(allocator, r.always);
        std.mem.sort(u32, places.items, {}, std.sort.asc(u32));
        var kept: usize = 0;
        for (places.items) |at| {
            if (kept > 0 and places.items[kept - 1] == at) continue;
            places.items[kept] = at;
            kept += 1;
        }
        places.shrinkRetainingCapacity(kept);
        var held: std.ArrayList(in_face.Held) = .empty;
        defer held.deinit(allocator);
        for (places.items) |at| {
            const h = in_face.sliverOf(body, self.face, self.coedges[at], p, place);
            if (h == .abreast) return true;
            try held.append(allocator, h);
        }
        // A corner: the coedge before past its end, this one past its start
        for (places.items, held.items) |at, h| {
            if (h != .past_start) continue;
            const i = std.sort.binarySearch(u32, places.items, self.before[at], orderU32) orelse continue;
            if (held.items[i] == .past_end) return true;
        }
        return false;
    }
};

/// The regions of a planar face's boundary rules for a ray's meeting `p` (`in_face.meeting`):
/// where `betweenLineAndChord` may hold `p` for an edge (`chord`), and where an edge's sliver
/// may (`inSliver`: abreast of a straight edge, `abreast`; past the end of one coedge and
/// the start of the next, `corner`). Each is where three slabs meet, `|nᵢ·x − cᵢ| ≤ wᵢ`, the
/// rule's own measures bounded: the face's plane, which holds `p` to its height and the
/// rounding (`queryWidth`); for a chord, the edge's line across, within its chord's
/// farthest from it, and along, between its ends; for a sliver, the other face's plane,
/// within the largest lift the edge's points stand at over it (the lift is linear along a
/// straight edge between planes, so its ends bound it; past an end, the end's), and along
/// a straight edge, between its ends, or the next coedge's other face's plane at a corner.
/// The region's box, about the slabs' meeting point, the inverse of their normals' matrix
/// times the widths (`slabBox`), is doubled and grown by its rounding; the query's own
/// width (the height of `p` and its rounding), times the largest row sum of such an
/// inverse, grows the query's box. A coedge no region bounds (its other face not planar,
/// a curved edge abreast, or slabs whose normals do not span) is asked every time
/// (`always`, `chord_always`); one whose sliver is always empty (no other face, or the
/// face itself) is in none.
const Regions = struct {
    items: []Region,
    tree: Bvh,
    /// The coedges no region bounds: of `inSliver`, of `betweenLineAndChord`.
    always: []u32,
    chord_always: []u32,
    /// The largest row sum of a region's inverse matrix: what the query's width grows its
    /// box by, times the width.
    spread: f64,
    /// The size (`canonical.magnitude`) of the face's and its neighbours' planes' origins and its
    /// edges' points: the rounding of a query's measures is taken at it and the point's.
    scale: f64,

    const Kind = enum { chord, abreast, corner };
    const Region = struct { kind: Kind, at: u32 };

    fn deinit(self: *Regions, allocator: std.mem.Allocator) void {
        allocator.free(self.items);
        self.tree.deinit(allocator);
        allocator.free(self.always);
        allocator.free(self.chord_always);
    }

    fn build(allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, coedges: []const types.CoedgeIndex, before: []const u32) Error!Regions {
        const plane_f = body.geometry.planes.items[body.face(f).surface.index];
        const n_f = plane_f.frame.z;
        const c_f = vec.dot(n_f, plane_f.frame.origin);
        var items: std.ArrayList(Region) = .empty;
        defer items.deinit(allocator);
        var boxes: std.ArrayList(Box3) = .empty;
        defer boxes.deinit(allocator);
        var always: std.ArrayList(u32) = .empty;
        defer always.deinit(allocator);
        var chord_always: std.ArrayList(u32) = .empty;
        defer chord_always.deinit(allocator);
        var spread: f64 = 0;
        var scale = canonical.magnitude(&.{plane_f.frame.origin});
        // Each coedge's sliver: none, its other face's plane, or unbounded
        const Side = union(enum) { none, plane: struct { n: Vec3, c: f64 }, unbounded };
        const sides = try allocator.alloc(Side, coedges.len);
        defer allocator.free(sides);
        for (coedges, sides) |c, *side| {
            const coedge = body.coedge(c);
            side.* = .none;
            if (coedge.partner == .none) continue;
            const g = body.loop(body.coedge(coedge.partner).loop).face;
            if (g == f) continue;
            if (body.face(g).surface.kind != .plane) {
                side.* = .unbounded;
                continue;
            }
            const plane_g = body.geometry.planes.items[body.face(g).surface.index];
            scale = @max(scale, canonical.magnitude(&.{plane_g.frame.origin}));
            side.* = .{ .plane = .{ .n = plane_g.frame.z, .c = vec.dot(plane_g.frame.z, plane_g.frame.origin) } };
        }
        for (coedges, 0..) |c, i| {
            const at: u32 = @intCast(i);
            const coedge = body.coedge(c);
            const edge = body.edge(coedge.edge);
            const curve = body.geometry.curve(edge.curve);
            const ends = [2]Vec3{ curve.eval(edge.t0), curve.eval(edge.t1) };
            scale = @max(scale, canonical.magnitude(&ends));
            scale = @max(scale, canonical.magnitude(&.{ body.point(edge.start), body.point(edge.end) }));
            // The chord's: a straight edge's line across, within its chord, and along
            if (curve == .line and !edge.flags.degenerate) chord: {
                const line_a = ends[0];
                const along = vec.sub(ends[1], line_a);
                const length = vec.length(along);
                if (!(length > 0)) break :chord;
                const across = vec.cross(n_f, along);
                const across_length = vec.length(across);
                // An edge along the normal is between its line and chord abreast of it
                if (!(across_length > 0)) {
                    try chord_always.append(allocator, at);
                    break :chord;
                }
                const u_across = vec.scale(across, 1 / across_length);
                const u_along = vec.scale(along, 1 / length);
                const off_a = vec.sub(body.point(edge.start), line_a);
                const off_b = vec.sub(body.point(edge.end), ends[1]);
                const off = @max(@abs(vec.dot(off_a, u_across)), @abs(vec.dot(off_b, u_across)));
                const from = vec.dot(u_along, line_a);
                if (!try addRegion(allocator, &items, &boxes, &spread, .{ .kind = .chord, .at = at }, .{ n_f, u_across, u_along }, .{ c_f, vec.dot(u_across, line_a), from + length / 2 }, .{ 0, off, length / 2 }, canonical.magnitude(&.{ line_a, ends[1], body.point(edge.start), body.point(edge.end) }))) try chord_always.append(allocator, at);
            }
            const side = switch (sides[i]) {
                .none => continue,
                .unbounded => {
                    try always.append(allocator, at);
                    continue;
                },
                .plane => |plane| plane,
            };
            const g = body.loop(body.coedge(coedge.partner).loop).face;
            const lifts = [2]f64{ @abs(in_face.liftOver(body, f, g, ends[0])), @abs(in_face.liftOver(body, f, g, ends[1])) };
            // Abreast of a straight edge: along it between its ends; of a curved one,
            // unbounded here
            if (curve == .line and !edge.flags.degenerate) {
                const line = curve.line;
                const d_length = vec.length(line.d);
                if (d_length > 0) {
                    const u = vec.scale(line.d, 1 / d_length);
                    const mid = vec.dot(u, line.o) + (edge.t0 + edge.t1) / 2 * d_length;
                    if (!try addRegion(allocator, &items, &boxes, &spread, .{ .kind = .abreast, .at = at }, .{ n_f, side.n, u }, .{ c_f, side.c, mid }, .{ 0, @max(lifts[0], lifts[1]), (edge.t1 - edge.t0) / 2 * d_length }, canonical.magnitude(&.{ ends[0], ends[1], line.o }))) try always.append(allocator, at);
                } else try always.append(allocator, at);
            } else if (!edge.flags.degenerate) try always.append(allocator, at);
            // The corner with the coedge before: past its end, past this one's start
            const prev = before[i];
            if (prev == at) continue;
            const prev_side = switch (sides[prev]) {
                .plane => |plane| plane,
                .none, .unbounded => continue,
            };
            const prev_coedge = body.coedge(coedges[prev]);
            const prev_edge = body.edge(prev_coedge.edge);
            const prev_curve = body.geometry.curve(prev_edge.curve);
            const prev_g = body.loop(body.coedge(prev_coedge.partner).loop).face;
            // A degenerate edge is held past one end alone, at `t0`
            const prev_point = if (prev_edge.flags.degenerate or !prev_coedge.same_sense) prev_curve.eval(prev_edge.t0) else prev_curve.eval(prev_edge.t1);
            const this_point = if (edge.flags.degenerate or coedge.same_sense) ends[0] else ends[1];
            const lift_prev = @abs(in_face.liftOver(body, f, prev_g, prev_point));
            const lift_this = @abs(in_face.liftOver(body, f, g, this_point));
            if (!try addRegion(allocator, &items, &boxes, &spread, .{ .kind = .corner, .at = at }, .{ n_f, prev_side.n, side.n }, .{ c_f, prev_side.c, side.c }, .{ 0, lift_prev, lift_this }, canonical.magnitude(&.{ prev_point, this_point }))) {
                try always.append(allocator, at);
                try always.append(allocator, prev);
            }
        }
        var tree = try Bvh.build(allocator, boxes.items);
        errdefer tree.deinit(allocator);
        const owned_items = try items.toOwnedSlice(allocator);
        errdefer allocator.free(owned_items);
        const owned_always = try always.toOwnedSlice(allocator);
        errdefer allocator.free(owned_always);
        return .{ .items = owned_items, .tree = tree, .always = owned_always, .chord_always = try chord_always.toOwnedSlice(allocator), .spread = spread, .scale = scale };
    }

    /// The regions whose boxes hold `p`, grown by its width (`queryWidth`), in `out`.
    fn holding(self: *const Regions, allocator: std.mem.Allocator, body: *const Body, f: types.FaceIndex, p: Vec3, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        const grow = 2 * self.spread * self.queryWidth(body, f, p);
        var collect: FaceEdges.Collect = .{ .allocator = allocator, .out = out };
        self.tree.query(Box3.ofPoint(p).inflated(grow), &collect, FaceEdges.Collect.visit);
        if (collect.failed) return error.OutOfMemory;
    }

    /// What a query's own measures add to a region's widths: `p`'s height over the face's
    /// plane and the rounding of the rules' measures at `p` (D27's, at the size of the
    /// point and the planes' origins and the edges' points, four times over for the
    /// differences and products each takes).
    fn queryWidth(self: *const Regions, body: *const Body, f: types.FaceIndex, p: Vec3) f64 {
        const plane = body.geometry.planes.items[body.face(f).surface.index];
        return @abs(plane.height(p)) + canonical.roundingAt(4 * @max(self.scale, canonical.magnitude(&.{p})));
    }
};

/// The region where three slabs meet, `|nᵢ·x − cᵢ| ≤ wᵢ` (normals `rows`, ids `centres`,
/// widths `widths`), added to `items` with its box (`slabBox`): false, nothing added, when
/// their normals do not span (no box bounds it).
fn addRegion(allocator: std.mem.Allocator, items: *std.ArrayList(Regions.Region), boxes: *std.ArrayList(Box3), spread: *f64, region: Regions.Region, rows: [3]Vec3, centres: [3]f64, widths: [3]f64, scale: f64) Error!bool {
    const slab = slabBox(rows, centres, widths, scale) orelse return false;
    try items.append(allocator, region);
    try boxes.append(allocator, slab.box);
    spread.* = @max(spread.*, slab.spread);
    return true;
}

/// The box of the region where three slabs meet, `|rowsᵢ·x − centresᵢ| ≤ widthsᵢ`: about
/// their planes' meeting point `X = M⁻¹c`, each coordinate `Σⱼ |M⁻¹ᵢⱼ| wⱼ` out (every point
/// of the region is `X + M⁻¹δ` with `|δⱼ| ≤ wⱼ`), twice that and grown by the rounding of
/// the inverse and of `X` (D27's, at the size of `X`, the box and `scale`, times the
/// matrix's condition), and `spread`, the largest row sum of `|M⁻¹|` (what a width the
/// query adds to every slab grows the box by). Null when the normals do not span, or the
/// numbers are not finite.
fn slabBox(rows: [3]Vec3, centres: [3]f64, widths: [3]f64, scale: f64) ?struct { box: Box3, spread: f64 } {
    const cofactors = [3]Vec3{ vec.cross(rows[1], rows[2]), vec.cross(rows[2], rows[0]), vec.cross(rows[0], rows[1]) };
    const det = vec.dot(rows[0], cofactors[0]);
    if (!(@abs(det) > 0) or !std.math.isFinite(det)) return null;
    // M⁻¹'s column j is cofactor j over the determinant
    var point = vec.ZERO3;
    var extent = vec.ZERO3;
    var row_sums = vec.ZERO3;
    for (0..3) |j| {
        const column = vec.scale(cofactors[j], 1 / det);
        point = vec.addScaled(point, column, centres[j]);
        for (0..3) |i| {
            extent[i] += @abs(column[i]) * widths[j];
            row_sums[i] += @abs(column[i]);
        }
    }
    const spread = @max(@max(row_sums[0], row_sums[1]), row_sums[2]);
    var norm: f64 = 0;
    for (rows) |r| norm = @max(norm, @abs(r[0]) + @abs(r[1]) + @abs(r[2]));
    const size = @max(@max(scale, canonical.magnitude(&.{point})), @max(@max(extent[0], extent[1]), extent[2]));
    const rounding = canonical.roundingAt(4 * norm * spread * size);
    var box = Box3.ofPoint(point);
    for (0..3) |i| {
        box.min[i] -= 2 * extent[i] + rounding;
        box.max[i] += 2 * extent[i] + rounding;
    }
    for (0..3) |i| if (!std.math.isFinite(box.min[i]) or !std.math.isFinite(box.max[i])) return null;
    if (!std.math.isFinite(spread)) return null;
    return .{ .box = box, .spread = spread };
}

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
