//! The gap between two solids (docs/architecture.md §7.6; KupCAD's `min_gap`): the least
//! distance between their boundaries when it is below `search`, `search` otherwise, 0
//! where they touch or cross (within the zone).
//!
//! A BVH-guided closest-point search: the two bodies' meshes (the host's, at their
//! resolutions, `mesh/tessellate.zig`) are searched for their nearest triangles by branch
//! and bound over the two triangle trees, keeping every pair of faces whose triangles come
//! within the meshes' own deviation of the nearest (twice the bow a chord as long as the
//! longest triangle side may have, `Resolution.chordBow`, for each mesh): the exact gap
//! lies among them. Each such pair is then polished on the exact faces by alternating
//! projection (the nearest point of one face to a point of the other, back and forth, a
//! face's nearest point its surface's foot when that is in the face, else the nearest
//! point of its edges), which converges to a pair of mutually nearest points (face to
//! face, face to edge, edge to edge, vertex); the least is the gap. So the answer is the
//! exact geometry's, not the meshes' (the mesh engine's gap between two cylinders is its
//! polygons'; the exact one is a chord's sagitta from it).

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const body_mod = @import("../topology/body.zig");
const traverse = @import("../topology/traverse.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const tessellate = @import("../mesh/tessellate.zig");
const in_face = @import("in_face.zig");
const incidence = @import("../geometry/incidence.zig");
const predicates = @import("../math/predicates.zig");
const poly = @import("../math/poly.zig");
const curves = @import("../geometry/curves.zig");
const canonical = @import("../geometry/canonical.zig");
const meeting = @import("../geometry/meeting.zig");
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Box3 = geometry.Box3;
const Mesh = tessellate.Mesh;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
/// The polynomials of two circles' nearest points (`Stationary`).
const octics = poly.UpTo(8);

/// Face pairs polished at most: the nearest ones, past which the meshes say nothing new.
const MAX_PAIRS: usize = 64;
/// Alternating projections per pair at most.
const MAX_ROUNDS: usize = 64;
/// The meshes' deviation counted twice over (each mesh's bow, both ways).
const DEVIATION_FACTOR: f64 = 2;
/// The deepest pair stack of the branch-and-bound descent: each step leaves at most one
/// sibling pair behind per level of either tree, and a tree is at most 48 deep
/// (`spatial/bvh.zig`), so 2 · (48 + 48) + 2 suffice.
const MAX_STACK: usize = 256;

/// One body with its mesh, for the gap.
pub const Part = struct {
    body: *const Body,
    mesh: *const Mesh,
    resolution: tolerance.Resolution,
};

/// The least distance between the boundaries of `a` and `b` below `search`, `search`
/// otherwise; 0 where they touch or cross within the zone.
pub fn minGap(allocator: std.mem.Allocator, a: Part, b: Part, search: f64, options: diagnostics.Options, diag: *Diagnostics) Error!f64 {
    try options.checkCancel();
    if (a.mesh.triangles.len == 0 or b.mesh.triangles.len == 0 or !(search > 0)) return @max(search, 0);
    var tree_a = try triangleTree(allocator, a.mesh);
    defer tree_a.deinit(allocator);
    var tree_b = try triangleTree(allocator, b.mesh);
    defer tree_b.deinit(allocator);
    const face_a = try faceOfTriangle(allocator, a.mesh);
    defer allocator.free(face_a);
    const face_b = try faceOfTriangle(allocator, b.mesh);
    defer allocator.free(face_b);
    const margin = DEVIATION_FACTOR * (deviation(a) + deviation(b));

    // The nearest triangles, and every face pair within the margin of them
    var search_state: Search = .{ .allocator = allocator, .a = a.mesh, .b = b.mesh, .face_a = face_a, .face_b = face_b, .margin = margin, .best = search + margin };
    defer search_state.pairs.deinit(allocator);
    try search_state.run(&tree_a, &tree_b);
    if (search_state.pairs.count() == 0) return search;
    const nearest_mesh = search_state.nearest;

    // The pairs within the margin of the nearest, nearest first, polished
    var seeds: std.ArrayList(Seed) = .empty;
    defer seeds.deinit(allocator);
    var it = search_state.pairs.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.distance <= nearest_mesh + margin) try seeds.append(allocator, entry.value_ptr.*);
    }
    std.mem.sort(Seed, seeds.items, {}, Seed.lessThan);
    var gap = std.math.inf(f64);
    for (seeds.items[0..@min(seeds.items.len, MAX_PAIRS)]) |seed| {
        try options.checkCancel();
        gap = @min(gap, try polish(a.body, seed.fa, seed.pa, b.body, seed.fb, seed.pb, diag));
    }
    if (gap <= @max(a.body.tol.zone, b.body.tol.zone)) return 0;
    return @min(gap, search);
}

/// The bow a mesh's longest triangle side may have from the surface it chords.
fn deviation(part: Part) f64 {
    var longest: f64 = 0;
    for (part.mesh.triangles) |t| {
        for (0..3) |k| longest = @max(longest, vec.distance(part.mesh.positions[t[k]], part.mesh.positions[t[(k + 1) % 3]]));
    }
    return part.resolution.chordBow(longest);
}

/// A pair of faces and the nearest points of their nearest triangles.
const Seed = struct {
    fa: types.FaceIndex,
    fb: types.FaceIndex,
    pa: Vec3,
    pb: Vec3,
    distance: f64,

    fn lessThan(_: void, x: Seed, y: Seed) bool {
        return x.distance < y.distance or (x.distance == y.distance and (@backingInt(x.fa) < @backingInt(y.fa) or (x.fa == y.fa and @backingInt(x.fb) < @backingInt(y.fb))));
    }
};

/// The branch-and-bound descent of the two triangle trees: a pair of nodes farther apart
/// than the nearest triangles found plus the margin is cut.
const Search = struct {
    allocator: std.mem.Allocator,
    a: *const Mesh,
    b: *const Mesh,
    face_a: []const types.FaceIndex,
    face_b: []const types.FaceIndex,
    margin: f64,
    /// The cut: the nearest so far plus the margin (at first the search plus the margin).
    best: f64,
    nearest: f64 = std.math.inf(f64),
    pairs: std.AutoHashMapUnmanaged([2]u32, Seed) = .empty,

    fn run(self: *Search, ta: *const bvh_mod.Bvh, tb: *const bvh_mod.Bvh) Error!void {
        var stack: [MAX_STACK][2]u32 = undefined;
        var top: usize = 1;
        stack[0] = .{ 0, 0 };
        while (top > 0) {
            top -= 1;
            const ia = stack[top][0];
            const ib = stack[top][1];
            const na = ta.nodes[ia];
            const nb = tb.nodes[ib];
            if (boxDistance(na.box, nb.box) > self.best) continue;
            if (na.isLeaf() and nb.isLeaf()) {
                for (ta.items[na.right .. na.right + na.count]) |x| {
                    for (tb.items[nb.right .. nb.right + nb.count]) |y| try self.triangles(x, y, ta, tb);
                }
                continue;
            }
            std.debug.assert(top + 2 <= MAX_STACK);
            // Descend the larger node, the nearer child last so it is visited first
            const split_a = nb.isLeaf() or (!na.isLeaf() and na.box.extent() >= nb.box.extent());
            const first: [2]u32 = if (split_a) .{ ia + 1, ib } else .{ ia, ib + 1 };
            const second: [2]u32 = if (split_a) .{ na.right, ib } else .{ ia, nb.right };
            const d_first = boxDistance(ta.nodes[first[0]].box, tb.nodes[first[1]].box);
            const d_second = boxDistance(ta.nodes[second[0]].box, tb.nodes[second[1]].box);
            if (d_first <= d_second) {
                stack[top] = second;
                stack[top + 1] = first;
            } else {
                stack[top] = first;
                stack[top + 1] = second;
            }
            top += 2;
        }
    }

    fn triangles(self: *Search, x: u32, y: u32, ta: *const bvh_mod.Bvh, tb: *const bvh_mod.Bvh) Error!void {
        if (boxDistance(ta.boxes[x], tb.boxes[y]) > self.best) return;
        const tx = corners(self.a, x);
        const ty = corners(self.b, y);
        const near = triangleTriangle(tx, ty);
        if (near.distance > self.best) return;
        if (near.distance < self.nearest) {
            self.nearest = near.distance;
            self.best = near.distance + self.margin;
        }
        const key: [2]u32 = .{ @backingInt(self.face_a[x]), @backingInt(self.face_b[y]) };
        const entry = try self.pairs.getOrPut(self.allocator, key);
        if (!entry.found_existing or near.distance < entry.value_ptr.distance) {
            entry.value_ptr.* = .{ .fa = self.face_a[x], .fb = self.face_b[y], .pa = near.p, .pb = near.q, .distance = near.distance };
        }
    }
};

/// Alternating projection between face `fa` of `a` and face `fb` of `b` from the seed
/// points: the distance of the pair it settles on.
fn polish(a: *const Body, fa: types.FaceIndex, seed_a: Vec3, b: *const Body, fb: types.FaceIndex, seed_b: Vec3, diag: *Diagnostics) Error!f64 {
    // The seeds are on the meshes: onto the exact faces first
    var pa = try nearestOnFace(a, fa, seed_a, diag);
    var pb = try nearestOnFace(b, fb, seed_b, diag);
    const settle = @min(a.tol.approx, b.tol.approx);
    for (0..MAX_ROUNDS) |_| {
        const next_a = try nearestOnFace(a, fa, pb, diag);
        const next_b = try nearestOnFace(b, fb, next_a, diag);
        const moved = vec.distance(next_a, pa) + vec.distance(next_b, pb);
        pa = next_a;
        pb = next_b;
        if (moved <= settle) break;
    }
    return vec.distance(pa, pb);
}

/// The point of face `f` nearest `q`: the foot of `q` on the face's surface when that is
/// in the face (or on its boundary), else the nearest point of its edges or, nearer, its foot
/// on the part of the surface the face's box holds: a trough half an ellipse round was 1.98
/// from a ball 1.08 over its bottom, the ball nearer the half that is not there (2027-01-02).
fn nearestOnFace(body: *const Body, f: types.FaceIndex, q: Vec3, diag: *Diagnostics) Error!Vec3 {
    const uv = in_face.uvOf(body, f, q);
    const surface = body.geometry.surface(body.face(f).surface);
    const foot = surface.eval(uv[0], uv[1]);
    if (try in_face.classify(body, f, foot, uv, body.tol.zone, diag) != .outside) return foot;
    var best = foot;
    var best_d = std.math.inf(f64);
    if (in_face.uvWithin(body, f, q)) |other| {
        const p = surface.eval(other[0], other[1]);
        if (try in_face.classify(body, f, p, other, body.tol.zone, diag) != .outside) {
            best = p;
            best_d = vec.distance(p, q);
        }
    }
    var loops = traverse.Loops.init(body, f);
    while (loops.next() catch return corrupt(diag)) |l| {
        if (body.loop(l).vertex != .none) {
            const p = body.point(body.loop(l).vertex);
            if (vec.distance(p, q) < best_d) {
                best = p;
                best_d = vec.distance(p, q);
            }
        }
        var it = traverse.Coedges.init(body, l);
        while (it.next() catch return corrupt(diag)) |c| {
            const p = in_face.nearestOnEdge(body, body.coedge(c).edge, q);
            const d = vec.distance(p, q);
            if (d < best_d) {
                best = p;
                best_d = d;
            }
        }
    }
    return best;
}

/// A BVH over a mesh's triangles. Owned by `allocator`.
fn triangleTree(allocator: std.mem.Allocator, mesh: *const Mesh) Error!bvh_mod.Bvh {
    const boxes = try allocator.alloc(Box3, mesh.triangles.len);
    defer allocator.free(boxes);
    for (mesh.triangles, boxes) |t, *box| {
        box.* = Box3.ofPoint(mesh.positions[t[0]]);
        box.grow(mesh.positions[t[1]]);
        box.grow(mesh.positions[t[2]]);
    }
    return bvh_mod.Bvh.build(allocator, boxes);
}

/// Each triangle's face, from the mesh's face ranges. Owned by `allocator`.
fn faceOfTriangle(allocator: std.mem.Allocator, mesh: *const Mesh) Error![]types.FaceIndex {
    const out = try allocator.alloc(types.FaceIndex, mesh.triangles.len);
    for (mesh.faces) |range| @memset(out[range.first .. range.first + range.count], range.face);
    return out;
}

fn corners(mesh: *const Mesh, t: u32) [3]Vec3 {
    const tri = mesh.triangles[t];
    return .{ mesh.positions[tri[0]], mesh.positions[tri[1]], mesh.positions[tri[2]] };
}

fn boxDistance(a: Box3, b: Box3) f64 {
    var sum: f64 = 0;
    for (0..3) |k| {
        const d = @max(0, @max(a.min[k] - b.max[k], b.min[k] - a.max[k]));
        sum += d * d;
    }
    return @sqrt(sum);
}

/// The nearest points of two triangles and their distance; 0 (at a common point) when
/// they meet.
pub const Near = struct {
    p: Vec3,
    q: Vec3,
    distance: f64,

    fn of(p: Vec3, q: Vec3) Near {
        return .{ .p = p, .q = q, .distance = vec.distance(p, q) };
    }

    /// The nearer pair of the two, this one where they are as near.
    fn nearer(self: Near, other: Near) Near {
        return if (other.distance < self.distance) other else self;
    }
};

pub fn triangleTriangle(a: [3]Vec3, b: [3]Vec3) Near {
    // Crossing: an edge of one through the other
    for (0..3) |i| {
        if (segmentTriangle(a[i], a[(i + 1) % 3], b)) |p| return .{ .p = p, .q = p, .distance = 0 };
        if (segmentTriangle(b[i], b[(i + 1) % 3], a)) |p| return .{ .p = p, .q = p, .distance = 0 };
    }
    var best: Near = .{ .p = a[0], .q = b[0], .distance = std.math.inf(f64) };
    // A vertex against the other triangle
    for (a) |p| {
        const q = closestOnTriangle(p, b);
        const d = vec.distance(p, q);
        if (d < best.distance) best = .{ .p = p, .q = q, .distance = d };
    }
    for (b) |q| {
        const p = closestOnTriangle(q, a);
        const d = vec.distance(p, q);
        if (d < best.distance) best = .{ .p = p, .q = q, .distance = d };
    }
    // An edge against an edge inside both (at an end of either, a vertex against the
    // other triangle, asked above)
    for (0..3) |i| {
        for (0..3) |j| {
            const near = commonPerpendicular(a[i], a[(i + 1) % 3], b[j], b[(j + 1) % 3]) orelse continue;
            if (near.distance < best.distance) best = near;
        }
    }
    return best;
}

/// The point of triangle `t` nearest `p`: the foot of `p` on the triangle's plane where `p`
/// lies over the triangle, else the nearest point of its sides (each measured from its end
/// nearer `p`, `incidence.segmentFoot`), the first of the sides as near in the order given.
/// Everything it decides by and measures is the same to the last bit whichever corner the
/// triangle starts at and whichever way it runs, mirrored or turned a quarter: the height
/// over the plane is `incidence.CornersPlane`'s, and each side's area seen from `p` is
/// measured from `p` itself. RTCD §5.1.5's Voronoi regions about the first corner solved
/// from there: a point 2e-5 and a band over a triangle read apart, and at the tolerance
/// with the corners started at the second (the symmetry audit of 2026-12-10, find B).
pub fn closestOnTriangle(p: Vec3, t: [3]Vec3) Vec3 {
    if (incidence.CornersPlane.through(t)) |plane| {
        if (over(p, t, plane.normal)) return vec.addScaled(p, plane.normal, -plane.height(p));
    }
    var best = incidence.segmentFoot(t[0], t[1], p);
    var best_d = vec.distanceSq(p, best);
    for (1..3) |i| {
        const foot = incidence.segmentFoot(t[i], t[(i + 1) % 3], p);
        const d = vec.distanceSq(p, foot);
        if (d < best_d) {
            best = foot;
            best_d = d;
        }
    }
    return best;
}

/// Whether `p` lies over triangle `t` of normal `n` (its foot on the plane inside the
/// triangle or on its boundary): each side seen from `p` turning the normal's way, the
/// side's two ends measured from `p`.
fn over(p: Vec3, t: [3]Vec3, n: Vec3) bool {
    for (0..3) |i| {
        const area = vec.dot(vec.cross(vec.sub(t[(i + 1) % 3], p), vec.sub(t[(i + 2) % 3], p)), n);
        if (!(area >= 0)) return false;
    }
    return true;
}

/// The nearest points of segments `p1 q1` and `p2 q2`, and their distance: the paves' one
/// solve (`incidence.segmentsNearest`), the least of the segments' common perpendicular
/// where it meets both strictly inside them and each segment's ends against the other
/// segment, each point read from the end nearer it, so neither the arguments' order, an
/// edge's direction nor a mirror rounds it. RTCD §5.1.9's clamp and recompute finds a side's
/// least only from the side its solve starts on, and two segments parallel to rounding
/// (its denominator rounded to 0, `s = 0` taken, "arbitrary") were measured from the first
/// one's start: an edge sloping 2e-9 over its length 2 above another under half of it,
/// nearest the other's inner end and 1e-9 farther from its outer one, measured from the
/// outer one where the first edge started at its other end (find im: the minimum feature
/// size to rounding in place, apart mirrored). Its own copy of the solve, from each
/// segment's lesser end, was rounded otherwise mirrored (the symmetry audit's find A), and
/// the paves' copy read nearly parallel segments apart where they overlapped (find D).
pub fn segmentSegment(p1: Vec3, q1: Vec3, p2: Vec3, q2: Vec3) Near {
    const near = incidence.segmentsNearest(p1, q1, p2, q2);
    return .{ .p = near.p, .q = near.q, .distance = near.distance };
}

/// Whether the segment from `p2` to `q2` lies farther than `far` from the whole line the one from
/// `p1` to `q1` is on: then the two segments are farther apart than that too. Cheaper than
/// measuring them (`segmentSegment`), for passing over a pair; `false` says nothing. Seen along the
/// line the other segment is a segment of the plane across it, and the line a point.
pub fn beyondLine(p1: Vec3, q1: Vec3, p2: Vec3, q2: Vec3, far: f64) bool {
    const u = vec.sub(q1, p1);
    // Each end's offset across the line, turned a quarter about it, times the line's length
    const a = vec.cross(vec.sub(p2, p1), u);
    const b = vec.cross(vec.sub(q2, p1), u);
    const along = vec.sub(b, a);
    const limit = far * far * vec.dot(u, u);
    if (vec.dot(a, along) >= 0) return vec.dot(a, a) > limit;
    if (vec.dot(b, along) <= 0) return vec.dot(b, b) > limit;
    const across = vec.cross(a, b);
    return vec.dot(across, across) > limit * vec.dot(along, along);
}

/// Whether the segment from `p` to `q` lies farther than `far` from circle `c`'s whole curve, told by
/// how high it reaches along the circle's axis and how near to it and far from it: then it is farther
/// than that from every arc of the circle. Cheaper than measuring them (`segmentArc`), for passing
/// over a pair; `false` says nothing.
pub fn beyondCircle(c: curves.Circle, p: Vec3, q: Vec3, far: f64) bool {
    const n = c.normal();
    const a = vec.sub(p, c.c);
    const b = vec.sub(q, c.c);
    const ha = vec.dot(a, n);
    const hb = vec.dot(b, n);
    const along = @max(@min(ha, hb), -@max(ha, hb), 0);
    const oa = vec.addScaled(a, n, -ha);
    const ob = vec.addScaled(b, n, -hb);
    const outer = @max(vec.length(oa), vec.length(ob));
    if (c.r > outer) return hypotenuse(along, c.r - outer) > far;
    // The segment seen along the axis comes nearest it at its foot, or at an end
    const d = vec.sub(ob, oa);
    const dd = vec.dot(d, d);
    const t = if (dd > 0) std.math.clamp(-vec.dot(oa, d) / dd, 0, 1) else 0;
    const inner = vec.length(vec.addScaled(oa, d, t));
    return hypotenuse(along, @max(inner - c.r, 0)) > far;
}

/// Whether two circles about one axis or two level ones, `a` and `b`, lie farther than `far` from each
/// other, told by their heights along it and their radii: then every arc of the one is farther than
/// that from every arc of the other. Cheaper than measuring them (`arcArc`), for passing over a pair;
/// `false` says nothing, as of two circles that lean.
pub fn beyondCircles(a: curves.Circle, b: curves.Circle, far: f64) bool {
    const n = a.normal();
    // How far the lean of the one lifts it off the other's level, which may be the rounding of a turn
    const lift = b.r * vec.length(vec.cross(n, b.normal()));
    const d = vec.sub(b.c, a.c);
    const h = vec.dot(d, n);
    const aside = vec.length(vec.addScaled(d, n, -h));
    // Each point of `b` is this far from the axis at least, or at most
    const between = @max(@abs(a.r - b.r) - aside, aside - a.r - b.r, 0);
    return hypotenuse(@max(@abs(h) - lift, 0), @max(between - lift, 0)) > far;
}

fn hypotenuse(x: f64, y: f64) f64 {
    return @sqrt(x * x + y * y);
}

/// The common perpendicular of segments `p1 q1` and `p2 q2` where it meets both strictly
/// inside them, its foot on the first first, and its length; null when it meets either
/// outside, or the two are parallel to rounding or a point: the least distance of the two
/// is then at an end of one of them. A distance of two points of the segments, so never below
/// the least. The paves' solve (`incidence.commonPerpendicular`, `segmentsNearest`'s inside
/// candidate), so neither the arguments' order nor a segment's direction nor a mirror or
/// a quarter turn rounds it (find A).
pub fn commonPerpendicular(p1: Vec3, q1: Vec3, p2: Vec3, q2: Vec3) ?Near {
    const c = incidence.commonPerpendicular(p1, q1, p2, q2) orelse return null;
    return .{ .p = c[0], .q = c[1], .distance = vec.distance(c[0], c[1]) };
}

/// A circle's arc from parameter `from` to `to` (`from ≤ to ≤ from + 2π`): an edge's
/// range, or a run of arcs across smooth vertices taken whole (`topology/smooth.zig`).
pub const Arc = struct {
    circle: curves.Circle,
    from: f64,
    to: f64,

    /// Whether the circle's parameter `t`, a whole turn either way, lies on the arc.
    pub fn holds(self: Arc, t: f64) bool {
        return geometry.atOrAfter(t, self.from) <= self.to;
    }

    pub fn ends(self: Arc) [2]Vec3 {
        return .{ self.circle.eval(self.from), self.circle.eval(self.to) };
    }

    /// The point of the arc nearest `p`: its foot on the circle when that is on the arc,
    /// else the nearer end (on the circle's axis every point is as near: the foot the
    /// projection's angle gives).
    pub fn nearest(self: Arc, p: Vec3) Vec3 {
        const t = self.circle.project(p);
        if (self.holds(t)) return self.circle.eval(t);
        const e = self.ends();
        return if (vec.distance(e[0], p) <= vec.distance(e[1], p)) e[0] else e[1];
    }

    /// The point of the circle at `p`'s angle about it, when that is on the arc.
    fn at(self: Arc, p: Vec3) ?Vec3 {
        const t = self.circle.project(p);
        return if (self.holds(t)) self.circle.eval(t) else null;
    }

    /// Whether the arc comes before `other` in the order `arcArc` takes two in: the smaller
    /// circle's, and of one radius the one its numbers put first, which says nothing of the two
    /// but makes the arguments' order say nothing either.
    fn before(self: Arc, other: Arc) bool {
        return std.mem.order(f64, &self.numbers(), &other.numbers()) == .lt;
    }

    fn numbers(self: Arc) [12]f64 {
        const c = self.circle;
        return .{ c.r, c.c[0], c.c[1], c.c[2], c.x[0], c.x[1], c.x[2], c.y[0], c.y[1], c.y[2], self.from, self.to };
    }
};

/// Where the distance of a moving point `P(u)` from a circle, by the circle's nearest point,
/// is stationary. With `ρ` the point's distance from the circle's axis, `z` its height over the
/// circle's plane and `r` the radius, the distance's square is `(ρ − r)² + z²`, stationary where
/// `(ρ²)′·(ρ − r) + (z²)′·ρ = 0`: a polynomial, once the root `ρ` is squared away, of degree 4
/// for a segment and 8 for another circle (by the half angle's tangent), whose roots are these
/// and those of the same with `−ρ`. Only the first are looked for, each by the sign of the sum
/// (`poly.UpTo`'s `changes`), which a least place changes: where the two circles mirror
/// themselves, as the caps' of a part turn do across the plane through their centres, both
/// terms are zero at once and the squared polynomial has a double root there, which rounding
/// loses.
///
/// Both are put together from `ρ² − r²`, itself from the difference of the radii, and `z`, each
/// as small as the two curves are near: from `|P|²` and `ρ²`, the radius's square larger, two
/// equal circles of radius 1,000 about one axis, leaning by less than the few zones between
/// them, were read as near as their rounding left them, 2.4 zones too far (find nc's review).
pub const Stationary = struct {
    const Poly = octics.Polynomial;

    /// The circle's radius, and the positive power of `1 + u²` the ones below are times.
    r: f64,
    weight: Poly,
    /// `ρ²` times the weight's square, summed of squares: none is lost near the axis.
    across: Poly,
    /// `ρ² − r²`, `(ρ²)′` and `(z²)′`, each times the weight's square.
    beyond: Poly,
    out: Poly,
    rise: Poly,
    /// `(|P|²)′ = (ρ²)′ + (z²)′` times the weight.
    slope: Poly,

    /// `p + u d`, `p` the point of a segment's line nearest the circle's centre: the polynomials' values
    /// near it are then as exact as the point's distance from the centre and the radius are.
    /// Expanded about an end 10,000 away, `ρ² − r²` beside a circle of three zones was the
    /// rounding of that distance's square, and the least was read up to six zones too far
    /// (find nz).
    pub fn ofSegment(circle: curves.Circle, p: Vec3, d: Vec3) Stationary {
        const from = vec.sub(p, circle.c);
        const n = circle.normal();
        const x0 = vec.dot(from, circle.x);
        const y0 = vec.dot(from, circle.y);
        const z0 = vec.dot(from, n);
        const dx = vec.dot(d, circle.x);
        const dy = vec.dot(d, circle.y);
        const dz = vec.dot(d, n);
        const x: Poly = .of(&.{ x0, dx });
        const y: Poly = .of(&.{ y0, dy });
        const start = std.math.hypot(x0, y0);
        const beyond: Poly = .of(&.{ (start - circle.r) * (start + circle.r), 2 * (x0 * dx + y0 * dy), dx * dx + dy * dy });
        const out = beyond.derivative();
        const rise: Poly = .of(&.{ 2 * z0 * dz, 2 * dz * dz });
        return .{ .r = circle.r, .weight = .of(&.{1}), .across = x.mul(x).add(y.mul(y)), .beyond = beyond, .out = out, .rise = rise, .slope = out.add(rise) };
    }

    /// The angles of `other` its distance from `circle` is stationary at, in two halves of the turn, and
    /// the two angles the halves meet at: a place there to rounding is past the end of both, and was in
    /// neither (a level circle's over an arc, by how the frame rounded it).
    pub fn round(circle: curves.Circle, other: curves.Circle) Round {
        var out: Round = .{};
        for ([_]f64{ 0, std.math.pi }) |middle| {
            const at = ofCircle(circle, other, middle).params(-1, 1);
            for (at.slice()) |u| out.add(middle + 2 * trig.atan(u));
            out.add(middle + std.math.pi / 2.0);
        }
        return out;
    }

    /// Places round a circle.
    pub const Round = struct {
        t: [18]f64 = undefined,
        len: usize = 0,

        fn add(self: *Round, t: f64) void {
            self.t[self.len] = t;
            self.len += 1;
        }

        pub fn slice(self: *const Round) []const f64 {
            return self.t[0..self.len];
        }
    };

    /// `other`'s point at the angle `middle + 2 atan u`: half its turn over `[−1, 1]`.
    fn ofCircle(circle: curves.Circle, other: curves.Circle, middle: f64) Stationary {
        const c = @cos(middle);
        const s = @sin(middle);
        const n = circle.normal();
        const centre = vec.sub(other.c, circle.c);
        // The point `centre + cos θ e + sin θ f`, θ from the middle
        const e = vec.scale(vec.add(vec.scale(other.x, c), vec.scale(other.y, s)), other.r);
        const f = vec.scale(vec.sub(vec.scale(other.y, c), vec.scale(other.x, s)), other.r);
        const x: Wave = .{ .c = vec.dot(centre, circle.x), .cos = vec.dot(e, circle.x), .sin = vec.dot(f, circle.x) };
        const y: Wave = .{ .c = vec.dot(centre, circle.y), .cos = vec.dot(e, circle.y), .sin = vec.dot(f, circle.y) };
        const z: Wave = .{ .c = vec.dot(centre, n), .cos = vec.dot(e, n), .sin = vec.dot(f, n) };
        // The point from the circle's axis, `|centre|² + 2 centre·turning + |turning|²` in the
        // circle's plane, where `|turning|²` is `other`'s radius squared less its height's
        const weight: Poly = .of(&.{ 1, 0, 1 });
        const swing: Wave = .{ .c = x.c * x.c + y.c * y.c + (other.r - circle.r) * (other.r + circle.r), .cos = 2 * (x.c * x.cos + y.c * y.cos), .sin = 2 * (x.c * x.sin + y.c * y.sin) };
        const height: Wave = .{ .c = 0, .cos = z.cos, .sin = z.sin };
        const lift: Wave = .{ .c = 0, .cos = 2 * z.c * z.cos, .sin = 2 * z.c * z.sin };
        const tilt = height.poly().mul(height.turned().poly()).scale(2);
        return .{
            .r = circle.r,
            .weight = weight,
            .across = x.poly().mul(x.poly()).add(y.poly().mul(y.poly())),
            .beyond = swing.poly().mul(weight).add(height.poly().mul(height.poly()).scale(-1)),
            .out = swing.turned().poly().mul(weight).add(tilt.scale(-1)),
            .rise = z.poly().mul(z.turned().poly()).scale(2),
            .slope = swing.turned().poly().add(lift.turned().poly()),
        };
    }

    /// `c + cos·cos θ + sin·sin θ`.
    const Wave = struct {
        c: f64,
        cos: f64,
        sin: f64,

        /// Its derivative in θ.
        fn turned(self: Wave) Wave {
            return .{ .c = 0, .cos = self.sin, .sin = -self.cos };
        }

        /// It times `1 + u²`, `u = tan θ/2`.
        fn poly(self: Wave) Poly {
            return .of(&.{ self.c + self.cos, 2 * self.sin, self.c - self.cos });
        }
    };

    fn value(self: *const Stationary, u: f64) f64 {
        const rho = @sqrt(@max(self.across.eval(u), 0));
        return self.out.eval(u) * self.beyond.eval(u) / (rho + self.r * self.weight.eval(u)) + self.rise.eval(u) * rho;
    }

    pub fn params(self: *const Stationary, lo: f64, hi: f64) octics.Zeros {
        // `(|P|²)′²·ρ² − r²·(ρ²)′²`, `ρ²` as `r²` and what it is beyond
        const squared = self.slope.mul(self.slope).mul(self.beyond).add(self.rise.mul(self.out.scale(2).add(self.rise)).scale(self.r * self.r));
        return octics.changes(self, value, squared, lo, hi);
    }
};

/// The nearest points of the segment `p q` and arc `a`, the segment's first, and their distance. In a
/// plane parallel to the arc's (its ends' heights over the arc's plane the same to rounding at the
/// coordinates' size) it is the plane's height and the distance of the two in the arc's plane, least at
/// an end of either, at the arc's point nearest the segment's line where it misses the circle
/// (its radius square to the line), or where the line crosses the circle; askew to it, at an
/// end of either or where the distance to the circle is stationary along the segment
/// (`Stationary`). The first found of places as near.
///
/// The segment is read from its end nearer the circle's centre, and from both, the lesser
/// taken, where the two are as near (`incidence.segmentFoot`'s reference): the same to the
/// last bit whichever way round it is given.
pub fn segmentArc(p: Vec3, q: Vec3, a: Arc) Near {
    const to_p = vec.distanceSq(p, a.circle.c);
    const to_q = vec.distanceSq(q, a.circle.c);
    if (to_p < to_q) return segmentArcFrom(a, p, q);
    if (to_q < to_p) return segmentArcFrom(a, q, p);
    return segmentArcFrom(a, p, q).nearer(segmentArcFrom(a, q, p));
}

/// The least distance between arc `a` and the segment `p q` (`segmentArc`).
pub fn arcSegment(a: Arc, p: Vec3, q: Vec3) f64 {
    return segmentArc(p, q, a).distance;
}

/// `segmentArc`, the segment read from its end `p`.
fn segmentArcFrom(a: Arc, p: Vec3, q: Vec3) Near {
    const c = a.circle.c;
    const n = a.circle.normal();
    const e = a.ends();
    var least = Near.of(incidence.segmentFoot(p, q, e[0]), e[0]);
    least = least.nearer(.of(incidence.segmentFoot(p, q, e[1]), e[1]));
    for ([_]Vec3{ p, q }) |x| least = least.nearer(.of(x, a.nearest(x)));
    const d = vec.sub(q, p);
    const length2 = vec.dot(d, d);
    if (!(length2 > 0)) return least;
    const hp = vec.dot(n, vec.sub(p, c));
    const hq = vec.dot(n, vec.sub(q, c));
    // The centre's foot on the segment's line, which both branches measure from
    const s = vec.dot(vec.sub(c, p), d) / length2;
    const foot = vec.addScaled(p, d, s);
    if (!(@abs(hp - hq) <= canonical.roundingAt(canonical.magnitude(&.{ c, p, q }) + a.circle.r))) {
        const at = Stationary.ofSegment(a.circle, foot, d).params(-s, 1 - s);
        for (at.slice()) |u| {
            const x = vec.addScaled(foot, d, u);
            if (a.at(x)) |on| least = least.nearer(.of(x, on));
        }
        return least;
    }
    // Seen along the normal: a segment of a few zones level to rounding leans 1e-3 and more, and its
    // line's crossing a radius of 1e6 along was a unit away where the lean was left in its length
    const from = seen(vec.sub(p, c), n);
    const run = seen(d, n);
    const run2 = vec.dot(run, run);
    const sf = -vec.dot(from, run) / run2;
    // How far from the centre the foot lies across
    const off = vec.addScaled(from, run, sf);
    const across = vec.length(off);
    if (across > a.circle.r) {
        if (sf >= 0 and sf <= 1) if (a.at(vec.add(c, off))) |on| {
            least = least.nearer(.of(vec.addScaled(p, d, sf), on));
        };
        return least;
    }
    const half = meeting.halfChord(a.circle.r, across) / @sqrt(run2);
    for ([_]f64{ sf - half, sf + half }) |sx| {
        if (!(sx >= 0 and sx <= 1)) continue;
        const x = vec.addScaled(p, d, sx);
        if (a.at(x)) |on| least = least.nearer(.of(x, on));
    }
    return least;
}

/// `v` as seen along the unit `n`: less its part along it.
fn seen(v: Vec3, n: Vec3) Vec3 {
    return vec.sub(v, vec.scale(n, vec.dot(n, v)));
}

/// The least distance between arcs `a` and `b`. Where their circles lie in parallel planes
/// (their normals' cross product, over the larger radius, within rounding at the
/// coordinates' size: a revolve's circles about one axis, an extrusion's caps' arcs) it is
/// the planes' height and the distance of the two in one plane, least at an end of either,
/// at a point of each on the line of the two centres, or where the two circles cross;
/// circles about one centre are as near everywhere, and an end of one on the other decides
/// it. In planes at an angle (the arcs of a part turn's two caps), at an end of either or
/// where the distance to the one circle is stationary along the other (`Stationary.round`), at
/// most eight places. The place moves along the smaller circle,
/// `a` (`Arc.before`, so the answer is the same in either order): along the larger, near the
/// smaller only on a bit of it, its distance from the smaller's axis was the rounding of its
/// coordinates, and a circle of three zones beside one of 10,000 was read 63 zones too far
/// (find nc's review).
pub fn arcArc(one: Arc, other: Arc) f64 {
    const a, const b = if (other.before(one)) .{ other, one } else .{ one, other };
    const n = a.circle.normal();
    const scale = canonical.magnitude(&.{ a.circle.c, b.circle.c }) + @max(a.circle.r, b.circle.r);
    var least = std.math.inf(f64);
    for (a.ends()) |e| least = @min(least, vec.distance(e, b.nearest(e)));
    for (b.ends()) |e| least = @min(least, vec.distance(e, a.nearest(e)));
    if (!(vec.length(vec.cross(n, b.circle.normal())) * @max(a.circle.r, b.circle.r) <= canonical.roundingAt(scale))) {
        const places = Stationary.round(b.circle, a.circle);
        for (places.slice()) |t| {
            if (!a.holds(t)) continue;
            const pa = a.circle.eval(t);
            if (b.at(pa)) |pb| least = @min(least, vec.distance(pa, pb));
        }
        return least;
    }
    const between = vec.sub(b.circle.c, a.circle.c);
    const w = vec.sub(between, vec.scale(n, vec.dot(n, between)));
    const apart = vec.length(w);
    if (!(apart > 0)) return least;
    const u = vec.scale(w, 1 / apart);
    for ([_]f64{ -1, 1 }) |sa| for ([_]f64{ -1, 1 }) |sb| {
        const pa = a.at(vec.addScaled(a.circle.c, u, sa)) orelse continue;
        const pb = b.at(vec.addScaled(b.circle.c, u, sb)) orelse continue;
        least = @min(least, vec.distance(pa, pb));
    };
    const ra = a.circle.r;
    const rb = b.circle.r;
    if (apart > @abs(ra - rb) and apart < ra + rb) {
        const chord = meeting.CommonChord.of(ra, rb, apart);
        const side = vec.cross(n, u);
        for ([_]f64{ -1, 1 }) |sign| {
            const x = vec.addScaled(vec.addScaled(a.circle.c, u, apart / 2 + chord.from_middle), side, sign * chord.half);
            const pa = a.at(x) orelse continue;
            const pb = b.at(vec.addScaled(x, n, vec.dot(n, between))) orelse continue;
            least = @min(least, vec.distance(pa, pb));
        }
    }
    return least;
}

/// Where segment `p q` crosses triangle `t`, if it does: its ends on opposite sides of
/// the triangle's plane, or one in it, and the segment's line through the triangle or its
/// boundary. Decided by exact orientations (`predicates.orient3d`), whose signs a corner
/// order, a segment's direction or a mirror only negate together, so the same crossing
/// whichever way either is written (from the first corner's rounded normal it hung on the
/// order at a rounding, a distance of 0 or of the rounding: find B); the point named by the ends'
/// heights over the triangle's plane (`incidence.CornersPlane`, `incidence.planeCrossing`), on the
/// sides the exact signs say. By the normal crossed at the first corner it was zones off the
/// plane where the triangle was long and thin (find on).
fn segmentTriangle(p: Vec3, q: Vec3, t: [3]Vec3) ?Vec3 {
    const op = predicates.orient3d(t[0], t[1], t[2], p);
    const oq = predicates.orient3d(t[0], t[1], t[2], q);
    if ((op > 0 and oq > 0) or (op < 0 and oq < 0) or (op == 0 and oq == 0)) return null;
    var turns_left = false;
    var turns_right = false;
    for (0..3) |i| {
        const o = predicates.orient3d(p, q, t[i], t[(i + 1) % 3]);
        turns_left = turns_left or o > 0;
        turns_right = turns_right or o < 0;
    }
    if (turns_left and turns_right) return null;
    // Corners on one line have no side, and were passed over above
    const plane = incidence.CornersPlane.through(t) orelse return null;
    const hp = @abs(plane.height(p)) * std.math.sign(op);
    const hq = @abs(plane.height(q)) * std.math.sign(oq);
    // Both 0 to rounding: the segment is in the plane as far as can be told
    if (hp == hq) return vec.lerp(p, q, 0.5);
    return incidence.planeCrossing(p, hp, q, hq);
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
