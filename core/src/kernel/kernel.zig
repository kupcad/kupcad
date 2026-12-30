//! Engine-agnostic geometry kernel facade.
//!
//! OWNERSHIP RULE (single owner): every function here that returns a
//! GeometryHandle / CrossSectionHandle (or a slice of them) returns NEW
//! handles owned by the caller. Input handles are only borrowed: drivers must
//! never return, consume or destroy an input, even on fallback/no-op paths
//! (use clone instead). Violating this makes two owners (e.g. the DAG cache and
//! a GC'd ObjGeometry) destroy the same pointer.
//!
//! ENGINE RULE: operands of multi-input operations must come from the same
//! engine. Mismatches are rejected at runtime (null / 0 result), never via
//! std.debug.assert, which is compiled out in ReleaseFast.

const std = @import("std");
const geom = @import("../core/geometry_handle.zig");
const path_mod = @import("../core/path.zig");
const rounded_rect = @import("../core/rounded_rect.zig");
const manifold_driver = @import("engines/manifold/driver.zig");
const brep_driver = @import("engines/brep/driver.zig");
const EngineConfig = @import("../core/engine_config.zig").EngineConfig;
const vec3 = @import("../core/vec3.zig");

/// The farthest from the origin, in millimetres, a coordinate the kernel builds from may be
/// (a size, a point). Both engines compute in doubles and multiply coordinates: two at a
/// time in a sketch's areas and orientations, three in a solid's volumes, and a double
/// overflows past 1.8e308, whose cube root is 5.6e102. This leaves room for the sums of
/// such products. Past it Manifold's sketch boolean crashed on the polygon of an arc of
/// radius 1e300, and solids came out with NaN volumes.
pub const MAX_COORDINATE: f64 = 1e100;

/// Material slots carried on solids (the Manifold engine stores them as a vertex property).
/// Slot 0 is the default material and user material `id` (an index into DAGBuilder.materials) is
/// slot `id + 1`, so parts without a material never alias the first user material.
pub const DEFAULT_MATERIAL_SLOT: u32 = 0;

pub fn materialSlot(material_id: u32) u32 {
    return material_id + 1;
}

/// Whether each of `coordinates` is within MAX_COORDINATE of zero (a NaN isn't).
pub fn inRange(coordinates: []const f64) bool {
    for (coordinates) |c| if (!(@abs(c) <= MAX_COORDINATE)) return false;
    return true;
}

/// What an engine may not have yet. Callers check `supports` before the kernel call, so a
/// script that needs a missing one gets an error naming it, never a generic failure or a
/// stand-in answer (a volume of 0, an untwisted extrusion, an empty mesh).
pub const Feature = enum {
    transform,
    boolean,
    extrude,
    revolve,
    loft,
    sketch_boolean,
    sketch_hull,
    /// The hull of a solid with curved faces (a sketch's arcs are hulled exactly, as
    /// `sketch_hull`).
    curved_solid_hull,
    /// A boolean or a plane's cut of a solid with curved faces (an engine that combines
    /// only flat-faced solids so far refuses it by the operands, not by the operation).
    curved_boolean,
    sphere,
    cone,
    extrude_twist,
    extrude_scale,
    offset,
    minkowski,
    trim_by_plane,
    slice,
    project,
    decompose,
    volume,
    surface_area,
    genus,
    bounding_box,
    sketch_measure,
    /// A sketch's outlines as polylines (crossSectionContours: lofts, sweeps) and with its
    /// arcs (crossSectionOutlines: what a drawing is made of).
    sketch_contours,
    /// Whether a point is in a sketch (Sketch#contains?), exact.
    sketch_contains,
    contains_point,
    ray_cast,
    min_gap,
    faces,
    mesh,
    materials,
    /// An empty shape: a union of nothing, an intersection with nothing.
    empty,

    /// What the engine can't do, as it reads after "can't": "the brep engine can't
    /// measure volume yet".
    pub fn describe(self: Feature) []const u8 {
        return switch (self) {
            .empty => "make an empty shape (union([]), an intersection with nothing)",
            .transform => "move, turn, scale or mirror shapes (translate, rotate, scale, mirror, transform)",
            .boolean => "combine solids (union, difference, intersection)",
            .extrude => "extrude sketches",
            .revolve => "revolve sketches",
            .loft => "loft sketches",
            .sketch_boolean => "combine sketches (union, difference, intersection)",
            .sketch_hull => "take the hull of sketches",
            .curved_solid_hull => "take the hull of a curved solid (a sphere's, a cylinder's)",
            .curved_boolean => "combine or cut solids with curved faces (a cylinder's, a sphere's)",
            .sphere => "make exact spheres",
            .cone => "make cones (a cylinder with r1 different from r2)",
            .extrude_twist => "twist an extrusion (extrude twist:, helix)",
            .extrude_scale => "taper an extrusion (extrude scale:)",
            .offset => "offset sketches",
            .minkowski => "take Minkowski sums (minkowski, a solid's offset, shell)",
            .trim_by_plane => "cut solids by a plane (trim_by_plane, split_by_plane)",
            .slice => "slice solids",
            .project => "project solids",
            .decompose => "decompose solids into parts",
            .volume => "measure volume",
            .surface_area => "measure surface area",
            .genus => "count holes (genus)",
            .bounding_box => "measure bounding boxes (bbox, align, center, resize)",
            .sketch_measure => "measure sketches (bbox, align, center)",
            .sketch_contours => "read a sketch's outlines (SVG and DXF export)",
            .sketch_contains => "test whether a point is inside a sketch (contains?)",
            .contains_point => "test whether a point is inside a solid (contains?)",
            .ray_cast => "cast rays",
            .min_gap => "measure gaps (min_gap)",
            .faces => "select faces (on_face)",
            .mesh => "tessellate solids for STL, glTF, 3MF, OBJ or the viewport (STEP export works)",
            .materials => "keep materials",
        };
    }

    /// The script methods that need the feature, for `kupcad check` to warn before a
    /// B-Rep script runs. Features that depend on the values (a cone, a curved hull) or
    /// come from operators (`a - b`) have none; `offset` is listed for sketches, and a
    /// solid's (a Minkowski sum) is told apart by the lint, which knows the receiver.
    pub fn methods(self: Feature) []const []const u8 {
        return switch (self) {
            .transform => &.{ "translate", "rotate", "scale", "mirror", "transform", "align", "center", "resize" },
            .boolean => &.{ "union", "difference", "intersection" },
            .extrude => &.{ "extrude", "helix", "sweep" },
            .revolve => &.{ "revolve", "torus" },
            .loft => &.{"loft"},
            .sphere => &.{"sphere"},
            .offset => &.{ "offset", "shell" },
            .minkowski => &.{ "minkowski", "round_edges" },
            .trim_by_plane => &.{ "trim_by_plane", "split_by_plane" },
            .slice => &.{"slice"},
            .project => &.{"project"},
            .decompose => &.{"decompose"},
            .volume => &.{ "volume", "empty?" },
            .surface_area => &.{"surface_area"},
            .genus => &.{"genus"},
            .bounding_box => &.{"bbox"},
            .contains_point => &.{"contains?"}, // a sketch's (`sketch_contains`) is told apart by the lint
            .ray_cast => &.{"ray_cast"},
            .min_gap => &.{"min_gap"},
            .faces => &.{"on_face"},
            .mesh => &.{ "export_stl", "export_gltf", "export_3mf", "export_obj" },
            .sketch_contours => &.{ "export_svg", "export_dxf" },
            .sketch_boolean, .sketch_hull, .sketch_contains, .curved_solid_hull, .curved_boolean, .cone, .extrude_twist, .extrude_scale, .sketch_measure, .materials, .empty => &.{},
        };
    }
};

/// Whether the solid has faces that aren't flat. A mesh has none; a B-Rep sphere or cylinder
/// does, which matters where the engine handles only flat faces (`curved_solid_hull`).
pub inline fn hasCurvedFaces(handle: geom.GeometryHandle) bool {
    return switch (handle.engine) {
        .manifold => false,
        .brep_native => brep_driver.hasCurvedFaces(handle),
    };
}

pub fn supports(engine: geom.EngineType, feature: Feature) bool {
    return switch (engine) {
        .manifold => manifold_driver.supports(feature),
        .brep_native => brep_driver.supports(feature),
    };
}

pub const BooleanOp = enum {
    union_op,
    difference_op,
    intersection_op,
};

fn ReturnType(comptime T: type) type {
    switch (@typeInfo(T)) {
        .@"fn" => |func| return func.return_type.?,
        else => @compileError("Expected function type"),
    }
}

/// True when every handle in `handles` was produced by `engine`.
pub fn allSameEngine(engine: geom.EngineType, handles: []const geom.GeometryHandle) bool {
    for (handles) |h| if (h.engine != engine) return false;
    return true;
}

/// Calls `fn_name` of `engine`'s driver with `args`: both drivers declare every function
/// with the same parameters, so each entry point here is one call, not a switch per engine.
/// An operation starts with no reason for a failure kept (`takeFailure`).
inline fn dispatchOn(comptime fn_name: []const u8, engine: geom.EngineType, args: anytype) ReturnType(@TypeOf(@field(manifold_driver.driver, fn_name))) {
    if (comptime !keepsFailure(fn_name)) brep_driver.forgetFailure();
    return switch (engine) {
        .manifold => @call(.auto, @field(manifold_driver.driver, fn_name), args),
        .brep_native => @call(.auto, @field(brep_driver.driver, fn_name), args),
    };
}

/// What may run between an operation's failure and the error that names it: the reason itself,
/// what is wrong with a mesh at hand (an export asks it which part was refused), and freeing the
/// shapes at hand.
fn keepsFailure(comptime fn_name: []const u8) bool {
    for ([_][]const u8{ "takeFailureFn", "meshFlawFn" }) |keeps| if (std.mem.eql(u8, fn_name, keeps)) return true;
    return std.mem.startsWith(u8, fn_name, "destruct");
}

/// dispatchOn for a function whose first parameter is `handle`, on `handle`'s engine.
inline fn dispatch(comptime fn_name: []const u8, handle: anytype, args: anytype) ReturnType(@TypeOf(@field(manifold_driver.driver, fn_name))) {
    return dispatchOn(fn_name, handle.engine, .{handle} ++ args);
}

// Solids are created under the active config (`CAD.config`); everything derived from one
// keeps the settings it was created with.

/// The solid with nothing in it. Only Manifold has one (kernel.supports(engine, .empty)).
pub inline fn empty(config: *const EngineConfig) ?geom.GeometryHandle {
    return dispatchOn("emptyFn", config.engine, .{config});
}

pub inline fn emptySketch(config: *const EngineConfig) ?geom.CrossSectionHandle {
    return dispatchOn("emptySketchFn", config.engine, .{config});
}

pub inline fn cube(config: *const EngineConfig, x: f64, y: f64, z: f64, center: bool) ?geom.GeometryHandle {
    return dispatchOn("cubeFn", config.engine, .{ config, x, y, z, center });
}

pub inline fn cylinder(config: *const EngineConfig, r1: f64, r2: f64, height: f64, center: bool, segments: i32) ?geom.GeometryHandle {
    return dispatchOn("cylinderFn", config.engine, .{ config, r1, r2, height, center, segments });
}

pub inline fn sphere(config: *const EngineConfig, radius: f64, segments: i32) ?geom.GeometryHandle {
    return dispatchOn("sphereFn", config.engine, .{ config, radius, segments });
}

pub inline fn square(config: *const EngineConfig, x: f64, y: f64, center: bool) ?geom.CrossSectionHandle {
    return dispatchOn("squareFn", config.engine, .{ config, x, y, center });
}

pub inline fn circle(config: *const EngineConfig, radius: f64, segments: i32) ?geom.CrossSectionHandle {
    return dispatchOn("circleFn", config.engine, .{ config, radius, segments });
}

// How many vertices a round primitive will have, to be checked against the vertex limit
// before it is built: a mesh's follow from `segments`, an exact shape has none to count.

pub inline fn sphereVertices(config: *const EngineConfig, segments: i32) usize {
    return dispatchOn("sphereVerticesFn", config.engine, .{segments});
}

pub inline fn cylinderVertices(config: *const EngineConfig, r1: f64, r2: f64, segments: i32) usize {
    return dispatchOn("cylinderVerticesFn", config.engine, .{ r1, r2, segments });
}

pub inline fn circleVertices(config: *const EngineConfig, segments: i32) usize {
    return dispatchOn("circleVerticesFn", config.engine, .{segments});
}

pub inline fn polygon(config: *const EngineConfig, allocator: std.mem.Allocator, pts: [][2]f64) ?geom.CrossSectionHandle {
    return dispatchOn("polygonFn", config.engine, .{ config, allocator, pts });
}

/// The solid a closed mesh bounds, wound outward whichever way its faces are given: a mesh
/// whose signed volume (in f64) is negative has every face turned around before either
/// engine sees it. Manifold built such a mesh, measured it and built it again turned, and
/// the B-Rep engine kept it as given, an inside-out solid (a STEP whose planes face into it).
pub fn polyhedron(config: *const EngineConfig, allocator: std.mem.Allocator, points: []const [3]f64, faces: []const [3]u32) ?geom.GeometryHandle {
    // Six times the volume, each face's tetrahedron to a corner of the mesh: about one of
    // its own points, a mesh far from the origin doesn't sum large terms that cancel
    var signed: f64 = 0;
    for (faces) |f| {
        for (f) |i| if (i >= points.len) return null;
        const a = vec3.sub(points[f[0]], points[0]);
        signed += vec3.dot(a, vec3.cross(vec3.sub(points[f[1]], points[0]), vec3.sub(points[f[2]], points[0])));
    }
    if (signed >= 0) return dispatchOn("polyhedronFn", config.engine, .{ config, allocator, points, faces });
    const outward = allocator.alloc([3]u32, faces.len) catch return null;
    defer allocator.free(outward);
    for (faces, outward) |f, *turned| turned.* = .{ f[0], f[2], f[1] };
    return dispatchOn("polyhedronFn", config.engine, .{ config, allocator, points, @as([]const [3]u32, outward) });
}

pub inline fn polygonsEvenOdd(config: *const EngineConfig, allocator: std.mem.Allocator, contours: []const []const [2]f64) ?geom.CrossSectionHandle {
    return dispatchOn("polygonsEvenOddFn", config.engine, .{ config, allocator, contours });
}

/// The sketch a closed path of lines, arcs and cubic curves from `start` encloses, filled by
/// the even-odd rule (a Path's `close`, `polygon(round_r:)` and `chamfer:`): the exact
/// engine keeps its lines and arcs (a cubic curve is chorded by its count in `chords` on
/// both engines, until free-form curves), the mesh engine the polygon of `chords` chords
/// per segment, as the leaf chorded it before the exact engine had arcs.
pub inline fn closedPath(config: *const EngineConfig, allocator: std.mem.Allocator, start: [2]f64, segments: []const path_mod.Segment, chords: []const u32) ?geom.CrossSectionHandle {
    return dispatchOn("closedPathFn", config.engine, .{ config, allocator, start, segments, chords });
}

/// A rectangle with rounded corners (`square(round_r:)`, the profile of `cube(round_r:)`):
/// exact arcs on the exact engine, the share of `rect.segments` a quarter gets on the mesh
/// engine.
pub inline fn roundedSquare(config: *const EngineConfig, allocator: std.mem.Allocator, rect: rounded_rect.RoundedRect) ?geom.CrossSectionHandle {
    return dispatchOn("roundedSquareFn", config.engine, .{ config, allocator, rect });
}

pub inline fn translate(handle: geom.GeometryHandle, x: f64, y: f64, z: f64) ?geom.GeometryHandle {
    return dispatch("translateFn", handle, .{ x, y, z });
}

pub inline fn rotate(handle: geom.GeometryHandle, x: f64, y: f64, z: f64) ?geom.GeometryHandle {
    return dispatch("rotateFn", handle, .{ x, y, z });
}

pub inline fn scale(handle: geom.GeometryHandle, x: f64, y: f64, z: f64) ?geom.GeometryHandle {
    return dispatch("scaleFn", handle, .{ x, y, z });
}

pub inline fn mirror(handle: geom.GeometryHandle, nx: f64, ny: f64, nz: f64) ?geom.GeometryHandle {
    return dispatch("mirrorFn", handle, .{ nx, ny, nz });
}

pub inline fn transformMatrix(handle: geom.GeometryHandle, mat: [12]f64) ?geom.GeometryHandle {
    return dispatch("transformMatrixFn", handle, .{mat});
}

pub inline fn boolean(a: geom.GeometryHandle, b: geom.GeometryHandle, op: BooleanOp) ?geom.GeometryHandle {
    if (a.engine != b.engine) return null;
    return dispatch("booleanFn", a, .{ b, op });
}

pub inline fn setMaterial(handle: geom.GeometryHandle, material_id: u32) ?geom.GeometryHandle {
    return dispatch("setMaterialFn", handle, .{material_id});
}

pub inline fn extrude(cs: geom.CrossSectionHandle, height: f64, slices: i32, twist_degrees: f64, scale_x: f64, scale_y: f64) ?geom.GeometryHandle {
    return dispatch("extrudeFn", cs, .{ height, slices, twist_degrees, scale_x, scale_y });
}

pub inline fn revolve(cs: geom.CrossSectionHandle, segments: i32, revolve_degrees: f64) ?geom.GeometryHandle {
    return dispatch("revolveFn", cs, .{ segments, revolve_degrees });
}

/// `segments`: how many a full circle of round joins gets (the kernel's own default was
/// used, whatever the script's resolution).
pub inline fn offset(cs: geom.CrossSectionHandle, delta: f64, join_type: u8, segments: i32, miter_limit: f64) ?geom.CrossSectionHandle {
    return dispatch("offsetFn", cs, .{ delta, join_type, segments, miter_limit });
}

pub inline fn crossSectionBoolean(a: geom.CrossSectionHandle, b: geom.CrossSectionHandle, op: BooleanOp) ?geom.CrossSectionHandle {
    if (a.engine != b.engine) return null;
    return dispatch("crossSectionBooleanFn", a, .{ b, op });
}

/// `op` over two or more sketches of one engine in one call: their union, or the first less
/// (or cut by) the rest.
pub inline fn crossSectionBatchBoolean(allocator: std.mem.Allocator, sketches: []const geom.CrossSectionHandle, op: BooleanOp) ?geom.CrossSectionHandle {
    if (sketches.len < 2) return null;
    for (sketches) |cs| if (cs.engine != sketches[0].engine) return null;
    return dispatchOn("crossSectionBatchBooleanFn", sketches[0].engine, .{ allocator, sketches, op });
}

pub inline fn crossSectionArea(handle: geom.CrossSectionHandle) f64 {
    return dispatch("crossSectionAreaFn", handle, .{});
}

/// The box around a sketch, or null for an empty one (it was ±infinity).
pub inline fn crossSectionBounds(handle: geom.CrossSectionHandle) ?geom.Rect2D {
    return dispatch("crossSectionBoundsFn", handle, .{});
}

/// How many vertices a sketch's contours have.
pub inline fn crossSectionNumVerts(handle: geom.CrossSectionHandle) usize {
    return dispatch("crossSectionNumVertsFn", handle, .{});
}

/// A sketch's outlines (geom.Contours; none for an empty sketch), owned by `allocator`;
/// null when the engine can't give them (supports(engine, .sketch_contours)).
pub inline fn crossSectionContours(allocator: std.mem.Allocator, handle: geom.CrossSectionHandle) ?geom.Contours {
    return dispatch("crossSectionContoursFn", handle, .{allocator});
}

/// A sketch's outlines for a drawing: as `crossSectionContours`, but an arc the engine keeps
/// exact (the B-Rep engine's) is one edge with its circle in `arcs`; the mesh engine's are
/// its chords, as it was given them. Same feature.
pub inline fn crossSectionOutlines(allocator: std.mem.Allocator, handle: geom.CrossSectionHandle) ?geom.Contours {
    return dispatch("crossSectionOutlinesFn", handle, .{allocator});
}

/// Whether `pt` lies in the sketch's region, boundary included (within `tolerance`).
/// Null when the engine cannot answer.
/// Why `handle` is not a valid solid, or null if it is. Every freshly computed result is
/// checked (dag_evaluator), so invalid meshes surface as errors instead of empty exports.
pub inline fn problem(handle: geom.GeometryHandle) ?[]const u8 {
    return dispatch("problemFn", handle, .{});
}

/// Why the last operation on this thread returned null, or NaN for a measure, from the engine
/// that kept a reason (the B-Rep engine's first finding; the mesh engine keeps none), once; null
/// when none did. Another operation, of either engine, forgets it: a hover's refused measure
/// left its reason to the next shape's overflow, another shape's failure.
pub fn takeFailure() ?[]const u8 {
    inline for (comptime std.enums.values(geom.EngineType)) |engine| {
        if (dispatchOn("takeFailureFn", engine, .{})) |why| return why;
    }
    return null;
}

pub inline fn crossSectionContainsPoint(handle: geom.CrossSectionHandle, pt: [2]f64, tolerance: f64) ?bool {
    return dispatch("crossSectionContainsPointFn", handle, .{ pt, tolerance });
}

/// Whether the sketch is a single convex outline; null when the engine can't tell.
pub inline fn crossSectionIsConvex(handle: geom.CrossSectionHandle) ?bool {
    return dispatch("crossSectionIsConvexFn", handle, .{});
}

pub inline fn crossSectionTransform(cs: geom.CrossSectionHandle, mat: [6]f64) ?geom.CrossSectionHandle {
    return dispatch("crossSectionTransformFn", cs, .{mat});
}

pub inline fn hull(handle: geom.GeometryHandle) ?geom.GeometryHandle {
    return dispatch("hullFn", handle, .{});
}

/// The solid shrunk by `radius` on every side (an erosion: a Solid's offset inward), its
/// rounding sphere drawn with `segments`.
pub inline fn erode(handle: geom.GeometryHandle, radius: f64, segments: i32) ?geom.GeometryHandle {
    return dispatch("erodeFn", handle, .{ radius, segments });
}

/// What `erode` builds on the way (its Minkowski sum) costs, in vertices, to be checked
/// against the vertex limit before it does.
pub inline fn erodeVertices(handle: geom.GeometryHandle, segments: i32) usize {
    return dispatch("erodeVerticesFn", handle, .{segments});
}

pub inline fn minkowski(a: geom.GeometryHandle, b: geom.GeometryHandle) ?geom.GeometryHandle {
    if (a.engine != b.engine) return null;
    return dispatch("minkowskiFn", a, .{b});
}

pub inline fn trimByPlane(handle: geom.GeometryHandle, nx: f64, ny: f64, nz: f64, offset_dist: f64) ?geom.GeometryHandle {
    return dispatch("trimByPlaneFn", handle, .{ nx, ny, nz, offset_dist });
}

pub inline fn slice(handle: geom.GeometryHandle, height: f64) ?geom.CrossSectionHandle {
    return dispatch("sliceFn", handle, .{height});
}

pub inline fn project(handle: geom.GeometryHandle) ?geom.CrossSectionHandle {
    return dispatch("projectFn", handle, .{});
}

pub inline fn genus(handle: geom.GeometryHandle) i32 {
    return dispatch("genusFn", handle, .{});
}

/// The box around a solid; null for an empty one (numVerts 0) or one the engine can't
/// bound.
pub inline fn boundingBox(handle: geom.GeometryHandle) ?geom.BoundingBox {
    return dispatch("boundingBoxFn", handle, .{});
}

pub inline fn volume(handle: geom.GeometryHandle) f64 {
    return dispatch("volumeFn", handle, .{});
}

/// Where the solid balances: by its exact faces on the B-Rep engine, by its mesh on the mesh
/// engine. `allocator` holds what is worked with.
pub inline fn centerOfMass(allocator: std.mem.Allocator, handle: geom.GeometryHandle) geom.CenterOfMass {
    return dispatchOn("centerOfMassFn", handle.engine, .{ allocator, handle });
}

pub inline fn surfaceArea(handle: geom.GeometryHandle) f64 {
    return dispatch("surfaceAreaFn", handle, .{});
}

/// Whether `pt` lies in the solid, closed within `config`'s tolerance (the settings it is
/// measured under); null when the kernel couldn't tell, its scratch in `allocator`.
pub inline fn containsPoint(allocator: std.mem.Allocator, handle: geom.GeometryHandle, config: *const EngineConfig, pt: [3]f64) ?bool {
    return dispatchOn("containsPointFn", handle.engine, .{ allocator, handle, config, pt });
}

pub inline fn minGap(a: geom.GeometryHandle, b: geom.GeometryHandle, sl: f64) f64 {
    if (a.engine != b.engine) return 0.0;
    return dispatch("minGapFn", a, .{ b, sl });
}

pub inline fn numVerts(handle: geom.GeometryHandle) usize {
    return dispatch("numVertsFn", handle, .{});
}

/// Whether the solid holds nothing: a mesh of no vertices, which has no box and no volume.
/// Each caller asked `numVerts` itself, and `empty?` asked the volume, which a B-Rep solid
/// can't give.
pub inline fn isEmpty(handle: geom.GeometryHandle) bool {
    return numVerts(handle) == 0;
}

/// The bytes of memory the solid's own data takes, for the memory limit (VM.geometry_bytes):
/// its mesh's or its body's tables, worked out from what it holds, the same on every
/// platform; not what the allocator rounds them to, nor what an operation uses while it
/// runs. Of an evaluated solid: asking a lazy one would make it evaluate.
pub inline fn byteSize(handle: geom.GeometryHandle) usize {
    return dispatch("byteSizeFn", handle, .{});
}

/// byteSize, of a sketch.
pub inline fn crossSectionByteSize(handle: geom.CrossSectionHandle) usize {
    return dispatch("crossSectionByteSizeFn", handle, .{});
}

/// How many triangles the solid's mesh has, without building the mesh; null for an engine
/// that has no mesh of its own (kernel.supports(engine, .mesh)).
pub inline fn numTris(handle: geom.GeometryHandle) ?usize {
    return dispatch("numTrisFn", handle, .{});
}

/// Feeds what `handle` is to `hasher`, for telling whether an output changed: the mesh engine's
/// solid by its mesh (positions, material slots and triangles), the exact one's by its faces, edges
/// and settings, of which its mesh is made, so that none is made to tell.
pub fn hashShape(hasher: *std.hash.Wyhash, allocator: std.mem.Allocator, handle: geom.GeometryHandle) error{MeshExtractionFailed}!void {
    if (handle.engine == .brep_native) return brep_driver.hashSolid(hasher, handle);
    const mesh = getMesh(allocator, handle) orelse return error.MeshExtractionFailed;
    defer allocator.free(mesh.vert_props);
    defer allocator.free(mesh.tri_verts);
    hasher.update(std.mem.sliceAsBytes(mesh.vert_props));
    hasher.update(std.mem.sliceAsBytes(mesh.tri_verts));
}

/// Deep copy; the caller owns the returned handle.
pub inline fn clone(handle: geom.GeometryHandle) ?geom.GeometryHandle {
    return dispatch("cloneFn", handle, .{});
}

pub fn destruct(handle: geom.GeometryHandle) void {
    dispatch("destructFn", handle, .{});
}

/// Deep copy of a sketch; the caller owns the returned handle.
pub inline fn cloneCrossSection(handle: geom.CrossSectionHandle) ?geom.CrossSectionHandle {
    return dispatch("cloneCrossSectionFn", handle, .{});
}

pub inline fn destructCrossSection(handle: geom.CrossSectionHandle) void {
    dispatch("destructCrossSectionFn", handle, .{});
}

pub inline fn batchBoolean(allocator: std.mem.Allocator, objs: []const geom.GeometryHandle, op: BooleanOp) ?geom.GeometryHandle {
    if (objs.len == 0) return null;
    // A single operand still yields a fresh handle (single-owner rule).
    if (objs.len == 1) return clone(objs[0]);
    if (!allSameEngine(objs[0].engine, objs)) return null;

    return dispatchOn("batchBooleanFn", objs[0].engine, .{ allocator, objs, op });
}

pub inline fn batchHull(allocator: std.mem.Allocator, objs: []const geom.GeometryHandle) ?geom.GeometryHandle {
    if (objs.len == 0) return null;
    if (objs.len == 1) return hull(objs[0]);
    if (!allSameEngine(objs[0].engine, objs)) return null;

    return dispatchOn("batchHullFn", objs[0].engine, .{ allocator, objs });
}

/// The convex hull of the sketches together (one or more, all of one engine).
pub inline fn crossSectionHull(allocator: std.mem.Allocator, sketches: []const geom.CrossSectionHandle) ?geom.CrossSectionHandle {
    if (sketches.len == 0) return null;
    for (sketches) |cs| if (cs.engine != sketches[0].engine) return null;
    return dispatchOn("crossSectionHullFn", sketches[0].engine, .{ allocator, sketches });
}

pub inline fn loft(engine: geom.EngineType, allocator: std.mem.Allocator, a: geom.CrossSectionHandle, b: geom.CrossSectionHandle, height: f64) ?geom.GeometryHandle {
    if (a.engine != engine or b.engine != engine) return null;
    return dispatchOn("loftFn", engine, .{ allocator, a, b, height });
}

pub inline fn decompose(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?[]geom.GeometryHandle {
    return dispatchOn("decomposeFn", handle.engine, .{ allocator, handle });
}

/// Returns a new simplified handle, falling back to a copy of the input if
/// simplification fails; null only if even the copy fails.
pub inline fn simplify(handle: geom.GeometryHandle, tolerance: f64) ?geom.GeometryHandle {
    return dispatch("simplifyFn", handle, .{tolerance}) orelse clone(handle);
}

pub inline fn queryFaces(allocator: std.mem.Allocator, handle: geom.GeometryHandle, direction: [3]f64, tolerance: f64) ?[]geom.FaceHandle {
    return dispatchOn("queryFacesFn", handle.engine, .{ allocator, handle, direction, tolerance });
}

pub inline fn rayCast(alloc: std.mem.Allocator, handle: geom.GeometryHandle, o: [3]f64, e: [3]f64) ?[]geom.RayHit {
    return dispatchOn("rayCastFn", handle.engine, .{ alloc, handle, o, e });
}

pub inline fn getMesh(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?geom.Mesh {
    return dispatchOn("getMeshFn", handle.engine, .{ allocator, handle });
}

/// `getMesh`'s mesh with each vertex's surface vertex (`geom.MergedMesh`): the vertices the
/// engine split where properties change, merged again by what the engine knows of them,
/// never by position (solids touching at a point keep a vertex each there).
pub inline fn getMeshMerged(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?geom.MergedMesh {
    return dispatchOn("getMeshMergedFn", handle.engine, .{ allocator, handle });
}

/// The mesh a viewer shows while the part is being edited: the part's own mesh when the
/// engine has it at hand, else one bounded by the engine's preview budget and marked
/// `provisional` (the B-Rep engine; the mesh engine's parts are their mesh). Never for a
/// file.
pub inline fn getPreviewMesh(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?geom.Mesh {
    return dispatchOn("getPreviewMeshFn", handle.engine, .{ allocator, handle });
}

/// Whether the preview mesh the engine has at hand for `handle` is a provisional one (cut
/// short by its preview budget, the part's own mesh not built yet).
pub inline fn previewIsProvisional(handle: geom.GeometryHandle) bool {
    return dispatch("previewIsProvisionalFn", handle, .{});
}

/// What is wrong with the mesh the engine has at hand for `handle`, a file's or a preview's; null
/// for nothing, and where none was built. One that `refuses` is a picture: `getMesh` returned
/// null for it, and a preview shows it and should say so; any other goes with a word.
pub inline fn meshFlaw(handle: geom.GeometryHandle) ?geom.MeshFlaw {
    return dispatch("meshFlawFn", handle, .{});
}

pub fn exportStep(allocator: std.mem.Allocator, handles: []const geom.GeometryHandle) ![]const u8 {
    return brep_driver.exportStep(allocator, handles);
}
