//! The root of the `locus` module: what a host (KupCAD's B-Rep driver, or any program) may
//! use, and the `test` block that pulls in every test file. The layout and what each part
//! may import are in docs/architecture.md §4, and checked by source_test.zig.

/// Vectors, matrices, the exact predicates, rounded intervals and the solvers.
pub const math = struct {
    pub const vec = @import("math/vec.zig");
    pub const mat = @import("math/mat.zig");
    pub const union_find = @import("math/union_find.zig");
    pub const predicates = @import("math/predicates.zig");
    pub const interval = @import("math/interval.zig");
    pub const solve = @import("math/solve.zig");
    pub const poly = @import("math/poly.zig");
    pub const trig = @import("math/trig.zig");
    pub const area = @import("math/area.zig");
    pub const quadrature = @import("math/quadrature.zig");
};
pub const tolerance = @import("tolerance.zig");
pub const Tolerance = tolerance.Tolerance;
pub const Resolution = tolerance.Resolution;
pub const diagnostics = @import("diagnostics.zig");
pub const Diagnostics = diagnostics.Diagnostics;
pub const Error = diagnostics.Error;
pub const Limits = diagnostics.Limits;
pub const Options = diagnostics.Options;
pub const parallel = @import("parallel.zig");
pub const Parallel = parallel.Parallel;
/// The work counters the complexity guards read (counting in test builds alone).
pub const work = @import("work.zig");
/// The geometry: kinds and references, curves, pcurves, surfaces, NURBS.
pub const geometry = struct {
    pub const types = @import("geometry/types.zig");
    pub const curves = @import("geometry/curves.zig");
    pub const pcurves = @import("geometry/pcurves.zig");
    pub const surfaces = @import("geometry/surfaces.zig");
    pub const nurbs = @import("geometry/nurbs.zig");
    pub const canonical = @import("geometry/canonical.zig");
    pub const incidence = @import("geometry/incidence.zig");
    pub const meeting = @import("geometry/meeting.zig");
    pub const transform = @import("geometry/transform.zig");
    pub const arena = @import("geometry/arena.zig");
    pub const Geometry = arena.Geometry;
};
/// The topology: the entities, the body, its traversals, the Euler operators, the
/// checker and the tags.
pub const topology = struct {
    pub const types = @import("topology/types.zig");
    pub const body = @import("topology/body.zig");
    pub const Body = body.Body;
    pub const traverse = @import("topology/traverse.zig");
    pub const tags = @import("topology/tags.zig");
    pub const content = @import("topology/content.zig");
    pub const euler = @import("topology/euler.zig");
    pub const check = @import("topology/check.zig");
    pub const condition = @import("topology/condition.zig");
    pub const bbox = @import("topology/bbox.zig");
    pub const integrals = @import("topology/integrals.zig");
};
pub const Body = topology.Body;
/// The 2D kernel: the overlay engine (D9), what sketch booleans and offsets are made of.
pub const sketch = struct {
    pub const overlay = @import("sketch/overlay.zig");
    pub const boolean = @import("sketch/boolean.zig");
    pub const offset = @import("sketch/offset.zig");
    pub const query = @import("sketch/query.zig");
    pub const hull = @import("sketch/hull.zig");
    pub const overlap = @import("sketch/overlap.zig");
};
/// Constructions: sewing, the primitives, the hull.
pub const construct = struct {
    pub const sew = @import("construct/sew.zig");
    pub const primitives = @import("construct/primitives.zig");
    pub const hull = @import("construct/hull.zig");
    pub const transform = @import("construct/transform.zig");
    pub const sweep = @import("construct/sweep.zig");
    pub const decompose = @import("construct/decompose.zig");
};
/// Meshes: the triangulator (M2), the tessellation of bodies (planar faces in M2).
pub const mesh = struct {
    pub const triangulate = @import("mesh/triangulate.zig");
    pub const edges = @import("mesh/edges.zig");
    pub const chords = @import("mesh/chords.zig");
    pub const tessellate = @import("mesh/tessellate.zig");
    pub const validate = @import("mesh/validate.zig");
    pub const walls = @import("mesh/walls.zig");
    pub const within = @import("mesh/within.zig");
};
/// Measures: volume, area and genus (M1; the bounding boxes and the faces' integrals they
/// are taken from are topology's, `topology.bbox` and `topology.integrals`).
pub const measure = struct {
    pub const mass = @import("measure/mass.zig");
};
/// Input and output: the body as JSON (the canonical form, fixtures, traces), STEP.
pub const query = struct {
    pub const index = @import("query/index.zig");
    pub const FaceIndex = index.FaceIndex;
    pub const in_face = @import("query/in_face.zig");
    pub const point_in_body = @import("query/point_in_body.zig");
    pub const raycast = @import("query/raycast.zig");
    pub const distance = @import("query/distance.zig");
    pub const beside = @import("query/beside.zig");
    pub const faces = @import("query/faces.zig");
    pub const overlap = @import("query/overlap.zig");
};

/// Intersections: a curve against a plane, a plane against each surface kind (M3, what a
/// plane section needs), what two planar faces share (M4, the overlap rules; the general
/// surface pairs in M5).
pub const intersect = struct {
    pub const curve_surface = @import("intersect/curve_surface.zig");
    pub const surface_surface = @import("intersect/surface_surface.zig");
    pub const planar_faces = @import("intersect/planar_faces.zig");
};
/// Operations on solids through the overlay: the plane section (M3) and the booleans of
/// solids with planar faces, their phases in order (M4; boolean/pipeline.zig).
pub const boolean = struct {
    pub const section = @import("boolean/section.zig");
    pub const pave = @import("boolean/pave.zig");
    pub const imprint = @import("boolean/imprint.zig");
    pub const about_edge = @import("boolean/about_edge.zig");
    pub const classify = @import("boolean/classify.zig");
    pub const select = @import("boolean/select.zig");
    pub const simplify = @import("boolean/simplify.zig");
    pub const pipeline = @import("boolean/pipeline.zig");
    pub const trim = @import("boolean/trim.zig");
};

pub const io = struct {
    pub const body_json = @import("io/body_json.zig");
    pub const step_write = @import("io/step_write.zig");
    pub const trace = @import("io/trace.zig");
};
/// Spatial structures: the welding grid, interning over an arena and its sets (points
/// welded, lines and planes decided), the BVH.
pub const spatial = struct {
    pub const grid = @import("spatial/grid.zig");
    pub const intern = @import("spatial/intern.zig");
    pub const weld_set = @import("spatial/weld_set.zig");
    pub const intern_set = @import("spatial/intern_set.zig");
    pub const bvh = @import("spatial/bvh.zig");
};

test {
    _ = @import("source_test.zig");
    _ = @import("test_renumber.zig");
    _ = @import("test_reorder.zig");
    _ = @import("fingerprint_test.zig");
    _ = @import("parallel_test.zig");
    _ = @import("math/vec_test.zig");
    _ = @import("math/mat_test.zig");
    _ = @import("math/union_find_test.zig");
    _ = @import("math/predicates_test.zig");
    _ = @import("math/ray_crossing_test.zig");
    _ = @import("math/interval_test.zig");
    _ = @import("math/solve_test.zig");
    _ = @import("math/trig_test.zig");
    _ = @import("math/area_test.zig");
    _ = @import("math/quadrature_test.zig");
    _ = @import("tolerance_test.zig");
    _ = @import("diagnostics_test.zig");
    _ = @import("geometry/curves_test.zig");
    _ = @import("geometry/nurbs_test.zig");
    _ = @import("geometry/surfaces_test.zig");
    _ = @import("geometry/arena_test.zig");
    _ = @import("geometry/canonical_test.zig");
    _ = @import("geometry/runs_test.zig");
    _ = @import("geometry/incidence_test.zig");
    _ = @import("geometry/meeting_test.zig");
    _ = @import("spatial/intern_test.zig");
    _ = @import("spatial/weld_set_test.zig");
    _ = @import("spatial/intern_set_test.zig");
    _ = @import("index_scan_test.zig");
    _ = @import("producers_test.zig");
    _ = @import("circle_splits_test.zig");
    _ = @import("geometry/transform_test.zig");
    _ = @import("topology/body_test.zig");
    _ = @import("topology/euler_test.zig");
    _ = @import("topology/extract_test.zig");
    _ = @import("topology/check_test.zig");
    _ = @import("topology/winding_test.zig");
    _ = @import("topology/patch_test.zig");
    _ = @import("topology/smooth_test.zig");
    _ = @import("topology/cover_test.zig");
    _ = @import("topology/beside_test.zig");
    _ = @import("topology/content_test.zig");
    _ = @import("boolean/chain_test.zig");
    _ = @import("topology/condition_test.zig");
    _ = @import("io/body_json_test.zig");
    _ = @import("construct/primitives_test.zig");
    _ = @import("construct/hull_faces_test.zig");
    _ = @import("construct/hull_test.zig");
    _ = @import("spatial/bvh_test.zig");
    _ = @import("spatial/treap_test.zig");
    _ = @import("io/step_write_test.zig");
    _ = @import("io/step_audit_test.zig");
    _ = @import("io/fixtures_test.zig");
    _ = @import("io/trace_test.zig");
    _ = @import("construct/transform_test.zig");
    _ = @import("construct/sweep_test.zig");
    _ = @import("measure/mass_test.zig");
    _ = @import("measure/accuracy_test.zig");
    _ = @import("sketch/overlay_test.zig");
    _ = @import("sketch/boolean_test.zig");
    _ = @import("sketch/overlay_cases_test.zig");
    _ = @import("sketch/overlay_rules_test.zig");
    _ = @import("sketch/drawn_scenes_test.zig");
    _ = @import("sketch/planar_test.zig");
    _ = @import("sketch/reach_test.zig");
    _ = @import("sketch/resplit_test.zig");
    _ = @import("sketch/order_test.zig");
    _ = @import("query/index_cases_test.zig");
    _ = @import("sketch/offset_test.zig");
    _ = @import("sketch/offset_band_test.zig");
    _ = @import("sketch/shrunk_test.zig");
    _ = @import("sketch/merge_test.zig");
    _ = @import("sketch/cells_test.zig");
    _ = @import("sketch/parameters_test.zig");
    _ = @import("sketch/query_test.zig");
    _ = @import("sketch/hull_test.zig");
    _ = @import("sketch/overlap_test.zig");
    _ = @import("sketch/weld_circles_test.zig");
    _ = @import("mesh/triangulate_test.zig");
    _ = @import("mesh/tessellate_test.zig");
    _ = @import("mesh/validate_test.zig");
    _ = @import("mesh/walls_test.zig");
    _ = @import("mesh/within_test.zig");
    _ = @import("mesh/apart_test.zig");
    _ = @import("mesh/walls_rules_test.zig");
    _ = @import("mesh/neighbours_test.zig");
    _ = @import("mesh/chords_test.zig");
    _ = @import("math/poly_test.zig");
    _ = @import("query/raycast_test.zig");
    _ = @import("query/ray_region_test.zig");
    _ = @import("query/distance_test.zig");
    _ = @import("query/beside_test.zig");
    _ = @import("query/faces_test.zig");
    _ = @import("query/overlap_test.zig");
    _ = @import("query/overlap_pairs_test.zig");
    _ = @import("query/near_profile_test.zig");
    _ = @import("query/face_edges_test.zig");
    _ = @import("query/in_face_test.zig");
    _ = @import("rounding_oracle_test.zig");
    _ = @import("intersect/curve_surface_test.zig");
    _ = @import("intersect/surface_surface_test.zig");
    _ = @import("intersect/planar_faces_test.zig");
    _ = @import("boolean/section_test.zig");
    _ = @import("topology/computed_at_test.zig");
    _ = @import("boolean/section_csg_test.zig");
    _ = @import("boolean/pipeline_test.zig");
    _ = @import("boolean/pave_test.zig");
    _ = @import("boolean/imprint_test.zig");
    _ = @import("boolean/simplify_test.zig");
    _ = @import("boolean/trim_test.zig");
    _ = @import("boolean/degeneracy_test.zig");
    _ = @import("boolean/ties_test.zig");
    _ = @import("boolean/fans_test.zig");
    _ = @import("boolean/about_edge_test.zig");
    _ = @import("boolean/band_test.zig");
    _ = @import("boolean/corpus_test.zig");
    _ = @import("boolean/coverage_test.zig");
    _ = @import("boolean/parameters_test.zig");
    _ = @import("boolean/oracle_test.zig");
    _ = @import("boolean/matrix_test.zig");
    _ = @import("boolean/pinched_contact_test.zig");
    _ = @import("boolean/tags_test.zig");
    _ = @import("boolean/ngon_test.zig");
    _ = @import("boolean/springrep_test.zig");
    _ = @import("boolean/cadrs_test.zig");
    _ = @import("boolean/classify_order_test.zig");
    _ = @import("construct/decompose_test.zig");
    _ = @import("construct/test_bodies.zig");
    _ = @import("determinism_test.zig");
    _ = @import("symmetry_test.zig");
    _ = @import("band_size_test.zig");
    _ = @import("alloc_failure_test.zig");
    _ = @import("fuzz_test.zig");
    _ = @import("fuzz_finds_test.zig");
    _ = @import("complexity_test.zig");
    _ = @import("probes_inventory_test.zig");
}
