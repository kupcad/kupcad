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
const intern_set = @import("spatial/intern_set.zig");
const curves = @import("geometry/curves.zig");
const surfaces = @import("geometry/surfaces.zig");
const work = @import("work.zig");
const vec = @import("math/vec.zig");
const mat = @import("math/mat.zig");
const test_moves = @import("test_moves.zig");
const Tolerance = @import("tolerance.zig").Tolerance;
const diagnostics = @import("diagnostics.zig");
const Body = @import("topology/body.zig").Body;
const check = @import("topology/check.zig");
const primitives = @import("construct/primitives.zig");
const sweep = @import("construct/sweep.zig");
const transform = @import("construct/transform.zig");
const test_bodies = @import("construct/test_bodies.zig");
const hull = @import("construct/hull.zig");
const pipeline = @import("boolean/pipeline.zig");
const pipeline_test = @import("boolean/pipeline_test.zig");
const section = @import("boolean/section.zig");
const sketch_boolean = @import("sketch/boolean.zig");
const offset = @import("sketch/offset.zig");
const sketch_hull = @import("sketch/hull.zig");
const overlap = @import("query/overlap.zig");
const overlay = @import("sketch/overlay.zig");
const triangulate = @import("mesh/triangulate.zig");
const tessellate = @import("mesh/tessellate.zig");
const bvh = @import("spatial/bvh.zig");
const index_mod = @import("query/index.zig");
const point_in_body = @import("query/point_in_body.zig");
const raycast = @import("query/raycast.zig");
const overlap_test = @import("query/overlap_test.zig");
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
/// of their own: the Lawson flips on a polygon's points near one circle (7.8, the
/// textbook worst case). But for the faces about one line of two fans, each two of which meet
/// there (`fansJoined`, 16).
const QUADRATIC: f64 = 20;
/// The fewer wedges of the fans about one line, and how far they reach: clear of each other there.
const FAN_WEDGES = 12;
const FAN_RADIUS: f64 = 100;
/// The sizes of the cases: sides of a prism, pegs and holes along a side of a square
/// grid, rings along a side, points of a hull and of a polygon, boxes of a tree, bands of
/// a sphere's facets.
const PRISM_SIDES = 48;
const LIST_SIDE = 6;
/// A circle's segments in the round face's mesh, and twice as many.
const TORUS_SEGMENTS = 64;
const GRID_SIDE = 4;
const RINGS_SIDE = 8;
/// Rings turned about one axis, along it and along a radius of it.
const TURNED_SIDE = 3;
/// Discs along a side of a square grid, a unit apart, and their radius: each overlaps the
/// four beside it and keeps clear of those across a diagonal.
const DISCS_SIDE = 6;
const DISC_RADIUS: f64 = 0.7;
const OPEN_POINTS = 200;
/// Teeth along a circle and half discs beside it, its radius, and how far their arcs' ends lie off
/// their circles, past the zone.
const OFF_ARCS = 40;
const RIM_RADIUS: f64 = 100;
const OFF_RIM: f64 = 3e-5;
const HULL_POINTS = 250;
/// The points of a drum's hull (`drumOf`), a third of them outside its rim by `DRUM_OFF`
/// zones and up to `DRUM_UNEVEN` more: within the zone of each face, not of the hull.
const DRUM_POINTS = 240;
const DRUM_OFF = 1.03;
const DRUM_UNEVEN = 0.02;
/// The points of a flat drum's hull (`flatDrumOf`), and how far off its rim a third lie.
const FLAT_DRUM_POINTS = 480;
const FLAT_DRUM_OFF = 0.9;
/// The sides of a shallow cone (`shallowConeOf`), and its radius and height over that number
/// squared.
const SHALLOW_SIDES = 500;
const SHALLOW_RADIUS: f64 = 10.0 / 500.0 / 500.0;
const SHALLOW_HEIGHT: f64 = 0.05 / 500.0 / 500.0;
/// Rims a ray passes beside, by their larger semi-axis, and the pieces of one asked at most: some
/// thirty halvings, each keeping a few pieces, where the ray lies along the rim to the rounding.
const RIM_SIZES = [_]f64{ 1e-4, 1e-3, 0.04, 1, 1e3 };
const RIM_PIECES: u64 = 2000;
/// How far out a run past a crest is asked too, and its parts at most: some forty halvings about each of the
/// few places where what holds it changes.
const CREST_OUT = Vec3{ 1e3, -2e3, 5e2 };
const CREST_PARTS: u64 = 1000;
/// Slots of a comb asked along its length.
const COMB_SLOTS = 25;
const POLYGON_POINTS = 500;
/// A star's points where many of its sides point one way, so that a tree of them is searched
/// (`intern_set`'s cells hold as many as there are sides over a few hundred ways).
const STAR_SIDES = 4000;
/// The corners of a star set into a plate in another material, one closed chain of its edges.
const INLAY_CORNERS = 16;
/// Its corners where many of its sides' boxes reach over each other.
const SLANTED_CORNERS = 100;
/// Points along a side that is one line within the zone (its runs are asked for each pair of them).
const SIDE_POINTS = 24;
const TREE_BOXES = 1000;
/// How far the star is grown and shrunk: over eight of its teeth at `POLYGON_POINTS / 2`, over
/// thirty at four times that.
const STAR_OFFSET: f64 = 1;
/// The gear's teeth at the smaller size: its ends past the edges a face is worth its trees for.
const GEAR_TEETH = 32;
const COMB_TEETH = 100;
/// The corners of a saw and how far either side of its line they are, in tolerances (`sawSloped`).
const SAW_CORNERS = 48;
const SAW_OUT: f64 = 3;
/// The slope a comb is sharpened at, a little past the angular tolerance (`combSharpened`).
const SHARP_SLOPE = 0.0145;
/// Discs in a row, one hull.
const DISC_ROW = 40;
/// The star shrunk by most of its size (`starShrunk`): its tips' distance from its middle, its
/// roots', what leaves some of it, and what leaves nothing.
const DEEP_TIPS: f64 = 100;
const DEEP_ROOTS: f64 = 80;
const DEEP_OFFSET: f64 = 60;
const PAST_MIDDLE: f64 = 81;
/// The regular polygon beside a star (`starBesideRound`): its sides, where its middle is, clear of
/// the star, and its radius as a share of the offset.
const ROUND_SIDES = 60;
const ROUND_AT: f64 = 40;
const ROUND_SHARE: f64 = 0.9;
/// How flat the squarish outline's sides are (`flatOvalMade`): the power its points' coordinates
/// add up in.
const OVAL_POWER: f64 = 8;
/// Latitude bands of the sets' sphere (its faces four times the square, its staircase's
/// steps as many).
const SET_BANDS = 8;
/// Cells along a side of `flatSideOf`'s grid, two triangles each.
const SIDE_CELLS = 12;

/// A sound wedge clear of a plate whose top and bottom share a corner off the line of the
/// others (`overlap_test.stripWedge`; a pair `overlap.foldsBack` hands out): its place along the
/// hinge, how many intersection tolerances off, the bottom's slope, and the wedge's place.
const FOLD_AT = [_]f64{0.35};
const FOLD_OFF = [_]f64{0.8};
const FOLD_SLOPE: f64 = 0.0085;
const FOLD_CLEAR: Vec3 = .{ 0, 0, -9 };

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
    // The paves' canary runs with runtime safety alone, which the wasm tests are built without
    if (!std.debug.runtime_safety) bounds[@backingInt(Counter.canary_pairs)] = null;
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

/// `run` at `n`: each counter of `none` at zero, `ran` above it (the operation reached the
/// loops whose part `none` counts). Every count is printed when one is not.
fn expectNone(comptime run: fn (usize) anyerror!void, n: usize, ran: Counter, none: []const Counter) !void {
    const counts = try countsOf(run, n);
    var failed = counts[@backingInt(ran)] == 0;
    for (none) |c| failed = failed or counts[@backingInt(c)] != 0;
    if (!failed) return;
    for (std.enums.values(Counter), counts) |c, x| std.debug.print("{t}: {d} at {d}\n", .{ c, x, n });
    return error.TestUnexpectedResult;
}

/// The hull of a regular polygon of `n` corners and an apex over it: `n` faces about one
/// vertex.
fn coneOf(n: usize) !Body {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const points = try allocator.alloc(Vec3, n + 1);
    defer allocator.free(points);
    for (points[0..n], 0..) |*p, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
        p.* = .{ 10 * @cos(t), 10 * @sin(t), 0 };
    }
    points[n] = .{ 0, 0, 5 };
    return hull.hull(allocator, tol, points, &diag);
}

fn coneMade(n: usize) !void {
    var cone = try coneOf(n);
    defer cone.deinit();
    try testing.expectEqual(n + 1, cone.counts().faces);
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

/// A cone of `n` flat sides joined to a box clear of it: every side is near the apex.
fn coneJoined(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var cone = try coneOf(n);
    defer cone.deinit();
    var clear = try pipeline_test.box(.{ 20, 20, 20 }, .{ 21, 21, 21 });
    defer clear.deinit();
    work.reset();
    var both = try pipeline.boolean(allocator, &cone, &clear, .@"union", .{}, &diag, null);
    both.deinit();
}

/// `n` bars side by side joined to the same bars moved half their width along: every bar has a wall
/// in one plane with its copy's, and all the tops are in one.
fn barsMoved(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var bodies: [2]Body = undefined;
    var made: usize = 0;
    defer for (bodies[0..made]) |*b| b.deinit();
    const bars = try allocator.alloc([4]Vec2, n);
    defer allocator.free(bars);
    const contours = try allocator.alloc([]const Vec2, n);
    defer allocator.free(contours);
    for (&bodies, [_]f64{ 0, 0.5 }) |*body, along| {
        for (bars, contours, 0..) |*bar, *contour, i| {
            const x: f64 = @floatFromInt(3 * i);
            // Each leaning its own way and all of them turned: else every crossing is as steep as
            // the next, or as near to the bit
            const lean = 0.01 * @as(f64, @floatFromInt(i * 37 % 41));
            bar.* = .{ .{ x, along }, .{ x + 1, along + lean }, .{ x + 1, along + lean + 1 }, .{ x, along + 1 } };
            for (bar) |*p| p.* = .{ p[0] * @cos(0.3) - p[1] * @sin(0.3), p[0] * @sin(0.3) + p[1] * @cos(0.3) };
            contour.* = bar;
        }
        var sheet = try primitives.polygonsEvenOdd(allocator, tol, contours, &diag);
        defer sheet.deinit();
        body.* = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
        made += 1;
    }
    work.reset();
    var u = try pipeline.boolean(allocator, &bodies[0], &bodies[1], .@"union", .{}, &diag, null);
    u.deinit();
}

/// A comb standing up, `n` notches a unit apart down to the slicing plane, sliced: each tip is a
/// station on the plane, asked about beside the trace the face's marks are along.
fn combSliced(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const points = try allocator.alloc(Vec2, 2 * n + 3);
    defer allocator.free(points);
    const width: f64 = @floatFromInt(n);
    points[0] = .{ 0, 0 };
    points[1] = .{ width, 0 };
    for (0..n) |i| {
        const x = width - @as(f64, @floatFromInt(i));
        points[2 + 2 * i] = .{ x, 1.5 };
        points[3 + 2 * i] = .{ x - 0.5, 1 };
    }
    points[2 * n + 2] = .{ 0, 1.5 };
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    var flat = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer flat.deinit();
    const up = mat.Affine.rotate(vec.X3, std.math.pi / 2.0);
    var comb = try transform.transform(allocator, &flat, &up, .{}, &diag);
    defer comb.deinit();
    work.reset();
    var cut = try section.slice(allocator, &comb, 1, .{}, &diag);
    cut.deinit();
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

/// The plate with a pocket for each of its pegs and an inlay of another material in each, flush with
/// its top: put in, and then a box joined far from all of them.
fn plateInlaid(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var base = try plate(side, false);
    defer base.deinit();
    const rings = try squares(side);
    defer freeRings(rings);
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, @ptrCast(rings), &diag);
    defer sheet.deinit();
    var bodies: [2]Body = undefined;
    for (&bodies, [2]f64{ 2, 0.5 }) |*b, height| {
        var level = try sweep.extrude(allocator, &sheet, .{ 0, 0, height }, .{}, &diag);
        defer level.deinit();
        b.* = try transform.transform(allocator, &level, &mat.Affine.translate(.{ 0, 0, 0.5 }), .{}, &diag);
    }
    defer for (&bodies) |*b| b.deinit();
    for (bodies[1].faces.items) |*f| f.attribute = 2;
    var pocketed = try pipeline.boolean(allocator, &base, &bodies[0], .difference, .{}, &diag, null);
    defer pocketed.deinit();
    var beside = try pipeline_test.box(.{ -3, -3, 0 }, .{ -2, -2, 1 });
    defer beside.deinit();
    work.reset();
    var inlaid = try pipeline.boolean(allocator, &pocketed, &bodies[1], .@"union", .{}, &diag, null);
    defer inlaid.deinit();
    // The plate's six faces, and each inlay's top
    try testing.expectEqual(6 + side * side, inlaid.faces.items.len);
    var with = try pipeline.boolean(allocator, &inlaid, &beside, .@"union", .{}, &diag, null);
    with.deinit();
}

/// `side²` boxes in one list, joined: apart (`reach` 1), or each across its neighbours along
/// both ways.
fn listJoined(comptime reach: f64) fn (usize) anyerror!void {
    return struct {
        fn run(side: usize) !void {
            const allocator = talloc.allocator();
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            const boxes = try allocator.alloc(Body, side * side);
            defer allocator.free(boxes);
            const list = try allocator.alloc(*const Body, boxes.len);
            defer allocator.free(list);
            var made: usize = 0;
            defer for (boxes[0..made]) |*b| b.deinit();
            for (boxes, list, 0..) |*b, *at, i| {
                const x: f64 = @floatFromInt(2 * (i % side));
                const y: f64 = @floatFromInt(2 * (i / side));
                // A step up with each, so no two tops are in one plane
                const z = 0.1 * @as(f64, @floatFromInt(i % 7));
                b.* = try pipeline_test.box(.{ x, y, z }, .{ x + reach, y + reach, z + 1 });
                made += 1;
                at.* = b;
            }
            work.reset();
            var u = try pipeline.chain(allocator, list, .@"union", .{}, &diag, null);
            u.deinit();
        }
    }.run;
}

/// A plate of many holes and a folded wedge clear of it, joined.
fn plateAndFold(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var base = try plate(side, true);
    defer base.deinit();
    var at_origin = try overlap_test.stripWedge(allocator, tol, &FOLD_AT, &FOLD_OFF, FOLD_SLOPE, &diag);
    defer at_origin.deinit();
    var wedge = try transform.transform(allocator, &at_origin, &mat.Affine.translate(FOLD_CLEAR), .{}, &diag);
    defer wedge.deinit();
    work.reset();
    var u = try pipeline.boolean(allocator, &base, &wedge, .@"union", .{}, &diag, null);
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

/// Whole circles of `DISC_RADIUS` at every unit along a grid of `side` by `side`, each
/// given as two halves (a vertex joining them at either end smooth, `Overlay.Joint`), filled
/// by the even-odd rule: each circle crosses the four beside it.
fn discsSketch(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const outlines = try allocator.alloc([2]overlay.InputEdge, side * side);
    defer allocator.free(outlines);
    const views = try allocator.alloc([]const overlay.InputEdge, side * side);
    defer allocator.free(views);
    for (0..side) |i| for (0..side) |j| {
        const c: Vec2 = .{ @floatFromInt(i), @floatFromInt(j) };
        const east: Vec2 = .{ c[0] + DISC_RADIUS, c[1] };
        const west: Vec2 = .{ c[0] - DISC_RADIUS, c[1] };
        const arc: overlay.Arc = .{ .c = c, .r = DISC_RADIUS, .ccw = true };
        const k = i * side + j;
        outlines[k] = .{ .{ .a = east, .b = west, .arc = arc }, .{ .a = west, .b = east, .arc = arc } };
        views[k] = &outlines[k];
    };
    work.reset();
    var sheet = try sketch_boolean.evenOddEdges(allocator, tol, views, &diag);
    sheet.deinit();
}

/// Teeth along one circle, `n` of them, each arc's ends `OFF_RIM` from it, and as many half discs
/// in a row, their arcs' ends as far off their circles: every end is asked which arcs of its
/// circle go on over it (`Overlay.refuseUntold`), and none does.
fn arcsOffTheirCircles(n: usize) !void {
    const allocator = talloc.allocator();
    var o = overlay.Overlay.init(allocator, tol);
    defer o.deinit();
    _ = try o.addInput();
    const rim: overlay.Arc = .{ .c = .{ 0, 0 }, .r = RIM_RADIUS, .ccw = true };
    const step = 2 * std.math.pi / @as(f64, @floatFromInt(n));
    for (0..n) |k| {
        var at: [3]Vec2 = undefined;
        var foot: [3]Vec2 = undefined;
        for (&at, &foot, [3]f64{ 0, 0.5, 1 }) |*p, *q, part| {
            const angle = step * (@as(f64, @floatFromInt(k)) + part);
            const out: Vec2 = .{ @cos(angle), @sin(angle) };
            p.* = vec.scale2(out, RIM_RADIUS + OFF_RIM);
            q.* = vec.scale2(out, RIM_RADIUS - 1);
        }
        // The next tooth's first corner, given at the bits it starts from
        if (k == n - 1) {
            foot[2] = .{ RIM_RADIUS - 1, 0 };
        }
        try o.addEdge(.{ .a = foot[0], .b = at[0] });
        try o.addEdge(.{ .a = at[0], .b = at[1], .arc = rim });
        try o.addEdge(.{ .a = at[1], .b = foot[1] });
        try o.addEdge(.{ .a = foot[1], .b = foot[2] });
        const x = 2 * RIM_RADIUS + 3 * @as(f64, @floatFromInt(k));
        const east: Vec2 = .{ x + 1 + OFF_RIM, 0 };
        const west: Vec2 = .{ x - 1 - OFF_RIM, 0 };
        try o.addEdge(.{ .a = east, .b = west, .arc = .{ .c = .{ x, 0 }, .r = 1, .ccw = true } });
        try o.addEdge(.{ .a = west, .b = east });
    }
    work.reset();
    try o.run();
}

/// A zigzag of `n` lines that does not close: every edge's windings are asked for, and no
/// face has any.
fn openZigzag(n: usize) !void {
    var o = overlay.Overlay.init(talloc.allocator(), tol);
    defer o.deinit();
    _ = try o.addInput();
    for (0..n) |k| {
        const x: f64 = @floatFromInt(k);
        const up: f64 = @floatFromInt(k % 2);
        try o.addEdge(.{ .a = .{ x, up }, .b = .{ x + 1, 1 - up } });
    }
    work.reset();
    try o.run();
}

fn holedPlateChecked(side: usize) !void {
    const allocator = talloc.allocator();
    var body = try plate(side, true);
    defer body.deinit();
    work.reset();
    var report = try check.run(allocator, &body, .global);
    report.deinit(allocator);
}

/// Boxes apart on a grid, a shell each.
fn boxesChecked(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const rings = try squares(side);
    defer freeRings(rings);
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, @ptrCast(rings), &diag);
    defer sheet.deinit();
    var body = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer body.deinit();
    work.reset();
    var report = try check.run(allocator, &body, .global);
    report.deinit(allocator);
}

/// Rings of a square section about one axis, `side` along it by `side` out from it, meshed: each
/// one's box holds those of all within it.
fn ringsTurnedMeshed(side: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const sections = try squares(side);
    defer freeRings(sections);
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, @ptrCast(sections), &diag);
    defer sheet.deinit();
    var body = try sweep.revolve(allocator, &sheet, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 2 * std.math.pi, .{}, &diag);
    defer body.deinit();
    work.reset();
    var mesh = try tessellate.tessellate(allocator, &body, .{ .segments = 16 }, .{}, &diag);
    mesh.deinit(allocator);
}

/// A tall thin tube with its bore off the middle, turned `turn` about an axis askew, meshed at 512
/// segments a circle: every triangle of its sides is as long as the tube.
fn tubeMeshed(turn: f64) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var rings: [2][2]primitives.OutlineEdge = undefined;
    for (&rings, [_]f64{ 10, 9.7 }, [_]f64{ 0, 0.1 }) |*ring, r, x| {
        const c: Vec2 = .{ x, 0 };
        const ends = [2]Vec2{ .{ x + r, 0 }, .{ x - r, 0 } };
        for (ring, 0..) |*half, k| half.* = .{ .a = ends[k], .b = ends[1 - k], .arc = .{ .c = c, .r = r, .ccw = true } };
    }
    var sheet = try primitives.outlines(allocator, tol, &.{ &rings[0], &rings[1] }, &diag);
    defer sheet.deinit();
    var level = try sweep.extrude(allocator, &sheet, .{ 0, 0, 40 }, .{}, &diag);
    defer level.deinit();
    var body = try transform.transform(allocator, &level, &.rotate(.{ 0.36, 0.48, 0.8 }, turn), .{}, &diag);
    defer body.deinit();
    work.reset();
    var mesh = try tessellate.tessellate(allocator, &body, .{ .segments = 512 }, .{}, &diag);
    mesh.deinit(allocator);
}

/// A ring (a torus) at `segments` a circle, meshed: its grid's points grow as their square.
fn torusMeshed(segments: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var body = try primitives.torus(allocator, tol, 20, 5, &diag);
    defer body.deinit();
    work.reset();
    var mesh = try tessellate.tessellate(allocator, &body, .{ .segments = @intCast(segments) }, .{}, &diag);
    mesh.deinit(allocator);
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

/// Rays along a comb of `n` slots a unit wide, level with its flat end, which every slot parts,
/// and with its teeth's tips: on the comb at each tooth and off it over each slot. And a point in
/// the middle of each tooth and each slot, every tooth in line with it. The comb runs along y: a point in its end is told by the edges east of it, which along x are every slot's.
fn combAsked(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec2, 4 * n + 4);
    defer allocator.free(points);
    const width: f64 = @floatFromInt(2 * n + 1);
    points[0] = .{ 0, width };
    points[1] = .{ 0, 0 };
    for (0..n) |k| {
        const y: f64 = @floatFromInt(2 * k);
        points[4 * k + 2 ..][0..4].* = .{ .{ 5, y }, .{ 5, y + 1 }, .{ 1, y + 1 }, .{ 1, y + 2 } };
    }
    points[4 * n + 2] = .{ 5, width - 1 };
    points[4 * n + 3] = .{ 5, width };
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    var body = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer body.deinit();
    var index = try index_mod.FaceIndex.build(allocator, &body, &diag);
    defer index.deinit(allocator);
    work.reset();
    for ([_]f64{ -0.5, 0, 0.5 }) |by| for ([_][2]f64{ .{ 3, 1 + by * tol.zone }, .{ 5 + by * tol.zone, 0.5 } }) |at| {
        const hits = try raycast.cast(allocator, &body, &index, .{ at[0], -1, at[1] }, .{ at[0], width + 1, at[1] }, .{}, &diag);
        defer allocator.free(hits);
        // In and out of each tooth
        try testing.expectEqual(2 * (n + 1), hits.len);
    };
    for (0..2 * n + 1) |k| {
        const place = try point_in_body.classify(allocator, &body, &index, .{ 3, @as(f64, @floatFromInt(k)) + 0.5, 0.5 }, .{}, &diag);
        try testing.expectEqual(if (k % 2 == 0) point_in_body.Place.inside else .outside, place);
    }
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

/// Quickhull over a drum with a cone at 45° on either end (no flat of many triangles to
/// merge, a count of its own), and a point off the top rim over the middle of each of its
/// sides, square between the side and the cone, which quickhull passes by as each round
/// ends and takes last, one by one (`Quickhull.passedOutside`).
fn drumOf(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec3, n + 2);
    defer allocator.free(points);
    const k = n / 3;
    const w = 2 * std.math.pi / @as(f64, @floatFromInt(k));
    for (points[0..n], 0..) |*p, i| {
        const t = w * @as(f64, @floatFromInt(i % k));
        p.* = if (i < 2 * k) .{ 50 * @cos(t), 50 * @sin(t), if (i < k) 0 else 10 } else off: {
            const by = (DRUM_OFF + DRUM_UNEVEN * @mod(std.math.phi * @as(f64, @floatFromInt(i)), 1)) * tol.zone;
            const r = 50 * @cos(w / 2) + by * @cos(std.math.pi / 8.0);
            break :off .{ r * @cos(t + w / 2), r * @sin(t + w / 2), 10 + by * @sin(std.math.pi / 8.0) };
        };
    }
    points[n] = .{ 0, 0, -50 };
    points[n + 1] = .{ 0, 0, 60 };
    var qh = hull.Quickhull.init(allocator, points, 0, tol);
    defer qh.deinit();
    try qh.build();
    // Each of them a corner
    try testing.expectEqual(n + 2, qh.corner.count());
}

/// Quickhull over a drum with flat ends, a point under a zone off the top rim over the middle
/// of each of its sides: ends of many triangles in one plane each, merged into one face
/// (`hull_faces.merge`).
fn flatDrumOf(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec3, n);
    defer allocator.free(points);
    const k = n / 3;
    const w = 2 * std.math.pi / @as(f64, @floatFromInt(k));
    const off = FLAT_DRUM_OFF * tol.zone;
    for (points, 0..) |*p, i| {
        const t = w * @as(f64, @floatFromInt(i % k));
        const r = 50 * @cos(w / 2) + off;
        p.* = if (i < 2 * k) .{ 50 * @cos(t), 50 * @sin(t), if (i < k) 0 else 10 } else .{ r * @cos(t + w / 2), r * @sin(t + w / 2), 10 + off };
    }
    var qh = hull.Quickhull.init(allocator, points, 0, tol);
    defer qh.deinit();
    try qh.build();
}

/// Quickhull over a cone of `n` sides each within the zone of the next one's plane, its three corners
/// on the base some 79 zones off one line at any `n`: each pair of sides is kept apart, over a base
/// of `n - 2` triangles (`hull_faces.merge`).
fn shallowConeOf(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec3, n + 1);
    defer allocator.free(points);
    const sides: f64 = @floatFromInt(n);
    const r = SHALLOW_RADIUS * sides * sides;
    for (points[0..n], 0..) |*p, i| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / sides;
        p.* = .{ r * @cos(t), r * @sin(t), 0 };
    }
    points[n] = .{ 0, 0, SHALLOW_HEIGHT * sides * sides };
    var qh = hull.Quickhull.init(allocator, points, 0, tol);
    defer qh.deinit();
    try qh.build();
    var faces: usize = 0;
    for (qh.faces.items, 0..) |f, i| faces += @intFromBool(!f.disabled and f.plane == i);
    try testing.expectEqual(n + 1, faces);
}

/// The interner's sets (`intern_set`): a polyhedron of a sphere's facets by `bands`
/// latitude bands (each face asks its plane with its corners, each edge its line, the
/// bands' quads two triangles in one plane, the rings' edges parallel ring to ring), and a
/// staircase of as many steps extruded (its uprights all parallel, its sides' planes and
/// its caps' edges two parallel families, none on one line or plane).
fn setsOf(bands: usize) !void {
    const allocator = talloc.allocator();
    const around = 2 * bands;
    var points: std.ArrayList([3]f64) = .empty;
    defer points.deinit(allocator);
    var triangles: std.ArrayList([3]u32) = .empty;
    defer triangles.deinit(allocator);
    try points.append(allocator, .{ 0, 0, 10 });
    for (1..bands) |i| {
        const phi = std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(bands));
        for (0..around) |j| {
            const theta = 2 * std.math.pi * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(around));
            try points.append(allocator, .{ 10 * @sin(phi) * @cos(theta), 10 * @sin(phi) * @sin(theta), 10 * @cos(phi) });
        }
    }
    try points.append(allocator, .{ 0, 0, -10 });
    const last: u32 = @intCast(points.items.len - 1);
    const ring = struct {
        fn at(band: usize, j: usize, n: usize) u32 {
            return @intCast(1 + (band - 1) * n + (j % n));
        }
    }.at;
    for (0..around) |j| try triangles.append(allocator, .{ 0, ring(1, j, around), ring(1, j + 1, around) });
    for (1..bands - 1) |i| for (0..around) |j| {
        try triangles.append(allocator, .{ ring(i, j, around), ring(i + 1, j, around), ring(i + 1, j + 1, around) });
        try triangles.append(allocator, .{ ring(i, j, around), ring(i + 1, j + 1, around), ring(i, j + 1, around) });
    };
    for (0..around) |j| try triangles.append(allocator, .{ last, ring(bands - 1, j + 1, around), ring(bands - 1, j, around) });
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sphere = try primitives.polyhedron(allocator, tol, points.items, triangles.items, &diag);
    sphere.deinit();
    const steps = 4 * bands * bands;
    var outline: std.ArrayList(Vec2) = .empty;
    defer outline.deinit(allocator);
    try outline.appendSlice(allocator, &.{ .{ 0, 0 }, .{ @floatFromInt(steps), 0 } });
    for (0..steps) |k| {
        const x: f64 = @floatFromInt(steps - k);
        const y: f64 = @floatFromInt(k + 1);
        try outline.appendSlice(allocator, &.{ .{ x, y }, .{ x - 1, y } });
    }
    var sheet = try primitives.polygon(allocator, tol, outline.items, &diag);
    defer sheet.deinit();
    var stairs = try sweep.extrude(allocator, &sheet, .{ 0, 0, 5 }, .{}, &diag);
    stairs.deinit();
}

const FlatSide = enum { level, slanted, one_corner_off, rough };

/// A block whose bottom is `2·side²` triangles, level or slanted (the whole turned about x):
/// one flat side's faces, each on a plane of its own to rounding; or slanted with one corner, or
/// every one, off it by more than the rounding and far less than the zone.
fn flatSideOf(side: usize, kind: FlatSide) !void {
    const allocator = talloc.allocator();
    const n: u32 = @intCast(side + 1);
    var points: std.ArrayList([3]f64) = .empty;
    defer points.deinit(allocator);
    var triangles: std.ArrayList([3]u32) = .empty;
    defer triangles.deinit(allocator);
    const turn: f64 = if (kind == .level) 0 else 0.7;
    var prng = std.Random.DefaultPrng.init(0x56);
    for (0..n) |i| for (0..n) |j| {
        const y: f64 = @floatFromInt(j);
        const off: f64 = switch (kind) {
            .level, .slanted => 0,
            .one_corner_off => if (i == 3 and j == 3) 0.01 * tol.zone else 0,
            .rough => 0.04 * tol.zone * (prng.random().float(f64) - 0.5),
        };
        try points.append(allocator, .{ @floatFromInt(i), y * @cos(turn) - off * @sin(turn), y * @sin(turn) + off * @cos(turn) });
    };
    const apex: u32 = @intCast(points.items.len);
    const middle = @as(f64, @floatFromInt(side)) / 2;
    try points.append(allocator, .{ middle, middle * @cos(turn) - middle * @sin(turn), middle * @sin(turn) + middle * @cos(turn) });
    for (0..n - 1) |i| for (0..n - 1) |j| {
        const a: u32 = @intCast(i * n + j);
        try triangles.appendSlice(allocator, &.{ .{ a, a + n + 1, a + n }, .{ a, a + 1, a + n + 1 } });
    };
    // The four sides from the rim to a point over the middle
    for (0..n - 1) |k| {
        const at: u32 = @intCast(k);
        const last = (n - 1) * n;
        try triangles.appendSlice(allocator, &.{
            .{ at * n, (at + 1) * n, apex },
            .{ (at + 1) * n + n - 1, at * n + n - 1, apex },
            .{ at + 1, at, apex },
            .{ last + at, last + at + 1, apex },
        });
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    work.reset();
    var body = try primitives.polyhedron(allocator, tol, points.items, triangles.items, &diag);
    body.deinit();
}

fn flatSideLevel(side: usize) !void {
    try flatSideOf(side, .level);
}

fn flatSideSlanted(side: usize) !void {
    try flatSideOf(side, .slanted);
}

fn flatSideOneCornerOff(side: usize) !void {
    try flatSideOf(side, .one_corner_off);
}

fn flatSideRough(side: usize) !void {
    try flatSideOf(side, .rough);
}

/// A star polygon's `n` points, alternating radii 10 and 6.
fn starPoints(allocator: std.mem.Allocator, n: usize) ![]Vec2 {
    const points = try allocator.alloc(Vec2, n);
    for (points, 0..) |*p, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
        const r: f64 = if (k % 2 == 0) 10 else 6;
        p.* = .{ r * @cos(t), r * @sin(t) };
    }
    return points;
}

/// A star of `n` points extruded: each tooth's slanted sides have boxes that hold many others'.
fn starExtruded(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try starPoints(allocator, n);
    defer allocator.free(points);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    work.reset();
    var star = try sweep.extrude(allocator, &sheet, .{ 0, 0, 5 }, .{}, &diag);
    star.deinit();
}

/// A box taken out of the middle of a star of `n` sides, through its top.
fn starCut(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try starPoints(allocator, n);
    defer allocator.free(points);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    var star = try sweep.extrude(allocator, &sheet, .{ 0, 0, 5 }, .{}, &diag);
    defer star.deinit();
    var hole = try pipeline_test.box(.{ -5, -5, 2 }, .{ 5, 5, 7 });
    defer hole.deinit();
    work.reset();
    var cut = try pipeline.boolean(allocator, &star, &hole, .difference, .{}, &diag, null);
    cut.deinit();
}

/// A star of `n` sides set into a pocket of its own shape in a plate of another material: their
/// tops are one plane and stay two faces, the star's outline one closed chain between them.
fn starInlaid(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try starPoints(allocator, n);
    defer allocator.free(points);
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    var star = try sweep.extrude(allocator, &sheet, .{ 0, 0, 5 }, .{}, &diag);
    defer star.deinit();
    for (star.faces.items) |*f| f.attribute = 1;
    var block = try pipeline_test.box(.{ -20, -20, -5 }, .{ 20, 20, 5 });
    defer block.deinit();
    var pocketed = try pipeline.boolean(allocator, &block, &star, .difference, .{}, &diag, null);
    defer pocketed.deinit();
    work.reset();
    var inlaid = try pipeline.boolean(allocator, &pocketed, &star, .@"union", .{}, &diag, null);
    defer inlaid.deinit();
    // The plate's twelve edges and the outline
    try testing.expectEqual(12 + n, inlaid.counts().edges);
}

/// The lines of a star's `n` sides and the planes of the faces they rise as, decided together.
fn starSets(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try starPoints(allocator, n);
    defer allocator.free(points);
    const pieces = try allocator.alloc(intern_set.Piece, n);
    defer allocator.free(pieces);
    const corners = try allocator.alloc([4]Vec3, n);
    defer allocator.free(corners);
    const faces = try allocator.alloc(intern_set.Face, n);
    defer allocator.free(faces);
    for (pieces, corners, faces, 0..) |*piece, *c, *face, i| {
        const p = points[i];
        const q = points[(i + 1) % n];
        piece.* = .{ .{ p[0], p[1], 0 }, .{ q[0], q[1], 0 } };
        c.* = .{ piece[0], piece[1], .{ q[0], q[1], 5 }, .{ p[0], p[1], 5 } };
        const along = vec.normalized(vec.sub(piece[1], piece[0])).?;
        face.* = .{ .frame = .{ .origin = piece[0], .x = along, .y = .{ 0, 0, 1 }, .z = vec.cross(along, .{ 0, 0, 1 }) }, .holds = c };
    }
    work.reset();
    var lines: intern_set.Decided(curves.Line) = .{};
    defer lines.deinit(allocator);
    try intern_set.lines(allocator, tol, pieces, &lines);
    var planes: intern_set.Decided(surfaces.Plane) = .{};
    defer planes.deinit(allocator);
    try intern_set.planes(allocator, tol, faces, &planes);
    try testing.expectEqual(n, lines.records.items.len);
    try testing.expectEqual(n, planes.records.items.len);
}

/// A comb's outline of `n` teeth, `combExtruded`'s.
fn combOutline(allocator: std.mem.Allocator, n: usize) ![]Vec2 {
    const points = try allocator.alloc(Vec2, 4 * n + 2);
    for (0..n) |i| {
        const x: f64 = @floatFromInt(i);
        points[4 * i ..][0..4].* = .{ .{ x, 1 }, .{ x + 0.5, 1 }, .{ x + 0.5, 2 }, .{ x + 1, 2 } };
    }
    points[4 * n ..][0..2].* = .{ .{ @floatFromInt(n), 0 }, .{ 0, 0 } };
    return points;
}

/// The points strictly inside a comb of `n` teeth, the clearest first.
fn combInside(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try combOutline(allocator, n);
    defer allocator.free(points);
    var inside: std.ArrayList(Vec3) = .empty;
    defer inside.deinit(allocator);
    work.reset();
    try overlap.interiorPoints(allocator, .{ .origin = vec.ZERO3, .x = vec.X3, .y = vec.Y3, .z = vec.Z3 }, points, &.{ 0, @intCast(points.len) }, &.{}, &inside);
    try testing.expect(inside.items.len > n);
}

/// A comb of `n` teeth drawn and extruded: its tips lie on one line and its floors on another, in turn.
fn combExtruded(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    work.reset();
    var body = try combMade(allocator, n, &diag);
    body.deinit();
}

/// `combExtruded`'s comb.
fn combMade(allocator: std.mem.Allocator, n: usize, diag: *Diagnostics) !Body {
    const points = try combOutline(allocator, n);
    defer allocator.free(points);
    var sheet = try primitives.polygon(allocator, tol, points, diag);
    defer sheet.deinit();
    return sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, diag);
}

/// A comb of `n` teeth asked the overlap rules.
fn combRules(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var body = try combMade(allocator, n, &diag);
    defer body.deinit();
    work.reset();
    try overlap.check(allocator, &body, .{}, &diag);
}

/// A gear of `n` teeth as deep as they are wide, its tips on one circle and its floors on another,
/// extruded and asked the overlap rules.
fn gearRules(n: usize) !void {
    return toothedRules(n, 1 - 2 * std.math.pi / @as(f64, @floatFromInt(n)), true);
}

/// A gear of `n` straight-sided teeth a twentieth of its size deep: a tip's plane passes over many of the
/// others.
fn starRules(n: usize) !void {
    return toothedRules(n, 0.95, false);
}

fn toothedRules(n: usize, floor: f64, round: bool) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const edges = try allocator.alloc(primitives.OutlineEdge, 4 * n);
    defer allocator.free(edges);
    const pitch = 2 * std.math.pi / @as(f64, @floatFromInt(n));
    const radii = [2]f64{ 1, floor };
    for (0..n) |i| {
        var at: [5]Vec2 = undefined;
        for (&at, [5]f64{ 0, 0.5, 0.5, 1, 1 }, [5]usize{ 0, 0, 1, 1, 0 }) |*p, part, k| {
            const turn = pitch * (@as(f64, @floatFromInt(if (part == 1 and i + 1 == n) 0 else i)) + if (part == 1 and i + 1 == n) 0 else part);
            p.* = .{ radii[k] * @cos(turn), radii[k] * @sin(turn) };
        }
        for (edges[4 * i ..][0..4], 0..) |*e, k| {
            e.* = .{ .a = at[k], .b = at[k + 1], .arc = if (round and k % 2 == 0) .{ .c = .{ 0, 0 }, .r = radii[k / 2], .ccw = true } else null };
        }
    }
    var sheet = try primitives.outlines(allocator, tol, &.{edges}, &diag);
    defer sheet.deinit();
    var body = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer body.deinit();
    work.reset();
    try overlap.check(allocator, &body, .{}, &diag);
}

/// A comb of `n` teeth sharpened to an edge along its tips, a few zones off one line, and asked the
/// overlap rules: its top and the slant beneath share every tip.
fn combSharpened(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const points = try combOutline(allocator, n);
    defer allocator.free(points);
    for (0..n) |i| for (points[4 * i + 2 ..][0..2]) |*p| {
        p[1] += (@as(f64, @floatFromInt(i % 7)) - 3) * 10 * tol.zone;
    };
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    var comb = try sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag);
    defer comb.deinit();
    const size = 4 * @as(f64, @floatFromInt(n));
    var block = try primitives.box(allocator, tol, size, size, size, true, &diag);
    defer block.deinit();
    const place = mat.Affine.translate(.{ 0, 2, 1 }).compose(&mat.Affine.rotate(vec.X3, SHARP_SLOPE)).compose(&mat.Affine.translate(.{ 0, 0, size / 2 }));
    var over = try transform.transform(allocator, &block, &place, .{}, &diag);
    defer over.deinit();
    work.reset();
    // What is over a plane that falls from the line of its tips: a wedge, its edge the tips
    var made = try pipeline.boolean(allocator, &comb, &over, .intersection, .{}, &diag, null);
    defer made.deinit();
    try overlap.check(allocator, &made, .{}, &diag);
}

/// A plate whose front zigzags `SAW_OUT` tolerances either side of a line, `n` corners, less what is
/// over a plane that falls to that line: the plate's top and the plane share every corner.
fn sawSloped(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const long: f64 = @floatFromInt(n);
    const points = try allocator.alloc(Vec2, n + 3);
    defer allocator.free(points);
    for (points[0 .. n + 1], 0..) |*p, i| p.* = .{ @floatFromInt(i), if (i % 2 == 0) SAW_OUT * tol.xsect else -SAW_OUT * tol.xsect };
    points[n + 1] = .{ long, long };
    points[n + 2] = .{ 0, long };
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    var block = try sweep.extrude(allocator, &sheet, .{ 0, 0, long }, .{}, &diag);
    defer block.deinit();
    var big = try primitives.box(allocator, tol, 10 * long, 10 * long, 10 * long, true, &diag);
    defer big.deinit();
    const place = mat.Affine.rotate(vec.X3, SHARP_SLOPE).compose(&mat.Affine.translate(.{ 0, 0, 5 * long }));
    var over = try transform.transform(allocator, &big, &place, .{}, &diag);
    defer over.deinit();
    work.reset();
    var made = try pipeline.boolean(allocator, &block, &over, .difference, .{}, &diag, null);
    defer made.deinit();
}

/// A comb of `n` teeth joined to a bar across every tooth, clear of its ends.
fn combBarred(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var body = try combMade(allocator, n, &diag);
    defer body.deinit();
    const long: f64 = @floatFromInt(n);
    var straight = try primitives.box(allocator, tol, long + 2, 0.25, 2.5, false, &diag);
    defer straight.deinit();
    const place = mat.Affine.translate(.{ -1, 1.25, 0.5 });
    var bar = try transform.transform(allocator, &straight, &place, .{}, &diag);
    defer bar.deinit();
    work.reset();
    var made = try pipeline.boolean(allocator, &body, &bar, .@"union", .{}, &diag, null);
    made.deinit();
}

/// `n` wedges about one line, each a third of its share of the turn, turned `turn` shares.
fn wedgesAbout(allocator: std.mem.Allocator, n: usize, turn: f64, diag: *Diagnostics) !Body {
    const points = try allocator.alloc([3]Vec2, n);
    defer allocator.free(points);
    const contours = try allocator.alloc([]const Vec2, n);
    defer allocator.free(contours);
    const share = 2 * std.math.pi / @as(f64, @floatFromInt(n));
    for (points, contours, 0..) |*p, *c, i| {
        const at = share * (@as(f64, @floatFromInt(i)) + turn);
        p.* = .{ .{ 0, 0 }, .{ FAN_RADIUS * @cos(at), FAN_RADIUS * @sin(at) }, .{ FAN_RADIUS * @cos(at + share / 3), FAN_RADIUS * @sin(at + share / 3) } };
        c.* = p;
    }
    var sheet = try primitives.polygonsEvenOdd(allocator, tol, contours, diag);
    defer sheet.deinit();
    return sweep.extrude(allocator, &sheet, .{ 0, 0, 1 }, .{}, diag);
}

/// Two fans of `n` wedges about one line, each wedge between two of the other's, joined.
fn fansJoined(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var a = try wedgesAbout(allocator, n, 0, &diag);
    defer a.deinit();
    var b = try wedgesAbout(allocator, n, 0.5, &diag);
    defer b.deinit();
    work.reset();
    var made = try pipeline.boolean(allocator, &a, &b, .@"union", .{}, &diag, null);
    made.deinit();
}

/// The hull of a polygon of `n` points on a circle, each a corner of it, or of `n` discs in a row.
fn sketchHull(comptime discs: bool) fn (usize) anyerror!void {
    return struct {
        fn run(n: usize) !void {
            const allocator = talloc.allocator();
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            const sheets = try allocator.alloc(Body, if (discs) n else 1);
            defer allocator.free(sheets);
            const given = try allocator.alloc(*const Body, sheets.len);
            defer allocator.free(given);
            var made: usize = 0;
            defer for (sheets[0..made]) |*s| s.deinit();
            for (sheets, given, 0..) |*s, *g, i| {
                if (discs) {
                    const x: f64 = @floatFromInt(i);
                    const c = Vec2{ x, 0 };
                    s.* = try primitives.outlines(allocator, tol, &.{&.{
                        .{ .a = .{ x + 0.4, 0 }, .b = .{ x - 0.4, 0 }, .arc = .{ .c = c, .r = 0.4, .ccw = true } },
                        .{ .a = .{ x - 0.4, 0 }, .b = .{ x + 0.4, 0 }, .arc = .{ .c = c, .r = 0.4, .ccw = true } },
                    }}, &diag);
                } else {
                    const points = try allocator.alloc(Vec2, n);
                    defer allocator.free(points);
                    for (points, 0..) |*q, k| {
                        const turn = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
                        q.* = .{ 100 * @cos(turn), 100 * @sin(turn) };
                    }
                    s.* = try primitives.polygon(allocator, tol, points, &diag);
                }
                made += 1;
                g.* = s;
            }
            work.reset();
            var all = try sketch_hull.hull(allocator, given, .{}, &diag);
            all.deinit();
        }
    }.run;
}

/// A polygon with a side of `n` points, each off its line by a little under a third of the zone.
fn roughSide(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec2, n + 2);
    defer allocator.free(points);
    var random = std.Random.DefaultPrng.init(7);
    for (points[0..n], 0..) |*p, k| p.* = .{ @as(f64, @floatFromInt(k)) * 4e-4, (random.random().float(f64) * 2 - 1) * 0.3 * tol.zone };
    points[n] = .{ points[n - 1][0], 1 };
    points[n + 1] = .{ 0, 1 };
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    work.reset();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    try testing.expectEqual(4, sheet.edges.items.len);
}

/// A star polygon of `n` points triangulated.
fn starTriangulated(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try starPoints(allocator, n);
    defer allocator.free(points);
    const starts = [_]u32{ 0, @intCast(n) };
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const triangles = try triangulate.triangulate(allocator, .{ .points = points, .starts = &starts }, &diag);
    allocator.free(triangles);
}

/// A star of `n` points grown and shrunk by more than its teeth are wide: each tooth's sides,
/// moved, pass over dozens of others'.
fn starOffset(comptime join: offset.Join) fn (usize) anyerror!void {
    return struct {
        fn run(n: usize) !void {
            const allocator = talloc.allocator();
            const points = try starPoints(allocator, n);
            defer allocator.free(points);
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            var sheet = try primitives.polygon(allocator, tol, points, &diag);
            defer sheet.deinit();
            work.reset();
            for ([_]f64{ STAR_OFFSET, -STAR_OFFSET }) |delta| {
                var moved = try offset.offset(allocator, &sheet, delta, join, 2, .{}, &diag);
                moved.deinit();
            }
        }
    }.run;
}

/// A larger star of `n` points shrunk by `by`.
fn starShrunk(comptime by: f64) fn (usize) anyerror!void {
    return struct {
        fn run(n: usize) !void {
            const allocator = talloc.allocator();
            const points = try starPoints(allocator, n);
            defer allocator.free(points);
            for (points, 0..) |*p, k| p.* = vec.scale2(vec.normalized2(p.*).?, if (k % 2 == 0) DEEP_TIPS else DEEP_ROOTS);
            var diag = Diagnostics.init(allocator);
            defer diag.deinit();
            var sheet = try primitives.polygon(allocator, tol, points, &diag);
            defer sheet.deinit();
            work.reset();
            var moved = try offset.offset(allocator, &sheet, -by, .round, 2, .{}, &diag);
            moved.deinit();
        }
    }.run;
}

/// The same star shrunk, and beside it a small regular polygon shrunk past its middle, where every
/// cut of its own ends within a few zones of the others.
fn starBesideRound(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try starPoints(allocator, n);
    defer allocator.free(points);
    var round: [ROUND_SIDES]Vec2 = undefined;
    for (&round, 0..) |*p, k| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / ROUND_SIDES;
        p.* = .{ ROUND_AT + ROUND_SHARE * STAR_OFFSET * @cos(t), ROUND_SHARE * STAR_OFFSET * @sin(t) };
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try sketch_boolean.evenOdd(allocator, tol, &.{ points, &round }, &diag);
    defer sheet.deinit();
    work.reset();
    var moved = try offset.offset(allocator, &sheet, -STAR_OFFSET, .round, 2, .{}, &diag);
    moved.deinit();
}

/// An outline of `n` points with four sides so flat that a line holds a run of them, the first
/// point in the middle of one.
fn flatOvalMade(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec2, n);
    defer allocator.free(points);
    for (points, 0..) |*p, k| {
        const t = 2 * std.math.pi * (@as(f64, @floatFromInt(k)) + 0.5) / @as(f64, @floatFromInt(n));
        const c = @cos(t);
        const s = @sin(t);
        const r = std.math.pow(f64, std.math.pow(f64, @abs(c), OVAL_POWER) + std.math.pow(f64, @abs(s), OVAL_POWER), -1 / OVAL_POWER);
        p.* = .{ r * c, r * s };
    }
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    sheet.deinit();
}

/// A square whose lower side is `n` points up to a third of the zone off it: one line.
fn noisySideMade(n: usize) !void {
    const allocator = talloc.allocator();
    const points = try allocator.alloc(Vec2, n + 3);
    defer allocator.free(points);
    var prng = std.Random.DefaultPrng.init(5);
    for (points[0..n], 0..) |*p, k| {
        const off = if (k == 0) 0 else tol.zone / 3 * (2 * prng.random().float(f64) - 1);
        p.* = .{ 10 * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n)), off };
    }
    points[n..][0..3].* = .{ .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(allocator, tol, points, &diag);
    defer sheet.deinit();
    try testing.expectEqual(4, sheet.edges.items.len);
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
    try expectGrowth(prismUnion, PRISM_SIDES, 4 * PRISM_SIDES, &.{ .pave_pairs, .pave_merges, .overlay_passes, .overlay_pairs, .overlay_faces, .overlay_nest, .weld_near, .bvh_visits, .walk_steps, .check_pairs }, &.{.mesh_steps});
}

test "Complexity: a cone's sides are not each asked with every other at its apex by a boolean (find ug)" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(coneJoined, PRISM_SIDES, 4 * PRISM_SIDES, &.{ .pave_pairs, .bvh_visits, .walk_steps, .check_pairs }, &.{});
}

/// A steep cone of `n` flat sides and a box with a corner on its axis 3.5 zones under the tip: off the
/// tip, and within reach of every side.
fn cornerUnderTip(n: usize) !void {
    const allocator = talloc.allocator();
    var diag = Diagnostics.init(allocator);
    defer diag.deinit();
    const points = try allocator.alloc(Vec3, n + 1);
    defer allocator.free(points);
    for (points[0..n], 0..) |*p, i| {
        const t = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        p.* = .{ 5 * @cos(t), 5 * @sin(t), 0 };
    }
    points[n] = .{ 0, 0, 10 };
    var cone = try hull.hull(allocator, tol, points, &diag);
    defer cone.deinit();
    const under = 10 - 3.5 * tol.zone;
    var beside = try pipeline_test.box(.{ 0, 0, under - 3 }, .{ 7, 7, under });
    defer beside.deinit();
    work.reset();
    try testing.expectError(error.Degenerate, pipeline.boolean(allocator, &cone, &beside, .@"union", .{}, &diag, null));
    try testing.expectEqual(.below_feature_size, diag.first().?.code);
}

test "Complexity: a corner within reach of all a cone's sides, off its tip, is refused by the first two that do not meet there" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(cornerUnderTip, PRISM_SIDES, 4 * PRISM_SIDES, &.{.pave_pairs}, &.{});
}

test "Complexity: many bars joined to their copies ask each plane and edge they share of the faces and features beside it alone (find su)" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(barsMoved, PRISM_SIDES, 4 * PRISM_SIDES, &.{ .result_sources, .pave_order, .pave_pairs, .bvh_visits, .walk_steps, .check_pairs }, &.{});
}

test "Complexity: a comb's slice at its notches' tips asks each tip of the trace beside it alone" {
    try expectGrowth(combSliced, PRISM_SIDES, 4 * PRISM_SIDES, &.{.section_steps}, &.{});
}

test "Complexity: a plate joined to a sheet of pegs" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(platePegs, GRID_SIDE, 2 * GRID_SIDE, &.{ .canary_pairs, .pave_pairs, .pave_merges, .overlay_passes, .overlay_pairs, .overlay_faces, .overlay_nest, .weld_near, .bvh_visits, .walk_steps, .check_pairs }, &.{});
}

test "Complexity: many small inlays in a plate, in another material, are each asked of the plate's top beside them alone" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(plateInlaid, GRID_SIDE, 2 * GRID_SIDE, &.{ .pair_loops, .pave_blocks, .fold_pairs, .pair_rules, .overlay_pairs, .overlay_nest, .pave_pairs, .bvh_visits }, &.{});
}

test "Complexity: a list of solids joined, apart or each across its neighbours, takes few steps" {
    talloc.begin();
    defer talloc.end();
    const counters = [_]Counter{ .chain_neighbours, .chain_faces, .pave_pairs, .pave_merges, .bvh_visits, .walk_steps, .check_pairs, .shell_marks, .canary_pairs };
    // Apart, no pair of the paves' is asked
    try expectGrowth(listJoined(1), LIST_SIDE, 2 * LIST_SIDE, &.{ .chain_neighbours, .chain_faces, .bvh_visits, .walk_steps, .shell_marks, .canary_pairs }, &.{});
    try expectGrowth(listJoined(2.5), LIST_SIDE, 2 * LIST_SIDE, &counters, &.{});
}

test "Complexity: a sketch of many islands" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(ringsSketch, RINGS_SIDE, 2 * RINGS_SIDE, &.{ .overlay_pairs, .overlay_faces, .overlay_nest, .weld_near, .runs_holds, .walk_steps, .check_pairs }, &.{});
}

test "Complexity: a sketch of many holes" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedSketch, RINGS_SIDE, 2 * RINGS_SIDE, &.{ .overlay_pairs, .overlay_faces, .overlay_nest, .weld_near, .runs_holds, .walk_steps, .check_pairs }, &.{});
}

test "Complexity: a sketch of many overlapping discs, their halves joined at smooth vertices" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(discsSketch, DISCS_SIDE, 2 * DISCS_SIDE, &.{ .overlay_passes, .overlay_pairs, .overlay_smooth, .weld_near }, &.{});
}

test "Complexity: arcs whose ends lie off their circles ask only the arcs of their circle there" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(arcsOffTheirCircles, OFF_ARCS, 4 * OFF_ARCS, &.{ .overlay_pairs, .overlay_smooth, .bvh_visits, .weld_near }, &.{});
}

test "Complexity: whether an open outline closes is worked out once, not for each of its edges" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(openZigzag, OPEN_POINTS, 4 * OPEN_POINTS, &.{ .overlay_pairs, .overlay_faces, .weld_near }, &.{});
}

test "Complexity: an overlay of lines alone does no work for smooth vertices" {
    // A smooth vertex joins two arcs (`Overlay.Joint`): with none, the overlay pays
    // nothing for them, at its ends' weld or at any pass (the bench's prisms were 10%
    // slower, and its pegs 13%, for a table of every end, a sort of every vertex at the
    // weld and a copy of them at each pass, made with none smooth, 2026-12-09)
    talloc.begin();
    defer talloc.end();
    try expectNone(prismUnion, PRISM_SIDES, .overlay_passes, &.{.overlay_smooth});
    try expectNone(platePegs, GRID_SIDE, .overlay_passes, &.{.overlay_smooth});
    try expectNone(ringsSketch, RINGS_SIDE, .overlay_pairs, &.{.overlay_smooth});
}

test "Complexity: a body with no arc builds no tables of smooth vertices" {
    // Only an arc makes a vertex smooth (`topology/smooth.zig`): a body with none pays
    // nothing for them at its sweep, its check or its nearest features (the bench's box
    // ×1000 ran 5-10% slower for three tables built at every check of a solid,
    // 2026-12-10); the discs' sketch, all arcs, builds them
    talloc.begin();
    defer talloc.end();
    try expectNone(prismUnion, PRISM_SIDES, .check_pairs, &.{.smooth_steps});
    try expectNone(platePegs, GRID_SIDE, .check_pairs, &.{.smooth_steps});
    try expectNone(discsSketch, DISCS_SIDE, .smooth_steps, &.{});
}

test "Complexity: the checker on a plate of many holes" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedPlateChecked, GRID_SIDE, 2 * GRID_SIDE, &.{ .walk_steps, .check_pairs }, &.{});
}

test "Complexity: the checker on many boxes counts each shell's own vertices and edges" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(boxesChecked, GRID_SIDE, 2 * GRID_SIDE, &.{ .walk_steps, .shell_marks }, &.{});
}

test "Complexity: the mesh of a plate of many holes grows near linearly in them" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedPlateMeshed, GRID_SIDE, 2 * GRID_SIDE, &.{ .mesh_steps, .walk_steps }, &.{});
}

test "Complexity: the mesh of a round face grows near linearly in its grid's points, however many edges its rings have" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(torusMeshed, TORUS_SEGMENTS, 2 * TORUS_SEGMENTS, &.{ .mesh_steps, .mesh_inside }, &.{});
}

test "Complexity: the mesh of many rings about one axis asks each ring of those beside it alone" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(ringsTurnedMeshed, TURNED_SIDE, 2 * TURNED_SIDE, &.{ .mesh_steps, .wall_pairs, .bvh_visits, .walk_steps }, &.{});
}

test "Complexity: the walls of a leaning tube are looked for in no more steps than those of a level one (find sw)" {
    talloc.begin();
    defer talloc.end();
    var visits: [2]u64 = undefined;
    for ([_]f64{ 0, 2.1 }, &visits) |turn, *n| {
        try tubeMeshed(turn);
        n.* = work.read(.bvh_visits);
    }
    errdefer std.debug.print("{d} visits level, {d} leaning\n", .{ visits[0], visits[1] });
    try testing.expect(visits[0] > 0 and @as(f64, @floatFromInt(visits[1])) < 1.2 * @as(f64, @floatFromInt(visits[0])));
}

test "Complexity: a run past a round edge flat at its crest the tolerance off it is asked in a few parts, whatever the frame" {
    // A room with a lens on the axis, its round side as high as the tolerance: the faces of the two
    // caps meet along the axis beside it. Only straight edges held a stretch of it whole, and by how
    // fast a distance can change alone it was halved down to the rounding all about the crest: 2 s at
    // 1.99 zones, and at 2 no end (the review of m5-hold5)
    talloc.begin();
    defer talloc.end();
    var most: u64 = 0;
    for ([_]f64{ 1.5, 1.99, 1.999999, 2, 2.000001, 2.01 }) |rise| for ([_]f64{ 0.01, 0.1, 1 }) |long| for (test_moves.movesAt(CREST_OUT), 0..) |placed, m| {
        errdefer std.debug.print("a side {d} long and {d} zones high, move {d}\n", .{ long, rise, m });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        errdefer std.debug.print("{f}\n", .{diag});
        const up = rise * tol.zone;
        const back = (long * long / 4 - up * up) / (2 * up);
        const corners = [_]Vec2{ .{ 0, -1 }, .{ 1, -1 }, .{ 1, 2 }, .{ 0, 2 }, .{ 0, long }, .{ 0, 0 } };
        var ring: [corners.len]primitives.OutlineEdge = undefined;
        for (&ring, corners, 0..) |*e, a, i| e.* = .{ .a = a, .b = corners[(i + 1) % corners.len] };
        ring[4].arc = .{ .c = .{ -back, long / 2 }, .r = back + up, .ccw = false };
        var drawn = try primitives.outlines(talloc.allocator(), .fromZone(1e-7), &.{&ring}, &diag);
        defer drawn.deinit();
        var sheet = try transform.transform(talloc.allocator(), &drawn, &placed.affine, .{}, &diag);
        defer sheet.deinit();
        var solid = try sweep.revolve(talloc.allocator(), &sheet, placed.affine.point(vec.ZERO3), placed.affine.vector(if (placed.mirrored) vec.neg(vec.Y3) else vec.Y3), 2, .{}, &diag);
        defer solid.deinit();
        work.reset();
        overlap.check(talloc.allocator(), &solid, .{ .tolerance = tol }, &diag) catch {};
        most = @max(most, work.read(.beside_parts));
    };
    try testing.expect(most > 0 and most < CREST_PARTS);
}

test "Complexity: a point's rays at a plate of many holes" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(holedPlateRays, GRID_SIDE, 2 * GRID_SIDE, &.{ .rays, .ray_faces, .bvh_visits, .walk_steps }, &.{});
}

test "Complexity: a ray beside a rim asks as few of its pieces however small the rim is (find ov)" {
    // Halved from one end on, a circle of 1e-3 was asked in millions of pieces, one cast up to 2.4 s
    talloc.begin();
    defer talloc.end();
    for ([_]f64{ 1, 0.5 }) |share| for (RIM_SIZES) |r| for ([_]f64{ 0, 0.5, 0.9 }) |zones| {
        errdefer std.debug.print("semi-axes {d} and {d}, {d} zones off\n", .{ r, r * share, zones });
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var disc = try test_bodies.ellipseDisc(talloc.allocator(), tol, vec.X3, vec.Y3, r, r * share, 0.7, std.math.pi, &diag);
        defer disc.deinit();
        const y = r * share + zones * tol.zone;
        work.reset();
        var passes: usize = 0;
        for (0..disc.edges.items.len) |e| passes += @intFromBool(raycast.edgePass(&disc, .of(0), .of(@intCast(e)), .{ -2, y, 0 }, .{ 3, y, 0 }, tol.zone) != null);
        try testing.expectEqual(1, passes);
        const asked = work.read(.ray_bows);
        try testing.expect(asked > 0 and asked < RIM_PIECES);
    };
}

test "Complexity: rays along a comb's flat end and its tips, and points between its teeth, grow near linearly in its slots" {
    // Each gap between two meetings is asked by the faces and edges along it alone: the end's
    // every edge was gone over at each pair of meetings (until find pd). And a point in a slot by
    // a ray no longer than to the nearest wall: that one went on through every tooth
    talloc.begin();
    defer talloc.end();
    try expectGrowth(combAsked, COMB_SLOTS, 4 * COMB_SLOTS, &.{ .rays, .ray_faces, .bvh_visits, .walk_steps }, &.{});
}

test "Complexity: the hull of points on a sphere" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(hullOf, HULL_POINTS, 4 * HULL_POINTS, &.{ .bvh_visits, .walk_steps, .check_pairs, .hull_steps, .set_steps }, &.{});
}

test "Complexity: the hull of a drum with a point off each side of its rim, passed by until the last rounds" {
    talloc.begin();
    defer talloc.end();
    // Every such point asked of every face again for each of them, the steps grew as the
    // cube: 28 s for 4,800 points (the review of 2026-12-27); of every face once each, as
    // the square
    try expectGrowth(drumOf, DRUM_POINTS, 4 * DRUM_POINTS, &.{.hull_steps}, &.{});
}

test "Complexity: the hull of a drum whose flat ends are many triangles in one plane each" {
    talloc.begin();
    defer talloc.end();
    // Every corner of an end measured from every neighbour again each time the end had grown,
    // the steps grew as the cube: 0.4 s for 1,920 points (the review of 2026-12-27)
    try expectGrowth(flatDrumOf, FLAT_DRUM_POINTS, 4 * FLAT_DRUM_POINTS, &.{ .hull_steps, .merge_steps }, &.{});
}

test "Complexity: the hull of a shallow cone, each side kept apart from the next over a base of as many triangles" {
    talloc.begin();
    defer talloc.end();
    // Its base's corners passed by, each over a side by less than the zone, are asked of the
    // faces they lie over (`Quickhull.facesOver`): of every face of the hull, a cone of
    // 20,000 sides took 7.7 s (2026-12-31)
    try expectGrowth(shallowConeOf, SHALLOW_SIDES, 4 * SHALLOW_SIDES, &.{ .hull_steps, .merge_steps }, &.{});
}

test "Complexity: a cone's facets are not each asked for a fold with every other at its apex" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(coneMade, PRISM_SIDES, 4 * PRISM_SIDES, &.{.fold_pairs}, &.{});
}

test "Complexity: a pair of faces folded back has the overlap rules read it alone, whatever else the body holds" {
    // The sign ran every rule on every pair: a small wedge joined to a plate of 400 holes
    // clear of it took 28 s for 0.3 (the review of finds nt and nx, 2026-12-27)
    talloc.begin();
    defer talloc.end();
    const pairs = @backingInt(Counter.pair_rules);
    for ([_]usize{ GRID_SIDE, 2 * GRID_SIDE }) |side| try testing.expectEqual(1, (try countsOf(plateAndFold, side))[pairs]);
}

test "Complexity: the interner's sets of a sphere's facets and a staircase's sides grow near linearly in them" {
    // Asked through one tree of every item's box, a facet's plane met its neighbours' boxes
    // over a patch that grows with the sphere's facets (a hundred at 4,000 facets, all apart
    // by their angle), and a group's members are each measured over the whole group
    talloc.begin();
    defer talloc.end();
    try expectGrowth(setsOf, SET_BANDS, 2 * SET_BANDS, &.{ .set_steps, .bvh_visits }, &.{});
}

test "Complexity: the planes of a flat side's many triangles are decided near linearly in them" {
    // Each triangle's plane was asked of every other's corners, and measured over them all as
    // the side's: 26,240 faces, 12,800 of them the bottom, took 3.1 s for 0.3 (find sf)
    talloc.begin();
    defer talloc.end();
    try expectGrowth(flatSideLevel, SIDE_CELLS, 2 * SIDE_CELLS, &.{ .set_steps, .bvh_visits }, &.{});
    try expectGrowth(flatSideSlanted, SIDE_CELLS, 2 * SIDE_CELLS, &.{ .set_steps, .bvh_visits }, &.{});
    // A corner off the side by more than the rounding, or every one: the planes tie no longer,
    // and each was measured over every corner (7,440 faces 0.65 s, find sg)
    try expectGrowth(flatSideOneCornerOff, SIDE_CELLS, 2 * SIDE_CELLS, &.{ .set_steps, .bvh_visits }, &.{});
    try expectGrowth(flatSideRough, SIDE_CELLS, 2 * SIDE_CELLS, &.{ .set_steps, .bvh_visits }, &.{});
}

test "Complexity: a comb's tips and floors, in turn on two lines, are decided near linearly in them" {
    // Each piece's line was measured over every piece of its line, and searched for among the other
    // line's too: 6,400 teeth took 1.6 s to draw and 5.6 s to extrude, for 0.05 and 0.17 (find uv)
    talloc.begin();
    defer talloc.end();
    try expectGrowth(combExtruded, COMB_TEETH, 4 * COMB_TEETH, &.{ .set_steps, .bvh_visits }, &.{});
}

test "Complexity: a star's sides, each beside others pointing its way on both sides of the star, are decided near linearly in them" {
    // Searched for by their whole boxes, and with the two sides of the star in one node of the tree
    // from its root to its leaves: a prism of 51,200 sides took 5.4 s, now 2.4
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starSets, STAR_SIDES, 4 * STAR_SIDES, &.{ .set_steps, .bvh_visits }, &.{});
}

test "Complexity: a comb's overlap rules ask its top's marks on a tip's plane beside that tip alone (find nf)" {
    // At every tip each of the other tips' ends was asked of the top's every edge, and each two of
    // them of each other: 800 teeth took 38 s
    talloc.begin();
    defer talloc.end();
    try expectGrowth(combRules, COMB_TEETH / 4, COMB_TEETH, &.{}, &.{.face_marks});
}

test "Complexity: a comb's and a star's overlap rules find and put in order the marks beside two faces alone" {
    // A comb's end crosses the plane of each gap's floor at every floor's corners, and a star's that of a
    // tip at a tenth of its teeth: 800 teeth put 1e7 marks in order, 3.1 s, of which 0.025 is left
    talloc.begin();
    defer talloc.end();
    try expectGrowth(combRules, COMB_TEETH / 4, COMB_TEETH, &.{ .marks_sorted, .boundary_edges, .face_marks }, &.{});
    try expectGrowth(starRules, GEAR_TEETH, 4 * GEAR_TEETH, &.{ .marks_sorted, .boundary_edges, .face_marks }, &.{});
}

test "Complexity: a gear's overlap rules ask its ends of each side's plane by the edges near it" {
    // Each side's pair with an end went over the end's every edge, several times: 1,600 teeth took
    // 5.3 s, of which 0.1 is left
    talloc.begin();
    defer talloc.end();
    try expectGrowth(gearRules, GEAR_TEETH, 4 * GEAR_TEETH, &.{ .boundary_edges, .pair_rules, .walk_steps }, &.{});
}

test "Complexity: a comb sharpened along its uneven tips takes no two of the points its top and its slant share across a gap between teeth (find vc)" {
    talloc.begin();
    defer talloc.end();
    try expectNone(combSharpened, COMB_TEETH, .face_marks, &.{.shared_pairs});
}

test "Complexity: a segment between two of a saw's corners two faces share is measured from the corners near it, the first beside it (the review of find vc)" {
    // From every corner in turn, 1,600 of them took 15.7 s in all
    talloc.begin();
    defer talloc.end();
    try expectGrowth(sawSloped, SAW_CORNERS, 4 * SAW_CORNERS, &.{}, &.{.shared_near});
}

test "Complexity: a region's inner points are measured from the edges beside them (find uy)" {
    // Each from every edge took a comb's end cut off longer than all the rest of the cut
    talloc.begin();
    defer talloc.end();
    try expectGrowth(combInside, COMB_TEETH, 4 * COMB_TEETH, &.{.region_edges}, &.{});
}

test "Complexity: a bar across a comb's teeth looks up each side's vertices alone, and each touch's faces (find uy)" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(combBarred, COMB_TEETH / 2, 2 * COMB_TEETH, &.{ .pave_shared, .touch_steps }, &.{});
}

test "Complexity: wedges about one line take a step for each two of their faces, not one for each edge there too" {
    // Each two of the fans' faces went through every edge at the line's ends, and each face's side was
    // read by every wedge there: 256 wedges a fan took 44 s (the conditions' audit, 2027-01-01)
    talloc.begin();
    defer talloc.end();
    try expectGrowth(fansJoined, FAN_WEDGES, 4 * FAN_WEDGES, &.{.merge_about}, &.{.paved_edges});
}

test "Complexity: a polygon's hull goes from corner to corner, and discs are asked of those they reach (find uw)" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(sketchHull(false), POLYGON_POINTS, 4 * POLYGON_POINTS, &.{.sketch_hull}, &.{});
    try expectGrowth(sketchHull(true), DISC_ROW, 4 * DISC_ROW, &.{.sketch_hull}, &.{});
}

test "Complexity: a star's near features measure no pair of its slanted edges, whose boxes alone meet" {
    talloc.begin();
    defer talloc.end();
    try expectNone(starExtruded, POLYGON_POINTS, .bvh_visits, &.{.near_pairs});
}

test "Complexity: a side of many points on one line within the zone asks what lies near each piece once" {
    // Each of the runs that may be one line asked the whole boundary for itself: 500 points took
    // 15 s for 0.6
    talloc.begin();
    defer talloc.end();
    try expectGrowth(roughSide, SIDE_POINTS, 4 * SIDE_POINTS, &.{.bvh_visits}, &.{});
}

test "Complexity: a star polygon's triangulation grows near linearly in its points" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starTriangulated, POLYGON_POINTS, 4 * POLYGON_POINTS, &.{.mesh_steps}, &.{});
}

test "Complexity: a tree's queries grow as n log n" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(treeQueries, TREE_BOXES, 4 * TREE_BOXES, &.{.bvh_visits}, &.{});
}

test "Complexity: a star grown and shrunk by more than its teeth are wide cuts each side to the part needed" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starOffset(.round), POLYGON_POINTS / 4, POLYGON_POINTS, &.{ .offset_cuts, .offset_clear, .bvh_visits, .overlay_curves, .weld_near }, &.{});
}

test "Complexity: a star shrunk by most of its size cuts its regions again where a few are crowded" {
    // A hundred of 2,400 regions had a chord a zone or two from another's; put in whole they
    // crowded their neighbours, and those theirs, until all were whole: 24 s and 4 GB (find un)
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starShrunk(DEEP_OFFSET), POLYGON_POINTS, 3 * POLYGON_POINTS, &.{ .offset_cuts, .overlay_curves }, &.{});
}

test "Complexity: a star shrunk past its middle is seen covered, and no region of it is made" {
    talloc.begin();
    defer talloc.end();
    try expectNone(starShrunk(PAST_MIDDLE), 3 * POLYGON_POINTS, .offset_cuts, &.{ .overlay_curves, .offset_clear });
}

test "Complexity: a star keeps its cuts where another outline of its sheet can have none" {
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starBesideRound, POLYGON_POINTS / 4, POLYGON_POINTS, &.{ .offset_clear, .overlay_curves }, &.{});
}

test "Complexity: a line's pieces are merged round from a corner no run passes" {
    // Quadratic in a flat side's points, each run to one of them asked: by their cube and more
    // from every start a run through the first point leaves
    talloc.begin();
    defer talloc.end();
    try expectGrowth(flatOvalMade, POLYGON_POINTS / 2, 2 * POLYGON_POINTS, &.{}, &.{.runs_holds});
}

test "Complexity: a noisy side's points are merged by the runs that can give the fewest pieces" {
    // Every run between two of them asked was their square, each measuring all it passes
    talloc.begin();
    defer talloc.end();
    try expectGrowth(noisySideMade, POLYGON_POINTS / 2, 2 * POLYGON_POINTS, &.{.runs_holds}, &.{});
}

test "Complexity: a boolean measures a star's sides for lying on each other only where they share a corner" {
    // Each side's box holds hundreds of the other teeth's sides facing away from it, and every
    // such pair was kept, sorted and measured: a third of the cut at 25,600 sides
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starCut, STAR_SIDES / 8, STAR_SIDES / 2, &.{.lying_pairs}, &.{});
}

test "Complexity: a star set into a plate of another material asks only the runs of its outline whose edges may lie on one line" {
    // Every run of the outline was measured whole on every line of its edges: the corners' fourth
    // power, 22 s at 200 of them
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starInlaid, INLAY_CORNERS, 4 * INLAY_CORNERS, &.{ .runs_holds, .run_steps }, &.{});
}

test "Complexity: a star set into a pocket of its own shape orders only the edges that may meet, and reads each face's boundary once" {
    // Its slanted sides' boxes overlap by the square of its corners, and each pair was ordered, apart
    // or not; and the star's top and bottom were read whole at every wall: 15.7 s at 8000 corners
    talloc.begin();
    defer talloc.end();
    try expectGrowth(starInlaid, SLANTED_CORNERS, 4 * SLANTED_CORNERS, &.{ .pave_crossings, .pave_rings }, &.{});
}
