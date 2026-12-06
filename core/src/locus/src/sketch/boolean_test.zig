//! Sketch booleans and the even-odd fill: counts, the checker, and areas against closed
//! forms, on squares and circles, and the fills of nested and self-crossing outlines.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Body = @import("../topology/body.zig").Body;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const mass = @import("../measure/mass.zig");
const boolean = @import("boolean.zig");
const offset_mod = @import("offset.zig");
const test_bodies = @import("../construct/test_bodies.zig");
const check = @import("../topology/check.zig");
const overlay = @import("overlay.zig");
const tessellate = @import("../mesh/tessellate.zig");
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// The last of the points along the curved side of the shallow-curve test.
const LAST_ALONG: usize = 40;
/// Discs whose arcs a narrow strip cuts in pieces of a sweep below any angular slack: the
/// radius and the strip's width, the piece's sweep their quotient (5e-10, 5e-11, 5e-10 rad).
const WIDE_DISCS = [_][2]f64{ .{ 1e5, 5e-5 }, .{ 1e6, 5e-5 }, .{ 1e6, 5e-4 } };
/// How far the disc and the strip are moved along x together.
const WIDE_SHIFTS = [_]f64{ 0, 3e5 };
/// How close the moved faces' areas come to the closed form, by the measure's own rounding.
const WIDE_MOVED_CLOSE: f64 = 1e-3;
/// How far the strip reaches either side of the disc's top.
const STRIP_REACH: f64 = 1;
/// The most rings and points `drawnSheet` takes.
const MOST_RINGS: usize = 4;
const MOST_DRAWN: usize = 32;
/// Find hd's section (the solids session on e2f02498, run 266899) as the overlay made it,
/// round it: a strip 1.02e-5 to 1.04e-5 across and 1.4 long between its tips (the second
/// point and the fourth), its ends cut 1.3e-4 rad off its sides, its two other corners
/// 9.8e-6 and 9.6e-6 off the line between the tips.
const HD_STRIP = [_]Vec2{ .{ 1.1918471596522497, 1.3242552770600788 }, .{ 1.0014797253043322, 0.00146300468908151 }, .{ 1.0123614854036047, 0.0770048191864642 }, .{ 1.202938902479053, 1.401254728084897 } };
/// Factors on how far the strip's points lie across the line between its tips: the find's;
/// its corners a percent nearer and farther (within the zone of the line still), 3%
/// farther (past it), 3% nearer (the overlay cuts a side at the other's corner), and twice
/// as far.
const HD_ACROSS = [_]f64{ 1, 0.99, 1.01, 1.03, 0.97, 2 };
/// The strip's turns about the origin, and where it is moved.
const HD_TURNS = [_]f64{ 0, PI / 2.0, PI, 0.3 };
const HD_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -2e5 } };
/// A square about the strip, the strip a hole in it.
const HD_SQUARE = [_]Vec2{ .{ 0, -1 }, .{ 3, -1 }, .{ 3, 3 }, .{ 0, 3 } };
/// The second of two arcs head to tail at (1, 0), the first on the unit circle: its centre's
/// rise and its radius's growth, in zones. Rims 1.4 zones apart at the top (0.9 + 0.5) are
/// two circles to the overlay (`canonical.sameCircle`); 0.3 zones apart, one.
const ARC_APART = [2]f64{ 0.9, 0.5 };
const ARC_WELDED = [2]f64{ 0.2, 0.1 };

fn areaOf(body: *const Body) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return (try mass.mass(body, .{}, &diag)).area;
}

fn expectCounts(body: *const Body, vertices: usize, edges: usize, faces: usize, loops: usize) !void {
    const c = body.counts();
    try testing.expectEqual(vertices, c.vertices);
    try testing.expectEqual(edges, c.edges);
    try testing.expectEqual(faces, c.faces);
    try testing.expectEqual(loops, c.loops);
}

fn moved(sheet: *const Body, dx: f64, dy: f64, diag: *Diagnostics) !Body {
    return transform.transform(talloc.allocator(), sheet, &mat.Affine.translate(.{ dx, dy, 0 }), .{}, diag);
}

test "sketch booleans: two squares overlapping at a corner" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var a = try primitives.square(talloc.allocator(), tol, 2, 2, false, &diag);
    defer a.deinit();
    var b = try moved(&a, 1, 1, &diag);
    defer b.deinit();

    var u = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .@"union", .{}, &diag);
    defer u.deinit();
    try expectCounts(&u, 8, 8, 1, 1);
    try testing.expectApproxEqRel(@as(f64, 7), try areaOf(&u), 1e-12);

    var d = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .difference, .{}, &diag);
    defer d.deinit();
    try expectCounts(&d, 6, 6, 1, 1);
    try testing.expectApproxEqRel(@as(f64, 3), try areaOf(&d), 1e-12);

    var x = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .intersection, .{}, &diag);
    defer x.deinit();
    try expectCounts(&x, 4, 4, 1, 1);
    try testing.expectApproxEqRel(@as(f64, 1), try areaOf(&x), 1e-12);

    // Apart: a union of two faces, an empty intersection
    var far = try moved(&a, 5, 0, &diag);
    defer far.deinit();
    var two = try boolean.boolean(talloc.allocator(), &.{ &a, &far }, .@"union", .{}, &diag);
    defer two.deinit();
    try expectCounts(&two, 8, 8, 2, 2);
    try testing.expectEqual(@as(usize, 2), two.counts().shells);
    // A difference that cuts a plate in two: two shells, and extruded, two solids
    var plate = try primitives.square(talloc.allocator(), tol, 10, 10, false, &diag);
    defer plate.deinit();
    var bar = try primitives.square(talloc.allocator(), tol, 2, 20, false, &diag);
    defer bar.deinit();
    var bar_across = try moved(&bar, 4, -5, &diag);
    defer bar_across.deinit();
    var halves = try boolean.boolean(talloc.allocator(), &.{ &plate, &bar_across }, .difference, .{}, &diag);
    defer halves.deinit();
    try testing.expectEqual(@as(usize, 2), halves.counts().shells);
    const sweep = @import("../construct/sweep.zig");
    var blocks = try sweep.extrude(talloc.allocator(), &halves, .{ 0, 0, 1 }, .{}, &diag);
    defer blocks.deinit();
    try testing.expectEqual(@as(usize, 2), blocks.counts().shells);
    const step_write = @import("../io/step_write.zig");
    const text = try step_write.write(talloc.allocator(), &.{&blocks});
    defer talloc.allocator().free(text);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, text, "=MANIFOLD_SOLID_BREP("));
    try testing.expectApproxEqRel(@as(f64, 80), (try mass.mass(&blocks, .{}, &diag)).volume, 1e-12);
    var none = try boolean.boolean(talloc.allocator(), &.{ &a, &far }, .intersection, .{}, &diag);
    defer none.deinit();
    try testing.expect(none.isEmpty());
    try testing.expectEqual(@import("../topology/body.zig").Kind.sheet, none.kind);
}

test "sketch booleans: a hole cut, filled back, and a batch of three" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var plate = try primitives.square(talloc.allocator(), tol, 10, 10, false, &diag);
    defer plate.deinit();
    var disc = try primitives.circle(talloc.allocator(), tol, 2, &diag);
    defer disc.deinit();
    var hole = try moved(&disc, 5, 5, &diag);
    defer hole.deinit();
    var pierced = try boolean.boolean(talloc.allocator(), &.{ &plate, &hole }, .difference, .{}, &diag);
    defer pierced.deinit();
    try expectCounts(&pierced, 6, 6, 1, 2);
    try testing.expectApproxEqRel(100 - PI * 4, try areaOf(&pierced), 1e-12);
    // The hole's arcs run clockwise: filled back, the plate is whole again
    var filled = try boolean.boolean(talloc.allocator(), &.{ &pierced, &hole }, .@"union", .{}, &diag);
    defer filled.deinit();
    try expectCounts(&filled, 4, 4, 1, 1);
    try testing.expectApproxEqRel(@as(f64, 100), try areaOf(&filled), 1e-12);
    // Three overlapping discs along a line, united and intersected
    var left = try moved(&disc, 1, 0, &diag);
    defer left.deinit();
    var middle = try moved(&disc, 2, 0, &diag);
    defer middle.deinit();
    var right = try moved(&disc, 3, 0, &diag);
    defer right.deinit();
    var chain = try boolean.boolean(talloc.allocator(), &.{ &left, &middle, &right }, .@"union", .{}, &diag);
    defer chain.deinit();
    try testing.expectEqual(@as(usize, 1), chain.counts().faces);
    var core = try boolean.boolean(talloc.allocator(), &.{ &left, &middle, &right }, .intersection, .{}, &diag);
    defer core.deinit();
    try testing.expectEqual(@as(usize, 1), core.counts().faces);
    // The lens of the two outer discs, two apart with radius 2: 8π/3 − 2√3
    try testing.expectApproxEqRel(8 * PI / 3.0 - 2 * @sqrt(3.0), try areaOf(&core), 1e-12);
}

test "sketch booleans: an arc tangent to a line at a shared vertex keeps the faces between them" {
    // A round offset's arc arrives at (1, 1) tangent to the other sheet's edge along
    // y = 1: both leave the vertex westward, the arc curving north. Their order about the
    // vertex once fell across the ±π seam of an angle, and the faces between them were
    // lost from the union and the intersection. The identities hold, and the intersection
    // is what sampling the two regions gives.
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const a0 = [_]Vec2{ .{ 1, 2 }, .{ 3, 2 }, .{ 1, 2 }, .{ 6, 2 }, .{ 4, 4 } };
    var sheet = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{&a0}, &diag);
    defer sheet.deinit();
    var grown = try offset_mod.offset(talloc.allocator(), &sheet, 1, .round, 2, .{}, &diag);
    defer grown.deinit();
    const b0 = [_]Vec2{ .{ 3, 5 }, .{ 1, 2 }, .{ 1, 6 }, .{ 1, 4 } };
    const b1 = [_]Vec2{ .{ 6, 5 }, .{ 4, 1 }, .{ 4, 3 }, .{ 6, 2 } };
    const b2 = [_]Vec2{ .{ 1, 1 }, .{ 0, 1 }, .{ 4, 3 } };
    var other = try primitives.polygonsEvenOdd(talloc.allocator(), tol, &.{ &b0, &b1, &b2 }, &diag);
    defer other.deinit();
    var joined = try boolean.boolean(talloc.allocator(), &.{ &grown, &other }, .@"union", .{}, &diag);
    defer joined.deinit();
    var common = try boolean.boolean(talloc.allocator(), &.{ &grown, &other }, .intersection, .{}, &diag);
    defer common.deinit();
    var rest = try boolean.boolean(talloc.allocator(), &.{ &grown, &other }, .difference, .{}, &diag);
    defer rest.deinit();
    const ag = try areaOf(&grown);
    const ao = try areaOf(&other);
    try testing.expectApproxEqAbs(ag + ao, (try areaOf(&joined)) + (try areaOf(&common)), 1e-9);
    try testing.expectApproxEqAbs(ag - (try areaOf(&common)), try areaOf(&rest), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 3.964), try areaOf(&common), 0.02);
}

test "even-odd fill: nested outlines, an island in a hole, a bow tie, and two letters" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const outer = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const hole = [_]Vec2{ .{ 2, 2 }, .{ 8, 2 }, .{ 8, 8 }, .{ 2, 8 } };
    const island = [_]Vec2{ .{ 4, 4 }, .{ 6, 4 }, .{ 6, 6 }, .{ 4, 6 } };
    var nested = try boolean.evenOdd(talloc.allocator(), tol, &.{ &outer, &hole, &island }, &diag);
    defer nested.deinit();
    try expectCounts(&nested, 12, 12, 2, 3);
    try testing.expectApproxEqRel(@as(f64, 100 - 36 + 4), try areaOf(&nested), 1e-12);

    const bow = [_]Vec2{ .{ 0, 0 }, .{ 2, 2 }, .{ 2, 0 }, .{ 0, 2 } };
    var tie = try boolean.evenOdd(talloc.allocator(), tol, &.{&bow}, &diag);
    defer tie.deinit();
    try expectCounts(&tie, 5, 6, 2, 2);
    try testing.expectApproxEqRel(@as(f64, 2), try areaOf(&tie), 1e-12);

    // Two outlines side by side are two faces, whichever way each runs
    const left = [_]Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } };
    const right = [_]Vec2{ .{ 3, 0 }, .{ 3, 2 }, .{ 5, 2 }, .{ 5, 0 } };
    var word = try boolean.evenOdd(talloc.allocator(), tol, &.{ &left, &right }, &diag);
    defer word.deinit();
    try expectCounts(&word, 8, 8, 2, 2);
    try testing.expectApproxEqRel(@as(f64, 8), try areaOf(&word), 1e-12);
}

test "sketch booleans: three edges within a degree of each other at one vertex keep their order" {
    // Two slivers sharing an edge: at the origin, three half-edges leave within 0.6° of
    // one another. Ordered by curvature as near-tangent (both zero), the two lines were
    // neither less than the other, the sort put them anyhow, and the cycles came out
    // wrong; lines are ordered by the exact turn between their ends
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const lower = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 0.1 } };
    const upper = [_]Vec2{ .{ 0, 0 }, .{ 10, 0.1 }, .{ 10, 0.2 } };
    var a = try primitives.polygon(talloc.allocator(), tol, &lower, &diag);
    defer a.deinit();
    var b = try primitives.polygon(talloc.allocator(), tol, &upper, &diag);
    defer b.deinit();
    var u = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .@"union", .{}, &diag);
    defer u.deinit();
    try testing.expectApproxEqRel(@as(f64, 1), try areaOf(&u), 1e-12);
    try testing.expectEqual(@as(usize, 1), u.counts().faces);
    try testing.expectEqual(@as(usize, 3), u.counts().edges);
    var i = try boolean.boolean(talloc.allocator(), &.{ &a, &b }, .intersection, .{}, &diag);
    defer i.deinit();
    try testing.expect(i.isEmpty());
}

test "sketch booleans: a lens beside two arcs rising either way from one lowest point is a hole, and the areas add up" {
    // The fuzzer's find (2026-11-12): in the first sheet, the lens below the chord from
    // (5, 2) to (6, 2) lies inside the third ring's region, and the ray west from its
    // leftmost vertex first meets (4, 2), the lowest point of two arcs (about (4, 3) and
    // (4, 4)), one rising east and one west. Their directions there are level and opposite;
    // the tie rule took them for two tangent the same way and chose by bend, the west
    // one: the lens was nested in the plane, a face of its own over the big face (two
    // shells overlapping, which no checker rule sees), and every boolean with the second
    // sheet missed A(P) + A(Q) = A(P ∪ Q) + A(P ∩ Q) by the lens's area
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var p = try test_bodies.ringSheet(talloc.allocator(), tol, &.{
        &.{ .{ .p = .{ 6, 2 } }, .{ .p = .{ 6, 2 }, .bulge = -1, .ccw = false }, .{ .p = .{ 5, 2 } } },
        &.{ .{ .p = .{ 2, 4 }, .bulge = 1, .ccw = false }, .{ .p = .{ 5, 3 }, .bulge = -1, .ccw = false }, .{ .p = .{ 4, 2 }, .bulge = -1, .ccw = false } },
        &.{ .{ .p = .{ 1, 2 }, .bulge = 1, .ccw = false }, .{ .p = .{ 0, 2 }, .bulge = -0.5, .ccw = false }, .{ .p = .{ 2, 0 } }, .{ .p = .{ 1, 1 } }, .{ .p = .{ 6, 6 }, .bulge = 1, .ccw = false }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 1, 4 } } },
    }, &diag);
    defer p.deinit();
    // The lens is a hole: five faces, six loops
    try testing.expectEqual(@as(usize, 5), p.counts().faces);
    try testing.expectEqual(@as(usize, 6), p.counts().loops);
    var q = try test_bodies.ringSheet(talloc.allocator(), tol, &.{
        &.{ .{ .p = .{ 3, 6 }, .bulge = 1, .ccw = false }, .{ .p = .{ 3, 0 } }, .{ .p = .{ 3, 1 }, .bulge = -1 } },
        &.{ .{ .p = .{ 1, 2 }, .bulge = 0.5, .ccw = false }, .{ .p = .{ 6, 6 } }, .{ .p = .{ 6, 0 }, .bulge = -1 }, .{ .p = .{ 6, 2 }, .bulge = 1 }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 0, 1 } }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 3, 4 } } },
        &.{ .{ .p = .{ 3, 6 } }, .{ .p = .{ 0, 5 } }, .{ .p = .{ 3, 5 } }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 6, 5 }, .bulge = -0.5, .ccw = false }, .{ .p = .{ 1, 4 }, .bulge = -1, .ccw = false }, .{ .p = .{ 6, 0 }, .bulge = 0.5, .ccw = false } },
    }, &diag);
    defer q.deinit();
    const ap = try areaOf(&p);
    const aq = try areaOf(&q);
    // P re-overlaid alone is itself
    var alone = try boolean.boolean(talloc.allocator(), &.{&p}, .@"union", .{}, &diag);
    defer alone.deinit();
    try testing.expectApproxEqAbs(ap, try areaOf(&alone), 1e-9);
    var areas: [3]f64 = undefined;
    for ([_]boolean.Op{ .@"union", .intersection, .difference }, &areas) |op, *area| {
        var r = try boolean.boolean(talloc.allocator(), &.{ &p, &q }, op, .{}, &diag);
        defer r.deinit();
        area.* = try areaOf(&r);
    }
    try testing.expectApproxEqAbs(ap + aq, areas[0] + areas[1], 1e-9);
    try testing.expectApproxEqAbs(ap - areas[1], areas[2], 1e-9);
}

test "even-odd fill: a sliver far from the origin is a face of its area, and the checker finds it wound as it is" {
    // Slivers 9e6 out, their areas about the world's origin summed from terms of 3e13.
    // The first's cycle summed to -0.002, not 0.0015, and was a hole of nothing; the
    // second's loop, sampled by the checker (its UV the world's, the plane's frame at the
    // origin), to -0.0117, not 0.0001, and was found wound backwards. Each summed about a
    // point of its own
    const slivers = [_]struct { at: Vec2, apex: Vec2, area: f64 }{
        .{ .at = .{ 9000001.35, 3000003.15 }, .apex = .{ 0.5, 0.153 }, .area = 0.0015 },
        .{ .at = .{ 9e6, 3e6 }, .apex = .{ 0.5, 0.1502 }, .area = 0.0001 },
    };
    for (slivers) |s| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("sliver at ({d}, {d}): {f}\n", .{ s.at[0], s.at[1], &diag });
        const sliver = [_]Vec2{ s.at, vec.add2(s.at, .{ 1, 0.3 }), vec.add2(s.at, s.apex) };
        var sheet = try boolean.evenOdd(talloc.allocator(), tol, &.{&sliver}, &diag);
        defer sheet.deinit();
        try expectCounts(&sheet, 3, 3, 1, 1);
        // The apex where its coordinates round it, 9.3e-10 at most
        try testing.expectApproxEqAbs(s.area, try areaOf(&sheet), 1e-9);
        var report = try @import("../topology/check.zig").run(talloc.allocator(), &sheet, .global);
        defer report.deinit(talloc.allocator());
        if (report.first()) |f| std.debug.print("checker: {f}\n", .{f});
        try testing.expect(report.ok());
    }
}

test "even-odd fill: a side of points along a shallow curve keeps every point within the zone of the sheet's edges" {
    // A side drawn as 40 points 0.01 apart along y = -x²/230, each 4.3e-7 off the line
    // through its neighbours: each within the zone of the line from the side's start to
    // the next point for the first 23, so the pieces merged, a point at a time, into one
    // edge the twelfth point was 6.3 zones off. Merged while every point passed stays
    // within the zone, an edge spans nine pieces (its middle points 0.87 zones off; a
    // tenth would leave them 1.09 off): five edges along the side
    var outline: [LAST_ALONG + 3]Vec2 = undefined;
    for (0..LAST_ALONG + 1) |k| {
        const x = @as(f64, @floatFromInt(k)) * 0.01;
        outline[k] = .{ x, -x * x / 230 };
    }
    outline[LAST_ALONG + 1] = .{ 0.4, 1 };
    outline[LAST_ALONG + 2] = .{ 0, 1 };
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = try boolean.evenOdd(talloc.allocator(), tol, &.{&outline}, &diag);
    defer sheet.deinit();
    for (outline) |p| {
        var nearest = std.math.inf(f64);
        for (sheet.edges.items) |e| {
            const a = sheet.point(e.start);
            const b = sheet.point(e.end);
            const d: Vec2 = .{ b[0] - a[0], b[1] - a[1] };
            const s = std.math.clamp(vec.dot2(vec.sub2(p, .{ a[0], a[1] }), d) / vec.dot2(d, d), 0, 1);
            nearest = @min(nearest, vec.distance2(p, vec.addScaled2(.{ a[0], a[1] }, d, s)));
        }
        try testing.expect(nearest <= tol.zone);
    }
    try expectCounts(&sheet, 8, 8, 1, 1);
}

test "sketch booleans: an offset's bevel 2e-5 across cut by a line through the corner it bevelled, is refused below the minimum feature size at the union before it (find bi)" {
    // The locus fuzzer's find (the nightly of 2026-11-19, run 44568960243, bi), as it drew
    // it: a triangle grown by 2e-5 with bevel joins, united with a sheet, then met with a
    // sheet whose line from (0, 6) to (3, 3) passes through the triangle's corner (1, 5),
    // itself a vertex of that sheet. About the corner the intersection's boundary runs
    // along the grown side, the bevel and that line, by pieces 2e-5, 1.8e-5 and 1.6e-5
    // long: each vertex between them within the zone of the line from the run's start to
    // the next, so they merged into one edge along the line through the corner, a vertex
    // the boundary passes twice, the bevel's own corner 1.4 zones off it; the face's
    // polygon was not simple and did not tessellate. Each vertex passed held within the
    // zone, the edge stops at the bevel
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("{f}\n", .{&diag});
    var triangle = try drawnSheet(&.{&.{ .{ .p = .{ 3, 6 } }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 1, 5 } } }}, &diag);
    defer triangle.deinit();
    var grown = try offset_mod.offset(talloc.allocator(), &triangle, 2e-5, .bevel, std.math.floatMax(f64), .{}, &diag);
    defer grown.deinit();
    var second = try drawnSheet(&.{
        &.{ .{ .p = .{ 5, 3 }, .bulge = 1, .ccw = false }, .{ .p = .{ 5, 1 }, .bulge = -1 }, .{ .p = .{ 3, 0 } }, .{ .p = .{ 3, 1 } } },
        &.{ .{ .p = .{ 3, 2 } }, .{ .p = .{ 2, 6 } }, .{ .p = .{ 6, 1 }, .bulge = -1, .ccw = false }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 1, 3 } }, .{ .p = .{ 5, 0 }, .bulge = 0.5 } },
        &.{ .{ .p = .{ 6, 2 }, .bulge = 0.5 }, .{ .p = .{ 4, 0 } }, .{ .p = .{ 1, 6 } } },
    }, &diag);
    defer second.deinit();
    // The grown triangle's corners within the minimum feature size of the second sheet's
    // vertices and edges at (1, 6) and (1, 5): refused at the union already, as the 3D
    // booleans refuse (Leo 2026-12-04, `Overlay.nearAcrossInputs`); before, the union was
    // made, and the intersection with a third sheet through the bevelled corner merged
    // the pieces about it into a line through another vertex (bi)
    try testing.expectError(error.Degenerate, boolean.boolean(talloc.allocator(), &.{ &grown, &second }, .@"union", .{}, &diag));
    try testing.expectEqual(.below_feature_size, diag.first().?.code);
}

/// A point of a ring as the fuzzer draws it (fuzz_test.zig's `sheet`): the edge leaving
/// it straight, or with a `bulge` an arc about the point that share of the half-chord off
/// the chord's middle, to its left when positive, run counter-clockwise or not.
const Drawn = struct { p: Vec2, bulge: ?f64 = null, ccw: bool = true };

/// The sheet the rings fill by the even-odd rule, each ring's last point joined to its
/// first.
fn drawnSheet(rings: []const []const Drawn, diag: *Diagnostics) !Body {
    var edges: [MOST_DRAWN]primitives.OutlineEdge = undefined;
    var outlines: [MOST_RINGS][]const primitives.OutlineEdge = undefined;
    var used: usize = 0;
    for (rings, 0..) |ring, r| {
        for (ring, 0..) |from, k| {
            const b = ring[(k + 1) % ring.len].p;
            edges[used + k] = .{ .a = from.p, .b = b };
            if (from.bulge) |bulge| {
                const half = vec.scale2(vec.sub2(b, from.p), 0.5);
                const c = vec.add2(vec.add2(from.p, half), vec.scale2(vec.perp2(half), bulge));
                edges[used + k].arc = .{ .c = c, .r = vec.distance2(from.p, c), .ccw = from.ccw };
            }
        }
        outlines[r] = edges[used .. used + ring.len];
        used += ring.len;
    }
    return primitives.outlines(talloc.allocator(), tol, outlines[0..rings.len], diag);
}

test "sketch booleans: a narrow strip across the top of a wide disc keeps a short piece of its arc, not a whole turn" {
    // The audit of 2026-11-22 (kinds 6 to 8): an arc piece's sweep under 1e-9 rad was
    // read as a whole turn (the slack that tells a closed circle's ends apart), so a piece
    // 5e-5 long of a circle of radius 1e5 added the whole disc, 3e10, to its face's area.
    // A whole turn is two ends that are one vertex; two vertices are a piece however short
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for (WIDE_DISCS) |sizes| for ([_]bool{ false, true }) |down| for ([_]bool{ false, true }) |strip_first| for (WIDE_SHIFTS) |shift| {
        const r = sizes[0];
        const w = sizes[1];
        errdefer std.debug.print("radius {e}, width {e}, down {}, the strip first {}, moved {e}\n", .{ r, w, down, strip_first, shift });
        var disc_drawn = try primitives.circle(talloc.allocator(), tol, r, &diag);
        defer disc_drawn.deinit();
        var disc = try moved(&disc_drawn, shift, 0, &diag);
        defer disc.deinit();
        const top: f64 = if (down) -r else r;
        // Moved, the measure sums terms of the shift times the radius, 3e10 to 3e11, to an
        // area of 5e-5: its rounding is as large as the area, and far from the disc's 3e10
        const close: f64 = w * STRIP_REACH * 1e-6 + (if (shift == 0) 0 else WIDE_MOVED_CLOSE);
        var strip = try primitives.polygon(talloc.allocator(), tol, &.{ .{ shift - w / 2, top - STRIP_REACH }, .{ shift + w / 2, top - STRIP_REACH }, .{ shift + w / 2, top + STRIP_REACH }, .{ shift - w / 2, top + STRIP_REACH } }, &diag);
        defer strip.deinit();
        const operands: [2]*const Body = if (strip_first) .{ &strip, &disc } else .{ &disc, &strip };
        var both = try boolean.boolean(talloc.allocator(), &operands, .intersection, .{}, &diag);
        defer both.deinit();
        {
            var report = try check.run(talloc.allocator(), &both, .global);
            defer report.deinit(talloc.allocator());
            try testing.expect(report.ok());
        }
        // The strip up to the arc: its width times the reach, less the arc's sag (w²/8r each
        // end of nothing here)
        try testing.expectApproxEqAbs(w * STRIP_REACH, try areaOf(&both), close);
        try expectCounts(&both, 4, 4, 1, 1);
        var rest = try boolean.boolean(talloc.allocator(), &.{ &strip, &disc }, .difference, .{}, &diag);
        defer rest.deinit();
        {
            var report = try check.run(talloc.allocator(), &rest, .global);
            defer report.deinit(talloc.allocator());
            try testing.expect(report.ok());
        }
        try testing.expectApproxEqAbs(w * STRIP_REACH, try areaOf(&rest), close);
    };
}

/// What a sketch boolean made: its counts and area, or that it was refused.
const SheetOutcome = struct { made: bool, faces: usize = 0, loops: usize = 0, edges: usize = 0, area: f64 = 0 };

fn sheetOutcome(sheets: []const *const Body, op: boolean.Op, diag: *Diagnostics) !SheetOutcome {
    var made = boolean.boolean(talloc.allocator(), sheets, op, .{}, diag) catch |e| {
        if (e == error.OutOfMemory) return e;
        return .{ .made = false };
    };
    defer made.deinit();
    var report = try check.run(talloc.allocator(), &made, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    const c = made.counts();
    return .{ .made = true, .faces = c.faces, .loops = c.loops, .edges = c.edges, .area = try areaOf(&made) };
}

test "sketch booleans: a disc tangent to a rectangle's side from within, every radius, in place, turned and moved whole" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 10, 1e3, 1e4, 1e5 }) |r| for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| {
        // The disc's two vertices are at its east and west points wherever the rest is
        // turned, at the tangent point in odd quarter turns, and which arcs simplify joins
        // goes by them: the faces, loops and area are compared
        var base: [2]?SheetOutcome = .{ null, null };
        for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, 0 }, .{ 0, 3e5 }, .{ 3e5, 3e5 } }) |shift| {
            const place = struct {
                fn at(p: Vec2, quarters: usize, mirror: bool, by: Vec2) Vec2 {
                    var q: Vec2 = if (mirror) .{ -p[0], p[1] } else p;
                    for (0..quarters) |_| {
                        const turned: Vec2 = .{ -q[1], q[0] };
                        q = turned;
                    }
                    return vec.add2(q, by);
                }
            };
            var corners: [4]Vec2 = .{ .{ -2 * r, -3 * r }, .{ 2 * r, -3 * r }, .{ 2 * r, 0 }, .{ -2 * r, 0 } };
            for (&corners) |*p| p.* = place.at(p.*, quarter, mirrored, shift);
            if (mirrored) std.mem.reverse(Vec2, &corners);
            errdefer std.debug.print("radius {e}, {s}, quarter turns {d}, mirrored {}, moved {any}: {f}\n", .{ r, @tagName(op), quarter, mirrored, shift, &diag });
            var rect = try primitives.polygon(talloc.allocator(), tol, &corners, &diag);
            defer rect.deinit();
            const centre = place.at(.{ 0, -r }, quarter, mirrored, shift);
            var drawn = try primitives.circle(talloc.allocator(), tol, r, &diag);
            defer drawn.deinit();
            var disc = try moved(&drawn, centre[0], centre[1], &diag);
            defer disc.deinit();
            const got = try sheetOutcome(&.{ &rect, &disc }, op, &diag);
            errdefer std.debug.print("radius {e}, {s}, quarter turns {d}, mirrored {}, moved {any}: {any} against {any}\n", .{ r, @tagName(op), quarter, mirrored, shift, got, base[quarter % 2] });
            const want: f64 = switch (op) {
                .@"union" => 12 * r * r,
                .difference => (12 - PI) * r * r,
                .intersection => PI * r * r,
            };
            try testing.expect(got.made);
            try testing.expectApproxEqRel(want, got.area, 1e-6);
            if (base[quarter % 2]) |b| {
                try testing.expectEqual(b.faces, got.faces);
                try testing.expectEqual(b.loops, got.loops);
            } else base[quarter % 2] = got;
        };
    };
}

test "sketch booleans: a triangle's tip the zone past a square's side, to rounding, is cut there, refused at the zone to rounding, or past it refused below the minimum feature size, in place, turned and moved whole" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    var k: i32 = -40;
    while (k <= 40) : (k += 1) {
        const past = tol.zone + @as(f64, @floatFromInt(k)) * 2e-12;
        for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, 0 }, .{ 0, 3e5 }, .{ 3e5, 3e5 } }) |shift| {
            const place = struct {
                fn at(p: Vec2, quarters: usize, mirror: bool, by: Vec2) Vec2 {
                    var q: Vec2 = if (mirror) .{ -p[0], p[1] } else p;
                    for (0..quarters) |_| {
                        const turned: Vec2 = .{ -q[1], q[0] };
                        q = turned;
                    }
                    return vec.add2(q, by);
                }
            };
            var a_pts = square;
            for (&a_pts) |*p| p.* = place.at(p.*, quarter, mirrored, shift);
            if (mirrored) std.mem.reverse(Vec2, &a_pts);
            var b_pts = [_]Vec2{ .{ 5, -past }, .{ 6, 5 }, .{ 4, 5 } };
            for (&b_pts) |*p| p.* = place.at(p.*, quarter, mirrored, shift);
            if (mirrored) std.mem.reverse(Vec2, &b_pts);
            var a = try primitives.polygon(talloc.allocator(), tol, &a_pts, &diag);
            defer a.deinit();
            var b = try primitives.polygon(talloc.allocator(), tol, &b_pts, &diag);
            defer b.deinit();
            for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| {
                errdefer std.debug.print("past {e}, {s}, quarter turns {d}, mirrored {}, moved {any}: {any}\n", .{ past, @tagName(op), quarter, mirrored, shift, diag.first() });
                var made = boolean.boolean(talloc.allocator(), &.{ &a, &b }, op, .{}, &diag) catch |e| {
                    try testing.expectEqual(error.Degenerate, e);
                    // Past the zone the tip is a vertex of one sheet nearer another's side
                    // than the minimum feature size (Leo 2026-12-04, as the 3D booleans)
                    const code = diag.first().?.code;
                    if (code != .at_tolerance) {
                        try testing.expectEqual(.below_feature_size, code);
                        try testing.expect(past > tol.zone);
                    }
                    diag.deinit();
                    diag = Diagnostics.init(talloc.allocator());
                    continue;
                };
                defer made.deinit();
                var report = try check.run(talloc.allocator(), &made, .global);
                defer report.deinit(talloc.allocator());
                try testing.expect(report.ok());
                try testing.expect(past <= tol.zone);
                // The triangle's area in the square (all of it but its tip below the side)
                // The triangle's area in the square: all of it but its tip below the side,
                // to the zone's moves of its corners
                const inside = 5 + past - past * past / 5;
                const want: f64 = switch (op) {
                    .@"union" => 100 + past * past / 5,
                    .difference => 100 - inside,
                    .intersection => inside,
                };
                try testing.expectApproxEqAbs(want, try areaOf(&made), 1e-4);
            }
        };
    }
}

test "sketch booleans: two discs tangent inside, nearly one radius, in place, turned and moved whole, at two zones" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    for ([_]f64{ 1e-5, 1e-6 }) |zone| for ([_][2]f64{ .{ 10, 10.001 }, .{ 1e3, 1e3 + 0.01 }, .{ 1e4, 1e4 + 0.1 } }) |radii| for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| {
        const t = Tolerance.fromZone(zone);
        var base: ?SheetOutcome = null;
        for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for ([_]Vec2{ .{ 0, 0 }, .{ 3e5, 0 }, .{ 0, 3e5 }, .{ 3e5, 3e5 }, .{ 1e6, -1e6 } }) |shift| {
            // Within the scale guard: the zone at least the extent times 1e-12
            if (@max(@abs(shift[0]), @abs(shift[1])) + 2 * radii[1] > zone * 1e12) continue;
            var turned: Vec2 = .{ 0, -1 };
            if (mirrored) turned[0] = -turned[0];
            for (0..quarter) |_| {
                const q: Vec2 = .{ -turned[1], turned[0] };
                turned = q;
            }
            errdefer std.debug.print("radii {any}, zone {e}, {s}, quarter turns {d}, mirrored {}, moved {any}: {f}\n", .{ radii, zone, @tagName(op), quarter, mirrored, shift, &diag });
            var discs: [2]Body = undefined;
            for (radii, &discs, 0..) |r, *disc, i| {
                var drawn = try primitives.circle(talloc.allocator(), t, r, &diag);
                defer drawn.deinit();
                const centre = vec.addScaled2(shift, turned, r);
                disc.* = try moved(&drawn, centre[0], centre[1], &diag);
                errdefer if (i == 1) discs[0].deinit();
            }
            defer for (&discs) |*d| d.deinit();
            const got = try sheetOutcome(&.{ &discs[1], &discs[0] }, op, &diag);
            errdefer std.debug.print("{any} against {any}\n", .{ got, base });
            const small = PI * radii[0] * radii[0];
            const large = PI * radii[1] * radii[1];
            const want: f64 = switch (op) {
                .@"union" => large,
                .difference => large - small,
                .intersection => small,
            };
            try testing.expect(got.made);
            try testing.expectApproxEqAbs(want, got.area, 1e-9 * large);
            if (base) |b| {
                try testing.expectEqual(b.faces, got.faces);
                try testing.expectEqual(b.loops, got.loops);
            } else base = got;
        };
    };
}

test "even-odd fill: a strip about the zone across, its ends cut a hair off its sides, is a sliver refused or a face of its area, never merged into a cycle of no area, turned, mirrored and far, alone and as a hole" {
    // The solids session's find hd (2026-12-04): a flat tetrahedron's section, the strip
    // `HD_STRIP`. The build merged each side with an end into one line from tip to tip,
    // the corners within the zone of it: two edges between the same two vertices, a cycle
    // of no area, told a hole and nested in no face (`NotValid`). The merge keeps the
    // cycle's sense over its half-edges (`cyclePieces`): the strip is a face narrower than
    // the zone, refused (`sliver_face`), or, its corners past the zone of the line, a face
    // of its area. As a hole the merge keeps it a hole, a slit of no area or the strip.
    // The strip's points moved across the line between its tips by each of `HD_ACROSS`,
    // turned by each of `HD_TURNS`, mirrored or not, moved by each of `HD_SHIFTS`: before,
    // the strip alone failed in 48 of the 96 (`NotValid`)
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const tip = HD_STRIP[1];
    const along = vec.normalized2(vec.sub2(HD_STRIP[3], tip)).?;
    const across = vec.perp2(along);
    for (HD_ACROSS) |factor| for (HD_TURNS) |turn| for ([_]bool{ false, true }) |mirrored| for (HD_SHIFTS) |shift| {
        const place = struct {
            fn at(p: Vec2, angle: f64, mirror: bool, by: Vec2) Vec2 {
                const q: Vec2 = if (mirror) .{ -p[0], p[1] } else p;
                return vec.add2(.{ @cos(angle) * q[0] - @sin(angle) * q[1], @sin(angle) * q[0] + @cos(angle) * q[1] }, by);
            }
        };
        var strip: [HD_STRIP.len]Vec2 = undefined;
        for (HD_STRIP, &strip) |p, *q| {
            const d = vec.sub2(p, tip);
            const widened = vec.add2(tip, vec.add2(vec.scale2(along, vec.dot2(d, along)), vec.scale2(across, factor * vec.dot2(d, across))));
            q.* = place.at(widened, turn, mirrored, shift);
        }
        var square: [HD_SQUARE.len]Vec2 = undefined;
        for (HD_SQUARE, &square) |p, *q| q.* = place.at(p, turn, mirrored, shift);
        const own = @abs(@import("../math/area.zig").ofRing(&strip).value);
        var perimeter: f64 = 0;
        for (strip, 0..) |p, k| perimeter += vec.distance2(p, strip[(k + 1) % strip.len]);
        errdefer std.debug.print("across {d}, turned {d}, mirrored {}, moved ({d}, {d}): {any}\n", .{ factor, turn, mirrored, shift[0], shift[1], diag.first() });
        // Alone: a face of its area, or refused a sliver
        if (boolean.evenOdd(talloc.allocator(), tol, &.{&strip}, &diag)) |made| {
            var sheet = made;
            defer sheet.deinit();
            try testing.expect(factor != 1);
            try testing.expectApproxEqAbs(own, try areaOf(&sheet), tol.zone * perimeter);
        } else |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(diagnostics.Code.sliver_face, diag.first().?.code);
        }
        diag.clear();
        // A hole of the square: the square less the strip, the strip a slit at most
        var holed = try boolean.evenOdd(talloc.allocator(), tol, &.{ &square, &strip }, &diag);
        defer holed.deinit();
        try testing.expectApproxEqAbs(12 - own, try areaOf(&holed), tol.zone * perimeter);
    };
}

test "sketch booleans: consecutive arcs merge only onto the circle the overlay welded them to, wherever they lie" {
    // The audit of 2026-12-06, D4: `continues` merged consecutive arcs whose centres and
    // radii were each within the zone, a looser rule than the overlay's weld, so arcs of
    // circles the overlay kept apart were merged onto one and the second's end was left
    // 1.4 zones off it. One circle only when the welded centre and radius are the same.
    // Two arcs head to tail at (1, 0) and the line from the second's end back to the
    // first's start; in place, mirrored in x and y, turned and moved 3e5 out.
    const zone = tol.zone;
    const Place = struct { turn: f64, mirror: ?usize, at: Vec2 };
    const places = [_]Place{
        .{ .turn = 0, .mirror = null, .at = .{ 0, 0 } },
        .{ .turn = 0, .mirror = 0, .at = .{ 0, 0 } },
        .{ .turn = 0, .mirror = 1, .at = .{ 0, 0 } },
        .{ .turn = 0.7, .mirror = null, .at = .{ 0, 0 } },
        .{ .turn = 2.1, .mirror = 0, .at = .{ 3e5, -3e5 } },
    };
    for ([_][2]f64{ ARC_APART, ARC_WELDED }, 0..) |second, w| for (places, 0..) |place, m| {
        errdefer std.debug.print("second arc {d}, placing {d}\n", .{ w, m });
        const c = @cos(place.turn);
        const sn = @sin(place.turn);
        const flip = place.mirror != null;
        const at = struct {
            fn map(pl: Place, co: f64, si: f64, q: Vec2) Vec2 {
                var v = q;
                if (pl.mirror) |k| v[k] = -v[k];
                return .{ pl.at[0] + co * v[0] - si * v[1], pl.at[1] + si * v[0] + co * v[1] };
            }
        };
        const c2: Vec2 = .{ 0, second[0] * zone };
        const r2 = 1 + second[1] * zone;
        const p = at.map(place, c, sn, .{ 0, -1 });
        const q = at.map(place, c, sn, .{ 1, 0 });
        const r = at.map(place, c, sn, .{ 0, c2[1] + r2 });
        const edges = [_]overlay.InputEdge{
            .{ .a = p, .b = q, .arc = .{ .c = at.map(place, c, sn, .{ 0, 0 }), .r = 1, .ccw = !flip } },
            .{ .a = q, .b = r, .arc = .{ .c = at.map(place, c, sn, c2), .r = r2, .ccw = !flip } },
            .{ .a = r, .b = p },
        };
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &.{&edges}, &diag);
        defer sheet.deinit();
        var report = try check.run(talloc.allocator(), &sheet, .global);
        defer report.deinit(talloc.allocator());
        try testing.expect(report.ok());
        // Every edge's ends within the zone of its curve, as the overlay keeps an arc's
        // ends; two circles stay two records, one circle is one (an arc across its seam
        // two edges on it)
        var worst: f64 = 0;
        var first_circle: ?u32 = null;
        var other_circle = false;
        for (sheet.edges.items) |e| {
            if (e.flags.tombstone) continue;
            const curve = sheet.geometry.curve(e.curve);
            worst = @max(worst, vec.distance(curve.eval(e.t0), sheet.point(e.start)), vec.distance(curve.eval(e.t1), sheet.point(e.end)));
            if (e.curve.kind != .circle) continue;
            if (first_circle) |f| {
                if (f != e.curve.index) other_circle = true;
            } else first_circle = e.curve.index;
        }
        errdefer std.debug.print("worst {e}, two circles {}\n", .{ worst, other_circle });
        try testing.expect(worst <= zone);
        try testing.expectEqual(w == 0, other_circle);
    };
}

test "even-odd fill of edges: a rounded square, a square hole wound its way and a disc of two arcs in the hole, by parity, in place and mirrored in x and y" {
    talloc.begin();
    defer talloc.end();
    // `evenOddEdges` directly: the outlines' parity, whichever way each runs. A 4 by 4
    // square, its corners rounded to a half, less a 2 by 2 square wound as the outer one,
    // and a disc of radius a half inside the hole, its two halves arcs
    const r = 0.5;
    const Arc = overlay.Arc;
    const rounded = [_]overlay.InputEdge{
        .{ .a = .{ r, 0 }, .b = .{ 4 - r, 0 } },
        .{ .a = .{ 4 - r, 0 }, .b = .{ 4, r }, .arc = Arc{ .c = .{ 4 - r, r }, .r = r, .ccw = true } },
        .{ .a = .{ 4, r }, .b = .{ 4, 4 - r } },
        .{ .a = .{ 4, 4 - r }, .b = .{ 4 - r, 4 }, .arc = Arc{ .c = .{ 4 - r, 4 - r }, .r = r, .ccw = true } },
        .{ .a = .{ 4 - r, 4 }, .b = .{ r, 4 } },
        .{ .a = .{ r, 4 }, .b = .{ 0, 4 - r }, .arc = Arc{ .c = .{ r, 4 - r }, .r = r, .ccw = true } },
        .{ .a = .{ 0, 4 - r }, .b = .{ 0, r } },
        .{ .a = .{ 0, r }, .b = .{ r, 0 }, .arc = Arc{ .c = .{ r, r }, .r = r, .ccw = true } },
    };
    const hole = [_]overlay.InputEdge{
        .{ .a = .{ 1, 1 }, .b = .{ 3, 1 } }, .{ .a = .{ 3, 1 }, .b = .{ 3, 3 } },
        .{ .a = .{ 3, 3 }, .b = .{ 1, 3 } }, .{ .a = .{ 1, 3 }, .b = .{ 1, 1 } },
    };
    const disc = [_]overlay.InputEdge{
        .{ .a = .{ 1.5, 2 }, .b = .{ 2.5, 2 }, .arc = Arc{ .c = .{ 2, 2 }, .r = r, .ccw = false } },
        .{ .a = .{ 2.5, 2 }, .b = .{ 1.5, 2 }, .arc = Arc{ .c = .{ 2, 2 }, .r = r, .ccw = false } },
    };
    const want = 16 - (4 - PI) * r * r - 4 + PI * r * r;
    for ([_]?usize{ null, 0, 1 }) |axis| {
        errdefer std.debug.print("mirrored in {any}\n", .{axis});
        var outlines: [3][8]overlay.InputEdge = undefined;
        const given = [3][]const overlay.InputEdge{ &rounded, &hole, &disc };
        var slices: [3][]const overlay.InputEdge = undefined;
        for (given, &outlines, &slices) |outline, *out, *slice| {
            for (outline, out[0..outline.len]) |e, *m| {
                m.* = e;
                if (axis) |k| {
                    m.a[k] = -m.a[k];
                    m.b[k] = -m.b[k];
                    if (m.arc) |*arc| {
                        arc.c[k] = -arc.c[k];
                        arc.ccw = !arc.ccw;
                    }
                }
            }
            slice.* = out[0..outline.len];
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &slices, &diag);
        defer sheet.deinit();
        try testing.expectApproxEqAbs(want, try areaOf(&sheet), 1e-9);
        // Two faces: the rounded square less the hole, and the disc
        try testing.expectEqual(@as(usize, 2), sheet.counts().faces);
    }
}

test "sketch booleans: a coordinate past the welder's grid is refused too_large_for_tolerance, and more sheets than the overlay numbers limit_exceeded" {
    talloc.begin();
    defer talloc.end();
    // The overlay's `OutOfRange`, through the sketch's errors (`mapError`): a square 1e20 out
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    const far = [_]overlay.InputEdge{
        .{ .a = .{ 1e20, 0 }, .b = .{ 1e20 + 1e5, 0 } },     .{ .a = .{ 1e20 + 1e5, 0 }, .b = .{ 1e20 + 1e5, 1e5 } },
        .{ .a = .{ 1e20 + 1e5, 1e5 }, .b = .{ 1e20, 1e5 } }, .{ .a = .{ 1e20, 1e5 }, .b = .{ 1e20, 0 } },
    };
    try testing.expectError(error.InvalidInput, boolean.evenOddEdges(talloc.allocator(), tol, &.{&far}, &diag));
    try testing.expectEqual(diagnostics.Code.too_large_for_tolerance, diag.first().?.code);
    // `MAX_INPUTS` sheets and one more (one empty sheet each time): `TooMany`
    diag.clear();
    var empty = Body.empty(talloc.allocator(), tol);
    defer empty.deinit();
    empty.kind = .sheet;
    const sheets = try talloc.allocator().alloc(*const Body, overlay.MAX_INPUTS + 1);
    defer talloc.allocator().free(sheets);
    @memset(sheets, &empty);
    try testing.expectError(error.LimitExceeded, boolean.boolean(talloc.allocator(), sheets, .@"union", .{}, &diag));
    try testing.expectEqual(diagnostics.Code.limit_exceeded, diag.first().?.code);
}
