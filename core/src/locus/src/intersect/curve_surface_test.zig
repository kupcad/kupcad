//! A curve against a plane: a line crossing, ending on, lying in and missing it; a circle
//! standing across it (two crossings, a touch at its highest and at its lowest point, a
//! miss, part of its turn), one lying in it
//! and one level above it; an ellipse; and the zone at the ends. Where a circle's height
//! turns inside a range (`farthestTurn`).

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

test "farthestTurn: a circle's height turns inside a range or not; a line's never does" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // In the xz-plane about (0, 0, 5): its height over z = 4 is 1 + 2 sin t, turning at
    // π/2 (3) and 3π/2 (−1)
    const standing: Curve = .{ .circle = .{ .c = .{ 0, 0, 5 }, .x = vec.X3, .y = vec.Z3, .r = 2 } };
    const plane = Plane.level(4);
    try testing.expectApproxEqAbs(@as(f64, 3), try curve_surface.farthestTurn(standing, 0, PI, plane, &diag), CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 1), try curve_surface.farthestTurn(standing, PI, 2 * PI, plane, &diag), CLOSE);
    try testing.expectApproxEqAbs(@as(f64, 3), try curve_surface.farthestTurn(standing, PI, 3 * PI, plane, &diag), CLOSE);
    // No turn strictly inside: from a point to a root with none between, the curve stays
    // as near the plane as that point (a turn at an end is the end's own height)
    try testing.expectEqual(@as(f64, 0), try curve_surface.farthestTurn(standing, 0, PI / 3.0, plane, &diag));
    try testing.expectEqual(@as(f64, 0), try curve_surface.farthestTurn(standing, PI / 2.0, PI, plane, &diag));
    const slope: Curve = .{ .line = .{ .o = .{ 0, 0, 0 }, .d = vec.normalized(.{ 1, 0, 1 }).? } };
    try testing.expectEqual(@as(f64, 0), try curve_surface.farthestTurn(slope, -4, 4, plane, &diag));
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
    try testing.expectEqual(curve_surface.Crown.cross, try curve_surface.crownBeside(-0.5e-5, tol.zone, 7, true, &diag));
    try testing.expectEqual(curve_surface.Crown.miss, try curve_surface.crownBeside(0.5e-5, tol.zone, 7, true, &diag));
    try testing.expectEqual(curve_surface.Crown.touch, try curve_surface.crownBeside(-0.5e-5, tol.zone, 7, false, &diag));
}
