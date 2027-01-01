//! A hull's triangles merged into its faces (`merge`): which triangles are one face, and in
//! which of their planes it lies, all decided here.
//!
//! Neighbouring faces are one where a plane of one of their triangles holds the corners of both
//! within the zone. That is not transitive, so not every such pair can be joined, and which are
//! must not hang on the order the triangles come in, which a turn or a mirror changes. So the
//! pair that lies best in one plane is joined first, wherever it is (Qhull merges its coplanar
//! facets so, the nearest first; Barber, Dobkin and Huhdanpaa 1996), and a pair with a face too
//! narrow to stand alone before any other. In the order they were made, two facets of a cone
//! beside its base were one before the base's own triangles, all in one plane exactly, were.
//!
//! Two pairs are never joined though a plane holds both:
//!
//! * Faces that face opposite ways: the one would lie on the other within the joined face.
//! * Faces that would lie on a third, folded back over them (`Merging.liesOn`). A corner within the
//!   zone of two planes is on both faces, and where three corners off one line are, so is all
//!   between them: the solid there is no thicker than the tolerance to the overlap rules, and they
//!   refuse it (`overlap.foldsBack`), though given as triangles it is a sound solid. Two facets of
//!   a cone of 500 about its rim, radius 10 and 0.05 high, lay within the zone of one plane, their
//!   three corners on the base 79 zones off one line: hulls of shallow cones and lenses, thousands of
//!   zones thick, were refused `below_feature_size` (find oa). OCCT's `ShapeUpgrade_UnifySameDomain`
//!   leaves such faces to the caller.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const incidence = @import("../geometry/incidence.zig");
const check = @import("../topology/check.zig");
const Bvh = @import("../spatial/bvh.zig").Bvh;
const work = @import("../work.zig");
const Quickhull = @import("hull.zig").Quickhull;
const Vec3 = vec.Vec3;
const Error = error{OutOfMemory};

/// From how many triangles on a face keeps a list of its corners: a smaller one's are read from
/// its triangles.
pub const LISTED: usize = 8;
/// The most of its triangles' planes a face keeps that hold it, the nearest: the plane that holds
/// it and the next face may be another than the one nearest it alone.
pub const PLANES: usize = 4;

/// The triangles of `qh`, its hull found, merged into its faces: each triangle's `plane` set to
/// the triangle whose plane its face lies in, and `kept_apart` on that one where the face was
/// kept from a neighbour within the zone of it.
///
/// A pair of faces whose plane is the zone from a corner to rounding, and that no other
/// joining settled, is remembered (`Quickhull.shaped_at_band`): whether the two are one hangs on
/// the rounding there (D27).
pub fn merge(qh: *Quickhull) Error!void {
    var merging: Merging = .{ .qh = qh, .allocator = qh.allocator };
    defer merging.deinit();
    try merging.run();
}

/// A plane a face may lie in, one of its triangles', and how far its farthest corner is off it.
pub const Held = struct { triangle: u32, off: f64 };

/// The planes that hold a face or two together, the nearest first, at most `PLANES` of them.
pub const Planes = struct {
    items: [PLANES]Held = undefined,
    count: usize = 0,

    pub fn slice(self: *const Planes) []const Held {
        return self.items[0..self.count];
    }

    /// `held` in its place, after those as near; the farthest let go where there are too many.
    pub fn add(self: *Planes, held: Held) void {
        var i = self.count;
        if (i == PLANES) {
            i -= 1;
            if (held.off >= self.items[i].off) return;
        } else self.count += 1;
        while (i > 0 and held.off < self.items[i - 1].off) : (i -= 1) self.items[i] = self.items[i - 1];
        self.items[i] = held;
    }
};

/// A face as it grows, by the triangle that names it (`Face.plane` until the end).
const Part = struct {
    triangles: usize = 1,
    planes: Planes = .{},
    /// Its corners, from `LISTED` triangles on.
    corners: std.AutoArrayHashMapUnmanaged(u32, void) = .empty,
    area: f64 = 0,
    perimeter: f64 = 0,
};

/// What two faces are as one (`Merging.joined`): the planes that hold both.
const Joint = struct {
    planes: Planes = .{},
    /// Whether the smaller brought one of them.
    from_smaller: bool = false,
    /// A plane the zone from their farthest corner to rounding.
    at_band: ?canonical.Comparison = null,
};

/// Two neighbours that one plane holds, waiting to be joined.
pub const Pair = struct {
    narrow: bool,
    /// How far their farthest corner is off that plane, 0 to rounding.
    off: f64,
    parts: [2]u32,
    /// How many triangles each had when measured.
    triangles: [2]usize,

    /// The order pairs are joined in: with a face too narrow to stand alone first, then the
    /// nearest to one plane, then as they were made.
    pub fn before(_: void, x: Pair, y: Pair) std.math.Order {
        if (x.narrow != y.narrow) return if (x.narrow) .lt else .gt;
        if (x.off != y.off) return std.math.order(x.off, y.off);
        if (x.parts[0] != y.parts[0]) return std.math.order(x.parts[0], y.parts[0]);
        return std.math.order(x.parts[1], y.parts[1]);
    }
};

/// The faces as they are joined. What it keeps of each is for `hull_faces_test.zig` to ask anew.
pub const Merging = struct {
    qh: *Quickhull,
    allocator: std.mem.Allocator,
    /// By triangle.
    parts: []Part = &.{},
    /// By triangle, the last asking that met the face it names (`firstMet`).
    met: []usize = &.{},
    asking: usize = 0,
    waiting: std.PriorityQueue(Pair, void, Pair.before) = .empty,
    /// The pairs at the zone to rounding, and those kept apart.
    at_band: std.ArrayList([2]u32) = .empty,
    apart: std.ArrayList([2]u32) = .empty,
    /// The hull's edges, a half-edge each, and a tree over their boxes, made when first asked
    /// (`fromBoundary`).
    edges: std.ArrayList(u32) = .empty,
    tree: ?Bvh = null,
    // Scratch
    neighbours: std.ArrayList(u32) = .empty,
    others: std.ArrayList(u32) = .empty,
    shared: std.ArrayList(Vec3) = .empty,

    pub fn deinit(self: *Merging) void {
        for (self.parts) |*p| p.corners.deinit(self.allocator);
        self.allocator.free(self.parts);
        self.allocator.free(self.met);
        self.waiting.deinit(self.allocator);
        self.at_band.deinit(self.allocator);
        self.apart.deinit(self.allocator);
        self.edges.deinit(self.allocator);
        if (self.tree) |*tree| tree.deinit(self.allocator);
        self.neighbours.deinit(self.allocator);
        self.others.deinit(self.allocator);
        self.shared.deinit(self.allocator);
    }

    pub fn run(self: *Merging) Error!void {
        const faces = self.qh.faces.items;
        self.parts = try self.allocator.alloc(Part, faces.len);
        @memset(self.parts, .{});
        self.met = try self.allocator.alloc(usize, faces.len);
        @memset(self.met, 0);
        for (faces, self.parts, 0..) |f, *part, i| {
            if (f.disabled) continue;
            const a, const b, const c = self.pointsOf(@intCast(i));
            part.area = vec.length(vec.cross(vec.sub(b, a), vec.sub(c, a))) / 2;
            part.perimeter = vec.distance(a, b) + vec.distance(b, c) + vec.distance(c, a);
            part.planes.add(.{ .triangle = @intCast(i), .off = 0 });
        }
        for (self.qh.half_edges.items) |edge| {
            if (faces[edge.face].disabled) continue;
            const across = self.qh.half_edges.items[edge.opposite].face;
            if (across > edge.face) try self.offer(edge.face, across);
        }
        while (self.waiting.pop()) |pair| {
            work.add(.merge_steps, 1);
            const a, const b = pair.parts;
            if (!self.stands(pair.parts)) continue;
            // One has grown since: the pair is no nearer one plane than it was, but for a plane
            // the growth brought, and then it was offered again (`join`)
            if (self.parts[a].triangles != pair.triangles[0] or self.parts[b].triangles != pair.triangles[1]) {
                try self.offer(a, b);
                continue;
            }
            const joint = self.joined(a, b);
            // Kept apart for good: a face only grows, and with it what lies on it
            if (try self.liesOn(a, b, joint.planes.items[0].triangle)) try self.apart.append(self.allocator, pair.parts) else try self.join(a, b, &joint);
        }
        for (self.at_band.items) |parts| {
            if (!self.stands(parts)) continue;
            const joint = self.joined(parts[0], parts[1]);
            if (joint.planes.count > 0) continue;
            const cmp = joint.at_band orelse continue;
            if (try self.liesOn(parts[0], parts[1], self.planeOf(parts[0]))) continue;
            self.qh.noteBand(cmp);
        }
        for (self.apart.items) |parts| {
            if (!self.stands(parts)) continue;
            for (parts) |part| faces[self.planeOf(part)].kept_apart = true;
        }
        for (faces) |*f| {
            if (!f.disabled) f.plane = self.planeOf(f.plane);
        }
    }

    /// Whether both of `parts` are faces still, neither joined to another.
    fn stands(self: *const Merging, parts: [2]u32) bool {
        return self.faceOf(parts[0]) == parts[0] and self.faceOf(parts[1]) == parts[1];
    }

    fn faceOf(self: *const Merging, triangle: u32) u32 {
        return self.qh.faces.items[triangle].plane;
    }

    /// The face across half-edge `edge`.
    fn faceAcross(self: *const Merging, edge: u32) u32 {
        return self.faceOf(self.qh.half_edges.items[self.qh.half_edges.items[edge].opposite].face);
    }

    /// The triangle whose plane is the nearest that holds face `part`.
    fn planeOf(self: *const Merging, part: u32) u32 {
        return self.parts[part].planes.items[0].triangle;
    }

    fn normalOf(self: *const Merging, triangle: u32) Vec3 {
        return self.qh.faces.items[triangle].through.normal;
    }

    fn pointsOf(self: *const Merging, triangle: u32) [3]Vec3 {
        const c = self.qh.cornersOf(triangle);
        return .{ self.qh.points[c[0]], self.qh.points[c[1]], self.qh.points[c[2]] };
    }

    /// The triangles of a face, round their cycle.
    const Triangles = struct {
        qh: *const Quickhull,
        first: u32,
        at: ?u32,

        fn next(self: *Triangles) ?u32 {
            const t = self.at orelse return null;
            const after = self.qh.faces.items[t].next_in_plane;
            self.at = if (after == self.first) null else after;
            return t;
        }
    };

    fn trianglesOf(self: *const Merging, part: u32) Triangles {
        return .{ .qh = self.qh, .first = part, .at = part };
    }

    /// A triangle's half-edges in order, the first from its first corner.
    fn edgesOf(self: *const Merging, triangle: u32) [3]u32 {
        const e = self.qh.faces.items[triangle].first;
        const f = self.qh.half_edges.items[e].next;
        return .{ e, f, self.qh.half_edges.items[f].next };
    }

    /// Whether face `part` is met for the first time in this `asking`.
    fn firstMet(self: *Merging, part: u32) bool {
        if (self.met[part] == self.asking) return false;
        self.met[part] = self.asking;
        return true;
    }

    /// Faces `a` and `b`, the one of fewer triangles first, of as many the one made later.
    fn bySize(self: *const Merging, a: u32, b: u32) [2]u32 {
        const x = self.parts[a].triangles;
        const y = self.parts[b].triangles;
        return if (x < y or (x == y and a > b)) .{ a, b } else .{ b, a };
    }

    /// How far the farthest corner of face `part` is off triangle `into`'s plane; null past `most`,
    /// or where a triangle of it faces the other way: joined, that one would lie on the rest.
    fn offPlane(self: *const Merging, part: u32, into: u32, most: f64) ?f64 {
        const plane = self.qh.faces.items[into].through;
        const listed = self.parts[part].triangles >= LISTED;
        var off: f64 = 0;
        if (listed) for (self.parts[part].corners.keys()) |v| {
            work.add(.merge_steps, 1);
            off = @max(off, @abs(plane.height(self.qh.points[v])));
            if (off > most) return null;
        };
        var triangles = self.trianglesOf(part);
        while (triangles.next()) |t| {
            work.add(.merge_steps, 1);
            if (vec.dot(self.normalOf(t), plane.normal) <= 0) return null;
            if (listed) continue;
            for (self.pointsOf(t)) |p| off = @max(off, @abs(plane.height(p)));
            if (off > most) return null;
        }
        return off;
    }

    /// The planes of faces `a` and `b` that hold both within the zone.
    fn joined(self: *const Merging, a: u32, b: u32) Joint {
        const smaller, const larger = self.bySize(a, b);
        const limit = self.qh.epsilon;
        const band = self.qh.band;
        var joint: Joint = .{};
        for ([_][2]u32{ .{ larger, smaller }, .{ smaller, larger } }) |pair| {
            const of, const other = pair;
            // On a plane of the larger to rounding: the smaller's are no nearer, and a flat of many
            // triangles is not measured again for each it takes
            if (joint.planes.count > 0 and joint.planes.items[0].off <= band) break;
            for (self.parts[of].planes.slice()) |held| {
                const off = @max(held.off, self.offPlane(other, held.triangle, limit + band) orelse continue);
                if (off >= limit - band) {
                    joint.at_band = .{ .measured = off, .limit = limit, .band = band };
                    continue;
                }
                joint.planes.add(.{ .triangle = held.triangle, .off = off });
                if (of == smaller) joint.from_smaller = true;
            }
        }
        return joint;
    }

    /// Whether face `part` is a strip the checker would refuse for a sliver, so that it must be
    /// part of another.
    fn isNarrow(self: *const Merging, part: u32) bool {
        const p = &self.parts[part];
        return check.stripWidth(p.area, p.perimeter) <= self.qh.epsilon;
    }

    /// Neighbours `a` and `b` set to wait to be joined where a plane holds both.
    fn offer(self: *Merging, a: u32, b: u32) Error!void {
        const joint = self.joined(a, b);
        const parts: [2]u32 = .{ @min(a, b), @max(a, b) };
        if (joint.planes.count > 0) {
            const off = joint.planes.items[0].off;
            try self.waiting.push(self.allocator, .{
                .narrow = self.isNarrow(a) or self.isNarrow(b),
                .off = if (off <= self.qh.band) 0 else off,
                .parts = parts,
                .triangles = .{ self.parts[parts[0]].triangles, self.parts[parts[1]].triangles },
            });
        } else if (joint.at_band != null) try self.at_band.append(self.allocator, parts);
    }

    /// Faces `a` and `b` made one, in the planes of `joint`: the smaller part of the larger, and
    /// what may lie in one plane with the two now offered.
    fn join(self: *Merging, a: u32, b: u32, joint: *const Joint) Error!void {
        const smaller, const larger = self.bySize(a, b);
        self.neighbours.clearRetainingCapacity();
        self.asking += 1;
        self.met[smaller] = self.asking;
        self.met[larger] = self.asking;
        // How long their common boundary is
        var common: f64 = 0;
        for ([_]u32{ smaller, larger }) |part| {
            // The larger's own neighbours were asked of its planes already
            if (part == larger and !joint.from_smaller) break;
            var triangles = self.trianglesOf(part);
            while (triangles.next()) |t| {
                work.add(.merge_steps, 1);
                const p = self.pointsOf(t);
                for (self.edgesOf(t), 0..) |edge, k| {
                    const across = self.faceAcross(edge);
                    if (part == smaller and across == larger) common += vec.distance(p[k], p[(k + 1) % 3]);
                    if (self.firstMet(across)) try self.neighbours.append(self.allocator, across);
                }
            }
        }
        const from = &self.parts[smaller];
        const into = &self.parts[larger];
        if (from.triangles + into.triangles >= LISTED) {
            if (into.triangles < LISTED) try self.list(larger, into);
            try self.list(smaller, into);
            from.corners.deinit(self.allocator);
            from.corners = .empty;
        }
        into.triangles += from.triangles;
        into.area += from.area;
        into.perimeter += from.perimeter - 2 * common;
        into.planes = joint.planes;
        self.qh.join(smaller, larger);
        for (self.neighbours.items) |other| try self.offer(other, larger);
    }

    /// The corners of face `part` listed in `into`.
    fn list(self: *const Merging, part: u32, into: *Part) Error!void {
        var triangles = self.trianglesOf(part);
        while (triangles.next()) |t| for (self.qh.cornersOf(t)) |v| try into.corners.put(self.allocator, v, {});
    }

    /// Whether point `v` is a corner of face `part`.
    fn isCorner(self: *const Merging, part: u32, v: u32) bool {
        if (self.parts[part].triangles >= LISTED) return self.parts[part].corners.contains(v);
        var triangles = self.trianglesOf(part);
        while (triangles.next()) |t| {
            if (std.mem.indexOfScalar(u32, &self.qh.cornersOf(t), v) != null) return true;
        }
        return false;
    }

    /// `out` set to the corners of face `part`, each once.
    fn cornersInto(self: *const Merging, part: u32, out: *std.ArrayList(u32)) Error!void {
        out.clearRetainingCapacity();
        if (self.parts[part].triangles >= LISTED) return out.appendSlice(self.allocator, self.parts[part].corners.keys());
        var triangles = self.trianglesOf(part);
        while (triangles.next()) |t| for (self.qh.cornersOf(t)) |v| {
            if (std.mem.indexOfScalar(u32, out.items, v) == null) try out.append(self.allocator, v);
        };
    }

    /// Whether faces `a` and `b` as one, facing as triangle `plane`, would lie on a face folded back
    /// over them (`lapped`). Asked of the faces about the corners the smaller brings, none of the
    /// larger's, from the edges of the smaller's boundary (about a corner within it are its own
    /// triangles alone). Not every such face has one: three corners of the larger alone may lie on it,
    /// the middle of two of them on the edge the two faces shared and inside them once joined. The
    /// overlap rules refuse the hull then (`below_feature_size`); with every face about either asked,
    /// none of 21 hulls so refused was made.
    fn liesOn(self: *Merging, a: u32, b: u32, plane: u32) Error!bool {
        const smaller, const larger = self.bySize(a, b);
        const normal = self.normalOf(plane);
        self.asking += 1;
        self.met[smaller] = self.asking;
        self.met[larger] = self.asking;
        var triangles = self.trianglesOf(smaller);
        while (triangles.next()) |t| for (self.qh.cornersOf(t), self.edgesOf(t)) |v, first| {
            if (self.faceAcross(first) == smaller or self.isCorner(larger, v)) continue;
            // The triangles about it
            var edge = first;
            while (true) {
                work.add(.merge_steps, 1);
                const other = self.faceOf(self.qh.half_edges.items[edge].face);
                if (self.firstMet(other) and vec.dot(normal, self.normalOf(self.planeOf(other))) < 0 and try self.lapped(smaller, larger, other)) return true;
                const last = self.qh.half_edges.items[self.qh.half_edges.items[edge].next].next;
                edge = self.qh.half_edges.items[last].opposite;
                if (edge == first) break;
            }
        };
        return false;
    }

    /// Whether face `other` and faces `a` and `b` as one, facing opposite ways, lie on each other to
    /// the overlap rules: the middle between two corners they share, on both, is inside `a` and `b`
    /// past the tolerance from their boundary (`planar_faces.meet` asks it of a made body, of both
    /// faces, which need not be convex as these are: `planar_faces.acrossPlaces`). How far inside
    /// `other` it is says nothing yet: `other` may be one of the triangles of a face still in pieces,
    /// the edge the middle is near no boundary of that face once they are joined. A front of four
    /// corners on one line to rounding, a million out, was joined so while the floor under it was in
    /// triangles, and nothing parted the two when the floor was one: the hull was refused.
    ///
    /// A corner lies on both by the zone, so the middle does. Corners they share few zones apart do
    /// not make them so, however far off one line for that. At the tolerance to rounding, and none
    /// clearly past it, is remembered (`Quickhull.shaped_at_band`).
    fn lapped(self: *Merging, a: u32, b: u32, other: u32) Error!bool {
        self.shared.clearRetainingCapacity();
        // The corners of the fewer sought among the more
        if (self.parts[other].triangles < self.parts[a].triangles + self.parts[b].triangles) {
            try self.cornersInto(other, &self.others);
            for (self.others.items) |v| {
                if (self.isCorner(a, v) or self.isCorner(b, v)) try self.shared.append(self.allocator, self.qh.points[v]);
            }
        } else for ([_]u32{ a, b }) |part| {
            try self.cornersInto(part, &self.others);
            for (self.others.items) |v| {
                if (part == b and self.isCorner(a, v)) continue;
                if (self.isCorner(other, v)) try self.shared.append(self.allocator, self.qh.points[v]);
            }
        }
        // Two corners' middle is on the edge between them
        if (self.shared.items.len < 3) return false;
        const limit = self.qh.tol.xsect;
        var at_limit: ?canonical.Comparison = null;
        for (self.shared.items, 0..) |p, i| for (self.shared.items[i + 1 ..]) |q| {
            const middle = vec.lerp(p, q, 0.5);
            const least = limit - self.qh.band;
            const inside = try self.fromBoundary(.{ a, b }, middle, limit);
            if (inside < least) continue;
            if (inside > limit + self.qh.band) return true;
            at_limit = .{ .measured = inside, .limit = limit, .band = self.qh.band };
        };
        self.qh.noteBand(at_limit orelse return false);
        return true;
    }

    /// How far `p` is from the boundary of the faces `parts` as one; past `most` and the band, any
    /// distance past them. The hull's edges near `p` alone are measured: a cone's base, asked under
    /// each two of its sides, was walked round for each of them.
    fn fromBoundary(self: *Merging, parts: [2]u32, p: Vec3, most: f64) Error!f64 {
        if (self.tree == null) self.tree = try self.edgeTree();
        var near: Near = .{ .merging = self, .parts = parts, .p = p };
        self.tree.?.query(geometry.Box3.ofPoint(p).inflated(most + 2 * self.qh.band), &near, Near.visit);
        return near.nearest;
    }

    /// The nearest edge of the boundary of the faces `parts` as one to `p`, of those met.
    const Near = struct {
        merging: *const Merging,
        parts: [2]u32,
        p: Vec3,
        nearest: f64 = std.math.inf(f64),

        fn holds(self: *const Near, half_edge: u32) bool {
            const face = self.merging.faceOf(self.merging.qh.half_edges.items[half_edge].face);
            return face == self.parts[0] or face == self.parts[1];
        }

        fn visit(self: *Near, item: u32) bool {
            work.add(.merge_steps, 1);
            const edge = self.merging.edges.items[item];
            if (self.holds(edge) == self.holds(self.merging.qh.half_edges.items[edge].opposite)) return true;
            const from, const to = self.merging.endsOf(edge);
            self.nearest = @min(self.nearest, incidence.segmentDistance(from, to, self.p));
            return true;
        }
    };

    /// The ends of a half-edge, as it runs.
    fn endsOf(self: *const Merging, edge: u32) [2]Vec3 {
        const half_edges = self.qh.half_edges.items;
        return .{ self.qh.points[half_edges[half_edges[edge].opposite].end], self.qh.points[half_edges[edge].end] };
    }

    /// The tree over the hull's edges, which `edges` is set to.
    fn edgeTree(self: *Merging) Error!Bvh {
        const half_edges = self.qh.half_edges.items;
        for (half_edges, 0..) |edge, i| {
            if (i < edge.opposite and !self.qh.faces.items[edge.face].disabled) try self.edges.append(self.allocator, @intCast(i));
        }
        const boxes = try self.allocator.alloc(geometry.Box3, self.edges.items.len);
        defer self.allocator.free(boxes);
        for (self.edges.items, boxes) |edge, *box| {
            const from, const to = self.endsOf(edge);
            box.* = geometry.Box3.ofPoint(from);
            box.grow(to);
        }
        return Bvh.build(self.allocator, boxes);
    }
};
