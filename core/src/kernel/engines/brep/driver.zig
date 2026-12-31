//! The Locus B-Rep engine's kernel driver: `driver` maps each kernel operation onto Locus
//! (solids and sketches as `BrepSolid`, a Locus body), and `supports` says which ones Locus
//! implements so far, so the others become errors instead of wrong geometry. Also writes
//! STEP (`exportStep`).

const std = @import("std");
const kernel = @import("../../kernel.zig");
const interrupt = @import("../../interrupt.zig");
const geom = @import("../../../core/geometry_handle.zig");
const engine_config = @import("../../../core/engine_config.zig");
const path_mod = @import("../../../core/path.zig");
const rounded_rect = @import("../../../core/rounded_rect.zig");
const bezier = @import("../../../core/bezier.zig");
const locus = @import("locus");
const parallel_binding = @import("../../../bindings/parallel.zig");

/// The threads Locus's operations may split work over: oneTBB's (src/bindings/parallel.zig).
pub const parallel = parallel_binding.parallel;

/// What Locus allocates its bodies with. The driver interface carries no allocator, so this
/// is libc's general-purpose allocator.
const backend_allocator = std.heap.c_allocator;

/// Where every operation on this thread sends the body after each of its phases, as JSON
/// (Locus's trace, architecture §12): set by `kupcad dev brep-trace` around one script's
/// run (tools/dev/brep_trace.zig), null otherwise. The driver interface carries no options
/// of the host's, so the sink is the thread's.
threadlocal var trace_sink: ?locus.diagnostics.Trace = null;

/// Sets the trace sink of every operation on this thread, until set to null again.
pub fn setTrace(sink: ?locus.diagnostics.Trace) void {
    trace_sink = sink;
}

/// Why the last operation on this thread returned null, as Locus's first finding, until
/// `takeFailureImpl` reads it: the driver interface answers a failure with null, and this
/// carries the reason into the script's error (`VM.kernelFailed`). Empty after a failure
/// with no finding (memory). As long as Locus's longest finding: never cut.
threadlocal var last_failure: [locus.diagnostics.MAX_FINDING_BYTES]u8 = undefined;
threadlocal var last_failure_len: usize = 0;

fn remember(diag: *const locus.Diagnostics) void {
    last_failure_len = 0;
    const finding = diag.first() orelse return;
    var w: std.Io.Writer = .fixed(&last_failure);
    // `MAX_FINDING_BYTES` holds any finding (Locus's diagnostics_test.zig)
    finding.format(&w) catch unreachable;
    last_failure_len = w.buffered().len;
}

/// Drops the reason kept, whoever left it unread: an operation is about to start
/// (kernel.zig's `dispatchOn`).
pub fn forgetFailure() void {
    last_failure_len = 0;
}

/// The reason the last operation failed, once; valid until the next operation.
fn takeFailureImpl() ?[]const u8 {
    if (last_failure_len == 0) return null;
    defer last_failure_len = 0;
    return last_failure[0..last_failure_len];
}

const Affine = locus.math.mat.Affine;
const Body = locus.Body;
/// A trace sink, as `setTrace` takes it.
pub const Trace = locus.diagnostics.Trace;

/// What a part keeps of the settings it was built under: the bounds on Locus's iterations
/// and the resolution its curves are cut at when a mesh or a drawing asks.
pub const Settings = struct {
    limits: locus.Limits,
    resolution: locus.Resolution,

    fn of(config: *const engine_config.EngineConfig) Settings {
        return .{ .limits = limits(config), .resolution = config.resolution };
    }
};

/// The caps of a preview mesh (research/solidcraft.md §2): interior points per edge, per
/// face and per body; a part within them gets its full mesh.
pub const PREVIEW_BUDGET: locus.mesh.tessellate.Budget = .{ .points_per_edge = 32, .points_per_face = 4096, .points_per_body = 1 << 18 };

/// A solid or a sketch of the B-Rep engine: a Locus body with the settings it was built
/// under, and its meshes once built (the body never changes, so a mesh built once serves
/// every later ask: the viewer's, an export's, a count's).
pub const BrepSolid = struct {
    body: Body,
    settings: Settings,
    /// The mesh at the part's resolution, once asked for.
    mesh: ?locus.mesh.tessellate.Mesh = null,
    /// The preview mesh under `PREVIEW_BUDGET`, when a preview asked before any export did
    /// and the budget cut it short (else `mesh` serves the preview too).
    preview: ?locus.mesh.tessellate.Mesh = null,
    /// The faces' boxes and BVH the queries descend (`contains?`, `ray_cast`, the viewer's
    /// ray at every pointer move), once asked for.
    index: ?locus.query.FaceIndex = null,

    /// Takes `body` into a new handle; on failure the body is freed.
    pub fn create(body: Body, settings: Settings) !*BrepSolid {
        const self = backend_allocator.create(BrepSolid) catch |e| {
            var b = body;
            b.deinit();
            return e;
        };
        self.* = .{ .body = body, .settings = settings };
        return self;
    }

    pub fn destroy(self: *BrepSolid) void {
        if (self.mesh) |*m| m.deinit(backend_allocator);
        if (self.preview) |*m| m.deinit(backend_allocator);
        if (self.index) |*i| i.deinit(backend_allocator);
        self.body.deinit();
        backend_allocator.destroy(self);
    }

    /// An independent copy: the same body, index for index.
    pub fn clone(self: *const BrepSolid) !*BrepSolid {
        return create(try self.body.clone(backend_allocator), self.settings);
    }

    fn options(self: *const BrepSolid) locus.Options {
        // Locus stops between its phases, and every few hundred inner steps, once the run's
        // interrupt is asked to (interrupt.zig)
        const cancel = if (interrupt.current) |run| &run.stop else null;
        return .{ .limits = self.settings.limits, .cancel = cancel, .parallel = parallel, .trace = trace_sink };
    }
};

/// The Locus tolerance for solids built under `config`: every distance tolerance follows
/// the one `tolerance` (its `zone`); the angular one compares unit directions and never
/// scales with the model.
pub fn tolerance(config: *const engine_config.EngineConfig) locus.Tolerance {
    return locus.Tolerance.fromZone(config.tolerance);
}

/// The bounds on Locus's iterations under `config`.
pub fn limits(config: *const engine_config.EngineConfig) locus.Limits {
    return .{ .newton_trials = config.brep.max_newton_trials, .marching_steps = config.brep.max_marching_steps };
}

pub fn exportStep(allocator: std.mem.Allocator, handles: []const geom.GeometryHandle) ![]const u8 {
    // A solid of several pieces with voids is written by its parts: which piece holds each
    // void is Locus's `decompose`, a query the writer does not make
    const parts = try allocator.alloc([]Body, handles.len);
    defer allocator.free(parts);
    @memset(parts, &.{});
    defer for (parts) |pieces| {
        for (pieces) |*piece| piece.deinit();
        allocator.free(pieces);
    };
    for (handles, parts) |h, *pieces| {
        // Never skipped: a part left out is a wrong file (callers refuse mesh parts first,
        // exporters/export.zig requireExactParts).
        if (h.engine != .brep_native) return error.NotExactGeometry;
        const solid = solidOf(h.ptr);
        if (locus.io.step_write.writesWhole(&solid.body)) continue;
        var diag = locus.Diagnostics.init(allocator);
        defer diag.deinit();
        pieces.* = locus.construct.decompose.decompose(allocator, &solid.body, solid.options(), &diag) catch |err| {
            remember(&diag);
            return err;
        };
    }
    var bodies = std.ArrayList(*const Body).empty;
    defer bodies.deinit(allocator);
    for (handles, parts) |h, pieces| {
        if (pieces.len == 0) {
            try bodies.append(allocator, &solidOf(h.ptr).body);
        } else for (pieces) |*piece| try bodies.append(allocator, piece);
    }
    if (bodies.items.len == 0) return error.NoGeometry;
    const written = try locus.io.step_write.writeReported(allocator, bodies.items);
    errdefer allocator.free(written.text);
    // The writer's report (counts, the exchange error bound) is the trace's last file
    const options: locus.Options = .{ .trace = trace_sink };
    try locus.io.trace.data(allocator, &options, "export_step", "report", written.report);
    return written.text;
}

/// Whether any face of the solid lies on a curved surface. The hull is built from the
/// solid's vertices, which is the true hull only when every face is flat.
pub fn hasCurvedFaces(handle: geom.GeometryHandle) bool {
    const body = &solidOf(handle.ptr).body;
    for (body.faces.items) |f| {
        if (!f.flags.tombstone and f.surface.kind != .plane) return true;
    }
    return false;
}

/// What Locus implements so far: boxes, cylinders, cones, spheres, polyhedra, sketches (square,
/// circle, polygon, even-odd polygons, closed paths and rounded rectangles with their arcs
/// exact), sketch booleans, offsets, hulls (exact, arcs and all), outlines, containment and
/// convexity, extrusions (no twist or taper) and revolutions (of a sketch on one side of the
/// axis), their volume, area, genus and box (a sketch's area and box too), hulls of flat-faced
/// solids, every rigid move, uniform scale and mirror, meshes, a solid's point containment, ray
/// casts, gaps and faces by direction, plane sections (`slice`), materials (each face's
/// attribute, in the meshes as the mesh engine's), and STEP export. Everything else is refused
/// before the driver runs (kernel.Feature), never answered with a stand-in.
pub fn supports(feature: kernel.Feature) bool {
    return switch (feature) {
        .transform, .sphere, .cone, .extrude, .revolve, .volume, .surface_area, .genus, .bounding_box, .sketch_measure, .sketch_boolean, .offset, .sketch_hull, .sketch_contours, .sketch_contains, .mesh, .contains_point, .ray_cast, .min_gap, .faces, .slice, .materials => true,
        // Booleans and plane cuts of solids with flat faces (M4); a curved operand is
        // refused by the caller (`curved_boolean`, M5)
        .boolean, .trim_by_plane, .decompose, .empty => true,
        .curved_boolean,
        .loft,
        .curved_solid_hull,
        .extrude_twist,
        .extrude_scale,
        .minkowski,
        .project,
        => false,
    };
}

pub const driver = struct {
    pub const problemFn = problemImpl;
    pub const takeFailureFn = takeFailureImpl;
    pub const emptyFn = emptyImpl;
    pub const emptySketchFn = emptySketchImpl;
    pub const cubeFn = cubeImpl;
    pub const cylinderFn = cylinderImpl;
    pub const sphereFn = sphereImpl;
    pub const booleanFn = booleanImpl;
    pub const batchBooleanFn = batchBooleanImpl;
    pub const translateFn = translateImpl;
    pub const rotateFn = rotateImpl;
    pub const scaleFn = scaleImpl;
    pub const squareFn = squareImpl;
    pub const circleFn = circleImpl;
    pub const polyhedronFn = polyhedronImpl;
    pub const polygonsEvenOddFn = polygonsEvenOddImpl;
    pub const closedPathFn = closedPathImpl;
    pub const roundedSquareFn = roundedSquareImpl;
    pub const extrudeFn = extrudeImpl;
    pub const revolveFn = revolveImpl;
    pub const sliceFn = sliceImpl;
    pub const projectFn = projectImpl;
    pub const mirrorFn = mirrorImpl;
    pub const hullFn = hullImpl;
    pub const batchHullFn = batchHullImpl;
    pub const loftFn = loftImpl;
    pub const decomposeFn = decomposeImpl;
    pub const trimByPlaneFn = trimByPlaneImpl;
    pub const crossSectionBooleanFn = crossSectionBooleanImpl;
    pub const crossSectionHullFn = crossSectionHullImpl;
    pub const crossSectionBatchBooleanFn = crossSectionBatchBooleanImpl;
    pub const erodeFn = erodeImpl;
    pub const erodeVerticesFn = erodeVerticesImpl;
    pub const sphereVerticesFn = sphereVerticesImpl;
    pub const cylinderVerticesFn = cylinderVerticesImpl;
    pub const circleVerticesFn = circleVerticesImpl;
    pub const genusFn = genusImpl;
    pub const transformMatrixFn = transformMatrixImpl;
    pub const minkowskiFn = minkowskiImpl;
    pub const offsetFn = offsetImpl;
    pub const crossSectionTransformFn = crossSectionTransformImpl;
    pub const boundingBoxFn = boundingBoxImpl;
    pub const crossSectionAreaFn = crossSectionAreaImpl;
    pub const crossSectionBoundsFn = crossSectionBoundsImpl;
    pub const crossSectionNumVertsFn = crossSectionNumVertsImpl;
    pub const crossSectionContoursFn = crossSectionContoursImpl;
    pub const crossSectionOutlinesFn = crossSectionOutlinesImpl;
    pub const crossSectionContainsPointFn = crossSectionContainsPointImpl;
    pub const crossSectionIsConvexFn = crossSectionIsConvexImpl;
    pub const queryFacesFn = queryFacesImpl;
    pub const volumeFn = volumeImpl;
    pub const surfaceAreaFn = surfaceAreaImpl;
    pub const centerOfMassFn = centerOfMassImpl;
    pub const getMeshFn = getMeshImpl;
    pub const getPreviewMeshFn = getPreviewMeshImpl;
    pub const getMeshMergedFn = getMeshMergedImpl;
    pub const previewIsProvisionalFn = previewIsProvisionalImpl;
    pub const meshFlawFn = meshFlawImpl;
    pub const containsPointFn = containsPointImpl;
    pub const minGapFn = minGapImpl;
    pub const rayCastFn = rayCastImpl;
    pub const polygonFn = polygonImpl;
    pub const numVertsFn = numVertsImpl;
    pub const numTrisFn = numTrisImpl;
    pub const byteSizeFn = byteSizeImpl;
    pub const crossSectionByteSizeFn = crossSectionByteSizeImpl;
    pub const simplifyFn = simplifyImpl;
    pub const cloneFn = cloneImpl;
    pub const cloneCrossSectionFn = cloneCrossSectionImpl;
    pub const destructFn = destructImpl;
    pub const destructCrossSectionFn = destructCrossSectionImpl;
    pub const setMaterialFn = setMaterialImpl;
};

// --- building ---

/// A new handle of kind `Handle` around the body `make` builds (given the allocator, the
/// tolerance, then `args`, then the diagnostics); null when Locus refuses, nothing kept.
fn build(comptime Handle: type, config: *const engine_config.EngineConfig, comptime make: anytype, args: anytype) ?Handle {
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = @call(.auto, make, .{ backend_allocator, tolerance(config) } ++ args ++ .{&diag}) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, Settings.of(config)) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The solid at `ptr` under `affine`, as a new handle of kind `Handle`; null when Locus
/// refuses (a non-uniform scale of a curved part), nothing kept.
fn transformed(comptime Handle: type, ptr: *anyopaque, affine: Affine) ?Handle {
    const src = solidOf(ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.construct.transform.transform(backend_allocator, &src.body, &affine, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, src.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

fn solidOf(ptr: *anyopaque) *BrepSolid {
    return @ptrCast(@alignCast(ptr));
}

fn cubeImpl(config: *const engine_config.EngineConfig, x: f64, y: f64, z: f64, center: bool) ?geom.GeometryHandle {
    return build(geom.GeometryHandle, config, locus.construct.primitives.box, .{ x, y, z, center });
}

/// A cylinder, or a cone when the radii differ (an apex where one is 0); the exact surface
/// needs no `segments`.
fn cylinderImpl(config: *const engine_config.EngineConfig, r1: f64, r2: f64, height: f64, center: bool, segments: i32) ?geom.GeometryHandle {
    _ = segments;
    if (r2 == r1) return build(geom.GeometryHandle, config, locus.construct.primitives.cylinder, .{ r1, height, center });
    return build(geom.GeometryHandle, config, locus.construct.primitives.cone, .{ r1, r2, height, center });
}

/// The exact sphere: two hemispheres; `segments` is the mesh engine's.
fn sphereImpl(config: *const engine_config.EngineConfig, radius: f64, segments: i32) ?geom.GeometryHandle {
    _ = segments;
    return build(geom.GeometryHandle, config, locus.construct.primitives.sphere, .{radius});
}

fn squareImpl(config: *const engine_config.EngineConfig, x: f64, y: f64, center: bool) ?geom.CrossSectionHandle {
    return build(geom.CrossSectionHandle, config, locus.construct.primitives.square, .{ x, y, center });
}

/// An exact circle: `segments` is the mesh engine's and the tessellation's, not the shape's.
fn circleImpl(config: *const engine_config.EngineConfig, radius: f64, segments: i32) ?geom.CrossSectionHandle {
    _ = segments;
    return build(geom.CrossSectionHandle, config, locus.construct.primitives.circle, .{radius});
}

/// The face an outline encloses, whichever way it runs (Locus turns a clockwise one around,
/// as Manifold fills either by the even-odd rule).
fn polygonImpl(config: *const engine_config.EngineConfig, allocator: std.mem.Allocator, pts: []const [2]f64) ?geom.CrossSectionHandle {
    _ = allocator;
    return build(geom.CrossSectionHandle, config, locus.construct.primitives.polygon, .{pts});
}

fn polyhedronImpl(config: *const engine_config.EngineConfig, allocator: std.mem.Allocator, pts: []const [3]f64, faces: []const [3]u32) ?geom.GeometryHandle {
    _ = allocator;
    return build(geom.GeometryHandle, config, locus.construct.primitives.polyhedron, .{ pts, faces });
}

fn polygonsEvenOddImpl(config: *const engine_config.EngineConfig, allocator: std.mem.Allocator, contours: []const []const [2]f64) ?geom.CrossSectionHandle {
    _ = allocator;
    return build(geom.CrossSectionHandle, config, locus.construct.primitives.polygonsEvenOdd, .{contours});
}

const OutlineEdge = locus.construct.primitives.OutlineEdge;

/// The exact sheet of a closed path: its lines and arcs as they are (an arc back to its own
/// start, a full circle, as two arcs), a cubic curve chorded by its count in `chords` as
/// the mesh engine chords it, and the end joined straight back to the start when the path
/// does not reach it. `chords` is otherwise the mesh engine's.
fn closedPathImpl(config: *const engine_config.EngineConfig, allocator: std.mem.Allocator, start: [2]f64, segments: []const path_mod.Segment, chords: []const u32) ?geom.CrossSectionHandle {
    var edges: std.ArrayList(OutlineEdge) = .empty;
    defer edges.deinit(allocator);
    var from = start;
    for (segments, chords) |segment, chord_count| {
        if (segment.arc) |arc| {
            const circle: locus.construct.primitives.OutlineArc = .{ .c = arc.center, .r = arc.radius, .ccw = segment.ccw };
            if (segment.to[0] == from[0] and segment.to[1] == from[1]) {
                const opposite: [2]f64 = .{ 2 * arc.center[0] - from[0], 2 * arc.center[1] - from[1] };
                edges.append(allocator, .{ .a = from, .b = opposite, .arc = circle }) catch return null;
                edges.append(allocator, .{ .a = opposite, .b = segment.to, .arc = circle }) catch return null;
            } else {
                edges.append(allocator, .{ .a = from, .b = segment.to, .arc = circle }) catch return null;
            }
        } else if (segment.cubic) |cubic| {
            const n: usize = @max(1, chord_count);
            var prev = from;
            for (1..n) |k| {
                const p = bezier.pointOn(from, cubic, segment.to, @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n)));
                edges.append(allocator, .{ .a = prev, .b = p }) catch return null;
                prev = p;
            }
            edges.append(allocator, .{ .a = prev, .b = segment.to }) catch return null;
        } else {
            edges.append(allocator, .{ .a = from, .b = segment.to }) catch return null;
        }
        from = segment.to;
    }
    if (from[0] != start[0] or from[1] != start[1]) edges.append(allocator, .{ .a = from, .b = start }) catch return null;
    const contours = [_][]const OutlineEdge{edges.items};
    return build(geom.CrossSectionHandle, config, locus.construct.primitives.outlines, .{&contours});
}

/// The exact sheet of a rectangle with rounded corners: four quarter arcs about the
/// corners' centres joined by the sides' straight parts (none when the corners meet, as
/// in a stadium or a disc); a radius of nothing is the plain rectangle.
fn roundedSquareImpl(config: *const engine_config.EngineConfig, allocator: std.mem.Allocator, rect: rounded_rect.RoundedRect) ?geom.CrossSectionHandle {
    _ = allocator;
    const r = rect.safeRadius();
    if (!(r > 0)) return build(geom.CrossSectionHandle, config, locus.construct.primitives.square, .{ rect.x, rect.y, rect.center });
    const corners = rect.corners();
    var edges: [8]OutlineEdge = undefined;
    // Each corner's arc from the side before it to the side after, counter-clockwise from
    // the bottom right: the ends are the centre moved along the axes, exact
    const steps = [4][2][2]f64{ .{ .{ 0, -1 }, .{ 1, 0 } }, .{ .{ 1, 0 }, .{ 0, 1 } }, .{ .{ 0, 1 }, .{ -1, 0 } }, .{ .{ -1, 0 }, .{ 0, -1 } } };
    for (corners, steps, 0..) |corner, step, i| {
        const c = corner.center;
        const a: [2]f64 = .{ c[0] + r * step[0][0], c[1] + r * step[0][1] };
        const b: [2]f64 = .{ c[0] + r * step[1][0], c[1] + r * step[1][1] };
        edges[2 * i] = .{ .a = a, .b = b, .arc = .{ .c = c, .r = r, .ccw = true } };
        const next = corners[(i + 1) % 4].center;
        const next_start: [2]f64 = .{ next[0] + r * steps[(i + 1) % 4][0][0], next[1] + r * steps[(i + 1) % 4][0][1] };
        edges[2 * i + 1] = .{ .a = b, .b = next_start };
    }
    const contours = [_][]const OutlineEdge{&edges};
    return build(geom.CrossSectionHandle, config, locus.construct.primitives.outlines, .{&contours});
}

// --- transforms ---

fn translateImpl(a: geom.GeometryHandle, x: f64, y: f64, z: f64) ?geom.GeometryHandle {
    return transformed(geom.GeometryHandle, a.ptr, Affine.translate(.{ x, y, z }));
}

/// Rotations about x, then y, then z, in degrees, as the mesh engine's.
fn rotateImpl(a: geom.GeometryHandle, x: f64, y: f64, z: f64) ?geom.GeometryHandle {
    return transformed(geom.GeometryHandle, a.ptr, Affine.rotateXyzDegrees(x, y, z));
}

fn scaleImpl(a: geom.GeometryHandle, x: f64, y: f64, z: f64) ?geom.GeometryHandle {
    return transformed(geom.GeometryHandle, a.ptr, Affine.scaleBy(.{ x, y, z }));
}

/// The kernel's 3×4 matrix is column-major: the images of the axes, then the translation.
fn transformMatrixImpl(a: geom.GeometryHandle, mat: [12]f64) ?geom.GeometryHandle {
    return transformed(geom.GeometryHandle, a.ptr, Affine.fromColumns(mat));
}

fn crossSectionTransformImpl(cs: geom.CrossSectionHandle, mat: [6]f64) ?geom.CrossSectionHandle {
    return transformed(geom.CrossSectionHandle, cs.ptr, Affine.fromColumns2d(mat));
}

/// Reflection in the plane through the origin with normal `(nx, ny, nz)`.
fn mirrorImpl(a: geom.GeometryHandle, nx: f64, ny: f64, nz: f64) ?geom.GeometryHandle {
    const n = locus.math.vec.normalized(.{ nx, ny, nz }) orelse return null;
    return transformed(geom.GeometryHandle, a.ptr, Affine.mirror(n));
}

// --- hulls ---

/// The convex hull of the solids' vertices, as a new solid with the first one's settings.
/// Only the points the hull's faces use become its vertices.
fn hullOf(handles: []const geom.GeometryHandle) ?geom.GeometryHandle {
    if (handles.len == 0) return null;
    for (handles) |h| if (h.engine != .brep_native) return null;
    var pts = std.ArrayList(locus.math.vec.Vec3).empty;
    defer pts.deinit(backend_allocator);
    var computed_at = std.ArrayList(f64).empty;
    defer computed_at.deinit(backend_allocator);
    for (handles) |h| {
        const body = &solidOf(h.ptr).body;
        for (body.vertices.items) |v| {
            if (v.tombstone) continue;
            pts.append(backend_allocator, body.geometry.point(v.point)) catch return null;
            computed_at.append(backend_allocator, v.computed_at) catch return null;
        }
    }
    const first = solidOf(handles[0].ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.construct.hull.hullOf(backend_allocator, first.body.tol, pts.items, computed_at.items, &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, first.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

fn hullImpl(a: geom.GeometryHandle) ?geom.GeometryHandle {
    return hullOf(&.{a});
}

fn batchHullImpl(allocator: std.mem.Allocator, objs: []const geom.GeometryHandle) ?geom.GeometryHandle {
    _ = allocator;
    return hullOf(objs);
}

// --- the empty solid and sketch; then what is not implemented for B-Rep yet: each is
// refused before the driver (supports), and answers null here, never a stand-in ---

/// The empty solid under `like`'s settings: what a sweep of the empty sketch is.
fn emptySolidLike(like: *const BrepSolid) ?geom.GeometryHandle {
    const solid = BrepSolid.create(Body.empty(backend_allocator, like.body.tol), like.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The solid with nothing in it, under `config`'s settings: a union of nothing.
fn emptyImpl(config: *const engine_config.EngineConfig) ?geom.GeometryHandle {
    var body = Body.empty(backend_allocator, tolerance(config));
    body.kind = .solid;
    const solid = BrepSolid.create(body, Settings.of(config)) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The sketch with nothing in it, under `config`'s settings: an empty sheet.
fn emptySketchImpl(config: *const engine_config.EngineConfig) ?geom.CrossSectionHandle {
    var body = Body.empty(backend_allocator, tolerance(config));
    body.kind = .sheet;
    const sheet = BrepSolid.create(body, Settings.of(config)) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(sheet) };
}

/// The sketch swept up by `height`: exact, so `slices` is the mesh engine's; a twist or a
/// taper is refused before the driver (supports(.extrude_twist, .extrude_scale) are false).
fn extrudeImpl(cs: geom.CrossSectionHandle, height: f64, slices: i32, twist_degrees: f64, scale_x: f64, scale_y: f64) ?geom.GeometryHandle {
    _ = slices;
    if (twist_degrees != 0 or scale_x != 1 or scale_y != 1) return null;
    const src = solidOf(cs.ptr);
    // Sweeping the empty Sketch gives the empty Solid, as on the mesh engine (a sketch an
    // offset shrank to nothing extrudes to nothing, not to an error)
    if (src.body.isEmpty()) return emptySolidLike(src);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.construct.sweep.extrude(backend_allocator, &src.body, .{ 0, 0, height }, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, src.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The sketch stood up (its x the radius, its y the height) and turned about z by
/// `revolve_degrees`, as the mesh engine's Revolve places it; exact, so `segments` is the
/// mesh engine's. A sketch across the axis is cut there first and its part at x ≥ 0 turned,
/// as the mesh engine cuts it (Locus's revolve refuses a profile across its axis: which
/// side to keep is the host's rule); a sketch wholly at x ≤ 0 turns into nothing.
fn revolveImpl(cs: geom.CrossSectionHandle, segments: i32, revolve_degrees: f64) ?geom.GeometryHandle {
    _ = segments;
    const src = solidOf(cs.ptr);
    if (src.body.isEmpty()) return emptySolidLike(src);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    var clipped = clipAtAxis(src, &diag) catch {
        remember(&diag);
        return null;
    };
    defer if (clipped) |*c| c.deinit();
    const sketch = if (clipped) |*c| c else &src.body;
    if (sketch.isEmpty()) return emptySolidLike(src);
    const stand_up = Affine.rotate(locus.math.vec.X3, std.math.pi / 2.0);
    var profile = locus.construct.transform.transform(backend_allocator, sketch, &stand_up, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    defer profile.deinit();
    const body = locus.construct.sweep.revolve(backend_allocator, &profile, locus.math.vec.ZERO3, locus.math.vec.Z3, std.math.degreesToRadians(revolve_degrees), src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, src.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The part of the sketch at `src` at x ≥ 0 when some of it lies at x < 0 (beyond the
/// zone), as a new sheet: its intersection with a rectangle from the axis out past its box;
/// null when all of it is at x ≥ 0 already.
fn clipAtAxis(src: *const BrepSolid, diag: *locus.Diagnostics) !?Body {
    const box = try locus.topology.bbox.bodyBounds(&src.body);
    const tol = src.body.tol;
    if (!(box.min[0] < -tol.zone)) return null;
    // Past the box by its own size, so no edge of the sketch lies on the rectangle's far sides
    const margin = @max(box.max[0] - box.min[0], box.max[1] - box.min[1]) + 1;
    const far = @max(box.max[0], 0) + margin;
    var half = try locus.construct.primitives.polygon(backend_allocator, tol, &.{ .{ 0, box.min[1] - margin }, .{ far, box.min[1] - margin }, .{ far, box.max[1] + margin }, .{ 0, box.max[1] + margin } }, diag);
    defer half.deinit();
    return try locus.sketch.boolean.boolean(backend_allocator, &.{ &src.body, &half }, .intersection, src.options(), diag);
}

/// None: the exact sphere, cylinder and circle are a few faces and edges whatever
/// `segments` says (sphereImpl, cylinderImpl, circleImpl).
fn sphereVerticesImpl(segments: i32) usize {
    _ = segments;
    return 0;
}

fn cylinderVerticesImpl(r1: f64, r2: f64, segments: i32) usize {
    _ = r1;
    _ = r2;
    _ = segments;
    return 0;
}

fn circleVerticesImpl(segments: i32) usize {
    _ = segments;
    return 0;
}

/// None: this engine doesn't erode (erodeImpl).
fn erodeVerticesImpl(a: geom.GeometryHandle, segments: i32) usize {
    _ = a;
    _ = segments;
    return 0;
}

fn erodeImpl(a: geom.GeometryHandle, radius: f64, segments: i32) ?geom.GeometryHandle {
    _ = a;
    _ = radius;
    _ = segments;
    return null;
}

/// The exact hull of the sketches' vertices and arcs: where it runs along a circle its edge
/// is that arc (the mesh engine's hull follows a circle's segments).
fn crossSectionHullImpl(allocator: std.mem.Allocator, sketches: []const geom.CrossSectionHandle) ?geom.CrossSectionHandle {
    const bodies = allocator.alloc(*const Body, sketches.len) catch return null;
    defer allocator.free(bodies);
    for (sketches, bodies) |s, *body| body.* = &solidOf(s.ptr).body;
    const first = solidOf(sketches[0].ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.sketch.hull.hull(backend_allocator, bodies, first.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, first.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The sketch grown or shrunk by `delta`, its corners joined as `join_type` says (the
/// kernel's codes: 0 square, 1 round, 2 miter, 3 bevel); round joins are exact arcs, so
/// `segments` is the mesh engine's.
fn offsetImpl(cs: geom.CrossSectionHandle, delta: f64, join_type: u8, segments: i32, miter_limit: f64) ?geom.CrossSectionHandle {
    _ = segments;
    const src = solidOf(cs.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const join: locus.sketch.offset.Join = switch (join_type) {
        0 => .square,
        2 => .miter,
        3 => .bevel,
        else => .round,
    };
    const body = locus.sketch.offset.offset(backend_allocator, &src.body, delta, join, miter_limit, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, src.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

/// The kernel's operation as Locus's.
fn booleanOp(op: kernel.BooleanOp) locus.boolean.pipeline.Op {
    return switch (op) {
        .union_op => .@"union",
        .difference_op => .difference,
        .intersection_op => .intersection,
    };
}

/// Two solids combined by Locus's boolean (M4: flat faces; a curved operand the caller
/// refused, `curved_boolean`), the result under the first's settings. Its report goes to
/// the trace beside the phases (`kupcad dev brep-trace`); its warnings are not a failure.
fn booleanImpl(a: geom.GeometryHandle, b: geom.GeometryHandle, op: kernel.BooleanOp) ?geom.GeometryHandle {
    return batchBooleanImpl(backend_allocator, &.{ a, b }, op);
}

/// The solids folded from the left as the mesh engine's batch is (the union of all, the
/// first less the rest, the intersection of all), Locus's chain; one is copied (the caller
/// owns the result).
fn batchBooleanImpl(allocator: std.mem.Allocator, objs: []const geom.GeometryHandle, op: kernel.BooleanOp) ?geom.GeometryHandle {
    if (objs.len == 0) return null;
    for (objs) |o| if (o.engine != .brep_native) return null;
    if (objs.len == 1) return cloneImpl(objs[0]);
    const bodies = allocator.alloc(*const Body, objs.len) catch return null;
    defer allocator.free(bodies);
    for (objs, bodies) |o, *body| body.* = &solidOf(o.ptr).body;
    const first = solidOf(objs[0].ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.boolean.pipeline.chain(backend_allocator, bodies, booleanOp(op), .{ .common = first.options() }, &diag, null) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, first.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

fn minkowskiImpl(a: geom.GeometryHandle, b: geom.GeometryHandle) ?geom.GeometryHandle {
    _ = a;
    _ = b;
    return null;
}

/// The sketches combined by Locus's overlay: the first less the others for a difference,
/// their union, or what all of them hold. The result keeps the first sketch's settings.
fn crossSectionBatchBooleanImpl(allocator: std.mem.Allocator, sketches: []const geom.CrossSectionHandle, op: kernel.BooleanOp) ?geom.CrossSectionHandle {
    const bodies = allocator.alloc(*const Body, sketches.len) catch return null;
    defer allocator.free(bodies);
    for (sketches, bodies) |s, *body| body.* = &solidOf(s.ptr).body;
    const first = solidOf(sketches[0].ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const which: locus.sketch.boolean.Op = switch (op) {
        .union_op => .@"union",
        .difference_op => .difference,
        .intersection_op => .intersection,
    };
    const body = locus.sketch.boolean.boolean(backend_allocator, bodies, which, first.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, first.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

fn crossSectionBooleanImpl(a: geom.CrossSectionHandle, b: geom.CrossSectionHandle, op: kernel.BooleanOp) ?geom.CrossSectionHandle {
    return crossSectionBatchBooleanImpl(backend_allocator, &.{ a, b }, op);
}

/// The part of the solid on the side of the plane `n·p = offset` its normal points to (the
/// normal of any length, the offset along its unit), as the mesh engine trims: the
/// solid's intersection with that half-space (Locus `trimByPlane`, flat faces until M5).
fn trimByPlaneImpl(a: geom.GeometryHandle, nx: f64, ny: f64, nz: f64, offset: f64) ?geom.GeometryHandle {
    const src = solidOf(a.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.boolean.trim.trimByPlane(backend_allocator, &src.body, .{ nx, ny, nz }, offset, .{ .common = src.options() }, &diag, null) catch {
        remember(&diag);
        return null;
    };
    const solid = BrepSolid.create(body, src.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(solid) };
}

fn loftImpl(allocator: std.mem.Allocator, a: geom.CrossSectionHandle, b: geom.CrossSectionHandle, height: f64) ?geom.GeometryHandle {
    _ = allocator;
    _ = a;
    _ = b;
    _ = height;
    return null;
}

/// The solid's parts (Locus `decompose`): each outer shell with the voids it holds, under
/// the solid's settings; the caller owns every handle. (The mesh engine splits by its
/// mesh's connected components, so it gives a void as a part of its own, inside out.)
fn decomposeImpl(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?[]geom.GeometryHandle {
    const src = solidOf(handle.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const bodies = locus.construct.decompose.decompose(backend_allocator, &src.body, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    defer backend_allocator.free(bodies);
    const res = allocator.alloc(geom.GeometryHandle, bodies.len) catch {
        for (bodies) |*b| b.deinit();
        return null;
    };
    var made: usize = 0;
    for (bodies) |body| {
        // `create` frees the body it can't take; the ones after it are freed here
        const part = BrepSolid.create(body, src.settings) catch {
            for (res[0..made]) |p| destructImpl(p);
            for (bodies[made + 1 ..]) |*b| b.deinit();
            allocator.free(res);
            return null;
        };
        res[made] = .{ .engine = .brep_native, .ptr = @ptrCast(part) };
        made += 1;
    }
    return res;
}

/// The solid cut by the plane `z = height`, as a sketch (Locus `slice`): its lines and arcs
/// exact, the solid just above the plane as the mesh engine slices (a cube cut at its
/// bottom is its bottom square, at its top nothing); null, the reason remembered, where a
/// trace is not a line or a circle (a tilted cylinder's ellipse) or waits for M5.
fn sliceImpl(a: geom.GeometryHandle, height: f64) ?geom.CrossSectionHandle {
    const src = solidOf(a.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const body = locus.boolean.section.slice(backend_allocator, &src.body, height, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    const sheet = BrepSolid.create(body, src.settings) catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(sheet) };
}

fn projectImpl(a: geom.GeometryHandle) ?geom.CrossSectionHandle {
    _ = a;
    return null;
}

/// The genus over every shell, as the mesh engine counts it (1 − χ/2); a body the
/// checker would refuse has none, and reports 0 as an empty mesh does.
fn genusImpl(handle: geom.GeometryHandle) i32 {
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.measure.mass.genus(&solidOf(handle.ptr).body, &diag) catch 0;
}

/// The exact box of the part's edges and faces.
fn boundingBoxImpl(handle: geom.GeometryHandle) ?geom.BoundingBox {
    const box = locus.topology.bbox.bodyBounds(&solidOf(handle.ptr).body) catch return null;
    if (box.isEmpty()) return null;
    return .{ .min = box.min, .max = box.max };
}

/// The mass properties of the body at `ptr`, as near as Locus promises (`topology/integrals.zig`);
/// NaN, the reason remembered, where it refuses to measure one. It was 0, which a part's price
/// and its weight were worked out from.
fn massOf(ptr: *anyopaque) locus.measure.mass.Mass {
    const src = solidOf(ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.measure.mass.mass(&src.body, src.options(), &diag) catch {
        remember(&diag);
        const nan = std.math.nan(f64);
        return .{ .volume = nan, .area = nan, .volume_error = nan, .area_error = nan };
    };
}

fn volumeImpl(handle: geom.GeometryHandle) f64 {
    return massOf(handle.ptr).volume;
}

/// By the integrals the volume is made of (`locus.measure.mass.centre`).
fn centerOfMassImpl(_: std.mem.Allocator, handle: geom.GeometryHandle) geom.CenterOfMass {
    const src = solidOf(handle.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const centre = locus.measure.mass.centre(&src.body, src.options(), &diag) catch {
        remember(&diag);
        return .failed;
    } orelse return .no_volume;
    return .{ .point = centre.point };
}

fn surfaceAreaImpl(handle: geom.GeometryHandle) f64 {
    return massOf(handle.ptr).area;
}

fn crossSectionAreaImpl(handle: geom.CrossSectionHandle) f64 {
    return massOf(handle.ptr).area;
}

fn crossSectionNumVertsImpl(handle: geom.CrossSectionHandle) usize {
    return solidOf(handle.ptr).body.counts().vertices;
}

/// Locus does not expose sketch contours yet; null tells the caller this engine can't
/// answer, so the user gets a clear error instead of a wrong `false`.
/// Whether `pt` is in the sketch, on its outline within `tol` included; exact.
fn crossSectionContainsPointImpl(handle: geom.CrossSectionHandle, pt: [2]f64, tol: f64) ?bool {
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.sketch.query.contains(&solidOf(handle.ptr).body, pt, tol, &diag) catch null;
}

/// The sketch's outlines as polylines at the resolution it was built under, each arc cut
/// as a circle of its radius would be; owned by `allocator`.
fn crossSectionContoursImpl(handle: geom.CrossSectionHandle, allocator: std.mem.Allocator) ?geom.Contours {
    const src = solidOf(handle.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const contours = locus.sketch.query.contours(allocator, &src.body, src.settings.resolution, &diag) catch return null;
    return .{ .points = contours.points, .starts = contours.starts };
}

/// The sketch's loops with their arcs exact: a drawing's lines and arcs.
fn crossSectionOutlinesImpl(handle: geom.CrossSectionHandle, allocator: std.mem.Allocator) ?geom.Contours {
    const src = solidOf(handle.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    var outlines = locus.sketch.query.outlines(allocator, &src.body, src.settings.resolution, &diag) catch return null;
    defer allocator.free(outlines.arcs);
    const arcs = allocator.alloc(?geom.ContourArc, outlines.arcs.len) catch {
        outlines.deinit(allocator);
        return null;
    };
    for (outlines.arcs, arcs) |from, *to| to.* = if (from) |arc| .{ .center = arc.c, .radius = arc.r, .ccw = arc.ccw, .angle = arc.angle } else null;
    return .{ .points = outlines.points, .starts = outlines.starts, .arcs = arcs };
}

/// Whether the sketch is one convex outline, its arcs bulging out.
fn crossSectionIsConvexImpl(handle: geom.CrossSectionHandle) ?bool {
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.sketch.query.isConvex(&solidOf(handle.ptr).body, &diag) catch null;
}

fn crossSectionBoundsImpl(handle: geom.CrossSectionHandle) ?geom.Rect2D {
    const box = locus.topology.bbox.bodyBounds(&solidOf(handle.ptr).body) catch return null;
    if (box.isEmpty()) return null;
    return .{ .min = .{ box.min[0], box.min[1] }, .max = .{ box.max[0], box.max[1] } };
}

/// The face the solid's planar faces facing `direction` make farthest along it, as the
/// mesh engine answers: every face whose plane lies within `tol` of the farthest is one
/// face, its centroid their areas' centroid (each face's exact, Locus `query.faces`), its
/// normal the direction; null when no planar face faces that way.
fn queryFacesImpl(allocator: std.mem.Allocator, handle: geom.GeometryHandle, direction: [3]f64, tol: f64) ?[]geom.FaceHandle {
    const src = solidOf(handle.ptr);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const found = locus.query.faces.byDirection(backend_allocator, &src.body, direction, &diag) catch {
        remember(&diag);
        return null;
    };
    defer backend_allocator.free(found);
    if (found.len == 0) return null;
    var area: f64 = 0;
    var weighted: [3]f64 = .{ 0, 0, 0 };
    for (found) |m| {
        if (m.depth < found[0].depth - tol) break;
        area += m.area;
        for (0..3) |k| weighted[k] += m.centroid[k] * m.area;
    }
    const faces = allocator.alloc(geom.FaceHandle, 1) catch return null;
    faces[0] = .{ .index = @backingInt(found[0].face), .normal = found[0].normal, .centroid = .{ weighted[0] / area, weighted[1] / area, weighted[2] / area } };
    return faces;
}

/// Whether `pt` is in the solid, its boundary within the zone it was built under
/// included (Locus `query.point_in_body`); null, the reason remembered, when no ray
/// could decide.
fn containsPointImpl(allocator: std.mem.Allocator, a: geom.GeometryHandle, config: *const engine_config.EngineConfig, pt: [3]f64) ?bool {
    _ = config; // the solid keeps the tolerance it was built under, which the VM's settings for it are
    const src = solidOf(a.ptr);
    const index = indexOf(src) orelse return null;
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.query.point_in_body.contains(allocator, &src.body, index, pt, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
}

/// The gap between two solids' exact boundaries below `search_length` (that length
/// otherwise; 0 where they touch), searched on their kept meshes and polished on their
/// faces (Locus `query.distance`); NaN, the reason remembered, when it can't be told.
fn minGapImpl(a: geom.GeometryHandle, b: geom.GeometryHandle, search_length: f64) f64 {
    if (a.engine != .brep_native or b.engine != .brep_native) return 0.0;
    const sa = solidOf(a.ptr);
    const sb = solidOf(b.ptr);
    const mesh_a = fullMesh(sa) orelse return std.math.nan(f64);
    const mesh_b = fullMesh(sb) orelse return std.math.nan(f64);
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.query.distance.minGap(
        backend_allocator,
        .{ .body = &sa.body, .mesh = mesh_a, .resolution = sa.settings.resolution },
        .{ .body = &sb.body, .mesh = mesh_b, .resolution = sb.settings.resolution },
        search_length,
        sa.options(),
        &diag,
    ) catch {
        remember(&diag);
        return std.math.nan(f64);
    };
}

/// The crossings of the segment from `o` to `e` with the solid's boundary, nearest first
/// (Locus `query.raycast`), in `alloc`; null, the reason remembered, on a failure.
fn rayCastImpl(alloc: std.mem.Allocator, a: geom.GeometryHandle, o: [3]f64, e: [3]f64) ?[]geom.RayHit {
    const src = solidOf(a.ptr);
    const index = indexOf(src) orelse return null;
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    const found = locus.query.raycast.cast(backend_allocator, &src.body, index, o, e, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
    defer backend_allocator.free(found);
    const hits = alloc.alloc(geom.RayHit, found.len) catch return null;
    for (found, hits) |h, *out| out.* = .{ .distance = h.t, .position = h.point, .normal = h.normal, .crossing = h.crossing };
    return hits;
}

/// The solid's face index, built on the first ask and kept.
fn indexOf(src: *BrepSolid) ?*const locus.query.FaceIndex {
    if (src.index == null) {
        var diag = locus.Diagnostics.init(backend_allocator);
        defer diag.deinit();
        src.index = locus.query.FaceIndex.build(backend_allocator, &src.body, &diag) catch {
            remember(&diag);
            return null;
        };
    }
    return &src.index.?;
}

/// The solid's mesh at the resolution it was built under (Locus `tessellate`: its edges
/// on the circle grid the mesh engine uses or on certified chords, its curved faces
/// gridded between them, every mesh welded and closed), the positions as `f32` triples
/// and the triangles' corners; null, the reason remembered, when a free-form edge has no
/// chord the resolution certifies.
fn getMeshImpl(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?geom.Mesh {
    const src = solidOf(handle.ptr);
    const mesh = fullMesh(src) orelse return null;
    return copyOut(allocator, &src.body, mesh);
}

/// Feeds the solid and the settings its mesh is made by to `hasher`: solids fed alike are alike,
/// and so are their meshes (`kernel.hashShape`).
pub fn hashSolid(hasher: *std.hash.Wyhash, handle: geom.GeometryHandle) void {
    const src = solidOf(handle.ptr);
    locus.topology.content.feed(hasher, &src.body);
    locus.topology.content.feedValue(hasher, src.settings);
}

/// The mesh a viewer shows while the part is being edited: the part's mesh when it has
/// been built (an export or a count asked), else one within `PREVIEW_BUDGET`, kept as the
/// part's mesh when the budget left it whole and as its preview when not, so a large part
/// is a bounded picture at once rather than a late one (research/solidcraft.md §2).
fn getPreviewMeshImpl(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?geom.Mesh {
    const src = solidOf(handle.ptr);
    if (src.mesh) |*m| return copyOut(allocator, &src.body, m);
    if (src.preview) |*m| return copyOut(allocator, &src.body, m);
    var mesh = meshWithin(src, PREVIEW_BUDGET) orelse return null;
    errdefer mesh.deinit(backend_allocator);
    if (mesh.provisional) src.preview = mesh else src.mesh = mesh;
    return copyOut(allocator, &src.body, if (mesh.provisional) &src.preview.? else &src.mesh.?);
}

/// Whether the mesh a preview gets is the bounded one: the part's mesh not built, its
/// preview cut short.
pub fn previewIsProvisional(handle: geom.GeometryHandle) bool {
    return previewIsProvisionalImpl(handle);
}

fn previewIsProvisionalImpl(handle: geom.GeometryHandle) bool {
    const src = solidOf(handle.ptr);
    return src.mesh == null and src.preview != null;
}

/// The solid's mesh at its resolution, built on the first ask and kept; null, the reason
/// remembered, when it is not the body's: a face of it could not be meshed, which the
/// tessellator fills leniently (a fan of its outer loop, holes left out, triangles that may
/// overlap), or two faces near each other have meshes that cross or lose the wall between them.
/// A preview may show such a picture, but no file, measure or count may take it (OCCT leaves
/// such a face unmeshed with a failure status for its caller to read; the mesher audit,
/// 2026-11-22: the driver dropped the status, and an export wrote the fan).
fn fullMesh(src: *BrepSolid) ?*const locus.mesh.tessellate.Mesh {
    if (src.mesh == null) src.mesh = meshWithin(src, locus.mesh.tessellate.Budget.unbounded) orelse return null;
    if (refusalOf(&src.mesh.?)) |finding| {
        var diag = locus.Diagnostics.init(backend_allocator);
        defer diag.deinit();
        diag.add(finding) catch return null;
        remember(&diag);
        return null;
    }
    return &src.mesh.?;
}

/// Why no file, measure or count may take `mesh` (`MeshFlaw.refuses`): the first face the
/// tessellator could not mesh, its polygon as it was found, or two whose wall it does not keep.
/// Null for one they may, one with a gap off its width among them: its material is the body's.
fn refusalOf(mesh: *const locus.mesh.tessellate.Mesh) ?locus.diagnostics.Finding {
    for (mesh.faces) |range| {
        if (range.status == .failed) return .{ .code = range.reason orelse .not_simple, .entity = .of(.face, @backingInt(range.face)), .label = "the mesh of a face (its polygon at the part's resolution)" };
    }
    const off = mesh.walls_off orelse return null;
    const face: u32 = @backingInt(off.faces[0]);
    return switch (off.what) {
        .crossing => .{ .code = .limit_exceeded, .entity = .of(.face, face), .label = "the refinement of a face's mesh, which still crosses that of a face near it (a wall or a gap too thin to mesh)" },
        .wall => .{ .code = .limit_exceeded, .entity = .of(.face, face), .label = "the share of a wall's thickness its mesh is off by (a wall too thin to mesh)", .measured = off.off, .threshold = off.allowed },
        .gap => null,
    };
}

/// What is wrong with the mesh the part has at hand, a file's or a preview's (`kernel.meshFlaw`).
/// The tessellator's own warnings end with it: each is of a flaw the mesh keeps.
pub fn meshFlaw(handle: geom.GeometryHandle) ?geom.MeshFlaw {
    return meshFlawImpl(handle);
}

fn meshFlawImpl(handle: geom.GeometryHandle) ?geom.MeshFlaw {
    const src = solidOf(handle.ptr);
    const mesh = if (src.mesh) |*m| m else if (src.preview) |*m| m else return null;
    var flat = false;
    for (mesh.faces) |range| {
        if (range.status == .failed) return .face_unmeshed;
        flat = flat or range.spikes_pruned;
    }
    const off = mesh.walls_off orelse return if (flat) .sliver_flat else null;
    return if (off.what.material()) .walls_off else .gap_off;
}

/// Locus's mesh of the solid within `budget`, in the backend's memory; null with the
/// reason remembered when the tessellator refuses (a free-form edge no chord certifies). What it
/// warns of is in the mesh itself, and `meshFlaw` tells it.
fn meshWithin(src: *const BrepSolid, budget: locus.mesh.tessellate.Budget) ?locus.mesh.tessellate.Mesh {
    var diag = locus.Diagnostics.init(backend_allocator);
    defer diag.deinit();
    return locus.mesh.tessellate.tessellateWithin(backend_allocator, &src.body, src.settings.resolution, budget, src.options(), &diag) catch {
        remember(&diag);
        return null;
    };
}

/// `mesh` (of `body`) in the caller's memory: positions as `f32` triples and the
/// triangles' corners; when a face of the body has a material (its attribute), each vertex
/// has a fourth property, its material slot, as the mesh engine's do. A vertex's
/// properties are one, so a vertex shared by faces of different materials (where a red
/// face meets a blue one) is one vertex per material: each keeps its index for the first
/// material its triangles meet it with, and the others follow the mesh's vertices.
fn copyOut(allocator: std.mem.Allocator, body: *const Body, mesh: *const locus.mesh.tessellate.Mesh) ?geom.Mesh {
    return copyOutWith(allocator, body, mesh, null) catch null;
}

/// `copyOut`, the vertex each copy for a further material is of appended to `copies_of`
/// (the copies follow the mesh's vertices, in order).
fn copyOutWith(allocator: std.mem.Allocator, body: *const Body, mesh: *const locus.mesh.tessellate.Mesh, copies_of: ?*std.ArrayList(u32)) error{OutOfMemory}!geom.Mesh {
    var any_material = false;
    for (mesh.faces) |range| any_material = any_material or body.face(range.face).attribute != kernel.DEFAULT_MATERIAL_SLOT;
    if (!any_material) {
        const vert_props = try allocator.alloc(f32, 3 * mesh.positions.len);
        errdefer allocator.free(vert_props);
        for (mesh.positions, 0..) |p, i| {
            for (0..3) |k| vert_props[3 * i + k] = @floatCast(p[k]);
        }
        const tri_verts = try allocator.alloc(u32, 3 * mesh.triangles.len);
        for (mesh.triangles, 0..) |t, i| tri_verts[3 * i ..][0..3].* = t;
        return .{ .vert_props = vert_props, .tri_verts = tri_verts, .num_prop = 3, .provisional = mesh.provisional };
    }
    return withMaterials(allocator, body, mesh, copies_of);
}

fn getMeshMergedImpl(allocator: std.mem.Allocator, handle: geom.GeometryHandle) ?geom.MergedMesh {
    const src = solidOf(handle.ptr);
    const mesh = fullMesh(src) orelse return null;
    return copyOutMerged(allocator, &src.body, mesh) catch null;
}

/// `copyOut`'s mesh with each vertex's surface vertex: a copy made for a further material
/// merged into the vertex it is a copy of, every other vertex its own (Locus's mesh keeps
/// a vertex a solid each where solids touch, which stays so).
fn copyOutMerged(allocator: std.mem.Allocator, body: *const Body, mesh: *const locus.mesh.tessellate.Mesh) error{OutOfMemory}!geom.MergedMesh {
    var copies_of: std.ArrayList(u32) = .empty;
    defer copies_of.deinit(backend_allocator);
    const copied = try copyOutWith(allocator, body, mesh, &copies_of);
    errdefer {
        allocator.free(copied.vert_props);
        allocator.free(copied.tri_verts);
    }
    const n = mesh.positions.len;
    const merge = try allocator.alloc(u32, n + copies_of.items.len);
    for (merge[0..n], 0..) |*m, v| m.* = @intCast(v);
    @memcpy(merge[n..], copies_of.items);
    return .{ .mesh = copied, .merge = merge };
}

/// `copyOut`'s mesh with each vertex's material slot as its fourth property, the vertex
/// each copy for a further material is of appended to `copies_of` when given.
fn withMaterials(allocator: std.mem.Allocator, body: *const Body, mesh: *const locus.mesh.tessellate.Mesh, copies_of: ?*std.ArrayList(u32)) error{OutOfMemory}!geom.Mesh {
    const n = mesh.positions.len;
    // Each vertex's first material, and the copies for the others: (vertex, slot) → index
    const first = try backend_allocator.alloc(?u32, n);
    defer backend_allocator.free(first);
    @memset(first, null);
    var copies: std.AutoHashMapUnmanaged([2]u32, u32) = .empty;
    defer copies.deinit(backend_allocator);
    var extra: std.ArrayList(u32) = .empty; // the vertex each copy is of
    defer extra.deinit(backend_allocator);
    const tri_verts = try allocator.alloc(u32, 3 * mesh.triangles.len);
    errdefer allocator.free(tri_verts);
    // Every triangle is a face's; the corners as they are until its face's range says
    for (mesh.triangles, 0..) |t, i| tri_verts[3 * i ..][0..3].* = t;
    var slots: std.ArrayList(u32) = .empty; // each copy's slot
    defer slots.deinit(backend_allocator);
    for (mesh.faces) |range| {
        const slot = body.face(range.face).attribute;
        for (mesh.triangles[range.first..][0..range.count], range.first..) |t, ti| {
            for (t, 0..) |v, k| {
                const at = &first[v];
                tri_verts[3 * ti + k] = if (at.* == null or at.*.? == slot) blk: {
                    at.* = slot;
                    break :blk v;
                } else blk: {
                    const entry = try copies.getOrPut(backend_allocator, .{ v, slot });
                    if (!entry.found_existing) {
                        entry.value_ptr.* = @intCast(n + extra.items.len);
                        try extra.append(backend_allocator, v);
                        try slots.append(backend_allocator, slot);
                    }
                    break :blk entry.value_ptr.*;
                };
            }
        }
    }
    const vert_props = try allocator.alloc(f32, 4 * (n + extra.items.len));
    for (0..n + extra.items.len) |i| {
        const v = if (i < n) i else extra.items[i - n];
        const slot = if (i < n) first[i] orelse kernel.DEFAULT_MATERIAL_SLOT else slots.items[i - n];
        for (0..3) |k| vert_props[4 * i + k] = @floatCast(mesh.positions[v][k]);
        vert_props[4 * i + 3] = @floatFromInt(slot);
    }
    if (copies_of) |out| out.appendSlice(backend_allocator, extra.items) catch |e| {
        allocator.free(vert_props);
        return e;
    };
    return .{ .vert_props = vert_props, .tri_verts = tri_verts, .num_prop = 4, .provisional = mesh.provisional };
}

fn numVertsImpl(handle: geom.GeometryHandle) usize {
    return solidOf(handle.ptr).body.counts().vertices;
}

/// The bytes the part's body takes, its tables as they are allocated, with the meshes and
/// the index built for it so far (kernel.byteSize).
fn byteSizeImpl(handle: geom.GeometryHandle) usize {
    return bytesOf(solidOf(handle.ptr));
}

fn crossSectionByteSizeImpl(handle: geom.CrossSectionHandle) usize {
    return bytesOf(solidOf(handle.ptr));
}

fn bytesOf(solid: *const BrepSolid) usize {
    var total: usize = @sizeOf(BrepSolid) + listBytes(solid.body) + listBytes(solid.body.geometry) + listBytes(solid.body.tags);
    if (solid.mesh) |m| total += meshBytes(m);
    if (solid.preview) |m| total += meshBytes(m);
    if (solid.index) |i| total += i.faces.len * @sizeOf(@TypeOf(i.faces[0]));
    return total;
}

/// The bytes the lists among `tables`' fields hold, as they are allocated (their capacity):
/// a body's entities, its geometry's records, its tags' rows.
fn listBytes(tables: anytype) usize {
    var total: usize = 0;
    const Tables = @TypeOf(tables);
    inline for (comptime @typeInfo(Tables).@"struct".field_names) |name| {
        const T = @FieldType(Tables, name);
        if (@typeInfo(T) == .@"struct" and @hasField(T, "items") and @hasField(T, "capacity")) {
            total += @field(tables, name).capacity * @sizeOf(@typeInfo(@FieldType(T, "items")).pointer.child);
        }
    }
    return total;
}

fn meshBytes(mesh: locus.mesh.tessellate.Mesh) usize {
    return std.mem.sliceAsBytes(mesh.positions).len + std.mem.sliceAsBytes(mesh.triangles).len + std.mem.sliceAsBytes(mesh.faces).len + std.mem.sliceAsBytes(mesh.edges).len + std.mem.sliceAsBytes(mesh.edge_vertices).len;
}

/// A B-Rep solid has faces, not triangles: the count is its mesh's, built for the answer
/// and kept.
fn numTrisImpl(handle: geom.GeometryHandle) ?usize {
    const mesh = fullMesh(solidOf(handle.ptr)) orelse return null;
    return mesh.triangles.len;
}

fn simplifyImpl(a: geom.GeometryHandle, tol: f64) ?geom.GeometryHandle {
    _ = tol;
    // No-op for B-Rep, but must still return a NEW handle (single-owner rule, see kernel.zig).
    return cloneImpl(a);
}

/// A copy of the solid made of material `material_id`: every face's attribute its slot
/// (kernel.materialSlot), which its meshes carry (`copyOut`) and every move keeps.
fn setMaterialImpl(a: geom.GeometryHandle, material_id: u32) ?geom.GeometryHandle {
    const copy = solidOf(a.ptr).clone() catch return null;
    const slot = kernel.materialSlot(material_id);
    for (copy.body.faces.items) |*f| f.attribute = slot;
    return .{ .engine = .brep_native, .ptr = @ptrCast(copy) };
}

fn cloneImpl(a: geom.GeometryHandle) ?geom.GeometryHandle {
    const copy = solidOf(a.ptr).clone() catch return null;
    return .{ .engine = .brep_native, .ptr = @ptrCast(copy) };
}

/// A B-Rep sketch is a BrepSolid too, so its copy is a solid's.
fn cloneCrossSectionImpl(a: geom.CrossSectionHandle) ?geom.CrossSectionHandle {
    const copy = cloneImpl(.{ .engine = a.engine, .ptr = a.ptr }) orelse return null;
    return .{ .engine = copy.engine, .ptr = copy.ptr };
}

fn destructImpl(handle: geom.GeometryHandle) void {
    std.debug.assert(handle.engine == .brep_native);
    if (@intFromPtr(handle.ptr) != 0) solidOf(handle.ptr).destroy();
}

fn destructCrossSectionImpl(handle: geom.CrossSectionHandle) void {
    std.debug.assert(handle.engine == .brep_native);
    if (@intFromPtr(handle.ptr) != 0) solidOf(handle.ptr).destroy();
}

/// B-Rep solids are validated by Locus as they are built; there is no deferred status.
fn problemImpl(a: geom.GeometryHandle) ?[]const u8 {
    _ = a;
    return null;
}
