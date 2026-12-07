//! The complexity guards (docs/architecture.md §12; research brepkit-foundations idea 9):
//! each operation run at a size and at four times its elements, the work counters of its
//! hot loops (work.zig) read for both, and each counter's ratio held under the bound its
//! algorithm allows: `NEAR_LINEAR` where the work grows as `n` or `n log n` (4 and about 5
//! here, where a quadratic loop gives 16), `QUADRATIC` where a loop is known to do
//! quadratic work (listed at the constant, each a finding to fix), and above zero at both
//! sizes, so a counter no longer reached cannot pass. Deterministic: counts, never
//! timings, so a loop turned quadratic fails a Debug run on a case too fast for the
//! bench's 20% gate to see.

const std = @import("std");
const testing = std.testing;
const talloc = @import("test_alloc.zig");
const work = @import("work.zig");
const vec = @import("math/vec.zig");
const mat = @import("math/mat.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const check = @import("topology/check.zig");
const primitives = @import("construct/primitives.zig");
const sweep = @import("construct/sweep.zig");
const transform = @import("construct/transform.zig");
const hull = @import("construct/hull.zig");
const pipeline = @import("boolean/pipeline.zig");
const sketch_boolean = @import("sketch/boolean.zig");
const triangulate = @import("mesh/triangulate.zig");
const tessellate = @import("mesh/tessellate.zig");
const bvh = @import("spatial/bvh.zig");
const index_mod = @import("query/index.zig");
const point_in_body = @import("query/point_in_body.zig");
const geometry = @import("geometry/types.zig");
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Counter = work.Counter;

const tol = Tolerance.fromZone(1e-5);
/// The most a count may grow by from a size to four times its elements where the work is
/// linear or `n log n`.
const NEAR_LINEAR: f64 = 8;
/// The most a count may grow by where a loop is known to do more than `n log n` work (16
/// for quadratic, and a quarter for the sizes' lower terms), so it grows no worse. The
/// loops, measured on 2026-12-07 (ratios at these sizes), are findings left open for a fix
/// of their own: a face's loop walked once a query in the boolean (`overlap.onFace` from
/// `nearest`, the paves' `featureSize`, `meetAt`, `ownBlock`, `apartInPlane`,
/// `blocksOnBoth`, `in_face.boundaryDistance`: walks 9.7 for the prisms' caps); the
/// overlay's nesting ray tested against every segment for each hole cycle (`nestCycles`:
/// 16.0 for islands); the checker's holes of a face each against the others (`global`:
/// 9.3 to 11.8); sweeps along x alone, which a grid of rings, `k` to a column, makes ask
/// `k²` pairs a column, `n^1.5` (8 when the grid's side doubles: the overlay's broad phase,
/// 7.6 to 8.0, and the checker's vertices apart, 7.7 to 7.8); the hull's scan of every
/// face for the next point, its stitch of every half-edge each round and its points tested
/// against every new face (`Quickhull.build`: 17.2); the Lawson flips on a polygon's points
/// near one circle (7.8, the textbook worst case).
const QUADRATIC: f64 = 20;
/// The most work a star polygon of `POLYGON_POINTS · 4` points may take to triangulate:
/// its check for crossing rings buckets each edge in every cell of its box, a grid a
/// square root of the edges on a side, so a polygon of long edges (a star, a gear) puts
/// the work past quadratic (35 at these sizes, 49 from 2,000 to 8,000 points); and the
/// sweep's status is an array, each insertion and removal moving the edges east of it.
/// Measured 3,343,904 on 2026-12-07; a finding left open, held here so it grows no worse.
const STAR_MOST: u64 = 4_200_000;
/// The sizes of the cases: sides of a prism, pegs and holes along a side of a square
/// grid, rings along a side, points of a hull and of a polygon, boxes of a tree.
const PRISM_SIDES = 48;
const GRID_SIDE = 4;
const RINGS_SIDE = 8;
const HULL_POINTS = 250;
const POLYGON_POINTS = 500;
const TREE_BOXES = 1000;

const COUNTERS = std.enums.values(Counter).len;

/// The counts of every counter after `run(n)`.
fn countsOf(comptime run: fn (usize) anyerror!void, n: usize) ![COUNTERS]u64 {
    work.reset();
    try run(n);
    var out: [COUNTERS]u64 = undefined;
    for (std.enums.values(Counter), 0..) |c, i| out[i] = work.read(c);
    return out;
}

/// `run` at `n` and at `large`, four times the elements (`4n`, or `2n` along the side of a
/// grid): each counter of `linear` and `quadratic` above zero at both, its ratio under
/// `NEAR_LINEAR` and `QUADRATIC`. Every count is printed when one is not.
fn expectGrowth(comptime run: fn (usize) anyerror!void, n: usize, large_n: usize, linear: []const Counter, quadratic: []const Counter) !void {
    const small = try countsOf(run, n);
    const large = try countsOf(run, large_n);
    var bounds: [COUNTERS]?f64 = @splat(null);
    for (linear) |c| bounds[@backingInt(c)] = NEAR_LINEAR;
    for (quadratic) |c| bounds[@backingInt(c)] = QUADRATIC;
    var failed = false;
    for (bounds, small, large) |bound, x, y| {
        const most = bound orelse continue;
        if (!(x > 0 and y > 0 and @as(f64, @floatFromInt(y)) < most * @as(f64, @floatFromInt(x)))) failed = true;
    }
    if (!failed) return;
    for (std.enums.values(Counter), small, large, bounds) |c, x, y, bound| {
        std.debug.print("{t}: {d} at {d}, {d} at {d}, a ratio of {d:.2} (the bound {?d})\n", .{ c, x, n, y, large_n, @as(f64, @floatFromInt(y)) / @as(f64, @floatFromInt(@max(x, 1))), bound });
    }
    return error.TestUnexpectedResult;
}

/// A regular prism of `n` sides of circumradius `r` about `(cx, 0)`, 5 high.
fn prism(n: usize, r: f64, cx: f64) !Body {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const points = try allocator.alloc(Vec2, n);
    defer allocator.free(points);
    for (points, 0..) |*p, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
        p.* = .{ cx + r * @cos(t), r * @sin(t) };
    }
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    return sweep.extrude(allocator, &sheet, .{ 0, 0, 5 }, .{}, &diag);
}

fn prismUnion(n: usize) !void {
    const allocator = talloc.allocator();
    var p = try prism(n, 10, 0);
    defer p.deinit();
    var q = try prism(n, 10, 5);
    defer q.deinit();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    work.reset();
    var u = try pipeline.boolean(allocator, &p, &q, .@"union", .{}, &diag, null);
    u.deinit();
}

/// Squares of side 1 at every 2 along a grid of `side` by `side`, from (0.5, 0.5).
fn squares(side: usize) ![][]Vec2 {
    const allocator = talloc.allocator();
    const rings = try allocator.alloc([]Vec2, side * side);
    for (0..side) |i| for (0..side) |j| {
        const x = @as(f64, @floatFromInt(2 * i)) + 0.5;
        const y = @as(f64, @floatFromInt(2 * j)) + 0.5;
        const ring = try allocator.alloc(Vec2, 4);
        ring[0..4].* = .{ .{ x, y }, .{ x + 1, y }, .{ x + 1, y + 1 }, .{ x, y + 1 } };
        rings[i * side + j] = ring;
    };
    return rings;
}

fn freeRings(rings: [][]Vec2) void {
    const allocator = talloc.allocator();
    for (rings) |r| allocator.free(r);
    allocator.free(rings);
}

/// A plate `2·side` square and 1 thick, with `side²` square holes through it when
/// `holes`, else whole.
fn plate(side: usize, holes: bool) !Body {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const s: f64 = @floatFromInt(2 * side);
    const rings = try squares(side);
    defer freeRings(rings);
    const contours = try allocator.alloc([]const Vec2, rings.len + 1);
    defer allocator.free(contours);
    const outer = [_]Vec2{ .{ 0, 0 }, .{ s, 0 }, .{ s, s }, .{ 0, s } };
    contours[0] = &outer;
    for (rings, contours[1..]) |r, *c| c.* = r;
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, if (holes) contours else contours[0..1], &diag);
    defer sheet.deinit();
    return sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
}

fn platePegs(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var base = try plate(side, false);
    defer base.deinit();
    const rings = try squares(side);
    defer freeRings(rings);
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, @ptrCast(rings), &diag);
    defer sheet.deinit();
    var flat_pegs = try sweep.extrude(allocator, &sheet, .{ 0, 0, 2 }, .{}, &diag);
    defer flat_pegs.deinit();
    var pegs = try transform.transform(allocator, &flat_pegs, &mat.Affine.translate(.{ 0, 0, 0.5 }), .{}, &diag);
    defer pegs.deinit();
    work.reset();
    var u = try pipeline.boolean(allocator, &base, &pegs, .@"union", .{}, &diag, null);
    u.deinit();
}

fn ringsSketch(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const rings = try squares(side);
    defer freeRings(rings);
    var sheet = try sketch_boolean.evenOdd(allocator, tol, @ptrCast(rings), &diag);
    sheet.deinit();
}

fn holedSketch(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const s: f64 = @floatFromInt(2 * side);
    const rings = try squares(side);
    defer freeRings(rings);
    const contours = try allocator.alloc([]const Vec2, rings.len + 1);
    defer allocator.free(contours);
    const outer = [_]Vec2{ .{ 0, 0 }, .{ s, 0 }, .{ s, s }, .{ 0, s } };
    contours[0] = &outer;
    for (rings, contours[1..]) |r, *c| c.* = r;
    var sheet = try sketch_boolean.evenOdd(allocator, tol, contours, &diag);
    sheet.deinit();
}

fn holedPlateChecked(side: usize) !void {
    const allocator = talloc.allocator();
    var body = try plate(side, true);
    defer body.deinit();
    work.reset();
    var report = try check.run(allocator, &body, .global);
    report.deinit(allocator);
}

fn holedPlateMeshed(side: usize) !void {
    const allocator = talloc.allocator();
    var body = try plate(side, true);
    defer body.deinit();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    work.reset();
    var mesh = try tessellate.tessellate(allocator, &body, .{}, .{}, &diag);
    mesh.deinit(allocator);
}

fn holedPlateRays(side: usize) !void {
    const allocator = talloc.allocator();
    var body = try plate(side, true);
    defer body.deinit();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var index = try index_mod.FaceIndex.build(allocator, &body, &diag);
    defer index.deinit(allocator);
    work.reset();
    // A point in each hole, and one in the plate beside each
    for (0..side) |i| for (0..side) |j| {
        const x = @as(f64, @floatFromInt(2 * i)) + 1;
        const y = @as(f64, @floatFromInt(2 * j)) + 1;
        _ = try point_in_body.classify(allocator, &body, &index, .{ x, y, 0.5 }, .{}, &diag);
        _ = try point_in_body.classify(allocator, &body, &index, .{ x + 1, y, 0.5 }, .{}, &diag);
    };
}

/// `n` points on a sphere of radius 10, by the golden angle (all on the hull).
fn hullOf(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec3, n);
    defer allocator.free(points);
    const golden = std.math.pi * (3 - @sqrt(5.0));
    for (points, 0..) |*p, i| {
        const z = 1 - 2 * (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(n));
        const r = @sqrt(1 - z * z);
        const t = golden * @as(f64, @floatFromInt(i));
        p.* = .{ 10 * r * @cos(t), 10 * r * @sin(t), 10 * z };
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var body = try hull.hull(allocator, tol, points, &diag);
    body.deinit();
}

/// A star polygon of `n` points, alternating radii 10 and 6, triangulated.
fn starTriangulated(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec2, n);
    defer allocator.free(points);
    for (points, 0..) |*p, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
        const r: f64 = if (k % 2 == 0) 10 else 6;
        p.* = .{ r * @cos(t), r * @sin(t) };
    }
    const starts = [_]u32{ 0, @intCast(n) };
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const triangles = try triangulate.triangulate(allocator, .{ .points = points, .starts = &starts }, &diag);
    allocator.free(triangles);
}

/// `n` unit boxes scattered in a cube whose volume grows with `n`, each queried.
fn treeQueries(n: usize) !void {
    const allocator = talloc.allocator();
    const boxes = try allocator.alloc(geometry.Box3, n);
    defer allocator.free(boxes);
    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    const side = 10 * std.math.cbrt(@as(f64, @floatFromInt(n)));
    for (boxes) |*b| {
        const c = [3]f64{ random.float(f64) * side, random.float(f64) * side, random.float(f64) * side };
        b.* = .{ .min = .{ c[0] - 1, c[1] - 1, c[2] - 1 }, .max = .{ c[0] + 1, c[1] + 1, c[2] + 1 } };
    }
    var tree = try bvh.Bvh.build(allocator, boxes);
    defer tree.deinit(allocator);
    const Count = struct {
        fn visit(_: *@This(), _: u32) bool {
            return true;
        }
    };
    var count: Count = .{};
    for (boxes) |b| tree.query(b, &count, Count.visit);
}

test "Complexity: the union of two prisms" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(prismUnion, PRISM_SIDES, 4 * PRISM_SIDES, &.{ .pave_pairs, .pave_merges, .overlay_passes, .overlay_pairs, .overlay_faces, .overlay_nest, .weld_near, .bvh_visits, .check_pairs }, &.{ .walk_steps, .mesh_steps });
}

test "Complexity: a plate joined to a sheet of pegs" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(platePegs, GRID_SIDE, 2 * GRID_SIDE, &.{ .pave_pairs, .pave_merges, .overlay_passes, .overlay_faces, .weld_near, .bvh_visits, .walk_steps }, &.{ .overlay_pairs, .overlay_nest, .check_pairs });
}

test "Complexity: a sketch of many islands" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(ringsSketch, RINGS_SIDE, 2 * RINGS_SIDE, &.{ .overlay_faces, .weld_near, .runs_holds, .walk_steps }, &.{ .overlay_pairs, .overlay_nest, .check_pairs });
}

test "Complexity: a sketch of many holes" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedSketch, RINGS_SIDE, 2 * RINGS_SIDE, &.{ .overlay_faces, .weld_near, .runs_holds }, &.{ .overlay_pairs, .overlay_nest, .walk_steps, .check_pairs });
}

test "Complexity: the checker on a plate of many holes" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedPlateChecked, GRID_SIDE, 2 * GRID_SIDE, &.{.walk_steps}, &.{.check_pairs});
}

test "Complexity: the mesh of a plate of many holes grows near linearly in them" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedPlateMeshed, GRID_SIDE, 2 * GRID_SIDE, &.{ .mesh_steps, .walk_steps }, &.{});
}

test "Complexity: a point's rays at a plate of many holes" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedPlateRays, GRID_SIDE, 2 * GRID_SIDE, &.{ .rays, .ray_faces, .bvh_visits }, &.{});
}

test "Complexity: the hull of points on a sphere" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(hullOf, HULL_POINTS, 4 * HULL_POINTS, &.{ .bvh_visits, .walk_steps, .check_pairs }, &.{.hull_steps});
}

test "Complexity: a star polygon's triangulation, capped" {
    talloc.begin();
    defer talloc.end();
    const small = try countsOf(starTriangulated, POLYGON_POINTS);
    const large = try countsOf(starTriangulated, 4 * POLYGON_POINTS);
    const i = @backingInt(Counter.mesh_steps);
    try testing.expect(small[i] > 0);
    try testing.expect(large[i] <= STAR_MOST);
}

test "Complexity: a tree's queries grow as n log n" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(treeQueries, TREE_BOXES, 4 * TREE_BOXES, &.{.bvh_visits}, &.{});
}
