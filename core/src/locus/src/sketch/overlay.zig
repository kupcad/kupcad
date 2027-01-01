//! The overlay engine (docs/architecture.md §7.3, D9): the arrangement of line segments
//! and circular arcs in the plane, labelled by how many times each input winds about each
//! region. Every face split in Locus goes through it: sketch booleans and offsets, a
//! polygon's even-odd fill, and later the imprinting of intersection curves on faces.
//!
//! The steps (BKOS §2.3, with the degeneracies the book leaves out handled first): each
//! input's arcs of one circle are joined into runs from corner to corner, so that where an
//! arc was split makes no vertex (`Overlay.joinArcs`); endpoints and intersection points are welded within the zone as sets, each at the
//! centre of its smallest circle, so coincident vertices across inputs are one vertex
//! whatever their order; edges are split at every vertex on them, collinear overlaps
//! included, until every crossing found is at a vertex both its edges end at (`settle`,
//! refused where one can't be), and sub-edges between one vertex pair on one curve become one edge
//! carrying every input's contribution; the half-edges about each vertex are ordered by
//! their tangent's angle, tangent arcs by curvature; cycles are walked with the face to
//! the left and told outer from hole by their signed area (exact for lines and arcs, so a
//! cycle whose leftmost point is inside an arc needs no special case); holes are nested in
//! the innermost outer cycle containing a point of them; and the windings are propagated
//! from the unbounded face across each edge's contributions, never by point tests, and held
//! to every edge's (`consistent`).
//! Everything is index-addressed in flat arrays.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");
const predicates = @import("../math/predicates.zig");
const canonical = @import("../geometry/canonical.zig");
const meeting_mod = @import("../geometry/meeting.zig");
const union_find = @import("../math/union_find.zig");
const ray_crossing = @import("../math/ray_crossing.zig");
const segmentDistance2 = @import("../geometry/incidence.zig").segmentDistance2;
const LineCircle = meeting_mod.LineCircle;
const CommonChord = meeting_mod.CommonChord;
const curves = @import("../geometry/curves.zig");
const weld_set = @import("../spatial/weld_set.zig");
const weld_circles = @import("weld_circles.zig");
const bvh_mod = @import("../spatial/bvh.zig");
const treap = @import("../spatial/treap.zig");
const scan = @import("../spatial/scan.zig");
const work = @import("../work.zig");
const diagnostics = @import("../diagnostics.zig");
const Tolerance = @import("../tolerance.zig").Tolerance;
const Vec2 = vec.Vec2;
const Vec3 = vec.Vec3;
const Box3 = @import("../geometry/types.zig").Box3;

/// A place of a weld no vertex stands at yet (`Overlay.weldCrossings`), or none near.
const NO_VERTEX: u32 = std.math.maxInt(u32);
/// No arc (`Overlay.Next`).
const NO_ARC: u32 = std.math.maxInt(u32);
/// An edge's end that stands at its vertex (`Overlay.places`).
const AT_VERTEX: u32 = std.math.maxInt(u32);
/// The most inputs an overlay labels (a batch boolean's operands).
pub const MAX_INPUTS: usize = 1 << 16;
/// Edges meeting at one vertex at most.
const MAX_DEGREE: usize = 1 << 16;
/// Passes of cutting at most (`cutAll`): two in practice, the second finding what the
/// first pass's cuts moved. Edges that still move each other after so many have their ends one
/// to two zones apart, each cut at a vertex moving a piece onto the next.
const MAX_CUT_PASSES: usize = 8;
/// The most given edges (or a nesting's segments) asked by a scan rather than an index
/// (`boxPairs`, `vertexPairs`, `NestSearch`): both ask the same pairs in the same order
/// and keep the same hit (the overlay tests compare them), and under this many the scan's
/// few comparisons cost less than building the index; most overlays are a face's few
/// edges (the bench's 64 pegs make 12,854 passes of 5 edges on average, and the indexes
/// built for each made the case 20% slower, 2026-12-07).
const SCAN_MOST: usize = 32;
/// The most crossings of two edges off their curves (`Overlay.linkMeetings`): each of the
/// four links with the other edge's circle twice, and with each of its two links.
const MOST_LINK_MEETINGS: usize = 12;
/// The most curves at a vertex `sortAbout` keeps its table of their pairs' turns for on
/// the stack; more are allocated.
const SORT_ABOUT_ON_STACK: usize = 16;
/// How far past an arc's end an angle may be and still count as on it, in radians.
const SPAN_SLACK: f64 = 1e-9;
/// How far along its curve a half-edge is sampled for the order about its origin, in
/// zones: past any crossing within the zone of the vertex (snapped to it: the order past
/// the vertex is the order past the crossing, and the tangents at the vertex told the
/// order before it, a rotation system of genus one), and far enough that most arcs' bend
/// outweighs the arithmetic of their sample (a radius of 1000 bends 5e-10 in 1e-3; where
/// it does not, the bends are compared, `orderAbout`); two curves not yet apart by the
/// zone there are compared farther along, and never farther than the nearer of the two
/// goes (`Leaving.at`).
const ORDER_REACH: f64 = 100;

/// `NotFinite`: an edge given with a coordinate or a radius that is no finite number
/// (`addEdge`).
/// `OutOfRange`: a coordinate too far from the origin for the welder's grid.
/// `AtTolerance`: two curves the zone apart to within rounding (D27), touching or not.
/// `NotTransitive`: edges between the same two vertices, each within the zone of the next
/// and some not of each other: no one edge holds them all (`mergeLenses`).
/// `NotOnePoint`: points within the zone of each other, ends, crossings or circles' centres
/// and radii, that are not all within the zone of one (`weld_set`).
/// `NotPlanar`: edges crossing within the zone of their ends at no vertex both can take
/// (`settle`), or cutting each other there without end (`cutAll`).
/// `NotConsistent`: a map whose windings two of its edges tell apart (`consistent`).
pub const Error = error{ OutOfMemory, TooMany, NotFinite, OutOfRange, AtTolerance, NotTransitive, NotOnePoint, NotPlanar, NotConsistent };

/// What a caller's refusal of an overlay error names: the edges past the overlay's bound
/// (`TooMany`), and two curves at the zone to rounding (`AtTolerance`).
pub const Subject = struct { edges: []const u8, at_tolerance: []const u8 };

/// An overlay error as the caller's refusal, its finding naming `subject`: the one map of
/// every overlay's caller (sketch booleans and offsets, faces, sections).
pub fn refusal(diag: *diagnostics.Diagnostics, err: Error, subject: Subject) diagnostics.Error {
    const code = codeOf(err);
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooMany => diag.fail(error.LimitExceeded, .{ .code = code, .label = subject.edges }),
        error.NotFinite => diag.fail(error.InvalidInput, .{ .code = code, .entity = .{ .kind = .argument }, .label = "an edge's coordinate or radius" }),
        error.OutOfRange => diag.fail(error.InvalidInput, .{ .code = code, .label = "a coordinate" }),
        error.AtTolerance => diag.fail(error.Degenerate, .{ .code = code, .label = subject.at_tolerance }),
        error.NotTransitive => diag.fail(error.Degenerate, .{ .code = code, .label = "edges between the same two vertices, each within the zone of the next and not of each other: no one edge holds them all (move them apart by the zone)," }),
        error.NotPlanar => diag.fail(error.Degenerate, .{ .code = code, .label = "edges crossing within the zone of their ends, at no vertex that both can take (move them apart by the zone)," }),
        error.NotOnePoint => diag.fail(error.Degenerate, .{ .code = code, .label = "points within the zone of each other, not all within the zone of one: no one vertex holds them all (move them apart by the zone)," }),
        error.NotConsistent => diag.fail(error.Degenerate, .{ .code = code, .label = "edges that no plane's map holds in one order, within the zone of each other (move them apart by the zone) or on a circle under two zones in radius (make it larger)," }),
    };
}

/// The code an overlay error is refused with (`refusal`), the welder's own its
/// (`weld_set.codeOf`): what a set of the overlay's decisions ranks its refusals by
/// (`Refused`, `Code.outranks`).
pub fn codeOf(err: Error) diagnostics.Code {
    return switch (err) {
        error.TooMany => .limit_exceeded,
        error.NotFinite => .not_finite,
        error.NotTransitive, error.NotPlanar, error.NotConsistent => .below_feature_size,
        error.OutOfMemory, error.OutOfRange, error.AtTolerance, error.NotOnePoint => |e| weld_set.codeOf(e),
    };
}

/// The refusals of a set of the overlay's decisions no order ranks, the first by
/// `Code.outranks` reported (`diagnostics.Outranking`, architecture §4.1).
const Refused = diagnostics.Outranking(Error, codeOf);

/// A circular arc's circle: the arc runs from the edge's `a` to its `b` about `c`,
/// counter-clockwise when `ccw`.
pub const Arc = struct {
    c: Vec2,
    r: f64,
    ccw: bool,
};

/// An edge of an input: its region is to the left (outer loops run counter-clockwise,
/// holes clockwise).
pub const InputEdge = struct {
    a: Vec2,
    b: Vec2,
    arc: ?Arc = null,
    /// What `a` and `b` were computed at (`types.Vertex.computed_at`), 0 for a point given: said
    /// by whoever computed them, never read from the arc, whose ends may be given.
    computed_at: [2]f64 = .{ 0, 0 },

    /// The unit tangent at the start, the way the edge runs (`.{ 1, 0 }` where it has no
    /// direction: an edge of no length, an arc's end at its centre).
    pub fn startTangent(self: InputEdge) Vec2 {
        if (self.arc) |arc| return arcTangent(self.a, arc);
        return vec.normalized2(vec.sub2(self.b, self.a)) orelse .{ 1, 0 };
    }

    /// The unit tangent at the end, the way the edge runs.
    pub fn endTangent(self: InputEdge) Vec2 {
        if (self.arc) |arc| return arcTangent(self.b, arc);
        return vec.normalized2(vec.sub2(self.b, self.a)) orelse .{ 1, 0 };
    }

    /// How far `p` lies from the edge, an arc measured where it runs: from its circle within its
    /// turn, which is told exactly (`onArcStrictly`), else from its nearer end. The one reading of
    /// it in a sketch, either way the edge runs.
    pub fn distance(self: InputEdge, p: Vec2) f64 {
        const arc = self.arc orelse return segmentDistance2(self.a, self.b, p);
        if (onArcStrictly(self.a, self.b, arc, p)) return offCircle(arc, p);
        return @min(vec.distance2(p, self.a), vec.distance2(p, self.b));
    }

    /// Whether the edge comes nearer to `p` than `within` (`distance`), its circle asked first: no
    /// point of an arc is nearer than its whole circle, and the exact turn costs many times that.
    pub fn isNearer(self: InputEdge, p: Vec2, within: f64) bool {
        if (self.arc) |arc| if (offCircle(arc, p) >= within) return false;
        return self.distance(p) < within;
    }

    /// Whether the ray from `p` to +x crosses the edge an odd number of times: over the edges of
    /// closed loops, whether `p` is inside them (`math/ray_crossing.zig`, exact, an arc's chord no
    /// part of it).
    pub fn crossedFrom(self: InputEdge, p: Vec2) bool {
        const arc = self.arc orelse return ray_crossing.line(self.a, self.b, p);
        return ray_crossing.arc(self.a, self.b, arc.c, arc.r, arc.ccw, p);
    }

    /// The edge run the other way.
    pub fn reversed(self: InputEdge) InputEdge {
        var out: InputEdge = .{ .a = self.b, .b = self.a, .arc = self.arc, .computed_at = .{ self.computed_at[1], self.computed_at[0] } };
        if (out.arc) |*arc| arc.ccw = !arc.ccw;
        return out;
    }
};

/// How far the segment from `p` to `q` lies from the line, or the arc `along`, drawn between `ends`.
pub fn apartFrom(ends: [2]Vec2, along: ?Arc, p: Vec2, q: Vec2) f64 {
    const a = ends[0];
    const b = ends[1];
    var least = @min(segmentDistance2(p, q, a), segmentDistance2(p, q, b));
    const arc = along orelse {
        if (segmentsCross(.{ p, q }, .{ a, b })) return 0;
        return @min(least, @min(segmentDistance2(a, b, p), segmentDistance2(a, b, q)));
    };
    const crossings = circleCrossings(.{ p, q }, arc);
    for (crossings.points()) |x| if (onArcStrictly(a, b, arc, x)) return 0;
    // Nearest a circle it does not cross at an end, or at the foot of the centre
    const d = vec.sub2(q, p);
    const len2 = vec.dot2(d, d);
    const foot = if (len2 > 0) vec.addScaled2(p, d, std.math.clamp(vec.dot2(vec.sub2(arc.c, p), d) / len2, 0, 1)) else p;
    for ([3]Vec2{ p, q, foot }) |x| if (onArcStrictly(a, b, arc, x)) {
        least = @min(least, offCircle(arc, x));
    };
    return least;
}

/// Whether segments `p` and `q` cross, inside both, by the exact turns.
fn segmentsCross(p: [2]Vec2, q: [2]Vec2) bool {
    return (predicates.orient2d(p[0], p[1], q[0]) > 0) != (predicates.orient2d(p[0], p[1], q[1]) > 0) and
        (predicates.orient2d(q[0], q[1], p[0]) > 0) != (predicates.orient2d(q[0], q[1], p[1]) > 0);
}

/// Where segments `p` and `q` that cross do.
fn crossingOf(p: [2]Vec2, q: [2]Vec2) Vec2 {
    const from = predicates.orient2d(q[0], q[1], p[0]);
    const to = predicates.orient2d(q[0], q[1], p[1]);
    return vec.lerp2(p[0], p[1], from / (from - to));
}

/// Where segment `s` crosses `arc`'s circle (`LineCircle`), inside the segment by the exact
/// predicates.
fn circleCrossings(s: [2]Vec2, arc: Arc) Found {
    var found: Found = .{};
    for ([_]predicates.Root{ .first, .second }, LineCircle.of(s[0], s[1], arc.c, arc.r).crossings()) |which, p| {
        const place = predicates.lineCircleCrossing(s[0], s[1], arc.c, arc.r, which) orelse continue;
        if (place == .inside) found.add(p);
    }
    return found;
}

/// Whether two arcs are of one circle, bit for bit (as the overlay welds them), whichever
/// way round each runs.
fn oneCircle(x: Arc, y: Arc) bool {
    return std.mem.eql(u64, &circleBits(x), &circleBits(y));
}

/// The bits an arc's circle is told from another by (`oneCircle`), and sorted by.
fn circleBits(arc: Arc) [3]u64 {
    return .{ @bitCast(arc.c[0]), @bitCast(arc.c[1]), @bitCast(arc.r) };
}

/// The unit tangent of `arc` at `p`, the way it runs.
fn arcTangent(p: Vec2, arc: Arc) Vec2 {
    const radial = vec.normalized2(vec.sub2(p, arc.c)) orelse return .{ 1, 0 };
    return if (arc.ccw) vec.perp2(radial) else vec.scale2(vec.perp2(radial), -1);
}

/// Two features of different inputs nearer than the minimum feature size
/// (`nearAcrossInputs`): their distance, and the limit.
pub const Near = struct { distance: f64, limit: f64 };

/// An edge of the arrangement: between two vertices, straight or an arc, with what the
/// inputs contributed to it (`contributions[first_contribution..][0..contributions]`).
pub const Edge = struct {
    a: u32,
    b: u32,
    arc: ?Arc,
    first_contribution: u32 = 0,
    contributions: u32 = 0,
    /// Where along its circle an arc starts and ends (`Overlay.places`).
    at_a: u32 = AT_VERTEX,
    at_b: u32 = AT_VERTEX,
};

/// One input's edge lying on an arrangement edge, running with it (`along`) or against.
pub const Contribution = struct {
    edge: u32,
    input: u32,
    along: bool,

    fn lessThan(_: void, x: Contribution, y: Contribution) bool {
        return x.edge < y.edge;
    }
};

/// A cycle of half-edges: an outer boundary (counter-clockwise, positive area) or a hole
/// (clockwise). `face` is the face it bounds: its own for an outer, the containing one for a
/// hole; `UNBOUNDED` for a hole of the plane.
pub const Cycle = struct {
    first_half: u32,
    count: u32,
    area: f64,
    face: u32 = UNBOUNDED,
};

/// A bounded region: its outer cycle and its holes (`face_holes[first_hole..][0..hole_count]`).
pub const Face = struct {
    outer: u32,
    first_hole: u32 = 0,
    hole_count: u32 = 0,
};

pub const UNBOUNDED: u32 = std.math.maxInt(u32);

/// A segment end with no place in the overlay's order (`Segment.slot_a`).
pub const NO_SLOT: u32 = std.math.maxInt(u32);

/// The arrangement. Add every input's edges, then `run`; read the faces and their
/// windings; `boundary` selects a region's cycles.
pub const Overlay = struct {
    allocator: std.mem.Allocator,
    tol: Tolerance,
    inputs: u32 = 0,
    /// The size of the coordinates the inputs were computed from, when they were flattened
    /// into this plane from a model's (a face's frame, `planar_faces.flatInto`); 0 for a
    /// sketch's own coordinates. D27's band is the rounding of the quantities a measure is
    /// taken from, and a flattened point carries its model coordinates' rounding, which its
    /// coordinates in the frame, small near the frame's origin, understate: two faces in one
    /// plane, overlaid in the frame of whichever came first, measured a corner the zone
    /// from the other's edge to 2.84e-14 at a band of 2.84e-14 in one face's frame (at the
    /// tolerance) and of 1.42e-14 in the other's (apart), so the overlap rules refused a
    /// union one way round and passed it the other (find fj). Every band of the overlay is
    /// at the larger of its points' own size and this (`sizeAt`).
    ///
    /// No less than what any corner given was computed at (`InputEdge.computed_at`, `addEdge`): a
    /// corner cut on a circle 1e5 off is off by 3e-11 whether or not the circle is still there. A
    /// strip under a hull whose chord had taken the arc's place, the zone wide, was made in half
    /// the turns of the drawing and refused in the others (find lp's readers).
    source_size: f64 = 0,
    /// The inputs' edges as they were added, welded when the overlay runs (`weldInputs`).
    added: std.ArrayList(Added) = .empty,
    /// The welded vertices, as 3D points for the welder (z = 0): the inputs' corners first
    /// (`corner_points` of them), then those whole circles are cut at (`Anchors`), then the
    /// crossings each pass welds.
    points: std.ArrayList(Vec3) = .empty,
    corner_points: usize = 0,
    /// What each vertex was computed at (`types.Vertex.computed_at`): a corner what its inputs'
    /// ends were, the largest of those welded; a crossing what the two edges it was made of are
    /// computed at (`computedOn`). A corner a crossing is welded onto keeps its own, as its point.
    computed: std.ArrayList(f64) = .empty,
    /// Each vertex's part in the map's decisions (`Joint`).
    joints: std.ArrayList(Joint) = .empty,
    /// The smooth vertices by index, kept as their joints change, and how many are gone:
    /// an overlay with none (no input has an arc) pays nothing for them, and a pass with
    /// some visits them alone, not every vertex (`smoothVertices`, `allPlain`).
    smooth: std.ArrayList(u32) = .empty,
    gone: usize = 0,
    /// The inputs whose corners are settled (`settleCorners`), and by each of their corners'
    /// vertices, with its input, the edges of the input that end there.
    settled: std.ArrayList(u32) = .empty,
    settled_corners: std.AutoHashMapUnmanaged([2]u32, Ending) = .empty,
    /// The welding's memory (`weld_set`), and the points and their welds it is handed.
    welder: weld_set.Welder,
    scratch_points: std.ArrayList(Vec3) = .empty,
    scratch_of: std.ArrayList(u32) = .empty,
    /// The smooth vertices' work kept between passes: the places a pass's crossings may
    /// take and their vertices (`weldCrossings`), the places taken (`yieldSmooth`), and
    /// flags.
    scratch_places: std.ArrayList(Vec3) = .empty,
    scratch_fixed: std.ArrayList(u32) = .empty,
    scratch_vertex: std.ArrayList(u32) = .empty,
    scratch_used: std.ArrayList(u32) = .empty,
    scratch_flags: std.ArrayList(bool) = .empty,
    /// The welded circles each smooth vertex ends arcs of, this pass (`cutAt`).
    smooth_circles: std.AutoHashMapUnmanaged(CircleAt, void) = .empty,
    /// Where arcs start or end along their circles away from their vertices' feet, points of
    /// the circles (`Given.at_a`, `Edge.at_a`; `AT_VERTEX` for an end at its vertex's foot,
    /// nearly every one): the crossings the arcs were cut at past an end (`settle`). Such a
    /// point is within the zone of its vertex.
    places: std.ArrayList(Vec2) = .empty,
    /// The inputs' edges, their endpoints and circles welded.
    given: std.ArrayList(Given) = .empty,
    /// The arrangement's edges, half-edges `2e` (a → b) and `2e + 1` (b → a).
    edges: std.ArrayList(Edge) = .empty,
    contributions: std.ArrayList(Contribution) = .empty,
    /// The half-edges leaving each vertex in counter-clockwise order of their tangent:
    /// `out[out_start[v]..out_start[v + 1]]`.
    out: std.ArrayList(u32) = .empty,
    out_start: std.ArrayList(u32) = .empty,
    /// Each half-edge's place in its origin's list, its next in its cycle, its cycle.
    slot: std.ArrayList(u32) = .empty,
    next: std.ArrayList(u32) = .empty,
    cycle_of: std.ArrayList(u32) = .empty,
    cycles: std.ArrayList(Cycle) = .empty,
    cycle_halves: std.ArrayList(u32) = .empty,
    faces: std.ArrayList(Face) = .empty,
    face_holes: std.ArrayList(u32) = .empty,
    /// The windings per face per input: `windings[face * inputs + input]`.
    windings: std.ArrayList(i32) = .empty,

    const Given = struct { a: u32, b: u32, arc: ?Arc, input: u32, at_a: u32 = AT_VERTEX, at_b: u32 = AT_VERTEX };
    /// What a vertex is to the map's decisions. A smooth one lies on a welded circle where
    /// nothing else does, its arcs going on through it either way: the two a whole circle is
    /// cut at (`Anchors`; no input's seam is a vertex, `joinArcs`). It carries no geometry, and
    /// where it lies is the overlay's choice, not the shape's (to +x of the centre in every
    /// frame, so a turn moves the shape past it). It decides nothing: it gives way to another
    /// input's end near it, cuts no edge of another curve near it, and takes
    /// the place of a crossing or touch near it (`Anchors.at`, `cutAt`, `sameMeeting`,
    /// `onArcBetween`, `weldCrossings`); it cuts every arc of its own circle through it,
    /// so all of the circle's arcs end at it, and once the cuts have settled the edges
    /// either side of it are one where they can be (`mergeSmooth`). Decided as a vertex,
    /// it was where a box's top touched two welded discs' circle in a frame that put the
    /// seam there, on the circle, and midway between the line and the circle where the
    /// touch was the overlay's own, 0.275 zones apart (W3's union turned a quarter,
    /// 2026-12-09). A gone one is a smooth vertex that took another's place or was merged
    /// away: no edge ends at it.
    const Joint = enum(u8) { plain, smooth, gone };
    /// What an input is welded from (`strokes`): a line as given, or a run of its arcs along
    /// one welded circle, from `a` to `b`, the ends of its first and its last. `turn` is how far
    /// a run goes round, the way `arc` runs: its arcs' own turns and the gaps between them,
    /// added up once from what was given and never read back from its ends, which the weld
    /// moves. `closed` is a run with no corner: so many whole circles.
    const Stroke = struct { a: Vec2, b: Vec2, arc: ?Arc = null, turn: f64 = 0, closed: bool = false, input: u32, computed_at: [2]f64 = .{ 0, 0 } };
    /// An end of an input's edge (`joinArcs`) at `p`: `slot` is `2k` for edge `k`'s start and
    /// `2k + 1` for its end; `kind` 0 for a line's, else its welded circle's and the way round.
    const EdgeEnd = struct {
        input: u32,
        p: Vec2,
        kind: u32,
        slot: u32,
        /// Which of its input's places it is given at, the same for ends a rounding apart.
        place: u32 = 0,

        fn arriving(self: EdgeEnd) bool {
            return self.slot % 2 == 1;
        }

        fn samePlace(self: EdgeEnd, other: EdgeEnd) bool {
            return self.input == other.input and self.place == other.place;
        }

        /// By place, then kind, the arriving ends of each first.
        fn lessThan(_: void, p: EdgeEnd, q: EdgeEnd) bool {
            inline for (.{ "input", "place", "kind" }) |f| {
                if (@field(p, f) != @field(q, f)) return @field(p, f) < @field(q, f);
            }
            if (p.arriving() != q.arriving()) return p.arriving();
            return p.slot < q.slot;
        }
    };
    /// What each arc goes on as (`joinArcs`): the arc after it in its run, `NO_ARC` for none, and
    /// the turn from its end to that one's start, negative where they lap. `follows` says
    /// whether an arc goes on as it.
    const Next = struct { arc: u32 = NO_ARC, gap: f64 = 0, follows: bool = false };
    /// An end round its circle (`joinInOrder`), its angle the way the arcs run.
    const RoundEnd = struct {
        angle: f64,
        slot: u32,

        fn lessThan(_: void, x: RoundEnd, y: RoundEnd) bool {
            return x.angle < y.angle;
        }
    };
    /// A stretch of a circle and how many more ends arrive than leave before it (`joinInOrder`).
    const Level = struct {
        over: i32,
        length: f64,

        fn lessThan(_: void, x: Level, y: Level) bool {
            return x.over < y.over;
        }
    };
    /// A smooth vertex and a welded circle it ends arcs of, either way round, bit for bit
    /// (`cutAt`).
    const CircleAt = struct {
        v: u32,
        c0: u64,
        c1: u64,
        r: u64,

        fn of(v: u32, arc: Arc) CircleAt {
            return .{ .v = v, .c0 = @bitCast(arc.c[0]), .c1 = @bitCast(arc.c[1]), .r = @bitCast(arc.r) };
        }
    };
    /// A smooth vertex within the zone of a place taken, `away` from it (`yieldSmooth`).
    const Yield = struct {
        v: u32,
        place: u32,
        away: f64,
        arcs: []const ArcAt,

        fn lessThan(_: void, p: Yield, q: Yield) bool {
            return p.away < q.away;
        }
    };
    /// An arc of the given edges a smooth vertex ends (`yieldSmooth`).
    const ArcAt = struct {
        v: u32,
        given: u32,

        fn lessThan(_: void, x: ArcAt, y: ArcAt) bool {
            return x.v < y.v;
        }
    };
    const Added = struct { edge: InputEdge, input: u32 };
    /// A crossing of given edges `i` and `j` at `p`, welded with the pass's others
    /// (`weldCrossings`), and the vertex it took, `v`. `on_link` says which of the two it is
    /// on the link of, for a crossing past an arc's end (`linkOf`); `touch`, whether the two
    /// only touch there (`Found`).
    const Meeting = struct { i: u32, j: u32, p: Vec2, v: u32 = NO_VERTEX, on_link: [2]bool = .{ false, false }, touch: bool = false };
    /// A given arc cut at a vertex by a crossing's place along it, not the vertex's foot
    /// (`settle`).
    const Split = struct { vertex: u32, at: u32 };

    const Cut = struct {
        given: u32,
        /// How far along the given edge (`paramOn`).
        t: f64,
        vertex: u32,

        /// By edge, then along it: a line's by their fractions of it, an arc's as its pieces are
        /// read, exactly (`beforeOnArc`).
        fn lessThan(o: *const Overlay, x: Cut, y: Cut) bool {
            if (x.given != y.given) return x.given < y.given;
            if (x.t != y.t) return x.t < y.t;
            const arc = o.given.items[x.given].arc orelse return false;
            return beforeOnArc(arc, o.point(x.vertex), o.point(y.vertex));
        }
    };

    pub const Box = struct { min: Vec2, max: Vec2 };
    const EdgeKey = struct { a: u32, b: u32, arc: u64 };
    /// A given edge's geometry, whichever way it is given: its ends from the lesser, and
    /// its arc's circle and sense that way round (`kind` 0 for a line).
    const GivenKey = struct { a: u32, b: u32, cx: u64, cy: u64, r: u64, kind: u8 };

    pub fn init(allocator: std.mem.Allocator, tol: Tolerance) Overlay {
        return .{ .allocator = allocator, .tol = tol, .welder = weld_set.Welder.init(tol.zone) };
    }

    /// The size a band of D27's is taken at, for points of size `local` in this plane: the
    /// larger of it and the size of the coordinates they were flattened from
    /// (`source_size`).
    pub fn sizeAt(self: *const Overlay, local: f64) f64 {
        return @max(local, self.source_size);
    }

    pub fn deinit(self: *Overlay) void {
        const a = self.allocator;
        self.added.deinit(a);
        self.points.deinit(a);
        self.computed.deinit(a);
        self.joints.deinit(a);
        self.smooth.deinit(a);
        self.settled.deinit(a);
        self.settled_corners.deinit(a);
        self.welder.deinit(a);
        self.scratch_points.deinit(a);
        self.scratch_of.deinit(a);
        self.scratch_places.deinit(a);
        self.scratch_fixed.deinit(a);
        self.scratch_vertex.deinit(a);
        self.scratch_used.deinit(a);
        self.scratch_flags.deinit(a);
        self.smooth_circles.deinit(a);
        self.places.deinit(a);
        self.given.deinit(a);
        self.edges.deinit(a);
        self.contributions.deinit(a);
        self.out.deinit(a);
        self.out_start.deinit(a);
        self.slot.deinit(a);
        self.next.deinit(a);
        self.cycle_of.deinit(a);
        self.cycles.deinit(a);
        self.cycle_halves.deinit(a);
        self.faces.deinit(a);
        self.face_holes.deinit(a);
        self.windings.deinit(a);
        self.* = undefined;
    }

    /// Opens an input; its edges follow. Returns its index.
    pub fn addInput(self: *Overlay) Error!u32 {
        if (self.inputs >= MAX_INPUTS) return error.TooMany;
        self.inputs += 1;
        return self.inputs - 1;
    }

    /// The edges of one input that end at a vertex.
    const Ending = struct { lines: u32 = 0, arcs: u32 = 0 };

    /// The last input opened is a sheet made at this tolerance or a coarser one: which of its
    /// vertices say something was decided then, and is not asked again (`isSettled`).
    pub fn settleCorners(self: *Overlay) Error!void {
        try self.settled.append(self.allocator, self.inputs - 1);
    }

    /// Whether vertex `v` is a corner of a settled input between two lines of its own, `e` and `f`
    /// being of both: it stays, however near the line through its neighbours. Merged again with
    /// neighbours that were farther off before their own merge, a sheet changed each time it was
    /// used (find uc: 698 of 16,000 ordinary outlines). Not where an arc of the input ends, or more
    /// of its edges than two: its merge never asked whether these two are one line. Kept there, a
    /// rounding's start stayed in a side its arc was drawn onto, and the place a wedge touched a
    /// side stayed when the wedge was cut away.
    pub fn isSettled(self: *const Overlay, v: u32, e: u32, f: u32) bool {
        if (self.settled.items.len == 0) return false;
        for (self.contributionsOf(e)) |c| {
            const ending = self.settled_corners.get(.{ v, c.input }) orelse continue;
            if (ending.lines != 2 or ending.arcs != 0) continue;
            for (self.contributionsOf(f)) |d| if (d.input == c.input) return true;
        }
        return false;
    }

    fn contributionsOf(self: *const Overlay, e: u32) []const Contribution {
        const edge = self.edges.items[e];
        return self.contributions.items[edge.first_contribution..][0..edge.contributions];
    }

    /// An edge of the last input opened, welded when the overlay runs (`weldInputs`). A
    /// line whose ends weld to one vertex is nothing, and arcs so are nothing or whole
    /// circles by how far they turn (`Stroke`); an arc given with its two ends at one bits is
    /// nothing (an arc that is a full circle is given as two). Refused with a number in it that
    /// is not finite (`NotFinite`), asked here for every caller: no turn, weld or order after
    /// it has an answer for one, an arc's end at infinity was a point of a sheet that was made,
    /// and one at no number stopped the run in `arcSweep`.
    pub fn addEdge(self: *Overlay, edge: InputEdge) Error!void {
        const arc = edge.arc orelse Arc{ .c = .{ 0, 0 }, .r = 0, .ccw = true };
        for ([_]f64{ edge.a[0], edge.a[1], edge.b[0], edge.b[1], arc.c[0], arc.c[1], arc.r } ++ edge.computed_at) |x| if (!std.math.isFinite(x)) return error.NotFinite;
        self.source_size = @max(self.source_size, edge.computed_at[0], edge.computed_at[1]);
        try self.added.append(self.allocator, .{ .edge = edge, .input = self.inputs - 1 });
    }

    /// The inputs' edges as given edges: their circles welded (`weldCircles`), each input's
    /// arcs of one circle joined into runs (`strokes`), and the corners, the ends of the lines
    /// and of the runs, welded as a set. Points within the zone of each other are one vertex at the centre
    /// of their smallest circle, refused when they are not all within the zone of it (`weld_set`, the
    /// audit of 2026-12-07, W2; Leo 2026-12-07): kept at the first input's point, a
    /// square's corner and a tab's 0.67 zones from it welded onto whichever sheet came
    /// first, the tab's edge 4.6 zones long from there turned by 7°, and the union grown
    /// 1.5 with bevels was 12.28672 one way round and 12.29982 the other. A point the zone
    /// from another to rounding is refused (D27, `AtTolerance`), as the paves' welder
    /// refuses one at its radius: two boxes' sides in one plane, corners the zone less
    /// 5.6e-14 apart (a band of 5.7e-14 at the model's size), welded onto the first face's
    /// corner either way round, and the other face's edge, moved by that, was at the zone
    /// of a third point to rounding one way round only: a union made A ∪ B and refused
    /// B ∪ A (find fq, 2026-11-29). Welded when all are in, the bands are at the inputs'
    /// final `source_size`.
    ///
    /// A run goes from its one corner's vertex to the other's as far as it was given, and the
    /// arc between the two vertices is held to that (`addRun`).
    fn weldInputs(self: *Overlay) Error!void {
        const allocator = self.allocator;
        self.points.clearRetainingCapacity();
        self.joints.clearRetainingCapacity();
        self.smooth.clearRetainingCapacity();
        self.gone = 0;
        self.settled_corners.clearRetainingCapacity();
        self.places.clearRetainingCapacity();
        const circles = try self.weldCircles();
        defer allocator.free(circles);
        var its = try self.strokes(circles);
        defer its.deinit(allocator);
        // Each corner, the exact copies of one (an outline's corner ends two edges) counted
        // once; a point with no other within the zone keeps its bits (a caller reads its
        // vertices back by them, `imprint`)
        self.scratch_points.clearRetainingCapacity();
        try self.scratch_points.ensureTotalCapacity(allocator, 2 * its.items.len);
        for (its.items) |s| {
            if (s.closed) continue;
            for ([2]Vec2{ s.a, s.b }) |p| self.scratch_points.appendAssumeCapacity(.{ p[0], p[1], 0 });
        }
        try self.scratch_of.resize(allocator, self.scratch_points.items.len);
        const of = self.scratch_of.items;
        try weldError(self.welder.weld(allocator, self.scratch_points.items, 0, self.source_size, of, &self.points));
        try self.joints.appendNTimes(allocator, .plain, self.points.items.len);
        self.corner_points = self.points.items.len;
        self.computed.clearRetainingCapacity();
        try self.computed.appendNTimes(allocator, 0, self.points.items.len);
        var given: usize = 0;
        for (its.items) |s| {
            if (s.closed) continue;
            for (s.computed_at) |at| {
                self.computed.items[of[given]] = @max(self.computed.items[of[given]], at);
                given += 1;
            }
        }
        try self.refuseUntold(its.items, of);
        var anchors: Anchors = .{ .overlay = self };
        defer anchors.deinit();
        var corner: usize = 0;
        for (its.items) |s| {
            var ends: ?[2]u32 = null;
            if (!s.closed) {
                ends = .{ of[corner], of[corner + 1] };
                corner += 2;
                if (ends.?[0] == ends.?[1]) ends = null;
            }
            if (ends) |v| if (std.mem.findScalar(u32, self.settled.items, s.input) != null) {
                for (v) |x| {
                    const ending = try self.settled_corners.getOrPutValue(allocator, .{ x, s.input }, .{});
                    if (s.arc == null) ending.value_ptr.lines += 1 else ending.value_ptr.arcs += 1;
                }
            };
            if (s.arc != null) {
                try self.addRun(s, ends, &anchors);
            } else if (ends) |v| try self.given.append(allocator, .{ .a = v[0], .b = v[1], .arc = null, .input = s.input });
        }
        try self.refuseOpened();
    }

    /// Refuses a sheet whose runs of arcs say two maps: where another run of an input goes on
    /// over a run's end, along the same circle the same way, and the two with their ends
    /// exchanged are another map (`NotOnePoint`; `AtTolerance` where only a rounding tells).
    /// Which of the two ends there is not told: a seam near a corner joins either, both covering
    /// the circle alike (`joinInOrder`), so the map must not hang on it. Two things tell the
    /// ways apart:
    ///
    /// - how often they cover the circle (`coversAlike`), wherever the vertices lie. A run whose
    ///   corners are one vertex is as many whole circles as are nearest its turn: four sectors
    ///   of a circle 0.61 zones in radius, every corner one vertex, were a disc wound twice, and
    ///   three times with their ends exchanged, by the even-odd rule nothing and a disc;
    /// - what they are read as (`readAlike`), where the end's vertex is farther than the zone
    ///   from the circle. With it on the circle the run that goes on is cut there, and the
    ///   pieces are the same. Off it the one ends at the vertex and the other goes past, and an
    ///   arc within the zone of its chord may be one long arc round the other way. Two sectors
    ///   of a circle 1.61 zones in radius, over each other for 57 degrees, were nothing, and
    ///   with their arcs split 4.58 zones² (the seams' matrix's sheets as drawn on wasm,
    ///   2026-12-27).
    ///
    /// Every pair is asked and the refusals gathered (`Refused`), so the code is not the
    /// order's. The runs over an end are looked up (`RunsOver`): with every run of the sheet
    /// asked, 40,000 half discs whose ends lay off their circles took 19 seconds. `of` is the
    /// vertex of each corner, two of every run not closed.
    fn refuseUntold(self: *const Overlay, its: []const Stroke, of: []const u32) Error!void {
        var over = try RunsOver.init(self.allocator, its, of);
        defer over.deinit();
        const Ask = struct {
            overlay: *const Overlay,
            runs: []const Run,
            x: Run,
            end: End,
            refused: Refused = .{},

            fn visit(ask: *@This(), item: u32) bool {
                work.add(.overlay_smooth, 1);
                const y = ask.runs[item];
                if (!goesOver(y.stroke, ask.x.at(ask.end))) return true;
                ask.overlay.toldApart(ask.x, y, ask.end) catch |e| ask.refused.caught(e) catch unreachable;
                return true;
            }
        };
        var ask: Ask = .{ .overlay = self, .runs = over.runs, .x = undefined, .end = undefined };
        for (over.runs) |x| for ([2]End{ .start, .finish }) |end| {
            ask.x = x;
            ask.end = end;
            over.tree.query(x.boxOfRunsOver(end, self.tol.zone), &ask, Ask.visit);
        };
        try ask.refused.settle();
    }

    const End = enum(u1) { start, finish };
    /// A run with two corners, their vertices, and the number of its circle, one way round, in
    /// its input (`RunsOver`).
    const Run = struct {
        stroke: Stroke,
        ends: [2]u32,
        group: u32 = 0,

        fn at(self: Run, end: End) Vec2 {
            return if (end == .start) self.stroke.a else self.stroke.b;
        }

        /// Where a run over the `end` of this one passes: about its circle's point at that
        /// end's angle, and anywhere on the circle for an end at its centre.
        fn boxOfRunsOver(self: Run, end: End, zone: f64) Box3 {
            const arc = self.stroke.arc.?;
            const out = vec.normalized2(vec.sub2(self.at(end), arc.c));
            const p = if (out) |d| vec.addScaled2(arc.c, d, arc.r) else arc.c;
            const reach = zone + if (out == null) arc.r else 0;
            return self.inGroup(.{ .min = .{ p[0] - reach, p[1] - reach }, .max = .{ p[0] + reach, p[1] + reach } });
        }

        /// A box of the plane at the height of the run's number, clear of every other circle's.
        fn inGroup(self: Run, box: Box) Box3 {
            const height: f64 = @floatFromInt(self.group);
            return .{ .min = .{ box.min[0], box.min[1], height }, .max = .{ box.max[0], box.max[1], height } };
        }

        /// By input, circle and way round.
        fn lessThan(_: void, x: Run, y: Run) bool {
            if (x.stroke.input != y.stroke.input) return x.stroke.input < y.stroke.input;
            const p = x.stroke.arc.?;
            const q = y.stroke.arc.?;
            return switch (std.mem.order(u64, &circleBits(p), &circleBits(q))) {
                .lt => true,
                .gt => false,
                .eq => !p.ccw and q.ccw,
            };
        }
    };

    /// The runs one may go over another's end of (`refuseUntold`), two or more of an input along
    /// one circle the same way, in a tree by their circle and by where on it they run.
    const RunsOver = struct {
        allocator: std.mem.Allocator,
        runs: []Run,
        tree: bvh_mod.Bvh,

        fn init(allocator: std.mem.Allocator, its: []const Stroke, of: []const u32) Error!RunsOver {
            var runs: std.ArrayList(Run) = .empty;
            errdefer runs.deinit(allocator);
            var corner: usize = 0;
            for (its) |s| {
                if (s.closed) continue;
                if (s.arc != null) try runs.append(allocator, .{ .stroke = s, .ends = of[corner..][0..2].* });
                corner += 2;
            }
            std.mem.sort(Run, runs.items, {}, Run.lessThan);
            var kept: usize = 0;
            var groups: u32 = 0;
            var from: usize = 0;
            while (from < runs.items.len) {
                var to = from + 1;
                while (to < runs.items.len and !Run.lessThan({}, runs.items[from], runs.items[to])) to += 1;
                defer from = to;
                if (to - from < 2) continue;
                for (from..to) |k| {
                    runs.items[kept] = runs.items[k];
                    runs.items[kept].group = groups;
                    kept += 1;
                }
                groups += 1;
            }
            runs.shrinkRetainingCapacity(kept);
            const boxes = try allocator.alloc(Box3, kept);
            defer allocator.free(boxes);
            for (runs.items, boxes) |r, *box| {
                const ends = [2]Vec2{ r.stroke.a, r.stroke.b };
                box.* = r.inGroup(curveBox(ends, ends, r.stroke.arc));
            }
            var tree = try bvh_mod.Bvh.build(allocator, boxes);
            errdefer tree.deinit(allocator);
            return .{ .allocator = allocator, .runs = try runs.toOwnedSlice(allocator), .tree = tree };
        }

        fn deinit(self: *RunsOver) void {
            self.tree.deinit(self.allocator);
            self.allocator.free(self.runs);
        }
    };

    /// Refuses `x` and `y`, two runs along one circle, `y` going over the `end` of `x`, when they
    /// and the two that end at each other's vertices are two maps (`refuseUntold`). One of the
    /// four that no map holds (`readRun`) refuses them all.
    fn toldApart(self: *const Overlay, x: Run, y: Run, end: End) error{ NotOnePoint, AtTolerance }!void {
        const arc = x.stroke.arc.?;
        // What the one run gives the other: from the end of `x` on to the end of `y`, or from
        // the start of `y` to that of `x`
        const given = if (end == .finish) arcSweep(x.stroke.b, y.stroke.b, arc) else arcSweep(y.stroke.a, x.stroke.a, arc);
        const longer = x.stroke.turn + given;
        const shorter = y.stroke.turn - given;
        const own = [2]RunRead{ try self.readRun(arc, x.ends, x.stroke.turn), try self.readRun(arc, y.ends, y.stroke.turn) };
        const exchanged = [2]RunRead{
            try self.readRun(arc, .{ x.ends[0], y.ends[1] }, if (end == .finish) longer else shorter),
            try self.readRun(arc, .{ y.ends[0], x.ends[1] }, if (end == .finish) shorter else longer),
        };
        if (!coversAlike(own, exchanged)) return error.NotOnePoint;
        const p = self.point(x.ends[@backingInt(end)]);
        const off = canonical.verdict(&.{canonical.Comparison.distance(offCircle(arc, p), self.tol.zone, self.sizeAt(@max(magnitude2(p), circleReach(arc))))});
        if (off == .same) return;
        // Two runs from one vertex, or to one, are the same two exchanged
        if (x.ends[0] == y.ends[0] or x.ends[1] == y.ends[1]) return;
        switch (self.readAlike(own, exchanged)) {
            .same => {},
            .apart => return if (off == .apart) error.NotOnePoint else error.AtTolerance,
            .at_tolerance => return error.AtTolerance,
        }
    }

    /// A run as the map holds it (`readRun`): what lies between its two vertices (`ends`, null
    /// for one vertex or none), `arc` the way it runs, and the whole circles past that. `covers`
    /// is how far the piece between goes round, the way of the circle it was read along; `round`
    /// the same of its whole circles.
    const RunRead = struct {
        ends: ?[2]u32,
        arc: Arc,
        between: enum { nothing, line, arc },
        circles: i32,
        covers: f64,
        round: f64,
    };

    /// The run along `given` that turns `signed` round it, between the vertices `ends` (null for
    /// a closed run), as the map is to hold it: the one reading `addRun` puts in the map and
    /// `refuseUntold` compares.
    ///
    /// The vertices must stand round the circle in the order the ends were given in: past the
    /// arc between them there are as many whole circles as the turn holds. Where the weld took
    /// two corners past each other, a piece a third of a zone long would run nearly the whole
    /// circle, and it is refused. Two vertices on one ray from the centre, either side of the
    /// circle, have no turn between them: they are joined straight.
    fn readRun(self: *const Overlay, given: Arc, ends: ?[2]u32, signed: f64) error{NotOnePoint}!RunRead {
        // Given back past its start, it runs the other way
        const way: f64 = if (signed >= 0) 1 else -1;
        const turn = @abs(signed);
        var read: RunRead = .{
            .ends = ends,
            .arc = .{ .c = given.c, .r = given.r, .ccw = given.ccw == (signed >= 0) },
            .between = .nothing,
            .circles = wholeTurns(turn),
            .covers = 0,
            .round = 0,
        };
        if (ends) |v| if (v[0] == v[1]) {
            read.ends = null;
        };
        if (read.ends) |v| {
            const p = [2]Vec2{ self.point(v[0]), self.point(v[1]) };
            read.between = if (oneRay(p[0], p[1], given.c)) .line else .arc;
            if (read.between == .arc) {
                const sweep = arcSweep(p[0], p[1], read.arc);
                read.covers = way * sweep;
                read.circles = wholeTurns(turn - sweep);
                if (read.circles != @as(i32, @intFromFloat(@floor(turn / std.math.tau)))) return error.NotOnePoint;
            }
        }
        read.round = way * std.math.tau * @as(f64, @floatFromInt(read.circles));
        return read;
    }

    /// Whether two runs, and the two they are exchanged for, go round their circle as often. Both
    /// have the same four ends, so they differ by whole turns.
    fn coversAlike(own: [2]RunRead, exchanged: [2]RunRead) bool {
        var more: f64 = 0;
        for (own) |read| more += read.round + read.covers;
        for (exchanged) |read| more -= read.round + read.covers;
        return @abs(more) < std.math.pi;
    }

    /// Whether two runs that cover their circle as often as the two they are exchanged for
    /// (`coversAlike`) are one map with them, neither cut at the other's vertex: when all four run
    /// on the circle. One read as its chord (`chordOf`), or joined straight, is a line, and the two
    /// ways have no line in common: theirs join other vertices, unless the two runs start or end
    /// at one, which is asked before; and two there and back between two vertices are nothing,
    /// where the other way is the whole circle they cover. At the tolerance where one is the zone
    /// from its chord to rounding.
    fn readAlike(self: *const Overlay, own: [2]RunRead, exchanged: [2]RunRead) canonical.Verdict {
        var alike: canonical.Verdict = .same;
        for (own ++ exchanged) |read| switch (read.between) {
            .nothing => {},
            .line => return .apart,
            .arc => {
                const p = [2]Vec2{ self.point(read.ends.?[0]), self.point(read.ends.?[1]) };
                switch (chordOf(p[0], p[1], read.arc, self.tol.zone, pieceSize(p[0], p[1], read.arc, self.source_size))) {
                    .same => return .apart,
                    .apart => {},
                    .at_tolerance => |c| alike = .{ .at_tolerance = c },
                }
            },
        };
        return alike;
    }

    /// Whether `stroke`, a run of arcs with two ends, goes over `p`, an end of a run of its
    /// circle the same way round, past any whole circles it goes round.
    fn goesOver(stroke: Stroke, p: Vec2) bool {
        return stroke.turn > 0 and !sameBits(stroke.a, stroke.b) and onArcStrictly(stroke.a, stroke.b, stroke.arc.?, p);
    }

    /// How many vertices the cutting made: the crossings and touches at no corner given. One
    /// that took the place of a vertex a circle is cut at is that vertex, plain since
    /// (`yieldSmooth`), and is counted with them: where a circle is cut is the overlay's own.
    pub fn pointsMade(self: *const Overlay) usize {
        var made: usize = 0;
        for (self.joints.items[self.corner_points..]) |joint| made += @intFromBool(joint == .plain);
        return made;
    }

    /// A run of arcs (`Stroke`) between the vertices its corners were welded into (`ends`, null
    /// for a closed run and for one vertex) as given edges, as `readRun` reads it: the arc from
    /// the one to the other and as many whole circles as its turn is past that, or as its turn is
    /// where it has no two ends (less than a half turn, a point: nothing). An arc of 359.9999°
    /// closed by one of 2e-6 rad was nothing for its ends welding, the circle gone (the review of
    /// 2026-12-15).
    fn addRun(self: *Overlay, s: Stroke, ends: ?[2]u32, anchors: *Anchors) Error!void {
        const read = try self.readRun(s.arc.?, ends, s.turn);
        if (read.ends) |v| try self.given.append(self.allocator, .{ .a = v[0], .b = v[1], .arc = if (read.between == .arc) read.arc else null, .input = s.input });
        try anchors.circle(read.arc, read.circles, s.input);
    }

    /// The vertices whole circles are cut at: two on each welded circle, every input's, its
    /// greatest and its least by x, which the merge keeps (`mergeSmooth`).
    const Anchors = struct {
        overlay: *Overlay,
        /// The plain vertices by x, once a circle is asked for, and each circle's two.
        plain: std.ArrayList(u32) = .empty,
        of: std.AutoHashMapUnmanaged([3]u64, [2]u32) = .empty,

        fn deinit(self: *Anchors) void {
            self.plain.deinit(self.overlay.allocator);
            self.of.deinit(self.overlay.allocator);
        }

        /// `count` whole circles of `input` along `arc`; none where its diameter is within the
        /// zone, a point (at it to rounding refused, D27).
        fn circle(self: *Anchors, arc: Arc, count: i32, input: u32) Error!void {
            if (count <= 0) return;
            const o = self.overlay;
            switch (canonical.verdict(&.{canonical.Comparison.distance(2 * arc.r, o.tol.zone, o.sizeAt(circleReach(arc)))})) {
                .same => return,
                .apart => {},
                .at_tolerance => return error.AtTolerance,
            }
            const entry = try self.of.getOrPut(o.allocator, circleBits(arc));
            if (!entry.found_existing) entry.value_ptr.* = try self.pair(arc);
            const v = entry.value_ptr.*;
            for (0..@as(usize, @intCast(count))) |_| {
                try o.given.append(o.allocator, .{ .a = v[0], .b = v[1], .arc = arc, .input = input });
                try o.given.append(o.allocator, .{ .a = v[1], .b = v[0], .arc = arc, .input = input });
            }
        }

        fn pair(self: *Anchors, arc: Arc) Error![2]u32 {
            const o = self.overlay;
            if (self.of.count() == 1) {
                // Every vertex is a corner's until the first circle is cut
                try self.plain.ensureTotalCapacity(o.allocator, o.points.items.len);
                for (0..o.points.items.len) |v| self.plain.appendAssumeCapacity(@intCast(v));
                std.mem.sort(u32, self.plain.items, o.points.items, byPointX);
            }
            const east: Vec2 = .{ arc.c[0] + arc.r, arc.c[1] };
            const first = try self.at(arc, east, NO_VERTEX);
            // Across from the east itself is the west: `oppositeOn` is that but for a last bit, one radius in
            // nine, and a seam may not move by it where a corner lies the zone from it
            const across: Vec2 = if (o.joints.items[first] == .smooth) .{ arc.c[0] - arc.r, arc.c[1] } else oppositeOn(arc, o.point(first));
            return .{ first, try self.at(arc, across, first) };
        }

        /// A vertex of the circle at `q`: the plain vertex it gives way to, unless that is
        /// `other`, the circle's first (a circle two zones across), else a smooth one.
        fn at(self: *Anchors, arc: Arc, q: Vec2, other: u32) Error!u32 {
            const o = self.overlay;
            const v = try o.nearestOnCircle(o.points.items, self.plain.items, .{ q[0], q[1], 0 }, arc);
            if (v != NO_VERTEX and v != other) return v;
            const made: u32 = @intCast(o.points.items.len);
            try o.points.append(o.allocator, .{ q[0], q[1], 0 });
            // Smooth, it decides nothing: a corner's place it gives way to is computed anew
            try o.computed.append(o.allocator, 0);
            try o.joints.append(o.allocator, .smooth);
            try o.smooth.append(o.allocator, made);
            return made;
        }
    };

    /// The inputs' edges as strokes (`Stroke`), input by input as they were given: each line,
    /// and each run of arcs where its first is. A run whose ends are within the zone of each
    /// other, turning less than half round, is a point and has no corner, whatever else its input
    /// ends there welded without it (an arc half a zone long given there and back beside a
    /// corner moved the corner, welded at the middle of them all). One that goes round has the
    /// corner it ends at: the vertex another circle of the input touches it at.
    fn strokes(self: *const Overlay, circles: []const ?Arc) Error!std.ArrayList(Stroke) {
        const allocator = self.allocator;
        const added = self.added.items;
        var out: std.ArrayList(Stroke) = .empty;
        errdefer out.deinit(allocator);
        try out.ensureTotalCapacity(allocator, added.len);
        const next = try self.joinArcs(circles) orelse {
            for (added) |x| out.appendAssumeCapacity(.{ .a = x.edge.a, .b = x.edge.b, .input = x.input, .computed_at = x.edge.computed_at });
            return out;
        };
        defer allocator.free(next);
        const taken = try allocator.alloc(bool, added.len);
        defer allocator.free(taken);
        for (taken, added) |*t, x| t.* = self.isPoint(x.edge);
        var start: usize = 0;
        while (start < added.len) {
            var end = start + 1;
            while (end < added.len and added[end].input == added[start].input) end += 1;
            defer start = end;
            // The runs from a corner, then those left, which go back to where they start
            for ([2]bool{ false, true }) |closed| for (start..end) |k| {
                if (taken[k] or (!closed and next[k].follows)) continue;
                const e = added[k].edge;
                if (e.arc == null) {
                    taken[k] = true;
                    out.appendAssumeCapacity(.{ .a = e.a, .b = e.b, .input = added[k].input, .computed_at = e.computed_at });
                    continue;
                }
                var turn: f64 = 0;
                var last = k;
                while (true) {
                    taken[last] = true;
                    const x = added[last].edge;
                    turn += arcSweep(x.a, x.b, x.arc.?) + next[last].gap;
                    if (next[last].arc == NO_ARC or next[last].arc == k) break;
                    last = next[last].arc;
                }
                const b = added[last].edge.b;
                const computed_at = [2]f64{ e.computed_at[0], added[last].edge.computed_at[1] };
                turn = turnOn(e.a, b, circles[k].?, turn);
                out.appendAssumeCapacity(.{ .a = e.a, .b = b, .arc = circles[k], .turn = turn, .closed = closed or (wholeTurns(turn) == 0 and self.endsMeet(e.a, b)), .input = added[k].input, .computed_at = computed_at });
            };
        }
        return out;
    }

    /// Which arc of its input each arc goes on as, along one welded circle (`circles`) the same
    /// way round; null when no edge is an arc. Where one arc ends and the next starts is no
    /// vertex: a seam decides nothing, so none is made, and how the arcs of a circle were cut
    /// changes nothing. As vertices, the seams were welded, and how far an arc turns read back
    /// from where its ends then stood: a piece a third of a zone long whose ends came to stand
    /// in the other order ran the whole circle, a disc wound twice, and every rule of which
    /// seams are one vertex and which gives way to which left such a case (the study of
    /// 2026-12-26). As cadrs' `ArcRun`, which adds up its arcs' sweeps
    /// (research/audit-2026-12-26-arcs-of-one-circle.md).
    ///
    /// At one place (`placesOf`) with as many of the input's ends arriving as leaving, the
    /// input goes on: along its circle, where they are all of one, as many arcs that arrive as
    /// leave going on as each other, whichever as which (the circle is covered the same); and
    /// where they are of two curves it has a corner there, or touches itself, a vertex of its
    /// own either way (find jw: two of its circles touching at a vertex of theirs, which far
    /// out the touch alone read as two crossings; and `overlap.check` asks that a sheet's
    /// edges meet at its vertices). So an input given closed to rounding is never told by how
    /// near its ends are. At a place that doesn't balance the arcs that can go on do, and the
    /// ends left, an arc's more than a rounding off the next one's start, are taken by
    /// nearness (`joinNear`).
    fn joinArcs(self: *const Overlay, circles: []const ?Arc) Error!?[]Next {
        const allocator = self.allocator;
        const added = self.added.items;
        for (added) |x| {
            if (x.edge.arc != null) break;
        } else return null;
        work.add(.overlay_smooth, 2 * added.len);
        const next = try allocator.alloc(Next, added.len);
        errdefer allocator.free(next);
        @memset(next, .{});
        var kinds = std.AutoHashMapUnmanaged([3]u64, u32).empty;
        defer kinds.deinit(allocator);
        var ends: std.ArrayList(EdgeEnd) = .empty;
        defer ends.deinit(allocator);
        try ends.ensureTotalCapacity(allocator, 2 * added.len);
        for (added, circles, 0..) |x, circle, k| {
            var kind: u32 = 0;
            if (circle) |arc| {
                if (self.isPoint(x.edge)) continue;
                const entry = try kinds.getOrPut(allocator, circleBits(arc));
                if (!entry.found_existing) entry.value_ptr.* = kinds.count();
                kind = 2 * entry.value_ptr.* + @intFromBool(arc.ccw);
            }
            ends.appendAssumeCapacity(.{ .input = x.input, .p = x.edge.a, .kind = kind, .slot = @intCast(2 * k) });
            ends.appendAssumeCapacity(.{ .input = x.input, .p = x.edge.b, .kind = kind, .slot = @intCast(2 * k + 1) });
        }
        try self.placesOf(ends.items);
        std.mem.sort(EdgeEnd, ends.items, {}, EdgeEnd.lessThan);
        // The ends left at places that don't balance, the first `loose` of the list
        var loose: usize = 0;
        var place: usize = 0;
        while (place < ends.items.len) {
            const first = ends.items[place];
            var past = place;
            var over: i32 = 0;
            var one = true;
            while (past < ends.items.len and ends.items[past].samePlace(first)) : (past += 1) {
                const e = ends.items[past];
                over += if (e.arriving()) 1 else -1;
                one = one and e.kind / 2 == first.kind / 2;
            }
            defer place = past;
            // Two of the input's curves there: its corner, or it touches itself
            if (over == 0 and !one) continue;
            var at = place;
            while (at < past) {
                const kind = ends.items[at].kind;
                var middle = at;
                while (middle < past and ends.items[middle].kind == kind and ends.items[middle].arriving()) middle += 1;
                var end = middle;
                while (end < past and ends.items[end].kind == kind) end += 1;
                defer at = end;
                const both = @min(middle - at, end - middle);
                // At one place, a rounding apart at the most: no gap to add
                if (kind != 0) for (ends.items[at..][0..both], ends.items[middle..][0..both]) |x, y| goOn(next, x.slot, y.slot, 0);
                if (over == 0) continue;
                // Written behind where it is read
                for ([2][2]usize{ .{ at + both, middle }, .{ middle + both, end } }) |left| {
                    for (left[0]..left[1]) |i| {
                        ends.items[loose] = ends.items[i];
                        loose += 1;
                    }
                }
            }
        }
        var start: usize = 0;
        while (start < loose) {
            var end = start + 1;
            while (end < loose and ends.items[end].input == ends.items[start].input) end += 1;
            defer start = end;
            try self.joinNear(ends.items[start..end], circles, next);
        }
        return next;
    }

    /// Whether an edge given is an arc no longer than the rounding at its circle's size, a point
    /// computed two ways, or one whose two ends are the same bits (`addEdge`): it covers
    /// nothing, and is no curve of the input's where it stands (two such arcs at a seam of a
    /// circle made the seam a corner, the overlay fuzzer's find of 2026-11-13).
    fn isPoint(self: *const Overlay, edge: InputEdge) bool {
        const arc = edge.arc orelse return false;
        if (sameBits(edge.a, edge.b)) return true;
        const size = self.sizeAt(curveSize(edge.a, edge.b, arc));
        return arc.r * @abs(arcSweep(edge.a, edge.b, arc)) <= canonical.roundingAt(size);
    }

    /// The arc ending at slot `x` goes on as the one starting at slot `y`, `gap` on.
    fn goOn(next: []Next, x: u32, y: u32, gap: f64) void {
        next[x / 2].arc = y / 2;
        next[x / 2].gap = gap;
        next[y / 2].follows = true;
    }

    /// How far a run from `a` to `b` turns, read about the centre of the circle its arcs were
    /// welded to (`circle`): the one of the turns between its two ends there nearest to what its
    /// arcs, each about its own centre, and the gaps between them add up to (`given`). That sum
    /// alone, of two arcs of circles two zones across and a third of one apart, came to half a
    /// radian more than from the one's start round to the other's end, a turn past it or none
    /// (the wedge stars of 2026-12-26). Each arc read about the welded centre instead, a ring's
    /// hole 0.93 zones in radius with a seam 0.74 zones off it, past that centre, turned no turn
    /// at all, the hole gone (`resplit_test`): the whole turns are counted once, for the run.
    fn turnOn(a: Vec2, b: Vec2, circle: Arc, given: f64) f64 {
        const there = arcSweep(a, b, circle);
        return there + std.math.tau * @round((given - there) / std.math.tau);
    }

    /// `joinArcs` of an input's ends that meet none at their own place: grouped through any two
    /// within the zone, the arcs of one circle and way round go on as each other where as many
    /// of them arrive in a group as leave (`joinInOrder`), and are corners where not, the
    /// weld's to make one vertex of or refuse.
    fn joinNear(self: *const Overlay, ends: []const EdgeEnd, circles: []const ?Arc, next: []Next) Error!void {
        const allocator = self.allocator;
        const group = try allocator.alloc(u32, ends.len);
        defer allocator.free(group);
        try self.groupsOf(ends, self.tol.zone, group);
        const order_by = try allocator.alloc(u32, ends.len);
        defer allocator.free(order_by);
        for (order_by, 0..) |*o, i| o.* = @intCast(i);
        const ByGroup = struct {
            ends: []const EdgeEnd,
            group: []const u32,
            fn lessThan(c: @This(), x: u32, y: u32) bool {
                if (c.group[x] != c.group[y]) return c.group[x] < c.group[y];
                return c.ends[x].kind < c.ends[y].kind;
            }
        };
        std.mem.sort(u32, order_by, ByGroup{ .ends = ends, .group = group }, ByGroup.lessThan);
        var round: std.ArrayList(RoundEnd) = .empty;
        defer round.deinit(allocator);
        var levels: std.ArrayList(Level) = .empty;
        defer levels.deinit(allocator);
        var start: usize = 0;
        while (start < ends.len) {
            // One kind's of one group
            const first = order_by[start];
            var its: i32 = 0;
            var end = start;
            while (end < ends.len and group[order_by[end]] == group[first] and ends[order_by[end]].kind == ends[first].kind) : (end += 1) {
                its += if (ends[order_by[end]].arriving()) 1 else -1;
            }
            defer start = end;
            if (ends[first].kind == 0 or its != 0) continue;
            round.clearRetainingCapacity();
            const arc = circles[ends[first].slot / 2].?;
            for (order_by[start..end]) |i| {
                const p = ends[i].p;
                const angle = trig.atan2(p[1] - arc.c[1], p[0] - arc.c[0]);
                try round.append(allocator, .{ .angle = if (arc.ccw) angle else -angle, .slot = ends[i].slot });
            }
            try joinInOrder(allocator, round.items, &levels, next);
        }
    }

    /// Each end's place: its input's ends a rounding apart at the input's size, one point
    /// computed two ways, are given at one. Its size is its circles' too (`curveSize`):
    /// an arc's point is computed about its centre, and by the origin, on a circle 1000 in
    /// radius, one 5.7e-14 from its line's end was another place, the outline refused as opened.
    /// By their bits, a corner whose arc ended a rounding
    /// off its line's start was no corner of its own, and beside a chain of seams each within
    /// the zone of the next it was welded with them all, or refused (2374 of 18000 sheets split
    /// so, the study's oracle; none by the rounding).
    fn placesOf(self: *const Overlay, ends: []EdgeEnd) Error!void {
        const group = try self.allocator.alloc(u32, ends.len);
        defer self.allocator.free(group);
        var start: usize = 0;
        while (start < ends.len) {
            var end = start;
            var size: f64 = 0;
            while (end < ends.len and ends[end].input == ends[start].input) : (end += 1) {
                const edge = self.added.items[ends[end].slot / 2].edge;
                size = @max(size, curveSize(edge.a, edge.b, edge.arc));
            }
            defer start = end;
            try self.groupsOf(ends[start..end], canonical.roundingAt(self.sizeAt(size)), group[start..end]);
            for (ends[start..end], group[start..end]) |*e, g| e.place = g;
        }
    }

    /// The groups of `ends` through any two within `radius`, each end's into `group`.
    fn groupsOf(self: *const Overlay, ends: []const EdgeEnd, radius: f64, group: []u32) Error!void {
        const points = try self.allocator.alloc(Vec3, ends.len);
        defer self.allocator.free(points);
        for (points, ends) |*q, e| {
            q.* = .{ e.p[0], e.p[1], 0 };
        }
        try weld_set.groupWithin(self.allocator, points, radius, group);
    }

    /// Whether as many of `ends` arrive as leave in each of their groups through any two within
    /// the zone: whether the weld closes them.
    fn closes(self: *const Overlay, ends: []const EdgeEnd) Error!bool {
        const allocator = self.allocator;
        const group = try allocator.alloc(u32, ends.len);
        defer allocator.free(group);
        try self.groupsOf(ends, self.tol.zone, group);
        const over = try allocator.alloc(i32, ends.len);
        defer allocator.free(over);
        @memset(over, 0);
        for (group, ends) |g, e| over[g] += if (e.arriving()) 1 else -1;
        return std.mem.allEqual(i32, over, 0);
    }

    /// Joins ends round one circle, as many arriving as leaving, each arriving one to a leaving
    /// one in their order round it, so that the turns between them come to the least: `ends`
    /// by their angles, cut anywhere, the i-th arriving goes on as the (i − c)-th leaving, a
    /// turn on or back past the cut. Between two ends the circle is covered once more or less
    /// for each arriving end than leaving one before it, past a `c` the same all round: the
    /// `c` that leaves most of the circle as it was given. The nearest pair first is no such
    /// rule: a piece shorter than its seams are apart has its own two ends nearest, and its
    /// neighbours are left open (171 of 2711 discs with two points a seam 0.3 zones apart, the
    /// study's model).
    fn joinInOrder(allocator: std.mem.Allocator, ends: []RoundEnd, levels: *std.ArrayList(Level), next: []Next) Error!void {
        std.mem.sort(RoundEnd, ends, {}, RoundEnd.lessThan);
        levels.clearRetainingCapacity();
        var over: i32 = 0;
        for (ends, 0..) |e, i| {
            over += if (e.slot % 2 == 1) 1 else -1;
            const on = if (i + 1 < ends.len) ends[i + 1].angle else ends[0].angle + std.math.tau;
            try levels.append(allocator, .{ .over = over, .length = on - e.angle });
        }
        std.mem.sort(Level, levels.items, {}, Level.lessThan);
        var c: i32 = 0;
        var length: f64 = 0;
        for (levels.items) |level| {
            c = level.over;
            length += level.length;
            if (length >= std.math.pi) break;
        }
        // The arriving ends to the front, the leaving ones after, each in their order
        const n = ends.len / 2;
        std.mem.sort(RoundEnd, ends, {}, struct {
            fn lessThan(_: void, x: RoundEnd, y: RoundEnd) bool {
                if (x.slot % 2 != y.slot % 2) return x.slot % 2 == 1;
                return RoundEnd.lessThan({}, x, y);
            }
        }.lessThan);
        const count: i32 = @intCast(n);
        for (ends[0..n], 0..) |x, i| {
            const j = @as(i32, @intCast(i)) - c;
            const y = ends[n + @as(usize, @intCast(@mod(j, count)))];
            const turns: f64 = @floatFromInt(@divFloor(j, count));
            goOn(next, x.slot, y.slot, y.angle + turns * std.math.tau - x.angle);
        }
    }

    /// Whether two given ends are one point to the weld: within the zone of each other. At
    /// it to rounding they are not, and the plain weld refuses them (D27).
    fn endsMeet(self: *const Overlay, p: Vec2, q: Vec2) bool {
        const size = self.sizeAt(@max(magnitude2(p), magnitude2(q)));
        return canonical.verdict(&.{canonical.Comparison.distance(vec.distance2(p, q), self.tol.zone, size)}) == .same;
    }

    /// Refuses an input given closed that the weld left open (`NotOnePoint`). One whose ends
    /// meet to rounding is not: its ends at one place are one vertex (`placesOf`), and a run
    /// ends where it was given to. One is where a corner's two ends are farther apart than that
    /// beside seams in a chain, each within the zone of the next, and the arcs joined by
    /// nearness (`joinNear`) take one of them. The windings of an open input say nothing
    /// (`consistent`), so it is asked here, where its ends are put, and never answered for. An
    /// input given open is its caller's (a section).
    fn refuseOpened(self: *Overlay) Error!void {
        const allocator = self.allocator;
        const over = try allocator.alloc(i32, self.points.items.len);
        defer allocator.free(over);
        @memset(over, 0);
        // The edges are in the order their inputs were opened
        var start: usize = 0;
        while (start < self.given.items.len) {
            const input = self.given.items[start].input;
            var end = start;
            while (end < self.given.items.len and self.given.items[end].input == input) : (end += 1) {
                over[self.given.items[end].a] += 1;
                over[self.given.items[end].b] -= 1;
            }
            var open = false;
            for (self.given.items[start..end]) |g| {
                open = open or over[g.a] != 0;
            }
            if (open and try self.givenClosed(input)) return error.NotOnePoint;
            for (self.given.items[start..end]) |g| {
                over[g.a] = 0;
                over[g.b] = 0;
            }
            start = end;
        }
    }

    /// Whether as many of `input`'s edges as given arrive at every place as leave it, a
    /// place its ends joined through any two within the zone (`closes`): the weld closes an
    /// outline whose edges end that near each other, so one left open there was opened by it (a
    /// section's, computed face by face, too). By the bits, a corner given twice 1e-15 apart
    /// made its whole input one given open, and an outline the weld had opened a sheet of
    /// 1.3562 for 1.9270 (the review of 2026-12-26).
    fn givenClosed(self: *const Overlay, input: u32) Error!bool {
        const allocator = self.allocator;
        var ends: std.ArrayList(EdgeEnd) = .empty;
        defer ends.deinit(allocator);
        for (self.added.items, 0..) |added, k| {
            if (added.input != input) continue;
            try ends.append(allocator, .{ .input = input, .p = added.edge.a, .kind = 0, .slot = @intCast(2 * k) });
            try ends.append(allocator, .{ .input = input, .p = added.edge.b, .kind = 0, .slot = @intCast(2 * k + 1) });
        }
        return self.closes(ends.items);
    }

    /// Of `points` listed in `by_x` (by x), the one nearest `q` within the zone of it that
    /// lies on `arc`'s circle (`onCircle`), the first of several as near; `NO_VERTEX` when
    /// none is. The one test a smooth vertex gives way by, to a plain vertex (`Anchors.at`)
    /// or a meeting's place (`yieldSmooth`): never left standing beside a plain vertex, which
    /// is on neither of its arcs (`onArcStrictly`) and would cut neither. The point must be one of its circle, as a cut
    /// asks (`paramOn`), not merely within the zone of where the seam stands, which lies off
    /// the circle by as much as half the zone (a copy's radius welded, an end given off
    /// it). Within the zone of the seam alone, a triangle's corner 1.3 zones inside a
    /// circle took a seam given 0.5 zones inside it, and the map changed with where the
    /// seams were (the review of 2026-12-15, its case B). Every candidate within the zone
    /// is asked, so a refusal is the candidates' and no order's.
    fn nearestOnCircle(self: *const Overlay, points: []const Vec3, by_x: []const u32, q: Vec3, arc: Arc) Error!u32 {
        const reach = self.tol.zone;
        var lo: usize = 0;
        var hi: usize = by_x.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (points[by_x[mid]][0] < q[0] - reach) lo = mid + 1 else hi = mid;
        }
        var best: u32 = NO_VERTEX;
        var nearest = reach;
        while (lo < by_x.len and points[by_x[lo]][0] <= q[0] + reach) : (lo += 1) {
            const p = points[by_x[lo]];
            const d = vec.distance(p, q);
            if (d > reach) continue;
            if (!try self.onCircle(arc, .{ p[0], p[1] })) continue;
            if (best == NO_VERTEX or d < nearest) {
                best = by_x[lo];
                nearest = d;
            }
        }
        return best;
    }

    /// Each added edge's circle, welded as a set (`weld_circles`; null for a line). Cocircular arcs
    /// that reach the overlay by different arithmetic (a round join at a vertex three faces share,
    /// each face's own) are one circle here, so their pieces merge into one arrangement edge instead
    /// of lying on each other.
    fn weldCircles(self: *Overlay) Error![]?Arc {
        const allocator = self.allocator;
        const added = self.added.items;
        const circles = try allocator.alloc(?Arc, added.len);
        errdefer allocator.free(circles);
        // The distinct circles, each once by its bits
        var given: std.ArrayList(weld_circles.Round) = .empty;
        defer given.deinit(allocator);
        var seen = std.AutoHashMapUnmanaged([3]u64, u32).empty;
        defer seen.deinit(allocator);
        for (added) |a| {
            const arc = a.edge.arc orelse continue;
            const entry = try seen.getOrPut(allocator, circleBits(arc));
            if (entry.found_existing) continue;
            entry.value_ptr.* = @intCast(given.items.len);
            try given.append(allocator, .{ arc.c[0], arc.c[1], arc.r });
        }
        const welded = try allocator.alloc(weld_circles.Round, given.items.len);
        defer allocator.free(welded);
        try weldError(weld_circles.weld(allocator, given.items, self.tol, welded));
        for (added, circles) |a, *out| {
            out.* = null;
            const arc = a.edge.arc orelse continue;
            const w = welded[seen.get(circleBits(arc)).?];
            out.* = .{ .c = .{ w[0], w[1] }, .r = w[2], .ccw = arc.ccw };
        }
        return circles;
    }

    /// Welds the pass's crossings (`weld_set`), each then a cut on its two edges. A
    /// crossing takes the nearest vertex within the zone of it, the earlier stage (the
    /// inputs' ends, then each pass's welds), either of two as near (`weld_set`); the rest
    /// within the zone of each other are one vertex at their smallest circle's centre, whichever pairs
    /// made them. Two roots of one pair within the zone are one touch at their middle, the
    /// foot the roots lie either side of (D16, as a pair missing by no more than the zone
    /// touches midway): either root alone is off the touch by half their distance,
    /// `√(2·r·δ)` for a rounding δ of the radius, and a line tangent to a circle of rounded
    /// radius √11.25 kept its first root, 4.2e-8 along from the touch; welded before any
    /// other pair's vertex there, it cut a second line, tangent at the touch to another
    /// circle, 3.8e-8 off that line, and the piece through it crossed the circle twice,
    /// 3e-4 either side; mirrored, another pair's vertex was welded there first, and the
    /// map had two vertices fewer (the overlay fuzzer's find ic on b2ca647d). Two pairs'
    /// crossings the same: welded onto the pair the broad phase met first, by the boxes'
    /// least x, which a mirror reverses, the triangle of find ic moved 0.5 zones off the
    /// circle had 16 vertices one way and 18 the other (the audit of 2026-12-07, W5).
    /// The vertex each took is kept with it (`Meeting.v`); nothing is cut here, a smooth
    /// vertex still moving. Whether any did (`yieldSmooth`).
    fn weldCrossings(self: *Overlay, crossings: []Meeting) Error!bool {
        if (crossings.len == 0) return false;
        const allocator = self.allocator;
        if (self.allPlain()) {
            // Every vertex is one a crossing may take, so the places are the vertices, as
            // the general way below would copy them
            const fixed = self.points.items.len;
            try self.scratch_points.resize(allocator, fixed + crossings.len);
            try self.scratch_of.resize(allocator, fixed + crossings.len);
            const all = self.scratch_points.items;
            @memcpy(all[0..fixed], self.points.items);
            for (all[fixed..], crossings) |*q, c| q.* = .{ c.p[0], c.p[1], 0 };
            const of = self.scratch_of.items;
            try weldError(self.welder.weld(allocator, all, fixed, self.source_size, of, &self.points));
            try self.joints.appendNTimes(allocator, .plain, self.points.items.len - fixed);
            try self.computed.appendNTimes(allocator, 0, self.points.items.len - fixed);
            for (crossings, of[fixed..]) |*c, v| {
                c.v = v;
                if (v >= fixed) self.computeCrossing(c.*);
            }
            return false;
        }
        // The vertices a crossing may take: every one but the smooth and the gone
        work.add(.overlay_smooth, self.joints.items.len);
        const fixed_of = &self.scratch_fixed;
        const places = &self.scratch_places;
        fixed_of.clearRetainingCapacity();
        places.clearRetainingCapacity();
        try fixed_of.ensureTotalCapacity(allocator, self.joints.items.len);
        try places.ensureTotalCapacity(allocator, self.joints.items.len);
        for (self.joints.items, 0..) |joint, v| {
            if (joint != .plain) continue;
            fixed_of.appendAssumeCapacity(@intCast(v));
            places.appendAssumeCapacity(self.points.items[v]);
        }
        const fixed = places.items.len;
        self.scratch_points.clearRetainingCapacity();
        try self.scratch_points.ensureTotalCapacity(allocator, fixed + crossings.len);
        self.scratch_points.appendSliceAssumeCapacity(places.items);
        for (crossings) |c| self.scratch_points.appendAssumeCapacity(.{ c.p[0], c.p[1], 0 });
        try self.scratch_of.resize(allocator, fixed + crossings.len);
        const of = self.scratch_of.items;
        try weldError(self.welder.weld(allocator, self.scratch_points.items, fixed, self.source_size, of, places));
        // Each place a crossing took, as a vertex: a fixed one's own, a new one's once made
        try self.scratch_vertex.resize(allocator, places.items.len);
        const vertex_of = self.scratch_vertex.items;
        for (vertex_of, 0..) |*v, k| v.* = if (k < fixed) fixed_of.items[k] else NO_VERTEX;
        const yielded = try self.yieldSmooth(places.items, of[fixed..], vertex_of);
        for (vertex_of[fixed..], places.items[fixed..]) |*v, q| {
            if (v.* != NO_VERTEX) continue;
            v.* = @intCast(self.points.items.len);
            try self.points.append(allocator, q);
            try self.computed.append(allocator, 0);
            try self.joints.append(allocator, .plain);
        }
        for (crossings, of[fixed..]) |*c, k| {
            c.v = vertex_of[k];
            if (k >= fixed) self.computeCrossing(c.*);
        }
        return yielded;
    }

    /// Notes at the vertex crossing `c` made what it was computed at, the largest of the
    /// crossings welded there.
    ///
    /// A touch hangs on the band it was read at (`contact`), the whole overlay's size: two circles of
    /// a few units from a sheet computed 4e5 out cross by 1e-10 and touch there. Said to be computed
    /// at their own reach, the two were two crossings to the next step, 1.5e-4 apart, and the sheet
    /// was refused as crossing itself.
    fn computeCrossing(self: *Overlay, c: Meeting) void {
        const at = &self.computed.items[c.v];
        at.* = @max(at.*, self.computedOn(self.given.items[c.i]), self.computedOn(self.given.items[c.j]));
        if (c.touch) at.* = @max(at.*, self.source_size);
    }

    /// What a point made on the given edge `g` is computed at, as `Body.computedOn` for a body's:
    /// an arc's circle's reach, not its ends', which its circle does not go by and which this pass may
    /// be computing; for a line what its ends were computed at and how far they reach. A body's line
    /// says the last itself, in its record; a sketch's is drawn anew between the ends it is cut to, and
    /// a short piece of a line 1e5 long says nothing of the length.
    fn computedOn(self: *const Overlay, g: Given) f64 {
        if (g.arc) |arc| return circleReach(arc);
        return @max(self.computed.items[g.a], self.computed.items[g.b], vec.length2(self.point(g.a)), vec.length2(self.point(g.b)));
    }

    /// The smooth vertices within the zone of a place the pass's crossings took (`taken`,
    /// into `places`) on their circle give way to the nearest (`Joint`, `nearestOnCircle`:
    /// a place at the zone of the circle to rounding is refused, as its cut on the circle
    /// would be): one takes a new place, moved there, its arcs with it (`vertex_of`,
    /// `NO_VERTEX` for a new place none has taken); one onto a place already a vertex is
    /// gone, its arcs ending at that vertex. Nothing is refused at the zone of the seam to
    /// rounding, nor between two places as near: a smooth vertex left where
    /// it is lies on its circle, cutting only the arcs of its circle, and its arcs are one
    /// again once the cuts have settled (`mergeSmooth`), the map the same as where it gave
    /// way. The given edges are
    /// moved off the gone ones at the end, in one walk: a vertex they move onto is never
    /// one that goes. One stays where giving way would close an arc of a half turn or more on
    /// one vertex: the circle's other vertex took the place, the circle two zones across, and
    /// a circle needs two (its two halves were each a point, the circle gone). Whether any
    /// gave way: a cut is decided only once they all have, where
    /// each vertex then stands (`cutPass`). Recorded before, it kept its parameter as its
    /// vertex moved: two cuts on one arc 0.05 rad apart in its order, and the other way round
    /// where they stood, ran its pieces back over each other (find lt); and a cut recorded at
    /// a vertex that then went had to be moved after it (find jv).
    fn yieldSmooth(self: *Overlay, places: []const Vec3, taken: []const u32, vertex_of: []u32) Error!bool {
        const smooth = try self.smoothVertices();
        if (smooth.len == 0) return false;
        const allocator = self.allocator;
        work.add(.overlay_smooth, smooth.len + taken.len + places.len);
        // The places taken, each once in the order first taken, then by x (a stable sort)
        try self.scratch_flags.resize(allocator, places.len);
        const seen = self.scratch_flags.items;
        @memset(seen, false);
        const used = &self.scratch_used;
        used.clearRetainingCapacity();
        try used.ensureTotalCapacity(allocator, taken.len);
        for (taken) |k| {
            if (seen[k]) continue;
            seen[k] = true;
            used.appendAssumeCapacity(k);
        }
        std.mem.sort(u32, used.items, places, byPointX);
        var moved = std.AutoHashMapUnmanaged(u32, u32).empty;
        defer moved.deinit(allocator);
        // Each smooth vertex's arcs, by vertex as `smooth` is: all of one welded circle
        var arcs: std.ArrayList(ArcAt) = .empty;
        defer arcs.deinit(allocator);
        for (self.given.items, 0..) |g, i| {
            if (g.arc == null) continue;
            for ([2]u32{ g.a, g.b }) |v| {
                if (self.joints.items[v] == .smooth) try arcs.append(allocator, .{ .v = v, .given = @intCast(i) });
            }
        }
        std.mem.sort(ArcAt, arcs.items, {}, ArcAt.lessThan);
        // Those within the zone of a place, the nearest to theirs first: of a small circle's two
        // the farther stays
        var yields: std.ArrayList(Yield) = .empty;
        defer yields.deinit(allocator);
        var start: usize = 0;
        for (smooth) |v| {
            while (start < arcs.items.len and arcs.items[start].v < v) start += 1;
            var end = start;
            while (end < arcs.items.len and arcs.items[end].v == v) end += 1;
            const its = arcs.items[start..end];
            start = end;
            if (its.len == 0) continue;
            const place = try self.nearestOnCircle(places, used.items, self.points.items[v], self.given.items[its[0].given].arc.?);
            if (place == NO_VERTEX) continue;
            try yields.append(allocator, .{ .v = v, .place = place, .away = vec.distance(places[place], self.points.items[v]), .arcs = its });
        }
        std.mem.sort(Yield, yields.items, {}, Yield.lessThan);
        var yielded = false;
        for (yields.items) |y| {
            const v = y.v;
            const place = y.place;
            if (vertex_of[place] == NO_VERTEX) {
                vertex_of[place] = v;
                self.points.items[v] = places[place];
                self.computed.items[v] = 0;
                self.joints.items[v] = .plain;
                yielded = true;
                continue;
            }
            if (self.closesRound(y.arcs, v, vertex_of[place], &moved)) continue;
            yielded = true;
            try moved.put(allocator, v, vertex_of[place]);
            self.joints.items[v] = .gone;
            self.gone += 1;
        }
        self.keepSmooth();
        if (moved.count() == 0) return yielded;
        work.add(.overlay_smooth, self.given.items.len);
        for (self.given.items) |*g| {
            if (self.joints.items[g.a] == .gone) g.a = moved.get(g.a) orelse g.a;
            if (self.joints.items[g.b] == .gone) g.b = moved.get(g.b) orelse g.b;
        }
        return yielded;
    }

    /// Whether one of smooth vertex `v`'s arcs (`its`) goes from it to `w`, or back, by a half
    /// turn to rounding or more (`halfTurnsTo`: a circle's two halves may both read a rounding
    /// less), the vertices gone so far read where they went (`moved`).
    fn closesRound(self: *const Overlay, its: []const ArcAt, v: u32, w: u32, moved: *const std.AutoHashMapUnmanaged(u32, u32)) bool {
        for (its) |x| {
            const g = self.given.items[x.given];
            const a = moved.get(g.a) orelse g.a;
            const b = moved.get(g.b) orelse g.b;
            if ((if (a == v) b else a) != w) continue;
            const from = self.placeOf(a, g.at_a);
            const to = self.placeOf(b, g.at_b);
            if (halfTurnsTo(from, to, g.arc.?, pieceSize(from, to, g.arc, self.source_size)) != .under) return true;
        }
        return false;
    }

    /// The smooth vertices by index (`smooth`); under the reference scan
    /// (`spatial/scan.zig`) read from every vertex's joint instead, which the list kept
    /// must answer.
    fn smoothVertices(self: *Overlay) Error![]const u32 {
        if (scan.scanning()) {
            self.smooth.clearRetainingCapacity();
            for (self.joints.items, 0..) |joint, v| {
                if (joint == .smooth) try self.smooth.append(self.allocator, @intCast(v));
            }
        }
        return self.smooth.items;
    }

    /// Whether every vertex is plain (`Joint`): none smooth (`smooth`) and none gone, or
    /// under the reference scan every vertex's joint read.
    fn allPlain(self: *const Overlay) bool {
        if (scan.scanning()) {
            for (self.joints.items) |joint| {
                if (joint != .plain) return false;
            }
            return true;
        }
        return self.smooth.items.len == 0 and self.gone == 0;
    }

    /// The smooth list with the vertices no longer smooth dropped, in order.
    fn keepSmooth(self: *Overlay) void {
        var kept: usize = 0;
        for (self.smooth.items) |v| {
            if (self.joints.items[v] != .smooth) continue;
            self.smooth.items[kept] = v;
            kept += 1;
        }
        self.smooth.shrinkRetainingCapacity(kept);
    }

    fn weldError(result: weld_set.Error!void) Error!void {
        result catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.OutOfRange => error.OutOfRange,
            error.AtTolerance => error.AtTolerance,
            error.NotOnePoint => error.NotOnePoint,
        };
    }
    pub fn point(self: *const Overlay, v: u32) Vec2 {
        const p = self.points.items[v];
        return .{ p[0], p[1] };
    }

    pub fn windingOf(self: *const Overlay, face: u32, input: u32) i32 {
        return self.windings.items[face * self.inputs + input];
    }

    pub fn holesOf(self: *const Overlay, face: u32) []const u32 {
        const f = self.faces.items[face];
        return self.face_holes.items[f.first_hole..][0..f.hole_count];
    }

    pub fn halvesOf(self: *const Overlay, cycle: u32) []const u32 {
        const c = self.cycles.items[cycle];
        return self.cycle_halves.items[c.first_half..][0..c.count];
    }

    /// The face to the left of a half-edge; `UNBOUNDED` for the plane.
    pub fn leftOf(self: *const Overlay, half: u32) u32 {
        return self.cycles.items[self.cycle_of.items[half]].face;
    }

    pub fn origin(self: *const Overlay, half: u32) u32 {
        const e = self.edges.items[half / 2];
        return if (half % 2 == 0) e.a else e.b;
    }

    pub fn target(self: *const Overlay, half: u32) u32 {
        return self.origin(half ^ 1);
    }

    /// The half-edge's arc as it runs it: the edge's, turned the other way for the twin.
    pub fn arcOf(self: *const Overlay, half: u32) ?Arc {
        const arc = self.edges.items[half / 2].arc orelse return null;
        return if (half % 2 == 0) arc else .{ .c = arc.c, .r = arc.r, .ccw = !arc.ccw };
    }

    /// Builds the arrangement, its faces and their windings.
    pub fn run(self: *Overlay) Error!void {
        try self.weldInputs();
        try self.cutAll();
        try self.order();
        try self.walkCycles();
        try self.nest();
        try self.label();
    }

    // --- splitting ---

    /// Every intersection and every vertex on an edge becomes a cut; the given edges are
    /// split at their cuts into the arrangement's edges, sub-edges between one vertex pair
    /// on one curve merged with their contributions summed. Then the pieces are cut again,
    /// until a pass cuts nothing: a cut at a vertex within the zone of an edge moves the
    /// edge's piece to run through the vertex, and near a tangency that moves the piece's
    /// crossings by up to `√(2·r·zone)`, hundreds of zones (the fuzzer, 2026-11-10: a band
    /// line tangent to a join's circle, which floating point said it missed, cut at the
    /// arc's end within its zone, then crossing the arc with no vertex there; the map was
    /// not planar). A pass that cuts nothing and redraws no curve leaves the pieces as they
    /// are, and every crossing it still finds is at a vertex both its edges end at
    /// (`settle`). Two edges may still touch, within the zone of each other and neither
    /// passing to the other's far side, where no vertex stands (D16's touch, whose vertex
    /// the edges were cut at where it could cut them).
    ///
    /// Once a pass cuts nothing, the smooth vertices of degree two are merged away
    /// (`mergeSmooth`), and where any was, the pieces are cut once more: two arcs merged
    /// between the same two vertices may lie within the zone of each other, a lens
    /// (`mergeLenses`), as two near-tangent circles' pieces through the touch were once
    /// their seams there were merged away, 4 edges between two vertices, the map not
    /// planar.
    fn cutAll(self: *Overlay) Error!void {
        var pass: usize = 1;
        while (true) : (pass += 1) {
            const cut = try self.cutPass();
            if (cut == 0) {
                if (!try self.mergeSmooth()) break;
            } else if (pass >= MAX_CUT_PASSES) return error.NotPlanar;
            try self.piecesAsGiven();
        }
    }

    /// How far a broad phase searches for pairs a comparison of a distance against
    /// `limit` decides, the points of size at most `size`: the limit and that comparison's
    /// band there (`canonical.Comparison.distance`), so it skips only what the comparison
    /// reads clearly apart, never a pair at the limit to rounding (D27).
    pub fn reachPast(self: *const Overlay, limit: f64, size: f64) f64 {
        return limit + canonical.Comparison.distance(0, limit, self.sizeAt(size)).band;
    }

    /// Two features of different inputs that do not meet, nearer than twice the zone: a
    /// vertex of one input and an edge of another it is not an end of, their distance and
    /// the limit (`below_feature_size`), the nearest such; null when none is. Where no pair
    /// is clearly near and one is at twice the zone to rounding, refused (D27,
    /// `AtTolerance`). A boolean reaches both
    /// features, and twice the zone is the minimum feature size it needs, as the 3D
    /// booleans refuse (`pipeline.featureSize`): an arc's end 1.4 zones from another
    /// sheet's side was made, and the sheet rule then read the two as meeting after a
    /// weld it allows (audit 2026-12-04, probe 1; Leo 2026-12-04).
    pub fn nearAcrossInputs(self: *const Overlay) Error!?Near {
        const allocator = self.allocator;
        const limit = self.tol.xsect;
        // The inputs at each vertex: those with an edge ending there
        var at = std.AutoHashMapUnmanaged(u64, void).empty;
        defer at.deinit(allocator);
        for (self.edges.items) |e| {
            for (self.contributions.items[e.first_contribution..][0..e.contributions]) |c| {
                try at.put(allocator, (@as(u64, e.a) << 32) | c.input, {});
                try at.put(allocator, (@as(u64, e.b) << 32) | c.input, {});
            }
        }
        const by_x = try allocator.alloc(u32, self.points.items.len);
        defer allocator.free(by_x);
        for (by_x, 0..) |*v, i| v.* = @intCast(i);
        std.mem.sort(u32, by_x, self.points.items, byPointX);
        // The search skips only the vertices clearly past the limit: beyond each edge's box
        // grown by the limit and the comparison's band at the largest point (`reachPast`).
        // Grown by the limit alone, it skipped a vertex past it by less than the band, read
        // apart where the comparison read it at the tolerance: a triangle's tip a third of a
        // rounding past twice the zone under a square's side was made in place and refused
        // `at_tolerance` moved 3e5 across the side (2026-12-09)
        //
        // Every pair's distance against the limit is read with D27's band at the largest
        // point's length from the origin (`band_size`), the size the cut points the pairs
        // are measured from were computed at, as the 3D booleans read the minimum feature
        // size at the operands' extent (`check.extentOf`); a length, not
        // the largest coordinate, so that a turn about the origin moves no band (the
        // largest coordinate grows by up to √2). A pair with an arc reads it at least at
        // the arc's circle's reach (`circleReach`), which its points on the arc are
        // computed from: a shallow arc's centre lies far past every point. Every pair reads
        // the one size, the largest of these over the overlay (`band_size`): a vertex cut
        // from one input's arc and another's side, read against a third input's line at
        // the points' size and its twin pair against the arc at the circle's, read one gap
        // at two bands, at_tolerance or below_feature_size by the turn (the review of
        // 86459232); the circles' reach widens the band by D27's rounding at the
        // interner's largest circle, under 2% of the limit. At the vertex's
        // size alone, or at the pair's own points, a vertex at the origin the minimum
        // feature size from a side cut at 1.5 was refused `below_feature_size` or
        // `at_tolerance` by how a turn rounded and sized the cut piece's ends; at the
        // largest coordinate, a strip 3e-14 past the minimum was made or refused at the
        // tolerance by the turn; and at the points alone, a shallow arc's turn (radius
        // 1e4) 5e-14 past the minimum under a box was made or refused below the feature
        // size by the turn (find lb and its review)
        var band_size: f64 = 0;
        for (self.points.items) |q| band_size = @max(band_size, vec.length2(.{ q[0], q[1] }));
        for (self.edges.items) |e| if (e.arc) |arc| {
            band_size = @max(band_size, circleReach(arc));
        };
        band_size = self.sizeAt(band_size);
        const reach = self.reachPast(limit, band_size);
        var nearest: ?Near = null;
        var at_band = false;
        for (self.edges.items) |e| {
            const pa = self.point(e.a);
            const pb = self.point(e.b);
            const box = self.boxOf(.{ .a = e.a, .b = e.b, .arc = e.arc, .input = 0 });
            var lo: usize = 0;
            var hi: usize = by_x.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (!scan.scanning() and self.points.items[by_x[mid]][0] < box.min[0] - reach) lo = mid + 1 else hi = mid;
            }
            vertices: while (lo < by_x.len and (scan.scanning() or self.points.items[by_x[lo]][0] <= box.max[0] + reach)) : (lo += 1) {
                const v = by_x[lo];
                if (v == e.a or v == e.b or self.joints.items[v] != .plain) continue;
                const p = self.point(v);
                if (!scan.scanning() and (p[1] < box.min[1] - reach or p[1] > box.max[1] + reach)) continue;
                // A vertex of an input the edge carries is that input's own (`at`)
                var shared = false;
                for (self.contributions.items[e.first_contribution..][0..e.contributions]) |c| {
                    if (at.contains((@as(u64, v) << 32) | c.input)) shared = true;
                }
                if (shared) continue :vertices;
                const d = (InputEdge{ .a = pa, .b = pb, .arc = e.arc }).distance(p);
                // On the edge or not the cutting decided (`cutAt`); past it, near or not
                switch (canonical.verdict(&.{canonical.Comparison.distance(d, limit, band_size)})) {
                    .apart => {},
                    .at_tolerance => at_band = true,
                    .same => if (nearest == null or d < nearest.?.distance) {
                        nearest = .{ .distance = d, .limit = limit };
                    },
                }
            }
        }
        // An arc and an edge of another input where the arc turns nearest the edge's
        // curve, or farthest from it between where the two cross
        var turns: NearTurns = .{ .overlay = self, .limit = limit, .band_size = band_size, .nearest = &nearest, .at_band = &at_band };
        try turns.ask(reach);
        // A pair clearly near refuses whatever a pair at the band reads (D27: the outcome
        // hangs on no rounding); at the band alone, refused at the tolerance
        if (nearest == null and at_band) return error.AtTolerance;
        return nearest;
    }

    /// `nearAcrossInputs`'s curved features: an arc's turns toward an edge of another
    /// input. Straight pieces are nearest at a vertex, which the vertices' pairs ask; an
    /// arc is nearest a line, or another circle, where it turns (its point whose radius is
    /// square to the line, or on the line of the two centres), or farthest from it there
    /// between where the two cross: a lens of an arc and a side of another sheet. Each such
    /// point on the arc (`onArcBetween`: strictly inside it, or on the radius through a
    /// smooth end, where the curve goes on) and clear of its plain ends (an end within the
    /// zone is that vertex, the vertices' pair; a smooth one decides nothing, so a seam at
    /// or inside the lens hides no turn), measured against the edge as a vertex is: within
    /// the zone the two meet there, past it and within twice the zone they are features
    /// apart below the minimum, each with D27's band. A sketch intersection kept a lens of a grown side and an arc that
    /// touched its line, 0.0229 long and 1.85e-5 across, with no vertex near an edge, and
    /// its extrusion laid the cap in its side's plane (find is; Leo 2026-12-10: refused
    /// here, as the 2D rule of 2026-12-04 reads it).
    const NearTurns = struct {
        overlay: *const Overlay,
        limit: f64,
        /// The size the distance against `limit` is read at (`nearAcrossInputs`'s).
        band_size: f64,
        nearest: *?Near,
        at_band: *bool,

        /// Every pair of an arc and an edge whose boxes meet within `reach`, by the sweep
        /// the cutting takes (`boxPairs`), or every pair under the reference scan.
        fn ask(self: *NearTurns, reach: f64) Error!void {
            const o = self.overlay;
            const allocator = o.allocator;
            const n = o.edges.items.len;
            for (o.edges.items) |e| {
                if (e.arc != null) break;
            } else return;
            const boxes = try allocator.alloc(Box, n);
            defer allocator.free(boxes);
            const by_min_x = try allocator.alloc(u32, n);
            defer allocator.free(by_min_x);
            for (o.edges.items, boxes, by_min_x, 0..) |e, *box, *k, i| {
                box.* = o.boxOf(.{ .a = e.a, .b = e.b, .arc = e.arc, .input = 0 });
                k.* = @intCast(i);
            }
            std.mem.sort(u32, by_min_x, boxes, byMinX);
            if (n > SCAN_MOST and !scan.scanning()) {
                const lo = try allocator.alloc(f64, n);
                defer allocator.free(lo);
                const hi = try allocator.alloc(f64, n);
                defer allocator.free(hi);
                for (by_min_x, lo, hi) |i, *l, *h| {
                    l.* = boxes[i].min[1] - reach;
                    h.* = boxes[i].max[1] + reach;
                }
                var pairs = try boxPairs(allocator, by_min_x, boxes, lo, hi, reach, &.{});
                defer pairs.deinit(allocator);
                for (pairs.items) |both_at| self.pair(by_min_x[both_at[0]], by_min_x[both_at[1]]);
            } else {
                for (by_min_x, 0..) |i, k| {
                    for (by_min_x[k + 1 ..]) |j| {
                        work.add(.overlay_pairs, 1);
                        if (!scan.scanning() and boxes[j].min[0] > boxes[i].max[0] + reach) break;
                        if (!scan.scanning() and (boxes[j].min[1] > boxes[i].max[1] + reach or boxes[j].max[1] < boxes[i].min[1] - reach)) continue;
                        self.pair(i, j);
                    }
                }
            }
        }

        /// Edges `i` and `j`, of no input in common: each arc's turns toward the other.
        fn pair(self: *NearTurns, i: u32, j: u32) void {
            const o = self.overlay;
            const x = o.edges.items[i];
            const y = o.edges.items[j];
            for (o.contributions.items[x.first_contribution..][0..x.contributions]) |cx| {
                for (o.contributions.items[y.first_contribution..][0..y.contributions]) |cy| {
                    if (cx.input == cy.input) return;
                }
            }
            if (x.arc != null) self.turnsOf(x, y);
            if (y.arc != null) self.turnsOf(y, x);
        }

        /// Arc edge `x`'s turns toward edge `e`'s curve, each measured against `e`.
        fn turnsOf(self: *NearTurns, x: Edge, e: Edge) void {
            const o = self.overlay;
            const arc = x.arc.?;
            const xa = o.point(x.a);
            const xb = o.point(x.b);
            const pa = o.point(e.a);
            const pb = o.point(e.b);
            // The directions from the arc's centre it turns at: square to a line, along the
            // two centres; about one centre, every point is as far, and its middle stands
            // for the arc (an end inside the other is the vertices' pair)
            var dirs: [2]Vec2 = undefined;
            if (e.arc) |circle| {
                const along = vec.normalized2(vec.sub2(circle.c, arc.c)) orelse middleOf(xa, xb, arc);
                dirs = .{ along, vec.scale2(along, -1) };
            } else {
                const side = vec.perp2(vec.normalized2(vec.sub2(pb, pa)) orelse return);
                dirs = .{ side, vec.scale2(side, -1) };
            }
            for (dirs) |dir| {
                const p = vec.addScaled2(arc.c, dir, arc.r);
                if (!o.onArcBetween(.{ .v = x.a, .at = x.at_a }, .{ .v = x.b, .at = x.at_b }, arc, p)) continue;
                // The turn is computed from the circle, and the edge measured from its ends
                // and its circle: their size is the rounding of where the two meet
                // (`lensSize`'s, the cutting's), not the turn's own, which lies near the
                // origin where a lens's bottom is; against the minimum feature size, the
                // overlay's (`band_size`), as a vertex's pair reads it
                const size = o.sizeAt(@max(magnitude2(p), magnitude2(pa), magnitude2(pb), circleReach(arc), if (e.arc) |circle| circleReach(circle) else 0));
                // Within the zone of a plain end it is that vertex
                var end: canonical.Verdict = .apart;
                for ([_]u32{ x.a, x.b }) |v| {
                    if (o.joints.items[v] != .plain) continue;
                    end = canonical.either(end, canonical.verdict(&.{canonical.Comparison.distance(vec.distance2(p, o.point(v)), o.tol.zone, size)}));
                }
                if (end == .same) continue;
                const d = (InputEdge{ .a = pa, .b = pb, .arc = e.arc }).distance(p);
                // Within the zone of the edge the two meet there, the curve on it as a
                // vertex within the zone is cut onto it: the overlay's (a touch, or pieces
                // one to the zone)
                switch (canonical.verdict(&.{canonical.Comparison.distance(d, o.tol.zone, size)})) {
                    .same => continue,
                    .at_tolerance => {
                        self.at_band.* = true;
                        continue;
                    },
                    .apart => {},
                }
                switch (canonical.verdict(&.{canonical.Comparison.distance(d, self.limit, self.band_size)})) {
                    .apart => {},
                    .at_tolerance => self.at_band.* = true,
                    .same => if (end == .at_tolerance) {
                        self.at_band.* = true;
                    } else if (self.nearest.* == null or d < self.nearest.*.?.distance) {
                        self.nearest.* = .{ .distance = d, .limit = self.limit };
                    },
                }
            }
        }
    };

    /// The arrangement's edges as the given edges again, one per contribution, for a
    /// further pass of cutting; the arrangement's edges cleared.
    fn piecesAsGiven(self: *Overlay) Error!void {
        self.given.clearRetainingCapacity();
        for (self.edges.items) |e| {
            for (self.contributions.items[e.first_contribution..][0..e.contributions]) |c| {
                const arc: ?Arc = if (e.arc) |arc| .{ .c = arc.c, .r = arc.r, .ccw = if (c.along) arc.ccw else !arc.ccw } else null;
                try self.given.append(self.allocator, .{ .a = if (c.along) e.a else e.b, .b = if (c.along) e.b else e.a, .arc = arc, .input = c.input, .at_a = if (c.along) e.at_a else e.at_b, .at_b = if (c.along) e.at_b else e.at_a });
            }
        }
        self.edges.clearRetainingCapacity();
        self.contributions.clearRetainingCapacity();
    }

    /// The map's smooth vertices of degree two merged away once the cuts have settled,
    /// their two edges one (CGAL's `remove_redundant_edges`, its `Are_mergeable_2`): both
    /// arcs of one welded circle, running on the same way round, and every input's
    /// contribution to one the same as to the other. The edges merged are a run along the
    /// circle between vertices that stay; an arc does not end where it starts, so a run
    /// back to the one vertex it leaves, or to one on the same ray from the centre
    /// (`runGoesRound`), keeps one smooth vertex, placed opposite that vertex through the
    /// circle's centre, and a closed run keeps both of its two (`Anchors.pair`).
    /// Which stay is decided here once, for the circle and not for
    /// any input's run of it: every input's and copy's arcs of the circle end at each of
    /// its smooth vertices (`cutAt`), so all are one map. A vertex kept lies on the circle
    /// alone, no other curve within the zone of it: a closed run meets nothing, and
    /// opposite a run's one vertex nothing meets the circle (a curve within the zone of it
    /// there would meet it and cut it, a second vertex of the run). So the choice changes
    /// neither the faces nor their labels. Kept where an input put it, the seam farthest
    /// from the run's vertex was still within the zone of the curve touching the circle
    /// there where every seam lay near the touch, and the pieces' order about the touch
    /// misread (the review of 2026-12-15, iw's mechanism: a circle touched inside, its
    /// seams 1.5 to 10 zones either side, 4 edges and no face). Decided per run of one input's arcs, by the
    /// least and greatest of the run's own vertices, a circle given by two inputs, in
    /// halves and in quarters, turned a quarter, kept the halves' ends for one and the
    /// other quarter points for the other, a map not planar (finds jn, jo, jp, jr, js on
    /// aef0aa4f). Whether any vertex went or moved.
    fn mergeSmooth(self: *Overlay) Error!bool {
        const smooth = try self.smoothVertices();
        if (smooth.len == 0) return false;
        const allocator = self.allocator;
        const n = self.points.items.len;
        const edges = self.edges.items;
        work.add(.overlay_smooth, smooth.len + edges.len);
        // Each smooth vertex's edges, two at the most
        const degree = try allocator.alloc(u32, n);
        defer allocator.free(degree);
        const at = try allocator.alloc([2]u32, n);
        defer allocator.free(at);
        for (smooth) |v| degree[v] = 0;
        for (edges, 0..) |e, i| {
            for ([2]u32{ e.a, e.b }) |v| {
                if (self.joints.items[v] != .smooth) continue;
                if (degree[v] < 2) at[v][degree[v]] = @intCast(i);
                degree[v] += 1;
            }
        }
        const through = try allocator.alloc(bool, n);
        defer allocator.free(through);
        @memset(through, false);
        var any = false;
        for (smooth) |v| {
            through[v] = degree[v] == 2 and self.mergeableAt(v, at[v][0], at[v][1]);
            any = any or through[v];
        }
        if (!any) return false;
        // Each run of edges through such vertices, merged down to the vertices it keeps
        const visited = try allocator.alloc(bool, edges.len);
        defer allocator.free(visited);
        @memset(visited, false);
        var merged: std.ArrayList(Edge) = .empty;
        defer merged.deinit(allocator);
        var merged_contributions: std.ArrayList(Contribution) = .empty;
        defer merged_contributions.deinit(allocator);
        var run_vertices: std.ArrayList(u32) = .empty;
        defer run_vertices.deinit(allocator);
        var run_edges: std.ArrayList(u32) = .empty;
        defer run_edges.deinit(allocator);
        var changed = false;
        for (edges, 0..) |e, i| {
            if (visited[i] or !(through[e.a] or through[e.b])) continue;
            // Back to where the run starts: a vertex that stays, or round to this edge
            var from_edge: u32 = @intCast(i);
            var from = e.a;
            var closed = false;
            while (through[from]) {
                const other = otherOf(at[from], from_edge);
                if (other == i) {
                    closed = true;
                    break;
                }
                from = otherEnd(edges[other], from);
                from_edge = other;
            }
            if (closed) {
                from = e.a;
                from_edge = @intCast(i);
            }
            // Along the run from there, its vertices and edges in order
            run_vertices.clearRetainingCapacity();
            run_edges.clearRetainingCapacity();
            try run_vertices.append(allocator, from);
            var edge = from_edge;
            var v = from;
            while (true) {
                visited[edge] = true;
                try run_edges.append(allocator, edge);
                v = otherEnd(edges[edge], v);
                try run_vertices.append(allocator, v);
                if (!through[v] or v == from) break;
                edge = otherOf(at[v], edge);
            }
            // The vertices kept: indices into the run's vertices, the ends always
            const last = run_vertices.items.len - 1;
            var kept: [2]usize = .{ last, last };
            if (closed) {
                std.debug.assert(last == 2);
                kept = .{ 0, 1 };
            } else if (self.runGoesRound(run_vertices.items, run_edges.items)) {
                // The one vertex kept stands opposite the run's own, through the circle's
                // centre: the run's first smooth vertex moved there
                const arc = edges[run_edges.items[0]].arc.?;
                const opposite = vec.sub2(vec.scale2(arc.c, 2), self.point(run_vertices.items[0]));
                if (!sameBits(opposite, self.point(run_vertices.items[1]))) changed = true;
                self.points.items[run_vertices.items[1]] = .{ opposite[0], opposite[1], 0 };
                kept = .{ 1, 1 };
            }
            var piece_start: usize = 0;
            for ([3]usize{ kept[0], kept[1], last }) |stop| {
                if (stop == piece_start) continue;
                try self.mergedPiece(run_vertices.items, run_edges.items, piece_start, stop, &merged, &merged_contributions);
                piece_start = stop;
            }
            for (run_vertices.items[0..last], 0..) |w, k| {
                if (k == kept[0] or k == kept[1] or !through[w]) continue;
                self.joints.items[w] = .gone;
                self.gone += 1;
                changed = true;
            }
        }
        // The edges no run took, then the merged ones
        var kept_edges: std.ArrayList(Edge) = .empty;
        defer kept_edges.deinit(allocator);
        var kept_contributions: std.ArrayList(Contribution) = .empty;
        defer kept_contributions.deinit(allocator);
        for (edges, visited) |e, was| {
            if (was) continue;
            const index: u32 = @intCast(kept_edges.items.len);
            var copy = e;
            copy.first_contribution = @intCast(kept_contributions.items.len);
            for (self.contributions.items[e.first_contribution..][0..e.contributions]) |c| try kept_contributions.append(allocator, .{ .edge = index, .input = c.input, .along = c.along });
            try kept_edges.append(allocator, copy);
        }
        for (merged.items) |e| {
            const index: u32 = @intCast(kept_edges.items.len);
            var copy = e;
            copy.first_contribution = @intCast(kept_contributions.items.len);
            for (merged_contributions.items[e.first_contribution..][0..e.contributions]) |c| try kept_contributions.append(allocator, .{ .edge = index, .input = c.input, .along = c.along });
            try kept_edges.append(allocator, copy);
        }
        self.edges.clearRetainingCapacity();
        try self.edges.appendSlice(allocator, kept_edges.items);
        self.contributions.clearRetainingCapacity();
        try self.contributions.appendSlice(allocator, kept_contributions.items);
        self.keepSmooth();
        return changed;
    }

    /// Whether smooth vertex `v`'s two edges `x` and `y` are one arc there (`mergeSmooth`):
    /// arcs of one circle, bit for bit, running on the same way round through `v`, every
    /// input's contributions to them the same, read the way the run goes.
    fn mergeableAt(self: *const Overlay, v: u32, x: u32, y: u32) bool {
        if (x == y) return false;
        const ex = self.edges.items[x];
        const ey = self.edges.items[y];
        const ax = ex.arc orelse return false;
        const ay = ey.arc orelse return false;
        if (!oneCircle(ax, ay)) return false;
        // Along the run: into `v` on `x`, out of it on `y`
        const x_back = ex.a == v;
        const y_back = ey.b == v;
        if ((ax.ccw != x_back) != (ay.ccw != y_back)) return false;
        const cx = self.contributions.items[ex.first_contribution..][0..ex.contributions];
        const cy = self.contributions.items[ey.first_contribution..][0..ey.contributions];
        if (cx.len != cy.len) return false;
        // Each input's net contribution along the run, the same on both
        for (cx) |c| {
            if (netAlong(cx, c.input, x_back) != netAlong(cy, c.input, y_back)) return false;
        }
        for (cy) |c| {
            if (netAlong(cx, c.input, x_back) != netAlong(cy, c.input, y_back)) return false;
        }
        return true;
    }

    /// Where edge `e` stands along its circle at its end `v` (`places`).
    fn endAt(e: Edge, v: u32) u32 {
        return if (e.a == v) e.at_a else e.at_b;
    }

    /// Whether one arc between a run's two ends would not be the run, round their circle: they
    /// are one vertex, or two on one ray from the centre, either side of the circle, which one
    /// piece joins straight (`piece`: a disc two such corners touched was nothing, its circle
    /// one arc from the one round to the other and that their chord), or it `runTurnsBack`.
    fn runGoesRound(self: *const Overlay, vertices: []const u32, run_edges: []const u32) bool {
        const p = vertices[0];
        const q = vertices[vertices.len - 1];
        return oneRay(self.point(p), self.point(q), self.edges.items[run_edges[0]].arc.?.c) or self.runTurnsBack(vertices, run_edges);
    }

    /// Whether a run of edges round a circle ends past where it starts by its ends' own
    /// feet, an end standing at a crossing's place (`places`): one arc between the two would
    /// run between them the short way.
    fn runTurnsBack(self: *const Overlay, vertices: []const u32, run_edges: []const u32) bool {
        const first = self.edges.items[run_edges[0]];
        const last = self.edges.items[run_edges[run_edges.len - 1]];
        const p = vertices[0];
        const q = vertices[vertices.len - 1];
        const at_p = endAt(first, p);
        const at_q = endAt(last, q);
        if (at_p == AT_VERTEX and at_q == AT_VERTEX) return false;
        const arc = first.arc.?;
        const along: Arc = .{ .c = arc.c, .r = arc.r, .ccw = arc.ccw == (first.a == p) };
        return turnsBack(self.placeOf(p, at_p), self.placeOf(q, at_q), self.point(p), self.point(q), along);
    }

    /// The run's edges from vertex `from` to `to` (indices into `vertices`) as one edge onto `out`, its contributions the
    /// first edge's, read the way the run goes.
    fn mergedPiece(self: *const Overlay, vertices: []const u32, run_edges: []const u32, from: usize, to: usize, out: *std.ArrayList(Edge), contributions: *std.ArrayList(Contribution)) Error!void {
        const allocator = self.allocator;
        const p = vertices[from];
        const q = vertices[to];
        const first = self.edges.items[run_edges[from]];
        const last = self.edges.items[run_edges[to - 1]];
        const back = first.a != p;
        const arc = first.arc.?;
        const forward = p < q;
        const ccw_along = arc.ccw != back;
        const edge: Edge = .{
            .a = if (forward) p else q,
            .b = if (forward) q else p,
            .arc = .{ .c = arc.c, .r = arc.r, .ccw = if (forward) ccw_along else !ccw_along },
            .first_contribution = @intCast(contributions.items.len),
            .contributions = first.contributions,
            .at_a = if (forward) endAt(first, p) else endAt(last, q),
            .at_b = if (forward) endAt(last, q) else endAt(first, p),
        };
        for (self.contributions.items[first.first_contribution..][0..first.contributions]) |c| {
            const along = c.along != back;
            try contributions.append(allocator, .{ .edge = @intCast(out.items.len), .input = c.input, .along = if (forward) along else !along });
        }
        try out.append(allocator, edge);
    }

    /// A piece's end: its vertex, and where it stands along the piece's circle (`places`).
    const Stop = struct { v: u32, at: u32 = AT_VERTEX };

    /// One pass of `cutAll` over the given edges: their crossings found and welded, the
    /// smooth vertices beside them given way, and only then, no vertex moving any more, each
    /// edge cut at the vertices on it. How much it changed: none, and the map has settled.
    fn cutPass(self: *Overlay) Error!usize {
        const allocator = self.allocator;
        work.add(.overlay_passes, 1);
        // The circles each smooth vertex ends arcs of (`cutAt`)
        self.smooth_circles.clearRetainingCapacity();
        if (!self.allPlain()) for (self.given.items) |g| {
            const arc = g.arc orelse continue;
            for ([2]u32{ g.a, g.b }) |v| {
                if (self.joints.items[v] == .smooth) try self.smooth_circles.put(allocator, CircleAt.of(v, arc), {});
            }
        };
        var cuts = std.ArrayList(Cut).empty;
        defer cuts.deinit(allocator);
        var crossings = std.ArrayList(Meeting).empty;
        defer crossings.deinit(allocator);
        // The pairs with an arc whose end is off its circle, and the arcs cut at a crossing's
        // place (`settle`)
        var linked = std.ArrayList([2]u32).empty;
        defer linked.deinit(allocator);
        var splits = std.AutoHashMapUnmanaged(u32, Split).empty;
        defer splits.deinit(allocator);
        // Broad phase: the edges by their box's least x, each against the ones that follow
        // whose boxes may meet it, in that order (`boxPairs`: a sweep along x with the boxes
        // it crosses in an interval tree on y, so a grid of rings asks the pairs that meet
        // and not every pair of a column, as a sweep along x alone did; up to `SCAN_MOST`
        // edges, the scan along x, which asks the same pairs in the same order). The boxes reach past the zone by D27's band at
        // the inputs' size (`reach`), so that every pair a decision at the zone could put
        // within it, or at it to rounding, is asked: grown by the zone alone, the boxes'
        // own comparison decided a pair the zone apart to rounding first, one way in one
        // frame and the other way in another, and the overlap rules refused two faces with
        // edges a zone apart (`onLine`, `AtTolerance`) taken one way round and passed them
        // the other (the solids fuzzer on 9015ab26, dx)
        const n = self.given.items.len;
        // Copies of one edge (an edge's contributions, as `piecesAsGiven` lists them, or
        // inputs sharing a side) are cut once, at their first copy, and each takes that
        // copy's pieces: no decision here asks which input an edge is of, and cut copy by
        // copy, every pair of copies was asked again and every cut made once per copy, the
        // work growing as the square of the copies (the locus fuzzer's find hk, 2026-12-05:
        // an offset's vertices closer than the zone, cut round among themselves pass after
        // pass, an edge 6177 copies deep and 78 million cuts at the eighth pass)
        const first_copy = try allocator.alloc(u32, n);
        defer allocator.free(first_copy);
        var copies = std.AutoHashMapUnmanaged(GivenKey, u32).empty;
        defer copies.deinit(allocator);
        try copies.ensureTotalCapacity(allocator, @intCast(n));
        var firsts: usize = 0;
        for (self.given.items, first_copy, 0..) |g, *first, i| {
            const entry = copies.getOrPutAssumeCapacity(givenKey(g));
            if (!entry.found_existing) {
                entry.value_ptr.* = @intCast(i);
                firsts += 1;
            }
            first.* = entry.value_ptr.*;
        }
        const order_by_x = try allocator.alloc(u32, firsts);
        defer allocator.free(order_by_x);
        const boxes = try allocator.alloc(Box, n);
        defer allocator.free(boxes);
        var size: f64 = 0;
        var k_first: usize = 0;
        for (self.given.items, first_copy, 0..) |g, first, i| {
            if (first != i) continue;
            order_by_x[k_first] = @intCast(i);
            k_first += 1;
            boxes[i] = self.boxOf(g);
            // No point of the box lies farther out than its largest coordinates together
            const far: Vec2 = .{ @max(-boxes[i].min[0], boxes[i].max[0]), @max(-boxes[i].min[1], boxes[i].max[1]) };
            size = @max(size, magnitude2(far));
            // An arc is measured at its whole circle's reach (`onCircle`), however short it is
            // and near the origin: at its box's alone, a tip over a crest of a circle of radius
            // 1e4 at the tolerance to rounding was skipped where a turn left the box clear of it
            if (g.arc) |arc| size = @max(size, circleReach(arc));
        }
        const reach = self.reachPast(self.tol.zone, size);
        std.mem.sort(u32, order_by_x, boxes, byMinX);
        // Each box's reach across y, as the comparisons have it (the sweeps')
        // Under the reference scan (`spatial/scan.zig`, the index-vs-scan contract) every
        // pair and every edge's vertices are asked, in the same order
        const sweep = firsts > SCAN_MOST and !scan.scanning();
        const lo = try allocator.alloc(f64, if (sweep) firsts else 0);
        defer allocator.free(lo);
        const hi = try allocator.alloc(f64, if (sweep) firsts else 0);
        defer allocator.free(hi);
        // The lines among them: a pair one's line is far clear of is not asked (`farFrom`)
        const lines = try allocator.alloc(?[2]Vec2, if (sweep) firsts else 0);
        defer allocator.free(lines);
        if (sweep) {
            for (order_by_x, lines) |i, *line| {
                const g = self.given.items[i];
                line.* = if (g.arc == null) .{ self.point(g.a), self.point(g.b) } else null;
            }
            for (order_by_x, lo, hi) |i, *l, *h| {
                l.* = boxes[i].min[1] - reach;
                h.* = boxes[i].max[1] + reach;
            }
            var pairs = try boxPairs(allocator, order_by_x, boxes, lo, hi, reach, lines);
            defer pairs.deinit(allocator);
            for (pairs.items) |pair| try self.cutPair(order_by_x[pair[0]], order_by_x[pair[1]], &crossings, &linked);
        } else {
            for (order_by_x, 0..) |i, k| {
                for (order_by_x[k + 1 ..]) |j| {
                    work.add(.overlay_pairs, 1);
                    if (!scan.scanning() and boxes[j].min[0] > boxes[i].max[0] + reach) break;
                    if (!scan.scanning() and (boxes[j].min[1] > boxes[i].max[1] + reach or boxes[j].max[1] < boxes[i].min[1] - reach)) continue;
                    try self.cutPair(i, j, &crossings, &linked);
                }
            }
        }
        const yielded = try self.weldCrossings(crossings.items);
        // Every vertex within the zone of a given edge is a cut on it, whichever pair
        // made the vertex: a crossing computed from one of two coincident edges and not
        // from the other (a tangency, its discriminant a rounding either side of zero
        // from either end) would otherwise split one and not the other, and the map
        // would not be planar. The vertices by x, each edge against those within reach of
        // its box, edge by edge in the order above and each edge's vertices by x
        // (`vertexPairs`; for a few edges each box's range binary-searched)
        const by_x = try allocator.alloc(u32, self.points.items.len);
        defer allocator.free(by_x);
        for (by_x, 0..) |*v, i| v.* = @intCast(i);
        std.mem.sort(u32, by_x, self.points.items, byPointX);
        if (sweep) {
            var near = try vertexPairs(allocator, order_by_x, boxes, lo, hi, reach, self.points.items, by_x, lines);
            defer near.deinit(allocator);
            for (near.items) |pair| try self.cutAt(@intCast(order_by_x[pair[0]]), by_x[pair[1]], &cuts);
        } else for (order_by_x) |i| {
            const box = boxes[i];
            var at: usize = 0;
            var end: usize = by_x.len;
            while (at < end) {
                const mid = (at + end) / 2;
                if (!scan.scanning() and self.points.items[by_x[mid]][0] < box.min[0] - reach) at = mid + 1 else end = mid;
            }
            while (at < by_x.len and (scan.scanning() or self.points.items[by_x[at]][0] <= box.max[0] + reach)) : (at += 1) {
                work.add(.overlay_pairs, 1);
                const v = by_x[at];
                const y = self.points.items[v][1];
                if (!scan.scanning() and (y < box.min[1] - reach or y > box.max[1] + reach)) continue;
                try self.cutAt(@intCast(i), v, &cuts);
            }
        }
        // The edges' boxes were read before a smooth vertex moved: asked again after one
        const settled = cuts.items.len == 0 and !yielded;
        if (settled) try self.settle(crossings.items, linked.items, &splits);
        // Each given edge's cuts in order along it, the pieces as edges
        std.mem.sort(Cut, cuts.items, self, Cut.lessThan);
        // Two vertices cut onto one edge at one foot to rounding have no order along it
        // (D27): the sort set them as their cuts came, which differed from pass to pass
        // and between two coincident edges, so the pieces either side zigged differently
        // and a sliver between them stood in some frames and not in others (two tips 0.9
        // zones either side of two collinear sides at one foot: the union refused
        // `edge_too_short` at 345 of 720 turns and made at the rest, audit 2026-12-04, B3)
        if (cuts.items.len > 1) for (cuts.items[0 .. cuts.items.len - 1], cuts.items[1..]) |x, y| {
            if (x.given != y.given or x.vertex == y.vertex) continue;
            // An arc cut twice on one ray from its centre has its piece between the cuts as
            // their chord (`piece`, find dz)
            const g = self.given.items[x.given];
            if (g.arc != null) continue;
            const scale = vec.distance2(self.point(g.a), self.point(g.b));
            const at = self.point(x.vertex);
            const band = canonical.Comparison.distance(0, self.tol.zone, self.sizeAt(magnitude2(at))).band;
            if (@abs(y.t - x.t) * scale <= band) return error.AtTolerance;
        };
        // Each first copy's cuts, `[start, end)` into `cuts`
        const cut_range = try allocator.alloc([2]u32, n);
        defer allocator.free(cut_range);
        @memset(cut_range, .{ 0, 0 });
        var at: usize = 0;
        while (at < cuts.items.len) {
            const gi = cuts.items[at].given;
            const start = at;
            while (at < cuts.items.len and cuts.items[at].given == gi) at += 1;
            cut_range[gi] = .{ @intCast(start), @intCast(at) };
        }
        var merged = std.AutoHashMapUnmanaged(EdgeKey, u32).empty;
        defer merged.deinit(allocator);
        for (self.given.items, first_copy) |g, first| {
            // A copy given the other way walks its first copy's cuts from the far end
            const along = g.a == self.given.items[first].a;
            const its = cuts.items[cut_range[first][0]..cut_range[first][1]];
            var from: Stop = .{ .v = g.a, .at = g.at_a };
            if (splits.get(first)) |split| {
                const cut: Stop = .{ .v = split.vertex, .at = split.at };
                try self.piece(&merged, g, from, cut);
                from = cut;
            }
            for (0..its.len) |c| {
                const v = its[if (along) c else its.len - 1 - c].vertex;
                try self.piece(&merged, g, from, .{ .v = v });
                from = .{ .v = v };
            }
            if (from.v != g.b) try self.piece(&merged, g, from, .{ .v = g.b, .at = g.at_b });
        }
        const redrawn = try self.mergeLenses(&merged);
        // The contributions grouped by edge
        std.mem.sort(Contribution, self.contributions.items, {}, Contribution.lessThan);
        for (self.edges.items) |*e| e.contributions = 0;
        for (self.contributions.items, 0..) |c, i| {
            const e = &self.edges.items[c.edge];
            if (e.contributions == 0) e.first_contribution = @intCast(i);
            e.contributions += 1;
        }
        return cuts.items.len + splits.count() + redrawn + @intFromBool(yielded);
    }

    /// The pairs `(k, l)`, `k < l`, of positions in `by_min_x` (edges by their box's least x)
    /// whose boxes meet within `reach`: `l`'s least x at most `k`'s greatest plus `reach`,
    /// and `l`'s y range meeting `[lo[k], hi[k]]` (`k`'s grown by it, as the caller
    /// rounded it), each comparison as written. Sorted, so they come in the order a scan of
    /// each `k` against the positions after it asks them. A sweep along x: the boxes it
    /// crosses in an interval tree on y, a box leaving once the sweep is past its reach. Left out
    /// are the pairs of `lines` (each position's, null for an arc; empty: none is looked at) of
    /// which one lies all to one side of the other's (`farFrom`): nothing is asked of them.
    pub fn boxPairs(allocator: std.mem.Allocator, by_min_x: []const u32, boxes: []const Box, lo: []const f64, hi: []const f64, reach: f64, lines: []const ?[2]Vec2) Error!std.ArrayList([2]u32) {
        const ends = try allocator.alloc(f64, by_min_x.len);
        defer allocator.free(ends);
        for (by_min_x, ends) |i, *e| e.* = boxes[i].max[0] + reach;
        var tree = try treap.IntervalTree.init(allocator, lo, hi);
        defer tree.deinit(allocator);
        var crossed = std.PriorityQueue(u32, []const f64, earlierEnd).initContext(ends);
        defer crossed.deinit(allocator);
        var collect: Collect = .{ .allocator = allocator, .lines = lines, .reach = reach };
        errdefer collect.pairs.deinit(allocator);
        for (by_min_x, 0..) |i, l| {
            const box = boxes[i];
            while (crossed.peek()) |k| {
                if (!(box.min[0] > ends[k])) break;
                _ = crossed.pop();
                tree.remove(k);
            }
            collect.second = @intCast(l);
            if (lines.len > 0) collect.asked = lines[l];
            work.add(.overlay_pairs, try tree.query(box.min[1], box.max[1], &collect, Collect.firstOf));
            tree.insert(@intCast(l));
            try crossed.push(allocator, @intCast(l));
        }
        std.mem.sort([2]u32, collect.pairs.items, {}, vec.pairBefore);
        return collect.pairs;
    }

    /// The pairs `(k, r)` of positions in `by_min_x` and ranks in `by_x` (the vertices by x)
    /// whose vertex lies within `reach` of the box: its x from the box's least less `reach`
    /// to its greatest plus `reach`, and its y in `[lo[k], hi[k]]`, each comparison as
    /// written. Sorted, so they come in the order a scan of each box over the vertices by x
    /// asks them. A sweep along the vertices by x, the boxes it is within reach of in an
    /// interval tree on y. Left out are those far from their edge's line, of `lines` as for
    /// `boxPairs`.
    pub fn vertexPairs(allocator: std.mem.Allocator, by_min_x: []const u32, boxes: []const Box, lo: []const f64, hi: []const f64, reach: f64, points: []const Vec3, by_x: []const u32, lines: []const ?[2]Vec2) Error!std.ArrayList([2]u32) {
        const starts = try allocator.alloc(f64, by_min_x.len);
        defer allocator.free(starts);
        const ends = try allocator.alloc(f64, by_min_x.len);
        defer allocator.free(ends);
        const by_start = try allocator.alloc(u32, by_min_x.len);
        defer allocator.free(by_start);
        for (by_min_x, starts, ends, by_start, 0..) |i, *s, *e, *b, k| {
            s.* = boxes[i].min[0] - reach;
            e.* = boxes[i].max[0] + reach;
            b.* = @intCast(k);
        }
        std.mem.sort(u32, by_start, starts, lessAt);
        var tree = try treap.IntervalTree.init(allocator, lo, hi);
        defer tree.deinit(allocator);
        var crossed = std.PriorityQueue(u32, []const f64, earlierEnd).initContext(ends);
        defer crossed.deinit(allocator);
        var collect: Collect = .{ .allocator = allocator, .lines = lines, .reach = reach };
        errdefer collect.pairs.deinit(allocator);
        var next: usize = 0;
        for (by_x, 0..) |v, r| {
            const p = points[v];
            while (next < by_start.len and !(p[0] < starts[by_start[next]])) : (next += 1) {
                tree.insert(by_start[next]);
                try crossed.push(allocator, by_start[next]);
            }
            while (crossed.peek()) |k| {
                if (!(p[0] > ends[k])) break;
                _ = crossed.pop();
                tree.remove(k);
            }
            collect.second = @intCast(r);
            collect.asked = .{ .{ p[0], p[1] }, .{ p[0], p[1] } };
            work.add(.overlay_pairs, try tree.query(p[1], p[1], &collect, Collect.firstOf));
        }
        std.mem.sort([2]u32, collect.pairs.items, {}, vec.pairBefore);
        return collect.pairs;
    }

    /// The pairs an interval tree's query found, each with the one asked (`second`).
    const Collect = struct {
        allocator: std.mem.Allocator,
        pairs: std.ArrayList([2]u32) = .empty,
        second: u32 = 0,
        lines: []const ?[2]Vec2 = &.{},
        reach: f64 = 0,
        /// The one asked as a line, a vertex as its point twice; null for an arc.
        asked: ?[2]Vec2 = null,

        fn firstOf(self: *Collect, first: u32) error{OutOfMemory}!void {
            work.add(.overlay_pairs, 1);
            if (self.lines.len > 0) if (self.asked) |q| if (self.lines[first]) |p| {
                if (farFrom(p, q, self.reach) or farFrom(q, p, self.reach)) return;
            };
            try self.pairs.append(self.allocator, .{ first, self.second });
        }
    };

    /// Whether `q` lies all to one side of the line through `p`, twice `reach` and more from it:
    /// the two are farther apart than anything the overlay decides of two lines, or a vertex and
    /// a line, by more than `reach` itself, thousands of times the rounding here. The box of a
    /// long slanted side holds hundreds of other sides beside it (a star's), each pair kept,
    /// sorted and asked the exact turns.
    fn farFrom(p: [2]Vec2, q: [2]Vec2, reach: f64) bool {
        const along = vec.sub2(p[1], p[0]);
        const u = vec.cross2(along, vec.sub2(q[0], p[0]));
        const v = vec.cross2(along, vec.sub2(q[1], p[0]));
        if ((u > 0) != (v > 0)) return false;
        const least = @min(@abs(u), @abs(v));
        return least * least > 4 * reach * reach * vec.lengthSq2(along);
    }

    fn earlierEnd(ends: []const f64, a: u32, b: u32) std.math.Order {
        if (ends[a] != ends[b]) return if (ends[a] < ends[b]) .lt else .gt;
        return std.math.order(a, b);
    }

    fn lessAt(values: []const f64, a: u32, b: u32) bool {
        return values[a] < values[b] or (values[a] == values[b] and a < b);
    }

    pub fn byMinX(boxes: []const Box, i: u32, j: u32) bool {
        return boxes[i].min[0] < boxes[j].min[0];
    }

    pub fn byPointX(points: []const Vec3, i: u32, j: u32) bool {
        return points[i][0] < points[j][0];
    }

    /// The box of a given edge: its ends, and its arc's extreme points. An arc is read on
    /// its circle, and its ends lie within the zone of it, not on it: its box is grown by
    /// how far they lie off, so it holds the circle's points at the ends' angles. Built from
    /// the ends alone, it kept a corner 0.5 zones outside the circle past an end 0.9 zones
    /// inside it clear in one frame and not in another, cut once turned and not in place
    /// (audit 2026-12-04, A3)
    fn boxOf(self: *const Overlay, g: Given) Box {
        return curveBox(.{ self.point(g.a), self.point(g.b) }, .{ self.placeOf(g.a, g.at_a), self.placeOf(g.b, g.at_b) }, g.arc);
    }

    /// `boxOf` of a line or an arc between the points `ends`, the arc running from `from[0]` to
    /// `from[1]`.
    fn curveBox(ends: [2]Vec2, from: [2]Vec2, curve: ?Arc) Box {
        const a = ends[0];
        const b = ends[1];
        var box = Box{ .min = .{ @min(a[0], b[0]), @min(a[1], b[1]) }, .max = .{ @max(a[0], b[0]), @max(a[1], b[1]) } };
        if (curve) |arc| {
            const off = @max(offCircle(arc, a), offCircle(arc, b));
            box.min = .{ box.min[0] - off, box.min[1] - off };
            box.max = .{ box.max[0] + off, box.max[1] + off };
            const span = arcSpan(from[0], from[1], arc);
            for ([_]Vec2{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } }) |d| {
                if (span.holds(trig.atan2(d[1], d[0]))) {
                    const p = vec.addScaled2(arc.c, d, arc.r);
                    box.min = .{ @min(box.min[0], p[0]), @min(box.min[1], p[1]) };
                    box.max = .{ @max(box.max[0], p[0]), @max(box.max[1], p[1]) };
                }
            }
        }
        return box;
    }

    /// The box of an edge as it is given.
    pub fn boxOfInput(e: InputEdge) Box {
        return curveBox(.{ e.a, e.b }, .{ e.a, e.b }, e.arc);
    }

    /// Where two given edges cross, for the pass's to be welded (`weldCrossings`), and the
    /// pair in `linked` when either is an arc with an end off its circle (`settle`). A vertex
    /// of one on the other, and so the overlap of collinear or cocircular pieces, is cut with
    /// every other vertex near an edge (`cutAt`).
    fn cutPair(self: *Overlay, i: u32, j: u32, crossings: *std.ArrayList(Meeting), linked: *std.ArrayList([2]u32)) Error!void {
        work.add(.overlay_curves, 1);
        const gi = self.given.items[i];
        const gj = self.given.items[j];
        const found = try self.meetings(gi, gj);
        for (found.points()) |p| {
            if (try self.sameMeeting(gi, gj, p)) continue;
            try crossings.append(self.allocator, .{ .i = i, .j = j, .p = p, .touch = found.touch });
        }
        if (try self.isLinked(gi) or try self.isLinked(gj)) try linked.append(self.allocator, .{ i, j });
    }

    /// Where the curves of two given edges meet inside both.
    fn meetings(self: *const Overlay, gi: Given, gj: Given) Error!Found {
        if (gi.arc == null and gj.arc == null) return self.lineLine(gi, gj);
        if (gi.arc != null and gj.arc != null) return self.arcArc(gi, gj);
        return if (gi.arc == null) self.lineArc(gi, gj) else self.lineArc(gj, gi);
    }

    /// Whether `p`, where given edges `gi` and `gj` meet, is the meeting at a vertex of
    /// theirs: one both end at, or an end of one that lies on the other (a T-junction, which
    /// `cutPair` cuts there). From that vertex to `p` the two never part by more than the
    /// rounding of their coordinates (D27's band), so the arithmetic cannot tell `p` from
    /// the vertex's own contact (two curves meet once per contact, as the booleans' edges
    /// do, KNOWLEDGE "Two edges meet once, too"). At a tangent join the touch's place along
    /// the curves is ill-conditioned, a rounding δ of the line moving it by √(2·r·δ): an
    /// offset's round join turned and moved 2e6 out, its line and arc tangent at their
    /// vertex, 1.3e-10 apart up to a point 2.26e-5 along, which the sheet's own overlay cut
    /// (the sheet rule's first run, 2026-11-16). An arc ending on a line it is tangent to
    /// there is the same contact: a segment's arc ending on another sheet's side, moved
    /// 3.6e6 out, crossed the line by 5.6e-11 at its end's T-junction and again 3.55e-5 on,
    /// the stretch between merged (`mergeLenses`), and the union's touch there became a
    /// cusp and a corner turning in, the corner's miter, 0.27 of area, gone (the 2D chain
    /// fuzzer's find fs on 634fd16f). Parting by more is a second meeting, cut: two arcs
    /// crossing at a shared vertex and again 5.8e-3 on, a lens 9.2e-6 thick between them,
    /// left uncut, crossed where the map had no vertex (the zone, tried first, merged
    /// them: the overlay target, the same day). Two lines need none: an end on the other's
    /// line is never their crossing (`lineLine`).
    fn sameMeeting(self: *const Overlay, gi: Given, gj: Given, p: Vec2) Error!bool {
        if (gi.arc == null and gj.arc == null) return false;
        for ([2]Given{ gi, gj }, [2]Given{ gj, gi }, [2]bool{ true, false }) |g, other, first| {
            for ([2]u32{ g.a, g.b }) |v| {
                // A smooth vertex is no contact of the curves (`Joint`)
                if (self.joints.items[v] != .plain) continue;
                // A shared vertex is measured once, along `gi`
                const shared = v == other.a or v == other.b;
                if (shared and !first) continue;
                const from = self.point(v);
                if (!shared and try self.paramOn(other, from) == null) continue;
                var scale = @max(magnitude2(from), magnitude2(p));
                const apart = if (gi.arc != null and gj.arc != null) blk: {
                    const on = g.arc.?;
                    const off = other.arc.?;
                    scale = @max(scale, circleReach(on), circleReach(off));
                    // The stretch of `g`'s arc from its vertex to `p`, run as the arc runs
                    const ends: [2]Vec2 = if (v == g.a) .{ from, p } else .{ p, from };
                    break :blk arcStretchApart(ends[0], ends[1], on, off);
                } else blk: {
                    const line = if (g.arc == null) g else other;
                    const arc = (gi.arc orelse gj.arc).?;
                    scale = @max(scale, circleReach(arc));
                    // The line's stretch from the vertex, or from its foot on the line when
                    // the vertex is the arc's
                    const start = if (v == line.a or v == line.b) from else footOn(self.point(line.a), self.point(line.b), from);
                    break :blk segmentApart(start, p, arc);
                };
                if (apart <= canonical.Comparison.distance(apart, 0, self.sizeAt(scale)).band) return true;
            }
        }
        return false;
    }

    /// A cut of given edge `i` at vertex `v`, when `v` lies on it and is neither end. A
    /// smooth vertex cuts nothing near it (`Joint`) but the arcs of the welded circle its
    /// own arcs are of (`smooth_circles`): there it is a vertex of that circle, which every
    /// arc along the circle through it ends at, as two overlapping curves split at each
    /// other's ends (CGAL's overlap, OCCT's common block); merged away once the cuts have
    /// settled, for the circle and not per input (`mergeSmooth`). Cutting nothing there, one
    /// circle given by two inputs, in halves and in quarters, turned a quarter kept the
    /// halves' ends for the halves and the other quarter points for the quarters, and the
    /// halves passed the quarters' vertices uncut: the map was not planar (find jn, the
    /// overlay fuzzer on aef0aa4f). A gone vertex is no vertex.
    fn cutAt(self: *Overlay, i: u32, v: u32, cuts: *std.ArrayList(Cut)) Error!void {
        work.add(.overlay_curves, 1);
        const g = self.given.items[i];
        if (v == g.a or v == g.b) return;
        switch (self.joints.items[v]) {
            .plain => {},
            .gone => return,
            .smooth => {
                const arc = g.arc orelse return;
                if (!self.smooth_circles.contains(CircleAt.of(v, arc))) return;
            },
        }
        const t = try self.paramOn(g, self.point(v)) orelse return;
        if (g.arc == null and !self.between(g, v)) return;
        try cuts.append(self.allocator, .{ .given = i, .t = t, .vertex = v });
    }

    /// Whether vertex `v` is nearer to each end of the given line than they are to each
    /// other, by more than the rounding: what a vertex within the zone of a line must be to
    /// cut it. Cut at one as far from an end as the other end is, the line is replaced by one
    /// as long, which that other end is within the zone of in turn, and the passes cut the
    /// two into each other for ever: two vertices 1.01 zones apart, both 2.2 zones from a
    /// corner, were refused `limit_exceeded` by a round offset of 2.2 zones (the
    /// overlay's audit, 2026-12-25). Nearer to both, every piece of a line is shorter than
    /// it, and the cutting ends. A line's ends lie on it, so one left uncut beside such a
    /// vertex still meets another edge only where they cross.
    fn between(self: *const Overlay, g: Given, v: u32) bool {
        const a = self.point(g.a);
        const b = self.point(g.b);
        const p = self.point(v);
        const size = self.sizeAt(@max(magnitude2(a), magnitude2(b), magnitude2(p)));
        const whole = vec.distance2(a, b);
        for ([2]Vec2{ a, b }) |end| {
            if (canonical.verdict(&.{canonical.Comparison.distance(vec.distance2(end, p), whole, size)}) != .same) return false;
        }
        return true;
    }

    /// Where an arc's end at vertex `v` stands along its circle: `places[at]`, or the
    /// vertex, read by its foot.
    fn placeOf(self: *const Overlay, v: u32, at: u32) Vec2 {
        return if (at == AT_VERTEX) self.point(v) else self.places.items[at];
    }

    /// An arc of a map runs along its circle, whose ends' vertices the weld put up to the
    /// zone off it: from an end's vertex to the circle and back is its link, straight along
    /// the radius (or from the vertex to the crossing it was cut at, `places`). Drawn so,
    /// the arc is one curve through its ends as a line is, and two edges cross where their
    /// curves do.
    fn linkOf(self: *const Overlay, v: u32, at: u32, arc: Arc) [2]Vec2 {
        const from = vec.sub2(self.placeOf(v, at), arc.c);
        return .{ self.point(v), vec.addScaled2(arc.c, from, arc.r / vec.length2(from)) };
    }

    /// A link of a given arc (`linkOf`): the vertex it is of, whether it ends at a crossing's
    /// place (`places`), and its two ends.
    const Link = struct { v: u32, placed: bool, ends: [2]Vec2 };

    /// The links of a given edge, into `out`: an arc's, of its ends off its circle by more
    /// than the rounding (one on it has none: which side of a curve such a link's ends lie
    /// would be the rounding's). A smooth vertex has none either (`Joint`): the curve goes
    /// on along its circle there and never to the vertex, whose two arcs' links are one
    /// line there and back. Asked, a sheet whose outline passes one point on two circles,
    /// each a zone or less from it, was refused as crossing itself by its own arcs' seams.
    ///
    /// An arc whose end was welded to its circle's own centre, to rounding, runs from it no
    /// one way: refused (`NotOnePoint`). The circle is then within the zone of its centre, a
    /// feature below the least; its link was no number, and the exact turns asked of it ran
    /// past their buffers (a ring's hole under a zone in radius beside a sector's corner,
    /// `resplit_test`).
    fn linksOf(self: *const Overlay, g: Given, out: *[2]Link) error{NotOnePoint}![]const Link {
        const arc = g.arc orelse return &.{};
        var n: usize = 0;
        for ([2]u32{ g.a, g.b }, [2]u32{ g.at_a, g.at_b }) |v, at| {
            if (self.joints.items[v] == .smooth) continue;
            const p = self.point(v);
            const off = offCircle(arc, p);
            const band = canonical.Comparison.distance(off, 0, self.sizeAt(@max(magnitude2(p), circleReach(arc)))).band;
            if (off <= band) continue;
            if (vec.distance2(self.placeOf(v, at), arc.c) <= band) return error.NotOnePoint;
            out[n] = .{ .v = v, .placed = at != AT_VERTEX, .ends = self.linkOf(v, at, arc) };
            n += 1;
        }
        return out[0..n];
    }

    /// Whether a given edge has a link (`linksOf`).
    fn isLinked(self: *const Overlay, g: Given) error{NotOnePoint}!bool {
        var links: [2]Link = undefined;
        return (try self.linksOf(g, &links)).len > 0;
    }

    /// Where a link of one edge of a pair crosses the other edge: at `p`, the link of vertex
    /// `v`; `on_link` as `Meeting`'s.
    const LinkMeeting = struct { p: Vec2, v: u32, on_link: [2]bool };

    /// The crossings of two given edges off their curves: a link of either with the other's
    /// curve, and two links, into `out`. Not a link within the zone with an edge that ends at its
    /// vertex (they meet there, and a crossing past it is no farther than the link is long; a
    /// corner and a circle each welded within the zone can be two apart, and passed over the map
    /// was made with two edges crossing: find 2478), nor with an arc of its own circle: it ends on
    /// that circle, and which side of it is the rounding's; two arcs of one circle overlap or end
    /// at a vertex, never cross. Two links straight along the radii of one circle meet no more
    /// than the radii do.
    fn linkMeetings(self: *const Overlay, pair: [2]Given, out: *[MOST_LINK_MEETINGS]LinkMeeting) error{NotOnePoint}![]const LinkMeeting {
        var buffers: [2][2]Link = undefined;
        const links: [2][]const Link = .{ try self.linksOf(pair[0], &buffers[0]), try self.linksOf(pair[1], &buffers[1]) };
        const one_circle = if (pair[0].arc) |x| (if (pair[1].arc) |y| oneCircle(x, y) else false) else false;
        var n: usize = 0;
        for (links, 0..) |its, k| {
            const other = pair[1 - k];
            for (its) |link| {
                if (one_circle) continue;
                const long = vec.distance2(link.ends[0], link.ends[1]) > self.tol.zone;
                if (!long and (link.v == other.a or link.v == other.b)) continue;
                var found: Found = .{};
                if (other.arc) |arc| {
                    const crossings = circleCrossings(link.ends, arc);
                    for (crossings.points()) |p| if (self.onGivenArc(other, p)) found.add(p);
                } else {
                    const line: [2]Vec2 = .{ self.point(other.a), self.point(other.b) };
                    if (segmentsCross(link.ends, line)) found.add(crossingOf(link.ends, line));
                }
                for (found.points()) |p| {
                    out[n] = .{ .p = p, .v = link.v, .on_link = .{ k == 0, k == 1 } };
                    n += 1;
                }
            }
        }
        for (links[0]) |x| for (links[1]) |y| {
            if (x.v == pair[1].a or x.v == pair[1].b or y.v == pair[0].a or y.v == pair[0].b) continue;
            if (one_circle and !x.placed and !y.placed) continue;
            if (!segmentsCross(x.ends, y.ends)) continue;
            out[n] = .{ .p = crossingOf(x.ends, y.ends), .v = x.v, .on_link = .{ true, true } };
            n += 1;
        };
        return out[0..n];
    }

    /// The one owner of the map's planarity, asked once a pass finds nothing to cut: every
    /// crossing the pass still finds (`crossings`), and every crossing with an arc's link
    /// (`linked`, the pairs with one; `linkMeetings` says which count), must be at a vertex
    /// both edges end at, within the zone of it (the order about the vertex is read past it,
    /// `ORDER_REACH`). A touch needs none: neither edge passes to the other's far side, so
    /// the faces lie as they would with the two apart, and asked for one, sheets were
    /// refused for an arc passing a corner within the zone. A crossing that is
    /// not is at a vertex past an arc's end: the crossing is within the zone of the vertex,
    /// but the arc's own end, off its circle, has its foot between the two, so no foot cuts
    /// it there. Such an arc is cut at that vertex by the crossing's own place along it, as
    /// snap rounding routes an edge through every hot pixel it crosses, however its ends lie
    /// (Hobby; Guibas and Marimont). Whether any was: the pieces are cut again then. Each
    /// arc is cut so once a pass, a later crossing of it asked again of its pieces. An arc
    /// starting at such a place holds no foot before it, so no vertex passed cuts it again.
    ///
    /// Left where they were, an even-odd fill of a disc and three outlines within two zones
    /// of one point lost the disc, 0.419 for 15.682, its circle and another crossing 0.6
    /// zones past a vertex whose foot lay before the arc's start by 0.04 zones (find lv).
    fn settle(self: *Overlay, crossings: []const Meeting, linked: []const [2]u32, splits: *std.AutoHashMapUnmanaged(u32, Split)) Error!void {
        for (crossings) |c| {
            if (!c.touch) try self.settleAt(c, splits);
        }
        for (linked) |pair| {
            var found: [MOST_LINK_MEETINGS]LinkMeeting = undefined;
            for (try self.linkMeetings(.{ self.given.items[pair[0]], self.given.items[pair[1]] }, &found)) |m| {
                try self.settleAt(.{ .i = pair[0], .j = pair[1], .p = m.p, .v = m.v, .on_link = m.on_link }, splits);
            }
        }
    }

    /// One crossing of `settle`: nothing where both edges end at a vertex within the zone of
    /// it; else the nearest vertex within the zone of it that each edge ends at or, an arc,
    /// may be cut at (`standOn`), of the vertex it was welded to and the edges' ends. A line
    /// is never cut so: a vertex past its end is within the zone of the crossing only where
    /// that end is too, the end between the two along it. Refused where there is none.
    fn settleAt(self: *Overlay, c: Meeting, splits: *std.AutoHashMapUnmanaged(u32, Split)) Error!void {
        const gi = self.given.items[c.i];
        const gj = self.given.items[c.j];
        switch (self.atSharedVertex(gi, gj, c.p)) {
            .same => return,
            .apart => {},
            .at_tolerance => return error.AtTolerance,
        }
        if (splits.contains(c.i) or splits.contains(c.j)) return;
        var best: ?u32 = null;
        var stands: [2]?Vec2 = undefined;
        var nearest = std.math.inf(f64);
        for ([5]u32{ c.v, gi.a, gi.b, gj.a, gj.b }) |w| {
            if (self.joints.items[w] != .plain) continue;
            const d = vec.distance2(self.point(w), c.p);
            if (d >= nearest or self.isAt(w, c.p) != .same) continue;
            var at: [2]?Vec2 = .{ null, null };
            const holds = for ([2]Given{ gi, gj }, c.on_link, &at) |g, on_link, *q| {
                if (w == g.a or w == g.b) continue;
                q.* = self.standOn(g, w, c.p, on_link) orelse break false;
            } else true;
            if (!holds) continue;
            best = w;
            stands = at;
            nearest = d;
        }
        const vertex = best orelse return error.NotPlanar;
        for ([2]u32{ c.i, c.j }, stands) |i, stand| {
            const q = stand orelse continue;
            try splits.put(self.allocator, i, .{ .vertex = vertex, .at = @intCast(self.places.items.len) });
            try self.places.append(self.allocator, q);
        }
    }

    /// Whether a crossing at `p` of two given edges is at a vertex both end at: within the
    /// zone of it (the order about the vertex is read past it, `ORDER_REACH`).
    fn atSharedVertex(self: *const Overlay, x: Given, y: Given, p: Vec2) canonical.Verdict {
        var nearest: canonical.Verdict = .apart;
        for ([2]u32{ x.a, x.b }) |v| {
            if (v != y.a and v != y.b) continue;
            switch (self.isAt(v, p)) {
                .same => return .same,
                .apart => {},
                .at_tolerance => |c| nearest = .{ .at_tolerance = c },
            }
        }
        return nearest;
    }

    /// Whether `p` is within the zone of vertex `v`.
    fn isAt(self: *const Overlay, v: u32, p: Vec2) canonical.Verdict {
        const at = self.point(v);
        return canonical.verdict(&.{canonical.Comparison.distance(vec.distance2(at, p), self.tol.zone, self.sizeAt(@max(magnitude2(at), magnitude2(p))))});
    }

    /// Whether a line from vertex `a` to vertex `b`, drawn in place of a run of the map's
    /// lines from one to the other (`boolean.mergePieces`), meets the arc of edge `e` only
    /// where the map's edges may meet (`settle`): crossing it, or a link of it, at a vertex
    /// both end at, or touching it at an end of either. The run itself did. Its line lies
    /// within the zone of it, no vertex between the two, so another line never crosses it;
    /// an arc may, its ends off its circle: the vertex on one side, and the arc leaving it
    /// from the other. The zone from the arc to rounding is neither (D27).
    pub fn lineClearOf(self: *const Overlay, a: u32, b: u32, e: u32) canonical.Verdict {
        const zone = self.tol.zone;
        return self.lineMeetsAtEnds(a, b, e) catch .{ .at_tolerance = .{ .measured = zone, .limit = zone, .band = 0 } };
    }

    fn lineMeetsAtEnds(self: *const Overlay, a: u32, b: u32, e: u32) Error!canonical.Verdict {
        const edge = self.edges.items[e];
        const line: Given = .{ .a = a, .b = b, .arc = null, .input = 0 };
        const arc: Given = .{ .a = edge.a, .b = edge.b, .arc = edge.arc, .input = 0, .at_a = edge.at_a, .at_b = edge.at_b };
        var clear: canonical.Verdict = .same;
        const found = try self.lineArc(line, arc);
        for (found.points()) |p| {
            if (try self.sameMeeting(line, arc, p)) continue;
            if (!found.touch) {
                clear = canonical.both(clear, self.atSharedVertex(line, arc, p));
                continue;
            }
            var at_end: canonical.Verdict = .apart;
            for ([4]u32{ a, b, edge.a, edge.b }) |v| switch (self.isAt(v, p)) {
                .same => at_end = .same,
                .apart => {},
                .at_tolerance => |c| {
                    if (at_end != .same) at_end = .{ .at_tolerance = c };
                },
            };
            clear = canonical.both(clear, at_end);
        }
        var past: [MOST_LINK_MEETINGS]LinkMeeting = undefined;
        const met = self.linkMeetings(.{ line, arc }, &past) catch return .apart;
        for (met) |m| clear = canonical.both(clear, self.atSharedVertex(line, arc, m.p));
        return clear;
    }

    /// The box of edge `e`, its arc's links in it (`lineClearOf`'s broad phase).
    pub fn edgeBox(self: *const Overlay, e: u32) Box {
        const edge = self.edges.items[e];
        return self.boxOf(.{ .a = edge.a, .b = edge.b, .arc = edge.arc, .input = 0, .at_a = edge.at_a, .at_b = edge.at_b });
    }

    /// Where given arc `g` is cut at vertex `w` for a crossing at `p` (`settle`): at the
    /// crossing where that is on the arc; where it is on the link of an end (`on_link`), at
    /// the middle of the arc's stretch from that end within the zone of `w`. Null for a
    /// line, or where there is none.
    fn standOn(self: *const Overlay, g: Given, w: u32, p: Vec2, on_link: bool) ?Vec2 {
        const arc = g.arc orelse return null;
        const start = self.placeOf(g.a, g.at_a);
        const end = self.placeOf(g.b, g.at_b);
        if (!on_link) return if (onArcStrictly(start, end, arc, p)) p else null;
        // The circle within the zone of `w`: this far either side of its foot
        const to_w = vec.sub2(self.point(w), arc.c);
        const d = vec.length2(to_w);
        const reach = meeting_mod.angleWithin(arc.r, d, self.tol.zone) orelse return null;
        const foot = trig.atan2(to_w[1], to_w[0]);
        const at_start = vec.distance2(start, p) < vec.distance2(end, p);
        const from = vec.sub2(if (at_start) start else end, arc.c);
        // From that end into the arc, to the stretch's far side
        const inward: f64 = if (at_start == arc.ccw) 1 else -1;
        const far = foot + inward * reach;
        const stretch = @mod(inward * (far - trig.atan2(from[1], from[0])), 2 * std.math.pi);
        if (stretch > std.math.pi) return null;
        const angle = far - inward * stretch / 2;
        const q = vec.addScaled2(arc.c, .{ @cos(angle), @sin(angle) }, arc.r);
        return if (onArcStrictly(start, end, arc, q)) q else null;
    }

    /// Whether an arc between two vertices standing at `start` and `end` along its circle
    /// runs the other way round by the vertices' own feet (`p` to `q`): a piece within a
    /// zone or two of both, its feet in the other order.
    fn turnsBack(start: Vec2, end: Vec2, p: Vec2, q: Vec2, arc: Arc) bool {
        return @abs(arcSpan(start, end, arc).sweep - arcSpan(p, q, arc).sweep) > std.math.pi;
    }

    /// The parameter of `p` along a given edge when `p` lies inside it within the zone (a
    /// line's fraction of its length, the half turn of an arc from its start, `halfTurnOf`,
    /// within which `beforeOnArc` tells), else null. On an arc, inside is told by the exact
    /// turn (`onArcStrictly`), never by an angle. A line is
    /// measured from its lower end (by x, then y), whichever way it was given: from either
    /// end a point the zone from it rounds either side (1.00000000003e-5 one way,
    /// 9.99999999997e-6 the other), and two coincident sides given opposite ways were cut
    /// at it one and not the other, a sliver face one zone wide between them. Whether it
    /// is within the zone of a line is `onLine`'s, as for `lineLine`; of an arc's circle
    /// `onCircle`'s.
    fn paramOn(self: *const Overlay, g: Given, p: Vec2) Error!?f64 {
        const a = self.point(g.a);
        const b = self.point(g.b);
        if (g.arc) |arc| {
            const start = self.placeOf(g.a, g.at_a);
            const end = self.placeOf(g.b, g.at_b);
            if (!onArcStrictly(start, end, arc, p)) return null;
            if (!try self.onCircle(arc, p)) return null;
            return halfTurnOf(start, arc, p);
        }
        // From the lesser end, as a crossing is built (`canonicalEnds`), the parameter
        // read back from `a`
        const ends = canonicalEnds(.{ a, b });
        const from_b = !std.meta.eql(ends[0], a);
        const lo = ends[0];
        const d = vec.sub2(ends[1], lo);
        const len = vec.length2(d);
        const s = vec.dot2(vec.sub2(p, lo), d) / (len * len);
        if (s <= 0 or s >= 1) return null;
        if (!try self.onLine(a, b, p)) return null;
        return if (from_b) 1 - s else s;
    }

    /// Whether `p` lies within the zone of the line through `a` and `b`: its distance from
    /// the line by the exact turn over the segment's length, the same number whichever way
    /// the segment runs, at the zone to rounding refused (D27, `AtTolerance`). One measure
    /// for both questions an end near a line asks, whether two segments cross (`lineLine`)
    /// and whether the end cuts the other (`paramOn`): measured two ways, by the turn and
    /// by the foot, an offset's bevel 2e-5 at a 60° corner, its end the zone from the other
    /// leg's line, was neither a crossing nor a cut, and left an edge a rounding short of the
    /// least in place where moved whole it was made (the audit of 2026-11-22, kind 6, item 14).
    fn onLine(self: *const Overlay, a: Vec2, b: Vec2, p: Vec2) Error!bool {
        const gap = offLine(a, b, p);
        return switch (canonical.verdict(&.{canonical.Comparison.distance(gap, self.tol.zone, self.sizeAt(@max(magnitude2(a), magnitude2(b), magnitude2(p))))})) {
            .same => true,
            .apart => false,
            .at_tolerance => error.AtTolerance,
        };
    }

    /// Whether `p` lies within the zone of `arc`'s circle (`offCircle`), at the zone to
    /// rounding refused (D27, `AtTolerance`), as `onLine` decides for a line and `touch`
    /// for two curves. By the plain comparison a triangle's tip 1e-5 less a rounding
    /// outside a disc's circle was cut onto it in place, the union made, and moved 3e5
    /// out, 2.5e-12 farther there, was a vertex near the circle not meeting it, refused
    /// below the feature size (the audit of tolerance semantics, 2026-12-10).
    fn onCircle(self: *const Overlay, arc: Arc, p: Vec2) Error!bool {
        return self.touch(offCircle(arc, p), @max(magnitude2(p), circleReach(arc)));
    }

    /// The crossing of two line segments inside both (an end on the other is a cut of its
    /// own; collinear ones overlap along their ends, which are cuts too). Coincidence
    /// first (D16): an end within the zone of the other segment's line is on it, a
    /// T-junction or an overlap for `cutAt`, never a crossing, whichever side the exact
    /// turn puts it: a crossing computed from two near-zero turns could land anywhere
    /// along the segment. The crossing is built from the segments in one order, whichever
    /// was given first and whichever way each runs (`canonicalPair`): built from the first
    /// edge's ends as given, its bits were the input order's, and so was any decision at
    /// the band of a vertex built from it (the audit of 2026-12-14, K4). It is placed along the
    /// shorter of the two, by its ends' turns about the longer (`crossedAt`): along the longer the
    /// turns, rounded at the square of its length and divided by the shorter's, were as far off
    /// again as it is longer, and a side 2e5 long cut by one 2 long had its corner 1e-7 aside
    /// (find lp's far lines).
    fn lineLine(self: *const Overlay, gi: Given, gj: Given) Error!Found {
        const ends = canonicalPair(.{ self.point(gi.a), self.point(gi.b) }, .{ self.point(gj.a), self.point(gj.b) });
        const a = ends[0][0];
        const b = ends[0][1];
        const c = ends[1][0];
        const d = ends[1][1];
        // An end on the other's line decides, whatever another end's measure is at; an
        // end at the zone of it to rounding only where the turns put a crossing
        var at_tolerance = false;
        for ([_][3]Vec2{ .{ a, b, c }, .{ a, b, d }, .{ c, d, a }, .{ c, d, b } }) |end| {
            if (self.onLine(end[0], end[1], end[2])) |on| {
                if (on) return .{};
            } else |e| switch (e) {
                error.AtTolerance => at_tolerance = true,
                else => return e,
            }
        }
        const abc = predicates.orient2d(a, b, c);
        const abd = predicates.orient2d(a, b, d);
        const cda = predicates.orient2d(c, d, a);
        const cdb = predicates.orient2d(c, d, b);
        if ((abc > 0) == (abd > 0) or (cda > 0) == (cdb > 0)) return .{};
        if (at_tolerance) return error.AtTolerance;
        var found: Found = .{};
        const first_shorter = vec.distance2(a, b) <= vec.distance2(c, d);
        found.add(if (first_shorter) crossedAt(.{ a, b }, .{ cda, cdb }) else crossedAt(.{ c, d }, .{ abc, abd }));
        return found;
    }

    /// The crossings of a line segment and an arc, inside both: whether the line crosses
    /// the circle, by the exact predicates (D26), and where each root lies along the
    /// segment; whether a crossing or a miss is a touch, `contact`'s, as for two circles
    /// (`arcArc`): a line missing the circle by no more than the zone (D16), or crossing it
    /// by no more than its rounding, touches it at one point, midway between the foot of
    /// the centre's perpendicular and the circle; whether a point is on the arc, by the
    /// chord. Crossing by a rounding was two crossings: a triangle's side tangent to the
    /// unit circle, turned π/6, mirrored and 3e5 out, crossed it at two points 1.08e-5 apart
    /// where a gap as small, and every other frame, gave one touch (Leo 2026-12-15). The
    /// point itself is a construction, welded by the caller.
    fn lineArc(self: *const Overlay, line: Given, arc_edge: Given) Error!Found {
        const arc = arc_edge.arc.?;
        // From the line's lesser end by x then y, whichever way it runs (K4, `lineLine`)
        const ends = canonicalEnds(.{ self.point(line.a), self.point(line.b) });
        const a = ends[0];
        const b = ends[1];
        const d = vec.sub2(b, a);
        const s = vec.dot2(vec.sub2(arc.c, a), d) / vec.dot2(d, d);
        const meeting = LineCircle.of(a, b, arc.c, arc.r);
        const off = meeting.off;
        const scale = @max(magnitude2(a), magnitude2(b), circleReach(arc));
        const crossing = predicates.lineCircleDiscriminant(a, b, arc.c, arc.r) > 0;
        switch (try self.contact(crossing, if (crossing) arc.r - off else off - arc.r, scale)) {
            .apart => return .{},
            .touch => {
                // Midway between the perpendicular's foot and the circle
                const p = vec.addScaled2(arc.c, vec.sub2(meeting.foot, arc.c), (off + arc.r) / (2 * off));
                if (s <= 0 or s >= 1 or !self.onGivenArc(arc_edge, p)) return .{};
                return .touchAt(p);
            },
            .crossing => {},
        }
        const crossings = circleCrossings(ends, arc);
        var found: Found = .{};
        for (crossings.points()) |p| {
            if (self.onGivenArc(arc_edge, p)) found.add(p);
        }
        return found;
    }

    /// The crossings of two arcs inside both (cocircular arcs overlap along their ends).
    /// Two circles about centres within the zone of each other may cross too: the inputs'
    /// are welded to one, but an arc a lens merge redrew (`mergeLenses`) is on a circle of
    /// its own, and taken for the other's by its centre alone, it crossed it unseen, the map
    /// not planar. How the circles lie is the exact sign on their centres and radii (D26,
    /// `predicates.circlePair`). Crossing, the two points (`CircleMeeting.crossings`; two
    /// within the zone of each other are one, welded). Whether a crossing or a miss is a touch is
    /// `contact`'s, as for a line (`lineArc`): missing each other by no more than the zone,
    /// outside (`d − (r₁ + r₂)`) or inside (`|r₁ − r₂| − d`), or crossing by no more than
    /// their rounding (those gaps below 0, the nearer taken), one point, coincidence first
    /// (D16, Leo 2026-11-16), on the line of the centres midway
    /// between their nearest points (`touch`), never the radical line's foot, which near
    /// an inner touch moves by the gap times `(r₁ + r₂)/d` (a pair missing by less than
    /// the zone took a touch point on neither circle). The exact sign alone (2026-11-14)
    /// left a touch to the rounding of the radii: two circles on the grid touching inside,
    /// of radii √11.25 and √0.3125, came out nested by 1e-16, no vertex was made where
    /// they touch, and a sheet's face touched itself there (the nightly, 2026-11-16, run
    /// 43773180777). Crossing by a rounding was two crossings: a unit circle and
    /// one of radius 0.4 touching it inside, turned 3.665 rad, mirrored and 3e5 out,
    /// crossed by a rounding at two points 1.24e-5 apart where every other frame gave one
    /// touch (the review of 2026-12-15, its case E; find jw's mechanism, a sheet's two
    /// circles touching at its vertex far out). Each point is built from the two circles
    /// alike whichever comes first
    /// (`meetingOfCircles`), so every pair of arcs of the same two circles asks its
    /// exact questions (`onGivenArc`) of the same point.
    fn arcArc(self: *const Overlay, gi: Given, gj: Given) Error!Found {
        const ai = gi.arc.?;
        const aj = gj.arc.?;
        const meeting = meetingOfCircles(ai, aj);
        const dist = meeting.dist;
        const pair = predicates.circlePair(ai.c, ai.r, aj.c, aj.r);
        const scale = @max(circleReach(ai), circleReach(aj));
        const crossing = pair == .crossing;
        // About one centre, one circle, whose arcs overlap along their ends, or one round the other
        if (roundOneCentre(ai, aj, self.tol.zone, self.source_size)) return .{};
        // Missing, the gap outside or inside; crossing, the nearer depth, outside or
        // inside: the exact sign read on centres and radii already rounded
        const outside_depth = (ai.r + aj.r) - dist;
        const inside_depth = dist - @abs(ai.r - aj.r);
        const outside = if (crossing) outside_depth <= inside_depth else pair == .apart or pair == .touching_outside;
        const gap = if (crossing) @min(outside_depth, inside_depth) else if (outside) -outside_depth else -inside_depth;
        switch (try self.contact(crossing, gap, scale)) {
            .apart => return .{},
            .touch => {
                // On the line of the centres, the point midway between the nearest points
                const p = if (outside) meeting.touchOutside() else meeting.touchInside();
                if (!self.onGivenArc(gi, p) or !self.onGivenArc(gj, p)) return .{};
                return .touchAt(p);
            },
            .crossing => {},
        }
        // Crossing by more is two crossings, however near (a lens thinner than the zone
        // between them merged, `mergeLenses`)
        var found: Found = .{};
        for (meeting.crossings()) |p| {
            if (!self.onGivenArc(gi, p) or !self.onGivenArc(gj, p)) continue;
            found.add(p);
        }
        return found;
    }

    /// How a curve and a circle meet (`Contact`): the one decision of touch or crossing,
    /// for a line (`lineArc`) and a circle (`arcArc`) alike. Whether they cross is the
    /// exact sign (D26); `gap` is how far they miss each other where they do not cross,
    /// else how deep the nearer crossing is. Missing by no more than the zone is a touch
    /// (D16, at it to rounding refused, `touch`); crossing by no more than the rounding of
    /// the coordinates (D27's band at `scale`, `sizeAt`) is a touch too: the exact sign
    /// read on coordinates already rounded, one side of a touch or the other by the frame.
    /// The band, never the zone: a crossing 1e-7 deep is two crossings, and the lens
    /// between them, thinner than the zone, is merged (`mergeLenses`). Decided by each
    /// meeting alone, a line tangent to a circle crossed it at two points 1.08e-5 apart in
    /// one frame where it touched in the others, as two circles touching had (Leo
    /// 2026-12-15).
    fn contact(self: *const Overlay, crossing: bool, gap: f64, scale: f64) Error!Contact {
        if (!crossing) return if (try self.touch(gap, scale)) .touch else .apart;
        if (gap <= canonical.Comparison.distance(gap, 0, self.sizeAt(scale)).band) return .touch;
        return .crossing;
    }

    /// Whether two curves `gap` apart (signed, either way) touch: within the zone (D16), at
    /// it to rounding of coordinates of size `scale` (`sizeAt`) refused (D27, `AtTolerance`).
    fn touch(self: *const Overlay, gap: f64, scale: f64) Error!bool {
        return switch (canonical.verdict(&.{canonical.Comparison.distance(@abs(gap), self.tol.zone, self.sizeAt(scale))})) {
            .same => true,
            .apart => false,
            .at_tolerance => error.AtTolerance,
        };
    }

    /// Whether `p`, a point of given arc `g`'s circle, is on the arc: strictly inside it
    /// (`onArcStrictly`), or on the radius through a smooth end (`Joint`), which is no end
    /// of the curve: there the arc goes on as the next, and a meeting there is theirs.
    fn onGivenArc(self: *const Overlay, g: Given, p: Vec2) bool {
        return self.onArcBetween(.{ .v = g.a, .at = g.at_a }, .{ .v = g.b, .at = g.at_b }, g.arc.?, p);
    }

    /// `onGivenArc` of the arc from end `a` to end `b` about `arc`'s circle.
    fn onArcBetween(self: *const Overlay, a: Stop, b: Stop, arc: Arc, p: Vec2) bool {
        if (onArcStrictly(self.placeOf(a.v, a.at), self.placeOf(b.v, b.at), arc, p)) return true;
        for ([2]u32{ a.v, b.v }) |v| {
            if (self.joints.items[v] == .smooth and oneRay(self.point(v), p, arc.c)) return true;
        }
        return false;
    }

    /// A piece of a given edge between two vertices, as an arrangement edge: the one
    /// already there between them on the same curve, or a new one; the input's
    /// contribution recorded with its direction relative to the edge's.
    fn piece(self: *Overlay, merged: *std.AutoHashMapUnmanaged(EdgeKey, u32), g: Given, from: Stop, to: Stop) Error!void {
        // The edge's own direction is from the lesser vertex; an arc turned about keeps
        // its circle and reverses its sense
        const forward = from.v < to.v;
        const start = if (forward) from else to;
        const end = if (forward) to else from;
        const a = start.v;
        const b = end.v;
        // An arc cut at a crossing past its end's foot has the piece between the two, the
        // other way round by their feet, its chord
        const placed = start.at != AT_VERTEX or end.at != AT_VERTEX;
        const p = self.placeOf(from.v, from.at);
        const q = self.placeOf(to.v, to.at);
        const back = placed and turnsBack(p, q, self.point(from.v), self.point(to.v), g.arc.?);
        if (back and halfTurnsTo(p, q, g.arc.?, pieceSize(p, q, g.arc, self.source_size)) == .over) return error.NotPlanar;
        // A piece keeps its given edge's curve, however short it is (D28's rule in the
        // plane): an arc piece within the zone of its chord is still an arc of its circle,
        // and one edge with a line between its ends only where there is such a line
        // (`mergeLenses`)
        // A piece of an arc between two vertices on one ray from its centre, the zone
        // either side of the circle at most, has no turn: it is its chord. As an arc its
        // ends on one ray read as a whole turn (`arcSpan`), and a circle cut twice where a
        // line tangent to another circle crossed it, the two cuts on the ray through the
        // crossing exactly once moved, was cut again at every vertex of the circle, its
        // faces taking in the disc (the overlay's moved arrangement on 9015ab26, dz)
        const arc: ?Arc = if (g.arc) |given_arc| (if (back or oneRay(self.point(a), self.point(b), given_arc.c)) null else .{ .c = given_arc.c, .r = given_arc.r, .ccw = if (forward) given_arc.ccw else !given_arc.ccw }) else null;
        const key = EdgeKey{ .a = a, .b = b, .arc = if (arc) |piece_arc| arcKey(piece_arc) else 0 };
        try merged.ensureUnusedCapacity(self.allocator, 1);
        const entry = merged.getOrPutAssumeCapacity(key);
        if (!entry.found_existing) {
            if (self.edges.items.len >= std.math.maxInt(u32) / 2) return error.TooMany;
            entry.value_ptr.* = @intCast(self.edges.items.len);
            try self.edges.append(self.allocator, .{ .a = a, .b = b, .arc = arc });
        }
        if (placed and arc != null) {
            const e = &self.edges.items[entry.value_ptr.*];
            if (e.at_a == AT_VERTEX) e.at_a = start.at;
            if (e.at_b == AT_VERTEX) e.at_b = end.at;
        }
        try self.contributions.append(self.allocator, .{ .edge = entry.value_ptr.*, .input = g.input, .along = forward });
    }

    /// Edges between the same two vertices that lie within the zone of each other are one
    /// edge: the lens between them is thinner than the zone, its area at the rounding level
    /// and of either sign, and no region. Two arcs over one chord, minor or major, are furthest
    /// apart at its middle, by the difference of their bulges across it, and an arc is as far
    /// from the line between its ends as its own bulge. The line, where there
    /// is one (`merged` has it), keeps its curve and takes the arcs' contributions; else the
    /// first arc keeps its own (the fuzzer, 2026-11-13: two internally tangent circles, a
    /// line crossing both where they are within the zone, both cut at the one vertex its
    /// crossings welded to, and the lens between them made V − E + F wrong).
    ///
    /// An arc with no such edge beside it keeps its circle, however near its chord it
    /// lies: taken for its chord, as every such piece was, it left its circle's tangent by
    /// half its angle, `√(2·zone/r)` at the most, and an offset's join at its end, which
    /// goes by the tangent, moved by that times the offset (the nightly of 2026-11-20, bm:
    /// an arc ending 0.0012 rad short of the point its sweeps met at, to +x of its centre
    /// where the sheet's own arc was split, D7; the piece between a line, a bevel beside it
    /// 9e-4 off at 1.5, the area 82.93347 in place and 82.93419 turned).
    ///
    /// Returns how many edges were redrawn (`lensKeeper`): on another member's circle, between
    /// vertices it was not asked between, or the line. The pass asked its crossings of the edges
    /// before, so the caller asks again; a
    /// merge onto a curve the pass had leaves nothing unasked. Every such merge leaves
    /// fewer curves than it found, so passes that only redraw end. Passes that cut and
    /// redraw by turns need not: three vertices each about the zone from the next, an arc
    /// redrawn between two of them passing the third, are refused at `MAX_CUT_PASSES`.
    fn mergeLenses(self: *Overlay, merged: *const std.AutoHashMapUnmanaged(EdgeKey, u32)) Error!usize {
        const allocator = self.allocator;
        const n = self.edges.items.len;
        // The arc edges by their ends
        const by_ends = try allocator.alloc(u32, n);
        defer allocator.free(by_ends);
        var m: usize = 0;
        for (self.edges.items, 0..) |e, i| {
            if (e.arc == null) continue;
            by_ends[m] = @intCast(i);
            m += 1;
        }
        const ByEnds = struct {
            edges: []const Edge,
            fn lessThan(edges: []const Edge, x: u32, y: u32) bool {
                const ex = edges[x];
                const ey = edges[y];
                if (ex.a != ey.a) return ex.a < ey.a;
                if (ex.b != ey.b) return ex.b < ey.b;
                return x < y;
            }
        };
        std.mem.sort(u32, by_ends[0..m], self.edges.items, ByEnds.lessThan);
        // Each edge the one it merges into, itself when it stays
        const into = try allocator.alloc(u32, n);
        defer allocator.free(into);
        for (into, 0..) |*x, i| x.* = @intCast(i);
        var merges: usize = 0;
        var redrawn: usize = 0;
        // Each group decided on its own, in its vertices' order: their refusals gathered,
        // the first by `Code.outranks` reported (`Refused`)
        var refused: Refused = .{};
        var start: usize = 0;
        while (start < m) {
            var end = start + 1;
            const first = self.edges.items[by_ends[start]];
            while (end < m and self.edges.items[by_ends[end]].a == first.a and self.edges.items[by_ends[end]].b == first.b) end += 1;
            defer start = end;
            if (end - start == 1 and merged.get(.{ .a = first.a, .b = first.b, .arc = 0 }) == null) continue;
            // The group's edges, the line first where there is one, joined by within the zone of
            // each other into components; each component one edge: the line where it is within
            // the zone of every other, else one arc for them all, each bowing within the zone of
            // as far as it does (`lensKeeper`). Within the zone is not transitive: the first arc
            // absorbing those within the zone of it left what was not, so which absorbed which
            // followed their order (three arcs over one chord, each 0.95 zones from the next: a
            // lens and the region over the middle arc intersected to a face lens first and to
            // nothing the other way round, audit 2026-12-04, B4); a component not within the
            // zone of one edge has none for them, and is refused, as the paves refuse such a
            // merge. The first arc kept, whichever came first decided the circle every later
            // decision reads (D26; the audit of 2026-12-07, W3, as `weldCircles`)
            var group: std.ArrayList(u32) = .empty;
            defer group.deinit(allocator);
            const line_first = merged.get(.{ .a = first.a, .b = first.b, .arc = 0 }) != null;
            if (merged.get(.{ .a = first.a, .b = first.b, .arc = 0 })) |line| try group.append(allocator, line);
            try group.appendSlice(allocator, by_ends[start..end]);
            const root = try allocator.alloc(u32, group.items.len);
            defer allocator.free(root);
            for (root, 0..) |*r, k| r.* = @intCast(k);
            // A pair the zone apart to rounding refused where the components hang on it,
            // as the welder refuses such a pair of points
            var at_band: std.ArrayList([2]u32) = .empty;
            defer at_band.deinit(allocator);
            for (group.items, 0..) |x, k| {
                for (group.items[k + 1 ..], k + 1..) |y, l| {
                    switch (self.withinZone(self.edges.items[x], self.edges.items[y])) {
                        .same => {},
                        .apart => continue,
                        .at_tolerance => {
                            try at_band.append(allocator, .{ @intCast(k), @intCast(l) });
                            continue;
                        },
                    }
                    union_find.unite(root, @intCast(k), @intCast(l));
                }
            }
            var at_band_apart = false;
            for (at_band.items) |pair| at_band_apart = at_band_apart or union_find.rootOf(root, pair[0]) != union_find.rootOf(root, pair[1]);
            if (at_band_apart) {
                try refused.caught(error.AtTolerance);
                continue;
            }
            for (group.items, 0..) |_, k| {
                if (union_find.rootOf(root, @intCast(k)) != k) continue;
                var size: usize = 0;
                for (0..group.items.len) |o| size += @intFromBool(union_find.rootOf(root, @intCast(o)) == k);
                if (size == 1) continue;
                const keep = self.lensKeeper(group.items, root, @intCast(k), line_first) catch |err| {
                    try refused.caught(err);
                    continue;
                };
                const keeper = keep.edge;
                redrawn += @intFromBool(keep.redrawn);
                for (group.items, 0..) |y, o| {
                    if (y == keeper or union_find.rootOf(root, @intCast(o)) != k) continue;
                    into[y] = keeper;
                    merges += 1;
                }
            }
        }
        try refused.settle();
        if (merges == 0) return 0;
        // The edges kept, renumbered, and every contribution moved onto its edge's
        const index = try allocator.alloc(u32, n);
        defer allocator.free(index);
        var kept: u32 = 0;
        for (self.edges.items, 0..) |e, i| {
            if (into[i] != i) continue;
            index[i] = kept;
            self.edges.items[kept] = e;
            kept += 1;
        }
        for (self.contributions.items) |*c| c.edge = index[into[c.edge]];
        self.edges.shrinkRetainingCapacity(kept);
        return redrawn;
    }

    /// The edge a lens group's component merges into (`lensKeeper`), and whether its
    /// curve is another than it had.
    const Keeper = struct { edge: u32, redrawn: bool = false };

    /// The edge component `k` of a lens group (`group`, its line first when `line_first`)
    /// merges into: the line, where it is within the zone of every other; else the
    /// component's first edge on one member's own circle, where every member is within the
    /// zone of it (`keptCircle`), else on the member's of the middle bulge (`middleMember`);
    /// every member's bulge within the zone of its, else refused (`NotTransitive`). Always a
    /// circle a member has: the arc of their mean bulge was one no decision before had seen, and
    /// the sheet changed or was refused when it was given to the next step (the audit of
    /// 2026-12-30).
    fn lensKeeper(self: *Overlay, group: []const u32, root: []u32, k: u32, line_first: bool) Error!Keeper {
        const first = self.edges.items[group[k]];
        const pa = self.point(first.a);
        const pb = self.point(first.b);
        if (self.goesRound(group, root, k)) return error.NotTransitive;
        if (line_first and k == 0) {
            // Within the zone of every other, one clearly past it whatever the rest read;
            // else one at it to rounding refused (D27)
            var holds: canonical.Verdict = .same;
            for (group[1..], 1..) |y, o| {
                if (union_find.rootOf(root, @intCast(o)) != k) continue;
                holds = canonical.both(holds, self.withinZone(self.edges.items[group[0]], self.edges.items[y]));
            }
            switch (holds) {
                .same => return .{ .edge = group[0] },
                .apart => {},
                .at_tolerance => return error.AtTolerance,
            }
        }
        var bulges: std.ArrayList(f64) = .empty;
        defer bulges.deinit(self.allocator);
        for (group, 0..) |y, o| {
            if (union_find.rootOf(root, @intCast(o)) != k) continue;
            try bulges.append(self.allocator, bulge(pa, pb, self.edges.items[y].arc));
        }
        std.mem.sort(f64, bulges.items, {}, std.sort.asc(f64));
        const size = self.lensSize(first, first);
        const kept = try self.keptCircle(group, root, k) orelse self.middleMember(group, root, k, bulges.items);
        // The arc, or the line where that is nearer than any circle stored for the arc
        const drawn: ?Arc = if (kept) |arc| (if (bowsPastRounding(bulge(pa, pb, arc), arc.r)) arc else null) else null;
        switch (self.withinBulge(bulges.items, bulge(pa, pb, drawn), size)) {
            .same => {},
            .apart => return error.NotTransitive,
            .at_tolerance => return error.AtTolerance,
        }
        const keeper = group[k];
        self.edges.items[keeper].arc = drawn;
        // From one vertex to the other, by their feet on it
        self.edges.items[keeper].at_a = AT_VERTEX;
        self.edges.items[keeper].at_b = AT_VERTEX;
        return .{ .edge = keeper, .redrawn = true };
    }

    /// The member's circle whose bulge is nearest the middle of the component's least and greatest;
    /// none, the line, where that middle is no bulge: two that bow alike to the two sides are each
    /// other's mirror image, and either would be a frame's choice.
    fn middleMember(self: *const Overlay, group: []const u32, root: []u32, k: u32, bulges: []const f64) ?Arc {
        const pa = self.point(self.edges.items[group[k]].a);
        const pb = self.point(self.edges.items[group[k]].b);
        const middle = (bulges[0] + bulges[bulges.len - 1]) / 2;
        if (canonical.tieToRounding(self.tol, middle, 0)) return null;
        var best: ?Candidate = null;
        for (group, 0..) |y, o| {
            if (union_find.rootOf(root, @intCast(o)) != k) continue;
            const arc = self.edges.items[y].arc orelse continue;
            const s = bulge(pa, pb, arc);
            const x: Candidate = .{ .arc = arc, .off = @abs(s - middle), .bow = @abs(s) };
            if (best == null or x.before(best.?, self.tol)) best = x;
        }
        return if (best) |x| x.arc else null;
    }

    /// Whether component `k` of a lens group holds both arcs of one circle between its two
    /// vertices, the one and the other way round. They are no one curve, whatever lies between
    /// them within the zone of each: a circle the map holds is over the zone across
    /// (`Anchors.circle` took the others for points), and merged it would be nothing.
    fn goesRound(self: *const Overlay, group: []const u32, root: []u32, k: u32) bool {
        for (group, 0..) |x, i| {
            const arc = self.edges.items[x].arc orelse continue;
            if (union_find.rootOf(root, @intCast(i)) != k) continue;
            for (group[i + 1 ..], i + 1..) |y, j| {
                const other = self.edges.items[y].arc orelse continue;
                if (std.mem.eql(u64, &circleBits(arc), &circleBits(other)) and union_find.rootOf(root, @intCast(j)) == k) return true;
            }
        }
        return false;
    }

    /// Whether every one of `bulges` is within the zone of `s`, one clearly past it whatever
    /// the rest read, measured at `size`.
    fn withinBulge(self: *const Overlay, bulges: []const f64, s: f64, size: f64) canonical.Verdict {
        var holds: canonical.Verdict = .same;
        for (bulges) |x| holds = canonical.both(holds, canonical.verdict(&.{canonical.Comparison.distance(@abs(x - s), self.tol.zone, size)}));
        return holds;
    }

    /// Whether an arc bowing `s` on a circle of radius `r` bows by more than the circle
    /// rounds: not, the line is nearer to it than any circle stored for it. By the radius, not
    /// by where the circle lies, so the same wherever the sketch does. A piece a zone long,
    /// its ends welded off its circle on its two sides, has them at one place round it and
    /// bows by 1e-15 zones: the mean of two was a circle of radius 1e9, all measured against
    /// it rounding by nearly the zone, and two sheets over one chord of 1.3, their tops 3.3
    /// zones apart, had no union (find mb's lenses).
    fn bowsPastRounding(s: f64, r: f64) bool {
        return @abs(s) > canonical.roundingAt(r);
    }

    /// The circle component `k` of a lens group is kept on (`lensKeeper`): its member's
    /// nearest their mean, centre and radius together, of two as near, as two alone always
    /// are, the one `Candidate.before` says. A member's own bits, as the welding left them
    /// (`weldCircles`): so every piece the same curves part into lies on their circles, and
    /// the map has none the welding did not see. Drawn through its two vertices by the mean
    /// bulge, each piece of three copies of one rounding had a circle of its own, radii 0.4
    /// zones apart, and the sheet was refused by the next step given it: circles within the
    /// zone of each other, and not all of one (the review of 2026-12-26). On the members'
    /// mean circle the pieces of one group of copies agreed, and those of a chain of them did
    /// not: the round joins of an offset, each a zone from the next, met in pairs, the pairs'
    /// means half as far apart, and 84 offsets of the body oracle were refused by the next
    /// step.
    ///
    /// Null where there is none: a member a line, two turning opposite ways, or the kept one
    /// not within the zone of both vertices and of every member, at the vertices and as far
    /// as they bow between them. Within the zone of their mean bulge alone (`lensKeeper`),
    /// one was 1.4 zones from the arc it was kept on. At the zone to rounding there is none
    /// either, and nothing is refused here.
    fn keptCircle(self: *Overlay, group: []const u32, root: []u32, k: u32) Error!?Arc {
        const allocator = self.allocator;
        const first = self.edges.items[group[k]];
        const pa = self.point(first.a);
        const pb = self.point(first.b);
        var circles: std.ArrayList(Arc) = .empty;
        defer circles.deinit(allocator);
        for (group, 0..) |y, o| {
            if (union_find.rootOf(root, @intCast(o)) != k) continue;
            const arc = self.edges.items[y].arc orelse return null;
            if (circles.items.len > 0 and arc.ccw != circles.items[0].ccw) return null;
            try circles.append(allocator, arc);
        }
        // Summed and asked in one order, whichever piece asks
        const BySize = struct {
            fn lessThan(_: void, x: Arc, y: Arc) bool {
                if (x.r != y.r) return x.r < y.r;
                if (x.c[0] != y.c[0]) return x.c[0] < y.c[0];
                return x.c[1] < y.c[1];
            }
        };
        std.mem.sort(Arc, circles.items, {}, BySize.lessThan);
        var c: Vec2 = .{ 0, 0 };
        var r: f64 = 0;
        for (circles.items) |arc| {
            c = vec.add2(c, arc.c);
            r += arc.r;
        }
        const each = 1 / @as(f64, @floatFromInt(circles.items.len));
        c = vec.scale2(c, each);
        r *= each;
        var kept: ?Candidate = null;
        for (circles.items) |arc| {
            const x: Candidate = .{ .arc = arc, .off = vec.distance2(arc.c, c) + @abs(arc.r - r), .bow = @abs(bulge(pa, pb, arc)) };
            if (kept == null or x.before(kept.?, self.tol)) kept = x;
        }
        const own = kept.?;
        var holds: canonical.Verdict = .same;
        for (circles.items) |arc| holds = canonical.both(holds, self.withinAt(own.bow - @abs(bulge(pa, pb, arc)), arc, pa));
        for ([2]Vec2{ pa, pb }) |p| {
            const off = vec.distance2(p, own.arc.c) - own.arc.r;
            holds = canonical.both(holds, self.withinAt(off, own.arc, p));
            for (circles.items) |arc| holds = canonical.both(holds, self.withinAt(off - (vec.distance2(p, arc.c) - arc.r), arc, p));
        }
        return if (holds == .same) own.arc else null;
    }

    /// A member's circle as the one a lens group may be kept on (`keptCircle`): how far it is
    /// from their mean, and how far its arc bows from the chord.
    const Candidate = struct {
        arc: Arc,
        off: f64,
        bow: f64,

        /// Whether it is kept before `y`: the nearer the mean, of two as near the smaller, of
        /// two of one radius the one bowing farther out, the first two asked to rounding
        /// (`canonical.tieToRounding`), so no frame picks. The size before the bow, so the
        /// pieces two circles part into on either side of where they cross are on one. Two
        /// that bow alike as well are each other's mirror image in the chord's middle, and
        /// rounding picks: there is no more to tell them by.
        fn before(x: Candidate, y: Candidate, tol: Tolerance) bool {
            if (!canonical.tieToRounding(tol, x.off, y.off)) return x.off < y.off;
            if (!canonical.tieToRounding(tol, x.arc.r, y.arc.r)) return x.arc.r < y.arc.r;
            return x.bow > y.bow;
        }
    };

    /// Whether a length `d` measured from `arc`'s circle at `p` is within the zone.
    fn withinAt(self: *const Overlay, d: f64, arc: Arc, p: Vec2) canonical.Verdict {
        const size = self.sizeAt(@max(circleReach(arc), magnitude2(p)));
        return canonical.verdict(&.{canonical.Comparison.distance(@abs(d), self.tol.zone, size)});
    }

    /// Whether two edges between the same vertices lie within the zone of each other: each
    /// a line or an arc, their bulges across the chord (signed by the side they bow to) the
    /// zone apart at most; the zone apart to rounding `at_tolerance` (D27), at the
    /// band of the ends' and the circles' size (`lensSize`). By the plain comparison a
    /// square's top and a unit disc's bottom dipping the zone below it, between the two
    /// points where the disc crosses it, were one edge in place, the difference the whole
    /// square, and two moved 3e5 out, a lens of 6e-8 taken from it (the audit of tolerance
    /// semantics, 2026-12-10).
    fn withinZone(self: *const Overlay, x: Edge, y: Edge) canonical.Verdict {
        return oneToZone(self.point(x.a), self.point(x.b), x.arc, y.arc, self.tol.zone, self.lensSize(x, y));
    }

    /// The size two edges between the same vertices are measured at (`withinZone`): their
    /// ends' and each arc's circle's, whose bulge rounds at the circle's size.
    fn lensSize(self: *const Overlay, x: Edge, y: Edge) f64 {
        var size = @max(magnitude2(self.point(x.a)), magnitude2(self.point(x.b)));
        for ([2]?Arc{ x.arc, y.arc }) |arc| if (arc) |c| {
            size = @max(size, circleReach(c));
        };
        return self.sizeAt(size);
    }

    /// How far a line or an arc from `a` to `b` bows from its chord, positive to the chord's
    /// left: nothing for a line, up to the whole circle's width for an arc. An arc's is that of
    /// its own run, between its ends' feet on its circle: `r·(1 − cos(turn/2))`, by the
    /// directions of the ends from the centre and by no angle. It is one smooth measure of the
    /// turn, a half turn no different from any other: that is told exactly (`halfTurnsOf`), but
    /// only to take the cosine's sign, where it is nothing. An arc past the half had no bow and
    /// was apart from every other curve: two caps of half a turn, the one read as less by its
    /// ends' last bits and the other as more, were one curve in one frame and two in another,
    /// made or refused, up to 3 zones times the radius apart in area, and native and wasm
    /// disagreed (find oh). Two arcs over one chord are nowhere farther apart than their bows
    /// differ, past the half too: between their middles and their ends every point of the one
    /// is nearer the other.
    /// The welding moves both ends off the circle, the chord with them, and that says nothing
    /// of the arc's shape. Taken from half the welded ends' distance as though they lay on the
    /// circle, `r − √(r² − half²)`, near a half turn it hung on the ends' last bit: radius 2.5
    /// zones, a turn of 3.0, ends 0.8 zones inside, 0.66 zones for 2.32, and an arc of nearly
    /// half a circle was read as its chord (find mb). Taken from the centre's distance to the
    /// chord, the ends' own places come in: a shallow piece a zone or two long, its ends 0.98
    /// zones inside, bowed over a zone and was read on its circle, whose middle was under a
    /// zone from the vertex, where that circle's points say nothing of the way it leaves.
    ///
    /// An arc bowing over the zone by this measure has its middle farther than the zone from
    /// its vertex, wherever the welding put that: `o` off the circle, it stands
    /// `√(o² + 2·(r + o)·bow)` away, over `√(1 + (1 + o)²)` zones where `o` is over −1 zone,
    /// and over `|o|` where it is not. So an arc read on its circle is always read past
    /// what the welding moved.
    fn bulge(a: Vec2, b: Vec2, curve: ?Arc) f64 {
        const arc = curve orelse return 0;
        const bow = switch (halfTurnsOf(a, b, arc)) {
            .under => under: {
                const sine = halfTurnSine(a, b, arc);
                break :under arc.r * sine * sine / (1 + halfTurnCosine(a, b, arc));
            },
            .half => arc.r,
            .over => arc.r * (1 + halfTurnCosine(a, b, arc)),
            .whole => 2 * arc.r,
        };
        // An arc bows to the side it runs round from: to the right of its chord when it runs
        // counter-clockwise
        return if (arc.ccw) -bow else bow;
    }

    /// An arc's identity for merging: its circle as bits (welded in `addEdge`, so arcs
    /// cocircular within the zone have the same bits) and which way round it runs in the
    /// edge's own direction (the two halves of a circle share their ends and their
    /// circle, and are two arcs).
    fn givenKey(g: Given) GivenKey {
        const forward = g.a < g.b;
        const a = if (forward) g.a else g.b;
        const b = if (forward) g.b else g.a;
        const arc = g.arc orelse return .{ .a = a, .b = b, .cx = 0, .cy = 0, .r = 0, .kind = 0 };
        const ccw = if (forward) arc.ccw else !arc.ccw;
        return .{ .a = a, .b = b, .cx = @bitCast(arc.c[0]), .cy = @bitCast(arc.c[1]), .r = @bitCast(arc.r), .kind = if (ccw) 1 else 2 };
    }

    fn arcKey(arc: Arc) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(std.mem.asBytes(&arc.c));
        h.update(std.mem.asBytes(&arc.r));
        h.update(std.mem.asBytes(&arc.ccw));
        return h.final() | 1;
    }

    // --- the order about each vertex ---

    /// The half-edges leaving each vertex in counter-clockwise order (`sortAbout`): by the
    /// directions to their samples a reach along them (`leaving`), as `orderAbout` reads
    /// each two, by the exact predicate on the sample points or, where that is within the
    /// samples' rounding, by their bend. Two lines a fraction of a degree apart have their
    /// definite order (as near-tangent by an angle tolerance they had none, and the sort
    /// put them anyhow). No angle is ever computed and no axis read, so no direction has
    /// a seam to fall across. Each vertex's list starts where `sortAbout` starts it; every
    /// reader reads it cyclically (`clockwiseOfTwin`, `nextOnBoundary`, the nesting's
    /// `orderAtSharedVertex` by the slots' identity alone).
    fn order(self: *Overlay) Error!void {
        const allocator = self.allocator;
        const n_vertices = self.points.items.len;
        const n_halves = 2 * self.edges.items.len;
        try self.out_start.resize(allocator, n_vertices + 1);
        @memset(self.out_start.items, 0);
        for (0..n_halves) |h| self.out_start.items[self.origin(@intCast(h)) + 1] += 1;
        for (1..n_vertices + 1) |v| self.out_start.items[v] += self.out_start.items[v - 1];
        try self.out.resize(allocator, n_halves);
        const fill = try allocator.alloc(u32, n_vertices);
        defer allocator.free(fill);
        @memset(fill, 0);
        for (0..n_halves) |h| {
            const v = self.origin(@intCast(h));
            self.out.items[self.out_start.items[v] + fill[v]] = @intCast(h);
            fill[v] += 1;
        }
        try self.slot.resize(allocator, n_halves);
        var ls: std.ArrayList(Leaving) = .empty;
        defer ls.deinit(allocator);
        var places: std.ArrayList(u32) = .empty;
        defer places.deinit(allocator);
        var sorted: std.ArrayList(u32) = .empty;
        defer sorted.deinit(allocator);
        for (0..n_vertices) |v| {
            if (self.out_start.items[v + 1] - self.out_start.items[v] > MAX_DEGREE) return error.TooMany;
            const halves = self.out.items[self.out_start.items[v]..self.out_start.items[v + 1]];
            // Two curves are one cyclic order whatever they read (`sortAbout`)
            if (halves.len <= 2) {
                for (halves, 0..) |h, k| self.slot.items[h] = @intCast(k);
                continue;
            }
            try ls.resize(allocator, halves.len);
            try places.resize(allocator, halves.len);
            try sorted.resize(allocator, halves.len);
            for (halves, ls.items) |h, *l| l.* = self.leavingOf(h);
            try sortAbout(allocator, self.point(@intCast(v)), ls.items, places.items);
            for (places.items, sorted.items) |k, *h| h.* = halves[k];
            @memcpy(halves, sorted.items);
            for (halves, 0..) |h, k| self.slot.items[h] = @intCast(k);
        }
    }

    /// The half-edge as the order about its origin reads it (`leaving`).
    fn leavingOf(self: *const Overlay, half: u32) Leaving {
        const a = self.point(self.origin(half));
        const b = self.point(self.target(half));
        const arc = self.arcOf(half);
        return leavingAt(a, b, arc, self.tol.zone, pieceSize(a, b, arc, self.source_size));
    }

    // --- cycles ---

    /// Every half-edge's successor in the cycle with the face to its left: the half-edge
    /// leaving its target just clockwise of its twin; the cycles walked, their signed
    /// areas taken.
    fn walkCycles(self: *Overlay) Error!void {
        const allocator = self.allocator;
        const n_halves = 2 * self.edges.items.len;
        try self.next.resize(allocator, n_halves);
        for (0..n_halves) |h| self.next.items[h] = self.clockwiseOfTwin(@intCast(h));
        try self.cycle_of.resize(allocator, n_halves);
        @memset(self.cycle_of.items, UNBOUNDED);
        self.cycles.clearRetainingCapacity();
        self.cycle_halves.clearRetainingCapacity();
        for (0..n_halves) |start| {
            if (self.cycle_of.items[start] != UNBOUNDED) continue;
            const id: u32 = @intCast(self.cycles.items.len);
            const first: u32 = @intCast(self.cycle_halves.items.len);
            var area: f64 = 0;
            var h: u32 = @intCast(start);
            const from = self.point(self.origin(h));
            while (self.cycle_of.items[h] == UNBOUNDED) : (h = self.next.items[h]) {
                self.cycle_of.items[h] = id;
                try self.cycle_halves.append(allocator, h);
                area += self.areaTerm(h, from);
            }
            // A cycle that runs each of its edges both ways (a tree of edges: collinear
            // points, a slit standing alone) bounds nothing, its area exactly 0; the sum's
            // rounding gave it a sign, and a positive one made it a face (the fuzzer,
            // 2026-11-12: three collinear points, a face of area 2e-16)
            var bounds_nothing = true;
            for (self.cycle_halves.items[first..]) |half| bounds_nothing = bounds_nothing and self.cycle_of.items[half ^ 1] == id;
            if (bounds_nothing) area = 0;
            try self.cycles.append(allocator, .{ .first_half = first, .count = @intCast(self.cycle_halves.items.len - first), .area = area / 2.0 });
        }
    }

    fn clockwiseOfTwin(self: *const Overlay, half: u32) u32 {
        const twin = half ^ 1;
        const v = self.origin(twin);
        const halves = self.out.items[self.out_start.items[v]..self.out_start.items[v + 1]];
        const k = self.slot.items[twin];
        return halves[(k + halves.len - 1) % halves.len];
    }

    /// Twice the half-edge's share of its cycle's area about `from`, a point of the cycle.
    fn areaTerm(self: *const Overlay, half: u32, from: Vec2) f64 {
        return pieceTerm(self.point(self.origin(half)), self.point(self.target(half)), self.arcOf(half), from);
    }

    // --- faces ---

    /// Each counter-clockwise cycle bounds a face; each clockwise one is a hole of the
    /// face it lies in (`nestCycles`), else of the plane.
    fn nest(self: *Overlay) Error!void {
        const allocator = self.allocator;
        self.faces.clearRetainingCapacity();
        self.face_holes.clearRetainingCapacity();
        const n = self.cycles.items.len;
        for (self.cycles.items, 0..) |*c, i| {
            c.face = UNBOUNDED;
            if (c.area > 0) {
                c.face = @intCast(self.faces.items.len);
                try self.faces.append(allocator, .{ .outer = @intCast(i) });
            }
        }
        // Every half-edge as a segment of its cycle, the cycles' halves being laid out
        // one cycle after another
        const segments = try allocator.alloc(Segment, self.cycle_halves.items.len);
        defer allocator.free(segments);
        const starts = try allocator.alloc(u32, n + 1);
        defer allocator.free(starts);
        const areas = try allocator.alloc(f64, n);
        defer allocator.free(areas);
        for (self.cycles.items, 0..) |c, i| {
            starts[i] = c.first_half;
            areas[i] = c.area;
            for (self.halvesOf(@intCast(i)), c.first_half..) |h, k| {
                segments[k] = .{ .a = self.point(self.origin(h)), .b = self.point(self.target(h)), .arc = self.arcOf(h), .cycle = @intCast(i), .beyond = self.cycle_of.items[h ^ 1], .slot_a = self.slot.items[h], .slot_b = self.slot.items[h ^ 1] };
            }
        }
        starts[n] = @intCast(self.cycle_halves.items.len);
        const owner = try allocator.alloc(u32, n);
        defer allocator.free(owner);
        nestCycles(allocator, segments, starts, areas, self.tol.zone, self.source_size, owner) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.AtTolerance, error.ReadingsDiffer => error.AtTolerance,
        };
        for (self.cycles.items, owner) |*c, within| {
            if (c.area > 0) continue;
            c.face = if (within == UNBOUNDED) UNBOUNDED else self.cycles.items[within].face;
        }
        // Each face's holes in the cycles' order, by counting: each face's count, their
        // running sums as its first, the holes written in. A pass over the cycles for each
        // face did work growing as the square of a sketch's islands (the complexity
        // guards, 2026-12-07)
        work.add(.overlay_faces, 2 * self.cycles.items.len);
        for (self.cycles.items) |c| {
            if (c.area <= 0 and c.face != UNBOUNDED) self.faces.items[c.face].hole_count += 1;
        }
        var first: u32 = 0;
        for (self.faces.items) |*f| {
            f.first_hole = first;
            first += f.hole_count;
            f.hole_count = 0;
        }
        try self.face_holes.resize(allocator, first);
        for (self.cycles.items, 0..) |c, ci| {
            if (c.area > 0 or c.face == UNBOUNDED) continue;
            const f = &self.faces.items[c.face];
            self.face_holes.items[f.first_hole + f.hole_count] = @intCast(ci);
            f.hole_count += 1;
        }
    }

    // --- windings ---

    /// The windings of every face per input, from the unbounded face (none) across each
    /// edge: an input's edge running with the half-edge has its region to the left.
    fn label(self: *Overlay) Error!void {
        const allocator = self.allocator;
        const n_faces = self.faces.items.len;
        try self.windings.resize(allocator, n_faces * self.inputs);
        @memset(self.windings.items, 0);
        const known = try allocator.alloc(bool, n_faces);
        defer allocator.free(known);
        @memset(known, false);
        var queue = std.ArrayList(u32).empty;
        defer queue.deinit(allocator);
        var pending = n_faces;
        // Where the search for the next seed starts: the last seed's edge. An edge passed
        // over was never a seed after: once a component is spread, a face beside a known
        // one is known, so a seed has the plane on its right, and an edge whose right face
        // was unknown when passed has, once that face is known, its left known too.
        // Searched from the first edge each time, the work grew as the edges times the
        // components (a sketch of many islands; the complexity guards, 2026-12-07)
        var from: usize = 0;
        while (pending > 0) {
            // A seed: a face next to the plane or to a known face, through the half-edge
            // from the known side
            var seed: ?u32 = null;
            for (from..self.edges.items.len) |e| {
                work.add(.overlay_faces, 1);
                for ([_]u32{ @intCast(2 * e), @intCast(2 * e + 1) }) |h| {
                    const left = self.leftOf(h);
                    const right = self.leftOf(h ^ 1);
                    if (left != UNBOUNDED and !known[left] and (right == UNBOUNDED or known[right])) seed = h;
                }
                if (seed != null) {
                    from = e;
                    break;
                }
            }
            const start = seed orelse break;
            try self.cross(start);
            known[self.leftOf(start)] = true;
            pending -= 1;
            try queue.append(allocator, self.leftOf(start));
            while (queue.pop()) |face| {
                for (self.halvesOf(self.faces.items[face].outer)) |h| try self.spread(h, known, &queue, &pending);
                for (self.holesOf(face)) |hole| for (self.halvesOf(hole)) |h| try self.spread(h, known, &queue, &pending);
            }
        }
        try self.consistent();
    }

    /// Whether the windings are a plane's: either side of every edge they differ by what the
    /// inputs contributed to it, whichever way round each face was reached. Each face is
    /// labelled across one edge; in a map of the plane its others say the same, so one that
    /// does not is no plane's, refused (`NotConsistent`: no distance at the zone to rounding,
    /// `AtTolerance`, so no tie a caller may pass over) and never read. Nearly always the cause is
    /// a circle under two zones in radius, whose edges the zone holds in no order (285 of 286 of
    /// the reviews' sheets), so the refusal (`refusal`) names that beside edges too near. The backstop of what comes before it:
    /// a vertex whose edges were ordered by readings no order holds (`sortAbout` refuses
    /// those it sees), or a crossing `settle` was not shown. It says no more than that: a
    /// map may hold here and two of its edges still cross. An input whose edges do not close
    /// (`closedInputs`) has no windings for any map to hold: it was given so, by a caller
    /// that answers for it (a section left open), since one given closed that the weld opens
    /// is refused there (`refuseOpened`).
    pub fn consistent(self: *const Overlay) Error!void {
        const inputs = self.inputs;
        const net = try self.allocator.alloc(i32, inputs);
        defer self.allocator.free(net);
        // Which inputs close, asked once, by the first edge that does not hold
        var closed: ?[]const bool = null;
        defer if (closed) |c| self.allocator.free(c);
        for (self.edges.items, 0..) |e, i| {
            const left = self.leftOf(@intCast(2 * i));
            const right = self.leftOf(@intCast(2 * i + 1));
            if (right == UNBOUNDED) @memset(net, 0) else @memcpy(net, self.windings.items[right * inputs ..][0..inputs]);
            for (self.contributions.items[e.first_contribution..][0..e.contributions]) |c| net[c.input] += if (c.along) 1 else -1;
            for (net, 0..) |winding, input| {
                const held = if (left == UNBOUNDED) 0 else self.windingOf(left, @intCast(input));
                if (winding == held) continue;
                if (closed == null) closed = try self.closedInputs();
                if (closed.?[input]) return error.NotConsistent;
            }
        }
    }

    /// Whether each input's edges close: as many of them arrive at every vertex as leave it.
    /// One walk over the contributions, input by input, for all.
    fn closedInputs(self: *const Overlay) Error![]const bool {
        const allocator = self.allocator;
        const closed = try allocator.alloc(bool, self.inputs);
        errdefer allocator.free(closed);
        // The contributions by input
        const starts = try allocator.alloc(u32, self.inputs + 1);
        defer allocator.free(starts);
        @memset(starts, 0);
        for (self.contributions.items) |c| starts[c.input + 1] += 1;
        for (starts[1..], starts[0..self.inputs]) |*x, before| x.* += before;
        const by_input = try allocator.alloc(u32, self.contributions.items.len);
        defer allocator.free(by_input);
        const at = try allocator.dupe(u32, starts[0..self.inputs]);
        defer allocator.free(at);
        for (self.contributions.items, 0..) |c, i| {
            by_input[at[c.input]] = @intCast(i);
            at[c.input] += 1;
        }
        const balance = try allocator.alloc(i32, self.points.items.len);
        defer allocator.free(balance);
        @memset(balance, 0);
        for (closed, starts[0..self.inputs], starts[1..]) |*is, from, to| {
            work.add(.overlay_faces, to - from);
            for (by_input[from..to]) |i| {
                const c = self.contributions.items[i];
                const e = self.edges.items[c.edge];
                const step: i32 = if (c.along) 1 else -1;
                balance[e.a] += step;
                balance[e.b] -= step;
            }
            // Every end read, then left at 0 for the next input
            is.* = true;
            for (by_input[from..to]) |i| {
                const e = self.edges.items[self.contributions.items[i].edge];
                for ([2]u32{ e.a, e.b }) |v| {
                    is.* = is.* and balance[v] == 0;
                }
            }
            for (by_input[from..to]) |i| {
                const e = self.edges.items[self.contributions.items[i].edge];
                balance[e.a] = 0;
                balance[e.b] = 0;
            }
        }
        return closed;
    }

    /// From the face left of `half`, across to the face right of it, when unknown.
    fn spread(self: *Overlay, half: u32, known: []bool, queue: *std.ArrayList(u32), pending: *usize) Error!void {
        const twin = half ^ 1;
        const beyond = self.leftOf(twin);
        if (beyond == UNBOUNDED or known[beyond]) return;
        try self.cross(twin);
        known[beyond] = true;
        pending.* -= 1;
        try queue.append(self.allocator, beyond);
    }

    /// Sets the windings of the face left of `half` from the face right of it (none for
    /// the plane) and the edge's contributions.
    fn cross(self: *Overlay, half: u32) Error!void {
        const left = self.leftOf(half);
        const right = self.leftOf(half ^ 1);
        const e = self.edges.items[half / 2];
        const inputs = self.inputs;
        for (0..inputs) |k| self.windings.items[left * inputs + k] = if (right == UNBOUNDED) 0 else self.windings.items[right * inputs + k];
        for (self.contributions.items[e.first_contribution..][0..e.contributions]) |c| {
            const with_half = c.along == (half % 2 == 0);
            self.windings.items[left * inputs + c.input] += if (with_half) 1 else -1;
        }
    }

    // --- selection ---

    /// The boundary of the region of the faces `keep` says yes to, as cycles of half-edges
    /// with the region to their left, into `halves` and `starts` (a cycle is
    /// `halves[starts[i]..starts[i + 1]]`).
    pub fn boundary(self: *const Overlay, keep: []const bool, halves: *std.ArrayList(u32), starts: *std.ArrayList(u32)) Error!void {
        const allocator = self.allocator;
        halves.clearRetainingCapacity();
        starts.clearRetainingCapacity();
        const n_halves = 2 * self.edges.items.len;
        const visited = try allocator.alloc(bool, n_halves);
        defer allocator.free(visited);
        @memset(visited, false);
        for (0..n_halves) |start| {
            if (visited[start] or !self.onBoundary(@intCast(start), keep)) continue;
            try starts.append(allocator, @intCast(halves.items.len));
            var h: u32 = @intCast(start);
            while (!visited[h]) : (h = self.nextOnBoundary(h, keep)) {
                visited[h] = true;
                try halves.append(allocator, h);
            }
        }
        try starts.append(allocator, @intCast(halves.items.len));
    }

    fn onBoundary(self: *const Overlay, half: u32, keep: []const bool) bool {
        const left = self.leftOf(half);
        const right = self.leftOf(half ^ 1);
        const kept_left = left != UNBOUNDED and keep[left];
        const kept_right = right != UNBOUNDED and keep[right];
        return kept_left and !kept_right;
    }

    /// The boundary half-edge following `half`: the first clockwise of its twin about its
    /// target that bounds the region.
    fn nextOnBoundary(self: *const Overlay, half: u32, keep: []const bool) u32 {
        const twin = half ^ 1;
        const v = self.origin(twin);
        const halves = self.out.items[self.out_start.items[v]..self.out_start.items[v + 1]];
        var k: usize = self.slot.items[twin];
        for (0..halves.len) |_| {
            k = (k + halves.len - 1) % halves.len;
            if (self.onBoundary(halves[k], keep)) return halves[k];
        }
        unreachable;
    }
};

/// An arc's angular extent: from `start` (the angle of its first end about the centre),
/// through `sweep` radians the way it turns.
const Span = struct {
    start: f64,
    sweep: f64,
    ccw: bool,

    /// How far along the arc the angle `angle` lies, in radians from its start, when it
    /// lies on the arc's extent; else null.
    fn offsetOf(self: Span, angle: f64) ?f64 {
        var t = if (self.ccw) angle - self.start else self.start - angle;
        t = @mod(t, 2 * std.math.pi);
        if (t > self.sweep + SPAN_SLACK) {
            if (t > 2 * std.math.pi - SPAN_SLACK) return 0;
            return null;
        }
        return @min(t, self.sweep);
    }

    fn holds(self: Span, angle: f64) bool {
        return self.offsetOf(angle) != null;
    }
};

/// Which way a boundary turns at `v`, arriving along the curve from `a` (straight, or along
/// `arc`) with tangent `t1` there and leaving along the curve to `b` (straight, or along
/// `next_arc`) with tangent `t2`: positive to the left, negative to the right. The tangents'
/// cross: the turn's size and side are the tangents' alone, however the curves bend. But at a
/// cusp (an arc ending tangent to a line), the tangents opposite within `tol`'s angle, where their
/// cross is 0 or a rounding either way, it is a half turn to the side the face lies on, which only
/// the curves' bend tells: the side as the overlay orders the two curves about `v`
/// (`orderAbout`), +1 or −1, and the cross where they never part by the zone and have no order.
///
/// Past a quarter turn the order was asked at once. An arc of a radius of the zone after a corner
/// of 96° has its chord straight on, and read by it, as an arc the zone from its chord is, the turn
/// was 0: the offset's join there was left out, a wedge of 24° as long as the distance.
///
/// The offset's corners and the convexity query decide a corner by it
/// (the fuzzer, 2026-11-14: a round join at a cusp left out in place and put in turned;
/// a reflex cusp taken for convex).
pub fn turnAt(v: Vec2, a: Vec2, arc: ?Arc, t1: Vec2, b: Vec2, next_arc: ?Arc, t2: Vec2, tol: Tolerance) f64 {
    const cross = vec.cross2(t1, t2);
    if (canonical.verdict(&.{canonical.Comparison.angle(1 + vec.dot2(t1, t2), tol.angle)}) == .apart) return cross;
    const back: ?Arc = if (arc) |circle| .{ .c = circle.c, .r = circle.r, .ccw = !circle.ccw } else null;
    // Left when the curve back lies within a half turn counter-clockwise of the one ahead:
    // the face, between them that way round, is the narrower side
    return switch (orderAbout(v, leaving(v, b, next_arc, tol.zone), leaving(v, a, back, tol.zone))) {
        .ccw => 1,
        .cw => -1,
        .along_same, .along_opposite => cross,
    };
}

/// A curve leaving a vertex as the order about the vertex reads it (`orderAbout`): its
/// point at any distance from the vertex (`at`), how far that point's arithmetic may have
/// put it off the curve, and how the curve bends. An arc is read on its stored circle
/// throughout (D26: the circle the cuts measure a vertex against, `paramOn`), its samples,
/// its centre and its far end alike.
pub const Leaving = struct {
    /// The curve's first sample: `reach` from the vertex, `ORDER_REACH` zones or its
    /// `extent` where that is less; its far end for a line, whose direction from the
    /// vertex is the same anywhere along it and exact there. The way it leaves; two curves
    /// are ordered by their points at one distance (`at`).
    sample: Vec2,
    reach: f64 = 0,
    /// The sample's rounding: none for a line, whose sample is its far end; D27's band at
    /// the arc's coordinates for an arc, whose sample is computed.
    rounding: f64 = 0,
    /// Whether the arc turns left as it leaves the vertex.
    left: bool = false,
    /// The welding's zone: samples nearer than it to another curve's line have not parted
    /// from it (`orderAbout`).
    zone: f64 = 0,
    /// The angle of the vertex about the arc's stored circle, and how far outside that
    /// circle it is (less than 0 inside).
    start: f64 = 0,
    off: f64 = 0,
    /// How far from the vertex the curve may be sampled: a line's length, the distance of
    /// an arc's middle, where it stands farthest off another curve to its end, or of its
    /// circle's far side for an arc past a half turn, up to which it only draws away from
    /// its vertex. (Cut off at its middle, a tight loop had parted from nothing within two
    /// zones of its vertex, find lz.)
    extent: f64,
    /// The curve's far end and how far from the vertex it is; for an arc past a half turn,
    /// which comes back towards the vertex (`returns`), the far side of its circle, the
    /// farthest it goes (`endSide`).
    end: Vec2,
    goes: f64,
    /// The curve's own far end, an arc's past a half turn too: where a piece of one circle
    /// leaves it (`sharedCircleReading`).
    last: Vec2,
    /// Whether the curve is an arc past a half turn, coming back towards its vertex.
    returns: bool = false,
    /// The arc's stored circle (D26), null for a line and for an arc read as its chord.
    stored: ?Arc = null,
    /// The circle an arc runs along however it is read, null for a line: what the cuts
    /// measure a vertex against, and `endSide` with them.
    circle: ?Arc = null,
    /// Whether the arc's bulge from its chord is the zone to rounding (`oneToZone`): read
    /// on its circle here, and read as its chord again by `sortAbout`, which refuses where
    /// the two readings order the vertex otherwise.
    at_tolerance: bool = false,
    /// A piece read as its chord: how far it bows from it, positive to the left
    /// (`Overlay.bulge`); none for a line.
    bulge: f64 = 0,
    /// How far the chord a piece is read as may lie from the circle it runs along: its
    /// bulge and its ends' distance off the circle; none for a curve read as it runs.
    strays: f64 = 0,

    /// How far from the vertex the curve still leaves it much as at first: an arc's radius,
    /// where the direction of its point has turned a twelfth of a turn from the arc's
    /// tangent (`asin(d/2r)`), and no less than the zone, up to which its vertex may lie
    /// off its circle; anywhere along a line.
    fn turned(self: Leaving) f64 {
        return if (self.stored) |circle| @max(circle.r, self.zone) else std.math.inf(f64);
    }

    /// The curve's point at the distance `d` from the vertex, `d` no more than `extent`; a
    /// line's far end, in the direction of all its points. Two curves leaving a vertex
    /// within the zone of each other at one distance have not parted: the
    /// welding moved their ends up to the zone, and their side there says nothing of the
    /// side they part to, which the faces between them take. A line tangent to a circle
    /// at a vertex and an arc's piece of that circle to a vertex 8e-6 off it, 0.025
    /// along: 100 zones along it lay 1.5e-7 left of the line, and from 4e-3 along to its
    /// end on the right, a map of genus one (the overlay's ReleaseSafe session on
    /// 05c27278, ds, 2026-11-26). OCCT's wire splitter likewise refines the angles of
    /// edges that leave a vertex nearly together by points farther along them
    /// (`BOPAlgo_WireSplitter`, `RefineAngles`).
    fn at(self: Leaving, d: f64) Vec2 {
        const circle = self.stored orelse return self.end;
        return if (d == self.reach) self.sample else circlePoint(circle, self.start, self.off, d);
    }
};

/// The curve from `a` to `b` (straight, or along `arc`) as it leaves `a`. The overlay's
/// order about a vertex goes by it, and so does the offset's turn at a cusp (offset.zig),
/// so the two read curves leaving a vertex one way alike. An arc's samples lie on its
/// stored circle from the angle of `a` about it (D26): the piece runs along that circle,
/// its welded ends within the zone of it, and the one circle is what the cuts, the side
/// of an end (`endSide`) and the tangents (`turnAt`) read too. Read on the circle through
/// the welded ends instead, the samples and the cuts disagreed where the two circles
/// crossed between the ends (cb, eb, jf; the audit of 2026-12-14, D1-2).
///
/// A piece within the zone of its chord is that chord, read by its far end (`oneToZone`,
/// the lens merge's equality of an arc and a line between the same ends): the welding put
/// its ends up to the zone off its circle, so within the zone the circle says nothing of
/// the way the piece leaves, while its far end, another vertex, does. Read on its circle,
/// three curves crossing pairwise a zone or two apart, each piece from one crossing ending
/// at the next on the other's circle, left their circles' tangents the other way round from
/// their ends, a map of genus one: pieces 1.3 zones long (cb, 2026-11-21), and gated by the
/// piece's middle within the zone of its vertex, pieces 2.05 zones long (find kc, a session
/// on 69e5705e). At the zone to rounding the piece is marked `at_tolerance`.
pub fn leaving(a: Vec2, b: Vec2, arc: ?Arc, zone: f64) Leaving {
    return leavingAt(a, b, arc, zone, curveSize(a, b, arc));
}

/// `leaving`, the band of its chord's equality taken at `size` (the overlay's `sizeAt`).
pub fn leavingAt(a: Vec2, b: Vec2, arc: ?Arc, zone: f64, size: f64) Leaving {
    const given = arc orelse return asChord(a, b, null, zone);
    const verdict = chordOf(a, b, given, zone, size);
    if (verdict == .same) return asChord(a, b, given, zone);
    const span = arcSpan(a, b, given);
    const off = vec.distance2(a, given.c) - given.r;
    const returns = comesBack(a, b, given, size);
    const farthest = arcPoint(given, span.start, given.r * (if (returns) std.math.pi else span.sweep / 2.0));
    const extent = vec.distance2(a, farthest);
    const reach = @min(ORDER_REACH * zone, extent);
    return .{
        .at_tolerance = verdict == .at_tolerance,
        .end = if (returns) farthest else b,
        .last = b,
        .goes = if (returns) extent else vec.distance2(a, b),
        .returns = returns,
        .stored = given,
        .circle = given,
        .sample = circlePoint(given, span.start, off, reach),
        .reach = reach,
        .rounding = canonical.Comparison.distance(0, 0, circleReach(given)).band,
        .left = given.ccw,
        .zone = zone,
        .start = span.start,
        .off = off,
        .extent = extent,
    };
}

/// Whether two curves from `a` to `b`, each a line or an arc of `x` and `y`, are one curve
/// to the zone: each bows from the chord by its bulge (`Overlay.bulge`), and two whose
/// bulges are the zone apart or less are one; the zone apart to rounding `at_tolerance`
/// (D27, the band at `size`). The one
/// equality of two curves between the same ends: the lens merge's (`withinZone`) and a
/// piece's with its chord, by which it leaves its vertex (`leavingAt`).
pub fn oneToZone(a: Vec2, b: Vec2, x: ?Arc, y: ?Arc, zone: f64, size: f64) canonical.Verdict {
    return canonical.verdict(&.{canonical.Comparison.distance(@abs(Overlay.bulge(a, b, x) - Overlay.bulge(a, b, y)), zone, size)});
}

/// Whether the piece from `a` to `b` along `arc` is read as its chord: within the zone of it
/// (`oneToZone`), or its circle within the zone of one of its ends all round (`roundEnd`),
/// which only an arc past a half turn is without the first. The welding put that vertex anywhere within the zone, so
/// all of such a loop is at the vertex and nothing but its other end leaves it. Read on its
/// circle, the whole star was read nearer than the zone, by points that say nothing of the
/// way anything leaves: a loop 0.67 zones in radius, the vertex 0.54 inside it, turned round
/// the two lines beside it, and the union of the sheets between them was empty (find mf's
/// audit). An arc that is not its chord has its middle past the zone (`Overlay.bulge`), or
/// its far side. Neither measure jumps at the half turn, so neither does the reading. The order about a vertex and the nesting both ask it.
fn chordOf(a: Vec2, b: Vec2, arc: Arc, zone: f64, size: f64) canonical.Verdict {
    const at_end = canonical.verdict(&.{canonical.Comparison.distance(roundEnd(a, b, arc), zone, size)});
    return canonical.either(oneToZone(a, b, arc, null, zone, size), at_end);
}

/// How far `arc`'s circle goes from the nearer of `a` and `b`, all round.
fn roundEnd(a: Vec2, b: Vec2, arc: Arc) f64 {
    return arc.r + @min(vec.distance2(a, arc.c), vec.distance2(b, arc.c));
}

/// The curve from `a` to `b` (straight, or along `arc`) read as its chord, a line to
/// its far end, with how far it bows from it (`Leaving.bulge`) and how far from it its
/// circle may run (`Leaving.strays`): the one reading of a piece
/// as its chord, by `leavingAt` and by `sortAbout`'s second reading of a piece at the zone
/// to rounding. A loop nearer one of its ends all round than it is its chord (`chordOf`) is
/// that line and no more: its circle lies at the vertex and has no side.
fn asChord(a: Vec2, b: Vec2, arc: ?Arc, zone: f64) Leaving {
    const length = vec.distance2(a, b);
    const bulge = Overlay.bulge(a, b, arc);
    if (arc) |loop| if (roundEnd(a, b, loop) < @abs(bulge)) return asChord(a, b, null, zone);
    return .{
        .sample = b,
        .reach = @min(ORDER_REACH * zone, length),
        .zone = zone,
        .extent = length,
        .end = b,
        .last = b,
        .goes = length,
        .circle = arc,
        .bulge = bulge,
        .strays = if (arc) |circle| @abs(bulge) + @max(offCircle(circle, a), offCircle(circle, b)) else 0,
    };
}

/// The size a piece from `a` to `b` is read at by an overlay whose coordinates were
/// flattened from `source_size` (`Overlay.sizeAt`): its ends' and its circle's, or that.
fn pieceSize(a: Vec2, b: Vec2, arc: ?Arc, source_size: f64) f64 {
    return @max(curveSize(a, b, arc), source_size);
}

/// The size a curve from `a` to `b` is measured at: its ends' and its circle's.
fn curveSize(a: Vec2, b: Vec2, arc: ?Arc) f64 {
    var size = @max(magnitude2(a), magnitude2(b));
    if (arc) |c| size = @max(size, circleReach(c));
    return size;
}

/// The point `s` along `circle` from the angle `start`, its way round.
fn arcPoint(circle: Arc, start: f64, s: f64) Vec2 {
    const angle = start + (if (circle.ccw) s else -s) / circle.r;
    return vec.addScaled2(circle.c, .{ @cos(angle), @sin(angle) }, circle.r);
}

/// The point of `circle` at the distance `d` from a vertex `off` outside it (inside, less
/// than 0) at the angle `start` about its centre, on its way round from there; the
/// vertex's foot on the circle where that is no nearer than `d`.
fn circlePoint(circle: Arc, start: f64, off: f64, d: f64) Vec2 {
    // The chord of the angle between them: d² = off² + 4·r·(r + off)·sin²(angle/2)
    const square = (d - off) * (d + off) / (4 * circle.r * (circle.r + off));
    const angle = 2 * std.math.asin(@sqrt(std.math.clamp(square, 0, 1)));
    return arcPoint(circle, start, circle.r * angle);
}

/// Which way round one curve leaves a vertex from another (`orderAbout`): within a half
/// turn counter-clockwise or clockwise, along one line the same way (one curve, to every
/// reading: the same tangent and bend, the same centre), or the opposite ways, within the
/// zone of one line as far as the shorter goes.
pub const Turn = enum { ccw, cw, along_same, along_opposite };

/// Which way round `q` leaves `v` from `p`: the one order predicate about a vertex, read
/// between the two curves alone, never against an axis (CGAL's arrangements order the
/// curves about a vertex by `Is_between_cw_2`, relative to the curves themselves). By the
/// exact predicate on their samples, unless it is within what the samples' rounding can
/// move it by: then the two leave `v` along one line to that rounding, the opposite ways
/// or one way. Either way they are first taken farther along, as two within the zone of
/// each other are (below): a sample's rounding hides a difference of their tangents as well as
/// of their bends, and the two may point to opposite sides. A shallow arc leaves its own
/// chord on the side it bows to and bends back towards it: at 100 zones along, a cap of
/// radius 1e6 and half width 10 stands 1e-8 off its chord, under the rounding there, and
/// ordered by its bend it lay on the chord's other side, so a box beside the cap was
/// nested in it and lost from their union in up to 44 of 100 placements, from a radius of
/// 5e5 up (find lh). Opposite ways, the cap's arc against the rest of a longer side its
/// chord lies on was read straight on where the chord, the arc's other neighbour there,
/// was read apart from both: no one order held the three, and the side's union with the
/// cap was refused `at_tolerance` in 9 turns of 10 (find lh's review). Alike to rounding
/// as far as they go, two leaving one way do so along one tangent, the one bending further
/// left further round (a
/// line bends none, an arc by `1/r` to the side it turns), compared exactly; equal bends
/// by the centres (`tangentOrder`). The bend a reach along is `s²/2r`, under the rounding
/// of a sample at the arc's coordinates for large radii or far from the origin: a disc of
/// radius 1e5 tangent inside a rectangle's side lost the order of its arc and the side
/// about their touch, and the union was empty; two discs of radii 10 and 10.001 tangent
/// inside, moved 3e5 out, likewise (the audit of 2026-11-22, kind 6, item 6). Samples
/// within the zone of each other's line through the vertex have not parted: both are
/// taken farther along until they do, as far as the shorter curve reaches
/// (`Leaving.at`): a piece within the zone of the vertex has no farther point to part
/// at. A piece read as its chord has parted only where the other stands farther from the
/// chord than its circle may (`Leaving.strays`): on the chord's one side by 1.06 zones, an
/// arc stood 0.05 of a zone to the other side of the circle, and 14 zones at its end. Two
/// leaving one way that have not parted there are told by the shorter's end
/// against the longer as the cuts read it (`endSide`).
///
/// The two are always read at one distance from the vertex, first at the least of
/// `ORDER_REACH` zones, their extents and their radii (`Leaving.turned`). Two leaving one
/// way cross nowhere but at the vertex, a crossing being a vertex, so on every circle
/// about it that both reach, one stands the same way round from the other: where they
/// stand apart at one distance is their order, and nothing between two samples can turn
/// it. At two distances the angle between them says nothing: each arc read at 100 zones or
/// its own middle, one bending 1/3e-3 was read 100 zones along, past the end of a line 59
/// zones long beside it, where it had bent over to the other side of the line's direction;
/// the pair came out turned round, and the union of two sheets that shared the vertex was
/// empty (find ls).
///
/// Two leaving the opposite ways have no such order: they end anywhere, may pass from one
/// side of each other's line to the other as they go, and nothing holds the side between
/// them to the order of others beside them. They have a side where they first part by the
/// zone, and are opposite where they never do (nearer a right angle than a straight line
/// they have their side however short they are); a caller ordering more than two curves
/// asks no more of it than that they leave the opposite ways (`Reading`, `sortAbout`).
/// Swapping `p` and `q` reverses the
/// answer exactly (every reading is antisymmetric in the two), so a sort by it is
/// defined (`sortAbout`).
pub fn orderAbout(v: Vec2, p: Leaving, q: Leaving) Turn {
    return readingOf(v, p, q, null).turn;
}

/// How one curve leaves a vertex from another (`readingOf`): which way round, and how the
/// two lie to each other at the one distance every pair about the vertex is parted by.
/// Public, as `About` is, for the tests of the sort (order_test.zig).
pub const Reading = struct {
    turn: Turn,
    way: Way = .same,
    /// Whether two readings of the two disagree: leaving one way, never the zone apart as
    /// far as both go, and one an arc past a half turn whose far side lies on one side of
    /// the other's chord and on the other side of its circle (`farSideDiffers`). The turn is
    /// the chord's, and an order of three curves or more is refused (`sortRead`).
    untold: bool = false,

    /// Within an eighth turn of each other, within one of a straight line, or between.
    pub const Way = enum { same, across, opposite };

    /// The part of the turn about this curve the other is in, as `sortAbout` sorts by it.
    const Part = enum(u2) { ccw, opposite, cw };

    /// The other's reading from this one: every reading is antisymmetric in the two.
    pub fn reversed(self: Reading) Reading {
        return .{ .way = self.way, .untold = self.untold, .turn = switch (self.turn) {
            .ccw => .cw,
            .cw => .ccw,
            .along_same, .along_opposite => self.turn,
        } };
    }

    fn part(self: Reading) Part {
        if (self.way == .opposite) return .opposite;
        return if (self.turn == .cw) .cw else .ccw;
    }
};

/// `orderAbout`, with the way the two leave at the distance `star` from `v`, one for every
/// pair about the vertex and no more than any curve's `reach`; for two curves alone (null),
/// the distance they are first read at.
///
/// The angle between two curves changes with the distance it is read at, a tight arc's by
/// up to a quarter turn along a hundred zones, and only the side of two leaving one way
/// holds at every distance (`orderAbout`): they never pass through one direction. So any
/// other pair is told at the distance of the star, where the curves are points about one
/// circle and every pair's side is one order's. Two leaving one way there are told farther
/// along, past what the welding moved, from the farthest distance at which they still leave
/// one way. That side is the one they have at the star's: to have come round to the other
/// without passing through one direction, the angle between them, an eighth turn at most at
/// both distances, would have turned three quarters of a turn, and up to its radius an
/// arc's direction turns a twelfth by its bend and less than a quarter by its vertex's
/// distance off its circle, two arcs' two thirds at most. (Every pair read a hundred zones
/// along or as far as it goes, two arcs of 29 and 3 zones and a line passed two orders,
/// one false, and the union of the sheets between them was empty, find lz.)
///
/// A piece read as its chord may stand off its circle by what it strays, up to two zones,
/// and beside a curve little longer than one zone the star's distance is as short: two long
/// curves leaving one way then read across each other. Two across by no more than they
/// stray that leave one way at their own distance are told there.
fn readingOf(v: Vec2, x: Leaving, y: Leaving, star: ?f64) Reading {
    if (sharedCircleReading(v, x, y)) |reading| return reading;
    const near = readFrom(x, y);
    const common = star orelse near;
    var way = wayAt(v, x, y, common);
    if (way == .across) {
        const px = x.at(common);
        const py = y.at(common);
        const side = predicates.orient2d(v, px, py);
        const strayed = @abs(side) <= (x.strays + y.strays) * @max(vec.distance2(px, v), vec.distance2(py, v));
        if (!strayed or wayAt(v, x, y, near) != .same) return .{ .turn = turnOf(side), .way = way };
        way = .same;
    }
    const zone = @max(x.zone, y.zone);
    // As far as both go
    const cap = @min(x.extent, y.extent);
    var d = @max(near, common);
    if (way == .same) while (d > common and wayAt(v, x, y, d) != .same) {
        d = @max(d / 2, common);
    };
    while (true) : (d = farther(v, x, y, way, d, cap)) {
        const px = x.at(d);
        const py = y.at(d);
        const side = predicates.orient2d(v, px, py);
        const to_x = vec.distance2(px, v);
        const to_y = vec.distance2(py, v);
        const band = x.rounding * to_y + y.rounding * to_x;
        const told = @abs(side) > band;
        // The nearer sample's distance from the farther one's line, against the zone and
        // how far the two may run from what they are read as
        const parted = @abs(side) > @max(zone, x.strays + y.strays) * @max(to_x, to_y);
        if (told and parted) return .{ .turn = turnOf(side), .way = way };
        // Two that leave one way no longer have turned apart, however near the vertex
        if (way == .same and wayAt(v, x, y, d) != .same) return .{ .turn = turnOf(side), .way = way };
        if (d < cap) continue;
        if (way == .opposite) return .{ .turn = .along_opposite, .way = way };
        // Unparted: by the shorter's end, exact where it stands past the zone
        if (endSide(v, x, y)) |by_end| return .{ .turn = turnOf(by_end) };
        if (told) return .{ .turn = turnOf(side), .untold = farSideDiffers(v, x, y, side) };
        // Two read as chords to one end, each within the zone of it: a lens the
        // merge kept apart, its bulges more than the zone apart, the one bowing further
        // left further round (`oneToZone`)
        if (x.stored == null and y.stored == null and sameBits(x.end, y.end) and x.bulge != y.bulge) return .{ .turn = turnOf(y.bulge - x.bulge) };
        const bend = bendOrder(y, x);
        if (bend != 0) return .{ .turn = turnOf(bend) };
        const tangent = tangentOrder(v, x, y);
        return .{ .turn = if (tangent == 0) .along_same else turnOf(tangent) };
    }
}

/// The distance from their vertex two curves alone are first read at (`readingOf`).
fn readFrom(x: Leaving, y: Leaving) f64 {
    return @min(x.reach, y.reach, x.turned(), y.turned());
}

/// Which way round `y` leaves `v` from `x` where the two are pieces of one stored circle
/// running the same way round it, null for any other two. The shorter lies on the longer
/// all along, so no point of either tells them apart, only where the shorter leaves the
/// circle: its end, welded more than the zone off it, or the cuts had made it a vertex of
/// the longer (`paramOn`). It turns off there to the side its end is on, and the longer goes
/// on. The shorter is the one whose end's foot is within the other's turn, by the exact
/// predicate the cuts ask (`onArcStrictly`). Both feet at one place to rounding
/// (`atOnePlace`), the two turn off there together: told where one end is off the circle and
/// the other is on it or on its other side. Nothing else tells them apart (`along_same`),
/// and an order of three curves or more is refused (`sortRead`).
///
/// Asked before any sample: the nearer end alone was asked, by its distance from the
/// vertex, which of two pieces past a half turn is a point on the circle itself, and of a
/// shorter piece with its end moved out is the longer's; the two were then ordered by their
/// places in the list, and a difference took the other sheet's area in the frames where that
/// was the false order (find mf).
fn sharedCircleReading(v: Vec2, x: Leaving, y: Leaving) ?Reading {
    const circle = x.circle orelse return null;
    const other = y.circle orelse return null;
    if (!oneCircle(circle, other) or circle.ccw != other.ccw) return null;
    // To the left where more than 0: inside a circle that turns left
    const x_off = turnsOff(circle, x.last, x.zone);
    const y_off = turnsOff(circle, y.last, y.zone);
    const side = if (atOnePlace(circle, x.last, y.last)) y_off - x_off else if (onArcStrictly(v, y.last, circle, x.last)) -x_off else y_off;
    return .{ .turn = if (side == 0) .along_same else turnOf(side) };
}

/// Whether the feet of `p` and `q` on `circle` are at one place round it to rounding (D27's
/// band at their size).
fn atOnePlace(circle: Arc, p: Vec2, q: Vec2) bool {
    if (vec.dot2(vec.sub2(p, circle.c), vec.sub2(q, circle.c)) <= 0) return false;
    const size = @max(magnitude2(p), magnitude2(q), circleReach(circle));
    return offLine(circle.c, q, p) <= canonical.Comparison.distance(0, 0, size).band;
}

/// The side of `circle`, as it runs, a piece's end `p` turns off it to: +1 left, −1 right, 0
/// within the zone of it.
fn turnsOff(circle: Arc, p: Vec2, zone: f64) f64 {
    if (offCircle(circle, p) <= zone) return 0;
    return if ((predicates.inCircle(circle.c, circle.r, p) > 0) == circle.ccw) 1 else -1;
}

/// Where two curves are read next past `d`: twice as far along, as far as both go (`cap`);
/// two leaving one way at `d` nearer, where the direction of either from `v` turns more than
/// an eighth turn by then (`turnsPast`).
///
/// So the side of two leaving one way is their order at every distance they are read at.
/// They are an eighth turn apart at most at `d`; each turns by an eighth at most, and so
/// they are three eighths apart at most at the next, short of the half turn past which
/// their side is the false one. Where they are an eighth apart at most there too the same
/// holds of the step after it, and where they are more, their side there is taken
/// (`readingOf`). Neither radius nor the vertex's place off the circles is asked. (The angle
/// between the two at the next distance alone says nothing: two loops of 1.2 to 2.5 zones,
/// the vertex 0.6 to 0.98 of a zone inside both, turned up to 264 degrees from each other in
/// one doubling and stood across each other after it, the wrong way round, find lz's
/// review.)
///
/// A curve's direction has no jump and turns a half turn at most in all as far as it goes,
/// so halving ends, and shortens few steps.
fn farther(v: Vec2, x: Leaving, y: Leaving, way: Reading.Way, d: f64, cap: f64) f64 {
    var next = @min(2 * d, cap);
    if (way == .same) while (turnsPast(v, x, d, next) or turnsPast(v, y, d, next)) {
        const nearer_by_half = d + (next - d) / 2;
        // Not to be told between two neighbouring numbers
        if (nearer_by_half <= d or nearer_by_half >= next) break;
        next = nearer_by_half;
    };
    return next;
}

/// Whether the direction of `x` from `v` turns more than an eighth turn from the distance
/// `d` to `next`. The two directions tell it: between any two distances it turns a half turn
/// at most, as `d` is reached at the angle `asin((d² + o·(2r + o)) / 2d(r + o))` from the
/// tangent of a circle `o` from the vertex, and an arcsine spans a half turn.
fn turnsPast(v: Vec2, x: Leaving, d: f64, next: f64) bool {
    const p = vec.sub2(x.at(d), v);
    const q = vec.sub2(x.at(next), v);
    return vec.dot2(p, q) < @abs(vec.cross2(p, q));
}

/// How two curves lie to each other about `v` at the distance `d` from it.
fn wayAt(v: Vec2, x: Leaving, y: Leaving, d: f64) Reading.Way {
    const px = x.at(d);
    const py = y.at(d);
    const side = @abs(predicates.orient2d(v, px, py));
    const along = vec.dot2(vec.sub2(px, v), vec.sub2(py, v));
    if (along >= side) return .same;
    return if (-along >= side) .opposite else .across;
}

fn turnOf(side: f64) Turn {
    return if (side > 0) .ccw else .cw;
}

/// `order`, the places of the curves `ls` leaving `v`, sorted counter-clockwise about it by
/// `orderAbout` alone: the order every reading of the arrangement walks by (`Overlay.order`,
/// the offset's corners). Cyclic, as CGAL inserts a curve into a vertex's list by
/// `Is_between_cw_2`: a reference curve `r` splits the others into those
/// counter-clockwise of it, those leaving the opposite way to an eighth turn, and those
/// clockwise of it. Two on the two sides of `r` are ordered so, and any others by
/// `orderAbout` between the two. No axis is read: a turned frame moves nothing (a half test
/// by the x axis decided by readings of its own put curves in halves their pairwise order
/// did not, and each fix taught it one more case: ga, hy, D1, D2, jf; the audit of
/// 2026-12-14, D1-1). Two curves alike to every reading (`along_same`) are refused
/// `AtTolerance`: ordered by their places, they were ordered by the input (find mf). The
/// list starts at `r`, the first curve whose order holds, and every reader of it
/// reads it cyclically.
///
/// That the order is the true one rests on the readings and the sort, not on the check
/// after it. The readings are the sides of points about one circle (`readingOf`): from a
/// reference, those of one part are less than a half turn apart, and so ordered by the
/// side between them; of two in different parts, the one in the later part is the further
/// round, where neither is opposite the reference or they are opposite each other, and
/// where one is and they are not, the side between them says the same. So any reference
/// sorts true readings to the one true order. The side of a pair leaving the opposite ways,
/// near a half turn apart, changes with the distance and orders nothing: two such are parted
/// by the reference, never compared. (Sides near a half turn were held to the others' while
/// a false one among three was not seen, three definite sides always being some cyclic
/// order: a union lost an operand, find lh's second review; a side was then taken only where
/// no nearer sample was told the other, which left one triple in 1.5 million falsely
/// ordered, the samples of two pairs not being at the same distances, and refused a few
/// that have an order, find ls. The parts are an eighth turn wide of a right angle on
/// purpose: a square join's sides stand at one, and were in one part or another by the
/// frame.)
///
/// The check (`consistentAbout`) refuses readings no cyclic order holds: curves within the
/// zone of each other, read apart by one pair and not by another, whose order would be the
/// reference's, the input's. Refused `AtTolerance` (D27), as the welder refuses points no
/// one vertex holds (`NotOnePoint`). It does not single out the true order: two orders or
/// more hold every reading of 2 to 6 random stars in a hundred (of lines at 0, 60 and 210
/// degrees both, the third opposite the other two and the one side told true in any order
/// of three), so refusing those would refuse sound vertices, and an order that passes is
/// no proof of the readings (find lz's two passed it).
///
/// The readings are true of curves that meet nowhere but at the vertex, and that is the
/// cuts' to see to, not the order's. A piece whose welded end lies on the other side of a
/// neighbour from its circle crosses that neighbour between the two, one to three zones from
/// the vertex: no order is then the true one, and which is told says nothing (all 14 falsely
/// ordered of 328,000 random stars are such). One side rests on measure and not on proof: two
/// curves across each other by no more than a piece's chord strays from its circle
/// (`Leaving.strays`), under three zones from the vertex, are told by the chord. Of 72,000
/// random stars of such pieces and none so crossed, no order came out false and 11 were
/// refused.
///
/// A piece whose bulge from its chord is the zone to rounding (`Leaving.at_tolerance`) is
/// read both ways, on its circle and as its chord: the vertex is refused `AtTolerance`
/// (D27) only where the two orders differ, its outcome hanging on that rounding.
pub fn sortAbout(allocator: std.mem.Allocator, v: Vec2, ls: []const Leaving, order: []u32) error{ OutOfMemory, AtTolerance }!void {
    try sortRead(allocator, v, ls, order);
    if (ls.len <= 2) return;
    var at_tolerance = false;
    for (ls) |l| at_tolerance = at_tolerance or l.at_tolerance;
    if (!at_tolerance) return;
    const chords = try allocator.alloc(Leaving, ls.len);
    defer allocator.free(chords);
    for (ls, chords) |l, *c| c.* = if (l.at_tolerance) asChord(v, l.last, l.stored, l.zone) else l;
    const again = try allocator.alloc(u32, ls.len);
    defer allocator.free(again);
    try sortRead(allocator, v, chords, again);
    // One cyclic order: the same list from where the first starts
    const start = std.mem.indexOfScalar(u32, again, order[0]).?;
    for (order, 0..) |k, i| if (again[(start + i) % again.len] != k) return error.AtTolerance;
}

/// `sortAbout` by the readings `ls` as they are.
fn sortRead(allocator: std.mem.Allocator, v: Vec2, ls: []const Leaving, order: []u32) error{ OutOfMemory, AtTolerance }!void {
    const n = ls.len;
    for (order, 0..) |*o, k| o.* = @intCast(k);
    // Two curves are one cyclic order whatever they read
    if (n <= 2) return;
    // Every pair read once (`readings[i·n + j]`, from `i` to `j`; a swap reverses it exactly)
    var few: [SORT_ABOUT_ON_STACK * SORT_ABOUT_ON_STACK]Reading = undefined;
    const readings = if (n <= SORT_ABOUT_ON_STACK) few[0 .. n * n] else try allocator.alloc(Reading, n * n);
    defer if (n > SORT_ABOUT_ON_STACK) allocator.free(readings);
    // The one distance the pairs' ways are read at (`readingOf`), which every curve reaches
    var common = std.math.inf(f64);
    for (ls) |l| common = @min(common, l.reach);
    for (0..n) |i| {
        readings[i * n + i] = .{ .turn = .along_same };
        for (i + 1..n) |j| {
            const reading = readingOf(v, ls[i], ls[j], common);
            // One curve to every reading, or two readings of it that disagree: either order
            // would be the input's
            if (reading.untold or reading.turn == .along_same) return error.AtTolerance;
            readings[i * n + j] = reading;
            readings[j * n + i] = reading.reversed();
        }
    }
    // From the first reference whose order holds every reading. True readings sort to the
    // true order from any; those a pair told farther along breaks may hold about one curve
    // and not about another
    for (0..n) |r| {
        const about: About = .{ .readings = readings, .n = n, .r = r };
        if (!about.sortable()) continue;
        for (order, 0..) |*o, k| o.* = @intCast(k);
        std.mem.sort(u32, order, about, About.lessThan);
        if (consistentAbout(readings, order)) return;
    }
    return error.AtTolerance;
}

/// The curves about a vertex as they lie about one of them (`sortRead`).
pub const About = struct {
    /// The pairs' readings, `n` to a curve, and the reference.
    readings: []const Reading,
    n: usize,
    r: usize,

    fn from(self: About, i: usize) Reading {
        return self.readings[self.r * self.n + i];
    }

    /// Whether no two in one part, less than a half turn apart, are read straight on from
    /// each other: no order holds the reference and the two.
    fn sortable(self: About) bool {
        for (0..self.n) |i| for (i + 1..self.n) |j| {
            if (i == self.r or j == self.r) continue;
            if (self.from(i).part() == self.from(j).part() and self.readings[i * self.n + j].turn == .along_opposite) return false;
        };
        return true;
    }

    /// The reference first, then the others counter-clockwise from it. Never true both ways,
    /// whatever the readings, consistent or not: the parts, the way and the turn between the
    /// two are each antisymmetric in them, and the rest go by their places. (Two of one part
    /// read as opposite were each put first by a test of the one alone, and the sort's own
    /// check of it stopped a Debug build, find ls.)
    pub fn lessThan(self: About, i: u32, j: u32) bool {
        if (i == self.r or j == self.r) return i == self.r and j != self.r;
        const pi = self.from(i).part();
        const pj = self.from(j).part();
        const between = self.readings[i * self.n + j];
        // On the reference's two sides, or one opposite it and the other opposite that
        // one: by the parts
        if (pi != pj and (between.way == .opposite or (pi != .opposite and pj != .opposite))) return @backingInt(pi) < @backingInt(pj);
        return switch (between.turn) {
            .ccw => true,
            .cw => false,
            .along_same, .along_opposite => i < j,
        };
    }
};

/// Whether the cyclic order `order` holds every pair's reading: from each curve, along the
/// list, none counter-clockwise of it after one clockwise, and none opposite it before one
/// within an eighth turn counter-clockwise or after one within an eighth turn clockwise.
/// Every true order passes, and others may (`sortAbout`).
fn consistentAbout(readings: []const Reading, order: []const u32) bool {
    const n = order.len;
    for (0..n) |a| {
        const x = order[a];
        var past_opposite = false;
        var past_cw = false;
        var past_near_cw = false;
        for (1..n) |step| {
            const reading = readings[x * n + order[(a + step) % n]];
            switch (reading.part()) {
                .ccw => if (past_cw or (past_opposite and reading.way == .same)) return false,
                .opposite => {
                    if (past_near_cw) return false;
                    past_opposite = true;
                },
                .cw => {
                    past_cw = true;
                    past_near_cw = past_near_cw or reading.way == .same;
                },
            }
        }
    }
    return true;
}

/// Which way round `y` leaves `v` from `x`, two curves leaving it one way that have not
/// parted by the zone as far as their samples go (`orderAbout`), by the exact side of the
/// shorter's far end against the longer as the overlay runs it: an arc along its stored
/// circle (D26), the circle the cuts measure a vertex against (`paramOn`), read as its
/// chord or not (its chord stood 0.88 of a zone from the end of an arc tangent to it at
/// the vertex, its circle 1.34 zones, and the samples told the wrong side, find ls), and a
/// line along its own line; null where that end lies within the zone of it, which the cuts
/// read as on it (a cut, or past the longer's piece: three curves crossing pairwise
/// within the zone, each piece from one crossing ending on another's circle, cb), or, the
/// two as long, where each end's side disagrees with the other's. Unparted, the samples
/// say nothing of the side the curves part to: two circles tangent outside at a vertex
/// moved 2e6 out, welded 9.4e-6 off both, the shorter's piece 4.3e-3 long ending 1.5e-5
/// outside the longer's circle, past the zone and so cut nowhere on it, were walked as a
/// map of genus one where the samples decided (the overlay's ReleaseSafe session on
/// 9015ab26, eb; Leo, 2026-11-27: the stored circle is the one notion of where a piece
/// runs).
///
/// An end the other curve runs beside is asked first (`runsBeside`): more than the zone off
/// it there, it has the other on one side, whatever either does farther on. An end past
/// where the other stops is held against a circle nothing runs along: of two arcs of 158 and
/// 180 degrees, the inner half circle ended nearer the vertex, past the outer one's end and
/// within the zone of its circle, and told nothing, while the outer's end, moved 0.98 zones
/// out, stood 1.3 zones off the half circle (find mb). Where no such end tells, the
/// shorter's does.
///
/// The shorter is the one whose end is nearer the vertex, as the samples are read, never
/// the one of less length along itself: an arc 8.60 zones long and one read as its chord,
/// 8.31, end 8.20 and 8.31 zones off, and the farther end, held against the nearer arc's
/// circle past that arc, was within the zone of it (find ls). Two as far off to rounding
/// are both the shorter: of two 7.54 long, 1e-10 apart by the frame, the end of the one lay
/// within the zone of the other's circle and the other's 2.3 zones from its, and which was
/// asked, so the order, went by the frame. An arc past a half turn comes back, and its end
/// says nothing of the side it went out on: its circle's far side is asked in its place,
/// the farthest it goes (`Leaving.end`), and it is the shorter where that is nearer the
/// vertex. Neither end was asked of a pair with such an arc, and the sample decided, by a
/// chord up to two zones off the other's circle (find lz).
fn endSide(v: Vec2, x: Leaving, y: Leaving) ?f64 {
    // `x`'s end on the left of `y` puts `y` clockwise of `x`; `y`'s on the left of `x`,
    // counter-clockwise
    const x_side = -sideOf(v, y, x.end);
    const y_side = sideOf(v, x, y.end);
    return sideOfEnds(.{ runsBeside(v, y, x.end), runsBeside(v, x, y.end) }, x_side, y_side) orelse
        sideOfEnds(nearerEnds(x, y), x_side, y_side);
}

/// The side the ends `asked` tell, null where they tell none or not the same (`endSide`).
fn sideOfEnds(asked: [2]bool, x_side: f64, y_side: f64) ?f64 {
    const x_end = if (asked[0]) x_side else 0;
    const y_end = if (asked[1]) y_side else 0;
    if (x_end == 0 and y_end == 0) return null;
    if (x_end != 0 and y_end != 0 and x_end != y_end) return null;
    return if (x_end != 0) x_end else y_end;
}

/// Whether curve `c` leaving `v` runs beside `p`, the other's end: the foot of `p` on its
/// circle within its turn, as the cuts ask (`onArcStrictly`), or on its line between its
/// ends; and `p` no farther from `v` than `c` goes, by more than the welding moved the two
/// ends, a zone each. As far as both go, they cross every circle about `v` and the side of one
/// is their order; a zone or two past `c`'s end the other has not come round it, or the cuts
/// had made that end a vertex of it. Past that it may have: a line 1.1 zones long had the far
/// side of an arc of 1,075 zones beside it, 2,084 off, and was put on the arc's other side
/// (find mb's stars). A curve past a half turn has come back past where it goes, and has no
/// side there.
///
/// The two zones are an upper allowance, the most the welding can have moved the ends, and
/// no case is known that needs them to be no more. Measured on 2026-12-26: some allowance is
/// needed (with none an order of find mb's fails, arcs near half a circle with their ends off
/// it), and with 0, 1, 2, 3 or 5 zones the sheets of the star, wedge and lens oracles asked
/// were the same.
fn runsBeside(v: Vec2, c: Leaving, p: Vec2) bool {
    const welded = if (c.returns) 0 else 2 * c.zone;
    if (vec.distance2(p, v) > c.goes + welded) return false;
    if (c.circle) |arc| return onArcStrictly(v, c.last, arc, p);
    const along = vec.sub2(c.last, v);
    const foot = vec.dot2(vec.sub2(p, v), along);
    return foot > 0 and foot < vec.dot2(along, along);
}

/// Whether the far side of an arc past a half turn, the shorter of the two (`endSide`), lies
/// on the other side of the other curve's circle than their samples' `side` says. The two
/// are one point of the arc, held against the other as it is read and as the cuts read it,
/// and differ only where the other is read as its chord, which strays from its circle
/// (`Leaving.strays`), and the arc's far side lies between the two.
fn farSideDiffers(v: Vec2, x: Leaving, y: Leaving, side: f64) bool {
    const asked = nearerEnds(x, y);
    if (asked[0] and x.returns and (leftOf(v, y, x.end) < 0) != (side > 0)) return true;
    return asked[1] and y.returns and (leftOf(v, x, y.end) > 0) != (side > 0);
}

/// Which of two curves' ends are asked (`endSide`): the one nearer the vertex, both where
/// they are as far off to rounding.
fn nearerEnds(x: Leaving, y: Leaving) [2]bool {
    const tied = canonical.tieToRounding(.fromZone(@max(x.zone, y.zone)), x.goes, y.goes);
    return .{ tied or x.goes < y.goes, tied or y.goes < x.goes };
}

/// The side of `p` from curve `c` leaving `v`, as it runs: +1 left, −1 right, 0 within
/// the zone of it (as `paramOn` measures a vertex against a given edge: an arc's distance
/// from its stored circle, a line's from its line by the turn). Past the zone, exact: an
/// arc's by the point against its stored circle, the centre on its left when it turns
/// left, and outside it by its own at the point's distance, or its last, at its end or its
/// far side (`Leaving.end`), where that is nearer: a piece read as its chord goes as far as
/// its end was moved off its circle, past where the piece itself reaches; a line's by
/// `orient2d`. (Every point outside was taken for the side the arc turns from: of a loop
/// 1.1 zones in radius, one 2.5 zones off lay on its left, past where it comes back, find
/// lz.)
fn sideOf(v: Vec2, c: Leaving, p: Vec2) f64 {
    const off = if (c.circle) |arc| offCircle(arc, p) else offLine(v, c.end, p);
    if (off <= c.zone) return 0;
    return if (leftOf(v, c, p) > 0) 1 else -1;
}

/// More than 0 where `p` lies on the left of curve `c` leaving `v`, as it runs, and less
/// where on its right, however near it (`sideOf`).
fn leftOf(v: Vec2, c: Leaving, p: Vec2) f64 {
    const arc = c.circle orelse return predicates.orient2d(v, c.end, p);
    const inside = predicates.inCircle(arc.c, arc.r, p);
    if (inside > 0) return if (arc.ccw) inside else -inside;
    const from = vec.sub2(v, arc.c);
    const out = vec.sub2(c.end, arc.c);
    const last = vec.addScaled2(arc.c, out, arc.r / vec.length2(out));
    const d = vec.distance2(p, v);
    const beside = if (vec.distance2(last, v) <= d) last else circlePoint(arc, trig.atan2(from[1], from[0]), vec.length2(from) - arc.r, d);
    return predicates.orient2d(v, beside, p);
}

/// How a curve and a circle meet (`Overlay.contact`): not at all, at one touch, or at two
/// crossings.
const Contact = enum { apart, touch, crossing };

/// Where two edges' curves meet inside both (`Overlay.meetings`): two crossings at most, or
/// one touch, where the curves come within the zone of each other and neither goes over to
/// the other's far side (`Contact`).
const Found = struct {
    p: [2]Vec2 = undefined,
    n: usize = 0,
    touch: bool = false,

    fn add(self: *Found, p: Vec2) void {
        self.p[self.n] = p;
        self.n += 1;
    }

    fn touchAt(p: Vec2) Found {
        return .{ .p = .{ p, undefined }, .n = 1, .touch = true };
    }

    fn points(self: *const Found) []const Vec2 {
        return self.p[0..self.n];
    }
};

/// The circle about `c` of radius `r` in the sketch's plane.
pub fn flatCircle(c: Vec2, r: f64) curves.Circle {
    return .{ .c = .{ c[0], c[1], 0 }, .x = vec.X3, .y = vec.Y3, .r = r };
}

/// The direction from `arc`'s centre to the middle of its run from `a` to `b`.
fn middleOf(a: Vec2, b: Vec2, arc: Arc) Vec2 {
    const ra = vec.sub2(a, arc.c);
    const rb = vec.sub2(b, arc.c);
    const mid = vec.normalized2(vec.add2(ra, rb)) orelse vec.perp2(vec.normalized2(ra) orelse return .{ 1, 0 });
    return if (onArcStrictly(a, b, arc, vec.addScaled2(arc.c, mid, arc.r))) mid else vec.scale2(mid, -1);
}

/// Where two circles meet, built symmetrically in the two (`arcArc`): from the middle of
/// their centres, along the unit vector between them, by terms that swapping the circles
/// negates exactly (a difference of the same two numbers, a unit vector's components), so
/// the points have the same bits whichever circle comes first. Built from the first
/// circle's centre, they did not: a circle's two halves met a third circle exactly at the
/// smooth vertex between them, each half met with the third circle on the other side, and
/// the two builds of that crossing, 9e-16 apart, fell 3e-16 and 5e-16 either side of the vertex's
/// radius, each outside the half it was built with; the crossing was lost and the map was
/// not planar, the circle's seam left smooth on the third circle (the overlay fuzzer's
/// finds iu and iv, f546061a). OCCT sets one order for a pair of curve kinds and a swap
/// flag (research/occt.md); for two circles no order is needed.
const CircleMeeting = struct {
    /// The middle of the centres, the unit vector from the first centre to the second,
    /// the centres' distance and the radii.
    middle: Vec2,
    along: Vec2,
    dist: f64,
    r1: f64,
    r2: f64,

    /// The two crossings of crossing circles, the ends of their common chord
    /// (`CommonChord`). The same two points with the circles swapped, in the other order.
    fn crossings(self: CircleMeeting) [2]Vec2 {
        const chord = CommonChord.of(self.r1, self.r2, self.dist);
        const foot = vec.addScaled2(self.middle, self.along, chord.from_middle);
        const across = vec.perp2(self.along);
        return .{ vec.addScaled2(foot, across, chord.half), vec.addScaled2(foot, across, -chord.half) };
    }

    /// Midway between the nearest points of circles outside each other: `(r₁ − r₂)/2`
    /// along from the middle of the centres.
    fn touchOutside(self: CircleMeeting) Vec2 {
        return vec.addScaled2(self.middle, self.along, (self.r1 - self.r2) / 2);
    }

    /// Midway between the nearest points of one circle inside the other: `(r₁ + r₂)/2`
    /// from the middle of the centres, on the larger circle's side away from its centre
    /// (the radii differ, the centres more than the zone apart: `arcArc`).
    fn touchInside(self: CircleMeeting) Vec2 {
        const half = (self.r1 + self.r2) / 2;
        return vec.addScaled2(self.middle, self.along, if (self.r1 > self.r2) half else -half);
    }
};

/// `CircleMeeting` of two arcs' circles.
fn meetingOfCircles(a: Arc, b: Arc) CircleMeeting {
    const between = vec.sub2(b.c, a.c);
    const dist = vec.length2(between);
    return .{
        .middle = vec.scale2(vec.add2(a.c, b.c), 0.5),
        .along = vec.scale2(between, 1.0 / dist),
        .dist = dist,
        .r1 = a.r,
        .r2 = b.r,
    };
}

/// Whether circles `x` and `y` are about one centre, within the zone, and do not cross but by the
/// rounding of their coordinates (D27's band, as `Overlay.contact` reads a crossing): one circle, or
/// one round the other, the larger round the smaller. Their arcs meet nowhere by this (`arcArc`),
/// however near their rims come, so the map has no vertex to say which is outside where the rims
/// touch to rounding: the radii do (`roundOrder`).
fn roundOneCentre(x: Arc, y: Arc, zone: f64, source_size: f64) bool {
    const dist = vec.distance2(x.c, y.c);
    if (dist > zone) return false;
    if (predicates.circlePair(x.c, x.r, y.c, y.r) != .crossing) return true;
    const depth = @min((x.r + y.r) - dist, dist - @abs(x.r - y.r));
    return depth <= canonical.Comparison.distance(depth, 0, @max(source_size, circleReach(x), circleReach(y))).band;
}

/// Which of two circles that meet nowhere by `roundOneCentre` is round the other: positive where `x`
/// is, negative where `y` is, null where it does not say.
fn roundOrder(x: ?Arc, y: ?Arc, zone: f64, source_size: f64) ?f64 {
    const a = x orelse return null;
    const b = y orelse return null;
    if (a.r == b.r or !roundOneCentre(a, b, zone, source_size)) return null;
    return a.r - b.r;
}

/// How far `p` lies from `arc`'s circle: the measure a cut (`paramOn`) and the order
/// about a vertex (`sideOf`) read a vertex against an arc by, against the zone.
fn offCircle(arc: Arc, p: Vec2) f64 {
    return @abs(vec.length2(vec.sub2(p, arc.c)) - arc.r);
}

/// How far `p` lies from the line through `a` and `b`: its exact turn over the segment's
/// length, the same number whichever way the segment runs (`onLine`, `sideOf`).
fn offLine(a: Vec2, b: Vec2, p: Vec2) f64 {
    return @abs(predicates.orient2d(a, b, p)) / vec.distance2(a, b);
}

/// Which way round `y` leaves `v` from `x`, two arcs of one radius turning one way whose
/// samples leave `v` along one line to their rounding (`orderAbout`): by their tangents
/// at `v`, square to the radii from their circles' centres, the exact turn of the centres
/// about `v`; 0 for one circle. Equal bends are not one circle when the centres differ:
/// two round joins of radius 1.5 about corners 7e-5 apart, their arcs crossing at 4.7e-5
/// rad 3.6e6 out, left the crossing within the samples' rounding of each other, equal
/// bends read as one curve, unordered, and the faces between them were walked into the
/// outer boundary, a region of area 1.5 lost from an offset (the 2D chain fuzzer's find
/// ey on 73d5d8ee, the chain moved whole). The turn of two tangents is first order, the
/// bend second: the tangents tell the circles apart wherever their samples cannot.
fn tangentOrder(v: Vec2, x: Leaving, y: Leaving) f64 {
    const cx = (x.stored orelse return 0).c;
    const cy = (y.stored orelse return 0).c;
    // A circle turning left leaves `v` square to `v − c`, ccw; turning right, cw: the
    // tangents' cross is the radii's, `orient2d(v, cx, cy)`, for either way alike
    const turn = predicates.orient2d(v, cx, cy);
    if (turn == 0) return 0;
    return if (turn > 0) 1 else -1;
}

/// +1 when `x` bends further left than `y`, −1 further right, 0 alike.
fn bendOrder(x: Leaving, y: Leaving) f64 {
    const sx = bendSign(x);
    const sy = bendSign(y);
    if (sx != sy) return if (sx > sy) 1 else -1;
    if (sx == 0 or x.stored.?.r == y.stored.?.r) return 0;
    // Both left: the smaller radius bends further left; both right, the larger
    const tighter = x.stored.?.r < y.stored.?.r;
    return if (tighter == (sx > 0)) 1 else -1;
}

fn bendSign(x: Leaving) i2 {
    const arc = x.stored orelse return 0;
    if (arc.r == 0) return 0;
    return if (x.left) 1 else -1;
}

/// A segment's ends, the lesser by x then y first: the order a point built along it is
/// built in, whichever way it runs (`lineArc`, `lineLine`), and a point's place along it
/// measured (`paramOn`).
fn canonicalEnds(ends: [2]Vec2) [2]Vec2 {
    return if (vec.pointBefore2(ends[1], ends[0])) .{ ends[1], ends[0] } else ends;
}

/// Two segments' ends (`canonicalEnds`), the segments in the order of their lesser ends by x
/// then y: the order their crossing is built in, whichever is given first (`lineLine`). Two from
/// one point don't cross.
fn canonicalPair(p: [2]Vec2, q: [2]Vec2) [2][2]Vec2 {
    const x = canonicalEnds(p);
    const y = canonicalEnds(q);
    return if (vec.pointBefore2(y[0], x[0])) .{ y, x } else .{ x, y };
}

/// Where the segment between `ends` crosses a line, by the ends' turns about it, of opposite signs:
/// from the end nearer the line, and the middle of both where they are as near, as
/// `incidence.planeCrossing` takes an edge's crossing with a plane.
fn crossedAt(ends: [2]Vec2, turns: [2]f64) Vec2 {
    const from_first = vec.lerp2(ends[0], ends[1], turns[0] / (turns[0] - turns[1]));
    const from_last = vec.lerp2(ends[1], ends[0], turns[1] / (turns[1] - turns[0]));
    const off = [2]f64{ @abs(turns[0]), @abs(turns[1]) };
    if (off[0] == off[1]) return vec.lerp2(from_first, from_last, 0.5);
    return if (off[0] < off[1]) from_first else from_last;
}

/// Twice the signed area of the triangle `from`, `a`, `b`: a chord's share of its cycle's
/// area, about a point of the cycle so that the terms are as small as the cycle (the sum
/// is the same about any point, its rounding is not).
pub fn chordTerm(a: Vec2, b: Vec2, from: Vec2) f64 {
    return vec.cross2(vec.sub2(a, from), vec.sub2(b, from));
}

/// Twice the share a side from `a` to `b` has of its cycle's area (Green's theorem): the chord's
/// `a × b` about `from`, a point of the cycle (about the world's origin, a sliver 1e7 out summed
/// terms of 1e14 to an area of 0), plus an arc's segment `r² (θ − sin θ)` with the sign of its
/// turn. The one reading of it, the overlay's cycles' and the sheet built of them (`boolean.zig`).
pub fn pieceTerm(a: Vec2, b: Vec2, given: ?Arc, from: Vec2) f64 {
    const chord = chordTerm(a, b, from);
    const arc = given orelse return chord;
    const segment = arc.r * arc.r * curves.segmentTerm(arcSpan(a, b, arc).sweep);
    return chord + if (arc.ccw) segment else -segment;
}

pub fn arcSweep(a: Vec2, b: Vec2, arc: Arc) f64 {
    return arcSpan(a, b, arc).sweep;
}

/// Whether the arc from `a` to `b` turns less than a half turn, exactly one, more than one or
/// a whole turn: the one exact reading of it, by the side of `b` from the radius through `a`
/// (`orient2d` about the centre). Ends on one ray from the centre, the same point among them,
/// are a whole turn; an end at the centre has no ray, and its arc is read as half a turn.
fn halfTurnsOf(a: Vec2, b: Vec2, arc: Arc) enum { under, half, over, whole } {
    const turn = predicates.orient2d(arc.c, a, b);
    if (turn != 0) return if ((turn > 0) == arc.ccw) .under else .over;
    return if (vec.dot2(vec.sub2(a, arc.c), vec.sub2(b, arc.c)) > 0) .whole else .half;
}

/// The sine and the size of the cosine of half the turn from `a` to `b` about `arc`'s centre, by
/// the directions of the two from it, neither at it.
fn halfTurnSine(a: Vec2, b: Vec2, arc: Arc) f64 {
    return vec.distance2(rayTo(arc, a), rayTo(arc, b)) / 2;
}

fn halfTurnCosine(a: Vec2, b: Vec2, arc: Arc) f64 {
    return vec.length2(vec.add2(rayTo(arc, a), rayTo(arc, b))) / 2;
}

fn rayTo(arc: Arc, p: Vec2) Vec2 {
    const out = vec.sub2(p, arc.c);
    return vec.scale2(out, 1 / vec.length2(out));
}

/// Whether the arc from `a` to `b` turns less than a half turn, one to rounding, or more, a
/// whole turn among these: `halfTurnsOf` for a reading that must change at the half turn, where
/// an arc drawn as one is one whichever way its ends were rounded. Its centre stands
/// `r·|cos(turn/2)|` off the middle of its feet's chord, nothing at the half turn, and is known
/// to no better than the rounding of the centre's and the ends' coordinates
/// (`canonical.roundingAt` of the largest, `size`): within that the arc is half a turn.
fn halfTurnsTo(a: Vec2, b: Vec2, arc: Arc, size: f64) enum { under, half, over } {
    return switch (halfTurnsOf(a, b, arc)) {
        .half => .half,
        .whole => .over,
        .under, .over => |turns| if (arc.r * halfTurnCosine(a, b, arc) <= canonical.roundingAt(size)) .half else if (turns == .under) .under else .over,
    };
}

/// Whether the arc from `a` to `b` turns past a half turn (`halfTurnsTo`) and comes back
/// towards `a` (`Leaving.returns`). Its far side is then the farthest it goes, a point of the
/// circle and no vertex, so the reading does change at the half turn.
fn comesBack(a: Vec2, b: Vec2, arc: Arc, size: f64) bool {
    return halfTurnsTo(a, b, arc, size) == .over;
}

/// The arc's span from `a` to `b`. Whether it turns less than a half turn or more is the
/// side of `b` from the radius through `a`, exact (`orient2d` about the centre), never an
/// angle's size: the difference of the ends' angles is kept where it agrees, and where
/// its rounding put a short piece a hair behind its start (or a piece short of a whole
/// turn a hair past it) the angle between the ends' radii is taken, which is as precise
/// as they are. Ends on one ray from the centre, the same point among them, are a whole
/// turn. No slack tells a whole turn from none: a sweep under 1e-9 rad was read as one,
/// which a piece 5e-5 long of a circle of radius 1e5 has, and its face's area took in the
/// disc (the audit of 2026-11-22).
fn arcSpan(a: Vec2, b: Vec2, arc: Arc) Span {
    const start = trig.atan2(a[1] - arc.c[1], a[0] - arc.c[0]);
    const end = trig.atan2(b[1] - arc.c[1], b[0] - arc.c[0]);
    var sweep = @mod(if (arc.ccw) end - start else start - end, 2 * std.math.pi);
    switch (halfTurnsOf(a, b, arc)) {
        .half => sweep = std.math.pi,
        .whole => sweep = 2 * std.math.pi,
        .under, .over => |turns| {
            const short = turns == .under;
            if (short != (sweep < std.math.pi)) {
                const u = vec.sub2(a, arc.c);
                const v = vec.sub2(b, arc.c);
                const between = trig.atan2(@abs(vec.cross2(u, v)), vec.dot2(u, v));
                sweep = if (short) between else 2 * std.math.pi - between;
            }
        },
    }
    return .{ .start = start, .sweep = sweep, .ccw = arc.ccw };
}

/// Whether `p` lies within the arc's turn from `a` to `b` about its centre, strictly
/// between the ends' radii: for a counter-clockwise arc, within the counter-clockwise
/// turn from the radius through `a` to the radius through `b`. Exact, by `orient2d`
/// about the centre (D26): no angle decides, so there is no seam and no slack, and the
/// answer for a point a little off the circle (a welded vertex within the zone of it) is
/// the same whichever piece of the arc asks, which a test against the chord is not. A
/// point on an end's own radius is that end, or the rounding of one.
fn onArcStrictly(a: Vec2, b: Vec2, arc: Arc, p: Vec2) bool {
    return strictlyOnArc(a, b, arc, .{ .point = p });
}

/// `onArcStrictly` of the circle's highest or lowest point, decided by the ends' own
/// coordinates against the centre's (`Place`).
fn extremeOnArcStrictly(a: Vec2, b: Vec2, arc: Arc, extreme: Extreme) bool {
    return strictlyOnArc(a, b, arc, .{ .extreme = extreme });
}

fn strictlyOnArc(a: Vec2, b: Vec2, arc: Arc, place: Place) bool {
    if (!arc.ccw) return strictlyOnArc(b, a, .{ .c = arc.c, .r = arc.r, .ccw = true }, place);
    const c = arc.c;
    const turn = predicates.orient2d(c, a, b);
    // Within the minor turn from `a` to `b`, or not within the one from `b` to `a`
    if (turn > 0) return place.after(c, a) and place.before(c, b);
    if (turn < 0) return !(place.after(c, b) and place.before(c, a)) and !place.onRayThrough(c, a) and !place.onRayThrough(c, b);
    // `b` on `a`'s radius or opposite it: a half circle, or (the ends welded) a full one
    if (vec.dot2(vec.sub2(a, c), vec.sub2(b, c)) < 0) return place.after(c, a);
    return !place.onRayThrough(c, a);
}

/// A circle's highest or lowest point: straight above or below its centre.
const Extreme = enum { top, bottom };

/// What is asked of an arc's turn about its centre `c`: a point, by `orient2d`, or the
/// circle's highest or lowest point. An extreme is straight above or below the centre, so
/// which way round an end `q` is from it is which side of the centre's x the end's x is, a
/// comparison of two coordinates: the same comparison `ArcPieces` tells a piece's side by,
/// and one with no product in it to underflow, where `orient2d` of the extreme's point
/// multiplies the radius by the end's distance from the centre's x (0.25 times 5e-324,
/// the least double, rounds to nothing: the end reads as on the extreme's radius, no cut
/// is made at the extreme, and the piece from that end to the lowest point, the whole
/// west half, is told east by its end; the overlay fuzz target, 2026-11-20, bk).
const Place = union(enum) {
    point: Vec2,
    extreme: Extreme,

    /// Whether the place is strictly within the half turn counter-clockwise from the
    /// radius through `q`.
    fn after(self: Place, c: Vec2, q: Vec2) bool {
        return switch (self) {
            .point => |p| predicates.orient2d(c, q, p) > 0,
            .extreme => |extreme| if (extreme == .top) q[0] > c[0] else q[0] < c[0],
        };
    }

    /// Whether the place is strictly within the half turn clockwise from the radius
    /// through `q`.
    fn before(self: Place, c: Vec2, q: Vec2) bool {
        return switch (self) {
            .point => |p| predicates.orient2d(c, p, q) > 0,
            .extreme => |extreme| if (extreme == .top) q[0] < c[0] else q[0] > c[0],
        };
    }

    /// Whether the place lies on the ray from `c` through `q`.
    fn onRayThrough(self: Place, c: Vec2, q: Vec2) bool {
        return switch (self) {
            .point => |p| oneRay(q, p, c),
            .extreme => |extreme| q[0] == c[0] and (if (extreme == .top) q[1] > c[1] else q[1] < c[1]),
        };
    }
};

/// Whether `p` and `q` are one point at their exact bits.
pub fn sameBits(p: Vec2, q: Vec2) bool {
    return @as(u64, @bitCast(p[0])) == @as(u64, @bitCast(q[0])) and @as(u64, @bitCast(p[1])) == @as(u64, @bitCast(q[1]));
}

/// The point of `arc`'s circle opposite `p` through its centre, `p` off the circle by the zone
/// at most (to +x of the centre for the centre itself: a circle the zone in radius).
fn oppositeOn(arc: Arc, p: Vec2) Vec2 {
    const out = vec.normalized2(vec.sub2(p, arc.c)) orelse return .{ arc.c[0] + arc.r, arc.c[1] };
    return vec.addScaled2(arc.c, out, -arc.r);
}

/// The whole turns nearest `turn`, in radians; the fewer at a half turn.
fn wholeTurns(turn: f64) i32 {
    return @intFromFloat(@ceil(turn / std.math.tau - 0.5));
}

/// Which half turn of an arc from `a` the point `p` lies in, `p` strictly on the arc
/// (`onArcStrictly`): 0 in the first, 1 opposite `a` through the centre, 2 past it. With
/// `beforeOnArc` within one of them, the one order of points along an arc: by `orient2d`
/// about the centre, as an arc between two of them is read (`arcSpan`). Ordered by their
/// angles, two cuts 1.4 zones apart either side of the circle, on one ray from its centre to
/// a rounding of the angle and not exactly, came the other way round than their piece was
/// read: it ran the whole circle, a disc wound twice (the review of 2026-12-27, finding 1).
fn halfTurnOf(a: Vec2, arc: Arc, p: Vec2) f64 {
    const turn = predicates.orient2d(arc.c, a, p);
    if (turn == 0) return 1;
    return if ((turn > 0) == arc.ccw) 0 else 2;
}

/// Whether `p` comes before `q` along an arc of `arc`'s circle, both in one half turn of it
/// (`halfTurnOf`). Two on one ray from the centre, whose piece is their chord
/// (`Overlay.piece`), run outwards on a counter-clockwise arc and inwards on a clockwise one,
/// so that arcs run either way round are cut alike.
fn beforeOnArc(arc: Arc, p: Vec2, q: Vec2) bool {
    const turn = predicates.orient2d(arc.c, p, q);
    if (turn != 0) return (turn > 0) == arc.ccw;
    const dp = vec.distance2(p, arc.c);
    const dq = vec.distance2(q, arc.c);
    return if (arc.ccw) dp < dq else dq < dp;
}

/// The y-monotone pieces of an arc from `a` to `b`, with the heights of their ends: the
/// ends' own points at the arc's ends, never the circle's point at the end's angle, which
/// may differ by a rounding (2 − 1.2e-16 is the double below 2) while the edge beyond the
/// vertex counts the vertex by its point; the circle's top and bottom at the extremes
/// between. Pieces that short are kept: the half-open rule then agrees at every vertex.
/// A piece's side of the centre is told by its ends, exactly (D26): an end is a vertex or
/// an extreme, the extremes at the centre's x, and the arc is cut at an extreme just when
/// its ends lie strictly either side of it in x, both decided by the one comparison of an
/// end's x with the centre's (`Place`), so a piece's ends are never on opposite sides and
/// the first of them off the centre's x tells the side; a piece between
/// the two extremes, both at that x, is a half circle and lies where its arc runs that way
/// (a counter-clockwise arc goes down its west half). Never by the angle of its middle: a
/// piece 4.4e-16 wide between a vertex and the lowest point has its middle within a
/// rounding of straight below the centre, whose cosine is of either sign, and its two
/// half-edges read it on opposite sides (the overlay fuzz target, 2026-11-19, bj).
const ArcPieces = struct {
    /// The centre's x and the arc's sense: what a piece's side is told by.
    centre_x: f64,
    ccw: bool,
    cuts: [4]Cut,
    n: usize,
    at: usize = 0,

    const Cut = struct { x: f64, y: f64 };

    const Piece = struct {
        y0: f64,
        y1: f64,
        /// The ends' x, exact where an end is a vertex or an extreme.
        x0: f64,
        x1: f64,
        /// The side of the centre the piece lies on: which crossing of its circle it is
        /// at any height.
        side: predicates.Side,
    };

    fn init(a: Vec2, b: Vec2, arc: Arc) ArcPieces {
        var cuts: [4]Cut = undefined;
        var n: usize = 0;
        cuts[n] = .{ .x = a[0], .y = a[1] };
        n += 1;
        // Counter-clockwise from the east of the centre, and clockwise from the west, the top
        // comes first; from straight above or below it at most one of the two is on the arc
        const top_first = (a[0] > arc.c[0]) == arc.ccw;
        for ([2]Extreme{ if (top_first) .top else .bottom, if (top_first) .bottom else .top }) |extreme| {
            if (!extremeOnArcStrictly(a, b, arc, extreme)) continue;
            cuts[n] = .{ .x = arc.c[0], .y = if (extreme == .top) arc.c[1] + arc.r else arc.c[1] - arc.r };
            n += 1;
        }
        cuts[n] = .{ .x = b[0], .y = b[1] };
        n += 1;
        return .{ .centre_x = arc.c[0], .ccw = arc.ccw, .cuts = cuts, .n = n };
    }

    fn next(self: *ArcPieces) ?Piece {
        if (self.at + 1 >= self.n) return null;
        const c0 = self.cuts[self.at];
        const c1 = self.cuts[self.at + 1];
        self.at += 1;
        return .{ .y0 = c0.y, .y1 = c1.y, .x0 = c0.x, .x1 = c1.x, .side = self.sideOf(c0, c1) };
    }

    /// The far end of the piece that meets the one `next` just gave at that one's lower
    /// end: the piece after it when it ran down to that end (`descending`), the one before
    /// it when it ran up from it. Null when the lower end is the arc's own, no cut at an
    /// extreme of its circle.
    fn pastLowerEnd(self: *const ArcPieces, descending: bool) ?Vec2 {
        if (if (descending) self.at + 1 >= self.n else self.at < 2) return null;
        const cut = self.cuts[if (descending) self.at + 1 else self.at - 2];
        return .{ cut.x, cut.y };
    }

    fn sideOf(self: *const ArcPieces, c0: Cut, c1: Cut) predicates.Side {
        for ([_]f64{ c0.x, c1.x }) |x| {
            if (x != self.centre_x) return if (x > self.centre_x) .east else .west;
        }
        const descending = c0.y > c1.y;
        return if (descending == self.ccw) .west else .east;
    }
};

/// Whether the ray from `p` to +x crosses the arc an odd number of times: each y-monotone
/// piece counted on the half-open rule as a straight edge would be, the piece's x at the
/// height (`pieceCrossing`) against `p`'s by the exact predicate.
pub fn arcCrossings(a: Vec2, b: Vec2, arc: Arc, p: Vec2) bool {
    var pieces = ArcPieces.init(a, b, arc);
    var odd = false;
    while (pieces.next()) |piece| {
        if ((piece.y0 > p[1]) == (piece.y1 > p[1])) continue;
        const up = piece.y1 > piece.y0;
        const top: Vec2 = if (up) .{ piece.x1, piece.y1 } else .{ piece.x0, piece.y0 };
        const bottom: Vec2 = if (up) .{ piece.x0, piece.y0 } else .{ piece.x1, piece.y1 };
        if (compareCrossings(pieceCrossing(a, b, arc, piece.side, top, bottom, p[1]), .{ .point = p[0] }, p[1]) > 0) odd = !odd;
    }
    return odd;
}

/// What a nesting refuses: memory; a ray whose crossings have no nearest (`nearestOf`),
/// D27's `AtTolerance`; and a hole a piece at the zone of its chord to rounding nests in
/// one face read on its circle and in another read as its chord (`ReadingsDiffer`, D27 too:
/// `readAsChord`).
pub const NestError = error{ OutOfMemory, AtTolerance, ReadingsDiffer };

/// A segment of a cycle for `nestCycles`: from `a` to `b`, straight or along `arc`, run
/// by `cycle` with its region on the left; `beyond` is the cycle on its other side, when
/// known (the overlay's twin half-edge), else `UNBOUNDED`.
pub const Segment = struct {
    a: Vec2,
    b: Vec2,
    arc: ?Arc = null,
    cycle: u32,
    beyond: u32 = UNBOUNDED,
    /// Where the segment leaves `a` and `b` in the overlay's order about each (`slot` of
    /// the half-edge leaving the vertex along it), when it is the overlay's: two segments
    /// tied on the nesting ray at a vertex they share are ordered by these, the order the
    /// cycles were walked by. `NO_SLOT` when unknown.
    slot_a: u32 = NO_SLOT,
    slot_b: u32 = NO_SLOT,
};

/// The cycle each clockwise cycle lies in, into `owner`: the index of a counter-clockwise
/// cycle, or `UNBOUNDED` for a hole of the plane (and for the counter-clockwise cycles
/// themselves). Cycle `i` is `segments[starts[i]..starts[i + 1]]`, of signed area
/// `areas[i]`. By the textbook rule (BKOS §2.3), exact where the probe point was not:
/// the region just left of a hole's leftmost (then lowest) vertex is the hole's face,
/// since the hole lies to that vertex's right with its corner within the closed right
/// half-plane; the ray from the vertex to −x, just above it (the half-open rule), reaches
/// the nearest segment it crosses, and the face is on that segment's left when the
/// segment runs down through the ray, else beyond it. Where the ray meets a vertex,
/// the segments up from it tie at its x, and the most clockwise of them (the tangent,
/// then the bend) bounds the region east of it. A clockwise cycle found that way lies in
/// the same face and reaches further left, so the owners resolve in a bounded chain.
/// The hole's own component (`Component`) is east of that vertex, all of it, so its segments
/// are no hits of the ray whatever a rounding says of them: an arc ending a zone past its
/// circle's west extreme lay a rounding west of the vertex, and the one outer boundary of a
/// sheet was nested in its own face, in one frame of ten (the test of circle splits,
/// 2026-12-29).
/// `AtTolerance` where a ray's crossings have no nearest (`nearestOf`).
pub fn nestCycles(allocator: std.mem.Allocator, segments: []const Segment, starts: []const u32, areas: []const f64, zone: f64, source_size: f64, owner: []u32) NestError!void {
    const n = areas.len;
    const parent = try allocator.alloc(u32, n);
    defer allocator.free(parent);
    const components = try componentsOf(allocator, segments, n);
    defer allocator.free(components);
    var search = try NestSearch.init(allocator, if (segments.len > SCAN_MOST) segments else &.{}, source_size);
    defer search.deinit(allocator);
    // A piece whose bulge from its chord is the zone to rounding is read both ways, on its
    // circle and as its chord, as the map's order reads it (`sortAbout`): the hole is
    // refused only where the two readings nest it otherwise
    var at_tolerance = false;
    for (segments) |s| at_tolerance = at_tolerance or (s.arc != null and chordVerdict(s, zone, source_size) == .at_tolerance);
    for (0..n) |i| {
        owner[i] = UNBOUNDED;
        parent[i] = UNBOUNDED;
        if (areas[i] > 0) continue;
        parent[i] = try holeParent(allocator, &search, segments, starts, components, i, zone, source_size, false);
    }
    for (0..n) |i| owner[i] = ownerOf(parent, areas, i);
    if (!at_tolerance) return;
    // Read as chords, each hole's owner the same: compared by the face each resolves to,
    // never the cycle its ray meets first, which may be another hole of the same face
    for (0..n) |i| {
        if (areas[i] > 0) continue;
        parent[i] = try holeParent(allocator, &search, segments, starts, components, i, zone, source_size, true);
    }
    for (0..n) |i| if (ownerOf(parent, areas, i) != owner[i]) return error.ReadingsDiffer;
}

/// The cycles one component of the map runs, each named by one of them (`of`, by cycle):
/// cycles either side of a segment (`Segment.beyond`) are of one component, and a cycle
/// nothing is known beyond is one alone. A ray from the leftmost point of `own` meets none
/// of its segments.
const Component = struct {
    of: []const u32 = &.{},
    own: u32 = UNBOUNDED,
    /// The circle the ray starts on, where its start is no corner (`roundThrough`).
    round: ?Arc = null,

    fn holds(self: Component, s: Segment) bool {
        return self.own != UNBOUNDED and self.of[s.cycle] == self.own;
    }
};

/// Each of the `n` cycles' component, as `Component` names them.
fn componentsOf(allocator: std.mem.Allocator, segments: []const Segment, n: usize) error{OutOfMemory}![]u32 {
    const of = try allocator.alloc(u32, n);
    union_find.alone(of);
    for (segments) |s| {
        if (s.beyond == UNBOUNDED) continue;
        union_find.unite(of, s.cycle, s.beyond);
    }
    union_find.flatten(of);
    return of;
}

/// The counter-clockwise cycle clockwise cycle `i` lies in by `parent` (each hole's cycle
/// its ray meets first, `holeParent`), followed through holes to a face, `UNBOUNDED` for a
/// hole of the plane and for a counter-clockwise cycle (`nestCycles`).
fn ownerOf(parent: []const u32, areas: []const f64, i: usize) u32 {
    if (areas[i] > 0) return UNBOUNDED;
    var within = parent[i];
    var steps: usize = 0;
    while (within != UNBOUNDED and areas[within] <= 0) : (steps += 1) {
        // A chain of holes reaches further left each step and cannot loop; bounded all
        // the same, so that no input can make this spin
        if (steps > parent.len) return UNBOUNDED;
        within = parent[within];
    }
    return within;
}

/// The cycle the ray from clockwise cycle `i`'s leftmost point first meets has its region
/// (`nestCycles`), `UNBOUNDED` for none: each piece read as the map's order reads it, on
/// its circle or as its chord (`readAsChord`), a piece at the zone of its chord to
/// rounding as its chord where `chord_at_tolerance`.
fn holeParent(allocator: std.mem.Allocator, search: *NestSearch, segments: []const Segment, starts: []const u32, components: []const u32, i: usize, zone: f64, source_size: f64, chord_at_tolerance: bool) NestError!u32 {
    // The cycle's leftmost point: a vertex, or an arc's west extreme when the arc
    // bulges past its ends. The point is compared with the crossings as what it is:
    // a vertex by its own x, an extreme as the arc's own crossing there (its x as a
    // number is a rounding of `cx − r`, which the exact comparison would put a hair
    // off the arc's crossing).
    // An extreme within the zone of the arc's end is that end, as the welding has it:
    // every edge leaving the vertex crosses the ray there a rounding to either side of
    // the extreme, and one taken for a hit to its west nests the cycle in its own
    // region (the overlay fuzz target, 2026-11-12: a circle's west extreme a rounding
    // below the vertex its half and a lens arc leave, the lens arc's radius rounded to
    // cross west of it, a component's outer boundary a hole of one of its faces)
    const its = segments[starts[i]..starts[i + 1]];
    var v = its[0].a;
    var v_at: Crossing = .{ .point = v[0] };
    var v_round = roundThrough(its, 0);
    for (its, 0..) |s, k| {
        if (vec.pointBefore2(s.a, v)) {
            v = s.a;
            v_at = .{ .point = v[0] };
            v_round = roundThrough(its, k);
        }
        if (s.arc) |arc| if (!readAsChord(s, zone, source_size, chord_at_tolerance)) {
            const west: Vec2 = .{ arc.c[0] - arc.r, arc.c[1] };
            const at_end = vec.distance2(west, s.a) <= zone or vec.distance2(west, s.b) <= zone;
            if (!at_end and onArcStrictly(s.a, s.b, arc, west) and vec.pointBefore2(west, v)) {
                v = west;
                v_at = .{ .arc = .{ .c = arc.c, .r = arc.r, .side = .west } };
                v_round = arc;
            }
        };
    }
    const own: Component = .{ .of = components, .own = components[i], .round = v_round };
    const nearest = if (segments.len > SCAN_MOST) try search.nearest(allocator, v, v_at, own, zone, source_size, chord_at_tolerance) else try nearestRead(allocator, segments, v, v_at, own, zone, source_size, chord_at_tolerance);
    return if (nearest) |hit| hit.cycle else UNBOUNDED;
}

/// The circle a cycle (`its` segments, head to tail) goes on along through the start of its `k`th
/// segment, no corner but where a whole circle is cut; null at any other vertex.
fn roundThrough(its: []const Segment, k: usize) ?Arc {
    const after = its[k].arc orelse return null;
    const before = its[if (k == 0) its.len - 1 else k - 1].arc orelse return null;
    return if (oneCircle(before, after)) after else null;
}

/// How a piece of the nesting stands to its chord: `chordOf`, as the map's order
/// reads a piece as its chord by (`leavingAt`), at the overlay's size (`pieceSize`).
fn chordVerdict(s: Segment, zone: f64, source_size: f64) canonical.Verdict {
    return chordOf(s.a, s.b, s.arc.?, zone, pieceSize(s.a, s.b, s.arc, source_size));
}

/// Whether the nesting reads segment `s` as its chord, a line between its ends, as the
/// map's order reads it (`leavingAt`): a line, or an arc within the zone of its chord; at
/// the zone to rounding as `chord_at_tolerance` says (both readings asked, `nestCycles`).
/// Read on its stored circle, a piece whose welded end lay half a zone off it crossed a
/// hole's ray west of the cycle's leftmost vertex where its chord, and the order about its
/// ends, put it east: a component's outer boundary nested in a sliver face of its own, every
/// face labelled 0 (find ke's family, the band of an arc touched outside by a join's pie
/// turned 13π/12).
fn readAsChord(s: Segment, zone: f64, source_size: f64, chord_at_tolerance: bool) bool {
    if (s.arc == null) return true;
    return switch (chordVerdict(s, zone, source_size)) {
        .same => true,
        .apart => false,
        .at_tolerance => chord_at_tolerance,
    };
}

/// The nearest crossing of a hole's ray (`nestCycles`), found among the segments nearest
/// its vertex first and in time near the logarithm of their count: the segments in a tree
/// of their boxes (`bvh`), searched from the greatest x down, west of the vertex and
/// across its height alone. The hit kept is the one `consider`, run over every segment
/// the ray crosses in their order, keeps: the search keeps every crossing hit until the
/// segment next in line (or a node) lies, box and all, west of the westmost crossing
/// kept and of every end of a hit kept that the overlay's order knows (a slot). Each
/// segment left then crosses west of every hit kept and shares no vertex with one, so
/// `consider` takes every kept hit over it whichever comes first (`orderAtSharedVertex`
/// is null for them and the exact crossings decide), and the hit `consider` keeps over
/// all the segments is the one it keeps over the kept hits alone, folded in the
/// segments' order. A segment's box holds every crossing it can make: an arc's is its
/// circle's, rounded outward, with its ends.
const NestSearch = struct {
    segments: []const Segment,
    tree: bvh_mod.Bvh,
    queue: std.PriorityQueue(Entry, void, Entry.order) = .empty,
    hits: std.ArrayList(Kept) = .empty,

    /// A node of the tree, or a segment (`item`), by its box's greatest x.
    const Entry = struct {
        x: f64,
        index: u32,
        item: bool,

        fn order(_: void, a: Entry, b: Entry) std.math.Order {
            if (a.x != b.x) return if (a.x > b.x) .lt else .gt;
            if (a.item != b.item) return if (a.item) .lt else .gt;
            return std.math.order(a.index, b.index);
        }
    };

    /// A hit of segment `segment`, in the order its pieces come.
    const Kept = struct { segment: u32, hit: Hit };

    fn init(allocator: std.mem.Allocator, segments: []const Segment, source_size: f64) error{OutOfMemory}!NestSearch {
        const boxes = try allocator.alloc(Box3, segments.len);
        defer allocator.free(boxes);
        for (segments, boxes) |s, *box| box.* = boxOfSegment(s, source_size);
        return .{ .segments = segments, .tree = try bvh_mod.Bvh.build(allocator, boxes) };
    }

    fn deinit(self: *NestSearch, allocator: std.mem.Allocator) void {
        self.tree.deinit(allocator);
        self.queue.deinit(allocator);
        self.hits.deinit(allocator);
    }

    /// The hit `consider` keeps for the ray from `v` (`v_at` as the crossings compare it)
    /// to −x, or null when it crosses nothing but `own`.
    fn nearest(self: *NestSearch, allocator: std.mem.Allocator, v: Vec2, v_at: Crossing, own: Component, zone: f64, source_size: f64, chord_at_tolerance: bool) NestError!?Hit {
        self.queue.clearRetainingCapacity();
        self.hits.clearRetainingCapacity();
        // The search, and each node and segment it takes from the queue
        work.add(.overlay_nest, 1);
        if (self.tree.nodes.len == 0) return null;
        const y = v[1];
        if (meetsRay(self.tree.nodes[0].box, v, v_at)) try self.queue.push(allocator, .{ .x = self.tree.nodes[0].box.max[0], .index = 0, .item = false });
        // The westmost crossing kept, and the westmost end of a hit kept with a slot
        var westmost: ?Crossing = null;
        var west_end = std.math.inf(f64);
        while (self.queue.pop()) |entry| {
            work.add(.overlay_nest, 1);
            if (westmost) |w| if (entry.x < west_end and compareCrossings(.{ .point = entry.x }, w, y) < 0) break;
            if (entry.item) {
                if (own.holds(self.segments[entry.index])) continue;
                const from = self.hits.items.len;
                try hitsOf(allocator, self.segments[entry.index], entry.index, v, v_at, own.round, zone, source_size, readAsChord(self.segments[entry.index], zone, source_size, chord_at_tolerance), &self.hits);
                for (self.hits.items[from..]) |kept| {
                    const hit = kept.hit;
                    if (westmost == null or compareCrossings(hit.at, westmost.?, y) < 0) westmost = hit.at;
                    for ([_]Hit.End{ hit.ends(true, y)[0], hit.ends(false, y)[0], .{ .at = hit.past, .slot = hit.slot_past } }) |end| {
                        if (end.slot != NO_SLOT) west_end = @min(west_end, end.at[0]);
                    }
                }
                continue;
            }
            const node = self.tree.nodes[entry.index];
            if (node.isLeaf()) {
                for (self.tree.items[node.right..][0..node.count]) |item| {
                    const box = self.tree.boxes[item];
                    if (meetsRay(box, v, v_at)) try self.queue.push(allocator, .{ .x = box.max[0], .index = item, .item = true });
                }
                continue;
            }
            for ([_]u32{ entry.index + 1, node.right }) |child| {
                const box = self.tree.nodes[child].box;
                if (meetsRay(box, v, v_at)) try self.queue.push(allocator, .{ .x = box.max[0], .index = child, .item = false });
            }
        }
        // In the segments' order, each one's pieces in theirs, as the scan met them
        std.mem.sort(Kept, self.hits.items, {}, struct {
            fn lessThan(_: void, a: Kept, b: Kept) bool {
                return a.segment < b.segment;
            }
        }.lessThan);
        return nearestOf(self.hits.items, y, zone, source_size);
    }

    /// Whether a box may hold a crossing of the ray from `v` to −x: across its height (one
    /// end above it, the other at or below), and not wholly at or east of the vertex.
    fn meetsRay(box: Box3, v: Vec2, v_at: Crossing) bool {
        if (!(box.max[1] > v[1] and box.min[1] <= v[1])) return false;
        return compareCrossings(.{ .point = box.min[0] }, v_at, v[1]) < 0;
    }

    /// A segment's box: its ends, and an arc's circle, rounded outward, so it holds every
    /// crossing of the circle the exact predicates take and every extreme its pieces are
    /// cut at. By twice the band two circles one round the other may cross by too
    /// (`roundOneCentre`): the larger may come a rounding inside the smaller, or a point of it.
    fn boxOfSegment(s: Segment, source_size: f64) Box3 {
        var box = Box3.ofPoint(.{ s.a[0], s.a[1], 0 });
        box.grow(.{ s.b[0], s.b[1], 0 });
        if (s.arc) |arc| {
            const past = arc.r + 2 * canonical.Comparison.distance(0, 0, @max(source_size, circleReach(arc))).band;
            const inf = std.math.inf(f64);
            box.grow(.{ std.math.nextAfter(f64, arc.c[0] - past, -inf), std.math.nextAfter(f64, arc.c[1] - past, -inf), 0 });
            box.grow(.{ std.math.nextAfter(f64, arc.c[0] + past, inf), std.math.nextAfter(f64, arc.c[1] + past, inf), 0 });
        }
        return box;
    }
};

/// The hit `consider` keeps over every segment the ray from `v` crosses, in their order:
/// what `NestSearch.nearest` finds without the scan, taken for a few segments
/// (`SCAN_MOST`), and by the tests that hold the two alike.
pub fn nearestByScan(allocator: std.mem.Allocator, segments: []const Segment, v: Vec2, v_at: Crossing, zone: f64, source_size: f64) NestError!?Hit {
    return nearestRead(allocator, segments, v, v_at, .{}, zone, source_size, false);
}

/// `nearestByScan`, but for the segments of `own`, a piece at the zone of its chord to
/// rounding read as its chord where `chord_at_tolerance` (`readAsChord`).
fn nearestRead(allocator: std.mem.Allocator, segments: []const Segment, v: Vec2, v_at: Crossing, own: Component, zone: f64, source_size: f64, chord_at_tolerance: bool) NestError!?Hit {
    var hits: std.ArrayList(NestSearch.Kept) = .empty;
    defer hits.deinit(allocator);
    work.add(.overlay_nest, segments.len);
    for (segments, 0..) |s, index| if (!own.holds(s)) try hitsOf(allocator, s, @intCast(index), v, v_at, own.round, zone, source_size, readAsChord(s, zone, source_size, chord_at_tolerance), &hits);
    return nearestOf(hits.items, v[1], zone, source_size);
}

/// The hit the search finds for the ray from `v` (`v_at`) over `segments`, as
/// `nestCycles` asks it.
pub fn nearestBySearch(allocator: std.mem.Allocator, segments: []const Segment, v: Vec2, v_at: Crossing, zone: f64, source_size: f64) NestError!?Hit {
    var search = try NestSearch.init(allocator, segments, source_size);
    defer search.deinit(allocator);
    return search.nearest(allocator, v, v_at, .{}, zone, source_size, false);
}

/// The crossings of the ray from `v` (`v_at`) to −x that segment `s`, the `index`th,
/// makes, one per piece it crosses there in their order, onto `out`: an arc read as its
/// chord where `chord` (`readAsChord`), its circle kept for the order about its ends.
fn hitsOf(allocator: std.mem.Allocator, s: Segment, index: u32, v: Vec2, v_at: Crossing, round: ?Arc, zone: f64, source_size: f64, chord: bool, out: *std.ArrayList(NestSearch.Kept)) error{OutOfMemory}!void {
    if (s.arc) |arc| if (!chord) {
        var pieces = ArcPieces.init(s.a, s.b, arc);
        while (pieces.next()) |piece| {
            // The piece's ends: the arc's own ends, or extremes of its circle (no
            // vertex there), an extreme within the zone of the arc's end taken for
            // that end, as the welding has it (`weldedEnd`)
            const descending = piece.y0 > piece.y1;
            const cut_top: Vec2 = if (descending) .{ piece.x0, piece.y0 } else .{ piece.x1, piece.y1 };
            const cut_bottom: Vec2 = if (descending) .{ piece.x1, piece.y1 } else .{ piece.x0, piece.y0 };
            const top = weldedEnd(s, cut_top, zone);
            const bottom = weldedEnd(s, cut_bottom, zone);
            if ((top[1] > v[1]) == (bottom[1] > v[1])) continue;
            const where = pieceCrossing(s.a, s.b, arc, piece.side, top, bottom, v[1]);
            if (roundOrder(arc, round, zone, source_size)) |order| {
                if (order < 0 or piece.side == .east) continue;
            } else if (compareCrossings(where, v_at, v[1]) >= 0) continue;
            // The tangent up from the crossing, and which way the arc bends
            // going up: a counter-clockwise arc turns left (west)
            const at: Vec2 = .{ crossingX(where, v[1]), v[1] };
            const slot_top = slotAt(s, top);
            const slot_bottom = slotAt(s, bottom);
            // Up from an extreme of its circle on the ray (its lowest point): the
            // arc goes on past it, to where its other piece there ends
            const past: ?Vec2 = if (bottom[1] == v[1]) pieces.pastLowerEnd(descending) else null;
            const radial = vec.sub2(at, arc.c);
            var up = Vec2{ -radial[1], radial[0] };
            // Level at the circle's lowest point: the piece on the east half leaves
            // it east, the west one west (its top can be straight above the lowest
            // point, a half-turn round: the overlay fuzz target, 2026-11-13)
            if (up[1] < 0 or (up[1] == 0 and (up[0] > 0) != (piece.side == .east))) up = vec.scale2(up, -1);
            const up_ccw = if (descending) !arc.ccw else arc.ccw;
            const bend = if (up_ccw) -1 / arc.r else 1 / arc.r;
            try out.append(allocator, .{ .segment = index, .hit = .{ .at = where, .up = up, .bend = bend, .top = top, .bottom = bottom, .slot_top = slot_top, .slot_bottom = slot_bottom, .past = past orelse bottom, .slot_past = if (past) |end| slotAt(s, end) else NO_SLOT, .cycle = if (descending) s.cycle else s.beyond, .a = s.a, .b = s.b, .arc = s.arc, .side = piece.side } });
        }
        return;
    };
    if ((s.a[1] > v[1]) == (s.b[1] > v[1])) return;
    const where: Crossing = if (v[1] == s.a[1]) .{ .point = s.a[0] } else if (v[1] == s.b[1]) .{ .point = s.b[0] } else .{ .line = .{ .a = s.a, .b = s.b } };
    if (compareCrossings(where, v_at, v[1]) >= 0) return;
    const descending = s.a[1] > s.b[1];
    const up = if (descending) vec.sub2(s.a, s.b) else vec.sub2(s.b, s.a);
    const top = if (descending) s.a else s.b;
    const bottom = if (descending) s.b else s.a;
    try out.append(allocator, .{ .segment = index, .hit = .{ .at = where, .up = up, .bend = 0, .top = top, .bottom = bottom, .slot_top = if (descending) s.slot_a else s.slot_b, .slot_bottom = if (descending) s.slot_b else s.slot_a, .cycle = if (descending) s.cycle else s.beyond, .a = s.a, .b = s.b, .arc = s.arc, .chord = s.arc != null } });
}

/// Where a segment crosses the ray's height, as the exact predicates compare it
/// (`compareCrossings`): a vertex or an extreme on the ray by its own x, else the line
/// through two points or the `side` crossing of a circle, never a computed x.
pub const Crossing = union(enum) {
    point: f64,
    line: struct { a: Vec2, b: Vec2 },
    arc: struct { c: Vec2, r: f64, side: predicates.Side },
};

/// Where a y-monotone piece of the arc from `a` to `b` on `side` of its circle, from
/// `bottom` up to `top`, crosses height `y` (`bottom` on or below it, `top` above): the
/// circle's crossing there, or the piece's end where that crossing lies past it, before
/// the piece starts. The welding leaves an end of the arc up to the zone off its stored
/// circle, and where the circle runs nearly level that is a long way along it: the half
/// zone between a cap's end and its arc's circle, sloping 1.3e-4, was 0.05 west of the end.
/// A hole's ray level with the end to rounding, from a vertex 0.05 west of it (the tip of
/// the cap past the box it lies on, within the zone of its chord there), met the arc west
/// of the vertex, on a stretch the arc does not have, and nested the outer boundary in a
/// face of its own: the union of the box and the cap was empty at the half turn whose
/// computed sine put the end 6e-18 under the vertex, and right at the others (find ln).
/// Going away from the centre's height a circle's side comes nearer the centre's x and
/// going to it leaves it, so past an end on the same half the crossing lies the one way
/// from the end or the other, exactly compared.
fn pieceCrossing(a: Vec2, b: Vec2, arc: Arc, side: predicates.Side, top: Vec2, bottom: Vec2, y: f64) Crossing {
    if (y == bottom[1]) return .{ .point = bottom[0] };
    const on_circle: Crossing = .{ .arc = .{ .c = arc.c, .r = arc.r, .side = side } };
    const outward: f64 = if (side == .east) 1 else -1;
    for ([_]Vec2{ bottom, top }) |end| {
        // An extreme of the circle is on it
        if (!sameBits(end, a) and !sameBits(end, b)) continue;
        const upper = y >= arc.c[1] and end[1] >= arc.c[1];
        const lower = y <= arc.c[1] and end[1] <= arc.c[1];
        if (!upper and !lower) continue;
        const farther_out = compareCrossings(on_circle, .{ .point = end[0] }, y) * outward;
        const away = if (upper) y > end[1] else y < end[1];
        if (if (away) farther_out > 0 else farther_out < 0) return .{ .point = end[0] };
    }
    return on_circle;
}

/// The sign of `p − q` in x at height `y`, exact. A point is the crossing of a circle of
/// no radius through it, which the predicates take as it is.
fn compareCrossings(p: Crossing, q: Crossing, y: f64) f64 {
    return switch (p) {
        .point => |x| switch (q) {
            .point => |xq| if (x > xq) 1 else if (x < xq) -1 else 0,
            .line => |l| predicates.compareArcXWithLine(.{ x, y }, 0, .east, y, l.a, l.b).?,
            .arc => |c| -predicates.compareArcX(c.c, c.r, c.side, .{ x, y }, 0, .east, y),
        },
        .line => |l| switch (q) {
            .point, .arc => -compareCrossings(q, p, y),
            .line => |m| predicates.compareLineX(y, l.a, l.b, m.a, m.b).?,
        },
        .arc => |c| switch (q) {
            .point => |xq| predicates.compareArcX(c.c, c.r, c.side, .{ xq, y }, 0, .east, y),
            .line => |l| predicates.compareArcXWithLine(c.c, c.r, c.side, y, l.a, l.b).?,
            .arc => |d| predicates.compareArcX(c.c, c.r, c.side, d.c, d.r, d.side, y),
        },
    };
}

/// The crossing's x at height `y`, as a number: for the sample along the segment, never
/// for a comparison.
fn crossingX(c: Crossing, y: f64) f64 {
    return switch (c) {
        .point => |x| x,
        .line => |l| l.a[0] + (y - l.a[1]) * (l.b[0] - l.a[0]) / (l.b[1] - l.a[1]),
        .arc => |a| {
            const dy = y - a.c[1];
            const dx = @sqrt(@max(a.r * a.r - dy * dy, 0));
            return if (a.side == .east) a.c[0] + dx else a.c[0] - dx;
        },
    };
}

/// A crossing of the ray from a hole's leftmost vertex to −x.
pub const Hit = struct {
    at: Crossing,
    /// The tangent up from the crossing along the segment (any length), and how the
    /// segment bends going up: the signed curvature, positive bending east (right).
    up: Vec2,
    bend: f64,
    /// The segment's (or arc piece's) ends above the ray and at or below it, exactly as
    /// given: two segments that tie meet at one of them.
    top: Vec2,
    bottom: Vec2,
    /// Where the segment leaves each of those ends in the overlay's order about it, or
    /// `NO_SLOT` (an arc piece's end at an extreme, a segment not the overlay's).
    slot_top: u32 = NO_SLOT,
    slot_bottom: u32 = NO_SLOT,
    /// For an arc's piece up from an extreme of its circle on the ray (its lowest point,
    /// no vertex): where the arc's other piece at that point ends, and the arc's slot
    /// there, or `NO_SLOT` when that is the circle's other extreme. The two pieces meet
    /// the ray at the one point with only the inside of their circle between them, where
    /// no segment that crosses the ray passes: one that shares an end with either piece is
    /// on the same side of both, and is ordered against both about that end.
    past: Vec2 = .{ 0, 0 },
    slot_past: u32 = NO_SLOT,
    /// The cycle whose region is just east of the crossing.
    cycle: u32,
    /// The whole segment the hit is of, from `a` to `b` (along `arc`): the curve that
    /// leaves each of its vertices, as the overlay ordered it there (`orderAtSharedVertex`).
    a: Vec2,
    b: Vec2,
    arc: ?Arc = null,
    /// Which side of its circle an arc's piece is on; null for a line, or an arc read as its chord.
    side: ?predicates.Side = null,
    /// Whether the nesting read the arc as its chord (`readAsChord`): it leaves its
    /// vertices so too.
    chord: bool = false,

    /// A vertex the hit's segment leaves, with its slot there.
    const End = struct { at: Vec2, slot: u32 };

    /// The segment's vertices above the ray at `y` (`above`) or at or below it, with the
    /// slots it leaves them by: the piece's own end, and the arc's end past an extreme on
    /// the ray (`past`).
    fn ends(self: Hit, above: bool, y: f64) [2]End {
        const own: End = if (above) .{ .at = self.top, .slot = self.slot_top } else .{ .at = self.bottom, .slot = self.slot_bottom };
        const beyond: End = .{ .at = self.past, .slot = if ((self.past[1] > y) == above) self.slot_past else NO_SLOT };
        return .{ own, beyond };
    }

    /// The segment as it leaves its vertex `at`, one of its ends (`leaving`).
    fn leavingFrom(self: Hit, at: Vec2, zone: f64, source_size: f64) Leaving {
        // At the size the overlay's order reads the piece at (`Overlay.leavingOf`)
        const size = pieceSize(self.a, self.b, self.arc, source_size);
        const back: ?Arc = if (self.arc) |c| .{ .c = c.c, .r = c.r, .ccw = !c.ccw } else null;
        const from_a = sameBits(at, self.a);
        const from = if (from_a) self.a else self.b;
        const to = if (from_a) self.b else self.a;
        const arc = if (from_a) self.arc else back;
        if (self.chord) return asChord(from, to, arc, zone);
        return leavingAt(from, to, arc, zone, size);
    }
};

/// The hit of `hits` (a ray's crossings at height `y`) that none is nearer than
/// (`nearer`): what `consider` keeps folded over them, then read against every one. The
/// reading is not a total order: two segments sharing a vertex are ordered about it, two
/// that do not by their exact crossings, and where the ray passes within the zone of the
/// vertices of a cluster smaller than the zone the two disagree around a cycle of hits,
/// so the hit kept was whichever the fold met last, the input's order: refused
/// `AtTolerance` (D27), as `sortAbout` refuses an order about a vertex no cyclic order
/// holds. An offset 2e-5 out of a sheet of three rings with arcs left an arc whose
/// welded end lay 9.3e-6 off its stored circle, at a cluster of three vertices 1.1e-5
/// across; a hole's ray passed 5.9e-6 below that end, where by the stored circle the arc
/// crossed 1.9e-11 west of a line two vertices along the cluster, while about the end it
/// leaves it was east of the line between: arc over line, line over line, line over arc.
/// As stored the hole was nested by the arc, reordered by the line and refused
/// `hole_outside_outer` (the 2D chain fuzzer's find jz on 385173b3; its arc has met the
/// ray at its end since find ln, `pieceCrossing`, and its hits have an order). A hit nearer than
/// every other is the fold's in every order: it takes it when it comes, and none is nearer
/// after; where every hit has one nearer, every order is refused alike. The search's
/// pruned segments lose to every hit it keeps (`NestSearch`), so the kept hits decide
/// alone.
fn nearestOf(hits: []const NestSearch.Kept, y: f64, zone: f64, source_size: f64) error{AtTolerance}!?Hit {
    var best: ?Hit = null;
    for (hits) |kept| consider(&best, kept.hit, y, zone, source_size);
    const b = best orelse return null;
    for (hits) |kept| if (nearer(kept.hit, b, y, zone, source_size)) return error.AtTolerance;
    return b;
}

/// Keeps the hit nearer the vertex (`nearer`).
fn consider(best: *?Hit, hit: Hit, y: f64, zone: f64, source_size: f64) void {
    if (best.* == null or nearer(hit, best.*.?, y, zone, source_size)) best.* = hit;
}

/// Whether `hit` is nearer the vertex than `b`. Two segments sharing a vertex are ordered
/// as the overlay ordered them about it (`orderAtSharedVertex`), the order its cycles were
/// walked by: the segments of an arrangement cross nowhere but at their ends, so along
/// any height between their shared vertex and their other ends their order is the one
/// they leave the vertex in, whatever the exact crossings say where an arc's welded end is a rounding off
/// its circle (the overlay fuzz target, 2026-11-12: a ray a rounding above a vertex an arc
/// and a line leave upward found the arc west of the line, its radius rounded). Otherwise
/// the greater x, exactly. A tie with no shared vertex the order knows takes the ray a
/// hair above, the segments fanning up from the point: the one leaning east going up, then, level and opposite (an arc's two pieces
/// at its lowest point on the ray, an extreme and no vertex), the one pointing east, then
/// of two tangent the same way the one bending east. (Re-deriving the order at a shared
/// vertex from tangents got two cases wrong, both fuzz finds of 2026-11-12: a vertex a
/// rounding above the ray, which the segments fan down from, and two arcs level and
/// opposite at their common lowest point, whose cross product is 0. A tie at an extreme
/// on the ray fans up only: pieces from an extreme at the ray's height and down are not
/// crossings, by the half-open rule.)
fn nearer(hit: Hit, b: Hit, y: f64, zone: f64, source_size: f64) bool {
    if (orderAtSharedVertex(hit, b, y, zone, source_size)) |hit_nearer| return hit_nearer;
    if (hit.side != null and hit.side == b.side) if (roundOrder(hit.arc, b.arc, zone, source_size)) |order| {
        return (order > 0) == (hit.side.? == .east);
    };
    const order = compareCrossings(hit.at, b.at, y);
    if (order != 0) return order > 0;
    const turn = vec.cross2(hit.up, b.up);
    if (turn != 0) return turn > 0;
    if (vec.dot2(hit.up, b.up) < 0) return hit.up[0] > 0;
    return hit.bend > b.bend;
}

/// Two hits at height `y` that share a vertex, ordered as the overlay ordered their
/// half-edges about it (`orderAbout`, the predicate its order is sorted by, `sortAbout`):
/// fanning up from a vertex on or below the ray, the one leaving it further east (the more
/// clockwise of two less than a half turn apart) is the nearer just above; fanning down
/// from one above it (a rounding above, where their circles cross at its height), the one
/// leaving it further east going down (the more counter-clockwise) is the nearer; two
/// leaving it the opposite ways, the one leaving east. When
/// they share both ends, the end nearer the ray. Null when they share no vertex the order
/// knows (a slot), or leave it as one curve: the lean and the bend decide. The overlay's
/// lists are cyclic, with no east to start from (`sortAbout`), so the two are read by the
/// predicate itself, between the two alone and at their own distance. The sort read them at
/// the least distance of every curve about the vertex, which a hit does not hold; two
/// leaving one way there are told alike at both, and the side of two across each other may
/// differ only between arcs of a few zones in radius, which turn that much between the two
/// distances (`readingOf`).
///
/// An arc's piece up from its lowest point on the ray shares its arc's end past that point
/// too (`Hit.past`), as the arc's other piece there does: left to its own ends, the piece
/// was ordered against a line from that end by their exact crossings, the lowest point's
/// x against the line's, while the piece that ends there was ordered about the vertex,
/// and the two answers differed where the vertex is a rounding off the lowest point (the
/// overlay fuzz target, 2026-11-20, bo: a line through a circle's lowest point, their
/// welded vertex 1.8e-15 east of it and 4e-15 above; the line crossed the ray 2e-16 west
/// of the point, east of it about the vertex. The line beat the east piece, the west
/// piece beat the line, the east piece the west: the hit kept was whichever came last,
/// and an island east of the line was placed west of it).
fn orderAtSharedVertex(p: Hit, q: Hit, y: f64, zone: f64, source_size: f64) ?bool {
    const top = sharedEnd(p.ends(true, y), q.ends(true, y));
    const bottom = sharedEnd(p.ends(false, y), q.ends(false, y));
    if (top == null and bottom == null) return null;
    const down = if (top != null and bottom != null) top.?.y - y < y - bottom.?.y else top != null;
    const at = if (down) top.? else bottom.?;
    if (at.p == at.q) return null;
    const lp = p.leavingFrom(at.at, zone, source_size);
    const lq = q.leavingFrom(at.at, zone, source_size);
    const reading = readingOf(at.at, lq, lp, null);
    // Both going up or both down and near a half turn apart: one leaves east of the vertex
    // and the other west, whichever side of a straight line they are told on. Where they are
    // read (`readFrom`), not each at its own far sample: a small arc's is the far side of its
    // circle, back over its vertex to the west, and by it a lens beside a disc of 5.7 zones was
    // nested inside the disc in one frame of eight, its winding wrong (find tk)
    if (reading.way == .opposite) {
        const d = readFrom(lp, lq);
        return lp.at(d)[0] > lq.at(d)[0];
    }
    return switch (reading.turn) {
        .ccw => down,
        .cw => !down,
        .along_opposite => unreachable,
        .along_same => null,
    };
}

/// The first vertex two hits' segments both leave, among `ps` of the one and `qs` of the
/// other, with its height and the slot each leaves it by; null when they share none the
/// overlay's order knows.
fn sharedEnd(ps: [2]Hit.End, qs: [2]Hit.End) ?struct { at: Vec2, y: f64, p: u32, q: u32 } {
    for (ps) |a| for (qs) |b| {
        if (a.slot != NO_SLOT and b.slot != NO_SLOT and a.at[0] == b.at[0] and a.at[1] == b.at[1]) return .{ .at = a.at, .y = a.at[1], .p = a.slot, .q = b.slot };
    };
    return null;
}

/// A piece's end `cut` of arc segment `s`: the segment's own end when `cut` is an extreme
/// of its circle (no vertex there) within the zone of that end, else `cut`. The welding
/// made such an extreme that vertex, as `nestCycles` takes a hole's leftmost point: the
/// piece runs from the vertex, by its point and its place in the overlay's order there,
/// never from a point a rounding off it, above or below the ray where the vertex is not.
/// Two circles internally tangent at their lowest points, welded at a vertex 4.4e-16 from
/// both, the stored smaller circle a rounding below the larger there: a ray a rounding
/// above the vertex found the smaller circle's crossing east of the larger's, by the
/// circles exactly, where the overlay's order about the vertex has the smaller one inside,
/// and an island beside them was nested between them (the overlay fuzz target's nightly
/// of 2026-11-22, da; the same moved a half turn, at the circles' highest points, dc). And
/// a ray at the vertex's height crossed the smaller circle's top 8.9e-16 above the vertex,
/// which by the welding is the vertex: the island nested inside the larger circle.
fn weldedEnd(s: Segment, cut: Vec2, zone: f64) Vec2 {
    if (slotAt(s, cut) != NO_SLOT) return cut;
    const to_a = vec.distance2(cut, s.a);
    const to_b = vec.distance2(cut, s.b);
    if (@min(to_a, to_b) > zone) return cut;
    return if (to_a <= to_b) s.a else s.b;
}

/// The slot of segment `s` at its end `at` (exactly `s.a` or `s.b`), or `NO_SLOT` at a
/// point between them (an arc's extreme).
fn slotAt(s: Segment, at: Vec2) u32 {
    if (at[0] == s.a[0] and at[1] == s.a[1]) return s.slot_a;
    if (at[0] == s.b[0] and at[1] == s.b[1]) return s.slot_b;
    return NO_SLOT;
}

/// How far the segment `a`–`b` strays from the circle of `arc`, inside or out: the
/// distance from the centre is convex along a line, least at the foot of the
/// perpendicular (or an end), greatest at an end.
fn segmentApart(a: Vec2, b: Vec2, arc: Arc) f64 {
    const d = vec.sub2(b, a);
    const len_sq = vec.dot2(d, d);
    const s = if (len_sq == 0) 0 else std.math.clamp(vec.dot2(vec.sub2(arc.c, a), d) / len_sq, 0, 1);
    const nearest = vec.distance2(vec.addScaled2(a, d, s), arc.c);
    const farthest = @max(vec.distance2(a, arc.c), vec.distance2(b, arc.c));
    return @max(arc.r - nearest, farthest - arc.r);
}

/// How far the stretch from `a` to `b` of the arc `on` (run as it runs) strays from the
/// circle of `other`, inside or out: a point going round a circle is nearest and farthest
/// from another centre on the line of the two centres, so the stretch's ends and those
/// two points of it, where it holds them, bound it. The stretch runs along `on`'s own
/// circle (D26), so its ends are that circle's points at `a` and `b`, not the vertices,
/// which the welding leaves up to the zone off it: a disc inside a circle, crossing it by
/// 1e-7 where both were split and their split points welded onto the larger circle, was
/// measured from that vertex as on the larger circle, its own end 1e-7 off it unseen, and
/// its crossings 3.5e-4 either side were taken for the vertex's own meeting in place and
/// cut turned a quarter (a pinch one way, two cusps the other; find fi's family).
fn arcStretchApart(a: Vec2, b: Vec2, on: Arc, other: Arc) f64 {
    const a_on = vec.addScaled2(on.c, vec.sub2(a, on.c), on.r / vec.distance2(a, on.c));
    const b_on = vec.addScaled2(on.c, vec.sub2(b, on.c), on.r / vec.distance2(b, on.c));
    var apart = @max(@abs(vec.distance2(a_on, other.c) - other.r), @abs(vec.distance2(b_on, other.c) - other.r));
    const between = vec.sub2(other.c, on.c);
    const dist = vec.length2(between);
    if (dist == 0) return apart;
    for ([_]f64{ on.r, -on.r }) |along| {
        const q = vec.addScaled2(on.c, between, along / dist);
        if (onArcStrictly(a, b, on, q)) apart = @max(apart, @abs(vec.distance2(q, other.c) - other.r));
    }
    return apart;
}

/// The foot of `p` on the line through `a` and `b`.
fn footOn(a: Vec2, b: Vec2, p: Vec2) Vec2 {
    const d = vec.sub2(b, a);
    return vec.addScaled2(a, d, vec.dot2(vec.sub2(p, a), d) / vec.dot2(d, d));
}

/// Whether `a` and `b`, two points, lie on one ray from `c`, exactly (`orient2d`).
fn oneRay(a: Vec2, b: Vec2, c: Vec2) bool {
    return predicates.orient2d(c, a, b) == 0 and vec.dot2(vec.sub2(a, c), vec.sub2(b, c)) > 0;
}

/// The size of a point, its length from the origin: what its distances are rounded at, as
/// `canonical.magnitude` in space. At its larger coordinate, which a turn changes by up to
/// √2, a triangle's tip the zone and 1.7e-14 over a square was cut onto it in one frame and
/// refused at the tolerance in another (find lj).
pub fn magnitude2(p: Vec2) f64 {
    return vec.length2(p);
}

/// How far from the origin `arc`'s circle reaches: the size its points are computed at.
pub fn circleReach(arc: Arc) f64 {
    return vec.length2(arc.c) + arc.r;
}

/// The other of a smooth vertex's two edges (`Overlay.mergeSmooth`).
fn otherOf(pair: [2]u32, edge: u32) u32 {
    return if (pair[0] == edge) pair[1] else pair[0];
}

/// The other end of edge `e` from vertex `v`.
fn otherEnd(e: Edge, v: u32) u32 {
    return if (e.a == v) e.b else e.a;
}

/// What `input` contributes along an edge read forward, or backward when `back`: each of
/// its contributions running the way read one, against it minus one.
fn netAlong(contributions: []const Contribution, input: u32, back: bool) i32 {
    var net: i32 = 0;
    for (contributions) |c| {
        if (c.input == input) net += if (c.along != back) 1 else -1;
    }
    return net;
}
