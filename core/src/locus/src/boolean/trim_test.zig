//! Trims and splits by a plane: a cube cut level through the middle, missed above and below,
//! cut on a slant through a corner, split in two; a curved solid refused until M5.

const std = @import("std");
const talloc = @import("../test_alloc.zig");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const diagnostics = @import("../diagnostics.zig");
const Body = @import("../topology/body.zig").Body;
const check = @import("../topology/check.zig");
const primitives = @import("../construct/primitives.zig");
const mass = @import("../measure/mass.zig");
const overlap = @import("../query/overlap.zig");
const pipeline = @import("pipeline.zig");
const trim = @import("trim.zig");
const Diagnostics = diagnostics.Diagnostics;

const tol = Tolerance.fromZone(1e-5);
const CLOSE = 1e-9;
/// Cubes inside the scale guard at the file's zone (1e7) whose trim's half-space, past
/// them by their own size, would reach past it: a 6e6 cube from the origin, about it,
/// moved out to 9e6 (two ways), and one reaching the guard itself (its cutter's sides on
/// its own). On a slant the box about the last three in the plane's frame is past the
/// guard, and the cutter is their own box in the world cut by the plane
/// (`trim.clippedCutter`).
const GUARD_CUBES = [_]struct { side: f64, lo: vec.Vec3 }{
    .{ .side = 6e6, .lo = .{ 0, 0, 0 } },
    .{ .side = 6e6, .lo = .{ -3e6, -3e6, -3e6 } },
    .{ .side = 6e6, .lo = .{ 3e6, 3e6, 3e6 } },
    .{ .side = 6e6, .lo = .{ -9e6, 3e6, -9e6 } },
    .{ .side = 1e7, .lo = .{ 0, 0, 0 } },
};
/// The cuts of the guard's cubes, through their centres: the six axis directions, then
/// slants, each mirrored in x, y and z among them.
const GUARD_NORMALS = [_]vec.Vec3{ vec.X3, vec.neg(vec.X3), vec.Y3, vec.neg(vec.Y3), vec.Z3, vec.neg(vec.Z3), .{ 1, 1, 0 }, .{ 0, -1, 1 }, .{ 1, 1, 1 }, .{ -1, 1, 1 }, .{ 1, -1, 1 }, .{ 1, 1, -1 }, .{ 1, -2, 3 }, .{ -3, 2, -1 } };

fn cube() !Body {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    return primitives.box(talloc.allocator(), tol, 2, 2, 2, false, &diag);
}

/// `body` trimmed, checked, and its volume.
fn trimmed(body: *const Body, normal: vec.Vec3, offset: f64) !struct { body: Body, volume: f64 } {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var out = try trim.trimByPlane(talloc.allocator(), body, normal, offset, .{}, &diag, null);
    errdefer out.deinit();
    var report = try check.run(talloc.allocator(), &out, .global);
    defer report.deinit(talloc.allocator());
    try testing.expect(report.ok());
    try overlap.check(talloc.allocator(), &out, .{}, &diag);
    return .{ .body = out, .volume = (try mass.mass(&out, .{}, &diag)).volume };
}

test "trim: a cube cut level through its middle keeps its top half; missed, all or nothing" {
    var c = try cube();
    defer c.deinit();
    var half = try trimmed(&c, .{ 0, 0, 1 }, 1);
    defer half.body.deinit();
    try testing.expectApproxEqAbs(@as(f64, 4), half.volume, CLOSE);
    try testing.expectEqual(@as(usize, 6), half.body.counts().faces);
    // The normal's length does not matter, the offset is along its unit
    var scaled = try trimmed(&c, .{ 0, 0, 5 }, 1);
    defer scaled.body.deinit();
    try testing.expectApproxEqAbs(@as(f64, 4), scaled.volume, CLOSE);
    var below = try trimmed(&c, .{ 0, 0, -1 }, -1);
    defer below.body.deinit();
    try testing.expectApproxEqAbs(@as(f64, 4), below.volume, CLOSE);
    var none = try trimmed(&c, .{ 0, 0, 1 }, 3);
    defer none.body.deinit();
    try testing.expect(none.body.isEmpty());
    var all = try trimmed(&c, .{ 0, 0, 1 }, -1);
    defer all.body.deinit();
    try testing.expectApproxEqAbs(@as(f64, 8), all.volume, CLOSE);
    try testing.expectEqual(@as(usize, 6), all.body.counts().faces);
}

test "trim: a slant through two corners keeps a triangular prism; a split's halves make the whole" {
    var c = try cube();
    defer c.deinit();
    // x + y ≥ 2: half of the square below each height
    var prism = try trimmed(&c, .{ 1, 1, 0 }, @sqrt(2.0));
    defer prism.body.deinit();
    try testing.expectApproxEqAbs(@as(f64, 4), prism.volume, 1e-9);
    try testing.expectEqual(@as(usize, 5), prism.body.counts().faces);
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var parts = try trim.splitByPlane(talloc.allocator(), &c, .{ 1, 2, 3 }, 2.5, .{}, &diag);
    defer for (&parts) |*p| p.deinit();
    const v0 = (try mass.mass(&parts[0], .{}, &diag)).volume;
    const v1 = (try mass.mass(&parts[1], .{}, &diag)).volume;
    try testing.expect(v0 > 0 and v1 > 0);
    try testing.expectApproxEqAbs(@as(f64, 8), v0 + v1, 1e-9);
}

test "trim: a curved solid is refused, naming its face, until M5; a zero normal is not a plane" {
    var diag = Diagnostics.init(talloc.allocator());
    defer diag.deinit();
    var cylinder = try primitives.cylinder(talloc.allocator(), tol, 1, 2, false, &diag);
    defer cylinder.deinit();
    try testing.expectError(error.NotImplemented, trim.trimByPlane(talloc.allocator(), &cylinder, .{ 0, 0, 1 }, 1, .{}, &diag, null));
    try testing.expectEqual(diagnostics.EntityKind.face, diag.first().?.entity.kind);
    var c = try cube();
    defer c.deinit();
    diag.clear();
    try testing.expectError(error.InvalidInput, trim.trimByPlane(talloc.allocator(), &c, .{ 0, 0, 0 }, 1, .{}, &diag, null));
}

test "trim: a cube inside the scale guard cut through its middle is not refused for the half-space's coordinates" {
    talloc.begin();
    defer talloc.end();
    // The audit of 2026-12-06, B3: the half-space's box reached past the solid by its own
    // size (`extent + 1`), out to 1.2e7 for a 6e6 cube at a zone of 1e-5, and the boolean
    // refused the box `trimByPlane` chose (`too_large_for_tolerance`), not the model. Its
    // margin is clamped to half the room the guard leaves. On a slant the box about the
    // cube in the plane's frame was past the guard for the last three cubes, and the cut
    // refused: the cutter is their own box in the world cut by the plane there (B3's
    // recommendation). Each cube cut through its centre along each axis either way and on
    // slants, mirrored in x, y and z: half its volume
    for (GUARD_CUBES, 0..) |spec, c| {
        var diag = Diagnostics.init(talloc.allocator());
        defer diag.deinit();
        var unit = try primitives.box(talloc.allocator(), tol, spec.side, spec.side, spec.side, false, &diag);
        defer unit.deinit();
        var big = try @import("../construct/transform.zig").transform(talloc.allocator(), &unit, &mat.Affine.translate(spec.lo), .{}, &diag);
        defer big.deinit();
        const centre = vec.add(spec.lo, vec.scale(.{ 1, 1, 1 }, spec.side / 2));
        for (GUARD_NORMALS, 0..) |normal, k| {
            errdefer std.debug.print("cube {d}, normal {d}: {?f}\n", .{ c, k, diag.first() });
            const n = vec.normalized(normal).?;
            var half = try trimmed(&big, n, vec.dot(n, centre));
            defer half.body.deinit();
            try testing.expectApproxEqRel(spec.side * spec.side * spec.side / 2, half.volume, 1e-9);
        }
    }
}
