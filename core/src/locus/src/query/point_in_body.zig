//! Where a point lies against a solid (docs/architecture.md §7.6, KNOWLEDGE §7's
//! classification): on its boundary when within the zone of a face (the foot of the point
//! on the face's surface in the face, or an edge of the face within the zone), else inside
//! or outside by a ray. The ray goes first along a normal: from the point to its foot on a
//! nearby face, where that foot is strictly inside the face (off its edges,
//! `in_face.meeting`), so the first meeting is usually that very face, met
//! squarely; then along the directions of a fixed table, skewed off the axes; and last past
//! each edge near the point, square to the way to it (`waysPast`). The nearest
//! meeting decides when it is clean (one face, strictly inside it, not tangent, no other
//! meeting at its place: `raycast.doubtful`): the ray leaves the solid there (the face's
//! normal along the ray) exactly when the point is inside. A ray that meets nothing leaves
//! from outside. A ray whose nearest meeting is an edge, a vertex or a
//! tangency is retried, and so is one that comes within the body's zone of an edge before
//! it (`passesEdge`); when every one is, the classification is refused with a finding,
//! never guessed.

const std = @import("std");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const diagnostics = @import("../diagnostics.zig");
const body_mod = @import("../topology/body.zig");
const index_mod = @import("index.zig");
const in_face = @import("in_face.zig");
const raycast = @import("raycast.zig");
const canonical = @import("../geometry/canonical.zig");
const traverse = @import("../topology/traverse.zig");
const types = @import("../topology/types.zig");
const work = @import("../work.zig");
const Vec3 = vec.Vec3;
const Body = body_mod.Body;
const Box3 = geometry.Box3;
const FaceIndex = index_mod.FaceIndex;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub const Place = in_face.Place;

/// The nearby faces whose feet give the first rays.
const FOOT_RAYS: usize = 6;
/// How far past a face's foot the first ray to it goes, in zones: past what would make the meeting
/// there doubtful, up to the intersection tolerance past it (`raycast.doubtful`), and that again.
const FOOT_PAST_ZONES: f64 = 4;
/// How near an edge a ray past it is aimed by it, in zones, where the table's all met one
/// (`waysPast`): past the widest strip beside a lifted edge and the zone on either side of it.
const BESIDE_ZONES: f64 = 8;
/// The ways compared by how clear they are of the edges near a point, spread evenly over the sphere
/// (`clearWay`), and how many of them are asked.
const CLEAR_WAYS: usize = 256;
const CLEAR_RAYS: usize = 12;
/// The turn from one of them to the next, the golden angle: no two in one plane with an axis.
const GOLDEN_ANGLE: f64 = std.math.pi * (3.0 - @sqrt(5.0));
/// The retry directions: skewed off the axes and off each other, so no two meet one edge
/// alike (unit length once normalized).
const TABLE = [_]Vec3{
    .{ 0.5384, 0.6202, 0.5706 },   .{ -0.6114, 0.4718, 0.6352 },   .{ 0.4471, -0.7291, 0.5182 },
    .{ 0.7022, 0.3914, -0.5948 },  .{ -0.3391, -0.6527, -0.6775 }, .{ 0.8119, -0.4133, 0.4123 },
    .{ -0.7543, 0.5862, -0.2955 }, .{ 0.2347, 0.9104, -0.3404 },   .{ -0.4806, -0.2193, 0.8492 },
    .{ 0.9211, 0.1877, 0.3412 },   .{ -0.1563, -0.9318, 0.3277 },  .{ 0.3778, -0.2541, -0.8902 },
};

/// Inside, outside, or on the boundary of `body` within its zone.
pub fn classify(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, p: Vec3, options: diagnostics.Options, diag: *Diagnostics) Error!Place {
    return classifyWithin(allocator, body, index, p, body.tol.zone, options, diag);
}

/// Inside, outside, or on the boundary of `body`, the boundary taken as the band `zone`
/// wide about its faces and edges (`classify`: the body's zone), at least the body's zone:
/// the band is the point's, its rays read the body at its own zone (`passesEdge`).
pub fn classifyWithin(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, p: Vec3, zone: f64, options: diagnostics.Options, diag: *Diagnostics) Error!Place {
    try options.checkCancel();
    if (index.box.isEmpty() or !index.box.inflated(zone).contains(p)) return .outside;

    if (try onBoundary(allocator, body, index, p, zone, diag)) return .boundary;

    // The rays, long enough to leave the body's box from anywhere in it
    var reach: f64 = 0;
    for ([_]f64{ index.box.min[0], index.box.max[0] }) |x| for ([_]f64{ index.box.min[1], index.box.max[1] }) |y| for ([_]f64{ index.box.min[2], index.box.max[2] }) |z| {
        reach = @max(reach, vec.distance(p, .{ x, y, z }));
    };
    reach += 4 * zone;
    var found: std.ArrayList(raycast.Candidate) = .empty;
    defer found.deinit(allocator);

    // Along the normals of the nearest faces' feet
    var nearest: [FOOT_RAYS]u32 = undefined;
    for (index.bvh.nearest(p, FOOT_RAYS, &nearest)) |item| {
        const f = index.faces[item];
        const uv = in_face.uvOf(body, f, p);
        const foot = body.geometry.surface(body.face(f).surface).eval(uv[0], uv[1]);
        if (vec.distance(foot, p) <= zone) continue;
        if (try in_face.meeting(body, f, foot, uv, try index.edgesOf(item, body, diag), diag) != .inside) continue;
        const dir = vec.normalized(vec.sub(foot, p)) orelse continue;
        // No farther than the foot, which it meets, and what lies at one place with it: a ray
        // across a comb's slot went on through its every tooth
        const to_foot = @min(reach, vec.distance(foot, p) + FOOT_PAST_ZONES * body.tol.zone);
        if (try decide(allocator, body, index, p, dir, to_foot, to_foot == reach, &found, diag)) |place| return place;
    }
    // Along the table's directions
    for (TABLE) |raw| {
        const dir = vec.normalized(raw).?;
        if (try decide(allocator, body, index, p, dir, reach, true, &found, diag)) |place| return place;
    }
    // Past the edges near it: a point a hair past the zone from two edges, in the mouth of a slot or
    // the corner of a step, has every other way within the zone of one
    var tried: usize = FOOT_RAYS + TABLE.len;
    var near: std.ArrayList(u32) = .empty;
    defer near.deinit(allocator);
    const beside = BESIDE_ZONES * body.tol.zone;
    try collectBox(allocator, index, Box3.ofPoint(p).inflated(beside), &near);
    for (near.items) |item| {
        const f = index.faces[item];
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                const e = body.coedge(c).edge;
                if (in_face.edgeDistance(body, e, p) > beside) continue;
                for (waysPast(body, f, e, p)) |way| {
                    const dir = way orelse continue;
                    tried += 1;
                    if (try decide(allocator, body, index, p, dir, reach, true, &found, diag)) |place| return place;
                }
            }
        }
    }
    // Last the ways clearest of all of them at once: each edge a hair past the zone off shuts out
    // nearly half of all the ways, and past three about a corner those square to one meet another.
    // One look at every edge a way, and no more than `CLEAR_RAYS` rays, however many edges meet there
    var clearance: [CLEAR_WAYS]f64 = @splat(std.math.inf(f64));
    for (near.items) |item| {
        const f = index.faces[item];
        var loops = traverse.Loops.init(body, f);
        while (loops.next() catch return corrupt(diag)) |l| {
            var it = traverse.Coedges.init(body, l);
            while (it.next() catch return corrupt(diag)) |c| {
                const e = body.coedge(c).edge;
                const at = in_face.nearestOnEdge(body, e, p);
                if (vec.distance(at, p) > beside) continue;
                const drawn: ?Vec3 = if (in_face.drawnSide(body, f, e)) |side| side.nearest(p) else null;
                for ([_]?Vec3{ at, drawn }) |point| {
                    const to = vec.sub(point orelse continue, p);
                    for (&clearance, 0..) |*clear, k| {
                        const way = clearWay(k);
                        const ahead = @max(0, vec.dot(to, way));
                        clear.* = @min(clear.*, vec.length(vec.addScaled(to, way, -ahead)));
                    }
                }
            }
        }
    }
    for (0..CLEAR_RAYS) |_| {
        const k = std.mem.indexOfMax(f64, &clearance);
        if (!(clearance[k] > body.tol.zone)) break;
        clearance[k] = 0;
        tried += 1;
        if (try decide(allocator, body, index, p, clearWay(k), reach, true, &found, diag)) |place| return place;
    }
    // At the zone from the boundary to rounding, the rays' own measure of its edges within it: on it
    const band = canonical.roundingAt(canonical.magnitude(&.{ p, index.box.min, index.box.max }));
    if (try onBoundary(allocator, body, index, p, zone + band, diag)) return .boundary;
    return diag.fail(error.LimitExceeded, .{ .code = .limit_exceeded, .label = "the rays of a point's classification (each met an edge, a vertex or a tangent face first)", .measured = @floatFromInt(tried), .threshold = @floatFromInt(tried) });
}

/// Way `k` of `CLEAR_WAYS`, unit.
fn clearWay(k: usize) Vec3 {
    const i: f64 = @floatFromInt(k);
    const z = 1 - (2 * i + 1) / @as(f64, CLEAR_WAYS);
    const r = @sqrt(1 - z * z);
    const angle = GOLDEN_ANGLE * i;
    return .{ r * @cos(angle), r * @sin(angle), z };
}

/// The ways from `p` past edge `e` of face `f` that keep clear of it: square to the way to it, on
/// both sides, straight away from it, and along it both ways; and square to the way to the side the
/// face is drawn with there (`in_face.drawnSide`). An edge the other side of `p` from this one is
/// passed as far off as `p` is from it.
fn waysPast(body: *const Body, f: types.FaceIndex, e: types.EdgeIndex, p: Vec3) [7]?Vec3 {
    var ways: [7]?Vec3 = @splat(null);
    const q = in_face.nearestOnEdge(body, e, p);
    const curve = body.geometry.curve(body.edge(e).curve);
    const along = vec.normalized(curve.sample(curve.project(q, body.tol.approx, in_face.NEWTON_STEPS)).d1) orelse return ways;
    ways[3] = along;
    ways[4] = vec.neg(along);
    if (vec.normalized(vec.sub(p, q))) |away| {
        ways[2] = away;
        ways[0] = vec.normalized(vec.cross(along, away));
        if (ways[0]) |square| ways[1] = vec.neg(square);
    }
    const side = in_face.drawnSide(body, f, e) orelse return ways;
    const to = vec.sub(p, vec.addScaled(side.a, along, vec.dot(vec.sub(p, side.a), along)));
    ways[5] = vec.normalized(vec.cross(along, to));
    if (ways[5]) |square| ways[6] = vec.neg(square);
    return ways;
}

/// Whether `p` is on `body`'s boundary, the band `zone` wide about its faces and edges: within
/// `zone` of a face's surface, its foot in the face, or of an edge.
pub fn onBoundary(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, p: Vec3, zone: f64, diag: *Diagnostics) Error!bool {
    var near: std.ArrayList(u32) = .empty;
    defer near.deinit(allocator);
    try collectBox(allocator, index, Box3.ofPoint(p).inflated(zone), &near);
    for (near.items) |item| {
        const f = index.faces[item];
        const edges = try index.edgesOf(item, body, diag);
        if (try in_face.atEdgeIn(body, f, p, zone, edges, diag)) return true;
        const uv = in_face.uvOf(body, f, p);
        const foot = body.geometry.surface(body.face(f).surface).eval(uv[0], uv[1]);
        if (vec.distance(foot, p) > zone) continue;
        // By the loops, not within the zone of an edge: one within reach of the foot and not of the
        // point is past the band, by up to √2 of it beside a square corner. And by the parameters
        // the foot has: past a cone's apex it lies on the other nappe, and taken
        // to the surface anew it is a place of the face again where the cone is as flat as it is tall
        if (try in_face.classifyIn(body, f, foot, uv, 0, edges, diag) != .outside) return true;
    }
    return false;
}

/// Whether `p` is in `body`, its boundary included (within the zone).
pub fn contains(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, p: Vec3, options: diagnostics.Options, diag: *Diagnostics) Error!bool {
    return try classify(allocator, body, index, p, options, diag) != .outside;
}

/// The ray from `p` along `dir`, as far as `reach`: outside when it meets nothing and leaves
/// the body's box (`leaves`), inside or outside by its nearest meeting when that is clean, null
/// (retry) when it is not, when it meets nothing short of leaving, or when the ray comes
/// within the body's zone of an edge before it (`passesEdge`).
fn decide(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, p: Vec3, dir: Vec3, reach: f64, leaves: bool, found: *std.ArrayList(raycast.Candidate), diag: *Diagnostics) Error!?Place {
    found.clearRetainingCapacity();
    work.add(.rays, 1);
    try raycast.candidates(allocator, body, index, p, dir, 0, reach, found, diag);
    if (found.items.len == 0) return if (!leaves or try passesEdge(allocator, body, index, p, dir, reach, diag)) null else .outside;
    var nearest: usize = 0;
    for (found.items, 0..) |c, i| {
        if (c.t < found.items[nearest].t) nearest = i;
    }
    const first = found.items[nearest];
    if (!first.isClean()) return null;
    // Another meeting at the same place makes it an edge or a vertex, or two faces that run past
    // each other, whose order along the ray says nothing
    for (found.items, 0..) |c, i| {
        if (i != nearest and try raycast.doubtful(allocator, body, index, p, dir, first, c, diag)) return null;
    }
    if (try passesEdge(allocator, body, index, p, dir, first.t, diag)) return null;
    if (try raycast.runsToEdge(allocator, body, index, p, dir, first, reach, diag)) return null;
    return if (first.cosine > 0) .inside else .outside;
}

/// Whether the ray from `p` along `dir` comes within the body's zone of an edge (or a
/// loop's vertex) before `t` (`raycast.edgePasses`, the one decision of a ray passing an
/// edge): it meets the boundary there, as a point within the zone of an edge is on it
/// (`in_face.atEdge`), and says nothing. An edge a boolean kept off its faces' surfaces
/// (D28, its gap) leaves a crack between them as wide as its gap, which a ray meeting
/// neither surface passes through: a wedge between a box's top and a plate's bottom 2e-5
/// apart, their faces meeting at the plate's side edge by the tolerance, and a ray from a
/// point outside the wedge between the two planes ran along them through the edge to the
/// wedge's far side, which it met from inside (the local session's find ep on 621b9ee0).
///
/// The body's zone, not the classification's band: the crack is the body's, within its
/// edge's gap, and the ray's meetings are read at the zone too (`in_face.meeting`); the
/// band says only where the point may be taken from. The callers' band is at least the
/// zone, so no ray fails at its start (a pass band wider than the point's, the
/// intersection tolerance against the zone, failed every ray from a notch's apex under a
/// plate's edge in the edge matrix, `limit_exceeded`). A pass band as wide as the band
/// failed the rays the other way: from a point a band clear of an edge, every ray toward
/// it passes within the band, half of them, and in a wall 2.1 bands thick a fragment's
/// sample a band clear of its edges on both sides to rounding was left no direction of
/// the table (the band the intersection tolerance, the zone half of it; the mirrored chain
/// of the local session's find gf on 59ce02d1). At the zone, a point a band clear of an
/// edge loses only the directions within asin(zone / band) of the way to it, 30° at the
/// usual band of twice the zone.
fn passesEdge(allocator: std.mem.Allocator, body: *const Body, index: *const FaceIndex, p: Vec3, dir: Vec3, t: f64, diag: *Diagnostics) Error!bool {
    var passes: std.ArrayList(raycast.Candidate) = .empty;
    defer passes.deinit(allocator);
    try raycast.edgePasses(allocator, body, index, p, dir, 0, t, .every, &passes, diag);
    return passes.items.len > 0;
}

/// The items whose (grown) boxes overlap `box`. Appended to `out`.
fn collectBox(allocator: std.mem.Allocator, index: *const FaceIndex, box: Box3, out: *std.ArrayList(u32)) Error!void {
    const Collect = struct {
        allocator: std.mem.Allocator,
        out: *std.ArrayList(u32),
        failed: bool = false,
        fn visit(self: *@This(), item: u32) bool {
            self.out.append(self.allocator, item) catch {
                self.failed = true;
                return false;
            };
            return true;
        }
    };
    var collect: Collect = .{ .allocator = allocator, .out = out };
    index.bvh.query(box, &collect, Collect.visit);
    if (collect.failed) return error.OutOfMemory;
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the body");
}
