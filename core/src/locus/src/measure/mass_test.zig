//! Volumes, areas and centres of mass against closed forms, on every primitive and sweep, under
//! moves and scales; genus by shells.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const geometry = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const sweep = @import("../construct/sweep.zig");
const sew = @import("../construct/sew.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("mass.zig");
const integrals = @import("../topology/integrals.zig");
const traverse = @import("../topology/traverse.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// How close the quadrature gets to a closed form, relative.
const CLOSE = 1e-9;
/// The radius of rings thin beside it.
const RING: f64 = 1000;
/// Far from the origin: coordinates of 1e5, where one's ulp is 1.5e-11.
const FAR: vec.Vec3 = .{ 1e5, -2e5, 3e5 };

fn expectMeasures(body: *const Body, volume: f64, area: f64) !void {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const m = try mass.mass(body, .{}, &diag);
    try testing.expectApproxEqRel(volume, m.volume, CLOSE);
    try testing.expectApproxEqRel(area, m.area, CLOSE);
    try testing.expect(m.volume_error <= CLOSE * @max(volume, 1));
    try testing.expect(m.area_error <= CLOSE * @max(area, 1));
}

test "mass: the primitives measure their closed forms" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    try expectMeasures(&box, 24, 2 * (6 + 12 + 8));

    var cyl = try primitives.cylinder(testing.allocator, tol, 2, 5, true, &diag);
    defer cyl.deinit();
    try expectMeasures(&cyl, PI * 4 * 5, 2 * PI * 2 * 5 + 2 * PI * 4);

    var sphere = try primitives.sphere(testing.allocator, tol, 3, &diag);
    defer sphere.deinit();
    try expectMeasures(&sphere, 4.0 / 3.0 * PI * 27, 4 * PI * 9);

    // A frustum: r1 = 2 to r2 = 1 over h = 3; its slant is √(9 + 1)
    var frustum = try primitives.cone(testing.allocator, tol, 2, 1, 3, false, &diag);
    defer frustum.deinit();
    const slant = @sqrt(10.0);
    try expectMeasures(&frustum, PI * 3 / 3.0 * (4 + 2 + 1), PI * (2 + 1) * slant + PI * 4 + PI * 1);

    var pointed = try primitives.cone(testing.allocator, tol, 2, 0, 3, false, &diag);
    defer pointed.deinit();
    try expectMeasures(&pointed, PI * 4 * 3 / 3.0, PI * 2 * @sqrt(13.0) + PI * 4);

    var torus = try primitives.torus(testing.allocator, tol, 5, 2, &diag);
    defer torus.deinit();
    try expectMeasures(&torus, 2 * PI * PI * 5 * 4, 4 * PI * PI * 5 * 2);

    // A polyhedron: the unit tetrahedron scaled by 10
    const pts = [_]vec.Vec3{ .{ 0, 0, 0 }, .{ 10, 0, 0 }, .{ 0, 10, 0 }, .{ 0, 0, 10 } };
    const tris = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 } };
    var tet = try primitives.polyhedron(testing.allocator, tol, &pts, &tris, &diag);
    defer tet.deinit();
    try expectMeasures(&tet, 1000.0 / 6.0, 3 * 50 + 50 * @sqrt(3.0));
}

test "mass: sheets have their area and no volume" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sq = try primitives.square(testing.allocator, tol, 4, 3, true, &diag);
    defer sq.deinit();
    try expectMeasures(&sq, 0, 12);
    var ci = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer ci.deinit();
    try expectMeasures(&ci, 0, PI * 4);
    const outer = [_]vec.Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]vec.Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var plate = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
    defer plate.deinit();
    try expectMeasures(&plate, 0, 100 - 4);
}

test "mass: sweeps measure their closed forms, and a move keeps them while a scale cubes and squares them" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const outer = [_]vec.Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]vec.Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var plate = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
    defer plate.deinit();
    var slab = try sweep.extrude(testing.allocator, &plate, .{ 0, 0, 3 }, .{}, &diag);
    defer slab.deinit();
    try expectMeasures(&slab, 96 * 3, 2 * 96 + 40 * 3 + 8 * 3);

    var ci = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer ci.deinit();
    var drum = try sweep.extrude(testing.allocator, &ci, .{ 0, 0, 5 }, .{}, &diag);
    defer drum.deinit();
    try expectMeasures(&drum, PI * 4 * 5, 2 * PI * 2 * 5 + 2 * PI * 4);

    // A ring: the square x ∈ [1, 3], y ∈ [0, 3] turned about z
    var sq = try primitives.square(testing.allocator, tol, 2, 3, false, &diag);
    defer sq.deinit();
    var shifted = try transform.transform(testing.allocator, &sq, &mat.Affine.translate(.{ 1, 0, 0 }), .{}, &diag);
    defer shifted.deinit();
    var profile = try transform.transform(testing.allocator, &shifted, &mat.Affine.rotate(vec.X3, PI / 2.0), .{}, &diag);
    defer profile.deinit();
    var ring = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, 2 * PI, .{}, &diag);
    defer ring.deinit();
    const ring_volume = PI * (9 - 1) * 3;
    const ring_area = 2 * PI * (3 + 1) * 3 + 2 * PI * (9 - 1);
    try expectMeasures(&ring, ring_volume, ring_area);
    var quarter = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, PI / 2.0, .{}, &diag);
    defer quarter.deinit();
    try expectMeasures(&quarter, ring_volume / 4.0, ring_area / 4.0 + 2 * 6);

    // A cone by revolution, with its apex on the axis
    var tri = try primitives.polygon(testing.allocator, tol, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 0, 3 } }, &diag);
    defer tri.deinit();
    var tri_up = try transform.transform(testing.allocator, &tri, &mat.Affine.rotate(vec.X3, PI / 2.0), .{}, &diag);
    defer tri_up.deinit();
    var cone = try sweep.revolve(testing.allocator, &tri_up, vec.ZERO3, vec.Z3, 2 * PI, .{}, &diag);
    defer cone.deinit();
    try expectMeasures(&cone, PI * 4 * 3 / 3.0, PI * 2 * @sqrt(13.0) + PI * 4);

    // Moved and turned: the same; scaled by 2: eight and four times
    const move = mat.Affine.translate(.{ 7, -3, 2 }).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7));
    var moved = try transform.transform(testing.allocator, &ring, &move, .{}, &diag);
    defer moved.deinit();
    try expectMeasures(&moved, ring_volume, ring_area);
    var scaled = try transform.transform(testing.allocator, &ring, &mat.Affine.scaleBy(.{ 2, 2, 2 }), .{}, &diag);
    defer scaled.deinit();
    try expectMeasures(&scaled, 8 * ring_volume, 4 * ring_area);
}

test "mass: a body far from the origin measures what it does at the origin" {
    // About the origin, a 2-unit box out here measured 4.5e-7 off: its faces' terms were
    // the size of the distance times the face, cancelling to the box's volume
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const far = mat.Affine.translate(FAR).compose(&mat.Affine.rotate(vec.normalized(.{ 1, 1, 0 }).?, PI / 4.0));
    var cube = try primitives.box(testing.allocator, tol, 2, 2, 2, true, &diag);
    defer cube.deinit();
    var far_cube = try transform.transform(testing.allocator, &cube, &far, .{}, &diag);
    defer far_cube.deinit();
    try expectMeasures(&far_cube, 8, 24);
    // Curved faces and arcs: a cylinder
    var drum = try primitives.cylinder(testing.allocator, tol, 2, 5, true, &diag);
    defer drum.deinit();
    var far_drum = try transform.transform(testing.allocator, &drum, &far, .{}, &diag);
    defer far_drum.deinit();
    try expectMeasures(&far_drum, PI * 4 * 5, 2 * PI * 2 * 5 + 2 * PI * 4);
}

test "mass: a boolean's result with gapped vertices measures the same beside a far part as alone" {
    // The nightly solids fuzzer (run 43585380964): a result's loops close only to their
    // vertices' gaps (each edge on its source's line, its ends at a merged vertex), and
    // their areas were taken about the body's centre, which a plate far from the part moved
    // 50 units off it: the union measured 4e-4 under OpenCascade's reading of its faces.
    // Two boxes 9e-6 apart at an edge, united, leave corners with a gap of 6.4e-6
    const pipeline = @import("../boolean/pipeline.zig");
    const helpers = @import("../boolean/pipeline_test.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var p = try helpers.box(.{ 0, 0, 0 }, .{ 1, 1, 1 });
    defer p.deinit();
    var q = try helpers.box(.{ 1.000009, 1.000009, 0 }, .{ 2, 2, 1 });
    defer q.deinit();
    var gapped = try pipeline.boolean(testing.allocator, &p, &q, .@"union", .{}, &diag, null);
    defer gapped.deinit();
    var max_gap: f64 = 0;
    for (gapped.vertices.items) |v| max_gap = @max(max_gap, v.gap);
    try testing.expect(max_gap > 6e-6);
    const alone = try mass.mass(&gapped, .{}, &diag);
    var far = try helpers.box(.{ 100, 100, 0 }, .{ 101, 101, 1 });
    defer far.deinit();
    var both = try pipeline.boolean(testing.allocator, &gapped, &far, .@"union", .{}, &diag, null);
    defer both.deinit();
    const together = try mass.mass(&both, .{}, &diag);
    try testing.expectApproxEqAbs(alone.volume + 1, together.volume, CLOSE);
    try testing.expectApproxEqAbs(alone.area + 6, together.area, CLOSE);
    // Two shells far apart balance as their volumes
    const near = (try mass.centre(&gapped, .{}, &diag)).?;
    const between = vec.scale(vec.addScaled(.{ 100.5, 100.5, 0.5 }, near.point, alone.volume), 1 / (alone.volume + 1));
    const got = (try mass.centre(&both, .{}, &diag)).?;
    try testing.expect(vec.distance(between, got.point) <= CLOSE);
    try testing.expect(got.off <= CLOSE);
}

test "centre of mass: a room off the middle, a move and a scale" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const pipeline = @import("../boolean/pipeline.zig");
    const helpers = @import("../boolean/pipeline_test.zig");
    var block = try helpers.box(.{ 0, 0, 0 }, .{ 10, 10, 10 });
    defer block.deinit();
    var inside = try helpers.box(.{ 1, 2, 3 }, .{ 3, 6, 9 });
    defer inside.deinit();
    var room = try pipeline.boolean(testing.allocator, &block, &inside, .difference, .{}, &diag, null);
    defer room.deinit();
    try testing.expectEqual(2, room.shells.items.len);
    const want: vec.Vec3 = .{ (5000.0 - 2 * 48) / 952.0, (5000.0 - 4 * 48) / 952.0, (5000.0 - 6 * 48) / 952.0 };
    const turn = mat.Affine.rotate(vec.normalized(.{ 1, 2, 0.5 }).?, 0.7);
    for ([_]mat.Affine{ .identity, turn, .mirror(vec.X3), .scaleBy(@splat(1e-1)), .scaleBy(@splat(1e5)), mat.Affine.translate(FAR).compose(&turn) }) |move| {
        var moved = try transform.transform(testing.allocator, &room, &move, .{}, &diag);
        defer moved.deinit();
        const got = (try mass.centre(&moved, .{}, &diag)).?;
        const size = 10 * vec.length(move.linear[0..3].*);
        try testing.expect(vec.distance(move.point(want), got.point) <= got.off + 1e-15 * size);
        // 4e5 out an ulp is 1e8 times the one at 1e-1
        try testing.expect(got.off <= 100 * CLOSE * @max(size, 1));
    }
}

test "centre of mass: a wall, a cap or a side half a zone off its edges moves it as far as the solid between the faces is moved, whichever way the shell is thinnest" {
    // By its caps' planes and its wall alone a disc's or a rod's moments are open by the ribbons
    // between, which carry as much as what the faces moved by
    const gap = tol.zone / 2;
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const close = 20 * gap * gap;
    for ([_]f64{ 1, 4 }) |high| for ([_]mat.Affine{ .identity, .rotate(.{ 0.36, 0.48, 0.8 }, 2.1) }) |turn| {
        errdefer std.debug.print("{d} high\n", .{high});
        var upright = try primitives.cylinder(testing.allocator, tol, 1, high, false, &diag);
        defer upright.deinit();
        var body = try transform.transform(testing.allocator, &upright, &turn, .{}, &diag);
        defer body.deinit();
        // The wall aside: a slanted ribbon from one rim out to the other, all round
        const frame = &body.geometry.cylinders.items[0].frame;
        const origin = frame.origin;
        const aside = vec.scale(vec.normalized(vec.add(frame.x, vec.scale(frame.y, 0.4))).?, gap);
        frame.origin = vec.add(origin, aside);
        const wide = (try mass.centre(&body, .{}, &diag)).?;
        try testing.expect(vec.distance(vec.add(turn.point(.{ 0, 0, high / 2 }), aside), wide.point) <= close);
        frame.origin = origin;
        // The upper cap over its rim
        for (body.faces.items) |f| if (f.surface.kind == .plane) {
            const plane = &body.geometry.planes.items[f.surface.index].frame;
            const outward = if (f.same_sense) plane.z else vec.neg(plane.z);
            if (vec.dot(outward, turn.vector(vec.Z3)) > 0) plane.origin = vec.addScaled(plane.origin, outward, gap);
        };
        const long = (try mass.centre(&body, .{}, &diag)).?;
        try testing.expect(vec.distance(turn.point(.{ 0, 0, (high + gap) / 2 }), long.point) <= close);
        // A box with one side out of its edges
        for ([_]vec.Vec3{ vec.X3, vec.Y3, vec.Z3 }) |side| {
            var given = try primitives.box(testing.allocator, tol, 2, 3, high, false, &diag);
            defer given.deinit();
            var box = try transform.transform(testing.allocator, &given, &turn, .{}, &diag);
            defer box.deinit();
            for (box.faces.items) |f| {
                const plane = &box.geometry.planes.items[f.surface.index].frame;
                const outward = if (f.same_sense) plane.z else vec.neg(plane.z);
                if (vec.dot(outward, turn.vector(side)) > 0.9) plane.origin = vec.addScaled(plane.origin, outward, gap);
            }
            const got = (try mass.centre(&box, .{}, &diag)).?;
            const want = turn.point(vec.addScaled(.{ 1, 1.5, high / 2 }, side, gap / 2));
            try testing.expect(vec.distance(want, got.point) <= close);
        }
    };
}

test "mass: a boolean's result with a gapped vertex measures the same about any point: the plate it was merged onto, and the part outside" {
    // The 10K fuzz session (2026-11-14): a hull's corner 1.95e-4 inside a plate's side and
    // on its top, merged onto their edge. The union's faces through it close to that gap
    // only, and taken about the union's own centre, the plate's, 50 units off, they
    // measured 0.0084 over the plate and the hull's part outside it (the difference, whose
    // centre is beside the corner). Each face now as the cone from its first vertex over
    // its boundary closed through its vertices: the result's faces are a closed surface
    // whose volume is the same about any point.
    const pipeline = @import("../boolean/pipeline.zig");
    const helpers = @import("../boolean/pipeline_test.zig");
    const trim = @import("../boolean/trim.zig");
    const hull = @import("../construct/hull.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const coarse = Tolerance.fromZone(1e-4);
    var whole = try hull.hull(testing.allocator, tol, &.{ .{ 1.999995, 2, 2e-5 }, .{ -5e-6, 1, 4.00002 }, .{ 3.999995, 2, 4.00002 }, .{ 1.999995, 2.5, 2.00002 } }, &diag);
    defer whole.deinit();
    var part = try trim.trimByPlane(testing.allocator, &whole, .{ 1, 0, 0 }, 0.5, .{}, &diag, null);
    defer part.deinit();
    const side = 2 - 2.0000000138555834e-4;
    var plate = try helpers.boxAt(coarse, .{ side, -97.5, 1.5 }, .{ side + 50, 2.5, 2.5 });
    defer plate.deinit();
    var report = pipeline.Report.init(testing.allocator);
    defer report.deinit();
    var joined = try pipeline.boolean(testing.allocator, &part, &plate, .@"union", .{}, &diag, &report);
    defer joined.deinit();
    try testing.expect(report.max_gap > 1.9e-4);
    var outside = try pipeline.boolean(testing.allocator, &part, &plate, .difference, .{}, &diag, null);
    defer outside.deinit();
    const u = try mass.mass(&joined, .{}, &diag);
    const p = try mass.mass(&plate, .{}, &diag);
    const d = try mass.mass(&outside, .{}, &diag);
    // But for the dent the corner makes in the side: the cones over its pieces about the
    // corner, at most its gap times the strip of the side the hull crosses (0.75 of it)
    try testing.expectApproxEqAbs(p.volume + d.volume, u.volume, report.max_gap * 0.75);
}

test "mass: a curved face part of the zone off its edges measures the volume its edges bound, however far they lie from the shell's middle (find oz)" {
    // A thin ring far from its axis, turned most of the way, its outer side's cone leaning half
    // a zone more than its edges say: they bound the same solid still, and the measure is off by
    // no more than the skin. Left open along the rim, it was off by the gap's area times the
    // distance from the rim's plane to the middle of the shell's box, which a tilt makes as
    // large as the ring: 15 % of the volume
    const high = 0.1;
    const ring_profile = [_]Vec2{ .{ RING, 0 }, .{ RING + 0.01, 0 }, .{ RING + 0.05, high }, .{ RING, high } };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(testing.allocator, tol, &ring_profile, &diag);
    defer sheet.deinit();
    for ([_]mat.Affine{ .identity, .rotate(.{ 0.36, 0.48, 0.8 }, 2.1) }) |tilt| for ([_]f64{ 3, 2 * PI }) |angle| {
        var moved = try transform.transform(testing.allocator, &sheet, &tilt, .{}, &diag);
        defer moved.deinit();
        var ring = try sweep.revolve(testing.allocator, &moved, vec.ZERO3, tilt.vector(vec.Y3), angle, .{}, &diag);
        defer ring.deinit();
        const before = try mass.mass(&ring, .{}, &diag);
        ring.geometry.cones.items[0].half_angle += tol.zone / 2 / high;
        const after = try mass.mass(&ring, .{}, &diag);
        try testing.expectApproxEqAbs(before.volume, after.volume, before.area * tol.zone);
    };
}

test "mass: a wall and a cap half a zone off their common arcs are closed by the ribbons between, whichever way the shell is thinnest" {
    // Along its axis a disc's caps alone carry the flux, and what lies between them and the wall;
    // across it a rod's wall alone, and what lies between it and the caps' planes. Left open,
    // either measured the shape its edges bound for the one its faces do, 3e-5 off
    const gap = tol.zone / 2;
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]f64{ 1, 4 }) |high| for ([_]mat.Affine{ .identity, .rotate(.{ 0.36, 0.48, 0.8 }, 2.1) }) |turn| {
        errdefer std.debug.print("{d} high\n", .{high});
        var upright = try primitives.cylinder(testing.allocator, tol, 1, high, false, &diag);
        defer upright.deinit();
        var body = try transform.transform(testing.allocator, &upright, &turn, .{}, &diag);
        defer body.deinit();
        body.geometry.cylinders.items[0].r += gap;
        const wide = try mass.mass(&body, .{}, &diag);
        try testing.expectApproxEqAbs(PI * (1 + gap) * (1 + gap) * high, wide.volume, 10 * gap * gap);
        body.geometry.cylinders.items[0].r = 1;
        for (body.faces.items) |f| if (f.surface.kind == .plane) {
            const frame = &body.geometry.planes.items[f.surface.index].frame;
            frame.origin = vec.addScaled(frame.origin, if (f.same_sense) frame.z else vec.neg(frame.z), gap);
        };
        const long = try mass.mass(&body, .{}, &diag);
        try testing.expectApproxEqAbs(PI * (high + 2 * gap), long.volume, 10 * gap * gap);
    };
}

test "genus: a sphere 0, a torus 1, a slab with a hole 1, as the mesh engine counts them" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sphere = try primitives.sphere(testing.allocator, tol, 3, &diag);
    defer sphere.deinit();
    try testing.expectEqual(@as(i32, 0), try mass.genus(&sphere, &diag));
    var box = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    try testing.expectEqual(@as(i32, 0), try mass.genus(&box, &diag));
    var torus = try primitives.torus(testing.allocator, tol, 5, 2, &diag);
    defer torus.deinit();
    try testing.expectEqual(@as(i32, 1), try mass.genus(&torus, &diag));
    const outer = [_]vec.Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const inner = [_]vec.Vec2{ .{ 2, 2 }, .{ 2, 4 }, .{ 4, 4 }, .{ 4, 2 } };
    var plate = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
    defer plate.deinit();
    var slab = try sweep.extrude(testing.allocator, &plate, .{ 0, 0, 3 }, .{}, &diag);
    defer slab.deinit();
    try testing.expectEqual(@as(i32, 1), try mass.genus(&slab, &diag));
    try testing.expectEqual(@as(i32, 0), try mass.genus(&plate, &diag));
}

test "integrals: a shell's sense is its measure's sign: every curved primitive faces out, a revolved cavity in" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var cyl = try primitives.cylinder(testing.allocator, tol, 2, 5, true, &diag);
    defer cyl.deinit();
    var sphere = try primitives.sphere(testing.allocator, tol, 3, &diag);
    defer sphere.deinit();
    var cone = try primitives.cone(testing.allocator, tol, 2, 0, 3, false, &diag);
    defer cone.deinit();
    var torus = try primitives.torus(testing.allocator, tol, 5, 2, &diag);
    defer torus.deinit();
    // A square x ∈ [1, 5], y ∈ [0, 4] with a hole x, y ∈ [2, 4] × [1, 3], stood up and
    // turned about z: a ring about a ring-shaped cavity of 2π · 3 · 4 (Pappus)
    const outer = [_]vec.Vec2{ .{ 1, 0 }, .{ 5, 0 }, .{ 5, 4 }, .{ 1, 4 } };
    const inner = [_]vec.Vec2{ .{ 2, 1 }, .{ 2, 3 }, .{ 4, 3 }, .{ 4, 1 } };
    var section = try primitives.polygonsEvenOdd(testing.allocator, tol, &.{ &outer, &inner }, &diag);
    defer section.deinit();
    var profile = try transform.transform(testing.allocator, &section, &mat.Affine.rotate(vec.X3, PI / 2.0), .{}, &diag);
    defer profile.deinit();
    var hollow = try sweep.revolve(testing.allocator, &profile, vec.ZERO3, vec.Z3, 2 * PI, .{}, &diag);
    defer hollow.deinit();
    var voids: usize = 0;
    for ([_]*const Body{ &cyl, &sphere, &cone, &torus, &hollow }) |body| {
        var shells = traverse.Shells.init(body);
        while (try shells.next()) |s| {
            const sense = switch (try integrals.shellSense(body, s, .{}, &diag)) {
                .outward, .inward => |enclosed| enclosed.volume,
                .none, .unmeasured => return error.TestUnexpectedResult,
            };
            const measure = (try integrals.shell(body, s, .{}, &diag)).volume;
            try testing.expectEqual(measure > 0, sense > 0);
            try testing.expectApproxEqRel(measure, sense, 1e-6);
            if (body.shell(s).kind == .void) {
                voids += 1;
                try testing.expectApproxEqRel(-2 * PI * 3 * 4, measure, CLOSE);
            }
        }
    }
    try testing.expectEqual(1, voids);
}

/// The cap of radius `r` and half angle `half`, its chord's middle at `at` and its arc
/// bowing up, turned by `turn`.
fn capSheet(r: f64, half: f64, turn: f64, at: Vec2, diag: *Diagnostics) !Body {
    const x: Vec2 = .{ @cos(turn), @sin(turn) };
    const y: Vec2 = .{ -x[1], x[0] };
    const a = vec.addScaled2(at, x, r * @sin(half));
    const b = vec.addScaled2(at, x, -r * @sin(half));
    const edges = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = vec.addScaled2(at, y, -r * @cos(half)), .r = r, .ccw = true } },
        .{ .a = b, .b = a },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&edges}, diag);
}

/// The cap an ellipse's chord cuts off about its shorter axis' end, its semi-axes `r` and
/// `r/2`, from `half` before that end to `half` past it, turned by `turn`.
fn ellipseCapSheet(r: f64, half: f64, turn: f64, diag: *Diagnostics) !Body {
    var b = try primitives.Builder.init(talloc.allocator(), tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    // About the cap's own arc's middle, so its corners stay near the origin
    const x: vec.Vec3 = .{ @cos(turn), @sin(turn), 0 };
    const y: vec.Vec3 = .{ -x[1], x[0], 0 };
    const e: curves.Ellipse = .{ .c = vec.scale(y, -r / 2), .x = x, .y = y, .a = r, .b = r / 2 };
    const ref = try b.body.geometry.addEllipse(talloc.allocator(), e);
    const t0 = PI / 2.0 - half;
    const t1 = PI / 2.0 + half;
    const v0 = try b.vertex(e.eval(t0));
    const v1 = try b.vertex(e.eval(t1));
    const edges = [_]sew.EdgeSpec{ .{ .start = v0, .end = v1, .curve = ref, .t0 = t0, .t1 = t1, .forward = true }, try b.straight(v1, v0) };
    const plane = try b.plane(geometry.Frame.world, &.{});
    return b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -2 * r, -2 * r }, .max = .{ 2 * r, 2 * r } } }}, .sheet);
}

test "mass: a cap's area and its prism's volume are exact at every radius and half angle, however shallow, in every turn (find ll)" {
    // Read from the arc's centre, a cap of radius 4.9e6 and height 2.5e-5 measured
    // 1.089e-3 for 5.217e-4: the terms were of size r² times the sweep
    talloc.begin();
    defer talloc.end();
    var worst: f64 = 0;
    for ([_]f64{ 1, 30, 1e3, 1e5, 1e6, 4.9e6, 9e6 }) |r| {
        var exponent: f64 = -7;
        while (exponent < 0.49) : (exponent += 0.25) for (0..7) |k| {
            const half = std.math.pow(f64, 10, exponent);
            // Under the minimum feature size it is no sheet
            if (r * (1 - @cos(half)) < 5e-5) continue;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            // Its chord at the origin, or past half the scale guard its circle about it
            const turn = 0.9 * @as(f64, @floatFromInt(k));
            const out: f64 = if (r > 4.9e6) r * @cos(half) else 0;
            var sheet = try capSheet(r, half, turn, .{ -out * @sin(turn), out * @cos(turn) }, &diag);
            defer sheet.deinit();
            const area = r * r / 2 * curves.segmentTerm(2 * half);
            // The arc's points are computed at its reach, the cap's area with them by its
            // boundary's length
            const rounding = std.math.floatEps(f64) * 2 * r * 4 * r * half;
            const off = @abs((try mass.mass(&sheet, .{}, &diag)).area - area);
            worst = @max(worst, off / rounding);
            var prism = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 2 }, .{}, &diag);
            defer prism.deinit();
            const m = try mass.mass(&prism, .{}, &diag);
            worst = @max(worst, @abs(m.volume - 2 * area) / 2 / rounding);
            // The ellipse's centre is half its longer axis out
            if (r > 4.9e6) continue;
            var bowl = try ellipseCapSheet(r, half, turn, &diag);
            defer bowl.deinit();
            worst = @max(worst, @abs((try mass.mass(&bowl, .{}, &diag)).area - area / 2) / rounding);
        };
    }
    try testing.expect(worst <= 1);
}
