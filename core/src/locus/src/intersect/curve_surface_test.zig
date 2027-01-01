//! A curve against a plane: a line crossing, ending on, lying in and missing it; a circle
//! standing across it (two crossings, a touch at its highest and at its lowest point, a
//! miss, part of its turn), one lying in it
//! and one level above it; an ellipse; and the zone at the ends. Where a circle's height
//! turns inside a range (`turns`), and its one crossing between two turns
//! (`crossingBetween`).

const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const tolerance = @import("../tolerance.zig");
const curves = @import("../geometry/curves.zig");
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const curve_surface = @import("curve_surface.zig");
const Plane = curve_surface.Plane;
const Curve = curves.Curve;

const tol = tolerance.Tolerance.fromZone(1e-5);
const PI = std.math.pi;
const CLOSE = 1e-12;
/// How far past its crown an arc starts, and how near its roots by the crown come: a root
/// `√(2·gap/r)` from the crown is the gap's rounding over that angle off.
const PAST_CROWN = 5e-4;
const PAST_CLOSE = 1e-9;

fn crossings(curve: Curve, t0: f64, t1: f64, height: f64) !curve_surface.Crossings {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    return curve_surface.curvePlane(curve, t0, t1, Plane.level(height), tol.zone, endsOn(curve, t0, t1, height), &diag);
}

/// The ends of `curve` over `[t0, t1]` on the plane at `height` as vertices on the curve's
/// ends would be: within the zone of it.
fn endsOn(curve: Curve, t0: f64, t1: f64, height: f64) [2]bool {
    return .{ @abs(curve.eval(t0)[2] - height) <= tol.zone, @abs(curve.eval(t1)[2] - height) <= tol.zone };
}

fn expectParams(want: []const f64, got: curve_surface.Crossings) !void {
    try testing.expect(!got.lies_in);
    try testing.expectEqual(want.len, got.params().len);
    for (want, got.params()) |w, g| try testing.expectApproxEqAbs(w, g, CLOSE);
}

test "curvePlane: a line crosses, ends on, lies in or misses a plane" {
    const up: Curve = .{ .line = .{ .o = .{ 1, 2, 0 }, .d = vec.Z3 } };
    try expectParams(&.{5}, try crossings(up, 0, 10, 5));
    try expectParams(&.{0}, try crossings(up, 0, 10, 0));
    try expectParams(&.{10}, try crossings(up, 0, 10, 10));
    try expectParams(&.{}, try crossings(up, 0, 10, 11));
    // An end a fraction of the zone off the plane is on it
    try expectParams(&.{10}, try crossings(up, 0, 10, 10 + 0.5e-5));
    const level: Curve = .{ .line = .{ .o = .{ 0, 0, 3 }, .d = vec.X3 } };
    try testing.expect((try crossings(level, -4, 4, 3)).lies_in);
    try expectParams(&.{}, try crossings(level, -4, 4, 3.5));
    // A slope crossing in the middle of its range
    const slope: Curve = .{ .line = .{ .o = .{ 0, 0, 0 }, .d = vec.normalized(.{ 1, 0, 1 }).? } };
    try expectParams(&.{@sqrt(2.0)}, try crossings(slope, 0, 4, 1));
}

test "curvePlane: a circle standing across a plane crosses it twice, touches it or misses it" {
    // In the xz-plane about (0, 0, 5): its height is 5 + 2 sin t
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    try expectParams(&.{ 0, PI }, try crossings(standing, 0, 2 * PI, 5));
    try expectParams(&.{ PI + PI / 6.0, 2 * PI - PI / 6.0 }, try crossings(standing, 0, 2 * PI, 4));
    try expectParams(&.{PI / 2.0}, try crossings(standing, 0, 2 * PI, 7));
    try expectParams(&.{}, try crossings(standing, 0, 2 * PI, 7.5));
    // Touching from above, at its lowest point, where the height's cosine is −1, not +1:
    // the touch is half a turn from the turn of its highest point (once taken there: the
    // overlap rules' first fuzz find, 2026-11-12, a cap's arc touching a side's plane
    // gave a point across the circle), and a touch a fraction of the zone beyond is one
    try expectParams(&.{3 * PI / 2.0}, try crossings(standing, 0, 2 * PI, 3));
    try expectParams(&.{3 * PI / 2.0}, try crossings(standing, 0, 2 * PI, 3 - 0.5e-5));
    // Part of its turn: one root inside, the other outside the range
    try expectParams(&.{PI / 6.0}, try crossings(standing, 0, PI / 2.0, 6));
    // A range starting past a turn: the roots taken into it
    try expectParams(&.{ 2 * PI + PI / 6.0, 3 * PI - PI / 6.0 }, try crossings(standing, 2 * PI, 4 * PI, 6));
}

test "curvePlane: a level circle lies in its plane and misses the others; an ellipse crosses twice" {
    const level: Curve = .{ .circle = curves.Circle.inPlane(.{ 1, 1, 2 }, vec.Z3, 3) };
    try testing.expect((try crossings(level, 0, 2 * PI, 2)).lies_in);
    try testing.expect((try crossings(level, 1, 2, 2 + 0.5e-5)).lies_in);
    try expectParams(&.{}, try crossings(level, 0, 2 * PI, 2.1));
    // Semi-axes 4 along x and 1 along z about the origin: height sin t
    const ellipse: Curve = .{ .ellipse = .{ .c = .{ 0, 0, 0 }, .x = vec.X3, .y = vec.Z3, .a = 4, .b = 1 } };
    try expectParams(&.{ PI / 6.0, PI - PI / 6.0 }, try crossings(ellipse, 0, 2 * PI, 0.5));
}

fn turnsOf(curve: Curve, t0: f64, t1: f64, plane: Plane) !curve_surface.Turns {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    return curve_surface.turns(curve, t0, t1, plane, &diag);
}

fn expectTurns(want: []const curve_surface.Turn, got: curve_surface.Turns) !void {
    try testing.expectEqual(want.len, got.slice().len);
    for (want, got.slice()) |w, g| {
        try testing.expectApproxEqAbs(w.t, g.t, CLOSE);
        try testing.expectApproxEqAbs(w.height, g.height, CLOSE);
        try testing.expectEqual(w.highest, g.highest);
    }
}

test "turns: where a circle's height turns strictly inside a range, in order; a line's never does" {
    // In the xz-plane about (0, 0, 5): its height over z = 4 is 1 + 2 sin t, turning at
    // π/2 (3) and 3π/2 (−1)
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const plane = Plane.level(4);
    const top: curve_surface.Turn = .{ .t = PI / 2.0, .height = 3, .highest = true };
    const low: curve_surface.Turn = .{ .t = 3 * PI / 2.0, .height = -1, .highest = false };
    const again: curve_surface.Turn = .{ .t = 5 * PI / 2.0, .height = 3, .highest = true };
    try expectTurns(&.{top}, try turnsOf(standing, 0, PI, plane));
    try expectTurns(&.{low}, try turnsOf(standing, PI, 2 * PI, plane));
    try expectTurns(&.{ low, again }, try turnsOf(standing, PI, 3 * PI, plane));
    try expectTurns(&.{ top, low }, try turnsOf(standing, 0, 2 * PI, plane));
    // None strictly inside, a turn at an end the end's own
    try expectTurns(&.{}, try turnsOf(standing, 0, PI / 3.0, plane));
    try expectTurns(&.{}, try turnsOf(standing, PI / 2.0, PI, plane));
    const slope: Curve = .{ .line = .{ .o = .{ 0, 0, 0 }, .d = vec.normalized(.{ 1, 0, 1 }).? } };
    try expectTurns(&.{}, try turnsOf(slope, -4, 4, plane));
}

test "crossingBetween: a curve's one crossing going up, its one going down, beside a turn to its digits" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const at = Plane.level(6);
    try testing.expectApproxEqAbs(@as(f64, PI / 6.0), (try curve_surface.crossingBetween(standing, 0, PI, at, true, &diag)).?, CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 5 * PI / 6.0), (try curve_surface.crossingBetween(standing, 0, PI, at, false, &diag)).?, CLOSE);
    // The other lies past the range, or the plane past the circle
    try testing.expectEqual(null, try curve_surface.crossingBetween(standing, 0, PI / 2.0, at, false, &diag));
    try testing.expectEqual(null, try curve_surface.crossingBetween(standing, 0, PI, Plane.level(7.5), true, &diag));
    // 1e-10 under the top and over the lowest point, 1e-5 of a turn from each: half a chord
    // of √(2 r d) at depth d over the radius
    const near = Plane.level(5);
    const small: Curve = .{ .circle = .{ .c = .{ 0, 0, 0 }, .x = vec.X3, .y = vec.Z3, .r = 1 } };
    for ([_]f64{ 1, -1 }) |way| {
        const plane: Plane = .{ .n = near.n, .d = way * (1 - 1e-10) };
        const turn = way * PI / 2.0;
        const past = (try curve_surface.crossingBetween(small, turn, turn + 1, plane, way < 0, &diag)).? - turn;
        try testing.expectApproxEqRel(std.math.acos(@as(f64, 1) - 1e-10), past, 1e-6);
    }
    const slope: Curve = .{ .line = .{ .o = .{ 0, 0, 0 }, .d = vec.normalized(.{ 1, 0, 1 }).? } };
    try testing.expectApproxEqAbs(@sqrt(2.0), (try curve_surface.crossingBetween(slope, 0, 4, Plane.level(1), true, &diag)).?, CLOSE);
    try testing.expectEqual(null, try curve_surface.crossingBetween(slope, 0, 4, Plane.level(1), false, &diag));
}

test "curvePlane: a range whose farthest point is the reach from the plane to rounding is refused, within it lies in it, past it crosses (D27)" {
    // In the xz-plane about (0, 0, 5), a short range from its point level with the centre:
    // its farthest from a plane at 5 + `at` is its start, `at` under it. By the plain
    // comparison a range the reach off to rounding lay in the plane one way and crossed it
    // the other (`liesIn`, the verdict the overlap rules' curved edges share)
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const short = std.math.asin(tol.zone) / 2.0;
    try testing.expect((try crossings(standing, 0, short, 5 + 0.9 * tol.zone)).lies_in);
    try testing.expect(!(try crossings(standing, 0, short, 5 + 1.1 * tol.zone)).lies_in);
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    try testing.expectError(error.Degenerate, curve_surface.curvePlane(standing, 0, short, Plane.level(5 + tol.zone), tol.zone, endsOn(standing, 0, short, 5 + tol.zone), &diag));
    try testing.expectEqual(@import("../diagnostics.zig").Code.at_tolerance, diag.first().?.code);
    // The overlap rules' verdict is the same one
    try testing.expect(try curve_surface.liesIn(standing, 0, short, Plane.level(5 + tol.zone), tol.zone, &diag) == .at_tolerance);
}

test "curvePlane: an end is on the plane as the caller puts it (its vertex), never by the curve's own end; a root just past an end off the plane is no crossing" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // A line whose end is a fraction of the zone under the plane: on it when its vertex
    // is, else no crossing (its heights lie on one side)
    const up: Curve = .{ .line = .{ .o = .{ 1, 2, 0 }, .d = vec.Z3 } };
    const near_top = Plane.level(10 + 0.5e-5);
    try expectParams(&.{}, try curve_surface.curvePlane(up, 0, 10, near_top, tol.zone, .{ false, false }, &diag));
    try expectParams(&.{10}, try curve_surface.curvePlane(up, 0, 10, near_top, tol.zone, .{ false, true }, &diag));
    // A circle in the xz-plane about (0, 0, 5), its height 5 + 2 sin t, from its point level
    // with the centre: a plane a fraction of the zone under it is crossed just before the
    // range starts, the start's crossing when its vertex is on the plane, none when not
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const under = Plane.level(5 - 0.5e-5);
    try expectParams(&.{0}, try curve_surface.curvePlane(standing, 0, PI / 2.0, under, tol.zone, .{ true, false }, &diag));
    try expectParams(&.{}, try curve_surface.curvePlane(standing, 0, PI / 2.0, under, tol.zone, .{ false, false }, &diag));
    // Inside the range, a root is the curve's whatever its ends
    const over = Plane.level(5 + 0.5e-5);
    try expectParams(&.{std.math.asin(@as(f64, 0.25e-5))}, try curve_surface.curvePlane(standing, 0, PI / 2.0, over, tol.zone, .{ false, false }, &diag));
}

test "curvePlane: a touch at an end whose vertex is off the plane is read by the vertex, the crown crossed or missed by its sign (crownBeside)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // In the xz-plane about (0, 0, 5), its height 5 + 2 sin t, from its top at π/2: a plane
    // a fraction of the zone under the top touches it at the range's start
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const under = Plane.level(7 - 0.5e-5);
    try expectParams(&.{PI / 2.0}, try curve_surface.curvePlane(standing, PI / 2.0, PI, under, tol.zone, .{ true, false }, &diag));
    // The start's vertex off the plane: the circle crosses where it does
    try expectParams(&.{PI - std.math.asin(@as(f64, 1 - 0.25e-5))}, try curve_surface.curvePlane(standing, PI / 2.0, PI, under, tol.zone, .{ false, false }, &diag));
    // Over the top, missed
    try expectParams(&.{}, try curve_surface.curvePlane(standing, PI / 2.0, PI, Plane.level(7 + 0.5e-5), tol.zone, .{ false, false }, &diag));
    // Away from an end the touch stands
    try expectParams(&.{PI / 2.0}, try curve_surface.curvePlane(standing, 0, PI, under, tol.zone, .{ false, false }, &diag));
    try testing.expectEqual(curve_surface.Crown.cross, try curve_surface.crownBeside(-0.5e-5, tol.zone, 7, .off, &diag));
    try testing.expectEqual(curve_surface.Crown.miss, try curve_surface.crownBeside(0.5e-5, tol.zone, 7, .off, &diag));
    try testing.expectEqual(curve_surface.Crown.touch, try curve_surface.crownBeside(-0.5e-5, tol.zone, 7, .inside, &diag));
}

test "curvePlane: a touch at an end whose vertex is on the plane is the vertex's, the crown not asked again at the circle's scale (crownBeside, find le)" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // The circle about (0, 0, 5) of radius 2 from its top at π/2, a plane the zone under the
    // top: the crown at the reach to rounding at the circle's scale
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const at_reach = Plane.level(7 - tol.zone);
    // Away from an end, the crown asked: refused
    try testing.expectError(error.Degenerate, curve_surface.curvePlane(standing, 0, PI, at_reach, tol.zone, .{ false, false }, &diag));
    diag.clear();
    // The start's vertex on the plane: the start alone, the vertex's touch
    try expectParams(&.{PI / 2.0}, try curve_surface.curvePlane(standing, PI / 2.0, PI, at_reach, tol.zone, .{ true, false }, &diag));
    // Off it: crossed where it does, read by the gap's sign
    const crossed = try curve_surface.curvePlane(standing, PI / 2.0, PI, at_reach, tol.zone, .{ false, false }, &diag);
    try testing.expectEqual(@as(u8, 1), crossed.count);
    try testing.expect(crossed.t[0] > PI / 2.0);
    try testing.expectEqual(curve_surface.Crown.touch, try curve_surface.crownBeside(-tol.zone, tol.zone, 7, .on, &diag));
    try testing.expectEqual(curve_surface.Crown.cross, try curve_surface.crownBeside(-tol.zone, tol.zone, 7, .off, &diag));
    try testing.expectEqual(curve_surface.Crown.miss, try curve_surface.crownBeside(tol.zone, tol.zone, 7, .off, &diag));
    // The curve's end off its vertex, the vertex on the plane and the crown past the reach of
    // it: the end, and the arc's own crossing 7.5e-3 on, which the cylinder it sweeps has too
    const past = Plane.level(7 - 1.4e-5);
    try expectParams(&.{ PI / 2.0, PI - std.math.asin(@as(f64, 1 - 0.7e-5)) }, try curve_surface.curvePlane(standing, PI / 2.0, PI, past, tol.zone, .{ true, false }, &diag));
    try testing.expectEqual(curve_surface.Crown.cross, try curve_surface.crownBeside(-1.4e-5, tol.zone, 7, .on, &diag));
    // An arc 1.5 zones long about its top, within the zone's step of both ends, which
    // disagree: the end on the plane alone, whichever it is
    const half = 0.75 * tol.zone / 2.0;
    try expectParams(&.{PI / 2.0 - half}, try curve_surface.curvePlane(standing, PI / 2.0 - half, PI / 2.0 + half, Plane.level(7 - 1.4e-5), tol.zone, .{ true, false }, &diag));
    try expectParams(&.{PI / 2.0 + half}, try curve_surface.curvePlane(standing, PI / 2.0 - half, PI / 2.0 + half, Plane.level(7 - 1.4e-5), tol.zone, .{ false, true }, &diag));
}

test "curvePlane: a crown past the range is no point of it: the range has its own roots, whichever way it runs (le's review)" {
    // The circle about (0, 0, 5) of radius 2 from `PAST_CROWN` past its top round to the
    // plane's far root, the start off the plane, the end on it: the crown, moved by a whole
    // turn past the end, was the end's touch at the reach to rounding and a touch 9e-6 under
    // the top, and the root by the start was lost
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    for ([_]f64{ 0.9 * tol.zone, tol.zone, 1.1 * tol.zone }) |under| {
        const plane = Plane.level(7 - under);
        const spread = std.math.acos(1 - under / 2.0);
        const top = PI / 2.0;
        const ahead = try curve_surface.curvePlane(standing, top + PAST_CROWN, top + 2 * PI - spread, plane, tol.zone, .{ false, true }, &diag);
        try testing.expectEqual(@as(usize, 2), ahead.params().len);
        try testing.expectApproxEqAbs(top + spread, ahead.t[0], PAST_CLOSE);
        try testing.expectApproxEqAbs(top + 2 * PI - spread, ahead.t[1], PAST_CLOSE);
        // Mirrored: the same arc run from its far root
        const back = try curve_surface.curvePlane(standing, top + spread, top + 2 * PI - PAST_CROWN, plane, tol.zone, .{ true, false }, &diag);
        try testing.expectEqual(@as(usize, 2), back.params().len);
        try testing.expectApproxEqAbs(top + spread, back.t[0], PAST_CLOSE);
        try testing.expectApproxEqAbs(top + 2 * PI - spread, back.t[1], PAST_CLOSE);
    }
}

test "curvePlane: a whole circle's seam reads the crown alike a step and a half before it and after it (le's review)" {
    // The seam's window is the step either side; it reached two steps before the seam
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const step = tol.zone / 2.0;
    for ([_]f64{ -1.5, 1.5 }) |steps| for ([_]bool{ false, true }) |on| {
        errdefer std.debug.print("seam {d} steps past the crown, on the plane {}\n", .{ steps, on });
        const t0 = PI / 2.0 + steps * step;
        // The crown within the reach: its touch, whatever the seam
        const touched = try curve_surface.curvePlane(standing, t0, t0 + 2 * PI, Plane.level(7 - 0.5 * tol.zone), tol.zone, .{ on, on }, &diag);
        try testing.expectEqual(@as(usize, if (on) 2 else 1), touched.params().len);
        // At the reach to rounding: refused
        try testing.expectError(error.Degenerate, curve_surface.curvePlane(standing, t0, t0 + 2 * PI, Plane.level(7 - tol.zone), tol.zone, .{ on, on }, &diag));
        diag.clear();
    };
}

test "curvePlane: an arc of a radius far under the reach meets a plane at its end whose vertex is on it alone, whatever part of half a turn it is" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // A tenth of the zone in radius, every place of it within the zone of every other: the plane just
    // under the zone over the arc's start, and past it over its lowest point
    const tiny: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.neg(vec.Z3), .r = 0.1 * tol.zone } };
    const over = Plane.level(5 + 0.95 * tol.zone);
    for ([_]f64{ 0.7, 1, PI / 2.0, 3 }) |turn| {
        try expectParams(&.{0}, try curve_surface.curvePlane(tiny, 0, turn, over, tol.zone, .{ true, false }, &diag));
        try expectParams(&.{PI}, try curve_surface.curvePlane(tiny, PI - turn, PI, over, tol.zone, .{ false, true }, &diag));
        try expectParams(&.{}, try curve_surface.curvePlane(tiny, 0, turn, over, tol.zone, .{ false, false }, &diag));
    }
}
