//! The hull of sketches with arcs: the same hull whatever frame the sketches are drawn in
//! (turned, mirrored, far out) and whatever order they are given in, its arcs kept on
//! their circles and joined by segments on supporting lines; a vertex or an arc within the
//! zone of the rest left off it.

const std = @import("std");
const testing = std.testing;
const talloc = @import("../test_alloc.zig");
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const tolerance = @import("../tolerance.zig");
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const primitives = @import("../construct/primitives.zig");
const transform = @import("../construct/transform.zig");
const smooth_mod = @import("../topology/smooth.zig");
const Body = @import("../topology/body.zig").Body;
const boolean = @import("boolean.zig");
const query = @import("query.zig");
const hull = @import("hull.zig");
const helpers = @import("../test_helpers.zig");
const oracle = @import("../boolean/oracle_test.zig");
const Affine = mat.Affine;
const Vec2 = vec.Vec2;
const PI = std.math.pi;

const tol = tolerance.Tolerance.fromZone(1e-5);
const ZONE = tol.zone;
/// Far out in the plane of the sketch: past where a coordinate's rounding (6e-11) reaches
/// a distance at the band in place (test_moves.zig's `FAR`, at z = 0).
const FAR: [3]f64 = .{ 3e5, -3e5, 0 };
/// The turn no axis of the frame is aligned with.
const TURN: f64 = 0.3;
/// How near a moved hull's corner lies to the base's corner moved: the rounding of a
/// tangent point far out, well within the zone.
const CORNER_CLOSE: f64 = 1e-7;
/// How near a moved hull's area is to the base's, relative: the rounding far out.
const AREA_CLOSE: f64 = 1e-9;
/// The moves the chain fuzzer drew for finds ix, iy, iz and ja (turned about z, then
/// shifted).
pub const IX_TURN: f64 = PI / 4.0;
pub const IX_SHIFT: [3]f64 = .{ 0.5, -1, 0 };
pub const IY_TURN: f64 = PI;
pub const IY_SHIFT: [3]f64 = .{ 1000, -2000, 0 };
pub const IZ_TURN: f64 = 0.3;
pub const IZ_SHIFT: [3]f64 = .{ 2e6, -3e6, 0 };
pub const JA_TURN: f64 = PI / 4.0;
pub const JA_SHIFT: [3]f64 = .{ 1000, -2000, 0 };
pub const JB_TURN: f64 = 1e-6;
pub const JB_SHIFT: [3]f64 = .{ 0.5, -1, 0 };
/// Turns of no angle to speak of: what a frame's rounding alone tells apart.
const TINY_TURNS = [_]f64{ 1e-9, JB_TURN, 1e-3 };
/// The generated family of rings of three arcs (as the chain fuzzer draws them): how many,
/// the seed, the grid's last coordinate and the bulges an arc takes.
const RINGS: usize = 800;
const RINGS_SEED: u64 = 0x1a;
const RINGS_GRID: u32 = 6;
const RINGS_BULGES = [_]f64{ -1, -0.5, 0.5, 1 };
/// Nearer out than `FAR`: where the chain fuzzer's 2D shifts reach.
const NEAR_OUT: [3]f64 = .{ 1e3, -2e3, 0 };
/// The round corners of find iy: two zones in radius, at the zone the hull's tests take.
const IY_CORNER: f64 = 2e-5;
/// A disc with a hole touching its circle from inside at `RUN_TOUCH` (a vertex of four arcs
/// where the big circle's arcs meet), and a point `RUN_TIP` from which the line supporting
/// the disc touches it there exactly (find ix's frame in place): the disc's radius, the
/// hole's, and the tip's distance along the circle's tangent at the touch.
const RUN_DISC: f64 = 5;
const RUN_HOLE: f64 = 2;
const RUN_TOUCH: Vec2 = .{ 3, 4 };
const RUN_TIP_ALONG: f64 = 2;
/// Find jj's family: a unit disc's quarter arc from (1, 0) ending at a vertex inside its
/// circle by each of `END_DEPTHS` zones along `END_AT` (straight up), or at `END_ROUNDED`,
/// inside it by a rounding (|v|² = 1 − 5.3e-17); a neighbour `END_ALONG` (zones) past the
/// end along the arc's way on, at each of `END_HEIGHTS` times the depth under the circle's
/// point there (0 on its tangent, 1 level with the vertex, between them in the band, 2
/// under the vertex), on the arc's loop after the vertex or a corner of a second sheet.
const END_DEPTHS = [_]f64{ 0.5, 0.9 };
const END_HEIGHTS = [_]f64{ 0, 0.5, 1, 2 };
const END_ALONG = [_]f64{ 2.5, 100 };
const END_ROUNDED: Vec2 = .{ 0.28, 0.96 };
/// The rounded end's neighbours: on its tangent, and half a zone under it.
const END_ROUNDED_DROPS = [_]f64{ 0, 0.5 };
/// How near the hull's corner lies to the arc's own end: the rounding at the unit disc.
const END_CORNER_CLOSE: f64 = 1e-15;
/// Find jk's family: the arc of the circle of radius `BIND_R` about the origin from
/// `BIND_ARC[0]` to `BIND_ARC[1]` (on it exactly, or its vertices `BIND_DEPTHS` zones
/// inside it), lines from its ends down to `BIND_BASE`; a corner of a second sheet each of
/// `BIND_HEIGHTS` zones off the circle (outside positive) and `BIND_ALONG` zones along it
/// past either end of the arc (negative: inside the arc's range, before its end; 0: on the
/// end's radius).
const BIND_R: f64 = 5;
const BIND_ARC = [2]Vec2{ .{ 3, 4 }, .{ -3, 4 } };
const BIND_BASE = [2]Vec2{ .{ -1, -5 }, .{ 1, -5 } };
const BIND_HEIGHTS = [_]f64{ -1.5, -0.9, -0.5, 0.5, 0.9, 1.5 };
const BIND_ALONG = [_]f64{ -2.5, 0, 2.5 };
const BIND_DEPTHS = [_]f64{ 0, 0.5 };
/// How near a hull's corner lies to the neighbour it is (a vertex's own point), and how
/// far the nearest lies from a neighbour that is no corner.
const BIND_CORNER_CLOSE: f64 = 1e-12;
const BIND_NO_CORNER: f64 = 1e-9;
/// Find kd's family: two chains of arcs of one circle of radius `GAP_R` about the origin,
/// the first from `GAP_ANGLES[0]` to `GAP_ANGLES[1]`, a line across the gap, the second on
/// from `GAP_ALONG` zones further round to `GAP_ANGLES[2]`, and the chord back. The first
/// chain's end lies each of `GAP_HEIGHTS` zones off the circle (outside positive), the
/// second's start each of `GAP_DEPTHS` zones inside it (0.13 and 0.075 near find kd's), or
/// the other way round.
const GAP_R: f64 = 5;
const GAP_ANGLES = [3]f64{ -0.6, 0.3, 2.2 };
const GAP_HEIGHTS = [_]f64{ -0.5, 0, 0.13, 0.5, 0.9 };
const GAP_DEPTHS = [_]f64{ 0, 0.075, 0.5 };
const GAP_ALONG = [_]f64{ 3, 30, 1000 };
/// The test of a seam near another sheet's arc: a square plate's side, the radius of the hole in
/// its middle, and of the disc in the hole.
const SEAM_PLATE: f64 = 10;
const SEAM_HOLE: f64 = 2;
const SEAM_DISC: f64 = 1;

/// A case's hull in place: its corners, straight edges, runs of arcs and area.
const Expect = struct { corners: usize, lines: usize, arc_runs: usize, area: f64 };
/// A fuzz chain's ring point: the point, and the edge from it an arc of this bulge (its
/// centre a share of the half-chord off the chord's middle, fuzz_test.zig's `sheet`).
const Spec = struct { p: Vec2, bulge: ?f64 = null, ccw: bool = false };

/// The moves a case is hulled under: in place, turned by an angle no axis is aligned with,
/// a quarter and a half, mirrored in x and in y (a sheet's plane kept), far out, and far
/// out turned and mirrored.
fn moves() [8]Affine {
    const out = Affine.translate(FAR);
    const turn = Affine.rotate(vec.Z3, TURN);
    return .{
        Affine.identity,
        turn,
        Affine.rotate(vec.Z3, PI / 2.0),
        Affine.rotate(vec.Z3, PI),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        out,
        out.compose(&turn.compose(&Affine.mirror(vec.Y3))),
    };
}

/// What a hull is, frame aside: its corners (the vertices that are not smooth: a seam
/// where the build splits a circle decides nothing, and a turn moves it along the arc),
/// its straight edges, its runs of arcs between corners, and its area.
const Shape = struct {
    corners: std.ArrayList(Vec2) = .empty,
    lines: usize = 0,
    arc_runs: usize = 0,
    area: f64 = 0,

    fn of(body: *const Body) !Shape {
        var shape: Shape = .{};
        errdefer shape.deinit();
        var smooth = try smooth_mod.Smooth.init(talloc.allocator(), body);
        defer smooth.deinit(talloc.allocator());
        var arcs: usize = 0;
        var smooth_count: usize = 0;
        for (body.edges.items) |e| {
            if (e.flags.tombstone) continue;
            if (e.curve.kind == .circle) arcs += 1 else shape.lines += 1;
        }
        for (body.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            if (smooth.at(@fromBackingInt(@intCast(i)))) {
                smooth_count += 1;
                continue;
            }
            const p = body.geometry.point(v.point);
            try shape.corners.append(talloc.allocator(), .{ p[0], p[1] });
        }
        shape.arc_runs = arcs - smooth_count;
        shape.area = try helpers.areaOf(body);
        return shape;
    }

    fn deinit(self: *Shape) void {
        self.corners.deinit(talloc.allocator());
    }
};

fn movedPoint(m: *const Affine, p: Vec2) Vec2 {
    const q = m.point(.{ p[0], p[1], 0 });
    return .{ q[0], q[1] };
}

/// The hull of `sheets` moved by `m`, in `order`, is the hull in place moved: as many
/// corners, each the base's moved within `CORNER_CLOSE`, as many straight edges and runs
/// of arcs, and the area to rounding.
fn expectMovedHull(base: *const Shape, sheets: []const *const Body, m: *const Affine, reversed: bool) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var moved: [4]Body = undefined;
    var made: usize = 0;
    defer for (moved[0..made]) |*b| b.deinit();
    for (sheets) |s| {
        moved[made] = try transform.transform(talloc.allocator(), s, m, .{}, &diag);
        made += 1;
    }
    var ptrs: [4]*const Body = undefined;
    for (0..made) |i| ptrs[i] = &moved[if (reversed) made - 1 - i else i];
    var h = try hull.hull(talloc.allocator(), ptrs[0..made], .{}, &diag);
    defer h.deinit();
    try helpers.expectValid(&h);
    try testing.expect(try query.isConvex(&h, &diag));
    var shape = try Shape.of(&h);
    defer shape.deinit();
    try testing.expectApproxEqAbs(base.area, shape.area, AREA_CLOSE * @max(1, base.area));
    try testing.expectEqual(base.corners.items.len, shape.corners.items.len);
    try testing.expectEqual(base.lines, shape.lines);
    try testing.expectEqual(base.arc_runs, shape.arc_runs);
    for (base.corners.items) |p| {
        const want = movedPoint(m, p);
        var nearest: f64 = std.math.inf(f64);
        for (shape.corners.items) |q| nearest = @min(nearest, vec.distance2(want, q));
        errdefer std.debug.print("corner {any} moved to {any}: nearest {e}\n", .{ p, want, nearest });
        try testing.expect(nearest <= CORNER_CLOSE);
    }
}

/// Under every move and both orders the hull of `sheets` is its hull in place moved, the
/// hull of that hull is itself, and it is `want` where given (its area within
/// `area_close`).
fn expectFamily(sheets: []const *const Body, want: ?Expect, area_close: f64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var h = try hull.hull(talloc.allocator(), sheets, .{}, &diag);
    defer h.deinit();
    try helpers.expectValid(&h);
    // The sheets reordered: in another order, their loops in another and started elsewhere
    try oracle.expectReordered(sheets, .hull, &h, null, oracle.reorderSeed(sheets, .hull));
    var base = try Shape.of(&h);
    defer base.deinit();
    errdefer std.debug.print("in place: {d} corners, {d} lines, {d} arc runs, area {d}\n", .{ base.corners.items.len, base.lines, base.arc_runs, base.area });
    for (moves(), 0..) |m, i| for ([_]bool{ false, true }) |reversed| {
        errdefer std.debug.print("move {d}, reversed {}\n", .{ i, reversed });
        try expectMovedHull(&base, sheets, &m, reversed);
    };
    // The hull of the hull is itself within the zone (its tangent points now vertices on
    // its lines; an arc's piece that passed its neighbours' line by more than the zone may
    // pass the line between its own ends, now vertices, by less, and is left off then)
    var again = try hull.hull(talloc.allocator(), &.{&h}, .{}, &diag);
    defer again.deinit();
    try helpers.expectValid(&again);
    try testing.expect(try query.isConvex(&again, &diag));
    try testing.expectApproxEqAbs(base.area, try helpers.areaOf(&again), ZONE * @max(1, base.area));
    if (want == null) return;
    try testing.expectEqual(want.?.corners, base.corners.items.len);
    try testing.expectEqual(want.?.lines, base.lines);
    try testing.expectEqual(want.?.arc_runs, base.arc_runs);
    try testing.expectApproxEqAbs(want.?.area, base.area, area_close);
}

/// Under every move and both orders the hull of `sheets` is refused `at_tolerance`, and
/// in place with the sheets reordered (`oracle.expectReordered`).
fn expectRefusedAtTolerance(sheets: []const *const Body) !void {
    try oracle.expectReordered(sheets, .hull, null, .at_tolerance, oracle.reorderSeed(sheets, .hull));
    for (moves(), 0..) |m, i| for ([_]bool{ false, true }) |reversed| {
        errdefer std.debug.print("move {d}, reversed {}\n", .{ i, reversed });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var moved: [4]Body = undefined;
        var made: usize = 0;
        defer for (moved[0..made]) |*b| b.deinit();
        for (sheets) |s| {
            moved[made] = try transform.transform(talloc.allocator(), s, &m, .{}, &diag);
            made += 1;
        }
        var ptrs: [4]*const Body = undefined;
        for (0..made) |k| ptrs[k] = &moved[if (reversed) made - 1 - k else k];
        try testing.expectError(error.Degenerate, hull.hull(talloc.allocator(), ptrs[0..made], .{}, &diag));
        try testing.expectEqual(diagnostics.Code.at_tolerance, diag.findings.items[diag.findings.items.len - 1].code);
    };
}

fn disc(r: f64, c: Vec2) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var d = try primitives.circle(talloc.allocator(), tol, r, &diag);
    defer d.deinit();
    return transform.transform(talloc.allocator(), &d, &Affine.translate(.{ c[0], c[1], 0 }), .{}, &diag);
}

fn polygon(points: []const Vec2) !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return primitives.polygon(talloc.allocator(), tol, points, &diag);
}

/// The area of the hull of discs of radius `r1` and `r2` whose centres are `d` apart: the
/// two arcs' sectors beyond the tangents, the trapezoid between the tangent points' chords.
fn twoDiscsArea(r1: f64, r2: f64, d: f64) f64 {
    // The tangents leave at `cos θ = (r1 − r2)/d` from the line of centres
    const theta = std.math.acos((r1 - r2) / d);
    const side = @sqrt(d * d - (r1 - r2) * (r1 - r2));
    // Sector of the first over 2π − 2θ, of the second over 2θ, and the quadrilateral of the
    // centres and the tangent points twice (each a right trapezoid of height `side`)
    return r1 * r1 * (PI - theta) + r2 * r2 * theta + side * (r1 + r2);
}

test "hull: a disc, turned 0.3 and a quarter, is the disc turned (its arcs, not its extreme points along the axes)" {
    // Each arc gave its ends and the extreme points along the frame's axes it reaches: in
    // place the square of area 2r² through (±r, 0) and (0, ±r), turned 0.3 a hexagon
    var d = try disc(2, .{ 0, 0 });
    defer d.deinit();
    try expectFamily(&.{&d}, .{ .corners = 0, .lines = 0, .arc_runs = 0, .area = 4 * PI }, 1e-12);
    // A disc beside a point outside it: the point and the arc between the tangents from it
    var tip = try polygon(&.{ .{ 4.5, -0.01 }, .{ 5, 0 }, .{ 4.5, 0.01 } });
    defer tip.deinit();
    const theta = std.math.acos(@as(f64, 2.0 / 5.0));
    const want = 4 * (PI - theta) + 2 * @sqrt(21.0);
    try expectFamily(&.{ &d, &tip }, .{ .corners = 3, .lines = 2, .arc_runs = 1, .area = want }, 1e-12);
}

test "hull: two discs apart, overlapping and united, beside a square, along a square's side, turned, mirrored, far out and in either order" {
    var a = try disc(1, .{ 0, 0 });
    defer a.deinit();
    var b = try disc(2, .{ 5, 1 });
    defer b.deinit();
    try expectFamily(&.{ &a, &b }, .{ .corners = 4, .lines = 2, .arc_runs = 2, .area = twoDiscsArea(2, 1, @sqrt(26.0)) }, 1e-12);

    // United into one sheet, their notches concave: left inside
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var c = try disc(1.5, .{ 2.5, 0 });
    defer c.deinit();
    var big = try disc(2, .{ 0, 0 });
    defer big.deinit();
    var both = try boolean.boolean(talloc.allocator(), &.{ &big, &c }, .@"union", .{}, &diag);
    defer both.deinit();
    try expectFamily(&.{&both}, .{ .corners = 4, .lines = 2, .arc_runs = 2, .area = twoDiscsArea(2, 1.5, 2.5) }, 1e-12);

    // A square and a disc beside it: tangents from its corners
    var sq = try polygon(&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
    defer sq.deinit();
    var e = try disc(1.5, .{ 7, 2 });
    defer e.deinit();
    // The tangents from (4, 0) and (4, 4) to the disc about (7, 2): the square, the
    // triangle of the two corners and the centre, the two right triangles of each corner,
    // its tangent point and the centre, and the sector beyond the tangent points
    const reach = @sqrt(13.0 - 1.5 * 1.5);
    const sweep = 2 * PI - 2 * std.math.atan2(@as(f64, 2.0), 3.0) - 2 * std.math.acos(1.5 / @sqrt(@as(f64, 13.0)));
    const sq_e = 16 + 6 + 1.5 * reach + 1.5 * 1.5 / 2.0 * sweep;
    try expectFamily(&.{ &sq, &e }, .{ .corners = 6, .lines = 5, .arc_runs = 1, .area = sq_e }, 1e-9);

    // A disc on a square's top, its sides tangent to the disc's sides: exact ties of
    // corners, tangent points and the disc's own vertices on one line
    var unit = try polygon(&.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 }, .{ 0, 2 } });
    defer unit.deinit();
    var top = try disc(1, .{ 1, 3 });
    defer top.deinit();
    try expectFamily(&.{ &unit, &top }, .{ .corners = 4, .lines = 3, .arc_runs = 1, .area = 6 + PI / 2.0 }, 1e-12);
}

/// The area of the hull of `sheets` in place.
fn hullArea(sheets: []const *const Body) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var h = try hull.hull(talloc.allocator(), sheets, .{}, &diag);
    defer h.deinit();
    return helpers.areaOf(&h);
}

test "hull: convex arcs kept, concave arcs left inside (a rounded square, a bitten square, a crescent)" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // A square with rounded corners is its own hull
    const r = 0.5;
    const edges = [_]primitives.OutlineEdge{
        .{ .a = .{ r, 0 }, .b = .{ 4 - r, 0 } },
        .{ .a = .{ 4 - r, 0 }, .b = .{ 4, r }, .arc = .{ .c = .{ 4 - r, r }, .r = r, .ccw = true } },
        .{ .a = .{ 4, r }, .b = .{ 4, 4 - r } },
        .{ .a = .{ 4, 4 - r }, .b = .{ 4 - r, 4 }, .arc = .{ .c = .{ 4 - r, 4 - r }, .r = r, .ccw = true } },
        .{ .a = .{ 4 - r, 4 }, .b = .{ r, 4 } },
        .{ .a = .{ r, 4 }, .b = .{ 0, 4 - r }, .arc = .{ .c = .{ r, 4 - r }, .r = r, .ccw = true } },
        .{ .a = .{ 0, 4 - r }, .b = .{ 0, r } },
        .{ .a = .{ 0, r }, .b = .{ r, 0 }, .arc = .{ .c = .{ r, r }, .r = r, .ccw = true } },
    };
    var rounded = try primitives.outlines(talloc.allocator(), tol, &.{&edges}, &diag);
    defer rounded.deinit();
    try expectFamily(&.{&rounded}, .{ .corners = 8, .lines = 4, .arc_runs = 4, .area = 16 - (4 - PI) * r * r }, 1e-12);

    // A square bitten at a corner by a disc: the bite's arc is concave, the hull a pentagon
    var sq = try polygon(&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
    defer sq.deinit();
    var bite = try disc(1, .{ 4, 4 });
    defer bite.deinit();
    var bitten = try boolean.boolean(talloc.allocator(), &.{ &sq, &bite }, .difference, .{}, &diag);
    defer bitten.deinit();
    try expectFamily(&.{&bitten}, .{ .corners = 5, .lines = 5, .arc_runs = 0, .area = 15.5 }, 1e-12);

    // A crescent, a disc less one beside it: its outer arc and the segment across its horns
    var outer = try disc(2, .{ 0, 0 });
    defer outer.deinit();
    var inner = try disc(2, .{ 1, 0 });
    defer inner.deinit();
    var crescent = try boolean.boolean(talloc.allocator(), &.{ &outer, &inner }, .difference, .{}, &diag);
    defer crescent.deinit();
    // The horns at x = 0.5, y = ±√3.75; the major arc's segment beyond the chord
    const half = std.math.acos(@as(f64, 0.5 / 2.0));
    const segment = 4 * (2 * PI - 2 * half - @sin(2 * PI - 2 * half)) / 2.0;
    try expectFamily(&.{&crescent}, .{ .corners = 2, .lines = 1, .arc_runs = 1, .area = segment }, 1e-12);
}

test "hull: a vertex or an arc within the zone of the rest is left off it, past the zone kept, turned, mirrored and far out" {
    var d = try disc(1, .{ 0, 0 });
    defer d.deinit();
    // A thin spike from inside the disc, its tip half a zone out (on the arc) and three out
    // (a corner, with two tangents √(2·3e-5) long)
    for ([_]struct { out: f64, corners: usize }{ .{ .out = 0.5, .corners = 0 }, .{ .out = 3, .corners = 3 } }) |case| {
        errdefer std.debug.print("tip {d} zones out\n", .{case.out});
        const tip = 1 + case.out * ZONE;
        var spike = try polygon(&.{ .{ 0.5, -0.01 }, .{ tip * @cos(0.2), tip * @sin(0.2) }, .{ 0.5, 0.01 } });
        defer spike.deinit();
        const area = try hullArea(&.{ &d, &spike });
        try expectFamily(&.{ &d, &spike }, .{ .corners = case.corners, .lines = if (case.corners == 0) 0 else 2, .arc_runs = if (case.corners == 0) 0 else 1, .area = area }, 0);
        try testing.expectApproxEqAbs(PI, area, 1e-6);
    }
    // A disc under a square's bottom, past it by half a zone (the square) and by three (the
    // two tangents from the bottom corners meeting at the disc's bottom: the arc between
    // them turns 3e-5, its sagitta over its chord 1e-10, so it is that chord; an arc run
    // there before the walk of 2026-12-11)
    var sq = try polygon(&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } });
    defer sq.deinit();
    for ([_]struct { out: f64, corners: usize, lines: usize, arc_runs: usize }{ .{ .out = 0.5, .corners = 4, .lines = 4, .arc_runs = 0 }, .{ .out = 3, .corners = 5, .lines = 5, .arc_runs = 0 } }) |case| {
        errdefer std.debug.print("disc {d} zones past the bottom\n", .{case.out});
        var under = try disc(1, .{ 2, 1 - case.out * ZONE });
        defer under.deinit();
        const area = try hullArea(&.{ &sq, &under });
        try expectFamily(&.{ &sq, &under }, .{ .corners = case.corners, .lines = case.lines, .arc_runs = case.arc_runs, .area = area }, 0);
        try testing.expectApproxEqAbs(@as(f64, 16), area, 1e-3);
    }
    // At the zone exactly: the tip bound to the disc's circle is refused wherever it lies
    // (`Walk.bind`); the disc's bottom, two tangents meeting the zone under the square's
    // side, is the sheet build's straight run (D28's fourth exception: points against
    // lines), the square or refused at the tolerance where the frame rounds it across
    // (refused everywhere before the walk of 2026-12-11, by the arc's lead over its
    // neighbours' line, which the walk no longer measures)
    var spike = try polygon(&.{ .{ 0.5, -0.01 }, .{ (1 + ZONE) * @cos(0.2), (1 + ZONE) * @sin(0.2) }, .{ 0.5, 0.01 } });
    defer spike.deinit();
    try expectRefusedAtTolerance(&.{ &d, &spike });
    var under = try disc(1, .{ 2, 1 - ZONE });
    defer under.deinit();
    try expectMadeOrRefused(&.{ &sq, &under }, 16);
}

test "hull: a circle's seam is no point of it: a hole whose seam lies the zone from another sheet's arc has the hull it has with the seam elsewhere" {
    // As a point it was at the tolerance from the disc's circle, and the hull refused for where
    // the build split the hole
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var square = try polygon(&.{ .{ 0, 0 }, .{ SEAM_PLATE, 0 }, .{ SEAM_PLATE, SEAM_PLATE }, .{ 0, SEAM_PLATE } });
    defer square.deinit();
    const c: Vec2 = .{ SEAM_PLATE / 2, SEAM_PLATE / 2 };
    var hole = try disc(SEAM_HOLE, c);
    defer hole.deinit();
    var plate = try boolean.boolean(talloc.allocator(), &.{ &square, &hole }, .difference, .{}, &diag);
    defer plate.deinit();
    // Where the build split the circle, whichever points those are
    var smooth = try smooth_mod.Smooth.init(talloc.allocator(), &plate);
    defer smooth.deinit(talloc.allocator());
    var seams: usize = 0;
    for (0..plate.vertices.items.len) |i| {
        if (!smooth.at(.of(i))) continue;
        seams += 1;
        const p = plate.point(.of(i));
        const share = 1 - (SEAM_DISC + ZONE) / SEAM_HOLE;
        var beside = try disc(SEAM_DISC, .{ c[0] + (p[0] - c[0]) * share, c[1] + (p[1] - c[1]) * share });
        defer beside.deinit();
        try expectFamily(&.{ &plate, &beside }, .{ .corners = 4, .lines = 4, .arc_runs = 0, .area = SEAM_PLATE * SEAM_PLATE }, 1e-12);
    }
    try testing.expect(seams > 0);
}

/// Under every move and both orders the hull of `sheets` is refused `at_tolerance`, or
/// made with area `area` to the zone along its outline.
fn expectMadeOrRefused(sheets: []const *const Body, area: f64) !void {
    for (moves() ++ eighthMoves(), 0..) |m, i| for ([_]bool{ false, true }) |reversed| {
        errdefer std.debug.print("move {d}, reversed {}\n", .{ i, reversed });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var moved: [4]Body = undefined;
        var made: usize = 0;
        defer for (moved[0..made]) |*b| b.deinit();
        for (sheets) |s| {
            moved[made] = try transform.transform(talloc.allocator(), s, &m, .{}, &diag);
            made += 1;
        }
        var ptrs: [4]*const Body = undefined;
        for (0..made) |k| ptrs[k] = &moved[if (reversed) made - 1 - k else k];
        var h = hull.hull(talloc.allocator(), ptrs[0..made], .{}, &diag) catch |err| {
            try testing.expectEqual(error.Degenerate, err);
            try testing.expectEqual(diagnostics.Code.at_tolerance, diag.findings.items[diag.findings.items.len - 1].code);
            continue;
        };
        defer h.deinit();
        try testing.expectApproxEqAbs(area, try helpers.areaOf(&h), try zoneArea(&h));
    };
}

/// More moves for a family: turned 45° and three eighths, a quarter mirrored, the chain
/// fuzzer's moves for finds ix, iy and iz (2e6 out), 1e3 out turned 0.3, far out turned
/// 45° and mirrored, 2e6 out turned 45° and mirrored, and the tiny turns (find jb's
/// shifted, 1e-3 mirrored, 1e-9 far out).
fn eighthMoves() [13]Affine {
    const out = Affine.translate(FAR);
    const farther = Affine.translate(IZ_SHIFT);
    const eighth = Affine.rotate(vec.Z3, PI / 4.0);
    const turned_mirrored = Affine.rotate(vec.Z3, -PI / 4.0).compose(&Affine.mirror(vec.X3));
    return .{
        eighth,
        Affine.rotate(vec.Z3, 3.0 * PI / 4.0).compose(&Affine.mirror(vec.X3)),
        Affine.rotate(vec.Z3, PI / 2.0).compose(&Affine.mirror(vec.Y3)),
        Affine.translate(IX_SHIFT).compose(&Affine.rotate(vec.Z3, IX_TURN)),
        Affine.translate(IY_SHIFT).compose(&Affine.rotate(vec.Z3, IY_TURN)),
        farther.compose(&Affine.rotate(vec.Z3, IZ_TURN)),
        Affine.translate(NEAR_OUT).compose(&Affine.rotate(vec.Z3, TURN)),
        out.compose(&eighth),
        out.compose(&turned_mirrored),
        farther.compose(&turned_mirrored),
        Affine.translate(JB_SHIFT).compose(&Affine.rotate(vec.Z3, TINY_TURNS[1])),
        Affine.rotate(vec.Z3, TINY_TURNS[2]).compose(&Affine.mirror(vec.Y3)),
        out.compose(&Affine.rotate(vec.Z3, TINY_TURNS[0])),
    };
}

/// `expectFamily`, and under `eighthMoves` in both orders the hull in place moved, holding
/// the sheets (its area theirs at least) and the hull of the hull itself within the zone.
fn expectEighthFamily(sheets: []const *const Body, want: ?Expect, area_close: f64) !void {
    try expectFamily(sheets, want, area_close);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var h = try hull.hull(talloc.allocator(), sheets, .{}, &diag);
    defer h.deinit();
    var base = try Shape.of(&h);
    defer base.deinit();
    // Holding the sheets but for arcs within the zone of their chords (step 4)
    for (sheets) |sheet| try testing.expect(try helpers.areaOf(sheet) <= base.area + try zoneArea(&h));
    for (eighthMoves(), 0..) |m, i| for ([_]bool{ false, true }) |reversed| {
        errdefer std.debug.print("eighth move {d}, reversed {}\n", .{ i, reversed });
        try expectMovedHull(&base, sheets, &m, reversed);
        var moved = try transform.transform(talloc.allocator(), &h, &m, .{}, &diag);
        defer moved.deinit();
        try testing.expectApproxEqAbs(base.area, try hullArea(&.{&moved}), ZONE * @max(1, base.area));
    };
}

/// The chain that made `sheet` (`ixSheet`, `iySheet`, `izSheet`, `jaSheet`, `jbSheet`)
/// moved whole by every
/// move, its hull, and the hull of that, the area of `sheet`'s and its hull's.
fn expectChainMoved(comptime sheetOf: anytype, sheet: *const Body) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var h = try hull.hull(talloc.allocator(), &.{sheet}, .{}, &diag);
    defer h.deinit();
    const want = try helpers.areaOf(&h);
    const want_again = try hullArea(&.{&h});
    for (moves() ++ eighthMoves(), 0..) |m, i| {
        errdefer std.debug.print("the chain moved by move {d}\n", .{i});
        var moved = try sheetOf(&m, &diag);
        defer moved.deinit();
        var moved_hull = try hull.hull(talloc.allocator(), &.{&moved}, .{}, &diag);
        defer moved_hull.deinit();
        try testing.expectApproxEqAbs(want, try helpers.areaOf(&moved_hull), AREA_CLOSE * @max(1, want));
        try testing.expectApproxEqAbs(want_again, try hullArea(&.{&moved_hull}), AREA_CLOSE * @max(1, want_again));
    }
}

/// The ring's edges, in `out`.
fn ringOf(spec: []const Spec, out: []primitives.OutlineEdge) []const primitives.OutlineEdge {
    for (spec, 0..) |sp, k| {
        const a = sp.p;
        const b = spec[(k + 1) % spec.len].p;
        out[k] = .{ .a = a, .b = b };
        if (sp.bulge) |bulge| {
            const half = vec.scale2(vec.sub2(b, a), 0.5);
            const c = vec.add2(vec.add2(a, half), vec.scale2(vec.perp2(half), bulge));
            out[k].arc = .{ .c = c, .r = vec.distance2(a, c), .ccw = sp.ccw };
        }
    }
    return out[0..spec.len];
}

test "hull: the fuzzer's chains (2026-12-11): a vertex on its arc's circle, tangent points kept as vertices, two circles crossing where an arc starts, a circle passing again, a circle on the line at the walk's direction or past it, round joins, circles touching at a vertex, a circle on the line behind" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // An arc's piece measured against the line from the arc before to a vertex on that
    // arc's own circle (a tangent there, not the neighbours' line): left off, 24.37 where
    // the hull is 27.72
    var e0: [6]primitives.OutlineEdge = undefined;
    const r0 = ringOf(&.{ .{ .p = .{ 1, 4 } }, .{ .p = .{ 0, 6 } }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 5, 0 }, .bulge = 1 }, .{ .p = .{ 4, 1 }, .bulge = 1 }, .{ .p = .{ 6, 4 } } }, &e0);
    var s0 = try primitives.outlines(talloc.allocator(), tol, &.{r0}, &diag);
    defer s0.deinit();
    try expectFamily(&.{&s0}, null, 0);
    // Hulls of hulls: a vertex on the line leaving an arc's last vertex, past it by a
    // rounding, ahead (taken: dropped, the hull 44.19 for 46.82) and behind (where the walk
    // came from: taken, the hull 4.31 for 8.00)
    var e1: [8]primitives.OutlineEdge = undefined;
    var e2: [6]primitives.OutlineEdge = undefined;
    var e3: [5]primitives.OutlineEdge = undefined;
    const r1 = ringOf(&.{ .{ .p = .{ 1, 1 } }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 3, 1 } }, .{ .p = .{ 6, 4 } }, .{ .p = .{ 5, 6 }, .bulge = -1 }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 0, 0 } }, .{ .p = .{ 6, 1 } } }, &e1);
    const r2 = ringOf(&.{ .{ .p = .{ 2, 5 } }, .{ .p = .{ 4, 3 }, .bulge = 0.5 }, .{ .p = .{ 6, 6 } }, .{ .p = .{ 6, 1 } }, .{ .p = .{ 5, 0 } }, .{ .p = .{ 5, 0 }, .bulge = 0.5 } }, &e2);
    const r3 = ringOf(&.{ .{ .p = .{ 6, 1 } }, .{ .p = .{ 4, 1 } }, .{ .p = .{ 6, 6 } }, .{ .p = .{ 4, 3 } }, .{ .p = .{ 4, 0 } } }, &e3);
    var s1 = try primitives.outlines(talloc.allocator(), tol, &.{ r1, r2, r3 }, &diag);
    defer s1.deinit();
    try expectFamily(&.{&s1}, null, 0);
    var e4: [7]primitives.OutlineEdge = undefined;
    const r4 = ringOf(&.{ .{ .p = .{ 4, 3 } }, .{ .p = .{ 1, 4 }, .bulge = -0.5 }, .{ .p = .{ 2, 3 } }, .{ .p = .{ 1, 1 } }, .{ .p = .{ 5, 5 } }, .{ .p = .{ 4, 3 } }, .{ .p = .{ 0, 5 } } }, &e4);
    var s4 = try primitives.outlines(talloc.allocator(), tol, &.{r4}, &diag);
    defer s4.deinit();
    try expectFamily(&.{&s4}, null, 0);
    // Two circles crossing where one's arc ends and the other's starts, the second's circle
    // past the first's when the walk came onto it: the step between them was not taken,
    // and the hull turned back at the crossing (not convex)
    const offset = @import("offset.zig");
    var a1: [5]primitives.OutlineEdge = undefined;
    var a2: [8]primitives.OutlineEdge = undefined;
    const ra1 = ringOf(&.{ .{ .p = .{ 5, 3 } }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 6, 3 } }, .{ .p = .{ 1, 2 } }, .{ .p = .{ 5, 3 } } }, &a1);
    const ra2 = ringOf(&.{ .{ .p = .{ 4, 3 } }, .{ .p = .{ 5, 4 }, .bulge = -1 }, .{ .p = .{ 3, 5 } }, .{ .p = .{ 4, 0 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 6, 2 } }, .{ .p = .{ 2, 4 } }, .{ .p = .{ 2, 0 } } }, &a2);
    var first = try primitives.outlines(talloc.allocator(), tol, &.{ ra1, ra2 }, &diag);
    defer first.deinit();
    var off = try offset.offset(talloc.allocator(), &first, -1, .square, 4, .{}, &diag);
    defer off.deinit();
    var b1: [3]primitives.OutlineEdge = undefined;
    var b2: [8]primitives.OutlineEdge = undefined;
    var b3: [5]primitives.OutlineEdge = undefined;
    const rb1 = ringOf(&.{ .{ .p = .{ 1, 1 } }, .{ .p = .{ 2, 3 }, .bulge = 1 }, .{ .p = .{ 2, 6 } } }, &b1);
    const rb2 = ringOf(&.{ .{ .p = .{ 5, 1 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 1, 0 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 6, 5 } }, .{ .p = .{ 6, 1 } }, .{ .p = .{ 4, 0 } } }, &b2);
    const rb3 = ringOf(&.{ .{ .p = .{ 5, 2 } }, .{ .p = .{ 6, 2 }, .bulge = 1 }, .{ .p = .{ 2, 6 } }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 0, 1 } } }, &b3);
    var second = try primitives.outlines(talloc.allocator(), tol, &.{ rb1, rb2, rb3 }, &diag);
    defer second.deinit();
    var u = try boolean.boolean(talloc.allocator(), &.{ &off, &second }, .@"union", .{}, &diag);
    defer u.deinit();
    try expectFamily(&.{&u}, null, 0);
    // From a vertex, a circle past its line where its arc is not, which passes again within
    // the half turn before the arc's own first vertex: the hull went to the vertex and
    // turned back onto the arc there (not convex)
    var f1: [5]primitives.OutlineEdge = undefined;
    var f2: [3]primitives.OutlineEdge = undefined;
    const rf1 = ringOf(&.{ .{ .p = .{ 5, 0 } }, .{ .p = .{ 2, 5 } }, .{ .p = .{ 0, 0 }, .bulge = -1, .ccw = true }, .{ .p = .{ 2, 0 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 5, 1 } } }, &f1);
    const rf2 = ringOf(&.{ .{ .p = .{ 1, 3 } }, .{ .p = .{ 2, 4 }, .bulge = 1, .ccw = true }, .{ .p = .{ 6, 0 }, .bulge = 1 } }, &f2);
    var crossing = try primitives.outlines(talloc.allocator(), tol, &.{ rf1, rf2 }, &diag);
    defer crossing.deinit();
    try expectFamily(&.{&crossing}, null, 0);
    // From an arc's last vertex, the line on to another circle the line at the walk's
    // direction to rounding, past it: taken for a circle passing again, left, and the hull
    // went to that circle's first vertex and turned back onto it (not convex)
    var g1: [5]primitives.OutlineEdge = undefined;
    var g2: [6]primitives.OutlineEdge = undefined;
    var g3: [8]primitives.OutlineEdge = undefined;
    const rg1 = ringOf(&.{ .{ .p = .{ 5, 2 } }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 6, 4 } }, .{ .p = .{ 4, 0 } }, .{ .p = .{ 2, 6 } } }, &g1);
    const rg2 = ringOf(&.{ .{ .p = .{ 0, 0 }, .bulge = -1 }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 6, 5 } }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 3, 0 } } }, &g2);
    const rg3 = ringOf(&.{ .{ .p = .{ 6, 0 } }, .{ .p = .{ 2, 6 }, .bulge = -1 }, .{ .p = .{ 4, 6 }, .bulge = -0.5 }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 3, 6 }, .bulge = -1, .ccw = true }, .{ .p = .{ 1, 6 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 5, 5 } }, .{ .p = .{ 1, 5 } } }, &g3);
    var tangent = try primitives.outlines(talloc.allocator(), tol, &.{ rg1, rg2, rg3 }, &diag);
    defer tangent.deinit();
    try expectFamily(&.{&tangent}, null, 0);
    // A circle past an arc's line well beyond rounding, its own arc passing again past the
    // arc's range, taken for one on the line ahead: the hull went round the wrong way
    var h1: [8]primitives.OutlineEdge = undefined;
    var h2: [6]primitives.OutlineEdge = undefined;
    var h3: [7]primitives.OutlineEdge = undefined;
    const rh1 = ringOf(&.{ .{ .p = .{ 2, 5 }, .bulge = 1, .ccw = true }, .{ .p = .{ 5, 4 } }, .{ .p = .{ 6, 1 } }, .{ .p = .{ 0, 3 } }, .{ .p = .{ 1, 5 } }, .{ .p = .{ 0, 5 } }, .{ .p = .{ 3, 3 } }, .{ .p = .{ 4, 4 }, .bulge = -1, .ccw = true } }, &h1);
    const rh2 = ringOf(&.{ .{ .p = .{ 6, 0 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 5, 0 } }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 6, 0 } }, .{ .p = .{ 3, 6 } } }, &h2);
    const rh3 = ringOf(&.{ .{ .p = .{ 2, 5 } }, .{ .p = .{ 5, 0 }, .bulge = 1 }, .{ .p = .{ 4, 1 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 0, 3 } }, .{ .p = .{ 4, 4 }, .bulge = -0.5 }, .{ .p = .{ 6, 3 } }, .{ .p = .{ 5, 6 } } }, &h3);
    var drawn = try primitives.outlines(talloc.allocator(), tol, &.{ rh1, rh2, rh3 }, &diag);
    defer drawn.deinit();
    var rebuilt = try offset.offset(talloc.allocator(), &drawn, 0, .round, 3, .{}, &diag);
    defer rebuilt.deinit();
    try expectFamily(&.{&rebuilt}, null, 0);
    // Round joins: an arc's circle and the next touching one another and the walk's line
    // at their common vertex, the one taken for lying farther on by a rounding, and the walk
    // went back onto the arc it came from (in place, the hull 38.69 for 41.32)
    var k1: [6]primitives.OutlineEdge = undefined;
    var k2: [8]primitives.OutlineEdge = undefined;
    var k3: [4]primitives.OutlineEdge = undefined;
    const rk1 = ringOf(&.{ .{ .p = .{ 4, 1 } }, .{ .p = .{ 1, 1 }, .bulge = 1, .ccw = true }, .{ .p = .{ 5, 3 } }, .{ .p = .{ 5, 1 }, .bulge = 0.5 }, .{ .p = .{ 3, 4 }, .bulge = -0.5 }, .{ .p = .{ 0, 0 }, .bulge = 0.5, .ccw = true } }, &k1);
    const rk2 = ringOf(&.{ .{ .p = .{ 4, 0 }, .bulge = 1, .ccw = true }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 6, 6 } }, .{ .p = .{ 1, 0 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 3, 6 }, .bulge = -1 }, .{ .p = .{ 4, 2 } }, .{ .p = .{ 3, 5 } }, .{ .p = .{ 3, 1 } } }, &k2);
    const rk3 = ringOf(&.{ .{ .p = .{ 6, 2 } }, .{ .p = .{ 1, 5 } }, .{ .p = .{ 4, 1 } }, .{ .p = .{ 6, 5 } } }, &k3);
    var joined = try primitives.outlines(talloc.allocator(), tol, &.{ rk1, rk2, rk3 }, &diag);
    defer joined.deinit();
    var grown = try offset.offset(talloc.allocator(), &joined, 0.5, .round, 4, .{}, &diag);
    defer grown.deinit();
    try expectFamily(&.{&grown}, null, 0);
    // Two arcs from one vertex on circles touching there, one inside the other: the inner
    // taken where a turn put the two directions a rounding apart (30.21 for 30.52)
    var m1: [8]primitives.OutlineEdge = undefined;
    const rm1 = ringOf(&.{ .{ .p = .{ 6, 1 } }, .{ .p = .{ 4, 3 } }, .{ .p = .{ 0, 5 }, .bulge = -1, .ccw = true }, .{ .p = .{ 3, 6 } }, .{ .p = .{ 2, 4 } }, .{ .p = .{ 0, 2 }, .bulge = 0.5 }, .{ .p = .{ 6, 2 } }, .{ .p = .{ 3, 3 } } }, &m1);
    var touching = try primitives.outlines(talloc.allocator(), tol, &.{rm1}, &diag);
    defer touching.deinit();
    try expectFamily(&.{&touching}, null, 0);
    // A circle touching the line the walk came along behind it, past that line by a
    // rounding: passed over for good, where it passes the vertex again farther on (its arc
    // there), and the hull cut its corner (49.251 for 49.258)
    var n1: [4]primitives.OutlineEdge = undefined;
    var n2: [3]primitives.OutlineEdge = undefined;
    var n3: [7]primitives.OutlineEdge = undefined;
    var p1: [3]primitives.OutlineEdge = undefined;
    var p2: [4]primitives.OutlineEdge = undefined;
    var p3: [5]primitives.OutlineEdge = undefined;
    const rn1 = ringOf(&.{ .{ .p = .{ 1, 3 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 3, 2 } }, .{ .p = .{ 1, 2 } }, .{ .p = .{ 3, 6 } } }, &n1);
    const rn2 = ringOf(&.{ .{ .p = .{ 6, 4 } }, .{ .p = .{ 6, 4 } }, .{ .p = .{ 5, 6 } } }, &n2);
    const rn3 = ringOf(&.{ .{ .p = .{ 0, 5 } }, .{ .p = .{ 4, 2 } }, .{ .p = .{ 0, 3 } }, .{ .p = .{ 4, 0 } }, .{ .p = .{ 5, 6 } }, .{ .p = .{ 1, 4 } }, .{ .p = .{ 4, 1 }, .bulge = -1, .ccw = true } }, &n3);
    const rp1 = ringOf(&.{ .{ .p = .{ 4, 3 } }, .{ .p = .{ 0, 2 }, .bulge = -1 }, .{ .p = .{ 6, 1 } } }, &p1);
    const rp2 = ringOf(&.{ .{ .p = .{ 2, 4 } }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 0, 3 }, .bulge = 1 }, .{ .p = .{ 3, 5 } } }, &p2);
    const rp3 = ringOf(&.{ .{ .p = .{ 3, 0 } }, .{ .p = .{ 3, 4 } }, .{ .p = .{ 0, 2 } }, .{ .p = .{ 3, 2 } }, .{ .p = .{ 6, 0 } } }, &p3);
    var minuend = try primitives.outlines(talloc.allocator(), tol, &.{ rn1, rn2, rn3 }, &diag);
    defer minuend.deinit();
    var subtrahend = try primitives.outlines(talloc.allocator(), tol, &.{ rp1, rp2, rp3 }, &diag);
    defer subtrahend.deinit();
    var less = try boolean.boolean(talloc.allocator(), &.{ &minuend, &subtrahend }, .difference, .{}, &diag);
    defer less.deinit();
    try expectFamily(&.{&less}, null, 0);
}

/// Find ix's sheet: three self-touching rings with arcs, moved by `m`, grown 0.5 with round
/// joins and shrunk 0.5 with bevels (fuzz_test.zig's chain, moved whole by its first sheet).
pub fn ixSheet(m: *const Affine, diag: *Diagnostics) !Body {
    const offset = @import("offset.zig");
    var e1: [7]primitives.OutlineEdge = undefined;
    var e2: [7]primitives.OutlineEdge = undefined;
    var e3: [8]primitives.OutlineEdge = undefined;
    const r1 = ringOf(&.{ .{ .p = .{ 4, 0 } }, .{ .p = .{ 1, 6 } }, .{ .p = .{ 4, 2 } }, .{ .p = .{ 6, 4 } }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 1, 2 } }, .{ .p = .{ 2, 5 }, .bulge = 1, .ccw = true } }, &e1);
    const r2 = ringOf(&.{ .{ .p = .{ 2, 5 } }, .{ .p = .{ 5, 1 } }, .{ .p = .{ 6, 6 } }, .{ .p = .{ 1, 2 } }, .{ .p = .{ 4, 5 } }, .{ .p = .{ 1, 5 }, .bulge = -1, .ccw = true }, .{ .p = .{ 4, 1 } } }, &e2);
    const r3 = ringOf(&.{ .{ .p = .{ 0, 0 }, .bulge = 1 }, .{ .p = .{ 0, 1 }, .bulge = 1, .ccw = true }, .{ .p = .{ 4, 5 } }, .{ .p = .{ 0, 0 } }, .{ .p = .{ 0, 2 }, .bulge = 1 }, .{ .p = .{ 0, 4 } }, .{ .p = .{ 0, 6 }, .bulge = 1, .ccw = true }, .{ .p = .{ 3, 5 } } }, &e3);
    var drawn = try primitives.outlines(talloc.allocator(), tol, &.{ r1, r2, r3 }, diag);
    defer drawn.deinit();
    var rings = try transform.transform(talloc.allocator(), &drawn, m, .{}, diag);
    defer rings.deinit();
    var grown = try offset.offset(talloc.allocator(), &rings, 0.5, .round, 2, .{}, diag);
    defer grown.deinit();
    return offset.offset(talloc.allocator(), &grown, -0.5, .bevel, 2, .{}, diag);
}

/// Find iy's sheet: one self-crossing ring with an arc, moved by `m`, grown by `IY_CORNER`
/// with round joins (arcs of two zones at its corners).
pub fn iySheet(m: *const Affine, diag: *Diagnostics) !Body {
    const offset = @import("offset.zig");
    var e1: [7]primitives.OutlineEdge = undefined;
    const r1 = ringOf(&.{ .{ .p = .{ 1, 5 } }, .{ .p = .{ 6, 1 } }, .{ .p = .{ 0, 3 } }, .{ .p = .{ 4, 1 } }, .{ .p = .{ 5, 0 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 6, 5 } }, .{ .p = .{ 0, 5 } } }, &e1);
    var drawn = try primitives.outlines(talloc.allocator(), tol, &.{r1}, diag);
    defer drawn.deinit();
    var ring = try transform.transform(talloc.allocator(), &drawn, m, .{}, diag);
    defer ring.deinit();
    return offset.offset(talloc.allocator(), &ring, IY_CORNER, .round, -1e15, .{}, diag);
}

/// Find iz's sheet: one ring of three arcs, its last point its first, moved by `m`.
pub fn izSheet(m: *const Affine, diag: *Diagnostics) !Body {
    var e1: [4]primitives.OutlineEdge = undefined;
    const r1 = ringOf(&.{ .{ .p = .{ 5, 3 }, .bulge = -1, .ccw = true }, .{ .p = .{ 5, 1 }, .bulge = 1 }, .{ .p = .{ 6, 1 }, .bulge = -0.5 }, .{ .p = .{ 5, 3 } } }, &e1);
    var drawn = try primitives.outlines(talloc.allocator(), tol, &.{r1}, diag);
    defer drawn.deinit();
    return transform.transform(talloc.allocator(), &drawn, m, .{}, diag);
}

/// Find ja's sheet: one ring of three arcs, moved by `m`. Its hull's left side runs from
/// (3, 5) down to (3, 2), the line the circle about (6, 2) of radius 3 is tangent to at its
/// arc's last vertex (3, 2).
pub fn jaSheet(m: *const Affine, diag: *Diagnostics) !Body {
    var e1: [3]primitives.OutlineEdge = undefined;
    const r1 = ringOf(&.{ .{ .p = .{ 6, 5 }, .bulge = 1, .ccw = true }, .{ .p = .{ 3, 2 }, .bulge = 1, .ccw = true }, .{ .p = .{ 3, 5 }, .bulge = -0.5 } }, &e1);
    var drawn = try primitives.outlines(talloc.allocator(), tol, &.{r1}, diag);
    defer drawn.deinit();
    return transform.transform(talloc.allocator(), &drawn, m, .{}, diag);
}

/// Find jb's chain to its last hull, moved by `m`: a ring of four arcs hulled, united with
/// a ring of one arc and intersected with three rings. Its first hull passes (2, 6), where
/// the line from (5, 6) touches the circle about (2, 3) of radius 3 at its arc's last
/// vertex, and the line from (2, 6) down to (2, 3) touches the circle about (5, 3) of
/// radius 3 at its arc's first vertex.
pub fn jbSheet(m: *const Affine, diag: *Diagnostics) !Body {
    var e2: [4]primitives.OutlineEdge = undefined;
    const r2 = ringOf(&.{ .{ .p = .{ 2, 0 } }, .{ .p = .{ 4, 2 } }, .{ .p = .{ 1, 1 } }, .{ .p = .{ 2, 1 }, .bulge = -0.5, .ccw = true } }, &e2);
    var e3: [4]primitives.OutlineEdge = undefined;
    var e4: [3]primitives.OutlineEdge = undefined;
    var e5: [8]primitives.OutlineEdge = undefined;
    const r3 = ringOf(&.{ .{ .p = .{ 4, 3 }, .bulge = -1 }, .{ .p = .{ 2, 2 } }, .{ .p = .{ 2, 4 }, .bulge = 0.5, .ccw = true }, .{ .p = .{ 1, 3 } } }, &e3);
    const r4 = ringOf(&.{ .{ .p = .{ 5, 5 } }, .{ .p = .{ 6, 4 } }, .{ .p = .{ 4, 1 } } }, &e4);
    const r5 = ringOf(&.{ .{ .p = .{ 3, 4 } }, .{ .p = .{ 4, 3 } }, .{ .p = .{ 3, 6 } }, .{ .p = .{ 3, 3 }, .bulge = -1, .ccw = true }, .{ .p = .{ 5, 6 }, .bulge = 1 }, .{ .p = .{ 5, 1 } }, .{ .p = .{ 6, 5 }, .bulge = -0.5, .ccw = true }, .{ .p = .{ 1, 2 } } }, &e5);
    var first = try jbFirst(m, diag);
    defer first.deinit();
    var hulled = try hull.hull(talloc.allocator(), &.{&first}, .{}, diag);
    defer hulled.deinit();
    var d2 = try primitives.outlines(talloc.allocator(), tol, &.{r2}, diag);
    defer d2.deinit();
    var s2 = try transform.transform(talloc.allocator(), &d2, m, .{}, diag);
    defer s2.deinit();
    var d3 = try primitives.outlines(talloc.allocator(), tol, &.{ r3, r4, r5 }, diag);
    defer d3.deinit();
    var s3 = try transform.transform(talloc.allocator(), &d3, m, .{}, diag);
    defer s3.deinit();
    var joined = try boolean.boolean(talloc.allocator(), &.{ &hulled, &s2 }, .@"union", .{}, diag);
    defer joined.deinit();
    return boolean.boolean(talloc.allocator(), &.{ &joined, &s3 }, .intersection, .{}, diag);
}

/// Find jb's first sheet, the ring of four arcs, moved by `m`.
pub fn jbFirst(m: *const Affine, diag: *Diagnostics) !Body {
    var e1: [4]primitives.OutlineEdge = undefined;
    const r1 = ringOf(&.{ .{ .p = .{ 2, 3 }, .bulge = -1, .ccw = true }, .{ .p = .{ 5, 6 }, .bulge = -1 }, .{ .p = .{ 2, 6 }, .bulge = -1 }, .{ .p = .{ 5, 3 }, .bulge = -1 } }, &e1);
    var drawn = try primitives.outlines(talloc.allocator(), tol, &.{r1}, diag);
    defer drawn.deinit();
    return transform.transform(talloc.allocator(), &drawn, m, .{}, diag);
}

/// The area a sheet's outline moved by the zone sweeps: the zone times its perimeter.
fn zoneArea(body: *const Body) !f64 {
    return ZONE * try perimeterOf(body);
}

fn perimeterOf(body: *const Body) !f64 {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var outline = try query.contours(talloc.allocator(), body, .{}, &diag);
    defer outline.deinit(talloc.allocator());
    var perimeter: f64 = 0;
    for (0..outline.count()) |i| {
        const contour = outline.contour(i);
        for (contour, 0..) |p, k| perimeter += vec.distance2(p, contour[(k + 1) % contour.len]);
    }
    return perimeter;
}

/// A ring of three arcs drawn from `random` on the chain fuzzer's grid, moved by `m`; null
/// where the rings make no region.
fn threeArcs(spec: *[3]Spec, m: *const Affine, diag: *Diagnostics) !?Body {
    var edges: [3]primitives.OutlineEdge = undefined;
    const ring = ringOf(spec, &edges);
    var drawn = primitives.outlines(talloc.allocator(), tol, &.{ring}, diag) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    defer drawn.deinit();
    return try transform.transform(talloc.allocator(), &drawn, m, .{}, diag);
}

test "hull: rings of three arcs, as the chain fuzzer draws them, have one hull and one hull of the hull in every frame, holding the ring (find ja's family)" {
    talloc.begin();
    defer talloc.end();
    var prng = std.Random.DefaultPrng.init(RINGS_SEED);
    const random = prng.random();
    var checked: usize = 0;
    for (0..RINGS) |k| {
        var spec: [3]Spec = undefined;
        for (&spec) |*sp| {
            sp.* = .{
                .p = .{ @floatFromInt(random.uintAtMost(u32, RINGS_GRID)), @floatFromInt(random.uintAtMost(u32, RINGS_GRID)) },
                .bulge = RINGS_BULGES[random.uintLessThan(usize, RINGS_BULGES.len)],
                .ccw = random.boolean(),
            };
        }
        // An arc needs two ends apart
        for (&spec, 0..) |*sp, j| {
            const q = spec[(j + 1) % 3].p;
            if (sp.p[0] == q[0] and sp.p[1] == q[1]) sp.bulge = null;
        }
        errdefer std.debug.print("ring {d}: {any}\n", .{ k, spec });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var sheet = (try threeArcs(&spec, &Affine.identity, &diag)) orelse continue;
        defer sheet.deinit();
        var h = try hull.hull(talloc.allocator(), &.{&sheet}, .{}, &diag);
        defer h.deinit();
        const want = try helpers.areaOf(&h);
        const want_again = try hullArea(&.{&h});
        try testing.expect(try helpers.areaOf(&sheet) <= want + try zoneArea(&h));
        try testing.expectApproxEqAbs(want, want_again, ZONE * @max(1, want));
        const close = AREA_CLOSE * @max(1, want);
        for (moves() ++ eighthMoves(), 0..) |m, i| {
            errdefer std.debug.print("move {d}\n", .{i});
            var moved = (try threeArcs(&spec, &m, &diag)).?;
            defer moved.deinit();
            var moved_hull = try hull.hull(talloc.allocator(), &.{&moved}, .{}, &diag);
            defer moved_hull.deinit();
            try testing.expectApproxEqAbs(want, try helpers.areaOf(&moved_hull), close);
            try testing.expectApproxEqAbs(want_again, try hullArea(&.{&moved_hull}), close);
        }
        checked += 1;
    }
    // Most rings make a region
    try testing.expect(checked * 2 > RINGS);
}

test "hull: a run of one circle's arcs is one piece of the hull wherever a seam or a vertex of other edges splits it, and an element on the walk's line is taken by the tie, turned 45° and by 1e-9, 1e-6 and 1e-3, mirrored, out 1e3, 3e5 and 2e6, hulled again and in either order (finds ix, iy, iz, ja and jb)" {
    talloc.begin();
    defer talloc.end();
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    // The finds' sheets: a tangent landing at the vertex where a circle's arcs meet (ix), a
    // polygon's corners rounded by arcs of two zones that a seam splits (iy)
    var ix = try ixSheet(&Affine.identity, &diag);
    defer ix.deinit();
    try expectEighthFamily(&.{&ix}, null, 0);
    try expectChainMoved(ixSheet, &ix);
    var iy = try iySheet(&Affine.identity, &diag);
    defer iy.deinit();
    try expectEighthFamily(&.{&iy}, null, 0);
    try expectChainMoved(iySheet, &iy);
    // An arc leaving a vertex at the walk's direction exactly, the line from the circle
    // before it tangent to it there (iz)
    var iz = try izSheet(&Affine.identity, &diag);
    defer iz.deinit();
    try expectEighthFamily(&.{&iz}, null, 0);
    try expectChainMoved(izSheet, &iz);
    // A line tangent to an arc's circle at its last vertex, where the next arc starts (ja)
    var ja = try jaSheet(&Affine.identity, &diag);
    defer ja.deinit();
    try expectEighthFamily(&.{&ja}, null, 0);
    try expectChainMoved(jaSheet, &ja);
    // Lines touching circles at their arcs' ends at the corners of a hull a chain goes on
    // from, told apart by a turn of 1e-6 (jb): the first hull, and the hull of the chain
    var jb_first = try jbFirst(&Affine.identity, &diag);
    defer jb_first.deinit();
    try expectEighthFamily(&.{&jb_first}, null, 0);
    try expectChainMoved(jbFirst, &jb_first);
    var jb = try jbSheet(&Affine.identity, &diag);
    defer jb.deinit();
    try expectChainMoved(jbSheet, &jb);
    // A disc with a hole touching it from inside at a vertex of four arcs, and a tip from
    // which the disc's supporting line touches it there exactly, given before and after
    var whole = try disc(RUN_DISC, .{ 0, 0 });
    defer whole.deinit();
    const hole_at = vec.scale2(RUN_TOUCH, (RUN_DISC - RUN_HOLE) / RUN_DISC);
    var hole = try disc(RUN_HOLE, hole_at);
    defer hole.deinit();
    var holed = try boolean.boolean(talloc.allocator(), &.{ &whole, &hole }, .difference, .{}, &diag);
    defer holed.deinit();
    const along = vec.scale2(vec.perp2(RUN_TOUCH), RUN_TIP_ALONG / RUN_DISC);
    const tip_at = vec.add2(RUN_TOUCH, along);
    var tip = try polygon(&.{ tip_at, .{ 0, 1 }, .{ -1, 0 } });
    defer tip.deinit();
    // The disc and the kite of the centre, the touch, the tip and the touch's mirror in
    // the line through the tip, less the sector between the touches
    const reach = vec.length2(tip_at);
    const half = std.math.acos(RUN_DISC / reach);
    const want = PI * RUN_DISC * RUN_DISC - RUN_DISC * RUN_DISC * half + RUN_DISC * RUN_TIP_ALONG;
    try expectEighthFamily(&.{ &holed, &tip }, .{ .corners = 3, .lines = 2, .arc_runs = 1, .area = want }, 1e-9);
    // Polygons rounded at every corner by two zones and by more: each corner's arc kept
    // whole wherever the seam falls on it
    for ([_]f64{ IY_CORNER, 4 * IY_CORNER, 0.25 }) |r| {
        errdefer std.debug.print("corners rounded {d}\n", .{r});
        const offset = @import("offset.zig");
        var tri = try polygon(&.{ .{ 0, 0 }, .{ 5, 1 }, .{ 2, 4 }, .{ 1, 2 } });
        defer tri.deinit();
        var rounded = try offset.offset(talloc.allocator(), &tri, r, .round, 2, .{}, &diag);
        defer rounded.deinit();
        try expectEighthFamily(&.{&rounded}, null, 0);
    }
}

/// Find jj's family, one case: the quarter arc of the unit disc from (1, 0) to `end`, then
/// on to (−1, −1) and (1, −1), with `neighbour` after `end` on its loop (`on_loop`) or a
/// corner of a triangle of its own; the hull in place has a corner at `corner`, the arc's
/// own end.
fn expectEndCase(end: Vec2, neighbour: Vec2, on_loop: bool, corner: Vec2) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("end {any}, neighbour {any}, on the loop {}\n", .{ end, neighbour, on_loop });
    const arc: primitives.OutlineEdge = .{ .a = .{ 1, 0 }, .b = end, .arc = .{ .c = .{ 0, 0 }, .r = 1, .ccw = true } };
    var ring: [5]primitives.OutlineEdge = undefined;
    var n: usize = 0;
    ring[n] = .{ .a = .{ 1, -1 }, .b = .{ 1, 0 } };
    n += 1;
    ring[n] = arc;
    n += 1;
    if (on_loop) {
        ring[n] = .{ .a = end, .b = neighbour };
        n += 1;
        ring[n] = .{ .a = neighbour, .b = .{ -1, -1 } };
    } else ring[n] = .{ .a = end, .b = .{ -1, -1 } };
    n += 1;
    ring[n] = .{ .a = .{ -1, -1 }, .b = .{ 1, -1 } };
    n += 1;
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{ring[0..n]}, &diag);
    defer sheet.deinit();
    var triangle = try polygon(&.{ neighbour, .{ neighbour[0] - 1, neighbour[1] - 0.5 }, .{ neighbour[0] - 0.5, neighbour[1] - 1 } });
    defer triangle.deinit();
    const sheets: []const *const Body = if (on_loop) &.{&sheet} else &.{ &sheet, &triangle };
    try expectFamily(sheets, null, 0);
    var h = try hull.hull(talloc.allocator(), sheets, .{}, &diag);
    defer h.deinit();
    // The neighbour may be within the zone of the side past it, one straight run of the
    // build with it (D28's fourth exception)
    try testing.expect(try query.contains(&h, end, 0, &diag));
    try testing.expect(try query.contains(&h, neighbour, ZONE, &diag));
    var nearest: f64 = std.math.inf(f64);
    for (h.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const q = h.point(.of(@intCast(i)));
        nearest = @min(nearest, vec.distance2(corner, .{ q[0], q[1] }));
    }
    try testing.expect(nearest <= END_CORNER_CLOSE);
}

test "hull: an arc whose end vertex lies inside its circle, by the zone or a rounding, ends at its own end on the circle, a neighbour on the circle's tangent, between them, level with the vertex or under it, on its loop or another sheet's, turned, mirrored, far out, in either order and hulled again (find jj's family)" {
    talloc.begin();
    defer talloc.end();
    // Straight up from the disc's centre: the arc's own end is (0, 1) exactly, the vertex
    // the depth under it, the neighbour past it to the left
    for (END_DEPTHS) |depth| for (END_HEIGHTS) |height| for (END_ALONG) |along| for ([_]bool{ true, false }) |on_loop| {
        const end: Vec2 = .{ 0, 1 - depth * ZONE };
        const neighbour: Vec2 = .{ -along * ZONE, 1 - height * depth * ZONE };
        try expectEndCase(end, neighbour, on_loop, .{ 0, 1 });
    };
    // A vertex inside its circle by a rounding: its own end a rounding from it
    const t: Vec2 = .{ -END_ROUNDED[1], END_ROUNDED[0] };
    for (END_ROUNDED_DROPS) |drop| for (END_ALONG) |along| for ([_]bool{ true, false }) |on_loop| {
        const neighbour = vec.addScaled2(vec.addScaled2(END_ROUNDED, t, along * ZONE), END_ROUNDED, -drop * ZONE);
        try expectEndCase(END_ROUNDED, neighbour, on_loop, END_ROUNDED);
    };
}

/// Find jk's family, one case: the arc's vertices `depth` zones inside its circle, a corner
/// of a second sheet at `neighbour`; the neighbour a corner of the hull in place where
/// `corner`, else no corner within `BIND_NO_CORNER`.
fn expectBindCase(depth: f64, neighbour: Vec2, corner: bool) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("depth {d}, neighbour {any}, a corner {}\n", .{ depth, neighbour, corner });
    const inward = (BIND_R - depth * ZONE) / BIND_R;
    const a = vec.scale2(BIND_ARC[0], inward);
    const b = vec.scale2(BIND_ARC[1], inward);
    const ring = [_]primitives.OutlineEdge{
        .{ .a = BIND_BASE[1], .b = a },
        .{ .a = a, .b = b, .arc = .{ .c = .{ 0, 0 }, .r = BIND_R, .ccw = true } },
        .{ .a = b, .b = BIND_BASE[0] },
        .{ .a = BIND_BASE[0], .b = BIND_BASE[1] },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
    defer sheet.deinit();
    var triangle = try polygon(&.{ neighbour, vec.scale2(neighbour, 0.5), vec.add2(vec.scale2(neighbour, 0.5), vec.scale2(vec.perp2(neighbour), 0.1)) });
    defer triangle.deinit();
    try expectFamily(&.{ &sheet, &triangle }, null, 0);
    var h = try hull.hull(talloc.allocator(), &.{ &sheet, &triangle }, .{}, &diag);
    defer h.deinit();
    try testing.expect(try query.contains(&h, neighbour, ZONE, &diag));
    try testing.expect(try query.contains(&h, a, 0, &diag));
    try testing.expect(try query.contains(&h, b, 0, &diag));
    var nearest: f64 = std.math.inf(f64);
    for (h.vertices.items, 0..) |v, i| {
        if (v.tombstone) continue;
        const q = h.point(.of(@intCast(i)));
        nearest = @min(nearest, vec.distance2(neighbour, .{ q[0], q[1] }));
    }
    if (corner) try testing.expect(nearest <= BIND_CORNER_CLOSE) else try testing.expect(nearest > BIND_NO_CORNER);
}

test "hull: a vertex near an arc's end binds to the arc only within the zone of the arc itself: outside its circle by half a zone or 0.9 inside the arc's range, on its end's radius or past its end, by 1.5, or inside the circle, turned, mirrored, far out, in either order and hulled again (find jk's family)" {
    talloc.begin();
    defer talloc.end();
    // Past an end the vertex is 2.5 zones and more from the arc's own end there: no point
    // of the arc, an element, and the walk takes its tangent to the arc. Within the range
    // or on the end's radius it is its height off the circle from the arc: within the zone
    // a point of the arc, no element; past it, an element. Inside the circle it is under
    // the circle wherever the arc is: an element, a corner past the arc's end.
    for (BIND_DEPTHS) |depth| for (BIND_HEIGHTS) |height| for (BIND_ALONG) |along| for ([_]usize{ 0, 1 }) |end| {
        if (depth > 0 and height < 0) continue;
        // Past the start is clockwise, past the end counter-clockwise
        const way: f64 = if (end == 0) -1 else 1;
        const radius = BIND_R + height * ZONE;
        const neighbour = if (along == 0) vec.scale2(BIND_ARC[end], radius / BIND_R) else n: {
            const angle = std.math.atan2(BIND_ARC[end][1], BIND_ARC[end][0]) + way * along * ZONE / BIND_R;
            break :n Vec2{ radius * @cos(angle), radius * @sin(angle) };
        };
        const corner = if (height > 0) height > 1 or along > 0 else along > 0;
        try expectBindCase(depth, neighbour, corner);
    };
}

/// Find kd's family, one case: the chains' ends `first` and `second` zones off their
/// circle (outside positive), `along` zones of the circle apart; the hull of the sheet is
/// convex in every frame, holds both ends, and has a corner at an end outside the circle.
fn expectGapCase(first: f64, second: f64, along: f64) !void {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    errdefer std.debug.print("the ends {d} and {d} zones off the circle, {d} zones apart\n", .{ first, second, along });
    const start = vec.scale2(.{ @cos(GAP_ANGLES[0]), @sin(GAP_ANGLES[0]) }, GAP_R);
    const end = vec.scale2(.{ @cos(GAP_ANGLES[2]), @sin(GAP_ANGLES[2]) }, GAP_R);
    const at = [2]f64{ GAP_ANGLES[1], GAP_ANGLES[1] + along * ZONE / GAP_R };
    const ends = [2]Vec2{
        vec.scale2(.{ @cos(at[0]), @sin(at[0]) }, GAP_R + first * ZONE),
        vec.scale2(.{ @cos(at[1]), @sin(at[1]) }, GAP_R + second * ZONE),
    };
    const ring = [_]primitives.OutlineEdge{
        .{ .a = start, .b = ends[0], .arc = .{ .c = .{ 0, 0 }, .r = GAP_R, .ccw = true } },
        .{ .a = ends[0], .b = ends[1] },
        .{ .a = ends[1], .b = end, .arc = .{ .c = .{ 0, 0 }, .r = GAP_R, .ccw = true } },
        .{ .a = end, .b = start },
    };
    var sheet = try primitives.outlines(talloc.allocator(), tol, &.{&ring}, &diag);
    defer sheet.deinit();
    try expectFamily(&.{&sheet}, null, 0);
    var h = try hull.hull(talloc.allocator(), &.{&sheet}, .{}, &diag);
    defer h.deinit();
    for (ends, [2]f64{ first, second }) |p, height| {
        try testing.expect(try query.contains(&h, p, 0, &diag));
        if (height <= 0) continue;
        var nearest: f64 = std.math.inf(f64);
        for (h.vertices.items, 0..) |v, i| {
            if (v.tombstone) continue;
            const q = h.point(.of(@intCast(i)));
            nearest = @min(nearest, vec.distance2(p, .{ q[0], q[1] }));
        }
        try testing.expect(nearest <= BIND_CORNER_CLOSE);
    }
}

test "hull: a vertex ending one chain of a circle's arcs competes with the circle's next chain: outside the circle by a rounding to 0.9 of the zone, on it or inside, the next chain starting 3 to 1000 zones round, on the circle or inside it, either chain's end, convex turned, mirrored, far out, in either order and hulled again (find kd's family)" {
    talloc.begin();
    defer talloc.end();
    // Less the whole circle, an end outside it stood above the gap alone, and where the
    // next chain began the hull stepped down onto the circle, turning right
    for (GAP_HEIGHTS) |height| for (GAP_DEPTHS) |depth| for (GAP_ALONG) |along| {
        try expectGapCase(height, -depth, along);
        try expectGapCase(-depth, height, along);
    };
}

test "hull: a tangent's point on a disc is computed at the size of the other circle it touches, and of a corner at what the corner was" {
    const allocator = testing.allocator;
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const apart = 3e5;
    var round = try primitives.circle(allocator, tol, 1, &diag);
    defer round.deinit();
    var large = try primitives.circle(allocator, tol, 1.5, &diag);
    defer large.deinit();
    var far = try transform.transform(allocator, &large, &Affine.translate(.{ apart, 0, 0 }), .{}, &diag);
    defer far.deinit();
    // Given there, not moved: its corners are as exact as any
    var plate = try primitives.polygon(allocator, tol, &.{ .{ apart, -1 }, .{ apart + 1, 0 }, .{ apart, 1 } }, &diag);
    defer plate.deinit();
    for ([_]*const Body{ &far, &plate }, [_]bool{ true, false }) |other, is_disc| {
        var joined = try hull.hull(allocator, &.{ &round, other }, .{}, &diag);
        defer joined.deinit();
        var near: usize = 0;
        for (joined.vertices.items) |v| {
            const p = joined.geometry.point(v.point);
            if (@abs(p[0]) > 2) continue;
            near += 1;
            errdefer std.debug.print("{any}, the other a disc {}: {d}\n", .{ p, is_disc, v.computed_at });
            try testing.expectEqual(is_disc and p[0] > -0.5, v.computed_at >= apart);
        }
        try testing.expect(near >= 2);
    }
}
