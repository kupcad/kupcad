//! What each owner of a distance, a height, a centroid or a hit is good to, by one table: the
//! owner, what it may be off in ulps of its points' size, and the shapes it is drawn at, from a
//! hundredth to a million long and down to a billionth as wide or as lean, points and segments
//! turned and mirrored at random, a face turned in its plane, a ray at a cone or a ring in the
//! solid's own frame; judged from the stored numbers in `f128` (test_exact.zig) and never by the
//! kernel. All but a point's distance from a segment were once wrong by many zones on long thin
//! shapes, by a formula that cancels there (the rounding audit of 2026-12-27, finds D1, od, rc
//! and re): a new owner of such a number belongs here. `-Doracle-draws=N` draws N of each cell,
//! a tenth of them for an owner that builds a solid (the nightly 20,000).

const std = @import("std");
const testing = std.testing;
const vec = @import("math/vec.zig");
const Affine = @import("math/mat.zig").Affine;
const Tolerance = @import("tolerance.zig").Tolerance;
const Diagnostics = @import("diagnostics.zig").Diagnostics;
const canonical = @import("geometry/canonical.zig");
const incidence = @import("geometry/incidence.zig");
const primitives = @import("construct/primitives.zig");
const faces = @import("query/faces.zig");
const raycast = @import("query/raycast.zig");
const FaceIndex = @import("query/index.zig").FaceIndex;
const exact = @import("test_exact.zig");
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// How many draws each cell of the table gets (`-Doracle-draws`).
const DRAWS: u32 = @import("test_paths").oracle_draws;
/// The share of them an owner that builds a solid gets.
const BUILT_SHARE = 10;
const LONG = [_]f64{ 1e-2, 1, 1e2, 1e4, 1e6 };
const THIN = [_]f64{ 1, 1e-2, 1e-4, 1e-6, 1e-9 };
/// The narrowest a solid or a face is made, in zones.
const NARROWEST = 10;
/// The farthest a cone's apex lies: past the scale guard it is refused.
const FARTHEST = 9e6;

const OWNERS = [_]Owner{
    .{ .name = "a point's height over a triangle's plane (incidence.CornersPlane)", .ulps = 2 * incidence.HEIGHT_ULPS, .off = heightOff },
    .{ .name = "a point's distance from a segment (incidence.segmentDistance)", .ulps = 4, .off = pointSegmentOff },
    .{ .name = "two segments' distance (incidence.segmentsNearest)", .ulps = 4, .off = segmentsOff },
    .{ .name = "a planar face's centroid (faces.byDirection)", .ulps = 8, .off = centroidOff, .builds = true },
    .{ .name = "a ray's hit on a cone (raycast.cast)", .ulps = 4, .off = coneOff, .builds = true },
    .{ .name = "a ray's hit on a ring (raycast.cast)", .ulps = 4, .off = ringOff, .builds = true },
};

const Owner = struct {
    name: []const u8,
    ulps: f64,
    /// How far off a drawn shape `long`, and `thin` of that wide or lean, is, and the size of
    /// its points; null where there is no such shape.
    off: *const fn (random: std.Random, long: f64, thin: f64) anyerror!?Off,
    builds: bool = false,
};
const Off = struct { by: f64, size: f64 };

test "rounding oracle: each owner of a distance, a height, a centroid or a hit is good to a few ulps of its points' size, however long and thin" {
    for (OWNERS) |owner| for (LONG, 0..) |long, i| for (THIN, 0..) |thin, j| {
        var prng = std.Random.DefaultPrng.init(i * THIN.len + j);
        for (0..if (owner.builds) @max(1, DRAWS / BUILT_SHARE) else DRAWS) |draw| {
            errdefer std.debug.print("{s}: {d} long, {d} thin, draw {d}\n", .{ owner.name, long, thin, draw });
            const off = try owner.off(prng.random(), long, thin) orelse break;
            if (off.by <= owner.ulps * std.math.floatEps(f64) * off.size) continue;
            std.debug.print("{e} off, {d:.1} ulps of the size {e}\n", .{ off.by, off.by / std.math.floatEps(f64) / off.size, off.size });
            return error.TestUnexpectedResult;
        }
    };
}

/// A turn about any axis, mirrored half the time.
fn frame(random: std.Random) Affine {
    const turn = Affine.rotate(vec.normalized(.{ random.floatNorm(f64), random.floatNorm(f64), random.floatNorm(f64) }).?, 2 * std.math.pi * random.float(f64));
    return if (random.boolean()) turn.compose(&Affine.mirror(vec.X3)) else turn;
}

/// Up to four zones either way.
fn zones(random: std.Random) f64 {
    return 4 * tol.zone * (2 * random.float(f64) - 1);
}

fn heightOff(random: std.Random, long: f64, thin: f64) !?Off {
    const m = frame(random);
    const wide = long * thin;
    var p = [4]Vec3{ vec.ZERO3, .{ long, 0, 0 }, .{ long * random.float(f64), wide, 0 }, .{ long * random.float(f64), wide * random.float(f64), zones(random) } };
    for (&p) |*q| q.* = m.point(q.*);
    // Corners on one line to rounding have no plane
    const plane = incidence.CornersPlane.through(p[0..3].*) orelse return .{ .by = 0, .size = 1 };
    return .{ .by = @floatCast(@abs(plane.height(p[3]) - exact.height(p[0..3].*, p[3]))), .size = canonical.magnitude(&p) };
}

fn pointSegmentOff(random: std.Random, long: f64, thin: f64) !?Off {
    const m = frame(random);
    const x = random.float(f64);
    var p = [3]Vec3{ .{ -x * long, 0, 0 }, .{ (1 - x) * long, 0, 0 }, .{ long * (random.float(f64) - 0.5), long * thin * random.float(f64), zones(random) } };
    for (&p) |*q| q.* = m.point(q.*);
    return .{ .by = @floatCast(@abs(incidence.segmentDistance(p[0], p[1], p[2]) - exact.pointSegment(p[2], p[0], p[1]))), .size = canonical.magnitude(&p) };
}

fn segmentsOff(random: std.Random, long: f64, thin: f64) !?Off {
    const m = frame(random);
    const x = random.float(f64);
    const y = random.float(f64);
    const other = long * random.float(f64);
    const gap = zones(random);
    var p = [4]Vec3{ .{ -x * long, 0, 0 }, .{ (1 - x) * long, 0, 0 }, .{ -y * other, -y * other * thin, gap }, .{ (1 - y) * other, (1 - y) * other * thin, gap } };
    for (&p) |*q| q.* = m.point(q.*);
    return .{ .by = @floatCast(@abs(incidence.segmentsNearest(p[0], p[1], p[2], p[3]).distance - exact.segments(p))), .size = canonical.magnitude(&p) };
}

/// A sheet's face, a quadrilateral turned in its plane.
fn centroidOff(random: std.Random, long: f64, thin: f64) !?Off {
    const wide = long * thin;
    if (wide < NARROWEST * tol.zone) return null;
    const turn = 2 * std.math.pi * random.float(f64);
    const x = random.float(f64);
    const m = Affine.rotate(vec.Z3, turn);
    var corners: [4]vec.Vec2 = undefined;
    var stored: [4]Vec3 = undefined;
    for ([4]Vec3{ .{ -x * long, 0, 0 }, .{ (1 - x) * long, 0, 0 }, .{ (1 - x) * long, wide, 0 }, .{ -x * long, wide * (0.3 + 0.7 * random.float(f64)), 0 } }, &corners, &stored) |q, *c, *s| {
        s.* = m.point(q);
        c.* = .{ s[0], s[1] };
    }
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var sheet = try primitives.polygon(testing.allocator, tol, &corners, &diag);
    defer sheet.deinit();
    const found = try faces.byDirection(testing.allocator, &sheet, vec.Z3, &diag);
    defer testing.allocator.free(found);
    try testing.expectEqual(1, found.len);
    return .{ .by = vec.distance(found[0].centroid, exact.centroid(stored)), .size = canonical.magnitude(&stored) };
}

/// A cone `long` wide and high, drafted by `thin` of it.
fn coneOff(random: std.Random, long: f64, thin: f64) !?Off {
    const top = long * (1 - 0.9 * thin);
    if (long / (0.9 * thin) > FARTHEST) return null;
    return wallOff(random, .{ .cone = .{ long, top, long } }, long / 4);
}

/// A ring `long` in radius, its tube `thin` of that.
fn ringOff(random: std.Random, long: f64, thin: f64) !?Off {
    const tube = 0.4 * long * thin;
    if (tube < NARROWEST * tol.zone) return null;
    return wallOff(random, .{ .ring = .{ long, tube } }, tube);
}

/// How far from the wall a ray from under it to over it, `depth` about each, meets it, clear
/// of the wall's seams: a hit within the zone of one is the seam's point, and off by that. A
/// cone's ends at another height: square to the axis the ray is read alike from the cone's apex,
/// however far off, and the find's error there, 1,056 ulps, does not show (the review of rc).
fn wallOff(random: std.Random, wall: exact.Wall, depth: f64) !?Off {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var solid = try switch (wall) {
        .cone => |c| primitives.cone(testing.allocator, tol, c[0], c[1], c[2], false, &diag),
        .ring => |t| primitives.torus(testing.allocator, tol, t[0], t[1], &diag),
    };
    defer solid.deinit();
    var index = try FaceIndex.build(testing.allocator, &solid, &diag);
    defer index.deinit(testing.allocator);
    const turn = std.math.pi * (0.1 + 0.8 * random.float(f64) + @as(f64, if (random.boolean()) 1 else 0));
    const at = 0.1 + 0.3 * random.float(f64) + @as(f64, if (random.boolean()) 0.5 else 0);
    const from = wall.point(turn, at, -depth * (0.1 + 0.4 * random.float(f64)));
    const to_at = if (wall == .ring) at else if (at > 0.45) at - 0.4 * random.float(f64) else at + 0.4 * random.float(f64);
    const to = wall.point(turn, to_at, depth * (0.5 + random.float(f64)));
    const hits = try raycast.cast(testing.allocator, &solid, &index, from, to, .{}, &diag);
    defer testing.allocator.free(hits);
    try testing.expectEqual(1, hits.len);
    return .{ .by = @abs(wall.off(hits[0].point)), .size = @max(canonical.magnitude(&.{ from, to }), vec.length(hits[0].point)) };
}
