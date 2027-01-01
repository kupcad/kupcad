const std = @import("std");
const talloc = @import("../test_alloc.zig");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const geometry = @import("../geometry/types.zig");
const canonical = @import("../geometry/canonical.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics_mod = @import("../diagnostics.zig");
const Diagnostics = diagnostics_mod.Diagnostics;
const types = @import("../topology/types.zig");
const Body = @import("../topology/body.zig").Body;
const traverse = @import("../topology/traverse.zig");
const check = @import("../topology/check.zig");
const primitives = @import("primitives.zig");
const sew = @import("sew.zig");
const hull = @import("hull.zig");
const bbox = @import("../topology/bbox.zig");
const body_json = @import("../io/body_json.zig");
const mass = @import("../measure/mass.zig");
const trig = @import("../math/trig.zig");
const test_helpers = @import("../test_helpers.zig");
const test_moves = @import("../test_moves.zig");
const areaOf = test_helpers.areaOf;
const expectValid = test_helpers.expectValid;
const expectVec = test_helpers.expectVec;
const expectCounts = test_helpers.expectCounts;
const Vec3 = vec.Vec3;
const Vec2 = vec.Vec2;
const PI = std.math.pi;

const tol = Tolerance.fromZone(1e-5);
/// Cones far wider than high: their radii, and heights from past the feature size.
const FLAT_CONE_RADII = [_]f64{ 1000, 10_000, 100_000 };
const FLAT_CONE_HEIGHTS = [_]f64{ 4.5e-5, 1e-4, 1e-3, 1e-2 };
/// A tetrahedron on the unit right triangle with its apex `LOW_THIN` or `LOW_APART` zones
/// over (0.3, 0.3): under twice the zone (the intersection tolerance) its sides lie in its
/// base's plane, faces on each other; past it, near the base but apart. Not the zone or
/// twice it themselves, where rounding has it either way.
const LOW_BASE = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
const LOW_APEX: [2]f64 = .{ 0.3, 0.3 };
const LOW_TRIANGLES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };
const LOW_THIN = [_]f64{ 1.25, 1.5, 1.9 };
const LOW_APART = [_]f64{ 2.5, 3, 5 };
/// Tetrahedra under two zones high: their sides, heights in zones, and where the base's third corner
/// and the apex stand, in sides.
const THIN_TETRA_SIDES = [_]f64{ 3e-4, 1e-3, 5e-3, 5e-2 };
const THIN_TETRA_HEIGHTS = [_]f64{ 0.15, 0.3, 0.5, 0.8, 1.1, 1.5 };
const THIN_TETRA_CORNERS = [_]Vec2{ .{ 0.3, 0.8 }, .{ -0.2, 0.5 }, .{ 0.7, 0.35 }, .{ 0.4, 0.3 }, .{ 1.3, 0.9 } };
/// A flat needle of a prism `NEEDLE_LONG` long, 1 wide at its short end and 1 deep, and an
/// edge over the needle by that end, of a solid of its own, by zones under, at and over
/// the least two features lie apart: the needle's three corners, listed from any of them.
const NEEDLE_LONG = [_]f64{ 1e2, 1e4, 1e5, 1e6 };
const NEEDLE_TURNS = 12;
/// How often a body is moved to see that no number of moves adds up to a fault.
const REPEATED_MOVES = 30;
const NEEDLE_APART = [_]f64{ 1.9, 2, 2.1 };
const NEEDLE_TOPS = [_][3]u32{ .{ 0, 1, 2 }, .{ 1, 2, 0 }, .{ 2, 0, 1 } };
const NEEDLE_REST = [_][3]u32{ .{ 3, 5, 4 }, .{ 0, 4, 1 }, .{ 0, 3, 4 }, .{ 1, 5, 2 }, .{ 1, 4, 5 }, .{ 2, 3, 0 }, .{ 2, 5, 3 }, .{ 6, 7, 9 }, .{ 6, 9, 8 }, .{ 6, 10, 7 }, .{ 6, 11, 10 }, .{ 8, 10, 11 }, .{ 8, 9, 10 }, .{ 6, 8, 11 }, .{ 7, 10, 9 } };
/// How far along each axis a second unit cube is nudged in the tests of a hull of two cubes
/// nearly one: their corners 1.73 and 2.6 zones apart, past the zone the hull welds at,
/// about the intersection tolerance.
const WELD_NUDGES = [_]f64{ 1e-5, 1.5e-5 };
/// Lunes of two circles through one vertex, the second's tangent there tilted toward the
/// first by the angle (degrees, under the angular tolerance): batch E's probe's (cs, radii
/// 10 and 2 at 0.2°, 1.015 of the least area of no sliver), and neighbours on either side
/// of that least area.
const LUNE_FIND_RADII = [2]f64{ 10, 2 };
const LUNE_FIND_TILT = 0.2;
const LUNE_RADII = [_][2]f64{ .{ 10, 2 }, .{ 8, 2 }, .{ 10, 3 } };
const LUNE_TILTS = [_]f64{ 0.15, 0.18, 0.2, 0.22, 0.3 };

/// The disc and the round hole near its rim of the hole rule's tests (the audit of
/// 2026-11-22): the hole's centre at `RIM_HOLE_AT` from the disc's, on rays every
/// `RIM_HOLE_STEP` degrees from `RIM_HOLE_FIRST` (between the points a half circle sampled
/// four times is a polygon of: 22.5°, where the octagon is 0.924 of the radius).
const RIM_DISC: f64 = 10;
const RIM_HOLE: f64 = 0.2;
const RIM_HOLE_AT: f64 = 9.5;
const RIM_HOLE_OUT: f64 = 10.5;
const RIM_HOLE_FIRST: f64 = 22.5;
const RIM_HOLE_STEP: f64 = 11.25;
const RIM_HOLE_RAYS: usize = 32;
/// C rings for the winding rule's tests: the outer arc's sweep in degrees about −x, the
/// inner radius as a share of the outer (`C_OUTER`), and how many edges the inner arc is in
/// (a tooth touching it at each cut).
const C_OUTER: f64 = 10;
const C_SWEEPS = [_]f64{ 90, 180, 270, 340 };
const C_SHARES = [_]f64{ 0.85, 0.9, 0.93, 0.97 };
const C_CUTS = [_]usize{ 1, 2, 3, 5 };
/// How far back from the inner arc a tooth's base is, and half its width.
const C_TOOTH = [2]f64{ 1, 0.3 };
/// How far a polyhedron's repeated corner lies from its first copy in the welding tests:
/// the same coordinates, and within the zone (audit 2026-12-06 E2).
const REPEAT_NUDGES = [_]f64{ 0, 1e-7, 5e-6 };
const MAX_C_TEETH: usize = 4;

/// Twice the signed area of a loop's chords in its face's UV: positive when counter-
/// clockwise. Through the pcurves where they exist (a face past the seam wraps), by
/// projection on a plane.
fn loopAreaUv(body: *const Body, l: types.LoopIndex) !f64 {
    const face = body.face(body.loop(l).face);
    const surface = body.geometry.surface(face.surface);
    var area: f64 = 0;
    var it = traverse.Coedges.init(body, l);
    while (try it.next()) |c| {
        const ce = body.coedge(c);
        const e = body.edge(ce.edge);
        // Three points along the coedge (a two-edge loop has no chord area)
        const ts = if (ce.same_sense) [3]f64{ e.t0, (e.t0 + e.t1) / 2, e.t1 } else [3]f64{ e.t1, (e.t0 + e.t1) / 2, e.t0 };
        var uv: [3]vec.Vec2 = undefined;
        for (ts, 0..) |t, k| {
            uv[k] = if (ce.pcurve.isNone())
                surface.project(body.geometry.curve(e.curve).eval(t), tol.approx, 50)
            else
                body.geometry.pcurve(ce.pcurve).eval(t);
        }
        area += uv[0][0] * uv[1][1] - uv[1][0] * uv[0][1];
        area += uv[1][0] * uv[2][1] - uv[2][0] * uv[1][1];
    }
    return area;
}

test "box: counts, the checker, the bounds, and every face counter-clockwise about its outward normal" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try primitives.box(talloc.allocator(), tol, 2, 3, 4, false, &diag);
    defer b.deinit();
    try expectCounts(&b, 8, 12, 6, 6);
    try expectValid(&b);
    try testing.expectEqual(@as(usize, 6), b.geometry.planes.items.len);
    try testing.expectEqual(@as(usize, 12), b.geometry.lines.items.len);
    const box = try bbox.bodyBounds(&b);
    try expectVec(.{ 0, 0, 0 }, box.min, 1e-12);
    try expectVec(.{ 2, 3, 4 }, box.max, 1e-12);
    for (b.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&b, types.LoopIndex.of(i)) > 0);
    // Every face's outward normal points away from the centre
    for (b.faces.items) |f| {
        const n = b.geometry.surface(f.surface).normal(0, 0);
        const o = b.geometry.planes.items[f.surface.index].frame.origin;
        try testing.expect(vec.dot(n, vec.sub(o, .{ 1, 1.5, 2 })) > 0);
    }
    var c = try primitives.box(talloc.allocator(), tol, 2, 2, 2, true, &diag);
    defer c.deinit();
    const cbox = try bbox.bodyBounds(&c);
    try expectVec(.{ -1, -1, -1 }, cbox.min, 1e-12);
    try expectVec(.{ 1, 1, 1 }, cbox.max, 1e-12);
    try testing.expectError(error.InvalidInput, primitives.box(talloc.allocator(), tol, 0, 1, 1, false, &diag));
    try testing.expectError(error.InvalidInput, primitives.box(talloc.allocator(), tol, 1, std.math.nan(f64), 1, false, &diag));
}

test "cylinder: two half-faces with seams and pcurves, two caps, the checker and the bounds" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try primitives.cylinder(talloc.allocator(), tol, 2, 5, true, &diag);
    defer b.deinit();
    try expectCounts(&b, 4, 6, 4, 4);
    try expectValid(&b);
    try testing.expectEqual(@as(usize, 1), b.geometry.cylinders.items.len);
    try testing.expectEqual(@as(usize, 2), b.geometry.circles.items.len);
    const box = try bbox.bodyBounds(&b);
    try expectVec(.{ -2, -2, -2.5 }, box.min, 1e-12);
    try expectVec(.{ 2, 2, 2.5 }, box.max, 1e-12);
    var seams: usize = 0;
    var g1: usize = 0;
    for (b.edges.items) |e| {
        seams += @intFromBool(e.flags.seam);
        g1 += @intFromBool(e.regularity == .g1);
    }
    try testing.expectEqual(@as(usize, 2), seams);
    try testing.expectEqual(@as(usize, 2), g1);
    // Every loop counter-clockwise in its face's UV; the side faces have pcurves, the caps none
    for (b.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&b, types.LoopIndex.of(i)) > 0);
    for (b.coedges.items) |c| {
        const on_side = b.face(b.loop(c.loop).face).surface.kind == .cylinder;
        try testing.expectEqual(on_side, !c.pcurve.isNone());
    }
}

test "sphere: two hemispheres, one meridian circle in two halves, a degenerate edge per pole per face" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try primitives.sphere(talloc.allocator(), tol, 3, &diag);
    defer b.deinit();
    try expectCounts(&b, 2, 6, 2, 2);
    try expectValid(&b);
    try testing.expectEqual(@as(usize, 1), b.geometry.spheres.items.len);
    try testing.expectEqual(@as(usize, 3), b.geometry.circles.items.len);
    const box = try bbox.bodyBounds(&b);
    try expectVec(.{ -3, -3, -3 }, box.min, 1e-12);
    try expectVec(.{ 3, 3, 3 }, box.max, 1e-12);
    var degenerate: usize = 0;
    var seams: usize = 0;
    for (b.edges.items) |e| {
        degenerate += @intFromBool(e.flags.degenerate);
        seams += @intFromBool(e.flags.seam);
        if (e.flags.degenerate) try testing.expectEqual(e.start, e.end);
    }
    try testing.expectEqual(@as(usize, 4), degenerate);
    try testing.expectEqual(@as(usize, 2), seams);
    for (b.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&b, types.LoopIndex.of(i)) > 0);
    for (b.coedges.items) |c| try testing.expect(!c.pcurve.isNone());
    try testing.expectError(error.InvalidInput, primitives.sphere(talloc.allocator(), tol, 0, &diag));
}

test "cone: two half-faces and caps; an apex is a degenerate edge per face; equal radii are the cylinder" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var frustum = try primitives.cone(talloc.allocator(), tol, 2, 1, 3, false, &diag);
    defer frustum.deinit();
    try expectCounts(&frustum, 4, 6, 4, 4);
    try expectValid(&frustum);
    try testing.expectEqual(@as(usize, 1), frustum.geometry.cones.items.len);
    try testing.expectEqual(@as(usize, 2), frustum.geometry.circles.items.len);
    const fbox = try bbox.bodyBounds(&frustum);
    try expectVec(.{ -2, -2, 0 }, fbox.min, 1e-12);
    try expectVec(.{ 2, 2, 3 }, fbox.max, 1e-12);
    for (frustum.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&frustum, types.LoopIndex.of(i)) > 0);
    // The side's outward normal leans up and out for a cone narrowing upward
    const n = frustum.geometry.surface(frustum.faces.items[0].surface).normal(0, 0);
    try testing.expect(n[0] > 0 and n[2] > 0);

    var apex_up = try primitives.cone(talloc.allocator(), tol, 2, 0, 3, true, &diag);
    defer apex_up.deinit();
    try expectCounts(&apex_up, 3, 6, 3, 3);
    try expectValid(&apex_up);
    const abox = try bbox.bodyBounds(&apex_up);
    try expectVec(.{ -2, -2, -1.5 }, abox.min, 1e-12);
    try expectVec(.{ 2, 2, 1.5 }, abox.max, 1e-12);
    var degenerate: usize = 0;
    for (apex_up.edges.items) |e| degenerate += @intFromBool(e.flags.degenerate);
    try testing.expectEqual(@as(usize, 2), degenerate);
    for (apex_up.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&apex_up, types.LoopIndex.of(i)) > 0);

    var apex_down = try primitives.cone(talloc.allocator(), tol, 0, 2, 3, false, &diag);
    defer apex_down.deinit();
    try expectCounts(&apex_down, 3, 6, 3, 3);
    try expectValid(&apex_down);
    const dbox = try bbox.bodyBounds(&apex_down);
    try expectVec(.{ -2, -2, 0 }, dbox.min, 1e-12);
    try expectVec(.{ 2, 2, 3 }, dbox.max, 1e-12);

    var same = try primitives.cone(talloc.allocator(), tol, 2, 2, 3, false, &diag);
    defer same.deinit();
    try testing.expectEqual(@as(usize, 1), same.geometry.cylinders.items.len);
    try testing.expectError(error.InvalidInput, primitives.cone(talloc.allocator(), tol, 0, 0, 3, false, &diag));
    try testing.expectError(error.InvalidInput, primitives.cone(talloc.allocator(), tol, -1, 2, 3, false, &diag));
    try testing.expectError(error.InvalidInput, primitives.cone(talloc.allocator(), tol, 1, 2, 0, false, &diag));
}

test "torus: four faces over the two periods, eight arcs, the checker, the bounds" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var b = try primitives.torus(talloc.allocator(), tol, 5, 2, &diag);
    defer b.deinit();
    try expectCounts(&b, 4, 8, 4, 4);
    try expectValid(&b);
    try testing.expectEqual(@as(usize, 1), b.geometry.tori.items.len);
    try testing.expectEqual(@as(usize, 4), b.geometry.circles.items.len);
    const box = try bbox.bodyBounds(&b);
    try expectVec(.{ -7, -7, -2 }, box.min, 1e-12);
    try expectVec(.{ 7, 7, 2 }, box.max, 1e-12);
    for (b.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&b, types.LoopIndex.of(i)) > 0);
    for (b.coedges.items) |c| try testing.expect(!c.pcurve.isNone());
    // Every edge has its two coedges, opposite
    for (b.edges.items) |e| {
        const partner = b.coedge(e.coedge).partner;
        try testing.expect(partner != .none);
        try testing.expect(b.coedge(partner).same_sense != b.coedge(e.coedge).same_sense);
    }
    try testing.expectError(error.InvalidInput, primitives.torus(talloc.allocator(), tol, 2, 2, &diag));
    try testing.expectError(error.InvalidInput, primitives.torus(talloc.allocator(), tol, 2, -1, &diag));
}

test "sketches: a square, an exact circle, a polygon turned around, polygons with a hole" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sq = try primitives.square(talloc.allocator(), tol, 4, 2, true, &diag);
    defer sq.deinit();
    try testing.expectEqual(@import("../topology/body.zig").Kind.sheet, sq.kind);
    try expectCounts(&sq, 4, 4, 1, 1);
    try expectValid(&sq);
    const sbox = try bbox.bodyBounds(&sq);
    try expectVec(.{ -2, -1, 0 }, sbox.min, 1e-12);
    try expectVec(.{ 2, 1, 0 }, sbox.max, 1e-12);

    var ci = try primitives.circle(talloc.allocator(), tol, 3, &diag);
    defer ci.deinit();
    try expectCounts(&ci, 2, 2, 1, 1);
    try expectValid(&ci);
    const cbox = try bbox.bodyBounds(&ci);
    try expectVec(.{ -3, -3, 0 }, cbox.min, 1e-12);
    try expectVec(.{ 3, 3, 0 }, cbox.max, 1e-12);
    try testing.expect(try loopAreaUv(&ci, types.LoopIndex.of(0)) > 0);

    // A clockwise triangle is turned around
    const cw = [_]vec.Vec2{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 0 } };
    var tri = try primitives.polygon(talloc.allocator(), tol, &cw, &diag);
    defer tri.deinit();
    try expectValid(&tri);
    try testing.expect(try loopAreaUv(&tri, types.LoopIndex.of(0)) > 0);

    // A square with a square hole: the hole clockwise
    const outer = [_]vec.Vec2{ .{ -10, -10 }, .{ 10, -10 }, .{ 10, 10 }, .{ -10, 10 } };
    const inner = [_]vec.Vec2{ .{ -5, -5 }, .{ -5, 5 }, .{ 5, 5 }, .{ 5, -5 } };
    var holed = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &outer, &inner }, &diag);
    defer holed.deinit();
    try expectCounts(&holed, 8, 8, 1, 2);
    try expectValid(&holed);
    const face = types.FaceIndex.of(0);
    const first = holed.face(face).first_loop;
    const second = holed.loop(first).next_in_face;
    try testing.expect(try loopAreaUv(&holed, first) > 0);
    try testing.expect(try loopAreaUv(&holed, second) < 0);
    // A point repeated, and the first again at the end, are one corner each: the same
    // body as the clean outline, the corner given twice at the middle of its two (the
    // overlay welds points within the zone as a set, the audit of 2026-12-07, W2)
    const clean = [_]vec.Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 } };
    const written_closed = [_]vec.Vec2{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 0 + 1e-7 }, .{ 4, 3 }, .{ 0, 0 } };
    var a = try primitives.polygon(talloc.allocator(), tol, &clean, &diag);
    defer a.deinit();
    var b = try primitives.polygon(talloc.allocator(), tol, &written_closed, &diag);
    defer b.deinit();
    const moved = [_]vec.Vec2{ .{ 0, 0 }, .{ 4, 0 + 0.5e-7 }, .{ 4, 3 } };
    var c = try primitives.polygon(talloc.allocator(), tol, &moved, &diag);
    defer c.deinit();
    try testing.expectEqual(try body_json.hash(talloc.allocator(), &c), try body_json.hash(talloc.allocator(), &b));
    try testing.expectEqual(a.counts(), b.counts());
    // Refusals
    try testing.expectError(error.InvalidInput, primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 1, 0 } }, &diag));
    try testing.expectError(error.Degenerate, primitives.polygon(talloc.allocator(), tol, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 0 }, .{ 0, 0 } }, &diag));
    try testing.expectError(error.InvalidInput, primitives.circle(talloc.allocator(), tol, -1, &diag));
}

test "polyhedron: a pyramid, the checker, and refusals of bad indices and open shells" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 10, 0, 0 }, .{ 10, 10, 0 }, .{ 0, 10, 0 }, .{ 5, 5, 10 } };
    const tris = [_][3]u32{ .{ 0, 3, 2 }, .{ 0, 2, 1 }, .{ 0, 1, 4 }, .{ 1, 2, 4 }, .{ 2, 3, 4 }, .{ 3, 0, 4 } };
    var p = try primitives.polyhedron(talloc.allocator(), tol, &pts, &tris, &diag);
    defer p.deinit();
    try expectCounts(&p, 5, 9, 6, 6);
    try expectValid(&p);
    // The two base triangles share one plane record
    try testing.expectEqual(@as(usize, 5), p.geometry.planes.items.len);
    for (p.loops.items, 0..) |_, i| try testing.expect(try loopAreaUv(&p, types.LoopIndex.of(i)) > 0);
    const bad = [_][3]u32{.{ 0, 1, 9 }};
    try testing.expectError(error.InvalidInput, primitives.polyhedron(talloc.allocator(), tol, &pts, &bad, &diag));
    try testing.expectError(error.NotValid, primitives.polyhedron(talloc.allocator(), tol, &pts, tris[0..3], &diag));
    try testing.expect(diag.failures() >= 2);
}

test "polyhedron: a corner listed twice, at one place or within the zone, is one vertex wherever the solid lies" {
    // Audit 2026-12-06 E2: a vertex per input index left the triangles using either copy
    // of the apex unsewn ("an edge has not one or two coedges"). The interner decides the
    // copies are one point; one vertex per point record carries that. Turned, mirrored in
    // x, y and z (triangles reversed), moved 3e5 out.
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tris = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 4 }, .{ 2, 0, 4 } };
    const c = @cos(0.7);
    const s = @sin(0.7);
    const moves = [_]struct { m: [3]Vec3, at: Vec3 }{
        .{ .m = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } }, .at = .{ 0, 0, 0 } },
        .{ .m = .{ .{ c, -s, 0 }, .{ s, c, 0 }, .{ 0, 0, 1 } }, .at = .{ 0, 0, 0 } },
        .{ .m = .{ .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } }, .at = .{ 0, 0, 0 } },
        .{ .m = .{ .{ 1, 0, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 } }, .at = .{ 0, 0, 0 } },
        .{ .m = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, -1 } }, .at = .{ 0, 0, 0 } },
        .{ .m = .{ .{ c, 0, s }, .{ 0, 1, 0 }, .{ -s, 0, c } }, .at = .{ 3e5, -3e5, 3e5 } },
    };
    for (REPEAT_NUDGES) |nudge| for (moves) |mv| {
        const raw = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ nudge, 0, 1 } };
        var pts: [raw.len]Vec3 = undefined;
        for (raw, &pts) |r, *p| p.* = vec.add(mv.at, .{ vec.dot(mv.m[0], r), vec.dot(mv.m[1], r), vec.dot(mv.m[2], r) });
        const det = vec.dot(mv.m[0], vec.cross(mv.m[1], mv.m[2]));
        var turned = tris;
        if (det < 0) for (&turned) |*t| std.mem.swap(u32, &t[1], &t[2]);
        var b = try primitives.polyhedron(talloc.allocator(), tol, &pts, &turned, &diag);
        defer b.deinit();
        try expectCounts(&b, 4, 6, 4, 4);
        try expectValid(&b);
        try testing.expectApproxEqAbs(@as(f64, 1.0 / 6.0), (try mass.mass(&b, .{}, &diag)).volume, 1e-6);
    };
    // A triangle two of whose corners are the welded copies collapses: refused, named
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 1e-7, 0, 1 } };
    const collapsed = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 }, .{ 0, 3, 4 } };
    try testing.expectError(error.Degenerate, primitives.polyhedron(talloc.allocator(), tol, &pts, &collapsed, &diag));
    try testing.expectEqual(diagnostics_mod.Code.edge_too_short, diag.first().?.code);
}

test "hull: a cube's corners with interior points give the cube; two cubes give their hull" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var pts = std.ArrayList(Vec3).empty;
    defer pts.deinit(talloc.allocator());
    for ([_]f64{ 0, 10 }) |x| for ([_]f64{ 0, 10 }) |y| for ([_]f64{ 0, 10 }) |z| try pts.append(talloc.allocator(), .{ x, y, z });
    try pts.append(talloc.allocator(), .{ 5, 5, 5 });
    try pts.append(talloc.allocator(), .{ 2, 3, 4 });
    var h = try hull.hull(talloc.allocator(), tol, pts.items, &diag);
    defer h.deinit();
    try expectValid(&h);
    // The cube's faces, one for each plane its triangles were given
    try testing.expectEqual(@as(usize, 8), h.counts().vertices);
    try testing.expectEqual(@as(usize, 6), h.counts().faces);
    try testing.expectEqual(@as(usize, 6), h.geometry.planes.items.len);
    const box = try bbox.bodyBounds(&h);
    try expectVec(.{ 0, 0, 0 }, box.min, 1e-12);
    try expectVec(.{ 10, 10, 10 }, box.max, 1e-12);
    // Two cubes 20 apart: a 30 × 10 × 10 box
    for (0..8) |i| try pts.append(talloc.allocator(), vec.add(pts.items[i], .{ 20, 0, 0 }));
    var two = try hull.hull(talloc.allocator(), tol, pts.items, &diag);
    defer two.deinit();
    try expectValid(&two);
    try testing.expectEqual(@as(usize, 8), two.counts().vertices);
    const tbox = try bbox.bodyBounds(&two);
    try expectVec(.{ 30, 10, 10 }, tbox.max, 1e-12);
    // Coplanar or too few points
    try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } }, &diag));
    try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, pts.items[0..3], &diag));
}

test "hull: faces by the interner's plane records, points by its point records: a flat tetrahedron, a cube with points within the zone of it" {
    // Item 4 of the research review (Leo, 2026-11-14: decide once). A tetrahedron whose
    // opposite edges are 1.5e-5 apart: its upper faces, 1.5e-5 apart at their far corners,
    // were one face by the hull's own coplanarity test and two plane records by the
    // interner's, and the fans did not sew. They sew, and the solid, thinner than the
    // intersection tolerance in its middle, is refused for that alone (find nu); past it, made
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, &.{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 1.5e-5 }, .{ 0, 1, 1.5e-5 } }, &diag));
    try testing.expectEqual(.pinched, diag.first().?.code);
    var flat = try hull.hull(talloc.allocator(), tol, &.{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 2.1e-5 }, .{ 0, 1, 2.1e-5 } }, &diag);
    defer flat.deinit();
    try expectValid(&flat);
    try testing.expectEqual(@as(usize, 4), flat.counts().faces);
    try testing.expectApproxEqAbs(@as(f64, 1.4e-5), (try mass.mass(&flat, .{}, &diag)).volume, 1e-15);
    // A cube's corners, a point 1e-7 over its top's middle, another a corner's 1e-7 off, and
    // its edges' middles: within the zone, the top's plane and the corner's point; on its
    // edges, the lines of their neighbours. The cube, its eight corners and six faces
    var pts = std.ArrayList(Vec3).empty;
    defer pts.deinit(talloc.allocator());
    for ([_]f64{ 0, 10 }) |x| for ([_]f64{ 0, 10 }) |y| for ([_]f64{ 0, 10 }) |z| try pts.append(talloc.allocator(), .{ x, y, z });
    try pts.append(talloc.allocator(), .{ 5, 5, 10 + 1e-7 });
    try pts.append(talloc.allocator(), .{ 10 + 1e-7, 10, 10 });
    for ([_]Vec3{ .{ 5, 0, 0 }, .{ 10, 5, 0 }, .{ 0, 0, 5 }, .{ 10, 10, 5 } }) |p| try pts.append(talloc.allocator(), p);
    var cube = try hull.hull(talloc.allocator(), tol, pts.items, &diag);
    defer cube.deinit();
    try expectValid(&cube);
    try testing.expectEqual(@as(usize, 8), cube.counts().vertices);
    try testing.expectEqual(@as(usize, 12), cube.counts().edges);
    try testing.expectEqual(@as(usize, 6), cube.counts().faces);
    try testing.expectApproxEqAbs(@as(f64, 1000), (try mass.mass(&cube, .{}, &diag)).volume, 1e-4);
    // All within the zone of one plane: no solid
    try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 5e-6 } }, &diag));
}

test "outlines: a rounded rectangle, a stadium, a circle as two arcs and a major arc, exact; refusals" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A 4 by 2 rectangle with its corners rounded to a half, counter-clockwise from the
    // bottom edge: area 8 − (4 − π) r²
    const Arc = primitives.OutlineArc;
    const rounded = [_]primitives.OutlineEdge{
        .{ .a = .{ 0.5, 0 }, .b = .{ 3.5, 0 } },
        .{ .a = .{ 3.5, 0 }, .b = .{ 4, 0.5 }, .arc = Arc{ .c = .{ 3.5, 0.5 }, .r = 0.5, .ccw = true } },
        .{ .a = .{ 4, 0.5 }, .b = .{ 4, 1.5 } },
        .{ .a = .{ 4, 1.5 }, .b = .{ 3.5, 2 }, .arc = Arc{ .c = .{ 3.5, 1.5 }, .r = 0.5, .ccw = true } },
        .{ .a = .{ 3.5, 2 }, .b = .{ 0.5, 2 } },
        .{ .a = .{ 0.5, 2 }, .b = .{ 0, 1.5 }, .arc = Arc{ .c = .{ 0.5, 1.5 }, .r = 0.5, .ccw = true } },
        .{ .a = .{ 0, 1.5 }, .b = .{ 0, 0.5 } },
        .{ .a = .{ 0, 0.5 }, .b = .{ 0.5, 0 }, .arc = Arc{ .c = .{ 0.5, 0.5 }, .r = 0.5, .ccw = true } },
    };
    var rect = try primitives.outlines(talloc.allocator(), tol, &.{&rounded}, &diag);
    defer rect.deinit();
    try expectCounts(&rect, 8, 8, 1, 1);
    try expectValid(&rect);
    try testing.expectApproxEqRel(8 - (4 - PI) * 0.25, try areaOf(&rect), 1e-12);
    const box = try bbox.bodyBounds(&rect);
    try expectVec(.{ 0, 0, 0 }, box.min, 1e-12);
    try expectVec(.{ 4, 2, 0 }, box.max, 1e-12);
    // A stadium: a 4 by 2 rectangle with half-discs at its ends, given clockwise (the
    // even-odd rule fills it all the same): area 8 + π
    const stadium = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 0, 2 }, .arc = Arc{ .c = .{ 0, 1 }, .r = 1, .ccw = false } },
        .{ .a = .{ 0, 2 }, .b = .{ 4, 2 } },
        .{ .a = .{ 4, 2 }, .b = .{ 4, 0 }, .arc = Arc{ .c = .{ 4, 1 }, .r = 1, .ccw = false } },
        .{ .a = .{ 4, 0 }, .b = .{ 0, 0 } },
    };
    var slot = try primitives.outlines(talloc.allocator(), tol, &.{&stadium}, &diag);
    defer slot.deinit();
    // The right arc crosses its circle's seam (the point to +x of the centre), so it is
    // two edges meeting there: no edge's range leaves its circle's period (D7)
    try expectCounts(&slot, 5, 5, 1, 1);
    try expectValid(&slot);
    try testing.expectApproxEqRel(8 + PI, try areaOf(&slot), 1e-12);
    // A full circle as two arcs: the circle primitive's area and counts
    const halves = [_]primitives.OutlineEdge{
        .{ .a = .{ 3, 0 }, .b = .{ -3, 0 }, .arc = Arc{ .c = .{ 0, 0 }, .r = 3, .ccw = true } },
        .{ .a = .{ -3, 0 }, .b = .{ 3, 0 }, .arc = Arc{ .c = .{ 0, 0 }, .r = 3, .ccw = true } },
    };
    var disc = try primitives.outlines(talloc.allocator(), tol, &.{&halves}, &diag);
    defer disc.deinit();
    try expectCounts(&disc, 2, 2, 1, 1);
    try expectValid(&disc);
    try testing.expectApproxEqRel(9 * PI, try areaOf(&disc), 1e-12);
    // A chord and the arc about (1, −0.5) of radius √1.25 between its ends: the minor arc
    // (counter-clockwise, above the chord) is the segment, the major arc (clockwise, round
    // below) is the disc less that segment: ½ r² (θ − sin θ), θ the chord's angle
    const r2 = 1.25;
    const theta = 2 * trig.atan2(1.0, 0.5);
    const segment = 0.5 * r2 * (theta - @sin(theta));
    const minor = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } },
        .{ .a = .{ 2, 0 }, .b = .{ 0, 0 }, .arc = Arc{ .c = .{ 1, -0.5 }, .r = @sqrt(r2), .ccw = true } },
    };
    var bite = try primitives.outlines(talloc.allocator(), tol, &.{&minor}, &diag);
    defer bite.deinit();
    try expectValid(&bite);
    try testing.expectApproxEqRel(segment, try areaOf(&bite), 1e-9);
    const major = [_]primitives.OutlineEdge{
        .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } },
        .{ .a = .{ 2, 0 }, .b = .{ 0, 0 }, .arc = Arc{ .c = .{ 1, -0.5 }, .r = @sqrt(r2), .ccw = false } },
    };
    var bitten = try primitives.outlines(talloc.allocator(), tol, &.{&major}, &diag);
    defer bitten.deinit();
    try expectValid(&bitten);
    try testing.expectApproxEqRel(PI * r2 - segment, try areaOf(&bitten), 1e-9);
    // A hole: the stadium inside a big square
    const frame = [_]primitives.OutlineEdge{
        .{ .a = .{ -5, -5 }, .b = .{ 9, -5 } },
        .{ .a = .{ 9, -5 }, .b = .{ 9, 7 } },
        .{ .a = .{ 9, 7 }, .b = .{ -5, 7 } },
        .{ .a = .{ -5, 7 }, .b = .{ -5, -5 } },
    };
    var framed = try primitives.outlines(talloc.allocator(), tol, &.{ &frame, &stadium }, &diag);
    defer framed.deinit();
    try expectCounts(&framed, 9, 9, 1, 2);
    try expectValid(&framed);
    try testing.expectApproxEqRel(14 * 12 - (8 + PI), try areaOf(&framed), 1e-12);
    // Refusals: an edge ending off the next one's start, an arc's end off its circle, a
    // radius that is not positive, outlines of no area
    const unchained = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ 1, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 0, 1 } }, .{ .a = .{ 0, 1 }, .b = .{ 0, 0 } } };
    try testing.expectError(error.InvalidInput, primitives.outlines(talloc.allocator(), tol, &.{&unchained}, &diag));
    const off_circle = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 0, 0 }, .arc = Arc{ .c = .{ 1, 0 }, .r = 0.9, .ccw = true } } };
    try testing.expectError(error.InvalidInput, primitives.outlines(talloc.allocator(), tol, &.{&off_circle}, &diag));
    const no_radius = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 0, 0 }, .arc = Arc{ .c = .{ 1, 0 }, .r = 0, .ccw = true } } };
    try testing.expectError(error.InvalidInput, primitives.outlines(talloc.allocator(), tol, &.{&no_radius}, &diag));
    const flat = [_]primitives.OutlineEdge{ .{ .a = .{ 0, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 0, 0 } } };
    try testing.expectError(error.Degenerate, primitives.outlines(talloc.allocator(), tol, &.{&flat}, &diag));
    try testing.expectError(error.InvalidInput, primitives.outlines(talloc.allocator(), tol, &.{}, &diag));
}

test "polyhedron: two tetrahedra meeting at a vertex, a face of each on one plane facing opposite ways" {
    // The plane record is shared by coplanar triangles; the one facing against its
    // normal took its sense from it and its loop ran backwards (the checker's
    // loop_winding), found when the shell grades were tested
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const pts = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ -1, 0, 0 }, .{ 0, -1, 0 }, .{ 0, 0, -1 } };
    const tris = [_][3]u32{
        .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 0, 3, 2 }, .{ 1, 2, 3 },
        .{ 0, 4, 5 }, .{ 0, 6, 4 }, .{ 0, 5, 6 }, .{ 4, 6, 5 },
    };
    var pair = try primitives.polyhedron(talloc.allocator(), tol, &pts, &tris, &diag);
    defer pair.deinit();
    var report = try check.run(talloc.allocator(), &pair, .geometric);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try testing.expectApproxEqAbs(@as(f64, 2.0 / 6.0), (try mass.mass(&pair, .{}, &diag)).volume, 1e-12);
}

/// The low tetrahedron's corners with its apex `rise` zones up, turned `quarter` quarter
/// turns about z and mirrored in x when `mirrored`.
fn lowPoints(rise: f64, quarter: usize, mirrored: bool) [4]Vec3 {
    var out: [4]Vec3 = undefined;
    for (LOW_BASE ++ [_]Vec3{.{ LOW_APEX[0], LOW_APEX[1], rise * tol.zone }}, 0..) |p, i| {
        var q = p;
        for (0..quarter) |_| {
            const turned: Vec3 = .{ -q[1], q[0], q[2] };
            q = turned;
        }
        out[i] = if (mirrored) .{ -q[0], q[1], q[2] } else q;
    }
    return out;
}

/// The low tetrahedron's triangles, wound the other way when mirrored.
fn lowTriangles(mirrored: bool) [LOW_TRIANGLES.len][3]u32 {
    var out = LOW_TRIANGLES;
    if (mirrored) for (&out) |*t| std.mem.swap(u32, &t[1], &t[2]);
    return out;
}

test "polyhedron and hull: a tetrahedron lower than the intersection tolerance is refused below the feature size, higher made" {
    // Its sides lie in its base's plane within the tolerance: faces on each other, which a
    // boolean refuses of its result and of its operands (find bd's tetrahedron, made by the
    // constructors directly)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| {
        const triangles = lowTriangles(mirrored);
        for (LOW_THIN) |rise| {
            errdefer std.debug.print("rise {d} zones, quarter turns {d}, mirrored {}\n", .{ rise, quarter, mirrored });
            const points = lowPoints(rise, quarter, mirrored);
            try testing.expectError(error.Degenerate, primitives.polyhedron(talloc.allocator(), tol, &points, &triangles, &diag));
            try testing.expectEqual(.below_feature_size, diag.first().?.code);
            diag.deinit();
            diag = Diagnostics.init(talloc.allocator());
            try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), tol, &points, &diag));
            try testing.expectEqual(.below_feature_size, diag.first().?.code);
            diag.deinit();
            diag = Diagnostics.init(talloc.allocator());
        }
        for (LOW_APART) |rise| {
            errdefer std.debug.print("rise {d} zones, quarter turns {d}, mirrored {}: {any}\n", .{ rise, quarter, mirrored, diag.first() });
            const points = lowPoints(rise, quarter, mirrored);
            var p = try primitives.polyhedron(talloc.allocator(), tol, &points, &triangles, &diag);
            defer p.deinit();
            try expectValid(&p);
            var h = try hull.hull(talloc.allocator(), tol, &points, &diag);
            defer h.deinit();
            try expectValid(&h);
        }
    };
}

test "hull: two cubes nudged apart by less than the intersection tolerance give a hull or a refusal of the input's size, never an invalid body" {
    // The hull welds its points at the zone (the interner's one decision of sameness): two
    // corners 1.73 zones apart are two points, and the hull's edge between them is shorter
    // than the checker allows; a body the input's sizes made, refused as such
    // (`Degenerate`), where it read as the kernel's fault (`NotValid`)
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (WELD_NUDGES) |d| {
        var pts: [16]Vec3 = undefined;
        var n: usize = 0;
        for ([_]f64{ 0, 1 }) |x| for ([_]f64{ 0, 1 }) |y| for ([_]f64{ 0, 1 }) |z| {
            pts[n] = .{ x, y, z };
            pts[n + 8] = .{ x + d, y + d, z + d };
            n += 1;
        };
        errdefer std.debug.print("nudge {e}: {any}\n", .{ d, diag.first() });
        if (hull.hull(talloc.allocator(), tol, &pts, &diag)) |h| {
            var made = h;
            defer made.deinit();
            try expectValid(&made);
        } else |e| try testing.expectEqual(error.Degenerate, e);
        diag.deinit();
        diag = Diagnostics.init(talloc.allocator());
    }
}

/// The lune inside the circle of radius `radii[0]` and outside the circle of `radii[1]`,
/// both through the origin, the first's centre on +y, the second's tangent there tilted
/// `degrees` toward it; every point turned `turn` quarter turns about the origin, mirrored
/// in x first or not (exact for the turns).
fn tiltedLune(radii: [2]f64, degrees: f64, turn: usize, mirrored: bool, diag: *Diagnostics) !Body {
    const at = struct {
        fn place(p: Vec2, quarters: usize, mirror: bool) Vec2 {
            var q: Vec2 = if (mirror) .{ -p[0], p[1] } else p;
            for (0..quarters) |_| {
                const turned: Vec2 = .{ -q[1], q[0] };
                q = turned;
            }
            return q;
        }
    };
    const angle = -degrees * PI / 180;
    const a_centre: Vec2 = .{ 0, radii[0] };
    const b_centre = vec.scale2(.{ -@sin(angle), @cos(angle) }, radii[1]);
    // The circles' second meeting: the origin reflected in the line of the centres
    const along = vec.sub2(b_centre, a_centre);
    const t = -vec.dot2(a_centre, along) / vec.dot2(along, along);
    const far = vec.scale2(vec.add2(a_centre, vec.scale2(along, t)), 2);
    const v = at.place(.{ 0, 0 }, turn, mirrored);
    const p = at.place(far, turn, mirrored);
    const lune = [_]primitives.OutlineEdge{
        .{ .a = v, .b = p, .arc = .{ .c = at.place(a_centre, turn, mirrored), .r = radii[0], .ccw = !mirrored } },
        .{ .a = p, .b = v, .arc = .{ .c = at.place(b_centre, turn, mirrored), .r = radii[1], .ccw = mirrored } },
    };
    return primitives.outlines(talloc.allocator(), tol, &.{&lune}, diag);
}

/// The lune's outcome: made, or the code of the finding it was refused with.
fn luneOutcome(radii: [2]f64, degrees: f64, turn: usize, mirrored: bool) !?diagnostics_mod.Code {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = tiltedLune(radii, degrees, turn, mirrored, &diag) catch |err| switch (err) {
        error.Degenerate, error.NotValid => return diag.findings.items[diag.findings.items.len - 1].code,
        else => return err,
    };
    sheet.deinit();
    return null;
}

test "primitives: a lune of two circles 0.2° apart at their vertex, just wider than a sliver, is made in every quarter turn, mirrored or not (find cs)" {
    // Batch E's probe (2026-11-22, cs): the sliver rule measured the face by the polygon
    // of samples along its edges, so by how many edges its arc was cut into; the arc of
    // radius 2 cut at its circle's seam in two of the eight placements measured 1.03 of the
    // least area and was made, whole in the other six, 0.95, refused `sliver_face`.
    // Measured exactly (`check.loopMeasure`) it is 1.015, made in all
    for (0..4) |turn| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("quarter turns {d}, mirrored {}\n", .{ turn, mirrored });
        try testing.expectEqual(@as(?diagnostics_mod.Code, null), try luneOutcome(LUNE_FIND_RADII, LUNE_FIND_TILT, turn, mirrored));
    };
}

test "primitives: lunes of two circles a fraction of a degree apart at their vertex, either side of a sliver, are made or refused alike in every quarter turn, mirrored or not" {
    for (LUNE_RADII) |radii| for (LUNE_TILTS) |degrees| {
        const first = try luneOutcome(radii, degrees, 0, false);
        for (0..4) |turn| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("radii {any}, {d}°, quarter turns {d}, mirrored {}: in place {any}\n", .{ radii, degrees, turn, mirrored, first });
            try testing.expectEqual(first, try luneOutcome(radii, degrees, turn, mirrored));
        };
    };
}

/// A circle about `c` as an outline's two half turns from its east point, the way round
/// `ccw` says.
fn circleOutline(c: Vec2, r: f64, ccw: bool) [2]primitives.OutlineEdge {
    const east: Vec2 = .{ c[0] + r, c[1] };
    const west: Vec2 = .{ c[0] - r, c[1] };
    return .{ .{ .a = east, .b = west, .arc = .{ .c = c, .r = r, .ccw = ccw } }, .{ .a = west, .b = east, .arc = .{ .c = c, .r = r, .ccw = ccw } } };
}

/// The disc with its hole on the ray at `degrees`, `at` from the centre, the hole's
/// outline mirrored in the x axis when `mirrored`: made, or the code it was refused with.
fn rimHoleOutcome(at: f64, degrees: f64, mirrored: bool) !?diagnostics_mod.Code {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const angle = degrees * PI / 180.0;
    const centre: Vec2 = .{ at * @cos(angle), if (mirrored) -at * @sin(angle) else at * @sin(angle) };
    const disc = circleOutline(.{ 0, 0 }, RIM_DISC, true);
    const hole = circleOutline(centre, RIM_HOLE, false);
    var sheet = primitives.outlines(talloc.allocator(), tol, &.{ &disc, &hole }, &diag) catch |err| switch (err) {
        error.Degenerate, error.NotValid => return diag.findings.items[diag.findings.items.len - 1].code,
        else => return err,
    };
    defer sheet.deinit();
    // A hole: the disc less it; a second disc beside the first: both
    const expected = PI * (RIM_DISC * RIM_DISC + (if (at < RIM_DISC) -RIM_HOLE * RIM_HOLE else RIM_HOLE * RIM_HOLE));
    try testing.expectApproxEqAbs(expected, (try mass.mass(&sheet, .{}, &diag)).area, 1e-9);
    try testing.expectEqual(@as(usize, if (at < RIM_DISC) 1 else 2), sheet.counts().faces);
    return null;
}

test "primitives: a disc with a round hole near its rim is made wherever round the rim the hole is" {
    // The audit of 2026-11-22: the checker's hole rule asked the hole's first point of the
    // outer loop's polygon of four samples a coedge, a half circle's an octagon's half,
    // and a hole 0.3 inside the rim between two samples was outside it (`hole_outside_outer`)
    for (0..RIM_HOLE_RAYS) |k| for ([_]bool{ false, true }) |mirrored| {
        const degrees = RIM_HOLE_FIRST + RIM_HOLE_STEP * @as(f64, @floatFromInt(k));
        errdefer std.debug.print("the hole at {d}°, mirrored {}\n", .{ degrees, mirrored });
        try testing.expectEqual(@as(?diagnostics_mod.Code, null), try rimHoleOutcome(RIM_HOLE_AT, degrees, mirrored));
        // Past the rim it is no hole: a second disc
        try testing.expectEqual(@as(?diagnostics_mod.Code, null), try rimHoleOutcome(RIM_HOLE_OUT, degrees, mirrored));
    };
}

/// A C ring about the origin: the outer arc of `C_OUTER` sweeping `sweep` degrees about
/// −x in one edge, the inner arc of `share` of it back, two radial lines between; and
/// `cuts − 1` small triangles inside the C, each a corner on the inner arc, which leave it
/// in `cuts` edges (consecutive pieces of one circle are one edge but at a vertex another
/// region touches). Turned and mirrored. Made, or the code it was refused with.
fn cRingOutcome(sweep: f64, share: f64, cuts: usize, turn: usize, mirrored: bool) !?diagnostics_mod.Code {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const at = struct {
        fn polar(r: f64, degrees: f64) Vec2 {
            const a = degrees * PI / 180.0;
            return .{ r * @cos(a), r * @sin(a) };
        }
        fn place(p: Vec2, quarter: usize, mirror: bool) Vec2 {
            var q = p;
            for (0..quarter) |_| {
                // Not in place: the second coordinate reads the first
                const turned: Vec2 = .{ -q[1], q[0] };
                q = turned;
            }
            return if (mirror) .{ -q[0], q[1] } else q;
        }
        fn on(r: f64, degrees: f64, quarter: usize, mirror: bool) Vec2 {
            return place(polar(r, degrees), quarter, mirror);
        }
    };
    const inner = C_OUTER * share;
    const from = 180.0 - sweep / 2.0;
    const to = 180.0 + sweep / 2.0;
    const centre: Vec2 = .{ 0, 0 };
    const ring = [_]primitives.OutlineEdge{
        .{ .a = at.on(C_OUTER, from, turn, mirrored), .b = at.on(C_OUTER, to, turn, mirrored), .arc = .{ .c = centre, .r = C_OUTER, .ccw = !mirrored } },
        .{ .a = at.on(C_OUTER, to, turn, mirrored), .b = at.on(inner, to, turn, mirrored) },
        .{ .a = at.on(inner, to, turn, mirrored), .b = at.on(inner, from, turn, mirrored), .arc = .{ .c = centre, .r = inner, .ccw = mirrored } },
        .{ .a = at.on(inner, from, turn, mirrored), .b = at.on(C_OUTER, from, turn, mirrored) },
    };
    var teeth: [MAX_C_TEETH][3]primitives.OutlineEdge = undefined;
    var contours: [MAX_C_TEETH + 1][]const primitives.OutlineEdge = undefined;
    contours[0] = &ring;
    for (1..cuts) |k| {
        const degrees = from + sweep * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(cuts));
        const apex = at.polar(inner, degrees);
        const back = at.polar(inner - C_TOOTH[0], degrees);
        const across = vec.scale2(vec.perp2(vec.normalized2(apex).?), C_TOOTH[1]);
        const corners = [3]Vec2{ at.place(apex, turn, mirrored), at.place(vec.add2(back, across), turn, mirrored), at.place(vec.sub2(back, across), turn, mirrored) };
        for (0..3) |c| teeth[k - 1][c] = .{ .a = corners[c], .b = corners[(c + 1) % 3] };
        contours[k] = &teeth[k - 1];
    }
    var sheet = primitives.outlines(talloc.allocator(), tol, contours[0..cuts], &diag) catch |err| switch (err) {
        error.Degenerate, error.NotValid => return diag.findings.items[diag.findings.items.len - 1].code,
        else => return err,
    };
    defer sheet.deinit();
    // The inner arc in as many edges as asked, with the outer (each in one more where
    // the placement puts its circle's seam on it)
    var arcs: usize = 0;
    for (sheet.edges.items) |e| {
        if (e.curve.kind == .circle) arcs += 1;
    }
    try testing.expect(arcs >= cuts + 1);
    const expected = sweep * PI / 360.0 * (C_OUTER * C_OUTER - inner * inner) + @as(f64, @floatFromInt(cuts - 1)) * C_TOOTH[0] * C_TOOTH[1];
    try testing.expectApproxEqAbs(expected, (try mass.mass(&sheet, .{}, &diag)).area, 1e-9);
    return null;
}

test "primitives: a C ring is made however many edges its inner arc is in, in every quarter turn, mirrored or not" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-11-22: the checker took a loop's winding from the polygon of four
    // samples a coedge; an arc of 270° in one edge lost far more area to its chords than
    // the inner arc in two, and a ring 0.7 wide read as wound backwards (`loop_winding`)
    for (C_SWEEPS) |sweep| for (C_SHARES) |share| for (C_CUTS) |cuts| for (0..4) |turn| for ([_]bool{ false, true }) |mirrored| {
        errdefer std.debug.print("sweep {d}°, inner {d} of the outer, in {d} edges, quarter turns {d}, mirrored {}\n", .{ sweep, share, cuts, turn, mirrored });
        try testing.expectEqual(@as(?diagnostics_mod.Code, null), try cRingOutcome(sweep, share, cuts, turn, mirrored));
    };
}

/// What a hull of points made: its counts, or the refusal's code.
const HullOutcome = struct { made: bool, v: usize = 0, e: usize = 0, f: usize = 0, code: diagnostics_mod.Code = .empty_input };

fn hullOutcome(points: []const Vec3) !HullOutcome {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    if (hull.hull(talloc.allocator(), tol, points, &diag)) |made| {
        var h = made;
        defer h.deinit();
        try expectValid(&h);
        const c = h.counts();
        return .{ .made = true, .v = c.vertices, .e = c.edges, .f = c.faces };
    } else |e| {
        if (e == error.OutOfMemory) return e;
        return .{ .made = false, .code = diag.first().?.code };
    }
}

test "hull: a box and a point a little over its top, the same hull in place and moved whole" {
    talloc.begin();
    defer talloc.end();
    const lifts = [_]f64{ 1e-13, 1e-10, 1e-8, 1e-7, 1e-6, 5e-6 };
    const places = [_][2]f64{ .{ 5, 5 }, .{ 5, 10 - 2e-5 }, .{ 10 - 2e-5, 10 - 2e-5 }, .{ 10 + 1e-3, 10 } };
    const moves = [_]Vec3{ .{ 0, 0, 0 }, .{ 3e5, 0, 0 }, .{ 0, 3e5, 0 }, .{ 0, 0, 3e5 }, .{ 3e5, 3e5, 3e5 }, .{ 1e6, -2e6, 3e6 } };
    for (lifts) |lift| for (places) |place| {
        var base: ?HullOutcome = null;
        for (moves) |move| for ([_]bool{ false, true }) |mirrored| for ([_]bool{ false, true }) |reversed| {
            var pts: [9]Vec3 = undefined;
            var n: usize = 0;
            for ([_]f64{ 0, 10 }) |x| for ([_]f64{ 0, 10 }) |y| for ([_]f64{ 0, 10 }) |z| {
                pts[n] = .{ x, y, z };
                n += 1;
            };
            pts[8] = .{ place[0], place[1], 10 + lift };
            for (&pts) |*p| {
                if (mirrored) p[0] = -p[0];
                p.* = vec.add(p.*, move);
            }
            if (reversed) std.mem.reverse(Vec3, &pts);
            const got = try hullOutcome(&pts);
            errdefer std.debug.print("lift {e} at {any}, moved {any}, mirrored {}, reversed {}: {any} against {any}\n", .{ lift, place, move, mirrored, reversed, got, base });
            if (base) |b| try testing.expectEqualDeep(b, got) else base = got;
        };
    };
}

test "primitives: a cylinder, a frustum or a cone thinner than the intersection tolerance is refused as its profile turned is, at the tolerance to rounding as well, and past it made (my's review: made, and its own check called it pinched)" {
    const sweep = @import("sweep.zig");
    const overlap = @import("../query/overlap.zig");
    const Code = @import("../diagnostics.zig").Code;
    const a = testing.allocator;
    for ([_]f64{ 1, 0.5, 0 }) |top| for ([_]bool{ false, true }) |upside| for ([_]bool{ false, true }) |center| for ([_]f64{ 1e-3, 1, 100 }) |r| for ([_]f64{ 1.05, 1.5, 1.9, 2, 2.1, 5 }) |zones| {
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("top {d}, upside down {}, centred {}, radius {d}, {d} zones: {f}\n", .{ top, upside, center, r, zones, diag });
        const h = zones * tol.zone;
        const r1 = if (upside) top * r else r;
        const r2 = if (upside) r else top * r;
        const made = primitives.cone(a, tol, r1, r2, h, center, &diag);
        if (zones > 2) {
            var solid = try made;
            defer solid.deinit();
            try overlap.check(a, &solid, .{}, &diag);
            continue;
        }
        try testing.expectError(error.Degenerate, made);
        const code = diag.first().?.code;
        if (zones == 2) try testing.expectEqual(Code.at_tolerance, code);
        diag.clear();
        const corners = [_]Vec2{ .{ 0, 0 }, .{ r1, 0 }, .{ r2, h }, .{ 0, h } };
        const profile: []const Vec2 = if (r1 == 0) &.{ corners[0], corners[2], corners[3] } else if (r2 == 0) &.{ corners[0], corners[1], corners[3] } else &corners;
        var drawn = try primitives.polygonsEvenOdd(a, Tolerance.fromZone(tol.zone / 100), &.{profile}, &diag);
        defer drawn.deinit();
        try testing.expectError(error.Degenerate, sweep.revolve(a, &drawn, vec.ZERO3, vec.Y3, 2 * std.math.pi, .{ .tolerance = tol }, &diag));
        try testing.expectEqual(diag.first().?.code, code);
    };
}

test "primitives: the made-solid rules are run on a cylinder and a cone wherever they can find anything, and on none of an ordinary size" {
    const overlap = @import("../query/overlap.zig");
    const a = testing.allocator;
    var skipped: usize = 0;
    // Heights about the reach of the rules, four zones, by D27's bands, then plain ones
    const BANDS = [_]f64{ -3, -1, 0, 0.9, 1.5, 1.99, 2.01, 3, 3.9, 4.1, 6 };
    for ([_]f64{ 1e-7, 1e-5, 1e-3 }) |zone| for ([_]f64{ 1e4, 1e6, 1e8 }) |size| for ([_][2]f64{ .{ 1, 1 }, .{ 1, 0.5 }, .{ 0, 1 }, .{ 1, 0 }, .{ 1, 1.1e-3 }, .{ 1.1e-3, 1 } }) |radii| for ([_]bool{ false, true }) |center| for (0..BANDS.len + 3) |k| for ([_]f64{ 0, 0.5 }) |gap| {
        const fine = Tolerance.fromZone(zone);
        const r1 = radii[0] * size * zone;
        const r2 = radii[1] * size * zone;
        const band = 64 * std.math.floatEps(f64) * @max(r1, r2);
        const height = if (k < BANDS.len) 4 * zone + BANDS[k] * band else ([_]f64{ 5, 100, 1e4 })[k - BANDS.len] * zone;
        var diag = Diagnostics.init(a);
        defer diag.deinit();
        errdefer std.debug.print("zone {e}, radii {e} and {e}, height {e}, centred {}, gap {d}: {f}\n", .{ zone, r1, r2, height, center, gap, diag });
        var solid = try primitives.cone(a, fine, r1, r2, height, center, &diag);
        defer solid.deinit();
        for (solid.vertices.items) |*v| v.gap = @max(v.gap, gap * zone);
        if (overlap.mayRefuseMade(&solid, height, .{})) {
            try testing.expect(height < 6 * zone);
            continue;
        }
        skipped += 1;
        // What was not run finds nothing: no pair, no pinch, no solids touching
        try testing.expectEqual(null, try overlap.refuseMade(a, &solid, "", .{}, &diag));
        try testing.expectEqual(0, diag.findings.items.len);
    };
    try testing.expect(skipped > 500);
}

test "primitives: a cylinder, a frustum or a cone thinner than the zone, its two ends one record, is refused for its winding or its pinch, no pcurve of it said to be off its edge" {
    const Code = @import("../diagnostics.zig").Code;
    for ([_]f64{ 0.5, 0.95 }) |zones| for ([_]f64{ 1, 0.05, 0 }) |top| for ([_]bool{ false, true }) |center| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones, top {d}, centred {}: {f}\n", .{ zones, top, center, diag });
        const r = 1e3 * tol.zone;
        if (primitives.cone(testing.allocator, tol, r, top * r, zones * tol.zone, center, &diag)) |made| {
            var solid = made;
            solid.deinit();
            return error.TestExpectedError;
        } else |_| {}
        try testing.expectEqual(if (top == 0) Code.pinched else Code.loop_winding, diag.first().?.code);
    };
}

test "primitives: a frustum thinner than the zone, its two caps on one plane, is refused for its sliver of a cap alone, no edge of it off its face past what the cone said" {
    // Zones: the lower end's radius, the upper one's, the height. The top cap's
    // distance unsaid was a second finding, and the refusal `NotValid`, a fault of the kernel's
    for ([_][3]f64{ .{ 3, 0.9, 0.05 }, .{ 3, 0.9, 0.45 }, .{ 1, 0.9, 0.999 } }) |zones| for ([_]bool{ false, true }) |center| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{any} zones, centred {}: {f}\n", .{ zones, center, diag });
        try testing.expectError(error.Degenerate, primitives.cone(testing.allocator, tol, zones[0] * tol.zone, zones[1] * tol.zone, zones[2] * tol.zone, center, &diag));
        try testing.expectEqual(@import("../diagnostics.zig").Code.sliver_face, diag.first().?.code);
    };
}

test "primitives: a cylinder or a cone one end of which is too small a circle is refused edge_too_short either way up, whatever the other end and the height (the second review of find nc: pcurve_off_edge from an apex to a top of 0.3 zones)" {
    const Code = @import("../diagnostics.zig").Code;
    // The halves of a circle of 2 / pi zones are the shortest edge long: at half a zone their
    // ends are the zone apart to rounding, below it one point
    for ([_]f64{ 0.1, 0.26, 0.3, 0.4, 0.49, 0.5, 0.51, 0.63 }) |zones| for ([_]f64{ 0, 0.5, 0.7, 1, 2, 1e5 }) |other| for ([_]f64{ 0.5, 5, 50, 1e5 }) |high| for ([_]bool{ false, true }) |upside| for ([_]bool{ false, true }) |center| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{d} zones and {d}, {d} high, upside down {}, centred {}: {f}\n", .{ zones, other, high, upside, center, diag });
        const small = zones * tol.zone;
        const large = if (other == 1) small else other * tol.zone;
        try testing.expectError(error.Degenerate, primitives.cone(testing.allocator, tol, if (upside) large else small, if (upside) small else large, high * tol.zone, center, &diag));
        try testing.expectEqual(1, diag.findings.items.len);
        try testing.expectEqual(Code.edge_too_short, diag.first().?.code);
    };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // As long as the shortest edge to rounding, the checker's own verdicts: the end's cap is
    // clearly a sliver, which it reports before the edge's band
    const least = check.shortest(tol) / std.math.pi;
    for ([_][2]f64{ .{ least, 0 }, .{ 0, least }, .{ least, 1 }, .{ 1, least }, .{ least, least } }) |r| {
        diag.clear();
        try testing.expectError(error.Degenerate, primitives.cone(testing.allocator, tol, r[0], r[1], 1, false, &diag));
        try testing.expectEqual(Code.sliver_face, diag.first().?.code);
    }
    // Past the scale guard, the guard's refusal, as for any size of the other end
    for ([_][2]f64{ .{ 1e8, 0.3 * tol.zone }, .{ 0.3 * tol.zone, 1e8 } }) |r| {
        diag.clear();
        try testing.expectError(error.InvalidInput, primitives.cone(testing.allocator, tol, r[0], r[1], 1, false, &diag));
        try testing.expectEqual(Code.too_large_for_tolerance, diag.first().?.code);
    }
}

test "primitives: a cone however wide and low has its pcurves on its edges, past the made-solid rules' reach too (find of: by the half angle's cosine they were lifted off, and its gaps carried it)" {
    for ([_]f64{ 4.5e-5, 5e-5, 6e-5 }) |height| for ([_]bool{ false, true }) |upside| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{e} high, upside down {}: {f}\n", .{ height, upside, diag });
        var solid = try primitives.cone(testing.allocator, tol, if (upside) 0 else 2000, if (upside) 2000 else 0, height, false, &diag);
        defer solid.deinit();
        try testing.expect(!@import("../query/overlap.zig").mayRefuseMade(&solid, height, .{}));
        var gap: f64 = 0;
        for (solid.edges.items) |e| gap = @max(gap, e.gap);
        try testing.expect(gap <= canonical.largestBand(tol));
    };
}

/// The needle and the edge `apart` over it, moved by `m`.
fn needlePoints(long: f64, apart: f64, m: *const mat.Affine) [12]Vec3 {
    var pts = [12]Vec3{
        .{ long, 0, 0 },     .{ -1, 0.5, 0 },    .{ -1, -0.5, 0 },             .{ long, 0, -1 },            .{ -1, 0.5, -1 },           .{ -1, -0.5, -1 },
        .{ -0.3, 0, apart }, .{ 0.2, 0, apart }, .{ -0.3, -0.2, apart + 0.6 }, .{ 0.2, -0.2, apart + 0.6 }, .{ 0.2, 0.2, apart + 0.6 }, .{ -0.3, 0.2, apart + 0.6 },
    };
    for (&pts) |*p| p.* = m.point(p.*);
    return pts;
}

test "polyhedron: a tetrahedron under two zones high, wound outward, is told too thin and not inside out, whichever planes its triangles take, turned, mirrored and far (find on)" {
    // Its four faces on one plane or two within the zone of their corners enclosed a part of
    // -0.05 of the zone all over them: "its loops wound inward", for one in a hundred
    for (THIN_TETRA_SIDES) |side| for (THIN_TETRA_HEIGHTS) |zones| for (THIN_TETRA_CORNERS) |corner| for (THIN_TETRA_CORNERS) |apex| for (test_moves.AFFINES) |m| {
        errdefer std.debug.print("side {d}, {d} zones high, corner {any}, apex {any}\n", .{ side, zones, corner, apex });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.Degenerate, tetrahedron(side, zones, corner, apex, m, false, &diag));
        try testing.expect(diag.first().?.code != .shell_inside_out);
    };
    // One wound inward is told so from where it could be a solid the other way round
    for (THIN_TETRA_SIDES) |side| for ([_]f64{ 2.1, 10 }) |zones| for (test_moves.AFFINES) |m| {
        errdefer std.debug.print("side {d}, {d} zones high, wound inward\n", .{ side, zones });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        try testing.expectError(error.NotValid, tetrahedron(side, zones, .{ 0.3, 0.8 }, .{ 0.4, 0.3 }, m, true, &diag));
        try testing.expectEqual(.shell_inside_out, diag.first().?.code);
    };
}

/// The polyhedron of a tetrahedron `zones` high on the triangle of the origin, `side` along x and
/// `corner`, its apex over `apex` (both in sides), moved by `m`; wound inward where `inward`.
fn tetrahedron(side: f64, zones: f64, corner: Vec2, apex: Vec2, m: mat.Affine, inward: bool, diag: *Diagnostics) !Body {
    var p = [4]Vec3{ vec.ZERO3, .{ side, 0, 0 }, .{ side * corner[0], side * corner[1], 0 }, .{ side * apex[0], side * apex[1], zones * tol.zone } };
    const mirrored = vec.dot(vec.cross(m.vector(vec.X3), m.vector(vec.Y3)), m.vector(vec.Z3)) < 0;
    for (&p) |*q| q.* = m.point(q.*);
    var t = LOW_TRIANGLES;
    if (mirrored != inward) for (&t) |*tri| std.mem.swap(u32, &tri[1], &tri[2]);
    return primitives.polyhedron(talloc.allocator(), tol, &p, &t, diag);
}

test "a polyhedron with an edge by a needle's short end is made or refused by how far apart they are, not by the corner the needle is listed from, turned (find E2)" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(0xe2);
    const random = prng.random();
    for (NEEDLE_LONG) |long| for (0..NEEDLE_TURNS) |turn| {
        const axis = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const m = if (turn == 0) mat.Affine.identity else mat.Affine.rotate(axis, 6 * random.float(f64));
        for (NEEDLE_APART, [_]?diagnostics_mod.Code{ .below_feature_size, .at_tolerance, null }) |apart, want| {
            const pts = needlePoints(long, apart * tol.zone, &m);
            var origin: ?Vec3 = null;
            for (NEEDLE_TOPS) |top| {
                errdefer std.debug.print("{e} long, {d} zones apart, turn {d}, from {any}\n", .{ long, apart, turn, top });
                var diag = Diagnostics.init(talloc.allocator());
                defer diag.deinit();
                if (primitives.polyhedron(talloc.allocator(), tol, &pts, &([1][3]u32{top} ++ NEEDLE_REST), &diag)) |made| {
                    var b = made;
                    defer b.deinit();
                    try testing.expectEqual(want, null);
                    // Its plane holds its own corners to their rounding
                    const plane = b.geometry.planes.items[b.faces.items[0].surface.index];
                    for (pts[0..3]) |p| try testing.expect(@abs(plane.height(p)) <= canonical.roundingAt(long));
                    // The one origin, the point its heights are read from, so its band is one too
                    if (origin) |o| try testing.expectEqual(o, plane.frame.origin);
                    origin = plane.frame.origin;
                } else |_| try testing.expectEqual(want, diag.first().?.code);
            }
        }
    };
}

test "band: a point's height on a face's plane is at the tolerance to the rounding of the plane where the point is, far from the frame's origin along it (find E2)" {
    // The normal rounded, the height 1e6 along the plane is off by as much over 1e6
    var prng = std.Random.DefaultPrng.init(0xe2b);
    const random = prng.random();
    for (0..200) |_| {
        const z = vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?;
        const x = vec.perpendicular(z);
        const at = 1e6 * (1 + random.float(f64));
        // The point by the world's origin, the frame's a long way off along the plane
        const frame = geometry.Frame.init(vec.scale(x, -at), x, z);
        // Square to `x` as given, not to the frame's rounding
        const square = vec.normalized(vec.cross(x, vec.cross(z, x))).?;
        const p = vec.scale(square, tol.xsect);
        try testing.expect(planar_faces.planeVerdict(frame, p, 0, tol) == .at_tolerance);
        try testing.expect(planar_faces.planeVerdict(frame, vec.scale(square, 1.01 * tol.xsect), 0, tol) == .apart);
        try testing.expect(planar_faces.planeVerdict(frame, vec.scale(square, 0.99 * tol.xsect), 0, tol) == .same);
    }
}

/// A box's corners and its triangles, for the tests that raise a corner of its top by a part of
/// the zone.
const NEAR_FLAT_BOX = [_]Vec3{ .{ 0, 0, 0 }, .{ 3, 0, 0 }, .{ 3, 2, 0 }, .{ 0, 2, 0 }, .{ 0, 0, 1 }, .{ 3, 0, 1 }, .{ 3, 2, 1 }, .{ 0, 2, 1 } };
const NEAR_FLAT_FACES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 4, 5, 6 }, .{ 4, 6, 7 }, .{ 0, 1, 5 }, .{ 0, 5, 4 }, .{ 1, 2, 6 }, .{ 1, 6, 5 }, .{ 2, 3, 7 }, .{ 2, 7, 6 }, .{ 3, 0, 4 }, .{ 3, 4, 7 } };

/// The hull or the polyhedron of `NEAR_FLAT_BOX` moved by `move`, its `corner` raised by `lift`.
fn nearFlat(hulled: bool, corner: usize, lift: f64, move: *const mat.Affine, diag: *Diagnostics) !Body {
    var points = NEAR_FLAT_BOX;
    points[corner][2] += lift;
    for (&points) |*p| p.* = move.point(p.*);
    var faces = NEAR_FLAT_FACES;
    if (move.determinant() < 0) for (&faces) |*f| std.mem.swap(u32, &f[1], &f[2]);
    return if (hulled) hull.hull(testing.allocator, tol, &points, diag) else primitives.polyhedron(testing.allocator, tol, &points, &faces, diag);
}

test "polyhedron and hull: a corner part of the zone off the plane its triangles share is recorded on that plane's edges, on no other, and the record goes with the body moved, scaled and stretched" {
    const transform = @import("transform.zig");
    const Affine = mat.Affine;
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]bool{ false, true }) |hulled| for ([_]usize{ 4, 5, 6, 7 }) |corner| for (test_moves.MOVES, 0..) |move, m| for ([_]f64{ -0.6, 0.6 }) |zones| {
        errdefer std.debug.print("a hull {}, corner {d} raised {d} zones, {s}: {f}\n", .{ hulled, corner, zones, move.name, diag });
        var body = try nearFlat(hulled, corner, zones * tol.zone, &move.affine, &diag);
        defer body.deinit();
        // The top's plane alone is off its corners: the polyhedron's five top edges at the
        // most, the hull's four
        const recorded = try test_helpers.expectRecords(&body);
        try testing.expect(recorded > 0 and recorded <= if (hulled) @as(usize, 4) else 5);
        for ([_]Affine{ Affine.scaleBy(.{ 1, 1, 3 }), Affine.scaleBy(.{ 3, 1, 1 }), Affine.scaleBy(.{ 20, 20, 20 }), Affine.scaleBy(.{ 0.1, 0.1, 0.1 }) }, 0..) |map, k| {
            // Stretched across a leaning plane its edges come past the tolerance
            if (m != 0 and k < 2) continue;
            var out = try transform.transform(testing.allocator, &body, &map, .{}, &diag);
            defer out.deinit();
            try testing.expectEqual(recorded, try test_helpers.expectRecords(&out));
        }
    };
}

test "transform: a corner off its faces' plane within half of what the checker lets pass has no record and past it has one, and either is made wherever it is moved, moved again, and stretched (a corner just under the whole of it had no record, and moved was refused edge_off_surface)" {
    const transform = @import("transform.zig");
    const band = check.offUnrecorded(tol);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // Shares of what the checker lets pass, up to all but a rounding of it. The top's plane is
    // through the raised corner itself in the hull, and by its triangles' choice in the other
    for ([_]bool{ false, true }) |hulled| for ([_]f64{ 0.3, 0.9, 1 - 1e-4, 1 - 1e-6 }) |share| {
        errdefer std.debug.print("a hull {}, {d} of the rounding: {f}\n", .{ hulled, share, diag });
        var body = try nearFlat(hulled, 7, offLift(hulled, share * band, &diag), &mat.Affine.identity, &diag);
        defer body.deinit();
        try testing.expectEqual(share > 0.5, try test_helpers.expectRecords(&body) > 0);
        // As a file with no record of it says, or a maker that said it lay on its faces
        for ([_]bool{ true, false }) |said| {
            var from = try body.clone(testing.allocator);
            defer from.deinit();
            if (!said) for (from.edges.items) |*e| {
                e.off_face = 0;
            };
            var out = try transform.transform(testing.allocator, &from, &mat.Affine.scaleBy(.{ 1, 1, 50 }), .{}, &diag);
            defer out.deinit();
            try testing.expect(try test_helpers.expectRecords(&out) > 0);
            for (0..REPEATED_MOVES) |k| {
                const angle = 0.7 * @as(f64, @floatFromInt(k + 1));
                var move = mat.Affine.rotate(vec.normalized(Vec3{ @cos(angle), @sin(2 * angle), 0.5 }).?, angle);
                move.translation = .{ 3e5 * @cos(3 * angle), -4e5 * @sin(angle), 2e5 * @cos(angle) };
                const next = try transform.transform(testing.allocator, &from, &move, .{}, &diag);
                from.deinit();
                from = next;
                _ = try test_helpers.expectRecords(&from);
            }
        }
    };
}

test "transform: a body whose edges lie part of the zone off a face with no record of it is refused wherever it is moved, as its own check refuses it" {
    const transform = @import("transform.zig");
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    for ([_]bool{ false, true }) |hulled| {
        var body = try nearFlat(hulled, 7, 0.3 * tol.zone, &mat.Affine.identity, &diag);
        defer body.deinit();
        for (body.edges.items) |*e| e.off_face = 0;
        for (test_moves.MOVES) |move| for ([_]f64{ 1, 20 }) |scale| {
            diag.clear();
            const map = move.affine.compose(&mat.Affine.scaleBy(.{ scale, scale, scale }));
            try testing.expectError(error.NotValid, transform.transform(testing.allocator, &body, &map, .{}, &diag));
            try testing.expectEqual(@import("../diagnostics.zig").Code.edge_off_surface, diag.first().?.code);
        };
    }
}

test "Builder: a line or a plane nobody shares is said to pass nothing by, whatever was made of it, and a shared one by as much as it does" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const off = 0.6 * tol.zone;
    // Two pieces on one line within the zone, and one elsewhere; two faces likewise
    const pieces = [_][2]Vec3{ .{ .{ 0, 0, 0 }, .{ 1, 0, 0 } }, .{ .{ 2, off, 0 }, .{ 3, off, 0 } }, .{ .{ 0, 5, 0 }, .{ 1, 5, 0 } } };
    const corners = [_][3]Vec3{ .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }, .{ .{ 2, 0, off }, .{ 3, 0, off }, .{ 2, 1, off } }, .{ .{ 0, 0, 5 }, .{ 1, 0, 5 }, .{ 0, 1, 5 } } };
    for ([_]bool{ true, false }) |as_set| {
        var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
        defer b.deinit();
        defer b.body.deinit();
        var faces: [3]@import("../spatial/intern_set.zig").Face = undefined;
        for (&faces, &corners) |*face, *c| face.* = .{ .frame = geometry.Frame.init(c[0], vec.X3, vec.Z3), .holds = c };
        if (as_set) {
            try b.decideLines(&pieces);
            try b.decidePlanes(&faces);
        }
        var lines: [3]f64 = undefined;
        var planes: [3]f64 = undefined;
        // Each from both of its ends, as an edge's two faces ask for it
        for (pieces, &lines) |piece, *l| for ([_]bool{ false, true }) |back| {
            const from = piece[@intFromBool(back)];
            const to = piece[@intFromBool(!back)];
            const on = try b.onLine(from, to, @import("../geometry/curves.zig").Line.through(from, to));
            l.* = @max(on.off[0], on.off[1]);
        };
        for (faces, &planes) |face, *p| p.* = (try b.facingPlane(face.frame, face.holds)).off;
        for ([_][3]f64{ lines, planes }) |said| {
            // As the set or the first kept lies between the two
            try testing.expect(@max(said[0], said[1]) >= 0.3 * off and @max(said[0], said[1]) <= off * (1 + 1e-9));
            try testing.expectEqual(0, said[2]);
        }
        // The records put elsewhere: the alone still say what they were asked for
        for (b.body.geometry.lines.items) |*l| l.o = vec.add(l.o, .{ 0, 0.3 * tol.zone, 0 });
        for (b.body.geometry.planes.items) |*p| p.frame.origin[2] += 0.3 * tol.zone;
        const on = try b.onLine(pieces[2][0], pieces[2][1], null);
        try testing.expectEqual([2]f64{ 0, 0 }, on.off);
        // A plane asked for once, by its one face
        if (as_set) try testing.expectEqual(0, (try b.facingPlane(faces[2].frame, faces[2].holds)).off);
    }
}

test "Builder: a plane asked for again with no corners, as an extrusion asks for its caps, is the first asker's, and another within the zone of it shares it" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
    defer b.deinit();
    defer b.body.deinit();
    const off = 0.6 * tol.zone;
    const frame = geometry.Frame.init(vec.ZERO3, vec.X3, vec.Z3);
    for (0..2) |_| {
        const cap = try b.facingPlane(frame, &.{});
        try testing.expect(!cap.shared);
        try testing.expectEqual(0, cap.off);
        // The record put elsewhere: the one who asked still says what was asked for
        b.body.geometry.planes.items[cap.surface.index].frame.origin[2] = 0.1 * tol.zone;
    }
    const near = try b.facingPlane(geometry.Frame.init(.{ 0, 0, off }, vec.X3, vec.Z3), &.{});
    try testing.expect(near.shared);
    try testing.expectApproxEqAbs(off - 0.1 * tol.zone, near.off, 1e-12);
}

/// How far to raise the corner of `nearFlat` for its edges to lie `off` their faces.
fn offLift(hulled: bool, off: f64, diag: *Diagnostics) f64 {
    var least: f64 = 0;
    var most = 4 * off;
    for (0..60) |_| {
        const lift = (least + most) / 2;
        var body = nearFlat(hulled, 7, lift, &mat.Affine.identity, diag) catch unreachable;
        defer body.deinit();
        var farthest: f64 = 0;
        for (body.coedges.items, 0..) |c, i| {
            if (!c.tombstone) farthest = @max(farthest, check.offFace(&body, .of(i)));
        }
        if (farthest <= off) least = lift else most = lift;
    }
    return least;
}

test "polyhedron: two edges part of the zone off one line share it, and say how far off it each face's corners are, though their faces are on planes of their own" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const off = 0.6 * tol.zone;
    // Two tetrahedra end to end, an edge of each along x, leaning differently about it
    const points = [_]Vec3{
        .{ 0, 0, 0 },   .{ 1, 0, 0 },   .{ 0.5, 1, 0.3 },  .{ 0.5, 0.2, 1 },
        .{ 2, off, 0 }, .{ 3, off, 0 }, .{ 2.5, 1, -0.5 }, .{ 2.5, -0.4, 1 },
    };
    const faces = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 }, .{ 4, 6, 5 }, .{ 4, 5, 7 }, .{ 5, 6, 7 }, .{ 6, 4, 7 } };
    for (test_moves.MOVES) |move| {
        errdefer std.debug.print("{s}: {f}\n", .{ move.name, diag });
        var moved = points;
        for (&moved) |*p| p.* = move.affine.point(p.*);
        var turned = faces;
        if (move.mirrored) for (&turned) |*f| std.mem.swap(u32, &f[1], &f[2]);
        var body = try primitives.polyhedron(testing.allocator, tol, &moved, &turned, &diag);
        defer body.deinit();
        try testing.expectEqual(8, body.geometry.planes.items.len);
        try testing.expect(try test_helpers.expectRecords(&body) > 0);
    }
}

test "hull: a face of many triangles, each corner a part of the zone of its own off their plane, records the farthest of them" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const lifts = [_]f64{ 0.1, 0.55, 0, 0.3, 0.6, 0.2, 0.05, 0.45, 0.6, 0.15, 0.35, 0 };
    for (0..lifts.len) |first| for (test_moves.MOVES) |move| {
        errdefer std.debug.print("from lift {d}, {s}: {f}\n", .{ first, move.name, diag });
        var points: [2 * lifts.len]Vec3 = undefined;
        for (0..lifts.len) |i| {
            const a = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / lifts.len;
            const lift = lifts[(i + first) % lifts.len] * tol.zone;
            points[i] = move.affine.point(.{ 2 * @cos(a), 2 * @sin(a), 0 });
            points[lifts.len + i] = move.affine.point(.{ 2 * @cos(a), 2 * @sin(a), 1 + lift });
        }
        var body = try hull.hull(testing.allocator, tol, &points, &diag);
        defer body.deinit();
        try testing.expect(try test_helpers.expectRecords(&body) > 0);
    };
}

test "cone: one hardly high across its radius is made and valid, to a point or cut off, either way up (find of: its generator's length by the angle's cosine, refused pcurves_disjoint or gap_too_large)" {
    for (FLAT_CONE_RADII) |r| for (FLAT_CONE_HEIGHTS) |height| for ([_]f64{ 0, 0.5 }) |share| for ([_]bool{ false, true }) |up| {
        errdefer std.debug.print("radius {d}, top {d} of it, height {e}, up {}\n", .{ r, share, height, up });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        const ends = [2]f64{ r, share * r };
        var b = try primitives.cone(talloc.allocator(), tol, ends[@intFromBool(up)], ends[@intFromBool(!up)], height, false, &diag);
        defer b.deinit();
        try test_helpers.expectValidAt(&b, .global);
    };
}

test "Builder: a plane asked for with corners is given for them alone, one asked for with none for its frame alone, whichever is asked first" {
    const frame = geometry.Frame.init(vec.ZERO3, vec.X3, vec.Z3);
    const off = 0.6 * tol.zone;
    // Corners of the frame's plane, past the zone off the one within it of the frame
    const far = [3]Vec3{ .{ 0, 0, -off }, .{ 1, 0, -off }, .{ 0, 1, -off } };
    for ([_]bool{ false, true }) |cornered_first| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
        defer b.deinit();
        defer b.body.deinit();
        const first = try b.facingPlane(geometry.Frame.init(.{ 0, 0, off }, vec.X3, vec.Z3), &.{});
        for ([2]bool{ cornered_first, !cornered_first }) |cornered| {
            const got = try b.facingPlane(frame, if (cornered) &far else &.{});
            errdefer std.debug.print("corners first {}, corners {}: {any}\n", .{ cornered_first, cornered, got });
            if (cornered) {
                try testing.expect(!got.surface.eql(first.surface));
                try testing.expectApproxEqAbs(off, got.off, 1e-12);
            } else {
                // Another record of this plane there is by now, or the one within the zone
                try testing.expect(got.shared);
                try testing.expect(got.off <= tol.zone);
            }
        }
    }
}

test "sew: a surface that is not closed, or one edge of which two faces run the same way, is no solid's" {
    for ([_]enum { closed, open, twice }{ .closed, .open, .twice }) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var b = try primitives.Builder.init(testing.allocator, tol, .solid, &diag);
        defer b.deinit();
        defer b.body.deinit();
        const p = [4]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
        var v: [4]types.VertexIndex = undefined;
        for (p, &v) |at, *to| to.* = try b.vertex(at);
        var edges: [4][3]sew.EdgeSpec = undefined;
        var specs: [4]sew.FaceSpec = undefined;
        for ([4][3]u2{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 0, 3, 2 } }, &edges, &specs, 0..) |c, *e, *spec, i| {
            // The last one wound the other way, every edge of it run as its neighbour runs it
            const corners = if (kind == .twice and i == 3) [3]u2{ c[0], c[2], c[1] } else c;
            for (e, 0..) |*to, k| to.* = try b.straight(v[corners[k]], v[corners[(k + 1) % 3]]);
            const normal = vec.normalized(vec.cross(vec.sub(p[c[1]], p[c[0]]), vec.sub(p[c[2]], p[c[0]]))).?;
            spec.* = .{ .surface = try b.plane(geometry.Frame.init(p[c[0]], vec.normalized(vec.sub(p[c[1]], p[c[0]])).?, normal), &.{}), .loops = &.{} };
        }
        var loops: [4][1]sew.LoopSpec = undefined;
        for (&specs, &loops, &edges) |*spec, *l, *e| {
            l[0] = .{ .edges = e };
            spec.loops = l;
        }
        const sewn = sew.sew(&b.body, specs[0..if (kind == .open) 3 else 4], .outer);
        if (kind == .closed) _ = try sewn else try testing.expectError(error.NotManifold, sewn);
    }
}

test "hull: a face that holds its corners to rounding has no edge said to be off it" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const turn = mat.Affine.rotate(vec.normalized(.{ 0.3, 0.5, 0.8 }).?, 1.1);
    var corners: [8]Vec3 = undefined;
    for (&corners, 0..) |*p, i| p.* = turn.point(.{ @floatFromInt(3 * (i & 1)), @floatFromInt(2 * (i >> 1 & 1)), @floatFromInt(i >> 2) });
    var body = try @import("hull.zig").hull(testing.allocator, tol, &corners, &diag);
    defer body.deinit();
    try testing.expectEqual(6, body.counts().faces);
    for (body.edges.items) |e| try testing.expectEqual(0, e.off_face);
}
