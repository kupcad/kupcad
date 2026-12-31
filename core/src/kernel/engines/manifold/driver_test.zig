const std = @import("std");
const testing = std.testing;
const driver = @import("driver.zig");
const manifold = @import("../../../bindings/manifold.zig");
const geom = @import("../../../core/geometry_handle.zig");

test "Manifold Driver: cube generates exact volume and surface area" {
    // 10x10x10 cube
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    const vol = driver.driver.volumeFn(handle);
    const sa = driver.driver.surfaceAreaFn(handle);

    // Volume = 10^3 = 1000
    try testing.expectApproxEqAbs(@as(f64, 1000.0), vol, 1e-5);
    // Surface Area = 6 faces * (10*10) = 600
    try testing.expectApproxEqAbs(@as(f64, 600.0), sa, 1e-5);
}

test "Manifold Driver: cylinder generates valid geometry" {
    // Generate a cylinder with r=5, h=10. Volume = pi * r^2 * h = ~785.4
    const handle = driver.driver.cylinderFn(&.{}, 5.0, 5.0, 10.0, true, 0) orelse return error.CylFailed;
    defer driver.driver.destructFn(handle);

    const vol = driver.driver.volumeFn(handle);
    try testing.expect(vol > 780.0 and vol < 790.0);
}

test "Manifold Driver: sphere generates valid geometry" {
    const handle = driver.driver.sphereFn(&.{}, 5.0, 0) orelse return error.SphereFailed;
    defer driver.driver.destructFn(handle);

    const vol = driver.driver.volumeFn(handle);
    // Tessellated sphere volume is slightly less than ideal 523.6mm³
    try testing.expect(vol > 450.0 and vol < 525.0);
}

test "Manifold Driver: extrude creates 3D solid from 2D profile" {
    // 1. Create a 10x10 2D square
    const sq = driver.driver.squareFn(&.{}, 10.0, 10.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(sq);

    // 2. Extrude by 10 units (creates a 10x10x10 cube equivalent)
    const ext = driver.driver.extrudeFn(sq, 10.0, 0, 0.0, 1.0, 1.0) orelse return error.ExtrudeFailed;
    defer driver.driver.destructFn(ext);

    // 3. Verify volume matches a 10x10x10 cube
    const vol = driver.driver.volumeFn(ext);
    try testing.expectApproxEqAbs(@as(f64, 1000.0), vol, 1e-5);
}

test "Manifold Driver: mirror reflects geometry correctly across plane" {
    const c = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c);

    // Shift to X = +10. (Bounds are now X: [5, 15])
    const translated = driver.driver.translateFn(c, 10.0, 0.0, 0.0) orelse return error.TransFailed;
    defer driver.driver.destructFn(translated);

    // Mirror across the X=0 plane (Normal: [1, 0, 0])
    const mirrored = driver.driver.mirrorFn(translated, 1.0, 0.0, 0.0) orelse return error.MirrorFailed;
    defer driver.driver.destructFn(mirrored);

    const bbox = driver.driver.boundingBoxFn(mirrored) orelse return error.BBoxFailed;

    // Mirrored bounds should strictly lie on the negative X axis
    try testing.expectApproxEqAbs(@as(f64, -15.0), bbox.min[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, -5.0), bbox.max[0], 1e-5);
}

test "Manifold Driver: rayCast finds intersections and distance correctly" {
    const c = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c);

    // Cast a ray starting at Z=10 straight down to Z=-10 through the center [0,0]
    const hits = driver.driver.rayCastFn(testing.allocator, c, .{ 0.0, 0.0, 10.0 }, .{ 0.0, 0.0, -10.0 }) orelse return error.RayFailed;
    defer testing.allocator.free(hits);

    try testing.expect(hits.len > 0);

    // The cube's top face is at Z=5.
    // Distance from [0,0,10] to [0,0,5] is 5.0 units.
    try testing.expectApproxEqAbs(@as(f64, 5.0), hits[0].distance, 1e-5);

    // Hit normal should point strictly +Z
    try testing.expectApproxEqAbs(@as(f64, 0.0), hits[0].normal[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 0.0), hits[0].normal[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 1.0), hits[0].normal[2], 1e-5);
}

test "Manifold Driver: rayCast tells where the ray goes into the solid from where it comes out" {
    const c = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c);

    // Down through the cube: in at the top, out at the bottom
    const through = driver.driver.rayCastFn(testing.allocator, c, .{ 0.0, 0.0, 10.0 }, .{ 0.0, 0.0, -10.0 }) orelse return error.RayFailed;
    defer testing.allocator.free(through);
    try testing.expectEqual(2, through.len);
    try testing.expectEqual(1, through[0].crossing);
    try testing.expectEqual(-1, through[1].crossing);
    try testing.expectApproxEqAbs(@as(f64, 15.0), through[1].distance, 1e-5);
    try testing.expectApproxEqAbs(@as(f64, -1.0), through[1].normal[2], 1e-5);

    // From inside, only the way out
    const out = driver.driver.rayCastFn(testing.allocator, c, .{ 0.0, 0.0, 0.0 }, .{ 0.0, 0.0, 10.0 }) orelse return error.RayFailed;
    defer testing.allocator.free(out);
    try testing.expectEqual(1, out.len);
    try testing.expectEqual(-1, out[0].crossing);

    // Touching the corner at [5, 5, 5] from outside: a way in and a way out at the same
    // distance, which cancel
    const touch = driver.driver.rayCastFn(testing.allocator, c, .{ 0.0, 0.0, 10.0 }, .{ 10.0, 10.0, 0.0 }) orelse return error.RayFailed;
    defer testing.allocator.free(touch);
    try testing.expectEqual(2, touch.len);
    try testing.expectApproxEqAbs(touch[0].distance, touch[1].distance, 1e-9);
    try testing.expectEqual(0, touch[0].crossing + touch[1].crossing);
}

test "Manifold Driver: minGap accurately calculates shortest distance between solids" {
    const c1 = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c1);

    const c2_base = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c2_base);

    // Translate c2 so its minimum X is at 15.0 (c1 max X is at 5.0)
    const c2 = driver.driver.translateFn(c2_base, 20.0, 0.0, 0.0) orelse return error.TransFailed;
    defer driver.driver.destructFn(c2);

    const gap = driver.driver.minGapFn(c1, c2, 100.0);

    // The exact gap should be 15.0 - 5.0 = 10.0
    try testing.expectApproxEqAbs(@as(f64, 10.0), gap, 1e-5);
}

test "Manifold Driver: getMesh securely extracts flat vertex arrays" {
    const c = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c);

    const mesh = driver.driver.getMeshFn(testing.allocator, c) orelse return error.MeshFailed;
    defer {
        testing.allocator.free(mesh.vert_props);
        testing.allocator.free(mesh.tri_verts);
    }

    // A standard triangulated cube must have exactly 12 triangles (36 indices)
    try testing.expectEqual(@as(usize, 36), mesh.tri_verts.len);

    // Must contain at least x, y, z properties
    try testing.expect(mesh.num_prop >= 3);
}

test "Manifold Driver: translate updates bounding box correctly" {
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    const translated = driver.driver.translateFn(handle, 5.0, 10.0, 15.0) orelse return error.TranslateFailed;
    defer driver.driver.destructFn(translated);

    const bbox = driver.driver.boundingBoxFn(translated) orelse return error.BBoxFailed;

    // Original centered 10x10x10 bounds: min [-5, -5, -5], max [5, 5, 5]
    // Translated by [5, 10, 15]
    // Expected min: [0, 5, 10], Expected max: [10, 15, 20]
    try testing.expectApproxEqAbs(@as(f64, 0.0), bbox.min[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 5.0), bbox.min[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 10.0), bbox.min[2], 1e-5);

    try testing.expectApproxEqAbs(@as(f64, 10.0), bbox.max[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 15.0), bbox.max[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 20.0), bbox.max[2], 1e-5);
}

test "Manifold Driver: boolean difference calculates correct subtracted volume" {
    const c1 = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c1);

    const c2 = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c2);

    // Shift c2 exactly halfway out of c1 on the X axis
    const translated_c2 = driver.driver.translateFn(c2, 5.0, 0.0, 0.0) orelse return error.TranslateFailed;
    defer driver.driver.destructFn(translated_c2);

    // Subtract translated_c2 from c1
    const diff = driver.driver.booleanFn(c1, translated_c2, .difference_op) orelse return error.BoolFailed;
    defer driver.driver.destructFn(diff);

    // Initial volume is 1000.
    // They intersect by exactly half (5 * 10 * 10 = 500).
    // Remaining volume should be exactly 500.
    const vol = driver.driver.volumeFn(diff);
    try testing.expectApproxEqAbs(@as(f64, 500.0), vol, 1e-5);
}

test "Manifold Driver: containsPoint counts a point within the tolerance of the surface, the solid closed" {
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);
    const config = @import("../../../core/engine_config.zig").EngineConfig{ .tolerance = 1e-3 };
    const cases = [_]struct { pt: [3]f64, inside: bool }{
        .{ .pt = .{ 0, 0, 0 }, .inside = true }, // dead centre
        .{ .pt = .{ 4.9, 4.9, 4.9 }, .inside = true },
        .{ .pt = .{ 5, 0, 0 }, .inside = true }, // on a face
        .{ .pt = .{ 5, 5, 5 }, .inside = true }, // on a corner
        .{ .pt = .{ 5.0005, 0, 0 }, .inside = true }, // within the tolerance outside it
        .{ .pt = .{ 5.002, 0, 0 }, .inside = false },
        .{ .pt = .{ 10, 10, 10 }, .inside = false },
        .{ .pt = .{ -6, 0, 0 }, .inside = false },
    };
    for (cases) |case| {
        errdefer std.debug.print("point {any}\n", .{case.pt});
        try testing.expectEqual(@as(?bool, case.inside), driver.driver.containsPointFn(testing.allocator, handle, &config, case.pt));
    }
}

test "Manifold Driver: scale modifies geometry and volume non-uniformly" {
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    // Scale X by 2, Y by 3, Z by 0.5
    const scaled = driver.driver.scaleFn(handle, 2.0, 3.0, 0.5) orelse return error.ScaleFailed;
    defer driver.driver.destructFn(scaled);

    const bbox = driver.driver.boundingBoxFn(scaled) orelse return error.BBoxFailed;

    // Expected dimensions: X=20, Y=30, Z=5
    try testing.expectApproxEqAbs(@as(f64, 20.0), bbox.max[0] - bbox.min[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 30.0), bbox.max[1] - bbox.min[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 5.0), bbox.max[2] - bbox.min[2], 1e-5);

    // Volume should scale by the product of the axes (2 * 3 * 0.5 = 3) -> 1000 * 3 = 3000
    const vol = driver.driver.volumeFn(scaled);
    try testing.expectApproxEqAbs(@as(f64, 3000.0), vol, 1e-5);
}

test "Manifold Driver: queryFaces extracts exact centroid and normal for Top face" {
    // Create a 10x10x10 cube, centered at the origin
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    // Query the "Top" face (Direction: [0, 0, 1]) with a standard tolerance
    const faces = driver.driver.queryFacesFn(testing.allocator, handle, .{ 0.0, 0.0, 1.0 }, 1e-5) orelse return error.QueryFailed;
    defer testing.allocator.free(faces);

    try testing.expectEqual(@as(usize, 1), faces.len);

    // Verify Normal remains exactly +Z
    try testing.expectEqual(@as(f64, 0.0), faces[0].normal[0]);
    try testing.expectEqual(@as(f64, 0.0), faces[0].normal[1]);
    try testing.expectEqual(@as(f64, 1.0), faces[0].normal[2]);

    // Verify Centroid is perfectly centered at the Z bounding box extremum (Z = 5.0)
    try testing.expectApproxEqAbs(@as(f64, 0.0), faces[0].centroid[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 0.0), faces[0].centroid[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 5.0), faces[0].centroid[2], 1e-5);
}

test "Manifold Driver: queryFaces extracts exact centroid for uncentered Right face" {
    // Create an off-center 20x10x10 cube (origin at 0,0,0 stretching into +X,+Y,+Z)
    const handle = driver.driver.cubeFn(&.{}, 20.0, 10.0, 10.0, false) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    // Query the "Right" face (Direction: [1, 0, 0])
    const faces = driver.driver.queryFacesFn(testing.allocator, handle, .{ 1.0, 0.0, 0.0 }, 1e-5) orelse return error.QueryFailed;
    defer testing.allocator.free(faces);

    try testing.expectEqual(@as(usize, 1), faces.len);

    // 3. Verify Normal is exactly +X
    try testing.expectEqual(@as(f64, 1.0), faces[0].normal[0]);
    try testing.expectEqual(@as(f64, 0.0), faces[0].normal[1]);
    try testing.expectEqual(@as(f64, 0.0), faces[0].normal[2]);

    // 4. Verify Centroid matches the exact uncentered bounding box logic.
    // The right face should be exactly at X = 20.0, with Y and Z midpoints at 5.0!
    try testing.expectApproxEqAbs(@as(f64, 20.0), faces[0].centroid[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 5.0), faces[0].centroid[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 5.0), faces[0].centroid[2], 1e-5);
}

test "Manifold Driver: rotate rotates geometry around origin" {
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    const translated = driver.driver.translateFn(handle, 10.0, 0.0, 0.0) orelse return error.TransFailed;
    defer driver.driver.destructFn(translated);

    // Rotate 90 degrees around Z axis. Point [10, 0, 0] should become [0, 10, 0]
    const rotated = driver.driver.rotateFn(translated, 0.0, 0.0, 90.0) orelse return error.RotFailed;
    defer driver.driver.destructFn(rotated);

    const bbox = driver.driver.boundingBoxFn(rotated) orelse return error.BBoxFailed;

    // Y should now hold the offset (10.0), and X should be centered
    try testing.expectApproxEqAbs(@as(f64, 5.0), bbox.min[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 15.0), bbox.max[1], 1e-5);
}

test "Manifold Driver: trimByPlane cuts solid exactly in half" {
    // 10x10x10 cube from [-5, -5, -5] to [5, 5, 5]
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    // Normal [0, 0, 1] at offset 0 retains Z >= 0
    const trimmed = driver.driver.trimByPlaneFn(handle, 0.0, 0.0, 1.0, 0.0) orelse return error.TrimFailed;
    defer driver.driver.destructFn(trimmed);

    // Volume is exactly half (500)
    const vol = driver.driver.volumeFn(trimmed);
    try testing.expectApproxEqAbs(@as(f64, 500.0), vol, 1e-5);

    // Min Z becomes 0.0, while Max Z stays at 5.0
    const bbox = driver.driver.boundingBoxFn(trimmed) orelse return error.BBoxFailed;
    try testing.expectApproxEqAbs(@as(f64, 0.0), bbox.min[2], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 5.0), bbox.max[2], 1e-5);
}

test "Manifold Driver: hull wraps disjoint geometry securely" {
    const s1 = driver.driver.sphereFn(&.{}, 5.0, 0) orelse return error.SphereFailed;
    defer driver.driver.destructFn(s1);

    const s2_base = driver.driver.sphereFn(&.{}, 5.0, 0) orelse return error.SphereFailed;
    defer driver.driver.destructFn(s2_base);

    const s2 = driver.driver.translateFn(s2_base, 20.0, 0.0, 0.0) orelse return error.TransFailed;
    defer driver.driver.destructFn(s2);

    const unioned = driver.driver.booleanFn(s1, s2, .union_op) orelse return error.BoolFailed;
    defer driver.driver.destructFn(unioned);

    // Hull the two disconnected spheres (creates a capsule-like pill shape)
    const hulled = driver.driver.hullFn(unioned) orelse return error.HullFailed;
    defer driver.driver.destructFn(hulled);

    const bbox = driver.driver.boundingBoxFn(hulled) orelse return error.BBoxFailed;

    // X bounds should span from -5 to 25
    try testing.expectApproxEqAbs(@as(f64, -5.0), bbox.min[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f64, 25.0), bbox.max[0], 1e-5);

    // Volume should be significantly greater than just the two spheres
    const union_vol = driver.driver.volumeFn(unioned);
    const hull_vol = driver.driver.volumeFn(hulled);
    try testing.expect(hull_vol > union_vol);
}

test "Manifold Driver: revolve sweeps 2D profile into 3D shape" {
    const sq = driver.driver.squareFn(&.{}, 10.0, 10.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(sq);

    // Translate the square 20 units away from origin
    const mat = [6]f64{ 1.0, 0.0, 0.0, 1.0, 20.0, 0.0 };
    const translated_sq = driver.driver.crossSectionTransformFn(sq, mat) orelse return error.CSTransFailed;
    defer driver.driver.destructCrossSectionFn(translated_sq);

    // Revolve it 360 degrees (creating a square-profile ring/torus)
    const revolved = driver.driver.revolveFn(translated_sq, 0, 360.0) orelse return error.RevFailed;
    defer driver.driver.destructFn(revolved);

    const vol = driver.driver.volumeFn(revolved);
    try testing.expect(vol > 0.0);

    // Bounding box should span symmetrically from roughly -25 to +25 on X and Y
    const bbox = driver.driver.boundingBoxFn(revolved) orelse return error.BBoxFailed;
    try testing.expect(bbox.min[0] < -20.0);
    try testing.expect(bbox.max[0] > 20.0);
}

test "Manifold Driver: slice extracts 2D cross section from 3D geometry" {
    const handle = driver.driver.cubeFn(&.{}, 10.0, 10.0, 10.0, true) orelse return error.CubeFailed;
    defer driver.driver.destructFn(handle);

    // Slice the cube directly through the middle (Z=0)
    const cs = driver.driver.sliceFn(handle, 0.0) orelse return error.SliceFailed;
    defer driver.driver.destructCrossSectionFn(cs);

    // Offset the 2D cross section inward by 1 unit
    const offset_cs = driver.driver.offsetFn(cs, -1.0, 1, 8, 2) orelse return error.OffsetFailed;
    defer driver.driver.destructCrossSectionFn(offset_cs);

    // Extrude the offset slice back into 3D to check it
    const ext = driver.driver.extrudeFn(offset_cs, 5.0, 0, 0.0, 1.0, 1.0) orelse return error.ExtrudeFailed;
    defer driver.driver.destructFn(ext);

    // Original cube slice was 10x10. Offset by -1 makes it 8x8.
    // 8 * 8 * 5 = 320 volume.
    const vol = driver.driver.volumeFn(ext);
    try testing.expectApproxEqAbs(@as(f64, 320.0), vol, 1e-5);
}

test "Manifold Driver: simplify reduces coplanar triangle count on sliced meshes" {
    // Create a 10x10 2D square
    const sq = driver.driver.squareFn(&.{}, 10.0, 10.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(sq);

    // Extrude by 10 units with 10 height slices (generates multi-segmented coplanar side walls)
    const ext = driver.driver.extrudeFn(sq, 10.0, 10, 0.0, 1.0, 1.0) orelse return error.ExtrudeFailed;
    defer driver.driver.destructFn(ext);

    const unsimplified_mesh = driver.driver.getMeshFn(testing.allocator, ext) orelse return error.MeshFailed;
    defer {
        testing.allocator.free(unsimplified_mesh.vert_props);
        testing.allocator.free(unsimplified_mesh.tri_verts);
    }

    // Apply coplanar simplification directly through the driver interface
    const simplified = driver.driver.simplifyFn(ext, 1e-5) orelse return error.SimplifyFailed;
    defer driver.driver.destructFn(simplified);
    // Single-owner rule: always a new handle, never the input.
    try testing.expect(simplified.ptr != ext.ptr);

    const simplified_mesh = driver.driver.getMeshFn(testing.allocator, simplified) orelse return error.MeshFailed;
    defer {
        testing.allocator.free(simplified_mesh.vert_props);
        testing.allocator.free(simplified_mesh.tri_verts);
    }

    // The multi-slice mesh should contain more triangle indices than the simplified box mesh
    try testing.expect(unsimplified_mesh.tri_verts.len > simplified_mesh.tri_verts.len);
}

test "Manifold Driver: crossSectionArea and crossSectionBounds evaluate 2D profile metrics" {
    // Create a 10x20 centered square
    const sq = driver.driver.squareFn(&.{}, 10.0, 20.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(sq);

    const area = driver.driver.crossSectionAreaFn(sq);
    const bounds = driver.driver.crossSectionBoundsFn(sq).?;

    // Area = 10 * 20 = 200
    try testing.expectApproxEqAbs(@as(f64, 200.0), area, 1e-4);

    // Centered 10x20 bounds: Min [-5, -10], Max [5, 10]
    try testing.expectApproxEqAbs(@as(f64, -5.0), bounds.min[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f64, -10.0), bounds.min[1], 1e-4);
    try testing.expectApproxEqAbs(@as(f64, 5.0), bounds.max[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f64, 10.0), bounds.max[1], 1e-4);
}

test "Manifold Driver: crossSectionArea calculates circle area" {
    // Circle with radius 5. Area = pi * 5^2 = ~78.5398
    const circ = driver.driver.circleFn(&.{}, 5.0, 32) orelse return error.CircFailed;
    defer driver.driver.destructCrossSectionFn(circ);

    const area = driver.driver.crossSectionAreaFn(circ);
    try testing.expect(area > 78.0 and area < 79.0);
}

test "Manifold Driver: polygonsEvenOdd survives partial allocation failure" {
    const tri = [_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } };
    const contours = [_][]const [2]f64{ &tri, &tri, &tri };

    // Fail each allocation in turn; freeing uninitialized slots used to crash.
    var fail_index: usize = 0;
    while (fail_index < 4) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        if (driver.driver.polygonsEvenOddFn(&.{}, failing.allocator(), &contours)) |cs| driver.driver.destructCrossSectionFn(cs);
    }
}

test "Manifold Driver: problem reports why a mesh is invalid, and nothing for a valid solid" {
    // Manifold flags bad input through a status, not a null pointer; nothing read it before,
    // so a non-manifold polyhedron became an empty mesh and later a bare "NoGeometry".
    const cube = driver.driver.cubeFn(&.{}, 10, 10, 10, false) orelse return error.KernelFailed;
    defer driver.driver.destructFn(cube);
    try std.testing.expect(driver.driver.problemFn(cube) == null);

    const pts = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    // The last face is wound the same way as its neighbour, so two edges are shared inconsistently.
    const faces = [_][3]u32{ .{ 0, 1, 2 }, .{ 0, 3, 1 }, .{ 0, 2, 3 }, .{ 1, 2, 3 } };
    const bad = driver.driver.polyhedronFn(&.{}, std.testing.allocator, &pts, &faces) orelse return error.KernelFailed;
    defer driver.driver.destructFn(bad);
    const reason = driver.driver.problemFn(bad) orelse return error.ExpectedProblem;
    try std.testing.expect(std.mem.find(u8, reason, "not a closed manifold") != null);
}

test "Manifold Driver: a sketch's area counts its holes, and its bounds follow it off the origin" {
    // Both are read from the sketch itself; they used to come from a throwaway extrusion.
    const outer = driver.driver.squareFn(&.{}, 10.0, 10.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(outer);
    const hole = driver.driver.squareFn(&.{}, 4.0, 4.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(hole);
    const ring = driver.driver.crossSectionBooleanFn(outer, hole, .difference_op) orelse return error.Failed;
    defer driver.driver.destructCrossSectionFn(ring);
    try testing.expectApproxEqAbs(@as(f64, 84.0), driver.driver.crossSectionAreaFn(ring), 1e-9);

    const moved = driver.driver.crossSectionTransformFn(ring, .{ 1, 0, 0, 1, 20, -3 }) orelse return error.Failed;
    defer driver.driver.destructCrossSectionFn(moved);
    const b = driver.driver.crossSectionBoundsFn(moved).?;
    try testing.expectEqual([2]f64{ 15, -8 }, b.min);
    try testing.expectEqual([2]f64{ 25, 2 }, b.max);
}

test "Manifold Driver: a sketch's contours are its outlines, outer ones counter-clockwise and holes clockwise" {
    const outer = driver.driver.squareFn(&.{}, 10.0, 10.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(outer);
    const hole = driver.driver.squareFn(&.{}, 4.0, 4.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(hole);
    const ring = driver.driver.crossSectionBooleanFn(outer, hole, .difference_op) orelse return error.Failed;
    defer driver.driver.destructCrossSectionFn(ring);

    const contours = driver.driver.crossSectionContoursFn(ring, testing.allocator) orelse return error.Failed;
    defer contours.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), contours.count());
    try testing.expectEqual(@as(usize, 8), contours.points.len);
    var outer_area: f64 = 0;
    var hole_area: f64 = 0;
    for (0..contours.count()) |ci| {
        const contour = contours.contour(ci);
        try testing.expectEqual(@as(usize, 4), contour.len);
        // The shoelace formula: positive counter-clockwise
        var twice: f64 = 0;
        for (contour, 0..) |p, i| {
            const q = contour[(i + 1) % contour.len];
            twice += p[0] * q[1] - q[0] * p[1];
        }
        if (twice > 0) outer_area = twice / 2 else hole_area = twice / 2;
    }
    try testing.expectApproxEqAbs(@as(f64, 100), outer_area, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, -16), hole_area, 1e-9);

    // An empty sketch has none
    const nothing = driver.driver.crossSectionBooleanFn(outer, outer, .difference_op) orelse return error.Failed;
    defer driver.driver.destructCrossSectionFn(nothing);
    const none = driver.driver.crossSectionContoursFn(nothing, testing.allocator) orelse return error.Failed;
    defer none.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), none.count());
}

test "Manifold Driver: an empty cross-section has no bounds" {
    // Manifold's box of nothing is inverted and infinite, which was passed on as a bbox.
    const sq = driver.driver.squareFn(&.{}, 4.0, 4.0, true) orelse return error.SqFailed;
    defer driver.driver.destructCrossSectionFn(sq);
    const nothing = driver.driver.crossSectionBooleanFn(sq, sq, .difference_op) orelse return error.Failed;
    defer driver.driver.destructCrossSectionFn(nothing);
    try testing.expect(driver.driver.crossSectionBoundsFn(nothing) == null);
}

test "Manifold Driver: the C++ keeps its asserts only in Debug builds" {
    // Release builds compiled Manifold with all its asserts: slower, and an internal check
    // that fails aborts the process.
    try testing.expectEqual(@import("builtin").mode == .debug, manifold.cppAssertsEnabled());
}

test "Manifold Driver: getMesh leaves nothing allocated when an allocation fails" {
    // The vertices used to leak when allocating the triangles failed.
    const c = driver.driver.cubeFn(&.{}, 1, 1, 1, false) orelse return error.CubeFailed;
    defer driver.driver.destructFn(c);
    var fail_index: usize = 0;
    while (fail_index < 2) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        try testing.expect(driver.driver.getMeshFn(failing.allocator(), c) == null);
    }
}

test "Manifold Driver: the empty solid's mesh is copied out as nothing, not from a null pointer" {
    // The C binding memcpy's from the vector's data pointer, null for an empty vector on
    // Linux; UBSan aborted the export of the empty Solid there.
    const e = driver.driver.emptyFn(&.{}) orelse return error.EmptyFailed;
    defer driver.driver.destructFn(e);
    const mesh = driver.driver.getMeshFn(testing.allocator, e) orelse return error.MeshFailed;
    defer testing.allocator.free(mesh.vert_props);
    defer testing.allocator.free(mesh.tri_verts);
    try testing.expectEqual(@as(usize, 0), mesh.vert_props.len);
    try testing.expectEqual(@as(usize, 0), mesh.tri_verts.len);
}

test "Manifold: what a mesh takes a vertex and a triangle, from Manifold's own types" {
    // The memory limit counts a solid by these (byteSizeFn). They are computed from
    // Manifold's types (bindings/manifold_sizes.cpp), so an update that resizes one moves
    // them by itself; pinned here so that it also fails this test: read the arrays that file
    // lists against vendor/manifold/src/impl.h again (one added or dropped isn't a size),
    // then set these to what it gives.
    const sizes = @import("../../../bindings/manifold.zig").sizes();
    // A position and a normal, three doubles each
    try std.testing.expectEqual(@as(usize, 48), sizes.vertex);
    // Three halfedges of three ints (36), a face normal (24), a TriRef (16), and the
    // collider's two boxes, two parents and pair of children (112)
    try std.testing.expectEqual(@as(usize, 188), sizes.triangle);
    try std.testing.expectEqual(@as(usize, 16), sizes.sketch_vertex);
    // The object's own size is the platform's (its maps and pointers): only that it is one
    try std.testing.expect(sizes.mesh >= 64 and sizes.mesh < 4096);

    // A cube: 8 vertices and 12 triangles, and nothing else
    const cube = driver.driver.cubeFn(&.{}, 2, 2, 2, false).?;
    defer driver.driver.destructFn(cube);
    try std.testing.expectEqual(sizes.mesh + 8 * sizes.vertex + 12 * sizes.triangle, driver.driver.byteSizeFn(cube));
    const square = driver.driver.squareFn(&.{}, 2, 2, false).?;
    defer driver.driver.destructCrossSectionFn(square);
    try std.testing.expectEqual(sizes.mesh + 4 * sizes.sketch_vertex, driver.driver.crossSectionByteSizeFn(square));
}

test "Manifold Driver: a sphere's vertices are counted before it is built, for an erosion's estimate" {
    // Shrinking a solid builds a Minkowski sum with a sphere inside the engine: its size is
    // checked against the vertex limit from this count, so it must be the sphere's own
    for ([_]i32{ 1, 3, 4, 5, 8, 12, 31, 32, 33, 64, 100 }) |segments| {
        const ball = driver.driver.sphereFn(&.{}, 2.0, segments) orelse return error.SphereFailed;
        defer driver.driver.destructFn(ball);
        try std.testing.expectEqual(driver.driver.numVertsFn(ball), driver.sphereVertices(segments));
    }
    // The same for a cylinder, a cone either way up and a circle, which the evaluator checks
    // before it builds one
    for ([_]i32{ 3, 4, 5, 8, 33, 100 }) |segments| {
        for ([_][2]f64{ .{ 2, 2 }, .{ 2, 1 }, .{ 2, 0 }, .{ 0, 2 } }) |r| {
            const round = driver.driver.cylinderFn(&.{}, r[0], r[1], 3.0, false, segments) orelse return error.CylinderFailed;
            defer driver.driver.destructFn(round);
            try std.testing.expectEqual(driver.driver.numVertsFn(round), driver.driver.cylinderVerticesFn(r[0], r[1], segments));
        }
        const disc = driver.driver.circleFn(&.{}, 2.0, segments) orelse return error.CircleFailed;
        defer driver.driver.destructCrossSectionFn(disc);
        try std.testing.expectEqual(driver.driver.crossSectionNumVertsFn(disc), driver.driver.circleVerticesFn(segments));
    }
    const cube = driver.driver.cubeFn(&.{}, 1, 1, 1, false) orelse return error.CubeFailed;
    defer driver.driver.destructFn(cube);
    // The cube's triangles and the box's around it, times the sphere's 18, twice over
    try std.testing.expectEqual(@as(usize, (12 + 12) * 18 * 2), driver.driver.erodeVerticesFn(cube, 8));
    // No count overflows: the largest segments a call could carry
    try std.testing.expect(driver.driver.erodeVerticesFn(cube, std.math.maxInt(i32) - 3) > 1 << 60);
}

test "Manifold Driver: every solid built from numbers carries the finest precision, whatever built it" {
    // Manifold 4 gives the shapes it builds float precision (1.2e-7 of their size), and a
    // boolean of two of them moved its vertices by that much: a swept rail's volume was off
    // in the sixth digit. An operation takes the finest precision among its operands, so
    // each shape built here has to carry it
    const d = driver.driver;
    const profile = d.squareFn(&.{}, 2.0, 2.0, false) orelse return error.KernelFailed;
    defer d.destructCrossSectionFn(profile);
    const top = d.squareFn(&.{}, 1.0, 1.0, false) orelse return error.KernelFailed;
    defer d.destructCrossSectionFn(top);
    const corners = [_][3]f64{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const faces = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 1, 3 }, .{ 1, 2, 3 }, .{ 0, 3, 2 } };

    const built = [_]?geom.GeometryHandle{
        d.cubeFn(&.{}, 1.0, 2.0, 3.0, false),
        d.cylinderFn(&.{}, 5.0, 5.0, 10.0, false, 16),
        d.sphereFn(&.{}, 5.0, 16),
        d.extrudeFn(profile, 10.0, 0, 0.0, 1.0, 1.0),
        d.revolveFn(profile, 16, 90.0),
        d.loftFn(testing.allocator, profile, top, 5.0),
        d.polyhedronFn(&.{}, testing.allocator, &corners, &faces),
    };
    defer for (built) |handle| if (handle) |h| d.destructFn(h);

    for (built) |handle| {
        const solid = handle orelse return error.KernelFailed;
        try testing.expect(d.volumeFn(solid) > 0);
        try testing.expectEqual(manifold.RELATIVE_PRECISION, manifold.precision(@ptrCast(@alignCast(solid.ptr))));
    }

    // And a boolean of two of them keeps it
    const sum = d.booleanFn(built[0].?, built[1].?, .union_op) orelse return error.KernelFailed;
    defer d.destructFn(sum);
    try testing.expectEqual(manifold.RELATIVE_PRECISION, manifold.precision(@ptrCast(@alignCast(sum.ptr))));
}
