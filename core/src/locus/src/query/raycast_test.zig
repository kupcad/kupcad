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
const transform = @import("../construct/transform.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const FaceIndex = @import("index.zig").FaceIndex;
const in_face = @import("in_face.zig");
const point_in_body = @import("point_in_body.zig");
const raycast = @import("raycast.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
const CLOSE = 1e-9;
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
                found = found orelse raycast.edgePass(body, types.EdgeIndex.of(@intCast(e)), a, b, tol.zone);
            }
            try testing.expectEqual(case.passes, found != null);
            if (found) |p| try testing.expectApproxEqAbs(@as(f64, 0), vec.distance(p, .{ r * c, r * s, 5 + case.off }), 1e-6);
        }
    }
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
