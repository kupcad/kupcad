//! The boolean's third phase (docs/architecture.md §7.4 step 4, KNOWLEDGE §7; Hoffmann
//! p.76–80, OCCT's `BRepClass3d_SClassifier`): each fragment classified once against the
//! other operand, at a point strictly inside it off the other's boundary (its
//! triangulation's clearest centroid, else its incenters and points toward its corners,
//! `overlap.interiorPoints`: a fragment's every interior point has its class). A fragment
//! of a face lying in one plane with faces of the other operand is decided first by those:
//! a fragment of one of them over the same pieces between merged vertices is its twin
//! (OCCT's same-domain faces, splits with identical edge sets; architecture §7.4; but for two
//! whose solids lie past each other there, whose cut is taken away first, `partTwins`), the same
//! domain, `on_same` when their outward normals agree and `on_opposite` when they are
//! opposed, never by a ray; one with no twin that its samples put inside a partner face is
//! the two imprints disagreeing, refused. The others are inside or outside the other
//! operand by their seams first (Hoffmann pp. 86–93: in and out are taken from the faces
//! that made a section and spread by adjacency; OCCT's builder takes a split face's state
//! by `IsInternalFace`, the solid classifier only for a face with no section): a fragment
//! with pieces of its boundary lying clearly on the other operand (along its edges, or
//! sections whose middles lie in their faces beyond reach of the faces' boundaries) is on
//! the side those pieces leave it toward (`bySeam`, the faces about each piece as the paves
//! made it), clear pieces disagreeing a contradiction (`unclassified`); a connected
//! component of fragments across pieces the other touches nowhere but at their ends
//! (contagion, research/truck.md §3; the ends on no one face of the other) is one side, its
//! seams agreeing, and only a component with no clear seam casts
//! `query/point_in_body.zig`'s rays, one from each fragment, all of which must agree (a
//! fragment beyond the other's box outside with no ray). A
//! fragment no sample of which is clear of the other's boundary takes its side from a ray
//! from a corner of it the paves put on nothing of the other (`byCorner`; OCCT's
//! `ComputeState` takes a face's state from an edge not on the other solid before a point
//! inside it), else from all its pieces (within reach of a face's boundary, where they
//! may disagree); one with none takes its component's class, and in a component none of
//! whose fragments is read is a contradiction of the paves (`unclassified`), refused.

const std = @import("std");
const vec = @import("../math/vec.zig");
const diagnostics = @import("../diagnostics.zig");
const types = @import("../topology/types.zig");
const in_face = @import("../query/in_face.zig");
const index_mod = @import("../query/index.zig");
const point_in_body = @import("../query/point_in_body.zig");
const overlap = @import("../query/overlap.zig");
const triangulate = @import("../mesh/triangulate.zig");
const planar_faces = @import("../intersect/planar_faces.zig");
const canonical = @import("../geometry/canonical.zig");
const traverse = @import("../topology/traverse.zig");
const incidence = @import("../geometry/incidence.zig");
const face_edges = @import("../query/face_edges.zig");
const geometry = @import("../geometry/types.zig");
const pave = @import("pave.zig");
const imprint = @import("imprint.zig");
const about_edge = @import("about_edge.zig");
const union_find = @import("../math/union_find.zig");
const Body = @import("../topology/body.zig").Body;
const Paves = pave.Paves;
const Fragments = imprint.Fragments;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub const Class = enum {
    inside,
    outside,
    /// Lying on a face of the other operand that faces the same way.
    on_same,
    /// Lying on a face of the other operand that faces the other way.
    on_opposite,
};

/// A fragment's class, and for one lying on a face of the other operand, that face.
pub const Classified = struct {
    class: Class,
    /// The other operand's face a coincident fragment lies on, `NONE` for another.
    partner: u32 = NONE,
    /// A coincident fragment's twin, the other operand's fragment over the same pieces
    /// (`NONE` for another): the region's other copy.
    twin: u32 = NONE,
    /// Of a coincident fragment and its twin, whether it is the one the result keeps when
    /// it keeps the region (`select`): the first operand's when their faces are in one
    /// plane (D28 gives them one record, and either merges alike; the record's choice
    /// counts both copies, `Provenance.moved`), else the one whose face's plane holds the
    /// region more closely (`represents`).
    represents: bool = true,
    /// Of a twin pair on two planes whose copies only the operands' order tells apart
    /// (`represents`): how far apart the two planes hold the region (the difference of
    /// their farthest corners), within the largest band. A result keeping the region is
    /// refused (`select.run`, `at_tolerance`); null for every other fragment.
    tied: ?f64 = null,
};

pub const NONE: u32 = std.math.maxInt(u32);

/// How near nothing the part of a direction across a face is and shows no side of it: a
/// dot product of two unit vectors, to rounding (D27's ulps).
const SIDE_ROUNDING: f64 = canonical.roundingAt(1);
/// The corners of each loop of a fragment `cornersSide` reads before all of them, about.
const FEW_CORNERS = 16;
/// A right angle: a narrower wedge is a knife, and one wider than three of them a crack (`partTwins`).
const QUARTER: f64 = std.math.pi / 2.0;

/// What classification did, for the result report: the fragments read by a ray (or beyond
/// the other's box), the fragments their component decided without a reading of their own,
/// and the readings that checked an earlier one of their component (each agreeing, or the
/// boolean refused).
pub const Stats = struct {
    rays: u32 = 0,
    /// Fragments decided by their own seams, no ray.
    by_seam: u32 = 0,
    by_contagion: u32 = 0,
    checks: u32 = 0,
};

/// Each fragment's class, by index; owned by `allocator`. A fragment lying in one plane
/// with a face of the other operand is decided by their normals. The rest are classified
/// by contagion (research/truck.md §3): fragments of one operand sharing an edge piece the
/// other operand touches nowhere but at its ends (no face of the other holding both ends,
/// as the paves decided: every place the other's boundary meets a piece is a merged vertex
/// on it, `joinComponents`) lie on one side of the other, so a connected component of them
/// takes its class from its seams, else from its fragments' rays, every fragment of it
/// reading and all agreeing (each reading past the first a check in the report): the class
/// and the refusal are the component's, not those of whichever fragments come first (the
/// structural audit's S11; a fragment beyond the other's box reads outside without a ray,
/// `beyondBox`). A fragment with no reading of its own (every sample and corner on the
/// other's boundary, no seam deciding) takes its component's class, and is refused only in
/// a component none read. Without `contagion` every fragment is a component of its own
/// (each its own ray).
pub fn run(allocator: std.mem.Allocator, paves: *const Paves, fans: *const about_edge.Fans, fragments: *const Fragments, twin_of: []const u32, options: diagnostics.Options, contagion: bool, diag: *Diagnostics, stats: *Stats) Error![]Classified {
    var indexes: [2]index_mod.FaceIndex = undefined;
    indexes[0] = try index_mod.FaceIndex.build(allocator, paves.operands[0], diag);
    defer indexes[0].deinit(allocator);
    indexes[1] = try index_mod.FaceIndex.build(allocator, paves.operands[1], diag);
    defer indexes[1].deinit(allocator);
    const n = fragments.items.items.len;
    const classes = try allocator.alloc(Classified, n);
    errdefer allocator.free(classes);
    // Every record with no partner, no twin, until a fragment's class is decided
    @memset(classes, .{ .class = undefined });
    const decided = try allocator.alloc(bool, n);
    defer allocator.free(decided);
    @memset(decided, false);
    var partners: std.ArrayList(u32) = .empty;
    defer partners.deinit(allocator);
    var samples: std.ArrayList(Vec3) = .empty;
    defer samples.deinit(allocator);
    // A fragment's corners off the other operand (`byCorner`), apart from its samples, which
    // the last ray takes after them
    var corners: std.ArrayList(Vec3) = .empty;
    defer corners.deinit(allocator);

    // The fragments are asked in the operands' order and their faces', which ranks nothing:
    // each pass over them gathers its refusals (`diagnostics.Refusals`)
    var refusals: diagnostics.Refusals = .{};
    for (fragments.items.items, 0..) |fragment, i| {
        try options.checkCancel();
        const body = paves.operands[fragment.operand];
        const f = types.FaceIndex.of(fragment.face);
        if (twin_of[i] != NONE) {
            const g = fragments.items.items[twin_of[i]].face;
            const other_body = paves.operands[1 - fragment.operand];
            const n_f = in_face.outwardNormal(body, f, .{ 0, 0 });
            const n_g = in_face.outwardNormal(other_body, types.FaceIndex.of(g), .{ 0, 0 });
            try paves.coplanarWith(fragment.operand, fragment.face, &partners);
            const coplanar = std.mem.indexOfScalar(u32, partners.items, g) != null;
            const choice: Representative = if (coplanar) .{ .represents = fragment.operand == 0 } else represents(paves, fragments, i, twin_of[i]);
            classes[i] = .{ .class = if (vec.dot(n_f, n_g) > 0) .on_same else .on_opposite, .partner = g, .twin = twin_of[i], .represents = choice.represents, .tied = choice.tied };
            decided[i] = true;
            continue;
        }
        // No twin, of a face in one plane with faces of the other: a fragment outside its
        // partners, which a ray classifies, unless its samples put it inside one, where the
        // other imprint has no region
        try paves.coplanarWith(fragment.operand, fragment.face, &partners);
        if (partners.items.len == 0) continue;
        const mark = diagnostics.Refusals.mark(diag);
        const inside = alike: {
            samplesOf(allocator, paves, fragments, i, &samples, diag) catch |err| break :alike err;
            break :alike sameDomain(paves, body, f, 1 - fragment.operand, samples.items, partners.items, diag);
        } catch |err| {
            try refusals.caught(diag, mark, err);
            continue;
        };
        if (inside != null) refusals.add(error.IntersectionFailed, .{ .code = .imprint_unmatched, .entity = .of(.face, fragment.face), .label = "a fragment of a face in one plane with the other operand's, inside one of them, with no fragment of it over the same pieces: the two imprints disagree" });
    }
    try refusals.settle(diag);

    // The others' components, across the pieces the other operand touches nowhere but at
    // their ends
    const parent = try allocator.alloc(u32, n);
    defer allocator.free(parent);
    union_find.alone(parent);
    const on = try operandsOn(allocator, paves);
    defer allocator.free(on);
    if (contagion) try joinComponents(allocator, paves, fragments, on, decided, parent);

    // Each fragment's seams first: the side its pieces on the other operand leave it
    // toward, a component's agreeing (one side of the other, as contagion takes it)
    var seams: Seams = .{ .fans = fans };
    defer seams.deinit(allocator);
    const NO_CLASS: u8 = std.math.maxInt(u8);
    const seam_of = try allocator.alloc(u8, n);
    defer allocator.free(seam_of);
    @memset(seam_of, NO_CLASS);
    const class_of = try allocator.alloc(u8, n);
    defer allocator.free(class_of);
    @memset(class_of, NO_CLASS);
    // The components their seams decided
    const seamed = try allocator.alloc(bool, n);
    defer allocator.free(seamed);
    @memset(seamed, false);
    for (fragments.items.items, 0..) |fragment, i| {
        if (decided[i]) continue;
        try options.checkCancel();
        const mark = diagnostics.Refusals.mark(diag);
        const class = bySeam(allocator, paves, &seams, fragments, i, true, diag) catch |err| {
            try refusals.caught(diag, mark, err);
            continue;
        } orelse continue;
        seam_of[i] = @backingInt(class);
        const root = union_find.rootOf(parent, @intCast(i));
        if (class_of[root] == NO_CLASS) {
            class_of[root] = @backingInt(class);
            seamed[root] = true;
        } else if (class_of[root] != @backingInt(class)) {
            refusals.add(error.IntersectionFailed, .{ .code = .unclassified, .entity = .of(.face, fragment.face), .label = "a fragment whose seams put it on the other side of the other operand from a fragment it shares a piece with that the other touches nowhere" });
        }
    }
    try refusals.settle(diag);

    // The rest: by their component's seams, else by every reading of the component, which
    // must all agree. A fragment with no reading of its own (every sample and corner on the
    // other's boundary, its seams deciding nothing) waits for its component's class: contagion
    // is what decides it, the order of the fragments nothing (gi, `joinComponents`). Every
    // fragment of a component no seam decides reads, so a component's class and its refusal
    // are its fragments' readings as a set, not the first two in their order (the structural
    // audit's S11, 2026-12-14): a fragment whose face lies beyond the other operand's box by
    // the band reads outside with no sample and no ray (`beyondBox`), so a component far
    // from the other reads at the cost of a box each
    var unread: std.ArrayList(u32) = .empty;
    defer unread.deinit(allocator);
    for (fragments.items.items, 0..) |fragment, i| {
        if (decided[i]) continue;
        try options.checkCancel();
        const root = union_find.rootOf(parent, @intCast(i));
        if (seam_of[i] != NO_CLASS) {
            classes[i].class = @fromBackingInt(@intCast(seam_of[i]));
            stats.by_seam += 1;
            continue;
        }
        if (seamed[root]) {
            classes[i].class = @fromBackingInt(@intCast(class_of[root]));
            stats.by_contagion += 1;
            continue;
        }
        const mark = diagnostics.Refusals.mark(diag);
        const class = readingOf(allocator, paves, &indexes, &seams, fragments, i, on, &samples, &corners, options, diag) catch |err| {
            try refusals.caught(diag, mark, err);
            continue;
        } orelse {
            try unread.append(allocator, @intCast(i));
            continue;
        };
        stats.rays += 1;
        classes[i].class = class;
        if (class_of[root] == NO_CLASS) {
            class_of[root] = @backingInt(class);
            continue;
        }
        // Each further reading of the component checks the others
        stats.checks += 1;
        if (@backingInt(class) != class_of[root]) refusals.add(error.IntersectionFailed, .{ .code = .unclassified, .entity = .of(.face, fragment.face), .label = "a fragment whose ray disagrees with another ray of its component (fragments joined across pieces the other operand does not touch)" });
    }
    try refusals.settle(diag);
    for (unread.items) |i| {
        const fragment = fragments.items.items[i];
        const root = union_find.rootOf(parent, i);
        if (class_of[root] == NO_CLASS) return diag.fail(error.IntersectionFailed, .{ .code = .unclassified, .entity = .of(.face, fragment.face), .label = if (fragment.operand == 0) "a face of the first operand, classified against the second" else "a face of the second operand, classified against the first" });
        classes[i].class = @fromBackingInt(@intCast(class_of[root]));
        stats.by_contagion += 1;
    }
    return classes;
}

/// Fragment `i`'s own reading, null where nothing of it tells.
/// A ray from a sample clear of the other operand by the intersection tolerance, the
/// band within which the paves put points on its faces; else from a corner the paves
/// put on nothing of it; else by every seam (a fragment within the tolerance of the
/// other's boundary all over, its pieces on it agreeing, as OCCT's `IsInternalFace`
/// reads a split face by the wedge at its section edge); last a ray from a sample
/// clear by the zone (a sliver narrower than the tolerance beside a face of the
/// other, whose pieces say nothing)
fn readingOf(allocator: std.mem.Allocator, paves: *const Paves, indexes: *const [2]index_mod.FaceIndex, seams: *Seams, fragments: *const Fragments, i: usize, on: []const u2, samples: *std.ArrayList(Vec3), corners: *std.ArrayList(Vec3), options: diagnostics.Options, diag: *Diagnostics) Error!?Class {
    const operand = fragments.items.items[i].operand;
    if (beyondBox(paves, fragments, indexes, i, paves.tol.xsect)) return .outside;
    try samplesOf(allocator, paves, fragments, i, samples, diag);
    return (try byRay(allocator, paves, indexes, operand, samples.items, paves.tol.xsect, options, diag)) orelse
        (try byCorner(allocator, paves, indexes, fragments, i, on, corners, options, diag)) orelse
        (try bySeam(allocator, paves, seams, fragments, i, false, diag)) orelse
        byRay(allocator, paves, indexes, operand, samples.items, paves.operands[1 - operand].tol.zone, options, diag);
}

/// Fragment `i`'s samples into `out`; a fragment with no area is refused.
fn samplesOf(allocator: std.mem.Allocator, paves: *const Paves, fragments: *const Fragments, i: usize, out: *std.ArrayList(Vec3), diag: *Diagnostics) Error!void {
    out.clearRetainingCapacity();
    try sample(allocator, paves, fragments, i, out);
    if (out.items.len == 0) return diag.fail(error.Degenerate, .{ .code = .unclassified, .entity = .of(.face, fragments.items.items[i].face), .label = "a piece of a face with no area" });
}

/// Inside or outside the other operand, by rays from the first of `samples` off its
/// boundary, the band `band` wide about it (in a sliver one tolerance wide the clearest
/// sample is within the zone of the other's face that bounds it, and the next is not;
/// 2026-11-13); null when every sample lies on it. The first rays take the band the paves
/// put points on the other's faces within, the intersection tolerance: a hull's face at a
/// box's corner, its ridge 4e-5 over the box's bottom and the ridge's end and the edge
/// down from it on the box's side by the paves (2e-5 past it), lay within the tolerance of
/// the bottom and the side all over; its first sample past the zone lay 1.5e-5 outside the
/// side, where the paves had the face on it, and the ray kept the face over the bottom,
/// inside the box, its seams reading it inside (`edge_coedge_count`; the locus_solids
/// ReleaseSafe find cv, 2026-11-22).
fn byRay(allocator: std.mem.Allocator, paves: *const Paves, indexes: *const [2]index_mod.FaceIndex, operand: u1, samples: []const Vec3, band: f64, options: diagnostics.Options, diag: *Diagnostics) Error!?Class {
    const other = 1 - operand;
    for (samples) |p| {
        switch (try point_in_body.classifyWithin(allocator, paves.operands[other], &indexes[other], p, band, options, diag)) {
            .inside => return .inside,
            .outside => return .outside,
            .boundary => continue,
        }
    }
    return null;
}

/// Whether fragment `i` lies beyond the other operand's box by `band`: every sample of it
/// does (`sample` puts them in the fragment's plane within its loops, so within the box of
/// its corners put on that plane), and `byRay` reads the first outside with no ray
/// (`point_in_body.classifyWithin`'s first test), so the fragment is outside without its
/// samples. The corners' box is grown by their farthest distance from the plane and the
/// zone, which covers the rounding of a sample put back in space. The one difference from
/// sampling it: a fragment with no samples (no area, or rings the triangulator refuses) is
/// not refused here as `samplesOf` refuses it; asking `sample` for that much triangulates
/// every far fragment, 1.48× on 64 pegs joined to a plate (2026-12-23), so a far fragment
/// of no area reads outside as any other far fragment does. Its refusal moves, it is not
/// dropped (Leo, 2026-12-23): a far fragment is a whole face the other operand never
/// touched, so it reaches the result as it is, and the checker every result is read by
/// (`pipeline.refuseInvalid`) refuses a face of no area as `sliver_face` (`Degenerate`,
/// stage check) where this refused it `unclassified`. Rings the triangulator refuses are
/// left to the checker's loop rules (`loop_winding` and the rest), which need not refuse
/// every such ring; a face that passed the operand's checks is not expected to bring one.
/// The exact refusal here is kept aside (handoff s11-degenerate.patch).
fn beyondBox(paves: *const Paves, fragments: *const Fragments, indexes: *const [2]index_mod.FaceIndex, i: usize, band: f64) bool {
    const fragment = fragments.items.items[i];
    const other = &indexes[1 - fragment.operand];
    const frame = planar_faces.frameOf(paves.operands[fragment.operand], types.FaceIndex.of(fragment.face)).?;
    var box = geometry.Box3.empty;
    var off: f64 = 0;
    for (fragments.loopsOf(i)) |loop| for (fragments.loopVertices(loop)) |v| {
        const p = paves.point(v);
        box.grow(p);
        off = @max(off, @abs(frame.toLocal(p)[2]));
    };
    return !box.inflated(off + paves.operands[fragment.operand].tol.zone).overlaps(other.box.inflated(band));
}

/// Inside or outside the other operand, by rays from the corners of fragment `i` the paves
/// put on nothing of it (`on`, `operandsOn`), into `out`; null when it has none. A corner
/// on nothing of the other lies beyond the tolerance and its gap of every face, edge and
/// vertex of it, and so off its boundary, and the fragment, which meets the other only
/// along its pieces on it, is on the corner's side (OCCT's `ComputeState`: a face's state
/// by an edge not on the other solid before a point inside it). Taken where every sample
/// lies on the other's boundary: a face a corner of which lay its zone off its plane (a
/// boolean's merged vertex), 0.4° off a box's face, its corner past the tolerance over it
/// and its plane within the zone of it all over the piece the box's face cut off (the 10K
/// session on c3a83ee8, locus_solids).
fn byCorner(allocator: std.mem.Allocator, paves: *const Paves, indexes: *const [2]index_mod.FaceIndex, fragments: *const Fragments, i: usize, on: []const u2, out: *std.ArrayList(Vec3), options: diagnostics.Options, diag: *Diagnostics) Error!?Class {
    const fragment = fragments.items.items[i];
    const other_bit = @as(u2, 1) << (1 - fragment.operand);
    out.clearRetainingCapacity();
    for (fragments.loopsOf(i)) |loop| for (fragments.loopVertices(loop)) |v| {
        if (on[v] & other_bit == 0) try out.append(allocator, paves.point(v));
    };
    return byRay(allocator, paves, indexes, fragment.operand, out.items, paves.operands[1 - fragment.operand].tol.zone, options, diag);
}

/// Where each needle the paves closed onto the line between two merged vertices
/// (`imprint.Collapsed`) lies against the other operand, which meets it at its ends alone: by
/// the line's middle and its ends the paves put on nothing of the other, read as a fragment's
/// samples and corners are. Null for one that runs along the other's boundary, within reach of
/// it from end to end. The caller's to free.
pub fn collapsedSides(allocator: std.mem.Allocator, paves: *const Paves, collapsed: []const imprint.Collapsed, options: diagnostics.Options, diag: *Diagnostics) Error![]?Class {
    const out = try allocator.alloc(?Class, collapsed.len);
    errdefer allocator.free(out);
    if (collapsed.len == 0) return out;
    var indexes: [2]index_mod.FaceIndex = undefined;
    indexes[0] = try index_mod.FaceIndex.build(allocator, paves.operands[0], diag);
    defer indexes[0].deinit(allocator);
    indexes[1] = try index_mod.FaceIndex.build(allocator, paves.operands[1], diag);
    defer indexes[1].deinit(allocator);
    const on = try operandsOn(allocator, paves);
    defer allocator.free(on);
    for (collapsed, out) |c, *class| {
        try options.checkCancel();
        const other_bit = @as(u2, 1) << (1 - c.operand);
        const middle = pave.middle(paves.point(c.vertices[0]), paves.point(c.vertices[1]));
        class.* = try byRay(allocator, paves, &indexes, c.operand, &.{middle}, paves.tol.xsect, options, diag);
        for (c.vertices) |v| {
            if (class.* != null) break;
            if (on[v] & other_bit != 0) continue;
            class.* = try byRay(allocator, paves, &indexes, c.operand, &.{paves.point(v)}, paves.operands[1 - c.operand].tol.zone, options, diag);
        }
    }
    return out;
}

/// Which operands each merged vertex lies on, as bits (`1 << operand`): its own, and those
/// it lies on a face of (the paves' incidences, a vertex on an edge or a vertex among them).
fn operandsOn(allocator: std.mem.Allocator, paves: *const Paves) Error![]u2 {
    const on = try allocator.alloc(u2, paves.points.items.len);
    @memset(on, 0);
    for (paves.incidences.items) |inc| on[inc.vertex] |= @as(u2, 1) << inc.face.operand;
    for (paves.owners.items, on) |owners, *o| o.* |= owners;
    return on;
}

/// Where a fragment's boundary lies on the other operand: the wedges about each piece the paves made
/// (`about_edge.Fans`), and the faces a seam is placed on.
const Seams = struct {
    const FaceKey = struct { operand: u1, face: u32 };
    fans: *const about_edge.Fans,
    /// Each face's edges in trees, built the first time a section on a face with many
    /// (`face_edges.INDEXED_AT_LEAST`) is placed, as the paves keep them; null for a face
    /// scanned edge by edge.
    indexed: std.AutoHashMapUnmanaged(FaceKey, ?face_edges.FaceEdges) = .empty,

    fn deinit(self: *Seams, allocator: std.mem.Allocator) void {
        var it = self.indexed.valueIterator();
        while (it.next()) |entry| if (entry.*) |*index| index.deinit(allocator);
        self.indexed.deinit(allocator);
    }

    /// Face `g` of operand `k`'s edges in trees when it has many, reaching as far as a
    /// placement asks (the tolerance, a point's gap and an edge's of the zone at most each,
    /// the zone an edge's merged ends lie within of its own, `Paves.boundaryOf`, and D27's
    /// band).
    fn edgesOf(self: *Seams, allocator: std.mem.Allocator, paves: *const Paves, k: u1, g: types.FaceIndex, diag: *Diagnostics) Error!?*const face_edges.FaceEdges {
        const entry = try self.indexed.getOrPut(allocator, .{ .operand = k, .face = @backingInt(g) });
        if (!entry.found_existing) {
            entry.value_ptr.* = null;
            const body = paves.operands[k];
            var count: usize = 0;
            var loops = traverse.Loops.init(body, g);
            while (loops.next() catch return corrupt(diag)) |l| {
                var it = traverse.Coedges.init(body, l);
                while (it.next() catch return corrupt(diag)) |_| count += 1;
            }
            if (count >= face_edges.INDEXED_AT_LEAST) entry.value_ptr.* = try face_edges.FaceEdges.build(allocator, body, g, paves.tol.xsect + 3 * paves.tol.zone + paves.decide.band(), diag);
        }
        return if (entry.value_ptr.*) |*index| index else null;
    }
};

/// Fragment `i`'s side of the other operand by its seams: the pieces of its boundary lying
/// on the other (a piece of one of its edges or a section segment, as the paves made them),
/// each read by the faces about it, as OCCT's `BOPTools_AlgoTools::IsInternalFace` takes a
/// split face's state from the dihedral at a section edge (Leo, 2026-11-14; seams first,
/// the M0–M4 review, 2026-11-15): the direction from the piece into the fragment (square
/// to it in the fragment's plane, the loop having the fragment on its left) against the
/// other's face the piece is a section with, behind which is inside, or against the wedge
/// of material between the other's two faces along the edge the piece is a piece of. Width
/// plays no part, as it does for a ray from a sample: a strip 2.5e-5 wide under a face
/// rising from its section at 26.6° has no point farther than 1.1e-5 from it (the 10K fuzz
/// session, 2026-11-14). `clear_only`: by the pieces that show their side clearly (`Side`),
/// two of them disagreeing a contradiction of the paves, refused (`unclassified`); else by
/// every piece, as the last resort for a fragment no ray decides, null when two disagree.
/// Null when no piece decides (none lies on the other, the faces there are in one plane
/// with the fragment's, or the edge a piece is of runs across that plane: `wedgeSide`).
/// A spur of the fragment (a piece its loops run there and back, a section or an edge of
/// the other ending inside the face) decides nothing: the fragment lies on both sides of
/// it, so its two runs read the two sides of the other's material there, as OCCT's
/// `IsInternalFace` passes over an edge internal to the face it classifies, and as `sample`
/// triangulates a fragment without its spurs. A hull's edge lying in a face's plane from
/// the face's boundary to the hull's apex 2.8e-5 inside it, the hull's faces along it one
/// above the plane and one below it within the tolerance, read the fragment inside along
/// one run and outside along the other (`unclassified`; the cd fork's solids fuzz run,
/// cg, 2026-11-22).
fn bySeam(allocator: std.mem.Allocator, paves: *const Paves, seams: *Seams, fragments: *const Fragments, i: usize, clear_only: bool, diag: *Diagnostics) Error!?Class {
    const fragment = fragments.items.items[i];
    const normal = in_face.outwardNormal(paves.operands[fragment.operand], types.FaceIndex.of(fragment.face), .{ 0, 0 });
    const other: u1 = 1 - fragment.operand;
    var found: ?Class = null;
    // Every piece is read, a disagreement of the unclear ones answering null only once all
    // are (each piece's refusals then raised whatever its place in the loops: S12)
    var disagree = false;
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        for (vertices, 0..) |x, k| {
            const y = vertices[(k + 1) % vertices.len];
            if (seams.fans.of(other, x, y).len == 0) continue;
            // A spur, run back the other way in the fragment's loops, has the fragment on
            // both sides and bounds no region of it
            if (fragments.steps(i, y, x)) continue;
            const into = vec.normalized(vec.cross(normal, vec.sub(paves.point(y), paves.point(x)))) orelse continue;
            const side = (try pieceSide(allocator, paves, seams, fragments, i, other, x, y, normal, into, diag)) orelse continue;
            if (clear_only and !side.clear) continue;
            if (found) |c| {
                if (c == side.class) continue;
                // Clear seams disagreeing contradict the paves; the rest only fail to decide
                if (!clear_only) {
                    disagree = true;
                    continue;
                }
                return diag.fail(error.IntersectionFailed, .{ .code = .unclassified, .entity = .of(.face, fragment.face), .label = "a fragment whose seams on the other operand put it on both sides of it" });
            } else found = side.class;
        }
    }
    return if (disagree) null else found;
}

/// A piece's side of the other operand, and whether the piece shows it clearly: where the
/// fragment leaves it past the tolerance of every face it is read by while over that face
/// (`departs`), along an edge of the other or along a section whose middle lies in its face
/// beyond reach of the face's boundary. Within reach of that boundary the face's neighbour
/// bounds the material too: a
/// piece 6e-5 long at a corner of a prism's bottom, read by the bottom alone, was inside
/// where the fragment's pieces along the prism's edges had it outside (OCCT's H7 thinned to
/// 3 tolerances), while the pieces of a section triangle 3e-5 a side, all within reach of
/// a tetrahedron's tip edges, are rightly inside (the tip through a box's top).
const Side = struct { class: Class, clear: bool };

/// The side of operand `other` that direction `into` leaves the piece from merged vertex
/// `x` to `y` towards, in a face of normal `normal`: by the two wedges of `other`'s material
/// about the piece that it leaves between (`about_edge.Fans.beside`; of one wedge, by it). Of
/// an edge, by the material between its two faces (`wedgeSide`; inside either where solids
/// touch along the piece, clearly where one shows it clearly, outside clearly only where both
/// do); of a section, behind the face `g` it is with (`sectionSide`; clear when
/// its middle lies in `g` beyond reach of `g`'s boundary, `in_face.placeWithin`, the paves'
/// decision, and the fragment leaves it past the tolerance of `g` over `g`, `departs`). Null for a face there in
/// one plane with the fragment's face `face`, as the paves decided it (`Paves.inOnePlane`:
/// one region with it, the twins' to decide), or when `into` runs along `g` to rounding.
/// The side is the fragment's corners' where they lie on one side of `g` (`faceSide`),
/// else the turn. A face parallel to the fragment's within the angular tolerance and not
/// in one plane with it shows its side as any other, by the sign of the turn however small
/// where its corners cross it (OCCT's `IsInternalFace` reads the dihedral to its angular
/// precision): the paves made a section
/// of the two along the line through the merged vertices on both, their planes within the
/// tolerance of each other there (`pave.hingedWithin`: farther apart they do not meet, and
/// the turn tells no side), and the fragment beside it is on the side the face turns from
/// it, wherever the planes' own line runs. Passed
/// over as parallel, a strip of a plate's top beside the line through two corners of a
/// hull's top, 0.8° off it and 1.8e-4 under it there, was left to a ray: the planes' own
/// line ran through the strip 0.0127 from the corners', its points lay either side of
/// the hull's top within 2.2e-4, and the first of them clear of it, over it, kept the
/// strip the hull's top covers (`edge_coedge_count`; the session on 6f0faa84, bl). The
/// turn is the side only where the fragment reaches it: where every corner of the fragment
/// off `g`'s plane (past the paves' rounding) lies on one side of it, the fragment lies on
/// that side whatever the turn (`cornersSide`), for any face (ew). A face 1e-9 rad off a box's side and 2e-5
/// outside it, hinged where its edge lay within the tolerance of the side, turned toward
/// the box but met its plane 2e4 away: by the turn its fragment was inside, every corner
/// of it outside, and its seams disagreed with its operand's beyond the box
/// (`unclassified`; the ReleaseSafe session on a1444371, ci, 2026-11-22). With corners
/// either side the fragment crosses the plane, and the turn says which way it leaves the
/// piece (bl).
fn pieceSide(allocator: std.mem.Allocator, paves: *const Paves, seams: *Seams, fragments: *const Fragments, i: usize, other: u1, x: u32, y: u32, normal: Vec3, into: Vec3, diag: *Diagnostics) Error!?Side {
    // In the material of any solid whose edge it is (the operand's solids do not
    // overlap): a box's back face holding the line a hull's edge touched it along
    // read the fragment in front of it, outside, though inside the hull's wedge (the
    // nightly, 2026-11-18)
    // Inside clearly by either; outside clearly only by both, each clear. Both
    // are read, whatever their order (S12)
    var read = false;
    var inside_clear = false;
    var inside = false;
    var clear = true;
    const at: Reading = .{ .middle = vec.lerp(paves.point(x), paves.point(y), 0.5), .gap = @max(paves.gaps.items[x], paves.gaps.items[y]), .into = into };
    for (seams.fans.beside(paves, other, x, y, into)) |found| {
        const wedge = found orelse continue;
        const side = (if (wedge.edge == .none)
            try sectionSide(allocator, paves, seams, fragments, i, other, wedge.faces[0], x, y, normal, at, diag)
        else
            try wedgeSide(allocator, paves, seams, fragments, i, other, wedge, normal, at, diag)) orelse continue;
        read = true;
        if (side.class == .inside and side.clear) inside_clear = true;
        if (side.class == .inside) inside = true;
        clear = clear and side.clear;
    }
    if (!read) return null;
    if (inside_clear) return .{ .class = .inside, .clear = true };
    return .{ .class = if (inside) .inside else .outside, .clear = clear and !inside };
}

/// `pieceSide` by face `g` of `other`, which the piece is a section with.
fn sectionSide(allocator: std.mem.Allocator, paves: *const Paves, seams: *Seams, fragments: *const Fragments, i: usize, other: u1, g: types.FaceIndex, x: u32, y: u32, normal: Vec3, of: Reading, diag: *Diagnostics) Error!?Side {
    const body = paves.operands[other];
    if (paves.inOnePlane(1 - other, fragments.items.items[i].face, @backingInt(g))) return null;
    const n_g = in_face.outwardNormal(body, g, .{ 0, 0 });
    const leave = sectionInto(paves, x, y, normal, n_g, of.into) orelse return null;
    const across = vec.dot(leave.into, n_g);
    if (@abs(across) <= SIDE_ROUNDING) return null;
    const at: Reading = .{ .middle = of.middle, .gap = of.gap, .into = leave.into };
    const edges = try seams.edgesOf(allocator, paves, other, g, diag);
    const clear = leave.clear and try in_face.placeWithin(paves.decide, paves.boundaryOf(other), body, g, at.middle, at.gap, edges, diag) == .inside and
        try departs(allocator, paves, seams, fragments, i, other, g, n_g, at, across, diag);
    return .{ .class = faceSide(paves, fragments, i, body, g, n_g, across), .clear = clear };
}

/// Where a seam is read: the piece's `middle`, the larger `gap` of its ends, and the way
/// `into` the fragment leaves it.
const Reading = struct { middle: Vec3, gap: f64, into: Vec3 };

/// Whether fragment `i`, leaving a piece at `at.middle` along `at.into` (`across` =
/// `into`·`n_g`), shows its side of face `g` of operand `other` (outward normal `n_g`)
/// clearly: the point where it has gone the reach behind or in front of `g`'s plane lies
/// in the fragment (`fragmentHolds`), and that point put back on the plane lies in `g`
/// beyond reach of its boundary (`in_face.placeWithin`). The one test of every face a seam
/// reads: a section's face (`pieceSide`) and each face of an edge's wedge (`wedgeSide`). A
/// face the fragment runs off before it is past the tolerance of it, or a fragment that
/// ends before it is, bounds nothing there beyond the tolerance, and the fragment's side is
/// another's to show. OCCT's `IsInternalFace` reads a split face's state at a point of the
/// face offset from the section edge past the tolerance
/// (`BOPTools_AlgoTools3D::PointNearEdge`, a point inside the face), at a section edge and
/// at an edge of the other solid alike.
/// A hull's edge across a plate's end, the plate 3 tolerances thick, lay on the end over
/// the plate's thickness, and the hull's face along it left the end 17.5° off it toward the
/// plate's inside: 1.8e-5 behind the end at most before it ran out under the plate's bottom,
/// within the tolerance of the end all the while. The piece's middle was 3e-5 from the
/// end's top and bottom, clear of them, and the face read inside the plate though every
/// point of it lay outside; its seams disagreed with the hull's other faces'
/// (`unclassified`; the ReleaseSafe session on ff515852, df, 2026-11-22). A sliver of a
/// fragment between its section with `g` and its own edge, within the tolerance of `g`
/// all over, read by the turn there the fragment's side of `g`: a hull's top a hair off
/// parallel to a plate's top (0.61°), a wedge of it 3.7e-5 under the plate's top beside
/// the hinge they meet along, the rest of the fragment above that top and in front of the
/// plate's side, read inside where its section with the side read it outside; a wall's
/// face along a plate's end, a strip of it 3.6e-4 wide beside its section with the end
/// and within 1.5e-4 of it, read outside where the fragment's sections with a hull's
/// faces read it inside (`unclassified`; the sessions on 419c261b, fa and fd). A fragment
/// of a box's side in the plane of a hull's edge, the edge's two faces 6° apart and a third
/// face of the other operand (another hull's bottom, which the edge pierced) meeting both
/// along edges that ran within reach of the piece: past the tolerance the fragment lay
/// behind that bottom, inside, as its section with it read, but the piece along the edge
/// read the wedge of the two faces alone, outside, the feet of its departures behind the
/// bottom and off both faces (`unclassified`; the locus_solids session on c3df3d81, fk).
fn departs(allocator: std.mem.Allocator, paves: *const Paves, seams: *Seams, fragments: *const Fragments, i: usize, other: u1, g: types.FaceIndex, n_g: Vec3, at: Reading, across: f64, diag: *Diagnostics) Error!bool {
    const body = paves.operands[other];
    const q = vec.addScaled(at.middle, at.into, incidence.reach(paves.tol, at.gap) / @abs(across));
    const origin = planar_faces.frameOf(body, g).?.origin;
    const foot = vec.addScaled(q, n_g, -vec.dot(vec.sub(q, origin), n_g));
    const edges = try seams.edgesOf(allocator, paves, other, g, diag);
    return try in_face.placeWithin(paves.decide, paves.boundaryOf(other), body, g, foot, at.gap, edges, diag) == .inside and fragmentHolds(paves, fragments, i, q);
}

/// Whether point `q`, on the plane of fragment `i`'s face, lies in the fragment: inside
/// its loops by their crossings in that plane (a spur, run both ways, crosses twice).
fn fragmentHolds(paves: *const Paves, fragments: *const Fragments, i: usize, q: Vec3) bool {
    const frame = planeOfFragment(paves, fragments, i);
    const at = planar_faces.flat(frame, q);
    var inside = false;
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        for (vertices, 0..) |v, k| {
            const a = planar_faces.flat(frame, paves.point(v));
            const b = planar_faces.flat(frame, paves.point(vertices[(k + 1) % vertices.len]));
            if ((a[1] > at[1]) == (b[1] > at[1])) continue;
            if (at[0] < a[0] + (at[1] - a[1]) * (b[0] - a[0]) / (b[1] - a[1])) inside = !inside;
        }
    }
    return inside;
}

/// The way a section piece from merged vertex `x` to `y` leaves into its fragment (of a
/// face of normal `normal`), against the other's face of normal `n_g`: square to the
/// faces' own line in the fragment's plane, the way the piece runs along that line, as
/// OCCT reads a section edge by its curve's tangent, not by the chord between its
/// vertices (`into`, which faces parallel within the angular tolerance keep: their line
/// is no direction, `faceSide` reads them by the fragment's corners). Both ends lie within
/// their reach of both planes, so a piece no longer along the line than its ends reach
/// across it runs any way the vertices' places put it: its side is not clear, as the paves
/// could not tell which way along the line it runs (a piece 5e-5 long at a tolerance of
/// 2e-5, its chord along the other face's normal, read the turn of its noise, outside,
/// where its fragment's piece along the line beside it read inside: the solids chain
/// moved whole in the nightly on ff515852, cz; a piece 5.4e-4 long at a tolerance of 2e-4,
/// 87° off the line, the same in the local session on ff515852, de). Null when the piece
/// runs across the line to rounding: to the largest band (`canonical.tieToRounding`), a
/// choice that refuses nothing (the seam then reads nothing and the next reading decides),
/// alike wherever the model lies; to this placement's rounding (`Paves.rounding`), which
/// grows with the coordinates, one piece could read a way in place and none far out (the
/// audit of 2026-12-14, the O3-c class).
const Leave = struct { into: Vec3, clear: bool };

fn sectionInto(paves: *const Paves, x: u32, y: u32, normal: Vec3, n_g: Vec3, into: Vec3) ?Leave {
    if (paves.tol.parallel(normal, n_g)) return .{ .into = into, .clear = true };
    const line = vec.normalized(vec.cross(normal, n_g)) orelse return .{ .into = into, .clear = true };
    const along = vec.dot(vec.sub(paves.point(y), paves.point(x)), line);
    if (canonical.tieToRounding(paves.tol, along, 0)) return null;
    const way = if (along > 0) line else vec.scale(line, -1);
    const reaches = incidence.reach(paves.tol, paves.gaps.items[x]) + incidence.reach(paves.tol, paves.gaps.items[y]);
    return .{ .into = vec.normalized(vec.cross(normal, way)) orelse return null, .clear = @abs(along) > reaches };
}

/// The side of face `g` of `body` (outward normal `n_g`) fragment `i` lies on beyond a
/// piece it leaves `across` = `into`·`n_g` toward: the side every corner of it off `g`
/// lies on (`cornersSide`, the paves' record for the corners they put on `g`), and only
/// where its corners lie on both sides of `g`'s plane, or none off it, the turn (behind
/// `g`, inside), as a section's (`pieceSide`) and an edge's faces (`wedgeSide`) alike,
/// where the paves hold the fragment in no face's plane there (beside a face in its plane
/// the fragment is read in that plane, by the turn: `wedgeSide`, fh). A
/// planar fragment whose corners lie on one side of a plane lies on that side all over,
/// so it leaves the piece toward it whatever the turn says; the turn is the direction
/// the planes' own line gives, and the piece, between ends within their reach of both
/// planes, lies off that line by as much as the reach over the sine of their angle: the
/// turn reads the fragment's side only where the fragment crosses the plane (bl).
/// First for faces parallel within the angular tolerance (ci: a face 1e-9 rad off a
/// box's side, 2e-5 outside it, turned toward the box), then for pieces whose turn is
/// not clear (eu: a hull's apex 1e-5 over a thin wall's top, its sliver's section with
/// the top across the planes' line), and for every face since find ew (the
/// locus_solids session on 73d5d8ee, run 156222): a box's bottom 0.97° off a wall's
/// bottom and crossing it, a triangle of the box's bottom in front of another box's
/// front closed at its tip, where the bottom lay 1.5e-5 over the wall's, by a section
/// from that box's corner (put on the wall's bottom by the paves, 1e-3 from the planes'
/// own line) to the bottom's front edge: the section ran 70° off the line, and the turn
/// read the triangle outside, below the wall's bottom, where every corner of it off that
/// bottom lay above it and its section with the wall's side read it inside
/// (`unclassified`).
fn faceSide(paves: *const Paves, fragments: *const Fragments, i: usize, body: *const Body, g: types.FaceIndex, n_g: Vec3, across: f64) Class {
    const turned: Class = if (across < 0) .inside else .outside;
    return cornersSide(paves, fragments, i, body, g, n_g) orelse turned;
}

/// The side of face `g` of `body` (outward normal `n_g`) every corner of fragment `i` off
/// `g`'s plane lies on: outside in front of it, inside behind it; null when its corners
/// lie on both sides, or none off it past the paves' rounding. A corner the paves put on
/// `g` (`Paves.onFace`, their record, as `pave.lies` reads it) is on it, whatever its
/// height, which is noise up to its reach (the audit of the later phases, audit-8-9 A5
/// and C2: a hinge's merged vertex on the far side of the rest left the side to the turn;
/// find eu: the apex the paves put on a wall's top, 1e-5 over it, read in front of it
/// against the corner 3e-5 under it). The one reading of which side of a face a fragment
/// lies on, the turn's only where it is null (ew): the
/// classification's (`faceSide`), whose class orders the result's faces about an edge
/// where solids touch (`about_edge.pair`).
/// A corner off the plane only by rounding is on it, a choice that refuses nothing: by
/// the rounding at the largest coordinate the tolerance takes (`canonical.tieToRounding`),
/// the same wherever the model lies, never by the paves' own band, which grows with the
/// model's distance from the origin (`canonical.sameToRounding`'s rule; the audit of
/// 2026-12-14, O3-c).
fn cornersSide(paves: *const Paves, fragments: *const Fragments, i: usize, body: *const Body, g: types.FaceIndex, n_g: Vec3) ?Class {
    const origin = planar_faces.frameOf(body, g).?.origin;
    var front = false;
    var behind = false;
    const of: u1 = if (body == paves.operands[0]) 0 else 1;
    const on = paves.onFaceOf(of, @backingInt(g));
    // A few corners from all about a fragment of many first: of one that crosses the plane they
    // mostly say so, and a comb's top crosses the plane of each tooth's sides (find uy)
    for ([_]bool{ true, false }) |few| for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        const step = if (few) vertices.len / FEW_CORNERS else 1;
        if (step == 0 or (few and step == 1)) continue;
        var k: usize = 0;
        while (k < vertices.len) : (k += step) {
            const m = vertices[k];
            const height = vec.dot(vec.sub(paves.point(m), origin), n_g);
            if (canonical.tieToRounding(paves.tol, height, 0) or on.has(m)) continue;
            if (height > 0) front = true else behind = true;
            if (front and behind) return null;
        }
    };
    if (front == behind) return null;
    return if (front) .outside else .inside;
}

/// The side of operand `other` that the fragment leaves the edge of its `wedge` towards (at `at`, in a
/// face of normal `normal`), and whether it shows it clearly: in the material between the
/// edge's two faces, behind both at a convex
/// edge and behind either at a concave one. A face of the two in one plane with the
/// fragment's bounds the material along that plane, so the other face decides alone where
/// `into` runs beyond the edge, away from it: in front of the other at a convex edge, behind
/// it at a concave one (a plate's front inside a notch 1.25 tolerances deep under its edge,
/// the notched front in its plane, every point of it within the tolerance of the notch's
/// sides, which no ray decides: the edge-case matrix, 2026-11-16). That is the turn, read
/// in the plane the paves put the fragment in (D28), never the fragment's corners: the
/// paves hold the fragment in the face's plane, the edge lies in it, and the other face's
/// plane meets it along the edge, so past the edge the fragment lies wholly on the side
/// the turn shows (OCCT's `GetFaceOff`, by the angles about the edge alone). Its corners
/// lie off that plane by as much as the tolerance, and against a face steep to it their
/// heights are that offset over the tangent of the angle: a box's side 1e-4 beyond a
/// hull's face, in one plane with it by the paves, met the hull's bottom edge, whose
/// other face, 18.4° off, crossed the side's plane 3e-4 under the edge and below the
/// fragment; every corner lay behind that face, inside, where the fragment lay in front
/// of the face in the plane and outside the hull, as its seam on the hull's slanted edge
/// read it (`unclassified`; the locus_solids session on 3b5e72da, fh). The wedge bounds the
/// fragment's region only along an edge in the fragment's plane (within the angular
/// tolerance, `canonical.Comparison.lineInPlane`, as `pipeline.pairTouching` reads the
/// result's wedges): an edge across that plane,
/// a piece of it on the face by reach alone, bounds no region of it, its faces cutting the
/// plane along their own lines, and reads no side (a hull's edge across a plate's side
/// 2.1 tolerances tall at 15.5°, within the tolerance of it over the crossing, read the
/// side's piece inside the hull outside, 2.2° off the hull's face: the 10K session on
/// 2b26eef1; Leo, 2026-11-17); at the angular tolerance to rounding, refused
/// (`at_tolerance`, D27). A face of the edge is in one plane with the fragment's face `face`
/// as the paves decided it (`Paves.inOnePlane`), as for a section (`pieceSide`), not by
/// the angle between them: a face parallel to the fragment's within the angular tolerance
/// and not in one plane with it shows its side by the sign of the turn however small,
/// and a narrow face the paves hold in the plane at any angle is in it (a hull's top
/// 0.8° off a plate's, its edge 1.8e-4 under the plate's top and the top rising from it
/// over the plate's side: the strip of the plate's top beside the edge, passed over as in
/// the top's plane, was left to a ray, which read it outside, the edge with three faces;
/// bl's configuration with the seam a piece of the hull's edge, the audit of decisions
/// made twice, 2026-11-22). Null for a curved edge, an edge across the plane, `into`
/// running onto a face in that plane (one region with it, the twins' to decide) or along
/// a face to rounding, or both faces in that plane. With neither face in that plane, each
/// shows the side the fragment's corners lie on where they lie on one side of it, as a
/// section's does (`faceSide`; ci, ew). Clear only where the fragment leaves the edge past
/// the tolerance of each face it reads while over that face (`departs`, as a section's
/// face): near the edge's end a third face of the operand may bound the material within
/// reach of the piece, its edges with the two faces running there across the fragment's
/// plane, and the wedge alone then reads a sliver of the fragment (fk).
fn wedgeSide(allocator: std.mem.Allocator, paves: *const Paves, seams: *Seams, fragments: *const Fragments, i: usize, other: u1, wedge: *const about_edge.Wedge, normal: Vec3, at: Reading, diag: *Diagnostics) Error!?Side {
    const into = at.into;
    const face = fragments.items.items[i].face;
    const body = paves.operands[other];
    switch (canonical.verdict(&.{canonical.Comparison.lineInPlane(wedge.along, normal, paves.tol.angle)})) {
        .same => {},
        .apart => return null,
        .at_tolerance => |c| return diag.fail(error.Degenerate, .{ .code = .at_tolerance, .entity = .of(.edge, @backingInt(wedge.edge)), .label = "an edge of the other operand on a fragment's face, in its plane or across it, the angle between them the angular tolerance to rounding", .measured = c.measured, .threshold = c.limit }),
    }
    const f1, const f2 = wedge.faces;
    const n1 = in_face.outwardNormal(body, f1, .{ 0, 0 });
    const n2 = in_face.outwardNormal(body, f2, .{ 0, 0 });
    const in_plane = [2]bool{ paves.inOnePlane(1 - other, face, @backingInt(f1)), paves.inOnePlane(1 - other, face, @backingInt(f2)) };
    if (in_plane[0] and in_plane[1]) return null;
    if (in_plane[0] or in_plane[1]) {
        const face_n = if (in_plane[0]) n1 else n2;
        const other_n = if (in_plane[0]) n2 else n1;
        const onto = vec.cross(face_n, if (in_plane[0]) vec.neg(wedge.along) else wedge.along);
        if (vec.dot(into, onto) > 0) return null;
        // In the plane the paves put the fragment in, which holds the edge, the other face
        // meets it along the edge: past the edge the fragment is on the side the turn
        // shows, not where its corners lie off that plane (fh)
        const turn = vec.dot(into, other_n);
        if (@abs(turn) <= SIDE_ROUNDING) return null;
        const clear = try departs(allocator, paves, seams, fragments, i, other, if (in_plane[0]) f2 else f1, other_n, at, turn, diag);
        return .{ .class = if (turn < 0) .inside else .outside, .clear = clear };
    }
    // Along a face to rounding, no side (as a section's, `pieceSide`)
    const across = [2]f64{ vec.dot(into, n1), vec.dot(into, n2) };
    if (@abs(across[0]) <= SIDE_ROUNDING or @abs(across[1]) <= SIDE_ROUNDING) return null;
    const behind_first = faceSide(paves, fragments, i, body, f1, n1, across[0]) == .inside;
    const behind_second = faceSide(paves, fragments, i, body, f2, n2, across[1]) == .inside;
    const inside = if (wedge.convex()) behind_first and behind_second else behind_first or behind_second;
    const clear = try departs(allocator, paves, seams, fragments, i, other, f1, n1, at, across[0], diag) and
        try departs(allocator, paves, seams, fragments, i, other, f2, n2, at, across[1], diag);
    return .{ .class = if (inside) .inside else .outside, .clear = clear };
}

fn corrupt(diag: *Diagnostics) Error {
    return diagnostics.corrupt(diag, "the other operand");
}

/// Joins in `parent` the undecided fragments of one operand that share an edge piece
/// (consecutive merged vertices of their loops, run opposite ways) the other operand
/// touches nowhere but at its ends: no face of the other holds both ends (the paves'
/// incidences, `VertexFaces`; a piece neither end of which lies on the other, `on`, is the
/// plainest). The paves put every place where the other's boundary meets a piece on a
/// merged vertex of it, and a piece lying on that boundary lies in one of its faces or
/// along one of its edges, both ends on that face (the edge's two faces): a piece whose
/// ends share no face of the other runs through its inside or its outside between them,
/// and the fragments either side of it lie on one side of the other, as OCCT's builder
/// gathers faces into connexity blocks across every edge but the other solid's own
/// (`BOPAlgo_Builder::FillIn3DParts`, `MakeConnexityBlocks` avoiding the solid's
/// borders). Joined only where neither end lay on the other, a sliver of a plate's side
/// had no reading of its own and no component: its two other pieces ran along a hull's
/// edges from the hull's corner 1.5e-5 behind the side (on it by the paves) to the side's
/// top edge, across the side's plane at 24° and 27° (`wedgeSide`: no region), and every
/// sample and corner of it lay within the zone of the hull; its piece of the side's top
/// edge, inside the hull from one of those edges to the other and on no face of it, joins
/// it to the top's fragment there, read inside by a ray (`unclassified`, every operation
/// either way round; the locus_solids session on 8536a304, gi).
fn joinComponents(allocator: std.mem.Allocator, paves: *const Paves, fragments: *const Fragments, on: []const u2, decided: []const bool, parent: []u32) Error!void {
    const Key = struct { operand: u1, lo: u32, hi: u32 };
    var first_use: std.AutoHashMapUnmanaged(Key, u32) = .empty;
    defer first_use.deinit(allocator);
    var faces = try VertexFaces.build(allocator, paves);
    defer faces.deinit(allocator);
    for (fragments.items.items, 0..) |fragment, i| {
        if (decided[i]) continue;
        const other_bit = @as(u2, 1) << (1 - fragment.operand);
        for (fragments.loopsOf(i)) |loop| {
            const vertices = fragments.loopVertices(loop);
            for (vertices, 0..) |u, k| {
                const w = vertices[(k + 1) % vertices.len];
                if (u == w) continue;
                if ((on[u] & on[w]) & other_bit != 0 and faces.share(u, w, 1 - fragment.operand)) continue;
                const entry = try first_use.getOrPut(allocator, .{ .operand = fragment.operand, .lo = @min(u, w), .hi = @max(u, w) });
                if (!entry.found_existing) {
                    entry.value_ptr.* = @intCast(i);
                    continue;
                }
                const j = entry.value_ptr.*;
                if (decided[j]) continue;
                // The smaller root wins: components are named by their first fragment
                union_find.unite(parent, @intCast(i), j);
            }
        }
    }
}

/// The faces the paves put each merged vertex on (`Paves.incidences`, by vertex, each
/// vertex's in the incidences' order: by operand, then face): which faces two vertices
/// share, without a search per face.
const VertexFaces = struct {
    /// Vertex `v`'s faces: `faces[start[v]..start[v + 1]]`.
    start: []u32,
    faces: []pave.FaceRef,

    fn build(allocator: std.mem.Allocator, paves: *const Paves) Error!VertexFaces {
        const n = paves.points.items.len;
        const start = try allocator.alloc(u32, n + 1);
        errdefer allocator.free(start);
        @memset(start, 0);
        for (paves.incidences.items) |inc| start[inc.vertex + 1] += 1;
        for (1..n + 1) |v| start[v] += start[v - 1];
        const faces = try allocator.alloc(pave.FaceRef, paves.incidences.items.len);
        errdefer allocator.free(faces);
        const next = try allocator.dupe(u32, start[0..n]);
        defer allocator.free(next);
        // The incidences are sorted by face, so each vertex's faces come in that order
        for (paves.incidences.items) |inc| {
            faces[next[inc.vertex]] = inc.face;
            next[inc.vertex] += 1;
        }
        return .{ .start = start, .faces = faces };
    }

    fn deinit(self: *VertexFaces, allocator: std.mem.Allocator) void {
        allocator.free(self.start);
        allocator.free(self.faces);
    }

    /// Whether the paves put merged vertices `u` and `w` on one face of `operand`.
    fn share(self: *const VertexFaces, u: u32, w: u32, operand: u1) bool {
        const a = self.faces[self.start[u]..self.start[u + 1]];
        const b = self.faces[self.start[w]..self.start[w + 1]];
        var i: usize = 0;
        var j: usize = 0;
        while (i < a.len and j < b.len) {
            const x = a[i];
            const y = b[j];
            if (x.operand == y.operand and x.face == y.face) {
                if (x.operand == operand) return true;
                i += 1;
                j += 1;
            } else if (x.operand < y.operand or (x.operand == y.operand and x.face < y.face)) i += 1 else j += 1;
        }
        return false;
    }
};

/// Each fragment's class by its shell, one point per shell classified against the other
/// operand (the containment table, §7.4 step 0: operands the paves found apart, each shell
/// wholly inside or outside the other). The point is a vertex of the shell's first face; on
/// the other's boundary it contradicts the paves (`unclassified`).
pub fn byShell(allocator: std.mem.Allocator, paves: *const Paves, fragments: *const Fragments, options: diagnostics.Options, diag: *Diagnostics, stats: *Stats) Error![]Classified {
    var indexes: [2]index_mod.FaceIndex = undefined;
    indexes[0] = try index_mod.FaceIndex.build(allocator, paves.operands[0], diag);
    defer indexes[0].deinit(allocator);
    indexes[1] = try index_mod.FaceIndex.build(allocator, paves.operands[1], diag);
    defer indexes[1].deinit(allocator);
    // Each operand's shells' classes, by shell index, decided once
    var decided: [2][]?Class = .{ &.{}, &.{} };
    defer for (decided) |d| allocator.free(d);
    for (0..2) |k| {
        decided[k] = try allocator.alloc(?Class, paves.operands[k].shells.items.len);
        @memset(decided[k], null);
    }
    const classes = try allocator.alloc(Classified, fragments.items.items.len);
    errdefer allocator.free(classes);
    for (fragments.items.items, classes, 0..) |fragment, *out, i| {
        const body = paves.operands[fragment.operand];
        const other = 1 - fragment.operand;
        const shell = @backingInt(body.face(types.FaceIndex.of(fragment.face)).shell);
        if (decided[fragment.operand][shell] == null) {
            try options.checkCancel();
            const loop = fragments.loopsOf(i)[0];
            const p = paves.point(fragments.loopVertices(loop)[0]);
            stats.rays += 1;
            decided[fragment.operand][shell] = switch (try point_in_body.classify(allocator, paves.operands[other], &indexes[other], p, options, diag)) {
                .inside => .inside,
                .outside => .outside,
                .boundary => return diag.fail(error.IntersectionFailed, .{ .code = .unclassified, .entity = .of(.face, fragment.face), .label = if (fragment.operand == 0) "a shell of the first operand, which the paves found apart from the second" else "a shell of the second operand, which the paves found apart from the first" }),
            };
        }
        out.* = .{ .class = decided[fragment.operand][shell].? };
    }
    return classes;
}

/// Whether fragment `i`, of a face not in one plane with its twin `j`'s, is the pair's copy
/// the result keeps: the one whose face's plane holds the region (their merged vertices)
/// more closely, a tie (to rounding, `canonical.tieToRounding`, alike wherever the model
/// lies) by the boolean's tie rule (`planar_faces.TieFace.beforeAlong`, at the region's
/// centroid), its inner plane read along the faces' outward normals where they face alike
/// (`on_same`; two faces of a twin pair are never parallel within the angle, or they would
/// be in one plane). Not the first operand's, which made the result hang on the operands'
/// order where the two faces are two planes: the region joins its own face's other
/// fragments (one record), so A ∪ B kept a hull's corner the region reached and B ∪ A a
/// flat tetrahedron's face over it (the 10K fuzz session, 2026-11-15). Both orders measure
/// alike and choose alike. To this placement's rounding (`sameToRounding`) the tie moved
/// with the model: a triangle 1e-4 by 2.5e-5 where a hull's corner lay on a box's side,
/// the two planes 0.057 rad apart and holding its merged corners (each midway between
/// them) 7.060e-7 and 7.049e-7 off, kept the box's copy in place and, 3e5 out where the
/// band was 4e-9, the hull's by the tie rule, which read no inner plane for two faces not
/// parallel and took the operands' order; the hull's copy merged into none of the box's
/// side, and the union moved whole had a vertex more (find id, the locus session on
/// b2ca647d; the audit of 2026-12-06's C5). Tied to the rounding at the largest
/// coordinate, the box's side is the inner plane at the region's centroid (it lies
/// 4.7e-7 outside the side and as far inside the hull's face), alike in every frame and
/// either way round. Where the tie rule tells the two apart only by the operands' order
/// (`TieFace.aheadAlong` null: the inner plane tied too, one zone), the pair is `tied`,
/// as a coplanar group whose planes tie but by the operands' order is (D28's exception,
/// `pipeline.Provenance.middleHolds`, Leo 2026-12-02): two planes at an angle have no
/// plane between them to take, and a copy taken by the operands' order joins its own
/// face's other fragments, so the result keeping the region is refused (D27,
/// `at_tolerance`, `select.run`). The first operand's copy kept a hull's corner 2.5e-5
/// inside a box's side within the zone of its bottom, the box first left it out: the
/// planes held the triangle there 6.124e-6 and 6.000e-6 off at its farthest corner and
/// 1.225e-6 and 1.333e-6 at its centroid, each within the largest band (1.42e-7), and
/// the union had a vertex more one way round than the other (find jl, the locus_solids
/// nightly on 1b7e0007).
fn represents(paves: *const Paves, fragments: *const Fragments, i: usize, j: usize) Representative {
    const own = fragments.farthest(paves, i, .{ .frame = planeOfFragment(paves, fragments, i) });
    const other = fragments.farthest(paves, i, .{ .frame = planeOfFragment(paves, fragments, j) });
    if (!canonical.tieToRounding(paves.tol, own, other)) return .{ .represents = own < other };
    const x = tieFace(paves, fragments, i);
    const y = tieFace(paves, fragments, j);
    const way: ?Vec3 = if (vec.dot(x.outward, y.outward) > 0) x.outward else null;
    const at = regionCentroid(paves, fragments, i);
    const first = x.aheadAlong(y, way, at, paves.tol) orelse return .{ .represents = x.beforeAlong(y, way, at, paves.tol), .tied = @abs(own - other) };
    return .{ .represents = first };
}

/// A coincident fragment's choice (`represents`): whether it is its pair's kept copy, and
/// the tie the operands' order alone breaks (`Classified.tied`).
const Representative = struct { represents: bool, tied: ?f64 = null };

/// Fragment `i`'s face as the tie rule sees it.
fn tieFace(paves: *const Paves, fragments: *const Fragments, i: usize) planar_faces.TieFace {
    const fragment = fragments.items.items[i];
    return .of(paves.operands[fragment.operand], fragment.operand, fragment.face);
}

/// The centroid of fragment `region`'s merged vertices.
fn regionCentroid(paves: *const Paves, fragments: *const Fragments, region: usize) Vec3 {
    var sum = vec.ZERO3;
    var n: f64 = 0;
    for (fragments.loopsOf(region)) |loop| for (fragments.loopVertices(loop)) |v| {
        sum = vec.add(sum, paves.point(v));
        n += 1;
    };
    return if (n > 0) vec.scale(sum, 1 / n) else sum;
}

/// The plane of fragment `i`'s face.
fn planeOfFragment(paves: *const Paves, fragments: *const Fragments, i: usize) geometry.Frame {
    const fragment = fragments.items.items[i];
    return planar_faces.frameOf(paves.operands[fragment.operand], types.FaceIndex.of(fragment.face)).?;
}

/// Each fragment's twin (`NONE` for none): the one fragment of the other operand over the
/// same pieces between merged vertices, when the pieces are one fragment's of each operand.
/// The two are the same region within the tolerance whatever
/// planes the two faces lie in (OCCT's same-domain faces, by their edges): a strip of a
/// face in the band where another face rising at 26.6° stays within the tolerance of it
/// was imprinted alike on both, and no sample of it was clear of the other (the 10K fuzz
/// session, 2026-11-14). Of two whose solids lie past each other there, `partTwins` takes the
/// cut away first.
pub fn twins(allocator: std.mem.Allocator, fragments: *const Fragments) Error![]u32 {
    const n = fragments.items.items.len;
    // Every fragment's pieces, sorted (`ranges[i]` into `pieces`)
    var pieces: std.ArrayList([2]u32) = .empty;
    defer pieces.deinit(allocator);
    const ranges = try allocator.alloc([2]u32, n);
    defer allocator.free(ranges);
    for (ranges, 0..) |*range, i| {
        const start: u32 = @intCast(pieces.items.len);
        try piecesOf(allocator, fragments, i, &pieces);
        range.* = .{ start, @intCast(pieces.items.len) };
    }
    const twin_of = try allocator.alloc(u32, n);
    errdefer allocator.free(twin_of);
    @memset(twin_of, NONE);
    const order = try allocator.alloc(u32, n);
    defer allocator.free(order);
    for (order, 0..) |*x, i| x.* = @intCast(i);
    const ByPieces = struct {
        pieces: []const [2]u32,
        ranges: []const [2]u32,
        fn of(ctx: @This(), i: u32) []const [2]u32 {
            return ctx.pieces[ctx.ranges[i][0]..ctx.ranges[i][1]];
        }
        fn lessThan(ctx: @This(), x: u32, y: u32) bool {
            return switch (comparePieces(ctx.of(x), ctx.of(y))) {
                .lt => true,
                .gt => false,
                .eq => x < y,
            };
        }
    };
    const ctx: ByPieces = .{ .pieces = pieces.items, .ranges = ranges };
    std.mem.sort(u32, order, ctx, ByPieces.lessThan);
    var start: usize = 0;
    while (start < n) {
        var end = start + 1;
        while (end < n and comparePieces(ctx.of(order[start]), ctx.of(order[end])) == .eq) end += 1;
        defer start = end;
        if (end - start != 2) continue;
        const x = order[start];
        const y = order[start + 1];
        if (fragments.items.items[x].operand == fragments.items.items[y].operand) continue;
        twin_of[x] = y;
        twin_of[y] = x;
    }
    return twin_of;
}

/// Takes out of the paves the sections about each pair of `twin_of` whose two regions are not one
/// but lie past each other, and says whether it took any: the faces are then imprinted again.
///
/// Two faces within the tolerance of each other over a region are one there only if what lies behind
/// each does too. Along an edge of its operand a fragment's wedge says what does
/// (`about_edge.Wedge`): the edge's other face, leaving it the same way, is behind the fragment at a
/// knife and in front of it at a crack, and so on the same side of the twin's face, or on the other
/// where the two face apart. Where every corner of it off that face (`cornersSide`) lies on the
/// contrary side, the knife lies wholly past the twin: the two faces touch there and do not cross,
/// and what was cut along their band bounds no region of either.
///
/// A hull 3.6e-6 thick at its edge lay against a thin wedge's side from outside. Its farther face,
/// 0.024 rad from the nearer, was within the tolerance of the side over a triangle, both were cut
/// there, and the two, facing alike, were one region to drop in a difference, with the hull's nearer
/// face left outside: no class of the rest held to that (`unclassified`, either way round; find 6 of
/// the conditions' audit, 2027-01-01). Classified apart but left cut, the hull's triangle counted as
/// a band the cut had left on its own (`pipeline.refuseLyingOnOwn`). The same hull's kin with the
/// nearer face in the wedge is one with the side there, and made.
pub fn partTwins(allocator: std.mem.Allocator, paves: *Paves, fans: *const about_edge.Fans, fragments: *const Fragments, twin_of: []const u32) Error!bool {
    var runs: Runs = .{};
    defer runs.deinit(allocator);
    var parted = false;
    for (twin_of, 0..) |twin, i| {
        if (twin == NONE or !try past(allocator, paves, fans, fragments, twin_of, &runs, i)) continue;
        for ([2]usize{ i, twin }) |j| {
            const fragment = fragments.items.items[j];
            const sections = &paves.sections[fragment.operand][fragment.face];
            for (fragments.loopsOf(j)) |loop| {
                const vertices = fragments.loopVertices(loop);
                for (vertices, 0..) |u, k| {
                    const w = vertices[(k + 1) % vertices.len];
                    const found = for (sections.items, 0..) |section, at| {
                        if (section[0] == @min(u, w) and section[1] == @max(u, w)) break at;
                    } else continue;
                    _ = sections.orderedRemove(found);
                    parted = true;
                }
            }
        }
    }
    return parted;
}

/// Whether fragment `i` and its twin lie past each other (`partTwins`), as an edge about `i` shows.
fn past(allocator: std.mem.Allocator, paves: *const Paves, fans: *const about_edge.Fans, fragments: *const Fragments, twin_of: []const u32, runs: *Runs, i: usize) error{OutOfMemory}!bool {
    const x = fragments.items.items[i];
    const y = fragments.items.items[twin_of[i]];
    const other = paves.operands[y.operand];
    const n_y = in_face.outwardNormal(other, .of(y.face), .{ 0, 0 });
    const alike = vec.dot(in_face.outwardNormal(paves.operands[x.operand], .of(x.face), .{ 0, 0 }), n_y) > 0;
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        for (vertices, 0..) |u, k| {
            const w = vertices[(k + 1) % vertices.len];
            for (fans.of(x.operand, u, w)) |wedge| {
                const side: usize = @intFromBool(u < w);
                if (wedge.edge == .none or @backingInt(wedge.faces[side]) != x.face) continue;
                const knife = wedge.width < QUARTER;
                if (!knife and wedge.width <= 3 * QUARTER) continue;
                const behind = try runs.of(allocator, fragments, .{ .operand = x.operand, .face = @backingInt(wedge.faces[1 - side]), .from = w, .to = u }) orelse continue;
                if (twin_of[behind] != NONE) continue;
                const found = cornersSide(paves, fragments, behind, other, .of(y.face), n_y) orelse continue;
                if ((found == .inside) != (knife == alike)) return true;
            }
        }
    }
    return false;
}

/// The fragment of a face that runs from one merged vertex to the next, by the three: gathered at
/// the first asking.
const Runs = struct {
    const Key = struct { operand: u1, face: u32, from: u32, to: u32 };
    fragment_of: std.AutoHashMapUnmanaged(Key, u32) = .empty,

    fn of(self: *Runs, allocator: std.mem.Allocator, fragments: *const Fragments, key: Key) error{OutOfMemory}!?u32 {
        if (self.fragment_of.count() == 0) for (fragments.items.items, 0..) |fragment, i| for (fragments.loopsOf(i)) |loop| {
            const vertices = fragments.loopVertices(loop);
            for (vertices, 0..) |u, k| try self.fragment_of.put(allocator, .{ .operand = fragment.operand, .face = fragment.face, .from = u, .to = vertices[(k + 1) % vertices.len] }, @intCast(i));
        };
        return self.fragment_of.get(key);
    }

    fn deinit(self: *Runs, allocator: std.mem.Allocator) void {
        self.fragment_of.deinit(allocator);
    }
};

/// Two fragments' sorted pieces in lexicographic order.
pub fn comparePieces(a: []const [2]u32, b: []const [2]u32) std.math.Order {
    for (a[0..@min(a.len, b.len)], b[0..@min(a.len, b.len)]) |x, y| {
        if (x[0] != y[0]) return std.math.order(x[0], y[0]);
        if (x[1] != y[1]) return std.math.order(x[1], y[1]);
    }
    return std.math.order(a.len, b.len);
}

/// Fragment `i`'s pieces between merged vertices, each as its two vertices (the lesser
/// first), sorted, appended to `out`: its region by its edges, whichever way it runs.
pub fn piecesOf(allocator: std.mem.Allocator, fragments: *const Fragments, i: usize, out: *std.ArrayList([2]u32)) Error!void {
    const start = out.items.len;
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        for (vertices, 0..) |v, k| {
            const w = vertices[(k + 1) % vertices.len];
            try out.append(allocator, .{ @min(v, w), @max(v, w) });
        }
    }
    std.mem.sort([2]u32, out.items[start..], {}, vec.pairBefore);
}

/// Whether some sample of a fragment lies inside one of `partners` (the old decision by
/// sampling, kept as the check that a fragment with no twin is no region of a partner). A
/// sample on a partner's boundary, or there to rounding, says nothing and the next decides
/// (`planar_faces.placed`): the samples are the fragment's triangulation's, not the
/// solids', and one at the tolerance to rounding refused in place what was made mirrored
/// (ec). Each is placed at its foot in the partner's plane, the point of the partner's
/// surface `placed` reads (as `departs` and the overlap rules' `onShell` place a probe):
/// taken where it lies, in its own face's plane, the planes' distance counted against its
/// reach of the partner's boundary. A plate's side 1.5e-5 beside a box's side, the box's
/// edge on its source's line 1.5e-5 from the chord of its vertices (a hull's corner at one
/// end, D28): a sample of the plate's strip past that edge lay 1.33e-5 from the line in the
/// box's plane, on its boundary, but 2.007e-5 from it where it was, past the tolerance, and
/// inside by the loops' chord, so the strip, rightly outside the box's side in both
/// imprints, was refused (`imprint_unmatched`; the locus_solids session on 86fb10ff, hg).
/// The partner's boundary is read through its edges' merged ends, as the paves read it
/// (`Paves.boundaryOf`; the review of the audit of 2026-12-18, A2): by its own vertices a
/// sample the paves would put on the boundary, which says nothing, read inside and decided.
pub fn sameDomain(paves: *const Paves, body: *const Body, f: types.FaceIndex, other: usize, samples: []const Vec3, partners: []const u32, diag: *Diagnostics) Error!?Classified {
    for (samples) |p| {
        var on_a_boundary = false;
        for (partners) |g| {
            const face_g = types.FaceIndex.of(g);
            const frame = planar_faces.frameOf(paves.operands[other], face_g).?;
            const foot = vec.addScaled(p, frame.z, -vec.dot(vec.sub(p, frame.origin), frame.z));
            switch (try planar_faces.placed(paves.operands[other], paves.boundaryOf(other), face_g, foot, 0, paves.tol, diag)) {
                .outside => continue,
                .boundary, .at_tolerance => {
                    on_a_boundary = true;
                    continue;
                },
                .inside => {},
            }
            const n_f = in_face.outwardNormal(body, f, .{ 0, 0 });
            const n_g = in_face.outwardNormal(paves.operands[other], face_g, .{ 0, 0 });
            return .{ .class = if (vec.dot(n_f, n_g) > 0) .on_same else .on_opposite, .partner = g };
        }
        if (!on_a_boundary) return null;
    }
    return null;
}

/// Points strictly inside fragment `i` (`overlap.interiorPoints`: the centroids of its
/// triangles and of their thirds), the furthest from its edges first, into `out`; none
/// when it has no area. Its loops are triangulated without their spurs: a section segment
/// ending inside the face (the other operand touching it along a line from one side) is
/// an edge the loop runs there and back, which bounds no area and which the triangulator,
/// rightly, takes for a ring touching itself; the point keeps clear of it all the same, since the
/// other operand touches the face there (a centroid on the slit's tip was found on the
/// other's boundary, 2026-11-12).
pub fn sample(allocator: std.mem.Allocator, paves: *const Paves, fragments: *const Fragments, i: usize, out: *std.ArrayList(Vec3)) Error!void {
    const fragment = fragments.items.items[i];
    const frame = planar_faces.frameOf(paves.operands[fragment.operand], types.FaceIndex.of(fragment.face)).?;
    var points: std.ArrayList(Vec2) = .empty;
    defer points.deinit(allocator);
    var starts: std.ArrayList(u32) = .empty;
    defer starts.deinit(allocator);
    var ring: std.ArrayList(u32) = .empty;
    defer ring.deinit(allocator);
    // Every edge of the fragment, its spurs among them, for the point to keep clear of
    var edges: std.ArrayList([2]Vec2) = .empty;
    defer edges.deinit(allocator);
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        for (vertices, 0..) |v, k| try edges.append(allocator, .{ planar_faces.flat(frame, paves.point(v)), planar_faces.flat(frame, paves.point(vertices[(k + 1) % vertices.len])) });
    }
    // Its spurs and slits (a piece run both ways) bound nothing (`triangulate.splitSlits`)
    var split: std.ArrayList(u32) = .empty;
    defer split.deinit(allocator);
    for (fragments.loopsOf(i)) |loop| {
        const vertices = fragments.loopVertices(loop);
        ring.clearRetainingCapacity();
        split.clearRetainingCapacity();
        try triangulate.splitSlits(allocator, vertices, null, &ring, &split);
        for (split.items, 0..) |from, r| {
            const to = if (r + 1 < split.items.len) split.items[r + 1] else ring.items.len;
            if (to - from < 3) continue;
            try starts.append(allocator, @intCast(points.items.len));
            for (ring.items[from..to]) |k| try points.append(allocator, planar_faces.flat(frame, paves.point(vertices[k])));
        }
    }
    if (starts.items.len == 0) return;
    try starts.append(allocator, @intCast(points.items.len));
    try overlap.interiorPoints(allocator, frame, points.items, starts.items, edges.items, out);
}
