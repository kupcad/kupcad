//! Zig bindings to Manifold's C API (manifoldc): the opaque types and `extern` declarations,
//! and wrappers such as `cube`, `boolean`, `extrude` and `rayCast` that take Zig slices and
//! bools in place of C pointers and ints. A function that returns a pointer returns a new
//! object the caller deletes (manifoldc 4: it allocates its results itself).

const std = @import("std");
const geom = @import("../core/geometry_handle.zig");

/// Manifold's own defaults (CircularQuality in its common.h), given with every count so a
/// count of 0 means what it meant before the count came in a struct.
const DEFAULT_MIN_ANGLE = 10.0;
const DEFAULT_MIN_EDGE_LENGTH = 1.0;
/// The finest relative precision Manifold takes (its kMinRelativePrecision): what counts as
/// coplanar or degenerate, times a shape's size. Manifold 4 builds its own shapes at
/// float precision (1.2e-7), which moved a boolean's vertices by that much of the model;
/// every shape built here is given this one, as Manifold 3 built them, and an operation on
/// several shapes takes the finest among them.
pub const RELATIVE_PRECISION = 1e-12;

pub const ManifoldObj = opaque {};
pub const ManifoldBox = opaque {};
pub const ManifoldMeshGL = opaque {};
pub const ManifoldMeshGL64 = opaque {};
pub const ManifoldCrossSection = opaque {};
pub const ManifoldPolygons = opaque {};
pub const ManifoldSimplePolygon = opaque {};
pub const ManifoldVecObj = opaque {};
pub const ManifoldCrossSectionVec = opaque {};

pub const OpType = enum(c_int) {
    add = 0,
    subtract = 1,
    intersect = 2,
};

pub const JoinType = enum(c_int) {
    square = 0,
    round = 1,
    miter = 2,
    bevel = 3,
};

/// manifoldc's ManifoldCircularQuality: how a circle is cut into segments. `segments` above
/// two is the count for a full turn; otherwise the fewer of what the least angle between
/// segments (degrees) and their least length give.
pub const CircularQuality = extern struct {
    segments: c_int,
    min_angle: f64 = DEFAULT_MIN_ANGLE,
    min_edge_length: f64 = DEFAULT_MIN_EDGE_LENGTH,
};

// Spatial math relies on 64-bit doubles (f64)
pub const ManifoldVec2 = extern struct { x: f64, y: f64 };
pub const ManifoldVec3 = extern struct { x: f64, y: f64, z: f64 };

/// Opaque in manifoldc: read through manifold_rect_min / manifold_rect_max.
pub const ManifoldRect = opaque {};

pub const ManifoldRayHitVec = opaque {};
pub const ManifoldRayHit = extern struct {
    original_id: u32,
    face_id: u32,
    distance: f64,
    position: ManifoldVec3,
    normal: ManifoldVec3,
    crossing: c_int,
};

extern fn manifold_delete_manifold(m: ?*ManifoldObj) void;
extern fn manifold_delete_box(b: ?*ManifoldBox) void;
extern fn manifold_delete_meshgl(m: ?*ManifoldMeshGL) void;
extern fn manifold_delete_cross_section(cs: ?*ManifoldCrossSection) void;
extern fn manifold_delete_polygons(p: ?*ManifoldPolygons) void;
extern fn manifold_polygons_length(ps: ?*ManifoldPolygons) usize;
extern fn manifold_polygons_simple_length(ps: ?*ManifoldPolygons, idx: usize) usize;
extern fn manifold_polygons_get_point(ps: ?*ManifoldPolygons, simple_idx: usize, pt_idx: usize) ManifoldVec2;
extern fn manifold_delete_manifold_vec(ms: ?*ManifoldVecObj) void;
extern fn manifold_manifold_vec_push_back(ms: ?*ManifoldVecObj, m: ?*ManifoldObj) void;
extern fn manifold_manifold_vec_length(ms: ?*ManifoldVecObj) usize;
extern fn manifold_manifold_vec_get(ms: ?*ManifoldVecObj, idx: usize) ?*ManifoldObj;

extern fn manifold_copy(m: ?*ManifoldObj) ?*ManifoldObj;
extern fn manifold_cross_section_copy(cs: ?*ManifoldCrossSection) ?*ManifoldCrossSection;

extern fn manifold_delete_rect(r: ?*ManifoldRect) void;
extern fn manifold_cube(x: f64, y: f64, z: f64, center: c_int) ?*ManifoldObj;
extern fn manifold_empty() ?*ManifoldObj;
extern fn manifold_with_precision(m: ?*ManifoldObj, relative_precision: f64) ?*ManifoldObj;
extern fn manifold_get_precision(m: ?*ManifoldObj) f64;
extern fn manifold_cross_section_empty() ?*ManifoldCrossSection;
extern fn manifold_cylinder(height: f64, radiusLow: f64, radiusHigh: f64, quality: ?*const CircularQuality, center: c_int) ?*ManifoldObj;
extern fn manifold_sphere(radius: f64, quality: ?*const CircularQuality) ?*ManifoldObj;
extern fn manifold_boolean(a: ?*ManifoldObj, b: ?*ManifoldObj, op: OpType) ?*ManifoldObj;
extern fn manifold_batch_boolean(ms: ?*ManifoldVecObj, op: OpType) ?*ManifoldObj;

extern fn manifold_translate(m: ?*ManifoldObj, x: f64, y: f64, z: f64) ?*ManifoldObj;
extern fn manifold_rotate(m: ?*ManifoldObj, x: f64, y: f64, z: f64) ?*ManifoldObj;
extern fn manifold_scale(m: ?*ManifoldObj, x: f64, y: f64, z: f64) ?*ManifoldObj;

extern fn manifold_mirror(m: ?*ManifoldObj, nx: f64, ny: f64, nz: f64) ?*ManifoldObj;
extern fn manifold_hull(m: ?*ManifoldObj) ?*ManifoldObj;
extern fn manifold_batch_hull(ms: ?*ManifoldVecObj) ?*ManifoldObj;
extern fn manifold_hull_pts(ps: [*]const ManifoldVec3, length: usize) ?*ManifoldObj;
extern fn manifold_trim_by_plane(m: ?*ManifoldObj, nx: f64, ny: f64, nz: f64, offset: f64) ?*ManifoldObj;
extern fn manifold_cross_section_boolean(a: ?*ManifoldCrossSection, b: ?*ManifoldCrossSection, op: OpType) ?*ManifoldCrossSection;
extern fn manifold_minkowski_sum(a: ?*ManifoldObj, b: ?*ManifoldObj) ?*ManifoldObj;
extern fn manifold_cross_section_offset(cs: ?*ManifoldCrossSection, delta: f64, jt: JoinType, miter_limit: f64, quality: ?*const CircularQuality) ?*ManifoldCrossSection;

extern fn manifold_cross_section_square(x: f64, y: f64, center: c_int) ?*ManifoldCrossSection;
extern fn manifold_cross_section_circle(radius: f64, quality: ?*const CircularQuality) ?*ManifoldCrossSection;
extern fn manifold_cross_section_to_polygons(cs: ?*ManifoldCrossSection) ?*ManifoldPolygons;
extern fn manifold_cross_section_of_polygons(p: ?*ManifoldPolygons) ?*ManifoldCrossSection;
extern fn manifold_cross_section_empty_vec() ?*ManifoldCrossSectionVec;
extern fn manifold_delete_cross_section_vec(csv: ?*ManifoldCrossSectionVec) void;
extern fn manifold_cross_section_vec_push_back(csv: ?*ManifoldCrossSectionVec, cs: ?*ManifoldCrossSection) void;
extern fn manifold_cross_section_batch_hull(css: ?*ManifoldCrossSectionVec) ?*ManifoldCrossSection;
extern fn manifold_cross_section_batch_boolean(css: ?*ManifoldCrossSectionVec, op: OpType) ?*ManifoldCrossSection;
extern fn manifold_cross_section_area(cs: ?*ManifoldCrossSection) f64;
extern fn manifold_cross_section_bounds(cs: ?*ManifoldCrossSection) ?*ManifoldRect;
extern fn manifold_rect_min(r: ?*ManifoldRect) ManifoldVec2;
extern fn manifold_cross_section_num_vert(cs: ?*ManifoldCrossSection) usize;
extern fn manifold_rect_max(r: ?*ManifoldRect) ManifoldVec2;

extern fn manifold_cross_section_transform(cs: ?*ManifoldCrossSection, x1: f64, y1: f64, x2: f64, y2: f64, x3: f64, y3: f64) ?*ManifoldCrossSection;

extern fn manifold_extrude(cs: ?*ManifoldPolygons, height: f64, slices: c_int, twist_degrees: f64, scale_x: f64, scale_y: f64) ?*ManifoldObj;
extern fn manifold_revolve(cs: ?*ManifoldPolygons, quality: ?*const CircularQuality, revolve_degrees: f64) ?*ManifoldObj;
extern fn manifold_circular_quality_for_divisions(divisions: c_int, degrees: f64) CircularQuality;

extern fn manifold_slice(m: ?*ManifoldObj, height: f64) ?*ManifoldPolygons;
extern fn manifold_project(m: ?*ManifoldObj) ?*ManifoldPolygons;

extern fn manifold_bounding_box(m: ?*ManifoldObj) ?*ManifoldBox;
extern fn manifold_box_min(b: ?*ManifoldBox) ManifoldVec3;
extern fn manifold_box_max(b: ?*ManifoldBox) ManifoldVec3;
extern fn manifold_volume(m: ?*ManifoldObj) f64;
extern fn manifold_surface_area(m: ?*ManifoldObj) f64;
extern fn manifold_genus(m: ?*ManifoldObj) c_int;
extern fn manifold_decompose(m: ?*ManifoldObj) ?*ManifoldVecObj;

extern fn manifold_meshgl(vert_props: [*]const f32, num_verts: usize, num_prop: usize, tri_verts: [*]const u32, num_tris: usize) ?*ManifoldMeshGL;
extern fn manifold_get_meshgl(m: ?*ManifoldObj) ?*ManifoldMeshGL;
extern fn manifold_meshgl_num_prop(m: ?*ManifoldMeshGL) usize;
extern fn manifold_meshgl_vert_properties_length(m: ?*ManifoldMeshGL) usize;
extern fn manifold_meshgl_tri_length(m: ?*ManifoldMeshGL) usize;
extern fn manifold_meshgl_vert_properties(m: ?*ManifoldMeshGL) ?[*]const f32;
extern fn manifold_meshgl_tri_verts(m: ?*ManifoldMeshGL) ?[*]const u32;
extern fn manifold_meshgl_merge_length(m: ?*ManifoldMeshGL) usize;
extern fn manifold_meshgl_merge_from_vert(m: ?*ManifoldMeshGL) ?[*]const u32;
extern fn manifold_meshgl_merge_to_vert(m: ?*ManifoldMeshGL) ?[*]const u32;
extern fn manifold_of_meshgl(mesh: ?*ManifoldMeshGL) ?*ManifoldObj;
extern fn manifold_delete_meshgl64(m: ?*ManifoldMeshGL64) void;
extern fn manifold_get_meshgl64(m: ?*ManifoldObj) ?*ManifoldMeshGL64;
extern fn manifold_meshgl64_num_prop(m: ?*ManifoldMeshGL64) usize;
extern fn manifold_meshgl64_vert_properties_length(m: ?*ManifoldMeshGL64) usize;
extern fn manifold_meshgl64_tri_length(m: ?*ManifoldMeshGL64) usize;
extern fn manifold_meshgl64_vert_properties(m: ?*ManifoldMeshGL64) ?[*]const f64;
extern fn manifold_meshgl64_tri_verts(m: ?*ManifoldMeshGL64) ?[*]const u64;

extern fn manifold_delete_ray_hit_vec(v: ?*ManifoldRayHitVec) void;
extern fn manifold_ray_cast(m: ?*ManifoldObj, origin_x: f64, origin_y: f64, origin_z: f64, end_x: f64, end_y: f64, end_z: f64) ?*ManifoldRayHitVec;
extern fn manifold_ray_hit_vec_length(v: ?*ManifoldRayHitVec) usize;
extern fn manifold_ray_hit_vec_get(v: ?*ManifoldRayHitVec, idx: usize) ManifoldRayHit;
extern fn manifold_min_gap(m: ?*ManifoldObj, other: ?*ManifoldObj, searchLength: f64) f64;
extern fn manifold_winding_number(m: ?*ManifoldObj, x: f64, y: f64, z: f64) c_int;

extern fn manifold_simple_polygon(ps: [*]const ManifoldVec2, length: usize) ?*ManifoldSimplePolygon;
extern fn manifold_polygons(ps: [*]?*ManifoldSimplePolygon, length: usize) ?*ManifoldPolygons;
extern fn manifold_delete_simple_polygon(p: ?*ManifoldSimplePolygon) void;
extern fn manifold_cross_section_even_odd_polygons(p: ?*ManifoldPolygons) ?*ManifoldCrossSection;
extern fn manifold_simplify(manifold: *ManifoldObj, tolerance: f64) ?*ManifoldObj;

extern fn manifold_manifold_empty_vec() ?*ManifoldVecObj;
extern fn manifold_set_properties(m: ?*ManifoldObj, newNumProp: c_int, propFunc: *const fn ([*]f64, ManifoldVec3, [*]const f64, ?*anyopaque) callconv(.c) void, ctx: ?*anyopaque) ?*ManifoldObj;

extern fn manifold_transform_array(m: ?*ManifoldObj, mat: [*]const f64) ?*ManifoldObj;
extern fn kupcad_cpp_asserts_enabled() bool;

/// Whether the C++ was compiled with its asserts (Debug builds only).
pub fn cppAssertsEnabled() bool {
    return kupcad_cpp_asserts_enabled();
}

extern fn kupcad_manifold_vertex_bytes() usize;
extern fn kupcad_manifold_triangle_bytes() usize;
extern fn kupcad_manifold_mesh_bytes() usize;
extern fn kupcad_manifold_sketch_vertex_bytes() usize;

/// What a mesh's arrays take a vertex and a triangle, the mesh object itself, and a sketch's
/// vertex, in bytes: the sizes of Manifold's own types (manifold_sizes.cpp), so they follow
/// a Manifold update.
pub const Sizes = struct { vertex: usize, triangle: usize, mesh: usize, sketch_vertex: usize };

pub fn sizes() Sizes {
    return .{
        .vertex = kupcad_manifold_vertex_bytes(),
        .triangle = kupcad_manifold_triangle_bytes(),
        .mesh = kupcad_manifold_mesh_bytes(),
        .sketch_vertex = kupcad_manifold_sketch_vertex_bytes(),
    };
}

extern fn kupcad_set_max_threads(threads: usize) void;
extern fn kupcad_release_workers() void;

/// Caps the threads Manifold's parallel algorithms may use (null lifts the cap): for a test
/// that compares a parallel run with one on a single thread.
pub fn setMaxThreads(threads: ?usize) void {
    kupcad_set_max_threads(threads orelse 0);
}

/// Ends the calling thread's use of the kernel's worker threads, and the threads themselves
/// when no other thread uses them, for a host that loads libkupcad and may fork between builds:
/// they don't survive into the child. The next build starts them again.
pub fn releaseWorkers() void {
    kupcad_release_workers();
}

extern fn manifold_num_vert(m: ?*ManifoldObj) usize;
extern fn manifold_status(m: ?*ManifoldObj) Status;

/// manifoldc's ManifoldError: why Manifold rejected or could not build a mesh.
pub const Status = enum(c_int) {
    no_error,
    non_finite_vertex,
    not_manifold,
    vertex_out_of_bounds,
    properties_wrong_length,
    missing_position_properties,
    merge_vectors_different_lengths,
    merge_index_out_of_bounds,
    transform_wrong_length,
    run_index_wrong_length,
    face_id_wrong_length,
    invalid_construction,
    result_too_large,
    invalid_tangents,
    cancelled,
    _,
};

pub fn status(m: ?*ManifoldObj) Status {
    return manifold_status(m);
}

/// Manifold's ExecutionContext: what an evaluation observes to be canceled from another
/// thread. Canceled once, it stays so, and so does every evaluation that observes it.
pub const ExecutionContext = opaque {};

extern fn manifold_execution_context() ?*ExecutionContext;
extern fn manifold_execution_context_cancel(ctx: ?*ExecutionContext) void;
extern fn manifold_delete_execution_context(ctx: ?*ExecutionContext) void;
extern fn manifold_with_context(m: ?*ManifoldObj, ctx: ?*ExecutionContext) ?*ManifoldObj;

pub fn executionContext() ?*ExecutionContext {
    return manifold_execution_context();
}

pub fn cancel(ctx: *ExecutionContext) void {
    manifold_execution_context_cancel(ctx);
}

pub fn destructExecutionContext(ctx: *ExecutionContext) void {
    manifold_delete_execution_context(ctx);
}

/// A copy of `m` that `ctx` is attached to: its evaluation (its status asked, a Minkowski
/// sum or a hull of it) observes `ctx`. An operation on it gives a result with none.
pub fn withContext(m: ?*ManifoldObj, ctx: *ExecutionContext) ?*ManifoldObj {
    return manifold_with_context(m, ctx);
}
extern fn manifold_num_tri(m: ?*ManifoldObj) usize;

// ==========================================
// Zig Idiomatic Wrappers
// ==========================================

/// `built`, a shape Manifold has just made, at RELATIVE_PRECISION, in its place.
fn precise(built: ?*ManifoldObj) ?*ManifoldObj {
    const shape = built orelse return null;
    defer manifold_delete_manifold(shape);
    return manifold_with_precision(shape, RELATIVE_PRECISION);
}

/// The relative precision `obj` carries.
pub fn precision(obj: ?*ManifoldObj) f64 {
    return manifold_get_precision(obj);
}

pub fn cube(x: f64, y: f64, z: f64, center: bool) ?*ManifoldObj {
    return precise(manifold_cube(x, y, z, if (center) 1 else 0));
}

/// The solid with nothing in it: what a union of nothing or an intersection with nothing is.
pub fn empty() ?*ManifoldObj {
    return manifold_empty();
}

pub fn emptyCrossSection() ?*ManifoldCrossSection {
    return manifold_cross_section_empty();
}

pub fn cylinder(r1: f64, r2: f64, height: f64, center: bool, segments: i32) ?*ManifoldObj {
    return precise(manifold_cylinder(height, r1, r2, &.{ .segments = @intCast(segments) }, if (center) 1 else 0));
}

pub fn sphere(radius: f64, segments: i32) ?*ManifoldObj {
    return precise(manifold_sphere(radius, &.{ .segments = @intCast(segments) }));
}

pub fn boolean(a: ?*ManifoldObj, b: ?*ManifoldObj, op: OpType) ?*ManifoldObj {
    return manifold_boolean(a, b, op);
}

pub fn batchBoolean(objs: []const ?*ManifoldObj, op: OpType) ?*ManifoldObj {
    if (objs.len == 0) return null;

    const vec = manifold_manifold_empty_vec() orelse return null;
    defer manifold_delete_manifold_vec(vec);

    for (objs) |obj| {
        if (obj) |valid_ptr| {
            if (@intFromPtr(valid_ptr) != 0) {
                manifold_manifold_vec_push_back(vec, valid_ptr);
            }
        }
    }

    return manifold_batch_boolean(vec, op);
}

pub fn translate(obj: ?*ManifoldObj, x: f64, y: f64, z: f64) ?*ManifoldObj {
    return manifold_translate(obj, x, y, z);
}

pub fn rotate(obj: ?*ManifoldObj, x: f64, y: f64, z: f64) ?*ManifoldObj {
    return manifold_rotate(obj, x, y, z);
}

pub fn scale(obj: ?*ManifoldObj, x: f64, y: f64, z: f64) ?*ManifoldObj {
    return manifold_scale(obj, x, y, z);
}

pub fn mirror(obj: ?*ManifoldObj, nx: f64, ny: f64, nz: f64) ?*ManifoldObj {
    return manifold_mirror(obj, nx, ny, nz);
}

pub fn hull(obj: ?*ManifoldObj) ?*ManifoldObj {
    return manifold_hull(obj);
}

/// The convex hull of a point set.
pub fn hullPoints(pts: []const ManifoldVec3) ?*ManifoldObj {
    return precise(manifold_hull_pts(pts.ptr, pts.len));
}

pub fn batchHull(objs: []const ?*ManifoldObj) ?*ManifoldObj {
    if (objs.len == 0) return null;

    const vec = manifold_manifold_empty_vec() orelse return null;
    defer manifold_delete_manifold_vec(vec);

    for (objs) |obj| {
        if (obj) |valid_ptr| {
            if (@intFromPtr(valid_ptr) != 0) {
                manifold_manifold_vec_push_back(vec, valid_ptr);
            }
        }
    }

    return manifold_batch_hull(vec);
}

pub fn manifoldVecLength(ms: ?*ManifoldVecObj) usize {
    return manifold_manifold_vec_length(ms);
}

pub fn manifoldVecGet(ms: ?*ManifoldVecObj, idx: usize) ?*ManifoldObj {
    return manifold_manifold_vec_get(ms, idx);
}

pub fn decompose(obj: ?*ManifoldObj) ?*ManifoldVecObj {
    return manifold_decompose(obj);
}

pub fn trimByPlane(obj: ?*ManifoldObj, nx: f64, ny: f64, nz: f64, offset_dist: f64) ?*ManifoldObj {
    return manifold_trim_by_plane(obj, nx, ny, nz, offset_dist);
}

pub fn crossSectionBoolean(a: ?*ManifoldCrossSection, b: ?*ManifoldCrossSection, op: OpType) ?*ManifoldCrossSection {
    return manifold_cross_section_boolean(a, b, op);
}

/// `op` over the sketches in one call: their union, or the first less (or cut by) the rest.
/// The vector holds copies (a CrossSection shares its outlines), freed with it.
pub fn crossSectionBatchBoolean(sketches: []const *ManifoldCrossSection, op: OpType) ?*ManifoldCrossSection {
    const vec = manifold_cross_section_empty_vec() orelse return null;
    defer manifold_delete_cross_section_vec(vec);
    for (sketches) |cs| manifold_cross_section_vec_push_back(vec, cs);
    return manifold_cross_section_batch_boolean(vec, op);
}

/// The convex hull of the sketches together. The vector holds copies (a CrossSection
/// shares its outlines), freed with it.
pub fn crossSectionBatchHull(sketches: []const *ManifoldCrossSection) ?*ManifoldCrossSection {
    const vec = manifold_cross_section_empty_vec() orelse return null;
    defer manifold_delete_cross_section_vec(vec);
    for (sketches) |cs| manifold_cross_section_vec_push_back(vec, cs);
    return manifold_cross_section_batch_hull(vec);
}

pub fn square(x: f64, y: f64, center: bool) ?*ManifoldCrossSection {
    return manifold_cross_section_square(x, y, if (center) 1 else 0);
}

pub fn circle(radius: f64, segments: i32) ?*ManifoldCrossSection {
    return manifold_cross_section_circle(radius, &.{ .segments = @intCast(segments) });
}

pub fn polyhedron(vert_props: []const f32, tri_verts: []const u32) ?*ManifoldObj {
    const mesh = manifold_meshgl(vert_props.ptr, vert_props.len / 3, 3, tri_verts.ptr, tri_verts.len / 3);
    defer manifold_delete_meshgl(mesh);
    return precise(manifold_of_meshgl(mesh));
}

pub fn simplify(obj: ?*ManifoldObj, tolerance: f64) ?*ManifoldObj {
    if (obj == null) return null;
    return manifold_simplify(obj.?, tolerance);
}

pub fn crossSectionEvenOddPolygons(allocator: std.mem.Allocator, contours: []const []const ManifoldVec2) ?*ManifoldCrossSection {
    var simple_polys = allocator.alloc(?*ManifoldSimplePolygon, contours.len) catch return null;
    defer allocator.free(simple_polys);

    for (contours, 0..) |contour, i| {
        simple_polys[i] = manifold_simple_polygon(contour.ptr, contour.len);
    }

    defer {
        for (simple_polys) |sp| manifold_delete_simple_polygon(sp);
    }

    const m_polys = manifold_polygons(simple_polys.ptr, simple_polys.len);
    defer manifold_delete_polygons(m_polys);
    return manifold_cross_section_even_odd_polygons(m_polys);
}

pub fn setProperties(
    obj: ?*ManifoldObj,
    num_prop: i32,
    prop_func: *const fn ([*]f64, ManifoldVec3, [*]const f64, ?*anyopaque) callconv(.c) void,
    ctx: ?*anyopaque,
) ?*ManifoldObj {
    return manifold_set_properties(obj, @intCast(num_prop), prop_func, ctx);
}

pub fn transform(obj: ?*ManifoldObj, mat: *const [12]f64) ?*ManifoldObj {
    return manifold_transform_array(obj, mat);
}
pub fn crossSectionTransform(cs: ?*ManifoldCrossSection, x1: f64, y1: f64, x2: f64, y2: f64, x3: f64, y3: f64) ?*ManifoldCrossSection {
    return manifold_cross_section_transform(cs, x1, y1, x2, y2, x3, y3);
}

/// The contours of a cross section (outer contours counter-clockwise, holes clockwise).
/// Free with deletePolygons.
pub fn crossSectionToPolygons(cs: ?*ManifoldCrossSection) ?*ManifoldPolygons {
    return manifold_cross_section_to_polygons(cs);
}

pub fn deletePolygons(ps: ?*ManifoldPolygons) void {
    manifold_delete_polygons(ps);
}

pub fn polygonsLength(ps: ?*ManifoldPolygons) usize {
    return manifold_polygons_length(ps);
}

pub fn polygonsSimpleLength(ps: ?*ManifoldPolygons, idx: usize) usize {
    return manifold_polygons_simple_length(ps, idx);
}

pub fn polygonsGetPoint(ps: ?*ManifoldPolygons, simple_idx: usize, pt_idx: usize) ManifoldVec2 {
    return manifold_polygons_get_point(ps, simple_idx, pt_idx);
}

pub fn crossSectionArea(cs: ?*ManifoldCrossSection) f64 {
    return manifold_cross_section_area(cs);
}

pub fn crossSectionNumVert(cs: ?*ManifoldCrossSection) usize {
    return manifold_cross_section_num_vert(cs);
}

pub const Bounds2D = struct { min: ManifoldVec2, max: ManifoldVec2 };

pub fn crossSectionBounds(cs: ?*ManifoldCrossSection) Bounds2D {
    const rect = manifold_cross_section_bounds(cs);
    defer manifold_delete_rect(rect);
    return .{ .min = manifold_rect_min(rect), .max = manifold_rect_max(rect) };
}

pub fn extrude(cs: ?*ManifoldCrossSection, height: f64, slices: i32, twist_degrees: f64, scale_x: f64, scale_y: f64) ?*ManifoldObj {
    const polys = manifold_cross_section_to_polygons(cs);
    defer manifold_delete_polygons(polys);
    return precise(manifold_extrude(polys, height, @intCast(slices), twist_degrees, scale_x, scale_y));
}

/// `cs` revolved through `revolve_degrees`, the angle cut into `divisions` (0 for Manifold's
/// own count). Manifold counts segments of a full turn and gives an angle its share of
/// them, so the count that gives this angle exactly these divisions is asked of it.
pub fn revolve(cs: ?*ManifoldCrossSection, divisions: i32, revolve_degrees: f64) ?*ManifoldObj {
    const polys = manifold_cross_section_to_polygons(cs);
    defer manifold_delete_polygons(polys);
    const quality: CircularQuality = if (divisions > 0) manifold_circular_quality_for_divisions(@intCast(divisions), revolve_degrees) else .{ .segments = 0 };
    return precise(manifold_revolve(polys, &quality, revolve_degrees));
}

pub fn slice(obj: ?*ManifoldObj, height: f64) ?*ManifoldCrossSection {
    const polys = manifold_slice(obj, height);
    defer manifold_delete_polygons(polys);
    return manifold_cross_section_of_polygons(polys);
}

pub fn minkowskiSum(a: ?*ManifoldObj, b: ?*ManifoldObj) ?*ManifoldObj {
    return manifold_minkowski_sum(a, b);
}

pub fn offset(cs: ?*ManifoldCrossSection, delta: f64, jt: JoinType, miter_limit: f64, circular_segments: i32) ?*ManifoldCrossSection {
    return manifold_cross_section_offset(cs, delta, jt, miter_limit, &.{ .segments = @intCast(circular_segments) });
}

pub fn minGap(m: ?*ManifoldObj, other: ?*ManifoldObj, search_length: f64) f64 {
    return manifold_min_gap(m, other, search_length);
}

pub fn containsPoint(m: ?*ManifoldObj, x: f64, y: f64, z: f64) bool {
    return manifold_winding_number(m, x, y, z) != 0;
}

pub fn project(obj: ?*ManifoldObj) ?*ManifoldCrossSection {
    const polys = manifold_project(obj);
    defer manifold_delete_polygons(polys);
    return manifold_cross_section_of_polygons(polys);
}

pub fn boundingBox(obj: ?*ManifoldObj) struct { min: [3]f64, max: [3]f64 } {
    const box_ptr = manifold_bounding_box(obj) orelse return .{ .min = .{ 0, 0, 0 }, .max = .{ 0, 0, 0 } };
    defer manifold_delete_box(box_ptr);
    const min_v = manifold_box_min(box_ptr);
    const max_v = manifold_box_max(box_ptr);
    return .{
        .min = .{ min_v.x, min_v.y, min_v.z },
        .max = .{ max_v.x, max_v.y, max_v.z },
    };
}

pub fn volume(obj: ?*ManifoldObj) f64 {
    return manifold_volume(obj);
}
pub fn surfaceArea(obj: ?*ManifoldObj) f64 {
    return manifold_surface_area(obj);
}
pub fn genus(obj: ?*ManifoldObj) i32 {
    return manifold_genus(obj);
}

pub fn deleteMeshGL(m: ?*ManifoldMeshGL) void {
    manifold_delete_meshgl(m);
}
/// `m`'s mesh, a new object: free with deleteMeshGL.
pub fn getMeshGL(m: ?*ManifoldObj) ?*ManifoldMeshGL {
    return manifold_get_meshgl(m);
}
pub fn meshGLNumProp(m: ?*ManifoldMeshGL) usize {
    return manifold_meshgl_num_prop(m);
}

/// The `len` items at `ptr`, which a mesh lends: none for an empty array, whose pointer may
/// be null.
fn lent(comptime T: type, ptr: ?[*]const T, len: usize) []const T {
    return if (len == 0) &.{} else ptr.?[0..len];
}

/// The mesh's vertex properties, `meshGLNumProp` a vertex, lent: they live as long as `m`.
pub fn meshGLVertProperties(m: ?*ManifoldMeshGL) []const f32 {
    return lent(f32, manifold_meshgl_vert_properties(m), manifold_meshgl_vert_properties_length(m));
}
/// The mesh's triangles, three vertex indices each, lent: they live as long as `m`.
pub fn meshGLTriVerts(m: ?*ManifoldMeshGL) []const u32 {
    return lent(u32, manifold_meshgl_tri_verts(m), manifold_meshgl_tri_length(m));
}
/// The vertices the mesh split from another (a property seam), each merged into
/// `meshGLMergeToVert`'s at its index. Lent: they live as long as `m`.
pub fn meshGLMergeFromVert(m: ?*ManifoldMeshGL) []const u32 {
    return lent(u32, manifold_meshgl_merge_from_vert(m), manifold_meshgl_merge_length(m));
}
pub fn meshGLMergeToVert(m: ?*ManifoldMeshGL) []const u32 {
    return lent(u32, manifold_meshgl_merge_to_vert(m), manifold_meshgl_merge_length(m));
}

pub fn deleteMeshGL64(m: ?*ManifoldMeshGL64) void {
    manifold_delete_meshgl64(m);
}
/// `m`'s mesh in doubles, a new object: free with deleteMeshGL64.
pub fn getMeshGL64(m: ?*ManifoldObj) ?*ManifoldMeshGL64 {
    return manifold_get_meshgl64(m);
}
pub fn meshGL64NumProp(m: ?*ManifoldMeshGL64) usize {
    return manifold_meshgl64_num_prop(m);
}
pub fn meshGL64VertProperties(m: ?*ManifoldMeshGL64) []const f64 {
    return lent(f64, manifold_meshgl64_vert_properties(m), manifold_meshgl64_vert_properties_length(m));
}
pub fn meshGL64TriVerts(m: ?*ManifoldMeshGL64) []const u64 {
    return lent(u64, manifold_meshgl64_tri_verts(m), manifold_meshgl64_tri_length(m));
}

pub fn rayCast(allocator: std.mem.Allocator, m: ?*ManifoldObj, ox: f64, oy: f64, oz: f64, ex: f64, ey: f64, ez: f64) ?[]geom.RayHit {
    const vec = manifold_ray_cast(m, ox, oy, oz, ex, ey, ez);
    defer if (vec != null) manifold_delete_ray_hit_vec(vec);
    if (vec == null) return null;

    const len = manifold_ray_hit_vec_length(vec);
    const hits = allocator.alloc(geom.RayHit, len) catch return null;

    const dx = ex - ox;
    const dy = ey - oy;
    const dz = ez - oz;
    const ray_length = @sqrt(dx * dx + dy * dy + dz * dz);

    for (0..len) |i| {
        const h = manifold_ray_hit_vec_get(vec, i);
        hits[i] = .{
            .distance = h.distance * ray_length,
            .position = .{ h.position.x, h.position.y, h.position.z },
            .normal = .{ h.normal.x, h.normal.y, h.normal.z },
            .crossing = h.crossing,
        };
    }
    return hits;
}

// manifoldc returns size_t; these were declared c_int, which read past 2^31 as negative
// and so slipped under the vertex limit.
pub fn numVert(m: ?*ManifoldObj) usize {
    return manifold_num_vert(m);
}
pub fn numTri(m: ?*ManifoldObj) usize {
    return manifold_num_tri(m);
}

pub fn destruct(m: ?*ManifoldObj) void {
    if (m != null) manifold_delete_manifold(m);
}
pub fn destructCrossSection(cs: ?*ManifoldCrossSection) void {
    if (cs != null) manifold_delete_cross_section(cs);
}
pub fn destructManifoldVec(ms: ?*ManifoldVecObj) void {
    if (ms != null) manifold_delete_manifold_vec(ms);
}

/// Deep-copies a manifold into a freshly allocated, caller-owned object.
pub fn copy(m: ?*ManifoldObj) ?*ManifoldObj {
    if (m == null) return null;
    return manifold_copy(m);
}

/// Copies a cross-section into a freshly allocated, caller-owned object.
pub fn crossSectionCopy(cs: ?*ManifoldCrossSection) ?*ManifoldCrossSection {
    if (cs == null) return null;
    return manifold_cross_section_copy(cs);
}
