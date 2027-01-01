//! Where a point lies in a face by its loops' winding (`in_face.classify`, the queries'
//! way for a face with curved edges): a disc bounded by two arcs of one circle, the long
//! one winding most of a turn about points inside it.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const primitives = @import("../construct/primitives.zig");
const types = @import("../topology/types.zig");
const in_face = @import("in_face.zig");
const face_edges = @import("face_edges.zig");
const incidence = @import("../geometry/incidence.zig");
const canonical = @import("../geometry/canonical.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const sweep = @import("../construct/sweep.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
/// The disc of the find dg (the 2D chain fuzzer, 2026-11-22): a circle grown by an offset
/// to radius 2.0811 about (2.5, 1.5), its boundary two arcs, the short one from the angle
/// 0 to 0.32175, the long one on round; the point the queries asked, 0.634 of the radius
/// out at the angle 4.1923, which its own cap's winding put outside.
const DISC_CENTRE: Vec2 = .{ 2.5, 1.5 };
const DISC_RADIUS: f64 = 2.08113883008419;
const FIND_SHORT_ARC: f64 = 0.32175055439664213;
const FIND_POINT: Vec2 = .{ 1.8444412685234803, 0.3553736434536954 };
/// The family: the short arc's sweep, where it starts, and the points asked, at shares of
/// the radius (inside, near the rim either side, outside) and at angles round the circle.
const SHORT_ARCS = [_]f64{ 0.05, FIND_SHORT_ARC, 1.0 };
const ARC_STARTS = [_]f64{ 0, 0.7, 2.2, 4.0 };
const RADIUS_SHARES = [_]f64{ 0.2, 0.5, 0.634, 0.9, 0.99, 1.01, 1.3 };
const POINT_ANGLES = 24;

/// The far ends of a face's edge running past the origin, and how far past its reach a point
/// near the origin is asked, in the edge's bands (`canonical.roundingAt` its farther end).
const LONG_EDGES = [_]f64{ 1e3, 1e5, 9e5 };
const BAND_SHARES = [_]f64{ -3, -0.5, 0, 0.5, 3 };
/// A side bowed on a large circle through the origin: its radii, and half its length.
const LARGE_RADII = [_]f64{ 1e3, 1e5, 2e6 };
const LARGE_HALF = 30;

/// A box's top front edge whose corners lie `GAPPED_EDGE_MISS` of the zone under its line,
/// carrying that gap, and points of its front face under that edge: by how many
/// intersection tolerances under the corners' segment, and how `placeWithin` reads them
/// (within the tolerance and the edge's gap of the segment, or the tolerance of the line:
/// on the boundary; past both, inside).
const GAPPED_EDGE_MISS = 0.9;
const GAPPED_EDGE_DEPTHS = [_]struct { under: f64, place: in_face.Placed }{
    .{ .under = 0.5, .place = .boundary },
    .{ .under = 1.2, .place = .boundary },
    .{ .under = 1.4, .place = .boundary },
    .{ .under = 1.6, .place = .inside },
};

/// The disc as a sheet: the circle about `centre` cut at the angles `start` and `start +
/// short` into two counter-clockwise arcs; mirrored in x when `mirrored`.
fn disc(centre: Vec2, start: f64, short: f64, mirrored: bool, diag: *Diagnostics) !@import("../topology/body.zig").Body {
    const sign: f64 = if (mirrored) -1 else 1;
    const c: Vec2 = .{ sign * centre[0], centre[1] };
    const at = struct {
        fn at(cc: Vec2, s: f64, angle: f64) Vec2 {
            return .{ cc[0] + s * DISC_RADIUS * @cos(angle), cc[1] + DISC_RADIUS * @sin(angle) };
        }
    }.at;
    const a = at(c, sign, start);
    const b = at(c, sign, start + short);
    // Mirrored, the arcs run clockwise in the order drawn
    const ring = [_]primitives.OutlineEdge{
        .{ .a = a, .b = b, .arc = .{ .c = c, .r = DISC_RADIUS, .ccw = !mirrored } },
        .{ .a = b, .b = a, .arc = .{ .c = c, .r = DISC_RADIUS, .ccw = !mirrored } },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&ring}, diag);
}

fn placeOf(sheet: *const @import("../topology/body.zig").Body, p: Vec2, diag: *Diagnostics) !in_face.Place {
    const f = types.FaceIndex.of(0);
    const p3: vec.Vec3 = .{ p[0], p[1], 0 };
    return in_face.classify(sheet, f, p3, in_face.uvOf(sheet, f, p3), 0, diag);
}

test "in face: a point inside a disc of two arcs is inside, however the circle is cut (the find dg)" {
    // The long arc winds 2π − 0.32 about the find's point; measured the short way, whole
    // and by its halves, it read −0.32, the halves agreeing, and the point was outside its
    // own cap (in_face.sweptAngle)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try disc(DISC_CENTRE, 0, FIND_SHORT_ARC, false, &diag);
    defer sheet.deinit();
    try testing.expectEqual(in_face.Place.inside, try placeOf(&sheet, FIND_POINT, &diag));
}

test "in face: points about a disc of two arcs are inside within the rim and outside past it, the cut anywhere, mirrored or not" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (SHORT_ARCS) |short| for (ARC_STARTS) |start| for ([_]bool{ false, true }) |mirrored| {
        var sheet = try disc(DISC_CENTRE, start, short, mirrored, &diag);
        defer sheet.deinit();
        const sign: f64 = if (mirrored) -1 else 1;
        for (RADIUS_SHARES) |share| for (0..POINT_ANGLES) |k| {
            const angle = 2 * std.math.pi * (@as(f64, @floatFromInt(k)) + 0.5) / POINT_ANGLES;
            const p: Vec2 = .{ sign * DISC_CENTRE[0] + sign * share * DISC_RADIUS * @cos(angle), DISC_CENTRE[1] + share * DISC_RADIUS * @sin(angle) };
            errdefer std.debug.print("short arc {d} from {d}, mirrored {}: the point {d} of the radius at {d}\n", .{ short, start, mirrored, share, angle });
            const want: in_face.Place = if (share < 1) .inside else .outside;
            try testing.expectEqual(want, try placeOf(&sheet, p, &diag));
        };
    };
}

test "in face: points about an ellipse of two edges, thin up to 100 to 1, inside within it and outside past it, wherever it is cut" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-11-22 (kind 7, site 6): a piece and both its halves measured
    // under a quarter radian was taken for its chord's angle, which holds for a circle's
    // pieces and not a thin ellipse's: from a point near one end of an ellipse 100 to 1,
    // a piece's ends and middle all lie one way while the piece goes round the point
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const test_bodies = @import("../construct/test_bodies.zig");
    // The ellipse's axes turned by quarter turns, and mirrored (its y axis the other way)
    const axes = [_][2]vec.Vec3{ .{ vec.X3, vec.Y3 }, .{ vec.Y3, vec.neg(vec.X3) }, .{ vec.neg(vec.X3), vec.neg(vec.Y3) }, .{ vec.neg(vec.Y3), vec.X3 }, .{ vec.X3, vec.neg(vec.Y3) }, .{ vec.Y3, vec.X3 } };
    for ([_]f64{ 2, 8, 12, 20, 50, 100 }) |aspect| for (axes) |axis| for ([_]f64{ 0, 0.7, 2.2, 4.0, 5.5 }) |t0| for ([_]f64{ 0.5, 2.5, std.math.pi, 5 }) |span| {
        const a = 10.0;
        const b = a / aspect;
        var sheet = try test_bodies.ellipseDisc(talloc.allocator(), tol, axis[0], axis[1], a, b, t0, span, &diag);
        defer sheet.deinit();
        const at = struct {
            fn at(x: vec.Vec3, y: vec.Vec3, u: f64, v: f64) Vec2 {
                return .{ u * x[0] + v * y[0], u * x[1] + v * y[1] };
            }
        }.at;
        for ([_]f64{ 0.1, 0.5, 0.9, 0.95, 0.99, 1.01, 1.1, 2 }) |share| for (0..POINT_ANGLES) |k| {
            const angle = 2 * std.math.pi * (@as(f64, @floatFromInt(k)) + 0.5) / POINT_ANGLES;
            const p = at(axis[0], axis[1], share * a * @cos(angle), share * b * @sin(angle));
            errdefer std.debug.print("aspect {d}, axes {any}, cut at {d} and {d} on: the point {d} of the way out at {d}\n", .{ aspect, axis, t0, span, share, angle });
            const want: in_face.Place = if (share < 1) .inside else .outside;
            try testing.expectEqual(want, try placeOf(&sheet, p, &diag));
        };
        // On the major axis, near its ends
        for ([_]f64{ 0.8, 0.9, 0.95, 0.99 }) |share| for ([_]f64{ -1, 1 }) |side| {
            errdefer std.debug.print("aspect {d}, axes {any}, cut at {d} and {d} on: the point {d} along the major axis\n", .{ aspect, axis, t0, span, side * share });
            try testing.expectEqual(in_face.Place.inside, try placeOf(&sheet, at(axis[0], axis[1], side * share * a, 0), &diag));
        };
    };
}

test "in face: a point under an edge whose ends carry gaps, on it by the segment between them and off its line, is on the face's boundary as the paves read it, with the face's edges in trees or not" {
    // The paves put such a point on the edge (`pave.Filler.onEdgeVerdict`, the segment
    // and the edge's gap, or the line); by the edge's line alone the face's reading put a
    // point that is no vertex inside the face (the audit of 2026-12-14, O3-a)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var box = try primitives.box(talloc.allocator(), tol, 2, 2, 1, false, &diag);
    defer box.deinit();
    const gap = GAPPED_EDGE_MISS * tol.zone;
    for (box.vertices.items) |*v| {
        const p = &box.geometry.points.items[@backingInt(v.point)];
        if (p[1] != 0 or p[2] != 1) continue;
        p[2] -= gap;
        v.gap = gap;
    }
    // The front face: its plane y = 0
    const front = for (box.faces.items, 0..) |face, i| {
        const frame = box.geometry.planes.items[face.surface.index].frame;
        if (@abs(frame.origin[1]) == 0 and @abs(vec.dot(frame.z, .{ 0, 1, 0 })) == 1) break types.FaceIndex.of(i);
    } else return error.TestNoFront;
    const decide: incidence.Decider = .{ .tol = tol, .scale = 2 };
    var index = try face_edges.FaceEdges.build(talloc.allocator(), &box, front, tol.xsect + 2 * tol.zone + decide.band(), &diag);
    defer index.deinit(talloc.allocator());
    for (GAPPED_EDGE_DEPTHS) |depth| {
        errdefer std.debug.print("{d} tolerances under the segment\n", .{depth.under});
        const q: vec.Vec3 = .{ 1, 0, 1 - gap - depth.under * tol.xsect };
        try testing.expectEqual(depth.place, try in_face.placeWithin(decide, .own, &box, front, q, 0, null, &diag));
        try testing.expectEqual(depth.place, try in_face.placeWithin(decide, .own, &box, front, q, 0, &index, &diag));
    }
}

test "in face: a point near the origin at its reach of a long edge is at the tolerance to the edge's rounding, not to its own, however the face is turned (the rounding audit, D10)" {
    // The edge's ends are rounded at their own size and the distance with them: read at the
    // point's size, the verdict was which way the ends had rounded
    talloc.begin();
    defer talloc.end();
    for (LONG_EDGES) |long| for (0..8) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const turn = 0.8 * @as(f64, @floatFromInt(k));
        const along: Vec2 = .{ @cos(turn), @sin(turn) };
        const across: Vec2 = .{ -along[1], along[0] };
        var corners = [3]Vec2{ .{ -0.4 * long, 0 }, .{ long, 0 }, .{ 0, long } };
        for (&corners) |*corner| {
            const q = corner.*;
            corner.* = .{ q[0] * along[0] + q[1] * across[0], q[0] * along[1] + q[1] * across[1] };
        }
        var sheet = try primitives.polygon(talloc.allocator(), tol, &corners, &diag);
        defer sheet.deinit();
        for (BAND_SHARES) |share| for ([_]f64{ -1, 1 }) |side| {
            const off = side * (tol.xsect + share * canonical.roundingAt(long));
            const p: vec.Vec3 = .{ off * across[0], off * across[1], 0 };
            errdefer std.debug.print("an edge {d} long turned {d}: {d} bands past reach, side {d}\n", .{ long, turn, share, side });
            const got = try planar_faces.placed(&sheet, .own, types.FaceIndex.of(0), p, 0, tol, &diag);
            const want: std.meta.Tag(in_face.Placed) = if (share < -1) .boundary else if (share <= 1) .at_tolerance else if (side > 0) .inside else .outside;
            try testing.expectEqual(want, std.meta.activeTag(got));
        };
    };
}

test "in face: a point near the origin at its reach of a side of a large circle or ellipse is at the tolerance to the curve's rounding, not to its own or its ends', however the face is turned (the review of find re)" {
    // The distance from an arc is its centre's less its radius: rounded at those, not at the
    // point near the origin nor at the arc's ends
    talloc.begin();
    defer talloc.end();
    for (LARGE_RADII) |r| for ([_]bool{ false, true }) |as_ellipse| for (0..8) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const turn = 0.8 * @as(f64, @floatFromInt(k));
        const along: Vec2 = .{ @cos(turn), @sin(turn) };
        const across: Vec2 = .{ -along[1], along[0] };
        // Under the arc through the origin about the point `r` down from it
        const low = -LARGE_HALF * LARGE_HALF / (r + @sqrt((r - LARGE_HALF) * (r + LARGE_HALF)));
        var p = [4]Vec2{ .{ LARGE_HALF, low }, .{ -LARGE_HALF, low }, .{ -LARGE_HALF, -LARGE_HALF }, .{ LARGE_HALF, -LARGE_HALF } };
        for (&p) |*q| q.* = vec.add2(vec.scale2(along, q[0]), vec.scale2(across, q[1]));
        var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = p[0], .b = p[1], .arc = .{ .c = vec.scale2(across, -r), .r = r, .ccw = true } }, .{ .a = p[1], .b = p[2] }, .{ .a = p[2], .b = p[3] }, .{ .a = p[3], .b = p[0] } }}, &diag);
        defer sheet.deinit();
        var size: f64 = 0;
        for (0..sheet.edges.items.len) |i| {
            const e = sheet.edge(.of(i));
            if (sheet.geometry.curve(e.curve) != .circle) continue;
            const circle = sheet.geometry.curve(e.curve).circle;
            size = circle.lengthReach();
            if (as_ellipse) e.curve = try sheet.geometry.addEllipse(sheet.allocator, .{ .c = circle.c, .x = circle.x, .y = circle.y, .a = r, .b = r });
        }
        for (BAND_SHARES) |share| for ([_]f64{ -1, 1 }) |side| {
            const off = side * (tol.xsect + share * canonical.roundingAt(size));
            errdefer std.debug.print("a radius of {d}, an ellipse's {}, turned {d}: {d} bands past reach, side {d}\n", .{ r, as_ellipse, turn, share, side });
            const got = try planar_faces.placed(&sheet, .own, types.FaceIndex.of(0), .{ off * across[0], off * across[1], 0 }, 0, tol, &diag);
            const want: std.meta.Tag(in_face.Placed) = if (share < -1) .boundary else if (share <= 1) .at_tolerance else if (side > 0) .outside else .inside;
            try testing.expectEqual(want, std.meta.activeTag(got));
        };
    };
}

test "in face: a point at its reach of an edge cut from a long one is at the tolerance to the rounding of the line it keeps (the review of find re)" {
    // The edge near the origin on a line whose point lies far from it: the distance from the
    // line is rounded there. Read at the edge's ends, which side of the reach it was hung on
    // that rounding (1,435 of 20,000 points beside a cube cut from the end of a bar)
    talloc.begin();
    defer talloc.end();
    for (LONG_EDGES) |long| for (0..8) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const turn = 0.8 * @as(f64, @floatFromInt(k));
        const along: Vec2 = .{ @cos(turn), @sin(turn) };
        const across: Vec2 = .{ -along[1], along[0] };
        var corners = [4]Vec2{ .{ -1, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ -1, 1 } };
        for (&corners) |*q| q.* = vec.add2(vec.scale2(along, q[0]), vec.scale2(across, q[1]));
        var sheet = try primitives.polygon(talloc.allocator(), tol, &corners, &diag);
        defer sheet.deinit();
        // The line of the side through the origin, from a point of it `long` off
        for (0..sheet.edges.items.len) |i| {
            const e = sheet.edge(.of(i));
            const line = sheet.geometry.curve(e.curve).line;
            if (vec.length(vec.cross(line.o, line.d)) > 0.5) continue;
            e.curve = try sheet.geometry.addLine(sheet.allocator, .{ .o = vec.addScaled(line.o, line.d, long), .d = line.d });
            e.t0 -= long;
            e.t1 -= long;
        }
        for (BAND_SHARES) |share| for ([_]f64{ -1, 1 }) |side| {
            const off = side * (tol.xsect + share * canonical.roundingAt(long));
            errdefer std.debug.print("a line's point {d} off, turned {d}: {d} bands past reach, side {d}\n", .{ long, turn, share, side });
            const got = try planar_faces.placed(&sheet, .own, types.FaceIndex.of(0), .{ off * across[0], off * across[1], 0 }, 0, tol, &diag);
            const want: std.meta.Tag(in_face.Placed) = if (share < -1) .boundary else if (share <= 1) .at_tolerance else if (side > 0) .inside else .outside;
            try testing.expectEqual(want, std.meta.activeTag(got));
        };
    };
}

test "in face: of two parts of a boundary at the tolerance the same is told whichever comes first: the nearer, then the one of the least limit, then of the widest band" {
    const shares = [_]f64{ 1, 2, 3 };
    for (0..27 * 27) |k| {
        var two: [2]canonical.Verdict = undefined;
        var rest = k;
        for (&two) |*v| {
            const measured = shares[rest % 3];
            const limit = shares[rest / 3 % 3];
            const band = shares[rest / 9 % 3];
            v.* = .{ .at_tolerance = .{ .measured = measured, .limit = limit, .band = band } };
            rest /= 27;
        }
        const told = in_face.onEither(two[0], two[1]).at_tolerance;
        try testing.expectEqual(told, in_face.onEither(two[1], two[0]).at_tolerance);
        for (two) |v| {
            const c = v.at_tolerance;
            const before = if (c.measured != told.measured) c.measured < told.measured else if (c.limit != told.limit) c.limit < told.limit else c.band > told.band;
            try testing.expect(!before);
        }
    }
}

test "in face: a point on a straight piece of a loop is held by no loop, on any side or corner, whichever way the loop runs and however it lies" {
    const square = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } };
    const readings = [_]in_face.OnLoops{ .exact, .{ .to_rounding = tol } };
    for (readings) |read_on| for (0..2) |way| for (0..4) |first| for (0..5) |i| for (0..5) |j| {
        const at: Vec2 = .{ @as(f64, @floatFromInt(i)) / 2, @as(f64, @floatFromInt(j)) / 2 };
        var count: in_face.Crossings = .{ .at = at, .read_on = read_on };
        for (0..4) |k| {
            const a = square[(first + k) % 4];
            const b = square[(first + k + 1) % 4];
            count.add(if (way == 0) .{ .a = a, .b = b } else .{ .a = b, .b = a });
        }
        const inner = i > 0 and i < 4 and j > 0 and j < 4;
        try testing.expectEqual(inner, count.holds());
    };
}

test "in face: a ray's place on a face is its boundary within the zone of an edge, inside it or out, by the face's edges in trees as without" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try disc(DISC_CENTRE, 0.7, 1, false, &diag);
    defer sheet.deinit();
    const f = types.FaceIndex.of(0);
    var index = try face_edges.FaceEdges.buildForRays(talloc.allocator(), &sheet, f, tol.zone, &diag);
    defer index.deinit(talloc.allocator());
    for ([_]f64{ -3, -1.01, -0.99, -0.5, 0, 0.5, 0.99, 1.01, 3 }) |zones| for (0..POINT_ANGLES) |k| {
        const angle = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / POINT_ANGLES;
        const r = DISC_RADIUS + zones * tol.zone;
        const p: vec.Vec3 = .{ DISC_CENTRE[0] + r * @cos(angle), DISC_CENTRE[1] + r * @sin(angle), 0 };
        const place: in_face.Place = if (@abs(zones) < 1) .boundary else if (zones < 0) .inside else .outside;
        for ([_]?*const face_edges.FaceEdges{ null, &index }) |edges| {
            try testing.expectEqual(place, try in_face.meeting(&sheet, f, p, in_face.uvOf(&sheet, f, p), edges, &diag));
        }
    };
}

test "in face: every place between an edge and the side its face is drawn with is the face's boundary, the two however far apart, and the chord of a round edge is no side of it" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A quarter of a disc, its top's plane lifted off its edges, as a boolean leaves one
    const ring = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } },
        .{ .a = .{ 2, 0 }, .b = .{ 0, 2 }, .arc = .{ .c = .{ 0, 0 }, .r = 2, .ccw = true } },
        .{ .a = .{ 0, 2 }, .b = .{ 0, 0 } },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
    defer sheet.deinit();
    for ([_]f64{ 1.5, 3, 5 }) |lifted| {
        var body = try sweep.extrude(talloc.allocator(), &sheet, .{ 0, 0, 1 }, .{}, &diag);
        defer body.deinit();
        const top: types.FaceIndex = for (body.faces.items, 0..) |face, i| {
            if (face.surface.kind != .plane) continue;
            const plane = &body.geometry.planes.items[face.surface.index];
            if (@abs(plane.frame.z[2]) < 0.5 or plane.frame.origin[2] < 0.5) continue;
            plane.frame.origin[2] += lifted * tol.zone;
            break types.FaceIndex.of(i);
        } else return error.TestUnexpectedResult;
        // How near either a place between is at least: the zone, or half the way between
        const reach = @max(1, lifted / 2);
        for (0..41) |k| {
            const over = -reach - 1 + (lifted + 2 * reach + 2) * @as(f64, @floatFromInt(k)) / 40;
            const past = @max(-over, over - lifted) - reach;
            // At the reach itself the rounding says
            if (@abs(past) < 1e-3) continue;
            const on = past < 0;
            errdefer std.debug.print("lifted {d}, over {d}\n", .{ lifted, over });
            try testing.expectEqual(on, try in_face.atEdge(&body, top, .{ 1, 0, 1 + over * tol.zone }, tol.zone, &diag));
        }
        const inner: vec.Vec3 = .{ 1, 1, 1 + lifted * tol.zone };
        try testing.expect(!try in_face.atEdge(&body, top, inner, tol.zone, &diag));
        try testing.expectEqual(in_face.Place.inside, try in_face.meeting(&body, top, inner, in_face.uvOf(&body, top, inner), null, &diag));
    }
}
