//! Point in face, point in body and the ray cast on every primitive kind, a plate with a
//! hole, a stadium slab (arcs), an elliptic slab (an extrusion surface), a spline ring (a
//! surface of revolution) and a saddle-topped box (a NURBS patch): exact distances and
//! normals, boundary within the zone, edges, vertices and tangencies as touches or single
//! crossings, and the invariant that the crossings along a segment sum to the change in
//! containment from its origin to its end.

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const Wall = @import("../test_exact.zig").Wall;
const mat = @import("../math/mat.zig");
const tolerance = @import("../tolerance.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const types = @import("../topology/types.zig");
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const hull_mod = @import("../construct/hull.zig");
const transform = @import("../construct/transform.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const FaceIndex = @import("index.zig").FaceIndex;
const in_face = @import("in_face.zig");
const point_in_body = @import("point_in_body.zig");
const raycast = @import("raycast.zig");
const curves = @import("../geometry/curves.zig");
const test_moves = @import("../test_moves.zig");
const pipeline = @import("../boolean/pipeline.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
const CLOSE = 1e-9;
/// A ray by a step's inner corner, from within the zone of its riser through the corner's zone and up.
const STEP_RAY = [2]Vec3{ .{ 0.9997496155862216, 1.0000774614712604, 6.75001099460496 }, .{ 1.000009, 0.999991, 0.30259188866585296 } };
/// The spindles of the tests of find ml, by the centre of a disc of radius 1 off the axis:
/// apples (the disc's larger part turned), nearly a sphere to nearly a horn torus, and
/// lemons (its smaller part).
const SPINDLES = [_]f64{ 0.5, 0.05, 0.95, -0.5, -0.05, -0.9 };
/// The angles they are turned by: whole, less than half and more.
const SPINDLE_ANGLES = [_]f64{ 2 * PI, 1.9, 4.2 };
/// Steps a closed form is sampled in along a ray before each crossing, and each turn between two, is
/// found by halving.
const SPINDLE_STEPS: usize = 200;
/// How near where the answer changes points are asked, and how far from it they and a ray's
/// touches are kept, in zones.
const SPINDLE_NEAR: f64 = 100;
const SPINDLE_CLEAR: f64 = 10;
/// Cones drafted from hardly at all to plainly, by their two radii and height, and rings from
/// thin wires to fat (the rounding audit's D2 and D3): the hits are on the wall to `ON_WALL`
/// zones, and points `BY_WALL` zones off it are on their side. `WALL_RAYS` of each.
const DRAFTED = [_][3]f64{ .{ 5, 5.0001, 100 }, .{ 5, 4.9999, 100 }, .{ 0.5, 0.501, 1000 }, .{ 1000, 1000.01, 20 }, .{ 10, 10.1, 100 }, .{ 10, 5, 20 }, .{ 100, 1, 0.5 }, .{ 3, 0, 4 } };
const RINGS = [_][2]f64{ .{ 1e5, 1e-3 }, .{ 1e4, 1e-3 }, .{ 1e5, 1 }, .{ 100, 0.01 }, .{ 10, 1 }, .{ 1, 0.5 } };
const WALL_RAYS = 40;
const ON_WALL: f64 = 1e-3;
const BY_WALL: f64 = 3;
/// Find pp's parabolas y = x² (`test_bodies.parabolaSheet`), by half width, extruded or turned
/// whole about an axis two widths beside their middle: how far points of the wall lie from its
/// ends, in shares of the half width, how far beside it points are asked, in zones, and how far
/// off the square to it, in radians, rays through them run.
const PARABOLAS = [_]f64{ 0.5, 2, 20 };
/// A box's corner by a wedge's, the box leaning by `CORNER_LEAN` radians, and a ray past both, asked
/// every `CORNER_STEP` zones (seed 1008, case 377 of the rays' judge).
const CORNER_BOX: Vec3 = .{ -0.9999957929919606, 1, 2 };
const CORNER_LEAN: f64 = 4.2306e-6;
const CORNER_WEDGE: Vec3 = .{ -1, 1.0000189792868388, 0 };
const CORNER_RAY = [2]Vec3{ .{ -0.000010456759128194499, 1.0001802388297278, 2.000010770861522 }, .{ 0.00010456784109529301, 0.9979837007812829, 1.9999661620597594 } };
const CORNER_STEP: f64 = 0.05;
const PARABOLA_FROM_END = [_]f64{ 1e-3, 3e-3, 0.01, 0.03, 0.1, 0.3, 1 };
const PARABOLA_BESIDE = [_]f64{ 5, 50, 793 };
const PARABOLA_LEANS = [_]f64{ -0.9, -0.3, 0, 0.5 };
/// How far off the wall a segment that touches it starts or ends (find or2), in zones: within
/// four of the zone halfway to the touch is on the boundary.
const TOUCH_STARTS = [_]f64{ 1.2, 2, 3.5, 5, 100 };
/// A post on a plate, 5 in radius at its foot and one of `POST_TOPS` at its top, 10 up, in each
/// size; touched so many zones off its wall (`POST_OFF`), 2 up, by a segment that rises from
/// half a zone over the plate, by each of `POST_TURNS` round the post.
const POST_TOPS = [_]f64{ 5, 4, 3, 6 };
const POST_SIZES = [_]f64{ 1, 0.1, 0.02 };
const POST_OFF = [_]f64{ 0, 0.5, 0.9, -0.5 };
const POST_TURNS = [_]f64{ 0, 0.4, 1.3 };
/// How far a segment starts from a box's edge, in zones along x and along y each: over the zone
/// from it, and still within the zone of it a zone behind the start.
const EDGE_STARTS = [_]f64{ 1.1, 1.2, 1.3 };
/// Spindles nearly spheres: the disc's radius, its centre off the axis in zones, the zone, and
/// how far out the solid lies. By their poles the torus's two sheets are one to its quartic's
/// rounding.
const NEAR_SPHERES = [_]struct { r: f64, off: f64, zone: f64, out: f64 }{
    .{ .r = 1000, .off = 2, .zone = 1e-5, .out = 0 },
    .{ .r = 1000, .off = 1000, .zone = 1e-5, .out = 0 },
    .{ .r = 10, .off = 100, .zone = 1e-5, .out = 0 },
    .{ .r = 50, .off = 2, .zone = 1e-5, .out = 1e4 },
    .{ .r = 1000, .off = 2, .zone = 1e-4, .out = 1e4 },
    .{ .r = 5000, .off = 1.5, .zone = 1e-4, .out = 0 },
    // A rule by the radius a root reads, allowed the rounding, passes the others and fails here
    .{ .r = 3000, .off = 1.2, .zone = 1e-5, .out = 0 },
};

/// The solids of the graze tests: a cone all but a needle, by its foot's radius over its size,
/// and a ring all but closed at its waist.
const SPIKE_FOOT: f64 = 0.02;
const WAIST_MAJOR: f64 = 1.01;
const GRAZE_SIZES = [_]f64{ 0.1, 1, 30 };
/// How far off the surface a ray grazes it, outward, in zones.
const GRAZE_ZONES = [_]f64{ -5, -2, -1.02, -0.9, -0.5, -0.1, 0, 0.1, 0.5, 0.9, 1.02, 2, 5 };
/// The points asked along each grazing ray, and how far from the boundary, in zones: two places
/// a ray stays within the zone of the boundary halfway between are one, and between a quarter
/// and halfway it may be a little farther.
const GRAZE_STEPS: usize = 120;
const GRAZE_CLEAR: f64 = 1.3;
/// Points beside a lemon's pole, 4 to 12 zones outside it, whose rays graze it on the way: the
/// disc's centre and radius, and the point from the axis, up it and round it.
const GRAZED_FROM = [_]struct { major: f64, r: f64, rho: f64, y: f64, turn: f64 }{
    .{ .major = -0.9999, .r = 1, .rho = 0.00005072367465495571, .y = 0.013474996143257952, .turn = 2.6607863655440007 },
    .{ .major = -99.99, .r = 100, .rho = 0.00011480671427541621, .y = 1.4136512503023742, .turn = 2.1972593266183984 },
    .{ .major = -99.99, .r = 100, .rho = 0.00012255270788667357, .y = 1.4139368857031305, .turn = 2.4240067242828 },
    .{ .major = -99.99, .r = 100, .rho = 0.00010042118863960342, .y = 1.413422749493295, .turn = 2.5034258448470674 },
    .{ .major = -9.99, .r = 10, .rho = 0.00011543354834041752, .y = 0.4467645194171895, .turn = 2.505821942997305 },
    .{ .major = -9.99, .r = 10, .rho = 0.00011542095424993093, .y = 0.44680730709908895, .turn = 2.4924930342186613 },
};

/// The thin lenses of the test of a point between two leaning walls: their arcs' radii, and
/// the point inside each no ray of which was left to ask.
const LENS_RADII = [_]f64{ 50, 500, 5000 };
const LENS_INSIDE = [_]Vec3{
    .{ -0.00029979579381355487, -0.0008071839290645275, 0.0006129953055233876 },
    .{ -0.0004959294247177029, -0.0000056857255190710715, -0.00017110150254989672 },
    .{ 0.00012328876208161032, 0.0000029631136623277957, -0.0007698176726032496 },
};

/// How far over the flat side a ray runs level with it, in zones (find pd); how far from the
/// boundary a point must be, in zones, for the crossings before it to say its side.
const LEVELS = [_]f64{ -3, -1.9, -1.1, -0.9, -0.5, 0, 0.5, 0.9, 1.1, 3 };
const LEVEL_CLEAR: f64 = 1.02;
/// A block 30 long and 10 high, open from the top in the middle third or in two places, and open
/// from both sides at one place.
const SLOTTED = [_][]const Vec2{
    &.{ .{ 0, 0 }, .{ 30, 0 }, .{ 30, 10 }, .{ 20, 10 }, .{ 20, 5 }, .{ 10, 5 }, .{ 10, 10 }, .{ 0, 10 } },
    &.{ .{ 0, 0 }, .{ 30, 0 }, .{ 30, 10 }, .{ 25, 10 }, .{ 25, 5 }, .{ 20, 5 }, .{ 20, 10 }, .{ 10, 10 }, .{ 10, 5 }, .{ 5, 5 }, .{ 5, 10 }, .{ 0, 10 } },
    &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 12, 4 }, .{ 20, 0 }, .{ 30, 0 }, .{ 30, 10 }, .{ 20, 10 }, .{ 12, 6 }, .{ 10, 10 }, .{ 0, 10 } },
};
/// Where those rays start and end along the block.
const LEVEL_SPANS = [_][2]f64{ .{ -5, 35 }, .{ -5, 27 }, .{ 3, 27 }, .{ 3, 35 }, .{ -5, 12 }, .{ 11, 35 } };
/// The depths in zones a ray goes in at, by an edge or a seam, and leaves at through a flat end:
/// half their sum, its depth halfway, is within a zone or just it, and the depth it leaves at is
/// not.
const SLANTS = [_][2]f64{ .{ 0, 1.9 }, .{ 0, 2 }, .{ 0.5, 1.4 }, .{ -0.5, 2.3 }, .{ 0.9, 1.05 }, .{ -0.9, 1.5 } };

/// How far from a solid's edge or corner a point beside it is asked, in zones, and the ways off
/// a square edge into its open quarter, as shares of straight out over straight up.
const CORNER_OFF = [_]f64{ 0.9, 0.98, 1.02, 1.1, 1.3, 1.4, 2 };
const CORNER_WAYS = [_]f64{ 0.2, 0.5, 1, 2, 5 };

/// How far off an edge, in zones, a ray along it starts and ends: within the zone halfway, past it
/// at the end, and nearer than it to the planes of the edge's faces all the way.
const EDGE_LEAVES = [_][2]f64{ .{ 0, 1.3 }, .{ 0.5, 1.3 }, .{ 0.6, 1.2 }, .{ 0.8, 1.15 } };

/// A boolean of two boxes, the second turned.
const Lifted = struct {
    size: [2]Vec3,
    at: [2]Vec3,
    axis: Vec3,
    angle: f64,
    op: pipeline.Op,

    /// Where box `i` is put.
    fn put(case: Lifted, i: usize) mat.Affine {
        return mat.Affine.translate(case.at[i]).compose(&mat.Affine.rotate(case.axis, if (i == 0) 0 else case.angle));
    }

    fn made(case: Lifted, diag: *Diagnostics) !Body {
        var operands: [2]Body = undefined;
        var n: usize = 0;
        defer for (operands[0..n]) |*b| b.deinit();
        for (case.size, 0..) |size, i| {
            var box = try primitives.box(testing.allocator, tol, size[0], size[1], size[2], false, diag);
            defer box.deinit();
            operands[i] = try transform.transform(testing.allocator, &box, &case.put(i), .{}, diag);
            n += 1;
        }
        return pipeline.boolean(testing.allocator, &operands[0], &operands[1], case.op, .{}, diag, null);
    }

    /// Whether `p` is in it, by the boxes themselves; null near a wall of one.
    fn holds(case: Lifted, p: Vec3) ?bool {
        var in: [2]bool = undefined;
        for (&in, case.size, 0..) |*has, l, i| {
            const q = case.put(i).inverse().?.point(p);
            var off = -std.math.inf(f64);
            for (q, l) |x, side| off = @max(off, @max(-x, x - side));
            if (@abs(off) < LIFTED_CLEAR * tol.zone) return null;
            has.* = off < 0;
        }
        return switch (case.op) {
            .@"union" => in[0] or in[1],
            .intersection => in[0] and in[1],
            .difference => in[0] and !in[1],
        };
    }
};

/// Two boxes whose boolean lifts edges off its faces, up to the intersection tolerance (D28): the
/// second leaning on the first's side by up to 0.8° or flush with it to a zone or two, as a probe of
/// 3,000 pairs drew the five that rays about them were read worst at.
const LIFTED = [_]Lifted{
    .{ .size = .{ .{ 3, 2, 1 }, .{ 3, 2, 4 } }, .at = .{ .{ 1.4e-5, -1.4e-5, 0.99999 }, .{ -2e-5, 1.000019, 1.999975 } }, .axis = vec.Y3, .angle = 0.014142253476507214, .op = .intersection },
    .{ .size = .{ .{ 2, 1, 3 }, .{ 1, 3, 4 } }, .at = .{ .{ 0, 2.00002, 1e-5 }, .{ 0, -2e-5, 2.000005 } }, .axis = vec.Y3, .angle = 1e-5, .op = .@"union" },
    .{ .size = .{ .{ 3, 2, 3 }, .{ 1, 3, 1 } }, .at = .{ .{ 1.4e-5, -1e-5, 0 }, .{ 0.999975, 1.999975, 0 } }, .axis = vec.Z3, .angle = 1e-3, .op = .@"union" },
    .{ .size = .{ .{ 4, 4, 2 }, .{ 2, 1, 1 } }, .at = .{ .{ 1.99999, 1.00002, 1 }, .{ 4e-5, 0, 2 } }, .axis = .{ 0.36, 0.48, 0.8 }, .angle = 1e-6, .op = .difference },
    .{ .size = .{ .{ 1, 3, 2 }, .{ 1, 4, 2 } }, .at = .{ .{ 1.00004, 0.999986, 1.00004 }, .{ 1e-5, 2.000019, -1e-5 } }, .axis = vec.Y3, .angle = 1e-5, .op = .difference },
};
/// Points before and behind such an edge, in zones: so far beside it, and so far off along a face's
/// normal, where the first ray, to the foot, passes the edge within a few zones.
const LIFTED_FOOT_BESIDE = [_]f64{ -3, -2.5, -2, -1.75, -1.5, -1.25, -1.1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3 };
const LIFTED_FOOT_OFF = [_]f64{ -1000, -40, -5, 5, 40, 1000 };

/// Single rays about other such edges, as the probe drew them: each read wrong by a variant of the
/// rules about a lifted edge until its two sides were read as one boundary (`in_face.drawnSide`).
const LIFTED_RAYS = [_]struct { of: Lifted, from: Vec3, to: Vec3 }{
    .{
        .of = .{ .size = .{ .{ 4, 1, 2 }, .{ 2, 1, 1 } }, .at = .{ .{ 1.99998, 1.00004, 0.99999 }, .{ 2.000019, 0.999975, 0.99998 } }, .axis = vec.Y3, .angle = 1e-5, .op = .@"union" },
        .from = .{ 1.9988096154648776, 1.6512976049906574, 0.9999571329606775 },
        .to = .{ 2.0035550710042225, 1.6519391928433091, 1.0000935004648683 },
    },
    .{
        .of = .{ .size = .{ .{ 2, 2, 3 }, .{ 1, 3, 3 } }, .at = .{ .{ 1e-5, 2, 1.9e-5 }, .{ 1.4e-5, 2.000019, 1.999995 } }, .axis = .{ 0.36, 0.48, 0.8 }, .angle = 1e-5, .op = .difference },
        .from = .{ -0.031064948093357227, 2.000073051660483, 2.486666673069349 },
        .to = .{ 0.011713742835518898, 1.9999920508697981, 2.5316094160455114 },
    },
    .{
        .of = .{ .size = .{ .{ 1, 1, 2 }, .{ 1, 4, 2 } }, .at = .{ .{ 2e-5, 1.00004, 0.999975 }, .{ 0.999975, 1.00001, 0.99999 } }, .axis = vec.Z3, .angle = 1e-3, .op = .@"union" },
        .from = .{ -0.008924697911538357, 1.3394930869393944, 0.999989030716195 },
        .to = .{ 1.6254730330257576, 4.27910346380807, 0.9999834269465264 },
    },
    .{
        .of = .{ .size = .{ .{ 2, 1, 4 }, .{ 3, 2, 2 } }, .at = .{ .{ 0.99998, -4e-5, 1.999975 }, .{ -2e-5, -4e-5, -1.9e-5 } }, .axis = vec.Z3, .angle = 0.014142253476507214, .op = .@"union" },
        .from = .{ 2.9788080160827715, 1.0175690189320197, 1.9999810079501266 },
        .to = .{ 2.9924075433466553, 0.9981332046879474, 1.9999764959923036 },
    },
};
/// Rays about a lifted edge: where along it, how far beside it and over it in zones, how steep.
const LIFTED_ALONG = [_]f64{ 0.13, 0.71 };
const LIFTED_BESIDE = [_]f64{ -4, -1.4, 0, 0.5, 1.9 };
const LIFTED_OVER = [_]f64{ -1.4, 0, 0.5, 2.5 };
const LIFTED_STEEP = [_]f64{ -0.3, 1e-5, 3e-3, 0.05, 1 };
/// How far from every wall of the two boxes, in zones, a point must be for them to say its side:
/// past the lift and the zone both.
const LIFTED_CLEAR: f64 = 3.2;
/// How far before the edge a ray starts, and how near the edge it is not judged.
const LIFTED_BEFORE: f64 = 0.03;
const LIFTED_SLIVER: f64 = 2e-3;

/// Rays through the strip between a lifted edge and the side a face is drawn with there: how far off
/// the face's plane the edge is at least, in zones; where along the edge and what share across the
/// strip; the ways, as shares across the edge, square to the face and along the edge; how far
/// either side of the strip they run, and how near it they meet the boundary, but for one level
/// with the face.
const STRIP_LIFT: f64 = 1.2;
const STRIP_ALONG = [_]f64{0.62};
const STRIP_ACROSS = [_]f64{ 0.4, 0.55, 1 };
const STRIP_WAYS = [_]Vec3{ .{ 1, 0, 0 }, .{ 1, -0.01, 0.3 }, .{ 1, 0.4, 0 }, .{ 0.3, 1, -0.5 } };
const STRIP_RUN: f64 = 0.03;
const STRIP_NEAR: f64 = 2e-3;
const STRIP_LEVEL: f64 = 0.1;

/// A slot this many zones wide, and points in its middle this many zones under its mouth.
const MOUTH_ZONES = [_]f64{ 2.005, 2.04, 2.2 };
const MOUTH_UNDER = [_]f64{ -0.2, 0, 0.1, 0.5, 0.9, 1.2 };

/// Cones about as flat as they are tall, by height and radius, and how far off their tips points lie.
const TIP_CONES = [_][2]f64{ .{ 1, 1.0001 }, .{ 1, 3 }, .{ 0.5, 1 } };
const TIP_ZONES = [_]f64{ 1.002, 1.02, 1.04, 1.2 };

/// How far before the flat end it goes in: so near that a round wall's own bow is nothing. Several,
/// for a depth halfway of just the zone is on either side of it by rounding.
const SLANT_RUNS = [_]f64{ 1e-3, 9e-4, 8e-4, 7e-4, 6e-4, 5e-4, 4e-4, 3e-4 };

/// A body with its face index, for the queries.
const Indexed = struct {
    body: Body,
    index: FaceIndex,
    diag: Diagnostics,

    fn of(body: Body) !Indexed {
        var self: Indexed = .{ .body = body, .index = undefined, .diag = Diagnostics.init(testing.allocator) };
        self.index = try FaceIndex.build(testing.allocator, &self.body, &self.diag);
        return self;
    }

    fn deinit(self: *Indexed) void {
        self.index.deinit(testing.allocator);
        self.body.deinit();
        self.diag.deinit();
    }

    fn place(self: *Indexed, p: Vec3) !point_in_body.Place {
        return point_in_body.classify(testing.allocator, &self.body, &self.index, p, .{}, &self.diag);
    }

    fn cast(self: *Indexed, o: Vec3, e: Vec3) ![]raycast.Hit {
        return raycast.cast(testing.allocator, &self.body, &self.index, o, e, .{}, &self.diag);
    }

    /// The crossings along the segment sum to the change in containment, for ends off the
    /// boundary.
    fn expectConsistent(self: *Indexed, o: Vec3, e: Vec3) !void {
        const start = try self.place(o);
        const end = try self.place(e);
        if (start == .boundary or end == .boundary) return;
        const hits = try self.cast(o, e);
        defer testing.allocator.free(hits);
        var sum: i32 = 0;
        var last: f64 = -1;
        for (hits) |h| {
            sum += h.crossing;
            try testing.expect(h.t >= last);
            last = h.t;
        }
        const want: i32 = @as(i32, @intFromBool(end == .inside)) - @intFromBool(start == .inside);
        errdefer std.debug.print("segment {any} → {any}: crossings {d}, containment {s} → {s}\n", .{ o, e, sum, @tagName(start), @tagName(end) });
        try testing.expectEqual(want, sum);
    }
};

fn makeBox() !Indexed {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    return Indexed.of(try primitives.box(testing.allocator, tol, 10, 10, 10, false, &diag));
}

fn expectHits(hits: []const raycast.Hit, want_t: []const f64, want_crossing: []const i32) !void {
    errdefer for (hits) |h| std.debug.print("hit t {d} crossing {d} normal {any}\n", .{ h.t, h.crossing, h.normal });
    try testing.expectEqual(want_t.len, hits.len);
    for (hits, want_t, want_crossing) |h, t, c| {
        try testing.expectApproxEqAbs(t, h.t, CLOSE);
        try testing.expectEqual(c, h.crossing);
    }
}

test "in_face: a box's top face holds its middle, not a point past it, and its edges are its boundary" {
    var box = try makeBox();
    defer box.deinit();
    // The top face: the one whose outward normal is +z
    var top: ?types.FaceIndex = null;
    for (box.index.faces) |f| {
        const n = in_face.outwardNormal(&box.body, f, in_face.uvOf(&box.body, f, .{ 5, 5, 10 }));
        if (n[2] > 0.5) top = f;
    }
    const f = top.?;
    const middle: Vec3 = .{ 5, 5, 10 };
    try testing.expectEqual(in_face.Place.inside, try in_face.classify(&box.body, f, middle, in_face.uvOf(&box.body, f, middle), tol.zone, &box.diag));
    const past: Vec3 = .{ 15, 5, 10 };
    try testing.expectEqual(in_face.Place.outside, try in_face.classify(&box.body, f, past, in_face.uvOf(&box.body, f, past), tol.zone, &box.diag));
    const on_edge: Vec3 = .{ 10, 5, 10 };
    try testing.expectEqual(in_face.Place.boundary, try in_face.classify(&box.body, f, on_edge, in_face.uvOf(&box.body, f, on_edge), tol.zone, &box.diag));
    const near_edge: Vec3 = .{ 10 - 2e-5, 5, 10 };
    try testing.expectEqual(in_face.Place.inside, try in_face.classify(&box.body, f, near_edge, in_face.uvOf(&box.body, f, near_edge), tol.zone, &box.diag));
}

test "point in body: a box's inside, outside, faces, edges and corners, under its zone" {
    var box = try makeBox();
    defer box.deinit();
    try testing.expectEqual(point_in_body.Place.inside, try box.place(.{ 5, 5, 5 }));
    try testing.expectEqual(point_in_body.Place.inside, try box.place(.{ 0.001, 9.999, 0.001 }));
    try testing.expectEqual(point_in_body.Place.outside, try box.place(.{ -0.001, 5, 5 }));
    try testing.expectEqual(point_in_body.Place.outside, try box.place(.{ 15, 5, 5 }));
    try testing.expectEqual(point_in_body.Place.outside, try box.place(.{ 1e9, 1e9, 1e9 }));
    try testing.expectEqual(point_in_body.Place.boundary, try box.place(.{ 10, 5, 5 }));
    try testing.expectEqual(point_in_body.Place.boundary, try box.place(.{ 10 + 5e-6, 5, 5 }));
    try testing.expectEqual(point_in_body.Place.boundary, try box.place(.{ 10, 10, 5 }));
    try testing.expectEqual(point_in_body.Place.boundary, try box.place(.{ 0, 0, 0 }));
    // A point level with an edge, off the box: the foot rays would graze the edge
    try testing.expectEqual(point_in_body.Place.outside, try box.place(.{ 12, 12, 5 }));
    try testing.expectEqual(point_in_body.Place.outside, try box.place(.{ 12, 12, 12 }));
}

test "ray cast: a box crossed, left from inside, grazed at a corner and an edge, and entered through an edge" {
    var box = try makeBox();
    defer box.deinit();
    // Through the top and the bottom
    const through = try box.cast(.{ 5, 5, 20 }, .{ 5, 5, -10 });
    defer testing.allocator.free(through);
    try expectHits(through, &.{ 10, 20 }, &.{ 1, -1 });
    try testing.expectEqual(Vec3{ 0, 0, 1 }, through[0].normal);
    try testing.expectEqual(Vec3{ 0, 0, -1 }, through[1].normal);
    try testing.expectEqual(Vec3{ 5, 5, 10 }, through[0].point);
    // From inside, only the way out
    const out = try box.cast(.{ 5, 5, 5 }, .{ 5, 5, 15 });
    defer testing.allocator.free(out);
    try expectHits(out, &.{5}, &.{-1});
    // A corner touched from outside (the mesh engine's test): in and out at once
    const corner = try box.cast(.{ -5, -5, 5 }, .{ 5, 5, 15 });
    defer testing.allocator.free(corner);
    try expectHits(corner, &.{ @sqrt(75.0), @sqrt(75.0) }, &.{ 1, -1 });
    // An edge grazed from outside (the line x − z = −10 at y = 5 touches the box along
    // the edge x = 0, z = 10 only): in and out at once
    const edge = try box.cast(.{ -5, 5, 5 }, .{ 5, 5, 15 });
    defer testing.allocator.free(edge);
    try expectHits(edge, &.{ @sqrt(50.0), @sqrt(50.0) }, &.{ 1, -1 });
    // Into the box through an edge, out through the opposite edge (the diagonal of the
    // square section at y = 5)
    const across = try box.cast(.{ -5, 5, -5 }, .{ 15, 5, 15 });
    defer testing.allocator.free(across);
    try expectHits(across, &.{ @sqrt(50.0), @sqrt(450.0) }, &.{ 1, -1 });
    // In through the bottom at (5, 6, 0), out through the edge y = z = 10 at (5, 10, 10)
    const out_edge = try box.cast(.{ 5, 4, -5 }, .{ 5, 12, 15 });
    defer testing.allocator.free(out_edge);
    const span = @sqrt(8.0 * 8.0 + 20.0 * 20.0);
    try expectHits(out_edge, &.{ 0.25 * span, 0.75 * span }, &.{ 1, -1 });
    // Missing it
    const miss = try box.cast(.{ 20, 20, 20 }, .{ 30, 20, 20 });
    defer testing.allocator.free(miss);
    try testing.expectEqual(@as(usize, 0), miss.len);
}

test "ray cast: through the line two solids touch along, out of one before into the other" {
    // The bow tie's prisms touch along x = y = 1: a ray along y = 1 leaves the first
    // solid and enters the second there, which a touch from outside would order the other way
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var bow = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } }, &diag);
    defer bow.deinit();
    var prisms = try Indexed.of(try sweep.extrude(testing.allocator, &bow, .{ 0, 0, 3 }, .{}, &diag));
    defer prisms.deinit();
    const hits = try prisms.cast(.{ -1, 1, 1.5 }, .{ 3, 1, 1.5 });
    defer testing.allocator.free(hits);
    try expectHits(hits, &.{ 1, 2, 2, 3 }, &.{ 1, -1, 1, -1 });
    try prisms.expectConsistent(.{ -1, 1, 1.5 }, .{ 3, 1, 1.5 });
}

test "ray cast: past the line two solids touch along, within the zone, at a shallow angle to a face there: out of one and into the other" {
    // The bow tie's prisms again, a ray a few millionths from x = y = 1 at 5° to 15° from
    // a diagonal: it meets the face along that diagonal, near the line, more than the zone
    // from the other faces there, so two places, the side sampled halfway between them
    // within the zone of the faces (on the boundary, so in). The one beside the line was
    // taken for a touch from outside, the count went above one, and below nothing at the
    // second solid's far side (the locus fuzzer, 2026-11-18: a ray 3.3e-6 from where an
    // intersection's two regions touched, at 13° to one's edge). Where the segment stays on
    // the boundary between places they are one place: out of one solid and into the other
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var bow = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } }, &diag);
    defer bow.deinit();
    var prisms = try Indexed.of(try sweep.extrude(testing.allocator, &bow, .{ 0, 0, 3 }, .{}, &diag));
    defer prisms.deinit();
    for ([_]f64{ 30, 35, 40 }) |degrees| for ([_]f64{ -7e-6, -4e-6, -2e-6, 2e-6, 4e-6, 7e-6 }) |offset| {
        const a = degrees * PI / 180;
        const u: Vec3 = .{ @cos(a), @sin(a), 0 };
        const p: Vec3 = .{ 1 - offset * @sin(a), 1 + offset * @cos(a), 1.5 };
        const o = vec.addScaled(p, u, -2);
        const e = vec.addScaled(p, u, 2);
        const hits = try prisms.cast(o, e);
        defer testing.allocator.free(hits);
        errdefer std.debug.print("at {d}°, {d} off the line\n", .{ degrees, offset });
        var count: i32 = 0;
        for (hits) |h| {
            count += h.crossing;
            try testing.expect(count == 0 or count == 1);
        }
        try testing.expectEqual(@as(usize, 4), hits.len);
        for (hits, [_]i32{ 1, -1, 1, -1 }) |h, c| try testing.expectEqual(c, h.crossing);
        try prisms.expectConsistent(o, e);
    };
}

test "ray cast: past the line two solids touch along, within the zone, nearly along a face: a clean exit beside the line is out, not a touch" {
    // A bow tie whose lobes reach φ = 60° to 75° either side of y = 0, touching along
    // x = 1, y = 0 (mirrored across y = 0), and a ray at β = 4° to 12° to one of its
    // faces' lines, a few millionths off the line, either way along: it passes the line
    // within the zone and, on, leaves the first lobe through the steeper face (d·cot of
    // its angle along, more than the zone: one place with the line) and enters the second
    // through the shallow one (d·cot β along), the two lobes within the zone of each other
    // between. The side after the first place, sampled there, read on the boundary, so
    // in, and the place was taken for a touch from outside: the count went to two (the
    // locus fuzzer's find hj, 2026-12-04: a sketch chain's two rings extruded, a ray
    // 8.7e-6 off where they touched, at 8.7° and 40° to their faces). A clean crossing
    // ending the place says the side past it
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]f64{ 60, 70, 75 }) |phi| for ([_]f64{ 1, -1 }) |mirror| {
        const s = @tan(phi * PI / 180);
        var bow = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, -s * mirror }, .{ 2, s * mirror }, .{ 2, -s * mirror }, .{ 0, s * mirror } }, &diag);
        defer bow.deinit();
        var prisms = try Indexed.of(try sweep.extrude(testing.allocator, &bow, .{ 0, 0, 3 }, .{}, &diag));
        defer prisms.deinit();
        for ([_]f64{ 4, 8, 12 }) |beta| for ([_]f64{ 1, -1 }) |side| for ([_]f64{ -9e-6, -7e-6, -4e-6, -2e-6, 2e-6, 4e-6, 7e-6, 9e-6 }) |offset| for ([_]f64{ 1, -1 }) |way| {
            const a = side * (phi - beta) * PI / 180;
            const u: Vec3 = .{ way * @cos(a), way * @sin(a), 0 };
            const p: Vec3 = .{ 1 - offset * @sin(a), offset * @cos(a), 1.5 };
            const o = vec.addScaled(p, u, -4);
            const e = vec.addScaled(p, u, 4);
            const hits = try prisms.cast(o, e);
            defer testing.allocator.free(hits);
            errdefer {
                std.debug.print("φ {d}°, mirror {d}, β {d}°, side {d}, {d} off the line, way {d}:", .{ phi, mirror, beta, side, offset, way });
                for (hits) |h| std.debug.print(" ({d}, {d})", .{ h.t, h.crossing });
                std.debug.print("\n", .{});
            }
            var count: i32 = 0;
            for (hits) |h| {
                count += h.crossing;
                try testing.expect(count == 0 or count == 1);
            }
            try testing.expectEqual(@as(i32, 0), count);
            try prisms.expectConsistent(o, e);
        };
    };
}

test "ray cast and containment: a cylinder across, along its axis, tangent; a cone; a sphere; a torus through its hole" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var cyl = try Indexed.of(try primitives.cylinder(testing.allocator, tol, 3, 5, false, &diag));
    defer cyl.deinit();
    const across = try cyl.cast(.{ -10, 0, 2 }, .{ 10, 0, 2 });
    defer testing.allocator.free(across);
    try expectHits(across, &.{ 7, 13 }, &.{ 1, -1 });
    try testing.expectApproxEqAbs(@as(f64, -1), across[0].normal[0], CLOSE);
    // Through the seam's line (x = 3 at the side, where the half faces meet) at y = 0
    const along = try cyl.cast(.{ 1, 1, -5 }, .{ 1, 1, 10 });
    defer testing.allocator.free(along);
    try expectHits(along, &.{ 5, 10 }, &.{ 1, -1 });
    // Tangent to the side at x = 3: a touch
    const tangent = try cyl.cast(.{ 3, -10, 2 }, .{ 3, 10, 2 });
    defer testing.allocator.free(tangent);
    try expectHits(tangent, &.{ 10, 10 }, &.{ 1, -1 });
    try testing.expectEqual(point_in_body.Place.inside, try cyl.place(.{ 0, 0, 2.5 }));
    try testing.expectEqual(point_in_body.Place.outside, try cyl.place(.{ 2.9, 2.9, 2.5 }));
    try testing.expectEqual(point_in_body.Place.boundary, try cyl.place(.{ 3, 0, 2.5 }));
    try testing.expectEqual(point_in_body.Place.boundary, try cyl.place(.{ 0, 3, 0 }));

    var cone = try Indexed.of(try primitives.cone(testing.allocator, tol, 3, 0, 6, false, &diag));
    defer cone.deinit();
    // Across at half height, where the radius is 1.5
    const cone_hits = try cone.cast(.{ -10, 0, 3 }, .{ 10, 0, 3 });
    defer testing.allocator.free(cone_hits);
    try expectHits(cone_hits, &.{ 8.5, 11.5 }, &.{ 1, -1 });
    try testing.expectEqual(point_in_body.Place.inside, try cone.place(.{ 0, 0, 5.9 }));
    try testing.expectEqual(point_in_body.Place.outside, try cone.place(.{ 0, 0, 6.1 }));
    try testing.expectEqual(point_in_body.Place.boundary, try cone.place(.{ 0, 0, 6 }));

    var ball = try Indexed.of(try primitives.sphere(testing.allocator, tol, 3, &diag));
    defer ball.deinit();
    const centre_line = try ball.cast(.{ 0, 0, -10 }, .{ 0, 0, 10 });
    defer testing.allocator.free(centre_line);
    try expectHits(centre_line, &.{ 7, 13 }, &.{ 1, -1 });
    const skew = try ball.cast(.{ -10, 1, 2 }, .{ 10, 1, 2 });
    defer testing.allocator.free(skew);
    try expectHits(skew, &.{ 10 - 2, 10 + 2 }, &.{ 1, -1 });
    for (skew) |h| try testing.expectApproxEqAbs(@as(f64, 1), vec.dot(h.normal, vec.scale(h.point, 1.0 / 3.0)), CLOSE);

    var ring = try Indexed.of(try primitives.torus(testing.allocator, tol, 5, 1, &diag));
    defer ring.deinit();
    const through = try ring.cast(.{ -10, 0, 0 }, .{ 10, 0, 0 });
    defer testing.allocator.free(through);
    try expectHits(through, &.{ 4, 6, 14, 16 }, &.{ 1, -1, 1, -1 });
    try testing.expectEqual(point_in_body.Place.outside, try ring.place(.{ 0, 0, 0 }));
    try testing.expectEqual(point_in_body.Place.inside, try ring.place(.{ 5, 0, 0.5 }));
    try testing.expectEqual(point_in_body.Place.outside, try ring.place(.{ 5, 0, 1.5 }));
    // Tangent to the top of the tube: a touch
    const over = try ring.cast(.{ 5, -10, 1 }, .{ 5, 10, 1 });
    defer testing.allocator.free(over);
    try expectHits(over, &.{ 10, 10 }, &.{ 1, -1 });
}

test "edge pass: a segment within the zone of a cylinder's rim, parallel to the rim's chord, passes it; one beyond the zone does not" {
    // The one decision of a ray passing an edge (`raycast.edgePass`): bounded by halving
    // the arc, each piece within Δt²·r/8 of its chord. Alternating projection from the
    // segment's point nearest the chord creeps along the rim about 1.4% a round, still some
    // 0.03 off it after its 16 rounds: the segment, 5.7e-6 from the rim, kept clear by its
    // measure. Turned about z, so the chord lies every way to the segment
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var cyl = try Indexed.of(try primitives.cylinder(testing.allocator, tol, 3, 5, false, &diag));
    defer cyl.deinit();
    const body = &cyl.body;
    for ([_]f64{ 0, 0.3, PI / 2.0, 2.0, PI, 4.5 }) |angle| {
        errdefer std.debug.print("turned {d}\n", .{angle});
        const c = @cos(angle);
        const s = @sin(angle);
        for ([_]struct { off: f64, passes: bool }{ .{ .off = 4e-6, .passes = true }, .{ .off = 7.5e-6, .passes = false } }) |case| {
            const r = 3 + case.off;
            const a: Vec3 = .{ r * c + 0.5 * s, r * s - 0.5 * c, 5 + case.off };
            const b: Vec3 = .{ r * c - 0.5 * s, r * s + 0.5 * c, 5 + case.off };
            var found: ?Vec3 = null;
            for (body.edges.items, 0..) |edge, e| {
                if (edge.flags.tombstone or body.geometry.curve(edge.curve) != .circle) continue;
                if (body.point(edge.start)[2] < 5 - CLOSE) continue;
                found = found orelse raycast.edgePass(body, body.loop(body.coedge(edge.coedge).loop).face, types.EdgeIndex.of(@intCast(e)), a, b, tol.zone);
            }
            try testing.expectEqual(case.passes, found != null);
            if (found) |p| try testing.expectApproxEqAbs(@as(f64, 0), vec.distance(p, .{ r * c, r * s, 5 + case.off }), 1e-6);
        }
    }
}

test "edge pass: a circle or an ellipse is passed within the zone and not beyond it, at its nearest place, however small it is (find ov)" {
    // Tangent beside the rim, square to its plane beside it, and along its axis asked at a zone
    // over its radius: there every piece of the rim is as near, and halving asked them all
    for ([_]f64{ 1.1e-5, 4e-5, 1e-3, 1, 1e3 }) |r| for ([_]f64{ 1, 0.6 }) |share| for ([_]f64{ 0.3, PI, 5 }) |t| {
        // A place of the rim, and the ways from it in its plane: out, square to the curve, and along
        const curve: curves.Ellipse = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .a = r, .b = r * share };
        const on = curve.eval(t);
        const along = vec.normalized(curve.sample(t).d1).?;
        const out = vec.cross(along, vec.Z3);
        if (r * share < 3 * tol.zone and share < 1) continue;
        errdefer std.debug.print("semi-axes {d} and {d}, at {d}\n", .{ r, r * share, t });
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var disc = try test_bodies.ellipseDisc(testing.allocator, tol, vec.X3, vec.Y3, r, r * share, 0.7, PI, &diag);
        defer disc.deinit();
        for ([_]f64{ 0, 0.5, 0.999, 1.001, 1.5 }) |zones| for ([_]Vec3{ along, vec.Z3 }) |way| {
            errdefer std.debug.print("{d} zones off, along {any}\n", .{ zones, way });
            const at = vec.addScaled(on, out, zones * tol.zone);
            const found = passOf(&disc, vec.addScaled(at, way, -2), vec.addScaled(at, way, 3), tol.zone);
            try testing.expectEqual(zones <= 1, found != null);
            // Where it runs beside the rim, the place is good to where the distance is told apart
            if (found) |p| try testing.expectApproxEqAbs(@as(f64, 0), vec.distance(p, at), if (way[2] == 1) 1e-12 * (1 + r) else 1e-3 * @max(r, tol.zone));
        };
        if (share < 1) continue;
        try testing.expectEqual(null, passOf(&disc, .{ 0, 0, -2 }, .{ 0, 0, 3 }, r * (1 - 1e-6)));
        const axis = passOf(&disc, .{ 0, 0, -2 }, .{ 0, 0, 3 }, r * (1 + 1e-6)).?;
        try testing.expectApproxEqAbs(@as(f64, 0), vec.length(axis), 1e-12);
    };
}

/// Where the segment from `a` to `b` passes the nearer of a sheet's edges it comes within `zone` of, if any.
fn passOf(body: *const Body, a: Vec3, b: Vec3, zone: f64) ?Vec3 {
    var best: ?Vec3 = null;
    for (body.edges.items, 0..) |_, e| {
        const p = raycast.edgePass(body, types.FaceIndex.of(0), types.EdgeIndex.of(@intCast(e)), a, b, zone) orelse continue;
        const middle = vec.lerp(a, b, 0.4);
        if (best == null or vec.distance(p, middle) < vec.distance(best.?, middle)) best = p;
    }
    return best;
}

test "ray cast: a curved face touched inside it, another place beside, is a touch: its sides are halfway to the neighbours and the segment's ends" {
    // The locus fuzzer's find (the nightly of 2026-11-16, run 43816774581): a horizontal
    // ray exactly tangent to an extruded arc's side inside the face, and an edge 0.55 on.
    // The side towards the ray's origin was sampled 16 zones from the touch, which along a
    // tangent is within the zone of the surface for √(2·r·zone) (5.9e-3 there): on the
    // boundary, so in, and the touch counted as an exit. Here a ray over the top of a
    // torus's tube, through its hole on the diagonal, touches the tube twice, each touch
    // the other's neighbour on one side and the segment's end on the other
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var ring = try Indexed.of(try primitives.torus(testing.allocator, tol, 5, 1, &diag));
    defer ring.deinit();
    const over = try ring.cast(.{ -8, -8, 1 }, .{ 8, 8, 1 });
    defer testing.allocator.free(over);
    const half = 8 * @sqrt(2.0);
    try expectHits(over, &.{ half - 5, half - 5, half + 5, half + 5 }, &.{ 1, -1, 1, -1 });
}

test "ray cast and containment: a plate with a hole, a stadium slab, free-form faces" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]Vec2{ .{ 4, 4 }, .{ 4, 6 }, .{ 6, 6 }, .{ 6, 4 } };
    var sheet = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
    defer sheet.deinit();
    var plate = try Indexed.of(try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 2 }, .{}, &diag));
    defer plate.deinit();
    const hole = try plate.cast(.{ 5, 5, -5 }, .{ 5, 5, 5 });
    defer testing.allocator.free(hole);
    try testing.expectEqual(@as(usize, 0), hole.len);
    try testing.expectEqual(point_in_body.Place.outside, try plate.place(.{ 5, 5, 1 }));
    try testing.expectEqual(point_in_body.Place.inside, try plate.place(.{ 2, 5, 1 }));

    const Arc = primitives.OutlineArc;
    const stadium = [_]primitives.OutlineEdge{
        .{ .a = .{ -2, -1 }, .b = .{ 2, -1 } },
        .{ .a = .{ 2, -1 }, .b = .{ 2, 1 }, .arc = Arc{ .c = .{ 2, 0 }, .r = 1, .ccw = true } },
        .{ .a = .{ 2, 1 }, .b = .{ -2, 1 } },
        .{ .a = .{ -2, 1 }, .b = .{ -2, -1 }, .arc = Arc{ .c = .{ -2, 0 }, .r = 1, .ccw = true } },
    };
    var slot = try primitives.outlines(testing.allocator, tol, &.{&stadium}, &diag);
    defer slot.deinit();
    var slab = try Indexed.of(try sweep.extrude(testing.allocator, &slot, .{ 0, 0, 2 }, .{}, &diag));
    defer slab.deinit();
    // Down through the round end, where the slot is 0.6 wide at x = 2.8
    const end = try slab.cast(.{ 10, 0.3, 1 }, .{ -10, 0.3, 1 });
    defer testing.allocator.free(end);
    const x_end = 2 + @sqrt(1 - 0.09);
    try expectHits(end, &.{ 10 - x_end, 10 + x_end }, &.{ 1, -1 });
    try testing.expectEqual(point_in_body.Place.inside, try slab.place(.{ 2.7, 0.5, 1 }));
    try testing.expectEqual(point_in_body.Place.outside, try slab.place(.{ 2.8, 0.7, 1 }));

    // An extrusion surface: the square with a half-ellipse side (centre (2, 1.5), 0.8 by
    // 1.5) extruded 4 up
    var ellipse_sheet = try test_bodies.ellipseSheet(testing.allocator, tol, &diag);
    defer ellipse_sheet.deinit();
    var lens = try Indexed.of(try sweep.extrude(testing.allocator, &ellipse_sheet, .{ 0, 0, 4 }, .{}, &diag));
    defer lens.deinit();
    const bulge = try lens.cast(.{ 10, 1.5, 2 }, .{ -10, 1.5, 2 });
    defer testing.allocator.free(bulge);
    try expectHits(bulge, &.{ 10 - 2.8, 10 }, &.{ 1, -1 });
    try testing.expectApproxEqAbs(@as(f64, 1), bulge[0].normal[0], CLOSE);
    const y = 2.5;
    const x_ellipse = 2 + 0.8 * @sqrt(1 - (y - 1.5) * (y - 1.5) / 2.25);
    const off_axis = try lens.cast(.{ 10, y, 2 }, .{ -10, y, 2 });
    defer testing.allocator.free(off_axis);
    try expectHits(off_axis, &.{ 10 - x_ellipse, 10 }, &.{ 1, -1 });
    try testing.expectEqual(point_in_body.Place.inside, try lens.place(.{ 2.7, 1.5, 2 }));
    try testing.expectEqual(point_in_body.Place.outside, try lens.place(.{ 2.7, 2.8, 2 }));

    // A surface of revolution: the spline sheet stood up and turned (a ring 1 to 3 out,
    // 0 to 3 high)
    var spline = try test_bodies.splineSheet(testing.allocator, tol, &diag);
    defer spline.deinit();
    var shifted = try transform.transform(testing.allocator, &spline, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try transform.transform(testing.allocator, &shifted, &mat.Affine.rotate(vec.X3, PI / 2.0), .{}, &diag);
    defer profile.deinit();
    var spun = try Indexed.of(try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, 2 * PI, .{}, &diag));
    defer spun.deinit();
    const ring_hits = try spun.cast(.{ -10, 0.2, 1.5 }, .{ 10, 0.2, 1.5 });
    defer testing.allocator.free(ring_hits);
    const outer_x = @sqrt(9 - 0.04);
    const inner_x = @sqrt(1 - 0.04);
    try expectHits(ring_hits, &.{ 10 - outer_x, 10 - inner_x, 10 + inner_x, 10 + outer_x }, &.{ 1, -1, 1, -1 });
    try testing.expectEqual(point_in_body.Place.inside, try spun.place(.{ 0, 2, 1.5 }));
    try testing.expectEqual(point_in_body.Place.outside, try spun.place(.{ 0, 0.5, 1.5 }));

    // A NURBS face: the box whose top corner above (2, 3) is raised by 2 (z = 4 + 2uv)
    var saddle = try Indexed.of(try test_bodies.patchTopBox(testing.allocator, tol, 2, &diag));
    defer saddle.deinit();
    const down = try saddle.cast(.{ 1, 1.5, 10 }, .{ 1, 1.5, -10 });
    defer testing.allocator.free(down);
    try expectHits(down, &.{ 10 - (4 + 2 * 0.25), 10 }, &.{ 1, -1 });
    try testing.expectEqual(point_in_body.Place.inside, try saddle.place(.{ 1.8, 2.8, 5.5 }));
    try testing.expectEqual(point_in_body.Place.outside, try saddle.place(.{ 0.2, 0.2, 4.5 }));
}

test "ray cast and containment agree on random segments through every kind" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var bodies = [_]Indexed{
        try makeBox(),
        try Indexed.of(try primitives.cylinder(testing.allocator, tol, 3, 5, true, &diag)),
        try Indexed.of(try primitives.sphere(testing.allocator, tol, 3, &diag)),
        try Indexed.of(try primitives.cone(testing.allocator, tol, 3, 1, 4, true, &diag)),
        try Indexed.of(try primitives.torus(testing.allocator, tol, 4, 1.5, &diag)),
    };
    defer for (&bodies) |*b| b.deinit();
    var prng = std.Random.DefaultPrng.init(0x7a7);
    const random = prng.random();
    for (&bodies) |*b| {
        for (0..40) |_| {
            const o: Vec3 = .{ random.float(f64) * 20 - 8, random.float(f64) * 20 - 8, random.float(f64) * 20 - 8 };
            const e: Vec3 = .{ random.float(f64) * 20 - 8, random.float(f64) * 20 - 8, random.float(f64) * 20 - 8 };
            try b.expectConsistent(o, e);
        }
    }
    // A sphere's containment is |p| < r, away from the surface
    for (0..300) |_| {
        const p: Vec3 = .{ random.float(f64) * 8 - 4, random.float(f64) * 8 - 4, random.float(f64) * 8 - 4 };
        const r = vec.length(p);
        if (@abs(r - 3) < 1e-3) continue;
        const want: point_in_body.Place = if (r < 3) .inside else .outside;
        try testing.expectEqual(want, try bodies[2].place(p));
    }
}

/// The solid a disc of radius `r` centred `major` from the y axis sweeps about it, its part past
/// the axis cut off, turned by `angle` and moved: a spindle, its answers by its profile.
const Spindle = struct {
    major: f64,
    r: f64,
    angle: f64,
    /// How far a point asked is from where the answer changes, at least.
    clear: f64,
    map: mat.Affine,
    back: mat.Affine,
    solid: Indexed,

    fn init(t: tolerance.Tolerance, major: f64, r: f64, angle: f64, map: mat.Affine) !Spindle {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        const h = @sqrt((r - major) * (r + major));
        const arc: primitives.OutlineArc = .{ .c = .{ major, 0 }, .r = r, .ccw = true };
        var profile = try primitives.outlines(testing.allocator, t, &.{&.{ .{ .a = .{ 0, -h }, .b = .{ 0, h }, .arc = arc }, .{ .a = .{ 0, h }, .b = .{ 0, -h } } }}, &diag);
        defer profile.deinit();
        var turned = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Y3, angle, .{}, &diag);
        defer turned.deinit();
        return .{ .major = major, .r = r, .angle = angle, .clear = SPINDLE_CLEAR * t.zone, .map = map, .back = map.inverse().?, .solid = try Indexed.of(try transform.transform(testing.allocator, &turned, &map, .{}, &diag)) };
    }

    fn deinit(self: *Spindle) void {
        self.solid.deinit();
    }

    /// The height of the poles, where the arc meets the axis.
    fn pole(self: *const Spindle) f64 {
        return @sqrt((self.r - self.major) * (self.r + self.major));
    }

    /// The point `rho` from the axis at height `y`, `turn` round from the profile.
    fn at(self: *const Spindle, rho: f64, y: f64, turn: f64) Vec3 {
        return self.map.point(.{ rho * @cos(turn), y, -rho * @sin(turn) });
    }

    /// Whether a point is inside by the profile: over 0 inside the arc and between the ends
    /// of the turn, under it outside.
    fn depth(self: *const Spindle, p: Vec3) f64 {
        const q = self.back.point(p);
        const rho = std.math.hypot(q[0], q[2]);
        const arc = self.r - std.math.hypot(rho - self.major, q[1]);
        if (self.angle == 2 * PI) return arc;
        // The first end's plane holds the profile, the other is turned by the angle; past half
        // a turn the solid is the union of the two half spaces, not their overlap
        const first = -q[2];
        const last = q[0] * @sin(self.angle) + q[2] * @cos(self.angle);
        return @min(arc, if (self.angle < PI) @min(first, last) else @max(first, last));
    }

    fn expectPlace(self: *Spindle, p: Vec3) !void {
        const d = self.depth(p);
        if (@abs(d) < self.clear) return;
        errdefer std.debug.print("major {d} r {d} angle {d}: {any} at {any} from the profile, depth {d}\n", .{ self.major, self.r, self.angle, p, self.back.point(p), d });
        try testing.expectEqual(if (d > 0) point_in_body.Place.inside else .outside, try self.solid.place(p));
    }

    /// Where the ray crosses the profile between `from` and `to`, on two sides of it.
    fn crossingBetween(self: *const Spindle, o: Vec3, dir: Vec3, from: f64, to: f64) f64 {
        const inside = self.depth(vec.addScaled(o, dir, from)) > 0;
        var lo = from;
        var hi = to;
        for (0..60) |_| {
            const mid = (lo + hi) / 2;
            if ((self.depth(vec.addScaled(o, dir, mid)) > 0) == inside) lo = mid else hi = mid;
        }
        return lo;
    }

    /// The hits from `o` to `e` against the profile's crossings between them; whether the ray
    /// was asked (not where it all but touches the solid).
    fn expectCrossings(self: *Spindle, o: Vec3, e: Vec3) !bool {
        const length = vec.distance(o, e);
        const dir = vec.scale(vec.sub(e, o), 1 / length);
        var want: std.ArrayList(f64) = .empty;
        defer want.deinit(testing.allocator);
        const step = length / @as(f64, @floatFromInt(SPINDLE_STEPS));
        // The steps, and between two of them the depth's turn towards 0 they pass over
        var before: [2]f64 = .{ 0, self.depth(o) };
        var last = before;
        for (1..SPINDLE_STEPS + 1) |i| {
            const t = step * @as(f64, @floatFromInt(i));
            const next: [2]f64 = .{ t, self.depth(vec.addScaled(o, dir, t)) };
            // Through the axis of a part turn, an edge: in and out at one place
            if (@abs(next[1]) < CLOSE) return false;
            const side: f64 = if (last[1] > 0) 1 else -1;
            if (i > 1 and side * before[1] > 0 and side * next[1] > 0 and side * last[1] <= side * before[1] and side * last[1] <= side * next[1]) {
                var lo = before[0];
                var hi = next[0];
                for (0..80) |_| {
                    const a = lo + (hi - lo) / 3;
                    const b = hi - (hi - lo) / 3;
                    if (side * self.depth(vec.addScaled(o, dir, a)) < side * self.depth(vec.addScaled(o, dir, b))) hi = b else lo = a;
                }
                const least = side * self.depth(vec.addScaled(o, dir, lo));
                if (@abs(least) < self.clear) return false;
                if (least < 0) {
                    try want.append(testing.allocator, self.crossingBetween(o, dir, before[0], lo));
                    try want.append(testing.allocator, self.crossingBetween(o, dir, lo, next[0]));
                }
            }
            if ((last[1] > 0) != (next[1] > 0)) try want.append(testing.allocator, self.crossingBetween(o, dir, last[0], next[0]));
            before = last;
            last = next;
        }
        const hits = try self.solid.cast(o, e);
        defer testing.allocator.free(hits);
        errdefer std.debug.print("major {d} r {d} angle {d}: from {any} to {any}, want {any}, hits {any}\n", .{ self.major, self.r, self.angle, o, e, want.items, hits });
        try testing.expectEqual(want.items.len, hits.len);
        var crossing: i32 = if (self.depth(o) > 0) -1 else 1;
        for (hits, want.items) |hit, t| {
            // At the crossing; where the two sheets are nearer than the zone, at the critical
            // point between them at most, within the zone of the solid's own
            if (@abs(t - hit.t) > 1e-7) {
                try testing.expect(@abs(self.depth(hit.point)) <= self.clear / SPINDLE_CLEAR);
                try testing.expectApproxEqAbs(t, hit.t, SPINDLE_NEAR * self.clear);
            }
            try testing.expectEqual(crossing, hit.crossing);
            crossing = -crossing;
        }
        return true;
    }
};

/// The places the spindles are asked in: as drawn, turned askew, mirrored, and far out.
fn spindleFrames() [4]mat.Affine {
    const askew = mat.Affine.rotate(vec.normalized(.{ 1, 2, -0.7 }).?, 1.1);
    return .{ mat.Affine.translate(vec.ZERO3), askew, askew.compose(&mat.Affine.mirror(vec.X3)), mat.Affine.translate(.{ 300, -200, 100 }).compose(&askew) };
}

test "containment: an apple's and a lemon's inside is their profile's, whole and in part, in every frame, by the tube past the axis and by the poles too (find ml)" {
    // The ray of a point's classification met the torus's quartic, zero as well on the tube
    // carried on past the axis, and the point there was read as one of the face the tube's
    // own side is: 1 in 900 of an apple's points was in where it was out, or out where in
    for (spindleFrames()) |map| for (SPINDLES) |major| for (SPINDLE_ANGLES) |angle| {
        var spindle = try Spindle.init(tol, major, 1, angle, map);
        defer spindle.deinit();
        var random = std.Random.DefaultPrng.init(7);
        const r = random.random();
        const pole = spindle.pole();
        for (0..50) |_| {
            const turn = 2 * PI * r.float(f64);
            // Anywhere about it
            try spindle.expectPlace(spindle.at(2.2 * r.float(f64), 2.4 * r.float(f64) - 1.2, turn));
            // On either side of the tube past the axis, where it is on this side of it
            const v = 2 * PI * r.float(f64);
            const off = 1 + (if (r.boolean()) @as(f64, 1) else -1) * SPINDLE_NEAR * tol.zone;
            const hidden = -major + off * @cos(v);
            if (hidden > 0) try spindle.expectPlace(spindle.at(hidden, off * @sin(v), turn));
            // By a pole, down to a few zones from it
            const near = std.math.pow(f64, 10, -4 + 3 * r.float(f64));
            const round = 2 * PI * r.float(f64);
            try spindle.expectPlace(spindle.at(near * @abs(@cos(round)), (if (r.boolean()) pole else -pole) + near * @sin(round), turn));
        }
    };
}

test "containment and ray cast: a spindle all but a sphere, to radius 5000, far out and at a coarser zone, is its profile's by the poles as elsewhere (find ml: its torus's two sheets nearer there than the quartic's rounding)" {
    // The quartic's roots taken or left by the sheet each reads on lost crossings here: a
    // root, or the critical point standing for two, reads on either sheet, and of a disc of
    // radius 1000 centred 2 zones off the axis 1 point in 150 was in where it was out
    var asked: usize = 0;
    var rays: usize = 0;
    for (NEAR_SPHERES) |case| for ([_]f64{ 1, -1 }) |way| for ([_]f64{ 2 * PI, 1.9 }) |angle| {
        const askew = mat.Affine.rotate(vec.normalized(.{ 1, 2, -0.7 }).?, 1.1);
        const map = mat.Affine.translate(.{ case.out, -0.7 * case.out, 0.3 * case.out }).compose(&askew);
        var spindle = try Spindle.init(tolerance.Tolerance.fromZone(case.zone), way * case.off * case.zone, case.r, angle, map);
        defer spindle.deinit();
        var random = std.Random.DefaultPrng.init(7);
        const r = random.random();
        const nearest = @log10(SPINDLE_NEAR * case.zone);
        for (0..300) |i| {
            // About it, and by a pole, down to `SPINDLE_NEAR` zones from it
            const near = std.math.pow(f64, 10, nearest + (@log10(case.r) - nearest) * r.float(f64));
            const round = 2 * PI * r.float(f64);
            const turn = 2 * PI * r.float(f64);
            const p = if (i % 3 == 0)
                spindle.at(1.3 * case.r * r.float(f64), 1.2 * case.r * (2 * r.float(f64) - 1), turn)
            else
                spindle.at(near * @abs(@cos(round)), spindle.pole() + near * @sin(round), turn);
            try spindle.expectPlace(p);
            // A ray through it, any way
            const up = 2 * r.float(f64) - 1;
            const around = 2 * PI * r.float(f64);
            const dir: Vec3 = .{ @sqrt(1 - up * up) * @cos(around), up, @sqrt(1 - up * up) * @sin(around) };
            rays += 1;
            asked += @intFromBool(try spindle.expectCrossings(vec.addScaled(p, dir, -3 * case.r), vec.addScaled(p, dir, 3 * case.r)));
        }
    };
    errdefer std.debug.print("{d} rays of {d} asked\n", .{ asked, rays });
    try testing.expect(asked * 10 > rays * 8);
}

test "ray cast: an apple and a lemon crossed where their profile says, across, along and through the axis and by the poles, and past the tube beyond the axis, crossed or touched, with no hit (find ml)" {
    var asked: usize = 0;
    var rays: usize = 0;
    const frames = spindleFrames();
    // Two of the frames each, every one met by every angle and by apples and lemons
    for (0..2) |half| for (SPINDLES, 0..) |major, m| for (SPINDLE_ANGLES, 0..) |angle, k| {
        const map = frames[(m + k + 2 * half) % frames.len];
        var spindle = try Spindle.init(tol, major, 1, angle, map);
        defer spindle.deinit();
        const pole = spindle.pole();
        const reach = 3;
        // Lines in the profile's own frame: a point of each and its direction
        var lines: std.ArrayList([2]Vec3) = .empty;
        defer lines.deinit(testing.allocator);
        for ([_]f64{ 0.3, 2.7, 4.4 }) |turn| {
            const out: Vec3 = .{ @cos(turn), 0, -@sin(turn) };
            const side: Vec3 = .{ @sin(turn), 0, @cos(turn) };
            for ([_]f64{ 0, 0.3, -0.6, 0.97 }) |share| {
                const y = share * pole;
                // Through the axis across it and leaning, and across it to one side
                try lines.append(testing.allocator, .{ .{ 0, y, 0 }, out });
                try lines.append(testing.allocator, .{ .{ 0, y, 0 }, vec.normalized(vec.add(out, .{ 0, 0.8, 0 })).? });
                for ([_]f64{ 0.02, 0.3 }) |aside| try lines.append(testing.allocator, .{ vec.add(.{ 0, y, 0 }, vec.scale(side, aside)), out });
            }
            // Along the axis, beside it, and by a pole
            for ([_]f64{ 1e-3, 0.03, 0.2, 0.6 }) |rho| try lines.append(testing.allocator, .{ vec.scale(out, rho), vec.Y3 });
            try lines.append(testing.allocator, .{ vec.add(.{ 0, pole, 0 }, vec.scale(side, 2e-3)), vec.normalized(vec.add(out, .{ 0, 0.1, 0 })).? });
            // Touching the tube past the axis, in the axis's plane and across it, inside an
            // apple and beside a lemon
            for ([_]f64{ 0, 0.4, 0.8 }) |v| {
                const rho = @cos(v) - major;
                if (rho <= 0) continue;
                const p = vec.add(vec.scale(out, rho), .{ 0, @sin(v), 0 });
                try lines.append(testing.allocator, .{ p, side });
                try lines.append(testing.allocator, .{ p, vec.normalized(vec.add(vec.scale(out, -@sin(v)), .{ 0, @cos(v), 0 })).? });
            }
        }
        for (lines.items) |line| {
            rays += 1;
            asked += @intFromBool(try spindle.expectCrossings(map.point(vec.addScaled(line[0], line[1], -reach)), map.point(vec.addScaled(line[0], line[1], reach))));
        }
    };
    // The rest touch the solid, or pass the axis where a part turn has an edge along it
    errdefer std.debug.print("{d} rays of {d} asked\n", .{ asked, rays });
    try testing.expect(asked * 10 > rays * 7);
}

/// A solid of revolution a ray grazes, of size `s`, and its profile in closed form.
const Grazed = enum {
    ball,
    column,
    cone,
    spike,
    ring,
    waist,
    apple,
    lemon,

    fn made(kind: Grazed, s: f64, diag: *Diagnostics) !Body {
        const a = testing.allocator;
        return switch (kind) {
            .ball => primitives.sphere(a, tol, s, diag),
            .column => primitives.cylinder(a, tol, s, 4 * s, false, diag),
            .cone => primitives.cone(a, tol, s, 0, 2 * s, false, diag),
            .spike => primitives.cone(a, tol, SPIKE_FOOT * s, 0, 2 * s, false, diag),
            .ring => primitives.torus(a, tol, 5 * s, s, diag),
            .waist => primitives.torus(a, tol, WAIST_MAJOR * s, s, diag),
            .apple, .lemon => {
                var spindle = try Spindle.init(tol, kind.major() * s, s, 2 * PI, mat.Affine.rotate(vec.X3, PI / 2.0));
                spindle.solid.index.deinit(a);
                spindle.solid.diag.deinit();
                return spindle.solid.body;
            },
        };
    }

    fn major(kind: Grazed) f64 {
        return switch (kind) {
            .ring => 5,
            .waist => WAIST_MAJOR,
            .apple => 0.5,
            .lemon => -0.9,
            else => 0,
        };
    }

    /// How far outside the solid `p` is, about z: under 0 inside, no farther than the boundary.
    fn outside(kind: Grazed, s: f64, p: Vec3) f64 {
        const rho = std.math.hypot(p[0], p[1]);
        const foot: f64 = if (kind == .spike) SPIKE_FOOT else 1;
        return switch (kind) {
            .ball => vec.length(p) - s,
            .column => @max(rho - s, @max(-p[2], p[2] - 4 * s)),
            .cone, .spike => @max((rho - foot * (s - p[2] / 2)) / @sqrt(1 + foot * foot / 4), -p[2]),
            .ring, .waist, .apple, .lemon => std.math.hypot(rho - kind.major() * s, p[2]) - s,
        };
    }
};

/// Asks rays grazing each solid at each distance of `GRAZE_ZONES`, each size and frame: along
/// the surface four ways at four places, moved off it along the normal. `ask` gets the solid,
/// its kind and size, the way back to its own frame, the ray, how far along it the graze is and
/// its hits.
fn forEachGraze(comptime ask: fn (kind: Grazed, s: f64, back: *const mat.Affine, o: Vec3, dir: Vec3, graze: f64, length: f64, hits: []const raycast.Hit) anyerror!void) !void {
    for (std.enums.values(Grazed)) |kind| for (GRAZE_SIZES) |s| for (spindleFrames()) |map| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var made = try kind.made(s, &diag);
        defer made.deinit();
        var solid = try Indexed.of(try transform.transform(testing.allocator, &made, &map, .{}, &diag));
        defer solid.deinit();
        const back = map.inverse().?;
        for (solid.index.faces) |f| {
            const face = solid.body.face(f);
            const surface = solid.body.geometry.surface(face.surface);
            if (surface == .plane) continue;
            const box = face.uv_box;
            for ([_][2]f64{ .{ 0.21, 0.13 }, .{ 0.83, 0.58 } }) |share| for ([_]f64{ 0, 0.7, 1.4, 2.4 }) |way| for (GRAZE_ZONES) |zones| {
                const u = box.min[0] + share[0] * (box.max[0] - box.min[0]);
                const v = box.min[1] + share[1] * (box.max[1] - box.min[1]);
                const at = surface.sample(u, v);
                const dir = vec.add(vec.scale(vec.normalized(at.du).?, @cos(way)), vec.scale(vec.normalized(at.dv).?, @sin(way)));
                const q = vec.addScaled(at.p, in_face.outwardNormal(&solid.body, f, .{ u, v }), zones * tol.zone);
                const before = 13 * s;
                const o = vec.addScaled(q, dir, -before);
                const length = 30 * s;
                const hits = try solid.cast(o, vec.addScaled(o, dir, length));
                defer testing.allocator.free(hits);
                errdefer std.debug.print("{s} of size {d}, face {d} at {any} way {d}, {d} zones off: hits {any}\n", .{ @tagName(kind), s, @backingInt(f), share, way, zones, hits });
                try ask(kind, s, &back, o, dir, before, length, hits);
            };
        }
    };
}

test "ray cast: a ray grazing a curved face up to 5 zones off it either way goes in as often as out, on a ball, a column, cones, rings and spindles, of any size and in every frame (find mm: a ring grazed 0.9 zones off was entered and never left)" {
    try forEachGraze(struct {
        fn ask(kind: Grazed, s: f64, back: *const mat.Affine, o: Vec3, dir: Vec3, _: f64, length: f64, hits: []const raycast.Hit) anyerror!void {
            try testing.expect(kind.outside(s, back.point(o)) > 0 and kind.outside(s, back.point(vec.addScaled(o, dir, length))) > 0);
            var inside: i32 = 0;
            for (hits) |hit| {
                inside += hit.crossing;
                try testing.expect(inside == 0 or inside == 1);
            }
            try testing.expectEqual(@as(i32, 0), inside);
        }
    }.ask);
}

test "ray cast: a ray grazing a free-form side goes in as often as out, also where the solver stops short of it (find mm)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var profile = try test_bodies.ellipseSheet(testing.allocator, tol, &diag);
    defer profile.deinit();
    var slab = try Indexed.of(try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 4 }, .{}, &diag));
    defer slab.deinit();
    // Its side bulges to the half ellipse about (2, 1.5), 0.8 across and 1.5 along,
    // and rays graze it all along; near its ends, leaning most, the solver stopped short
    for (0..60) |i| for ([_]f64{ -5, -0.5, -0.1, 0, 0.1, 0.4, 0.49, 0.5, 0.51, 1, 5 }) |zones| {
        const end = @as(f64, @floatFromInt(40 + i % 20)) / 599 - 0.5;
        const share = if (i < 20) end else if (i < 40) -end else @as(f64, @floatFromInt(i - 40)) / 20 - 0.5;
        const at = 2.6 * share;
        const lean = 2.2 * @sin(7 * share);
        const normal = vec.normalized(.{ 1.5 * @cos(at), 0.8 * @sin(at), 0 }).?;
        const dir = vec.add(vec.scale(vec.cross(vec.Z3, normal), @cos(lean)), .{ 0, 0, @sin(lean) });
        const q = vec.addScaled(.{ 2 + 0.8 * @cos(at), 1.5 + 1.5 * @sin(at), 2 + share }, normal, zones * tol.zone);
        const hits = try slab.cast(vec.addScaled(q, dir, -11), vec.addScaled(q, dir, 10));
        defer testing.allocator.free(hits);
        var inside: i32 = 0;
        for (hits) |hit| inside += hit.crossing;
        errdefer std.debug.print("at {d} leaning {d}, {d} zones off: hits {any}\n", .{ at, lean, zones, hits });
        try testing.expectEqual(@as(i32, 0), inside);
    };
}

/// A free-form surface computed from numbers of about `size` and passing near the origin, as
/// `CrossedFar`'s test crosses it: an arc swept leaning, an arc of an ellipse turned about an
/// axis that far off, a NURBS patch with corners that far off.
const CrossedFar = enum {
    extrusion,
    revolution,
    patch,

    fn made(kind: CrossedFar, size: f64, diag: *Diagnostics) !Body {
        const a = testing.allocator;
        switch (kind) {
            .extrusion => {
                // A tube's wall, the origin halfway up its inner side
                var disc = try primitives.circle(a, tol, size, diag);
                defer disc.deinit();
                var low = try transform.transform(a, &disc, &mat.Affine.translate(.{ size - 0.3, -0.2, -1 }), .{}, diag);
                defer low.deinit();
                return sweep.extrude(a, &low, .{ 0.6, 0.4, 2 }, .{}, diag);
            },
            .revolution => {
                // The ellipse sheet's side, at (2.8, 1.5) of it, turned about an axis `size` off
                var sheet = try test_bodies.ellipseSheet(a, tol, diag);
                defer sheet.deinit();
                var turned = try sweep.revolve(a, &sheet, .{ 2.8 - size, 0, 0 }, vec.Y3, 0.5 / size * 4, .{}, diag);
                defer turned.deinit();
                return transform.transform(a, &turned, &mat.Affine.translate(.{ -2.8, -1.5, 1 }), .{}, diag);
            },
            .patch => {
                var box = try test_bodies.patchTopBox(a, tol, 1, diag);
                defer box.deinit();
                // The patch's middle, 4.25 up, to the origin
                const grown = mat.Affine.scaleBy(@splat(size));
                return transform.transform(a, &box, &mat.Affine.translate(.{ -size, -1.5 * size, -4.25 * size }).compose(&grown), .{}, diag);
            },
        }
    }

    /// The way across the surface at the origin.
    fn across(kind: CrossedFar) Vec3 {
        return if (kind == .patch) vec.Z3 else vec.X3;
    }
};

test "ray cast: a square crossing of a free-form face near the origin is a crossing, however far off the numbers the face is computed from (find mm's rule read the rounding by the ray's own points: a wall of radius 1000 past the origin was only ever touched)" {
    for (std.enums.values(CrossedFar)) |kind| for ([_]f64{ 50, 1000, 20000 }) |size| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{s} of size {d}: {f}\n", .{ @tagName(kind), size, diag });
        var made = try kind.made(size, &diag);
        defer made.deinit();
        // Off the world's axes, along which the rounding of a wall far off is a step along the ray
        const turn = mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7);
        var solid = try Indexed.of(try transform.transform(testing.allocator, &made, &turn, .{}, &diag));
        defer solid.deinit();
        for (0..25) |i| {
            // Through a place near the origin, square to the surface or leaning
            const x: f64 = @as(f64, @floatFromInt(i % 5)) / 20 - 0.1;
            const y: f64 = @as(f64, @floatFromInt(i / 5)) / 20 - 0.1;
            const side = kind.across();
            const q = vec.add(vec.scale(.{ side[1], side[2], side[0] }, x), vec.scale(.{ side[2], side[0], side[1] }, y));
            const dir = vec.normalized(vec.add(side, .{ y, x, 2 * x })).?;
            var found: std.ArrayList(raycast.Candidate) = .empty;
            defer found.deinit(testing.allocator);
            try raycast.candidates(testing.allocator, &solid.body, &solid.index, turn.point(q), turn.vector(dir), -0.5, 0.5, &found, &diag);
            var crossed: usize = 0;
            for (found.items) |c| {
                if (solid.body.geometry.surface(solid.body.face(c.face).surface) == .plane) continue;
                crossed += 1;
                errdefer std.debug.print("ray {d} at {d}, the cosine {d}\n", .{ i, c.t, c.cosine });
                try testing.expect(!c.tangent);
            }
            try testing.expect(crossed > 0);
        }
    };
}

test "containment: a point between two leaning walls of large radius near the origin is inside, as anywhere (find mm's rule: every ray met a wall it took for touched, and none was left to ask, limit_exceeded)" {
    for (LENS_RADII, LENS_INSIDE) |radius, p| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("radius {d}: {f}\n", .{ radius, diag });
        // A lens of two arcs over a chord of 1, swept leaning through the origin's height
        const y = @sqrt(radius * radius - 0.25);
        const fine = tolerance.Tolerance.fromZone(1e-6);
        var lens = try primitives.outlines(testing.allocator, fine, &.{&.{
            .{ .a = .{ -0.5, 0 }, .b = .{ 0.5, 0 }, .arc = .{ .c = .{ 0, y }, .r = radius, .ccw = true } },
            .{ .a = .{ 0.5, 0 }, .b = .{ -0.5, 0 }, .arc = .{ .c = .{ 0, -y }, .r = radius, .ccw = true } },
        }}, &diag);
        defer lens.deinit();
        var low = try transform.transform(testing.allocator, &lens, &mat.Affine.translate(.{ -15, 0, -50 }), .{}, &diag);
        defer low.deinit();
        var solid = try Indexed.of(try sweep.extrude(testing.allocator, &low, .{ 30, 0, 100 }, .{}, &diag));
        defer solid.deinit();
        try testing.expectEqual(point_in_body.Place.inside, try solid.place(p));
    }
}

test "containment: a point beside a needle lemon's pole whose ray grazes the lemon is outside it (find mm)" {
    for (GRAZED_FROM) |case| {
        var spindle = try Spindle.init(tol, case.major, case.r, 2 * PI, mat.Affine.identity);
        defer spindle.deinit();
        const p = spindle.at(case.rho, case.y, case.turn);
        try testing.expect(spindle.depth(p) < -4 * tol.zone);
        try testing.expectEqual(point_in_body.Place.outside, try spindle.solid.place(p));
    }
}

test "ray cast: along a ray grazing a curved face the crossings so far say in or out wherever the profile is clear of the zone (find mm's oracle: a ray touching a ring's waist from inside, or shallow under a cone's side, was out of the solid from the touch to its far side)" {
    try forEachGraze(struct {
        fn ask(kind: Grazed, s: f64, back: *const mat.Affine, o: Vec3, dir: Vec3, graze: f64, length: f64, hits: []const raycast.Hit) anyerror!void {
            for (0..GRAZE_STEPS) |i| {
                // Even steps along it, and ever nearer the graze from both sides
                const share = @as(f64, @floatFromInt(i / 2)) / @as(f64, @floatFromInt(GRAZE_STEPS / 2));
                const near = s * std.math.pow(f64, 10, 1.4 - 5 * share);
                const t = if (i % 2 == 0) length * share else if (i % 4 == 1) graze - near else graze + near;
                if (t < 0 or t > length) continue;
                const off = kind.outside(s, back.point(vec.addScaled(o, dir, t)));
                if (@abs(off) < GRAZE_CLEAR * tol.zone) continue;
                var inside: i32 = 0;
                for (hits) |hit| {
                    if (hit.t < t) inside += hit.crossing;
                }
                errdefer std.debug.print("{d} past the graze, {d} outside\n", .{ t - graze, off });
                try testing.expectEqual(@as(i32, @intFromBool(off < 0)), inside);
            }
        }
    }.ask);
}

test "ray cast: a ray touching a free-form ring's waist from inside is in the solid to where it leaves, not out of it from the touch on (find mm: a free-form face's line goes far from it halfway)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // The ellipse sheet's bulge turned about the axis beyond it: a waist of radius 1 about
    // (3.8, 1.5, 0), where the wall curves away from a leaning ray and comes back to it
    var sheet = try test_bodies.ellipseSheet(testing.allocator, tol, &diag);
    defer sheet.deinit();
    var ring = try Indexed.of(try sweep.revolve(testing.allocator, &sheet, .{ 3.8, 0, 0 }, vec.neg(vec.Y3), 2 * PI, .{}, &diag));
    defer ring.deinit();
    for (0..12) |i| for ([_]f64{ 1, -1 }) |way| for ([_]f64{ -0.5, 0, 0.5, 1.5 }) |deep| {
        const turn = 0.3 + 2 * PI * @as(f64, @floatFromInt(i)) / 12;
        const out: Vec3 = .{ @cos(turn), 0, @sin(turn) };
        const lean = std.math.atan2(@as(f64, 1.3), @as(f64, 0.98)) * way;
        const dir = vec.add(vec.scale(vec.cross(out, vec.Y3), @cos(lean)), vec.scale(vec.Y3, @sin(lean)));
        const waist = vec.addScaled(.{ 3.8, 1.5, 0 }, out, 1 + deep * tol.zone);
        const hits = try ring.cast(vec.addScaled(waist, dir, -4), vec.addScaled(waist, dir, 4));
        defer testing.allocator.free(hits);
        errdefer std.debug.print("ray {d}, {d}, {d} zones inside: {any}\n", .{ i, way, deep, hits });
        // In the solid halfway from the touch to either end of its chord, 1.6 off, and out past them
        for ([_]f64{ -2, -0.8, 0.8, 2 }) |t| {
            var inside: i32 = 0;
            for (hits) |hit| {
                if (hit.t < 4 + t) inside += hit.crossing;
            }
            try testing.expectEqual(@as(i32, @intFromBool(@abs(t) < 1)), inside);
        }
    };
}

test "ray cast: a ray running shallow under a cone's side and out past the seam that parts it is in the solid between, as where one face holds both ends (find mm: two pieces of one surface lie off each other nowhere)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // Its two halves meet along the seams at 0 and π about the axis
    var spike = try Indexed.of(try primitives.cone(testing.allocator, tol, 1, 0, 1, false, &diag));
    defer spike.deinit();
    // In far from the apex, out near it, `fall` zones the length of its chord times its slope:
    // half that deep halfway, over the zone, and deepest, at eight tenths, about the
    // intersection tolerance
    const near = 0.01;
    for ([_]f64{ 2.2, 2.5, 2.9 }) |fall| for ([_]f64{ -20, -1.5, -0.5, 0, 0.5, 1.5, 20 }) |past| for ([_]f64{ 0, PI }) |seam| for ([_]f64{ 1, -1 }) |way| {
        const across = std.math.acos(1 - fall * tol.zone * @sqrt(2.0) / near);
        const out_at = seam - way * past * tol.zone / near;
        const in_at = out_at + way * across;
        const from: Vec3 = .{ 0.9 * @cos(in_at), 0.9 * @sin(in_at), 0.1 };
        const to: Vec3 = .{ near * @cos(out_at), near * @sin(out_at), 1 - near };
        const dir = vec.normalized(vec.sub(to, from)).?;
        const chord = vec.distance(from, to);
        const hits = try spike.cast(vec.addScaled(from, dir, -1), vec.addScaled(to, dir, 0.5));
        defer testing.allocator.free(hits);
        errdefer std.debug.print("falling {d} zones, out {d} past the seam at {d}, {d}: {any}\n", .{ fall, past, seam, way, hits });
        var inside: i32 = 0;
        var in_all: i32 = 0;
        for (hits) |hit| {
            in_all += hit.crossing;
            if (hit.t < 1 + 0.9 * chord) inside += hit.crossing;
        }
        try testing.expectEqual(@as(i32, 0), in_all);
        try testing.expectEqual(@as(i32, 1), inside);
    };
}

/// The solid a wall bounds.
fn solidOf(wall: Wall, diag: *Diagnostics) !Body {
    return switch (wall) {
        .cone => |c| primitives.cone(testing.allocator, tol, c[0], c[1], c[2], false, diag),
        .ring => |t| primitives.torus(testing.allocator, tol, t[0], t[1], diag),
    };
}

/// Rays into the wall and points either side of it, as drawn, turned and mirrored.
fn expectWall(self: Wall, random: std.Random) !void {
    errdefer std.debug.print("{any}\n", .{self});
    const askew = mat.Affine.rotate(vec.normalized(.{ 1, 2, -0.7 }).?, 1.1);
    for ([_]mat.Affine{ mat.Affine.identity, askew, askew.compose(&mat.Affine.mirror(vec.X3)) }) |map| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var made = try solidOf(self, &diag);
        defer made.deinit();
        var indexed = try Indexed.of(try transform.transform(testing.allocator, &made, &map, .{}, &diag));
        defer indexed.deinit();
        const back = map.inverse().?;
        const zone = tol.zone;
        const size = switch (self) {
            .cone => |c| @min(@max(c[0], c[1]), c[2]) / 4,
            .ring => |t| t[1],
        };
        for (0..WALL_RAYS) |_| {
            const turn = 2 * PI * random.float(f64);
            const at = 0.1 + 0.8 * random.float(f64);
            for ([_]f64{ -BY_WALL * zone, BY_WALL * zone }) |out| {
                const p = self.point(turn, at, out);
                if (@abs(self.off(p)) < 2 * zone) continue;
                try testing.expectEqual(if (self.off(p) < 0) point_in_body.Place.inside else .outside, try indexed.place(map.point(p)));
            }
            // From within to without: one hit, on the wall
            const from = self.point(turn, at, -size * (0.1 + 0.3 * random.float(f64)));
            // A cone's at another height: a ray square to its axis reads alike from its apex
            const to_at = if (self == .ring) at else 0.1 + 0.8 * random.float(f64);
            const to = self.point(turn, to_at, size * (0.5 + random.float(f64)));
            const hits = try indexed.cast(map.point(from), map.point(to));
            defer testing.allocator.free(hits);
            try testing.expectEqual(1, hits.len);
            try testing.expectEqual(-1, hits[0].crossing);
            const beside = self.off(back.point(hits[0].point));
            errdefer std.debug.print("{d} zones off the wall, from {any} to {any}\n", .{ beside / zone, from, to });
            try testing.expect(@abs(beside) <= ON_WALL * zone);
        }
    }
}

test "containment and ray cast: a wall hardly drafted and a ring however thin are hit on the wall, and points beside them are on their side (the rounding audit, D2 and D3)" {
    var prng = std.Random.DefaultPrng.init(0xd2);
    for (DRAFTED) |c| try expectWall(.{ .cone = c }, prng.random());
    for (RINGS) |t| try expectWall(.{ .ring = t }, prng.random());
}

test "ray cast: a ray beside a ring's middle plane, across it, along a chord of its hole, by its waist and in its tube alone, crosses it where its two radii there say, from a wire to a fat ring (find D3)" {
    // Beside the plane: in it the ray meets the tube on its seams
    for (RINGS) |t| for ([_]f64{ 0.3, -0.6 }) |lift| {
        const major, const minor = t;
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var ring = try Indexed.of(try primitives.torus(testing.allocator, tol, major, minor, &diag));
        defer ring.deinit();
        const z = lift * minor;
        const w = @sqrt((minor - z) * (minor + z));
        // How far the chord passes from the axis: through it, through the hole, by the waist,
        // inside the tube on either side of its middle
        for ([_]f64{ 0, 0.6 * (major - minor), major - 1.1 * minor, major - 0.7 * minor, major + 0.5 * minor }) |past| {
            const half = [2]f64{ @sqrt((major + w - past) * (major + w + past)), @sqrt(@max(0, (major - w - past) * (major - w + past))) };
            const far = half[0] + 2 * minor;
            const hits = try ring.cast(.{ past, -far, z }, .{ past, far, z });
            defer testing.allocator.free(hits);
            const all = [4]f64{ -half[0], -half[1], half[1], half[0] };
            const want: []const f64 = if (half[1] > 0) &all else &.{ -half[0], half[0] };
            errdefer std.debug.print("ring {any}, {d} from the axis, {d} up: {any}\n", .{ t, past, z, hits });
            try testing.expectEqual(want.len, hits.len);
            for (hits, want, 0..) |hit, y, i| {
                // On the wall to rounding, which a shallow ray meets along its cosine
                const steep = @abs(y) / @sqrt(past * past + y * y);
                try testing.expectApproxEqAbs(y, hit.point[1], 32 * std.math.floatEps(f64) * major / steep);
                try testing.expectEqual(@as(i32, if (i % 2 == 0) 1 else -1), hit.crossing);
            }
        }
    };
}

test "ray cast: a ray that starts or ends a few zones off a wall it only touches goes in as often as out, and one from inside a wire leaves it once (find or2)" {
    // Halfway from the segment's end to the touch is within the zone of the wall, on the
    // boundary, and was read as inside: a lone exit, or a lone entry the other way
    const Case = struct { wall: Wall, z: f64, r: f64 };
    for ([_]Case{
        .{ .wall = .{ .ring = .{ 10, 1 } }, .z = 0, .r = 11 },
        .{ .wall = .{ .ring = .{ 1, 5e-3 } }, .z = 0, .r = 1.005 },
        .{ .wall = .{ .cone = .{ 5, 5, 10 } }, .z = 5, .r = 5 },
        .{ .wall = .{ .cone = .{ 5, 5.1, 10 } }, .z = 5, .r = 5.05 },
    }) |case| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var solid = try Indexed.of(try solidOf(case.wall, &diag));
        defer solid.deinit();
        for (TOUCH_STARTS) |near| for (TOUCH_STARTS) |far| for ([_]f64{ 0, 0.7, PI / 2.0 }) |turn| {
            const out: Vec3 = .{ @cos(turn), @sin(turn), 0 };
            const along: Vec3 = .{ -@sin(turn), @cos(turn), 0 };
            const at = vec.add(vec.scale(out, case.r), .{ 0, 0, case.z });
            const hits = try solid.cast(vec.addScaled(at, along, -@sqrt(2 * case.r * near * tol.zone)), vec.addScaled(at, along, @sqrt(2 * case.r * far * tol.zone)));
            defer testing.allocator.free(hits);
            errdefer std.debug.print("{any} from {d} zones off to {d}, turned {d}: {any}\n", .{ case.wall, near, far, turn, hits });
            try testing.expectEqual(2, hits.len);
            try testing.expectEqual(1, hits[0].crossing);
            try testing.expectEqual(-1, hits[1].crossing);
        };
    }
    // Out through its seams from 2.2 zones inside the wall: a step back past the start is over
    // the wire's far side
    const wire = 5.2 * tol.zone;
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var ring = try Indexed.of(try primitives.torus(testing.allocator, tol, 1, wire, &diag));
    defer ring.deinit();
    for ([_]f64{ 1, -1 }) |way| {
        const from: Vec3 = .{ 1 + way * 3 * tol.zone, 0, 0 };
        const leaving = try ring.cast(from, vec.add(from, .{ way * 0.1, 0, 0 }));
        defer testing.allocator.free(leaving);
        try testing.expectEqual(1, leaving.len);
        try testing.expectEqual(-1, leaving[0].crossing);
        const entering = try ring.cast(vec.add(from, .{ way * 0.1, 0, 0 }), from);
        defer testing.allocator.free(entering);
        try testing.expectEqual(1, entering.len);
        try testing.expectEqual(1, entering[0].crossing);
    }
}

test "ray cast: a ray that starts on the boundary to the zone and rises off it is outside when it touches a corner farther on (find or2)" {
    // A step's floor, half a zone under the start, and its corner. The start's own side is the
    // boundary's, which counts as in: halfway to the corner says it
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var profile = try primitives.polygon(testing.allocator, tol, &.{ .{ -1, 0 }, .{ 12, 0 }, .{ 12, 2 }, .{ 10, 2 }, .{ 10, 1 }, .{ -1, 1 } }, &diag);
    defer profile.deinit();
    var step = try Indexed.of(try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 2 }, .{}, &diag));
    defer step.deinit();
    const low: Vec3 = .{ 0, 1 + 0.5 * tol.zone, 1 };
    const high = vec.addScaled(low, vec.sub(.{ 10, 2, 1 }, low), 1.5);
    for ([_][2]Vec3{ .{ low, high }, .{ high, low } }) |ends| {
        const hits = try step.cast(ends[0], ends[1]);
        defer testing.allocator.free(hits);
        errdefer std.debug.print("{any}\n", .{hits});
        try testing.expectEqual(2, hits.len);
        try testing.expectEqual(1, hits[0].crossing);
        try testing.expectEqual(-1, hits[1].crossing);
    }
}

test "ray cast: a ray in a ring's middle plane, whose seams it meets, goes in and out as one beside the plane does, from a start a hair off the wall too (find or2)" {
    // Along chords by the waist and in the tube alone, from two tube radii off: on a ring 1e5
    // in radius 0.06 zones from the wall, so shallow is the way in, which says nothing of the
    // side: the faces' normals there do, at a seam as beside it
    for (RINGS) |t| {
        const major, const minor = t;
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var ring = try Indexed.of(try primitives.torus(testing.allocator, tol, major, minor, &diag));
        defer ring.deinit();
        for ([_]f64{ major - 3 * minor, major - 0.7 * minor, major + 0.5 * minor }) |past| {
            // The ring too fat for a chord of its hole there
            if (past < 0) continue;
            const far = @sqrt((major + minor - past) * (major + minor + past)) + 2 * minor;
            const hits = try ring.cast(.{ past, -far, 0 }, .{ past, far, 0 });
            defer testing.allocator.free(hits);
            errdefer std.debug.print("ring {any}, {d} from the axis: {any}\n", .{ t, past, hits });
            try testing.expectEqual(@as(usize, if (past < major - minor) 4 else 2), hits.len);
            for (hits, 0..) |hit, i| try testing.expectEqual(@as(i32, if (i % 2 == 0) 1 else -1), hit.crossing);
        }
    }
}

test "ray cast: a segment from a plate up to a touch of the post on it is a touch, though by rounding it meets every face there the same way (the review of find or2)" {
    // The end on the plate says nothing of its side, nor do the wall's normals: their cosine is
    // zero to rounding, or a nearest approach's
    for (POST_TOPS) |top| for (POST_SIZES) |size| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var profile = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, -1 }, .{ 100, -1 }, .{ 100, 0 }, .{ 5 * size, 0 }, .{ top * size, 10 * size }, .{ 0, 10 * size } }, &diag);
        defer profile.deinit();
        var turned = try sweep.revolve(testing.allocator, &profile, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 2 * PI, .{}, &diag);
        defer turned.deinit();
        var post = try Indexed.of(try transform.transform(testing.allocator, &turned, &.rotate(vec.X3, PI / 2.0), .{}, &diag));
        defer post.deinit();
        const lean = (top - 5) / 10;
        for (POST_TURNS) |turn| for (POST_OFF) |off| for ([_]f64{ 1, -1 }) |way| {
            const out: Vec3 = .{ @cos(turn), @sin(turn), 0 };
            const along: Vec3 = .{ -@sin(turn) * way, @cos(turn) * way, 0 };
            // From the plate to twice the touch's height, up the wall's own slope
            var ends: [2]Vec3 = undefined;
            for (&ends, [_]f64{ -2 + 0.5 * tol.zone / size, 2 }) |*p, up| {
                p.* = vec.addScaled(vec.scale(out, (5 + lean * (2 + up)) * size + off * tol.zone), along, 3 * up * size);
                p[2] = (2 + up) * size;
            }
            try testing.expectEqual(point_in_body.Place.boundary, try post.place(ends[0]));
            for ([_][2]Vec3{ ends, .{ ends[1], ends[0] } }) |s| {
                const hits = try post.cast(s[0], s[1]);
                defer testing.allocator.free(hits);
                errdefer std.debug.print("a post {d} wide at its top, size {d}, turned {d}, {d} zones off, from {any} to {any}: {any}\n", .{ top, size, turn, off, s[0], s[1], hits });
                try testing.expectEqual(2, hits.len);
                try testing.expectEqual(1, hits[0].crossing);
                try testing.expectEqual(-1, hits[1].crossing);
            }
        };
    };
}

test "ray cast: a segment that starts or ends over the zone from an edge, the edge within the zone behind it, counts the change from end to end (the review of find or2)" {
    // Before the start is the start's own side. A step back from it was over the edge, in the
    // box from outside and out of it from inside: a lone exit, or a lone entry
    var box = try makeBox();
    defer box.deinit();
    for (EDGE_STARTS) |by| for ([_]f64{ 1, -1 }) |side| {
        const near: Vec3 = .{ 10 + side * by * tol.zone, 10 + side * by * tol.zone, 5 };
        const want: point_in_body.Place = if (side > 0) .outside else .inside;
        try testing.expectEqual(want, try box.place(near));
        // Square off the edge, and aslant
        for ([_]Vec3{ .{ 10 + side * 5, 10 + side * 5, 5 }, .{ 10 + side * 5, 10 + side * 2.5, 4 } }) |far| {
            try testing.expectEqual(want, try box.place(far));
            try box.expectConsistent(near, far);
            try box.expectConsistent(far, near);
        }
    };
}

/// How far `p` is outside the polygon `ring`, negative inside.
fn outsideRing(ring: []const Vec2, p: Vec2) f64 {
    var near = std.math.inf(f64);
    var in = false;
    for (ring, 0..) |a, i| {
        const b = ring[(i + 1) % ring.len];
        const d: Vec2 = .{ b[0] - a[0], b[1] - a[1] };
        const s = std.math.clamp(((p[0] - a[0]) * d[0] + (p[1] - a[1]) * d[1]) / (d[0] * d[0] + d[1] * d[1]), 0, 1);
        near = @min(near, std.math.hypot(p[0] - a[0] - s * d[0], p[1] - a[1] - s * d[1]));
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + (p[1] - a[1]) / d[1] * d[0]) in = !in;
    }
    return if (in) -near else near;
}

test "ray cast: a ray level with a flat side, about the zone over and under it, is out of the solid over a slot and in it beside, both ways and in every frame (find pd: the slot counted as solid)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (SLOTTED) |ring| for ([_]bool{ false, true }) |cap| {
        // Along the block's own side, the slot's walls square to it, or along the flat end the
        // slot is cut out of
        var profile = try primitives.polygon(testing.allocator, tol, ring, &diag);
        defer profile.deinit();
        var drawn = try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 4 }, .{}, &diag);
        defer drawn.deinit();
        for (test_moves.AFFINES, 0..) |map, m| {
            var block = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
            defer block.deinit();
            for (LEVELS) |level| for (LEVEL_SPANS) |span| for ([_]bool{ false, true }) |back| {
                const by = level * tol.zone;
                const y: f64 = if (cap) 8 else 10 + by;
                const z: f64 = if (cap) 4 + by else 2;
                const from: Vec3 = .{ span[@intFromBool(back)], y, z };
                const to: Vec3 = .{ span[@intFromBool(!back)], y, z };
                const hits = try block.cast(map.point(from), map.point(to));
                defer testing.allocator.free(hits);
                errdefer std.debug.print("{d} zones over the {s}, move {d}, x from {d} to {d}: {any}\n", .{ level, if (cap) "end" else "side", m, from[0], to[0], hits });
                // The slots' and the walls' middles, and the ends: in or out where clear
                var start: ?i32 = null;
                for (0..41) |i| {
                    const x = from[0] + (to[0] - from[0]) * @as(f64, @floatFromInt(i)) / 40;
                    const flat = outsideRing(ring, .{ x, y });
                    const off = if (cap) @max(flat, by) else flat;
                    if (@abs(off) < LEVEL_CLEAR * tol.zone) continue;
                    var inside: i32 = 0;
                    for (hits) |hit| {
                        if (hit.t < @abs(x - from[0])) inside += hit.crossing;
                    }
                    // What it starts as is not in the hits
                    const want = @as(i32, @intFromBool(off < 0)) - inside;
                    errdefer std.debug.print("at x {d}, {d} zones outside\n", .{ x, off / tol.zone });
                    try testing.expectEqual(start orelse want, want);
                    try testing.expect(want == 0 or want == 1);
                    start = want;
                }
            };
        }
    };
}

/// The solids of the test below: a seam or an edge running into a flat end, `height` on to the
/// other end.
const Slanted = enum {
    block,
    column,
    draft,
    dome,
    bend,
    oval,

    fn made(kind: Slanted, height: f64, diag: *Diagnostics) !Body {
        const a = testing.allocator;
        switch (kind) {
            .block => return primitives.box(a, tol, 1, 1, height, false, diag),
            .column => return primitives.cylinder(a, tol, 1, height, false, diag),
            .draft => return primitives.cone(a, tol, 1, 1 - 0.5 * height, height, false, diag),
            .dome => {
                const top: Vec2 = .{ @sqrt(1 - height * height), height };
                var part = try primitives.outlines(a, tol, &.{&.{
                    .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } },
                    .{ .a = .{ 1, 0 }, .b = top, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } },
                    .{ .a = top, .b = .{ 0, height } },
                    .{ .a = .{ 0, height }, .b = .{ 0, 0 } },
                }}, diag);
                defer part.deinit();
                return sweep.revolve(a, &part, vec.ZERO3, vec.Y3, 2 * PI, .{}, diag);
            },
            .bend => {
                var disc = try primitives.circle(a, tol, 0.3, diag);
                defer disc.deinit();
                var aside = try transform.transform(a, &disc, &mat.Affine.translate(.{ 0.7, 0, 0 }), .{}, diag);
                defer aside.deinit();
                return sweep.revolve(a, &aside, vec.ZERO3, vec.Y3, height, .{}, diag);
            },
            .oval => {
                var sheet = try test_bodies.ellipseSheet(a, tol, diag);
                defer sheet.deinit();
                return sweep.extrude(a, &sheet, .{ 0, 0, height }, .{}, diag);
            },
        }
    }

    /// The seam's end on the flat face, or that of a line of the wall between two seams
    /// (`beside`), the way back from it along the wall, and the way out along the flat face, as
    /// long as one off the wall is.
    fn end(kind: Slanted, beside: bool) struct { at: Vec3, along: Vec3, out: Vec3 } {
        const c = @cos(@as(f64, if (beside) 1 else 0));
        const s = @sin(@as(f64, if (beside) 1 else 0));
        return switch (kind) {
            .block => .{ .at = .{ 1, 0.5, 0 }, .along = vec.Z3, .out = vec.X3 },
            .column => .{ .at = .{ c, s, 0 }, .along = vec.Z3, .out = .{ c, s, 0 } },
            .draft => .{ .at = .{ c, s, 0 }, .along = .{ -0.5 * c, -0.5 * s, 1 }, .out = .{ @sqrt(1.25) * c, @sqrt(1.25) * s, 0 } },
            .dome => .{ .at = .{ c, 0, s }, .along = vec.Y3, .out = .{ c, 0, s } },
            // Turned about y from x toward -z, farther the farther from y
            .bend => .{ .at = .{ 0.7 + 0.3 * c, 0.3 * s, 0 }, .along = .{ 0, 0, -0.7 - 0.3 * c }, .out = .{ c, s, 0 } },
            // Where the ellipse goes over into the straight side, or its bulge
            .oval => if (beside) .{ .at = .{ 2.8, 1.5, 0 }, .along = vec.Z3, .out = vec.X3 } else .{ .at = .{ 2, 3, 0 }, .along = vec.Z3, .out = vec.Y3 },
        };
    }
};

/// A ray into `drawn` through its wall `run` before its flat end, by a seam or beside it, and out
/// through that end, at the depths of `SLANTS`, both ways and in every frame: once in, once out.
fn expectSlantedIn(kind: Slanted, beside: bool, drawn: *const Body, runs: []const f64) !void {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const end = kind.end(beside);
    for (test_moves.AFFINES, 0..) |map, m| {
        var solid = try Indexed.of(try transform.transform(testing.allocator, drawn, &map, .{}, &diag));
        defer solid.deinit();
        for (SLANTS) |deep| for (runs) |run| {
            const in_at = vec.addScaled(vec.addScaled(end.at, end.along, run), end.out, -deep[0] * tol.zone);
            const out_at = vec.addScaled(end.at, end.out, -deep[1] * tol.zone);
            const dir = vec.normalized(vec.sub(out_at, in_at)).?;
            const ends = [2]Vec3{ vec.addScaled(in_at, dir, -0.2), vec.addScaled(out_at, dir, 0.1) };
            for ([_]bool{ false, true }) |back| {
                const from = ends[@intFromBool(back)];
                const hits = try solid.cast(map.point(from), map.point(ends[@intFromBool(!back)]));
                defer testing.allocator.free(hits);
                errdefer std.debug.print("{t}, beside its seam {}, move {d}, from {d} zones deep to {d} in {d}, back {}: {any}\n", .{ kind, beside, m, deep[0], deep[1], run, back, hits });
                var all: i32 = 0;
                var inside: i32 = 0;
                // Two zones before it leaves
                const asked = vec.distance(from, vec.addScaled(out_at, dir, -2 * tol.zone));
                for (hits) |hit| {
                    all += hit.crossing;
                    if (hit.t < asked) inside += hit.crossing;
                }
                try testing.expectEqual(0, all);
                try testing.expectEqual(1, inside);
            }
        };
    }
}

test "ray cast: a ray that goes in shallow by an edge or a seam and out through a flat end, within the zone of the wall halfway and past it farther on, is in the solid there (find pd's neighbour: a touch)" {
    for (std.enums.values(Slanted)) |kind| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        // In along the seam, the other end far off
        var tall = try kind.made(0.9, &diag);
        defer tall.deinit();
        try expectSlantedIn(kind, false, &tall, &SLANT_RUNS);
        // In over the other end's edge, along the seam and beside it, where no edge runs along the
        // ray: only the wall says where it comes off the boundary
        for (SLANT_RUNS) |height| {
            var thin = try kind.made(height, &diag);
            defer thin.deinit();
            for ([_]bool{ false, true }) |beside| try expectSlantedIn(kind, beside, &thin, &.{height});
        }
    }
}

test "ray cast: a ray out over a slot's floor within two zones of it and in by the floor's far edge, within the zone of it halfway, is out of the solid there" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (SLANT_RUNS) |wide| {
        var profile = try primitives.polygon(testing.allocator, tol, &.{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ wide, 1 }, .{ wide, 0 }, .{ 0, 0 }, .{ 0, 1 }, .{ -1, 1 } }, &diag);
        defer profile.deinit();
        var drawn = try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 1 }, .{}, &diag);
        defer drawn.deinit();
        for (test_moves.AFFINES, 0..) |map, m| {
            var solid = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
            defer solid.deinit();
            for (SLANTS) |over| {
                const out_at: Vec3 = .{ 0, over[1] * tol.zone, 0.5 };
                const in_at: Vec3 = .{ wide, over[0] * tol.zone, 0.5 };
                const dir = vec.normalized(vec.sub(in_at, out_at)).?;
                const ends = [2]Vec3{ vec.addScaled(out_at, dir, -0.2), vec.addScaled(in_at, dir, 0.1) };
                for ([_]bool{ false, true }) |back| {
                    const from = ends[@intFromBool(back)];
                    const hits = try solid.cast(map.point(from), map.point(ends[@intFromBool(!back)]));
                    defer testing.allocator.free(hits);
                    errdefer std.debug.print("a slot {d} wide, move {d}, from {d} zones over its floor to {d}, back {}: {any}\n", .{ wide, m, over[1], over[0], back, hits });
                    var all: i32 = 0;
                    var before: i32 = 0;
                    // Two zones into the slot
                    const asked = vec.distance(from, vec.addScaled(out_at, dir, 2 * tol.zone));
                    for (hits) |hit| {
                        all += hit.crossing;
                        if (hit.t < asked) before += hit.crossing;
                    }
                    try testing.expectEqual(0, all);
                    try testing.expectEqual(-1, before);
                }
            }
        }
    }
}

test "ray cast: a ray from one block to another along the edge of what joins them, leaving the zone of the edge on the way, is out of the solid there" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    // Two blocks `wide` apart along y, joined by a post with an edge along the ray: off the edge
    // askew, by both its faces' ends, no face is under the ray and only the edge says where it
    // comes off the boundary
    for (SLANT_RUNS) |wide| {
        var post = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
        defer post.deinit();
        var placed = try transform.transform(testing.allocator, &post, &.translate(.{ 0, -0.5, -1 }), .{}, &diag);
        defer placed.deinit();
        var block = try primitives.box(testing.allocator, tol, 3, 3, 3, false, &diag);
        defer block.deinit();
        var near = try transform.transform(testing.allocator, &block, &.translate(.{ -1.5, -3, -1.5 }), .{}, &diag);
        defer near.deinit();
        var far = try transform.transform(testing.allocator, &block, &.translate(.{ -1.5, wide, -1.5 }), .{}, &diag);
        defer far.deinit();
        var half = try pipeline.boolean(testing.allocator, &placed, &near, .@"union", .{}, &diag, null);
        defer half.deinit();
        var joined = try pipeline.boolean(testing.allocator, &half, &far, .@"union", .{}, &diag, null);
        defer joined.deinit();
        for (test_moves.AFFINES, 0..) |map, m| {
            var solid = try Indexed.of(try transform.transform(testing.allocator, &joined, &map, .{}, &diag));
            defer solid.deinit();
            for (EDGE_LEAVES) |off| {
                const askew = vec.scale(.{ 1, 0, 1 }, tol.zone / @sqrt(2.0));
                const out_at = vec.addScaled(.{ 1, 0, 0 }, askew, off[0]);
                const in_at = vec.addScaled(.{ 1, wide, 0 }, askew, off[1]);
                const dir = vec.normalized(vec.sub(in_at, out_at)).?;
                const ends = [2]Vec3{ vec.addScaled(out_at, dir, -0.2), vec.addScaled(in_at, dir, 0.2) };
                for ([_]bool{ false, true }) |back| {
                    const from = ends[@intFromBool(back)];
                    const hits = try solid.cast(map.point(from), map.point(ends[@intFromBool(!back)]));
                    defer testing.allocator.free(hits);
                    errdefer std.debug.print("{d} apart, move {d}, from {d} zones off the edge to {d}, back {}: {any}\n", .{ wide, m, off[0], off[1], back, hits });
                    var all: i32 = 0;
                    var before: i32 = 0;
                    // Two zones before the far block
                    const asked = vec.distance(from, vec.addScaled(in_at, dir, -2 * tol.zone));
                    for (hits) |hit| {
                        all += hit.crossing;
                        if (hit.t < asked) before += hit.crossing;
                    }
                    try testing.expectEqual(0, all);
                    try testing.expectEqual(-1, before);
                }
            }
        }
    }
}

test "ray cast: a ray through a solid and out where a boolean lifted an edge, its faces met the wrong way round there, is in the solid all the way, both ways and in every frame" {
    // Two boxes side by side, one turned: beside the edge at their joint the ray enters the second's
    // side again 1.8 zones before it leaves the first's, and it was a touch far back where it went in
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const case: Lifted = .{ .size = .{ .{ 2, 1, 4 }, .{ 1, 2, 4 } }, .at = .{ .{ 1.00004, -5e-6, 5e-6 }, .{ 2.00002, 0.999981, 0.999995 } }, .axis = vec.Z3, .angle = 0.3, .op = .@"union" };
    var fused = try case.made(&diag);
    defer fused.deinit();
    const ends = [2]Vec3{ .{ 4.7259611562968065, -0.11367938248905396, 0.05132478412192265 }, .{ -1.1481135973215508, 2.286159702380123, 6.712673721683858 } };
    for (test_moves.AFFINES, 0..) |map, m| {
        var solid = try Indexed.of(try transform.transform(testing.allocator, &fused, &map, .{}, &diag));
        defer solid.deinit();
        for ([_]bool{ false, true }) |back| {
            const from = ends[@intFromBool(back)];
            const hits = try solid.cast(map.point(from), map.point(ends[@intFromBool(!back)]));
            defer testing.allocator.free(hits);
            errdefer std.debug.print("move {d}, back {}: {any}\n", .{ m, back, hits });
            try testing.expectEqual(2, hits.len);
            try testing.expectEqual(1, hits[0].crossing);
            try testing.expectEqual(-1, hits[1].crossing);
            try testing.expectApproxEqAbs(1.566182, hits[1].t - hits[0].t, 1e-4);
        }
    }
}

test "ray cast: a ray by a lifted edge that meets one of its faces where the other has ended is out of the solid on both sides, both ways and in every frame" {
    // The first of `LIFTED`: 16 zones before the edge the ray passes the top's surface, run on past
    // its end, and 10 zones after it goes out through the underside. The underside alone was an exit
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var common = try LIFTED[0].made(&diag);
    defer common.deinit();
    const ends = [2]Vec3{ .{ -0.0299696180211586, 1.229776916773009, 2.001926228299865 }, .{ 0.0032254799479119376, 1.2574687050638118, 1.9997709651102422 } };
    for (test_moves.AFFINES, 0..) |map, m| {
        var solid = try Indexed.of(try transform.transform(testing.allocator, &common, &map, .{}, &diag));
        defer solid.deinit();
        for ([_]bool{ false, true }) |back| {
            const hits = try solid.cast(map.point(ends[@intFromBool(back)]), map.point(ends[@intFromBool(!back)]));
            defer testing.allocator.free(hits);
            errdefer std.debug.print("move {d}, back {}: {any}\n", .{ m, back, hits });
            var all: i32 = 0;
            for (hits) |hit| all += hit.crossing;
            try testing.expectEqual(0, all);
        }
    }
}

test "containment: a point whose first ray passes a lifted edge, two faces met the wrong way round there, is where the operands say" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (LIFTED, 0..) |case, n| {
        var solid = try Indexed.of(try case.made(&diag));
        defer solid.deinit();
        const body = &solid.body;
        for (body.coedges.items) |c| {
            const edge = body.edge(c.edge);
            const a = body.point(edge.start);
            const b = body.point(edge.end);
            const normal = body.geometry.surface(body.face(body.loop(c.loop).face).surface).plane.frame.z;
            const beside = vec.normalized(vec.cross(normal, vec.sub(b, a))).?;
            const m = vec.scale(vec.add(a, b), 0.5);
            for (LIFTED_FOOT_BESIDE) |x| for (LIFTED_FOOT_OFF) |y| {
                const p = vec.addScaled(vec.addScaled(m, beside, x * tol.zone), normal, y * tol.zone);
                errdefer std.debug.print("case {d}, edge {d}, {d} beside and {d} off, {any}\n", .{ n, @backingInt(c.edge), x, y, p });
                const in = case.holds(p) orelse continue;
                try testing.expectEqual(if (in) point_in_body.Place.inside else .outside, try solid.place(p));
            };
        }
    }
}

test "ray cast: rays by lifted edges found one by one say of every point clear of the operands' walls whether it is in, both ways and in every frame" {
    for (LIFTED_RAYS, 0..) |ray, n| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var drawn = try ray.of.made(&diag);
        defer drawn.deinit();
        for (test_moves.AFFINES, 0..) |map, m| {
            var solid = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
            defer solid.deinit();
            for ([_]bool{ false, true }) |back| {
                const from = if (back) ray.to else ray.from;
                const to = if (back) ray.from else ray.to;
                const hits = try solid.cast(map.point(from), map.point(to));
                defer testing.allocator.free(hits);
                errdefer std.debug.print("ray {d}, move {d}, back {}: {any}\n", .{ n, m, back, hits });
                const length = vec.distance(from, to);
                var start: ?i32 = null;
                for (0..65) |k| {
                    const share = @as(f64, @floatFromInt(k)) / 64;
                    var want: i32 = @intFromBool(ray.of.holds(vec.addScaled(from, vec.sub(to, from), share)) orelse continue);
                    for (hits) |hit| {
                        if (hit.t < share * length) want -= hit.crossing;
                    }
                    try testing.expectEqual(start orelse want, want);
                    start = want;
                }
            }
        }
    }
}

test "ray cast: a ray through the strip between a lifted edge and the side a face is drawn with there meets the boundary there, and nowhere off the solid, both ways and in every frame" {
    // Between the edge and the side the face's loops end on neither face is, up to two zones wide.
    // More than the zone from the edge a ray went through it and met one wall alone, and along two
    // faces a little off level it touched the plane of one far outside both (find qk)
    var strips: usize = 0;
    for (LIFTED, 0..) |case, n| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var drawn = try case.made(&diag);
        defer drawn.deinit();
        for (test_moves.AFFINES, 0..) |map, m| {
            var solid = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
            defer solid.deinit();
            for (drawn.coedges.items) |c| {
                const f = drawn.loop(c.loop).face;
                const plane = drawn.geometry.surface(drawn.face(f).surface).plane;
                const edge = drawn.edge(c.edge);
                const a = drawn.point(edge.start);
                const b = drawn.point(edge.end);
                const along = vec.sub(b, a);
                if (@max(@abs(plane.height(a)), @abs(plane.height(b))) < STRIP_LIFT * tol.zone) continue;
                strips += 1;
                for (STRIP_ALONG) |share| for (STRIP_ACROSS) |across| for (STRIP_WAYS) |way| {
                    const on = vec.addScaled(a, along, share);
                    const at = vec.addScaled(on, plane.frame.z, -across * plane.height(on));
                    const beside = vec.normalized(vec.cross(plane.frame.z, along)).?;
                    const dir = vec.normalized(vec.add(vec.add(vec.scale(beside, way[0]), vec.scale(plane.frame.z, way[1])), vec.scale(vec.normalized(along).?, way[2]))).?;
                    for ([_]f64{ -1, 1 }) |sense| {
                        const from = vec.addScaled(at, dir, -sense * STRIP_RUN);
                        const to = vec.addScaled(at, dir, sense * STRIP_RUN);
                        errdefer std.debug.print("case {d}, move {d}, edge {d}, {d} along, {d} across, way {any} {d}\n", .{ n, m, @backingInt(c.edge), share, across, way, sense });
                        const hits = try solid.cast(map.point(from), map.point(to));
                        defer testing.allocator.free(hits);
                        errdefer std.debug.print("{any}\n", .{hits});
                        // It meets the boundary, at the strip itself where it does not run along the face
                        var nearest = std.math.inf(f64);
                        var sum: i32 = 0;
                        for (hits) |hit| {
                            nearest = @min(nearest, @abs(hit.t - STRIP_RUN));
                            sum += hit.crossing;
                            // And where the solid is, within its strips' width
                            try testing.expectEqual(point_in_body.Place.boundary, try point_in_body.classifyWithin(testing.allocator, &solid.body, &solid.index, hit.point, 3 * tol.zone, .{}, &solid.diag));
                        }
                        try testing.expect(nearest < if (@abs(way[1]) < STRIP_LEVEL) std.math.inf(f64) else STRIP_NEAR);
                        const start = case.holds(from) orelse continue;
                        const end = case.holds(to) orelse continue;
                        try testing.expectEqual(@as(i32, @intFromBool(end)) - @intFromBool(start), sum);
                    }
                };
            }
        }
    }
    try testing.expect(strips > 0);
}

test "containment: a point in a slot's mouth a hair past the zone from both its edges is outside, however it is turned" {
    // Every way of the table came within the zone of one edge or the other: refused, though the way
    // out between them is clear, and with it rays through the mouths of a comb's slots and a turned
    // part's grooves
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (MOUTH_ZONES) |zones| {
        const w = zones * tol.zone;
        const slotted = [_]vec.Vec2{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0.5 + w, 1 }, .{ 0.5 + w, 0.5 }, .{ 0.5, 0.5 }, .{ 0.5, 1 }, .{ 0, 1 } };
        var profile = try primitives.polygon(testing.allocator, tol, &slotted, &diag);
        defer profile.deinit();
        var drawn = try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 1 }, .{}, &diag);
        defer drawn.deinit();
        for (test_moves.AFFINES, 0..) |map, m| {
            var solid = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
            defer solid.deinit();
            for (MOUTH_UNDER) |under| {
                errdefer std.debug.print("{d} zones, move {d}, {d} under\n", .{ zones, m, under });
                try testing.expectEqual(point_in_body.Place.outside, try solid.place(map.point(.{ 0.5 + w / 2, 1 - under * tol.zone, 0.37 })));
            }
        }
    }
}

test "ray cast: a ray square through a wedge under two zones thick there goes in and out where its sides are, not at one point" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var profile = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 * @tan(0.3) } }, &diag);
    defer profile.deinit();
    var drawn = try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 1 }, .{}, &diag);
    defer drawn.deinit();
    for (test_moves.AFFINES, 0..) |map, m| {
        var wedge = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
        defer wedge.deinit();
        // Past the zone from the edge, the middle within it of both sides
        for ([_]f64{ 4, 5, 6 }) |in| {
            const hits = try wedge.cast(map.point(.{ in * tol.zone, -1, 0.5 }), map.point(.{ in * tol.zone, 1, 0.5 }));
            defer testing.allocator.free(hits);
            errdefer std.debug.print("move {d}, {d} zones in: {any}\n", .{ m, in, hits });
            try testing.expectEqual(2, hits.len);
            try testing.expectEqual(1, hits[0].crossing);
            try testing.expectApproxEqAbs(in * @tan(0.3), (hits[1].t - hits[0].t) / tol.zone, 0.05);
        }
    }
}

test "ray cast: rays about edges a boolean lifted off their faces, where the faces are met the wrong way round, are in the solid where its operands say" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    for (LIFTED, 0..) |case, n| {
        var solid = try Indexed.of(try case.made(&diag));
        defer solid.deinit();
        const body = &solid.body;
        var lifted: usize = 0;
        for (body.coedges.items) |c| {
            const edge = body.edge(c.edge);
            const a = body.point(edge.start);
            const b = body.point(edge.end);
            const face = body.face(body.loop(c.loop).face);
            const plane = body.geometry.surface(face.surface).plane;
            if (@abs(plane.height(vec.scale(vec.add(a, b), 0.5))) < 0.1 * tol.zone) continue;
            lifted += 1;
            // Across the edge along its face, and over it
            const along = vec.normalized(vec.sub(b, a)).?;
            const beside = vec.normalized(vec.cross(plane.frame.z, along)).?;
            for (LIFTED_ALONG) |share| for (LIFTED_BESIDE) |x| for (LIFTED_OVER) |y| for (LIFTED_STEEP) |steep| for ([_]f64{ 0, 0.4 }) |askew| {
                const m = vec.addScaled(vec.addScaled(vec.addScaled(a, vec.sub(b, a), share), beside, x * tol.zone), plane.frame.z, y * tol.zone);
                const dir = vec.normalized(vec.addScaled(vec.addScaled(beside, plane.frame.z, steep), along, askew)).?;
                const from = vec.addScaled(m, dir, -LIFTED_BEFORE);
                const to = vec.addScaled(m, dir, 0.05);
                errdefer std.debug.print("case {d}, from {any} to {any}\n", .{ n, from, to });
                const hits = try solid.cast(from, to);
                defer testing.allocator.free(hits);
                errdefer std.debug.print("{any}\n", .{hits});
                for ([_]Vec3{ from, to }) |p| {
                    const in = case.holds(p) orelse continue;
                    try testing.expectEqual(if (in) point_in_body.Place.inside else .outside, try solid.place(p));
                }
                // What it starts as is not in the hits
                var start: ?i32 = null;
                for (0..81) |k| {
                    const t = 1e-3 * @as(f64, @floatFromInt(k));
                    // Not beside the edge itself: one plane runs on past it over the other as far as
                    // the lift over the sine of their angle, 141 zones at 0.8°
                    if (@abs(t - LIFTED_BEFORE) < LIFTED_SLIVER) continue;
                    const in = case.holds(vec.addScaled(from, dir, t)) orelse continue;
                    var want: i32 = @intFromBool(in);
                    for (hits) |hit| {
                        if (hit.t < t) want -= hit.crossing;
                    }
                    errdefer std.debug.print("at {d} in is {}\n", .{ t, in });
                    try testing.expectEqual(start orelse want, want);
                    try testing.expect(want == 0 or want == 1);
                    start = want;
                }
            };
        }
        try testing.expect(lifted > 0);
    }
}

test "containment and ray cast: a point past the zone from an edge or a corner is off the boundary whichever way, beside it square too, and a ray from there meets the solid as one from farther" {
    // The band was read about each face as far as its edge's band reached along the face, so by a
    // square edge to the square's corner, √2 of the zone, and a ray that started there on the
    // boundary was in the solid it only touched
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 10, 10, 10, false, &diag);
    defer box.deinit();
    var column = try primitives.cylinder(testing.allocator, tol, 10, 10, false, &diag);
    defer column.deinit();
    // Their edge at the top: over the box's side at x = 10, and round the column's rim; and the
    // box's corner
    const Beside = struct { body: *const Body, at: Vec3, out: Vec3 };
    for ([_]Beside{
        .{ .body = &box, .at = .{ 10, 4, 10 }, .out = vec.X3 },
        .{ .body = &box, .at = .{ 10, 10, 10 }, .out = vec.normalized(.{ 1, 1, 0 }).? },
        .{ .body = &column, .at = .{ 10, 0, 10 }, .out = vec.X3 },
        .{ .body = &column, .at = .{ 6, 8, 10 }, .out = .{ 0.6, 0.8, 0 } },
    }) |beside| for (test_moves.AFFINES, 0..) |map, m| {
        var solid = try Indexed.of(try transform.transform(testing.allocator, beside.body, &map, .{}, &diag));
        defer solid.deinit();
        for (CORNER_OFF) |off| for (CORNER_WAYS) |way| {
            const dir = vec.normalized(vec.add(vec.scale(beside.out, way), vec.Z3)).?;
            const p = vec.addScaled(beside.at, dir, off * tol.zone);
            errdefer std.debug.print("{any}, move {d}, {d} zones off, {d} out to one up\n", .{ beside.at, m, off, way });
            const place = try solid.place(map.point(p));
            try testing.expectEqual(if (off < 1) point_in_body.Place.boundary else .outside, place);
            // Into the solid from there: once in, never out
            const within = vec.addScaled(vec.addScaled(beside.at, beside.out, -2), vec.Z3, -3);
            const hits = try solid.cast(map.point(p), map.point(within));
            defer testing.allocator.free(hits);
            var depth: i32 = 0;
            for (hits) |hit| depth += hit.crossing;
            if (off > 1) try testing.expectEqual(1, depth);
        };
    };
}

test "containment and ray cast: a ray square through a free-form wall near its end meets it, and points beside it there are on their side, extruded and turned, every way (find pp: the solver left the wall's box and never came back)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (PARABOLAS) |half| for ([_]bool{ false, true }) |turned| {
        const apart: f64 = if (turned) 2 * half else 0;
        var sheet = try test_bodies.parabolaSheet(testing.allocator, tol, half, apart, &diag);
        defer sheet.deinit();
        var made = if (turned)
            try sweep.revolve(testing.allocator, &sheet, vec.ZERO3, vec.Y3, 2 * PI, .{}, &diag)
        else
            try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 2 * half }, .{}, &diag);
        defer made.deinit();
        for (test_moves.MOVES) |move| {
            var solid = try Indexed.of(try transform.transform(testing.allocator, &made, &move.affine, .{}, &diag));
            defer solid.deinit();
            for (PARABOLA_FROM_END, 0..) |share, i| for ([_]f64{ -1, 1 }) |side| {
                const x = side * half * (1 - share);
                // Into the solid, square to the wall in the sheet's plane
                const into = vec.normalized(Vec3{ -2 * x, 1, 0 }).?;
                const wall: Vec3 = .{ x + apart, x * x, if (turned) 0 else half };
                errdefer std.debug.print("half {d}, turned {}, {s}, {d} of it from an end, side {d}\n", .{ half, turned, move.name, share, side });
                for (PARABOLA_BESIDE) |zones| for ([_]f64{ -1, 1 }) |way| {
                    const p = vec.addScaled(wall, into, way * zones * tol.zone);
                    // In by the parabola and the lid, where it is clear of both
                    const over = p[1] - (p[0] - apart) * (p[0] - apart);
                    if (@abs(half * half - p[1]) < 3 * tol.zone or @abs(p[0] - apart) >= half) continue;
                    const want: point_in_body.Place = if (over > 0 and p[1] < half * half) .inside else .outside;
                    try testing.expectEqual(want, try solid.place(move.affine.point(p)));
                };
                // Through the wall there: from out of it to within it, by whatever lies past
                const lean = PARABOLA_LEANS[i % PARABOLA_LEANS.len];
                const dir = vec.normalized(vec.addScaled(into, vec.Z3, @tan(lean))).?;
                const back = 0.01 * half * share;
                const hits = try solid.cast(move.affine.point(vec.addScaled(wall, dir, -back)), move.affine.point(vec.addScaled(wall, dir, back)));
                defer testing.allocator.free(hits);
                try testing.expectEqual(1, hits.len);
                try testing.expectEqual(1, hits[0].crossing);
                try testing.expectApproxEqAbs(back, hits[0].t, tol.zone);
            };
        }
    };
}

test "containment: a point a hair past the zone from three edges about a corner, each shutting out half of all the ways, is placed in every frame" {
    // A wedge under a block, its top 1.99 zones under the block's bottom and joined to it: at its
    // corner the point is 1.002, 1.008 and 1.027 zones from the three edges there, and every way of
    // the table and of those square to one edge came within the zone of another (`limit_exceeded`)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const r = 1e5;
    var block = try hull_mod.hull(testing.allocator, tol, &.{ .{ -r, -r, 0 }, .{ 2 * r, -r, 0 }, .{ -r, 2 * r, 0 }, .{ 2 * r, -r, 1000 } }, &diag);
    defer block.deinit();
    const top = -1.99 * tol.zone;
    var wedge = try hull_mod.hull(testing.allocator, tol, &.{ .{ 0, 0, top }, .{ 3 * r, 0, top }, .{ 0, 1000, top }, .{ 0, 0, top - r }, .{ 3 * r, 0, top - r }, .{ 0, 1000, top - r } }, &diag);
    defer wedge.deinit();
    var drawn = try pipeline.boolean(testing.allocator, &block, &wedge, .@"union", .{}, &diag, null);
    defer drawn.deinit();
    const p: Vec3 = .{ 2.2443940893554897e-6, 999.9999928207069, -1.002397462622167e-5 };
    for (test_moves.AFFINES, 0..) |map, m| {
        errdefer std.debug.print("move {d}\n", .{m});
        var solid = try Indexed.of(try transform.transform(testing.allocator, &drawn, &map, .{}, &diag));
        defer solid.deinit();
        try testing.expectEqual(point_in_body.Place.inside, try solid.place(map.point(p)));
    }
}

test "containment: a point past the tip of a cone about as flat as it is tall is off it past the zone, its foot on the other nappe no place of the face" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for (TIP_CONES) |cone| {
        var solid = try Indexed.of(try primitives.cone(testing.allocator, tol, cone[1], 0, cone[0], false, &diag));
        defer solid.deinit();
        for (0..64) |i| for (TIP_ZONES) |zones| for (0..40) |k| {
            const a = 0.1 * @as(f64, @floatFromInt(i));
            const lean = 0.017 * @as(f64, @floatFromInt(k));
            const off = zones * tol.zone;
            const p: Vec3 = .{ off * @sin(lean) * @cos(a), off * @sin(lean) * @sin(a), cone[0] + off * @cos(lean) };
            // Above the tip's own cone of normals the tip is the nearest place
            if (@tan(lean) > cone[0] / cone[1]) continue;
            errdefer std.debug.print("cone {any}, {d} zones, lean {d}, about {d}\n", .{ cone, zones, lean, a });
            try testing.expectEqual(point_in_body.Place.outside, try solid.place(p));
        };
    }
}

test "containment: a point outside beside a thin tip whose edge lies off its face's plane is outside in every frame, the face across running on past that plane" {
    // What a block and a wedge share, in a block: the wedge's tip has its edge on the source's line
    // and off the plane of one face (D28), and the face across it runs on past that plane as far as
    // the edge. The point is 2.3 zones out of the tip; a ray met the run-on piece from behind before
    // it came to the strip beside the edge (`inside`, turned about z)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var post = try primitives.box(testing.allocator, tol, 0.003, 0.003, 0.003, false, &diag);
    defer post.deinit();
    var turned = try transform.transform(testing.allocator, &post, &mat.Affine.translate(.{ -0.000981, -0.00098, 0 }).compose(&.rotate(vec.Z3, 0.006817465370540133)), .{}, &diag);
    defer turned.deinit();
    const low: Vec3 = .{ 0, -0.0009810801100268492, -0.001 };
    var corners: [6]Vec3 = undefined;
    for ([_]Vec3{ .{ 0, 0, 0 }, .{ 0.001, 0, 0 }, .{ 0, 0.0003, 0 } }, 0..) |c, i| {
        corners[i] = vec.add(low, c);
        corners[i + 3] = vec.add(corners[i], .{ 0, 0, 0.002 });
    }
    var wedge = try hull_mod.hull(testing.allocator, tol, &corners, &diag);
    defer wedge.deinit();
    var tip = try pipeline.boolean(testing.allocator, &turned, &wedge, .intersection, .{}, &diag, null);
    defer tip.deinit();
    var block = try primitives.box(testing.allocator, tol, 0.004, 0.004, 0.004, false, &diag);
    defer block.deinit();
    var placed = try transform.transform(testing.allocator, &block, &.translate(.{ -0.00002, -0.00002660895630792753, 0 }), .{}, &diag);
    defer placed.deinit();
    var drawn = try pipeline.boolean(testing.allocator, &tip, &placed, .@"union", .{}, &diag, null);
    defer drawn.deinit();
    const p: Vec3 = .{ 0.0009112630672150196, -0.0009900607317645538, 0.00040469337175905726 };
    for (0..64) |i| {
        errdefer std.debug.print("turned {d} tenths\n", .{i});
        var solid = try Indexed.of(try transform.transform(testing.allocator, &drawn, &.rotate(vec.Z3, 0.1 * @as(f64, @floatFromInt(i))), .{}, &diag));
        defer solid.deinit();
        try testing.expectEqual(point_in_body.Place.outside, try solid.place(mat.Affine.rotate(vec.Z3, 0.1 * @as(f64, @floatFromInt(i))).point(p)));
    }
}

test "ray cast: the short stretch between a wall and the ball about a corner tells what is between them: every point clear of the walls is on the side the crossings say" {
    // A box a hair over a wedge, two corners 1.9 zones apart and a ray by both: it is clear of the
    // walls only for the bit between one's ball and the other's, which no wall and no edge run on
    // past its end marks out. Not looked for there, the ray was out of the solid from the first
    // corner on, two zones early
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{diag});
    var box = try primitives.box(testing.allocator, tol, 2, 1, 1, false, &diag);
    defer box.deinit();
    var over = try transform.transform(testing.allocator, &box, &mat.Affine.translate(CORNER_BOX).compose(&.rotate(.{ 0.6, 0.8, 0 }, CORNER_LEAN)), .{}, &diag);
    defer over.deinit();
    var profile = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 2 } }, &diag);
    defer profile.deinit();
    var wedge = try sweep.extrude(testing.allocator, &profile, .{ 0, 0, 2 }, .{}, &diag);
    defer wedge.deinit();
    var under = try transform.transform(testing.allocator, &wedge, &.translate(CORNER_WEDGE), .{}, &diag);
    defer under.deinit();
    var joined = try pipeline.boolean(testing.allocator, &over, &under, .@"union", .{}, &diag, null);
    defer joined.deinit();
    const length = vec.distance(CORNER_RAY[0], CORNER_RAY[1]);
    for (test_moves.AFFINES, 0..) |map, m| {
        var solid = try Indexed.of(try transform.transform(testing.allocator, &joined, &map, .{}, &diag));
        defer solid.deinit();
        for ([_]bool{ false, true }) |back| {
            const ends = [2]Vec3{ map.point(CORNER_RAY[@intFromBool(back)]), map.point(CORNER_RAY[@intFromBool(!back)]) };
            const hits = try solid.cast(ends[0], ends[1]);
            defer testing.allocator.free(hits);
            errdefer std.debug.print("move {d}, back {}: {any}\n", .{ m, back, hits });
            const starts_in = try solid.place(ends[0]) == .inside;
            var clear: usize = 0;
            const steps: usize = @ceil(length / (CORNER_STEP * tol.zone));
            for (0..steps) |i| {
                const s = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
                const place = try solid.place(vec.lerp(ends[0], ends[1], s));
                if (place == .boundary) continue;
                clear += 1;
                var sum: i32 = 0;
                for (hits) |hit| {
                    if (hit.t < s * length) sum += hit.crossing;
                }
                try testing.expectEqual(@as(i32, @intFromBool(place == .inside)) - @intFromBool(starts_in), sum);
            }
            try testing.expect(clear > 0);
        }
    }
}

test "ray cast: a ray in the solid that ends on a step's inner corner's wall, touching the corner on the way, never goes in twice, both ways" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 1, 1 }, .{ 1, 2 }, .{ 0, 2 } }, &diag);
    defer sheet.deinit();
    var solid = try Indexed.of(try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1.5 }, .{}, &diag));
    defer solid.deinit();
    for ([_]bool{ false, true }) |back| {
        const hits = try solid.cast(STEP_RAY[@intFromBool(back)], STEP_RAY[@intFromBool(!back)]);
        defer testing.allocator.free(hits);
        errdefer std.debug.print("back {}: {any}\n", .{ back, hits });
        // By turns, whichever is first: an end is on the boundary, neither in nor out
        try testing.expect(hits.len > 0);
        for (hits[1..], hits[0 .. hits.len - 1]) |hit, last| try testing.expectEqual(-last.crossing, hit.crossing);
    }
}

test "ray cast: a ray straight away from a ball's seam, from a place inside it up to two zones off, has only the place it goes out at" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var ball = try primitives.sphere(testing.allocator, tol, 1, &diag);
    defer ball.deinit();
    for (test_moves.AFFINES) |map| {
        var solid = try Indexed.of(try transform.transform(testing.allocator, &ball, &map, .{}, &diag));
        defer solid.deinit();
        for ([_]f64{ 1.1, 1.5, 1.9, 2.5 }) |zones| for (0..24) |k| {
            const angle = 2 * PI * @as(f64, @floatFromInt(k)) / 24;
            const out: Vec3 = .{ @cos(angle), @sin(angle), 0 };
            const hits = try solid.cast(map.point(vec.scale(out, 1 - zones * tol.zone)), map.point(vec.scale(out, -2)));
            defer testing.allocator.free(hits);
            errdefer std.debug.print("{d} zones, way {d}: {any}\n", .{ zones, k, hits });
            try testing.expectEqual(1, hits.len);
            try testing.expectEqual(-1, hits[0].crossing);
            try testing.expectApproxEqAbs(2 - zones * tol.zone, hits[0].t, 1e-9);
        };
    }
}
