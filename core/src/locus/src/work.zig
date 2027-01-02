//! Work counters for the complexity guards (docs/architecture.md §12, research
//! brepkit-foundations idea 9): the hot loops count their steps here, and a test runs an
//! operation at a size and at four times it and bounds the ratio of the counts, so an
//! algorithm that turns quadratic fails a Debug run, deterministically, where a timing
//! gate cannot see it on a fast case. Counting is on in test builds alone: anywhere else
//! `add` is empty and inlined away, and the counts are never referenced, so a host's build
//! (the CLI, the wasm engine, the bench) carries none of it. Each thread counts its own
//! work (a `Parallel` worker's steps stay on its thread); the guards run serially.

const std = @import("std");
const builtin = @import("builtin");

/// Whether the loops count: in a test build only.
pub const enabled = builtin.is_test;

/// What is counted, one count each.
pub const Counter = enum {
    /// The paves (boolean/pave.zig): candidate pairs a grid or a tree handed out (vertex
    /// with vertex, vertex with edge or face, edge with edge or face, face with face).
    pave_pairs,
    /// The paves: merge searches, a point against the merged vertices near it.
    pave_merges,
    /// The paves: crossings compared to put those as near the steeper first.
    pave_order,
    /// The overlay (sketch/overlay.zig): passes of cutting.
    overlay_passes,
    /// The overlay's broad phase: pairs of given edges, and vertex–edge pairs, asked.
    overlay_pairs,
    /// The overlay's curves asked: pairs of given edges where they meet, and vertices near an
    /// edge's box whether they cut it.
    overlay_curves,
    /// The overlay's faces: edges a label's seed is looked for among, cycles a face's
    /// holes are gathered from, edges asked whether their input closes.
    overlay_faces,
    /// The overlay's nesting: segments a hole cycle's ray is tested against.
    overlay_nest,
    /// The overlay's smooth vertices (`Overlay.Joint`): arc ends and the line ends at them
    /// looked at for them, the ends welded apart from the rest, and each pass's vertices
    /// and given edges their joins and yields visit. None where no input has an arc.
    overlay_smooth,
    /// The offset's cells (sketch/cells.zig): corners of a region a nearer point is looked for.
    offset_cuts,
    /// The offset's cells: edges asked how near a chord they lie.
    offset_clear,
    /// The weld set (spatial/weld_set.zig): neighbours a point's grid query handed out.
    weld_near,
    /// The chain programme (geometry/runs.zig): runs asked whether a line holds them.
    runs_holds,
    /// A solid's chains (boolean/simplify.zig): the vertices and edges of a run asked against a
    /// line, and its edges against its two ends'.
    run_steps,
    /// Rays cast by point classification (query/point_in_body.zig).
    rays,
    /// Faces a ray's segment query handed out (query/raycast.zig).
    ray_faces,
    /// Pieces of a circle's or an ellipse's edge a ray is measured from (`raycast.edgePass`).
    ray_bows,
    /// The triangulator (mesh/triangulate.zig): sweep events, status probes and moves,
    /// stack steps, crossing tests and flips.
    mesh_steps,
    /// The points a face's polygon holds (mesh/within.zig): edges asked of a row of points, and of
    /// a point near them.
    mesh_inside,
    /// The mesh's walls (mesh/walls.zig): pairs of faces asked whether what is between them keeps
    /// its thickness.
    wall_pairs,
    /// The BVH (spatial/bvh.zig): nodes and leaf items a query visited.
    bvh_visits,
    /// The walks over a body's lists (topology/traverse.zig): every step of every walk.
    walk_steps,
    /// The checker (topology/check.zig): the pairs it compares (vertices near in x, a
    /// face's holes against each other).
    check_pairs,
    /// The 3D hull (construct/hull.zig): faces scanned for the next point, half-edges
    /// stitched, points tested against faces, sides of the faces' boundaries gone over.
    hull_steps,
    /// The hull's faces (construct/hull_faces.zig): triangles and corners measured from a plane,
    /// half-edges walked round a corner, and edges near a point asked how far they lie.
    merge_steps,
    /// The interner's sets (spatial/intern_set.zig): items a record's search by direction
    /// tested one by one, and records measured against an item (the links and the groups'
    /// decisions).
    set_steps,
    /// A body's smooth vertices (topology/smooth.zig): edges tallied into the tables of
    /// the vertices joining arcs. None where the body has no arc between two vertices.
    smooth_steps,
    /// The plane section (boolean/section.zig): stretches of a face's trace asked about a
    /// station the trace may pass on its wrong side, and gone over for how often it is run.
    section_steps,
    /// The made solid's rules (query/overlap.zig's `foldsBack`): faces handed out about a
    /// corner of a face for a fold with it.
    fold_pairs,
    /// The overlap rules (query/overlap.zig's `PairRule`): pairs of planar faces asked whether
    /// they meet away from their boundaries.
    pair_rules,
    /// The overlap rules: loops of two faces in one plane overlaid (`overlapIn`).
    pair_loops,
    /// The near features' search (query/overlap.zig, `nearestOf`): the pairs of edges it measures.
    near_pairs,
    /// The parts a run is cut in to ask whether it keeps near one of several features all along
    /// (query/beside.zig, `keeps`).
    beside_parts,
    /// The pieces a boolean keeps of one operand that may lie on each other (boolean/pipeline.zig,
    /// `refuseLyingOnOwn`): the pairs it measures.
    lying_pairs,
    /// The paves' canary (boolean/pave.zig, `Paves.misread`): the straight edges it asks of and
    /// the vertices it reads against each.
    canary_pairs,
    /// The checker's Euler–Poincaré counts (topology/check.zig): a shell's vertices and edges
    /// marked through its faces.
    shell_marks,
    /// Where the result's geometry comes from (boolean/pipeline.zig, `Provenance`): the fragments
    /// along a piece and of a group of faces in one plane, and the vertices and edges near one.
    result_sources,
    /// A chain's operands met by another's box when they are put in groups (boolean/pipeline.zig).
    chain_neighbours,
    /// The faces of a chain's running map followed through its steps, and its steps' faces.
    chain_faces,
    /// The hull of sketches (sketch/hull.zig): runs an element is asked against, and elements asked
    /// where they overtake another.
    sketch_hull,
    /// A region's inner points (query/overlap.zig, `Bounds`): the edges about it a point is measured
    /// from.
    region_edges,
    /// Two planar faces' marks (intersect/planar_faces.zig, `meet`): those asked whether they lie in
    /// both, and pairs asked whether they are at one place along the faces' line.
    face_marks,
    /// Two planar faces' marks (intersect/planar_faces.zig, `meet`): those put in order along the
    /// faces' line.
    marks_sorted,
    /// Two planar faces' marks: edges of a face's boundary gone over for one pair of faces or one
    /// point of them (`crossings`, `passings`, `VertexOf`, `in_face.boundaryVerdict`).
    boundary_edges,
    /// Points two planar faces share past their neighbours, off one line, taken in twos
    /// (intersect/planar_faces.zig, `acrossPlaces`).
    shared_pairs,
    /// Those near the segment between two of them measured from it (`passesNear`).
    shared_near,
    /// The merged vertices of one face looked for among another's (boolean/pave.zig, `facePair`).
    pave_shared,
    /// The edges of a face whose blocks are asked whether they lie in a face of the other operand in
    /// its plane (boolean/pave.zig, `blocksInside`).
    pave_blocks,
    /// The pairs of edges put in order to be crossed (boolean/pave.zig, `edgeEdge`): not those apart.
    pave_crossings,
    /// The merged vertices of faces' boundaries put in lists (boolean/pave.zig, `ringOf`).
    pave_rings,
    /// The edges of a face at a merged vertex gone through (boolean/pave.zig, `PavedEdges`).
    paved_edges,
    /// The faces about an edge where solids touch put in one order (boolean/about_edge.zig, `Merge`): the
    /// states its path went through.
    merge_about,
    /// Corners touching a face of the result (boolean/pipeline.zig, `pinchedAtPoint`): pieces of the
    /// face asked, and edges about the corner.
    touch_steps,
};

const COUNTERS = std.enums.values(Counter).len;

threadlocal var counts: [COUNTERS]u64 = @splat(0);

/// Adds `n` steps to `counter` (nothing outside a test build).
pub inline fn add(comptime counter: Counter, n: usize) void {
    if (comptime !enabled) return;
    counts[@backingInt(counter)] +%= n;
}

/// Every count back to zero.
pub fn reset() void {
    if (comptime !enabled) return;
    counts = @splat(0);
}

/// The counts as they stand, for `restore`: a check that runs only in tests and Debug
/// (the Euler operators' structural check after each step) is not the operation's work,
/// and leaves the counts as it found them.
pub fn save() [COUNTERS]u64 {
    if (comptime !enabled) return undefined;
    return counts;
}

pub fn restore(saved: [COUNTERS]u64) void {
    if (comptime !enabled) return;
    counts = saved;
}

/// The count of `counter` since the last `reset`.
pub fn read(counter: Counter) u64 {
    if (comptime !enabled) return 0;
    return counts[@backingInt(counter)];
}
