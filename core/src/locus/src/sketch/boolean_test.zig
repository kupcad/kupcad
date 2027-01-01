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
const canonical = @import("../geometry/canonical.zig");
const tessellate = @import("../mesh/tessellate.zig");
const test_helpers = @import("../test_helpers.zig");
const oracle = @import("../boolean/oracle_test.zig");
const sweep = @import("../construct/sweep.zig");
const section = @import("../boolean/section.zig");
const areaOf = test_helpers.areaOf;
const expectCounts = test_helpers.expectCounts;
const Vec2 = vec.Vec2;

const tol = Tolerance.fromZone(1e-5);
const PI = std.math.pi;
/// The last of the points along the curved side of the shallow-curve test.
const LAST_ALONG: usize = 40;
/// The discs of nearly one circle (find rb): their radii, their centres' distances in zones,
/// their radii's difference as a share of that distance, their line's turns (none straight up
/// or down, where two equal ones of 1e4 are refused, no plane's map: a find of its own), and how
/// near their closed form an area comes, over the radius times the zone: a vertex welded or
/// left out within the tolerance moves the outline by up to it.
const NEAR_RADII = [_]f64{ 1, 50, 1e4, 1e5 };
const NEAR_APART = [_]f64{ 3, 40, 1000 };
const NEAR_SHARES = [_]f64{ 0, 0.5, -0.8 };
const NEAR_TURNS = [_]f64{ 0, 0.7, 2.4, PI, 4 };
const NEAR_CLOSE: f64 = 2;
/// How many of them are refused below the minimum feature size on each radius.
const NEAR_REFUSED: usize = 25;
/// The bars a small disc cuts across their side (find rb): their lengths, the discs' radii and
/// how deep the side lies in the disc, over its radius; and the turns of them all.
const BAR_LENGTHS = [_]f64{ 10, 1e4, 1e6 };
const BAR_DISCS = [_]f64{ 1e-2, 0.1, 1 };
const BAR_DEPTHS = [_]f64{ -0.6, 0, 0.5 };
const BAR_TURNS = 8;
/// Discs whose arcs a narrow strip cuts in pieces of a sweep below any angular slack: the
/// radius and the strip's width, the piece's sweep their quotient (5e-10, 5e-11, 5e-10 rad).
const WIDE_DISCS = [_][2]f64{ .{ 1e5, 5e-5 }, .{ 1e6, 5e-5 }, .{ 1e6, 5e-4 } };
/// How far the disc and the strip are moved along x together.
const WIDE_SHIFTS = [_]f64{ 0, 3e5 };
/// How close the moved faces' areas come to the closed form, by the measure's own rounding.
const WIDE_MOVED_CLOSE: f64 = 1e-3;
/// How far the strip reaches either side of the disc's top.
const STRIP_REACH: f64 = 1;
/// The square and the triangle of the band test of a vertex of one sheet the minimum
/// feature size from another's side (`Overlay.nearAcrossInputs`): the triangle's tip under
/// the square's bottom side, apart from it.
const NEAR_SQUARE = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
const NEAR_TIP_X: f64 = 5;
const NEAR_BASE = [2]Vec2{ .{ 6, -5 }, .{ 4, -5 } };
/// The band tests' nudges of a measure at its limit, inside D27's band at the sheets' size
/// (64 ulps of 8 to 16: 1.1e-13 to 2.3e-13) in place, each on its own side read exactly.
const BAND_NUDGES = [_]f64{ -5e-15, 0, 5e-15 };
/// The band tests' placements: quarter turns, mirrored in x or not, moved out by each.
const BAND_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, 0 }, .{ 0, 3e5 }, .{ 3e5, -3e5 } };
/// The size the band family's tip lies at in place (its larger coordinate), and past the
/// largest any band placement moves a coordinate to: the bands, in place and far out.
const BAND_TIP_SIZE: f64 = NEAR_TIP_X;
const BAND_FARTHEST: f64 = 6e5;
/// The test of a triangle's tip outside a disc's circle (`Overlay.onCircle`): the tip's
/// angle on the unit circle, the triangle's reach out from it and half-width there, and its
/// distance outside the circle in zones: within the zone, at it less 1e-11 of it, at it,
/// past it by as much, and clearly past it (cut, at the zone to rounding in every
/// placement, a vertex near the circle refused below the minimum feature size).
const RIM_ANGLE: f64 = 0.7;
const RIM_REACH: f64 = 1;
const RIM_HALF_WIDTH: f64 = 0.3;
const RIM_ZONES = [_]f64{ 0.99, 1 - 1e-11, 1, 1 + 1e-11, 1.01 };
/// Where the rim test puts the sheets: in place and moved out by each, turned a quarter or
/// not, mirrored in x or not.
const RIM_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 1e3, 2e3 }, .{ 3e5, -3e5 } };
/// The test of a lens between a square's top and a unit disc's bottom dipping under it
/// (`Overlay.withinZone`): the square, the turn the disc's seams are given (off the
/// square's top), and how far the disc dips, in zones, as `RIM_ZONES` (one edge, at the
/// zone to rounding in every placement, a lens).
const DIP_SQUARE = [_]Vec2{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 0 }, .{ -1, 0 } };
const DIP_SEAM_TURN: f64 = 1;
/// The test of a seam deciding nothing (`topology/smooth.zig`): a triangle's tip this many zones
/// above a unit disc's seam (its circle's +x point, where the build splits an arc, D7),
/// between the zone and twice it (the minimum feature size), the triangle running out
/// `RIM_REACH` from it `RIM_HALF_WIDTH` either side; the disc's own seams turned by each
/// of `SEAM_TURNS` first, so the build's seam and the disc's halves' ends part.
const SEAM_TIP_ZONES = [_]f64{ 1.01, 1.5, 1.99 };
const SEAM_TURNS = [_]f64{ 0, PI / 2.0 };
/// The test of an arc's ends about the seam (`topology/smooth.zig`, `Builder.seamVertex`): how
/// many zones before and after the seam of a unit circle its ends lie, along it: within
/// the zone of the seam (the build takes the end as on it, no seam vertex) or past it (a
/// seam vertex the zone or less from an end), the arc longer than twice the zone, each
/// made; and an arc 1.5 zones long across the seam, refused `edge_too_short`.
const SEAM_ENDS = [_][2]f64{ .{ 0.9, 1.15 }, .{ 0.5, 1.6 }, .{ 1.1, 1.0 }, .{ 1.0, 1.1 }, .{ 0.75, 0.75 } };
/// Where the rest of that outline runs, from the arc's end: out to the point opposite
/// the seam twice the radius from the centre, and back.
const SEAM_FAR: f64 = 2;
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

/// The sides of the tests of a cycle's pieces merged whatever its start (audit W, W1):
/// six pieces 1 apart along x, their points off the line by these many zones, under a top
/// 5 up. The audit's (every point within 0.9 zones of the line between the side's ends,
/// one edge; merged from the first half-edge, two at some starts and mirrored); one bowed
/// past the zone in its middle; a parabola, its sagitta over two pieces 0.6 zones and
/// over three 1.2 (three edges, one way only).
const WAVY_SIDES = [_][7]f64{
    .{ 0, 0.3, -0.9, -0.3, -0.9, 0, 0 },
    .{ 0, 0.5, 1.4, 1.5, 0.9, 0.2, 0 },
    .{ 0, 0.6, 2.4, 5.4, 9.6, 15, 21.6 },
};
/// How many edges each side's sheet keeps: the side's edges and the top's three.
const WAVY_EDGES = [_]usize{ 4, 5, 6 };
/// The tests of a cycle with no vertex a run cannot pass (`chain_runs.decideClosed`): a
/// polygon of `FINE_POINTS` points on the unit circle, every vertex 0.49 zones off the
/// chord between its neighbours and 0.99 off the chord of three pieces about it (three
/// pieces one edge, four not). Each point's angle moved by `FINE_JITTER`s of a step times
/// the sine of seven times its number: exactly regular, the ways of 667 edges (merged
/// from the first half-edge, the count) are as near as each other to rounding and share
/// no vertex, so no middle can be taken (the polygon is its own turn by a step, and 667
/// points cannot be: no sheet of 667 edges is the same whatever point it starts at):
/// refused alike; jittered 0.3, one way is fewest and nearest, 859 edges; jittered 0.2,
/// ways as few lie as near their lines to the rounding at the largest coordinate the
/// tolerance takes (`runs.Stray.tiesWith`) and their middles do not hold the pieces:
/// refused alike. At this placement's band, 0.2 made 859 edges in place and was refused
/// 1e3 out and farther (find ik's rule, 2026-12-09). In place and 3e6 out
/// (`FINE_SHIFTS`).
const FINE_POINTS: usize = 2000;
const FINE_JITTER = [_]f64{ 0, 0.3, 0.2 };
const FINE_EDGES = [_]?usize{ null, 859, null };
const FINE_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e6, -1e6 } };
const FINE_STARTS = [_]usize{ 0, 333, 1001 };
/// A side two sketches share, by its length and how far each bows it, in zones to one side:
/// each on a circle inside the scale guard, and their mean's past it, flat to rounding or well
/// inside it.
const BOWED_LENGTHS = [_]f64{ 6, 9, 12 };
const BOWED_SIDES = [_][2]f64{ .{ 0.5, -0.41 }, .{ 0.45, -0.5 }, .{ -0.55, 0.42 }, .{ 0.5, -0.48 }, .{ 0.6, 0.5 } };
/// Such a side of two sketches or three, in place or at `at`, and how many zones the arc it is
/// drawn as bows: one of theirs, that nearest the middle of the least and the greatest, of two as
/// near the one bowing farther. Never a circle none of them has, which the scale guard could
/// refuse where it took each of theirs: the last two were (the review of find rh). In the turns
/// (`diagonal`) where the guard takes one that reaches 1.07e7 from the origin.
const BOWED_CASES = [_]struct { long: f64, bows: []const f64, at: Vec2 = .{ 0, 0 }, diagonal: bool = false, drawn: f64 }{
    .{ .long = 6.03, .bows = &.{ 0.6, -0.35 }, .drawn = 0.6 },
    .{ .long = 2, .bows = &.{ 0.6, -0.35 }, .at = .{ 8e6, 0 }, .drawn = 0.6 },
    .{ .long = 2, .bows = &.{ 0.6, -0.35 }, .at = .{ 6.8e6, -6.8e6 }, .drawn = 0.6 },
    .{ .long = 17.9711, .bows = &.{ -0.7531, -0.8905, -0.7292 }, .diagonal = true, .drawn = -0.7531 },
    .{ .long = 2, .bows = &.{ -0.7531, -0.8905, -0.7292 }, .at = .{ 7e6, 7e6 }, .drawn = -0.7531 },
    .{ .long = 10.863, .bows = &.{ 1.05, 0.3, -0.6 }, .drawn = 0.3 },
    .{ .long = 10.863, .bows = &.{ 1, 0.3, -0.55 }, .drawn = 0.3 },
};

/// The tests of an offset's corners whose offsets' ends lie within the zone, no join
/// (audit W, W6): a 10 × 10 square whose bottom side bends 3 zones down at its middle (a
/// turn of 1.2e-5 rad: ends 6e-6 apart offset by 0.5), and with a piece of 5 zones there,
/// bending on 1 zone down or 0.5 zones up over 3 (each turn a corner of no join).
const BENT_SIDES = [_][]const Vec2{
    &.{ .{ 0, 0 }, .{ 5, -3e-5 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } },
    &.{ .{ 0, 0 }, .{ 5, -3e-5 }, .{ 5.00005, -3.1e-5 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } },
    &.{ .{ 0, 0 }, .{ 5, -3e-5 }, .{ 5.00003, -3.5e-5 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } },
};
const BENT_DELTAS = [_]f64{ 0.5, -0.5 };
/// How near the bent sheets' offsets' areas come, started anywhere and mirrored: their
/// rounding (a side merged otherwise moves it by its length times the zone, 5e-5).
const BENT_SAME_AREA: f64 = 1e-9;
/// The tests of two ways of merging tied to rounding, taken to their middle (Leo,
/// 2026-12-07): a tent on a box, its ridge `TENT_RISE` zones up between two points
/// `TENT_WIDTHS` apart, each within the zone of the line from the far corner past the
/// other (mirror images: the ways keep one ridge point or the other, as near their lines
/// as each other), the ridge as a whole not; two such tents side by side (two ties
/// adjacent); and a box above the tent's ridge, its corner 2.5 zones over the middle (a
/// feature near the tie).
const TENT_WIDTHS = [_]f64{ 1.5e-5, 1e-3, 0.1 };
const TENT_RISE: f64 = 1.5;
const TENT_KINDS = [_]enum { one, two, near }{ .one, .two, .near };
/// Each kind's edges: the box's three and the tent's two sides to its ridge's middle; two
/// tents, four and the point between; the box above united, its four more.
const TENT_EDGES = [_]usize{ 5, 7, 9 };
/// Shapes bevelled or capped square 1.5 zones out (find ig's bevel): a corner turning 60°
/// has its join's ends 0.75 zones from the other side's offset line, mirror images, a
/// tie; one turning 120° 2.25 zones, none. A trapezoid, its top corners tied; a regular
/// hexagon, every corner tied, the two best ways (every corner's first end kept, or
/// every last) sharing no vertex to decide the cycle from, their ends paired by which middles
/// hold the pieces between (`chain_runs.Rounds`). Each keeps six edges: the trapezoid grown its
/// base's two bevels or caps, and its sides to the middles.
const CORNER_GROWTH: f64 = 1.5e-5;
const CORNER_EDGES: usize = 6;
const TRAPEZOID = [_]Vec2{ .{ -2, 0 }, .{ 2, 0 }, .{ 1, 1.7320508075688772 }, .{ -1, 1.7320508075688772 } };
const HEXAGON = [_]Vec2{ .{ 1, 0 }, .{ 0.5, 0.8660254037844386 }, .{ -0.5, 0.8660254037844386 }, .{ -1, 0 }, .{ -0.5, -0.8660254037844386 }, .{ 0.5, -0.8660254037844386 } };
const CORNER_SHAPES = [_][]const Vec2{ &TRAPEZOID, &HEXAGON };
/// How near the ties' sheets' areas come in every frame: the rounding of a move 3e5 out
/// and back over their outlines.
const TIE_SAME_AREA: f64 = 1e-8;
/// Where the wavy outline is moved, after its quarter turns and mirror.
const WAVY_SHIFTS = [_]Vec2{ .{ 0, 0 }, .{ 3e5, -2e5 } };

/// The wavy outline of `side`, started at its point `start`, run backwards when
/// `reversed`, mirrored in x when `mirrored`, turned `quarter` quarter turns (exactly) and
/// moved by `shift`.
fn wavyOutline(side: [7]f64, start: usize, reversed: bool, mirrored: bool, quarter: usize, shift: Vec2) [9]Vec2 {
    var base: [9]Vec2 = undefined;
    for (side, 0..) |off, k| base[k] = .{ @floatFromInt(k), off * tol.zone };
    base[7] = .{ 6, 5 };
    base[8] = .{ 0, 5 };
    var out: [9]Vec2 = undefined;
    for (&out, 0..) |*p, i| {
        var q = base[if (reversed) (start + base.len - i) % base.len else (start + i) % base.len];
        if (mirrored) q[0] = -q[0];
        for (0..quarter) |_| {
            const was = q;
            q = .{ -was[1], was[0] };
        }
        p.* = .{ q[0] + shift[0], q[1] + shift[1] };
    }
    return out;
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

/// How the boolean of `sheets` ended, and ended alike with them reordered
/// (`oracle.expectReorderedEnded`).
fn sheetOutcome(sheets: []const *const Body, op: boolean.Op, diag: *Diagnostics) !SheetOutcome {
    const mark = diag.findings.items.len;
    var ended = boolean.boolean(talloc.allocator(), sheets, op, .{}, diag);
    defer if (ended) |*m| m.deinit() else |_| {};
    try oracle.expectReorderedEnded(sheets, .{ .boolean = op }, &ended, diag, mark);
    const made = ended catch |e| {
        if (e == error.OutOfMemory) return e;
        return .{ .made = false };
    };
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

test "sketch booleans: a triangle's tip the zone outside a disc's circle to rounding is refused at the zone to rounding, within it cut there, past it refused below the minimum feature size, in place, turned, mirrored and moved whole (the audit of tolerance semantics)" {
    // By the plain comparison of the tip's distance from the circle with the zone, the tip
    // 1e-11 of a zone inside it was cut onto the arc and the union made in place, and 1e3
    // or 3e5 out, its distance a rounding past the zone there, it was a vertex near the
    // circle meeting nothing, refused below the feature size; a tip near a line was
    // refused at the zone to rounding in every placement (`onLine`)
    talloc.begin();
    defer talloc.end();
    const out: Vec2 = .{ @cos(RIM_ANGLE), @sin(RIM_ANGLE) };
    const across: Vec2 = .{ -out[1], out[0] };
    for (RIM_ZONES) |zones| {
        const tip = vec.scale2(out, 1 + zones * tol.zone);
        const base = vec.add2(tip, vec.scale2(out, RIM_REACH));
        const triangle = [_]Vec2{ tip, vec.addScaled2(base, across, -RIM_HALF_WIDTH), vec.addScaled2(base, across, RIM_HALF_WIDTH) };
        var area: ?f64 = null;
        for (RIM_SHIFTS) |shift| for ([_]bool{ false, true }) |turned| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("{d} zones, moved {any}, turned {}, mirrored {}\n", .{ zones, shift, turned, mirrored });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const turn = if (turned) mat.Affine.rotate(vec.Z3, PI / 2.0) else mat.Affine.identity;
            const mirror = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.identity;
            const move = mat.Affine.translate(.{ shift[0], shift[1], 0 }).compose(&turn.compose(&mirror));
            var disc0 = try primitives.circle(talloc.allocator(), tol, 1, &diag);
            defer disc0.deinit();
            var triangle0 = try primitives.polygon(talloc.allocator(), tol, &triangle, &diag);
            defer triangle0.deinit();
            var disc = try transform.transform(talloc.allocator(), &disc0, &move, .{}, &diag);
            defer disc.deinit();
            var tri = try transform.transform(talloc.allocator(), &triangle0, &move, .{}, &diag);
            defer tri.deinit();
            const made = boolean.boolean(talloc.allocator(), &.{ &disc, &tri }, .@"union", .{}, &diag);
            if (zones > 1.001) {
                try testing.expectError(error.Degenerate, made);
                try testing.expectEqual(.below_feature_size, diag.first().?.code);
                continue;
            }
            if (zones > 0.999) {
                try testing.expectError(error.Degenerate, made);
                try testing.expectEqual(.at_tolerance, diag.first().?.code);
                continue;
            }
            var sheet = try made;
            defer sheet.deinit();
            var report = try check.run(talloc.allocator(), &sheet, .global);
            defer report.deinit(talloc.allocator());
            try testing.expect(report.ok());
            const a = try areaOf(&sheet);
            if (area) |want| try testing.expectApproxEqRel(want, a, 1e-9) else area = a;
        };
    }
}

test "sketch booleans: a disc's bottom dipping the zone under a square's top to rounding is refused at the zone to rounding, within it one edge with the top, past it a lens below the feature size refused, in place, turned, mirrored and moved whole (the audit of tolerance semantics)" {
    // By the plain comparison of the two edges' bulges over their chord with the zone,
    // the lens between the square's top and the disc's bottom, the disc dipping the zone
    // under it, was no region in place, the difference the whole square, and moved 3e5
    // out a lens of 6e-8 taken from the square. Past the zone the lens is a feature of
    // the two sheets within twice the zone of each other away from where they meet, the
    // disc's bottom turning 1.01 zones under the top between the two crossings: refused
    // below the minimum feature size (`Overlay.nearAcrossInputs`), as a vertex that near
    // an edge of the other sheet is (Leo approved the change of this expectation from a
    // lens taken, 2026-12-10; find is)
    talloc.begin();
    defer talloc.end();
    for (RIM_ZONES) |zones| {
        const dip = zones * tol.zone;
        var area: ?f64 = null;
        for (RIM_SHIFTS) |shift| for ([_]bool{ false, true }) |turned| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("{d} zones, moved {any}, turned {}, mirrored {}\n", .{ zones, shift, turned, mirrored });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const turn = if (turned) mat.Affine.rotate(vec.Z3, PI / 2.0) else mat.Affine.identity;
            const mirror = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.identity;
            const move = mat.Affine.translate(.{ shift[0], shift[1], 0 }).compose(&turn.compose(&mirror));
            const place_disc = move.compose(&mat.Affine.translate(.{ 0, 1 - dip, 0 }).compose(&mat.Affine.rotate(vec.Z3, DIP_SEAM_TURN)));
            var square0 = try primitives.polygon(talloc.allocator(), tol, &DIP_SQUARE, &diag);
            defer square0.deinit();
            var disc0 = try primitives.circle(talloc.allocator(), tol, 1, &diag);
            defer disc0.deinit();
            var square = try transform.transform(talloc.allocator(), &square0, &move, .{}, &diag);
            defer square.deinit();
            var disc = try transform.transform(talloc.allocator(), &disc0, &place_disc, .{}, &diag);
            defer disc.deinit();
            const made = boolean.boolean(talloc.allocator(), &.{ &square, &disc }, .difference, .{}, &diag);
            if (zones > 0.999 and zones < 1.001) {
                try testing.expectError(error.Degenerate, made);
                try testing.expectEqual(.at_tolerance, diag.first().?.code);
                continue;
            }
            if (zones > 1) {
                try testing.expectError(error.Degenerate, made);
                try testing.expectEqual(.below_feature_size, diag.first().?.code);
                continue;
            }
            var sheet = try made;
            defer sheet.deinit();
            var report = try check.run(talloc.allocator(), &sheet, .global);
            defer report.deinit(talloc.allocator());
            try testing.expect(report.ok());
            const a = try areaOf(&sheet);
            // Within the zone the lens is no region: the square whole
            if (zones < 1) try testing.expectApproxEqRel(@as(f64, 2), a, 1e-12);
            if (area) |want| try testing.expectApproxEqRel(want, a, 1e-12) else area = a;
        };
    }
}

test "sketch booleans: a triangle's tip between one and two zones from a disc's seam is united alike in place, turned, mirrored and moved whole, the seam deciding nothing (Leo 2026-12-10)" {
    // The build splits the union's arc at its circle's +x point (D7), a vertex the tip's
    // height from the tip: taken for a feature, the edge between was refused
    // `edge_too_short` in place, mirrored in y and 3e5 out, and made mirrored in x and
    // turned 0.3, where the seam lay by the circle's other side
    talloc.begin();
    defer talloc.end();
    for (SEAM_TURNS) |seam_turn| for (SEAM_TIP_ZONES) |zones| {
        const d = zones * tol.zone;
        const triangle = [_]Vec2{ .{ 1, d }, .{ 1 + RIM_REACH, d - RIM_HALF_WIDTH }, .{ 1 + RIM_REACH, d + RIM_HALF_WIDTH } };
        var area: ?f64 = null;
        for (RIM_SHIFTS) |shift| for ([_]f64{ 0, PI / 2.0, 0.3 }) |turn_by| for ([_]?vec.Vec3{ null, vec.X3, vec.Y3 }) |mirror_in| {
            errdefer std.debug.print("seams turned {d}, {d} zones, moved {any}, turned {d}, mirrored in {any}\n", .{ seam_turn, zones, shift, turn_by, mirror_in });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const mirror = if (mirror_in) |n| mat.Affine.mirror(n) else mat.Affine.identity;
            const move = mat.Affine.translate(.{ shift[0], shift[1], 0 }).compose(&mat.Affine.rotate(vec.Z3, turn_by).compose(&mirror));
            const place_disc = move.compose(&mat.Affine.rotate(vec.Z3, seam_turn));
            var disc0 = try primitives.circle(talloc.allocator(), tol, 1, &diag);
            defer disc0.deinit();
            var triangle0 = try primitives.polygon(talloc.allocator(), tol, &triangle, &diag);
            defer triangle0.deinit();
            var disc = try transform.transform(talloc.allocator(), &disc0, &place_disc, .{}, &diag);
            defer disc.deinit();
            var tri = try transform.transform(talloc.allocator(), &triangle0, &move, .{}, &diag);
            defer tri.deinit();
            var sheet = try boolean.boolean(talloc.allocator(), &.{ &disc, &tri }, .@"union", .{}, &diag);
            defer sheet.deinit();
            var report = try check.run(talloc.allocator(), &sheet, .global);
            defer report.deinit(talloc.allocator());
            try testing.expect(report.ok());
            const a = try areaOf(&sheet);
            if (area) |want| try testing.expectApproxEqRel(want, a, 1e-9) else area = a;
        };
    };
}

test "even-odd fill of edges: an arc whose ends lie about its circle's seam is measured between its ends, made or refused alike in place, turned, mirrored and moved whole (Leo 2026-12-10)" {
    // The build took an end within the zone of the seam as on it, and the length rule then
    // measured the arc from the seam: 2.05e-5 between its ends, 1.15e-5 from the seam,
    // refused `edge_too_short` where the seam lay there and made turned 0.5; and a seam
    // vertex the zone to rounding from an end was refused `at_tolerance` by the interner
    talloc.begin();
    defer talloc.end();
    const overlay_mod = @import("overlay.zig");
    for (SEAM_ENDS) |ends| {
        const before = ends[0] * tol.zone;
        const after = ends[1] * tol.zone;
        const made = before + after > 2 * tol.zone;
        for (RIM_SHIFTS) |shift| for ([_]f64{ 0, 0.5, PI / 2.0 }) |turn_by| for ([_]bool{ false, true }) |mirrored| {
            errdefer std.debug.print("ends {any} zones about the seam, moved {any}, turned {d}, mirrored {}\n", .{ ends, shift, turn_by, mirrored });
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            const mirror = if (mirrored) mat.Affine.mirror(vec.X3) else mat.Affine.identity;
            const move = mat.Affine.translate(.{ shift[0], shift[1], 0 }).compose(&mat.Affine.rotate(vec.Z3, turn_by).compose(&mirror));
            const at = struct {
                fn point(m: *const mat.Affine, p: Vec2) Vec2 {
                    const q = m.point(.{ p[0], p[1], 0 });
                    return .{ q[0], q[1] };
                }
            };
            const a = at.point(&move, .{ @cos(-before), @sin(-before) });
            const b = at.point(&move, .{ @cos(after), @sin(after) });
            const far = at.point(&move, .{ -SEAM_FAR, 0 });
            const outline = [_]overlay_mod.InputEdge{
                .{ .a = a, .b = b, .arc = .{ .c = at.point(&move, .{ 0, 0 }), .r = 1, .ccw = !mirrored } },
                .{ .a = b, .b = far },
                .{ .a = far, .b = a },
            };
            const sheet = boolean.evenOddEdges(talloc.allocator(), tol, &.{&outline}, &diag);
            if (!made) {
                try testing.expectError(error.Degenerate, sheet);
                try testing.expectEqual(.edge_too_short, diag.first().?.code);
                continue;
            }
            var body = try sheet;
            defer body.deinit();
            var report = try check.run(talloc.allocator(), &body, .global);
            defer report.deinit(talloc.allocator());
            try testing.expect(report.ok());
        };
    }
}

test "sketch booleans: two discs tangent inside, nearly one radius, in place, turned and moved whole, at two zones" {
    talloc.begin();
    defer talloc.end();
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
        // A hole of the square: the square less the strip, or refused where the strip's two sides
        // are one line, a slit no sweep takes (find qd)
        if (boolean.evenOdd(talloc.allocator(), tol, &.{ &square, &strip }, &diag)) |made| {
            var holed = made;
            defer holed.deinit();
            try testing.expect(factor != 1);
            try testing.expectApproxEqAbs(12 - own, try areaOf(&holed), tol.zone * perimeter);
        } else |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
        }
        diag.clear();
    };
}

/// Find strip6111's four loops, each arc of the circle of `STRIP_RADIUS` about the origin: a strip 1.1
/// zones across where one's arc ends off the circle, beside another's on it.
const STRIP_RADIUS = 0.0000389719965157381;
const StripEdge = struct { a: Vec2, b: Vec2, arc: bool = false };
const STRIP_LOOPS = [_][]const StripEdge{
    &.{
        .{ .a = .{ -0.000010816754615537703, -0.000042251177875493156 }, .b = .{ -0.00003470518187656601, -0.000020297078368750463 }, .arc = true },
        .{ .a = .{ -0.00003470518187656601, -0.000020297078368750463 }, .b = .{ -0.0013973558699793744, 0.0011543459323926464 } },
        .{ .a = .{ -0.0013973558699793744, 0.0011543459323926464 }, .b = .{ -0.000010816754615537703, -0.000042251177875493156 } },
    },
    &.{
        .{ .a = .{ -0.000017447586226972138, -0.00003484821727542278 }, .b = .{ -0.000017579060111460327, -0.000034782080990365815 }, .arc = true },
        .{ .a = .{ -0.00001596635442942977, -0.000035551259311823695 }, .b = .{ -0.00001862762924695275, -0.000034232208017164956 }, .arc = true },
        .{ .a = .{ -0.00001862762924695275, -0.000034232208017164956 }, .b = .{ 0.0006443828545885402, 0.00015405293210816963 } },
        .{ .a = .{ 0.0006443828545885402, 0.00015405293210816963 }, .b = .{ -0.000017447586226972138, -0.00003484821727542278 } },
    },
    &.{
        .{ .a = .{ -0.00003537591855904667, 0.00001385717312579889 }, .b = .{ 0.00003984250439399702, -0.0000304308931867964 }, .arc = true },
        .{ .a = .{ 0.00003984250439399702, -0.0000304308931867964 }, .b = .{ 0.0014448021119491585, 0.0012476596006538762 } },
        .{ .a = .{ 0.0014448021119491585, 0.0012476596006538762 }, .b = .{ -0.00003537591855904667, 0.00001385717312579889 } },
    },
    &.{
        .{ .a = .{ 0.000004600766273826068, 0.00003869947625118882 }, .b = .{ 0.000018131513502102042, -0.00003449731483095161 }, .arc = true },
        .{ .a = .{ 0.000018637121690601536, -0.000034226805394491795 }, .b = .{ -0.00004171470710902749, -0.00001553531159404615 }, .arc = true },
        .{ .a = .{ -0.00004171470710902749, -0.00001553531159404615 }, .b = .{ -0.0008899823764068098, -0.0009095268268595138 } },
        .{ .a = .{ -0.0008899823764068098, -0.0009095268268595138 }, .b = .{ 0.000004600766273826068, 0.00003869947625118882 } },
    },
};
/// The disc's segment and the ring's sector of the test after it: the angles each runs over, and how
/// far apart their circles are, in zones.
const ARCS_INNER = [2]f64{ 0.3, 1.1 };
const ARCS_OUTER = [2]f64{ 0.5, 2 };
const ARCS_APART = [_]f64{ 0, 0.5, 0.9, 3 };

/// The blocks of the test below, find qd's: the lower's top and the upper's bottom run along each
/// other for 0.8, up to 1.07 zones apart, each through a middle corner within the zone of its line.
const QD_LOWER = [_]Vec2{ .{ 0, 0 }, .{ -0.00000245, 0.59999829 }, .{ -0.49999965, 0.59999732 }, .{ -1.00000331, 0.59999851 }, .{ -1.00000336, -0.00000298 } };
const QD_UPPER = [_]Vec2{ .{ 0.19999683, 1.19999666 }, .{ -0.79999917, 1.19999742 }, .{ -0.80000091, 0.60000801 }, .{ -0.30000229, 0.60000824 }, .{ 0.19999675, 0.60000492 } };
/// A kite apart from both, a corner of it half a zone off the side it is merged into: no width of the
/// strip's.
const QD_APART = [_]Vec2{ .{ 5, 5 }, .{ 6, 4.999995 }, .{ 7, 5 }, .{ 6, 6 } };

test "sketch booleans: a sheet whose boundary would run one edge both ways, the sides of a strip merged onto one line, is refused, and made with the strip wider, in every frame and whichever is listed first (find qd)" {
    // Made, its rules calling it sound: two faces with an edge between them, or one with a slit in
    // it, and every sweep of it refused as `edge_coedge_count`
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 0, 1.5 }) |wider| for ([_]f64{ 0, 0.3, PI / 2.0, 2.1 }) |turn| for ([_]f64{ 1, -1 }) |mirror| for ([_]Vec2{ .{ 0, 0 }, .{ 3e3, -2e3 } }) |shift| for ([_]bool{ false, true }) |swapped| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones wider, turned {d}, mirrored {d}, at {any}, swapped {}: {f}\n", .{ wider, turn, mirror, shift, swapped, diag });
        var lower = QD_LOWER;
        var upper = QD_UPPER;
        var apart = QD_APART;
        for (&upper) |*p| p[1] += wider * tol.zone;
        for ([_][]Vec2{ &lower, &upper, &apart }) |loop| for (loop) |*p| {
            const q: Vec2 = .{ mirror * p[0], p[1] };
            p.* = vec.add2(.{ @cos(turn) * q[0] - @sin(turn) * q[1], @sin(turn) * q[0] + @cos(turn) * q[1] }, shift);
        };
        const loops: [3][]const Vec2 = if (swapped) .{ &upper, &apart, &lower } else .{ &lower, &upper, &apart };
        if (boolean.evenOdd(talloc.allocator(), tol, &loops, &diag)) |made| {
            var sheet = made;
            defer sheet.deinit();
            try testing.expect(wider > 0);
            try testing.expectEqual(3, sheet.counts().faces);
            for (sheet.edges.items) |e| try testing.expect(e.flags.tombstone or sheet.coedge(e.coedge).partner == .none);
        } else |err| {
            try testing.expectEqual(0, wider);
            try testing.expectEqual(error.Degenerate, err);
            const finding = diag.first().?;
            try testing.expectEqual(diagnostics.Code.below_feature_size, finding.code);
            try testing.expect(finding.measured > 0 and finding.measured < finding.threshold);
        }
    };
}

test "sketch booleans: a sheet whose boundary would run one stretch of a circle both ways, an arc ending off its circle beside another of it, is refused in every frame and whichever edge is listed first (find strip6111)" {
    // Made, with the two arcs as two edges, its rules calling it sound, and so the solid swept from it
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 0, 0.3, PI / 2.0, 2.1, PI }) |turn| for ([_]f64{ 1, -1 }) |mirror| for ([_]bool{ false, true }) |backwards| for (0..3) |start| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("turned {d}, mirrored {d}, backwards {}, started at {d}: {f}\n", .{ turn, mirror, backwards, start, diag });
        var edges: std.ArrayList(overlay.InputEdge) = .empty;
        defer edges.deinit(talloc.allocator());
        for (0..STRIP_LOOPS.len) |k| {
            const loop = STRIP_LOOPS[if (backwards) STRIP_LOOPS.len - 1 - k else k];
            for (0..loop.len) |i| {
                const e = loop[(i + start) % loop.len];
                const at = struct {
                    fn at(p: Vec2, angle: f64, m: f64) Vec2 {
                        return .{ @cos(angle) * m * p[0] - @sin(angle) * p[1], @sin(angle) * m * p[0] + @cos(angle) * p[1] };
                    }
                }.at;
                try edges.append(talloc.allocator(), .{
                    .a = at(e.a, turn, mirror),
                    .b = at(e.b, turn, mirror),
                    .arc = if (e.arc) .{ .c = .{ 0, 0 }, .r = STRIP_RADIUS, .ccw = mirror < 0 } else null,
                    .computed_at = .{ 1e4, 1e4 },
                });
            }
        }
        try testing.expectError(error.Degenerate, boolean.evenOddEdges(talloc.allocator(), tol, &.{edges.items}, &diag));
        // The circle is four zones across, and a turn rounds some edge of the sheet too short first
        if (turn == 0) try testing.expectEqual(diagnostics.Code.below_feature_size, diag.first().?.code);
    };
}

test "sketch booleans: a strip between two arcs about one centre, its ends apart, is closed where its sides are one circle and kept where they are two, in every frame and whichever is listed first" {
    talloc.begin();
    defer talloc.end();
    for (ARCS_APART) |apart| for (0..8) |k| for ([_]bool{ false, true }) |swapped| for ([_]Vec2{ .{ 0, 0 }, .{ 30, -20 } }) |c| {
        const turn = PI / 4.0 * @as(f64, @floatFromInt(k));
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{d} zones apart, turned {d}, swapped {}, about {any}: {f}\n", .{ apart, turn, swapped, c, diag });
        const on = struct {
            fn on(about: Vec2, r: f64, angle: f64) Vec2 {
                return .{ about[0] + r * @cos(angle), about[1] + r * @sin(angle) };
            }
        }.on;
        const inner = [2]Vec2{ on(c, 2, turn + ARCS_INNER[0]), on(c, 2, turn + ARCS_INNER[1]) };
        const r = 2 + apart * tol.zone;
        const near = [2]Vec2{ on(c, r, turn + ARCS_OUTER[0]), on(c, r, turn + ARCS_OUTER[1]) };
        const far = [2]Vec2{ on(c, 4, turn + ARCS_OUTER[0]), on(c, 4, turn + ARCS_OUTER[1]) };
        const segment = [_]overlay.InputEdge{
            .{ .a = inner[0], .b = inner[1], .arc = .{ .c = c, .r = 2, .ccw = true } },
            .{ .a = inner[1], .b = inner[0] },
        };
        const sector = [_]overlay.InputEdge{
            .{ .a = near[0], .b = far[0] },
            .{ .a = far[0], .b = far[1] },
            .{ .a = far[1], .b = near[1] },
            .{ .a = near[1], .b = near[0], .arc = .{ .c = c, .r = r, .ccw = false } },
        };
        const given: [2][]const overlay.InputEdge = if (swapped) .{ &sector, &segment } else .{ &segment, &sector };
        var sheet = try boolean.evenOddEdges(talloc.allocator(), tol, &given, &diag);
        defer sheet.deinit();
        try testing.expectEqual(@as(usize, if (apart < 1) 1 else 2), sheet.counts().faces);
        try @import("overlap.zig").check(talloc.allocator(), &sheet, &diag);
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

test "even-odd fill: a side's pieces merge into the fewest edges, whatever the outline's start, direction, mirror, quarter turn or place (audit W, W1)" {
    talloc.begin();
    defer talloc.end();
    // Merged greedily from the cycle's first half-edge, the audit's side kept two edges at
    // one start of eight and one at the others, mirrored two at four starts: holding is
    // not hereditary (the whole side is one line while its first pieces are not), so where
    // the walk began decided. Now the fewest edges, the cycle decided over every start
    for (WAVY_SIDES, WAVY_EDGES) |side, edges| {
        for (0..9) |start| for ([_]bool{ false, true }) |reversed| for ([_]bool{ false, true }) |mirrored| for (0..4) |quarter| for (WAVY_SHIFTS) |shift| {
            errdefer std.debug.print("side {any}, start {d}, reversed {}, mirrored {}, quarter {d}, shift {any}\n", .{ side, start, reversed, mirrored, quarter, shift });
            const outline = wavyOutline(side, start, reversed, mirrored, quarter, shift);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var sheet = try boolean.evenOdd(talloc.allocator(), tol, &.{&outline}, &diag);
            defer sheet.deinit();
            try testing.expectEqual(edges, sheet.counts().edges);
            try test_helpers.expectValidAt(&sheet, .global);
        };
    }
}

test "even-odd fill: a fine polygon no run's vertex fixes is decided over every start: as many edges started anywhere, mirrored and turned, or refused alike at a tie" {
    talloc.begin();
    defer talloc.end();
    // No vertex of the cycle stops a run, so no vertex can anchor the merge: the ways
    // through its point 0 decide it (`chain_runs.decideClosed`), never its first
    // half-edge (audit W, W1) nor its least point (W4)
    for (FINE_JITTER, FINE_EDGES) |jitter, want| for (FINE_STARTS) |start| for ([_]bool{ false, true }) |mirrored| for (0..2) |quarter| for (FINE_SHIFTS) |shift| {
        errdefer std.debug.print("jitter {d}, start {d}, mirrored {}, quarter {d}, shifted {any}\n", .{ jitter, start, mirrored, quarter, shift });
        var pts: [FINE_POINTS]Vec2 = undefined;
        for (&pts, 0..) |*p, i| {
            const k: f64 = @floatFromInt((start + i) % FINE_POINTS);
            const t = (k + jitter * @sin(7 * k)) * 2 * PI / @as(f64, @floatFromInt(FINE_POINTS));
            p.* = .{ @cos(t), @sin(t) };
            if (mirrored) p[0] = -p[0];
            const was = p.*;
            if (quarter == 1) p.* = .{ -was[1], was[0] };
            p.* = vec.add2(p.*, shift);
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        if (boolean.evenOdd(talloc.allocator(), tol, &.{&pts}, &diag)) |made| {
            var sheet = made;
            defer sheet.deinit();
            try testing.expectEqual(want, sheet.counts().edges);
        } else |err| {
            try testing.expect(want == null);
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.first().?.code);
        }
    };
}

test "offset: corners of no join between a sheet's slightly bent pieces give one sheet whatever the outline's start or mirror (audit W, W6)" {
    talloc.begin();
    defer talloc.end();
    // Two offset ends within the zone get no join and the overlay welds them where it
    // meets them first; the welded vertex lies within the zone of the line through its
    // neighbours, merged into it whichever end was kept. The sheet offset is the outline
    // merged too: from the cycle's first half-edge, a side's pieces merged one way at one
    // start and another at the next, its areas 5e-6 apart (W1); now one sheet
    for (BENT_SIDES) |side| for (BENT_DELTAS) |delta| for ([_]offset_mod.Join{ .bevel, .round, .miter }) |join| {
        var want: ?struct { counts: @TypeOf(@as(Body, undefined).counts()), area: f64 } = null;
        for ([_]bool{ false, true }) |mirrored| for (0..side.len) |start| {
            errdefer std.debug.print("side {any}, delta {d}, {s}, mirrored {}, start {d}\n", .{ side, delta, @tagName(join), mirrored, start });
            var pts: [MOST_DRAWN]Vec2 = undefined;
            for (0..side.len) |i| {
                const q = side[(start + i) % side.len];
                pts[i] = .{ if (mirrored) -q[0] else q[0], q[1] };
            }
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            var sheet = try boolean.evenOdd(talloc.allocator(), tol, &.{pts[0..side.len]}, &diag);
            defer sheet.deinit();
            var grown = try offset_mod.offset(talloc.allocator(), &sheet, delta, join, 2, .{}, &diag);
            defer grown.deinit();
            const got = .{ .counts = grown.counts(), .area = try areaOf(&grown) };
            if (want) |w| {
                try testing.expectEqual(w.counts, got.counts);
                try testing.expectApproxEqAbs(w.area, got.area, BENT_SAME_AREA);
            } else want = .{ .counts = got.counts, .area = got.area };
        };
    };
}

/// A point of a tie's test moved: mirrored in x when `mirrored`, turned `quarter` quarter
/// turns (exactly), moved by `shift`.
fn tieMoved(p: Vec2, mirrored: bool, quarter: usize, shift: Vec2) Vec2 {
    var q = p;
    if (mirrored) q[0] = -q[0];
    for (0..quarter) |_| {
        const was = q;
        q = .{ -was[1], was[0] };
    }
    return .{ q[0] + shift[0], q[1] + shift[1] };
}

/// What a tie's sheet must be in every frame: made, and valid at the checker's strictest
/// level; with `downstream`, extruded, sliced at half height, its section as many edges
/// and as large, and united with a box over half of it, valid. Its counts and area.
fn expectTieSheet(sheet: *const Body, downstream: bool, mirrored: bool, quarter: usize, shift: Vec2, diag: *Diagnostics) !struct { edges: usize, area: f64 } {
    try test_helpers.expectValidAt(sheet, .global);
    const area = try areaOf(sheet);
    if (!downstream) return .{ .edges = sheet.counts().edges, .area = area };
    var solid = try sweep.extrude(talloc.allocator(), sheet, .{ 0, 0, 1 }, .{}, diag);
    defer solid.deinit();
    try test_helpers.expectValidAt(&solid, .global);
    var cut = try section.slice(talloc.allocator(), &solid, 0.5, .{}, diag);
    defer cut.deinit();
    try test_helpers.expectValidAt(&cut, .global);
    try testing.expectEqual(sheet.counts().edges, cut.counts().edges);
    try testing.expectApproxEqAbs(area, try areaOf(&cut), TIE_SAME_AREA);
    var box: [4]Vec2 = undefined;
    for ([4]Vec2{ .{ 0.25, -3 }, .{ 3, -3 }, .{ 3, 3 }, .{ 0.25, 3 } }, &box) |p, *b| b.* = tieMoved(p, mirrored, quarter, shift);
    var other = try boolean.evenOdd(talloc.allocator(), tol, &.{&box}, diag);
    defer other.deinit();
    var joined = try boolean.boolean(talloc.allocator(), &.{ sheet, &other }, .@"union", .{}, diag);
    defer joined.deinit();
    try test_helpers.expectValidAt(&joined, .global);
    return .{ .edges = sheet.counts().edges, .area = area };
}

/// The tent outline of `kind` and ridge width `w`, from its point `start`, backwards when
/// `reversed`, moved (`tieMoved`); its length.
fn tentOutline(kind: @TypeOf(TENT_KINDS[0]), w: f64, start: usize, reversed: bool, mirrored: bool, quarter: usize, shift: Vec2, out: *[MOST_DRAWN]Vec2) usize {
    const h = TENT_RISE * tol.zone;
    var base: [MOST_DRAWN]Vec2 = undefined;
    var n: usize = 0;
    const ridges: []const f64 = if (kind == .two) &.{ -0.43, 0.43 } else &.{0};
    base[n] = .{ -1, 0 };
    n += 1;
    for (ridges, 0..) |x, k| {
        if (k > 0) {
            base[n] = .{ 0, 0 };
            n += 1;
        }
        base[n] = .{ x - w / 2, h };
        base[n + 1] = .{ x + w / 2, h };
        n += 2;
    }
    for ([_]Vec2{ .{ 1, 0 }, .{ 1, -2 }, .{ -1, -2 } }) |p| {
        base[n] = p;
        n += 1;
    }
    for (0..n) |i| out[i] = tieMoved(base[if (reversed) (start + n - i) % n else (start + i) % n], mirrored, quarter, shift);
    return n;
}

/// What a sketch of the outline `points` is: its vertices in order of their places, or why it is none.
fn drawnAs(points: []const Vec2, places: *[SPARE_MOST]Vec2) !union(enum) { made: []const Vec2, refused: diagnostics.Code } {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var sheet = boolean.evenOdd(talloc.allocator(), tol, &.{points}, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        return .{ .refused = diag.first().?.code };
    };
    defer sheet.deinit();
    const n = sheet.vertices.items.len;
    for (places[0..n], 0..) |*p, i| p.* = sheet.point(.of(i))[0..2].*;
    std.mem.sort(Vec2, places[0..n], {}, struct {
        fn less(_: void, a: Vec2, b: Vec2) bool {
            return a[0] < b[0];
        }
    }.less);
    return .{ .made = places[0..n] };
}

/// The sides drawn below, and the most points of one with its spare vertices.
const SPARE_SIDES = 400;
const SPARE_MOST = 32;

test "even-odd fill: vertices drawn along a sketch's straight sides change nothing of it, however its sides merge (finds mw, ua)" {
    talloc.begin();
    defer talloc.end();
    // A slab with a wavy top of points up to 1.6 zones off a level line, so a run of them is one
    // edge or two by a hair
    var prng = std.Random.DefaultPrng.init(3467);
    const random = prng.random();
    var merged: usize = 0;
    for (0..SPARE_SIDES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var plain: [8]Vec2 = undefined;
        const tops = random.intRangeAtMost(usize, 1, 5);
        // The two walls a little apart in length, so no place across the slab is another's
        plain[0..2].* = .{ .{ 0, -1 }, .{ 10.5, -1.5 } };
        plain[2] = .{ 10, 0 };
        for (plain[3..][0..tops], 1..) |*p, k| {
            p.* = .{ 10 - 9 * (@as(f64, @floatFromInt(k)) + 0.6 * random.float(f64)) / @as(f64, @floatFromInt(tops + 1)), (3.2 * random.float(f64) - 1.6) * tol.zone };
        }
        const n = 3 + tops;
        var spare: [SPARE_MOST]Vec2 = undefined;
        var count: usize = 0;
        for (plain[0..n], 0..) |a, i| {
            const b = plain[(i + 1) % n];
            spare[count] = a;
            count += 1;
            const more = random.uintLessThan(usize, 4);
            for (1..more + 1) |k| {
                spare[count] = vec.lerp2(a, b, @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(more + 1)));
                count += 1;
            }
        }
        var places: [2][SPARE_MOST]Vec2 = undefined;
        const without = try drawnAs(plain[0..n], &places[0]);
        const with = try drawnAs(spare[0..count], &places[1]);
        errdefer std.debug.print("without {any}\nwith {any}\n", .{ without, with });
        switch (without) {
            .refused => |code| try testing.expectEqual(code, with.refused),
            .made => |points| {
                if (points.len < n) merged += 1;
                try testing.expectEqual(points.len, with.made.len);
                for (points, with.made) |p, q| try testing.expect(vec.distance2(p, q) <= 1e-3 * tol.zone);
            },
        }
    }
    try testing.expect(merged > SPARE_SIDES / 4);
}

test "even-odd fill: two ways of merging tied to rounding take their middle, alike started anywhere, reversed, mirrored, turned and far out; extruded, sliced and united soundly (Leo 2026-12-07)" {
    talloc.begin();
    defer talloc.end();
    // Fewest edges either way and as near their lines: a choice no measure makes. Refused,
    // a tent's ridge or a bevel at the zone was a sheet no longer (finds fi and ig's
    // tests); taken by the cycle's start, it followed the start. The two ridge points go
    // to their middle, a new point (D28's exception, as site 33's collapse)
    for (TENT_KINDS, TENT_EDGES) |kind, edges| for (TENT_WIDTHS) |w| {
        var want: ?struct { edges: usize, area: f64 } = null;
        for (0..9) |start| for ([_]bool{ false, true }) |reversed| for ([_]bool{ false, true }) |mirrored| for (0..4) |quarter| for (WAVY_SHIFTS) |shift| {
            errdefer std.debug.print("tent {s} {e}, start {d}, reversed {}, mirrored {}, quarter {d}, shift {any}\n", .{ @tagName(kind), w, start, reversed, mirrored, quarter, shift });
            var outline: [MOST_DRAWN]Vec2 = undefined;
            const n = tentOutline(kind, w, start, reversed, mirrored, quarter, shift, &outline);
            if (start >= n) continue;
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{f}\n", .{&diag});
            var sheet = try boolean.evenOdd(talloc.allocator(), tol, &.{outline[0..n]}, &diag);
            defer sheet.deinit();
            if (kind == .near) {
                // A box over the ridge, its corner 2.5 zones above the middle
                var over: [4]Vec2 = undefined;
                const y = (TENT_RISE + 2.5) * tol.zone;
                for ([4]Vec2{ .{ 0, y }, .{ 0.5, y }, .{ 0.5, 1 }, .{ 0, 1 } }, &over) |p, *b| b.* = tieMoved(p, mirrored, quarter, shift);
                var box = try boolean.evenOdd(talloc.allocator(), tol, &.{&over}, &diag);
                defer box.deinit();
                var joined = try boolean.boolean(talloc.allocator(), &.{ &sheet, &box }, .@"union", .{}, &diag);
                defer joined.deinit();
                const got = try expectTieSheet(&joined, start == 0 and !reversed, mirrored, quarter, shift, &diag);
                if (want) |x| {
                    try testing.expectEqual(x.edges, got.edges);
                    try testing.expectApproxEqAbs(x.area, got.area, TIE_SAME_AREA);
                } else want = .{ .edges = got.edges, .area = got.area };
                continue;
            }
            const got = try expectTieSheet(&sheet, start == 0 and !reversed, mirrored, quarter, shift, &diag);
            if (want) |x| {
                try testing.expectEqual(x.edges, got.edges);
                try testing.expectApproxEqAbs(x.area, got.area, TIE_SAME_AREA);
            } else want = .{ .edges = got.edges, .area = got.area };
        };
        try testing.expectEqual(edges, want.?.edges);
    };
}

test "offset: corners bevelled or capped at the zone, each join's merges tied, take their middles alike started anywhere, mirrored, turned and far out, with no vertex every way keeps too (Leo 2026-12-07, find se)" {
    talloc.begin();
    defer talloc.end();
    for (CORNER_SHAPES, 0..) |shape, which| for ([_]offset_mod.Join{ .bevel, .square }) |join| {
        var want: ?struct { edges: usize, area: f64 } = null;
        for (0..shape.len) |start| for ([_]bool{ false, true }) |reversed| for ([_]bool{ false, true }) |mirrored| for (0..4) |quarter| for (WAVY_SHIFTS) |shift| {
            errdefer std.debug.print("shape {d}, {s}, start {d}, reversed {}, mirrored {}, quarter {d}, shift {any}\n", .{ which, @tagName(join), start, reversed, mirrored, quarter, shift });
            var outline: [MOST_DRAWN]Vec2 = undefined;
            const n = shape.len;
            for (outline[0..n], 0..) |*p, i| p.* = tieMoved(shape[if (reversed) (start + n - i) % n else (start + i) % n], mirrored, quarter, shift);
            var diag = Diagnostics.init(talloc.allocator());
            defer diag.deinit();
            errdefer std.debug.print("{f}\n", .{&diag});
            var sheet = try boolean.evenOdd(talloc.allocator(), tol, &.{outline[0..n]}, &diag);
            defer sheet.deinit();
            var grown = try offset_mod.offset(talloc.allocator(), &sheet, CORNER_GROWTH, join, 2, .{}, &diag);
            defer grown.deinit();
            const got = try expectTieSheet(&grown, start == 0 and !reversed, mirrored, quarter, shift, &diag);
            if (want) |x| {
                try testing.expectEqual(x.edges, got.edges);
                try testing.expectApproxEqAbs(x.area, got.area, TIE_SAME_AREA);
            } else want = .{ .edges = got.edges, .area = got.area };
        };
        try testing.expectEqual(CORNER_EDGES, want.?.edges);
    };
}

/// `p` turned `quarters` quarter turns, mirrored in x first when `mirror`, moved by `by`.
fn bandPlace(p: Vec2, quarters: usize, mirror: bool, by: Vec2) Vec2 {
    var q: Vec2 = if (mirror) .{ -p[0], p[1] } else p;
    for (0..quarters) |_| {
        const turned: Vec2 = .{ -q[1], q[0] };
        q = turned;
    }
    return vec.add2(q, by);
}

/// The polygon of `points` placed by `bandPlace`, its order reversed when mirrored.
fn bandPolygon(points: []const Vec2, quarters: usize, mirror: bool, by: Vec2, buffer: []Vec2, diag: *Diagnostics) !Body {
    const placed = buffer[0..points.len];
    for (points, placed) |p, *q| q.* = bandPlace(p, quarters, mirror, by);
    if (mirror) std.mem.reverse(Vec2, placed);
    return primitives.polygon(talloc.allocator(), tol, placed, diag);
}

test "band: a vertex of one sheet the minimum feature size from another's side to rounding, apart from it, is refused wherever it lies and either way round" {
    // `Overlay.nearAcrossInputs`: a vertex of one input nearer an edge of another than twice
    // the zone, the two not meeting, is below the minimum feature size (`below_feature_size`),
    // past it apart. Read exactly, the triangle's tip a rounding under twice the zone from
    // the square's side is refused in place and made far out. Fails today (2026-12-09):
    // the tip a third of a rounding past twice the zone is made where the side's line keeps
    // its coordinate exactly (in place, or moved along the side) and refused `at_tolerance`
    // where a move rounds it (moved 3e5 across the side). The search for vertices near an
    // edge skips a vertex beyond the edge's box grown by the limit exactly (the bisection on
    // x and the test on y before the comparison), so one past the limit by less than the
    // band is never compared, read as apart
    talloc.begin();
    defer talloc.end();
    for (BAND_NUDGES) |nudge| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (BAND_SHIFTS) |shift| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var buffer: [NEAR_SQUARE.len]Vec2 = undefined;
        var square = try bandPolygon(&NEAR_SQUARE, quarter, mirrored, shift, &buffer, &diag);
        defer square.deinit();
        const triangle_points = [_]Vec2{ .{ NEAR_TIP_X, -tol.xsect - nudge }, NEAR_BASE[0], NEAR_BASE[1] };
        var triangle = try bandPolygon(&triangle_points, quarter, mirrored, shift, &buffer, &diag);
        defer triangle.deinit();
        for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| for ([2][2]*const Body{ .{ &square, &triangle }, .{ &triangle, &square } }) |operands| {
            errdefer std.debug.print("the tip nudged {e}, {s}, quarter turns {d}, mirrored {}, moved {any}: {f}\n", .{ nudge, @tagName(op), quarter, mirrored, shift, &diag });
            if (boolean.boolean(talloc.allocator(), &operands, op, .{}, &diag)) |made| {
                var body = made;
                body.deinit();
                return error.TestExpectedAtTolerance;
            } else |err| {
                try testing.expectEqual(error.Degenerate, err);
                try testing.expectEqual(.at_tolerance, diag.first().?.code);
            }
            diag.deinit();
            diag = Diagnostics.init(talloc.allocator());
        };
    };
}

/// What a band family's case must come to: made, refused below the minimum feature size,
/// or refused at the tolerance.
const BandWant = enum { made, below_feature_size, at_tolerance };

test "band family: a sheet's vertex clearly within, a half band either side of, at, and clearly past the minimum feature size from another's side, turned, mirrored, moved along and across, either way round" {
    // `Overlay.nearAcrossInputs` and its search (`reachPast`): within the band of twice
    // the zone, either side, refused at the tolerance wherever the sheets lie; clearly
    // nearer, below the feature size; clearly past, made. Half the band past twice the
    // zone was made in place before the search reached past the limit by the band
    talloc.begin();
    defer talloc.end();
    const near_band = canonical.roundingAt(BAND_TIP_SIZE);
    const far_band = canonical.roundingAt(BAND_FARTHEST);
    const cases = [_]struct { past: f64, want: BandWant }{
        .{ .past = -2 * far_band, .want = .below_feature_size },
        .{ .past = -0.5 * near_band, .want = .at_tolerance },
        .{ .past = 0, .want = .at_tolerance },
        .{ .past = 0.5 * near_band, .want = .at_tolerance },
        .{ .past = 2 * far_band, .want = .made },
    };
    for (cases) |case| for (0..4) |quarter| for ([_]bool{ false, true }) |mirrored| for (BAND_SHIFTS) |shift| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var buffer: [NEAR_SQUARE.len]Vec2 = undefined;
        var square = try bandPolygon(&NEAR_SQUARE, quarter, mirrored, shift, &buffer, &diag);
        defer square.deinit();
        const triangle_points = [_]Vec2{ .{ NEAR_TIP_X, -tol.xsect - case.past }, NEAR_BASE[0], NEAR_BASE[1] };
        var triangle = try bandPolygon(&triangle_points, quarter, mirrored, shift, &buffer, &diag);
        defer triangle.deinit();
        for ([_]boolean.Op{ .@"union", .difference, .intersection }) |op| for ([2][2]*const Body{ .{ &square, &triangle }, .{ &triangle, &square } }) |operands| {
            errdefer std.debug.print("the tip past {e}, {s}, quarter turns {d}, mirrored {}, moved {any}: {f}\n", .{ case.past, @tagName(op), quarter, mirrored, shift, &diag });
            if (boolean.boolean(talloc.allocator(), &operands, op, .{}, &diag)) |made| {
                var body = made;
                body.deinit();
                try testing.expectEqual(BandWant.made, case.want);
            } else |err| {
                try testing.expectEqual(error.Degenerate, err);
                try testing.expect(case.want != .made);
                try testing.expectEqualStrings(@tagName(case.want), @tagName(diag.first().?.code));
            }
            diag.deinit();
            diag = Diagnostics.init(talloc.allocator());
        };
    };
}

test "sketch boolean: an edge with a coordinate or a radius that is no finite number is refused by name, wherever it stands" {
    // An arc's end at infinity was a point of a sheet that was made, and one at no number
    // stopped the overlay's own arithmetic
    const disc: overlay.Arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true };
    const round = [2]overlay.InputEdge{ .{ .a = .{ 1, 0 }, .b = .{ -1, 0 }, .arc = disc }, .{ .a = .{ -1, 0 }, .b = .{ 1, 0 }, .arc = disc } };
    const triangle = [3]overlay.InputEdge{ .{ .a = .{ 3, 0 }, .b = .{ 4, 0 } }, .{ .a = .{ 4, 0 }, .b = .{ 3, 1 } }, .{ .a = .{ 3, 1 }, .b = .{ 3, 0 } } };
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |bad| for (0..4 * triangle.len + 7 * round.len) |at| {
        errdefer std.debug.print("{d} at {d}\n", .{ bad, at });
        var discs = round;
        var corners = triangle;
        if (at < 4 * triangle.len) {
            const e = &corners[at / 4];
            (if (at % 4 < 2) &e.a else &e.b)[at % 2] = bad;
        } else {
            const k = at - 4 * triangle.len;
            const e = &discs[k / 7];
            switch (k % 7) {
                0, 1 => |i| e.a[i] = bad,
                2, 3 => |i| e.b[i - 2] = bad,
                4, 5 => |i| e.arc.?.c[i - 4] = bad,
                else => e.arc.?.r = bad,
            }
        }
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        try testing.expectError(error.InvalidInput, boolean.evenOddEdges(testing.allocator, tol, &.{ &discs, &corners }, &diag));
        try testing.expectEqual(diagnostics.Code.not_finite, diag.first().?.code);
    };
}

/// The area of a disc of radius `r` past a chord `h` from its centre.
fn pastChord(r: f64, h: f64) f64 {
    return r * r * (std.math.acos(h / r) - h / r * @sqrt((1 - h / r) * (1 + h / r)));
}

/// The disc of radius `r` about `c`, its two halves from angle `at`.
fn discFrom(c: Vec2, r: f64, at: f64, diag: *Diagnostics) !Body {
    const arc: overlay.Arc = .{ .c = c, .r = r, .ccw = true };
    const p = vec.addScaled2(c, .{ @cos(at), @sin(at) }, r);
    const q = vec.addScaled2(c, .{ @cos(at), @sin(at) }, -r);
    return primitives.outlines(talloc.allocator(), tol, &.{&.{ .{ .a = p, .b = q, .arc = arc }, .{ .a = q, .b = p, .arc = arc } }}, diag);
}

test "sketch boolean: two discs of nearly one circle, a few zones apart up to a thousand, unite, meet and part by their closed forms, or are refused nearer than the minimum feature size, from a radius of 1 to 1e5, either way round (find rb: at 1e5 the union and the intersection were each 800 zones times the radius too large, and valid)" {
    talloc.begin();
    defer talloc.end();
    var refused: [NEAR_RADII.len]usize = @splat(0);
    for (NEAR_RADII, &refused) |r, *below| for (NEAR_APART) |zones| for (NEAR_SHARES) |share| for (NEAR_TURNS) |turn| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("radius {d}, {d} zones apart, the radii {d} of it, turned {d}: {f}\n", .{ r, zones, share, turn, diag });
        const c: Vec2 = .{ 0.3, -0.2 };
        const e = vec.addScaled2(c, .{ @cos(turn), @sin(turn) }, zones * tol.zone);
        const apart = vec.distance2(c, e);
        const other = r + share * apart;
        var a = try discFrom(c, r, 0.4, &diag);
        defer a.deinit();
        var b = try discFrom(e, other, 2.1, &diag);
        defer b.deinit();
        // The chord's distances from the two centres
        const h = apart / 2 + (r - other) / apart * (r + other) / 2;
        const lens = pastChord(r, h) + pastChord(other, apart - h);
        const areas = [2]f64{ PI * r * r, PI * other * other };
        for ([_]boolean.Op{ .@"union", .intersection, .difference }, [_]f64{ areas[0] + areas[1] - lens, lens, areas[0] - lens }) |op, want| for ([_]bool{ false, true }) |swapped| {
            if (swapped and op == .difference) continue;
            errdefer std.debug.print("{t}, swapped {}\n", .{ op, swapped });
            diag.clear();
            var made = boolean.boolean(talloc.allocator(), if (swapped) &.{ &b, &a } else &.{ &a, &b }, op, .{}, &diag) catch |err| {
                // The circles nearer each other across from their chord than the minimum
                // feature size, where the result has both sides
                try testing.expect(zones * (1 - @abs(share)) < 2);
                try testing.expectEqual(error.Degenerate, err);
                try testing.expectEqual(.below_feature_size, diag.first().?.code);
                below.* += 1;
                continue;
            };
            defer made.deinit();
            try test_helpers.expectValid(&made);
            try testing.expectApproxEqAbs(want, try areaOf(&made), NEAR_CLOSE * r * tol.zone);
        };
    };
    // As many on every radius
    try testing.expectEqual(@as([NEAR_RADII.len]usize, @splat(NEAR_REFUSED)), refused);
}

test "sketch boolean: a long bar cut by a small disc across its side is the disc's cap, a corner on the circle and on the side, whatever the bar's length (find rb: refused, or a corner up to 1.4 zones off the circle)" {
    talloc.begin();
    defer talloc.end();
    for (BAR_LENGTHS) |length| for (BAR_DISCS) |r| for (BAR_DEPTHS) |depth| for (0..BAR_TURNS) |k| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("length {d}, radius {d}, {d} deep, turn {d}: {f}\n", .{ length, r, depth, k, diag });
        const turn = 2 * PI * @as(f64, @floatFromInt(k)) / BAR_TURNS;
        const d: Vec2 = .{ @cos(turn), @sin(turn) };
        const n = vec.perp2(d);
        const c: Vec2 = .{ 0.3, -0.2 };
        const low = vec.addScaled2(c, n, depth * r);
        const high = vec.addScaled2(low, n, 10 * r);
        const corners = [4]Vec2{ vec.addScaled2(low, d, -0.3 * length), vec.addScaled2(low, d, 0.7 * length), vec.addScaled2(high, d, 0.7 * length), vec.addScaled2(high, d, -0.3 * length) };
        var bar = try primitives.polygon(talloc.allocator(), tol, &corners, &diag);
        defer bar.deinit();
        var disc = try discFrom(c, r, 0.4, &diag);
        defer disc.deinit();
        var cap = try boolean.boolean(talloc.allocator(), &.{ &bar, &disc }, .intersection, .{}, &diag);
        defer cap.deinit();
        try test_helpers.expectValid(&cap);
        const rounding = canonical.roundingAt(length);
        for (cap.vertices.items) |v| {
            if (v.tombstone) continue;
            const p = cap.geometry.point(v.point);
            try testing.expectApproxEqAbs(r, vec.distance2(.{ p[0], p[1] }, c), rounding);
        }
        try testing.expectApproxEqAbs(pastChord(r, depth * r), try areaOf(&cap), 2 * r * rounding + 1e-9 * r * r);
    };
}

/// The edge from `a` to `b` bowing `s` to its left, on the circle through both.
fn bowed(a: Vec2, b: Vec2, s: f64) primitives.OutlineEdge {
    const half = vec.distance2(a, b) / 2;
    const r = (half * half + s * s) / (2 * @abs(s));
    const left = vec.perp2(vec.scale2(vec.sub2(b, a), 1 / (2 * half)));
    return .{ .a = a, .b = b, .arc = .{ .c = vec.addScaled2(vec.lerp2(a, b, 0.5), left, if (s > 0) s - r else s + r), .r = r, .ccw = s < 0 } };
}

test "sketch boolean: a side two sketches share, bowed by each a little its own way, is one side, the line where their mean's circle is past the scale guard, however they are turned (find rh)" {
    talloc.begin();
    defer talloc.end();
    for (BOWED_LENGTHS) |long| for (BOWED_SIDES) |bows| for (0..8) |k| for ([_]boolean.Op{ .@"union", .difference }) |op| {
        errdefer std.debug.print("a side {d} long bowed {any} zones, turned {d} eighths, {t}\n", .{ long, bows, k, op });
        var p = [6]Vec2{ .{ 0, 0 }, .{ long, 0 }, .{ long, 1 }, .{ 0, 1 }, .{ long, -1 }, .{ 0, -1 } };
        const w = 0.8 * @as(f64, @floatFromInt(k));
        for (&p) |*q| {
            const x, const y = q.*;
            q.* = .{ x * @cos(w) - y * @sin(w), x * @sin(w) + y * @cos(w) };
        }
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var over = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bowed(p[0], p[1], bows[0] * tol.zone), .{ .a = p[1], .b = p[2] }, .{ .a = p[2], .b = p[3] }, .{ .a = p[3], .b = p[0] } }}, &diag);
        defer over.deinit();
        var under = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bowed(p[0], p[1], bows[1] * tol.zone), .{ .a = p[1], .b = p[4] }, .{ .a = p[4], .b = p[5] }, .{ .a = p[5], .b = p[0] } }}, &diag);
        defer under.deinit();
        var made = try boolean.boolean(talloc.allocator(), &.{ &over, &under }, op, .{}, &diag);
        defer made.deinit();
        try testing.expectApproxEqAbs(if (op == .difference) long else 2 * long, try areaOf(&made), 2 * tol.zone * long);
    };
}

test "sketch boolean: a side two or three sketches share keeps one's own circle, near the origin and 1e7 out (the review of find rh)" {
    talloc.begin();
    defer talloc.end();
    for (BOWED_CASES, 0..) |case, i| for (0..8) |k| {
        errdefer std.debug.print("case {d}, turned {d} times\n", .{ i, k });
        const turn = @as(f64, @floatFromInt(k)) * @as(f64, if (case.diagonal) PI / 2.0 else 0.8) + @as(f64, if (case.diagonal) PI / 4.0 else 0);
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheets: [3]Body = undefined;
        var operands: [3]*const Body = undefined;
        for (case.bows, 0..) |bow, n| {
            // The first over the side, the others under it, each deeper than the last
            const deep: f64 = if (n == 0) 1 else -@as(f64, @floatFromInt(n));
            var p = [4]Vec2{ .{ 0, 0 }, .{ case.long, 0 }, .{ case.long, deep }, .{ 0, deep } };
            for (&p) |*q| {
                const x = q[0] - case.long / 2;
                q.* = .{ x * @cos(turn) - q[1] * @sin(turn) + case.at[0], x * @sin(turn) + q[1] * @cos(turn) + case.at[1] };
            }
            sheets[n] = try primitives.outlines(talloc.allocator(), tol, &.{&.{ bowed(p[0], p[1], bow * tol.zone), .{ .a = p[1], .b = p[2] }, .{ .a = p[2], .b = p[3] }, .{ .a = p[3], .b = p[0] } }}, &diag);
            operands[n] = &sheets[n];
        }
        defer for (sheets[0..case.bows.len]) |*sheet| sheet.deinit();
        var body = try boolean.boolean(talloc.allocator(), operands[0..case.bows.len], .difference, .{}, &diag);
        defer body.deinit();
        // A shallow arc's area over its chord, to a twentieth of a zone along the side
        try testing.expectApproxEqAbs(case.long - 2.0 / 3.0 * case.long * case.drawn * tol.zone, try areaOf(&body), 0.05 * tol.zone * case.long);
    };
}

/// A slab's side of the settled-corner test: how many vertices are drawn along it, how far apart and
/// how far off its line at the most, in zones.
const WAVY_VERTICES: usize = 12;
const WAVY_APART: f64 = 40;
const WAVY_OFF: f64 = 1.4;
const WAVY_CASES: usize = 300;

test "sketch boolean: a sheet joined to one far from it keeps its edges, however near a line its corners lie, and joined again it keeps them (find uc)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var asked: usize = 0;
    for (0..WAVY_CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var prng = std.Random.DefaultPrng.init(case);
        const random = prng.random();
        var corners: [WAVY_VERTICES + 4]Vec2 = undefined;
        const end = WAVY_APART * (WAVY_VERTICES + 1) * tol.zone;
        corners[0] = .{ 0, 0 };
        for (corners[1 .. WAVY_VERTICES + 1], 1..) |*p, k| p.* = .{ @as(f64, @floatFromInt(k)) * WAVY_APART * tol.zone, (random.float(f64) * 2 - 1) * WAVY_OFF * tol.zone };
        corners[WAVY_VERTICES + 1 ..][0..3].* = .{ .{ end, 0 }, .{ end, 1 }, .{ 0, 1 } };
        var edges: [corners.len]primitives.OutlineEdge = undefined;
        for (&edges, 0..) |*e, k| e.* = .{ .a = corners[k], .b = corners[(k + 1) % corners.len] };
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        // Its own merge settled
        var sheet = primitives.outlines(allocator, tol, &.{&edges}, &diag) catch continue;
        defer sheet.deinit();
        const apart = [4]Vec2{ .{ 50, 50 }, .{ 51, 50 }, .{ 51, 51 }, .{ 50, 51 } };
        var its: [4]primitives.OutlineEdge = undefined;
        for (&its, 0..) |*e, k| e.* = .{ .a = apart[k], .b = apart[(k + 1) % 4] };
        var far = try primitives.outlines(allocator, tol, &.{&its}, &diag);
        defer far.deinit();
        var once = try boolean.boolean(allocator, &.{ &sheet, &far }, .@"union", .{}, &diag);
        defer once.deinit();
        try testing.expectEqual(sheet.edges.items.len + 4, once.edges.items.len);
        try testing.expectApproxEqAbs(try areaOf(&sheet) + 1, try areaOf(&once), 1e-12);
        asked += 1;
    }
    try testing.expect(asked > WAVY_CASES / 2);
}

/// A sheet of the closed outline through `points`.
fn sheetOf(points: []const Vec2) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return boolean.evenOdd(talloc.allocator(), tol, &.{points}, &diag);
}

test "sketch boolean: a corner of a sheet between a line and an arc, or where more than two of its edges end, does not stay in a side it lies along" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    // A plate with one round corner, and a box along its side that ends so many zones past the
    // start of the rounding: the arc is the line there
    for ([_]f64{ 1.2, 1.9, 2.5, 30, 100 }) |past| {
        errdefer std.debug.print("{d} zones past\n", .{past});
        const outline = [_]primitives.OutlineEdge{
            .{ .a = .{ 0, 5 }, .b = .{ 0, 1 } },
            .{ .a = .{ 0, 1 }, .b = .{ 1, 0 }, .arc = .{ .c = .{ 1, 1 }, .r = 1, .ccw = true } },
            .{ .a = .{ 1, 0 }, .b = .{ 5, 0 } },
            .{ .a = .{ 5, 0 }, .b = .{ 5, 5 } },
            .{ .a = .{ 5, 5 }, .b = .{ 0, 5 } },
        };
        var plate = try primitives.outlines(allocator, tol, &.{&outline}, &diag);
        defer plate.deinit();
        const end = 1 - past * tol.zone;
        var beside = try sheetOf(&.{ .{ 0, end }, .{ 2, end }, .{ 2, 3 }, .{ 0, 3 } });
        defer beside.deinit();
        var both = try boolean.boolean(allocator, &.{ &plate, &beside }, .intersection, .{}, &diag);
        defer both.deinit();
        try testing.expectEqual(4, both.edges.items.len);
    }
    // A plate a wedge touches in the middle of its side, and the wedge cut away
    const square = [_]Vec2{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const wedge = [_]Vec2{ .{ 5, 0 }, .{ 4, -3 }, .{ 6, -3 } };
    var touched = try boolean.evenOdd(allocator, tol, &.{ &square, &wedge }, &diag);
    defer touched.deinit();
    var below = try sheetOf(&.{ .{ -1, -5 }, .{ 11, -5 }, .{ 11, 0 }, .{ -1, 0 } });
    defer below.deinit();
    var left = try boolean.boolean(allocator, &.{ &touched, &below }, .difference, .{}, &diag);
    defer left.deinit();
    try testing.expectEqual(4, left.edges.items.len);
}

test "sketch boolean: a sheet's corners are asked again where the operation's tolerance is coarser than its own (find uc)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var far = try sheetOf(&.{ .{ 50, 50 }, .{ 51, 50 }, .{ 51, 51 }, .{ 50, 51 } });
    defer far.deinit();
    // A side's middle, two of the sheet's zones off the line: a corner of it, and none at a
    // tolerance ten times as coarse
    var sheet = try sheetOf(&.{ .{ 0, 0 }, .{ 0.5, -2 * tol.zone }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } });
    defer sheet.deinit();
    try testing.expectEqual(@as(usize, 5), sheet.edges.items.len);
    for ([_]f64{ 1, 10 }, [_]usize{ 5, 4 }) |coarser, sides| {
        var joined = try boolean.boolean(allocator, &.{ &sheet, &far }, .@"union", .{ .tolerance = Tolerance.fromZone(coarser * tol.zone) }, &diag);
        defer joined.deinit();
        try testing.expectEqual(sides + 4, joined.edges.items.len);
    }
}

test "sketch boolean: a turned sheet keeps its corners too, its tolerance the operation's to rounding (find uc)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    // Its merged side could merge again
    const z = tol.zone;
    var far = try sheetOf(&.{ .{ 50, 50 }, .{ 51, 50 }, .{ 51, 51 }, .{ 50, 51 } });
    defer far.deinit();
    var finer: usize = 0;
    for (0..WAVY_CASES) |case| {
        var prng = std.Random.DefaultPrng.init(case);
        const random = prng.random();
        var corners: [WAVY_VERTICES + 4]Vec2 = undefined;
        const end = WAVY_APART * (WAVY_VERTICES + 1) * z;
        corners[0] = .{ 0, 0 };
        for (corners[1 .. WAVY_VERTICES + 1], 1..) |*p, k| p.* = .{ @as(f64, @floatFromInt(k)) * WAVY_APART * z, (random.float(f64) * 2 - 1) * WAVY_OFF * z };
        corners[WAVY_VERTICES + 1 ..][0..3].* = .{ .{ end, 0 }, .{ end, 1 }, .{ 0, 1 } };
        var sheet = sheetOf(&corners) catch continue;
        defer sheet.deinit();
        // The zone an ulp or two finer, as a turn leaves it
        sheet.tol.zone *= 1 - 2 * std.math.floatEps(f64);
        finer += 1;
        errdefer std.debug.print("case {d}\n", .{case});
        var once = try boolean.boolean(allocator, &.{ &sheet, &far }, .@"union", .{}, &diag);
        defer once.deinit();
        try testing.expectEqual(sheet.edges.items.len + 4, once.edges.items.len);
    }
    try testing.expect(finer > WAVY_CASES / 2);
}

test "sketch boolean: a sheet's corners stay alike as drawn and mirrored where a block beside it goes on along its first side" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    var asked: usize = 0;
    for (0..WAVY_CASES) |case| {
        errdefer std.debug.print("case {d}\n", .{case});
        for ([_]f64{ 1, -1 }) |way| {
            var prng = std.Random.DefaultPrng.init(case);
            const random = prng.random();
            var corners: [WAVY_VERTICES + 4]Vec2 = undefined;
            const end = WAVY_APART * (WAVY_VERTICES + 1) * tol.zone;
            corners[0] = .{ 0, 0 };
            for (corners[1 .. WAVY_VERTICES + 1], 1..) |*p, k| p.* = .{ way * @as(f64, @floatFromInt(k)) * WAVY_APART * tol.zone, (random.float(f64) * 2 - 1) * WAVY_OFF * tol.zone };
            corners[WAVY_VERTICES + 1 ..][0..3].* = .{ .{ way * end, 0 }, .{ way * end, 1 }, .{ 0, 1 } };
            var sheet = sheetOf(&corners) catch continue;
            defer sheet.deinit();
            // The far end of the side from the corner at the origin, and the block on the other side of it
            const next = for (sheet.edges.items) |e| {
                const a = boolean.flat(sheet.point(e.start));
                const b = boolean.flat(sheet.point(e.end));
                if (vec.distance2(a, .{ 0, 0 }) == 0 and @abs(b[1]) < 0.5) break b;
                if (vec.distance2(b, .{ 0, 0 }) == 0 and @abs(a[1]) < 0.5) break a;
            } else return error.TestUnexpectedResult;
            const out = vec.scale2(next, -20 * tol.zone / vec.distance2(next, .{ 0, 0 }));
            var block = try sheetOf(&.{ .{ 0, 0 }, out, .{ out[0], 0.5 }, .{ 0, 0.5 } });
            defer block.deinit();
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            var both = try boolean.boolean(allocator, &.{ &sheet, &block }, .@"union", .{}, &diag);
            defer both.deinit();
            // The block's side and its top are new
            try testing.expectEqual(sheet.edges.items.len + 2, both.edges.items.len);
            asked += 1;
        }
    }
    try testing.expect(asked > WAVY_CASES);
}

test "even-odd fill: a vertex drawn along one side of a narrow notch changes nothing of how the other side merges" {
    talloc.begin();
    defer talloc.end();
    const z = tol.zone;
    // The notch's upper side bends 0.9 zones away from the lower 1,000 zones from the tip, where
    // it is so many zones from it
    const bend = 1000 * z;
    for ([_]f64{ 2.2, 2.5, 2.8, 3.5 }) |up| for ([_]?f64{ null, 0.5, 0.9, 1, 1.2 }) |along| {
        errdefer std.debug.print("{d} zones up, a vertex at {?d}\n", .{ up, along });
        const end = 3 * bend;
        const points = [_]Vec2{ .{ end, 0 }, .{ end, -1 }, .{ -1, -1 }, .{ -1, 1 }, .{ end, 1 }, .{ end, 3 * (up - 0.9) * z }, .{ bend, up * z }, .{ 0, 0 }, .{ (along orelse 0) * bend, 0 } };
        var sheet = try sheetOf(points[0 .. points.len - @intFromBool(along == null)]);
        defer sheet.deinit();
        try testing.expectEqual(7, sheet.edges.items.len);
    };
}

test "sketch boolean: a bent side is drawn as one line, but not where the line would come within the minimum feature size of a part of the boundary the side keeps clear of (find ub)" {
    talloc.begin();
    defer talloc.end();
    const allocator = talloc.allocator();
    // A slab over a long side that bends 0.9 zones away from it at its middle, and a hole with a
    // corner under the bend, so many zones from it; the line through the ends lies 0.9 nearer
    for ([_]f64{ 2.05, 2.5, 2.85, 2.95, 4 }) |gap| for ([_]bool{ false, true }) |round| {
        errdefer std.debug.print("{d} zones, round {}\n", .{ gap, round });
        const z = tol.zone;
        const long = 200 * z;
        const side = [_]Vec2{ .{ -long, 0 }, .{ 0, 0.9 * z }, .{ long, 0 }, .{ long, -1 }, .{ -long, -1 } };
        var outer: [side.len]primitives.OutlineEdge = undefined;
        for (&outer, 0..) |*e, k| e.* = .{ .a = side[k], .b = side[(k + 1) % side.len] };
        const top = (0.9 - gap) * z;
        const low = top - 100 * z;
        const disc: primitives.OutlineArc = .{ .c = .{ 0, top - 50 * z }, .r = 50 * z, .ccw = true };
        const hole: []const primitives.OutlineEdge = if (round)
            &.{ .{ .a = .{ 50 * z, disc.c[1] }, .b = .{ -50 * z, disc.c[1] }, .arc = disc }, .{ .a = .{ -50 * z, disc.c[1] }, .b = .{ 50 * z, disc.c[1] }, .arc = disc } }
        else
            &.{ .{ .a = .{ 0, top }, .b = .{ -20 * z, low } }, .{ .a = .{ -20 * z, low }, .b = .{ 20 * z, low } }, .{ .a = .{ 20 * z, low }, .b = .{ 0, top } } };
        var diag = Diagnostics.init(allocator);
        defer diag.deinit();
        var sheet = try primitives.outlines(allocator, tol, &.{ &outer, hole }, &diag);
        defer sheet.deinit();
        const kept: usize = if (gap - 0.9 < 2) 5 else 4;
        try testing.expectEqual(kept + hole.len, sheet.edges.items.len);
    };
}
