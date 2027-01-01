const std = @import("std");
const testing = std.testing;
const vec = @import("../math/vec.zig");
const mat = @import("../math/mat.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Diagnostics = @import("../diagnostics.zig").Diagnostics;
const Body = @import("../topology/body.zig").Body;
const types = @import("../topology/types.zig");
const check = @import("../topology/check.zig");
const primitives = @import("primitives.zig");
const transform = @import("transform.zig");
const bbox = @import("../topology/bbox.zig");
const body_json = @import("../io/body_json.zig");
const pipeline = @import("../boolean/pipeline.zig");
const overlap = @import("../query/overlap.zig");
const mass = @import("../measure/mass.zig");
const test_helpers = @import("../test_helpers.zig");
const geometry = @import("../geometry/types.zig");
const nurbs = @import("../geometry/nurbs.zig");
const sew = @import("sew.zig");
const sweep = @import("sweep.zig");
const hull_mod = @import("hull.zig");
const test_moves = @import("../test_moves.zig");
const expectValid = test_helpers.expectValid;
const expectVec = test_helpers.expectVec;
const Affine = mat.Affine;
const Vec3 = vec.Vec3;

const tol = Tolerance.fromZone(1e-5);
/// A disc's sweep askew to it, its direction's length normalized rounding to 1 − 1 ulp
/// (the extrusion surface's record measured again under a map rounded otherwise).
const SKEW_SWEEP: Vec3 = .{ 1, 0, 3 };
/// How high over a box's top a second box rests in the tests of a union scaled: within the
/// intersection tolerance (the union holds its bottom's outline in the first box's top, up
/// to that far off its plane, with no gap), and the factors it is scaled by.
const STACK_LIFTS = [_]f64{ 1e-5, 1.5e-5, 1.9e-5 };
const STACK_SCALES = [_]f64{ 2, 3, 0.5 };
/// How far under the intersection tolerance the second box rests in the tests of a union
/// moved far out, past D27's band at the union's size (5.7e-14) and within it where the
/// moves take it (3.7e-9 at 3e5); the rigid moves (the solids fuzzer's far shift, alone
/// and after turns about a skew axis, and a near one).
const STACK_UNDER = [_]f64{ 1e-12, 1e-11, 1e-10 };
const STACK_SHIFTS = [_]Vec3{ .{ 1e5, -2e5, 3e5 }, .{ 0.5, -1, 2 } };
const STACK_TURNS = [_]f64{ 0, 0.3, std.math.pi / 2.0 };
/// A tetrahedron on the unit right triangle, its apex `LOW_RISE` over (0.3, 0.3): sound
/// (past twice the intersection tolerance), and the factors along z that bring it under the
/// tolerance (its sides then in its base's plane) or keep it past.
const LOW_RISE: f64 = 5e-5;
const LOW_SQUASH_THIN = [_]f64{ 0.3, 0.38 };
const LOW_SQUASH_APART = [_]f64{0.5};
/// A C-shaped sheet whose slit is `C_SLIT` across (past the zone), and the factors across
/// the slit that close it under the zone or keep it open.
const C_SLIT: f64 = 3e-5;
const C_SQUASH_SHUT = [_]f64{0.25};
const C_SQUASH_OPEN = [_]f64{0.8};
/// How far a unit box's corner is moved off each of its three edges' lines in the tests of a
/// gap carried onto an edge (`cover.carryLine`): past the zone of its own gap and the
/// intersection tolerance (3e-5), within both gaps (4e-5).
const CARRIED_OFF = [_]f64{ 3.2e-5, 3.5e-5, 3.9e-5 };

/// The cylinder of the tests of a matrix near a similarity (radius, height), reaching 100
/// from the origin; the stretches along z and the shears of y into x that move its points
/// past the zone (the old limits took them for similarities) and within it.
const NEAR_CYLINDER = [2]f64{ 10, 100 };
const NEAR_PAST = [_]f64{ 8e-6, 8e-5 };
const NEAR_WITHIN = [_]f64{ 5e-8, 2e-8 };
/// How a matrix is off a similarity: stretched along z, or sheared, y into x.
const Near = enum { stretch, shear };

/// The maps of the tests of the swept surfaces of a line (a revolution's, an extrusion's),
/// each with its similarity's factor: scaled down, up and far up, mirrored, moved far out,
/// and scaled, mirrored and moved far out at once.
const SWEPT_LINE_MAPS = [_]struct { map: Affine, factor: f64 }{
    .{ .map = Affine.scaleBy(.{ 0.5, 0.5, 0.5 }), .factor = 0.5 },
    .{ .map = Affine.scaleBy(.{ 3, 3, 3 }), .factor = 3 },
    .{ .map = Affine.scaleBy(.{ 1e3, 1e3, 1e3 }), .factor = 1e3 },
    .{ .map = Affine.mirror(vec.X3), .factor = 1 },
    .{ .map = Affine.mirror(vec.Z3), .factor = 1 },
    .{ .map = Affine.translate(.{ 1e5, -2e5, 3e5 }), .factor = 1 },
    .{ .map = Affine.translate(.{ 1e5, -2e5, 3e5 }).compose(&Affine.mirror(vec.Y3).compose(&Affine.scaleBy(.{ 3, 3, 3 }))), .factor = 3 },
};

/// The steps of the tests of a general map given as one matrix against the same steps
/// chained, each applied first to last: a non-uniform scale after a turn and a shear, each
/// without a mirror and with one (the find: `rotate(z: 30).scale(2, 1, 1).mirror(x: 1)` as
/// one matrix had its planes' loops run the wrong way round in UV), a stretch mirrored in
/// x, y and z, a mirrored shear moved far out, and a mirror before a stretch or a shear
/// (chained, a mirrored plane's frame was rebuilt right-handed and its normal turned in).
const STEP_TURN = Affine.rotate(vec.Z3, std.math.pi / 6.0);
const STEP_STRETCH = Affine.scaleBy(.{ 2, 1, 1 });
const STEP_SQUASH = Affine.scaleBy(.{ 2, 1, 0.5 });
const STEP_SHEAR: Affine = .{ .linear = .{ 1, 0.5, 0, 0, 1, 0, 0.25, 0, 1 } };
const STEP_FAR = Affine.translate(.{ 1e5, -2e5, 3e5 });
const GENERAL_STEPS = [_][]const Affine{
    &.{ STEP_TURN, STEP_STRETCH },
    &.{ STEP_TURN, STEP_STRETCH, Affine.mirror(vec.X3) },
    &.{STEP_SHEAR},
    &.{ STEP_SHEAR, Affine.mirror(vec.Y3) },
    &.{ STEP_SQUASH, Affine.mirror(vec.X3) },
    &.{ STEP_SQUASH, Affine.mirror(vec.Y3) },
    &.{ STEP_SQUASH, Affine.mirror(vec.Z3) },
    &.{ STEP_TURN, STEP_SHEAR, Affine.mirror(vec.Z3), STEP_FAR },
    &.{ Affine.mirror(vec.X3), STEP_TURN, STEP_STRETCH },
    &.{ Affine.mirror(vec.Y3), STEP_SHEAR, Affine.mirror(vec.Z3) },
};
/// The hull's points, none of its faces on an axis plane.
const GENERAL_HULL = [_]Vec3{ .{ 0, 0, 0 }, .{ 3, 0.5, 0.2 }, .{ 0.4, 2, 0.1 }, .{ 0.5, 0.6, 2.5 }, .{ 2.2, 2.1, 1.9 } };
/// The plate's outline and its hole, and its thickness.
const GENERAL_PLATE = [_][]const vec.Vec2{
    &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 3 }, .{ 0, 3 } },
    &.{ .{ 1, 1 }, .{ 2, 1 }, .{ 2, 2 }, .{ 1, 2 } },
};
const GENERAL_THICKNESS: f64 = 1;
/// How many times the rounding of its distance from the origin a vertex of the map as one
/// matrix may lie from the steps' (each step rounds once, the matrix once), the share the
/// volumes and areas may differ by, and how far apart a planar face's unit outward normals
/// may be.
const GENERAL_VERTEX_ULPS: f64 = 64;
const GENERAL_MASS_SHARE: f64 = 1e-12;
const GENERAL_NORMAL_OFF: f64 = 1e-12;

/// Hulls taken from a unit box, their edges lifted off the box's faces by a zone or two, on lines
/// that lean on them: the hull's corners over a unit square, where it stands, a turn about z.
const LEANT_ZONE: f64 = 1e-4;
const LEANT_CUTS = [_]struct { top: []const Vec3, at: Vec3, turn: f64 = 0 }{
    .{ .top = &.{.{ 0.5, 0.5, 1.3035646267111183 }}, .at = .{ -0.999601, -0.99985, -3e-4 } },
    .{ .top = &.{ .{ 0, 0, 0.21724880192982096 }, .{ 0, 1, 0.21724880192982096 } }, .at = .{ 0.999, -1e-4, 0.300399 }, .turn = 0.3 },
};
const LEANT_STRETCHES = [_]f64{ 1.2, 1.5, 2, 3 };

/// The low tetrahedron's points, its triangles wound outward.
const LOW_TRIANGLES = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 2, 0, 3 } };

test "transform: a box moved, turned and scaled keeps its topology and moves its bounds" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer b.deinit();
    var moved = try transform.transform(testing.allocator, &b, &Affine.translate(.{ 10, 0, -1 }), .{}, &diag);
    defer moved.deinit();
    try testing.expectEqual(b.counts(), moved.counts());
    try expectValid(&moved);
    const mbox = try bbox.bodyBounds(&moved);
    try expectVec(.{ 10, 0, -1 }, mbox.min, 1e-12);
    try expectVec(.{ 12, 3, 3 }, mbox.max, 1e-12);
    // The input is untouched
    const obox = try bbox.bodyBounds(&b);
    try expectVec(.{ 0, 0, 0 }, obox.min, 0);

    var turned = try transform.transform(testing.allocator, &b, &Affine.rotate(vec.Z3, std.math.pi / 2.0), .{}, &diag);
    defer turned.deinit();
    try expectValid(&turned);
    const tbox = try bbox.bodyBounds(&turned);
    try expectVec(.{ -3, 0, 0 }, tbox.min, 1e-12);
    try expectVec(.{ 0, 2, 4 }, tbox.max, 1e-12);

    var scaled = try transform.transform(testing.allocator, &b, &Affine.scaleBy(.{ 2, 2, 2 }), .{}, &diag);
    defer scaled.deinit();
    try expectValid(&scaled);
    const sbox = try bbox.bodyBounds(&scaled);
    try expectVec(.{ 4, 6, 8 }, sbox.max, 1e-12);
    // Edge ranges scaled with the lines' parameter
    var longest: f64 = 0;
    for (scaled.edges.items) |e| longest = @max(longest, e.t1 - e.t0);
    try testing.expectApproxEqAbs(@as(f64, 8), longest, 1e-12);
}

test "transform: a cylinder scaled keeps its pcurves lifting; a stretch is refused, a box's is exact" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var c = try primitives.cylinder(testing.allocator, tol, 2, 5, false, &diag);
    defer c.deinit();
    var scaled = try transform.transform(testing.allocator, &c, &Affine.scaleBy(.{ 3, 3, 3 }), .{}, &diag);
    defer scaled.deinit();
    try expectValid(&scaled);
    try testing.expectApproxEqAbs(@as(f64, 6), scaled.geometry.cylinders.items[0].r, 1e-12);
    const sbox = try bbox.bodyBounds(&scaled);
    try expectVec(.{ -6, -6, 0 }, sbox.min, 1e-12);
    try expectVec(.{ 6, 6, 15 }, sbox.max, 1e-12);
    // A turned, moved and scaled cylinder, all at once
    const all = Affine.translate(.{ 1, 2, 3 }).compose(&Affine.rotate(vec.normalized(.{ 1, 1, 0 }).?, 0.4)).compose(&Affine.scaleBy(.{ 0.5, 0.5, 0.5 }));
    var any = try transform.transform(testing.allocator, &c, &all, .{}, &diag);
    defer any.deinit();
    try expectValid(&any);

    try testing.expectError(error.NotRepresentable, transform.transform(testing.allocator, &c, &Affine.scaleBy(.{ 2, 1, 1 }), .{}, &diag));
    try testing.expectError(error.InvalidInput, transform.transform(testing.allocator, &c, &Affine.scaleBy(.{ 0, 1, 1 }), .{}, &diag));

    var b = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer b.deinit();
    var stretched = try transform.transform(testing.allocator, &b, &Affine.scaleBy(.{ 2, 1, 0.5 }), .{}, &diag);
    defer stretched.deinit();
    try expectValid(&stretched);
    const bx = try bbox.bodyBounds(&stretched);
    try expectVec(.{ 4, 3, 2 }, bx.max, 1e-12);
}

test "transform: a mirror flips every sense, keeps the body valid, and undoes itself" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var c = try primitives.cylinder(testing.allocator, tol, 2, 5, false, &diag);
    defer c.deinit();
    const mirror = Affine.mirror(vec.X3);
    var m = try transform.transform(testing.allocator, &c, &mirror, .{}, &diag);
    defer m.deinit();
    try expectValid(&m);
    for (m.faces.items) |f| try testing.expect(!f.same_sense);
    for (c.faces.items) |f| try testing.expect(f.same_sense);
    try testing.expectEqual(@as(f64, -1), m.geometry.cylinders.items[0].frame.sign());
    const mbox = try bbox.bodyBounds(&m);
    try expectVec(.{ -2, -2, 0 }, mbox.min, 1e-12);
    try expectVec(.{ 2, 2, 5 }, mbox.max, 1e-12);
    // Mirrored again: the original, byte for byte (an axis mirror is exact)
    var back = try transform.transform(testing.allocator, &m, &mirror, .{}, &diag);
    defer back.deinit();
    const before = try body_json.dump(testing.allocator, &c);
    defer testing.allocator.free(before);
    const after = try body_json.dump(testing.allocator, &back);
    defer testing.allocator.free(after);
    errdefer {
        var la = std.mem.splitScalar(u8, before, '\n');
        var lb = std.mem.splitScalar(u8, after, '\n');
        var n: usize = 0;
        while (la.next()) |x| : (n += 1) {
            const y = lb.next() orelse break;
            if (!std.mem.eql(u8, x, y)) {
                std.debug.print("line {d}:\n  before: {s}\n  after:  {s}\n", .{ n, x, y });
                break;
            }
        }
    }
    try testing.expectEqualStrings(before, after);
    // A mirrored sheet too
    var sq = try primitives.square(testing.allocator, tol, 2, 1, false, &diag);
    defer sq.deinit();
    var msq = try transform.transform(testing.allocator, &sq, &Affine.mirror(vec.Y3), .{}, &diag);
    defer msq.deinit();
    try expectValid(&msq);
    const qbox = try bbox.bodyBounds(&msq);
    try expectVec(.{ 0, -1, 0 }, qbox.min, 1e-12);
}

test "transform: the cancel flag is honoured before any work" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
    defer b.deinit();
    var flag = std.atomic.Value(bool).init(true);
    try testing.expectError(error.Canceled, transform.transform(testing.allocator, &b, &Affine.identity, .{ .cancel = &flag }, &diag));
    try testing.expectEqual(@as(usize, 0), diag.failures());
}

test "transform: every face keeps its attribute through a move, a turn, a scale and a mirror" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 1, 2, 3, false, &diag);
    defer box.deinit();
    for (box.faces.items, 0..) |*f, i| f.attribute = @intCast(i + 1);
    const moves = [_]Affine{ Affine.translate(.{ 1, 2, 3 }), Affine.rotate(vec.normalized(.{ 1, 1, 0 }).?, 0.4), Affine.scaleBy(.{ 2, 2, 2 }), Affine.mirror(vec.X3) };
    for (moves) |affine| {
        var moved = try transform.transform(testing.allocator, &box, &affine, .{}, &diag);
        defer moved.deinit();
        try testing.expectEqual(box.faces.items.len, moved.faces.items.len);
        for (box.faces.items, moved.faces.items) |a, b| try testing.expectEqual(a.attribute, b.attribute);
    }
}

/// Box `size` placed with its least corner at `at`.
fn boxAt(at: Vec3, size: Vec3, diag: *Diagnostics) !Body {
    var b = try primitives.box(testing.allocator, tol, size[0], size[1], size[2], false, diag);
    defer b.deinit();
    return transform.transform(testing.allocator, &b, &Affine.translate(at), .{}, diag);
}

test "transform: a union with a box resting within the tolerance, scaled, keeps every relation at the scaled tolerance" {
    // A uniform scale multiplies every gap by its factor and kept the body's tolerance: the
    // union holds the upper box's bottom outline in the lower's top up to the intersection
    // tolerance off its plane with no gap, and scaled by 2 those edges lay 3e-5 off it
    // against 2e-5 (`edge_off_surface`). OCCT's BRepTools_TrsfModification scales every
    // tolerance with the shape: so the scaled body's
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var a = try boxAt(.{ 0, 0, 0 }, .{ 2, 2, 2 }, &diag);
    defer a.deinit();
    for (STACK_LIFTS) |lift| {
        var b = try boxAt(.{ 1, 0, 2 + lift }, .{ 2, 2, 2 - lift }, &diag);
        defer b.deinit();
        var joined = try pipeline.boolean(testing.allocator, &a, &b, .@"union", .{}, &diag, null);
        defer joined.deinit();
        for (STACK_SCALES) |k| {
            errdefer std.debug.print("lift {e}, scale {d}: {any}\n", .{ lift, k, diag.first() });
            var scaled = try transform.transform(testing.allocator, &joined, &Affine.scaleBy(.{ k, k, k }), .{}, &diag);
            defer scaled.deinit();
            try expectValid(&scaled);
            try testing.expectApproxEqRel(k * tol.zone, scaled.tol.zone, 1e-12);
            try testing.expectApproxEqRel(k * tol.xsect, scaled.tol.xsect, 1e-12);
        }
    }
}

test "transform: a union with a box resting just under the intersection tolerance, moved far out, keeps every relation or refuses it at the tolerance" {
    // Audit 2's item 4: the union's gaps cover its edges' heights over the faces' planes
    // with D27's band at its own size; moved 3e5 out, every point, line and plane rounds at
    // the size there, 1e-11 and more, and an edge resting 1e-12 under the tolerance with no
    // gap lay past it (`edge_off_surface`). The map re-measures every gap where it left
    // the body (`cover.coverBody`), with the band at that size; its corners, on the first
    // box's edges as near, lay past their lines (`vertex_off_curve`)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var a = try boxAt(.{ 0, 0, 0 }, .{ 2, 2, 2 }, &diag);
    defer a.deinit();
    for (STACK_UNDER) |under| {
        const lift = tol.xsect - under;
        var b = try boxAt(.{ 1, 0, 2 + lift }, .{ 2, 2, 2 - lift }, &diag);
        defer b.deinit();
        var joined = try pipeline.boolean(testing.allocator, &a, &b, .@"union", .{}, &diag, null);
        defer joined.deinit();
        for (STACK_SHIFTS) |shift| for (STACK_TURNS) |angle| {
            errdefer std.debug.print("under {e}, turned {d}, shifted {any}: {any}\n", .{ under, angle, shift, diag.first() });
            const move = Affine.translate(shift).compose(&Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, angle));
            var moved = try transform.transform(testing.allocator, &joined, &move, .{}, &diag);
            defer moved.deinit();
            try expectValid(&moved);
            // A relation at the tolerance to rounding once moved is refused by the rules
            // (`at_tolerance`, Option A, D27): the box 1e-12 under it, at 3e5
            var rules = Diagnostics.init(testing.allocator);
            defer rules.deinit();
            overlap.check(testing.allocator, &moved, .{}, &rules) catch |e| {
                if (e != error.Degenerate or rules.first().?.code != .at_tolerance) return e;
            };
        };
    }
}

test "transform: a stretch that brings a solid's faces within the tolerance of each other is refused below the feature size" {
    // A non-uniform scale keeps the body's tolerance and changes distances unevenly: a
    // tetrahedron 5e-5 high squashed to 1.5e-5 has its sides in its base's plane, faces on
    // each other, which every operation making a solid refuses (`overlap.refuseMade`)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    const points = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0.3, 0.3, LOW_RISE } };
    var low = try primitives.polyhedron(testing.allocator, tol, &points, &LOW_TRIANGLES, &diag);
    defer low.deinit();
    for (LOW_SQUASH_THIN) |k| {
        errdefer std.debug.print("squash {d}\n", .{k});
        try testing.expectError(error.Degenerate, transform.transform(testing.allocator, &low, &Affine.scaleBy(.{ 1, 1, k }), .{}, &diag));
        try testing.expectEqual(.below_feature_size, diag.first().?.code);
        diag.deinit();
        diag = Diagnostics.init(testing.allocator);
    }
    for (LOW_SQUASH_APART) |k| {
        var squashed = try transform.transform(testing.allocator, &low, &Affine.scaleBy(.{ 1, 1, k }), .{}, &diag);
        defer squashed.deinit();
        try expectValid(&squashed);
        try overlap.check(testing.allocator, &squashed, .{}, &diag);
    }
}

test "transform: a stretch that closes a sheet's slit under the zone is refused, as the overlay's sheets cannot be" {
    // A sheet is otherwise always the overlay's, which keeps its edges past the zone; a
    // stretch across a slit 3e-5 wide to a quarter left it 7.5e-6, edges of one sheet
    // within the zone that a later overlay would weld shut without a word
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // The slit's end askew, so that no squash makes it an edge shorter than a sheet's
    const c = [_]vec.Vec2{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0.5, 1 }, .{ 0.6, 1 + C_SLIT }, .{ 2, 1 + C_SLIT }, .{ 2, 2 }, .{ 0, 2 } };
    var sheet = try primitives.polygon(testing.allocator, tol, &c, &diag);
    defer sheet.deinit();
    for (C_SQUASH_SHUT) |k| {
        errdefer std.debug.print("squash {d}: {any}\n", .{ k, diag.first() });
        // Its slit's corners within the zone of each other (`vertices_too_close`), or its
        // edges (`below_feature_size`), whichever is found first
        try testing.expectError(error.Degenerate, transform.transform(testing.allocator, &sheet, &Affine.scaleBy(.{ 1, k, 1 }), .{}, &diag));
        diag.deinit();
        diag = Diagnostics.init(testing.allocator);
    }
    for (C_SQUASH_OPEN) |k| {
        var squashed = try transform.transform(testing.allocator, &sheet, &Affine.scaleBy(.{ 1, k, 1 }), .{}, &diag);
        defer squashed.deinit();
        try overlap.check(testing.allocator, &squashed, .{}, &diag);
    }
}

/// The matrix `kind` off a similarity by the share `by`: a stretch along z, or a shear of
/// y into x; after a turn and a move, so nothing in it is axis-aligned.
fn nearSimilarity(kind: Near, by: f64) Affine {
    var off = Affine.identity;
    switch (kind) {
        .stretch => off.linear[8] += by,
        .shear => off.linear[1] += by,
    }
    return off.compose(&Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.3));
}

test "transform: a matrix off a similarity past the zone over the body is a stretch, refused for a cylinder; one within it is the similarity nearest it" {
    // The audit of 2026-11-22: a similarity was a matrix whose columns agreed in length
    // within the zone as a share (1e-5) and were square within the angular tolerance as a
    // cosine (1e-4), so a stretch of 8e-6 and a shear of 8e-5 passed, and the cylinder's
    // frame went with them, 8e-4 and 8e-3 off square over its height
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var c = try primitives.cylinder(testing.allocator, tol, NEAR_CYLINDER[0], NEAR_CYLINDER[1], false, &diag);
    defer c.deinit();
    var b = try primitives.box(testing.allocator, tol, 20, 20, 100, false, &diag);
    defer b.deinit();
    for (std.enums.values(Near)) |kind| {
        for (NEAR_PAST) |by| {
            errdefer std.debug.print("{s} by {e}\n", .{ @tagName(kind), by });
            const map = nearSimilarity(kind, by);
            try testing.expectError(error.NotRepresentable, transform.transform(testing.allocator, &c, &map, .{}, &diag));
            // A box's planes map under any stretch
            var boxed = try transform.transform(testing.allocator, &b, &map, .{}, &diag);
            defer boxed.deinit();
            try expectValid(&boxed);
        }
        for (NEAR_WITHIN) |by| {
            errdefer std.debug.print("{s} by {e}\n", .{ @tagName(kind), by });
            const map = nearSimilarity(kind, by);
            var near = try transform.transform(testing.allocator, &c, &map, .{}, &diag);
            defer near.deinit();
            try expectValid(&near);
            // Its frame square and of unit axes, its radius kept to the map's factor
            const frame = near.geometry.cylinders.items[0].frame;
            for ([_]Vec3{ frame.x, frame.y, frame.z }) |axis| try testing.expectApproxEqAbs(@as(f64, 1), vec.length(axis), 1e-13);
            try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(frame.x, frame.z), 1e-13);
            try testing.expectApproxEqAbs(@as(f64, 0), vec.dot(frame.x, frame.y), 1e-13);
            try testing.expectApproxEqAbs(NEAR_CYLINDER[0], near.geometry.cylinders.items[0].r, 1e-6);
            // No vertex more than the zone from where the matrix as given puts it
            for (c.vertices.items, near.vertices.items) |from, to| {
                try testing.expect(vec.distance(map.point(c.geometry.point(from.point)), near.geometry.point(to.point)) <= tol.zone);
            }
        }
    }
}

test "transform: a solid swept askew, mirrored, has the exact mirror image of its extrusion, its pcurves and boxes kept" {
    // er's rule for extrusions (the audit of order and frame, 2026-11-27): under a
    // similarity an extrusion's direction maps by the factor and its v by it, not by the
    // direction's length measured again, which for this one rounds to 1 − 1 ulp and
    // rescaled every pcurve and box on the side faces
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var disc = try primitives.circle(testing.allocator, tol, 2, &diag);
    defer disc.deinit();
    var skew = try @import("sweep.zig").extrude(testing.allocator, &disc, SKEW_SWEEP, .{}, &diag);
    defer skew.deinit();
    try testing.expect(skew.geometry.extrusions.items.len > 0);
    try testing.expect(vec.length(skew.geometry.extrusions.items[0].d) != 1.0);
    for ([_]Vec3{ vec.X3, vec.Y3, vec.Z3 }) |n| {
        errdefer std.debug.print("mirrored in {any}\n", .{n});
        const m = Affine.mirror(n);
        var image = try transform.transform(testing.allocator, &skew, &m, .{}, &diag);
        defer image.deinit();
        for (skew.geometry.extrusions.items, image.geometry.extrusions.items) |e, mapped| try testing.expectEqual(m.vector(e.d), mapped.d);
        for (skew.geometry.lines2.items, image.geometry.lines2.items) |l, mapped| {
            try testing.expectEqual(l.o, mapped.o);
            try testing.expectEqual(l.d, mapped.d);
        }
        for (skew.faces.items, image.faces.items) |f, mapped| {
            if (f.surface.kind != .extrusion) continue;
            try testing.expectEqual(f.uv_box.min, mapped.uv_box.min);
            try testing.expectEqual(f.uv_box.max, mapped.uv_box.max);
        }
    }
}

/// `body` under `steps` one by one, each a `transform` of its own.
fn chained(body: *const Body, steps: []const Affine, diag: *Diagnostics) !Body {
    var out = try body.clone(testing.allocator);
    errdefer out.deinit();
    for (steps) |step| {
        const next = try transform.transform(testing.allocator, &out, &step, .{}, diag);
        out.deinit();
        out = next;
    }
    return out;
}

/// `body` under `steps` as one matrix and chained: both through the checker, of the same
/// counts, volume and area, every vertex where the steps put it to rounding, and every
/// planar face facing the same way.
fn expectAsChained(body: *const Body, steps: []const Affine, diag: *Diagnostics) !void {
    var one = Affine.identity;
    for (steps) |step| one = step.compose(&one);
    var steps_body = try chained(body, steps, diag);
    defer steps_body.deinit();
    var one_body = try transform.transform(testing.allocator, body, &one, .{}, diag);
    defer one_body.deinit();
    try expectValid(&steps_body);
    try expectValid(&one_body);
    try testing.expectEqual(steps_body.counts(), one_body.counts());
    const a = try mass.mass(&steps_body, .{}, diag);
    const b = try mass.mass(&one_body, .{}, diag);
    try testing.expectApproxEqRel(a.volume, b.volume, GENERAL_MASS_SHARE);
    try testing.expectApproxEqRel(a.area, b.area, GENERAL_MASS_SHARE);
    for (steps_body.vertices.items, one_body.vertices.items) |from, to| {
        const p = steps_body.geometry.point(from.point);
        const rounding = GENERAL_VERTEX_ULPS * std.math.floatEps(f64) * @max(1.0, vec.length(p));
        try testing.expect(vec.distance(p, one_body.geometry.point(to.point)) <= rounding);
    }
    for (steps_body.faces.items, one_body.faces.items) |f, g| {
        if (f.flags.tombstone or f.surface.kind != .plane) continue;
        const outward = vec.scale(steps_body.geometry.planes.items[f.surface.index].normal(0, 0), if (f.same_sense) 1 else -1);
        const other = vec.scale(one_body.geometry.planes.items[g.surface.index].normal(0, 0), if (g.same_sense) 1 else -1);
        try expectVec(outward, other, GENERAL_NORMAL_OFF);
    }
}

test "transform: a general map as one matrix, mirrored or not, gives what its steps chained give, for a box, a hull, a plate with a hole and a sheet" {
    // The find: under a stretch or shear a plane's frame was rebuilt right-handed whatever
    // the map's handedness and the frame's, then flipped as a mirror's left-handed frame
    // is, so a box under `rotate(z: 30).scale(2, 1, 1).mirror(x: 1)` as one matrix had its
    // loops run the wrong way round in UV, though those steps chained were fine; and a
    // box mirrored, then stretched, lost its mirrored planes' handedness, loops alike
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var box = try primitives.box(testing.allocator, tol, 2, 3, 4, false, &diag);
    defer box.deinit();
    var hull = try hull_mod.hull(testing.allocator, tol, &GENERAL_HULL, &diag);
    defer hull.deinit();
    var sheet = try primitives.polygonsEvenOdd(testing.allocator, tol, &GENERAL_PLATE, &diag);
    defer sheet.deinit();
    var plate = try @import("sweep.zig").extrude(testing.allocator, &sheet, .{ 0, 0, GENERAL_THICKNESS }, .{}, &diag);
    defer plate.deinit();
    const bodies = [_]*const Body{ &box, &hull, &plate, &sheet };
    const names = [_][]const u8{ "box", "hull", "plate", "sheet" };
    for (bodies, names) |body, name| {
        for (GENERAL_STEPS, 0..) |steps, i| {
            errdefer std.debug.print("{s} under steps {d}: {any}\n", .{ name, i, diag.first() });
            try expectAsChained(body, steps, &diag);
        }
    }
}

test "transform: a corner off its edges' lines past its own gap, within its edges', moves as it is" {
    // The audit of 2026-12-06, E3: the state the boolean's builder leaves (`cover.carryLine`,
    // audit B's B23), made by hand on a unit box: the corner at the origin moved off each of
    // its three edges' lines past the tolerance and its own gap, their ranges ending at its
    // feet, every gap there the zone. The checker passes it (`vertex_off_curve` allows the
    // tolerance and both gaps); a map re-measured each end by the vertex's gap alone and
    // refused it `gap_too_large`, the identity too. Moved, turned, mirrored in x, y and z
    // and far.
    const moves = [_]Affine{
        Affine.identity,
        Affine.translate(.{ 1, 2, 3 }),
        Affine.rotate(vec.normalized(.{ 1, 2, 3 }).?, 0.7),
        Affine.mirror(vec.X3),
        Affine.mirror(vec.Y3),
        Affine.mirror(vec.Z3),
        Affine.translate(.{ 3e5, -3e5, 3e5 }).compose(&Affine.rotate(vec.Z3, 0.3)),
    };
    for (CARRIED_OFF) |by| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        var b = try primitives.box(testing.allocator, tol, 1, 1, 1, false, &diag);
        defer b.deinit();
        var corner: ?types.VertexIndex = null;
        for (b.vertices.items, 0..) |v, i| {
            if (vec.length(b.geometry.point(v.point)) == 0) corner = types.VertexIndex.of(i);
        }
        const v = corner.?;
        // Along the diagonal, off each edge's line by `by`
        const off = by / @sqrt(2.0);
        const moved_to: Vec3 = .{ -off, -off, -off };
        b.geometry.points.items[@backingInt(b.vertex(v).point)] = moved_to;
        for (b.edges.items) |*e| {
            if (e.start != v and e.end != v) continue;
            const t = b.geometry.curve(e.curve).line.project(moved_to);
            if (e.start == v) e.t0 = t else e.t1 = t;
            e.gap = tol.zone;
            b.vertex(e.start).gap = tol.zone;
            b.vertex(e.end).gap = tol.zone;
        }
        {
            var report = try check.run(testing.allocator, &b, .global);
            defer report.deinit(testing.allocator);
            try testing.expect(report.ok());
        }
        for (moves, 0..) |m, k| {
            errdefer std.debug.print("off {e}, move {d}: {?f}\n", .{ by, k, diag.first() });
            var moved = try transform.transform(testing.allocator, &b, &m, .{}, &diag);
            defer moved.deinit();
            var report = try check.run(testing.allocator, &moved, .global);
            defer report.deinit(testing.allocator);
            try testing.expect(report.ok());
        }
    }
}

/// A cylinder whose side is put on the surface of revolution of the line its seam runs
/// along, in the cylinder's frame: the same point at every (u, v), so the same pcurves and
/// box, v the line's parameter.
fn revolvedLine(diag: *Diagnostics) !Body {
    var c = try primitives.cylinder(testing.allocator, tol, 2, 5, false, diag);
    errdefer c.deinit();
    const g = &c.geometry;
    const cyl = g.cylinders.items[0];
    const line = try g.addLine(testing.allocator, .{ .o = cyl.frame.toWorld(.{ cyl.r, 0, 0 }), .d = cyl.frame.z });
    const rev = try g.addRevolution(testing.allocator, line, cyl.frame);
    for (c.faces.items) |*f| if (f.surface.kind == .cylinder) {
        f.surface = rev;
    };
    return c;
}

/// The square [0, 2] × [0, 3] extruded 1 along z, its side at x = 2 swept from a straight
/// B-spline edge with the parameter of length, then put on the extrusion of the line that
/// edge runs along: the same points, pcurves and box, u the line's parameter.
fn extrudedLine(diag: *Diagnostics) !Body {
    const a = testing.allocator;
    var b = try primitives.Builder.init(a, tol, .sheet, diag);
    defer b.deinit();
    errdefer b.body.deinit();
    const corners = [4]Vec3{ .{ 0, 0, 0 }, .{ 2, 0, 0 }, .{ 2, 3, 0 }, .{ 0, 3, 0 } };
    var v: [4]types.VertexIndex = undefined;
    for (corners, 0..) |p, i| v[i] = try b.vertex(p);
    var spline = try nurbs.lineSegment(a, corners[1], corners[2], 0, 3);
    defer spline.deinit(a);
    const right = try b.body.geometry.addNurbsCurve(a, .{ .degree = spline.degree, .knots = spline.knots, .points = spline.points });
    const edges = [4]sew.EdgeSpec{
        try b.straight(v[0], v[1]),
        .{ .start = v[1], .end = v[2], .curve = right, .t0 = 0, .t1 = 3 },
        try b.straight(v[2], v[3]),
        try b.straight(v[3], v[0]),
    };
    const plane = try b.plane(geometry.Frame.world, &.{});
    var sheet = try b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ 0, 0 }, .max = .{ 2, 3 } } }}, .sheet);
    defer sheet.deinit();
    var solid = try sweep.extrude(a, &sheet, vec.Z3, .{}, diag);
    errdefer solid.deinit();
    try testing.expectEqual(@as(usize, 1), solid.geometry.extrusions.items.len);
    const line = try solid.geometry.addLine(a, .{ .o = corners[1], .d = vec.Y3 });
    solid.geometry.extrusions.items[0].curve = line;
    return solid;
}

/// `out`, `body` under a similarity by `k`: valid, every pcurve within the zone of its edge,
/// and every face on the swept surface of kind `kind` with its box scaled as the
/// generator's parameter is (`along_generator`: its u for an extrusion, its v for a
/// revolution) and the other parameter (an extrusion's v, a length; a revolution's u, an
/// angle) as it scales.
fn expectSweptScaled(body: *const Body, out: *const Body, kind: geometry.SurfaceKind, k: f64) !void {
    try expectValid(out);
    for (out.coedges.items, 0..) |c, i| {
        if (c.tombstone) continue;
        try testing.expect(check.pcurveLift(out, types.CoedgeIndex.of(i)) <= out.tol.zone);
    }
    const factors: [2]f64 = if (kind == .extrusion) .{ k, k } else .{ 1, k };
    var seen: usize = 0;
    for (body.faces.items, out.faces.items) |f, mapped| {
        if (f.flags.tombstone or f.surface.kind != kind) continue;
        seen += 1;
        for (0..2) |j| {
            try testing.expectApproxEqRel(f.uv_box.min[j] * factors[j], mapped.uv_box.min[j], 1e-12);
            try testing.expectApproxEqRel(f.uv_box.max[j] * factors[j], mapped.uv_box.max[j], 1e-12);
        }
    }
    try testing.expect(seen > 0);
}

test "transform: a face on a surface of revolution whose generator is a line, scaled, keeps its pcurves lifting and its box" {
    // The revolution's v is its line generator's parameter, which scales with the line
    // (`geo_transform.surface`'s `v_scale`); transform scaled v on cylinders, cones and
    // extrusions alone, the side's pcurves lay 10 off its edges and the body was refused
    // (Degenerate, a gap past the zone)
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var c = try revolvedLine(&diag);
    defer c.deinit();
    try expectValid(&c);
    var scaled = try transform.transform(testing.allocator, &c, &Affine.scaleBy(.{ 3, 3, 3 }), .{}, &diag);
    defer scaled.deinit();
    try expectSweptScaled(&c, &scaled, .revolution, 3);
}

test "transform: a face on the extrusion of a line, scaled, keeps its pcurves lifting and its box" {
    // The extrusion's u is its line generator's parameter, as a revolution's v: it scales
    // with the line (`u_scale`), where transform kept it and its pcurves lay 6 off the
    // edges (refused, Degenerate) and `geo_transform.surface` refused the scale
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var e = try extrudedLine(&diag);
    defer e.deinit();
    try expectValid(&e);
    var scaled = try transform.transform(testing.allocator, &e, &Affine.scaleBy(.{ 3, 3, 3 }), .{}, &diag);
    defer scaled.deinit();
    try expectSweptScaled(&e, &scaled, .extrusion, 3);
}

test "transform: the swept surfaces of a line, scaled, mirrored and moved far out, keep their pcurves on their edges and their boxes" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var revolved = try revolvedLine(&diag);
    defer revolved.deinit();
    var extruded = try extrudedLine(&diag);
    defer extruded.deinit();
    for ([_]struct { body: *const Body, kind: geometry.SurfaceKind }{
        .{ .body = &revolved, .kind = .revolution },
        .{ .body = &extruded, .kind = .extrusion },
    }) |case| {
        for (SWEPT_LINE_MAPS) |m| {
            errdefer std.debug.print("{t} under {any}\n", .{ case.kind, m.map.linear });
            var out = try transform.transform(testing.allocator, case.body, &m.map, .{}, &diag);
            defer out.deinit();
            try expectSweptScaled(case.body, &out, case.kind, m.factor);
        }
    }
}

test "transform: a hull moved far out, turned there and brought back is stretched along an axis, its edges ending at their vertices (vertex_off_curve: a stretch multiplies what the ends carry)" {
    const corners = [_]Vec3{ .{ 0.1, 0.2, 0.3 }, .{ 9.7, 1.3, 0.7 }, .{ 2.1, 8.9, 1.1 }, .{ 3.3, 2.9, 7.7 } };
    for ([_]f64{ 1e5, 1e6, 4e6 }) |far| for ([_]f64{ 10, 1000 }) |factor| for (0..3) |axis| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{e} out, {d} times along {d}: {f}\n", .{ far, factor, axis, diag });
        const away: Vec3 = .{ far, -0.7 * far, 0.3 * far };
        var solid = try hull_mod.hull(testing.allocator, tol, &corners, &diag);
        defer solid.deinit();
        const volume = (try mass.mass(&solid, .{}, &diag)).volume;
        for ([_]Affine{ .translate(away), .rotateAbout(away, vec.normalized(.{ 0.6, 0, 0.8 }).?, 1.1), .translate(vec.neg(away)) }) |move| {
            const moved = try transform.transform(testing.allocator, &solid, &move, .{}, &diag);
            solid.deinit();
            solid = moved;
        }
        var by: Vec3 = @splat(1);
        by[axis] = factor;
        var out = try transform.transform(testing.allocator, &solid, &Affine.scaleBy(by), .{}, &diag);
        defer out.deinit();
        try testing.expectApproxEqRel(factor * volume, (try mass.mass(&out, .{}, &diag)).volume, 1e-7);
    };
}

test "transform: a prism on a spline, moved far out, turned there and brought back, is stretched, the spline's own ends put on its corners (vertex_off_curve: no parameter lies past a spline's end)" {
    // Weighted alike, so that its ends are rounded apart from the corners at each move
    var curve: [4]vec.Vec4 = undefined;
    for (&curve, [_]Vec3{ .{ 3, 0, 0 }, .{ 3.5, 2, 0 }, .{ 3.7, 4, 0 }, .{ 3.2, 6, 0 } }) |*q, p| q.* = vec.weighted(p, 0.7);
    const knots = [_]f64{ 0, 0, 0, 0, 1, 1, 1, 1 };
    for ([_]f64{ 1e5, 1e6, 4e6 }) |far| for ([_]f64{ 10, 1000 }) |factor| for (0..3) |axis| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("{e} out, {d} times along {d}: {f}\n", .{ far, factor, axis, diag });
        var b = try primitives.Builder.init(testing.allocator, tol, .sheet, &diag);
        defer b.deinit();
        const p = vec.project4(curve[0]);
        const q = vec.project4(curve[3]);
        const spline = try b.body.geometry.addNurbsCurve(testing.allocator, .{ .degree = 3, .knots = &knots, .points = &curve });
        const back = try b.line(q, p);
        const line = b.body.geometry.curve(back).line;
        const ends = [2]types.VertexIndex{ try b.vertex(p), try b.vertex(q) };
        const edges = [_]sew.EdgeSpec{
            .{ .start = ends[0], .end = ends[1], .curve = spline, .t0 = 0, .t1 = 1, .forward = true },
            .{ .start = ends[1], .end = ends[0], .curve = back, .t0 = @min(line.project(p), line.project(q)), .t1 = @max(line.project(p), line.project(q)), .forward = line.project(q) < line.project(p) },
        };
        const plane = try b.plane(geometry.Frame.world, &.{});
        var sheet = try b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ 0, -1 }, .max = .{ 6, 7 } } }}, .sheet);
        defer sheet.deinit();
        var solid = try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 2 }, .{}, &diag);
        defer solid.deinit();
        const volume = (try mass.mass(&solid, .{}, &diag)).volume;
        const away: Vec3 = .{ far, -0.7 * far, 0.3 * far };
        for ([_]Affine{ .translate(away), .rotateAbout(away, vec.normalized(.{ 0.6, 0, 0.8 }).?, 1.1), .translate(vec.neg(away)) }) |move| {
            const moved = try transform.transform(testing.allocator, &solid, &move, .{}, &diag);
            solid.deinit();
            solid = moved;
        }
        var by: Vec3 = @splat(1);
        by[axis] = factor;
        var out = try transform.transform(testing.allocator, &solid, &Affine.scaleBy(by), .{}, &diag);
        defer out.deinit();
        try testing.expectApproxEqRel(factor * volume, (try mass.mass(&out, .{}, &diag)).volume, 1e-7);
    };
}

test "transform: a prism on an S-shaped cubic, straight up or aslant, stretched up to 30 times (a point of its side found another as far off as the solid is wide, refused edge_off_surface)" {
    const points = [_]vec.Vec4{ .{ 3, 0, 0, 1 }, .{ 5, 2, 0, 1 }, .{ 1, 4, 0, 1 }, .{ 2.5, 6, 0, 1 } };
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    var b = try primitives.Builder.init(testing.allocator, tol, .sheet, &diag);
    defer b.deinit();
    const spline = try b.body.geometry.addNurbsCurve(testing.allocator, .{ .degree = 3, .knots = &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, .points = &points });
    const v = [3]types.VertexIndex{ try b.vertex(.{ 3, 0, 0 }), try b.vertex(.{ 2.5, 6, 0 }), try b.vertex(vec.ZERO3) };
    const edges = [_]sew.EdgeSpec{ .{ .start = v[0], .end = v[1], .curve = spline, .t0 = 0, .t1 = 1 }, try b.straight(v[1], v[2]), try b.straight(v[2], v[0]) };
    const plane = try b.plane(geometry.Frame.world, &.{});
    var sheet = try b.finish(&.{.{ .surface = plane, .loops = &.{.{ .edges = &edges }}, .uv_box = .{ .min = .{ -1, -1 }, .max = .{ 6, 7 } } }}, .sheet);
    defer sheet.deinit();
    // By Green's theorem on the Bézier curve and the lines back
    const area = 9.75;
    for ([_]Vec3{ .{ 0, 0, 2 }, .{ 1, 0, 2 }, .{ 1, 1, 1 } }) |direction| for ([_]f64{ 1, 3, 10, 30 }) |factor| {
        var solid = try sweep.extrude(testing.allocator, &sheet, direction, .{}, &diag);
        defer solid.deinit();
        var out = try transform.transform(testing.allocator, &solid, &Affine.scaleBy(.{ factor, 1, 1 }), .{}, &diag);
        defer out.deinit();
        try testing.expectApproxEqRel(area * direction[2] * factor, (try mass.mass(&out, .{}, &diag)).volume, 1e-9);
    };
}

test "transform: a box less a hull, an edge lifted off a face and leaning on it, is as sound stretched as it was, the edge's record of its lift measured where its ends are now" {
    // A stretch leaves a corner off its edge's line another foot on it, along the line and off the
    // face where the line leans on it: by the old range the record fell 2 % short of what the
    // checker measured, `edge_off_surface` (find qm)
    for (LEANT_CUTS, 0..) |cut, n| for (test_moves.MIRRORS, 0..) |mirror, m| {
        var diag = Diagnostics.init(testing.allocator);
        defer diag.deinit();
        errdefer std.debug.print("cut {d}, mirror {d}: {f}\n", .{ n, m, diag });
        const held = Tolerance.fromZone(LEANT_ZONE);
        var corners: [6]Vec3 = undefined;
        for ([_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 0, 1, 0 } }, corners[0..4]) |p, *q| q.* = p;
        for (cut.top, corners[4..][0..cut.top.len]) |p, *q| q.* = p;
        var drawn = try hull_mod.hull(testing.allocator, held, corners[0 .. 4 + cut.top.len], &diag);
        defer drawn.deinit();
        var tool = try transform.transform(testing.allocator, &drawn, &Affine.translate(cut.at).compose(&Affine.rotate(vec.Z3, cut.turn)), .{}, &diag);
        defer tool.deinit();
        var box = try primitives.box(testing.allocator, held, 1, 1, 1, false, &diag);
        defer box.deinit();
        var less = try pipeline.boolean(testing.allocator, &box, &tool, .difference, .{}, &diag, null);
        defer less.deinit();
        var solid = try transform.transform(testing.allocator, &less, &mirror, .{}, &diag);
        defer solid.deinit();
        for (LEANT_STRETCHES) |by| {
            errdefer std.debug.print("stretched {d}\n", .{by});
            var stretched = try transform.transform(testing.allocator, &solid, &Affine.scaleBy(.{ by, 1, 1 }), .{}, &diag);
            defer stretched.deinit();
            try expectValid(&stretched);
        }
    };
}

test "transform: a similarity keeps what a body says of its edges: how far they lie off their faces, times its factor, and the ranges of those on no line" {
    var diag = Diagnostics.init(testing.allocator);
    defer diag.deinit();
    // Two squares whose bottoms lie half a zone apart on one line of their sheet, and a disc
    const off = 0.5 * tol.zone;
    const E = primitives.OutlineEdge;
    const low = [_]E{ .{ .a = .{ 1, 0 }, .b = .{ 2, 0 } }, .{ .a = .{ 2, 0 }, .b = .{ 2, 1 } }, .{ .a = .{ 2, 1 }, .b = .{ 1, 1 } }, .{ .a = .{ 1, 1 }, .b = .{ 1, 0 } } };
    const up = [_]E{ .{ .a = .{ 3, off }, .b = .{ 4, off } }, .{ .a = .{ 4, off }, .b = .{ 4, 1 } }, .{ .a = .{ 4, 1 }, .b = .{ 3, 1 } }, .{ .a = .{ 3, 1 }, .b = .{ 3, off } } };
    const round: primitives.OutlineArc = .{ .c = .{ 7, 0 }, .r = 1, .ccw = true };
    const disc = [_]E{ .{ .a = .{ 8, 0 }, .b = .{ 6, 0 }, .arc = round }, .{ .a = .{ 6, 0 }, .b = .{ 8, 0 }, .arc = round } };
    var sheet = try primitives.outlines(testing.allocator, tol, &.{ &low, &up, &disc }, &diag);
    defer sheet.deinit();
    for ([_]bool{ false, true }) |solid| {
        var body = if (solid) try sweep.extrude(testing.allocator, &sheet, .{ 0, 0, 1 }, .{}, &diag) else try transform.transform(testing.allocator, &sheet, &Affine.identity, .{}, &diag);
        defer body.deinit();
        const turn = Affine.rotate(vec.normalized(.{ 0.2, 0.4, 0.7 }).?, 0.9);
        for ([_]Affine{ turn, Affine.translate(.{ 3, -7, 2 }).compose(&turn), Affine.scaleBy(@splat(2)), Affine.scaleBy(@splat(0.125)) }, [_]f64{ 1, 1, 2, 0.125 }) |map, factor| {
            var moved = try transform.transform(testing.allocator, &body, &map, .{}, &diag);
            defer moved.deinit();
            for (body.edges.items, moved.edges.items) |was, is| {
                try testing.expectApproxEqRel(was.off_face * factor, is.off_face, 1e-9);
                if (was.curve.kind != .line) try testing.expectEqual([2]f64{ was.t0, was.t1 }, [2]f64{ is.t0, is.t1 });
            }
        }
    }
}
