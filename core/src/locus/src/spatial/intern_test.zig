const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const types = @import("../geometry/types.zig");
const curves = @import("../geometry/curves.zig");
const surfaces = @import("../geometry/surfaces.zig");
const canonical = @import("../geometry/canonical.zig");
const Geometry = @import("../geometry/arena.zig").Geometry;
const Tolerance = @import("../tolerance.zig").Tolerance;
const grid = @import("grid.zig");
const Interner = @import("intern.zig").Interner;
const Vec3 = vec.Vec3;
const Frame = types.Frame;

/// Points of the differential test, and the box they fall in.
const RANDOM_POINTS = 4000;
/// Far from the origin: coordinates of 1e5, where one's ulp is 1.5e-11.
const FAR: Vec3 = .{ 1e5, -2e5, 3e5 };
const SEED = 0x9e1d;

test "Grid: a query visits the cells its box overlaps and nothing farther" {
    var g = grid.Grid.init(1.0);
    defer g.deinit(testing.allocator);
    const pts = [_]Vec3{ .{ 0.5, 0.5, 0.5 }, .{ 1.4, 0.5, 0.5 }, .{ 3.5, 0.5, 0.5 }, .{ 0.6, 0.6, 0.6 } };
    for (pts, 0..) |p, i| try g.insert(testing.allocator, @intCast(i), p);
    try testing.expectEqual(@as(usize, 4), g.count());
    const Seen = struct {
        mask: u32 = 0,
        fn visit(self: *@This(), index: u32) bool {
            self.mask |= @as(u32, 1) << @intCast(index);
            return true;
        }
    };
    var seen = Seen{};
    try g.query(.{ 0.9, 0.5, 0.5 }, 0.5, &seen, Seen.visit);
    // The box [0.4, 1.4] overlaps cells 0 and 1 in x: points 0, 1, 3, never 2
    try testing.expectEqual(@as(u32, 0b1011), seen.mask);
    seen = .{};
    try g.query(.{ 3.2, 0.5, 0.5 }, 0.1, &seen, Seen.visit);
    try testing.expectEqual(@as(u32, 0b0100), seen.mask);
    // A point too far for the cell to be a number is refused
    try testing.expectError(error.OutOfRange, g.insert(testing.allocator, 4, .{ 1e300, 0, 0 }));
    try testing.expectError(error.OutOfRange, g.insert(testing.allocator, 4, .{ std.math.nan(f64), 0, 0 }));
}

test "PointWelder: the first kept point within the radius, whatever the order of insertion" {
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(testing.allocator);
    var welder = grid.PointWelder.init(1e-5);
    defer welder.deinit(testing.allocator);
    const zone = 1e-5;
    try points.append(testing.allocator, .{ 0, 0, 0 });
    try welder.add(testing.allocator, points.items, 0);
    try points.append(testing.allocator, .{ 0.6 * zone, 0, 0 });
    try welder.add(testing.allocator, points.items, 1);
    // A query between them, within the radius of both: the first kept
    try testing.expectEqual(@as(?u32, 0), try welder.find(points.items, .{ 0.3 * zone, 0, 0 }));
    // Nearer the second only
    try testing.expectEqual(@as(?u32, 1), try welder.find(points.items, .{ 1.4 * zone, 0, 0 }));
    try testing.expectEqual(@as(?u32, null), try welder.find(points.items, .{ 3 * zone, 0, 0 }));
    // Across a cell boundary (cells are 2·zone wide): the neighbour cell is searched
    try points.append(testing.allocator, .{ 2 * zone - 0.1 * zone, 0, 0 });
    try welder.add(testing.allocator, points.items, 2);
    try testing.expectEqual(@as(?u32, 2), try welder.find(points.items, .{ 2 * zone + 0.5 * zone, 0, 0 }));
}

test "PointWelder: a kept point at the radius to within the margin, either side, and none clear of it" {
    var points: std.ArrayList(Vec3) = .empty;
    defer points.deinit(testing.allocator);
    const radius = 2e-5;
    const margin = 1e-13;
    var welder = grid.PointWelder.initWithMargin(radius, margin);
    defer welder.deinit(testing.allocator);
    try points.append(testing.allocator, .{ 3, 3, 4 });
    try welder.add(testing.allocator, points.items, 0);
    // The solids fuzzer's pair (2026-11-13): a hull moved by the radius, 2.0000000000131e-5
    // away as the numbers fall, a rounding past it: neither within nor clear
    try testing.expectEqual(@as(?u32, 0), try welder.atRadius(points.items, .{ 3.00002, 3, 4 }));
    try testing.expectEqual(@as(?u32, null), try welder.find(points.items, .{ 3.00002, 3, 4 }));
    // A rounding inside it, and the radius exactly
    try testing.expectEqual(@as(?u32, 0), try welder.atRadius(points.items, .{ 3, 3, 4 - radius + 0.5 * margin }));
    // Clearly within, clearly beyond
    try testing.expectEqual(@as(?u32, null), try welder.atRadius(points.items, .{ 3 + 0.9 * radius, 3, 4 }));
    try testing.expectEqual(@as(?u32, null), try welder.atRadius(points.items, .{ 3 + 1.1 * radius, 3, 4 }));
    try testing.expectEqual(@as(?u32, 0), try welder.find(points.items, .{ 3 + 0.9 * radius, 3, 4 }));
}

test "Interner: points weld to the first kept, and no two kept points are within zone (against a linear scan)" {
    const tol = Tolerance.fromZone(1e-3);
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(tol);
    defer interner.deinit(testing.allocator);
    // A linear-scan reference with the same rule: the first kept point within zone
    var reference: std.ArrayList(Vec3) = .empty;
    defer reference.deinit(testing.allocator);
    var prng = std.Random.DefaultPrng.init(SEED);
    const random = prng.random();
    var i: usize = 0;
    while (i < RANDOM_POINTS) : (i += 1) {
        // Clustered: a coarse grid of 0.01 with jitter of ±zone, so many points weld
        const p = Vec3{
            @round(random.float(f64) * 100) * 0.01 + (random.float(f64) - 0.5) * 2 * tol.zone,
            @round(random.float(f64) * 100) * 0.01 + (random.float(f64) - 0.5) * 2 * tol.zone,
            @round(random.float(f64) * 10) * 0.01 + (random.float(f64) - 0.5) * 2 * tol.zone,
        };
        const got = try interner.point(testing.allocator, &g, p);
        var expected: ?usize = null;
        for (reference.items, 0..) |q, k| {
            if (vec.distanceSq(q, p) <= tol.zone * tol.zone) {
                expected = k;
                break;
            }
        }
        if (expected == null) {
            try reference.append(testing.allocator, p);
            expected = reference.items.len - 1;
        }
        try testing.expectEqual(expected.?, @backingInt(got));
    }
    try testing.expectEqual(reference.items.len, g.points.items.len);
    try testing.expect(g.points.items.len < RANDOM_POINTS);
    // No two kept points within zone
    for (g.points.items, 0..) |p, a| {
        for (g.points.items[a + 1 ..]) |q| try testing.expect(vec.distanceSq(p, q) > tol.zone * tol.zone);
    }
}

test "Interner: the same line, plane and surface get one index; different ones their own" {
    const tol = Tolerance.fromZone(1e-5);
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(tol);
    defer interner.deinit(testing.allocator);

    // Lines: the same line placed and directed differently
    const l1 = curves.Line.through(.{ 0, 0, 0 }, .{ 2, 0, 0 }).?;
    const l2 = curves.Line.through(.{ 5, 0, 0 }, .{ -3, 0, 0 }).?;
    const l3 = curves.Line.through(.{ 0, 1, 0 }, .{ 2, 1, 0 }).?;
    const r1 = try interner.line(testing.allocator, &g, l1, .{ 0, 0, 0 }, .{ 2, 0, 0 });
    try testing.expect(r1.eql(try interner.line(testing.allocator, &g, l2, .{ 5, 0, 0 }, .{ -3, 0, 0 })));
    try testing.expect(!r1.eql(try interner.line(testing.allocator, &g, l3, .{ 0, 1, 0 }, .{ 2, 1, 0 })));
    try testing.expectEqual(@as(usize, 2), g.lines.items.len);
    // A line through the origin shares its key with every other such line
    const through_origin = curves.Line.through(.{ 0, 0, 0 }, .{ 0, 0, 1 }).?;
    const r4 = try interner.line(testing.allocator, &g, through_origin, .{ 0, 0, 0 }, .{ 0, 0, 1 });
    try testing.expect(!r4.eql(r1));
    try testing.expectEqual(@as(usize, 3), g.lines.items.len);
    // A line through the origin a fraction of a degree off the x axis is within the angle
    // and shares the key, but its far end is 0.1 off the x axis: its own line (over a
    // short edge near the origin it would be the same)
    const askew = curves.Line.through(.{ 0, 0, 0 }, .{ 10, 0.1, 0 }).?;
    const r5 = try interner.line(testing.allocator, &g, askew, .{ 0, 0, 0 }, .{ 10, 0.1, 0 });
    try testing.expect(!r5.eql(r1));
    try testing.expectEqual(@as(usize, 4), g.lines.items.len);
    try testing.expect(r1.eql(try interner.line(testing.allocator, &g, askew, .{ 0, 0, 0 }, .{ 0.0005, 0.000005, 0 })));

    // Planes: z = 1 with either normal, and its parallel at z = 1 + zone/2 is the same
    const p1 = surfaces.Plane{ .frame = Frame.init(.{ 0, 0, 1 }, vec.X3, vec.Z3) };
    const p2 = surfaces.Plane{ .frame = Frame.init(.{ 7, 3, 1 }, vec.Y3, vec.neg(vec.Z3)) };
    const p3 = surfaces.Plane{ .frame = Frame.init(.{ 0, 0, 1 + 0.5e-5 }, vec.X3, vec.Z3) };
    const p4 = surfaces.Plane{ .frame = Frame.init(.{ 0, 0, 1.001 }, vec.X3, vec.Z3) };
    const s1 = try interner.plane(testing.allocator, &g, p1, &.{});
    try testing.expect(s1.eql(try interner.plane(testing.allocator, &g, p2, &.{})));
    try testing.expect(s1.eql(try interner.plane(testing.allocator, &g, p3, &.{})));
    try testing.expect(!s1.eql(try interner.plane(testing.allocator, &g, p4, &.{})));
    try testing.expectEqual(@as(usize, 2), g.planes.items.len);

    // Cylinders: the same axis line and radius with a turned reference direction
    const c1 = surfaces.Cylinder{ .frame = Frame.init(.{ 0, 0, 0 }, vec.X3, vec.Z3), .r = 2 };
    const c2 = surfaces.Cylinder{ .frame = Frame.init(.{ 0, 0, 9 }, vec.Y3, vec.Z3), .r = 2 };
    const c3 = surfaces.Cylinder{ .frame = Frame.init(.{ 0, 0, 0 }, vec.X3, vec.Z3), .r = 2.001 };
    const cy = try interner.cylinder(testing.allocator, &g, c1);
    try testing.expect(cy.eql(try interner.cylinder(testing.allocator, &g, c2)));
    try testing.expect(!cy.eql(try interner.cylinder(testing.allocator, &g, c3)));

    // Spheres, tori, cones, circles
    const sp = try interner.sphere(testing.allocator, &g, .{ .frame = Frame.world, .r = 1 });
    try testing.expect(sp.eql(try interner.sphere(testing.allocator, &g, .{ .frame = Frame.init(.{ 0.4e-5, 0, 0 }, vec.Y3, vec.X3), .r = 1 })));
    try testing.expect(!sp.eql(try interner.sphere(testing.allocator, &g, .{ .frame = Frame.world, .r = 1.1 })));
    const to = try interner.torus(testing.allocator, &g, .{ .frame = Frame.world, .major = 5, .minor = 1 });
    try testing.expect(to.eql(try interner.torus(testing.allocator, &g, .{ .frame = Frame.init(vec.ZERO3, vec.Y3, vec.neg(vec.Z3)), .major = 5, .minor = 1 })));
    try testing.expect(!to.eql(try interner.torus(testing.allocator, &g, .{ .frame = Frame.world, .major = 5, .minor = 2 })));
    const cone1 = surfaces.Cone{ .frame = Frame.world, .r = 1, .half_angle = 0.3 };
    // The same cone described from a ring higher up: the apex and axis agree
    const up = 2.0 * @cos(0.3);
    const cone2 = surfaces.Cone{ .frame = Frame.init(.{ 0, 0, up }, vec.Y3, vec.Z3), .r = 1 + 2.0 * @sin(0.3), .half_angle = 0.3 };
    const cone3 = surfaces.Cone{ .frame = Frame.world, .r = 1, .half_angle = 0.31 };
    const co = try interner.cone(testing.allocator, &g, cone1);
    try testing.expect(co.eql(try interner.cone(testing.allocator, &g, cone2)));
    try testing.expect(!co.eql(try interner.cone(testing.allocator, &g, cone3)));
    const ci = try interner.circle(testing.allocator, &g, curves.Circle.inPlane(.{ 1, 1, 1 }, vec.Z3, 2));
    try testing.expect(ci.eql(try interner.circle(testing.allocator, &g, .{ .c = .{ 1, 1, 1 }, .x = vec.Y3, .y = vec.neg(vec.X3), .r = 2 })));
    try testing.expect(!ci.eql(try interner.circle(testing.allocator, &g, curves.Circle.inPlane(.{ 1, 1, 1 }, vec.X3, 2))));
}

test "Geometry: references resolve to views, NURBS through the pools, and a clone is independent" {
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    const nurbs = @import("../geometry/nurbs.zig");
    var arc = try nurbs.circleArc(testing.allocator, vec.ZERO3, vec.X3, vec.Y3, 2, 0, types.TWO_PI);
    defer arc.deinit(testing.allocator);
    const c = try g.addNurbsCurve(testing.allocator, arc.view());
    var cyl = try nurbs.extrusion(testing.allocator, arc.view(), vec.Z3, 0, 5);
    defer cyl.deinit(testing.allocator);
    const s = try g.addNurbsSurface(testing.allocator, cyl.view());
    const line = try g.addLine(testing.allocator, curves.Line.through(.{ 0, 0, 0 }, .{ 0, 0, 1 }).?);
    const ext = try g.addExtrusion(testing.allocator, c, vec.Z3);
    const rev = try g.addRevolution(testing.allocator, line, types.Frame.fromAxis(.{ 3, 0, 0 }, vec.Y3));
    try testing.expectEqual(@as(usize, 2), g.curveCount());
    try testing.expectEqual(@as(usize, 3), g.surfaceCount());
    try testing.expect(g.curve(c).nurbs.isValid());
    try testing.expectApproxEqAbs(@as(f64, 2), vec.length(g.curve(c).eval(1.0)), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 2), vec.length(vec.sub(g.surface(s).eval(1.0, 3), .{ 0, 0, 3 })), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 2), vec.length(vec.sub(g.surface(ext).eval(1.0, 3), .{ 0, 0, 3 })), 1e-12);
    // The generator's point (0, 0, 1) is √10 from the axis through (3, 0, 0) along y, and
    // stays so when revolved
    const r = g.surface(rev).eval(std.math.pi / 2.0, 1);
    try testing.expectApproxEqAbs(@sqrt(10.0), vec.length(vec.cross(vec.sub(r, .{ 3, 0, 0 }), vec.Y3)), 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 0), r[1], 1e-12);
    const p = try g.addPoint(testing.allocator, .{ 1, 2, 3 });
    try testing.expectEqual(Vec3{ 1, 2, 3 }, g.point(p));
    const l2 = try g.addLine2(testing.allocator, .{ .o = .{ 0, 0 }, .d = .{ 1, 0 } });
    try testing.expectEqual(@as(f64, 2), g.pcurve(l2).eval(2)[0]);
    const knots = [_]f64{ 0, 0, 1, 1 };
    const pts = [_]Vec3{ .{ 0, 0, 1 }, .{ 1, 1, 1 } };
    const n2 = try g.addNurbs2(testing.allocator, .{ .degree = 1, .knots = &knots, .points = &pts });
    try testing.expectEqual(@as(f64, 0.5), g.pcurve(n2).eval(0.5)[1]);

    var copy = try g.clone(testing.allocator);
    defer copy.deinit(testing.allocator);
    _ = try g.addPoint(testing.allocator, .{ 9, 9, 9 });
    try testing.expectEqual(@as(usize, 1), copy.points.items.len);
    try testing.expectApproxEqAbs(@as(f64, 2), vec.length(copy.curve(c).eval(1.0)), 1e-12);
}

test "Interner: pieces of one line and triangles of one plane far from the origin are one record, as near it" {
    // Each piece's line runs through its own rounded ends: a short piece's direction is off
    // by the rounding over its length, 4e-10, which moved a foot taken from the origin
    // 1.5e-4 out here, past the zone; from a point of the model it moves 1e-9
    const tol = Tolerance.fromZone(1e-5);
    const d = vec.normalized(.{ -0.25, -0.0476, 1 }).?;
    for ([_]Vec3{ vec.ZERO3, FAR }) |base| {
        errdefer std.debug.print("based at {any}\n", .{base});
        var g: Geometry = .empty;
        defer g.deinit(testing.allocator);
        var interner = Interner.init(tol);
        defer interner.deinit(testing.allocator);
        const along = [_]f64{ 0, 0.157, 0.369, 1.253 };
        var ends: [along.len]Vec3 = undefined;
        for (along, &ends) |t, *p| p.* = vec.addScaled(base, d, t);
        const first = try interner.line(testing.allocator, &g, curves.Line.through(ends[0], ends[1]).?, ends[0], ends[1]);
        for (1..ends.len - 1) |k| try testing.expect(first.eql(try interner.line(testing.allocator, &g, curves.Line.through(ends[k], ends[k + 1]).?, ends[k], ends[k + 1])));
        // Planes: two triangles of one plane, a tenth across, each with its own normal
        const u = vec.normalized(.{ 1, 2, 0.3 }).?;
        const w = vec.normalized(vec.cross(u, d)).?;
        const corners = [_]Vec3{ base, vec.addScaled(base, u, 0.1), vec.add(vec.scale(u, 0.1), vec.addScaled(base, w, 0.1)), vec.addScaled(base, w, 0.1) };
        const normal_a = vec.normalized(vec.cross(vec.sub(corners[1], corners[0]), vec.sub(corners[2], corners[0]))).?;
        const normal_b = vec.normalized(vec.cross(vec.sub(corners[2], corners[0]), vec.sub(corners[3], corners[0]))).?;
        const plane_a = try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(corners[0], vec.normalized(vec.sub(corners[1], corners[0])).?, normal_a) }, corners[0..3]);
        const plane_b = try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(corners[2], vec.normalized(vec.sub(corners[3], corners[2])).?, normal_b) }, &.{ corners[0], corners[2], corners[3] });
        try testing.expect(plane_a.eql(plane_b));
    }
}

test "Interner: a record the zone from a kept one to within rounding is refused, just inside or past it decided" {
    // A rigid move found it (2026-11-13): two planes 1e-5 apart, the zone, were one record
    // moved and two in place, and the boolean's result one face more or less
    const tol = Tolerance.fromZone(1e-5);
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(tol);
    defer interner.deinit(testing.allocator);
    // Points
    _ = try interner.point(testing.allocator, &g, .{ 1, 1, 1 });
    try testing.expectError(error.AtTolerance, interner.point(testing.allocator, &g, .{ 1 + tol.zone, 1, 1 }));
    try testing.expectEqual(tol.zone, interner.refused.?.limit);
    try testing.expectEqual(@as(u32, 0), @backingInt(try interner.point(testing.allocator, &g, .{ 1 + 0.99 * tol.zone, 1, 1 })));
    try testing.expectEqual(@as(u32, 1), @backingInt(try interner.point(testing.allocator, &g, .{ 1 + 1.01 * tol.zone, 1, 1 })));
    // A line's end the zone off a kept line
    const x_axis = try interner.line(testing.allocator, &g, curves.Line.through(.{ 0, 0, 0 }, .{ 2, 0, 0 }).?, .{ 0, 0, 0 }, .{ 2, 0, 0 });
    const end = Vec3{ 2, tol.zone, 0 };
    try testing.expectError(error.AtTolerance, interner.line(testing.allocator, &g, curves.Line.through(.{ 0, 0, 0 }, end).?, .{ 0, 0, 0 }, end));
    const inside = Vec3{ 2, 0.99 * tol.zone, 0 };
    try testing.expect(x_axis.eql(try interner.line(testing.allocator, &g, curves.Line.through(.{ 0, 0, 0 }, inside).?, .{ 0, 0, 0 }, inside)));
    // Planes the zone apart, as the find's
    const floor = try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(.{ 0, 0, 1 }, vec.X3, vec.Z3) }, &.{});
    try testing.expectError(error.AtTolerance, interner.plane(testing.allocator, &g, .{ .frame = Frame.init(.{ 0, 0, 1 + tol.zone }, vec.X3, vec.Z3) }, &.{}));
    try testing.expect(floor.eql(try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(.{ 0, 0, 1 + 0.99 * tol.zone }, vec.X3, vec.Z3) }, &.{})));
    try testing.expect(!floor.eql(try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(.{ 0, 0, 1 + 1.01 * tol.zone }, vec.X3, vec.Z3) }, &.{})));
}

test "Interner: two planes a fraction of a degree apart through one point are one record there and two across a face" {
    // The solids fuzzer's find (2026-11-13): a flattened hull's two faces, within the angle
    // and through one vertex, were one plane record, and an edge of one lay 0.0039 off it
    const tol = Tolerance.fromZone(1e-5);
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(tol);
    defer interner.deinit(testing.allocator);
    const tilt = 1e-3;
    const tilted = vec.normalized(.{ 0, @sin(tilt), @cos(tilt) }).?;
    const flat = try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(vec.ZERO3, vec.X3, vec.Z3) }, &.{ vec.ZERO3, .{ 1, 0, 0 }, .{ 0, 1, 0 } });
    // Asked for at the shared point alone, the same; over a face reaching 1 from it, 1e-3
    // off at its far corner, its own
    try testing.expect(flat.eql(try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(vec.ZERO3, vec.X3, tilted) }, &.{vec.ZERO3})));
    const far_corner = vec.scale(vec.normalized(vec.cross(tilted, vec.X3)).?, -1);
    const own = try interner.plane(testing.allocator, &g, .{ .frame = Frame.init(vec.ZERO3, vec.X3, tilted) }, &.{ vec.ZERO3, .{ 1, 0, 0 }, far_corner });
    try testing.expect(!flat.eql(own));
}

test "Interner: two circles a fraction of a degree apart about one centre are two records, their rims apart past the zone" {
    // The circles' normals were compared by the angular tolerance alone (1 − cos ≤ 1e-4,
    // 0.014 rad): two circles of radius 2 tilted 0.005 rad about one centre were one record,
    // their rims 0.01 apart, an edge given the other's circle 500 zones off its own. A
    // circle's extent is its radius: the tilt is a distance, the radius times its sine
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(Tolerance.fromZone(1e-5));
    defer interner.deinit(testing.allocator);
    const tilt = 0.005;
    const ci = try interner.circle(testing.allocator, &g, curves.Circle.inPlane(.{ 1, 1, 1 }, vec.Z3, 2));
    try testing.expect(!ci.eql(try interner.circle(testing.allocator, &g, curves.Circle.inPlane(.{ 1, 1, 1 }, .{ 0, @sin(tilt), @cos(tilt) }, 2))));
    // A tilt whose rim moves a fraction of the zone is the same circle
    try testing.expect(ci.eql(try interner.circle(testing.allocator, &g, curves.Circle.inPlane(.{ 1, 1, 1 }, .{ 0, @sin(1e-6), @cos(1e-6) }, 2))));
}

test "Interner: a seam's circle is no circle another is the same as, asked before it or after" {
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(Tolerance.fromZone(1e-5));
    defer interner.deinit(testing.allocator);
    const rim: curves.Circle = .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 1 };
    var near = rim;
    near.r = 1 + 2e-6;
    const seam = try interner.ownCircle(testing.allocator, &g, near);
    const kept = try interner.circle(testing.allocator, &g, rim);
    try testing.expect(!kept.eql(seam));
    try testing.expect(!(try interner.ownCircle(testing.allocator, &g, rim)).eql(kept));
    // The records' places in the arena and in the lookup stay one count
    try testing.expect(kept.eql(try interner.circle(testing.allocator, &g, near)));
}

test "Interner: a swept surface is one record for one generator and one direction or axis, another for any other of either" {
    var g: Geometry = .empty;
    defer g.deinit(testing.allocator);
    var interner = Interner.init(Tolerance.fromZone(1e-5));
    defer interner.deinit(testing.allocator);
    const large = try interner.circle(testing.allocator, &g, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 1 });
    const small = try interner.circle(testing.allocator, &g, .{ .c = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .r = 0.5 });
    const askew = vec.normalized(.{ 1, 0, 1 }).?;
    const aside: Vec3 = .{ 3, 0, 0 };
    for (0..2) |_| {
        _ = try interner.extrusion(testing.allocator, &g, large, askew);
        _ = try interner.extrusion(testing.allocator, &g, small, askew);
        _ = try interner.extrusion(testing.allocator, &g, large, vec.Z3);
        _ = try interner.revolution(testing.allocator, &g, large, types.Frame.fromAxis(aside, vec.Y3));
        _ = try interner.revolution(testing.allocator, &g, small, types.Frame.fromAxis(aside, vec.Y3));
        _ = try interner.revolution(testing.allocator, &g, large, types.Frame.fromAxis(vec.neg(aside), vec.Y3));
        _ = try interner.revolution(testing.allocator, &g, large, types.Frame.fromAxis(aside, vec.X3));
        // Asked again, the records kept: three extrusions and four revolutions
        try testing.expectEqual(@as(usize, 3), g.extrusions.items.len);
        try testing.expectEqual(@as(usize, 4), g.revolutions.items.len);
    }
}
